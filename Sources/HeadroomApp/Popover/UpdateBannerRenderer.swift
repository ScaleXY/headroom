import AppKit
import HeadroomKit

/// The update banner under the popover header: what's new, one button, and a quiet way to put it off.
/// While it downloads and installs, the button gives way to progress.
@MainActor
enum UpdateBannerRenderer {
    static let height: CGFloat = 58
    /// Space the banner takes in the popover, gap included.
    static let space: CGFloat = height + 10

    static func shows(_ updater: AppUpdater?) -> Bool {
        guard let updater, let version = updater.state.version else { return false }
        switch updater.state {
        case .downloading, .installing: return true
        default: return updater.snoozed != version
        }
    }

    static func draw(_ state: AppUpdater.State, rect r: CGRect, theme t: Theme, ctx: CGContext, out: RenderOutput?) {
        guard let version = state.version else { return }
        let accent = t.pacing(.plenty)
        CardChrome.draw(r, provider: nil, theme: t, ctx: ctx, radius: 18)
        let shape = rounded(r, 18)
        // A blue wash from the icon side, like the provider orbs.
        ctx.fillRadial(in: shape, center: CGPoint(x: r.minX, y: r.midY), radii: CGSize(width: 220, height: 90),
                       color: accent.bottom.fade(t.isDark ? 0.22 : 0.12), fadeAt: 0.85)
        ctx.innerStroke(shape, accent.bottom.fade(t.isDark ? 0.45 : 0.3), width: 1)

        let icon = CGRect(x: r.minX + 12, y: r.midY - 17, width: 34, height: 34)
        let iconShape = rounded(icon, 10)
        ctx.glow(iconShape, color: accent.glow.fade(0.8), blur: 10, base: accent.bottom)
        ctx.fillVertical(iconShape, accent.top, accent.bottom)
        ctx.topLight(iconShape, icon, white(0.4))
        CanvasControlView.drawSymbol("arrow.down", in: icon.insetBy(dx: 9.5, dy: 9), color: .white, weight: .bold, ctx: ctx)

        let (title, detail) = copy(state, version: version)
        let tx = icon.maxX + 12
        Text(title, F.sf(13, 650), t.ink, kern: -0.1).draw(x: tx, capCenter: r.midY - 8, in: ctx)
        Text(detail, F.sf(11.5, 500), t.muted).draw(x: tx, capCenter: r.midY + 10, in: ctx)
        /// Unknown progress (installing) fills the track; the copy says what's happening.
        func progress(_ p: Double?) {
            let track = CGRect(x: tx, y: r.maxY - 9, width: r.maxX - 16 - tx, height: 3)
            ctx.fill(rounded(track, 1.5), t.meterTrack)
            ctx.fillVertical(rounded(CGRect(x: track.minX, y: track.minY, width: max(3, track.width * (p ?? 1)), height: track.height), 1.5),
                accent.top, accent.bottom)
        }
        switch state {
        case .available, .ready:
            // Later: a small close glyph in the corner.
            let close = CGRect(x: r.maxX - 23, y: r.minY + 8, width: 15, height: 15)
            CanvasControlView.drawSymbol("xmark", in: close.insetBy(dx: 3.5, dy: 3.5), color: t.muted, weight: .bold, ctx: ctx)
            out?.add(close.insetBy(dx: -5, dy: -5), tooltip: "Remind me later", action: .dismissUpdate)
            // A compact ink pill, the popover's version of Settings' primary button.
            let label = Text({ if case .ready = state { "Restart" } else { "Update" } }(), F.sf(12, 650), .white)
            let pill = CGRect(x: r.maxX - 32 - label.width - 24, y: r.midY - 13, width: label.width + 24, height: 26)
            ctx.fill(rounded(pill, 13), accent.bottom, shadow: accent.glow.fade(0.6), blur: 8, dy: -2)
            ctx.fillVertical(rounded(pill, 13), accent.top, accent.bottom)
            label.draw(x: pill.midX, capCenter: pill.midY, align: .center, in: ctx)
            out?.add(pill, action: .update)
        case .downloading(_, let p): progress(p)
        case .installing: progress(nil)
        default: break
        }
    }

    static func copy(_ state: AppUpdater.State, version v: String) -> (String, String) {
        switch state {
        case .ready: ("Restart to update", "Version \(v) is ready")
        case .downloading(_, let p): ("Downloading \(v)", p.map { "\(Int(($0 * 100).rounded()))% · Headroom reopens when done" } ?? "Headroom reopens when done")
        case .installing: ("Installing \(v)", "Headroom reopens on its own.")
        default: ("Update available", "Version \(v)")
        }
    }
}
