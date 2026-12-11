//
//  AgentCredentialLaunch.swift
//  AereAgentKit
//
//  (M18 Phase 4) Handing a credential to an agent program (a CLI Aere starts). In order of preference:
//    1. the program's own login: nothing is passed and the environment is left as the user has it;
//    2. standard input (a pipe): the secret is written once and the pipe closed;
//    3. an environment variable on the direct child only.
//  When Aere delivers a credential (2 or 3) the user's own API-key style variables are removed from what the child
//  inherits, so the child can't pick a different key than the one chosen. Never a command-line argument, never a file.
//

import Foundation

nonisolated public enum AgentCredentialDelivery: Sendable, Equatable {
    case ownLogin
    case standardInput
    case environment(String)
}

nonisolated public struct AgentLaunchPlan: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let executable: URL
    /// Exactly the arguments given: a credential is never added, and the plan refuses one that contains it.
    public let arguments: [String]
    public let environment: [String: String]
    /// Written to the child's standard input, then the pipe is closed.
    public let standardInput: Data?
    public let delivery: AgentCredentialDelivery

    /// Never prints the environment or the standard input (a plan in a log line or an assertion message must not leak).
    public var description: String {
        "AgentLaunchPlan(\(executable.lastPathComponent), \(arguments.count) arguments, delivery: \(delivery), secret: redacted)"
    }
    public var debugDescription: String { description }
}

nonisolated public enum AgentCredentialLaunch {
    /// Variable names that carry a credential for some provider or tool (matched upper-cased).
    private static let secretSuffixes = ["_API_KEY", "_API_TOKEN", "_AUTH_TOKEN", "_ACCESS_TOKEN", "_SECRET_KEY", "_OAUTH_TOKEN",
                                              "_BEARER_TOKEN", "_API_SECRET"]
    private static let secretNames: Set<String> = ["API_KEY", "API_TOKEN", "ACCESS_TOKEN", "AUTH_TOKEN", "SECRET_KEY", "OAUTH_TOKEN", "BEARER_TOKEN",
                                                    "API_SECRET", "OPENAI_API_KEY"]

    public static func isCredentialVariable(_ name: String) -> Bool {
        let upper = name.uppercased()
        return secretNames.contains(upper) || secretSuffixes.contains { upper.hasSuffix($0) }
    }

    /// `environment` without any variable that carries a credential.
    public static func scrubbed(_ environment: [String: String]) -> [String: String] {
        environment.filter { !isCredentialVariable($0.key) }
    }

    /// Picks the delivery: the program's own login when it has one, else standard input when it reads one, else the
    /// environment variable it names.
    public static func chooseDelivery(hasOwnLogin: Bool, readsStandardInput: Bool, environmentVariable: String?) -> AgentCredentialDelivery? {
        if hasOwnLogin { return .ownLogin }
        if readsStandardInput { return .standardInput }
        return environmentVariable.map { .environment($0) }
    }

    /// Builds the launch. `credential` is nil for `.ownLogin`. Throws `.secretInArguments` when an argument contains the
    /// secret (a caller bug: it would show in `ps`).
    public static func plan(executable: URL, arguments: [String], inheritedEnvironment: [String: String], credential: String?,
                            delivery: AgentCredentialDelivery) throws -> AgentLaunchPlan {
        guard let credential, !credential.isEmpty, delivery != .ownLogin else {
            return AgentLaunchPlan(executable: executable, arguments: arguments, environment: inheritedEnvironment,
                                   standardInput: nil, delivery: .ownLogin)
        }
        if arguments.contains(where: { $0.contains(credential) }) { throw AgentSignInError.secretInArguments }
        // A NUL would cut the value short in the child's environment; a name that is empty or has "=" can't be set.
        if case .environment(let name) = delivery {
            guard !name.isEmpty, !name.contains("="), !name.contains("\0"), !credential.contains("\0") else {
                throw AgentSignInError.badResponse("That credential cannot be passed in the environment.")
            }
        }
        var environment = scrubbed(inheritedEnvironment)
        var input: Data?
        switch delivery {
        case .standardInput:
            input = Data((credential + "\n").utf8)
        case .environment(let name):
            environment[name] = credential
        case .ownLogin:
            break
        }
        return AgentLaunchPlan(executable: executable, arguments: arguments, environment: environment, standardInput: input,
                               delivery: delivery)
    }

    /// A `Process` for the plan (not started) and its standard-input pipe. The caller starts it, then calls
    /// `deliverStandardInput` so the secret is written after the child exists.
    public static func makeProcess(_ plan: AgentLaunchPlan) -> (process: Process, input: Pipe?) {
        let process = Process()
        process.executableURL = plan.executable
        process.arguments = plan.arguments
        process.environment = plan.environment
        let pipe = plan.standardInput == nil ? nil : Pipe()
        // A child that exits without reading must not kill Aere with SIGPIPE when the secret is written.
        if let pipe { _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) }
        // A child never reads the host's own standard input.
        process.standardInput = pipe ?? FileHandle.nullDevice
        return (process, pipe)
    }

    /// Writes the plan's standard input (if any) and closes the pipe.
    public static func deliverStandardInput(_ plan: AgentLaunchPlan, to pipe: Pipe?) {
        guard let pipe, let data = plan.standardInput else { return }
        try? pipe.fileHandleForWriting.write(contentsOf: data)
        try? pipe.fileHandleForWriting.close()
    }
}
