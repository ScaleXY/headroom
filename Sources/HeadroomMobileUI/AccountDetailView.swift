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
            Screen(title: account.provider.displayName, model: model, empty: nil) {
                Column(16) {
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
                    macs(account)
                    p.pastWeeks([account], now: model.reader.now, spacing: 10) { $0.provider.displayName }
                    Toggle("Hide from Limits", isOn: model.prefs.hides(account.id)).padding(14).plate(16, p.cardSolid)
                }
            }
        } else {
            ContentUnavailableView("Account not found", systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text("It may have been removed from iCloud by its Mac."))
        }
    }

    /// The Macs that report this account, and what each one last said.
    private func macs(_ account: MergedAccount) -> some View {
        Column(10) {
            Text(account.deviceIDs.count == 1 ? "From your Mac" : "From \(account.deviceIDs.count) Macs").set(.headline, p.ink)
            ForEach(account.deviceIDs, id: \.self) { id in
                if let d = model.reader.snapshot.device(id) {
                    let fault = account.deviceFaults[id]?.message(for: account.provider, lastGood: nil)
                    HStack(spacing: 10) {
                        Image(systemName: d.symbol).frame(width: 24).foregroundStyle(p.muted)
                        p.titled(d.name, .subheadline.medium, fault ?? d.status(now: model.reader.now), fault == nil ? nil : p.rose, gap: 1)
                    }
                }
            }
        }
        .fullWidth()
        .panel(p)
    }

    /// The Burn-o-meter: twin dials for the 5-hour session and the week.
    private func burn(_ provider: WidgetProvider) -> some View {
        let readings = [provider.session.map { BurnReading($0) }, provider.week.map { BurnReading($0, forecast: false) }].compactMap { $0 }
        return Column(10) {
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

@MainActor
extension Palette {
    /// Accounts' finished weeks beside the one running, as the Activity tab draws them on the Mac: the
    /// heading, a card each and the legend; nothing until an account has a week to show. (Recent 5-hour
    /// sessions moved to the Limits card's lane; their count is a chip here.)
    @ViewBuilder
    func pastWeeks(_ accounts: [MergedAccount], now: Date, spacing: CGFloat = 14, title: @escaping (MergedAccount) -> String) -> some View {
        let weeks = accounts.map { ($0, weeks($0, now: now)) }.filter { !$0.1.collecting }
        if !weeks.isEmpty {
            Column(spacing) {
                Line {
                    Text("Past weeks").set(.headline, ink)
                    Spacer()
                    Text("used by each renewal").set(.caption.medium, muted)
                }
                .padding(.horizontal, 3)
                Each(weeks) { _, week in card(week.1, title: title(week.0)) }
                legend
            }
        }
    }

    /// The last seven days' 5-hour sessions are counted when the account has a 5-hour limit.
    private func weeks(_ account: MergedAccount, now: Date) -> PastWeeksModel {
        let input = account.paceInput(now: now), history = account.history
        return HistoryPresenter.pastWeeks(input, records: Array(history.weeks.suffix(7)), sessionHitsThisWindow: history.sessionHitsThisWindow,
                                          earlyResetAt: history.earlyResetAt,
                                          sessions: input.reading?.session != nil ? history.recentSessions(now: now) : nil, now: now)
    }

    /// ‖ hit 5-hour limit · ✦ early reset · ran out (hours early) · projected.
    private var legend: some View {
        FlowRow(spacing: 12, lineSpacing: 6) {
            key("hit 5-hour limit") { pause(ink(0.5)) }
            key("early reset") { sparkle(9) }
            key("ran out (hours early)") { RoundedRectangle(cornerRadius: 2).fill(rose).frame(width: 12, height: 6) }
            key("projected") { RoundedRectangle(cornerRadius: 1.8).stroke(ink(0.4), 0.8, dash: [2, 1.5]).frame(width: 12, height: 6) }
        }
        .font(.caption.medium)
        .foregroundStyle(ink(0.5))
        .padding(.horizontal, 3)
    }

    private func key(_ text: String, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: 5) {
            mark()
            Text(text)
        }
        .fixedSize()
    }

    /// One account's renewal weeks (redesign §5): each a column of 8 meter cells, lit for the share
    /// used in the provider's tone; a week that ran out is rose with how early above it; this week is
    /// dimmer with a dashed outline, its projection outlined above it.
    private func card(_ model: PastWeeksModel, title: String) -> some View {
        Column(12) {
            HStack(spacing: 8) {
                tile(model.provider, 20)
                Text(title).line(14, .semibold, ink).layoutPriority(1)
                Spacer(minLength: 6)
                HStack(spacing: 5) { Each(model.chips) { _, c in chip(c.color, c.text) } }.fixedSize()
            }
            HStack(alignment: .bottom, spacing: 8) {
                Each(model.weeks) { i, week in
                    column(week, model.provider)
                    if let change = model.planChange, change.after == i {
                        // The line between weeks where the plan changed, with the new plan's pill.
                        LinearGradient([ink(0.4, 0.3), ink(0.04)]).frame(width: 1, height: 84)
                            .overlay(alignment: .topLeading) {
                                Text(change.pill.uppercased()).tracking(0.6).set(8.5, .bold, ink(0.6)).fixedSize().offset(x: 4)
                            }
                            .padding(.bottom, 15)
                    }
                }
            }
        }
        .padding(14)
        .signatureCard(self, model.provider)
    }

    private func chip(_ dot: PastWeeksModel.ChipDot, _ text: String) -> some View {
        let color = switch dot {
        case .rose: rose
        case .azure: azure
        case .spark: Color.spark
        case .amber: amber
        case .muted: ink(0.4)
        }
        return HStack(spacing: 5) {
            if dot == .spark { sparkle(7) } else { Circle().fill(color).square(5) }
            Text(text).line(.caption2.semibold.digits, ink)
        }
        .inset(7, 4)
        .plate(Capsule(), chipFill)
    }

    /// One week: the label above (NOW, or −31H when it ran out), the cells, the markers under them.
    private func column(_ week: WeekColumn, _ provider: Provider) -> some View {
        // Lit cells for a share used: rounded, at least one for any real use.
        func cells(_ used: Double) -> Int { max(Int((used.unit * 8).rounded()), used >= 0.03 ? 1 : 0) }
        let early = week.isCurrent ? nil : week.ranOutHoursEarly, ranOut = week.used >= 1 || week.ranOutHoursEarly != nil
        let lit = ranOut ? 8 : cells(week.used), projected = max(lit, cells(week.projected ?? week.used))
        let litColor = ranOut ? rose : providerTone(provider, week.isCurrent ? ProviderTone.pastWeekCurrent : ProviderTone.pastWeek)
        return VStack(spacing: 5) {
            Text(week.isCurrent ? "NOW" : early.map { "−\($0)H" } ?? " ").tracking(0.5).set(9, .bold, early == nil ? muted : rose)
            VStack(spacing: 2) {
                ForEach((0..<8).reversed(), id: \.self) { c in
                    let cell = RoundedRectangle(cornerRadius: 2)
                    ZStack {
                        cell.fill(c < lit ? litColor : ink(0.06))
                        if week.isCurrent, c < projected { cell.inset(by: 0.4).stroke(ink(c < lit ? 0.6 : 0.32), 0.8, dash: [2, 1.5]) }
                    }
                    .frame(height: 6)
                }
            }
            HStack(spacing: 2) {
                if week.sessionHits > 0 {
                    pause(muted)
                    if week.sessionHits > 1 { Text("\(week.sessionHits)").set(9, .semibold, muted) }
                }
                if week.earlyResets > 0 { sparkle(8) }
            }
            .frame(height: 10)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(week.caption)
    }

    /// ‖: a week with sessions that hit the 5-hour limit.
    private func pause(_ color: Color) -> some View {
        HStack(spacing: 1.6) { ForEach(0..<2) { _ in RoundedRectangle(cornerRadius: 0.8).fill(color).frame(width: 2.4, height: 8) } }
    }

    /// ✦: an early reset.
    private func sparkle(_ size: CGFloat) -> some View {
        Icon("sparkle", .fixed(size, .bold), Color.spark)
    }
}
