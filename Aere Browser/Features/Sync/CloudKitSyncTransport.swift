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

#if os(macOS)
import AppKit
#else
import UIKit
#endif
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
    /// The engine read the zone to its end this time. A round of it often asks iCloud nothing at all (see `readZone`).
    private var didEngineRead = false
    /// The engine's own state and how far `readZone` has read, kept together between launches.
    private var kept = Kept()
    /// Conflicts in a row that were asked about at once.
    private var conflicts = 0
    /// Rounds in a row that failed.
    private var failures = 0
    private var round: Task<Void, Never>?
    private var asksAgain = false
    /// A round is asking what is new, and sends right after.
    private var isAsking = false
    /// A round is sending. The engine also sends by itself, at once after a launch; without having read the zone before, that
    /// could put this Mac's things into a copy that another Mac made anew.
    private var isSending = false
    /// This round has read the zone, and it is the copy this Mac belongs to.
    private var didRead = false
    /// Goes up when a round is left to end by itself, because sync stopped.
    private var roundNumber = 0
    private var later: Task<Void, Never>?
    /// Goes up when the zone is gone: what was still being read is from the old one.
    private var zonesGone = 0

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
        // `networkFailure` is a connection on which iCloud doesn't answer (a time-out).
        case .networkUnavailable: .offline
        case .quotaExceeded: .storageFull
        case .notAuthenticated: .signedOut
        case .permissionFailure, .managedAccountRestricted: .notAllowed
        case .partialFailure:
            (error as? CKError)?.partialErrorsByItemID?.values.first.map(problem) ?? .failed("iCloud couldn’t save everything.")
        default: .failed("iCloud isn’t answering right now.")
        }
    }

    // MARK: Without the engine

    /// Someone waits for this one. The first request sometimes gets no answer for a whole minute, while the next is answered at
    /// once (seen twice on 2026-12-23), so the first is given 12 seconds without an answer and is then asked again.
    func everything() async throws -> [SyncCloudRecord] {
        do { return try await everything(patience: 12) } catch let error as CKError where error.code == .networkFailure {
            return try await everything(patience: 60)
        }
    }

    private func everything(patience: TimeInterval) async throws -> [SyncCloudRecord] {
        let configuration = CKOperation.Configuration()
        configuration.timeoutIntervalForRequest = patience
        configuration.qualityOfService = .userInitiated
        var result: [SyncCloudRecord] = []
        var token: CKServerChangeToken?
        do {
            while true {
                let from = token
                let page = try await database.configuredWith(configuration: configuration) {
                    try await $0.recordZoneChanges(inZoneWith: Self.zoneID, since: from)
                }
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
        #if os(macOS)
        NSApp?.registerForRemoteNotifications()
        #else
        UIApplication.shared.registerForRemoteNotifications()
        #endif
        listWaiting()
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

    private func syncSoon() { Task { await syncNow() } }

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
        failures = 0
        later?.cancel()
        later = nil
        // A request can hang for a minute; the next start doesn't wait for it.
        round?.cancel()
        round = nil
        roundNumber += 1
        asksAgain = false
        isAsking = false
        isSending = false
    }

    private func networkChanged(isOffline: Bool) {
        guard engine != nil, isOffline != self.isOffline else { return }
        self.isOffline = isOffline
        // What was asked without a connection says nothing about iCloud.
        if case .failed = refusal { refusal = nil }
        failures = 0
        later?.cancel()
        later = nil
        tell()
        if !isOffline { syncSoon() }
    }

    private func tell() { owner?.transportProblem(isOffline ? .offline : refusal) }

    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: Self.zoneID) }

    func changesAreWaiting() {
        if listWaiting(), !isAsking { syncSoon() }
    }

    /// Tells the engine what waits. True: something new does.
    @discardableResult
    private func listWaiting() -> Bool {
        guard let engine, let owner else { return false }
        let known = Set(engine.state.pendingRecordZoneChanges)
        let new = owner.recordsToSend().filter { !held.contains($0.name) }.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(recordID($0.name)) }.filter { !known.contains($0) }
        if !new.isEmpty { engine.state.add(pendingRecordZoneChanges: new) }
        return !new.isEmpty
    }

    /// One round at a time. Asked for again during one, another follows it, and the caller waits for that too.
    func syncNow() async {
        if let round {
            asksAgain = true
            return await round.value
        }
        // What was refused is tried once in a row of rounds. In the next one it would take its whole batch with it again.
        held = []
        // Not part of the task that asks: the engine may not be asked for anything from inside one of its own events.
        let number = roundNumber
        let round = Task.detached { @MainActor [weak self] in
            repeat {
                self?.asksAgain = false
                await self?.goRound()
                guard self?.roundNumber == number else { return }
            } while self?.asksAgain == true
            self?.round = nil
        }
        self.round = round
        await round.value
    }

    private func goRound() async {
        guard let engine else { return }
        if held.isEmpty { refusal = nil }
        var failure: (any Error)?
        isAsking = true
        didRead = false
        do { try await engine.fetchChanges() } catch { failure = error }
        guard self.engine === engine else { return }
        do { try await readZone(engine) } catch { failure = failure ?? error }
        guard self.engine === engine else { return }
        listWaiting()
        isAsking = false
        if didRead {
            isSending = true
            do { try await engine.sendChanges() } catch let error as CKError where error.code == .partialFailure {
                // Single records: `sentRecords` has dealt with each of them.
            } catch { failure = failure ?? error }
            guard self.engine === engine else { return }
            isSending = false
        }
        // The first round just made the zone. From here on it is known, so it can be missed when another Mac deletes it.
        if failure == nil, didRead, kept.token == nil {
            do { try await readZone(engine) } catch { failure = error }
        }
        guard self.engine === engine else { return }
        guard let error = failure else {
            failures = 0
            later?.cancel()
            later = nil
            return tell()
        }
        Self.log.error("sync now failed: \(String(describing: (error as? CKError)?.code.rawValue), privacy: .public)")
        if error is CancellationError { tell() } else { refuse(Self.problem(error)) }
        tryLater(engine)
    }

    /// iCloud didn't answer although there is a connection: again in 45 seconds, then after twice as long, up to 12 minutes.
    /// A round in between, for something that was changed, doesn't put off the one that is planned.
    private func tryLater(_ engine: CKSyncEngine) {
        guard later == nil else { return }
        let delay = min(45 << min(failures, 4), 720)
        failures += 1
        guard !isOffline else { return }
        later = Task.detached { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.engine === engine else { return }
            self.later = nil
            await self.syncNow()
        }
    }

    /// The engine looks after its account itself; asking the database directly goes to whoever is signed in at that moment.
    private func isSameAccount() async throws -> Bool { Self.account(try await container.userRecordID()) == account }

    /// What changed in iCloud since the last time, asked for directly. `CKSyncEngine.fetchChanges` only asks when a push or its own
    /// coming-to-the-front told it that there is something: after a launch, or while Aere stays in front, it returns at once
    /// and nothing says so. What the engine has already brought comes a second time here, which changes nothing.
    private func readZone(_ engine: CKSyncEngine) async throws {
        guard self.engine === engine, let owner else { return }
        let zone = zonesGone, wasKnown = isKnown, saved = owner.savedNames
        var token = kept.token.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        var isWhole = token == nil
        var records: [SyncCloudRecord] = [], gone: [String] = [], names: Set<String> = []
        var unreadable: (any Error)?, end: SyncCloudGone?, isMissing = false
        func isCurrent() -> Bool { self.engine === engine && zonesGone == zone }
        guard try await isSameAccount() else { return accountChanged(engine) }
        reading: while true {
            do {
                let page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token)
                for (id, change) in page.modificationResultsByID {
                    names.insert(id.recordName)
                    do { records.append(Self.read(try change.get().record)) } catch { unreadable = error }
                }
                gone += page.deletions.map(\.recordID.recordName)
                token = page.changeToken
                if !page.moreComing { break }
            } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
                // Never seen: it isn't made yet, and there is nothing to read.
                if wasKnown { end = error.userInfo[CKErrorUserDidResetEncryptedDataKey] == nil ? .deleted : .reset } else { isMissing = true }
                break reading
            } catch let error as CKError where error.code == .changeTokenExpired && !isWhole {
                // Too long ago, or the zone was deleted and made again meanwhile. From the start.
                token = nil
                isWhole = true
                records = []
                gone = []
                names = []
                unreadable = nil
            }
        }
        guard isCurrent() else { return }
        guard try await isSameAccount() else { return accountChanged(engine) }
        guard isCurrent() else { return }
        if let end { return zoneIsGone(end, owner) }
        // Before anything of it is taken in.
        if isWhole, !isMissing, owner.isAnotherCopy(names, saved: saved) { return zoneIsGone(.deleted, owner) }
        if isWhole, !isMissing { gone = saved.union([SyncTurn.name]).subtracting(names).sorted() }
        if !isMissing {
            if !records.isEmpty { owner.transportReceived(records) }
            if !gone.isEmpty { owner.transportMissing(gone) }
            didRead = true
            if let unreadable {
                // What could be read counts. The same part is read again next time, and the page says that something is wrong.
                owner.transportIsUpToDate()
                throw unreadable
            }
            if let token, let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true), data != kept.token {
                kept.token = data
                keep()
            }
        }
        didRead = true
        owner.transportIsUpToDate()
    }

    private func accountChanged(_ engine: CKSyncEngine) {
        if self.engine === engine { owner?.transportAccountChanged() }
    }

    /// Aere's zone was in this person's iCloud before.
    private var isKnown: Bool { kept.token != nil || owner?.savedNames.isEmpty == false }

    private func zoneIsGone(_ how: SyncCloudGone, _ owner: any SyncTransportOwner) {
        // The next zone is another one, read from its start.
        lookAtZoneAnew()
        owner.transportCloudIsGone(how)
        if how == .reset { syncSoon() }
    }

    /// Nothing more goes out before the zone was read from its start.
    private func lookAtZoneAnew() {
        zonesGone += 1
        isSending = false
        kept.token = nil
        keep()
    }

    private func keep() {
        if let data = try? JSONEncoder().encode(kept) { owner?.transportState(data) }
    }

    private func refuse(_ problem: SyncProblem) {
        // No connection at all is the network monitor's to say; it also says when that is over. With one, iCloud didn't answer.
        refusal = problem == .offline ? .failed("iCloud isn’t answering right now.") : problem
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
        guard isSending else {
            // The engine's own idea. The round reads first. After one that failed, the next is planned already (`tryLater`).
            // What iCloud wouldn't take isn't a reason for one: the engine would ask for it again and again.
            let names = Set(owner.recordsToSend().map(\.name)).subtracting(held)
            let pending = syncEngine.state.pendingRecordZoneChanges
            let stale = pending.filter { if case .saveRecord(let id) = $0 { !names.contains(id.recordName) } else { true } }
            if !stale.isEmpty { syncEngine.state.remove(pendingRecordZoneChanges: stale) }
            if stale.count < pending.count, !isAsking, failures == 0 { syncSoon() }
            return nil
        }
        // Not when nothing else can go: the engine asks for batches until there is none.
        let sendable = Set(owner.recordsToSend().map(\.name)).subtracting(held).subtracting([SyncTurn.name])
        if syncEngine.state.pendingRecordZoneChanges.contains(where: { if case .saveRecord(let id) = $0 { sendable.contains(id.recordName) } else { false } }) {
            owner.transportWillSend()
        }
        let waiting = Dictionary(owner.recordsToSend().enumerated().map { ($1.name, (place: $0, record: $1)) }, uniquingKeysWith: { a, _ in a })
        var changes: [(place: Int, change: CKSyncEngine.PendingRecordZoneChange)] = []
        var stale: [CKSyncEngine.PendingRecordZoneChange] = []
        let isInTurn = waiting[SyncTurn.name] != nil
        // iCloud wouldn't take that this Mac has the turn, so nothing else goes either.
        if isInTurn, held.contains(SyncTurn.name) { return nil }
        if isInTurn { syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID(SyncTurn.name))]) }
        for change in syncEngine.state.pendingRecordZoneChanges where context.options.scope.contains(change) {
            guard case .saveRecord(let id) = change, !held.contains(id.recordName), let place = waiting[id.recordName]?.place else {
                stale.append(change)
                continue
            }
            changes.append((place, change))
        }
        syncEngine.state.remove(pendingRecordZoneChanges: stale)
        // The owner's order: a Space before its tabs, a deleted Space after them.
        var batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes.sorted { $0.place < $1.place }.map(\.change)) { id in
            waiting[id.recordName].flatMap { Self.write($0.record, id: id) }
        }
        batch?.atomicByZone = isInTurn
        return batch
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
                if deletion.reason == .encryptedDataReset, isKnown {
                    zoneIsGone(.reset, owner)
                } else {
                    // It may be the deletion before this Mac turned sync on again, which a new engine is told about first. So the
                    // zone is looked at, from its start, and that says what is there.
                    lookAtZoneAnew()
                    syncSoon()
                }
            }
        case .fetchedRecordZoneChanges(let changes):
            // Alerts for the person's phones lie in a zone beside it (`RemoteAlertCloud`).
            let name = Self.zoneID.zoneName
            owner.transportReceived(changes.modifications.map(\.record).filter { $0.recordID.zoneID.zoneName == name }.map(Self.read))
            // Aere marks a record as deleted and keeps it, so nothing deletes one. If something did, this Mac's goes back.
            let gone = changes.deletions.map(\.recordID).filter { $0.zoneID.zoneName == name }.map(\.recordName)
            if !gone.isEmpty { owner.transportMissing(gone) }
        case .willFetchChanges: didEngineRead = false
        case .didFetchRecordZoneChanges(let fetched):
            if fetched.zoneID.zoneName == Self.zoneID.zoneName { didEngineRead = fetched.error == nil }
        case .didFetchChanges:
            // Whether it is still the same copy is for `readZone` to say, before anything is carried out.
            if didEngineRead, !isAsking { syncSoon() }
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
        let isFull = sent.failedRecordSaves.contains { $0.error.code == .quotaExceeded }
        for failure in sent.failedRecordSaves {
            switch failure.error.code {
            case .batchRequestFailed where isFull: held.insert(failure.record.recordID.recordName)
            case .serverRecordChanged:
                if let record = failure.error.serverRecord { newer.append(Self.read(record)) } else { missing.append(failure.record.recordID.recordName) }
            case .zoneNotFound, .userDeletedZone:
                // It was there before: another Mac deleted the copy, and that hasn't been fetched yet.
                if failure.record.recordChangeTag != nil || isKnown {
                    return zoneIsGone(failure.error.userInfo[CKErrorUserDidResetEncryptedDataKey] == nil ? .deleted : .reset, owner)
                }
                engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
                missing.append(failure.record.recordID.recordName)
            case .unknownItem where failure.record.recordChangeTag != nil:
                // It was there. Nothing deletes a record, so this may be a copy made anew since the zone was read: that is for
                // `readZone` to say, which also finds out what is really missing.
                lookAtZoneAnew()
                syncSoon()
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
