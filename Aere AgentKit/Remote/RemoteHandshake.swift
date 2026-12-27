//
//  RemoteHandshake.swift
//  AereAgentKit
//
//  (Your Machines, step 1, 2026-12-22) How a device and the Mac it opens know each other. SSH already decided who may log
//  in; this decides which devices may use Aere's agents there, one by one, so that one can be removed without touching the
//  person's SSH keys, and so that a program on the host that connects by itself still needs the person's Allow.
//
//    device → host   hello       its public key, its name, a hash of its random bytes
//    host → device   challenge   the host's public key, its name, random bytes, signed
//    device → host   prove       the same, signed by the device, and now the random bytes themselves
//    host → device   welcome     a device it allowed before
//                    waiting     a new one: both Macs show the same six digits until the person answers there
//                    refused     with the reason
//
//  Both signatures and the six digits are made from everything said before them (`digest`), so a message changed on the way
//  gives other digits. Each side fixes its random bytes before it knows the other's: the device by the hash, the host by
//  answering it. So someone in between, who meets each Mac separately, can't choose bytes that make both show the same digits.
//  But a device knows the digits from `challenge` on, before anybody is asked, and can leave and begin again: each `challenge` is
//  one chance in a million. So whoever takes the host's side counts them (`RemoteHost.mayTry`, `HostDevices.mayTry`), not the questions.
//

#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation

nonisolated public enum RemoteGreeting: Codable, Equatable, Sendable {
    /// `sealed`: the hash of the bytes that `prove` shows.
    /// `kind`: `RemoteDeviceKind`, since version 2.
    case hello(version: Int, oldest: Int, device: String, name: String, sealed: String, kind: String? = nil)
    case challenge(version: Int, host: String, name: String, nonce: String, signature: String)
    case prove(signature: String, nonce: String)
    case waiting(code: String)
    /// `app`: the host's Aere version, for "needs a newer Aere".
    case welcome(app: String)
    case refused(RemoteRefusal)
}

/// (iPhone, 2026-12-23) What a device is. A phone gets lost more easily than a Mac, so the host lets it do less
/// (`RemotePhoneLimits`).
nonisolated public enum RemoteDeviceKind: String, Codable, Equatable, Sendable {
    case mac, phone

    /// What a device calls itself. One this Aere doesn't know may do as little as a phone.
    public init(said: String?) { self = said == nil || said == RemoteDeviceKind.mac.rawValue ? .mac : .phone }
}

nonisolated public enum RemoteRefusal: String, Codable, Equatable, Sendable {
    /// The person pressed Don't Allow there, or nobody answered.
    case denied
    /// It asked again too soon after a Don't Allow, or another device is being asked about.
    case tryLater
    /// "Let my other devices open this Mac's projects" is off there.
    case sharingOff
    /// The two Aeres have no version of this in common: the host's is older / the device's is older.
    case hostIsOlder
    case deviceIsOlder
    /// Aere isn't open there, or its agents are switched off (said by the `aere` helper).
    case notOpen
    /// A chat's own agent on the host tried to connect.
    case notForAgents
    /// The signature or the order of messages was wrong.
    case wrongProof
    /// (Direct connection) It doesn't know the device, and its Your Machines page isn't open, so nobody is asked.
    case notLooking
    /// (Direct connection) Nobody answered the question there in time.
    case unanswered
}

/// `aere devices allow`, between the helper and the Aere on the same Mac: who asks, what the person typed, what came of it.
nonisolated public struct RemoteDeviceQuestion: Codable, Equatable, Sendable {
    public var name: String
    public var code: String
    public init(name: String, code: String) { self.name = name; self.code = code }
}
nonisolated public struct RemoteDeviceAnswer: Codable, Equatable, Sendable {
    /// The digits that were on screen: another device may be asking by now.
    public var code: String
    public var allow: Bool
    public init(code: String, allow: Bool) { self.code = code; self.allow = allow }
}
nonisolated public struct RemoteDeviceResult: Codable, Equatable, Sendable {
    public var problem: String?
    public init(problem: String?) { self.problem = problem }
}

/// A device's or a host's lasting identity: an Ed25519 key kept in its Keychain. `id` is the public half.
nonisolated public struct RemoteIdentity: Sendable {
    private let key: Curve25519.Signing.PrivateKey
    public let id: String

    public init() { self.init(key: Curve25519.Signing.PrivateKey()) }

    /// Nil: not a key.
    public init?(secret: Data) {
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret) else { return nil }
        self.init(key: key)
    }

    private init(key: Curve25519.Signing.PrivateKey) {
        self.key = key
        id = key.publicKey.rawRepresentation.base64EncodedString()
    }

    /// This Mac's word that the person allowed `device` here. A list of devices alone is a setting any program of this user
    /// can write; this needs the key in the Keychain.
    /// The kind is part of it: a phone in that list can't be made a Mac by changing a word.
    public func voucher(for device: String, kind: RemoteDeviceKind = .mac) -> String { sign(Self.allowed(device, kind)) }
    public func vouched(for device: String, kind: RemoteDeviceKind = .mac, _ voucher: String?) -> Bool {
        voucher.map { Self.isSigned(Self.allowed(device, kind), by: id, $0) } ?? false
    }
    private static func allowed(_ device: String, _ kind: RemoteDeviceKind) -> Data {
        Data((kind == .mac ? "aere-allowed \(device)" : "aere-allowed \(kind.rawValue) \(device)").utf8)
    }

    /// "I am here", on the direct line with this `binding` and no other (`RemoteDirectWord.itsMe`).
    public func presence(on binding: String) -> String { sign(Self.here(binding)) }
    /// Whether the machine with the key `id` said so.
    public static func isPresence(_ proof: String, of id: String, on binding: String) -> Bool { isSigned(here(binding), by: id, proof) }
    private static func here(_ binding: String) -> Data { Data("aere-direct here \(binding)".utf8) }

    /// For the Keychain only.
    public var secret: Data { key.rawRepresentation }

    func sign(_ data: Data) -> String { ((try? key.signature(for: data)) ?? Data()).base64EncodedString() }

    /// A public key, written the one way it is written here.
    static func isID(_ text: String) -> Bool { Data(base64Encoded: text).map { $0.count == 32 && $0.base64EncodedString() == text } ?? false }

    static func isSigned(_ data: Data, by id: String, _ signature: String) -> Bool {
        guard let raw = Data(base64Encoded: id), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let signature = Data(base64Encoded: signature) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}

/// Everything both sides said, for the signatures and the six digits.
nonisolated struct RemoteTranscriptDigest {
    private let bytes: Data

    /// `kind`: as the device said it. An Aere that speaks version 1 doesn't know of it, so it isn't in that one's.
    /// `binding`: of the direct line this is said on (`RemoteSecureLine.binding`); nil over SSH. Someone in between has another
    /// one with each side.
    init(version: Int, device: String, deviceName: String, deviceSealed: String, kind: String?, host: String, hostName: String, hostNonce: String,
         binding: String? = nil) {
        var hash = SHA256()
        for part in ["aere-attach", String(version), device, deviceName, deviceSealed, host, hostName, hostNonce] + (version >= 2 ? [kind ?? ""] : [])
            + (binding.map { ["direct", $0] } ?? []) {
            // Its length first: "ab" + "c" is not "a" + "bc".
            var length = UInt32(part.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { hash.update(bufferPointer: $0) }
            hash.update(data: Data(part.utf8))
        }
        bytes = Data(hash.finalize())
    }

    func signed(by side: Side) -> Data { Data("aere-attach \(side.rawValue) ".utf8) + bytes }
    enum Side: String { case host, device }

    /// "482 913". `deviceNonce`: the bytes under `deviceSealed`.
    func code(deviceNonce: String) -> String {
        let hash = SHA256.hash(data: Data("aere-attach code ".utf8) + bytes + Data(deviceNonce.utf8))
        let number = hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let digits = String(number)
        let six = String(repeating: "0", count: 6 - digits.count) + digits
        return six.prefix(3) + " " + six.suffix(3)
    }
}

nonisolated enum RemoteNonce {
    static let bytes = 32
    static func make() -> String { Data((0..<bytes).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString() }
    static func sealed(_ nonce: String) -> String { Data(SHA256.hash(data: Data("aere-attach nonce ".utf8) + Data(nonce.utf8))).base64EncodedString() }
    static func isOne(_ text: String) -> Bool { Data(base64Encoded: text)?.count == bytes }
}

/// The side that opens another Mac's projects.
nonisolated public struct RemoteDeviceHandshake: Sendable {
    public enum Step: Equatable, Sendable {
        case send(RemoteGreeting)
        /// The person has to allow this device on the host: show these digits.
        case showCode(String)
        case welcome(host: String, hostName: String, app: String)
        case refused(RemoteRefusal)
        /// The Mac answering isn't the one this machine was added as.
        case otherHost(name: String)
    }

    private let identity: RemoteIdentity
    private let name: String
    private let kind: RemoteDeviceKind
    private let nonce = RemoteNonce.make()
    /// The host this machine was the last time. Nil: the first time.
    private let knownHost: String?
    private let binding: String?
    private let allowsOwnKey: Bool
    private var host: (id: String, name: String)?
    private var code: String?

    /// `allowsOwnKey`: a machine doesn't take itself for another one, except where it was connected before to one with the same key, as a
    /// Mac that was set up from its backup has. (Tests: one process plays both.)
    public init(identity: RemoteIdentity, name: String, kind: RemoteDeviceKind = .mac, knownHost: String?, binding: String? = nil, allowsOwnKey: Bool = false) {
        self.identity = identity
        self.binding = binding
        self.allowsOwnKey = allowsOwnKey
        self.kind = kind
        self.name = RemoteNames.cleaned(name)
        self.knownHost = knownHost
    }

    public var hello: RemoteGreeting {
        .hello(version: RemoteWire.version, oldest: oldest, device: identity.id, name: name, sealed: RemoteNonce.sealed(nonce), kind: kind.rawValue)
    }

    /// A phone wants a host that knows what a phone is and holds it to its limits.
    private var oldest: Int { kind == .mac ? RemoteWire.oldestVersion : 2 }

    public mutating func receive(_ greeting: RemoteGreeting) -> Step {
        switch greeting {
        case .refused(let why):
            return .refused(why)
        case .challenge(let version, let id, let hostName, let hostNonce, let signature):
            guard host == nil, RemoteIdentity.isID(id), allowsOwnKey || id != identity.id, RemoteNonce.isOne(hostNonce) else { return .refused(.wrongProof) }
            guard version >= oldest else { return .refused(.hostIsOlder) }
            guard version <= RemoteWire.version else { return .refused(.deviceIsOlder) }
            let digest = RemoteTranscriptDigest(version: version, device: identity.id, deviceName: name, deviceSealed: RemoteNonce.sealed(nonce),
                                                kind: kind.rawValue, host: id, hostName: hostName, hostNonce: hostNonce, binding: binding)
            guard RemoteIdentity.isSigned(digest.signed(by: .host), by: id, signature) else { return .refused(.wrongProof) }
            if let knownHost, knownHost != id { return .otherHost(name: RemoteNames.cleaned(hostName)) }
            host = (id, RemoteNames.cleaned(hostName))
            code = digest.code(deviceNonce: nonce)
            return .send(.prove(signature: identity.sign(digest.signed(by: .device)), nonce: nonce))
        case .waiting:
            // Its own digits, never the ones sent: they only match if both sides heard the same.
            guard let code else { return .refused(.wrongProof) }
            return .showCode(code)
        case .welcome(let app):
            guard let host else { return .refused(.wrongProof) }
            return .welcome(host: host.id, hostName: host.name, app: String(app.prefix(40)))
        case .hello, .prove:
            return .refused(.wrongProof)
        }
    }
}

/// The side whose projects are opened.
nonisolated public struct RemoteHostHandshake: Sendable {
    public enum Step: Equatable, Sendable {
        case send(RemoteGreeting)
        /// It holds the key it says it does. Whether it may come in is the caller's to say.
        case proved(device: String, name: String, kind: RemoteDeviceKind, code: String)
        case refuse(RemoteRefusal)
    }

    private let identity: RemoteIdentity
    private let name: String
    private let binding: String?
    private let allowsOwnKey: Bool
    private let nonce = RemoteNonce.make()
    private var device: (id: String, name: String, kind: RemoteDeviceKind, sealed: String, digest: RemoteTranscriptDigest)?
    private var isDone = false

    /// `allowsOwnKey`: as in `RemoteDeviceHandshake`.
    public init(identity: RemoteIdentity, name: String, binding: String? = nil, allowsOwnKey: Bool = false) {
        self.identity = identity
        self.binding = binding
        self.allowsOwnKey = allowsOwnKey
        self.name = RemoteNames.cleaned(name)
    }

    public mutating func receive(_ greeting: RemoteGreeting) -> Step {
        switch greeting {
        case .hello(let version, let oldest, let id, let deviceName, let sealed, let kind) where device == nil:
            guard version >= RemoteWire.oldestVersion else { return .refuse(.deviceIsOlder) }
            guard oldest <= RemoteWire.version else { return .refuse(.hostIsOlder) }
            guard RemoteIdentity.isID(id), allowsOwnKey || id != identity.id, RemoteNonce.isOne(sealed), deviceName == RemoteNames.cleaned(deviceName)
            else { return .refuse(.wrongProof) }
            let spoken = min(version, RemoteWire.version)
            let digest = RemoteTranscriptDigest(version: spoken, device: id, deviceName: deviceName, deviceSealed: sealed,
                                                kind: kind, host: identity.id, hostName: name, hostNonce: nonce, binding: binding)
            device = (id, deviceName, RemoteDeviceKind(said: kind), sealed, digest)
            return .send(.challenge(version: spoken, host: identity.id, name: name, nonce: nonce,
                                    signature: identity.sign(digest.signed(by: .host))))
        case .prove(let signature, let shown) where !isDone:
            guard let device, RemoteNonce.isOne(shown), RemoteNonce.sealed(shown) == device.sealed,
                  RemoteIdentity.isSigned(device.digest.signed(by: .device), by: device.id, signature) else {
                return .refuse(.wrongProof)
            }
            isDone = true
            return .proved(device: device.id, name: device.name, kind: device.kind, code: device.digest.code(deviceNonce: shown))
        default:
            return .refuse(.wrongProof)
        }
    }
}

/// A Mac's name as the other side shows it: one line, nothing that hides or turns text around, at most 60 characters.
nonisolated public enum RemoteNames {
    public static func cleaned(_ name: String) -> String {
        let kept = name.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: false
            default: true
            }
        }
        let text = String(String.UnicodeScalarView(kept)).split(separator: " ").joined(separator: " ")
        let short = String(text.prefix(60)).trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? "Unnamed Mac" : short
    }
}
