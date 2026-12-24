import Foundation
import HeadroomKit

/// Normalises what every Mac posted into one view per provider account.
///
/// Account facts (limits, resets, plan) are the same on every Mac that reads an account, so the
/// freshest reading wins. History is the union of what each Mac sampled. Activity comes from each
/// Mac's own logs, so it adds up. Writers never coordinate; all of this happens here.
public struct AccountReader: Sendable {
    public var now: Date
    /// A reading this old (and no Mac signed in) makes an account inactive.
    public static let inactiveAfter: TimeInterval = 7 * 86400
    /// Macs heard from within this window decide whether an account's fault shows.
    public static let recentWindow: TimeInterval = 30 * 60

    public init(now: Date) { self.now = now }

    public func read(_ records: SyncRecords) -> SyncSnapshot {
        let live = Self.collapse(records.live), activity = Self.collapse(records.activity)
        let devices = Self.heard(Self.collapse(records.devices), live, activity)
        let deviceByID = Dictionary(uniqueKeysWithValues: devices.map { ($0.deviceID, $0) })

        // Every account-scoped record by provider account.
        var groups: [String: SyncRecords] = [:]
        func group<P>(_ list: [Envelope<P>], _ path: WritableKeyPath<SyncRecords, [Envelope<P>]>) {
            for e in list { if let id = e.accountID { groups[id, default: SyncRecords()][keyPath: path].append(e) } }
        }
        group(live, \.live)
        group(Self.collapse(records.archives), \.archives)
        group(activity, \.activity)
        var accounts = groups.compactMap { merge(id: $0, $1, devices: deviceByID) }
        Self.label(&accounts)
        accounts.sort { a, b in
            if a.isActive != b.isActive { return a.isActive }
            if a.provider != b.provider { return a.provider < b.provider }
            return a.updatedAt > b.updatedAt
        }

        let infos = devices.map { d -> DeviceInfo in
            let mine = accounts.filter { $0.deviceIDs.contains(d.deviceID) }
            let current = Set(d.payload.currentAccounts.map { $0.key + ":" + $0.value })
            let faults = live.filter { $0.deviceID == d.deviceID }.compactMap { e in e.accountID.flatMap { id in e.payload.fault.map { (id, $0) } } }
            return DeviceInfo(id: d.deviceID, name: d.payload.name, model: d.payload.model, appVersion: d.payload.appVersion,
                              lastSeenAt: d.lastSeenAt, state: d.payload.state, enabledProviders: d.payload.enabledProviders,
                              accounts: mine.map(\.id).sorted { current.contains($0) && !current.contains($1) },
                              faults: Dictionary(faults, uniquingKeysWith: { $1 }))
        }.sorted { $0.lastSeenAt > $1.lastSeenAt }

        return SyncSnapshot(accounts: accounts, devices: infos, unreadable: records.unreadable, tooNew: records.tooNew,
                            lastHeard: devices.map(\.lastSeenAt).max(), runs: RunMerge.digests(devices, now: now, activity: activity))
    }

    // MARK: One account

    private func merge(id: String, _ g: SyncRecords, devices: [String: DeviceEnvelope]) -> MergedAccount? {
        let live = g.live
        let owner = live.first.map { ($0.provider, $0.accountKey) } ?? g.archives.first.map { ($0.provider, $0.accountKey) }
            ?? g.activity.first.map { ($0.provider, $0.accountKey) }
        guard case let (provider?, accountKey)? = owner else { return nil }
        // The freshest reading wins; without one, the newest word.
        let chosen = live.max {
            ($0.payload.reading?.fetchedAt ?? .distantPast, $0.updatedAt) < ($1.payload.reading?.fetchedAt ?? .distantPast, $1.updatedAt)
        }
        let device = chosen.flatMap { devices[$0.deviceID] }?.payload
        var history = Self.mergeHistory(live, chosen: chosen, g.archives.map(\.payload))
        let rolled = chosen?.payload.reading.map { Self.rollOver($0, history: &history, now: now) }

        let signedIn = devices.values.filter { $0.payload.currentAccounts[provider.rawValue] == accountKey }
        // A Mac with nothing new to say about an account leaves its record alone, so its heartbeat
        // vouches for the accounts it's signed in to.
        let heardAt = Dictionary(signedIn.map { ($0.deviceID, $0.lastSeenAt) }, uniquingKeysWith: max)
        // A fault shows on the account only when every Mac heard from lately has one (or nothing read).
        let recent = live.filter { now.timeIntervalSince(max($0.updatedAt, heardAt[$0.deviceID] ?? .distantPast)) <= Self.recentWindow }
        let faulty = rolled == nil ? live : recent.allSatisfy { $0.payload.fault != nil } ? recent : []
        let readAt = rolled?.reading.fetchedAt ?? .distantPast
        let macs = Set(live.map(\.deviceID) + g.archives.map(\.deviceID) + g.activity.map(\.deviceID))
        // Every Mac that reported it has since turned the provider off (one that doesn't say hasn't).
        let turnedOff = !live.isEmpty && live.allSatisfy { e in
            devices[e.deviceID].map { !$0.payload.enabledProviders.isEmpty && !$0.payload.enabledProviders.contains(provider) } ?? false
        }

        return MergedAccount(
            id: id, provider: provider, accountKey: accountKey, email: Self.newest(live, \.email), label: "", shortLabel: "",
            deviceIDs: macs.sorted { (devices[$0]?.lastSeenAt ?? .distantPast) > (devices[$1]?.lastSeenAt ?? .distantPast) },
            sourceDevice: chosen.map { _ in device?.name ?? "Mac" }, reading: rolled?.reading, projected: rolled?.projected ?? false,
            history: history, activity: Self.mergeActivity(g.activity), fault: Self.newest(faulty, \.fault),
            deviceFaults: Dictionary(live.compactMap { e in e.payload.fault.map { (e.deviceID, $0) } }, uniquingKeysWith: { $1 }),
            smoothedState: chosen?.payload.shownState, smoothedStates: chosen?.payload.shownStates ?? [:], policy: device?.policy ?? .standard,
            planMonthlyOverride: device?.planPriceOverrides[provider.rawValue], outage: device?.outages[provider.rawValue],
            isActive: !signedIn.isEmpty || (!turnedOff && now.timeIntervalSince(readAt) < Self.inactiveAfter),
            updatedAt: ([readAt] + (live.isEmpty ? g.activity.map(\.updatedAt) : live.map(\.updatedAt)) + g.archives.map(\.updatedAt)).max() ?? .distantPast,
            heardAt: heardAt.values.max() ?? live.map(\.updatedAt).max())
    }

    /// Each Mac, last seen when it last wrote anything: its own record moves only every ten minutes
    /// or so, a reading at most a minute after it changes. One asleep or quit stays as it said.
    private static func heard(_ devices: [DeviceEnvelope], _ live: [Envelope<AccountLivePayload>],
                              _ activity: [Envelope<ActivityDayPayload>]) -> [DeviceEnvelope] {
        let wrote = Dictionary(live.map { ($0.deviceID, $0.updatedAt) } + activity.map { ($0.deviceID, $0.updatedAt) }, uniquingKeysWith: max)
        return devices.map { d in
            var d = d
            if d.payload.state == .awake, let at = wrote[d.deviceID] { d.lastSeenAt = max(d.lastSeenAt, at) }
            return d
        }
    }

    /// The last thing any Mac said about `field`.
    private static func newest<T>(_ live: [Envelope<AccountLivePayload>], _ field: (AccountLivePayload) -> T?) -> T? {
        live.filter { field($0.payload) != nil }.max { $0.updatedAt < $1.updatedAt }.flatMap { field($0.payload) }
    }

    // MARK: History

    /// The chosen Mac's history, with every other Mac's samples for the same windows folded in.
    private static func mergeHistory(_ live: [Envelope<AccountLivePayload>], chosen: Envelope<AccountLivePayload>?,
                                     _ archives: [AccountArchivePayload]) -> AccountHistory {
        var h = AccountHistory()
        h.weeks = mergeWeeks(archives.map(\.weeks))
        h.sessions = mergeSessions(archives.map(\.sessions))
        guard let base = chosen?.payload else { return h }
        let others = live.filter { $0.deviceID != chosen?.deviceID }.map(\.payload)
        func same(_ a: WindowPayload, _ b: WindowPayload?, within slack: Double) -> WindowPayload? {
            b.flatMap { abs($0.resetsAt.timeIntervalSince(a.resetsAt)) <= slack ? $0 : nil }
        }
        func joined(_ w: WindowPayload, _ theirs: [WindowPayload?], within slack: Double) -> WindowHistory {
            var all = w.history
            for o in theirs { if let o = same(w, o, within: slack) { all.samples = mergeSamples(all.samples, o.series.samples) } }
            return all
        }
        for w in base.windows { h.windows[w.id] = joined(w, others.map { $0.windows.first { $0.id == w.id } }, within: 3600) }
        h.session = base.session.map { joined($0, others.map(\.session), within: 600) }
        (h.headlineID, h.earlyResetAt, h.planThisWindow) = (base.headlineID, base.earlyResetAt, base.planThisWindow)
        // Each Mac only counts the limit hits it saw: the most any of them saw is a lower bound.
        let week = base.windows.first { $0.id == base.headlineID }
        let sameWeek = others.filter { o in week.flatMap { w in same(w, o.windows.first { $0.id == w.id }, within: 3600) } != nil }
        h.sessionHitsThisWindow = sameWeek.map(\.sessionHitsThisWindow).reduce(base.sessionHitsThisWindow, max)
        return h
    }

    /// Union of two sample series, oldest first, dropping near-duplicates and thinning like `WindowHistory.append`.
    static func mergeSamples(_ a: [UsageSample], _ b: [UsageSample]) -> [UsageSample] {
        guard !b.isEmpty else { return a }
        guard !a.isEmpty else { return b }
        var out: [UsageSample] = []
        for s in (a + b).sorted(by: { $0.time < $1.time }) {
            if let last = out.last, s.time.timeIntervalSince(last.time) < 60, abs(s.used - last.used) < 0.0005 { continue }
            out.append(s)
        }
        while out.count > HistoryStore.maxSamples {
            let half = out.count / 2
            out = out[..<half].enumerated().filter { $0.offset % 2 == 0 }.map(\.element) + out[half...]
        }
        return out
    }

    /// Finished sessions from every Mac, matched by reset time.
    static func mergeSessions(_ lists: [[SessionRecord]]) -> [SessionRecord] {
        fold(lists, by: \.resetsAt, within: 600, keep: HistoryStore.maxSessions) { m, s in
            m.peakUsed = max(m.peakUsed, s.peakUsed)
            m.hitLimitAt = [m.hitLimitAt, s.hitLimitAt].compactMap { $0 }.min()
            m.samples = mergeSamples(m.samples, s.samples)
        }
    }

    /// Finished weeks from every Mac, matched by scheduled end.
    static func mergeWeeks(_ lists: [[WeekRecord]]) -> [WeekRecord] {
        fold(lists, by: \.scheduledEnd, within: 3600, keep: HistoryStore.maxWeeks) { m, w in
            m.finalUsed = max(m.finalUsed, w.finalUsed)
            m.ranOutAt = [m.ranOutAt, w.ranOutAt].compactMap { $0 }.min()
            m.earlyReset = m.earlyReset || w.earlyReset
            m.sessionHits = max(m.sessionHits, w.sessionHits)
            m.plan = m.plan ?? w.plan
            let samples = mergeSamples(m.samples, w.samples), limit = HistoryStore.weekSampleLimit
            let stride = Double(samples.count) / Double(limit)
            m.samples = samples.count <= limit + 1 ? samples
                : (0..<limit).map { samples[min(samples.count - 1, Int(Double($0) * stride))] } + [samples[samples.count - 1]]
        }
    }

    /// Records from every Mac in time order, one that falls `within` seconds of another merged into it.
    private static func fold<T>(_ lists: [[T]], by time: KeyPath<T, Date>, within slack: Double, keep: Int, merge: (inout T, T) -> Void) -> [T] {
        var out: [T] = []
        for x in lists.joined().sorted(by: { $0[keyPath: time] < $1[keyPath: time] }) {
            let near = out.lastIndex { abs($0[keyPath: time].timeIntervalSince(x[keyPath: time])) <= slack }
            if let near { merge(&out[near], x) } else { out.append(x) }
        }
        return Array(out.suffix(keep))
    }

    // MARK: Activity

    /// Activity summed across Macs. Two Macs that read the same logs (a synced `~/.claude`) post
    /// identical days; once a busy day gives them away, their identical days count once.
    static func mergeActivity(_ days: [Envelope<ActivityDayPayload>]) -> [ActivitySlot] {
        var sums: [String: ActivitySlot] = [:]
        for s in distinctActivityDays(days).flatMap(\.payload.slots) {
            let key = String(s.slot) + "|" + s.model
            guard var m = sums[key] else { sums[key] = s; continue }
            m.tokens += s.tokens
            m.micros += s.micros
            m.unpricedTokens += s.unpricedTokens
            m.classMicros = zip(m.classMicros + [0, 0, 0, 0], s.classMicros + [0, 0, 0, 0]).prefix(4).map { $0 + $1 }
            sums[key] = m
        }
        return sums.values.sorted { ($0.slot, $0.model) < ($1.slot, $1.model) }
    }

    /// The distinct days of one provider account, keeping the local Mac's copy when it has one.
    static func distinctActivityDays(_ days: [Envelope<ActivityDayPayload>], preferring deviceID: String? = nil) -> [Envelope<ActivityDayPayload>] {
        typealias Day = Envelope<ActivityDayPayload>
        func same(_ a: Day, _ b: Day) -> Bool { a.payload.day == b.payload.day && a.deviceID != b.deviceID && a.payload.slots == b.payload.slots }
        let busy = days.filter { $0.payload.slots.count { $0.tokens.total > 0 } >= 8 }
        let mirrors = Set(busy.flatMap { a in days.filter { same(a, $0) }.map { [a.deviceID, $0.deviceID] } })
        let ordered = days.sorted { ($0.deviceID == deviceID ? 0 : 1, $0.deviceID) < ($1.deviceID == deviceID ? 0 : 1, $1.deviceID) }
        return ordered.reduce(into: []) { kept, d in
            if !kept.contains(where: { same($0, d) && mirrors.contains([$0.deviceID, d.deviceID]) }) { kept.append(d) }
        }
    }

    // MARK: Time

    /// Long windows whose reset has passed (with no reading since) start afresh, by the clock.
    /// The 5-hour session needs nothing: `SessionForecast` already treats a passed reset as idle.
    static func rollOver(_ reading: LimitReading, history: inout AccountHistory, now: Date) -> (reading: LimitReading, projected: Bool) {
        var r = reading
        var projected = false
        for i in r.windows.indices where r.windows[i].kind != .session {
            guard let resetsAt = r.windows[i].resetsAt, resetsAt.addingTimeInterval(120) < now else { continue }
            let length = r.windows[i].effectiveDuration
            // Whole windows since, in one step: a payload could claim any length and any date.
            let next = resetsAt.addingTimeInterval(((now.timeIntervalSince(resetsAt) / length).rounded(.down) + 1) * length)
            r.windows[i].used = 0
            r.windows[i].resetsAt = next
            history.windows[r.windows[i].id] = WindowHistory(id: r.windows[i].id, resetsAt: next, duration: length)
            // As `HistoryStore.record` does when the week rolls: its 5-hour hits and early reset were the old week's.
            if r.windows[i].id == reading.headline?.id { history.sessionHitsThisWindow = 0; history.earlyResetAt = nil }
            projected = true
        }
        return (r, projected)
    }

    // MARK: Labels

    /// Emails where known; otherwise provider and plan, numbered when two would read the same.
    static func label(_ accounts: inout [MergedAccount]) {
        let order = accounts.indices.sorted { accounts[$0].updatedAt < accounts[$1].updatedAt }
        var used: [String: Int] = [:]
        for i in order {
            let a = accounts[i], base = a.provider.displayName + ((a.reading?.plan).map { " · " + $0.pill } ?? "")
            if a.email == nil { used[base, default: 0] += 1 }
            let n = used[base] ?? 0
            accounts[i].label = a.email ?? (n > 1 ? base + " · \(n)" : base)
        }
        for i in accounts.indices {
            let a = accounts[i], name = a.provider.displayName
            let alone = accounts.count { $0.isActive && $0.provider == a.provider } <= 1
            accounts[i].shortLabel = alone ? name : a.email?.split(separator: "@").first.map { "\(name) · \($0)" } ?? a.label
        }
    }

    // MARK: Duplicates

    /// One record per natural key: the newest, in case a writer hasn't deduped yet.
    static func collapse<P>(_ items: [Envelope<P>]) -> [Envelope<P>] {
        var newest: [String: Envelope<P>] = [:]
        for e in items where (newest[e.key]?.updatedAt ?? .distantPast) <= e.updatedAt { newest[e.key] = e }
        return Array(newest.values)
    }
}
