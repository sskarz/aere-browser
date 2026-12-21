//
//  LinkPreviewController.swift
//  Aere Browser
//
//  (M16d) One per browser window: ⇧-hover link previews (Arc's "5-second previews") and the link menu's "Preview Link".
//    • The hover comes from WebKit's private UI-delegate callback (native events; a page can't fake it). The pointer
//      must rest on the SAME link for `hoverDelay` (0.6 s) with ⇧ held (and no other modifier); moving to another
//      link or off the link, or releasing ⇧ before the card is up, cancels it (the fetch and the model request too).
//    • AI off, the feature off, Apple Intelligence unavailable or an incognito window: the hover does nothing at all (no
//      fetch, no card). "Preview Link" in the context menu shows the reason in the card instead (`aere.aiNotice`).
//    • The card closes on Esc, on a click anywhere else, when its tab goes, or `closeDelay` (0.3 s) after the pointer
//      has left both the link and the card.
//  Test hooks: `hoverDelay`, `closeDelay`, `holdsTimers` (+ `fireHoverTimer()` / `fireCloseTimer()`); reset them in
//  tearDown. Timers exist only while a hover or a close is pending.
//

import AppKit
import Foundation

@MainActor
final class LinkPreviewController {
    static var hoverDelay: TimeInterval = 0.6
    static var closeDelay: TimeInterval = 0.3
    /// Tests: the delay timers don't run on their own; call `fireHoverTimer()` / `fireCloseTimer()`.
    static var holdsTimers = false

    private(set) weak var browser: BrowserWindowController?
    let service = LinkPreviewService()

    private(set) var card: LinkPreviewCardView?
    /// The link the pointer is on right now (nil: no link), and the tab it is in.
    private(set) var hoveredURL: URL?
    private(set) var hoveredTabID: UUID?
    private var shiftHeld = false
    private var otherModifiers = false
    private var hoverTimer: Task<Void, Never>?
    private var closeTimer: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var pointerInCard = false
    /// Every card shown / closed (tests).
    private(set) var shownCount = 0
    private(set) var closedCount = 0
    /// Previews started (a model or fetch request was begun), and previews cancelled before they finished.
    private(set) var startedCount = 0
    private(set) var cancelledCount = 0
    /// The tab (by id) whose link the card shows.
    private(set) var cardTabID: UUID?

    init(browser: BrowserWindowController) {
        self.browser = browser
        service.openPageText = { [weak self] url in await self?.textOfOpenTab(showing: url) }
    }

    var isHoverPending: Bool { hoverTimer != nil }
    var isClosePending: Bool { closeTimer != nil }

    // MARK: Events from the page

    /// WebKit says the pointer is over `url` (nil: over no link) with these modifiers, in tab `tabID`.
    func linkHover(_ url: URL?, flags: NSEvent.ModifierFlags, tabID: UUID) {
        updateModifiers(flags)
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            if hoveredURL != nil || hoveredTabID == tabID { linkLeft() }
            return
        }
        // (M16d QA) A link to the page the tab already shows (an in-page "#anchor" link) has nothing to preview.
        if let shown = browser?.workspace.items[tabID]?.tab?.state.url,
           LinkPreviewService.key(for: shown) == LinkPreviewService.key(for: url) {
            if hoveredURL != nil || hoveredTabID == tabID { linkLeft() }
            return
        }
        if hoveredURL == url, hoveredTabID == tabID { evaluate(); return }
        // A different link: the old pending hover and an unfinished preview of the old one end.
        if hoveredURL != nil, hoveredURL != url { cancelPendingHover(cancelsPreview: true) }
        hoveredURL = url
        hoveredTabID = tabID
        closeTimer?.cancel(); closeTimer = nil
        evaluate()
        // (M16d QA) The pointer went straight from the link a card shows to another link (no gap between them): that card
        // is for a link the pointer has left, so its close delay starts now (it used to stay up until Esc or a click).
        if let card, card.url != url { scheduleClose() }
    }

    /// The modifier keys changed while the pointer rests (⇧ pressed or released).
    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        updateModifiers(flags)
        evaluate()
    }

    private func updateModifiers(_ flags: NSEvent.ModifierFlags) {
        let relevant = flags.intersection([.shift, .command, .option, .control])
        shiftHeld = relevant.contains(.shift)
        otherModifiers = !relevant.subtracting(.shift).isEmpty
    }

    private var isEligible: Bool {
        guard let browser, !browser.isIncognito, hoveredURL != nil else { return false }
        // The hover is silent whenever the preview couldn't be made (no notice for a gesture the user didn't ask for
        // with a menu).
        return service.refusal(isIncognito: false) == nil
    }

    private func evaluate() {
        guard let url = hoveredURL else { return }
        // A card for this link is already up (or coming): ⇧ no longer matters.
        if card?.url == url { return }
        guard shiftHeld, !otherModifiers, isEligible else {
            cancelPendingHover(cancelsPreview: false)
            return
        }
        guard hoverTimer == nil else { return }
        if Self.holdsTimers {
            hoverTimer = Task {}  // a marker; `fireHoverTimer()` does the work
            return
        }
        let delay = Self.hoverDelay
        hoverTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.fireHoverTimer()
        }
    }

    /// The hover delay has passed (tests call it with `holdsTimers`).
    func fireHoverTimer() {
        hoverTimer?.cancel()
        hoverTimer = nil
        guard let url = hoveredURL, shiftHeld, !otherModifiers, isEligible else { return }
        show(url, tabID: hoveredTabID)
    }

    /// The pointer left the link.
    func linkLeft() {
        let hadLink = hoveredURL != nil
        hoveredURL = nil
        hoveredTabID = nil
        cancelPendingHover(cancelsPreview: true)
        if hadLink || card != nil { scheduleClose() }
    }

    private func cancelPendingHover(cancelsPreview: Bool) {
        hoverTimer?.cancel()
        hoverTimer = nil
        // A preview still being made for a link the pointer has left stops (its fetch and model request end); a card
        // that already shows a result stays until the close timer.
        if cancelsPreview, let task = previewTask, case .loading? = card?.content {
            task.cancel()
            previewTask = nil
            cancelledCount += 1
        }
    }

    // MARK: Menu

    /// "Preview Link" from the link's context menu: a card at once, with the notice when AI can't run.
    func previewFromMenu(_ url: URL, tabID: UUID?) {
        guard let browser, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        hoveredURL = url
        hoveredTabID = tabID
        hoverTimer?.cancel(); hoverTimer = nil
        closeTimer?.cancel(); closeTimer = nil
        if let failure = service.refusal(isIncognito: browser.isIncognito) {
            presentCard(for: url, tabID: tabID)
            card?.apply(.notice(failure))
            relayoutCard()
            return
        }
        show(url, tabID: tabID)
    }

    // MARK: Card

    private func show(_ url: URL, tabID: UUID?) {
        guard browser != nil else { return }
        if card?.url == url { return }
        presentCard(for: url, tabID: tabID)
        startedCount += 1
        let isIncognito = browser?.isIncognito ?? true
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            guard let self else { return }
            let state = await self.service.preview(for: url, isIncognito: isIncognito)
            guard !Task.isCancelled, let card = self.card, card.url == url else { return }
            self.previewTask = nil
            switch state {
            case .ready(let content):
                card.apply(.ready(content))
                self.browser?.noteMove(.preview)
            case .needsPeek(let title): card.apply(.needsPeek(title: title))
            case .refused(let why): card.apply(.refused(why))
            case .failed(let code): card.apply(.failed(code))
            case .unavailable(let failure):
                if AINotice.content(for: failure) != nil { card.apply(.notice(failure)) } else { self.dismiss() }
            }
            self.relayoutCard()
        }
    }

    private func presentCard(for url: URL, tabID: UUID?) {
        guard let browser, let window = browser.window else { return }
        dismiss()
        let card = LinkPreviewCardView(url: url)
        card.onPeek = { [weak self] in self?.openInPeek() }
        card.onOpen = { [weak self] in self?.openInTab() }
        card.onPointerChange = { [weak self] inside in
            guard let self else { return }
            self.pointerInCard = inside
            if inside { self.closeTimer?.cancel(); self.closeTimer = nil } else if self.hoveredURL != url { self.scheduleClose() }
        }
        self.card = card
        cardTabID = tabID
        shownCount += 1
        let root = browser.rootView
        root.addSubview(card)
        let pointer = root.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        place(card, near: pointer, in: root)
    }

    private func relayoutCard() {
        guard let card, let root = card.superview else { return }
        let pointer = NSPoint(x: card.frame.minX - 14, y: root.isFlipped ? card.frame.minY - 18 : card.frame.maxY + 18)
        place(card, near: pointer, in: root)
        card.needsLayout = true
        card.needsDisplay = true
    }

    /// Below-right of the pointer when it fits, else above / left of it; always inside the window.
    private func place(_ card: LinkPreviewCardView, near pointer: NSPoint, in root: NSView) {
        let size = card.frame.size
        let margin: CGFloat = 8
        let bounds = root.bounds.insetBy(dx: margin, dy: margin)
        var x = pointer.x + 14
        if x + size.width > bounds.maxX { x = pointer.x - 14 - size.width }
        x = min(max(bounds.minX, x), max(bounds.minX, bounds.maxX - size.width))
        var y: CGFloat
        if root.isFlipped {
            y = pointer.y + 18
            if y + size.height > bounds.maxY { y = pointer.y - 18 - size.height }
            y = min(max(bounds.minY, y), max(bounds.minY, bounds.maxY - size.height))
        } else {
            y = pointer.y - 18 - size.height
            if y < bounds.minY { y = pointer.y + 18 }
            y = min(max(bounds.minY, y), max(bounds.minY, bounds.maxY - size.height))
        }
        card.frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    func dismiss() {
        hoverTimer?.cancel(); hoverTimer = nil
        closeTimer?.cancel(); closeTimer = nil
        if let task = previewTask {
            task.cancel()
            previewTask = nil
            if case .loading? = card?.content { cancelledCount += 1 }
        }
        guard let card else { return }
        card.removeFromSuperview()
        self.card = nil
        cardTabID = nil
        pointerInCard = false
        closedCount += 1
    }

    private func scheduleClose() {
        guard card != nil, !pointerInCard else { return }
        closeTimer?.cancel()
        if Self.holdsTimers {
            closeTimer = Task {}
            return
        }
        let delay = Self.closeDelay
        closeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.fireCloseTimer()
        }
    }

    /// The close delay has passed.
    func fireCloseTimer() {
        closeTimer?.cancel()
        closeTimer = nil
        guard !pointerInCard, hoveredURL == nil || hoveredURL != card?.url else { return }
        dismiss()
    }

    // MARK: Window events

    /// Esc: closes the card (true when there was one).
    func dismissOnEscape() -> Bool {
        guard card != nil else { return false }
        dismiss()
        return true
    }

    /// A click in the window: anywhere but the card closes it.
    func mouseDown(at windowPoint: NSPoint) {
        guard let card, let root = card.superview else { return }
        let local = root.convert(windowPoint, from: nil)
        if !card.frame.contains(local) { dismiss() }
    }

    /// The window's selection or Space changed: a card whose tab is no longer on screen goes.
    func selectionDidChange() {
        guard card != nil else {
            hoverTimer?.cancel(); hoverTimer = nil
            return
        }
        if let id = cardTabID, browser?.displayedItemIDs.contains(id) != true { dismiss() }
        if let id = hoveredTabID, browser?.displayedItemIDs.contains(id) != true {
            hoveredURL = nil
            hoveredTabID = nil
        }
    }

    // MARK: Buttons

    private func openInPeek() {
        guard let url = card?.url, let browser else { return }
        dismiss()
        browser.showPeek(url, from: cardTabID)
    }

    private func openInTab() {
        guard let url = card?.url, let browser else { return }
        dismiss()
        browser.openTab(url: url)
    }

    // MARK: Open tab text

    /// The text of a tab in this window's workspace that already shows `url` (never fetched twice).
    private func textOfOpenTab(showing url: URL) async -> OpenPageText? {
        guard let browser else { return nil }
        let wanted = LinkPreviewService.key(for: url)
        for item in browser.workspace.items.values {
            guard let tab = item.tab as? WebKitTab, tab.isLoaded, let current = tab.state.url,
                  LinkPreviewService.key(for: current) == wanted else { continue }
            if let text = await tab.pageTextForPreview() { return text }
        }
        return nil
    }
}

// MARK: - Reading an open tab

extension WebKitTab {
    /// The readable text of this page for a link preview of itself: Reader's article text (rendered, non-furniture),
    /// else the page's visible text. Form values are never read. Capped at 12,000 characters.
    func pageTextForPreview() async -> OpenPageText? {
        guard isLoaded, !isClosed else { return nil }
        let reader: ReaderContent? = await withCheckedContinuation { continuation in
            extractReaderContent { continuation.resume(returning: $0) }
        }
        let language = await evaluateInAereWorld("return (document.documentElement.lang || '').toLowerCase().slice(0, 16);") as? String
        if let reader, !reader.blocks.isEmpty {
            let text = reader.blocks.map(\.text).joined(separator: "\n")
            return OpenPageText(title: reader.title, text: String(text.prefix(12_000)), language: language?.isEmpty == false ? language : nil)
        }
        let raw = await evaluateInAereWorld("""
            const root = document.querySelector('article, main, [role="main"]') || document.body;
            return { title: document.title || '', text: root ? (root.innerText || '').slice(0, 14000) : '' };
            """) as? [String: Any]
        guard let raw, let text = raw["text"] as? String else { return nil }
        let clean = HTMLTextExtractor.sanitized(text)
        guard !clean.isEmpty else { return nil }
        return OpenPageText(title: (raw["title"] as? String) ?? "", text: String(clean.prefix(12_000)),
                            language: language?.isEmpty == false ? language : nil)
    }
}
