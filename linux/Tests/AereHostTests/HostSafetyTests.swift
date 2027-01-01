//
//  HostSafetyTests.swift
//
//  (Linux host, 2026-12-24) What the first review found by driving the program: start-up files that never end, connections that
//  pile up, copies with work that is nowhere else, messages that got lost, a restart in the middle.
//

import AereAgentKit
import Foundation
import XCTest

final class HostSafetyTests: XCTestCase {
    private var machine: Machine!
    private var macs: [Mac] = []

    override func tearDown() {
        macs.forEach { $0.close() }
        macs = []
        machine?.end()
        machine = nil
    }

    private struct Place { var project: UUID, chat: UUID, folder: String }

    private func connect(_ identity: RemoteIdentity = RemoteIdentity(), agents: Bool = true) throws -> Mac {
        XCTAssertEqual(machine.run(["devices", "add", identity.id, "Laptop"]).status, 0)
        let mac = try Mac(machine, identity: identity)
        macs.append(mac)
        guard case .welcome = mac.greet() else { XCTFail("not let in"); return mac }
        if agents { XCTAssertTrue(mac.until { mac.projects?.agents?.isEmpty == false }, "no agents") }
        return mac
    }
    private func start(_ mac: Mac, _ text: String, git: Bool = false, prepare: (String) throws -> Void = { _ in }) throws -> Place {
        let folder = try machine.folder("app", git: git)
        try prepare(folder)
        XCTAssertNil(mac.press { .project(id: $0, .add(folder: folder, name: nil, agent: nil)) })
        mac.until { mac.first != nil }
        let project = try XCTUnwrap(mac.first).id
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: nil, text: text) })
        mac.until { mac.first?.coordinator != nil }
        let chat = try XCTUnwrap(mac.first?.coordinator).id
        _ = mac.watch(chat)
        return Place(project: project, chat: chat, folder: folder)
    }
    private func say(_ mac: Mac, _ at: Place, _ key: UUID, _ text: String) -> String? { mac.press { .send(id: $0, project: at.project, chat: key, text: text) } }
    /// `start_thread`, as the coordinator's message.
    private func startThread(_ task: String, inCopy: Bool = true) throws -> String {
        let arguments = ["agent": "opencode", "task": task, "pass_on": "none", "title": "part", "workplace": inCopy ? "own_copy" : "project_folder"]
        return "tool start_thread " + String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
    }
    private func threadIsDone(_ mac: Mac, _ at: Place) throws -> UUID {
        mac.until { mac.first?.threads.first != nil }
        let key = try XCTUnwrap(mac.first?.threads.first).id
        _ = mac.watch(key)
        mac.until { mac.isIdle(key) && !mac.texts(key).isEmpty && mac.isIdle(at.chat) }
        return key
    }
    private func resolve(_ mac: Mac, _ at: Place, stop: Bool = false) {
        XCTAssertNil(say(mac, at, at.chat, "tool resolve_thread {\"thread\":\"t1\",\"stop\":\(stop)}"))
        XCTAssertTrue(mac.until { mac.first?.threads.first?.group == "resolved" })
        // Its copy goes after that.
        sleep(1)
    }
    private func copy() -> String {
        let copies = machine.home.path + "/aere/copies"
        return copies + "/" + ((try? FileManager.default.contentsOfDirectory(atPath: copies))?.first ?? "none") + "/t1"
    }
    private func files(_ folder: String) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []) }
    private func git(_ arguments: [String], _ folder: String) -> String { machine.run(arguments, program: "/usr/bin/git", in: folder).text }
    private func hook(_ text: String, _ folder: String) throws {
        let file = folder + "/.git/hooks/post-checkout"
        try FileManager.default.createDirectory(atPath: folder + "/.git/hooks", withIntermediateDirectories: true)
        try "#!/bin/sh\n\(text)\n".write(toFile: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
    }
    /// The agents are only on the PATH that the person's start-up file makes; `also` stands there too.
    private func startUpFile(_ also: String) throws {
        machine.environment["SHELL"] = "/bin/bash"
        let path = machine.environment["PATH"]!
        machine.environment["PATH"] = "/usr/local/bin:/usr/bin:/bin"
        try "export PATH=\(path)\n\(also)\n".write(toFile: machine.home.path + "/.bash_profile", atomically: true, encoding: .utf8)
    }

    // MARK: Programs it starts

    func testAStartUpFileThatLeavesAProgramRunning() throws {
        machine = try Machine()
        try startUpFile("sleep 25 &")
        let began = Date()
        XCTAssertTrue(machine.run(["agents"]).text.contains("OpenCode"))
        XCTAssertLessThan(Date().timeIntervalSince(began), 12, "it waits for the shell, not for what the shell left")
    }

    func testAStartUpFileThatNeverEndsHoldsNothingUpForLong() throws {
        machine = try Machine()
        machine.environment["SHELL"] = "/bin/bash"
        try "sleep 120\n".write(toFile: machine.home.path + "/.bash_profile", atomically: true, encoding: .utf8)
        let mac = try connect(agents: false)
        mac.until { mac.projects != nil }
        XCTAssertEqual(mac.projects?.capabilities.contains(.looksForAgents), true, "it says that it doesn't know yet")
        XCTAssertTrue(mac.until(30) { mac.projects?.agents?.isEmpty == false }, "the program's own PATH is used then")
        XCTAssertEqual(mac.projects?.capabilities.contains(.looksForAgents), false)
    }

    func testAnAgentStartsWithNoSignalBlockedAndNoFileOfAeres() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, "run grep -E 'Sig(Blk|Ign)' /proc/$PPID/status; ls -l /proc/$PPID/fd | grep -cE 'host.lock|host.log'")
        XCTAssertTrue(mac.until { mac.isIdle(at.chat) && !mac.texts(at.chat).isEmpty })
        let said = mac.texts(at.chat).joined()
        XCTAssertTrue(said.contains("SigBlk:\t0000000000000000"), said)
        XCTAssertTrue(said.hasSuffix("0"), said)
    }

    func testManyThreadsStartedTogetherAllWork() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, "say hi", git: true)
        mac.until { mac.isIdle(at.chat) }
        for _ in 0..<20 { XCTAssertNil(say(mac, at, at.chat, try startThread("say done"))) }
        XCTAssertTrue(mac.until(90) { mac.first?.threads.count == 20 && mac.first!.threads.allSatisfy { $0.group != "working" && $0.line == "done" } },
                      "\(mac.first?.threads.map(\.line) ?? [])")
    }

    /// While the machine is short of memory agents take turns, and one always works. All go once memory frees up.
    func testAgentsTakeTurnsWhileMemoryIsShort() throws {
        machine = try Machine()
        let memory = machine.home.path + "/meminfo"
        func free(_ megabytes: Int) throws {
            try "MemTotal:       128000000 kB\nMemFree:           10000 kB\nMemAvailable:   \(megabytes * 1_000) kB\n".write(toFile: memory, atomically: true, encoding: .utf8)
        }
        machine.environment["AERE_TEST_MEMINFO"] = memory
        // (Not short for a machine this big, though it is less than a tenth.)
        try free(6_000)
        let mac = try connect()
        let at = try start(mac, "say hi")
        mac.until { mac.isIdle(at.chat) }
        for _ in 0..<3 { XCTAssertNil(say(mac, at, at.chat, try startThread("say ready", inCopy: false))) }
        XCTAssertTrue(mac.until(30) { mac.first?.threads.count == 3 && mac.first!.threads.allSatisfy { $0.line == "ready" } && mac.isIdle(at.chat) })
        // (What the threads said has gone to the coordinator, and its answer is over.)
        sleep(2)
        try free(100)
        for thread in try XCTUnwrap(mac.first).threads { XCTAssertNil(say(mac, at, thread.id, "run sleep 6; echo done")) }
        func count(_ line: String) -> Int { mac.first?.threads.filter { $0.line == line }.count ?? 0 }
        XCTAssertTrue(mac.until(30) { mac.first?.threads.count == 3 && count("Waiting for memory to free up") == 2 }, "\(mac.first?.threads.map(\.line) ?? [])")
        XCTAssertEqual(mac.first?.threads.filter { $0.group == "working" }.count, 3)
        // The next one goes though memory stays short.
        XCTAssertTrue(mac.until(30) { count("Waiting for memory to free up") == 1 }, "\(mac.first?.threads.map(\.line) ?? [])")
        try free(6_000)
        XCTAssertTrue(mac.until(5) { count("Waiting for memory to free up") == 0 })
        XCTAssertTrue(mac.until(30) { mac.first!.threads.allSatisfy { $0.group != "working" } }, "\(mac.first?.threads.map(\.line) ?? [])")
    }

    // MARK: Connections

    func testRefusedMacsLeaveNothingBehind() throws {
        machine = try Machine()
        let asking = try Mac(machine)
        macs.append(asking)
        guard case .showCode = asking.greet() else { return XCTFail("it came in") }
        for _ in 0..<210 {
            let other = try Mac(machine)
            guard case .refused(.tryLater) = other.greet() else { return XCTFail("not refused") }
            other.close()
        }
        XCTAssertTrue(machine.run(["status"]).text.contains("Aere is running"))
    }

    /// Only so many new Macs may begin within five minutes. One that is allowed isn't counted.
    func testNewMacsMayBeginOnlySoOften() throws {
        machine = try Machine()
        let identity = RemoteIdentity()
        _ = try connect(identity)
        for _ in 0..<5 {
            let other = try Mac(machine)
            guard case .send = other.greet(isBegunOnly: true) else { return XCTFail("refused too early") }
            other.close()
        }
        let last = try Mac(machine)
        macs.append(last)
        XCTAssertEqual(last.greet(), .refused(.tryLater))
        for _ in 0..<2 {
            let known = try Mac(machine, identity: identity)
            macs.append(known)
            guard case .welcome = known.greet() else { return XCTFail("a known Mac is let in") }
        }
    }

    /// Macs try again by themselves. Those that come while another one is asked about don't keep the next one out.
    func testMacsThatComeWhileOneIsAskedAboutDontCount() throws {
        machine = try Machine()
        let asking = try Mac(machine)
        guard case .showCode = asking.greet() else { return XCTFail("it came in") }
        for _ in 0..<8 {
            let other = try Mac(machine)
            XCTAssertEqual(other.greet(), .refused(.tryLater))
            other.close()
        }
        asking.close()
        // Until the machine has noticed.
        for _ in 0..<20 {
            let next = try Mac(machine)
            macs.append(next)
            if case .showCode = next.greet() { return }
            usleep(100_000)
        }
        XCTFail("nobody can be asked about any more")
    }

    /// Whoever is refused in any case doesn't keep the next one out either.
    func testMacsThatAreRefusedAnywayDontCount() throws {
        machine = try Machine()
        for _ in 0..<6 {
            let phone = try Mac(machine), old = try Mac(machine)
            XCTAssertEqual(phone.greet(kind: .phone), .refused(.hostIsOlder))
            XCTAssertEqual(old.greet(change: { if case .hello(_, _, let id, let name, let sealed, let kind) = $0 {
                .hello(version: 0, oldest: 0, device: id, name: name, sealed: sealed, kind: kind) } else { $0 } }), .refused(.deviceIsOlder))
            phone.close()
            old.close()
        }
        let next = try Mac(machine)
        macs.append(next)
        guard case .showCode = next.greet() else { return XCTFail("nobody can be asked about any more") }
    }

    /// `aere devices add` for a Mac that waits at its number: the question goes, and the next one can be asked about.
    func testAMacThatIsAddedIsNotAskedAboutAnyMore() throws {
        machine = try Machine()
        let identity = RemoteIdentity(), waiting = try Mac(machine, identity: identity)
        macs.append(waiting)
        guard case .showCode = waiting.greet() else { return XCTFail("it came in") }
        XCTAssertEqual(machine.run(["devices", "add", identity.id, "Studio"]).status, 0)
        let next = try Mac(machine), known = try Mac(machine, identity: identity)
        macs += [next, known]
        guard case .showCode = next.greet() else { return XCTFail("the old question is still open") }
        guard case .welcome = known.greet() else { return XCTFail("it was added") }
    }

    func testStopSaysGoodbyeAndLasts() throws {
        machine = try Machine()
        let identity = RemoteIdentity()
        let mac = try connect(identity)
        XCTAssertEqual(machine.run(["stop"]).status, 0)
        XCTAssertTrue(mac.until(5) { mac.ended == .quitting })
        sleep(1)
        let again = try Mac(machine, identity: identity)
        macs.append(again)
        guard case .refused(.notOpen) = again.greet() else { return XCTFail("a Mac started it again") }
        XCTAssertTrue(machine.run(["status"]).text.contains("aere start"))
        XCTAssertTrue(machine.run(["start"]).text.contains("Aere is running"))
        let last = try Mac(machine, identity: identity)
        macs.append(last)
        guard case .welcome = last.greet() else { return XCTFail("not open again") }
    }

    // MARK: Copies

    func testACopyWithWorkThatIsNowhereElseStays() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, try startThread("run echo SECRET > .env; echo notes > untracked.txt"), git: true) { folder in
            try ".env\n".write(toFile: folder + "/.gitignore", atomically: true, encoding: .utf8)
            _ = self.git(["add", "."], folder)
            _ = self.git(["commit", "-qm", "ignore"], folder)
            _ = self.git(["config", "status.showUntrackedFiles", "no"], folder)
        }
        _ = try threadIsDone(mac, at)
        resolve(mac, at)
        XCTAssertTrue(files(copy()).isSuperset(of: [".env", "untracked.txt"]))
        try FileManager.default.removeItem(atPath: copy() + "/untracked.txt")
        XCTAssertNil(mac.press { .project(id: $0, .remove(project: at.project)) })
        XCTAssertTrue(files(copy()).contains(".env"), "what git ignores counts by itself too")
    }

    func testACommitOnNoBranchKeepsItsCopy() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, try startThread("run git checkout -q --detach && echo x > new.txt && git add . && git commit -qm detached && echo ok"), git: true)
        _ = try threadIsDone(mac, at)
        resolve(mac, at)
        XCTAssertTrue(files(copy()).contains("new.txt"))
    }

    func testAThreadGoesOnAfterItsBranchWasDeleted() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, try startThread("say done"), git: true)
        let key = try threadIsDone(mac, at)
        resolve(mac, at)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy()), "a clean copy goes")
        _ = git(["branch", "-D", "aere/t1-part"], at.folder)
        XCTAssertNil(say(mac, at, key, "run git branch --show-current"))
        XCTAssertTrue(mac.until { mac.texts(key).last == "aere/t1-part" }, "\(mac.texts(key)) \(mac.texts(key, "notice"))")
    }

    func testAHookThatFailsDoesntStopAThread() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, try startThread("run cat a.txt"), git: true) { try self.hook("exit 2", $0) }
        let key = try threadIsDone(mac, at)
        XCTAssertEqual(mac.texts(key), ["one"], "\(mac.texts(key, "notice"))")
    }

    func testAThreadThatIsResolvedWhileItStartsDoesNothing() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, try startThread("run touch worked"), git: true) { try self.hook("sleep 3", $0) }
        mac.until { mac.first?.threads.first != nil && mac.isIdle(at.chat) }
        let key = try XCTUnwrap(mac.first?.threads.first).id
        _ = mac.watch(key)
        resolve(mac, at, stop: true)
        mac.until(6) { false }
        XCTAssertEqual(mac.texts(key), [])
        XCTAssertEqual(mac.first?.threads.first?.group, "resolved")
    }

    // MARK: Words

    func testOtherAgentsNeverLockThePersonOutAndNothingTheyWereToldIsLost() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, "say hello")
        mac.until { mac.isIdle(at.chat) }
        for _ in 0..<3 {
            XCTAssertNil(say(mac, at, at.chat, try startThread("say ready", inCopy: false)))
            mac.until { mac.isIdle(at.chat) }
        }
        mac.until { mac.first?.threads.count == 3 && mac.first!.threads.allSatisfy { $0.group != "working" } }
        sleep(1)
        mac.until { mac.isIdle(at.chat) }
        XCTAssertNil(say(mac, at, at.chat, "wait"))
        mac.until { mac.chats[at.chat]?.state.status == "working" }
        for thread in mac.first!.threads {
            _ = mac.watch(thread.id)
            for count in 0..<9 {
                XCTAssertNil(say(mac, at, thread.id, #"tool ask_coordinator {"question":"q-\#(thread.label!)-\#(count)"}"#))
                mac.until { mac.isIdle(thread.id) && mac.texts(thread.id).count >= count + 2 }
                XCTAssertEqual(mac.texts(thread.id).last?.hasPrefix("Asked"), true)
            }
        }
        XCTAssertNil(say(mac, at, at.chat, "say please hear me"))
        XCTAssertNil(mac.press { .stop(id: $0, chat: at.chat) })
        XCTAssertTrue(mac.until { mac.texts(at.chat).last?.contains("please hear me") == true })
        let heard = mac.texts(at.chat).joined(separator: "\n")
        for thread in 1...3 { for count in 0..<9 { XCTAssertTrue(heard.contains("q-t\(thread)-\(count)"), "q-t\(thread)-\(count)") } }
    }

    /// Agents that go on without the person stop after a while; the chat says so once, and what waited goes when the person writes.
    func testAgentsThatGoOnAloneWaitForThePerson() throws {
        machine = try Machine()
        machine.environment["AERE_TEST_TURNS_ALONE"] = "4"
        let mac = try connect()
        let at = try start(mac, try startThread("say ready", inCopy: false))
        let key = try threadIsDone(mac, at)
        func stops() -> Int { mac.texts(at.chat, "notice").filter { $0.contains("wait for you to write") }.count }
        var asked = 0
        while asked < 8, stops() == 0 {
            asked += 1
            XCTAssertNil(say(mac, at, key, #"tool ask_coordinator {"question":"q-\#(asked)"}"#))
            mac.until(10) { mac.isIdle(key) && mac.isIdle(at.chat) && (stops() > 0 || mac.texts(at.chat).joined().contains("q-\(asked)")) }
        }
        XCTAssertEqual(stops(), 1, "after \(asked)")
        XCTAssertFalse(mac.texts(at.chat).joined().contains("q-\(asked)"))
        XCTAssertNil(say(mac, at, at.chat, "say go on"))
        XCTAssertTrue(mac.until(10) { mac.texts(at.chat).joined().contains("q-\(asked)") })
        XCTAssertEqual(stops(), 1)
    }

    /// Ten messages a minute to one thread leave room for ten to the next.
    func testMessagesAreCountedForEachPair() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, "say hello")
        mac.until { mac.isIdle(at.chat) }
        for _ in 0..<2 { XCTAssertNil(say(mac, at, at.chat, try startThread("say ready", inCopy: false))) }
        XCTAssertTrue(mac.until(20) { mac.first?.threads.count == 2 && mac.first!.threads.allSatisfy { $0.line == "ready" } && mac.isIdle(at.chat) })
        // (What the threads answer comes in between.)
        func count(_ words: String) -> Int { mac.texts(at.chat).filter { $0.contains(words) }.count }
        func tell(_ thread: String, _ number: Int, _ answer: String) {
            let before = count(answer)
            XCTAssertNil(say(mac, at, at.chat, #"tool message_thread {"thread":"\#(thread)","text":"say m\#(number)"}"#))
            XCTAssertTrue(mac.until(10) { mac.isIdle(at.chat) && count(answer) == before + 1 }, "\(thread) \(number): \(mac.texts(at.chat).suffix(3))")
        }
        for number in 1...10 { tell("t1", number, "Sent to t1.") }
        tell("t1", 11, "Not sent: at most 10")
        tell("t2", 1, "Sent to t2.")
    }

    func testAMessageThatWaitedForAResolvedThreadIsShownAsNotSent() throws {
        machine = try Machine()
        let mac = try connect()
        let at = try start(mac, try startThread("wait", inCopy: false))
        mac.until { mac.isIdle(at.chat) && mac.first?.threads.first?.line == "Working…" }
        let key = try XCTUnwrap(mac.first?.threads.first).id
        _ = mac.watch(key)
        XCTAssertNil(say(mac, at, key, "MY IMPORTANT WORDS"))
        resolve(mac, at, stop: true)
        XCTAssertTrue(mac.until { mac.texts(key, "notice").contains { $0.contains("MY IMPORTANT WORDS") } })
    }

    func testATurnThatWasCutOffSaysSo() throws {
        machine = try Machine()
        let identity = RemoteIdentity()
        let mac = try connect(identity)
        let at = try start(mac, "wait")
        mac.until { mac.chats[at.chat]?.state.status == "working" }
        XCTAssertEqual(machine.run(["stop", "--now"]).status, 0)
        sleep(1)
        let again = try connect(identity)
        let chat = try XCTUnwrap(again.watch(at.chat))
        XCTAssertEqual(chat.state.status, "resting")
        XCTAssertTrue(again.texts(at.chat, "notice").contains { $0.contains("Cut off") }, "\(chat.entries.map(\.text))")
    }

    // MARK: Files and folders

    func testTheFolderOfATerminalIsMeantByADot() throws {
        machine = try Machine()
        let folder = try machine.folder("code/app")
        XCTAssertTrue(machine.run(["projects", "add", "."], in: folder).text.contains("~/code/app"))
        _ = try machine.folder("code/other")
        XCTAssertTrue(machine.run(["projects", "add", "../other"], in: folder).text.contains("~/code/other"))
    }

    func testAListAnotherVersionWroteIsntLost() throws {
        machine = try Machine()
        _ = try machine.folder("one")
        _ = try machine.folder("two")
        XCTAssertEqual(machine.run(["projects", "add", "~/one"]).status, 0)
        XCTAssertEqual(machine.run(["stop"]).status, 0)
        sleep(1)
        let file = machine.home.path + "/aere/projects.json"
        let text = try String(contentsOfFile: file, encoding: .utf8)
        // An agent this version doesn't know, and a project in a form it can't read.
        try (text.dropLast().replacingOccurrences(of: "\"folder\"", with: "\"agent\":\"later\",\"folder\"") + ",{\"form\":2}]").write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(machine.run(["projects"]).text.contains("~/one"))
        XCTAssertEqual(machine.run(["projects", "add", "~/two"]).status, 0)
        XCTAssertTrue(files(machine.home.path + "/aere").contains { $0.hasPrefix("projects.json.unread") }, "as it was, beside the new one")
    }

    func testAnAgentThatWasInstalledMeanwhileIsFound() throws {
        machine = try Machine()
        let agent = machine.home.appendingPathComponent("bin/opencode"), other = machine.home.appendingPathComponent("bin/claude-agent-acp")
        let script = try FileManager.default.destinationOfSymbolicLink(atPath: agent.path)
        try FileManager.default.removeItem(at: agent)
        try FileManager.default.removeItem(at: other)
        let mac = try connect(agents: false)
        mac.until { mac.projects != nil && mac.projects?.capabilities.contains(.looksForAgents) == false }
        // (This computer may have agents of its own.)
        XCTAssertEqual(mac.projects?.agents?.contains { $0.kind == "opencode" }, false)
        try FileManager.default.createSymbolicLink(atPath: agent.path, withDestinationPath: script)
        XCTAssertNil(mac.press { .project(id: $0, .lookForAgents) })
        XCTAssertEqual(mac.projects?.agents?.contains { $0.kind == "opencode" }, true, "known when the answer comes")
    }
}
