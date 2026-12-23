import AppKit
import Foundation
import IOKit

struct LockSettings: Codable, Equatable {
    static let key = "VaultAutoLock.v1"
    static let choices = [0,5,15,30,60]
    var minutes = 0
    var screen = false
    var sleep = false
    var enabled: Bool { minutes > 0 || screen || sleep }

    static func decode(_ data: Data?) -> Self? {
        guard let data, let value = try? JSONDecoder().decode(Self.self, from: data),
              choices.contains(value.minutes) else { return nil }
        return value
    }

    var summary: String {
        var labels = [String]()
        if minutes > 0 { labels.append(T("{n} min", minutes)) }
        if screen { labels.append(T("screen")) }
        if sleep { labels.append(T("sleep")) }
        return enabled ? labels.joined(separator: " · ") : T("off")
    }
}

// Only avctl can report a busy attachment.
struct DeferredLock: Decodable {
    let session: String
    let reason: String

    static func decode(status: Int32, data: Data) -> Self? {
        guard status == 75, let value = try? JSONDecoder().decode(Self.self, from: data),
              value.session.range(of: #"^[1-9][0-9]*-disk[0-9]+(s[0-9]+)*$"#, options: .regularExpression) != nil,
              !value.reason.isEmpty else { return nil }
        return value
    }
}

// Events are coalesced during status checks. An event does not require idle time.
struct LockSchedule {
    enum Event { case screen, sleep }
    var settings: LockSettings
    init(settings: LockSettings) { self.settings = settings; }
    var pending = false
    // Owner's rule: a closed lid always disconnects by force, even if the Mac stays awake.
    private var lidForce = false
    var retryAfter: TimeInterval = 0
    private(set) var queuedSession: String?
    var waitingForRelease: Bool { queuedSession != nil }
    private var lidClosed: Bool?
    private var screenPending = false
    private(set) var failure = ""

    mutating func receive(_ event: Event) {
        if event == .screen ? settings.screen : settings.sleep {
            pending = true
            if event == .screen { screenPending = true }
        }
    }

    mutating func lid(_ closed: Bool?) {
        guard let closed else { return }
        if lidClosed == false && closed && settings.sleep {
            pending = true
            lidForce = true
        }
        // Never force later, when the user is already back at work.
        // A screen lock that came meanwhile still counts.
        if !closed && lidForce {
            pending = screenPending
            lidForce = false
        }
        lidClosed = closed
    }

    mutating func next(now: TimeInterval, idle: Int?, ready: Bool, busy: Bool) -> String? {
        guard !busy else { return nil }
        if pending {
            pending = false
            screenPending = false
            defer { lidForce = false }
            return lidForce ? "--lid-close" : "--event-close"
        }
        if let session = queuedSession {
            guard ready, now >= retryAfter else { return nil }
            retryAfter = now + 30
            return "--retry-close=" + session
        }
        let minutes = settings.minutes
        guard ready, minutes > 0, let idle, idle >= minutes * 60, now >= retryAfter else { return nil }
        retryAfter = now + 60
        return "--idle-\(minutes)"
    }

    mutating func record(_ message: String, now: TimeInterval, session: String? = nil) -> Bool {
        let notify = session == nil ? (failure != message || waitingForRelease) : (queuedSession != session)
        queuedSession = session
        failure = message
        retryAfter = now + (session == nil ? 60 : 30)
        return notify
    }

    mutating func cancelRetry() {
        queuedSession = nil
        failure = ""
        retryAfter = 0
    }

    mutating func disconnected() {
        pending = false
        screenPending = false
        lidForce = false
        cancelRetry()
    }

    func countdown(_ idle: Int?, now: TimeInterval = 0) -> String {
        if waitingForRelease {
            return T("Next attempt in {n} s", max(0, Int(ceil(retryAfter - now))))
        }
        guard settings.minutes > 0 else { return T("Timer is off") }
        guard let idle else { return T("Idle time is unavailable") }
        let remaining = max(0, settings.minutes * 60 - idle)
        if remaining == 0 { return failure.isEmpty ? T("Checking whether the vault can be locked") : T("Locking postponed") }
        return T("Locks in {n}", String(format: "%02d:%02d", remaining / 60, remaining % 60))
    }
}

enum MacSensors {
    static func idleSeconds() -> Int? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var least: UInt64?
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber else { return nil }
            least = min(least ?? UInt64.max, value.uint64Value)
        }
        return least.map { Int($0 / 1_000_000_000) }
    }

    private static var lidChanged: ((Bool) -> Void)?

    // macOS reports the lid at once, even when it is open again a moment later and the Mac never slept.
    @discardableResult
    static func watchLid(_ handler: @escaping (Bool) -> Void) -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0, let port = IONotificationPortCreate(kIOMainPortDefault) else { return false }
        defer { IOObjectRelease(root) }
        lidChanged = handler
        IONotificationPortSetDispatchQueue(port, .main)
        var token: io_object_t = 0  // kept, like the port, until the program quits
        return IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { _, _, type, argument in
            // kIOPMMessageClamshellStateChange; bit 0 is kClamshellStateBit
            if type == 0xE003_4100 { MacSensors.lidChanged?(UInt(bitPattern: argument) & 1 == 1) }
        }, nil, &token) == KERN_SUCCESS
    }

    static func lidClosed() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
    }
}

struct Holder: Decodable {
    let pid: Int32
    let name: String

    static func decode(_ data: Data) -> [Holder]? { try? JSONDecoder().decode([Holder].self, from: data) }

    static func summary(_ list: [Holder]) -> String {
        Dictionary(grouping: list, by: \.name).sorted { $0.key < $1.key }
            .map { $0.value.count > 1 ? "\($0.key) ×\($0.value.count)" : $0.key }
            .joined(separator: ", ")
    }

    // Interactive shells ignore SIGTERM and exit on a hangup.
    var signal: Int32 { ["zsh", "bash", "sh", "fish"].contains(name.hasPrefix("-") ? String(name.dropFirst()) : name) ? SIGHUP : SIGTERM }
}

// Ask once, then wait. Never escalates to SIGKILL. The following --close
// performs its own check and refuses a disk that is still in use.
func stopHolders(wait: TimeInterval = 10, _ current: () -> [Holder]?) {
    guard let list = current() else { return }
    for h in list where h.pid > 1 && h.pid != getpid() {
        if let app = NSRunningApplication(processIdentifier: h.pid), app.activationPolicy != .prohibited {
            // A normal Quit lets applications offer to save documents.
            if app.bundleIdentifier != "com.apple.finder" { app.terminate() }
        } else {
            kill(h.pid, h.signal)
        }
    }
    let end = Date().addingTimeInterval(wait)
    while Date() < end, current()?.isEmpty != true { Thread.sleep(forTimeInterval: 0.5) }
}
