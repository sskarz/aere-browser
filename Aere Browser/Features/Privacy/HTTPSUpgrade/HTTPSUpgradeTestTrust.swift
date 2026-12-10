//
//  HTTPSUpgradeTestTrust.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) The navigation delegate's authentication-challenge callback, so the HTTPS-First tests can
//  serve a real https page from a loopback TLS fixture with a self-signed certificate made at test time.
//
//  Outside the XCTest host it does exactly what WebKit does when a delegate doesn't implement it (default handling
//  for every challenge: server trust, HTTP auth, client certificates). Under the XCTest host a server-trust challenge
//  is accepted only for a loopback host whose leaf certificate is byte for byte the one a test registered.
//

import Foundation
import Security
import WebKit

extension HTTPSUpgradePolicy {
    /// DER of the one certificate tests may trust (nil = none).
    private(set) static var testTrustedCertificate: Data?

    static func setTestTrustedCertificate(_ der: Data?) {
        guard AereLaunchOptions.current.isXCTestHost else { return }
        testTrustedCertificate = der
    }

    /// A credential for the test fixture's certificate, or nil (default handling).
    static func testCredential(for challenge: URLAuthenticationChallenge) -> URLCredential? {
        guard AereLaunchOptions.current.isXCTestHost, let trusted = testTrustedCertificate,
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              ["127.0.0.1", "localhost", "::1"].contains(challenge.protectionSpace.host.lowercased()),
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              SecCertificateCopyData(leaf) as Data == trusted else { return nil }
        return URLCredential(trust: trust)
    }
}

extension WebKitTab {
    @objc(webView:didReceiveAuthenticationChallenge:completionHandler:)
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let credential = HTTPSUpgradePolicy.testCredential(for: challenge) {
            completionHandler(.useCredential, credential)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
