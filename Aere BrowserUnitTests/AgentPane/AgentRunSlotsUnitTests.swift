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
}
