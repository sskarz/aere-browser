//
//  AlertService.swift
//  Aere Alert
//
//  (iPhone, 2026-12-23) iOS starts this for each alert, also on a locked phone, before it shows it (docs/features/iphone-app.md,
//  "Alerts"). What came through Apple only says that there is one; this fetches the sealed alert from the person's own iCloud,
//  opens it with the key their Mac gave this phone, and puts its words in. Without them the plain ones stay:
//  "An agent needs you."
//

import AereAgentKit
import AereAlertKit
import CloudKit
import Foundation
import UserNotifications

final class AlertService: UNNotificationServiceExtension {
    /// Given once: with the words, or as it came when the time is up.
    private final class Delivery: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: ((UNNotificationContent) -> Void)?
        private let content: UNMutableNotificationContent

        init(_ content: UNMutableNotificationContent, _ handler: @escaping (UNNotificationContent) -> Void) {
            self.content = content
            self.handler = handler
        }

        func finish(_ change: (UNMutableNotificationContent) -> Void = { _ in }) {
            lock.lock()
            defer { lock.unlock() }
            guard let handler else { return }
            self.handler = nil
            change(content)
            handler(content)
        }
    }

    private var delivery: Delivery?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return contentHandler(request.content) }
        let delivery = Delivery(content, contentHandler)
        self.delivery = delivery
        guard let note = CKNotification(fromRemoteNotificationDictionary: request.content.userInfo) as? CKQueryNotification, let record = note.recordID else { return delivery.finish() }
        CKContainer(identifier: RemoteAlertAccount.container).privateCloudDatabase.fetch(withRecordID: record) { found, error in
            let id = record.recordName
            if let sealed = found?[RemoteAlertAccount.field] as? Data, let key = found?[RemoteAlertAccount.address] as? String,
               let alert = PhoneAlert(sealed, to: key, id: id, keys: KeychainPhoneKeys(service: PhoneAlertKeys.service, group: PhoneAlertKeys.accessGroup)) {
                delivery.finish { PhoneAlertNote.fill($0, with: alert) }
            } else if (error as? CKError)?.code == .unknownItem {
                // The Mac takes an alert back as soon as its question is answered. iOS shows this one all the same.
                delivery.finish {
                    $0.title = "An agent asked something"
                    $0.body = "It was answered meanwhile."
                    $0.sound = nil
                    $0.interruptionLevel = .passive
                }
            } else {
                delivery.finish()
            }
        }
    }

    override func serviceExtensionTimeWillExpire() { delivery?.finish() }
}
