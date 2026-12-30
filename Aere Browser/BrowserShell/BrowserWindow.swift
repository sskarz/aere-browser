//
//  BrowserWindow.swift
//  Aere Browser
//
//  The browser NSWindow and its keyboard shortcuts. Shortcuts are matched in performKeyEquivalent(with:)
//  *before* the view hierarchy sees the event, so ⌘L / ⌘T / ⌘W keep working while a web page (or a text
//  field inside it) has focus — WKWebView never gets the chance to swallow them.
//
//  Window style: titled + full-size content view with a transparent, hidden title bar and the standard
//  buttons hidden (our Scribble traffic lights replace them). A truly borderless window would lose the
//  rounded corners, window shadow, edge resizing, full screen and key-window status that come with a
//  titled window.
//

import AppKit

enum BrowserShortcut: Hashable {
    case newTab, openLocation, closeTab, reopenClosedTab, toggleSidebar, reload, stop, back, forward
    case nextTab, previousTab, selectTab(Int)
    case newIncognitoWindow
    /// ⌥⌘N: a Little Arc window.
    case newLittleArc
    /// M5 page tools: ⌘F / ⌘G / ⇧⌘G, ⌥⌘I, ⌘+ / ⌘− / ⌘0, ⇧⌘R.
    case find, findNext, findPrevious, toggleInspector, zoomIn, zoomOut, zoomReset, reader
    /// ⌃⇧= : open the Command Bar to add a pane to the focused tab's Split View; ⌃⇧− takes it out again.
    case addSplitPane, removeSplitPane
    /// (M12a) ⌘Y: the History card.
    case showHistory
    /// (M12b) ⌘P prints the page; ⇧⌘S saves it as a web archive (⌘S is the sidebar).
    case print, savePageAs
    /// (M13b) ⇧⌘C copies the page's URL. ⌘N / ⇧⌘W (File menu only before M13b) are shortcuts too, so they can be
    /// rebound and conflict-checked like the rest.
    case copyURL, newWindow, closeWindow
    /// (M14) A new Note (⌃⌘N).
    case newNote
    /// (M16b) ⌃⌘T: Tidy Today Tabs.
    case tidyTabs
    /// (M14 Capture) ⇧⌘2: drag a rectangle over the page to capture it.
    case captureRegion
    /// (M14 Library) ⇧⌘L: the Library card (Downloads, Easels, Notes, Captures, Spaces).
    case showLibrary
    /// (M16c) ⌥⌘S: the page's summary, on this Mac (needs Settings ▸ AI).
    case summarisePage
    /// (2026-12-10) ⌃Tab / ⌃⇧Tab: the recently-used tab switcher (hold ⌃ to see the card, release to open).
    case recentTabs, recentTabsBackward
    /// (2026-12-10) Duplicate Tab (no default key).
    case duplicateTab
    /// (M18 Phase 5) ⇧⌘A: show / hide the Agent pane.
    case toggleAgentPane
    /// (Project Spaces "Flip side", 2026-12-13) ⌘J: a project Space's sidebar flips between Tabs and Agents.
    case flipProjectSide
    /// (Agent experience PR A) ⌥⌘P: show / hide a project page's right panel; ⌥⌘F: search its threads.
    case toggleProjectPanel, searchThreads
    /// (Managing things) ⌃⌘S: the arrow keys, Return and ⌫ act on the sidebar's rows.
    case goToSidebar
    /// (Basics 2) ⌘D: pins the tab in front, or lets it go again.
    case pinTab
    /// (Basics) ⌘O: open files from this Mac in tabs. ⌥⌘R: reload without the cache.
    case openFile, hardReload
    /// (2026-12-13) ⌃1–⌃8 switch this window to Space N, ⌃9 to the last Space (like ⌘1–⌘9 for tabs).
    case selectSpace(Int)

    /// (Easel canvas round) Shortcuts that act on the page of the selected tab. While an Easel is selected they do
    /// nothing (quietly) and their menu items are disabled. (2026-12-14) ⇧⌘2 isn't one: it captures any part of the
    /// window, page or not (the agent chat, a Sketchbook, a note).
    var actsOnSelectedPage: Bool {
        switch self {
        case .reload, .hardReload, .stop, .back, .forward, .find, .findNext, .findPrevious, .toggleInspector, .reader, .print, .savePageAs, .copyURL, .summarisePage, .addSplitPane, .removeSplitPane, .duplicateTab: true
        default: false
        }
    }

    /// (Basics 2) A page with a use for the key keeps it: ⌘D fills down in Google Sheets and duplicates in Figma, in every browser.
    var isOfferedToPage: Bool { self == .pinTab }

    /// The shortcut for a key event, if any: (M13b) the current bindings (`ShortcutBindings`, defaults in
    /// `BrowserShortcut.defaultCombos`, rebound in Settings ▸ Shortcuts).
    static func match(_ event: NSEvent) -> BrowserShortcut? {
        AereSettings.shared.shortcuts.shortcut(for: event)
    }
}

@MainActor
protocol BrowserShortcutHandling: AnyObject {
    /// Returns true if the shortcut was handled.
    func perform(_ shortcut: BrowserShortcut) -> Bool
}

final class BrowserWindow: NSWindow {
    weak var shortcutHandler: BrowserShortcutHandling?
    /// Sees every mouse-down before the view under it (Split View focus follows clicks into a pane's page,
    /// which the web view would otherwise swallow).
    var mouseDownObserver: ((NSEvent) -> Void)?
    /// Esc with no modifiers, before the focused view sees it; returns true if it closed something (Peek, an
    /// overlay card, the find bar).
    var escapeHandler: (() -> Bool)?
    /// (M12c) Sees key-downs before the focused view (↓ / ↑ / Return while password suggestions show); returns
    /// true if it used the key.
    var keyDownInterceptor: ((NSEvent) -> Bool)?
    /// (M13a) Sees mouse-moved and scroll-wheel events before the view under the pointer (the collapsed sidebar's edge,
    /// swiping between Spaces over the sidebar); returns true if it used the event.
    var pointerEventInterceptor: ((NSEvent) -> Bool)?
    /// (2026-12-10) The ⌃Tab switcher: sees every flags change (⌃ released opens the highlighted tab) and, while a
    /// session runs, key-downs before anything else (Esc, arrows, Return); returns true if it used the event.
    var tabSwitcherFlagsHandler: ((NSEvent.ModifierFlags) -> Void)?
    /// (Cue, 2026-12-18) Sees every flags change, key-down and mouse-down first: holding ⌃⌥ talks to Cue, Esc
    /// stops it; while Cue asks "Press …?", Return / Esc answer and any other key or click ends the question.
    /// Returns true if Cue used the event (Esc while it is busy; Return / Esc while it asks).
    var cueEventHandler: ((NSEvent) -> Bool)?
    var tabSwitcherKeyHandler: ((NSEvent) -> Bool)?
    /// (Tips from Cue) Sees every key-down, click and scroll first and takes none; and the shortcuts pressed as keys.
    var inputObserver: ((NSEvent) -> Void)?
    var keyObserver: ((BrowserShortcut) -> Void)?

    /// (M16b QA) The undo manager of something the window itself can undo (Tidy Tabs), for the responder chain's Edit ▸
    /// Undo / ⌘Z; asked with the current first responder. NSWindow ignores `windowWillReturnUndoManager` once it has
    /// made its own manager (the Edit menu asks long before any tidy exists), so the window answers itself.
    var undoManagerProvider: ((NSResponder?) -> UndoManager?)?

    /// (Your Machines, step 3) The window is asked to the front, by whatever: one that was put away is told first.
    var willComeForward: (() -> Void)?

    override func makeKeyAndOrderFront(_ sender: Any?) {
        willComeForward?()
        super.makeKeyAndOrderFront(sender)
    }

    override var undoManager: UndoManager? {
        undoManagerProvider?(firstResponder) ?? super.undoManager
    }

    /// Edit ▸ Undo / Redo (⌘Z, ⇧⌘Z) reaching the window itself: nothing else in the chain took them. NSWindow's own
    /// handler uses its private manager, so the manager is picked here: the window's own (above) for a tidy, else the
    /// first responder's. A text field's editor keeps its typing in a manager of the field's cell, never in the window's
    /// (#2349).
    @objc func undo(_ sender: Any?) { managerForUndo?.undo() }
    @objc func redo(_ sender: Any?) { managerForUndo?.redo() }

    private var managerForUndo: UndoManager? {
        undoManagerProvider?(firstResponder) ?? firstResponder?.undoManager ?? undoManager
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)), let manager = managerForUndo {
            let isUndo = item.action == #selector(undo(_:))
            item.title = isUndo ? manager.undoMenuItemTitle : manager.redoMenuItemTitle
            return isUndo ? manager.canUndo : manager.canRedo
        }
        return super.validateMenuItem(item)
    }

    private var unzoomedFrame: NSRect?

    /// AppKit beeps when no responder takes a key (tests send such keys on purpose); under tests that beep is
    /// counted by AereSound instead of played.
    override func noResponder(for eventSelector: Selector) {
        if AereSound.isSilenced, eventSelector == #selector(NSResponder.keyDown(with:)) {
            AereSound.beep()
            return
        }
        super.noResponder(for: eventSelector)
    }

    /// Under the E2E host the window sits behind other apps (occluded), where AppKit's animated zoom runs a
    /// blocking resize loop that took 70+ s. There, zoom toggles between the screen's visible frame and the
    /// previous frame without animating; everywhere else it is AppKit's own zoom.
    override func zoom(_ sender: Any?) {
        guard AereLaunchOptions.current.isXCTestHost, let screen = screen ?? NSScreen.main else {
            super.zoom(sender)
            return
        }
        if let restore = unzoomedFrame {
            unzoomedFrame = nil
            setFrame(restore, display: true, animate: false)
        } else {
            unzoomedFrame = frame
            setFrame(screen.visibleFrame, display: true, animate: false)
        }
    }

    /// (Basics) ⌘← and ⌘→ go back and forward, as in every browser. They move the caret in a text field, so they are no
    /// shortcuts of the window: a page sees the key first, and only one it had no use for arrives here.
    override func keyDown(with event: NSEvent) {
        if Self.isAtPage(firstResponder), let step = Self.historyStep(for: event) {
            if !event.isARepeat, shortcutHandler?.perform(step) == true { keyObserver?(step) }
            return
        }
        super.keyDown(with: event)
    }

    /// (Basics) Esc stops a page that is still loading, once the page itself had no use for the key: WebKit then sends this,
    /// and the key never comes to `keyDown`.
    override func cancelOperation(_ sender: Any?) {
        guard !Self.stopsLoading(in: firstResponder) else { return }
        // (Apple doesn't say that a window has it.)
        if NSWindow.instancesRespond(to: #selector(NSResponder.cancelOperation(_:))) { super.cancelOperation(sender) }
    }

    static func stopsLoading(in responder: NSResponder?) -> Bool {
        guard let tab = (responder as? AereWebView)?.tab, tab.state.isLoading else { return false }
        tab.stopLoading()
        return true
    }

    /// The page has the focus, or a button of the card in its place ("Try Again"), which takes it. A dialog or a banner is no
    /// such card: the page's question is answered first.
    static func isAtPage(_ responder: NSResponder?) -> Bool {
        if responder is AereWebView { return true }
        var view = (responder as? NSButton)?.superview
        while let above = view, !(above is TabNoticeView) { view = above.superview }
        return (view as? TabNoticeView)?.content.coversPage == true
    }

    static func historyStep(for event: NSEvent) -> BrowserShortcut? {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return nil }
        switch event.keyCode {
        case 123: return .back
        case 124: return .forward
        default: return nil
        }
    }

    /// (Basics) The buttons on the side of a mouse: back and forward, on the page under the pointer (`mouseDownObserver`
    /// gives a pane of a Split View the focus first). The page doesn't see them.
    private func takesSideButton(_ event: NSEvent) -> Bool {
        guard [.otherMouseDown, .otherMouseUp, .otherMouseDragged].contains(event.type),
              let step = Self.historyStep(forButton: event.buttonNumber) else { return false }
        if event.type == .otherMouseDown {
            mouseDownObserver?(event)
            // (As for every press on it: an agent driving the page pauses.)
            var view = contentView?.superview.flatMap { contentView?.hitTest($0.convert(event.locationInWindow, from: nil)) }
            while let above = view, !(above is AereWebView) { view = above.superview }
            if let page = view as? AereWebView { AgentInputHooks.webViewReceived(.mouse, in: page.tab) }
            _ = shortcutHandler?.perform(step)
        }
        return true
    }

    static func historyStep(forButton number: Int) -> BrowserShortcut? {
        switch number {
        case 3: .back
        case 4: .forward
        default: nil
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let screen = firstResponder as? ScreenPictureView, screen.takes(event) { return true }
        if event.type == .keyDown { inputObserver?(event) }
        if let shortcut = BrowserShortcut.match(event) {
            // WebKit asks the page and sends the same event again when it had no use for it.
            if shortcut.isOfferedToPage, event !== offeredToPage, firstResponder is AereWebView {
                offeredToPage = event
                if super.performKeyEquivalent(with: event) { return true }
            }
            if shortcut.isOfferedToPage {
                offeredToPage = nil
                if event.isARepeat { return true }  // held down, it would go back and forth
            }
            if shortcutHandler?.perform(shortcut) == true {
                keyObserver?(shortcut)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The key the page in front was asked about last.
    private var offeredToPage: NSEvent?

    private var isReplayingScroll = false
    /// Count of buffered `.undecided` scroll events replayed through AppKit after vertical rejection (diagnostics/tests).
    private(set) var replayedScrollEventCount = 0

    /// Delivers a scroll event buffered during Space-swipe direction detection straight through AppKit's normal
    /// dispatch without re-entering `pointerEventInterceptor`.
    func replayScrollEvent(_ event: NSEvent) {
        replayedScrollEventCount += 1
        isReplayingScroll = true
        defer { isReplayingScroll = false }
        super.sendEvent(event)
    }

    private var isDroppingClick = false
    /// The last press answered a delete question: the rest of a double-click there is dropped too.
    private var questionTookPress = false

    /// (Managing things) The second click of a double-click on a button that removes at once (`removesAtOnce`), and the
    /// click beside a delete question that closes it: true, and nothing sees it, neither its press nor its release.
    private func dropsClick(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            questionTookPress = ItemDeleteConfirm.takesClick(event, in: self) || (questionTookPress && event.clickCount > 1)
            isDroppingClick = questionTookPress
            if isDroppingClick { return true }
            guard event.clickCount > 1, let content = contentView else { return false }
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            isDroppingClick = (content.hitTest(point) as? ScribbleDrawnButton)?.removesAtOnce == true
            return isDroppingClick
        case .leftMouseDragged, .leftMouseUp:
            defer { if event.type == .leftMouseUp { isDroppingClick = false } }
            return isDroppingClick
        default:
            return false
        }
    }

    override func sendEvent(_ event: NSEvent) {
        // Another Mac's screen has the keyboard, with all shortcuts.
        if [.keyDown, .keyUp, .flagsChanged].contains(event.type), let screen = firstResponder as? ScreenPictureView, screen.takes(event) { return }
        // A press beside it takes the keyboard back.
        if event.type == .leftMouseDown, let screen = firstResponder as? ScreenPictureView, !screen.isPressed(event) { makeFirstResponder(nil) }
        if !isReplayingScroll, [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel].contains(event.type) { inputObserver?(event) }
        if event.type == .flagsChanged || event.type == .keyDown || event.type == .leftMouseDown
            || event.type == .rightMouseDown, cueEventHandler?(event) == true { return }
        if event.type == .flagsChanged { tabSwitcherFlagsHandler?(event.modifierFlags) }
        if event.type == .keyDown, tabSwitcherKeyHandler?(event) == true { return }
        if !isReplayingScroll, event.type == .mouseMoved || event.type == .scrollWheel, pointerEventInterceptor?(event) == true { return }
        // Scroll and pinch over an Easel card belong to the canvas, even when a field editor sits under the pointer.
        if event.type == .scrollWheel || event.type == .magnify, let content = contentView,
           var view = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) {
            while !(view is EaselCardView), let up = view.superview { view = up }
            if let card = view as? EaselCardView {
                if event.type == .scrollWheel { card.scrollWheel(with: event) } else { card.magnify(with: event) }
                return
            }
        }
        if dropsClick(event) || takesSideButton(event) { return }
        if event.type == .leftMouseDown || event.type == .rightMouseDown { mouseDownObserver?(event) }
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           escapeHandler?() == true {
            return
        }
        if event.type == .keyDown, keyDownInterceptor?(event) == true { return }
        // ⌃⇥ (and, M13b, any ⌃ shortcut without ⌘) is not a key equivalent; catch it before the web view turns it
        // into focus navigation or text editing. In a terminal only ⌃⇥ is Aere's: the others are the shell's.
        if event.type == .keyDown, event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command),
           event.keyCode == 48 || !(firstResponder is InkTerminalView),
           let shortcut = BrowserShortcut.match(event) {
            if shortcut.isOfferedToPage, event.isARepeat { return }
            if shortcutHandler?.perform(shortcut) == true {
                keyObserver?(shortcut)
                return
            }
        }
        super.sendEvent(event)
    }
}
