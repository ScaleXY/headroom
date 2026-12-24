import AppKit
import HeadroomKit

/// An interactive area produced while rendering (tooltips, menus, clicks).
struct HitRegion {
    enum Action: Equatable {
        case none
        case breakdownMenu(Provider)
        case openWeek(Provider, Int)
        case refresh
        case settings
        case tab(Int)
        case activityMode(Int)
        case activityRange(Int)
        /// A provider's card: right-clicked, it shares.
        case card(Provider)
        /// An Activity card's chart, `count` bars across: a press selects from them.
        case bars(count: Int)
        /// The × on an Activity card's span chip: back to the whole range.
        case clearSelection
        case update
        case dismissUpdate
        /// Show or hide a run card's finished rows (and the rows past the cap).
        case toggleRun(String)
        /// Open or close one row's details: run id, row id.
        case toggleRow(String, String)
        /// The "···" menu on a run card.
        case runMenu(String)
        /// A button in a run card's question block.
        case runButton(String, RunButton)
        /// List every finished run of the last day, or go back to the few.
        case moreRecent
        /// The empty Runs tab's "Connect your agents".
        case connectAgents
        /// Open a run's own page from the Runs list.
        case openRun(String)
        /// Back from a run's page to the list.
        case closeRun
        /// Show or hide the finished runs folded into one line (Two-line's summary).
        case toggleFinished
    }

    enum RunButton: Equatable { case openSession, copyResume, close }
    var rect: CGRect
    var tooltip: String?
    var action: Action = .none
    /// Draws a hover fill of this corner radius over `rect` while the pointer is on it.
    var hover: CGFloat?
}

/// Collects hit regions during a render pass.
final class RenderOutput {
    var regions: [HitRegion] = []
    func add(_ rect: CGRect, tooltip: String? = nil, action: HitRegion.Action = .none, hover: CGFloat? = nil) {
        regions.append(HitRegion(rect: rect, tooltip: tooltip, action: action, hover: hover))
    }
}

/// Something that draws in one theme into one context: a card, the drawn windows, the stage beside them, a share image.
@MainActor
protocol Painter {
    associatedtype Target
    var t: Theme { get }
    var ctx: Target { get }
    /// Where the verbs below draw. Nil while measuring: they do nothing.
    var pen: CGContext? { get }
}

extension Painter where Target == CGContext {
    var pen: CGContext? { ctx }
}

extension Painter {
    func draw(_ text: Text, x: CGFloat, baseline: CGFloat, align: NSTextAlignment = .left) {
        if let pen { text.draw(x: x, baseline: baseline, align: align, in: pen) }
    }

    func draw(_ text: Text, x: CGFloat, mid: CGFloat, align: NSTextAlignment = .left) {
        if let pen { text.draw(x: x, capCenter: mid, align: align, in: pen) }
    }

    func draw(_ block: TextBlock?, x: CGFloat, top: CGFloat) {
        if let pen { block?.draw(x: x, top: top, in: pen) }
    }

    /// One run of text in `color` (ink unless told otherwise), its capitals centered on `mid`, cut with an ellipsis to `fit`.
    func text(_ s: String?, _ font: NSFont, _ color: NSColor? = nil, x: CGFloat, mid: CGFloat, _ align: NSTextAlignment = .left, kern: CGFloat = 0,
              fit: CGFloat? = nil) {
        guard pen != nil, let s else { return }
        let color = color ?? t.ink
        draw(fit.map { Text(s, font, color, kern: kern, fit: $0) } ?? Text(s, font, color, kern: kern), x: x, mid: mid, align: align)
    }

    func text(_ s: String?, _ font: NSFont, _ color: NSColor? = nil, x: CGFloat, baseline: CGFloat, _ align: NSTextAlignment = .left,
              kern: CGFloat = 0) {
        if pen != nil, let s { draw(Text(s, font, color ?? t.ink, kern: kern), x: x, baseline: baseline, align: align) }
    }

    /// One run in a line box `line` tall from `top`, as CSS sets it.
    func text(_ s: String, _ font: NSFont, _ color: NSColor? = nil, x: CGFloat, top: CGFloat, line: CGFloat, _ align: NSTextAlignment = .left,
              kern: CGFloat = 0) {
        text(s, font, color, x: x, baseline: baseline(top: top, font: font, lineHeight: line), align, kern: kern)
    }

    /// An SF Symbol, tinted, at its own aspect inside `rect`.
    func symbol(_ name: String, _ color: NSColor, in rect: CGRect, weight: NSFont.Weight = .semibold) {
        let config = NSImage.SymbolConfiguration(pointSize: rect.height, weight: weight).applying(.init(paletteColors: [color]))
        guard let pen, let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let s = image.size, k = min(rect.width / max(s.width, 1), rect.height / max(s.height, 1))
        drawing(in: NSGraphicsContext(cgContext: pen, flipped: true)) {
            image.draw(in: CGRect(rect.midX - s.width * k / 2, rect.midY - s.height * k / 2, s.width * k, s.height * k), from: .zero,
                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    func glyph(_ glyph: Glyph, _ color: NSColor, in rect: CGRect) {
        if let pen { glyph(in: rect, color: color, ctx: pen) }
    }

    /// Pause bars: a 5-hour limit.
    func pause(_ color: NSColor, in rect: CGRect) {
        if let pen { Glyph.pause(in: rect, color: color, ctx: pen) }
    }

    /// Status dot with a soft halo (freshness and footer).
    func dot(_ color: NSColor, x: CGFloat, mid: CGFloat) {
        for (r, alpha) in [(6, 0.16), (3, 1)] as [(CGFloat, CGFloat)] { pen?.fill(circle(CGPoint(x: x, y: mid), r), color.fade(alpha)) }
    }

    func tile(_ p: Provider, in rect: CGRect, shadow: Bool = true) {
        if let pen { BrandMark.drawTile(p, in: rect, theme: t, ctx: pen, shadow: shadow) }
    }

    /// A segmented control (CSS `.sg`): a recessed track with a raised selected segment.
    func segmentTrack(_ r: CGRect) {
        pen?.fill(rounded(r, 10), t.segmentTrack)
        if t.isDark { pen?.innerStroke(rounded(r, 10), t.segmentTrackBorder, width: 0.5) }
    }

    func raisedSegment(_ r: CGRect) {
        pen?.fill(rounded(r, 8), t.hex(0x2E2F34, 0xFFFFFF), shadow: black(t.isDark ? 0.35 : 0.12), blur: 3, dy: 1)
        pen?.fillVertical(rounded(r, 8), t.segmentOnTop, t.segmentOnBottom)
    }

    /// Draws `body` faded as one, or as it is.
    func dimmed(_ alpha: CGFloat?, _ body: () -> Void) {
        if let alpha, let pen { pen.layer(alpha: alpha, body) } else { body() }
    }
}

/// A painter that lays out from a cursor: `x`, `y` and `w` are the column's left edge, its next free line and its width.
/// Pieces draw at the cursor and move `y` past themselves.
@MainActor
protocol Column: Painter, AnyObject {
    var x: CGFloat { get set }
    var y: CGFloat { get set }
    var w: CGFloat { get set }
}

extension Column {
    var right: CGFloat { x + w }

    /// The next `height` of the column, `gap` under what's above.
    func take(_ height: CGFloat, gap: CGFloat = 0) -> CGRect {
        y += gap + height
        return CGRect(x, y - height, w, height)
    }

    func paragraph(_ block: TextBlock, indent: CGFloat = 0) {
        draw(block, x: x + indent, top: y)
        y += block.height
    }

    /// `body` in a column narrower by `left` and `right`.
    func inset(_ left: CGFloat, _ right: CGFloat = 0, _ body: () -> Void) {
        let before = (x, w)
        (x, w) = (x + left, w - left - right)
        body()
        (x, w) = before
    }

    /// `text` ending at `edge`, which moves `gap` left of it for what comes before.
    func trailing(_ text: Text?, _ edge: inout CGFloat, mid: CGFloat, gap: CGFloat) {
        guard let text else { return }
        draw(text, x: edge, mid: mid, align: .right)
        edge -= text.width + gap
    }
}

/// One render pass over a card. While measuring, `ctx` is nil: every drawing call does nothing, so the
/// code that draws a card is also the code that measures it.
@MainActor
final class Canvas: Column {
    private(set) var ctx: CGContext?, out: RenderOutput?
    let t: Theme
    var x: CGFloat, y: CGFloat, w: CGFloat
    var pen: CGContext? { ctx }

    init(_ ctx: CGContext?, _ t: Theme, _ out: RenderOutput? = nil, x: CGFloat = 0, y: CGFloat = 0, w: CGFloat = 0) {
        (self.ctx, self.t, self.out, self.x, self.y, self.w) = (ctx, t, out, x, y, w)
    }

    /// `body` at the cursor, `inset` in from the sides of what `surface` draws behind it: it runs once to measure and, when
    /// drawing, again over the surface.
    func backed(inset: CGFloat, by surface: (CGRect) -> Void, _ body: () -> Void) {
        let pass = (ctx, out), top = y
        (ctx, out) = (nil, nil)
        self.inset(inset, inset, body)
        (ctx, out) = pass
        guard ctx != nil || out != nil else { return }
        surface(CGRect(x, top, w, y - top))
        y = top
        self.inset(inset, inset, body)
    }

    /// A card at the cursor, as wide as the canvas. Returns the height `body` advanced by. `region` makes the whole card one
    /// region, under the ones `body` adds.
    @discardableResult
    func card(_ provider: Provider?, state: PacingState? = nil, region: HitRegion? = nil, inset: CGFloat = 14, _ body: () -> Void) -> CGFloat {
        let top = y
        backed(inset: inset, by: { rect in
            if let region { out?.add(rect, tooltip: region.tooltip, action: region.action, hover: region.hover) }
            if let ctx { CardChrome.draw(rect, provider: provider, theme: t, ctx: ctx, state: state) }
        }, body)
        return y - top
    }

    /// `cards` from the cursor down, 10 pt apart, each a region to share its provider from, under the ones in it.
    func column<Card>(_ cards: [Card], _ provider: (Card) -> Provider, _ draw: (Card) -> Void) {
        for (i, card) in cards.enumerated() {
            if i > 0 { y += 10 }
            let top = y, first = out?.regions.count ?? 0
            draw(card)
            out?.regions.insert(HitRegion(rect: CGRect(x, top, w, y - top), action: .card(provider(card))), at: first)
        }
    }

    /// A section's heading over its card, 30 pt tall: the title on the left, what it sums to on the right.
    func sectionTitle(_ title: String, right: String, _ font: NSFont) {
        let mid = take(30).minY + 14
        text(title, F.sf(15, 650), x: x + 3, mid: mid, kern: -0.15)
        text(right, font, t.muted, x: self.right - 3, mid: mid, .right)
    }

    /// A dot `d` across from `x`, centered on `mid`; `glow` haloes it in its own color.
    func dot(x: CGFloat, mid: CGFloat, d: CGFloat, _ color: NSColor, glow: CGFloat? = nil) {
        ctx?.fill(oval(CGRect(x, mid - d / 2, d, d)), color, shadow: glow == nil ? nil : color, blur: glow ?? 0)
    }
}

/// Card surface (PLAN §3.3, redesign §2): glass gradient, hairline and top highlight; on a provider
/// card, a top-edge light in the provider's tone; on a Limits card, a top-right glow in its state color.
enum CardChrome {
    /// - Parameters:
    ///   - provider: draws the top-edge light and wash in this provider's tone (rule 3). Nil for
    ///     cards that belong to no provider.
    ///   - state: the Limits card's pacing state, for the top-right state glow (rule 4). Only the
    ///     Limits card passes it; every other card gets the edge light alone.
    static func draw(_ rect: CGRect, provider: Provider?, theme t: Theme, ctx: CGContext, radius: CGFloat = 14, state: PacingState? = nil) {
        let shape = rounded(rect, radius)
        if t.isDark {
            ctx.fillVertical(shape, t.cardTop, t.cardBottom)
        } else {
            ctx.fill(shape, .white, shadow: black(0.05), blur: 22, dy: 8)
            ctx.fill(shape, .white, shadow: black(0.04), blur: 2, dy: 1)
        }
        if let provider {
            // radial-gradient(75% 64px at 16% 0%, tone 11% / 9%, transparent)
            ctx.fillRadial(in: shape, center: CGPoint(x: rect.minX + rect.width * 0.16, y: rect.minY),
                           radii: CGSize(width: rect.width * 0.75, height: 64), color: t.providerTone(provider, ProviderTone.edgeWash(dark: t.isDark)))
        }
        if let state {
            // radial-gradient(260px 170px at 100% 0%, glow, transparent 72%)
            ctx.fillRadial(in: shape, center: CGPoint(x: rect.maxX, y: rect.minY), radii: CGSize(width: 260, height: 170),
                           color: t.stateGlow(state), fadeAt: 0.72)
        }
        if t.isDark {
            ctx.innerStroke(shape, t.cardBorder)
            ctx.fillEdge(shape, t.cardHighlight)
        } else {
            ctx.stroke(rounded(rect.insetBy(dx: -0.5, dy: -0.5), radius + 0.5), t.cardBorder, width: 1)
        }
        guard let provider else { return }
        // The 1.5 pt top-edge light: clear at 3% of the width, the tone at 90% (dark) or 75% (light)
        // at 20%, clear again from 72%. Clipped to the card's corners.
        let tone = t.providerTone(provider), clear = tone.alpha(0)
        ctx.clipped(to: shape) {
            ctx.fillHorizontal(rectangle(rect.part(height: 1.5)), [clear, clear, tone.fade(ProviderTone.edgeLight(dark: t.isDark)), clear],
                               locations: [0, 0.03, 0.20, 0.72])
        }
    }
}

/// The segmented capsule meter with the even-pace caret (PLAN §3.4).
@MainActor
enum MeterRenderer {
    static let height: CGFloat = 22

    static func draw(_ m: MeterModel, rect: CGRect, theme: Theme, ctx: CGContext, segmentHeight: CGFloat = 16, gap: CGFloat = 3, pad: CGFloat = 3,
                     trackRadius: CGFloat = 12, endRadius: CGFloat = 9, innerRadius: CGFloat = 4, glow: CGFloat = 12) {
        ctx.track(rounded(rect, trackRadius), theme)
        let colors = theme.pacing(m.state)
        let w = (rect.width - pad * 2 - gap * 4) / 5
        ctx.layer(alpha: m.opacity) {
            for i in 0..<5 {
                let cell = rounded(rect.part(pad + CGFloat(i) * (w + gap), pad, width: w, height: segmentHeight),
                                   left: i == 0 ? endRadius : innerRadius, right: i == 4 ? endRadius : innerRadius)
                guard i < m.cells else { ctx.fill(cell, theme.meterEmpty); continue }
                ctx.glow(cell, color: colors.glow, blur: glow, base: colors.bottom)
                ctx.fillVertical(cell, colors.top, colors.bottom)
                ctx.fillEdge(cell, white(0.62))
                ctx.fillEdge(cell, dy: -1, black(0.12))
            }
        }
    }

    /// Caret row under the meter: ▲ ON TRACK at fraction τ along the track.
    static func drawCaret(at tau: Double, trackRect: CGRect, top: CGFloat, theme: Theme, ctx: CGContext) {
        let color = theme.ink.alpha(0.45)
        let x = trackRect.minX + 3 + (trackRect.width - 6) * CGFloat(min(max(tau, 0), 1))
        let label = Text("ON TRACK", F.sf(8.5, 650), color, kern: 0.765)
        Glyph.caret(in: CGRect(x - 3.5, top + 3.5, 7, 5), color: color, ctx: ctx)
        let onLeft = x + 4 + label.width + 4 > trackRect.maxX
        label.draw(x: onLeft ? x - 3.5 - 4 : x + 3.5 + 4, capCenter: top + 6, align: onLeft ? .right : .left, in: ctx)
    }
}

/// Verdict badge: glowing dot + state name in a tinted capsule.
enum BadgeRenderer {
    static func draw(_ title: String, state: PacingState, origin: CGPoint, theme: Theme, ctx: CGContext) {
        let c = theme.pacing(state).text
        let label = Text(title, F.sf(12.5, 650), c)
        let r = CGRect(origin.x, origin.y, 8 + 7 + 7 + label.width + 10, 23)
        ctx.box(r, 11.5, c.fade(0.13), stroke: c.fade(0.38))
        ctx.fill(oval(r.icon(8, 7)), c, shadow: c, blur: 8)
        label.draw(x: r.minX + 8 + 7 + 7, capCenter: r.midY, in: ctx)
    }
}

/// Runs `body` with AppKit drawing into `gc` too.
private func drawing(in gc: NSGraphicsContext, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    body()
    NSGraphicsContext.restoreGraphicsState()
}

/// Draws into an offscreen bitmap and returns it (shares, previews, measurement).
@MainActor
func renderImage(size: CGSize, scale: CGFloat = 2, appearance: NSAppearance? = nil, _ body: @escaping (CGContext) -> Void) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    rep.size = size
    guard let gc = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    // The context already maps points to pixels via rep.size.
    // Flip to a top-left origin like the popover's views.
    gc.cgContext.translateBy(x: 0, y: size.height)
    gc.cgContext.scaleBy(x: 1, y: -1)
    drawing(in: gc) {
        if let appearance { appearance.performAsCurrentDrawingAppearance { body(gc.cgContext) } } else { body(gc.cgContext) }
    }
    return rep
}

/// Renders a view's content on the CPU into a bitmap and hands it to the view's layer as contents.
///
/// When AppKit draws a view through `draw(_:)`, CoreAnimation may promote frequently redrawn
/// content to its accelerated CG renderer, which maps a ~190 MB Metal shader archive into the
/// process (measured: 135–171 MB peaks). Layer contents set from a finished CGImage are only
/// composited, so all popover views and the menu bar item render through here.
@MainActor
enum CPUCanvas {
    /// `body` drawn from a top-left origin into a premultiplied sRGB bitmap of `size`.
    static func image(_ size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        drawing(in: NSGraphicsContext(cgContext: ctx, flipped: true)) { body(ctx) }
        return ctx.makeImage()
    }

    static func image(for view: NSView, _ body: (CGContext) -> Void) -> CGImage? {
        image(view.bounds.integral.size, scale: scale(of: view)) { ctx in view.effectiveAppearance.performAsCurrentDrawingAppearance { body(ctx) } }
    }

    static func scale(of view: NSView) -> CGFloat { view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    /// Sets the rendered image as the view's layer contents (call from `updateLayer`).
    static func update(_ view: NSView, _ body: (CGContext) -> Void) {
        guard let layer = view.layer else { return }
        let image = Self.image(for: view, body)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        layer.contentsScale = scale(of: view)
        layer.contentsGravity = .topLeft
        CATransaction.commit()
    }
}

/// A view `render` draws on the CPU into its layer (see `CPUCanvas`). It can fade what it showed out over what it shows next.
@MainActor
class DrawnView: NSView {
    private var fade: (image: CGImage, rect: CGRect, start: Date, time: Double, power: Double)?
    private(set) var fadeTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect, trackingScope], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    /// When the pointer is followed.
    var trackingScope: NSTrackingArea.Options { .activeAlways }
    var theme: Theme { Theme.current(for: effectiveAppearance) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func render(_ ctx: CGContext) {}
    func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    /// Snapshots `picture` (what's shown, unless told otherwise) and fades it out over the next draws.
    func crossfade(over time: Double = 0.22, power: Double = 2, _ picture: ((CGContext) -> Void)? = nil) {
        guard window != nil, let image = CPUCanvas.image(for: self, picture ?? render) else { return }
        stopFade()
        fade = (image, bounds.integral, Date(), time, power)
        fadeTimer = repeating(every: 1.0 / 60) { [weak self] in
            // The view went away mid-fade (the welcome window closed): nothing else would stop this.
            guard let self, let fade else { return false }
            if Date().timeIntervalSince(fade.start) >= fade.time { stopFade() }
            needsDisplay = true
            return true
        }
    }

    func stopFade() {
        fade = nil
        fadeTimer?.invalidate()
        fadeTimer = nil
    }

    override func updateLayer() {
        let alpha = fade.map { pow(1 - min(1, Date().timeIntervalSince($0.start) / $0.time), $0.power) }
        CPUCanvas.update(self) { ctx in
            render(ctx)
            if let fade, let alpha { ctx.withAlpha(alpha) { ctx.drawUpright(fade.image, in: fade.rect) } }
        }
    }
}

/// A repeating timer that also runs while a menu or a scroll tracks; it stops once `tick` returns false.
@MainActor
func repeating(every interval: TimeInterval, _ tick: @escaping @MainActor () -> Bool) -> Timer {
    let timer = Timer(timeInterval: interval, repeats: true) { timer in
        if !MainActor.assumeIsolated(tick) { timer.invalidate() }
    }
    RunLoop.main.add(timer, forMode: .common)
    return timer
}
