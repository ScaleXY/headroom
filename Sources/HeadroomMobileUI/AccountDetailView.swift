import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// One account in full: the whole Limits card, the Burn-o-meter, the Macs reporting it, its past
/// weeks, and the session Live Activity.
struct AccountDetailView: View {
    var model: MobileModel
    var accountID: String
    @Environment(\.palette) private var p

    var body: some View {
        if let account = model.reader.snapshot.account(accountID) {
            // This account's entry in the widget feed (burn rates, charts).
            let provider = model.reader.feed.account(account.id)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PaceCardView(model: model, account: account, full: true)
                    if let setTracking = model.setTracking, let session = provider?.session, !session.isIdle {
                        let on = model.tracking.contains(account.id)
                        Button { setTracking(account.id, !on) } label: {
                            Label(on ? "Stop Tracking This Session" : "Track This Session on the Lock Screen",
                                  systemImage: on ? "stop.circle" : "livephoto").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    if let provider { burn(provider) }
                    MacsPanel(model: model, account: account)
                    PastWeeks(accounts: [account], now: model.reader.now, spacing: 10) { $0.provider.displayName }
                    Toggle("Hide from Limits", isOn: model.prefs.hides(account.id)).padding(14).plate(16, p.cardSolid)
                }
                .readableColumn()
            }
            .background(p.pageBackground)
            .navigationTitle(account.provider.displayName)
        } else {
            ContentUnavailableView("Account not found", systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text("It may have been removed from iCloud by its Mac."))
        }
    }

    /// The Burn-o-meter: twin dials for the 5-hour session and the week.
    private func burn(_ provider: WidgetProvider) -> some View {
        let readings = [provider.session.map { BurnReading($0) }, provider.week.map { BurnReading($0, forecast: false) }].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Burn-o-meter").set(.headline, p.ink)
            HStack(spacing: 12) {
                Each(readings) { _, r in
                    VStack(spacing: 6) {
                        SpeedDial(ratio: r.burn.ratio, average: r.burn.averageRatio, value: ComplicationView.ratioText(r.burn.ratio), caption: r.label)
                            .frame(height: 120)
                        Text(Copy(now: model.reader.now).burn(r).text).set(.caption.medium, p.muted).multilineTextAlignment(.center).lineLimit(2)
                    }
                    .fullWidth(.center)
                }
            }
        }
        .panel(p)
    }
}

// MARK: - Past weeks

/// Accounts' finished weeks beside the one running, as the Activity tab draws them on the Mac: the
/// heading, a card each and the legend; nothing until an account has a week to show. (Recent 5-hour
/// sessions moved to the Limits card's lane; their count is a chip here.)
struct PastWeeks: View {
    var accounts: [MergedAccount], now: Date, spacing: CGFloat = 14
    var title: (MergedAccount) -> String
    @Environment(\.palette) private var p

    var body: some View {
        let weeks = accounts.map { ($0, model($0)) }.filter { !$0.1.collecting }
        if !weeks.isEmpty {
            VStack(alignment: .leading, spacing: spacing) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Past weeks").set(.headline, p.ink)
                    Spacer()
                    Text("used by each renewal").set(.caption.medium, p.muted)
                }
                .padding(.horizontal, 3)
                Each(weeks) { _, week in PastWeeksCard(model: week.1, title: title(week.0)) }
                legend
            }
        }
    }

    /// The last seven days' 5-hour sessions are counted when the account has a 5-hour limit.
    private func model(_ account: MergedAccount) -> PastWeeksModel {
        let input = account.paceInput(now: now), history = account.history
        return HistoryPresenter.pastWeeks(input, records: Array(history.weeks.suffix(7)), sessionHitsThisWindow: history.sessionHitsThisWindow,
                                          earlyResetAt: history.earlyResetAt,
                                          sessions: input.reading?.session != nil ? history.recentSessions(now: now) : nil, now: now)
    }

    /// ‖ hit 5-hour limit · ✦ early reset · ran out (hours early) · projected.
    private var legend: some View {
        FlowRow(spacing: 12, lineSpacing: 6) {
            key("hit 5-hour limit") { PauseMark(color: p.ink(0.5)) }
            key("early reset") { Sparkle(size: 9) }
            key("ran out (hours early)") { RoundedRectangle(cornerRadius: 2).fill(p.rose).frame(width: 12, height: 6) }
            key("projected") { RoundedRectangle(cornerRadius: 1.8).stroke(p.ink(0.4), 0.8, dash: [2, 1.5]).frame(width: 12, height: 6) }
        }
        .font(.caption.medium)
        .foregroundStyle(p.ink(0.5))
        .padding(.horizontal, 3)
    }

    private func key(_ text: String, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: 5) {
            mark()
            Text(text)
        }
    }
}

/// One account's renewal weeks (redesign §5): each a column of 8 meter cells, lit for the share
/// used in the provider's tone; a week that ran out is rose with how early above it; this week is
/// dimmer with a dashed outline, its projection outlined above it.
private struct PastWeeksCard: View {
    var model: PastWeeksModel, title: String
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                BrandTile(model.provider, 20)
                Text(title).line(14, .semibold, p.ink).layoutPriority(1)
                Spacer(minLength: 6)
                HStack(spacing: 5) { Each(model.chips) { _, c in chip(c.color, c.text) } }.fixedSize()
            }
            HStack(alignment: .bottom, spacing: 8) {
                Each(model.weeks) { i, week in
                    WeekCells(column: week, provider: model.provider)
                    if let change = model.planChange, change.after == i { planDivider(change.pill) }
                }
            }
        }
        .padding(14)
        .signatureCard(model.provider)
    }

    private func chip(_ dot: PastWeeksModel.ChipDot, _ text: String) -> some View {
        let color = switch dot {
        case .rose: p.rose
        case .azure: p.azure
        case .spark: Color.spark
        case .amber: p.amber
        case .muted: p.ink(0.4)
        }
        return HStack(spacing: 5) {
            if dot == .spark { Sparkle(size: 7) } else { Circle().fill(color).square(5) }
            Text(text).line(.caption2.semibold.digits, p.ink)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .plate(Capsule(), p.chipFill)
    }

    /// The line between weeks where the plan changed, with the new plan's pill.
    private func planDivider(_ pill: String) -> some View {
        LinearGradient([p.ink(0.4, 0.3), p.ink(0.04)]).frame(width: 1, height: 84)
            .overlay(alignment: .topLeading) {
                Text(pill.uppercased()).tracking(0.6).set(8.5, .bold, p.ink(0.6)).fixedSize().offset(x: 4)
            }
            .padding(.bottom, 15)
    }
}

/// One week's column: the label above (NOW, or −31H when it ran out), the cells, the markers under it.
private struct WeekCells: View {
    var column: WeekColumn, provider: Provider
    @Environment(\.palette) private var p

    var body: some View {
        let early = column.isCurrent ? nil : column.ranOutHoursEarly, ranOut = column.used >= 1 || column.ranOutHoursEarly != nil
        let lit = ranOut ? 8 : cells(column.used), projected = max(lit, cells(column.projected ?? column.used))
        let litColor = ranOut ? p.rose : p.providerTone(provider, column.isCurrent ? ProviderTone.pastWeekCurrent : ProviderTone.pastWeek)
        VStack(spacing: 5) {
            Text(column.isCurrent ? "NOW" : early.map { "−\($0)H" } ?? " ").tracking(0.5).set(9, .bold, early == nil ? p.muted : p.rose)
            VStack(spacing: 2) {
                ForEach((0..<8).reversed(), id: \.self) { c in
                    let cell = RoundedRectangle(cornerRadius: 2)
                    ZStack {
                        cell.fill(c < lit ? litColor : p.ink(0.06))
                        if column.isCurrent, c < projected { cell.inset(by: 0.4).stroke(p.ink(c < lit ? 0.6 : 0.32), 0.8, dash: [2, 1.5]) }
                    }
                    .frame(height: 6)
                }
            }
            HStack(spacing: 2) {
                if column.sessionHits > 0 {
                    PauseMark(color: p.muted)
                    if column.sessionHits > 1 { Text("\(column.sessionHits)").set(9, .semibold, p.muted) }
                }
                if column.earlyResets > 0 { Sparkle(size: 8) }
            }
            .frame(height: 10)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(column.caption)
    }

    /// Lit cells for a share used: rounded, at least one for any real use.
    private func cells(_ used: Double) -> Int { max(Int((used.unit * 8).rounded()), used >= 0.03 ? 1 : 0) }
}

/// ‖: a week with sessions that hit the 5-hour limit.
private struct PauseMark: View {
    var color: Color
    var body: some View {
        HStack(spacing: 1.6) { ForEach(0..<2) { _ in RoundedRectangle(cornerRadius: 0.8).fill(color).frame(width: 2.4, height: 8) } }
    }
}

/// ✦: an early reset.
private struct Sparkle: View {
    var size: CGFloat
    var body: some View { Image(systemName: "sparkle").font(.system(size: size, weight: .bold)).foregroundStyle(Color.spark) }
}
