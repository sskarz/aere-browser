@testable import Aere_Browser
@testable import AereAgentKit
import AppKit
import Foundation
import XCTest

/// What pays for a model: read from each agent, kept on the model, and shown in the box, the menu and on the iPhone.
@MainActor
final class AgentPayUnitTests: AereUnitTestCase {
    private let goPlan = AgentPay(.plan, "Go plan"), shellKey = AgentPay(.key, "API key", source: AgentPay.fromShell)

    // MARK: Claude Code, Codex, Antigravity

    private func claude(_ label: String?, _ kind: String, _ detail: String?, set: Set<String> = [], saved: Set<String> = []) -> AgentPay? {
        var meta: [String: Any] = ["kind": kind], account: [String: Any] = ["active": true]
        meta["detail"] = detail
        account["label"] = label
        account["_meta"] = ["claudeCode": meta]
        return AgentPay.claude(["accounts": [["label": "Other", "active": false, "_meta": ["claudeCode": ["kind": "api_key"]]], account]], variables: set, saved: saved)
    }

    func testClaudeCodesPlansKeysAndTokens() {
        XCTAssertEqual(claude("Claude Max", "account", nil), AgentPay(.plan, "Max plan"))
        XCTAssertEqual(claude("Claude subscription", "account", nil), AgentPay(.plan, "Subscription"))
        XCTAssertEqual(claude("API key", "api_key", "ANTHROPIC_API_KEY", set: ["ANTHROPIC_API_KEY"]), shellKey)
        XCTAssertEqual(claude("API key", "api_key", "ANTHROPIC_API_KEY", set: ["ANTHROPIC_API_KEY"], saved: ["ANTHROPIC_API_KEY"]), AgentPay(.key, "API key", source: AgentPay.savedInAere))
        XCTAssertEqual(claude("API key", "api_key", "API key helper", set: ["ANTHROPIC_API_KEY"]), AgentPay(.key, "API key"), "not the one from the shell")
        XCTAssertEqual(claude("API key", "api_key", nil), AgentPay(.key, "API key"))
        // The adapter calls it a subscription, whoever it is for.
        XCTAssertEqual(claude("Claude subscription", "account", "OAuth token", set: ["ANTHROPIC_AUTH_TOKEN"]), AgentPay(.key, "Token", source: AgentPay.fromShell))
        XCTAssertEqual(claude("Claude subscription", "account", "OAuth token", set: ["CLAUDE_CODE_OAUTH_TOKEN"]), AgentPay(.plan, "Subscription"))
        XCTAssertEqual(claude("AWS Bedrock", "external", nil), AgentPay(.balance, "AWS Bedrock"))
        XCTAssertNil(claude("X", "something new", nil))
        XCTAssertNil(AgentPay.claude(["accounts": [[String: Any]]()], variables: []))
        XCTAssertNil(AgentPay.claude(nil, variables: []))
    }

    func testCodexsAndAntigravitysPlans() {
        XCTAssertEqual(AgentPay.codex(["account": ["type": "chatgpt", "planType": "plus"]])?.kind, "plan")
        XCTAssertEqual(AgentPay.codex(["account": ["type": "chatgpt", "planType": "plus"]])?.name.hasPrefix("Plus"), true)
        XCTAssertEqual(AgentPay.codex(["account": ["type": "chatgpt"]]), AgentPay(.plan, "ChatGPT plan"))
        XCTAssertEqual(AgentPay.codex(["account": ["type": "apiKey"]]), AgentPay(.key, "API key", source: AgentPay.savedInCodex))
        XCTAssertNil(AgentPay.codex(["account": NSNull()]))
        XCTAssertEqual(AgentPay.antigravity(tier: "Google AI Pro"), AgentPay(.plan, "AI Pro"))
    }

    // MARK: OpenCode

    func testOpenCodesModelsArePaidByWhoTheyComeFrom() {
        let integrations: [[String: Any]] = [
            ["id": "opencode", "connections": [["type": "credential", "id": "c1", "method": "oauth", "label": "me"]]],
            ["id": "anthropic", "connections": [["type": "env", "name": "ANTHROPIC_API_KEY"]]],
            ["id": "openrouter", "connections": [["type": "env", "name": "OPENROUTER_API_KEY"]]],
            // The first is the one it uses.
            ["id": "openai", "connections": [["type": "credential", "id": "c2", "method": "oauth", "label": "me"], ["type": "env", "name": "OPENAI_API_KEY"]]],
            ["id": "google", "connections": [["type": "credential", "id": "c3", "method": "key", "label": "sk-secret"], ["type": "env", "name": "GEMINI_API_KEY"]]],
            ["id": "digitalocean", "connections": [["type": "credential", "id": "c4", "method": "oauth", "label": "me"]]],
            ["id": "mistral", "connections": [[String: Any]]()],
        ]
        func cost(_ provider: String, _ id: String, _ input: Double, _ output: Double) -> [String: Any] {
            ["providerID": provider, "id": id, "cost": [["input": input, "output": output, "cache": ["read": 0, "write": 0]]]]
        }
        let pay = OpenCodePay(integrations: integrations, models: [cost("opencode", "pickle", 0, 0), cost("opencode", "big", 1, 2), cost("openrouter", "a/b:free", 0, 0),
                                                                   cost("digitalocean", "llama", 0, 0), ["providerID": "opencode", "id": "unknown"]],
                              saved: ["OPENROUTER_API_KEY"])
        XCTAssertEqual(pay.pay(for: "opencode-go/glm-5.3"), goPlan)
        XCTAssertEqual(pay.pay(for: "opencode/big"), AgentPay(.balance, "Balance"))
        XCTAssertNil(pay.pay(for: "opencode/unknown"), "without a price it may be free")
        XCTAssertEqual(pay.pay(for: "opencode/pickle"), AgentPay(.free, "Free"))
        XCTAssertEqual(pay.pay(for: "openrouter/a/b:free"), AgentPay(.free, "Free"))
        XCTAssertEqual(pay.pay(for: "openrouter/x"), AgentPay(.key, "API key", source: AgentPay.savedInAere))
        XCTAssertEqual(pay.pay(for: "anthropic/opus"), shellKey)
        XCTAssertEqual(pay.pay(for: "openai/gpt"), AgentPay(.plan, "ChatGPT plan"))
        XCTAssertEqual(pay.pay(for: "google/gemini"), AgentPay(.key, "API key", source: AgentPay.savedInOpenCode), "never any part of the key")
        XCTAssertEqual(pay.pay(for: "digitalocean/llama"), AgentPay(.balance, "Account"), "it says 0 for what it charges elsewhere")
        XCTAssertEqual(pay.pay(for: "ollama/qwen"), AgentPay(.free, "Local"))
        let hosted = OpenCodePay(integrations: [], models: [], saved: [], hasLocalKey: true)
        XCTAssertEqual(hosted.pay(for: "ollama/qwen"), AgentPay(.key, "API key", source: AgentPay.savedInAere), "a server with a key may be anybody's")
        XCTAssertNil(pay.pay(for: "mistral/large"))
        XCTAssertNil(pay.pay(for: "no-provider"))
    }

    func testModelsStandUnderWhoTheyComeFrom() {
        func option(_ names: [String], group: String? = nil, isModel: Bool = true) -> AgentChatConfigOption {
            AgentChatConfigOption(id: "m", name: "Model", category: isModel ? "model" : "mode", currentValue: names[0], choices: names.map { .init(value: $0, name: $0, group: group) })
        }
        let mixed = option(["OpenCode Go / GLM", "Anthropic / Opus", "Plain", "OpenCode Go / Kimi / K3"]).grouped
        XCTAssertEqual(mixed.map(\.name), ["Plain", "GLM", "Kimi / K3", "Opus"])
        XCTAssertEqual(mixed.map(\.group), [nil, "OpenCode Go", "OpenCode Go", "Anthropic"])
        XCTAssertEqual(mixed.map(\.value), ["Plain", "OpenCode Go / GLM", "OpenCode Go / Kimi / K3", "Anthropic / Opus"], "what is picked stays the same")
        XCTAssertEqual(option(["A / B"], group: "Own").grouped.map(\.name), ["A / B"], "the agent grouped them itself")
        XCTAssertEqual(option(["A / B"], isModel: false).grouped.map(\.name), ["A / B"])
        XCTAssertEqual(option(["Opus", "Sonnet"]).grouped.map(\.group), [nil, nil])
    }

    func testAHeadingSaysWhatPaysForAllUnderIt() {
        let free = AgentPay(.free, "Free")
        XCTAssertEqual(AgentPay.shared([goPlan, goPlan]), goPlan)
        XCTAssertEqual(AgentPay.shared([free, shellKey]), shellKey, "the free ones say so themselves")
        XCTAssertEqual(AgentPay.shared([free, free]), free)
        XCTAssertNil(AgentPay.shared([goPlan, shellKey]))
        XCTAssertNil(AgentPay.shared([goPlan, nil]))
        XCTAssertNil(AgentPay.shared([]))
    }

    // MARK: With the agents

    private func model(_ log: AgentChatLog) -> AgentChatConfigOption? {
        log.events.compactMap { if case .configOptions(let list) = $0 { list.first(where: \.isModel) } else { nil } }.last
    }

    /// OpenCode's chat and its local service, each by its own stand-in.
    private func openCode(in scratch: AgentPaneScratch) throws -> URL {
        let chat = try AgentChatScripts.url("AgentPaneFakeACPAgent"), service = try AgentChatScripts.url("AgentSignInFakeAgent"), program = scratch.folder.appendingPathComponent("opencode")
        try """
        #!/bin/sh
        if [ "$1" = acp ]; then exec /usr/bin/python3 '\(chat.path)' --config --opencode --opencode-models; fi
        exec /usr/bin/python3 '\(service.path)' --opencode "$@"
        """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return program
    }

    func testOpenCodeSaysWhatPaysForEachModelAndAgainAfterASignOut() async throws {
        await OpenCodePayLook.shared.forget()
        let scratch = try AgentPaneScratch()
        defer { scratch.cleanUp() }
        let accounts = scratch.folder.appendingPathComponent("accounts.json"), log = scratch.folder.appendingPathComponent("asked.log")
        let own = #"[{"type": "credential", "id": "cred_own", "method": "oauth", "label": "me"}]"#
        try #"{"opencode": \#(own), "fake-plan": [{"type": "credential", "id": "cred_plan", "method": "oauth", "label": "me"}, {"type": "env", "name": "FAKE_KEY"}]}"#
            .write(to: accounts, atomically: true, encoding: .utf8)
        let program = try openCode(in: scratch), environment = ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "FAKE_KEY": "not-a-key", "OPENCODE_FAKE_OWN": "1",
                                                                "OPENCODE_FAKE_LOG": log.path]
        let client = ACPClient(launch: AgentChatLaunch(protocolKind: .acp, executable: program, arguments: ["acp"], environment: environment, workingDirectory: scratch.folder,
                                                       savedKeyVariables: ["FAKE_KEY"]), projectFolder: nil)
        let heard = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: nil))
        _ = await waitUntil(timeout: 15) { self.model(heard)?.currentPay != nil }
        XCTAssertEqual(model(heard)?.choices.map { $0.pay?.name }, ["Go plan", "Balance", "Free", "Account", "Account"])
        XCTAssertEqual(model(heard)?.currentPay, goPlan)

        // Settings signs one out while the chat is open: the key is next.
        let settings = OpenCodeSignInServer(program: program, environment: environment, workingDirectory: scratch.folder)
        try await settings.start()
        let account = try await settings.accounts().first { $0.credentialID == "cred_plan" }
        try await settings.signOut(try XCTUnwrap(account))
        await settings.close()
        let saved = AgentPay(.key, "API key", source: AgentPay.savedInAere)
        _ = await waitUntil(timeout: 15) { self.model(heard)?.choices[3].pay == saved }
        XCTAssertEqual(model(heard)?.choices[3].pay, saved)
        let changed = try await client.setConfigOption("model", value: "fake-plan/large")
        XCTAssertEqual(changed.first(where: \.isModel)?.currentPay, saved, "it stays with the models")
        await client.close()
        let asked = try String(contentsOf: log, encoding: .utf8)
        XCTAssertFalse(asked.contains("GET /api/credential"), "its secrets stay its own")
    }

    // MARK: The Go plan's limits

    /// As OpenCode 2.7.0 answers.
    private func limits(rolling: Double, isLimited: Bool = false) -> [String: Any] {
        func window(_ percent: Double, _ isLimited: Bool = false) -> [String: Any] { ["percent": percent, "limited": isLimited, "resetsAt": 1_999_999_999_000] }
        return ["workspace": ["id": "org_1", "name": "Sam's", "usageURL": "https://example.test/org_1"], "go": ["rolling": window(rolling), "weekly": window(40), "monthly": window(100, isLimited)], "budgets": [Any]()]
    }

    func testOpenCodesGoPlanIsReadAsItSaysIt() throws {
        let said = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: limits(rolling: 12.5, isLimited: true)))
        let pool = try XCTUnwrap(AgentChatUsageParsing.openCodeGo(said))
        XCTAssertEqual(pool.label, "Go plan")
        XCTAssertEqual(pool.state, "exhausted")
        XCTAssertEqual(pool.meters.map(\.label), ["5-hour limit", "Weekly limit", "Monthly limit"])
        XCTAssertEqual(pool.meters.map(\.usedPercent), [12.5, 40, 100])
        XCTAssertEqual(pool.meters.map(\.status), [nil, nil, "exceeded"])
        XCTAssertEqual(pool.meters[0].resetsAt, Date(timeIntervalSince1970: 1_999_999_999))
        var usage = AgentChatUsage()
        usage.pools = [pool]
        let sent = RemoteHostUsage.wire(usage, of: .opencode)
        XCTAssertEqual(sent.limits.map(\.name), ["Go plan"])
        XCTAssertEqual(sent.limits.flatMap(\.meters).map(\.used), [0.125, 0.4, 1])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(sent.limits), as: UTF8.self).contains("Sam"), "whose it is stays here")
        // Signed out, no Go plan, and an answer in another shape.
        XCTAssertNil(AgentChatUsageParsing.openCodeGo(NSNull()))
        XCTAssertNil(AgentChatUsageParsing.openCodeGo(["workspace": ["id": "org_1"], "budgets": [Any]()] as [String: Any]))
        XCTAssertNil(AgentChatUsageParsing.openCodeGo(["go": ["rolling": "a lot"]]))
    }

    private func write(_ object: Any, to name: String, in scratch: AgentPaneScratch) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: scratch.folder.appendingPathComponent(name), options: .atomic)
    }

    func testAChatOnGoSaysItsLimitsAndOneOnAnotherModelDoesnt() async throws {
        await OpenCodePayLook.shared.signInsChanged()
        let scratch = try AgentPaneScratch()
        defer { scratch.cleanUp() }
        try write(limits(rolling: 31), to: "limits.json", in: scratch)
        let key = ["type": "credential", "id": "cred_key", "method": "key", "label": "sk-made-up"]
        try write(["opencode-go": [key]], to: "accounts.json", in: scratch)
        let program = try openCode(in: scratch), environment = ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "OPENCODE_FAKE_OWN": "1"]
        let client = ACPClient(launch: AgentChatLaunch(protocolKind: .acp, executable: program, arguments: ["acp"], environment: environment, workingDirectory: scratch.folder), projectFolder: nil)
        let heard = AgentChatLog(client)
        func said() -> AgentChatUsage? { heard.events.compactMap { if case .usage(let usage) = $0 { usage } else { nil } }.last }
        func pools() -> [AgentChatUsage.Pool]? { said()?.pools }
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: nil))
        // With a key alone OpenCode doesn't say them.
        _ = await waitUntil(timeout: 15) { pools()?.isEmpty == false }
        XCTAssertEqual(pools()?.map(\.label), ["Go plan"])
        XCTAssertEqual(said()?.isSubscription, true, "its cost isn't spent")
        XCTAssertEqual(pools()?.first?.meters, [])
        XCTAssertEqual(pools()?.first?.description, "Sign in to OpenCode to see its limits.")

        // Its person signs in, in Settings.
        try write(["opencode-go": [key], "opencode": [["type": "credential", "id": "cred_own", "method": "oauth", "label": "me"]]], to: "accounts.json", in: scratch)
        await OpenCodePayLook.shared.signInsChanged()
        _ = await waitUntil(timeout: 15) { pools()?.first?.meters.isEmpty == false }
        XCTAssertEqual(pools()?.first?.meters.map(\.usedPercent), [31, 40, 100])

        _ = try await client.setConfigOption("model", value: "opencode/big")
        _ = await waitUntil(timeout: 5) { pools()?.isEmpty == true }
        XCTAssertEqual(pools(), [], "Go doesn't pay for this one")
        XCTAssertNil(said()?.isSubscription)
        _ = try await client.setConfigOption("model", value: "opencode-go/glm")
        _ = await waitUntil(timeout: 15) { pools()?.isEmpty == false }
        XCTAssertEqual(pools()?.first?.meters.map(\.usedPercent), [31, 40, 100])
        await client.close()
    }

    func testOpenCodeIsAskedOnceForManyAndAgainAfterASignIn() async throws {
        let scratch = try AgentPaneScratch()
        defer { scratch.cleanUp() }
        let log = scratch.folder.appendingPathComponent("asked.log"), program = try openCode(in: scratch), folder = scratch.folder
        let environment = ["PATH": "/usr/bin:/bin", "HOME": folder.path, "OPENCODE_FAKE_OWN": "1", "OPENCODE_FAKE_LOG": log.path]
        func asked() throws -> Int { try String(contentsOf: log, encoding: .utf8).components(separatedBy: "GET /api/experimental/usage/limits").count - 1 }
        let look = OpenCodeGoLook()
        async let one = look.plan(program: program, environment: environment, workingDirectory: folder)
        async let other = look.plan(program: program, environment: environment, workingDirectory: folder)
        let both = await [one, other]
        XCTAssertEqual(both, [OpenCodeGoPlan(), OpenCodeGoPlan()], "no account and no key: nothing to say, and nothing to do")
        XCTAssertEqual(try asked(), 1)
        // An account whose sign-in has ended: OpenCode has no limits to give. Its list may say so later than that.
        let own = ["type": "credential", "id": "cred_own", "method": "oauth", "label": "me"]
        try write(["opencode": [own]], to: "accounts.json", in: scratch)
        await look.forget()
        let ended = await look.plan(program: program, environment: environment, workingDirectory: folder)
        XCTAssertEqual(ended, OpenCodeGoPlan(needsAccount: true))
        XCTAssertEqual(try asked(), 2)
        // An account without a Go plan.
        try write(["workspace": ["id": "org_1"], "budgets": [Any]()] as [String: Any], to: "limits.json", in: scratch)
        await look.forget()
        let without = await look.plan(program: program, environment: environment, workingDirectory: folder)
        XCTAssertEqual(without, OpenCodeGoPlan(hasAccount: true))
        XCTAssertEqual(without?.pools, [], "nothing to say, and nothing to do")
        // Kept for a while, but not when a reply has failed since: the limit may be used up now.
        try write(limits(rolling: 100), to: "limits.json", in: scratch)
        let kept = await look.plan(program: program, environment: environment, workingDirectory: folder)
        XCTAssertEqual(kept, without)
        XCTAssertEqual(try asked(), 3)
        let afresh = await look.plan(program: program, environment: environment, workingDirectory: folder, since: Date())
        XCTAssertEqual(afresh?.pool?.meters.first?.usedPercent, 100)
        XCTAssertEqual(try asked(), 4)
        XCTAssertFalse(try String(contentsOf: log, encoding: .utf8).contains("/api/credential"), "its secrets stay its own")
        // One that doesn't start says nothing, and isn't started again after every reply.
        let late = folder.appendingPathComponent("late")
        let none = await look.plan(program: late, environment: environment, workingDirectory: folder)
        XCTAssertNil(none)
        try FileManager.default.copyItem(at: program, to: late)
        let still = await look.plan(program: late, environment: environment, workingDirectory: folder, since: Date())
        XCTAssertNil(still)
        XCTAssertEqual(try asked(), 4)
    }

    // MARK: What is shown

    func testTheTagIsWholeAndTheNameGivesWay() {
        let pill = AgentPanePillButton(identifier: "test.model", label: "Model")
        pill.title = "DeepSeek V4 Pro"
        let plain = pill.width(short: false)
        pill.pay = shellKey
        XCTAssertEqual(pill.width(short: false), plain + AgentPayTag.width(shellKey), accuracy: 12)
        XCTAssertGreaterThan(AgentPayTag.width(shellKey), AgentPayTag.width(AgentPay(.balance, "API key")), "with its key")

        let box = AgentPaneComposerView(frame: .zero)
        for (button, title) in [(box.agentButton, "OpenCode"), (box.modelButton, "MiMo-V2.6-Flash Preview"), (box.permissionButton, "Ask first"), (box.optionsButton, "Think: High")] {
            button.isHidden = false
            button.title = title
        }
        for pay in [goPlan, shellKey, AgentPay(.balance, "AWS Bedrock")] {
            box.modelButton.pay = pay
            for width in stride(from: CGFloat(260), through: 700, by: 8) {
                box.frame.size = NSSize(width: width, height: box.height(forWidth: width))
                box.needsLayout = true
                box.layoutSubtreeIfNeeded()
                let shown = [box.agentButton, box.modelButton, box.permissionButton, box.optionsButton].filter { !$0.isHidden }
                XCTAssertEqual(shown.count, 4, "still the four choices")
                // (In the narrowest panels only the name's first letter or two fit beside a whole tag.)
                let name: CGFloat = width < 300 ? 40 : 60
                XCTAssertGreaterThanOrEqual(box.modelButton.frame.width, min(box.modelButton.width(short: true, tight: box.modelButton.isTight), AgentPayTag.width(pay) + name) - 0.5, "\(pay.name) at \(width)")
                for (a, b) in zip(shown, shown.dropFirst()) where a.frame.minY == b.frame.minY { XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX, "\(pay.name) at \(width)") }
            }
        }
    }

    /// In the narrowest panel the first of two lines is as long as the box: Send is beside the last one only.
    func testTheFirstOfTwoLinesIsAsLongAsTheBox() {
        let box = AgentPaneComposerView(frame: .zero)
        box.agentButton.logo = AgentBrandLogo.forAgent("claude")
        for (button, title) in [(box.agentButton, "Claude Code"), (box.modelButton, "Sonnet 4.5"), (box.permissionButton, "Ask first"), (box.optionsButton, "Think: High")] {
            button.isHidden = false
            button.title = title
        }
        box.modelButton.pay = AgentPay(.key, "API key")
        box.frame.size = NSSize(width: 284, height: box.height(forWidth: 284))
        box.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(box.optionsButton.frame.minY, box.agentButton.frame.minY, "two lines")
        XCTAssertGreaterThanOrEqual(box.modelButton.frame.width, box.modelButton.width(short: true) - 0.5, "its name is whole")
        XCTAssertLessThanOrEqual(box.modelButton.frame.maxX, box.sendButton.frame.maxX + 0.5)
    }

    /// What it may do says less before the model's name is cut.
    func testTheModeGivesWayBeforeTheModelsName() {
        let box = AgentPaneComposerView(frame: .zero)
        box.agentButton.logo = AgentBrandLogo.forAgent("codex")
        for (button, title) in [(box.agentButton, "Codex"), (box.modelButton, "GPT-6.3-Astra"), (box.permissionButton, "Ask for approval"), (box.optionsButton, "Think: High")] {
            button.isHidden = false
            button.title = title
        }
        box.modelButton.pay = AgentPay(.plan, "Plus plan")
        box.optionsButton.shortTitle = "High"
        box.permissionButton.shortTitle = "Ask"
        box.permissionButton.glyph = ScribbleGlyph(mode: .asks)
        func isModeShort(_ width: CGFloat) -> Bool {
            box.frame.size = NSSize(width: width, height: box.height(forWidth: width))
            box.needsLayout = true
            box.layoutSubtreeIfNeeded()
            return box.permissionButton.isShort
        }
        XCTAssertFalse(isModeShort(700))
        XCTAssertTrue(isModeShort(340))
        XCTAssertGreaterThanOrEqual(box.permissionButton.frame.width, box.permissionButton.width(short: true, tight: box.permissionButton.isTight) - 0.5)
    }

    func testAScrollerNeverStandsOnTheRowsEnds() throws {
        let models = (0..<30).map { AgentPaneMenuItem(kind: .choice, id: "m\($0)", title: "Model \($0)", isOn: $0 == 25) }
        let menu = AgentPaneMenuView(name: "model", items: [.models(of: "Anthropic", pay: goPlan)] + models.prefix(20) + [.models(of: "Groq", pay: shellKey)] + models.suffix(10))
        let scroll = try XCTUnwrap(menu.subviews.compactMap { $0 as? NSScrollView }.first)
        scroll.scrollerStyle = .legacy
        menu.frame.size = NSSize(width: 300, height: menu.height(forWidth: 300))
        menu.needsLayout = true
        menu.layoutSubtreeIfNeeded()
        XCTAssertLessThan(scroll.contentSize.width, scroll.frame.width, "it takes room")
        for row in menu.rows { XCTAssertLessThanOrEqual(row.frame.maxX, scroll.contentSize.width) }
        let picked = try XCTUnwrap(menu.row("m25")), heading = try XCTUnwrap(menu.rows.last { $0.item.kind == .heading })
        XCTAssertTrue(scroll.documentVisibleRect.contains(picked.frame), "it opens at what is picked")
        XCTAssertTrue(scroll.documentVisibleRect.contains(heading.frame), "with what pays for it")
    }

    func testAFreeModelsRowSaysSo() {
        var free = AgentPaneMenuItem(kind: .choice, id: "a", title: "Big Pickle")
        free.pay = AgentPay(.free, "Free")
        XCTAssertEqual(AgentPaneMenuRow(item: free).accessibilityLabel(), "Big Pickle, Free")
    }

    func testTheMenusHeadingSaysWhoAndWhatPays() throws {
        let choice = AgentPaneMenuItem(kind: .choice, id: "a", title: "Opus")
        let menu = AgentPaneMenuView(name: "Model", items: [.models(of: "Anthropic", pay: nil), choice])
        let plain = try XCTUnwrap(menu.rows.first).height(forWidth: 300)
        menu.setItems([.models(of: "Anthropic", pay: shellKey), choice])
        let row = try XCTUnwrap(menu.rows.first)
        XCTAssertEqual(row.accessibilityLabel(), "Anthropic, API key, From your shell")
        XCTAssertGreaterThan(row.height(forWidth: 300), plain)
    }

    /// Until the agent has said it again, a new chat shows what paid last time.
    func testANewChatShowsWhatPaidUntilItsAgentSaysIt() {
        AgentPaneOptionsMemory.clear()
        defer { AgentPaneOptionsMemory.clear() }
        let bare = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "a", choices: [.init(value: "a", name: "A"), .init(value: "b", name: "B")])
        XCTAssertNil(AgentPaneOptionsMemory.paying([bare], for: .claude)[0].currentPay)
        AgentPaneOptionsMemory.remember([bare.paid { $0 == "a" ? self.goPlan : nil }], for: .claude)
        XCTAssertEqual(AgentPaneOptionsMemory.paying([bare], for: .claude)[0].currentPay, goPlan)
        XCTAssertNil(AgentPaneOptionsMemory.paying([bare], for: .codex)[0].currentPay, "per agent")
        let said = bare.paid { _ in self.shellKey }
        XCTAssertEqual(AgentPaneOptionsMemory.paying([said], for: .claude), [said], "what it says now counts")
        // Codex says it with its list: one without means that it isn't known.
        AgentPaneOptionsMemory.remember([said], for: .codex)
        XCTAssertEqual(AgentPaneOptionsMemory.predicted(for: .codex).first?.currentPay, shellKey)
        AgentPaneOptionsMemory.remember([bare], for: .codex)
        XCTAssertNil(AgentPaneOptionsMemory.predicted(for: .codex).first?.currentPay)
        AgentPaneOptionsMemory.remember([said], for: .opencode)
        NotificationCenter.default.post(name: OpenCodePayLook.signInsDidChange, object: nil)
        XCTAssertNil(AgentPaneOptionsMemory.predicted(for: .opencode).first?.currentPay, "somebody signed in or out")
    }

    func testAnIPhoneHearsIt() throws {
        let option = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "go/a", choices: [
            .init(value: "x/b", name: "Anthropic / Opus", pay: shellKey), .init(value: "go/a", name: "OpenCode Go / GLM", pay: goPlan),
        ])
        let sent = try JSONEncoder().encode(RemoteHostOptions.wire([option], of: .opencode))
        let got = try XCTUnwrap(try JSONDecoder().decode([RemoteOption].self, from: sent).first)
        XCTAssertEqual(got.choices.map(\.name), ["Opus", "GLM"])
        XCTAssertEqual(got.choices.map(\.group), ["Anthropic", "OpenCode Go"])
        XCTAssertEqual(got.choices.map(\.pay), [shellKey, goPlan])
        // One from a Mac that doesn't say, and one with a kind this Aere doesn't know.
        let other = try JSONDecoder().decode([RemoteOption.Choice].self, from: Data(#"[{"value":"a","name":"A"},{"value":"b","name":"B","pay":{"kind":"gift","name":"Gift"}}]"#.utf8))
        XCTAssertNil(other[0].pay)
        XCTAssertEqual(other[1].pay?.name, "Gift")
        XCTAssertEqual(other[1].pay?.isPerUse, false)
    }
}
