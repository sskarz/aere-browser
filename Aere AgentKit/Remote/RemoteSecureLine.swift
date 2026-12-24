//
//  RemoteSecureLine.swift
//  AereAgentKit
//
//  (Your Machines, simpler, 2026-12-23) The line between two Aeres that talk to each other directly, without SSH
//  (docs/features/your-machines.md, "The direct connection"). This file is only the bytes: it has no socket, so every way a
//  line can break is tried in tests.
//
//    1. The one that dials sends "AEREDIRECT", a version and a key made for this line only (X25519). The other answers with
//       the same, and says nothing at all to anyone who doesn't begin like that.
//    2. Both make two keys of it, one for each direction (HKDF-SHA256). Everything after that is sealed (ChaCha20-Poly1305)
//       with a counter: a frame that was changed, repeated, left out or moved doesn't open, and the line is over.
//    3. Nobody has proved who they are yet. `RemoteHandshake` does that inside the line, and signs `binding`, which is made of
//       both keys of step 1. Someone in between has another line with each side, so the signatures and the six digits don't
//       match (`RemoteTranscriptDigest`).
//
//  One line carries both directions of use: on `asks` the Mac that dialled opens the other's projects, on `back` the other way
//  round. So when only one of the two can reach the other, both can still work.
//

#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation

nonisolated public struct RemoteSecureLine: Sendable {
    public enum Side: Sendable { case dials, listens }

    public enum Channel: UInt8, Sendable {
        /// The Mac that dialled is the client.
        case asks = 0
        /// The Mac that listened is the client.
        case back = 1
        /// Who is there, before anything else (`RemoteDirectWord`).
        case word = 2
    }

    public enum Kind: UInt8, Sendable {
        /// One line of that channel, as on an SSH connection, without its newline.
        case line = 0
        /// That channel is over; the other one goes on. A new handshake may follow.
        case end = 1
        /// The client begins on that channel: what was under way there before is over. `payload`: a number of its own, which the other
        /// side sends back, so that a late answer to the use before isn't taken for this one's.
        case begin = 2
    }

    public struct Frame: Equatable, Sendable {
        public var channel: Channel
        public var kind: Kind
        public var payload: Data
        public init(_ channel: Channel, _ kind: Kind = .line, _ payload: Data = Data()) {
            self.channel = channel
            self.kind = kind
            self.payload = payload
        }
    }

    public enum Problem: Error, Equatable, Sendable {
        /// Something else answers on that port.
        case notAere
        /// An Aere whose lines this one can't speak.
        case otherVersion(UInt8)
        /// A frame that doesn't open: changed on the way, or not from the same sender.
        case broken
        case tooLong
    }

    /// The line's own version, apart from `RemoteWire.version`: how the keys are made and what a frame looks like.
    public static let spoken: UInt8 = 1
    private static let magic = Data("AEREDIRECT".utf8)
    private static let openingBytes = magic.count + 1 + 32
    private static let tagBytes = 16
    /// Until the other side has proved who it is, it can't make this one keep much.
    public static let strangerBytes = 64 * 1024

    private let side: Side
    private let own = Curve25519.KeyAgreement.PrivateKey()
    private var keys: (send: SymmetricKey, receive: SymmetricKey)?
    private var sent: UInt64 = 0, received: UInt64 = 0
    /// Starts at index 0 always. The frames before `at` were read.
    private var buffer = Data()
    private var at = 0
    private var problem: Problem?
    /// The other side is known by now: whole chats may come.
    public var isTrusted = false
    /// What both handshakes on this line sign. Nil: the keys aren't there yet.
    public private(set) var binding: String?

    public init(_ side: Side) { self.side = side }

    public var isOpen: Bool { keys != nil && problem == nil }

    /// The one that dials sends this first.
    public var opening: Data { Self.magic + [Self.spoken] + own.publicKey.rawRepresentation }

    /// What came in, and all the frames in it. `answer`: to be sent at once.
    mutating func receive(_ data: Data) throws -> (answer: Data?, frames: [Frame]) {
        let answer = try take(data)
        var frames: [Frame] = []
        while let frame = try next() { frames.append(frame) }
        return (answer, frames)
    }

    /// What came in. The answer is to be sent at once, before the frames are read with `next()`. After a problem nothing more is read
    /// or sealed.
    public mutating func take(_ data: Data) throws -> Data? {
        try noting { line in
            line.buffer.append(data)
            guard line.keys == nil, try line.agree() else { return nil }
            return line.side == .listens ? line.opening : nil
        }
    }

    /// The next frame, one at a time: what one of them says may make the line trusted for the one after it. Nil: not all of it is here.
    public mutating func next() throws -> Frame? {
        try noting { line in
            while true {
                switch try line.read() {
                case .none: return nil
                // A channel or a kind this version doesn't know is from a newer Aere: skipped, as everywhere on this wire.
                case .some(nil): continue
                case .some(let frame): return frame
                }
            }
        }
    }

    private mutating func noting<T>(_ work: (inout Self) throws -> T) throws -> T {
        if let problem { throw problem }
        do { return try work(&self) } catch let found as Problem {
            problem = found
            buffer = Data()
            at = 0
            throw found
        }
    }

    /// Nil: the line isn't open, or `payload` is longer than a line may be.
    public mutating func seal(_ frame: Frame) -> Data? {
        guard problem == nil, let keys, frame.payload.count <= RemoteWire.maxLineBytes, sent < .max else { return nil }
        let plain = Data([frame.channel.rawValue, frame.kind.rawValue]) + frame.payload
        let length = Self.length(plain.count + Self.tagBytes)
        guard let nonce = Self.nonce(sent), let box = try? ChaChaPoly.seal(plain, using: keys.send, nonce: nonce, authenticating: length) else { return nil }
        sent += 1
        return length + box.ciphertext + box.tag
    }

    // MARK: The keys

    /// False: not all of the other side's opening is here yet.
    private mutating func agree() throws -> Bool {
        // The first wrong byte is enough: a web server's answer isn't waited for.
        let start = buffer.prefix(Self.magic.count)
        guard start == Self.magic.prefix(start.count) else { throw Problem.notAere }
        if buffer.count > Self.magic.count {
            let theirs = buffer[Self.magic.count]
            guard theirs == Self.spoken else { throw Problem.otherVersion(theirs) }
        }
        guard buffer.count >= Self.openingBytes else { return false }
        let theirs = Data(buffer.prefix(Self.openingBytes))
        guard let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs.suffix(32)),
              let secret = try? own.sharedSecretFromKeyAgreement(with: key) else { throw Problem.broken }
        // First what the one that dialled said, on both sides.
        let both = SHA256.hash(data: side == .dials ? opening + theirs : theirs + opening)
        func made(_ from: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(both), sharedInfo: Data("aere-direct from the one that \(from)".utf8), outputByteCount: 32)
        }
        let dialled = made("dialled"), listened = made("listened")
        keys = side == .dials ? (dialled, listened) : (listened, dialled)
        binding = Data(both).base64EncodedString()
        buffer = Data(buffer.dropFirst(Self.openingBytes))
        return true
    }

    // MARK: Frames

    /// Outer nil: not all of it is here yet. Inner nil: nothing this version knows.
    private mutating func read() throws -> Frame?? {
        guard let keys else { return .none }
        guard buffer.count - at >= 4 else {
            shorten(always: true)
            return .none
        }
        let head = Data(buffer[at..<at + 4])
        let count = head.reduce(0) { $0 << 8 | Int($1) }
        guard count >= Self.tagBytes + 2 else { throw Problem.broken }
        guard count <= (isTrusted ? RemoteWire.maxLineBytes + 2 : Self.strangerBytes) + Self.tagBytes else { throw Problem.tooLong }
        guard buffer.count - at >= 4 + count else {
            shorten(always: true)
            return .none
        }
        let from = at + 4, end = from + count
        guard let nonce = Self.nonce(received),
              let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: buffer[from..<end - Self.tagBytes], tag: buffer[end - Self.tagBytes..<end]),
              let plain = try? ChaChaPoly.open(box, using: keys.receive, authenticating: head) else { throw Problem.broken }
        received += 1
        at = end
        shorten(always: false)
        guard let channel = Channel(rawValue: plain[plain.startIndex]), let kind = Kind(rawValue: plain[plain.startIndex + 1]) else { return .some(nil) }
        return Frame(channel, kind, Data(plain.dropFirst(2)))
    }

    /// Lets go of what was read. Not after every small frame: the rest would be copied each time.
    private mutating func shorten(always: Bool) {
        guard at > 0, always || at == buffer.count || at > 1024 * 1024 else { return }
        buffer = Data(buffer.dropFirst(at))
        at = 0
    }

    private static func length(_ count: Int) -> Data { withUnsafeBytes(of: UInt32(count).bigEndian) { Data($0) } }
    private static func nonce(_ count: UInt64) -> ChaChaPoly.Nonce? {
        try? ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.littleEndian) { Data($0) })
    }
}
