//
//  PhoneSync.swift
//  AereBrowserKit
//
//  (iPhone browser) The phone's side of sync, smaller than the Mac's `SyncCenter`: the same ledger, the same records in the person's own iCloud,
//  but only the sidebar. A phone never starts the copy in iCloud: a Mac does, and the phone joins it.
//

import Foundation
import Observation

@MainActor @Observable
public final class PhoneSync {
    public nonisolated enum Trouble: Equatable, Sendable {
        case offline, storageFull, signedOut, notAllowed, otherAccount
        /// The phone's own storage.
        case cannotKeep
        case failed(String)

        init(_ problem: SyncProblem) {
            self = switch problem {
            case .offline: .offline
            case .storageFull: .storageFull
            case .signedOut: .signedOut
            case .notAllowed: .notAllowed
            case .otherAccount: .otherAccount
            case .failed(let why): .failed(why)
            }
        }

        public var words: (title: String, detail: String) {
            switch self {
            case .offline: ("Waiting for the internet", "Your changes are safe on this iPhone and go out when you\u{2019}re back online.")
            case .storageFull: ("Your iCloud storage is full", "Sync is paused. Your changes are safe on this iPhone.")
            case .signedOut: ("You\u{2019}re signed out of iCloud", "Sign in with the Apple Account of your Mac in the Settings app. Everything here stays.")
            case .notAllowed: ("iCloud is off for Aere", "Turn it on in the Settings app, under your name. Everything here stays.")
            case .cannotKeep: ("Aere can\u{2019}t save on this iPhone", "It may be full. Free some space, then open Aere again.")
            case .otherAccount: ("A different Apple Account is signed in", "Turn sync off here and on again to use that one\u{2019}s Spaces.")
            case .failed(let why): (why.hasSuffix(".") ? String(why.dropLast()) : why, "Aere tries again by itself.")
            }
        }
    }

    /// Why it stopped although it was on.
    public nonisolated enum Stopped: String, Sendable {
        case removed, copyDeleted, newPhone

        public var words: String {
            switch self {
            case .removed: "This iPhone was removed on a Mac. Everything on it stays."
            case .copyDeleted: "The copy in iCloud was deleted. Everything on this iPhone stays."
            case .newPhone: "Your things moved to a new iPhone. Turn sync on to go on here."
            }
        }
    }

    /// What is in iCloud, before anything changes here.
    public nonisolated enum Look: Equatable, Sendable {
        case trouble(Trouble)
        /// No Mac has turned sync on.
        case nothing
        case found(spaces: [FoundSpace], tabs: Int, mac: String?)
    }

    public nonisolated struct FoundSpace: Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let tabs: Int
        public let look: PhoneLook
    }

    public private(set) var isOn = false
    /// Everything iCloud had has arrived since the app was opened.
    public private(set) var isUpToDate = false
    public private(set) var trouble: Trouble?
    public private(set) var stopped: Stopped?
    /// Something in iCloud was made by a newer Aere than this one understands. It is left alone.
    public var needsNewerAere: Bool { ledger.records.values.contains { $0.payload.needsNewerAere } }
    /// What still has to go out.
    public var waiting: Int { ledger.records.values.count { $0.needsUpload && $0.kind != .mac } }

    @ObservationIgnored private let transport: any SyncTransport
    @ObservationIgnored private let store: PhoneStore
    @ObservationIgnored private let phoneName: String
    @ObservationIgnored private let machine: String
    @ObservationIgnored private let now: () -> Date
    private var ledger = SyncLedger(mac: "")
    @ObservationIgnored private var id = ""
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var engine: Data?
    @ObservationIgnored private var isConnected = false
    @ObservationIgnored private var isAwake = false
    @ObservationIgnored private var checks = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var found: (account: String, records: [SyncCloudRecord])?

    /// The browser's sidebar, and a way to change it.
    @ObservationIgnored var sidebar: () -> PhoneSidebar = { PhoneSidebar() }
    @ObservationIgnored var setSidebar: (PhoneSidebar) -> Void = { _ in }
    @ObservationIgnored var changeDelay: Duration = .seconds(2)

    private static let parts: Set<SyncPart> = [.sidebar]
    private enum Key { static let isOn = "on", id = "id", account = "account", engine = "engine", machine = "machine", stopped = "stopped" }

    init(transport: any SyncTransport, store: PhoneStore, phoneName: String, machine: String, now: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.store = store
        self.phoneName = SharedSpaceText.line(phoneName, limit: 60).isEmpty ? "iPhone" : SharedSpaceText.line(phoneName, limit: 60)
        self.machine = machine
        self.now = now
        transport.owner = self
    }

    // MARK: The app comes and goes

    /// Goes on from what was kept.
    func resume(_ kept: PhoneStore.Kept?) {
        guard let state = kept?.state else { return }
        func text(_ key: String) -> String? { state[key].map { String(decoding: $0, as: UTF8.self) } }
        stopped = text(Key.stopped).flatMap(Stopped.init(rawValue:))
        guard text(Key.isOn) == "1", let id = text(Key.id), !id.isEmpty else { return }
        // A backup put on another phone: two phones with one id would each take the other's changes for its own.
        guard text(Key.machine) == machine else { return forget(.newPhone) }
        self.id = id
        account = text(Key.account)
        engine = state[Key.engine]
        ledger = SyncLedger(mac: id, records: kept?.records ?? [])
        isOn = true
    }

    public func wake() {
        isAwake = true
        guard isOn else { return }
        noteChanges()
        if isConnected { Task { await transport.syncNow() } } else { Task { await checkAccount() } }
    }

    /// The app leaves the screen. What was just changed gets the time there is to go out.
    public func sleep() async {
        isAwake = false
        retry?.cancel()
        guard isOn else { return }
        pending?.cancel()
        pending = nil
        noteChanges()
        if isConnected, waiting > 0 { await transport.syncNow() }
    }

    // MARK: Turning it on and off

    /// Asks iCloud what is there. Changes nothing.
    public func look() async -> Look {
        found = nil
        // What can't be kept can't be joined either: at the next start it would look new.
        guard !store.isBroken else { return .trouble(.cannotKeep) }
        let account: String
        switch await transport.account() {
        case .failure(let error): return .trouble(Trouble(error.problem))
        case .success(let id): account = id
        }
        let records: [SyncCloudRecord]
        do { records = try await transport.everything() } catch {
            return .trouble((error as? SyncAccountError).map { Trouble($0.problem) } ?? .failed("iCloud isn\u{2019}t answering right now."))
        }
        let ledger = Self.ledger("", records)
        let spaces = ledger.records.values.filter { $0.kind == .space && $0.isAlive }.sorted { ($0.payload["order"] ?? "", $0.name) < ($1.payload["order"] ?? "", $1.name) }
        guard !spaces.isEmpty else { return .nothing }
        found = (account, records)
        let tabs = ledger.records.values.filter { $0.kind == .item && $0.isAlive && $0.payload["type"] == "tab" }
        let last = ledger.records.values.filter { $0.kind != .mac && $0.name != SyncTurn.name }.map(\.payload.lastStamp).max()
        let mac = last.flatMap { ledger.records[SyncKind.mac.recordName($0.mac)]?.payload["name"] }.map { SharedSpaceText.line($0, limit: 60) }
        return .found(spaces: spaces.map { space in
            FoundSpace(id: space.name, name: PhoneSidebar.unique(space.payload["name"], or: "Space", taken: []), tabs: tabs.count { $0.payload["space"] == space.syncID },
                       look: PhoneLook(theme: space.payload["theme"] ?? "", color: space.payload["color"], icon: space.payload["icon"]))
        }, tabs: tabs.count, mac: mac.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Joins what `look` found: what the phone has already is kept beside it. False: something changed since, look again.
    public func turnOn() async -> Bool {
        guard !isOn, !store.isBroken, let found, case .success(found.account) = await transport.account(), !isOn else { return false }
        self.found = nil
        id = UUID().uuidString
        account = found.account
        engine = nil
        trouble = nil
        stopped = nil
        ledger = Self.ledger(id, found.records)
        var sidebar = self.sidebar()
        let removals = SyncJoin.match(sidebar.syncEntities(), in: &ledger, way: .keepBoth, addingOwn: now())
        ledger.settle(now: now())
        sidebar.apply(ledger.plan(Self.parts))
        // Its own untouched "Home" goes, once there is another Space.
        let wasHome = sidebar.current
        sidebar.apply(SyncPlan(removals: removals))
        if sidebar.space(wasHome) == nil { sidebar.go(to: sidebar.spaces[0].id) }
        // A profile only this phone has, and nothing in it: not worth putting on every Mac.
        sidebar.removeProfiles(Set(sidebar.profiles.map(\.id).filter { ledger.record(.profile, id: $0.uuidString) == nil }))
        ledger.didApply(sidebar.syncEntities(), parts: Self.parts)
        isOn = true
        isUpToDate = false
        setSidebar(sidebar)
        store.keep(sidebar, records: ledger.takeUnsaved(), state: [Key.isOn: Data("1".utf8), Key.id: Data(id.utf8), Key.account: Data(found.account.utf8), Key.machine: Data(machine.utf8)],
                   startsOver: true)
        noteChanges()
        connect()
        return true
    }

    /// The phone keeps everything and leaves the list of devices.
    public func turnOff() async {
        guard isOn else { return }
        noteChanges()
        ledger.delete(macRecord, now: now())
        isLeaving = true
        // The person doesn't wait for a bad connection.
        var isTold = !isConnected
        let telling = Task {
            await transport.syncNow()
            isTold = true
        }
        for _ in 0..<50 where !isTold { try? await Task.sleep(for: .milliseconds(100)) }
        telling.cancel()
        isLeaving = false
        if isOn { forget(nil) }
    }

    @ObservationIgnored private var isLeaving = false

    /// As if this phone had never synced. Its Spaces and tabs stay.
    private func forget(_ why: Stopped?) {
        disconnect()
        pending?.cancel()
        pending = nil
        retry?.cancel()
        isOn = false
        isUpToDate = false
        trouble = nil
        stopped = why
        id = ""
        account = nil
        engine = nil
        ledger = SyncLedger(mac: "")
        store.keep(nil, state: why.map { [Key.stopped: Data($0.rawValue.utf8)] } ?? [:], startsOver: true)
    }

    private static func ledger(_ id: String, _ records: [SyncCloudRecord]) -> SyncLedger {
        var ledger = SyncLedger(mac: id)
        for record in records { ledger.merge(name: record.name, payload: record.payload, server: record.server) }
        return ledger
    }

    // MARK: Account

    private func connect() {
        guard isOn, !isConnected, let account else { return }
        isConnected = true
        transport.start(state: engine, account: account)
    }

    private func disconnect() {
        checks += 1
        isConnected = false
        transport.stop()
    }

    /// Nothing of one person's goes to another: the transport runs only after the answer was the account this phone syncs with.
    private func checkAccount() async {
        checks += 1
        let check = checks
        let answer = await transport.account()
        guard isOn, check == checks else { return }
        switch answer {
        case .success(let id) where id == account:
            trouble = nil
            connect()
        case .success:
            disconnect()
            trouble = .otherAccount
        case .failure(let error):
            disconnect()
            trouble = Trouble(error.problem)
            guard error.problem != .signedOut, error.problem != .notAllowed else { return }
            retry?.cancel()
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self, self.isAwake else { return }
                await self.checkAccount()
            }
        }
    }

    // MARK: Changes

    /// The sidebar changed. Told to iCloud a moment later, so that a few changes in a row go together.
    func sidebarChanged() {
        guard isOn, pending == nil else { return }
        pending = Task { [weak self, changeDelay] in
            try? await Task.sleep(for: changeDelay)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.noteChanges()
            if self.isConnected { self.transport.changesAreWaiting() }
        }
    }

    private func noteChanges() {
        guard isOn else { return }
        let sidebar = sidebar()
        ledger.observe(sidebar.syncEntities(), parts: Self.parts, now: now())
        noteThisPhone()
        save(sidebar)
    }

    private func save(_ sidebar: PhoneSidebar? = nil) {
        let records = ledger.takeUnsaved()
        if !records.isEmpty { store.keep(sidebar ?? self.sidebar(), records: records) }
    }

    var macRecord: String { SyncKind.mac.recordName(id) }

    /// "iPhone, last here today at 4:12 PM", on the Macs' list.
    private func noteThisPhone() {
        guard !isLeaving else { return }
        let ms = now().timeIntervalSince1970 * 1000
        let mine = ledger.records[macRecord]
        guard mine?.payload["removed"] != "1" else { return }
        let seen = mine?.payload["seen"].flatMap(Double.init) ?? 0
        guard ms - seen > 1_800_000 || mine?.payload["name"] != phoneName || mine?.payload.isDeleted == true else { return }
        ledger.write(macRecord, ["name": phoneName, "seen": String(Int64(ms))], now: now())
    }

    /// Makes this phone how both sides agreed.
    private func carryOut() {
        guard isOn else { return }
        noteChanges()
        ledger.settle(now: now())
        let plan = ledger.plan(Self.parts)
        if !plan.isEmpty {
            var sidebar = self.sidebar()
            sidebar.apply(plan)
            ledger.didApply(sidebar.syncEntities(), parts: Self.parts)
            setSidebar(sidebar)
            // Both at once: read apart they would look like changes the person made.
            store.keep(sidebar, records: ledger.takeUnsaved())
        }
        noteChanges()
        transport.changesAreWaiting()
        if ledger.records[macRecord]?.payload["removed"] == "1" { forget(.removed) }
    }
}

// MARK: - Transport

extension PhoneSync: SyncTransportOwner {
    func recordsToSend() -> [SyncCloudRecord] {
        guard isOn, isConnected else { return [] }
        return ledger.waiting.compactMap { ledger.records[$0] }.map { SyncCloudRecord(name: $0.name, payload: $0.payload, server: $0.server) }
    }

    func transportReceived(_ records: [SyncCloudRecord]) {
        guard isOn, isConnected else { return }
        // What the person did before these came is theirs, and later than what it answers.
        noteChanges()
        for record in records { ledger.merge(name: record.name, payload: record.payload, server: record.server) }
        save()
    }

    func transportIsUpToDate() {
        guard isOn, isConnected else { return }
        isUpToDate = true
        carryOut()
    }

    func transportSaved(_ records: [SyncCloudRecord]) {
        guard isOn else { return }
        for record in records { if let payload = record.payload { ledger.didSave(name: record.name, sent: payload, server: record.server) } }
        save()
    }

    func transportFoundNewer(_ records: [SyncCloudRecord]) { transportReceived(records) }

    func transportMissing(_ names: [String]) {
        guard isOn else { return }
        names.forEach { ledger.forgetServer(name: $0) }
        save()
        transport.changesAreWaiting()
    }

    /// Without the Macs' turn: every copy in iCloud can have one, so it doesn't tell two copies apart.
    var savedNames: Set<String> { Set(ledger.records.values.filter { $0.server != nil && $0.name != SyncTurn.name }.map(\.name)) }

    func transportState(_ state: Data) {
        guard isOn else { return }
        engine = state
        store.keep(nil, state: [Key.engine: state])
    }

    func transportProblem(_ problem: SyncProblem?) {
        let new = problem.map(Trouble.init)
        if isOn, trouble != new { trouble = new }
    }

    func transportAccountChanged() {
        guard isOn else { return }
        disconnect()
        Task { await checkAccount() }
    }

    func transportCloudIsGone(_ how: SyncCloudGone) {
        guard isOn else { return }
        switch how {
        case .deleted: forget(.copyDeleted)
        case .reset:
            ledger.forgetAllServers()
            save()
            transport.changesAreWaiting()
        }
    }
}
