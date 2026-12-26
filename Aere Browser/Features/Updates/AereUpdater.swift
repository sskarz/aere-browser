//
//  AereUpdater.swift
//  Aere Browser
//
//  Auto-update through Sparkle 2 (docs/features/updates-and-releases.md). The wrapper owns one `SPUUpdater`
//  whose user driver is `AereUpdateDriver` (Aere's update card instead of Sparkle's standard windows, 2026-12-10),
//  and only creates it when ALL of these hold:
//    1. this is the Release build (a Dev build must never offer or install a Release app over itself),
//    2. the process is not the XCTest host / `--ui-testing`,
//    3. Info.plist has an https `SUFeedURL` and a non-empty `SUPublicEDKey`.
//  Otherwise the updater is inert: no Sparkle object exists, so there is no network request, no timer and no alert,
//  and `status` says why (the menu item and the Settings switch show that text).
//

import Foundation
import Observation
import Sparkle

@Observable
final class AereUpdater {
    enum Status: Equatable {
        case active
        case disabledDevBuild
        case disabledUnderTests
        case notConfigured

        /// One line for the menu item's tooltip and the Settings note; nil when active.
        var reason: String? {
            switch self {
            case .active: nil
            case .disabledDevBuild: "Updates are off in the Dev build."
            case .disabledUnderTests: "Updates are off while tests run."
            case .notConfigured: "Updates aren't set up in this build (no update feed or signing key)."
            }
        }
    }

    /// The decision, kept pure so it can be checked without a Sparkle object. `info` is Info.plist.
    nonisolated static func status(identity: AereBuildIdentity, isTesting: Bool, info: [String: Any]) -> Status {
        if identity.isDev { return .disabledDevBuild }
        if isTesting { return .disabledUnderTests }
        let feed = (info["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key = (info["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty, let url = URL(string: feed), url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
            return .notConfigured
        }
        return .active
    }

    let status: Status
    /// Sparkle's own answer (false while a check or an install is under way); always false when inert.
    private(set) var canCheckForUpdates = false

    @ObservationIgnored private var updater: SPUUpdater?
    @ObservationIgnored private var driver: AereUpdateDriver?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    /// Counts `checkForUpdates()` calls that reached Sparkle (tests read it; always 0 when inert).
    @ObservationIgnored private(set) var checkRequestCount = 0

    var isActive: Bool { status == .active }

    init(identity: AereBuildIdentity = .current, isTesting: Bool,
         info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        status = Self.status(identity: identity, isTesting: isTesting, info: info)
        guard status == .active else { return }
        let driver = AereUpdateDriver(center: .shared)
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: driver)
        self.driver = driver
        self.updater = updater
        do {
            try updater.start()
            lookAgainAfterUpdate(updater, build: info["CFBundleVersion"] as? String)
        } catch {
            NSLog("Aere: the updater didn't start: %@", error.localizedDescription)
        }
        AereUpdateCenter.shared.checkAgain = { [weak updater] in
            guard let updater, updater.canCheckForUpdates else { return false }
            updater.checkForUpdates()
            return true
        }
        observeCanCheck(of: updater)
    }

    private func observeCanCheck(of updater: SPUUpdater) {
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheckForUpdates = can }
        }
    }

    /// "Check for Updates…": the update card shows the check and its result. A no-op when inert.
    func checkForUpdates() {
        // One that is downloaded waits for a restart: Sparkle looks for nothing newer until then.
        guard let updater, !AereUpdateCenter.shared.showWaiting(), canCheckForUpdates else { return }
        checkRequestCount += 1
        updater.checkForUpdates()
    }

    @ObservationIgnored private var lastLook: TimeInterval?
    /// A phone shows this Mac's card: an update that came out since Sparkle's last daily look is found now. At most every ten
    /// minutes, and not where the person turned looking off.
    func lookForPhone() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let updater, automaticallyChecksForUpdates, canCheckForUpdates, AereUpdateCenter.shared.phase == .hidden,
              AereUpdateCenter.shared.waitingOffer == nil, lastLook.map({ now - $0 >= 600 }) ?? true else { return }
        lastLook = now
        updater.checkForUpdatesInBackground()
    }

    /// Whether "Check for Updates…" has something to do.
    var hasSomethingToShow: Bool { canCheckForUpdates || isActive && AereUpdateCenter.shared.waitingOffer != nil }

    static let lastBuildKey = "aere.updates.lastBuild"

    /// An update that waited a while may not be the newest any more. Sparkle would look again only a day after its last check.
    private func lookAgainAfterUpdate(_ updater: SPUUpdater, build: String?, defaults: UserDefaults = .standard) {
        let last = defaults.string(forKey: Self.lastBuildKey)
        defaults.set(build, forKey: Self.lastBuildKey)
        guard let last, last != build, updater.automaticallyChecksForUpdates else { return }
        updater.checkForUpdatesInBackground()
    }

    /// Sparkle's saved choice ("Check for updates automatically"); false and ignored when inert.
    var automaticallyChecksForUpdates: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { updater?.automaticallyChecksForUpdates = newValue }
    }

    /// Sparkle's saved choice "Download and install updates automatically" (initial value from Info.plist's
    /// `SUAutomaticallyUpdate`, on): downloaded in the background, installed when the app quits (or offered after
    /// a week without quitting). False and ignored when inert.
    var automaticallyDownloadsUpdates: Bool {
        get { updater?.automaticallyDownloadsUpdates ?? false }
        set { updater?.automaticallyDownloadsUpdates = newValue }
    }
}

// MARK: - Sparkle user driver

/// Turns Sparkle's user-driver calls (always on the main thread) into `AereUpdateCenter` phases.
final class AereUpdateDriver: NSObject {
    let center: AereUpdateCenter

    init(center: AereUpdateCenter) {
        self.center = center
    }
}

extension AereUpdateDriver: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest,
                                     reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Info.plist sets SUEnableAutomaticChecks, so Sparkle shouldn't ask; if it does, keep checking, send nothing.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        center.showChecking(cancellation: cancellation)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        center.showFound(.init(item: appcastItem), downloaded: state.stage != .notDownloaded, userInitiated: state.userInitiated,
                         informationOnly: appcastItem.isInformationOnlyUpdate) { reply($0 == .install ? .install : .dismiss) }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        center.showUpToDate(acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        center.showFailure(error, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        center.showDownloadStarted(cancellation: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        center.showExpectedLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        center.showReceived(length)
    }

    func showDownloadDidStartExtractingUpdate() {
        center.showPreparing(nil)
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        center.showPreparing(progress)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        center.showReadyToRelaunch { reply($0 == .install ? .install : .dismiss) }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        center.showInstalling(retry: applicationTerminated ? nil : retryTerminatingApplication)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() {
        center.showInFocus()
    }

    func dismissUpdateInstallation() {
        center.dismissInstallation()
    }
}

extension AereUpdateDriver: SPUUpdaterDelegate {
    /// A scheduled check downloaded an update in the background (automatic install on, the default): show the card
    /// with Restart now; Sparkle still installs it when Aere quits.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        center.showReadyOnQuit(.init(item: item), install: immediateInstallHandler)
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if error != nil { center.cycleFailed() }
    }
}
