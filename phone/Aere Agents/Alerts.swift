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
import os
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

    /// A released app talks to iCloud's Production side, which doesn't know alerts yet (docs/features/iphone-app.md, "Alerts",
    /// "Before a release"). Until it does, only Debug builds offer them: turning them on would fail each time.
    static let areOut: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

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
        guard AppModel.shared.macs.links.contains(where: \.hasAlerts) else { return }
        UIApplication.shared.registerForRemoteNotifications()
        Task { await checkAccount() }
    }

    // MARK: On and off

    static let accountKey = "alertsAccount", otherAccountKey = "alertsOtherAccount"

    /// Whose iCloud this phone uses, or why it can't be used.
    private func account() async -> Result<String, Trouble> {
        do {
            let container = CKContainer(identifier: RemoteAlertAccount.container)
            switch try await container.accountStatus() {
            case .available: return .success(RemoteAlertAccount.word(for: try await container.userRecordID().recordName))
            case .noAccount: return .failure(Trouble(words: "This iPhone isn\u{2019}t signed in to iCloud. Alerts travel through your own iCloud."))
            case .restricted: return .failure(Trouble(words: "iCloud isn\u{2019}t allowed on this iPhone."))
            default: return .failure(.notAnswering)
            }
        } catch {
            Self.note(error, "no account")
            return .failure(.notAnswering)
        }
    }
    private struct Trouble: Error {
        var words: String
        static let notAnswering = Trouble(words: "iCloud isn\u{2019}t answering. Try again in a moment.")
    }

    /// The person signed in to another Apple Account since: the alerts still go to the old one.
    private func checkAccount() async {
        guard let kept = UserDefaults.standard.string(forKey: Self.accountKey), case .success(let now) = await account() else { return }
        UserDefaults.standard.set(kept != now, forKey: Self.otherAccountKey)
    }

    /// The person switched them off in iOS's Settings since.
    func areForbidden() async -> Bool { await center.notificationSettings().authorizationStatus == .denied }

    func turnOn(for link: PhoneLink) async -> Outcome {
        let isAllowed: Bool
        do { isAllowed = try await center.requestAuthorization(options: [.alert, .sound]) } catch { return .problem("iOS didn\u{2019}t allow notifications: \(error.localizedDescription)") }
        guard isAllowed else { return .notAllowed }
        let account: String
        switch await self.account() {
        case .success(let word): account = word
        case .failure(let trouble): return .problem(trouble.words)
        }
        if let problem = await link.setAlerts(true, account: account) { return .problem(problem) }
        // The Mac's answer came with the key the alerts are addressed to.
        guard let key = link.mac.alertKey else { return .problem("This iPhone\u{2019}s keychain couldn\u{2019}t be written to. Unlock the phone and try again.") }
        do { try await subscribe(to: key) } catch {
            Self.note(error, "no subscription")
            _ = await link.setAlerts(false, account: nil)
            return .problem(Trouble.notAnswering.words)
        }
        UserDefaults.standard.set(account, forKey: Self.accountKey)
        UserDefaults.standard.set(false, forKey: Self.otherAccountKey)
        UIApplication.shared.registerForRemoteNotifications()
        return .done
    }

    func turnOff(for link: PhoneLink) async -> Outcome {
        let key = link.mac.alertKey
        if let problem = await link.setAlerts(false, account: nil) { return .problem(problem) }
        if let key { await unsubscribe(from: key) }
        restIfUnused(but: link)
        return .done
    }

    /// Its Mac is taken off this phone. Without the subscription nothing rings, whether the Mac hears of it or not.
    func forget(_ link: PhoneLink) {
        guard let key = link.mac.alertKey else { return }
        restIfUnused(but: link)
        let time = UIApplication.shared.beginBackgroundTask()
        Task {
            await unsubscribe(from: key)
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    private func restIfUnused(but link: PhoneLink) {
        if !AppModel.shared.macs.links.contains(where: { $0 !== link && $0.hasAlerts }) { UIApplication.shared.unregisterForRemoteNotifications() }
    }

    // MARK: iCloud

    private static func ids(_ key: String) -> (new: String, over: String) { ("alert-" + key, "alert-over-" + key) }

    /// iCloud pushes to this phone when a Mac puts an alert for it there, and quietly when it takes one back. A subscription belongs
    /// to the person, not to the phone, so it asks for this phone's own alerts only.
    private func subscribe(to key: String) async throws {
        let zone = CKRecordZone(zoneName: RemoteAlertAccount.zone)
        _ = try await database.save(zone)
        func subscription(_ id: String, _ options: CKQuerySubscription.Options, _ info: CKSubscription.NotificationInfo) -> CKSubscription {
            let mine = NSPredicate(format: "%K == %@", RemoteAlertAccount.address, key)
            let subscription = CKQuerySubscription(recordType: RemoteAlertAccount.recordType, predicate: mine, subscriptionID: id, options: options)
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
        let over = CKSubscription.NotificationInfo()
        over.shouldSendContentAvailable = true
        #if DEBUG
        // A new Development database learns what an alert is from the first one (docs/features/iphone-app.md, "Alerts").
        let first = CKRecord(recordType: RemoteAlertAccount.recordType, recordID: CKRecord.ID(recordName: "first-" + key, zoneID: zone.zoneID))
        first[RemoteAlertAccount.field] = Data([0]) as NSData
        first[RemoteAlertAccount.address] = "nobody" as NSString
        _ = try? await database.save(first)
        _ = try? await database.deleteRecord(withID: first.recordID)
        #endif
        let ids = Self.ids(key)
        let result = try await database.modifySubscriptions(saving: [subscription(ids.new, .firesOnRecordCreation, new), subscription(ids.over, .firesOnRecordDeletion, over)], deleting: [])
        for saved in result.saveResults.values { _ = try saved.get() }
    }

    private func unsubscribe(from key: String) async {
        let ids = Self.ids(key)
        do { _ = try await database.modifySubscriptions(saving: [], deleting: [ids.new, ids.over]) } catch { Self.note(error, "still subscribed") }
    }

    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Agents", category: "alerts")
    private static func note(_ error: any Error, _ what: String) {
        log.error("\(what, privacy: .public): \((error as? CKError)?.code.rawValue ?? -1, privacy: .public)")
    }

    // MARK: Taps

    private func take(_ action: String, _ opened: PhoneAlert?) async {
        let app = AppModel.shared
        guard action == PhoneAlertNote.denyAction, let opened else {
            if action == UNNotificationDefaultActionIdentifier { app.open(opened) }
            return
        }
        // iOS gives about half a minute, and less when the app was on screen a moment ago.
        let no = Task { await app.macs.decline(opened, within: 20) }
        let extra = ExtraTime()
        extra.id = UIApplication.shared.beginBackgroundTask { [weak self] in
            no.cancel()
            if extra.isStillOn { self?.sayItDidntArrive(opened, why: "The Mac didn\u{2019}t answer in time.") }
            extra.end()
        }
        let problem = await no.value
        if extra.isStillOn, let problem { sayItDidntArrive(opened, why: problem) }
        extra.end()
    }

    private final class ExtraTime {
        var id = UIBackgroundTaskIdentifier.invalid
        private(set) var isStillOn = true
        func end() {
            guard isStillOn else { return }
            isStillOn = false
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func sayItDidntArrive(_ opened: PhoneAlert, why: String) {
        let content = UNMutableNotificationContent()
        PhoneAlertNote.fill(content, with: opened)
        content.title = "Your No didn\u{2019}t arrive"
        content.body = "\(why)\n\(opened.alert.title): \(opened.alert.line)"
        content.sound = .default
        center.add(UNNotificationRequest(identifier: opened.id, content: content, trigger: nil))
    }

    // MARK: Over

    /// Takes away the alerts whose question is over, as far as the Macs that are connected say so. Those without words of their own
    /// go once a Mac answered: what they stood for is on the first page now.
    func tidy() async {
        let macs = AppModel.shared.macs
        let isAnswered = macs.links.contains(where: \.isFresh)
        await remove { info, _ in PhoneAlert(in: info).map(macs.isOver) ?? isAnswered }
    }

    /// iCloud says that a Mac took one back. False: it was about something else.
    func takenBack(_ info: [AnyHashable: Any]) async -> Bool {
        guard let note = CKNotification(fromRemoteNotificationDictionary: info) as? CKQueryNotification, note.queryNotificationReason == .recordDeleted,
              let id = note.recordID?.recordName else { return false }
        await remove { info, name in
            name == id || PhoneAlert(in: info)?.id == id || (CKNotification(fromRemoteNotificationDictionary: info) as? CKQueryNotification)?.recordID?.recordName == id
        }
        return true
    }

    private func remove(where isOver: ([AnyHashable: Any], String) -> Bool) async {
        let over = await center.deliveredNotifications().filter { isOver($0.request.content.userInfo, $0.request.identifier) }.map(\.request.identifier)
        if !over.isEmpty { center.removeDeliveredNotifications(withIdentifiers: over) }
    }
}

extension Alerts: UNUserNotificationCenterDelegate {
    /// iOS wants its answer on the main thread, and hands over types that can't be sent there.
    nonisolated private struct Answer<Value>: @unchecked Sendable { let give: (Value) -> Void }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier, opened = PhoneAlert(in: response.notification.request.content.userInfo)
        let answer = Answer<Void> { completionHandler() }
        Task { @MainActor in
            await self.take(action, opened)
            answer.give(())
        }
    }

    /// The app is on screen. The list shows what needs the person anyway, so only a line comes down, and none for what they look at.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let chat = PhoneAlert(in: notification.request.content.userInfo)?.alert.chat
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
        await Alerts.shared.takenBack(userInfo) ? .newData : .noData
    }
}
