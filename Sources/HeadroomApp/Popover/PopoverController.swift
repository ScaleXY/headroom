import AppKit
import HeadroomKit

/// The popover: a borderless glass panel under the status item. Built on open, torn down on close.
@MainActor
final class PopoverController: NSObject {
    let model: AppModel
    let updater: AppUpdater?
    var openSettings: (() -> Void)?
    /// Opens Settings on a section (`SettingsView.Section` raw value).
    var openSettingsSection: ((Int) -> Void)?
    private var panel: NSPanel?
    private var root: PopoverRootView?
    private var monitors: [Any] = []
    /// The status item's screen, until the panel is on one.
    private var openingScreen: NSScreen?
    private var resizeTimer: Timer?
    var isShown: Bool { panel != nil }

    init(model: AppModel, updater: AppUpdater? = nil) {
        self.model = model
        self.updater = updater
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        if isShown { close() } else { show(relativeTo: button) }
    }

    /// `tab` opens on that tab (the Runs tab when a run needs you) instead of the last one used;
    /// `run` opens that run's own page on it.
    func show(relativeTo button: NSStatusBarButton, tab: Int? = nil, run: String? = nil) {
        guard panel == nil, let buttonWindow = button.window else { return }
        let panel = PopoverPanel(contentRect: NSRect(x: 0, y: 0, width: PopoverChrome.width, height: 400),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.acceptsMouseMovedEvents = true
        panel.animationBehavior = .utilityWindow
        panel.appearance = model.settings.appearance.nsAppearance

        // The surface is drawn by PopoverRootView (the mockup's opaque window with a top sheen).
        // NSGlassEffectView and NSVisualEffectView both render in-process with Metal and map a
        // ~190 MB shader archive on open (measured: 163–171 MB peaks vs 35 MB drawn), which breaks
        // the popover memory budget (PLAN §4.4).
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.origin) } ?? NSScreen.main
        openingScreen = screen
        let root = PopoverRootView(model: model, controller: self, tab: tab)
        if tab == PopoverRootView.runsTab { root.openRun(run) }
        // A plain container: a layer-backed `updateLayer` view as the content view itself leaves
        // the window without a server-side surface (AppKit reports it visible; nothing appears).
        let container = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        root.frame = container.bounds
        root.autoresizingMask = [.width, .height]
        container.addSubview(root)
        panel.contentView = container
        self.panel = panel
        self.root = root
        model.popoverOpen = true
        root.rebuild(animated: false)

        // Every opening starts scrolled to the top.
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900), width = PopoverChrome.width
        let height = min(root.windowHeight, visible.height - 16)
        let x = min(max(anchor.midX - width / 2, visible.minX + 8), visible.maxX - width - 8)
        panel.setFrame(NSRect(x: x, y: anchor.minY - 6 - height, width: width, height: height), display: true)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        installMonitors()
    }

    /// The tallest the panel may be: the screen's usable height less a margin.
    var screenMax: Double { ((panel?.screen ?? openingScreen)?.visibleFrame.height ?? 900) - 16 }

    /// Re-fits the panel, keeping its top edge fixed. `animated` eases there over 0.24 s.
    func resize(to height: CGFloat, animated: Bool = false) {
        guard let panel else { return }
        resizeTimer?.invalidate()
        let h = min(height, screenMax), from = panel.frame.height, start = Date()
        guard abs(from - h) > 0.5 else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return setHeight(h) }
        resizeTimer = repeating(every: 1.0 / 60) { [weak self] in
            guard let self, self.panel != nil else { return false }
            let p = min(1, Date().timeIntervalSince(start) / 0.24)
            setHeight(from + (h - from) * (1 - pow(1 - p, 3)))
            return p < 1
        }
    }

    private func setHeight(_ height: CGFloat) {
        guard let panel else { return }
        let f = panel.frame, h = height.rounded()
        panel.setFrame(NSRect(x: f.minX, y: f.maxY - h, width: f.width, height: h), display: true)
        panel.invalidateShadow()
    }

    func close() {
        resizeTimer?.invalidate()
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        root = nil
        model.popoverOpen = false
        // Give back the drawing buffers now and again once AppKit has torn the panel down.
        Memory.relieve()
    }

    /// Called when the model changed.
    func refresh() {
        let appearance = model.settings.appearance.nsAppearance
        if let panel, panel.appearance != appearance { panel.appearance = appearance }
        root?.rebuild(animated: true)
    }

    private func installMonitors() {
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in MainActor.assumeIsolated { self?.close() } },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                // Esc goes back from a run's page first, then closes.
                MainActor.assumeIsolated { if self?.root?.goBack() != true { self?.close() } }
                return nil
            },
        ].compactMap(\.self)
    }
}

final class PopoverPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// A drawn view that keeps the regions its drawing produced: it shows their tooltips, and a soft fill on the one under
/// the pointer when that one asked for it.
@MainActor
class RegionView: DrawnView, NSViewToolTipOwner {
    var out = RenderOutput()
    /// The pointer, in view coordinates, while it's over the view.
    private var pointer: CGPoint?

    /// Draws with fresh regions, so one that's gone can't be clicked.
    override func updateLayer() {
        out = RenderOutput()
        removeAllToolTips()
        super.updateLayer()
        for r in out.regions where r.tooltip != nil { addToolTip(r.rect, owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        out.regions.first { $0.rect.contains(point) && $0.tooltip != nil }?.tooltip ?? ""
    }

    private func hoverRegion(at p: CGPoint?) -> HitRegion? { p.flatMap { p in out.regions.last { $0.hover != nil && $0.rect.contains(p) } } }

    func drawHover(_ ctx: CGContext) {
        if let r = hoverRegion(at: pointer), let radius = r.hover { ctx.fill(rounded(r.rect, radius), theme.tint(0.065, 0.045)) }
    }

    private func move(to p: CGPoint?) {
        if hoverRegion(at: p)?.rect != hoverRegion(at: pointer)?.rect { needsDisplay = true }
        pointer = p
    }

    override func mouseMoved(with event: NSEvent) { move(to: point(event)) }
    override func mouseExited(with event: NSEvent) { move(to: nil) }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsDisplay = true }
        super.setFrameSize(newSize)
    }
}

/// The scrolling part of the popover, only as tall as the visible area: it scrolls what it draws, so no tall backing
/// store exists (a tall one gets GPU tiling, which maps CoreAnimation's Metal archive). Its clicks and scrolls go on to the root.
@MainActor
final class CardsView: RegionView {
    weak var root: PopoverRootView?
    override func render(_ ctx: CGContext) { root?.renderCards(ctx) }
    override func menu(for event: NSEvent) -> NSMenu? { root?.shareMenu(at: point(event)) }
}

/// Fixed header (and Activity controls), a scrolling card stack, fixed footer.
@MainActor
final class PopoverRootView: RegionView {
    let model: AppModel
    weak var controller: PopoverController?
    private let cards = CardsView()
    static let runsTab = 2
    var tab: Int { didSet { model.settings.lastTab = tab } }
    /// Scroll position within the card stack.
    private var offset: CGFloat = 0
    /// The "Scroll for more" pill shows until the first scroll of this opening.
    private var scrolledOnce = false
    private var thumbAlpha: CGFloat = 0
    private var thumbTimer: Timer?

    /// Selected bar range for the Activity span (shared by both providers), and the press on a chart that's dragging it.
    private var selection: Range<Int>?
    private var drag: (chart: HitRegion, anchor: Int)?
    /// The past week whose own page is open in the Activity tab.
    private var historyWeek: (provider: Provider, index: Int)?
    /// The run whose own page is open in the Runs tab; nil for the list.
    private var detailRun: String?
    /// The day's short sessions, opened.
    private var showFinished = false
    /// Run cards showing their finished rows, and rows showing their details (`RunsPresenter.rowKey`), for as long as the
    /// popover is open.
    private var expandedRuns: Set<String> = [], openRows: Set<String> = []
    /// Every finished run of the last day listed.
    private var allRecent = false

    private var paceCards: [PaceCardModel] = []
    private var lastStates: [PacingState?] = []
    private var activityCards: [ActivityCardModel] = []
    private var summary: ActivitySummaryModel?
    /// Activity's control row: "Last 24 hours" over "since Sat 11 AM".
    private var rangeTitle: (title: String, since: String) = ("", "")
    private var weeks: [PastWeeksModel] = []
    private var weekRecords: [Provider: [WeekRecord]] = [:]
    /// The Activity tab's "Recent runs"; nil when there are none or task tracking is off.
    private var recentRuns: RecentRunsModel?
    private var runsPage = RunsPageModel()
    /// The stack's height on the tab that's open, and on the Limits tab: that one sets the window's resting height.
    private var contentHeight: CGFloat = 200, limitsHeight: CGFloat = 200

    init(model: AppModel, controller: PopoverController, tab: Int? = nil) {
        self.model = model
        self.controller = controller
        let last = tab ?? model.settings.lastTab
        self.tab = !model.settings.taskTracking && last == Self.runsTab ? 0 : last
        super.init(frame: NSRect(x: 0, y: 0, width: PopoverChrome.width, height: 400))
        cards.root = self
        addSubview(cards)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: What's shown

    /// The Runs tab is there only while task tracking is on.
    private var showsRuns: Bool { model.settings.taskTracking }
    private var detailCard: RunCardModel? { (runsPage.live + runsPage.recent + runsPage.days.flatMap(\.short)).first { $0.id == detailRun } }

    /// Opens a run's own page (nil: the list), before the first rebuild.
    func openRun(_ id: String?) { detailRun = id }

    /// Back from a run's page; false when there was nowhere to go back to.
    func goBack() -> Bool {
        guard tab == Self.runsTab, detailRun != nil else { return false }
        detailRun = nil
        rebuild(animated: false, toTop: true)
        return true
    }

    /// `toTop` scrolls back to the top (a tab switch or a new page); otherwise the scroll position
    /// stays, within what the content now allows.
    func rebuild(animated: Bool, toTop: Bool = false) {
        let now = Date(), presenter = model.presenter(now: now)
        if toTop { offset = 0 }
        if !showsRuns, tab == Self.runsTab { (tab, offset) = (0, 0) }
        paceCards = model.paceInputs(includeSyncedWeekCost: true).map { presenter.paceCard($0) }
        if tab == 1 {
            let ap = ActivityPresenter(now: now, pricing: model.pricingEngine)
            let aggregates = model.aggregates(), range = model.settings.activityRange, providers = model.settings.enabledProviders.sorted()
            activityCards = providers.filter(\.hasActivity).map { ap.card($0, aggregates: aggregates, range: range, selection: selection) }
            summary = activityCards.isEmpty ? nil : ap.summary(activityCards, range: range, mode: model.settings.activityMode)
            rangeTitle = ap.rangeTitle(range)
            weeks = providers.map { pastWeeks($0, now: now) }
            recentRuns = showsRuns ? RecentRunsPresenter(now: now, pricing: model.pricingEngine).model(RunHistory.shared.records(now: now)) : nil
        }
        if tab == Self.runsTab {
            // This Mac's runs and, when sync shows them, its other Macs': those cards carry no actions.
            runsPage = RunsPresenter(now: now, pricing: model.pricingEngine)
                .page(model.taskRuns, remote: model.remoteRuns(now: now), expanded: expandedRuns, opened: openRows, allRecent: allRecent)
            // A run that's gone (hidden, aged out, its Mac no longer shown) closes its page.
            if detailRun != nil, detailCard == nil { (detailRun, offset) = (nil, 0) }
        }
        let states = paceCards.map { $0.meter?.state }
        if animated, states != lastStates, !lastStates.isEmpty { cards.crossfade(over: 0.15, power: 1) { self.drawStack($0) } }
        lastStates = states
        limitsHeight = stack(nil, resting: true)
        contentHeight = stack(nil)
        // The height only follows the Limits cards themselves (a banner, another provider).
        controller?.resize(to: windowHeight, animated: window?.isVisible == true)
        layoutCards()
        cards.needsDisplay = true
        needsDisplay = true
    }

    private func pastWeeks(_ p: Provider, now: Date) -> PastWeeksModel {
        let input = model.paceInput(p), account = input.reading.flatMap { model.history.account(p, $0.accountKey) }
        let records = (account?.weeks ?? []).suffix(7)
        weekRecords[p] = Array(records)
        // The old 5-hour sessions section's count lives on here, for accounts with a 5-hour limit.
        let sessions = input.reading?.session != nil ? account?.recentSessions(now: now) ?? [] : nil
        return HistoryPresenter.pastWeeks(input, records: Array(records), sessionHitsThisWindow: account?.sessionHitsThisWindow ?? 0,
                                          earlyResetAt: account?.earlyResetAt, sessions: sessions, now: now)
    }

    // MARK: Size and scrolling

    private var showsBanner: Bool { historyWeek == nil && UpdateBannerRenderer.shows(controller?.updater) }
    private var bannerSpace: CGFloat { showsBanner ? UpdateBannerRenderer.space : 0 }
    /// Activity keeps a row of controls above its cards; a run's page keeps its way back.
    private var hasControls: Bool { historyWeek == nil && (tab == 1 || tab == Self.runsTab && detailRun != nil) }
    private var topHeight: CGFloat { PopoverChrome.pad + PopoverChrome.headerHeight + bannerSpace + (hasControls ? 36 : 0) }
    private let bottomHeight = PopoverChrome.footerHeight + PopoverChrome.pad

    /// The height the panel should have now: the same on every tab, whatever is scrolled.
    var windowHeight: CGFloat {
        let limits = PopoverChrome.pad + PopoverChrome.headerHeight + bannerSpace + limitsHeight + bottomHeight
        return WindowSizing.resting(limitsNatural: limits, screenMax: controller?.screenMax ?? 884)
    }

    private func sizing(_ height: CGFloat) -> WindowSizing { WindowSizing(height: height, chrome: 0, content: contentHeight, offset: offset) }

    /// 1:1 with the deltas; the window stays as it is.
    override func scrollWheel(with event: NSEvent) {
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
        guard dy != 0 else { return }
        if !scrolledOnce { scrolledOnce = true; cards.needsDisplay = true }
        var s = sizing(windowHeight - topHeight - bottomHeight)
        s.scroll(down: -dy)
        guard s.offset != offset else { return }
        offset = s.offset
        flashThumb()
    }

    /// Shows the scroll indicator; it fades once the scroll has stopped. Drawn here like
    /// everything else: an NSScroller would bring the GPU-backed material with it.
    private func flashThumb() {
        let shown = Date()
        thumbAlpha = 1
        thumbTimer?.invalidate()
        thumbTimer = repeating(every: 1.0 / 30) { [weak self] in
            let fade = (Date().timeIntervalSince(shown) - 0.7) / 0.25
            guard let self, fade > 0 else { return self != nil }
            thumbAlpha = max(0, 1 - fade)
            cards.needsDisplay = true
            return fade < 1
        }
        cards.needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutCards()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutCards()
    }

    private func layoutCards() {
        let frame = NSRect(x: 0, y: topHeight, width: bounds.width, height: max(bounds.height - topHeight - bottomHeight, 40))
        if cards.frame != frame { cards.frame = frame; cards.needsDisplay = true }
        offset = sizing(frame.height).offset
    }

    // MARK: Drawing

    override func render(_ ctx: CGContext) {
        let t = theme, pad = PopoverChrome.pad, c = Canvas(ctx, t, out, x: pad, y: pad, w: bounds.width - pad * 2)
        PopoverChrome.drawWindow(bounds, theme: t, ctx: ctx)
        c.chromeHeader(tabs: historyWeek != nil ? ["Back"] : ["Limits", "Activity"] + (showsRuns ? ["Runs"] : []), selected: historyWeek != nil ? -1 : tab)
        c.y += PopoverChrome.headerHeight
        if showsBanner, let state = controller?.updater?.state {
            UpdateBannerRenderer.draw(state, rect: CGRect(pad, c.y, c.w, UpdateBannerRenderer.height), theme: t, ctx: ctx, out: out)
        }
        c.y += bannerSpace
        if hasControls, tab == 1 { c.activityControls(title: rangeTitle, range: model.settings.activityRange) }
        if hasControls, tab == Self.runsTab {
            // "2 of 4 live": where the open run sits.
            let live = runsPage.live.firstIndex { $0.id == detailRun }.map { "\($0 + 1) of \(runsPage.live.count) live" }
            c.runCrumb(position: live ?? detailCard.map { _ in "settled" })
        }
        drawHover(ctx)
        c.y = bounds.height - bottomHeight
        c.chromeFooter(model.footer)
    }

    fileprivate func renderCards(_ ctx: CGContext) {
        drawStack(ctx, cards.out)
        cards.drawHover(ctx)
        let view = cards.bounds, t = theme, s = sizing(view.height)
        // While more sits below, and until the first scroll of this opening, the pill.
        if s.hasMoreBelow { Canvas(ctx, t).scrollCue(view, pill: !scrolledOnce) }
        if thumbAlpha > 0.01, let thumb = s.thumb() {
            ctx.fill(rounded(CGRect(view.width - 8, thumb.y + 2, 4, thumb.length - 4), 2), t.ink.fade((t.isDark ? 0.42 : 0.34) * thumbAlpha))
        }
    }

    /// The card stack from where it's scrolled to.
    private func drawStack(_ ctx: CGContext, _ out: RenderOutput? = nil) {
        ctx.withState {
            ctx.translateBy(x: 0, y: -offset)
            _ = stack(ctx, out)
        }
        for i in out?.regions.indices ?? 0..<0 { out?.regions[i].rect.origin.y -= offset }
    }

    /// Lays out the card stack and draws it, unless `ctx` is nil. Returns its height. `resting` measures the Limits tab,
    /// whichever is open.
    private func stack(_ ctx: CGContext?, _ out: RenderOutput? = nil, resting: Bool = false) -> CGFloat {
        let t = theme, pad = PopoverChrome.pad, tab = resting ? 0 : tab, settings = model.settings
        let c = Canvas(ctx, t, out, x: pad, w: PopoverChrome.width - pad * 2)
        var at: CGPoint { CGPoint(x: pad, y: c.y) }
        /// Each provider's card 10 pt under the one before, as a region to right-click under the ones in it.
        func each<Card>(_ cards: [Card], _ provider: (Card) -> Provider, _ draw: (Card) -> CGFloat) {
            for (i, card) in cards.enumerated() {
                if i > 0 { c.y += 10 }
                let first = out?.regions.count ?? 0, h = draw(card)
                out?.regions.insert(HitRegion(rect: CGRect(pad, c.y, c.w, h), action: .card(provider(card))), at: first)
                c.y += h
            }
        }
        if !resting, let week = historyWeek, let records = weekRecords[week.provider], week.index <= records.count {
            each([week], \.provider) {
                HistoryCardRenderer.draw(provider: $0.provider, record: $0.index < records.count ? records[$0.index] : nil, origin: at, width: c.w,
                                         theme: t, ctx: ctx)
            }
            c.y += 4
        } else if tab == 0, paceCards.isEmpty {
            let r = CGRect(pad, c.y, c.w, 80)
            if let ctx { CardChrome.draw(r, provider: nil, theme: t, ctx: ctx) }
            c.text("Every provider is turned off in Settings.", F.sf(13, 500), t.muted, x: r.midX, mid: r.midY, .center)
            c.y += 80
        } else if tab == 0 {
            each(paceCards, \.provider) { PaceCardRenderer.draw($0, origin: at, width: c.w, theme: t, ctx: ctx, out: out) }
            c.y += 2
        } else if tab == Self.runsTab {
            c.y += 2 + (detailCard.map { RunPageRenderer.draw($0, style: settings.runPageStyle, origin: at, width: c.w, theme: t, ctx: ctx, out: out) }
                ?? RunListRenderer.drawPage(runsPage, showFinished: showFinished, origin: at, width: c.w, theme: t, ctx: ctx, out: out))
        } else {
            if let summary { c.y += SummaryCardRenderer.draw(summary, origin: at, width: c.w, theme: t, ctx: ctx, out: out) + 10 }
            each(activityCards, \.provider) {
                ActivityCardRenderer.draw($0, mode: settings.activityMode, breakdown: settings.breakdown, origin: at, width: c.w, theme: t, ctx: ctx, out: out)
            }
            c.y += 16
            if let ctx { PastWeeksRenderer.drawSectionHeader(x: pad, y: c.y, width: c.w, theme: t, ctx: ctx) }
            c.y += PastWeeksRenderer.sectionHeaderHeight
            each(weeks, \.provider) { PastWeeksRenderer.draw($0, origin: at, width: c.w, theme: t, ctx: ctx, out: out) }
            if weeks.contains(where: { !$0.collecting }) {
                if let ctx { PastWeeksRenderer.drawLegend(x: pad, y: c.y, width: c.w, theme: t, ctx: ctx) }
                c.y += PastWeeksRenderer.legendHeight
            }
            if let recentRuns {
                c.y += 12
                if let ctx { RecentRunsRenderer.drawSectionHeader(recentRuns, x: pad, y: c.y, width: c.w, theme: t, ctx: ctx) }
                c.y += RecentRunsRenderer.sectionHeaderHeight
                c.y += RecentRunsRenderer.draw(recentRuns, origin: at, width: c.w, theme: t, ctx: ctx, out: out) + 4
            }
            c.y += 2
        }
        return c.y
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        let view = cards.frame.contains(point(event)) ? cards : self, at = view.point(event)
        guard let region = view.out.regions.last(where: { $0.rect.contains(at) && $0.action != .none }) else { return }
        var toTop = false
        switch region.action {
        case .none, .card: return
        case .refresh: return model.refreshNow()
        case .settings:
            controller?.close()
            controller?.openSettings?()
            return
        case .connectAgents:
            controller?.close()
            controller?.openSettingsSection?(SettingsView.Section.runs.rawValue)
            return
        case .update: controller?.updater?.installAndRelaunch(); return
        case .dismissUpdate: controller?.updater?.snooze(); return
        case .breakdownMenu: return breakdownMenu.popUpMenu(at, in: view)
        case .runMenu(let id): runMenu(id)?.popUpMenu(CGPoint(x: region.rect.minX, y: region.rect.maxY + 2), in: view); return
        case .runButton(let id, let button): return perform(button, on: id)
        case .closeRun: _ = goBack(); return
        case .tab(let i):
            // A past week's page has one tab, back to the others.
            if historyWeek != nil { historyWeek = nil } else { tab = i }
            (detailRun, toTop) = (nil, true)
        case .openWeek(let provider, let i): (historyWeek, toTop) = ((provider, i), true)
        case .openRun(let id): (detailRun, toTop) = (id, true)
        case .toggleRun(let id): expandedRuns.formSymmetricDifference([id])
        case .toggleRow(let run, let row): openRows.formSymmetricDifference([RunsPresenter.rowKey(run: run, row: row)])
        case .toggleFinished: showFinished.toggle()
        case .moreRecent: allRecent.toggle()
        case .activityMode(let i): model.settings.activityMode = ActivityMode(rawValue: i) ?? .all
        case .activityRange(let i): (model.settings.activityRange, selection) = (ActivityRange(rawValue: i) ?? .day, nil)
        case .clearSelection: selection = nil
        case .bars(let count):
            // The whole span from there on a double click; otherwise grab the handle under the press, or start a new selection.
            let i = bar(at: at, in: region), s = selection ?? 0..<count
            if event.clickCount == 2 {
                selection = i..<count
            } else {
                let anchor = s.count > 1 && i == s.lowerBound ? s.upperBound - 1 : s.count > 1 && i == s.upperBound - 1 ? s.lowerBound : i
                drag = (region, anchor)
                selection = min(anchor, i)..<(max(anchor, i) + 1)
            }
        }
        rebuild(animated: false, toTop: toTop)
    }

    /// The bar of a chart under `p`, or the nearest one.
    private func bar(at p: CGPoint, in chart: HitRegion) -> Int {
        guard case .bars(let count) = chart.action else { return 0 }
        return min(max(Int((p.x - chart.rect.minX) / chart.rect.width * CGFloat(count)), 0), count - 1)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let i = bar(at: cards.point(event), in: drag.chart), s = min(drag.anchor, i)..<(max(drag.anchor, i) + 1)
        if s != selection {
            selection = s
            rebuild(animated: false)
        }
    }

    override func mouseUp(with event: NSEvent) { drag = nil }

    private var breakdownMenu: NSMenu {
        NSMenu(BreakdownKind.allCases.map { kind in
            MenuAction(kind.title, state: kind == model.settings.breakdown ? .on : .off) {
                self.model.settings.breakdown = kind
                self.rebuild(animated: false)
            }
        })
    }

    // MARK: Run actions

    private func taskRun(_ id: String) -> TaskRun? { model.taskRuns.first { $0.id == id } }

    /// What a run's buttons and its menu do. The run is looked up when it's picked: it may have gone since.
    private func perform(_ button: HitRegion.RunButton, on id: String) {
        guard let run = taskRun(id) else { return }
        switch button {
        case .openSession:
            controller?.close()
            RunActions.openSession(run)
        case .copyResume: RunActions.copyResumeCommand(run)
        case .close:
            // Asks first: closing cancels the run's open tasks. Neutral, not a failure. The popover
            // closes so the alert isn't left behind it.
            let title = RunsPresenter(now: Date()).label(run), alert = NSAlert()
            controller?.close()
            alert.messageText = "Close “\(title)”?"
            alert.informativeText = "Its open tasks are set aside and it moves to the settled runs. The agent itself isn't stopped, and resuming the session opens it again."
            alert.addButton(withTitle: "Close Run")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { RunActions.close(run.id) }
        }
    }

    /// Open (or resume) the session, copy the resume command, hide, close: what the run allows.
    private func runMenu(_ id: String) -> NSMenu? {
        guard let actions = taskRun(id).map(RunsPresenter.actions) else { return nil }
        let session = actions.openSession || actions.copyResume
        func action(_ title: String, _ button: HitRegion.RunButton, shown: Bool, enabled: Bool = true) -> NSMenuItem? {
            shown ? MenuAction(title, enabled: enabled) { self.perform(button, on: id) } : nil
        }
        return NSMenu([
            action(actions.resume ? "Resume Session" : "Open Session", .openSession, shown: session, enabled: actions.openSession),
            action("Copy Resume Command", .copyResume, shown: session, enabled: actions.copyResume),
            session ? .separator() : nil,
            MenuAction("Hide This Run") { RunActions.hide(id) },
            action("Close Run…", .close, shown: actions.close),
        ], autoenables: false)
    }

    // MARK: Share menu (right-click)

    fileprivate func shareMenu(at p: CGPoint) -> NSMenu? {
        let card = cards.out.regions.first { if case .card = $0.action { $0.rect.contains(p) } else { false } }
        guard case .card(let provider) = card?.action else { return nil }
        let shares = { ShareFactory(model: self.model, selection: self.selection).shares() }
        return NSMenu([
            MenuAction("Copy Card") { shares().first { $0.provider == provider }.flatMap(ShareCardRenderer.card).map(Pasteboard.copy) },
            MenuAction("Copy Snapshot") { ShareCardRenderer.snapshot(shares()).map(Pasteboard.copy) },
            MenuAction("Copy as Text") { Pasteboard.copy(ShareBuilder.text(shares().filter { $0.provider == provider })) },
        ])
    }
}

private extension NSMenu {
    func popUpMenu(_ p: CGPoint, in view: NSView) { _ = popUp(positioning: nil, at: p, in: view) }
}

@MainActor
enum Pasteboard {
    static func copy(_ image: NSBitmapImageRep) {
        guard let png = image.representation(using: .png, properties: [:]) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Assembles share models from live state (selected Activity span + pace).
@MainActor
struct ShareFactory {
    let model: AppModel
    let selection: Range<Int>?

    func shares() -> [ShareModel] {
        let now = Date()
        let ap = ActivityPresenter(now: now, pricing: model.pricingEngine)
        let presenter = model.presenter(now: now)
        let aggregates = model.aggregates()
        let range = model.settings.activityRange
        return model.settings.enabledProviders.sorted().map { p in
            let card = ap.card(p, aggregates: aggregates, range: range, selection: selection)
            let input = model.paceInput(p)
            let pace = presenter.paceCard(input)
            let span = card.bars.isEmpty ? (now, now) : (card.bars[card.selection.lowerBound].start, min(card.bars[card.selection.upperBound - 1].end, now))
            let used = allowanceUsed(input, from: span.0, to: span.1)
            return ShareBuilder.make(activity: card, pace: pace, mode: model.settings.activityMode, includeCost: model.settings.costOnShares,
                                     burnInSpan: used, durationText: TimeFormat.spokenSpan(span.1.timeIntervalSince(span.0)))
        }
    }

    /// Share of the leading limit's allowance (the number beside it) used over the span, from glide samples (nil when unknown).
    private func allowanceUsed(_ input: PaceInput, from a: Date, to b: Date) -> Double? {
        guard let h = input.stack(now: b, policy: model.settings.policy)?.lead.window, let samples = input.samples[h.id], samples.count >= 2,
              let start = h.windowStart, a >= start else { return nil }
        func used(at t: Date) -> Double? {
            guard let after = samples.firstIndex(where: { $0.time >= t }) else { return samples.last?.used }
            if after == 0 { return samples[0].used }
            let s0 = samples[after - 1], s1 = samples[after]
            let f = s1.time.timeIntervalSince(s0.time) > 0 ? t.timeIntervalSince(s0.time) / s1.time.timeIntervalSince(s0.time) : 0
            return s0.used + (s1.used - s0.used) * f
        }
        guard let ua = used(at: a), let ub = used(at: b) else { return nil }
        return max(0, ub - ua)
    }
}
