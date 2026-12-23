//
//  AereBuildIdentity.swift
//  Aere Browser
//
//  Which app this build is. Release = "Aere Browser" (`com.sanskarthapa.Aere-Browser`), built by
//  tools/make-aere-browser-dmg.sh. Dev = "Aere Browser Dev" (`com.sanskarthapa.Aere-Browser.dev`, plus a slot
//  suffix such as `.slot2` for parallel test runs), built by the Debug configuration (Xcode runs, the E2E test
//  host) and by tools/install-dev.sh. macOS treats the two as different apps.
//
//  The build writes `AereBuildFlavor` (`dev` / `release`) and `AereBundleSuffix` into Info.plist from the
//  AERE_FLAVOR / AERE_BUNDLE_SUFFIX build settings (see docs/features/build-flavors-and-parallel-testing.md).
//  The bundle id already separates UserDefaults, ~/Library/WebKit/<bundle id>/, caches, saved state and
//  notification permission. Everything else that names a place on disk or in the Keychain comes from here, so
//  the two apps never share data. Release keeps the names it always had.
//

import AereAgentKit
import Foundation

nonisolated struct AereBuildIdentity: Sendable, Equatable {
    enum Flavor: String, Sendable {
        case release
        case dev
    }

    static let releaseBundleIdentifier = "com.sanskarthapa.Aere-Browser"
    static let devBundleIdentifier = "com.sanskarthapa.Aere-Browser.dev"

    /// The running app (the test host under XCTest: `Bundle.main` is the app, not the test bundle).
    static let current = AereBuildIdentity(bundle: .main)

    let flavor: Flavor
    let bundleIdentifier: String
    /// `AERE_BUNDLE_SUFFIX`: empty, or `.slot<N>` for a parallel test slot (`tools/e2e.sh --slot N`).
    let bundleSuffix: String

    init(flavor: Flavor, bundleIdentifier: String, bundleSuffix: String = "") {
        self.flavor = flavor
        self.bundleIdentifier = bundleIdentifier
        self.bundleSuffix = bundleSuffix
    }

    init(bundle: Bundle) {
        let info = bundle.infoDictionary ?? [:]
        let identifier = bundle.bundleIdentifier ?? Self.releaseBundleIdentifier
        let declared = (info["AereBuildFlavor"] as? String).flatMap { Flavor(rawValue: $0.lowercased()) }
        // Without the key (an old build), anything but the Release id is treated as Dev, so it never writes
        // into the Release app's folders.
        let flavor = declared ?? (identifier == Self.releaseBundleIdentifier ? .release : .dev)
        let suffix = (info["AereBundleSuffix"] as? String) ?? ""
        self.init(flavor: flavor, bundleIdentifier: identifier,
                  bundleSuffix: flavor == .dev && AgentSocketPath.isSafeSuffix(suffix) ? suffix : "")
    }

    var isDev: Bool { flavor == .dev }

    /// (SEC-S1) True only in the Dev build, under the XCTest host (`XCTestConfigurationFilePath`). The Release app
    /// ignores the variable, so `launchctl setenv` can't put it into test mode. Use this instead of reading the
    /// environment directly.
    static var isXCTestHostProcess: Bool {
        current.isDev && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// (SEC-S1) True only in the Dev build, under the XCTest host or `--ui-testing`.
    static var isTestProcess: Bool {
        isXCTestHostProcess || (current.isDev && ProcessInfo.processInfo.arguments.contains("--ui-testing"))
    }

    /// The app's name: "Aere Browser" or "Aere Browser Dev" (also CFBundleName / CFBundleDisplayName).
    var appName: String { isDev ? "Aere Browser Dev" : "Aere Browser" }

    /// How buttons such as "Make Aere your default browser" name the app: "Aere" in Release, the full
    /// "Aere Browser Dev" in Dev so it's clear which app becomes the default.
    var shortName: String { isDev ? "Aere Browser Dev" : "Aere" }

    /// The slot name without the dot (`slot2`), or nil for the default slot.
    var slot: String? {
        guard bundleSuffix.hasPrefix("."), bundleSuffix.count > 1 else { return nil }
        return String(bundleSuffix.dropFirst())
    }

    /// The folder under ~/Library/Application Support holding the database, extensions, content-rule lists and
    /// favicons: "Aere Browser" (Release, unchanged), "Aere Browser Dev", or "Aere Browser Dev slot2".
    var storageFolderName: String {
        guard isDev else { return "Aere Browser" }
        return slot.map { "Aere Browser Dev \($0)" } ?? "Aere Browser Dev"
    }

    /// Keychain service prefix for saved passwords (one service per profile). Release keeps
    /// `com.sanskarthapa.Aere-Browser.passwords.`; Dev uses its own bundle id.
    var keychainServicePrefix: String {
        isDev ? "\(bundleIdentifier).passwords." : "com.sanskarthapa.Aere-Browser.passwords."
    }

    /// (M18) Keychain service prefix for agent credentials (API keys, sign-in tokens; `AgentCredentialStore`, Phase 4).
    /// Release `com.sanskarthapa.Aere-Browser.agents.`; Dev and every test slot use their own bundle id, so the two apps
    /// and parallel test slots never share an item. Tests use the in-memory store and never touch the Keychain.
    var agentKeychainServicePrefix: String {
        isDev ? "\(bundleIdentifier).agents." : "com.sanskarthapa.Aere-Browser.agents."
    }

    /// (Project tools, 2026-12-22) The same for the keys of a project's own tools (`ProjectToolKeyStore`).
    var projectToolKeychainServicePrefix: String {
        isDev ? "\(bundleIdentifier).project-tools." : "com.sanskarthapa.Aere-Browser.project-tools."
    }

    /// (Your Machines, 2026-12-22) The same for the keys this Mac is known by on the person's other Macs (`RemoteKeyStore`).
    var machineKeychainService: String {
        isDev ? "\(bundleIdentifier).machines" : "com.sanskarthapa.Aere-Browser.machines"
    }

    /// (M18) The agent socket for a storage root: `<storage root>/Agents/aere.sock`, or, when that is longer than a Unix
    /// socket path may be (103 bytes), `<per-user temp dir>/aere-<hash>.sock` (`AgentSocketPath`). The storage root
    /// already differs per Release / Dev / slot and per `--ui-testing` session (`/tmp/aere-uitest-<id>/`), so tests
    /// never reach the real app's socket. Use `AereLaunchOptions.agentSocketPath` for the running app.
    func agentSocketPath(storageRoot: URL) -> String {
        AgentSocketPath.resolve(storageRoot: storageRoot)
    }

    /// Prefix of the throwaway UserDefaults suites and named pasteboards used under `--ui-testing`.
    var testNamePrefix: String { bundleIdentifier }
}
