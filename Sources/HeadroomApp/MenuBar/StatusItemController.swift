import AppKit
import HeadroomKit
import HeadroomSMC

/// A menu item that runs a closure when it's picked, so a menu is built where its choices are handled. Without one
/// it's a line of text, or the title of its `sub` menu.
@MainActor
final class MenuAction: NSMenuItem {
    private let run: (@MainActor () -> Void)?

    init(_ title: String, key: String = "", state: NSControl.StateValue = .off, enabled: Bool = true, tip: String? = nil, sub: NSMenu? = nil,
         _ run: (@MainActor () -> Void)? = nil) {
        self.run = run
        super.init(title: title, action: run == nil ? nil : #selector(fire), keyEquivalent: key)
        target = self
        self.state = state
        isEnabled = enabled
        toolTip = tip
        submenu = sub
    }

    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run?() }
}

extension NSMenu {
    /// A menu of `items`, without the nil ones. `autoenables` false leaves each item as enabled as it says it is.
    convenience init(_ items: [NSMenuItem?], autoenables: Bool = true) {
        self.init()
        autoenablesItems = autoenables
        self.items = items.compactMap(\.self)
    }
}

/// The single status item. Redraws only when its render key changes.
@MainActor
final class StatusItemController: NSObject {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let model: AppModel
    private let popover: PopoverController
    private let caffeinate: Caffeinate
    private let fans: FanControl
    private let updater: AppUpdater
    var openSettings: (() -> Void)?
    var openWelcome: (() -> Void)?
    /// What the item last drew: it's redrawn only when one of these changes.
    private struct Shown: Equatable {
        var items: [MenuBarProviderModel], fan: FanReadout?, runs: RunsMenuBarModel?, badge: Bool, dark: Bool, scale: CGFloat
    }
    private var shown: Shown?
    private var appearanceObservation: NSKeyValueObservation?

    init(model: AppModel, popover: PopoverController, caffeinate: Caffeinate, fans: FanControl, updater: AppUpdater) {
        self.model = model
        self.popover = popover
        self.caffeinate = caffeinate
        self.fans = fans
        self.updater = updater
        super.init()
        item.autosaveName = "Headroom"
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.update(force: true) }
            }
        }
        update()
    }

    func update(now: Date = Date(), force: Bool = false) {
        let presenter = model.presenter(now: now)
        let items = presenter.menuBarItems(model.paceInputs(), mode: model.settings.menuBarMode,
                                           enabled: model.settings.enabledProviders, majorOutage: model.majorOutages)
        guard let button = item.button else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let fan = fans.readout
        let settings = model.settings
        let runs = settings.taskTracking && settings.showRunsInMenuBar ? RunsPresenter(now: now).menuBar(model.taskRuns) : nil
        // The same rule as the popover banner: putting it off there clears the dot too.
        let badge = UpdateBannerRenderer.shows(updater)
        let next = Shown(items: items, fan: fan, runs: runs, badge: badge, dark: dark, scale: scale)
        guard force || next != shown else { return }
        shown = next
        let size = NSSize(width: StatusItemRenderer.width(items, fan: fan, runs: runs), height: StatusItemRenderer.height)
        // Touch the item only when something actually changed, and keep its width stable:
        // every relayout makes AppKit re-render the status button.
        if abs(item.length - (size.width + 8)) > 0.5 { item.length = size.width + 8 }
        // A finished CPU-rendered bitmap; AppKit only composites it.
        if let cg = StatusItemRenderer.renderBitmap(items, fan: fan, runs: runs, updateBadge: badge, size: size, dark: dark, scale: scale) {
            let image = NSImage(cgImage: cg, size: size)
            image.isTemplate = false
            button.image = image
        }
        let update = badge ? updater.state.version.map { "Headroom \($0) is available." } : nil
        let spoken = (items.map(\.spoken) + [runs?.spoken, fan?.spoken, update].compactMap(\.self)).joined(separator: " ")
        let label = spoken.isEmpty ? "Headroom" : spoken
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
        let tip: String? = update ?? (items.isEmpty ? "Headroom" : nil)
        if button.toolTip != tip { button.toolTip = tip }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            showMenu()
        } else if !popover.isShown, case let asking = runsAsking(), !asking.isEmpty {
            // A run waiting on an answer: open where the question is, on its own page when it's the only one.
            popover.show(relativeTo: sender, tab: PopoverRootView.runsTab, run: asking.count == 1 ? asking[0].id : nil)
        } else {
            popover.toggle(relativeTo: sender)
        }
    }

    /// The live runs waiting on you, while the Runs tab is there to show them.
    private func runsAsking(now: Date = Date()) -> [TaskRun] {
        model.settings.taskTracking ? model.taskRuns.filter { $0.needsInput && !$0.hidden && !$0.abandoned && $0.isActive(now: now) } : []
    }

    private func showMenu() {
        popover.close()
        let update = updateItem()
        item.menu = NSMenu([
            update, update == nil ? nil : .separator(),
            MenuAction("Open Headroom") { if let b = self.item.button { self.popover.show(relativeTo: b) } },
            MenuAction("Refresh Now", key: "r") { self.model.refreshNow() },
            .separator(),
            keepAwakeItem(), FanControl.macHasFans ? fanControlItem() : nil,
            .separator(),
            MenuAction("Settings…", key: ",") { self.openSettings?() },
            MenuAction("Welcome Tour…") { self.openWelcome?() },
            .separator(),
            NSMenuItem(title: "Quit Headroom", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
        item.button?.performClick(nil)
        item.menu = nil
    }

    // MARK: Updates

    /// Leads the menu while an update is on offer: one click installs it, and the line
    /// under it says what's happening once it's under way.
    private func updateItem() -> NSMenuItem? {
        guard let version = updater.state.version else { return nil }
        switch updater.state {
        case .downloading(_, let p): return MenuAction("Downloading Headroom \(version)" + (p.map { " · \(Int(($0 * 100).rounded()))%" } ?? "…"))
        case .installing: return MenuAction("Installing Headroom \(version)…")
        default: return MenuAction("Update to Headroom \(version) and Restart") { self.updater.installAndRelaunch() }
        }
    }

    // MARK: Keep awake

    private func keepAwakeItem() -> NSMenuItem {
        let now = Date(), on = caffeinate.isOn
        let modes = on ? caffeinate.modes : model.settings.awakeModes
        let reset = model.nextSessionReset(now: now)
        var items: [NSMenuItem?] = [
            MenuAction(on ? "Turn Off" : "Turn On · \(effective(model.settings.awakeDuration).title)") {
                if self.caffeinate.isOn { self.caffeinate.stop() } else { self.startAwake(self.model.settings.awakeDuration,
                    modes: self.model.settings.awakeModes) }
            },
            on ? MenuAction(caffeinate.until.map { "On until " + TimeFormat.shortDayTime($0, now: now, calendar: .current, locale: .current) }
                ?? "On until you turn it off", enabled: false) : nil,
            .separator(), .sectionHeader(title: "Prevent"),
        ]
        items += AwakeMode.allCases.map { mode in
            // At least one assertion stays on.
            MenuAction(mode.title, state: modes.contains(mode) ? .on : .off, enabled: modes != [mode], tip: "\(mode.help) (caffeinate \(mode.flag))") {
                self.toggleAwakeMode(mode)
            }
        }
        items += [.separator(), .sectionHeader(title: "For")]
        items += AwakeDuration.allCases.map { duration in
            // "Until the session resets" is only offered while one is running.
            guard duration != .sessionReset || reset != nil else { return nil }
            let until = duration == .sessionReset ? reset.map { " (\(TimeFormat.clock($0, calendar: .current, locale: .current)))" } : nil
            return MenuAction(duration.title + (until ?? ""), state: on && duration == model.settings.awakeDuration ? .on : .off) {
                self.startAwake(duration, modes: self.model.settings.awakeModes)
            }
        }
        return MenuAction("Keep Awake", state: on ? .on : .off, sub: NSMenu(items, autoenables: false))
    }

    private func startAwake(_ duration: AwakeDuration, modes: Set<AwakeMode>) {
        let duration = effective(duration)
        model.settings.awakeDuration = duration
        model.settings.awakeModes = modes
        caffeinate.start(modes: modes, until: duration.end(from: Date(), sessionReset: model.nextSessionReset()))
    }

    /// With no 5-hour session running there's nothing to wait for, so say it runs until turned off.
    private func effective(_ duration: AwakeDuration) -> AwakeDuration {
        duration == .sessionReset && model.nextSessionReset() == nil ? .indefinitely : duration
    }

    private func toggleAwakeMode(_ mode: AwakeMode) {
        let modes = model.settings.awakeModes.symmetricDifference([mode])
        guard !modes.isEmpty else { return }
        model.settings.awakeModes = modes
        // Changing what's held while on restarts caffeinate with the same end time.
        if caffeinate.isOn { caffeinate.start(modes: modes, until: caffeinate.until) }
    }

    // MARK: Fan control

    private func fanControlItem() -> NSMenuItem {
        let settings = model.settings
        let reading = fans.reading()
        let readout = [reading.temperature.map { "\(settings.fanSensor.title) \(Int($0.rounded())) °C" },
                       reading.speeds.isEmpty ? nil : reading.speeds.map { Int($0.rounded()).formatted() }.joined(separator: ", ") + " rpm"].compactMap(\.self)
        let status: NSMenuItem? = switch fans.state {
        case .needsApproval:
            MenuAction("Allow Headroom in Login Items…", tip: "Fan speeds need a small helper that runs as root. Turn on Headroom under Allow in the Background in System Settings → General → Login Items & Extensions.") {
                self.fans.openLoginItems()
            }
        case .failed(let reason): MenuAction(reason, enabled: false)
        case .off, .on: nil
        }
        /// Picking any of the curve's settings restarts the fans on it, without asking for approval again.
        func picked<T>(_ key: ReferenceWritableKeyPath<AppSettings, T>, _ value: T) {
            model.settings[keyPath: key] = value
            if fans.isOn { fans.start(interactive: false) }
        }
        func temperature(_ title: String, _ key: ReferenceWritableKeyPath<AppSettings, Int>, choices: [Int], allowed: @escaping (Int) -> Bool,
            help: String) -> NSMenuItem {
            let value = settings[keyPath: key]
            return MenuAction("\(title): \(value) °C", tip: help, sub: NSMenu(choices.map { choice in
                MenuAction("\(choice) °C", state: choice == value ? .on : .off, enabled: allowed(choice)) { if allowed(choice) { picked(key, choice) } }
            }, autoenables: false))
        }
        return MenuAction("Fan Control", state: fans.state == .on ? .on : fans.isOn ? .mixed : .off, sub: NSMenu([
            MenuAction(fans.isOn ? "Turn Off" : "Turn On · \(settings.fanMinTemp)–\(settings.fanMaxTemp) °C") {
                if self.fans.isOn { self.fans.stop() } else { self.fans.start() }
            },
            status,
            readout.isEmpty ? nil : MenuAction(readout.joined(separator: " · "), enabled: false),
            .separator(),
            MenuAction("Sensor: \(settings.fanSensor.title)", tip: "The temperature the fan curve follows.", sub: NSMenu(FanSensor.allCases.map { sensor in
                MenuAction(sensor.title, state: sensor == settings.fanSensor ? .on : .off, tip: sensor.help) { picked(\.fanSensor, sensor) }
            }, autoenables: false)),
            temperature("Min Temperature", \.fanMinTemp, choices: AppSettings.fanMinTempChoices, allowed: { $0 < self.model.settings.fanMaxTemp },
                        help: "Fans run at their lowest speed here and speed up as it gets hotter. Below it, macOS runs them."),
            temperature("Max Temperature", \.fanMaxTemp, choices: AppSettings.fanMaxTempChoices, allowed: { $0 > self.model.settings.fanMinTemp },
                        help: "Fans run at full speed from here."),
        ], autoenables: false))
    }
}
