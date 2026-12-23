//
//  PhoneMacs.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) Every Mac this phone was let in by, kept in one file. No secret is in it: those are in the keychain
//  (`PhoneKeys`).
//

import AereAgentKit
import Foundation
import Observation

@MainActor @Observable
public final class PhoneMacs {
    public private(set) var links: [PhoneLink] = []
    @ObservationIgnored private let world: PhoneWorld
    /// Nil: nothing is kept.
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var isAwake = false
    @ObservationIgnored private var saving: Task<Void, Never>?

    public init(file: URL?, world: PhoneWorld) {
        self.file = file
        self.world = world
        let macs = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? Self.decoder.decode([PhoneMac].self, from: $0) } ?? []
        links = macs.map { PhoneLink($0, world: world) }
        links.forEach(follow)
    }

    /// Not kept anywhere (`PhoneDemo`).
    init(_ macs: [PhoneMac], world: PhoneWorld) {
        file = nil
        self.world = world
        links = macs.map { PhoneLink($0, world: world) }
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
        links.forEach { $0.wake() }
    }

    public func sleep() {
        isAwake = false
        links.forEach { $0.sleep() }
        saveNow()
    }

    /// Before the app leaves: up to `seconds` for what the person just pressed to arrive.
    public func finishPresses(within seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while links.contains(where: \.hasPresses), Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// The phone is on another network.
    public func check() { if isAwake { links.forEach { $0.check() } } }

    // MARK: Adding and removing

    /// Starts connecting with what was scanned or pasted. The Mac joins `links` once it took this phone's key.
    public func setUp(_ text: String) -> Result<PhoneLink, RemoteSetupLink.Problem> {
        RemoteSetupLink.read(text).map { setup in
            let link = PhoneLink(setUp: setup, world: world)
            link.onAdded = { [weak self, weak link] in if let link { self?.add(link) } }
            link.wake()
            return link
        }
    }

    private func add(_ link: PhoneLink) {
        // Set up a second time: it stays where it was in the list.
        let place = links.firstIndex { $0.mac.host == link.mac.host } ?? links.count
        if place < links.count { forget(links.remove(at: place)) }
        links.insert(link, at: place)
        follow(link)
        saveNow()
    }

    /// Takes it off this phone. That Mac still lists the phone until it is removed there.
    public func remove(_ link: PhoneLink) {
        links.removeAll { $0 === link }
        forget(link)
        saveNow()
    }

    private func forget(_ link: PhoneLink) {
        link.onKeep = nil
        link.sleep()
        world.keys.remove(link.mac.keyName)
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
        guard let file, let data = try? Self.encoder.encode(links.map(\.mac)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: file, options: .atomic)
        #endif
    }
}
