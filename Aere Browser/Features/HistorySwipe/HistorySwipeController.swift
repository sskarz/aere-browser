//
//  HistorySwipeController.swift
//  Aere Browser
//
//  (Ink Nudge) One window's back / forward swipe over the page card (docs/features/history-swipe.md). It is offered
//  every phased scroll event of a gesture that begins over the page card (`BrowserWindowController.handlePointerEvent`),
//  feeds `HistorySwipeModel`, and:
//
//  • asks the page whether it could scroll that way: WebKit's pinned state of the main frame (`_pinnedState`, guarded)
//    and, from the moment the fingers touch (`mayBegin`), a small script in Aere's isolated world that looks under the
//    pointer for an element scrolling sideways (a carousel, an `overflow-x` box) or a cross-origin frame. While it
//    decides (at most `HistorySwipeModel.probeTimeout` after the gesture began) the events go on to WebKit as they
//    come, so the page's own scrolling is never held up;
//  • asks whether the page handled the gesture's first wheel events itself (`preventDefault()`: a map, a canvas app,
//    a script carousel; `HistorySwipePageFeature`). Until the page has answered, even a claimed gesture's events go on
//    to the page and a release waits for the answer (at most `wheelVerdictWait`); a page that cancelled one keeps the
//    whole gesture, the swipe's look goes at once and nothing navigates. This is how WebKit's own swipe decided;
//  • while the swipe tracks: nudges the page's web view 8 % of the fingers' travel (a layer transform inside the
//    pane's clip, never a resize) and brings the ink arrow badge in from the pane's edge;
//  • on commit: navigates at once, covers the page with the snapshot taken at the claim and cross-fades it off as soon
//    as the new page is on screen (never later than `commitWait`), and pops the badge out;
//  • on cancel: nudge and badge go back.
//
//  Reduce Motion: nothing moves; the badge sits at its resting spot and fades with the progress, arming is instant, a
//  commit is a 0.1 s cross-fade and a cancel fades the badge out. Every length is an `AereMotion` token, every run
//  goes through `AereMotion` (its gates and test clock).
//

import AppKit
import QuartzCore
import WebKit

@MainActor
final class HistorySwipeController {
    /// The page a gesture is over: the pane (full card or a Split View pane), its live web view and tab.
    struct Target {
        weak var pane: TabPaneView?
        weak var webView: WKWebView?
        weak var tab: BrowserTabHandle?
    }

    /// What the page under the pointer said: whether something there can still scroll left / right, and whether the
    /// pointer is over a frame the script can't look into (a cross-origin iframe: never claimed).
    struct PageAnswer: Equatable {
        var canScrollLeft = false
        var canScrollRight = false
        var opaque = false
    }

    // MARK: Window glue (set by BrowserWindowController+HistorySwipe)

    /// The page under a window point, when a swipe may start there now (nil: not over a page, or something else is
    /// going on: an overlay, the Command Bar, Peek, find, a Space slide…).
    var findTarget: ((NSPoint) -> Target?)?
    /// Hands an event on to the view under the pointer (`BrowserWindow.replayScrollEvent`).
    var replay: ((NSEvent) -> Void)?
    var window: (() -> NSWindow?)?

    // MARK: Tests

    /// Tests: the system's "Swipe between pages" setting (nil = `NSEvent.isSwipeTrackingFromScrollEventsEnabled`).
    static var trackingEnabledOverride: Bool?
    /// Tests: the page's answer, instead of the script (nil = ask the page).
    static var pageAnswerOverride: ((WKWebView) -> PageAnswer?)?
    /// Tests: the pinned state instead of WebKit's (nil = ask WebKit).
    static var pinnedOverride: ((WKWebView) -> (left: Bool, right: Bool)?)?

    static var isTrackingEnabled: Bool { trackingEnabledOverride ?? NSEvent.isSwipeTrackingFromScrollEventsEnabled }
    /// Longest the snapshot waits for the new page before fading anyway.
    static let commitWait = AereMotion.Timing.historySwipeCommitWait

    // MARK: Counters (tests, diagnostics)

    private(set) var claims = 0
    private(set) var commits = 0
    private(set) var cancels = 0
    private(set) var aborts = 0
    private(set) var swallowedEvents = 0
    private(set) var replayedEvents = 0
    private(set) var refusedGestures = 0
    private(set) var pageQuestions = 0
    private(set) var pageAnswersLate = 0
    private(set) var armHaptics = 0
    private(set) var coverFades = 0
    private(set) var lastOutcome: HistorySwipeModel.Outcome?
    private(set) var lastNavigation: HistorySwipeDirection?

    // MARK: State

    private var model = HistorySwipeModel()

    /// Did the page cancel a horizontal wheel event of this gesture? (`HistorySwipePageFeature`)
    enum WheelVerdict { case unknown, kept, cancelled }
    private(set) var wheelVerdict = WheelVerdict.unknown
    /// Tests: every gesture starts with this verdict (nil = wait for the page's report).
    static var wheelVerdictOverride: WheelVerdict?
    /// Longest a release waits for the page's report before committing anyway (a page whose script can't run).
    static let wheelVerdictWait: TimeInterval = 0.15
    private var pendingCommit: HistorySwipeModel.Finish?
    private var lastEvent: NSEvent?
    private var endSentToPage = false
    /// Momentum the page has started getting (verdict unknown): it gets the rest of it too.
    private var forwardingMomentum = false
    /// When this gesture began, as the page script's clock reads it (epoch ms); older reports are an earlier gesture's.
    private var gestureStartEpoch: Double = 0

    static func epochMilliseconds(of event: NSEvent) -> Double {
        (Date().timeIntervalSince1970 - (ProcessInfo.processInfo.systemUptime - event.timestamp)) * 1000
    }
    private(set) var wheelReports = 0
    private(set) var pageKeptGestures = 0
    private(set) var forwardedWhileWaiting = 0
    private(set) var endsSentToPage = 0
    private var gesture = Target()
    private var gestureID = 0
    private var probe: Probe?
    private var probeID = 0
    private var timeoutScheduled = false
    private(set) var session: Session?

    private struct Probe {
        let id: Int
        weak var webView: WKWebView?
        let startedAt: TimeInterval
        /// Where it asked (window coordinates), and whether it was asked at `mayBegin` and not yet used by a gesture.
        let point: NSPoint
        var awaitsGesture: Bool
        var done = false
        var answer: PageAnswer?
    }

    /// The look of one swipe, from the claim until the last run lands.
    final class Session {
        enum Stage { case tracking, committing, cancelling }
        let direction: HistorySwipeDirection
        weak var pane: TabPaneView?
        weak var webView: WKWebView?
        weak var tab: BrowserTabHandle?
        let overlay: HistorySwipeOverlayView
        let reduced: Bool
        let paneMasked: Bool
        var stage = Stage.tracking
        var snapshot: CGImage?
        var nudge: CGFloat = 0
        var progress: CGFloat = 0
        var armRun: AereMotion.Run?
        var runs: [AereMotion.Run] = []
        /// Runs and waits still to land before the overlay goes.
        var outstanding = 0
        var coverFading = false
        var commitTimeout: DispatchWorkItem?
        /// A same-document back / forward (no commit) shows up as the address changing while nothing loads.
        var addressWatch: ObservationLoop?
        var commitNotice: UUID?

        init(direction: HistorySwipeDirection, target: Target, overlay: HistorySwipeOverlayView, reduced: Bool, paneMasked: Bool) {
            self.direction = direction
            pane = target.pane
            webView = target.webView
            tab = target.tab
            self.overlay = overlay
            self.reduced = reduced
            self.paneMasked = paneMasked
        }
    }

    /// Holding, tracking or swallowing a gesture, or its look still on screen.
    var isActive: Bool { model.ownsGesture || session != nil }
    var isTracking: Bool { model.isTracking }
    var phaseName: String { model.phaseName }
    var progress: CGFloat { model.progress }
    var nudge: CGFloat { model.nudge }
    var isArmed: Bool { model.isArmed }
    /// The page under the fingers has answered the question asked at `mayBegin` / `began` (tests).
    var hasPageAnswer: Bool { probe?.done == true }
    /// What it said (nil: no answer, or the script couldn't run).
    var pageAnswer: PageAnswer? { probe?.answer }
    /// The badge on screen (tests).
    var badge: HistorySwipeBadgeView? { session?.overlay.badge }

    // MARK: Events

    /// Fingers touched over the page card: start asking the page now, so the answer is in by the time the fingers
    /// have moved far enough to decide.
    func noteMayBegin(at windowPoint: NSPoint) {
        guard Self.isTrackingEnabled, let target = findTarget?(windowPoint), let tab = target.tab,
              tab.state.canGoBack || tab.state.canGoForward else { return }
        startProbe(target, at: windowPoint, forMayBegin: true)
    }

    /// The rest of a gesture (or the momentum) the swipe holds: true = route it to `handle(_:)`.
    func owns(_ event: NSEvent) -> Bool {
        if !event.momentumPhase.isEmpty { return model.isSwallowingMomentum }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) { return false }
        return model.ownsGesture
    }

    /// A new gesture began (anywhere): one the swipe still held lost its end.
    func gestureBegan() {
        // A release still waiting for the page's report: the fingers moved on, so it goes ahead now.
        if let pending = pendingCommit {
            pendingCommit = nil
            wheelVerdict = .kept
            finished(pending)
        }
        if model.isTracking {
            if let finish = model.abandon() { finished(finish) }
            model.reject()
        } else if model.isUndecided || model.isAwaitingPage {
            model.reject()
        } else if model.isAbandoned {
            model.reject()
        }
        // An earlier swipe's momentum ends with any new gesture (over the sidebar too).
        model.clearMomentum()
    }

    /// A gesture began over the page card. True = the event is the swipe's (or passed on by it); false = the page's.
    func begin(_ event: NSEvent, at windowPoint: NSPoint) -> Bool {
        gestureBegan()
        // The last swipe's page is still on its way: its cover fades as usual and this gesture is the page's (a swipe
        // now would read the old page's history).
        if session?.stage == .committing {
            gestureID += 1
            refusedGestures += 1
            model.reject()
            return false
        }
        // A commit / cancel still landing lands first; the new gesture starts from rest.
        finishLookNow()
        gestureID += 1
        timeoutScheduled = false
        guard Self.isTrackingEnabled, let target = findTarget?(windowPoint), let tab = target.tab,
              let webView = target.webView, tab.state.canGoBack || tab.state.canGoForward,
              abs(webView.magnification - 1) < 0.01, let sample = SpaceSwipeTracker.sample(for: event) else {
            refusedGestures += 1
            model.reject()
            return false
        }
        gesture = target
        wheelVerdict = Self.wheelVerdictOverride ?? .unknown
        pendingCommit = nil
        endSentToPage = false
        forwardingMomentum = false
        gestureStartEpoch = Self.epochMilliseconds(of: event)
        lastEvent = event
        model.width = webView.bounds.width
        model.naturalScrolling = event.isDirectionInvertedFromDevice
        model.canGo = { [weak tab] direction in
            guard let tab else { return false }
            return direction == .back ? tab.state.canGoBack : tab.state.canGoForward
        }
        model.edge = { [weak self] scrollsLeft in self?.edgeAnswer(contentScrollsLeft: scrollsLeft) ?? .blocked }
        // Only this gesture's own `mayBegin` answer is used (same page, same spot, just now); otherwise ask again: an
        // earlier gesture's answer was taken somewhere else, before that gesture scrolled anything.
        if let probe, probe.awaitsGesture, probe.webView === webView,
           hypot(probe.point.x - windowPoint.x, probe.point.y - windowPoint.y) <= 4,
           ProcessInfo.processInfo.systemUptime - probe.startedAt < 1 {
            self.probe?.awaitsGesture = false
        } else {
            startProbe(target, at: windowPoint, forMayBegin: false)
        }
        return apply(model.feed(sample), event: event)
    }

    /// The next event of a gesture the swipe holds (`owns(_:)`).
    func handle(_ event: NSEvent) -> Bool {
        lastEvent = event
        guard let sample = SpaceSwipeTracker.sample(for: event) else {
            // `.stationary` (and the like): the page's while undecided or while the page hasn't answered (an abandoned
            // gesture's rest is swallowed).
            if model.isAbandoned { return true }
            if model.isUndecided || model.isAwaitingPage || wheelVerdict == .unknown {
                replayed(event)
                return true
            }
            return model.ownsGesture
        }
        return apply(model.feed(sample), event: event)
    }

    /// Esc, a tab switch, an overlay, the window closing: the swipe ends at once, without navigating, and leaves nothing
    /// behind (no badge, no nudge, no snapshot). True if there was anything to end.
    @discardableResult
    func abort() -> Bool {
        // Esc is the swipe's only while one is on screen; an undecided or already-ended gesture lets Esc do its usual job.
        let had = model.isTracking || session?.stage == .tracking
        pendingCommit = nil
        // The page got the gesture's first moves: it gets a zero-length end, and the rest is swallowed.
        if wheelVerdict == .unknown, model.isTracking || model.isUndecided || model.isAwaitingPage {
            sendEndToPage()
            wheelVerdict = .kept
        }
        if let finish = model.abandon() { lastOutcome = finish.outcome }
        if session != nil { aborts += 1 }
        teardown()
        return had
    }

    // MARK: Model results

    private func apply(_ result: HistorySwipeModel.Result, event: NSEvent?) -> Bool {
        var used = false
        switch result.disposition {
        case .pass:
            used = false
        case .hold:
            // Deciding: the page has the event at once (nothing is held back).
            if let event { replayed(event) }
            scheduleTimeoutIfAwaiting()
            used = event != nil
        case .consume:
            if let event {
                let isMomentum = !event.momentumPhase.isEmpty
                if wheelVerdict == .unknown || (forwardingMomentum && isMomentum) {
                    // The page hasn't said whether it handles this gesture: it still gets the event (and, once it has
                    // some of the momentum, the rest of it, so WebKit's momentum ends cleanly).
                    forwardedWhileWaiting += 1
                    if isMomentum { forwardingMomentum = true }
                    if event.phase.contains(.ended) || event.phase.contains(.cancelled) { endSentToPage = true }
                    replayed(event)
                } else {
                    swallowedEvents += 1
                }
            }
            used = event != nil
        case .replay:
            if let event { replayed(event) }
            used = event != nil
        }
        // A finish in the same result as a claim belongs to the gesture before (its end never came): land it first.
        if let finish = result.finish, result.claimed != nil { finished(finish) }
        if let direction = result.claimed { claimed(direction) }
        if result.progress != nil || result.nudge != nil { show(progress: model.progress, nudge: model.nudge) }
        if let armed = result.armed { arm(armed) }
        if let finish = result.finish, result.claimed == nil { finished(finish) }
        if result.claimed != nil, wheelVerdict == .kept { sendEndToPage() }
        return used
    }

    // MARK: The page's own wheel handling

    /// `HistorySwipePageFeature`: a frame of `webView` saw a horizontal wheel event, `cancelled` by the page or not.
    func pageHandledWheel(in webView: WKWebView, cancelled: Bool, at epochMilliseconds: Double?) {
        wheelReports += 1
        // An earlier gesture's report (it can arrive just after this one began) says nothing about this one.
        if let time = epochMilliseconds, time < gestureStartEpoch - 20 { return }
        guard webView === gesture.webView, wheelVerdict == .unknown,
              model.isUndecided || model.isAwaitingPage || model.isTracking || pendingCommit != nil else { return }
        if cancelled {
            wheelVerdict = .cancelled
            pageKeptGestures += 1
            SwipeLog.write("history: the page handles the wheel itself")
            // The page's gesture: the look goes at once, nothing navigates, the rest of the gesture (and its
            // momentum) passes.
            if model.isTracking || pendingCommit != nil { lastOutcome = .cancelled }
            pendingCommit = nil
            if model.ownsGesture || model.isSwallowingMomentum { model.reject() }
            teardown()
            return
        }
        wheelVerdict = .kept
        if model.isTracking || pendingCommit != nil { sendEndToPage() }
        if let pending = pendingCommit {
            pendingCommit = nil
            finished(pending)
        }
    }

    /// WebKit saw the gesture begin (and its first moves) before the swipe took it: a zero-length end, so its scroll
    /// state (latching, rubber-band) ends with it.
    private func sendEndToPage() {
        guard !endSentToPage, let cg = lastEvent?.cgEvent?.copy() else { return }
        endSentToPage = true
        for field: CGEventField in [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                                    .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2] {
            cg.setIntegerValueField(field, value: 0)
        }
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: 4)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        guard let event = NSEvent(cgEvent: cg) else { return }
        endsSentToPage += 1
        replay?(event)
    }

    private func replayed(_ event: NSEvent) {
        replayedEvents += 1
        replay?(event)
    }

    private func scheduleTimeoutIfAwaiting() {
        guard model.isAwaitingPage, !timeoutScheduled else { return }
        timeoutScheduled = true
        let id = gestureID
        // Measured from `began` (event times share the uptime clock), not from this event.
        let left = (model.awaitingDeadline ?? 0) - ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + min(HistorySwipeModel.probeTimeout, max(0, left))) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.gestureID == id, self.model.isAwaitingPage else { return }
                self.pageAnswersLate += 1
                _ = self.apply(self.model.resolve(timedOut: true), event: nil)
            }
        }
    }

    // MARK: Asking the page

    private func startProbe(_ target: Target, at windowPoint: NSPoint, forMayBegin: Bool) {
        guard let webView = target.webView else { return }
        probeID += 1
        let id = probeID
        probe = Probe(id: id, webView: webView, startedAt: ProcessInfo.processInfo.systemUptime, point: windowPoint,
                      awaitsGesture: forMayBegin)
        pageQuestions += 1
        if let override = Self.pageAnswerOverride {
            probe?.done = true
            probe?.answer = override(webView)
            return
        }
        var point = webView.convert(windowPoint, from: nil)
        if !webView.isFlipped { point.y = webView.bounds.height - point.y }
        let zoom = max(0.1, webView.pageZoom)
        webView.callAsyncJavaScript(Self.probeScript, arguments: ["x": Double(point.x / zoom), "y": Double(point.y / zoom)],
                                    in: nil, in: AerePageScript.world) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.probe?.id == id else { return }
                var answer: PageAnswer?
                if case .success(let value) = result, let dict = value as? [String: Any] {
                    answer = PageAnswer(canScrollLeft: (dict["l"] as? Bool) ?? false,
                                        canScrollRight: (dict["r"] as? Bool) ?? false,
                                        opaque: (dict["x"] as? Bool) ?? false)
                }
                self.probe?.done = true
                self.probe?.answer = answer
                if self.model.isAwaitingPage { _ = self.apply(self.model.resolve(timedOut: false), event: nil) }
            }
        }
    }

    /// Whether the page lets a swipe have a gesture that would scroll its content left (true) / right (false).
    private func edgeAnswer(contentScrollsLeft left: Bool) -> HistorySwipeModel.EdgeAnswer {
        guard let webView = gesture.webView, wheelVerdict != .cancelled else { return .blocked }
        let pinned = Self.pinnedEdges(of: webView)
        if let pinned, !(left ? pinned.left : pinned.right) { return .blocked }
        guard let probe, probe.webView === webView, probe.done else { return .pending }
        guard let answer = probe.answer else {
            // The script couldn't run (a page with no DOM to ask, a crashed process): WebKit's pinned state alone.
            return pinned != nil ? .free : .blocked
        }
        if answer.opaque { return .blocked }
        return (left ? answer.canScrollLeft : answer.canScrollRight) ? .blocked : .free
    }

    /// WebKit's private `_pinnedState` (`_WKRectEdge`: left = 1 << CGRectMinXEdge, right = 1 << CGRectMaxXEdge):
    /// whether the main frame is scrolled to its left / right edge. Nil without the API.
    static func pinnedEdges(of webView: WKWebView) -> (left: Bool, right: Bool)? {
        if let override = pinnedOverride { return override(webView) }
        guard webView.responds(to: pinnedStateSelector),
              let raw = (webView.value(forKey: "_pinnedState") as? NSNumber)?.uintValue else { return nil }
        return (raw & 1 != 0, raw & 4 != 0)
    }

    private static let pinnedStateSelector = NSSelectorFromString("_pinnedState")

    /// Looks under the pointer (CSS pixels `x`, `y`) for something that scrolls sideways: every element up from the
    /// one hit (through open shadow roots), then the frame's own scrolling, then into same-origin frames. A
    /// cross-origin frame can't be looked into: `x` (opaque). Runs in Aere's isolated world.
    static let probeScript = """
    const answer = {l: false, r: false, x: false};
    const note = (pos, max) => { if (pos > 0.5) answer.l = true; if (pos < max - 0.5) answer.r = true; };
    let doc = document, px = x, py = y;
    for (let depth = 0; depth < 6 && doc; depth++) {
      const win = doc.defaultView;
      let el = doc.elementFromPoint(px, py);
      while (el && el.shadowRoot && el.shadowRoot.elementFromPoint) {
        const inner = el.shadowRoot.elementFromPoint(px, py);
        if (!inner || inner === el) break;
        el = inner;
      }
      for (let node = el; node && node.nodeType === 1; ) {
        if (node !== doc.documentElement && node !== doc.body) {
          const style = win.getComputedStyle(node);
          const ox = style.overflowX;
          if ((ox === 'auto' || ox === 'scroll' || ox === 'overlay') && node.scrollWidth > node.clientWidth + 1) {
            const max = node.scrollWidth - node.clientWidth;
            note(style.direction === 'rtl' ? max + node.scrollLeft : node.scrollLeft, max);
          }
        }
        node = node.parentElement || (node.getRootNode && node.getRootNode().host) || null;
      }
      const root = doc.scrollingElement || doc.documentElement;
      if (root) {
        const rs = win.getComputedStyle(doc.documentElement), bs = doc.body ? win.getComputedStyle(doc.body) : rs;
        const clipped = v => v === 'hidden' || v === 'clip';
        const max = root.scrollWidth - win.innerWidth;
        if (max > 1 && !clipped(rs.overflowX) && !clipped(bs.overflowX)) {
          note(rs.direction === 'rtl' ? max + win.scrollX : win.scrollX, max);
        }
      }
      if (!el || (el.tagName !== 'IFRAME' && el.tagName !== 'FRAME' && el.tagName !== 'OBJECT' && el.tagName !== 'EMBED')) break;
      let inner = null;
      try { inner = el.contentDocument; } catch (e) { inner = null; }
      if (!inner) { answer.x = true; break; }
      const rect = el.getBoundingClientRect();
      px -= rect.left + el.clientLeft;
      py -= rect.top + el.clientTop;
      doc = inner;
    }
    return answer;
    """

    // MARK: The look

    private func claimed(_ direction: HistorySwipeDirection) {
        claims += 1
        guard let pane = gesture.pane, let webView = gesture.webView else { return }
        teardown()
        pane.wantsLayer = true
        let overlay = HistorySwipeOverlayView(direction: direction)
        overlay.frame = pane.bounds
        overlay.autoresizingMask = [.width, .height]
        pane.addSubview(overlay)
        let session = Session(direction: direction, target: gesture, overlay: overlay, reduced: AereTheme.reduceMotion,
                              paneMasked: pane.layer?.masksToBounds ?? false)
        pane.layer?.masksToBounds = true
        pane.onContentWillLeave = { [weak self, weak webView] view in
            guard let self, view === webView else { return }
            self.abort()
        }
        self.session = session
        overlay.badge.setProgress(0, drawsArrow: !session.reduced)
        overlay.badge.setArmed(false)
        // A picture of the page as it is now, for the cross-fade after the commit (taken off the main thread's way;
        // a commit before it arrives just swaps the page).
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        webView.takeSnapshot(with: configuration) { [weak session] image, _ in
            MainActor.assumeIsolated {
                session?.snapshot = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
        }
    }

    private func show(progress: CGFloat, nudge: CGFloat) {
        guard let session, session.stage == .tracking else { return }
        session.progress = progress
        let badge = session.overlay.badge
        if session.reduced {
            badge.place(offset: 0, opacity: Float(0.25 + 0.75 * progress))
            badge.setProgress(progress, drawsArrow: false)
            return
        }
        session.nudge = nudge
        Self.setTransform(of: session.webView, x: nudge)
        badge.place(offset: badge.rideInOffset(for: progress), opacity: 1)
        badge.setProgress(progress, drawsArrow: true)
    }

    private func arm(_ armed: Bool) {
        guard let session, session.stage == .tracking else { return }
        let badge = session.overlay.badge
        let was = badge.isArmed
        guard was != armed else { return }
        session.armRun?.finish()
        session.armRun = nil
        badge.setArmed(armed)
        if !session.reduced, let plan = AereMotion.plan(.historySwipeArm, window: window?()) {
            session.armRun = AereMotion.start(.historySwipeArm, plan: plan, steps: badge.armSteps(from: was))
        }
        if armed {
            armHaptics += 1
            if !AereLaunchOptions.current.isXCTestHost {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    private func finished(_ finish: HistorySwipeModel.Finish) {
        lastOutcome = finish.outcome
        switch finish.outcome {
        case .committed where wheelVerdict == .unknown && pendingCommit == nil:
            // Let go before the page said whether it handles the wheel: wait for it (briefly), the look held as is.
            pendingCommit = finish
            let id = gestureID
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.wheelVerdictWait) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.gestureID == id, let pending = self.pendingCommit else { return }
                    SwipeLog.write("history: no wheel report from the page; committing")
                    self.pendingCommit = nil
                    self.wheelVerdict = .kept
                    self.finished(pending)
                }
            }
        case .committed(let direction): commit(direction)
        case .cancelled: cancel()
        }
    }

    private func commit(_ direction: HistorySwipeDirection) {
        commits += 1
        lastNavigation = direction
        let tab = session?.tab ?? gesture.tab
        guard let session, let webView = session.webView else {
            navigate(tab, direction)
            return
        }
        session.stage = .committing
        session.armRun?.finish()
        session.armRun = nil
        let window = window?()
        let badge = session.overlay.badge
        // The badge pops out (Reduce Motion: it only fades).
        if let plan = AereMotion.plan(.historySwipeBadgeOut, window: window) {
            let from = badge.content.transform
            let to = session.reduced ? from : badge.transform(offset: badge.rideInOffset(for: session.progress),
                                                               scale: HistorySwipeBadgeView.popScale)
            run(.historySwipeBadgeOut, plan, session, steps: [
                .init(layer: badge.content, keyPath: "transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: to)),
                .init(layer: badge.content, keyPath: "opacity", from: badge.content.opacity, to: Float(0)),
            ])
        } else {
            badge.isHidden = true
        }
        // The page: the outgoing page's picture covers the swap and fades off the new page; the nudge returns under it.
        let fadePlan = AereMotion.plan(.historySwipeCommitFade, window: window).map { plan in
            session.reduced ? AereMotion.Plan(duration: AereMotion.reducedMaximum, reduced: true) : plan
        }
        if let fadePlan, let snapshot = session.snapshot {
            session.overlay.showCover(snapshot, offset: session.nudge)
            Self.setTransform(of: webView, x: 0)
            session.outstanding += 1
            navigate(session.tab, direction)
            waitForNewPage(session, webView: webView, plan: fadePlan)
        } else {
            if let fadePlan, !session.reduced, session.nudge != 0 {
                run(.historySwipeCommitFade, fadePlan, session, steps: [
                    .init(layer: webView.layer ?? CALayer(), keyPath: "transform",
                          from: NSValue(caTransform3D: CATransform3DMakeTranslation(session.nudge, 0, 0)),
                          to: NSValue(caTransform3D: CATransform3DIdentity)),
                ])
            } else {
                Self.setTransform(of: webView, x: 0)
            }
            navigate(session.tab, direction)
        }
        session.nudge = 0
        landIfDone(session)
    }

    private func navigate(_ tab: BrowserTabHandle?, _ direction: HistorySwipeDirection) {
        guard let tab else { return }
        SwipeLog.write("history navigate \(direction)")
        if direction == .back { tab.goBack() } else { tab.goForward() }
    }

    /// Fades the cover once the page the swipe went to is committed and on screen, or after `commitWait` anyway.
    private func waitForNewPage(_ session: Session, webView: WKWebView, plan: AereMotion.Plan) {
        let fade: @MainActor () -> Void = { [weak self, weak session] in
            guard let self, let session else { return }
            self.fadeCover(session, plan: plan)
        }
        session.commitNotice = (session.tab as? WebKitTab)?.notifyOnNextCommit { [weak webView] in
            guard let webView else { return fade() }
            webView.afterNextPresentationUpdate { fade() }
        }
        if let tab = session.tab {
            let start = tab.state.url
            session.addressWatch = ObservationLoop { [weak tab, weak webView] in
                guard let tab, tab.state.url != start, !tab.state.isLoading else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let webView else { return fade() }
                        webView.afterNextPresentationUpdate { fade() }
                    }
                }
            }
        }
        let timeout = DispatchWorkItem { MainActor.assumeIsolated { fade() } }
        session.commitTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.commitWait, execute: timeout)
    }

    private func fadeCover(_ session: Session, plan: AereMotion.Plan) {
        guard self.session === session, !session.coverFading else { return }
        session.coverFading = true
        session.commitTimeout?.cancel()
        session.commitTimeout = nil
        session.addressWatch?.cancel()
        session.addressWatch = nil
        cancelCommitNotice(session)
        coverFades += 1
        session.outstanding -= 1
        let cover = session.overlay.cover
        run(.historySwipeCommitFade, plan, session, steps: [
            .init(layer: cover.layer ?? CALayer(), keyPath: "opacity", from: Float(1), to: Float(0)),
        ])
        landIfDone(session)
    }

    private func cancel() {
        cancels += 1
        guard let session else { return }
        session.stage = .cancelling
        session.armRun?.finish()
        session.armRun = nil
        let badge = session.overlay.badge
        if badge.isArmed { badge.setArmed(false) }
        guard let plan = AereMotion.plan(.historySwipeCancel, window: window?()) else {
            teardown()
            return
        }
        var steps: [AereMotion.Step] = [
            .init(layer: badge.content, keyPath: "opacity", from: badge.content.opacity, to: Float(0)),
        ]
        if !session.reduced {
            let from = badge.content.transform
            steps.append(.init(layer: badge.content, keyPath: "transform", from: NSValue(caTransform3D: from),
                               to: NSValue(caTransform3D: badge.transform(offset: badge.rideInOffset(for: 0)))))
            steps.append(.init(layer: badge.arrow, keyPath: "strokeEnd", from: badge.arrow.strokeEnd, to: CGFloat(0)))
            if let layer = session.webView?.layer {
                steps.append(.init(layer: layer, keyPath: "transform",
                                   from: NSValue(caTransform3D: CATransform3DMakeTranslation(session.nudge, 0, 0)),
                                   to: NSValue(caTransform3D: CATransform3DIdentity)))
            }
        }
        session.nudge = 0
        run(.historySwipeCancel, plan, session, steps: steps)
        landIfDone(session)
    }

    private func run(_ kind: AereMotion.Kind, _ plan: AereMotion.Plan, _ session: Session, steps: [AereMotion.Step]) {
        session.outstanding += 1
        let run = AereMotion.start(kind, plan: plan, steps: steps) { [weak self, weak session] in
            guard let self, let session else { return }
            session.outstanding -= 1
            self.landIfDone(session)
        }
        if !run.isFinished { session.runs.append(run) }
    }

    private func landIfDone(_ session: Session) {
        guard self.session === session, session.stage != .tracking, session.outstanding <= 0 else { return }
        teardown()
    }

    /// Lands a commit / cancel still on screen at once (a new gesture starts from rest).
    private func finishLookNow() {
        guard let session, session.stage != .tracking else { return }
        teardown()
    }

    /// Removes the look: every run landed, the page back at rest, the overlay gone, the pane's clip as it was.
    private func teardown() {
        guard let session else { return }
        self.session = nil
        session.commitTimeout?.cancel()
        session.addressWatch?.cancel()
        cancelCommitNotice(session)
        session.armRun?.finish()
        for run in session.runs { run.finish() }
        session.runs.removeAll()
        Self.setTransform(of: session.webView, x: 0)
        session.overlay.removeFromSuperview()
        if let pane = session.pane {
            pane.layer?.masksToBounds = session.paneMasked
            pane.onContentWillLeave = nil
        }
    }

    private func cancelCommitNotice(_ session: Session) {
        if let token = session.commitNotice { (session.tab as? WebKitTab)?.cancelCommitNotice(token) }
        session.commitNotice = nil
    }

    private static func setTransform(of webView: WKWebView?, x: CGFloat) {
        guard let layer = webView?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = x == 0 ? CATransform3DIdentity : CATransform3DMakeTranslation(x, 0, 0)
        CATransaction.commit()
    }
}

/// The swipe's layer over one pane: the outgoing page's picture (during a commit) and the arrow badge. Never takes a
/// click; only the badge is visible to accessibility (tests find it by `aere.historySwipe.badge`).
@MainActor
final class HistorySwipeOverlayView: NSView {
    let badge: HistorySwipeBadgeView
    let cover = NSView()
    /// Inside margin of the disc's edge at its resting spot (points).
    static let restInset: CGFloat = 12

    init(direction: HistorySwipeDirection) {
        badge = HistorySwipeBadgeView(direction: direction)
        super.init(frame: .zero)
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("aere.historySwipe.overlay")
        setAccessibilityElement(false)
        let coverLayer = CALayer()
        coverLayer.contentsGravity = .resize
        cover.layer = coverLayer
        cover.wantsLayer = true
        cover.isHidden = true
        cover.setAccessibilityElement(false)
        cover.identifier = NSUserInterfaceItemIdentifier("aere.historySwipe.cover")
        addSubview(cover)
        addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var coverOffset: CGFloat = 0

    func showCover(_ image: CGImage, offset: CGFloat) {
        coverOffset = offset
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.layer?.contents = image
        cover.layer?.opacity = 1
        CATransaction.commit()
        cover.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        cover.frame = bounds.offsetBy(dx: coverOffset, dy: 0)
        let side = HistorySwipeBadgeView.side
        let disc = HistorySwipeBadgeView.discRect(in: CGRect(x: 0, y: 0, width: side, height: side))
        let x = badge.direction == .back ? Self.restInset - disc.minX : bounds.width - Self.restInset - disc.maxX
        badge.frame = NSRect(x: x.rounded(), y: (bounds.midY - side / 2).rounded(), width: side, height: side)
    }
}
