import AppKit
import HeadroomCore
import HeadroomKit
import ServiceManagement
import UserNotifications

/// Settings: drawn like the welcome window. A sidebar of sections, the choices in the middle, and a
/// live preview on the right. Every control writes through to `AppSettings` at once.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let settings: AppSettings
    private let view: SettingsView
    /// The drawn image was dropped on close; the controller stays so the section is remembered.
    private var released = false
    var openWelcome: (() -> Void)? {
        get { view.openWelcome }
        set { view.openWelcome = newValue }
    }

    init(settings: AppSettings, model: AppModel, updater: AppUpdater) {
        self.settings = settings
        view = SettingsView(settings: settings, model: model, updater: updater)
        super.init(window: NSWindow(view, title: "Headroom Settings", style: .miniaturizable))
        window?.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(section: Int? = nil) {
        let all = SettingsView.Section.allCases
        if let section { view.select(all[min(max(section, 0), all.count - 1)], animated: false) }
        if released {
            // Draw now, so the window never comes up empty.
            released = false
            view.updateLayer()
            view.needsDisplay = true
        }
        present(view)
    }

    /// Opens on Runs › Connect your agents (the Runs tab's empty state leads here).
    func showRunsSetup() {
        view.select(.runs, animated: false)
        view.runsPage = .connect
        show()
    }

    /// Settings or readings changed elsewhere.
    func refresh() {
        syncAppearance(settings)
        view.syncFields()
        if !released { view.needsDisplay = true }
    }

    func windowWillClose(_ notification: Notification) {
        released = true
        // After the close animation, which may still show the image; skipped if reopened by then.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, released, window?.isVisible != true else { return }
            view.releaseBacking()
            Memory.relieve()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        view.refreshStatuses()
    }
}

// MARK: - The drawn view

@MainActor
final class SettingsView: SettingsCanvas, NSTextFieldDelegate {
    static let size = NSSize(width: 968, height: 640)
    static let sidebarWidth: CGFloat = 212

    /// Raw values are the order sections were added (renders and `--settings-section` use them);
    /// `sidebar` is the order they're listed in.
    enum Section: Int, CaseIterable, Hashable {
        case general, menuBar, card, session, notifications, sync, advanced, updates, runs

        static let sidebar: [Section] = [.general, .menuBar, .card, .session, .notifications, .runs, .sync, .advanced, .updates]

        struct Page {
            var name: String, symbol: String
            /// Tile gradient, top to bottom: the pacing colors where they fit, quiet graphite elsewhere.
            var tile: (UInt32, UInt32)
            var title: String, body: String
        }

        var page: Page {
            switch self {
            case .general: Page(name: "General", symbol: "gearshape.fill", tile: (0x9A9CA5, 0x5F626B), title: "The essentials.",
                                body: "Which tools Headroom watches, how it looks, and how it starts.")
            case .menuBar: Page(name: "Menu Bar", symbol: "menubar.rectangle", tile: (0x64A8FF, 0x2270F0), title: "Shape your menu bar.",
                                body: "Five cells per tool: blue means room to spare, white means on track, amber and rose mean slow down.")
            case .card: Page(name: "Limits card", symbol: "chart.xyaxis.line", tile: (0x9B95FF, 0x5B52E6), title: "Your Limits card.",
                             body: "The week's meter and graph, with each 5-hour session underneath. Keep what you read, hide what you don't.")
            case .session: Page(name: "5-Hour Session", symbol: "timer", tile: (0xFFCB55, 0xE99200), title: "Never get cut off\nmid-session.",
                                body: "Pick when the session starts warning. From there it turns amber, counts down in the menu bar and can let you know.")
            case .notifications: Page(name: "Notifications", symbol: "bell.badge.fill", tile: (0xFF6F86, 0xDD2448), title: "Only what's worth a ping.",
                                      body: "Each alert fires once per session or week. Headroom never repeats itself.")
            case .sync: Page(name: "iPhone & Watch", symbol: "iphone", tile: (0x5AC8FA, 0x1E88E5), title: "Your headroom,\nin your pocket.",
                             body: "These readings on iPhone, iPad and Apple Watch, with widgets, complications and a Live Activity.")
            case .advanced: Page(name: "Advanced", symbol: "terminal.fill", tile: (0x6E7480, 0x33373F), title: "Fine-tuning.",
                                 body: "Plan prices and your Google AI plan, the command-line tool, and where to find the CLIs.")
            case .updates: Page(name: "Updates", symbol: "arrow.down", tile: (0x5ED88A, 0x1DA653), title: "Always the latest.",
                                body: "Headroom updates in place and reopens where it was. Your settings and history stay put.")
            case .runs: Page(name: "Runs", symbol: "list.bullet.indent", tile: (0x5FD6C8, 0x149E8E), title: "Keep an eye on\nlong agent runs.",
                             body: "What your agents are running, how far along, what needs you and what failed.")
            }
        }
    }

    /// Runs splits in three: setting agents up, what to be told about, and how runs look.
    enum RunsPage: String, CaseIterable { case connect = "Connect your agents", alerts = "Alerts", layout = "Layout" }

    var runsPage: RunsPage = .connect {
        didSet { if runsPage != oldValue { needsDisplay = true } }
    }

    private weak var model: AppModel?
    private let updater: AppUpdater
    var openWelcome: (() -> Void)?
    private var section: Section = .general
    // Never empty: an empty TextBlock throws when drawn, and the permission check answers later.
    private var notifyStatus = "Checking notification permission…"
    private var cliStatus = ""
    private var cliMessage: String?
    /// Plan prices, then CLI paths: the order Advanced lists them in.
    private var prices: [SettingsField] = [], paths: [SettingsField] = []
    /// Agent setup (Runs › Connect your agents), read when Settings comes forward and after each change.
    private var setup = AgentSetupState.read()
    private var setupMessage: (text: String, failed: Bool)?

    init(settings: AppSettings, model: AppModel?, updater: AppUpdater) {
        self.model = model
        self.updater = updater
        super.init(settings: settings, size: Self.size) { [weak model] p in ProviderStatusLine.state(p, model: model) }
        x = Self.sidebarWidth + 36
        w = stage.minX - 36 - x
        addFields()
        refreshStatuses()
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ s: Section, animated: Bool = true) {
        guard s != section else { return }
        window?.makeFirstResponder(self)
        if animated { crossfade() }
        section = s
        hovered = nil
        for field in prices + paths { field.isHidden = s != .advanced }
        needsDisplay = true
    }

    // MARK: Input

    override func perform(_ region: Region) {
        if !(region.id.base is Section) { window?.makeFirstResponder(self) }
        super.perform(region)
    }

    override func keyDown(with event: NSEvent) {
        let all = Section.sidebar
        let i = all.firstIndex(of: section) ?? 0
        switch event.keyCode {
        case 125: select(all[min(i + 1, all.count - 1)]) // ↓
        case 126: select(all[max(i - 1, 0)]) // ↑
        case 13 where event.modifierFlags.contains(.command): window?.performClose(nil) // ⌘W
        default: super.keyDown(with: event)
        }
    }

    override func alertTurnedOn() {
        Notifier.requestAuthorization { [weak self] _ in self?.refreshStatuses() }
    }

    // MARK: Statuses

    func refreshStatuses() {
        setup = .read()
        Task {
            let status = await CLIInstaller.status()
            cliStatus = [cliMessage, status].compactMap { $0 }.joined(separator: " ")
            needsDisplay = true
        }
        guard Notifier.available else {
            notifyStatus = "Alerts need Headroom.app; this build runs on its own."
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let status = s.authorizationStatus
            Task { @MainActor in
                self.notifyStatus = switch status {
                case .denied: "Notifications are off for Headroom in System Settings."
                case .notDetermined: "macOS asks for permission the first time you turn one on."
                default: "Allowed in System Settings."
                }
                self.needsDisplay = true
            }
        }
    }

    // MARK: Text fields (Advanced)

    private static let cliTools = ["claude", "codex", "agy"]

    private func addFields() {
        let top = controlsTop(.advanced)
        // Providers with a cost to set a plan price against. Antigravity keeps no token logs Headroom
        // can price, so Gemini gets a plan choice instead.
        prices = [Provider.claude, .codex].enumerated().map { i, p in
            let field = SettingsField(well: CGRect(x: x + w - 104, y: top + 18 + CGFloat(i) * 40, width: 104, height: 30), prefix: "$")
            field.read = { [settings, weak model] in
                let list = model?.faults[p]?.lastGood?.plan?.monthlyPriceUSD ?? 0
                return (settings.planPriceOverride(p).map { String(format: "%.0f", $0) }, list > 0 ? "\(Int(list)) list" : "list price")
            }
            field.write = { [settings] text in
                // "nan", "inf", zero or a negative price is no price: the field clears and the plan's own applies.
                let price = Double(text.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces))
                settings.setPlanPriceOverride(price.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }, for: p)
            }
            return field
        }
        paths = Self.cliTools.enumerated().map { i, tool in
            let field = SettingsField(well: CGRect(x: x + 62, y: top + 290 + CGFloat(i) * 40, width: w - 62 - 92, height: 30))
            field.read = { [settings] in (settings.cliPath(tool).map { ($0 as NSString).abbreviatingWithTildeInPath }, "Found automatically") }
            field.write = { [settings] text in
                let path = text.trimmingCharacters(in: .whitespaces)
                settings.setCLIPath(path.isEmpty ? nil : (path as NSString).expandingTildeInPath, for: tool)
            }
            return field
        }
        for field in prices + paths {
            field.delegate = self
            field.isHidden = true
            addSubview(field)
        }
        syncFields()
    }

    /// Reads the stored values back into the fields not being edited.
    func syncFields() {
        for field in prices + paths where !isEditing(field) { field.sync() }
    }

    private func isEditing(_ f: NSTextField) -> Bool {
        (window?.firstResponder as? NSTextView)?.delegate === f
    }

    func controlTextDidBeginEditing(_ obj: Notification) { needsDisplay = true }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? SettingsField else { return }
        field.write(field.stringValue)
        syncFields()
        needsDisplay = true
    }

    private func choose(_ tool: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.showsHiddenFiles = true
        panel.message = "Choose the \(tool) executable"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.setCLIPath(url.path, for: tool)
        syncFields()
    }

    private static func revealPricing() {
        let url = PriceTable.defaultOverrideURL
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let template = #"{"as_of": "2026-10-18", "models": {}, "aliases": {}}"# + "\n"
            try? template.write(to: url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Drawing

    private var stage: CGRect { CGRect(x: bounds.maxX - 12 - 320, y: 12, width: 320, height: bounds.height - 24) }

    /// Where a section's controls begin, under its eyebrow, title and body.
    private func controlsTop(_ s: Section) -> CGFloat {
        let blocks = headerBlocks(s.page.title, s.page.body)
        return 52 + 22 + blocks.title.height + 10 + blocks.body.height + 26
    }

    override func drawContent() {
        surface(light: CGPoint(x: stage.minX, y: bounds.minY), radii: CGSize(width: 420, height: 260), (0.03, 0.85))
        drawSidebar()
        Stage(rect: stage, settings: settings, t: t, ctx: ctx).draw(section, updater: updater, runsPage: runsPage)
        let page = section.page
        header("SETTINGS · \(page.name)", page.title, page.body, gap: 26)
        rowStep = 48
        switch section {
        case .general: general()
        case .menuBar: menuBar()
        case .card: card()
        case .session: session()
        case .notifications: notifications()
        case .sync: sync()
        case .advanced: advanced()
        case .updates: updates()
        case .runs: runs()
        }
    }

    private func drawSidebar() {
        let side = CGRect(x: 0, y: 0, width: Self.sidebarWidth, height: bounds.height), foot = bounds.height - 30
        ctx.fill(side, black(t.isDark ? 0.18 : 0.025))
        ctx.fill(CGRect(x: side.maxX - 0.5, y: 0, width: 0.5, height: side.height), t.tint(0.07, 0.07))

        HeadroomMark.draw(in: CGRect(x: 20, y: 50, width: 32, height: 32), ctx: ctx, dropShadow: false)
        ctx.text("Headroom", F.sf(15, 700), t.ink, x: 62, mid: 59, kern: -0.2)
        ctx.text("Settings", F.sf(12, 500), t.muted, x: 62, mid: 75)
        for (i, s) in Section.sidebar.enumerated() {
            navRow(s.page.name, symbol: s.page.symbol, tile: s.page.tile, y: 108 + CGFloat(i) * 38, id: s) { [unowned self] in select(s) }
        }
        navRow("Welcome Tour", symbol: "sparkles", tile: nil, y: bounds.height - 88, id: "tour") { [unowned self] in openWelcome?() }

        let version = Text(AppUpdater.currentVersion.map { "Version \($0)" } ?? "Development build", F.sf(10.5, 500, tabular: true), t.muted2)
        version.draw(x: 22, capCenter: foot, in: ctx)
        // A waiting update shows here from every section; the dot opens Updates.
        if updater.state.offersUpdate {
            let x = 22 + version.width + 10
            drawStatusDot(center: CGPoint(x: x, y: foot), color: t.pacing(.plenty).bottom, ctx: ctx)
            ctx.text("Update", F.sf(10.5, 650), t.pacing(.plenty).text, x: x + 8, mid: foot)
            hit(CGRect(x: x - 6, y: foot - 9, width: 64, height: 18), Section.updates) { [unowned self] in select(.updates) }
        }
    }

    private func navRow(_ title: String, symbol: String, tile: (UInt32, UInt32)?, y: CGFloat, id: AnyHashable, act: @escaping () -> Void) {
        let r = CGRect(x: 10, y: y, width: Self.sidebarWidth - 20, height: 36), shape = rounded(r, 10), selected = id == AnyHashable(section)
        if selected {
            ctx.fill(shape, t.hex(0x2A2B30, 0xFFFFFF), shadow: black(t.isDark ? 0.35 : 0.10), blur: 3, dy: 1)
            ctx.fillVertical(shape, t.segmentOnTop, t.segmentOnBottom)
            if t.isDark { ctx.innerStroke(shape, white(0.06), width: 0.5) }
        } else if hovered == id {
            ctx.fill(shape, t.tint(0.045, 0.04))
        }
        let icon = r.icon(8, 24), iconShape = rounded(icon, 7)
        if let (top, bottom) = tile {
            ctx.glow(iconShape, color: rgb(bottom, t.isDark ? 0.35 : 0.2), blur: 6, base: rgb(bottom))
            ctx.fillVertical(iconShape, rgb(top), rgb(bottom))
            ctx.clipped(to: iconShape) { ctx.fill(CGRect(x: icon.minX, y: icon.minY, width: icon.width, height: 0.75), white(0.35)) }
        } else {
            ctx.fill(iconShape, t.tint(0.08, 0.06))
        }
        Self.drawSymbol(symbol, in: icon.insetBy(dx: 5.5, dy: 5.5), color: tile == nil ? t.ink.fade(0.7) : .white, ctx: ctx)
        ctx.text(title, F.sf(13, selected ? 650 : 500), selected ? t.ink : t.ink.fade(0.82), x: icon.maxX + 10, mid: r.midY)
        hit(r, id, act)
    }

    // MARK: Pieces

    /// A line of small print at the cursor, which stays put.
    private func note(_ s: String, inset: CGFloat = 1) { ctx.text(s, F.sf(12, 500), t.muted2, x: x + inset, mid: y + 6) }

    private func panel(_ r: CGRect, _ radius: CGFloat) {
        ctx.fill(rounded(r, radius), t.groupFill)
        ctx.innerStroke(rounded(r, radius), t.groupBorder, width: 0.5)
    }

    /// A quiet panel with an icon and a sentence.
    private func hint(_ symbol: String, _ text: String) {
        let block = TextBlock(text, F.sf(12, 450), t.muted, width: w - 50, lineHeight: 16)
        panel(CGRect(x: x, y: y, width: w, height: block.height + 22), 12)
        Self.drawSymbol(symbol, in: CGRect(x: x + 13, y: y + 12, width: 16, height: 14), color: t.muted2, weight: .medium, ctx: ctx)
        block.draw(x: x + 38, top: y + 11, in: ctx)
    }

    /// The card a page leads with: blue when `lit`, at these strengths (dark, light).
    private func heroCard(height: CGFloat, lit: Bool, wash: (CGFloat, CGFloat), edge: (CGFloat, CGFloat)) -> CGRect {
        let r = CGRect(x: x, y: y, width: w, height: height), shape = rounded(r, 16), blue = t.pacing(.plenty).bottom
        ctx.fill(shape, white(t.isDark ? 0.045 : 1))
        if lit { ctx.fillRadial(in: shape, center: r.origin, radii: CGSize(width: 260, height: 140), color: blue.fade(t.isDark ? wash.0 : wash.1), fadeAt: 0.8) }
        ctx.innerStroke(shape, lit ? blue.fade(t.isDark ? edge.0 : edge.1) : t.tint(0.08, 0.08), width: lit ? 1.5 : 1)
        return r
    }

    /// The card's name and, beside a dot, the longest of `statuses` that ends before `right`.
    private func heroText(_ title: String, _ statuses: [String], dot: NSColor, in r: CGRect, right: CGFloat) {
        let tx = r.minX + 16 + 40 + 14, font = F.sf(12, 500), room = right - 14 - (tx + 13)
        var status = PaceCardRenderer.fit(statuses, font: font, width: room)
        while Text(status, font, .black).width > room, status.count > 4 { status = String(status.dropLast(2)) + "…" }
        ctx.text(title, F.sf(14.5, 650), t.ink, x: tx, mid: r.midY - 10, kern: -0.1)
        drawStatusDot(center: CGPoint(x: tx + 3, y: r.midY + 11), color: dot, ctx: ctx)
        ctx.text(status, font, t.muted, x: tx + 13, mid: r.midY + 11)
    }

    // MARK: Sections

    private func general() {
        label("TOOLS")
        providerCards(height: 62, gap: 10, keepOne: true)
        y += 10
        appearancePicker()
        toggle("Open at login", "Headroom starts quietly with your Mac.", on: SMAppService.mainApp.status == .enabled) {
            let app = SMAppService.mainApp
            do { try app.status == .enabled ? app.unregister() : app.register() } catch { NSSound.beep() }
        }
        toggle("Watch service status", "Flags outages from Anthropic and OpenAI.", \.statusChecks)
        toggle("Cost on share cards", "Shared images show this week at API rates.", \.costOnShares)
    }

    private func menuBar() {
        let enabled = settings.enabledProviders
        menuBarControls(modes: MenuBarMode.allCases.filter { $0.provider.map(enabled.contains) ?? true })
        toggle("Show the fan while it's controlled", "58° and 3.4k rpm while Fan Control runs.", \.showFanInMenuBar, enabled: FanControl.macHasFans)
        toggle("Show live agent runs", "Its progress, and a rose mark when one needs you.", \.showRunsInMenuBar, enabled: settings.taskTracking)
        y += 14
        if enabled.count > 1 {
            hint("rectangle.split.3x1", "Each tool takes about 75 pt. Next to the notch macOS hides items that don't fit; Most urgent shows only the tool that needs you.")
        }
    }

    private func card() {
        label("THIS WEEK")
        // `sessionMeter` went with the 5-hour panel: it still decodes, but has no toggle.
        for part in CardPart.toggles {
            let lane = part == .sessionGraph
            if lane {
                y += 14
                label("UNDER THE GRAPH")
            }
            toggle(part.title, part.detail, on: settings.shows(part), enabled: !lane || settings.shows(.weekGraph)) { [settings] in
                settings.setShows(part, !settings.shows(part))
            }
        }
        note("The session banner still shows once a session warns.", inset: 0)
    }

    private func session() {
        warningPicker(gap: 8)
        note("Amber from \(percent(settings.policy.sessionAmber)), rose from \(percent(settings.policy.sessionRose)).")
        y += 30
        sessionAlerts()
        y += 14
        hint("terminal", "In Terminal, headroom shows the session forecast, and headroom wait waits for a used-up session to come back.")
    }

    private func notifications() {
        for kind in NotificationKind.allCases {
            let detail = switch kind {
            case .sessionWarning: "When the session reaches your warning level."
            case .sessionLimit: "When it's used up, with the time it's back."
            case .sessionReset: "The moment a used-up session resets."
            case .weeklyTight: "When the week turns amber or rose."
            case .creditsExpiring: "Two days before a Codex reset credit lapses."
            }
            toggle(kind.title, detail, kind)
        }
        let mid = y + 12 + 17
        drawStatusDot(center: CGPoint(x: x + 4, y: mid), color: notifyStatus.contains("off for Headroom") ? t.amber : t.muted2, ctx: ctx)
        let button = button("Notification Settings…", right: x + w, mid: mid) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        }
        let status = TextBlock(notifyStatus, F.sf(12, 500), t.muted, width: button.minX - 16 - x - 14, lineHeight: 15)
        status.draw(x: x + 14, top: mid - status.height / 2, in: ctx)
    }

    // MARK: Runs

    private func runs() {
        toggle("Track agent runs", "Reads the transcripts Headroom already reads for usage.", \.taskTracking)
        y += 8
        segmented(RunsPage.allCases, \.rawValue, selected: runsPage, gap: 16) { [unowned self] page in
            guard page != runsPage else { return }
            crossfade()
            runsPage = page
        }
        switch runsPage {
        case .connect: connect()
        case .alerts: runAlerts(enabled: settings.taskTracking)
        case .layout: runLayout(enabled: settings.taskTracking)
        }
    }

    private func runAlerts(enabled: Bool) {
        let quiet = settings.runQuietAfter
        rowStep = 46
        for kind in TaskNotificationKind.allCases {
            let detail = switch kind {
            case .needsInput: "With the question it's asking."
            case .stopped: "The agent ended its turn with tasks still open."
            case .criticalFailed: "A task marked critical didn't make it."
            case .stale: "No agent activity for \(TaskAlerts.span(quiet))."
            case .finished: "Done, or done with failures."
            }
            toggle(kind.title, detail, on: settings.taskNotifies(kind), enabled: enabled) { [unowned self] in
                let on = !settings.taskNotifies(kind)
                settings.setTaskNotifies(kind, on)
                if on { alertTurnedOn() }
            }
        }
        y += 8
        label("CALL A RUN QUIET AFTER")
        segmented(AppSettings.runQuietChoices, { $0 >= 3600 ? "\(Int($0 / 3600)) hour" : "\(Int($0 / 60)) min" }, \.runQuietAfter, enabled: enabled)
    }

    /// How a run's own page draws it (the list is one layout), and the other Macs' runs.
    private func runLayout(enabled: Bool) {
        label("RUN PAGE")
        segmented(RunPageStyle.allCases, \.title, \.runPageStyle, enabled: enabled, gap: 8)
        note(settings.runPageStyle.detail)
        y += 34
        // Here, not under iPhone & Watch: that page has no room left once both providers are listed.
        // The other Macs' runs arrive through that sync, so the row waits for it.
        let synced = enabled && settings.syncEnabled
        toggle("Show runs from your other Macs",
               synced || !enabled ? "Macs on your iCloud that have sync turned on." : "Turn on sync under iPhone & Watch to see them.",
               on: synced && settings.showOtherMacsRuns, enabled: synced) { [settings] in settings.showOtherMacsRuns.toggle() }
        y += 2
        hint("cursorarrow.click", "Click a run in the list to open its page. \u{2039} Runs, or Esc, goes back to the list.")
    }

    private func connect() {
        let buttonFont = F.sf(12, 650), top = y
        // Each row's height follows its wrapped detail.
        let rows = ConnectRow.rows(setup, home: AgentSetupContext.current.userHome, now: Date()).map { row in
            let control = row.button.map { Text($0, buttonFont, .black).width + 24 } ?? 36
            let detail = TextBlock(row.detail, F.sf(11.5), t.muted, width: w - 12 - 28 - 10 - 13 - 12 - control - 12, lineHeight: 14.5)
            return (row: row, detail: detail, height: max(52, 10 + 16 + 3 + detail.height + 10))
        }
        panel(CGRect(x: x, y: y, width: w, height: rows.reduce(0) { $0 + $1.height }), 14)
        for (row, detail, height) in rows {
            if y > top { ctx.fill(CGRect(x: x + 50, y: y, width: w - 50, height: 0.5), t.separator) }
            connectRow(row, detail: detail, in: CGRect(x: x, y: y, width: w, height: height))
            y += height
        }
        y += 12
        if let m = setupMessage {
            Self.drawSymbol(m.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", in: CGRect(x: x + 2, y: y + 1, width: 13, height: 13),
                            color: m.failed ? t.amber : t.ok, ctx: ctx)
            TextBlock(m.text, F.sf(12, 500), m.failed ? t.amber : t.muted, width: w - 22, lineHeight: 15.5).draw(x: x + 22, top: y, in: ctx)
        } else if setup.binary != nil {
            y += 1
            note("Each change backs the file up first and can be undone here.")
        }
    }

    private func connectRow(_ row: ConnectRow, detail: TextBlock, in r: CGRect) {
        let act: () -> Void = { [unowned self] in
            let result = AgentSetupActions.perform(row.kind, state: setup, context: .current)
            setupMessage = result.message.isEmpty ? nil : (result.message, result.failed)
            setup = .read()
        }
        dimmed(row.enabled ? nil : 0.55) {
            // Icon: the harness's own mark, or a quiet symbol tile.
            let icon = CGRect(x: r.minX + 12, y: r.minY + 12, width: 28, height: 28), tx = icon.maxX + 10
            if case .hooks(let h) = row.kind {
                BrandMark.drawTile(h == .claudeCode ? .claude : .codex, in: icon, theme: t, ctx: ctx, shadow: false)
            } else {
                ctx.fill(rounded(icon, 8), t.tint(0.08, 0.055))
                Self.drawSymbol(row.kind == .instructions ? "text.badge.checkmark" : "arrow.uturn.backward", in: icon.insetBy(dx: 7.5, dy: 7.5),
                                color: t.ink.fade(0.7), ctx: ctx)
            }
            ctx.text(row.title, F.sf(13, 600), t.ink, x: tx, mid: r.minY + 10 + 8)
            let dot = switch row.health {
            case .good: t.ok
            case .partial: t.amber
            case .off, .unavailable: t.muted2
            }
            drawStatusDot(center: CGPoint(x: tx + 3, y: r.minY + 10 + 16 + 3 + 7.25), color: dot, ctx: ctx)
            detail.draw(x: tx + 13, top: r.minY + 10 + 16 + 3, in: ctx)
        }
        if let title = row.button {
            button(title, id: row.kind, right: r.maxX - 12, mid: r.midY, style: title == "Remove" ? .plain : .tinted, enabled: row.enabled, height: 26, act: act)
            return
        }
        if row.enabled {
            if hovered == AnyHashable(row.kind) { ctx.fill(rounded(r.insetBy(dx: 3, dy: 3), 11), t.tint(0.03, 0.02)) }
            hit(r, row.kind, act)
        }
        dimmed(row.enabled ? nil : 0.4) { drawSwitch(on: row.on, right: r.maxX - 12, mid: r.midY) }
    }

    // MARK: Advanced

    private func advanced() {
        label("PLAN PRICE · USD A MONTH")
        for (p, field) in zip([Provider.claude, .codex], prices) {
            BrandMark.drawTile(p, in: CGRect(x: x, y: field.well.midY - 12, width: 24, height: 24), theme: t, ctx: ctx, shadow: false)
            ctx.text(p.displayName, F.sf(13, 600), t.ink, x: x + 34, mid: y + 14)
            ctx.text("Sets “× plan” beside the cost", F.sf(11.5), t.muted, x: x + 34, mid: y + 30)
            drawWell(field)
            y += 40
        }
        y += 14
        label("GEMINI · GOOGLE AI PLAN")
        segmented(GeminiPlan.allCases, \.shortTitle, selected: settings.geminiPlan, gap: 42) { [settings] in settings.geminiPlan = $0 }
        ctx.text("Antigravity doesn't report it. Sets Gemini's plan pill.", F.sf(11.5), t.muted, x: x, mid: y - 42 + 13)

        label("COMMAND LINE")
        let row = CGRect(x: x, y: y, width: w, height: 52)
        panel(row, 12)
        let installed = cliStatus.hasPrefix("Installed") || cliStatus.contains("Installed ~/"), offPath = cliStatus.contains("isn't on your PATH")
        button(installed ? "Reinstall" : "Install", id: "cli", right: row.maxX - 10, mid: row.midY, enabled: CLIInstaller.bundledCLI != nil) { [unowned self] in
            cliMessage = CLIInstaller.install()
            refreshStatuses()
        }
        ctx.text("headroom", F.mono(12.5, 600), t.ink, x: x + 12, mid: y + 17)
        let status = cliStatus.isEmpty ? "Checking…"
            : offPath ? "Add ~/.local/bin to your PATH in ~/.zshrc."
            : installed ? "In ~/.local/bin, with its man page." : "Your week in Terminal, prompts and tmux."
        ctx.text(status, F.sf(11.5), offPath ? t.amber : t.muted, x: x + 12, mid: y + 35)
        y += 52 + 12

        label("CLI LOCATIONS")
        for (tool, field) in zip(Self.cliTools, paths) {
            ctx.text(tool, F.mono(12.5, 600), t.ink, x: x, mid: field.well.midY)
            drawWell(field)
            button("Choose…", id: tool, right: x + w, mid: field.well.midY) { [unowned self] in choose(tool) }
            y += 40
        }
        y += 14
        ctx.text((model?.pricingEngine.asOf).map { "API rates as of \($0)." } ?? "API rates bundled with this version.", F.sf(12, 500), t.muted, x: x, mid: y + 6)
        button("Edit prices…", right: x + w, mid: y + 6, style: .plain, height: 26, act: Self.revealPricing)
    }

    /// The box a text field sits in.
    private func drawWell(_ field: SettingsField) {
        let shape = rounded(field.well, 9)
        ctx.fill(shape, t.isDark ? black(0.25) : .white)
        if isEditing(field) {
            ctx.withState {
                ctx.setShadow(offset: .zero, blur: 6, color: t.pacing(.plenty).glow.cgColor)
                ctx.stroke(shape, t.pacing(.plenty).bottom, width: 1.5)
            }
        } else {
            ctx.innerStroke(shape, t.tint(0.10, 0.10), width: 0.75)
        }
        if let prefix = field.prefix { ctx.text(prefix, F.sf(12.5, 500), t.muted2, x: field.well.minX + 10, mid: field.well.midY) }
    }

    // MARK: iPhone & Watch

    /// The privacy promise, as the README states it.
    private static let syncPromise = "Nothing leaves your Apple Account: readings, history, token counts, account emails and run progress go end-to-end encrypted through your own private iCloud. There's no Headroom server, so we never see any of it. Prompts, project names, file paths and sign-in details never sync; task names and questions only if you include them."

    private func sync() {
        let on = settings.syncEnabled
        let card = heroCard(height: 76, lit: on, wash: (0.16, 0.08), edge: (0.5, 0.35)), tile = card.icon(16, 40)
        ctx.fillVertical(rounded(tile, 11), rgb(0x5AC8FA), rgb(0x1E88E5))
        Self.drawSymbol("iphone.gen3", in: tile.insetBy(dx: 10, dy: 9), color: .white, ctx: ctx)
        let power = button(on ? "Turn Off" : "Turn On", id: "sync", right: card.maxX - 16, mid: card.midY, style: on ? .plain : .primary, height: 30) { [settings] in
            settings.syncEnabled.toggle()
        }
        let (status, dot) = syncStatus()
        heroText("Sync to iPhone & Watch", [status], dot: dot, in: card, right: power.minX)
        y += card.height + 18

        // Removing the data sits with the accounts it removes.
        if on || settings.syncSince != nil {
            button("Remove from iCloud…", right: x + w + 6, mid: y + 4, style: .plain, height: 24) { [unowned self] in confirmRemoveSync() }
        }
        label("ACCOUNTS ON THIS MAC")
        let accounts = syncedAccounts()
        if accounts.isEmpty {
            ctx.text("Accounts appear after Headroom's first reading.", F.sf(12, 500), t.muted2, x: x, mid: y + 14)
            y += 34
        }
        for a in accounts.prefix(4) {
            let r = CGRect(x: x, y: y, width: w, height: 36)
            panel(r, 10)
            BrandMark.drawTile(a.provider, in: r.icon(9, 20), theme: t, ctx: ctx)
            ctx.text(a.title, F.sf(12.5, 600), t.ink, x: r.minX + 38, mid: r.midY)
            ctx.text(a.detail, F.sf(11.5, 500), t.muted, x: r.maxX - 12, mid: r.midY, .right)
            y += 36 + 6
        }
        y += 2
        rowStep = 42
        toggle("Include task names", "Run, session and task titles. Notes and projects stay here.", \.syncTaskNames, enabled: settings.taskTracking)
        // Indented under task names: it only means something with them on.
        let names = settings.taskTracking && settings.syncTaskNames
        ctx.fill(CGRect(x: x + 1, y: y + 3, width: 1.5, height: 34), t.tint(0.10, 0.08))
        x += 14; w -= 14
        toggle("Include the question being asked", "So the phone can say what a run needs from you.", on: names && settings.syncQuestionText, enabled: names) { [settings] in
            settings.syncQuestionText.toggle()
        }
        x -= 14; w += 14
        y += 8
        hint("lock.shield", Self.syncPromise)
    }

    /// The status line under the sync card, and its dot.
    private func syncStatus() -> (String, NSColor) {
        guard settings.syncEnabled else { return ("Off", t.muted2) }
        let waiting = t.pacing(.tight).bottom, stuck = t.pacing(.veryTight).bottom
        switch model?.publisher.status ?? .off {
        case .off, .starting: return ("Connecting to iCloud…", waiting)
        case .synced(let at):
            let ago = TimeFormat.freshness(since: at, now: Date())
            return (ago == "now" ? "Synced just now" : "Synced \(ago) ago", t.ok)
        case .unavailable(.unsignedBuild): return ("This build can't sync: it wasn't signed with Headroom's iCloud profile.", t.muted2)
        case .unavailable(.noAccount): return ("Not signed in to iCloud. Open System Settings → Apple Account.", stuck)
        case .unavailable(.restricted): return ("iCloud is restricted on this Mac.", stuck)
        case .unavailable(.couldNotDetermine): return ("Couldn't reach iCloud. Headroom will try again.", waiting)
        case .failed(let message): return (message, stuck)
        }
    }

    /// The accounts this Mac posts: the email when known, the plan otherwise.
    private func syncedAccounts() -> [(provider: Provider, title: String, detail: String)] {
        settings.enabledProviders.sorted().compactMap { p in
            guard let r = model?.faults[p]?.lastGood else { return nil }
            let detail = [r.accountEmail == nil ? nil : p.displayName, r.plan?.pill, "signed in now"].compactMap { $0 }
            return (p, r.accountEmail ?? p.displayName, detail.joined(separator: " · "))
        }
    }

    private func confirmRemoveSync() {
        guard let window, let model else { return }
        let alert = NSAlert()
        alert.messageText = "Remove Headroom data from iCloud?"
        alert.informativeText = "This Mac's readings, history and activity are deleted from iCloud, and your iPhone, iPad, Apple Watch and other Macs stop showing them. Everything stays on this Mac, and sync turns off."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                if !model.publisher.isRunning { await model.publisher.start(model: model) }
                await model.publisher.removeFromICloud()
                self.settings.syncEnabled = false
                self.needsDisplay = true
            }
        }
    }

    // MARK: Updates

    private func updates() {
        let state = updater.state, available = updater.isAvailable
        // An update in play gets a second row for its button or progress.
        let card = heroCard(height: state.offersUpdate ? 136 : 84, lit: state.offersUpdate, wash: (0.2, 0.1), edge: (0.6, 0.45))
        let (head, row) = card.divided(atDistance: 84, from: .minYEdge), right = card.maxX - 16, left = card.minX + 16
        HeadroomMark.draw(in: head.icon(16, 40), ctx: ctx, dropShadow: false)
        // The head's own button goes first so the status line knows where to stop.
        var end = right
        if state.offersUpdate {
            ctx.fill(CGRect(x: left, y: head.maxY, width: card.width - 32, height: 0.5), t.separator)
        } else {
            let checking = state == .checking
            end = button(checking ? "Checking…" : "Check Now", id: "check", right: right, mid: head.midY, enabled: available && !checking) { [updater] in updater.checkNow() }.minX
        }
        let (statuses, dot) = updateStatus(state, available: available)
        heroText(AppUpdater.currentVersion.map { "Headroom \($0)" } ?? "Headroom", statuses, dot: dot, in: head, right: end)

        func rowNote(_ s: String) { ctx.text(s, F.sf(12, 500), t.muted2, x: left, mid: row.midY) }
        switch state {
        case .available, .ready:
            if case .ready = state { rowNote("Or it installs on quit.") } else { rowNote("Takes a few seconds.") }
            button("Update & Restart", right: right, mid: row.midY, style: .primary, height: 30) { [updater] in updater.installAndRelaunch() }
        case .downloading(_, let progress):
            let cancel = button("Cancel", right: right + 6, mid: row.midY, style: .plain, height: 26) { [updater] in updater.cancel() }
            var bar = CGRect(x: left, y: row.midY - 2, width: cancel.minX - 14 - left, height: 4)
            ctx.fill(rounded(bar, 2), t.meterTrack)
            bar.size.width = max(4, bar.width * (progress ?? 0))
            ctx.fillVertical(rounded(bar, 2), t.pacing(.plenty).top, t.pacing(.plenty).bottom)
        case .installing: rowNote("Headroom quits, installs and reopens in a few seconds.")
        default: break
        }
        y += card.height + 22

        label("AUTOMATIC")
        let checks = updater.automaticChecks, hold = updater.holdUpdates
        toggle("Check for updates", "Every hour, quietly in the background.", on: checks, enabled: available) { [updater] in updater.automaticChecks.toggle() }
        // Off by default: each update downloads, installs and reopens Headroom on its own.
        toggle("Wait for me to click Update", hold ? "Updates wait here and in the popover." : "Off: each update installs once downloaded.",
               on: hold, enabled: available && checks) { [updater] in updater.holdUpdates.toggle() }
        y += 14
        label("RELEASES")
        segmented([false, true], { $0 ? "Stable and beta" : "Stable" }, selected: updater.betaUpdates, enabled: available) { [updater] in updater.betaUpdates = $0 }
        hint("checkmark.shield", "Each update is signed and notarized, and Headroom checks both before installing. Installed with Homebrew? It updates here too.")
    }

    /// The status line under the version, longest first: the card uses the first that fits.
    private func updateStatus(_ state: AppUpdater.State, available: Bool) -> ([String], NSColor) {
        let blue = t.pacing(.plenty).bottom
        guard available else { return (["Updates come with release builds."], t.muted2) }
        switch state {
        case .checking: return (["Checking for updates…"], t.muted2)
        case .available(let v): return (["Version \(v) is available.", "\(v) is available."], blue)
        case .downloading(let v, let p): return (["Downloading \(v)\(p.map { " · \(percent($0))" } ?? "…")"], blue)
        case .installing(let v): return (["Installing \(v). Headroom reopens on its own.", "Installing \(v)…"], blue)
        case .ready(let v): return (["Version \(v) is downloaded and ready.", "\(v) is ready to install."], blue)
        case .failed(let message): return ([message, "Couldn't check for updates.", "Check failed."], t.amber)
        case .idle, .upToDate:
            guard let last = updater.lastCheck else { return (["Up to date."], t.ok) }
            guard Date().timeIntervalSince(last) >= 60 else { return (["Up to date · checked just now", "Up to date"], t.ok) }
            func ago(_ style: RelativeDateTimeFormatter.UnitsStyle) -> String {
                let f = RelativeDateTimeFormatter()
                f.locale = Display.locale
                f.unitsStyle = style
                return f.localizedString(for: last, relativeTo: Date())
            }
            let short = ago(.abbreviated)
            return (["Up to date · checked \(ago(.full))", "Up to date · checked \(short)", "Up to date · \(short)", "Up to date"], t.ok)
        }
    }
}

/// A text field over a drawn box (its `well`), tied to one setting.
private final class SettingsField: NSTextField {
    private(set) var well = CGRect.zero
    private(set) var prefix: String?
    var read: () -> (value: String?, placeholder: String) = { (nil, "") }
    var write: (String) -> Void = { _ in }

    convenience init(well r: CGRect, prefix: String? = nil) {
        self.init(string: "")
        well = r
        self.prefix = prefix
        let inset: CGFloat = prefix == nil ? 10 : 22
        frame = CGRect(x: r.minX + inset, y: r.midY - 8.5, width: r.width - inset - 10, height: 17)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        font = F.sf(12.5, 500, tabular: true)
        textColor = .labelColor
        cell?.usesSingleLineMode = true
        cell?.isScrollable = true
        lineBreakMode = .byTruncatingHead
    }

    func sync() {
        let (value, placeholder) = read()
        stringValue = value ?? ""
        placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: F.sf(12.5, 500, tabular: true), .foregroundColor: NSColor.tertiaryLabelColor])
    }
}
