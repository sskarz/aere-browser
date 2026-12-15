@testable import Aere_Browser
import AppKit
import SQLite3
import XCTest

/// A second copy of the app really killed while it runs. The other relaunch tests end their session with the same saving a
/// normal quit does, so they can't notice something that is only saved on the way out.
@MainActor
final class ForceQuitE2ETests: AereE2ETestCase {
    /// Bug class: tabs, addresses or history lost when Aere is force quit, crashes or the Mac loses power.
    func testTabsSurviveAForceQuit() async throws {
        fixtureServer.registerRoute("/fq/first") { _ in
            .html("<!doctype html><title>FQ First</title><script>onload = () => setTimeout(() => location.href = '/fq/second', 50)</script>")
        }
        fixtureServer.registerRoute("/fq/second") { _ in .html("<!doctype html><title>FQ Second</title>") }
        fixtureServer.registerRoute("/fq/app") { _ in
            .html("""
            <!doctype html><title>FQ App</title>
            <script>onload = () => setTimeout(() => { history.pushState({}, '', '/fq/app/inbox'); document.title = 'FQ Inbox' }, 300)</script>
            """)
        }

        fixtureServer.registerRoute("/fq/app/inbox") { _ in .html("<!doctype html><title>FQ Inbox</title>") }

        // A normal session first: a Space with a pinned tab in a folder.
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID)
        let pinned = try await openTabAndWait(fixtureURL("/page-a")).id
        try browser.workspace.pin(pinned)
        let folder = try browser.newFolder(containing: pinned).id
        teardownSession(removeStorage: false)

        // The second copy opens two more tabs, and is killed once they are saved.
        let root = URL(fileURLWithPath: "/tmp/aere-uitest-\(storageID.uuidString)")
        let copy = try await launchCopy(storageID: storageID, opening: [fixtureURL("/fq/first"), fixtureURL("/fq/app")])
        let expected: Set = [fixtureURL("/fq/second").absoluteString, fixtureURL("/fq/app/inbox").absoluteString]
        let saved = await waitUntil(timeout: 20) { self.savedTodayAddresses(root).isSuperset(of: expected) }
        let kept = savedTodayAddresses(root)
        XCTAssertEqual(kill(copy, SIGKILL), 0)  // before the next check, which ends the test when it fails
        XCTAssertTrue(saved, "Saved without a quit: \(kept), expected \(expected)")
        let gone = await waitUntil(timeout: 5) { kill(copy, 0) != 0 }
        XCTAssertTrue(gone, "The second copy is gone")

        // From here on no page moves by itself: a back list can only be the saved one.
        for path in ["/fq/first", "/fq/app"] { fixtureServer.registerRoute(path) { _ in .html("<!doctype html><title>FQ Plain</title>") } }
        _ = relaunchSession(storageID: storageID)
        let workspace = try browser.workspace
        XCTAssertEqual(workspace.items[pinned]?.parentID, folder, "The pinned tab is in its folder")
        let today = workspace.items.values.filter { $0.section == .today && $0.kind == .tab }
        XCTAssertEqual(Set(today.compactMap { $0.url?.absoluteString }), expected, "Both tabs are back, where they were")
        for (item, address) in today.map({ ($0, $0.url) }) {
            try browser.selectTab(id: item.id)
            let tab = try XCTUnwrap(try browser.selectedTab)
            let loaded = await waitUntil(timeout: 10) { tab.isLoaded && !tab.state.isLoading && tab.state.url == address }
            XCTAssertTrue(loaded, "\(address?.path ?? "?") loads again")
            let canGoBack = await waitUntil(timeout: 5) { tab.state.canGoBack }
            XCTAssertTrue(canGoBack, "\(address?.path ?? "?") has its back list")
        }
        await assertTabsMatchWebKit()
    }

    /// Bug class: going back inside a web app isn't saved, so a crash brings back the view that was left. (Back marks the
    /// tab as loading for a moment, which a script's own move does not.)
    func testMovesWithinAPageAreSavedWithoutAQuit() async throws {
        fixtureServer.registerRoute("/fq/mail") { _ in .html("<!doctype html><title>FQ Mail</title>") }
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID)
        let root = URL(fileURLWithPath: "/tmp/aere-uitest-\(storageID.uuidString)")
        try browser.workspace.placeSaveDelay = 0.1  // it doubles with every move right after a save, as all of these are
        let tab = try await openTabAndWait(fixtureURL("/fq/mail"))
        func assertSaved(_ path: String, line: UInt = #line) async {
            let address = fixtureURL(path).absoluteString
            let saved = await waitUntil(timeout: 10) { self.savedTodayAddresses(root) == [address] }
            XCTAssertTrue(saved, "Saved \(savedTodayAddresses(root)), expected \(address)", line: line)
        }
        _ = try await evaluateJavaScript("history.pushState({}, '', '/fq/mail/message'); 0", in: webView(of: tab))
        await assertSaved("/fq/mail/message")
        tab.goBack()
        await assertSaved("/fq/mail")
        tab.goForward()
        await assertSaved("/fq/mail/message")
        tab.load(fixtureURL("/fq/mail/message#reply"))
        await assertSaved("/fq/mail/message#reply")
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    /// Starts another copy of this app on `storageID`, behind everything, and returns its process id.
    ///
    /// Through `open` with an environment of its own: one started by NSWorkspace inherits the test runner's variables, takes
    /// itself for a test host and opens no window.
    private func launchCopy(storageID: UUID, opening urls: [URL]) async throws -> pid_t {
        let storageFlag = "--ui-testing-storage-id=\(storageID.uuidString)"
        // Not `defer`: a failed assertion ends the test without running it. Only this copy has this storage id.
        addTeardownBlock { _ = try? await self.run("/usr/bin/pkill", ["-9", "-f", "--", storageFlag]) }
        _ = try run("/usr/bin/open", ["-n", "-g", "-a", Bundle.main.bundlePath] + urls.map(\.absoluteString)
            + ["--args", "--ui-testing", "--non-intrusive-testing", "--external-links-as-tabs", "--skip-onboarding", storageFlag])
        var found: pid_t?
        _ = await waitUntil(timeout: 10) {
            found = (try? self.run("/usr/bin/pgrep", ["-f", "--", storageFlag]))?.split(separator: "\n").compactMap { pid_t($0) }.first
            return found != nil
        }
        if found == nil { _ = try run("/usr/bin/pkill", ["-9", "-f", "--", storageFlag]) }
        let pid = try XCTUnwrap(found, "The second copy started")
        guard pid > 1, pid != getpid() else { throw CocoaError(.executableNotLoadable) }
        return pid
    }

    private func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private static let savedAddressesQuery = """
        SELECT url FROM sidebar_items WHERE section = 'today' AND kind = 'tab' AND instr(interaction_state, CAST(url AS BLOB)) > 0
        """

    /// The addresses of the Today tabs whose saved back/forward list has that address too (the two are written one after
    /// the other), in the session's database as another process sees them.
    private func savedTodayAddresses(_ root: URL) -> Set<String> {
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open_v2(root.appendingPathComponent("aere.sqlite").path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, Self.savedAddressesQuery, -1, &statement, nil) == SQLITE_OK
        else { return [] }
        var found: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) { found.insert(String(cString: text)) }
        }
        return found
    }
}
