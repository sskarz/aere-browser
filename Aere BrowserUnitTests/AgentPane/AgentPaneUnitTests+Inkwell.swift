@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Inkwell, 2026-12-16) The usage meter: what each protocol's usage messages become (`AgentChatUsageParsing`), the ACP
/// and Codex clients against the fake agent (`inkwell` prompts, `--usage`), and the menu's words (`AgentInkwell`).
/// Only what the agent sent may show: nothing estimated, a part it leaves out stays out.
extension AgentPaneUnitTests {
    private func lastUsage(_ log: AgentChatLog) -> AgentChatUsage? {
        log.events.compactMap { if case .usage(let usage) = $0 { usage } else { nil } }.last
    }

    // MARK: Parsing

    func testInkwellACPUsageUpdateIsAPatch() {
        var usage = AgentChatUsage()
        AgentChatUsageParsing.applyUsageUpdate(["used": 84_000, "size": 200_000, "cost": ["amount": 0.5, "currency": "USD"]], to: &usage)
        XCTAssertEqual(usage.contextUsed, 84_000)
        XCTAssertEqual(usage.contextSize, 200_000)
        XCTAssertEqual(try XCTUnwrap(usage.contextFraction), 0.42, accuracy: 0.0001)
        XCTAssertEqual(usage.cost, 0.5)
        // A later update without cost keeps it; null clears it; a size of 0 is ignored (no division by nothing).
        AgentChatUsageParsing.applyUsageUpdate(["used": 90_000, "size": 0], to: &usage)
        XCTAssertEqual(usage.contextUsed, 90_000)
        XCTAssertEqual(usage.contextSize, 200_000)
        XCTAssertEqual(usage.cost, 0.5)
        AgentChatUsageParsing.applyUsageUpdate(["cost": NSNull()], to: &usage)
        XCTAssertNil(usage.cost)
        // Junk is dropped, not shown.
        AgentChatUsageParsing.applyUsageUpdate(["used": "lots", "size": -3, "cost": ["amount": "free"]], to: &usage)
        XCTAssertEqual(usage.contextUsed, 90_000)
        XCTAssertEqual(usage.contextSize, 200_000)
        XCTAssertNil(usage.cost)
        // cumulativeUsage (ACP's running total) replaces the chat's total.
        AgentChatUsageParsing.applyUsageUpdate(["cumulativeUsage": ["totalTokens": 500, "outputTokens": 100]], to: &usage)
        XCTAssertEqual(usage.chatTotal?.total, 500)
        XCTAssertTrue(usage.chatTotalModels.isEmpty)
        // claude-agent-acp from 0.120 says it by model too.
        AgentChatUsageParsing.applyUsageUpdate(["cumulativeUsage": ["totalTokens": 900, "outputTokens": 100, "models": [
            ["model": "large", "usage": ["totalTokens": 800]], ["model": "small", "usage": ["totalTokens": 0]], ["usage": ["totalTokens": 100]]]]], to: &usage)
        XCTAssertEqual(usage.chatTotal?.total, 900)
        XCTAssertEqual(usage.chatTotalModels, [.init(model: "large", tokens: .init(total: 800))])
        // The one that did most comes first, whatever order the agent says them in (Claude Code: the title's small one first).
        AgentChatUsageParsing.applyUsageUpdate(["cumulativeUsage": ["totalTokens": 900, "models": [
            ["model": "small", "usage": ["totalTokens": 100]], ["model": "large", "usage": ["totalTokens": 800]]]]], to: &usage)
        XCTAssertEqual(usage.chatTotalModels.map(\.model), ["large", "small"])
        AgentChatUsageParsing.applyUsageUpdate(["cumulativeUsage": ["totalTokens": 900, "models": (1...12).map { ["model": "m\($0)", "usage": ["totalTokens": $0]] }]], to: &usage)
        XCTAssertEqual(usage.chatTotalModels.map(\.model), (5...12).reversed().map { "m\($0)" }, "of many, the largest")
        AgentChatUsageParsing.applyUsageUpdate(["used": 91_000], to: &usage)
        XCTAssertEqual(usage.chatTotal?.total, 900, "an update without it keeps it")
        AgentChatUsageParsing.applyUsageUpdate(["cumulativeUsage": ["totalTokens": 0, "models": [[String: Any]]()]], to: &usage)
        XCTAssertNil(usage.chatTotal, "nothing used yet is nothing to show")
        XCTAssertTrue(usage.chatTotalModels.isEmpty)
    }

    func testWhatARunningTotalGained() {
        let before = AgentChatUsage.Tokens(total: 1_000, input: 900, output: 100, cacheRead: 500)
        let after = AgentChatUsage.Tokens(total: 3_000, input: 2_700, output: 300, thought: 50, cacheRead: 2_000)
        XCTAssertEqual(after.gained(since: before), .init(total: 2_000, input: 1_800, output: 200, thought: 50, cacheRead: 1_500))
        XCTAssertEqual(before.gained(since: .init(total: 0)), before)
        XCTAssertNil(before.gained(since: before), "a turn that used none")
        XCTAssertNil(before.gained(since: after))
        XCTAssertNil(AgentChatUsage.Tokens(total: 5_000, input: 800).gained(since: before), "a part went back: another count")
    }

    func testCodexDays() {
        func bucket(_ date: Any, _ tokens: Any) -> [String: Any] { ["startDate": date, "tokens": tokens] }
        let answer: [String: Any] = ["dailyUsageBuckets": [bucket("2026-12-02", 20), bucket("2026-12-01", 10), bucket("soon", 5), bucket("2026-12-03", "x"), bucket("2026-12-04", 0)]]
        func days(_ answer: [String: Any], on today: String) -> [AgentChatUsage.Day] {
            AgentChatUsageParsing.codexDays(answer, now: try! Date(today + "T20:00:00Z", strategy: .iso8601), timeZone: .gmt)
        }
        XCTAssertEqual(days(answer, on: "2026-12-04"), [.init(date: "2026-12-01", tokens: 10), .init(date: "2026-12-02", tokens: 20), .init(date: "2026-12-03", tokens: 0), .init(date: "2026-12-04", tokens: 0)])
        let many: [String: Any] = ["dailyUsageBuckets": (10...30).map { bucket("2026-11-\($0)", $0) }]
        XCTAssertEqual(days(many, on: "2026-11-30").map(\.tokens), Array(17...30))
        XCTAssertEqual(days(many, on: "2026-11-29").map(\.tokens), Array(17...30), "it is tomorrow already where Codex counts")
        // Codex leaves out the days without use: they are days all the same.
        let gaps: [String: Any] = ["dailyUsageBuckets": [bucket("2026-11-13", 7), bucket("2026-12-22", 4), bucket("2026-12-26", 21)]]
        let shown = days(gaps, on: "2026-12-27")
        XCTAssertEqual(shown.map(\.date), (13...26).map { "2026-12-\($0)" }, "nothing said of the 27th yet: not a made-up 0")
        XCTAssertEqual(shown.map(\.tokens), [0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 21])
        let odd: [String: Any] = ["dailyUsageBuckets": [bucket("2026-12-26", 21), bucket("2026-12-27", 3), bucket("2099-01-01", 9)]]
        XCTAssertEqual(days(odd, on: "2026-12-27").map(\.tokens), [21, 3], "a day far ahead hides none")
        XCTAssertTrue(days(gaps, on: "2027-03-01").isEmpty, "none in the last two weeks")
        XCTAssertTrue(days(["dailyUsageBuckets": [bucket("2026-12-01", 0)]], on: "2026-12-01").isEmpty)
        XCTAssertTrue(AgentChatUsageParsing.codexDays(["dailyUsageBuckets": NSNull()]).isEmpty)
    }

    func testInkwellNewInputReadsTheSameWhetherCacheIsInsideInputOrBeside() {
        // Anthropic style: input excludes the cache counts; total is all four.
        let beside = AgentChatUsage.Tokens(total: 90_000, input: 2_000, output: 6_000, cacheRead: 80_000, cacheWrite: 2_000)
        // ACP / OpenAI style: input includes them; total is input + output.
        let inside = AgentChatUsage.Tokens(total: 90_000, input: 84_000, output: 6_000, cacheRead: 80_000, cacheWrite: 2_000)
        XCTAssertEqual(beside.newInput, 2_000)
        XCTAssertEqual(inside.newInput, 2_000)
        XCTAssertEqual(try XCTUnwrap(beside.cacheShare), 80_000 / 84_000, accuracy: 0.0001)
        XCTAssertNil(AgentChatUsage.Tokens(total: 10).newInput, "no output count: no guess")
    }

    func testInkwellZeroAndOneFromRealJSONAreCountsNotBooleans() throws {
        // JSONSerialization's 0 and 1 also pass `is Bool`; they must still count (a fresh window at 0 %, a context of 0).
        let json = #"{"used": 0, "size": 1, "cost": {"amount": 0, "currency": "USD"}, "flag": true}"#
        let update = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        var usage = AgentChatUsage()
        usage.contextUsed = 5
        AgentChatUsageParsing.applyUsageUpdate(update, to: &usage)
        XCTAssertEqual(usage.contextUsed, 0)
        XCTAssertEqual(usage.contextSize, 1)
        XCTAssertEqual(usage.cost, 0)
        let codex = #"{"rateLimits": {"limitId": "codex", "primary": {"usedPercent": 0, "windowDurationMins": 300}, "secondary": {"usedPercent": 1, "windowDurationMins": 10080}}}"#
        let answer = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(codex.utf8)) as? [String: Any])
        XCTAssertEqual(AgentChatUsageParsing.codexRateLimits(answer).first?.meters.map(\.usedPercent), [0, 1])
        XCTAssertNil(AgentChatUsageParsing.codexRateLimits(answer).first?.state, "Codex didn't say: no state is made up")
        let quota = #"{"pools": [{"poolId": "p", "meters": [{"meterId": "m", "usedPercent": 0, "remaining": 37.6, "unit": "USD"}]}]}"#
        let pools = try XCTUnwrap(AgentChatUsageParsing.quotaPools(try JSONSerialization.jsonObject(with: Data(quota.utf8))))
        XCTAssertEqual(pools.first?.meters.first?.usedPercent, 0)
        XCTAssertEqual(pools.first?.meters.first?.remaining, 37.6)
    }

    func testInkwellNoCurrencyIsNeverDollars() {
        var usage = AgentChatUsage()
        AgentChatUsageParsing.applyUsageUpdate(["cost": ["amount": 2.5]], to: &usage)
        XCTAssertEqual(usage.cost, 2.5)
        XCTAssertNil(usage.costCurrency, "no currency reported: none guessed")
        XCTAssertEqual(AgentInkwell.money(2.5, currency: nil), "2.5")
        let meter = AgentInkwell.meterItem(AgentChatUsage.Meter(id: "m", label: "Spend", used: 12.4, limit: 50), poolID: "p", now: Date())
        XCTAssertEqual(meter.value, "12.4 of 50")
        let left = AgentInkwell.meterItem(AgentChatUsage.Meter(id: "b", label: "Balance", remaining: 37.6, unit: "USD"), poolID: "p", now: Date())
        XCTAssertEqual(left.value, "$37.60 left")
        XCTAssertEqual(AgentInkwell.percent(0.996), "99%", "never 100 % before it is")
    }

    func testInkwellOpenCodeThinkingSitsBesideTheAnswer() {
        // OpenCode: total = input + output + thinking + both cache counts.
        let open = AgentChatUsage.Tokens(total: 10_000, input: 1_000, output: 2_000, thought: 3_000, cacheRead: 3_500, cacheWrite: 500)
        XCTAssertEqual(open.shape, .thoughtBesideOutput)
        XCTAssertEqual(open.newInput, 1_000)
        XCTAssertEqual(open.thoughtInsideOutput, false)
        let shown = AgentInkwell.tokens(open, models: [])
        XCTAssertEqual(shown, .init(total: 10_000, cacheRead: 3_500, cacheWrite: 500, newInput: 1_000, answer: 2_000, thinking: 3_000))
        XCTAssertEqual(shown?.addsUp, true)
        // Claude Code and Codex count it in the answer.
        let inside = AgentInkwell.tokens(.init(total: 90_000, input: 2_000, output: 6_000, thought: 1_500, cacheRead: 80_000, cacheWrite: 2_000), models: [])
        XCTAssertEqual(inside?.answer, 4_500)
        XCTAssertEqual(inside?.thinking, 1_500)
        XCTAssertEqual(inside?.addsUp, true)
        // Counts that add up in no known way: nothing derived, the agent's own input count under its own name.
        let odd = AgentChatUsage.Tokens(total: 999, input: 100, output: 50, cacheRead: 10)
        XCTAssertNil(odd.shape)
        XCTAssertNil(odd.newInput)
        XCTAssertNil(odd.cacheShare)
        let asSaid = AgentInkwell.tokens(odd, models: [])
        XCTAssertEqual(asSaid?.parts.map(\.name), ["Read from cache", "Input", "Answer"])
        XCTAssertEqual(asSaid?.addsUp, false, "no bar is drawn of parts that aren't the whole")
        XCTAssertNil(AgentInkwell.tokens(nil, models: []))
    }

    func testInkwellAWokenChatKeepsWhatItKnewUntilTheAgentReportsItAfresh() {
        var before = AgentChatUsage()
        before.contextUsed = 84_000
        before.contextSize = 200_000
        before.cost = 3.12
        before.costCurrency = "USD"
        before.lastTurn = AgentChatUsage.Tokens(total: 900)
        // The new process's first report is only the plan.
        var first = AgentChatUsage()
        first.isSubscription = true
        let shown = first.filled(from: before)
        XCTAssertEqual(shown.contextUsed, 84_000)
        XCTAssertEqual(shown.cost, 3.12)
        XCTAssertEqual(shown.isSubscription, true)
        // Once it reports the context (and later clears the cost), its own values stand.
        var later = first
        later.contextUsed = 90_000
        later.contextSize = 200_000
        later.cost = 0.5
        var carry = before.dropping(whatIsIn: first).dropping(whatIsIn: later)
        XCTAssertEqual(later.filled(from: carry).contextUsed, 90_000)
        later.cost = nil
        carry = carry.dropping(whatIsIn: later)
        XCTAssertNil(later.filled(from: carry).cost, "a part the new agent reported isn't brought back")
        XCTAssertEqual(later.filled(from: carry).lastTurn?.total, 900, "a part it hasn't reported yet still shows")
        // The plan's limits stay until the new one says some, or that none count for this chat (OpenCode, now on a model that isn't Go's).
        before.pools = [.init(id: "opencode-go", label: "Go plan", meters: [.init(id: "monthly", label: "Monthly limit", usedPercent: 100, status: "exceeded")])]
        XCTAssertEqual(first.filled(from: before).pools, before.pools)
        XCTAssertEqual(before.dropping(whatIsIn: first).pools, before.pools)
        first.isSubscription = nil
        before.isSubscription = true
        first.hasNoPools = true
        XCTAssertNil(first.filled(from: before).isSubscription, "a plan doesn't pay for this one")
        XCTAssertNil(before.dropping(whatIsIn: first).isSubscription)
        XCTAssertEqual(first.filled(from: before).pools, [])
        XCTAssertEqual(before.dropping(whatIsIn: first).pools, [])
        XCTAssertFalse(AgentInkwell.items(first, agent: "OpenCode", details: false, offersContextCommand: false, notesMissingLimits: false).contains { $0.title.contains("doesn't report plan limits") })
        // A turn of the new one: the reply from before is the last one only while the chat's total stands.
        let was = AgentChatUsage.Tokens(total: 5_000)
        XCTAssertEqual(carry.afterTurn(total: was, was: was).lastTurn?.total, 900)
        XCTAssertEqual(carry.afterTurn(total: nil, was: nil).lastTurn?.total, 900)
        XCTAssertNil(carry.afterTurn(total: .init(total: 6_000), was: was).lastTurn)
    }

    func testInkwellQuotaAccountAndPromptAnswer() throws {
        let pools = try XCTUnwrap(AgentChatUsageParsing.quotaPools(["pools": [
            ["poolId": "plan", "label": "Plan usage", "meters": [
                ["meterId": "five_hour", "label": "5-hour limit", "usedPercent": 131, "resetsAt": "2030-01-01T10:00:00Z", "status": "ok"],
                ["label": "no id"]]],
            ["label": "no id"],
        ]]))
        XCTAssertEqual(pools.map(\.id), ["plan"])
        XCTAssertEqual(pools[0].meters.count, 1)
        XCTAssertEqual(pools[0].meters[0].usedPercent, 100, "clamped")
        XCTAssertEqual(pools[0].meters[0].resetsAt, ISO8601DateFormatter().date(from: "2030-01-01T10:00:00Z"))
        XCTAssertNil(AgentChatUsageParsing.quotaPools(["nope": 1]))

        let plan = AgentChatUsageParsing.account(["state": "authenticated", "accounts": [
            ["label": "Old", "active": false], ["label": "Claude Max", "active": true, "_meta": ["claudeCode": ["kind": "account"]]]]])
        XCTAssertEqual(plan.label, "Claude Max")
        XCTAssertEqual(plan.isSubscription, true)
        let key = AgentChatUsageParsing.account(["accounts": [["label": "Anthropic API key", "_meta": ["claudeCode": ["kind": "api_key"]]]]])
        XCTAssertEqual(key.isSubscription, false)
        XCTAssertNil(AgentChatUsageParsing.account(["accounts": [["label": "Someone"]]]).isSubscription, "not said: unknown")
        XCTAssertNil(AgentChatUsageParsing.account(["accounts": [["label": "Gone", "active": false]]]).label, "never an inactive account")

        var usage = AgentChatUsage()
        AgentChatUsageParsing.applyPromptAnswer(["stopReason": "end_turn"], to: &usage)
        XCTAssertNil(usage.lastTurn, "an answer without usage changes nothing")
        AgentChatUsageParsing.applyPromptAnswer([
            "usage": ["totalTokens": 900, "inputTokens": 100, "outputTokens": 50, "cachedReadTokens": 700, "cachedWriteTokens": 50],
            "_meta": ["quota": ["model_usage": [["model": "m1", "token_count": ["totalTokens": 800]], ["model": "m2", "token_count": ["totalTokens": 0]]]]],
        ], to: &usage)
        XCTAssertEqual(usage.lastTurn?.total, 900)
        XCTAssertEqual(usage.lastTurnModels.map(\.model), ["m1"], "a model with nothing to report is left out")
        var turn = AgentChatUsage()
        AgentChatUsageParsing.applyPromptAnswer(["usage": ["totalTokens": 900], "_meta": ["quota": ["model_usage": [
            ["model": "small", "token_count": ["totalTokens": 100]], ["model": "large", "token_count": ["totalTokens": 800]]]]]], to: &turn)
        XCTAssertEqual(turn.lastTurnModels.map(\.model), ["large", "small"], "the one that did most first")
        // Claude Code's own `/context` (no model call) answers with zeros: the last real reply stays.
        AgentChatUsageParsing.applyPromptAnswer([
            "usage": ["totalTokens": 0, "inputTokens": 0, "outputTokens": 0, "cachedReadTokens": 0, "cachedWriteTokens": 0],
            "_meta": ["quota": ["model_usage": [[String: Any]]()]],
        ], to: &usage)
        XCTAssertEqual(usage.lastTurn?.total, 900)
        XCTAssertEqual(usage.lastTurnModels.map(\.model), ["m1"])
    }

    /// What of it goes to the phone, in the menu's words.
    func testInkwellForThePhone() {
        var usage = AgentChatUsage()
        usage.accountLabel = "Claude Max"
        usage.isSubscription = true
        usage.pools = [.init(id: "plan", label: "Plan usage", meters: [.init(id: "h", label: "5-hour limit", usedPercent: 31), .init(id: "w", label: "Weekly limit", usedPercent: 100, status: "exceeded")]),
                       .init(id: "extra", label: "Extra usage", meters: [.init(id: "m", label: "Monthly spend limit", used: 12.4, limit: 50, unit: "USD")]),
                       .init(id: "off", label: "Off", description: "Not set up")]
        let sent = RemoteHostUsage.wire(usage, of: .claude)
        XCTAssertEqual(sent.plan, "Claude Max")
        XCTAssertEqual(sent.limits.map(\.id), ["plan", "extra"])
        XCTAssertEqual(sent.limits.flatMap(\.meters).map { $0.line() }, ["31% used", "100% used", "$12.40 of $50.00"])
        XCTAssertEqual(sent.limits.flatMap(\.meters).map { $0.tone() }, [.calm, .out, .calm])
        // What another agent, or one that pays by use, calls its account may be a person's name.
        usage.accountLabel = "Sam"
        XCTAssertNil(RemoteHostUsage.wire(usage, of: .copilot).plan)
        usage.isSubscription = false
        XCTAssertNil(RemoteHostUsage.wire(usage, of: .claude).plan)
        (usage.accountLabel, usage.isSubscription) = ("sam@example.com", true)
        XCTAssertNil(RemoteHostUsage.wire(usage, of: .claude).plan)
    }

    func testInkwellCodexRateLimitsAndTokenUsage() {
        let pools = AgentChatUsageParsing.codexRateLimits(["rateLimits": [
            "limitId": "codex", "planType": "plus",
            "primary": ["usedPercent": 48, "windowDurationMins": 300, "resetsAt": 2_000_000_000],
            "secondary": ["usedPercent": 9, "windowDurationMins": 10_080],
            "credits": ["hasCredits": true, "unlimited": false, "balance": "120"],
        ]])
        XCTAssertEqual(pools.count, 1)
        XCTAssertEqual(pools[0].label, "ChatGPT Plus plan")
        XCTAssertEqual(pools[0].meters.map(\.label), ["5-hour limit", "Weekly limit", "Credits"])
        XCTAssertEqual(pools[0].meters[0].resetsAt, Date(timeIntervalSince1970: 2_000_000_000))
        XCTAssertEqual(pools[0].meters[2].text, "120")
        // As it comes from a real one: with ten decimals.
        func credits(_ balance: String) -> String? {
            AgentChatUsageParsing.codexRateLimits(["rateLimits": ["limitId": "codex", "credits": ["hasCredits": true, "balance": balance]]]).first?.meters.first?.text
        }
        XCTAssertEqual(["1204.5793705000", "12.5000000000", "120.0000000000", "a few"].map(credits), ["1204.58", "12.5", "120", "a few"])
        // An API key's empty answer: no pools.
        XCTAssertTrue(AgentChatUsageParsing.codexRateLimits(["rateLimits": ["limitId": "codex"]]).isEmpty)
        // Several buckets: the main one first.
        let buckets = AgentChatUsageParsing.codexRateLimits(["rateLimitsByLimitId": [
            "zeta": ["limitName": "Zeta model", "primary": ["usedPercent": 1, "windowDurationMins": 10_080]],
            "codex": ["primary": ["usedPercent": 2, "windowDurationMins": 300]],
        ], "rateLimits": ["planType": "pro"]])
        XCTAssertEqual(buckets.map(\.id), ["codex", "zeta"])
        XCTAssertEqual(buckets.map(\.label), ["ChatGPT Pro plan", "Zeta model"])

        // A sparse update changes only what it carries.
        var merged = pools
        AgentChatUsageParsing.mergeCodexRateLimits(["primary": ["usedPercent": 60, "windowDurationMins": 300]], into: &merged)
        XCTAssertEqual(merged[0].meters.map(\.usedPercent), [60, 9, nil])
        XCTAssertEqual(merged[0].label, "ChatGPT Plus plan")

        var usage = AgentChatUsage()
        AgentChatUsageParsing.applyCodexTokenUsage([
            "total": ["totalTokens": 150_000, "inputTokens": 140_000, "cachedInputTokens": 120_000, "outputTokens": 10_000, "reasoningOutputTokens": 4_000],
            "last": ["totalTokens": 61_000, "inputTokens": 60_000, "cachedInputTokens": 50_000, "outputTokens": 1_000, "reasoningOutputTokens": 0],
            "modelContextWindow": 258_000,
        ], to: &usage)
        XCTAssertEqual(usage.contextUsed, 61_000)
        XCTAssertEqual(usage.contextSize, 258_000)
        XCTAssertEqual(usage.chatTotal?.thought, 4_000)
        XCTAssertEqual(usage.chatTotal?.newInput, 20_000)
        XCTAssertNil(usage.cost, "Codex reports no cost, so none shows")
        XCTAssertEqual(AgentChatUsageParsing.windowName(60), "1-hour limit")
        XCTAssertEqual(AgentChatUsageParsing.windowName(2_880), "2-day limit")
        XCTAssertEqual(AgentChatUsageParsing.windowName(nil), "Limit")
    }

    // MARK: Clients against the fake agent

    func testInkwellACPClientReportsContextCostTurnAndLimits() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(["--usage"], scratch: scratch)
        // Asked once the session exists: the plan's limits and the account.
        let asked = await waitUntil { (self.lastUsage(log)?.pools.count ?? 0) == 2 && self.lastUsage(log)?.accountLabel != nil }
        XCTAssertTrue(asked, "\(log.events)")
        XCTAssertEqual(lastUsage(log)?.isSubscription, true)
        XCTAssertEqual(lastUsage(log)?.pools.first?.meters.first?.usedPercent, 31)

        try await ask(client, "inkwell")
        let counted = await waitUntil { self.lastUsage(log)?.lastTurn != nil && log.turnEnds.count == 1 }
        XCTAssertTrue(counted)
        let usage = try XCTUnwrap(lastUsage(log))
        XCTAssertEqual(usage.contextUsed, 84_000)
        XCTAssertEqual(usage.contextSize, 200_000)
        XCTAssertEqual(usage.cost, 3.12)
        XCTAssertEqual(usage.lastTurn?.cacheRead, 80_000)
        XCTAssertEqual(usage.lastTurn?.thought, 1_500)
        XCTAssertEqual(usage.lastTurnModels.map(\.model), ["fake-large", "fake-small"])
        XCTAssertEqual(usage.chatTotal?.total, 1_210_000)
        XCTAssertEqual(usage.chatTotalModels.map(\.model), ["fake-large", "fake-small"])
        XCTAssertEqual(usage.pools.first?.meters.first?.usedPercent, 40, "the pushed update replaced the limits")
        // The usage arrives before the turn's end (the same ordered stream).
        let usageIndex = try XCTUnwrap(log.events.lastIndex { if case .usage = $0 { true } else { false } })
        let endIndex = try XCTUnwrap(log.events.lastIndex { if case .turnEnded = $0 { true } else { false } })
        XCTAssertLessThan(usageIndex, endIndex)
        await client.close()
    }

    func testInkwellACPClientWithoutQuotaAsksNothing() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        try await ask(client, "inkwell")
        _ = await waitUntil { self.lastUsage(log)?.lastTurn != nil }
        let usage = try XCTUnwrap(lastUsage(log))
        XCTAssertEqual(usage.contextUsed, 84_000)
        XCTAssertTrue(usage.pools.isEmpty, "an agent without `quota` has no limits to show")
        XCTAssertNil(usage.accountLabel)
        await client.close()
    }

    func testInkwellCodexClientReportsTokensAndPlanLimits() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, ["--usage"], scratch: scratch)
        let read = await waitUntil { self.lastUsage(log)?.pools.isEmpty == false }
        XCTAssertTrue(read, "\(log.events)")
        XCTAssertEqual(lastUsage(log)?.pools.first?.meters.map(\.usedPercent), [48, 9])
        try await ask(client, "inkwell")
        let counted = await waitUntil { self.lastUsage(log)?.contextUsed == 61_000 && self.lastUsage(log)?.pools.first?.meters.first?.usedPercent == 55 && self.lastUsage(log)?.days.isEmpty == false }
        XCTAssertTrue(counted, "\(log.events)")
        let usage = try XCTUnwrap(lastUsage(log))
        XCTAssertEqual(usage.contextSize, 258_000, "another thread's numbers are not this chat's")
        XCTAssertEqual(usage.chatTotal?.total, 150_000)
        XCTAssertEqual(usage.pools.first?.meters.map(\.usedPercent), [55, 9])
        XCTAssertEqual(usage.isSubscription, true)
        XCTAssertEqual(usage.days.map(\.tokens), [2_000_000, 8_300_000, 4_200_000])
        // The thread is new: all of its tokens are the first reply's. The second one's are what it added.
        _ = await waitUntil { self.lastUsage(log)?.lastTurn != nil }
        XCTAssertEqual(lastUsage(log)?.lastTurn, usage.chatTotal)
        try await ask(client, "inkwell again")
        _ = await waitUntil { self.lastUsage(log)?.lastTurn?.total == 61_000 }
        XCTAssertEqual(lastUsage(log)?.chatTotal?.total, 211_000)
        XCTAssertEqual(lastUsage(log)?.lastTurn, .init(total: 61_000, input: 60_000, output: 1_000, thought: 300, cacheRead: 50_000, cacheWrite: 0))
        // One that used none leaves it.
        try await ask(client, "hello")
        _ = await waitUntil { log.turnEnds.count == 3 }
        XCTAssertEqual(lastUsage(log)?.lastTurn?.total, 61_000)
        await client.close()
    }

    // MARK: The menu's words

    func testInkwellMenuShowsOnlyWhatTheAgentReported() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var usage = AgentChatUsage()
        XCTAssertFalse(AgentInkwell.hasSomethingToShow(usage))
        usage.contextUsed = 84_000
        usage.contextSize = 200_000
        XCTAssertTrue(AgentInkwell.hasSomethingToShow(usage))
        var items = AgentInkwell.items(usage, agent: "OpenCode", details: false, offersContextCommand: false, now: now)
        XCTAssertEqual(items.map(\.title), ["Context", "84k of 200k tokens", "OpenCode doesn't report plan limits."])
        XCTAssertEqual(items[1].value, "42% full")
        XCTAssertFalse(items.contains { $0.id == AgentInkwell.detailsID }, "no tokens reported: no such row")

        // Paying per token: the cost shows up front.
        usage.cost = 0.18
        usage.costCurrency = "USD"
        items = AgentInkwell.items(usage, agent: "OpenCode", details: false, offersContextCommand: false, now: now)
        XCTAssertTrue(items.contains { $0.id == "aere.agentPane.usage.cost" && $0.value == "$0.18" })

        // A plan: limits up front, the API-rate price only under Tokens.
        usage.isSubscription = true
        usage.cost = 3.12
        usage.pools = [AgentChatUsage.Pool(id: "plan", label: "Plan usage", meters: [
            AgentChatUsage.Meter(id: "five_hour", label: "5-hour limit", usedPercent: 31, resetsAt: now.addingTimeInterval(3 * 3600)),
            AgentChatUsage.Meter(id: "opus", label: "Opus weekly", usedPercent: 97, status: "warning")])]
        usage.lastTurn = AgentChatUsage.Tokens(total: 90_000, input: 2_000, output: 6_000, thought: 1_500, cacheRead: 80_000, cacheWrite: 2_000)
        items = AgentInkwell.items(usage, agent: "Claude Code", details: false, offersContextCommand: true, now: now)
        XCTAssertFalse(items.contains { $0.id == "aere.agentPane.usage.cost" })
        XCTAssertFalse(items.contains { $0.title.contains("doesn't report plan limits") })
        let five = items.first { $0.id == "aere.agentPane.usage.plan.five_hour" }
        XCTAssertEqual(five?.fraction, 0.31)
        XCTAssertTrue(five?.value?.hasPrefix("31% used · resets ") == true, five?.value ?? "")
        XCTAssertEqual(items.first { $0.id == "aere.agentPane.usage.plan.opus" }?.tone, .accent)
        // Folded: the row says how many, and what is in it is there for the unfolding.
        XCTAssertEqual(items.last?.id, AgentInkwell.contextCommandID)
        let fold = items.first { $0.id == AgentInkwell.detailsID }
        XCTAssertEqual(fold?.title, "Tokens")
        XCTAssertEqual(fold?.value, "90k")
        XCTAssertEqual(fold?.isOn, false)
        XCTAssertFalse(items.contains { $0.title.contains("API rates") })

        items = AgentInkwell.items(usage, agent: "Claude Code", details: true, offersContextCommand: true, now: now)
        XCTAssertEqual(items.first { $0.id == AgentInkwell.detailsID }?.isOn, true)
        let said = items.compactMap(\.usage).first
        XCTAssertEqual(said?.spans, [.reply], "no running total reported: none shown")
        XCTAssertEqual(said?.reply?.parts.map(\.count), [80_000, 2_000, 2_000, 4_500, 1_500])
        XCTAssertEqual(said?.atRates, "$3.12")
        XCTAssertNil(said?.spent)
        XCTAssertFalse(AgentInkwell.items(usage, agent: "Claude Code", details: true, offersContextCommand: false, now: now)
            .contains { $0.id == AgentInkwell.contextCommandID })

        // The whole chat's, once that is asked for.
        usage.chatTotal = AgentChatUsage.Tokens(total: 1_210_000)
        items = AgentInkwell.items(usage, agent: "Claude Code", details: true, span: .whole, offersContextCommand: false, now: now)
        XCTAssertEqual(items.first { $0.id == AgentInkwell.detailsID }?.value, "1.21M")
        // An agent that says one number alone has nothing to unfold.
        (usage.lastTurn, usage.cost) = (nil, nil)
        items = AgentInkwell.items(usage, agent: "X", details: true, offersContextCommand: false, now: now)
        XCTAssertFalse(items.contains { $0.id == AgentInkwell.detailsID })
        XCTAssertEqual(items.first { $0.id == "aere.agentPane.usage.total" }?.value, "1.21M")
    }

    /// What is unfolded says it all to VoiceOver, switches whose tokens it shows, and fits from the narrowest menu on.
    func testTheTokensUnfolded() throws {
        var usage = AgentChatUsage()
        usage.isSubscription = true
        usage.cost = 4.82
        usage.costCurrency = "USD"
        usage.lastTurn = .init(total: 90_000, input: 2_000, output: 6_000, thought: 1_500, cacheRead: 80_000, cacheWrite: 2_000)
        usage.chatTotal = .init(total: 1_210_000, input: 1_180_000, output: 30_000, cacheRead: 1_100_000, cacheWrite: 60_000)
        usage.chatTotalModels = [.init(model: "fake-large", tokens: .init(total: 1_200_000)), .init(model: "fake-small", tokens: .init(total: 10_000))]
        usage.days = (1...14).map { .init(date: String(format: "2026-12-%02d", $0), tokens: $0 * 1_000) }
        let said = AgentInkwell.report(usage, of: "claude"), view = AgentUsageDetailsView()
        view.show(said, span: .reply)
        let reply = view.words
        for word in ["80k", "2k", "4.5k", "1.5k", "$4.82"] { XCTAssertTrue(reply.contains(word), "\(word) in \(reply)") }
        view.show(said, span: .whole)
        let whole = view.words
        for word in ["1.1M", "60k", "20k", "30k", "fake-large", "fake-small"] { XCTAssertTrue(whole.contains(word), "\(word) in \(whole)") }
        XCTAssertNotEqual(reply, whole)
        for width in [CGFloat(240), 300, 340, 420] {
            let height = view.height(forWidth: width)
            XCTAssertGreaterThan(height, 100)
            view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            view.layoutSubtreeIfNeeded()
            for button in view.subviews.compactMap({ $0 as? AgentUsageSpanButton }) {
                XCTAssertTrue(view.bounds.contains(button.frame), "\(button.frame) in \(view.bounds)")
            }
        }
    }

    /// As tall folded as without it, and a press on the row makes the room.
    func testTheTokensRowUnfoldsInItsMenu() {
        var usage = AgentChatUsage()
        (usage.contextUsed, usage.contextSize) = (84_000, 200_000)
        usage.lastTurn = .init(total: 90_000, input: 2_000, output: 6_000, thought: 1_500, cacheRead: 80_000, cacheWrite: 2_000)
        func menu(_ isOpen: Bool) -> AgentPaneMenuView { AgentPaneMenuView(name: "usage", items: AgentInkwell.items(usage, agent: "OpenCode", details: isOpen, offersContextCommand: false)) }
        let folded = menu(false), open = menu(true)
        XCTAssertGreaterThan(open.height(forWidth: 340), folded.height(forWidth: 340) + 60)
        for menu in [folded, open] {
            menu.frame = NSRect(x: 0, y: 0, width: 340, height: menu.height(forWidth: 340))
            menu.layoutSubtreeIfNeeded()
        }
    }

    private func headerPane(width: CGFloat, inTab: Bool, name: String, status: String) -> AgentPaneView {
        let pane = AgentPaneView(frame: NSRect(x: 0, y: 0, width: width, height: 700))
        pane.isInTab = inTab
        pane.mode = .chat
        pane.offersHistory = true
        pane.title = name
        pane.status = status
        var usage = AgentChatUsage()
        usage.contextUsed = 84_000
        usage.contextSize = 200_000
        pane.usageButton.show(usage)
        pane.layoutSubtreeIfNeeded()
        return pane
    }

    /// (2026-12-25) One row everywhere: the chat's name, the ring and the buttons. No folder and no state.
    func testTheHeaderIsOneRowAndALongNameGivesWay() {
        let long = String(repeating: "A very long name ", count: 8)
        for (inTab, width, name) in [(true, CGFloat(1_300), "Fix the export button"), (true, 640, long), (true, 480, long), (false, 440, long), (false, 340, long)] {
            let pane = headerPane(width: width, inTab: inTab, name: name, status: "working · 1:24")
            let title = pane.titleLabel.convert(pane.titleLabel.bounds, to: pane)
            let buttons: [NSView] = [pane.usageButton, pane.historyButton, pane.placementButton, pane.newChatButton, pane.closeButton]
            let row = [title] + buttons.map(\.frame), middle: CGFloat = inTab ? 28 : 25
            for (a, b) in zip(row, row.dropFirst()) { XCTAssertLessThanOrEqual(a.maxX, b.minX, "\(width): \(a) then \(b)") }
            XCTAssertTrue(buttons.allSatisfy { !$0.isHidden && abs($0.frame.midY - middle) <= 1 }, "\(row)")
            XCTAssertLessThanOrEqual(pane.closeButton.frame.maxX, width)
            XCTAssertGreaterThan(title.width, 100, "\(width)")
            XCTAssertEqual(pane.transcript.frame.minY, inTab ? 56 : 50, "the chat starts right under it")
            XCTAssertEqual(pane.accessibilityValue() as? String, "working · 1:24", "VoiceOver says the state")
            if inTab { XCTAssertEqual(pane.transcript.frame.width, width, "as wide as the tab") }
        }
    }

    /// (2026-12-25) A small window squeezes the pane under its own smallest width: the ring and the name lay on the logo.
    func testNothingInTheHeaderLiesOnTheLogoInASqueezedPane() {
        for (width, showsRing, showsName) in [(CGFloat(280), true, true), (230, false, true), (183, false, false)] {
            let pane = headerPane(width: width, inTab: false, name: "Fix the export button", status: "")
            pane.headerLogo.logo = AgentBrandLogo.forAgent("claude")
            pane.needsLayout = true
            pane.layoutSubtreeIfNeeded()
            XCTAssertEqual(pane.usageButton.isHidden, !showsRing, "\(width)")
            XCTAssertEqual(pane.nameView.isHidden, !showsName, "\(width)")
            XCTAssertFalse(pane.headerLogo.isHidden)
            let row = ([pane.headerLogo, pane.nameView, pane.usageButton, pane.historyButton] as [NSView]).filter { !$0.isHidden }.map(\.frame)
            for (a, b) in zip(row, row.dropFirst()) { XCTAssertLessThanOrEqual(a.maxX, b.minX, "\(width): \(a) then \(b)") }
        }
    }

    /// (2026-12-29) A chat's folders are in the + menu: the message box stands at the bottom of the pane.
    func testNothingIsUnderTheMessageBox() {
        for (inTab, width) in [(true, CGFloat(1_300)), (false, 440), (false, 340)] {
            let pane = headerPane(width: width, inTab: inTab, name: "Fix the export button", status: "")
            XCTAssertGreaterThanOrEqual(pane.composerCard.frame.maxY, pane.bounds.height - 30)
            XCTAssertLessThanOrEqual(pane.composerCard.frame.maxY, pane.bounds.height)
        }
    }

    /// While a name is on its way a pen stands for it.
    func testANameOnItsWayIsAPen() {
        let pane = headerPane(width: 440, inTab: false, name: "Claude Code", status: "")
        let chat = NSObject()
        pane.nameView.show("Fix the export button", isNaming: true, of: ObjectIdentifier(chat))
        XCTAssertTrue(pane.titleLabel.isHidden)
        pane.nameView.show("Export button fix", of: ObjectIdentifier(chat))
        XCTAssertFalse(pane.titleLabel.isHidden)
        XCTAssertEqual(pane.titleLabel.stringValue, "Export button fix")
    }

    func testTheFourChoicesSayLessBeforeTheyGoOnToASecondLine() {
        let box = AgentPaneComposerView(frame: .zero)
        box.agentButton.logo = AgentBrandLogo.forAgent("claude")
        let pills = [box.agentButton, box.modelButton, box.permissionButton, box.optionsButton]
        func offer(_ agent: String, _ model: String, _ permission: String, thinking: String?) {
            for (pill, title) in zip(pills, [agent, AgentPaneController.shortName(model), permission, "Think: \(thinking ?? "")"]) {
                pill.isHidden = false
                pill.title = title
            }
            box.modelButton.shortTitle = AgentPaneController.shortModel(model)
            box.optionsButton.shortTitle = thinking.map(AgentPaneController.shortLevel)
            box.optionsButton.isHidden = thinking == nil
        }
        func shown(_ width: CGFloat) -> (short: [Bool], lines: Int, height: CGFloat) {
            box.frame.size = NSSize(width: width, height: box.height(forWidth: width))
            box.needsLayout = true
            box.layoutSubtreeIfNeeded()
            let shown = pills.filter { !$0.isHidden }
            for (a, b) in zip(shown, shown.dropFirst()) where a.frame.minY == b.frame.minY { XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX) }
            let action: NSView = box.isTurnRunning ? (box.offersSendWhileRunning ? box.sendButton : box.stopButton) : box.sendButton
            for pill in shown where pill.frame.maxY > action.frame.minY { XCTAssertLessThanOrEqual(pill.frame.maxX, action.frame.minX, "\(width)") }
            return (shown.map(\.isShort), Set(shown.map(\.frame.minY)).count, box.frame.height)
        }
        /// Only the model's name may be cut, and never under 64 pt.
        func assertWhole(_ width: CGFloat, _ message: String) {
            for pill in pills where !pill.isHidden {
                let natural = pill.width(short: pill.isShort, tight: pill.isTight)
                let least = pill === box.modelButton ? min(64, natural) : natural
                XCTAssertGreaterThanOrEqual(pill.frame.width, least - 0.5, "\(message), \(pill.title) at \(width)")
            }
        }
        offer("Claude Code", "Opus 4.5", "Auto", thinking: "high")
        let wide = shown(620)
        XCTAssertEqual(wide.short, [false, false, false, false])
        let full = pills.reduce(0) { $0 + $1.width(short: false) } + 100
        XCTAssertEqual(shown(full - 18).short, [false, false, false, true], "first the thinking level alone")
        let beside = shown(340)
        XCTAssertEqual(beside.short, [true, false, false, true], "then the agent's logo alone")
        XCTAssertEqual(beside.lines, 1)
        XCTAssertEqual(beside.height, wide.height)

        // The pane's usual width is 360, its box 340: one line for each agent, the model's provider and then its end give way.
        for (agent, model, thinking) in [("Claude Code", "Default (recommended)", "default"), ("Codex", "GPT-6.3-Astra", "low"),
                                         ("Codex", "GPT-6.3-Astra", "medium"), ("Antigravity", "Gemini Neon", "high")] {
            offer(agent, model, "Auto", thinking: thinking)
            XCTAssertEqual(shown(340).lines, 1, "\(agent), \(thinking)")
        }
        // Asking each time is an everyday choice too.
        offer("Claude Code", "Default (recommended)", "Manual", thinking: "default")
        XCTAssertEqual(shown(340).lines, 1)
        box.isTurnRunning = true
        box.offersSendWhileRunning = true
        XCTAssertEqual(shown(340).lines, 1, "with Send beside Stop they stand closer together")
        assertWhole(340, "with Send")
        XCTAssertTrue(box.modelButton.isTight)
        box.permissionButton.isBusy = true
        XCTAssertEqual(shown(340).lines, 1, "a choice that is changing doesn't make the box jump")
        box.permissionButton.isBusy = false
        box.offersSendWhileRunning = false
        box.isTurnRunning = false
        let long = "OpenCode / MiMo-V2.6-Flash Preview"
        XCTAssertEqual(AgentPaneController.shortModel(long), "MiMo-V2.6-Flash Preview")
        offer("OpenCode", long, "Build", thinking: nil)
        XCTAssertEqual(shown(340).lines, 1)
        XCTAssertEqual(box.modelButton.isShort, true)
        XCTAssertEqual(shown(620).short, [false, false, false], "with room, all the words")

        let offers: [(String, String, String, String?)] = [("Claude Code", "Opus 4.5", "Auto", "high"), ("Codex", "GPT-6.3-Astra", "Auto", "medium"),
                                                           ("Claude Code", "Default (recommended)", "Manual", "default"),
                                                           ("OpenCode", long, "Build", nil), ("OpenCode", long, "Ask first", "high")]
        for (agent, model, permission, thinking) in offers {
            offer(agent, model, permission, thinking: thinking)
            for width in stride(from: CGFloat(260), through: 700, by: 4) {
                let idle = shown(width)
                assertWhole(width, "idle")
                XCTAssertLessThanOrEqual(idle.lines, 2, "\(agent) at \(width)")
                if idle.lines == 2 { XCTAssertTrue(box.agentButton.isShort && box.modelButton.isShort, "a second line has the short words too") }
                // While the agent works, Send comes beside Stop with the first letter: nothing else may move.
                box.isTurnRunning = true
                let empty = shown(width)
                assertWhole(width, "working")
                let places = pills.map(\.frame)
                box.offersSendWhileRunning = true
                let typed = shown(width)
                XCTAssertEqual(typed.short, empty.short, "\(width)")
                XCTAssertEqual(pills.map(\.frame), places, "\(width)")
                XCTAssertEqual(typed.height, empty.height, "\(width)")
                XCTAssertEqual(empty.height, idle.height, "\(agent) at \(width): the same height before the turn")
                box.offersSendWhileRunning = false
                box.isTurnRunning = false
            }
        }
        offer("Claude Code", "Opus 4.5", "A permission with a very long name", thinking: "a level with a very long name")
        XCTAssertEqual(shown(260).lines, 2, "never a third line")
        XCTAssertEqual(box.optionsButton.title, "Think: a level with a very long name", "VoiceOver has the whole words")
    }

    func testInkwellUsageMenuIsAsTallAsItsRows() {
        var usage = AgentChatUsage()
        usage.contextUsed = 84_000
        usage.contextSize = 200_000
        usage.isSubscription = true
        usage.cost = 3
        usage.pools = [AgentChatUsage.Pool(id: "plan", label: "Plan usage", meters: ["5-hour limit", "Weekly limit", "Fable, weekly"].map {
            AgentChatUsage.Meter(id: $0, label: $0, usedPercent: 3)
        })]
        usage.lastTurn = AgentChatUsage.Tokens(total: 90_000, input: 2_000, output: 6_000, thought: 1_500, cacheRead: 80_000, cacheWrite: 2_000)
        let items = AgentInkwell.items(usage, agent: "Claude Code", details: true, offersContextCommand: true)
        XCTAssertGreaterThan(AgentPaneMenuView(name: "usage", items: items).height(forWidth: 340), AgentPaneMenuView.maxHeight)
        XCTAssertLessThanOrEqual(AgentPaneMenuView(name: "options", items: items).height(forWidth: 340), AgentPaneMenuView.maxHeight + 10)
    }

    /// Whole at its own height, so a Mac that always shows scroll bars draws none; and VoiceOver reaches a row's own button.
    func testAMenuIsAsTallAsItsRowsAndItsButtonIsAnAction() throws {
        var row = AgentPaneMenuItem(kind: .choice, id: "ask", title: "Ask for approval", detail: "Asks", isOn: true)
        row.use = "Use for new chats"
        let menu = AgentPaneMenuView(name: "permissions", items: [.heading("What it may do"), row, .init(kind: .choice, id: "auto", title: "Auto")])
        menu.frame = NSRect(x: 0, y: 0, width: menu.preferredWidth, height: menu.height(forWidth: menu.preferredWidth))
        menu.layoutSubtreeIfNeeded()
        let rows = try XCTUnwrap(menu.row("ask")?.superview), room = try XCTUnwrap(rows.enclosingScrollView)
        XCTAssertLessThanOrEqual(rows.frame.height, room.contentView.bounds.height)

        // Too narrow for the words and the button side by side: it goes up beside the title.
        let ask = try XCTUnwrap(menu.row("ask"))
        XCTAssertFalse(ask.liftsButton)
        ask.setFrameSize(NSSize(width: 160, height: ask.frame.height))
        XCTAssertTrue(ask.liftsButton)

        var pressed: [String] = []
        menu.onUse = { pressed.append($0.id) }
        let actions = try XCTUnwrap(menu.row("ask")?.accessibilityCustomActions())
        XCTAssertEqual(actions.map(\.name), ["Use for new chats"])
        XCTAssertEqual(actions[0].handler?(), true)
        XCTAssertEqual(pressed, ["ask"])
        XCTAssertNil(menu.row("auto")?.accessibilityCustomActions())
    }

    func testInkwellFormatting() {
        XCTAssertEqual(AgentInkwell.count(950), "950")
        XCTAssertEqual(AgentInkwell.count(1_500), "1.5k")
        XCTAssertEqual(AgentInkwell.count(2_000), "2k")
        XCTAssertEqual(AgentInkwell.count(84_000), "84k")
        XCTAssertEqual(AgentInkwell.count(1_210_000), "1.21M")
        XCTAssertEqual(AgentInkwell.percent(0.004), "<1%")
        XCTAssertEqual(AgentInkwell.percent(0.42), "42%")
        XCTAssertEqual(AgentInkwell.money(3.126, currency: "USD"), "$3.13")
        XCTAssertEqual(AgentInkwell.money(0.004, currency: "USD"), "$0.004")
        XCTAssertEqual(AgentInkwell.money(12, currency: "credits"), "12 credits")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // Fri 2027-01-15 00:00 PT
        XCTAssertNil(AgentInkwell.resets(now.addingTimeInterval(-1), now: now, calendar: calendar), "a past reset says nothing")
        XCTAssertEqual(AgentInkwell.resets(now.addingTimeInterval(4 * 3600 + 600), now: now, calendar: calendar), "resets 4:10 AM")
        XCTAssertEqual(AgentInkwell.resets(now.addingTimeInterval(3 * 86400 + 9 * 3600), now: now, calendar: calendar), "resets Mon 9 AM")
        XCTAssertEqual(AgentInkwell.resets(now.addingTimeInterval(7 * 86400 + 9 * 3600), now: now, calendar: calendar), "resets Jan 22", "not the coming Friday")
        XCTAssertEqual(AgentInkwell.resets(now.addingTimeInterval(4 * 3600 - 1), now: now, calendar: calendar), "resets 4 AM", "a second early is the hour")
        XCTAssertEqual(AgentInkwell.tone(0.5), .ink)
        XCTAssertEqual(AgentInkwell.tone(0.85), .warningText)
        XCTAssertEqual(AgentInkwell.tone(0.96), .accent)
    }
    // MARK: Antigravity

    /// (2026-12-18) agy 1.6.0's real `/usage` answer over ACP (Mac mini probe): one pool per model group, used = 100 − left.
    func testInkwellAntigravityUsageAnswerBecomesLimits() throws {
        let answer = "### Session\n- Context: 0 / 1048576 tokens (0%)\n- Total tokens: 0\n\n### Quota\n- **Gemini Models**\n"
            + "  - Weekly Limit Remaining: 74% (resets 2026-12-21 13:01 PST)\n  - Five Hour Limit Remaining: 96% (resets 2026-12-18 15:24 PST)\n"
            + "- **Claude and GPT models**\n  - Weekly Limit Remaining: 100%\n  - Five Hour Limit Remaining: 0%"
        let pools = try XCTUnwrap(AgentChatUsageParsing.antigravityQuota(answer))
        XCTAssertEqual(pools.map(\.label), ["Gemini Models", "Claude and GPT models"])
        XCTAssertEqual(pools[0].meters.map(\.label), ["Weekly limit", "5-hour limit"])
        XCTAssertEqual(pools[0].meters.map(\.usedPercent), [26, 4])
        let reset = try XCTUnwrap(pools[0].meters[0].resetsAt)
        // 13:01 PST = 21:01 UTC.
        XCTAssertEqual(reset.timeIntervalSince1970, 1_797_886_860, accuracy: 1)
        XCTAssertNil(pools[1].meters[0].resetsAt)
        XCTAssertEqual(pools[1].meters.map(\.usedPercent), [0, 100])
        XCTAssertEqual(pools[1].meters[1].status, "exceeded")
        XCTAssertEqual(pools[1].state, "exhausted")
        XCTAssertNil(pools[0].state)
        // The Session section's bullets never become limits; an answer with no quota section, or junk, shows nothing.
        XCTAssertNil(AgentChatUsageParsing.antigravityQuota("### Session\n- Context: 0 / 1048576 tokens (0%)"))
        XCTAssertNil(AgentChatUsageParsing.antigravityQuota("### Quota\n- **Gemini**\n  - Weekly: lots"))
        XCTAssertNil(AgentChatUsageParsing.antigravityQuota(""))
        // The plan's name comes from session/new's _meta.
        XCTAssertEqual(AgentChatUsageParsing.antigravityTier(["_meta": ["antigravity": ["tier": ["name": "Google AI Pro", "id": "g1-pro-tier"]]]]),
                       "Google AI Pro")
        XCTAssertNil(AgentChatUsageParsing.antigravityTier([:]))
        var usage = AgentChatUsage()
        usage.pools = pools
        let items = AgentInkwell.items(usage, agent: "Antigravity", details: false, offersContextCommand: false)
        XCTAssertTrue(items.contains { $0.title == "Gemini Models" })
    }
    /// (2026-12-19) Antigravity before 1.5.31 has no `/usage`: the menu says so and offers its own updater instead of
    /// "doesn't report plan limits"; versions compare as numbers.
    func testInkwellTooOldAntigravityOffersAnUpdate() {
        XCTAssertEqual(AgentAntigravityRuntime.isOlder("1.5.29", than: "1.5.31"), true)
        XCTAssertEqual(AgentAntigravityRuntime.isOlder("1.5.31", than: "1.5.31"), false)
        XCTAssertEqual(AgentAntigravityRuntime.isOlder("1.6.0", than: "1.5.31"), false)
        XCTAssertEqual(AgentAntigravityRuntime.isOlder("1.10.0", than: "1.9.9"), false)
        XCTAssertEqual(AgentAntigravityRuntime.isOlder("2", than: "1.5.31"), false)
        XCTAssertNil(AgentAntigravityRuntime.isOlder(nil, than: "1.5.31"))
        XCTAssertNil(AgentAntigravityRuntime.isOlder("beta", than: "1.5.31"))
        XCTAssertEqual(AgentAntigravityRuntime.isOlder(AgentAntigravityRuntime.version, than: AgentAntigravityRuntime.usageVersion), false,
                       "Aere's own copy must be new enough to report plan limits")
        let old = AgentInkwell.items(AgentChatUsage(), agent: "Antigravity", details: false, offersContextCommand: false, tooOldForLimits: "1.5.29")
        XCTAssertTrue(old.contains { $0.title == "Antigravity 1.5.29 doesn't report plan limits. A newer one does." })
        XCTAssertTrue(old.contains { $0.id == AgentInkwell.updateAgentID && $0.title == "Update Antigravity" })
        XCTAssertFalse(old.contains { $0.title.hasSuffix("doesn't report plan limits.") })
        // While (and after) an update runs, the menu says so instead of offering it again.
        let updating = AgentInkwell.items(AgentChatUsage(), agent: "Antigravity", details: false, offersContextCommand: false,
                                          tooOldForLimits: "1.5.29", updateNote: "Updating Antigravity…")
        XCTAssertTrue(updating.contains { $0.title == "Updating Antigravity…" })
        XCTAssertFalse(updating.contains { $0.id == AgentInkwell.updateAgentID })
        let unknown = AgentInkwell.items(AgentChatUsage(), agent: "Antigravity", details: false, offersContextCommand: false, tooOldForLimits: "")
        XCTAssertTrue(unknown.contains { $0.title.hasPrefix("This version of Antigravity") })
        let current = AgentInkwell.items(AgentChatUsage(), agent: "Antigravity", details: false, offersContextCommand: false)
        XCTAssertFalse(current.contains { $0.id == AgentInkwell.updateAgentID })
        XCTAssertTrue(current.contains { $0.title == "Antigravity doesn't report plan limits." })
    }
    /// (2026-12-20) "Update Antigravity" counts as running from the moment it's pressed (before its Task starts), so a
    /// second press, or Settings' Update, is refused instead of starting it twice.
    func testAgentUpdateCountsAsRunningOnceBegun() async {
        AgentUpdates.end(.antigravity)
        defer { AgentUpdates.end(.antigravity) }
        XCTAssertTrue(AgentUpdates.begin(.antigravity))
        XCTAssertTrue(AgentUpdates.running.contains(.antigravity))
        XCTAssertFalse(AgentUpdates.begin(.antigravity), "a second press must not start it again")
        do {
            _ = try await AgentUpdates.run(.antigravity, name: "Antigravity")
            XCTFail("an update already begun must refuse another")
        } catch {
            XCTAssertEqual(error as? AgentUpdater.Failure, .alreadyUpdating("Antigravity"))
        }
        XCTAssertTrue(AgentUpdates.running.contains(.antigravity), "the refused run must leave the first one running")
        AgentUpdates.end(.antigravity)
        XCTAssertFalse(AgentUpdates.running.contains(.antigravity))
        XCTAssertTrue(AgentUpdates.begin(.antigravity))
    }
    /// (2026-12-19) Every agent updates with its own updater (the person's copy), and says how it went in one line.
    func testAgentUpdaterRunsEachHarnessOwnUpdater() async throws {
        XCTAssertEqual(AgentUpdater.ownCommand(.claude), ["update"])
        XCTAssertEqual(AgentUpdater.ownCommand(.codex), ["update"])
        XCTAssertEqual(AgentUpdater.ownCommand(.antigravity), ["update"])
        XCTAssertEqual(AgentUpdater.ownCommand(.copilot), ["update"])
        XCTAssertEqual(AgentUpdater.ownCommand(.opencode), ["upgrade"])
        XCTAssertEqual(AgentUpdater.lastLine("Checking…\n\u{1B}[32mClaude Code is up to date (2.1.345)\u{1B}[0m\n\n"),
                       "Claude Code is up to date (2.1.345)")
        XCTAssertNil(AgentUpdater.lastLine("\n  \n"))
        XCTAssertEqual(AgentUpdater.lastLine("┌  Upgrade\n│  Using method: curl\n└  Done\n"), "Done")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = folder.appendingPathComponent("agy")
        try "#!/bin/sh\n[ \"$1\" = update ] || exit 9\necho Downloading\necho 'Update successful!'\n".write(to: good, atomically: true, encoding: .utf8)
        let bad = folder.appendingPathComponent("opencode")
        try "#!/bin/sh\necho 'Install anyways?' >&2\nexit 1\n".write(to: bad, atomically: true, encoding: .utf8)
        for file in [good, bad] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        let env = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        let said = try await AgentUpdater.update(.antigravity, name: "Antigravity",
                                                 program: AgentToolsProgram(executable: good, environment: env), loginPath: nil)
        XCTAssertEqual(said, "Antigravity is up to date.")
        do {
            _ = try await AgentUpdater.update(.opencode, name: "OpenCode", program: AgentToolsProgram(executable: bad, environment: env), loginPath: nil)
            XCTFail("a failing updater must throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "OpenCode's updater stopped: Install anyways?")
        }
    }

    /// Bug class (2026-12-27): "Please restart agy", which nobody can do in Aere, and an updater's advice that nobody reads.
    func testAnUpdatersWordsShowOnlyWhenItLeftSomethingToDo() {
        for line in ["✓ Update successful! Please restart agy.", "Updated to 2.1.358", ""] {
            XCTAssertEqual(AgentUpdater.outcome(line, name: "Antigravity", hasChanged: true), "Antigravity is up to date.", line)
        }
        for line in ["Claude Code is up to date (2.1.345)", "Update successful!", "opencode upgrade skipped: 2.6.7 is already installed", "└  Done", ""] {
            XCTAssertEqual(AgentUpdater.outcome(line, name: "Codex", hasChanged: false), "Codex is up to date.", line)
        }
        let advice = "Installed with Homebrew. To update, run: brew upgrade claude-code"
        XCTAssertEqual(AgentUpdater.outcome("Checking\n\(advice)\n", name: "Claude Code", hasChanged: false), advice)
    }

    /// Bug class (2026-12-27): an update a chat doesn't notice, or one it sees where there was none.
    func testAProgramsStampChangesWithEveryKindOfUpdate() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("aere-stamp-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        func write(_ name: String, _ text: String) throws -> URL {
            let file = folder.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            // npm gives every version's files this one date.
            try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 499_162_500)], ofItemAtPath: file.path)
            return file
        }
        let one = try write("1.0", "one"), two = try write("2.0", "two"), link = folder.appendingPathComponent("agent")
        try files.createSymbolicLink(at: link, withDestinationURL: one)
        let first = try XCTUnwrap(AgentProgramStamp([link.path]))
        XCTAssertEqual(AgentProgramStamp([link.path]), first)
        // Behind a link (Claude Code, Homebrew).
        try files.removeItem(at: link)
        XCTAssertNil(AgentProgramStamp([link.path]), "it is being replaced")
        try files.createSymbolicLink(at: link, withDestinationURL: two)
        let second = try XCTUnwrap(AgentProgramStamp([link.path]))
        XCTAssertNotEqual(second, first)
        // In the same place, as long and with the same date (npm).
        _ = try write("2.0", "2.1")
        XCTAssertNotEqual(AgentProgramStamp([link.path]), second)
        XCTAssertNotEqual(AgentProgramStamp([one.path, two.path]), AgentProgramStamp([one.path]))
    }

    /// A dev server that an agent left running keeps its chat on the old version; a helper of the agent's own doesn't (OpenCode's stays for good).
    func testALeftCommandIsToldFromTheAgentsHelper() throws {
        XCTAssertTrue(AgentLeftCommands.isHelper("opencode-pty", of: "opencode"))
        XCTAssertTrue(AgentLeftCommands.isHelper("codex-code-mode-host", of: "codex"))
        XCTAssertFalse(AgentLeftCommands.isHelper("python3.15", of: "opencode-pty"))
        XCTAssertFalse(AgentLeftCommands.isHelper("opencode", of: "opencode"))
        XCTAssertFalse(AgentLeftCommands.isHelper("node", of: nil))

        let start = Date(timeIntervalSinceNow: -1), command = Process()
        command.executableURL = URL(fileURLWithPath: "/bin/sleep")
        command.arguments = ["30"]
        try command.run()
        defer { command.terminate() }
        XCTAssertTrue(AgentLeftCommands.areRunning(under: getpid(), since: start))
        XCTAssertFalse(AgentLeftCommands.areRunning(under: getpid(), since: Date(timeIntervalSinceNow: 60)))
    }

    // MARK: Concentric Twin Rings (a3 Option A)

    func testInkwellTwinRingsIndicatorAndPopoverOrdering() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Dual-window normal: outer = 5h (28%), inner = weekly (64%). Primary readout stays on 5h.
        var dual = AgentChatUsage()
        dual.contextUsed = 30_000
        dual.contextSize = 200_000
        dual.pools = [AgentChatUsage.Pool(id: "plan", label: "Plan limits", meters: [
            AgentChatUsage.Meter(id: "five_hour", label: "5-hour limit", usedPercent: 28, resetsAt: now.addingTimeInterval(2 * 3600 + 900)),
            AgentChatUsage.Meter(id: "seven_day", label: "Weekly limit", usedPercent: 64, resetsAt: now.addingTimeInterval(3 * 86_400)),
        ])]
        let normal = AgentInkwell.indicator(dual, now: now)
        XCTAssertTrue(normal.isDual)
        XCTAssertEqual(normal.outerRing, .init(fraction: 0.28, tone: .calm))
        XCTAssertEqual(normal.innerRing, .init(fraction: 0.64, tone: .calm))
        XCTAssertEqual(normal.labelText, "28%")
        XCTAssertEqual(normal.primaryTone, .calm)
        XCTAssertEqual(normal.accessibilityValue, "5-hour 28%, weekly 64%")
        XCTAssertEqual(normal.tooltip(contextFraction: dual.contextFraction), "5-hour 28%, weekly 64% \u{B7} Context 15%")

        // Local popover orders plan limits above Context with a separator.
        let localItems = AgentInkwell.items(dual, agent: "Claude Code", details: false, offersContextCommand: false, now: now)
        let fiveIndex = localItems.firstIndex { $0.id == "aere.agentPane.usage.plan.five_hour" }
        let weekIndex = localItems.firstIndex { $0.id == "aere.agentPane.usage.plan.seven_day" }
        let sepIndex = localItems.firstIndex { $0.kind == .separator }
        let ctxIndex = localItems.firstIndex { $0.id == "aere.agentPane.usage.context" }
        XCTAssertNotNil(fiveIndex)
        XCTAssertNotNil(weekIndex)
        XCTAssertNotNil(sepIndex)
        XCTAssertNotNil(ctxIndex)
        XCTAssertTrue(fiveIndex! < weekIndex! && weekIndex! < sepIndex! && sepIndex! < ctxIndex!)

        // Remote popover uses the same plan-limits-first ordering.
        let remoteChat = RemoteUsage(agent: "claude", chat: UUID(), full: 0.15)
        let remoteLimits = RemoteUsage(agent: "claude", plan: "Claude Max", limits: AgentInkwell.remoteLimits(dual))
        let remoteItems = AgentInkwell.items(remote: remoteChat, limits: remoteLimits, agent: "Claude Code", details: false, now: now)
        let rFive = remoteItems.firstIndex { $0.id == "aere.agentPane.usage.plan.five_hour" }
        let rSep = remoteItems.firstIndex { $0.kind == .separator }
        let rCtx = remoteItems.firstIndex { $0.id == "aere.agentPane.usage.context" }
        XCTAssertTrue(rFive != nil && rSep != nil && rCtx != nil && rFive! < rSep! && rSep! < rCtx!)

        // Button mirrors the shared indicator on both local and remote updates.
        let button = AgentInkwellButton(identifier: "test.usage")
        button.show(dual, now: now)
        XCTAssertTrue(button.hasUsage)
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.text, "28%")
        XCTAssertEqual(button.accessibilityValue() as? String, "5-hour 28%, weekly 64%")
        XCTAssertEqual(button.toolTip, "5-hour 28%, weekly 64% \u{B7} Context 15%")

        // Weekly >= 80% and tighter than 5-hour switches primary readout to weekly amber.
        dual.pools[0].meters[0].usedPercent = 18
        dual.pools[0].meters[1].usedPercent = 91
        let weeklyWarn = AgentInkwell.indicator(dual, now: now)
        XCTAssertEqual(weeklyWarn.labelText, "91%")
        XCTAssertEqual(weeklyWarn.primaryTone, .low)
        XCTAssertEqual(weeklyWarn.outerRing?.tone, .calm)
        XCTAssertEqual(weeklyWarn.innerRing?.tone, .low)
        XCTAssertEqual(weeklyWarn.accessibilityValue, "5-hour 18%, weekly 91%")

        // Weekly >= 95% overrides 5-hour amber.
        dual.pools[0].meters[0].usedPercent = 82
        dual.pools[0].meters[1].usedPercent = 96
        let weeklyOut = AgentInkwell.indicator(dual, now: now)
        XCTAssertEqual(weeklyOut.labelText, "96%")
        XCTAssertEqual(weeklyOut.primaryTone, .out)

        // Single-window weekly-only collapses to one full ring (no dead inner ring).
        var weeklyOnly = AgentChatUsage()
        weeklyOnly.pools = [AgentChatUsage.Pool(id: "plan", label: "Plan", meters: [
            AgentChatUsage.Meter(id: "week", label: "Weekly limit", usedPercent: 48),
        ])]
        let singleWeek = AgentInkwell.indicator(weeklyOnly, now: now)
        XCTAssertFalse(singleWeek.isDual)
        XCTAssertNil(singleWeek.innerRing)
        XCTAssertEqual(singleWeek.outerRing, .init(fraction: 0.48, tone: .calm))
        XCTAssertEqual(singleWeek.labelText, "48%")
        XCTAssertEqual(singleWeek.accessibilityValue, "Weekly 48%")

        // Remote button with no plan limits falls back cleanly to context window.
        button.show(remote: remoteChat, limits: RemoteUsage(agent: "opencode"), now: now)
        XCTAssertTrue(button.hasUsage)
        XCTAssertNil(button.indicator.innerRing)
        XCTAssertEqual(button.text, "15%")
        XCTAssertEqual(button.accessibilityValue() as? String, "15% full")

        // Empty usage hides the button and clears any scheduled reset refresh.
        button.show(nil)
        XCTAssertFalse(button.hasUsage)
        XCTAssertTrue(button.isHidden)
        XCTAssertNil(button.scheduledResetDate)

        // Idle local header schedules a refresh for the earliest future reset and clears an expired red limit.
        let fiveReset = now.addingTimeInterval(120)
        let weekReset = now.addingTimeInterval(3 * 86_400)
        var expiringLocal = AgentChatUsage()
        expiringLocal.pools = [AgentChatUsage.Pool(id: "plan", label: "Plan", meters: [
            AgentChatUsage.Meter(id: "five_hour", label: "5-hour limit", usedPercent: 97, resetsAt: fiveReset, status: "exceeded"),
            AgentChatUsage.Meter(id: "seven_day", label: "Weekly limit", usedPercent: 40, resetsAt: weekReset),
        ])]
        button.show(expiringLocal, now: now)
        XCTAssertEqual(button.indicator.primaryTone, .out)
        XCTAssertEqual(button.scheduledResetDate, fiveReset)
        button.refreshForReset(now: fiveReset.addingTimeInterval(1))
        XCTAssertEqual(button.indicator.outerRing, .init(fraction: 0, tone: .calm))
        XCTAssertEqual(button.indicator.innerRing, .init(fraction: 0.40, tone: .calm))
        XCTAssertEqual(button.indicator.primaryTone, .calm)
        XCTAssertEqual(button.scheduledResetDate, weekReset)
        button.refreshForReset(now: weekReset.addingTimeInterval(1))
        XCTAssertEqual(button.indicator.innerRing, .init(fraction: 0, tone: .calm))
        XCTAssertNil(button.scheduledResetDate)

        // Idle remote header follows the same reset scheduling and clears expired limits.
        let remoteExpiring = RemoteUsage(agent: "codex", limits: [
            .init(id: "codex", name: "Plan", meters: [
                .init(id: "primary", name: "5-hour limit", used: 0.96, resetsAt: fiveReset, isReached: true),
                .init(id: "secondary", name: "Weekly limit", used: 0.35, resetsAt: weekReset),
            ]),
        ])
        button.show(remote: remoteChat, limits: remoteExpiring, now: now)
        XCTAssertEqual(button.indicator.primaryTone, .out)
        XCTAssertEqual(button.scheduledResetDate, fiveReset)
        button.refreshForReset(now: fiveReset.addingTimeInterval(1))
        XCTAssertEqual(button.indicator.outerRing, .init(fraction: 0, tone: .calm))
        XCTAssertEqual(button.indicator.primaryTone, .calm)
        XCTAssertEqual(button.scheduledResetDate, weekReset)
        button.show(nil)
        XCTAssertNil(button.scheduledResetDate)
    }

    // MARK: Token Totals & All Agents Usage

    func testTokenTotalsNormalizationAndRollup() {
        // Anthropic (cache beside input): 2k + 6k + 80k + 2k = 90k
        let claude = RemoteUsage.TokenTotals.from(
            .init(total: 90_000, input: 2_000, output: 6_000, thought: 1_500, cacheRead: 80_000, cacheWrite: 2_000),
            agent: "claude", model: "Claude Opus"
        )
        XCTAssertEqual(claude.input, 2_000)
        XCTAssertEqual(claude.output, 6_000)
        XCTAssertEqual(claude.cacheRead, 80_000)
        XCTAssertEqual(claude.cacheWrite, 2_000)
        XCTAssertEqual(claude.total, 90_000)
        XCTAssertEqual(claude.cached, 82_000)
        XCTAssertNil(claude.unreportedNote)
        XCTAssertEqual(claude.compactValue, "90k")

        // ACP / OpenAI (cache inside input): input 84k minus 80k read minus 2k write = 2k new input
        let codex = RemoteUsage.TokenTotals.from(
            .init(total: 90_000, input: 84_000, output: 6_000, cacheRead: 80_000, cacheWrite: 2_000),
            agent: "codex", model: "GPT-5"
        )
        XCTAssertEqual(codex.input, 2_000)
        XCTAssertEqual(codex.output, 6_000)
        XCTAssertEqual(codex.total, 90_000)

        // OpenCode (thought beside output): output 2k + thought 3k = 5k; 1k + 5k + 3.5k + 500 = 10k
        let openCode = RemoteUsage.TokenTotals.from(
            .init(total: 10_000, input: 1_000, output: 2_000, thought: 3_000, cacheRead: 3_500, cacheWrite: 500),
            agent: "opencode", model: "Go model", unreportedTurns: 1
        )
        XCTAssertEqual(openCode.input, 1_000)
        XCTAssertEqual(openCode.output, 5_000)
        XCTAssertEqual(openCode.thought, 3_000)
        XCTAssertEqual(openCode.total, 10_000)
        XCTAssertEqual(openCode.unreportedNote, "1 turn unreported")
        XCTAssertEqual(openCode.compactValue, "10k \u{B7} 1 turn unreported")

        // Unknown shape keeps exact reported grand total and omits ambiguous categories.
        let unknown = RemoteUsage.TokenTotals.from(.init(total: 500), agent: "antigravity")
        XCTAssertEqual(unknown.total, 500)
        XCTAssertEqual(unknown.input, 0)
        XCTAssertEqual(unknown.output, 0)
        XCTAssertNil(unknown.byModel)

        let partial = RemoteUsage.TokenTotals.from(
            .init(total: 110, input: 100, thought: 40, cacheRead: 80),
            agent: "codex", model: "Partial"
        )
        XCTAssertEqual(partial.total, 110)
        XCTAssertEqual(partial.input, 0)
        XCTAssertEqual(partial.output, 0)
        XCTAssertEqual(partial.cacheRead, 0)
        XCTAssertEqual(partial.cacheWrite, 0)
        XCTAssertNil(partial.thought)
        XCTAssertNil(partial.breakdownLine)
        XCTAssertEqual(partial.byModel?.first?.total, 110)
        XCTAssertEqual(partial.byModel?.first?.input, 0)
        XCTAssertEqual(partial.byModel?.first?.cacheRead, 0)

        // Rollup sums normalized counts and merges duplicate (agent, model) entries largest first.
        let claudeMore = RemoteUsage.TokenTotals.from(
            .init(total: 10_000, input: 1_000, output: 1_000, cacheRead: 8_000),
            agent: "claude", model: "Claude Opus"
        )
        let rollup = RemoteUsage.TokenTotals.sum([claude, codex, openCode, claudeMore])
        XCTAssertEqual(rollup.total, 200_000)
        XCTAssertEqual(rollup.input, 6_000)
        XCTAssertEqual(rollup.output, 18_000)
        XCTAssertEqual(rollup.cacheRead, 171_500)
        XCTAssertEqual(rollup.cacheWrite, 4_500)
        XCTAssertEqual(rollup.unreportedTurns, 1)
        XCTAssertEqual(rollup.byModel?.map(\.model), ["Claude Opus", "GPT-5", "Go model"])
        XCTAssertEqual(rollup.byModel?.first?.total, 100_000)
        XCTAssertEqual(rollup.compactValue, "200k \u{B7} 1 turn unreported")
        XCTAssertEqual(rollup.breakdownLine, "In 6k \u{B7} Cache read 172k \u{B7} Cache write 4.5k \u{B7} Out 18k")

        // Unreported-only total (e.g. only local model turns).
        let localOnly = RemoteUsage.TokenTotals(unreportedTurns: 2)
        XCTAssertFalse(localOnly.isEmpty)
        XCTAssertEqual(localOnly.compactValue, "2 turns unreported")
    }

    func testAgentChatTokenLedgerResumeAndAgentSwitch() {
        var ledger = AgentChatTokenLedger()
        XCTAssertTrue(ledger.isEmpty)

        // Turn 1: cumulative report from Claude session s1.
        XCTAssertTrue(ledger.recordCumulative(.init(total: 100_000, input: 10_000, output: 10_000, cacheRead: 80_000),
                                              agent: "claude", model: "Opus", sessionID: "s1"))
        XCTAssertFalse(ledger.finishTurn(agent: "claude", model: "Opus", sessionID: "s1", cumulativeGrew: true))
        XCTAssertEqual(ledger.total.total, 100_000)
        XCTAssertEqual(ledger.total.unreportedTurns, 0)

        // Resume same session s1 with identical or lower total: must never double-count or regress.
        XCTAssertFalse(ledger.recordCumulative(.init(total: 100_000, input: 10_000, output: 10_000, cacheRead: 80_000),
                                               agent: "claude", model: "Opus", sessionID: "s1"))
        XCTAssertFalse(ledger.recordCumulative(.init(total: 80_000, input: 8_000, output: 8_000, cacheRead: 64_000),
                                               agent: "claude", model: "Opus", sessionID: "s1"))
        XCTAssertEqual(ledger.total.total, 100_000)

        // Turn 2 grows cumulative total monotonically.
        XCTAssertTrue(ledger.recordCumulative(.init(total: 150_000, input: 15_000, output: 15_000, cacheRead: 120_000),
                                              agent: "claude", model: "Opus", sessionID: "s1"))
        XCTAssertEqual(ledger.total.total, 150_000)

        // Unsolicited turn with no token growth increments unreportedTurns.
        XCTAssertTrue(ledger.finishTurn(agent: "claude", model: "Opus", sessionID: "s1", cumulativeGrew: false, countsIfUnreported: true))
        XCTAssertEqual(ledger.total.unreportedTurns, 1)

        // Housekeeping turn does not increment unreportedTurns.
        XCTAssertFalse(ledger.finishTurn(agent: "claude", model: "Opus", sessionID: "s1", cumulativeGrew: false, countsIfUnreported: false))
        XCTAssertEqual(ledger.total.unreportedTurns, 1)

        // Switching to a different session (e.g. OpenCode per-turn agent) banks s1 cleanly.
        ledger.bankCurrent(newSessionID: "oc1")
        XCTAssertTrue(ledger.finishTurn(agent: "opencode", model: "Go", sessionID: "oc1",
                                        turnTokens: .init(total: 12_000, input: 2_000, output: 4_000, thought: 6_000),
                                        cumulativeGrew: false))
        XCTAssertEqual(ledger.total.total, 162_000)
        XCTAssertEqual(ledger.total.byModel?.map(\.agent), ["claude", "opencode"])

        // Local OpenCode turn reporting zero increments unreportedTurns.
        XCTAssertTrue(ledger.finishTurn(agent: "opencode", model: "Local", sessionID: "oc1", turnTokens: nil, cumulativeGrew: false))
        XCTAssertEqual(ledger.total.unreportedTurns, 2)
    }

    func testInkwellMenuShowsSessionProjectTotalsAndAllAgentsLink() {
        var usage = AgentChatUsage()
        usage.contextUsed = 40_000
        usage.contextSize = 200_000
        let session = RemoteUsage.TokenTotals(total: 90_000, input: 2_000, output: 6_000, cacheRead: 80_000, cacheWrite: 2_000)
        let project = RemoteUsage.TokenTotals(total: 420_000, input: 40_000, output: 30_000, cacheRead: 350_000, unreportedTurns: 1)
        let localItems = AgentInkwell.items(usage, agent: "Claude Code", details: false, offersContextCommand: false,
                                            sessionTokens: session, projectTokens: project, showAllAgents: true)
        XCTAssertEqual(localItems.first { $0.id == AgentInkwell.sessionTotalID }?.value, "90k")
        XCTAssertEqual(localItems.first { $0.id == AgentInkwell.projectTotalID }?.value, "420k \u{B7} 1 turn unreported")
        let allAgents = localItems.last
        XCTAssertEqual(allAgents?.id, AgentInkwell.allAgentsID)
        XCTAssertEqual(allAgents?.title, "All agents")
        XCTAssertEqual(allAgents?.isApart, true)

        var remoteChat = RemoteUsage(agent: "codex", chat: UUID(), full: 0.25)
        remoteChat.sessionTokens = session
        let remoteItems = AgentInkwell.items(remote: remoteChat, limits: RemoteUsage(agent: "codex"), agent: "Codex",
                                             details: false, projectTokensFallback: project, showAllAgents: true)
        XCTAssertEqual(remoteItems.first { $0.id == AgentInkwell.sessionTotalID }?.value, "90k")
        XCTAssertEqual(remoteItems.first { $0.id == AgentInkwell.projectTotalID }?.value, "420k \u{B7} 1 turn unreported")
        XCTAssertEqual(remoteItems.last?.id, AgentInkwell.allAgentsID)
    }

    func testRemoteHostUsageExplicitSignOutGuard() {
        RemoteHostUsage.resetForTests()
        RemoteHostOptions.markExplicitSignOut(.codex, true)
        defer {
            RemoteHostOptions.markExplicitSignOut(.codex, false)
            RemoteHostUsage.resetForTests()
        }
        XCTAssertFalse(RemoteHostUsage.shouldAsk(.codex))
        let snapshot = RemoteHostUsage.limits(of: .codex)
        XCTAssertEqual(snapshot?.needsSignIn, true)
        XCTAssertEqual(snapshot?.limits, [])
        let entries = AgentUsageSettingsPageView.localEntries()
        XCTAssertTrue(entries.contains { $0.kind == "codex" && $0.usage.needsSignIn == true })
    }

    func testProjectChatRecordBackwardsCompatibleTokenLedger() throws {
        let key = UUID(), projectID = UUID()
        let legacyJSON = """
        {"key":"\(key.uuidString)","projectID":"\(projectID.uuidString)","role":"thread","kind":"claude","startedByCoordinator":false,"resolved":false,"updatedAt":0,"entries":[]}
        """
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(ProjectChatRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.tokens)
        XCTAssertNil(legacy.tokenLedger)

        var modern = legacy
        var ledger = AgentChatTokenLedger()
        ledger.recordCumulative(.init(total: 120_000, input: 10_000, output: 10_000, cacheRead: 100_000),
                                agent: "claude", model: "Sonnet", sessionID: "sess-1")
        modern.tokenLedger = ledger
        modern.tokens = ledger.total
        let roundTrip = try decoder.decode(ProjectChatRecord.self, from: JSONEncoder().encode(modern))
        XCTAssertEqual(roundTrip.tokenLedger, ledger)
        XCTAssertEqual(roundTrip.tokens, ledger.total)
    }

    // MARK: PR 533 Review Regressions

    func testHandoverTransfersAndBanksTokenLedgerAndPreservesOriginalOnCancel() {
        let claude = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let openCode = AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: [])
        let original = AgentPaneChat(choice: claude, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        var claudeLedger = AgentChatTokenLedger()
        claudeLedger.recordCumulative(.init(total: 100_000, input: 10_000, output: 10_000, cacheRead: 80_000),
                                      agent: "claude", model: "Sonnet", sessionID: "claude-s1")
        original.restoreTokenLedger(claudeLedger)

        // Cancelled handover: original keeps its exact unbanked sessionID + current ledger untouched.
        let candidate = AgentPaneChat(choice: openCode, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        candidate.takeOver(from: original, unsent: .init(), carriesOn: false)
        XCTAssertEqual(candidate.tokenLedger.base.total, 100_000)
        XCTAssertNil(candidate.tokenLedger.current)
        XCTAssertEqual(original.tokenLedger, claudeLedger, "original ledger must not be mutated before commit")
        let gaveBack = candidate.giveBack()
        XCTAssertTrue(gaveBack?.chat === original)
        XCTAssertEqual(original.tokenLedger, claudeLedger)

        // Committed handover: per-turn agent (OpenCode) taking over cumulative agent (Claude) accumulates cleanly on top.
        let replacement = AgentPaneChat(choice: openCode, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        replacement.takeOver(from: original, unsent: .init(), carriesOn: false)
        var nextLedger = replacement.tokenLedger
        nextLedger.finishTurn(agent: "opencode", model: "Go", sessionID: "oc-s1",
                              turnTokens: .init(total: 12_000, input: 2_000, output: 4_000, thought: 6_000),
                              cumulativeGrew: false)
        replacement.restoreTokenLedger(nextLedger)
        XCTAssertEqual(replacement.tokenLedger.total.total, 112_000)
        XCTAssertEqual(replacement.tokenLedger.total.byModel?.map(\.agent), ["claude", "opencode"])
    }

    func testExplicitTurnUsageDecouplesFromStaleLastTurn() {
        var usage = AgentChatUsage()
        let paidAnswer: [String: Any] = [
            "usage": ["totalTokens": 1_000, "inputTokens": 800, "outputTokens": 200],
        ]
        let first = AgentChatUsageParsing.promptAnswerTokens(paidAnswer)
        XCTAssertEqual(first.tokens?.total, 1_000)
        AgentChatUsageParsing.applyPromptAnswer(paidAnswer, to: &usage)
        XCTAssertEqual(usage.lastTurn?.total, 1_000)

        // Zero-reporting turn with an intervening context update keeps `lastTurn` for display,
        // while `promptAnswerTokens` explicitly reports nil so the ledger records an unreported turn.
        let zeroAnswer: [String: Any] = [
            "usage": ["totalTokens": 0, "inputTokens": 0, "outputTokens": 0],
        ]
        AgentChatUsageParsing.applyUsageUpdate(["used": 50_000, "size": 200_000], to: &usage)
        AgentChatUsageParsing.applyPromptAnswer(zeroAnswer, to: &usage)
        let second = AgentChatUsageParsing.promptAnswerTokens(zeroAnswer)
        XCTAssertNil(second.tokens)
        XCTAssertEqual(usage.lastTurn?.total, 1_000, "display keeps last positive reply")

        var ledger = AgentChatTokenLedger()
        ledger.finishTurn(agent: "opencode", model: "Go", sessionID: "oc1", turnTokens: first.tokens, cumulativeGrew: false)
        ledger.finishTurn(agent: "opencode", model: "Go", sessionID: "oc1", turnTokens: second.tokens, cumulativeGrew: false)
        XCTAssertEqual(ledger.total.total, 1_000, "zero turn must not reuse stale positive lastTurn")
        XCTAssertEqual(ledger.total.unreportedTurns, 1)

        // Two consecutive identical positive turns both count accurately when delivered via promptAnswerTokens.
        let identical = AgentChatUsageParsing.promptAnswerTokens(paidAnswer)
        XCTAssertEqual(identical.tokens?.total, 1_000)
        ledger.finishTurn(agent: "opencode", model: "Go", sessionID: "oc1", turnTokens: identical.tokens, cumulativeGrew: false)
        XCTAssertEqual(ledger.total.total, 2_000)
        XCTAssertEqual(ledger.total.unreportedTurns, 1)
    }

    func testAgentChatTokenLedgerReconcilesLateAndMissingCumulativeSnapshots() {
        // Late first cumulative snapshot must reconcile against same-session turn deltas without double-counting.
        var late = AgentChatTokenLedger()
        late.finishTurn(agent: "claude", model: "Sonnet", sessionID: "s1",
                        turnTokens: .init(total: 10_000, input: 8_000, output: 2_000), cumulativeGrew: false)
        late.finishTurn(agent: "claude", model: "Sonnet", sessionID: "s1",
                        turnTokens: .init(total: 15_000, input: 12_000, output: 3_000), cumulativeGrew: false)
        XCTAssertEqual(late.total.total, 25_000)
        late.recordCumulative(.init(total: 25_000, input: 20_000, output: 5_000), agent: "claude", model: "Sonnet", sessionID: "s1")
        XCTAssertEqual(late.total.total, 25_000, "late cumulative snapshot already covers turns 1 and 2")
        XCTAssertNil(late.sessionTurnDeltas)

        // Missing cumulative update after cumulative mode started keeps pending turn delta until cumulative catches up.
        var missing = AgentChatTokenLedger()
        missing.recordCumulative(.init(total: 100_000, input: 90_000, output: 10_000), agent: "claude", model: "Opus", sessionID: "s2")
        missing.finishTurn(agent: "claude", model: "Opus", sessionID: "s2",
                           turnTokens: .init(total: 12_000, input: 10_000, output: 2_000), cumulativeGrew: false)
        XCTAssertEqual(missing.total.total, 112_000)
        missing.recordCumulative(.init(total: 112_000, input: 100_000, output: 12_000), agent: "claude", model: "Opus", sessionID: "s2")
        XCTAssertEqual(missing.total.total, 112_000, "catching-up cumulative snapshot must not double-count pending delta")
        XCTAssertNil(missing.pendingTurnDelta)
        XCTAssertNil(missing.pendingCumulativeBaseline)

        // Partial catch-up during a later turn:
        // Start 100 -> turn 12 (no snapshot) -> turn 2 starts (watermark 112) -> late snapshot 115 -> turn 10 (no final snap) -> 122.
        var partial = AgentChatTokenLedger()
        partial.recordCumulative(.init(total: 100, input: 80, output: 20), agent: "claude", model: "Opus", sessionID: "s3")
        partial.beginTurn()
        partial.finishTurn(agent: "claude", model: "Opus", sessionID: "s3",
                           turnTokens: .init(total: 12, input: 10, output: 2), cumulativeGrew: false)
        XCTAssertEqual(partial.total.total, 112)
        partial.beginTurn()
        partial.recordCumulative(.init(total: 115, input: 92, output: 23), agent: "claude", model: "Opus", sessionID: "s3")
        XCTAssertEqual(partial.total.total, 115)
        partial.finishTurn(agent: "claude", model: "Opus", sessionID: "s3",
                           turnTokens: .init(total: 10, input: 8, output: 2), cumulativeGrew: true)
        XCTAssertEqual(partial.total.total, 122, "partial catch-up mid-turn must not hide the uncovered part of the new turn")
        // Final snapshot catching up to 122 clears the pending delta cleanly with no double-count.
        partial.recordCumulative(.init(total: 122, input: 98, output: 24), agent: "claude", model: "Opus", sessionID: "s3")
        XCTAssertEqual(partial.total.total, 122)
        XCTAssertNil(partial.pendingTurnDelta)
    }

    func testOpenCodeDetachedLaunchGateBlocksAfterSignOut() async {
        actor Spy {
            var launches = 0
            var hasEntered = false
            var gateCont: CheckedContinuation<Void, Never>?
            var enteredCont: CheckedContinuation<Void, Never>?
            func recordLaunch() { launches += 1 }
            func waitEntered() async {
                if hasEntered { return }
                await withCheckedContinuation { enteredCont = $0 }
            }
            func signalEnteredAndPause() async {
                hasEntered = true
                enteredCont?.resume()
                enteredCont = nil
                await withCheckedContinuation { gateCont = $0 }
            }
            func resume() {
                gateCont?.resume()
                gateCont = nil
            }
        }
        let look = OpenCodeGoLook()
        let spy = Spy()
        let gate = RemoteHostUsage.ProbeGate()
        await look.configureForTests(
            processStarter: { _, _, _ in
                await spy.recordLaunch()
                return nil
            },
            beforeLaunch: {
                await spy.signalEnteredAndPause()
            }
        )
        let enteredTask = Task { await spy.waitEntered() }
        let probeTask = Task {
            await look.plan(
                program: URL(fileURLWithPath: "/usr/bin/true"),
                environment: ["HOME": "/tmp/oc-gate-test"],
                workingDirectory: FileManager.default.temporaryDirectory,
                gate: gate
            )
        }
        await enteredTask.value
        // Sign out after detached task was scheduled and entered, right before process launch.
        gate.cancel()
        await spy.resume()
        let result = await probeTask.value
        let launches = await spy.launches
        XCTAssertNil(result)
        XCTAssertEqual(launches, 0, "detached OpenCode launch must not start after gate cancellation")
    }

    func testAgentChatProcessLaunchGateBlocksSpawnAndTearsDownAfterSpawn() async throws {
        // 1. Atomic gate ordering: cancel winning first prevents spawn; spawn winning first fires teardown on cancel.
        let blockedGate = AgentLaunchGate()
        blockedGate.cancel()
        var blockedSpawns = 0
        let blockedValue: Int? = try blockedGate.performSpawn({ blockedSpawns += 1; return 1 })
        XCTAssertNil(blockedValue)
        XCTAssertEqual(blockedSpawns, 0)

        let wonGate = AgentLaunchGate()
        var wonSpawns = 0
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.withLock { value += 1 } }
            func get() -> Int { lock.withLock { value } }
        }
        let teardowns = Counter()
        let wonValue = try wonGate.performSpawn({ wonSpawns += 1; return 42 }, onCancel: { teardowns.inc() })
        XCTAssertEqual(wonValue, 42)
        XCTAssertEqual(wonSpawns, 1)
        XCTAssertEqual(teardowns.get(), 0)
        wonGate.cancel()
        XCTAssertEqual(teardowns.get(), 1, "post-spawn cancel must invoke teardown exactly once")
        wonGate.cancel()
        XCTAssertEqual(teardowns.get(), 1)

        // 2. Real AgentChatProcess.start(gate:) with cancelled gate never runs posix_spawn.
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("aere-gate-marker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let blockedProc = AgentChatProcess()
        let markerLaunch = AgentChatLaunch(
            protocolKind: .acp,
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "touch '\(marker.path)'; sleep 5"],
            environment: [:],
            workingDirectory: FileManager.default.temporaryDirectory
        )
        XCTAssertThrowsError(try blockedProc.start(markerLaunch, gate: blockedGate)) { error in
            XCTAssertTrue(error is CancellationError, "expected CancellationError, got \(error)")
        }
        XCTAssertEqual(blockedProc.processIdentifier, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        // 3. Real OpenCodeSignInServer.start(gate:) propagates cancellation without launching.
        let server = OpenCodeSignInServer(
            program: URL(fileURLWithPath: "/bin/sh"),
            environment: [:],
            workingDirectory: FileManager.default.temporaryDirectory
        )
        do {
            try await server.start(gate: blockedGate)
            XCTFail("expected AgentSignInError.cancelled")
        } catch let error as AgentSignInError {
            if case .cancelled = error {} else { XCTFail("expected .cancelled, got \(error)") }
        }

        // 4. Spawn winning first followed by gate.cancel() terminates the real child cleanly without leaking.
        let liveGate = AgentLaunchGate()
        let liveProc = AgentChatProcess()
        let sleepLaunch = AgentChatLaunch(
            protocolKind: .acp,
            executable: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["30"],
            environment: [:],
            workingDirectory: FileManager.default.temporaryDirectory
        )
        try liveProc.start(sleepLaunch, gate: liveGate)
        XCTAssertGreaterThan(liveProc.processIdentifier, 0)
        liveGate.cancel()
        await liveProc.close()
        XCTAssertTrue(liveProc.hasExited, "cancelling after spawn must cleanly terminate child process")
    }

    func testProjectTokenRollupExcludesDeletedThreadsDuringUndoAndRestoresOnUndo() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("usage-rollup-\(UUID().uuidString)", isDirectory: true)
        ProjectChatStore.folderOverride = folder
        let project = AereProjects.create(name: "UsageSite", icon: .stamp(.star, .ink), folders: [],
                                          coordinator: nil, profileID: UUID())
        let projectID = project.id
        let keptKey = UUID()
        let deletedKey = UUID()
        var keptRecord = ProjectChatRecord(key: keptKey, projectID: projectID, role: .thread, kind: .claude, updatedAt: Date(), entries: [])
        keptRecord.tokens = RemoteUsage.TokenTotals(total: 50_000, input: 40_000, output: 10_000)
        var deletedRecord = ProjectChatRecord(key: deletedKey, projectID: projectID, role: .thread, kind: .codex, updatedAt: Date(), entries: [])
        deletedRecord.tokens = RemoteUsage.TokenTotals(total: 25_000, input: 20_000, output: 5_000)
        ProjectChatStore.save(keptRecord)
        ProjectChatStore.save(deletedRecord)
        defer {
            ProjectDeletion.resetForTests()
            ProjectChatStore.remove(keptKey)
            ProjectChatStore.remove(deletedKey)
            AereProjects.delete(projectID)
            ProjectChatStore.flushNow()
            ProjectChatStore.folderOverride = nil
            try? FileManager.default.removeItem(at: folder)
        }
        XCTAssertEqual(ProjectTokenRollup.totals(in: projectID).total, 75_000)
        XCTAssertTrue(ProjectDeletion.beginThread(deletedKey, in: nil))
        XCTAssertEqual(ProjectTokenRollup.totals(in: projectID).total, 50_000, "hidden thread excluded during undo window")
        XCTAssertTrue(ProjectDeletion.undoThread(deletedKey))
        XCTAssertEqual(ProjectTokenRollup.totals(in: projectID).total, 75_000, "undo restores thread tokens")
        ProjectChatStore.remove(deletedKey)
        XCTAssertEqual(ProjectTokenRollup.totals(in: projectID).total, 50_000, "final removal drops thread tokens")
    }

    func testExplicitSignOutDuringSuspendedOpenCodePrepLaunchesZeroProbes() async {
        final class SuspendedRouteLauncher: AgentPaneLaunching {
            var continuation: CheckedContinuation<AgentSignInRoute?, Never>?
            var routeStarted: (() -> Void)?
            func choices() async -> [AgentPaneAgentChoice] { [] }
            func setUp(_ kind: AgentPaneAgentKind) async throws {}
            func signInRoute(_ kind: AgentPaneAgentKind) async -> AgentSignInRoute? {
                guard kind == .opencode else { return nil }
                return await withCheckedContinuation { cont in
                    continuation = cont
                    routeStarted?()
                }
            }
            func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?) throws -> any AgentChatClient {
                throw AgentChatError.launchFailed("unused")
            }
            func mcpServer(for sessionID: AgentSessionID, of client: (any AgentChatClient)?) throws -> AgentChatMCPServer {
                throw AgentChatError.launchFailed("unused")
            }
        }
        RemoteHostUsage.resetForTests()
        RemoteHostOptions.markExplicitSignOut(.opencode, false)
        let originalLauncher = AgentPaneServices.launcher
        let stub = SuspendedRouteLauncher()
        AgentPaneServices.launcher = stub
        var probeCalls = 0
        RemoteHostUsage.openCodePlanProbe = { _, _, _ in
            probeCalls += 1
            return nil
        }
        defer {
            AgentPaneServices.launcher = originalLauncher
            RemoteHostOptions.markExplicitSignOut(.opencode, false)
            RemoteHostUsage.resetForTests()
        }
        let entered = expectation(description: "route lookup suspended")
        stub.routeStarted = { entered.fulfill() }
        let choice = AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: [])
        let task = Task { await RemoteHostUsage.ask(choice, profile: UUID()) }
        await fulfillment(of: [entered], timeout: 2)
        // Explicit sign-out lands while signInRoute is suspended.
        RemoteHostOptions.markExplicitSignOut(.opencode, true)
        stub.continuation?.resume(returning: .openCode(program: URL(fileURLWithPath: "/usr/bin/true"), environment: [:], workingDirectory: FileManager.default.temporaryDirectory))
        await task.value
        XCTAssertEqual(probeCalls, 0, "probe must not launch after explicit sign-out during suspended prep")
    }

    func testStartUnseenBeforeClientStartBlocksLaunchWhenSignedOut() async {
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let chat = await RemoteHostOptions.startUnseen(choice, profile: UUID(), canLaunch: { false })
        XCTAssertEqual(chat.phase, .closed, "blocked probe closes without launching a client")
    }

    func testRemoteUsageSuppressesCachedPlanAndRingWhenSignedOut() {
        RemoteHostUsage.resetForTests()
        var claude = AgentChatUsage()
        claude.accountLabel = "Claude Max"
        claude.isSubscription = true
        claude.pools = [.init(id: "plan", label: "Plan usage", meters: [.init(id: "h", label: "5-hour limit", usedPercent: 45)])]
        RemoteHostUsage.heard(claude, before: AgentChatUsage(), from: .claude)
        XCTAssertEqual(RemoteHostUsage.limits(of: .claude)?.plan, "Claude Max")
        RemoteHostOptions.markExplicitSignOut(.claude, true)
        defer {
            RemoteHostOptions.markExplicitSignOut(.claude, false)
            RemoteHostUsage.resetForTests()
        }
        let signedOut = RemoteHostUsage.limits(of: .claude)
        XCTAssertEqual(signedOut?.needsSignIn, true)
        XCTAssertNil(signedOut?.plan, "cached plan must be cleared on sign-out")
        XCTAssertEqual(signedOut?.limits, [])
        XCTAssertNil(signedOut?.isComing)

        // Remote display boundary suppresses stale cached plan/meters/coming when marked signed out.
        let cachedRemote = RemoteUsage(
            agent: "codex", plan: "ChatGPT Plus plan",
            limits: [.init(id: "codex", name: "Plan", meters: [.init(id: "primary", name: "5-hour limit", used: 0.72)])],
            isComing: true
        )
        let sanitized = AgentUsageSettingsPageView.sanitized(cachedRemote, agentIsSignedOut: true)
        XCTAssertEqual(sanitized.needsSignIn, true)
        XCTAssertNil(sanitized.plan)
        XCTAssertEqual(sanitized.limits, [])
        XCTAssertNil(sanitized.isComing)
    }

    func testRemoteHostUsageLocalDemandDoesNotLeakAcrossNoOpRefresh() async {
        RemoteHostUsage.resetForTests()
        defer { RemoteHostUsage.resetForTests() }
        // No-op refresh when asksInTests is false returns early without leaving local demand queued.
        await RemoteHostUsage.askAgents(forLocalUI: true)
        XCTAssertFalse(RemoteHostUsage.hasQueuedLocalDemandForTests)
    }
}
