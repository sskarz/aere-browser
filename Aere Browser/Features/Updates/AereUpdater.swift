//
//  AereUpdater.swift
//  Aere Browser
//
//  Auto-update through Sparkle 2 (docs/features/updates-and-releases.md). The wrapper owns one
//  `SPUStandardUpdaterController`, and only creates it when ALL of these hold:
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

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    /// Counts `checkForUpdates()` calls that reached Sparkle (tests read it; always 0 when inert).
    @ObservationIgnored private(set) var checkRequestCount = 0

    var isActive: Bool { status == .active }

    init(identity: AereBuildIdentity = .current, isTesting: Bool,
         info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        status = Self.status(identity: identity, isTesting: isTesting, info: info)
        guard status == .active else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        observeCanCheck(of: controller.updater)
    }

    private func observeCanCheck(of updater: SPUUpdater) {
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheckForUpdates = can }
        }
    }

    /// "Check for Updates…": Sparkle shows its own window. A no-op when inert.
    func checkForUpdates() {
        guard let controller, canCheckForUpdates else { return }
        checkRequestCount += 1
        controller.checkForUpdates(nil)
    }

    /// Sparkle's saved choice ("Check for updates automatically"); false and ignored when inert.
    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    /// Sparkle's saved choice "Download and install updates automatically" (initial value from Info.plist's
    /// `SUAutomaticallyUpdate`, on): downloaded in the background, installed when the app quits (or offered after
    /// a week without quitting). False and ignored when inert.
    var automaticallyDownloadsUpdates: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }
}
