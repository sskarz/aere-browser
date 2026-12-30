import Foundation

// Stand-ins for the two things "Aere AgentKit/Remote/RemoteWork.swift" takes from RemoteSSH.swift and RemoteHandshake.swift, so the real
// RemoteWork.swift (which takes apart the commands AgentStepWords names) compiles unmodified without the whole remote protocol.
// Nothing here signs or checks anything.
nonisolated enum RemoteSSH {
    static func isPlainPath(_ path: String) -> Bool { false }
}

nonisolated public struct RemoteIdentity: Sendable {
    public let id: String
    func sign(_ data: Data) -> String { "" }
    static func isSigned(_ data: Data, by id: String, _ signature: String) -> Bool { false }
}
