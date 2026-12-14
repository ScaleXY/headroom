import AppKit
import HeadroomKit

@MainActor
enum StatusItemRenderer {
    static let height: CGFloat = 22

    static func width(_ items: [MenuBarProviderModel], fan: FanReadout? = nil, runs: RunsMenuBarModel? = nil) -> CGFloat {
        metersWidth(items) + (runs.map { r in 10 + Strip.width { $0.run(r) } } ?? 0) + (fan == nil ? 0 : 10 + fanWidth)
    }

    private static func metersWidth(_ items: [MenuBarProviderModel]) -> CGFloat {
        items.isEmpty ? 22 : items.map { m in ceil(Strip.width { $0.meter(m, badge: false) }) }.reduce(0, +) + CGFloat(items.count - 1) * 12 + 4
    }

    /// Fixed slots ("100°", "8.8k") so the item keeps its width as the numbers move.
    private static var fanWidth: CGFloat { Strip.width { $0.fan(FanReadout(temperature: 100, rpm: 8800)) } }

    /// CPU rendering into a premultiplied sRGB bitmap. The glows are CG shadows: drawn straight into the status bar's
    /// layer, CoreAnimation renders them on its accelerated path, which maps a ~190 MB Metal shader archive into the
    /// process. So the item is rendered here and AppKit only composites it.
    static func renderBitmap(_ items: [MenuBarProviderModel], fan: FanReadout? = nil, runs: RunsMenuBarModel? = nil, updateBadge: Bool = false,
                             size: NSSize, dark: Bool, scale: CGFloat) -> CGImage? {
        CPUCanvas.image(size, scale: scale) {
            draw(items, fan: fan, runs: runs, in: CGRect(origin: .zero, size: size), dark: dark, updateBadge: updateBadge, ctx: $0)
        }
    }

    static func draw(_ items: [MenuBarProviderModel], fan: FanReadout? = nil, runs: RunsMenuBarModel? = nil, in rect: CGRect, dark: Bool,
                     updateBadge: Bool = false, ctx: CGContext) {
        let strip = Strip(ctx, Theme(isDark: dark), x: rect.minX + 2, mid: rect.midY)
        if items.isEmpty {
            strip.piece(16, 16) { mark, _ in
                strip.badged(updateBadge ? mark : nil) { HeadroomMark.draw(in: mark, ctx: ctx, dropShadow: false) }
            }
        }
        for (i, m) in items.enumerated() {
            if i > 0 { strip.move(to: strip.x + 12) }
            strip.meter(m, badge: updateBadge && i == 0)
        }
        if let runs {
            strip.move(to: rect.minX + metersWidth(items) + 10)
            strip.run(runs)
        }
        if let fan {
            strip.move(to: rect.maxX - fanWidth - 2)
            strip.fan(fan)
        }
    }
}

/// A pass over the item, left to right: each piece goes in at `x` and moves it on. Without a `ctx` it only measures.
@MainActor
private final class Strip: Painter {
    let ctx: CGContext?, t: Theme, mid: CGFloat
    private(set) var x: CGFloat
    /// What the figures' slots keep free beyond what's drawn.
    private var slack: CGFloat = 0
    var pen: CGContext? { ctx }

    init(_ ctx: CGContext?, _ t: Theme, x: CGFloat, mid: CGFloat) { (self.ctx, self.t, self.x, self.mid) = (ctx, t, x, mid) }

    static func width(_ body: (Strip) -> Void) -> CGFloat {
        let strip = Strip(nil, .dark, x: 0, mid: 0)
        body(strip)
        return strip.x + strip.slack
    }

    // MARK: The menu bar's own inks: its label color, and the tones that read on it.

    var ink: NSColor { t.isDark ? .white : t.ink }
    private var rose: NSColor { t.hex(0xFF8FA2, 0xD21F45) }

    /// Fills `shape` in a pacing state's colors, with a glow.
    private func light(_ shape: CGPath, _ state: PacingState, blur: CGFloat) {
        let c = t.pacing(state), top = t.isDark && state == .plenty ? rgb(0x9CCBFF) : c.top
        let glow: CGFloat = switch state {
        case .plenty: t.isDark ? 0.85 : 0.35
        case .onPace: t.isDark ? 0.45 : 0.18
        case .tight: t.isDark ? 0.7 : 0.35
        case .veryTight: t.isDark ? 0.75 : 0.35
        }
        ctx?.glow(shape, color: c.glow.alpha(glow), blur: blur, base: c.bottom)
        ctx?.fillVertical(shape, top, c.bottom)
    }

    // MARK: Pieces

    /// `gap`, then `w` by `h` centered on the middle.
    func piece(_ w: CGFloat, _ h: CGFloat, gap: CGFloat = 0, _ draw: (CGRect, CGContext) -> Void) {
        if let ctx { draw(CGRect(x + gap, mid - h / 2, w, h), ctx) }
        x += gap + w
    }

    private func text(_ text: Text, gap: CGFloat) {
        draw(text, x: x + gap, mid: mid)
        x += gap + text.width
    }

    private func figure(_ s: String) -> Text { Text(s, F.tab(11.5, 650), ink) }

    /// A figure in a slot for the widest one of its kind ("100%", "88/88", "8:88", "88h"), so the item keeps its width as
    /// it changes (a width change relayouts the menu bar). What follows sits right after the digits, up to `settle`.
    private func figure(_ s: String, _ color: NSColor, gap: CGFloat = 3, slot: Bool = true) {
        func eights(_ n: Int) -> String { String(repeating: "8", count: n) }
        let widest = s.hasSuffix("%") ? "100%" : s.hasSuffix("°") ? "88°"
            : s.contains("/") ? s.split(separator: "/").map { eights(max($0.count, 2)) }.joined(separator: "/")
            : s.contains(":") ? eights(max(s.count - 3, 1)) + ":88" : eights(max(s.count - 1, 2)) + String(s.last ?? "m")
        let text = Text(s, F.tab(11.5, 650), color)
        self.text(text, gap: gap)
        if slot { slack += max(0, figure(widest).width - text.width) }
    }

    /// Moves past what the last slot kept free.
    private func settle() { move(to: x + slack) }
    func move(to x: CGFloat) { (self.x, slack) = (x, 0) }

    // MARK: The item's parts

    /// A provider's mark, its meter, and what's pressing.
    func meter(_ m: MenuBarProviderModel, badge: Bool) {
        // Brand mark: Claude clay, OpenAI in the label color, the Gemini sparkle violet.
        let tone = switch m.provider {
        case .claude: t.hex(0xE8956F, 0xD97757)
        case .codex: ink
        case .gemini: t.hex(0xAE9BF2, 0x7558C0)
        }
        piece(14, 14) { mark, ctx in badged(badge ? mark : nil) { BrandMark.draw(m.provider, in: mark, color: tone, ctx: ctx) } }
        piece(1.5 + 5 * 6 + 4 * 1.5 + 1.5, 14, gap: 5) { track, ctx in
            ctx.fill(rounded(track, 4), black(t.isDark ? 0.25 : 0.05))
            ctx.layer(alpha: m.blockedCountdown != nil ? 0.4 : m.fault ? 0.5 : 1) {
                for i in 0..<5 {
                    let cell = rounded(track.part(1.5 + CGFloat(i) * 7.5, 1.5, width: 6, height: 11), 1.5)
                    if i < m.cells { light(cell, m.state, blur: 4) } else { ctx.fill(cell, t.tint(0.16, 0.13)) }
                }
            }
            // The session meter wears a small "5h" notch so it's never mistaken for the week.
            if m.tracksSession {
                let notch = Text("5H", F.sf(6.5, 800), t.hex(0x15161A, 0xFFFFFF), kern: 0.2)
                let r = CGRect(track.maxX - notch.width - 3.5, mid - 9.5, notch.width + 3, 7.5)
                ctx.fill(rounded(r, 2.5), t.isDark ? white(0.92) : rgb(0x2A2C31), shadow: t.isDark ? black(0.6) : white(0.9), blur: 1.5)
                draw(notch, x: r.midX + 0.1, mid: r.midY, align: .center)
            }
        }
        if let percent = m.percent { figure(percent, ink.fade(m.fault ? 0.6 : 0.92), gap: 4) }
        // The model whose limit the meter shows, when it isn't the week's. It follows the digits; the slot's slack comes after both.
        if let scope = m.scope { text(Text(scope, F.sf(10.5, 600), ink.fade(m.fault ? 0.5 : 0.7)), gap: 4) }
        settle()
        if let blocked = m.blockedCountdown {
            piece(7, 9, gap: 5) { Glyph.pause(in: $0, color: rose, ctx: $1) }
            figure(blocked, rose)
        } else {
            if m.hourglass { piece(7, 10, gap: 5) { Glyph.hourglass(in: $0, color: t.hex(0x9CCBFF, 0x1F6FEB), ctx: $1) } }
            if let session = m.session {
                let color = switch session.level {
                case .normal: ink.fade(0.82)
                case .amber: t.amber
                case .rose, .blocked: rose
                }
                piece(11, 11, gap: 8) { Glyph.ring(in: $0, fraction: session.used, color: color, track: color.fade(0.22), lineWidth: 2, ctx: $1) }
                figure(session.countdown, color)
            }
        }
        if m.fault { piece(9, 9, gap: 4) { Glyph.fault(in: $0, color: ink.fade(0.7), ctx: $1) } }
    }

    /// The most pressing live run: a list mark and its figure; a rose mark when a run needs you
    /// ("2 need you" when several do); the quiet mark and how long, in amber, when it went quiet.
    /// The words take their own width, and "·3" follows when several runs are live.
    func run(_ r: RunsMenuBarModel) {
        piece(11, 11) { box, ctx in
            if r.needsInput {
                ctx.glow(oval(box), color: t.rose.fade(t.isDark ? 0.6 : 0.3), blur: 3, base: t.rose)
                ctx.fill(oval(box), t.rose)
                ctx.stroke(line(box.midX, box.minY + 2.6, box.midX, box.midY + 0.8), .white, width: 1.6, cap: .round)
                ctx.fill(oval(CGRect(box.midX - 0.9, box.maxY - 3.6, 1.8, 1.8)), .white)
            } else if r.quiet {
                // The quiet mark: an open ring with a dot, as on the card.
                ctx.stroke(oval(box.insetBy(dx: 1.4, dy: 1.4)), t.amber, width: 1.5)
                ctx.fill(circle(CGPoint(x: box.midX, y: box.midY), 1.6), t.amber)
            } else {
                // A list mark, not a ring: the 5-hour session already wears a ring beside it.
                let blue = t.hex(0x9CCBFF, 0x2270F0)
                for (dy, inset) in [(-3.6, 0), (0, 1.6), (3.6, 0)] as [(CGFloat, CGFloat)] {
                    ctx.fill(oval(CGRect(box.minX, mid + dy - 1.15, 2.3, 2.3)), blue)
                    ctx.stroke(line(box.minX + 4.2 + inset, mid + dy, box.maxX, mid + dy), blue, width: 1.6, cap: .round)
                }
            }
        }
        figure(r.text, r.quiet && !r.needsInput ? t.amber : ink.fade(0.92), slot: r.needsInputCount < 2 && !r.quiet)
        // After the slot, so the count doesn't shift as the figure changes.
        settle()
        if r.liveCount > 1, r.needsInputCount < 2 { text(Text("·\(r.liveCount)", F.tab(10, 650), ink.fade(0.55)), gap: 2) }
    }

    /// The fan symbol, the sensor's temperature and the fan speed: "58° 3.4k".
    func fan(_ fan: FanReadout) {
        piece(11, 11) { box, _ in symbol("fan.fill", ink.fade(0.82), in: box) }
        figure(fan.degrees, ink.fade(0.92))
        settle()
        figure(fan.speed, ink.fade(0.62), gap: 4, slot: false)
    }

    /// Draws the first mark with a small blue dot on its top-right corner when an update is waiting,
    /// cut out from the mark so it reads on any wallpaper. The item's width doesn't change.
    func badged(_ mark: CGRect?, _ drawMark: () -> Void) {
        guard let mark, let ctx else { return drawMark() }
        let center = CGPoint(x: mark.maxX - 1, y: mark.minY + 1.5)
        ctx.withState {
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            drawMark()
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: CGRect(center: center, side: 8.5))
            ctx.endTransparencyLayer()
        }
        light(circle(center, 2.75), .plenty, blur: 3)
    }
}
