//
//  SyncCenter.swift
//  Aere Browser
//
//  (Sync, docs/features/sync-design.md) Keeps this Mac and the person's iCloud the same: looks for what changed here a moment
//  after it did, hands it to the transport, takes in what comes, and carries it out in the Workspace and the settings. Off
//  until the person turns it on, and nothing leaves the Mac before that.
//

import AppKit
import CryptoKit
import Foundation
import IOKit
import os
import SystemConfiguration

final class SyncCenter {
    /// This launch's (nil: this copy of Aere can't sync, and nothing in the app mentions it).
    private(set) static var shared: SyncCenter?
    static func setShared(_ center: SyncCenter?) {
        shared?.close()
        shared = center
        NotificationCenter.default.post(name: didChangeNotification, object: center)
    }

    /// What the Sync page shows may have changed.
    static let didChangeNotification = Notification.Name("AereSyncDidChange")
    /// `others` changed, or how much of them the windows show (`DeviceFolds`).
    static let othersDidChangeNotification = Notification.Name("AereSyncOthersDidChange")
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "sync")

    /// Why it is off although it was on.
    enum OffReason: String {
        case removedFromAnotherMac, copyDeleted, backupRestored, movedToNewMac
    }

    struct Mac: Equatable {
        var id: String
        var name: String
        var lastSeen: Date?
        var isThisOne: Bool
    }

    /// A Space another Mac deleted, with a way to have it back.
    struct Notice: Equatable {
        var title: String
        var message: String
        var recordName: String?
    }

    /// What turning it on would meet.
    enum Look {
        case problem(SyncProblem)
        /// iCloud has nothing of Aere's: this Mac's things go there.
        case first
        /// It was on here before and nothing is in doubt.
        case resume
        case join(SyncJoin.Preview, mac: String?, lastChange: Date?)
    }

    let workspace: Workspace
    private let settings: AereSettings
    private let store: AereStore
    private let shelf: SyncMacShelf
    private var shelfLater: Task<Void, Never>?
    private let transport: any SyncTransport
    private let macName: String
    private let machine: String
    private let now: () -> Date
    /// A backup of everything on this Mac; false when it couldn't be made, so nothing is replaced. Called with true when what this
    /// Mac has is about to be put together with iCloud's or replaced: that backup stays for a month.
    private let backUp: (Bool) async -> Bool

    private(set) var isOpen = false
    private(set) var isOn = false
    private(set) var parts = Set(SyncPart.allCases)
    /// Whether what is open here is shown on the other devices, and theirs here.
    private(set) var sharesTabs = true
    /// What is open on the person's other devices.
    private(set) var others: [SyncTabDevice] = []
    private var tabSender = SyncTabSender()
    private var tabReader = SyncTabReader()
    private var tabsLater: Task<Void, Never>?
    private var isPersonLeaving = false
    private var sleepObserver: NSObjectProtocol?
    var isInFront: () -> Bool = { NSApp.isActive }
    /// Tabs an agent opened, whatever data they use.
    var agentTabs: () -> Set<UUID> = { Set(AgentSessionManager.shared.sessions.values.flatMap(\.ownTabIDs)) }
    private(set) var problem: SyncProblem?
    private(set) var offReason: OffReason?
    private(set) var ledger = SyncLedger(mac: "")
    private(set) var macID = ""
    private var accountID: String?
    private var engineState: Data?
    /// Everything iCloud had when this launch asked first has arrived.
    private(set) var isUpToDate = false
    /// The account was checked and the transport runs. Until then changes are noted and wait.
    private var isConnected = false
    /// This Mac was just turned on (`SyncTurn`).
    private(set) var arrival: SyncArrival?
    /// It has the turn, and iCloud was read since.
    private var mayComeIn = false
    /// The Mac this one lets go first.
    private(set) var macAhead: String?
    private var turnSeen: (payload: SyncPayload, since: Date)?
    private var turnCheck: Task<Void, Never>?
    /// How long `look` waits for a Mac that is still sending.
    var patience: Duration = .seconds(20)
    private var checks = 0
    private var retry: Task<Void, Never>?
    private var isLeaving = false
    private var isApplying = false
    private var found: (account: String, records: [SyncCloudRecord])?
    private var noticePresenter: ((Notice) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var pending: Task<Void, Never>?
    private var regularly: Timer?
    private var lastAsked = Date.distantPast
    /// (Tests) Don't wait for a quiet moment.
    var changeDelay: Duration = .seconds(2)
    /// The person is dragging something: rows don't move under their hands.
    var isPersonBusy: () -> Bool = { NSEvent.pressedMouseButtons != 0 }

    init(workspace: Workspace, settings: AereSettings, store: AereStore, transport: any SyncTransport, macName: String = SyncCenter.thisMacName,
         machine: String = SyncCenter.thisMachine, now: @escaping () -> Date = Date.init, backUp: @escaping (Bool) async -> Bool) {
        self.workspace = workspace
        self.settings = settings
        self.store = store
        shelf = SyncMacShelf(workspace: workspace, store: store)
        self.transport = transport
        self.macName = macName
        self.machine = machine
        self.now = now
        self.backUp = backUp
        transport.owner = self
    }

    static var thisMacName: String {
        let name = SharedSpaceText.line(SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "", limit: 60)
        return name.isEmpty ? "Mac" : name
    }

    /// Tells this Mac from one its files were copied to, without keeping its serial number.
    static let thisMachine: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let id = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        return SHA256.hash(data: Data("aere-sync \(id ?? "")".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }()

    // MARK: Launch and quit

    private enum StateKey {
        static let isOn = "on", parts = "parts", mac = "mac", account = "account", engine = "engine", machine = "machine", offReason = "offReason", arrival = "arrival", noTabs = "noTabs"
    }

    /// Set when a backup was swapped in before the database opened.
    static let restoredKey = "aere.sync.backupRestored"

    /// Reads what was kept, and goes on if it was on.
    func open(presenting presenter: ((Notice) -> Void)? = nil) async {
        noticePresenter = presenter
        let state = await store.syncState(), records = await store.syncRecords()
        func text(_ key: String) -> String? { state[key].map { String(decoding: $0, as: UTF8.self) } }
        if text(StateKey.isOn) == "1" { await shelf.read() }
        guard !isOpen else { return }
        macID = text(StateKey.mac) ?? ""
        offReason = text(StateKey.offReason).flatMap(OffReason.init(rawValue:))
        if let kept = state[StateKey.parts].flatMap({ try? JSONDecoder().decode(Set<SyncPart>.self, from: $0) }) { parts = kept }
        sharesTabs = state[StateKey.noTabs] == nil
        let wasOn = text(StateKey.isOn) == "1"
        isOpen = true
        if settings.defaults.bool(forKey: Self.restoredKey) {
            // What the backup knows about iCloud is old: going on from there would undo the restore, or bring back what was
            // deleted since. The person joins again and is asked.
            settings.defaults.removeObject(forKey: Self.restoredKey)
            forget(reason: wasOn ? .backupRestored : nil)
        } else if !macID.isEmpty, text(StateKey.machine) != machine {
            forget(reason: wasOn ? .movedToNewMac : nil)
        } else {
            ledger = SyncLedger(mac: macID, records: records)
            accountID = text(StateKey.account)
            engineState = state[StateKey.engine]
            arrival = text(StateKey.arrival).flatMap(SyncArrival.init(rawValue:))
            if wasOn {
                isOn = true
                begin()
                await checkAccount()
            }
        }
        changed()
    }

    /// The app quits: what changed in the last moments is noted, and goes out next time.
    func close() {
        if isOn {
            workspace.windows.forEach { $0.saveNotesNow(of: workspace) }
            // A name typed a moment ago is written with a delay; without it the next launch would take it for one removed.
            TabTitleCenter.center(for: workspace).flush()
            noteChanges(.leaving)
        }
        end()
        noticePresenter = nil
        // Only here, not written down. Whatever was under way (a read of the database) finds nothing to go on with.
        isOn = false
    }

    private func begin() {
        isUpToDate = false
        noteChanges()
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, _ object: AnyObject?, _ body: @escaping (SyncCenter) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            })
        }
        guard observers.isEmpty else { return }
        watch(Workspace.didChangeNotification, workspace) { $0.somethingChanged() }
        watch(AereSettings.didChangeNotification, settings) { $0.somethingChanged() }
        watch(SiteSearchSettings.didChangeNotification, nil) { $0.somethingChanged() }
        watch(ShortcutBindings.didChangeNotification, nil) { $0.somethingChanged() }
        watch(AirTrafficControl.didChangeNotification, workspace.airTraffic) { $0.somethingChanged() }
        watch(AereStore.shelfDidChange, store) { $0.shelfChanged() }
        watch(NSApplication.didBecomeActiveNotification, nil) { $0.appBecameActive() }
        watch(TabTitleCenter.didSetNameNotification, TabTitleCenter.center(for: workspace)) { $0.somethingChanged() }
        // For whatever isn't announced, leaving the app is a good moment to look.
        watch(NSApplication.didResignActiveNotification, nil) {
            $0.isPersonLeaving = true
            $0.somethingChanged()
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.macFallsAsleep() }
        }
        // Pushes to a Mac can come late or not at all. So Aere also looks by itself: every five minutes in front, else every hour.
        let timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.someTimePassed() }
        }
        timer.tolerance = 60
        regularly = timer
    }

    private func connect(_ account: String) {
        guard isOn, !isConnected else { return }
        isConnected = true
        retry?.cancel()
        transport.start(state: engineState, account: account)
    }

    private func disconnect() {
        isConnected = false
        mayComeIn = false
        macAhead = nil
        turnCheck?.cancel()
        turnCheck = nil
        transport.stop()
    }

    private func end() {
        disconnect()
        checks += 1
        retry?.cancel()
        retry = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        sleepObserver.map(NSWorkspace.shared.notificationCenter.removeObserver)
        sleepObserver = nil
        tabsLater?.cancel()
        tabsLater = nil
        pending?.cancel()
        pending = nil
        shelfLater?.cancel()
        shelfLater = nil
        regularly?.invalidate()
        regularly = nil
    }

    // MARK: What changed here

    /// How things are here now. What the database has and wasn't read since it changed is left out, and `ledger` leaves it alone.
    private func entities() -> [SyncEntity] {
        let isShelfCurrent = shelf.isCurrent
        ledger.unread = isShelfCurrent ? [] : SyncShelf.kinds
        for failure in shelf.takeFailures() { ledger.notWritten(failure.kind, id: failure.id, stillAs: failure.stillAs) }
        return workspace.syncEntities() + SyncChoices.entities(settings, workspace.airTraffic) + (isShelfCurrent ? shelf.entities : [])
    }

    /// The Reading List, a highlight or a note changed in the database. They are read together, a moment later.
    private func shelfChanged() {
        guard isOn, shelfLater == nil else { return }
        shelfLater = Task { [weak self, changeDelay] in
            try? await Task.sleep(for: changeDelay)
            guard !Task.isCancelled, let self else { return }
            self.shelfLater = nil
            await self.readShelf()
        }
    }

    /// Reads them, and catches up on what waited for that, in both directions.
    func readShelf() async {
        await shelf.read()
        guard isOn, shelf.isCurrent else { return }
        // (What couldn't be written is tried again when iCloud is asked the next time, not at once.)
        if isUpToDate, !shelf.hasFailures { return carryOut() }
        noteChanges()
        transport.changesAreWaiting()
    }

    private func somethingChanged() {
        guard isOn, !isApplying, pending == nil else { return }
        pending = Task { [weak self, changeDelay] in
            try? await Task.sleep(for: changeDelay)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.noteChanges()
            self.transport.changesAreWaiting()
        }
    }

    /// Compares and keeps the difference. Cheap when there is none.
    func noteChanges(_ moment: SyncTabSender.Moment? = nil) {
        guard isOn, !isApplying else { return }
        askForLostNames()
        let hasNew = ledger.observe(entities(), parts: parts, now: now())
        noteThisMac()
        noteTabs(moment)
        save()
        if hasNew { changed() }
    }

    /// (#2412) The names of a profile's tabs couldn't be read here: iCloud's are used, instead of deleting them there too.
    /// Keeps `profilesWithLostNames` set until Sync has caught up and applied iCloud's state (`finishLostNames`).
    private func askForLostNames() {
        guard parts.contains(.sidebar) else { return }
        let titles = TabTitleCenter.center(for: workspace)
        let lost = titles.profilesWithLostNames
        guard !lost.isEmpty else { return }
        ledger.lost("name", of: .item, ids: workspace.items.values.filter {
            lost.contains($0.profileID) && titles.name(of: $0.id) == nil && !titles.clearedNamesWhileLost.contains($0.id)
        }.map(\.id.uuidString))
    }

    /// Clears lost-name recovery markers once Sync is up to date, iCloud's plan has been applied,
    /// and each recovered profile's title file has been durably written to disk.
    private func finishLostNames() {
        guard isUpToDate, parts.contains(.sidebar) else { return }
        let titles = TabTitleCenter.center(for: workspace)
        let lost = titles.profilesWithLostNames
        guard !lost.isEmpty else { return }
        _ = titles.lostNamesWereAsked(lost)
    }

    var macRecord: String { SyncKind.mac.recordName(macID) }

    /// "Mac mini, last here today at 4:12 PM."
    private func noteThisMac() {
        // It is leaving the list: the last turn with iCloud must not put it back.
        guard !isLeaving else { return }
        let ms = now().timeIntervalSince1970 * 1000
        let seen = ledger.records[macRecord]?.payload["seen"].flatMap(Double.init) ?? 0
        guard ms - seen > 1_800_000 || ledger.records[macRecord]?.payload["name"] != macName || ledger.records[macRecord]?.payload.isDeleted == true else { return }
        guard ledger.records[macRecord]?.payload["removed"] != "1" else { return }
        ledger.write(macRecord, ["name": macName, "seen": String(Int64(ms))], now: now())
    }

    // MARK: Open tabs (`SyncOpenTabs`)

    /// What is open here for the others, and what is open there.
    private func noteTabs(_ moment: SyncTabSender.Moment? = nil) {
        guard !isLeaving else { return }
        let moment = moment ?? (isInFront() ? .inFront : isPersonLeaving ? .aside : .behind)
        tabsLater?.cancel()
        let due = tabSender.note(sharesTabs ? workspace.syncOpenTabs(besides: agentTabs()) : nil, as: macRecord, kind: RemoteMac.hasBattery ? .laptop : .desktop, in: &ledger, moment, now: now())
        isPersonLeaving = moment == .aside && due != nil
        tabsLater = due.map { due in
            Task { [weak self, wait = due.timeIntervalSince(now())] in
                try? await Task.sleep(for: .seconds(max(wait, 0)))
                guard !Task.isCancelled, let self else { return }
                self.noteChanges()
                self.transport.changesAreWaiting()
            }
        }
        let new = tabReader.devices(in: &ledger, besides: macRecord, now: now())
        setOthers(sharesTabs ? new : [])
    }

    private func setOthers(_ new: [SyncTabDevice]) {
        guard others != new else { return }
        others = new
        NotificationCenter.default.post(name: Self.othersDidChangeNotification, object: self)
    }

    /// The lid was closed over it: there is only a moment.
    private func macFallsAsleep() {
        guard isOn, !isApplying else { return }
        noteTabs(.leaving)
        save()
        if isConnected, ledger.records[macRecord]?.needsUpload == true { Task { await transport.syncNow() } }
    }

    func setSharesTabs(_ on: Bool) {
        guard sharesTabs != on else { return }
        sharesTabs = on
        save([StateKey.noTabs: on ? nil : Data("1".utf8)])
        noteChanges()
        transport.changesAreWaiting()
        changed()
    }

    private func save(_ state: [String: Data?] = [:]) {
        let spared = ledger.takeSpared()
        if !spared.isEmpty { shelf.keep(spared) }
        store.saveSync(ledger.takeUnsaved(), dropped: ledger.takeDropped(), state: state)
    }

    private func changed() { NotificationCenter.default.post(name: Self.didChangeNotification, object: self) }

    // MARK: What came in

    /// Makes this Mac how both sides agreed.
    private func carryOut() {
        guard isOn else { return }
        if isPersonBusy() {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.carryOut()
            }
            return
        }
        workspace.windows.forEach { $0.saveNotesNow(of: workspace) }
        // Something was written here a moment ago: the rest doesn't wait for it.
        if !shelf.isCurrent { Task { [weak self] in await self?.readShelf() } }
        noteChanges()
        if arrival == .waiting {
            guard mayComeIn, hasTurn else { return }
            comeIn()
        }
        applyPlan()
        finishLostNames()
        // What another Mac changed may have made something else here different (a name that was taken).
        noteChanges()
        endTurnIfDone()
        transport.changesAreWaiting()
        if ledger.records[macRecord]?.payload["removed"] == "1" { leave(.removedFromAnotherMac) }
        changed()
    }

    private func applyPlan() {
        ledger.settle(now: now())
        shelf.keepAgain()
        let plan = ledger.plan(parts)
        guard !plan.isEmpty else { return save() }
        let notices = notices(for: plan)
        apply(plan)
        ledger.didApply(entities(), parts: parts)
        save()
        notices.forEach { noticePresenter?($0) }
    }

    private func apply(_ plan: SyncPlan) {
        isApplying = true
        defer { isApplying = false }
        // Spaces before Flight Paths, which name them.
        if parts.contains(.sidebar) {
            workspace.applySync(plan)
            shelf.apply(plan)
        }
        if parts.contains(.choices) { SyncChoices.apply(plan, settings, workspace.airTraffic) }
    }

    private func notices(for plan: SyncPlan) -> [Notice] {
        plan.removals.compactMap { removal in
            guard removal.kind == .space, let mac = removal.mac, mac != macID, let recordName = removal.recordName, workspace.visibleSpaces.count > 1,
                  let id = UUID(uuidString: removal.id), let space = workspace.space(id) else { return nil }
            let gone = ledger.deletedTogether(with: recordName).compactMap { ledger.records[$0] }.filter(\.isHere), tabs = gone.count { $0.payload["type"] == "tab" }
            let (notes, sketchbooks, liveFolders) = workspace.syncOnlyHere(in: id, besides: Set(plan.removals.lazy.filter { $0.kind == .note }.map(\.id)))
            guard let message = SyncText.deletedSpace(tabs: tabs, notes: notes, goneNotes: gone.count { $0.kind == .note }, sketchbooks: sketchbooks, liveFolders: liveFolders) else { return nil }
            return Notice(title: "\(space.name) was deleted on your \(name(ofMac: mac))", message: message, recordName: recordName)
        }
    }

    /// Put It Back: here, and on every Mac.
    func putBack(_ recordName: String) {
        guard isOn else { return }
        ledger.bringBack(ledger.deletedTogether(with: recordName), now: now())
        applyPlan()
        // What only this Mac had in it comes out of the Library again too.
        if let id = ledger.records[recordName].flatMap({ UUID(uuidString: $0.localID) }) {
            Task { [workspace] in await workspace.syncPutBackOwnThings(in: id) }
        }
        noteChanges()
        transport.changesAreWaiting()
        changed()
    }

    // MARK: Joining in turn

    private var turn: SyncRecord? { ledger.records[SyncTurn.name] }
    private var hasTurn: Bool { turn?.payload[SyncTurn.mac] == macID }

    private func setArrival(_ new: SyncArrival?) {
        arrival = new
        mayComeIn = false
        if new == .waiting { isUpToDate = false }
        save([StateKey.arrival: new.map { Data($0.rawValue.utf8) }])
    }

    /// iCloud was just read. True: it has been this Mac's turn since before that. Otherwise asks for the turn, or waits.
    private func isMyTurn() -> Bool {
        guard !isLeaving else { return false }
        if hasTurn {
            macAhead = nil
            return turn?.needsUpload == false
        }
        if let turn, let holder = turn.payload[SyncTurn.mac] {
            if turnSeen?.payload != turn.payload { turnSeen = (turn.payload, now()) }
            if let turnSeen, now().timeIntervalSince(turnSeen.since) < SyncTurn.isLostAfter {
                let called = SharedSpaceText.line(turn.payload[SyncTurn.macName] ?? "", limit: 60)
                macAhead = called.isEmpty ? name(ofMac: holder) : called
                lookAgainSoon()
                return false
            }
        }
        macAhead = nil
        ledger.write(SyncTurn.name, [SyncTurn.mac: macID, SyncTurn.macName: macName, SyncTurn.at: milliseconds], now: now())
        save()
        transport.changesAreWaiting()
        return false
    }

    private var milliseconds: String { String(Int64(now().timeIntervalSince1970 * 1000)) }

    private func lookAgainSoon() {
        guard turnCheck == nil else { return }
        turnCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.turnCheck = nil
            await self.transport.syncNow()
        }
    }

    /// Nobody else sends now, and everything they sent is here. What this Mac hasn't sent is matched with that once more.
    private func comeIn() {
        let gone = ledger.dropUnsent()
        let here = entities()
        let removals = SyncJoin.match(here, in: &ledger, way: .keepBoth, addingOwn: parts.contains(.sidebar) ? now() : nil)
        ledger.renameReferences(to: gone, now: now())
        // What only this Mac has counts before anything is carried out: a Space that was deleted meanwhile stays for the tabs in it.
        let going = Set(removals.map { $0.kind.recordName($0.id) })
        ledger.observe(here.filter { !going.contains($0.kind.recordName($0.id)) }, parts: parts, now: now())
        ledger.settle(now: now())
        let plan = ledger.plan(parts), notices = notices(for: plan)
        apply(plan)
        if !removals.isEmpty { apply(SyncPlan(removals: removals)) }
        ledger.didApply(entities(), parts: parts)
        isUpToDate = true
        finishLostNames()
        setArrival(.sending)
        noteChanges()
        notices.forEach { noticePresenter?($0) }
    }

    /// Everything this Mac had is in iCloud: the next one may come.
    private func endTurnIfDone() {
        guard arrival == .sending, hasTurn, !ledger.waiting.contains(where: { $0 != SyncTurn.name }) else { return }
        ledger.write(SyncTurn.name, [SyncTurn.mac: nil], now: now())
        setArrival(nil)
    }

    private func takeIn(_ records: [SyncCloudRecord]) {
        for record in records {
            if record.name == SyncTurn.name {
                if let payload = record.payload, let holder = payload[SyncTurn.mac], holder != macID {
                    ledger.takeTurn(payload, server: record.server)
                } else {
                    ledger.merge(name: record.name, payload: record.payload, server: record.server)
                }
                continue
            }
            if arrival != nil, record.payload != nil { ledger.dropIfUnsent(record.name) }
            ledger.merge(name: record.name, payload: record.payload, server: record.server)
        }
        if isLeaving { return }
        if arrival == .sending, !hasTurn {
            // It was away for too long, and another Mac went ahead.
            setArrival(.waiting)
        } else if arrival == nil, hasTurn {
            // It let go of the turn, and iCloud never heard of it.
            ledger.write(SyncTurn.name, [SyncTurn.mac: nil], now: now())
        }
    }

    // MARK: For the page

    func name(ofMac id: String) -> String {
        let name = SharedSpaceText.line(ledger.records[SyncKind.mac.recordName(id)]?.payload["name"] ?? "", limit: 60)
        return name.isEmpty ? "other Mac" : name
    }

    /// This one first, then the one seen last.
    var macs: [Mac] {
        let all = ledger.records.values.filter { $0.kind == .mac && $0.isAlive && $0.payload["removed"] != "1" }.map { record in
            Mac(id: record.syncID, name: name(ofMac: record.syncID),
                lastSeen: record.payload["seen"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) }, isThisOne: record.syncID == macID)
        }
        return all.sorted { a, b in
            if a.isThisOne != b.isThisOne { return a.isThisOne }
            return (a.lastSeen ?? .distantPast, a.id) > (b.lastSeen ?? .distantPast, b.id)
        }
    }

    /// The last change of a tab or a setting, anywhere.
    var lastChange: (date: Date, mac: String)? {
        let stamp = ledger.records.values.lazy.filter { $0.kind != .mac && $0.name != SyncTurn.name }.map(\.payload.lastStamp).max()
        return stamp.map { (Date(timeIntervalSince1970: Double($0.ms) / 1000), $0.mac) }
    }

    var waitingCount: Int { ledger.records.values.count { $0.needsUpload && $0.kind != .mac && $0.name != SyncTurn.name } }
    /// Something in iCloud was written by an Aere that knows more than this one.
    var needsNewerAere: Bool { ledger.records.values.contains { $0.payload.needsNewerAere } }

    // MARK: Turning it on

    /// Asks iCloud what is there. Changes nothing.
    func look() async -> Look {
        found = nil
        switch await transport.account() {
        case .failure(let error): return .problem(error.problem)
        case .success(let account):
            let records: [SyncCloudRecord]
            do { records = try await everythingOnceSent() } catch {
                return .problem((error as? SyncAccountError)?.problem ?? CloudKitSyncTransport.problem(error))
            }
            found = (account, records)
            await shelf.read()
            let ledger = Self.ledger(mac: macID, records)
            guard ledger.records.values.contains(where: { $0.kind != nil && $0.kind != .mac && $0.isAlive }) else { return .first }
            if account == accountID, wasPart(of: records) { return .resume }
            let last = ledger.records.values.filter { $0.kind != .mac && $0.name != SyncTurn.name }.map(\.payload.lastStamp).max()
            let mac = last.flatMap { ledger.records[SyncKind.mac.recordName($0.mac)]?.payload["name"] }.map { SharedSpaceText.line($0, limit: 60) }
            return .join(SyncJoin.preview(entities(), ledger), mac: mac, lastChange: last.map { Date(timeIntervalSince1970: Double($0.ms) / 1000) })
        }
    }

    /// What iCloud has. While another Mac is still sending, that is only half of it, and nobody could say what turning on here
    /// would do: this waits a moment for it.
    private func everythingOnceSent() async throws -> [SyncCloudRecord] {
        let end = ContinuousClock.now + patience
        while true {
            let records = try await transport.everything()
            guard !wasPart(of: records), let sender = SyncTurn.sender(records, besides: macID, now: now()) else { return records }
            guard ContinuousClock.now < end else {
                throw SyncAccountError(problem: .failed("Your \(sender) is still sending its things to iCloud"))
            }
            try await Task.sleep(for: .seconds(2))
        }
    }

    /// This Mac synced with this very copy before. One that was deleted and made again is joined like any other.
    private func wasPart(of records: [SyncCloudRecord]) -> Bool { !ledger.records.isEmpty && records.contains { $0.name == macRecord } }

    private static func ledger(mac: String, _ records: [SyncCloudRecord]) -> SyncLedger {
        var ledger = SyncLedger(mac: mac)
        for record in records { ledger.merge(name: record.name, payload: record.payload, server: record.server) }
        return ledger
    }

    enum TurnOnError: Error { case nothingFound, noBackup, accountChanged }

    /// Turns it on with what `look` found. `way` says what becomes of this Mac's things when iCloud has some.
    func turnOn(_ way: SyncJoin.Way = .keepBoth) async throws {
        guard !isOn, let found else { throw TurnOnError.nothingFound }
        let hasThings = Self.ledger(mac: "", found.records).records.values.contains { $0.kind != nil && $0.kind != .mac && $0.isAlive }
        let isResuming = found.account == accountID && hasThings && wasPart(of: found.records)
        // Someone else may have signed in while the question was up, or while the backup was made. Asked before it too: a try that
        // fails leaves no backup that stays for a month.
        guard case .success(found.account) = await transport.account() else { throw TurnOnError.accountChanged }
        // Also when iCloud has nothing yet: another Mac's things can be there by the time this one sends.
        guard await backUp(!isResuming) else { throw TurnOnError.noBackup }
        guard case .success(found.account) = await transport.account() else { throw TurnOnError.accountChanged }
        workspace.windows.forEach { $0.saveNotesNow(of: workspace) }
        await shelf.read()
        guard !isOn else { return }
        self.found = nil
        accountID = found.account
        offReason = nil
        problem = nil
        isOn = true
        engineState = nil
        if isResuming {
            // It was on here before: both sides say what changed since.
            noteChanges()
            takeIn(found.records)
            ledger.write(macRecord, ["removed": nil], now: now())
            // It was turned off before it had sent everything.
            if arrival != nil { arrival = .waiting }
        } else {
            macID = UUID().uuidString
            store.forgetSync()
            ledger = Self.ledger(mac: macID, found.records)
            arrival = .waiting
            turnSeen = nil
            if hasThings { join(way) }
        }
        var state: [String: Data?] = [StateKey.isOn: Data("1".utf8), StateKey.mac: Data(macID.utf8), StateKey.account: Data(found.account.utf8),
                                      StateKey.machine: Data(machine.utf8), StateKey.parts: try? JSONEncoder().encode(parts), StateKey.offReason: nil,
                                      StateKey.arrival: arrival.map { Data($0.rawValue.utf8) }]
        state[StateKey.engine] = .some(nil)
        state[StateKey.noTabs] = .some(sharesTabs ? nil : Data("1".utf8))
        save(state)
        begin()
        connect(found.account)
        changed()
    }

    private func join(_ way: SyncJoin.Way) {
        let removals = SyncJoin.match(entities(), in: &ledger, way: way, addingOwn: parts.contains(.sidebar) ? now() : nil)
        // iCloud's things first, so that there is a Space left when this Mac's go.
        ledger.settle(now: now())
        apply(ledger.plan(parts))
        if !removals.isEmpty { apply(SyncPlan(removals: removals)) }
        ledger.didApply(entities(), parts: parts)
    }

    func setPart(_ part: SyncPart, _ on: Bool) {
        guard parts.contains(part) != on else { return }
        noteChanges()
        if on { parts.insert(part) } else { parts.remove(part) }
        save([StateKey.parts: try? JSONEncoder().encode(parts)])
        if isUpToDate { carryOut() } else { noteChanges() }
        changed()
    }

    // MARK: Turning it off

    /// This Mac keeps everything it has, and leaves the list of Macs.
    func turnOff() async {
        guard isOn, !isLeaving else { return }
        isLeaving = true
        noteChanges()
        ledger.clearTabs(of: macRecord, now: now())
        ledger.delete(macRecord, now: now())
        if hasTurn { ledger.write(SyncTurn.name, [SyncTurn.mac: nil], now: now()) }
        // The person doesn't wait for a bad connection.
        var isTold = false
        let telling = Task {
            await transport.syncNow()
            isTold = true
        }
        for _ in 0..<50 where !isTold { try? await Task.sleep(for: .milliseconds(100)) }
        telling.cancel()
        isLeaving = false
        guard isOn else { return }
        leave(nil)
    }

    private func leave(_ reason: OffReason?) {
        end()
        isOn = false
        problem = nil
        offReason = reason
        setOthers([])
        store.keepNotesPutAway()
        save([StateKey.isOn: Data("0".utf8), StateKey.offReason: reason.map { Data($0.rawValue.utf8) }])
        changed()
    }

    /// As if this Mac had never synced.
    private func forget(reason: OffReason?) {
        end()
        isOn = false
        problem = nil
        accountID = nil
        engineState = nil
        macID = ""
        arrival = nil
        turnSeen = nil
        ledger = SyncLedger(mac: "")
        offReason = reason
        setOthers([])
        store.keepNotesPutAway()
        store.forgetSync()
        store.saveSync([], state: [StateKey.parts: try? JSONEncoder().encode(parts), StateKey.noTabs: sharesTabs ? nil : Data("1".utf8), StateKey.offReason: reason.map { Data($0.rawValue.utf8) }])
        changed()
    }

    func remove(mac id: String) {
        guard isOn, id != macID else { return }
        ledger.write(SyncKind.mac.recordName(id), ["removed": "1"], now: now())
        ledger.clearTabs(of: SyncKind.mac.recordName(id), now: now())
        noteTabs()
        save()
        transport.changesAreWaiting()
        changed()
        Task { await transport.syncNow() }
    }

    /// Deletes the copy in iCloud. Every Mac keeps what it has, and sync is off everywhere.
    func deleteCloudCopy() async -> SyncProblem? {
        if let accountID {
            // Not the copy of whoever is signed in now.
            switch await transport.account() {
            case .success(let account): if account != accountID { return .otherAccount }
            case .failure(let error): return error.problem
            }
        }
        do { try await transport.deleteEverything() } catch {
            if isOn, isConnected, let accountID { transport.start(state: engineState, account: accountID) }
            return (error as? SyncAccountError)?.problem ?? CloudKitSyncTransport.problem(error)
        }
        forget(reason: nil)
        return nil
    }

    // MARK: Account

    private func appBecameActive() {
        guard !isConnected || now().timeIntervalSince(lastAsked) > 60 else { return }
        askNow()
    }

    private func someTimePassed() {
        // (How old the lists are.)
        if !others.isEmpty { NotificationCenter.default.post(name: Self.othersDidChangeNotification, object: self) }
        guard NSApp?.isActive == true || now().timeIntervalSince(lastAsked) > 3500 else { return }
        askNow()
    }

    private func askNow() {
        guard isOn else { return }
        noteChanges()
        lastAsked = now()
        Task { if isConnected { await transport.syncNow() } else { await checkAccount() } }
    }

    /// Someone may have signed out, or in as someone else. Nothing of one person's goes to another: the transport runs only
    /// after the answer was the account this Mac syncs with.
    private func checkAccount() async {
        checks += 1
        let check = checks
        let answer = await transport.account()
        guard isOn, check == checks else { return }
        switch answer {
        case .success(let account) where account == accountID:
            transportProblem(nil)
            connect(account)
        case .success:
            disconnect()
            transportProblem(.otherAccount)
        case .failure(let error):
            disconnect()
            transportProblem(error.problem)
            // Nobody signed in: the next look is when Aere comes to the front. Not knowing isn't being signed out.
            guard error.problem != .signedOut, error.problem != .notAllowed else { return }
            retry?.cancel()
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { await self?.checkAccount() }
            }
        }
    }

    /// Starts over with the account that is signed in now: `look` and `turnOn` ask what to do with this Mac's things.
    func switchAccount() { forget(reason: nil) }
}

// MARK: - Transport

extension SyncCenter: SyncTransportOwner {
    /// While this Mac joins, every batch says that it has the turn. If another Mac was faster, iCloud refuses the whole batch:
    /// this Mac may have slept, or was sending for so long that it was taken for lost.
    func transportWillSend() {
        guard arrival == .sending, hasTurn, !isLeaving, ledger.waiting.contains(where: { $0 != SyncTurn.name }) else { return }
        ledger.write(SyncTurn.name, [SyncTurn.at: milliseconds], now: now())
    }

    func recordsToSend() -> [SyncCloudRecord] {
        guard isOn, isConnected else { return [] }
        // Until it is this Mac's turn, only that it wants it.
        let names = switch arrival {
        // It is turned off half way: only that it goes.
        case .some where isLeaving: ledger.waiting.filter { $0 == SyncTurn.name || $0 == macRecord && ledger.records[$0]?.server != nil }
        case .waiting: ledger.waiting.filter { $0 == SyncTurn.name }
        default: ledger.waiting
        }
        return names.compactMap { ledger.records[$0] }.map { SyncCloudRecord(name: $0.name, payload: $0.payload, server: $0.server) }
    }

    func transportReceived(_ records: [SyncCloudRecord]) {
        guard isOn, isConnected else { return }
        // What the person did before these came is theirs, and later than what it answers.
        noteChanges()
        takeIn(records)
        save()
        changed()
    }

    func transportIsUpToDate() {
        guard isOn, isConnected else { return }
        if arrival == .waiting {
            mayComeIn = isMyTurn()
            guard mayComeIn else { return changed() }
        } else {
            isUpToDate = true
        }
        carryOut()
    }

    func transportSaved(_ records: [SyncCloudRecord]) {
        guard isOn else { return }
        for record in records { if let payload = record.payload { ledger.didSave(name: record.name, sent: payload, server: record.server) } }
        if arrival == .waiting, hasTurn, turn?.needsUpload == false {
            // Got it. What came in meanwhile is read before anything else goes out.
            Task { await transport.syncNow() }
        }
        endTurnIfDone()
        save()
        changed()
    }

    func transportFoundNewer(_ records: [SyncCloudRecord]) { transportReceived(records) }

    func transportMissing(_ names: [String]) {
        guard isOn else { return }
        names.forEach { ledger.forgetServer(name: $0) }
        save()
        transport.changesAreWaiting()
    }

    var savedNames: Set<String> { Set(ledger.records.values.filter { $0.server != nil && $0.name != SyncTurn.name }.map(\.name)) }

    func transportState(_ state: Data) {
        guard isOn else { return }
        engineState = state
        save([StateKey.engine: state])
    }

    func transportProblem(_ problem: SyncProblem?) {
        guard isOn, self.problem != problem else { return }
        if let problem { Self.log.notice("sync waits: \(String(describing: problem), privacy: .public)") }
        self.problem = problem
        changed()
    }

    func transportAccountChanged() {
        guard isOn else { return }
        disconnect()
        Task { await checkAccount() }
    }

    func transportCloudIsGone(_ how: SyncCloudGone) {
        guard isOn else { return }
        switch how {
        case .deleted: forget(reason: .copyDeleted)
        case .reset:
            ledger.forgetAllServers()
            ledger.dropTurn()
            if arrival != nil { setArrival(.waiting) }
            save()
            transport.changesAreWaiting()
        }
    }
}
