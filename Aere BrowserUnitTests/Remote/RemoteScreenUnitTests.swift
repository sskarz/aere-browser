//
//  RemoteScreenUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Screen and terminal, 2026-12-29) How a Mac's screen travels: pictures cut anywhere arrive whole, nonsense ends nothing but the
//  stream, and on a slow line there are fewer and coarser pictures instead of late ones. Linked into phone/Kit's tests too.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class RemoteScreenUnitTests: XCTestCase {
    private func picture(_ size: Int, isWhole: Bool = false) -> RemotePicture {
        let slice = Data([isWhole ? 0x65 : 0x41]) + Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
        return RemotePicture(isWhole: isWhole, size: .init(1920, 1200), units: isWhole ? [Data([0x67, 1, 2]), Data([0x68, 3]), slice] : [slice])
    }

    /// Whether it is so before that time is over. Asked for what must not happen, it waits all of it.
    @MainActor private func happens(within seconds: TimeInterval, _ isSo: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() {
            guard Date() < end else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    func testPicturesArriveHoweverTheyWereCut() {
        let sent = [picture(40, isWhole: true), picture(1), picture(9_000), picture(3)]
        let line = sent.reduce(Data()) { $0 + $1.data }
        for step in [1, 3, 8, 9, 10, 4_096, line.count] {
            var reader = RemotePictureReader(), got: [RemotePicture] = [], rest = line[...]
            while !rest.isEmpty {
                got += reader.take(Data(rest.prefix(step)))
                rest = rest.dropFirst(step)
            }
            XCTAssertEqual(got, sent, "\(step)")
            XCTAssertFalse(reader.isBroken)
        }
        XCTAssertEqual(sent[0].parameters?.sequence, Data([0x67, 1, 2]))
        XCTAssertEqual(sent[0].parameters?.picture, Data([0x68, 3]))
        XCTAssertNil(sent[1].parameters)
        XCTAssertEqual(RemotePicture.units(of: sent[0].slices), [sent[0].units[2]], "the parameters go to the decoder by themselves")
    }

    func testNonsenseIsNoPicture() {
        let ends: [[UInt8]] = [
            [255, 255, 255, 255, 1, 0, 9, 0, 9],  // longer than any
            [0, 0, 0, 0, 1, 0, 9, 0, 9],  // nothing in it
            [0, 0, 0, 5, 1, 0, 0, 0, 9, 0, 0, 0, 1, 7],  // no width
            [0, 0, 0, 5, 1, 0, 9, 0, 9, 0, 0, 0, 9, 7],  // a unit longer than the picture
            [0, 0, 0, 5, 1, 0, 9, 0, 9, 0, 0, 0, 0, 7],  // an empty unit
            [0, 0, 0, 5, 1, 255, 255, 0, 9, 0, 0, 0, 1, 7],  // wider than any screen
        ]
        for bytes in ends {
            var reader = RemotePictureReader()
            XCTAssertEqual(reader.take(picture(4).data + Data(bytes)), [picture(4)])
            XCTAssertTrue(reader.isBroken, "\(bytes)")
            XCTAssertEqual(reader.take(picture(4).data), [])
        }
        // More units than any encoder makes: only work for this device.
        var reader = RemotePictureReader()
        XCTAssertEqual(reader.take(RemotePicture(isWhole: true, size: .init(9, 9), units: Array(repeating: Data([1]), count: 5_000)).data), [])
        XCTAssertTrue(reader.isBroken)
    }

    func testItFitsTheRoom() {
        XCTAssertEqual(RemoteScreenSize(2_880, 1_800).fitted(in: .init(1_170, 2_532)), .init(1_170, 732))
        XCTAssertEqual(RemoteScreenSize(1_280, 800).fitted(in: .init(5_000, 5_000)), .init(1_280, 800), "never blown up")
        XCTAssertEqual(RemoteScreenSize(-4, 0).fitted(in: .init(100, 100)), .init(2, 2))
        XCTAssertEqual(RemoteScreenSize(.max, .min).bounded, .init(5_120, 160))
    }

    /// A line that carries so many bits a second, one after the other, and takes so long each way.
    private struct Line {
        var bits: Double, way: TimeInterval
        var freeAt: TimeInterval = 0
        mutating func arrives(_ bytes: Int, at now: TimeInterval) -> TimeInterval {
            freeAt = max(now, freeAt) + Double(bytes) * 8 / bits
            return freeAt + way
        }
    }

    /// A screen that changes all the time, for `seconds`. The pictures there were in the second half, a second, and how late they were at worst.
    /// `most`: larger ones aren't needed, for somebody types. `shakes`: an answer comes up to so much later than it might.
    private func watch(bits: Double, way: TimeInterval, seconds: Double = 30, most: Int = .max, shakes: TimeInterval = 0) -> (perSecond: Double, late: TimeInterval, rate: Double) {
        var pace = RemoteScreenPace(pixels: 1_920 * 1_200), line = Line(bits: bits, way: way)
        var acks: [(at: TimeInterval, bytes: Int)] = [], dice = 7, underWay = 0, count = 0, late = 0.0, now = 0.0
        while now < seconds {
            while let first = acks.first, first.at <= now {
                acks.removeFirst()
                underWay -= first.bytes
                _ = pace.took(underWay: underWay, at: first.at)
            }
            if pace.mayGo {
                let bytes = min(most, max(400, Int(pace.rate / 8 / 60)))
                let there = line.arrives(bytes, at: now)
                pace.send(bytes, at: now)
                underWay += bytes
                dice = (dice * 1_103_515_245 + 12_345) & 0x7FFF_FFFF
                acks.append((max(acks.last?.at ?? 0, there + way + shakes * Double(dice % 1_000) / 1_000), bytes))
                if now > seconds / 2 { count += 1; late = max(late, there - now) }
            }
            now += 1.0 / 60
        }
        return (Double(count) / (seconds / 2), late, pace.rate)
    }

    func testAFastLineIsUsed() {
        let near = watch(bits: 300_000_000, way: 0.002)
        XCTAssertGreaterThan(near.perSecond, 55)
        XCTAssertLessThan(near.late, 0.02)
        XCTAssertGreaterThan(near.rate, 10_000_000)
        // Over the internet, to another country: as many pictures, only later.
        let far = watch(bits: 100_000_000, way: 0.045)
        XCTAssertGreaterThan(far.perSecond, 50)
        XCTAssertLessThan(far.late, 0.08)
    }

    /// Somebody types, on a Wi-Fi whose answers come now and then: that says nothing of how much it carries.
    func testSmallPicturesDontMakeItCoarse() {
        for (way, shakes) in [(0.0025, 0.008), (0.01, 0.02)] {
            for most in [600, 3_000] {
                XCTAssertGreaterThan(watch(bits: 50_000_000, way: way, most: most, shakes: shakes).rate, 5_000_000, "\(way) \(most)")
            }
        }
    }

    func testASlowLineIsNotFilledUp() {
        for (bits, way) in [(2_000_000.0, 0.03), (5_000_000, 0.02), (900_000, 0.06)] {
            let slow = watch(bits: bits, way: way)
            XCTAssertLessThan(slow.late, 0.35, "\(bits)")
            XCTAssertGreaterThan(slow.perSecond, 8, "\(bits)")
            XCTAssertLessThan(slow.rate, bits * 2.5, "\(bits)")
        }
    }

    func testTheLineComesBackAfterItWasSlow() {
        var pace = RemoteScreenPace(pixels: 1_920 * 1_200), now = 0.0
        func go(_ took: TimeInterval, times: Int) {
            for _ in 0..<times {
                pace.send(1_000, at: now)
                now += took
                _ = pace.took(underWay: 0, at: now)
            }
        }
        go(0.02, times: 50)
        let good = pace.rate
        go(0.6, times: 10)
        XCTAssertLessThan(pace.rate, good / 2)
        go(0.02, times: 600)
        XCTAssertGreaterThanOrEqual(pace.rate, good)
    }

    @MainActor func testWhatTheDeviceDoesWithIt() async {
        var toMac: [(Int, RemoteBytesMessage)] = [], toDevice: [(Int, RemoteBytesMessage)] = [], there: RemoteBytesEnd?
        let device = RemoteBytesDesk { toMac.append(($0, $1)) }, mac = RemoteBytesDesk { toDevice.append(($0, $1)) }
        mac.mayUse = { $0 == .screen }
        mac.onOpen = { end, _ in there = end; return nil }
        func run() {
            while !toMac.isEmpty || !toDevice.isEmpty {
                let (up, down) = (toMac, toDevice)
                (toMac, toDevice) = ([], [])
                for (stream, message) in up { mac.hearOpener(message, on: stream) }
                for (stream, message) in down { device.hear(message, on: stream) }
            }
        }
        let reader = RemoteScreenReader(patience: 0.05)
        var got: [RemotePicture] = [], lost: [Bool] = [], away: [RemoteScreenAway?] = [], words: [String] = [], displays: [RemoteDisplay] = [], took = 0
        reader.onPicture = { got.append($0) }
        reader.onLost = { lost.append($1) }
        reader.onAway = { away.append($0) }
        reader.onDisplays = { list, _ in displays = list }
        reader.take(up: device.open(.screen, RemoteScreenOpening(room: .init(800, 600))))
        run()
        there?.onWord = { words.append($0) }
        there?.onTook = { took += 1 }
        // One that builds on a picture it hasn't got isn't shown.
        there?.send(picture(5).data)
        there?.send(picture(6, isWhole: true).data)
        there?.send(picture(7).data)
        run()
        XCTAssertEqual(got, [picture(6, isWhole: true), picture(7)])
        XCTAssertEqual(took, 3)
        XCTAssertEqual(there?.underWay, 0)
        // It couldn't draw one: it says so once, and waits for a whole one.
        reader.again()
        reader.again()
        there?.send(picture(8).data)
        run()
        XCTAssertEqual(words.count, 1)
        XCTAssertEqual(got.count, 2)
        // It got lost there: it asks again, but not for each that comes.
        let asksTooOften = await happens(within: 0.12) { run(); return words.count > 4 }
        XCTAssertFalse(asksTooOften)
        XCTAssertTrue((2...4).contains(words.count), "\(words.count)")
        there?.send(picture(9, isWhole: true).data)
        run()
        XCTAssertEqual(got.count, 3)
        let asked = words.count
        let asksOn = await happens(within: 0.12) { run(); return words.count != asked }
        XCTAssertFalse(asksOn, "it has a whole one")
        let one = RemoteDisplay(id: 3, name: "Studio Display", size: .init(2_560, 1_440))
        there?.say(RemoteScreenWord.displays([one, one], shown: 3))
        there?.say(RemoteScreenWord.away(.locked))
        there?.say(RemoteScreenWord.away(nil))
        there?.say(RemoteScreenWord.stopped)
        run()
        XCTAssertEqual(displays, [one])
        XCTAssertEqual(away, [.locked, nil])
        XCTAssertEqual(lost, [true])
        XCTAssertEqual(there?.isOver, true, "it ends the stream by itself")
        XCTAssertFalse(reader.isOn)
    }

    @MainActor func testAPageFollowsIt() async {
        var toMac: [(Int, RemoteBytesMessage)] = [], toDevice: [(Int, RemoteBytesMessage)] = [], there: RemoteBytesEnd?, opened: [RemoteScreenOpening] = [], no: RemoteBytesProblem?
        let device = RemoteBytesDesk { toMac.append(($0, $1)) }, mac = RemoteBytesDesk { toDevice.append(($0, $1)) }
        mac.mayUse = { $0 == .screen }
        mac.onOpen = { end, what in
            guard no == nil else { return no }
            there = end
            RemoteWire.read(RemoteScreenOpening.self, from: Data(what.utf8)).map { opened.append($0) }
            return nil
        }
        func run() {
            while !toMac.isEmpty || !toDevice.isEmpty {
                let (up, down) = (toMac, toDevice)
                (toMac, toDevice) = ([], [])
                for (stream, message) in up { mac.hearOpener(message, on: stream) }
                for (stream, message) in down { device.hear(message, on: stream) }
            }
        }
        func wait(_ what: String, _ isSo: () -> Bool) async {
            let isSoNow = await happens(within: 2) { run(); return isSo() }
            XCTAssertTrue(isSoNow, what)
        }
        let sight = RemoteScreenSight(second: 0.02) { device.open(.screen, $0) }
        XCTAssertEqual(sight.state, .off)
        sight.look(room: .init(0, 0))
        XCTAssertEqual(sight.state, .off, "a page without a size asks for nothing")
        sight.look(room: .init(800, 600))
        run()
        XCTAssertEqual(sight.state, .coming)
        there?.send(picture(6, isWhole: true).data)
        run()
        XCTAssertEqual(sight.state, .live)
        there?.say(RemoteScreenWord.away(.locked))
        run()
        XCTAssertEqual(sight.state, .away(.locked))
        XCTAssertEqual(sight.says("Mac mini").text, "Mac mini is locked.")
        // Another display stays the one it wants when the line breaks.
        sight.show(7)
        mac.lineEnded()
        device.lineEnded()
        XCTAssertEqual(sight.state, .coming)
        await wait("it opens it again") { opened.count == 2 }
        XCTAssertEqual(opened.last, .init(room: .init(800, 600), display: 7))
        // Stopped there: only the person here opens it again.
        there?.say(RemoteScreenWord.stopped)
        run()
        XCTAssertEqual(sight.state, .stopped)
        sight.look(room: .init(800, 600))
        run()
        XCTAssertEqual(opened.count, 2)
        // Nor does the line, when it breaks and is back.
        sight.leave()
        XCTAssertEqual(sight.state, .off)
        sight.look(room: .init(800, 600))
        run()
        XCTAssertEqual(sight.state, .stopped)
        XCTAssertEqual(opened.count, 2)
        XCTAssertEqual(sight.says("mini").text, "It was stopped on mini.")
        no = .stopped
        sight.tryAgain()
        run()
        XCTAssertEqual(sight.state, .stopped)
        XCTAssertEqual(sight.says("mini").text, "It was just stopped on mini. Wait a moment.", "a press that changes nothing says why")
        // It didn't work there: it goes on trying, and says nothing of Stop.
        no = .refused
        sight.tryAgain()
        run()
        XCTAssertEqual(sight.state, .coming)
        no = .tooMany
        sight.tryAgain()
        run()
        XCTAssertEqual(sight.state, .full)
        no = nil
        sight.tryAgain()
        run()
        XCTAssertEqual(opened.count, 3)
        sight.leave()
        run()
        XCTAssertEqual(sight.state, .off)
        XCTAssertEqual(there?.isOver, true)
        let opensAgain = await happens(within: 0.06) { run(); return opened.count != 3 }
        XCTAssertFalse(opensAgain, "nothing is opened behind a page that is away")
    }
}
