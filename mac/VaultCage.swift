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
    var label: String { name == "Vault" ? "Vault" : "диск «\(name)»" }
    var title: String { name == "Vault" ? "Vault" : "Диск «\(name)»" }   // sentence start
    var place: String { name == "Vault" ? "Vault" : "диске «\(name)»" }  // after «на»

    static func load() -> Vault {
        let reply = execute("--vault")
        let value = reply.ok ? try? JSONDecoder().decode(Vault.self, from: Data(reply.text.utf8)) : nil
        return value ?? Vault(exists: false)
    }
}
var vault = Vault()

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
    do { try p.run() } catch { return Reply(ok: false, text: "Не удалось запустить проверку \(vault.label).") }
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
    dialog.messageText = "Скопируйте VaultCage в «Программы»"
    dialog.informativeText = "Сейчас приложение находится на \(vault.place). Когда диск отключится, замок может исчезнуть. В Finder скопируйте выделенное приложение в «Программы» на основном диске и запустите копию оттуда. \(vault.title) останется подключённым."
    dialog.addButton(withTitle: "Показать в Finder")
    dialog.addButton(withTitle: "Закрыть")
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
            let yes = alert("Включить автоблокировку \(vault.label)?",
                "Предлагаем извлекать \(vault.label) через 15 минут без ввода на Mac, при блокировке экрана, закрытии крышки и переходе в сон. При закрытии крышки диск отключается силой, несохранённое может пропасть. В остальных случаях занятый диск может остаться доступным. Выбор сохранится. Настройки доступны в меню замка.", confirm: "Включить")
            saveSettings(yes ? LockSettings(minutes: 15, screen: true, sleep: true) : LockSettings())
        }
        protection.lid(MacSensors.lidClosed())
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
        item.button?.toolTip = "VaultCage · " + (protection.waitingForRelease || protection.failure.isEmpty ? label : "Извлечение не подтверждено")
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
        let text = reason.isEmpty ? "Проверьте, остался ли \(vault.label) доступным." : reason
        guard protection.record(text, now: now, session: session) else { return }
        let content = UNMutableNotificationContent()
        content.title = "VaultCage"
        content.body = session == nil
            ? "Извлечение не подтверждено. Диск может оставаться доступным. Проверьте меню замка."
            : "Диск занят и остаётся доступным. Повтор через 30 секунд. Отменить ожидание можно в меню замка."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "Vault-close-failed", content: content, trigger: nil), withCompletionHandler: nil)
    }

    private func lockOptions() {
        let settings = protection.settings
        let parent = add("Автоблокировка · " + settings.summary, "lock.clock")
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
            choice(n == 0 ? "Без таймера" : "После \(n) мин простоя Mac", "timer-\(n)", settings.minutes == n)
        }
        options.addItem(.separator())
        choice("При блокировке экрана", "lock-screen", settings.screen)
        choice("При закрытии крышки (силой) и переходе в сон", "lock-sleep", settings.sleep)
        parent.submenu = options
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        configureLock()
        refresh()
        let clock = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
        if !vault.exists { DispatchQueue.main.async { self.confirming = true; self.chooseVault(); self.confirming = false } }
    }

    private func chooseVault() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Хранилище для агентов"
        a.informativeText = (vault.exists ? "Сейчас: ~/\(vault.name)." : "Хранилище ещё не выбрано.") + "\n\nХранилище — это зашифрованный образ диска. Пока он открыт, файлы лежат в папке с тем же именем. Когда закрыт, без пароля их не прочитать."
        a.addButton(withTitle: "Создать новое…")
        a.addButton(withTitle: "Выбрать готовое…")
        a.addButton(withTitle: "Отмена")
        switch a.runModal() {
        case .alertFirstButtonReturn: createVault()
        case .alertSecondButtonReturn:
            let panel = NSOpenPanel()
            panel.message = "Выберите зашифрованный образ .sparsebundle"
            panel.canChooseDirectories = true
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            if panel.runModal() == .OK, let url = panel.url { useVault(execute("--choose-vault=" + url.path)) }
        default: break
        }
    }

    private func createVault() {
        let name = NSTextField(string: "Vault"), first = NSSecureTextField(), second = NSSecureTextField()
        name.placeholderString = "Имя"
        first.placeholderString = "Пароль, не короче 8 символов"
        second.placeholderString = "Пароль ещё раз"
        for (field, label) in [(name, "Имя хранилища"), (first, "Пароль"), (second, "Повтор пароля")] { field.setAccessibilityLabel(label) }
        let form = NSStackView(views: [name, first, second])
        form.orientation = .vertical
        form.frame = NSRect(x: 0, y: 0, width: 280, height: 88)
        for field in [name, first, second] { field.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        while true {
            let a = NSAlert()
            a.messageText = "Новое хранилище"
            a.informativeText = "Появится в домашней папке. Место занимают только ваши файлы, предел 200 ГБ.\n\nЗапишите пароль в надёжное место. Восстановить его нельзя, без него файлы не открыть."
            a.accessoryView = form
            a.addButton(withTitle: "Создать")
            a.addButton(withTitle: "Отмена")
            a.window.initialFirstResponder = name
            guard a.runModal() == .alertFirstButtonReturn else { return }
            let password = first.stringValue
            guard password == second.stringValue else {
                alert("Пароли не совпали", "Введите пароль ещё раз.")
                (first.stringValue, second.stringValue) = ("", "")
                continue
            }
            let reply = execute("--create-vault=" + name.stringValue.trimmingCharacters(in: .whitespaces), input: password)
            useVault(reply)
            if reply.ok { return }
        }
    }

    private func useVault(_ reply: Reply) {
        guard reply.ok else { alert("Хранилище не изменено", reply.text); return }
        vault = Vault.load()
        (failedCheck, warning) = ("", "")
        if alert("Хранилище ~/\(vault.name) готово", "Открыть его сейчас? macOS спросит пароль.", confirm: "Открыть") {
            checking = false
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
        if busy { status = "Выполняется действие…" }
        else if volume == nil { status = checking ? "Проверка…" : "Требуется проверка" }
        else if protection.waitingForRelease { status = "\(vault.title) занят · ожидаем освобождения" }
        else if !protection.failure.isEmpty { status = "Извлечение не подтверждено" }
        else if pending { status = "\(vault.title) подключён без папки" }
        else { status = ready ? "\(vault.title) подключён" : "\(vault.title) отключён" }
        let icon = volume == nil || pending || !warning.isEmpty || !protection.failure.isEmpty ? "exclamationmark.triangle" : (ready ? "lock.open" : "lock")
        item.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: "VaultCage. "+status)
        item.button?.title = item.button?.image == nil ? "AV" : ""
        item.button?.toolTip = "VaultCage · "+status
        item.button?.setAccessibilityLabel("VaultCage. "+status)
        menu.removeAllItems()
        add(status, icon)
        if ready { add("Зашифрованный образ · ~/\(vault.name)") }
        countdownRow = nil
        if ready && (protection.settings.minutes > 0 || protection.waitingForRelease) {
            countdownRow = add(protection.countdown(idle, now: now), "timer")
        }
        if protection.waitingForRelease {
            add("Отменить отложенную блокировку", "xmark.circle", "cancel-retry", "", !busy)
        }
        if !failedCheck.isEmpty || !warning.isEmpty || !protection.failure.isEmpty { add("Что произошло…","info.circle","error") }
        menu.addItem(.separator())
        if ready {
            add("Заблокировать \(vault.label)…","lock","--close","e",active && separate)
            add("Закрыть срочно…","exclamationmark.lock","--close-force","",!busy && separate)
            add("Проверить занятость \(vault.label)", "info.circle", "--usage", "", active)
            add("Открыть в Finder","folder","--open","o",active)
        } else {
            add(pending ? "Подключить том в ~/\(vault.name)…" : "Разблокировать \(vault.label)…","lock.open","--prepare","o",active && volume != nil)
            if !vault.exists { add("Выбрать или создать хранилище…","externaldrive.badge.plus","vault","",active) }
        }
        menu.addItem(.separator())
        add("Запустить Claude Code","terminal","claude","1",active && volume != nil)
        add("Запустить Claude в клетке","shield.lefthalf.filled","cage","3",active && volume != nil)
        add("Интернет в клетке","network","cage-internet","",!busy).state = UserDefaults.standard.bool(forKey: "cageInternet") ? .on : .off
        add("Запустить Codex","terminal","codex","2",active && volume != nil)
        add("Аудит данных…","doc.text.magnifyingglass","--history","i",active && ready)
        menu.addItem(.separator())
        add("Обновить статус","arrow.clockwise","refresh","r",active)
        if ready && !separate { add("Почему нельзя извлечь \(vault.label)?","questionmark.circle","external") }
        lockOptions()
        add("Сменить хранилище…","externaldrive","vault","",active && !ready && !pending)
        menu.addItem(.separator())
        add("Об VaultCage…","info.circle","about")
        add("Выйти из VaultCage","","quit","q",!busy)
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
        a.addButton(withTitle: confirm ?? "ОК")
        if confirm != nil { a.addButton(withTitle: "Отмена") }
        return a.runModal() == .alertFirstButtonReturn
    }

    private func holders() -> [Holder]? {
        let reply = execute("--holders")
        return reply.ok ? Holder.decode(Data(reply.text.utf8)) : nil
    }

    private func confirmLock() {
        guard let found = holders(), !found.isEmpty else {
            if alert("Заблокировать \(vault.label)?", "Сохраните изменения на \(vault.place). Если диск окажется занят, замок будет повторять попытку каждые 30 секунд. Отменить ожидание можно в меню.", confirm:"Заблокировать") {
                performAction("--close")
            }
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "\(vault.title) держат программы"
        a.informativeText = Holder.summary(found) + "\n\nМожно попросить их завершиться. Они получат до 10 секунд, затем замок закроет диск. Текущие задачи Claude и Codex прервутся. Сохраните документы заранее.\n\nИли замок подождёт, пока диск освободится, и будет повторять попытку каждые 30 секунд."
        a.addButton(withTitle: "Завершить и закрыть")
        a.addButton(withTitle: "Подождать")
        a.addButton(withTitle: "Отмена")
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
        if alert("\(vault.title) всё ещё открыт", "За 10 секунд не завершились: " + (left.isEmpty ? "список получить не удалось" : left) + ".\n\n«Закрыть срочно» остановит их сразу и отключит диск. Несохранённое пропадёт. При отмене замок будет повторять мягкую попытку каждые 30 секунд.", confirm:"Закрыть срочно") {
            cancelRetry()
            // The completion handler that called us still has a refresh to run.
            DispatchQueue.main.async { self.performAction("--close-force") }
        }
    }

    private func confirmForce() {
        if alert("Закрыть \(vault.label) срочно?", "Все программы, которые держат \(vault.label), будут остановлены сразу, а диск отключён принудительно. Несохранённое пропадёт, файлы в процессе записи могут остаться недописанными.", confirm:"Закрыть срочно") {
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
        case "about": alert("VaultCage 0.1.0 · предварительная сборка","Меню для ~/\(vault.name). Обычный запуск не ограничивает права агента, запуск в клетке оставляет ему только хранилище. Выход из приложения не закрывает том. Настройки сохраняются. Автоблокировка работает, пока приложение запущено.")
        case "error": alert("Проверка \(vault.label)", [failedCheck, protection.failure, warning].filter { !$0.isEmpty }.joined(separator: "\n"))
        case "external": alert("Приложение на \(vault.place)","Для извлечения запустите копию приложения с другого тома. Программа внутри \(vault.label) также недоступна после отключения.")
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
            if alert("Запустить в ~/\(vault.name)?","Откроется Terminal с настройками вашей оболочки. Агент получит обычные права своего профиля. Чтобы он видел только хранилище, выберите «Запустить Claude в клетке».", confirm:"Запустить") { performAction("--prepare", agent:id) }
        case "cage":
            if alert("Запустить Claude в клетке?","Агент увидит только \(vault.place). Остальные ваши папки, ключи и пароли закроет macOS. При первом запуске войдите в Claude ещё раз: этот вход останется в хранилище.\n\nКлетка защищает от ошибок и лишнего доступа. Всё, что лежит в самом хранилище, агент может прочитать и изменить.", confirm:"Запустить") { performAction("--prepare", agent:id) }
        case "cage-internet":
            let on = !UserDefaults.standard.bool(forKey: "cageInternet")
            if !on || alert("Разрешить интернет в клетке?","Понадобится для git и установки пакетов. Агент сможет отправить данные из хранилища на любой сайт. Действует со следующего запуска клетки.", confirm:"Разрешить") { UserDefaults.standard.set(on, forKey: "cageInternet") }
            render()
        case "--history","--open": performAction(id)
        default: break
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
                        self.alert("Действие не выполнено",r.text)
                    }
                } else if action == "--usage" {
                    self.alert("Занятость \(vault.label)", r.text)
                } else if let agent {
                    if !self.protection.pending { self.launch(agent) }
                } else if action == "--history" {
                    self.alert("Текущие данные · ~/\(vault.name)",r.text)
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
        else { alert("Terminal недоступен","Проверьте установку приложения."); return }
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _,error in
            if error != nil { DispatchQueue.main.async { self.alert("Не удалось открыть Terminal","Проверьте доступ к Terminal и файлам приложения.") } }
        }
    }
}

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
