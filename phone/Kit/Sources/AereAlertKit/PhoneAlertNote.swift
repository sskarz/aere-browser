//
//  PhoneAlertNote.swift
//  AereAlertKit
//
//  (iPhone, 2026-12-23) An alert as iOS shows it: made in the extension, and by the app when an action didn't arrive.
//

import AereAgentKit
import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

public enum PhoneAlertNote {
    /// Standard permission (Allow Once + Don't Allow); review-only permission (Don't Allow only); and plain (tap opens the app).
    public static let permission = "aere.permission"
    public static let permissionReview = "aere.permission.review"
    public static let plain = "aere.plain"
    public static let allowOnceAction = "aere.allowOnce"
    public static let denyAction = "aere.deny"

    /// Explicit host eligibility check for whether a notification may expose `Allow Once`.
    /// Requires explicit `quickAllow == true` and `isTruncated == false` from the host — never guesses from display-text suffixes.
    /// Older hosts (nil flags), commands, and requests whose notification omits material approval context fail closed to in-app review.
    public static func allowsQuickAllow(_ alert: RemoteAlert) -> Bool {
        guard alert.project != nil,
              alert.chat != nil,
              alert.ask != nil,
              alert.deny != nil,
              alert.quickAllow == true,
              alert.isTruncated == false else {
            return false
        }
        return true
    }

    public static func categoryIdentifier(for alert: RemoteAlert) -> String {
        guard alert.deny != nil else { return plain }
        return allowsQuickAllow(alert) ? permission : permissionReview
    }

    #if canImport(UserNotifications)
    /// Strictly requires Face ID / Touch ID / passcode unlock — never allow from a locked phone.
    public static let allowOnceOptions: UNNotificationActionOptions = [.authenticationRequired]
    public static let denyOptions: UNNotificationActionOptions = [.destructive]

    public static func categories() -> Set<UNNotificationCategory> {
        let allowOnce = UNNotificationAction(identifier: allowOnceAction, title: "Allow Once", options: allowOnceOptions)
        let deny = UNNotificationAction(identifier: denyAction, title: "Don\u{2019}t Allow", options: denyOptions)
        return [
            UNNotificationCategory(identifier: permission, actions: [allowOnce, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: permissionReview, actions: [deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: plain, actions: [], intentIdentifiers: []),
        ]
    }

    public static func fill(_ content: UNMutableNotificationContent, with opened: PhoneAlert) {
        let alert = opened.alert
        content.title = alert.title
        content.body = alert.line
        content.categoryIdentifier = categoryIdentifier(for: alert)
        content.threadIdentifier = alert.chat?.uuidString ?? "aere"
        content.userInfo = opened.noted(in: content.userInfo)
    }

    /// Only for the list, without a sound or the screen lighting up: iOS shows each push that came, also one with nothing to do here.
    public static func hush(_ content: UNMutableNotificationContent, title: String, body: String) {
        content.title = title
        content.body = body
        content.sound = nil
        content.interruptionLevel = .passive
    }
    #endif
}
