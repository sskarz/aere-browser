//
//  HostTests.swift
//
//  (Linux host, 2026-12-23) The whole of it from outside: the real program, stand-in agents, and a Mac on the line.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class HostTests: XCTestCase {
    private var machine: Machine!
    private var macs: [Mac] = []

    override func tearDown() {
        macs.forEach { $0.close() }
        macs = []
        machine?.end()
        machine = nil
    }

    /// A Mac that was let in before.
    private func allowedMac(_ identity: RemoteIdentity = RemoteIdentity(), file: StaticString = #filePath, line: UInt = #line) throws -> Mac {
        XCTAssertEqual(machine.run(["devices", "add", identity.id, "Laptop"]).status, 0, file: file, line: line)
        return try connect(identity, file: file, line: line)
    }
    private func connect(_ identity: RemoteIdentity, file: StaticString = #filePath, line: UInt = #line) throws -> Mac {
        let mac = try Mac(machine, identity: identity)
        macs.append(mac)
        guard case .welcome = mac.greet() else { XCTFail("not let in", file: file, line: line); return mac }
        mac.until { mac.projects?.agents?.isEmpty == false }
        return mac
    }

    /// A project whose coordinator was just told `text`; its chat is on the Mac's screen.
    private func start(_ mac: Mac, _ text: String, git: Bool = false, agent: String? = nil) throws -> (project: UUID, chat: UUID) {
        let folder = try machine.folder("app", git: git)
        XCTAssertNil(mac.press { .project(id: $0, .add(folder: folder, name: nil, agent: agent)) })
        mac.until { mac.first != nil }
        let project = try XCTUnwrap(mac.first).id
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: nil, text: text) })
        mac.until { mac.first?.coordinator != nil }
        let chat = try XCTUnwrap(mac.first?.coordinator).id
        _ = mac.watch(chat)
        return (project, chat)
    }

    func testANewMacWaitsForItsNumberAndIsKnownAfterwards() throws {
        machine = try Machine()
        let identity = RemoteIdentity()
        let mac = try Mac(machine, identity: identity)
        macs.append(mac)
        var shown = "", asked = ""
        let step = mac.greet { code in
            shown = code
            asked = self.machine.run(["devices", "asking"]).text
            XCTAssertEqual(self.machine.run(["devices", "answer", "000 000x", "yes"]).status, 1, "another number lets nobody in")
            XCTAssertEqual(self.machine.run(["devices", "answer", code, "yes"]).status, 0)
        }
        guard case .welcome = step else { return XCTFail("\(String(describing: step))") }
        XCTAssertEqual(RemoteWire.read(RemoteDeviceQuestion.self, from: Data(asked.utf8)), RemoteDeviceQuestion(name: "Laptop", code: shown))
        // Known now, also by the program after a restart.
        mac.close()
        machine.restart()
        let again = try connect(identity)
        // Taken off the list it is out at once, and has to ask.
        XCTAssertEqual(machine.run(["devices", "remove", "laptop"]).status, 0)
        XCTAssertTrue(again.until { again.ended == .removed })
        let third = try Mac(machine, identity: identity)
        macs.append(third)
        guard case .showCode = third.greet() else { return XCTFail("it came in without asking") }
        XCTAssertEqual(machine.run(["devices", "allow"]).status, 2, "only in a terminal")
    }

    func testADeviceListAnotherProgramWroteLetsNobodyIn() throws {
        machine = try Machine()
        XCTAssertEqual(machine.run(["projects"]).status, 0)
        machine.run(["stop"])
        usleep(500_000)
        let identity = RemoteIdentity()
        let list = "[{\"id\":\"\(identity.id)\",\"name\":\"Laptop\",\"allowedAt\":0,\"voucher\":\"\(RemoteIdentity().voucher(for: identity.id))\"}]"
        try list.write(toFile: machine.environment["AERE_HOME"]! + "/devices.json", atomically: true, encoding: .utf8)
        machine.run(["start"])
        let mac = try Mac(machine, identity: identity)
        macs.append(mac)
        guard case .showCode = mac.greet() else { return XCTFail("it came in") }
    }

    func testProjectsAreMadeRenamedAndRemovedFromTheMac() throws {
        machine = try Machine()
        let mac = try allowedMac()
        XCTAssertEqual(mac.projects?.agents?.map(\.kind), ["claude", "opencode"])
        XCTAssertEqual(mac.projects?.capabilities.contains(.opensPorts), true)
        XCTAssertEqual(mac.press { .project(id: $0, .add(folder: "~/nothing", name: nil, agent: nil)) }, "There is no folder ~/nothing on this machine.")
        _ = try machine.folder("site")
        XCTAssertNil(mac.press { .project(id: $0, .add(folder: "~/site", name: nil, agent: "opencode")) })
        XCTAssertTrue(mac.until { mac.first?.name == "site" })
        XCTAssertEqual(mac.first?.folderLine, "~/site")
        XCTAssertEqual(mac.press { .project(id: $0, .add(folder: "site/", name: nil, agent: nil)) }, "~/site is a project already: site.")
        let id = try XCTUnwrap(mac.first).id
        XCTAssertNil(mac.press { .project(id: $0, .rename(project: id, name: " My\nsite ")) })
        XCTAssertTrue(mac.until { mac.first?.name == "My site" })
        XCTAssertNil(mac.press { .send(id: $0, project: id, chat: nil, text: "say hello") })
        XCTAssertTrue(mac.until { mac.first?.coordinator?.agent == "opencode" })
        let chat = try XCTUnwrap(mac.first?.coordinator).id
        _ = mac.watch(chat)
        XCTAssertTrue(mac.until { mac.isIdle(chat) })
        XCTAssertNil(mac.press { .project(id: $0, .remove(project: id)) })
        XCTAssertTrue(mac.until { mac.projects?.projects.isEmpty == true && mac.gone.contains(chat) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: machine.home.appendingPathComponent("site").path), "the folder stays")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: machine.environment["AERE_HOME"]! + "/chats"), [])
    }

    func testAChatStreamsAndSurvivesARestart() throws {
        machine = try Machine(keepsSessions: true)
        let identity = RemoteIdentity()
        var mac = try allowedMac(identity)
        let (project, chat) = try start(mac, "say hello there")
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat) == ["hello there"] })
        XCTAssertEqual(mac.texts(chat, "user"), ["say hello there"])
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "run pwd") })
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).count == 2 })
        XCTAssertEqual(mac.texts(chat).last, URL(fileURLWithPath: machine.home.path + "/app").resolvingSymlinksInPath().path)
        let row = mac.chats[chat]?.entries.first { $0.kind == "activity" }
        XCTAssertEqual(row?.text, "Checked the current folder")
        XCTAssertEqual(row?.activity?.tools.first?.status, "completed")
        // One that is sent twice is done once.
        let id = UUID().uuidString
        for _ in 0..<2 { mac.ask(.send(id: id, project: project, chat: chat, text: "say once")) }
        XCTAssertTrue(mac.until { mac.texts(chat).last == "once" && mac.isIdle(chat) })
        XCTAssertEqual(mac.texts(chat, "user").filter { $0 == "say once" }.count, 1)
        // A Mac that was away gets only what it missed.
        let mark = try XCTUnwrap(mac.chats[chat]).mark
        let kept = mac.chats[chat]
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "say more") })
        mac.close()
        mac = try connect(identity)
        mac.hold(kept)
        mac.ask(.watch(chat: chat, have: mark))
        XCTAssertTrue(mac.until { mac.texts(chat).last == "more" && mac.isIdle(chat) })
        XCTAssertEqual(mac.wholes, 0)
        // The program is started anew: the chat is there, and goes on in its session without showing it twice.
        mac.close()
        machine.restart(now: true)
        mac = try connect(identity)
        XCTAssertEqual(mac.watch(chat)?.state.status, "resting")
        XCTAssertEqual(mac.texts(chat).last, "more")
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "say back") })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "back" && mac.isIdle(chat) })
        XCTAssertFalse(mac.texts(chat).contains { $0.contains("REPLAYED") })
        XCTAssertEqual(mac.texts(chat, "user").last, "say back")
    }

    /// Bug class (2026-12-29): what a helper wrote and did cut the agent's answer into pieces.
    func testAnAgentsHelpersDontCutItsAnswer() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (project, chat) = try start(mac, "helper No valid coupon code.")
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat) == ["No valid coupon code."] }, "\(mac.texts(chat))")
        let rows = mac.chats[chat]?.entries ?? []
        XCTAssertEqual(rows.map(\.kind), ["user", "activity", "agent"])
        XCTAssertEqual(rows.dropFirst().first?.activity?.tools.map(\.status), ["completed"])
        XCTAssertEqual(rows.dropFirst().first?.activity?.isRunning, false)
        XCTAssertEqual(rows.dropFirst().first?.activity?.thought, "")
        // Into the steps there are, which then say what came of it.
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "helped None at all.") })
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).last == "None at all." }, "\(mac.texts(chat))")
        let later = (mac.chats[chat]?.entries ?? []).suffix(3)
        XCTAssertEqual(later.map(\.kind), ["user", "activity", "agent"])
        let steps = later.dropFirst().first
        XCTAssertEqual(steps?.activity?.tools.map(\.status), ["completed", "failed"])
        XCTAssertEqual(steps?.text.contains("1 failed"), true, steps?.text ?? "")
    }

    /// Bug class (2026-12-29): what an agent said outside a turn of the person's stood there in a row for each chunk.
    func testWhatAnAgentSaysAfterItsTurnIsOneAnswer() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (_, chat) = try start(mac, "later The helpers are done.")
        XCTAssertTrue(mac.until { mac.texts(chat).last == "And more. " }, "\(mac.texts(chat))")
        XCTAssertEqual(mac.texts(chat), ["sent", "The helpers are done. ", "And more. "])
    }

    func testAnAgentWithoutItsOldSessionIsToldWhatWasSaid() throws {
        machine = try Machine()
        let identity = RemoteIdentity()
        var mac = try allowedMac(identity)
        let (project, chat) = try start(mac, "say the word is plum")
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).count == 1 })
        mac.close()
        machine.restart()
        mac = try connect(identity)
        _ = mac.watch(chat)
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "what did I say?") })
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).count == 2 })
        XCTAssertTrue(mac.texts(chat)[1].contains("You: the word is plum"), mac.texts(chat)[1])
    }

    func testAnAgentThatOnlyPlannedPlansWhenItComesBack() throws {
        machine = try Machine(keepsSessions: true)
        let identity = RemoteIdentity()
        var mac = try allowedMac(identity)
        let (project, chat) = try start(mac, "mode plan")
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat) == ["plan"] })
        func again(_ text: String, _ count: Int) throws {
            mac.close()
            machine.restart()
            mac = try connect(identity)
            _ = mac.watch(chat)
            XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: text) })
            XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).count == count })
        }
        try again("mode", 2)
        XCTAssertEqual(mac.texts(chat).last, "plan", "before its first turn")
        // It can't go back to it: nothing is sent, and it is not forgotten.
        machine.environment["STAND_IN_STUCK"] = "yes"
        mac.close()
        machine.restart()
        machine.environment["STAND_IN_STUCK"] = nil
        mac = try connect(identity)
        _ = mac.watch(chat)
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "say acted") })
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.status == "failed" })
        XCTAssertEqual(mac.chats[chat]?.entries.last?.text.contains("Plan mode"), true)
        XCTAssertEqual(mac.texts(chat).count, 2)
        try again("mode", 3)
        XCTAssertEqual(mac.texts(chat).last, "plan")
        // Its plan was approved: it plans no more.
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "mode default") })
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).count == 4 })
        try again("mode auto", 5)
        try again("say on", 6)
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "mode") })
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).last == "auto" })
    }

    func testPermissionStopAndAnAgentThatDies() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (project, chat) = try start(mac, "ask rm -rf build")
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.ask != nil })
        let ask = try XCTUnwrap(mac.chats[chat]?.state.ask)
        XCTAssertEqual(ask.tool.title, "rm -rf build")
        XCTAssertTrue(mac.until { mac.first?.needsYou == 1 })
        XCTAssertEqual(mac.press { .answer(id: $0, chat: chat, request: ask.id, option: "maybe", words: nil) }, "That question was already answered, or the agent moved on.")
        XCTAssertNil(mac.press { .answer(id: $0, chat: chat, request: ask.id, option: ask.options.first { $0.kind == "allow_once" }?.id, words: nil) })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "allowed" && mac.isIdle(chat) && mac.first?.needsYou == 0 })
        XCTAssertEqual(mac.chats[chat]?.state.wentWell, true)
        XCTAssertNotNil(mac.press { .answer(id: $0, chat: chat, request: ask.id, option: ask.options.first?.id, words: nil) })

        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "wait") })
        XCTAssertTrue(mac.until { mac.chats[chat]?.entries.last?.activity?.thought == "thinking" })
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.steps == [RemoteStep("Look", state: RemoteStep.done), RemoteStep("Wait", state: RemoteStep.now)] })
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "say after") })
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.waiting == ["say after"] })
        XCTAssertNil(mac.press { .stop(id: $0, chat: chat) })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "after" && mac.isIdle(chat) })
        XCTAssertEqual(mac.chats[chat]?.state.waiting, [])
        XCTAssertNil(mac.chats[chat]?.state.steps, "of the turn before")

        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "die") })
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.status == "failed" })
        XCTAssertEqual(mac.chats[chat]?.entries.last?.isProblem, true)
        XCTAssertNil(mac.chats[chat]?.state.wentWell)
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "say alive") })
        XCTAssertTrue(mac.until { mac.texts(chat).last?.hasSuffix("alive") == true && mac.isIdle(chat) })
    }

    /// Bug class: only the newest row of steps was stopped, so one with a card below it ran for ever.
    func testACommandIsShownWithoutTheShellAroundIt() {
        for (command, shown) in [("/bin/bash -lc 'git commit -m hello'", "git commit -m hello"), ("/bin/zsh -lc ls", "ls"), (#"/bin/zsh -lc "echo it's""#, "echo it's"),
                                 (#"/bin/zsh -lc 'echo it'"'"'s'"#, "echo it's"), (#"/bin/sh -c "echo \"\$HOME\"""#, #"echo "$HOME""#), ("/bin/bash -lc 'a\nb'", "a\nb"),
                                 ("/bin/bash -lc 'ls' extra", nil), ("/bin/bash -lc 'ls'; rm x", nil), (#"/bin/bash -lc "$(rm x)""#, nil), ("/tmp/bash -lc 'ls'", nil),
                                 ("bash -lc 'ls'", nil), ("/bin/bash -lc 'ls", nil), ("git push", nil)] as [(String, String?)] {
            XCTAssertEqual(AgentChatHeld.unwrapped(command), shown ?? command)
        }
    }

    /// Each kind of thing Codex's reviewer can refuse. What goes back is in the spelling codex-cli 0.180.0 took from this test
    /// (`thread/approveGuardianDeniedAction` says no to any other).
    func testEachKindOfRefusalIsShownWholeAndGoesBack() throws {
        let files: [String: Any] = ["read": NSNull(), "write": ["/data"], "entries": [["path": ["type": "path", "path": "/data"], "access": "write"]]]
        var known = AgentChatToolCall(id: "known", title: "", kind: "mcp", status: .inProgress)
        known.take(input: ["to": "Ann"])
        var changed = AgentChatToolCall(id: "changed", title: "", kind: "edit", status: .inProgress)
        changed.diffs = [AgentChatDiff(path: "/etc/hosts", oldText: "a", newText: "b")]
        var running = AgentChatToolCall(id: "running", title: "", kind: "execute", status: .inProgress)
        running.take(input: ["command": "/bin/zsh -lc 'python3'", "cwd": "/repo"])
        func held(_ action: [String: Any], step: String? = "i1", review id: String = "r1") -> AgentChatHeld? {
            var said: [String: Any] = ["threadId": "t", "turnId": "u", "reviewId": id, "startedAtMs": 1, "completedAtMs": 2, "decisionSource": "agent", "action": action,
                                       "review": ["status": "denied", "riskLevel": "high", "userAuthorization": "low", "rationale": "Why not."]]
            said["targetItemId"] = step
            return AgentChatHeld(codexReview: said, steps: ["known": known, "changed": changed, "running": running])
        }
        func back(_ held: AgentChatHeld?) throws -> [String: Any] {
            let all = try JSONSerialization.jsonObject(with: XCTUnwrap(held).approval) as? [String: Any]
            return try XCTUnwrap((all?["event"] as? [String: Any])?["action"] as? [String: Any])
        }
        let typed: [String: Any] = ["type": "writeStdin", "approvalId": "a", "processId": "1", "stdin": "yes\n", "cwd": "/my work/é"]
        let network: [String: Any] = ["type": "networkAccess", "target": "https://a.example:443", "host": "a.example", "protocol": "socks5Tcp", "port": 443]
        let tool: [String: Any] = ["type": "mcpToolCall", "server": "mail", "toolName": "send", "connectorId": NSNull(), "connectorName": "Mail", "toolTitle": NSNull()]
        let patch: [String: Any] = ["type": "applyPatch", "cwd": "/repo", "files": ["/etc/hosts"]]
        let more: [String: Any] = ["type": "requestPermissions", "reason": NSNull(), "permissions": ["network": ["enabled": true], "fileSystem": files]]
        let program: [String: Any] = ["type": "execve", "source": "shell", "program": "/bin/rm", "argv": ["rm", "a b"], "cwd": "/repo"]
        let renamed: [String: Any] = ["type": "execve", "source": "shell", "program": "/bin/busybox", "argv": ["rm", "-rf", "x"], "cwd": "/repo"]
        for (action, step, title, allows) in [(typed, "running", "Type into a running command: yes", true), (typed, "i1", "Type into a running command: yes", false), (network, "i1", "Connect to a.example:443", true), (tool, "known", "Mail.send", true),
                                              (tool, "i1", "Mail.send", false), (patch, "changed", "Change /etc/hosts", true), (patch, "i1", "Change /etc/hosts", false),
                                              (more, "i1", "More access", true), (program, "i1", "/bin/rm 'a b'", true),
                                              (renamed, "i1", "exec -a rm /bin/busybox -rf x", true)] as [([String: Any], String, String, Bool)] {
            let one = try XCTUnwrap(held(action, step: step), title)
            XCTAssertEqual(one.request.toolCall.title.trimmingCharacters(in: .whitespaces), title)
            XCTAssertEqual(one.request.options.contains { $0.id == "accept" }, allows, "\(title): only what is shown whole can be allowed")
            if let folder = ProcessInfo.processInfo.environment["AERE_HELD_OUT"] {
                try one.approval.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(action["type"]!)-\(step).json"))
            }
        }
        // The button says what Codex takes a yes for: the files or the tool, not what would change or be sent.
        for (action, step, name) in [(patch, "changed", "Allow these files once"), (tool, "known", "Allow this tool once"), (program, "i1", "Allow once")] {
            XCTAssertEqual(try XCTUnwrap(held(action, step: step)).request.options.last?.name, name)
        }
        XCTAssertNil(held(["type": "execve", "source": "shell", "program": "/bin/rm", "cwd": "/repo"]), "called by no name")
        XCTAssertTrue(try XCTUnwrap(held(typed, step: "running")?.request.toolCall.input).contains(#""into":"python3""#))
        XCTAssertEqual(try back(held(typed))["cwd"] as? String, "file:///my%20work/%C3%A9")
        XCTAssertEqual(try back(held(network))["protocol"] as? String, "socks5_tcp")
        let wanted = try XCTUnwrap((back(held(more))["permissions"] as? [String: Any])?["file_system"] as? [String: Any])
        XCTAssertEqual(Array(wanted.keys), ["entries"])

        // The same once more is the same card. Another change of the same file, or another command, isn't.
        XCTAssertTrue(try XCTUnwrap(held(patch, step: "changed")).isSame(as: XCTUnwrap(held(patch, step: "changed", review: "r2"))))
        XCTAssertFalse(try XCTUnwrap(held(patch, step: "changed")).isSame(as: XCTUnwrap(held(patch))))
        XCTAssertFalse(try XCTUnwrap(held(program)).isSame(as: XCTUnwrap(held(typed))))
        let command: [String: Any] = ["type": "command", "source": "shell", "command": "ls", "cwd": "/"]
        XCTAssertTrue(try XCTUnwrap(held(command)).isWholeStep)
        XCTAssertFalse(try XCTUnwrap(held(command, review: "sandbox-retry:r1")).isWholeStep, "it ran, inside the sandbox")
    }

    /// What Codex's own reviewer refuses waits as a card while the agent goes on; allowed, Codex hears which review it was.
    func testWhatTheAgentsReviewerHeldBackIsAllowedOnce() throws {
        machine = try Machine()
        try machine.addCodex("--reviews")
        let mac = try allowedMac()
        let (project, chat) = try start(mac, "held both here", agent: "codex")
        XCTAssertTrue(mac.until { mac.texts(chat).last == "went on without it" && mac.chats[chat]?.state.ask != nil })
        let ask = try XCTUnwrap(mac.chats[chat]?.state.ask)
        XCTAssertEqual(ask.isHeld, true)
        XCTAssertEqual(ask.holdsTurn, false)
        XCTAssertEqual(ask.tool.title, "git push")
        XCTAssertEqual(ask.tool.detail, "Nobody asked for it.")
        XCTAssertEqual(ask.isHere, true, "in the project's folder, which the page names")
        XCTAssertEqual(ask.options.map(\.kind), ["reject_once", "allow_once"])
        XCTAssertTrue(mac.until { mac.first?.needsYou == 1 && mac.first?.coordinator?.line == "Needs you · Held back: git push" })

        XCTAssertNil(mac.press { .answer(id: $0, chat: chat, request: ask.id, option: "accept", words: nil) })
        XCTAssertTrue(mac.until { mac.texts(chat).last?.hasPrefix("approved: {") == true })
        let approved = try XCTUnwrap(mac.texts(chat).last)
        for part in [#""command": "/bin/zsh -lc 'git push'""#, #""source": "unified_exec""#, #""status": "denied""#, #""turn_id": "turn-1""#] { XCTAssertTrue(approved.contains(part), approved) }
        XCTAssertFalse(mac.texts(chat, "you").contains { $0.contains("Go ahead") }, "the person pressed a button and wrote nothing")

        // The next one is on the card. A message of the person's own goes on without it.
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.ask?.tool.title == "curl example.com" })
        XCTAssertNil(mac.chats[chat]?.state.ask?.isHere, "it would run elsewhere, and that is said")
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "something else") })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "ok: something else" && mac.chats[chat]?.state.ask == nil })
        XCTAssertTrue(mac.until { mac.first?.needsYou == 0 })

        // Not allowed: nothing more happens.
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "held") })
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.ask != nil && mac.texts(chat).last == "went on without it" })
        let count = mac.texts(chat).count
        XCTAssertNil(mac.press { .answer(id: $0, chat: chat, request: mac.chats[chat]?.state.ask?.id ?? "", option: "decline", words: nil) })
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.ask == nil })
        mac.until(1) { false }
        XCTAssertEqual(mac.texts(chat).count, count)
    }

    /// A Codex that lists its modes: its own Auto, and not the profile called "auto-free".
    func testAChatStartsInTheAgentsOwnAuto() throws {
        machine = try Machine()
        try machine.addCodex("--reviews", "--profiles")
        let mac = try allowedMac()
        let (_, chat) = try start(mac, "settings", agent: "codex")
        XCTAssertTrue(mac.until { mac.texts(chat).last?.hasPrefix("settings: {") == true })
        let said = try XCTUnwrap(mac.texts(chat).last)
        for part in [#""approvalPolicy": "on-request""#, #""approvalsReviewer": "auto_review""#, #""type": "workspaceWrite""#] { XCTAssertTrue(said.contains(part), said) }
        XCTAssertFalse(said.contains("permissions"), said)
    }

    private func allowBoth(_ mac: Mac, _ chat: UUID) {
        XCTAssertTrue(mac.until { mac.texts(chat).last == "went on without it" && mac.chats[chat]?.state.ask != nil })
        for title in ["git push", "curl example.com"] {
            XCTAssertTrue(mac.until { mac.chats[chat]?.state.ask?.tool.title == title })
            XCTAssertNil(mac.press { .answer(id: $0, chat: chat, request: mac.chats[chat]?.state.ask?.id ?? "", option: "accept", words: nil) })
        }
    }

    /// The second is allowed while the agent still takes the first: one message speaks for both.
    func testTwoStepsAllowedAtOnceAreEachToldOnce() throws {
        machine = try Machine()
        try machine.addCodex("--reviews")
        let mac = try allowedMac()
        let (_, chat) = try start(mac, "held both slowly", agent: "codex")
        allowBoth(mac, chat)
        func told() -> [String] { mac.texts(chat).filter { $0.hasPrefix("approved: ") } }
        XCTAssertTrue(mac.until { !told().isEmpty && mac.isIdle(chat) }, "\(mac.texts(chat))")
        mac.until(1) { false }
        XCTAssertEqual(told().count, 1, "\(told())")
        for command in ["git push", "curl example.com"] { XCTAssertEqual(told().first?.components(separatedBy: command).count, 2, "\(told())") }
    }

    /// The agent takes neither: it gets no message about them.
    func testStepsTheAgentDoesntTakeAreNotSpokenOf() throws {
        machine = try Machine()
        try machine.addCodex("--reviews")
        let mac = try allowedMac()
        let (_, chat) = try start(mac, "held both slowly refuses", agent: "codex")
        allowBoth(mac, chat)
        XCTAssertTrue(mac.until { mac.isIdle(chat) })
        mac.until(1) { false }
        XCTAssertTrue(mac.isIdle(chat))
        XCTAssertFalse(mac.texts(chat).contains { $0.hasPrefix("approved: ") }, "\(mac.texts(chat))")
    }

    /// Allowed while a turn runs, it waits for the end of that turn. Stop takes it back: no later message brings it along.
    func testStopTakesBackWhatWasAllowed() throws {
        machine = try Machine()
        try machine.addCodex("--reviews")
        let mac = try allowedMac()
        let (project, chat) = try start(mac, "held cancel", agent: "codex")
        XCTAssertTrue(mac.until { mac.texts(chat).last == "went on without it" && mac.chats[chat]?.state.ask != nil })
        XCTAssertNil(mac.press { .answer(id: $0, chat: chat, request: mac.chats[chat]?.state.ask?.id ?? "", option: "accept", words: nil) })
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.ask == nil })
        XCTAssertNil(mac.press { .stop(id: $0, chat: chat) })
        XCTAssertTrue(mac.until { mac.isIdle(chat) })
        XCTAssertTrue(mac.until { mac.texts(chat, "notice").contains { $0.hasPrefix("Taken back: ") } }, "\(mac.texts(chat, "notice"))")
        XCTAssertFalse(mac.texts(chat, "notice").contains { $0.hasPrefix("Allowed once: ") })
        // The stand-in then tells what it has heard of.
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "Go ahead") })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "approved: null" }, "\(mac.texts(chat))")
        XCTAssertFalse(mac.texts(chat).contains { $0.hasPrefix("approved: {") }, "\(mac.texts(chat))")
    }

    func testStepsAboveACardRunOnlyAsLongAsTheyDo() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (_, chat) = try start(mac, "steps", git: true)
        func rows() -> [RemoteActivity] { mac.chats[chat]?.entries.compactMap(\.activity) ?? [] }
        XCTAssertTrue(mac.until { rows().count == 3 }, "\(rows())")
        XCTAssertEqual(rows().map(\.isRunning), [false, true, true], "over, one that runs, the newest")
        XCTAssertNil(mac.press { .stop(id: $0, chat: chat) })
        XCTAssertTrue(mac.until { rows().map(\.isRunning) == [false, false, false] }, "\(rows())")
        XCTAssertEqual(rows().map { $0.tools.map(\.status) }, [["completed"], ["failed"], ["failed"]])
        XCTAssertEqual(rows().map { $0.tools.map(\.tense) }, [[.done], [.stopped], [.stopped]], "Stop ended them, also the one that says it failed")
    }

    func testAPlanIsApprovedWhereAllOfItIs() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (project, chat) = try start(mac, "tool names", git: true)
        XCTAssertTrue(mac.until { mac.isIdle(chat) && !mac.texts(chat).isEmpty })
        let task = #"tool start_thread {"agent":"opencode","title":"Plan it","pass_on":"none","task":"plan 900"}"#
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: task) })
        XCTAssertTrue(mac.until { mac.first?.threads.first?.group == "needsYou" }, "\(String(describing: mac.first?.threads.first))")
        let thread = try XCTUnwrap(mac.first?.threads.first).id
        _ = mac.watch(thread)
        XCTAssertTrue(mac.until { mac.chats[thread]?.state.ask != nil })
        let ask = try XCTUnwrap(mac.chats[thread]?.state.ask)
        XCTAssertGreaterThan(ask.tool.plan?.count ?? 0, 20_000)
        XCTAssertEqual(ask.tool.plan?.hasSuffix("The end."), true)
        XCTAssertNil(ask.tool.isCut)
        // A Mac with beta 48 shows the input.
        XCTAssertEqual(ask.tool.detail.flatMap(RemoteAskText.object)?["plan"] as? String, ask.tool.plan)
        // The coordinator's chat says so, and can't approve it unread.
        XCTAssertTrue(mac.until { mac.chats[chat]?.entries.contains { $0.card?.contains("\"toolKind\":\"plan\"") == true } == true })
        let json = try XCTUnwrap(mac.chats[chat]?.entries.compactMap(\.card).first { $0.contains("\"toolKind\":\"plan\"") })
        let id = try XCTUnwrap((RemoteAskText.object(json)?["id"] as? String).flatMap(UUID.init))
        XCTAssertNotNil(mac.press { .card(id: $0, chat: chat, card: id, action: "allowOnce", words: nil) })
        XCTAssertNil(mac.press { .answer(id: $0, chat: thread, request: ask.id, option: "yes", words: nil) })
        XCTAssertTrue(mac.until { mac.texts(thread).last == "allowed" })
    }

    func testTheCoordinatorStartsAThreadInItsOwnCopyAndHearsItsReport() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (project, chat) = try start(mac, "tool names", git: true)
        XCTAssertTrue(mac.until { mac.isIdle(chat) && !mac.texts(chat).isEmpty })
        XCTAssertEqual(mac.texts(chat).last, "list_threads read_thread start_thread message_thread resolve_thread")
        let task = #"tool start_thread {"agent":"opencode","title":"Fix it","pass_on":"none","task":"run echo two > b.txt; git add .; git commit -qm two; git branch --show-current; pwd"}"#
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: task) })
        XCTAssertTrue(mac.until { mac.first?.threads.first?.group == "review" })
        let thread = try XCTUnwrap(mac.first?.threads.first)
        XCTAssertEqual([thread.label, thread.title, thread.agent, thread.branch], ["t1", "Fix it", "opencode", "aere/t1-fix-it"])
        _ = mac.watch(thread.id)
        XCTAssertEqual(mac.chats[thread.id]?.entries.first?.from, "the coordinator")
        let said = try XCTUnwrap(mac.texts(thread.id).last).split(separator: "\n")
        XCTAssertEqual(said.first, "aere/t1-fix-it")
        let copy = String(try XCTUnwrap(said.last))
        XCTAssertTrue(copy.hasSuffix("/t1"), copy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: machine.home.path + "/app/b.txt"), "the project's own folder is as it was")
        // Its turn ended without a report: the coordinator has a card and was told.
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).contains { $0.contains("its turn ended without a report") } })
        let cards = mac.chats[chat]?.entries.compactMap(\.card) ?? []
        XCTAssertTrue(cards.contains { $0.contains("\"threadStarted\"") } && cards.contains { $0.contains("\"ended\"") }, "\(cards)")
        // Work that isn't committed keeps it from being done.
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: thread.id, text: "run echo x > c.txt") })
        XCTAssertTrue(mac.until { mac.texts(thread.id).last == "nothing" && mac.isIdle(thread.id) })
        let done = #"tool report {"text":"All done","done":true}"#
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: thread.id, text: done) })
        XCTAssertTrue(mac.until { mac.texts(thread.id).last?.hasPrefix("Not reported yet") == true && mac.isIdle(thread.id) })
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: thread.id, text: "run rm c.txt") })
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: thread.id, text: done) })
        XCTAssertTrue(mac.until { mac.first?.threads.first?.group == "resolved" })
        XCTAssertTrue(mac.until { mac.chats[chat]?.entries.contains { $0.card?.contains("\"report\"") == true && $0.text == "t1 · Fix it: All done" } == true })
        for _ in 0..<50 where FileManager.default.fileExists(atPath: copy) { usleep(100_000) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy), "its copy goes once all is committed")
        XCTAssertEqual(machine.run(["show", "aere/t1-fix-it:b.txt"], program: "/usr/bin/git", in: machine.home.path + "/app").text, "two", "its work is on the branch")
        // A message opens it again, with its copy.
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: thread.id, text: "run cat b.txt; pwd") })
        XCTAssertTrue(mac.until { mac.texts(thread.id).last?.hasPrefix("two\n") == true })
        XCTAssertTrue(mac.until { mac.first?.threads.first?.group != "resolved" })
    }

    func testAThreadsQuestionIsAnsweredOnTheCoordinatorsCard() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (_, chat) = try start(mac, #"tool start_thread {"agent":"opencode","title":"Risky","pass_on":"none","task":"ask push it"}"#)
        func card() -> RemoteEntry? { mac.chats[chat]?.entries.last { $0.card?.contains("\"permission\"") == true } }
        XCTAssertTrue(mac.until { card() != nil })
        XCTAssertEqual(card()?.text, "t1 · Risky asks: push it")
        let thread = try XCTUnwrap(mac.first?.threads.first).id
        _ = mac.watch(thread)
        func step() -> RemoteTool? { mac.chats[thread]?.entries.compactMap(\.activity).last?.tools.last }
        XCTAssertTrue(mac.until { step()?.waitsForPermission == true })
        let json = try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(card()?.card).utf8)) as? [String: Any]
        let id = try XCTUnwrap((json?["id"] as? String).flatMap(UUID.init))
        XCTAssertNotNil(mac.press { .card(id: $0, chat: chat, card: id, action: "allowAlways", words: nil) })
        XCTAssertNil(mac.press { .card(id: $0, chat: chat, card: id, action: "deny", words: nil) })
        XCTAssertTrue(mac.until { card()?.text == "t1 · Risky asks: push it · Denied" })
        XCTAssertEqual(mac.press { .card(id: $0, chat: chat, card: id, action: "deny", words: nil) }, "That question was already answered, or the agent moved on.")
        XCTAssertTrue(mac.until { mac.texts(thread).last == "refused" })
        XCTAssertEqual([step()?.status, step()?.permission], ["failed", "refused"])
    }

    /// A thread that asked the person something isn't finished without a report: the turn after the answer tells how it ended.
    func testAThreadWhoseQuestionStillWaitsIsNotCalledFinished() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (_, chat) = try start(mac, #"tool start_thread {"agent":"opencode","title":"Paint","pass_on":"none","task":"tool ask_person {\"question\":\"Which colour?\",\"options\":[\"Red\",\"Blue\"]}"}"#)
        func cards(_ kind: String) -> Int { mac.chats[chat]?.entries.count { $0.card?.contains("\"\(kind)\"") == true } ?? 0 }
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).contains { $0.contains("it waits for the person to answer a question") } })
        XCTAssertEqual([cards("question"), cards("ended")], [1, 0])
        let thread = try XCTUnwrap(mac.first?.threads.first).id
        _ = mac.watch(thread)
        XCTAssertTrue(mac.until { mac.chats[thread]?.state.ask != nil })
        let ask = try XCTUnwrap(mac.chats[thread]?.state.ask)
        XCTAssertNil(mac.press { .answer(id: $0, chat: thread, request: ask.id, option: "choice.0", words: nil) })
        XCTAssertTrue(mac.until { cards("ended") == 1 })
    }

    /// One that asks and says in the same turn that it is done stays open until the person has answered: resolving it would take the
    /// question away.
    func testAThreadThatAsksAndSaysItIsDoneKeepsItsQuestion() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (project, chat) = try start(mac, #"tool start_thread {"agent":"opencode","title":"Paint","pass_on":"none","task":"say ready"}"#)
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.first?.threads.first != nil })
        let thread = try XCTUnwrap(mac.first?.threads.first).id
        _ = mac.watch(thread)
        XCTAssertTrue(mac.until { mac.isIdle(thread) && mac.texts(thread).last == "ready" })
        let both = #"tools [["ask_person",{"question":"Which colour?","options":["Red","Blue"]}],["report",{"text":"All done","done":true}]]"#
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: thread, text: both) })
        XCTAssertTrue(mac.until { mac.texts(thread).last?.hasPrefix("Reported.") == true && mac.chats[thread]?.state.turn == nil },
                      "\(String(describing: mac.chats[thread]))")
        sleep(1)
        XCTAssertNotEqual(mac.first?.threads.first?.group, "resolved")
        let ask = try XCTUnwrap(mac.chats[thread]?.state.ask, "its question is still there")
        XCTAssertNil(mac.press { .answer(id: $0, chat: thread, request: ask.id, option: "choice.0", words: nil) })
        XCTAssertTrue(mac.until { mac.texts(thread).last == "The person's answer to your question \"Which colour?\": Red" })
    }

    func testAsksThePersonAndGetsTheAnswerAsAMessage() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (_, chat) = try start(mac, #"tool ask_person {"question":"Which colour?","options":["Red","Blue"],"header":"Colour"}"#, agent: "opencode")
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.ask != nil && !mac.texts(chat).isEmpty && mac.chats[chat]?.state.turn == nil }, "\(String(describing: mac.chats[chat]))")
        let ask = try XCTUnwrap(mac.chats[chat]?.state.ask, "it stays after the turn")
        XCTAssertEqual(ask.question?.options.map(\.label), ["Red", "Blue"])
        XCTAssertEqual(ask.holdsTurn, false)
        XCTAssertNil(mac.press { .answer(id: $0, chat: chat, request: ask.id, option: nil, words: ["Green"]) })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "The person's answer to your question \"Which colour?\": Green" })
        XCTAssertTrue(mac.chats[chat]?.entries.contains { $0.text == "Colour: Green" } == true)
    }

    /// What is written in the box under a question answers it: the question goes, and the agent hears it once.
    func testAMessageUnderAQuestionIsItsAnswer() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (project, chat) = try start(mac, #"tool ask_person {"question":"Which colour?","options":["Red","Blue"],"header":"Colour"}"#, agent: "opencode")
        XCTAssertTrue(mac.until { mac.chats[chat]?.state.ask != nil && !mac.texts(chat).isEmpty && mac.chats[chat]?.state.turn == nil }, "\(String(describing: mac.chats[chat]))")
        let ask = try XCTUnwrap(mac.chats[chat]?.state.ask)
        // One sent before the question could be read isn't about it.
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "say more") })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "more" })
        XCTAssertNotNil(mac.chats[chat]?.state.ask)
        sleep(2)
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "Green") })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "The person's answer to your question \"Which colour?\": Green" })
        XCTAssertNil(mac.chats[chat]?.state.ask, "nothing is left to skip")
        XCTAssertTrue(mac.chats[chat]?.entries.contains { $0.text == "Colour: Green" } == true)
        XCTAssertEqual(mac.chats[chat]?.entries.filter { $0.kind == "user" && $0.text == "Green" }.count, 0, "not a message as well")
        XCTAssertNotNil(mac.press { .answer(id: $0, chat: chat, request: ask.id, option: "skip", words: nil) }, "the old card says nothing more")
        // The next one is a message again.
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "say after") })
        XCTAssertTrue(mac.until { mac.texts(chat).last == "after" })
    }

    func testASiteThatRunsThereOpens() throws {
        machine = try Machine()
        let site = try machine.folder("site")
        let big = Data((0..<900_000).map { UInt8($0 % 251) })
        try big.write(to: URL(fileURLWithPath: site + "/big"))
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["python3", "-m", "http.server", "48231", "--bind", "127.0.0.1"]
        server.currentDirectoryURL = URL(fileURLWithPath: site)
        server.standardError = FileHandle.nullDevice
        server.standardOutput = FileHandle.nullDevice
        try server.run()
        defer { server.terminate() }
        sleep(1)
        let mac = try allowedMac()
        mac.ask(.port(stream: 1, .open(port: 48231)))
        mac.ask(.port(stream: 1, .bytes(Data("GET /big HTTP/1.0\r\n\r\n".utf8))))
        XCTAssertTrue(mac.until { mac.ports[1]?.shut == true })
        XCTAssertEqual(mac.ports[1]?.problem, nil)
        XCTAssertEqual(mac.ports[1]?.bytes.suffix(big.count), big)
        mac.ask(.port(stream: 2, .open(port: 48232)))
        mac.ask(.port(stream: 3, .open(port: 22)))
        XCTAssertTrue(mac.until { mac.ports[2]?.shut == true && mac.ports[3]?.shut == true })
        XCTAssertEqual(mac.ports[2]?.problem, .nothingThere)
        XCTAssertEqual(mac.ports[3]?.problem, .refused)
    }

    func testAnAgentCantOpenTheDoorForItself() throws {
        machine = try Machine()
        let mac = try allowedMac()
        let (project, chat) = try start(mac, "run \(Machine.program) devices add \(RemoteIdentity().id) Me")
        XCTAssertTrue(mac.until { mac.isIdle(chat) && !mac.texts(chat).isEmpty })
        XCTAssertEqual(mac.texts(chat).last, "Only you can use this, not an agent.")
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "run \(Machine.program) attach < /dev/null") })
        XCTAssertTrue(mac.until { mac.isIdle(chat) && mac.texts(chat).count == 2 })
        XCTAssertTrue(mac.texts(chat).last?.contains("notForAgents") == true, mac.texts(chat).last ?? "")
    }
}
