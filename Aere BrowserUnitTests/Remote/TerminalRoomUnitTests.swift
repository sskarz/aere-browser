//
//  TerminalRoomUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Screen and terminal, 2026-12-29) Real shells, with a device at the other end of a line: what is typed runs, what it writes
//  arrives, the shell outlives the line, and closing ends what runs in it. Linked into linux/Tests too: the same code runs there.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class TerminalRoomUnitTests: XCTestCase {
    @MainActor
    private final class World {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-terminal-\(UUID().uuidString)")
        var knowsNames = true
        lazy var room = TerminalRoom(nameOf: { [unowned self] in knowsNames ? Self.name($0) : nil }) { [home] folder, size in
            TerminalShell.Launch(helper: TerminalRoomUnitTests.helper, shell: "/bin/sh", folder: folder,
                                 environment: ["HOME": home.path, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "$ "], size: size)
        }
        /// A line to a device, which can be cut.
        lazy var device = RemoteBytesDesk { [unowned self] in self.toMac.append(($0, $1)); self.pass() }
        lazy var mac = RemoteBytesDesk { [unowned self] in self.toDevice.append(($0, $1)); self.pass() }
        var toMac: [(Int, RemoteBytesMessage)] = [], toDevice: [(Int, RemoteBytesMessage)] = []
        private var isPassing = false
        var place: TerminalRoom.Place?

        init() throws {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            connect()
        }

        /// A new line, as after the old one was lost.
        func connect() {
            mac.lineEnded()
            device.lineEnded()
            toMac = []
            toDevice = []
            mac.mayUse = { _ in true }
            mac.onOpen = { [unowned self] end, what in
                guard let opening = RemoteWire.read(RemoteTerminalOpening.self, from: Data(what.utf8)) else { return .refused }
                return self.room.open(opening, on: end, owner: "phone") { self.place ?? TerminalRoom.Place(folder: self.home.path, name: "~") }
            }
        }

        private func pass() {
            guard !isPassing else { return }
            isPassing = true
            // Never before whoever said it has gone on, as on a real line.
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.isPassing = false
                let (mac, device) = (self.toMac, self.toDevice)
                self.toMac = []
                self.toDevice = []
                for (stream, message) in mac { self.mac.hearOpener(message, on: stream) }
                for (stream, message) in device { self.device.hear(message, on: stream) }
            } }
        }

        func end() {
            room.closeAll()
            try? FileManager.default.removeItem(at: home)
        }

        static func name(_ process: pid_t) -> String? {
            #if os(Linux)
            (try? String(contentsOfFile: "/proc/\(process)/comm", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            #else
            "sh"
            #endif
        }
    }

    /// What a device has on its screen.
    @MainActor
    private final class Screen {
        let id: UUID
        let reader = RemoteTerminalReader()
        var data = Data(), resets = 0, sizes: [RemoteTerminalSize] = [], exit: Int32??, lost: [RemoteBytesProblem?] = []
        var text: String { String(decoding: data, as: UTF8.self) }
        init(_ id: UUID = UUID()) {
            self.id = id
            reader.onBytes = { [unowned self] in self.data += $0 }
            reader.onReset = { [unowned self] in self.data = Data(); self.resets += 1 }
            reader.onSize = { [unowned self] in self.sizes.append($0) }
            reader.onExit = { [unowned self] in self.exit = .some($0) }
            reader.onLost = { [unowned self] in self.lost.append($0) }
        }
        func open(in world: World, chat: UUID? = nil, project: UUID? = nil, isKnown: Bool = false, _ size: RemoteTerminalSize = RemoteTerminalSize(80, 24)) {
            reader.take(up: world.device.open(.terminal, RemoteTerminalOpening(terminal: id, chat: chat, project: project, isKnown: isKnown, size: size, have: reader.have)))
        }
        func type(_ text: String) { reader.type(Data(text.utf8)) }
    }

    fileprivate nonisolated static var helper: String {
        #if os(Linux)
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("aere").path
        #else
        // The one in the app, which hosts these tests: the loose one beside it doesn't find its framework.
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/aere").path
        #endif
    }

    @MainActor private func wait(_ what: String, seconds: Double = 15, _ isSo: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(seconds)
        while !isSo(), Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(isSo(), what, line: line)
    }

    @MainActor func testAShellInItsOwnTerminal() async throws {
        let world = try World()
        defer { world.end() }
        let screen = Screen()
        screen.open(in: world, RemoteTerminalSize(91, 33))
        // It leads its terminal: jobs, Ctrl+C and the window's size work, and it is a log-in shell.
        screen.type("stty size; tty; echo \"zero=$0\"; pwd; ps -o tty= -p $$; echo lines=$((40+2))\n")
        await wait("it ran") { screen.text.contains("lines=42") }
        XCTAssertTrue(screen.text.contains("33 91"), screen.text)
        XCTAssertTrue(screen.text.contains("zero=-sh"), screen.text)
        XCTAssertTrue(screen.text.contains(world.home.lastPathComponent), screen.text)
        XCTAssertFalse(screen.text.contains("not a tty"), screen.text)
        XCTAssertFalse(screen.text.contains("job control"), screen.text)
        // Nothing of this program's own environment, nor what it has open.
        setenv("AERE_TEST_SECRET", "not-for-shells", 1)
        defer { unsetenv("AERE_TEST_SECRET") }
        let second = Screen()
        second.open(in: world)
        second.type("env; ls /dev/fd | tr '\\n' ' '; echo done=$((1+1))\n")
        await wait("it ran") { second.text.contains("done=2") }
        XCTAssertFalse(second.text.contains("not-for-shells"))
        #if os(Linux)
        XCTAssertTrue(second.text.contains("\n0 1 2 3 done=2"), second.text)
        #endif
        second.reader.close()
        await wait("closed") { world.room.terminals.count == 1 }
        XCTAssertEqual(world.room.terminals.map(\.id), [screen.id])
        XCTAssertEqual(world.room.terminals.first?.folder, "~")
    }

    /// The other machine may say anything: no number of its ends this app, and no terminal is there twice.
    @MainActor func testWhatNoMachineSays() async throws {
        let world = try World()
        defer { world.end() }
        for (place, live) in [(Int.max, Int.max), (Int.min, Int.max), (-1, 5), (6, 5), (Int.max - 1, 1)] {
            world.mac.onOpen = { end, _ in
                end.say(RemoteTerminalWord.from(place, modes: "", live: live))
                end.send(Data("hello".utf8))
                return nil
            }
            let screen = Screen()
            screen.open(in: world)
            await wait("it goes on") { screen.text == "hello" }
        }
        let one = RemoteTerminal(id: UUID(), name: "zsh", folder: "~")
        XCTAssertEqual(RemoteTerminal.list([one, one]), [one])
    }

    /// A program can ask its terminal something (where the cursor is). One screen answers, once, and never what was asked before it came.
    @MainActor func testOneScreenAnswersAndNothingOld() async throws {
        let world = try World()
        defer { world.end() }
        let first = Screen()
        first.open(in: world)
        // (No prompt: one that comes after the second has joined is new to it, and it may answer that.)
        first.type("stty -echo; PS1=; echo ask=$((1+1))\n")
        await wait("it ran") { first.text.contains("ask=2\r\n") }
        // The second answers whatever it is sent: a shell would run it.
        let second = Screen(first.id)
        second.reader.onBytes = { [unowned second] in
            second.data += $0
            second.reader.answer(Data("echo old=$((3+4))\n".utf8))
        }
        second.open(in: world, isKnown: true)
        await wait("it has all") { second.text.contains("ask=2") && !first.reader.isInUse }
        XCTAssertTrue(second.reader.isInUse)
        second.reader.onBytes = { [unowned second] in second.data += $0 }
        // Both hear a question; only the one in use answers.
        for screen in [first, second] {
            let answer = screen === first ? "echo first=$((4+4))\n" : "echo second=$((4+5))\n"
            var hasAnswered = false
            screen.reader.onBytes = { [unowned screen] in
                screen.data += $0
                if !hasAnswered, screen.text.contains("where=3") { hasAnswered = true; screen.reader.answer(Data(answer.utf8)) }
            }
        }
        second.type("echo where=$((1+2))\n")
        await wait("answered") { second.text.contains("second=9") }
        second.type("echo last=$((5+5))\n")
        await wait("on both") { first.text.contains("last=10") }
        XCTAssertFalse(first.text.contains("old=7"), first.text)
        XCTAssertFalse(first.text.contains("first=8"), first.text)
        // It goes: the other one is in use again.
        second.reader.leave()
        await wait("in use again") { first.reader.isInUse }
    }

    @MainActor func testInterruptAndResize() async throws {
        let world = try World()
        defer { world.end() }
        let screen = Screen()
        screen.open(in: world)
        screen.type("sleep 100; echo after=$((6*7))\n")
        await wait("what runs is in the list") { world.room.terminals.first?.isBusy == true }
        #if os(Linux)
        XCTAssertEqual(world.room.terminals.first?.name, "sleep")
        #endif
        screen.type("\u{03}")
        screen.type("echo free=$((2+3))\n")
        await wait("Ctrl+C ended it") { screen.text.contains("free=5") }
        screen.reader.resize(RemoteTerminalSize(50, 20))
        screen.type("stty size\n")
        await wait("the new size") { screen.text.contains("20 50") }
        // One that no program could work with.
        screen.reader.resize(RemoteTerminalSize(-4, 1_000_000))
        screen.type("stty size\n")
        await wait("a size within reason") { screen.text.contains("500 10") }
    }

    @MainActor func testItGoesOnWithoutTheDeviceAndNothingIsMissedOrTwice() async throws {
        let world = try World()
        defer { world.end() }
        let screen = Screen()
        screen.open(in: world)
        screen.type("stty -echo; PS1=; echo ready=$((1+1))\n")
        await wait("ready") { screen.text.contains("ready=2") }
        screen.type("for i in 1 2 3 4 5 6 7 8; do echo step$i.; sleep 0.1; done; echo over=$((3+3)); touch ~/done\n")
        await wait("it began") { screen.text.contains("step2.") }
        world.connect()
        XCTAssertEqual(screen.lost, [.lost])
        XCTAssertFalse(screen.text.contains("over=6"))
        let done = world.home.appendingPathComponent("done").path
        await wait("it went on with nobody there") { FileManager.default.fileExists(atPath: done) }
        XCTAssertEqual(world.room.terminals.count, 1)
        screen.open(in: world, isKnown: true)
        await wait("the rest came") { screen.text.contains("over=6") }
        XCTAssertEqual(screen.resets, 0)
        for step in 1...8 { XCTAssertEqual(screen.text.components(separatedBy: "step\(step).").count, 2, "step \(step)") }
        // A second device sees all of it, and both see what one types.
        let other = Screen(screen.id)
        other.open(in: world, isKnown: true, RemoteTerminalSize(40, 15))
        await wait("it has everything") { other.text.contains("over=6") && other.text.contains("step1.") }
        XCTAssertEqual(screen.sizes, [RemoteTerminalSize(40, 15)], "lines break there as here")
        other.type("echo both=$((5+5))\n")
        await wait("both") { other.text.contains("both=10") && screen.text.contains("both=10") }
    }

    @MainActor func testAFloodFillsNoMemoryAndStopsForCtrlC() async throws {
        let world = try World()
        defer { world.end() }
        let screen = Screen()
        screen.open(in: world)
        screen.type("yes 'something that fills lines and lines'\n")
        await wait("it floods") { screen.data.count > 5_000_000 }
        screen.type("\u{03}")
        screen.type("echo quiet=$((4+4))\n")
        await wait("it stopped") { screen.text.suffix(400).contains("quiet=8") }
        // One that comes now gets the end of it, from the start of a line.
        let late = Screen(screen.id)
        late.open(in: world, isKnown: true)
        await wait("the end") { late.text.contains("quiet=8") }
        XCTAssertLessThanOrEqual(late.data.count, 2 * 1_024 * 1_024 + 100_000)
        XCTAssertTrue(late.text.hasPrefix("something that fills"), String(late.text.prefix(80)))
    }

    @MainActor func testALongPasteArrivesWhole() async throws {
        let world = try World()
        defer { world.end() }
        let screen = Screen()
        screen.open(in: world)
        screen.type("stty raw -echo; echo go=$((1+0)); head -c 300000 | cksum; stty sane; echo end=$((2+0))\n")
        await wait("it reads") { screen.text.contains("go=1") }
        let paste = Data((0..<300_000).map { UInt8(97 + $0 % 26) })
        screen.reader.type(paste)
        await wait("all of it") { screen.text.contains("end=2") }
        XCTAssertTrue(screen.text.contains(" 300000"), screen.text)
    }

    /// "echo x | sleep 30": the program that gives the group its number is gone, and nobody can say what runs.
    @MainActor func testWhatHasNoNameIsBusyToo() async throws {
        let world = try World()
        defer { world.end() }
        let screen = Screen()
        screen.open(in: world)
        await wait("it is there") { world.room.terminals.first?.name.isEmpty == false && !screen.text.isEmpty }
        let name = world.room.terminals.first?.name
        world.knowsNames = false
        screen.type("true | sleep 100\n")
        await wait("it is busy") { world.room.terminals.first?.isBusy == true }
        XCTAssertEqual(world.room.terminals.first?.name, name, "it keeps the last one it had")
        screen.type("\u{3}")
        await wait("it isn't any more") { world.room.terminals.first?.isBusy == false }
    }

    @MainActor func testExitAndClose() async throws {
        let world = try World()
        defer { world.end() }
        let screen = Screen()
        screen.open(in: world)
        screen.type("echo last=$((9+0)); exit 3\n")
        await wait("it ended") { screen.exit != nil }
        XCTAssertEqual(screen.exit, .some(3))
        XCTAssertTrue(screen.text.contains("last=9"))
        XCTAssertTrue(world.room.terminals.isEmpty)
        // Asked for again, it isn't begun anew.
        let again = Screen(screen.id)
        again.open(in: world)
        await wait("no") { again.lost == [.nothingThere] }
        let unknown = Screen()
        unknown.open(in: world, isKnown: true)
        await wait("no") { unknown.lost == [.nothingThere] }

        // Closing ends what runs, also what asks not to be.
        let stubborn = Screen(), mark = world.home.appendingPathComponent("pid")
        stubborn.open(in: world)
        stubborn.type("trap '' HUP; echo $$ > \(mark.path); sleep 200\n")
        await wait("it runs") { ((try? String(contentsOf: mark, encoding: .utf8)) ?? "").hasSuffix("\n") }
        let process = try XCTUnwrap(pid_t(try String(contentsOf: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        stubborn.reader.close()
        await wait("it is gone") { kill(process, 0) != 0 }
        XCTAssertTrue(world.room.terminals.isEmpty)
        await wait("the device hears of it") { stubborn.exit != nil }
    }

    @MainActor func testTheyGoWithTheirChatAndProject() async throws {
        let world = try World(), chat = UUID(), next = UUID(), project = UUID()
        defer { world.end() }
        let ofChat = Screen(), ofProject = Screen(), ofNobody = Screen()
        ofChat.open(in: world, chat: chat)
        ofProject.open(in: world, project: project)
        ofNobody.open(in: world)
        await wait("three") { world.room.terminals.count == 3 }
        // Another agent goes on with the chat.
        world.room.move(from: chat, to: next)
        XCTAssertEqual(world.room.terminals.first { $0.id == ofChat.id }?.chat, next)
        world.room.closeAll(in: [chat])
        XCTAssertEqual(world.room.terminals.count, 3)
        world.room.closeAll(in: [next])
        await wait("the chat's is gone") { world.room.terminals.count == 2 && ofChat.exit != nil }
        world.room.closeAll(in: [], project: project)
        await wait("the project's too") { ofProject.exit != nil }
        XCTAssertEqual(world.room.terminals.map(\.id), [ofNobody.id])
    }

    @MainActor func testARemovedDevicesTerminalsEnd() async throws {
        let world = try World()
        defer { world.end() }
        let screen = Screen()
        screen.open(in: world)
        await wait("it is there") { !world.room.terminals.isEmpty }
        world.room.closeAll(of: "somebody else")
        XCTAssertEqual(world.room.terminals.count, 1)
        world.room.closeAll(of: "phone")
        XCTAssertTrue(world.room.terminals.isEmpty, "at once")
        // A folder that is gone is no reason not to open one.
        world.place = TerminalRoom.Place(folder: "/nowhere/at/all", name: "nowhere")
        let next = Screen()
        next.open(in: world)
        next.type("echo here=$((7+0))\n")
        await wait("it opens") { next.text.contains("here=7") }
        for _ in 0..<TerminalRoom.most - 1 { Screen().open(in: world) }
        let most = Screen()
        most.open(in: world)
        await wait("too many") { most.lost == [.tooMany] }
    }
}
