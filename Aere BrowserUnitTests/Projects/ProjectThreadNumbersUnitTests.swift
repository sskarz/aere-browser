@testable import Aere_Browser
import Foundation
import XCTest

/// (R2-2) A project's thread numbers are never given twice: deleting the newest thread and relaunching doesn't hand
/// its number to the next one. The mark goes with the project.
@MainActor
final class ProjectThreadNumbersUnitTests: AereUnitTestCase {
    func testADeletedThreadsNumberIsNotGivenAgainAfterARelaunch() {
        let project = UUID()
        defer {
            ProjectDeletion.forgetKeys(of: project)
            ProjectSpaces.forgetThreadCountersForTests()
        }
        XCTAssertEqual((0..<3).map { _ in ProjectSpaces.nextThreadNumber(in: project) }, [1, 2, 3])
        // t3 was deleted (no saved thread names 3 any more), then Aere relaunched.
        XCTAssertLessThan(ProjectChatStore.maxNumber(in: project), 3)
        ProjectSpaces.forgetThreadCountersForTests()
        XCTAssertEqual(ProjectSpaces.nextThreadNumber(in: project), 4)

        ProjectDeletion.forgetKeys(of: project)
        ProjectSpaces.forgetThreadCountersForTests()
        XCTAssertEqual(ProjectSpaces.nextThreadNumber(in: project), 1, "a deleted project's mark goes with it")
    }
}
