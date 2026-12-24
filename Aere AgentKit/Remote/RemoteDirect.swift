//
//  RemoteDirect.swift
//  AereAgentKit
//
//  (Your Machines, simpler, 2026-12-23) How two Aeres find each other for the direct connection, and what one says of itself
//  before it is known (docs/features/your-machines.md, "The direct connection").
//

#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation

/// What a machine looks like, for its icon.
nonisolated public enum RemoteMachineKind: String, Codable, CaseIterable, Equatable, Sendable {
    case macBook, macMini, macStudio, iMac, macPro, linux, phone
    /// A Mac this Aere has no picture of.
    case mac

    /// From another Aere, which may know more kinds.
    public init(said: String?) { self = said.flatMap(Self.init) ?? .mac }

    /// `model`: `hw.model` ("Mac14,3", which since 2022 no longer says what it is, or "MacBookPro18,1"). `product`: what the
    /// Mac's own registry calls it ("MacBook Pro (14-inch, 2023)"). `hasBattery`: of the Macs only a MacBook has one.
    public init(model: String, product: String?, hasBattery: Bool) {
        let words = [product, model].compactMap { $0?.lowercased().filter { !$0.isWhitespace } }
        func says(_ part: String) -> Bool { words.contains { $0.contains(part) } }
        self = if hasBattery || says("macbook") { .macBook }
            else if says("macmini") { .macMini }
            else if says("macstudio") { .macStudio }
            else if says("imac") { .iMac }
            else if says("macpro") { .macPro }
            else { .mac }
    }
}

/// Where a machine can be reached directly.
nonisolated public struct RemoteDirectRoute: Codable, Equatable, Sendable {
    /// Its names and addresses, on its own network and with Tailscale.
    public var addresses: [String]
    public var port: UInt16
    public init(addresses: [String], port: UInt16) {
        self.addresses = addresses
        self.port = port
    }

    /// Another machine said this: only what can be an address, and not too many.
    public var cleaned: RemoteDirectRoute? {
        var seen = Set<String>()
        let good = addresses.filter { address in
            // As it is: no port, no name in front, nothing `RemoteTarget` had to take off.
            address.count <= 253 && RemoteTarget(address).map { $0.destination == address && $0.port == nil && !address.contains("@") } == true && seen.insert(address).inserted
        }
        return port >= 1024 && !good.isEmpty ? RemoteDirectRoute(addresses: Array(good.prefix(RemoteDirect.maxAddresses)), port: port) : nil
    }
}

/// What a machine says of itself to one it knows.
nonisolated public struct RemoteAbout: Codable, Equatable, Sendable {
    /// `RemoteMachineKind`.
    public var kind: String
    /// Nil: it can't be reached directly now.
    public var route: RemoteDirectRoute?
    public init(kind: RemoteMachineKind, route: RemoteDirectRoute?) {
        self.kind = kind.rawValue
        self.route = route
    }
}

/// What a machine says to whoever asks while its Your Machines page is open, and never otherwise.
nonisolated public struct RemoteNearby: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String
    /// `RemoteDirect.sign(of:)` its key: enough to see that it is one that is connected already.
    public var sign: String
    public init(name: String, kind: String, sign: String) {
        self.name = name
        self.kind = kind
        self.sign = sign
    }
}

/// Said on `RemoteSecureLine.Channel.word`, before any handshake.
nonisolated public enum RemoteDirectWord: Codable, Equatable, Sendable {
    case whoAreYou
    /// Nil: its page isn't open, so it doesn't say.
    case me(RemoteNearby?)
    /// Is the machine with this sign here (`RemoteDirect.sign`)? Another Mac may have its address now.
    case areYou(sign: String)
    /// Its word for that, signed for this very line (`RemoteIdentity.presence`): signs can be read off the network, so anybody could say
    /// yes. Nil: it is another one.
    case itsMe(proof: String?)
    /// The person there pressed Connect. Without it nobody is asked: a Mac that was removed here comes back by itself and doesn't know yet.
    case connects
}

nonisolated public enum RemoteDirect {
    /// The port Aere listens on, and the ones after it where another program (or another person's Aere on the same Mac) has it.
    public static let ports: ClosedRange<UInt16> = 47_370...47_373
    public static let service = "_aere-direct._tcp"
    public static let maxAddresses = 8

    /// A short mark of a machine's key. A paired machine is found by it without its name being said to the whole network.
    public static func sign(of id: String) -> String {
        SHA256.hash(data: Data("aere-direct sign \(id)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    public static func isSign(_ text: String) -> Bool { text.count == 16 && text.allSatisfy { $0.isHexDigit && $0.isASCII } }

    /// What goes into the Bonjour record while the page is open. The service itself is named by the sign.
    public static func record(of nearby: RemoteNearby) -> [String: String] {
        // A record's entry holds 255 bytes with its key.
        var name = nearby.name
        while name.utf8.count > 200 { name.removeLast() }
        return ["name": name, "kind": nearby.kind]
    }

    /// Another machine wrote this. Nil: it isn't looking for others now.
    public static func nearby(service: String, record: [String: String]) -> RemoteNearby? {
        guard isSign(service), let name = record["name"], !name.isEmpty else { return nil }
        return RemoteNearby(name: RemoteNames.cleaned(name), kind: RemoteMachineKind(said: record["kind"]).rawValue, sign: service)
    }
}
