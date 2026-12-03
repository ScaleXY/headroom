import HeadroomKit
import Testing

@Suite struct GeminiPlanTests {
    @Test func allPlanTitlesAndPrices() {
        let plans: [(GeminiPlan, String, String, String, Double?)] = [
            (.free, "free", "Free", "FREE", 0),
            (.plus, "plus", "Google AI Plus", "PLUS", nil),
            (.pro, "pro", "Google AI Pro", "PRO", 19.99),
            (.ultra5x, "ultra_5x", "Google AI Ultra 5×", "ULTRA 5×", 99.99),
            (.ultra20x, "ultra_20x", "Google AI Ultra 20×", "ULTRA 20×", 199.99),
        ]
        #expect(GeminiPlan.allCases == plans.map(\.0))
        #expect(PlanCatalog.gemini(nil) == nil)
        for (plan, raw, title, pill, price) in plans {
            #expect(plan.rawValue == raw)
            #expect(plan.title == title)
            let info = PlanCatalog.gemini(plan)
            #expect(info?.raw == raw)
            #expect(info?.pill == pill)
            #expect(info?.monthlyPriceUSD == price)
        }
    }

    @Test func quotaProviderDoesNotBecomeARunHarness() {
        #expect(TaskLimits.provider(named: "gemini") == nil)
        #expect(AgentHarness.allCases == [.claudeCode, .codex])
    }
}
