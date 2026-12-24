import Foundation
import Testing
@testable import HeadroomKit

/// Fixed mix used by the golden tests. Prompt = 100,000 tokens: exactly at, not above, the Haiku 5.5 tier.
private let mix = TokenCounts(newInput: 10_000, cacheWrite5m: 20_000, cacheWrite1h: 30_000, cacheRead: 40_000, output: 5_000)

private func price(_ model: String, _ tokens: TokenCounts = mix, speed: Speed = .standard) throws -> Cost {
    let event = UsageEvent(provider: model.hasPrefix("gpt") ? .codex : .claude, timestamp: Date(timeIntervalSince1970: 0), model: model, tokens: tokens, speed: speed)
    return PricingEngine(table: try PriceTable.bundled()).price(event)
}

@Suite("Pricing table")
struct PriceTableTests {
    @Test func bundledTableLoads() throws {
        let table = try PriceTable.bundled()
        #expect(table.asOf == "2026-10-18")
        #expect(table.models.count == 17)
        #expect(table.aliases["opus"] == "claude-opus-5-5")
    }

    @Test func overrideAddsAndReplacesModels() throws {
        let override = try PriceTable.decode(Data("""
        {"models": {"GLM-5.3-Flash": {"input": 0.6, "output": 2.2},
                    "claude-opus-5-5": {"input": 1, "cache_write_5m": 1, "cache_write_1h": 1, "cache_read": 1, "output": 1}},
         "aliases": {"glm": "glm-5.3-flash"}}
        """.utf8))
        let merged = try PriceTable.bundled().merging(override)
        #expect(merged.asOf == "2026-10-18")
        let glm = try #require(merged.rates(for: "glm-5.3-flash"))
        #expect(glm.cacheRead == 0.6)
        #expect(glm.cacheWrite5m == 0.6)
        #expect(merged.rates(for: "glm")?.output == 2.2)
        #expect(merged.rates(for: "claude-opus-5-5")?.output == 1)
        #expect(merged.rates(for: "claude-sonnet-5-5")?.output == 10)
    }

    /// The table with an override file holding `text`, or none there.
    func load(_ text: String?) throws -> PriceTable {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pricing-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try text.map { try Data($0.utf8).write(to: url) }
        return PriceTable.load(overrideURL: url)
    }

    @Test func malformedOrMissingOverrideIsIgnored() throws {
        for text in ["{ not json", nil] { #expect(try load(text) == PriceTable.bundled(), "\(text ?? "missing")") }
    }

    @Test func overrideFileIsMerged() throws {
        let table = try load(#"{"as_of": "2026-11-01", "models": {"glm-5.3": {"input": 0.5, "output": 2}}}"#)
        #expect(table.asOf == "2026-11-01")
        #expect(table.rates(for: "glm-5.3") != nil && table.rates(for: "claude-opus-5-5") != nil)
    }
}

@Suite("Model ID normalization")
struct ModelIDTests {
    @Test(arguments: [
        ("claude-haiku-4-5-20251001", "claude-haiku-4-5"),
        ("claude-opus-5-5[1m]", "claude-opus-5-5"),
        ("Claude-Sonnet-5-5", "claude-sonnet-5-5"),
        ("anthropic/claude-sonnet-5-5", "claude-sonnet-5-5"),
        ("gpt-6.1-sol-2026-04-01", "gpt-6.1-sol"),
        ("opus", "claude-opus-5-5"),
        ("sonnet", "claude-sonnet-5-5"),
        ("haiku", "claude-haiku-5-5"),
        ("fable", "claude-fable-5-1"),
        ("claude-opus-5-5", "claude-opus-5-5"),
        ("claude-opus-4-6", "claude-opus-4-6"),
        ("gpt-6-astra", "gpt-6-astra"),
        ("glm-5.3-flash", "glm-5.3-flash"),
        ("<synthetic>", "<synthetic>"),
    ])
    func normalizes(raw: String, expected: String) {
        #expect(ModelID.normalize(raw) == expected)
    }
}

@Suite("Pricing engine golden costs")
struct PricingEngineTests {
    /// Hand-computed micro-dollars for `mix`: 10K new · 20K write 5m · 30K write 1h · 40K read · 5K out.
    @Test(arguments: [
        ("claude-fable-5-1", Int64(1_210_000)),
        ("claude-fable-5", 1_240_000),
        ("claude-opus-5-5", 488_000),
        ("claude-opus-5", 620_000),
        ("claude-sonnet-5-5", 248_000),
        ("claude-sonnet-5", 248_000),
        ("claude-haiku-5-5", 12_400),
        ("claude-opus-4-8", 620_000),
        ("claude-opus-4-7", 620_000),
        ("claude-opus-4-6", 620_000),
        ("claude-sonnet-4-6", 372_000),
        ("claude-haiku-4-5", 124_000),
        // OpenAI rows have one cache-write rate, applied to both write buckets.
        ("gpt-6-astra", 1_015_000),
        ("gpt-6.1-sol", 199_000),
        ("gpt-6-sol", 203_000),
        ("gpt-6-luna", 10_150),
        ("gpt-5.6-luna", 21_300),
    ])
    func goldenRow(model: String, expected: Int64) throws {
        let cost = try price(model)
        #expect(cost.priced)
        #expect(cost.micros == expected)
        #expect(cost.micros == cost.input + cost.cacheWrite + cost.cacheRead + cost.output)
    }

    /// Input, cache writes, cache reads, output.
    func classes(_ cost: Cost) -> [Int64] { [cost.input, cost.cacheWrite, cost.cacheRead, cost.output] }

    @Test func classBreakdown() throws {
        #expect(classes(try price("claude-opus-5-5")) == [40_000, 100_000 + 240_000, 8_000, 100_000])
        // Fast mode doubles every class.
        #expect(classes(try price("claude-opus-5-5", speed: .fast)) == [80_000, 680_000, 16_000, 200_000])
        // OpenAI's long context, above 272K: 2× input and cache, 1.5× output.
        let long = try price("gpt-6-astra", TokenCounts(newInput: 100_000, cacheWrite5m: 100_000, cacheRead: 100_000, output: 10_000))
        #expect(classes(long) == [2_000_000, 2_500_000, 200_000, 750_000])
        #expect(long.micros == 5_450_000)
    }

    // Above 100K, strictly: `mix`, a 100,000-token prompt, is at Standard rates (`goldenRow`).
    @Test func haikuLongContextTierAbove100K() throws {
        #expect(try price("claude-haiku-5-5", TokenCounts(newInput: 50_000, cacheRead: 100_000, output: 10_000)).micros == 25_000 + 5_000 + 25_000)
        // 10,001×0.5 + 20,000×0.625 + 30,000×1 + 40,000×0.05 + 5,000×2.5
        let over = TokenCounts(newInput: 10_001, cacheWrite5m: 20_000, cacheWrite1h: 30_000, cacheRead: 40_000, output: 5_000)
        #expect(try price("claude-haiku-5-5", over).micros == 5_001 + 12_500 + 30_000 + 2_000 + 12_500)
    }

    @Test(arguments: [("claude-opus-5-5", Speed.fast, Int64(976_000)), ("claude-opus-5", .fast, 1_240_000), ("gpt-6-astra", .ultrafast, 6_090_000),
                      ("gpt-6.1-sol", .fast, 398_000),
                      ("claude-sonnet-5-5", .fast, 248_000)]) // no premium: standard
    func speedPremiums(model: String, speed: Speed, expected: Int64) throws { #expect(try price(model, speed: speed).micros == expected) }

    @Test(arguments: [("claude-haiku-4-5-20251001", Int64(124_000)), ("opus", 488_000), ("claude-opus-5-5[1m]", 488_000)])
    func datedAndAliasedNamesArePriced(model: String, expected: Int64) throws { #expect(try price(model).micros == expected) }

    @Test(arguments: ["glm-5.3-flash", "glm-5.3", "<synthetic>"])
    func unknownModelIsUnpriced(model: String) throws {
        let cost = try price(model)
        #expect(!cost.priced && cost.micros == 0)
    }

    @Test func costSumPropagatesUnpriced() {
        let a = Cost(input: 1, output: 2)
        #expect((a + a).micros == 6)
        #expect((a + a).priced)
        #expect(!(a + .unpriced).priced)
    }
}

@Suite("Unpriced accounting and plan comparison")
struct UnpricedAndPlanTests {
    func summary(_ tokens: [String: Int64]) throws -> UnpricedSummary {
        UnpricedSummary(tokensByModel: tokens, engine: PricingEngine(table: try PriceTable.bundled()))
    }

    @Test func footnoteNamesUnpricedModels() throws {
        let s = try summary(["claude-opus-5-5": 9_790, "glm-5.3-flash": 210])
        #expect(s.models == ["glm-5.3-flash"])
        #expect(abs(s.share - 0.021) < 1e-9)
        #expect(s.footnote == "Rates as of 2026-10-18 · 2.1% of tokens on unpriced models (glm-5.3-flash)")
    }

    @Test func footnoteWithoutUnpricedModels() throws {
        let s = try summary(["claude-opus-5-5": 100])
        #expect(s.share == 0)
        #expect(s.footnote == "Rates as of 2026-10-18")
    }

    @Test func unpricedOrderedByTokens() throws {
        let s = try summary(["glm-5.3": 5, "glm-5.3-flash": 50, "gpt-6-luna": 945])
        #expect(s.models == ["glm-5.3-flash", "glm-5.3"])
        #expect(s.footnote.hasSuffix("(glm-5.3-flash, glm-5.3)"))
    }

    // Claude Code still reports the $200 plan as `max` with a `max_20x` tier; Anthropic sells it as Ultra.
    @Test(arguments: [
        ("max", "default_claude_max_20x", "ULTRA", 200), ("max", "default_claude_max_5x", "MAX", 100), ("max", nil, "MAX", nil), ("max_20x", nil, "ULTRA", nil),
        ("ultra", nil, nil, 200), ("pro", "default_claude_pro", "PRO", nil), ("team", "default_claude_team", nil, 25), ("team", "default_claude_max_5x", nil, 125),
    ] as [(String, String?, String?, Double?)])
    func claudePlansUseTodaysNames(type: String, tier: String?, pill: String?, dollars: Double?) throws {
        let plan = try #require(PlanCatalog.claude(subscriptionType: type, rateLimitTier: tier))
        if let pill { #expect(plan.pill == pill) }
        if let dollars { #expect(plan.monthlyPriceUSD == dollars) }
    }

    // Weeks saved under the old names read as the same plan.
    @Test func oldPlanNamesReadAsTodays() {
        PT.each(["MAX 20×": "ULTRA", "MAX 5×": "MAX", "PLUS": "PLUS"]) { PlanCatalog.currentPill($0) }
    }

    func multiple(_ dollars: Int64, _ plan: PlanInfo?, monthly: Double? = nil, window: TimeInterval = PT.week) -> Double? {
        PlanComparison.multiple(weeklyCostMicros: dollars * 1_000_000, plan: plan, monthlyOverrideUSD: monthly, window: window)
    }

    @Test func weeklyMultipleMatchesMockup() throws {
        let ultra = PlanCatalog.claude(subscriptionType: "max", rateLimitTier: "default_claude_max_20x")
        #expect(NumberFormat.multiple(try #require(multiple(412, ultra)), suffix: "plan") == "8.9× plan")
        #expect(NumberFormat.multiple(try #require(multiple(186, PlanCatalog.codex(planType: "pro"))), suffix: "plan") == "4.0× plan")
    }

    @Test func overrideReplacesListPrice() throws {
        let pro = try #require(PlanCatalog.codex(planType: "pro"))
        #expect(abs(try #require(multiple(120, pro, monthly: 52)) - 10) < 1e-9)
        // $520 a month is $120 a week: a 30-day window costs 30/7 of that.
        #expect(abs(try #require(multiple(120, pro, monthly: 520)) - 1) < 1e-9)
        #expect(abs(try #require(multiple(120, pro, monthly: 520, window: 30 * 86400)) - 7.0 / 30) < 1e-9)
    }

    @Test func freeOrUnknownPlanHasNoMultiple() {
        for plan in [PlanCatalog.codex(planType: "free"), nil, PlanCatalog.codex(planType: "promax")] { #expect(multiple(1, plan) == nil) }
    }
}
