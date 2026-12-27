@testable import Aere_Browser
import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers
import WebKit
import XCTest

@MainActor
extension PrintSaveE2ETests {
    /// Ask Where To Save Uses The Chosen File Keeps The Replaced One And Handles Pending Panels. Merged cases, run in order (each starts its own session):
    ///  - PrintSaveSmokeE2ETests.testAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp (caseAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp)
    ///  - AdversarialPrintSaveE2ETests.testAskWhereToSaveKeepsTheReplacedFileUntilTheDownloadSucceeds (caseAskWhereToSaveKeepsTheReplacedFileUntilTheDownloadSucceeds)
    ///  - AdversarialPrintSaveE2ETests.testAskWhereToSavePendingPanelsTheSwitchAndIncognito (caseAskWhereToSavePendingPanelsTheSwitchAndIncognito)
    func testAskWhereToSaveUsesTheChosenFileKeepsTheReplacedOneAndHandlesPendingPanels() async throws {
        try await scenario("PrintSaveSmokeE2ETests.testAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp") { try await caseAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp() }
        try await scenario("AdversarialPrintSaveE2ETests.testAskWhereToSaveKeepsTheReplacedFileUntilTheDownloadSucceeds") { try await caseAskWhereToSaveKeepsTheReplacedFileUntilTheDownloadSucceeds() }
        try await scenario("AdversarialPrintSaveE2ETests.testAskWhereToSavePendingPanelsTheSwitchAndIncognito") { try await caseAskWhereToSavePendingPanelsTheSwitchAndIncognito() }
    }

    // MARK: Ask where to save

    /// "Ask where to save each download": off, downloads go to the Downloads folder without a panel; on (pressed
    /// in Settings), the panel picks the file; Cancel cancels the download with no file and no row; a file chosen
    /// to replace is replaced; the switch survives a relaunch.
    func caseAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp() async throws {
        try freshOutputFolder()
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let engine = try engine
        let downloads = engine.downloads
        let downloadsFolder = AereAppController.shared.launchOptions.downloadsDirectory
        XCTAssertFalse(AereSettings.shared.askWhereToSaveDownloads, "Off by default")
        try answerPanels { _ in "chosen.txt" }

        // Off: the old folder, no panel.
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let plain = await waitUntil { downloads.items.first { $0.filename == "aere-sample.txt" }?.status == .finished }
        XCTAssertTrue(plain)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloadsFolder.appendingPathComponent("aere-sample.txt").path))
        XCTAssertEqual(engine.savePanelRequests.count, 0)

        // On, pressed in the Settings pane.
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let settingsWindow = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.animationBehavior = .none
        settingsWindow.contentView = pane
        settingsWindow.orderBack(nil)
        defer { settingsWindow.close() }
        pane.layoutSubtreeIfNeeded()
        XCTAssertFalse(pane.askDownloadsToggle.isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.askDownloadLocationToggle", in: settingsWindow))
        XCTAssertTrue(pane.askDownloadsToggle.isOn)
        XCTAssertTrue(AereSettings.shared.askWhereToSaveDownloads)

        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let chosen = outputFolder.appendingPathComponent("chosen.txt")
        let asked = await waitUntil { downloads.items.first { $0.destination?.lastPathComponent == "chosen.txt" }?.status == .finished }
        XCTAssertTrue(asked, "The download went to the chosen file")
        let request = try XCTUnwrap(engine.savePanelRequests.last)
        XCTAssertEqual(request.purpose, .download)
        XCTAssertEqual(request.suggestedFilename, "aere-sample.txt")
        XCTAssertEqual(request.directory?.standardizedFileURL, downloadsFolder.standardizedFileURL)
        XCTAssertEqual(try String(contentsOf: chosen, encoding: .utf8).utf8.count, 1024)
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloadsFolder.appendingPathComponent("aere-sample (2).txt").path))

        // The same file again: replaced (the panel asked the user), not "chosen (2).txt".
        try Data("old".utf8).write(to: chosen)
        let finishedBefore = downloads.items.filter { $0.status == .finished }.count
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let replaced = await waitUntil { downloads.items.filter { $0.status == .finished }.count == finishedBefore + 1 }
        XCTAssertTrue(replaced)
        XCTAssertEqual(try Data(contentsOf: chosen).count, 1024, "The chosen file was replaced")
        XCTAssertEqual(filesInOutput(), ["chosen.txt"])

        // Cancel: no file anywhere, no row, nothing running.
        try answerPanels(with: nil)
        let rowsBefore = downloads.items.count
        let downloadsBefore = try FileManager.default.contentsOfDirectory(atPath: downloadsFolder.path).sorted()
        let requestsBefore = engine.savePanelRequests.count
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let askedAgain = await waitUntil { engine.savePanelRequests.count == requestsBefore + 1 }
        XCTAssertTrue(askedAgain)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(downloads.items.count, rowsBefore, "A download cancelled in the panel leaves no row")
        XCTAssertFalse(downloads.items.contains { $0.status == .inProgress })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: downloadsFolder.path).sorted(), downloadsBefore)
        XCTAssertEqual(filesInOutput(), ["chosen.txt"])

        // The switch survives a relaunch, and off again goes back to the folder.
        settingsWindow.orderOut(nil)
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertTrue(AereSettings.shared.askWhereToSaveDownloads, "The switch survives a relaunch")
        let again = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        XCTAssertTrue(again.askDownloadsToggle.isOn)
        AereSettings.shared.setAskWhereToSaveDownloads(false)
        let relaunched = try self.engine
        relaunched.savePanelResponder = { _ in XCTFail("No panel when the switch is off"); return nil }
        try self.browser.openTab(url: fixtureURL("/download/sample.txt"))
        let backToFolder = await waitUntil { relaunched.downloads.items.first?.status == .finished }
        XCTAssertTrue(backToFolder, "Off again: straight to the Downloads folder")
        XCTAssertEqual(relaunched.downloads.items.first?.destination?.deletingLastPathComponent().standardizedFileURL,
                       AereAppController.shared.launchOptions.downloadsDirectory.standardizedFileURL)
        XCTAssertEqual(relaunched.savePanelRequests.count, 0)
    }

    // MARK: 9. Ask where to save: replacing a file

    /// "Ask where to save" with a file chosen to replace: the old file survives a download that fails mid-stream
    /// or is cancelled from the list (no partial file left), and is replaced only when the download finishes; a
    /// folder chosen as the destination is never deleted; two downloads to the same path get two whole files.
    func caseAskWhereToSaveKeepsTheReplacedFileUntilTheDownloadSucceeds() async throws {
        try freshOutputFolder()
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        let downloads = engine.downloads
        AereSettings.shared.setAskWhereToSaveDownloads(true)
        let keep = outputFolder.appendingPathComponent("keep.bin")
        try Data("OLD CONTENT".utf8).write(to: keep)
        answerPanels(engine) { _ in "keep.bin" }

        // Fails mid-stream: the old file is back, no partial left.
        browser.openTab(url: fixtureURL("/qa/fail.bin"))
        let failed = await waitUntil(timeout: 15) {
            if case .failed = downloads.items.last?.status { return true } else { return false }
        }
        XCTAssertTrue(failed, "The truncated download fails (got \(String(describing: downloads.items.last?.status)))")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(try? String(contentsOf: keep, encoding: .utf8), "OLD CONTENT", "A failed download keeps the file it would replace")
        XCTAssertEqual(files(), ["keep.bin"], "No partial or backup file left beside it")

        // Cancelled from the list mid-stream: the old file is back too.
        browser.openTab(url: fixtureURL("/qa/good.bin?slow=1"))
        let running = await waitUntil(timeout: 10) {
            downloads.items.last?.status == .inProgress && downloads.items.last?.destination?.lastPathComponent == "keep.bin"
                && (downloads.items.last?.progress ?? 0) > 0
        }
        XCTAssertTrue(running)
        downloads.cancel(try XCTUnwrap(downloads.items.last))
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(try? String(contentsOf: keep, encoding: .utf8), "OLD CONTENT", "A cancelled download keeps the file it would replace")
        XCTAssertEqual(files(), ["keep.bin"])

        // Finishes: replaced.
        browser.openTab(url: fixtureURL("/qa/good.bin"))
        let finished = await waitUntil(timeout: 10) { downloads.items.last?.status == .finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(try Data(contentsOf: keep), Self.goodBody, "A finished download replaces the file")
        XCTAssertEqual(files(), ["keep.bin"])

        // A folder chosen as the destination is never removed.
        let folder = outputFolder.appendingPathComponent("folder.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: folder.appendingPathComponent("precious.txt"))
        answerPanels(engine) { _ in "folder.bin" }
        let rowsBeforeFolder = downloads.items.count
        browser.openTab(url: fixtureURL("/qa/good.bin"))
        let settled = await waitUntil(timeout: 10) {
            downloads.items.count == rowsBeforeFolder + 1 && downloads.items.last.map { $0.status != .inProgress } ?? false
        }
        XCTAssertTrue(settled)
        XCTAssertEqual(files(in: folder), ["precious.txt"], "The folder and its contents are untouched")
        print("M12BQA-METRIC folder-destination status=\(String(describing: downloads.items.last?.status)) file=\(downloads.items.last?.destination?.lastPathComponent ?? "-")")

        // Two downloads at once to the same chosen path: two whole files.
        answerPanels(engine) { _ in "same.bin" }
        let finishedBefore = downloads.items.filter { $0.status == .finished }.count
        browser.openTab(url: fixtureURL("/qa/good.bin?slow=1"))
        browser.openTab(url: fixtureURL("/qa/good.bin?slow=1"))
        let both = await waitUntil(timeout: 20) { downloads.items.filter { $0.status == .finished }.count == finishedBefore + 2 }
        XCTAssertTrue(both, "Both finish: \(downloads.items.suffix(2).map { "\($0.filename) \($0.status)" })")
        let same = files().filter { $0.hasPrefix("same") }
        XCTAssertEqual(same, ["same (2).bin", "same.bin"])
        for name in same {
            XCTAssertEqual(try Data(contentsOf: outputFolder.appendingPathComponent(name)), Self.goodBody, "\(name) is whole")
        }
        AereSettings.shared.setAskWhereToSaveDownloads(false)
    }

    // MARK: 10. Ask where to save: pending panels, the switch, incognito

    /// A download panel still open when the switch is turned off saves where it is answered, and the next download
    /// asks nothing; a Save Page As panel and a download panel open together are answered out of order; in an
    /// incognito window the panel asks too and the row stays out of the normal window's list.
    func caseAskWhereToSavePendingPanelsTheSwitchAndIncognito() async throws {
        try freshOutputFolder()
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        let downloads = engine.downloads
        let downloadsFolder = AereAppController.shared.launchOptions.downloadsDirectory
        _ = try await openTabAndWait(qaArticleURL("Pending Page"))
        AereSettings.shared.setAskWhereToSaveDownloads(true)
        var pending: [(request: SavePanelRequest, answer: @MainActor (URL?) -> Void)] = []
        engine.savePanelDeferredResponder = { request, answer in pending.append((request, answer)) }

        // A download panel and a Save Page As panel open together.
        browser.openTab(url: fixtureURL("/qa/good.bin"))
        let asked = await waitUntil(timeout: 10) { pending.count == 1 }
        XCTAssertTrue(asked)
        XCTAssertEqual(pending.first?.request.purpose, .download)
        let downloadRow = try XCTUnwrap(downloads.items.last)
        XCTAssertEqual(downloadRow.status, .inProgress)
        // The sidebar item's title follows the page's a moment after the load (waited for, not assumed).
        _ = await waitUntil(timeout: 5) { browser.workspace.todayItems(in: browser.currentSpace).contains { $0.title == "Pending Page" } }
        let pageTab = try XCTUnwrap(browser.workspace.todayItems(in: browser.currentSpace).first { $0.title == "Pending Page" },
                                    "Today: \(browser.workspace.todayItems(in: browser.currentSpace).map(\.title))")
        browser.selectTab(id: pageTab.id)
        browser.savePageAs()
        XCTAssertEqual(pending.count, 2)
        XCTAssertEqual(pending.last?.request.purpose, .webArchive)

        // The switch goes off while the download's panel is open.
        AereSettings.shared.setAskWhereToSaveDownloads(false)
        let count = browser.pageOutputCount
        let pagePanel = pending.removeLast()
        pagePanel.answer(outputFolder.appendingPathComponent("page.webarchive"))
        let pageOutcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(pageOutcome, .saved(outputFolder.appendingPathComponent("page.webarchive")))
        let downloadPanel = pending.removeLast()
        downloadPanel.answer(outputFolder.appendingPathComponent("late.bin"))
        let landed = await waitUntil(timeout: 10) { downloadRow.status == .finished }
        XCTAssertTrue(landed, "The open panel's answer still counts (\(downloadRow.status))")
        XCTAssertEqual(try Data(contentsOf: outputFolder.appendingPathComponent("late.bin")), Self.goodBody)

        // Off now: no panel, the Downloads folder.
        browser.openTab(url: fixtureURL("/qa/good.bin"))
        let plain = await waitUntil(timeout: 10) { downloads.items.last?.status == .finished && downloads.items.last !== downloadRow }
        XCTAssertTrue(plain)
        XCTAssertTrue(pending.isEmpty, "No panel once the switch is off")
        XCTAssertEqual(downloads.items.last?.destination?.deletingLastPathComponent().standardizedFileURL,
                       downloadsFolder.standardizedFileURL)

        // Cancelling a download from the list while its panel is still open, then answering the panel: no file.
        AereSettings.shared.setAskWhereToSaveDownloads(true)
        browser.openTab(url: fixtureURL("/qa/good.bin"))
        _ = await waitUntil(timeout: 10) { pending.count == 1 }
        let orphan = try XCTUnwrap(downloads.items.last)
        downloads.cancel(orphan)
        pending.removeFirst().answer(outputFolder.appendingPathComponent("orphan.bin"))
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputFolder.appendingPathComponent("orphan.bin").path),
                       "A download cancelled while its panel was open writes nothing")
        XCTAssertFalse(downloads.items.contains { $0.status == .inProgress })

        // Incognito: the panel asks, the row is private and only listed there.
        answerPanels(engine) { _ in "private.bin" }
        let incognito = AereAppController.shared.openIncognitoWindow()
        let rowsBefore = downloads.items.count
        incognito.openTab(url: fixtureURL("/qa/good.bin"))
        let privateDone = await waitUntil(timeout: 10) { downloads.items.count == rowsBefore + 1 && downloads.items.last?.status == .finished }
        XCTAssertTrue(privateDone)
        XCTAssertEqual(engine.savePanelRequests.last?.purpose, .download)
        XCTAssertEqual(downloads.items.last?.isPrivate, true)
        XCTAssertEqual(try Data(contentsOf: outputFolder.appendingPathComponent("private.bin")), Self.goodBody)
        let normalList = DownloadsListModelProbe.visibleInNormalWindow(downloads)
        XCTAssertFalse(normalList.contains { $0.isPrivate }, "The normal window doesn't list the incognito download")
        incognito.window?.close()
        _ = await waitUntil(timeout: 5) { !downloads.items.contains { $0.isPrivate } }
        XCTAssertFalse(downloads.items.contains { $0.isPrivate }, "Closing the incognito window drops its rows")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputFolder.appendingPathComponent("private.bin").path),
                      "…but the file the user saved stays")
        AereSettings.shared.setAskWhereToSaveDownloads(false)
    }

    /// Incognito Split Peek And Little Arc Targets. Merged cases, run in order (each starts its own session):
    ///  - PrintSaveSmokeE2ETests.testIncognitoPrintsAndSavesWithoutRecordingHistory (caseIncognitoPrintsAndSavesWithoutRecordingHistory)
    ///  - AdversarialPrintSaveE2ETests.testSplitPeekLittleArcAndIncognitoTargets (caseSplitPeekLittleArcAndIncognitoTargets)
    /// Guards lessons: #496 #612.
    func testIncognitoSplitPeekAndLittleArcTargets() async throws {
        try await scenario("PrintSaveSmokeE2ETests.testIncognitoPrintsAndSavesWithoutRecordingHistory (#612)") { try await caseIncognitoPrintsAndSavesWithoutRecordingHistory() }
        try await scenario("AdversarialPrintSaveE2ETests.testSplitPeekLittleArcAndIncognitoTargets") { try await caseSplitPeekLittleArcAndIncognitoTargets() }
    }

    // MARK: Incognito

    /// An incognito window prints, exports and saves the page (the Command Bar offers only those commands there),
    /// and nothing reaches any history.
    func caseIncognitoPrintsAndSavesWithoutRecordingHistory() async throws {
        try freshOutputFolder()
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerArticle()
        let browser = try browser
        let store = try XCTUnwrap(try workspace.store)
        let profileID = browser.currentSpace.profileID
        _ = try await openTabAndWait(articleURL("Normal Visit"))
        let recorded = await waitUntilAsync { await store.historyCount(profileID: profileID) == 1 }
        XCTAssertTrue(recorded)
        try answerPanels()

        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        // (Round 2) Plus "Lock Private Windows" while a private window is open and unlocked.
        XCTAssertEqual(incognito.availableCommands, AppCommand.pageCommands + AppCommand.windowCommands.filter { $0 != .tabsOnLeft } + [.checkForUpdates, .reportBug, .showLibrary, .showDownloads]
                       + (PrivateLockController.shared.hasUnlockedPrivateWindows ? [.lockPrivateWindows] : []),
                       "Incognito offers page and window commands, plus Check for Updates and Report a Bug (app-wide, record nothing) and "
                       + "the Library and Downloads (that window's downloads only, M14) (#612)")
        let tab = incognito.openTab(url: articleURL("Secret Page"))
        let loaded = await waitUntil(timeout: 10) { !tab.state.isLoading && tab.state.title == "Secret Page" }
        XCTAssertTrue(loaded)

        var count = incognito.pageOutputCount
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "p", modifierFlags: .command, keyCode: 35, in: privateWindow))
        var outcome = await waitForOutcome(after: count, in: incognito)
        XCTAssertEqual(outcome, .printed)
        count = incognito.pageOutputCount
        try runCommand("export as pdf", in: incognito)
        outcome = await waitForOutcome(after: count, in: incognito)
        XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent("Secret Page.pdf")))
        count = incognito.pageOutputCount
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "S", modifierFlags: [.command, .shift], keyCode: 1, in: privateWindow))
        outcome = await waitForOutcome(after: count, in: incognito)
        XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent("Secret Page.webarchive")))
        XCTAssertTrue(pdfText(outputFolder.appendingPathComponent("print-1.pdf"))?.text.contains("M12BLASTMARKER") == true)
        XCTAssertEqual(browser.lastPageOutput, nil, "The other window did nothing")

        try await Task.sleep(for: .milliseconds(500))
        let count1 = await store.historyCount(profileID: profileID)
        XCTAssertEqual(count1, 1, "Nothing from the incognito window reached history")
        let hits = await store.historyEntries(profileID: profileID, text: "Secret", limit: 10)
        XCTAssertTrue(hits.isEmpty)
        XCTAssertNil(incognito.workspace.store, "Incognito has no store")
        saveSnapshot(window: privateWindow, "m12b-incognito-saved")
        privateWindow.close()
    }

    // MARK: 11. Split View, Peek, Little Arc, incognito

    /// Split View prints the focused pane; an open Peek is exported instead of the tab under it; with a Little Arc
    /// panel open the main window's page is the one printed (documented); incognito printing/exporting records no
    /// history and adds no download rows.
    func caseSplitPeekLittleArcAndIncognitoTargets() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        answerPanels(engine)
        let left = try await openTabAndWait(qaArticleURL("Left Pane", tag: "LEFT"))
        let right = try await openTabAndWait(qaArticleURL("Right Pane", tag: "RIGHT"))
        browser.selectTab(id: left.id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(right.id), in: browser)
        _ = await waitUntil(timeout: 5) { Set(browser.displayedItemIDs) == [left.id, right.id] }
        XCTAssertEqual(Set(browser.displayedItemIDs), [left.id, right.id])

        for (paneIndex, expected) in [(0, left), (1, right)] {
            browser.focusPane(paneIndex)
            XCTAssertEqual(browser.selectedTabID, expected.id)
            let count = browser.pageOutputCount
            pressPrint(in: window)
            let outcome = await waitForOutcome(after: count, in: browser)
            XCTAssertEqual(outcome, .printed)
            XCTAssertEqual(engine.printRequests.last?.tabID, expected.id, "The focused pane \(paneIndex) is printed")
        }
        let printedLeft = try XCTUnwrap(pdf(outputFolder.appendingPathComponent("print-1.pdf")))
        XCTAssertTrue(printedLeft.text.contains("QALASTLEFT") && !printedLeft.text.contains("RIGHT"))

        // Peek over the split: the Peek's page.
        browser.showPeek(qaArticleURL("Peeked", tag: "PEEK"))
        let peekTab = try XCTUnwrap(browser.peek?.tab)
        _ = await waitForLoad(of: peekTab, title: "Peeked")
        var count = browser.pageOutputCount
        browser.exportPDF()
        var outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent("Peeked.pdf")))
        count = browser.pageOutputCount
        pressPrint(in: window)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(engine.printRequests.last?.tabID, peekTab.id, "⌘P with a Fold open prints the Fold")
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekCloseButton", in: window))
        _ = await waitUntil { browser.peek == nil }

        // Little Arc open: the menu's page commands act on the browser window's page.
        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: qaArticleURL("Little", tag: "LITTLE")))
        _ = await waitForLoad(of: littleArc.tab, title: "Little")
        count = browser.pageOutputCount
        AereAppController.shared.perform(.print)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        XCTAssertNotEqual(engine.printRequests.last?.tabID, littleArc.tab.id, "Paper Plane has no page commands (documented)")
        littleArc.window?.close()

        // Incognito: no history, no download rows.
        let store = try XCTUnwrap(try workspace.store)
        let profileID = browser.currentSpace.profileID
        let historyBefore = await store.historyCount(profileID: profileID)
        let rowsBefore = engine.downloads.items.count
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let secret = incognito.openTab(url: qaArticleURL("Secret QA", tag: "SECRET"))
        _ = await waitUntil(timeout: 10) { !secret.state.isLoading && secret.state.title == "Secret QA" }
        for action in [PageOutputAction.print, .exportPDF, .savePageAs] {
            let count = incognito.pageOutputCount
            switch action {
            case .print: pressPrint(in: privateWindow)
            case .exportPDF: incognito.exportPDF()
            case .savePageAs: pressSavePageAs(in: privateWindow)
            }
            let outcome = await waitForOutcome(after: count, in: incognito)
            XCTAssertNotNil(outcome)
            if case .refused = outcome { XCTFail("\(action) refused in incognito") }
        }
        try await Task.sleep(for: .milliseconds(500))
        let historyAfter = await store.historyCount(profileID: profileID)
        XCTAssertEqual(historyAfter, historyBefore, "Nothing reaches history")
        let hits = await store.historyEntries(profileID: profileID, text: "Secret", limit: 10)
        XCTAssertTrue(hits.isEmpty)
        XCTAssertEqual(engine.downloads.items.count, rowsBefore, "Page output adds no download rows")
        privateWindow.close()
    }

    /// Notice In Light And Dark And In ANarrow Window With The Find Bar. Merged cases, run in order (each starts its own session):
    ///  - PrintSaveSmokeE2ETests.testNoticeInLightAndDark (caseNoticeInLightAndDark)
    ///  - AdversarialPrintSaveE2ETests.testNoticeLayoutInANarrowWindowWithTheFindBarLightAndDark (caseNoticeLayoutInANarrowWindowWithTheFindBarLightAndDark)
    func testNoticeInLightAndDarkAndInANarrowWindowWithTheFindBar() async throws {
        try await scenario("PrintSaveSmokeE2ETests.testNoticeInLightAndDark") { try await caseNoticeInLightAndDark() }
        try await scenario("AdversarialPrintSaveE2ETests.testNoticeLayoutInANarrowWindowWithTheFindBarLightAndDark") { try await caseNoticeLayoutInANarrowWindowWithTheFindBarLightAndDark() }
    }

    // MARK: Look

    /// The notice in Light and Dark: inside the page card, the message not truncated, the face following the
    /// appearance.
    func caseNoticeInLightAndDark() async throws {
        try freshOutputFolder()
        for dark in [false, true] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            registerArticle()
            let browser = try browser
            _ = try await openTabAndWait(articleURL("Looks"))
            try answerPanels()
            let count = browser.pageOutputCount
            browser.exportPDF()
            _ = await waitForOutcome(after: count, in: browser)
            let view = try XCTUnwrap(notice(in: window))
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(view.isHidden)
            let card = browser.rootView.container.convert(browser.rootView.container.cardRect, to: browser.rootView)
            XCTAssertTrue(card.contains(view.frame), "The notice sits inside the page card")
            let label = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
            XCTAssertGreaterThanOrEqual(label.frame.width + 0.5, label.fittingSize.width, "The message fits")
            XCTAssertEqual(AereTheme.Swatch.isDark(view.effectiveAppearance), dark)
            await saveComposedSnapshot(window: window, "m12b-notice-saved-\(dark ? "dark" : "light")")
            view.show(PageOutputError.crashed.message(for: .exportPDF), kind: .problem)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(card.contains(view.frame))
            XCTAssertGreaterThanOrEqual(label.frame.width + 0.5, label.fittingSize.width, "The problem message fits")
            await saveComposedSnapshot(window: window, "m12b-notice-problem-\(dark ? "dark" : "light")")
        }
    }

    // MARK: 12. The notice

    /// The notice stays inside the page card in a narrow window, never overlaps the find bar or the zoom indicator,
    /// a new message replaces the old one (and its timer), and it hides itself; Light and Dark.
    func caseNoticeLayoutInANarrowWindowWithTheFindBarLightAndDark() async throws {
        try freshOutputFolder()
        for dark in [false, true] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            registerRoutes()
            let browser = try browser
            let engine = try engine
            answerPanels(engine)
            let frame = window.frame
            window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 640, height: 460), display: true)
            let longTitle = "A Very Long Article Title That Will Not Fit In A Narrow Window At All, Not Even Close"
            _ = try await openTabAndWait(qaArticleURL(longTitle))
            browser.showFind()
            browser.zoom(1)
            let count = browser.pageOutputCount
            browser.exportPDF()
            _ = await waitForOutcome(after: count, in: browser)
            window.contentView?.layoutSubtreeIfNeeded()
            let view = try XCTUnwrap(notice(in: window))
            XCTAssertFalse(view.isHidden)
            let root = browser.rootView
            let card = root.container.convert(root.container.cardRect, to: root)
            XCTAssertTrue(card.contains(view.frame), "Inside the page card at \(window.frame.size)")
            let find = try XCTUnwrap(root.findBar)
            XCTAssertFalse(view.frame.intersects(find.frame), "Doesn't overlap the find bar")
            XCTAssertTrue(card.contains(find.frame), "The find bar stays inside the card too (it spilled over the sidebar)")
            XCTAssertFalse(root.zoomIndicator.isHidden == false && view.frame.intersects(root.zoomIndicator.frame),
                           "Doesn't overlap the zoom indicator")
            let label = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
            XCTAssertTrue(view.bounds.contains(label.frame), "The label stays inside the notice")
            XCTAssertEqual(AereTheme.Swatch.isDark(view.effectiveAppearance), dark)
            await saveComposedSnapshot(window: window, "m12b-qa-notice-narrow-\(dark ? "dark" : "light")")

            // A refusal replaces the saved message, and its own timer runs from now.
            browser.deselectAll()
            pressPrint(in: window)
            XCTAssertEqual(view.message, PageOutputError.noPage.message(for: .print))
            XCTAssertEqual(view.kind, .problem)
            XCTAssertFalse(view.isHidden)
            // The timer behaviour (the older message's 4 s timer must not hide the newer one, which then hides on its
            // own) does not depend on the appearance, so it is proven once, in Light (it costs ~8 s); Dark checks
            // the layout, the appearance and the replacement above and below.
            if !dark {
                try await Task.sleep(for: .milliseconds(4200)) // the saved message's 4 s timer + 0.2 s
                XCTAssertFalse(view.isHidden, "The saved message's 4 s timer didn't hide the newer problem")
                let hidden = await waitUntil(timeout: 4) { view.isHidden }
                XCTAssertTrue(hidden, "The notice hides itself")
            }
            if !dark { await saveComposedSnapshot(window: window, "m12b-qa-notice-hidden-light") }
        }
    }

    // MARK: 4. Navigating, closing the tab, closing the window

    /// A tab that navigates while its long page is being exported never gives a PDF that mixes the two pages (or
    /// blank pages for the old one); closing the tab or a second window mid-export doesn't crash or hang, leaves the
    /// window free, and leaves either a whole PDF or nothing.
    func testExportWhileTheTabNavigatesOrClosesNeverMixesPages() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        answerPanels(engine) { _ in "nav-\(UUID().uuidString.prefix(6)).pdf" }

        for delay in [0, 30, 120, 300] {
            let tab = try await openTabAndWait(qaArticleURL("Navigator", paragraphs: 240, tag: "NAV"))
            let count = browser.pageOutputCount
            browser.exportPDF()
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            tab.load(qaArticleURL("Elsewhere", paragraphs: 2, tag: "ELSE"))
            let outcome = await waitForOutcome(after: count, in: browser)
            XCTAssertNotNil(outcome, "Delay \(delay): the export finished")
            XCTAssertFalse(browser.isSavingPage)
            switch outcome {
            case .saved(let url)?:
                let doc = try XCTUnwrap(pdf(url))
                let nav = occurrences("QAENDNAV", in: doc.text)
                let elsewhere = doc.text.contains("QAFIRSTELSE")
                print("M12BQA-METRIC navigate-mid-export delay=\(delay)ms pages=\(doc.pages) navParagraphs=\(nav) elsewhere=\(elsewhere)")
                XCTAssertTrue((nav == 240 && !elsewhere) || (nav == 0 && elsewhere && doc.pages == 1),
                              "Delay \(delay): one page or the other, whole — got \(nav) old paragraphs, new page \(elsewhere), \(doc.pages) pages")
                XCTAssertFalse(doc.pageTexts.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                               "Delay \(delay): no blank pages")
            case .refused(let error)?:
                print("M12BQA-METRIC navigate-mid-export delay=\(delay)ms refused=\(error)")
                XCTAssertEqual(error, .pageChanged)
                XCTAssertEqual(notice(in: window)?.message, "The page changed while it was being exported as a PDF. Try again.")
                XCTAssertEqual(notice(in: window)?.kind, .problem)
            default:
                XCTFail("Delay \(delay): \(String(describing: outcome))")
            }
            browser.closeTab(id: tab.id)
        }

        // Close the tab mid-export.
        let closing = try await openTabAndWait(qaArticleURL("Closing", paragraphs: 240, tag: "CLOSE"))
        var count = browser.pageOutputCount
        browser.exportPDF()
        try await Task.sleep(for: .milliseconds(40))
        browser.closeTab(id: closing.id)
        var outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertNotNil(outcome, "Closing the tab mid-export doesn't hang the window")
        if case .saved(let url)? = outcome {
            XCTAssertEqual(pdf(url).map { occurrences("QAENDCLOSE", in: $0.text) }, 240, "A saved file is whole")
        }
        print("M12BQA-METRIC close-tab-mid-export outcome=\(String(describing: outcome))")
        XCTAssertFalse(browser.isSavingPage)

        // Close a second window mid-export: no crash, the first window is free, no half-written file.
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow(urls: [qaArticleURL("Second", paragraphs: 240, tag: "SEC")]))
        let secondTab = try XCTUnwrap(second.selectedTab)
        _ = await waitForLoad(of: secondTab, title: "Second")
        let before = Set(files())
        second.exportPDF()
        XCTAssertTrue(second.isSavingPage)
        try await Task.sleep(for: .milliseconds(40))
        second.window?.close()
        // Closing the window mid-export leaves a whole PDF or nothing: wait until the folder stops changing (1 s of
        // quiet, at most 4 s) instead of a fixed 4 s.
        var lastFiles = Set(files()); var quietSince = Date()
        _ = await waitUntil(timeout: 4) {
            let now = Set(self.files())
            if now != lastFiles { lastFiles = now; quietSince = Date() }
            return Date().timeIntervalSince(quietSince) >= 1
        }
        let added = Set(files()).subtracting(before)
        for name in added {
            let doc = pdf(outputFolder.appendingPathComponent(name))
            XCTAssertNotNil(doc, "\(name) is a readable PDF (atomic write)")
            XCTAssertEqual(doc.map { occurrences("QAENDSEC", in: $0.text) }, 240, "\(name) is whole")
        }
        XCTAssertFalse(added.contains { $0.hasPrefix(".") }, "No temporary file left")
        print("M12BQA-METRIC close-window-mid-export files=\(added.sorted())")
        XCTAssertFalse(browser.isSavingPage)
        count = browser.pageOutputCount
        _ = try await openTabAndWait(qaArticleURL("After", tag: "AFTER"))
        browser.exportPDF()
        outcome = await waitForOutcome(after: count, in: browser)
        guard case .saved(let afterFile)? = outcome else { return XCTFail("The window exports again: \(String(describing: outcome))") }
        XCTAssertTrue(pdf(afterFile)?.text.contains("QALASTAFTER") == true)
    }
}
