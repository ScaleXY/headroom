import AppKit
import HeadroomKit

@MainActor
enum StatusItemRenderer {
    static let height: CGFloat = 22

    typealias Palette = (top: NSColor, bottom: NSColor, glow: NSColor)

    static func palette(_ s: PacingState, dark: Bool) -> Palette {
        switch (s, dark) {
        case (.plenty, true): (rgb(0x9CCBFF), rgb(0x4A8EFF), rgb(0x4A8EFF, 0.85))
        case (.plenty, false): (rgb(0x64A8FF), rgb(0x2270F0), rgb(0x2270F0, 0.35))
        case (.onPace, true): (rgb(0xFFFFFF), rgb(0xD3D6DD), white(0.45))
        case (.onPace, false): (rgb(0x50535B), rgb(0x25272C), black(0.18))
        case (.tight, true): (rgb(0xFFDA7A), rgb(0xF4A51F), rgb(0xF4A51F, 0.7))
        case (.tight, false): (rgb(0xFFCB55), rgb(0xE99200), rgb(0xE99200, 0.35))
        case (.veryTight, true): (rgb(0xFF8FA2), rgb(0xEE3459), rgb(0xEE3459, 0.75))
        case (.veryTight, false): (rgb(0xFF6F86), rgb(0xDD2448), rgb(0xDD2448, 0.35))
        }
    }

    /// The menu bar's own inks: its label color, and the amber and rose that read on it.
    private static func ink(_ dark: Bool) -> NSColor { dark ? .white : rgb(0x1C1C1E) }
    private static func amber(_ dark: Bool) -> NSColor { dark ? rgb(0xFFC248) : rgb(0xB87200) }
    private static func rose(_ dark: Bool) -> NSColor { dark ? rgb(0xFF8FA2) : rgb(0xD21F45) }

    // MARK: Layout

    static func width(_ items: [MenuBarProviderModel], fan: FanReadout? = nil, runs: RunsMenuBarModel? = nil) -> CGFloat {
        metersWidth(items) + (runs.map { 10 + runsWidth($0) } ?? 0) + (fan == nil ? 0 : 10 + fanWidth)
    }

    static func metersWidth(_ items: [MenuBarProviderModel]) -> CGFloat {
        items.isEmpty ? 22 : items.map(groupWidth).reduce(0, +) + CGFloat(items.count - 1) * 12 + 4
    }

    // MARK: Run indicator

    /// The figure's slot is sized for the widest text of its kind ("100%", or "88/88" sized to the
    /// counts), so the item keeps its width as the run moves; "2 need you" and "quiet 18m" take
    /// their own width, and "·3" follows when several runs are live.
    static func runsWidth(_ r: RunsMenuBarModel) -> CGFloat {
        11 + 3 + slotWidth(r) + (showsCount(r) ? 2 + countText(r.liveCount, color: .black).width : 0)
    }

    /// Room for the figure or words, before the count.
    static func slotWidth(_ r: RunsMenuBarModel) -> CGFloat {
        if r.needsInputCount > 1 || r.quiet { return figureWidth(r.text) }
        let widest: String
        if r.text.hasSuffix("%") { widest = "100%" }
        else {
            let parts = r.text.split(separator: "/")
            widest = parts.map { String(repeating: "8", count: max($0.count, 2)) }.joined(separator: "/")
        }
        return max(figureWidth(widest), figureWidth(r.text))
    }

    static func showsCount(_ r: RunsMenuBarModel) -> Bool { r.liveCount > 1 && r.needsInputCount < 2 }

    static func countText(_ n: Int, color: NSColor) -> Text { Text("·\(n)", F.tab(10, 650), color) }

    /// The most pressing live run: a list mark and its figure; a rose mark when a run needs you
    /// ("2 need you" when several do); the quiet mark and how long, in amber, when it went quiet.
    static func drawRuns(_ r: RunsMenuBarModel, x: CGFloat, mid: CGFloat, dark: Bool, ctx: CGContext) {
        let ink = Self.ink(dark)
        let box = CGRect(x: x, y: mid - 5.5, width: 11, height: 11)
        var textColor = ink.fade(0.92)
        if r.needsInput {
            let rose = dark ? rgb(0xFF6982) : rgb(0xD21F45)
            ctx.glow(oval(box), color: rose.fade(dark ? 0.6 : 0.3), blur: 3, base: rose)
            ctx.fill(oval(box), rose)
            ctx.stroke(line(box.midX, box.minY + 2.6, box.midX, box.midY + 0.8), .white, width: 1.6, cap: .round)
            ctx.fill(oval(CGRect(x: box.midX - 0.9, y: box.maxY - 3.6, width: 1.8, height: 1.8)), .white)
        } else if r.quiet {
            // The quiet mark: an open ring with a dot, as on the card.
            textColor = amber(dark)
            ctx.stroke(oval(box.insetBy(dx: 1.4, dy: 1.4)), textColor, width: 1.5)
            ctx.fill(oval(CGRect(x: box.midX - 1.6, y: box.midY - 1.6, width: 3.2, height: 3.2)), textColor)
        } else {
            // A list mark, not a ring: the 5-hour session already wears a ring beside it.
            let blue = dark ? rgb(0x9CCBFF) : palette(.plenty, dark: dark).bottom
            for (i, dy) in ([-3.6, 0, 3.6] as [CGFloat]).enumerated() {
                let cy = mid + dy
                ctx.fill(oval(CGRect(x: box.minX, y: cy - 1.15, width: 2.3, height: 2.3)), blue)
                ctx.stroke(line(box.minX + 4.2 + (i == 1 ? 1.6 : 0), cy, box.maxX, cy), blue, width: 1.6, cap: .round)
            }
        }
        countdownText(r.text, color: textColor).draw(x: x + 11 + 3, capCenter: mid, in: ctx)
        if showsCount(r) {
            // After the slot, so the count doesn't shift as the figure changes.
            countText(r.liveCount, color: ink.fade(0.55)).draw(x: x + 11 + 3 + slotWidth(r) + 2, capCenter: mid, in: ctx)
        }
    }

    // MARK: Fan readout

    /// Fixed slots ("88°", "8.8k") so the item keeps its width as the numbers move.
    static var fanWidth: CGFloat {
        11 + 3 + max(figureWidth("88°"), figureWidth("100°")) + 4 + figureWidth("8.8k")
    }

    /// The fan symbol, the sensor's temperature and the fan speed: "58° 3.4k".
    static func drawFan(_ fan: FanReadout, x: CGFloat, mid: CGFloat, ink: NSColor, ctx: CGContext) {
        var x = x
        CanvasControlView.drawSymbol("fan.fill", in: CGRect(x: x, y: mid - 5.5, width: 11, height: 11), color: ink.fade(0.82), ctx: ctx)
        x += 11 + 3
        let degrees = countdownText(fan.degrees, color: ink.fade(0.92))
        degrees.draw(x: x, capCenter: mid, in: ctx)
        x += max(figureWidth("88°"), degrees.width) + 4
        countdownText(fan.speed, color: ink.fade(0.62)).draw(x: x, capCenter: mid, in: ctx)
    }

    static let meterWidth: CGFloat = 1.5 + 5 * 6 + 4 * 1.5 + 1.5

    static func groupWidth(_ m: MenuBarProviderModel) -> CGFloat {
        var w: CGFloat = 14 + 5 + meterWidth
        if m.percent != nil { w += 4 + percentWidth }
        if let s = m.scope { w += 4 + scopeText(s, color: .black).width }
        if m.hourglass && m.blockedCountdown == nil { w += 5 + 7 }
        if let b = m.blockedCountdown { w += 5 + 7 + 3 + slotWidth(b) }
        else if let s = m.session { w += 5 + 3 + 11 + 3 + slotWidth(s.countdown) }
        if m.fault { w += 4 + 9 }
        return ceil(w)
    }

    /// The model whose limit the meter shows, when it isn't the week's.
    static func scopeText(_ s: String, color: NSColor) -> Text { Text(s, F.sf(10.5, 600), color) }

    static func countdownText(_ s: String, color: NSColor) -> Text { Text(s, F.tab(11.5, 650), color) }
    private static func figureWidth(_ s: String) -> CGFloat { countdownText(s, color: .black).width }

    /// Fixed slot for "100%", so the item keeps its width as the number changes.
    static var percentWidth: CGFloat { figureWidth("100%") }

    /// Countdown slots are sized for their widest form ("88m", "8:88", "88h") so the item's
    /// width doesn't change every minute (a width change relayouts the menu bar).
    static func slotWidth(_ s: String) -> CGFloat {
        let widest = s.contains(":") ? String(repeating: "8", count: max(s.count - 3, 1)) + ":88" : String(repeating: "8", count: max(s.count - 1, 2)) + String(s.last ?? "m")
        return max(figureWidth(s), figureWidth(widest))
    }

    // MARK: Image

    /// CPU rendering into a premultiplied sRGB bitmap. The glows are CG shadows: drawn straight into the status bar's
    /// layer, CoreAnimation renders them on its accelerated path, which maps a ~190 MB Metal shader archive into the
    /// process. So the item is rendered here and AppKit only composites it.
    static func renderBitmap(_ items: [MenuBarProviderModel], fan: FanReadout? = nil, runs: RunsMenuBarModel? = nil, updateBadge: Bool = false,
                             size: NSSize, dark: Bool, scale: CGFloat) -> CGImage? {
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        let gc = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        draw(items, in: CGRect(origin: .zero, size: size), dark: dark, updateBadge: updateBadge, ctx: ctx)
        if let runs { drawRuns(runs, x: metersWidth(items) + 10, mid: size.height / 2, dark: dark, ctx: ctx) }
        if let fan { drawFan(fan, x: size.width - fanWidth - 2, mid: size.height / 2, ink: ink(dark), ctx: ctx) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    static func draw(_ items: [MenuBarProviderModel], in rect: CGRect, dark: Bool, updateBadge: Bool = false, ctx: CGContext) {
        let ink = Self.ink(dark)
        let mid = rect.midY
        var x = rect.minX + 2
        if items.isEmpty {
            let mark = CGRect(x: x, y: mid - 8, width: 16, height: 16)
            return badged(updateBadge ? mark : nil, dark: dark, ctx: ctx) { HeadroomMark.draw(in: mark, ctx: ctx, dropShadow: false) }
        }
        for (i, m) in items.enumerated() {
            if i > 0 { x += 12 }
            let dim: CGFloat = m.blockedCountdown != nil ? 0.4 : (m.fault ? 0.5 : 1)
            // Brand mark: Claude clay, OpenAI in the label color, the Gemini sparkle violet.
            let markColor: NSColor = switch m.provider {
            case .claude: dark ? rgb(0xE8956F) : rgb(0xD97757)
            case .codex: ink
            case .gemini: dark ? rgb(0xAE9BF2) : rgb(0x7558C0)
            }
            let mark = CGRect(x: x, y: mid - 7, width: 14, height: 14)
            badged(updateBadge && i == 0 ? mark : nil, dark: dark, ctx: ctx) { BrandMark.draw(m.provider, in: mark, color: markColor, ctx: ctx) }
            x += 14 + 5
            // Micro meter.
            let track = CGRect(x: x, y: mid - 7, width: meterWidth, height: 14)
            ctx.fill(rounded(track, 4), dark ? black(0.25) : black(0.05))
            let p = palette(m.state, dark: dark)
            ctx.layer(alpha: dim) {
                for c in 0..<5 {
                    let shape = rounded(CGRect(x: x + 1.5 + CGFloat(c) * 7.5, y: mid - 5.5, width: 6, height: 11), 1.5)
                    if c < m.cells {
                        ctx.glow(shape, color: p.glow, blur: 4, base: p.bottom)
                        ctx.fillVertical(shape, p.top, p.bottom)
                    } else {
                        ctx.fill(shape, dark ? white(0.16) : black(0.13))
                    }
                }
            }
            // The session meter wears a small "5h" notch so it's never mistaken for the week.
            if m.tracksSession {
                let notch = Text("5H", F.sf(6.5, 800), dark ? rgb(0x15161A) : white(1), kern: 0.2)
                let r = CGRect(x: x + meterWidth - notch.width - 3.5, y: mid - 9.5, width: notch.width + 3, height: 7.5)
                ctx.fill(rounded(r, 2.5), dark ? white(0.92) : rgb(0x2A2C31), shadow: dark ? black(0.6) : white(0.9), blur: 1.5)
                notch.draw(x: r.midX + 0.1, capCenter: r.midY, align: .center, in: ctx)
            }
            x += meterWidth
            let scopeColor = ink.fade(m.fault ? 0.5 : 0.7)
            if let pct = m.percent {
                x += 4
                let t = countdownText(pct, color: ink.fade(m.fault ? 0.6 : 0.92))
                t.draw(x: x, capCenter: mid, in: ctx)
                // The name follows the digits; the slot's slack comes after both.
                if let scope = m.scope { scopeText(scope, color: scopeColor).draw(x: x + t.width + 4, capCenter: mid, in: ctx) }
                x += percentWidth
            } else if let scope = m.scope {
                scopeText(scope, color: scopeColor).draw(x: x + 4, capCenter: mid, in: ctx)
            }
            if let scope = m.scope { x += 4 + scopeText(scope, color: scopeColor).width }
            if let blocked = m.blockedCountdown {
                x += 5
                Glyph.pause(in: CGRect(x: x, y: mid - 4.5, width: 7, height: 9), color: rose(dark), ctx: ctx)
                x += 7 + 3
                let t = countdownText(blocked, color: rose(dark))
                t.draw(x: x, capCenter: mid, in: ctx)
                x += t.width
            } else {
                if m.hourglass {
                    x += 5
                    Glyph.hourglass(in: CGRect(x: x, y: mid - 5, width: 7, height: 10), color: dark ? rgb(0x9CCBFF) : rgb(0x1F6FEB), ctx: ctx)
                    x += 7
                }
                if let s = m.session {
                    x += 5 + 3
                    let c: NSColor = switch s.level {
                    case .normal: ink.fade(0.82)
                    case .amber: amber(dark)
                    case .rose, .blocked: rose(dark)
                    }
                    Glyph.ring(in: CGRect(x: x, y: mid - 5.5, width: 11, height: 11), fraction: CGFloat(s.used), color: c,
                               track: c.fade(0.22), lineWidth: 2, ctx: ctx)
                    x += 11 + 3
                    let t = countdownText(s.countdown, color: c)
                    t.draw(x: x, capCenter: mid, in: ctx)
                    x += t.width
                }
            }
            if m.fault {
                x += 4
                Glyph.fault(in: CGRect(x: x, y: mid - 4.5, width: 9, height: 9), color: ink.fade(0.7), ctx: ctx)
                x += 9
            }
        }
    }

    /// Draws the first mark with a small blue dot on its top-right corner when an update is waiting,
    /// cut out from the mark so it reads on any wallpaper. The item's width doesn't change.
    private static func badged(_ mark: CGRect?, dark: Bool, ctx: CGContext, _ drawMark: () -> Void) {
        guard let mark else { return drawMark() }
        let center = CGPoint(x: mark.maxX - 1, y: mark.minY + 1.5)
        ctx.withState {
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            drawMark()
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: CGRect(x: center.x - 4.25, y: center.y - 4.25, width: 8.5, height: 8.5))
            ctx.endTransparencyLayer()
        }
        let dot = circle(center, 2.75), p = palette(.plenty, dark: dark)
        ctx.glow(dot, color: p.glow, blur: 3, base: p.bottom)
        ctx.fillVertical(dot, p.top, p.bottom)
    }
}
