import AppKit
import HeadroomKit

/// A CPU-drawn window surface with clickable regions: the welcome window and Settings share it,
/// so their segmented controls, switches and buttons look and behave the same.
///
/// Controls are laid out as they're drawn: each goes at `y` in the column `x`…`x + w` and moves `y` past itself.
@MainActor
class CanvasControlView: DrawnView, Painter, NSViewToolTipOwner {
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
    /// What the last draw had no room for, and where it's cut: the pointer gets the whole of it there.
    private(set) var cuts: [(rect: CGRect, text: String)] = []

    /// The draw in progress.
    private var drawing: CGContext?
    var ctx: CGContext { drawing! }
    private(set) var t = Theme.dark
    var x: CGFloat = 0, y: CGFloat = 0, w: CGFloat = 0
    /// The space below segments, and from the top of one switch row to the next.
    var segmentGap: CGFloat = 20, rowStep: CGFloat = 48

    override var trackingScope: NSTrackingArea.Options { .activeInKeyWindow }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Subclass hooks

    func drawContent() {}
    func perform(_ region: Region) { region.act() }

    override func render(_ ctx: CGContext) {
        regions.removeAll()
        cuts.removeAll()
        drawing = ctx
        t = theme
        drawContent()
        // Not kept: it holds the whole bitmap.
        drawing = nil
    }

    override func updateLayer() {
        super.updateLayer()
        removeAllToolTips()
        for cut in cuts { addToolTip(cut.rect, owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        cuts.first { $0.rect.contains(point) }?.text ?? ""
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
        let p = point(event), id = region(at: p)?.id
        hover(id)
        // Text fields keep their own I-beam.
        if id != nil { NSCursor.pointingHand.set() } else if !subviews.contains(where: { !$0.isHidden && $0.frame.contains(p) }) { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        hover(nil)
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let region = region(at: point(event)) else {
            window?.makeFirstResponder(self)
            window?.performDrag(with: event)
            return
        }
        perform(region)
        needsDisplay = true
    }

    // MARK: Text

    /// One line that ends before `right` (the column's edge, unless told otherwise), whatever it says. All of a page's own
    /// text goes through here or `block`, so none can run under a control or out of the page.
    func line(_ s: String, _ font: NSFont, _ color: NSColor? = nil, x: CGFloat, mid: CGFloat, to right: CGFloat? = nil, middle: Bool = false) {
        let room = (right ?? self.x + w) - x, color = color ?? t.ink
        if Text(s, font, color).width > room { cuts.append((CGRect(x, mid - 9, room, 18), s)) }
        draw(Text(s, font, color, fit: room, middle: middle), x: x, mid: mid)
    }

    /// Wrapped text of at most `lines`, from `top`, or centered on `mid`. Returns its height.
    @discardableResult
    func block(_ s: String, _ font: NSFont, _ color: NSColor, x: CGFloat, top: CGFloat = 0, mid: CGFloat? = nil, width: CGFloat, lineHeight: CGFloat,
               lines: Int) -> CGFloat {
        let block = TextBlock(s, font, color, width: width, lineHeight: lineHeight, lines: lines), top = mid.map { $0 - block.height / 2 } ?? top
        if TextBlock(s, font, color, width: width, lineHeight: lineHeight).height > block.height + 0.5 {
            cuts.append((CGRect(x, top, width, block.height), s))
        }
        draw(block, x: x, top: top)
        return block.height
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
        let r = CGRect(x, y, w, 30), font = F.sf(12, 600)
        dimmed(enabled ? nil : 0.4) {
            segmentTrack(r)
            let natural = options.map { Text(title($0), font, .black).width + 16 }
            let spare = max(0, (w - 4) - natural.reduce(0, +)) / CGFloat(options.count)
            var sx = r.minX + 2
            for (option, width) in zip(options, natural) {
                let seg = CGRect(sx, r.minY + 2, width + spare, r.height - 4), on = option == selected
                if on { raisedSegment(seg) } else if enabled, hovered == AnyHashable(option) { ctx.fill(rounded(seg, 8), white(t.isDark ? 0.04 : 0.5)) }
                text(title(option), font, t.ink.fade(on ? 1 : 0.55), x: seg.midX, mid: seg.midY, .center)
                if enabled { hit(seg, option) { pick(option) } }
                sx += seg.width
            }
        }
        y += r.height + (gap ?? segmentGap)
    }

    /// A title, a line of detail and a switch on the right, which both end well before; the whole row toggles.
    func toggle(_ title: String, _ detail: String, on: Bool, enabled: Bool = true, flip: @escaping () -> Void) {
        let r = CGRect(x, y, w, 40), zone = r.insetBy(dx: -8, dy: -2)
        dimmed(enabled ? nil : 0.4) {
            if enabled, hovered == AnyHashable(title) { ctx.fill(rounded(zone, 10), t.tint(0.035, 0.025)) }
            let end = drawSwitch(on: on, right: r.maxX, mid: r.midY) - 12
            line(title, F.sf(13, 600), x: x, mid: r.minY + 12, to: end)
            line(detail, F.sf(12), t.muted, x: x, mid: r.minY + 30, to: end)
        }
        if enabled { hit(zone, title, flip) }
        y += rowStep
    }

    /// Returns its left edge.
    @discardableResult
    func drawSwitch(on: Bool, right: CGFloat, mid: CGFloat) -> CGFloat {
        let rect = CGRect(right - 36, mid - 11, 36, 22), track = rounded(rect, 11)
        if on {
            let c = t.pacing(.plenty)
            ctx.glow(track, color: c.glow.fade(0.7), blur: 8, base: c.bottom)
            ctx.fillVertical(track, c.top, c.bottom)
        } else {
            ctx.box(rect, 11, t.tint(0.13, 0.11), stroke: t.tint(0.06, 0.04))
        }
        ctx.fill(oval(CGRect(on ? rect.maxX - 20 : rect.minX + 2, rect.minY + 2, 18, 18)), .white, shadow: black(0.3), blur: 3, dy: 1)
        return rect.minX
    }

    enum ButtonStyle { case primary, plain, tinted }

    /// A button right-aligned at `right`: primary (ink pill), plain (text) or tinted (soft pill). Returns its rect.
    /// A plain one has no edge to align until it's hovered, so its text ends at `right` and its hover fill goes past it.
    /// `id` is for a button whose title changes, or isn't the only one with it.
    @discardableResult
    func button(_ title: String, id: AnyHashable? = nil, right: CGFloat, mid: CGFloat, style: ButtonStyle = .tinted, enabled: Bool = true,
                height: CGFloat = 28, act: @escaping () -> Void) -> CGRect {
        let small = height < 30, id = id ?? AnyHashable(title)
        let font = F.sf(small ? 12 : 13, 650), width = Text(title, font, .black).width, pad: CGFloat = small ? style == .plain ? 16 : 24 : 36
        let r = CGRect(right - width - (style == .plain ? pad / 2 : pad), mid - height / 2, width + pad, height), radius: CGFloat = small ? 8.5 : 11
        let shape = rounded(r, radius), hover = enabled && hovered == id
        func name(_ ink: NSColor) { text(title, font, ink, x: r.midX, mid: r.midY, .center) }
        switch style {
        case .primary:
            let (top, bottom) = t.isDark ? (white(hover ? 1 : 0.97), rgb(hover ? 0xE2E4EA : 0xD3D6DD))
                : (rgb(hover ? 0x3A3C42 : 0x2C2E33), rgb(0x16171B))
            ctx.layer(alpha: enabled ? 1 : 0.35) {
                ctx.fill(shape, bottom, shadow: black(t.isDark ? 0.4 : 0.18), blur: 10, dy: 3)
                ctx.fillVertical(shape, top, bottom)
                name(t.hex(0x16171B, 0xFFFFFF))
            }
        case .tinted:
            ctx.layer(alpha: enabled ? 1 : 0.4) {
                ctx.box(r, radius, t.isDark ? white(hover ? 0.13 : 0.09) : rgb(hover ? 0xFAFAFC : 0xFFFFFF), stroke: t.tint(0.08, 0.07),
                        shadow: t.isDark ? nil : black(0.08), blur: 2, dy: 1)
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

    /// A card's name over its status, beside a tile of `side` at its left and up to `right`: the first of `statuses` that
    /// fits on a line, else the first on two.
    func cardText(_ title: String, _ statuses: [String], _ color: NSColor, in r: CGRect, to right: CGFloat, side: CGFloat = 40, lift: CGFloat = 10) {
        let left = r.minX + 16 + side + 14, font = F.sf(12, 500), room = right - left - 13
        let short = statuses.first { Text($0, font, .black).width <= room }, up: CGFloat = short == nil ? 7 : 0
        text(title, F.sf(14.5, 650), x: left, mid: r.midY - lift - up, kern: -0.1, fit: right - left)
        dot(color, x: left + 3, mid: r.midY + 11 - up)
        if let short {
            text(short, font, t.muted, x: left + 13, mid: r.midY + 11)
        } else {
            block(statuses[0], font, t.muted, x: left + 13, top: r.midY + 11 - up - 7.5, width: room, lineHeight: 15, lines: 2)
        }
    }

    /// A provider choice: brand tile, name, a status line and a check. The whole card toggles.
    func providerCard(_ p: Provider, on: Bool, status: (text: String, good: Bool?), height: CGFloat, flip: @escaping () -> Void) {
        let r = CGRect(x, y, w, height), tone = t.providerTone(p), hover = hovered == AnyHashable(p), side = min(40, height - 24)
        // A tone signature, never a glow (redesign §2 rules 6 and 7).
        cardSurface(r, t.isDark ? white(hover ? 0.07 : 0.045) : rgb(hover ? 0xFAFAFC : 0xFFFFFF), edge: on ? tone.fade(t.isDark ? 0.75 : 0.6) : nil)
        tile(p, in: r.icon(16, side))
        cardText(p.toolName, [status.text], status.good.map { $0 ? t.ok : t.amber } ?? t.muted2, in: r, to: r.maxX - 26 - 11 - 12, side: side, lift: 9)
        let c = CGPoint(x: r.maxX - 26, y: r.midY)
        if on {
            ctx.fill(circle(c, 11), tone)
            ctx.stroke(polyline([(c.x - 5, c.y + 0.5), (c.x - 1.5, c.y + 4), (c.x + 5.5, c.y - 4)]), .white, width: 2.2, cap: .round, join: .round)
        } else {
            ctx.stroke(circle(c, 10.25), t.tint(0.25, 0.2), width: 1.5)
        }
        hit(r, p, flip)
        y += height
    }
}

/// What Headroom knows about a provider so far, as a status line (welcome and Settings).
@MainActor
enum ProviderStatusLine {
    static func text(_ p: Provider, _ facts: AppFacts, enabled: Bool) -> (text: String, good: Bool?) {
        if let reading = facts.readings[p] {
            // Antigravity doesn't say which Google AI plan it's on: the plan comes from Settings.
            if p == .gemini, reading.plan == nil { return ("Signed in · set your plan in Advanced", true) }
            return ("Signed in" + (reading.plan.map { " · \($0.pill)" } ?? ""), true)
        }
        switch facts.faults[p] {
        case .cliMissing: return ("Not found on this Mac", false)
        case .signedOut: return ("Found · signed out", false)
        case .apiKeyLogin where p == .gemini: return ("Gemini API key · no plan limits", nil)
        case .enterprise, .apiKeyLogin: return ("No plan limits · cost only", nil)
        case .some: return ("Found · will retry", nil)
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
}
