//
//  AgentConnectRepair.swift
//  Aere Browser
//
//  (2026-12-14, Sanskar: "fix it, make sure that never happens again") Play-test and test builds run from /tmp and
//  Xcode's build folders. With "Connect agents automatically" on, such a build rewrote the person's own Claude Code,
//  Codex and Antigravity settings (and the `aere` skill wrappers) to run ITS helper. Once the build was deleted, every
//  agent lost Aere ("ENOENT … /private/tmp/aere-playtest-app/…/Helpers/aere"). Two parts keep that from happening again:
//
//  1. `AgentConnectPolicy`: a copy of Aere may only write an agent's settings when it lives somewhere lasting (not a
//     temporary folder, build products, an App Translocation copy or the Trash), and only the Release app does it
//     without a press (auto-connect, the onboarding step, skills added by themselves, the projects skill update).
//     The XCTest host / `--ui-testing` keep working as before: their connector writes into an isolated home.
//  2. `AgentConnectRepair`: at launch (Agents on), the Release app looks at every agent's `aere` entry and skill
//     wrapper. One that runs an Aere helper which is gone, or which sits in a temporary place, is pointed back at this
//     app (a new key, through the same preview + apply as Connect). Entries that run another installed copy (a Dev app
//     in ~/Applications) and entries that aren't Aere's own (`…/X.app/Contents/Helpers/aere`) are left alone.
//
//  (2026-12-24) The same launch step moves this app's own keys out of agents' settings: an entry or wrapper that still holds
//  its key gets a new one in a file (`AgentKeyFile`); nothing else in it changes. The old key, which may have been printed
//  somewhere, stops working at the launch after (an agent that is open still uses it).
//

import AereAgentKit
import Foundation
import OSLog

// MARK: - Policy

nonisolated enum AgentConnectPlacement {
    /// Whether `path` is somewhere that goes away: a temporary folder, Xcode's build products, an App Translocation
    /// copy, or the Trash.
    static func isTemporary(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return true }
        let standard = (path as NSString).standardizingPath
        for candidate in [path, standard] {
            for prefix in ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/", "/var/tmp/", "/private/var/tmp/"]
                where candidate.hasPrefix(prefix) { return true }
            for part in ["/DerivedData/", "/Build/Products/", "/AppTranslocation/", "/.Trash/", "/.Trashes/"]
                where candidate.contains(part) { return true }
        }
        let temp = (NSTemporaryDirectory() as NSString).standardizingPath
        if temp.count > 1 && (standard == temp || standard.hasPrefix(temp + "/")) { return true }
        // (Review) A copy run straight from a mounted disk image or a removable drive goes away on eject.
        return isOnPassingVolume(standard)
    }

    /// `/Volumes/<name>/…` on a read-only, removable or ejectable volume (a mounted disk image, a USB stick).
    static func isOnPassingVolume(_ path: String) -> Bool {
        guard let root = volumeRoot(path), FileManager.default.fileExists(atPath: root) else { return false }
        let values = try? URL(fileURLWithPath: root, isDirectory: true)
            .resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeIsRemovableKey, .volumeIsEjectableKey])
        return values?.volumeIsReadOnly == true || values?.volumeIsRemovable == true || values?.volumeIsEjectable == true
    }

    /// `/Volumes/<name>` for a path under it, else nil.
    static func volumeRoot(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return "/Volumes/\(parts[1])"
    }

    /// An `aere` command that Aere itself wrote: the helper inside an Aere app bundle.
    static func isAereHelper(_ command: String) -> Bool {
        command.hasPrefix("/") && command.hasSuffix(".app/Contents/Helpers/aere")
    }

    /// Aere's own helper that is gone, or sits somewhere that goes away. (Review) A helper on a drive that simply isn't
    /// mounted right now is left alone: it comes back when the drive does.
    static func isStaleHelper(_ command: String, fileExists: (String) -> Bool) -> Bool {
        guard isAereHelper(command) else { return false }
        if isTemporary(command) { return true }
        if let root = volumeRoot(command), !FileManager.default.fileExists(atPath: root) { return false }
        return !fileExists(command)
    }
}

/// What this copy of Aere may do to the person's own agent settings (outside its own folders).
nonisolated struct AgentConnectPolicy: Sendable, Equatable {
    /// Connect (a press), add skills: only from a lasting place, so an agent never ends up running a helper that goes away.
    var mayWriteAgentSettings: Bool
    /// Write without a press (auto-connect, onboarding, skills added by themselves): the Release app only.
    var mayConnectAutomatically: Bool
    /// Touch the real home folder without a press (the launch repair, the projects skill update): the Release app only,
    /// never the test host.
    var mayRepairAtLaunch: Bool

    static func evaluate(isDev: Bool, isTestProcess: Bool, bundlePath: String) -> AgentConnectPolicy {
        // Tests write into an isolated home (`AgentConnector.makeDefault`), so they keep every path they always had.
        if isTestProcess { return AgentConnectPolicy(mayWriteAgentSettings: true, mayConnectAutomatically: true, mayRepairAtLaunch: false) }
        let lasting = !AgentConnectPlacement.isTemporary(bundlePath)
        return AgentConnectPolicy(mayWriteAgentSettings: lasting, mayConnectAutomatically: lasting && !isDev,
                                  mayRepairAtLaunch: lasting && !isDev)
    }

    /// (Tests) Replaces the running app's policy.
    nonisolated(unsafe) static var overrideForTests: AgentConnectPolicy?

    static var current: AgentConnectPolicy {
        overrideForTests ?? evaluate(isDev: AereBuildIdentity.current.isDev, isTestProcess: AereBuildIdentity.isTestProcess,
                                     bundlePath: Bundle.main.bundlePath)
    }

    static let temporaryCopyMessage = "This copy of Aere runs from a temporary folder, so it doesn't connect agents: "
        + "they would lose Aere as soon as it's deleted."
    static let temporaryCopyNextStep = "Open the Aere in your Applications folder and connect there."
}

// MARK: - Repair

@MainActor
enum AgentConnectRepair {
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "agent-connect")

    /// The targets whose `aere` entry or skill wrapper runs a stale Aere helper.
    struct Stale: Equatable, Sendable {
        var entries: [AgentConnectTarget] = []
        var skills: [AgentConnectTarget] = []
        /// (Lean agent tools) Of `skills`, those listed only for an older text (their wrapper's helper is fine).
        var outdatedTexts: [AgentConnectTarget] = []
        /// Entries and wrappers that run this app's helper and need another key (`AgentConnector.renewKey`): they hold it
        /// themselves, or its file is gone.
        var entryKeys: [AgentConnectTarget] = []
        var skillKeys: [AgentConnectTarget] = []
        var isEmpty: Bool { entries.isEmpty && skills.isEmpty && entryKeys.isEmpty && skillKeys.isEmpty }
    }

    struct Outcome: Equatable, Sendable {
        var repaired: [AgentConnectTarget] = []
        var skills: [AgentConnectTarget] = []
        var problems: [String] = []
        /// Agents that got a new key in a file, for their entry or their skill's command.
        var newKeys: [AgentConnectTarget] = []
    }

    /// Repairs run this launch (each launch tries once).
    private(set) static var ranThisLaunch = false
    private(set) static var lastOutcome: Outcome?

    /// Reads what each listed agent runs for `aere` under `home`. Never writes. `keys`: the ids of the keys Aere knows.
    nonisolated static func stale(home: URL, helper: String, keys: Set<String> = [],
                                  fileExists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Stale {
        var result = Stale()
        func needsKey(_ value: String?, _ target: AgentConnectTarget, _ via: String) -> Bool {
            guard let value else { return false }
            let isKnown = AgentClientTokens.clientID(inSettings: value).map(keys.contains) == true
            return AgentConnector.mayReplaceKey(value, isKnown: isKnown, of: target, via: via)
        }
        for target in AgentConnectTarget.allCases {
            let entry = entry(target, home: home)
            if let command = entry?.command, command != helper,
               AgentConnectPlacement.isStaleHelper(command, fileExists: fileExists) {
                result.entries.append(target)
            } else if entry?.command == helper, needsKey(entry?.token, target, "mcp") {
                result.entryKeys.append(target)
            }
            if let folder = AgentConnector.skillFolder(for: target).map({ home.appendingPathComponent($0, isDirectory: true) }),
               wrapperCommand(folder) == helper, needsKey(AgentConnector.wrapperToken(folder), target, "cli") {
                result.skillKeys.append(target)
            }
            if let folder = AgentConnector.skillFolder(for: target),
               let command = wrapperCommand(home.appendingPathComponent(folder, isDirectory: true)), command != helper,
               AgentConnectPlacement.isStaleHelper(command, fileExists: fileExists) {
                result.skills.append(target)
            } else if let folder = AgentConnector.skillFolder(for: target),
                      hasOutdatedSkillText(home.appendingPathComponent(folder, isDirectory: true)) {
                // (Lean agent tools, step 3) A skill text an older Aere wrote, unchanged since: written again in today's words.
                result.skills.append(target)
                result.outdatedTexts.append(target)
            }
        }
        return result
    }

    /// The command of `target`'s `aere` entry, if it has one.
    nonisolated static func entryCommand(_ target: AgentConnectTarget, home: URL) -> String? { entry(target, home: home)?.command }

    /// An agent's `aere` entry.
    struct FoundEntry: Sendable {
        var command: String?
        var args: [String]?
        /// What it has as its key.
        var token: String?
        /// (JSON) Nothing in it but what Aere puts there.
        var isAsAereWroteIt = true
    }

    nonisolated static func entry(_ target: AgentConnectTarget, home: URL) -> FoundEntry? {
        let file = target == .claudeCode ? home.appendingPathComponent(".claude.json") : AgentConnector.file(for: target, home: home)
        return file.flatMap { try? AgentConnectFiles.read($0) }.flatMap { entry(target, in: $0) }
    }

    nonisolated static func entry(_ target: AgentConnectTarget, in data: Data) -> FoundEntry? {
        if target == .codex {
            guard let text = AgentConnectTOML.text(of: data)?.text,
                  let found = AgentConnectTOML.entry(in: AgentConnectTOML.Document(text)) else { return nil }
            return FoundEntry(command: found.command, args: found.args, token: found.token)
        }
        guard let scan = try? AgentConnectJSON.scan(data), let found = try? AgentConnectJSON.existingEntry(in: scan) else { return nil }
        let members = (try? JSONSerialization.jsonObject(with: Data(found.raw.utf8))) as? [String: Any]
        let isAsWritten = members.map { all in
            Set(all.keys).isSubset(of: ["type", "command", "args", "env"]) && found.args == ["mcp"]
                && (all["env"] as? [String: Any]).map { Set($0.keys) == [AgentClientTokens.environmentName] } == true
        } ?? false
        return FoundEntry(command: found.command, args: found.args, token: found.token, isAsAereWroteIt: isAsWritten)
    }

    /// Whether the folder's `aere` skill is one an older Aere wrote, word for word (one the person edited is theirs and
    /// stays as it is), beside a wrapper Aere wrote.
    nonisolated static func hasOutdatedSkillText(_ folder: URL) -> Bool {
        guard wrapperCommand(folder) != nil,
              let data = try? AgentConnectFiles.read(folder.appendingPathComponent("SKILL.md")),
              let text = String(data: data, encoding: .utf8), AgentSkillVersions.isShipped(text, skill: "aere") else { return false }
        let current = AgentConnectSkill.text(commandPath: folder.appendingPathComponent("aere").path)
        return AgentSkillVersions.hash(text, skill: "aere") != AgentSkillVersions.hash(current, skill: "aere")
    }

    /// The helper an `aere` skill wrapper (`exec '<helper>' "$@"`) runs, if the folder has one Aere wrote. A path with a
    /// single quote in it (written `'\''`) reads short and so never counts as stale: a safe miss.
    nonisolated static func wrapperCommand(_ folder: URL) -> String? {
        guard let data = try? AgentConnectFiles.read(folder.appendingPathComponent("aere")),
              let text = String(data: data, encoding: .utf8), text.contains("Written by Aere Browser"),
              let start = text.range(of: "exec '") else { return nil }
        let rest = text[start.upperBound...]
        guard let end = rest.firstIndex(of: "'") else { return nil }
        return String(rest[..<end])
    }

    /// Points every stale entry and skill wrapper under `connector`'s home at `connector`'s helper.
    static func repair(using connector: AgentConnector,
                       fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                       shouldContinue: () -> Bool = { true }) async -> Outcome {
        let home = connector.home
        let helper = connector.helperPath
        // (Review) The files (~/.claude.json can be megabytes) are read off the main actor.
        let keys = Set(AgentClientTokens.shared.entries.map(\.keyID))
        var found = await staleOffMain(home: home, helper: helper, keys: keys, fileExists: fileExists)
        if AgentConnector.claudeLostItsEntry, !found.entryKeys.contains(.claudeCode) { found.entryKeys.append(.claudeCode) }
        var outcome = Outcome()
        guard !found.isEmpty else { return outcome }
        for target in found.entries {
            // (Review) Agents turned off (or the launch's connector replaced) mid-way: write nothing more.
            guard shouldContinue() else { return outcome }
            // (Review) One the person disconnected, also just now, isn't pointed back at Aere.
            guard !AgentConnectFlow.disconnected.contains(target) else { continue }
            do {
                if let problem = try await AgentConnectFlow.connect(target, using: connector, automatically: true) {
                    outcome.problems.append("\(target.displayName): \(problem)")
                }
                outcome.repaired.append(target)
            } catch {
                guard !AgentConnectFlow.disconnected.contains(target) else { continue }
                outcome.problems.append("\(target.displayName): \(AgentConnectFlow.describe(error))")
            }
        }
        // A wrapper whose entry was fine (or was just repaired, which wrote a new skill too) is replaced on its own.
        let stillStale = found.skills.isEmpty ? [] : await staleOffMain(home: home, helper: helper, keys: keys, fileExists: fileExists).skills
        for target in stillStale where found.skills.contains(target) {
            guard shouldContinue() else { return outcome }
            guard !AgentConnectFlow.disconnected.contains(target) else { continue }
            // (Review) Only a new text: never in a shared folder whose wrapper holds another agent's key (Gemini CLI's in
            // ~/.gemini/skills), which would connect an agent the person didn't.
            if found.outdatedTexts.contains(target), let folder = AgentConnector.skillFolder(for: target),
               let owner = AgentConnector.wrapperEntry(home.appendingPathComponent(folder, isDirectory: true)),
               owner.target != target.rawValue { continue }
            do {
                try await connector.updateSkill(for: target)
                outcome.skills.append(target)
            } catch {
                guard !AgentConnectFlow.disconnected.contains(target) else { continue }
                outcome.problems.append("\(target.displayName) skill: \(AgentConnectFlow.describe(error))")
            }
        }
        for target in AgentConnectTarget.allCases {
            let renewals = [found.entryKeys.contains(target) ? connector.renewKey : nil,
                            found.skillKeys.contains(target) ? connector.renewSkillKey : nil].compactMap(\.self)
            for renew in renewals {
                guard shouldContinue() else { return outcome }
                guard !AgentConnectFlow.disconnected.contains(target) else { continue }
                do {
                    if try await renew(target), !outcome.newKeys.contains(target) { outcome.newKeys.append(target) }
                } catch {
                    guard !AgentConnectFlow.disconnected.contains(target) else { continue }
                    outcome.problems.append("\(target.displayName) key: \(AgentConnectFlow.describe(error))")
                }
            }
        }
        return outcome
    }

    @concurrent
    private nonisolated static func staleOffMain(home: URL, helper: String, keys: Set<String>,
                                                 fileExists: @escaping @Sendable (String) -> Bool) async -> Stale {
        stale(home: home, helper: helper, keys: keys, fileExists: fileExists)
    }

    /// Ends the old keys an earlier launch replaced, except one that an agent's settings hold (it wrote them back).
    static func dropReplacedKeys(home: URL, before date: Date) async {
        guard AgentClientTokens.shared.entries.contains(where: { $0.replacedAt.map { $0 < date } == true }) else { return }
        let (inUse, unread) = await keysInSettings(home: home)
        if !unread.isEmpty { log.notice("old keys kept, settings can't be read: [\(unread.sorted().joined(separator: ", "), privacy: .public)]") }
        AgentClientTokens.shared.dropReplaced(before: date, inUse: inUse, exceptOf: unread)
    }

    @concurrent
    private nonisolated static func keysInSettings(home: URL) async -> (keys: Set<String>, unreadTargets: Set<String>) {
        var keys: Set<String> = [], unread: Set<String> = []
        for target in AgentConnectTarget.allCases {
            let file = target == .claudeCode ? home.appendingPathComponent(".claude.json") : AgentConnector.file(for: target, home: home)
            do {
                if let file, let data = try AgentConnectFiles.read(file),
                   !data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) {
                    // (Review) Its agent may be writing it just now: what can't be read may hold a key.
                    if target != .codex { _ = try AgentConnectJSON.parse(AgentConnectJSON.scan(data)) }
                    if let key = entry(target, in: data)?.token.flatMap(AgentClientTokens.clientID(inSettings:)) { keys.insert(key) }
                }
            } catch { unread.insert(target.rawValue) }
            if let folder = AgentConnector.skillFolder(for: target).map({ home.appendingPathComponent($0, isDirectory: true) }),
               let key = AgentConnector.wrapperToken(folder).flatMap(AgentClientTokens.clientID(inSettings:)) { keys.insert(key) }
        }
        return (keys, unread)
    }

    /// Whether a launch repair may run now: the Release app from a lasting place, Agents on, and (review) the person's
    /// "Connect agents automatically" on, since a repair writes agents' settings without a press.
    static var mayRunAtLaunch: Bool {
        AgentConnectPolicy.current.mayRepairAtLaunch && AereSettings.shared.agentsEnabled && AgentConnectFlow.autoConnect
    }

    private static let launched = Date()

    /// Once per launch, with Agents on, in the Release app from a lasting place: repair what a deleted copy left behind.
    static func runAtLaunchIfNeeded() {
        guard !ranThisLaunch, let connector = AgentServices.shared.connectors as? AgentConnector else { return }
        let launched = self.launched
        guard mayRunAtLaunch else {
            // (Also with "Connect agents automatically" off: this writes nothing of the agents'.)
            if AgentConnectPolicy.current.mayRepairAtLaunch { Task { await dropReplacedKeys(home: connector.home, before: launched) } }
            return
        }
        ranThisLaunch = true
        Task { @MainActor in
            // First, so that nothing connects with one of these any more.
            await dropReplacedKeys(home: connector.home, before: launched)
            let outcome = await repair(using: connector, shouldContinue: {
                mayRunAtLaunch && AgentServices.shared.connectors === connector
            })
            lastOutcome = outcome
            if outcome != Outcome() {
                let names = (outcome.repaired + outcome.skills).map(\.rawValue).joined(separator: ", ")
                let renewed = outcome.newKeys.map(\.rawValue).joined(separator: ", ")
                log.notice("repaired agent connections: [\(names, privacy: .public)] new keys: [\(renewed, privacy: .public)] problems: \(outcome.problems.count)")
                for problem in outcome.problems { log.error("repair: \(problem, privacy: .public)") }
            }
        }
    }

    static func resetForTests() {
        ranThisLaunch = false
        lastOutcome = nil
    }
}
