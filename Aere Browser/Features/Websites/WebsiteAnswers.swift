//
//  WebsiteAnswers.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) What one profile remembers about websites, as one list: Settings ▸
//  Websites shows it, and the site card's rows remove through it. Nothing is stored here. It reads and writes the stores that
//  hold the answers already:
//
//    Workspace            notifications, camera, microphone, location, zoom, "Block ads and trackers" off  (scheme://host[:port])
//    PrivacySiteSettings  auto-play, dark look, HTTPS, links, cookie banners                              (https://host[:port])
//    PopupSiteSettings    pop-ups                                                                         (https://host[:port])
//    AereSettings         the developer bar                                                               (scheme://host[:port])
//    the engine           which sites keep cookies and other data                                         (the site's name)
//

import AppKit
import Foundation

/// One remembered answer.
nonisolated struct WebsiteAnswer: Equatable, Identifiable {
    enum Kind: String, CaseIterable {
        case notifications, camera, microphone, location, popups, autoplay, blocking, httpsUpgrade, linkCleaning, cookieBanners,
             forceDark, zoom, developerBar

        var label: String {
            switch self {
            case .notifications: "Notifications"
            case .camera: "Camera"
            case .microphone: "Microphone"
            case .location: "Location"
            case .popups: "Pop-up Windows"
            case .autoplay: "Auto-Play"
            case .blocking: "Block ads and trackers"
            case .httpsUpgrade: "Upgrade to HTTPS"
            case .linkCleaning: "Remove tracking from links"
            case .cookieBanners: "Reject cookie banners"
            case .forceDark: "Dark appearance"
            case .zoom: "Zoom"
            case .developerBar: "Developer bar"
            }
        }

        var permission: SitePermission? { SitePermission(rawValue: rawValue) }

        var column: PrivacySiteColumn? {
            switch self {
            case .autoplay: .autoplay
            case .httpsUpgrade: .httpsUpgrade
            case .linkCleaning: .linkCleaning
            case .cookieBanners: .cookieBanners
            case .forceDark: .forceDark
            default: nil
            }
        }

        /// What can be chosen, in menu order. `value` nil is how a site without an answer is treated: choosing it removes the
        /// answer.
        var choices: [(value: String?, title: String)] { Self.choiceTable[self] ?? makeChoices }

        /// (Perf, n6) Every kind's `choices`, made once: each answer's `title` reads them, for every website's summary on
        /// every keystroke in Settings ▸ Websites & Extensions ▸ All websites' search field (zoom's thirteen were formatted each time).
        private static let choiceTable: [Kind: [(value: String?, title: String)]] =
            Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.makeChoices) })

        /// (Perf, n6) Where the kind is in `allCases` (the order a website's answers are listed in).
        static let rank: [Kind: Int] = Dictionary(uniqueKeysWithValues: allCases.enumerated().map { ($1, $0) })

        private var makeChoices: [(value: String?, title: String)] {
            switch self {
            case .notifications, .camera, .microphone, .location: [(nil, "Ask"), ("on", "Allow"), ("off", "Block")]
            case .popups: [(nil, "Block and Notify"), ("off", "Block"), ("on", "Allow")]
            case .autoplay: AutoplayPolicy.allCases.map { ($0.rawValue, $0.label) }
            case .blocking: [(nil, "On"), ("off", "Off")]
            case .httpsUpgrade, .linkCleaning, .cookieBanners, .forceDark, .developerBar: [("on", "On"), ("off", "Off")]
            case .zoom: Workspace.zoomSteps.map { $0 == 1 ? (nil, "100 %") : (String($0), WebsiteAnswer.percent($0)) }
            }
        }
    }

    let kind: Kind
    /// As its store names it.
    let origin: String
    /// "on", "off", an `AutoplayPolicy`, or the zoom.
    let value: String
    /// When a notifications answer was given ("Clear Browsing Data" for a range goes by it).
    var decidedAt: Date? = nil

    var id: String { "\(kind.rawValue) \(origin)" }
    /// "Allow", "Off", "125 %".
    var title: String { kind.choices.first { $0.value == value }?.title ?? (kind == .zoom ? Self.percent(Double(value) ?? 1) : value) }
    /// For comparing. One stored in letters ("bücher.de") is percent-encoded here: a message says `shownHost`.
    var host: String { PasswordPolicy.host(ofOrigin: origin) ?? origin }
    /// As the address pill writes it, with a port: "example.com:8443", "xn--bcher-kva.de".
    var shownHost: String { PasswordPolicy.displayHost(ofOrigin: origin) }
    /// The site it is listed under, the one Forget This Site forgets.
    var site: String { Workspace.site(ofHost: host) }

    static func percent(_ zoom: Double) -> String { "\(Int((zoom * 100).rounded())) %" }
}

/// A website with everything remembered for it.
nonisolated struct WebsiteEntry: Equatable {
    let site: String
    var answers: [WebsiteAnswer] = []
    /// It keeps cookies or other data on this Mac.
    var hasData = false

    /// "Camera: Allow · Zoom: 125 % · Cookies and data"
    var summary: String {
        var parts: [String] = []
        for answer in answers {
            let part = "\(answer.kind.label): \(answer.title)"
            if !parts.contains(part) { parts.append(part) }
        }
        return (parts + (hasData ? ["Cookies and data"] : [])).joined(separator: " · ")
    }

    func matches(_ query: String) -> Bool {
        // (Perf, n6) The summary and each host (a URL parse) at most once per call, not once per word, and only when
        // the word is looked for in them.
        var summary: String?
        var hosts: [String] = []
        return query.split(separator: " ").allSatisfy { word in
            if site.localizedCaseInsensitiveContains(word) { return true }
            if summary == nil { summary = self.summary }
            if summary!.localizedCaseInsensitiveContains(word) { return true }
            for (index, answer) in answers.enumerated() {
                if index == hosts.count { hosts.append(answer.host) }
                if hosts[index].localizedCaseInsensitiveContains(word) { return true }
            }
            return false
        }
    }

    /// Sites with an answer first, then those that only keep data; by name.
    static func list(answers: [WebsiteAnswer], dataSites: [String]) -> [WebsiteEntry] {
        var entries: [String: WebsiteEntry] = [:]
        for answer in answers { entries[answer.site, default: WebsiteEntry(site: answer.site)].answers.append(answer) }
        for name in dataSites {
            let site = Workspace.site(ofHost: name)
            guard !site.isEmpty else { continue }
            entries[site, default: WebsiteEntry(site: site)].hasData = true
        }
        let rank = WebsiteAnswer.Kind.rank
        for site in entries.keys {
            entries[site]?.answers.sort { (rank[$0.kind]!, $0.origin) < (rank[$1.kind]!, $1.origin) }
        }
        return entries.values.sorted {
            $0.answers.isEmpty == $1.answers.isEmpty ? $0.site < $1.site : !$0.answers.isEmpty
        }
    }
}

/// The answers of one profile.
@MainActor
struct WebsiteAnswers {
    let workspace: Workspace
    let profile: TabProfile

    var all: [WebsiteAnswer] {
        var found: [WebsiteAnswer] = []
        for record in workspace.allSiteSettings(profileID: profile.id) {
            for (permission, allowed) in record.permissions {
                guard let kind = WebsiteAnswer.Kind(rawValue: permission.rawValue) else { continue }
                found.append(.init(kind: kind, origin: record.origin, value: allowed ? "on" : "off",
                                   decidedAt: permission == .notifications ? record.notificationsDecidedAt : nil))
            }
            if let zoom = record.zoom, abs(zoom - 1) > 0.001 { found.append(.init(kind: .zoom, origin: record.origin, value: String(zoom))) }
            if record.contentBlockingDisabled { found.append(.init(kind: .blocking, origin: record.origin, value: "off")) }
        }
        for kind in WebsiteAnswer.Kind.allCases {
            guard let column = kind.column else { continue }
            for (site, value) in PrivacySiteSettings.current?.sites(with: column, profileID: profile.id) ?? [:] {
                guard let text = value.text ?? value.flag.map({ $0 ? "on" : "off" }) else { continue }
                found.append(.init(kind: kind, origin: site, value: text))
            }
        }
        for (site, answer) in PopupSiteSettings.current.sites(profileID: profile.id) {
            answer.stored.map { found.append(.init(kind: .popups, origin: site, value: $0 ? "on" : "off")) }
        }
        if !profile.isIncognito {
            for (origin, isOn) in AereSettings.shared.devModeAnswers(profileID: profile.id) {
                found.append(.init(kind: .developerBar, origin: origin, value: isOn ? "on" : "off"))
            }
        }
        return found
    }

    func answer(_ kind: WebsiteAnswer.Kind, origin: String) -> WebsiteAnswer? {
        all.first { $0.kind == kind && $0.origin == origin }
    }

    /// Stores an answer; nil removes it.
    func set(_ value: String?, for kind: WebsiteAnswer.Kind, origin: String) {
        let flag = value.map { $0 == "on" }
        if let permission = kind.permission {
            workspace.setPermissionDecision(flag, for: permission, origin: origin, profileID: profile.id)
        } else if let column = kind.column {
            let stored = value.map { kind == .autoplay ? PrivacySiteValue.text($0) : .flag($0 == "on") }
            PrivacySiteSettings.current?.set(stored, column, profileID: profile.id, site: origin, isIncognito: profile.isIncognito)
        } else {
            switch kind {
            case .popups:
                PopupSiteSettings.current.set(.init(stored: flag), profileID: profile.id, site: origin, isIncognito: profile.isIncognito)
            case .zoom:
                URL(string: origin).map { workspace.setPageZoom(value.flatMap(Double.init) ?? 1, for: $0, profileID: profile.id) }
            case .blocking: workspace.setContentBlocking(value == nil, origin: origin, profileID: profile.id)
            default: AereSettings.shared.setDevModeAnswer(flag, profileID: profile.id, origin: origin)
            }
        }
    }

    /// An answer taken away, and when: what is cleared after that stays cleared.
    struct Removed {
        let answer: WebsiteAnswer
        fileprivate let mark: Int
    }

    func remove(_ answer: WebsiteAnswer) -> Removed {
        set(nil, for: answer.kind, origin: answer.origin)
        return Removed(answer: answer, mark: workspace.cleared.mark)
    }

    /// Why an Undo brought nothing back.
    enum Refusal: Equatable {
        case answeredSince, clearedSince

        func message(_ host: String) -> String {
            switch self {
            case .answeredSince: "\(host) has another answer by now, so that one stays"
            case .clearedSince: "\(host) was forgotten since, so this stays removed"
            }
        }
    }

    /// Undo of a removal; nil: it is back. An answer given since stays, and clearing beats Undo.
    func putBack(_ removed: Removed) -> Refusal? {
        let answer = removed.answer
        guard workspace.profile(profile.id) != nil, !workspace.cleared.hasForgotten(host: answer.host, profileID: profile.id, after: removed.mark),
              answer.kind != .notifications
                || !workspace.cleared.hasClearedNotifications(decided: answer.decidedAt, profileID: profile.id, after: removed.mark)
        else { return .clearedSince }
        guard self.answer(answer.kind, origin: answer.origin) == nil else { return .answeredSince }
        set(answer.value, for: answer.kind, origin: answer.origin)
        if let date = answer.decidedAt { workspace.setNotificationsDecidedAt(date, origin: answer.origin, profileID: profile.id) }
        return nil
    }

    /// The location was allowed, and an open page was given it: it keeps it until it is reloaded.
    func lastsUntilReload(_ answer: WebsiteAnswer) -> Bool {
        answer.kind == .location && answer.value == "on" && workspace.engine.pageUses(.location, origin: answer.origin, profileID: profile.id)
    }

    /// Removes the answer at once, with Undo in `window`. `refresh` lists the answers again, now and after Undo.
    func removeWithUndo(_ answer: WebsiteAnswer, in window: NSWindow?, refresh: @escaping () -> Void) {
        let lasts = lastsUntilReload(answer), host = answer.shownHost, removed = remove(answer)
        refresh()
        var refusal = Refusal.answeredSince
        ItemUndoToast.show("Removed “\(answer.kind.label): \(answer.title)” for \(host)" + (lasts ? ". Reload its page to stop it now" : ""),
                           in: window, failure: refusal.message(host)) {
            defer { refresh() }
            guard let reason = putBack(removed) else { return true }
            refusal = reason
            return false
        }
    }

    /// Forget This Site: every answer of `site` and its subdomains.
    func forget(site: String) {
        for answer in all where SiteIdentity.host(answer.host, isWithin: site) {
            set(nil, for: answer.kind, origin: answer.origin)
        }
    }

    /// The question before Forget This Site, on the site card and in Settings.
    static func forgetQuestion(_ site: String) -> String {
        "Forget \(site)? Its history, cookies and website data go from this profile, so you'll be signed out. "
            + "Every choice for it goes too, like notifications, camera, pop-ups, zoom, ad blocking and what agents may do there. "
            + "Saved passwords and downloaded files stay."
    }
}
