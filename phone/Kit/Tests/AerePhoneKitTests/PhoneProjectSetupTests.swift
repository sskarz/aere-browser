@testable import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// How a project is set up, those that are archived, their notes, and what an answer says about them.
final class PhoneProjectSetupTests: XCTestCase {
    @MainActor private func wait(_ what: String, line: UInt = #line, _ isSo: () -> Bool) async {
        let end = Date().addingTimeInterval(8)
        while !isSo() { guard Date() < end else { return XCTFail("never: \(what)", line: line) }; try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Asked of a Mac each time, so that it is that one which says so.
    @MainActor func testEverythingOfAProjectIsSetUpFromThePhone() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("on") { link.isFresh }
        let project = try XCTUnwrap(link.projects.first { $0.name == "Field Notes" })
        func now() async throws -> RemoteProjectSettings {
            let settings = await link.settings(of: project.id)
            return try XCTUnwrap(settings)
        }
        XCTAssertTrue(link.setsUpProjects)
        link.beginSettings(of: project.id)
        let first = try await now(), folder = try XCTUnwrap(first.folders?.first)
        XCTAssertEqual(first.folders?.map(\.line), ["~/code"])
        XCTAssertEqual(folder.ownCopy, true)
        XCTAssertEqual(link.setups[project.id], first, "what it answers counts as said")

        var problems = [await link.change(folder: "/Users/you/Documents/Letters", of: project.id, .add), await link.change(folder: folder.path, of: project.id, .ownCopy(false)),
                        await link.change(part: "tool.map", of: project.id, .remove), await link.change(part: "skill.release-notes", of: project.id, .turn(on: true)), await link.disallow("edit", in: project.id)]
        let second = try await now()
        XCTAssertEqual(second.folders?.map(\.name), ["field-notes", "Letters"])
        XCTAssertEqual(second.folders?.map(\.ownCopy), [false, nil])
        XCTAssertEqual(second.parts?.map(\.id), ["tool.photos", "skill.release-notes"])
        XCTAssertEqual(second.parts?.map(\.isOn), [true, true])
        XCTAssertEqual(second.allowed?.map(\.name), ["Run npm test"])
        // Said without being asked for, too.
        XCTAssertEqual(link.setups[project.id], second)
        problems += [await link.change(folder: folder.path, of: project.id, .remove), await link.change(project: project.id, .icon("stamp:moon:plum")),
                     await link.change(project: project.id, .newCoordinator(chat: try XCTUnwrap(project.coordinator).id))]
        let third = try await now()
        XCTAssertEqual(third.folders?.map(\.name), ["Letters"])
        link.endSettings(of: project.id)
        XCTAssertNil(link.setups[project.id])
        // Asked once more after its page is gone (the answer to a press on it): it isn't followed again.
        _ = try await now()
        XCTAssertNil(link.setups[project.id])
        macs.sleep()
        macs.wake()
        await wait("again") { link.isFresh }
        XCTAssertEqual(link.project(project.id)?.icon, "stamp:moon:plum")
        XCTAssertNil(link.project(project.id)?.coordinator)
        XCTAssertEqual(link.project(project.id)?.threads.count, 2, "its threads stay")
        XCTAssertEqual(problems.compactMap { $0 }, [])
    }

    /// What agents may change, and Undo and Put Back for what they did.
    @MainActor func testAgentsChangesAreAllowedAndUndoneFromThePhone() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("on") { link.isFresh }
        let project = try XCTUnwrap(link.projects.first { $0.name == "Field Notes" }).id
        let first = await link.settings(of: project), change = try XCTUnwrap(first?.changes?.first)
        XCTAssertEqual(first?.agentsMay, "ask")
        XCTAssertFalse(change.isUndone)
        let problems = [await link.change(agentsMay: .alone, of: project), await link.change(agentChange: change.id, of: project, isUndone: true)]
        XCTAssertEqual(problems.compactMap { $0 }, [])
        let second = await link.settings(of: project)
        XCTAssertEqual(second?.agentsMay, "alone")
        XCTAssertEqual(second?.changes?.map(\.isUndone), [true])
        let back = await link.change(agentChange: change.id, of: project, isUndone: false)
        XCTAssertNil(back)
        let third = await link.settings(of: project)
        XCTAssertEqual(third?.changes?.map(\.isUndone), [false])
    }

    @MainActor func testArchivedOnesComeBackAndGo() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("on") { link.isFresh }
        let old = try XCTUnwrap(link.archived.first), project = try XCTUnwrap(link.projects.first)
        XCTAssertEqual(link.archived.count, 1)
        XCTAssertEqual(link.goneText(of: old.id), "This project is archived.")
        XCTAssertEqual(link.goneText(of: UUID()), "This project isn\u{2019}t on \(link.name) any more.")
        XCTAssertTrue(link.mayChangeArchived)
        XCTAssertNil(link.project(old.id))
        let back = await link.change(archived: old.id, deletes: false)
        XCTAssertNil(back)
        await wait("back") { link.project(old.id) != nil }
        XCTAssertEqual(link.archived, [])
        for one in [old, project] { let problem = await link.change(project: one.id, .archive); XCTAssertNil(problem) }
        await wait("put away") { link.archived.count == 2 }
        let gone = await link.change(archived: old.id, deletes: true), deleted = await link.change(project: link.projects[0].id, .delete)
        XCTAssertNil(gone)
        XCTAssertNil(deleted)
        await wait("gone") { link.archived.map(\.id) == [project.id] && link.projects.count == 1 }
        // Kept for when that Mac is away.
        let kept = try JSONDecoder().decode(PhoneMac.self, from: JSONEncoder().encode(link.kept))
        XCTAssertEqual(kept.archived?.map(\.id), [project.id])
    }

    /// The list says those that are archived only when that changed. An Aere from before that has none, and nothing of this is offered.
    @MainActor func testWhatAMacLeavesOut() async throws {
        let mac = FakeMac(), keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey(), known = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: known.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        let home = RemoteProject(id: UUID(), name: "Site"), old = RemoteProject(id: UUID(), name: "Old")
        mac[\.projects] = [home]
        mac[\.changesProjects] = true
        let link = PhoneLink(known, world: mac.world(keys))
        link.wake()
        await wait("on") { link.isFresh && link.mayChange(project: home.id) }
        XCTAssertFalse(link.setsUpProjects)
        XCTAssertFalse(link.mayChangeArchived)
        func say(_ archived: [RemoteProject]?, _ projects: [RemoteProject]? = nil) { mac.send(.projects(RemoteProjects(projects ?? [home], capabilities: [.changesProjects, .setsUpProjects], archived: archived))) }
        say([old])
        await wait("one") { link.archived == [old] }
        say(nil)
        mac.send(.projectSetup(project: home.id, RemoteProjectSettings(instructions: "Metric.", most: 10)))
        await wait("said") { link.setups[home.id] != nil }
        XCTAssertEqual(link.archived, [old], "as before")
        // Refused: it is there again.
        mac[\.refusal] = "Not now."
        let refused = await link.change(archived: old.id, deletes: true)
        XCTAssertEqual(refused, "Not now.")
        XCTAssertEqual(link.archived, [old])
        say([], [])
        await wait("none") { link.archived.isEmpty && link.setups.isEmpty }
        link.sleep()
    }

    @MainActor func testAProjectsNotes() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("on") { link.isFresh }
        let project = try XCTUnwrap(link.projects.first { $0.name == "Field Notes" }), follows = Task { await link.followNotes() }
        await wait("said") { link.memory(of: project.id)?.count == 1 }
        XCTAssertEqual(link.shownNotes?.groups.map(\.notes.count), [4], "not among those of the chats outside projects")
        var draft = PhoneNoteDraft(owner: project.id, name: "Deploys", text: "On Fridays never.")
        link.save(draft)
        XCTAssertEqual(link.unsavedNotes(of: project.id).count, 1)
        XCTAssertEqual(link.unsavedNotes(of: nil).count, 0)
        await wait("saved") { link.memory(of: project.id)?.map(\.name).contains("Deploys") == true && link.unsavedNotes.isEmpty }
        let gone = await link.deleteNote("photos.md", owner: project.id)
        XCTAssertNil(gone)
        await wait("gone") { link.memory(of: project.id)?.map(\.name) == ["Deploys"] }
        draft = PhoneNoteDraft(owner: UUID(), name: "Elsewhere")
        draft.problem = "No."
        link.hold(draft)
        XCTAssertEqual(link.unsavedNotes(of: project.id), [])
        follows.cancel()
    }

    @MainActor func testACopyOfAnArtifact() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("on") { link.isFresh && link.projects.contains { !link.artifacts(of: $0.id).isEmpty } }
        let project = try XCTUnwrap(link.projects.first { $0.name == "Field Notes" }).id, first = try XCTUnwrap(link.artifacts(of: project).first)
        let problem = await link.edit(artifact: first.id, of: project, .duplicate(as: UUID()))
        XCTAssertNil(problem)
        await wait("two") { link.artifacts(of: project).contains { $0.title == first.title + " copy" && $0.by == "you" } }
        XCTAssertEqual(link.artifacts(of: project).count, 3)
    }

    // MARK: What an answer says

    private func words(_ refs: PhoneRefs, _ text: String) -> [String] {
        let line = refs.linked(AttributedString(text))
        return line.runs.compactMap { run in run.link.map { "\(String(line[run.range].characters)) \($0.absoluteString)" } }
    }

    func testThreadsAndPullRequestsInAnAnswer() throws {
        var one = RemoteThread(id: UUID(), label: "t3", title: "Fix the test", agent: "claude", agentName: "Claude Code")
        one.pulls = ["https://github.com/you/site/pull/41", "https://example.com/pull/9"]
        var two = one
        (two.id, two.label, two.pulls) = (UUID(), "t12", ["https://github.com/you/site/pull/7", "https://github.com/you/other/pull/7"])
        let refs = PhoneRefs(RemoteProject(id: UUID(), name: "Site", threads: [one, two])), link = "aere-thread:\(one.id.uuidString)"
        XCTAssertEqual(words(refs, "t3 made PR 41, #41 and PR 9. t4 and t1 are new, t12 waits. See x.t3 and t3.swift."),
                       ["t3 \(link)", "PR 41 https://github.com/you/site/pull/41", "#41 https://github.com/you/site/pull/41", "t12 aere-thread:\(two.id.uuidString)"])
        XCTAssertEqual(words(refs, "PR 7"), [], "two repositories have one")
        XCTAssertEqual(words(PhoneRefs(nil), "t3 made PR 41"), [])
        XCTAssertEqual(PhoneRefs.thread(in: try XCTUnwrap(URL(string: link))), one.id)
        XCTAssertNil(PhoneRefs.thread(in: try XCTUnwrap(URL(string: "https://example.com/"))))

        // What the agent linked itself: its own words, and only to what is there.
        func linked(_ address: String, _ refs: PhoneRefs) -> URL? {
            var line = AttributedString("the \u{1F9EA} t3 thread")
            line.link = URL(string: address)
            return refs.linked(line).runs.first?.link
        }
        XCTAssertEqual(linked("thread:t3", refs)?.absoluteString, link)
        XCTAssertNil(linked("thread:t9", refs))
        XCTAssertNil(linked("aere-thread:\(UUID().uuidString)", refs), "one it made up")
        XCTAssertNil(linked("file:///etc/hosts", refs))
        XCTAssertNil(linked("thread:t3", PhoneRefs(nil)))
        XCTAssertEqual(linked("https://example.com/", refs)?.absoluteString, "https://example.com/")

        // An artifact by its file on the Mac, as Codex names it.
        let mockup = RemoteArtifactItem(id: UUID(), number: 10, title: "Sounds", kind: "page", by: "t3", chat: one.id, changed: .now)
        let withMockup = PhoneRefs(nil, artifacts: [mockup]), folder = "/Users/you/Library/Application%20Support/Aere%20Browser/Artifacts/"
        let opened = try XCTUnwrap(linked(folder + "\(mockup.id)/v2/index.html", withMockup))
        XCTAssertEqual(PhoneRefs.artifact(in: opened), mockup.id)
        XCTAssertNil(linked(folder + "\(UUID())/v2/index.html", withMockup), "it isn't this project's")
        XCTAssertNil(linked(folder + "\(mockup.id)/v2/index.html", refs))
        XCTAssertNil(linked("aere-artifact:\(mockup.id)", withMockup), "only the app makes these")
        XCTAssertNil(PhoneRefs.artifact(in: try XCTUnwrap(URL(string: link))))
        XCTAssertEqual(PhoneText.markdown("[Open the mockup](<\(try XCTUnwrap(folder.removingPercentEncoding))\(mockup.id)/v2/index.html>)"),
                       "[Open the mockup](\(folder)\(mockup.id)/v2/index.html)")
        XCTAssertEqual(refs.thread("t3"), one.id)
        XCTAssertNil(refs.thread("t9"))

        // After an emoji, and not in code.
        XCTAssertEqual(words(refs, "\u{1F9EA}\u{1F468}\u{200D}\u{1F373} t3"), ["t3 \(link)"])
        var code = AttributedString("run "), command = AttributedString("t3")
        command.link = nil
        let start = code.endIndex
        code.append(command)
        XCTAssertNil(refs.linked(code, code: [start..<code.endIndex]).runs.first { $0.link != nil })
    }

    func testWhichThreadsAreShown() {
        var one = RemoteThread(id: UUID(), label: "t3", title: "Fix the login test", agent: "claude", agentName: "Claude Code", line: "All 42 tests pass"), two = one
        (one.isUnseen, one.branch) = (true, "aere/fix-login")
        (one.pulls, one.pullStates) = (["https://github.com/you/site/pull/41", "file:///etc/hosts", "https://github.com/you/site/pull/39"], ["merged", "open"])
        (two.id, two.label, two.title, two.agent, two.agentName) = (UUID(), "t4", "New photo grid", "codex", "Codex")
        XCTAssertEqual(one.requests.map(\.number), ["41", "39"])
        XCTAssertEqual(one.requests.map(\.state), ["merged", nil], "one it says nothing about")
        for words in ["", "login fix", "t3", "T3", "42", "claude", "#41", "39", "aere/fix"] { XCTAssertTrue(one.fits(words), words) }
        for words in ["grid login", "t4", "#4", "codex"] { XCTAssertFalse(one.fits(words), words) }
        let artifacts: Set = [two.id], all = PhoneThreadFilter.all(for: [one, two], artifacts: artifacts)
        XCTAssertEqual(all, [.new, .withPullRequest, .withArtifact, .agent("claude", "Claude Code"), .agent("codex", "Codex")])
        XCTAssertEqual(all.map { filter in [one, two].filter { filter.takes($0, artifacts: artifacts) }.map(\.label) }, [["t3"], ["t3"], ["t4"], ["t3"], ["t4"]])
        XCTAssertEqual(PhoneThreadFilter.all(for: [two], artifacts: []), [], "one agent leaves nothing out")
    }

    func testCardsOfACoordinator() throws {
        let thread = UUID()
        func card(_ kind: String) -> RemoteCard.Kind? {
            var entry = RemoteEntry(id: 1, kind: "card", text: "")
            entry.card = "{\"id\":\"\(UUID().uuidString)\",\"kind\":\(kind)}"
            return RemoteCard(entry)?.kind
        }
        let part = AwaySummary.Part(thread: thread, label: "t3", title: "Fix the test", phrase: "fixing the test", state: .finished), summary = AwaySummary(parts: [part], away: "2 h")
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(summary), encoding: .utf8))
        XCTAssertEqual(card("{\"away\":{\"_0\":\(json)}}"), .away(summary))
        XCTAssertEqual(summary.text, "Finished fixing the test.")
        XCTAssertEqual(card("{\"asked\":{\"thread\":\"\(thread)\",\"name\":\"t3 · Fix the test\",\"text\":\"Run it twice\"}}"), .wrote(thread: thread, name: "t3 · Fix the test", text: "Run it twice"))
        XCTAssertEqual(card("{\"forwarded\":{\"thread\":\"\(thread)\",\"name\":\"t3\"}}"), .wrote(thread: thread, name: "t3", text: nil))
        XCTAssertEqual(card("{\"away\":{\"_0\":{\"parts\":[{\"state\":\"dreaming\"}],\"away\":\"\"}}}"), .other, "one from a newer Aere: its words")
    }
}
