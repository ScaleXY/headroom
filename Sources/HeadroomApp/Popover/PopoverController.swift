import AppKit
import HeadroomCore
import HeadroomKit
import HeadroomPresent

/// The popover: a borderless glass panel under the status item. Built on open, torn down on close.
@MainActor
final class PopoverController: NSObject {
    let model: AppModel
    let updater: AppUpdater?
    var openSettings: (() -> Void)?
    /// Opens Settings on a section (`SettingsView.Section` raw value). When the app hasn't set
    /// it, `openRunsSettings` opens Settings and then picks the section on its window.
    var openSettingsSection: ((Int) -> Void)?
    private var panel: NSPanel?
    private var root: PopoverRootView?
    private var monitors: [Any] = []
    /// The opening screen's usable height, until the panel is on a screen.
    private var openingScreenMax: CGFloat = 884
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
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        openingScreenMax = Self.screenMax(of: NSScreen.screens.first { $0.frame.contains(buttonRect.origin) } ?? NSScreen.main)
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
        position(panel, under: buttonRect, height: root.windowHeight)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        installMonitors()
    }

    private func position(_ panel: NSPanel, under buttonRect: NSRect, height: CGFloat) {
        let screen = NSScreen.screens.first { $0.frame.contains(buttonRect.origin) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let h = min(height, visible.height - 16)
        var x = buttonRect.midX - PopoverChrome.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - PopoverChrome.width - 8)
        let y = buttonRect.minY - 6 - h
        panel.setFrame(NSRect(x: x, y: y, width: PopoverChrome.width, height: h), display: true)
    }

    /// The tallest the panel may be: the screen's usable height less a margin.
    var screenMax: CGFloat { panel?.screen.map(Self.screenMax(of:)) ?? openingScreenMax }

    private static func screenMax(of screen: NSScreen?) -> CGFloat {
        (screen?.visibleFrame.height ?? 900) - 16
    }

    /// Re-fits the panel, keeping its top edge fixed. `animated` eases there over 0.24 s.
    func resize(to height: CGFloat, animated: Bool = false) {
        guard let panel else { return }
        resizeTimer?.invalidate()
        resizeTimer = nil
        let h = min(height, screenMax)
        let from = panel.frame.height
        guard abs(from - h) > 0.5 else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return setHeight(h) }
        let start = Date()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel != nil else { return }
                let p = min(1, Date().timeIntervalSince(start) / 0.24)
                let eased = 1 - pow(1 - p, 3)
                self.setHeight(from + (h - from) * CGFloat(eased))
                if p >= 1 { self.resizeTimer?.invalidate(); self.resizeTimer = nil }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        resizeTimer = t
    }

    private func setHeight(_ h: CGFloat) {
        guard let panel else { return }
        var f = panel.frame
        let top = f.maxY
        f.size.height = h.rounded()
        f.origin.y = top - f.size.height
        panel.setFrame(f, display: true)
        panel.invalidateShadow()
    }

    func close() {
        resizeTimer?.invalidate()
        resizeTimer = nil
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

    /// Settings on its Runs section, where agents are connected.
    func openRunsSettings() {
        close()
        let section = SettingsView.Section.runs.rawValue
        if let openSettingsSection { return openSettingsSection(section) }
        openSettings?()
        for w in NSApp.windows { (w.windowController as? SettingsWindowController)?.show(section: section) }
    }

    /// Called when the model changed.
    func refresh() {
        if let panel, panel.appearance != model.settings.appearance.nsAppearance { panel.appearance = model.settings.appearance.nsAppearance }
        root?.rebuild(animated: true)
    }

    private func installMonitors() {
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            // Esc goes back from a run's page first, then closes.
            if event.keyCode == 53 { MainActor.assumeIsolated { if self?.root?.goBack() != true { self?.close() } }; return nil }
            return event
        }) { monitors.append(m) }
    }
}

final class PopoverPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - Root view

/// Fixed header (and Activity controls), a scrolling card stack, fixed footer.
@MainActor
final class PopoverRootView: NSView, NSViewToolTipOwner {
    let model: AppModel
    weak var controller: PopoverController?
    private let cards: CardsView
    private var out = RenderOutput()
    var tab: Int { didSet { model.settings.lastTab = tab } }

    init(model: AppModel, controller: PopoverController, tab: Int? = nil) {
        self.model = model
        self.controller = controller
        let last = tab ?? model.settings.lastTab
        self.tab = !model.settings.taskTracking && last == Self.runsTab ? 0 : last
        cards = CardsView(model: model)
        super.init(frame: NSRect(x: 0, y: 0, width: PopoverChrome.width, height: 400))
        cards.root = self
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(cards)
    }

    override var wantsUpdateLayer: Bool { true }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var theme: Theme { Theme.current(for: effectiveAppearance) }

    static let runsTab = 2
    /// The Runs tab is there only while task tracking is on.
    private var showsRuns: Bool { model.settings.taskTracking }
    private var tabs: [String] { showsRuns ? ["Limits", "Activity", "Runs"] : ["Limits", "Activity"] }

    private var showsBanner: Bool { cards.historyWeek == nil && UpdateBannerRenderer.shows(controller?.updater) }
    private var bannerSpace: CGFloat { showsBanner ? UpdateBannerRenderer.space : 0 }
    /// Activity keeps a row of controls above its cards; a run's page keeps its way back.
    private var hasControls: Bool { cards.historyWeek == nil && (tab == 1 || (tab == Self.runsTab && showsRuns && cards.detailRun != nil)) }
    var topHeight: CGFloat { PopoverChrome.pad + PopoverChrome.headerHeight + bannerSpace + (hasControls ? 36 : 0) }
    var bottomHeight: CGFloat { PopoverChrome.footerHeight + PopoverChrome.pad }

    // MARK: Window size and scrolling

    /// The "Scroll for more" pill shows until the first scroll of this opening.
    private(set) var scrolledOnce = false

    /// The Limits tab's natural height, measured without drawing, whichever tab is showing.
    private var limitsNatural: CGFloat {
        PopoverChrome.pad + PopoverChrome.headerHeight + bannerSpace + cards.limitsHeight + bottomHeight
    }

    private var sizing: WindowSizing {
        let height = WindowSizing.resting(limitsNatural: Double(limitsNatural), screenMax: Double(controller?.screenMax ?? 884))
        return WindowSizing(height: height, chrome: Double(topHeight + bottomHeight), content: Double(cards.contentHeight), offset: Double(cards.offset))
    }

    /// The height the panel should have now: the same on every tab, whatever is scrolled.
    var windowHeight: CGFloat { CGFloat(sizing.height) }

    /// Scrolls the cards; the window stays as it is.
    func scroll(down dy: CGFloat) {
        guard dy != 0 else { return }
        if !scrolledOnce { scrolledOnce = true; cards.needsDisplay = true }
        var s = sizing
        s.scroll(down: Double(dy))
        guard CGFloat(s.offset) != cards.offset else { return }
        cards.setOffset(CGFloat(s.offset))
        cards.flashThumb()
    }

    override func scrollWheel(with event: NSEvent) { cards.scrollWheel(with: event) }

    /// A run's page: "‹ Runs" back to the list on the left, where the run sits on the right.
    static func drawRunCrumb(position: String?, x: CGFloat, y: CGFloat, width: CGFloat, theme t: Theme, ctx: CGContext, out: RenderOutput?) {
        let label = Text("Runs", F.sf(12.5, 600), t.azure)
        let mid = y + 13
        let chevron = CGMutablePath()
        chevron.move(to: CGPoint(x: x + 8, y: mid - 4.5)); chevron.addLine(to: CGPoint(x: x + 3.5, y: mid)); chevron.addLine(to: CGPoint(x: x + 8, y: mid + 4.5))
        ctx.stroke(chevron, t.azure, width: 1.8, cap: .round, join: .round)
        label.draw(x: x + 12, capCenter: mid, in: ctx)
        out?.add(CGRect(x: x - 4, y: y, width: label.width + 24, height: 26), tooltip: "Back to every run (Esc)", action: .closeRun, hover: 8)
        if let position {
            RunCardRenderer.fit(position, F.sf(11.5, 550, tabular: true), t.muted, width: width - label.width - 40)
                .draw(x: x + width - 3, capCenter: mid, align: .right, in: ctx)
        }
    }

    /// Activity's fixed control row: what the range covers on the left ("Last 24 hours" over
    /// "since Sat 11 AM"), the 24H · 7D · 30D control on the right.
    static func drawActivityControls(title: (title: String, since: String), range: ActivityRange, x: CGFloat, y: CGFloat, width: CGFloat,
                                     theme t: Theme, ctx: CGContext, out: RenderOutput?) {
        let ranges = Segmented(items: ActivityRange.allCases.map(\.label), selected: range.rawValue, font: F.sf(11.5, 600), padX: 10, height: 26)
        let r = CGRect(x: x + width - 1 - ranges.width, y: y, width: ranges.width, height: 26)
        ranges.draw(in: r, theme: t, ctx: ctx, out: out) { .activityRange($0) }
        let room = r.minX - 8 - (x + 3)
        Text(ActivityCardRenderer.fit(title.title, font: F.sf(13, 650), width: room), F.sf(13, 650), t.ink, kern: -0.065).draw(x: x + 3, capCenter: y + 6, in: ctx)
        Text(ActivityCardRenderer.fit(title.since, font: F.sf(11, 500), width: room), F.sf(11, 500), t.muted).draw(x: x + 3, capCenter: y + 21, in: ctx)
    }

    /// Opens a run's own page (nil: the list), before the first rebuild.
    func openRun(_ id: String?) { cards.detailRun = id }

    /// Back from a run's page; false when there was nowhere to go back to.
    func goBack() -> Bool {
        guard tab == Self.runsTab, cards.detailRun != nil else { return false }
        cards.detailRun = nil
        rebuild(animated: false, toTop: true)
        return true
    }

    /// `toTop` scrolls back to the top (a tab switch or a new page); otherwise the scroll position
    /// stays, within what the content now allows.
    func rebuild(animated: Bool, toTop: Bool = false) {
        if !showsRuns, tab == Self.runsTab { tab = 0 }
        cards.tab = tab
        cards.rebuild(animated: animated)
        if toTop { cards.setOffset(0) }
        // The height only follows the Limits cards themselves (a banner, another provider).
        controller?.resize(to: windowHeight, animated: window?.isVisible == true)
        layoutCards()
        cards.needsDisplay = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutCards()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        layoutCards()
        needsDisplay = true
    }

    /// The card view is only as tall as the visible area and scrolls itself, so no tall backing
    /// store exists (a tall one gets GPU tiling, which maps CoreAnimation's Metal archive).
    private func layoutCards() {
        let h = max(bounds.height - topHeight - bottomHeight, 40)
        let frame = NSRect(x: 0, y: topHeight, width: bounds.width, height: h)
        if cards.frame != frame { cards.frame = frame; cards.needsDisplay = true }
        cards.clampOffset()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        cards.needsDisplay = true
    }

    override func updateLayer() {
        // Fresh regions each pass, so a banner that's gone can't be clicked.
        out = RenderOutput()
        CPUCanvas.update(self) { ctx in self.drawContent(ctx) }
        for r in out.regions where r.tooltip != nil { addToolTip(r.rect, owner: self, userData: nil) }
    }

    private func drawContent(_ ctx: CGContext) {
        let t = theme
        removeAllToolTips()
        PopoverChrome.drawWindow(bounds, theme: t, ctx: ctx, opaque: true)
        let pad = PopoverChrome.pad, cw = bounds.width - pad * 2
        if let week = cards.historyWeek {
            PopoverChrome.drawHeader(x: pad, y: pad, width: cw, title: "Headroom", tabs: ["Back"], selected: -1, theme: t, ctx: ctx, out: out)
            out.regions = out.regions.map { var r = $0; if case .tab = r.action { r.action = .tab(-1) }; return r }
            _ = week
        } else {
            PopoverChrome.drawHeader(x: pad, y: pad, width: cw, tabs: tabs, selected: tab, theme: t, ctx: ctx, out: out)
        }
        if showsBanner, let state = controller?.updater?.state {
            let r = CGRect(x: pad, y: pad + PopoverChrome.headerHeight, width: cw, height: UpdateBannerRenderer.height)
            UpdateBannerRenderer.draw(state, rect: r, theme: t, ctx: ctx, out: out)
        }
        if tab == 1 && cards.historyWeek == nil {
            Self.drawActivityControls(title: cards.rangeTitle, range: model.settings.activityRange, x: pad, y: pad + PopoverChrome.headerHeight + bannerSpace,
                                      width: cw, theme: t, ctx: ctx, out: out)
        }
        if tab == Self.runsTab && hasControls {
            let y = pad + PopoverChrome.headerHeight + bannerSpace
            Self.drawRunCrumb(position: cards.detailPosition, x: pad, y: y, width: cw, theme: t, ctx: ctx, out: out)
        }
        Hover.draw(out.regions, at: hoverPoint, theme: t, ctx: ctx)
        PopoverChrome.drawFooter(model.footer, x: pad, y: bounds.height - bottomHeight, width: cw, theme: t, ctx: ctx, out: out)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        out.regions.first { $0.rect.contains(point) && $0.tooltip != nil }?.tooltip ?? ""
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let region = out.regions.last(where: { $0.rect.contains(p) && $0.action != .none }) else { return }
        switch region.action {
        case .tab(let i):
            if i < 0 { cards.historyWeek = nil } else { tab = i }
            cards.detailRun = nil
            rebuild(animated: false, toTop: true)
        case .closeRun:
            _ = goBack()
        case .activityRange(let i):
            model.settings.activityRange = ActivityRange(rawValue: i) ?? .day
            cards.selection = nil
            rebuild(animated: false)
        case .refresh:
            model.refreshNow()
        case .settings:
            controller?.close()
            controller?.openSettings?()
        case .update:
            controller?.updater?.installAndRelaunch()
        case .dismissUpdate:
            controller?.updater?.snooze()
        default: break
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Hover

    private var hoverPoint: CGPoint?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if Hover.region(out.regions, at: p)?.rect != Hover.region(out.regions, at: hoverPoint)?.rect { needsDisplay = true }
        hoverPoint = p
    }

    override func mouseExited(with event: NSEvent) {
        if Hover.region(out.regions, at: hoverPoint) != nil { needsDisplay = true }
        hoverPoint = nil
    }
}

/// The popover's hover: the region under the pointer that asked for one gets a soft fill.
@MainActor
enum Hover {
    static func region(_ regions: [HitRegion], at p: CGPoint?) -> HitRegion? {
        guard let p else { return nil }
        return regions.last { $0.hover != nil && $0.rect.contains(p) }
    }

    static func draw(_ regions: [HitRegion], at p: CGPoint?, theme t: Theme, ctx: CGContext) {
        guard let r = region(regions, at: p), let radius = r.hover else { return }
        ctx.fill(rounded(r.rect, radius), t.isDark ? white(0.065) : black(0.045))
    }
}

// MARK: - Cards

@MainActor
final class CardsView: NSView, NSViewToolTipOwner {
    let model: AppModel
    weak var root: PopoverRootView?
    var tab = 0 { didSet { if tab != oldValue { offset = 0 } } }
    /// Scroll position within the card stack.
    private(set) var offset: CGFloat = 0
    /// Selected bar range for the Activity span (shared by both providers).
    var selection: Range<Int>?
    var historyWeek: (provider: Provider, index: Int)?
    private(set) var contentHeight: CGFloat = 200
    /// The Limits tab's card stack, measured on every tab: it sets the window's resting height.
    private(set) var limitsHeight: CGFloat = 200
    /// Activity's control row: "Last 24 hours" over "since Sat 11 AM".
    private(set) var rangeTitle: (title: String, since: String) = ("", "")

    private var paceCards: [PaceCardModel] = []
    private var activityCards: [ActivityCardModel] = []
    private var summary: ActivitySummaryModel?
    private var weeks: [PastWeeksModel] = []
    private var runsPage = RunsPageModel()
    /// The run whose own page is open in the Runs tab; nil for the list.
    var detailRun: String? { didSet { if detailRun != oldValue { offset = 0 } } }
    /// The day's short sessions, opened.
    private var showFinished = false
    /// "2 of 4 live": where the open run sits, for the page's crumb.
    var detailPosition: String? {
        guard let id = detailRun else { return nil }
        if let i = runsPage.live.firstIndex(where: { $0.id == id }) { return "\(i + 1) of \(runsPage.live.count) live" }
        if detailCard != nil { return "settled" }
        return nil
    }
    private var detailCard: RunCardModel? {
        detailRun.flatMap { id in (runsPage.live + runsPage.recent + runsPage.days.flatMap(\.short)).first { $0.id == id } }
    }
    /// Run cards showing their finished rows (for as long as the app runs).
    private var expandedRuns: Set<String> = []
    /// Rows showing their details (`RunsPresenter.rowKey`).
    private var openRows: Set<String> = []
    /// Every finished run of the last day listed.
    private var allRecent = false
    /// The Activity tab's "Recent runs"; nil when there are none or task tracking is off.
    private var recentRuns: RecentRunsModel?
    private var weekRecords: [Provider: [WeekRecord]] = [:]
    private var out = RenderOutput()
    private var chartLayouts: [Provider: ActivityCardRenderer.Layout] = [:]
    private var cardRects: [(Provider, CGRect)] = []
    private var dragAnchor: Int?
    private var lastStates: [PacingState?] = []

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    var theme: Theme { Theme.current(for: effectiveAppearance) }

    func rebuild(animated: Bool) {
        let now = Date()
        let presenter = model.presenter(now: now)
        paceCards = model.paceInputs(includeSyncedWeekCost: true).map { presenter.paceCard($0) }
        let states = paceCards.map { $0.meter?.state }
        if tab == 1 || historyWeek != nil {
            let ap = ActivityPresenter(now: now, pricing: model.pricingEngine)
            let aggregates = model.aggregates()
            let range = model.settings.activityRange
            activityCards = model.settings.enabledProviders.filter(\.hasActivity).sorted()
                .map { ap.card($0, aggregates: aggregates, range: range, selection: selection) }
            summary = activityCards.isEmpty ? nil : ap.summary(activityCards, range: range, mode: model.settings.activityMode)
            rangeTitle = ap.rangeTitle(range)
            weeks = model.settings.enabledProviders.sorted().map { pastWeeks($0, presenter: presenter, now: now) }
            recentRuns = model.settings.taskTracking
                ? RecentRunsPresenter(now: now, pricing: model.pricingEngine).model(RunHistory.shared.records(now: now)) : nil
        }
        if tab == PopoverRootView.runsTab {
            // This Mac's runs and, when sync shows them, its other Macs': those cards carry no actions.
            runsPage = RunsPresenter(now: now, pricing: model.pricingEngine)
                .page(model.taskRuns, remote: model.remoteRuns(now: now), expanded: expandedRuns, opened: openRows, allRecent: allRecent)
            // A run that's gone (hidden, aged out, its Mac no longer shown) closes its page.
            if detailRun != nil, detailCard == nil { detailRun = nil }
        }
        if animated, states != lastStates, !lastStates.isEmpty, window != nil { beginFade() }
        let w = bounds.width > 0 ? bounds.width : PopoverChrome.width
        // Limits first: measuring writes the card rects, and the current tab's must win.
        limitsHeight = layout(ctx: nil, width: w, tab: 0, page: false)
        contentHeight = layout(ctx: nil, width: w)
        lastStates = states
        needsDisplay = true
    }

    // MARK: State cross-fade (PLAN §3.4: 150 ms when the state changes), drawn on the CPU.

    private var fade: (image: CGImage, rect: NSRect, start: Date)?
    private var fadeTimer: Timer?

    private func beginFade() {
        let rect = bounds.integral
        guard let image = CPUCanvas.image(for: self, rect: rect, { ctx in
            ctx.translateBy(x: 0, y: -self.offset)
            self.layout(ctx: ctx, width: self.bounds.width)
        }) else { return }
        fade = (image, rect, Date())
        fadeTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            let fading = MainActor.assumeIsolated {
                guard let self, let f = self.fade else { return false }
                if Date().timeIntervalSince(f.start) >= 0.15 { self.fade = nil; self.fadeTimer?.invalidate(); self.fadeTimer = nil }
                self.needsDisplay = true
                return true
            }
            // The view went away mid-fade: nothing else would stop this.
            if !fading { timer.invalidate() }
        }
        RunLoop.main.add(t, forMode: .common)
        fadeTimer = t
    }

    private func pastWeeks(_ p: Provider, presenter: Presenter, now: Date) -> PastWeeksModel {
        let input = model.paceInput(p)
        let acct = input.reading.flatMap { model.history.account(p, $0.accountKey) }
        let records = Array((acct?.weeks ?? []).suffix(7))
        weekRecords[p] = records
        // The old 5-hour sessions section's count lives on here, for accounts with a 5-hour limit.
        let sessions = input.reading?.session != nil ? acct?.recentSessions(now: now) ?? [] : nil
        return HistoryPresenter.pastWeeks(input, records: records, sessionHitsThisWindow: acct?.sessionHitsThisWindow ?? 0,
                                          earlyResetAt: acct?.earlyResetAt, sessions: sessions, now: now)
    }

    /// Lays out (and draws when ctx != nil) the card stack. Returns the height. `tab` lays out
    /// another tab (the Limits tab, to measure the resting height); `page` false ignores an open
    /// week's page.
    @discardableResult
    private func layout(ctx: CGContext?, width: CGFloat, tab: Int? = nil, page: Bool = true) -> CGFloat {
        let tab = tab ?? self.tab
        let pad = PopoverChrome.pad, cw = width - pad * 2, t = theme
        var y: CGFloat = 0
        cardRects.removeAll()
        if page, let week = historyWeek, let records = weekRecords[week.provider], week.index < records.count || week.index == records.count {
            let h = HistoryCardRenderer.draw(provider: week.provider, record: week.index < records.count ? records[week.index] : nil,
                                             origin: CGPoint(x: pad, y: y), width: cw, theme: t, ctx: ctx)
            cardRects.append((week.provider, CGRect(x: pad, y: y, width: cw, height: h)))
            return y + h + 4
        }
        if tab == 0 {
            if paceCards.isEmpty {
                let h: CGFloat = 80
                if let ctx {
                    CardChrome.draw(CGRect(x: pad, y: y, width: cw, height: h), provider: nil, theme: t, ctx: ctx)
                    Text("Every provider is turned off in Settings.", F.sf(13, 500), t.muted).draw(x: pad + cw / 2, capCenter: y + h / 2, align: .center, in: ctx)
                }
                return h
            }
            for (i, card) in paceCards.enumerated() {
                if i > 0 { y += 10 }
                let h = PaceCardRenderer.draw(card, origin: CGPoint(x: pad, y: y), width: cw, theme: t, ctx: ctx, out: ctx == nil ? nil : out)
                cardRects.append((card.provider, CGRect(x: pad, y: y, width: cw, height: h)))
                y += h
            }
            return y + 2
        }
        if tab == PopoverRootView.runsTab {
            if let card = detailCard {
                return RunPageRenderer.draw(card, style: model.settings.runPageStyle, origin: CGPoint(x: pad, y: y), width: cw, theme: t, ctx: ctx,
                                            out: ctx == nil ? nil : out) + 2
            }
            return RunListRenderer.drawPage(runsPage, showFinished: showFinished, origin: CGPoint(x: pad, y: y),
                                            width: cw, theme: t, ctx: ctx, out: ctx == nil ? nil : out) + 2
        }
        let mode = model.settings.activityMode, kind = model.settings.breakdown
        if let summary {
            y += SummaryCardRenderer.draw(summary, origin: CGPoint(x: pad, y: y), width: cw, theme: t, ctx: ctx, out: ctx == nil ? nil : out) + 10
        }
        for (i, card) in activityCards.enumerated() {
            if i > 0 { y += 10 }
            var layout = ActivityCardRenderer.Layout()
            let h = ActivityCardRenderer.draw(card, mode: mode, breakdown: kind, origin: CGPoint(x: pad, y: y), width: cw, theme: t, ctx: ctx,
                                              out: ctx == nil ? nil : out, layout: &layout)
            chartLayouts[card.provider] = layout
            cardRects.append((card.provider, CGRect(x: pad, y: y, width: cw, height: h)))
            y += h
        }
        y += 16
        if let ctx { PastWeeksRenderer.drawSectionHeader(x: pad, y: y, width: cw, theme: t, ctx: ctx) }
        y += PastWeeksRenderer.sectionHeaderHeight
        for (i, wk) in weeks.enumerated() {
            if i > 0 { y += 10 }
            let h = PastWeeksRenderer.draw(wk, origin: CGPoint(x: pad, y: y), width: cw, theme: t, ctx: ctx, out: ctx == nil ? nil : out)
            cardRects.append((wk.provider, CGRect(x: pad, y: y, width: cw, height: h)))
            y += h
        }
        if weeks.contains(where: { !$0.collecting }) {
            if let ctx { PastWeeksRenderer.drawLegend(x: pad, y: y, width: cw, theme: t, ctx: ctx) }
            y += PastWeeksRenderer.legendHeight
        }
        if let recent = recentRuns {
            y += 12
            if let ctx { RecentRunsRenderer.drawSectionHeader(recent, x: pad, y: y, width: cw, theme: t, ctx: ctx) }
            y += RecentRunsRenderer.sectionHeaderHeight
            y += RecentRunsRenderer.draw(recent, origin: CGPoint(x: pad, y: y), width: cw, theme: t, ctx: ctx, out: ctx == nil ? nil : out)
            y += 4
        }
        return y + 2
    }

    override func updateLayer() {
        out = RenderOutput()
        removeAllToolTips()
        let fadeAlpha = fade.map { 1 - min(1, Date().timeIntervalSince($0.start) / 0.15) }
        CPUCanvas.update(self) { ctx in
            ctx.saveGState()
            ctx.translateBy(x: 0, y: -self.offset)
            self.layout(ctx: ctx, width: self.bounds.width)
            Hover.draw(self.out.regions, at: self.hoverPoint.map { CGPoint(x: $0.x, y: $0.y + self.offset) }, theme: self.theme, ctx: ctx)
            ctx.restoreGState()
            self.drawScrollCue(ctx)
            self.drawThumb(ctx)
            if let f = self.fade, let a = fadeAlpha {
                ctx.saveGState()
                ctx.setAlpha(a)
                ctx.translateBy(x: f.rect.minX, y: f.rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(f.image, in: CGRect(origin: .zero, size: f.rect.size))
                ctx.restoreGState()
            }
        }
        // Regions were recorded in content coordinates; move them into view coordinates.
        out.regions = out.regions.map { var r = $0; r.rect = r.rect.offsetBy(dx: 0, dy: -offset); return r }
        for r in out.regions where r.tooltip != nil { addToolTip(r.rect, owner: self, userData: nil) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        out.regions.first { $0.rect.contains(point) && $0.tooltip != nil }?.tooltip ?? ""
    }

    // MARK: Mouse

    func clampOffset() {
        let maxOffset = max(0, contentHeight - bounds.height)
        offset = min(max(offset, 0), maxOffset)
    }

    func setOffset(_ value: CGFloat) {
        guard value != offset else { return }
        offset = value
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    /// 1:1 with the deltas; the root keeps it in range.
    override func scrollWheel(with event: NSEvent) {
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
        root?.scroll(down: -dy)
    }

    // MARK: Scroll indicator

    private var thumbAlpha: CGFloat = 0
    private var thumbTimer: Timer?

    /// Shows the indicator while scrolling; it fades once the scroll has stopped. Drawn here like
    /// everything else: an NSScroller would bring the GPU-backed material with it.
    func flashThumb() {
        thumbAlpha = 1
        thumbTimer?.invalidate()
        let shown = Date()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let fade = (Date().timeIntervalSince(shown) - 0.7) / 0.25
                guard fade > 0 else { return }
                self.thumbAlpha = CGFloat(max(0, 1 - fade))
                self.needsDisplay = true
                if fade >= 1 { self.thumbTimer?.invalidate(); self.thumbTimer = nil }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        thumbTimer = t
        needsDisplay = true
    }

    private func drawThumb(_ ctx: CGContext) {
        guard thumbAlpha > 0.01 else { return }
        let s = WindowSizing(height: Double(bounds.height), chrome: 0, content: Double(contentHeight), offset: Double(offset))
        guard let thumb = s.thumb() else { return }
        let r = CGRect(x: bounds.width - 8, y: CGFloat(thumb.y) + 2, width: 4, height: CGFloat(thumb.length) - 4)
        ctx.fill(rounded(r, 2), theme.ink.fade((theme.isDark ? 0.42 : 0.34) * thumbAlpha))
    }

    /// Content sits below the visible area.
    var hasMoreBelow: Bool { contentHeight - offset - bounds.height > 4 }

    /// While more sits below: a fade into the window color, and until the first scroll of this
    /// opening a "Scroll for more" pill 8 pt above the bottom.
    private func drawScrollCue(_ ctx: CGContext) {
        guard hasMoreBelow else { return }
        let t = theme
        let fade = CGRect(x: 0, y: bounds.height - 46, width: bounds.width, height: 46)
        ctx.fillLinear(CGPath(rect: fade, transform: nil), [t.windowFill.alpha(0), t.windowFill],
                       from: CGPoint(x: 0, y: fade.minY), to: CGPoint(x: 0, y: fade.maxY))
        guard root?.scrolledOnce == false else { return }
        Self.drawScrollPill(centerX: bounds.midX, bottom: bounds.height - 8, theme: t, ctx: ctx)
    }

    /// "↓ Scroll for more": a small capsule, its bottom at `bottom`.
    static func drawScrollPill(centerX: CGFloat, bottom: CGFloat, theme t: Theme, ctx: CGContext) {
        let label = Text("Scroll for more", F.sf(11, 600), t.ink)
        let w = 8 + 9 + 5 + label.width + 10, h: CGFloat = 21
        let r = CGRect(x: (centerX - w / 2).rounded(), y: bottom - h, width: w, height: h)
        let shape = rounded(r, h / 2)
        ctx.withState {
            ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: black(t.isDark ? 0.4 : 0.12).cgColor)
            ctx.fill(shape, t.isDark ? rgb(0x2A2B30) : white(0.96))
        }
        ctx.innerStroke(shape, t.isDark ? white(0.12) : black(0.08), width: 0.5)
        let a = CGRect(x: r.minX + 8, y: r.midY - 4.5, width: 9, height: 9)
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: a.midX, y: a.minY + 1)); arrow.addLine(to: CGPoint(x: a.midX, y: a.maxY - 1))
        arrow.move(to: CGPoint(x: a.minX + 1.5, y: a.minY + 5)); arrow.addLine(to: CGPoint(x: a.midX, y: a.maxY - 1)); arrow.addLine(to: CGPoint(x: a.maxX - 1.5, y: a.minY + 5))
        ctx.stroke(arrow, t.ink, width: 1.5, cap: .round, join: .round)
        label.draw(x: a.maxX + 5, capCenter: r.midY, in: ctx)
    }

    /// View point → content point.
    private func content(_ p: NSPoint) -> NSPoint { NSPoint(x: p.x, y: p.y + offset) }

    // MARK: Hover

    /// The pointer, in view coordinates, while it's over the cards.
    private var hoverPoint: CGPoint?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if Hover.region(out.regions, at: p)?.rect != Hover.region(out.regions, at: hoverPoint)?.rect { needsDisplay = true }
        hoverPoint = p
    }

    override func mouseExited(with event: NSEvent) {
        if Hover.region(out.regions, at: hoverPoint) != nil { needsDisplay = true }
        hoverPoint = nil
    }

    private func barIndex(_ p: NSPoint, provider: Provider) -> Int? {
        guard let l = chartLayouts[provider], l.barCount > 0, l.chartRect.insetBy(dx: 0, dy: -6).contains(p) else { return nil }
        return min(max(Int((p.x - l.chartRect.minX) / l.barWidth), 0), l.barCount - 1)
    }

    private func provider(at p: NSPoint) -> Provider? { cardRects.first { $0.1.contains(p) }?.0 }

    override func mouseDown(with event: NSEvent) {
        let v = convert(event.locationInWindow, from: nil)
        let p = content(v)
        if let region = out.regions.last(where: { $0.rect.contains(v) && $0.action != .none }) {
            switch region.action {
            case .breakdownMenu: showBreakdownMenu(at: v); return
            case .openWeek(let prov, let i):
                historyWeek = (prov, i)
                root?.rebuild(animated: false, toTop: true)
                return
            case .toggleRun(let id):
                toggleRun(id)
                return
            case .openRun(let id):
                detailRun = id
                root?.rebuild(animated: false, toTop: true)
                return
            case .closeRun:
                _ = root?.goBack()
                return
            case .toggleFinished:
                showFinished.toggle()
                root?.rebuild(animated: false)
                return
            case .toggleRow(let run, let row):
                let key = RunsPresenter.rowKey(run: run, row: row)
                if openRows.remove(key) == nil { openRows.insert(key) }
                root?.rebuild(animated: false)
                return
            case .moreRecent:
                allRecent.toggle()
                root?.rebuild(animated: false)
                return
            case .runMenu(let id):
                showRunMenu(id, at: NSPoint(x: region.rect.minX, y: region.rect.maxY + 2))
                return
            case .runButton(let id, let button):
                guard let run = taskRun(id) else { return }
                switch button {
                case .openSession:
                    root?.controller?.close()
                    RunActions.openSession(run)
                case .copyResume:
                    RunActions.copyResumeCommand(run)
                case .close:
                    confirmClose(run)
                }
                return
            case .connectAgents:
                root?.controller?.openRunsSettings()
                return
            case .activityMode(let i):
                model.settings.activityMode = ActivityMode(rawValue: i) ?? .all
                root?.rebuild(animated: false)
                return
            case .clearSelection:
                selection = nil
                dragAnchor = nil
                root?.rebuild(animated: false)
                return
            default: break
            }
        }
        guard tab == 1, let prov = provider(at: p), let i = barIndex(p, provider: prov) else { return }
        let n = chartLayouts[prov]?.barCount ?? 0
        if event.clickCount == 2 {
            selection = i..<n
            dragAnchor = nil
            root?.rebuild(animated: false)
            return
        }
        // Grab an existing handle, or start a new selection.
        if let s = selection ?? .some(0..<n), abs(i - s.lowerBound) <= 0 && s.count > 1 { dragAnchor = s.upperBound - 1 }
        else if let s = selection ?? .some(0..<n), abs(i - (s.upperBound - 1)) <= 0 && s.count > 1 { dragAnchor = s.lowerBound }
        else { dragAnchor = i }
        selection = min(dragAnchor!, i)..<(max(dragAnchor!, i) + 1)
        root?.rebuild(animated: false)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = content(convert(event.locationInWindow, from: nil))
        guard tab == 1, let anchor = dragAnchor else { return }
        let prov = provider(at: p) ?? chartLayouts.keys.sorted().first!
        guard let l = chartLayouts[prov], l.barCount > 0 else { return }
        let i = min(max(Int((p.x - l.chartRect.minX) / l.barWidth), 0), l.barCount - 1)
        let s = min(anchor, i)..<(max(anchor, i) + 1)
        if s != selection {
            selection = s
            root?.rebuild(animated: false)
        }
    }

    override func mouseUp(with event: NSEvent) { dragAnchor = nil }

    func toggleRun(_ id: String) {
        if expandedRuns.remove(id) == nil { expandedRuns.insert(id) }
        root?.rebuild(animated: false)
    }

    // MARK: Run actions

    private func taskRun(_ id: String) -> TaskRun? { model.taskRuns.first { $0.id == id } }

    /// Open (or resume) the session, copy the resume command, hide, close: what the run allows.
    private func showRunMenu(_ id: String, at p: NSPoint) {
        guard let run = taskRun(id) else { return }
        let actions = RunsPresenter.actions(run)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.isEnabled = enabled
            menu.addItem(item)
        }
        if actions.openSession || actions.copyResume {
            add(actions.resume ? "Resume Session" : "Open Session", #selector(openSession(_:)), enabled: actions.openSession)
            add("Copy Resume Command", #selector(copyResume(_:)), enabled: actions.copyResume)
            menu.addItem(.separator())
        }
        add("Hide This Run", #selector(hideRun(_:)))
        if actions.close { add("Close Run…", #selector(closeRun(_:))) }
        menu.popUp(positioning: nil, at: p, in: self)
    }

    @objc private func openSession(_ sender: NSMenuItem) {
        guard let run = (sender.representedObject as? String).flatMap(taskRun) else { return }
        root?.controller?.close()
        RunActions.openSession(run)
    }

    @objc private func copyResume(_ sender: NSMenuItem) {
        guard let run = (sender.representedObject as? String).flatMap(taskRun) else { return }
        RunActions.copyResumeCommand(run)
    }

    @objc private func hideRun(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        RunActions.hide(id)
    }

    @objc private func closeRun(_ sender: NSMenuItem) {
        guard let run = (sender.representedObject as? String).flatMap(taskRun) else { return }
        confirmClose(run)
    }

    /// Asks first: closing cancels the run's open tasks. Neutral, not a failure. The popover
    /// closes so the alert isn't left behind it.
    private func confirmClose(_ run: TaskRun) {
        let title = RunsPresenter(now: Date()).label(run)
        root?.controller?.close()
        let alert = NSAlert()
        alert.messageText = "Close “\(title)”?"
        alert.informativeText = "Its open tasks are set aside and it moves to the settled runs. The agent itself isn't stopped, and resuming the session opens it again."
        alert.addButton(withTitle: "Close Run")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { RunActions.close(run.id) }
    }

    private func showBreakdownMenu(at p: NSPoint) {
        let menu = NSMenu()
        for kind in BreakdownKind.allCases {
            let item = NSMenuItem(title: kind.title, action: #selector(pickBreakdown(_:)), keyEquivalent: "")
            item.tag = kind.rawValue
            item.target = self
            item.state = kind == model.settings.breakdown ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: p, in: self)
    }

    @objc private func pickBreakdown(_ sender: NSMenuItem) {
        model.settings.breakdown = BreakdownKind(rawValue: sender.tag) ?? .model
        root?.rebuild(animated: false)
    }

    // MARK: Share menu (right-click)

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = content(convert(event.locationInWindow, from: nil))
        guard let prov = provider(at: p) else { return nil }
        let menu = NSMenu()
        for (title, sel) in [("Copy Card", #selector(copyCard(_:))), ("Copy Snapshot", #selector(copySnapshot(_:))), ("Copy as Text", #selector(copyText(_:)))] {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            item.target = self
            item.representedObject = prov.rawValue
            menu.addItem(item)
        }
        return menu
    }

    private func shares() -> [ShareModel] {
        ShareFactory(model: model, selection: selection).shares()
    }

    @objc private func copyCard(_ sender: NSMenuItem) {
        guard let p = (sender.representedObject as? String).flatMap(Provider.init(rawValue:)),
              let share = shares().first(where: { $0.provider == p }), let rep = ShareCardRenderer.card(share) else { return }
        Pasteboard.copy(image: rep)
    }

    @objc private func copySnapshot(_ sender: NSMenuItem) {
        guard let rep = ShareCardRenderer.snapshot(shares()) else { return }
        Pasteboard.copy(image: rep)
    }

    @objc private func copyText(_ sender: NSMenuItem) {
        guard let p = (sender.representedObject as? String).flatMap(Provider.init(rawValue:)) else { return }
        Pasteboard.copy(text: ShareBuilder.text(shares().filter { $0.provider == p }))
    }
}

enum Pasteboard {
    @MainActor static func copy(image rep: NSBitmapImageRep) {
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
    }

    @MainActor static func copy(text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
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
