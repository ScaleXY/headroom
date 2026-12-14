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

        let both = Demo.menuBarItems(options: PresentationOptions())
        let modes = args.contains("--light") ? [false] : args.contains("--dark") ? [true] : [true, false]
        for theme in [Theme.dark, .light] {
            let page = PopoverPage(t: theme)
            func shot(_ name: String, _ image: NSBitmapImageRep?) { png("\(name)-\(theme.isDark ? "dark" : "light")", image) }
            func item(_ name: String, _ items: [MenuBarProviderModel], fan: FanReadout? = nil, runs: RunsMenuBarModel? = nil) {
                shot("statusitem" + name, page.statusItem(items, fan: fan, runs: runs))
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
                for (label, runs) in PopoverPage.runIndicators { item("-runs-" + label, both, runs: runs) }
            }
            guard modes.contains(theme.isDark) else { continue }

            for s in Demo.paceScenarios(now: now) where wants(s.name, "pace") { shot("pace-\(s.name)", page.pace(s.inputs)) }
            // Limits chart fixtures on their own; `all` and `pace` already include them.
            if name == "limits" {
                for s in Demo.limitsScenarios(now: now) {
                    shot("pace-\(s.name)", page.pace(s.inputs))
                    // Settings → Meter off: the reservoir keeps its number and renewal, without the level.
                    if s.name == "limits-ontrack" { shot("pace-limits-nolevel", page.pace(s.inputs) { $0.showsMeter = false }) }
                }
            }
            // Every way a plan's limits can stand to each other, with the menu bar item each gives.
            if wants("every") {
                for s in Demo.everyLimitScenarios(now: now) {
                    shot(s.name, page.pace(s.inputs))
                    item("-\(s.name)", Presenter(now: now, options: PresentationOptions(showPercent: true))
                        .menuBarItems(s.inputs, mode: .both, enabled: Set(Provider.allCases)))
                }
            }
            if wants("activity") {
                // Whole pages for each range and the cached-reads switch, a selection, one provider, and the
                // popover at its resting height with the scroll cue (redesign §4 window size, §5 Activity).
                shot("activity-all-24h", page.activity(selection: 4..<8))
                shot("activity-all-7d", page.activity(range: .week))
                shot("activity-all-30d", page.activity(range: .month))
                shot("activity-new-24h", page.activity(.newOnly))
                shot("activity-new-7d", page.activity(.newOnly, range: .week, selection: 30..<36))
                shot("activity-new-30d", page.activity(.newOnly, range: .month))
                shot("activity-claude-only-24h", page.activity(providers: [.claude]))
                shot("activity-collecting", page.activity(collecting: true))
                shot("popover-activity-resting", page.activity(resting: true))
                shot("popover-activity-resting-new", page.activity(.newOnly, range: .week, resting: true))
                shot("pastweeks", page.pastWeeks())
            }
            if wants("session") {
                for (state, used) in [("idle", 0), ("comfortable", 0.42), ("runsout", 0.6), ("amber", 0.84), ("rose", 0.94), ("blocked", 1)] {
                    shot("session-\(state)", page.sessionCard(used: used))
                }
            }
            if wants("onboarding") {
                for step in OnboardingView.steps.indices { shot("onboarding-\(step + 1)", page.onboarding(step: step)) }
            }
            if wants("settings") {
                for section in SettingsView.Section.allCases { shot("settings-\(section.rawValue + 1)", page.settings(section)) }
            }
            if wants("updates") {
                let states: [(String, AppUpdater.State)] = [
                    ("uptodate", .upToDate), ("available", .available("0.2.0")), ("downloading", .downloading("0.2.0", progress: 0.42)),
                    ("installing", .installing("0.2.0")), ("ready", .ready("0.2.0")), ("failed", .failed("Couldn't reach the update server.")),
                ]
                for (label, state) in states {
                    shot("update-\(label)", page.updateBanner(state))
                    shot("settings-updates-\(label)", page.settings(.updates, update: state))
                }
            }
            guard wants("runs") else { continue }
            for s in Demo.runScenarios(now: now) {
                shot("runs-\(s.name)", page.runs(s))
                if s.name == "settled" { shot("runs-settled-open", page.runs(s, showFinished: true)) }
                // Each run's own page, in each style (Lanes only while live).
                for (i, r) in s.runs.filter({ !$0.hidden }).enumerated() {
                    for style in RunPageStyle.allCases where style == .briefing || !RunsPresenter.isFinished(r) {
                        shot("runpage-\(s.name)-\(i + 1)-\(style.title.lowercased())", page.runs(s, run: r.id, style: style))
                    }
                }
                // And the pages of the runs its other Macs synced.
                for (i, d) in s.remote.enumerated() { shot("runpage-\(s.name)-synced-\(i + 1)-briefing", page.runs(s, run: d.id)) }
            }
            shot("runs-recent", page.recentRuns())
            shot("settings-runs", page.settings(.runs))
            // Runs › Layout in each run page style: the preview follows the pick.
            for style in RunPageStyle.allCases {
                shot("settings-runs-layout-\(style.title.lowercased())", page.settings(.runs, runsPage: .layout) { $0.runPageStyle = style })
            }
            shot("settings-runs-off", page.settings(.runs) { $0.taskTracking = false })
            shot("settings-menubar-runs", page.settings(.menuBar))
            shot("settings-sync-names", page.settings(.sync) { $0.syncEnabled = true; $0.syncTaskNames = true })
        }

        if wants("menubar") { png("menubar", PopoverPage.menuBars()) }
        if wants("runs") { png("menubar-runs", PopoverPage.runMenuBars()) }
        if wants("share") {
            let shares = PopoverPage.demoShares()
            png("share-card-claude", ShareCardRenderer.card(shares[0]))
            png("share-card-codex", ShareCardRenderer.card(shares[1]))
            png("share-snapshot", ShareCardRenderer.snapshot(shares))
            try? ShareBuilder.text(shares).write(to: outDir.appendingPathComponent("share-text.txt"), atomically: true, encoding: .utf8)
        }
        // The widgets' feed built from the mockup fixtures: `HeadroomWidgetPreview <dir> --feed <file>` draws it.
        if wants("widget-feed") { save("widgets-demo.json", try? SnapshotFile.encoder(pretty: true).encode(PopoverPage.demoFeed)) }
        print("rendered \(written) image(s) to \(outDir.path)")
        return 0
    }
}

@MainActor private let pad = PopoverChrome.pad, width = PopoverChrome.width, inner = width - pad * 2
@MainActor private let now = Demo.now
@MainActor private let mockups = [Demo.claudeMockup(now: now), Demo.codexMockup(now: now)]
/// The bundled rates only: renders never read the user's price override.
@MainActor private let pricing = (try? PriceTable.bundled()).map(PricingEngine.init(table:))
@MainActor private let presenter = ActivityPresenter(now: Demo.activityNow, pricing: pricing)
@MainActor private let aggregates = pricing.map { Demo.activityAggregates(now: Demo.activityNow, pricing: $0) } ?? []

/// Composes whole popover pages offscreen (same drawing code as the live popover).
@MainActor
struct PopoverPage {
    let t: Theme

    static var demoFeed: WidgetFeed { WidgetFeedBuilder(now: now).build(mockups, presenter: Presenter(now: now), buckets: UsageBuckets()) }

    /// A whole popover: window, header, `content` and footer.
    @MainActor struct Popover {
        let theme: Theme
        let tabs: [String], selected: Int
        let size: CGSize
        let content: (_ y: CGFloat, _ ctx: CGContext?) -> CGFloat

        /// `content` draws from `y` down when there's a context, and returns the height it takes either way.
        init(theme: Theme, tabs: [String] = ["Limits", "Activity"], selected: Int = 0,
             content: @escaping (_ y: CGFloat, _ ctx: CGContext?) -> CGFloat) {
            (self.theme, self.tabs, self.selected, self.content) = (theme, tabs, selected, content)
            size = CGSize(width: width, height: pad + PopoverChrome.headerHeight + content(0, nil) + PopoverChrome.footerHeight + pad)
        }

        func draw(_ ctx: CGContext) {
            PopoverChrome.drawWindow(CGRect(origin: .zero, size: size), theme: theme, ctx: ctx)
            PopoverChrome.drawHeader(x: pad, y: pad, width: inner, tabs: tabs, selected: selected, theme: theme, ctx: ctx, out: nil)
            let top = pad + PopoverChrome.headerHeight
            PopoverChrome.drawFooter(FooterModel(text: "All systems normal", status: .fresh), x: pad, y: top + content(top, ctx), width: inner,
                                     theme: theme, ctx: ctx, out: nil)
        }

        var image: NSBitmapImageRep? { renderImage(size: size, draw) }
    }

    /// An image of one piece on the window's colour.
    private func sheet(_ size: CGSize, _ draw: @escaping (CGContext) -> Void) -> NSBitmapImageRep? {
        renderImage(size: size) { ctx in
            ctx.fill(CGRect(origin: .zero, size: size), t.windowFill)
            draw(ctx)
        }
    }

    /// `cards` from `y` down, 10 pt apart. Returns the height they take.
    private func stack<Card>(_ cards: [Card], _ y: CGFloat, _ draw: (Card, CGPoint) -> CGFloat) -> CGFloat {
        var end = y
        for (i, card) in cards.enumerated() {
            if i > 0 { end += 10 }
            end += draw(card, CGPoint(x: pad, y: end))
        }
        return end - y
    }

    // MARK: Limits

    private func limits(_ inputs: [PaceInput], configure: (inout PaceCardModel) -> Void = { _ in }) -> Popover {
        let cards = inputs.map { input in
            var card = Presenter(now: now).paceCard(input)
            configure(&card)
            return card
        }
        return Popover(theme: t) { y, ctx in
            stack(cards, y) { PaceCardRenderer.draw($0, origin: $1, width: inner, theme: t, ctx: ctx) }
        }
    }

    func pace(_ inputs: [PaceInput], configure: (inout PaceCardModel) -> Void = { _ in }) -> NSBitmapImageRep? {
        limits(inputs, configure: configure).image
    }

    /// A card cut down to its header and the detailed 5-hour panel.
    func sessionCard(used: Double) -> NSBitmapImageRep? {
        let card = Presenter(now: now).paceCard(Demo.state(.claude, used: 0.46, elapsedH: 90, session: used, now: now))
        guard var module = card.sessionModule else { return nil }
        module.onTop = true
        let height = PaceCardRenderer.sessionModuleHeight(module, width: 360 - 28)
        let r = CGRect(x: 12, y: 12, width: 360, height: 13 + 28 + 12 + height + 14), x = r.minX + 14, w = r.width - 28
        return sheet(CGSize(width: r.width + 24, height: r.height + 24)) { ctx in
            CardChrome.draw(r, provider: .claude, theme: t, ctx: ctx)
            PaceCardRenderer.drawHeader(card, x: x, y: r.minY + 13, w: w, theme: t, ctx: ctx, out: nil)
            PaceCardRenderer.drawSessionModule(module, rect: CGRect(x: x, y: r.minY + 13 + 28 + 12, width: w, height: height), theme: t, ctx: ctx)
        }
    }

    // MARK: Runs

    /// The Runs tab of the popover for one fixture: the list, or, with `run`, that run's own page in
    /// `style`. `showFinished` opens the folded short sessions.
    func runs(_ s: Demo.RunScenario, showFinished: Bool = false, run: String? = nil, style: RunPageStyle = .briefing) -> NSBitmapImageRep? {
        let page = RunsPresenter(now: now, pricing: pricing).page(s.runs, remote: s.remote, expanded: s.expanded, opened: s.opened,
                                                                  allRecent: s.allRecent)
        let card = run.flatMap { id in (page.live + page.recent + page.days.flatMap(\.short)).first { $0.id == id } }
        return Popover(theme: t, tabs: ["Limits", "Activity", "Runs"], selected: 2) { y, ctx in
            guard let card else {
                return RunListRenderer.drawPage(page, showFinished: showFinished, origin: CGPoint(x: pad, y: y), width: inner, theme: t, ctx: ctx) + 2
            }
            // A run's page keeps its way back in a row above it, as the popover does.
            if let ctx {
                let position = page.live.firstIndex { $0.id == card.id }.map { "\($0 + 1) of \(page.live.count) live" } ?? "settled"
                PopoverRootView.drawRunCrumb(position: position, x: pad, y: y, width: inner, theme: t, ctx: ctx, out: nil)
            }
            return 36 + RunPageRenderer.draw(card, style: style, origin: CGPoint(x: pad, y: y + 36), width: inner, theme: t, ctx: ctx) + 2
        }.image
    }

    /// Activity's "Recent runs" section on its own, from the demo receipts.
    func recentRuns() -> NSBitmapImageRep? {
        guard let m = RecentRunsPresenter(now: now, pricing: pricing).model(Demo.recentRunRecords(now: now)) else { return nil }
        let origin = CGPoint(x: pad, y: pad + RecentRunsRenderer.sectionHeaderHeight)
        let size = CGSize(width: width, height: origin.y + RecentRunsRenderer.draw(m, origin: .zero, width: inner, theme: t, ctx: nil) + pad)
        return renderImage(size: size) { ctx in
            PopoverChrome.drawWindow(CGRect(origin: .zero, size: size), theme: t, ctx: ctx)
            RecentRunsRenderer.drawSectionHeader(m, x: pad, y: pad, width: inner, theme: t, ctx: ctx)
            RecentRunsRenderer.draw(m, origin: origin, width: inner, theme: t, ctx: ctx)
        }
    }

    // MARK: Menu bar

    static var runIndicators: [(String, RunsMenuBarModel)] {
        Demo.menuBarRunSets(now: now).compactMap { label, runs in RunsPresenter(now: now).menuBar(runs).map { (label, $0) } }
    }

    /// The status item on its own, at 3×.
    func statusItem(_ items: [MenuBarProviderModel], fan: FanReadout?, runs: RunsMenuBarModel?) -> NSBitmapImageRep? {
        let size = NSSize(width: StatusItemRenderer.width(items, fan: fan, runs: runs), height: StatusItemRenderer.height)
        return StatusItemRenderer.renderBitmap(items, fan: fan, runs: runs, size: size, dark: t.isDark, scale: 3).map(NSBitmapImageRep.init(cgImage:))
    }

    /// The menu bar in every state it has to show, the second with an update waiting.
    static func menuBars() -> NSBitmapImageRep? {
        func state(_ p: Provider, _ used: Double, _ hours: Double, session: Double = 0.3, fault: Fault? = nil) -> PaceInput {
            Demo.state(p, used: used, elapsedH: hours, session: session, fault: fault, now: now)
        }
        return strips([
            mockups, mockups,
            [state(.claude, 0.52, 84), state(.codex, 0.82, 72)],
            [state(.claude, 0.46, 90, session: 0.94), state(.codex, 0.46, 90, session: 1)],
            [state(.claude, 0.46, 90, fault: .offline), state(.codex, 1, 140)],
        ].enumerated().map { (Presenter(now: now).menuBarItems($1, mode: .both, enabled: [.claude, .codex]), nil, $0 == 1) })
    }

    /// The menu bar with the run indicator.
    static func runMenuBars() -> NSBitmapImageRep? {
        strips(runIndicators.map { (Demo.menuBarItems(options: PresentationOptions()), $0.1, false) })
    }

    /// A menu bar strip per row, on dark, light and busy wallpapers.
    private static func strips(_ rows: [(items: [MenuBarProviderModel], runs: RunsMenuBarModel?, badge: Bool)]) -> NSBitmapImageRep? {
        let wallpapers: [[UInt32]] = [[0x1A2150, 0x3B2A5C, 0x0F2F45], [0xD6E4F7, 0xF4E2EC, 0xD8EEE7], [0xE07A2F, 0x2C7A4B, 0xC9D84A, 0x3A3FB0]]
        let size = CGSize(width: 340, height: CGFloat(rows.count * wallpapers.count) * 34 + 6), status = StatusItemRenderer.self
        return renderImage(size: size) { ctx in
            ctx.fill(CGRect(origin: .zero, size: size), rgb(0x808080))
            var r = CGRect(x: 6, y: 6, width: size.width - 12, height: 28)
            for (i, wallpaper) in wallpapers.enumerated() {
                for (items, runs, badge) in rows {
                    let dark = i != 1, w = status.width(items, runs: runs), x = r.maxX - 12 - w
                    ctx.fillLinear(rounded(r, 6), wallpaper.map { rgb($0) }, from: r.origin, to: CGPoint(x: r.maxX, y: r.maxY))
                    ctx.fill(rounded(r, 6), dark ? rgb(0x080810, 0.3) : white(0.45))
                    status.draw(items, in: CGRect(x: x, y: r.midY - 11, width: w, height: 22), dark: dark, updateBadge: badge, ctx: ctx)
                    if let runs { status.drawRuns(runs, x: x + status.metersWidth(items) + 10, mid: r.midY, dark: dark, ctx: ctx) }
                    r.origin.y += 34
                }
            }
        }
    }

    // MARK: Windows

    /// A drawn window at its size, with its corners and traffic lights, from scratch settings.
    private func window(_ make: (AppSettings) -> SettingsCanvas) -> NSBitmapImageRep? {
        let suite = "com.scalexy.headroom.render"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let view = make(AppSettings(defaults: defaults))
        view.appearance = NSAppearance(named: t.isDark ? .darkAqua : .aqua)
        return renderImage(size: view.frame.size, appearance: view.appearance) { ctx in
            let shape = rounded(view.bounds, 12)
            ctx.addPath(shape); ctx.clip()
            view.render(ctx)
            ctx.trafficLights(at: CGPoint(x: 20, y: 18), side: 12, pitch: 20, rim: black(0.12))
            ctx.innerStroke(shape, t.tint(0.12, 0.1), width: 1)
        }
    }

    /// One welcome step as a typical user sees it: both tools found, a timer always on.
    func onboarding(step: Int) -> NSBitmapImageRep? {
        window { settings in
            settings.alwaysShowSessionTimer = step >= 2
            let view = OnboardingView(settings: settings) { p in .signedIn(plan: p == .claude ? "MAX" : "PRO") }
            view.go(to: step, animated: false)
            return view
        }
    }

    func settings(_ section: SettingsView.Section, update: AppUpdater.State = .upToDate, runsPage: SettingsView.RunsPage = .connect,
                         configure: (AppSettings) -> Void = { _ in }) -> NSBitmapImageRep? {
        window { settings in
            settings.alwaysShowSessionTimer = true
            configure(settings)
            let view = SettingsView(settings: settings, model: nil, updater: AppUpdater(settings: settings, preview: update))
            view.select(section, animated: false)
            view.runsPage = runsPage
            return view
        }
    }

    /// The popover banner on its own, at popover width.
    func updateBanner(_ state: AppUpdater.State) -> NSBitmapImageRep? {
        let r = CGRect(x: pad, y: pad, width: inner, height: UpdateBannerRenderer.height)
        return sheet(CGSize(width: width, height: r.height + pad * 2)) { ctx in
            UpdateBannerRenderer.draw(state, rect: r, theme: t, ctx: ctx, out: nil)
        }
    }

    // MARK: Activity

    static func demoShares() -> [ShareModel] {
        zip(mockups, [0.01, 0.06]).map { input, burn in
            ShareBuilder.make(activity: presenter.card(input.provider, aggregates: aggregates, range: .day, selection: 4..<8),
                              pace: Presenter(now: now).paceCard(input), mode: .all, includeCost: true, burnInSpan: burn, durationText: "4 hours")
        }
    }

    /// Past weeks for the demo, with the 5-hour sessions count from the demo sessions.
    private func demoPastWeeks(_ providers: [Provider], collecting: Bool = false) -> [PastWeeksModel] {
        Demo.pastWeeks(collecting: collecting).filter { providers.contains($0.provider) }.map { m in
            guard !m.collecting, let hit = HistoryPresenter.sessionsHit(Demo.sessionHistory(m.provider, now: now), now: now) else { return m }
            var m = m
            m.sessionsHit = hit
            m.chips = [m.chips[0], hit.chip]
            return m
        }
    }

    private func drawPastWeeks(_ weeks: [PastWeeksModel], legend: Bool, y: CGFloat, ctx: CGContext?) -> CGFloat {
        if let ctx { PastWeeksRenderer.drawSectionHeader(x: pad, y: y, width: inner, theme: t, ctx: ctx) }
        let top = y + PastWeeksRenderer.sectionHeaderHeight
        let end = top + stack(weeks, top) { PastWeeksRenderer.draw($0, origin: $1, width: inner, theme: t, ctx: ctx) }
        if legend, let ctx { PastWeeksRenderer.drawLegend(x: pad, y: end, width: inner, theme: t, ctx: ctx) }
        return end - y + (legend ? PastWeeksRenderer.legendHeight : 0)
    }

    /// Past weeks on its own: the meter-cell columns and the sessions chips.
    func pastWeeks() -> NSBitmapImageRep? {
        let weeks = demoPastWeeks([.claude, .codex])
        return sheet(CGSize(width: width, height: pad + drawPastWeeks(weeks, legend: true, y: 0, ctx: nil) + pad)) { ctx in
            _ = drawPastWeeks(weeks, legend: true, y: pad, ctx: ctx)
        }
    }

    /// The Activity tab drawn offscreen from the demo data with the popover's own renderers. `resting` is the
    /// popover at its resting height (cut off, with the scroll cue) instead of the whole page.
    func activity(_ mode: ActivityMode = .all, range: ActivityRange = .day, selection: Range<Int>? = nil, providers: [Provider] = [.claude, .codex],
                  collecting: Bool = false, resting: Bool = false) -> NSBitmapImageRep? {
        let cards = providers.map { presenter.card($0, aggregates: aggregates, range: range, selection: selection) }
        let summary = presenter.summary(cards, range: range, mode: mode)
        let weeks = demoPastWeeks(providers, collecting: collecting)
        /// The tab's card stack from `y0`: summary, provider cards, Past weeks. Returns its height.
        func cardStack(_ y0: CGFloat, _ ctx: CGContext?) -> CGFloat {
            var y = y0 + SummaryCardRenderer.draw(summary, origin: CGPoint(x: pad, y: y0), width: inner, theme: t, ctx: ctx) + 10
            y += stack(cards, y) { ActivityCardRenderer.draw($0, mode: mode, breakdown: .model, origin: $1, width: inner, theme: t, ctx: ctx) } + 16
            y += drawPastWeeks(weeks, legend: !collecting, y: y, ctx: ctx)
            return y - y0 + 2
        }
        let content = cardStack(0, nil)
        var visible = content
        if resting {
            // The Limits tab for the mockup accounts sets the resting height, on a 13-inch laptop's usable height less the margin.
            let limits = limits(mockups).size.height + 2
            let chrome = pad + PopoverChrome.headerHeight + 36 + PopoverChrome.footerHeight + pad
            visible = CGFloat(WindowSizing.resting(limitsNatural: Double(limits), screenMax: 900 - 24 - 16)) - chrome
        }
        return Popover(theme: t, selected: 1) { y, ctx in
            guard let ctx else { return 36 + visible }
            PopoverRootView.drawActivityControls(title: presenter.rangeTitle(range), range: range, x: pad, y: y, width: inner, theme: t, ctx: ctx,
                                                 out: nil)
            let area = CGRect(x: 0, y: y + 36, width: width, height: visible)
            ctx.clipped(to: rectangle(area)) {
                _ = cardStack(area.minY, ctx)
                guard resting, content > visible + 4 else { return }
                // The cue, as CardsView draws it over the bottom of the card area.
                ctx.fillVertical(rectangle(CGRect(x: 0, y: area.maxY - 46, width: width, height: 46)), t.windowFill.alpha(0), t.windowFill)
                CardsView.drawScrollPill(centerX: width / 2, bottom: area.maxY - 8, theme: t, ctx: ctx)
            }
            return 36 + visible
        }.image
    }
}
