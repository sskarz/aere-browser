import XCTest

@MainActor
final class FoundationSmokeUITests: AereUITestCase {
    func testMainWindowLaunchesUnderUITestingFlag() throws {
        app.launch()
        let mainWindow = app.windows["aere.mainWindow"]
        XCTAssertTrue(mainWindow.waitForExistence(timeout: 10.0))
    }
}
