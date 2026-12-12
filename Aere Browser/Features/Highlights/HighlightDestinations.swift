//
//  HighlightDestinations.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) What a window does with highlights: the Edit Highlight card, this page's Highlights
//  card, Send to Note (a new note: the quote in italics, its note, then "— " and the page title linked to the page),
//  Add to Easel (a text card per highlight: the quote, then the page title and address; new, last used or a chosen
//  Easel, like the page clip), and opening a highlight from the Library (its tab, or a new one, scrolled to it once
//  the page has found it). Notes and Easels are refused in private windows.
//

import AppKit
import Foundation

extension BrowserWindowController {
    /// The page the Highlights actions act on: the Peek's page when a Peek is open, else the focused tab.
    var highlightsTargetTab: WebKitTab? { (peek?.tab ?? selectedTab) as? WebKitTab }

    // MARK: Entry points (Command Bar / menus)

    /// "Show Highlights" for the page on screen.
    static func showHighlights(in window: BrowserWindowController) {
        guard let tab = window.highlightsTargetTab else { return AereSound.beep() }
        window.showHighlights(for: tab)
    }

    /// "Highlight Selection" (yellow) for the page on screen.
    static func highlightSelection(in window: BrowserWindowController, color: HighlightColor = .yellow) {
        guard let tab = window.highlightsTargetTab else { return AereSound.beep() }
        HighlightsController.shared.highlightSelection(in: tab, color: color)
    }

    // MARK: Edit Highlight

    func showHighlightEditor(_ record: HighlightRecord) {
        commandBar.dismiss()
        let controller = HighlightsController.shared
        let card = HighlightEditCard(record: controller.record(record.id) ?? record)
        let id = record.id
        card.onColor = { color in
            guard var current = controller.record(id) else { return }
            current.color = color
            controller.update(current)
        }
        card.onNote = { note in
            guard var current = controller.record(id) else { return }
            current.note = note
            controller.update(current)
        }
        card.onRemove = { [weak self] in
            if let current = controller.record(id) { controller.remove(current) }
            self?.dismissOverlay()
        }
        card.onDone = { [weak self] in self?.dismissOverlay() }
        presentCard(card, .centered, identifier: "aere.highlightOverlay")
    }

    var highlightEditCard: HighlightEditCard? { rootView.overlay?.card as? HighlightEditCard }
    var highlightsCard: HighlightsCard? { rootView.overlay?.card as? HighlightsCard }

    // MARK: This page's highlights

    func showHighlights(for tab: WebKitTab) {
        commandBar.dismiss()
        let controller = HighlightsController.shared
        let state = controller.tabState(for: tab)
        let title = tab.state.displayTitle
        let card = HighlightsCard(pageTitle: title, isPrivate: isIncognito || tab.profile.isIncognito)
        let profileID = tab.profile.id
        let refresh = { [weak card, weak tab] in
            guard let card, let tab else { return }
            let state = controller.tabState(for: tab)
            guard let key = state.pageKey ?? tab.state.url.flatMap(HighlightPageKey.key(for:)) else {
                card.setContent([], placements: [:])
                return
            }
            let records = controller.loadedRecords(profileID: profileID, pageKey: key)
            var placements: [UUID: HighlightPlacement] = [:]
            for record in records {
                placements[record.id] = state.found.contains(record.id) ? .found
                    : state.missing.contains(record.id) ? .missing : .pending
            }
            card.setContent(records, placements: placements)
        }
        card.actions.jump = { [weak self, weak tab] record in
            guard let self, let tab else { return }
            self.dismissOverlay()
            controller.scroll(tab: tab, to: record.id)
        }
        card.actions.edit = { [weak self] record in self?.showHighlightEditor(record) }
        card.actions.remove = { record in controller.remove(record) }
        card.actions.sendToNote = { [weak self, weak card] records in
            guard let self else { return }
            if let title = self.sendHighlightsToNote(records) {
                card?.setNotice("Sent to the note “\(title)” in Today.")
            } else {
                card?.setNotice("Notes aren't available in private windows.")
            }
        }
        card.actions.addToEasel = { [weak self, weak card] records, target in
            guard let self else { return }
            if let title = self.addHighlightsToEasel(records, into: target) {
                card?.setNotice(records.count == 1 ? "Added to the Sketchbook “\(title)”." : "Added \(records.count) highlights to the Sketchbook “\(title)”.")
            } else {
                card?.setNotice("Sketchbooks aren't available in private windows.")
            }
        }
        card.actions.easels = { [weak self] in
            guard let self else { return [] }
            return self.workspace.items.values.filter { $0.kind == .easel && $0.spaceID == self.currentSpaceID }
                .sorted { $0.lastActiveAt > $1.lastActiveAt }.map { (title: $0.title, id: $0.id) }
        }
        let token = controller.addObserver { refresh() }
        card.onDismissed = { controller.removeObserver(token) }
        refresh()
        // The page's list may not be loaded yet (a page with no hello yet): load it, then show it.
        if let key = state.pageKey ?? tab.state.url.flatMap(HighlightPageKey.key(for:)) {
            Task { _ = await controller.records(profile: tab.profile, pageKey: key); refresh() }
        }
        presentCard(card, .centered, identifier: "aere.highlightsOverlay")
    }

    // MARK: Send to Note

    /// Makes a new note in Today from the highlights (in their order) and returns its title; nil in a private window.
    @discardableResult
    func sendHighlightsToNote(_ records: [HighlightRecord]) -> String? {
        guard !isIncognito, !records.isEmpty, !records.contains(where: { $0.profileID != currentSpace.profileID }) else {
            if isIncognito { refusedNoteRequests += 1 }
            AereSound.beep()
            return nil
        }
        guard let item = workspace.newNote(in: currentSpace) else { return nil }
        let document = Self.noteDocument(for: records)
        workspace.updateNote(item.id, document: document)
        workspace.noteActivity(item.id)
        reloadSidebar()
        return document.title
    }

    /// One highlight: the quote, its note, the source. Several (one page): the page title as a heading, then each
    /// quote with its note, then the source once.
    nonisolated static func noteDocument(for records: [HighlightRecord]) -> NoteDocument {
        typealias Block = NoteDocument.Block
        typealias Run = NoteDocument.Run
        var blocks: [Block] = []
        let pages = Dictionary(grouping: records, by: \.pageKey)
        let several = records.count > 1
        if several, let first = records.first {
            blocks.append(Block(kind: .h2, runs: [Run(text: first.pageTitle.isEmpty ? "Highlights" : "Highlights: \(first.pageTitle)")]))
        }
        var seenPages: [String] = []
        for record in records {
            blocks.append(Block(runs: [Run(text: "“\(record.oneLine)”", italic: true)]))
            if !record.note.isEmpty {
                for line in record.note.split(whereSeparator: \.isNewline) { blocks.append(Block(runs: [Run(text: String(line))])) }
            }
            if !several { blocks.append(source(record)) }
            if !seenPages.contains(record.pageKey) { seenPages.append(record.pageKey) }
        }
        if several {
            for key in seenPages { if let record = pages[key]?.first { blocks.append(source(record)) } }
        }
        return NoteDocument(blocks: blocks)
    }

    private nonisolated static func source(_ record: HighlightRecord) -> NoteDocument.Block {
        let title = record.pageTitle.isEmpty ? (record.host.isEmpty ? record.url : record.host) : record.pageTitle
        return NoteDocument.Block(runs: [NoteDocument.Run(text: "— "), NoteDocument.Run(text: title, link: record.url)])
    }

    // MARK: Add to Easel

    /// Adds a text card per highlight to an Easel of this Space (new, last used or chosen) and returns its title;
    /// nil in a private window or for an Easel that is gone.
    @discardableResult
    func addHighlightsToEasel(_ records: [HighlightRecord], into target: EaselClipTarget = .lastUsed) -> String? {
        guard !isIncognito, !records.isEmpty else {
            AereSound.beep()
            return nil
        }
        let easel: SidebarItem
        switch target {
        case .easel(let id):
            guard let chosen = workspace.items[id], chosen.kind == .easel else {
                AereSound.beep()
                return nil
            }
            easel = chosen
        case .newEasel:
            easel = workspace.newEasel(in: currentSpace)
        case .lastUsed:
            easel = workspace.lastUsedEasel(in: currentSpace) ?? workspace.newEasel(in: currentSpace)
        }
        var document = easelCanvases[easel.id]?.document ?? workspace.easelDocument(easel.id)
        // Quotes stack in a column at the left, below the text cards already there.
        let size = EaselTextCardView.size
        let lowest = document.texts.filter { $0.x < 240 }.map { $0.y + ($0.height ?? Double(size.height)) }.max() ?? 4
        var y = lowest + 20
        for record in records {
            let title = record.pageTitle.isEmpty ? record.host : record.pageTitle
            let text = "“\(record.oneLine)”\n\n— \(title)\n\(record.url)"
            let height = max(Double(size.height), min(320, 60 + Double(text.count) / 30 * 16))
            document.texts.append(.init(x: 24, y: y, text: text, width: 220, height: height))
            y += height + 20
        }
        if let canvas = easelCanvases[easel.id] {
            canvas.setDocument(document)
        } else {
            workspace.updateEasel(easel.id, document: document)
        }
        workspace.noteActivity(easel.id)
        reloadSidebar()
        return easel.title
    }

    // MARK: Opening one (the Library)

    /// Its page's tab in this Space if one is open (selected), else a new tab; scrolled to it once found.
    func openHighlight(_ record: HighlightRecord) {
        guard let url = record.pageURL else { return AereSound.beep() }
        let controller = HighlightsController.shared
        let match = workspace.visibleTabItems(in: currentSpace).first { item in
            item.kind == .tab && (item.tab?.state.url ?? item.url).flatMap(HighlightPageKey.key(for:)) == record.pageKey
        }
        dismissOverlay()
        if let match {
            selectTab(id: match.id)
            if let tab = workspace.items[match.id]?.tab as? WebKitTab { controller.scroll(tab: tab, to: record.id) }
        } else if let tab = openTab(url: url) as? WebKitTab {
            controller.tabState(for: tab).pendingScroll = record.id
        }
    }
}
