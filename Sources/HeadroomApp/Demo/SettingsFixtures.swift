import Foundation
import HeadroomKit

/// A Settings page in one state, for `--render settings` and the layout tests. `worst` fills every page as far as it
/// goes: three tools signed in under long emails, everything on, and the longest things Headroom has to say.
@MainActor
struct SettingsFixture {
    var name: String
    var section: SettingsView.Section
    var runsPage = SettingsView.RunsPage.connect
    var update = AppUpdater.State.upToDate
    var facts = AppFacts()
    var configure: (AppSettings) -> Void = { _ in }
    var prepare: (SettingsView) -> Void = { _ in }

    func view(_ settings: AppSettings) -> SettingsView {
        settings.alwaysShowSessionTimer = true
        configure(settings)
        let view = SettingsView(settings: settings, model: nil, updater: AppUpdater(settings: settings, preview: update), preview: facts)
        view.select(section, animated: false)
        view.runsPage = runsPage
        prepare(view)
        return view
    }

    static var worst: [SettingsFixture] {
        [
            full("general", .general), full("menubar", .menuBar), full("card", .card), full("session", .session),
            full("notifications", .notifications) { $0.notifyStatus = ("Notifications are off in System Settings.", true) },
            full("notifications-ask", .notifications) { $0.notifyStatus = ("macOS asks the first time you turn one on.", false) },
            full("advanced", .advanced) { $0.cli = (true, false) },
            full("runs", .runs) { $0.setup = connected; $0.setupMessage = nil },
            full("runs-changed", .runs) {
                $0.setup = connected
                let file = "\(NSHomeDirectory())/.config/claude-work/settings.json"
                $0.setupMessage = ("Installed Headroom hooks in \(file) (backup: \(file).headroom-backup).", false)
            },
            full("runs-failed", .runs) {
                $0.setup = partly
                $0.setupMessage = ("Could not write \(NSHomeDirectory())/.config/claude-work/settings.json: You don’t have permission to save the file “settings.json” in the folder “claude-work”.", true)
            },
            full("runs-alerts", .runs, page: .alerts), full("runs-layout", .runs, page: .layout),
            full("sync", .sync),
            full("sync-connecting", .sync, sync: .starting),
            full("sync-waiting", .sync, sync: .waiting(Date().addingTimeInterval(-26 * 3600))),
            full("sync-notready", .sync, sync: .unavailable(.notReady)),
            full("sync-full", .sync, sync: .failed("Your iCloud storage is full, so nothing new syncs.")),
            full("sync-unsigned", .sync, sync: .unavailable(.unsignedBuild)),
            full("sync-signedout", .sync, sync: .unavailable(.noAccount)),
            full("sync-unreachable", .sync, sync: .unavailable(.couldNotDetermine)),
            full("sync-failed", .sync, sync: .failed("Couldn't save to iCloud. Headroom will try again.")),
            // Two accounts, as most people have; the second's email isn't known, and sync was on once.
            SettingsFixture(name: "sync-off", section: .sync, facts: AppFacts(readings: accounts(["ada.lovelace@example.com", nil]))) {
                $0.syncSince = Demo.now
            },
        ]
    }

    private static func full(_ name: String, _ section: SettingsView.Section, page: SettingsView.RunsPage = .connect,
                             sync: CloudPublisher.Status = .synced(Date().addingTimeInterval(-3 * 3600)),
                             _ prepare: @escaping (SettingsView) -> Void = { _ in }) -> SettingsFixture {
        SettingsFixture(name: name, section: section, runsPage: page, facts: AppFacts(readings: longAccounts, sync: sync, ratesAsOf: "2026-10-18"),
                        configure: turnEverythingOn, prepare: prepare)
    }

    static var longAccounts: [Provider: LimitReading] {
        accounts(["margaret.hamilton@engineering.example.com", "margaret.hamilton+codex@example.org", "margaret.elaine.hamilton.lighthouse@example.net"])
    }

    /// The mockups' readings signed in as `emails`, in the providers' order, on plans with the longest names.
    static func accounts(_ emails: [String?]) -> [Provider: LimitReading] {
        let plans = [PlanCatalog.claude(subscriptionType: "enterprise", rateLimitTier: nil), PlanCatalog.codex(planType: "business"),
                     PlanCatalog.gemini(.ultra20x)]
        let inputs = [Demo.claudeMockup(now: Demo.now), Demo.codexMockup(now: Demo.now), Demo.geminiMockup(now: Demo.now)]
        var readings: [Provider: LimitReading] = [:]
        for ((email, plan), input) in zip(zip(emails, plans), inputs) {
            var reading = input.reading
            reading?.accountEmail = email
            reading?.plan = plan
            readings[input.provider] = reading
        }
        return readings
    }

    static func turnEverythingOn(_ settings: AppSettings) {
        settings.enabledProviders = Set(Provider.allCases)
        settings.showPercentInMenuBar = true
        for kind in NotificationKind.allCases { settings.setNotifies(kind, true) }
        settings.syncEnabled = true
        settings.syncSince = Demo.now
        settings.syncTaskNames = true
        settings.syncQuestionText = true
        settings.showOtherMacsRuns = true
        settings.runQuietAfter = AppSettings.runQuietChoices.last!
    }

    /// Every harness connected; or one with its hooks half there and one without any.
    private static let connected = agents { _ in 6 }, partly = agents { $0 == .codex ? 0 : 4 }

    private static func agents(installed: (AgentHarness) -> Int) -> AgentSetupState {
        var state = AgentSetupState.read()
        state.binary = "/usr/local/bin/headroom"
        for i in state.harnesses.indices {
            let h = state.harnesses[i].harness, folder = h == .codex ? "~/.config/codex-work" : "~/.config/claude-work"
            state.harnesses[i].present = true
            state.harnesses[i].hooks.path = "\(folder)/\(h == .codex ? "hooks" : "settings").json"
            state.harnesses[i].hooks.installedEvents = installed(h)
            state.harnesses[i].hooks.totalEvents = 6
            state.harnesses[i].hooks.enforcing = true
            state.harnesses[i].hooks.lastEventAt = Date().addingTimeInterval(-3 * 3600)
            state.harnesses[i].instructions.path = "\(folder)/\(h == .codex ? "AGENTS" : "CLAUDE").md"
            state.harnesses[i].instructions.present = installed(h) == 6
        }
        return state
    }
}
