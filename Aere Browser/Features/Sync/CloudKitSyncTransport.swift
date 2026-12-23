//
//  CloudKitSyncTransport.swift
//  Aere Browser
//
//  (Sync) The person's own iCloud: their private CloudKit database, one zone, one kind of record with one encrypted field, so
//  what is in it can grow without changing the database in the CloudKit console (which can't take anything back).
//  `CKSyncEngine` decides when to ask and send, listens for the other Macs' changes and tries again by itself after a lost
//  connection.
//
//  CloudKit ends the app when it is used without the iCloud entitlement. Aere only has it in builds made with it
//  (docs/development.md, "Sync"), so `isAvailable` is asked before anything here is touched.
//

import CloudKit
import CryptoKit
import Foundation
import Network
import os
import Security

final class CloudKitSyncTransport: SyncTransport {
    nonisolated static let containerID = "iCloud.com.sanskarthapa.Aere-Browser"
    nonisolated private static let zoneID = CKRecordZone.ID(zoneName: "Aere", ownerName: CKCurrentUserDefaultName)
    nonisolated private static let recordType = "AereRecord"
    nonisolated private static let payloadKey = "payload"
    nonisolated private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "sync")

    #if os(macOS)
    /// This copy of Aere was signed for iCloud.
    static let isAvailable: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String]
        else { return false }
        return containers.contains(containerID)
    }()
    #endif

    weak var owner: (any SyncTransportOwner)?
    private let container: CKContainer
    private var database: CKDatabase { container.privateCloudDatabase }
    private var engine: CKSyncEngine?
    private var network: NWPathMonitor?
    private var isOffline = false
    private var refusal: SyncProblem?
    /// Records iCloud wouldn't take. They wait for the next `syncNow`: the engine goes on asking as long as there is something
    /// to send, so putting them back at once would never end.
    private var held: Set<String> = []
    private var account = ""
    /// Something couldn't be fetched this time, so what came isn't everything.
    private var isFetchIncomplete = false

    init() { container = CKContainer(identifier: Self.containerID) }

    // MARK: Account

    func account() async -> Result<String, SyncAccountError> {
        do {
            switch try await container.accountStatus() {
            case .available:
                let id = try await container.userRecordID()
                return .success(Self.account(id))
            case .noAccount: return .failure(.init(problem: .signedOut))
            case .restricted: return .failure(.init(problem: .notAllowed))
            case .couldNotDetermine, .temporarilyUnavailable: return .failure(.init(problem: .failed("iCloud isn’t ready yet.")))
            @unknown default: return .failure(.init(problem: .failed("iCloud isn’t ready yet.")))
            }
        } catch {
            return .failure(.init(problem: Self.problem(error)))
        }
    }

    private static func account(_ id: CKRecord.ID) -> String {
        SHA256.hash(data: Data(id.recordName.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func problem(_ error: any Error) -> SyncProblem {
        switch (error as? CKError)?.code {
        case .networkFailure, .networkUnavailable: .offline
        case .quotaExceeded: .storageFull
        case .notAuthenticated: .signedOut
        case .permissionFailure, .managedAccountRestricted: .notAllowed
        case .partialFailure:
            (error as? CKError)?.partialErrorsByItemID?.values.first.map(problem) ?? .failed("iCloud couldn’t save everything.")
        default: .failed("iCloud isn’t answering right now.")
        }
    }

    // MARK: Without the engine

    func everything() async throws -> [SyncCloudRecord] {
        var result: [SyncCloudRecord] = []
        var token: CKServerChangeToken?
        do {
            while true {
                let page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token)
                for change in page.modificationResultsByID.values { result.append(Self.read(try change.get().record)) }
                token = page.changeToken
                if !page.moreComing { return result }
            }
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone, .unknownItem].contains(error.code) {
            return []
        }
    }

    func deleteEverything() async throws {
        stop()
        do {
            _ = try await database.deleteRecordZone(withID: Self.zoneID)
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone, .unknownItem].contains(error.code) {}
    }

    // MARK: Engine

    func start(state: Data?, account: String) {
        stop()
        self.account = account
        let saved = state.flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let engine = CKSyncEngine(CKSyncEngine.Configuration(database: database, stateSerialization: saved, delegate: self))
        self.engine = engine
        if saved == nil { engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))]) }
        changesAreWaiting()
        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] path in
            let isOffline = path.status == .unsatisfied
            Task { @MainActor in self?.networkChanged(isOffline: isOffline) }
        }
        network.start(queue: .global(qos: .utility))
        self.network = network
        // The engine asks when macOS finds it convenient, which can be a long time.
        Task { [weak self] in await self?.syncNow() }
    }

    func stop() {
        engine = nil
        network?.cancel()
        network = nil
        isOffline = false
        refusal = nil
        held = []
        isFetchIncomplete = false
    }

    private func networkChanged(isOffline: Bool) {
        guard engine != nil, isOffline != self.isOffline else { return }
        self.isOffline = isOffline
        tell()
    }

    private func tell() { owner?.transportProblem(isOffline ? .offline : refusal) }

    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: Self.zoneID) }

    func changesAreWaiting() {
        guard let engine, let owner else { return }
        let known = Set(engine.state.pendingRecordZoneChanges)
        let new = owner.recordsToSend().filter { !held.contains($0.name) }.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(recordID($0.name)) }.filter { !known.contains($0) }
        if !new.isEmpty { engine.state.add(pendingRecordZoneChanges: new) }
    }

    func syncNow() async {
        guard let engine else { return }
        refusal = nil
        held = []
        do {
            try await engine.fetchChanges()
            changesAreWaiting()
            try await engine.sendChanges()
        } catch is CancellationError {
        } catch {
            guard self.engine === engine else { return }
            Self.log.error("sync now failed: \(String(describing: (error as? CKError)?.code.rawValue), privacy: .public)")
            refuse(Self.problem(error))
        }
        if self.engine === engine { tell() }
    }

    private func refuse(_ problem: SyncProblem) {
        // Offline is the network monitor's to say; it also says when that is over.
        if problem != .offline { refusal = problem }
        tell()
    }

    // MARK: Records

    nonisolated private static func read(_ record: CKRecord) -> SyncCloudRecord {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return SyncCloudRecord(name: record.recordID.recordName, payload: (record.encryptedValues[payloadKey] as? Data).flatMap(SyncPayload.decode),
                               server: archiver.encodedData)
    }

    nonisolated private static func write(_ record: SyncCloudRecord, id: CKRecord.ID) -> CKRecord? {
        guard let payload = record.payload else { return nil }
        var result: CKRecord?
        if let server = record.server, let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: server) {
            unarchiver.requiresSecureCoding = true
            result = CKRecord(coder: unarchiver)
            unarchiver.finishDecoding()
        }
        let saved = result.flatMap { $0.recordID == id ? $0 : nil } ?? CKRecord(recordType: recordType, recordID: id)
        saved.encryptedValues[payloadKey] = payload.encoded as NSData
        return saved
    }
}

extension CloudKitSyncTransport: CKSyncEngineDelegate {
    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine, let owner else { return nil }
        let waiting = Dictionary(owner.recordsToSend().enumerated().map { ($1.name, (place: $0, record: $1)) }, uniquingKeysWith: { a, _ in a })
        var changes: [(place: Int, change: CKSyncEngine.PendingRecordZoneChange)] = []
        var stale: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in syncEngine.state.pendingRecordZoneChanges where context.options.scope.contains(change) {
            guard case .saveRecord(let id) = change, !held.contains(id.recordName), let place = waiting[id.recordName]?.place else {
                stale.append(change)
                continue
            }
            changes.append((place, change))
        }
        syncEngine.state.remove(pendingRecordZoneChanges: stale)
        // The owner's order: a Space before its tabs, a deleted Space after them.
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes.sorted { $0.place < $1.place }.map(\.change)) { id in
            waiting[id.recordName].flatMap { Self.write($0.record, id: id) }
        }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard syncEngine === engine, let owner else { return }
        switch event {
        case .stateUpdate(let update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) { owner.transportState(data) }
        case .accountChange(let change):
            // The engine says who is there the first time it runs, too, and has let go of what waited.
            if case .signIn(let user) = change.changeType, Self.account(user) == account {
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
                changesAreWaiting()
            } else {
                owner.transportAccountChanged()
            }
        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where deletion.zoneID.zoneName == Self.zoneID.zoneName {
                owner.transportCloudIsGone(deletion.reason == .encryptedDataReset ? .reset : .deleted)
            }
        case .fetchedRecordZoneChanges(let changes):
            // Alerts for the person's phones lie in a zone beside it (`RemoteAlertCloud`).
            let name = Self.zoneID.zoneName
            owner.transportReceived(changes.modifications.map(\.record).filter { $0.recordID.zoneID.zoneName == name }.map(Self.read))
            // Aere marks a record as deleted and keeps it, so nothing deletes one. If something did, this Mac's goes back.
            let gone = changes.deletions.map(\.recordID).filter { $0.zoneID.zoneName == name }.map(\.recordName)
            if !gone.isEmpty { owner.transportMissing(gone) }
        case .willFetchChanges: isFetchIncomplete = false
        case .didFetchRecordZoneChanges(let fetched):
            if let error = fetched.error, fetched.zoneID.zoneName == Self.zoneID.zoneName, error.code != .zoneNotFound, error.code != .userDeletedZone { isFetchIncomplete = true }
        case .didFetchChanges:
            if !isFetchIncomplete { owner.transportIsUpToDate() }
        case .sentRecordZoneChanges(let sent):
            sentRecords(sent, owner)
        case .sentDatabaseChanges(let sent):
            if let failure = sent.failedZoneSaves.first { refuse(Self.problem(failure.error)) }
        case .willFetchRecordZoneChanges, .willSendChanges, .didSendChanges: break
        @unknown default: break
        }
    }

    private func sentRecords(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, _ owner: any SyncTransportOwner) {
        if !sent.savedRecords.isEmpty {
            refusal = nil
            owner.transportSaved(sent.savedRecords.map(Self.read))
        }
        var newer: [SyncCloudRecord] = [], missing: [String] = []
        for failure in sent.failedRecordSaves {
            switch failure.error.code {
            case .serverRecordChanged:
                if let record = failure.error.serverRecord { newer.append(Self.read(record)) } else { missing.append(failure.record.recordID.recordName) }
            case .zoneNotFound, .userDeletedZone:
                // It was there before: another Mac deleted the copy, and that hasn't been fetched yet.
                if failure.record.recordChangeTag != nil {
                    return owner.transportCloudIsGone(failure.error.userInfo[CKErrorUserDidResetEncryptedDataKey] == nil ? .deleted : .reset)
                }
                engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
                missing.append(failure.record.recordID.recordName)
            case .unknownItem: missing.append(failure.record.recordID.recordName)
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited, .notAuthenticated, .operationCancelled,
                 .batchRequestFailed:
                break  // the engine tries again by itself
            default:
                Self.log.error("a record wasn't saved: \(failure.error.code.rawValue, privacy: .public)")
                held.insert(failure.record.recordID.recordName)
                refuse(Self.problem(failure.error))
            }
        }
        if !newer.isEmpty { owner.transportFoundNewer(newer) }
        if !missing.isEmpty { owner.transportMissing(missing) }
        if refusal == nil { tell() }
        changesAreWaiting()
    }
}
