//
//  RemoteSetup.swift
//  AereAgentKit
//
//  (Your Machines, step 1, 2026-12-22) Connecting two Macs for someone who never set up SSH (docs/features/your-machines.md,
//  "The setup guide"). The host makes a setup link; the person pastes it in Aere on the other Mac. In it: where the host is,
//  its SSH host key (so the other Mac knows it reached the right one) and a key that works for ten minutes. With that key the
//  other Mac gets as far as `aere attach` and nothing else: no Terminal, no files, no tunnels. The person still compares six
//  digits and presses Allow on the host; only then the host takes the other Mac's own lasting key, just as restricted, and the
//  one from the link is taken out again.
//
//  This file is the text of it all: OpenSSH's key formats, the link, and the lines in `~/.ssh/authorized_keys`.
//

#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation

/// An Ed25519 key `ssh` can use, made by Aere for one pair of Macs.
nonisolated public struct RemoteSSHKey: Equatable, Sendable {
    /// The private half, 32 bytes.
    public let secret: Data
    private let publicBytes: Data

    public init() { self.init(key: Curve25519.Signing.PrivateKey()) }

    /// Nil: not a key.
    public init?(secret: Data) {
        guard secret.count == 32, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret) else { return nil }
        self.init(key: key)
    }

    private init(key: Curve25519.Signing.PrivateKey) {
        secret = key.rawRepresentation
        publicBytes = key.publicKey.rawRepresentation
    }

    private static let type = "ssh-ed25519"

    /// "ssh-ed25519 AAAA…", without a comment.
    public var publicLine: String { Self.type + " " + publicBlob.base64EncodedString() }

    private var publicBlob: Data { Self.field(Data(Self.type.utf8)) + Self.field(publicBytes) }

    /// What `ssh -i` reads ("-----BEGIN OPENSSH PRIVATE KEY-----"), without a passphrase: PROTOCOL.key in OpenSSH.
    public var privateFile: String {
        // Twice the same number: how ssh tells a wrong passphrase. There is none here.
        let check = Self.number(0x6165_7265)
        var inner = check + check + Self.field(Data(Self.type.utf8)) + Self.field(publicBytes) + Self.field(secret + publicBytes)
            + Self.field(Data("aere".utf8))
        var padding: UInt8 = 1
        while inner.count % 8 != 0 { inner.append(padding); padding += 1 }
        var file = Data("openssh-key-v1\0".utf8)
        for part in ["none", "none", ""] { file += Self.field(Data(part.utf8)) }
        file += Self.number(1) + Self.field(publicBlob) + Self.field(inner)
        let text = file.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(text)\n-----END OPENSSH PRIVATE KEY-----\n"
    }

    private static func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private static func field(_ data: Data) -> Data { number(UInt32(data.count)) + data }

    /// `line` without its comment, if it is one Ed25519 public key and nothing else (no options, no second line).
    public static func cleanedPublicLine(_ line: String) -> String? {
        guard !line.contains(where: \.isNewline) else { return nil }
        let words = line.split(separator: " ").map(String.init)
        guard (2...3).contains(words.count), words[0] == type, let blob = Data(base64Encoded: words[1]),
              blob.count == 51, blob.starts(with: field(Data(type.utf8)) + number(32)) else { return nil }
        return words[0] + " " + words[1]
    }
}

/// What the host shows and the other Mac reads: "aere-setup:…".
nonisolated public struct RemoteSetupLink: Codable, Equatable, Sendable {
    public static let scheme = "aere-setup:"
    /// How long its key works.
    public static let lifetime: TimeInterval = 10 * 60
    public static let maxAddresses = 8
    /// A name or number of a Tailscale network (100.64.0.0/10).
    public static func isTailscale(_ address: String) -> Bool {
        if address.hasSuffix(".ts.net") { return true }
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    public var version: Int
    /// The host's name for people, its id (`RemoteIdentity.id`), and the account there.
    public var name: String
    public var host: String
    public var user: String
    /// Where it may be reached, the best first.
    public var addresses: [String]
    /// Its SSH host key ("ssh-ed25519 AAAA…").
    public var hostKey: String
    /// The key that works for ten minutes.
    public var secret: Data
    public var expires: Date

    enum CodingKeys: String, CodingKey {
        case version = "v", name = "n", host = "h", user = "u", addresses = "a", hostKey = "k", secret = "s", expires = "e"
    }

    public init(name: String, host: String, user: String, addresses: [String], hostKey: String, secret: Data, expires: Date) {
        version = 1
        self.name = name
        self.host = host
        self.user = user
        self.addresses = addresses
        self.hostKey = hostKey
        self.secret = secret
        self.expires = expires
    }

    public var text: String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(self)) ?? Data()
        return Self.scheme + data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public enum Problem: Error, Equatable, Sendable {
        /// Not a setup link, or only a part of one.
        case unreadable
        case expired
        /// Made by an Aere that is newer than this one.
        case newer
    }

    /// Reads what the person pasted: line breaks and spaces a chat app put in are fine.
    public static func read(_ pasted: String, now: Date = Date()) -> Result<RemoteSetupLink, Problem> {
        let whole = read(joined: pasted, now: now)
        guard case .failure(.unreadable) = whole, let start = pasted.range(of: scheme, options: .caseInsensitive) else { return whole }
        // Words stand after it: "Sent from my Mac".
        return read(joined: String(pasted[start.lowerBound...].prefix { !$0.isWhitespace }), now: now)
    }

    private static func read(joined pasted: String, now: Date) -> Result<RemoteSetupLink, Problem> {
        var text = pasted.filter { !$0.isWhitespace }
        guard text.count <= 8_000, let start = text.range(of: scheme, options: .caseInsensitive) else { return .failure(.unreadable) }
        text = String(text[start.upperBound...]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        struct Version: Decodable { var v: Int }
        guard let data = Data(base64Encoded: text), let version = try? decoder.decode(Version.self, from: data) else { return .failure(.unreadable) }
        guard version.v == 1 else { return .failure(version.v > 1 ? .newer : .unreadable) }
        guard var link = try? decoder.decode(RemoteSetupLink.self, from: data) else { return .failure(.unreadable) }
        link.name = RemoteNames.cleaned(link.name)
        // Everything that ends up on ssh's command line or in a file it reads is checked, as if someone else had made the link.
        link.addresses = link.addresses.prefix(maxAddresses).filter { RemoteTarget(link.user + "@" + $0)?.port == nil && RemoteTarget(link.user + "@" + $0) != nil }
        guard !link.addresses.isEmpty, RemoteSSHKey(secret: link.secret) != nil, Data(base64Encoded: link.host)?.count == 32,
              let hostKey = RemoteSSHKey.cleanedPublicLine(link.hostKey)
        else { return .failure(.unreadable) }
        link.hostKey = hostKey
        // A little late is fine: the two Macs' clocks differ. The host's own clock decides.
        guard link.expires.addingTimeInterval(60) > now else { return .failure(.expired) }
        return .success(link)
    }
}

/// The lines Aere keeps in the host's `~/.ssh/authorized_keys`. Every other line stays as it is, byte for byte.
nonisolated public enum RemoteAuthorizedKeys {
    /// Aere's lines end with one of these.
    static let setupMark = "aere-setup"
    static let deviceMark = "aere-device-"

    /// A line that lets `key` start `aere attach` and nothing else. `expires`: only until then. Nil: a path that can't be written
    /// into it safely.
    public static func line(key: String, helperPath: String, device: String? = nil, expires: Date? = nil) -> String? {
        guard let key = RemoteSSHKey.cleanedPublicLine(key), RemoteSSH.isPlainPath(helperPath) else { return nil }
        var options = "restrict"
        if let expires { options += ",expiry-time=\"\(stamp(expires))\"" }
        options += ",command=\"'\(helperPath)' attach\""
        return options + " " + key + " " + (device.map { deviceMark + tag($0) } ?? setupMark)
    }

    /// A device's id as a word in a comment.
    static func tag(_ device: String) -> String {
        SHA256.hash(data: Data(device.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// sshd reads this in UTC with the Z (OpenSSH 9.1 and later; macOS 26 has 10).
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        return formatter.string(from: date)
    }

    public static func adding(_ line: String, to text: String) -> String {
        text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + line + "\n"
    }

    /// Without the setup links' keys.
    public static func removingSetup(from text: String) -> String { removing(setupMark, from: text) }
    /// Without `device`'s key.
    public static func removing(device: String, from text: String) -> String { removing(deviceMark + tag(device), from: text) }

    private static func removing(_ mark: String, from text: String) -> String {
        // Cut at "\n" only, so a file with other line ends comes out as it went in.
        let lines = text.components(separatedBy: "\n")
        return lines.filter { line in !(line.hasPrefix("restrict,") && line.hasSuffix(" " + mark)) }.joined(separator: "\n")
    }
}

/// What a Mac that was set up with a link is reached with: its own key and host key, never the person's SSH settings.
nonisolated public struct RemoteOwnKeyRoute: Codable, Equatable, Sendable {
    public var user: String
    public var addresses: [String]
    public var hostKey: String

    public init(user: String, addresses: [String], hostKey: String) {
        self.user = user
        self.addresses = addresses
        self.hostKey = hostKey
    }

    /// The name its host key is kept under, whatever address it is reached at.
    static let alias = "aere-machine"
    /// The text of the file `ssh` finds the host key in.
    public var knownHosts: String { Self.alias + " " + hostKey + "\n" }

    /// `keyFile`: the private key (0600); `knownHostsFile`: `knownHosts`. Nil: an address or path that isn't safe to use.
    public func arguments(address: String, keyFile: String, knownHostsFile: String) -> [String]? {
        guard let target = RemoteTarget(user + "@" + address), target.port == nil,
              RemoteSSH.isPlainPath(keyFile), RemoteSSH.isPlainPath(knownHostsFile) else { return nil }
        // No config file: nothing of the person's SSH setup is needed, and nothing in it gets in the way.
        var arguments = ["-F", "none", "-T"]
        for option in RemoteSSH.sharedOptions + [
            "IdentitiesOnly=yes", "IdentityAgent=none", "PreferredAuthentications=publickey",
            "StrictHostKeyChecking=yes", "HostKeyAlias=\(Self.alias)", "HostKeyAlgorithms=ssh-ed25519", "UpdateHostKeys=no",
            // Quoted: ssh cuts this one at spaces ("Application Support").
            "UserKnownHostsFile=\"\(knownHostsFile)\"", "GlobalKnownHostsFile=none",
        ] { arguments += ["-o", option] }
        // That Mac runs its own command for this key, whatever is asked here.
        return arguments + ["-i", keyFile, "--", target.destination, "aere attach"]
    }
}
