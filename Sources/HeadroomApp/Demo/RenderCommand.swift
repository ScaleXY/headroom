import AppKit
import HeadroomCore
import HeadroomKit

/// `HeadroomApp --render <scenario|all> --out <dir> [--light|--dark]`: draws surfaces offscreen
/// to PNG at 2×, for the visual pass against the mockups. Never touches live data.
@MainActor
enum RenderCommand {
    static func run(_ args: [String]) -> Int32 {
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        // Pinned so the images look the same on every machine (README screenshots).
        Display.locale = Locale(identifier: "en_US")
        Display.calendar = Calendar(identifier: .gregorian)
        Display.calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        Display.calendar.locale = Display.locale
        let name = value("--render") ?? "all"
        let outDir = URL(fileURLWithPath: value("--out") ?? FileManager.default.currentDirectoryPath)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var written = 0
        func wants(_ groups: String...) -> Bool { name == "all" || groups.contains(name) }
        func save(_ file: String, _ data: Data?) {
            guard let data else { return }
            try? data.write(to: outDir.appendingPathComponent(file))
            written += 1
        }
        func png(_ name: String, _ image: NSBitmapImageRep?) { save("\(name).png", image?.representation(using: .png, properties: [:])) }

        let now = Demo.now, page = PopoverPage.self
        let both = Demo.menuBarItems(options: PresentationOptions())
        let modes = args.contains("--light") ? [false] : args.contains("--dark") ? [true] : [true, false]
        for theme in [Theme.dark, .light] {
            func shot(_ name: String, _ image: NSBitmapImageRep?) { png("\(name)-\(theme.isDark ? "dark" : "light")", image) }
            func item(_ name: String, _ items: [MenuBarProviderModel], fan: FanReadout? = nil, runs: RunsMenuBarModel? = nil) {
                shot("statusitem" + name, page.statusItem(items, fan: fan, runs: runs, dark: theme.isDark))
            }
            // The status item alone on a transparent background (3×), for marketing images: in both
            // appearances, whichever was asked for.
            if wants("statusitem") {
                item("", both)
                item("-fan", both, fan: FanReadout(temperature: 58, rpm: 3400))
            }
            if wants("menubar-options") {
                // The menu bar under each Settings choice.
                item("-default", both)
                item("-percent", Demo.menuBarItems(options: PresentationOptions(showPercent: true)))
                item("-session", Demo.menuBarItems(options: PresentationOptions(meterFocus: .session, alwaysShowSessionTimer: true)))
                item("-tighter", Demo.menuBarItems(options: PresentationOptions(meterFocus: .tighter, showPercent: true)))
                item("-urgent", Demo.menuBarItems(options: PresentationOptions(alwaysShowSessionTimer: true), mode: .mostUrgent))
            }
            if wants("runs") {
                for (label, runs) in page.runIndicators { item("-runs-" + label, both, runs: runs) }
            }
            guard modes.contains(theme.isDark) else { continue }

            for s in Demo.paceScenarios(now: now) where wants(s.name, "pace") { shot("pace-\(s.name)", page.pace(s.inputs, theme: theme)) }
            // Limits chart fixtures on their own; `all` and `pace` already include them.
            if name == "limits" {
                for s in Demo.limitsScenarios(now: now) {
                    shot("pace-\(s.name)", page.pace(s.inputs, theme: theme))
                    // Settings → Meter off: the reservoir keeps its number and renewal, without the level.
                    if s.name == "limits-ontrack" { shot("pace-limits-nolevel", page.pace(s.inputs, theme: theme) { $0.showsMeter = false }) }
                }
            }
            // Every way a plan's limits can stand to each other, with the menu bar item each gives.
            if wants("every") {
                for s in Demo.everyLimitScenarios(now: now) {
                    shot(s.name, page.pace(s.inputs, theme: theme))
                    item("-\(s.name)", Presenter(now: now, options: PresentationOptions(showPercent: true))
                        .menuBarItems(s.inputs, mode: .both, enabled: Set(Provider.allCases)))
                }
            }
            if wants("activity") {
                for f in ActivityFixture.all { shot(f.name, page.activity(f, theme: theme)) }
                shot("pastweeks", page.pastWeeks(theme: theme))
            }
            if wants("session") {
                for (state, used) in [("idle", 0), ("comfortable", 0.42), ("runsout", 0.6), ("amber", 0.84), ("rose", 0.94), ("blocked", 1)] {
                    shot("session-\(state)", page.sessionCard(used: used, theme: theme))
                }
            }
            if wants("onboarding") {
                for step in OnboardingView.steps.indices { shot("onboarding-\(step + 1)", page.onboarding(step: step, theme: theme)) }
            }
            if wants("settings") {
                for section in SettingsView.Section.allCases { shot("settings-\(section.rawValue + 1)", page.settings(section, theme: theme)) }
            }
            if wants("updates") {
                let states: [(String, AppUpdater.State)] = [
                    ("uptodate", .upToDate), ("available", .available("0.2.0")), ("downloading", .downloading("0.2.0", progress: 0.42)),
                    ("installing", .installing("0.2.0")), ("ready", .ready("0.2.0")), ("failed", .failed("Couldn't reach the update server.")),
                ]
                for (label, state) in states {
                    shot("update-\(label)", page.updateBanner(state, theme: theme))
                    shot("settings-updates-\(label)", page.settings(.updates, theme: theme, update: state))
                }
            }
            guard wants("runs") else { continue }
            for s in Demo.runScenarios(now: now) {
                shot("runs-\(s.name)", page.runs(s, theme: theme))
                if s.name == "settled" { shot("runs-settled-open", page.runs(s, theme: theme, showFinished: true)) }
                // Each run's own page, in each style (Lanes only while live).
                for (i, r) in s.runs.filter({ !$0.hidden }).enumerated() {
                    for style in RunPageStyle.allCases where style == .briefing || !RunsPresenter.isFinished(r) {
                        shot("runpage-\(s.name)-\(i + 1)-\(style.title.lowercased())", page.runs(s, theme: theme, run: r.id, style: style))
                    }
                }
                // And the pages of the runs its other Macs synced.
                for (i, d) in s.remote.enumerated() { shot("runpage-\(s.name)-synced-\(i + 1)-briefing", page.runs(s, theme: theme, run: d.id)) }
            }
            shot("runs-recent", page.recentRuns(theme: theme))
            shot("settings-runs", page.settings(.runs, theme: theme))
            // Runs › Layout in each run page style: the preview follows the pick.
            for style in RunPageStyle.allCases {
                shot("settings-runs-layout-\(style.title.lowercased())", page.settings(.runs, theme: theme, runsPage: .layout) { $0.runPageStyle = style })
            }
            shot("settings-runs-off", page.settings(.runs, theme: theme) { $0.taskTracking = false })
            shot("settings-menubar-runs", page.settings(.menuBar, theme: theme))
            shot("settings-sync-names", page.settings(.sync, theme: theme) { $0.syncEnabled = true; $0.syncTaskNames = true })
        }

        if wants("menubar") { png("menubar", page.menuBars()) }
        if wants("runs") { png("menubar-runs", page.runMenuBars()) }
        if wants("share") {
            let shares = page.demoShares()
            png("share-card-claude", ShareCardRenderer.card(shares[0]))
            png("share-card-codex", ShareCardRenderer.card(shares[1]))
            png("share-snapshot", ShareCardRenderer.snapshot(shares))
            try? ShareBuilder.text(shares).write(to: outDir.appendingPathComponent("share-text.txt"), atomically: true, encoding: .utf8)
        }
        // The widgets' feed built from the mockup fixtures: `HeadroomWidgetPreview <dir> --feed <file>` draws it.
        if wants("widget-feed") { save("widgets-demo.json", try? SnapshotFile.encoder(pretty: true).encode(page.demoFeed)) }
        print("rendered \(written) image(s) to \(outDir.path)")
        return 0
    }
}

/// Composes whole popover pages offscreen (same drawing code as the live popover).
@MainActor
enum PopoverPage {
    private static let pad = PopoverChrome.pad, width = PopoverChrome.width, inner = width - pad * 2
    private static let now = Demo.now
    private static let mockups = [Demo.claudeMockup(now: now), Demo.codexMockup(now: now)]
    /// The bundled rates only: renders never read the user's price override.
    private static let pricing = (try? PriceTable.bundled()).map(PricingEngine.init(table:))

    static var demoFeed: WidgetFeed { WidgetFeedBuilder(now: now).build(mockups, presenter: Presenter(now: now), buckets: UsageBuckets()) }

    /// A whole popover: window, header, `content` and footer.
    @MainActor struct Popover {
        let theme: Theme
        let tabs: [String], selected: Int
        let size: CGSize
        let content: (_ y: CGFloat, _ ctx: CGContext?) -> CGFloat

        /// `content` draws from `y` down when there's a context, and returns the height it takes either way.
        init(theme: Theme, tabs: [String] = ["Limits", "Activity"], selected: Int = 0, content: @escaping (_ y: CGFloat, _ ctx: CGContext?) -> CGFloat) {
            (self.theme, self.tabs, self.selected, self.content) = (theme, tabs, selected, content)
            size = CGSize(width: width, height: pad + PopoverChrome.headerHeight + content(0, nil) + PopoverChrome.footerHeight + pad)
        }

        func draw(_ ctx: CGContext) {
            PopoverChrome.drawWindow(CGRect(origin: .zero, size: size), theme: theme, ctx: ctx)
            PopoverChrome.drawHeader(x: pad, y: pad, width: inner, tabs: tabs, selected: selected, theme: theme, ctx: ctx, out: nil)
            let top = pad + PopoverChrome.headerHeight
            PopoverChrome.drawFooter(FooterModel(text: "All systems normal", status: .fresh), x: pad, y: top + content(top, ctx), width: inner, theme: theme, ctx: ctx, out: nil)
        }

        var image: NSBitmapImageRep? { renderImage(size: size, draw) }
    }

    /// `cards` from `y` down, 10 pt apart. Returns the height they take.
    private static func stack<Card>(_ cards: [Card], _ y: CGFloat, _ draw: (Card, CGPoint) -> CGFloat) -> CGFloat {
        var end = y
        for (i, card) in cards.enumerated() {
            if i > 0 { end += 10 }
            end += draw(card, CGPoint(x: pad, y: end))
        }
        return end - y
    }

    // MARK: Limits

    private static func limits(_ inputs: [PaceInput], theme: Theme, configure: (inout PaceCardModel) -> Void = { _ in }) -> Popover {
        let cards = inputs.map { input in
            var card = Presenter(now: now).paceCard(input)
            configure(&card)
            return card
        }
        return Popover(theme: theme) { y, ctx in
            stack(cards, y) { PaceCardRenderer.draw($0, origin: $1, width: inner, theme: theme, ctx: ctx) }
        }
    }

    static func pace(_ inputs: [PaceInput], theme: Theme, configure: (inout PaceCardModel) -> Void = { _ in }) -> NSBitmapImageRep? {
        limits(inputs, theme: theme, configure: configure).image
    }

    /// A card cut down to its header and the detailed 5-hour panel.
    static func sessionCard(used: Double, theme: Theme) -> NSBitmapImageRep? {
        let card = Presenter(now: now).paceCard(Demo.state(.claude, used: 0.46, elapsedH: 90, session: used, now: now))
        guard var module = card.sessionModule else { return nil }
        module.onTop = true
        let height = PaceCardRenderer.sessionModuleHeight(module, width: 360 - 28)
        let r = CGRect(x: 12, y: 12, width: 360, height: 13 + 28 + 12 + height + 14), x = r.minX + 14, w = r.width - 28
        return renderImage(size: CGSize(width: r.width + 24, height: r.height + 24)) { ctx in
            ctx.fill(r.insetBy(dx: -12, dy: -12), theme.windowFill)
            CardChrome.draw(r, provider: .claude, theme: theme, ctx: ctx)
            PaceCardRenderer.drawHeader(card, x: x, y: r.minY + 13, w: w, theme: theme, ctx: ctx, out: nil)
            PaceCardRenderer.drawSessionModule(module, rect: CGRect(x: x, y: r.minY + 13 + 28 + 12, width: w, height: height), theme: theme, ctx: ctx)
        }
    }

    // MARK: Runs

    /// The Runs tab of the popover for one fixture: the list, or, with `run`, that run's own page in
    /// `style`. `showFinished` opens the folded short sessions.
    static func runs(_ s: Demo.RunScenario, theme: Theme, showFinished: Bool = false, run: String? = nil, style: RunPageStyle = .briefing) -> NSBitmapImageRep? {
        let page = RunsPresenter(now: now, pricing: pricing).page(s.runs, remote: s.remote, expanded: s.expanded, opened: s.opened, allRecent: s.allRecent)
        let card = run.flatMap { id in (page.live + page.recent + page.days.flatMap(\.short)).first { $0.id == id } }
        return Popover(theme: theme, tabs: ["Limits", "Activity", "Runs"], selected: 2) { y, ctx in
            guard let card else {
                return RunListRenderer.drawPage(page, showFinished: showFinished, origin: CGPoint(x: pad, y: y), width: inner, theme: theme, ctx: ctx) + 2
            }
            // A run's page keeps its way back in a row above it, as the popover does.
            if let ctx {
                let position = page.live.firstIndex { $0.id == card.id }.map { "\($0 + 1) of \(page.live.count) live" } ?? "settled"
                PopoverRootView.drawRunCrumb(position: position, x: pad, y: y, width: inner, theme: theme, ctx: ctx, out: nil)
            }
            return 36 + RunPageRenderer.draw(card, style: style, origin: CGPoint(x: pad, y: y + 36), width: inner, theme: theme, ctx: ctx) + 2
        }.image
    }

    /// Activity's "Recent runs" section on its own, from the demo receipts.
    static func recentRuns(theme: Theme) -> NSBitmapImageRep? {
        guard let m = RecentRunsPresenter(now: now, pricing: pricing).model(Demo.recentRunRecords(now: now)) else { return nil }
        let origin = CGPoint(x: pad, y: pad + RecentRunsRenderer.sectionHeaderHeight)
        let size = CGSize(width: width, height: origin.y + RecentRunsRenderer.draw(m, origin: .zero, width: inner, theme: theme, ctx: nil) + pad)
        return renderImage(size: size) { ctx in
            PopoverChrome.drawWindow(CGRect(origin: .zero, size: size), theme: theme, ctx: ctx)
            RecentRunsRenderer.drawSectionHeader(m, x: pad, y: pad, width: inner, theme: theme, ctx: ctx)
            RecentRunsRenderer.draw(m, origin: origin, width: inner, theme: theme, ctx: ctx)
        }
    }

    // MARK: Menu bar

    static var runIndicators: [(String, RunsMenuBarModel)] {
        Demo.menuBarRunSets(now: now).compactMap { label, runs in RunsPresenter(now: now).menuBar(runs).map { (label, $0) } }
    }

    /// The status item on its own, at 3×.
    static func statusItem(_ items: [MenuBarProviderModel], fan: FanReadout?, runs: RunsMenuBarModel?, dark: Bool) -> NSBitmapImageRep? {
        let size = NSSize(width: StatusItemRenderer.width(items, fan: fan, runs: runs), height: StatusItemRenderer.height)
        return StatusItemRenderer.renderBitmap(items, fan: fan, runs: runs, size: size, dark: dark, scale: 3).map(NSBitmapImageRep.init(cgImage:))
    }

    /// A menu bar strip per row, on dark, light and busy wallpapers. `draw` gets the row and the strip.
    private static func strips(_ rows: Int, _ draw: @escaping (_ row: Int, _ strip: CGRect, _ dark: Bool, _ ctx: CGContext) -> Void) -> NSBitmapImageRep? {
        let wallpapers: [[UInt32]] = [[0x1A2150, 0x3B2A5C, 0x0F2F45], [0xD6E4F7, 0xF4E2EC, 0xD8EEE7], [0xE07A2F, 0x2C7A4B, 0xC9D84A, 0x3A3FB0]]
        let size = CGSize(width: 340, height: CGFloat(rows * wallpapers.count) * 34 + 6)
        return renderImage(size: size) { ctx in
            ctx.fill(CGRect(origin: .zero, size: size), rgb(0x808080))
            for i in 0..<(rows * wallpapers.count) {
                let r = CGRect(x: 6, y: 6 + CGFloat(i) * 34, width: size.width - 12, height: 28), dark = i / rows != 1
                ctx.fillLinear(rounded(r, 6), wallpapers[i / rows].map { rgb($0) }, from: r.origin, to: CGPoint(x: r.maxX, y: r.maxY))
                ctx.fill(rounded(r, 6), dark ? rgb(0x080810, 0.3) : white(0.45))
                draw(i % rows, r, dark, ctx)
            }
        }
    }

    /// The menu bar in every state it has to show, the second with an update waiting.
    static func menuBars() -> NSBitmapImageRep? {
        func state(_ p: Provider, _ used: Double, _ hours: Double, session: Double = 0.3, fault: Fault? = nil) -> PaceInput {
            Demo.state(p, used: used, elapsedH: hours, session: session, fault: fault, now: now)
        }
        let rows = [
            mockups, mockups,
            [state(.claude, 0.52, 84), state(.codex, 0.82, 72)],
            [state(.claude, 0.46, 90, session: 0.94), state(.codex, 0.46, 90, session: 1)],
            [state(.claude, 0.46, 90, fault: .offline), state(.codex, 1, 140)],
        ].map { Presenter(now: now).menuBarItems($0, mode: .both, enabled: [.claude, .codex]) }
        return strips(rows.count) { row, strip, dark, ctx in
            let w = StatusItemRenderer.width(rows[row])
            StatusItemRenderer.draw(rows[row], in: CGRect(x: strip.maxX - 12 - w, y: strip.midY - 11, width: w, height: 22), dark: dark, updateBadge: row == 1, ctx: ctx)
        }
    }

    /// The menu bar with the run indicator.
    static func runMenuBars() -> NSBitmapImageRep? {
        let items = Demo.menuBarItems(options: PresentationOptions()), rows = runIndicators.map(\.1)
        return strips(rows.count) { row, strip, dark, ctx in
            let w = StatusItemRenderer.width(items, runs: rows[row]), x = strip.maxX - 12 - w
            StatusItemRenderer.draw(items, in: CGRect(x: x, y: strip.midY - 11, width: w, height: 22), dark: dark, ctx: ctx)
            StatusItemRenderer.drawRuns(rows[row], x: x + StatusItemRenderer.metersWidth(items) + 10, mid: strip.midY, dark: dark, ctx: ctx)
        }
    }

    // MARK: Windows

    /// A drawn window at its size, with its corners and traffic lights, from scratch settings.
    private static func window(theme: Theme, _ make: (AppSettings) -> SettingsCanvas) -> NSBitmapImageRep? {
        let suite = "com.scalexy.headroom.render"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let view = make(AppSettings(defaults: defaults))
        view.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        return renderImage(size: view.frame.size, appearance: view.appearance) { ctx in
            let shape = rounded(view.bounds, 12)
            ctx.addPath(shape); ctx.clip()
            view.render(ctx)
            ctx.trafficLights(at: CGPoint(x: 20, y: 18), side: 12, pitch: 20, rim: black(0.12))
            ctx.innerStroke(shape, theme.tint(0.12, 0.1), width: 1)
        }
    }

    /// One welcome step as a typical user sees it: both tools found, a timer always on.
    static func onboarding(step: Int, theme: Theme) -> NSBitmapImageRep? {
        window(theme: theme) { settings in
            settings.alwaysShowSessionTimer = step >= 2
            let view = OnboardingView(settings: settings) { p in .signedIn(plan: p == .claude ? "MAX" : "PRO") }
            view.go(to: step, animated: false)
            return view
        }
    }

    static func settings(_ section: SettingsView.Section, theme: Theme, update: AppUpdater.State = .upToDate, runsPage: SettingsView.RunsPage = .connect,
                         configure: (AppSettings) -> Void = { _ in }) -> NSBitmapImageRep? {
        window(theme: theme) { settings in
            settings.alwaysShowSessionTimer = true
            configure(settings)
            let view = SettingsView(settings: settings, model: nil, updater: AppUpdater(settings: settings, preview: update))
            view.select(section, animated: false)
            view.runsPage = runsPage
            return view
        }
    }

    /// The popover banner on its own, at popover width.
    static func updateBanner(_ state: AppUpdater.State, theme: Theme) -> NSBitmapImageRep? {
        let r = CGRect(x: pad, y: pad, width: inner, height: UpdateBannerRenderer.height)
        return renderImage(size: CGSize(width: width, height: r.height + pad * 2)) { ctx in
            ctx.fill(r.insetBy(dx: -pad, dy: -pad), theme.windowFill)
            UpdateBannerRenderer.draw(state, rect: r, theme: theme, ctx: ctx, out: nil)
        }
    }

    // MARK: Activity

    private static var presenter: ActivityPresenter { ActivityPresenter(now: Demo.activityNow, pricing: pricing) }
    private static var aggregates: [HourAggregate] { pricing.map { Demo.activityAggregates(now: Demo.activityNow, pricing: $0) } ?? [] }

    static func demoShares() -> [ShareModel] {
        zip(mockups, [0.01, 0.06]).map { input, burn in
            ShareBuilder.make(activity: presenter.card(input.provider, aggregates: aggregates, range: .day, selection: 4..<8),
                              pace: Presenter(now: now).paceCard(input), mode: .all, includeCost: true, burnInSpan: burn, durationText: "4 hours")
        }
    }

    /// Past weeks for the demo, with the 5-hour sessions count from the demo sessions.
    private static func demoPastWeeks(_ providers: [Provider], collecting: Bool = false) -> [PastWeeksModel] {
        Demo.pastWeeks(collecting: collecting).filter { providers.contains($0.provider) }.map { m in
            guard !m.collecting, let hit = HistoryPresenter.sessionsHit(Demo.sessionHistory(m.provider, now: now), now: now) else { return m }
            var m = m
            m.sessionsHit = hit
            m.chips = [m.chips[0], hit.chip]
            return m
        }
    }

    private static func drawPastWeeks(_ weeks: [PastWeeksModel], legend: Bool, y: CGFloat, theme: Theme, ctx: CGContext?) -> CGFloat {
        if let ctx { PastWeeksRenderer.drawSectionHeader(x: pad, y: y, width: inner, theme: theme, ctx: ctx) }
        let top = y + PastWeeksRenderer.sectionHeaderHeight
        let end = top + stack(weeks, top) { PastWeeksRenderer.draw($0, origin: $1, width: inner, theme: theme, ctx: ctx) }
        if legend, let ctx { PastWeeksRenderer.drawLegend(x: pad, y: end, width: inner, theme: theme, ctx: ctx) }
        return end - y + (legend ? PastWeeksRenderer.legendHeight : 0)
    }

    /// Past weeks on its own: the meter-cell columns and the sessions chips.
    static func pastWeeks(theme: Theme) -> NSBitmapImageRep? {
        let weeks = demoPastWeeks([.claude, .codex])
        let size = CGSize(width: width, height: pad + drawPastWeeks(weeks, legend: true, y: 0, theme: theme, ctx: nil) + pad)
        return renderImage(size: size) { ctx in
            ctx.fill(CGRect(origin: .zero, size: size), theme.windowFill)
            _ = drawPastWeeks(weeks, legend: true, y: pad, theme: theme, ctx: ctx)
        }
    }

    /// The Activity tab drawn offscreen from the demo data with the popover's own renderers.
    static func activity(_ f: ActivityFixture, theme: Theme) -> NSBitmapImageRep? {
        let cards = f.providers.map { presenter.card($0, aggregates: aggregates, range: f.range, selection: f.selection) }
        let summary = presenter.summary(cards, range: f.range, mode: f.mode)
        let weeks = demoPastWeeks(f.providers, collecting: f.collecting)
        /// The tab's card stack from `y0`: summary, provider cards, Past weeks. Returns its height.
        func cardStack(_ y0: CGFloat, _ ctx: CGContext?) -> CGFloat {
            var y = y0 + SummaryCardRenderer.draw(summary, origin: CGPoint(x: pad, y: y0), width: inner, theme: theme, ctx: ctx) + 10
            y += stack(cards, y) { ActivityCardRenderer.draw($0, mode: f.mode, breakdown: .model, origin: $1, width: inner, theme: theme, ctx: ctx) } + 16
            y += drawPastWeeks(weeks, legend: !f.collecting, y: y, theme: theme, ctx: ctx)
            return y - y0 + 2
        }
        let content = cardStack(0, nil)
        var visible = content
        if f.resting {
            // The Limits tab for the mockup accounts sets the resting height, on a 13-inch laptop's usable height less the margin.
            let limits = limits(mockups, theme: theme).size.height + 2
            let chrome = pad + PopoverChrome.headerHeight + 36 + PopoverChrome.footerHeight + pad
            visible = CGFloat(WindowSizing.resting(limitsNatural: Double(limits), screenMax: 900 - 24 - 16)) - chrome
        }
        return Popover(theme: theme, selected: 1) { y, ctx in
            guard let ctx else { return 36 + visible }
            PopoverRootView.drawActivityControls(title: presenter.rangeTitle(f.range), range: f.range, x: pad, y: y, width: inner, theme: theme, ctx: ctx, out: nil)
            let area = CGRect(x: 0, y: y + 36, width: width, height: visible)
            ctx.clipped(to: rectangle(area)) {
                _ = cardStack(area.minY, ctx)
                guard f.resting, content > visible + 4 else { return }
                // The cue, as CardsView draws it over the bottom of the card area.
                ctx.fillVertical(rectangle(CGRect(x: 0, y: area.maxY - 46, width: width, height: 46)), theme.windowFill.alpha(0), theme.windowFill)
                CardsView.drawScrollPill(centerX: width / 2, bottom: area.maxY - 8, theme: theme, ctx: ctx)
            }
            return 36 + visible
        }.image
    }
}

/// An Activity tab to draw (redesign §4 window size, §5 Activity): whole pages for each range and the
/// cached-reads switch, a selection, one provider, and the popover at its resting height with the scroll cue.
struct ActivityFixture {
    var name: String
    var mode: ActivityMode = .all
    var range: ActivityRange = .day
    var selection: Range<Int>? = nil
    var providers: [Provider] = [.claude, .codex]
    var collecting = false
    /// The popover at its resting height (cut off, with the scroll cue) instead of the whole page.
    var resting = false

    @MainActor static let all = [
        ActivityFixture(name: "activity-all-24h", selection: 4..<8),
        ActivityFixture(name: "activity-all-7d", range: .week),
        ActivityFixture(name: "activity-all-30d", range: .month),
        ActivityFixture(name: "activity-new-24h", mode: .newOnly),
        ActivityFixture(name: "activity-new-7d", mode: .newOnly, range: .week, selection: 30..<36),
        ActivityFixture(name: "activity-new-30d", mode: .newOnly, range: .month),
        ActivityFixture(name: "activity-claude-only-24h", providers: [.claude]),
        ActivityFixture(name: "activity-collecting", collecting: true),
        ActivityFixture(name: "popover-activity-resting", resting: true),
        ActivityFixture(name: "popover-activity-resting-new", mode: .newOnly, range: .week, resting: true),
    ]
}
