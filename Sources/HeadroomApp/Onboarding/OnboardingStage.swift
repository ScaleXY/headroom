import AppKit
import HeadroomKit

/// The wallpaper beside the controls, in the welcome window and Settings: it shows what each step or
/// section does, drawn with the same renderers as the live app so the previews are exact.
@MainActor
final class Stage: Column {
    let rect: CGRect, settings: AppSettings, t: Theme, ctx: CGContext
    /// The column its cards and notifications go down.
    var x: CGFloat, y: CGFloat, w: CGFloat

    init(_ rect: CGRect, _ settings: AppSettings, _ t: Theme, _ ctx: CGContext) {
        (self.rect, self.settings, self.t, self.ctx, x, y, w) = (rect, settings, t, ctx, rect.minX + 16, rect.minY + 46, rect.width - 32)
    }

    func draw(step: Int) {
        draw([welcome, providers, menuBar, session, ready][step])
    }

    /// The wallpaper, with `scene` clipped to it.
    func draw(_ scene: () -> Void) {
        let shape = rounded(rect, 18), corner = CGPoint(x: rect.maxX, y: rect.maxY)
        ctx.fillLinear(shape, (t.isDark ? [0x161A36, 0x0C0E18, 0x0A1A24] : [0xE6ECF8, 0xF3EEF2, 0xE4F1EC]).map { rgb($0) }, from: rect.origin, to: corner,
                       locations: [0, 0.6, 1])
        let washes: [(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, color: UInt32, alpha: CGFloat)] = [
            (rect.maxX - 30, rect.minY + 60, 260, 240, 0x4A8EFF, 0.42), (rect.minX, rect.maxY - 20, 240, 220, 0xD97757, t.isDark ? 0.34 : 0.38),
            (rect.midX + 60, rect.maxY + 40, 220, 200, 0x10A37F, 0.30),
        ]
        for wash in washes {
            ctx.fillRadial(in: shape, center: CGPoint(x: wash.x, y: wash.y), radii: CGSize(width: wash.width, height: wash.height),
                           color: rgb(wash.color, wash.alpha * (t.isDark ? 1 : 0.9)), fadeAt: 0.9)
        }
        ctx.clipped(to: shape, scene)
        ctx.innerStroke(shape, t.tint(0.08, 0.06), width: 1)
    }

    // MARK: Steps

    private func welcome() {
        let mid = mark(side: 128, up: 40, halo: rgb(0x4A8EFF, t.isDark ? 0.35 : 0.25))
        text("Headroom", F.sf(22, 700), x: rect.midX, mid: mid + 64 + 30, .center, kern: -0.4)
        menuBarStrip(Demo.menuBarItems(options: PresentationOptions()), inset: 18, y: rect.maxY - 64)
    }

    /// The app's mark, `up` from the middle, in a `halo`. Returns where its center is.
    private func mark(side: CGFloat, up: CGFloat, halo: NSColor) -> CGFloat {
        let c = CGPoint(x: rect.midX, y: rect.midY - up)
        ctx.fillRadial(in: rectangle(rect), center: c, radii: CGSize(width: 150, height: 150), color: halo)
        HeadroomMark.draw(in: CGRect(center: c, side: side), ctx: ctx)
        return c.y
    }

    func providers() {
        let all = Provider.allCases, side: CGFloat = 76, gap: CGFloat = 26
        let left = rect.midX - (CGFloat(all.count) * side + CGFloat(all.count - 1) * gap) / 2
        for (i, p) in all.enumerated() {
            let on = settings.enabledProviders.contains(p)
            let box = CGRect(left + CGFloat(i) * (side + gap), rect.midY - side / 2 - 16, side, side)
            ctx.layer(alpha: on ? 1 : 0.28) { tile(p, in: box) }
            text(p.toolName, F.sf(13, 650), t.ink.fade(on ? 1 : 0.4), x: box.midX, mid: box.maxY + 22, .center)
        }
        caption(["NONE YET", "JUST ONE", "TWO, SIDE BY SIDE", "ALL THREE, SIDE BY SIDE"][settings.enabledProviders.count], rect.maxY - 46)
    }

    /// The mockup's menu bar, as it's set up.
    private var items: [MenuBarProviderModel] {
        Demo.menuBarItems(options: settings.presentation, mode: settings.menuBarMode, enabled: settings.enabledProviders, policy: settings.policy)
    }

    func menuBar() {
        menuBarStrip(items, inset: 14, y: rect.minY + 48)
        // Each provider's group, magnified, centered in the space under the strip.
        let groups = items.map { item in
            let w = StatusItemRenderer.width([item])
            return (item: item, width: w, zoom: min(2.8, (rect.width - 72) / max(w, 1)))
        }
        let stack = groups.reduce(0) { $0 + 22 * $1.zoom + 34 } + CGFloat(max(items.count - 1, 0)) * 12 + 70
        y = max(rect.minY + 112, rect.minY + 78 + (rect.height - 78 - stack) / 2)
        for (item, w, zoom) in groups {
            let box = CGRect(rect.minX + 20, y, rect.width - 40, 22 * zoom + 34)
            ctx.box(box, 18, t.isDark ? rgb(0x0A0B10, 0.5) : white(0.6), stroke: t.tint(0.08, 0.05), 1)
            statusItem([item], w, scale: zoom, x: box.midX - w * zoom / 2, mid: box.midY)
            y = box.maxY + 12
        }
        let bottom = groups.isEmpty ? y : y - 12
        caption("LIVE PREVIEW", bottom + 22, line: [
            .week: "Cells show what's left this week", .session: "Cells show the 5-hour session (5H)",
                .tighter: "Cells switch to the session when it's tighter",
        ][settings.meterFocus], at: bottom + 42)
    }

    func session() {
        var options = settings.presentation
        options.sessionDetail = .detailed
        let presenter = Presenter(now: Demo.now, policy: settings.policy, options: options)
        let input = Demo.claudeMockup(now: Demo.now)
        guard let reading = input.reading, let status = SessionStatus(window: reading.session, now: Demo.now, policy: settings.policy) else { return }
        let samples = input.samples[LimitWindow.sessionID()] ?? []
        let forecast = SessionForecast(window: reading.session, samples: samples, now: Demo.now)
        let module = presenter.sessionModule(status, forecast: forecast, weekLeft: reading.headline?.remaining, samples: samples)
        // A notification, as macOS would show it.
        if settings.notifies(.sessionWarning), status.level >= .amber, let resets = status.resetsAt {
            let calendar = Display.calendar, locale = Display.locale
            notification("Claude: 5-hour session \(presenter.percent(status.used)) used",
                         "\(presenter.percent(status.remaining)) left · resets \(TimeFormat.clock(resets, calendar: calendar, locale: locale))."
                             + (forecast.runsOutAt.map { " At this rate it runs out around \(TimeFormat.shortClock($0, calendar: calendar, locale: locale))." } ?? ""))
            y += 14
        } else {
            y += 26
        }
        let c = Canvas(ctx, t, x: x, y: y, w: w)
        c.card(.claude, inset: 12) {
            c.tile(.claude, in: CGRect(c.x, c.y + 12, 22, 22))
            c.text("Claude", F.sf(13.5, 650), x: c.x + 30, mid: c.y + 23)
            c.y += 28 + 12
            c.sessionModule(module)
            c.y += 12
        }
        text("Warns from \(percent(settings.sessionWarnAt)) · this one is at 84%" + (status.level >= .amber ? "" : ", so it stays calm"),
             F.sf(11.5, 500), t.muted, x: rect.midX, mid: c.y + 20, .center)
    }

    private func ready() {
        let mid = mark(side: 112, up: 56, halo: rgb(0x30D158, t.isDark ? 0.22 : 0.18))
        // A few sparks around the mark.
        let sparks: [(CGFloat, CGFloat, CGFloat, UInt32)] = [
            (-86, -40, 12, 0x8CC2FF), (82, -58, 9, 0xFFC248), (92, 30, 13, 0xECEDF1), (-74, 48, 8, 0xFF6982), (-20, -88, 7, 0x8CC2FF),
        ]
        for (dx, dy, size, color) in sparks {
            ctx.withState {
                ctx.setShadow(offset: .zero, blur: 8, color: rgb(color, 0.8).cgColor)
                Glyph.spark(in: CGRect(center: CGPoint(x: rect.midX + dx, y: mid + dy), side: size), color: rgb(color), ctx: ctx)
            }
        }
        menuBarStrip(items, inset: 18, y: mid + 56 + 40)
        let meter = [MeterFocus.week: "weekly", .session: "session", .tighter: "tighter"][settings.meterFocus]!
        let tools = settings.enabledProviders.sorted().map(\.displayName).joined(separator: " + ")
        let summary = [tools, "warns at \(percent(settings.sessionWarnAt))", "\(meter) meter"].filter { !$0.isEmpty }
        text(summary.joined(separator: " · "), F.sf(11.5, 500), t.muted, x: rect.midX, mid: mid + 56 + 98, .center)
    }

    // MARK: Pieces

    /// A small centered label, and a sentence under it.
    func caption(_ label: String, _ y: CGFloat, line: String? = nil, at lineY: CGFloat = 0) {
        text(label, F.sf(9.5, 700), t.muted, x: rect.midX, mid: y, .center, kern: 1)
        if let line { text(line, F.sf(12, 500), t.muted, x: rect.midX, mid: lineY, .center) }
    }

    /// A slice of menu bar with the status item at its right, like the README hero.
    private func menuBarStrip(_ items: [MenuBarProviderModel], inset: CGFloat, y: CGFloat) {
        let strip = CGRect(rect.minX + inset, y, rect.width - inset * 2, 30)
        ctx.box(strip, 9, t.isDark ? rgb(0x080910, 0.5) : white(0.55), stroke: t.tint(0.07, 0.05))
        let clock = Text("Tue 10:02", F.tab(12, 500), t.ink.fade(0.9))
        draw(clock, x: strip.maxX - 10, mid: strip.midY, align: .right)
        let w = StatusItemRenderer.width(items), right = strip.maxX - 10 - clock.width - 12, left = strip.minX + 6
        // Too wide for the strip: scale it down rather than clip it.
        let k = right - w < left ? (right - left) / w : 1
        statusItem(items, w, scale: k, x: k < 1 ? left : right - w, mid: strip.midY)
    }

    private func statusItem(_ items: [MenuBarProviderModel], _ width: CGFloat, scale k: CGFloat, x: CGFloat, mid: CGFloat) {
        ctx.viewBox(at: CGPoint(x: x, y: mid - 11 * k), scale: k) {
            StatusItemRenderer.draw(items, in: CGRect(0, 0, width, 22), dark: t.isDark, ctx: ctx)
        }
    }

    /// A macOS-style notification banner at the cursor.
    func notification(_ title: String, _ body: String) {
        let block = TextBlock(body, F.sf(11.5), t.ink.fade(0.82), width: w - 56, lineHeight: 15), r = take(12 + 15 + block.height + 12)
        ctx.box(r, 16, t.isDark ? rgb(0x2A2B31, 0.96) : white(0.96), stroke: t.tint(0.10, 0.05), shadow: black(t.isDark ? 0.45 : 0.15), blur: 18, dy: 6)
        HeadroomMark.draw(in: CGRect(x + 11, r.minY + 12, 28, 28), ctx: ctx, dropShadow: false)
        text(title, F.sf(12, 650), x: x + 47, top: r.minY + 11, line: 15)
        draw(block, x: x + 47, top: r.minY + 11 + 16)
    }
}

extension Demo {
    /// The mockup's providers in the menu bar (Claude and Codex unless `enabled` says otherwise),
    /// with the given Settings applied.
    static func menuBarItems(options: PresentationOptions, mode: MenuBarMode = .both, enabled: Set<Provider> = [.claude, .codex],
                             policy: PacingPolicy = .standard) -> [MenuBarProviderModel] {
        Presenter(now: now, policy: policy, options: options)
            .menuBarItems([claudeMockup(now: now), codexMockup(now: now), geminiMockup(now: now)], mode: mode, enabled: enabled)
    }
}
