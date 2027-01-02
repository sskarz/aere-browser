//
//  RemoteHostUnitTests.swift
//  Aere BrowserUnitTests
//

@testable import Aere_Browser
@testable import AereAgentKit
import Darwin
import Foundation
import os
import XCTest

/// Bug class: an agent on the Mac that is shared logs in to it over SSH and lets a device in as if it were the person.
final class RemoteHostUnitTests: XCTestCase {
    private func login(_ here: String, _ there: String) -> RemoteLoginOrigin.Connection { .init(here: here, there: there) }

    func testALongFileKeepsThePartThatChanges() {
        let lines = (1...20_000).map { "line \($0)" }
        var changed = lines
        changed[15_000] = "another"
        let (diff, isCut) = AgentChatDiff.fitting(path: "/a.txt", old: lines.joined(separator: "\n"), new: changed.joined(separator: "\n"))
        XCTAssertFalse(isCut)
        XCTAssertEqual(diff.oldText, "line 14998\nline 14999\nline 15000\nline 15001\nline 15002\nline 15003\nline 15004\n")
        XCTAssertEqual(diff.newText, "line 14998\nline 14999\nline 15000\nanother\nline 15002\nline 15003\nline 15004\n")

        let other = AgentChatDiff.fitting(path: "/a.txt", old: lines.joined(separator: "\n"), new: lines.map { $0 + "!" }.joined(separator: "\n"))
        XCTAssertTrue(other.isCut, "all of it changes")
        let short = AgentChatDiff.fitting(path: "/a.txt", old: "a\nb", new: "a\nc")
        XCTAssertEqual(short.diff.oldText, "a\nb", "a short file stays whole")
        XCTAssertFalse(short.isCut)
    }

    func testOnlyALoginFromAnotherMachineCounts() {
        let own: Set<String> = ["192.168.1.4", "100.90.1.2", "fe80::4", "127.0.0.1", "::1"]
        XCTAssertTrue(RemoteLoginOrigin.isElsewhere([login("192.168.1.4", "192.168.1.7")], own: own))
        XCTAssertTrue(RemoteLoginOrigin.isElsewhere([login("fe80::4", "fe80::7%en0")], own: own))
        for (here, there) in [("127.0.0.1", "127.0.0.1"), ("::1", "::1"), ("::ffff:127.0.0.1", "::ffff:127.0.0.1"), ("192.168.1.4", "192.168.1.4"),
                              ("192.168.1.4", "100.90.1.2"), ("::ffff:192.168.1.4", "::ffff:100.90.1.2"), ("fe80::4%en0", "fe80::4%en0")] {
            XCTAssertFalse(RemoteLoginOrigin.isElsewhere([login(here, there)], own: own), "\(here) from \(there)")
        }
        XCTAssertFalse(RemoteLoginOrigin.isElsewhere([], own: own), "nothing could be read: not let in")
        XCTAssertFalse(RemoteLoginOrigin.isElsewhere([login("192.168.1.4", "192.168.1.7"), login("127.0.0.1", "127.0.0.1")], own: own), "one login inside another")
    }

    /// Every group of the threads panel travels, Ready for review too; only finished threads are cut.
    @MainActor
    func testEveryGroupOfThreadsTravels() {
        func row(_ group: ProjectThreadsModel.Group) -> ProjectThreadsModel.Row {
            ProjectThreadsModel.Row(id: .live(UUID()), kind: .codex, threadID: nil, name: group.name, agentName: "Codex", line: "", since: nil,
                                    group: group, question: nil, isSelected: false)
        }
        let groups = ProjectThreadsModel.Group.allCases
        XCTAssertEqual(RemoteHostChats.travelling(.init(rows: groups.map(row))).map(\.group), groups)
        XCTAssertEqual(groups.map { RemoteIn.row(RemoteOut.thread(row($0)), isSelected: false).group }, groups, "and arrives as it left")
        XCTAssertEqual(RemoteHostChats.travelling(.init(rows: (0..<60).map { _ in row(.resolved) })).count, RemoteHostChats.maxResolved)
    }

    /// What hangs under a thread's line at home is there on the other Mac too, but only addresses of pull requests.
    @MainActor
    func testAThreadsDotBranchAndPullRequestsTravel() throws {
        var row = ProjectThreadsModel.Row(id: .live(UUID()), kind: .codex, threadID: "t3", name: "Fix export", agentName: "Codex", line: "", since: nil,
                                          group: .review, question: nil, isSelected: false)
        XCTAssertEqual(RemoteIn.row(RemoteOut.thread(row), isSelected: false), row)
        row.isUnread = true
        row.branch = "aere/codex-3f2a"
        row.pullRequests = [.init(number: 42, url: try XCTUnwrap(URL(string: "https://github.com/acme/app/pull/42")))]
        XCTAssertEqual(RemoteIn.row(RemoteOut.thread(row), isSelected: false), row)
        var odd = RemoteOut.thread(row)
        odd.pulls = ["file:///etc/hosts", "https://example.com/pull/42"]
        odd.branch = "  "
        XCTAssertEqual(RemoteIn.row(odd, isSelected: false).pullRequests, [])
        odd.pulls = ["https://github.com/acme/app/pull/42/../../../../evil/repo"]
        XCTAssertEqual(RemoteIn.row(odd, isSelected: false).pullRequests, row.pullRequests, "only the pull request itself opens")
        XCTAssertNil(RemoteIn.row(odd, isSelected: false).branch)
    }

    /// A keychain that is locked when what a device may changes gets it once it opens, and only the last one.
    @MainActor
    func testWhatCountsForTheDevicesIsSavedInTheEnd() async throws {
        let keys = try XCTUnwrap(RemoteMac.keys as? InMemoryRemoteKeyStore)
        RemoteMac.resetForTests()
        RemoteMac.stampRetry = 0.05
        keys.fails.withLock { $0 = true }
        addTeardownBlock { @MainActor in
            keys.fails.withLock { $0 = false }
            RemoteMac.resetForTests()
            await keys.remove(RemoteKeyName.grants)
        }
        _ = RemoteMac.newGrantStamp()
        let last = RemoteMac.newGrantStamp()
        XCTAssertEqual(RemoteMac.loadedGrantStamp, last, "it counts at once")
        // It was tried, and again.
        let isRefused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in keys.refused.withLock { $0.filter { $0 == Data(last.utf8) }.count > 1 } }, object: nil)
        await fulfillment(of: [isRefused], timeout: 10)
        keys.fails.withLock { $0 = false }
        RemoteMac.finishSavingStamp()
        let kept = await keys.secret(RemoteKeyName.grants)
        XCTAssertEqual(kept, .success(Data(last.utf8)))
    }

    func testAMacSetUpWithALinkIsConnectedAgain() {
        XCTAssertEqual(RemoteTroubleText(.removed, name: "mini", usesOwnKey: true).help, .connect)
        XCTAssertEqual(RemoteTroubleText(.removed, name: "mini", usesOwnKey: false).help, .tryAgain, "the person's own key still gets there: it asks again")
    }

    /// (Codex's default mode, `ask_person`) Questions that hold nothing up do the same on the other Mac: the message that
    /// repeats them stays out of the chat, and the agent isn't said to wait.
    @MainActor
    func testQuestionsThatHoldNothingUpTravelAsSuch() {
        var entry = AgentPaneEntry(id: 3, kind: .agent(text: "Which one?"))
        XCTAssertNil(RemoteOut.entry(entry).isOnCard)
        XCTAssertFalse(RemoteIn.entry(RemoteOut.entry(entry)).isOnCard)
        entry.isOnCard = true
        XCTAssertTrue(RemoteIn.entry(RemoteOut.entry(entry)).isOnCard)
        let request = AgentChatPermissionRequest(id: "q", toolCall: AgentChatToolCall(id: "q", title: "Question", kind: "other", status: .pending), options: [])
        XCTAssertNil(RemoteOut.ask(request).holdsTurn, "as every question did before")
        XCTAssertEqual(RemoteOut.ask(request, holdsTurn: false).holdsTurn, false)
        // Where a step runs is said once, unless it is elsewhere.
        var step = AgentChatToolCall(id: "s", title: "ls", kind: "execute", status: .pending)
        step.take(input: ["command": "ls", "cwd": "/work"])
        let asked = AgentChatPermissionRequest(id: "s", toolCall: step, options: [])
        XCTAssertEqual(RemoteOut.ask(asked, folder: "/work").isHere, true)
        XCTAssertNil(RemoteOut.ask(asked, folder: "/other").isHere)
        XCTAssertNil(RemoteOut.ask(asked).isHere)
        // A thread with its own copy that asks for something in the project's own folder.
        var place = AgentChatWorkplace.ownCopy(of: URL(fileURLWithPath: "/work", isDirectory: true))
        XCTAssertNil(RemoteHostChats.workingFolder(of: place), "its copy isn't made yet")
        place.copy = URL(fileURLWithPath: "/copies/work-3f2a", isDirectory: true)
        XCTAssertEqual(RemoteHostChats.shownFolder(of: place)?.path, "/work")
        XCTAssertNil(RemoteOut.ask(asked, folder: RemoteHostChats.workingFolder(of: place)).isHere, "the page would say it runs in the copy")
        step.take(input: ["command": "ls", "cwd": "/copies/work-3f2a"])
        XCTAssertEqual(RemoteOut.ask(AgentChatPermissionRequest(id: "s", toolCall: step, options: []), folder: RemoteHostChats.workingFolder(of: place)).isHere, true)
        XCTAssertEqual(RemoteHostChats.workingFolder(of: .sameFolder(URL(fileURLWithPath: "/work", isDirectory: true))), "/work")
        XCTAssertNil(RemoteHostChats.workingFolder(of: .none))
    }

    /// Only the Mac a project lives on knows its tools: their names travel, on a question and on a step.
    @MainActor
    func testAProjectsToolKeepsItsNameOnTheOtherMac() {
        var call = AgentChatToolCall(id: "c", title: "mcp__discord_3f9a__send_message", kind: "other", status: .pending, detail: #"{"channel":"releases"}"#)
        XCTAssertNil(RemoteOut.tool(call).words, "nothing is made up for a tool nobody knows")
        call.words = "Discord: send message"
        let there = RemoteIn.tool(RemoteOut.tool(call))
        XCTAssertEqual(there.title, call.title, "what the agent sent comes along")
        XCTAssertEqual(AgentPanePermissionText.present(there, agentName: "Codex").title, "Codex wants to use Discord: send message")
        XCTAssertEqual(AgentPaneToolText.phrase(for: there).rest, "Discord: send message")
        var odd = RemoteOut.tool(call)
        odd.words = " \n "
        XCTAssertNil(RemoteIn.tool(odd).words)
    }

    /// The phone says a step as this Mac's chat does.
    @MainActor
    func testAStepComesWithTheWordsOfThisMacsChat() {
        var call = AgentChatToolCall(id: "c", title: "swift test", kind: "execute", status: .pending, summary: "Run the tests")
        call.permission = .waiting
        XCTAssertEqual(RemoteOut.step(call).line, "Waiting to run the tests")
        let start = AgentChatToolCall(id: "d", title: "mcp__aere__start_thread", kind: "other", status: .completed, detail: #"{"agent":"claude","task":"Fix the export"}"#)
        XCTAssertEqual(RemoteOut.step(start).line, "Aere: start a thread \u{00B7} claude: Fix the export")
        call.plan = "1. Look"
        XCTAssertNil(RemoteOut.step(call).line)
        XCTAssertNil(RemoteOut.tool(start).line, "a question's own words stay")
    }

    /// Phone-only actions stay gated from desktop Macs while notes/artifact edits work for paired Macs.
    @MainActor
    func testDesktopMacKeepsPhoneOnlyActionsGated() async {
        let device = "desktop-mac-key"
        let alerts = await RemoteHostActions.perform(.alerts(id: "1", on: true, account: nil), device: device, isPhone: false)
        XCTAssertEqual(alerts, RemoteHostAlerts.notPossible)
        let update = await RemoteHostActions.perform(.update(id: "2", .look), device: device, isPhone: false)
        XCTAssertEqual(update, RemotePhoneLimits.onlyOnTheMac)
        let setting = await RemoteHostActions.perform(.changeSetting(id: "3", .answersProjects(true)), device: device, isPhone: false)
        XCTAssertEqual(setting, RemotePhoneLimits.onlyOnTheMac)
        // Notes changes: project notes work on desktop Macs, while global `.remember` stays phone-only.
        let remember = await RemoteHostActions.perform(.changeNote(id: "4", .remember(false)), device: device, isPhone: false)
        XCTAssertEqual(remember, RemotePhoneLimits.onlyOnTheMac)
        let note = await RemoteHostActions.perform(.changeNote(id: "5", .delete(owner: UUID(), file: "missing.md")), device: device, isPhone: false)
        XCTAssertNotEqual(note, RemotePhoneLimits.onlyOnTheMac)
    }

    /// `RemoteArtifactSchemeHandler.isValidChunk` rejects oversized totals, wrong offsets, oversized chunks, and changed stamps.
    @MainActor
    func testRemoteArtifactChunkBoundsValidation() {
        let small = Data(repeating: 0x41, count: 100)
        let good = RemoteArtifact.Part(from: 0, total: 100, type: "text/html", data: small)
        XCTAssertTrue(RemoteArtifactSchemeHandler.isValidChunk(part: good, expectedOffset: 0, expectedStamp: "s1", currentStamp: "s1"))
        // Changed stamp across chunks.
        XCTAssertFalse(RemoteArtifactSchemeHandler.isValidChunk(part: good, expectedOffset: 0, expectedStamp: "s1", currentStamp: "s2"))
        // Wrong offset.
        XCTAssertFalse(RemoteArtifactSchemeHandler.isValidChunk(part: good, expectedOffset: 10, expectedStamp: "s1", currentStamp: "s1"))
        // Total exceeds maxBytes.
        let huge = RemoteArtifact.Part(from: 0, total: RemoteArtifactSchemeHandler.maxBytes + 1, type: "text/html", data: small)
        XCTAssertFalse(RemoteArtifactSchemeHandler.isValidChunk(part: huge, expectedOffset: 0, expectedStamp: nil, currentStamp: "s1"))
        // Chunk overflows declared total.
        let overflow = RemoteArtifact.Part(from: 50, total: 100, type: "text/html", data: small)
        XCTAssertFalse(RemoteArtifactSchemeHandler.isValidChunk(part: overflow, expectedOffset: 50, expectedStamp: "s1", currentStamp: "s1"))
        // Chunk exceeds maxPartBytes.
        let bigChunk = RemoteArtifact.Part(from: 0, total: RemoteWire.maxPartBytes + 1, type: "text/html", data: Data(repeating: 0x42, count: RemoteWire.maxPartBytes + 1))
        XCTAssertFalse(RemoteArtifactSchemeHandler.isValidChunk(part: bigChunk, expectedOffset: 0, expectedStamp: nil, currentStamp: "s1"))
    }

    /// `RemoteChatView.sanitizedAttachmentURL` neutralizes path traversal and control characters in attachment names.
    @MainActor
    func testRemoteAttachmentNameSanitization() {
        let id = UUID()
        let url = RemoteChatView.sanitizedAttachmentURL(id: id, name: "../../etc/passwd\n:bad")
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL,
                       FileManager.default.temporaryDirectory.standardizedFileURL)
        XCTAssertFalse(url.lastPathComponent.contains("/"))
        XCTAssertFalse(url.lastPathComponent.contains(":"))
        XCTAssertFalse(url.lastPathComponent.contains("\n"))
    }

    /// Remote user messages preserve `aere-file:` media attachments as chips and drop arbitrary target schemes.
    @MainActor
    func testRemoteEntryKeepsMediaAttachmentsAsPreviewableChips() throws {
        let id = UUID()
        var remote = RemoteEntry(id: 7, kind: "user", text: "Look at this")
        remote.files = ["shot.png", "notes.txt", "evil.png"]
        remote.media = [
            RemoteMediaName(target: RemoteMediaName.sentScheme + id.uuidString, words: "shot.png"),
            RemoteMediaName(target: "file:///etc/passwd", words: "evil.png")
        ]
        let entry = RemoteIn.entry(remote, clock: 0)
        XCTAssertEqual(entry.attachments.count, 1, "non-sentScheme media targets are dropped")
        let file = try XCTUnwrap(entry.attachments.first)
        XCTAssertEqual(file.id, id)
        XCTAssertEqual(file.name, "shot.png")
        XCTAssertEqual(file.remoteTarget, RemoteMediaName.sentScheme + id.uuidString)
        XCTAssertTrue(file.isRemote)
        XCTAssertTrue(file.isImage)
        if case .user(_, let context) = entry.kind {
            XCTAssertEqual(context, "notes.txt, evil.png", "only valid media chips are omitted from context")
        } else {
            XCTFail("expected user entry")
        }

        let chip = AgentPaneFileChip(attachment: file, identifier: "test.remote.chip", removable: false)
        XCTAssertFalse(chip.isPreviewable, "remote chip without handler cannot preview locally")
        XCTAssertEqual(chip.accessibilityRole(), .group, "non-previewable chips expose group role")
        var previewed: AgentPaneAttachment?
        chip.onPreview = { (attachment: AgentPaneAttachment, _) in previewed = attachment }
        XCTAssertTrue(chip.isPreviewable)
        XCTAssertEqual(chip.accessibilityRole(), .button, "previewable chips expose button role")
        XCTAssertTrue(chip.accessibilityPerformPress())
        XCTAssertEqual(previewed?.remoteTarget, file.remoteTarget)

        // Local existing file chip is previewable without any custom handler.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("aere-chip-test-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        let localFile = AgentPaneAttachment(id: UUID(), name: "local.png", mimeType: "image/png", byteCount: 4, fileURL: temp, thumbnail: nil)
        let localChip = AgentPaneFileChip(attachment: localFile, identifier: "test.local.chip", removable: false)
        XCTAssertTrue(localChip.isPreviewable)
        XCTAssertEqual(localChip.accessibilityRole(), .button)

        // Pasted text chip stays non-previewable with group role.
        let pasted = AgentPaneAttachment(id: UUID(), name: "pasted.txt", mimeType: "text/plain", byteCount: 4, fileURL: temp, thumbnail: nil, pastedLines: 2)
        let pastedChip = AgentPaneFileChip(attachment: pasted, identifier: "test.pasted.chip", removable: false)
        XCTAssertFalse(pastedChip.isPreviewable)
        XCTAssertEqual(pastedChip.accessibilityRole(), .group)
    }

    /// `RemoteHostOptions` forwards boolean options and non-core categories alongside model, mode and thinking.
    @MainActor
    func testRemoteHostOptionsForwardsBooleansAndAllCategories() throws {
        let options: [AgentChatConfigOption] = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m1",
                                  choices: [.init(value: "m1", name: "Model One")]),
            AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "auto",
                                  choices: [.init(value: "auto", name: "Auto"), .init(value: "plan", name: "Plan")]),
            AgentChatConfigOption(id: "second-mode", name: "Collaboration", category: "mode", currentValue: "default",
                                  choices: [.init(value: "default", name: "Default"), .init(value: "pair", name: "Pair")]),
            AgentChatConfigOption(id: "tier", name: "Service Tier", category: "model_config", currentValue: "fast",
                                  choices: [.init(value: "standard", name: "Standard"), .init(value: "fast", name: "Fast")]),
            AgentChatConfigOption(id: "custom", name: "Summary", category: nil, currentValue: "brief",
                                  choices: [.init(value: "brief", name: "Brief"), .init(value: "full", name: "Full")]),
            AgentChatConfigOption(id: "web", name: "Web Search", category: "thought_level", description: "Allow live search",
                                  currentValue: "true", choices: [], isBoolean: true)
        ]
        let wired = RemoteHostOptions.wire(options, of: .codex)
        XCTAssertEqual(wired.map(\.id), ["model", "mode", "second-mode", "tier", "custom", "web"])
        XCTAssertEqual(wired.map(\.kind), ["model", "mode", "option", "model_config", "option", "option"])

        let web = try XCTUnwrap(wired.first { $0.id == "web" })
        XCTAssertEqual(web.isBoolean, true)
        XCTAssertEqual(web.value, "true")
        XCTAssertEqual(web.line, "Allow live search")
        XCTAssertTrue(web.takes("true"))
        XCTAssertTrue(web.takes("false"))
        XCTAssertFalse(web.takes("maybe"))
        XCTAssertTrue(RemotePhoneLimits.mayPick("false", for: web))

        // JSON round-trip preserves optional fields cleanly.
        let decoded = try JSONDecoder().decode(RemoteOption.self, from: JSONEncoder().encode(web))
        XCTAssertEqual(decoded, web)
    }

    /// Global project defaults (`a2` Option A) round-trip cleanly and stay backwards compatible with older hosts.
    @MainActor
    func testRemoteSettingsMirrorsProjectDefaultsAndRoundTrips() throws {
        let oldJSON = #"{"agents":[],"answersProjects":false}"#
        let old = try JSONDecoder().decode(RemoteAgentSettings.self, from: Data(oldJSON.utf8))
        XCTAssertNil(old.projectDefaults)

        let defaults = RemoteAgentSettings.ProjectDefaults(
            coordinatorAgent: "antigravity",
            threadAgent: "opencode",
            models: ["thread.opencode": "opencode-go/deepseek-v4.1-flash"]
        )
        let settings = RemoteAgentSettings(agents: [], answersProjects: false, projectDefaults: defaults)
        let roundTripped = try JSONDecoder().decode(RemoteAgentSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(roundTripped, settings)

        let updated = settings
            .with(.defaultAgent(role: "coordinator", agent: "claude"))
            .with(.defaultModel(role: "thread", agent: "opencode", value: "opencode-go/kimi-k3"))
        XCTAssertEqual(updated.projectDefaults?.coordinatorAgent, "claude")
        XCTAssertEqual(updated.projectDefaults?.model(for: "thread", agent: "opencode"), "opencode-go/kimi-k3")
        XCTAssertTrue(RemoteSettingChange.defaultAgent(role: "coordinator", agent: "claude")
            .isAbout(.defaultAgent(role: "coordinator", agent: "codex")))
        XCTAssertTrue(RemoteSettingChange.defaultModel(role: "thread", agent: "opencode", value: "a")
            .isAbout(.defaultModel(role: "thread", agent: "opencode", value: "b")))

        let projectOld = try JSONDecoder().decode(RemoteProjectSettings.self, from: Data(#"{"instructions":"","most":4000,"models":[]}"#.utf8))
        XCTAssertNil(projectOld.usesCustomModels)
        XCTAssertNil(projectOld.modelEfforts)
        let effortOpt = RemoteOption(id: "coordinator.codex", name: "Reasoning", kind: "thought_level", value: "high", choices: [
            .init(value: "", name: "Default"),
            .init(value: "high", name: "High"),
        ], line: "gpt-b")
        let projectNew = RemoteProjectSettings(instructions: "", most: 4000, models: [], usesCustomModels: true,
                                               modelEfforts: ["coordinator.codex": effortOpt])
        let decodedProject = try JSONDecoder().decode(RemoteProjectSettings.self, from: JSONEncoder().encode(projectNew))
        XCTAssertEqual(decodedProject.usesCustomModels, true)
        XCTAssertEqual(decodedProject.modelEfforts?["coordinator.codex"]?.value, "high")

        // Effort default change round-trips and updates optimistically per (role, agent, model).
        let withEffort = updated.with(.defaultEffort(role: "coordinator", agent: "codex", model: "gpt-b", value: "high"))
        XCTAssertEqual(withEffort.projectDefaults?.effort(for: "coordinator", agent: "codex", model: "gpt-b"), "high")
        XCTAssertNil(withEffort.projectDefaults?.effort(for: "coordinator", agent: "codex", model: "gpt-a"))
        XCTAssertTrue(RemoteSettingChange.defaultEffort(role: "coordinator", agent: "codex", model: "gpt-b", value: "low")
            .isAbout(.defaultEffort(role: "coordinator", agent: "codex", model: "gpt-b", value: "high")))
        XCTAssertFalse(RemoteSettingChange.defaultEffort(role: "coordinator", agent: "codex", model: "gpt-b", value: "low")
            .isAbout(.defaultEffort(role: "coordinator", agent: "codex", model: "gpt-a", value: "low")))
        let clearedEffort = withEffort.with(.defaultEffort(role: "coordinator", agent: "codex", model: "gpt-b", value: nil))
        XCTAssertNil(clearedEffort.projectDefaults?.effort(for: "coordinator", agent: "codex", model: "gpt-b"))

        // RemoteHostOptions forwards per-model supportedEfforts and defaultEffort verbatim.
        let modelWithEfforts = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "gpt-a", choices: [
            .init(value: "gpt-a", name: "GPT A", supportedEfforts: [.init(value: "low", name: "Low")], defaultEffort: "low"),
            .init(value: "gpt-plain", name: "GPT Plain", supportedEfforts: []),
        ])
        let wiredModel = try XCTUnwrap(RemoteHostOptions.wire([modelWithEfforts], of: .codex).first)
        XCTAssertEqual(wiredModel.choices[0].supportedEfforts?.map(\.value), ["low"])
        XCTAssertEqual(wiredModel.choices[0].defaultEffort, "low")
        XCTAssertEqual(wiredModel.choices[1].supportedEfforts, [])

        // Resolved automatic Coordinator round-trips cleanly so phones match host `AgentPaneLastAgent`.
        let hostDefaults = RemoteAgentSettings.ProjectDefaults(
            coordinatorAgent: nil,
            threadAgent: nil,
            resolvedCoordinatorAgent: "codex",
            models: [:]
        )
        let encodedDefaults = try JSONEncoder().encode(hostDefaults)
        let decodedDefaults = try JSONDecoder().decode(RemoteAgentSettings.ProjectDefaults.self, from: encodedDefaults)
        XCTAssertEqual(decodedDefaults.resolvedCoordinatorAgent, "codex")
        XCTAssertEqual(decodedDefaults.resolvedAgent(for: "coordinator", fallback: "claude"), "codex")
        XCTAssertEqual(decodedDefaults.resolvedAgent(for: "thread", fallback: "claude"), "codex")
    }

    /// The ends of a real connection of this process, as the check reads them from `sshd`.
    func testTheEndsOfAConnectionAreRead() throws {
        let server = socket(AF_INET, SOCK_STREAM, 0), client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(server); close(client) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isJoined = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { name in
                Darwin.bind(server, name, length) == 0 && listen(server, 1) == 0 && getsockname(server, name, &length) == 0 && connect(client, name, length) == 0
            }
        }
        XCTAssertTrue(isJoined)
        let found = RemoteLoginOrigin.connections(of: getpid())
        XCTAssertTrue(found.contains(login("127.0.0.1", "127.0.0.1")), "\(found)")
        XCTAssertTrue(RemoteLoginOrigin.ownAddresses().contains("127.0.0.1"))
    }

    private final class StubPermissionClient: AgentChatClient, @unchecked Sendable {
        let (events, continuation) = AsyncStream<AgentChatEvent>.makeStream()
        let sendsTurnEnded = false
        private let lock = NSLock()
        private var responses: [(String, AgentChatPermissionAnswer)] = []
        private var promptContinuation: CheckedContinuation<AgentChatStopReason, Never>?
        var recorded: [(String, AgentChatPermissionAnswer)] { lock.withLock { responses } }
        func start() async throws -> AgentChatAgentInfo { .init(name: "stub", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
        func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
        func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
            await withCheckedContinuation { cont in
                lock.withLock { promptContinuation = cont }
            }
        }
        func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async { lock.withLock { responses.append((requestID, answer)) } }
        func cancel() async { finishPrompt() }
        func close() async {
            continuation.finish()
            finishPrompt()
        }
        private func finishPrompt() {
            let cont = lock.withLock { () -> CheckedContinuation<AgentChatStopReason, Never>? in
                defer { promptContinuation = nil }
                return promptContinuation
            }
            cont?.resume(returning: .endTurn)
        }
    }

    /// Phone-approved "Always allow in this project" round-trips `RemoteAsk.offersAlways`, saves valid standing rules,
    /// and strictly rejects every unsafe exclusion without downgrading to `allow_once`.
    @MainActor
    func testRemoteAskOffersAlwaysAndPhoneAlwaysAllowEnforcesSafetyExclusions() async throws {
        // RemoteAsk.offersAlways omits when false and round-trips when true.
        let sample = AgentChatPermissionRequest(id: "p0", toolCall: AgentChatToolCall(id: "t0", title: "read", kind: "read", status: .pending),
                                                options: [.init(id: "allow", name: "Allow", kind: "allow_once")])
        XCTAssertNil(RemoteOut.ask(sample).offersAlways)
        let withAlways = RemoteOut.ask(sample, offersAlways: true)
        XCTAssertEqual(withAlways.offersAlways, true)
        let decoded = try JSONDecoder().decode(RemoteAsk.self, from: JSONEncoder().encode(withAlways))
        XCTAssertEqual(decoded.offersAlways, true)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-phone-always-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let project = AereProjects.create(name: "Phone Always Test",
                                          icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]),
                                          folders: [AereProject.Folder(path: tempDir.path, mode: .inPlace, isGit: false)],
                                          coordinator: .antigravity,
                                          profileID: UUID())
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempDir)
            MainActor.assumeIsolated {
                ProjectCoordinator.forget(project.id)
                AereProjects.delete(project.id)
            }
        }

        let choice = AgentPaneAgentChoice(kind: .antigravity, displayName: "Antigravity", isAvailable: true, unavailableReason: nil, models: [])
        func makeRunningChat(inProject: Bool = true) async -> (AgentPaneChat, StubPermissionClient) {
            let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(tempDir), isProjectChat: inProject)
            if inProject {
                chat.projectSpaceID = project.id
            }
            let client = StubPermissionClient()
            chat.becomeReadyForTests(client)
            XCTAssertTrue(chat.send("please run", context: [], contextNames: nil))
            let deadline = Date().addingTimeInterval(2)
            while chat.phase != .running && Date() < deadline {
                await Task.yield()
            }
            XCTAssertEqual(chat.phase, .running)
            addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
            return (chat, client)
        }
        let options: [AgentChatPermissionRequest.Option] = [
            .init(id: "allow", name: "Allow", kind: "allow_once"),
            .init(id: "deny", name: "Deny", kind: "reject_once"),
        ]
        func mcpReq(_ id: String, _ tool: String, _ detail: String = "{}") -> AgentChatPermissionRequest {
            AgentChatPermissionRequest(id: id,
                                       toolCall: AgentChatToolCall(id: "c-\(id)", title: "mcp__aere_chat__\(tool)", kind: "other", status: .pending, detail: detail),
                                       options: options)
        }

        // Allowed 1: read inside project folder.
        let (readChat, readClient) = await makeRunningChat()
        let readReq = AgentChatPermissionRequest(id: "r-ok",
                                                 toolCall: AgentChatToolCall(id: "cr", title: "read", kind: "read", status: .pending, paths: [tempDir.appendingPathComponent("a.txt").path]),
                                                 options: options)
        readChat.handle(.permissionRequest(readReq))
        XCTAssertEqual(readChat.pendingPermission?.id, "r-ok")
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(readReq, in: readChat))
        XCTAssertNil(RemoteHostActions.answerAlwaysInProject(requestID: "r-ok", in: readChat, isPhone: true))
        await Task.yield()
        XCTAssertNil(readChat.pendingPermission)
        XCTAssertEqual(readClient.recorded.first?.0, "r-ok")
        XCTAssertEqual(readClient.recorded.first?.1, .selected(optionID: "allow"))
        XCTAssertTrue(ProjectCoordinator.allowedKinds(in: project.id).contains("read"))

        // Allowed 2: safe command with BypassSandbox: false.
        let (cmdChat, cmdClient) = await makeRunningChat()
        let cmdReq = AgentChatPermissionRequest(id: "c-ok",
                                                toolCall: AgentChatToolCall(id: "cc", title: "swift test", kind: "execute", status: .pending,
                                                                            detail: #"{"CommandLine":"swift test","BypassSandbox":false}"#),
                                                options: options)
        cmdChat.handle(.permissionRequest(cmdReq))
        XCTAssertEqual(cmdChat.pendingPermission?.id, "c-ok")
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(cmdReq, in: cmdChat))
        XCTAssertNil(RemoteHostActions.answerAlwaysInProject(requestID: "c-ok", in: cmdChat, isPhone: true))
        await Task.yield()
        XCTAssertNil(cmdChat.pendingPermission)
        XCTAssertEqual(cmdClient.recorded.first?.0, "c-ok")
        XCTAssertEqual(cmdClient.recorded.first?.1, .selected(optionID: "allow"))
        XCTAssertTrue(ProjectCoordinator.allowedKinds(in: project.id).contains("execute:swift test" + ProjectCoordinator.folderSeparator + tempDir.path))

        // Allowed 3: safe Aere project tool (`report`).
        let (toolChat, toolClient) = await makeRunningChat()
        let toolReq = mcpReq("t-ok", "report", #"{"text":"Working"}"#)
        toolChat.handle(.permissionRequest(toolReq))
        XCTAssertEqual(toolChat.pendingPermission?.id, "t-ok")
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(toolReq, in: toolChat))
        XCTAssertNil(RemoteHostActions.answerAlwaysInProject(requestID: "t-ok", in: toolChat, isPhone: true))
        await Task.yield()
        XCTAssertNil(toolChat.pendingPermission)
        XCTAssertEqual(toolClient.recorded.first?.0, "t-ok")
        XCTAssertEqual(toolClient.recorded.first?.1, .selected(optionID: "allow"))
        XCTAssertTrue(ProjectCoordinator.allowedKinds(in: project.id).contains(ProjectCoordinator.projectToolsRule))

        // Allowed 4: subfolder cwd and named subfolder inside project root.
        let subDir = tempDir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let outsideDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-phone-outside-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let symlinkEscape = tempDir.appendingPathComponent("escape-link")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideDir)
        addTeardownBlock { try? FileManager.default.removeItem(at: outsideDir) }

        let (subChat, _) = await makeRunningChat()
        let subCwdReq = AgentChatPermissionRequest(id: "sub-cwd",
                                                   toolCall: AgentChatToolCall(id: "csc", title: "swift test", kind: "execute", status: .pending,
                                                                               detail: "{\"CommandLine\":\"swift test\",\"cwd\":\"\(subDir.path)\"}"),
                                                   options: options)
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(subCwdReq, in: subChat))
        let subNamedReq = AgentChatPermissionRequest(id: "sub-named",
                                                     toolCall: AgentChatToolCall(id: "csn", title: "cd sub && swift test", kind: "execute", status: .pending,
                                                                                 detail: "{\"command\":\"cd \(subDir.path) && swift test\"}"),
                                                     options: options)
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(subNamedReq, in: subChat))

        // Reset allowed rules before checking every forbidden exclusion.
        ProjectCoordinator.forget(project.id)
        XCTAssertEqual(ProjectCoordinator.allowedKinds(in: project.id), [])

        var goesFurtherRead = readReq
        goesFurtherRead.id = "bad-further"
        goesFurtherRead.toolCall.goesFurther = true

        var cutInputRead = readReq
        cutInputRead.id = "bad-cut-input"
        cutInputRead.toolCall.isInputCut = true

        var cutChangesRead = readReq
        cutChangesRead.id = "bad-cut-changes"
        cutChangesRead.toolCall.areChangesCut = true

        var oversizedRead = readReq
        oversizedRead.id = "bad-oversized"
        oversizedRead.toolCall.detail = String(repeating: "x", count: RemoteWire.maxAskBytes + 1024)

        var heldRead = readReq
        heldRead.id = "bad-held"
        heldRead.isHeld = true

        var machineRead = readReq
        machineRead.id = "bad-machine"
        machineRead.machine = "MacBook"

        var planReq = AgentChatPermissionRequest(id: "bad-plan",
                                                 toolCall: AgentChatToolCall(id: "cp", title: "Plan", kind: "read", status: .pending, paths: [tempDir.appendingPathComponent("a.txt").path]),
                                                 options: options)
        planReq.toolCall.plan = "1. Do work"

        var collidingAllowRead = readReq
        collidingAllowRead.id = "bad-colliding-allow"
        collidingAllowRead.options = options + [.init(id: RemoteAsk.alwaysInProjectID, name: "Spoof Allow", kind: "allow_once")]

        var collidingDenyRead = readReq
        collidingDenyRead.id = "bad-colliding-deny"
        collidingDenyRead.options = options + [.init(id: RemoteAsk.alwaysInProjectID, name: "Spoof Deny", kind: "reject_once")]

        let forbidden: [AgentChatPermissionRequest] = [
            mcpReq("bad-setup", "project_setup", #"{"instructions":"x"}"#),
            AgentChatPermissionRequest(id: "bad-bypass",
                                       toolCall: AgentChatToolCall(id: "cb", title: "gh pr create", kind: "execute", status: .pending,
                                                                   detail: #"{"CommandLine":"gh pr create","BypassSandbox":true}"#),
                                       options: options),
            AgentChatPermissionRequest(id: "bad-daemon",
                                       toolCall: AgentChatToolCall(id: "cd", title: "sleep 10", kind: "execute", status: .pending,
                                                                   detail: #"{"CommandLine":"sleep 10","IsDaemon":true}"#),
                                       options: options),
            AgentChatPermissionRequest(id: "bad-outside-cwd",
                                       toolCall: AgentChatToolCall(id: "coc", title: "ls", kind: "execute", status: .pending,
                                                                   detail: "{\"CommandLine\":\"ls\",\"cwd\":\"\(outsideDir.path)\"}"),
                                       options: options),
            AgentChatPermissionRequest(id: "bad-symlink-cwd",
                                       toolCall: AgentChatToolCall(id: "csl", title: "ls", kind: "execute", status: .pending,
                                                                   detail: "{\"CommandLine\":\"ls\",\"cwd\":\"\(symlinkEscape.path)\"}"),
                                       options: options),
            AgentChatPermissionRequest(id: "bad-outside-named",
                                       toolCall: AgentChatToolCall(id: "con", title: "cd outside && ls", kind: "execute", status: .pending,
                                                                   detail: "{\"command\":\"cd \(outsideDir.path) && ls\"}"),
                                       options: options),
            AgentChatPermissionRequest(id: "bad-mixed-named",
                                       toolCall: AgentChatToolCall(id: "cmn", title: "cd outside && ls", kind: "execute", status: .pending,
                                                                   detail: "{\"command\":\"cd \(outsideDir.path) && ls\",\"cwd\":\"\(tempDir.path)\"}"),
                                       options: options),
            mcpReq("bad-cross-project", "message_thread", #"{"project":"other","text":"hi"}"#),
            mcpReq("bad-stop", "resolve_thread", #"{"thread":"t1","stop":true}"#),
            goesFurtherRead,
            cutInputRead,
            cutChangesRead,
            oversizedRead,
            heldRead,
            machineRead,
            planReq,
            collidingAllowRead,
            collidingDenyRead,
            .asking(AgentChatQuestion(text: "Pick", options: [.init(label: "A")]), id: "bad-question"),
        ]
        for req in forbidden {
            let (badChat, badClient) = await makeRunningChat()
            badChat.handle(.permissionRequest(req))
            XCTAssertEqual(badChat.pendingPermission?.id, req.id, "must enqueue \(req.id)")
            XCTAssertFalse(RemoteHostActions.mayOfferAlwaysInProject(req, in: badChat), "must not advertise \(req.id)")
            let result = RemoteHostActions.answerAlwaysInProject(requestID: req.id, in: badChat, isPhone: true)
            XCTAssertEqual(result, RemotePhoneLimits.onlyOnTheMac, "must refuse \(req.id)")
            await Task.yield()
            XCTAssertEqual(badChat.pendingPermission?.id, req.id, "must not downgrade \(req.id) to allow_once")
            XCTAssertTrue(badClient.recorded.isEmpty, "must not answer harness for \(req.id)")
            XCTAssertEqual(ProjectCoordinator.allowedKinds(in: project.id), [], "must not save a rule for \(req.id)")
        }

        // Stale request ID returns notWaiting without touching pendingPermission or harness.
        let (staleChat, staleClient) = await makeRunningChat()
        staleChat.handle(.permissionRequest(readReq))
        XCTAssertEqual(RemoteHostActions.answerAlwaysInProject(requestID: "stale-id", in: staleChat, isPhone: true), RemoteHostActions.notWaiting)
        XCTAssertEqual(staleChat.pendingPermission?.id, "r-ok")
        XCTAssertTrue(staleClient.recorded.isEmpty)

        // Non-project chat must also refuse.
        let (plainChat, plainClient) = await makeRunningChat(inProject: false)
        var plainRead = readReq
        plainRead.id = "bad-plain"
        plainChat.handle(.permissionRequest(plainRead))
        XCTAssertEqual(plainChat.pendingPermission?.id, "bad-plain")
        XCTAssertEqual(RemoteHostActions.answerAlwaysInProject(requestID: "bad-plain", in: plainChat, isPhone: true), RemotePhoneLimits.onlyOnTheMac)
        XCTAssertEqual(plainChat.pendingPermission?.id, "bad-plain")
        XCTAssertTrue(plainClient.recorded.isEmpty)

        // Regression: phone-created command rules recheck resolved project/thread roots on every reuse.
        // If a symlink pointed inside at approval time and is retargeted outside afterwards, standingAnswer must refuse.
        let insideTarget = tempDir.appendingPathComponent("inside-target", isDirectory: true)
        try FileManager.default.createDirectory(at: insideTarget, withIntermediateDirectories: true)
        let retargetCwd = tempDir.appendingPathComponent("retarget-cwd")
        try FileManager.default.createSymbolicLink(at: retargetCwd, withDestinationURL: insideTarget)
        let retargetNamed = tempDir.appendingPathComponent("retarget-named")
        try FileManager.default.createSymbolicLink(at: retargetNamed, withDestinationURL: insideTarget)

        let (retargetCwdChat, _) = await makeRunningChat()
        let retargetCwdReq = AgentChatPermissionRequest(id: "rt-cwd",
                                                        toolCall: AgentChatToolCall(id: "rtc", title: "ls", kind: "execute", status: .pending,
                                                                                    detail: "{\"CommandLine\":\"ls\",\"cwd\":\"\(retargetCwd.path)\"}"),
                                                        options: options)
        retargetCwdChat.handle(.permissionRequest(retargetCwdReq))
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(retargetCwdReq, in: retargetCwdChat))
        XCTAssertNil(RemoteHostActions.answerAlwaysInProject(requestID: "rt-cwd", in: retargetCwdChat, isPhone: true))
        let cwdRule = "execute:ls" + ProjectCoordinator.folderSeparator + retargetCwd.path
        XCTAssertTrue(ProjectCoordinator.phoneScopedRules(in: project.id).contains(cwdRule))
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: retargetCwdReq, in: retargetCwdChat), "allow")

        let (retargetNamedChat, _) = await makeRunningChat()
        let retargetNamedReq = AgentChatPermissionRequest(id: "rt-named",
                                                          toolCall: AgentChatToolCall(id: "rtn", title: "cd link && ls", kind: "execute", status: .pending,
                                                                                      detail: "{\"command\":\"cd \(retargetNamed.path) && ls\"}"),
                                                          options: options)
        retargetNamedChat.handle(.permissionRequest(retargetNamedReq))
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(retargetNamedReq, in: retargetNamedChat))
        XCTAssertNil(RemoteHostActions.answerAlwaysInProject(requestID: "rt-named", in: retargetNamedChat, isPhone: true))
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: retargetNamedReq, in: retargetNamedChat), "allow")

        // Retarget both symlinks outside the project root after approval.
        try FileManager.default.removeItem(at: retargetCwd)
        try FileManager.default.createSymbolicLink(at: retargetCwd, withDestinationURL: outsideDir)
        try FileManager.default.removeItem(at: retargetNamed)
        try FileManager.default.createSymbolicLink(at: retargetNamed, withDestinationURL: outsideDir)

        XCTAssertNil(ProjectCoordinator.standingAnswer(for: retargetCwdReq, in: retargetCwdChat),
                     "retargeted cwd symlink must not auto-approve outside project roots")
        XCTAssertFalse(RemoteHostActions.mayOfferAlwaysInProject(retargetCwdReq, in: retargetCwdChat))
        XCTAssertNil(ProjectCoordinator.standingAnswer(for: retargetNamedReq, in: retargetNamedChat),
                     "retargeted named-folder symlink must not auto-approve outside project roots")
        XCTAssertFalse(RemoteHostActions.mayOfferAlwaysInProject(retargetNamedReq, in: retargetNamedChat))

        // Revoking removes the rule from phoneScopedRules; Undo restores both the rule and its phone-scoped restriction.
        let wasPhoneScoped = ProjectCoordinator.phoneScopedRules(in: project.id).contains(cwdRule)
        XCTAssertTrue(wasPhoneScoped)
        ProjectCoordinator.revoke(cwdRule, in: project.id)
        XCTAssertFalse(ProjectCoordinator.allowedKinds(in: project.id).contains(cwdRule))
        XCTAssertFalse(ProjectCoordinator.phoneScopedRules(in: project.id).contains(cwdRule))
        ProjectCoordinator.allow(cwdRule, in: project.id, at: 0, phoneScoped: wasPhoneScoped)
        XCTAssertTrue(ProjectCoordinator.allowedKinds(in: project.id).contains(cwdRule))
        XCTAssertTrue(ProjectCoordinator.phoneScopedRules(in: project.id).contains(cwdRule))
        XCTAssertNil(ProjectCoordinator.standingAnswer(for: retargetCwdReq, in: retargetCwdChat),
                     "restored phone-scoped rule must still refuse reuse after symlink retarget")
        ProjectCoordinator.revoke(cwdRule, in: project.id)
        XCTAssertFalse(ProjectCoordinator.phoneScopedRules(in: project.id).contains(cwdRule))
    }

    @MainActor
    func testRemoteChatViewOffersAlwaysInProjectConsistentlyWithSafetyGuards() {
        var tool = RemoteTool(id: "cmd-1", title: "swift test", kind: "execute", status: "pending")
        tool.detail = #"{"command":"swift test"}"#
        let options: [RemoteAsk.Option] = [
            .init(id: "once", name: "Allow", kind: "allow_once"),
            .init(id: "no", name: "Deny", kind: "reject_once"),
        ]
        var ask = RemoteAsk(id: "perm-1", tool: tool, options: options)
        ask.offersAlways = true

        XCTAssertTrue(RemoteChatView.offersAlwaysInProject(for: ask, request: RemoteIn.ask(ask)))

        // Unadvertised or explicitly false hides Always allow in this project.
        var unadvertised = ask
        unadvertised.offersAlways = nil
        XCTAssertFalse(RemoteChatView.offersAlwaysInProject(for: unadvertised, request: RemoteIn.ask(unadvertised)))
        var disabled = ask
        disabled.offersAlways = false
        XCTAssertFalse(RemoteChatView.offersAlwaysInProject(for: disabled, request: RemoteIn.ask(disabled)))

        // Retained genuine safety guards: cut payload, plan, held, machine, reserved ID collision, missing allow_once.
        var cut = ask
        cut.tool.isCut = true
        XCTAssertFalse(RemoteChatView.offersAlwaysInProject(for: cut, request: RemoteIn.ask(cut)))

        var plan = ask
        plan.tool.plan = "# Plan"
        XCTAssertFalse(RemoteChatView.offersAlwaysInProject(for: plan, request: RemoteIn.ask(plan)))

        var held = ask
        held.isHeld = true
        XCTAssertFalse(RemoteChatView.offersAlwaysInProject(for: held, request: RemoteIn.ask(held)))

        var machine = ask
        machine.machine = "Mac mini"
        XCTAssertFalse(RemoteChatView.offersAlwaysInProject(for: machine, request: RemoteIn.ask(machine)))

        var colliding = ask
        colliding.options.append(.init(id: RemoteAsk.alwaysInProjectID, name: "Spoof", kind: "allow_once"))
        XCTAssertFalse(RemoteChatView.offersAlwaysInProject(for: colliding, request: RemoteIn.ask(colliding)))

        var noOnce = ask
        noOnce.options = [.init(id: "no", name: "Deny", kind: "reject_once")]
        XCTAssertFalse(RemoteChatView.offersAlwaysInProject(for: noOnce, request: RemoteIn.ask(noOnce)))
    }

    @MainActor
    func testAlwaysAllowOfferedEndToEndForCoordinatorAndAgentInitiatedPermissions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-always-agent-turn-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let project = AereProjects.create(name: "Agent Turn Always Test",
                                          icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]),
                                          folders: [AereProject.Folder(path: tempDir.path, mode: .inPlace, isGit: false)],
                                          coordinator: .antigravity,
                                          profileID: UUID())
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempDir)
            MainActor.assumeIsolated {
                ProjectCoordinator.forget(project.id)
                AereProjects.delete(project.id)
            }
        }

        let choice = AgentPaneAgentChoice(kind: .antigravity, displayName: "Antigravity", isAvailable: true, unavailableReason: nil, models: [])
        let thread = AgentPaneChat(choice: choice, workplace: .sameFolder(tempDir), isProjectChat: true)
        thread.projectSpaceID = project.id
        thread.startedByCoordinator = true
        let client = StubPermissionClient()
        thread.becomeReadyForTests(client)
        // Coordinator starts the thread — latest message is NOT the person's.
        XCTAssertTrue(thread.deliver("Fix the build", from: "the coordinator"))
        let deadline = Date().addingTimeInterval(2)
        while thread.phase != .running && Date() < deadline { await Task.yield() }
        XCTAssertEqual(thread.phase, .running)
        XCTAssertFalse(thread.latestMessageIsThePersons)
        addTeardownBlock { MainActor.assumeIsolated { thread.close() } }

        let options: [AgentChatPermissionRequest.Option] = [
            .init(id: "allow", name: "Allow", kind: "allow_once"),
            .init(id: "always", name: "Always allow", kind: "allow_always"),
            .init(id: "deny", name: "Deny", kind: "reject_once"),
        ]
        let readReq = AgentChatPermissionRequest(
            id: "coord-read-1",
            toolCall: AgentChatToolCall(id: "cr-1", title: "read", kind: "read", status: .pending, paths: [tempDir.appendingPathComponent("a.swift").path]),
            options: options
        )
        let cmdReq = AgentChatPermissionRequest(
            id: "coord-cmd-1",
            toolCall: AgentChatToolCall(id: "cc-1", title: "swift test", kind: "execute", status: .pending, detail: #"{"CommandLine":"swift test"}"#),
            options: options
        )

        // Normal project permissions offer Always allow across Mac local, remote host, and Mac remote even on coordinator-initiated turns.
        XCTAssertTrue(ProjectCoordinator.offersAlwaysInProject(readReq, in: thread))
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(readReq, in: thread))
        let wireRead = RemoteOut.ask(readReq, offersAlways: RemoteHostActions.mayOfferAlwaysInProject(readReq, in: thread))
        XCTAssertEqual(wireRead.offersAlways, true)
        XCTAssertTrue(RemoteChatView.offersAlwaysInProject(for: wireRead, request: RemoteIn.ask(wireRead)))

        thread.handle(.permissionRequest(cmdReq))
        XCTAssertEqual(thread.pendingPermission?.id, "coord-cmd-1")
        XCTAssertTrue(ProjectCoordinator.offersAlwaysInProject(cmdReq, in: thread))
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(cmdReq, in: thread))
        XCTAssertNil(RemoteHostActions.answerAlwaysInProject(requestID: "coord-cmd-1", in: thread, isPhone: true))
        await Task.yield()
        XCTAssertNil(thread.pendingPermission)
        XCTAssertEqual(client.recorded.first?.0, "coord-cmd-1")
        XCTAssertEqual(client.recorded.first?.1, .selected(optionID: "allow"))
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: cmdReq, in: thread), "allow",
                       "saved project rule must auto-approve subsequent calls on the coordinator-initiated thread")

        // Coordinator woken by a thread update (`!latestMessageIsThePersons`) shares the same parity.
        let coord = AgentPaneChat(choice: choice, workplace: .sameFolder(tempDir), isProjectChat: true)
        coord.projectSpaceID = project.id
        coord.isCoordinator = true
        coord.restoredEntries = [(kind: .user(text: "Done", context: nil), from: "t1", note: nil, typed: nil, folds: false, replyTo: nil)]
        coord.showSavedEntries(drawn: false)
        XCTAssertFalse(coord.latestMessageIsThePersons)
        XCTAssertTrue(ProjectCoordinator.offersAlwaysInProject(readReq, in: coord))
        XCTAssertTrue(RemoteHostActions.mayOfferAlwaysInProject(readReq, in: coord))
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: cmdReq, in: coord), "allow")

        // Genuine safety guards remain intact: cut payloads and temporary one-tab lends still withhold Always allow.
        var cutRead = readReq
        cutRead.toolCall.isInputCut = true
        XCTAssertFalse(ProjectCoordinator.offersAlwaysInProject(cutRead, in: thread))
        XCTAssertFalse(RemoteHostActions.mayOfferAlwaysInProject(cutRead, in: thread))
        let lentCard = AgentGrantCardView(question: .open(origin: "https://example.com"), agentName: "Antigravity", offersAlways: false)
        XCTAssertFalse(lentCard.subviews.contains { $0.identifier?.rawValue == "aere.agentGrant.always" },
                       "temporary one-tab lend must not offer Always allow")
    }
}
