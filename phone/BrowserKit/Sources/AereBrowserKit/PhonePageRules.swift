//
//  PhonePageRules.swift
//  AereBrowserKit
//
//  (iPhone browser) What a page may do, and what is said when it can't be shown. No WebKit in here, so it is tested anywhere.
//

import Foundation

public nonisolated enum PhonePageRules {
    public nonisolated enum Answer: Equatable, Sendable {
        case load
        /// Another app opens it, and only once the person said so: `mailto:`, `tel:`, a shop's own app.
        case ask(URL)
        case refuse
    }

    private static let web: Set<String> = ["http", "https", "about", "blob", "data"]
    /// Nothing a page has a use for: the phone's own files, and addresses that only mean something to WebKit.
    private static let never: Set<String> = ["file", "javascript", "webkit-extension", "x-web-search"]

    /// `isTouched`: it came from the person's own press. A page can't call up other apps by itself, and neither can a frame in it.
    public static func answer(for url: URL?, isTouched: Bool) -> Answer {
        // `window.open('')`: a window the page writes into itself, as many receipts are printed.
        if let url, url.absoluteString.isEmpty { return .load }
        guard let url, let scheme = url.scheme?.lowercased(), !never.contains(scheme) else { return .refuse }
        if web.contains(scheme) { return .load }
        return isTouched ? .ask(url) : .refuse
    }

    /// What another app or device may have Aere open: a web page, and nothing else.
    public static func isFromOutside(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host()?.isEmpty == false }

    /// Only another place on the page that is there (`#section`): nothing is loaded for it.
    public static func isWithinPage(to url: URL?, from page: URL?) -> Bool {
        guard let url, let page, url.fragment() != nil else { return false }
        func bare(_ url: URL) -> Substring { url.absoluteString.prefix { $0 != "#" } }
        return bare(url) == bare(page)
    }

    /// "Open Mail?": who would take it, as far as that is known.
    public static func question(for url: URL, from page: URL?) -> (title: String, detail: String) {
        let site = page.map { URLDisplay.host(of: $0) } ?? "This page"
        let app = switch url.scheme?.lowercased() {
        case "mailto": "Mail"
        case "tel", "telprompt": "Phone"
        case "sms", "imessage": "Messages"
        case "facetime", "facetime-audio": "FaceTime"
        case "itms-apps", "itms-appss", "itms": "the App Store"
        case "maps": "Maps"
        default: "another app"
        }
        // Only the number or address behind the colon: whatever else a page writes there would read like Aere's own words.
        let behind = url.absoluteString.drop { $0 != ":" }.dropFirst().prefix { $0 != "?" }.removingPercentEncoding ?? ""
        let who = switch url.scheme?.lowercased() {
        case "mailto": PageText.singleLine(String(behind.prefix { !$0.isWhitespace }), limit: 60)
        case "tel", "sms": PageText.singleLine(String(behind.prefix { $0.isASCII && $0.isNumber || "+-.()*# ".contains($0) }), limit: 60)
        default: ""
        }
        let does = app == "Phone" ? "call" : "write to"
        return ("Open \(app)?", who.isEmpty ? "\(site) wants to leave Aere." : "\(site) wants to \(does) \(who).")
    }

    // MARK: Signing in the old way

    /// A site asks for a name and password in a box (a 401 with `WWW-Authenticate`), as routers and office pages do.
    public nonisolated struct Login: Equatable, Sendable {
        /// Never what the server says about itself: it could say it is another site.
        public let title: String
        public let detail: String
    }

    /// Nil: not the site that is open or on its way. A picture from elsewhere can't ask for a password over this page.
    public static func login(scheme: String?, host: String, port: Int, page: URL?, hasFailed: Bool) -> Login? {
        func usual(_ scheme: String?) -> Int { scheme == "http" ? 80 : 443 }
        guard let scheme = scheme?.lowercased(), ["http", "https"].contains(scheme), let page, page.scheme?.lowercased() == scheme,
              let there = page.host()?.lowercased(), !there.isEmpty, there.trimmingCharacters(in: ["[", "]"]) == host.lowercased().trimmingCharacters(in: ["[", "]"]),
              (page.port ?? usual(scheme)) == (port == 0 ? usual(scheme) : port) else { return nil }
        let site = shownHost(page) + (page.port.map { $0 == usual(scheme) ? "" : ":\($0)" } ?? "")
        // (The warning is in the title: iOS draws the rest in a grey that is easy to miss.)
        return Login(title: scheme == "http" ? "Log in to \(site)? Others on the way can read what you type." : "Log in to \(site)",
                     detail: hasFailed ? "That didn\u{2019}t work. Check both and try again." : "")
    }

    /// As the bar at the bottom shows it.
    public static func shownHost(_ url: URL?) -> String { url.map { URLDisplay.host(of: $0) } ?? "" }
    /// The letter a site is known by: W for en.wikipedia.org.
    public static func letter(for url: URL?, title: String = "") -> String {
        let labels = shownHost(url).split(separator: ".").map(String.init)
        let site = labels.suffix(URLDisplay.registrableLabelCount(labels)).first ?? title
        return (site + title).first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "\u{2022}"
    }
    /// The marks of tabs that stand side by side without their names. Two that share a letter get two: "Gm" and "Gi".
    public static func marks(for tabs: [(url: URL?, title: String)]) -> [String] {
        let letters = tabs.map { letter(for: $0.url, title: $0.title) }
        return zip(tabs, letters).map { tab, letter in
            guard letters.filter({ $0 == letter }).count > 1 else { return letter }
            let start = String(title(tab.title).filter { $0.isLetter || $0.isNumber }.prefix(2))
            return start.isEmpty ? letter : start.prefix(1).uppercased() + start.dropFirst().lowercased()
        }
    }
    /// Whether white reads better on a page of this color than black: what WCAG calls contrast, 0 to 1 a channel.
    public static func isDark(red: Double, green: Double, blue: Double) -> Bool {
        func light(_ channel: Double) -> Double { channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4) }
        let all: Double = 0.2126 * light(red) + 0.7152 * light(green) + 0.0722 * light(blue)
        return all < 0.179
    }
    /// (WebKit writes an address with a slash at its end that was kept without one.)
    public static func isSamePage(_ one: URL?, _ other: URL?) -> Bool {
        func plain(_ url: URL?) -> String {
            let text = (url?.absoluteString ?? "").prefix { $0 != "#" }
            return String(text.hasSuffix("/") ? text.dropLast() : text)
        }
        return plain(one) == plain(other)
    }
    /// Something can be chosen for it: not a blank page.
    public static func isSite(_ url: URL?) -> Bool { PhoneSites.site(of: url) != nil }
    /// "www.example.com" is within "example.com".
    public static func isHost(_ host: String?, within site: String) -> Bool {
        guard let host = host?.lowercased(), !site.isEmpty else { return false }
        return host == site.lowercased() || host.hasSuffix("." + site.lowercased())
    }
    public static func isPlain(_ url: URL?) -> Bool { url?.scheme?.lowercased() == "http" }
    public static func title(_ text: String?) -> String { PageText.singleLine(text ?? "") }
    public static func dialog(_ text: String) -> String { PageText.dialogMessage(text) }

    /// Which way most of a text's letters run. (Not the first one's: an Arabic headline can begin with a name in Latin letters.)
    public static func isRightToLeft(_ text: String) -> Bool {
        var right = 0, left = 0
        for letter in text.unicodeScalars.prefix(2000) where letter.properties.isAlphabetic {
            switch letter.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: right += 1
            default: left += 1
            }
        }
        return right > left
    }

    public nonisolated struct Problem: Equatable, Sendable {
        public let title: String
        public let detail: String
        /// Asking again could help.
        public var canRetry = true
        /// It is loaded by itself once there is a connection again.
        public var waitsForInternet = false

        public static let keepsStopping = Problem(title: "This page keeps stopping", detail: "It may need more memory than this iPhone has free.")
    }

    /// What was typed named no "https://", and that way there is nobody: plain http is tried once. Not after a certificate that is wrong.
    public static func plainAddress(for url: URL, code: Int) -> URL? {
        let isNobody = [NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorSecureConnectionFailed, NSURLErrorNetworkConnectionLost].contains(code)
        guard isNobody, url.scheme?.lowercased() == "https", url.port == nil, wasTypedWithoutScheme(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "http"
        return parts.url
    }

    /// The address somebody typed, with the site's name as WebKit writes it: "NeverSSL.com" is found again when it doesn't answer.
    static func typed(_ text: String) -> URL? {
        guard let url = AddressResolver.url(from: text) else { return nil }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host, host != host.lowercased() else { return url }
        parts.host = host.lowercased()
        guard let lower = parts.url else { return url }
        if SchemelessAddresses.contains(url) { SchemelessAddresses.note(lower) }
        return lower
    }

    private static func wasTypedWithoutScheme(_ url: URL) -> Bool {
        if SchemelessAddresses.contains(url) { return true }
        // WebKit puts a slash behind a bare name.
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.path == "/" else { return false }
        parts.path = ""
        return parts.url.map(SchemelessAddresses.contains) ?? false
    }

    /// A press on a link to another site is loaded by Aere itself: left to iOS, it could open that site's app without a question.
    public static func isLeft(to url: URL?, from page: URL?) -> Bool {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return url.host()?.lowercased() != page?.host()?.lowercased()
    }

    /// `code`: of `NSURLErrorDomain`. Nil: nothing to say, the person or the page went on.
    public static func problem(code: Int, host: String) -> Problem? {
        let host = host.isEmpty ? "This page" : host
        switch code {
        case NSURLErrorCancelled, 102, 204: return nil  // (102, 204: WebKit's own for "turned into something else")
        case NSURLErrorNotConnectedToInternet, NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed:
            return Problem(title: "You\u{2019}re offline", detail: "Aere loads this page when you\u{2019}re back online.", waitsForInternet: true)
        case NSURLErrorNetworkConnectionLost: return Problem(title: "The connection was lost", detail: "\(host) stopped answering in the middle.")
        case NSURLErrorTimedOut: return Problem(title: "\(host) takes too long", detail: "It may be busy, or your connection is slow.")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return Problem(title: "There is no \(host)", detail: "Look at the address again: a letter may be wrong.")
        case NSURLErrorCannotConnectToHost: return Problem(title: "\(host) doesn\u{2019}t answer", detail: "The site may be down for a while.")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired:
            return Problem(title: "\(host) can\u{2019}t prove who it is", detail: "Someone could be listening in, so Aere didn\u{2019}t open it.")
        case NSURLErrorAppTransportSecurityRequiresSecureConnection: return Problem(title: "\(host) isn\u{2019}t private", detail: "It has no encrypted address, so Aere didn\u{2019}t open it.", canRetry: false)
        case NSURLErrorHTTPTooManyRedirects: return Problem(title: "\(host) goes round in circles", detail: "It keeps sending you on. Deleting its cookies can help.")
        case NSURLErrorUnsupportedURL, NSURLErrorBadURL: return Problem(title: "Aere can\u{2019}t open this address", detail: "It isn\u{2019}t a web page.", canRetry: false)
        default: return Problem(title: "\(host) didn\u{2019}t open", detail: "Something went wrong on the way.")
        }
    }
}
