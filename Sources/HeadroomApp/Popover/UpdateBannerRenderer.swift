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
}

extension Canvas {
    func updateBanner(_ state: AppUpdater.State) {
        let r = CGRect(x, y, w, UpdateBannerRenderer.height), accent = t.pacing(.plenty), icon = r.icon(12, 34), x = icon.maxX + 12
        y += UpdateBannerRenderer.space
        guard let ctx, let version = state.version else { return }
        CardChrome.draw(r, provider: nil, theme: t, ctx: ctx, radius: 18)
        // A blue wash from the icon side, like the provider orbs.
        ctx.fillRadial(in: rounded(r, 18), center: CGPoint(x: r.minX, y: r.midY), radii: CGSize(width: 220, height: 90),
                       color: accent.bottom.fade(t.isDark ? 0.22 : 0.12), fadeAt: 0.85)
        ctx.innerStroke(rounded(r, 18), accent.bottom.fade(t.isDark ? 0.45 : 0.3))
        ctx.glow(rounded(icon, 10), color: accent.glow.fade(0.8), blur: 10, base: accent.bottom)
        ctx.fillVertical(rounded(icon, 10), accent.top, accent.bottom)
        ctx.topLight(rounded(icon, 10), icon, white(0.4))
        symbol("arrow.down", .white, in: icon.insetBy(dx: 9.5, dy: 9), weight: .bold)

        func copy(_ title: String, _ detail: String) {
            text(title, F.sf(13, 650), x: x, mid: r.midY - 8, kern: -0.1)
            text(detail, F.sf(11.5, 500), t.muted, x: x, mid: r.midY + 10)
        }
        /// Unknown progress (installing) fills the track; the copy says what's happening.
        func progress(_ p: Double?) {
            let track = CGRect(x, r.maxY - 9, r.maxX - 16 - x, 3)
            ctx.fill(rounded(track, 1.5), t.meterTrack)
            ctx.fillVertical(rounded(track.part(width: max(3, track.width * (p ?? 1))), 1.5), accent.top, accent.bottom)
        }
        func offer(_ label: String) {
            // Later: a small close glyph in the corner.
            let close = CGRect(r.maxX - 23, r.minY + 8, 15, 15)
            symbol("xmark", t.muted, in: close.insetBy(dx: 3.5, dy: 3.5), weight: .bold)
            out?.add(close.insetBy(dx: -5, dy: -5), tooltip: "Remind me later", action: .dismissUpdate)
            // A compact ink pill, the popover's version of Settings' primary button.
            let label = Text(label, F.sf(12, 650), .white), pill = CGRect(r.maxX - 32 - label.width - 24, r.midY - 13, label.width + 24, 26)
            ctx.fill(rounded(pill, 13), accent.bottom, shadow: accent.glow.fade(0.6), blur: 8, dy: 2)
            ctx.fillVertical(rounded(pill, 13), accent.top, accent.bottom)
            draw(label, x: pill.midX, mid: pill.midY, align: .center)
            out?.add(pill, action: .update)
        }
        switch state {
        case .downloading(_, let p):
            copy("Downloading \(version)", (p.map { "\(Int(($0 * 100).rounded()))% · " } ?? "") + "Headroom reopens when done")
            progress(p)
        case .installing:
            copy("Installing \(version)", "Headroom reopens on its own.")
            progress(nil)
        case .ready:
            copy("Restart to update", "Version \(version) is ready")
            offer("Restart")
        default:
            copy("Update available", "Version \(version)")
            offer("Update")
        }
    }
}
