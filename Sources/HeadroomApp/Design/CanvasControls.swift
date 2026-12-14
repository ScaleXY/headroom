import AppKit
import HeadroomKit

/// A CPU-drawn window surface with clickable regions: the welcome window and Settings share it,
/// so their segmented controls, switches and buttons look and behave the same.
///
/// Controls are laid out as they're drawn: each goes at `y` in the column `x`…`x + w` and moves `y` past itself.
@MainActor
class CanvasControlView: NSView, Painter {
    struct Region {
        var rect: CGRect
        /// The same from one draw to the next, so the control under the pointer stays lit.
        var id: AnyHashable
        var act: () -> Void
    }

    /// Clickable areas from the last draw; the last match wins. (They live in the view, so an `act`
    /// that needs the view must not hold it.)
    private var regions: [Region] = []
    var hovered: AnyHashable?
    private var fade: (image: CGImage, start: Date)?
    private(set) var fadeTimer: Timer?

    /// The draw in progress.
    private var drawing: CGContext?
    var ctx: CGContext { drawing! }
    private(set) var t = Theme.dark
    var x: CGFloat = 0, y: CGFloat = 0, w: CGFloat = 0
    /// The space below segments, and from the top of one switch row to the next.
    var segmentGap: CGFloat = 20, rowStep: CGFloat = 48

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Subclass hooks

    func drawContent() {}
    func perform(_ region: Region) { region.act() }

    // MARK: Drawing

    func render(_ ctx: CGContext) {
        drawing = ctx
        t = .current(for: effectiveAppearance)
        drawContent()
        // Not kept: it holds the whole bitmap.
        drawing = nil
    }

    /// Snapshots the current content and fades it out over the next draw (page changes).
    func crossfade() {
        guard window != nil, let image = CPUCanvas.image(for: self, render) else { return }
        stopFade()
        fade = (image, Date())
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            let fading = MainActor.assumeIsolated {
                guard let self, let f = self.fade else { return false }
                if Date().timeIntervalSince(f.start) >= 0.22 { self.stopFade() }
                self.needsDisplay = true
                return true
            }
            // The view went away mid-fade (the welcome window closed): nothing else would stop this.
            if !fading { timer.invalidate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    private func stopFade() {
        fade = nil
        fadeTimer?.invalidate()
        fadeTimer = nil
    }

    override func updateLayer() {
        let alpha = fade.map { 1 - min(1, Date().timeIntervalSince($0.start) / 0.22) }
        CPUCanvas.update(self) { ctx in
            self.regions.removeAll()
            self.render(ctx)
            guard let f = self.fade, let alpha else { return }
            ctx.withState {
                ctx.setAlpha(alpha * alpha)
                ctx.drawUpright(f.image, in: self.bounds)
            }
        }
    }

    /// Drops the drawn image (about 10 MB for Settings at 2x) while the window is closed.
    /// `updateLayer()` draws it again.
    func releaseBacking() {
        stopFade()
        layer?.contents = nil
    }

    // MARK: Input

    func hit(_ rect: CGRect, _ id: some Hashable, _ act: @escaping () -> Void) { regions.append(Region(rect: rect, id: id, act: act)) }

    private func region(at p: CGPoint) -> Region? { regions.last { $0.rect.contains(p) } }

    private func hover(_ id: AnyHashable?) {
        if id != hovered { hovered = id; needsDisplay = true }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), id = region(at: p)?.id
        hover(id)
        // Text fields keep their own I-beam.
        if id != nil { NSCursor.pointingHand.set() } else if !subviews.contains(where: { !$0.isHidden && $0.frame.contains(p) }) { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        hover(nil)
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let region = region(at: convert(event.locationInWindow, from: nil)) else {
            window?.makeFirstResponder(self)
            window?.performDrag(with: event)
            return
        }
        perform(region)
        needsDisplay = true
    }

    // MARK: Controls

    /// A small uppercase section label.
    func label(_ s: String) {
        text(s, F.sf(9.5, 700), t.muted2, x: x + 1, mid: y + 4, kern: 0.9)
        y += 14
    }

    /// Pill segments whose widths follow their labels, then share the spare room evenly.
    func segmented<V: Hashable>(_ options: [V], _ title: (V) -> String, selected: V?, enabled: Bool = true, gap: CGFloat? = nil,
                                pick: @escaping (V) -> Void) {
        let r = CGRect(x: x, y: y, width: w, height: 30), track = rounded(r, 10), font = F.sf(12, 600)
        dimmed(enabled ? nil : 0.4) {
            ctx.fill(track, t.segmentTrack)
            if t.isDark { ctx.innerStroke(track, t.segmentTrackBorder, width: 0.5) }
            let natural = options.map { Text(title($0), font, .black).width + 16 }
            let spare = max(0, (w - 4) - natural.reduce(0, +)) / CGFloat(options.count)
            var sx = r.minX + 2
            for (option, width) in zip(options, natural) {
                let seg = CGRect(x: sx, y: r.minY + 2, width: width + spare, height: r.height - 4), on = option == selected
                let shape = rounded(seg, 8)
                if on {
                    ctx.fill(shape, t.hex(0x2E2F34, 0xFFFFFF), shadow: black(t.isDark ? 0.35 : 0.12), blur: 3, dy: 1)
                    ctx.fillVertical(shape, t.segmentOnTop, t.segmentOnBottom)
                } else if enabled, hovered == AnyHashable(option) {
                    ctx.fill(shape, white(t.isDark ? 0.04 : 0.5))
                }
                text(title(option), font, t.ink.fade(on ? 1 : 0.55), x: seg.midX, mid: seg.midY, .center)
                if enabled { hit(seg, option) { pick(option) } }
                sx += seg.width
            }
        }
        y += r.height + (gap ?? segmentGap)
    }

    /// A title, a line of detail and a switch on the right; the whole row toggles.
    func toggle(_ title: String, _ detail: String, on: Bool, enabled: Bool = true, flip: @escaping () -> Void) {
        let r = CGRect(x: x, y: y, width: w, height: 40), zone = r.insetBy(dx: -8, dy: -2)
        dimmed(enabled ? nil : 0.4) {
            if enabled, hovered == AnyHashable(title) { ctx.fill(rounded(zone, 10), t.tint(0.035, 0.025)) }
            text(title, F.sf(13, 600), x: x, mid: r.minY + 12)
            text(detail, F.sf(12), t.muted, x: x, mid: r.minY + 30)
            drawSwitch(on: on, right: r.maxX, mid: r.midY)
        }
        if enabled { hit(zone, title, flip) }
        y += rowStep
    }

    func drawSwitch(on: Bool, right: CGFloat, mid: CGFloat) {
        let rect = CGRect(x: right - 36, y: mid - 11, width: 36, height: 22), track = rounded(rect, 11)
        if on {
            let c = t.pacing(.plenty)
            ctx.glow(track, color: c.glow.fade(0.7), blur: 8, base: c.bottom)
            ctx.fillVertical(track, c.top, c.bottom)
        } else {
            ctx.fill(track, t.tint(0.13, 0.11))
            ctx.innerStroke(track, t.tint(0.06, 0.04), width: 0.5)
        }
        ctx.fill(ellipse(CGRect(x: on ? rect.maxX - 20 : rect.minX + 2, y: rect.minY + 2, width: 18, height: 18)), .white, shadow: black(0.3), blur: 3, dy: 1)
    }

    enum ButtonStyle { case primary, plain, tinted }

    /// A button right-aligned at `right`: primary (ink pill), plain (text) or tinted (soft pill). Returns its rect.
    /// `id` is for a button whose title changes, or isn't the only one with it.
    @discardableResult
    func button(_ title: String, id: AnyHashable? = nil, right: CGFloat, mid: CGFloat, style: ButtonStyle = .tinted, enabled: Bool = true,
                height: CGFloat = 28, act: @escaping () -> Void) -> CGRect {
        let small = height < 30, id = id ?? AnyHashable(title)
        let font = F.sf(small ? 12 : 13, 650), width = Text(title, font, .black).width, pad: CGFloat = small ? 24 : 36
        let r = CGRect(x: right - width - pad, y: mid - height / 2, width: width + pad, height: height)
        let shape = rounded(r, small ? 8.5 : 11), hover = enabled && hovered == id
        func name(_ ink: NSColor) { text(title, font, ink, x: r.midX, mid: r.midY, .center) }
        switch style {
        case .primary:
            let (top, bottom) = t.isDark ? (white(hover ? 1 : 0.97), rgb(hover ? 0xE2E4EA : 0xD3D6DD)) : (rgb(hover ? 0x3A3C42 : 0x2C2E33), rgb(0x16171B))
            ctx.layer(alpha: enabled ? 1 : 0.35) {
                ctx.fill(shape, bottom, shadow: black(t.isDark ? 0.4 : 0.18), blur: 10, dy: 3)
                ctx.fillVertical(shape, top, bottom)
                name(t.hex(0x16171B, 0xFFFFFF))
            }
        case .tinted:
            ctx.layer(alpha: enabled ? 1 : 0.4) {
                ctx.fill(shape, t.isDark ? white(hover ? 0.13 : 0.09) : rgb(hover ? 0xFAFAFC : 0xFFFFFF), shadow: t.isDark ? nil : black(0.08), blur: 2, dy: 1)
                ctx.innerStroke(shape, t.tint(0.08, 0.07), width: 0.5)
                name(t.ink)
            }
        case .plain:
            if hover { ctx.fill(shape, t.tint(0.07, 0.05)) }
            name(t.muted)
        }
        if enabled { hit(r, id, act) }
        return r
    }

    /// A card's surface, outlined in `edge` when it stands out, and lit from its corner in `wash`.
    func cardSurface(_ r: CGRect, _ fill: NSColor, wash: NSColor? = nil, edge: NSColor?) {
        ctx.fill(rounded(r, 16), fill)
        if let wash { ctx.fillRadial(in: rounded(r, 16), center: r.origin, radii: CGSize(width: 260, height: 140), color: wash, fadeAt: 0.8) }
        ctx.innerStroke(rounded(r, 16), edge ?? t.tint(0.08, 0.08), width: edge == nil ? 1 : 1.5)
    }

    /// A card's name over its status, beside a tile of `side` at its left.
    func cardText(_ title: String, _ status: String, _ color: NSColor, in r: CGRect, side: CGFloat = 40, lift: CGFloat = 10) {
        let left = r.minX + 16 + side + 14
        text(title, F.sf(14.5, 650), x: left, mid: r.midY - lift, kern: -0.1)
        dot(color, x: left + 3, mid: r.midY + 11)
        text(status, F.sf(12, 500), t.muted, x: left + 13, mid: r.midY + 11)
    }

    /// A provider choice: brand tile, name, a status line and a check. The whole card toggles.
    func providerCard(_ p: Provider, on: Bool, status: (text: String, good: Bool?), height: CGFloat, flip: @escaping () -> Void) {
        let r = CGRect(x: x, y: y, width: w, height: height), tone = t.providerTone(p), hover = hovered == AnyHashable(p), side = min(40, height - 24)
        // A tone signature, never a glow (redesign §2 rules 6 and 7).
        cardSurface(r, t.isDark ? white(hover ? 0.07 : 0.045) : rgb(hover ? 0xFAFAFC : 0xFFFFFF), edge: on ? tone.fade(t.isDark ? 0.75 : 0.6) : nil)
        tile(p, in: r.icon(16, side))
        cardText(p.toolName, status.text, status.good.map { $0 ? t.ok : t.amber } ?? t.muted2, in: r, side: side, lift: 9)
        let c = CGPoint(x: r.maxX - 26, y: r.midY)
        if on {
            ctx.fill(ellipse(CGRect(center: c, side: 22)), tone)
            ctx.stroke(line(CGPoint(x: c.x - 5, y: c.y + 0.5), CGPoint(x: c.x - 1.5, y: c.y + 4), CGPoint(x: c.x + 5.5, y: c.y - 4)), .white,
                       width: 2.2, cap: .round, join: .round)
        } else {
            ctx.stroke(ellipse(CGRect(center: c, side: 20.5)), t.tint(0.25, 0.2), width: 1.5)
        }
        hit(r, p, flip)
        y += height
    }

    /// An SF Symbol, tinted, drawn into the canvas.
    static func drawSymbol(_ name: String, in rect: CGRect, color: NSColor, weight: NSFont.Weight = .semibold, ctx: CGContext) {
        let config = NSImage.SymbolConfiguration(pointSize: rect.height, weight: weight).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        // Fit the symbol's own aspect inside the box.
        let s = image.size
        let k = min(rect.width / max(s.width, 1), rect.height / max(s.height, 1))
        let box = CGRect(x: rect.midX - s.width * k / 2, y: rect.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        image.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// What Headroom knows about a provider so far, as a status line (welcome and Settings).
@MainActor
enum ProviderStatusLine {
    enum State { case signedIn(plan: String?), fault(Fault) }

    static func text(_ p: Provider, state: State?, enabled: Bool) -> (text: String, good: Bool?) {
        switch state {
        // Antigravity doesn't say which Google AI plan it's on: the plan comes from Settings.
        case .signedIn(nil) where p == .gemini: return ("Signed in · choose your plan in Advanced", true)
        case .signedIn(let plan): return ("Signed in" + (plan.map { " · \($0)" } ?? ""), true)
        case .fault(.cliMissing): return ("Not found on this Mac", false)
        case .fault(.signedOut): return ("Found · signed out", false)
        case .fault(.apiKeyLogin) where p == .gemini: return ("Gemini API key · no plan limits", nil)
        case .fault(.enterprise), .fault(.apiKeyLogin): return ("No plan limits · cost only", nil)
        case .fault: return ("Found · will retry", nil)
        case nil: break
        }
        let dir = switch p {
        case .claude: ".claude"
        case .codex: ".codex"
        case .gemini: ".gemini/antigravity-cli"
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(dir)
        guard FileManager.default.fileExists(atPath: home.path) else { return ("Not set up yet · add it any time", nil) }
        return (enabled ? "Found · reading limits…" : "Found on this Mac", nil)
    }

    static func state(_ p: Provider, model: AppModel?) -> State? {
        let known = model?.faults[p]
        return known?.lastGood.map { .signedIn(plan: $0.plan?.pill) } ?? known?.fault.map(State.fault)
    }
}
