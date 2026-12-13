import Foundation

// Stand-in for "Aere AgentKit/AgentChatProcess.swift" (same public shape that AgentRPCChannel uses), so the real
// AgentRPCChannel.swift compiles unmodified without spawning a program. The fake records the lines the channel
// writes and can be made to "exit". `send` succeeds until `exit()`.
nonisolated public enum AgentChatProcessItem: Sendable, Equatable {
    case line(Data)
    case oversize
    case exited(Int32?)
}

nonisolated public final class AgentChatProcess: @unchecked Sendable {
    public let items: AsyncStream<AgentChatProcessItem>
    private let continuation: AsyncStream<AgentChatProcessItem>.Continuation
    private let lock = NSLock()
    private var open = true
    private var sent: [Data] = []

    public init() {
        var captured: AsyncStream<AgentChatProcessItem>.Continuation!
        items = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        continuation = captured
    }

    public func start(_ launch: AgentChatLaunch) throws {}

    @discardableResult
    public func send(line: Data) -> Bool {
        lock.withLock {
            guard open else { return false }
            sent.append(line)
            return true
        }
    }

    /// The lines written so far (requests, replies, notifications), in order.
    public var sentLines: [Data] { lock.withLock { sent } }

    /// Feeds a line as if the program had printed it.
    public func receive(_ line: Data) { continuation.yield(.line(line)) }

    /// Simulates the program ending: later sends fail and `.exited` is delivered.
    public func exit(code: Int32? = 0) {
        lock.withLock { open = false }
        continuation.yield(.exited(code))
        continuation.finish()
    }

    public func close() async { exit() }
}
