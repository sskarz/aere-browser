//
//  SearchEngine.swift
//  Aere Browser
//
//  The search engines Aere knows.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

/// The search engines a user can choose during onboarding or in Settings.
nonisolated enum SearchEngine: String, CaseIterable, Codable, Sendable, Identifiable {
    case google, duckDuckGo, bing, kagi, ecosia, brave

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .bing: "Bing"
        case .kagi: "Kagi"
        case .ecosia: "Ecosia"
        case .brave: "Brave Search"
        }
    }

    /// The search URL with `%s` where the (encoded) query goes.
    var template: String {
        switch self {
        case .google: "https://www.google.com/search?q=%s"
        case .duckDuckGo: "https://duckduckgo.com/?q=%s"
        case .bing: "https://www.bing.com/search?q=%s"
        case .kagi: "https://kagi.com/search?q=%s"
        case .ecosia: "https://www.ecosia.org/search?q=%s"
        case .brave: "https://search.brave.com/search?q=%s"
        }
    }

    /// The engine a search URL or host belongs to (used when importing another browser's default engine).
    static func matching(host: String?) -> SearchEngine? {
        guard let host = host?.lowercased() else { return nil }
        if host.hasSuffix("duckduckgo.com") { return .duckDuckGo }
        if host == "search.brave.com" { return .brave }
        if host.hasSuffix("bing.com") { return .bing }
        if host.hasSuffix("kagi.com") { return .kagi }
        if host.hasSuffix("ecosia.org") { return .ecosia }
        if host.hasSuffix("google.com") || host.contains("google.") { return .google }
        return nil
    }
}
