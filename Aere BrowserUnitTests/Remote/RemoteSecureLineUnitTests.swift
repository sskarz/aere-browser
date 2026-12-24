//
//  RemoteSecureLineUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Your Machines, simpler, 2026-12-23) The direct line between two Aeres: what each side gets, every way the bytes can come or be
//  spoiled, and someone in between. Linked into linux/Tests too, so the same tests run with both crypto libraries.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class RemoteSecureLineUnitTests: XCTestCase {
    private typealias Line = RemoteSecureLine
    private typealias Frame = RemoteSecureLine.Frame

    private func pair() throws -> (dials: Line, listens: Line) {
        var dials = Line(.dials), listens = Line(.listens)
        let answer = try XCTUnwrap(listens.receive(dials.opening).answer)
        XCTAssertNil(try dials.receive(answer).answer)
        return (dials, listens)
    }
    private func text(_ text: String, _ channel: Line.Channel = .asks) -> Frame { Frame(channel, .line, Data(text.utf8)) }
    private func problem(_ work: () throws -> Void) -> Line.Problem? {
        do { try work(); return nil } catch { return error as? Line.Problem }
    }

    func testBothDirectionsAndBothChannels() throws {
        var (a, b) = try pair()
        XCTAssertTrue(a.isOpen && b.isOpen)
        XCTAssertNotNil(a.binding)
        XCTAssertEqual(a.binding, b.binding)
        let frames = [text("hello"), text("the other way", .back), Frame(.asks, .end), text(""), text("who", .word)]
        var bytes = Data()
        for frame in frames { bytes += try XCTUnwrap(a.seal(frame)) }
        XCTAssertEqual(try b.receive(bytes).frames, frames)
        XCTAssertEqual(try a.receive(XCTUnwrap(b.seal(text("back")))).frames, [text("back")])
        XCTAssertFalse(bytes.range(of: Data("hello".utf8)) != nil, "nothing readable on the way")
        XCTAssertNotEqual(try pair().dials.binding, a.binding, "each line has its own keys")
    }

    func testBytesComeInAnyPieces() throws {
        var a = Line(.dials), b = Line(.listens)
        var answer = Data()
        for byte in a.opening { answer += try b.receive(Data([byte])).answer ?? Data() }
        for byte in answer { _ = try a.receive(Data([byte])) }
        let bytes = try XCTUnwrap(a.seal(text("one"))) + XCTUnwrap(a.seal(text("two")))
        var got: [Frame] = []
        for byte in bytes { got += try b.receive(Data([byte])).frames }
        XCTAssertEqual(got, [text("one"), text("two")])
        // The opening's answer and the first frame in one piece.
        var c = Line(.dials), d = Line(.listens)
        let first = try XCTUnwrap(d.receive(c.opening).answer)
        XCTAssertEqual(try c.receive(first + XCTUnwrap(d.seal(text("early")))).frames, [text("early")])
    }

    func testNothingIsSaidToWhoeverIsntAere() throws {
        for other in ["GET / HTTP/1.1\r\n\r\n", "SSH-2.0-OpenSSH_9.9\r\n", "\u{16}\u{3}\u{1}", "AEREDIREKT"] {
            var line = Line(.listens)
            XCTAssertEqual(problem { _ = try line.receive(Data(other.utf8)) }, .notAere, other)
            XCTAssertEqual(problem { _ = try line.receive(Line(.dials).opening) }, .notAere, "over is over")
            XCTAssertNil(line.seal(text("no")))
        }
        var newer = Line(.dials)
        var opening = Line(.listens).opening
        opening[opening.startIndex + 10] = 2
        XCTAssertEqual(problem { _ = try newer.receive(opening) }, .otherVersion(2))
        // Half of it: still waiting, nothing sealed.
        var half = Line(.listens)
        XCTAssertNil(try half.receive(Line(.dials).opening.prefix(20)).answer)
        XCTAssertFalse(half.isOpen)
        XCTAssertNil(half.seal(text("too early")))
    }

    func testAChangedByteAnywhereEndsTheLine() throws {
        var (a, b) = try pair()
        let good = try XCTUnwrap(a.seal(text("pay attention")))
        for index in good.indices {
            var bytes = good, copy = b
            bytes[index] ^= 0x01
            let found = problem {
                let got = try copy.receive(bytes).frames
                XCTAssertEqual(got, [], "byte \(index)")
                // A longer length waits for more, and then doesn't open either.
                _ = try copy.receive(Data(count: Line.strangerBytes + 64))
            }
            XCTAssertNotNil(found, "byte \(index)")
        }
        XCTAssertEqual(try b.receive(good).frames, [text("pay attention")])
    }

    func testRepeatedLeftOutOrMovedFramesDontOpen() throws {
        var (a, b) = try pair()
        let one = try XCTUnwrap(a.seal(text("1"))), two = try XCTUnwrap(a.seal(text("2")))
        for bytes in [two, one + one, two + one] {
            var copy = b
            XCTAssertEqual(problem { _ = try copy.receive(bytes) }, .broken)
        }
        // Its own words sent back to it.
        XCTAssertEqual(problem { _ = try a.receive(one) }, .broken)
        XCTAssertEqual(try b.receive(one + two).frames.count, 2)
    }

    func testAStrangerCantMakeItKeepMuch() throws {
        var (a, b) = try pair()
        let long = try XCTUnwrap(a.seal(Frame(.asks, .line, Data(count: Line.strangerBytes + 1))))
        var stranger = b
        XCTAssertEqual(problem { _ = try stranger.receive(long.prefix(4)) }, .tooLong)
        b.isTrusted = true
        XCTAssertEqual(try b.receive(long).frames.first?.payload.count, Line.strangerBytes + 1)
        XCTAssertNil(a.seal(Frame(.asks, .line, Data(count: RemoteWire.maxLineBytes + 1))))
        let whole = try XCTUnwrap(a.seal(Frame(.asks, .line, Data(count: RemoteWire.maxLineBytes))))
        XCTAssertEqual(try b.receive(whole).frames.first?.payload.count, RemoteWire.maxLineBytes)
        XCTAssertEqual(problem { _ = try b.receive(Data([0xFF, 0xFF, 0xFF, 0xFF])) }, .tooLong)
    }

    /// "Welcome" and a long list right after it come in one piece.
    func testAFrameCanMakeTheLineTrustedForTheNext() throws {
        var (a, b) = try pair()
        let long = Frame(.asks, .line, Data(count: Line.strangerBytes * 2))
        _ = try b.take(XCTUnwrap(a.seal(text("welcome"))) + XCTUnwrap(a.seal(long)) + XCTUnwrap(a.seal(text("after"))))
        XCTAssertEqual(try b.next(), text("welcome"))
        b.isTrusted = true
        XCTAssertEqual(try b.next(), long)
        XCTAssertEqual(try b.next(), text("after"))
        XCTAssertNil(try b.next())
    }

    // MARK: Two uses of one line

    @MainActor private final class Wire: RemoteDirectSocket {
        var onData: ((Data) -> Void)?
        var onEnd: (() -> Void)?
        weak var other: Wire?
        var isClosed = false
        /// What is sent waits here until `flow()`.
        var held: [Data] = []
        func send(_ data: Data) { if !isClosed { held.append(data) } }
        func close() { isClosed = true }
        func flow() {
            let now = held
            held = []
            for data in now { other?.onData?(data) }
            if isClosed, let end = other?.onEnd { other?.onEnd = nil; end() }
        }
    }

    @MainActor private struct Pair {
        let wires = (Wire(), Wire())
        let dials: RemoteDirectLine, listens: RemoteDirectLine
        init() {
            wires.0.other = wires.1
            wires.1.other = wires.0
            dials = RemoteDirectLine(.dials, socket: wires.0)
            listens = RemoteDirectLine(.listens, socket: wires.1)
        }
        func flow() { for _ in 0..<4 { wires.0.flow(); wires.1.flow() } }
    }

    func testTwoUsesOfOneLineDontTouchEachOther() {
        MainActor.assumeIsolated {
            let pair = Pair()
            var opened = 0, atMini: [String] = [], atMac: [String] = [], answers: [String] = [], backs: [String] = []
            pair.dials.onOpen = { opened += 1 }
            pair.listens.onOpen = { opened += 1 }
            pair.dials.onTheirs = { if case .line(let data) = $0 { atMac.append(String(decoding: data, as: UTF8.self)) } else { atMac.append("end") } }
            pair.listens.onTheirs = { if case .line(let data) = $0 { atMini.append(String(decoding: data, as: UTF8.self)) } else { atMini.append("end") } }
            pair.dials.start()
            pair.listens.start()
            XCTAssertFalse(pair.dials.use { _ in }, "not before it is open")
            pair.flow()
            XCTAssertEqual(opened, 2)
            XCTAssertEqual(pair.dials.binding, pair.listens.binding)
            XCTAssertTrue(pair.dials.use { if case .line(let data) = $0 { answers.append(String(decoding: data, as: UTF8.self)) } else { answers.append("end") } })
            XCTAssertFalse(pair.dials.use { _ in }, "one use at a time")
            pair.dials.ask(Data("open yours".utf8))
            pair.flow()
            pair.listens.answer(Data("here".utf8))
            // The other way over the same line.
            XCTAssertTrue(pair.listens.use { if case .line(let data) = $0 { backs.append(String(decoding: data, as: UTF8.self)) } else { backs.append("end") } })
            pair.listens.ask(Data("and yours".utf8))
            pair.flow()
            pair.dials.answer(Data("mine".utf8))
            pair.flow()
            XCTAssertEqual([atMini, atMac, answers, backs], [["open yours"], ["and yours"], ["here"], ["mine"]])
            // One is over; the other goes on, and the first can begin again.
            pair.dials.endUse()
            XCTAssertTrue(pair.dials.isInUse)
            pair.listens.ask(Data("still there".utf8))
            pair.flow()
            XCTAssertEqual(atMini.last, "end")
            XCTAssertEqual(atMac.last, "still there")
            XCTAssertEqual(answers, ["here"], "whoever ended it isn't told")
            pair.dials.endAnswering()
            pair.flow()
            XCTAssertEqual(backs.last, "end")
            XCTAssertFalse(pair.listens.isInUse || pair.dials.isInUse)
            // What the other side still said to the use before isn't taken for an answer to this one.
            var late: [RemoteDirectLine.Said] = []
            XCTAssertTrue(pair.dials.use { _ in })
            pair.dials.ask(Data("one".utf8))
            pair.flow()
            pair.dials.endUse()
            pair.listens.answer(Data("late".utf8))
            XCTAssertTrue(pair.dials.use { late.append($0) })
            pair.dials.ask(Data("two".utf8))
            pair.flow()
            pair.listens.answer(Data("in time".utf8))
            pair.flow()
            XCTAssertEqual(late, [.line(Data("in time".utf8))])
            XCTAssertEqual(atMini.suffix(3), ["one", "end", "two"])
        }
    }

    func testTheEndOfTheLineEndsBothUsesOnce() {
        MainActor.assumeIsolated {
            for spoil in [false, true] {
                let pair = Pair()
                var ends: [RemoteDirectLine.End] = [], used = 0, answered = 0
                pair.dials.onEnd = { ends.append($0) }
                pair.dials.onTheirs = { if $0 == .end { answered += 1 } }
                pair.dials.start()
                pair.listens.start()
                pair.flow()
                XCTAssertTrue(pair.dials.use { if $0 == .end { used += 1 } })
                XCTAssertTrue(pair.listens.use { _ in })
                pair.listens.ask(Data("hi".utf8))
                pair.flow()
                if spoil { pair.wires.0.onData?(Data(count: 40)) } else { pair.listens.close(); pair.flow() }
                XCTAssertEqual(ends, [spoil ? .problem(.broken) : .closed])
                XCTAssertEqual([used, answered], [1, 1])
                XCTAssertFalse(pair.dials.isOpen)
                XCTAssertTrue(!spoil || pair.wires.0.isClosed)
                pair.dials.ask(Data("nobody".utf8))
                pair.dials.close()
                XCTAssertEqual(ends.count, 1)
            }
        }
    }

    func testWordsAreHeardBeforeAnyUse() {
        MainActor.assumeIsolated {
            let pair = Pair()
            var heard: [RemoteDirectWord] = []
            pair.listens.onWord = { [weak listens = pair.listens] word in
                if word == .areYou(sign: "a") { listens?.say(.itsMe(proof: "p")) } else { listens?.say(.me(nil)) }
            }
            pair.dials.onWord = { heard.append($0) }
            pair.dials.start()
            pair.listens.start()
            pair.flow()
            pair.dials.say(.areYou(sign: "a"))
            pair.dials.say(.whoAreYou)
            pair.flow()
            XCTAssertEqual(heard, [.itsMe(proof: "p"), .me(nil)])
        }
    }

    // MARK: Who is on the line

    private let mac = RemoteIdentity(), mini = RemoteIdentity()

    /// `binding`: of the line each side is on.
    private func meet(_ one: String?, _ two: String?) -> (code: String?, shown: String?) {
        var device = RemoteDeviceHandshake(identity: mac, name: "MacBook", knownHost: nil, binding: one)
        var host = RemoteHostHandshake(identity: mini, name: "Mac mini", binding: two)
        guard case .send(let challenge) = host.receive(device.hello), case .send(let proof) = device.receive(challenge),
              case .proved(_, _, _, let code) = host.receive(proof), case .showCode(let shown) = device.receive(.waiting(code: "")) else { return (nil, nil) }
        return (code, shown)
    }

    /// Someone in between passes every word on, over two lines of their own.
    func testSomeoneInBetweenCantPassTheHandshakeOn() throws {
        let line = try pair().dials.binding, other = try pair().dials.binding
        let same = meet(line, line)
        XCTAssertNotNil(same.code)
        XCTAssertEqual(same.code, same.shown)
        XCTAssertNil(meet(line, other).code)
        XCTAssertNil(meet(nil, line).code, "nor from an SSH connection")
        XCTAssertNil(meet(line, nil).code)
    }

    /// Or pretends to be each Mac to the other, with keys of their own: then the digits differ, which is what both people look at.
    func testSomeoneInBetweenShowsOtherDigits() throws {
        let between = RemoteIdentity(), left = try pair().dials.binding, right = try pair().dials.binding
        var device = RemoteDeviceHandshake(identity: mac, name: "MacBook", knownHost: nil, binding: left)
        var falseHost = RemoteHostHandshake(identity: between, name: "Mac mini", binding: left)
        var falseDevice = RemoteDeviceHandshake(identity: between, name: "MacBook", knownHost: nil, binding: right)
        var host = RemoteHostHandshake(identity: mini, name: "Mac mini", binding: right)
        guard case .send(let one) = falseHost.receive(device.hello), case .send = device.receive(one), case .showCode(let left) = device.receive(.waiting(code: "")),
              case .send(let two) = host.receive(falseDevice.hello), case .send(let proof) = falseDevice.receive(two),
              case .proved(_, _, _, let right) = host.receive(proof) else { return XCTFail("no handshake") }
        XCTAssertNotEqual(left, right, "one in a million aside")
    }

    // MARK: Finding each other

    func testWhatAMachineLooksLike() {
        func kind(_ model: String, _ product: String? = nil, battery: Bool = false) -> RemoteMachineKind { RemoteMachineKind(model: model, product: product, hasBattery: battery) }
        XCTAssertEqual(kind("Mac14,3", "Mac mini (2023)"), .macMini)
        XCTAssertEqual(kind("Mac14,3"), .mac)
        XCTAssertEqual(kind("Macmini9,1"), .macMini)
        XCTAssertEqual(kind("MacBookPro18,1", battery: true), .macBook)
        XCTAssertEqual(kind("Mac16,1", battery: true), .macBook)
        XCTAssertEqual(kind("Mac13,2", "Mac Studio (2022)"), .macStudio)
        XCTAssertEqual(kind("iMac21,1"), .iMac)
        XCTAssertEqual(kind("MacPro7,1"), .macPro)
        XCTAssertEqual(kind("VirtualMac2,1", "Apple Virtual Machine 1"), .mac)
        XCTAssertEqual(RemoteMachineKind(said: "toaster"), .mac)
        XCTAssertEqual(RemoteMachineKind(said: nil), .mac)
    }

    func testANetworkRecordIsReadWithCare() {
        let sign = RemoteDirect.sign(of: mac.id)
        XCTAssertTrue(RemoteDirect.isSign(sign))
        XCTAssertNotEqual(sign, RemoteDirect.sign(of: mini.id))
        let me = RemoteNearby(name: "Sam\u{2019}s MacBook", kind: "macBook", sign: sign)
        XCTAssertEqual(RemoteDirect.nearby(service: sign, record: RemoteDirect.record(of: me)), me)
        XCTAssertNil(RemoteDirect.nearby(service: sign, record: [:]), "its page isn't open")
        XCTAssertNil(RemoteDirect.nearby(service: "Printer", record: ["name": "x"]))
        XCTAssertEqual(RemoteDirect.nearby(service: sign, record: ["name": "a\u{202E}b\n", "kind": "?"])?.name, "ab")
        let long = RemoteNearby(name: String(repeating: "\u{1F600}", count: 60), kind: "mac", sign: sign)
        XCTAssertLessThanOrEqual(RemoteDirect.record(of: long)["name"]!.utf8.count, 200)
    }

    func testARouteFromAnotherMachineIsReadWithCare() {
        func cleaned(_ addresses: [String], _ port: UInt16 = 47_370) -> [String]? { RemoteDirectRoute(addresses: addresses, port: port).cleaned?.addresses }
        XCTAssertEqual(cleaned(["mini.local", "192.168.1.4", "mini.local", "mini.tail1234.ts.net"]), ["mini.local", "192.168.1.4", "mini.tail1234.ts.net"])
        XCTAssertNil(cleaned(["-oProxyCommand=x", "me@mini", "a b", ""]))
        XCTAssertNil(cleaned(["mini.local"], 22), "never one of the system's own ports")
        XCTAssertNil(cleaned(["mini.local"], 0))
        XCTAssertEqual(cleaned((0..<30).map { "10.0.0.\($0)" })?.count, RemoteDirect.maxAddresses)
    }

    func testAWordAnOlderOrNewerAereDoesntKnowIsSkipped() {
        XCTAssertNil(RemoteWire.read(RemoteDirectWord.self, from: Data(#"{"sing":{}}"#.utf8)))
        let word = RemoteDirectWord.me(RemoteNearby(name: "a", kind: "macMini", sign: "b"))
        XCTAssertEqual(RemoteWire.read(RemoteDirectWord.self, from: RemoteWire.line(word)), word)
        XCTAssertEqual(RemoteWire.read(RemoteDirectWord.self, from: RemoteWire.line(RemoteDirectWord.me(nil))), .me(nil))
        XCTAssertEqual(RemoteWire.read(RemoteDirectWord.self, from: RemoteWire.line(RemoteDirectWord.whoAreYou)), .whoAreYou)
    }
}
