import AppKit
import ServiceManagement
import HeadroomKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: AppSettings!
    private var model: AppModel!
    private var popover: PopoverController!
    private var statusItem: StatusItemController!
    private var caffeinate: Caffeinate!
    private var fans: FanControl!
    private var settingsWindow: SettingsWindowController?
    private var onboarding: OnboardingWindowController?
    private var updater: AppUpdater!

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings = AppSettings()
        model = AppModel(settings: settings)
        updater = AppUpdater(settings: settings)
        popover = PopoverController(model: model, updater: updater)
        caffeinate = Caffeinate(settings: settings)
        fans = FanControl(settings: settings)
        statusItem = StatusItemController(model: model, popover: popover, caffeinate: caffeinate, fans: fans, updater: updater)
        popover.openSettings = { [weak self] in self?.showSettings() }
        popover.openSettingsSection = { [weak self] in self?.showSettings(section: $0) }
        statusItem.openSettings = popover.openSettings
        statusItem.openWelcome = { [weak self] in self?.showOnboarding() }
        model.publisher.onStatus = { [weak self] in self?.settingsWindow?.refresh() }
        model.onChange = { [weak self] in self?.redraw() }
        settings.onChange = { [weak self] in
            self?.model.settingsChanged()
            self?.fans.updateReadout()
        }
        fans.onChange = { [weak self] in self?.statusItem.update() }
        updater.onChange = { [weak self] in self?.redraw() }
        updater.onFocus = { [weak self] in self?.showSettings(section: SettingsView.Section.updates.rawValue) }
        model.start()
        updater.start()
        caffeinate.restore()
        fans.restore()
        // First launch (or `--welcome`): the welcome window, once the menu bar item is in place.
        let args = ProcessInfo.processInfo.arguments
        if !settings.onboardingCompleted || args.contains("--welcome") {
            let step = args.value("--welcome-step").flatMap(Int.init) ?? 0
            after(1) { self.showOnboarding(step: step) }
        }
        runTestHooks(args)
    }

    /// Switches for measurements, screenshots and update tests: `open Headroom.app --args --open-popover`.
    private func runTestHooks(_ args: [String]) {
        // `--cycle-popover` opens for 10 s every 30 s (memory soak).
        if args.contains("--cycle-popover") {
            _ = Timer.onMain(every: 30, in: .default) { [self] in
                guard statusItem.item.button != nil else { return }
                settings.lastTab = (settings.lastTab + 1) % 2
                showPopover()
                after(10) { self.popover.close() }
            }
        }
        // `--open-settings [--settings-section N]`.
        if args.contains("--open-settings") {
            after(2) { self.settingsController().show(section: args.value("--settings-section").flatMap(Int.init)) }
        }
        // `--check-updates [--install-update]` checks at once and, with the second flag, takes the
        // update the way the button does.
        if args.contains("--check-updates") {
            if args.contains("--install-update") {
                updater.onChange = { [self] in
                    redraw()
                    switch updater.state {
                    case .available, .ready: updater.installAndRelaunch()
                    default: break
                    }
                }
            }
            after(2) {
                self.showSettings(section: SettingsView.Section.updates.rawValue)
                self.updater.checkNow()
            }
        }
        if args.contains("--register-login-item") { try? SMAppService.mainApp.register() }
        // `--open-popover [--tab 1] [--open-after SECONDS] [--close-after SECONDS]`.
        if args.contains("--open-popover") {
            if let tab = args.value("--tab").flatMap(Int.init) { settings.lastTab = tab }
            after(args.value("--open-after").flatMap(Double.init) ?? 3) {
                self.showPopover()
                if let seconds = args.value("--close-after").flatMap(Double.init) { self.after(seconds) { self.popover.close() } }
            }
        }
    }

    private func after(_ seconds: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(body) }
    }

    /// The model or the updater changed.
    private func redraw() {
        statusItem.update()
        popover.refresh()
        onboarding?.refresh()
        settingsWindow?.refresh()
    }

    private func showPopover() {
        if let button = statusItem.item.button { popover.show(relativeTo: button) }
    }

    /// `headroom://open`: a click on a desktop widget opens the popover.
    func application(_ application: NSApplication, open urls: [URL]) {
        // Launched by the click itself: the status item isn't there yet, and the app opens as usual.
        if urls.contains(where: { $0.scheme == "headroom" }), statusItem != nil { showPopover() }
    }

    private func showOnboarding(step: Int = 0) {
        if onboarding == nil {
            let controller = OnboardingWindowController(settings: settings, model: model)
            controller.onFinish = { [weak self] completed in
                guard let self else { return }
                onboarding = nil
                settingsWindow?.refresh()
                // Show where Headroom lives.
                if completed { after(0.35) { self.showPopover() } }
            }
            onboarding = controller
        }
        onboarding?.show(step: step)
    }

    /// Opens Settings on `section`; Runs opens on Connect your agents.
    private func showSettings(section: Int? = nil) {
        if section == SettingsView.Section.runs.rawValue { settingsController().showRunsSetup() } else { settingsController().show(section: section) }
    }

    private func settingsController() -> SettingsWindowController {
        if let settingsWindow { return settingsWindow }
        let controller = SettingsWindowController(settings: settings, model: model, updater: updater)
        controller.view.openWelcome = { [weak self] in self?.showOnboarding() }
        settingsWindow = controller
        return controller
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        caffeinate.suspendForQuit()
        fans.suspendForQuit()
        Task { @MainActor in
            await model.flushOnQuit()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension [String] {
    /// The argument after `flag`.
    func value(_ flag: String) -> String? {
        firstIndex(of: flag).flatMap { $0 + 1 < count ? self[$0 + 1] : nil }
    }
}
