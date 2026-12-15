//
//  AppSignInCenter.swift
//  Aere Browser
//
//  Sign-in Slip (2026-12-14): Aere as the browser that other apps' "Sign in with…" opens in. macOS routes an app's
//  `ASWebAuthenticationSession` to the default browser when that browser declares
//  `ASWebAuthenticationSessionWebBrowserSupportCapabilities` in its Info.plist and sets the shared session manager's
//  `sessionHandler`. Before this, Aere had neither, so those sign-ins went to Safari.
//
//  • `AppSignInSessionHandler` is the handler macOS calls (`begin` / `cancel`); it is set in
//    `applicationWillFinishLaunching`, before any window is restored, so a launch made for a sign-in can show only the
//    sign-in (`launchedForSignIn`).
//  • `AppSignInCenter` keeps the open slips, one per request (several apps may sign in at once). A request that arrives
//    before the store has opened waits for it (`workspaceDidOpen`).
//  • Each slip uses the person's normal profile (the front browser window's Space, else the default Space), so a site
//    they are already signed in to (Google, GitHub…) is reused. A request for a private sign-in gets its own
//    non-persistent data store, released when the slip closes. Content blocking, privacy rules and Passwords apply as in
//    any tab; agents never see or drive a slip (its tab has no agent control and no sidebar item).
//

import AppKit
import AuthenticationServices
import Foundation
import os

/// The object macOS calls. The session manager keeps it alive. `begin` and `cancel` keep their order: on the main thread
/// they run at once; from another thread each hops to the main actor in turn, and a cancel that still arrives first is
/// remembered so its `begin` opens nothing.
final class AppSignInSessionHandler: NSObject, ASWebAuthenticationSessionWebBrowserSessionHandling {
    nonisolated func begin(_ request: ASWebAuthenticationSessionRequest!) {
        guard let request else { return }
        nonisolated(unsafe) let sent = request
        Self.onMain { AppSignInCenter.shared.begin(SystemAppSignInRequest(sent)) }
    }

    nonisolated func cancel(_ request: ASWebAuthenticationSessionRequest!) {
        guard let request else { return }
        let id = request.uuid
        Self.onMain { AppSignInCenter.shared.cancel(requestID: id) }
    }

    private nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
    }
}

@MainActor
final class AppSignInCenter {
    static let shared = AppSignInCenter()
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "app-sign-in")

    /// Open slips, oldest first.
    private(set) var slips: [AppSignInWindowController] = []
    /// Requests that arrived before the workspace opened.
    private(set) var waiting: [(request: AppSignInRequesting, appName: String?)] = []
    /// True when macOS launched Aere only for a sign-in: no windows are restored until the person asks for one.
    private(set) var launchedForSignIn = false
    /// Where the slips' profile comes from (the app's workspace; tests may point it elsewhere).
    var workspaceProvider: () -> Workspace? = { AereAppController.shared.workspace }
    /// The app in front when a request arrived (a hint under the title; macOS doesn't say which app asked); tests set it.
    var requestingAppName: () -> String? = AppSignInCenter.frontmostOtherAppName
    /// Requests the system cancelled before their `begin` reached the main actor (ids only, a few at most).
    private var cancelledBeforeBegin: [UUID] = []

    private init() {}

    /// Registers Aere as the handler of app sign-ins (the real app only, never the test host).
    func install(launchOptions: AereLaunchOptions) {
        guard !launchOptions.isXCTestHost, !launchOptions.isUITesting else { return }
        let manager = ASWebAuthenticationSessionWebBrowserSessionManager.shared
        manager.sessionHandler = AppSignInSessionHandler()
        launchedForSignIn = manager.wasLaunchedByAuthenticationServices
        if launchedForSignIn { Self.log.notice("Launched by AuthenticationServices for an app sign-in") }
        #if DEBUG
        beginPlaytestRequest(arguments: ProcessInfo.processInfo.arguments)
        #endif
    }

    #if DEBUG
    /// Debug builds only (hand play-tests without changing the default browser): `--app-sign-in-playtest=<url>` opens a
    /// slip for a pretend app request, as macOS would hand one over. `--app-sign-in-callback=<scheme>` (default
    /// "aereplay"), `--app-sign-in-private` for a private sign-in, `--app-sign-in-log=<file>` where each answer is
    /// written (default /tmp/aere-app-sign-in-playtest.log).
    private func beginPlaytestRequest(arguments: [String]) {
        func value(_ name: String) -> String? {
            arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
        }
        guard let address = value("app-sign-in-playtest"), let url = URL(string: address) else { return }
        let scheme = value("app-sign-in-callback") ?? "aereplay"
        let log = URL(fileURLWithPath: value("app-sign-in-log") ?? "/tmp/aere-app-sign-in-playtest.log")
        requestingAppName = { "Sign-in Tester" }
        // As macOS launches Aere for a sign-in: the last session's windows wait until the person asks for one.
        launchedForSignIn = !arguments.contains("--app-sign-in-with-windows")
        begin(PlaytestAppSignInRequest(url: url, callback: .system(.customScheme(scheme)),
                                       ephemeral: arguments.contains("--app-sign-in-private"), log: log))
    }
    #endif

    /// Whether a launch keeps the last session's windows back: only one macOS made for a sign-in, with no links to open
    /// (a link means the person wants a browser window).
    nonisolated static func holdsWindowsAtLaunch(launchedForSignIn: Bool, links: Int) -> Bool {
        launchedForSignIn && links == 0
    }

    /// Tests only: as if macOS had launched Aere for a sign-in (or not).
    func setLaunchedForSignInForTesting(_ value: Bool) { launchedForSignIn = value }

    // MARK: Requests

    func begin(_ request: AppSignInRequesting) {
        let appName = requestingAppName()
        Self.log.notice("Sign-in request \(request.requestID, privacy: .public) for \(request.url.host() ?? "?", privacy: .public), private: \(request.shouldUseEphemeralSession, privacy: .public)")
        // Only a web page can be a sign-in page: an app can't make Aere open a file or another app's scheme this way.
        guard ["http", "https"].contains(request.url.scheme?.lowercased() ?? ""), request.url.host() != nil else {
            Self.log.error("Refused a sign-in request whose page is not a web address")
            let finish = AppSignInFinish(request)
            finish.cancel(.presentationContextInvalid)
            return
        }
        if let index = cancelledBeforeBegin.firstIndex(of: request.requestID) {
            cancelledBeforeBegin.remove(at: index)
            AppSignInFinish(request).cancel()
            return
        }
        guard !slips.contains(where: { $0.requestID == request.requestID }),
              !waiting.contains(where: { $0.request.requestID == request.requestID }) else { return }
        guard let workspace = workspaceProvider() else {
            waiting.append((request, appName))
            return
        }
        present(request, appName: appName, in: workspace)
    }

    /// macOS cancelled a request (the app quit or cancelled it): its slip closes without answering again.
    func cancel(requestID: UUID) {
        if let index = waiting.firstIndex(where: { $0.request.requestID == requestID }) {
            let request = waiting.remove(at: index).request
            finished(requestID, AppSignInFinish(request).cancelAndReport())
            return
        }
        if let slip = slips.first(where: { $0.requestID == requestID }) {
            slip.cancelFromSystem()
        } else {
            cancelledBeforeBegin.append(requestID)
            if cancelledBeforeBegin.count > 16 { cancelledBeforeBegin.removeFirst() }
        }
    }

    /// Aere is quitting: every open or waiting sign-in is answered "cancelled" (windows get no close on quit).
    func cancelAll() {
        for slip in slips { slip.cancelFromSystem() }
        for item in waiting { AppSignInFinish(item.request).cancel() }
        waiting.removeAll()
    }

    /// The store opened: requests that were waiting get their slips.
    func workspaceDidOpen() {
        guard let workspace = workspaceProvider() else { return }
        let pending = waiting
        waiting.removeAll()
        for item in pending { present(item.request, appName: item.appName, in: workspace) }
    }

    private func present(_ request: AppSignInRequesting, appName: String?, in workspace: Workspace) {
        let space = Self.space(for: workspace)
        let slip = AppSignInWindowController(request: request, appName: appName, workspace: workspace, space: space,
                                             options: AereLaunchOptions.current)
        slip.onFinish = { [weak self] slip, outcome in
            self?.finished(slip.requestID, outcome)
        }
        slip.onClose = { [weak self] closed in self?.slips.removeAll { $0 === closed } }
        slips.append(slip)
        slip.present(cascadingFrom: slips.dropLast().last?.window)
    }

    private func finished(_ id: UUID, _ outcome: AppSignInFinish.Outcome?) {
        // Only the kind of answer is logged: a callback address can hold a one-time sign-in code.
        switch outcome {
        case .completed: Self.log.notice("Sign-in \(id, privacy: .public) completed")
        case .cancelled(let code): Self.log.notice("Sign-in \(id, privacy: .public) cancelled (\(code.rawValue, privacy: .public))")
        case nil: break
        }
    }

    /// The Space whose profile a slip uses: the front normal browser window's, else the default Space (never a hidden
    /// profile's, like the Agent profile, and never a private window's).
    static func space(for workspace: Workspace) -> Space {
        let app = AereAppController.shared
        if let browser = app.currentBrowser, browser.workspace === workspace, !browser.isIncognito,
           !workspace.isProfileHidden(browser.currentSpace.profileID) {
            return browser.currentSpace
        }
        let fallback = workspace.defaultSpace
        if !workspace.isProfileHidden(fallback.profileID) { return fallback }
        return workspace.visibleSpaces.first ?? fallback
    }

    /// The app in front, unless it is Aere itself (then the slip shows no hint).
    static func frontmostOtherAppName() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app.localizedName
    }

    // MARK: Tests

    /// Tests: closes every slip (each answers Cancel if it hadn't answered) and forgets what was answered.
    func resetForTesting() {
        for slip in slips { slip.window?.close() }
        slips.removeAll()
        for item in waiting { AppSignInFinish(item.request).cancel() }
        waiting.removeAll()
        cancelledBeforeBegin.removeAll()
        launchedForSignIn = false
        AereAppController.shared.windowsHeldForSignIn = nil
        workspaceProvider = { AereAppController.shared.workspace }
        requestingAppName = AppSignInCenter.frontmostOtherAppName
    }
}

extension AppSignInFinish {
    /// Cancels (the person or the app ended it) and returns the outcome when this call was the answer.
    func cancelAndReport(_ code: ASWebAuthenticationSessionError.Code = .canceledLogin) -> Outcome? {
        cancel(code) ? outcome : nil
    }
}

#if DEBUG
/// Debug builds only: a pretend app request for hand play-tests (`--app-sign-in-playtest`); each answer is appended to a
/// log file.
@MainActor
final class PlaytestAppSignInRequest: AppSignInRequesting {
    let requestID = UUID()
    let url: URL
    let callback: AppSignInCallback
    let shouldUseEphemeralSession: Bool
    let additionalHeaderFields: [String: String] = [:]
    private let log: URL

    init(url: URL, callback: AppSignInCallback, ephemeral: Bool, log: URL) {
        self.url = url
        self.callback = callback
        shouldUseEphemeralSession = ephemeral
        self.log = log
    }

    func complete(withCallbackURL url: URL) { write("COMPLETED \(url.absoluteString)") }
    func cancel(withError error: Error) {
        write("CANCELLED \((error as? ASWebAuthenticationSessionError)?.code.rawValue ?? -1)")
    }

    private func write(_ line: String) {
        let text = "\(Date()) \(requestID) private=\(shouldUseEphemeralSession) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: log) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(to: log, atomically: true, encoding: .utf8)
        }
    }
}
#endif
