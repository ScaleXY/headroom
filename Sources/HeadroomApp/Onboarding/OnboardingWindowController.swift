import AppKit
import HeadroomKit
import ServiceManagement

/// The welcome window: five short steps that set Headroom up the way the user wants it.
/// Every choice applies the moment it's made, so the menu bar changes behind the window.
@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private let settings: AppSettings
    private let view: OnboardingView
    /// Called once the user finishes (true) or closes the window (false).
    var onFinish: ((_ completed: Bool) -> Void)?

    init(settings: AppSettings, model: AppModel) {
        self.settings = settings
        view = OnboardingView(settings: settings) { [weak model] p in ProviderStatusLine.state(p, model: model) }
        super.init(window: NSWindow(view, title: "Welcome to Headroom"))
        window?.delegate = self
        view.finish = { [weak self] in
            guard let self else { return }
            // Told once, and with the window gone.
            let done = onFinish
            onFinish = nil
            close()
            done?(true)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(step: Int = 0) {
        view.go(to: step, animated: false)
        present(view)
    }

    /// Model changed (a reading arrived): provider statuses may have changed.
    func refresh() {
        syncAppearance(settings)
        view.needsDisplay = true
    }

    /// Closing early still counts: the defaults are sensible, and Settings has everything.
    func windowWillClose(_ notification: Notification) {
        settings.onboardingCompleted = true
        onFinish?(false)
    }
}

// MARK: - The drawn view

@MainActor
final class OnboardingView: SettingsCanvas {
    static let size = NSSize(width: 800, height: 580)
    static let steps: [(name: String, title: String, body: String)] = [
        ("Welcome", "Room to spare,\nat a glance.", "Headroom compares what's left of your Claude, Codex and Gemini allowance with the time left until it renews, and tells you whether to use more, keep going, or ease off."),
        ("Providers", "What do you use?", "Pick the tools to keep an eye on. Headroom reads limits from the apps you're already signed in to. Nothing is sent anywhere."),
        ("Menu bar", "Shape your menu bar.", "Five cells per tool: blue means room to spare, white means on track, amber and rose mean slow down. The preview on the left updates as you choose."),
        ("5-hour sessions", "Never get cut off\nmid-session.", "The 5-hour session is the limit you hit first. Headroom forecasts it, warns you in time, and tells you when it's back."),
        ("Ready", "You're all set.", "Headroom lives in your menu bar. Click it for the full picture, or right-click any card to share it. Everything here is in Settings too."),
    ]

    var finish: (() -> Void)?
    private var step = 0
    private var last: Bool { step == Self.steps.count - 1 }
    private var installCLI = CLIInstaller.bundledCLI != nil
    private var launchAtLogin: Bool

    init(settings: AppSettings, providerState: @escaping (Provider) -> ProviderStatusLine.State?) {
        launchAtLogin = SMAppService.mainApp.status == .enabled || !settings.onboardingCompleted
        super.init(settings: settings, size: Self.size, providerState: providerState)
        segmentGap = 18
    }

    required init?(coder: NSCoder) { fatalError() }

    func go(to s: Int, animated: Bool = true) {
        let target = min(max(s, 0), Self.steps.count - 1)
        guard target != step || !animated else { return }
        if animated { crossfade() }
        step = target
        hovered = nil
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: advance() // return, enter
        case 123: if step > 0 { go(to: step - 1) } // ←
        case 124: if !last { advance() } // →
        default: super.keyDown(with: event)
        }
    }

    private var canContinue: Bool { step != 1 || !settings.enabledProviders.isEmpty }

    private func askForAlerts() {
        if [.sessionWarning, .sessionReset, .weeklyTight].contains(where: settings.notifies) { Notifier.requestAuthorization() }
    }

    private func advance() {
        guard !last else { return finishSetup() }
        guard canContinue else { return NSSound.beep() }
        if step == 3 { askForAlerts() }
        go(to: step + 1)
    }

    private func finishSetup() {
        if launchAtLogin {
            try? SMAppService.mainApp.register()
        } else if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
        }
        if installCLI { _ = CLIInstaller.install() }
        askForAlerts()
        finish?()
    }

    // MARK: Drawing

    override func drawContent() {
        surface(light: CGPoint(x: bounds.maxX, y: bounds.minY), radii: CGSize(width: 520, height: 300), (0.035, 0.9))
        let stage = CGRect(x: 12, y: 12, width: 340, height: bounds.height - 24)
        Stage(rect: stage, settings: settings, t: t, ctx: ctx).draw(step: step)

        x = stage.maxX + 44
        w = bounds.maxX - 44 - x
        let page = Self.steps[step]
        header("STEP \(step + 1) OF \(Self.steps.count) · \(page.name)", page.title, page.body, gap: 24)
        rowStep = step == 3 ? 47 : 50
        switch step {
        case 0: welcome()
        case 1: providers()
        case 2: menuBarControls(modes: [.both, .mostUrgent])
        case 3: session()
        default: ready()
        }
        navigation(mid: bounds.maxY - 34 - 17)
    }

    private func welcome() {
        let items: [(PacingState, String, String)] = [
            (.plenty, "Plenty available", "Use more. It renews before you'd run out."),
            (.onPace, "On track", "Keep going. It lasts to the renewal."),
            (.tight, "Getting tight", "Ease off a little to make it."),
            (.veryTight, "Very tight", "Slow down, or it runs out early."),
        ]
        for (state, name, line) in items {
            let c = t.pacing(state), cell = rounded(CGRect(x: x, y: y + 3, width: 26, height: 14), 4.5)
            ctx.glow(cell, color: c.glow, blur: 8, base: c.bottom)
            ctx.fillVertical(cell, c.top, c.bottom)
            ctx.text(name, F.sf(13, 650), t.ink, x: x + 40, mid: y + 10)
            ctx.text(line, F.sf(12.5), t.muted, x: x + 40, mid: y + 28)
            y += 48
        }
    }

    private func providers() {
        providerCards(height: 70, gap: 12, keepOne: false)
        if settings.enabledProviders.isEmpty { ctx.text("Choose at least one to continue.", F.sf(12, 500), t.amber, x: x + 2, mid: y + 8) }
    }

    private func session() {
        warningPicker()
        label("ON EACH CARD")
        segmented(SessionDetail.allCases, { $0 == .detailed ? "Detailed with forecast" : "Compact" }, \.sessionDetail)
        sessionAlerts()
        toggle("Notify me when the week gets tight", "When it turns amber or rose.", .weeklyTight)
    }

    private func ready() {
        toggle("Open at login", "Headroom starts quietly with your Mac.", on: launchAtLogin) { [unowned self] in launchAtLogin.toggle() }
        if CLIInstaller.bundledCLI != nil {
            toggle("Add the headroom command", "Your week in Terminal, prompts and tmux.", on: installCLI) { [unowned self] in installCLI.toggle() }
        }
        y += 6
        appearancePicker()
    }

    private func navigation(mid: CGFloat) {
        // Progress: the meter fills a cell per step, in the meter-H colors.
        for i in Self.steps.indices {
            let shape = rounded(CGRect(x: x + CGFloat(i) * 17, y: mid - 4, width: 13, height: 8), 3)
            if i <= step {
                // The pearl cell needs ink on a light window to be seen.
                let c = (!t.isDark && i == 2) ? rgb(0x50535B) : rgb(HeadroomMark.cellColors[i])
                ctx.fill(shape, c, shadow: c.fade(0.6), blur: 6)
                ctx.fill(shape, c)
            } else {
                ctx.fill(shape, t.tint(0.10, 0.09))
            }
        }
        let next = button(last ? "Start using Headroom" : step == 0 ? "Get started" : "Continue", right: x + w, mid: mid, style: .primary,
                          enabled: canContinue, height: 34) { [unowned self] in advance() }
        if step > 0 { button("Back", right: next.minX - 8, mid: mid, style: .plain, height: 34) { [unowned self] in go(to: step - 1) } }
    }
}
