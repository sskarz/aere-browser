@testable import Aere_Browser
@testable import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Chat redesign) Settings, pictures and files, diffs and commands against the fake agent as a REAL child process, for
/// both protocols the pane speaks: ACP (Claude Code's adapter, Antigravity, Copilot) and Codex's app-server.
extension AgentPaneUnitTests {
    // MARK: ACP settings

    private func waitOptions(_ log: AgentChatLog) async -> [AgentChatConfigOption] {
        _ = await waitUntil { log.events.contains { if case .configOptions = $0 { true } else { false } } }
        return log.events.compactMap { if case .configOptions(let list) = $0 { list } else { nil } }.last ?? []
    }

    func testACPConfigOptionsListChangeAndRefuse() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(["--config"], scratch: scratch)
        let options = await waitOptions(log)
        XCTAssertEqual(options.map(\.id), ["model", "mode", "thought", "fast"])
        let model = try XCTUnwrap(options.first { $0.isModel })
        XCTAssertEqual(model.currentValue, "sonnet")
        XCTAssertEqual(model.currentName, "Sonnet 4.5")
        XCTAssertEqual(model.choices.map(\.value), ["opus", "sonnet", "haiku"], "groups are flattened in order")
        XCTAssertEqual(model.choices.first?.group, "Claude")
        XCTAssertEqual(model.choices.last?.group, "Other")
        XCTAssertEqual(model.choices.first?.description, "Most capable")
        let fast = try XCTUnwrap(options.first { $0.id == "fast" })
        XCTAssertTrue(fast.isBoolean)
        XCTAssertEqual(fast.currentValue, "false")

        var updated = try await client.setConfigOption("model", value: "opus")
        XCTAssertEqual(updated.first { $0.id == "model" }?.currentValue, "opus")
        // The agent may change other settings in its answer: switching to Plan turns thinking up.
        updated = try await client.setConfigOption("mode", value: "plan")
        XCTAssertEqual(updated.first { $0.id == "thought" }?.currentValue, "high", "the agent's whole list is taken")
        updated = try await client.setConfigOption("fast", value: "true")
        XCTAssertEqual(updated.first { $0.id == "fast" }?.currentValue, "true")
        try await ask(client, "settings")
        _ = await waitUntil { log.text.contains("settings:") }
        XCTAssertTrue(log.text.contains("settings: model=opus mode=plan thought=high fast=true"), log.text)

        // Values the agent didn't offer never go out.
        do {
            _ = try await client.setConfigOption("model", value: "gpt-9")
            XCTFail("an unknown model is refused")
        } catch {}
        do {
            _ = try await client.setConfigOption("nope", value: "x")
            XCTFail("an unknown setting is refused")
        } catch {}
        await client.close()
    }

    func testACPCurrentModeUpdateUpdatesConfigOptionsMode() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(["--config"], scratch: scratch)
        let initial = await waitOptions(log)
        XCTAssertEqual(initial.first { $0.category == "mode" }?.currentValue, "default")
        func modeEvents() -> [String] {
            log.events.compactMap { event -> String? in
                guard case .configOptions(let list) = event else { return nil }
                return list.first { $0.category == "mode" }?.currentValue
            }
        }

        // Unknown value is ignored and emits no event.
        let beforeBogus = modeEvents().count
        try await ask(client, "modeupdate-bogus")
        let sawBogus = await waitUntil { log.text.contains("bogus sent") }
        XCTAssertTrue(sawBogus)
        XCTAssertEqual(modeEvents().count, beforeBogus, "unknown mode update must not emit")
        XCTAssertEqual(modeEvents().last, "default")

        // Valid update changes mode, and a duplicate emits no extra event.
        try await ask(client, "modeupdate-dup")
        let updated = await waitUntil { modeEvents().last == "plan" && log.text.contains("dup sent") }
        XCTAssertTrue(updated, "current_mode_update must update a configOptions mode")
        XCTAssertEqual(modeEvents().count, beforeBogus + 1, "duplicate mode update must be suppressed")

        // Fallback `modeId` key also updates mode.
        try await ask(client, "modeupdate-id")
        let fellBack = await waitUntil { modeEvents().last == "acceptEdits" && log.text.contains("modeId sent") }
        XCTAssertTrue(fellBack, "modeId fallback key must update mode")
        await client.close()

        // Legacy mode also rejects unknown values.
        let (legacyClient, legacyLog, _) = try await startFake(["--legacy-models"], scratch: scratch)
        let legacyInit = await waitOptions(legacyLog)
        XCTAssertEqual(legacyInit.first { $0.id == AgentChatConfigParsing.legacyModeID }?.currentValue, "ask")
        try await ask(legacyClient, "modeupdate-bogus")
        let legacyDone = await waitUntil { legacyLog.text.contains("bogus sent") }
        XCTAssertTrue(legacyDone)
        let legacyFinal = legacyLog.events.compactMap { event -> [AgentChatConfigOption]? in if case .configOptions(let list) = event { list } else { nil } }.last ?? []
        XCTAssertEqual(legacyFinal.first { $0.id == AgentChatConfigParsing.legacyModeID }?.currentValue, "ask")
        await legacyClient.close()
    }

    func testACPLegacyModelsAndModesBecomeSettings() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(["--legacy-models"], scratch: scratch)
        let options = await waitOptions(log)
        let model = try XCTUnwrap(options.first { $0.id == AgentChatConfigParsing.legacyModelID })
        XCTAssertTrue(model.isModel)
        XCTAssertEqual(model.choices.map(\.value), ["fake-small", "fake-large"])
        let mode = try XCTUnwrap(options.first { $0.id == AgentChatConfigParsing.legacyModeID })
        XCTAssertEqual(mode.currentValue, "ask")
        _ = try await client.setConfigOption(AgentChatConfigParsing.legacyModelID, value: "fake-large")
        _ = try await client.setConfigOption(AgentChatConfigParsing.legacyModeID, value: "code")
        try await ask(client, "settings")
        _ = await waitUntil { log.text.contains("settings:") }
        XCTAssertTrue(log.text.contains("settings: model=fake-large mode=code"), log.text)
        await client.close()
    }

    func testACPAgentWithoutSettingsShowsNone() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        try await ask(client, "stream")
        let options = log.events.compactMap { if case .configOptions(let list) = $0 { list } else { nil } }.last ?? []
        XCTAssertTrue(options.isEmpty, "an agent that offers nothing gets no model picker")
        await client.close()
    }

    // MARK: ACP pictures and files

    private func attachmentFiles(_ scratch: AgentPaneScratch) throws -> (image: AgentChatAttachment, pdf: AgentChatAttachment,
                                                                          text: AgentChatAttachment) {
        let png = Self.tinyPNG()
        let imageURL = scratch.folder.appendingPathComponent("shot.png")
        try png.write(to: imageURL)
        let pdfURL = scratch.folder.appendingPathComponent("report.pdf")
        try Data("%PDF-1.4 fake".utf8).write(to: pdfURL)
        let textURL = scratch.folder.appendingPathComponent("notes.md")
        try Data("# Notes\nhello".utf8).write(to: textURL)
        return (AgentChatAttachment(fileURL: imageURL, name: "shot.png", mimeType: "image/png", byteCount: png.count, imageData: png),
                AgentChatAttachment(fileURL: pdfURL, name: "report.pdf", mimeType: "application/pdf", byteCount: 13),
                AgentChatAttachment(fileURL: textURL, name: "notes.md", mimeType: "text/markdown", byteCount: 13, text: "# Notes\nhello"))
    }

    static func tinyPNG(side: Int = 8) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        // Red pixels written as bytes: setColor(_:atX:y:) with an sRGB colour on this device-RGB rep leaves every pixel
        // transparent ("Unrecognized colorspace"), which made the thumbnails look blank.
        let bytes = rep.bitmapData!
        for row in 0..<side {
            for x in 0..<side {
                let i = row * rep.bytesPerRow + x * 4
                bytes[i] = 201; bytes[i + 1] = 41; bytes[i + 2] = 41; bytes[i + 3] = 255
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    func testACPImagesGoAsPicturesWhenTheAgentTakesThem() async throws {
        let scratch = try makeScratch()
        let files = try attachmentFiles(scratch)
        let (client, log, info) = try await startFake(["--images"], scratch: scratch)
        XCTAssertTrue(info.acceptsImages)
        _ = try await client.prompt([.text("echo"), .attachment(files.image), .attachment(files.pdf), .attachment(files.text)])
        _ = await waitUntil { log.text.contains("[resource") }
        XCTAssertTrue(log.text.contains("[image mime=image/png bytes=\(files.image.imageData!.count)]"), log.text)
        XCTAssertTrue(log.text.contains("[link uri=\(files.pdf.fileURL.absoluteString) name=report.pdf mime=application/pdf]"), log.text)
        XCTAssertTrue(log.text.contains("mime=text/markdown] # Notes\nhello"), "a text file goes inline: \(log.text)")
        await client.close()
    }

    func testACPImagesFallBackToLinksWhenTheAgentCantSeeThem() async throws {
        let scratch = try makeScratch()
        let files = try attachmentFiles(scratch)
        let (client, log, info) = try await startFake(["--no-embedded"], scratch: scratch)
        XCTAssertFalse(info.acceptsImages)
        _ = try await client.prompt([.text("echo"), .attachment(files.image), .attachment(files.text)])
        _ = await waitUntil { log.text.components(separatedBy: "[link").count == 3 }
        XCTAssertFalse(log.text.contains("[image"), "no picture block to an agent that can't take one")
        XCTAssertTrue(log.text.contains("[link uri=\(files.image.fileURL.absoluteString) name=shot.png mime=image/png]"), log.text)
        XCTAssertTrue(log.text.contains("name=notes.md"), "without embedded context a text file is a link too: \(log.text)")
        await client.close()
    }

    // MARK: ACP diffs and commands

    func testACPDiffsLocationsAndCommands() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        try await ask(client, "diff")
        _ = await waitUntil { log.text.contains("edited") }
        XCTAssertEqual(log.toolCalls.first?.paths, ["/tmp/project/main.swift"])
        let diff = try XCTUnwrap(log.toolUpdates.last?.diffs.first)
        XCTAssertEqual(diff.path, "/tmp/project/main.swift")
        XCTAssertEqual(diff.oldText, "let a = 1\nprint(a)\n")
        XCTAssertTrue(diff.newText.contains("print(\"done\")"))
        let rendered = AgentPaneDiffText.render(diff, font: .monospacedSystemFont(ofSize: 11, weight: .regular)).string
        XCTAssertTrue(rendered.contains("- let a = 1"), rendered)
        XCTAssertTrue(rendered.contains("+ let a = 2"), rendered)
        XCTAssertTrue(rendered.contains("+ print(\"done\")"), rendered)

        try await ask(client, "commands")
        _ = await waitUntil { log.events.contains { if case .commands = $0 { true } else { false } } }
        let commands: [AgentChatCommand] = log.events.compactMap { event -> [AgentChatCommand]? in if case .commands(let list) = event { list } else { nil } }.last ?? []
        XCTAssertEqual(commands.map(\.name), ["review", "web"])
        XCTAssertEqual(commands.last?.hint, "what to search")
        await client.close()
    }

    // MARK: Codex

    func testCodexModelListEffortAndTurnParameters() async throws {
        let scratch = try makeScratch()
        // The thread's own model ("fake") isn't in this account's list: the picker and the turn both use the model
        // Codex marks as this account's default (gpt-deep, on the list's second page), not the list's first entry.
        let (client, log, info) = try await startFake(codex: true, ["--models"], scratch: scratch)
        XCTAssertTrue(info.acceptsImages, "Codex takes pictures as local files")
        let options = await waitOptions(log)
        let model = try XCTUnwrap(options.first { $0.isModel })
        XCTAssertEqual(model.choices.map(\.value), ["gpt-fast", "gpt-deep"], "every page; hidden models stay hidden")
        XCTAssertEqual(model.currentValue, "gpt-deep", "the account's default model")
        let effort = try XCTUnwrap(options.first { $0.id == CodexAppServerClient.effortOptionID })
        XCTAssertEqual(effort.category, "thought_level")
        XCTAssertEqual(effort.choices.map(\.value), ["medium", "high"])
        XCTAssertEqual(effort.currentValue, "high")
        try await ask(client, "settings")
        _ = await waitUntil { log.text.contains("settings:") }
        XCTAssertTrue(log.text.contains(#"settings: {"effort": "high", "model": "gpt-deep"}"#),
                      "the first turn asks for the model the picker shows: \(log.text)")

        let updated = try await client.setConfigOption(CodexAppServerClient.modelOptionID, value: "gpt-fast")
        let newEffort = try XCTUnwrap(updated.first { $0.id == CodexAppServerClient.effortOptionID })
        XCTAssertEqual(newEffort.choices.map(\.value), ["low", "medium"], "efforts follow the model")
        XCTAssertEqual(newEffort.currentValue, "low", "the new model's default effort")
        try await ask(client, "settings again")
        _ = await waitUntil { log.text.contains(#""model": "gpt-fast""#) }
        XCTAssertTrue(log.text.contains(#"settings: {"effort": "low", "model": "gpt-fast"}"#), log.text)
        _ = try await client.setConfigOption(CodexAppServerClient.effortOptionID, value: "medium")
        try await ask(client, "settings once more")
        _ = await waitUntil { log.text.contains(#"{"effort": "medium", "model": "gpt-fast"}"#) }
        XCTAssertTrue(log.text.contains(#"settings: {"effort": "medium", "model": "gpt-fast"}"#), log.text)
        await client.close()
    }

    func testCodexKeepsTheModelItsOwnConfigPicks() async throws {
        let scratch = try makeScratch()
        // A listed model from the person's Codex config stays the current one.
        do {
            let (client, log, _) = try await startFake(codex: true, ["--models", "--thread-model", "gpt-fast"], scratch: scratch)
            let offered = await waitOptions(log)
            let model = try XCTUnwrap(offered.first { $0.isModel })
            XCTAssertEqual(model.currentValue, "gpt-fast")
            try await ask(client, "settings")
            _ = await waitUntil { log.text.contains("settings:") }
            XCTAssertTrue(log.text.contains(#""model": "gpt-fast""#), log.text)
            await client.close()
        }
        // A hidden model the config names is shown (and sent) as the current one; other hidden models stay out.
        do {
            let (client, log, _) = try await startFake(codex: true, ["--models", "--thread-model", "gpt-secret"], scratch: scratch)
            let offered = await waitOptions(log)
            let model = try XCTUnwrap(offered.first { $0.isModel })
            XCTAssertEqual(model.currentValue, "gpt-secret")
            XCTAssertEqual(model.choices.map(\.value), ["gpt-fast", "gpt-deep", "gpt-secret"])
            try await ask(client, "settings")
            _ = await waitUntil { log.text.contains("settings:") }
            XCTAssertTrue(log.text.contains(#""model": "gpt-secret""#), log.text)
            await client.close()
        }
        // With an API key, or another provider, model/list is only Codex's catalog: the configured model is kept.
        for extra in [["--api-key"], ["--provider", "ollama"]] {
            let (client, log, _) = try await startFake(codex: true, ["--models", "--thread-model", "llama3"] + extra, scratch: scratch)
            let offered = await waitOptions(log)
            let model = try XCTUnwrap(offered.first { $0.isModel })
            XCTAssertEqual(model.currentValue, "llama3", "\(extra)")
            XCTAssertEqual(model.choices.last?.value, "llama3")
            try await ask(client, "settings")
            _ = await waitUntil { log.text.contains("settings:") }
            XCTAssertTrue(log.text.contains(#""model": "llama3""#), "\(extra): \(log.text)")
            await client.close()
        }
        // Signed in with ChatGPT on OpenAI's models, a model the plan doesn't list gives way to the account's default.
        do {
            let (client, log, _) = try await startFake(codex: true, ["--models", "--thread-model", "gpt-6.1-sol"], scratch: scratch)
            let offered = await waitOptions(log)
            let model = try XCTUnwrap(offered.first { $0.isModel })
            XCTAssertEqual(model.currentValue, "gpt-deep")
            try await ask(client, "settings")
            _ = await waitUntil { log.text.contains("settings:") }
            XCTAssertTrue(log.text.contains(#""model": "gpt-deep""#), log.text)
            XCTAssertFalse(log.text.contains("gpt-6.1-sol"), log.text)
            await client.close()
        }
    }

    func testCodexWithoutModelListOffersNoPicker() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        try await ask(client, "stream")
        let options: [AgentChatConfigOption] = log.events.compactMap { event -> [AgentChatConfigOption]? in if case .configOptions(let list) = event { list } else { nil } }.last ?? []
        XCTAssertFalse(options.contains { $0.isModel }, "no model picker without Codex's model list")
        await client.close()
    }

    func testCodexPermissionsFollowItsConfigUntilPicked() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        let options = await waitOptions(log)
        let permissions = try XCTUnwrap(options.first { $0.id == CodexAppServerClient.permissionOptionID })
        XCTAssertEqual(permissions.category, "mode")
        XCTAssertEqual(permissions.currentValue, "read-only", "what Codex reported from its own config")
        XCTAssertEqual(permissions.choices.map(\.value), ["read-only", "auto", "full-access"])
        try await ask(client, "settings")
        _ = await waitUntil { log.text.contains("settings:") }
        XCTAssertTrue(log.text.contains("settings: {}"), "nothing sent until the person picks: \(log.text)")
        _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: "auto")
        try await ask(client, "settings again")
        _ = await waitUntil { log.text.contains("approvalPolicy") }
        XCTAssertTrue(log.text.contains(#""approvalPolicy": "on-request""#), log.text)
        XCTAssertTrue(log.text.contains(#""type": "workspaceWrite""#), log.text)
        do {
            _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: "yolo")
            XCTFail("only Codex's presets")
        } catch {}
        await client.close()
    }

    /// (2026-12-27) Bug class: Auto left out who answers Codex's requests, so it was the person or Codex by whether Codex trusted the folder.
    func testCodexsAutoHasItsOwnReviewerAndKeepsThePersonsNetwork() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, ["--reviews", "--network"], scratch: scratch)
        let options = await waitOptions(log)
        let permissions = try XCTUnwrap(options.first { $0.id == CodexAppServerClient.permissionOptionID })
        XCTAssertEqual(permissions.choices.map(\.value), ["read-only", "ask", "auto", "full-access"])
        XCTAssertEqual(permissions.currentValue, "read-only")
        for (mode, reviewer, sandbox) in [("auto", "auto_review", "workspaceWrite"), ("ask", "user", "workspaceWrite"), ("read-only", "user", "readOnly")] {
            _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: mode)
            let before = log.text.count
            try await ask(client, "settings")
            let isThere = await waitUntil { log.text.dropFirst(before).contains("settings: {") }
            XCTAssertTrue(isThere)
            let said = String(log.text.dropFirst(before))
            for part in [#""approvalPolicy": "on-request""#, "\"approvalsReviewer\": \"\(reviewer)\"", "\"type\": \"\(sandbox)\""] { XCTAssertTrue(said.contains(part), "\(mode): \(said)") }
            XCTAssertEqual(said.contains(#""networkAccess": true"#), sandbox == "workspaceWrite", said)
        }
        await client.close()
    }

    /// (2026-12-29) A Codex that lists its modes: what the organization rules out is gone, the person's own and one Aere never heard of are
    /// there under their names.
    func testCodexsModesComeFromCodex() async throws {
        let (client, log, _) = try await startFake(codex: true, ["--reviews", "--network", "--profiles"], scratch: try makeScratch())
        let options = await waitOptions(log)
        let permissions = try XCTUnwrap(options.first { $0.id == CodexAppServerClient.permissionOptionID })
        XCTAssertEqual(permissions.choices.map(\.value), ["read-only", "ask", "auto", "profile:mine", "profile:auto-free", "profile::newer"])
        XCTAssertEqual(permissions.choices.suffix(3).map(\.name), ["mine", "auto-free", "newer"])
        XCTAssertEqual(permissions.choices[3].description, "Keeps the secrets out")
        XCTAssertEqual(permissions.currentValue, "profile:mine", "it may allow more than Read only")
        XCTAssertEqual(AgentPanePermissionDefault.auto.match(permissions), "auto")
        for (mode, approval, reviewer, limits) in [("auto", "on-request", "auto_review", #""type": "workspaceWrite""#), ("read-only", "on-request", "user", #""type": "readOnly""#),
                                                   ("profile::newer", "on-request", "user", #""permissions": ":newer""#)] {
            _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: mode)
            let before = log.text.count
            try await ask(client, "settings")
            let isThere = await waitUntil { log.text.dropFirst(before).contains("settings: {") }
            XCTAssertTrue(isThere)
            let said = String(log.text.dropFirst(before))
            for part in ["\"approvalPolicy\": \"\(approval)\"", "\"approvalsReviewer\": \"\(reviewer)\"", limits] { XCTAssertTrue(said.contains(part), "\(mode): \(said)") }
            XCTAssertFalse(said.contains("permissions") && said.contains("sandboxPolicy"), "Codex refuses both together: \(said)")
            XCTAssertFalse(said.contains(#""networkAccess": true"#), "Codex reads no folder settings beside a profile")
        }
        do {
            _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: "full-access")
            XCTFail("the organization rules it out")
        } catch {}
        await client.close()
    }

    /// A thread comes back in the mode it was in last: that isn't what the person's config says.
    func testAReopenedCodexThreadIsNoFreerThanPicked() async throws {
        let scratch = try makeScratch(), store = scratch.path("threads.json")
        let mcp = AgentChatMCPServer(command: "/usr/bin/true", environment: [:])
        var thread = ""
        func reopen(_ extra: [String], picking mode: String) async throws -> (was: String, said: String) {
            let client = CodexAppServerClient(launch: try fakeLaunch(codex: true, ["--reviews", "--sessions", store] + extra, scratch: scratch))
            let log = AgentChatLog(client)
            _ = try await client.start()
            thread = thread.isEmpty ? try await client.newSession(AgentChatSessionOptions(mcpServer: mcp))
                : try await client.loadSession(thread, cwd: nil, options: AgentChatSessionOptions(mcpServer: mcp))
            let options = await waitOptions(log)
            let permissions = try XCTUnwrap(options.first { $0.id == CodexAppServerClient.permissionOptionID })
            _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: mode)
            let before = log.text.count
            try await ask(client, "settings")
            let isThere = await waitUntil { log.text.dropFirst(before).contains("settings: {") }
            XCTAssertTrue(isThere)
            await client.close()
            return (permissions.currentValue, String(log.text.dropFirst(before)))
        }
        _ = try await reopen([], picking: "auto")
        let auto = try await reopen(["--profiles", "--was-free"], picking: "auto")
        XCTAssertEqual(auto.was, "full-access", "Codex says it as work in a folder that is the whole disk")
        XCTAssertTrue(auto.said.contains(#""type": "workspaceWrite""#), auto.said)
        XCTAssertFalse(auto.said.contains("writableRoots") || auto.said.contains("networkAccess"), auto.said)
        let own = try await reopen(["--profiles", "--was-free"], picking: "profile:mine").said
        XCTAssertTrue(own.contains(#""approvalPolicy": "untrusted""#) && own.contains(#""approvalsReviewer": "user""#), own)
        // Full access ends what the person's profile keeps out: the thread is put back into it before the next mode.
        let client = CodexAppServerClient(launch: try fakeLaunch(codex: true, ["--reviews", "--sessions", store, "--profiles", "--was-free"], scratch: scratch))
        let log = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.loadSession(thread, cwd: nil, options: AgentChatSessionOptions(mcpServer: mcp))
        let before = log.text.count  // (what was said before is shown again)
        func said() -> [String] { String(log.text.dropFirst(before)).components(separatedBy: "settings: {") }
        for mode in ["full-access", "auto", "ask"] {
            _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: mode)
            try await ask(client, "settings")
        }
        let isThere = await waitUntil { said().count == 4 }
        XCTAssertTrue(isThere)
        await client.close()
        XCTAssertEqual(said().map { $0.contains("put in mine first; ") }, [false, true, false, false], "once, after Full access")
        // They gave it another name while the thread had Full access: it is closed again under that one, which a pick of the old one means, too.
        for (renames, mode, said) in [(["--renames"], "auto", "put in new first; settings: {"), (["--renames"], "profile:mine", #""permissions": "new""#),
                                      (["--renames-only"], "auto", nil), (["--renames", "--other-is-usual"], "profile:mine", nil)] as [([String], String, String?)] {
            let other = CodexAppServerClient(launch: try fakeLaunch(codex: true, ["--reviews", "--sessions", store, "--profiles", "--was-free"] + renames, scratch: scratch))
            let otherLog = AgentChatLog(other)
            _ = try await other.start()
            _ = try await other.loadSession(thread, cwd: nil, options: AgentChatSessionOptions(mcpServer: mcp))
            _ = try await other.setConfigOption(CodexAppServerClient.permissionOptionID, value: "full-access")
            try await ask(other, "settings")
            _ = try await other.setConfigOption(CodexAppServerClient.permissionOptionID, value: mode)
            if let said {
                try await ask(other, "settings")
                let isThere = await waitUntil { otherLog.text.contains(said) }
                XCTAssertTrue(isThere, "\(mode): \(otherLog.text)")
                let options = await waitOptions(otherLog)
                XCTAssertEqual(options.first { $0.id == CodexAppServerClient.permissionOptionID }?.choices.map(\.value).contains("profile:mine"), false)
            } else {
                do { try await ask(other, "settings"); XCTFail("\(renames): what the picked one keeps out would be open") } catch {}
            }
            await other.close()
        }
        // The profile it was in has another name now, or the config has none.
        let renamed = try await reopen(["--profiles", "--profile-gone"], picking: "auto")
        XCTAssertTrue(renamed.said.contains(#""type": "workspaceWrite""#), renamed.said)
        let gone = try await reopen(["--profile-gone"], picking: "read-only").said
        XCTAssertTrue(gone.contains(#""type": "readOnly""#), gone)
    }

    /// Their organization doesn't allow the network their settings ask for: the message goes without it, and so do those after it.
    func testCodexGoesWithoutTheNetworkAnOrganizationRefuses() async throws {
        let (client, log, _) = try await startFake(codex: true, ["--reviews", "--network", "--network-refused"], scratch: try makeScratch())
        _ = await waitOptions(log)
        _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: "auto")
        for count in 1...2 {
            try await ask(client, "settings")
            let isThere = await waitUntil { log.text.components(separatedBy: #""type": "workspaceWrite""#).count == count + 1 }
            XCTAssertTrue(isThere, log.text)
        }
        XCTAssertFalse(log.text.contains("networkAccess"), log.text)
        XCTAssertFalse(log.text.contains("refused 2"), "asked for once: \(log.text)")
        await client.close()
        // A mode it refuses for another reason: nothing starts in the one before.
        let (other, otherLog, _) = try await startFake(codex: true, ["--reviews", "--modes-refused"], scratch: try makeScratch())
        _ = await waitOptions(otherLog)
        _ = try await other.setConfigOption(CodexAppServerClient.permissionOptionID, value: "auto")
        do { try await ask(other, "/compact"); XCTFail("it was refused") } catch {}
        await other.close()
    }

    /// The person's settings for work in a folder go along whole, those Codex gets later too.
    func testCodexsFolderSettingsGoAlongWhole() {
        let policy = CodexAppServerClient.workspacePolicy(["network_access": true, "writable_roots": ["/tmp/a"], "exclude_slash_tmp": false, "some_later_key": 3, "unset": NSNull()])
        XCTAssertEqual(policy as NSDictionary, ["type": "workspaceWrite", "networkAccess": true, "writableRoots": ["/tmp/a"], "excludeSlashTmp": false, "someLaterKey": 3] as NSDictionary)
    }

    /// An organization that rules the reviewer out: Auto is again the mode that asks the person, and there is no second one.
    func testCodexWithoutItsReviewerAsksThePerson() async throws {
        let (client, log, _) = try await startFake(codex: true, ["--reviews", "--no-own-reviewer"], scratch: try makeScratch())
        let options = await waitOptions(log)
        let permissions = try XCTUnwrap(options.first { $0.id == CodexAppServerClient.permissionOptionID })
        XCTAssertEqual(permissions.choices.map(\.value), ["read-only", "auto", "full-access"])
        XCTAssertEqual(permissions.choices[1].description, "Works in its folder, asks you for the rest")
        _ = try await client.setConfigOption(CodexAppServerClient.permissionOptionID, value: "auto")
        try await ask(client, "settings")
        _ = await waitUntil { log.text.contains("settings: {") }
        XCTAssertTrue(log.text.contains(#""approvalsReviewer": "user""#), log.text)
        await client.close()
    }

    /// What its reviewer refuses comes as something the person can still allow, and that goes back to Codex as it said it.
    func testWhatCodexHeldBackCanBeAllowed() async throws {
        let (client, log, _) = try await startFake(codex: true, ["--reviews"], scratch: try makeScratch())
        try await ask(client, "held")
        let held = try XCTUnwrap(log.events.compactMap { if case .held(let held) = $0 { held } else { nil } }.first)
        XCTAssertTrue(held.isWholeStep)
        XCTAssertTrue(held.request.isHeld)
        XCTAssertEqual(held.request.toolCall.id, "h0", "the step it was about")
        XCTAssertEqual(held.request.toolCall.title, "git push", "without the shell around it")
        XCTAssertEqual(held.request.toolCall.detail, "Nobody asked for it.")
        XCTAssertEqual(held.request.options.map(\.kind), ["reject_once", "allow_once"])
        XCTAssertEqual(AgentPanePermissionText.held(held.request.toolCall, cwd: "/tmp"), "git push")
        XCTAssertEqual(AgentPanePermissionText.held(held.request.toolCall, cwd: "/"), "git push  (in /tmp)")
        try await client.allowHeld(held.approval)
        try await ask(client, "Go ahead")
        let isTold = await waitUntil { log.text.contains("approved: {") }
        XCTAssertTrue(isTold)
        for part in [#""command": "/bin/zsh -lc 'git push'""#, #""source": "unified_exec""#, #""risk_level": "high""#, #""status": "denied""#] { XCTAssertTrue(log.text.contains(part), log.text) }
        await client.close()
    }

    func testCodexImagesGoAsLocalFilesAndDiffsArrive() async throws {
        let scratch = try makeScratch()
        let files = try attachmentFiles(scratch)
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        _ = try await client.prompt([.text("echo"), .attachment(files.image), .attachment(files.pdf)])
        _ = await waitUntil { log.text.contains("localImage") }
        XCTAssertTrue(log.text.contains("[localImage shot.png exists=True]"), log.text)
        XCTAssertTrue(log.text.contains("report.pdf"), "other files are named by path: \(log.text)")

        try await ask(client, "diff")
        _ = await waitUntil { log.text.contains("edited") }
        let call = try XCTUnwrap((log.toolCalls + log.toolUpdates).last { $0.id == "f1" })
        XCTAssertEqual(call.paths, ["/tmp/project/main.swift"])
        let diff = try XCTUnwrap(call.diffs.first)
        XCTAssertNil(diff.oldText, "Codex sends a unified diff")
        let rendered = AgentPaneDiffText.render(diff, font: .monospacedSystemFont(ofSize: 11, weight: .regular)).string
        XCTAssertTrue(rendered.contains("+let a = 2") || rendered.contains("+ let a = 2"), rendered)
        await client.close()
    }

    func testCodexPermissionsRequestApprovalShowsCardAndSanitizesReply() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        // Empty/malformed permission requests reply empty without showing a card.
        try await ask(client, "grantperm-empty")
        let emptyReplied = await waitUntil { log.text.contains("grantperm-empty: ") }
        XCTAssertTrue(emptyReplied, log.text)
        XCTAssertTrue(log.text.contains(#"grantperm-empty: {"permissions": {}, "scope": "turn"}"#), log.text)
        XCTAssertTrue(log.permissions.isEmpty)

        // Real permission request surfaces a card showing full paths alongside reason, and replies with chosen scope and only schema-valid keys.
        for (answer, expectedScope, expectsGranted) in [
            (AgentChatPermissionAnswer.selected(optionID: "turn"), "turn", true),
            (.selected(optionID: "session"), "session", true),
            (.selected(optionID: "decline"), "turn", false),
            (.cancelled, "turn", false),
        ] {
            let before = log.permissions.count
            let beforeText = log.text.count
            let turn = Task { try await client.prompt([.text("grantperm")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked)
            let request = try XCTUnwrap(log.permissions.last)
            XCTAssertEqual(request.toolCall.title, "Allow file and network access")
            XCTAssertTrue(request.toolCall.goesFurther)
            XCTAssertEqual(request.options.map(\.id), ["turn", "session", "decline"])
            XCTAssertEqual(request.options.map(\.kind), ["allow_once", "allow_always", "reject_once"])
            // Verify Mac card visibly displays actual requested paths and network alongside reason.
            if expectedScope == "turn", expectsGranted {
                let grantLines = try XCTUnwrap(AgentPanePermissionText.permissionGrantLines(request.toolCall))
                XCTAssertTrue(grantLines.contains("Network: enabled"), grantLines)
                XCTAssertTrue(grantLines.contains("Read: /tmp/in"), grantLines)
                XCTAssertTrue(grantLines.contains("Write: /tmp/out"), grantLines)
                let card = AgentPanePermissionCard(request: request, agentName: "Codex")
                XCTAssertTrue((card.accessibilityValue() as? String)?.contains("/tmp/out") == true)
                XCTAssertEqual(card.buttons.map(\.option.id), ["turn", "session", "decline"])
            }
            await client.respond(to: request.id, with: answer)
            _ = try await turn.value
            let got = await waitUntil { log.text.dropFirst(beforeText).contains("grantperm: ") }
            XCTAssertTrue(got, "\(log.text)")
            let line = String(log.text.dropFirst(beforeText))
            XCTAssertTrue(line.contains("\"scope\": \"\(expectedScope)\""), line)
            XCTAssertFalse(line.contains("ignoredExtra"), "unknown keys must be stripped: \(line)")
            if expectsGranted {
                XCTAssertTrue(line.contains(#""network": {"enabled": true}"#), line)
                XCTAssertTrue(line.contains(#""read": ["/tmp/in"]"#), line)
                XCTAssertTrue(line.contains(#""write": ["/tmp/out"]"#), line)
            } else {
                XCTAssertTrue(line.contains(#""permissions": {}"#), line)
            }
        }

        // Oversized (> 64 KiB) permission request renders as decline-only.
        do {
            let before = log.permissions.count
            let beforeText = log.text.count
            let turn = Task { try await client.prompt([.text("grantperm-cut")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked)
            let request = try XCTUnwrap(log.permissions.last)
            XCTAssertTrue(request.toolCall.isInputCut)
            XCTAssertEqual(request.options.map(\.id), ["decline"])
            let card = AgentPanePermissionCard(request: request, agentName: "Codex")
            XCTAssertEqual(card.buttons.map(\.option.id), ["decline"])
            await client.respond(to: request.id, with: .selected(optionID: "decline"))
            _ = try await turn.value
            let got = await waitUntil { log.text.dropFirst(beforeText).contains("grantperm-cut: ") }
            XCTAssertTrue(got, log.text)
            XCTAssertTrue(log.text.dropFirst(beforeText).contains(#""permissions": {}"#))
        }

        // Reusing an existing itemId never inherits stale diffs/plans from tools[itemID].
        do {
            let before = log.permissions.count
            let turn = Task { try await client.prompt([.text("grantperm-stale")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked)
            let request = try XCTUnwrap(log.permissions.last)
            XCTAssertTrue(request.toolCall.diffs.isEmpty, "must not inherit stale fileChange diffs")
            XCTAssertNil(request.toolCall.plan)
            await client.respond(to: request.id, with: .selected(optionID: "decline"))
            _ = try await turn.value
        }

        // Storm past maxPendingPermissions (16): 17th request is answered empty without queueing.
        do {
            let before = log.permissions.count
            let turn = Task { try await client.prompt([.text("grantperm-storm")]) }
            let asked = await waitUntil { log.permissions.count == before + CodexAppServerClient.maxPendingPermissions }
            XCTAssertTrue(asked)
            await client.cancel()
            _ = try? await turn.value
            let stormDone = await waitUntil { log.text.contains("grantperm-storm: ") }
            XCTAssertTrue(stormDone, log.text)
            XCTAssertTrue(log.text.contains("grantperm-storm: total=17 empty=17"), log.text)
        }
        await client.close()
    }

    func testCodexSanitizedPermissionsRejectsMalformedAndBoolIntBridging() throws {
        // Malformed / non-grant requests return nil.
        XCTAssertNil(CodexAppServerClient.sanitizedPermissions(nil))
        XCTAssertNil(CodexAppServerClient.sanitizedPermissions([:]))
        XCTAssertNil(CodexAppServerClient.sanitizedPermissions(["network": ["enabled": false]]))
        let jsonIntEnabled = try JSONSerialization.jsonObject(with: Data(#"{"network":{"enabled":1}}"#.utf8))
        XCTAssertNil(CodexAppServerClient.sanitizedPermissions(jsonIntEnabled), "1 must not bridge to Bool true")
        let jsonBoolDepth = try JSONSerialization.jsonObject(with: Data(#"{"fileSystem":{"read":["/tmp"],"globScanMaxDepth":true}}"#.utf8))
        let cleanedDepth = try XCTUnwrap(CodexAppServerClient.sanitizedPermissions(jsonBoolDepth))
        XCTAssertNil((cleanedDepth["fileSystem"] as? [String: Any])?["globScanMaxDepth"], "true must not bridge to Int 1")
        XCTAssertNil(CodexAppServerClient.sanitizedPermissions(["fileSystem": ["globScanMaxDepth": 2]]))
        XCTAssertNil(CodexAppServerClient.sanitizedPermissions(["fileSystem": ["read": [123]]]))
        XCTAssertNil(CodexAppServerClient.sanitizedPermissions(["fileSystem": ["write": [""]]]))
        XCTAssertNil(CodexAppServerClient.sanitizedPermissions(["fileSystem": ["entries": [["access": "bogus", "path": ["type": "path", "path": "/tmp"]]]]]))
        // Valid entries + real positive depth pass.
        let valid = try JSONSerialization.jsonObject(with: Data(#"{"network":{"enabled":true},"fileSystem":{"entries":[{"access":"read","path":{"type":"path","path":"/tmp"}},{"access":"write","path":{"type":"glob_pattern","pattern":"*.swift"}},{"access":"deny","path":{"type":"special","value":{"kind":"project_roots","subpath":".env"}}}],"globScanMaxDepth":3}}"#.utf8))
        let sanitized = try XCTUnwrap(CodexAppServerClient.sanitizedPermissions(valid))
        XCTAssertEqual((sanitized["network"] as? [String: Bool])?["enabled"], true)
        XCTAssertEqual((sanitized["fileSystem"] as? [String: Any])?["globScanMaxDepth"] as? Int, 3)
        XCTAssertEqual(((sanitized["fileSystem"] as? [String: Any])?["entries"] as? [Any])?.count, 3)
        // 2^63 (Double(Int.max) rounded up) is rejected to avoid overflow.
        let hugeDepth = try JSONSerialization.jsonObject(with: Data(#"{"fileSystem":{"read":["/tmp"],"globScanMaxDepth":9223372036854775808}}"#.utf8))
        let cleanedHuge = try XCTUnwrap(CodexAppServerClient.sanitizedPermissions(hugeDepth))
        XCTAssertNil((cleanedHuge["fileSystem"] as? [String: Any])?["globScanMaxDepth"])
        // Multi-line permission grant cards keep maximumNumberOfLines == 0 after frame(over:) and strip bidi overrides.
        let manyPaths = (0..<12).map { "/tmp/path-\($0)-\u{202E}txt" }
        var grantCall = AgentChatToolCall(id: "g-card", title: "Allow file access", kind: "other", status: .pending)
        grantCall.goesFurther = true
        grantCall.take(input: ["fileSystem": ["write": manyPaths]])
        grantCall.giveReason("Need\u{202E}access\nline two")
        let grantRequest = AgentChatPermissionRequest(id: "g-req", toolCall: grantCall, options: [
            .init(id: "turn", name: "Allow for this turn", kind: "allow_once"),
            .init(id: "decline", name: "Don't allow", kind: "reject_once"),
        ])
        let grantCard = AgentPanePermissionCard(request: grantRequest, agentName: "Codex")
        grantCard.frame = grantCard.frame(over: NSRect(x: 0, y: 0, width: 420, height: 260))
        grantCard.layoutSubtreeIfNeeded()
        XCTAssertEqual(grantCard.detailMaximumNumberOfLines, 0, "fitLines must never clamp scrollable permission grants")
        XCTAssertFalse(grantCard.detailDisplayedText.contains("\u{202E}"), "bidi overrides must be stripped from grant cards")
        XCTAssertTrue(grantCard.detailDisplayedText.contains("line two"), "newlines in reason must be preserved")
        XCTAssertTrue(grantCard.detailDisplayedText.contains("/tmp/path-11-txt"), "all grant lines must remain present")
    }

    func testCodexApprovalChoicesBoundsAndAmendmentValidation() {
        // Absent / empty / all-invalid fall back to standard 3 options.
        for raw: Any? in [nil, [], ["unknown"]] {
            XCTAssertEqual(CodexAppServerClient.approvalChoices(from: raw, allowAmendments: true).options.map(\.id),
                           ["accept", "acceptForSession", "decline"])
        }
        // humanCommand fallback offers only accept, decline, cancel.
        XCTAssertEqual(CodexAppServerClient.approvalChoices(from: nil, allowAmendments: false, isHumanCommand: true).options.map(\.id),
                       ["accept", "decline", "cancel"])
        // Oversized (> 90 char label) and control-char amendments are omitted rather than truncated.
        let longHost = String(repeating: "a", count: 85) + ".evil.com"
        let decisions: [Any] = [
            "accept",
            ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["action": "allow", "host": longHost]]],
            ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["action": "allow", "host": "good.com\nevil.com"]]],
            ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": [String(repeating: "x", count: 90)]]],
            "decline",
            "cancel",
        ]
        let parsed = CodexAppServerClient.approvalChoices(from: decisions, allowAmendments: true)
        XCTAssertEqual(parsed.options.map(\.id), ["accept", "decline", "cancel"])
        // Even > maxApprovalDecisions non-reject options never drop decline or cancel.
        var many: [Any] = (0..<20).map { ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["action": "allow", "host": "h\($0).example"]]] }
        many += ["decline", "cancel"]
        let capped = CodexAppServerClient.approvalChoices(from: many, allowAmendments: true)
        XCTAssertEqual(capped.options.filter { !$0.kind.hasPrefix("reject") }.count, CodexAppServerClient.maxApprovalDecisions)
        XCTAssertTrue(capped.options.contains { $0.id == "decline" })
        XCTAssertTrue(capped.options.contains { $0.id == "cancel" })
        // Reject entries are deduplicated/capped while always preserving decline and cancel.
        var denyFlood: [Any] = ["decline", "decline", "cancel", "cancel"]
        denyFlood += (0..<25).map { ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["action": "deny", "host": "d\($0).example"]]] }
        denyFlood += ["decline", "cancel"]
        let cappedRejects = CodexAppServerClient.approvalChoices(from: denyFlood, allowAmendments: true)
        XCTAssertEqual(cappedRejects.options.filter { $0.id == "decline" }.count, 1)
        XCTAssertEqual(cappedRejects.options.filter { $0.id == "cancel" }.count, 1)
        XCTAssertEqual(cappedRejects.options.filter { $0.id.hasPrefix("applyNetworkPolicyAmendment") }.count, CodexAppServerClient.maxApprovalDecisions)
    }

    func testCodexAvailableDecisionsRoundTripEveryFormat() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        let cases: [(id: String, kind: String, expected: String)] = [
            ("accept", "allow_once", #"{"decision": "accept"}"#),
            ("acceptForSession", "allow_always", #"{"decision": "acceptForSession"}"#),
            ("acceptWithExecpolicyAmendment", "allow_always", #"{"decision": {"acceptWithExecpolicyAmendment": {"execpolicy_amendment": ["curl", "https://example.com"]}}}"#),
            ("applyNetworkPolicyAmendment", "allow_always", #"{"decision": {"applyNetworkPolicyAmendment": {"network_policy_amendment": {"action": "allow", "host": "example.com"}}}}"#),
            ("applyNetworkPolicyAmendment.2", "reject_always", #"{"decision": {"applyNetworkPolicyAmendment": {"network_policy_amendment": {"action": "deny", "host": "evil.example"}}}}"#),
            ("decline", "reject_once", #"{"decision": "decline"}"#),
            ("cancel", "reject_once", #"{"decision": "cancel"}"#),
        ]
        for (optionID, expectedKind, expectedJSON) in cases {
            let before = log.permissions.count
            let beforeText = log.text.count
            let turn = Task { try await client.prompt([.text("decisions")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked)
            let request = try XCTUnwrap(log.permissions.last)
            XCTAssertEqual(request.options.map(\.id), cases.map(\.id))
            XCTAssertEqual(request.options.first { $0.id == optionID }?.kind, expectedKind)
            // Mac permission card must render all 7 options without dropping decline or cancel.
            if optionID == "accept" {
                let card = AgentPanePermissionCard(request: request, agentName: "Codex")
                XCTAssertEqual(card.buttons.map(\.option.id), cases.map(\.id))
            }
            await client.respond(to: request.id, with: .selected(optionID: optionID))
            _ = try await turn.value
            let got = await waitUntil { log.text.dropFirst(beforeText).contains("decisions: ") }
            XCTAssertTrue(got, "\(optionID): \(log.text)")
            let line = String(log.text.dropFirst(beforeText))
            XCTAssertTrue(line.contains("decisions: \(expectedJSON)"), "\(optionID): \(line)")
        }
        // humanCommand fallback offers only accept/decline/cancel.
        do {
            let before = log.permissions.count
            let turn = Task { try await client.prompt([.text("decisions-human")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked)
            let request = try XCTUnwrap(log.permissions.last)
            XCTAssertEqual(request.options.map(\.id), ["accept", "decline", "cancel"])
            await client.respond(to: request.id, with: .selected(optionID: "cancel"))
            _ = try await turn.value
        }
        // fileChange ignores execpolicy amendments (allowAmendments: false).
        do {
            let before = log.permissions.count
            let turn = Task { try await client.prompt([.text("decisions-file")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked)
            let request = try XCTUnwrap(log.permissions.last)
            XCTAssertEqual(request.options.map(\.id), ["accept", "decline", "cancel"])
            await client.respond(to: request.id, with: .selected(optionID: "decline"))
            _ = try await turn.value
        }
        await client.close()
    }

    func testCodexServiceTiersAreAdvertisedAndResetAcrossModels() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, ["--models", "--service-tiers"], scratch: scratch)
        let options = await waitOptions(log)
        let tier = try XCTUnwrap(options.first { $0.id == CodexAppServerClient.serviceTierOptionID })
        XCTAssertEqual(tier.name, "Speed")
        XCTAssertEqual(tier.category, "model_config")
        XCTAssertEqual(tier.currentValue, "default", "Standard is shown when live Codex reports serviceTier nil")
        XCTAssertEqual(tier.choices.map(\.value), ["default", "priority", "ultrafast"])
        XCTAssertEqual(tier.choices.map(\.name), ["Standard", "Fast", "Ultra Fast"])
        XCTAssertNil(tier.choices[0].description)

        // Nothing overridden until the person picks a tier.
        try await ask(client, "settings")
        let saw1 = await waitUntil { log.text.contains("settings:") }
        XCTAssertTrue(saw1, log.text)
        XCTAssertFalse(log.text.contains("serviceTier"), log.text)

        // Invalid tier is rejected.
        do {
            _ = try await client.setConfigOption(CodexAppServerClient.serviceTierOptionID, value: "bogus")
            XCTFail("invalid tier must be rejected")
        } catch {}

        // Picking a tier sends it on turn/start.
        let picked = try await client.setConfigOption(CodexAppServerClient.serviceTierOptionID, value: "ultrafast")
        XCTAssertEqual(picked.first { $0.id == CodexAppServerClient.serviceTierOptionID }?.currentValue, "ultrafast")
        let before = log.text.count
        try await ask(client, "settings")
        let saw2 = await waitUntil { log.text.dropFirst(before).contains("settings:") }
        XCTAssertTrue(saw2, String(log.text.dropFirst(before)))
        XCTAssertTrue(String(log.text.dropFirst(before)).contains(#""serviceTier": "ultrafast""#), String(log.text.dropFirst(before)))

        // Switching to a model without that sticky tier sends "default" to clear it on the next turn.
        let switched = try await client.setConfigOption(CodexAppServerClient.modelOptionID, value: "gpt-fast")
        let newTier = try XCTUnwrap(switched.first { $0.id == CodexAppServerClient.serviceTierOptionID })
        XCTAssertEqual(newTier.choices.map(\.value), ["default", "priority"])
        XCTAssertEqual(newTier.currentValue, "default")
        let before2 = log.text.count
        try await ask(client, "settings")
        let saw3 = await waitUntil { log.text.dropFirst(before2).contains("settings:") }
        XCTAssertTrue(saw3, String(log.text.dropFirst(before2)))
        XCTAssertTrue(String(log.text.dropFirst(before2)).contains(#""serviceTier": "default""#), String(log.text.dropFirst(before2)))

        // Subsequent turn after reset omits serviceTier.
        let before3 = log.text.count
        try await ask(client, "settings")
        let saw4 = await waitUntil { log.text.dropFirst(before3).contains("settings:") }
        XCTAssertTrue(saw4, String(log.text.dropFirst(before3)))
        XCTAssertFalse(String(log.text.dropFirst(before3)).contains("serviceTier"), String(log.text.dropFirst(before3)))

        // Switching to a model with no serviceTiers clears a sticky tier too.
        _ = try await client.setConfigOption(CodexAppServerClient.serviceTierOptionID, value: "priority")
        let before4 = log.text.count
        try await ask(client, "settings")
        let saw5 = await waitUntil { log.text.dropFirst(before4).contains("settings:") }
        XCTAssertTrue(saw5)
        let plain = try await client.setConfigOption(CodexAppServerClient.modelOptionID, value: "gpt-plain")
        XCTAssertNil(plain.first { $0.id == CodexAppServerClient.serviceTierOptionID })
        let before5 = log.text.count
        try await ask(client, "settings")
        let saw6 = await waitUntil { log.text.dropFirst(before5).contains("settings:") }
        XCTAssertTrue(saw6)
        XCTAssertTrue(String(log.text.dropFirst(before5)).contains(#""serviceTier": "default""#), String(log.text.dropFirst(before5)))
        await client.close()

        // adoptThread preserves thread.serviceTier without sending an override until changed.
        let (presetClient, presetLog, _) = try await startFake(codex: true, ["--models", "--service-tiers", "--thread-tier", "priority"], scratch: scratch)
        let presetOpts = await waitOptions(presetLog)
        XCTAssertEqual(presetOpts.first { $0.id == CodexAppServerClient.serviceTierOptionID }?.currentValue, "priority")
        try await ask(presetClient, "settings")
        let sawPreset = await waitUntil { presetLog.text.contains("settings:") }
        XCTAssertTrue(sawPreset)
        XCTAssertFalse(presetLog.text.contains("serviceTier"), "thread tier isn't overridden until changed")
        await presetClient.close()

        // defaultServiceTier is preselected when thread.serviceTier is nil.
        let (defClient, defLog, _) = try await startFake(codex: true, ["--models", "--service-tiers", "--default-tier", "priority"], scratch: scratch)
        let defOpts = await waitOptions(defLog)
        XCTAssertEqual(defOpts.first { $0.id == CodexAppServerClient.serviceTierOptionID }?.currentValue, "priority")
        await defClient.close()
    }
}
