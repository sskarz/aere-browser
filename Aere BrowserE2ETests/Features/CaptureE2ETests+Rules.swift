@testable import Aere_Browser
import AppKit
import CoreGraphics
import Darwin
import Foundation
import UniformTypeIdentifiers
import WebKit
import XCTest

/// Scenarios merged out of `CaptureRulesE2ETests` (see the test list in `CaptureE2ETests.swift`).
@MainActor
extension CaptureE2ETests {
    func partAnEaselOrANoteHasNothingToCaptureAndAPeekOverItDoes() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/capture/blocks"))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        window.layoutIfNeeded()
        let easelID = try XCTUnwrap(browser.selectedEaselID)

        let beeps = AereSound.silencedBeeps
        let offered = Set(browser.availableCommands)
        for command in [AppCommand.captureRegion, .captureWholePage, .captureToClipboard, .captureToEasel] {
            XCTAssertFalse(offered.contains(command), "\(command.title) isn't offered with a Sketchbook selected")
            let before = browser.ignoredPageRequests
            browser.run(command)
            XCTAssertEqual(browser.ignoredPageRequests, before + 1, "\(command.title) did nothing")
        }
        let before = browser.ignoredPageRequests
        XCTAssertTrue(pressCaptureShortcut(in: window))
        XCTAssertEqual(browser.ignoredPageRequests, before + 1, "⇧⌘2 did nothing on a Sketchbook")
        XCTAssertNil(browser.capture.overlay)
        XCTAssertNil(browser.capture.card)
        XCTAssertFalse(browser.capture.isRunning)
        XCTAssertEqual(AereSound.silencedBeeps, beeps, "Quiet: no beep")
        XCTAssertEqual(PageMenuModel.shared.pageActionsEnabled, false)
        for title in captureTitles where menuItem(title) != nil || NSApp.mainMenu == nil {
            XCTAssertEqual(PageMenuModel.shared.menuItemIsEnabled(title), false, "\"\(title)\" is disabled on a Sketchbook")
        }

        // A Peek on top of the Easel is a page again.
        browser.showPeek(fixtureURL("/capture/blocks?t=Over+The+Sketchbook"))
        let opened = await waitUntil { browser.peek != nil }
        XCTAssertTrue(opened)
        let session = try XCTUnwrap(browser.peek)
        let loaded = await waitForLoad(of: session.tab, title: "Over The Sketchbook")
        XCTAssertTrue(loaded)
        XCTAssertEqual(browser.selectedEaselID, easelID)
        XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled)
        XCTAssertTrue(Set(browser.availableCommands).contains(.captureRegion))
        pressCaptureShortcut(in: window)
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "The picker opens over the Fold on a Sketchbook")
        XCTAssertNotNil(browser.cancelCapture() ? true : nil)
    }

    func partTheShortcutIsRebindableAndTheMenuFollowsIt() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertEqual(bindings.combos(for: .captureRegion), [KeyCombo("2", [.command, .shift])], "⇧⌘2 by default")
        if NSApp.mainMenu != nil, let item = menuItem("Capture Region") {
            XCTAssertEqual(item.keyEquivalent, "2")
        }
        // A reserved screenshot key is refused; a free one is taken.
        XCTAssertNotNil(bindings.bind(KeyCombo("4", [.command, .shift]), to: .captureRegion), "⇧⌘4 belongs to macOS")
        XCTAssertEqual(bindings.combos(for: .captureRegion), [KeyCombo("2", [.command, .shift])])
        let mine = KeyCombo("8", [.control, .shift])
        XCTAssertNil(bindings.bind(mine, to: .captureRegion))
        var browser = try self.browser
        _ = try await openTabAndWait(fixtureURL("/capture/blocks"))
        // The old key does nothing now; the new one opens the picker.
        XCTAssertFalse(pressCaptureShortcut(in: window) && browser.capture.overlay != nil, "The old key no longer opens it")
        XCTAssertNil(browser.capture.overlay)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "8", modifierFlags: mine.modifiers.eventFlags, in: window))
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up, "⌃⇧8 opens the picker")
        browser.cancelCapture()
        if NSApp.mainMenu != nil, let item = menuItem("Capture Region") { XCTAssertEqual(item.keyEquivalent, "8") }

        // It survives a relaunch.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        XCTAssertEqual(bindings.combos(for: .captureRegion), [mine])
        bindings.reset(.captureRegion)
        XCTAssertEqual(bindings.combos(for: .captureRegion), [KeyCombo("2", [.command, .shift])], "Reset gives ⇧⌘2 back")
        _ = window
    }

    func partStoreKeepsFilesAndSidecarsListsNewestFirstAndPrunesAtTheCaps() async throws {
        let (store, root) = makeStore(maxCount: 3, maxBytes: 10_000)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = UUID(), other = UUID()
        let png = Data(repeating: 7, count: 1_000)
        var ids: [UUID] = []
        for n in 0..<5 {
            let record = store.save(png: png, profileID: profile, sourceURL: "https://example.com/\(n)", title: "Capture \(n)\nsecond line",
                                    pixelWidth: 10, pixelHeight: 20, kind: .region, date: Date(timeIntervalSince1970: 1_000 + Double(n)))
            ids.append(record.id)
            XCTAssertEqual(record.title, "Capture \(n) second line", "One line")
        }
        store.drain()
        XCTAssertEqual(store.list(profileID: profile).map(\.id), Array(ids.suffix(3).reversed()), "The newest 3, newest first")
        let files = try FileManager.default.contentsOfDirectory(atPath: store.folder(profileID: profile).path)
        XCTAssertEqual(files.count, 6, "A picture and a sidecar for each of the 3")
        XCTAssertEqual(try Data(contentsOf: store.fileURL(profileID: profile, id: ids[4])), png)
        XCTAssertEqual(store.record(profileID: profile, id: ids[4])?.sourceURL, "https://example.com/4")
        XCTAssertNil(store.record(profileID: profile, id: ids[0]), "The oldest was pruned")
        XCTAssertEqual(store.list(profileID: other), [], "Profiles are separate")

        // The byte cap: 10 pictures of 4,000 bytes against a 10,000 byte cap keep the newest two.
        store.setLimits(maxCount: 200, maxBytes: 10_000)
        let big = Data(repeating: 9, count: 4_000)
        for n in 0..<10 {
            store.save(png: big, profileID: other, sourceURL: nil, title: "Big \(n)", pixelWidth: 1, pixelHeight: 1, kind: .page,
                       date: Date(timeIntervalSince1970: 2_000 + Double(n)))
        }
        store.drain()
        let kept = store.list(profileID: other)
        XCTAssertEqual(kept.map(\.title), ["Big 9", "Big 8"], "The byte cap keeps what fits")
        // A single capture over the cap still stays (the newest always does).
        store.setLimits(maxCount: 200, maxBytes: 100)
        let lone = store.save(png: big, profileID: UUID(), sourceURL: nil, title: "Lone", pixelWidth: 1, pixelHeight: 1, kind: .page)
        store.drain()
        XCTAssertEqual(store.record(profileID: lone.profileID, id: lone.id)?.title, "Lone")

        // delete, junk sidecars, and removal with the profile.
        store.delete(profileID: profile, id: ids[4])
        store.drain()
        XCTAssertNil(store.record(profileID: profile, id: ids[4]))
        let folder = store.folder(profileID: profile)
        try Data("not json".utf8).write(to: folder.appendingPathComponent("\(UUID().uuidString).json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("junk.json"))
        try Data("{\"id\":\"\(UUID().uuidString)\"}".utf8).write(to: folder.appendingPathComponent("\(UUID().uuidString).json"))
        XCTAssertEqual(store.list(profileID: profile).count, 2, "Junk sidecars are ignored")
        store.removeProfile(profile)
        store.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "Gone with the profile")
        XCTAssertEqual(store.list(profileID: profile), [])
    }

    func partCapturesAreKeptWithoutCredentialsAndGoWithTheirProfile() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let profileID = browser.currentSpace.profileID
        let store = try XCTUnwrap(workspace.captures)
        let url = fixtureURL("/capture/blocks?t=With+Credentials")
        var parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        parts.user = "alice"
        parts.password = "hunter2"
        let withCredentials = try XCTUnwrap(parts.url)
        _ = try await openTabAndWait(withCredentials)
        let webView = try self.webView(of: try XCTUnwrap(browser.selectedTab))
        let finished = browser.capture.finishedCount
        pressCaptureShortcut(in: window)
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up)
        dragOverPage(from: NSPoint(x: 30, y: 50), to: NSPoint(x: 260, y: 200), in: webView, window: window)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .captured? = outcome else { return XCTFail("Outcome \(String(describing: outcome))") }
        store.drain()
        let records = store.list(profileID: profileID)
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.kind, .region)
        XCTAssertEqual(record.title, "With Credentials")
        XCTAssertFalse(record.sourceURL?.contains("hunter2") ?? true, "No password in the record")
        XCTAssertFalse(record.sourceURL?.contains("alice") ?? true, "No user name in the record")
        XCTAssertTrue(record.sourceURL?.contains("/capture/blocks") ?? false)
        let sidecar = try String(contentsOf: store.folder(profileID: profileID).appendingPathComponent("\(record.id.uuidString).json"), encoding: .utf8)
        XCTAssertFalse(sidecar.contains("hunter2"))
        XCTAssertEqual(try Data(contentsOf: store.fileURL(profileID: profileID, id: record.id)).count, record.byteCount)
        XCTAssertEqual(record.pixelWidth, try XCTUnwrap(browser.capture.picture).rendered.pixelWidth)

        // Deleting the profile deletes its captures.
        let second = try workspace.createProfile(name: "Second")
        let secondRecord = store.save(png: record.byteCount > 0 ? try Data(contentsOf: store.fileURL(profileID: profileID, id: record.id)) : Data(),
                                      profileID: second.id, sourceURL: nil, title: "Other profile", pixelWidth: 1, pixelHeight: 1,
                                      kind: .region)
        store.drain()
        XCTAssertEqual(store.list(profileID: second.id).count, 1)
        try workspace.deleteProfile(second.id)
        store.drain()
        XCTAssertEqual(store.list(profileID: second.id), [], "Captures went with the profile")
        XCTAssertNil(store.record(profileID: second.id, id: secondRecord.id))
        XCTAssertEqual(store.list(profileID: profileID).count, 1, "The other profile's are kept")
    }

    func partPickerAndCardLookInLightAndDarkAndTheOverlayFadesThroughAereMotion() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let (_, webView) = try await openCapturePage("/capture/blocks")
            AereMotion.holdsClock = true
            AereMotion.durationOverride = AereMotion.Timing.captureIn
            let started = AereMotion.startedByKind[.captureIn, default: 0]
            pressCaptureShortcut(in: window)
            let up = await waitForPicker(in: browser)
            XCTAssertTrue(up)
            XCTAssertEqual(AereMotion.startedByKind[.captureIn, default: 0], started + 1, "The picker fades in through AereMotion")
            AereMotion.advanceAll(toFraction: 0.5)
            let half = try XCTUnwrap(browser.capture.overlay?.layer?.presentation()?.opacity ?? browser.capture.overlay?.layer?.opacity)
            XCTAssertLessThan(half, 1)
            AereMotion.finishAll()
            AereMotion.holdsClock = false
            AereMotion.durationOverride = nil
            let overlay = try XCTUnwrap(browser.capture.overlay)
            XCTAssertEqual(overlay.layer?.opacity ?? 1, 1)

            // Mid drag: the selection, its size label, and the veil around it.
            let a = windowPoint(30, 50, in: webView), b = windowPoint(260, 200, in: webView)
            mouse(.leftMouseDown, at: a, in: window)
            mouse(.leftMouseDragged, at: b, in: window)
            let selection = try XCTUnwrap(driver.findView(identifier: "aere.captureSelection", in: window))
            XCTAssertEqual(selection.accessibilityValue() as? String, "30,50,230,150")
            let veilRep = try XCTUnwrap(driver.captureBitmap(for: overlay))
            let veil = try XCTUnwrap(driver.srgbColor(in: veilRep, x: 3, y: 3))
            print("CAPTURE-METRIC \(style) veil alpha-composited sample \(veil)")
            saveSnapshot(window: window, "capture-picker-\(style.lowercased())")
            mouse(.leftMouseUp, at: b, in: window)
            let shown = await waitForCaptureCard(in: browser)
            XCTAssertTrue(shown)
            XCTAssertNil(browser.capture.overlay, "The picker is gone")
            XCTAssertNil(driver.findView(identifier: "aere.captureOverlay", in: window), "…and not found while fading")
            window.layoutIfNeeded()
            saveSnapshot(window: window, "capture-card-\(style.lowercased())")
            let thumbnail = try XCTUnwrap(driver.findView(identifier: "aere.captureThumbnail", in: window))
            XCTAssertGreaterThan(thumbnail.frame.width, 40)
            for id in ["aere.captureCopyButton", "aere.captureSaveButton", "aere.captureEaselButton", "aere.captureDoneButton"] {
                let button = try XCTUnwrap(driver.findView(identifier: id, in: window), id)
                XCTAssertGreaterThan(button.frame.width, 20, id)
            }
            let card = try XCTUnwrap(browser.capture.card)
            let row = [card.copyButton, card.saveButton, card.easelButton, card.easelPicker, card.doneButton].compactMap { $0 as NSView? }
            for (left, right) in zip(row, row.dropFirst()) {
                XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX, "Buttons don't overlap (\(style)): \(left.frame) / \(right.frame)")
            }
            for sub in card.subviews where !sub.isHidden { XCTAssertTrue(card.bounds.insetBy(dx: -1, dy: -1).contains(sub.frame), "\(sub) is inside the card (\(style))") }
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            XCTAssertNil(browser.capture.card)
        }
    }

}
