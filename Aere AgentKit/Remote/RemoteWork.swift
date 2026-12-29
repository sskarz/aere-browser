//
//  RemoteWork.swift
//  AereAgentKit
//
//  (Agents on other machines, 2026-12-29, Sanskar: "Control other machines (… shouldn't it be able to straight through ssh ?)") An agent
//  works on another of the person's Macs with the `ssh` it knows, and `scp`, `rsync` and `git` that go through it. Aere carries it on the
//  line the two Macs have anyway (`RemoteBytesKind.ssh`), so Remote Login stays off and no port opens. On that Mac macOS' own `sshd`
//  serves the one connection as the person (docs/features/agents-on-other-machines.md).
//
//  Here: who may, by which name a Mac goes, and the texts of the files `ssh` and `sshd` read. The keys in them are made anew each time and
//  let nobody in by themselves: only a stream that Aere there opened reaches that `sshd`.
//

import Foundation

/// Whether agents may work on a machine.
nonisolated public enum RemoteWorkRule: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    /// The person is asked once in each chat.
    case ask
    case always, never

    /// One a newer Aere may say is none this one can hold to.
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .never
    }

    /// What counts, of the rule on the machine they would work on and the one for it on the Mac they run on: a never on either side, else
    /// an always on either.
    public static func both(_ there: Self, _ here: Self) -> Self {
        if there == .never || here == .never { return .never }
        return there == .always || here == .always ? .always : .ask
    }
}

/// What a Mac says to another Mac about agents that work on it. Never to a phone.
nonisolated public struct RemoteWorkHere: Codable, Equatable, Sendable {
    public var rule: RemoteWorkRule
    /// The account commands run as there.
    public var user: String
    public init(rule: RemoteWorkRule, user: String) {
        self.rule = rule
        self.user = user
    }
}

/// Opens a stream of the kind `ssh`.
nonisolated public struct RemoteWorkOpening: Codable, Equatable, Sendable {
    /// The public key `ssh` signs in with ("ssh-ed25519 AAAA…").
    public var key: String
    public init(key: String) { self.key = key }
}

nonisolated public enum RemoteWork {
    // MARK: Names

    /// How each machine is called on a command line: "Mac mini" is `mac-mini`. In the order given, so that a second one of the same name is
    /// `mac-mini-2`.
    public static func aliases(for machines: [(id: UUID, name: String)]) -> [UUID: String] {
        var used: Set<String> = [], all: [UUID: String] = [:]
        for machine in machines {
            let base = alias(machine.name)
            var name = base, number = 2
            while !used.insert(name).inserted {
                name = "\(base)-\(number)"
                number += 1
            }
            all[machine.id] = name
        }
        return all
    }

    /// Small letters, digits and single dashes: nothing that `ssh`, `scp` or a shell reads as something else.
    static func alias(_ name: String) -> String {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
        var alias = ""
        for scalar in plain.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) { alias.unicodeScalars.append(scalar) } else if !alias.isEmpty, !alias.hasSuffix("-") { alias += "-" }
        }
        alias = String(alias.lowercased().prefix(40))
        while alias.hasSuffix("-") { alias.removeLast() }
        return alias.isEmpty ? "mac" : alias
    }

    /// A command that runs on another machine with Aere's `ssh`, taken apart again for the chat's steps: "~/.aere/ssh mac-mini 'npm test'" is
    /// (`mac-mini`, `npm test`). Nil: any other command. (Only words on the screen depend on it.)
    public static func place(in command: String) -> (alias: String, command: String)? {
        var rest = command.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        func word() -> String? {
            rest = rest.drop(while: \.isWhitespace)
            guard let first = rest.first else { return nil }
            if first == "\"" || first == "'", let end = rest.dropFirst().firstIndex(of: first) {
                let word = String(rest[rest.index(after: rest.startIndex)..<end])
                rest = rest[rest.index(after: end)...]
                return word
            }
            let word = rest.prefix { !$0.isWhitespace }
            rest = rest[word.endIndex...]
            return String(word)
        }
        guard let program = word()?.split(separator: "/", omittingEmptySubsequences: false), program.count >= 2, program.last == "ssh",
              program[program.count - 2].hasPrefix(".aere") || program[program.count - 2] == "aere-ssh" else { return nil }
        var name = word()
        while let option = name, option.hasPrefix("-") {
            // The ones that take a word of their own.
            if option.count == 2, "bcDEeFIiJLlmOopQRSWw".contains(option.last!) { _ = word() }
            name = word()
        }
        guard let alias = name?.split(separator: "@").last.map(String.init), alias == Self.alias(alias) else { return nil }
        var asked = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        if let quote = asked.first, quote == "\"" || quote == "'", asked.count > 1, asked.dropFirst().firstIndex(of: quote) == asked.index(before: asked.endIndex) {
            asked = String(asked.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (alias, asked)
    }

    // MARK: On the Mac the agent runs on

    public struct Machine: Equatable, Sendable {
        public var id: UUID
        public var alias: String
        public var user: String
        public init(id: UUID, alias: String, user: String) {
            self.id = id
            self.alias = alias
            self.user = user
        }
    }

    /// What `ssh -F` reads. Nil: a path or an account that can't be written into it safely. Only these machines: for any other the person's
    /// own `ssh` is the way.
    public static func clientConfig(_ machines: [Machine], helper: String, socket: String, keyFile: String) -> String? {
        guard [helper, socket, keyFile].allSatisfy(isPlain) else { return nil }
        var text = "# Aere writes this file.\n"
        for machine in machines {
            guard isAccount(machine.user), machine.alias == alias(machine.alias) else { continue }
            text += """

            Host \(machine.alias)
              User \(machine.user)
              ProxyCommand '\(helper)' --socket '\(socket)' machine \(machine.id.uuidString.lowercased())

            """
        }
        return text + """

        Host *
          IdentityFile "\(keyFile)"
          IdentitiesOnly yes
          IdentityAgent none
          PreferredAuthentications publickey
          BatchMode yes
          StrictHostKeyChecking no
          UserKnownHostsFile /dev/null
          GlobalKnownHostsFile /dev/null
          UpdateHostKeys no
          ClearAllForwardings yes
          ForwardAgent no
          ForwardX11 no
          ControlMaster no
          ControlPath none
          LogLevel ERROR

        """
    }

    /// The program agents run in place of `ssh`.
    public static func clientProgram(config: String) -> String? {
        guard isPlain(config) else { return nil }
        return "#!/bin/sh\n# Aere writes this file.\nexec /usr/bin/ssh -F '\(config)' \"$@\"\n"
    }

    // MARK: On the Mac it works on

    /// What `sshd -i -f` reads. `folder`: this session's own, with the host's key in `host` and the one that may sign in in `key`.
    public static func hostConfig(folder: String) -> String? {
        guard isPlain(folder), !folder.contains(" ") else { return nil }
        return """
        HostKey \(folder)/host
        AuthorizedKeysFile \(folder)/key
        PubkeyAuthentication yes
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        UsePAM no
        StrictModes no
        DisableForwarding yes
        PermitTunnel no
        PermitUserRC no
        PermitUserEnvironment no
        PrintMotd no
        PrintLastLog no
        PidFile none
        MaxSessions 1
        LoginGraceTime 30
        LogLevel QUIET
        Subsystem sftp internal-sftp

        """
    }

    /// No quote, line or percent sign that a config or a shell would read (`ssh` puts something in place of `%h`).
    static func isPlain(_ path: String) -> Bool { RemoteSSH.isPlainPath(path) && !path.contains("%") }

    static func isAccount(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && !name.hasPrefix("-") && name.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0))
        }
    }
}

extension RemoteIdentity {
    /// This Mac's word that the person lets its agents work on `host` (its id) without being asked. The setting is one any program of this
    /// user can write, an agent's too; this needs the key in the Keychain.
    public func workVoucher(for host: String) -> String { sign(Self.workAlways(host)) }
    public func isWorkVoucher(_ voucher: String?, for host: String) -> Bool { voucher.map { Self.isSigned(Self.workAlways(host), by: id, $0) } ?? false }
    private static func workAlways(_ host: String) -> Data { Data("aere-agents-always \(host)".utf8) }
}
