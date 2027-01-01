//
//  RemoteSSH.swift
//  AereAgentKit
//
//  (Your Machines, step 1, 2026-12-22) Reaching another Mac with the person's own `ssh`: Aere keeps no keys and asks for no
//  password, so what works in Terminal works here, with the same `~/.ssh/config`. The command it runs there finds the Aere
//  app and starts its helper, `aere attach`, which passes lines to the running Aere.
//
//  `RemoteTrouble` is why it didn't work, in the few kinds a person can do something about.
//

import Foundation

nonisolated public struct RemoteTarget: Equatable, Sendable {
    /// What `ssh` gets: a name from the person's config ("mini"), a host name, or "me@mini.local".
    public let destination: String
    public let port: Int?

    /// Reads what the person typed: "mini", "me@mini.local", "me@10.0.0.4:2222", also with "ssh " in front. Nil: not an
    /// address. Never one that `ssh` would read as an option.
    public init?(_ typed: String) {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("ssh://") { text = String(text.dropFirst(6)) }
        if text.lowercased().hasPrefix("ssh ") { text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty, text.count <= 255 else { return nil }
        let parts = text.split(separator: "@", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, var host = parts.last else { return nil }
        var port: Int?
        if host.hasPrefix("[") {
            // [fe80::1]:22
            guard let end = host.firstIndex(of: "]") else { return nil }
            let rest = host[host.index(after: end)...]
            host = String(host[host.index(after: host.startIndex)..<end])
            guard host.contains(":") else { return nil }
            if !rest.isEmpty {
                guard rest.first == ":", let number = Int(rest.dropFirst()) else { return nil }
                port = number
            }
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            guard let number = Int(host[host.index(after: colon)...]) else { return nil }
            port = number
            host = String(host[..<colon])
        }
        if let port, !(1...65_535).contains(port) { return nil }
        guard Self.isName(host, also: ":%") else { return nil }
        if parts.count == 2 {
            guard Self.isName(parts[0], also: "+") else { return nil }
            destination = parts[0] + "@" + host
        } else {
            destination = host
        }
        self.port = port
    }

    private static func isName(_ text: String, also extra: String) -> Bool {
        guard let first = text.first, first != "-" else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || "._-".unicodeScalars.contains(scalar)
                || extra.unicodeScalars.contains(scalar)
        }
    }

    /// As the person would type it.
    public var text: String {
        guard let port else { return destination }
        guard let at = destination.lastIndex(of: "@") else { return bracketed(destination) + ":\(port)" }
        return destination[...at] + bracketed(String(destination[destination.index(after: at)...])) + ":\(port)"
    }
    private func bracketed(_ host: String) -> String { host.contains(":") ? "[\(host)]" : host }
}

nonisolated public enum RemoteSSH {
    public static let program = "/usr/bin/ssh"
    /// The command there ends with this when it finds no Aere.
    public static let missingExitCode: Int32 = 97

    static let sharedOptions = [
        // Never a question nobody can see: no password, no "are you sure".
        "BatchMode=yes",
        "ConnectTimeout=10",
        // A Mac that went to sleep is noticed after 45 seconds.
        "ServerAliveInterval=15", "ServerAliveCountMax=3",
        // The person's config may open tunnels or run something for this host: not from here.
        "ClearAllForwardings=yes", "ForwardAgent=no", "ForwardX11=no", "PermitLocalCommand=no", "RemoteCommand=none",
        // A connection the person already shares is used, but none is left behind for sharing: that one would keep our pipe open.
        "ControlMaster=no",
    ]

    /// `helperPath`: that machine's `aere`, when it isn't in one of the usual places (a Dev build). Nil: a path that can't be
    /// written into the command safely.
    public static func arguments(for target: RemoteTarget, helperPath: String? = nil) -> [String]? {
        remoteCommand(helperPath: helperPath).map { arguments(for: target, running: $0) }
    }

    /// `command`: run by the person's login shell there, whichever it is.
    static func arguments(for target: RemoteTarget, running command: String) -> [String] {
        var arguments = ["-T"]
        for option in sharedOptions { arguments += ["-o", option] }
        if let port = target.port { arguments += ["-p", String(port)] }
        return arguments + ["--", target.destination, command]
    }

    /// Run by the person's login shell there, whichever it is: one word for it, plain `sh` inside.
    static func remoteCommand(helperPath: String?) -> String? {
        var places = ["/Applications/Aere Browser.app/Contents/Helpers/aere", "$HOME/Applications/Aere Browser.app/Contents/Helpers/aere", RemoteLinux.place]
        if let helperPath {
            guard isPlainPath(helperPath) else { return nil }
            places = [helperPath]
        }
        let list = places.map { "\"\($0)\"" }.joined(separator: " ")
        return "/bin/sh -c 'for a in \(list); do if [ -x \"$a\" ]; then exec \"$a\" attach; fi; done; echo \"\(RemoteLinux.noneHere) $(uname -s -m)\" >&2; exit \(missingExitCode)'"
    }

    /// An absolute path with nothing a shell reads.
    public static func isPlainPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count <= 1_000 && path.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && !"'\"$`\\!".unicodeScalars.contains(scalar)
        }
    }

    /// The names in an `~/.ssh/config` the person can pick from, in order, without patterns. `read`: an included file's text
    /// for the path as written.
    public static func hosts(inConfig text: String, read: (String) -> [String] = { _ in [] }) -> [String] {
        var found: [String] = []
        func scan(_ text: String, depth: Int) {
            for line in text.split(whereSeparator: \.isNewline) {
                let words = line.split(whereSeparator: { " \t=\"".contains($0) }).map(String.init)
                guard let key = words.first?.lowercased(), !key.hasPrefix("#") else { continue }
                if key == "include", depth < 4 {
                    for path in words.dropFirst() { for text in read(path) { scan(text, depth: depth + 1) } }
                } else if key == "host" {
                    for name in words.dropFirst() {
                        if name.hasPrefix("#") { break }
                        guard !name.contains(where: { "*?!".contains($0) }), !found.contains(name), RemoteTarget(name) != nil else { continue }
                        found.append(name)
                    }
                }
            }
        }
        scan(text, depth: 0)
        return found
    }

    /// One of the person's machines on their Tailscale network.
    public struct TailscaleMachine: Equatable, Sendable {
        public var name: String
        /// What to connect to ("mini.tail1234.ts.net").
        public var address: String
        /// Its number, where `address` is its name: names of Tailscale can be switched off on a Mac.
        public var number: String?
        public var isOnline: Bool
    }

    /// This Mac's own addresses on its Tailscale network, its name first. Nil: Tailscale is off or nobody is signed in.
    public static func tailscaleSelf(inStatus data: Data) -> [String]? {
        struct Status: Decodable {
            struct Own: Decodable { var DNSName: String?; var TailscaleIPs: [String]? }
            var BackendState: String?
            var `Self`: Own?
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: data), status.BackendState == "Running", let own = status.`Self` else { return nil }
        var dns = own.DNSName ?? ""
        while dns.hasSuffix(".") { dns.removeLast() }
        let found = ([dns] + (own.TailscaleIPs ?? []).filter { !$0.contains(":") }).filter { !$0.isEmpty && RemoteTarget($0) != nil }
        return found.isEmpty ? nil : found
    }

    /// The machines that are signed in to Tailscale as the same person as this one.
    public struct TailscaleOwn: Equatable, Sendable {
        /// This machine's own numbers.
        public var here: Set<String> = []
        /// The others: their numbers, and what Tailscale calls them.
        public var others: [String: String] = [:]
        public init() {}

        /// Its name, if `number` is one of them. `reached`: the address of this machine it came to. A number can be put on a packet by whoever
        /// is in the local network, but one that comes to an address of Tailscale's came through its tunnel, which checks who sent it.
        public func name(of number: String, reaching reached: String?) -> String? {
            guard let reached, here.contains(reached), !here.contains(number) else { return nil }
            return others[number]
        }
    }

    /// Others can be on the same network: a company's, or a machine somebody shared. One with a tag belongs to no person, and all of those
    /// say they are the same one's.
    public static func tailscaleOwn(inStatus data: Data) -> TailscaleOwn {
        struct Status: Decodable {
            struct Machine: Decodable {
                var UserID: Int64?
                var Tags: [String]?
                var TailscaleIPs: [String]?
                var DNSName: String?
                var HostName: String?
                var person: Int64? { (Tags ?? []).isEmpty && UserID != 0 ? UserID : nil }
                var numbers: [String] { (TailscaleIPs ?? []).map { $0.lowercased() } }
                var name: String { RemoteNames.cleaned(DNSName?.split(separator: ".").first.map(String.init) ?? HostName ?? "") }
            }
            var BackendState: String?
            var `Self`: Machine?
            var Peer: [String: Machine]?
        }
        var own = TailscaleOwn()
        guard let status = try? JSONDecoder().decode(Status.self, from: data), status.BackendState == "Running", let me = status.`Self`, let person = me.person else { return own }
        own.here = Set(me.numbers)
        for machine in (status.Peer ?? [:]).values where machine.person == person {
            for number in machine.numbers { own.others[number] = machine.name }
        }
        return own
    }

    /// The Macs in `tailscale status --json`, without this one, those that are on first. `linux`: machines with Linux too.
    public static func tailscaleMachines(inStatus data: Data, linux: Bool = false) -> [TailscaleMachine] {
        struct Status: Decodable {
            struct Peer: Decodable {
                var HostName: String?
                var DNSName: String?
                var OS: String?
                var Online: Bool?
                var TailscaleIPs: [String]?
            }
            var Peer: [String: Peer]?
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else { return [] }
        let machines = (status.Peer ?? [:]).values.compactMap { peer -> TailscaleMachine? in
            guard peer.OS == "macOS" || linux && peer.OS == "linux" else { return nil }
            var dns = peer.DNSName ?? ""
            while dns.hasSuffix(".") { dns.removeLast() }
            guard let address = [dns, peer.TailscaleIPs?.first ?? ""].first(where: { !$0.isEmpty }), RemoteTarget(address) != nil else { return nil }
            let short = dns.split(separator: ".").first.map(String.init)
            return TailscaleMachine(name: RemoteNames.cleaned(peer.HostName ?? short ?? address), address: address,
                                    number: peer.TailscaleIPs?.first { $0 != address && RemoteWhere.isTailscale($0) }, isOnline: peer.Online ?? false)
        }
        return machines.sorted { $0.isOnline != $1.isOnline ? $0.isOnline : ($0.name, $0.address) < ($1.name, $1.address) }
    }
}

// MARK: - Why it didn't work

nonisolated public enum RemoteTrouble: Error, Equatable, Sendable {
    /// No answer: asleep, off, or on another network.
    case unreachable
    /// No machine has that name.
    case unknownName
    /// It answers, but not to SSH: Remote Login is off.
    case remoteLoginOff
    /// It doesn't take this Mac's SSH key.
    case keyRefused
    /// This Mac never connected to it before, so `ssh` wants a yes that only Terminal can take.
    case firstConnection
    /// Its SSH host key changed.
    case hostKeyChanged
    /// Tailscale wants the person to sign in again on a page first.
    case tailscaleCheck(URL)
    /// No Aere app in /Applications or ~/Applications there.
    case aereMissing
    /// The same on a machine with Linux: Aere can put its program there itself. `processor`: "x86_64", "aarch64".
    case aereMissingOnLinux(processor: String)
    /// Aere isn't open there, or its agents are off.
    case aereNotOpen
    /// One of the two is too old for the other.
    case hostNeedsUpdate
    case thisMacNeedsUpdate
    case sharingOff
    case agentsOff
    case denied
    /// (Direct connection) Nobody pressed Allow in time.
    case unanswered
    case tryLater
    case removed
    /// (Direct connection) Its Your Machines page has to be open to connect a new Mac.
    case notLooking
    /// macOS doesn't let Aere look at the local network (System Settings, Privacy & Security, Local Network).
    case localNetworkOff
    /// This Mac has no network at all.
    case offline
    /// It is there, but nothing of Aere's answers: Aere isn't open, it is an older one, or a firewall is in between.
    case nothingAnswers
    /// Another Mac answers under that name now.
    case otherMachine(name: String)
    /// It worked and then stopped. Tried again by itself.
    case lost
    /// Anything else; `ssh`'s own last line, if it said one.
    case other(String?)

    public var isAereMissingOnLinux: Bool { if case .aereMissingOnLinux = self { true } else { false } }

    /// Worth trying again without the person doing something first.
    public var triesAgain: Bool {
        switch self {
        case .unreachable, .lost, .aereNotOpen, .unknownName, .offline, .nothingAnswers: true
        case .remoteLoginOff, .keyRefused, .firstConnection, .hostKeyChanged, .tailscaleCheck, .aereMissing,
             .aereMissingOnLinux, .hostNeedsUpdate, .thisMacNeedsUpdate, .sharingOff, .agentsOff, .denied,
             .unanswered, .tryLater, .removed, .notLooking, .localNetworkOff, .otherMachine, .other: false
        }
    }

    public init(_ refusal: RemoteRefusal) {
        self = switch refusal {
        case .denied: .denied
        case .tryLater: .tryLater
        case .sharingOff: .sharingOff
        case .hostIsOlder: .hostNeedsUpdate
        case .deviceIsOlder: .thisMacNeedsUpdate
        case .notOpen: .aereNotOpen
        case .notLooking: .notLooking
        case .unanswered: .unanswered
        case .notForAgents, .wrongProof: .other(nil)
        }
    }

    public init(_ ending: RemoteEnding) {
        self = switch ending {
        case .sharingOff: .sharingOff
        case .removed: .removed
        case .agentsOff: .agentsOff
        case .quitting: .aereNotOpen
        }
    }

    /// What `ssh`'s exit code and what it wrote to its error output mean. `wasConnected`: the handshake was done.
    public init(exitCode: Int32, errorText: String, wasConnected: Bool) {
        let text = errorText.lowercased()
        func says(_ parts: String...) -> Bool { parts.contains { text.contains($0) } }
        if wasConnected { self = .lost; return }
        if exitCode != 255 {
            switch exitCode {
            case RemoteSSH.missingExitCode: self = RemoteLinux.processor(inErrorText: errorText).map { .aereMissingOnLinux(processor: $0) } ?? .aereMissing
            // An `aere` from before this existed: it doesn't know "attach".
            case 64: self = .hostNeedsUpdate
            case 3: self = .aereNotOpen
            default: self = .other(Self.lastLine(errorText))
            }
            return
        }
        if let url = Self.tailscaleCheck(in: errorText) { self = .tailscaleCheck(url); return }
        // OpenSSH's two wordings, before "Host key verification failed", which it writes after either.
        if says("remote host identification has changed") || (says("host key for") && says("has changed")) { self = .hostKeyChanged }
        else if says("host key verification failed", "host key is known for") { self = .firstConnection }
        else if says("permission denied", "too many authentication failures", "no supported authentication methods") { self = .keyRefused }
        else if says("could not resolve hostname") { self = .unknownName }
        else if says("connection refused") { self = .remoteLoginOff }
        else if says("timed out", "no route to host", "host is down", "network is unreachable", "network is down", "connection closed by",
                     "connection reset", "not responding") { self = .unreachable }
        else { self = .other(Self.lastLine(errorText)) }
    }

    /// Tailscale SSH's "To authenticate, visit: https://login.tailscale.com/a/…", which it writes while it waits.
    public static func tailscaleCheck(in text: String) -> URL? {
        guard text.lowercased().contains("tailscale"), let start = text.range(of: "https://login.tailscale.com/") else { return nil }
        let link = text[start.lowerBound...].prefix { !$0.isWhitespace }
        return URL(string: String(link))
    }

    private static func lastLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).last.map { RemoteNames.cleanedLine(String($0)) }
        return line.flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension RemoteNames {
    /// A line another machine wrote, safe to show: at most 200 characters, nothing hidden in it.
    nonisolated static func cleanedLine(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { ![.control, .format].contains($0.properties.generalCategory) }
        return String(String(String.UnicodeScalarView(kept)).prefix(200)).trimmingCharacters(in: .whitespaces)
    }
}
