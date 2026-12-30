//
//  DownloadRows.swift
//  Aere Browser
//
//  (2026-12-27) A download as a row: the same one in the Library's Downloads and in the recent downloads menu
//  (RecentDownloadsCard.swift), with the same buttons, right-click menu and file to drag out.
//

import AppKit
import Foundation

/// A card that lists this window's downloads.
@MainActor
protocol DownloadListCard: AnyObject {
    /// Something was just taken off the list or put back.
    func downloadsChanged()
}

@MainActor
enum DownloadRows {
    static let height: CGFloat = 58
    static let rowPrefix = "aere.libraryRow.downloads."

    /// Everything a row shows, so an observation that reads it runs again when any of it changes.
    static func signature(of items: [DownloadItem]) -> String {
        items.map { "\($0.id)|\($0.displayName)|\(LibraryFormat.status(of: $0))|\($0.canPause)\($0.canRetry)|\($0.destination?.path ?? "")|\($0.originalFilename ?? "")" }
            .joined(separator: "\n")
    }

    /// (Review) What calls for other rows. Progress alone doesn't (`update`): building every row again on each tick lost a
    /// click, a drag or a hover on another one.
    static func structure(of items: [DownloadItem]) -> String {
        items.map { "\($0.id)|\($0.displayName)|\($0.status)|\($0.canPause)\($0.canRetry)|\($0.destination?.path ?? "")" }
            .joined(separator: "\n")
    }

    /// The rows among `cells` say how far their downloads are.
    static func update(_ cells: [NSView], from items: [DownloadItem]) {
        let byID = Dictionary(items.map { (rowPrefix + $0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        for cell in cells {
            guard let row = cell as? LibraryRowView, let item = byID[row.identifier?.rawValue ?? ""] else { continue }
            row.detailLabel.stringValue = detail(item)
            if item.status == .inProgress { row.progressLine = max(0, item.progress) }
            row.setAccessibilityValue(LibraryFormat.status(of: item))
        }
    }

    /// What Return and ⌫ do on a row.
    static func keys(_ item: DownloadItem, actions: LibraryActions) -> ItemRowKeys {
        ItemRowKeys(open: item.status == .finished ? { actions.openDownload(item) } : nil,
                    delete: item.status.isActive ? nil : { actions.removeDownload(item) })
    }

    /// "1.2 MB · Done · 3:42 PM" (finished), "Downloading 42 % · 3:42 PM" (running).
    static func detail(_ item: DownloadItem, now: Date = Date()) -> String {
        var parts: [String] = []
        if item.status == .finished, let destination = item.destination,
           let size = (try? FileManager.default.attributesOfItem(atPath: destination.path))?[.size] as? NSNumber {
            parts.append(LibraryFormat.size(size.int64Value))
        }
        parts.append(LibraryFormat.state(of: item))
        parts.append(LibraryFormat.time(item.startedAt, now: now))
        return parts.joined(separator: " · ")
    }

    /// What takes a download away: its file goes along while it is the one that was saved. What the words promised holds: a file
    /// that is back in its place since stays.
    private static func remove(_ item: DownloadItem, actions: LibraryActions) -> (takesFile: Bool, label: String, run: () -> Void) {
        DownloadCenter.file(of: item) == .same
            ? (true, "Move to Trash", { actions.removeDownload(item) })
            : (false, "Remove from List", { actions.takeDownloadOffList(item) })
    }

    static func row(_ item: DownloadItem, actions: LibraryActions) -> LibraryRowView {
        let id = item.id.uuidString
        var buttons: [LibraryRowView.ButtonSpec] = []
        let remove = Self.remove(item, actions: actions)
        switch item.status {
        case .inProgress, .paused:
            // (Decisions 2026-12-13) Pause (running) / Resume (paused) beside Cancel.
            if item.canPause {
                buttons.append(.init(glyph: .pause, identifier: "aere.libraryPauseButton.downloads.\(id)", label: "Pause") {
                    actions.pauseDownload(item)
                })
            } else if item.status == .paused {
                buttons.append(.init(glyph: .play, identifier: "aere.libraryResumeButton.downloads.\(id)", label: "Resume") {
                    actions.resumeDownload(item)
                })
            }
            buttons.append(.init(glyph: .close, identifier: "aere.libraryCancelButton.downloads.\(id)", label: "Cancel Download") {
                actions.cancelDownload(item)
            })
        case .finished:
            if item.originalFilename != nil {
                buttons.append(.init(glyph: .undo, identifier: "aere.library.download.keepOriginal.\(id)", label: "Keep Original Name") {
                    actions.keepOriginalDownloadName(item)
                })
            }
            buttons.append(.init(glyph: .folder, identifier: "aere.libraryRevealButton.downloads.\(id)", label: "Show in Finder") {
                actions.revealDownload(item)
            })
            buttons.append(.init(glyph: .close, identifier: "aere.libraryRemoveButton.downloads.\(id)", label: remove.label, removesAtOnce: true, action: remove.run))
        default:
            // (Decisions 2026-12-13) A failed download that can be asked for again offers Try Again.
            if item.canRetry {
                buttons.append(.init(glyph: .reload, identifier: "aere.libraryRetryButton.downloads.\(id)", label: "Try Again") {
                    actions.retryDownload(item)
                })
            }
            buttons.append(.init(glyph: .close, identifier: "aere.libraryRemoveButton.downloads.\(id)", label: remove.label, removesAtOnce: true, action: remove.run))
        }
        let finished = item.status == .finished
        let row = LibraryRowView(identifier: rowPrefix + id, title: item.displayName, detail: detail(item),
                                 leading: FileTypeTagView(fileName: item.displayName, seed: AereTheme.seed(for: id)), buttons: buttons,
                                 primaryLabel: finished ? "Open" : "")
        if item.status == .inProgress {
            row.progressLine = max(0, item.progress)
        }
        row.isInert = !finished
        if finished {
            row.onPrimary = { actions.openDownload(item) }
            row.dragFileURL = item.destination
        }
        row.contextMenu = { menu(item, actions: actions) }
        // What the row says it is doing: "Finished", "Downloading… 42 %", "Paused — 42 %", "Cancelled", "Failed".
        row.setAccessibilityValue(LibraryFormat.status(of: item))
        return row
    }

    /// Right-click on a download. What it can't do in its state isn't there, except Open and Show in Finder (grey until the
    /// file is complete).
    static func menu(_ item: DownloadItem, actions: LibraryActions) -> NSMenu? {
        func id(_ name: String) -> String { "aere.library.menu.\(name)" }
        let finished = item.status == .finished
        var own: [ItemMenu.Entry] = [
            .action(.init("Show in Finder", id("reveal"), isEnabled: finished) { actions.revealDownload(item) }),
            .action(.init("Copy Download Link", id("copyLink"), isEnabled: LibraryCard.isWeb(item.sourceURL)) { actions.copyDownloadLink(item) }),
        ]
        if item.canPause { own.append(.action(.init("Pause", id("pause")) { actions.pauseDownload(item) })) }
        if item.status == .paused { own.append(.action(.init("Resume", id("resume")) { actions.resumeDownload(item) })) }
        if item.canRetry { own.append(.action(.init("Try Again", id("retry")) { actions.retryDownload(item) })) }
        if finished, item.originalFilename != nil {
            own.append(.action(.init("Keep Original Name", id("keepOriginalName")) { actions.keepOriginalDownloadName(item) }))
        }
        if item.status.isActive { own.append(.action(.init("Cancel Download", id("cancel")) { actions.cancelDownload(item) })) }
        var menu = ItemMenu(open: [.init("Open", id("open"), isEnabled: finished) { actions.openDownload(item) }], own: own)
        if !item.status.isActive {
            let remove = Self.remove(item, actions: actions)
            if remove.takesFile { menu.delete.append(.init("Remove from List Only", id("removeOnly")) { actions.takeDownloadOffList(item) }) }
            menu.delete.append(.init(remove.label, id(remove.takesFile ? "trash" : "remove"), remove.run))
        }
        return menu.build()
    }
}
