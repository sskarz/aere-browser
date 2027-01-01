@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-31) Restoring a backup never brings back revoked project rules or an old permission mode.
@MainActor
final class BackupSettingsUnitTests: AereUnitTestCase {
    func testBackupLeavesStandingProjectRulesAndUsualPermissionModesAlone() throws {
        let excluded = [
            ProjectCoordinator.allowedKey,
            ProjectCoordinator.phoneScopedAllowedKey,
            AgentPanePermissionDefault.key,
            AgentPanePermissionDefault.usualKey(.claude),
            AgentPanePermissionDefault.usualKey(.codex),
        ]
        let kept = "aere.test.kept"
        let defaults = AereSettings.shared.defaults
        addTeardownBlock { MainActor.assumeIsolated { UnitTestDefaults.remove(excluded + [kept]) } }
        defaults.set(["project": ["edit"]], forKey: ProjectCoordinator.allowedKey)
        defaults.set(["project": [ProjectCoordinator.memoryRule]], forKey: ProjectCoordinator.phoneScopedAllowedKey)
        defaults.set("full-access", forKey: AgentPanePermissionDefault.usualKey(.claude))
        defaults.set("acceptEdits", forKey: AgentPanePermissionDefault.key)
        defaults.set(42.0, forKey: kept)
        for key in excluded { XCTAssertFalse(BackupCenter.isBackedUp(key), key) }
        XCTAssertTrue(BackupCenter.isBackedUp(kept))
        let data = try XCTUnwrap(BackupCenter.settingsPlist())
        let stored = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        for key in excluded { XCTAssertNil(stored[key], key) }
        XCTAssertEqual(stored[kept] as? Double, 42.0)
    }
}
