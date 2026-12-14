import Foundation

/// Why a provider can't be used right now.
enum BlockReason: Equatable {
    case session, weekly
    /// A model-scoped cap for the active model is at 100% ("Fable").
    case modelCap(String)
    /// A major outage, with its description.
    case outage(String)
}

/// What a provider's headline (and the menu bar) describes: the tightest constraint wins (PLAN §2.3).
enum ProviderHeadline: Equatable {
    case blocked(reason: BlockReason, until: Date?)
    case session(level: SessionLevel, resetsAt: Date?)
    case weekly(PacingState)
}

/// Everything the binding-constraint resolver needs for one provider.
public struct UrgencyInput: Sendable {
    var provider: Provider
    /// Smoothed weekly state; nil when there's no weekly reading.
    var pacing: PacingState?
    var hourglass: Bool = false
    var session: SessionForecast?
    var weeklyExhausted: Bool = false
    var weeklyResetsAt: Date?
    /// Model caps at 100% that apply to the active model.
    var blockedCaps: [LimitWindow] = []
    /// Description of a major outage, when one is active.
    var majorOutage: String?
}

enum UrgencyResolver {
    static func headline(_ i: UrgencyInput) -> ProviderHeadline {
        if let s = i.session, s.level == .blocked { return .blocked(reason: .session, until: s.resetsAt) }
        if i.weeklyExhausted { return .blocked(reason: .weekly, until: i.weeklyResetsAt) }
        if let cap = i.blockedCaps.first { return .blocked(reason: .modelCap(cap.label ?? "Model"), until: cap.resetsAt) }
        if let outage = i.majorOutage { return .blocked(reason: .outage(outage), until: nil) }
        if let s = i.session, s.level >= .amber { return .session(level: s.level, resetsAt: s.resetsAt) }
        return .weekly(i.pacing ?? .onPace)
    }

    /// Higher is more urgent: blocked > closest to the session limit > tightest pacing. Plenty with the
    /// hourglass outranks plain on-pace (the allowance is about to go unused).
    private static func urgency(_ i: UrgencyInput) -> Double {
        let sessionUsed = i.session?.used ?? 0
        return switch headline(i) {
        case .blocked: 1000
        case .session: 500 + sessionUsed * 100
        case .weekly(let state): [i.hourglass ? 15 : 5, 10, 30, 40][state.rawValue] + sessionUsed
        }
    }

    /// The provider "Most urgent" mode shows. Ties go to Claude, then Codex.
    static func mostUrgent(_ inputs: [UrgencyInput]) -> Provider? {
        inputs.max { (urgency($0), $1.provider) < (urgency($1), $0.provider) }?.provider
    }
}
