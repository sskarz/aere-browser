@testable import Aere_Browser
import AppKit
import CoreGraphics
import Darwin
import Foundation
import UniformTypeIdentifiers
import WebKit
import XCTest

/// Scenarios merged out of `CaptureDestinationsE2ETests` (see the test list in `CaptureE2ETests.swift`).
@MainActor
extension CaptureE2ETests {
    func partCaptureInsideAPeekIsOfThePeekedPageAndLeavesThePeekOpen() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openCapturePage("/capture/blocks")
        browser.showPeek(fixtureURL("/capture/blocks?r=ffa500&t=Peeked"))
        let opened = await waitUntil { browser.peek != nil }
        XCTAssertTrue(opened)
        let session = try XCTUnwrap(browser.peek)
        let loaded = await waitForLoad(of: session.tab, title: "Peeked")
        XCTAssertTrue(loaded)
        let peekView = try webView(of: session.tab)

        let picture = try await captureRegion(in: browser, window: window, webView: peekView)
        XCTAssertNotNil(browser.peek, "The Fold is still open")
        XCTAssertEqual(picture.sourceURL?.path(), "/capture/blocks")
        XCTAssertEqual(picture.title, "Peeked", "The picture is of the Fold's page")
        let rep = try bitmap(of: picture.rendered.png)
        let scale = Double(rep.pixelsWide) / 230
        XCTAssertTrue(try pixel(rep, x: Int(110 * scale), y: Int(70 * scale), is: 0xFFA500), "The Fold's orange block, not the page under it")
        XCTAssertNotNil(driver.findView(identifier: "aere.captureCard", in: window))
        // Esc closes the card first, then the Peek.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(browser.capture.card, "Esc closes the capture card")
        XCTAssertNotNil(browser.peek, "…and not the Fold")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(browser.peek, "The next Esc closes the Fold")
    }

    func partCaptureInASplitViewIsOfTheFocusedPane() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let first = try await openTabAndWait(fixtureURL("/capture/blocks?r=ff0000&t=Pane+One"))
        let second = try await openTabAndWait(fixtureURL("/capture/blocks?r=ffa500&t=Pane+Two"))
        browser.selectTab(id: first.id)
        XCTAssertTrue(browser.addToSplit(second.id))
        XCTAssertEqual(browser.displayedItemIDs, [first.id, second.id])

        for (index, tab, hex) in [(0, first, 0xFF0000), (1, second, 0xFFA500)] as [(Int, BrowserTabHandle, Int)] {
            browser.focusPane(index)
            XCTAssertEqual(browser.selectedTabID, tab.id)
            let view = try webView(of: tab)
            let picture = try await captureRegion(in: browser, window: window, webView: view)
            XCTAssertEqual(picture.title, index == 0 ? "Pane One" : "Pane Two")
            let rep = try bitmap(of: picture.rendered.png)
            let scale = Double(rep.pixelsWide) / 230
            XCTAssertTrue(try pixel(rep, x: Int(110 * scale), y: Int(70 * scale), is: hex), "Pane \(index): the focused pane's own page")
            XCTAssertNotNil(browser.capture.card)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            XCTAssertNil(browser.capture.card)
        }
    }

    func partANavigationBetweenTheSnapshotAndTheCheckAbortsWholePageAndRegionCaptures() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        let (tab, webView) = try await openCapturePage("/capture/tall?h=3000")
        let other = fixtureURL("/capture/blocks?t=Elsewhere")
        var hookRuns = 0
        WebKitTab.captureStageHook = { _ in
            hookRuns += 1
            tab.load(other)
            // The next page committed (the old document, and its mark, are gone).
            _ = await self.waitUntil(timeout: 10) { tab.state.title == "Elsewhere" && !tab.state.isLoading }
        }
        let finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        let outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        XCTAssertEqual(outcome, .refused(.pageChanged))
        XCTAssertEqual(hookRuns, 1)
        XCTAssertNil(browser.capture.card, "No card")
        XCTAssertEqual(browser.rootView.pageNotice.message, CaptureError.pageChanged.message)
        XCTAssertEqual(captureFiles(profileID: profileID), [], "Nothing kept")
        XCTAssertFalse(browser.capture.isRunning)

        // Region: the same, with the page changing after the snapshot.
        _ = webView
        let blocksView = try self.webView(of: tab)
        let again = fixtureURL("/capture/blocks?t=Again")
        WebKitTab.captureStageHook = { _ in
            tab.load(again)
            _ = await self.waitUntil(timeout: 10) { tab.state.title == "Again" && !tab.state.isLoading }
        }
        let finishedRegion = browser.capture.finishedCount
        pressCaptureShortcut(in: window)
        let up = await waitForPicker(in: browser)
        XCTAssertTrue(up)
        dragOverPage(from: region.from, to: region.to, in: blocksView, window: window)
        let regionOutcome = await waitForCaptureOutcome(after: finishedRegion, in: browser)
        XCTAssertEqual(regionOutcome, .refused(.pageChanged))
        XCTAssertNil(browser.capture.card)
        XCTAssertEqual(captureFiles(profileID: profileID), [])
    }

    func partCopyWritesPNGAndTIFFToThePrivatePasteboardOnly() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/blocks")
        let picture = try await captureRegion(in: browser, window: window, webView: webView)
        XCTAssertTrue(CapturePasteboard.board.name.rawValue.contains(".test-capture."), "A private pasteboard: \(CapturePasteboard.board.name.rawValue)")
        XCTAssertNotEqual(CapturePasteboard.board.name, NSPasteboard.Name.general)
        let finished = browser.capture.finishedCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.captureCopyButton", in: window))
        let outcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(outcome, .copied)
        let board = CapturePasteboard.board
        let png = try XCTUnwrap(board.data(forType: .png), "PNG on the clipboard")
        XCTAssertEqual(png, picture.rendered.png)
        let tiff = try XCTUnwrap(board.data(forType: .tiff), "TIFF on the clipboard")
        let tiffRep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        XCTAssertEqual(tiffRep.pixelsWide, picture.rendered.pixelWidth)
        XCTAssertEqual(tiffRep.pixelsHigh, picture.rendered.pixelHeight)
        XCTAssertEqual(browser.capture.card?.notice, "Copied to the clipboard")
        let notice = try XCTUnwrap(driver.findView(identifier: "aere.captureNotice", in: window))
        XCTAssertEqual(notice.accessibilityValue() as? String, "Copied to the clipboard")
        XCTAssertTrue(notice.isHidden, "the button says it")
        let copy = try XCTUnwrap(browser.capture.card?.copyButton)
        XCTAssertEqual(copy.title, "Copied")
        XCTAssertEqual(copy.icon, .check)
        let settled = await waitUntil(timeout: AereMotion.Timing.doneStays + 2) { copy.title == "Copy" }
        XCTAssertTrue(settled, "and is Copy again")
        XCTAssertFalse(browser.capture.card?.isBusy ?? true, "The buttons wake up again")
    }

    func partSaveWritesAPNGThroughTheSavePanelHookAndCancelWritesNothing() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let (_, webView) = try await openCapturePage("/capture/blocks?t=Quarterly+Report")
        let picture = try await captureRegion(in: browser, window: window, webView: webView)
        let folder = outputFolder!
        var answer: String? = nil
        try engine.savePanelResponder = { request in answer.map { folder.appendingPathComponent($0) } }

        // Cancel: nothing is written.
        var finished = browser.capture.finishedCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.captureSaveButton", in: window))
        var outcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [], [])
        let request = try XCTUnwrap(try engine.savePanelRequests.last)
        XCTAssertEqual(request.purpose, .capture)
        XCTAssertEqual(request.suggestedFilename, "Capture of Quarterly Report.png")
        XCTAssertEqual(request.allowedContentTypes.map(\.identifier), ["public.png"])
        XCTAssertFalse(browser.capture.card?.isBusy ?? true)

        // Save.
        answer = request.suggestedFilename
        finished = browser.capture.finishedCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.captureSaveButton", in: window))
        outcome = await waitForCaptureOutcome(after: finished, in: browser)
        let file = folder.appendingPathComponent("Capture of Quarterly Report.png")
        XCTAssertEqual(outcome, .saved(file))
        XCTAssertEqual(try Data(contentsOf: file), picture.rendered.png, "The file is the capture's PNG")
        XCTAssertNotNil(NSImage(contentsOf: file))
        XCTAssertEqual(browser.capture.card?.notice, "Saved “Capture of Quarterly Report.png”")
    }

    func partAddToEaselNewAndExistingStoresPicturesAsFilesAndSurvivesARelaunch() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let workspace = try workspace
        let (tab, webView) = try await openCapturePage("/capture/blocks?t=Source+Page")
        let pageURL = try XCTUnwrap(tab.state.url)

        // 1. A new Easel from the picker.
        var picture = try await captureRegion(in: browser, window: window, webView: webView)
        XCTAssertEqual(pickerItems("aere.captureEaselPicker", in: window), ["aere.captureEaselPicker.new"], "No Sketchbook yet")
        var finished = browser.capture.finishedCount
        try choose("aere.captureEaselPicker.new", inPicker: "aere.captureEaselPicker", in: window)
        var outcome = await waitForCaptureOutcome(after: finished, in: browser)
        guard case .addedToEasel(let firstEasel)? = outcome else { return XCTFail("Outcome \(String(describing: outcome))") }
        XCTAssertEqual(workspace.items[firstEasel]?.kind, .easel)
        XCTAssertNil(browser.selectedEaselID, "The page stays selected")
        var document = workspace.easelDocument(firstEasel)
        XCTAssertEqual(document.clips.count, 1)
        let clip = try XCTUnwrap(document.clips.first)
        XCTAssertEqual(clip.url, pageURL.absoluteString)
        XCTAssertEqual(clip.title, "Capture · Source Page")
        let file = try XCTUnwrap(clip.imageFile)
        workspace.easelImages?.drain()
        let fileURL = try XCTUnwrap(workspace.easelImageURL(easelID: firstEasel, fileName: file))
        XCTAssertEqual(try Data(contentsOf: fileURL), picture.rendered.png, "A small capture is stored as it is")
        XCTAssertNil(clip.image, "Not inline in the document")
        XCTAssertEqual(clip.width, 320)
        let expectedHeight = (320.0 - 16) * Double(picture.rendered.pixelHeight) / Double(picture.rendered.pixelWidth) + 56
        XCTAssertEqual(try XCTUnwrap(clip.height), expectedHeight, accuracy: 1)
        XCTAssertEqual(browser.capture.card?.notice, "Added to “\(workspace.items[firstEasel]?.title ?? "")”")

        // 2. The Sketchbook just made is in the menu, first.
        finished = browser.capture.finishedCount
        XCTAssertEqual(pickerItems("aere.captureEaselPicker", in: window),
                       ["aere.captureEaselPicker.new", "aere.captureEaselPicker.\(firstEasel.uuidString)"])
        try choose("aere.captureEaselPicker.\(firstEasel.uuidString)", inPicker: "aere.captureEaselPicker", in: window)
        outcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(outcome, .addedToEasel(firstEasel))
        document = workspace.easelDocument(firstEasel)
        XCTAssertEqual(document.clips.count, 2)
        XCTAssertNotEqual(document.clips[0].x, document.clips[1].x, "Cards cascade, they don't stack exactly")
        XCTAssertNotEqual(document.clips[0].imageFile, document.clips[1].imageFile)

        // 3. A second Easel, chosen by name in the picker.
        let secondEasel = workspace.newEasel(in: browser.currentSpace).id
        workspace.noteActivity(firstEasel)  // the first one is still the most recently used
        let items = pickerItems("aere.captureEaselPicker", in: window)
        XCTAssertTrue(items.contains("aere.captureEaselPicker.new"))
        XCTAssertTrue(items.contains("aere.captureEaselPicker.\(firstEasel.uuidString)"))
        XCTAssertTrue(items.contains("aere.captureEaselPicker.\(secondEasel.uuidString)"))
        finished = browser.capture.finishedCount
        try choose("aere.captureEaselPicker.\(secondEasel.uuidString)", inPicker: "aere.captureEaselPicker", in: window)
        outcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(outcome, .addedToEasel(secondEasel))
        XCTAssertEqual(workspace.easelDocument(secondEasel).clips.count, 1)
        XCTAssertEqual(workspace.easelDocument(firstEasel).clips.count, 2)

        // 4. A whole page is stored at most 1,280 px wide.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = try await openCapturePage("/capture/tall?h=3000")
        finished = browser.capture.finishedCount
        browser.run(.captureWholePage)
        outcome = await waitForCaptureOutcome(after: finished, in: browser, timeout: 40)
        XCTAssertNotNil(outcome)
        let shown = await waitForCaptureCard(in: browser)
        XCTAssertTrue(shown)
        picture = try XCTUnwrap(browser.capture.picture)
        finished = browser.capture.finishedCount
        try choose("aere.captureEaselPicker.\(secondEasel.uuidString)", inPicker: "aere.captureEaselPicker", in: window)
        outcome = await waitForCaptureOutcome(after: finished, in: browser)
        XCTAssertEqual(outcome, .addedToEasel(secondEasel))
        document = workspace.easelDocument(secondEasel)
        XCTAssertEqual(document.clips.count, 2)
        let tallClip = document.clips[1]
        workspace.easelImages?.drain()
        let tallURL = try XCTUnwrap(workspace.easelImageURL(easelID: secondEasel, fileName: try XCTUnwrap(tallClip.imageFile)))
        let tallRep = try bitmap(of: try Data(contentsOf: tallURL))
        print("CAPTURE-METRIC page capture \(picture.rendered.pixelWidth)x\(picture.rendered.pixelHeight) -> Sketchbook picture \(tallRep.pixelsWide)x\(tallRep.pixelsHigh)")
        XCTAssertLessThanOrEqual(tallRep.pixelsWide, 1_280)
        XCTAssertLessThanOrEqual(try Data(contentsOf: tallURL).count, EaselImageStore.maxImageBytes)
        XCTAssertEqual(Double(tallRep.pixelsHigh) / Double(tallRep.pixelsWide),
                       Double(picture.rendered.pixelHeight) / Double(picture.rendered.pixelWidth), accuracy: 0.01, "Same shape")
        XCTAssertEqual(try XCTUnwrap(tallClip.height), EaselClipCardView.maximumSize.height, "A tall picture's card is as tall as cards go")

        // The Easel shows the picture.
        browser.selectTab(id: firstEasel)
        window.layoutIfNeeded()
        let card = try XCTUnwrap(driver.findView(identifier: "aere.easelClipCard.0", in: window) as? EaselClipCardView)
        let drawn = await waitUntil(timeout: 10) { card.picture != nil }
        XCTAssertTrue(drawn, "The clip card loads the picture from its file")
        saveSnapshot(window: window, "capture-easel-with-clips-light")

        // 5. Everything is still there after a relaunch.
        let secondClipFile = try XCTUnwrap(workspace.easelDocument(firstEasel).clips[1].imageFile)
        workspace.easelImages?.drain()
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        let restored = try self.workspace
        XCTAssertEqual(restored.easelDocument(firstEasel).clips.count, 2)
        XCTAssertEqual(restored.easelDocument(secondEasel).clips.count, 2)
        let restoredURL = try XCTUnwrap(restored.easelImageURL(easelID: firstEasel, fileName: secondClipFile))
        restored.easelImages?.drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: restoredURL.path), "The picture file survived")
        XCTAssertNotNil(NSImage(contentsOf: restoredURL))
        XCTAssertEqual(restored.easelDocument(firstEasel).clips.first?.title, "Capture · Source Page")
    }

    func partIncognitoOffersNoEaselKeepsNothingAndStillCopiesAndSaves() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let normal = try browser
        let storeRoot = try XCTUnwrap(normal.workspace.captures?.root)
        let incognito = AereAppController.shared.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        XCTAssertNil(incognito.workspace.captures, "An incognito workspace has no capture store")
        let tab = incognito.openTab(url: fixtureURL("/capture/blocks?t=Private"))
        let loaded = await waitForLoad(of: tab, title: "Private")
        XCTAssertTrue(loaded)
        let webView = try self.webView(of: tab)

        XCTAssertFalse(incognito.availableCommands.contains(.captureToEasel), "Capture to Sketchbook isn't offered")
        for command in [AppCommand.captureRegion, .captureWholePage, .captureToClipboard] {
            XCTAssertTrue(incognito.availableCommands.contains(command), "\(command.title) is offered in incognito")
        }
        incognito.run(.captureToEasel)
        XCTAssertEqual(incognito.capture.lastOutcome, .refused(.failed("Private windows have no Sketchbooks.")))
        XCTAssertNil(incognito.capture.overlay)

        // A region capture works, with no Easel buttons on the card.
        let finished = incognito.capture.finishedCount
        pressCaptureShortcut(in: window)
        let up = await waitForPicker(in: incognito)
        XCTAssertTrue(up)
        dragOverPage(from: region.from, to: region.to, in: webView, window: window)
        let outcome = await waitForCaptureOutcome(after: finished, in: incognito)
        XCTAssertNotNil(outcome)
        XCTAssertNotNil(driver.findView(identifier: "aere.captureCard", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.captureEaselPicker", in: window), "No Sketchbook picker")
        XCTAssertNotNil(driver.findView(identifier: "aere.captureCopyButton", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.captureSaveButton", in: window))
        XCTAssertNil(incognito.capture.picture?.record, "Nothing remembered for the Library")
        incognito.addCaptureToEasel(nil, choice: .new)
        XCTAssertEqual(incognito.capture.lastOutcome, .refused(.failed("Private windows have no Sketchbooks.")), "Even asked directly")
        XCTAssertEqual(incognito.workspace.items.values.filter { $0.kind == .easel }.count, 0)

        // The clipboard and a file still work.
        var done = incognito.capture.finishedCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.captureCopyButton", in: window))
        let copied = await waitForCaptureOutcome(after: done, in: incognito)
        XCTAssertEqual(copied, .copied)
        let folder = outputFolder!
        try engine.savePanelResponder = { folder.appendingPathComponent($0.suggestedFilename) }
        done = incognito.capture.finishedCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.captureSaveButton", in: window))
        let saved = await waitForCaptureOutcome(after: done, in: incognito)
        guard case .saved(let url)? = saved else { return XCTFail("Saved: \(String(describing: saved))") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        // Nothing under Captures/, for any profile.
        normal.workspace.captures?.drain()
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: storeRoot.path)) ?? []
        XCTAssertEqual(entries, [], "Nothing was kept under Captures/ (\(storeRoot.path))")
        incognito.window?.close()
    }

}
