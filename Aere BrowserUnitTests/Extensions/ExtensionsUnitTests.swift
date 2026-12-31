@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) Extension rules without an extension loaded: the update version comparator, notification routing, and
/// web-accessible-resource and match-pattern matching. From `ExtensionsE2ETests+StoresUpdates`, `+RealPathQA` and
/// `EngineSecurityAuditE2ETests`, whose tests with real extensions stay in the E2E tier.
@MainActor
final class ExtensionsUnitTests: AereUnitTestCase {
    /// Tests `ExtensionUpdater.isNewerVersion` comparator edge cases.
    func testVersionComparatorEdgeCases() throws {
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.2.10", than: "1.2.2"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.2.2", than: "1.2.10"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.0.0", than: "1.0"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.0", than: "1.0.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0", than: "1.0-beta"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.0-beta", than: "1.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0", than: "1.0.0-beta"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0-rc1", than: "1.0-beta2"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("", than: "1.0"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("", than: ""))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0", than: ""))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("abc", than: "1.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("1.0", than: "1.abc"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.abc", than: "1.0"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion("1.½", than: "1.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion(" 1.2 ", than: " 1.1\n"))
        XCTAssertFalse(ExtensionUpdater.isNewerVersion(" 1.0 ", than: "1.0"))
        XCTAssertTrue(ExtensionUpdater.isNewerVersion("99999999999999999999999999", than: "1.0"))
    }

    /// A clicked notification that belongs to an extension is consumed by the router even when the extension or
    /// notification is gone or the id is malformed; a website notification's `userInfo` is left for the website path.
    func testRealPathQA_NotificationRoutingConsumesExtensionClicksAndLeavesWebsiteOnes() throws {
        let extKey = SystemExtensionNotificationSink.extensionKey
        let idKey = SystemExtensionNotificationSink.notificationKey
        XCTAssertTrue(ExtensionNotificationRouting.activate(userInfo: [extKey: UUID().uuidString, idKey: "n1"]),
                      "An extension that no longer exists")
        XCTAssertTrue(ExtensionNotificationRouting.activate(userInfo: [extKey: "not-a-uuid", idKey: "n1"]),
                      "A malformed id is still an extension's notification: consumed, not handed to the website path")
        XCTAssertTrue(ExtensionNotificationRouting.activate(userInfo: [extKey: UUID().uuidString]),
                      "No notification id")
        XCTAssertFalse(ExtensionNotificationRouting.activate(userInfo: [:]))
        XCTAssertFalse(ExtensionNotificationRouting.activate(userInfo: ["origin": "https://example.com", "tab": UUID().uuidString]),
                       "A website notification's userInfo is the website path's")
        XCTAssertFalse(ExtensionNotificationRouting.activate(userInfo: [idKey: "n1"]), "Only the extension key marks one")
    }

    /// EX-3 / EN-6: a web page may only open an extension page the manifest lists as web-accessible for its site.
    func testExtensionPageWebAccessibleMatching() {
        XCTAssertTrue(ExtensionManager.resourceGlob("images/*", matches: "images/logo.png"))
        XCTAssertTrue(ExtensionManager.resourceGlob("/blocked.html", matches: "blocked.html"))
        XCTAssertFalse(ExtensionManager.resourceGlob("images/*", matches: "options.html"))
        XCTAssertFalse(ExtensionManager.resourceGlob("a.html", matches: "aXhtml"), "a dot is literal")
        let page = URL(string: "https://news.example.com/story")
        XCTAssertTrue(ExtensionManager.matchPattern("<all_urls>", matches: page))
        XCTAssertTrue(ExtensionManager.matchPattern("*://*.example.com/*", matches: page))
        XCTAssertTrue(ExtensionManager.matchPattern("https://news.example.com/*", matches: page))
        XCTAssertFalse(ExtensionManager.matchPattern("https://other.test/*", matches: page))
        XCTAssertFalse(ExtensionManager.matchPattern("*://*.example.com/*", matches: URL(string: "https://evilexample.com/")))
        XCTAssertFalse(ExtensionManager.matchPattern("*://*/*", matches: nil))
    }

    /// A check requested for profile B while profile A's check is running must run B's own check and return B's own
    /// result; concurrent requests for the same profile coalesce, and `checkAll` reuses an in-flight profile check.
    func testUpdaterChecksDifferentProfilesSeparatelyAndCoalescesSameProfile() async {
        var checkingTransitions: [Bool] = []
        var beginCount = 0
        var endCount = 0
        let coordinator = ExtensionUpdater.ProfileCheckCoordinator(
            onCheckingChanged: { checkingTransitions.append($0) },
            onBeginOperation: { beginCount += 1 },
            onEndOperation: { endCount += 1 }
        )

        let profileA = UUID()
        let profileB = UUID()
        var runsA = 0
        var runsB = 0
        var releaseA: CheckedContinuation<Void, Never>?
        var aStarted: CheckedContinuation<Void, Never>?
        let waitForAStart = Task { @MainActor in
            await withCheckedContinuation { aStarted = $0 }
        }

        let taskA1 = Task { @MainActor in
            await coordinator.check(profileID: profileA) {
                runsA += 1
                aStarted?.resume()
                aStarted = nil
                await withCheckedContinuation { releaseA = $0 }
                return .init(result: .init(checkedCount: 1, updatedCount: 0, failedCount: 1), firstError: "A failed")
            }
        }
        await waitForAStart.value
        XCTAssertTrue(coordinator.isChecking)

        // Same profile coalesces onto taskA1.
        let taskA2 = Task { @MainActor in
            await coordinator.check(profileID: profileA) {
                runsA += 1
                return .init(result: .init(checkedCount: 9, updatedCount: 9, failedCount: 0), firstError: nil)
            }
        }

        // `checkAll` reuses profile A's in-flight check and still runs profile B.
        let taskAll = Task { @MainActor in
            await coordinator.checkAll(profileIDs: [profileA, profileB]) { pid in
                if pid == profileA {
                    runsA += 1
                    return .init(result: .init(checkedCount: 9, updatedCount: 9, failedCount: 0), firstError: nil)
                }
                runsB += 1
                return .init(result: .init(checkedCount: 2, updatedCount: 1, failedCount: 0), firstError: nil)
            }
        }

        // Profile B requested while profile A is still suspended runs immediately and returns B's own result.
        let outcomeB = await coordinator.check(profileID: profileB) {
            runsB += 1
            return .init(result: .init(checkedCount: 2, updatedCount: 1, failedCount: 0), firstError: nil)
        }
        XCTAssertEqual(outcomeB, .init(result: .init(checkedCount: 2, updatedCount: 1, failedCount: 0), firstError: nil))
        XCTAssertEqual(runsB, 1, "Profile B ran its own check once even while profile A was in flight")
        XCTAssertTrue(coordinator.isChecking, "Still checking until profile A finishes")

        releaseA?.resume()
        releaseA = nil
        let (outcomeA1, outcomeA2, outcomeAll) = await (taskA1.value, taskA2.value, taskAll.value)
        XCTAssertEqual(runsA, 1, "Profile A's check ran once across concurrent same-profile and checkAll callers")
        XCTAssertEqual(runsB, 2, "After A finished, checkAll ran B because B's earlier check had already completed")
        XCTAssertEqual(outcomeA1, .init(result: .init(checkedCount: 1, updatedCount: 0, failedCount: 1), firstError: "A failed"))
        XCTAssertEqual(outcomeA2, outcomeA1)
        XCTAssertEqual(outcomeAll, .init(result: .init(checkedCount: 3, updatedCount: 1, failedCount: 1), firstError: "A failed"))
        XCTAssertFalse(coordinator.isChecking)
        XCTAssertEqual(beginCount, endCount)
        XCTAssertEqual(beginCount, 4)
        XCTAssertEqual(checkingTransitions.first, true)
        XCTAssertEqual(checkingTransitions.last, false)
    }

    /// `checkAll` must decrement `activeAllCheckCount`, record its combined outcome, and clear `isChecking` before
    /// firing its final `onEndOperation` callback (which posts `didChangeNotification` to refresh the Extensions card).
    func testCheckAllRecordsOutcomeAndClearsCheckingBeforeFinalEndOperation() async {
        struct Snapshot: Equatable {
            var isChecking: Bool
            var inFlightOperations: Int
            var recordedOutcome: ExtensionUpdater.ProfileCheckOutcome?
        }

        var beginCount = 0
        var endCount = 0
        var recorded: ExtensionUpdater.ProfileCheckOutcome?
        var endSnapshots: [Snapshot] = []
        var coordinator: ExtensionUpdater.ProfileCheckCoordinator!
        coordinator = ExtensionUpdater.ProfileCheckCoordinator(
            onBeginOperation: { beginCount += 1 },
            onEndOperation: {
                endCount += 1
                endSnapshots.append(Snapshot(
                    isChecking: coordinator.isChecking,
                    inFlightOperations: beginCount - endCount,
                    recordedOutcome: recorded
                ))
            }
        )

        let profileA = UUID()
        let profileB = UUID()
        let total = await coordinator.checkAll(profileIDs: [profileA, profileB], run: { pid in
            if pid == profileA {
                return .init(result: .init(checkedCount: 1, updatedCount: 1, failedCount: 0), firstError: nil)
            }
            return .init(result: .init(checkedCount: 2, updatedCount: 0, failedCount: 1), firstError: "B failed")
        }, onFinish: { outcome in
            recorded = outcome
        })

        let expected = ExtensionUpdater.ProfileCheckOutcome(
            result: .init(checkedCount: 3, updatedCount: 1, failedCount: 1),
            firstError: "B failed"
        )
        XCTAssertEqual(total, expected)
        XCTAssertEqual(beginCount, 3)
        XCTAssertEqual(endCount, 3)
        XCTAssertEqual(endSnapshots.last, Snapshot(isChecking: false, inFlightOperations: 0, recordedOutcome: expected),
                       "Final end notification must see isChecking == false, idle ops, and the combined outcome")

        // Empty profile list still emits a balanced begin/finish/end sequence so an open card never hangs.
        recorded = nil
        endSnapshots.removeAll()
        let emptyTotal = await coordinator.checkAll(profileIDs: [], run: { _ in
            XCTFail("No profiles to run")
            return .init()
        }, onFinish: { outcome in
            recorded = outcome
        })
        XCTAssertEqual(emptyTotal, .init())
        XCTAssertEqual(endSnapshots, [Snapshot(isChecking: false, inFlightOperations: 0, recordedOutcome: .init())])
    }

    /// A cancelled store install has no error of its own and must report `idle`, never a stale error from another install.
    func testStoreInstallStateDoesNotLeakErrorsOntoCancelledInstalls() {
        let installed = ExtensionManager.storeInstallState(installed: true, error: "Stale error")
        XCTAssertEqual(installed.state, "installed")
        XCTAssertNil(installed.message)

        let cancelled = ExtensionManager.storeInstallState(installed: false, error: nil)
        XCTAssertEqual(cancelled.state, "idle")
        XCTAssertNil(cancelled.message)

        let failed = ExtensionManager.storeInstallState(installed: false, error: "Download failed")
        XCTAssertEqual(failed.state, "failed")
        XCTAssertEqual(failed.message, "Download failed")
    }
}
