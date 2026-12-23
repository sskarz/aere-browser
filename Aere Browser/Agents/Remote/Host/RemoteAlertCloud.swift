//
//  RemoteAlertCloud.swift
//  Aere Browser
//
//  (iPhone, 2026-12-23) Alerts for the person's phones through their own iCloud: a record in a zone of its own, which the phone is
//  subscribed to, so Apple sends it a push. iCloud never sees what an alert says (`RemoteSealedAlert`). The record goes when its
//  question is answered.
//
//  The same container as Sync's, whose entitlement this needs (docs/development.md, "Sync"), but nothing else of Sync: it works
//  with Sync off, and `CloudKitSyncTransport` passes over this zone.
//

import AereAgentKit
import CloudKit
import Foundation
import os

@MainActor
final class RemoteAlertCloud: RemoteAlertCarrier {
    nonisolated private static let zoneID = CKRecordZone.ID(zoneName: RemoteAlertAccount.zone, ownerName: CKCurrentUserDefaultName)
    nonisolated private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "machines")

    static var isAvailable: Bool { CloudKitSyncTransport.isAvailable }

    private let container = CKContainer(identifier: RemoteAlertAccount.container)
    private var database: CKDatabase { container.privateCloudDatabase }

    func account() async -> Result<String, RemoteAlertProblem> {
        do {
            switch try await container.accountStatus() {
            case .available: return .success(RemoteAlertAccount.word(for: try await container.userRecordID().recordName))
            case .noAccount: return .failure(.init(words: "\(RemoteMac.name) isn\u{2019}t signed in to iCloud. Alerts travel through your own iCloud."))
            case .restricted: return .failure(.init(words: "iCloud isn\u{2019}t allowed on \(RemoteMac.name)."))
            case .couldNotDetermine, .temporarilyUnavailable: break
            @unknown default: break
            }
        } catch { Self.log.error("alerts: no account: \(Self.code(error), privacy: .public)") }
        return .failure(.init(words: "iCloud isn\u{2019}t answering on \(RemoteMac.name). Try again in a moment."))
    }

    func send(_ data: Data, id: String) async {
        let record = CKRecord(recordType: RemoteAlertAccount.recordType, recordID: CKRecord.ID(recordName: id, zoneID: Self.zoneID))
        record[RemoteAlertAccount.field] = data as NSData
        await trying("an alert didn't go out") {
            do { _ = try await self.database.save(record) } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
                _ = try await self.database.save(CKRecordZone(zoneID: Self.zoneID))
                _ = try await self.database.save(record)
            } catch let error as CKError where error.code == .serverRecordChanged {
                // Sent before, and only the answer got lost.
            }
        }
    }

    func withdraw(_ ids: [String]) async {
        await trying("an alert couldn't be taken back") {
            _ = try await self.database.modifyRecords(saving: [], deleting: ids.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID) }, atomically: false)
        }
    }

    func withdrawAll(startingWith prefix: String) async {
        var old: [String] = []
        do {
            var token: CKServerChangeToken?
            while true {
                let page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token, desiredKeys: [])
                old += page.modificationResultsByID.keys.map(\.recordName).filter { $0.hasPrefix(prefix) }
                token = page.changeToken
                if !page.moreComing { break }
            }
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
            return
        } catch { Self.log.error("old alerts couldn't be found: \(Self.code(error), privacy: .public)") }
        // iCloud takes at most 400 at a time.
        for start in stride(from: 0, to: old.count, by: 200) { await withdraw(Array(old[start..<min(start + 200, old.count)])) }
    }

    /// Up to three times, where iCloud says that waiting helps. Later than that an alert is no use.
    private func trying(_ what: String, _ body: () async throws -> Void) async {
        for attempt in 1...3 {
            do { return try await body() } catch {
                let wait = (error as? CKError)?.retryAfterSeconds ?? ([.networkFailure, .networkUnavailable].contains((error as? CKError)?.code) ? 3 : nil)
                guard attempt < 3, let wait, wait <= 30 else {
                    return Self.log.error("\(what, privacy: .public): \(Self.code(error), privacy: .public)")
                }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    nonisolated private static func code(_ error: any Error) -> String { (error as? CKError).map { "CloudKit \($0.code.rawValue)" } ?? String(describing: type(of: error)) }
}
