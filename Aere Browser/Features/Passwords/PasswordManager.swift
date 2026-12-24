//
//  PasswordManager.swift
//  Aere Browser
//
//  (M12c) Passwords: save, autofill, manager. One `PasswordManager` per session (AereAppController), shared by
//  every window, Peek and Little Arc through the engine.
//
//  • Saving: AerePageScript (in the isolated "aere" world, main frame only) reports a login form submission with
//    the user name and password. The manager checks the origin (https, or http on 127.0.0.1 / ::1 / localhost),
//    incognito, "never for this site", and what is already saved, then puts a `PasswordSaveOffer` on the tab
//    (`TabWebState.passwordOffer`): a banner with Save / Never for This Site / Not Now that belongs to the tab, so
//    it survives the navigation that follows the submit.
//  • Filling: a focused user name / password field on an origin with saved logins gets `PasswordSuggestions`
//    (`TabWebState.passwordSuggestions`), shown by the tab's pane as a small card under the field. Nothing is
//    filled until a suggestion is chosen; the script then sets the values and fires input / change events.
//  • The Passwords card (BrowserWindowController.showPasswords) lists, copies and deletes logins.
//

import AppKit
import Foundation
import LocalAuthentication
import WebKit

/// "Save password for …?" on a tab. Holds the password until it is answered; it never prints it.
@MainActor
final class PasswordSaveOffer: Identifiable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    enum Kind: String { case save, update }
    enum Answer: String { case save, never, notNow, dismissed }

    let id = UUID()
    let kind: Kind
    let origin: String
    let username: String
    let profileID: UUID
    fileprivate let secret: String
    private var handler: ((PasswordSaveOffer, Answer) -> Void)?
    private(set) var answer: Answer?

    fileprivate init(kind: Kind, origin: String, username: String, password: String, profileID: UUID,
                     handler: @escaping (PasswordSaveOffer, Answer) -> Void) {
        self.kind = kind
        self.origin = origin
        self.username = username
        self.secret = password
        self.profileID = profileID
        self.handler = handler
    }

    var host: String { PasswordPolicy.displayHost(ofOrigin: origin) }
    var title: String { kind == .save ? "Save password for \(host)?" : "Update password for \(host)?" }
    var message: String {
        let who = username.isEmpty ? "This login has no user name." : "User name: \(username)"
        return kind == .save
            ? "\(who). Aere keeps passwords in your login keychain, separately for each profile."
            : "\(who). The site took a different password from the one Aere saved."
    }

    /// Answered once; later calls do nothing.
    func respond(_ answer: Answer) {
        guard let handler else { return }
        self.handler = nil
        self.answer = answer
        handler(self, answer)
    }

    var description: String { "PasswordSaveOffer(\(kind.rawValue), \(origin), user: \(username), password: <redacted>)" }
    var debugDescription: String { description }
    /// (M12c QA) `dump`, `Mirror` and anything else that reflects over the offer see no password (the default
    /// mirror lists every stored property, `secret` included).
    var customMirror: Mirror {
        Mirror(self, children: ["kind": kind, "origin": origin, "username": username, "password": "<redacted>"],
               displayStyle: .class)
    }
}

/// The logins offered for a focused login field (`TabWebState.passwordSuggestions`).
nonisolated struct PasswordSuggestions: Equatable, Sendable {
    var origin: String
    var logins: [SavedLogin]
    /// The field's box in CSS pixels of the page's viewport (the pane converts it).
    var fieldRect: CGRect
    /// The page's focus counter for the field (a blur or another focus with another number ends these).
    var focusSequence: Int
    /// (Privacy round) A new-password field: the card offers "Use Strong Password" (and no saved logins).
    var offersStrong = false
}

/// Copies to the pasteboard. Passwords carry `org.nspasteboard.ConcealedType` (clipboard managers skip them) and
/// are cleared after `clearDelay` if nothing else was copied meanwhile. Under tests it is a private named
/// pasteboard, never the general one.
@MainActor
final class PasswordPasteboard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    let pasteboard: NSPasteboard
    private let isPrivate: Bool
    var clearDelay: TimeInterval = 60
    private var clearTask: Task<Void, Never>?
    /// The change count right after the last password was written (nil when none is waiting to be cleared).
    private(set) var pendingClearChangeCount: Int?

    init(testing: Bool, name: String) {
        isPrivate = testing
        pasteboard = testing ? NSPasteboard(name: NSPasteboard.Name(name)) : .general
    }

    func copy(username: String) {
        pasteboard.clearContents()
        pasteboard.setString(username, forType: .string)
    }

    func copy(password: String) {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, Self.concealedType], owner: nil)
        pasteboard.setString(password, forType: .string)
        pasteboard.setData(Data(), forType: Self.concealedType)
        let written = pasteboard.changeCount
        pendingClearChangeCount = written
        clearTask?.cancel()
        let delay = clearDelay
        clearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.clearIfUnchanged(since: written)
        }
    }

    /// Clears the password if the pasteboard still holds it (nothing copied since).
    func clearIfUnchanged(since changeCount: Int) {
        guard pendingClearChangeCount == changeCount else { return }
        pendingClearChangeCount = nil
        if pasteboard.changeCount == changeCount { pasteboard.clearContents() }
    }

    func shutDown() {
        clearTask?.cancel()
        clearTask = nil
        if let count = pendingClearChangeCount { clearIfUnchanged(since: count) }
        if isPrivate { pasteboard.releaseGlobally() }
    }
}

@MainActor
final class PasswordManager {
    static let didChangeNotification = Notification.Name("AerePasswordsDidChange")

    let backend: PasswordStore
    let pasteboard: PasswordPasteboard
    /// Under the XCTest host / `--ui-testing`: no LocalAuthentication prompt; `authenticationResponder` answers.
    let isTesting: Bool
    private let store: AereStore?
    /// "Never save for this site": origin → when, per profile.
    private var exceptions: [UUID: [String: Date]] = [:]

    /// Test hook: answers "confirm it's you" (nil = denied). Never consulted outside tests.
    var authenticationResponder: ((String) -> Bool)?
    private(set) var authenticationRequests = 0
    /// What happened, in order (tests wait on it). Never holds a password.
    private(set) var events: [String] = []
    /// Fills done, with what the page script reported ("username,password", "origin-mismatch", …).
    private(set) var lastFillResult: String?
    private(set) var fillCount = 0
    /// (Privacy round) "Use Strong Password": what the page script reported ("password:2", "constraint", …; never the
    /// password) and how many fills worked.
    var lastStrongResult: String?
    var strongFillCount = 0
    /// (Security round) Compromised / reused / weak state per profile (PasswordHealth.swift).
    let health = PasswordHealthState()
    /// Why the last compromised-password check failed ("you seem to be offline", …).
    var lastHealthError: String?

    init(backend: PasswordStore, store: AereStore?, exceptions: [PasswordExceptionRecord], isTesting: Bool,
         pasteboardName: String) {
        self.backend = backend
        self.store = store
        self.isTesting = isTesting
        pasteboard = PasswordPasteboard(testing: isTesting, name: pasteboardName)
        for record in exceptions { self.exceptions[record.profileID, default: [:]][record.origin] = record.createdAt }
        // (Security round) The weekly compromised-password check (never under the XCTest host unless a test opts in).
        PasswordHealthScheduler.start()
    }

    func shutDown() {
        pasteboard.shutDown()
    }

    func record(_ event: String) {
        events.append(event)
        if events.count > 200 { events.removeFirst(events.count - 200) }
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: Exceptions

    func isException(profileID: UUID, origin: String) -> Bool { exceptions[profileID]?[origin] != nil }

    /// The profile's "never saved" sites, by host.
    func exceptions(profileID: UUID) -> [PasswordExceptionRecord] {
        (exceptions[profileID] ?? [:]).map { PasswordExceptionRecord(profileID: profileID, origin: $0.key, createdAt: $0.value) }
            .sorted { ($0.host, $0.origin) < ($1.host, $1.origin) }
    }

    func addException(profileID: UUID, origin: String) {
        let now = Date()
        exceptions[profileID, default: [:]][origin] = now
        store?.addPasswordException(PasswordExceptionRecord(profileID: profileID, origin: origin, createdAt: now))
        record("never \(origin)")
        notifyChange()
    }

    /// What Forget This Site cleared in this run, so an Undo from before doesn't bring it back.
    private(set) var cleared = ClearedLog()

    /// Forget This Site: its "never saved" answers. (Saved passwords stay.)
    func forgetExceptions(of site: String, profileID: UUID) {
        cleared.note(.site(site), profileID: profileID)
        for record in exceptions(profileID: profileID) where PasswordPolicy.host(ofOrigin: record.origin).map({ SiteIdentity.host($0, isWithin: site) }) == true {
            removeException(profileID: profileID, origin: record.origin)
        }
    }

    @discardableResult
    func removeException(profileID: UUID, origin: String) -> PasswordExceptionRecord? {
        guard let createdAt = exceptions[profileID]?.removeValue(forKey: origin) else { return nil }
        store?.removePasswordException(profileID: profileID, origin: origin)
        record("removed never \(origin)")
        notifyChange()
        return PasswordExceptionRecord(profileID: profileID, origin: origin, createdAt: createdAt)
    }

    /// (Managing things) Undo of a removed "never saved" site, with the `cleared.mark` of its removal. False: the site was
    /// forgotten since, so it stays removed. (One chosen again meanwhile is the same answer.)
    @discardableResult
    func putBackException(_ exception: PasswordExceptionRecord, removedAt mark: Int) -> Bool {
        // (Not `exception.host`: that is for showing, with the port.)
        let host = PasswordPolicy.host(ofOrigin: exception.origin) ?? ""
        guard !cleared.hasForgotten(host: host, profileID: exception.profileID, after: mark) else { return false }
        guard exceptions[exception.profileID]?[exception.origin] == nil else { return true }
        exceptions[exception.profileID, default: [:]][exception.origin] = exception.createdAt
        store?.addPasswordException(exception)
        record("put back never \(exception.origin)")
        notifyChange()
        return true
    }

    // MARK: Logins

    /// The profile's logins, by host then user name.
    func logins(profileID: UUID) async -> [SavedLogin] {
        await backend.logins(profileID: profileID).sorted {
            ($0.host, $0.origin, $0.username.lowercased()) < ($1.host, $1.origin, $1.username.lowercased())
        }
    }

    @discardableResult
    func delete(_ login: SavedLogin, profileID: UUID) async -> Bool {
        let removed = await backend.delete(profileID: profileID, origin: login.origin, username: login.username)
        record("deleted \(login.origin)")
        notifyChange()
        return removed
    }

    /// (Managing things) Deletes a login that Undo can bring back. Its password leaves the store now and is held in memory by
    /// the answer until it is back (`putBack`) or let go. nil: nothing was deleted (it is gone, or its password can't be read).
    func take(_ login: SavedLogin, profileID: UUID) async -> RemovedLogin? {
        guard let removed = await backend.take(profileID: profileID, origin: login.origin, username: login.username) else { return nil }
        record("deleted \(login.origin)")
        notifyChange()
        return removed
    }

    /// Undo. When the Keychain refuses (`.failed`), `removed` keeps the password, or it would be lost: Undo can be offered again.
    func putBack(_ removed: RemovedLogin, profileID: UUID) async -> LoginPutBackResult {
        let result = await backend.putBack(removed, profileID: profileID)
        if result != .failed { removed.forget() }
        record("put back \(result) \(removed.login.origin)")
        if result == .done { notifyChange() }
        return result
    }

    /// Why what was typed in the card's form can't be saved, in words for the person.
    enum EditProblem: Equatable {
        case site, insecureSite, username, noPassword, passwordTooLong
        case taken(site: String, username: String)
        case gone, failed, notConfirmed

        var message: String {
            switch self {
            case .site: "Type the site’s address, such as github.com."
            case .insecureSite: "Aere only saves passwords for https sites."
            case .username: "That user name is too long."
            case .noPassword: "Type the password."
            case .passwordTooLong: "That password is too long."
            case .taken(let site, let username):
                username.isEmpty ? "A password for \(site) without a user name is saved already." : "A password for \(username) on \(site) is saved already."
            case .gone: "That password isn’t saved any more."
            case .failed: "Your Mac’s Keychain didn’t save it. Try again."
            case .notConfirmed: "Couldn't confirm it's you, so nothing was saved."
            }
        }
    }

    /// "github.com", "https://github.com/login" → "https://github.com".
    nonisolated static func origin(typed: String) -> String? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace) else { return nil }
        guard let url = URL(string: typed.contains("://") ? typed : "https://" + typed), url.user() == nil else { return nil }
        return PasswordPolicy.origin(of: url)
    }

    /// Saves what was typed for `login` (nil: a new one). An empty password keeps the saved one. The caller has confirmed it's
    /// the user when `login` is a saved one.
    func save(site: String, username: String, password: String, editing login: SavedLogin?, profileID: UUID) async -> Result<SavedLogin, EditFailure> {
        func fail(_ problem: EditProblem) -> Result<SavedLogin, EditFailure> { .failure(EditFailure(problem: problem)) }
        guard let origin = Self.origin(typed: site) else { return fail(.site) }
        guard PasswordPolicy.allowsPasswords(origin: origin) else { return fail(.insecureSite) }
        guard let username = PasswordPolicy.cleanUsername(username) else { return fail(.username) }
        guard login != nil || !password.isEmpty else { return fail(.noPassword) }
        guard password.count <= PasswordPolicy.maxPasswordLength else { return fail(.passwordTooLong) }
        let key = PasswordPolicy.key(origin: origin, username: username)
        let taken = EditProblem.taken(site: PasswordPolicy.displayHost(ofOrigin: origin), username: username)
        if let login {
            switch await backend.edit(profileID: profileID, login, origin: origin, username: username, password: password.isEmpty ? nil : password) {
            case .saved: break
            case .taken: return fail(taken)
            case .gone: return fail(.gone)
            case .failed: return fail(.failed)
            }
            if password.isEmpty { moveHealthMark(from: login.id, to: key, profileID: profileID) }
            record("edited \(origin)")
        } else {
            switch await backend.add(profileID: profileID, origin: origin, username: username, password: password) {
            case .saved: break
            case .taken: return fail(taken)
            case .gone, .failed: return fail(.failed)
            }
            record("added \(origin)")
        }
        notifyChange()
        guard let saved = await backend.logins(profileID: profileID).first(where: { $0.id == key }) else { return fail(.gone) }
        return .success(saved)
    }

    struct EditFailure: Error { let problem: EditProblem }

    func copyUsername(_ login: SavedLogin) {
        pasteboard.copy(username: login.username)
        record("copied user name \(login.origin)")
    }

    /// Copies the password (the caller has confirmed it's the user). False if the login is gone.
    func copyPassword(_ login: SavedLogin, profileID: UUID) async -> Bool {
        guard let password = await backend.password(profileID: profileID, origin: login.origin, username: login.username) else {
            return false
        }
        pasteboard.copy(password: password)
        record("copied password \(login.origin)")
        return true
    }

    /// Device-owner authentication (Touch ID or the login password) through LocalAuthentication; under tests
    /// only `authenticationResponder` answers, and no prompt is ever shown.
    func authenticate(reason: String) async -> Bool {
        authenticationRequests += 1
        if isTesting {
            let allowed = authenticationResponder?(reason) ?? false
            record(allowed ? "authenticated" : "authentication denied")
            return allowed
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }

    /// A profile was deleted: its logins go (its exceptions go with its SQLite rows).
    func profileWasDeleted(_ profileID: UUID) {
        exceptions[profileID] = nil
        forgetHealth(profileID: profileID)
        let backend = backend
        Task { await backend.removeAll(profileID: profileID) }
        record("profile deleted")
        notifyChange()
    }

    // MARK: Saving

    /// The page script saw a login form submitted in `tab`'s main frame (`origin` comes from WebKit's frame info,
    /// not from the page).
    func tab(_ tab: WebKitTab, didSubmitLogin username: String, password: String, origin: String) {
        let profileID = tab.profile.id
        guard !tab.profile.isIncognito else {
            record("refused incognito")
            return
        }
        guard !tab.isAgentControlled else { return record("refused agent tab") }  // (M18) no autofill in agent tabs
        guard PasswordPolicy.allowsPasswords(origin: origin) else {
            record("refused insecure \(origin)")
            return
        }
        guard !isException(profileID: profileID, origin: origin) else {
            record("refused never \(origin)")
            return
        }
        if let offer = tab.state.passwordOffer, offer.origin == origin, offer.username == username, offer.secret == password {
            return
        }
        Task { [weak self, weak tab] in
            guard let self else { return }
            let saved = await self.backend.logins(profileID: profileID).contains { $0.origin == origin && $0.username == username }
            var kind = PasswordSaveOffer.Kind.save
            if saved {
                if await self.backend.password(profileID: profileID, origin: origin, username: username) == password {
                    await self.backend.markUsed(profileID: profileID, origin: origin, username: username)
                    self.record("already saved \(origin)")
                    return
                }
                kind = .update
            }
            guard let tab, !tab.isClosed, !self.isException(profileID: profileID, origin: origin) else { return }
            let offer = PasswordSaveOffer(kind: kind, origin: origin, username: username, password: password,
                                          profileID: profileID) { [weak self, weak tab] offer, answer in
                self?.answer(offer, answer, in: tab)
            }
            tab.state.passwordOffer?.respond(.dismissed)
            tab.state.passwordOffer = offer
            self.record("offered \(kind.rawValue) \(origin)")
        }
    }

    private func answer(_ offer: PasswordSaveOffer, _ answer: PasswordSaveOffer.Answer, in tab: WebKitTab?) {
        if let tab, tab.state.passwordOffer === offer { tab.state.passwordOffer = nil }
        switch answer {
        case .save:
            let backend = backend
            let (profileID, origin, username, password) = (offer.profileID, offer.origin, offer.username, offer.secret)
            Task { [weak self] in
                let ok = await backend.save(profileID: profileID, origin: origin, username: username, password: password)
                self?.record(ok ? "saved \(origin)" : "save failed \(origin)")
                self?.notifyChange()
            }
        case .never:
            addException(profileID: offer.profileID, origin: offer.origin)
        case .notNow:
            record("not now \(offer.origin)")
        case .dismissed:
            record("dismissed \(offer.origin)")
        }
    }

    // MARK: HTTP logins (Pages 2026-12-13)

    /// The site's HTTP sign-in sheet (Basic / Digest) may offer "Remember in Passwords" for `origin` in `tab`: not in a
    /// private window or an agent's tab, not on plain http other than this Mac, not for a "never save" site.
    func canRememberHTTPLogin(origin: String, in tab: WebKitTab) -> Bool {
        !tab.profile.isIncognito && !tab.isAgentControlled && PasswordPolicy.allowsPasswords(origin: origin)
            && !isException(profileID: tab.profile.id, origin: origin)
    }

    /// The saved login to type into the sign-in sheet for `origin`: the one used most recently (same rules as filling a
    /// form: never in a private window or an agent's tab, never on plain http other than this Mac).
    func httpLogin(origin: String, in tab: WebKitTab) async -> (username: String, password: String)? {
        guard !tab.profile.isIncognito, !tab.isAgentControlled, PasswordPolicy.allowsPasswords(origin: origin) else {
            return nil
        }
        let profileID = tab.profile.id
        let logins = await backend.logins(profileID: profileID).filter { $0.origin == origin }
        guard let login = logins.max(by: { ($0.lastUsed ?? $0.modified) < ($1.lastUsed ?? $1.modified) }),
              let password = await backend.password(profileID: profileID, origin: origin, username: login.username) else {
            return nil
        }
        record("offered http login \(origin)")
        return (login.username, password)
    }

    /// The site accepted a login typed into the sign-in sheet with "Remember in Passwords" ticked: save it (or mark it
    /// used when it is already saved as is).
    func rememberHTTPLogin(origin: String, username: String, password: String, profileID: UUID) {
        guard PasswordPolicy.allowsPasswords(origin: origin), !isException(profileID: profileID, origin: origin),
              let username = PasswordPolicy.cleanUsername(username), password.count <= PasswordPolicy.maxPasswordLength
        else { return record("http login refused \(origin)") }
        let backend = backend
        Task { [weak self] in
            if await backend.password(profileID: profileID, origin: origin, username: username) == password {
                await backend.markUsed(profileID: profileID, origin: origin, username: username)
                self?.record("http login used \(origin)")
                return
            }
            let ok = await backend.save(profileID: profileID, origin: origin, username: username, password: password)
            self?.record(ok ? "saved http login \(origin)" : "save failed \(origin)")
            self?.notifyChange()
        }
    }

    // MARK: Filling

    /// A user name or password field got focus in `tab`'s main frame. Shows suggestions if the exact origin has
    /// saved logins (never in incognito, never on plain http other than loopback, never when the page has
    /// moved to another origin meanwhile).
    func tab(_ tab: WebKitTab, didFocusLoginFieldAt rect: CGRect, origin: String, sequence: Int, isNewPassword: Bool = false) {
        guard !tab.profile.isIncognito, !tab.isAgentControlled, PasswordPolicy.allowsPasswords(origin: origin),
              PasswordPolicy.origin(of: tab.webView?.url) == origin, Self.pageHasKeyboardFocus(tab) else {
            tab.state.passwordSuggestions = nil
            return
        }
        if isNewPassword {
            tab.state.passwordSuggestions = PasswordSuggestions(origin: origin, logins: [], fieldRect: rect,
                                                                focusSequence: sequence, offersStrong: true)
            record("suggested strong \(origin)")
            return
        }
        let profileID = tab.profile.id
        Task { [weak self, weak tab] in
            guard let self else { return }
            let logins = await self.logins(profileID: profileID).filter { $0.origin == origin }
            guard let tab, !tab.isClosed, tab.loginFocusSequence == sequence,
                  PasswordPolicy.origin(of: tab.webView?.url) == origin, Self.pageHasKeyboardFocus(tab) else { return }
            if logins.isEmpty {
                tab.state.passwordSuggestions = nil
            } else {
                tab.state.passwordSuggestions = PasswordSuggestions(origin: origin, logins: logins, fieldRect: rect,
                                                                    focusSequence: sequence)
                self.record("suggested \(logins.count) \(origin)")
            }
        }
    }

    /// (M12c QA) Suggestions are for the page the user is typing in: its web view is in a window and has keyboard
    /// focus there. A background tab (no window) or a page whose window focus is elsewhere (the address field, a
    /// card) that focuses a login field by script gets none, so no card waits for the user behind their back.
    static func pageHasKeyboardFocus(_ tab: WebKitTab) -> Bool {
        guard let webView = tab.webView, let window = webView.shownWindow,
              let responder = window.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    /// Fills `login` into the focused form of `tab` (a suggestion was chosen). The origin is checked natively and
    /// again by the page script before anything is written.
    func fill(_ login: SavedLogin, in tab: WebKitTab) {
        let profileID = tab.profile.id
        tab.state.passwordSuggestions = nil
        guard !tab.profile.isIncognito, !tab.isAgentControlled, PasswordPolicy.allowsPasswords(origin: login.origin),
              PasswordPolicy.origin(of: tab.webView?.url) == login.origin else {
            record("fill refused \(login.origin)")
            return
        }
        Task { [weak self, weak tab] in
            guard let self, let password = await self.backend.password(profileID: profileID, origin: login.origin,
                                                                       username: login.username) else { return }
            guard let tab, !tab.isClosed, PasswordPolicy.origin(of: tab.webView?.url) == login.origin else { return }
            tab.callInAereWorld("return window.__aerePasswords ? window.__aerePasswords.fill(username, password, origin) : 'no-script';",
                                arguments: ["username": login.username, "password": password, "origin": login.origin]) {
                [weak self] value in
                guard let self else { return }
                let result = value as? String ?? "failed"
                self.lastFillResult = result
                self.fillCount += 1
                self.record("filled \(result) \(login.origin)")
                if result.contains("password") {
                    Task { await self.backend.markUsed(profileID: profileID, origin: login.origin, username: login.username) }
                }
            }
        }
    }
}
