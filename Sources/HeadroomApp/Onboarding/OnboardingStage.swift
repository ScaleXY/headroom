import AppKit
import HeadroomKit

/// The wallpaper beside the controls, in the welcome window and Settings: it shows what each step or
/// section does, drawn with the same renderers as the live app so the previews are exact.
@MainActor
struct Stage {
    let rect: CGRect
    let settings: AppSettings
    let t: Theme
    let ctx: CGContext

    func draw(step: Int) {
        draw {
            switch step {
            case 0: welcome()
            case 1: providers()
            case 2: menuBar()
            case 3: session()
            default: ready()
            }
        }
    }

    /// The wallpaper, with `scene` clipped to it.
    func draw(_ scene: () -> Void) {
        let shape = rounded(rect, 18), corner = CGPoint(x: rect.maxX, y: rect.maxY)
        ctx.fillLinear(shape, (t.isDark ? [0x161A36, 0x0C0E18, 0x0A1A24] : [0xE6ECF8, 0xF3EEF2, 0xE4F1EC]).map { rgb($0) }, from: rect.origin, to: corner,
                       locations: [0, 0.6, 1])
        func wash(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: UInt32, _ alpha: CGFloat) {
            ctx.fillRadial(in: shape, center: CGPoint(x: x, y: y), radii: CGSize(width: width, height: height), color: rgb(color, alpha * (t.isDark ? 1 : 0.9)), fadeAt: 0.9)
        }
        wash(rect.maxX - 30, rect.minY + 60, 260, 240, 0x4A8EFF, 0.42)
        wash(rect.minX, rect.maxY - 20, 240, 220, 0xD97757, t.isDark ? 0.34 : 0.38)
        wash(rect.midX + 60, rect.maxY + 40, 220, 200, 0x10A37F, 0.30)
        ctx.clipped(to: shape, scene)
        ctx.innerStroke(shape, t.tint(0.08, 0.06), width: 1)
    }

    // MARK: Steps

    private func welcome() {
        let side: CGFloat = 128, c = CGPoint(x: rect.midX, y: rect.midY - 40)
        mark(at: c, side: side, halo: rgb(0x4A8EFF, t.isDark ? 0.35 : 0.25))
        ctx.text("Headroom", F.sf(22, 700), t.ink, x: rect.midX, mid: c.y + side / 2 + 30, .center, kern: -0.4)
        menuBarStrip(Demo.menuBarItems(options: PresentationOptions()), inset: 18, y: rect.maxY - 64)
    }

    private func mark(at c: CGPoint, side: CGFloat, halo: NSColor) {
        ctx.fillRadial(in: rectangle(rect), center: c, radii: CGSize(width: 150, height: 150), color: halo)
        HeadroomMark.draw(in: CGRect(center: c, side: side), ctx: ctx)
    }

    func providers() {
        let all = Provider.allCases, side: CGFloat = 76, gap: CGFloat = 26
        let left = rect.midX - (CGFloat(all.count) * side + CGFloat(all.count - 1) * gap) / 2
        for (i, p) in all.enumerated() {
            let on = settings.enabledProviders.contains(p)
            let tile = CGRect(x: left + CGFloat(i) * (side + gap), y: rect.midY - side / 2 - 16, width: side, height: side)
            ctx.layer(alpha: on ? 1 : 0.28) { BrandMark.drawTile(p, in: tile, theme: t, ctx: ctx) }
            ctx.text(p.toolName, F.sf(13, 650), t.ink.fade(on ? 1 : 0.4), x: tile.midX, mid: tile.maxY + 22, .center)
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
        var y = max(rect.minY + 112, rect.minY + 78 + (rect.height - 78 - stack) / 2), bottom = y
        for (item, w, zoom) in groups {
            let box = CGRect(x: rect.minX + 20, y: y, width: rect.width - 40, height: 22 * zoom + 34), shape = rounded(box, 18)
            ctx.fill(shape, t.isDark ? rgb(0x0A0B10, 0.5) : white(0.6))
            ctx.innerStroke(shape, t.tint(0.08, 0.05), width: 1)
            scaled(zoom, x: box.midX - w * zoom / 2, y: box.midY - 11 * zoom) {
                StatusItemRenderer.draw([item], in: CGRect(x: 0, y: 0, width: w, height: 22), dark: t.isDark, ctx: ctx)
            }
            bottom = box.maxY
            y = bottom + 12
        }
        caption("LIVE PREVIEW", bottom + 22, line: [
            .week: "Cells show what's left this week", .session: "Cells show the 5-hour session (5H)", .tighter: "Cells switch to the session when it's tighter",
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
        var module = presenter.sessionModule(status, forecast: forecast, weekLeft: reading.headline?.remaining, samples: samples)
        module.onTop = true
        var y = rect.minY + 46
        // A notification, as macOS would show it.
        if settings.notifies(.sessionWarning), status.level >= .amber, let resets = status.resetsAt {
            let body = "\(presenter.percent(status.remaining)) left · resets \(TimeFormat.clock(resets, calendar: Display.calendar, locale: Display.locale))."
                + (forecast.runsOutAt.map { " At this rate it runs out around \(TimeFormat.shortClock($0, calendar: Display.calendar, locale: Display.locale))." } ?? "")
            y += notification("Claude: 5-hour session \(presenter.percent(status.used)) used", body, y: y) + 14
        } else {
            y += 26
        }
        let pad: CGFloat = 12, w = rect.width - 32, inner = w - pad * 2
        let height = PaceCardRenderer.sessionModuleHeight(module, width: inner)
        let card = CGRect(x: rect.minX + 16, y: y, width: w, height: 28 + 12 + height + pad), x = card.minX + pad
        CardChrome.draw(card, provider: .claude, theme: t, ctx: ctx)
        BrandMark.drawTile(.claude, in: CGRect(x: x, y: card.minY + 12, width: 22, height: 22), theme: t, ctx: ctx)
        ctx.text("Claude", F.sf(13.5, 650), t.ink, x: x + 30, mid: card.minY + 23)
        PaceCardRenderer.drawSessionModule(module, rect: CGRect(x: x, y: card.minY + 28 + 12, width: inner, height: height), theme: t, ctx: ctx)
        ctx.text("Warns from \(percent(settings.sessionWarnAt)) · this one is at 84%" + (status.level >= .amber ? "" : ", so it stays calm"),
                 F.sf(11.5, 500), t.muted, x: rect.midX, mid: card.maxY + 20, .center)
    }

    private func ready() {
        let side: CGFloat = 112, c = CGPoint(x: rect.midX, y: rect.midY - 56)
        mark(at: c, side: side, halo: rgb(0x30D158, t.isDark ? 0.22 : 0.18))
        // A few sparks around the mark.
        let sparks: [(CGFloat, CGFloat, CGFloat, UInt32)] = [(-86, -40, 12, 0x8CC2FF), (82, -58, 9, 0xFFC248), (92, 30, 13, 0xECEDF1), (-74, 48, 8, 0xFF6982), (-20, -88, 7, 0x8CC2FF)]
        for (dx, dy, size, color) in sparks {
            ctx.withState {
                ctx.setShadow(offset: .zero, blur: 8, color: rgb(color, 0.8).cgColor)
                Glyph.spark(in: CGRect(center: CGPoint(x: c.x + dx, y: c.y + dy), side: size), color: rgb(color), ctx: ctx)
            }
        }
        menuBarStrip(items, inset: 18, y: c.y + side / 2 + 40)
        let meter = [MeterFocus.week: "weekly", .session: "session", .tighter: "tighter"][settings.meterFocus]!
        let tools = settings.enabledProviders.sorted().map(\.displayName).joined(separator: " + ")
        let summary = [tools, "warns at \(percent(settings.sessionWarnAt))", "\(meter) meter"].filter { !$0.isEmpty }
        ctx.text(summary.joined(separator: " · "), F.sf(11.5, 500), t.muted, x: rect.midX, mid: c.y + side / 2 + 98, .center)
    }

    // MARK: Pieces

    func scaled(_ k: CGFloat, x: CGFloat, y: CGFloat, _ body: () -> Void) {
        ctx.withState {
            ctx.translateBy(x: x, y: y)
            ctx.scaleBy(x: k, y: k)
            body()
        }
    }

    /// A small centered label, and a sentence under it.
    func caption(_ label: String, _ y: CGFloat, line: String? = nil, at lineY: CGFloat = 0) {
        ctx.text(label, F.sf(9.5, 700), t.muted, x: rect.midX, mid: y, .center, kern: 1)
        if let line { ctx.text(line, F.sf(12, 500), t.muted, x: rect.midX, mid: lineY, .center) }
    }

    /// A slice of menu bar with the status item at its right, like the README hero.
    private func menuBarStrip(_ items: [MenuBarProviderModel], inset: CGFloat, y: CGFloat) {
        let strip = CGRect(x: rect.minX + inset, y: y, width: rect.width - inset * 2, height: 30), shape = rounded(strip, 9)
        ctx.fill(shape, t.isDark ? rgb(0x080910, 0.5) : white(0.55))
        ctx.innerStroke(shape, t.tint(0.07, 0.05), width: 0.5)
        let clock = Text("Tue 10:02", F.sf(12, 500, tabular: true), t.ink.fade(0.9))
        clock.draw(x: strip.maxX - 10, capCenter: strip.midY, align: .right, in: ctx)
        let w = StatusItemRenderer.width(items), right = strip.maxX - 10 - clock.width - 12, left = strip.minX + 6
        // Too wide for the strip: scale it down rather than clip it.
        let k = right - w < left ? (right - left) / w : 1
        scaled(k, x: k < 1 ? left : right - w, y: strip.midY - 11 * k) {
            StatusItemRenderer.draw(items, in: CGRect(x: 0, y: 0, width: w, height: 22), dark: t.isDark, ctx: ctx)
        }
    }

    /// A macOS-style notification banner. Returns its height.
    func notification(_ title: String, _ body: String, y: CGFloat) -> CGFloat {
        let w = rect.width - 32
        let block = TextBlock(body, F.sf(11.5), t.ink.fade(0.82), width: w - 56, lineHeight: 15)
        let r = CGRect(x: rect.minX + 16, y: y, width: w, height: 12 + 15 + block.height + 12), shape = rounded(r, 16)
        ctx.fill(shape, t.isDark ? rgb(0x2A2B31, 0.96) : white(0.96), shadow: black(t.isDark ? 0.45 : 0.15), blur: 18, dy: 6)
        ctx.innerStroke(shape, t.tint(0.10, 0.05), width: 0.5)
        HeadroomMark.draw(in: CGRect(x: r.minX + 11, y: r.minY + 12, width: 28, height: 28), ctx: ctx, dropShadow: false)
        Text(title, F.sf(12, 650), t.ink).draw(x: r.minX + 47, baseline: baseline(top: r.minY + 11, font: F.sf(12, 650), lineHeight: 15), in: ctx)
        block.draw(x: r.minX + 47, top: r.minY + 11 + 16, in: ctx)
        return r.height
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
