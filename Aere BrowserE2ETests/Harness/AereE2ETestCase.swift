@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

@MainActor
class AereE2ETestCase: XCTestCase {
    var fixtureServer: LocalHTTPFixtureServer!
    let driver = TestDriver()

    private var attachedWebViews: [WKWebView] = []
    private var activeSessionStorageRoot: URL?

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        attachedFailureEvidence = false

        // Consolidated feature classes run many more tests than the old ones did, so the class-level restart of
        // the Networking process (#242) alone could let one class exhaust its sandbox extensions (#780). Between
        // tests no session is live, exactly as between classes, so restart it here every so many tests too.
        Self.testsSinceNetworkRestart += 1
        if Self.testsSinceNetworkRestart >= Self.networkRestartInterval {
            // Sessions leave their data stores to a sweep (#781); sweep here too so a long class never holds
            // more than ~30 sessions' stores.
            Self.removeLeftoverDataStores()
            Self.restartNetworkProcess()
            Self.removeEmptyTestPreferenceFiles()
        }

        fixtureServer = LocalHTTPFixtureServer()
        try fixtureServer.start()
        _ = startSession()
    }

    /// Tests run since the WebKit Networking process this host is responsible for was last ended (#242, #780).
    static var testsSinceNetworkRestart = 0
    static let networkRestartInterval = 30

    override func tearDownWithError() throws {
        teardownSession(removeStorage: true)
        fixtureServer?.stop()
        fixtureServer = nil
        try super.tearDownWithError()
    }

    /// Before each test class: remove stores an earlier run left because a failing async test made XCTest exit
    /// the host before teardown (#107). Only ids this bundle id's test ledger lists, and only those whose test host
    /// has exited (another host of the same bundle id may still be using its stores, #180); never anything else.
    override class func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            let stale = TestDataStoreLedger.staleIDs(excluding: WebKitTabEngine.instantiatedDataStoreIDs)
            if !stale.isEmpty { AereAppController.shared.removeTestDataStores(Array(stale), timeout: 5) }
            // Keep ids still on disk or still owned by a running host.
            TestDataStoreLedger.compact()
            restartNetworkProcess()
        }
        removeEmptyTestPreferenceFiles()
    }

    /// WebKit's one Networking process lives for the whole run and consumes a sandbox extension for the folders
    /// of every data store it opens. Each test session makes new data stores, so after a few hundred tests the
    /// process runs out (`sandbox_extension_consume failed: 12`) and the next file it must create — a download —
    /// fails with "Cannot create file" (EPERM) in whichever test comes next (#242). Between classes no session
    /// is live, so the Networking process this host is responsible for is ended here and WebKit starts a fresh
    /// one on demand. (`-[WKWebsiteDataStore _terminateNetworkProcess]` on a new store does nothing: the store
    /// has no connection yet.)
    static func restartNetworkProcess() {
        testsSinceNetworkRestart = 0
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return }
        let responsible = unsafeBitCast(symbol, to: Responsible.self)
        let me = getpid()
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        for pid in pids.prefix(Int(max(0, count))) where pid > 1 && responsible(pid) == me {
            var name = [CChar](repeating: 0, count: 256)
            proc_name(pid, &name, UInt32(name.count))
            if String(cString: name).hasSuffix("WebKit.Networking") { kill(pid, SIGKILL) }
        }
    }

    /// Teardown empties each session's defaults suite and deletes its plist, but cfprefsd can write the emptied
    /// domain back afterwards, so empty `<prefix>.uitest.<uuid>.plist` files piled up in ~/Library/Preferences
    /// (#185). Remove only files of test suites (this build's prefix, plus the pre-split Release-id prefix), only
    /// when they hold an empty dictionary, and only when untouched for 2 minutes (another run may own a newer one).
    nonisolated static func removeEmptyTestPreferenceFiles(now: Date = Date()) {
        let fileManager = FileManager.default
        guard let library = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let folder = library.appendingPathComponent("Preferences", isDirectory: true)
        let prefixes = ["\(AereBuildIdentity.current.testNamePrefix).uitest.", "com.sanskarthapa.Aere-Browser.uitest."]
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasSuffix(".plist") && prefixes.contains(where: { name.hasPrefix($0) }) {
            let url = folder.appendingPathComponent(name, isDirectory: false)
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? Int, size <= 256,
                  let modified = attributes[.modificationDate] as? Date, now.timeIntervalSince(modified) > 120,
                  let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  plist.isEmpty else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    /// After each test class: retry any per-profile WebKit data stores a teardown couldn't remove yet (a web
    /// view was still going away), so the suite leaves nothing in ~/Library/WebKit.
    override class func tearDown() {
        MainActor.assumeIsolated { removeLeftoverDataStores() }
        super.tearDown()
    }

    /// Removes every data store this process opened that is still on disk (all belong to test profiles). Sessions
    /// don't wait for their own stores (#781) and a test that failed midway can leave a web view alive past its
    /// session's teardown, so this runs after each class and every `networkRestartInterval` tests.
    static func removeLeftoverDataStores() {
        let controller = AereAppController.shared
        let leftovers = WebKitTabEngine.instantiatedDataStoreIDs.filter { id in
            FileManager.default.fileExists(atPath: webKitDataStoreDirectory.appendingPathComponent(id.uuidString).path)
        }
        if !controller.pendingTestDataStoreRemovals.isEmpty || !leftovers.isEmpty {
            controller.removeTestDataStores(Array(leftovers), timeout: 5)
        }
        TestDataStoreLedger.compact()
    }

    /// Where WebKit keeps identifier-based data stores for this app (lesson #26): `~/Library/WebKit/<bundle id>/`,
    /// so the Dev test host (`com.sanskarthapa.Aere-Browser.dev[.slotN]`) never sees the Release app's stores.
    nonisolated static var webKitDataStoreDirectory: URL { TestDataStoreLedger.dataStoreDirectory }

    @discardableResult
    func startSession(
        arguments: [String] = [],
        environment: [String: String] = [:]
    ) -> NSWindow {
        teardownAttachedWebViews()

        var mergedArgs = ["--ui-testing", "--non-intrusive-testing"]
        mergedArgs.append(contentsOf: arguments)

        var mergedEnv = environment
        if mergedEnv["XCTestConfigurationFilePath"] == nil,
           let xctestConfig = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] {
            mergedEnv["XCTestConfigurationFilePath"] = xctestConfig
        }
        if mergedEnv["AERE_FIXTURE_BASE_URL"] == nil, let server = fixtureServer {
            mergedEnv["AERE_FIXTURE_BASE_URL"] = server.primaryBaseURL.absoluteString
        }
        if mergedEnv["AERE_FIXTURE_SECONDARY_URL"] == nil, let server = fixtureServer {
            mergedEnv["AERE_FIXTURE_SECONDARY_URL"] = server.secondaryBaseURL.absoluteString
        }
        if mergedEnv["AERE_SEARCH_URL_TEMPLATE"] == nil, let server = fixtureServer {
            // Searches from the Command Bar stay on loopback.
            mergedEnv["AERE_SEARCH_URL_TEMPLATE"] = server.primaryBaseURL.absoluteString + "/search?q=%s"
        }

        let window = AereAppController.shared.startTestSession(
            arguments: mergedArgs,
            environment: mergedEnv
        )
        let options = AereAppController.shared.launchOptions
        activeSessionStorageRoot = options.isolatedStorageRoot
        return window
    }

    /// Set (per class, in `setUp`) by the few tests that check WebKit data stores are gone right after a session
    /// ends. Everyone else leaves the stores to the class-level sweep (#781).
    static var waitsForDataStoreRemoval = false

    func teardownSession(removeStorage: Bool = false) {
        teardownAttachedWebViews()
        if removeStorage && !Self.waitsForDataStoreRemoval {
            endSessionLeavingDataStores()
        } else {
            AereAppController.shared.teardownTestSession(removeStorage: removeStorage)
        }
        if removeStorage {
            if let root = activeSessionStorageRoot,
               root.standardizedFileURL.path.hasPrefix("/tmp/aere-uitest-") {
                try? FileManager.default.removeItem(at: root)
            }
            activeSessionStorageRoot = nil
        }
    }

    /// Ends the session exactly as `teardownTestSession(removeStorage: true)` does (database closed, password
    /// store discarded, defaults suite emptied and its plist deleted, temp folder removed by the caller) EXCEPT
    /// that it doesn't wait for WebKit to release the session's per-profile data stores. WebKit refuses to delete
    /// a store while its web process is still going away, and the app's removal spun the run loop up to 3 s per
    /// session for it (#781). The stores stay listed in `WebKitTabEngine.instantiatedDataStoreIDs` and the test
    /// ledger, and the class `tearDown` sweep removes them all once their web processes are gone.
    private func endSessionLeavingDataStores() {
        let controller = AereAppController.shared
        let options = controller.launchOptions
        let suite = options.userDefaultsSuiteName
        let storageID = options.storageID
        let wasUITesting = options.isUITesting
        controller.teardownTestSession(removeStorage: false)
        guard wasUITesting else { return }
        InMemoryPasswordStore.discard(storageID: storageID)
        PasswordHealthKey.discard(storageID: storageID)
        if let suite {
            if let keys = CFPreferencesCopyKeyList(suite as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] {
                for key in keys {
                    CFPreferencesSetValue(key as CFString, nil, suite as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                }
                CFPreferencesSynchronize(suite as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            }
            if let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
                try? FileManager.default.removeItem(at: library.appendingPathComponent("Preferences/\(suite).plist"))
            }
        }
    }

    // MARK: Scenarios (consolidated tests)

    /// The old test (and lessons) the running part of a consolidated test came from. Every failure recorded while
    /// it is set is prefixed with it, so a merged test's failure still names the behaviour it guards (#782).
    nonisolated(unsafe) private(set) var currentScenario: String?

    /// Runs one part of a consolidated test, e.g. `try await scenario("Passwords: save prompt survives the
    /// post-submit navigation (#186)") { … }`. Nested calls join the names with " › ".
    func scenario(_ name: String, _ body: () async throws -> Void) async rethrows {
        let outer = currentScenario
        currentScenario = outer.map { "\($0) › \(name)" } ?? name
        defer { currentScenario = outer }
        try await body()
    }

    func scenario(_ name: String, _ body: () throws -> Void) rethrows {
        let outer = currentScenario
        currentScenario = outer.map { "\($0) › \(name)" } ?? name
        defer { currentScenario = outer }
        try body()
    }

    /// Set once the running test has attached its failure evidence, so it is captured once per test (at the first
    /// issue, while the windows still show what went wrong). Reset in `setUpWithError`.
    nonisolated(unsafe) private var attachedFailureEvidence = false

    nonisolated override func record(_ issue: XCTIssue) {
        var named = issue
        if let name = currentScenario {
            named.compactDescription = "[\(name)] \(issue.compactDescription)"
        }
        // Failure evidence (tools/e2e.sh exports it): a picture and view tree of each app window. Only on the main
        // thread, where every test here runs; an issue recorded elsewhere goes through untouched.
        if !attachedFailureEvidence, Thread.isMainThread {
            attachedFailureEvidence = true
            let testName = name
            let evidence = MainActor.assumeIsolated { FailureEvidence.capture(testName: testName) }
            for item in evidence {
                named.add(item.attachment)
            }
        }
        super.record(named)
    }

    @discardableResult
    func relaunchSession(
        storageID: UUID?,
        arguments: [String] = [],
        environment: [String: String] = [:]
    ) -> NSWindow {
        let preserveStorage = (storageID != nil && activeSessionStorageRoot?.lastPathComponent == "aere-uitest-\(storageID!.uuidString)")
        teardownSession(removeStorage: !preserveStorage)

        var relaunchArgs = arguments
        if let storageID {
            relaunchArgs.append("--ui-testing-storage-id=\(storageID.uuidString)")
        }
        return startSession(arguments: relaunchArgs, environment: environment)
    }

    func locateMainWindow(timeout: TimeInterval = 5.0) async throws -> NSWindow {
        let found = await driver.waitForCondition(timeout: timeout, description: "aere.mainWindow") {
            self.driver.mainWindow() != nil
        }
        XCTAssertTrue(found, "Expected aere.mainWindow to exist inside NSApp.windows")

        guard let window = driver.mainWindow() else {
            throw XCTSkip("Main window not found after wait")
        }

        window.orderBack(nil)
        if NSApp.isActive {
            NSApp.deactivate()
        }
        return window
    }

    func makeNonIntrusiveWebView(in window: NSWindow) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()

        let frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let webView = WKWebView(frame: frame, configuration: config)
        webView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(webView)
        attachedWebViews.append(webView)

        window.orderBack(nil)
        if NSApp.isActive {
            NSApp.deactivate()
        }
        return webView
    }

    func loadAndWait(_ url: URL, in webView: WKWebView, timeout: TimeInterval = 10.0) async throws {
        try await driver.loadAndWait(url, in: webView, timeout: timeout)
    }

    @discardableResult
    func evaluateJavaScript(_ script: String, in webView: WKWebView) async throws -> Any? {
        try await driver.evaluateJavaScript(script, in: webView)
    }

    func waitUntil(
        timeout: TimeInterval = 5.0,
        pollIntervalMilliseconds: UInt64 = 25,
        condition: @escaping () -> Bool
    ) async -> Bool {
        await driver.waitForCondition(
            timeout: timeout,
            description: "waitUntil",
            pollIntervalMilliseconds: pollIntervalMilliseconds,
            condition: condition
        )
    }

    private func teardownAttachedWebViews() {
        for webView in attachedWebViews {
            webView.stopLoading()
            webView.removeFromSuperview()
        }
        attachedWebViews.removeAll()
    }
}
