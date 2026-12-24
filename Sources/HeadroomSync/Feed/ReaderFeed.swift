import Foundation
import HeadroomKit

/// The widget feed an iPhone, iPad or Watch writes for its widgets and complications: the Mac's
/// `Presenter.widget`, run over merged accounts, plus what only the phone's widgets draw.
@MainActor
public enum ReaderFeed {
    public static func build(_ snapshot: SyncSnapshot, now: Date, calendar: Calendar = .current) -> WidgetFeed {
        let today = calendar.startOfDay(for: now)
        let week = (0...168).map { now.addingTimeInterval(Double($0 - 168) * 3600) }
        let days = (0...30).compactMap { calendar.date(byAdding: .day, value: $0 - 29, to: today) }
        let providers = snapshot.accounts.map { a -> WidgetProvider in
            let presenter = Presenter(now: now, calendar: calendar, policy: a.policy)
            let hourly = a.bins(edges: presenter.hourEdges)
            var p = presenter.widget(a.paceInput(now: now), hours: hourly, outage: a.outage)
            (p.account, p.email, p.shortLabel, p.sourceDevice, p.isActive) = (a.id, a.email, a.shortLabel, a.sourceDevice, a.isActive)
            p.heardAt = a.heardAt
            p.hourlyCostUSD = hourly.map(\.dollars.hundredths)
            p.hourly7d = a.bins(edges: week).map(\.tokens)
            p.add(a.history, days: zip(days, a.bins(edges: days)).map { ($0, $1) }, models: topModels(a, since: now.addingTimeInterval(-7 * 86400), now: now), now: now)
            p.planWeeklyUSD = (a.planMonthlyOverride ?? a.reading?.plan?.monthlyPriceUSD).map { ($0 * 12 / 52).hundredths }
            return p
        }
        // Widgets call a feed stale when the Macs have gone quiet, not when this device last wrote.
        return WidgetFeed(generatedAt: snapshot.lastHeard ?? now, providers: providers)
    }

    static func topModels(_ a: MergedAccount, since: Date, now: Date) -> [(name: String, total: HourTotal)] {
        let lo = ActivitySlot.slot(for: since), hi = ActivitySlot.slot(for: now)
        var byModel: [String: (tokens: Int64, micros: Int64)] = [:]
        for s in a.activity where s.slot >= lo && s.slot <= hi {
            byModel[s.model, default: (0, 0)].tokens += s.tokens.total
            byModel[s.model, default: (0, 0)].micros += s.micros
        }
        return byModel.sorted { $0.value.tokens > $1.value.tokens }.prefix(3).map {
            ($0.key, HourTotal(tokens: $0.value.tokens, dollars: (Double($0.value.micros) / 10_000).rounded() / 100))
        }
    }
}
