import AppKit
import HeadroomKit

/// What the welcome window and Settings show of the running app.
struct AppFacts {
    var readings: [Provider: LimitReading] = [:]
    var faults: [Provider: Fault] = [:]
    var sync = CloudPublisher.Status.off
    /// The date of the API rates in use.
    var ratesAsOf: String?
}

extension AppModel {
    var facts: AppFacts {
        AppFacts(readings: faults.compactMapValues(\.lastGood), faults: faults.compactMapValues(\.fault), sync: publisher.status,
                 ratesAsOf: pricingEngine.asOf)
    }
}

/// What the welcome window and Settings have in common: a page of drawn controls that write
/// through to `AppSettings` at once.
@MainActor
class SettingsCanvas: CanvasControlView {
    let settings: AppSettings
    private(set) weak var model: AppModel?
    private let preview: AppFacts?
    var facts: AppFacts { preview ?? model?.facts ?? AppFacts() }

    /// `preview` stands in for the running app in drawn previews and tests.
    init(settings: AppSettings, size: NSSize, model: AppModel?, preview: AppFacts? = nil) {
        self.settings = settings
        self.model = model
        self.preview = preview
        super.init(frame: NSRect(origin: .zero, size: size))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// An alert was just switched on.
    func alertTurnedOn() {}

    // MARK: Page

    /// The window's surface, lit from `light`.
    func surface(light: CGPoint, radii: CGSize, _ alpha: (dark: CGFloat, light: CGFloat)) {
        ctx.fill(bounds, t.hex(0x15161A, 0xF2F2F5))
        ctx.fillRadial(in: rectangle(bounds), center: light, radii: radii, color: white(t.isDark ? alpha.dark : alpha.light), fadeAt: 0.8)
    }

    /// A page's eyebrow, title and body; the controls begin under them.
    func header(_ eyebrow: String, _ title: String, _ body: String, gap: CGFloat) {
        text(eyebrow.uppercased(), F.mono(10, 600), t.muted, x: x, mid: 52, kern: 1.1)
        y = 74
        paragraph(TextBlock(title, F.sf(27, 700), t.ink, width: w, lineHeight: 32, kern: -0.6))
        y += 10
        paragraph(TextBlock(body, F.sf(13.5), t.muted, width: w, lineHeight: 19.5))
        y += gap
    }

    // MARK: Controls for a setting

    /// A switch for the setting at `key`; `offWithout` is what it needs to show as on at all.
    func toggle(_ title: String, _ detail: String, _ key: ReferenceWritableKeyPath<AppSettings, Bool>, enabled: Bool = true,
                offWithout needs: Bool = true) {
        toggle(title, detail, on: needs && settings[keyPath: key], enabled: enabled && needs) { [settings] in settings[keyPath: key].toggle() }
    }

    /// Switches `kinds` together; the first says whether they're on.
    func toggle(_ title: String, _ detail: String, _ kinds: NotificationKind..., enabled: Bool = true) {
        toggle(title, detail, on: settings.notifies(kinds[0]), enabled: enabled) { [weak self, settings] in
            let on = !settings.notifies(kinds[0])
            for kind in kinds { settings.setNotifies(kind, on) }
            if on { self?.alertTurnedOn() }
        }
    }

    func segmented<V: Hashable>(_ options: [V], _ title: (V) -> String, _ key: ReferenceWritableKeyPath<AppSettings, V>, enabled: Bool = true,
                                gap: CGFloat? = nil) {
        segmented(options, title, selected: settings[keyPath: key], enabled: enabled, gap: gap) { [settings] in settings[keyPath: key] = $0 }
    }

    func providerCards(height: CGFloat, gap: CGFloat, keepOne: Bool) {
        for p in Provider.allCases {
            let on = settings.enabledProviders.contains(p)
            providerCard(p, on: on, status: ProviderStatusLine.text(p, facts, enabled: on), height: height) { [settings] in
                // Keep at least one: an empty menu bar item helps no one.
                if keepOne, settings.enabledProviders == [p] { return NSSound.beep() }
                settings.enabledProviders.formSymmetricDifference([p])
            }
            y += gap
        }
    }

    func appearancePicker() {
        label("APPEARANCE")
        segmented(AppAppearance.allCases, \.title, \.appearance)
    }

    func menuBarControls(modes: [MenuBarMode]) {
        if settings.enabledProviders.count > 1 {
            label("SHOW")
            // Set up again, the choice may be one that isn't offered here: the first is what it falls back to.
            segmented(modes, \.title, selected: modes.contains(settings.menuBarMode) ? settings.menuBarMode : modes.first) { [settings] in settings.menuBarMode = $0 }
        }
        label("THE METER TRACKS")
        segmented(MeterFocus.allCases, \.title, \.meterFocus)
        toggle("Show the percentage", "82% beside each meter.", \.showPercentInMenuBar)
        toggle("Always show the 5-hour timer", "Otherwise it appears once the session is nearly used.", \.alwaysShowSessionTimer)
    }

    func warningPicker(gap: CGFloat? = nil) {
        label("WARN ME AT")
        let choices = AppSettings.sessionWarnChoices
        let nearest = choices.min { abs($0 - settings.sessionWarnAt) < abs($1 - settings.sessionWarnAt) }
        segmented(choices, { "\(percent($0)) used" }, selected: nearest, gap: gap) { [settings] in settings.sessionWarnAt = $0 }
    }

    func sessionAlerts() {
        toggle("Notify me near the limit", "At your warning level, and when you hit it.", .sessionWarning, .sessionLimit)
        toggle("Notify me when it's back", "The moment a used-up session resets.", .sessionReset)
    }
}

/// "75%"
func percent(_ f: Double) -> String { "\(Int((f * 100).rounded()))%" }

/// The controller of a window that is all one canvas, with the title bar's buttons over it.
@MainActor
class CanvasWindowController<View: SettingsCanvas>: NSWindowController, NSWindowDelegate {
    let view: View

    init(_ view: View, title: String, style: NSWindow.StyleMask = []) {
        self.view = view
        let frame = NSRect(origin: .zero, size: view.frame.size)
        let window = NSWindow(contentRect: frame, styleMask: style.union([.titled, .closable, .fullSizeContentView]), backing: .buffered,
                              defer: false)
        super.init(window: window)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = title
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        // A plain container: the drawn view is layer-backed and sets its own contents (see PopoverController).
        let container = NSView(frame: frame)
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        window.contentView = container
        window.center()
        window.delegate = self
        syncAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func present() {
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(view)
    }

    /// Settings or readings changed elsewhere.
    func refresh() {
        syncAppearance()
        view.needsDisplay = true
    }

    func syncAppearance() {
        let appearance = view.settings.appearance.nsAppearance
        if window?.appearance != appearance { window?.appearance = appearance }
    }
}
