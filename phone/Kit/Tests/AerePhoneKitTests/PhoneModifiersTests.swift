@testable import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneModifiersTests: XCTestCase {
    @MainActor func testATapHoldsForOneThing() async throws {
        let keys = PhoneModifiers()
        keys.down(.command, by: 1)
        keys.up(1)
        XCTAssertEqual(keys.held, .command)
        XCTAssertEqual(keys.stays, [])
        keys.wereUsed()
        XCTAssertEqual(keys.held, [])
        // A second tap lets it go again.
        keys.tap(.control)
        keys.down(.control, by: 1)
        XCTAssertEqual(keys.held, .control)
        keys.up(1)
        XCTAssertEqual(keys.held, [])
    }

    @MainActor func testUnderAFingerItStaysUntilThatLifts() async throws {
        let keys = PhoneModifiers()
        keys.down(.command, by: 1)
        keys.wereUsed()
        keys.wereUsed()
        XCTAssertEqual(keys.held, .command)
        XCTAssertEqual(keys.stays, .command)
        keys.up(1)
        XCTAssertEqual(keys.held, [])
        // Held by a tap before: a finger on it is still on.
        keys.tap(.shift)
        keys.down(.shift, by: 2)
        XCTAssertEqual(keys.held, .shift)
        keys.wereUsed()
        XCTAssertEqual(keys.held, .shift)
        keys.up(2)
        XCTAssertEqual(keys.held, [])
    }

    /// Fast typing: the right ⇧ comes down before the left one is up.
    @MainActor func testBothShifts() async throws {
        let keys = PhoneModifiers()
        keys.down(.shift, by: 1)
        keys.wereUsed()
        keys.down(.shift, by: 2)
        keys.up(1)
        XCTAssertEqual(keys.held, .shift)
        keys.wereUsed()
        keys.up(2)
        XCTAssertEqual(keys.held, [])
        keys.down(.shift, by: 1)
        keys.down(.shift, by: 2)
        keys.up(1)
        XCTAssertEqual(keys.held, .shift)
        keys.up(2)
        XCTAssertEqual(keys.held, .shift, "both tapped, and nothing done with them")
    }

    @MainActor func testAFingerThatIsTakenLeavesNothing() async throws {
        let keys = PhoneModifiers()
        keys.down([.command], by: 1)
        keys.up(1, isCancelled: true)
        XCTAssertEqual(keys.held, [])
        // Let go of by something else, and lifted after that.
        keys.down(.option, by: 1)
        keys.wereUsed()
        keys.reset()
        keys.up(1)
        XCTAssertEqual(keys.held, [])
    }
}
