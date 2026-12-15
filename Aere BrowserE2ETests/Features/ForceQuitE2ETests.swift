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
        XCTAssertTrue(saved, "Saved without a quit: \(savedTodayAddresses(root)), expected \(expected)")
        XCTAssertEqual(kill(copy, SIGKILL), 0)
        let gone = await waitUntil(timeout: 5) { kill(copy, 0) != 0 }
        XCTAssertTrue(gone, "The second copy is gone")

        _ = relaunchSession(storageID: storageID)
        let workspace = try browser.workspace
        XCTAssertEqual(workspace.items[pinned]?.parentID, folder, "The pinned tab is in its folder")
        let today = workspace.items.values.filter { $0.section == .today && $0.kind == .tab }
        XCTAssertEqual(Set(today.compactMap { $0.url?.absoluteString }), expected, "Both tabs are back, where they were")
        let second = try XCTUnwrap(today.first { $0.url?.path == "/fq/second" })
        try browser.selectTab(id: second.id)
        let tab = try XCTUnwrap(try browser.selectedTab)
        let loaded = await waitForLoad(of: tab, title: "FQ Second")
        XCTAssertTrue(loaded, "The page loads again")
        XCTAssertTrue(tab.state.canGoBack, "With its back list")
        await assertTabsMatchWebKit()
    }

    /// Starts another copy of this app on `storageID`, behind everything, and returns its process id.
    ///
    /// Through `open` with an environment of its own: one started by NSWorkspace inherits the test runner's variables, takes
    /// itself for a test host and opens no window.
    private func launchCopy(storageID: UUID, opening urls: [URL]) async throws -> pid_t {
        let storageFlag = "--ui-testing-storage-id=\(storageID.uuidString)"
        _ = try run("/usr/bin/open", ["-n", "-g", "-a", Bundle.main.bundlePath] + urls.map(\.absoluteString)
            + ["--args", "--ui-testing", "--non-intrusive-testing", "--external-links-as-tabs", "--skip-onboarding", storageFlag])
        var found: pid_t?
        _ = await waitUntil(timeout: 10) {
            found = (try? self.run("/usr/bin/pgrep", ["-f", "--", storageFlag]))?.split(separator: "\n").compactMap { pid_t($0) }.first
            return found != nil
        }
        let pid = try XCTUnwrap(found, "The second copy started")
        guard pid > 1, pid != getpid() else { throw CocoaError(.executableNotLoadable) }
        // Not `defer`: a failed assertion ends the test without running it.
        let copy = NSRunningApplication(processIdentifier: pid)
        addTeardownBlock { if let copy, !copy.isTerminated { copy.forceTerminate() } }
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

    /// The addresses of the Today tabs in the session's database, as another process sees them.
    private func savedTodayAddresses(_ root: URL) -> Set<String> {
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open_v2(root.appendingPathComponent("aere.sqlite").path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT url FROM sidebar_items WHERE section = 'today' AND kind = 'tab'", -1, &statement, nil) == SQLITE_OK
        else { return [] }
        var found: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) { found.insert(String(cString: text)) }
        }
        return found
    }
}
