//
//  PhoneAppLook.swift
//  AereBrowserKit
//
//  (iPhone browser) System, Light or Dark, for the app and for the websites in it, also those made in only one of the two. The Mac's rules
//  (`PageLook`), painted by `PhoneLookScript`. docs/features/page-look.md, "On the iPhone".
//

import Foundation

public nonisolated enum AppLook: String, CaseIterable, Sendable {
    case system, light, dark

    public var name: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// What is made on this phone or beside it: whoever makes a page wants to see its own colors.
    static func isLocal(_ url: URL?) -> Bool {
        guard let host = url?.host()?.lowercased() else { return false }
        return host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host == "0.0.0.0" || host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) == "::1"
    }
}

/// How one page is shown.
public nonisolated struct SiteLook: Equatable, Sendable {
    /// What the person chose for this site. Nil: as the app.
    public let answer: Bool?
    /// It gets the look, whatever its makers drew. False: it is as they made it.
    public let isTurned: Bool

    public init(answer: Bool? = nil, isTurned: Bool = false) { (self.answer, self.isTurned) = (answer, isTurned) }

    init(_ url: URL?, answer: Bool?, matches: Bool) {
        let isSite = PhoneSites.site(of: url) != nil
        self.answer = isSite ? answer : nil
        isTurned = isSite && (answer != nil || matches && !AppLook.isLocal(url))
    }

    /// The person's own choice wins, also over a page that asks to stay as it is ("only light").
    public var isChosen: Bool { answer != nil }

    /// Whether a page's script does the same for both.
    public func isLike(_ other: SiteLook) -> Bool { isTurned == other.isTurned && isChosen == other.isChosen }

    /// What is chosen for the site. System: nothing, so it is as the app is, also when that changes.
    public var choice: AppLook { answer.map { $0 ? .dark : .light } ?? .system }

    /// `app`: whether the app is dark now.
    public func isDark(app: Bool) -> Bool { answer ?? (isTurned && app) }
}
