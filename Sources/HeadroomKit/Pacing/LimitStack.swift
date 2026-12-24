import Foundation

extension LimitWindow {
    /// The name a tight space uses: "Claude + GPT" for "Claude and GPT", "Fable" as it is. Never cut short.
    public var shortLabel: String {
        guard let label else { return isScoped ? "Model" : "" }
        let name = label.lowercased().hasSuffix(" models") ? String(label.dropLast(" models".count)) : label
        return name.replacingOccurrences(of: " and ", with: " + ")
    }

    /// One model's own limit, beside the week's.
    public var isScoped: Bool { kind == .modelWeekly }
    /// A 30-day window (Codex's free plan) rather than a week.
    public var isMonthly: Bool { effectiveDuration >= PacingPolicy.standard.monthlyWindow }
    public var period: String { isMonthly ? "month" : "week" }
}

/// Every limit of one reading in its place: the long limit that stops you first leads, the rest
/// follow in a fixed order.
///
/// 1. The week (or month) leads by default. A model's limit takes the lead only when that model is
///    in use and its limit is at least one band worse than the week's, or in use and used up.
/// 2. The 5-hour session never leads: it's a sibling, with its own banner when it warns.
/// 3. A limit on a model you're not using is quiet: its number and nothing more.
/// 4. With no all-models week on the plan, the tightest model limit leads, in use or not.
/// 5. Once the week is out, every other limit waits for it.
///
/// Each limit's percentage is a share of its own allowance, so they are never added or compared;
/// only their states and run-out times are.
public struct LimitStack: Sendable {
    public var provider: Provider
    public var lead: PacingAnalysis
    /// The other long limits: the week first, then model limits in the provider's order.
    var siblings: [PacingAnalysis]
    public var session: SessionForecast?

    private var entries: [PacingAnalysis] { [lead] + siblings }
    /// The all-models week (or month), when the plan has one.
    public var broad: PacingAnalysis? { entries.first { !$0.isScoped } }
    var scoped: [PacingAnalysis] { entries.filter(\.isScoped) }
    /// The week covers every model, so nothing else helps once it's out. Google's week covers only
    /// the Gemini models: its other pool is an allowance of its own.
    var broadCoversAll: Bool { provider != .gemini }
    /// The week is used up, so every other limit waits for it.
    var broadIsOut: Bool { broadCoversAll && broad?.isOut == true }
    public var isSessionBlocked: Bool { session?.level == .blocked }

    /// Model limits count against the week too. Inferred from how Claude's usage moves, not
    /// something Anthropic documents, so it's said once, softly, and only for Claude.
    var scopesDrawFromWeek: Bool { provider == .claude }

    /// Nil when there's no long window, or the one that would lead has no renewal time.
    /// - Parameter states: tracker-smoothed states by window id.
    public init?(reading: LimitReading, samples: [String: [UsageSample]], states: [String: PacingState] = [:], now: Date,
                 policy: PacingPolicy = .standard) {
        let long = ([reading.weekly].compactMap { $0 } + reading.modelCaps).map { w in
            var a = PacingEngine.analyze(window: w, samples: samples[w.id] ?? [], now: now, policy: policy)
            a.held = states[w.id]
            return a
        }
        let timed = long.filter { $0.isScoped && $0.hasRenewal }, worst: PacingAnalysis?
        let broad = long.first { !$0.isScoped }
        if let broad {
            guard broad.hasRenewal else { return nil }
            worst = broad.isOut ? nil : Self.tightest(timed.filter { $0.isActive && ($0.isOut || $0.rank > broad.rank) })
        } else {
            worst = Self.tightest(timed)
        }
        guard let lead = worst ?? broad else { return nil }
        self.lead = lead
        provider = reading.provider
        siblings = long.filter { $0.window.id != lead.window.id }
        session = SessionForecast(window: reading.session, samples: samples[LimitWindow.sessionID()] ?? [], now: now, policy: policy)
    }

    /// The worst band, then the least left; the provider's order breaks a tie.
    private static func tightest(_ limits: [PacingAnalysis]) -> PacingAnalysis? {
        limits.enumerated().min { a, b in
            (-a.element.rank, a.element.remaining, a.offset) < (-b.element.rank, b.element.remaining, b.offset)
        }?.element
    }

    /// A model's limit while the model isn't in use, unless it waits for the week like the rest.
    func isQuiet(_ a: PacingAnalysis) -> Bool { a.isScoped && !a.isActive && !broadIsOut }

    /// Whether a limit renews together with the lead, so it can be drawn on the lead's axis.
    private func renewsWithLead(_ a: PacingAnalysis) -> Bool {
        a.hasRenewal && abs(a.resetsAt.timeIntervalSince(lead.resetsAt)) <= 3600
    }

    /// The other limits worth a thin line on the lead's chart.
    var ghosts: [PacingAnalysis] {
        guard !broadIsOut else { return [] }
        let all = siblings.filter { renewsWithLead($0) && $0.remaining > 0 }
        return all.count > 1 ? all.filter { !$0.isScoped || $0.isActive } : all
    }

    /// Limits that renew partway through the lead's window: a tick on its axis, not a line.
    var renewalTicks: [PacingAnalysis] {
        guard !broadIsOut else { return [] }
        return siblings.filter {
            $0.hasRenewal && !renewsWithLead($0) && $0.resetsAt > lead.now && $0.resetsAt < lead.resetsAt && ($0.isActive || !$0.isScoped)
        }
    }
}

// MARK: - Which model is in use

/// Settles whether a model's limit is for a model in use. A single reading flickers (Claude's
/// `is_active` is a snapshot), so use is remembered for half an hour and checked against the logs.
public enum LimitUse {
    /// A model counts as in use for this long after it was last seen at work.
    public static let memory: TimeInterval = 30 * 60

    /// What was last known about one model limit.
    public struct Memory: Codable, Sendable, Hashable {
        public var lastActive: Date?
        public var inUse: Bool
    }

    /// Whether a log's model id ("claude-fable-5-2") is the limit's model ("Fable", "GPT-6 Astra").
    public static func matches(label: String, model: String) -> Bool {
        let want = words(label), have = words(model)
        guard !want.isEmpty, have.count >= want.count else { return false }
        return (0...(have.count - want.count)).contains { Array(have[$0..<($0 + want.count)]) == want }
    }

    private static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// `reading` with each model limit's `isActive` settled.
    /// - Parameters:
    ///   - recentModels: model ids in this Mac's logs over the last `memory` seconds.
    ///   - memory: what was known from earlier readings, by window id; updated.
    public static func settle(_ reading: LimitReading, recentModels: Set<String>, memory: inout [String: Memory], now: Date) -> LimitReading {
        var out = reading
        // Only Claude's API says which model is in use; elsewhere every limit arrives marked active.
        let reported = reading.provider == .claude && reading.source == .api
        for i in out.windows.indices where out.windows[i].kind == .modelWeekly {
            let w = out.windows[i]
            var known = memory[w.id]
            let seen = recentModels.contains { matches(label: w.label ?? "", model: $0) }
            if seen || (reported && w.isActive) {
                known = Memory(lastActive: now, inUse: true)
            } else if let last = known?.lastActive, now.timeIntervalSince(last) >= 0, now.timeIntervalSince(last) < Self.memory {
                known?.inUse = true
            } else if reported || !recentModels.isEmpty {
                known = Memory(lastActive: known?.lastActive, inUse: false)
            }
            // No report and quiet logs: whatever was last known, and in use until something says otherwise.
            out.windows[i].isActive = known?.inUse ?? w.isActive
            memory[w.id] = known
        }
        let live = Set(out.modelCaps.map(\.id))
        memory = memory.filter { live.contains($0.key) }
        return out
    }
}
