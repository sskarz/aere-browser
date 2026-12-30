//
//  AereWebView.swift
//  Aere Browser
//
//  The WKWebView subclass every tab uses, plus the page script that runs in Aere's own content world.
//
//  • AereWebView knows its tab (weakly) so the context menu can offer "Open Link in Peek" next to WebKit's
//    "Open Link in New Window", and so script messages find their tab without a retain cycle.
//  • AerePageScript runs in an isolated WKContentWorld ("aere"): page scripts can't see or call it, but it
//    sees the same DOM and events. It reports the link under a right-click and media state (M5) through the
//    single "aere" message handler, (M12c) login form submissions and focus on login fields, and (M12d) the page's
//    language sample and in-place translation (`window.__aereTranslate`), and (M12f) address form submissions, focus
//    on address fields and filling a chosen address (`window.__aereAddresses`).
//  • ScriptMessageRouter is the one handler object per configuration; it holds nothing, it only forwards
//    a message to the AereWebView's tab (WKUserContentController retains its handlers strongly).
//

import AppKit
import Foundation
import WebKit

@MainActor
final class AereWebView: WKWebView {
    weak var tab: WebKitTab?

    /// WebKit's identifier for its "Open Link in New Window" context-menu item. It is a string WebKit sets
    /// on the NSMenuItem (not an API we call); if a future WebKit renames it, the Peek item goes to the top.
    static let openLinkInNewWindowIdentifier = "WKMenuItemIdentifierOpenLinkInNewWindow"

    /// (M12e) When the page last got a real mouse or key press (system uptime). A notification permission request
    /// counts only shortly after one: a page can fake a gesture inside its own world, but not an NSEvent.
    private(set) var lastUserInputAt: TimeInterval?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { tab?.forgetContextTarget() }  // (a right-click too)
        lastUserInputAt = ProcessInfo.processInfo.systemUptime
        AgentInputHooks.webViewReceived(.mouse, in: tab)  // (M18) a real press pauses an agent driving this tab
        super.mouseDown(with: event)
    }

    // MARK: Files held over the page

    /// (Basics) What Aere can open of the files that are held over the page (empty for anything else), and whether the page had
    /// no use for them where they were last: then they open in tabs. WebKit's own answer is "not here", and nothing happens.
    private var openableFiles: [URL] = []
    private var takesFilesItself = false

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        openableFiles = tab?.openableFiles(on: sender.draggingPasteboard) ?? []
        return answer(super.draggingEntered(sender), to: sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        answer(super.draggingUpdated(sender), to: sender)
    }

    private func answer(_ operation: NSDragOperation, to sender: any NSDraggingInfo) -> NSDragOperation {
        takesFilesItself = operation.isEmpty && !openableFiles.isEmpty && sender.draggingSourceOperationMask.contains(.copy)
        return takesFilesItself ? .copy : operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        (openableFiles, takesFilesItself) = ([], false)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = takesFilesItself ? openableFiles : []
        (openableFiles, takesFilesItself) = ([], false)
        guard !files.isEmpty else { return super.performDragOperation(sender) }
        // The page hears that they are gone, as when they are taken elsewhere.
        super.draggingExited(sender)
        tab?.openDropped(files)
        return true
    }

    override func rightMouseDown(with event: NSEvent) {
        tab?.forgetContextTarget()  // the page says it anew, but only its main frame does
        lastUserInputAt = ProcessInfo.processInfo.systemUptime
        AgentInputHooks.webViewReceived(.mouse, in: tab)
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        AgentInputHooks.webViewReceived(.mouse, in: tab)
        super.otherMouseDown(with: event)
    }

    /// (M16d) ⇧ down or up while the pointer rests on a link (link previews).
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        tab?.webViewModifiersChanged(event.modifierFlags)
    }

    override func keyDown(with event: NSEvent) {
        // (M12e QA, #160) Esc isn't a gesture (WebKit doesn't activate the page for it either).
        if event.keyCode != Self.escapeKeyCode { lastUserInputAt = ProcessInfo.processInfo.systemUptime }
        AgentInputHooks.webViewReceived(event.keyCode == Self.escapeKeyCode ? .escape : .key, in: tab)
        super.keyDown(with: event)
    }

    private static let escapeKeyCode: UInt16 = 53

    /// (Basics) WebKit takes every ⌘ key of the view with the focus, asks the page and hands back what it had no use for. With no
    /// process behind the view (a tab whose address became a download, brought back at the next start; a page that crashed)
    /// nobody is asked and nothing comes back: ⌘Q, ⌘H and ⌘, did nothing.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if tab?.state.isCrashed == true || (!hasCommittedPage && !isLoading) { return false }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: First view

    /// A document has committed in this web view (never true for the empty one it starts with).
    private(set) var hasCommittedPage = false
    /// That document was in a window: WebKit then waits for the page's picture whenever the view comes back to a window
    /// (`WebPageProxy::dispatchActivityStateChange`, `m_viewWasEverInWindow`), but not the first time. A new document
    /// starts over: one from another site gets a new process, which has no picture yet.
    private(set) var pageWasInWindow = false

    func pageDidCommit() {
        hasCommittedPage = true
        pageWasInWindow = shownWindow != nil
        // A new page has no picture to keep: it comes back like any page loaded in the background.
        if isKeptReady { removeFromSuperview() }
    }

    /// What stands over the page of a tab just woken, and whether the page still waits behind one (also on its way from one
    /// pane to another).
    weak var wakeCover: WakeCover?
    var waitsBehindCover = false

    /// The page leaves the window before it ever painted there: its next view is still a first one.
    func pageLeavesUnpainted() { pageWasInWindow = false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, hasCommittedPage { pageWasInWindow = true }
    }

    /// The page left last, which its window keeps hidden for a while (`WebViewHostContainerView.keepReady`). To everything
    /// but WebKit it is out of the window: see `shownWindow`.
    var isKeptReady = false

    // MARK: Undo

    /// This page's own undo stack (WebKit registers a page's edits with its view's undo manager). A window's is shared by
    /// all its pages and text fields, so ⌘Z here could undo what was typed elsewhere: an agent's, the user's (lesson 2333).
    private let pageUndoManager = UndoManager()

    override var undoManager: UndoManager? { pageUndoManager }

    /// Edit ▸ Undo / Redo with the page focused. `WKWebView` has neither, and the window's go to the window's own manager.
    @objc func undo(_ sender: Any?) { AgentInput.runUndo(.undo, on: pageUndoManager) }
    @objc func redo(_ sender: Any?) { AgentInput.runUndo(.redo, on: pageUndoManager) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let isUndo = item.action == #selector(undo(_:))
        guard isUndo || item.action == #selector(redo(_:)) else { return super.validateUserInterfaceItem(item) }
        (item as? NSMenuItem)?.title = isUndo ? pageUndoManager.undoMenuItemTitle : pageUndoManager.redoMenuItemTitle
        return isUndo ? pageUndoManager.canUndo : pageUndoManager.canRedo
    }

    /// (M12e QA, #160) A new document starts without a gesture: a press on the previous page (a link the user
    /// clicked) must not let the page it led to ask for permission.
    func forgetUserInput() {
        lastUserInputAt = nil
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        tab?.decorateContextMenu(menu)
        let center = NotificationCenter.default, chosen = NSMenu.willSendActionNotification
        center.removeObserver(self, name: chosen, object: nil)
        center.addObserver(self, selector: #selector(menuItemChosen), name: chosen, object: menu)
        Self.menuOpenedObserver?(menu)
    }

    @objc private func menuItemChosen(_ note: Notification) {
        guard let tab, let name = (note.userInfo?["MenuItem"] as? NSMenuItem)?.identifier?.rawValue,
              WebKitTab.WebKitMenuItem.opens.contains(name) else { return }
        tab.noteOpenedFromMenu(name == Self.openLinkInNewWindowIdentifier ? tab.contextLinkURL
                               : name == WebKitTab.WebKitMenuItem.openImage ? tab.contextImageURL : nil)
    }

    /// Tests only: sees each right-click menu as it opens (WebKit's items plus Aere's), to choose one of WebKit's own
    /// items the way a person does (the E2E tests for Download Image). Nil in the app.
    static var menuOpenedObserver: ((NSMenu) -> Void)?

    /// (M12c) Password suggestions are for a field that has keyboard focus: they go when the page loses it.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { tab?.webViewDidLoseFocus() }
        return resigned
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { tab?.webViewDidLoseFocus() }
    }

    /// (#2343) Out of every view: a window that shows this tab without its page can have it back.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil, let tab { AereAppController.shared.pageMayBeFree(tab) }
    }

    // MARK: Banner inside the page (2026-12-10 round 2)

    /// A banner drawn over the page inside the web view itself (the "Pop-up blocked" notice), so it moves with the page
    /// wherever the shell shows it and goes with it. It covers the web view; a banner view takes clicks only on its card.
    private(set) var overlayBanner: NSView?

    func setOverlayBanner(_ banner: NSView?) {
        overlayBanner?.removeFromSuperview()
        overlayBanner = banner
        guard let banner else { return }
        banner.frame = bounds
        banner.autoresizingMask = [.width, .height]
        addSubview(banner)
    }
}

extension WKWebView {
    /// The window this page is shown in. Nil for a page a window only keeps ready: `window` isn't, so code that asks
    /// whether a page is on screen, or free to be shown elsewhere, asks this.
    var shownWindow: NSWindow? { (self as? AereWebView)?.isKeptReady == true ? nil : window }
}

/// Aere's isolated script world and the script installed into every tab's configuration.
nonisolated enum AerePageScript {
    static let messageHandlerName = "aere"

    @MainActor static var world: WKContentWorld { WKContentWorld.world(name: "aere") }

    @MainActor static func install(in controller: WKUserContentController, router: ScriptMessageRouter) {
        addScripts(in: controller)
        // An extension page's configuration is a copy of the extension controller's, and copies share their user
        // content controller (lesson 161): adding a second "aere" handler to it raises an exception (a crash).
        controller.removeScriptMessageHandler(forName: messageHandlerName, contentWorld: world)
        controller.add(router, contentWorld: world, name: messageHandlerName)
    }

    /// The user script alone (M6: Boost rebuilds call `removeAllUserScripts()` and add this back; the message
    /// handler survives `removeAllUserScripts`).
    @MainActor static func addScripts(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                                              in: world))
    }

    /// Context-menu link tracking + media reporting/controls (`window.__aereMedia`, called from native code in
    /// the same world), and (M12c) login submissions / login-field focus + `window.__aerePasswords.fill`.
    /// (M17) Injected into every main frame, so it is built once, without comment lines and indentation (`compact`).
    static let source = compact(#"""
    (() => {
      if (window.__aereInstalled) { return; }
      window.__aereInstalled = true;
      const post = (message) => {
        try { window.webkit.messageHandlers.aere.postMessage(message); } catch (e) {}
      };

      // (M9) The page's declared icons, once per document (FaviconStore picks, fetches and validates them).
      const reportIcons = () => {
        const icons = [];
        for (const link of document.querySelectorAll('link[rel][href]')) {
          const rel = String(link.getAttribute('rel') || '').toLowerCase();
          if (!/(^|\s)(icon|apple-touch-icon|apple-touch-icon-precomposed)(\s|$)/.test(rel)) { continue; }
          icons.push({ href: String(link.href || '').slice(0, 2048), rel: rel.slice(0, 64),
                       sizes: String(link.getAttribute('sizes') || '').slice(0, 64),
                       type: String(link.getAttribute('type') || '').slice(0, 64) });
          if (icons.length >= 16) { break; }
        }
        post({ kind: 'icons', icons });
      };
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', reportIcons, { once: true });
      } else {
        reportIcons();
      }

      // (M17) Helpers the password and address parts share (each part keeps its own idea of a field a person can see).
      const visible = (el) => {
        if (!el || !el.isConnected) { return false; }
        const r = el.getBoundingClientRect();
        if (r.width < 1 || r.height < 1) { return false; }
        const s = getComputedStyle(el);
        return s.visibility !== 'hidden' && s.display !== 'none';
      };
      const inViewport = (r) => r.right > 0 && r.bottom > 0 && r.left < innerWidth && r.top < innerHeight;
      const rectOf = (el) => { const r = el.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; };
      const isTextLike = (el) => el instanceof HTMLInputElement && ['text', 'email', 'tel'].includes(el.type);
      // The field a part offers suggestions for: `focus.el`, and `focus.seq` numbering the focus so native code
      // ignores stale messages. The part sets both on `focusin` and reports `<prefix>FieldFocused` itself; this sends
      // `<prefix>FieldBlur` when the field loses focus, `<prefix>FieldKey` on Esc in it, and `<prefix>FieldMoved` when
      // a scroll or resize moves it while it stays `onScreen` (else a blur: the card goes, a click on the field
      // brings it back).
      const fieldFocus = (prefix, onScreen) => {
        const focus = { el: null, seq: 0 };
        document.addEventListener('focusout', (event) => {
          if (event.target !== focus.el) { return; }
          focus.el = null;
          post({ kind: prefix + 'FieldBlur', seq: focus.seq });
        }, true);
        document.addEventListener('keydown', (event) => {
          if (event.key === 'Escape' && focus.el && event.target === focus.el) {
            post({ kind: prefix + 'FieldKey', key: 'Escape', seq: focus.seq });
          }
        }, true);
        let moveFrame = 0;
        const moved = () => {
          if (!focus.el || moveFrame) { return; }
          moveFrame = requestAnimationFrame(() => {
            moveFrame = 0;
            if (!focus.el) { return; }
            if (onScreen(focus.el)) {
              post({ kind: prefix + 'FieldMoved', rect: rectOf(focus.el), seq: focus.seq });
            } else {
              post({ kind: prefix + 'FieldBlur', seq: focus.seq });
            }
          });
        };
        window.addEventListener('scroll', moved, true);
        window.addEventListener('resize', moved);
        return focus;
      };
      // Submitted forms: `send(found, trigger)` reports at once (through `report`); `watch(found, trigger)` reports
      // only when `found.field` goes away (removed or hidden) or the URL changes within 10 s (checked every 150 ms),
      // for a submit that may still fail. Either way, leaving the page within 3 s of `pending.at` reports it.
      const submissions = (report) => {
        const submitted = { pending: null };
        let timer = null;
        submitted.send = (found, trigger) => {
          submitted.pending = null;
          report(found, trigger);
        };
        submitted.watch = (found, trigger) => {
          submitted.pending = { found, trigger, at: Date.now(), until: Date.now() + 10000, href: location.href };
          if (timer) { return; }
          timer = setInterval(() => {
            const p = submitted.pending;
            if (!p || Date.now() > p.until) { clearInterval(timer); timer = null; submitted.pending = null; return; }
            if (!visible(p.found.field) || location.href !== p.href) { submitted.send(p.found, p.trigger); }
          }, 150);
        };
        window.addEventListener('pagehide', () => {
          const p = submitted.pending;
          if (p && Date.now() - p.at < 3000) { submitted.send(p.found, p.trigger); }
        }, true);
        return submitted;
      };

      // (M12c) Login submissions and login-field focus (see PasswordPageScript).
    \#(PasswordPageScript.source)

      // (M12f) Address fields: focus, submissions and filling (see AddressPageScript).
    \#(AddressPageScript.source)

      // (M12d) Page language sample + in-place translation (see TranslationPageScript).
    \#(TranslationPageScript.source)

      document.addEventListener('contextmenu', (event) => {
        const target = event.target;
        const link = target && target.closest ? target.closest('a[href]') : null;
        const image = target && target.tagName === 'IMG' ? String(target.currentSrc || target.src || '') : '';
        post({ kind: 'contextLink', href: link ? link.href : null, image: /^https?:/.test(image) ? image : null });
      }, true);

      const media = () => Array.from(document.querySelectorAll('audio, video'));
      // A video the page hasn't opted out of PiP for (WebKit's requestPictureInPicture doesn't check the
      // attribute once PiP is enabled in preferences, so Aere honours it here).
      // (M13b QA, #232) A video playing with sound comes first, so a muted autoplay "hero" loop above the video
      // the person plays is never the one taken into PiP.
      const audible = (m) => !m.paused && !m.ended && !m.muted && m.volume > 0;
      const pipCandidate = () => media().find((m) => m.tagName === 'VIDEO' && audible(m) && !m.disablePictureInPicture)
        || media().find((m) => m.tagName === 'VIDEO' && !m.paused && !m.disablePictureInPicture)
        || media().find((m) => m.tagName === 'VIDEO' && !m.disablePictureInPicture) || null;
      const pipElement = () => document.pictureInPictureElement
        || media().find((el) => el.webkitPresentationMode === 'picture-in-picture') || null;
      // The element the controls act on: the one playing, else the last one that played, else the first.
      let current = null;
      const target = () => {
        const all = media();
        return all.find((el) => !el.paused) || (current && all.includes(current) ? current : null) || all[0] || null;
      };
      let lastReport = '';
      // (M9) Media Session metadata the page set (read through the shared DOM object; this world can't see or
      // call the page's action handlers).
      const session = () => {
        const s = navigator.mediaSession;
        const meta = s && s.metadata;
        return {
          sessionTitle: meta && meta.title ? String(meta.title).slice(0, 200) : '',
          sessionArtist: meta && meta.artist ? String(meta.artist).slice(0, 200) : '',
          sessionAlbum: meta && meta.album ? String(meta.album).slice(0, 200) : '',
          sessionActions: !!(s && typeof s.callActionHandler === 'function'),
          // (Media controls 2026-12-13) This world can't see which action handlers the page registered (WebKit has no
          // getter and the page world is off limits), so previous / next track are offered for a page that keeps a
          // Media Session of its own: it set metadata (YouTube, Spotify, SoundCloud…). See lesson #1900.
          sessionTracks: !!(s && typeof s.callActionHandler === 'function' && meta && meta.title)
        };
      };
      // (Media controls 2026-12-13) The seekable window of `el` in seconds ([start, end]), or null. A live stream
      // (duration Infinity, or NaN once its metadata is in) can still be sought inside it (DVR window).
      const seekableRange = (el) => {
        try {
          const r = el && el.seekable;
          if (!r || r.length === 0) { return null; }
          const start = r.start(0), end = r.end(r.length - 1);
          return isFinite(start) && isFinite(end) && end > start ? [start, end] : null;
        } catch (e) { return null; }
      };
      const isLive = (el) => !!el && (el.duration === Infinity || (isNaN(el.duration) && el.readyState >= 1));
      // Where a seek to `seconds` lands: inside the seekable window when there is one (never past a live edge, also
      // for a live player that reports a large finite duration), else inside [0, duration]; null when it can't seek.
      const seekTarget = (el, seconds) => {
        if (!el || !isFinite(seconds)) { return null; }
        const range = seekableRange(el);
        if (range) { return Math.min(range[1], Math.max(range[0], seconds)); }
        if (isFinite(el.duration) && el.duration > 0) { return Math.min(el.duration, Math.max(0, seconds)); }
        return null;
      };
      const report = (force) => {
        const el = target();
        const state = Object.assign({
          kind: 'media',
          present: !!el,
          playing: media().some((m) => !m.paused && !m.ended),
          muted: el ? el.muted : false,
          pip: !!pipElement(),
          video: el ? el.tagName === 'VIDEO' : false,
          pipAllowed: !!pipCandidate(),
          // (M13b QA, #232) Auto-PiP only takes a video that plays with sound (not a muted autoplay loop).
          autoPiP: media().some((m) => m.tagName === 'VIDEO' && audible(m) && !m.disablePictureInPicture),
          title: document.title || ''
        }, session());
        // (M9) Duration is part of the state; the elapsed time rides along without making a report on its own
        // (a seek forces one).
        state.duration = el && isFinite(el.duration) ? el.duration : -1;
        // (Media controls 2026-12-13) Live streams get no timeline; skips stay inside the seekable window.
        state.live = isLive(el);
        state.canSeek = !!el && ((isFinite(el.duration) && el.duration > 0) || !!seekableRange(el));
        // A playing element that is buffering (no data for the next frame) isn't moving: rate 0 until 'playing'.
        const stalled = !!el && !el.paused && el.readyState < 3;
        state.rate = stalled ? 0 : (el && isFinite(el.playbackRate) ? el.playbackRate : 1);
        const key = JSON.stringify(state);
        state.currentTime = el && isFinite(el.currentTime) ? el.currentTime : -1;
        if (key === lastReport && !force) { return; }
        lastReport = key;
        post(state);
      };
      // (Media controls 2026-12-13) A seek, a rate change, a stall and the restart after it re-anchor the elapsed time
      // the app extrapolates (forced reports); `loadedmetadata` tells a live stream from one still loading.
      const anchors = new Set(['seeked', 'ratechange', 'waiting', 'playing']);
      for (const type of ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied', 'durationchange', 'seeked',
                          'ratechange', 'waiting', 'loadedmetadata',
                          'enterpictureinpicture', 'leavepictureinpicture', 'webkitpresentationmodechanged']) {
        document.addEventListener(type, (event) => {
          if (event.target instanceof HTMLMediaElement) { current = event.target; }
          report(anchors.has(type));
        }, true);
      }

      // (#432) Play and pause go through the page's own Media Session handler first, as a hardware media key does:
      // a player such as YouTube's puts a video that was paused behind its back straight back to playing, so a
      // bare element.pause() didn't stick. Without a handler (callActionHandler missing, or none registered) the
      // elements are driven directly as before.
      const viaSession = (action) => {
        const s = navigator.mediaSession;
        if (!s || typeof s.callActionHandler !== 'function') { return false; }
        try { s.callActionHandler({ action }); return true; } catch (e) { return false; }
      };
      // (#912) A page without a "play" handler: WebKit's callActionHandler doesn't throw and falls back only for an
      // element with an audio session, so a video without an audio track stayed paused. The element is played
      // directly when it is still paused shortly after the session was asked.
      // (#921) That wait is a pending intent: a pause (or a second toggle) inside it cancels it, so the last press
      // wins instead of the late fallback resuming a video the person just paused.
      const pendingPlays = new Set();
      const cancelPendingPlays = () => {
        const had = pendingPlays.size > 0;
        pendingPlays.forEach((timer) => clearTimeout(timer));
        pendingPlays.clear();
        return had;
      };
      const playElement = (el) => {
        if (!viaSession('play')) { el.play().catch(() => {}); return; }
        const timer = setTimeout(() => {
          pendingPlays.delete(timer);
          if (el.paused && el.isConnected) { el.play().catch(() => {}); }
        }, 120);
        pendingPlays.add(timer);
      };
      // (#920) The miniplayer HUD passes the element it shows: a page with another playing element (a muted hero
      // loop) must not be the one that gets paused or played. Without an element: "the playing one, else the last
      // that played" as before (Now Playing).
      const pick = (only) => (only && only.tagName && /^(AUDIO|VIDEO)$/.test(only.tagName)) ? only : null;
      const pauseElements = (only) => {
        viaSession('pause');
        if (only) { if (!only.paused) { only.pause(); } return; }
        for (const m of media()) { if (!m.paused) { m.pause(); } }
      };
      window.__aereMedia = {
        // (M9) Now Playing remote commands.
        play(only) {
          const el = pick(only) || target();
          if (!el) { return 'none'; }
          if (el.paused) { playElement(el); }
          return 'play';
        },
        pause(only) {
          const el = pick(only) || target();
          if (!el) { return 'none'; }
          cancelPendingPlays();
          pauseElements(pick(only));
          return 'pause';
        },
        sessionAction(action) {
          const s = navigator.mediaSession;
          if (!s || typeof s.callActionHandler !== 'function') { return 'unsupported'; }
          try { s.callActionHandler({ action }); return 'ok'; } catch (e) { return 'error:' + (e && e.name); }
        },
        toggle(only) {
          const picked = pick(only);
          const el = picked || target();
          if (!el) { return 'none'; }
          // A play still waiting for its fallback counts as playing: this press is the pause.
          if (cancelPendingPlays()) { pauseElements(picked); return 'pause'; }
          if (el.paused) { playElement(el); return 'play'; }
          pauseElements(picked);
          return 'pause';
        },
        // (Media controls 2026-12-13) Skip by `delta` seconds / seek to `seconds` on the element the controls act on
        // (`only` as in play / pause). Clamped to the media (a live stream: its seekable window, never past the live
        // edge). Answers the new time, 'none' (no media) or 'unseekable'.
        skip(delta, only) {
          const el = pick(only) || target();
          if (!el) { return 'none'; }
          const next = seekTarget(el, (isFinite(el.currentTime) ? el.currentTime : 0) + Number(delta));
          if (next === null) { return 'unseekable'; }
          el.currentTime = next;
          // Report the new position now: 'seeked' waits for the seek to finish, which a page in a background tab
          // may not do until it is shown.
          report(true);
          return next;
        },
        seekTo(seconds, only) {
          const el = pick(only) || target();
          if (!el) { return 'none'; }
          const next = seekTarget(el, Number(seconds));
          if (next === null) { return 'unseekable'; }
          el.currentTime = next;
          // Report the new position now: 'seeked' waits for the seek to finish, which a page in a background tab
          // may not do until it is shown.
          report(true);
          return next;
        },
        setMuted(muted) {
          for (const el of media()) { el.muted = muted; }
          report();
          return muted;
        },
        async enterPiP(dryRun) {
          const el = pipCandidate();
          if (!el) {
            return media().some((m) => m.tagName === 'VIDEO') ? 'error:InvalidStateError' : 'no-video';
          }
          // (M13b QA) Tests: answer as a real request would, and remember which video, without opening a PiP window.
          if (dryRun === true) {
            window.__aereMedia.lastPiPCandidate = el.id || el.currentSrc || 'video';
            return 'ok';
          }
          try {
            if (el.requestPictureInPicture) { await el.requestPictureInPicture(); }
            else if (el.webkitSetPresentationMode) { el.webkitSetPresentationMode('picture-in-picture'); }
            report();
            return 'ok';
          } catch (error) {
            return 'error:' + (error && error.name ? error.name : String(error));
          }
        },
        report() { lastReport = ''; report(); return true; }
      };
    })();
    """#)
}

/// The "aere" script message handler. Holds no state, so WKUserContentController's strong reference to it
/// can't keep a tab alive.
final class ScriptMessageRouter: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView as? AereWebView, let body = message.body as? [String: Any] else { return }
        if body["kind"] as? String == "look" {
            if let tab = webView.tab { PageLook.heard(body, in: message.frameInfo, of: tab) }
            return
        }
        let origin = message.frameInfo.securityOrigin
        webView.tab?.didReceivePageMessage(body, isMainFrame: message.frameInfo.isMainFrame,
                                           frameOrigin: PasswordPolicy.origin(scheme: origin.protocol, host: origin.host,
                                                                              port: origin.port))
    }
}
