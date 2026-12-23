//
//  Alerts.swift
//  Aere Agents
//
//  (iPhone, 2026-12-23) "An agent needs you", also with the app closed and the phone locked (docs/features/iphone-app.md,
//  "Alerts"). Here: asking iOS and iCloud for them, what a tap on one does, and taking them away when they are over. The words
//  are put in by the extension (AlertService.swift).
//

import AereAgentKit
import AereAlertKit
import AerePhoneKit
import CloudKit
import Foundation
import UIKit
import UserNotifications

final class Alerts: NSObject {
    static let shared = Alerts()

    enum Outcome: Equatable {
        case done
        /// The person said no to notifications before: only iOS's Settings can change that.
        case notAllowed
        case problem(String)
    }

    private var center: UNUserNotificationCenter { .current() }
    private var database: CKDatabase { CKContainer(identifier: RemoteAlertAccount.container).privateCloudDatabase }

    /// Before the app has finished starting: a tap on an alert may be why it starts.
    func start() {
        center.delegate = self
        let deny = UNNotificationAction(identifier: PhoneAlertNote.denyAction, title: "Don\u{2019}t Allow", options: .destructive)
        center.setNotificationCategories([
            UNNotificationCategory(identifier: PhoneAlertNote.permission, actions: [deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: PhoneAlertNote.plain, actions: [], intentIdentifiers: []),
        ])
        // iOS wants to be asked at each start: the phone's address for alerts can change.
        if AppModel.shared.macs.links.contains(where: \.hasAlerts) { UIApplication.shared.registerForRemoteNotifications() }
    }

    // MARK: On and off

    func turnOn(for link: PhoneLink) async -> Outcome {
        let isAllowed: Bool
        do { isAllowed = try await center.requestAuthorization(options: [.alert, .sound]) } catch { return .problem("iOS didn\u{2019}t allow notifications: \(error.localizedDescription)") }
        guard isAllowed else { return .notAllowed }
        let account: String
        do {
            let container = CKContainer(identifier: RemoteAlertAccount.container)
            switch try await container.accountStatus() {
            case .available: account = RemoteAlertAccount.word(for: try await container.userRecordID().recordName)
            case .noAccount: return .problem("This iPhone isn\u{2019}t signed in to iCloud. Alerts travel through your own iCloud.")
            case .restricted: return .problem("iCloud isn\u{2019}t allowed on this iPhone.")
            default: return .problem("iCloud isn\u{2019}t answering. Try again in a moment.")
            }
            try await subscribe()
        } catch { return .problem("iCloud isn\u{2019}t answering. Try again in a moment.") }
        UIApplication.shared.registerForRemoteNotifications()
        return await link.setAlerts(true, account: account).map { .problem($0) } ?? .done
    }

    func turnOff(for link: PhoneLink) async -> Outcome {
        if let problem = await link.setAlerts(false, account: nil) { return .problem(problem) }
        // The subscription is the person's, not this phone's: another iPhone may use it.
        if !AppModel.shared.macs.links.contains(where: \.hasAlerts) { UIApplication.shared.unregisterForRemoteNotifications() }
        return .done
    }

    /// iCloud pushes to this person's phones when a Mac puts an alert there, and quietly when it takes one back.
    private func subscribe() async throws {
        let zone = CKRecordZone(zoneName: RemoteAlertAccount.zone)
        _ = try await database.save(zone)
        func subscription(_ id: String, _ options: CKQuerySubscription.Options, _ info: CKSubscription.NotificationInfo) -> CKSubscription {
            let subscription = CKQuerySubscription(recordType: RemoteAlertAccount.recordType, predicate: NSPredicate(value: true), subscriptionID: id, options: options)
            subscription.zoneID = zone.zoneID
            subscription.notificationInfo = info
            return subscription
        }
        let new = CKSubscription.NotificationInfo()
        new.title = "An agent needs you"
        new.alertBody = "Open Aere Agents to see what it asks."
        new.soundName = "default"
        new.category = PhoneAlertNote.plain
        // The extension puts the words in.
        new.shouldSendMutableContent = true
        let gone = CKSubscription.NotificationInfo()
        gone.shouldSendContentAvailable = true
        let result = try await database.modifySubscriptions(saving: [subscription("alerts", .firesOnRecordCreation, new), subscription("alerts-over", .firesOnRecordDeletion, gone)], deleting: [])
        for saved in result.saveResults.values { _ = try saved.get() }
    }

    // MARK: Taps

    private func take(_ action: String, _ alert: RemoteAlert?, id: String?) async {
        let app = AppModel.shared
        guard action == PhoneAlertNote.denyAction, let alert else {
            if action == UNNotificationDefaultActionIdentifier { app.open(alert) }
            return
        }
        let time = UIApplication.shared.beginBackgroundTask()
        // iOS gives about half a minute.
        let problem = await app.macs.decline(alert, within: 20)
        if let problem, let id {
            let content = UNMutableNotificationContent()
            PhoneAlertNote.fill(content, with: alert, id: id)
            content.title = "Your No didn\u{2019}t arrive"
            content.body = "\(problem)\n\(alert.title): \(alert.line)"
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
        UIApplication.shared.endBackgroundTask(time)
    }

    // MARK: Over

    /// Takes away the alerts whose question is over, as far as the Macs that are connected say so.
    func tidy() async {
        let macs = AppModel.shared.macs
        await remove { info, _ in PhoneAlerts.alert(in: info).map(macs.isOver) ?? false }
    }

    /// iCloud says that a Mac took one back.
    func takenBack(_ info: [AnyHashable: Any]) async {
        guard let note = CKNotification(fromRemoteNotificationDictionary: info) as? CKQueryNotification, note.queryNotificationReason == .recordDeleted,
              let id = note.recordID?.recordName else { return }
        await remove { info, name in PhoneAlerts.id(in: info) == id || name == id }
    }

    private func remove(where isOver: ([AnyHashable: Any], String) -> Bool) async {
        let over = await center.deliveredNotifications().filter { isOver($0.request.content.userInfo, $0.request.identifier) }.map(\.request.identifier)
        if !over.isEmpty { center.removeDeliveredNotifications(withIdentifiers: over) }
    }
}

extension Alerts: UNUserNotificationCenterDelegate {
    /// iOS wants its answer on the main thread, and hands over types that can't be sent there.
    private struct Answer<Value>: @unchecked Sendable { let give: (Value) -> Void }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier, alert = PhoneAlerts.alert(in: info), id = PhoneAlerts.id(in: info)
        let answer = Answer<Void> { completionHandler() }
        Task { @MainActor in
            await self.take(action, alert, id: id)
            answer.give(())
        }
    }

    /// The app is on screen. The list shows what needs the person anyway, so only a line comes down, and none for what they look at.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let chat = PhoneAlerts.alert(in: notification.request.content.userInfo)?.chat
        let answer = Answer<UNNotificationPresentationOptions> { completionHandler($0) }
        Task { @MainActor in answer.give(chat != nil && AppModel.shared.isShowing(chat) ? [] : [.banner, .list]) }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Alerts.shared.start()
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await Alerts.shared.takenBack(userInfo)
        return .newData
    }
}
