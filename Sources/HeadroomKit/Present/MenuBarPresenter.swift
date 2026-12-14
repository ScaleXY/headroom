import Foundation

extension Presenter {
    /// Menu bar model for one provider, following the binding-constraint order (PLAN §2.3).
    public func menuBar(_ input: PaceInput, majorOutage: String? = nil) -> (model: MenuBarProviderModel, urgency: UrgencyInput)? {
        let p = input.provider
        guard let stack = input.stack(now: now, policy: policy) else {
            guard let fault = input.fault else { return nil }
            return (MenuBarProviderModel(provider: p, state: .onPace, cells: 0, hourglass: false, fault: true,
                                         spoken: "\(p.displayName): no reading. \(fault.message(for: p, lastGood: nil))"),
                    UrgencyInput(provider: p, majorOutage: majorOutage))
        }
        // The lead's number, the same one as the popover's reservoir.
        let lead = stack.lead, broad = stack.broad, session = stack.session, state = lead.isOut ? .veryTight : lead.state
        let urgency = UrgencyInput(provider: p, pacing: state, hourglass: lead.hourglass, session: session, weeklyExhausted: broad?.isOut == true,
                                   weeklyResetsAt: broad?.resetsAt, blockedCaps: stack.scoped.filter { $0.isOut && $0.isActive }.map(\.window),
                                   majorOutage: majorOutage)
        // The ring and countdown: from the warning level up, and (Settings) for any running session.
        let blocked = blockedUntil(urgency).map { until in
            until.map { $0.timeIntervalSince(now) }.map { $0 < 10 * 3600 ? TimeFormat.countdown($0) : TimeFormat.compact($0) } ?? "—"
        }
        let running = session.flatMap { $0.isActive ? $0 : nil }
        var warning: MenuBarProviderModel.SessionWarning? = nil
        if let s = session, (blocked == nil && s.level >= .amber) || (options.alwaysShowSessionTimer && running != nil),
           s.resetsAt != nil || urgency.blockedCaps.isEmpty {
            warning = .init(level: s.level, used: s.used, countdown: s.resetsAt.map { TimeFormat.compact($0.timeIntervalSince(now)) } ?? "")
        }
        // Settings: what the five cells measure.
        let showsSession = switch options.meterFocus {
        case .week: false
        case .session: session != nil
        case .tighter: running.map { !lead.isOut && ($0.pacingState > state || $0.level >= .amber) } ?? false
        }
        let sessionLeft = running?.remaining ?? 1
        var spoken = "\(p.displayName): \(lead.remaining.wholePercent) percent \(lead.isScoped ? "of \(lead.shortLabel) " : "")left this \(lead.period), "
            + "\(lead.isOut ? "used up" : state.title.lowercased()), \(renewalCaption(lead.resetsAt))."
        if showsSession { spoken += " The meter shows the 5-hour session: \(sessionLeft.wholePercent) percent left." }
        if let warning, let session { spoken += " 5-hour session \(session.remaining.wholePercent) percent left, resets in \(warning.countdown)." }
        if let blocked { spoken += " Blocked, back in \(blocked)." }
        if input.fault != nil { spoken += " Showing the last reading." }
        let left = showsSession ? sessionLeft : lead.remaining
        let model = MenuBarProviderModel(
            provider: p, state: showsSession ? running?.pacingState ?? .plenty : state, cells: PacingEngine.cells(remaining: left),
            hourglass: !showsSession && lead.hourglass, session: blocked == nil ? warning : nil, blockedCountdown: blocked,
            fault: input.fault != nil, spoken: spoken, percent: options.showPercent ? "\(left.wholePercent)%" : nil,
            scope: lead.isScoped && !showsSession ? lead.shortLabel : nil, tracksSession: showsSession)
        return (model, urgency)
    }

    /// When a provider that's stopped comes back (nil inside when unknown); nil while any of its models still works:
    /// a model's own limit pauses only that model, so the meter reads 0% with the model's name.
    func blockedUntil(_ urgency: UrgencyInput) -> Date?? {
        switch UrgencyResolver.headline(urgency) {
        case .blocked(.modelCap, _), .session, .weekly: nil
        case .blocked(_, let until): .some(until)
        }
    }

    /// Applies the Settings mode: All, Most urgent, or a single provider.
    public func menuBarItems(_ inputs: [PaceInput], mode: MenuBarMode, enabled: Set<Provider>, majorOutage: [Provider: String] = [:]) -> [MenuBarProviderModel] {
        let built = inputs.filter { enabled.contains($0.provider) }.compactMap { menuBar($0, majorOutage: majorOutage[$0.provider]) }
        let only = mode == .mostUrgent ? UrgencyResolver.mostUrgent(built.map(\.urgency)) : mode.provider
        return built.map(\.model).filter { mode == .both || $0.provider == only }
    }
}
