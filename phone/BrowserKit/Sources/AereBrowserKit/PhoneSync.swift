//
//  PhoneSync.swift
//  AereBrowserKit
//
//  (iPhone browser) The phone's side of sync, smaller than the Mac's `SyncCenter`: the same ledger, the same records in the person's own iCloud,
//  but only the sidebar and what was chosen for all devices (`PhoneChoices`). A phone never starts the copy in iCloud: a Mac does, and the phone joins it.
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
    /// What only this phone has, of what syncs.
    public nonisolated struct Own: Equatable, Sendable {
        public var tabs = 0
        public var folders = 0
        public var spaces: [String] = []
        public var searches = 0
        public var paths = 0
        public var isEmpty: Bool { self == Own() }
        /// "2 pinned tabs, 1 folder and the Space Therapy"
        public var words: String {
            func count(_ number: Int, _ one: String, _ many: String? = nil) -> String? { number == 0 ? nil : "\(number) \(number == 1 ? one : many ?? one + "s")" }
            let names = spaces.isEmpty ? nil : spaces.count > 2 ? "\(spaces.count) Spaces" : "the Space\(spaces.count == 1 ? "" : "s") \(spaces.joined(separator: " and "))"
            let all = [count(tabs, "pinned tab"), count(folders, "folder"), count(searches, "site search", "site searches"), count(paths, "Flight Path"), names].compactMap { $0 }
            return all.count < 2 ? all.first ?? "" : all.dropLast().joined(separator: ", ") + " and " + all[all.count - 1]
        }
    }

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
    /// Pinned here and not in iCloud, as `look` found it: it would go to every Mac.
    public private(set) var own = Own()
    /// What is open on the person's other devices.
    private(set) var others: [SyncTabDevice] = []
    /// The words that search a site.
    var searches: [SiteSearchEngine] { sidebar().choices.searches }
    /// Whether what is open here is shown on the others, and theirs here.
    public private(set) var sharesTabs = true
    /// Whether the search engine, the words for sites and the Flight Paths are the same here as on the Macs.
    public private(set) var sharesChoices = true
    /// The switch was just turned on: what is here meets what is in iCloud before anything goes out.
    @ObservationIgnored private var isMeeting = false
    /// A Space with pinned tabs that another device deleted. It can be put back.
    public nonisolated struct DeletedSpace: Codable, Equatable, Sendable {
        public let name: String, device: String, tabs: Int
        /// (Nil: written by an older Aere.)
        public let notes: Int?
        let record: String
    }
    /// Until the person answered, also after the app was closed.
    public private(set) var deletedSpaces: [DeletedSpace] = []
    /// What still has to go out.
    public var waiting: Int { ledger.records.values.count { $0.needsUpload && $0.kind != .mac } }

    @ObservationIgnored private let transport: any SyncTransport
    @ObservationIgnored private let store: PhoneStore
    @ObservationIgnored private let phoneName: String
    @ObservationIgnored private let machine: () -> String
    @ObservationIgnored private let now: () -> Date
    private var ledger = SyncLedger(mac: "")
    @ObservationIgnored private var id = ""
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var engine: Data?
    /// The phone sync was turned on on.
    @ObservationIgnored private var joinedOn = ""
    /// What the things here are called in iCloud, where that is another name: kept when sync is turned off, for the next time.
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var isConnected = false
    @ObservationIgnored private var isAwake = false
    @ObservationIgnored private var checks = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var found: (account: String, records: [SyncCloudRecord])?
    @ObservationIgnored private var tabSender = SyncTabSender()
    @ObservationIgnored private var tabReader = SyncTabReader()
    @ObservationIgnored private var tabsLater: Task<Void, Never>?

    /// The browser's sidebar, and a way to change it.
    @ObservationIgnored var sidebar: () -> PhoneSidebar = { PhoneSidebar() }
    @ObservationIgnored var setSidebar: (PhoneSidebar) -> Void = { _ in }
    @ObservationIgnored var shelf: () -> PhoneShelf = { PhoneShelf() }
    @ObservationIgnored var setShelf: (PhoneShelf) -> Void = { _ in }
    /// What is being typed is written down (`PhoneBrowser.unwritten`).
    @ObservationIgnored var writeAll: () -> Void = {}
    @ObservationIgnored var changeDelay: Duration = .seconds(2)

    private var parts: Set<SyncPart> { sharesChoices && !isMeeting ? [.sidebar, .choices] : [.sidebar] }
    private enum Key { static let isOn = "on", id = "id", account = "account", engine = "engine", machine = "machine", stopped = "stopped", names = "names", noTabs = "noTabs", noChoices = "noChoices", meeting = "meeting", deleted = "deleted" }
    private static let yes = Data("1".utf8)
    static let meetingKey = Key.meeting

    init(transport: any SyncTransport, store: PhoneStore, phoneName: String, machine: @escaping () -> String, now: @escaping () -> Date = Date.init) {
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
        names = state[Key.names].flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        sharesTabs = state[Key.noTabs] == nil
        sharesChoices = state[Key.noChoices] == nil
        isMeeting = state[Key.meeting] != nil
        guard text(Key.isOn) == "1", let id = text(Key.id), !id.isEmpty else { return }
        joinedOn = text(Key.machine) ?? ""
        ledger = SyncLedger(mac: id, records: kept?.records ?? [])
        guard isSamePhone else { return forget(.newPhone) }
        self.id = id
        account = text(Key.account)
        engine = state[Key.engine]
        deletedSpaces = state[Key.deleted].flatMap { try? JSONDecoder().decode([DeletedSpace].self, from: $0) } ?? []
        isOn = true
    }

    /// A backup put on another phone: two phones with one id would each take the other's changes for its own. iOS doesn't say which phone it is
    /// before the first unlock after a restart: then it is asked again the next time.
    private var isSamePhone: Bool {
        let machine = machine()
        return machine.isEmpty || machine == joinedOn
    }

    public func wake() {
        isAwake = true
        guard isOn else { return }
        guard isSamePhone else { return forget(.newPhone) }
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
        noteChanges(.leaving)
        if isConnected, waiting > 0 || ledger.records[macRecord]?.needsUpload == true { await transport.syncNow() }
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
        own = things(notIn: ledger)
        let tabs = ledger.records.values.filter { $0.kind == .item && $0.isAlive && $0.payload["type"] == "tab" }
        // Whoever wrote last and is still there. Not this phone, from when sync was on here before.
        let others = Set(ledger.records.values.filter { $0.kind == .mac && $0.isAlive && $0.payload["name"] != phoneName }.map(\.name))
        let last = ledger.records.values.filter { $0.kind != .mac && $0.name != SyncTurn.name }.map(\.payload.lastStamp).filter { others.contains(SyncKind.mac.recordName($0.mac)) }.max()
        let mac = last.flatMap { ledger.records[SyncKind.mac.recordName($0.mac)]?.payload["name"] }.map { SharedSpaceText.line($0, limit: 60) }
        return .found(spaces: spaces.map { space in
            FoundSpace(id: space.name, name: PhoneSidebar.unique(space.payload["name"], or: "Space", taken: []), tabs: tabs.count { $0.payload["space"] == space.syncID },
                       look: PhoneLook(theme: space.payload["theme"] ?? "", color: space.payload["color"], icon: space.payload["icon"]))
        }, tabs: tabs.count, mac: mac.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The same things as before sync was turned off, whatever they are called now. A Space that was deleted meanwhile, with nothing pinned in
    /// it here, goes here too: answered.
    private func matchNames(_ entities: inout [SyncEntity], in ledger: inout SyncLedger) -> [SyncPlan.Removal] {
        var gone: [SyncPlan.Removal] = []
        let used = Set(entities.compactMap { $0.kind == .item ? $0["space"] : nil })
        entities.removeAll { entity in
            guard let name = names[entity.id], let record = ledger.records[name], record.kind == entity.kind, !record.isHere else { return false }
            if record.isAlive { ledger.match(entity, with: name) } else {
                guard entity.kind == .space && !used.contains(entity.id) || entity.kind.part == .choices else { return false }
                gone.append(SyncPlan.Removal(kind: entity.kind, id: entity.id))
            }
            return true
        }
        return gone
    }

    /// Everything here that this phone syncs.
    /// (Not the Reading List, highlights and notes: those are always put together.)
    private func things(_ sidebar: PhoneSidebar) -> [SyncEntity] { sidebar.syncEntities().filter { $0.kind.part == .sidebar || $0.kind.part == .choices && sharesChoices } }

    /// What has something to say to the others. A choice nobody made here has not: a Mac may start to sync its own only later, and would take this phone's.
    private func spoken(_ sidebar: PhoneSidebar) -> [SyncEntity] { sidebar.syncEntities().filter { !sidebar.choices.isUntouched($0) || ledger.record($0.kind, id: $0.id)?.isHere == true } + shelf().syncEntities() }

    private func things(notIn ledger: SyncLedger) -> Own {
        var ledger = ledger, entities = things(sidebar())
        _ = matchNames(&entities, in: &ledger)
        _ = SyncJoin.match(entities, in: &ledger, way: .keepBoth)
        var own = Own()
        for entity in entities where !entity.isShipped && ledger.record(entity.kind, id: entity.id)?.isHere != true {
            // Deleted on a Mac meanwhile: it goes here too, whatever is answered.
            if ledger.records[entity.kind.recordName(entity.id)]?.payload.isDeleted == true { continue }
            switch entity.kind {
            case .space: own.spaces.append(entity["name"] ?? "Space")
            case .item: if entity["type"] == "folder" { own.folders += 1 } else { own.tabs += 1 }
            case .keyword: own.searches += 1
            case .route: own.paths += 1
            default: break
            }
        }
        return own
    }

    /// Joins what `look` found. False: something changed since, look again. `keepsOwn`: what the phone has pinned goes to the Macs too. Or else it
    /// makes room for what is in iCloud, and only what is open in Today stays.
    public func turnOn(keepsOwn: Bool = true) async -> Bool {
        let machine = machine()
        guard !isOn, !store.isBroken, !machine.isEmpty, let found, case .success(found.account) = await transport.account(), !isOn else { return false }
        writeAll()
        self.found = nil
        id = UUID().uuidString
        account = found.account
        engine = nil
        trouble = nil
        stopped = nil
        isMeeting = !sharesChoices
        ledger = Self.ledger(id, found.records)
        let old = self.sidebar()
        var sidebar = old, shelf = self.shelf()
        if !keepsOwn { sidebar = old.startingOver(sharesChoices: sharesChoices) }
        // (Nothing that was written goes, whatever was answered.)
        var entities = things(sidebar) + shelf.syncEntities()
        // It was here before: a Space that got another name since is still the same one.
        let gone = matchNames(&entities, in: &ledger)
        let removals = SyncJoin.match(entities, in: &ledger, way: .keepBoth, addingOwn: now()) + gone
        ledger.settle(now: now())
        let plan = ledger.plan(parts)
        sidebar.apply(plan)
        shelf.apply(plan)
        // Its own untouched "Home" goes, once there is another Space.
        let wasHome = sidebar.current
        sidebar.apply(SyncPlan(removals: removals))
        if sidebar.space(wasHome) == nil { sidebar.go(to: sidebar.spaces[0].id) }
        // A profile only this phone has, and nothing in it: not worth putting on every Mac.
        if !keepsOwn { sidebar.bringLocal(of: old, names: names) }
        sidebar.removeProfiles(Set(sidebar.profiles.map(\.id).filter { ledger.record(.profile, id: $0.uuidString) == nil }))
        ledger.didApply(sidebar.syncEntities() + shelf.syncEntities(), parts: parts)
        keepSpared(in: &shelf)
        shelf.moveIn(to: sidebar.space.profile, unlessIn: Set(sidebar.profiles.map(\.id)))
        isOn = true
        isUpToDate = false
        joinedOn = machine
        names = [:]
        self.own = Own()
        setSidebar(sidebar)
        setShelf(shelf)
        store.keep(sidebar, shelf: shelf, records: ledger.takeUnsaved(), state: [Key.isOn: Self.yes, Key.id: Data(id.utf8), Key.account: Data(found.account.utf8), Key.machine: Data(machine.utf8),
                                                                   Key.noTabs: sharesTabs ? nil : Self.yes, Key.noChoices: sharesChoices ? nil : Self.yes, Key.meeting: isMeeting ? Self.yes : nil], startsOver: true)
        noteChanges()
        connect()
        return true
    }

    /// The phone keeps everything and leaves the list of devices.
    public func turnOff() async {
        guard isOn else { return }
        noteChanges()
        ledger.clearTabs(of: macRecord, now: now())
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
        tabsLater?.cancel()
        for record in ledger.records.values where record.isHere && record.localID != record.syncID { names[record.localID] = record.name }
        isOn = false
        isUpToDate = false
        trouble = nil
        stopped = why
        id = ""
        account = nil
        engine = nil
        ledger = SyncLedger(mac: "")
        others = []
        isMeeting = false
        deletedSpaces = []
        var state: [String: Data?] = [:]
        if !sharesTabs { state[Key.noTabs] = Self.yes }
        if !sharesChoices { state[Key.noChoices] = Self.yes }
        if let why { state[Key.stopped] = Data(why.rawValue.utf8) }
        if !names.isEmpty, let data = try? JSONEncoder().encode(names) { state[Key.names] = data }
        store.keep(nil, state: state, startsOver: true)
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

    private func noteChanges(_ moment: SyncTabSender.Moment = .inFront) {
        guard isOn else { return }
        let sidebar = sidebar()
        ledger.observe(spoken(sidebar), parts: parts, now: now())
        noteThisPhone()
        noteTabs(sidebar, moment)
        save(sidebar)
    }

    private func save(_ sidebar: PhoneSidebar? = nil) {
        var shelf = self.shelf()
        keepSpared(in: &shelf)
        let records = ledger.takeUnsaved()
        if !records.isEmpty { store.keep(sidebar ?? self.sidebar(), shelf: shelf, records: records) }
    }

    /// The other version of a note that was changed on two devices at once is a note of its own, written down together with what the ledger knows.
    private func keepSpared(in shelf: inout PhoneShelf) {
        let spared = ledger.takeSpared()
        guard !spared.isEmpty else { return }
        spared.forEach { shelf.put($0) }
        setShelf(shelf)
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

    /// What is open here for the others, and what is open there.
    private func noteTabs(_ sidebar: PhoneSidebar, _ moment: SyncTabSender.Moment) {
        guard !isLeaving else { return }
        tabsLater?.cancel()
        let due = tabSender.note(sharesTabs ? sidebar.openTabs : nil, as: macRecord, kind: .phone, in: &ledger, moment, now: now())
        tabsLater = due.map { due in
            Task { [weak self, wait = due.timeIntervalSince(now())] in
                try? await Task.sleep(for: .seconds(max(wait, 0)))
                guard !Task.isCancelled, let self, self.isAwake else { return }
                self.noteChanges()
                if self.isConnected { self.transport.changesAreWaiting() }
            }
        }
        let new = tabReader.devices(in: &ledger, besides: macRecord, now: now())
        if others != (sharesTabs ? new : []) { others = sharesTabs ? new : [] }
    }

    public func setSharesTabs(_ on: Bool) {
        guard sharesTabs != on else { return }
        sharesTabs = on
        store.keep(nil, state: [Key.noTabs: on ? nil : Self.yes])
        noteChanges()
        if isConnected { transport.changesAreWaiting() }
    }

    public func setSharesChoices(_ on: Bool) {
        guard sharesChoices != on else { return }
        noteChanges()
        sharesChoices = on
        isMeeting = on
        store.keep(nil, state: [Key.noChoices: on ? nil : Self.yes, Key.meeting: on ? Self.yes : nil])
        if isUpToDate { carryOut() } else { noteChanges() }
    }

    /// What was chosen here and never sent meets what iCloud has: the same words are one, and those Aere came with make room for a list that was changed.
    private func meetChoices() {
        guard sharesChoices else { return }
        if isMeeting {
            isMeeting = false
            store.keep(nil, state: [Key.meeting: nil])
        }
        var sidebar = self.sidebar()
        let choices = sidebar.choices.syncEntities()
        guard choices.contains(where: { ledger.record($0.kind, id: $0.id)?.isHere != true }) else { return }
        let gone = SyncJoin.match(choices, in: &ledger, way: .keepBoth)
        guard !gone.isEmpty else { return }
        sidebar.apply(SyncPlan(removals: gone))
        setSidebar(sidebar)
        store.keep(sidebar, records: ledger.takeUnsaved())
    }

    /// Makes this phone how both sides agreed.
    private func carryOut() {
        guard isOn else { return }
        writeAll()
        noteChanges()
        meetChoices()
        noteChanges()
        ledger.settle(now: now())
        let plan = ledger.plan(parts)
        if !plan.isEmpty {
            var sidebar = self.sidebar(), shelf = self.shelf()
            let deleted = plan.removals.compactMap { deletedSpace($0, in: sidebar) }
            sidebar.apply(plan)
            shelf.apply(plan)
            ledger.didApply(sidebar.syncEntities() + shelf.syncEntities(), parts: parts)
            setSidebar(sidebar)
            setShelf(shelf)
            // Both at once: read apart they would look like changes the person made.
            store.keep(sidebar, shelf: shelf, records: ledger.takeUnsaved())
            // (One that is there again needs no answer.)
            setDeleted((deletedSpaces + deleted).filter { ledger.records[$0.record]?.payload.isDeleted == true })
        }
        noteChanges()
        transport.changesAreWaiting()
        if ledger.records[macRecord]?.payload["removed"] == "1" { forget(.removed) }
    }

    private func deletedSpace(_ removal: SyncPlan.Removal, in sidebar: PhoneSidebar) -> DeletedSpace? {
        guard removal.kind == .space, let mac = removal.mac, mac != id, let record = removal.recordName, sidebar.keptSpaces.count > 1, let space = UUID(uuidString: removal.id).flatMap(sidebar.space(_:)) else { return nil }
        // (After a month another device may have cleared what they were.)
        let gone = ledger.deletedTogether(with: record).compactMap { ledger.records[$0] }.filter(\.isHere), tabs = gone.count { $0.payload["type"] == "tab" && $0.payload["url"] != nil }, notes = gone.count { $0.kind == .note }
        let device = SharedSpaceText.line(ledger.records[SyncKind.mac.recordName(mac)]?.payload["name"] ?? "", limit: 60)
        return tabs + notes == 0 ? nil : DeletedSpace(name: space.name, device: device.isEmpty ? "Mac" : device, tabs: tabs, notes: notes, record: record)
    }

    private func setDeleted(_ new: [DeletedSpace]) {
        guard new != deletedSpaces else { return }
        deletedSpaces = new
        store.keep(nil, state: [Key.deleted: new.isEmpty ? nil : try? JSONEncoder().encode(new)])
    }

    /// The person saw that it is gone.
    public func leave(_ space: DeletedSpace) { setDeleted(deletedSpaces.filter { $0 != space }) }

    /// Here, and on all other devices, with what was pinned in it.
    public func putBack(_ space: DeletedSpace) {
        guard isOn else { return }
        leave(space)
        noteChanges()
        ledger.bringBack(ledger.deletedTogether(with: space.record), now: now())
        carryOut()
    }
}

extension PhoneStore.Kept {
    /// The same for the Reading List, highlights and notes.
    mutating func fillInShelf() -> Bool {
        guard shelf == nil else { return false }
        shelf = PhoneShelf()
        for index in records.indices where records[index].kind.map(SyncShelf.kinds.contains) == true { (records[index].isHere, records[index].applied) = (false, [:]) }
        return true
    }

    /// A sidebar without choices was written by an Aere from before they were a part of it, or can't be read: they come in again from iCloud, whatever the
    /// records say is here already. Else sync would take them for deleted ones, on every device. Until then: the search engine kept beside it, and the
    /// words the records know. False: they are there.
    mutating func fillInChoices(engine: String?) -> Bool {
        guard sidebar.keptChoices == nil else { return false }
        let old = state["searches"].flatMap { try? JSONDecoder().decode([SiteSearchEngine].self, from: $0) }
        sidebar.choices = PhoneChoices(engine: engine.flatMap(SearchEngine.init(rawValue:)) ?? .google, searches: SiteSearchEngine.synced(records) ?? old ?? SiteSearchEngine.defaults)
        for index in records.indices where records[index].kind?.part == .choices { (records[index].isHere, records[index].applied) = (false, [:]) }
        if !state.isEmpty { state[PhoneSync.meetingKey] = Data("1".utf8) }
        return true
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
        writeAll()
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
