import Foundation

extension Presenter {
    /// Menu bar model for one provider, following the binding-constraint order (PLAN §2.3).
    public func menuBar(_ input: PaceInput, majorOutage: String? = nil) -> (model: MenuBarProviderModel, urgency: UrgencyInput)? {
        let p = input.provider
        guard let reading = input.reading, let stack = input.stack(now: now, policy: policy) else {
            guard let fault = input.fault else { return nil }
            return (MenuBarProviderModel(provider: p, state: .onPace, cells: 0, hourglass: false, fault: true,
                                         spoken: "\(p.displayName): no reading. \(fault.message(for: p, lastGood: nil))"),
                    UrgencyInput(provider: p, majorOutage: majorOutage))
        }
        // The lead's number, the same one as the popover's reservoir.
        let lead = stack.lead, a = lead.analysis
        let state = lead.isOut ? .veryTight : lead.state
        let session = stack.session
        let blockedCaps = stack.scoped.filter { $0.isOut && $0.window.isActive }
            .map { UrgencyInput.BlockedCap(label: $0.window.label ?? "Model", resetsAt: $0.window.resetsAt) }
        let urgency = UrgencyInput(provider: p, pacing: state, hourglass: a.hourglass, session: session, weeklyExhausted: stack.broad?.isOut == true,
                                   weeklyResetsAt: stack.broad?.analysis.resetsAt, blockedCaps: blockedCaps, majorOutage: majorOutage)
        let headline = UrgencyResolver.headline(urgency)
        // A model's own limit pauses nothing: other models still work, so the meter reads 0% with the model's name.
        var blocked: String? = nil
        if case .blocked(let reason, let until) = headline, reason.modelCap == nil {
            blocked = until.map { d -> String in
                let left = d.timeIntervalSince(now)
                return left < 10 * 3600 ? TimeFormat.countdown(left) : TimeFormat.compact(left)
            } ?? "—"
        }
        // The ring and countdown: from the warning level up, and (Settings) for any running session.
        let forecast = SessionForecast(window: reading.session, samples: input.samples[LimitWindow.sessionID()] ?? [], now: now)
        var warning: MenuBarProviderModel.SessionWarning? = nil
        if let s = session {
            let shows = (blocked == nil && s.level >= .amber) || (options.alwaysShowSessionTimer && forecast.isActive)
            if shows, let r = s.resetsAt {
                warning = .init(level: s.level, used: s.used, countdown: TimeFormat.compact(r.timeIntervalSince(now)))
            } else if case .session = headline {
                warning = .init(level: s.level, used: s.used, countdown: "")
            }
        }
        // Settings: what the five cells measure.
        let showsSession: Bool = switch options.meterFocus {
        case .week: false
        case .session: reading.session != nil
        case .tighter: forecast.isActive && a.rule != .exhausted && (forecast.pacingState > state || (session?.level ?? .normal) >= .amber)
        }
        func percent(_ share: Double) -> Int { Int((share * 100).rounded()) }
        var spoken = "\(p.displayName): \(percent(a.remaining)) percent \(lead.isScoped ? "of \(lead.window.shortLabel) " : "")left this "
            + "\(lead.window.isMonthly ? "month" : "week"), \(lead.isOut ? "used up" : state.title.lowercased()), "
            + TimeFormat.renewalCaption(a.resetsAt, now: now, calendar: calendar, locale: locale) + "."
        if showsSession { spoken += " The meter shows the 5-hour session: \(percent(forecast.remaining)) percent left." }
        if let w = warning, let s = session { spoken += " 5-hour session \(percent(s.remaining)) percent left, resets in \(w.countdown)." }
        if let b = blocked { spoken += " Blocked, back in \(b)." }
        if input.fault != nil { spoken += " Showing the last reading." }
        let left = showsSession ? forecast.remaining : a.remaining
        let model = MenuBarProviderModel(
            provider: p, state: showsSession ? forecast.pacingState : state,
            cells: !showsSession ? a.cells : forecast.isActive ? PacingEngine.cells(remaining: forecast.remaining) : 5,
            hourglass: !showsSession && a.hourglass, session: blocked == nil ? warning : nil, blockedCountdown: blocked,
            fault: input.fault != nil, spoken: spoken, percent: options.showPercent ? "\(percent(left))%" : nil,
            scope: lead.isScoped && !showsSession ? lead.window.shortLabel : nil, tracksSession: showsSession)
        return (model, urgency)
    }

    /// Applies the Settings mode: All, Most urgent, or a single provider.
    public func menuBarItems(_ inputs: [PaceInput], mode: MenuBarMode, enabled: Set<Provider>, majorOutage: [Provider: String] = [:]) -> [MenuBarProviderModel] {
        let built = inputs.filter { enabled.contains($0.provider) }.compactMap { menuBar($0, majorOutage: majorOutage[$0.provider]) }
        switch mode {
        case .both: return built.map(\.model)
        case .claude, .codex, .gemini: return built.filter { $0.model.provider == mode.provider }.map(\.model)
        case .mostUrgent:
            guard let p = UrgencyResolver.mostUrgent(built.map(\.urgency)) else { return built.prefix(1).map(\.model) }
            return built.filter { $0.model.provider == p }.map(\.model)
        }
    }
}
