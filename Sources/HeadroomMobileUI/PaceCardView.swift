import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// The Limits card, as the Mac's popover draws it, from the same `Presenter`: header, the 5-hour
/// banner, the reservoir (the limit in use: what's left and when it renews), a tile for every other limit,
/// the keys, one chart (that limit's window with its lane underneath), the verdict, callouts and details.
struct PaceCardView: View {
    var model: MobileModel
    var account: MergedAccount
    var full = false
    @Environment(\.palette) private var p

    var body: some View {
        let now = model.reader.now
        let card = Presenter(now: now, calendar: .current, locale: .current, policy: account.policy).paceCard(account.paceInput(now: now))
        VStack(alignment: .leading, spacing: 12) {
            header(card)
            if let fault = card.fault {
                Note(symbol: "exclamationmark.triangle.fill", color: p.rose, text: fault.message, detail: fault.detail)
            }
            if let banner = card.session { sessionBanner(banner) }
            if let hero = card.hero {
                ReservoirView(hero: hero, state: card.meter?.state ?? .onPace, filled: card.showsMeter, dim: card.meter?.opacity ?? 1)
            }
            if !card.siblings.isEmpty || card.gapNote != nil {
                VStack(alignment: .leading, spacing: 7) {
                    if !card.siblings.isEmpty { SiblingTiles(tiles: card.siblings, provider: account.provider) }
                    if let note = card.gapNote { Text(note).set(.caption, p.muted).padding(.leading, 3) }
                }
                .padding(.top, -4)
            }
            if card.showsGlide, let glide = card.glide {
                VStack(alignment: .leading, spacing: 8) {
                    if !card.keys.isEmpty { LimitsKeysRow(keys: card.keys) }
                    LimitsChartView(glide: glide, lane: card.lane, plotHeight: full ? 150 : 104)
                }
                .padding(.top, 2)
            }
            if let verdict = card.verdict {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verdict.primary).set(.subheadline.medium, p.ink).wraps()
                        Spacer(minLength: 0)
                        if !verdict.multiple.isEmpty {
                            Text(verdict.multiple).line(.system(size: 11, weight: .semibold, design: .monospaced), p.muted).fixedSize()
                        }
                    }
                    if full, !verdict.secondary.isEmpty { Text(verdict.secondary).set(.footnote, p.muted).wraps() }
                }
            }
            if let callout = card.callout {
                Note(symbol: callout.kind == .earlyReset ? "sparkles" : "exclamationmark.circle.fill",
                     color: callout.kind == .earlyReset ? p.azure : p.rose, text: callout.text, alignment: .center)
            }
            if full, !card.rows.isEmpty { VStack(spacing: 8) { Each(card.rows) { _, row in detail(row) } } }
        }
        .padding(16)
        .signatureCard(account.provider, state: card.meter?.state ?? card.verdict?.state)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken(card))
    }

    private func header(_ card: PaceCardModel) -> some View {
        let ago = card.freshness.text, source = account.deviceIDs.count > 1 ? "\(account.deviceIDs.count) Macs" : account.sourceDevice ?? "your Mac"
        let freshness = switch card.freshness.status {
        case .fresh: p.ok
        case .stale: p.stale
        case .error: p.rose
        }
        return HStack(spacing: 10) {
            BrandTile(account.provider, 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(account.email ?? account.provider.displayName).line(.subheadline.semibold, p.ink)
                    PlanPill(account.provider, card.plan)
                }
                HStack(spacing: 5) {
                    Dot(freshness, 6)
                    Text("Updated \(ago == "now" ? "just now" : "\(ago) ago") · \(source)" as String).line(.caption, p.muted)
                }
            }
            Spacer(minLength: 0)
            if let state = card.verdict?.state ?? card.meter?.state, let title = card.verdict?.title {
                // A long model name is on the reservoir already.
                StateChip(state, title.count > 20 ? state.title : title)
            }
        }
    }

    /// The compact session row's warning banner (when Settings on the Mac picked the single row).
    private func sessionBanner(_ banner: SessionBannerModel) -> some View {
        let t = p.tone(banner.level >= .rose ? .veryTight : .tight)
        return HStack(spacing: 10) {
            Ring(1 - banner.used, t, width: 3).square(26)
            VStack(alignment: .leading, spacing: 1) {
                Text(banner.title).set(.subheadline.semibold, t.text)
                Text(banner.subtitle).set(.caption, p.muted)
            }
            Spacer()
            Text(banner.countdown).set(.headline.digits, t.text)
        }
        .padding(12)
        .plate(14, t.text.opacity(0.10))
    }

    private func detail(_ row: DetailRowModel) -> some View {
        HStack(spacing: 10) {
            Group {
                switch row.icon {
                case .ring(let used, let level): Ring(1 - used, p.tone(level >= .amber ? .tight : .plenty), width: 2.5)
                case .hourglass(let highlight): Hourglass(highlight ? p.azure : p.muted, 13)
                case .coin(let provider): provider.mark.fill(p.providerTone(provider))
                }
            }
            .square(18)
            Text(row.label).set(.footnote, p.muted)
            Spacer()
            Text(row.value).set(.footnote.semibold.digits, row.highlight ? p.azure : p.ink)
            if let suffix = row.suffix { Text(suffix).set(.caption, p.muted2) }
        }
    }

    private func spoken(_ card: PaceCardModel) -> String {
        var parts = ["\(account.provider.displayName), \(account.label)"]
        if let plan = card.plan { parts.append(plan) }
        if let hero = card.hero { parts.append(hero.spoken) }
        parts += card.siblings.map { "\($0.name), \($0.percentLeft) percent left, " + ($0.lines.first ?? "") }
        if let v = card.verdict { parts.append(v.title + ". " + v.primary) }
        if let m = card.sessionModule { parts.append("5-hour session: \(m.title). \(m.forecast)") }
        if let f = card.fault { parts.append(f.message) }
        return parts.joined(separator: ". ")
    }
}

extension HeroModel {
    /// "62 percent left this week, renews in 4 days, Fri 6 AM".
    var spoken: String {
        "\(percentLeft) percent \(label)" + (renewIn.map { ", renews in \($0)" } ?? "") + (renewAt.map { ", \($0)" } ?? "")
    }
}
