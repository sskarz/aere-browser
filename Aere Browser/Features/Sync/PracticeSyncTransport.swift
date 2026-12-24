//
//  PracticeSyncTransport.swift
//  Aere Browser
//
//  (Sync) A pretend iCloud for tests and play-tests: two copies of Aere on one Mac that sync through a file.
//  `--sync-practice-cloud=<folder>` turns it on in a Dev build; the app people use ignores it.
//

import Foundation

/// What Apple's servers would hold for one person. In memory, or in a file that several copies of Aere share.
@MainActor
final class PracticeCloud {
    private struct Stored: Codable {
        var payload: Data
        var tag: Int
    }
    private struct Contents: Codable {
        var records: [String: Stored] = [:]
        /// Goes up with every save.
        var tag = 0
        /// Goes up when the copy is deleted.
        var generation = 0
    }

    private var contents = Contents()
    private let file: URL?
    /// No room for another record.
    var isFull = false

    init(file: URL? = nil) {
        self.file = file
        if let file { try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) }
    }

    /// Reads, changes and writes the file while no other copy of Aere can.
    private func change<Answer>(_ body: () -> Answer) -> Answer {
        guard let file else { return body() }
        let lock = open(file.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        flock(lock, LOCK_EX)
        defer { close(lock) }
        contents = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) } ?? Contents()
        let tag = contents.tag, generation = contents.generation
        let answer = body()
        if (contents.tag, contents.generation) != (tag, generation), let data = try? JSONEncoder().encode(contents) { try? data.write(to: file, options: .atomic) }
        return answer
    }

    var generation: Int { change { contents.generation } }

    func changes(since tag: Int) -> (records: [SyncCloudRecord], tag: Int) {
        change {
            (contents.records.filter { $0.value.tag > tag }.sorted { $0.value.tag < $1.value.tag }.map { Self.record($0.key, $0.value) }, contents.tag)
        }
    }

    enum Answer { case saved(SyncCloudRecord), newer(SyncCloudRecord), full }

    /// Like CloudKit: only a change of the version it has is taken.
    func save(_ record: SyncCloudRecord) -> Answer {
        change {
            let mine = record.server.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
            if let stored = contents.records[record.name], stored.tag != mine { return .newer(Self.record(record.name, stored)) }
            if isFull { return .full }
            contents.tag += 1
            let stored = Stored(payload: record.payload?.encoded ?? Data(), tag: contents.tag)
            contents.records[record.name] = stored
            return .saved(Self.record(record.name, stored))
        }
    }

    func deleteAll() {
        change {
            contents.records = [:]
            contents.generation += 1
            contents.tag += 1
        }
    }

    private static func record(_ name: String, _ stored: Stored) -> SyncCloudRecord {
        SyncCloudRecord(name: name, payload: SyncPayload.decode(stored.payload), server: Data(String(stored.tag).utf8))
    }
}

final class PracticeSyncTransport: SyncTransport {
    weak var owner: (any SyncTransportOwner)?
    let cloud: PracticeCloud
    var accountID = "practice"
    var isOffline = false
    var isSignedOut = false
    /// How many records go or come at once.
    var batchSize = 250
    /// (Tests) Changes what arrives before it does: late, twice, in another order.
    var deliver: (([SyncCloudRecord]) -> [SyncCloudRecord])?
    /// (Tests) Nobody says that the copy was deleted and made again; everything is read from the start, as when CloudKit
    /// refuses a change token.
    var onlyTokensRunOut = false
    /// Looks for the other copies' changes this often (nil: only when told to).
    private let interval: TimeInterval?
    private var timer: Timer?
    private var isRunning = false
    private var startedAs = ""
    private var place = Place()

    private struct Place: Codable, Equatable {
        var tag = 0
        var generation: Int?
    }

    init(cloud: PracticeCloud, interval: TimeInterval? = nil) {
        self.cloud = cloud
        self.interval = interval
    }

    func account() async -> Result<String, SyncAccountError> {
        isSignedOut ? .failure(.init(problem: .signedOut)) : isOffline ? .failure(.init(problem: .offline)) : .success(accountID)
    }

    func everything() async throws -> [SyncCloudRecord] {
        if isOffline { throw SyncAccountError(problem: .offline) }
        return cloud.changes(since: 0).records
    }

    func start(state: Data?, account: String) {
        stop()
        isRunning = true
        startedAs = account
        place = state.flatMap { try? JSONDecoder().decode(Place.self, from: $0) } ?? Place()
        guard let interval else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.exchange() }
        }
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }

    func changesAreWaiting() {}
    func syncNow() async { exchange() }

    func deleteEverything() async throws {
        if isOffline { throw SyncAccountError(problem: .offline) }
        stop()
        cloud.deleteAll()
    }

    /// What came, then what waits, and again as long as something was sent: as CloudKit does.
    func exchange() {
        guard isRunning, let owner else { return }
        if isSignedOut || accountID != startedAs { return owner.transportAccountChanged() }
        owner.transportProblem(isOffline ? .offline : nil)
        guard !isOffline else { return }
        for _ in 0..<6 {
            receive()
            guard send() else { return }
        }
    }

    func receive() {
        guard isRunning, let owner else { return }
        let generation = cloud.generation
        if let known = place.generation, known != generation {
            place = Place(tag: 0, generation: generation)
            guard onlyTokensRunOut else { return owner.transportCloudIsGone(.deleted) }
        }
        let news = cloud.changes(since: place.tag)
        if place.tag == 0, owner.isAnotherCopy(Set(news.records.map(\.name)), saved: owner.savedNames) { return owner.transportCloudIsGone(.deleted) }
        let records = deliver?(news.records) ?? news.records
        for start in stride(from: 0, to: records.count, by: batchSize) { owner.transportReceived(Array(records[start..<min(start + batchSize, records.count)])) }
        let new = Place(tag: news.tag, generation: generation)
        if new != place, let data = try? JSONEncoder().encode(new) {
            place = new
            owner.transportState(data)
        }
        owner.transportIsUpToDate()
    }

    /// Sends at most `limit` records (a connection that is lost half way).
    @discardableResult
    func send(limit: Int = .max) -> Bool {
        guard isRunning, let owner else { return false }
        var saved: [SyncCloudRecord] = [], newer: [SyncCloudRecord] = []
        var isFull = false
        owner.transportWillSend()
        sending: for record in owner.recordsToSend().prefix(limit) {
            switch cloud.save(record) {
            case .saved(let record): saved.append(record)
            case .newer(let record):
                newer.append(record)
                // The rest of the batch isn't taken either.
                if record.name == SyncTurn.name { break sending }
            case .full: isFull = true
            }
        }
        if !saved.isEmpty { owner.transportSaved(saved) }
        if !newer.isEmpty { owner.transportFoundNewer(newer) }
        if isFull { owner.transportProblem(.storageFull) }
        return !saved.isEmpty
    }
}
