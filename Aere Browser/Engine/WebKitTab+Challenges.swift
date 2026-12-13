//
//  WebKitTab+Challenges.swift
//  Aere Browser
//
//  (Pages 2026-12-13) The navigation delegate's authentication-challenge callback:
//  • Server trust: the HTTPS-First tests' own certificate (XCTest host only, `HTTPSUpgradeTestTrust.swift`), then a
//    certificate the user chose to visit anyway (`CertificateExceptions`, never in an agent-controlled tab), else
//    WebKit's default handling (a bad certificate fails the load and the tab shows the certificate card).
//  • HTTP Basic / Digest / NTLM (not proxies): the sign-in sheet (`HTTPAuthPrompt`).
//  • (Bundle fixes 2026-12-13) "Remember in Passwords" is offered only when the challenge came from a page or frame load
//    (the response that says whether the login worked is then one Aere sees); a background request's (fetch / XHR)
//    answer is invisible to it, and a wrong password answered with 403 there was saved by the next page load. The
//    waiting save is tied to the challenged address and protection space, dropped by any answer of 400 or more from the
//    site, by a new challenge, and after `HTTPLoginSave.lifetime`.
//  • Everything else (client certificates, Negotiate, proxies): WebKit's default handling, as before.
//

import Foundation
import WebKit

/// (Bundle fixes 2026-12-13) A "Remember in Passwords" login waiting for the site's answer.
struct HTTPLoginSave {
    /// How long the site has to answer before the login is forgotten (never saved).
    static let lifetime: TimeInterval = 60

    var key: String
    var origin: String
    /// The challenged address (no fragment).
    var url: URL
    /// The challenged address was the main frame's load (its server redirects may answer for it).
    var isMainFrameLoad: Bool
    var username: String
    var password: String
    var createdAt: Date

    var isExpired: Bool { Date().timeIntervalSince(createdAt) > Self.lifetime }
}

extension WebKitTab {
    /// An address without its fragment (how loads and challenges are compared).
    static func challengeComparable(_ url: URL?) -> URL? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = nil
        return parts.url ?? url
    }

    /// Remembers the address of a page or frame load (main frame, frames, redirects) until its answer arrives (or for
    /// `HTTPLoginSave.lifetime` at most: a load that failed or was refused never answers): a challenge for one of these
    /// came from a load whose answer the navigation delegate sees. The main frame's load and its redirects are kept as
    /// one chain, so only a redirect of the challenged load can confirm its login.
    func noteLoadForHTTPAuth(_ url: URL?, mainFrame: Bool, redirect: Bool) {
        guard let url = Self.challengeComparable(url) else { return }
        let now = Date()
        recentLoads.removeAll { $0.url == url || now.timeIntervalSince($0.at) > HTTPLoginSave.lifetime }
        recentLoads.append((url, now))
        if recentLoads.count > 16 { recentLoads.removeFirst() }
        guard mainFrame else { return }
        if redirect {
            if mainFrameLoadChain.last != url { mainFrameLoadChain.append(url) }
            if mainFrameLoadChain.count > 20 { mainFrameLoadChain.removeFirst() }
        } else {
            mainFrameLoadChain = [url]
        }
    }

    /// A page or frame load is waiting for its answer at `url`.
    private func isLoadInFlight(_ url: URL) -> Bool {
        recentLoads.contains { $0.url == url && Date().timeIntervalSince($0.at) <= HTTPLoginSave.lifetime }
    }

    @objc(webView:didReceiveAuthenticationChallenge:completionHandler:)
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            if let credential = HTTPSUpgradePolicy.testCredential(for: challenge) {
                return completionHandler(.useCredential, credential)
            }
            if !isAgentControlled, let credential = CertificateExceptions.credential(for: challenge, profileID: profile.id) {
                return completionHandler(.useCredential, credential)
            }
            return completionHandler(.performDefaultHandling, nil)
        }
        guard HTTPAuthPrompt.handledMethods.contains(space.authenticationMethod), !space.isProxy() else {
            return completionHandler(.performDefaultHandling, nil)
        }
        handleHTTPAuth(challenge) { answer in
            switch answer {
            case .logIn(let username, let password, _):
                completionHandler(.useCredential, URLCredential(user: username, password: password, persistence: .forSession))
            case .cancel:
                // No credential: the request goes on without one and the page shows the server's own 401 page.
                completionHandler(.useCredential, nil)
            case .abandon:
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }


    /// Asks for a user name and password (one sheet per tab) and calls `answer` once.
    private func handleHTTPAuth(_ challenge: URLAuthenticationChallenge,
                                answer: @escaping @MainActor (HTTPAuthPrompt.Answer) -> Void) {
        let space = challenge.protectionSpace
        // (M18) An agent's tab never shows the sheet: the agent gets the 401 page, as before the sheet existed.
        guard !isClosed, !isAgentControlled, let origin = HTTPAuthPrompt.origin(of: space) else { return answer(.cancel) }
        let key = HTTPAuthPrompt.spaceKey(space)
        // Only the site the tab is on (or loading) may ask: a picture or frame from another site can't put "Log in to
        // <other site>" over this page (a phishing trick); and a space the person cancelled stays cancelled until they
        // load something themselves.
        guard origin == PasswordPolicy.origin(of: webView?.url), !cancelledHTTPAuthSpaces.contains(key) else {
            return answer(.cancel)
        }
        // A new challenge (a wrong password answered with another 401, or another request asking) ends any waiting
        // save: only the answer to the login it was typed for may confirm it.
        pendingHTTPLoginSave = nil
        // Wrong too many times: stop asking; the page shows the server's 401.
        guard challenge.previousFailureCount < HTTPAuthPrompt.maxAttempts else {
            httpAuthGaveUp += 1
            return answer(.cancel)
        }
        // One sheet per tab: a challenge for the same site and realm waits for the same answer; any other one goes on
        // without a login.
        if let shown = state.httpAuthPrompt {
            guard shown.spaceKey == key else { return answer(.cancel) }
            return shown.join(answer)
        }
        if let lookup = httpAuthLookup {
            guard lookup.key == key else { return answer(.cancel) }
            httpAuthLookup?.waiting.append(answer)
            return
        }
        httpAuthLookup = (key, [answer])
        let failedBefore = challenge.previousFailureCount > 0
        let typedBefore = failedBefore ? lastHTTPAuthUsername[key] : nil
        let isSecure = (space.protocol ?? "").lowercased() == "https"
        let challengedURL = Self.challengeComparable(challenge.failureResponse?.url)
        let fromLoad = challengedURL.map { isLoadInFlight($0) } ?? false
        let mainFrameLoad = challengedURL.map { mainFrameLoadChain.contains($0) } ?? false
        let displayHost = PasswordPolicy.displayHost(ofOrigin: origin)
        let passwords = passwordManager
        Task { [weak self] in
            // A saved login for this exact origin is typed in already (not after a failure: then what was typed stays).
            var saved: (username: String, password: String)?
            if !failedBefore, let passwords, let tab = self { saved = await passwords.httpLogin(origin: origin, in: tab) }
            guard let self, let lookup = self.httpAuthLookup, lookup.key == key else { return }
            self.httpAuthLookup = nil
            let waiting = lookup.waiting
            guard !self.isClosed else { return waiting.forEach { $0(.abandon) } }
            // Only a page or frame load's answer is seen, so only then can "Remember" wait for it.
            let canRemember = fromLoad && (passwords?.canRememberHTTPLogin(origin: origin, in: self) ?? false)
            let prompt = HTTPAuthPrompt(origin: origin, displayHost: displayHost, isSecure: isSecure, failedBefore: failedBefore,
                                        username: saved?.username ?? typedBefore ?? "", password: saved?.password ?? "",
                                        canRemember: canRemember, rememberByDefault: canRemember && saved != nil,
                                        spaceKey: key) { [weak self] reply in
                if let self, case .logIn(let username, let password, let remember) = reply {
                    self.lastHTTPAuthUsername[key] = username
                    if remember, canRemember, let challengedURL {
                        let save = HTTPLoginSave(key: key, origin: origin, url: challengedURL, isMainFrameLoad: mainFrameLoad,
                                                 username: username, password: password, createdAt: Date())
                        self.pendingHTTPLoginSave = save
                        self.expireHTTPLoginSave(save)
                    } else {
                        self.pendingHTTPLoginSave = nil
                    }
                }
                if let self, case .cancel = reply { self.cancelledHTTPAuthSpaces.insert(key) }
                waiting.forEach { $0(reply) }
            }
            self.httpAuthSheetsShown += 1
            self.state.httpAuthPrompt = prompt
        }
    }

    /// The sheet's answer (Log In / Cancel) from the page card.
    func answerHTTPAuth(_ prompt: HTTPAuthPrompt, _ answer: HTTPAuthPrompt.Answer) {
        if state.httpAuthPrompt === prompt { state.httpAuthPrompt = nil }
        prompt.resolve(answer)
    }

    /// Takes the sheet (or a lookup about to show one) down and cancels its challenge: the tab closed, or the person
    /// went somewhere else.
    func abandonHTTPAuth() {
        if let lookup = httpAuthLookup {
            httpAuthLookup = nil
            lookup.waiting.forEach { $0(.abandon) }
        }
        guard let prompt = state.httpAuthPrompt else { return }
        state.httpAuthPrompt = nil
        prompt.resolve(.abandon)
    }

    /// A page or frame response arrived for the site a "Remember in Passwords" login was typed for. Saved only when it
    /// is the answer to the challenged address (or where that load was redirected) and below 400, within
    /// `HTTPLoginSave.lifetime`; any 400 or more from the site drops it (a wrong password is never kept).
    func noteResponseForHTTPLogin(_ response: URLResponse, isForMainFrame: Bool) {
        // The load got its answer: a later challenge for the same address (a page's fetch of it) is a background
        // request, not this load.
        defer {
            if let url = Self.challengeComparable(response.url) { recentLoads.removeAll { $0.url == url } }
        }
        guard let pending = pendingHTTPLoginSave else { return }
        if pending.isExpired {
            pendingHTTPLoginSave = nil
            return
        }
        guard let http = response as? HTTPURLResponse, PasswordPolicy.origin(of: http.url) == pending.origin else { return }
        // Only a page the site served means it took the login (a 401, 403 or server error doesn't).
        guard http.statusCode < 400 else {
            pendingHTTPLoginSave = nil
            return
        }
        // Another address of the site: the challenged load's answer is still to come. Only the challenged address, or
        // (a main-frame load) the main frame's answer at the end of that load's own redirects, confirms it.
        guard let url = Self.challengeComparable(http.url) else { return }
        let redirectOfChallenged = pending.isMainFrameLoad && isForMainFrame
            && mainFrameLoadChain.contains(pending.url) && mainFrameLoadChain.last == url
        guard url == pending.url || redirectOfChallenged else { return }
        pendingHTTPLoginSave = nil
        passwordManager?.rememberHTTPLogin(origin: pending.origin, username: pending.username, password: pending.password,
                                           profileID: profile.id)
    }

    /// Forgets a waiting login after `HTTPLoginSave.lifetime` if the site never answered (the password doesn't stay in
    /// memory).
    private func expireHTTPLoginSave(_ save: HTTPLoginSave) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(HTTPLoginSave.lifetime))
            guard let self, let pending = self.pendingHTTPLoginSave, pending.createdAt == save.createdAt,
                  pending.key == save.key else { return }
            self.pendingHTTPLoginSave = nil
        }
    }
}
