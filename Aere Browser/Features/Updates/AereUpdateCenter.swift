//
//  AereUpdateCenter.swift
//  Aere Browser
//
//  (2026-12-10) Aere's own update UI. Sparkle's standard windows are replaced by `AereUpdateDriver` (a Sparkle
//  user driver, below), which turns every step of an update into one `Phase` here; every browser window's sidebar
//  shows that phase as the update card (`UpdateCardView`, `aere.updateCard`). Buttons on the card call back
//  into the reply Sparkle is waiting for.
//
//  Phases: checking (a check you asked for) → available (Update / Later) → downloading → preparing → ready
//  (Restart / Later) → installing; or upToDate / failed after a check you asked for. A scheduled check with
//  automatic downloads on (the default) goes straight to `ready` when the download is in
//  (`updater(_:willInstallUpdateOnQuit:…)`): Restart installs now, Later leaves it for the next quit.
//
//  (2026-12-26) A downloaded update waits (`waitingOffer`) until it is installed: after Later, Check for Updates… shows it again,
//  and when a page or a sheet keeps Aere open (`quitWasRefused`) the card offers Restart again. Sparkle looks for nothing
//  newer meanwhile, so one that waited and couldn't be started again would have held back every later one.
//  `QuietUpdate` installs it when nobody is at a Mac that stays reachable.
//
//  Tests and the Dev build's "Preview Update Card" command drive the same phases with `present(_:offer:)` /
//  `startPreview()`; then nothing reaches Sparkle and the button presses are recorded in `actions`.
//

import AppKit
import Foundation
import Observation
import OSLog
import Sparkle

nonisolated private let updatesLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "updates")

@Observable
final class AereUpdateCenter {
    static let shared = AereUpdateCenter()

    enum Phase: Equatable {
        case hidden
        case checking
        case available
        /// 0…1, nil while the size is unknown.
        case downloading(Double?)
        case preparing(Double?)
        case ready
        case installing
        case upToDate
        case failed(String)

        /// The card's accessibility value and the tests' name for the phase.
        var id: String {
            switch self {
            case .hidden: "hidden"
            case .checking: "checking"
            case .available: "available"
            case .downloading: "downloading"
            case .preparing: "preparing"
            case .ready: "ready"
            case .installing: "installing"
            case .upToDate: "upToDate"
            case .failed: "failed"
            }
        }

        /// Phases that invite the user to update: these play the hover celebration.
        var celebrates: Bool { self == .available || self == .ready }
    }

    /// The answer to Sparkle's pending question (mapped to `SPUUserUpdateChoice` by the driver).
    enum Choice: Equatable { case install, dismiss }

    /// What is on offer, from the appcast item.
    struct Offer: Equatable {
        /// "Beta 6", "1.1.0": what people call the version.
        var name: String
        var build: String
        /// The first line of the release notes, plain text (may be empty).
        var note: String

        static let preview = Offer(name: "Beta 7", build: "591",
                                   note: "Updates now arrive in ink. Hover me!")

        init(name: String, build: String, note: String) {
            self.name = name
            self.build = build
            self.note = note
        }

        init(item: SUAppcastItem) {
            name = Self.name(title: item.title, shortVersion: item.displayVersionString)
            build = item.versionString
            note = Self.firstLine(of: item.itemDescription ?? "")
        }

        /// "Aere Browser 1.0.0 (v1.0.0-beta.6)" → "Beta 6"; otherwise the short version ("1.1.0").
        nonisolated static func name(title: String?, shortVersion: String) -> String {
            if let title, let range = title.range(of: #"beta[.\- ]?(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
                let digits = title[range].filter(\.isNumber)
                if !digits.isEmpty { return "Beta \(digits)" }
            }
            return shortVersion
        }

        /// The release notes' first non-empty line as plain text: Markdown marks, HTML tags and a leading
        /// "Beta 6:" label removed, one line, ≤ 110 characters.
        nonisolated static func firstLine(of notes: String) -> String {
            var text = notes.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            text = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? ""
            for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
            text = text.replacingOccurrences(of: #"^(#+|[-*•])\s+"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"^(beta\s*\d+|v?\d+(\.\d+)*)\s*:\s*"#, with: "",
                                             options: [.regularExpression, .caseInsensitive])
            text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() }
            return shortened(text, limit: 110)
        }

        /// (Beta 34 fix) `text` in at most `limit` characters, cut at a word: its first sentence when that fits, else
        /// the words that fit and "…" (it used to cut mid-word: "…link to threads and pull requ…"). A sentence ends at
        /// ". ", "! " or "? ", so "e.g. " can end one: fine for release notes.
        nonisolated static func shortened(_ text: String, limit: Int) -> String {
            precondition(limit > 1)
            guard text.count > limit else { return text }
            // The first sentence, when it is most of the room (a short one alone would say too little).
            if let end = text.range(of: #"[.!?](\s|$)"#, options: .regularExpression) {
                let sentence = String(text[..<end.upperBound]).trimmingCharacters(in: .whitespaces)
                if sentence.count <= limit, sentence.count >= limit / 2 { return sentence }
            }
            let room = text.prefix(limit - 1)
            var cut = String(room)
            if let space = room.lastIndex(where: \.isWhitespace), room.distance(from: room.startIndex, to: space) >= limit / 2 {
                cut = String(room[..<space])
            }
            // No dangling ":" or "," (or an "and") before the "…".
            cut = cut.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;:-–—.")))
            for word in [" and", " or", " with", " the", " a", " to"] where cut.lowercased().hasSuffix(word) {
                cut = String(cut.dropLast(word.count)).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;:")))
                break
            }
            return cut + "…"
        }
    }

    private(set) var phase: Phase = .hidden
    private(set) var offer: Offer?
    /// The current cycle began from "Check for Updates…" (the card is brought into view, even in a collapsed sidebar).
    private(set) var isUserInitiated = false
    /// Bumped whenever the card should play its celebration (a new offer, `showUpdateInFocus`).
    private(set) var celebrationRequest = 0
    /// The running app's own version, for "You're up to date".
    var currentName: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info["CFBundleVersion"] as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    /// Presses recorded instead of answering Sparkle (tests, preview).
    private(set) var actions: [String] = []
    /// The phase was set by a test or the preview: presses are recorded, never sent to Sparkle.
    private(set) var isSimulated = false

    // Sparkle's pending replies (one at a time; each is called at most once).
    @ObservationIgnored private var choiceReply: ((Choice) -> Void)?
    @ObservationIgnored private var cancellation: (() -> Void)?
    @ObservationIgnored private var acknowledgement: (() -> Void)?
    @ObservationIgnored private var immediateInstall: (() -> Void)?
    /// Sparkle's way to ask Aere to quit once more, after a quit that didn't happen.
    @ObservationIgnored private var retryQuit: (() -> Void)?
    /// A downloaded update that only needs a restart.
    private(set) var waitingOffer: Offer?
    /// Nobody pressed anything for the update under way: a failure has nobody to read it.
    @ObservationIgnored private var beganByItself = false
    /// Counts the restarts asked for: a late look at one that didn't happen leaves the next alone.
    @ObservationIgnored private var restarts = 0
    /// How long Aere may take to quit for an update before the card offers Restart again.
    static var quitSeconds: TimeInterval = 90
    /// The user pressed Restart on an update that still had to be prepared: install as soon as Sparkle asks.
    @ObservationIgnored private var installWhenReady = false
    /// The pending reply is Sparkle's "install and relaunch now?" (not "download / install this update?").
    @ObservationIgnored private var replyRelaunches = false
    @ObservationIgnored private var expectedLength: UInt64 = 0
    @ObservationIgnored private var receivedLength: UInt64 = 0
    @ObservationIgnored private var hideGeneration = 0
    @ObservationIgnored private var previewTimer: Timer?

    /// (#2411) Starts another check in place of one that couldn't fetch the feed; false when Sparkle can't check right now.
    @ObservationIgnored var checkAgain: (() -> Bool)?
    /// The check that failed, while its one retry waits (Sparkle's own cycle is over by then).
    @ObservationIgnored private var retry: (error: Error, timer: Timer)?
    /// The check under way is that retry: a second failure is shown.
    @ObservationIgnored private var isRetrying = false
    /// × was pressed after the retry was asked for and before Sparkle said that it had begun: it ends as it begins.
    @ObservationIgnored private var isRetryCancelled = false
    /// How long the retry waits.
    static let retrySeconds: TimeInterval = 2

    /// How long "You're up to date" stays.
    static let upToDateSeconds: TimeInterval = 4

    // MARK: Driver input

    func showChecking(cancellation: @escaping () -> Void) {
        let isRetry = isRetrying, isCancelled = isRetryCancelled
        reset()
        if isCancelled {
            cancellation()
            return set(.hidden)
        }
        isRetrying = isRetry
        beganByItself = false
        isUserInitiated = true
        self.cancellation = cancellation
        set(.checking)
    }

    func showFound(_ offer: Offer, downloaded: Bool, userInitiated: Bool, informationOnly: Bool,
                   reply: @escaping (Choice) -> Void) {
        finishPending(choice: .dismiss)
        cancellation = nil
        isUserInitiated = userInitiated
        self.offer = offer
        choiceReply = reply
        // An information-only item can't be installed: dismiss it (Aere never publishes one).
        guard !informationOnly else {
            takeChoice()?(.dismiss)
            set(.hidden)
            return
        }
        if downloaded { wait(for: offer) }
        set(downloaded ? .ready : .available)
        celebrationRequest += 1
    }

    func showReadyOnQuit(_ offer: Offer, install: @escaping () -> Void) {
        finishPending(choice: .dismiss)
        self.offer = offer
        immediateInstall = install
        wait(for: offer)
        set(.ready)
        celebrationRequest += 1
    }

    func showDownloadStarted(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        expectedLength = 0
        receivedLength = 0
        set(.downloading(nil))
    }

    func showExpectedLength(_ length: UInt64) {
        expectedLength = length
        receivedLength = 0
        set(.downloading(0))
    }

    func showReceived(_ length: UInt64) {
        receivedLength += length
        guard expectedLength > 0 else { return }
        let fraction = min(1, Double(receivedLength) / Double(expectedLength))
        // A redraw per percent is plenty.
        if case let .downloading(old?) = phase, abs(old - fraction) < 0.01, fraction < 1 { return }
        set(.downloading(fraction))
    }

    func showPreparing(_ fraction: Double?) {
        cancellation = nil
        set(.preparing(fraction))
    }

    func showReadyToRelaunch(reply: @escaping (Choice) -> Void) {
        if installWhenReady {
            installWhenReady = false
            startRestart { reply(.install) }
            return
        }
        if beganByItself { QuietUpdate.shared.waitsAgain() }
        choiceReply = reply
        replyRelaunches = true
        wait(for: offer)
        set(.ready)
    }

    /// `retry`: asks Aere to quit once more; nil when it has.
    func showInstalling(retry: (() -> Void)? = nil) {
        installWhenReady = false
        retryQuit = retry
        set(.installing)
        if retry != nil { watchRestart() }
    }

    /// Sparkle gave up on an update that was to be installed at the next quit (its installer is gone): it can look again.
    func cycleFailed() {
        guard immediateInstall != nil else { return }
        forgetWaiting()
        if phase == .ready || phase == .installing { set(.hidden) }
    }

    /// Aere stays open though it was to quit for the update: a page's person chose Stay, or a sheet was in the way.
    func quitWasRefused() {
        guard phase == .installing, !isSimulated else { return }
        QuietUpdate.shared.wasRefused()
        RemoteHostUpdates.shared.didntRestart()
        guard immediateInstall != nil || retryQuit != nil else { return }
        if waitingOffer == nil { wait(for: offer) }
        offer = waitingOffer
        beganByItself = false
        restarts += 1
        set(.ready)
    }

    /// An update waits, there is a way to install it, and the card isn't in the middle of something else.
    var canInstallWaiting: Bool {
        waitingOffer != nil && (immediateInstall != nil || retryQuit != nil || choiceReply != nil) && (phase == .hidden || phase == .ready)
    }

    /// Shows the update that waits (Check for Updates… after Later). False: none does.
    func showWaiting() -> Bool {
        guard let waitingOffer, canInstallWaiting else { return false }
        offer = waitingOffer
        isUserInitiated = true
        set(.ready)
        celebrationRequest += 1
        return true
    }

    /// Restarts for the update that waits, also after Later.
    func installWaiting() {
        guard let waitingOffer, canInstallWaiting else { return }
        offer = waitingOffer
        set(.ready)
        beganByItself = true
        primary()
    }

    /// The newer Aere there is, whether it is downloaded or not.
    var newer: Offer? {
        switch phase {
        case .available, .downloading, .preparing, .installing: offer
        default: waitingOffer
        }
    }

    /// Downloads the update that the card offers (somebody pressed Update on a phone). It then waits.
    func downloadOffered() {
        guard phase == .available else { return }
        beganByItself = true
        primary()
    }

    /// What the running build and the one that is offered are called, by build.
    static let namesKey = "aere.updates.names"

    /// "Beta 54" for the running app, if it came as an update: a build doesn't know what people call it.
    static func runningName(build: String) -> String? {
        AereSettings.shared.defaults.dictionary(forKey: namesKey)?[build] as? String
    }

    /// The running one keeps its name beside it.
    static func remember(_ offer: Offer, running build: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) {
        var names = [offer.build: offer.name]
        if let build, build != offer.build { names[build] = runningName(build: build) }
        AereSettings.shared.defaults.set(names, forKey: namesKey)
    }

    func showUpToDate(acknowledgement: @escaping () -> Void) {
        cancellation = nil
        self.acknowledgement = acknowledgement
        set(.upToDate)
        hideLater(after: Self.upToDateSeconds)
    }

    func showFailure(_ error: Error, acknowledgement: @escaping () -> Void) {
        cancellation = nil
        installWhenReady = false
        // The innermost error says what went wrong; Sparkle's own words are the same for all of them.
        let cause = Self.innermost(error)
        updatesLog.error("update failed while \(self.phase.id, privacy: .public): \(cause.domain, privacy: .public) \(cause.code, privacy: .public)")
        // A failure nobody asked about (a scheduled check offline) stays quiet.
        guard isUserInitiated || phase != .hidden else {
            acknowledgement()
            return
        }
        // Sparkle looks for nothing until it is acknowledged.
        if beganByItself {
            RemoteHostUpdates.shared.failed(Self.message(for: error))
            forgetWaiting()
            set(.hidden)
            QuietUpdate.shared.wasRefused()
            return acknowledgement()
        }
        // (#2411) The network or the server can fail for a moment: a check somebody asked for tries once more by itself,
        // still "Looking for updates…". Sparkle starts a new check only after this one has ended.
        if phase == .checking, isUserInitiated, !isRetrying, checkAgain != nil, Self.isFetchFailure(error) {
            let timer = Timer(timeInterval: Self.retrySeconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.runRetry() }
            }
            RunLoop.main.add(timer, forMode: .common)
            retry = (error, timer)
            acknowledgement()
            return
        }
        isRetrying = false
        self.acknowledgement = acknowledgement
        set(.failed(Self.message(for: error)))
    }

    /// The waiting retry starts now (its timer; tests call it).
    func runRetry() {
        guard let retry else { return }
        stopRetry()
        isRetrying = true
        if checkAgain?() != true {
            isRetrying = false
            set(.failed(Self.message(for: retry.error)))
        }
    }

    private func stopRetry() {
        retry?.timer.invalidate()
        retry = nil
    }

    func showInFocus() {
        celebrationRequest += 1
    }

    /// Sparkle ended the cycle. A result the user is reading stays until it times out or is closed.
    func dismissInstallation() {
        choiceReply = nil; replyRelaunches = false
        cancellation = nil
        installWhenReady = false
        forgetWaiting()
        guard retry == nil else { return }
        isRetrying = false
        isRetryCancelled = false
        switch phase {
        case .upToDate, .failed: break
        default: set(.hidden)
        }
    }

    // MARK: Buttons

    /// "Update" (available) or "Restart" (ready).
    func primary() {
        record("primary:\(phase.id)")
        switch phase {
        case .available:
            if isSimulated { runPreviewDownload(); return }
            set(.downloading(nil))
            takeChoice()?(.install)
        case .ready:
            if isSimulated { set(.installing); return }
            // (Both can be asked again: they stay until Aere has quit.)
            if let again = retryQuit ?? immediateInstall {
                startRestart(again)
            } else if replyRelaunches, let reply = takeChoice() {
                startRestart { reply(.install) }
            } else if let reply = takeChoice() {
                // A downloaded update offered by a scheduled check (stage .downloaded / .installing): install it,
                // then relaunch without asking again. (With nobody at the Mac, what is in the way is looked at once more first:
                // it takes a while, and may have wanted a password.)
                installWhenReady = !beganByItself
                set(.preparing(nil))
                reply(.install)
            }
        default: break
        }
    }

    /// "Later": hide the card; a ready update still installs when Aere quits.
    func later() {
        record("later:\(phase.id)")
        if !isSimulated { takeChoice()?(.dismiss) }
        // Sparkle's question was all there was: its next check asks again.
        if immediateInstall == nil, retryQuit == nil { forgetWaiting() }
        set(.hidden)
    }

    /// × on checking / downloading: stop.
    func cancel() {
        record("cancel:\(phase.id)")
        previewTimer?.invalidate()
        stopRetry()
        isRetryCancelled = isRetrying && cancellation == nil
        isRetrying = false
        if !isSimulated, let cancel = cancellation {
            cancellation = nil
            cancel()
        }
        set(.hidden)
    }

    /// × on up to date / failed.
    func close() {
        record("close:\(phase.id)")
        let ack = acknowledgement
        acknowledgement = nil
        set(.hidden)
        if !isSimulated { ack?() }
    }

    // MARK: Tests and preview

    /// Shows `phase` without Sparkle (presses are recorded, not sent).
    func present(_ phase: Phase, offer: Offer? = .preview, userInitiated: Bool = false) {
        reset()
        isSimulated = phase != .hidden
        isUserInitiated = userInitiated
        self.offer = offer
        set(phase)
        if phase.celebrates { celebrationRequest += 1 }
        if phase == .upToDate { hideLater(after: Self.upToDateSeconds) }
    }

    /// The Dev build's "Preview Update Card": a pretend update that downloads, prepares and "restarts".
    func startPreview() {
        present(.available, offer: .preview, userInitiated: true)
    }

    func resetForTests() {
        reset()
        actions = []
        set(.hidden)
    }

    private func runPreviewDownload() {
        previewTimer?.invalidate()
        var progress = 0.0
        set(.downloading(0))
        previewTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                progress += 0.025
                if progress < 1 {
                    self.set(.downloading(progress))
                } else if progress < 1.5 {
                    self.set(.preparing(min(1, (progress - 1) * 2)))
                } else {
                    timer.invalidate()
                    self.set(.ready)
                    self.celebrationRequest += 1
                }
            }
        }
    }

    // MARK: Helpers

    private func set(_ new: Phase) {
        let isNew = new != phase
        if isNew { phase = new }
        if new == .installing, !isSimulated { RemoteHostUpdates.shared.restarts() }
        defer { if isNew { RemoteHostUpdates.shared.changed() } }
        if new == .hidden {
            isUserInitiated = false
            isSimulated = false
            beganByItself = false
        }
    }

    private func record(_ action: String) {
        if isSimulated { actions.append(action) }
    }

    private func startRestart(_ ask: () -> Void) {
        set(.installing)
        watchRestart()
        ask()
    }

    /// A window with a sheet refuses to quit without a word.
    private func watchRestart() {
        restarts += 1
        watch(restarts)
    }

    private func watch(_ restart: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quitSeconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.restarts == restart, self.phase == .installing else { return }
                // A page asks somebody at the Mac, for as long as that takes.
                guard !AereAppController.shared.isAskingPagesBeforeQuitting else {
                    RemoteHostUpdates.shared.isAskedAtTheMac()
                    return self.watch(restart)
                }
                self.quitWasRefused()
            }
        }
    }

    private func forgetWaiting() {
        immediateInstall = nil
        retryQuit = nil
        wait(for: nil)
        restarts += 1
    }

    private func wait(for offer: Offer?) {
        guard waitingOffer != offer else { return }
        waitingOffer = offer
        if let offer { Self.remember(offer) }
        QuietUpdate.shared.follow()
        RemoteHostUpdates.shared.changed()
    }

    private func takeChoice() -> ((Choice) -> Void)? {
        let reply = choiceReply
        choiceReply = nil
        replyRelaunches = false
        return reply
    }

    /// Answers a reply left open by an earlier step before a new one replaces it.
    private func finishPending(choice: Choice) {
        stopRetry()
        takeChoice()?(choice)
        acknowledgement?()
        acknowledgement = nil
        forgetWaiting()
        installWhenReady = false
    }

    private func reset() {
        previewTimer?.invalidate()
        previewTimer = nil
        stopRetry()
        isRetrying = false
        isRetryCancelled = false
        if !isSimulated { finishPending(choice: .dismiss) }
        choiceReply = nil; replyRelaunches = false
        cancellation = nil
        acknowledgement = nil
        forgetWaiting()
        installWhenReady = false
        isSimulated = false
        offer = nil
        hideGeneration += 1
    }

    private func hideLater(after seconds: TimeInterval) {
        hideGeneration += 1
        let generation = hideGeneration
        let shown = phase
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hideGeneration == generation, self.phase == shown else { return }
                self.close()
            }
        }
    }

    /// One short line for the card (it has room for three lines of about 22 characters).
    nonisolated static func message(for error: Error) -> String {
        let cause = innermost(error)
        if cause.domain == NSURLErrorDomain {
            let offline = [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed]
            return offline.contains(cause.code) ? "You're offline. Connect, then check again."
                                                : "The update server can't be reached. Try again in a minute."
        }
        if isFetchFailure(error) { return "The update server didn't answer. Try again in a minute." }
        let text = (error as NSError).localizedDescription
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return Offer.shortened(text, limit: 60)
    }

    /// The error at the bottom: Sparkle wraps a failed fetch several levels deep under its own domain.
    nonisolated static func innermost(_ error: Error) -> NSError {
        var found = error as NSError
        for _ in 0..<10 {
            guard let next = found.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            found = next
        }
        return found
    }

    /// The feed couldn't be fetched: a network error, or Sparkle's SUDownloadError (2001) around one or around a refused
    /// request ("Too Many Requests (429)"). A feed that can't be read or has a bad signature isn't one: it stays that way.
    nonisolated static func isFetchFailure(_ error: Error) -> Bool {
        let outer = error as NSError
        return outer.domain == NSURLErrorDomain || (outer.domain == "SUSparkleErrorDomain" && outer.code == 2001)
    }
}
