@testable import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneDemoTests: XCTestCase {
    @MainActor func testTheMacToLookAroundWith() async throws {
        let macs = PhoneDemo.macs()
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("needs") { macs.needs.count == 2 }
        let link = macs.links[0], need = try XCTUnwrap(macs.needs.first), chat = need.thread.id
        link.watch(chat)
        await wait("chat") { link.chats[chat]?.state.ask != nil }
        let ask = try XCTUnwrap(link.chats[chat]?.state.ask)
        XCTAssertEqual(PhoneAsk(ask).parts, [.code("npm install sharp\nExtra \"description\": Install the sharp package")])
        let problem = await link.press { .answer(id: $0, chat: chat, request: ask.id, option: "once", words: nil) }
        XCTAssertNil(problem)
        await wait("answered") { macs.needs.count == 1 && link.chats[chat]?.state.ask == nil }
        await wait("goes on") { link.chats[chat]?.entries.last?.text.hasPrefix("Installed.") == true }
        // To a project whose coordinator is open.
        let lead = try XCTUnwrap(need.project?.coordinator?.id)
        link.watch(lead)
        await wait("lead") { link.chats[lead] != nil }
        link.send("Hello", project: need.projectID, chat: lead)
        await wait("there") { link.outgoing.isEmpty && link.chats[lead]?.entries.contains { $0.text == "Hello" } == true }
    }

    /// The first message to a project goes to its own coordinator, which it has from then on. What is stopped doesn't go on asking.
    @MainActor func testEveryProjectHasItsOwnChat() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("needs") { macs.needs.count == 2 }
        let server = try XCTUnwrap(link.projects.first { $0.coordinator == nil })
        link.send("Is the backup done?", project: server.id, chat: nil)
        await wait("a coordinator") { link.project(server.id)?.coordinator != nil }
        let lead = try XCTUnwrap(link.project(server.id)?.coordinator?.id)
        link.watch(lead)
        await wait("there") { link.chats[lead]?.entries.contains { $0.text == "Is the backup done?" } == true && link.outgoing(project: server.id, chat: lead).isEmpty }

        let need = try XCTUnwrap(macs.needs.first { $0.thread.label == "t4" })
        let problem = await link.press { .stop(id: $0, chat: need.thread.id) }
        XCTAssertNil(problem)
        await wait("over") { macs.needs.count == 1 && link.thread(need.thread.id)?.group == "idle" }
    }

    /// Folders come into a chat that runs and leave it, and a new one starts with several.
    @MainActor func testItsChatsTakeFolders() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("there") { link.isFresh && link.takesFolders }
        let start = await link.folders(), look = try XCTUnwrap(start), recent = try XCTUnwrap(look.recent), notes = recent[0], receipts = recent[1]
        let chat = link.startChat(agent: "claude", text: "Hello", folder: notes.path, ownCopy: true, more: [RemoteChatFolder(path: receipts.path, name: receipts.name)])
        link.watch(chat)
        await wait("both") { link.folders(in: chat).map(\.path) == [notes.path, receipts.path] }
        XCTAssertEqual(link.folders(in: chat).map(\.ownCopy), [true, nil], "only a git project has copies")
        let code = await link.folders(look.path.map { $0 + "/code" }), bakery = try XCTUnwrap(code?.folders.first { $0.isGit == true && $0.path != notes.path })
        link.change(RemoteChatFolder(path: bakery.path, name: bakery.name), .add, in: chat)
        await wait("that Mac has it") { link.chats[chat]?.state.folders?.count == 3 }
        link.change(try XCTUnwrap(link.folders(in: chat).last), .ownCopy(false), in: chat)
        await wait("your files") { link.chats[chat]?.state.folders?.last?.ownCopy == false }
        link.change(try XCTUnwrap(link.folders(in: chat).last), .remove, in: chat)
        await wait("gone") { link.chats[chat]?.state.folders?.count == 2 && link.folders(in: chat).count == 2 }
    }

    /// A thread and a coordinator go on with the other agent, as the chats they are, and a folder is made.
    @MainActor func testItsProjectsChatsChangeTheirAgent() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("projects") { link.isFresh && !link.projects.isEmpty }
        let project = try XCTUnwrap(link.projects.first { $0.name == "Field Notes" })
        for chat in [try XCTUnwrap(project.coordinator?.id), try XCTUnwrap(project.threads.first { $0.label == "t3" }?.id)] {
            link.watch(chat)
            await wait("it may") { link.mayGoOn(from: chat) }
            link.send("Your turn", project: project.id, chat: chat, next: RemoteNextAgent(agent: "codex", picks: ["model": "small"]))
            await wait("it has it") { link.chats[chat]?.state.agent == "codex" && link.outgoing.isEmpty && link.chats[chat]?.entries.contains { $0.text == "Your turn" } == true }
            let entries = link.chats[chat]?.entries ?? [], line = entries.firstIndex { PhoneText.agentBefore($0) == "Claude Code" }
            XCTAssertEqual(line.map { entries[$0 + 1].text }, "Your turn")
            await wait("its options") { link.options(in: chat)?.first { $0.id == "model" }?.value == "small" }
            XCTAssertEqual(link.thread(chat)?.agentName, "Codex")
        }
        let made = await link.makeFolder("Garden", in: "/Users/you/code"), again = await link.makeFolder("Garden", in: "/Users/you/code"), hidden = await link.makeFolder(".ssh", in: "/Users/you")
        XCTAssertNil(made.problem)
        XCTAssertNotNil(again.problem)
        XCTAssertNotNil(hidden.problem)
        let code = await link.folders("/Users/you/code")
        XCTAssertEqual(code?.folders.map(\.name), ["bakery", "field-notes", "Garden", "home-server"])
        macs.sleep()
    }

    @MainActor func testItsChatsOutsideProjects() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("chats") { link.plainChats?.count == 3 }
        let last = try XCTUnwrap(link.plainChats?.last)
        link.send("And the one below?", project: RemoteWire.noProject, chat: last.id)
        await wait("in front") { link.plainChats?.first?.id == last.id }
        let new = link.startChat(agent: "codex", text: "Hello")
        link.watch(new)
        await wait("an answer") { link.chats[new]?.entries.last?.kind == "agent" }
        XCTAssertEqual(link.plainChats?.first?.id, new)
        XCTAssertEqual(link.plainChats?.count, 4)
        XCTAssertEqual(link.thread(new)?.agentName, "Codex")
    }

    @MainActor func testItsChatsCanBeChanged() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("chats") { link.isFresh }
        let project = try XCTUnwrap(link.projects.first), thread = try XCTUnwrap(project.threads.first { $0.group == "review" }), plain = try XCTUnwrap(link.plainChats?.first)
        XCTAssertFalse(link.mayEdit(try XCTUnwrap(project.coordinator).id), "a project's own chat goes with it")
        for edit in [RemoteChatEdit.rename("Sign-in test"), .resolve] { let problem = await link.edit(thread.id, edit); XCTAssertNil(problem) }
        let deleted = await link.edit(plain.id, .delete)
        XCTAssertNil(deleted)
        // Asked anew, so that it is the pretend Mac that says so.
        macs.sleep()
        macs.wake()
        await wait("again") { link.isFresh }
        XCTAssertEqual(link.thread(thread.id)?.title, "Sign-in test")
        XCTAssertEqual(link.thread(thread.id)?.group, "resolved")
        XCTAssertNil(link.thread(plain.id))
        XCTAssertEqual(link.plainChats?.count, 2)
    }

    /// Its two agents differ, and a pick on it is one that stays.
    @MainActor func testWhatCanBePickedOnIt() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("options") { link.options(for: "claude") != nil && link.options(for: "codex") != nil }
        XCTAssertEqual(link.options(for: "claude")?.map(\.kind), ["model", "mode", "thought_level"])
        XCTAssertEqual(link.options(for: "codex")?.map(\.kind), ["model", "mode"])
        let start = await link.folders(), notes = try XCTUnwrap(start?.recent?.first)
        XCTAssertEqual(start?.recent?.map(\.isGit), [true, nil])
        let code = await link.folders("~/code")
        XCTAssertEqual(code?.folders.map(\.name), ["bakery", "field-notes", "home-server"])
        XCTAssertEqual(code?.parent, "/Users/you")

        let new = link.startChat(agent: "claude", text: "Hello", folder: notes.path, ownCopy: true, picks: ["model": "haiku", "mode": "plan"])
        link.watch(new)
        await wait("it") { link.chats[new] != nil && link.options(in: new) != nil }
        XCTAssertEqual(link.chats[new]?.state.folder, "~/code/field-notes")
        XCTAssertEqual(link.chats[new]?.state.isOwnCopy, true)
        XCTAssertEqual(link.options(in: new)?.map(\.value), ["haiku", "plan", "medium"])
        XCTAssertEqual(link.options(for: "claude")?.map(\.value), ["haiku", "auto", "medium"], "the mode is each chat's own")
        link.pick("high", for: "effort", in: new)
        await wait("taken") { !link.hasPresses }
        XCTAssertEqual(link.options(in: new)?.last?.value, "high")
    }

    @MainActor func testItsAgentsSayTheirUsage() async {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        macs.wake()
        await wait("Claude Code") { link.usage(of: "claude") != nil }
        let page = Task { await link.followUsage() }
        await wait("Codex") { link.usage(of: "codex") != nil }
        page.cancel()
        XCTAssertEqual(link.usage(of: "claude")?.tone(), .calm)
        XCTAssertEqual(link.usage(of: "codex")?.tone(), .low)
        guard let chat = link.plainChats?.first?.id else { return XCTFail("no chat") }
        link.watch(chat)
        await wait("the chat") { link.fullness(of: chat) != nil }
        let usage = link.usage(ofChat: chat)
        XCTAssertEqual(usage?.spans, [.reply, .whole])
        XCTAssertEqual(usage?.reply?.addsUp, true)
        XCTAssertEqual(usage?.whole?.addsUp, true)
    }

    /// Bug class: a page of the settings that looks dead on the pretend Mac, which is where they are seen first.
    @MainActor func testHowItsAgentsWorkCanBeChanged() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        let page = Task { await link.followSettings() }
        defer { page.cancel() }
        macs.wake()
        await wait("settings") { link.shownSettings?.agents.count == link.agents?.count && link.shownSettings != nil }
        func openCode() -> RemoteAgentSettings.Agent? { link.shownSettings?.agent("opencode") }
        XCTAssertEqual(link.shownSettings?.agents.compactMap { $0.keys?.isSignIn == true ? $0.kind : nil }, ["claude", "codex"])
        let itsOwn = await link.change(.usual(agent: "opencode", option: "mode", value: nil))
        XCTAssertNil(itsOwn)
        await wait("its own settings") { openCode()?.keepsOwnMode == true }
        XCTAssertEqual(openCode()?.options.first { $0.kind == "mode" }?.value, "build", "it has no Auto")

        let wrong = await link.change(.put(agent: "opencode", service: "anthropic", key: "hello"))
        XCTAssertNotNil(wrong.problem)
        let right = await link.change(.put(agent: "opencode", service: "anthropic", key: "sk-ant-0123456789abcd"))
        XCTAssertNil(right.problem)
        await wait("there, but for its middle") { openCode()?.keys?.kept.last?.shown == "sk-ant-\u{2026}abcd" }
        for one in openCode()?.keys?.kept ?? [] { _ = await link.change(.remove(agent: "opencode", service: one.id)) }
        await wait("none any more") { openCode()?.keys?.kept.isEmpty == true }

        // Codex keeps its key itself, and leaves ChatGPT for it.
        func codex() -> RemoteKeys? { link.shownSettings?.agent("codex")?.keys }
        XCTAssertEqual(codex()?.offered.first?.endsSignIn, "ChatGPT")
        let own = await link.change(.put(agent: "codex", service: "openai", key: "sk-0123456789abcdef"))
        XCTAssertNil(own.problem)
        await wait("with the key") { codex()?.kept.first?.shown == "Kept by Codex" && codex()?.kept.first?.endsSignIn == nil }
        XCTAssertEqual(link.shownSettings?.agent("claude")?.keys?.kept, [], "only that one's")
    }

    @MainActor func testItsNotesAndAnotherAgentInAChat() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let end = Date().addingTimeInterval(8)
            while !isSo() { guard Date() < end else { return XCTFail("never: \(what)") }; try? await Task.sleep(for: .milliseconds(5)) }
        }
        let page = Task { await link.followNotes() }
        defer { page.cancel() }
        macs.wake()
        await wait("notes") { link.shownNotes?.count == 4 }
        let owner = try XCTUnwrap(link.shownNotes?.groups.first?.id)
        link.save(PhoneNoteDraft(owner: owner, text: "Milk\nand bread"))
        await wait("a new one") { link.shownNotes?.groups[0].notes.first?.name == "Milk" }
        let file = try XCTUnwrap(link.shownNotes?.groups[0].notes.first?.file)
        let text = await link.text(of: file, owner: owner)
        XCTAssertEqual(text, .text("Milk\nand bread"))
        let deleted = await link.deleteNote(file, owner: owner)
        XCTAssertNil(deleted)
        XCTAssertEqual(link.shownNotes?.count, 4)
        let back = await link.putNoteBack(file, owner: owner)
        XCTAssertNil(back)
        await wait("back") { link.shownNotes?.count == 5 }
        _ = await link.setRemembering(false)
        await wait("off") { link.shownNotes?.isOn == false }

        let old = try XCTUnwrap(link.plainChats?.first)
        link.watch(old.id)
        await wait("it can") { link.mayGoOn(from: old.id) }
        let new = link.startChat(agent: "codex", text: "And on Monday?", goesOnFrom: old.id)
        link.watch(new)
        await wait("an answer") { link.chats[new]?.entries.last?.kind == "agent" }
        XCTAssertEqual(link.chats[new]?.state.title, old.title)
        // One chat: what was said stands there, then the line, then the message. The one before isn't in the list beside it.
        let entries = try XCTUnwrap(link.chats[new]?.entries), line = try XCTUnwrap(entries.firstIndex { PhoneText.agentBefore($0) == "Claude Code" })
        XCTAssertGreaterThan(line, 0)
        XCTAssertEqual(entries[line + 1].text, "And on Monday?")
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        let told = try XCTUnwrap(PhoneText.pickUp(entries[line]))
        XCTAssertEqual(told.asked, entries.first { $0.kind == "user" }?.text)
        XCTAssertEqual(told.gotTo, entries[..<line].last { $0.kind == "agent" }?.text, "the answer alone, not the note's own words after it")
        await wait("one row in the list") { link.plainChats?.contains { $0.id == old.id } == false }
        XCTAssertEqual(link.thread(new)?.agentName, "Codex")
    }
}
