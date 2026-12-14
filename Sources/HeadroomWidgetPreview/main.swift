import AppKit
import HeadroomKit
import HeadroomMobileUI
import HeadroomSync
import HeadroomWatchUI
import HeadroomWidgetUI
import SwiftUI
import WidgetKit

// Renders every widget, family, sample state and appearance to PNGs on a desktop-like backdrop:
//   HeadroomWidgetPreview <out-dir> [--live]
// `--live` adds the current `widgets.json` (what the installed widgets show right now);
// `--feed <file>` adds a feed written by `HeadroomApp --render widget-feed`, drawn at its own time;
// `--mobile` draws the iPhone, iPad and Watch surfaces instead: complications in color and tinted,
// the Lock Screen, the session Live Activity and the iPhone-only widgets, from the demo accounts;
// and agent runs as two Macs sync them: the phone's Runs section (with and without task names, at
// iPhone width and two-up at iPad width), the watch list and the run Live Activity.

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: HeadroomWidgetPreview <out-dir> [--live]")
    exit(2)
}
let out = URL(fileURLWithPath: args[1], isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var now = Date(), count = 0

/// Draws `view` to `<file>.png`, or in one appearance to `<file>-dark.png` or `<file>-light.png`. The
/// renderer's color caches carry over from image to image, so a new order can shift a pixel by one level.
@MainActor
func render(_ view: some View, dark: Bool? = nil, to file: String) {
    let r = ImageRenderer(content: view.environment(\.colorScheme, dark == false ? .light : .dark))
    r.scale = 2
    guard let cg = r.cgImage else { print("failed: \(file)"); return }
    let name = file + (dark.map { $0 ? "-dark" : "-light" } ?? "") + ".png"
    try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name))
    count += 1
}

// MARK: - Stages

extension View {
    /// On a wallpaper-ish backdrop, so a widget's edge reads as it would on a desktop. ImageRenderer
    /// can't tick a timer or draw a live `widgetAccentable` view, so both hold still.
    func staged(_ dark: Bool = true, padding: CGFloat = 28, still: Bool = true) -> some View {
        let colors = dark ? [Color(red: 0.10, green: 0.13, blue: 0.31), Color(red: 0.23, green: 0.16, blue: 0.36), Color(red: 0.06, green: 0.18, blue: 0.27)]
                          : [Color(red: 0.84, green: 0.89, blue: 0.97), Color(red: 0.96, green: 0.89, blue: 0.93), Color(red: 0.85, green: 0.93, blue: 0.91)]
        return self.padding(padding).background { LinearGradient(colors, from: .topLeading, to: .bottomTrailing) }.environment(\.staticTimers, still)
    }

    /// On the phone's page, as wide as an iPhone's screen.
    func page(_ dark: Bool, width: CGFloat, padding: CGFloat) -> some View {
        frame(width: width).padding(padding).background(dark ? Color(red: 0.08, green: 0.086, blue: 0.10) : Color(red: 0.95, green: 0.95, blue: 0.96))
    }

    /// A 45 mm watch's screen.
    func watch(_ padding: CGFloat) -> some View { frame(width: 198).padding(.vertical, padding).background(RoundedRectangle(cornerRadius: 36).fill(.black)) }
}

/// One widget as it sits on the desktop: its surface, clipped to the system's corner radius, with a shadow.
struct Tile: View {
    var kind: HeadroomWidgetKind, family: WidgetFamily, feed: WidgetFeed?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        let size = switch family {
        case .systemSmall: CGSize(width: 164, height: 164)
        case .systemMedium: CGSize(width: 344, height: 164)
        case .systemExtraLarge: CGSize(width: 715, height: 330)
        default: CGSize(width: 344, height: 344)
        }
        ZStack {
            HeadroomWidgetView.surface(kind: kind, feed: feed)
            HeadroomWidgetView(kind: kind, family: family, feed: feed, now: now)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }
}

/// Rows of widgets.
@MainActor
func sheet(_ rows: [[(HeadroomWidgetKind, WidgetFamily)]], _ feed: WidgetFeed?) -> some View {
    VStack(alignment: .leading, spacing: 28) {
        Each(rows) { _, row in
            HStack(alignment: .top, spacing: 28) { Each(row) { _, tile in Tile(kind: tile.0, family: tile.1, feed: feed) } }
        }
    }
}

/// A Live Activity in each presentation: the Lock Screen for every one of `activities`, the rest for the first.
@MainActor
func activitySheet<A: View>(_ lockScreens: Int, @ViewBuilder _ view: @escaping (ActivityPlace, Int) -> A) -> some View {
    VStack(alignment: .leading, spacing: 20) {
        ForEach(0..<lockScreens, id: \.self) { view(.lockScreen, $0).frame(width: 360).plate(22, .black.opacity(0.5)) }
        if lockScreens > 0 {
            HStack(spacing: 40) {
                view(.compactLeading, 0)
                view(.compactTrailing, 0)
            }
            .padding(.horizontal, 18).frame(height: 36).plate(Capsule(), .black)
            view(.minimal, 0).square(22).padding(7).plate(Circle(), .black)
            view(.bottom, 0).frame(width: 340).padding(16).plate(30, .black)
            view(.watch, 0).padding(12).plate(18, Color(white: 0.12))
        }
    }
    .staged()
}

@MainActor
func complication(_ kind: ComplicationKind, _ shape: AccessoryShape, _ feed: WidgetFeed, second: WidgetProvider? = nil) -> some View {
    let size = shape == .circular ? CGSize(width: 72, height: 72) : shape == .rectangular ? CGSize(width: 172, height: 76) : CGSize(width: 230, height: 20)
    return ComplicationView(kind: kind, shape: shape, provider: feed.focus, second: second, generatedAt: feed.generatedAt, now: now)
        .frame(width: size.width, height: size.height)
}

// MARK: - The phone and the Watch

/// Each demo scenario's complications, Lock Screen, session Live Activity and the widgets the Mac doesn't have.
@MainActor
func renderScenarios() {
    for scenario in DemoRecords.Scenario.allCases {
        let feed = ReaderFeed.build(AccountReader(now: now).read(DemoRecords.make(scenario, now: now)), now: now), focus = feed.focus
        let second = feed.providers.first { $0.key != focus?.key && $0.hasReading }
        // Complications: every kind and shape, in full color and tinted, on dark and light faces.
        for dark in [true, false] {
            for tint in [AccessoryTint.color, .mono] {
                let sheet = VStack(alignment: .leading, spacing: 18) {
                    ForEach(ComplicationKind.allCases, id: \.self) { kind in
                        HStack(alignment: .center, spacing: 18) {
                            Text(kind.title).font(.system(size: 11, weight: .semibold)).frame(width: 96, alignment: .leading)
                            ForEach(kind.shapes.filter { $0 != .corner }, id: \.self) { complication(kind, $0, feed, second: second) }
                        }
                    }
                }
                .foregroundStyle(dark ? .white : .black).staged(dark).environment(\.accessoryTint, tint)
                render(sheet, dark: dark, to: "mobile-complications-\(scenario.rawValue)-\(tint == .color ? "color" : "tinted")")
            }
        }
        render(LockScreenPreview(feed: feed, now: now).frame(width: 300, height: 640), to: "mobile-lockscreen-\(scenario.rawValue)")
        if let focus, let state = SessionActivityState.from(focus, generatedAt: feed.generatedAt) {
            render(activitySheet(1) { place, _ in SessionActivityView(place, provider: focus.id, label: focus.name, state: state, now: now) },
                   to: "mobile-liveactivity-\(scenario.rawValue)")
        }
        for dark in [true, false] {
            let widgets = sheet([[(.accounts, .systemMedium), (.accounts, .systemLarge), (.activity, .systemMedium), (.activity, .systemLarge)],
                                 [(.session, .systemLarge), (.pace, .systemExtraLarge)], [(.accounts, .systemExtraLarge), (.activity, .systemExtraLarge)]], feed)
            render(widgets.staged(dark, padding: 36).environment(\.drawnOffscreen, true), dark: dark, to: "mobile-widgets-\(scenario.rawValue)")
        }
    }
}

/// A phone model reading `records`, loaded.
@MainActor
func phoneModel(_ records: SyncRecords) async -> MobileModel {
    let m = MobileModel(live: nil, prefs: MobilePreferences(defaults: UserDefaults(suiteName: "headroom.preview") ?? .standard)), time = now
    m.reader.clock = { time }
    await m.reader.use(FixtureSyncStore(records), isDemo: true)
    return m
}

/// The phone's screens in both appearances: the Limits tab and an account page for the demo
/// accounts, each of the Mac's Limits fixtures, the Activity tab in every range (and without cached
/// reads), and past weeks.
@MainActor
func renderScreens() async {
    // The Mac's fixture moment, so these line up with `HeadroomApp --render` (a Tuesday, 10 AM).
    now = Demo.now
    func screen(_ name: String, _ dark: Bool, _ view: some View) { render(view.page(dark, width: 358, padding: 16), dark: dark, to: "mobile-screen-" + name) }
    let demo = await phoneModel(DemoRecords.make(.twoMacs, now: now))
    for dark in [true, false] {
        screen("limits", dark, MobileScreenPreview.limits(demo))
        screen("limits-detail", dark, MobileScreenPreview.limitsDetail(demo))
        for range in ActivityRange.allCases { screen("activity-" + range.label.lowercased(), dark, MobileScreenPreview.activity(demo, range: range, mode: .all)) }
        screen("activity-new-24h", dark, MobileScreenPreview.activity(demo, range: .day, mode: .newOnly))
        screen("activity-selection", dark, MobileScreenPreview.activity(demo, range: .day, mode: .all, selection: 4..<8))
        screen("pastweeks", dark, MobileScreenPreview.pastWeeks(demo))
    }
    // Claude alone: no split on the summary card.
    let solo = await phoneModel(DemoRecords.records([Demo.claudeMockup(now: now)], now: now))
    screen("activity-claude-only", true, MobileScreenPreview.activity(solo, range: .day, mode: .all))
    for scenario in Demo.everyLimitScenarios(now: now) {
        let feed = ReaderFeed.build(AccountReader(now: now).read(DemoRecords.records(scenario.inputs, now: now)), now: now)
        guard let focus = feed.focus else { continue }
        let surfaces = HStack(alignment: .top, spacing: 24) {
            Each([WidgetFamily.systemSmall, .systemMedium, .systemLarge]) { _, family in Tile(kind: .pace, family: family, feed: feed) }
            WatchAccountPage(provider: focus, feed: feed, now: now).watch(16)
            VStack(spacing: 14) {
                complication(.week, .circular, feed)
                complication(.pace, .rectangular, feed)
            }
            .foregroundStyle(.white)
        }
        render(surfaces.staged().environment(\.drawnOffscreen, true), to: "mobile-surfaces-\(scenario.name)")
    }
    for scenario in Demo.limitsScenarios(now: now) + Demo.everyLimitScenarios(now: now) {
        let m = await phoneModel(DemoRecords.records(scenario.inputs, now: now))
        for dark in [true, false] { screen(scenario.name, dark, MobileScreenPreview.limitsDetail(m)) }
    }
}

/// Every run fixture as one Mac syncs it (with or without task names), plus a run on a second
/// Mac that went to sleep mid-run, merged the way the phone merges them.
@MainActor
func runDigests(names: Bool) -> [RunDigest] {
    let laptop = [Demo.inputRun(now: now), Demo.declaredRun(now: now), Demo.observedRun(now: now), Demo.limitRun(now: now),
                  Demo.finishedRun(now: now), Demo.failedRun(now: now), Demo.largeRun(now: now)]
    var asleep = Demo.yourTurnRun(now: now)
    asleep.state = .running; asleep.title = "Index the photo archive"; asleep.updatedAt = now - 131 * 60
    func device(_ id: String, _ name: String, seen: Date, state: DevicePowerState, _ runs: [TaskRun]) -> DeviceEnvelope {
        DeviceEnvelope(deviceID: id, updatedAt: seen, lastSeenAt: seen,
                       payload: DevicePayload(name: name, model: nil, appVersion: "0.5.0", enabledProviders: [.claude, .codex], currentAccounts: [:],
                                              sessionWarnAt: 0.75, planPriceOverrides: [:], outages: [:], state: state, syncSince: nil,
                                              runs: RunSummaryBuilder.summaries(runs.map { DemoRecords.detailed($0, now: now) }, includeNames: names,
                                                                                includeQuestion: names, now: now)))
    }
    return RunMerge.digests([device("laptop", "MacBook Pro", seen: now, state: .awake, laptop),
                             device("studio", "Mac Studio", seen: now - 2 * 3600, state: .sleeping, [asleep])], now: now)
}

@MainActor
func renderRuns() {
    let presenter = RunsPresenter(now: now)
    for names in [true, false] {
        let runs = runDigests(names: names), page = presenter.page(runs), label = names ? "names" : "nonames"
        // ImageRenderer on macOS ignores Dynamic Type, so the largest sizes are checked in the simulator.
        for dark in [true, false] {
            for style in RunsListStyle.allCases {
                render(RunsSectionContent(page: page, style: style, showFinished: .constant(true)).page(dark, width: 358, padding: 16), dark: dark,
                       to: "mobile-runs-\(label)-\("\(style)".lowercased())")
            }
            // Each live run's own page in both styles, and the first finished one.
            for (i, card) in (page.live + page.recent.prefix(1)).enumerated() {
                for style in RunPageStyle.allCases where card.live || style == .briefing {
                    render(RunPageView(card: card, style: style).page(dark, width: 370, padding: 10), dark: dark, to: "mobile-runpage-\(label)-\(i)-\(style)")
                }
            }
        }
        render(WatchRunsList(runs: runs, now: now).watch(10).staged(padding: 20), to: "mobile-watch-runs-\(label)")
        for (i, card) in page.live.prefix(3).enumerated() {
            render(WatchRunPageContent(card: card).watch(10).staged(padding: 20), to: "mobile-watch-runpage-\(label)-\(i)")
        }
        // The three most pressing runs.
        let states = runs.filter { !$0.state.isTerminal }.prefix(3).map { RunActivityState.from($0, presenter: presenter) }
        render(activitySheet(states.count) { RunActivityView($0, state: states[$1], now: now) }, to: "mobile-liveactivity-runs-\(label)")
    }
}

// MARK: - What was asked for

if args.contains("--mobile") {
    renderScenarios()
    renderRuns()
    await renderScreens()
} else {
    var feeds = WidgetSamples.Scenario.allCases.map { ($0.rawValue, Optional(WidgetSamples.feed($0, now: now))) } + [("empty", nil)]
    if args.contains("--live"), let live = WidgetFeed.read() { feeds.insert(("live", live), at: 0) }
    if let i = args.firstIndex(of: "--feed"), i + 1 < args.count, let feed = WidgetFeed.read(from: URL(fileURLWithPath: args[i + 1])) {
        // A fixture feed only: everything is drawn at the moment it was built.
        feeds = [("feed", feed)]
        now = feed.generatedAt
    }
    // One sheet per state and appearance: every widget and family together.
    for (label, feed) in feeds {
        for dark in [true, false] {
            let widgets = sheet(HeadroomWidgetKind.allCases.map { kind in kind.families.map { (kind, $0) } }, feed)
            render(widgets.staged(dark, padding: 36, still: false), dark: dark, to: "widgets-\(label)")
        }
    }
    // Each widget on its own too, for close inspection.
    let sizes: [WidgetFamily: String] = [.systemSmall: "small", .systemMedium: "medium", .systemExtraLarge: "xl"]
    for kind in HeadroomWidgetKind.allCases {
        for family in kind.families {
            for (label, feed) in feeds.prefix(2) {
                render(Tile(kind: kind, family: family, feed: feed).staged(padding: 24, still: false), to: "\(kind.rawValue)-\(sizes[family] ?? "large")-\(label)")
            }
        }
    }
}
print("rendered \(count) image(s) to \(out.path)")
