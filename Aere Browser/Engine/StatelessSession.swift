//
//  StatelessSession.swift
//  Aere Browser
//
//  How Aere itself asks a server for something.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

extension URLSessionConfiguration {
    /// An ephemeral configuration that keeps and sends nothing of the user's: no cookies (accepted, sent or stored),
    /// no credential store, no cache. The browser's own fetches (previews, feeds, favicons, lists…) start from this.
    nonisolated static func statelessEphemeral() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return configuration
    }
}
