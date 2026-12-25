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

    /// A guess, until the machine says what it is: most people leave the kind in the name ("Sam\u{2019}s Mac mini", "sams-macbook-pro").
    public init(named name: String) {
        let words = name.lowercased().split { !$0.isLetter }.map(String.init), all = words.joined()
        self = if all.contains("macbook") { .macBook }
            else if all.contains("macmini") || words.contains("mini") { .macMini }
            else if all.contains("macstudio") { .macStudio }
            else if words.contains(where: { $0.hasPrefix("imac") }) { .iMac }
            else if all.contains("macpro") { .macPro }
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

    /// The machine said where it is now. With Tailscale off there for the moment it doesn't name those addresses, and on a Wi-Fi that keeps
    /// devices apart they are the only way back to it: the ones from before stay.
    public func keepingTailscale(of old: RemoteDirectRoute?) -> RemoteDirectRoute {
        guard let old, !addresses.contains(where: RemoteWhere.isTailscale) else { return self }
        let kept = old.addresses.filter(RemoteWhere.isTailscale).prefix(RemoteDirect.maxAddresses / 2)
        return RemoteDirectRoute(addresses: Array(addresses.prefix(RemoteDirect.maxAddresses - kept.count)) + Array(kept), port: port)
    }

    public struct Place: Equatable, Sendable {
        public var address: String
        public var port: UInt16
        /// The first contact over Tailscale can take some seconds.
        public var isTailscale: Bool { RemoteWhere.isTailscale(address) }
    }

    /// Everywhere to try. On its own network Bonjour knows the port of today; over Tailscale nobody does, and Aere there may have
    /// another one since it was opened anew. So there every port is tried, which takes a machine that proves which one it is.
    public func places(everyPort: Bool) -> [Place] {
        let known = addresses.prefix(RemoteDirect.maxAddresses), numbers = known.filter { RemoteWhere.isTailscale($0) && !$0.hasSuffix(".ts.net") }
        let more = everyPort ? numbers.flatMap { address in RemoteDirect.ports.filter { $0 != port }.map { Place(address: address, port: $0) } } : []
        return known.map { Place(address: $0, port: port) } + more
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

/// What a machine says to whoever asks while its Your Machines page is open, and otherwise only to the person's own machines on Tailscale.
nonisolated public struct RemoteNearby: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String
    /// `RemoteDirect.sign(of:)` its key: enough to see that it is one that is connected already.
    public var sign: String
    /// Its numbers on the person's Tailscale network: on a Wi-Fi that keeps devices apart, where Bonjour still gets through, they are the
    /// only way to it. Empty: Tailscale is off there. Nil: an Aere from before this, which doesn't say.
    public var addresses: [String]?
    public var port: UInt16?
    public init(name: String, kind: String, sign: String, addresses: [String]? = nil, port: UInt16? = nil) {
        self.name = name
        self.kind = kind
        self.sign = sign
        self.addresses = addresses
        self.port = port
    }

    public var route: RemoteDirectRoute { RemoteDirectRoute(addresses: addresses ?? [], port: port ?? RemoteDirect.ports.lowerBound) }
}

/// What a machine's page shows as a code, for a device that can't see it on the network: "aere-mac:…". Nothing in it is a secret and
/// it lets nobody in. It only says where to knock; both people still compare the number.
nonisolated public struct RemoteDirectInvite: Codable, Equatable, Sendable {
    public static let scheme = "aere-mac:"
    public var version = 1
    public var name: String
    public var kind: String
    public var sign: String
    public var route: RemoteDirectRoute

    enum CodingKeys: String, CodingKey { case version = "v", name = "n", kind = "k", sign = "i", route = "r" }

    public init(name: String, kind: RemoteMachineKind, sign: String, route: RemoteDirectRoute) {
        self.name = name
        self.kind = kind.rawValue
        self.sign = sign
        self.route = route
    }

    public var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Self.scheme + RemoteLinkText.encoded((try? encoder.encode(self)) ?? Data())
    }

    /// Nil: it is something else, a setup link say.
    public static func read(_ pasted: String) -> Result<RemoteDirectInvite, RemoteSetupLink.Problem>? {
        guard pasted.count <= 8_000, let start = pasted.range(of: scheme, options: .caseInsensitive) else { return nil }
        // A chat app put line breaks in it, or words stand after it.
        let rest = pasted[start.upperBound...], whole = rest.filter { !$0.isWhitespace }, first = rest.drop(while: \.isWhitespace).prefix { !$0.isWhitespace }
        let answer = read(data: RemoteLinkText.decoded(whole))
        if case .failure(.unreadable) = answer { return read(data: RemoteLinkText.decoded(String(first))) }
        return answer
    }

    private static func read(data: Data?) -> Result<RemoteDirectInvite, RemoteSetupLink.Problem> {
        struct Version: Decodable { var v: Int }
        guard let data, let version = try? JSONDecoder().decode(Version.self, from: data) else { return .failure(.unreadable) }
        guard version.v == 1 else { return .failure(version.v > 1 ? .newer : .unreadable) }
        guard var invite = try? JSONDecoder().decode(Self.self, from: data), RemoteDirect.isSign(invite.sign), let route = invite.route.cleaned else { return .failure(.unreadable) }
        invite.name = RemoteNames.cleaned(invite.name)
        invite.route = route
        return .success(invite)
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
        var record = ["name": name, "kind": nearby.kind]
        // "-": Tailscale is off, which is something else than an Aere that doesn't say.
        nearby.addresses.map { record["at"] = $0.isEmpty ? "-" : $0.prefix(maxNumbers).joined(separator: ",") }
        nearby.port.map { record["port"] = String($0) }
        return record
    }

    /// A Mac has one number on Tailscale, or one more where it is signed in twice.
    private static let maxNumbers = 4

    /// Another machine wrote this. Nil: it isn't looking for others now.
    public static func nearby(service: String, record: [String: String]) -> RemoteNearby? {
        guard isSign(service), let name = record["name"], !name.isEmpty else { return nil }
        // Anybody on this network can write one: only numbers of Tailscale, never a name that is looked up somewhere.
        let addresses = record["at"].map { $0.split(separator: ",").map(String.init).filter { RemoteWhere.isTailscale($0) && !$0.hasSuffix(".ts.net") }.prefix(maxNumbers) }
        return RemoteNearby(name: RemoteNames.cleaned(name), kind: RemoteMachineKind(said: record["kind"]).rawValue, sign: service,
                            addresses: addresses.map(Array.init), port: record["port"].flatMap(UInt16.init).flatMap { $0 >= 1024 ? $0 : nil })
    }
}
