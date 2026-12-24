import Foundation

/// The sleep assertions `caffeinate(8)` can hold, one per flag.
enum AwakeMode: String, CaseIterable, Sendable {
    case display, idle, disk, system, user

    var flag: String { words.flag }
    var title: String { words.title }
    var help: String { words.help }

    private var words: (flag: String, title: String, help: String) {
        switch self {
        case .display: ("-d", "Display sleep", "Keeps the display from sleeping.")
        case .idle: ("-i", "Idle sleep", "Keeps the Mac from sleeping when idle. This is caffeinate's default.")
        case .disk: ("-m", "Disk sleep", "Keeps the disk from idle sleeping.")
        case .system: ("-s", "System sleep (on power adapter)", "Keeps the Mac from sleeping at all. Only applies while on AC power.")
        case .user: ("-u", "Declare user active", "Turns the display on as if you'd touched the Mac, and keeps it from idle sleeping.")
        }
    }
}

/// How long to stay awake. Raw values are minutes; 0 and -1 are special.
enum AwakeDuration: Int, CaseIterable, Sendable {
    case fifteenMinutes = 15, thirtyMinutes = 30, oneHour = 60, twoHours = 120, fiveHours = 300, eightHours = 480
    /// Until the soonest 5-hour session among the enabled providers resets.
    case sessionReset = -1
    case indefinitely = 0

    var title: String {
        switch self {
        case .sessionReset: "Until the 5-hour session resets"
        case .indefinitely: "Indefinitely"
        default: rawValue < 60 ? "\(rawValue) minutes" : rawValue == 60 ? "1 hour" : "\(rawValue / 60) hours"
        }
    }

    /// When it ends, given the next session reset; nil = no end.
    func end(from now: Date, sessionReset: Date?) -> Date? {
        switch self {
        case .indefinitely: nil
        case .sessionReset: sessionReset
        default: now.addingTimeInterval(TimeInterval(rawValue * 60))
        }
    }
}

/// Keeps the Mac awake by running `/usr/bin/caffeinate`. The child is tied to Headroom's pid
/// (`-w`), so it never outlives the app, and ends itself at the chosen time (`-t`). Whether it's
/// on is saved, so it comes back on at the next launch for whatever time is left.
@MainActor
final class Caffeinate {
    private let settings: AppSettings
    private var process: Process?
    private(set) var modes: Set<AwakeMode> = []
    /// When the current run ends on its own; nil while off or running indefinitely.
    private(set) var until: Date?

    var isOn: Bool { process != nil }

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// At launch: turns back on if it was on when Headroom last quit and its time hasn't run out.
    func restore() {
        if settings.awakeActive { start(modes: settings.awakeModes, until: settings.awakeUntil) }
    }

    /// Starts (or restarts) with these assertions until `until` (nil = until turned off).
    func start(modes: Set<AwakeMode>, until: Date?) {
        end()
        let left = until.map { $0.timeIntervalSinceNow }
        if let left, left <= 0 { return save(on: false) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = AwakeMode.allCases.filter(modes.contains).map(\.flag)
            + (left.map { ["-t", String(max(1, Int($0.rounded(.up))))] } ?? []) + ["-w", String(getpid())]
        process.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Ran out (or was killed): off for good. A stop or restart has already let go of `p`.
                    if let self, self.process === p { self.stop() }
                }
            }
        }
        do {
            try process.run()
            self.process = process
            self.modes = modes
            self.until = until
            save(on: true)
        } catch {
            diag.error("caffeinate failed to start")
            save(on: false)
        }
    }

    /// Turned off by the user: stays off at the next launch.
    func stop() {
        guard isOn else { return }
        end()
        save(on: false)
    }

    /// Quitting: ends caffeinate now but keeps it on for the next launch.
    func suspendForQuit() { end() }

    private func end() {
        guard let process else { return }
        self.process = nil
        until = nil
        if process.isRunning { process.terminate() }
    }

    private func save(on: Bool) {
        settings.awakeActive = on
        settings.awakeUntil = until
    }
}
