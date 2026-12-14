import AppKit
import HeadroomCore
import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// What each Settings section changes, drawn with the live renderers.
extension Stage {
    func draw(_ section: SettingsView.Section, updater: AppUpdater, runsPage: SettingsView.RunsPage) {
        draw {
            switch section {
            case .general: providers()
            case .menuBar: menuBar()
            case .card: card()
            case .session: session()
            case .notifications: notifications()
            case .sync: phone()
            case .advanced: terminal()
            case .updates: update(updater.state)
            case .runs where !settings.taskTracking: quiet("list.bullet.indent", "Run tracking is off", "No transcripts are read for runs.")
            case .runs where runsPage == .layout: runLayout()
            case .runs: runs()
            }
        }
    }

    /// The inside width of the popover.
    private var width: CGFloat { PopoverChrome.width - PopoverChrome.pad * 2 }
    private var runScale: CGFloat { min((rect.width - 36) / width, 1) }

    /// Draws something of `size` centered between `top` and `bottom`, scaled down to fit.
    private func fitted(_ size: CGSize, top: CGFloat, bottom: CGFloat, _ body: () -> Void) {
        let room = CGSize(width: rect.width - 36, height: rect.height - top - bottom)
        let k = min(room.width / size.width, room.height / size.height, 1)
        scaled(k, x: rect.midX - size.width * k / 2, y: rect.minY + top + max(0, (room.height - size.height * k) / 2), body)
    }

    private var claudeCard: PaceCardModel {
        var input = Demo.claudeMockup(now: Demo.now)
        input.weekCostMicros = nil
        return Presenter(now: Demo.now, policy: settings.policy, options: settings.presentation).paceCard(input)
    }

    /// A Claude card with the chosen meters and graphs.
    private func card() {
        let model = claudeCard
        let size = CGSize(width: width, height: PaceCardRenderer.draw(model, origin: .zero, width: width, theme: t, ctx: nil))
        fitted(size, top: 44, bottom: 52) { PaceCardRenderer.draw(model, origin: .zero, width: width, theme: t, ctx: ctx) }
        caption("LIVE PREVIEW", rect.maxY - 30)
    }

    /// The popover as it looks with an update waiting: header, banner, and the card under it.
    private func update(_ live: AppUpdater.State) {
        let state = live.offersUpdate ? live : .available(nextVersion), card = claudeCard
        let popover = PopoverPage.Popover(theme: t) { y, ctx in
            let banner = CGRect(x: PopoverChrome.pad, y: y, width: width, height: UpdateBannerRenderer.height)
            if let ctx { UpdateBannerRenderer.draw(state, rect: banner, theme: t, ctx: ctx, out: nil) }
            return UpdateBannerRenderer.space
                + PaceCardRenderer.draw(card, origin: CGPoint(x: PopoverChrome.pad, y: y + UpdateBannerRenderer.space), width: width, theme: t, ctx: ctx)
        }
        fitted(popover.size, top: 40, bottom: 64) {
            ctx.fill(rounded(CGRect(origin: .zero, size: popover.size), PopoverChrome.radius), t.windowFill, shadow: black(t.isDark ? 0.5 : 0.2), blur: 28, dy: 10)
            popover.draw(ctx)
        }
        caption("IN THE POPOVER", rect.maxY - 44, line: "One click, and Headroom is back in seconds.", at: rect.maxY - 25)
    }

    /// A plausible next version for the preview: this one with its last number bumped.
    private var nextVersion: String {
        var parts = (AppUpdater.currentVersion ?? "0.1.0").prefix { $0 != "-" }.split(separator: ".").compactMap { Int($0) }
        guard let last = parts.popLast() else { return "0.2.0" }
        return (parts + [last + 1]).map(String.init).joined(separator: ".")
    }

    /// Nothing to preview, and why.
    private func quiet(_ symbol: String, _ title: String, _ line: String) {
        let c = CGPoint(x: rect.midX, y: rect.midY - 20)
        CanvasControlView.drawSymbol(symbol, in: CGRect(center: c, side: 44), color: t.muted, weight: .regular, ctx: ctx)
        ctx.text(title, F.sf(15, 650), t.ink, x: c.x, mid: c.y + 44, .center)
        ctx.text(line, F.sf(12, 500), t.muted, x: c.x, mid: c.y + 66, .center)
    }

    /// The alerts that are on, as macOS would stack them, and how many of them that is.
    private func alerts(_ samples: [(on: Bool, title: String, body: String)], from top: CGFloat, count: String) {
        let on = samples.filter(\.on)
        var y = top
        for alert in on where y < rect.maxY - 120 { y += notification(alert.title, alert.body, y: y) + 10 }
        caption("\(on.count) OF \(samples.count) \(count)", rect.maxY - 30)
    }

    private func notifications() {
        guard NotificationKind.allCases.contains(where: settings.notifies) else { return quiet("bell.slash", "All quiet", "Headroom won't send any alerts.") }
        alerts([
            (settings.notifies(.sessionWarning), "Claude: 5-hour session 84% used", "16% left · resets 10:48 AM. At this rate it runs out around 10:41 AM."),
            (settings.notifies(.sessionLimit), "Claude: 5-hour limit reached", "Back at 10:48 AM, in 48m."),
            (settings.notifies(.sessionReset), "Claude: 5-hour session is back", "A fresh session is ready. The full allowance is available again."),
            (settings.notifies(.weeklyTight), "Codex: getting tight this week", "Runs out Thursday 11:31 PM at today's rate."),
            (settings.notifies(.creditsExpiring), "Codex: a reset credit lapses soon", "It expires Thu 6:00 AM. Headroom never redeems one for you."),
        ], from: rect.minY + 48, count: "ON")
    }

    /// A run's page as the Runs tab draws it (in the chosen style), and the run alerts that are on.
    private func runs() {
        let top = rect.minY + 44
        alerts([
            (settings.taskNotifies(.needsInput), RunWords.alertNeedsInput("Database upgrade"), "May I drop the unused audit table? Nothing has read it since March."),
            (settings.taskNotifies(.stopped), RunWords.alertTurnEnded("Contacts import", after: "24m"), "3 of 5 tasks done."),
            (settings.taskNotifies(.criticalFailed), RunWords.alertCriticalFailed("Ship the 2.3 release"), "Sign and notarize"),
            (settings.taskNotifies(.stale), RunWords.alertQuiet("Billing jobs"), "No agent activity for \(TaskAlerts.span(settings.runQuietAfter))."),
            (settings.taskNotifies(.finished), RunWords.alertFinished("Speed up image uploads"), "4 tasks done."),
        ], from: top + runPage(Demo.inputRun(now: Demo.now), top: top, ctx) * runScale + 16, count: "ALERTS ON")
    }

    /// A run's page in the chosen style, as wide as the stage allows. Returns its height at full size.
    @discardableResult
    private func runPage(_ run: TaskRun, top: CGFloat, _ ctx: CGContext?) -> CGFloat {
        let card = RunsPresenter(now: Demo.now).card(run)
        var height: CGFloat = 0
        scaled(runScale, x: rect.midX - width * runScale / 2, y: top) {
            height = RunPageRenderer.draw(card, style: settings.runPageStyle, origin: .zero, width: width, theme: t, ctx: ctx)
        }
        return height
    }

    /// Runs › Layout: a run's page in the chosen style, in a popover-sized frame, so a change shows
    /// the moment it's picked.
    private func runLayout() {
        let run = Demo.timelineRun(now: Demo.now), top = rect.minY + 44
        let height = min(runPage(run, top: top, nil) * runScale + 16, rect.maxY - 18 - top)
        caption("RUN PAGE · \(settings.runPageStyle.title.uppercased())", top - 12)
        let frame = CGRect(x: rect.midX - width * runScale / 2 - 8, y: top, width: width * runScale + 16, height: height), shape = rounded(frame, 14)
        ctx.fill(shape, t.windowFill, shadow: black(t.isDark ? 0.45 : 0.16), blur: 18, dy: 6)
        ctx.clipped(to: shape) {
            PopoverChrome.drawWindow(frame, theme: t, ctx: ctx)
            runPage(run, top: top + 8, ctx)
        }
    }

    /// An iPhone Lock Screen with the complications and the session Live Activity, drawn by the
    /// same SwiftUI views the iPhone uses, from the mockup readings.
    private func phone() {
        let screen = CGSize(width: 300, height: 640)
        guard let image = lockScreen(size: screen) else { return }
        let k = min((rect.width - 60) / screen.width, (rect.height - 34 - 76) / screen.height)
        let phone = CGRect(x: rect.midX - screen.width * k / 2, y: rect.minY + 34, width: screen.width * k, height: screen.height * k)
        let bezel = rounded(phone.insetBy(dx: -7 * k, dy: -7 * k), 50 * k)
        ctx.fill(bezel, rgb(0x0B0B0D), shadow: black(t.isDark ? 0.55 : 0.25), blur: 30, dy: 12)
        ctx.innerStroke(bezel, white(0.14), width: 1)
        ctx.clipped(to: rounded(phone, 44 * k)) { ctx.drawUpright(image, in: phone) }
        ctx.fill(rounded(CGRect(x: phone.midX - 46 * k, y: phone.minY + 11 * k, width: 92 * k, height: 27 * k), 13.5 * k), rgb(0x000000))
        caption("ON YOUR IPHONE", rect.maxY - 44, line: "Complications, widgets and a Live Activity.", at: rect.maxY - 25)
    }

    private static var lockScreenCache: CGImage?

    /// The Lock Screen at 2×, from the mockup readings (drawn once).
    private func lockScreen(size: CGSize) -> CGImage? {
        if let image = Self.lockScreenCache { return image }
        let feed = PopoverPage.demoFeed
        let renderer = ImageRenderer(content: LockScreenPreview(feed: feed, now: Demo.now).frame(width: size.width, height: size.height)
            .environment(\.calendar, Display.calendar).environment(\.timeZone, Display.calendar.timeZone).environment(\.locale, Display.locale))
        renderer.scale = 2
        Self.lockScreenCache = renderer.cgImage
        return Self.lockScreenCache
    }

    /// `headroom` in a Terminal window: what the command line tool prints.
    private func terminal() {
        let win = CGRect(x: rect.minX + 16, y: rect.minY + 64, width: rect.width - 32, height: 236), shape = rounded(win, 12)
        ctx.fill(shape, rgb(0x16171C, 0.97), shadow: black(t.isDark ? 0.5 : 0.22), blur: 22, dy: 8)
        ctx.innerStroke(shape, white(0.10), width: 0.5)
        ctx.trafficLights(at: CGPoint(x: win.minX + 12, y: win.minY + 11), side: 10, pitch: 16)
        ctx.text("zsh", F.sf(11, 600), white(0.45), x: win.midX, mid: win.minY + 16, .center)
        ctx.fill(CGRect(x: win.minX, y: win.minY + 31, width: win.width, height: 0.5), white(0.08))

        let mono = F.mono(10.5, 500), bold = F.mono(10.5, 700), ink = white(0.88), dim = white(0.45)
        let plenty = Theme.dark.pacing(.plenty), tight = Theme.dark.pacing(.tight)
        var y = win.minY + 50
        func line(_ parts: (String, NSFont, NSColor)..., lit: Int = 0, _ cell: NSColor? = nil) {
            var x = win.minX + 14
            for (i, part) in parts.enumerated() {
                let text = Text(part.0, part.1, part.2)
                text.draw(x: x, capCenter: y, in: ctx)
                x += text.width
                guard i == 0, let cell else { continue }
                for c in 0..<5 { ctx.fill(rounded(CGRect(x: x + CGFloat(c) * 9, y: y - 4.5, width: 7.5, height: 9), 2), c < lit ? cell : white(0.12)) }
                x += 5 * 9 + 6
            }
            y += 18
        }
        line(("$ ", mono, dim), ("headroom", bold, ink))
        y += 4
        line(("Claude ", bold, ink), ("82% · renews in 20h", mono, ink), lit: 4, plenty.bottom)
        line(("  ↳ ", mono, dim), ("plenty", mono, plenty.text), (" · spend it before it renews", mono, dim))
        line(("  ↳ ", mono, dim), ("⚠ 5-hour session 16% left", mono, tight.text))
        line(("Codex  ", bold, ink), ("59% · renews in 4d", mono, ink), lit: 3, tight.bottom)
        line(("  ↳ ", mono, dim), ("tight", mono, tight.text), (" · runs out Thu 11:31 PM", mono, dim))
        y += 8
        line(("$ ", mono, dim), ("headroom wait", bold, ink))
        line(("Waiting for Claude · back 10:48 AM", mono, dim))
        line(("$ ", mono, dim), ("▍", mono, ink))
        caption("THE HEADROOM COMMAND", win.maxY + 34, line: "Your week in Terminal, prompts and tmux.", at: win.maxY + 54)
    }
}

extension CGContext {
    /// A window's close, minimize and zoom buttons.
    func trafficLights(at p: CGPoint, side: CGFloat, pitch: CGFloat, rim: NSColor = .clear) {
        for (i, color) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            let dot = ellipse(CGRect(x: p.x + CGFloat(i) * pitch, y: p.y, width: side, height: side))
            fill(dot, rgb(UInt32(color)))
            stroke(dot, rim, width: 0.5)
        }
    }
}
