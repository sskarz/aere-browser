//
//  AgentCredentials.swift
//  Aere Browser
//
//  (M18 Phase 4) The app's one handle on agent credentials: picks the store (the login keychain only in the real app;
//  in memory under the XCTest host / `--ui-testing`), runs the browser sign-ins through AereAgentKit and forgets a
//  deleted profile's accounts. (2026-12-13) "Sign in with ChatGPT" is Codex's own sign-in (`CodexAccount`): Codex makes
//  the address and keeps the account in its own `~/.codex`; Aere opens the address and shows the result. Provider names stay in AereAgentKit: this file works with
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
    /// (Agents redesign PR 1) Where "Your own keys" checks a key or an address. Under the XCTest host / `--ui-testing` the
    /// live services are never asked: a test points this at its fixture server.
    var serviceCheckConfig: AgentServiceCheckConfig = .live
    /// Tests: where Ollama / LM Studio are looked for instead of their usual addresses.
    var localServerAddresses: [AgentLocalServer: String] = [:]
    /// The `codex app-server` launch for Codex's own account calls (the program and environment the chat uses); nil when
    /// Codex isn't set up. Tests point it at a fake; under the XCTest host / `--ui-testing` it is nil unless set.
    var codexLaunch: @Sendable () async -> AgentChatLaunch? = AgentCredentials.realCodexLaunch
    /// How long Codex's browser sign-in may take (tests shorten it).
    var codexSignInTimeout: TimeInterval = CodexAccount.signInTimeout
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
        serviceCheckConfig = .live
        localServerAddresses = [:]
        codexLaunch = Self.realCodexLaunch
        codexSignInTimeout = CodexAccount.signInTimeout
        openedURLs = []
        targetOverride = nil
        openURL = { url in
            guard AgentCredentials.isRealApp else { return }
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }

    nonisolated static let realCodexLaunch: @Sendable () async -> AgentChatLaunch? = {
        guard isRealApp else { return nil }
        return await AgentPaneLauncher.shared.codexAccountLaunch()
    }

    // MARK: - Codex's own account (the "ChatGPT plan" line)

    enum CodexAccountLookup: Equatable {
        /// Codex isn't set up, so there is nothing to sign in to yet.
        case notInstalled
        case state(CodexAccountState)
        /// Codex couldn't be asked (the text is for the person).
        case failed(String)
    }

    /// Who Codex is signed in as (asks Codex itself).
    func codexAccount() async -> CodexAccountLookup {
        guard let launch = await codexLaunch() else { return .notInstalled }
        do {
            return .state(try await CodexAccount.read(launch: launch))
        } catch {
            return .failed("Aere couldn't ask Codex who is signed in.")
        }
    }

    /// Signs Codex out (`account/logout`, what `codex logout` does); returns a message when it failed.
    func signOutOfCodex() async -> String? {
        guard let launch = await codexLaunch() else { return "Codex isn't set up yet." }
        do {
            try await CodexAccount.signOut(launch: launch)
            return nil
        } catch {
            return "Codex couldn't sign out. Try again."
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
        if option.kind == .signInChatGPT { return await signOutOfCodex() == nil }
        return await store.remove(provider: option.provider, account: AgentAccountCatalog.account(for: option), profileID: profileID)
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

    /// Runs the browser sign-in of `option` and stores the result. `.signInChatGPT` is Codex's own sign-in (Codex keeps
    /// the account); `.connectOpenRouter` stores its key here. Returns a message when it failed (never containing a
    /// token), nil when it worked.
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
                guard let launch = await codexLaunch() else { return "Set up Codex first, then sign in." }
                do {
                    _ = try await CodexAccount.signInWithChatGPT(launch: launch, openURL: opener, timeout: codexSignInTimeout)
                } catch AgentSignInError.denied(let text) {
                    return "The sign-in didn't finish: \(text)"
                } catch AgentSignInError.badResponse(let text) {
                    return "Codex couldn't finish the sign-in: \(text)"
                }
                return Task.isCancelled ? Self.message(for: .cancelled) : nil
            case .connectOpenRouter:
                var minted = try await AgentOpenRouterConnect.connect(config: openRouterConfig, openURL: opener)
                // (Agents redesign PR 1) Checked before it is saved, like a pasted key. Only a key OpenRouter itself
                // refuses is dropped (it is no use to anyone); a check that couldn't finish (busy, offline) keeps the
                // key OpenRouter just made, so it isn't left live there with no copy here. Its row says "Couldn't check".
                let result = await check(key: minted.secret, for: .openrouter)
                if result == .refused { return Self.message(for: result, service: .openrouter) }
                minted.metadata["check"] = result.storedValue
                credential = minted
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
        } catch let error as AgentChatError {
            if case .launchFailed = error { return "Codex couldn't be started. Try setting it up again." }
            return "The sign-in did not finish."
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

    // MARK: - Your own keys (Agents redesign PR 1)

    /// One row of "Your own keys": a stored account, no secret.
    struct KeyRow: Equatable {
        var service: AgentKeyService
        var info: AgentAccountInfo
        /// What the row shows in "Key or address": "sk-ant-…4f2a", "Connected" (OpenRouter's sign-in) or the address.
        var shown: String {
            switch service {
            case .openrouter: "Connected"
            case .local: info.metadata["baseURL"] ?? ""
            default: service.masked(hint: info.metadata["hint"])
            }
        }
        /// The last check, as the listing keeps it (nil: never checked).
        var lastCheck: AgentServiceCheckResult? { AgentServiceCheckResult(storedValue: info.metadata["check"]) }
        /// Ollama / LM Studio / another server, for an address.
        var serverTitle: String {
            if let label = info.metadata["label"], let server = AgentLocalServer(rawValue: label) { return server.title }
            if info.metadata["label"] == "other" { return "OpenAI-style server" }
            let url = info.metadata["baseURL"].flatMap(URL.init(string:))
            return url.flatMap(AgentLocalServer.matching)?.title ?? "Local model"
        }
    }

    /// The rows for `profileID`'s stored accounts, in the menu's order. Only what the person added has a row.
    func keyRows(profileID: UUID) async -> [KeyRow] {
        let list = await accounts(profileID: profileID)
        return AgentKeyService.allCases.compactMap { service in
            info(for: service.option, in: list).map { KeyRow(service: service, info: $0) }
        }
    }

    /// The services "+ Add a service" offers: those without a row yet (one address in all: OpenCode gets one).
    static func addable(existing: [KeyRow]) -> [AgentKeyService] {
        let have = Set(existing.map(\.service))
        return [AgentKeyService.openrouter, .anthropic, .openai, .gemini, .local].filter { !have.contains($0) }
    }

    /// Checks a key with its service (never the live services under tests unless a test asked for them).
    func check(key: String, for service: AgentKeyService) async -> AgentServiceCheckResult {
        let config = serviceCheckConfig
        if !Self.isRealApp, config == .live { return .problem("Aere doesn't check keys with the real services in tests.") }
        return await AgentServiceCheck.check(key: key, for: service, config: config)
    }

    /// Under the XCTest host / `--ui-testing` with no test fixture installed: nothing on this Mac is asked (a real
    /// Ollama or LM Studio on the build Mac must not change a test).
    private var isUnconfiguredTest: Bool { !Self.isRealApp && serviceCheckConfig == .live && localServerAddresses.isEmpty }

    func check(address: URL, key: String? = nil) async -> AgentServiceCheckResult {
        if isUnconfiguredTest { return .notRunning }
        return await AgentServiceCheck.check(address: address, key: key, config: serviceCheckConfig)
    }

    /// Ollama and LM Studio answering on this Mac right now.
    func runningLocalServers() async -> [AgentLocalServer] {
        if isUnconfiguredTest { return [] }
        return await AgentServiceCheck.runningLocalServers(config: serviceCheckConfig, addresses: localServerAddresses)
    }

    /// Where `server` is looked for (its usual address, or a test's).
    func address(of server: AgentLocalServer) -> String { localServerAddresses[server] ?? server.address }

    /// Why a check means the row isn't saved, in one sentence.
    static func message(for result: AgentServiceCheckResult, service: AgentKeyService) -> String {
        switch result {
        case .works, .models: ""
        case .refused: "\(service.provider.displayName) refused this key, so it wasn't saved. Check that you copied all of it."
        case .notRunning: "Nothing answers at that address yet. Start the server, then try again."
        case .problem(let text): text.isEmpty ? "The check didn't finish. Try again." : text
        }
    }

    /// What adding a row came to.
    enum AddOutcome: Equatable {
        case saved
        /// Not saved, and saving it anyway would not help (a wrong shape, a refused key, nothing answering).
        case notSaved(String)
        /// Not saved because the check couldn't tell (busy, offline, a key that may not list models): the person may
        /// save it anyway.
        case unsure(String)
        /// The card was closed while it was being checked: nothing was saved.
        case cancelled

        var problem: String? {
            switch self {
            case .saved, .cancelled: nil
            case .notSaved(let text), .unsure(let text): text
            }
        }
    }

    /// Adds (or replaces) `service`'s key: the shape check, then the service itself; saved only when it works, or when
    /// the check couldn't tell and `saveAnyway` is set. Returns the problem in one sentence, or nil when saved.
    func addKey(_ raw: String, service: AgentKeyService, profileID: UUID, saveAnyway: Bool = false) async -> String? {
        await addKeyOutcome(raw, service: service, profileID: profileID, saveAnyway: saveAnyway).problem
    }

    func addKeyOutcome(_ raw: String, service: AgentKeyService, profileID: UUID, saveAnyway: Bool = false) async -> AddOutcome {
        if let problem = AgentAccountCatalog.problem(withKey: raw, for: service.provider) { return .notSaved(problem) }
        let key = AgentAccountCatalog.cleanedKey(raw)
        let result = await check(key: key, for: service)
        if let refusal = Self.refusal(result, service: service, saveAnyway: saveAnyway) { return refusal }
        // The card was closed while the service answered: nothing is saved.
        if Task.isCancelled { return .cancelled }
        let credential = AgentCredential(secret: key, metadata: ["hint": AgentAccountCatalog.hint(forKey: key),
                                                                  "check": result.storedValue])
        let saved = await store.save(credential, provider: service.provider, account: AgentAccountCatalog.account(for: service.option),
                                     profileID: profileID)
        return saved ? .saved : .notSaved("The key could not be saved to your Keychain.")
    }

    /// Adds (or replaces) the local / OpenAI-style address: saved only when a server answers there with its models.
    /// `label`: ollama, lmstudio or other (shown as the row's name; OpenCode never reads it). `key`: optional, for a
    /// server that wants one (sent only over https or to this Mac; kept in the Keychain like any key).
    func addAddress(_ raw: String, label: String, profileID: UUID, key rawKey: String? = nil, saveAnyway: Bool = false) async -> String? {
        await addAddressOutcome(raw, label: label, profileID: profileID, key: rawKey, saveAnyway: saveAnyway).problem
    }

    /// `keepsSavedKey`: (Nightly review) "Change address…" with the key left empty keeps the key saved with the old
    /// address (read from the Keychain, which may ask to confirm), instead of silently dropping it.
    func addAddressOutcome(_ raw: String, label: String, profileID: UUID, key rawKey: String? = nil,
                           saveAnyway: Bool = false, keepsSavedKey: Bool = false) async -> AddOutcome {
        guard let url = AgentAccountCatalog.normalizedLocalURL(raw) else {
            return .notSaved("Use an address that starts with http:// or https://, like http://127.0.0.1:11434.")
        }
        var key = rawKey.map(AgentAccountCatalog.cleanedKey) ?? ""
        // (Nightly security review) A very short key is refused: it would be too easy to guess.
        if !key.isEmpty, key.count < AgentAccountCatalog.minimumServerKeyLength {
            return .notSaved("That is too short to be a key. Paste the whole key, or leave it out.")
        }
        var keptKey = false
        if key.isEmpty, keepsSavedKey,
           let saved = await store.credential(provider: .localModel, account: AgentAccountCatalog.defaultAccount, profileID: profileID),
           saved.metadata["hasKey"] == "1", !saved.secret.isEmpty {
            key = saved.secret
            keptKey = true
        }
        if !key.isEmpty, !AgentServiceCheck.maySendKey(to: url) {
            return .notSaved(keptKey ? "This server's saved key goes only over https or to this Mac. Use an https address."
                                     : "Aere sends a key only over https or to this Mac. Use an https address, or leave the key out.")
        }
        let result = await check(address: url, key: key)
        if let refusal = Self.refusal(result, service: .local, saveAnyway: saveAnyway) { return refusal }
        if Task.isCancelled { return .cancelled }
        var metadata = ["baseURL": url.absoluteString, "label": label, "check": result.storedValue]
        if !key.isEmpty {
            metadata["hasKey"] = "1"
            metadata["hint"] = AgentAccountCatalog.hint(forKey: key)
        }
        let saved = await store.save(AgentCredential(secret: key, metadata: metadata), provider: .localModel,
                                     account: AgentAccountCatalog.defaultAccount, profileID: profileID)
        return saved ? .saved : .notSaved("The address could not be saved.")
    }

    /// Nil when `result` may be saved; otherwise why not, and whether saving it anyway is offered.
    private static func refusal(_ result: AgentServiceCheckResult, service: AgentKeyService, saveAnyway: Bool) -> AddOutcome? {
        switch result {
        case .works, .models: nil
        case .problem: saveAnyway ? nil : .unsure(message(for: result, service: service))
        case .refused, .notRunning: .notSaved(message(for: result, service: service))
        }
    }

    /// Checks a saved row again. An address is asked at once (nothing secret is read); a key is read from the Keychain
    /// (which may ask the person to confirm) and its new result is kept in its listing. Nil: nothing could be checked
    /// (the key couldn't be read).
    func recheck(_ row: KeyRow, profileID: UUID) async -> AgentServiceCheckResult? {
        if row.service == .local {
            guard let url = row.info.metadata["baseURL"].flatMap(AgentAccountCatalog.normalizedLocalURL) else { return .notRunning }
            // An address saved with a key: the key is read (which may ask to confirm) only for this.
            var key: String?
            if row.info.metadata["hasKey"] == "1" {
                key = await store.credential(provider: .localModel, account: row.info.account, profileID: profileID)?.secret
            }
            return await check(address: url, key: key)
        }
        let account = AgentAccountCatalog.account(for: row.service.option)
        guard var credential = await store.credential(provider: row.service.provider, account: account, profileID: profileID)
        else { return nil }
        let result = await check(key: credential.secret, for: row.service)
        if case .problem = result { return result }   // Offline or busy: the key's last real answer stays.
        credential.metadata["check"] = result.storedValue
        _ = await store.save(credential, provider: row.service.provider, account: account, profileID: profileID)
        return result
    }

    /// Deleting a profile removes its accounts.
    func profileWasDeleted(_ profileID: UUID) {
        // Marked at once (before the async removal): a sign-in or refresh still running can't save afterwards.
        guardedStore.markRemoved(profileID: profileID)
        Task { await removeAllAccounts(profileID: profileID) }
    }

    func removeAllAccounts(profileID: UUID) async { await store.removeAll(profileID: profileID) }
}
