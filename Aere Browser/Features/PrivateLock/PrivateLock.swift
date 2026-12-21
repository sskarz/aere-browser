//
//  PrivateLock.swift
//  Aere Browser
//
//  (Apps 2026-12-10) Private window lock (Safari 17's "Require Touch ID to view locked tabs" for Private Browsing),
//  ON by default.
//
//  • When: the screen locks (`com.apple.screenIsLocked`), the screen saver starts (`com.apple.screensaver.didstart`)
//    or the Mac goes to sleep (`NSWorkspace.willSleepNotification`) — only while the setting is on; and always on the
//    command "Lock Private Windows" (Command Bar, from any window). No inactivity timer (a decision to confirm).
//  • What: every incognito window's content view is swapped for `PrivateLockView` (the real content — sidebar,
//    header, page card, Split View, Peek, find bar, notices — leaves the window, so no web view is in it: window
//    snapshots, Mission Control and screen sharing show only the lock card), its child windows (Command Bar, pop-up
//    cards) and private Little Arc panels are ordered out, its pages' media is paused and suspended, the window title
//    becomes "Private Window — Locked", and keys do nothing but ⌘N / ⇧⌘N / ⌘W / ⇧⌘W.
//  • Unlock: "Unlock" (or Return) asks `PrivateLockAuthenticator` once (Touch ID or the login password through
//    LocalAuthentication's `.deviceOwnerAuthentication`); one prompt at a time for the whole app. Success puts every
//    locked private window back exactly as it was (the same views and web views, nothing reloaded; media stays
//    paused, its suspension lifted). Failure or cancel keeps it locked with a short note. A lock that arrives while the
//    prompt is up wins: that answer unlocks nothing.
//  • Tests: the XCTest host never observes the system's notifications (it observes `testNotificationCenter`, posted
//    to with the same names) and always uses `FakePrivateLockAuthenticator`; the real authenticator refuses to run
//    there.
//

import AppKit
import Foundation
import LocalAuthentication
import WebKit

// MARK: - Settings

extension AereSettings {
    static let privateLockKey = "aere.privateLock.enabled"

    /// "Lock private windows when the Mac locks or sleeps" (Settings ▸ Privacy). On unless the user turns it off.
    var privateLockEnabled: Bool { defaults.object(forKey: Self.privateLockKey) as? Bool ?? true }

    func setPrivateLockEnabled(_ on: Bool) {
        guard on != privateLockEnabled else { return }
        defaults.set(on, forKey: Self.privateLockKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// The Settings row's label.
    static let privateLockLabel = "Lock private windows when the Mac locks or sleeps"
}

// MARK: - Authentication

enum PrivateLockAuthResult: Equatable, Sendable {
    case success
    case cancelled
    case failed(String)
}

/// Asks the person at the Mac to prove they are its owner.
@MainActor
protocol PrivateLockAuthenticator: AnyObject {
    func authenticate(reason: String) async -> PrivateLockAuthResult
}

/// Touch ID, or the login password when Touch ID isn't available (`.deviceOwnerAuthentication`). Refuses to run under
/// the XCTest host (a real prompt would take over the desktop).
@MainActor
final class SystemPrivateLockAuthenticator: PrivateLockAuthenticator {
    func authenticate(reason: String) async -> PrivateLockAuthResult {
        guard !AereLaunchOptions.current.isXCTestHost else { return .failed("Not available under tests") }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return .failed(error?.localizedDescription ?? "This Mac can't check who you are")
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                ? .success : .failed("Not recognised")
        } catch let failure as LAError {
            switch failure.code {
            case .userCancel, .systemCancel, .appCancel: return .cancelled
            default: return .failed(failure.localizedDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// The authenticator under the XCTest host: answers `nextResult` after `delay`, never a real prompt.
@MainActor
final class FakePrivateLockAuthenticator: PrivateLockAuthenticator {
    var nextResult: PrivateLockAuthResult = .success
    var delay: TimeInterval = 0
    private(set) var reasons: [String] = []

    func authenticate(reason: String) async -> PrivateLockAuthResult {
        reasons.append(reason)
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        return nextResult
    }

    func reset() {
        nextResult = .success
        delay = 0
        reasons.removeAll()
    }
}

// MARK: - Controller

/// Locks and unlocks the incognito windows (one for the app).
@MainActor
final class PrivateLockController {
    static let shared = PrivateLockController()

    enum Trigger: String, Sendable { case screenLocked, screensaverStarted, systemSleep, command }

    static let screenLockedNotification = Notification.Name("com.apple.screenIsLocked")
    static let screensaverStartedNotification = Notification.Name("com.apple.screensaver.didstart")
    /// What the XCTest host observes instead of the system's centres: tests post the real names here.
    static let testNotificationCenter = NotificationCenter()

    /// The private windows locked right now.
    static var lockedWindowCount: Int { shared.liveWindows.filter(\.privateLock.isLocked).count }

    let isTesting: Bool
    var authenticator: PrivateLockAuthenticator
    /// The fake under the XCTest host (nil in the app).
    let fakeAuthenticator: FakePrivateLockAuthenticator?

    private var windows: [WeakBrowser] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Bumped by every lock: an answer to a prompt started before it unlocks nothing.
    private(set) var lockGeneration = 0
    private(set) var isAuthenticating = false

    // Read by tests.
    private(set) var triggers: [Trigger] = []
    private(set) var ignoredTriggers = 0
    private(set) var authRequests = 0
    private(set) var ignoredUnlockPresses = 0
    private(set) var unlocks = 0

    private struct WeakBrowser { weak var browser: BrowserWindowController? }

    private init() {
        isTesting = AereLaunchOptions.current.isXCTestHost
        let fake = isTesting ? FakePrivateLockAuthenticator() : nil
        fakeAuthenticator = fake
        authenticator = fake ?? SystemPrivateLockAuthenticator()
    }

    private var liveWindows: [BrowserWindowController] {
        windows.removeAll { $0.browser == nil }
        return windows.compactMap(\.browser)
    }

    /// The private windows that aren't locked (the Command Bar offers "Lock Private Windows" only when one exists).
    var hasUnlockedPrivateWindows: Bool { liveWindows.contains { !$0.privateLock.isLocked } }

    /// An incognito window opened (called from its controller's init). The first one installs the observers.
    func register(_ browser: BrowserWindowController) {
        guard browser.isIncognito, !liveWindows.contains(where: { $0 === browser }) else { return }
        windows.append(WeakBrowser(browser: browser))
        installObserversIfNeeded()
    }

    func windowWillClose(_ browser: BrowserWindowController) {
        windows.removeAll { $0.browser == nil || $0.browser === browser }
    }

    private func installObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let sources: [(NotificationCenter, Notification.Name, Trigger)]
        if isTesting {
            let center = Self.testNotificationCenter
            sources = [(center, Self.screenLockedNotification, .screenLocked),
                       (center, Self.screensaverStartedNotification, .screensaverStarted),
                       (center, NSWorkspace.willSleepNotification, .systemSleep)]
        } else {
            let distributed = DistributedNotificationCenter.default()
            sources = [(distributed, Self.screenLockedNotification, .screenLocked),
                       (distributed, Self.screensaverStartedNotification, .screensaverStarted),
                       (NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification, .systemSleep)]
        }
        for (center, name, trigger) in sources {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PrivateLockController.shared.systemTrigger(trigger) }
            }
            observers.append((center, token))
        }
    }

    private func systemTrigger(_ trigger: Trigger) {
        guard AereSettings.shared.privateLockEnabled else {
            ignoredTriggers += 1
            return
        }
        lockAll(trigger: trigger)
    }

    /// Locks every incognito window; returns how many were newly locked. The command works with the setting off.
    @discardableResult
    func lockAll(trigger: Trigger) -> Int {
        triggers.append(trigger)
        let targets = liveWindows
        guard !targets.isEmpty else { return 0 }
        lockGeneration += 1
        var locked = 0
        for browser in targets where !browser.privateLock.isLocked {
            browser.lockPrivateWindow(trigger: trigger)
            locked += 1
        }
        if locked > 0 { AereMoveLog.note(.privateLock) }
        return locked
    }

    static let unlockReason = "unlock your private windows"

    /// "Unlock" in `browser`'s lock card: one prompt for the app; success unlocks every locked private window.
    func requestUnlock(from browser: BrowserWindowController) {
        guard browser.privateLock.isLocked else { return }
        guard !isAuthenticating else {
            ignoredUnlockPresses += 1
            return
        }
        isAuthenticating = true
        authRequests += 1
        let generation = lockGeneration
        for window in liveWindows where window.privateLock.isLocked { window.privateLock.view.setWaiting(true) }
        let authenticator = self.authenticator
        Task { @MainActor in
            let result = await authenticator.authenticate(reason: Self.unlockReason)
            self.finishUnlock(result, generation: generation, pressedIn: browser)
        }
    }

    private func finishUnlock(_ result: PrivateLockAuthResult, generation: Int, pressedIn browser: BrowserWindowController) {
        isAuthenticating = false
        let locked = liveWindows.filter(\.privateLock.isLocked)
        for window in locked { window.privateLock.view.setWaiting(false) }
        switch result {
        case .success where generation == lockGeneration:
            unlocks += 1
            for window in locked { window.unlockPrivateWindow() }
        case .success:
            browser.privateLock.view.setNote("Locked again while unlocking. Try again.")
        case .cancelled:
            browser.privateLock.view.setNote("Unlock cancelled. The window stays locked.")
        case .failed(let reason):
            browser.privateLock.view.setNote(reason.isEmpty ? "Couldn't unlock. The window stays locked."
                                                            : "Couldn't unlock: \(reason)")
        }
    }

    /// Back to a fresh state between tests (the controller is app-wide and outlives sessions).
    func resetForTests() {
        fakeAuthenticator?.reset()
        if let fakeAuthenticator { authenticator = fakeAuthenticator }
        triggers.removeAll()
        ignoredTriggers = 0
        authRequests = 0
        ignoredUnlockPresses = 0
        unlocks = 0
        isAuthenticating = false
    }
}

// MARK: - Per window

/// A window's lock: the card shown while locked and what was put away, so unlocking puts it back.
@MainActor
final class PrivateLockWindowState {
    private(set) lazy var view = PrivateLockView()
    fileprivate(set) var isLocked = false
    fileprivate(set) var trigger: PrivateLockController.Trigger?
    fileprivate var hiddenChildWindows: [NSWindow] = []
    fileprivate var hiddenLittleArcs: [NSWindow] = []
    /// Keys swallowed while locked (tests).
    fileprivate(set) var ignoredKeys = 0
    /// Web views whose media was paused and suspended by the lock.
    fileprivate var suspendedWebViews: [WeakWebView] = []
    fileprivate(set) var lockCount = 0

    fileprivate struct WeakWebView { weak var webView: WKWebView? }
}

extension BrowserWindowController {
    /// Puts this incognito window's content away behind the lock card (see the file header).
    func lockPrivateWindow(trigger: PrivateLockController.Trigger) {
        guard isIncognito, let window, !privateLock.isLocked else { return }
        let state = privateLock
        state.isLocked = true
        state.trigger = trigger
        state.lockCount += 1

        // Transient surfaces that live outside the content view go; the Command Bar closes (it lists tab titles).
        commandBar.dismiss()
        tabSwitcher.cancel()
        // A swipe the fingers hold or a slide settling would be left half-done behind the card (its `.ended` never
        // reaches the tracker while locked); sheets (print, save) sit on the window itself and show the page (#1341, #1342).
        spaceSwipe.cancelIfTracking()
        historySwipe.abort()
        spaceSlide.finishNow()
        for sheet in window.sheets { window.endSheet(sheet, returnCode: .cancel) }
        if autoPictureInPicture.miniplayer.isPresented { autoPictureInPicture.miniplayer.closeAndPause() }
        for id in autoPictureInPicture.poppedOut { autoPictureInPicture.exitManual(itemID: id, workspace: workspace) }
        for child in window.childWindows ?? [] where child.isVisible {
            window.removeChildWindow(child)
            child.orderOut(nil)
            state.hiddenChildWindows.append(child)
        }
        for littleArc in AereAppController.shared.littleArcControllers where littleArc.workspace === workspace {
            guard let panel = littleArc.window, panel.isVisible else { continue }
            panel.orderOut(nil)
            state.hiddenLittleArcs.append(panel)
        }

        // Every page of this private session stops playing (selected, background, Split panes, Peek, Little Arc).
        state.suspendedWebViews = privateSessionWebViews.map { web in
            web.pauseAllMediaPlayback(completionHandler: nil)
            web.setAllMediaPlaybackSuspended(true, completionHandler: nil)
            return PrivateLockWindowState.WeakWebView(webView: web)
        }

        // The content leaves the window: no web view, sidebar or address is in it while locked.
        state.view.onUnlock = { [weak self] in
            guard let self else { return }
            PrivateLockController.shared.requestUnlock(from: self)
        }
        state.view.setNote("")
        window.contentView = state.view
        window.title = "Private Window — Locked"
        window.makeFirstResponder(state.view)
        window.displayIfNeeded()
        updatePageMenu()
    }

    /// Puts everything back exactly as it was (the same views and web views; nothing reloads).
    func unlockPrivateWindow() {
        guard let window, privateLock.isLocked else { return }
        let state = privateLock
        state.isLocked = false
        window.contentView = rootView
        rootView.needsLayout = true
        rootView.layoutSubtreeIfNeeded()
        for web in state.suspendedWebViews.compactMap(\.webView) {
            web.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        }
        state.suspendedWebViews.removeAll()
        for child in state.hiddenChildWindows where child.parent == nil {
            window.addChildWindow(child, ordered: .above)
        }
        state.hiddenChildWindows.removeAll()
        for panel in state.hiddenLittleArcs {
            if isTesting { panel.orderBack(nil) } else { panel.orderFront(nil) }
        }
        state.hiddenLittleArcs.removeAll()
        window.title = selectedTab?.state.displayTitle ?? "Aere — Private"
        updatePageMenu()
        focusSelectedContent()
    }

    /// A key in a locked window: only new windows and closing this one do anything (Safari lets you close it).
    func performWhileLocked(_ shortcut: BrowserShortcut) -> Bool {
        switch shortcut {
        case .newWindow: AereAppController.shared.openBrowserWindow()
        case .newIncognitoWindow: AereAppController.shared.openIncognitoWindow()
        case .closeTab, .closeWindow: window?.performClose(nil)
        default: privateLock.ignoredKeys += 1
        }
        return true
    }

    /// The web views of this window's private session: its workspace's tabs (all windows of it, Little Arc) and Peek.
    private var privateSessionWebViews: [WKWebView] {
        let profiles = Set(workspace.profiles.map(\.id))
        var views = ((engine as? WebKitTabEngine)?.openTabs ?? []).filter { profiles.contains($0.profile.id) }.compactMap(\.webView)
        if let peekView = peek?.tab.contentView as? WKWebView, !views.contains(peekView) { views.append(peekView) }
        return views
    }
}
