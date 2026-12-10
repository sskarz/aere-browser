import Foundation
import XCTest

@MainActor
class AereUITestCase: XCTestCase {
    var fixtureServer: LocalHTTPFixtureServer!
    var app: XCUIApplication!
    private var storageID: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false

        fixtureServer = LocalHTTPFixtureServer()
        try fixtureServer.start()
        storageID = UUID().uuidString

        app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing",
            "--non-intrusive-testing",
            "--ui-testing-storage-id=\(storageID!)",
            "--reduce-motion",
        ]
        app.launchEnvironment["AERE_FIXTURE_BASE_URL"] = fixtureServer.primaryBaseURL.absoluteString
        app.launchEnvironment["AERE_FIXTURE_SECONDARY_URL"] = fixtureServer.secondaryBaseURL.absoluteString
    }

    override func tearDownWithError() throws {
        if let app, app.state != .notRunning {
            app.terminate()
        }
        app = nil
        fixtureServer?.stop()
        fixtureServer = nil
        try super.tearDownWithError()
    }
}
