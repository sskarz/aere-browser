//
//  RemoteBytesUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Screen and terminal, 2026-12-29) Streams between two devices: what arrives, who waits for whom, and that nothing gets in
//  without the person's yes. Linked into phone/Kit's tests too.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class RemoteBytesUnitTests: XCTestCase {
    /// A Mac and a device of the person's, with a line between them that says what was said when it is told to.
    @MainActor
    private final class Pair {
        var toMac: [(Int, RemoteBytesMessage)] = [], toDevice: [(Int, RemoteBytesMessage)] = []
        lazy var device = RemoteBytesDesk { [unowned self] in self.toMac.append((RemoteWireTrip.there($0), RemoteWireTrip.there($1))) }
        lazy var mac = RemoteBytesDesk { [unowned self] in self.toDevice.append((RemoteWireTrip.there($0), RemoteWireTrip.there($1))) }
        var grants = RemoteGrants(screen: .look, terminal: true)
        /// What was opened on the Mac.
        var opened: [(end: RemoteBytesEnd, what: String)] = []

        init() {
            mac.mayUse = { [unowned self] in self.grants.allows($0) }
            mac.onOpen = { [unowned self] end, what in
                self.opened.append((end, what))
                return nil
            }
        }

        func run() {
            while !toMac.isEmpty || !toDevice.isEmpty {
                let mac = toMac, device = toDevice
                toMac = []
                toDevice = []
                for (stream, message) in mac { self.mac.hearOpener(message, on: stream) }
                for (stream, message) in device { self.device.hear(message, on: stream) }
            }
        }

        func open(_ kind: RemoteBytesKind = .terminal) throws -> (here: RemoteBytesEnd, there: RemoteBytesEnd) {
            let end = device.open(kind, ["a": 1])
            run()
            return (end, try XCTUnwrap(opened.last?.end))
        }
    }
    /// As JSON, as on the line.
    private enum RemoteWireTrip {
        static func there<T: Codable>(_ value: T) -> T { RemoteWire.read([T].self, from: RemoteWire.line([value]))![0] }
    }

    /// Stop: what waits for room isn't sent any more, only the word.
    @MainActor func testWhatWaitsCanBeDropped() throws {
        let pair = Pair(), (here, there) = try pair.open()
        var got = 0, words: [String] = []
        here.onBytes = { data, _ in got += data.count }
        here.onWord = { words.append($0) }
        there.send(Data(count: 3 * RemoteBytesKind.terminal.window))
        XCTAssertGreaterThan(there.waiting, 0)
        there.dropWaiting()
        there.say("over")
        pair.run()
        XCTAssertEqual(got, RemoteBytesKind.terminal.window)
        XCTAssertEqual(there.waiting, 6, "the word waits for room, and nothing before it")
        XCTAssertEqual(words, [])
    }

    /// Whatever was put off until now is done.
    @MainActor private func turn() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }

    /// A device that takes nothing can't have this Mac keep words for it for ever.
    @MainActor func testWordsForNobodyDontPileUp() async throws {
        let pair = Pair(), (here, there) = try pair.open()
        there.send(Data(count: RemoteBytesKind.terminal.window))
        for number in 0..<RemoteBytes.maxWaitingWords { there.say(number) }
        await turn()
        XCTAssertFalse(there.isOver)
        there.say(0)
        XCTAssertFalse(there.isOver, "not in the middle of saying it")
        await turn()
        XCTAssertTrue(there.isOver)
        pair.run()
        XCTAssertTrue(here.isOver)
    }

    @MainActor func testBytesAndWordsArriveInOrderBothWays() async throws {
        let pair = Pair()
        let (here, there) = try pair.open()
        var log: [String] = []
        there.onBytes = { data, through in log.append("bytes \(data.count)"); through() }
        there.onWord = { log.append("word \($0)") }
        there.onFinish = { log.append("finish") }
        here.send(Data(count: RemoteBytes.maxPiece + 5))
        here.say(["b": 2])
        here.send(Data([1]))
        here.finish()
        pair.run()
        XCTAssertEqual(log, ["bytes \(RemoteBytes.maxPiece)", "bytes 5", #"word {"b":2}"#, "bytes 1", "finish"])
        XCTAssertEqual(pair.opened.last?.what, #"{"a":1}"#)

        // Each direction ends by itself.
        XCTAssertFalse(there.isOver)
        var back = Data(), ends: [RemoteBytesProblem?] = []
        here.onBytes = { data, through in back += data; through() }
        here.onEnd = { ends.append($0) }
        there.onEnd = { ends.append($0) }
        there.send(Data("late".utf8))
        there.finish()
        pair.run()
        XCTAssertEqual(back, Data("late".utf8))
        XCTAssertEqual(ends, [nil, nil])
        XCTAssertEqual(pair.mac.count + pair.device.count, 0)
    }

    @MainActor func testTheSenderWaitsForASlowReader() async throws {
        let pair = Pair()
        let (here, there) = try pair.open()
        var waiting: [() -> Void] = [], got = 0
        there.onBytes = { data, through in got += data.count; waiting.append(through) }
        while here.hasRoom { here.send(Data(count: 10_000)) }
        pair.run()
        XCTAssertGreaterThanOrEqual(here.underWay, RemoteBytesKind.terminal.window)
        XCTAssertLessThan(here.underWay, RemoteBytesKind.terminal.window + 10_000)
        let first = got
        var room = 0
        here.onRoom = { room += 1 }
        // Kept here meanwhile, not lost and not sent.
        here.send(Data(count: 7))
        pair.run()
        XCTAssertEqual(got, first)
        waiting.forEach { $0() }
        // Twice counts once.
        waiting.forEach { $0() }
        pair.run()
        XCTAssertEqual(got, first + 7)
        XCTAssertEqual(room, 1)
        waiting.last?()
        pair.run()
        XCTAssertEqual(here.underWay, 0)
        XCTAssertFalse(there.isOver)
    }

    @MainActor func testManyStreamsShareTheLineAndNoneIsShutOut() async throws {
        let pair = Pair()
        let screens = try (0..<3).map { _ in try pair.open(.screen) }
        screens.forEach { $0.there.onBytes = { _, _ in } }
        for screen in screens { while screen.here.hasRoom { screen.here.send(Data(count: 30_000)) } }
        pair.run()
        XCTAssertLessThan(screens.reduce(0) { $0 + $1.here.underWay }, RemoteBytes.lineWindow + 3 * 30_000)
        let terminal = try pair.open()
        XCTAssertTrue(terminal.here.hasRoom, "one with nothing under way may always send a little")
        var got = 0
        terminal.there.onBytes = { data, through in got += data.count; through() }
        terminal.here.send(Data(count: 10))
        pair.run()
        XCTAssertEqual(got, 10)
    }

    @MainActor func testWhoeverDoesntWaitIsEnded() async throws {
        let pair = Pair()
        let (here, there) = try pair.open()
        there.onBytes = { _, _ in }
        var ends: [RemoteBytesProblem?] = []
        there.onEnd = { ends.append($0) }
        here.onEnd = { ends.append($0) }
        for _ in 0..<20 { pair.mac.hearOpener(.bytes(Data(count: RemoteBytes.maxPiece)), on: 1) }
        pair.run()
        XCTAssertEqual(ends, [.refused, .refused])
    }

    @MainActor func testNothingOpensWithoutAYesAndItEndsWithIt() async throws {
        let pair = Pair()
        pair.grants = RemoteGrants(screen: .look)
        var refused: [RemoteBytesProblem?] = []
        let terminal = pair.device.open(.terminal, ["a": 1])
        terminal.onEnd = { refused.append($0) }
        pair.run()
        XCTAssertEqual(refused, [.notAllowed])
        XCTAssertTrue(pair.opened.isEmpty)

        let (screen, there) = try pair.open(.screen)
        var got = 0
        there.onBytes = { data, through in got += data.count; through() }
        screen.onEnd = { refused.append($0) }
        // It is asked at every message: whoever takes the yes back needn't tell anyone.
        pair.grants = .none
        screen.send(Data([1]))
        pair.run()
        XCTAssertEqual(got, 0)
        XCTAssertEqual(refused, [.notAllowed, .notAllowed])
        XCTAssertEqual(pair.mac.count, 0)
    }

    @MainActor func testTakingAYesBackEndsWhatIsOpenOfThatKindOnly() async throws {
        let pair = Pair()
        let terminal = try pair.open(), screen = try pair.open(.screen)
        var ends: [RemoteBytesProblem?] = []
        screen.here.onEnd = { ends.append($0) }
        pair.mac.endAll(.screen, .notAllowed)
        pair.run()
        XCTAssertEqual(ends, [.notAllowed])
        XCTAssertFalse(terminal.here.isOver)
        XCTAssertEqual(pair.device.count, 1)
    }

    @MainActor func testWhatIsntKnownIsRefused() async throws {
        let pair = Pair()
        pair.mac.hearOpener(.open(kind: "teleport", what: "{}"), on: 1)
        pair.mac.hearOpener(.open(kind: "terminal", what: String(repeating: "a", count: RemoteBytes.maxWord + 1)), on: 2)
        pair.mac.hearOpener(.bytes(Data([1])), on: 3)
        XCTAssertEqual(pair.toDevice.map(\.1), [.shut(problem: .refused), .shut(problem: .refused)])
        pair.toDevice = []
        for stream in 10..<10 + RemoteBytes.maxStreams + 1 { pair.mac.hearOpener(.open(kind: "terminal", what: "{}"), on: stream) }
        XCTAssertEqual(pair.toDevice.map(\.1), [.shut(problem: .refused)])
        XCTAssertEqual(RemoteWire.read([RemoteBytesProblem].self, from: Data(#"["onFire"]"#.utf8)), [.lost])
    }

    @MainActor func testALostLineEndsAllAndSaysNothing() async throws {
        let pair = Pair()
        let (here, _) = try pair.open()
        var ends: [RemoteBytesProblem?] = []
        here.onEnd = { ends.append($0) }
        pair.device.lineEnded()
        XCTAssertEqual(ends, [.lost])
        XCTAssertTrue(pair.toMac.isEmpty)
        here.send(Data([1]))
        here.finish()
        XCTAssertTrue(pair.toMac.isEmpty)
    }
}

final class RemoteGrantsUnitTests: XCTestCase {
    func testAYesIsForOneThingOnly() {
        let none = RemoteGrants.none
        XCTAssertEqual(none.adding(.look), RemoteGrants(screen: .look))
        XCTAssertEqual(none.adding(.terminal), RemoteGrants(terminal: true))
        XCTAssertEqual(RemoteGrants(screen: .control).adding(.look), RemoteGrants(screen: .control), "nothing is taken away by it")
        XCTAssertFalse(RemoteGrants(screen: .look).has(.control))
        for kind in RemoteBytesKind.allCases { XCTAssertFalse(none.allows(kind)) }
    }

    func testOnlyThisMacsWordCounts() {
        let mac = RemoteIdentity(), other = RemoteIdentity()
        let grants = RemoteGrants(screen: .look, terminal: false), more = RemoteGrants(screen: .control, terminal: true)
        let word = mac.voucher(for: "phone", grants, stamp: "1")
        XCTAssertEqual(mac.grants(of: "phone", grants, word, stamp: "1"), grants)
        XCTAssertEqual(mac.grants(of: "phone", grants, word, stamp: "2"), .none, "a yes from before the last change, put back")
        XCTAssertEqual(mac.grants(of: "phone", more, word, stamp: "1"), .none, "a setting that somebody changed")
        XCTAssertEqual(mac.grants(of: "another", grants, word, stamp: "1"), .none)
        XCTAssertEqual(mac.grants(of: "phone", grants, other.voucher(for: "phone", grants, stamp: "1"), stamp: "1"), .none)
        XCTAssertEqual(mac.grants(of: "phone", grants, nil, stamp: "1"), .none)
        XCTAssertEqual(mac.grants(of: "phone", grants, mac.voucher(for: "phone"), stamp: "1"), .none, "being let in isn't enough")
    }

    func testWhatANewerAereSaysIsNoYes() throws {
        let read = RemoteWire.read(RemoteGrants.self, from: Data(#"{"screen":"everything","terminal":false}"#.utf8))
        XCTAssertEqual(read, RemoteGrants.none)
    }
}

final class RemoteTerminalUnitTests: XCTestCase {
    func testTheLogKeepsTheEndAndKnowsItsPlaces() {
        var log = RemoteTerminalLog(most: 100_000)
        var all = Data()
        for number in 0..<5_000 {
            let line = Data("line \(number) of what a program writes\n".utf8)
            all += line
            log.append(line)
        }
        XCTAssertEqual(log.end, all.count)
        XCTAssertGreaterThan(log.start, 0)
        XCTAssertLessThanOrEqual(log.end - log.start, 100_000)
        XCTAssertNil(log.piece(from: log.start - 1))
        XCTAssertNil(log.piece(from: log.end))
        var place = log.start, read = Data()
        while let piece = log.piece(from: place, most: 777) { read += piece; place += piece.count }
        XCTAssertEqual(read, all.suffix(all.count - log.start))
        // From the start of a line.
        let beginning = log.beginning(for: nil)
        XCTAssertEqual(all[beginning.place - 1], 0x0A)
        XCTAssertEqual(log.beginning(for: 5).place, beginning.place)
        XCTAssertEqual(log.beginning(for: log.end).place, log.end)
        XCTAssertEqual(log.beginning(for: log.end + 1).place, beginning.place, "from another terminal")
    }

    func testAScreenFromTheMiddleKnowsTheSwitches() {
        var log = RemoteTerminalLog(most: 70_000)
        // In two parts, as they may come.
        log.append(Data("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?20".utf8))
        log.append(Data("04;1h\u{1B}[?9999h\u{1B}[31m".utf8))
        for _ in 0..<4_000 { log.append(Data("something that is long enough to fall out\n".utf8)) }
        XCTAssertEqual(log.beginning(for: nil).modes, "\u{1B}[?1h\u{1B}[?25l\u{1B}[?1049h\u{1B}[?2004h")
        for _ in 0..<2 { log.append(Data("\u{1B}c".utf8)); for _ in 0..<4_000 { log.append(Data("and after everything was set back\n".utf8)) } }
        XCTAssertEqual(log.beginning(for: nil).modes, "")
    }
}

final class TerminalInkUnitTests: XCTestCase {
    func testAPasteStaysAPaste() {
        func paste(_ text: String, _ isMarked: Bool = false) -> String { String(decoding: TerminalInk.paste(text, isMarked: isMarked), as: UTF8.self) }
        XCTAssertEqual(paste("ls -l"), "ls -l")
        XCTAssertEqual(paste("a\nb\r\nc\td"), "a\rb\rc\td")
        XCTAssertEqual(paste("a\nb", true), "\u{1B}[200~a\rb\u{1B}[201~")
        // Nothing in it ends the paste, or is a key.
        XCTAssertEqual(paste("x\u{1B}[201~\nrm -rf y\u{3}\u{9B}201~", true), "\u{1B}[200~x[201~\rrm -rf y201~\u{1B}[201~")
        XCTAssertEqual(paste("\u{1B}\u{7F}", true), "")
        XCTAssertEqual(paste("Grüße 👋🏽"), "Grüße 👋🏽")
    }

    func testOnlyWebPagesOpen() {
        XCTAssertEqual(TerminalInk.link("https://example.com/a?b=c")?.host, "example.com")
        XCTAssertNotNil(TerminalInk.link(" http://localhost:3000 "))
        for text in ["file:///etc/passwd", "/etc/passwd", "~/x.command", "ssh://a", "javascript:alert(1)", "x-apple.systempreferences:", "https:///", "HTTPS://", ""] {
            XCTAssertNil(TerminalInk.link(text), text)
        }
    }

    func testTabsAreCalledByProgramOrFolder() {
        func terminal(_ folder: String, _ name: String = "zsh", busy: Bool = false) -> RemoteTerminal { RemoteTerminal(id: UUID(), name: name, folder: folder, isBusy: busy) }
        let all = [terminal("~"), terminal("~/code/app"), terminal("~/code/app"), terminal("~/code/app", "npm", busy: true), terminal("/")]
        let titles = TerminalInk.titles(all)
        XCTAssertEqual(all.map { titles[$0.id] }, ["Home", "app", "app 2", "npm", "/"])
    }
}
