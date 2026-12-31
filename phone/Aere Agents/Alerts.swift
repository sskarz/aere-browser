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

    private var center: UNUserNotificationCenter { .current() }
    private var database: CKDatabase { CKContainer(identifier: RemoteAlertAccount.container).privateCloudDatabase }

    /// Before the app has finished starting: a tap on an alert may be why it starts.
    func start() {
        center.delegate = self
        center.setNotificationCategories(PhoneAlertNote.categories())
        // iOS wants to be asked at each start: the phone's address for alerts can change.
        let macs = AppModel.shared.macs
        guard macs.links.contains(where: \.hasAlerts) else {
            // The last Mac may have turned them off. Else those for the person's other iPhones would still be listed here.
            if macs.wantsNoAlerts { UIApplication.shared.unregisterForRemoteNotifications() }
            return
        }
        UIApplication.shared.registerForRemoteNotifications()
        Task { if await checkAccount() { try? await subscribe() } }
    }

    // MARK: On and off

    static let accountKey = "alertsAccount", otherAccountKey = "alertsOtherAccount"

    /// Whose iCloud this phone uses, or why it can't be used.
    private func account() async -> Result<String, Trouble> {
        do {
            let container = CKContainer(identifier: RemoteAlertAccount.container)
            switch try await container.accountStatus() {
            case .available: return .success(RemoteAlertAccount.word(for: try await container.userRecordID().recordName))
            case .noAccount: return .failure(Trouble(words: "This iPhone isn\u{2019}t signed in to iCloud. Notifications travel through your own iCloud."))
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

    /// Whether alerts still get here. False when the person signed in to another Apple Account since: they go on to the old one.
    private func checkAccount() async -> Bool {
        guard let kept = UserDefaults.standard.string(forKey: Self.accountKey), case .success(let now) = await account() else { return false }
        UserDefaults.standard.set(kept != now, forKey: Self.otherAccountKey)
        return kept == now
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
        // Until it is through, turning another Mac off leaves the phone registered.
        turningOn.insert(link.id)
        defer {
            turningOn.remove(link.id)
            restIfUnused()
        }
        // First of all: what goes out before Apple knows this phone gets lost (seen on a real one, 2026-12-29: the first "Try It").
        guard await register() else { return .problem("Apple\u{2019}s notifications aren\u{2019}t answering. Try again in a moment.") }
        if let problem = await link.setAlerts(true, account: account) { return .problem(problem) }
        // The Mac's answer came with the key its alerts open with.
        guard link.mac.alertKey != nil else { return .problem("This iPhone\u{2019}s keychain couldn\u{2019}t be written to. Unlock the phone and try again.") }
        // Before the subscription: if that gets no answer, or the app ends meanwhile, the next start makes it.
        UserDefaults.standard.set(account, forKey: Self.accountKey)
        UserDefaults.standard.set(false, forKey: Self.otherAccountKey)
        do { try await subscribe() } catch {
            _ = await link.setAlerts(false, account: nil)
            return .problem(Trouble.notAnswering.words)
        }
        return .done
    }

    /// Whether Apple gave this phone its address since the app started. (iCloud finds out by itself.)
    private var isRegistered: Bool?
    private var turningOn: Set<UUID> = []

    func registered(_ problem: (any Error)?) {
        isRegistered = problem == nil
        if let problem { Self.log.error("not registered: \((problem as NSError).code, privacy: .public)") }
    }

    private func register() async -> Bool {
        // Also when it has one: they may have been turned off here since.
        isRegistered = nil
        UIApplication.shared.registerForRemoteNotifications()
        for _ in 0..<100 where isRegistered == nil { try? await Task.sleep(for: .milliseconds(100)) }
        return isRegistered == true
    }

    func turnOff(for link: PhoneLink) async -> Outcome {
        if let problem = await link.setAlerts(false, account: nil) { return .problem(problem) }
        restIfUnused(but: link)
        return .done
    }

    /// After the last Mac nothing rings here any more. The subscription stays: it is the person's, so another iPhone of theirs may live by it.
    func restIfUnused(but link: PhoneLink? = nil) {
        if turningOn.isEmpty, !AppModel.shared.macs.links.contains(where: { $0 !== link && $0.hasAlerts }) { UIApplication.shared.unregisterForRemoteNotifications() }
    }

    // MARK: iCloud

    /// iCloud pushes to the person's iPhones when a Mac puts an alert there, and quietly when it takes one back. A subscription belongs
    /// to the person, not to the phone, so there is one of each for all their phones; each opens what is for it. Made again when it is
    /// gone: someone who deletes Aere's data in iCloud's settings takes it along.
    private func subscribe() async throws {
        do {
            let zone = CKRecordZone(zoneName: RemoteAlertAccount.zone)
            let there = Set(try await database.allSubscriptions().map(\.subscriptionID))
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
            let over = CKSubscription.NotificationInfo()
            over.shouldSendContentAvailable = true
            let missing = [subscription("alert", .firesOnRecordCreation, new), subscription("alert-over", .firesOnRecordDeletion, over)].filter { !there.contains($0.subscriptionID) }
            guard !missing.isEmpty else { return }
            _ = try await database.save(zone)
            #if DEBUG
            // A new Development database learns what an alert is from the first one (docs/features/iphone-app.md, "Alerts").
            let first = CKRecord(recordType: RemoteAlertAccount.recordType, recordID: CKRecord.ID(recordName: "first-" + UUID().uuidString, zoneID: zone.zoneID))
            first[RemoteAlertAccount.field] = Data([0]) as NSData
            _ = try? await database.save(first)
            _ = try? await database.deleteRecord(withID: first.recordID)
            #endif
            let result = try await database.modifySubscriptions(saving: missing, deleting: [])
            for saved in result.saveResults.values { _ = try saved.get() }
        } catch {
            Self.note(error, "no subscription")
            throw error
        }
    }

    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Agents", category: "alerts")
    private static func note(_ error: any Error, _ what: String) {
        log.error("\(what, privacy: .public): \((error as? CKError)?.code.rawValue ?? -1, privacy: .public)")
    }

    // MARK: Taps

    private func take(_ action: String, _ opened: PhoneAlert?) async {
        let app = AppModel.shared
        guard let opened else {
            if action == UNNotificationDefaultActionIdentifier { app.open(nil) }
            return
        }
        switch action {
        case PhoneAlertNote.allowOnceAction:
            let requiresOwner = Owner.isAsked
            let isForeground = UIApplication.shared.applicationState == .active
            guard PhoneAlertNote.allowsQuickAllow(opened.alert) else {
                app.open(opened)
                sayPlain(opened, title: "Open to review", why: "Open Aere Agents to review this request.")
                return
            }
            // When owner confirmation is enabled (default), never approve from background without foreground review + confirmation.
            guard !requiresOwner || isForeground else {
                app.open(opened)
                sayPlain(opened, title: "Open to review", why: "Open Aere Agents to confirm and review this request.")
                return
            }
            let sendState = PhoneMacs.QuickAllowSendState()
            let allow = Task {
                await app.macs.allowOnce(
                    opened,
                    within: 20,
                    requiresOwnerConfirmation: requiresOwner,
                    isForeground: isForeground,
                    confirmOwner: { reason in
                        switch await Owner.confirm(reason) {
                        case .yes: .yes
                        case .no: .no
                        case .noPasscode: .noPasscode
                        }
                    },
                    sendState: sendState
                )
            }
            let extra = ExtraTime()
            extra.id = UIApplication.shared.beginBackgroundTask { [weak self] in
                allow.cancel()
                if extra.isStillOn {
                    app.open(opened)
                    if sendState.didStartSending {
                        self?.sayPlain(opened, title: "Check whether it was allowed", why: "Delivery couldn\u{2019}t be confirmed. Open Aere Agents before trying again.")
                    } else {
                        self?.sayPlain(opened, title: "Your Allow Once wasn\u{2019}t sent", why: "Timed out before sending. Open Aere Agents to review it.")
                    }
                }
                extra.end()
            }
            let outcome = await allow.value
            if extra.isStillOn {
                switch outcome {
                case .allowed:
                    break
                case .needsReview(let why):
                    app.open(opened)
                    sayPlain(opened, title: "Open to review", why: why)
                case .failed(let why):
                    app.open(opened)
                    sayPlain(opened, title: "Your Allow Once wasn\u{2019}t sent", why: why)
                case .uncertain(let why):
                    app.open(opened)
                    sayPlain(opened, title: "Check whether it was allowed", why: why)
                }
            }
            extra.end()
        case PhoneAlertNote.denyAction:
            // iOS gives about half a minute, and less when the app was on screen a moment ago.
            let no = Task { await app.macs.decline(opened, within: 20) }
            let extra = ExtraTime()
            extra.id = UIApplication.shared.beginBackgroundTask { [weak self] in
                no.cancel()
                if extra.isStillOn { self?.sayPlain(opened, title: "Check whether your No arrived", why: "The Mac didn\u{2019}t answer in time.") }
                extra.end()
            }
            let problem = await no.value
            if extra.isStillOn, let problem { sayPlain(opened, title: "Your No didn\u{2019}t arrive", why: problem) }
            extra.end()
        case UNNotificationDefaultActionIdentifier:
            app.open(opened)
        default:
            break
        }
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

    /// Plain tap-to-review notification (never exposes `Allow Once` / `Don't Allow` on review, timeout, or uncertain-delivery follow-ups).
    private func sayPlain(_ opened: PhoneAlert, title: String, why: String) {
        let content = UNMutableNotificationContent()
        PhoneAlertNote.fill(content, with: opened)
        content.categoryIdentifier = PhoneAlertNote.plain
        content.title = title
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
        let isQuiet = notification.request.content.interruptionLevel == .passive
        let answer = Answer<UNNotificationPresentationOptions> { completionHandler($0) }
        Task { @MainActor in answer.give(chat != nil && AppModel.shared.isShowing(chat) ? [] : isQuiet ? [.list] : [.banner, .list]) }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Alerts.shared.start()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) { Alerts.shared.registered(nil) }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { Alerts.shared.registered(error) }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await Alerts.shared.takenBack(userInfo) ? .newData : .noData
    }
}
