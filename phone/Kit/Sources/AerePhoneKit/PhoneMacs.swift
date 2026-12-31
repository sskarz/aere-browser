//
//  PhoneMacs.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) Every Mac this phone was let in by, kept in one file. No secret is in it: those are in the keychain
//  (`PhoneKeys`).
//

import AereAgentKit
import AereAlertKit
import Foundation
import Observation

private actor DesignChangesWriter {
    func write(_ items: [KeptDesignChange], to url: URL, backupCorrupt: Bool) {
        if backupCorrupt, FileManager.default.fileExists(atPath: url.path) {
            let backup = url.deletingPathExtension().appendingPathExtension("corrupt.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: url, to: backup)
        }
        if items.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(items) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
    }
}

@MainActor @Observable
public final class PhoneMacs {
    public private(set) var links: [PhoneLink] = []
    @ObservationIgnored private let world: PhoneWorld
    /// Nil: nothing is kept.
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let designChangesFile: URL?
    @ObservationIgnored private let designChangesWriter = DesignChangesWriter()
    @ObservationIgnored private var isChangesLocked = false
    @ObservationIgnored private var isChangesUnread = false
    /// Offline design edits belonging to Mac UUIDs not loaded when `isUnread == true`.
    @ObservationIgnored private var orphanedDesignChanges: [KeptDesignChange] = []
    @ObservationIgnored private var savingChanges: Task<Void, Never>?
    @ObservationIgnored private var pendingChangesWrite: Task<Void, Never>?
    @ObservationIgnored private var isAwake = false
    /// The one being set up, not in `links` yet: it comes and goes with the app too.
    @ObservationIgnored private weak var newcomer: PhoneLink?
    /// What was kept couldn't be read (a newer version wrote it?): it isn't written over until a Mac is added.
    @ObservationIgnored private var isUnread = false
    /// It wasn't readable at all yet.
    @ObservationIgnored private var isLocked = false
    private var all: [PhoneLink] { links + [newcomer].compactMap { link in link.flatMap { new in links.contains { $0 === new } ? nil : new } } }
    /// Those a No is on its way to (`decline`): iOS starts the app for it without a screen, which looks as if it left.
    @ObservationIgnored private var declining: [UUID: Int] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?

    public init(file: URL?, world: PhoneWorld) {
        self.file = file
        self.designChangesFile = file.map(Self.designChangesURL(for:))
        self.world = world
        // (What was opened or played last time goes now, not when something is opened again.)
        _ = PhoneMedia.folder
        readFile()
    }

    private static func designChangesURL(for macsFile: URL) -> URL {
        let stem = macsFile.deletingPathExtension().lastPathComponent
        return macsFile.deletingLastPathComponent().appendingPathComponent("\(stem)-design-changes.json")
    }

    private func readFile() {
        let data = file.flatMap { try? Data(contentsOf: $0) }
        isLocked = data == nil && file.map { FileManager.default.fileExists(atPath: $0.path) } == true
        // Each by itself: one that can't be read doesn't take the others with it.
        let read = data.flatMap { try? Self.decoder.decode([Kept].self, from: $0) }
        let macs = read?.compactMap(\.mac) ?? []
        isUnread = isLocked || (data != nil && macs.count != read?.count)
        links = macs.map { PhoneLink($0, world: world) }
        links.forEach { $0.isOffline = isOffline }
        links.forEach(follow)
        readDesignChanges()
    }

    private func readDesignChanges() {
        guard let designChangesFile else { return }
        guard FileManager.default.fileExists(atPath: designChangesFile.path) else {
            isChangesLocked = false
            isChangesUnread = false
            orphanedDesignChanges = []
            return
        }
        let data = try? Data(contentsOf: designChangesFile)
        isChangesLocked = data == nil
        guard let data else {
            isChangesUnread = true
            return
        }
        guard let read = try? Self.decoder.decode([KeptChange].self, from: data) else {
            isChangesUnread = true
            return
        }
        let entries = KeptDesignChange.bounded(read.compactMap(\.entry))
        isChangesUnread = read.contains { $0.entry == nil }
        let loadedIDs = Set(links.map(\.id))
        orphanedDesignChanges = isUnread ? entries.filter { !loadedIDs.contains($0.mac) } : []
        for link in links {
            let mine = entries.filter { $0.mac == link.id }
            if !mine.isEmpty { link.restoreKeptChanges(mine) }
        }
    }

    /// iOS can start the app for an alert before the phone was unlocked for the first time, when no file can be read yet.
    public func readAgain() {
        guard isLocked || isChangesLocked else { return }
        if isLocked {
            readFile()
            if isAwake { links.forEach { $0.wake() } }
        } else if isChangesLocked {
            readDesignChanges()
        }
    }

    /// Not kept anywhere (`PhoneDemo`).
    init(_ macs: [PhoneMac], world: PhoneWorld) {
        file = nil
        designChangesFile = nil
        self.world = world
        links = macs.map { PhoneLink($0, world: world) }
    }

    private struct Kept: Decodable {
        var mac: PhoneMac?
        init(from decoder: any Decoder) throws { mac = try? PhoneMac(from: decoder) }
    }

    private struct KeptChange: Decodable {
        var entry: KeptDesignChange?
        init(from decoder: any Decoder) throws { entry = try? KeptDesignChange(from: decoder) }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    public subscript(_ id: UUID) -> PhoneLink? { links.first { $0.id == id } }
    public var needs: [PhoneNeed] { links.flatMap(\.needs) }

    // MARK: Files

    public nonisolated var files: PhoneFiles { PhoneFiles(folder: world.files) }
    /// Files no message needs any more go. `also`: those of the message that isn't for a chat yet.
    public func tidyFiles(but also: [PhoneFile]) {
        guard !isUnread, newcomer == nil else { return }
        files.keepOnly(Set((links.flatMap(\.keptFiles) + also).map(\.id)))
    }

    // MARK: The app comes and goes

    public func wake() {
        readAgain()
        isAwake = true
        all.forEach { $0.wake() }
    }

    public func sleep() {
        isAwake = false
        all.filter { declining[$0.id] == nil }.forEach { $0.sleep() }
        saveNow()
        saveKeptChanges(urgent: true, explicit: false)
    }

    /// Before the app leaves: up to `seconds` for what the person just pressed to arrive.
    public func finishPresses(within seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while !Task.isCancelled, all.contains(where: { $0.hasPresses || $0.digits != nil }) || isBeingAsked, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// That Mac asks its person about this phone right now: with the line gone the question would go too.
    private var isBeingAsked: Bool { if case .waiting? = newcomer?.state { true } else { false } }

    /// The phone is on another network, or on none.
    public func networkChanged(isOffline: Bool) {
        self.isOffline = isOffline
        all.forEach { $0.isOffline = isOffline }
        if isAwake { all.forEach { $0.check() } }
    }
    @ObservationIgnored private var isOffline = false

    // MARK: Adding and removing

    /// Starts connecting with what was scanned or pasted. The Mac joins `links` once it took this phone's key.
    public func setUp(_ text: String) -> Result<PhoneLink, RemoteSetupLink.Problem> {
        RemoteSetupLink.read(text).map { setup in
            let link = PhoneLink(setUp: setup, known: links.first { $0.mac.isSame(as: setup) }?.id, world: world)
            link.isOffline = isOffline
            link.onAdded = { [weak self, weak link] in if let link { self?.add(link) } }
            newcomer = link
            link.wake()
            return link
        }
    }

    /// Connects one that was found. It joins `links` once both people said yes, or at once when this phone knows it.
    public func connect(_ found: PhoneFoundMac) -> PhoneLink {
        newcomer?.refuse()
        let link = PhoneLink(meet: found, known: known(found.sign)?.mac, world: world)
        link.isOffline = isOffline
        link.onAdded = { [weak self, weak link] in if let link { self?.add(link) } }
        newcomer = link
        link.wake()
        return link
    }

    /// The one with this mark, if it is connected already.
    public func known(_ sign: String) -> PhoneLink? { links.first { RemoteDirect.sign(of: $0.mac.host) == sign } }

    private func add(_ link: PhoneLink) {
        readAgain()
        // Set up a second time: it stays where it was in the list.
        let place = links.firstIndex { $0.id == link.id || $0.mac.host == link.mac.host } ?? links.count
        if place < links.count {
            let old = links.remove(at: place)
            link.takeOver(old)
            forget(old)
        }
        links.insert(link, at: place)
        newcomer = nil
        isUnread = false
        follow(link)
        saveNow()
        saveKeptChanges(urgent: true, explicit: true)
    }

    /// Takes it off this phone. That Mac still lists the phone until it is removed there.
    public func remove(_ link: PhoneLink) {
        links.removeAll { $0 === link }
        orphanedDesignChanges.removeAll { $0.mac == link.id }
        isUnread = false
        forget(link)
        saveNow()
        saveKeptChanges(urgent: true, explicit: true)
    }

    private func forget(_ link: PhoneLink) {
        link.onKeep = nil
        link.onKeptChanges = nil
        // Else that Mac would go on writing alerts for this phone. One that isn't connected now does, until the phone is removed there
        // too; they are listed without a sound (`PhoneAlert.Found.forAnother`).
        if link.hasAlerts, link.isOn {
            // Closing the line right behind the words could swallow them.
            link.press({ .alerts(id: $0, on: false, account: nil) }) { _ in link.sleep() }
            Task { [second = world.second] in
                try? await Task.sleep(for: .seconds(2 * second))
                link.sleep()
            }
        } else {
            link.sleep()
        }
        link.stopUploads()
        link.media.forget()
        link.forgetAlerts()
        world.keys.remove(link.mac.keyName)
    }

    // MARK: Alerts

    /// Certain that nothing should ring here: not so while the list can't be read.
    public var wantsNoAlerts: Bool { !isUnread && !links.contains(where: \.hasAlerts) }

    private func link(of alert: PhoneAlert) -> PhoneLink? { links.first { $0.mac.alertKey == alert.key } }

    /// Result of answering `Allow Once` from a notification.
    public enum QuickAllowOutcome: Equatable, Sendable {
        case allowed
        /// Not safe to approve from a notification or owner confirmation did not succeed. Zero answer was sent.
        case needsReview(String)
        /// Confirmed not sent / rejected before taking effect (unreachable, wrong key, request gone, explicit host refusal, or expired before send).
        case failed(String)
        /// The answer may already have been sent (e.g. background task expired or connection dropped while awaiting acknowledgment). Check in-app before retrying.
        case uncertain(String)
    }

    public enum OwnerCheck: Equatable, Sendable {
        case yes, no, noPasscode
    }

    /// Tracks whether `allowOnce` has handed the answer to `link.press` so background expiration can distinguish unsent failure from unknown outcome.
    @MainActor public final class QuickAllowSendState {
        public fileprivate(set) var didStartSending = false
        public init() {}
    }

    /// Returns the single safe `allow_once` option for a live `RemoteAsk` when the notification did NOT omit material approval context,
    /// or `nil` when the prompt requires in-app review.
    /// Rejects shell commands (`execute`), file/network/delete actions (`edit`, `delete`, `move`, `read`, `search`, `fetch`),
    /// non-empty inputs/details/changes/paths (including Codex permission grants), plans, held steps, remote machines, questions, truncated prompts,
    /// `allow_always`, and ambiguous multiple `allow_once` options.
    public static func quickAllowOption(for ask: RemoteAsk) -> RemoteAsk.Option? {
        guard ask.question == nil,
              ask.machine == nil,
              ask.isHeld != true,
              ask.tool.plan == nil,
              ask.tool.isCut != true,
              ask.tool.changes?.isEmpty != false,
              ask.tool.paths?.isEmpty != false else {
            return nil
        }
        let kind = ask.tool.kind.lowercased()
        let omittedKinds: Set<String> = ["execute", "edit", "delete", "move", "read", "search", "fetch"]
        guard !omittedKinds.contains(kind) else { return nil }
        let input = (ask.tool.input ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = (ask.tool.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let emptyValues: Set<String> = ["", "{}", "[]", "null", "\"\""]
        guard emptyValues.contains(input), emptyValues.contains(detail) else { return nil }
        let phoneAsk = PhoneAsk(ask, takesLasting: false)
        guard !phoneAsk.isCut, !phoneAsk.isPlan, !phoneAsk.isHeld, phoneAsk.machine == nil else { return nil }
        let once = phoneAsk.allow.filter { $0.kind == "allow_once" && RemotePhoneLimits.mayAnswer(kind: $0.kind) }
        guard once.count == 1, let option = once.first, !option.name.lowercased().contains("always") else { return nil }
        return option
    }

    /// Sends a single-use `allow_once` answer for an explicitly eligible permission alert after verifying the live request,
    /// matching project ID, and honoring the owner-confirmation setting.
    /// Defaults to requiring owner confirmation and failing closed (`confirmOwner = { _ in .no }`).
    public func allowOnce(
        _ opened: PhoneAlert,
        within seconds: Double,
        requiresOwnerConfirmation: Bool = true,
        isForeground: Bool = true,
        confirmOwner: @escaping @MainActor (String) async -> OwnerCheck = { _ in .no },
        sendState: QuickAllowSendState? = nil
    ) async -> QuickAllowOutcome {
        readAgain()
        guard PhoneAlertNote.allowsQuickAllow(opened.alert) else {
            return .needsReview("Open Aere Agents to review this request.")
        }
        guard let link = link(of: opened) else { return .failed("That Mac isn\u{2019}t on this iPhone any more.") }
        guard let expectedProject = opened.alert.project,
              let chat = opened.alert.chat,
              let askID = opened.alert.ask else {
            return .needsReview("Open Aere Agents to review this request.")
        }
        if requiresOwnerConfirmation, !isForeground {
            return .needsReview("Open Aere Agents to confirm and review this request.")
        }
        declining[link.id, default: 0] += 1
        defer {
            declining[link.id] = declining[link.id].flatMap { $0 > 1 ? $0 - 1 : nil }
            if declining[link.id] == nil, !isAwake { link.sleep() }
        }
        link.wake()
        let end = Date().addingTimeInterval(seconds)
        while !link.isOn, Date() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { return .failed("Timed out before sending. Open Aere Agents to review it.") }
        guard link.isOn else { return .failed("\(link.name) couldn\u{2019}t be reached, so it still waits.") }

        link.watch(chat)
        defer { link.unwatch(chat) }
        while link.chats[chat] == nil, !link.gone.contains(chat), Date() < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled else { return .failed("Timed out before sending. Open Aere Agents to review it.") }
        guard !link.gone.contains(chat), let liveChat = link.chats[chat] else {
            return .failed("That request is no longer waiting.")
        }
        guard liveChat.project == expectedProject else {
            return .needsReview("That request doesn\u{2019}t match this project. Open Aere Agents to review it.")
        }
        guard let liveAsk = liveChat.state.ask else {
            return .failed("That request is no longer waiting.")
        }
        guard liveAsk.id == askID else {
            return .needsReview("The request changed. Open Aere Agents to review it.")
        }
        guard let option = Self.quickAllowOption(for: liveAsk) else {
            return .needsReview("Open Aere Agents to review this request.")
        }

        if requiresOwnerConfirmation {
            switch await confirmOwner("Allow this on \(link.name)") {
            case .yes:
                break
            case .no:
                return .needsReview("Open Aere Agents to review this request.")
            case .noPasscode:
                return .needsReview("This iPhone has no passcode, so anyone holding it could allow this. Set one in Settings first.")
            }
            guard !Task.isCancelled else { return .failed("Timed out before sending. Open Aere Agents to review it.") }
            // Re-verify the watched chat/project/request after confirmation (the agent may have moved on while confirming).
            guard !link.gone.contains(chat),
                  let freshChat = link.chats[chat],
                  freshChat.project == expectedProject,
                  let freshAsk = freshChat.state.ask,
                  freshAsk.id == askID,
                  let freshOption = Self.quickAllowOption(for: freshAsk),
                  freshOption.id == option.id else {
                return .needsReview("The request changed. Open Aere Agents to review it.")
            }
        }

        guard !Task.isCancelled else { return .failed("Timed out before sending. Open Aere Agents to review it.") }
        guard link.isOn else { return .failed("\(link.name) couldn\u{2019}t be reached, so it still waits.") }
        let late = Task { try? await Task.sleep(for: .seconds(max(1, end.timeIntervalSinceNow))); if !Task.isCancelled, !isAwake { link.sleep() } }
        defer { late.cancel() }
        sendState?.didStartSending = true
        let problem = await link.press { .answer(id: $0, chat: chat, request: askID, option: option.id, words: nil) }
        guard let problem else { return .allowed }
        if problem == link.unsure || Task.isCancelled {
            return .uncertain("Delivery couldn\u{2019}t be confirmed. Open Aere Agents to check whether it was already allowed before trying again.")
        }
        return .failed(problem)
    }

    /// The person's No on an alert, with the app not on screen: gets the line to that Mac, says it, and lets go again. Returns why it
    /// isn't done, in words.
    public func decline(_ opened: PhoneAlert, within seconds: Double) async -> String? {
        readAgain()
        guard let link = link(of: opened) else { return "That Mac isn\u{2019}t on this iPhone any more." }
        guard let chat = opened.alert.chat, let ask = opened.alert.ask, let deny = opened.alert.deny else { return "Open the app to answer this." }
        // Two alerts of one Mac may be answered right after each other.
        declining[link.id, default: 0] += 1
        defer {
            declining[link.id] = declining[link.id].flatMap { $0 > 1 ? $0 - 1 : nil }
            if declining[link.id] == nil, !isAwake { link.sleep() }
        }
        link.wake()
        let end = Date().addingTimeInterval(seconds)
        while !link.isOn, Date() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard link.isOn, !Task.isCancelled else { return "\(link.name) couldn\u{2019}t be reached, so it still waits." }
        // The line can break before the answer comes.
        let late = Task { try? await Task.sleep(for: .seconds(max(1, end.timeIntervalSinceNow))); if !Task.isCancelled, !isAwake { link.sleep() } }
        defer { late.cancel() }
        return await link.press { .answer(id: $0, chat: chat, request: ask, option: deny, words: nil) }
    }

    /// Where an alert leads. Nil: nowhere (a try), or its Mac isn't on this phone.
    public func place(of opened: PhoneAlert) -> (link: PhoneLink, project: UUID, chat: UUID)? {
        guard let link = link(of: opened), let project = opened.alert.project, let chat = opened.alert.chat else { return nil }
        return (link, project, chat)
    }

    /// The question an alert is about is over: that Mac was asked, and says so.
    public func isOver(_ opened: PhoneAlert) -> Bool {
        guard let link = link(of: opened) else { return !isUnread }
        guard link.isFresh, let chat = opened.alert.chat, let ask = opened.alert.ask else { return false }
        return link.thread(chat)?.question != "\(chat.uuidString)|\(ask)"
    }

    // MARK: Keeping

    private func follow(_ link: PhoneLink) {
        link.onKeep = { [weak self] in self?.saveSoon() }
        link.onKeptChanges = { [weak self] urgent in self?.saveKeptChanges(urgent: urgent, explicit: true) }
    }

    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        saving?.cancel()
        saving = nil
        guard !isUnread, let file, let data = try? Self.encoder.encode(links.map(\.kept)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: file, options: .atomic)
        #endif
    }

    /// Snapshots offline design edits on `@MainActor`, debounces non-urgent saves, and encodes/writes atomically off `@MainActor`.
    private func saveKeptChanges(urgent: Bool, explicit: Bool) {
        guard !isChangesLocked, designChangesFile != nil else { return }
        // Don't overwrite a corrupt file on a passive sleep when nothing new happened.
        let isExplicit = explicit || savingChanges != nil
        if !isExplicit, isChangesUnread { return }
        if urgent {
            savingChanges?.cancel()
            savingChanges = nil
            enqueueKeptChangesWrite(explicit: isExplicit)
            return
        }
        savingChanges?.cancel()
        savingChanges = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.savingChanges = nil
            self.enqueueKeptChangesWrite(explicit: isExplicit)
        }
    }

    private func enqueueKeptChangesWrite(explicit: Bool) {
        guard !isChangesLocked, let designChangesFile else { return }
        let backupCorrupt = explicit && isChangesUnread
        if backupCorrupt { isChangesUnread = false }
        let items = KeptDesignChange.bounded(orphanedDesignChanges + links.flatMap(\.allKeptChanges))
        let previous = pendingChangesWrite
        let writer = designChangesWriter
        pendingChangesWrite = Task {
            await previous?.value
            await writer.write(items, to: designChangesFile, backupCorrupt: backupCorrupt)
        }
    }

    /// Flushes any debounced or in-flight offline design edit write and waits for disk completion.
    public func flushKeptChanges() async {
        if savingChanges != nil {
            saveKeptChanges(urgent: true, explicit: true)
        }
        await pendingChangesWrite?.value
    }
}
