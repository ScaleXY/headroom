import Foundation
import HeadroomKit

/// Every Mac's runs in one list for the Runs section, each labelled with its Mac's name.
public enum RunMerge {
    /// Live runs on Macs still heard from, most pressing first; then live runs on Macs gone
    /// quiet ("Mac last seen 2h ago"); then finished runs, newest first. Anything not updated in
    /// the last day drops out, as it does on the Mac. Finished runs are priced from `activity`,
    /// what each Mac's own models have cost per token lately.
    public static func digests(_ devices: [DeviceEnvelope], now: Date, activity: [Envelope<ActivityDayPayload>] = []) -> [RunDigest] {
        var out: [RunDigest] = []
        for d in devices {
            guard let runs = d.payload.runs else { continue }
            // A Mac not heard from lately (or asleep, or quit) can't vouch for its live runs.
            let quiet = d.payload.state != .awake || now.timeIntervalSince(d.lastSeenAt) > AccountReader.recentWindow
            // Worked out once, and only for a Mac with a receipt to price.
            lazy var rates = RunCost.rates(activity, deviceID: d.deviceID, now: now)
            for r in runs where now.timeIntervalSince(r.updatedAt) < RunSummaryBuilder.finishedWindow {
                var digest = r.digest(deviceID: d.deviceID, mac: d.payload.name, lastSeen: quiet ? d.lastSeenAt : nil, activeAt: d.payload.activeAt)
                if let models = digest.receipt?.tokensByModel, !models.isEmpty { digest.cost = RunCost.dollars(models, rates: rates) }
                out.append(digest)
            }
        }
        func group(_ d: RunDigest) -> Int { d.state.isTerminal ? 2 : d.lastSeen == nil ? 0 : 1 }
        return out.sorted { a, b in
            if group(a) != group(b) { return group(a) < group(b) }
            if group(a) == 2 { return (a.updatedAt, b.id) > (b.updatedAt, a.id) }
            return (a.attention, b.updatedAt, a.id) < (b.attention, a.updatedAt, b.id)
        }
    }
}

/// What a run's tokens cost. A run syncs tokens by model, not by kind (input, cache, output), so
/// each model is priced at what it actually cost per token on that Mac over the last week; a model
/// with no recent activity falls back to its list rates at a typical agent mix.
public enum RunCost {
    /// Micro-dollars per token by model, from one Mac's activity over the last `days`.
    public static func rates(_ activity: [Envelope<ActivityDayPayload>], deviceID: String, now: Date, days: Int = 7) -> [String: Double] {
        let since = Int((now.timeIntervalSince1970 / 86400).rounded(.down)) - days
        var spent: [String: (micros: Int64, tokens: Int64)] = [:]
        for e in activity where e.deviceID == deviceID && e.payload.day >= since {
            for s in e.payload.slots where s.tokens.total > s.unpricedTokens && s.micros > 0 {
                // Two spellings of one model are one model: summed, not whichever came last.
                let model = ModelID.normalize(s.model), sum = spent[model] ?? (0, 0)
                spent[model] = (sum.micros + s.micros, sum.tokens + s.tokens.total - s.unpricedTokens)
            }
        }
        return spent.mapValues { Double($0.micros) / Double($0.tokens) }
    }

    /// Dollars for `tokens`; nil when no model could be priced.
    public static func dollars(_ tokens: [String: Int64], rates: [String: Double], engine: PricingEngine = engine) -> Double? {
        let micros = tokens.compactMap { model, count -> Double? in
            guard count > 0 else { return nil }
            if let rate = rates[ModelID.normalize(model)] { return rate * Double(count) }
            return engine.isPriced(model: model) ? Double(engine.price(tokens: mix(count), model: model).micros) : nil
        }
        return micros.isEmpty ? nil : micros.reduce(0, +) / 1_000_000
    }

    /// Bundled rates, loaded once.
    public static let engine = PricingEngine(table: .load(overrideURL: nil))

    /// How an agent's tokens usually split: mostly cache reads.
    static func mix(_ n: Int64) -> TokenCounts {
        let d = Double(n)
        return TokenCounts(newInput: Int64(d * 0.02), cacheWrite5m: Int64(d * 0.06), cacheRead: Int64(d * 0.89), output: Int64(d * 0.03))
    }
}

/// What a phone has already said about runs, so each needs-input episode, each stop and each
/// finish gets at most one notification however often syncs arrive. Kept between launches.
public struct RunAlertLedger: Codable, Sendable, Hashable {
    public enum Kind: String, Sendable { case needsInput, finished, stopped }

    /// One notification to post, now or (`deliverAt`) once its Mac's user has been away a while.
    public struct Alert: Sendable, Hashable {
        public var kind: Kind
        public var run: RunDigest
        public var deliverAt: Date?
    }

    /// The alerts due now or later, and the runs whose held alert should be withdrawn: answered
    /// before it went out.
    public struct Decision: Sendable, Hashable {
        public var due: [Alert] = []
        public var withdraw: [String] = []
        /// Runs that no longer ask what an alert may have said they do: clear it if it's still showing.
        public var answered: [String] = []
    }

    /// Off until the first look: runs already waiting or finished then were there before this
    /// device was paying attention, and never alert.
    @Lenient public var primed = false
    /// Runs in a needs-input episode that's been handled. Leaving the state ends the episode.
    @Lenient public var waiting: Set<String> = []
    /// Finished runs already handled, and when they last alerted (forgotten after two days).
    @Lenient public var finished: [String: Date] = [:]
    /// Runs in a stopped-with-work-left episode that's been handled.
    @Lenient public var stopped: Set<String> = []
    /// Finished runs that came back to life: their next finish may alert again.
    @Lenient public var reopened: Set<String> = []
    /// Needs-input alerts held while you were at the Mac, and when they go out.
    @Lenient public var held: [String: Date] = [:]
    /// The questions each waiting run was handled for, hashed, the one it shows now last; none for a Mac that doesn't share the wording.
    @Lenient public var questions: [String: [String]] = [:]

    /// A finish older than this when it first arrives is old news.
    public static let finishFreshness: TimeInterval = 3600
    /// A run finishes again (a new batch of agents) at most this often, as far as alerts go.
    public static let finishSpacing: TimeInterval = 1800
    /// While the Mac's user touched it this recently, the phone stays quiet: they'll see it there.
    public static let activeHold: TimeInterval = 120

    public init() {}

    /// As on the Mac: a session's own plan list says it stopped or finished only once it has had a
    /// quarter of an hour of work; a plan the agent declared always does.
    static func worthWatching(_ r: RunDigest) -> Bool { !r.mirrored || (r.workingSeconds ?? 0) >= RunsPresenter.shortWork }

    /// Notes what `runs` say now and returns the alerts due. A switch that's off still uses up
    /// the episode, so turning it on later never replays old news.
    public mutating func observe(_ runs: [RunDigest], now: Date, needsInput: Bool, finished notifyFinished: Bool,
                                 stopped notifyStopped: Bool = false) -> Decision {
        var out = Decision()
        var stillWaiting: Set<String> = [], stillStopped: Set<String> = []
        func post(_ kind: Kind, _ r: RunDigest, at release: Date? = nil) { out.due.append(Alert(kind: kind, run: r, deliverAt: release)) }
        let asks = primed && needsInput, handled = waiting
        for r in runs {
            let fresh = now.timeIntervalSince(r.updatedAt) < Self.finishFreshness && Self.worthWatching(r)
            if !r.isSettled, r.state == .waiting, r.waitReason == .input {
                stillWaiting.insert(r.id)
                // Back at work after finishing, even if first seen asking: its next finish is news.
                if finished[r.id] != nil { reopened.insert(r.id) }
                // A quiet Mac can't say the agent is still waiting; it alerts once the Mac is back.
                guard r.lastSeen == nil else { continue }
                if let q = r.question, case let asked = RunSummaryBuilder.hashedID(q.text), questions[r.id]?.last != asked {
                    var told = questions[r.id] ?? []
                    // Answered and asking something else, all between two syncs: a new episode. Unless it's a task's
                    // question told of before, showing again now that the one ahead of it is answered.
                    if !told.isEmpty, q.asker == nil || !told.contains(asked) {
                        waiting.remove(r.id)
                        // The one before it never went out: it hasn't been told.
                        if let due = held.removeValue(forKey: r.id), due > now { out.withdraw.append(r.id); told.removeLast() }
                    }
                    questions[r.id] = told.filter { $0 != asked } + [asked]
                }
                let release = r.macActiveAt?.addingTimeInterval(Self.activeHold) ?? .distantPast
                if waiting.insert(r.id).inserted {
                    // Nothing is held on the first look or with the switch off: the episode is used
                    // up, so a later sync can't bring it back as a delayed alert.
                    guard asks else { continue }
                    if release > now { held[r.id] = release }
                    post(.needsInput, r, at: release > now ? release : nil)
                } else if let due = held[r.id], due > now, release > due {
                    // Still at the Mac: push the held alert back.
                    held[r.id] = release
                    if asks { post(.needsInput, r, at: release) }
                }
            } else if r.isSettled {
                if let last = finished[r.id] {
                    guard reopened.remove(r.id) != nil, now.timeIntervalSince(last) >= Self.finishSpacing else { continue }
                }
                finished[r.id] = now
                if primed, notifyFinished, fresh { post(.finished, r) }
            } else {
                if finished[r.id] != nil { reopened.insert(r.id) }
                // A turn that ended after real work, with the session still there. A session that
                // simply ends settles without a word.
                if r.yourTurn {
                    stillStopped.insert(r.id)
                    if stopped.insert(r.id).inserted, primed, notifyStopped, r.turnWorthTelling, fresh { post(.stopped, r) }
                }
            }
        }
        // Answered (or gone) before a held alert went out: take it back.
        out.withdraw = (out.withdraw + held.filter { !stillWaiting.contains($0.key) && $0.value > now }.map(\.key)).sorted()
        out.answered = handled.subtracting(stillWaiting).sorted()
        questions = questions.filter { stillWaiting.contains($0.key) }
        held = held.filter { stillWaiting.contains($0.key) && $0.value > now }
        waiting.formIntersection(stillWaiting)
        stopped.formIntersection(stillStopped.union(runs.filter { $0.state == .stopped && $0.lastSeen != nil }.map(\.id)))
        finished = finished.filter { now.timeIntervalSince($0.value) < 2 * 86400 }
        reopened = reopened.filter { finished[$0] != nil }
        primed = true
        return out
    }
}
