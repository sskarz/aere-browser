//
//  LibraryDrawerTestSupport.swift
//  Aere BrowserE2ETests
//
//  (2026-12-14 Library drawer) The archive's old card (`aere.archiveDrawer`, rows `aere.archivedRow.<index>`) became
//  History's "Tabs you put away" in the Library drawer (rows `aere.libraryRow.history.<id>`, Restore
//  `aere.library.restore.<id>`). These helpers find the put-away rows by their position, newest first, as the old
//  card's indexes did.
//

@testable import Aere_Browser
import AppKit
import XCTest

extension AereE2ETestCase {
    /// The open Library drawer in `window`.
    func libraryDrawer(in window: NSWindow) -> LibraryCard? {
        driver.findView(identifier: "aere.libraryCard", in: window) as? LibraryCard
    }

    /// The `index`-th tab put away that the drawer lists (newest first).
    func archivedEntry(_ index: Int, in window: NSWindow) -> LibraryArchivedEntry? {
        guard let card = libraryDrawer(in: window), card.section == .history else { return nil }
        let entries = card.items.compactMap { item -> LibraryArchivedEntry? in
            if case .archived(let entry) = item { return entry }
            return nil
        }
        return entries.indices.contains(index) ? entries[index] : nil
    }

    /// Its row (built while in view).
    func archivedRow(_ index: Int, in window: NSWindow) -> LibraryRowView? {
        guard let entry = archivedEntry(index, in: window) else { return nil }
        window.contentView?.layoutSubtreeIfNeeded()
        return driver.findView(identifier: "aere.libraryRow.history.\(entry.id.uuidString)", in: window) as? LibraryRowView
    }

    /// Its second line ("Sketchbook · expires in 2 days").
    func archivedDetail(_ index: Int, in window: NSWindow) -> String? {
        archivedRow(index, in: window)?.detailLabel.stringValue
    }

    /// Presses its Restore pill.
    @discardableResult
    func pressArchivedRestore(_ index: Int, in window: NSWindow) -> Bool {
        guard let entry = archivedEntry(index, in: window) else { return false }
        window.contentView?.layoutSubtreeIfNeeded()
        return driver.pressElement(identifier: "aere.library.restore.\(entry.id.uuidString)", in: window)
    }

    /// + ▸ Archived Tabs, then waits for the first row put away.
    func openArchivedTabs(in window: NSWindow) async -> Bool {
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window)
                      && driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
        return await waitUntil { self.archivedRow(0, in: window) != nil }
    }
}

/// (2026-12-14) The Downloads card (`aere.downloadsPopover`, ids by file name) became the drawer's Downloads (ids by
/// download id). `downloadID(.row, "slow.bin")` names the drawer's control for the download shown as that name.
enum LibraryDownloadControl {
    case row, cancel, reveal, pause, resume, retry, remove, keepOriginal
}

extension AereE2ETestCase {
    func downloadID(_ control: LibraryDownloadControl, _ name: String) -> String {
        let items = AereAppController.shared.engine.downloads.items
        guard let item = items.last(where: { $0.displayName == name }) ?? items.last(where: { $0.filename == name }) else {
            return "aere.library.noDownloadNamed.\(name)"
        }
        let id = item.id.uuidString
        switch control {
        case .row: return "aere.libraryRow.downloads.\(id)"
        case .cancel: return "aere.libraryCancelButton.downloads.\(id)"
        case .reveal: return "aere.libraryRevealButton.downloads.\(id)"
        case .pause: return "aere.libraryPauseButton.downloads.\(id)"
        case .resume: return "aere.libraryResumeButton.downloads.\(id)"
        case .retry: return "aere.libraryRetryButton.downloads.\(id)"
        case .remove: return "aere.libraryRemoveButton.downloads.\(id)"
        case .keepOriginal: return "aere.library.download.keepOriginal.\(id)"
        }
    }
}
