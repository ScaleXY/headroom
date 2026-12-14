import AppKit
import HeadroomArt
import HeadroomKit

extension GeminiPlan {
    /// The plan as the Settings segment names it.
    var shortTitle: String {
        switch self {
        case .free: "Free"
        case .plus: "Plus"
        case .pro: "Pro"
        case .ultra5x: "Ultra 5×"
        case .ultra20x: "Ultra 20×"
        }
    }
}

extension Provider {
    /// The tool a provider is read through, as the welcome and Settings name it.
    var toolName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Antigravity"
        }
    }
}

/// The real Claude, OpenAI and Gemini marks, read from `assets/brand/*.svg` (copied into the app's
/// Resources by `make app`). 24×24 viewBox.
@MainActor
enum BrandMark {
    /// Draws the mark filling `rect` (square) in `color`.
    static func draw(_ provider: Provider, in rect: CGRect, color: NSColor, ctx: CGContext) {
        var t = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 24, y: rect.width / 24)
        if let scaled = BrandPaths.path(named: provider.markName).copy(using: &t) { ctx.fill(scaled, color) }
    }

    /// The provider tile (spec §2 rule 1): the real mark in the provider's tone on a neutral
    /// Headroom tile. Dark: `#34363C`→`#232428` with a 0.5 pt white 12% inner stroke, a 1 pt white 10%
    /// top highlight and a small drop shadow. Light: `#FFFFFF`→`#F1F1F4` with a 0.5 pt black 8% stroke.
    static func drawTile(_ provider: Provider, in rect: CGRect, theme t: Theme, ctx: CGContext, shadow: Bool = true) {
        let k = rect.width / 26, r = rect.width * 0.3
        let shape = rounded(rect, r)
        let (top, bottom) = t.isDark ? (rgb(0x34363C), rgb(0x232428)) : (rgb(0xFFFFFF), rgb(0xF1F1F4))
        // 0 1px 3px rgba(0,0,0,.35 / .10), scaled from the 26 pt mockup tile.
        if shadow { ctx.fill(shape, bottom, shadow: black(t.isDark ? 0.35 : 0.10), blur: 3 * k, dy: k) }
        ctx.fillVertical(shape, top, bottom)
        ctx.topHighlight(rect, r, white(t.isDark ? 0.10 : 1))
        ctx.innerStroke(shape, t.tint(0.12, 0.08), width: 0.5)
        draw(provider, in: CGRect(center: CGPoint(x: rect.midX, y: rect.midY), side: rect.width * 0.58), color: t.providerTone(provider), ctx: ctx)
    }
}

/// The Headroom meter-H (`assets/icon.svg`), drawn natively so the glow survives at any size.
enum HeadroomMark {
    static let cellColors: [UInt32] = [0x4A8EFF, 0x7DB4FF, 0xECEDF1, 0xFFC248, 0xFF6982]

    /// Draws the full app-icon tile into `rect` (square). 64-unit geometry from the SVG.
    static func draw(in rect: CGRect, ctx: CGContext, dropShadow: Bool = true) {
        let s = rect.width / 64
        func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: rect.minX + x * s, y: rect.minY + y * s, width: w * s, height: h * s)
        }
        func cell(_ level: Int, x: CGFloat, _ w: CGFloat = 10) -> (level: Int, path: CGPath, color: NSColor) {
            (level, rounded(R(x, 51.8 - 6.2 - 8.7 * CGFloat(level), w, 6.2), 2.6 * s), rgb(cellColors[level]))
        }
        let bg = rounded(R(0, 0, 64, 64), 15 * s)
        if dropShadow { ctx.fill(bg, rgb(0x1A1C22), shadow: black(0.25), blur: 5 * s * 64 / 26, dy: 2 * s * 64 / 26) }
        ctx.fillLinear(bg, [rgb(0x2E313B), rgb(0x0E0F13)], from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY))
        ctx.stroke(rounded(R(0.5, 0.5, 63, 63), 14.5 * s), white(0.12), width: max(s, 0.5))

        // Two legs of five cells, the bottom three lit; one more pearl cell in the "now" row joins them.
        let legs = [16, 38].flatMap { x in (0..<5).map { cell($0, x: x) } }
        let lit = legs.filter { $0.level < 3 } + [cell(2, x: 27.5, 9)]
        // Glow: blurred copy of the lit cells at 55% (feGaussianBlur stdDeviation 1.8).
        ctx.layer(alpha: 0.55) {
            for c in lit { ctx.fill(c.path, c.color, shadow: c.color, blur: 1.8 * 2 * s) }
        }
        for c in lit { ctx.fill(c.path, c.color) }
        for c in legs where c.level >= 3 { ctx.fill(c.path, c.color.alpha(0.27)) }
    }
}
