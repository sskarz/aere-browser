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

import AppKit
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

    /// This copy of Aere was signed for iCloud.
    static let isAvailable: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String]
        else { return false }
        return containers.contains(containerID)
    }()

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
    /// The engine read the zone to its end this time. A round of it often asks iCloud nothing at all (see `readZone`).
    private var didEngineRead = false
    /// The engine's own state and how far `readZone` has read, kept together between launches.
    private var kept = Kept()
    /// Conflicts in a row that were asked about at once.
    private var conflicts = 0

    nonisolated private struct Kept: Codable {
        var engine: CKSyncEngine.State.Serialization?
        var token: Data?
    }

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
        kept = state.flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept()
        let engine = CKSyncEngine(CKSyncEngine.Configuration(database: database, stateSerialization: kept.engine, delegate: self))
        self.engine = engine
        if kept.engine == nil { engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))]) }
        // iCloud's word that another Mac changed something comes as a push, and an app has to ask macOS for those itself (Apple's
        // QA1917). They are silent, so nobody is asked for permission. The Mac that made a change doesn't get one.
        NSApp?.registerForRemoteNotifications()
        changesAreWaiting()
        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] path in
            let isOffline = path.status == .unsatisfied
            Task { @MainActor in self?.networkChanged(isOffline: isOffline) }
        }
        network.start(queue: .global(qos: .utility))
        self.network = network
        // The engine asks when macOS finds it convenient, which can be a long time.
        syncSoon()
    }

    /// Never awaited, and not part of the task that asks: the engine may not be asked for anything from inside one of its events.
    private func syncSoon() {
        Task.detached { @MainActor [weak self] in await self?.syncNow() }
    }

    func stop() {
        engine = nil
        network?.cancel()
        network = nil
        isOffline = false
        refusal = nil
        held = []
        didEngineRead = false
        kept = Kept()
        conflicts = 0
    }

    private func networkChanged(isOffline: Bool) {
        guard engine != nil, isOffline != self.isOffline else { return }
        self.isOffline = isOffline
        tell()
        if !isOffline { syncSoon() }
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
            try await readZone(engine)
            changesAreWaiting()
            try await engine.sendChanges()
            // The first round just made the zone. From here on it is known, so it can be missed when another Mac deletes it.
            if kept.token == nil { try await readZone(engine) }
        } catch is CancellationError {
        } catch {
            guard self.engine === engine else { return }
            Self.log.error("sync now failed: \(String(describing: (error as? CKError)?.code.rawValue), privacy: .public)")
            refuse(Self.problem(error))
        }
        if self.engine === engine { tell() }
    }

    /// What changed in iCloud since the last time, asked for directly. `CKSyncEngine.fetchChanges` only asks when a push or its own
    /// coming-to-the-front told it that there is something: after a launch, or while Aere stays in front, it returns at once
    /// and nothing says so. What the engine has already brought comes a second time here, which changes nothing.
    private func readZone(_ engine: CKSyncEngine) async throws {
        guard self.engine === engine else { return }
        var token = kept.token.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        let wasKnown = token != nil
        var records: [SyncCloudRecord] = [], gone: [String] = []
        do {
            while true {
                let page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token)
                for change in page.modificationResultsByID.values { records.append(Self.read(try change.get().record)) }
                gone += page.deletions.map(\.recordID.recordName)
                token = page.changeToken
                if !page.moreComing { break }
            }
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
            guard self.engine === engine, let owner else { return }
            // Never seen: it isn't made yet, and there is nothing to read.
            guard wasKnown else { return owner.transportIsUpToDate() }
            return zoneIsGone(error.userInfo[CKErrorUserDidResetEncryptedDataKey] == nil ? .deleted : .reset, owner)
        } catch let error as CKError where error.code == .changeTokenExpired && wasKnown {
            guard self.engine === engine else { return }
            kept.token = nil
            return try await readZone(engine)
        }
        guard self.engine === engine, let owner else { return }
        if !records.isEmpty { owner.transportReceived(records) }
        if !gone.isEmpty { owner.transportMissing(gone) }
        if let token, let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true), data != kept.token {
            kept.token = data
            keep()
        }
        owner.transportIsUpToDate()
    }

    private func zoneIsGone(_ how: SyncCloudGone, _ owner: any SyncTransportOwner) {
        // The next zone is another one, read from its start.
        kept.token = nil
        keep()
        owner.transportCloudIsGone(how)
    }

    private func keep() {
        if let data = try? JSONEncoder().encode(kept) { owner?.transportState(data) }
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
            kept.engine = update.stateSerialization
            keep()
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
                zoneIsGone(deletion.reason == .encryptedDataReset ? .reset : .deleted, owner)
            }
        case .fetchedRecordZoneChanges(let changes):
            owner.transportReceived(changes.modifications.map { Self.read($0.record) })
            // Aere marks a record as deleted and keeps it, so nothing deletes one. If something did, this Mac's goes back.
            let gone = changes.deletions.map(\.recordID.recordName)
            if !gone.isEmpty { owner.transportMissing(gone) }
        case .willFetchChanges: didEngineRead = false
        case .didFetchRecordZoneChanges(let fetched):
            if fetched.zoneID.zoneName == Self.zoneID.zoneName { didEngineRead = fetched.error == nil }
        case .didFetchChanges:
            if didEngineRead { owner.transportIsUpToDate() }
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
                    return zoneIsGone(failure.error.userInfo[CKErrorUserDidResetEncryptedDataKey] == nil ? .deleted : .reset, owner)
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
        // What both sides agreed on goes out, and what else the other Mac did comes in, now and not at the next look.
        if newer.isEmpty {
            conflicts = 0
        } else if conflicts < 5 {
            conflicts += 1
            syncSoon()
        }
    }
}
