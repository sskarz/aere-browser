//
//  AgentKeyFile.swift
//  AereAgentKit
//
//  (2026-12-24, Sanskar: "stop the token from getting into logs") An agent's settings used to hold its Connect key itself
//  (`AERE_CLIENT_TOKEN` in ~/.claude.json, ~/.codex/config.toml, …, and in the `aere` command beside its skill), so every
//  program or agent that printed one of those files printed the key. Now they hold where the key is: "file:<path>". The
//  key is alone in that file, in Aere's own folder (0600 in a 0700 folder), and only the `aere` helper and Aere read it.
//
//  Keys Aere gives its own chats aren't in any file: they stay in `AERE_CLIENT_TOKEN` as they are.
//

import Darwin
import Foundation

nonisolated public enum AgentKeyFile {
    /// What `AERE_CLIENT_TOKEN` starts with when it names a file instead of holding the key.
    public static let prefix = "file:"

    /// What an agent's settings hold for the key in `file`.
    public static func value(for file: URL) -> String { prefix + file.path }

    /// The file a settings value names; nil when the value is a key itself.
    public static func path(in value: String) -> String? {
        value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : nil
    }

    /// The key a settings value stands for: the value itself, or what its file holds. nil when the file can't be read or
    /// holds something other than one of Aere's keys (the value comes from a file anyone may have edited, so nothing else
    /// that lies on this Mac is ever passed on).
    public static func key(from value: String) -> String? {
        guard let path = path(in: value) else { return value }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var facts = stat()
        guard fstat(descriptor, &facts) == 0, facts.st_mode & S_IFMT == S_IFREG else { return nil }
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0, count < buffer.count else { return nil }
        let key = String(decoding: buffer[0..<count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("aere_"), key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return key
    }
}
