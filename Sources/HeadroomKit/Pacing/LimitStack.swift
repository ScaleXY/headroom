import Foundation

extension LimitWindow {
    /// The name a tight space uses: "Claude + GPT" for "Claude and GPT", "Fable" as it is. Never cut short.
    public var shortLabel: String {
        guard let label else { return kind == .modelWeekly ? "Model" : "" }
        let name = label.lowercased().hasSuffix(" models") ? String(label.dropLast(" models".count)) : label
        return name.replacingOccurrences(of: " and ", with: " + ")
    }

    /// A 30-day window (Codex's free plan) rather than a week.
    public var isMonthly: Bool { effectiveDuration >= PacingPolicy.standard.monthlyWindow }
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
public struct LimitStack: Sendable, Hashable {
    public enum Role: String, Sendable, Hashable {
        case lead
        case sibling
        /// A model's limit while the model isn't in use.
        case quiet
        /// Waits for the week, which is used up.
        case moot
    }

    public struct Entry: Sendable, Hashable {
        public var window: LimitWindow
        public var analysis: PacingAnalysis
        /// The tracker-smoothed state when there is one, else the analysis's.
        public var state: PacingState
        public var role: Role

        public var isScoped: Bool { window.kind == .modelWeekly }
        public var isOut: Bool { analysis.rule == .exhausted }
        public var left: Double { analysis.remaining }
        /// Plenty 0 … Very tight 3, used up 4.
        public var rank: Int { isOut ? 4 : state.rawValue }
        /// When it runs out at the rate the chart projects, if that's before it renews.
        public var runsOutAt: Date? {
            guard !isOut else { return nil }
            return analysis.recentRunOut ?? analysis.projectedRunOut.flatMap { $0 < analysis.resetsAt ? $0 : nil }
        }

        /// A limit the provider gives no renewal for (nothing used on it yet) has nothing to say about time.
        public var hasRenewal: Bool { window.resetsAt != nil }
    }

    public var provider: Provider
    public var lead: Entry
    /// The other long limits: the week first, then model limits in the provider's order.
    public var siblings: [Entry]
    public var session: SessionStatus?

    public var entries: [Entry] { [lead] + siblings }
    /// The all-models week (or month), when the plan has one.
    public var broad: Entry? { entries.first { !$0.isScoped } }
    public var scoped: [Entry] { entries.filter(\.isScoped) }
    /// The week covers every model, so nothing else helps once it's out. Google's week covers only
    /// the Gemini models: its other pool is an allowance of its own.
    public var broadCoversAll: Bool { provider != .gemini }
    public var broadIsOut: Bool { broadCoversAll && broad?.isOut == true }
    public var isSessionBlocked: Bool { session?.level == .blocked }

    /// Model limits count against the week too. Inferred from how Claude's usage moves, not
    /// something Anthropic documents, so it's said once, softly, and only for Claude.
    public static let claudeScopesDrawFromWeek = true
    public var scopesDrawFromWeek: Bool { provider == .claude && Self.claudeScopesDrawFromWeek }

    /// Within this of the lead's renewal, two limits share its time axis.
    public static let sameRenewal: TimeInterval = 3600

    /// Nil when there's no long window, or the one that would lead has no renewal time.
    /// - Parameter states: tracker-smoothed states by window id.
    public init?(reading: LimitReading, samples: [String: [UsageSample]], states: [String: PacingState] = [:], now: Date,
                 policy: PacingPolicy = .standard) {
        func entry(_ w: LimitWindow) -> Entry {
            let a = PacingEngine.analyze(window: w, samples: samples[w.id] ?? [], now: now, policy: policy)
            return Entry(window: w, analysis: a, state: states[w.id] ?? a.state, role: .sibling)
        }
        let broad = reading.weekly.map(entry)
        let scoped = reading.modelCaps.map(entry)

        var lead: Entry
        if let broad {
            guard broad.hasRenewal else { return nil }
            let inTheWay = scoped.filter { $0.window.isActive && $0.hasRenewal && ($0.isOut || $0.rank > broad.rank) }
            lead = broad
            if !broad.isOut, let worst = Self.tightest(inTheWay) { lead = worst }
        } else {
            guard let worst = Self.tightest(scoped.filter(\.hasRenewal)) else { return nil }
            lead = worst
        }
        lead.role = .lead

        provider = reading.provider
        session = SessionStatus(window: reading.session, now: now, policy: policy)
        siblings = ((broad.map { [$0] } ?? []) + scoped).filter { $0.window.id != lead.window.id }
        self.lead = lead
        let waits = broadIsOut
        for i in siblings.indices {
            if waits { siblings[i].role = .moot } else if siblings[i].isScoped, !siblings[i].window.isActive { siblings[i].role = .quiet }
        }
    }

    /// The worst band, then the least left; the provider's order breaks a tie.
    static func tightest(_ entries: [Entry]) -> Entry? {
        entries.enumerated().min { a, b in
            if a.element.rank != b.element.rank { return a.element.rank > b.element.rank }
            if a.element.left != b.element.left { return a.element.left < b.element.left }
            return a.offset < b.offset
        }?.element
    }

    /// Whether a limit renews together with the lead, so it can be drawn on the lead's axis.
    public func renewsWithLead(_ e: Entry) -> Bool {
        e.hasRenewal && abs(e.analysis.resetsAt.timeIntervalSince(lead.analysis.resetsAt)) <= Self.sameRenewal
    }

    /// The other limits worth a thin line on the lead's chart.
    public var ghosts: [Entry] {
        guard !broadIsOut else { return [] }
        let all = siblings.filter { renewsWithLead($0) && $0.left > 0 }
        return all.count > 1 ? all.filter { !$0.isScoped || $0.window.isActive } : all
    }

    /// Limits that renew partway through the lead's window: a tick on its axis, not a line.
    public var renewalTicks: [Entry] {
        guard !broadIsOut else { return [] }
        let now = lead.analysis.now
        return siblings.filter {
            $0.hasRenewal && !renewsWithLead($0) && $0.analysis.resetsAt > now && $0.analysis.resetsAt < lead.analysis.resetsAt
                && ($0.window.isActive || !$0.isScoped)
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

        public init(lastActive: Date? = nil, inUse: Bool) { self.lastActive = lastActive; self.inUse = inUse }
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
