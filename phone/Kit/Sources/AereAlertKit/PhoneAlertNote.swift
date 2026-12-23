//
//  PhoneAlertNote.swift
//  AereAlertKit
//
//  (iPhone, 2026-12-23) An alert as iOS shows it: made in the extension, and by the app when a No didn't arrive.
//

#if canImport(UserNotifications)
import AereAgentKit
import UserNotifications

public enum PhoneAlertNote {
    /// With Don't Allow; and with nothing but the words. A tap opens the app at the question.
    public static let permission = "aere.permission", plain = "aere.plain"
    public static let denyAction = "aere.deny"

    public static func fill(_ content: UNMutableNotificationContent, with alert: RemoteAlert, id: String) {
        content.title = alert.title
        content.body = alert.line
        content.categoryIdentifier = alert.deny == nil ? plain : permission
        content.threadIdentifier = alert.chat?.uuidString ?? "aere"
        content.userInfo = PhoneAlerts.note(alert, id: id, in: content.userInfo)
    }
}
#endif
