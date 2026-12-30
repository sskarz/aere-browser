@testable import Aere_Browser
import XCTest

/// (2026-12-19, "Fix Claude Code stuck waiting for memory") While macOS reports memory pressure, chats take turns one at
/// a time: the only message still starts, a second waits for memory, and it starts once memory eases. Before, pressure
/// let nothing start, so on a Mac resting in "warning" even a lone chat said "waiting for memory" for good.
@MainActor
final class AgentRunSlotsUnitTests: AereUnitTestCase {
    override func setUp() async throws {
        try await super.setUp()
        AgentRunSlots.shared.resetForTests()
        AgentRunSlots.shared.kernelLevelOverride = { .normal }  // (whatever this Mac's memory is like)
        addTeardownBlock { MainActor.assumeIsolated { AgentRunSlots.shared.resetForTests() } }
    }

    func testALoneTurnStartsWhileMemoryIsTightAndASecondWaitsForMemory() {
        let slots = AgentRunSlots.shared
        slots.setPressure(true)
        var started: [String] = []
        let first = AgentRunSlots.Ticket { started.append("first") }
        let second = AgentRunSlots.Ticket { started.append("second") }

        slots.enqueue(first)
        XCTAssertEqual(started, ["first"], "the only turn starts even while memory is tight")
        XCTAssertTrue(slots.waiting.isEmpty)

        slots.enqueue(second)
        XCTAssertEqual(started, ["first"], "no second turn while memory is tight")
        XCTAssertEqual(slots.waiting.count, 1)

        slots.setPressure(false)
        XCTAssertEqual(started, ["first", "second"], "it starts when memory eases")
        slots.finish(first)
        slots.finish(second)
        XCTAssertTrue(slots.running.isEmpty && slots.waiting.isEmpty)
    }

    func testTheNextTurnStartsUnderPressureOnceTheWorkingOneEnds() {
        let slots = AgentRunSlots.shared
        var started: [String] = []
        let first = AgentRunSlots.Ticket { started.append("first") }
        let second = AgentRunSlots.Ticket { started.append("second") }
        slots.enqueue(first)
        slots.setPressure(true)
        slots.enqueue(second)
        XCTAssertEqual(started, ["first"])

        slots.finish(first)
        XCTAssertEqual(started, ["first", "second"], "one at a time, never none")
        slots.finish(second)
    }

    /// (2026-12-29) How many work at once is up to the person and the coordinators: without memory pressure nothing waits.
    func testAnyNumberOfTurnsWorkAtOnce() {
        let slots = AgentRunSlots.shared
        var started = 0
        let tickets = (0..<200).map { _ in AgentRunSlots.Ticket { started += 1 } }
        tickets.forEach(slots.enqueue)
        XCTAssertEqual(started, 200)
        XCTAssertEqual(slots.working, 200)

        // Memory gets tight: none of them is stopped, and one more waits until the last of them ends.
        slots.setPressure(true)
        XCTAssertEqual(slots.working, 200)
        let late = AgentRunSlots.Ticket { started += 1 }
        slots.enqueue(late)
        tickets.dropLast().forEach(slots.finish)
        XCTAssertEqual(started, 200)
        slots.finish(tickets[199])
        XCTAssertEqual(started, 201)
        slots.finish(late)
    }

    // MARK: Starts

    /// Counts the starts that got their go-ahead.
    private final class Starts {
        var places: [AgentRunSlots.StartPlace] = []
        var went: [Int] = []
        var calledOff: [Int] = []
        func ask(_ count: Int) {
            for _ in 0..<count {
                let place = AgentRunSlots.StartPlace(), number = places.count
                places.append(place)
                Task { @MainActor in
                    if await AgentRunSlots.shared.waitToStart(place) { self.went.append(number) } else { self.calledOff.append(number) }
                }
            }
        }
    }

    /// Forty threads started together: their programs load a few at a time, oldest first, and all of them run in the end.
    func testManyStartsGoAFewAtATimeAndAllOfThemGo() async {
        let slots = AgentRunSlots.shared, starts = Starts()
        starts.ask(40)
        _ = await waitUntil { slots.startLine.count == 36 && starts.went.count == 4 }
        XCTAssertEqual(starts.went.count, 4)
        // (The order is the line's: which of two tasks let go one after the other runs first is up to Swift.)
        let line = slots.starting + slots.startLine
        XCTAssertEqual(line.count, 40)
        for place in line {
            XCTAssertTrue(slots.starting.first === place)
            XCTAssertLessThanOrEqual(slots.starting.count, AgentRunSlots.startsAtOnce)
            slots.startEnded(place)
        }
        _ = await waitUntil { starts.went.count == 40 }
        XCTAssertEqual(starts.went.sorted(), Array(0..<40))
        XCTAssertTrue(slots.starting.isEmpty && slots.startLine.isEmpty)
    }

    /// Four that never end (each waits for the person, say) hold the fifth up for a moment only.
    func testASlowStartDoesNotHoldTheNextOnesUp() async {
        let slots = AgentRunSlots.shared, starts = Starts()
        AgentRunSlots.startPace = .milliseconds(50)
        starts.ask(9)
        let all = await waitUntil { starts.went.count == 9 }
        XCTAssertTrue(all, "\(starts.went)")
        starts.places.forEach(slots.startEnded)
    }

    /// While memory is tight a thread's program starts only when nothing works or waits, and one that is called off leaves the line.
    func testAStartWaitsWhileMemoryIsTightAndSomethingWorks() async {
        let slots = AgentRunSlots.shared, starts = Starts()
        let turn = AgentRunSlots.Ticket {}
        slots.enqueue(turn)
        slots.setPressure(true)
        starts.ask(3)
        _ = await waitUntil { slots.startLine.count == 3 }
        XCTAssertEqual(starts.went, [])
        XCTAssertTrue(starts.places.allSatisfy(slots.isHeldByMemory))

        slots.startEnded(starts.places[0])
        _ = await waitUntil { starts.calledOff == [0] }
        XCTAssertEqual(starts.calledOff, [0])

        slots.finish(turn)
        _ = await waitUntil { starts.went == [1] }
        XCTAssertEqual(starts.went, [1], "one at a time")
        XCTAssertFalse(slots.isHeldByMemory(starts.places[1]))

        slots.setPressure(false)
        _ = await waitUntil { starts.went == [1, 2] }
        XCTAssertEqual(starts.went, [1, 2], "memory eased")
        starts.places.forEach(slots.startEnded)
    }

    func testAStartThePersonWaitsForGoesAtOnce() async {
        let slots = AgentRunSlots.shared, starts = Starts()
        let turn = AgentRunSlots.Ticket {}
        slots.enqueue(turn)
        slots.setPressure(true)
        starts.ask(2)
        _ = await waitUntil { slots.startLine.count == 2 }
        slots.startNow(starts.places[1])
        _ = await waitUntil { starts.went == [1] }
        XCTAssertEqual(starts.went, [1])
        slots.startNow(starts.places[1])
        slots.startEnded(starts.places[1])
        XCTAssertEqual(slots.startLine.count, 1, "the other still waits")
        slots.finish(turn)
        _ = await waitUntil { starts.went == [1, 0] }
        XCTAssertEqual(starts.went, [1, 0])
        slots.startEnded(starts.places[0])
    }

    /// (2026-12-29, review) macOS warns its apps one by one: memory that is tight already counts though nobody told Aere yet.
    func testMemoryThatIsTightAlreadyIsNoticed() async {
        let slots = AgentRunSlots.shared, starts = Starts()
        var level: MemoryPressureLevel = .normal
        slots.kernelLevelOverride = { level }
        let turn = AgentRunSlots.Ticket {}
        slots.enqueue(turn)
        XCTAssertFalse(slots.isUnderPressure)
        level = .warning
        starts.ask(1)
        _ = await waitUntil { slots.startLine.count == 1 }
        XCTAssertTrue(slots.isUnderPressure)
        XCTAssertEqual(starts.went, [])
        slots.finish(turn)
        _ = await waitUntil { starts.went == [0] }
        XCTAssertEqual(starts.went, [0])
        slots.startEnded(starts.places[0])
    }

    /// The recheck of a "normal" that macOS never sent runs for a start that waits too.
    func testAStartThatWaitsForMemoryIsNotForgotten() async {
        let slots = AgentRunSlots.shared, starts = Starts()
        var level: MemoryPressureLevel = .warning
        slots.kernelLevelOverride = { level }
        slots.kernelReported()
        let turn = AgentRunSlots.Ticket {}
        slots.enqueue(turn)
        starts.ask(1)
        _ = await waitUntil { slots.startLine.count == 1 }
        XCTAssertTrue(slots.isRecheckingKernel)
        level = .normal
        slots.recheckKernel()
        _ = await waitUntil { starts.went == [0] }
        XCTAssertEqual(starts.went, [0])
        XCTAssertFalse(slots.isRecheckingKernel)
        slots.startEnded(starts.places[0])
        slots.finish(turn)
    }

    /// macOS can miss telling Aere that memory eased (it sends "normal" only to apps it warned since its last
    /// re-warning round). The kernel's level is read again: on each new message and while one waits for memory.
    func testAMissedNormalFromMacOSDoesNotLeaveMessagesWaitingForMemory() {
        let slots = AgentRunSlots.shared
        var level: MemoryPressureLevel = .warning
        slots.kernelLevelOverride = { level }
        slots.kernelReported()
        XCTAssertTrue(slots.isUnderPressure)

        // Memory eased but no "normal" came: the next message reads the kernel and starts with the others.
        level = .normal
        var started: [String] = []
        let first = AgentRunSlots.Ticket { started.append("first") }
        slots.enqueue(first)
        XCTAssertFalse(slots.isUnderPressure, "a new message reads the kernel's level again")
        let second = AgentRunSlots.Ticket { started.append("second") }
        slots.enqueue(second)
        XCTAssertEqual(started, ["first", "second"])

        // Tight again with one waiting; it eases with no "normal": the recheck starts it.
        level = .warning
        slots.kernelReported()
        let third = AgentRunSlots.Ticket { started.append("third") }
        slots.enqueue(third)
        XCTAssertEqual(started, ["first", "second"], "memory is tight and two already work")
        XCTAssertTrue(slots.isRecheckingKernel, "the kernel is read again while a message waits for memory")
        level = .normal
        slots.recheckKernel()
        XCTAssertEqual(started, ["first", "second", "third"], "the recheck saw memory ease")
        XCTAssertFalse(slots.isRecheckingKernel, "nothing ticks once nothing waits for memory")
        for ticket in [first, second, third] { slots.finish(ticket) }
    }

    /// (2026-12-20) When the kernel's level can't be read, macOS's flags still hold messages back, but no recheck ticks
    /// (it could never see memory ease); the next "normal" from macOS lets them start.
    func testNoRecheckTicksWhenTheKernelLevelCannotBeRead() {
        let slots = AgentRunSlots.shared
        slots.kernelLevelOverride = { nil }
        slots.kernelReported(.warning)
        XCTAssertTrue(slots.isUnderPressure, "the flags count when the kernel's level can't be read")
        var started: [String] = []
        let first = AgentRunSlots.Ticket { started.append("first") }
        let second = AgentRunSlots.Ticket { started.append("second") }
        slots.enqueue(first)
        slots.enqueue(second)
        XCTAssertEqual(started, ["first"])
        XCTAssertFalse(slots.isRecheckingKernel, "a recheck can't read the level either")
        slots.kernelReported(.normal)
        XCTAssertEqual(started, ["first", "second"], "macOS's \"normal\" ends the wait")
        slots.finish(first)
        slots.finish(second)
    }

    /// A test's own `setPressure(true)` is not undone by the kernel's real level.
    func testTheRecheckLeavesATestsPressureAlone() {
        let slots = AgentRunSlots.shared
        slots.kernelLevelOverride = { .normal }
        slots.setPressure(true)
        let first = AgentRunSlots.Ticket {}
        let second = AgentRunSlots.Ticket {}
        slots.enqueue(first)
        slots.enqueue(second)
        slots.recheckKernel()
        XCTAssertTrue(slots.isUnderPressure)
        XCTAssertEqual(slots.waiting.count, 1, "the second still waits for memory")
        XCTAssertFalse(slots.isRecheckingKernel)
        slots.finish(first)
        slots.finish(second)
    }
}
