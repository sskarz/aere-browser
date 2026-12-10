//
//  NotificationManager.swift
//  Aere Browser
//
//  (M12e) Website notifications, native side. Every message from the page-world shim (`NotificationPageScript`) is
//  untrusted: a page can replace the shim or post to the handler itself. So:
//  • the origin is WebKit's (`WKScriptMessage.frameInfo.securityOrigin`), main frame only, never the message's;
//  • the origin must be https, or http on 127.0.0.1 / ::1 / localhost (`NotificationPolicy.isSecure`);
//  • the permission is per profile and origin, in the Workspace's site settings (schema v12 `notifications`);
//  • a request needs a real mouse or key press on the tab's web view in the last 5 s (`AereWebView`), one prompt
//    per tab at a time, and never shows a prompt after Don't Allow;
//  • payloads are type-checked and bounded (title ≤ 256, body ≤ 2048, tag ≤ 128 UTF-16 units; ≤ 16 keys), at most
//    20 notifications per origin per minute, at most 200 messages per tab per second; anything else is ignored;
//  • incognito: every request is denied, nothing is stored, nothing is shown.
//  Permission changes and clicks reach open pages through the shim's held "sync" message.
//

import AppKit
import Foundation
import WebKit

/// What `Notification.permission` says.
nonisolated enum NotificationPermission: String, Sendable {
    case `default`, granted, denied
}

/// (M12e) The rules, as pure functions (tests call them directly).
nonisolated enum NotificationPolicy {
    /// Lengths in UTF-16 code units (JavaScript's `String.length`). The shim cuts longer titles and bodies with
    /// "…" before sending; native code refuses anything longer.
    static let maxTitleLength = 256
    static let maxBodyLength = 2_048
    static let maxTagLength = 128
    static let maxLangLength = 35
    static let maxKeys = 16
    static let maxDocumentTokenLength = 64
    /// Notifications per profile and origin in `rateWindow` seconds.
    static let maxPerWindow = 20
    static let rateWindow: TimeInterval = 60
    /// Messages per tab per second (a flood is dropped unanswered).
    static let maxMessagesPerSecond = 200
    /// A permission request needs a mouse or key press on the page this recently (seconds).
    static let activationWindow: TimeInterval = 5
    /// `requestPermission()` calls waiting on the one prompt of a tab.
    static let maxWaitingRequests = 8
    /// Click / close events kept for a tab whose page (of their origin) isn't listening.
    static let maxQueuedEvents = 32

    /// https, or http on the loopback hosts (`PasswordPolicy.loopbackHosts`). Everything else (http elsewhere,
    /// file:, data:, about:, blob:) can't use notifications.
    static func isSecure(origin: String) -> Bool { PasswordPolicy.allowsPasswords(origin: origin) }

    static func isSecure(url: URL?) -> Bool { PasswordPolicy.origin(of: url).map(isSecure(origin:)) ?? false }

    /// A notification as a page asked for it, already checked and cleaned.
    struct ShowRequest: Equatable, Sendable {
        var title: String
        var body: String
        var tag: String?
        var silent: Bool
    }

    enum Message: Equatable, Sendable {
        /// The page listens for changes; `known` is the permission it has.
        case sync(document: String, known: NotificationPermission)
        case request
        case show(ShowRequest)
        case close(id: UUID)
    }

    /// The message, or nil when it is malformed (wrong types, too long, unknown keys or kinds).
    static func parse(_ body: Any?) -> Message? {
        guard let body = body as? [String: Any], body.count <= maxKeys, let kind = body["t"] as? String else { return nil }
        switch kind {
        case "sync":
            guard let document = body["d"] as? String, !document.isEmpty, document.utf16.count <= maxDocumentTokenLength,
                  document.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }),
                  let raw = body["p"] as? String, let known = NotificationPermission(rawValue: raw) else { return nil }
            return .sync(document: document, known: known)
        case "request":
            return .request
        case "close":
            guard let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
            return .close(id: id)
        case "show":
            let allowed: Set<String> = ["t", "title", "body", "tag", "silent", "dir", "lang", "requireInteraction"]
            guard Set(body.keys).isSubset(of: allowed), let title = body["title"] as? String,
                  title.utf16.count <= maxTitleLength,
                  let text = optionalString(body["body"], max: maxBodyLength),
                  let tag = optionalString(body["tag"], max: maxTagLength),
                  let lang = optionalString(body["lang"], max: maxLangLength),
                  let dir = optionalString(body["dir"], max: 4), ["", "auto", "ltr", "rtl"].contains(dir),
                  let silent = optionalBool(body["silent"]), optionalBool(body["requireInteraction"]) != nil else {
                return nil
            }
            _ = lang
            return .show(ShowRequest(title: PageText.singleLine(title, limit: maxTitleLength),
                                     body: cleanBody(text),
                                     tag: tag.isEmpty ? nil : tag, silent: silent))
        default:
            return nil
        }
    }

    /// Bidirectional overrides / isolates / marks: they can make a body read as something else.
    private static let bidiControls: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                                     0x2066, 0x2067, 0x2068, 0x2069, 0x061C]

    /// A body as shown: line breaks kept, other control characters and bidi controls dropped, trimmed.
    static func cleanBody(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !bidiControls.contains(scalar.value) {
            if scalar.properties.generalCategory == .control, scalar != "\n" { continue }
            scalars.append(scalar)
        }
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "" when absent; nil when it isn't a string or is too long.
    private static func optionalString(_ value: Any?, max: Int) -> String? {
        guard let value, !(value is NSNull) else { return "" }
        guard let text = value as? String, text.utf16.count <= max else { return nil }
        return text
    }

    /// False when absent; nil when it isn't a JavaScript boolean.
    private static func optionalBool(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull) else { return false }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

@MainActor
final class NotificationManager {
    typealias Reply = @MainActor (Any?, String?) -> Void

    let sink: NotificationSink
    weak var engine: WebKitTabEngine?
    /// The persistent workspace (site settings live there). Incognito tabs never reach it.
    weak var workspace: Workspace?
    /// "Allow websites to ask to send notifications" (Settings). Off: undecided sites read "denied".
    var allowsRequests: () -> Bool = { AereSettings.shared.allowsNotificationRequests }
    /// Brings a tab forward after a click on its notification; false when no window shows it (set by the app).
    var revealTab: ((UUID) -> Bool)?
    /// Opens `url` in a new tab of the profile after a click whose tab is gone (set by the app).
    var openURL: ((URL, UUID) -> Void)?

    /// What happened, for tests: origins, tags and outcomes, never titles or bodies.
    private(set) var events: [String] = []
    /// Notifications shown and not yet closed, by id.
    private(set) var delivered: [UUID: DeliveredNotification] = [:]

    private struct Watcher {
        var document: String
        var origin: String
        var reply: Reply
    }

    /// A click or close for the page of `origin` (#162: only a document of that origin is told).
    private struct QueuedEvent {
        var origin: String
        var payload: [String: String]
    }

    private var watchers: [UUID: Watcher] = [:]
    private var queuedEvents: [UUID: [QueuedEvent]] = [:]
    private var waitingRequests: [UUID: [Reply]] = [:]
    private var showTimes: [String: [Date]] = [:]
    private var messageBudget: [UUID: (start: Date, count: Int)] = [:]
    private var settingsObserver: NSObjectProtocol?

    init(sink: NotificationSink) {
        self.sink = sink
        sink.onActivate = { [weak self] info in self?.activate(userInfo: info) }
        settingsObserver = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushToAllWatchers() }
        }
    }

    func shutDown() {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        for tabID in Array(watchers.keys) { endWatch(tabID) }
    }

    private func note(_ event: String) {
        events.append(event)
        if events.count > 500 { events.removeFirst(events.count - 500) }
    }

    // MARK: Permission

    func permission(for profile: TabProfile, origin: String) -> NotificationPermission {
        guard !profile.isIncognito, NotificationPolicy.isSecure(origin: origin) else { return .denied }
        switch workspace?.permissionDecision(.notifications, origin: origin, profileID: profile.id) {
        case true?: return .granted
        case false?: return .denied
        case nil: return allowsRequests() ? .default : .denied
        }
    }

    /// The permission baked into the shim of `tab`'s next document at `url` (nil: "default").
    func bake(for tab: WebKitTab, url: URL?) -> NotificationBake? {
        if tab.profile.isIncognito { return NotificationBake(origin: "*", permission: .denied) }
        guard let origin = PasswordPolicy.origin(of: url), NotificationPolicy.isSecure(origin: origin) else { return nil }
        let state = permission(for: tab.profile, origin: origin)
        return state == .default ? nil : NotificationBake(origin: origin, permission: state)
    }

    /// The user answered (prompt, site settings card) or an answer was cleared: open pages of the origin read the new
    /// permission, and macOS is asked to allow Aere's notifications the first time a site is allowed.
    func permissionDidChange(profileID: UUID, origin: String, allowed: Bool?) {
        note("permission \(origin) \(allowed.map { $0 ? "granted" : "denied" } ?? "default")")
        if allowed == true { sink.requestAuthorizationIfNeeded() }
        pushToAllWatchers { tab, watcher in tab.profile.id == profileID && watcher.origin == origin }
    }

    private func pushToAllWatchers(where matches: ((WebKitTab, Watcher) -> Bool)? = nil) {
        guard let engine else { return }
        for tab in engine.openTabs {
            guard let watcher = watchers[tab.id], matches?(tab, watcher) ?? true else { continue }
            answerWatcher(of: tab)
        }
    }

    // MARK: Messages

    func handle(_ body: Any?, from tab: WebKitTab, isMainFrame: Bool, frameOrigin: String?, reply: @escaping Reply) {
        guard !tab.isClosed, admit(tab) else {
            reply(nil, nil)
            return
        }
        guard let message = NotificationPolicy.parse(body) else {
            note("refused malformed")
            reply(nil, nil)
            return
        }
        // A cross-origin (or any) frame never speaks for the page; the shim routes same-origin frames to the top.
        guard isMainFrame, let origin = frameOrigin, NotificationPolicy.isSecure(origin: origin) else {
            note("refused \(isMainFrame ? "insecure" : "frame") \(frameOrigin ?? "opaque")")
            refuse(message, reply: reply)
            return
        }
        switch message {
        case .sync(let document, let known):
            sync(tab, document: document, known: known, origin: origin, reply: reply)
        case .request:
            request(tab, origin: origin, reply: reply)
        case .show(let request):
            show(request, tab: tab, origin: origin, reply: reply)
        case .close(let id):
            close(id, tab: tab, origin: origin, reply: reply)
        }
    }

    private func refuse(_ message: NotificationPolicy.Message, reply: Reply) {
        switch message {
        case .sync: reply(nil, nil)
        case .request: reply(NotificationPermission.denied.rawValue, nil)
        case .show: reply(["error": "not allowed"], nil)
        case .close: reply(false, nil)
        }
    }

    /// At most `maxMessagesPerSecond` messages per tab per second.
    private func admit(_ tab: WebKitTab, now: Date = Date()) -> Bool {
        var budget = messageBudget[tab.id] ?? (now, 0)
        if now.timeIntervalSince(budget.start) >= 1 { budget = (now, 0) }
        budget.count += 1
        messageBudget[tab.id] = budget
        if budget.count == NotificationPolicy.maxMessagesPerSecond + 1 { note("refused flood") }
        return budget.count <= NotificationPolicy.maxMessagesPerSecond
    }

    // MARK: Sync (permission and events to the page)

    private func sync(_ tab: WebKitTab, document: String, known: NotificationPermission, origin: String, reply: @escaping Reply) {
        // Another document of this tab takes over, or a page back from the back-forward cache listens again (#164):
        // the older listen stops.
        watchers.removeValue(forKey: tab.id)?.reply(NSNull(), nil)
        watchers[tab.id] = Watcher(document: document, origin: origin, reply: reply)
        let current = permission(for: tab.profile, origin: origin)
        let hasEvents = (queuedEvents[tab.id] ?? []).contains { $0.origin == origin }
        if current != known || hasEvents { answerWatcher(of: tab) }
    }

    /// Answers the tab's listening document with its permission and the events of its own origin; events of other
    /// origins stay queued (their page may come back from the back-forward cache).
    private func answerWatcher(of tab: WebKitTab) {
        guard let watcher = watchers.removeValue(forKey: tab.id) else { return }
        let queued = queuedEvents[tab.id] ?? []
        let events = queued.filter { $0.origin == watcher.origin }.map(\.payload)
        let rest = queued.filter { $0.origin != watcher.origin }
        queuedEvents[tab.id] = rest.isEmpty ? nil : rest
        watcher.reply(Self.payload(permission: permission(for: tab.profile, origin: watcher.origin), events: events), nil)
    }

    private static func payload(permission: NotificationPermission, events: [[String: String]]) -> [String: Any] {
        ["p": permission.rawValue, "ev": events]
    }

    /// The page's document went away (navigation answers through the next document's sync; this is for tear-down).
    private func endWatch(_ tabID: UUID) {
        queuedEvents[tabID] = nil
        watchers.removeValue(forKey: tabID)?.reply(NSNull(), nil)
    }

    private func queue(_ event: [String: String], origin: String, for tabID: UUID) {
        var events = queuedEvents[tabID] ?? []
        events.append(QueuedEvent(origin: origin, payload: event))
        if events.count > NotificationPolicy.maxQueuedEvents { events.removeFirst(events.count - NotificationPolicy.maxQueuedEvents) }
        queuedEvents[tabID] = events
        if let tab = engine?.openTabs.first(where: { $0.id == tabID }), watchers[tabID]?.origin == origin { answerWatcher(of: tab) }
    }

    // MARK: Request

    private func request(_ tab: WebKitTab, origin: String, reply: @escaping Reply) {
        let current = permission(for: tab.profile, origin: origin)
        guard current == .default else {
            note("request \(origin) answered \(current.rawValue)")
            reply(current.rawValue, nil)
            return
        }
        guard tab.hasRecentUserActivation(within: NotificationPolicy.activationWindow) else {
            note("refused no-gesture \(origin)")
            reply(NotificationPermission.default.rawValue, nil)
            return
        }
        if tab.state.pendingPrompt?.kind == .notificationPermission {
            var waiting = waitingRequests[tab.id] ?? []
            guard waiting.count < NotificationPolicy.maxWaitingRequests else {
                reply(NotificationPermission.default.rawValue, nil)
                return
            }
            waiting.append(reply)
            waitingRequests[tab.id] = waiting
            return
        }
        waitingRequests[tab.id] = [reply]
        note("prompt \(origin)")
        let profile = tab.profile
        let tabID = tab.id
        tab.presentNotificationPrompt(displayHost: PasswordPolicy.displayHost(ofOrigin: origin)) { [weak self] allowed, answered in
            guard let self else { return }
            if answered {
                self.note("answered \(origin) \(allowed ? "allow" : "deny")")
                self.workspace?.setPermissionDecision(allowed, for: .notifications, origin: origin, profileID: profile.id)
            } else {
                self.note("unanswered \(origin)")
            }
            let result = self.permission(for: profile, origin: origin).rawValue
            let waiting = self.waitingRequests.removeValue(forKey: tabID) ?? []
            for waiter in waiting { waiter(result, nil) }
        }
    }

    // MARK: Show / close

    private func show(_ request: NotificationPolicy.ShowRequest, tab: WebKitTab, origin: String, reply: Reply) {
        guard permission(for: tab.profile, origin: origin) == .granted else {
            note("refused not-granted \(origin)")
            reply(["error": "not allowed"], nil)
            return
        }
        let key = "\(tab.profile.id.uuidString) \(origin)"
        let now = Date()
        var times = (showTimes[key] ?? []).filter { now.timeIntervalSince($0) < NotificationPolicy.rateWindow }
        guard times.count < NotificationPolicy.maxPerWindow else {
            showTimes[key] = times
            note("refused rate \(origin)")
            reply(["error": "too many"], nil)
            return
        }
        times.append(now)
        showTimes[key] = times
        if let tag = request.tag {
            let replaced = delivered.values.filter { $0.profileID == tab.profile.id && $0.origin == origin && $0.tag == tag }
            remove(replaced, closingInPage: true)
            if !replaced.isEmpty { note("replaced \(origin) tag \(tag)") }
        }
        let notification = DeliveredNotification(id: UUID(), profileID: tab.profile.id, tabID: tab.id, origin: origin,
                                                 tag: request.tag, title: request.title, body: request.body,
                                                 silent: request.silent, createdAt: now)
        delivered[notification.id] = notification
        sink.deliver(notification)
        note("delivered \(origin)\(request.tag.map { " tag \($0)" } ?? "")")
        reply(["id": notification.id.uuidString], nil)
    }

    private func close(_ id: UUID, tab: WebKitTab, origin: String, reply: Reply) {
        guard let notification = delivered[id], notification.tabID == tab.id, notification.origin == origin else {
            reply(false, nil)
            return
        }
        remove([notification], closingInPage: false)
        note("closed \(origin)")
        reply(true, nil)
    }

    /// Takes notifications away from Notification Center; with `closingInPage` their pages get `close`.
    private func remove(_ notifications: [DeliveredNotification], closingInPage: Bool) {
        guard !notifications.isEmpty else { return }
        for notification in notifications { delivered[notification.id] = nil }
        sink.remove(notifications)
        if closingInPage {
            for notification in notifications {
                queue(["type": "close", "id": notification.id.uuidString], origin: notification.origin, for: notification.tabID)
            }
        }
    }

    // MARK: Clicks

    /// A click in Notification Center (or the recording sink): the tab comes forward (reopened from the origin if it
    /// is gone) and its page gets `click`.
    func activate(userInfo: [String: String]) {
        guard let info = DeliveredNotification(userInfo: userInfo) else {
            note("refused click")
            return
        }
        let notification = delivered.removeValue(forKey: info.id) ?? info
        if let tab = engine?.openTabs.first(where: { $0.id == notification.tabID }), revealTab?(tab.id) == true {
            note("clicked \(notification.origin) tab")
            queue(["type": "click", "id": notification.id.uuidString], origin: notification.origin, for: tab.id)
        } else if revealTab?(notification.tabID) == true {
            // A tab of the sidebar that has no page now (hibernated, or from an earlier launch): selecting it loads it.
            note("clicked \(notification.origin) tab")
        } else if let url = URL(string: notification.origin + "/") {
            note("clicked \(notification.origin) reopened")
            openURL?(url, notification.profileID)
        }
    }

    // MARK: Tabs and profiles

    /// The tab closed: its notifications leave Notification Center, and any waiting request is answered.
    func tabDidClose(_ tab: WebKitTab) {
        endWatch(tab.id)
        messageBudget[tab.id] = nil
        for waiter in waitingRequests.removeValue(forKey: tab.id) ?? [] { waiter(NotificationPermission.default.rawValue, nil) }
        let doomed = delivered.values.filter { $0.tabID == tab.id }
        remove(Array(doomed), closingInPage: false)
        if !doomed.isEmpty { note("removed \(doomed.count) with tab") }
    }

    /// The page went away without a navigation (hibernation, crash): it stops listening.
    func tabDidLoseDocument(_ tab: WebKitTab) {
        endWatch(tab.id)
    }

    func profileWasDeleted(_ profileID: UUID) {
        let doomed = delivered.values.filter { $0.profileID == profileID }
        remove(Array(doomed), closingInPage: false)
        showTimes = showTimes.filter { !$0.key.hasPrefix(profileID.uuidString) }
        note("removed \(doomed.count) with profile")
    }
}
