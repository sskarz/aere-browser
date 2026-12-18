//
//  AgentBridgePeerCheck.swift
//  Aere Browser
//
//  (M18 Phase 3, socket-mcp) Who may talk to the bridge: only Aere's own `aere` helper, run by the same user. Checked
//  on every accepted connection before anything is read:
//    1. `getpeereid`: the peer's uid is ours;
//    2. the peer's audit token (`getsockopt(SOL_LOCAL, LOCAL_PEERTOKEN)`) → its code (`SecCodeCopyGuestWithAttributes`)
//       → `SecCodeCheckValidity` against a requirement built from Aere's own signature: `identifier "<app id>.helper"`
//       and, when Aere has a team id, `anchor apple generic and certificate leaf[subject.OU] = "<team>"`;
//    3. without a team id (ad-hoc builds), the peer's path must also be the embedded helper
//       (`<app>/Contents/Helpers/aere`, symlinks resolved).
//  The audit token names the exact process (no pid reuse race). Outside tools (`claude`, `codex`, …) are told apart by
//  what the helper says in its hello, never trusted for who may connect.
//

import Darwin
import Foundation
import Security

nonisolated struct AgentBridgePeerRule: @unchecked Sendable {
    /// `SecRequirement` is an immutable CF object; it is only read after creation.
    let requirement: SecRequirement
    /// Required peer path (resolved) when Aere has no team id.
    let helperPath: String?
    let uid: uid_t

    /// The rule for this app: its bundle id + ".helper", its team (if signed with one) or the embedded helper's path.
    static func current() -> AgentBridgePeerRule? {
        let bundleID = Bundle.main.bundleIdentifier ?? AereBuildIdentity.current.bundleIdentifier
        var text = "identifier \"\(bundleID).helper\""
        var helperPath: String?
        if let team = teamIdentifier() {
            text += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        } else {
            helperPath = embeddedHelperURL.resolvingSymlinksInPath().standardizedFileURL.path
        }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            return nil
        }
        return AgentBridgePeerRule(requirement: requirement, helperPath: helperPath, uid: getuid())
    }

    static var embeddedHelperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/aere", isDirectory: false)
    }

    /// The team identifier of the running app's signature, or nil (ad-hoc / unsigned).
    static func teamIdentifier() -> String? {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return nil }
        let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        return (team?.isEmpty == false) ? team : nil
    }
}

nonisolated enum AgentBridgePeerCheck {
    /// <sys/un.h>: `SOL_LOCAL` 0, `LOCAL_PEERTOKEN` 0x006.
    static let solLocal: Int32 = 0
    static let localPeerToken: Int32 = 0x006

    enum Verdict: Equatable {
        case allowed
        case refused(String)
    }

    static func check(_ fd: Int32, rule: AgentBridgePeerRule) -> Verdict {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return .refused("getpeereid failed") }
        guard uid == rule.uid else { return .refused("another user (uid \(uid))") }
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, solLocal, localPeerToken, &token, &length) == 0,
              length == socklen_t(MemoryLayout<audit_token_t>.size) else { return .refused("no audit token") }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit as String: tokenData] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else {
            return .refused("no code for the peer")
        }
        let status = SecCodeCheckValidity(code, [], rule.requirement)
        guard status == errSecSuccess else { return .refused("signature check \(status)") }
        if let required = rule.helperPath {
            var staticCode: SecStaticCode?
            guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
                return .refused("no static code")
            }
            var url: CFURL?
            guard SecCodeCopyPath(staticCode, [], &url) == errSecSuccess, let url = url as URL? else { return .refused("no path") }
            guard url.resolvingSymlinksInPath().standardizedFileURL.path == required else { return .refused("not the embedded helper") }
        }
        return .allowed
    }
}

/// (#1661) The program that started a connecting helper, worked out by Aere itself (never from the hello): the peer's
/// pid (`LOCAL_PEERPID`), its parent (`proc_pidinfo` `PROC_PIDTBSDINFO`), that parent's executable name and its code
/// signature (`SecCodeCopyGuestWithAttributes` by pid, `SecCodeCheckValidity`, signing identifier + team id, or
/// "Apple" for Apple-anchored code). Shown on the consent card as "Started by …"; never a key for anything. The parent
/// is looked up by pid while the helper is connected (it can't be reaped while its child runs, but a parent that exits
/// at once can leave nothing to read: then "unknown").
nonisolated struct AgentBridgeCaller: Equatable, Sendable {
    var parentPID: pid_t
    /// The parent's executable name ("claude", "zsh", …), or "unknown".
    var name: String
    /// "com.anthropic.claude-code, team Q6L2SF6YDW", "com.apple.zsh, Apple", or "not signed or not verified".
    var signature: String

    static let unverifiedSignature = "not signed or not verified"

    /// "claude (com.anthropic.claude-code, team …)".
    var summary: String { "\(name) (\(signature))" }

    static func of(peer fd: Int32) -> AgentBridgeCaller? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        // <sys/un.h>: LOCAL_PEERPID 0x002.
        guard getsockopt(fd, AgentBridgePeerCheck.solLocal, 0x002, &pid, &length) == 0, pid > 0 else { return nil }
        return of(childPID: pid)
    }

    static func of(childPID pid: pid_t) -> AgentBridgeCaller? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let parent = pid_t(info.pbi_ppid)
        guard parent > 0 else { return nil }
        return AgentBridgeCaller(parentPID: parent, name: executableName(parent) ?? "unknown", signature: signature(of: parent))
    }

    static func executableName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let name = (String(cString: buffer) as NSString).lastPathComponent
        return name.isEmpty ? nil : String(name.prefix(60))
    }

    static func signature(of pid: pid_t) -> String {
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return unverifiedSignature }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return unverifiedSignature }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let identifier = (dictionary[kSecCodeInfoIdentifier as String] as? String).map({ String($0.prefix(80)) }),
              !identifier.isEmpty else { return unverifiedSignature }
        if let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
            return "\(identifier), team \(team.prefix(20))"
        }
        var apple: SecRequirement?
        if SecRequirementCreateWithString("anchor apple" as CFString, [], &apple) == errSecSuccess, let apple,
           SecCodeCheckValidity(code, [], apple) == errSecSuccess {
            return "\(identifier), Apple"
        }
        return "\(identifier), \(unverifiedSignature)"
    }
}

/// (2026-12-14, chat UI while agents work) The programs that used each bridge session (command line or MCP): the
/// calling helper's parent and every process above it. An Agent pane chat's own agent that drives the browser through
/// its `aere` skill (Antigravity does) opens a session of its own; this lets the pane tell that it is the chat's own
/// work and not show it as "another agent" with Take over / Stop. The latest-caller record is display only; (step 3)
/// `chatSession(underCaller:)` uses the caller chain to give the command line under a chat's agent that chat's session.
@MainActor
enum AgentSessionCallers {
    /// The latest caller's process chain per session. (Review) Only the latest: a Connect key shared by the pane's agent
    /// and the same agent in Terminal shows as Terminal's again as soon as Terminal uses it.
    private static var latest: [AgentSessionID: Set<pid_t>] = [:]
    /// How far up the process tree a caller is followed.
    nonisolated static let maxDepth = 24

    static func note(_ session: AgentSessionID, caller: AgentBridgeCaller?) {
        guard let caller, caller.parentPID > 0 else { return }
        latest[session] = Set(chain(from: caller.parentPID))
        // Sessions that ended are forgotten (a pid can be reused later).
        if latest.count > 32 {
            let open = AgentServices.shared.sessions?.openSessionIDs ?? []
            latest = latest.filter { open.contains($0.key) }
        }
    }

    /// Whether session `id`'s latest caller runs under process `pid`.
    static func session(_ id: AgentSessionID, wasStartedUnder pid: pid_t) -> Bool {
        pid > 1 && (latest[id]?.contains(pid) ?? false)
    }

    static func forget(_ id: AgentSessionID) { latest[id] = nil }

    /// `pid` and its parents, up to `maxDepth`, stopping at launchd.
    nonisolated static func chain(from pid: pid_t) -> [pid_t] {
        chain(from: pid) { current in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return pid_t(info.pbi_ppid)
        }
    }

    /// `chain(from:)` with the parent lookup given (tests: a fake process table). `parentOf` returns nil when the
    /// process is gone.
    nonisolated static func chain(from pid: pid_t, parentOf: (pid_t) -> pid_t?) -> [pid_t] {
        var out: [pid_t] = []
        var current = pid
        while current > 1, out.count < maxDepth, !out.contains(current) {
            out.append(current)
            guard let parent = parentOf(current) else { break }
            current = parent
        }
        return out
    }

    /// (Lean agent tools, step 3, 2026-12-17) The open browser session of the Aere chat whose agent program the helper
    /// runs under (`parentPID` is the helper's parent, worked out by Aere, never told by the helper), or nil. The
    /// command line and `aere script` run by a chat's own agent use it: the chat's tabs, grants and project, no card of
    /// their own, and never another chat's session (the problem Ardia's shared CLI session has).
    static func chatSession(underCaller parentPID: pid_t?) -> (any AgentSessionHandle)? {
        guard let parentPID, parentPID > 1 else { return nil }
        let chats = ProjectSpaces.allChats
        guard let index = chatIndex(callerChain: chain(from: parentPID), agentPIDs: chats.map(\.agentProcessIdentifier)),
              let id = chats[index].openSessionID else { return nil }
        return AgentSessionManager.shared.sessions[id]
    }

    /// (2026-12-18) The helper modes a chat's own agent is bound to its chat in: the command line, `aere script` and
    /// `aere mcp` (the agent's global Connect entry beside the chat's own server). A chat key's MCP is bound by its key.
    nonisolated static func modeBindsToChat(_ mode: String) -> Bool { ["cli", "script", "mcp"].contains(mode) }

    /// Which chat's agent program (by `agentPIDs`, nil = not running) the caller chain runs under: the nearest one,
    /// so an agent started by another chat's agent counts as its own chat's.
    nonisolated static func chatIndex(callerChain: [pid_t], agentPIDs: [pid_t?]) -> Int? {
        for pid in callerChain where pid > 1 {
            if let index = agentPIDs.firstIndex(where: { $0 == pid }) { return index }
        }
        return nil
    }

    /// (Nightly 2026-12-15, SEC-B3) Whether an `aere mcp` helper may use an Agent pane chat's key.
    nonisolated enum PaneKeyCaller: Equatable, Sendable {
        /// The helper runs under the chat's own agent program.
        case chatsOwnAgent
        /// The chat's agent program or the helper's parent isn't known: allowed as before, and logged.
        case unknown
        /// The helper runs outside the chat's agent program: the key was taken from somewhere else.
        case outside
    }

    /// The real helper is always the chat's agent's descendant (Claude Code's adapter → claude → aere; Codex and the
    /// others start it directly), so a chat key only works from under that program. `callerChain` is the helper's
    /// parent and every process above it (nil: unknown).
    nonisolated static func paneKeyCaller(agentPID: pid_t?, callerChain: [pid_t]?) -> PaneKeyCaller {
        guard let agentPID, agentPID > 1, let callerChain, !callerChain.isEmpty else { return .unknown }
        return callerChain.contains(agentPID) ? .chatsOwnAgent : .outside
    }
}
