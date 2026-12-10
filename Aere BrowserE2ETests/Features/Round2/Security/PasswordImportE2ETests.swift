//
//  PasswordImportE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Security round 2026-12-10) Import passwords from a CSV export.
//
//  User story (written first; docs/features/security-2026-12-10.md section 4):
//   1. I exported my passwords from Safari (or Chrome, Edge, Brave, Firefox, 1Password, Bitwarden). In Aere I open
//      Passwords, press "Import…" and choose the file. A preview says how many are new, already saved, different from
//      what's saved, and skipped (and why). I press Import; the logins are there and fill on the site's login page.
//   2. Two of them differ from what I saved in Aere: each row asks Keep or Replace (Keep by default; Keep All / Replace
//      All). I replace one, keep the other.
//   3. Afterwards Aere offers to move the CSV (my passwords in plain text) to the Trash; it happens only when I press it.
//   4. A broken or hostile file (binary, huge, not an export, javascript: addresses, odd quoting) is refused with a
//      reason or its bad rows are skipped with reasons; nothing crashes and nothing half-imports.
//   5. In a private window Import is refused; in a second profile the logins go to that profile only.
//

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

@MainActor
final class PasswordImportE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        PasswordImport.resetForTests()
        PwnedPasswords.setBaseForTests(nil)
        try super.tearDownWithError()
    }

    // MARK: Helpers

    private func write(_ text: String, named name: String, in folder: URL, bom: Bool = false) throws -> URL {
        let url = folder.appending(path: name)
        var data = Data(text.utf8)
        if bom { data.insert(contentsOf: [0xEF, 0xBB, 0xBF], at: 0) }
        try data.write(to: url)
        return url
    }

    /// CSV field quoting (RFC 4180).
    private func q(_ field: String) -> String { "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    /// Passwords card → Import… → the file (through the Open panel hook) → the preview card.
    private func openImport(_ url: URL, in window: NSWindow, viaCard: Bool = true) async throws -> PasswordImportCard {
        PasswordImport.openPanelResponder = { url }
        if viaCard {
            _ = try await pwOpenPasswordsCard(in: window)
            try pwPress("aere.passwordsImportButton", in: window)
        } else {
            PasswordImport.perform(in: try browser)
        }
        _ = await waitUntil(timeout: 10) { self.driver.findView(identifier: "aere.passwordImportCard", in: window) != nil }
        return try XCTUnwrap(driver.findView(identifier: "aere.passwordImportCard", in: window) as? PasswordImportCard,
                             "The import preview card")
    }

    private func counts(_ card: PasswordImportCard) -> String { card.countsLabel.accessibilityValue() as? String ?? "" }

    /// Presses Import and waits for the result.
    private func pressImport(_ card: PasswordImportCard, in window: NSWindow) async throws -> PasswordImportResult {
        try pwPress("aere.passwordImportConfirm", in: window)
        let done = await waitUntil(timeout: 20) { card.result != nil }
        XCTAssertTrue(done, "The import finished")
        return try XCTUnwrap(card.result)
    }

    /// The notice shown instead of a preview (a refused file).
    private func refusal(for url: URL, in window: NSWindow) async throws -> String? {
        let manager = try pwManager
        let before = manager.events.count
        PasswordImport.openPanelResponder = { url }
        PasswordImport.perform(in: try browser)
        _ = await waitUntil(timeout: 10) { manager.events.dropFirst(before).contains { $0 == "import refused" || $0.hasPrefix("import planned") } }
        XCTAssertNil(driver.findView(identifier: "aere.passwordImportCard", in: window), "No preview for a refused file")
        return try browser.rootView.pageNotice.message
    }

    // MARK: 1. Every browser's export

    func testEachBrowsersExportPreviewsImportsAndTheLoginsFillOnTheSite() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        pwRegisterPages()
        let manager = try pwManager
        let folder = try pwTempFolder()
        let site = fixtureServer.primaryBaseURL.absoluteString // http://127.0.0.1:<port>
        let host = fixtureServer.primaryBaseURL.host()! + ":\(fixtureServer.primaryBaseURL.port!)"
        let files: [(name: String, text: String, user: String, password: String)] = [
            ("Safari Passwords.csv",
             "Title,URL,Username,Password,Notes,OTPAuth\n\(host) (safari),\(site)/pw/login,safari-user,Safari-Pass-1!,my note,\nshop,https://safari.example/login,s2,Safari-Pass-2!,,\n",
             "safari-user", "Safari-Pass-1!"),
            ("Chrome Passwords.csv",
             "name,url,username,password,note\r\n127.0.0.1,\(site)/pw/login,chrome-user,Chrome-Pass-1!,\r\nchrome.example,https://chrome.example/,c2,Chrome-Pass-2!,\r\n",
             "chrome-user", "Chrome-Pass-1!"),
            ("Microsoft Edge Passwords.csv",
             "name,url,username,password\n127.0.0.1,\(site)/pw/login,edge-user,Edge-Pass-1!\nedge.example,https://edge.example/,e2,Edge-Pass-2!\n",
             "edge-user", "Edge-Pass-1!"),
            ("Brave Passwords.csv",
             "name,url,username,password,note\n127.0.0.1,\(site)/,brave-user,Brave-Pass-1!,\nbrave.example,https://brave.example/a?b=c,b2,Brave-Pass-2!,\n",
             "brave-user", "Brave-Pass-1!"),
            ("logins.csv",
             "\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\",\"timeCreated\",\"timeLastUsed\",\"timePasswordChanged\"\n"
                + "\"\(site)\",\"firefox-user\",\"Firefox-Pass-1!\",,\"\(site)\",\"{1}\",\"1700000000000\",\"1700000000000\",\"1700000000000\"\n"
                + "\"https://firefox.example\",\"f2\",\"Firefox-Pass-2!\",,\"https://firefox.example\",\"{2}\",\"1\",\"1\",\"1\"\n",
             "firefox-user", "Firefox-Pass-1!"),
            ("1Password.csv",
             "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\nLocal,\(site)/pw/login,onepw-user,OnePw-Pass-1!,,false,false,,\nOne,https://one.example,o2,OnePw-Pass-2!,,true,false,work,\"multi\nline note\"\n",
             "onepw-user", "OnePw-Pass-1!"),
            ("bitwarden_export.csv",
             "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n"
                + ",,login,Local,,,0,\"\(site)/pw/login,https://other.example\",bitwarden-user,Bitwarden-Pass-1!,\n"
                + "Work,1,login,Bw,,,0,https://bitwarden.example,w2,Bitwarden-Pass-2!,\n"
                + ",,note,A secure note,secret text,,0,,,,\n",
             "bitwarden-user", "Bitwarden-Pass-1!"),
        ]
        for (index, file) in files.enumerated() {
            let url = try write(file.text, named: file.name, in: folder)
            let card = try await openImport(url, in: window, viaCard: index % 2 == 0)
            let skipped = file.name.hasPrefix("bitwarden") ? 1 : 0
            XCTAssertEqual(counts(card), "new=2,same=0,conflict=0,skipped=\(skipped)", file.name)
            if skipped > 0 { XCTAssertEqual(card.skippedLabel.stringValue, "Skipped: 1 not a login") }
            XCTAssertEqual(card.importButton.title, "Import 2")
            let result = try await pressImport(card, in: window)
            XCTAssertEqual(result, PasswordImportResult(added: 2, replaced: 0, kept: 0, failed: 0), file.name)
            XCTAssertTrue(card.statusLabel.stringValue.hasPrefix("Imported 2 passwords (2 new, 0 replaced)."))
            let stored = try await pwStored(file.user, origin: pwOrigin)
            XCTAssertEqual(stored, file.password, file.name)
            try pwPress("aere.passwordImportDone", in: window)
            XCTAssertNil(driver.findView(identifier: "aere.passwordImportCard", in: window))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "The CSV stays unless the user moves it")
        }
        XCTAssertEqual(PasswordImport.trashedFiles, [])
        let all = await manager.logins(profileID: try browser.currentSpace.profileID)
        XCTAssertEqual(all.count, 14)
        XCTAssertTrue(all.contains { $0.origin == "https://brave.example" && $0.username == "b2" }, "Paths and queries dropped")
        XCTAssertTrue(all.contains { $0.origin == "https://bitwarden.example" })
        XCTAssertFalse(all.contains { $0.origin == "https://other.example" }, "Bitwarden's first address counts")
        XCTAssertFalse(manager.events.contains { event in files.contains { event.contains($0.password) } }, "No value in the events")
        try pwAssertNoLeak(files.map(\.password), in: window)

        // The imported logins fill on the site's login page.
        let tab = try await openTabAndWait(fixtureURL("/pw/login"))
        _ = await waitForLoad(of: tab, title: "PW Login")
        try await pwFocus("#user", in: tab, window: window)
        _ = await waitUntil { (self.driver.findView(identifier: "aere.passwordSuggestions", in: window) as? PasswordSuggestionsCard) != nil }
        let suggestions = try XCTUnwrap(driver.findView(identifier: "aere.passwordSuggestions", in: window) as? PasswordSuggestionsCard)
        XCTAssertEqual(suggestions.rows.count, 6, "Seven imported logins for this site, six rows at most")
        let index = try XCTUnwrap(suggestions.rows.firstIndex { $0.login.username == "chrome-user" }, "chrome-user is offered")
        try await Task.sleep(for: .seconds(PasswordSuggestionsLayer.clickDelay + 0.15))
        window.layoutIfNeeded()
        driver.clickInWindow(at: windowCenter(of: suggestions.rows[index]), in: window)
        let filled = await waitUntilAsync { (try? await self.inputValue("#pass", in: tab)) == "Chrome-Pass-1!" }
        XCTAssertTrue(filled, "The imported password fills")
        let user = try await inputValue("#user", in: tab)
        XCTAssertEqual(user, "chrome-user")
    }

    // MARK: 2–3. Conflicts and the Trash

    func testConflictsAskKeepOrReplaceAndTheFileGoesToTheTrashOnlyWhenPressed() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let manager = try pwManager
        let folder = try pwTempFolder()
        try await pwSave("alice", "Alice-Same-1!", origin: "https://a.example")
        try await pwSave("bob", "Bob-Old-1!", origin: "https://b.example")
        try await pwSave("erin", "Erin-Old-1!", origin: "https://e.example")
        let url = try write("""
        name,url,username,password
        a,https://a.example/login,alice,Alice-Same-1!
        b,https://b.example/,bob,Bob-New-2!
        e,https://e.example,erin,Erin-New-2!
        c,https://c.example,carol,Carol-New-1!
        """, named: "Chrome Passwords.csv", in: folder)

        let card = try await openImport(url, in: window)
        XCTAssertEqual(counts(card), "new=1,same=1,conflict=2,skipped=0")
        XCTAssertEqual(card.importButton.title, "Import 3")
        XCTAssertEqual(card.conflictRows.map { $0.accessibilityValue() as? String }, ["keep", "keep"], "Keep by default")
        XCTAssertEqual(card.conflictRows.map(\.item.username), ["bob", "erin"])
        XCTAssertTrue(card.keepAllButton.isCircled)

        try pwPress("aere.passwordImportReplaceAll", in: window)
        XCTAssertEqual(card.conflictRows.map { $0.accessibilityValue() as? String }, ["replace", "replace"])
        XCTAssertTrue(card.replaceAllButton.isCircled)
        try pwPress("aere.passwordImportKeepAll", in: window)
        XCTAssertEqual(card.conflictRows.map { $0.accessibilityValue() as? String }, ["keep", "keep"])
        try pwPress("aere.passwordImportReplace.0", in: window)
        XCTAssertEqual(card.conflictRows.map { $0.accessibilityValue() as? String }, ["replace", "keep"])
        XCTAssertFalse(card.keepAllButton.isCircled)
        XCTAssertFalse(card.replaceAllButton.isCircled)
        saveSnapshot(window: window, "pw-import-conflicts-dark")

        // Import, pressed twice quickly: one import.
        let importsBefore = manager.events.filter { $0.hasPrefix("imported") }.count
        try pwPress("aere.passwordImportConfirm", in: window)
        card.importButton.performClick(nil)
        _ = await waitUntil(timeout: 10) { card.result != nil }
        try await quietPeriod()
        XCTAssertEqual(manager.events.filter { $0.hasPrefix("imported") }.count, importsBefore + 1, "One import")
        XCTAssertEqual(card.result, PasswordImportResult(added: 1, replaced: 1, kept: 1, failed: 0))
        XCTAssertTrue(card.statusLabel.stringValue.hasPrefix("Imported 2 passwords (1 new, 1 replaced). Kept 1 saved password."),
                      card.statusLabel.stringValue)
        let bob = try await pwStored("bob", origin: "https://b.example")
        let erin = try await pwStored("erin", origin: "https://e.example")
        let carol = try await pwStored("carol", origin: "https://c.example")
        let alice = try await pwStored("alice", origin: "https://a.example")
        XCTAssertEqual([bob, erin, carol, alice], ["Bob-New-2!", "Erin-Old-1!", "Carol-New-1!", "Alice-Same-1!"])
        // Choices can't change after the import.
        card.choose(card.conflictRows[1].item.id, replace: true)
        XCTAssertEqual(card.replacing.count, 1)

        // The Trash: offered, and only a press moves the file (a test hook: the real Trash is never touched).
        XCTAssertFalse(card.trashButton.isHidden)
        XCTAssertEqual(PasswordImport.trashedFiles, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        PasswordImport.trashResponder = { file in (try? FileManager.default.removeItem(at: file)) != nil }
        try pwPress("aere.passwordImportTrash", in: window)
        XCTAssertEqual(PasswordImport.trashedFiles, [url])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(card.statusLabel.stringValue, "Moved the CSV file to the Trash.")
        XCTAssertFalse(card.trashButton.isEnabled)
        card.trashButton.performClick(nil)
        XCTAssertEqual(PasswordImport.trashedFiles.count, 1, "Once")
        try pwPress("aere.passwordImportDone", in: window)
        XCTAssertNil(driver.findView(identifier: "aere.passwordImportCard", in: window))

        // The same file again (re-written): everything is already saved now.
        let again = try write("name,url,username,password\nb,https://b.example/,bob,Bob-New-2!\n", named: "again.csv", in: folder)
        let second = try await openImport(again, in: window)
        XCTAssertEqual(counts(second), "new=0,same=1,conflict=0,skipped=0")
        XCTAssertFalse(second.importButton.isEnabled)
        XCTAssertEqual(second.statusLabel.stringValue, "Nothing new to import.")
        try pwPress("aere.passwordImportCancel", in: window)
        XCTAssertNil(driver.findView(identifier: "aere.passwordImportCard", in: window))
        try pwAssertNoLeak(["Bob-New-2!", "Erin-New-2!", "Carol-New-1!", "Alice-Same-1!"], in: window)
    }

    // MARK: 4. Hostile files

    func testHostileFilesAreRefusedOrTheirBadRowsSkippedWithReasons() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let manager = try pwManager
        let folder = try pwTempFolder()
        let profileID = try browser.currentSpace.profileID

        // BOM, CRLF, quoted commas / line breaks / quotes, ragged rows, unknown columns, header case and spaces.
        let tricky = "pa,ss\"wo\r\nrd"
        let text = " URL ,User Name,PASSWORD,extra\r\n"
            + "https://quote.example,\(q("o\"brien")),\(q(tricky)),x\r\n"
            + "https://ragged.example,ragged\r\n"           // no password column at all: skipped
            + "\r\n"                                        // blank line
            + "quote.example:8443/login,port,Port-Pass-1!\r\n"
            + "javascript:alert(document.cookie),js,Js-Pass-1!\r\n"
            + "\(q("data:text/html,<script>alert(1)</script>")),data,Data-Pass-1!\r\n"
            + "file:///etc/passwd,file,File-Pass-1!\r\n"
            + "android://hash@com.example.app/,app,App-Pass-1!\r\n"
            + "http://plain.example,plain,Plain-Pass-1!\r\n"
            + "https://,nohost,NoHost-Pass-1!\r\n"
            + "https://evil.example\\@good.example/login,slash,Slash-Pass-1!\r\n"   // (#1296) backslash: not readable
            + "https://someone@cred.example/,userinfo,Userinfo-Pass-1!\r\n"         // (#1296) user name in the address
            + "https://empty.example,empty,\r\n"
            + "https://quote.example,\(q("o\"brien")),Again-1!\r\n"  // repeated in the file
            + "https://\(String(repeating: "a", count: 10)).example,\(String(repeating: "u", count: 600)),Long-1!\r\n"
        var url = try write(text, named: "tricky.csv", in: folder, bom: true)
        var card = try await openImport(url, in: window)
        XCTAssertEqual(counts(card), "new=2,same=0,conflict=0,skipped=12")
        XCTAssertEqual(card.skippedLabel.stringValue,
                       "Skipped: 3 address not readable, 4 not a website address, 1 plain http site, 2 no password, 1 too long, 1 repeated in the file")
        _ = try await pressImport(card, in: window)
        let trickyStored = try await pwStored("o\"brien", origin: "https://quote.example")
        XCTAssertEqual(trickyStored, tricky, "Quoted commas, quotes and a CRLF inside the password survive exactly")
        let portStored = try await pwStored("port", origin: "https://quote.example:8443")
        XCTAssertEqual(portStored, "Port-Pass-1!", "A bare host:port reads as https")
        try pwPress("aere.passwordImportDone", in: window)

        // Refused files: a notice, no preview, nothing imported.
        let loginCount = await manager.logins(profileID: profileID).count
        var random = Data((0..<4096).map { _ in UInt8.random(in: 0...255) })
        random[10] = 0
        url = folder.appending(path: "binary.csv")
        try random.write(to: url)
        var notice = try await refusal(for: url, in: window)
        XCTAssertEqual(notice, "That file isn't a text (CSV) file.")

        url = folder.appending(path: "latin1.csv")
        try Data("url,username,password\nhttps://x.example,j\u{E9}r\u{F4}me,P\u{E4}ss-1!\n".data(using: .isoLatin1)!).write(to: url)
        notice = try await refusal(for: url, in: window)
        XCTAssertEqual(notice, "That file isn't a text (CSV) file.")

        url = folder.appending(path: "huge.csv")
        FileManager.default.createFile(atPath: url.path, contents: Data("url,username,password\n".utf8))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 50 * 1024 * 1024)
        try handle.close()
        notice = try await refusal(for: url, in: window)
        XCTAssertTrue(notice?.hasPrefix("That file is too large to be a passwords export") == true, notice ?? "")

        url = try write("Name,Phone\nAda,123\n", named: "contacts.csv", in: folder)
        notice = try await refusal(for: url, in: window)
        XCTAssertEqual(notice, PasswordCSVError.notPasswordExport.message)

        url = try write("", named: "empty.csv", in: folder)
        notice = try await refusal(for: url, in: window)
        XCTAssertEqual(notice, "That file is empty.")

        notice = try await refusal(for: folder, in: window)
        XCTAssertEqual(notice, "That isn't a file Aere can import.")

        notice = try await refusal(for: folder.appending(path: "missing.csv"), in: window)
        XCTAssertEqual(notice, "Aere couldn't read that file.")

        var tooMany = "url,username,password\n"
        tooMany.reserveCapacity(2_000_000)
        for n in 0...PasswordCSV.maxRows { tooMany += "https://many.example,u\(n),P-\(n)!\n" }
        url = try write(tooMany, named: "too-many.csv", in: folder)
        notice = try await refusal(for: url, in: window)
        XCTAssertEqual(notice, PasswordCSVError.tooManyRows.message)
        let unchanged = await manager.logins(profileID: profileID).count
        XCTAssertEqual(unchanged, loginCount, "Refused files import nothing")

        // UTF-16 with a BOM (some Windows tools) is read.
        url = folder.appending(path: "utf16.csv")
        try "url,username,password\r\nhttps://utf16.example,w\u{FC}rfel,Utf16-Pass-1!\r\n".data(using: .utf16)!.write(to: url)
        card = try await openImport(url, in: window, viaCard: false)
        XCTAssertEqual(counts(card), "new=1,same=0,conflict=0,skipped=0")
        try pwPress("aere.passwordImportCancel", in: window)

        // 10,000 rows: previewed and imported in reasonable time.
        var big = "name,url,username,password\n"
        for n in 0..<10_000 { big += "s\(n),https://site\(n % 500).example/login,user\(n),Big-Pass-\(n)!x\n" }
        url = try write(big, named: "big.csv", in: folder)
        let started = Date()
        card = try await openImport(url, in: window, viaCard: false)
        let previewSeconds = Date().timeIntervalSince(started)
        XCTAssertEqual(counts(card), "new=10000,same=0,conflict=0,skipped=0")
        let importStart = Date()
        let result = try await pressImport(card, in: window)
        let importSeconds = Date().timeIntervalSince(importStart)
        XCTAssertEqual(result.added, 10_000)
        print("PW-IMPORT-METRIC rows=10000 preview=\(String(format: "%.2f", previewSeconds))s import=\(String(format: "%.2f", importSeconds))s")
        XCTAssertLessThan(previewSeconds, 10)
        XCTAssertLessThan(importSeconds, 20)
        let stored = try await pwStored("user9999", origin: "https://site499.example")
        XCTAssertEqual(stored, "Big-Pass-9999!x")
        XCTAssertFalse(manager.events.contains { $0.contains("Big-Pass") || $0.contains("Port-Pass") })
    }

    // MARK: 5. Incognito, profiles, the File menu entry

    func testImportIsRefusedInIncognitoAndGoesToTheProfileInFront() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let manager = try pwManager
        let folder = try pwTempFolder()
        let personal = try browser.currentSpace.profileID
        let url = try write("url,username,password\nhttps://work.example,worker,Work-Pass-1!\n", named: "work.csv", in: folder)

        // Incognito: refused before any panel.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        var asked = 0
        PasswordImport.openPanelResponder = { asked += 1; return url }
        PasswordImport.perform(in: incognito)
        XCTAssertEqual(asked, 0, "No Open panel in a private window")
        XCTAssertEqual(PasswordImport.refusedRequests, 1)
        XCTAssertEqual(incognito.rootView.pageNotice.message, "Passwords can't be imported in a private window.")
        XCTAssertNil(driver.findView(identifier: "aere.passwordImportCard", in: try XCTUnwrap(incognito.window)))
        incognito.window?.close()

        // A cancelled Open panel does nothing.
        PasswordImport.openPanelResponder = { nil }
        PasswordImport.perform(in: try browser)
        try await quietPeriod()
        XCTAssertNil(driver.findView(identifier: "aere.passwordImportCard", in: window))

        // The File ▸ Import entry point in the Work profile's Space: the logins go to Work only.
        let (work, space) = try makeWorkSpace(in: try browser)
        try browser.switchToSpace(space.id)
        let card = try await openImport(url, in: window, viaCard: false)
        XCTAssertEqual(counts(card), "new=1,same=0,conflict=0,skipped=0")
        _ = try await pressImport(card, in: window)
        let inWork = try await pwStored("worker", origin: "https://work.example", profileID: work.id)
        XCTAssertEqual(inWork, "Work-Pass-1!")
        let inPersonal = await manager.logins(profileID: personal)
        XCTAssertEqual(inPersonal, [], "Nothing reached the other profile")
        try pwPress("aere.passwordImportDone", in: window)

        // The Passwords card open in Work lists it at once (it follows imports).
        let passwords = try await pwOpenPasswordsCard(in: window)
        XCTAssertEqual(passwords.shownLogins.map(\.username), ["worker"])
    }
}
