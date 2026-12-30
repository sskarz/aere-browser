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

    /// A machine that gets one.
    public struct Named: Sendable {
        public var id: UUID
        public var name: String
        /// Whose it is, also after it was set up again (`RemoteIdentity.id`).
        public var owner: String
        /// The one it has.
        public var kept: String?
        public init(id: UUID, name: String, owner: String, kept: String? = nil) {
            self.id = id
            self.name = name
            self.owner = owner
            self.kept = kept
        }
    }

    /// How each machine is called on a command line: "Mac mini" is `mac-mini`, a second one of that name `mac-mini-2`. It keeps its alias until
    /// it is renamed. `given`: whose each alias was before; an agent may still know it, so nobody else gets it.
    public static func aliases(for machines: [Named], given: [String: String] = [:]) -> [UUID: String] {
        var used: Set<String> = [], all: [UUID: String] = [:]
        func isFree(_ name: String, for machine: Named) -> Bool { !used.contains(name) && given[name].map { $0 == machine.owner } ?? true }
        for machine in machines {
            let base = alias(machine.name)
            guard let kept = machine.kept, kept == base || kept.hasPrefix(base + "-") && Int(kept.dropFirst(base.count + 1)) != nil, isFree(kept, for: machine) else { continue }
            used.insert(kept)
            all[machine.id] = kept
        }
        for machine in machines where all[machine.id] == nil {
            let base = alias(machine.name)
            var name = base, number = 2
            while !isFree(name, for: machine) {
                name = "\(base)-\(number)"
                number += 1
            }
            used.insert(name)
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
        guard let (own, input) = own(command.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var rest = own[...]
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
        // A script it is handed.
        if let input, asked.isEmpty || ["sh", "bash", "zsh"].contains(asked.split(whereSeparator: \.isWhitespace).first?.split(separator: "/").last ?? "") { asked = input }
        return (alias, asked)
    }

    /// What of a command goes to `ssh`, and the text it is handed (`<<'EOF'`). What this machine's shell does behind it may only show less of the
    /// answer (`2>&1 | tail -20`). Nil: it does more, so the command isn't only about the other machine.
    private static func own(_ command: String) -> (String, input: String?)? {
        let line = command.unicodeScalars
        var quote: Unicode.Scalar?, isEscaped = false, end = line.endIndex
        scan: for at in line.indices {
            let next = line[at]
            if isEscaped {
                isEscaped = false
            } else if next == "\\", quote != "'" {
                isEscaped = true
            } else if quote != "'", next == "`" || next == "$" && line[line.index(after: at)...].first == "(" {
                return nil
            } else if let open = quote {
                if next == open { quote = nil }
            } else if next == "'" || next == "\"" {
                quote = next
            } else if "&|;<>\r\n".unicodeScalars.contains(next) {
                end = at
                break scan
            }
        }
        var own = String(line[..<end]), rest = String(line[end...])
        if rest.hasPrefix("<<"), let mark = rest.dropFirst(2).split(separator: "\n", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces),
           mark.count > 2, let sign = mark.first, sign == "'" || sign == "\"", mark.last == sign {
            let lines = rest.components(separatedBy: "\n").dropFirst()
            // (Unquoted, this machine's shell would run what is in it.)
            guard let last = lines.firstIndex(of: String(mark.dropFirst().dropLast())), last == lines.indices.last else { return nil }
            return (own, lines[..<last].joined(separator: "\n"))
        }
        if own.hasSuffix(" 2"), let arrow = [">&1", "> /dev/null", ">/dev/null"].first(where: rest.hasPrefix) {
            own.removeLast(2)
            rest = String(rest.dropFirst(arrow.count).drop { $0 == " " })
        }
        guard !rest.isEmpty else { return (own, nil) }
        guard rest.hasPrefix("|") else { return nil }
        let shows = rest.dropFirst().split(separator: "|", omittingEmptySubsequences: false).allSatisfy { part in
            !part.unicodeScalars.contains { "&;<>`$\r\n".unicodeScalars.contains($0) } && ["head", "tail", "grep", "wc", "cat", "cut"].contains(part.split(separator: " ").first ?? "")
        }
        return shows ? (own, nil) : nil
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

    /// What `ssh -F` reads. Nil: a path or an account that can't be written into it safely. Only these machines: any other is looked for
    /// nowhere, as the person's own `ssh` is the way there.
    public static func clientConfig(_ machines: [Machine], helper: String, socket: String, keyFile: String) -> String? {
        guard [helper, socket, keyFile].allSatisfy(isPlain) else { return nil }
        let machines = machines.filter { isAccount($0.user) && $0.alias == alias($0.alias) }
        var text = "# Aere writes this file.\n"
        for machine in machines {
            text += """

            Host \(machine.alias)
              User \(machine.user)
              ProxyCommand '\(helper)' --socket '\(socket)' machine \(machine.id.uuidString.lowercased())

            """
        }
        return text + """

        Host *
          ProxyCommand /bin/sh -c "echo 'None of the machines Aere knows has that name. It knows: \(machines.map(\.alias).joined(separator: ", ")).' >&2"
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
