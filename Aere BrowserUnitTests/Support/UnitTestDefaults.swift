@testable import Aere_Browser
import Foundation

/// Unit tests never start a test session, so code that keeps something in `AereSettings.shared.defaults` (Connect's
/// keys, `AgentClientTokens`) writes to the suite of the test host's own launch: under XCTest that is already an
/// ephemeral `<bundle id>.uitest.<uuid>` suite (`AereLaunchOptions.isolatedUserDefaults`), never the app's real defaults.
/// A class that writes there removes its keys after each test (as its E2E class did) and the whole suite, with its
/// Preferences file, when the class ends.
@MainActor
enum UnitTestDefaults {
    /// Removes `keys` from the launch suite.
    static func remove(_ keys: [String]) {
        for key in keys { AereSettings.shared.defaults.removeObject(forKey: key) }
    }

    /// Removes the launch suite's persistent domain and its plist (cfprefsd may write an emptied domain back; the file
    /// is removed only when it belongs to a test suite of this host).
    static func removeLaunchSuite() {
        guard let suite = AereLaunchOptions.current.userDefaultsSuiteName, suite.contains(".uitest.") else { return }
        UserDefaults().removePersistentDomain(forName: suite)
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let plist = library.appendingPathComponent("Preferences/\(suite).plist", isDirectory: false)
        try? FileManager.default.removeItem(at: plist)
    }
}
