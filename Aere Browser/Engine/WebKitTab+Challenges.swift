//
//  WebKitTab+Challenges.swift
//  Aere Browser
//
//  (Pages 2026-12-13) The navigation delegate's authentication-challenge callback:
//  • Server trust: the HTTPS-First tests' own certificate (XCTest host only, `HTTPSUpgradeTestTrust.swift`), then a
//    certificate the user chose to visit anyway (`CertificateExceptions`, never in an agent-controlled tab), else
//    WebKit's default handling (a bad certificate fails the load and the tab shows the certificate card).
//  • HTTP Basic / Digest / NTLM (not proxies): the sign-in sheet (`HTTPAuthPrompt`).
//  • Everything else (client certificates, Negotiate, proxies): WebKit's default handling, as before.
//

import Foundation
import WebKit

extension WebKitTab {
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
        if challenge.previousFailureCount > 0, pendingHTTPLoginSave?.key == key { pendingHTTPLoginSave = nil }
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
            let canRemember = passwords?.canRememberHTTPLogin(origin: origin, in: self) ?? false
            let prompt = HTTPAuthPrompt(origin: origin, displayHost: displayHost, isSecure: isSecure, failedBefore: failedBefore,
                                        username: saved?.username ?? typedBefore ?? "", password: saved?.password ?? "",
                                        canRemember: canRemember, rememberByDefault: canRemember && saved != nil,
                                        spaceKey: key) { [weak self] reply in
                if let self, case .logIn(let username, let password, let remember) = reply {
                    self.lastHTTPAuthUsername[key] = username
                    self.pendingHTTPLoginSave = remember && canRemember ? (key, origin, username, password) : nil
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

    /// A response arrived for the site a "Remember in Passwords" login was typed for: anything but another 401 means
    /// the site took it, so it is saved now (never before: a wrong password is never kept).
    func noteResponseForHTTPLogin(_ response: URLResponse) {
        guard let pending = pendingHTTPLoginSave, let http = response as? HTTPURLResponse,
              PasswordPolicy.origin(of: http.url) == pending.origin else { return }
        pendingHTTPLoginSave = nil
        // Only a page the site served means it took the login (a 401, 403 or server error doesn't).
        guard http.statusCode < 400 else { return }
        passwordManager?.rememberHTTPLogin(origin: pending.origin, username: pending.username, password: pending.password,
                                           profileID: profile.id)
    }
}
