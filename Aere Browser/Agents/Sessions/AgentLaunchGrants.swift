//
//  AgentLaunchGrants.swift
//  Aere Browser
//
//  (2026-12-18, agent benchmark) A Dev-only launch switch, `--agent-grant-origins=<origin>,<origin>,…`, that gives ONE
//  pre-approved outside agent read + act on the named loopback origins for this launch, so the agent benchmark
//  (tools/agent-bench, `aere_side.py`) runs without a person answering grant cards. docs/features/m18-agent-safety.md
//  "Launch grants (Dev only)".
//
//  Rules this file keeps:
//    - Dev only: compiled only with AERE_DEV (the Dev flavor, Debug or Release configuration; the bench copy is a Release
//      build of the Dev flavor, so `#if DEBUG` would drop it there), and refused at run time unless the build says Dev and
//      the bundle id is the Dev copy, the bench copy or a play-test copy (`isAllowedBundle`). The Release dmg script
//      refuses an app that contains the switch.
//    - Only the named origins: `http(s)://` + `127.0.0.1` / `localhost` / `[::1]` + an optional port, nothing else (no
//      path, query, user, wildcard, other host). One bad entry refuses the whole switch. Exact origin match, so another
//      port or a subdomain is not covered.
//    - Only this launch: kept in memory (`active`), never written to the defaults, `agent_grants` or any other store.
//    - Only one client: the single Connect key that is known (`AgentClientTokens`) AND answered "Always"
//      (`AgentBridgeConsent.allowedClients`) when Aere starts, through the same way in (MCP or command line). Zero or
//      several such clients refuse the switch. The key must still be known and allowed at each check (revoking it or
//      reconnecting ends the grant). Every other client, the Agent pane and unverified programs see the normal card.
//    - Never over a hard block: the grant enters only through `AgentGrants.coverage`, which the checks consult AFTER
//      hard blocks (blocked pages, password / card / code fields, private windows, watch mode); downloads always ask
//      (the gate asks before looking at grants), and so does every upload from outside the folders granted in Aere's UI.
//

#if AERE_DEV
import Foundation
import OSLog

/// What the switch grants once it was accepted.
nonisolated struct AgentLaunchGrantPlan: Equatable, Sendable {
    /// Normalized origins (`AgentOrigin`), sorted.
    var origins: [String]
    /// The Connect key's client id (`agent:<sha256 hex>`).
    var clientID: String
    var clientName: String
    /// The way in the key was written for (`mcp` → `.mcp`, `cli` → `.cli`).
    var kind: AgentIdentity.Kind

    /// Whether this plan covers `origin` for a session of `agent` (the live "still allowed" check is separate).
    func covers(origin: String, agent: AgentIdentity) -> Bool {
        agent.kind == kind && agent.kind != .pane && AgentClientTokens.isTokenClientID(agent.clientID)
            && agent.clientID == clientID && origins.contains(origin)
    }
}

/// Why the switch was refused (the launch log line says it).
nonisolated enum AgentLaunchGrantRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    case notDevBuild
    case bundleNotAllowed(String)
    case repeatedSwitch
    case noOrigins
    case tooManyOrigins(Int)
    case malformedOrigin(String)
    case notLoopback(String)
    case noApprovedClient
    case severalApprovedClients(Int)

    static let maxOrigins = 16

    var description: String {
        switch self {
        case .notDevBuild: "this isn't a Dev build"
        case .bundleNotAllowed(let id): "bundle id \(id) isn't the Dev, bench or play-test copy"
        case .repeatedSwitch: "the switch was given more than once"
        case .noOrigins: "no origins were given"
        case .tooManyOrigins(let count): "\(count) origins (at most \(Self.maxOrigins))"
        case .malformedOrigin(let entry): "\"\(AgentUntrustedText.line(entry, limit: 80))\" isn't scheme://host[:port]"
        case .notLoopback(let entry): "\"\(AgentUntrustedText.line(entry, limit: 80))\" isn't 127.0.0.1, localhost or [::1]"
        case .noApprovedClient: "no Connect key is answered \"Always\""
        case .severalApprovedClients(let count): "\(count) Connect keys are answered \"Always\" (exactly one may be)"
        }
    }
}

enum AgentLaunchGrants {
    /// The switch. The agent benchmark looks for this string in the app's executable (`aere_side.py`, GRANT_SWITCH).
    static let switchPrefix = "--agent-grant-origins="
    static var maxOrigins: Int { AgentLaunchGrantRefusal.maxOrigins }

    /// The Dev copy (Xcode, tools/install-dev.sh) and the benchmark copy (tools/bench/build-bench-app.sh). Exact ids.
    static let allowedBundleIdentifiers: Set<String> = [
        "com.sanskarthapa.Aere-Browser.dev",
        "com.sanskarthapa.Aere-Browser.dev.bench",
    ]
    /// Play-test copies (tools/playtest/pt) are `…dev.playtest<10 hex>`, one per checkout: matched as the whole id, the
    /// same pattern `pt` checks before it wipes a copy's data.
    static let playTestStem = "com.sanskarthapa.Aere-Browser.dev.playtest"
    /// The only hosts the switch accepts (the bench's task servers listen on loopback).
    static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "[::1]"]

    nonisolated enum Outcome: Equatable, Sendable {
        /// The switch wasn't given.
        case absent
        case refused(AgentLaunchGrantRefusal)
        case active(AgentLaunchGrantPlan)
    }

    /// This launch's grants (nil = none). Memory only.
    static var active: AgentLaunchGrantPlan?
    /// Whether a client id is still known (`AgentClientTokens`) and answered "Always" (`AgentBridgeConsent`).
    static func liveApproval(_ clientID: String) -> Bool {
        AgentBridgeConsent.shared.allowedClients[clientID] != nil
            && AgentClientTokens.shared.entries.contains { $0.clientID == clientID }
    }
    /// The approval check `covers` uses (tests replace it).
    static var isStillApproved: (String) -> Bool = AgentLaunchGrants.liveApproval
    /// The last launch log line (tests).
    private(set) static var lastLogLine: String?
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "agent-launch-grants")

    // MARK: The check `AgentGrants.coverage` asks

    /// Read + act on `origin` for a session of `agent`, from the switch.
    static func covers(origin: String, agent: AgentIdentity) -> Bool {
        guard let active, active.covers(origin: origin, agent: agent) else { return false }
        return isStillApproved(active.clientID)
    }

    /// The switch's origins this session may use (strict mode, the frame filter).
    static func origins(for agent: AgentIdentity) -> [String] {
        guard let active, let first = active.origins.first, active.covers(origin: first, agent: agent),
              isStillApproved(active.clientID) else { return [] }
        return active.origins
    }

    // MARK: Launch

    /// Called once at launch (`AgentBridgeFeature.install`, after the stale-key cleanup). Does nothing, not even read the
    /// defaults, when the switch wasn't given.
    static func installAtLaunch(arguments: [String] = ProcessInfo.processInfo.arguments,
                                identity: AereBuildIdentity = .current) {
        // A launch without the switch holds nothing (memory starts empty anyway; this keeps it explicit and testable).
        guard mentionsSwitch(arguments) else { active = nil; return }
        let outcome = evaluate(arguments: arguments, bundleIdentifier: identity.bundleIdentifier, isDev: identity.isDev,
                               allowedClients: AgentBridgeConsent.shared.allowedClients,
                               knownClients: AgentClientTokens.shared.entries)
        apply(outcome)
    }

    /// Sets `active` from `outcome` and logs one line.
    static func apply(_ outcome: Outcome) {
        switch outcome {
        case .absent:
            active = nil
        case .refused(let why):
            active = nil
            let line = "Agent launch grants refused (\(switchPrefix)): \(why). No site is pre-granted; agents see the usual cards."
            lastLogLine = line
            log.error("\(line, privacy: .public)")
        case .active(let plan):
            active = plan
            let line = "Agent launch grants ON for this launch only (\(switchPrefix)): read + act on "
                + plan.origins.joined(separator: ", ")
                + " for \"\(AgentUntrustedText.line(plan.clientName, limit: 60))\" (\(plan.kind.rawValue), "
                + "\(plan.clientID.prefix(18))…); hard blocks, downloads and uploads still ask or refuse."
            lastLogLine = line
            log.notice("\(line, privacy: .public)")
        }
    }

    /// Tests: no grants, live approval check back.
    static func resetForTests() {
        active = nil
        lastLogLine = nil
        isStillApproved = AgentLaunchGrants.liveApproval
    }

    // MARK: Pure rules

    static func mentionsSwitch(_ arguments: [String]) -> Bool {
        arguments.contains { $0.hasPrefix(switchPrefix) || $0 == String(switchPrefix.dropLast()) }
    }

    /// The whole decision, from what a launch has: its arguments, its build, and the consent and key stores.
    static func evaluate(arguments: [String], bundleIdentifier: String, isDev: Bool, allowedClients: [String: String],
                         knownClients: [AgentClientTokens.Entry]) -> Outcome {
        let given = arguments.filter { $0.hasPrefix(switchPrefix) || $0 == String(switchPrefix.dropLast()) }
        guard !given.isEmpty else { return .absent }
        guard isDev else { return .refused(.notDevBuild) }
        guard isAllowedBundle(bundleIdentifier) else { return .refused(.bundleNotAllowed(bundleIdentifier)) }
        guard given.count == 1 else { return .refused(.repeatedSwitch) }
        let origins: [String]
        switch parseOrigins(String(given[0].dropFirst(min(switchPrefix.count, given[0].count)))) {
        case .success(let parsed): origins = parsed
        case .failure(let why): return .refused(why)
        }
        switch approvedClient(allowedClients: allowedClients, knownClients: knownClients) {
        case .success(let client):
            return .active(AgentLaunchGrantPlan(origins: origins, clientID: client.clientID, clientName: client.name,
                                                kind: client.via == "cli" ? .cli : .mcp))
        case .failure(let why):
            return .refused(why)
        }
    }

    static func isAllowedBundle(_ identifier: String) -> Bool {
        if allowedBundleIdentifiers.contains(identifier) { return true }
        guard identifier.hasPrefix(playTestStem) else { return false }
        let key = identifier.dropFirst(playTestStem.count)
        return key.count == 10 && key.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// `origin,origin,…` → normalized origins, or the first reason one entry is refused (all or nothing).
    static func parseOrigins(_ value: String) -> Result<[String], AgentLaunchGrantRefusal> {
        guard !value.isEmpty else { return .failure(.noOrigins) }
        let entries = value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard entries.count <= maxOrigins else { return .failure(.tooManyOrigins(entries.count)) }
        var origins = Set<String>()
        for entry in entries {
            switch parseOrigin(entry) {
            case .success(let origin): origins.insert(origin)
            case .failure(let why): return .failure(why)
            }
        }
        return .success(origins.sorted())
    }

    /// One entry: lower-case `http://` or `https://`, a loopback host, an optional port 1–65535 without a leading zero,
    /// and nothing after it (no `/`, `?`, `#`, `@`, `*`, `%`, spaces).
    static func parseOrigin(_ entry: String) -> Result<String, AgentLaunchGrantRefusal> {
        let malformed = AgentLaunchGrantRefusal.malformedOrigin(entry)
        guard let scheme = ["http://", "https://"].first(where: { entry.hasPrefix($0) }) else { return .failure(malformed) }
        let authority = entry.dropFirst(scheme.count)
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-:[]")
        guard !authority.isEmpty, authority.allSatisfy({ allowed.contains($0) }) else { return .failure(malformed) }
        var host = authority
        var port: Substring?
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return .failure(malformed) }
            host = authority[...close]
            let rest = authority[authority.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { return .failure(malformed) }
                port = rest.dropFirst()
            }
        } else {
            let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return .failure(malformed) }
            host = parts[0]
            port = parts.count == 2 ? parts[1] : nil
        }
        if let port {
            guard (1...5).contains(port.count), port.allSatisfy({ ("0"..."9").contains($0) }), !port.hasPrefix("0"),
                  let number = Int(port), (1...65535).contains(number) else { return .failure(malformed) }
        }
        guard !host.isEmpty else { return .failure(malformed) }
        guard loopbackHosts.contains(String(host)) else { return .failure(.notLoopback(entry)) }
        guard let origin = AgentOrigin.normalized(entry) else { return .failure(malformed) }
        return .success(origin)
    }

    /// The one Connect key that is known and answered "Always".
    static func approvedClient(allowedClients: [String: String], knownClients: [AgentClientTokens.Entry])
        -> Result<AgentClientTokens.Entry, AgentLaunchGrantRefusal> {
        let approved = knownClients.filter { AgentClientTokens.isTokenClientID($0.clientID) && allowedClients[$0.clientID] != nil }
        guard let only = approved.first else { return .failure(.noApprovedClient) }
        guard approved.count == 1 else { return .failure(.severalApprovedClients(approved.count)) }
        return .success(only)
    }
}
#endif
