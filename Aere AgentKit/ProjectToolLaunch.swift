//
//  ProjectToolLaunch.swift
//  AereAgentKit
//
//  (Project tools, 2026-12-22) What Aere tells its helper to start for `aere project-tool <id>`: a program on this Mac
//  (with the keys it wants as environment variables) or a web address (with its keys as headers). It travels once, over
//  Aere's own socket, to a helper whose signature Aere checked; it is never written to disk, logged, or put on a command
//  line. The agent that asked for the tool only ever saw the helper's name and the tool's id.
//

import Foundation

nonisolated public enum ProjectToolLaunch: Sendable, Equatable, CustomStringConvertible {
    /// `searchPath`: the person's own login PATH, where `command` is looked for (and what the program itself gets).
    /// `folder`: where it starts, for one that came in a plugin and counts on that (nil: the home folder).
    case program(command: String, arguments: [String], environment: [String: String], searchPath: String?, folder: String? = nil)
    /// `signIn`: the headers have the person's sign-in in them, and this is which one (`ProjectToolAccount.stamp`): a helper whose
    /// token is refused names it when it asks for the next.
    case web(url: URL, headers: [String: String], signIn: String? = nil)

    /// In the answer to `initialize` when the helper stands in for a tool that couldn't start: why, in a sentence.
    public static let problemKey = "aereProblem"
    /// Beside it, when a sign-in would solve that (`ProjectToolSignInChallenge.object`).
    public static let signInKey = "aereSignIn"
    /// Aere's answer to a helper that asks for the next sign-in, when the person has to sign in again.
    public static let signInOverCode = "signInOver"

    /// Never prints a key (or the arguments, which may hold one).
    public var description: String {
        switch self {
        case .program(let command, _, let environment, _, _): "ProjectToolLaunch(\(command), keys: \(environment.keys.sorted()))"
        case .web(let url, let headers, _): "ProjectToolLaunch(\(url.host() ?? "?"), keys: \(headers.keys.sorted()))"
        }
    }

    /// The wire form (`{"launch": …}`).
    public var object: [String: Any] {
        switch self {
        case .program(let command, let arguments, let environment, let searchPath, let folder):
            var object: [String: Any] = ["command": command, "arguments": arguments, "environment": environment]
            if let searchPath { object["path"] = searchPath }
            if let folder { object["folder"] = folder }
            return object
        case .web(let url, let headers, let signIn):
            var object: [String: Any] = ["url": url.absoluteString, "headers": headers]
            if let signIn { object["signIn"] = signIn }
            return object
        }
    }

    public init?(object: [String: Any]) {
        if let command = object["command"] as? String, !command.isEmpty {
            self = .program(command: command, arguments: object["arguments"] as? [String] ?? [],
                            environment: object["environment"] as? [String: String] ?? [:], searchPath: object["path"] as? String,
                            folder: object["folder"] as? String)
        } else if let text = object["url"] as? String, let url = URL(string: text), Self.isWebAddress(url) {
            self = .web(url: url, headers: object["headers"] as? [String: String] ?? [:], signIn: object["signIn"] as? String)
        } else {
            return nil
        }
    }

    // MARK: Rules

    public static func isWebAddress(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && !(url.host() ?? "").isEmpty
    }

    /// Whether a tool may be at `url`: over https, or on this Mac or the home network, where people run servers without a
    /// certificate. Anywhere else, plain http would show the key and all the tool says to everyone on the way.
    public static func mayReach(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        return isNearby(host: url.host() ?? "")
    }

    /// This Mac, a `.local` name, or a private address (10/8, 172.16/12, 192.168/16, 169.254/16, fe80::/10, fc00::/7).
    static func isNearby(host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host == "::1" { return true }
        if host.contains(":") {
            return ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains { host.hasPrefix($0) }
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        return a == 127 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
    }

    /// Where `command` is: itself when it is a whole path, else the first executable of that name on `searchPath`.
    /// Nil when it isn't on this Mac. A path relative to a folder ("./server") is never run: which program that is would
    /// depend on the folder an agent works in.
    public static func program(_ command: String, searchPath: String?) -> String? {
        func runs(_ path: String) -> Bool {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
        if command.hasPrefix("/") { return runs(command) ? command : nil }
        guard !command.contains("/") else { return nil }
        for folder in (searchPath ?? "/usr/bin:/bin").split(separator: ":") where folder.hasPrefix("/") {
            let path = folder + "/" + command
            if runs(String(path)) { return String(path) }
        }
        return nil
    }
}
