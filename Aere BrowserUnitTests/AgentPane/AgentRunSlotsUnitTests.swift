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
        addTeardownBlock { MainActor.assumeIsolated { AgentRunSlots.shared.resetForTests() } }
    }

    func testALoneTurnStartsWhileMemoryIsTightAndASecondWaitsForMemory() {
        let slots = AgentRunSlots.shared
        slots.chosenLimit = 3
        slots.setPressure(true)
        var started: [String] = []
        let first = AgentRunSlots.Ticket { started.append("first") }
        let second = AgentRunSlots.Ticket { started.append("second") }

        slots.enqueue(first)
        XCTAssertEqual(started, ["first"], "the only turn starts even while memory is tight")
        XCTAssertFalse(slots.isHeldByMemory, "nothing waits")

        slots.enqueue(second)
        XCTAssertEqual(started, ["first"], "no second turn while memory is tight")
        XCTAssertEqual(slots.position(of: second), 1)
        XCTAssertTrue(slots.isHeldByMemory, "the wait is for memory, not the limit")

        slots.setPressure(false)
        XCTAssertEqual(started, ["first", "second"], "it starts when memory eases")
        slots.finish(first)
        slots.finish(second)
        XCTAssertTrue(slots.running.isEmpty && slots.waiting.isEmpty)
    }

    func testTheNextTurnStartsUnderPressureOnceTheWorkingOneEnds() {
        let slots = AgentRunSlots.shared
        slots.chosenLimit = 3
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

    func testAFullLimitIsNotCalledMemory() {
        let slots = AgentRunSlots.shared
        slots.chosenLimit = 1
        let first = AgentRunSlots.Ticket {}
        let second = AgentRunSlots.Ticket {}
        slots.enqueue(first)
        slots.setPressure(true)
        slots.enqueue(second)
        XCTAssertFalse(slots.isHeldByMemory, "every slot is taken anyway: it waits for a free slot")
        slots.finish(first)
        slots.finish(second)
    }

    /// macOS can miss telling Aere that memory eased (it sends "normal" only to apps it warned since its last
    /// re-warning round). The kernel's level is read again: on each new message and while one waits for memory.
    func testAMissedNormalFromMacOSDoesNotLeaveMessagesWaitingForMemory() {
        let slots = AgentRunSlots.shared
        slots.chosenLimit = 3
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
        XCTAssertTrue(slots.isHeldByMemory)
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
        slots.chosenLimit = 3
        slots.kernelLevelOverride = { nil }
        slots.kernelReported(.warning)
        XCTAssertTrue(slots.isUnderPressure, "the flags count when the kernel's level can't be read")
        var started: [String] = []
        let first = AgentRunSlots.Ticket { started.append("first") }
        let second = AgentRunSlots.Ticket { started.append("second") }
        slots.enqueue(first)
        slots.enqueue(second)
        XCTAssertEqual(started, ["first"])
        XCTAssertTrue(slots.isHeldByMemory)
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
        XCTAssertEqual(slots.position(of: second), 1, "the second still waits for memory")
        XCTAssertFalse(slots.isRecheckingKernel)
        slots.finish(first)
        slots.finish(second)
    }
}
