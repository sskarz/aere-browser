//
//  AgentCredentials.swift
//  Aere Browser
//
//  (M18 Phase 4) The app's one handle on agent credentials: picks the store (the login keychain only in the real app;
//  in memory under the XCTest host / `--ui-testing`), runs the browser sign-ins through AereAgentKit, keeps ChatGPT
//  tokens fresh and forgets a deleted profile's accounts. Provider names stay in AereAgentKit: this file works with
//  `AgentAccountOption`s from its catalogue.
//
//  `AgentSettingsFeature.install()` sets `AgentProfileHooks.profileWasDeleted` to call `profileWasDeleted(_:)`.
//

import AereAgentKit
import AppKit
import Foundation
import os

@MainActor
final class AgentCredentials {
    static let shared = AgentCredentials()

    /// The profile the section works on: the front browser window's, else the first visible profile.
    struct Target: Equatable {
        var id: UUID
        var name: String
    }

    /// True in the real app (the login keychain, the user's browser); false under the XCTest host / `--ui-testing`.
    nonisolated static var isRealApp: Bool { KeychainAgentCredentialStore.isAllowed }

    /// The store, wrapped so a deleted profile's accounts can't come back from a sign-in that was still running.
    private(set) var store: any AgentCredentialStore
    private var guardedStore: TombstoningAgentCredentialStore
    private let chatGPTBox = OSAllocatedUnfairLock<AgentChatGPTConfig>(initialState: .live)
    private var refresher: AgentOAuthRefresher
    /// Tests: the profile to use instead of the front window's.
    var targetOverride: Target?
    /// Opens a sign-in address in the user's browser. Under tests this only records (the test follows the address itself).
    var openURL: @Sendable (URL) async -> Void = { url in
        guard AgentCredentials.isRealApp else { return }
        await MainActor.run { _ = NSWorkspace.shared.open(url) }
    }
    var chatGPTConfig: AgentChatGPTConfig {
        get { chatGPTBox.withLock { $0 } }
        set { chatGPTBox.withLock { $0 = newValue } }
    }
    var openRouterConfig: AgentOpenRouterConfig = .live
    /// Addresses `openURL` was asked to open since the last reset (tests).
    private(set) var openedURLs: [URL] = []

    private init() {
        let store = TombstoningAgentCredentialStore(Self.makeStore())
        self.store = store
        guardedStore = store
        let box = chatGPTBox
        refresher = AgentOAuthRefresher(store: store, config: { box.withLock { $0 } })
    }

    private static func makeStore() -> any AgentCredentialStore {
        isRealApp ? KeychainAgentCredentialStore(servicePrefix: AereBuildIdentity.current.agentKeychainServicePrefix)
            : InMemoryAgentCredentialStore()
    }

    /// Tests: a new empty store (or `store`), default configs, no recorded addresses, no override.
    func resetForTests(store newStore: (any AgentCredentialStore)? = nil) {
        let store = TombstoningAgentCredentialStore(newStore ?? Self.makeStore())
        self.store = store
        guardedStore = store
        let box = chatGPTBox
        box.withLock { $0 = .live }
        refresher = AgentOAuthRefresher(store: store, config: { box.withLock { $0 } })
        openRouterConfig = .live
        openedURLs = []
        targetOverride = nil
        openURL = { url in
            guard AgentCredentials.isRealApp else { return }
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }

    // MARK: - Which profile

    func target() -> Target? {
        if let targetOverride { return targetOverride }
        let controller = AereAppController.shared
        if let front = controller.currentBrowser, !front.workspace.isIncognito,
           let profile = front.currentProfile { return Target(id: profile.id, name: profile.name) }
        for candidate in controller.browserControllers where !candidate.workspace.isIncognito {
            if let profile = candidate.currentProfile ?? candidate.workspace.profiles.first(where: { !$0.isIncognito }) {
                return Target(id: profile.id, name: profile.name)
            }
        }
        return nil
    }

    // MARK: - Accounts

    func accounts(profileID: UUID) async -> [AgentAccountInfo] { await store.accounts(profileID: profileID) }

    func info(for option: AgentAccountOption, in accounts: [AgentAccountInfo]) -> AgentAccountInfo? {
        let account = AgentAccountCatalog.account(for: option)
        return accounts.first { $0.provider == option.provider && $0.account == account }
    }

    @discardableResult
    func remove(_ option: AgentAccountOption, profileID: UUID) async -> Bool {
        await store.remove(provider: option.provider, account: AgentAccountCatalog.account(for: option), profileID: profileID)
    }

    /// Saves a pasted key after the light shape check; returns the problem text, or nil when saved.
    func saveKey(_ raw: String, option: AgentAccountOption, profileID: UUID) async -> String? {
        if let problem = AgentAccountCatalog.problem(withKey: raw, for: option.provider) { return problem }
        let key = AgentAccountCatalog.cleanedKey(raw)
        let credential = AgentCredential(secret: key, metadata: ["hint": AgentAccountCatalog.hint(forKey: key)])
        let saved = await store.save(credential, provider: option.provider, account: AgentAccountCatalog.account(for: option),
                                     profileID: profileID)
        return saved ? nil : "The key could not be saved to your Keychain."
    }

    func saveLocalModel(_ raw: String, option: AgentAccountOption, profileID: UUID) async -> String? {
        guard let url = AgentAccountCatalog.normalizedLocalURL(raw) else {
            return "Use an address that starts with http:// or https://, like http://127.0.0.1:11434."
        }
        let credential = AgentCredential(secret: "", metadata: ["baseURL": url.absoluteString])
        let saved = await store.save(credential, provider: option.provider, account: AgentAccountCatalog.account(for: option),
                                     profileID: profileID)
        return saved ? nil : "The address could not be saved."
    }

    /// Runs the browser sign-in of `option` (`.signInChatGPT` or `.connectOpenRouter`) and stores the result. Returns a
    /// message when it failed (never containing a token), nil when it worked.
    func connect(_ option: AgentAccountOption, profileID: UUID) async -> String? {
        let open = openURL
        let opener: @Sendable (URL) async -> Void = { [weak self] url in
            await MainActor.run { self?.openedURLs.append(url) }
            await open(url)
        }
        do {
            let credential: AgentCredential
            switch option.kind {
            case .signInChatGPT:
                credential = try await AgentChatGPTSignIn.signIn(config: chatGPTConfig, openURL: opener)
            case .connectOpenRouter:
                credential = try await AgentOpenRouterConnect.connect(config: openRouterConfig, openURL: opener)
            default:
                return nil
            }
            // The user pressed Cancel after the answer arrived: nothing is saved.
            if Task.isCancelled { return Self.message(for: .cancelled) }
            guard await store.save(credential, provider: option.provider, account: AgentAccountCatalog.account(for: option),
                                   profileID: profileID) else { return "The sign-in could not be saved to your Keychain." }
            return nil
        } catch let error as AgentSignInError {
            return Self.message(for: error)
        } catch {
            return "The sign-in did not finish."
        }
    }

    static func message(for error: AgentSignInError) -> String {
        switch error {
        case .timedOut: "The sign-in took too long and was stopped. Try again."
        case .cancelled: "Sign-in cancelled."
        case .denied: "The sign-in was declined in the browser."
        case .couldNotListen: "Aere could not open its local sign-in listener. Is another sign-in running?"
        case .badResponse(let text): "The sign-in service answered with a problem: \(text)"
        case .refreshRejected: "The sign-in expired. Sign in again."
        case .noRefreshToken: "There is no sign-in to refresh."
        case .secretInArguments: "A credential cannot be passed on the command line."
        }
    }

    /// A fresh ChatGPT access token (refreshes one at a time per account).
    func chatGPTAccessToken(profileID: UUID) async throws -> String {
        try await refresher.accessToken(profileID: profileID)
    }

    var refreshRequestCount: Int { refresher.refreshRequestCount }

    /// Deleting a profile removes its accounts.
    func profileWasDeleted(_ profileID: UUID) {
        // Marked at once (before the async removal): a sign-in or refresh still running can't save afterwards.
        guardedStore.markRemoved(profileID: profileID)
        Task { await removeAllAccounts(profileID: profileID) }
    }

    func removeAllAccounts(profileID: UUID) async { await store.removeAll(profileID: profileID) }
}
