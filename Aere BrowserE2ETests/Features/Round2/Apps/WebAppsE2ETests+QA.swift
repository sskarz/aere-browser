@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Apps 2026-12-10, QA) Adversarial user for web apps: a fast user (name typed and Add pressed twice before the
/// site was read), names and files raced against each other, links and pop-ups that leave the scope, windows open
/// while their app or profile goes, a launcher deleted by hand, an Easel in front.
extension WebAppsE2ETests {
    private func launchers() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: launcherRoot, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "app" }
    }

    /// An app of the fixture site with its own start address (same scope), made straight through the center.
    private func makeSiteApp(_ name: String, start: String, from draft: WebAppDraft, open: Bool = false) throws -> WebAppRecord {
        var copy = draft
        copy.startURL = fixtureURL(start)
        return try XCTUnwrap(center.create(from: copy, name: name, open: open))
    }

    /// The user types a name and presses Add twice before the site has been read: one app, with what the site says.
    func testQAFastAddPressedTwiceMakesOneAppAndWaitsForTheSite() async throws {
        let window = relaunchSession(storageID: nil)
        registerSite()
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/wa/app/index.html"))
        let profile = browser.currentSpace.profileID

        try await scenario("name typed, Add pressed twice at once: one app, made after the manifest was read") {
            try runCommand("add to dock", in: browser)
            let shown = await waitUntil { self.card(in: window) != nil }
            XCTAssertTrue(shown)
            let field = try textField("aere.webAppCard.name", in: window)
            driver.typeText("Quick Mail", into: field)
            press("aere.webAppCard.add", in: window)
            press("aere.webAppCard.add", in: window)
            let made = await waitUntil(timeout: 10) { !self.center.apps(of: profile).isEmpty && self.card(in: window) == nil }
            XCTAssertTrue(made)
            await center.waitUntilIdle()
            let apps = center.apps(of: profile)
            XCTAssertEqual(apps.count, 1, "One press, one app")
            XCTAssertEqual(apps.first?.name, "Quick Mail")
            XCTAssertEqual(apps.first?.themeColor, "#1f6feb", "The manifest had been read when the app was made")
            XCTAssertEqual(apps.first?.scope.path(percentEncoded: false), "/wa/app/")
            XCTAssertEqual(launchers().count, 1)
            let rows = await browser.workspace.store?.webApps() ?? []
            XCTAssertEqual(rows.count, 1)
        }

        try await scenario("Add to Dock again on the same site opens the app; no second app, no second launcher") {
            try runCommand("add to dock", in: browser)
            let shown = await waitUntil { self.card(in: window) != nil }
            XCTAssertTrue(shown)
            let ready = await waitUntil(timeout: 10) { self.card(in: window)?.isReady == true }
            XCTAssertTrue(ready)
            press("aere.webAppCard.add", in: window)
            let gone = await waitUntil { self.card(in: window) == nil }
            XCTAssertTrue(gone)
            await center.waitUntilIdle()
            XCTAssertEqual(center.apps(of: profile).count, 1)
            XCTAssertEqual(launchers().count, 1)
            XCTAssertNotNil(center.window(of: try XCTUnwrap(center.apps(of: profile).first).id))
        }

        try await scenario("an icon the user picked survives a late discovery; an initial follows the final name") {
            try runCommand("add to dock", in: browser)
            _ = await waitUntil { self.card(in: window) != nil }
            let card = try XCTUnwrap(card(in: window))
            _ = await waitUntil(timeout: 10) { card.isReady }
            press("aere.webAppCard.useInitial", in: window)
            XCTAssertEqual(card.iconView.accessibilityValue() as? String, "initial")
            var late = card.draft
            late.iconPNG = Self.png(side: 128, red: 0, green: 1, blue: 0)
            late.iconSource = .manifest
            card.apply(late, ready: true)
            XCTAssertEqual(card.iconView.accessibilityValue() as? String, "initial", "A late answer doesn't replace the choice")
            var added: (WebAppDraft, String)?
            card.onAdd = { added = ($0, $1) }
            let field = try textField("aere.webAppCard.name", in: window)
            driver.typeText("Zed", into: field)
            press("aere.webAppCard.add", in: window)
            let final = try XCTUnwrap(added)
            XCTAssertEqual(final.1, "Zed")
            XCTAssertEqual(final.0.iconPNG, WebAppCenter.initialPNG(for: "Zed"), "The initial is Z, not the first name's letter")
            card.onCancel?()
        }
    }

    /// Names and files raced: renames and a removal right after creation leave exactly the right launchers and icons.
    func testQARenameAndRemoveRacesLeaveNoStrayFiles() async throws {
        relaunchSession(storageID: nil)
        registerSite()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/wa/app/index.html"))
        let profile = browser.currentSpace.profileID
        let draft = try await XCTUnwrapAsync(await center.discover(tab: tab, profileID: profile))

        try await scenario("rename storm right after creation: one launcher, named for the last name, recorded") {
            let app = try makeSiteApp("A", start: "/wa/app/a", from: draft)
            for name in ["B", "C", "D", "Final"] { XCTAssertTrue(center.rename(app.id, to: name)) }
            await center.waitUntilIdle()
            let found = launchers()
            XCTAssertEqual(found.map(\.lastPathComponent), ["Final.app"])
            XCTAssertEqual(center.app(app.id)?.launcherPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                           found.first?.resolvingSymlinksInPath().path)
            XCTAssertEqual(WebAppLauncherWriter.appID(ofBundle: try XCTUnwrap(found.first)), app.id)
            center.remove(app.id)
            await center.waitUntilIdle()
        }

        try await scenario("removed at once after creation: no launcher, no icon, no row") {
            let app = try makeSiteApp("Gone", start: "/wa/app/gone", from: draft)
            center.remove(app.id)
            await center.waitUntilIdle()
            XCTAssertTrue(launchers().isEmpty, "\(launchers())")
            let icons = (try? FileManager.default.contentsOfDirectory(atPath: storageRoot.appendingPathComponent("WebApps/\(profile.uuidString)").path)) ?? []
            XCTAssertTrue(icons.isEmpty, "\(icons)")
            let rows = await browser.workspace.store?.webApps() ?? []
            XCTAssertTrue(rows.isEmpty)
        }

        try await scenario("hostile names: empty, direction tricks, 200 characters, path tricks, emoji, same name twice") {
            let app = try makeSiteApp("Base", start: "/wa/app/base", from: draft)
            XCTAssertFalse(center.rename(app.id, to: ""))
            XCTAssertFalse(center.rename(app.id, to: "  \u{202E}\u{200B}  "), "Nothing visible is left")
            XCTAssertTrue(center.rename(app.id, to: String(repeating: "W", count: 200)))
            XCTAssertEqual(center.app(app.id)?.name.count, 60)
            for name in ["../x", "..", "a/b:c\\d", ".hidden", "📬 Mail ✉️", "\u{202E}evil.app"] {
                XCTAssertTrue(center.rename(app.id, to: name), name)
                await center.waitUntilIdle()
                let found = launchers()
                XCTAssertEqual(found.count, 1, "\(name): \(found)")
                for url in found { XCTAssertTrue(WebAppLauncherWriter.isInside(url, root: launcherRoot), "\(url)") }
                XCTAssertFalse(found.first?.lastPathComponent.hasPrefix(".") ?? true, "\(name)")
            }
            let twin = try makeSiteApp("Same", start: "/wa/app/twin", from: draft)
            XCTAssertTrue(center.rename(app.id, to: "Same"))
            await center.waitUntilIdle()
            XCTAssertEqual(Set(launchers().map(\.lastPathComponent)), ["Same.app", "Same 2.app"], "two distinct bundles")
            XCTAssertEqual(launchers().count, 2)
            center.remove(twin.id)
            await center.waitUntilIdle()
            XCTAssertEqual(launchers().count, 1, "Removing one never takes the other's bundle")
            XCTAssertEqual(center.app(app.id)?.launcherPath.map { FileManager.default.fileExists(atPath: $0) }, true)
        }
        XCTAssertTrue(WebAppFetcher.isPrivateJump(to: URL(string: "http://127.0.0.1/x")!, from: "example.com"), "A public page can't reach loopback")
        XCTAssertTrue(WebAppFetcher.isPrivateJump(to: URL(string: "http://printer.local/x")!, from: "example.com"))
        XCTAssertFalse(WebAppFetcher.isPrivateJump(to: URL(string: "http://127.0.0.1/x")!, from: "localhost"), "A local page may")
        XCTAssertTrue(WebAppTitleStripView.prefersLightText(on: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)))
        XCTAssertFalse(WebAppTitleStripView.prefersLightText(on: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)))
    }

    /// Windows and files meeting changes: pop-ups and links out of the scope, removal and profile deletion with the
    /// window open, a launcher deleted by hand, an Easel in front.
    func testQAWindowsSurviveRemovalProfileDeletionAndHandDeletedLaunchers() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID)
        registerSite()
        fixtureServer.registerRoute("/wa/app/links.html") { _ in
            Self.page("Links", "", """
                <a id="blank-out" href="/wa/other" target="_blank">Other in a new window</a>
                <button id="pop-out" onclick="window.open('/wa/other?pop=1')">Pop</button>
                """)
        }
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/wa/app/index.html"))
        let profile = browser.currentSpace.profileID
        let draft = try await XCTUnwrapAsync(await center.discover(tab: tab, profileID: profile))
        let app = try makeSiteApp("Links", start: "/wa/app/links.html", from: draft, open: true)
        await center.waitUntilIdle()

        try await scenario("a new-window link and a script pop-up outside the scope go to the browser; the app stays") {
            let controller = try XCTUnwrap(center.window(of: app.id))
            let loaded = await waitForLoad(of: controller.tab, title: "Links")
            XCTAssertTrue(loaded)
            let appWebView = try webView(of: controller.tab)
            let clickedBlank = try await clickElement("#blank-out", in: appWebView)
            XCTAssertTrue(clickedBlank)
            let first = await waitUntil(timeout: 8) { self.center.routedOutOfScope.contains { $0.path == "/wa/other" && $0.query == nil } }
            XCTAssertTrue(first)
            let clickedPop = try await clickElement("#pop-out", in: appWebView)
            XCTAssertTrue(clickedPop)
            let second = await waitUntil(timeout: 8) { self.center.routedOutOfScope.contains { $0.query == "pop=1" } }
            XCTAssertTrue(second, "The pop-up opened in the browser")
            XCTAssertEqual(controller.tab.state.url?.path, "/wa/app/links.html")
            XCTAssertEqual(center.windows.count, 1, "No stray window")
        }

        scenario("a Sketchbook in front: Add to Dock isn't offered and does nothing") {
            XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
            XCTAssertFalse(browser.availableCommands.contains(.addToDock))
            browser.run(.addToDock)
            XCTAssertNil(card(in: window))
            XCTAssertNil(driver.findView(identifier: "aere.webAppCard", in: window))
        }

        try await scenario("the app removed or its profile deleted with its window open: window closed, files gone, no crash") {
            let (work, _) = try makeWorkSpace(in: browser)
            var other = draft
            other.profileID = work.id
            other.startURL = fixtureURL("/wa/app/links.html")
            let workApp = try XCTUnwrap(center.create(from: other, name: "Work Links", open: true))
            await center.waitUntilIdle()
            XCTAssertNotNil(center.window(of: workApp.id))
            let launcher = try XCTUnwrap(center.app(workApp.id)?.launcherPath)
            try browser.workspace.deleteProfile(work.id)
            XCTAssertNil(center.window(of: workApp.id))
            XCTAssertNil(center.app(workApp.id))
            await center.waitUntilIdle()
            XCTAssertFalse(FileManager.default.fileExists(atPath: launcher))
            XCTAssertNotNil(center.window(of: app.id), "The other profile's window is untouched")
            XCTAssertNil(AereSettings.shared.defaults.string(forKey: WebAppCenter.frameKey(workApp.id)))
        }

        try await scenario("a launcher deleted by hand: the app, its window and Manage still work; renaming writes it again") {
            try FileManager.default.removeItem(at: launcherRoot)
            window = relaunchSession(storageID: storageID)
            let relaunched = try self.browser
            await center.waitUntilIdle()
            let record = try XCTUnwrap(center.app(app.id))
            XCTAssertEqual(record.name, "Links")
            XCTAssertNotNil(center.open(app.id), "It still opens")
            try runCommand("manage web apps", in: relaunched)
            let shown = await waitUntil { self.driver.findView(identifier: "aere.webAppsCard", in: window) != nil }
            XCTAssertTrue(shown)
            press("aere.webApps.reveal.\(app.id.uuidString)", in: window)
            XCTAssertEqual(center.revealedPaths.count, 1, "Recorded, never performed")
            XCTAssertTrue(center.rename(app.id, to: "Links Again"))
            await center.waitUntilIdle()
            let path = try XCTUnwrap(center.app(app.id)?.launcherPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), "The launcher is written again")
            XCTAssertEqual(launchers().count, 1)
        }
    }
}
