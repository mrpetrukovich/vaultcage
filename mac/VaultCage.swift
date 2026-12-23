import ServiceManagement
import AppKit
import UserNotifications

let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/avctl")
struct Volume: Decodable {
    let ready: Bool
    let external: Bool
    let pendingMount: Bool?
}
struct Reply {
    let ok: Bool
    let text: String
    var deferred: DeferredLock? = nil
}

// The storage chosen by the user. Messages use its name.
struct Vault: Decodable {
    var name = "Vault"
    var root = ""
    var exists = true

    static func load() -> Vault {
        let reply = execute("--vault")
        let value = reply.ok ? try? JSONDecoder().decode(Vault.self, from: Data(reply.text.utf8)) : nil
        return value ?? Vault(exists: false)
    }
}
var vault = Vault() { didSet { vaultName = vault.name } }

func execute(_ action: String, input: String? = nil) -> Reply {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = helper
    p.arguments = [action]
    p.currentDirectoryURL = URL(fileURLWithPath: "/")
    p.standardOutput = pipe
    p.standardError = pipe
    let secret = input.map { _ in Pipe() }
    if let secret { p.standardInput = secret }
    do { try p.run() } catch { return Reply(ok: false, text: T("Could not start the check of the vault “{v}”.")) }
    if let secret, let input {
        try? secret.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? secret.fileHandleForWriting.close()
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    if let deferred = DeferredLock.decode(status: p.terminationStatus, data: data) {
        return Reply(ok: false, text: deferred.reason, deferred: deferred)
    }
    return Reply(ok: p.terminationStatus == 0,
                 text: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

// Only guard the persistent menu. Short-lived diagnostics must still work on Vault.
// A closed image may have an empty mount directory on the system disk.
func menuNeedsMove(bundle: URL, mount: URL, volume: Volume?) -> Bool {
    let path = bundle.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    let root = mount.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    if path.starts(with: root) { return true }
    return volume?.ready == true && volume?.external == false
}

func checkMenuLocation() -> Bool {
    let reply = execute("--state")
    let state = reply.ok ? try? JSONDecoder().decode(Volume.self, from: Data(reply.text.utf8)) : nil
    let home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser
    return menuNeedsMove(bundle: Bundle.main.bundleURL, mount: vault.root.isEmpty ? home.appendingPathComponent("Vault") : URL(fileURLWithPath: vault.root), volume: state)
}

func showInstallInstructions() {
    NSApp.activate(ignoringOtherApps: true)
    let dialog = NSAlert()
    dialog.messageText = T("Move VaultCage to Applications")
    dialog.informativeText = T("The app is inside the vault “{v}”. When the vault is locked, the lock icon may disappear. In Finder, copy the selected app to Applications on the main disk and start that copy. The vault “{v}” stays open.")
    dialog.addButton(withTitle: T("Show in Finder"))
    dialog.addButton(withTitle: T("Close"))
    if dialog.runModal() == .alertFirstButtonReturn {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}

final class Menu: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var volume: Volume?
    private var checking = false
    private var busy = false
    private var protection = LockSchedule(settings: LockSettings())
    private var warning = ""
    private var failedCheck = ""
    private var timer: Timer?
    private var confirming = false

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var idle: Int? { protection.settings.minutes > 0 ? MacSensors.idleSeconds() : nil }
    private let closeGroup = DispatchGroup()
    private var nextRefresh: TimeInterval = 0
    private var countdownRow: NSMenuItem?
    private var lockInProgress = false
    private var observedSleep = false

    private func configureLock() {
        let saved = UserDefaults.standard.data(forKey: LockSettings.key)
        if let settings = LockSettings.decode(saved) {
            protection.settings = settings
        } else {
            let yes = alert(T("Turn on automatic locking for “{v}”?"),
                T("The vault can lock after 15 minutes without input on this Mac, on screen lock, on sleep and when you close the lid. Closing the lid disconnects it by force, so unsaved work may be lost. In other cases a vault in use may stay open. You can change this later in the lock menu."), confirm: T("Turn on"))
            saveSettings(yes ? LockSettings(minutes: 15, screen: true, sleep: true) : LockSettings())
        }
        protection.lid(MacSensors.lidClosed())
        MacSensors.watchLid { [weak self] closed in
            guard let self, self.protection.settings.sleep else { return }
            self.protection.lid(closed)
            self.checkProtection()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenLocked(_:)),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
    }

    private func saveSettings(_ value: LockSettings) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let newlyEnabled = value.enabled && !protection.settings.enabled
        protection.settings = value
        if !protection.waitingForRelease { protection.retryAfter = 0 }
        UserDefaults.standard.set(data, forKey: LockSettings.key)
        if newlyEnabled {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _,_ in }
        }
    }

    private func updateClock() {
        guard volume?.ready == true else { return }
        let label = protection.countdown(idle, now: now)
        countdownRow?.title = label
        item.button?.toolTip = "VaultCage · " + (protection.waitingForRelease || protection.failure.isEmpty ? label : T("Locking is not confirmed"))
    }

    @objc private func screenLocked(_ notification: Notification) {
        protection.receive(.screen)
        checkProtection()
    }

    @objc private func willSleep(_ notification: Notification) {
        guard protection.settings.sleep else { return }
        observedSleep = true
        protection.lid(MacSensors.lidClosed())
        protection.receive(.sleep)
        checkProtection()
        // Only wait for the background helper, never for a main-queue callback.
        if lockInProgress { _ = closeGroup.wait(timeout: .now() + 4) }
    }

    @objc private func didWake(_ notification: Notification) {
        if observedSleep { protection.receive(.sleep) }
        observedSleep = false
        checkProtection()
        refresh()
    }

    private func tick() {
        if protection.settings.sleep { protection.lid(MacSensors.lidClosed()) }
        updateClock()
        checkProtection()
        keepRoute()
        if now >= nextRefresh && !confirming { refresh() }
    }

    private func checkProtection() {
        let canCheckIdle = volume?.ready == true && volume?.external == true && !confirming
        guard let action = protection.next(now: now, idle: idle, ready: canCheckIdle,
                                            busy: busy || (checking && !protection.pending)) else { return }
        performAction(action, automatic: true)
    }

    private func cancelRetry() {
        guard protection.waitingForRelease else { return }
        protection.cancelRetry()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["Vault-close-failed"])
    }

    private func lockFailed(_ reason: String, session: String? = nil) {
        let text = reason.isEmpty ? T("Check whether the vault “{v}” is still open.") : reason
        guard protection.record(text, now: now, session: session) else { return }
        let content = UNMutableNotificationContent()
        content.title = "VaultCage"
        content.body = session == nil
            ? T("Locking is not confirmed. The vault may still be open. Check the lock menu.")
            : T("The vault is in use and stays open. Next attempt in 30 seconds. You can cancel it in the lock menu.")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "Vault-close-failed", content: content, trigger: nil), withCompletionHandler: nil)
    }

    private func lockOptions() {
        let settings = protection.settings
        let parent = add(T("Automatic locking: {n}", settings.summary), "lock.clock")
        parent.isEnabled = !busy
        let options = NSMenu()
        options.autoenablesItems = false
        func choice(_ name: String, _ id: String, _ selected: Bool) {
            let row = NSMenuItem(title: name, action: #selector(choose(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = id
            row.isEnabled = !busy
            row.state = selected ? .on : .off
            options.addItem(row)
        }
        for n in LockSettings.choices {
            choice(n == 0 ? T("No timer") : T("After {n} min without input", n), "timer-\(n)", settings.minutes == n)
        }
        options.addItem(.separator())
        choice(T("On screen lock"), "lock-screen", settings.screen)
        choice(T("On lid close (by force) and sleep"), "lock-sleep", settings.sleep)
        parent.submenu = options
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        configureLock()
        keepRoute()
        // Start with the Mac from the first launch on. Turned off in System Settings (.requiresApproval), it stays off.
        if Bundle.main.bundlePath.hasPrefix("/Applications/"), SMAppService.mainApp.status != .enabled, SMAppService.mainApp.status != .requiresApproval {
            do { try SMAppService.mainApp.register() } catch { NSLog("Login item: %@", error.localizedDescription) }
        }
        refresh()
        let clock = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
        if !vault.exists { DispatchQueue.main.async { self.confirming = true; self.chooseVault(); self.confirming = false } }
    }

    private func chooseVault() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = T("A vault for your agents")
        a.informativeText = (vault.exists ? T("Current vault: {path}.") : T("No vault yet.")) + "\n\n" + T("A vault is an encrypted disk image. While it is open, its files are in a folder with the same name. When it is locked, they cannot be read without the password.")
        a.addButton(withTitle: T("Create New…"))
        a.addButton(withTitle: T("Choose Existing…"))
        a.addButton(withTitle: T("Cancel"))
        switch a.runModal() {
        case .alertFirstButtonReturn: createVault()
        case .alertSecondButtonReturn:
            let panel = NSOpenPanel()
            panel.message = T("Choose an encrypted .sparsebundle image")
            panel.canChooseDirectories = true
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            if panel.runModal() == .OK, let url = panel.url { useVault(execute("--choose-vault=" + url.path)) }
        default: break
        }
    }

    private func createVault() {
        let name = NSTextField(string: "Vault"), first = NSSecureTextField(), second = NSSecureTextField()
        name.placeholderString = T("Name")
        first.placeholderString = T("Password, at least 8 characters")
        second.placeholderString = T("Password again")
        for field in [name, first, second] { field.setAccessibilityLabel(field.placeholderString) }
        let form = NSStackView(views: [name, first, second])
        form.orientation = .vertical
        form.frame = NSRect(x: 0, y: 0, width: 280, height: 88)
        for field in [name, first, second] { field.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        while true {
            let a = NSAlert()
            a.messageText = T("New vault")
            a.informativeText = T("It will appear in your home folder. It takes only as much space as your files, up to 200 GB.\n\nWrite the password down in a safe place. It cannot be recovered, and without it the files cannot be opened.")
            a.accessoryView = form
            a.addButton(withTitle: T("Create"))
            a.addButton(withTitle: T("Cancel"))
            a.window.initialFirstResponder = name
            guard a.runModal() == .alertFirstButtonReturn else { return }
            let password = first.stringValue
            guard password == second.stringValue else {
                alert(T("The passwords do not match"), T("Enter the password again."))
                (first.stringValue, second.stringValue) = ("", "")
                continue
            }
            let reply = execute("--create-vault=" + name.stringValue.trimmingCharacters(in: .whitespaces), input: password)
            useVault(reply)
            if reply.ok { return }
        }
    }

    private func useVault(_ reply: Reply) {
        guard reply.ok else { alert(T("The vault was not changed"), reply.text); return }
        vault = Vault.load()
        (failedCheck, warning) = ("", "")
        checking = false   // a check of the previous vault may still be waiting for this window
        if alert(T("The vault {path} is ready"), T("Open it now? macOS will ask for the password."), confirm: T("Open")) {
            performAction("--prepare")
        } else { refresh() }
    }

    private func refresh() {
        guard !busy && !checking else { return }
        nextRefresh = now + 60
        checking = true
        render()
        DispatchQueue.global(qos: .userInitiated).async {
            let r = execute("--state")
            let value = try? JSONDecoder().decode(Volume.self, from: Data(r.text.utf8))
            DispatchQueue.main.async {
                self.checking = false
                self.volume = value
                self.failedCheck = value == nil ? r.text : ""
                if value?.ready == false && value?.pendingMount != true {
                    self.warning = ""
                    if !self.protection.failure.isEmpty {
                        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["Vault-close-failed"])
                    }
                    self.protection.disconnected()
                }
                self.render()
            }
        }
    }

    @discardableResult
    private func add(_ title: String, _ symbol: String = "", _ id: String = "", _ key: String = "", _ enabled: Bool = true) -> NSMenuItem {
        let row = NSMenuItem(title: title, action: id.isEmpty ? nil : #selector(choose(_:)), keyEquivalent: key)
        row.representedObject = id
        row.target = self
        row.isEnabled = !id.isEmpty && enabled
        if !symbol.isEmpty {
            row.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        }
        menu.addItem(row)
        return row
    }

    private func render() {
        let ready = volume?.ready == true
        let separate = volume?.external == true
        let active = !busy && !checking
        let pending = volume?.pendingMount == true
        let status: String
        if busy { status = T("Working…") }
        else if volume == nil { status = checking ? T("Checking…") : T("A check is needed") }
        else if protection.waitingForRelease { status = T("“{v}” is in use, waiting to lock") }
        else if !protection.failure.isEmpty { status = T("Locking is not confirmed") }
        else if pending { status = T("“{v}” is attached without a folder") }
        else { status = ready ? T("“{v}” is open") : T("“{v}” is locked") }
        let icon = volume == nil || pending || !warning.isEmpty || !protection.failure.isEmpty ? "exclamationmark.triangle" : (ready ? "lock.open" : "lock")
        item.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: "VaultCage. "+status)
        item.button?.title = item.button?.image == nil ? "VC" : ""
        item.button?.toolTip = "VaultCage · "+status
        item.button?.setAccessibilityLabel("VaultCage. "+status)
        menu.removeAllItems()
        add(status, icon)
        if ready { add(T("Encrypted image · {path}")) }
        countdownRow = nil
        if ready && (protection.settings.minutes > 0 || protection.waitingForRelease) {
            countdownRow = add(protection.countdown(idle, now: now), "timer")
        }
        if protection.waitingForRelease {
            add(T("Cancel Delayed Lock"), "xmark.circle", "cancel-retry", "", !busy)
        }
        if !failedCheck.isEmpty || !warning.isEmpty || !protection.failure.isEmpty { add(T("What Happened…"),"info.circle","error") }
        menu.addItem(.separator())
        if ready {
            add(T("Lock “{v}”…"),"lock","--close","e",active && separate)
            add(T("Lock by Force…"),"exclamationmark.lock","--close-force","",!busy && separate)
            add(T("What Is Using “{v}”"), "info.circle", "--usage", "", active)
            add(T("Open in Finder"),"folder","--open","o",active)
        } else {
            add(pending ? T("Mount in {path}…") : T("Unlock “{v}”…"),"lock.open","--prepare","o",active && volume != nil)
            if !vault.exists { add(T("Create or Choose a Vault…"),"externaldrive.badge.plus","vault","",active) }
        }
        menu.addItem(.separator())
        add(T("Run Claude in the Cage"),"shield.lefthalf.filled","cage","1",active && volume != nil)
        add(T("Internet in the Cage"),"network","cage-internet","",!busy).state = UserDefaults.standard.bool(forKey: "cageInternet") ? .on : .off
        add(T("Servers…"),"server.rack","servers","",active)
        add(T("Run Claude Code without the Cage"),"terminal","claude","2",active && volume != nil)
        add(T("Run Codex without the Cage"),"terminal","codex","3",active && volume != nil)
        add(T("Where Agent Data Is Stored…"),"doc.text.magnifyingglass","--history","i",active && ready)
        menu.addItem(.separator())
        add(T("Refresh Status"),"arrow.clockwise","refresh","r",active)
        if ready && !separate { add(T("Why Can’t “{v}” Be Locked?"),"questionmark.circle","external") }
        lockOptions()
        add(T("Change Vault…"),"externaldrive","vault","",active && !ready && !pending)
        menu.addItem(.separator())
        add(T("About VaultCage…"),"info.circle","about")
        add(T("Quit VaultCage"),"","quit","q",!busy)
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Action dispatch always validates again, even if the cached status is stale.
        render()
    }

    @discardableResult
    private func alert(_ title: String,_ message: String, confirm: String? = nil) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: confirm ?? T("OK"))
        if confirm != nil { a.addButton(withTitle: T("Cancel")) }
        return a.runModal() == .alertFirstButtonReturn
    }

    private func holders() -> [Holder]? {
        let reply = execute("--holders")
        return reply.ok ? Holder.decode(Data(reply.text.utf8)) : nil
    }

    private func confirmLock() {
        guard let found = holders(), !found.isEmpty else {
            if alert(T("Lock “{v}”?"), T("Save your changes first. If the vault is in use, the app will try again every 30 seconds. You can cancel this in the menu."), confirm:T("Lock")) {
                performAction("--close")
            }
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = T("Programs are using “{v}”")
        a.informativeText = Holder.summary(found) + "\n\n" + T("You can ask them to quit. They get up to 10 seconds, then the vault is locked. Current Claude and Codex tasks will stop. Save your documents first.\n\nOr wait: the app will try again every 30 seconds until the vault is free.")
        a.addButton(withTitle: T("Quit Them and Lock"))
        a.addButton(withTitle: T("Wait"))
        a.addButton(withTitle: T("Cancel"))
        switch a.runModal() {
        case .alertFirstButtonReturn:
            performAction("--close", before: { stopHolders { self.holders() } })
        case .alertSecondButtonReturn:
            performAction("--close")
        default: break
        }
    }

    // The polite request ran out of time. Name who stayed and let the user decide.
    private func offerForce() {
        guard !confirming else { return }
        confirming = true
        defer { confirming = false }
        let left = holders().map(Holder.summary) ?? ""
        if alert(T("“{v}” is still open"), T("Still running after 10 seconds: {n}.", left.isEmpty ? T("the list is unavailable") : left) + "\n\n" + T("“Lock by Force” stops them at once and disconnects the vault. Unsaved work will be lost. If you cancel, the app keeps trying gently every 30 seconds."), confirm:T("Lock by Force")) {
            cancelRetry()
            // The completion handler that called us still has a refresh to run.
            DispatchQueue.main.async { self.performAction("--close-force") }
        }
    }

    private func confirmForce() {
        if alert(T("Lock “{v}” by force?"), T("All programs using the vault will be stopped at once and it will be disconnected by force. Unsaved work will be lost, and files being written may stay incomplete."), confirm:T("Lock by Force")) {
            cancelRetry()
            performAction("--close-force")
        }
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard !confirming, let id = sender.representedObject as? String else { return }
        confirming = true
        defer { confirming = false }
        switch id {
        case "quit": NSApp.terminate(nil)
        case "about": alert(T("VaultCage {n} · early preview", Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? ""),T("Vault: {path}. In the cage, Claude sees only the vault. Without the cage, an agent has your usual permissions. Quitting the app does not lock the vault. Automatic locking works while the app is running."))
        case "error": alert(T("Check of “{v}”"), [failedCheck, protection.failure, warning].filter { !$0.isEmpty }.joined(separator: "\n"))
        case "external": alert(T("The app is inside “{v}”"),T("To lock the vault, start a copy of the app from another disk. A program inside the vault stops working once it is locked."))
        case "vault": chooseVault()
        case "refresh": refresh()
        case "cancel-retry":
            cancelRetry()
            render()
        case "--usage": performAction(id)
        case "lock-screen", "lock-sleep", "timer-0", "timer-5", "timer-15", "timer-30", "timer-60":
            var settings = protection.settings
            if id == "lock-screen" { settings.screen.toggle() }
            else if id == "lock-sleep" { settings.sleep.toggle() }
            else if let minutes = Int(id.dropFirst(6)) { settings.minutes = minutes }
            saveSettings(settings)
            render()
        case "--close": confirmLock()
        case "--close-force": confirmForce()
        case "--prepare": performAction(id)
        case "claude","codex":
            if alert(T("Run without the cage?"),T("Terminal will open in {path} with your usual shell settings. The agent will have all your usual permissions. To limit it to the vault, choose “Run Claude in the Cage”."), confirm:T("Run")) { performAction("--prepare", agent:id) }
        case "cage":
            if alert(T("Run Claude in the cage?"),T("Claude will see only the vault “{v}”. macOS will close your other folders, keys and passwords to it. The first time, log in to Claude again: this login stays in the vault.\n\nThe cage protects against mistakes and unwanted access. Claude can read and change what is in the vault itself."), confirm:T("Run")) { performAction("--prepare", agent:id) }
        case "servers": editServers()
        case "cage-internet":
            let on = !UserDefaults.standard.bool(forKey: "cageInternet")
            if !on || alert(T("Allow internet in the cage?"),T("Git and package installs need it. The agent will be able to send data from the vault to any website. Applies from the next start of the cage."), confirm:T("Allow")) { UserDefaults.standard.set(on, forKey: "cageInternet") }
            render()
        case "--history","--open": performAction(id)
        default: break
        }
    }

    // The only way out for every claude on this Mac while the list of servers is not empty.
    private var route: Process?
    private func keepRoute() {
        let list = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VaultCage/servers")
        guard route?.isRunning != true,
              let size = try? FileManager.default.attributesOfItem(atPath: list.path)[.size] as? Int, size > 0 else { return }
        let p = Process()
        p.executableURL = helper
        p.arguments = ["--route=\(getpid())"]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil { route = p }
    }

    // Once per version: macOS asks for the administrator password itself. The block removes itself when the list is empty.
    private func closeDirectRoute() -> Bool {
        guard let script = Bundle.main.url(forResource: "block", withExtension: "sh") else { return false }
        let installed = "/Library/PrivilegedHelperTools/local.vaultcage.block"
        if FileManager.default.fileExists(atPath: installed), FileManager.default.contentsEqual(atPath: script.path, andPath: installed) { return true }
        let list = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VaultCage/servers").path
        let command = ["/bin/bash", script.path, "install", list].map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let prompt = T("VaultCage closes the direct route to Claude for all programs on this Mac.")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \(quote(command)) with prompt \(quote(prompt)) with administrator privileges")?.executeAndReturnError(&error)
        return error == nil
    }

    private func editServers() {
        let saved = execute("--servers")
        var text = saved.text
        if !saved.ok { alert(T("The list of servers is damaged"), saved.text); text = "" }
        while true {
            let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 90))
            field.string = text
            field.isRichText = false
            field.isAutomaticTextReplacementEnabled = false
            field.isAutomaticDashSubstitutionEnabled = false
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.setAccessibilityLabel(T("Servers"))
            let scroll = NSScrollView(frame: field.frame)
            scroll.documentView = field
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let a = NSAlert()
            a.messageText = T("Servers")
            a.informativeText = T("One server per line: user@address or user@address:port. The first is the main one, the others are the reserve. Login is by SSH key.\n\nWith a list, Claude on this Mac works only through these servers: Claude Code, the Claude app, the website and editors. If none answers or VaultCage is closed, Claude has no network. macOS will ask for the administrator password once. An empty list turns this off and returns the previous settings.")
            a.accessoryView = scroll
            a.addButton(withTitle: T("Save and Check"))
            a.addButton(withTitle: T("Cancel"))
            a.window.initialFirstResponder = field
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { return }
            text = field.string
            let reply = execute("--save-servers", input: text)
            guard reply.ok else { alert(T("The list was not saved"), reply.text); continue }
            route?.terminate()
            route?.waitUntilExit()
            keepRoute()
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !closeDirectRoute() {
                alert(T("The direct route is not closed for all programs"), T("Without the administrator password the rule holds only Claude Code. The Claude app, browsers and editors can still connect directly. Save the list again to repeat."))
            }
            break
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let reply = execute("--check-servers")
            DispatchQueue.main.async { self.alert(T("Check of the servers"), reply.text + "\n\n" + T("The address after the arrow is the one websites see. Open a new Terminal window and restart the Claude windows that are already open.")) }
        }
    }

    private func performAction(_ action: String, agent: String? = nil, automatic: Bool = false, before: (() -> Void)? = nil) {
        guard !busy && (automatic || !checking || action == "--close-force") else { return }
        if action == "--open" || action.hasPrefix("--prepare") || agent != nil {
            cancelRetry()
        }
        busy = true
        lockInProgress = automatic
        if automatic { closeGroup.enter() }
        render()
        DispatchQueue.global(qos: .userInitiated).async {
            before?()
            let r = execute(action)
            if automatic { self.closeGroup.leave() }
            DispatchQueue.main.async {
                self.busy = false
                self.lockInProgress = false
                if !r.ok {
                    if let deferred = r.deferred {
                        self.lockFailed(deferred.reason, session: deferred.session)
                        if before != nil { self.offerForce() }
                    } else if automatic { self.lockFailed(r.text) }
                    else {
                        self.warning = r.text
                        self.alert(T("The action failed"),r.text)
                    }
                } else if action == "--usage" {
                    self.alert(T("Use of “{v}”"), r.text)
                } else if let agent {
                    if !self.protection.pending { self.launch(agent) }
                } else if action == "--history" {
                    self.alert(T("Agent data · {path}"),r.text)
                } else if !automatic { self.warning = "" }
                if self.protection.pending { self.checkProtection() }
                self.nextRefresh = 0
                self.refresh()
            }
        }
    }

    private func launch(_ agent: String) {
        guard let script = Bundle.main.url(forResource:agent, withExtension:"command"),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.Terminal")
        else { alert(T("Terminal is unavailable"),T("Check the installation of the app.")); return }
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _,error in
            if error != nil { DispatchQueue.main.async { self.alert(T("Could not open Terminal"),T("Check access to Terminal and to the app files.")) } }
        }
    }
}

setenv("VAULTCAGE_LANG", language, 1)   // the helper answers in the same language
vault = Vault.load()
if CommandLine.arguments.count > 1 {
    let arg = CommandLine.arguments[1]
    if arg == "--menu-check" {
        let move = checkMenuLocation()
        print(move ? "MOVE_OUT" : "MENU_LOCATION_OK")
        exit(move ? 3 : 0)
    }
    guard ["--status","--state","--history","--verify","--open"].contains(arg) else { exit(2) }
    let r = execute(arg)
    print(r.text)
    exit(r.ok ? 0 : 1)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if checkMenuLocation() {
    showInstallInstructions()
    exit(0)
}
let delegate = Menu()
app.delegate = delegate
app.run()
