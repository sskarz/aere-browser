//
//  NotificationSink.swift
//  Aere Browser
//
//  (M12e) Where website notifications go. `SystemNotificationSink` posts them to Notification Center through
//  UNUserNotificationCenter (the app only); `RecordingNotificationSink` records them under the XCTest host and
//  `--ui-testing`, where UNUserNotificationCenter is never touched (no authorization prompt, no banner, no sound).
//  Like Now Playing's sinks (`RecordingNowPlayingSink`).
//

import AppKit
import Foundation
import UserNotifications

/// One notification Aere showed for a page.
nonisolated struct DeliveredNotification: Equatable, Sendable {
    var id: UUID
    var profileID: UUID
    var tabID: UUID
    var origin: String
    /// The page's tag (nil: none). A newer notification of the origin with the same tag replaces this one.
    var tag: String?
    var title: String
    var body: String
    /// The page asked for no sound.
    var silent: Bool

    /// The identifier in Notification Center: profile, tab and notification ids (the origin and tag ride in
    /// `userInfo`, so a click after a relaunch still knows where it came from).
    var identifier: String { "aere.notification.\(profileID.uuidString).\(tabID.uuidString).\(id.uuidString)" }

    var userInfo: [String: String] {
        var info = ["id": id.uuidString, "profile": profileID.uuidString, "tab": tabID.uuidString, "origin": origin]
        if let tag { info["tag"] = tag }
        return info
    }

    /// Rebuilt from a clicked notification's `userInfo` (title and body aren't needed for a click).
    init?(userInfo: [String: String]) {
        guard let id = userInfo["id"].flatMap(UUID.init(uuidString:)),
              let profile = userInfo["profile"].flatMap(UUID.init(uuidString:)),
              let tab = userInfo["tab"].flatMap(UUID.init(uuidString:)),
              let origin = userInfo["origin"], NotificationPolicy.isSecure(origin: origin),
              // (M12e QA, #165) Exactly an origin as Aere writes it: no path, query, fragment, user or odd case.
              PasswordPolicy.origin(of: URL(string: origin)) == origin else { return nil }
        self.init(id: id, profileID: profile, tabID: tab, origin: origin, tag: userInfo["tag"], title: "", body: "",
                  silent: true)
    }

    init(id: UUID, profileID: UUID, tabID: UUID, origin: String, tag: String?, title: String, body: String, silent: Bool) {
        self.id = id
        self.profileID = profileID
        self.tabID = tabID
        self.origin = origin
        self.tag = tag
        self.title = title
        self.body = body
        self.silent = silent
    }
}

@MainActor
protocol NotificationSink: AnyObject {
    /// A delivered notification was clicked (its `userInfo`).
    var onActivate: (([String: String]) -> Void)? { get set }
    /// Asks macOS once per launch to allow Aere's notifications (macOS itself only ever asks the user once).
    func requestAuthorizationIfNeeded()
    func deliver(_ notification: DeliveredNotification)
    func remove(_ notifications: [DeliveredNotification])
}

/// Notification Center, through UNUserNotificationCenter. Never created under the XCTest host or `--ui-testing`.
/// **No E2E test runs it.**
final class SystemNotificationSink: NSObject, NotificationSink, UNUserNotificationCenterDelegate {
    static let shared = SystemNotificationSink()

    var onActivate: (([String: String]) -> Void)?
    private var hasRequestedAuthorization = false

    private override init() {
        super.init()
        // Set at launch, so a click on a notification that launched (or reopened) the app reaches it.
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorizationIfNeeded() {
        guard !hasRequestedAuthorization else { return }
        hasRequestedAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func deliver(_ notification: DeliveredNotification) {
        requestAuthorizationIfNeeded()
        let content = UNMutableNotificationContent()
        content.title = notification.title
        // The site, so a page can't pass itself off as another app or site.
        content.subtitle = PasswordPolicy.displayHost(ofOrigin: notification.origin)
        content.body = notification.body
        content.sound = notification.silent ? nil : .default
        content.threadIdentifier = notification.origin
        content.userInfo = notification.userInfo
        let request = UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func remove(_ notifications: [DeliveredNotification]) {
        guard !notifications.isEmpty else { return }
        let identifiers = notifications.map(\.identifier)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Banners show while Aere is in front too (the tab that sent it may be in the background).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        var info: [String: String] = [:]
        for (key, value) in response.notification.request.content.userInfo {
            if let key = key as? String, let value = value as? String { info[key] = value }
        }
        let isDefaultAction = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // (#936) An extension's notification goes to its extension; anything else is a website's.
                // An agent's question has its chat to go to.
                if isDefaultAction, !ExtensionNotificationRouting.activate(userInfo: info),
                   !KeepWorkingActions.shared.follow(note: info[SystemAgentAttentionSystem.noteKey]) {
                    SystemNotificationSink.shared.onActivate?(info)
                }
                completionHandler()
            }
        }
    }
}

/// Under tests: what would have been shown, nothing reaches macOS and nothing makes a sound. Tests click a
/// notification with `click(_:)`, which takes the path a click in Notification Center takes.
final class RecordingNotificationSink: NotificationSink {
    var onActivate: (([String: String]) -> Void)?
    /// Every notification delivered, in order.
    private(set) var deliveries: [DeliveredNotification] = []
    /// What Notification Center would show now.
    private(set) var current: [DeliveredNotification] = []
    /// Notifications taken away (closed by the page, replaced, tab closed, profile deleted).
    private(set) var removals: [DeliveredNotification] = []
    private(set) var authorizationRequests = 0

    func requestAuthorizationIfNeeded() { authorizationRequests += 1 }

    func deliver(_ notification: DeliveredNotification) {
        deliveries.append(notification)
        current.append(notification)
    }

    func remove(_ notifications: [DeliveredNotification]) {
        let ids = Set(notifications.map(\.id))
        removals.append(contentsOf: current.filter { ids.contains($0.id) })
        current.removeAll { ids.contains($0.id) }
    }

    /// A click on a shown notification (macOS removes a clicked notification). False if it isn't shown.
    @discardableResult
    func click(_ id: UUID) -> Bool {
        guard let index = current.firstIndex(where: { $0.id == id }) else { return false }
        let notification = current.remove(at: index)
        onActivate?(notification.userInfo)
        return true
    }

    /// A click on a notification from an earlier launch (only its `userInfo` survives).
    func click(userInfo: [String: String]) { onActivate?(userInfo) }
}
