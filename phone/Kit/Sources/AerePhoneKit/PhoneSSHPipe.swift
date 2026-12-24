//
//  PhoneSSHPipe.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) The line from an iPhone to a Mac. iOS has no `ssh` program to start, so this speaks SSH itself (Apple's
//  swift-nio-ssh). It takes the same key, host key and `aere attach` command as `RemoteSSHPipe` on a Mac, and passes the same
//  lines (docs/features/iphone-app.md).
//
//  All of a Mac's addresses are tried at once. The first machine that proves it is that Mac (its host key) gets this phone's
//  key; no other machine is ever offered it.
//
//  On an iPhone it goes through Apple's Network framework, which wakes the phone's radio and Tailscale's VPN; on Linux (the
//  tests) through plain sockets.
//

import AereAgentKit
import Crypto
import Foundation
import NIOCore
import NIOFoundationCompat
import NIOSSH
#if canImport(Network)
import Network
import NIOTransportServices
#else
import NIOPosix
#endif

/// Why a line ended, in the parts the app has words for.
public enum PhoneSSHEnd: Equatable, Sendable {
    /// Nothing answers at any address, or only other machines do.
    case unreachable
    /// The same, but at one address a machine answers that takes no SSH. It may be that Mac, with Remote Login off.
    case maybeRefused
    /// iOS keeps this app from the network the phone is in: the person said no to its question about the local network, or hasn't answered.
    case localNetworkOff
    /// It answers, but nothing takes SSH there: Remote Login is off.
    case refused
    /// The machine at its only address isn't that Mac: its host key isn't the one from the setup link.
    case hostKeyChanged
    /// That Mac doesn't take this phone's key (it was removed there, or the setup link ran out).
    case keyRefused
    /// `aere attach` ended by itself. `said`: what it wrote to its error output.
    case exited(Int, said: String)
    case lost
    /// A direct line, which knows the reason.
    case other(RemoteTrouble)
}

public enum PhonePipeEvent: Equatable, Sendable {
    /// That Mac let this phone in, and `aere attach` starts.
    /// `binding`: of a direct line, which the handshake has to name (`RemoteSecureLine.binding`). Nil over SSH.
    case opened(binding: String?)
    /// Without its newline.
    case line(Data)
    /// Part of a long line came.
    case more
    /// The last one. Not after `close()`.
    case ended(PhoneSSHEnd)
}

public struct PhoneRoute: Equatable, Sendable {
    public var user: String
    public var addresses: [String]
    public var port: Int
    /// "ssh-ed25519 AAAA…"
    public var hostKey: String

    public init(user: String, addresses: [String], port: Int = 22, hostKey: String) {
        self.user = user
        self.addresses = addresses
        self.port = port
        self.hostKey = hostKey
    }

    public init(_ route: RemoteOwnKeyRoute) { self.init(user: route.user, addresses: route.addresses, hostKey: route.hostKey) }
}

/// A line to a Mac. The tests have one without a network.
public protocol PhonePipe: AnyObject, Sendable {
    var events: AsyncStream<PhonePipeEvent> { get }
    /// `line` without its newline.
    func send(_ line: Data)
    func close()
}

/// Everything here runs on one event loop.
public final class PhoneSSHPipe: PhonePipe, @unchecked Sendable {
    #if canImport(Network)
    private static let group = NIOTSEventLoopGroup(loopCount: 1, defaultQoS: .userInitiated)
    private static func bootstrap(_ loop: EventLoop) -> NIOTSConnectionBootstrap {
        // A line that died without a word is noticed, also while that Mac waits for its person and nothing is said.
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        return NIOTSConnectionBootstrap(group: loop).tcpOptions(tcp)
    }
    #else
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private static func bootstrap(_ loop: EventLoop) -> ClientBootstrap {
        ClientBootstrap(group: loop).channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
    }
    #endif

    public let events: AsyncStream<PhonePipeEvent>
    private let say: AsyncStream<PhonePipeEvent>.Continuation
    private let loop = PhoneSSHPipe.group.next()
    private let command: String
    // From here on only on `loop`.
    /// The connections that are still being tried.
    private var trying: [Int: Channel?] = [:]
    private var failures: [PhoneSSHEnd] = []
    /// The one that is that Mac.
    private var chosen: Int?
    private var connection: Channel?
    private var session: Channel?
    private var waiting: [Data] = []
    private var isOver = false
    private var reason: PhoneSSHEnd?
    /// Addresses iOS doesn't let this app look for.
    fileprivate var forbidden: Set<Int> = []
    fileprivate var said = ""

    /// Starts at once. `seconds`: how long that Mac has to answer and let this phone in.
    public init(_ route: PhoneRoute, key: Data, command: String = "aere attach", seconds: Int64 = 12) {
        (events, say) = AsyncStream.makeStream(of: PhonePipeEvent.self)
        self.command = command
        let hostKey = try? NIOSSHPublicKey(openSSHPublicKey: route.hostKey)
        let secret = try? Curve25519.Signing.PrivateKey(rawRepresentation: key)
        loop.execute {
            guard let hostKey, let secret else { return self.end(.keyRefused) }
            guard !route.addresses.isEmpty else { return self.end(.unreachable) }
            for number in route.addresses.indices { self.trying[number] = .some(nil) }
            for (number, address) in route.addresses.enumerated() {
                self.connect(number, to: address, port: route.port, user: route.user, key: secret, hostKey: hostKey, seconds: seconds)
            }
            self.loop.scheduleTask(in: .seconds(seconds + 3)) { if self.session == nil { self.end(self.chosen == nil ? self.summary : .lost) } }
        }
    }

    private func connect(_ number: Int, to address: String, port: Int, user: String, key: Curve25519.Signing.PrivateKey,
                         hostKey: NIOSSHPublicKey, seconds: Int64) {
        Self.bootstrap(loop)
            .connectTimeout(.seconds(seconds))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let client = SSHClientConfiguration(userAuthDelegate: OneKey(user: user, key: key, pipe: self),
                                                        serverAuthDelegate: OneHost(key: hostKey, number: number, pipe: self))
                    let ssh = NIOSSHHandler(role: .client(client), allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandlers([ssh, Failures()])
                    #if canImport(Network)
                    try channel.pipeline.syncOperations.addHandler(Refusals(number: number, pipe: self))
                    #endif
                }
            }
            .connect(host: address, port: port)
            .whenComplete { result in
                switch result {
                case .failure(let error): self.failed(number, Self.isRefused(error) ? .refused : .unreachable)
                case .success(let channel):
                    // It was over before this one answered.
                    guard !self.isOver, self.chosen == nil || self.chosen == number else { return channel.close(promise: nil) }
                    channel.closeFuture.whenComplete { _ in self.closed(number) }
                    if self.chosen == number { self.open(channel) } else { self.trying[number] = .some(channel) }
                }
            }
    }

    private static func isRefused(_ error: any Error) -> Bool {
        #if canImport(Network)
        return String(describing: error).contains("Connection refused")
        #else
        guard let failure = error as? NIOConnectionError else { return false }
        return failure.connectionErrors.contains { ($0.error as? IOError)?.errnoCode == ECONNREFUSED }
        #endif
    }

    /// One address is out.
    fileprivate func failed(_ number: Int, _ why: PhoneSSHEnd) {
        guard !isOver, chosen == nil, trying.removeValue(forKey: number) != nil else { return }
        failures.append(why)
        guard trying.isEmpty else { return }
        end(summary)
    }

    private var summary: PhoneSSHEnd {
        if !forbidden.isEmpty { return .localNetworkOff }
        // Another machine that answers at one address says nothing when that Mac may be at another, out of reach.
        if failures.contains(.unreachable) || !trying.isEmpty { return failures.contains(.refused) ? .maybeRefused : .unreachable }
        return failures.contains(.hostKeyChanged) ? .hostKeyChanged : .refused
    }

    private func closed(_ number: Int) {
        if chosen == number { end(.lost) } else { failed(number, .unreachable) }
    }

    /// The machine at address `number` showed `isThatMac`'s host key. False: go no further with it.
    fileprivate func met(_ number: Int, isThatMac: Bool) -> Bool {
        guard !isOver else { return false }
        // Asked again with every change of keys, after an hour or a gigabyte or when the Mac wants it.
        guard chosen == nil else { return chosen == number && isThatMac }
        guard isThatMac else {
            failed(number, .hostKeyChanged)
            return false
        }
        chosen = number
        let others = trying.filter { $0.key != number }.compactMap(\.value)
        let mine = trying[number] ?? nil
        trying = [:]
        for channel in others { channel.close(promise: nil) }
        // Not now: this is called from inside the SSH handler. Nil: its keys were exchanged before `connect` said so.
        if let mine { loop.execute { self.open(mine) } }
        return true
    }

    private func open(_ channel: Channel) {
        guard !isOver else { return channel.close(promise: nil) }
        connection = channel
        let made = channel.eventLoop.makePromise(of: Channel.self)
        do {
            let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
            // Waits by itself until this phone is let in.
            ssh.createChannel(made, channelType: .session) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandlers([Lines(pipe: self, command: self.command), Failures()])
                }
            }
        } catch {
            made.fail(error)
        }
        made.futureResult.whenComplete { result in
            guard case .success(let child) = result, !self.isOver else { return self.end(.lost) }
            self.session = child
            self.say.yield(.opened(binding: nil))
            for line in self.waiting { self.write(line, to: child) }
            self.waiting = []
        }
    }

    public func send(_ line: Data) {
        loop.execute {
            guard !self.isOver else { return }
            if let session = self.session { self.write(line, to: session) } else { self.waiting.append(line) }
        }
    }

    private func write(_ line: Data, to channel: Channel) {
        var buffer = channel.allocator.buffer(capacity: line.count + 1)
        buffer.writeData(line)
        buffer.writeInteger(UInt8(ascii: "\n"))
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
    }

    public func close() { loop.execute { self.finish() } }

    fileprivate func take(_ line: Data) { if !isOver { say.yield(.line(line)) } }
    fileprivate func tookPart() { if !isOver { say.yield(.more) } }

    /// What ends it is known before the connection closes.
    fileprivate func note(_ why: PhoneSSHEnd) { reason = reason ?? why }

    fileprivate func end(_ why: PhoneSSHEnd) {
        guard !isOver else { return }
        say.yield(.ended(reason ?? why))
        finish()
    }

    private func finish() {
        guard !isOver else { return }
        isOver = true
        for case let channel? in trying.values { channel.close(promise: nil) }
        trying = [:]
        waiting = []
        connection?.close(promise: nil)
        say.finish()
    }
}

/// Offers this phone's key once: a second question means it was refused.
private final class OneKey: NIOSSHClientUserAuthenticationDelegate {
    private let user: String, key: Curve25519.Signing.PrivateKey, pipe: PhoneSSHPipe
    private var isOffered = false

    init(user: String, key: Curve25519.Signing.PrivateKey, pipe: PhoneSSHPipe) {
        self.user = user
        self.key = key
        self.pipe = pipe
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard !isOffered, availableMethods.contains(.publicKey) else {
            nextChallengePromise.succeed(nil)
            return pipe.end(.keyRefused)
        }
        isOffered = true
        nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .privateKey(.init(privateKey: .init(ed25519Key: key)))))
    }
}

private final class OneHost: NIOSSHClientServerAuthenticationDelegate {
    private let key: NIOSSHPublicKey, number: Int, pipe: PhoneSSHPipe
    struct NotIt: Error {}

    init(key: NIOSSHPublicKey, number: Int, pipe: PhoneSSHPipe) {
        self.key = key
        self.number = number
        self.pipe = pipe
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        if pipe.met(number, isThatMac: hostKey == key) { validationCompletePromise.succeed(()) } else { validationCompletePromise.fail(NotIt()) }
    }
}

/// Cuts what `aere attach` prints into lines, up to the wire's longest.
private final class Lines: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let pipe: PhoneSSHPipe, command: String
    private var rest = Data()
    private var isTooLong = false

    init(pipe: PhoneSSHPipe, command: String) {
        self.pipe = pipe
        self.command = command
    }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = data.data else { return }
        guard data.type == .channel else {
            if pipe.said.utf8.count < 4_000 { pipe.said += String(buffer: buffer) }
            return
        }
        var bytes = buffer.readableBytesView[...]
        while let end = bytes.firstIndex(of: UInt8(ascii: "\n")) {
            rest.append(contentsOf: bytes[..<end])
            if !isTooLong, !rest.isEmpty, rest.count <= RemoteWire.maxLineBytes { pipe.take(rest) }
            rest = Data()
            isTooLong = false
            bytes = bytes[bytes.index(after: end)...]
        }
        guard !isTooLong else { return }
        rest.append(contentsOf: bytes)
        if !bytes.isEmpty { pipe.tookPart() }
        // A line that never ends isn't kept: only that it was too long.
        if rest.count > RemoteWire.maxLineBytes { rest = Data(); isTooLong = true }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let status = event as? SSHChannelRequestEvent.ExitStatus { pipe.note(.exited(status.exitStatus, said: pipe.said)) }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        pipe.end(.lost)
        context.fireChannelInactive()
    }
}

/// Any failure closes the channel; what that means is worked out there.
private final class Failures: ChannelInboundHandler {
    typealias InboundIn = Any
    func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
}

#if canImport(Network)
/// iOS doesn't end a connection that was refused: it waits for the network to change. Here that is an answer (Remote Login is
/// off). Any other wait goes on, also the one for the person's yes to the local network.
private final class Refusals: ChannelInboundHandler {
    typealias InboundIn = Any
    private let number: Int, pipe: PhoneSSHPipe

    init(number: Int, pipe: PhoneSSHPipe) {
        self.number = number
        self.pipe = pipe
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let wait = event as? NIOTSNetworkEvents.WaitingForConnectivity {
            if case .posix(.ECONNREFUSED) = wait.transientError {
                pipe.failed(number, .refused)
                context.close(promise: nil)
            } else if (try? context.channel.syncOptions?.getOption(NIOTSChannelOptions.currentPath))?.unsatisfiedReason == .localNetworkDenied {
                // So it is while the question is on screen too. The address goes on being tried: the person may press Allow.
                pipe.forbidden.insert(number)
            } else {
                pipe.forbidden.remove(number)
            }
        }
        context.fireUserInboundEventTriggered(event)
    }
}
#endif
