//
//  BugReportCenter.swift
//  Aere Browser
//
//  (Report Bug, 2026-12-19) Offers to report a bug when Aere fails, and files it as a GitHub issue for the person:
//
//  - Aere quit unexpectedly: each launch leaves a "running" note in its storage folder and removes it on a clean quit. When
//    the next launch finds the note, it looks for the crash report macOS wrote since then (`CrashReportReader`) and offers
//    the Report Bug card ("Aere quit unexpectedly"). Each crash is offered once.
//  - Something failed while Aere kept running: AppKit catches the exception and calls `-[NSApplication reportException:]`;
//    `ExceptionReporting` hears it and a toast offers "Report Bug". Each kind of failure is offered once per launch, three at
//    most.
//  - Help ▸ Report a Bug…, the Command Bar ("report a bug") and Settings ▸ About & Updates: the person's own report.
//
//  Nothing is ever sent without the person pressing Send. Settings ▸ About & Updates ▸ "Offer to report problems" turns the offers
//  (not Help ▸ Report a Bug…) off. Under tests nothing starts by itself; tests call the entry points.
//

import AppKit
import Foundation

@MainActor
final class BugReportCenter {
    static let shared = BugReportCenter()

    /// Crash incidents already offered (newest last, at most 20), so one crash is offered once.
    static let offeredCrashesKey = "aere.bugReports.offeredCrashes"
    /// At most this many "Report Bug" toasts per launch.
    static let mostToastsPerLaunch = 3
    /// When a session that didn't quit cleanly started, until its crash report is found (macOS can write it late, or the
    /// next launch can quit before looking). Given up after a day.
    static let pendingCrashKey = "aere.bugReports.pendingCrashSince"

    // Seams (tests point them elsewhere).
    var crashFolder = CrashReportReader.defaultFolder
    /// Dev builds send nowhere unless a play-test passes `--bug-relay-url=` (their reports would be noise on the real
    /// issue list); tests point it at their fixture relay.
    var relayURL: URL? = AereBuildIdentity.current.isDev ? nil : BugReportSender.relayURL
    var urlSession: URLSession = BugReportSender.ephemeralSession
    var processName = ProcessInfo.processInfo.processName
    var bundleID = Bundle.main.bundleIdentifier ?? AereBuildIdentity.releaseBundleIdentifier
    var scrubber = BugReportScrubber.forThisMac
    /// Seconds after launch before looking for last time's crash report, and again when macOS hadn't written it yet.
    var crashLookDelays: [TimeInterval] = [2, 15]

    /// The session's "running" note; nil before `sessionDidOpen` or under tests that didn't ask for one.
    private(set) var runningNote: URL?
    /// When the last session started, if it didn't quit cleanly.
    private(set) var uncleanSessionStart: Date?
    /// Failures already offered this launch (by fingerprint).
    private(set) var offeredThisLaunch: Set<String> = []
    /// Exceptions already looked at this launch (name and reason), so one that repeats on every event is passed over cheaply.
    private var seenExceptions: Set<String> = []
    /// Exceptions AppKit catches are offered only while this is on: set when the session opens (tests set it themselves), so
    /// a test host that swapped `reportException:` in an earlier test doesn't offer toasts in later ones.
    var listensForExceptions = false
    /// The last report a card was made for (tests).
    private(set) var lastPresented: BugReport?

    private var defaults: UserDefaults { AereSettings.shared.defaults }

    /// Tests: every seam back to the real one and nothing offered yet.
    func resetForTests() {
        crashFolder = CrashReportReader.defaultFolder
        relayURL = nil  // never the real relay from a test
        urlSession = BugReportSender.ephemeralSession
        processName = ProcessInfo.processInfo.processName
        bundleID = Bundle.main.bundleIdentifier ?? AereBuildIdentity.releaseBundleIdentifier
        offeredThisLaunch = []
        seenExceptions = []
        lastPresented = nil
        listensForExceptions = false
        defaults.removeObject(forKey: Self.pendingCrashKey)
    }

    // MARK: Session

    /// The session's store opened: leave the "running" note, and, if the last session didn't quit cleanly, look for its crash.
    func sessionDidOpen(storageRoot: URL, lookForCrash: Bool = true) {
        guard runningNote == nil else { return }
        _ = BugReportDiagnostics.launchedAt  // "minutes open" counts from here, not from the first report
        let folder = storageRoot.appendingPathComponent("Bug Reports", isDirectory: true)
        let note = folder.appendingPathComponent("running.json", isDirectory: false)
        uncleanSessionStart = Self.readNote(note)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let body = ["started": ISO8601DateFormatter().string(from: Date()), "pid": String(ProcessInfo.processInfo.processIdentifier)]
        try? JSONSerialization.data(withJSONObject: body).write(to: note, options: .atomic)
        runningNote = note
        ExceptionReporting.install()
        listensForExceptions = true
        guard lookForCrash, let since = pendingCrashSince(adding: uncleanSessionStart) else { return }
        scheduleCrashLook(since: since, attempt: 0)
    }

    /// The earliest unclean start whose crash hasn't been found yet (this one or one carried over), kept a day.
    private func pendingCrashSince(adding start: Date?) -> Date? {
        var since = defaults.object(forKey: Self.pendingCrashKey) as? Date
        if let pending = since, Date().timeIntervalSince(pending) > 86_400 { since = nil }
        if let start { since = min(since ?? start, start) }
        if let since { defaults.set(since, forKey: Self.pendingCrashKey) } else { defaults.removeObject(forKey: Self.pendingCrashKey) }
        return since
    }

    /// A clean quit (or the test session ended): the note goes, so the next launch knows nothing crashed.
    func sessionWillClose() {
        guard let runningNote else { return }
        try? FileManager.default.removeItem(at: runningNote)
        self.runningNote = nil
    }

    nonisolated static func readNote(_ url: URL) -> Date? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let started = object["started"] else { return nil }
        return ISO8601DateFormatter().date(from: started)
    }

    // MARK: Crashes

    private func scheduleCrashLook(since: Date, attempt: Int) {
        guard attempt < crashLookDelays.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + crashLookDelays[attempt]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task {
                    if await !self.offerLastCrash(since: since) { self.scheduleCrashLook(since: since, attempt: attempt + 1) }
                }
            }
        }
    }

    /// Looks for a crash report written since `since` and offers it. True when there was one (offered now or before), or
    /// offers are off: nothing more to look for.
    @discardableResult
    func offerLastCrash(since: Date) async -> Bool {
        guard AereSettings.shared.offersBugReports else { return true }
        let folder = crashFolder, name = processName, bundle = bundleID
        // A minute's slack: the note's time and the report's are written by different clocks' views of the same moment.
        let crash = await Task.detached(priority: .utility) {
            CrashReportReader.newestCrash(in: folder, processName: name, bundleID: bundle, since: since.addingTimeInterval(-60))
        }.value
        guard let crash else { return false }
        defaults.removeObject(forKey: Self.pendingCrashKey)
        var offered = defaults.stringArray(forKey: Self.offeredCrashesKey) ?? []
        guard !offered.contains(crash.incident) else { return true }
        guard let controller = AereAppController.shared.currentBrowser, controller.window != nil else { return false }
        offered.append(crash.incident)
        defaults.set(Array(offered.suffix(20)), forKey: Self.offeredCrashesKey)
        present(report(for: crash), in: controller)
        return true
    }

    func report(for crash: CrashSummary) -> BugReport {
        // No "open now" counts: they would describe this launch, not the one that crashed.
        BugReportBuilder.crash(crash, app: BugReportDiagnostics.app, system: BugReportDiagnostics.system,
                               state: [:], scrubber: scrubber)
    }

    // MARK: Exceptions

    /// AppKit caught an exception (`ExceptionReporting`). Read now, offered on the next turn (the app may be mid-way through
    /// something that just failed).
    nonisolated static func exceptionCaught(name: String, reason: String?, stack: [String]) {
        let onMainThread = Thread.isMainThread
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard shared.listensForExceptions else { return }
                _ = shared.offerException(name: name, reason: reason, stack: stack, onMainThread: onMainThread)
            }
        }
    }

    /// Returns the toast, or nil when nothing is offered (offers off, offered already, too many, no window).
    @discardableResult
    func offerException(name: String, reason: String?, stack: [String], onMainThread: Bool = true) -> BugReportToast? {
        // The cheap checks first: a failure that repeats on every event shouldn't build a report each time.
        guard AereSettings.shared.offersBugReports, offeredThisLaunch.count < Self.mostToastsPerLaunch,
              let controller = AereAppController.shared.currentBrowser, controller.window != nil,
              seenExceptions.insert(name + "\n" + (reason ?? "")).inserted else { return nil }
        let report = BugReportBuilder.exception(name: name, reason: reason, stack: stack, onMainThread: onMainThread,
                                                processName: processName, app: BugReportDiagnostics.app,
                                                system: BugReportDiagnostics.system, state: BugReportDiagnostics.state(),
                                                scrubber: scrubber)
        let key = report.fingerprint ?? name
        guard !offeredThisLaunch.contains(key) else { return nil }
        offeredThisLaunch.insert(key)
        return showToast(for: report, in: controller)
    }

    private func showToast(for report: BugReport, in controller: BrowserWindowController) -> BugReportToast {
        controller.rootView.subviews.compactMap { $0 as? BugReportToast }.forEach { $0.removeFromSuperview() }
        let toast = BugReportToast()
        toast.onUndo = { [weak self, weak controller, weak toast] in
            toast?.removeFromSuperview()
            guard let self, let controller, controller.window != nil else { return }
            self.present(report, in: controller)
        }
        let anchor = controller.rootView.container.convert(controller.rootView.container.cardRect, to: controller.rootView)
        toast.present("Something went wrong in Aere.", seconds: BugReportToast.seconds, in: controller.rootView, anchor: anchor)
        return toast
    }

    // MARK: The person's own report

    func presentManual(in controller: BrowserWindowController) {
        present(BugReportBuilder.manual(app: BugReportDiagnostics.app, system: BugReportDiagnostics.system,
                                        state: BugReportDiagnostics.state()), in: controller)
    }

    // MARK: The card

    @discardableResult
    func present(_ report: BugReport, in controller: BrowserWindowController) -> BugReportCard {
        lastPresented = report
        let card = BugReportCard(report: report, canSend: relayURL != nil, scrubber: scrubber)
        card.onCancel = { [weak controller, weak card] in
            guard card?.phase != .sending else { return }
            controller?.dismissOverlay()
        }
        card.onDone = { [weak controller] in controller?.dismissOverlay() }
        card.onSend = { [weak self, weak card, weak controller] text in
            guard let self, let card else { return }
            self.send(report, description: text, from: card, in: controller)
        }
        card.onCopy = { [weak self, weak card] text in
            guard let self, let card else { return }
            var report = report
            report.setDescription(text, scrubber: self.scrubber)
            let board = URLCopier.pasteboard
            board.clearContents()
            board.setString("# \(report.issueTitle)\n\n" + report.issueMarkdown(scrubber: self.scrubber), forType: .string)
            card.statusLabel.stringValue = "Copied. Paste it into a new issue on Aere's GitHub page, or an email to the team."
            card.needsLayout = true
            card.superview?.needsLayout = true
        }
        card.onOpenOnGitHub = { [weak self, weak controller] text in
            guard let self, let controller else { return }
            var report = report
            report.setDescription(text, scrubber: self.scrubber)
            controller.dismissOverlay()
            if let url = BugReportSender.newIssueURL(title: report.issueTitle, body: report.issueMarkdown(scrubber: self.scrubber)) {
                _ = controller.openTab(url: url)
            }
        }
        card.onViewIssue = { [weak controller] url in
            controller?.dismissOverlay()
            _ = controller?.openTab(url: url)
        }
        controller.presentCard(card, .centered)
        return card
    }

    private func send(_ report: BugReport, description: String, from card: BugReportCard, in controller: BrowserWindowController?) {
        guard let relay = relayURL else { return }
        var report = report
        report.setDescription(description, scrubber: scrubber)
        guard let body = try? report.encodedForSending(scrubber: scrubber) else {
            return card.setFailed("This report couldn't be put together. Try Report a Bug… in the Help menu.")
        }
        card.setSending()
        let session = urlSession
        let kind = report.kind
        Task { [weak card, weak controller] in
            let result = await BugReportSender.send(body, to: relay, session: session)
            // The card was closed while it sent (Esc, or the window's other card): say how it went on the page instead.
            guard let card, card.window != nil else {
                guard let controller, controller.window != nil else { return }
                switch result {
                case .success(let filed):
                    let text = filed.added ? "Bug report sent, as issue #\(filed.number) on Aere's GitHub."
                        : BugReportCard.sentMessage(filed, kind: kind)
                    controller.rootView.pageNotice.show(text, kind: .info)
                case .failure(let failure):
                    controller.rootView.pageNotice.show("The bug report wasn't sent. \(failure.message)", kind: .problem)
                }
                return
            }
            switch result {
            case .success(let filed): card.setSent(filed)
            case .failure(let failure): card.setFailed(failure.message)
            }
        }
    }
}

/// "Something went wrong in Aere.   [Report Bug]" at the bottom of the page card.
final class BugReportToast: UndoToastView {
    static let identifier = "aere.bugReportToast"
    static let seconds: TimeInterval = 12

    init() {
        super.init(identifier: Self.identifier, label: "Something went wrong", undoIdentifier: "\(Self.identifier).report",
                   seedName: Self.identifier)
        undoTitle = "Report Bug"
        playsUndoFlourish = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

// MARK: - Settings

extension AereSettings {
    static let offersBugReportsKey = "aere.bugReports.offer"

    /// On (the default): Aere offers to report a crash or a failure. Off: it never offers; Help ▸ Report a Bug… still works.
    var offersBugReports: Bool { defaults.object(forKey: Self.offersBugReportsKey) as? Bool ?? true }

    func setOffersBugReports(_ on: Bool) {
        guard on != offersBugReports else { return }
        defaults.set(on, forKey: Self.offersBugReportsKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    static let bugReportsNote = "A report never includes the sites, tabs, files or chats you have open, and is sent only when you press Send."
}

// MARK: - System services

extension SystemServices {
    static func bugReportsWorkspaceDidOpen(_ app: AereAppController, arguments: [String]) {
        // Under the XCTest host nothing starts by itself (a test session would leave notes and offers behind); tests call
        // the center. A `--ui-testing` session (Dev only) turns it on with `--bug-reports`.
        guard !app.launchOptions.isXCTestHost else { return }
        let center = BugReportCenter.shared
        if app.launchOptions.isUITesting, !(AereBuildIdentity.current.isDev && arguments.contains("--bug-reports")) { return }
        // Dev builds only: a play-test's own crash folder and relay (tools/bug-relay/local-relay.mjs).
        if AereBuildIdentity.current.isDev {
            for argument in arguments {
                if let path = argument.value(after: "--bug-crash-folder=") { center.crashFolder = URL(fileURLWithPath: path, isDirectory: true) }
                if let address = argument.value(after: "--bug-relay-url="), let url = URL(string: address) { center.relayURL = url }
            }
        }
        center.sessionDidOpen(storageRoot: app.launchOptions.isolatedStorageRoot)
    }

    static func bugReportsWillClose(_ app: AereAppController) {
        BugReportCenter.shared.sessionWillClose()
    }

    /// Help ▸ Report a Bug…, Settings ▸ About & Updates ▸ Report a Bug….
    static func reportBug() {
        AereAppController.shared.showFromSettings { BugReportCenter.shared.presentManual(in: $0) }
    }
}

private extension String {
    /// "--flag=value" → "value" for `prefix` "--flag=".
    func value(after prefix: String) -> String? {
        hasPrefix(prefix) && count > prefix.count ? String(dropFirst(prefix.count)) : nil
    }
}
