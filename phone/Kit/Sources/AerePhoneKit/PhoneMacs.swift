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

@MainActor @Observable
public final class PhoneMacs {
    public private(set) var links: [PhoneLink] = []
    @ObservationIgnored private let world: PhoneWorld
    /// Nil: nothing is kept.
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var isAwake = false
    /// The one being set up, not in `links` yet: it comes and goes with the app too.
    @ObservationIgnored private weak var newcomer: PhoneLink?
    /// What was kept couldn't be read (a newer version wrote it?): it isn't written over until a Mac is added.
    @ObservationIgnored private var isUnread = false
    private var all: [PhoneLink] { links + [newcomer].compactMap { link in link.flatMap { new in links.contains { $0 === new } ? nil : new } } }
    /// Those a No is on its way to (`decline`): iOS starts the app for it without a screen, which looks as if it left.
    @ObservationIgnored private var declining: [UUID: Int] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?

    public init(file: URL?, world: PhoneWorld) {
        self.file = file
        self.world = world
        let data = file.flatMap { try? Data(contentsOf: $0) }
        // Each by itself: one that can't be read doesn't take the others with it.
        let read = data.flatMap { try? Self.decoder.decode([Kept].self, from: $0) }
        let macs = read?.compactMap(\.mac) ?? []
        isUnread = data == nil ? file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false : macs.count != read?.count
        links = macs.map { PhoneLink($0, world: world) }
        links.forEach(follow)
    }

    /// Not kept anywhere (`PhoneDemo`).
    init(_ macs: [PhoneMac], world: PhoneWorld) {
        file = nil
        self.world = world
        links = macs.map { PhoneLink($0, world: world) }
    }

    private struct Kept: Decodable {
        var mac: PhoneMac?
        init(from decoder: any Decoder) throws { mac = try? PhoneMac(from: decoder) }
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

    // MARK: The app comes and goes

    public func wake() {
        isAwake = true
        all.forEach { $0.wake() }
    }

    public func sleep() {
        isAwake = false
        all.filter { declining[$0.id] == nil }.forEach { $0.sleep() }
        saveNow()
    }

    /// Before the app leaves: up to `seconds` for what the person just pressed to arrive.
    public func finishPresses(within seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while !Task.isCancelled, links.contains(where: \.hasPresses), Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// The phone is on another network.
    public func check() { if isAwake { all.forEach { $0.check() } } }

    // MARK: Adding and removing

    /// Starts connecting with what was scanned or pasted. The Mac joins `links` once it took this phone's key.
    public func setUp(_ text: String) -> Result<PhoneLink, RemoteSetupLink.Problem> {
        RemoteSetupLink.read(text).map { setup in
            let link = PhoneLink(setUp: setup, world: world)
            link.onAdded = { [weak self, weak link] in if let link { self?.add(link) } }
            newcomer = link
            link.wake()
            return link
        }
    }

    private func add(_ link: PhoneLink) {
        // Set up a second time: it stays where it was in the list.
        let place = links.firstIndex { $0.mac.host == link.mac.host } ?? links.count
        if place < links.count { forget(links.remove(at: place)) }
        links.insert(link, at: place)
        newcomer = nil
        isUnread = false
        follow(link)
        saveNow()
    }

    /// Takes it off this phone. That Mac still lists the phone until it is removed there.
    public func remove(_ link: PhoneLink) {
        links.removeAll { $0 === link }
        isUnread = false
        forget(link)
        saveNow()
    }

    private func forget(_ link: PhoneLink) {
        link.onKeep = nil
        link.sleep()
        link.forgetAlerts()
        world.keys.remove(link.mac.keyName)
    }

    // MARK: Alerts

    /// The person's No on an alert, with the app not on screen: gets the line to that Mac, says it, and lets go again. Returns why it
    /// isn't done, in words.
    public func decline(_ alert: RemoteAlert, within seconds: Double) async -> String? {
        guard let link = links.first(where: { $0.mac.host == alert.host }) else { return "That Mac isn\u{2019}t on this iPhone any more." }
        guard let chat = alert.chat, let ask = alert.ask, let deny = alert.deny else { return "Open the app to answer this." }
        // Two alerts of one Mac may be answered right after each other.
        declining[link.id, default: 0] += 1
        defer {
            declining[link.id] = declining[link.id].flatMap { $0 > 1 ? $0 - 1 : nil }
            if declining[link.id] == nil, !isAwake { link.sleep() }
        }
        link.wake()
        let end = Date().addingTimeInterval(seconds)
        while !link.isOn, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        guard link.isOn else { return "\(link.name) couldn\u{2019}t be reached, so it still waits." }
        // The line can break before the answer comes.
        let late = Task { try? await Task.sleep(for: .seconds(max(1, end.timeIntervalSinceNow))); if !Task.isCancelled, !isAwake { link.sleep() } }
        defer { late.cancel() }
        return await link.press { .answer(id: $0, chat: chat, request: ask, option: deny, words: nil) }
    }

    /// Where an alert leads, once that Mac is on this phone.
    public func place(of alert: RemoteAlert) -> (link: PhoneLink, project: UUID, chat: UUID)? {
        guard let link = links.first(where: { $0.mac.host == alert.host }), let project = alert.project, let chat = alert.chat else { return nil }
        return (link, project, chat)
    }

    /// The question an alert is about is over: that Mac was asked, and says so.
    public func isOver(_ alert: RemoteAlert) -> Bool {
        guard let link = links.first(where: { $0.mac.host == alert.host }) else { return true }
        guard link.isFresh, let chat = alert.chat, let ask = alert.ask else { return false }
        return link.thread(chat)?.question != "\(chat.uuidString)|\(ask)"
    }

    // MARK: Keeping

    private func follow(_ link: PhoneLink) {
        link.onKeep = { [weak self] in self?.saveSoon() }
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
        guard !isUnread, let file, let data = try? Self.encoder.encode(links.map(\.mac)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: file, options: .atomic)
        #endif
    }
}
