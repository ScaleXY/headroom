import Foundation

/// Why a provider can't be used right now.
public enum BlockReason: Codable, Sendable, Hashable {
    case session
    case weekly
    /// A model-scoped cap for the active model is at 100% ("Fable").
    case modelCap(String)
    /// A major outage, with its description.
    case outage(String)

    /// The model whose own limit it is; nil when every model is stopped.
    public var modelCap: String? { if case .modelCap(let model) = self { model } else { nil } }
}

/// What a provider's headline (and the menu bar) describes: the tightest constraint wins (PLAN §2.3).
public enum ProviderHeadline: Codable, Sendable, Hashable {
    case blocked(reason: BlockReason, until: Date?)
    case session(level: SessionLevel, resetsAt: Date?)
    case weekly(PacingState)

    public var isBlocked: Bool {
        if case .blocked = self { return true }
        return false
    }
}

/// Everything the binding-constraint resolver needs for one provider.
public struct UrgencyInput: Sendable, Hashable {
    public var provider: Provider
    /// Smoothed weekly state; nil when there's no weekly reading.
    public var pacing: PacingState?
    public var hourglass: Bool = false
    public var session: SessionStatus?
    public var weeklyExhausted: Bool = false
    public var weeklyResetsAt: Date?
    /// Model caps at 100% that apply to the active model: (label, reset time).
    public var blockedCaps: [BlockedCap] = []
    /// Description of a major outage, when one is active.
    public var majorOutage: String?

    public struct BlockedCap: Sendable, Hashable {
        public var label: String
        public var resetsAt: Date?
    }
}

public enum UrgencyResolver {
    public static func headline(_ i: UrgencyInput) -> ProviderHeadline {
        if let s = i.session, s.level == .blocked { return .blocked(reason: .session, until: s.resetsAt) }
        if i.weeklyExhausted { return .blocked(reason: .weekly, until: i.weeklyResetsAt) }
        if let cap = i.blockedCaps.first { return .blocked(reason: .modelCap(cap.label), until: cap.resetsAt) }
        if let outage = i.majorOutage { return .blocked(reason: .outage(outage), until: nil) }
        if let s = i.session, s.level >= .amber { return .session(level: s.level, resetsAt: s.resetsAt) }
        return .weekly(i.pacing ?? .onPace)
    }

    /// Higher is more urgent: blocked > closest to the session limit > tightest pacing. Plenty with the
    /// hourglass outranks plain on-pace (the allowance is about to go unused).
    public static func urgency(_ i: UrgencyInput) -> Double {
        let sessionUsed = i.session?.used ?? 0
        return switch headline(i) {
        case .blocked: 1000
        case .session: 500 + sessionUsed * 100
        case .weekly(let state): [i.hourglass ? 15 : 5, 10, 30, 40][state.rawValue] + sessionUsed
        }
    }

    /// The provider "Most urgent" mode shows. Ties go to Claude, then Codex.
    public static func mostUrgent(_ inputs: [UrgencyInput]) -> Provider? {
        inputs.max { (urgency($0), $1.provider) < (urgency($1), $0.provider) }?.provider
    }
}
