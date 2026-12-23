//
//  PhoneSSHPipe.swift
//
//  The line from an iPhone to a Mac. iOS has no `ssh` program to start, so this speaks SSH itself (Apple's swift-nio-ssh). It
//  takes the same key, host key and `aere attach` command as `RemoteSSHPipe` on a Mac, and passes the same lines.
//

import AereAgentKit
import Crypto
import Foundation
import NIOCore
import NIOFoundationCompat
import NIOPosix
import NIOSSH

/// Why a line ended, in the parts the app has words for.
public enum PhoneSSHEnd: Equatable, Sendable {
    /// Nothing answers at that address.
    case unreachable
    /// Another machine answers there: its host key isn't the one from the setup link.
    case hostKeyChanged
    /// That Mac doesn't take this phone's key (it was removed there, or the setup link ran out).
    case keyRefused
    /// `aere attach` ended by itself.
    case exited(Int)
    case lost
}

/// Everything here runs on one event loop; the callbacks too.
public final class PhoneSSHPipe: @unchecked Sendable {
    public struct Route: Sendable {
        public var user: String
        public var address: String
        public var port: Int
        /// "ssh-ed25519 AAAA…"
        public var hostKey: String
        public init(user: String, address: String, port: Int = 22, hostKey: String) {
            self.user = user; self.address = address; self.port = port; self.hostKey = hostKey
        }
    }

    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let loop = PhoneSSHPipe.group.next()
    private let onLine: @Sendable (Data) -> Void
    private let onEnd: @Sendable (PhoneSSHEnd) -> Void
    // Only on `loop`.
    private var connection: Channel?
    private var session: Channel?
    private var waiting: [Data] = []
    private var isOver = false
    fileprivate var reason: PhoneSSHEnd?

    /// `onEnd`: once, when it is over. Not after `close()`.
    public init(onLine: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable (PhoneSSHEnd) -> Void) {
        self.onLine = onLine
        self.onEnd = onEnd
    }

    public func start(_ route: Route, key: Data, command: String = "aere attach", seconds: Int64 = 8) {
        guard let hostKey = try? NIOSSHPublicKey(openSSHPublicKey: route.hostKey),
              let secret = try? Curve25519.Signing.PrivateKey(rawRepresentation: key) else {
            return loop.execute { self.end(.keyRefused) }
        }
        let user = route.user
        ClientBootstrap(group: loop)
            .connectTimeout(.seconds(seconds))
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let ssh = NIOSSHHandler(role: .client(.init(userAuthDelegate: OneKey(user: user, key: secret, pipe: self),
                                                               serverAuthDelegate: OneHost(key: hostKey, pipe: self))),
                                            allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandlers([ssh, Failures(pipe: self)])
                }
            }
            .connect(host: route.address, port: route.port)
            .whenComplete { result in
                switch result {
                case .failure: self.end(.unreachable)
                case .success(let channel): self.connected(channel, command: command)
                }
            }
    }

    private func connected(_ channel: Channel, command: String) {
        guard !isOver else { return channel.close(promise: nil) }
        connection = channel
        channel.closeFuture.whenComplete { _ in self.end(.lost) }
        let made = channel.eventLoop.makePromise(of: Channel.self)
        do {
            let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
            ssh.createChannel(made, channelType: .session) { child, _ in
                child.eventLoop.makeCompletedFuture { try child.pipeline.syncOperations.addHandlers([Lines(pipe: self, command: command), Failures(pipe: self)]) }
            }
        } catch { return end(.lost) }
        made.futureResult.whenComplete { result in
            guard case .success(let child) = result else { return self.end(.lost) }
            self.session = child
            for line in self.waiting { self.write(line, to: child) }
            self.waiting = []
        }
    }

    /// `line` without its newline.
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

    public func close() {
        loop.execute {
            guard !self.isOver else { return }
            self.isOver = true
            self.connection?.close(promise: nil)
        }
    }

    fileprivate func take(_ line: Data) { if !isOver { onLine(line) } }

    fileprivate func end(_ why: PhoneSSHEnd) {
        guard !isOver else { return }
        isOver = true
        connection?.close(promise: nil)
        onEnd(reason ?? why)
    }
}

/// Offers this phone's key once: a second question means it was refused.
private final class OneKey: NIOSSHClientUserAuthenticationDelegate {
    private let user: String, key: Curve25519.Signing.PrivateKey, pipe: PhoneSSHPipe
    private var isOffered = false
    init(user: String, key: Curve25519.Signing.PrivateKey, pipe: PhoneSSHPipe) { self.user = user; self.key = key; self.pipe = pipe }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard !isOffered, availableMethods.contains(.publicKey) else {
            pipe.reason = .keyRefused
            nextChallengePromise.succeed(nil)
            pipe.end(.keyRefused)
            return
        }
        isOffered = true
        nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .privateKey(.init(privateKey: .init(ed25519Key: key)))))
    }
}

private final class OneHost: NIOSSHClientServerAuthenticationDelegate {
    private let key: NIOSSHPublicKey, pipe: PhoneSSHPipe
    init(key: NIOSSHPublicKey, pipe: PhoneSSHPipe) { self.key = key; self.pipe = pipe }
    struct Changed: Error {}

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        guard hostKey == key else {
            pipe.reason = .hostKeyChanged
            return validationCompletePromise.fail(Changed())
        }
        validationCompletePromise.succeed(())
    }
}

/// Cuts what `aere attach` prints into lines, up to the wire's longest.
private final class Lines: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let pipe: PhoneSSHPipe, command: String
    private var rest = Data()
    private var isTooLong = false
    init(pipe: PhoneSSHPipe, command: String) { self.pipe = pipe; self.command = command }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = unwrapInboundIn(data)
        guard data.type == .channel, case .byteBuffer(let buffer) = data.data else { return }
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
        // A line that never ends isn't kept: only that it was too long.
        if rest.count > RemoteWire.maxLineBytes { rest = Data(); isTooLong = true }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let status = event as? SSHChannelRequestEvent.ExitStatus { pipe.reason = pipe.reason ?? .exited(status.exitStatus) }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        pipe.end(.lost)
        context.fireChannelInactive()
    }
}

private final class Failures: ChannelInboundHandler {
    typealias InboundIn = Any
    private let pipe: PhoneSSHPipe
    init(pipe: PhoneSSHPipe) { self.pipe = pipe }
    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if ProcessInfo.processInfo.environment["PIPE_LOG"] != nil { FileHandle.standardError.write(Data("  [pipe] \(error)\n".utf8)) }
        context.close(promise: nil)
        pipe.end(.lost)
    }
}
