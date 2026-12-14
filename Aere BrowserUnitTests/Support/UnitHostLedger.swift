@testable import Aere_Browser
import Foundation

/// Under XCTest every test host makes its own `/tmp/aere-uitest-<storage id>/` folder and `<bundle id>.uitest.<storage
/// id>` defaults suite (`AereLaunchOptions`), and with parallel testing a run has several hosts. `tools/unit.sh` sets
/// `TEST_RUNNER_AERE_UNIT_HOSTS_DIR` (xcodebuild hands it to the host as `AERE_UNIT_HOSTS_DIR`); each host records its
/// storage id there once, as an empty file named after it, so the script removes exactly this run's folders and empty
/// Preferences files afterwards and never another run's. Without the variable (a run from Xcode) nothing is written.
@MainActor
enum UnitHostLedger {
    private static var recorded = false

    static func recordOnce() {
        guard !recorded else { return }
        recorded = true
        guard let folder = ProcessInfo.processInfo.environment["AERE_UNIT_HOSTS_DIR"], folder.hasPrefix("/") else { return }
        let id = AereLaunchOptions.current.storageID
        guard AereLaunchOptions.isValidStorageID(id) else { return }
        let entry = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(id, isDirectory: false)
        FileManager.default.createFile(atPath: entry.path, contents: nil)
    }
}
