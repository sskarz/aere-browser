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
        // Notes changes no longer return RemotePhoneLimits.onlyOnTheMac for desktop Macs.
        let note = await RemoteHostActions.perform(.changeNote(id: "4", .delete(owner: UUID(), file: "missing.md")), device: device, isPhone: false)
        XCTAssertNotEqual(note, RemotePhoneLimits.onlyOnTheMac)
    }

    /// Remote user messages preserve `aere-file:` media attachments as chips instead of flattening them into text.
    @MainActor
    func testRemoteEntryKeepsMediaAttachmentsAsPreviewableChips() throws {
        let id = UUID()
        var remote = RemoteEntry(id: 7, kind: "user", text: "Look at this")
        remote.files = ["shot.png", "notes.txt"]
        remote.media = [RemoteMediaName(target: RemoteMediaName.sentScheme + id.uuidString, words: "shot.png")]
        let entry = RemoteIn.entry(remote, clock: 0)
        XCTAssertEqual(entry.attachments.count, 1)
        let file = try XCTUnwrap(entry.attachments.first)
        XCTAssertEqual(file.id, id)
        XCTAssertEqual(file.name, "shot.png")
        XCTAssertEqual(file.remoteTarget, RemoteMediaName.sentScheme + id.uuidString)
        XCTAssertTrue(file.isRemote)
        XCTAssertTrue(file.isImage)
        if case .user(_, let context) = entry.kind {
            XCTAssertEqual(context, "notes.txt", "only non-media file names belong in context")
        } else {
            XCTFail("expected user entry")
        }

        let chip = AgentPaneFileChip(attachment: file, identifier: "test.remote.chip", removable: false)
        XCTAssertFalse(chip.isPreviewable, "remote chip without handler cannot preview locally")
        var previewed: AgentPaneAttachment?
        chip.onPreview = { (attachment: AgentPaneAttachment, _) in previewed = attachment }
        XCTAssertTrue(chip.isPreviewable)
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

        // Pasted text chip stays non-previewable.
        let pasted = AgentPaneAttachment(id: UUID(), name: "pasted.txt", mimeType: "text/plain", byteCount: 4, fileURL: temp, thumbnail: nil, pastedLines: 2)
        let pastedChip = AgentPaneFileChip(attachment: pasted, identifier: "test.pasted.chip", removable: false)
        XCTAssertFalse(pastedChip.isPreviewable)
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
}
