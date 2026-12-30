//
//  RemoteWorkTests.swift
//
//  (Agents on other machines, 2026-12-29) The way of an agent's command to another machine, with the real `ssh` and the real `sshd`: only the
//  encrypted line between the two is a pair of desks here, and the helper is a few lines of Python.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class RemoteWorkTests: XCTestCase {
    @MainActor private final class Way {
        let folder = URL(fileURLWithPath: "/tmp/aere-work-\(UUID().uuidString.prefix(8))")
        let key = RemoteSSHKey(), id = UUID()
        private var here: RemoteBytesDesk!, there: RemoteBytesDesk!
        private var listener: Int32 = -1, source: DispatchSourceRead?
        private(set) var sessions: [RemoteWorkSession] = []
        private var pumps: [RemoteBytesPump] = []
        var mayUse = true
        var ended = 0
        /// The key the other side is told of, when it isn't the one `ssh` has.
        var otherKey: RemoteSSHKey?

        init() throws {
            signal(SIGPIPE, SIG_IGN)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            here = RemoteBytesDesk { [weak self] stream, message in
                // As it travels, and later.
                let line = RemoteWire.line(message)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.there.hearOpener(RemoteWire.read(RemoteBytesMessage.self, from: line)!, on: stream) } }
            }
            there = RemoteBytesDesk { [weak self] stream, message in
                let line = RemoteWire.line(message)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.here.hear(RemoteWire.read(RemoteBytesMessage.self, from: line)!, on: stream) } }
            }
            there.mayUse = { [weak self] in $0 == .ssh && self?.mayUse == true }
            there.onOpen = { [weak self] end, what in
                guard let self, let opening = RemoteWire.read(RemoteWorkOpening.self, from: Data(what.utf8)),
                      let session = RemoteWorkSession(opening, on: end, folder: folder.appendingPathComponent("with a space")) else { return .refused }
                sessions.append(session)
                session.onEnd = { [weak self] in self?.ended += 1 }
                return nil
            }
            try listen()
            let helper = folder.path + "/helper"
            try """
                #!/usr/bin/env python3
                import os, socket, sys, threading
                assert sys.argv[1] == "--socket" and sys.argv[3:] == ["machine", "\(id.uuidString.lowercased())"], sys.argv
                line = socket.socket(socket.AF_UNIX); line.connect(sys.argv[2])
                def up():
                    while True:
                        data = os.read(0, 65536)
                        if not data: break
                        line.sendall(data)
                    line.shutdown(socket.SHUT_WR)
                threading.Thread(target=up, daemon=True).start()
                while True:
                    data = line.recv(65536)
                    if not data: break
                    while data: data = data[os.write(1, data):]
                os._exit(0)
                """.write(toFile: helper, atomically: true, encoding: .utf8)
            try key.privateFile.write(toFile: folder.path + "/key", atomically: true, encoding: .utf8)
            let config = RemoteWork.clientConfig([.init(id: id, alias: "mac-mini", user: NSUserName())], helper: helper, socket: folder.path + "/socket", keyFile: folder.path + "/key")
            try XCTUnwrap(config).write(toFile: folder.path + "/config", atomically: true, encoding: .utf8)
            try XCTUnwrap(RemoteWork.clientProgram(config: folder.path + "/config")).write(toFile: folder.path + "/ssh", atomically: true, encoding: .utf8)
            for (name, mode) in [("helper", 0o700), ("ssh", 0o700), ("key", 0o600)] {
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path + "/" + name)
            }
        }

        private func listen() throws {
            listener = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
            var place = sockaddr_un()
            place.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &place.sun_path) { $0.copyBytes(from: Array((folder.path + "/socket").utf8)) }
            let bound = withUnsafePointer(to: &place) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            XCTAssertEqual(bound, 0)
            XCTAssertEqual(Glibc.listen(listener, 8), 0)
            source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
            source?.setEventHandler { [weak self] in MainActor.assumeIsolated {
                guard let self else { return }
                let fd = accept(self.listener, nil, nil), pump = RemoteBytesPump(fd, self.here.open(.ssh, RemoteWorkOpening(key: (self.otherKey ?? self.key).publicLine)))
                self.pumps.append(pump)
                pump.start()
            } }
            source?.resume()
        }

        var streams: Int { here.count + there.count }
        func cut() { pumps.forEach { $0.stop() } }
        func takeBack() {
            mayUse = false
            there.endAll(.ssh, .notAllowed)
        }

        func end() {
            pumps.forEach { $0.stop() }
            source?.cancel()
            close(listener)
            try? FileManager.default.removeItem(at: folder)
        }

        func start(_ arguments: [String], program: String? = nil, input: Data? = nil) throws -> Running {
            try Running(program ?? folder.path + "/ssh", arguments, input: input, folder: folder)
        }
    }

    /// Its answers go to files, so that nothing here has to read along.
    private final class Running {
        let process = Process(), output: String, errors: String
        private let isDone = NSLock()
        private var over = false
        init(_ program: String, _ arguments: [String], input: Data?, folder: URL) throws {
            let name = folder.path + "/" + UUID().uuidString
            (output, errors) = (name + ".out", name + ".err")
            for file in [output, errors] { FileManager.default.createFile(atPath: file, contents: nil) }
            // (A shell in between: where the program closes the file Foundation watches it by, its end would never come.)
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "\"$@\"; exit $?", "sh", program] + arguments
            process.standardOutput = FileHandle(forWritingAtPath: output)
            process.standardError = FileHandle(forWritingAtPath: errors)
            if let input {
                FileManager.default.createFile(atPath: name + ".in", contents: input)
                process.standardInput = FileHandle(forReadingAtPath: name + ".in")
            } else {
                process.standardInput = FileHandle.nullDevice
            }
            process.terminationHandler = { [weak self] _ in self?.isDone.withLock { self?.over = true } }
            try process.run()
        }
        var isOver: Bool { isDone.withLock { over } }
        var text: String { (try? String(contentsOfFile: output, encoding: .utf8)) ?? "" }
        var problem: String { (try? String(contentsOfFile: errors, encoding: .utf8)) ?? "" }
    }

    private var way: Way!

    @MainActor override func setUp() async throws {
        try XCTSkipUnless(RemoteWorkSession.isHere, "no OpenSSH server on this machine")
        if getuid() == 0 { try? FileManager.default.createDirectory(atPath: "/run/sshd", withIntermediateDirectories: true) }
        way = try Way()
    }

    @MainActor override func tearDown() async throws {
        way?.end()
        way = nil
        RemoteWorkSession.patience = 2
    }

    @MainActor private func until(_ seconds: Double = 20, _ what: String = "", _ done: () -> Bool) async {
        let limit = Date().addingTimeInterval(seconds)
        while !done(), Date() < limit { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    @MainActor @discardableResult
    private func run(_ arguments: [String], program: String? = nil, input: Data? = nil) async throws -> (status: Int32, text: String, problem: String) {
        let running = try way.start(arguments, program: program, input: input)
        await until(30, "\(arguments)") { running.isOver }
        return (running.process.terminationStatus, running.text, running.problem)
    }

    @MainActor func testACommandRunsThereAsInAnySSH() async throws {
        let done = try await run(["mac-mini", "echo out; echo no >&2; id -un; exit 7"])
        XCTAssertEqual(done.text, "out\n\(NSUserName())\n", done.problem)
        XCTAssertEqual(done.problem, "no\n")
        XCTAssertEqual(done.status, 7)
        // What it is given, and a lot of it, both ways.
        var bytes = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        bytes.append(contentsOf: "end".utf8)
        let copied = try way.start(["mac-mini", "cat"], input: bytes)
        await until { copied.isOver }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: copied.output)), bytes)
        // Nothing stays: no stream, no `sshd`, no key of it.
        await until { self.way.streams == 0 && self.way.ended == 2 }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: way.folder.path).filter { $0.hasPrefix("aere-ssh") }, [])
    }

    @MainActor func testFilesAndRepositoriesGoThroughIt() async throws {
        let home = way.folder.path, program = home + "/ssh"
        try "hello".write(toFile: home + "/a", atomically: true, encoding: .utf8)
        let copied = try await run(["-q", "-S", program, home + "/a", "mac-mini:\(home)/b"], program: "/usr/bin/scp")
        XCTAssertEqual(copied.status, 0, copied.problem)
        XCTAssertEqual(try String(contentsOfFile: home + "/b", encoding: .utf8), "hello")
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/rsync") {
            let synced = try await run(["-e", program, home + "/a", "mac-mini:\(home)/c"], program: "/usr/bin/rsync")
            XCTAssertEqual(synced.status, 0, synced.problem)
            XCTAssertEqual(try String(contentsOfFile: home + "/c", encoding: .utf8), "hello")
        }
        let made = try await run(["mac-mini", "git init -q '\(home)/repo' && cd '\(home)/repo' && git -c user.name=a -c user.email=a@example.com commit -q --allow-empty -m first"])
        XCTAssertEqual(made.status, 0, made.problem)
        let cloned = try await run(["-c", "GIT_SSH='\(program)' git clone -q 'mac-mini:\(home)/repo' '\(home)/clone' && git -C '\(home)/clone' log --format=%s"], program: "/bin/sh")
        XCTAssertEqual(cloned.text, "first\n", cloned.problem)
    }

    @MainActor func testNothingButCommandsAndFiles() async throws {
        // A door from there to here, or from here to there.
        let forward = try await run(["-o", "ClearAllForwardings=no", "-o", "ExitOnForwardFailure=yes", "-R", "0:127.0.0.1:9", "mac-mini", "echo open"])
        XCTAssertNotEqual(forward.status, 0)
        XCTAssertEqual(forward.text, "")
        let agent = try await run(["-A", "mac-mini", "echo \"[$SSH_AUTH_SOCK]\""])
        XCTAssertEqual(agent.text, "[]\n")
        // Another key than the one that was named.
        way.otherKey = RemoteSSHKey()
        let refused = try await run(["mac-mini", "echo in"])
        XCTAssertEqual(refused.status, 255)
        XCTAssertEqual(refused.text, "")
        // A machine it doesn't know isn't looked for by another way: this one would answer.
        way.otherKey = nil
        let unknown = try await run(["localhost", "echo in"])
        XCTAssertEqual(unknown.status, 255)
        XCTAssertEqual(unknown.text, "")
        XCTAssertTrue(unknown.problem.hasPrefix("None of the machines Aere knows has that name. It knows: mac-mini."), unknown.problem)
        way.mayUse = false
        let no = try await run(["mac-mini", "echo in"])
        XCTAssertEqual(no.status, 255)
        XCTAssertEqual(no.text, "")
    }

    /// `sshd` alone would leave them running.
    @MainActor func testWhatWasCutOffEndsThere() async throws {
        RemoteWorkSession.patience = 0.5
        for isTakenBack in [false, true] {
            let mark = way.folder.path + "/pids"
            // One that listens to nobody, and what it started.
            let running = try way.start(["mac-mini", "trap '' TERM HUP; sleep 600 & echo $$ $! > '\(mark)'; while :; do sleep 0.1; done"])
            await until { ((try? String(contentsOfFile: mark, encoding: .utf8)) ?? "").hasSuffix("\n") }
            let pids = try String(contentsOfFile: mark, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
            XCTAssertEqual(pids.count, 2)
            XCTAssertTrue(pids.allSatisfy(Self.runs))
            if isTakenBack { way.takeBack() } else { way.cut() }
            await until(10, "ssh ends here") { running.isOver }
            XCTAssertEqual(running.process.terminationStatus, 255)
            await until(10, "and all of it there") { !pids.contains(where: Self.runs) }
            await until { self.way.sessions.count == self.way.ended }
            try FileManager.default.removeItem(atPath: mark)
        }
    }

    /// Asked to end, it starts something that is nobody's child, and is gone.
    @MainActor func testWhatItStartsWhileItEndsEndsToo() async throws {
        let mark = way.folder.path + "/late"
        // (It says nothing: a shell tells of what was ended under it, and to a closed line that ends the shell.)
        let running = try way.start(["mac-mini", "exec > /dev/null 2>&1; trap '' HUP; trap 'trap \"\" TERM; sleep 600 & echo $! > \(mark).new; "
            + "mv \(mark).new \(mark); sleep 0.3; exit' TERM; echo > \(mark).began; while :; do sleep 0.05; done"])
        await until { FileManager.default.fileExists(atPath: mark + ".began") }
        way.takeBack()
        await until(10, "it started one more") { FileManager.default.fileExists(atPath: mark) }
        let late = try XCTUnwrap(pid_t(String(contentsOfFile: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        await until(10, "which ends too") { !Self.runs(late) }
        await until(10, "ssh ends here") { running.isOver }
    }

    /// As with any `ssh`: what a command that ended has left running on purpose goes on.
    @MainActor func testWhatWasLeftRunningGoesOn() async throws {
        let done = try await run(["mac-mini", "nohup sleep 600 > /dev/null 2>&1 & echo $!"])
        let pid = try XCTUnwrap(pid_t(done.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        await until { self.way.ended == 1 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(Self.runs(pid))
        kill(pid, SIGKILL)
    }

    /// One that ended and that nobody asked after counts as gone.
    private static func runs(_ pid: pid_t) -> Bool {
        guard let text = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8), let shut = text.lastIndex(of: ")") else { return false }
        return !text[text.index(after: shut)...].hasPrefix(" Z")
    }

    // MARK: Names, rules, files

    @MainActor func testNames() {
        let ids = (0..<6).map { _ in UUID() }
        let names = RemoteWork.aliases(for: zip(ids, ["Mac mini", "Sam\u{2019}s MacBook Pro", "Mac Mini", "書斎", "-oProxyCommand=x", "Büro 2"]).map { .init(id: $0, name: $1, owner: $0.uuidString) })
        XCTAssertEqual(ids.map { names[$0] }, ["mac-mini", "sams-macbook-pro", "mac-mini-2", "mac", "oproxycommand-x", "buro-2"])
    }

    /// An agent that has a yes for one Mac and knows it by a name must not reach another one by it.
    func testAnAliasStaysWithItsMac() {
        let one = UUID(), two = UUID()
        func names(_ machines: [RemoteWork.Named], _ given: [String: String] = [:]) -> [String?] {
            let all = RemoteWork.aliases(for: machines, given: given)
            return machines.map { all[$0.id] }
        }
        // Whatever the order, and when the first one goes.
        XCTAssertEqual(names([.init(id: two, name: "Mac mini", owner: "b", kept: "mac-mini-2"), .init(id: one, name: "Mac mini", owner: "a", kept: "mac-mini")]), ["mac-mini-2", "mac-mini"])
        XCTAssertEqual(names([.init(id: two, name: "Mac mini", owner: "b", kept: "mac-mini-2")]), ["mac-mini-2"])
        XCTAssertEqual(names([.init(id: two, name: "Mac mini", owner: "b"), .init(id: one, name: "Mac mini", owner: "a", kept: "mac-mini")]), ["mac-mini-2", "mac-mini"])
        // Renamed: a new one, and nobody else gets the old one, but the Mac itself, also when it was set up again.
        let given = ["mac-mini": "a"]
        XCTAssertEqual(names([.init(id: one, name: "Studio", owner: "a", kept: "mac-mini"), .init(id: two, name: "Mac mini", owner: "b")], given), ["studio", "mac-mini-2"])
        XCTAssertEqual(names([.init(id: UUID(), name: "Mac mini", owner: "a")], given), ["mac-mini"])
    }

    func testAStepSaysWhereItRuns() {
        func place(_ command: String) -> String? { RemoteWork.place(in: command).map { "\($0.alias)|\($0.command)" } }
        XCTAssertEqual(place("~/.aere/ssh mac-mini \"npm test\""), "mac-mini|npm test")
        XCTAssertEqual(place("/Users/ada/.aere-dev-two/ssh -tt -o LogLevel=ERROR ada@studio 'cd app && ls'"), "studio|cd app && ls")
        XCTAssertEqual(place("'/tmp/x y/aere-ssh/ssh' mac-mini uname -a"), "mac-mini|uname -a")
        XCTAssertEqual(place("~/.aere/ssh mac-mini"), "mac-mini|")
        XCTAssertEqual(place("~/.aere/ssh mac-mini 'a' 'b'"), "mac-mini|'a' 'b'")
        // What this machine's shell does with it.
        XCTAssertEqual(place("~/.aere/ssh mac-mini \"npm test\" 2>&1 | tail -20"), "mac-mini|npm test")
        XCTAssertEqual(place("~/.aere/ssh mac-mini 'ls' 2>/dev/null"), "mac-mini|ls")
        XCTAssertEqual(place("~/.aere/ssh mac-mini 'cd a && rm b; echo $(ls) > c'"), "mac-mini|cd a && rm b; echo $(ls) > c")
        XCTAssertEqual(place("~/.aere/ssh mac-mini 'bash -s' <<'EOF'\nrm -rf build\nEOF"), "mac-mini|rm -rf build")
        XCTAssertEqual(place("~/.aere/ssh mac-mini \"cat > a\" <<'EOF'\nhello\nEOF\n"), "mac-mini|cat > a")
        for here in ["&& rm -rf build", "|| rm a", "; rm a", ";rm a", "\nrm a", "\r\nrm a", "| sh", "| tee a", "> a", "2>&1 > a", "2>a", "& rm a", "| tail -1 && rm a", "| tail $(rm a)", "\"$(rm a)\"", "\"`rm a`\"", "< a",
                     "<<EOF\n$(rm a)\nEOF", "<<'EOF'\nls\nEOF\nrm a"] {
            XCTAssertNil(place("~/.aere/ssh mac-mini ls \(here)"), here)
        }
        XCTAssertNil(place("~/.aere/ssh -o a;rm mac-mini ls"))
        XCTAssertNil(place("ssh mac-mini ls"))
        XCTAssertNil(place("cat ~/.aere/ssh"))
        XCTAssertNil(place("~/.aere/ssh"))
    }

    func testAStepInWords() {
        func step(_ command: String, _ summary: String? = nil) -> AgentChatToolCall {
            AgentChatToolCall(id: "1", title: command, kind: "execute", status: .completed, summary: summary)
        }
        func words(_ command: String, _ summary: String? = nil) -> String { AgentStepWords.sentence(step(command, summary)) }
        XCTAssertEqual(words("~/.aere/ssh mac-mini \"npm test\""), "Ran the tests on mac-mini")
        XCTAssertEqual(words("/bin/zsh -lc \"~/.aere/ssh mac-mini 'ls -la'\""), "Listed files on mac-mini")
        XCTAssertEqual(words("~/.aere/ssh mac-mini"), "Opened a shell on mac-mini")
        XCTAssertEqual(words("~/.aere/ssh mac-mini 'rm -rf build'"), "Deleted build on mac-mini")
        XCTAssertEqual(words("~/.aere/ssh mac-mini 'df -h'", "Show free disk space"), "Showed free disk space on mac-mini")
        XCTAssertEqual(words("~/.aere/ssh mac-mini 'df -h; rm -rf build'", "Show free disk space"), "Showed free disk space and deleted build on mac-mini")
        XCTAssertEqual(words("~/.aere/ssh mac-mini 'df -h'", "Check the disk of the Mac Mini"), "Checked the disk of the Mac Mini", "not twice")
        XCTAssertEqual(words("~/.aere/ssh mac 'df -h'", "Check machine.txt"), "Checked machine.txt on mac", "a word, not a part of one")
        XCTAssertEqual(words("ssh mac-mini 'npm test'"), "Ran a command", "the person's own ssh")
        let there = AgentStepWords.group(of: step("~/.aere/ssh mac-mini 'npm test'")), here = AgentStepWords.group(of: step("npm test"))
        XCTAssertEqual(AgentStepWords.summary(of: [there, there, here]), "Ran 2 commands on mac-mini, ran a command")
        let several = AgentStepWords.several(there, 2)
        XCTAssertEqual(several.verb + " " + several.rest, "Running 2 commands on mac-mini")
    }

    func testOnlyAereAsksAboutAMachine() throws {
        let request = AgentChatPermissionRequest.working(on: "Mac mini", command: "npm test", id: "m1")
        XCTAssertEqual(request.machine, "Mac mini")
        XCTAssertEqual(request.options.map(\.kind), ["reject_once", "allow_always", "allow_once"])
        XCTAssertTrue(request.refuses("deny"))
        XCTAssertFalse(request.refuses("chat"))
        // What an agent sends never has it.
        XCTAssertNil(AgentChatPermissionRequest(id: "a", toolCall: request.toolCall, options: request.options).machine)
    }

    func testWhoMay() throws {
        XCTAssertEqual(RemoteWorkRule.both(.never, .always), .never)
        XCTAssertEqual(RemoteWorkRule.both(.always, .never), .never)
        XCTAssertEqual(RemoteWorkRule.both(.ask, .always), .always)
        XCTAssertEqual(RemoteWorkRule.both(.always, .ask), .always)
        XCTAssertEqual(RemoteWorkRule.both(.ask, .ask), .ask)
        XCTAssertEqual(try JSONDecoder().decode([RemoteWorkRule].self, from: Data(#"["ask","sometimes"]"#.utf8)), [.ask, .never])
        XCTAssertFalse(RemoteGrants(screen: .control, terminal: true).allows(.ssh), "a yes to the terminal isn't one to agents")
        let me = RemoteIdentity(), other = RemoteIdentity()
        XCTAssertTrue(me.isWorkVoucher(me.workVoucher(for: "a"), for: "a"))
        XCTAssertFalse(me.isWorkVoucher(me.workVoucher(for: "a"), for: "b"))
        XCTAssertFalse(me.isWorkVoucher(other.workVoucher(for: "a"), for: "a"))
        XCTAssertFalse(me.isWorkVoucher(nil, for: "a"))
    }

    func testNothingStrangeGetsIntoTheFiles() {
        let machine = RemoteWork.Machine(id: UUID(), alias: "mac-mini", user: "sam")
        XCTAssertNil(RemoteWork.clientConfig([machine], helper: "/a'b", socket: "/s", keyFile: "/k"))
        XCTAssertNil(RemoteWork.clientConfig([machine], helper: "/a", socket: "/%h", keyFile: "/k"))
        XCTAssertNil(RemoteWork.clientProgram(config: "/a\nb"))
        for user in ["sam\n  ProxyCommand x", "-l", "", "a b"] {
            XCTAssertFalse(RemoteWork.clientConfig([.init(id: UUID(), alias: "mac-mini", user: user)], helper: "/a", socket: "/s", keyFile: "/k")!.contains("Host mac-mini"))
        }
        XCTAssertFalse(RemoteWork.clientConfig([.init(id: UUID(), alias: "* evil", user: "sam")], helper: "/a", socket: "/s", keyFile: "/k")!.contains("evil"))
        XCTAssertNil(RemoteWork.hostConfig(folder: "/a\"b"))
    }

    /// Whatever a command calls itself: one that wouldn't end is ended, also when Aere quits a moment later.
    @MainActor func testNothingStaysByCallingItselfSSHD() async throws {
        let program = way.folder.path + "/sshd", said = way.folder.path + "/pid"
        try FileManager.default.copyItem(atPath: "/bin/bash", toPath: program)
        let running = try way.start(["mac-mini", "exec '\(program)' -c 'trap \"\" TERM HUP; echo $$ > \(said); while :; do sleep 0.1; done'"])
        func pid() -> pid_t? { (try? String(contentsOfFile: said, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        await until(20, "it runs") { pid() != nil }
        let its = try XCTUnwrap(pid())
        XCTAssertEqual(kill(its, 0), 0)
        RemoteWorkSession.patience = 60
        RemoteWorkSession.stopAll(way.sessions)
        await until(5, "gone") { kill(its, 0) != 0 }
        await until(10, "its ssh too") { running.isOver }
    }
}
