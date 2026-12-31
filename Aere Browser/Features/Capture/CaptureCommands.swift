//
//  CaptureCommands.swift
//  Aere Browser
//
//  (M14 Capture) Capture Region (⇧⌘2, File ▸ Capture Region, the Command Bar), Capture Whole Page, and the two
//  commands that send a region straight to a destination (the clipboard, an Easel).
//
//  The page in front is an open Peek's, else the focused tab's (the focused pane of a Split View). (2026-12-14) Capture
//  Region works everywhere in the window: with no page to capture (the agent chat, a Sketchbook, a note, the start
//  page, a page that can't be captured) the picker still comes up, and everything under it is a part of the window
//  (pictures of the window as it is on screen). Capture Whole Page still needs a page.
//
//  A capture's life: pick (region only: `CaptureOverlayView`) → render (`WebKitTab.captureRegion` / `capturePage`, off
//  the main actor for encoding) → keep (normal windows only: `CaptureStore`, for the Library) → deliver: the result
//  card (`CaptureCard`, in its own layer so an open Peek stays open) or, for the direct commands, the clipboard / an
//  Easel with a notice at the bottom of the page.
//
//  Copy writes PNG and TIFF to `CapturePasteboard` (the general pasteboard; under tests a private one named
//  `<test prefix>.test-capture.<storage id>`, released with the session). Save asks through the engine's save-panel
//  hooks (PNG). Add to Easel stores the picture as a file of the Easel (`EaselImageStore`, at most 1,280 px wide and
//  4 MB) and adds a clip card at the top-left of what the Easel shows; the clip keeps the page's address and title.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Model

/// Where a capture goes when it is made.
enum CaptureDestination: Equatable {
    /// The result card.
    case card
    /// Straight to the clipboard.
    case clipboard
    /// Straight into the Space's most recently used Easel (a new one when there is none).
    case easel
}

/// A made capture, waiting for the person to choose what to do with it (or already delivered).
struct CapturedPicture {
    var rendered: RenderedCapture
    var kind: CaptureKind
    /// The page's address with credentials removed.
    var sourceURL: URL?
    /// The page's title, one line.
    var title: String
    var cutNote: String?
    var date = Date()
    /// What the Library has (nil in incognito windows and when no store is running).
    var record: CaptureRecord?
}

/// What a window shows in front (a picker over the window alone goes when it changes).
struct CaptureFront: Equatable {
    var space: UUID
    var projectSide: String?
    var item: UUID?
    var agentChat: Bool
    var learn: Bool
    var peek: ObjectIdentifier?
}

/// What the last capture request of a window came to (tests wait on `capture.finishedCount`).
enum CaptureOutcome: Equatable {
    case cancelled
    case refused(CaptureError)
    case captured(width: Int, height: Int, kind: CaptureKind)
    case copied
    case saved(URL)
    case addedToEasel(UUID)
}

/// Why the last capture picker was cancelled (diagnostic aid for tests and logs).
enum CaptureCancelReason: Equatable {
    case shortcutToggle
    case escape
    case overlayAction
    case overlayNilTarget
    case targetChanged
    case newPeek
    case other
}

/// One window's capture state.
@MainActor
final class CaptureState {
    /// The region picker, while it is up (nil as soon as it is finished, even while it fades out).
    var overlay: CaptureOverlayView?
    /// The result card's layer, while it is up.
    var cardLayer: OverlayView?
    var card: CaptureCard? { cardLayer?.card as? CaptureCard }
    /// A capture (picking or rendering) is going: another request is refused.
    var isRunning = false
    var destination = CaptureDestination.card
    /// The tab the picker is over, and the mark made in its document when the picker opened.
    weak var tab: WebKitTab?
    /// The picker is over the window alone (no page in front to pick from), and what was in front when it opened.
    var isPageless = false
    var pagelessFront: CaptureFront?
    var markTask: Task<String?, Never>?
    /// The picture the card shows, or the last one delivered.
    var picture: CapturedPicture?
    var lastOutcome: CaptureOutcome?
    /// Diagnostic reason for the most recent picker cancellation (cleared when a new pick starts).
    var lastCancelReason: CaptureCancelReason?
    /// Requests that finished (made, cancelled or refused) and picks started (tests).
    var finishedCount = 0
    var pickCount = 0
    /// What was focused before the picker took the keyboard.
    weak var previousResponder: NSResponder?
    var renderTask: Task<Void, Never>?
    /// (Library) While the Library card is open, a copy / add to Easel it asked for reports here instead of the page
    /// notice: text, whether it is a problem, and the outcome. `libraryNoticeOwner` is the card that set it.
    var libraryNotice: ((String, Bool, CaptureOutcome?) -> Void)?
    var libraryNoticeOwner: ObjectIdentifier?
}

/// The pasteboard Copy writes to.
@MainActor
enum CapturePasteboard {
    private static var testBoard: NSPasteboard?
    private static var testBoardName: String?

    private static var isTesting: Bool {
        AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting
    }

    static var board: NSPasteboard {
        guard isTesting else { return .general }
        let name = "\(AereBuildIdentity.current.testNamePrefix).test-capture.\(AereLaunchOptions.current.storageID)"
        if let testBoard, testBoardName == name { return testBoard }
        testBoard?.releaseGlobally()
        let board = NSPasteboard(name: NSPasteboard.Name(name))
        testBoard = board
        testBoardName = name
        return board
    }

    /// Writes the picture as PNG and TIFF (one item). `tiff` nil = PNG only.
    static func write(png: Data, tiff: Data?) {
        let board = board
        board.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff { item.setData(tiff, forType: .tiff) }
        board.writeObjects([item])
    }

    static func endTestSession() {
        testBoard?.releaseGlobally()
        testBoard = nil
        testBoardName = nil
    }
}

// MARK: - Window

extension BrowserWindowController {
    /// The tab a capture acts on: an open Peek's page, else the focused tab (the focused Split View pane).
    private var captureTab: WebKitTab? { (peek?.tab ?? selectedTab) as? WebKitTab }

    /// The page's rectangle in the root view's coordinates (nil when its web view isn't in this window).
    private func captureTargetRect(of tab: WebKitTab) -> NSRect? {
        guard let webView = tab.webView, webView.shownWindow != nil, webView.shownWindow === window, !webView.isHidden else { return nil }
        let rect = webView.convert(webView.bounds, to: rootView)
        return rect.isEmpty ? nil : rect
    }

    // MARK: Requests

    /// ⇧⌘2 / File ▸ Capture Region / the Command Bar: dims the page and lets the person drag a rectangle. Asked again
    /// while the picker is up, it closes it.
    func captureRegion(to destination: CaptureDestination = .card) {
        commandBar.dismiss()
        if capture.overlay != nil {
            _ = cancelCapture(reason: .shortcutToggle)
            return
        }
        guard beginRegionCapture(destination: destination) else { return }
        // The page in front, if there is one that can be captured; otherwise the picker is over the window alone.
        let tab = regionCaptureTab
        capture.tab = tab
        capture.isPageless = tab == nil
        capture.pagelessFront = tab == nil ? whatIsInFront : nil
        capture.destination = destination
        capture.lastCancelReason = nil
        capture.pickCount += 1
        capture.markTask = tab.map { tab in Task { await tab.beginCaptureMark() } }
        capture.previousResponder = window?.firstResponder
        let overlay = CaptureOverlayView(frame: rootView.bounds)
        if let tab {
            overlay.target = { [weak self, weak tab] in tab.flatMap { self?.captureTargetRect(of: $0) } }
            overlay.findParts = { [weak tab] point in await tab?.captureSnapChain(at: point) ?? .empty }
        } else {
            overlay.pageless = true
            overlay.target = { [weak overlay] in overlay?.bounds }
        }
        overlay.onComplete = { [weak self] rect in self?.completeRegion(rect) }
        overlay.onSnapComplete = { [weak self] snap in self?.completeSnap(snap) }
        overlay.onWindowComplete = { [weak self] rect in self?.completeWindowArea(rect) }
        overlay.findWindowParts = { [weak self, weak overlay] point in
            guard let self, let overlay else { return [] }
            return CaptureWindowParts.parts(at: self.rootView.convert(point, from: overlay), in: self.rootView, skipping: overlay)
                .map { CaptureWindowPart(rect: overlay.convert($0.rect, from: self.rootView), label: $0.label) }
        }
        overlay.scrollTarget = { [weak self, weak tab, weak overlay] point in
            guard let self, let overlay else { return nil }
            if let tab, let page = self.captureTargetRect(of: tab), page.contains(self.rootView.convert(point, from: overlay)) {
                return tab.webView
            }
            // Over the window's own parts: whatever scrolls there (the sidebar's list).
            let root = self.rootView
            let rootPoint = root.convert(point, from: overlay)
            overlay.passesHitTests = true
            let hit = root.hitTest(root.superview.map { root.convert(rootPoint, to: $0) } ?? rootPoint)
            overlay.passesHitTests = false
            // Only a list that scrolls (never the window's own swipe between Spaces).
            return hit.flatMap { $0 as? NSScrollView ?? $0.enclosingScrollView }
        }
        overlay.onCancel = { [weak self] reason in _ = self?.cancelCapture(reason: reason) }
        rootView.addSubview(overlay)
        capture.overlay = overlay
        learn.cards?.follow()  // Cue's card is never in the picture
        CaptureOverlayView.refreshHover(in: rootView)
        CaptureOverlayView.quietToolTips(in: rootView, true)
        overlay.needsLayout = true
        overlay.layoutSubtreeIfNeeded()
        window?.invalidateCursorRects(for: overlay)
        window?.makeFirstResponder(overlay)
        blendCaptureOverlay(overlay, appearing: true)
        // The part already under the pointer is outlined at once (not under tests: the real pointer is anywhere).
        if !AereLaunchOptions.current.isXCTestHost, let window {
            overlay.hover(at: overlay.convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
    }

    /// File ▸ Capture Whole Page / the Command Bar: the page from its top to its bottom.
    func captureWholePage(to destination: CaptureDestination = .card) {
        commandBar.dismiss()
        guard let tab = beginCapture(destination: destination) else { return }
        capture.destination = destination
        capture.renderTask = Task { @MainActor [weak self] in
            do {
                let result = try await tab.capturePage()
                self?.deliver(result.rendered, kind: .page, tab: tab, cutNote: result.cutNote)
            } catch {
                self?.finishCapture(.refused(Self.captureError(error)))
            }
        }
    }

    /// Esc, a press outside the page, a right click, asking again: the picker goes and nothing is captured. True if
    /// there was a picker.
    @discardableResult
    func cancelCapture(reason: CaptureCancelReason = .other) -> Bool {
        guard let overlay = capture.overlay else { return false }
        capture.lastCancelReason = reason
        endCapturePicker(overlay)
        finishCapture(.cancelled)
        return true
    }

    /// Esc with the result card up closes it.
    @discardableResult
    func dismissCaptureCard() -> Bool {
        guard let layer = capture.cardLayer else { return false }
        capture.cardLayer = nil
        // (QA) The picture's bytes (up to tens of MB for a tall page) go with the card; nothing else needs them.
        if !capture.isRunning { capture.picture = nil }
        let card = layer.card
        guard let plan = AereMotion.plan(.overlayOut, window: window) else {
            layer.removeFromSuperview()
            card.overlayDidDismiss()
            restoreCaptureFocus()
            return true
        }
        layer.wantsLayer = true
        layer.markOutgoing()
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: layer) {
            window?.makeFirstResponder(nil)
        }
        if let viewLayer = layer.layer {
            AereMotion.start(.overlayOut, plan: plan,
                             steps: [.init(layer: viewLayer, keyPath: "opacity", from: viewLayer.presentation()?.opacity ?? 1,
                                           to: Float(0))]) { [weak self, weak layer] in
                layer?.removeFromSuperview()
                card.overlayDidDismiss()
                self?.restoreCaptureFocus()
            }
        } else {
            layer.removeFromSuperview()
        }
        return true
    }

    /// The selected tab changed (or another window state moved the page): a picker over a page that is no longer in
    /// front goes.
    func cancelCaptureIfTargetChanged() {
        guard capture.overlay != nil else { return }
        if capture.isPageless {
            // Over the window alone: it stays while the same thing is in front (another tab, the chat leaving, a Peek:
            // the picker goes, as it does over a page).
            if whatIsInFront == capture.pagelessFront { return }
        } else if let tab = capture.tab, regionCaptureTab === tab {
            return
        }
        _ = cancelCapture(reason: .targetChanged)
    }

    // MARK: Start

    /// What the window shows in front: the selected item, the agent chat over it, a Peek.
    private var whatIsInFront: CaptureFront {
        CaptureFront(space: currentSpaceID, projectSide: projectSide?.rawValue, item: selectedItemID, agentChat: isShowingAgentChat, learn: isShowingLearn, peek: peek.map { ObjectIdentifier($0) })
    }

    /// The page a region capture picks from: the page in front when it is shown and can be captured, else nil (the
    /// agent chat over it, a Sketchbook, a note, the start page, a crashed page): the picker is then over the window.
    private var regionCaptureTab: WebKitTab? {
        guard !hasNoPageSelected, let tab = captureTab, tab.captureProblem == nil,
              let webView = tab.webView, !webView.isHiddenOrHasHiddenAncestor, captureTargetRect(of: tab) != nil else { return nil }
        return tab
    }

    /// The rules for a region capture, which needs no page: none while another runs, none to a Sketchbook from a
    /// private window, none in a locked private window. Otherwise marks the request as running.
    private func beginRegionCapture(destination: CaptureDestination) -> Bool {
        if privateLock.isLocked { return false }
        if capture.isRunning {
            AereSound.beep()
            return false
        }
        if destination == .easel, isIncognito {
            AereSound.beep()
            finishCapture(.refused(.failed("Private windows have no Sketchbooks.")))
            return false
        }
        dismissCaptureCard()
        if peek == nil { dismissOverlay() }
        rootView.landLibrary()  // (the page is where it belongs before anything is measured)
        capture.isRunning = true
        return true
    }

    /// The tab to capture, after the rules: no capture while another runs, none of an Easel or note, none to an Easel
    /// from incognito, none of a page that can't be captured. Otherwise marks the request as running.
    private func beginCapture(destination: CaptureDestination) -> WebKitTab? {
        if hasNoPageSelected {
            ignoredPageRequests += 1
            return nil
        }
        if capture.isRunning {
            AereSound.beep()
            return nil
        }
        if destination == .easel, isIncognito {
            AereSound.beep()
            finishCapture(.refused(.failed("Private windows have no Sketchbooks.")))
            return nil
        }
        // A result card of the last capture goes first; another card closes (the picker is not a card).
        dismissCaptureCard()
        if peek == nil { dismissOverlay() }
        rootView.landLibrary()  // (the page is where it belongs before anything is measured)
        guard let tab = captureTab else {
            finishCapture(.refused(.noPage))
            return nil
        }
        if let problem = tab.captureProblem {
            finishCapture(.refused(problem))
            return nil
        }
        capture.isRunning = true
        return tab
    }

    // MARK: Picking

    private func completeRegion(_ rect: CGRect) {
        guard let overlay = capture.overlay, let tab = capture.tab, !capture.isPageless else { return }
        endCapturePicker(overlay)
        let markTask = capture.markTask
        capture.renderTask = Task { @MainActor [weak self] in
            do {
                let token = await markTask?.value
                let rendered = try await tab.captureRegion(rect, token: token)
                self?.deliver(rendered, kind: .region, tab: tab, cutNote: nil)
            } catch {
                self?.finishCapture(.refused(Self.captureError(error)))
            }
        }
    }

    /// A part of the page was picked: fitted to its edges, whole even where it runs past the screen.
    private func completeSnap(_ snap: CaptureSnap) {
        guard let overlay = capture.overlay, let tab = capture.tab, !capture.isPageless else { return }
        endCapturePicker(overlay)
        let markTask = capture.markTask
        capture.renderTask = Task { @MainActor [weak self] in
            do {
                let token = await markTask?.value
                let result = try await tab.captureSnap(snap, token: token)
                self?.deliver(result.rendered, kind: .region, tab: tab, cutNote: result.cutNote)
            } catch {
                self?.finishCapture(.refused(Self.captureError(error)))
            }
        }
    }

    /// A part of the window (or a drag reaching past the page) was picked: the window as it is on screen, chrome and
    /// pages together (`rect` in the root view's coordinates).
    private func completeWindowArea(_ rect: CGRect) {
        guard let overlay = capture.overlay else { return }
        let tab = capture.tab
        // The window's views stay unlit (no hover highlight in the picture) until it is drawn.
        overlay.holdsHover = true
        endCapturePicker(overlay)
        // The picker is never in the picture (it would be fading out).
        overlay.isHidden = true
        let root = rootView
        capture.renderTask = Task { @MainActor [weak self] in
            defer {
                overlay.holdsHover = false
                CaptureOverlayView.refreshHover(in: root)
            }
            do {
                let rendered = try await CaptureWindowParts.render(rect, of: root)
                self?.deliver(rendered, kind: .region, tab: tab, cutNote: nil, ofWindow: true)
            } catch {
                self?.finishCapture(.refused(Self.captureError(error)))
            }
        }
    }

    /// The picker is done (picked or cancelled): it stops taking events at once and fades away.
    private func endCapturePicker(_ overlay: CaptureOverlayView) {
        capture.overlay = nil
        capture.isPageless = false
        capture.pagelessFront = nil
        overlay.markFinished()
        CaptureOverlayView.refreshHover(in: rootView)
        CaptureOverlayView.quietToolTips(in: rootView, false)
        if window?.firstResponder === overlay { window?.makeFirstResponder(nil) }
        blendCaptureOverlay(overlay, appearing: false)
        restoreCaptureFocus()
    }

    private func restoreCaptureFocus() {
        guard capture.overlay == nil, capture.cardLayer == nil, let window else { return }
        // Back to what had the keyboard (the page); never into something that left the window.
        if let previous = capture.previousResponder as? NSView, previous.window === window {
            window.makeFirstResponder(previous)
        }
        capture.previousResponder = nil
    }

    private func blendCaptureOverlay(_ overlay: CaptureOverlayView, appearing: Bool) {
        let kind: AereMotion.Kind = appearing ? .captureIn : .captureOut
        guard let plan = AereMotion.plan(kind, window: window) else {
            if !appearing { overlay.removeFromSuperview() }
            return
        }
        overlay.wantsLayer = true
        guard let layer = overlay.layer else {
            if !appearing { overlay.removeFromSuperview() }
            return
        }
        let from: Float = appearing ? 0 : (layer.presentation()?.opacity ?? 1)
        AereMotion.start(kind, plan: plan, steps: [.init(layer: layer, keyPath: "opacity", from: from, to: appearing ? Float(1) : Float(0))]) {
            [weak overlay] in
            if !appearing { overlay?.removeFromSuperview() }
        }
    }

    // MARK: Delivering

    private static func captureError(_ error: Error) -> CaptureError {
        if let error = error as? CaptureError { return error }
        if let error = error as? PageOutputError { return CaptureError(error) }
        return .failed(error.localizedDescription)
    }

    /// A picture was made: kept for the Library, then shown on the card or sent where the command said.
    /// `ofWindow`: a picture of the window (its chrome, maybe several pages), kept without the page's address.
    private func deliver(_ rendered: RenderedCapture, kind: CaptureKind, tab: WebKitTab?, cutNote: String?, ofWindow: Bool = false) {
        let source = ofWindow ? nil : tab?.state.url.map(URLCopier.shareable).map(CaptureStore.bounded)
        let title = ofWindow || tab == nil ? "Aere window" : PageText.singleLine(tab?.state.displayTitle ?? "")
        var picture = CapturedPicture(rendered: rendered, kind: kind, sourceURL: source, title: title, cutNote: cutNote)
        // Normal windows keep it for the Library; incognito keeps nothing.
        if !isIncognito, let store = workspace.captures {
            picture.record = store.save(png: rendered.png, profileID: currentSpace.profileID, sourceURL: source?.absoluteString,
                                        title: title, pixelWidth: rendered.pixelWidth, pixelHeight: rendered.pixelHeight,
                                        kind: kind, date: picture.date)
        }
        capture.picture = picture
        let destination = capture.destination
        capture.isRunning = false
        switch destination {
        case .card:
            presentCaptureCard(for: picture)
            finishCapture(.captured(width: rendered.pixelWidth, height: rendered.pixelHeight, kind: kind))
        case .clipboard:
            finishCapture(.captured(width: rendered.pixelWidth, height: rendered.pixelHeight, kind: kind))
            copyCapture(picture)
        case .easel:
            finishCapture(.captured(width: rendered.pixelWidth, height: rendered.pixelHeight, kind: kind))
            addCaptureToEasel(picture, choice: .lastUsed)
        }
    }

    /// Records how a request ended and wakes whoever waits on it. A refusal says why in the page notice.
    private func finishCapture(_ outcome: CaptureOutcome) {
        capture.isRunning = false
        capture.renderTask = nil
        capture.lastOutcome = outcome
        capture.finishedCount += 1
        if case .captured = outcome { noteMove(.capture) }
        if case .refused(let error) = outcome { rootView.pageNotice.show(error.message, kind: .problem) }
    }

    // MARK: The card

    private func presentCaptureCard(for picture: CapturedPicture) {
        let card = CaptureCard(thumbnail: picture.rendered.thumbnail, pixelWidth: picture.rendered.pixelWidth,
                               pixelHeight: picture.rendered.pixelHeight, kind: picture.kind, offersEasel: !isIncognito,
                               note: picture.cutNote)
        card.easelChoices = { [weak self] in self?.captureEaselChoices() ?? [] }
        card.onCopy = { [weak self] in self?.copyCapture(nil) }
        card.onSave = { [weak self] in self?.saveCapture(nil) }
        card.onAddToEasel = { [weak self] choice in self?.addCaptureToEasel(nil, choice: choice) }
        card.onCancel = { [weak self] in self?.dismissCaptureCard() }
        let layer = OverlayView(card: card, placement: .centered, identifier: "aere.captureCardLayer")
        layer.onDismiss = { [weak self] in self?.dismissCaptureCard() }
        layer.frame = rootView.bounds
        layer.autoresizingMask = [.width, .height]
        rootView.addSubview(layer)
        capture.cardLayer = layer
        layer.needsLayout = true
        layer.layoutSubtreeIfNeeded()
        guard let plan = AereMotion.plan(.overlayIn, window: window), let viewLayer = layer.layer ?? { layer.wantsLayer = true; return layer.layer }() else {
            return
        }
        AereMotion.start(.overlayIn, plan: plan, steps: [.init(layer: viewLayer, keyPath: "opacity", from: Float(0), to: Float(1))])
    }

    /// This Space's Easels, most recently used first.
    private func captureEaselChoices() -> [(id: UUID, name: String)] {
        workspace.items.values.filter { $0.kind == .easel && $0.spaceID == currentSpace.id }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }.map { ($0.id, $0.title) }
    }

    /// Reports an action's result on the card (when it is up) or in the page notice (a direct command).
    private func reportCapture(_ text: String, problem: Bool = false, outcome: CaptureOutcome? = nil) {
        if let outcome {
            capture.lastOutcome = outcome
            capture.finishedCount += 1
        }
        if let libraryNotice = capture.libraryNotice {
            libraryNotice(text, problem, outcome)
        } else if let card = capture.card {
            if outcome == .copied { card.showCopied(text) } else { card.setNotice(text) }
        } else {
            rootView.pageNotice.show(text, kind: problem ? .problem : .saved)
        }
    }

    /// A destination that refused: the reason on the card / notice and in the outcome.
    private func refuseCapture(_ text: String) {
        reportCapture(text, problem: true, outcome: .refused(.failed(text)))
    }

    private static let easelPictureFailed = "The picture couldn't be added to the Sketchbook."

    // MARK: Destinations

    /// Copy: PNG and TIFF on the pasteboard.
    func copyCapture(_ given: CapturedPicture?) {
        guard let picture = given ?? capture.picture else { return }
        capture.card?.setBusy(true)
        let png = picture.rendered.png
        Task { @MainActor [weak self] in
            let tiff = await Task.detached(priority: .userInitiated) { CaptureImage.tiffData(fromPNG: png) }.value
            CapturePasteboard.write(png: png, tiff: tiff)
            guard let self else { return }
            self.capture.card?.setBusy(false)
            self.reportCapture("Copied to the clipboard", outcome: .copied)
            if self.capture.card == nil { self.capture.picture = nil }
        }
    }

    /// Save…: asks where (a save panel; hooks under tests), writes the PNG.
    func saveCapture(_ given: CapturedPicture?) {
        guard let picture = given ?? capture.picture, let engine = engine as? WebKitTabEngine else { return }
        let name = PageOutput.suggestedFilename(title: "Capture of \(picture.title.isEmpty ? (picture.sourceURL?.host() ?? "page") : picture.title)",
                                                url: picture.sourceURL, pathExtension: "png")
        let request = SavePanelRequest(purpose: .capture, suggestedFilename: name, allowedContentTypes: [.png], directory: nil,
                                       title: "Save Capture")
        capture.card?.setBusy(true)
        engine.presentSavePanel(request, for: window) { [weak self] destination in
            guard let self else { return }
            guard let destination else {
                self.capture.card?.setBusy(false)
                self.capture.lastOutcome = .cancelled
                self.capture.finishedCount += 1
                return
            }
            let data = picture.rendered.png
            Task { @MainActor [weak self] in
                do {
                    try await Task.detached(priority: .userInitiated) { try data.write(to: destination, options: .atomic) }.value
                    self?.capture.card?.setBusy(false)
                    self?.reportCapture("Saved “\(destination.lastPathComponent)”", outcome: .saved(destination))
                } catch {
                    self?.capture.card?.setBusy(false)
                    self?.reportCapture("Couldn't save the picture: \(error.localizedDescription)", problem: true,
                                        outcome: .refused(.failed(error.localizedDescription)))
                }
            }
        }
    }

    /// Add to Easel: a clip card with the picture (stored as a file of the Easel), at the top-left of what the Easel
    /// shows. The page stays selected. Never in incognito (no Easels).
    func addCaptureToEasel(_ given: CapturedPicture?, choice: CaptureEaselChoice) {
        guard let picture = given ?? capture.picture else { return }
        guard !isIncognito else {
            AereSound.beep()
            refuseCapture("Private windows have no Sketchbooks.")
            return
        }
        let easelID: UUID
        switch choice {
        case .lastUsed:
            easelID = (workspace.lastUsedEasel(in: currentSpace) ?? workspace.newEasel(in: currentSpace)).id
        case .new:
            easelID = workspace.newEasel(in: currentSpace).id
        case .easel(let id):
            guard workspace.items[id]?.kind == .easel, workspace.items[id]?.profileID == currentSpace.profileID else {
                refuseCapture("That Sketchbook is gone.")
                return
            }
            easelID = id
        }
        capture.card?.setBusy(true)
        let png = picture.rendered.png
        Task { @MainActor [weak self] in
            // At most 1,280 px wide and 4 MB: the Easel keeps its pictures small.
            let kept = await Task.detached(priority: .userInitiated) {
                CaptureImage.easelPicture(fromPNG: png, maxBytes: EaselImageStore.maxImageBytes)
            }.value
            guard let self else { return }
            self.capture.card?.setBusy(false)
            guard let kept, self.workspace.items[easelID] != nil else {
                self.refuseCapture(Self.easelPictureFailed)
                return
            }
            self.placeClip(of: picture, picture: kept, in: easelID)
        }
    }

    private func placeClip(of capturedPicture: CapturedPicture, picture kept: (png: Data, width: Int, height: Int), in easelID: UUID) {
        var document = easelCanvases[easelID]?.document ?? workspace.easelDocument(easelID)
        let clipID = UUID()
        guard let file = workspace.storeEaselImage(kept.png, easelID: easelID, clipID: clipID) else {
            refuseCapture(Self.easelPictureFailed)
            return
        }
        // The card shows the picture across its width above the title: size it to the picture's shape.
        let maximum = EaselClipCardView.maximumSize, minimum = EaselClipCardView.minimumSize
        let width = min(maximum.width, max(minimum.width, 320))
        let imageHeight = (width - 16) * Double(kept.height) / Double(max(1, kept.width))
        let height = min(maximum.height, max(minimum.height, imageHeight + 56))
        // The top-left of what the Easel shows, cascading a little for each card.
        // (QA) A canvas showing it in any window knows what is on screen; the saved scroll can lag behind it.
        let shown = easelCanvases[easelID] ?? AereAppController.shared.browserControllers.lazy
            .compactMap { $0.easelCanvases[easelID] }.first { $0.window != nil }
        let origin = shown?.visibleCanvasRect.origin ?? document.view?.scroll ?? .zero
        let n = Double((document.clips.count + document.texts.count) % 8)
        let url = capturedPicture.sourceURL?.absoluteString ?? "about:blank"
        let title = capturedPicture.title.isEmpty ? "Capture" : "Capture · \(capturedPicture.title)"
        document.clips.append(.init(id: clipID, x: (origin.x + 24 + 20 * n).rounded(), y: (origin.y + 24 + 20 * n).rounded(),
                                    url: url, title: title, imageFile: file, width: Double(width), height: Double(height)))
        if let canvas = easelCanvases[easelID] {
            canvas.setDocument(document)
        } else {
            workspace.updateEasel(easelID, document: document)
        }
        workspace.noteActivity(easelID)
        let name = workspace.items[easelID]?.title ?? "Sketchbook"
        reportCapture("Added to “\(name)”", outcome: .addedToEasel(easelID))
        if capture.card == nil { capture.picture = nil }
        reloadSidebar()
    }
}
