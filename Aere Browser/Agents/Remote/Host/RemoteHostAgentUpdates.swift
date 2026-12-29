//
//  RemoteHostAgentUpdates.swift
//  Aere Browser
//
//  (Update from the phone, 2026-12-26) The agents of this Mac that a phone can update: the person's own Codex and OpenCode, when a newer
//  version is out. Claude Code, Antigravity and Copilot keep themselves up to date, and a copy that Aere installed moves with Aere.
//
//  Which version is the newest is asked of the place each is published at, once an hour at most and only while a phone shows this Mac's
//  card. The answer decides only whether "Update" is offered: what is installed, and from where, is up to the agent's own updater
//  (`AgentUpdates`), as when somebody presses Update here.
//

import AereAgentKit
import Foundation

@MainActor
final class RemoteHostAgentUpdates {
    nonisolated static let kinds: [AgentPaneAgentKind] = [.codex, .opencode]
    static let notThatOne = "That agent isn\u{2019}t updated from an iPhone."

    private(set) var all: [RemoteUpdate.Agent] = []
    private let changed: @MainActor () -> Void
    private var lookedAt: TimeInterval?
    /// The newest version an updater didn't get to (Homebrew has it a few days later, say): not offered again.
    private var outOfReach: [String: String] = [:]
    /// Tests have their own.
    var newest: (AgentPaneAgentKind) async -> String? = { await RemoteHostAgentUpdates.askForNewest($0) }
    var installed: (AgentPaneAgentKind) async -> String? = { await RemoteHostAgentUpdates.ownVersion($0) }
    var run: (AgentPaneAgentKind, String) async throws -> Void = { _ = try await AgentUpdates.run($0, name: $1) }

    init(changed: @escaping @MainActor () -> Void) { self.changed = changed }

    func look() {
        // The person has seen these.
        let old = all
        all.removeAll { $0.newer == nil && $0.isUpdating != true }
        if all != old { changed() }
        let now = ProcessInfo.processInfo.systemUptime
        guard lookedAt.map({ now - $0 >= 3600 }) ?? true, AereSettings.shared.agentsEnabled else { return }
        lookedAt = now
        Task {
            for kind in Self.kinds {
                guard let version = await installed(kind) else { continue }
                guard let newest = await newest(kind) else {
                    // No line, say: again in five minutes.
                    lookedAt = now - 3300
                    continue
                }
                let id = kind.rawValue
                guard outOfReach[id] != newest, !all.contains(where: { $0.id == id && $0.isUpdating == true }) else { continue }
                all.removeAll { $0.id == id }
                if AgentAntigravityRuntime.isOlder(version, than: newest) == true {
                    all.append(RemoteUpdate.Agent(id: id, name: AereAgent(kind: kind).displayName, version: version, newer: newest))
                }
                changed()
            }
        }
    }

    /// Nil: it begins.
    func update(_ id: String) -> String? {
        guard let kind = Self.kinds.first(where: { $0.rawValue == id }), let place = all.firstIndex(where: { $0.id == id }), let newest = all[place].newer else { return Self.notThatOne }
        guard all[place].isUpdating != true else { return nil }
        guard !AgentUpdates.running.contains(kind) else { return AgentUpdater.Failure.alreadyUpdating(all[place].name).localizedDescription }
        // (The sign-in ends with a look at the account, which starts the very program that would be replaced.)
        guard !RemoteHostSignIns.shared.isBeingSignedIn(kind) else { return "\(all[place].name) is being signed in. Update it after that." }
        (all[place].isUpdating, all[place].problem) = (true, nil)
        let name = all[place].name, was = all[place].version
        Task {
            var problem: String?, isBroken = false
            do { try await run(kind, name) } catch {
                problem = error.localizedDescription
                if case .doesNotStart = error as? AgentUpdater.Failure { isBroken = true }
            }
            let now = await installed(kind) ?? was
            guard let place = all.firstIndex(where: { $0.id == id }) else { return }
            all[place].isUpdating = nil
            all[place].version = now
            // Its updater may know of a newer one than was asked for here.
            if AgentAntigravityRuntime.isOlder(now, than: newest) == false || now != was {
                all[place].newer = nil
                if isBroken { all[place].problem = problem }
            }
            else if let problem { all[place].problem = problem }
            else {
                outOfReach[id] = newest
                all[place].newer = nil
                all[place].problem = "Its own updater stayed at \(now)."
            }
            changed()
        }
        return nil
    }

    // MARK: Versions

    /// Of the person's own program. Nil: they have none.
    private static func ownVersion(_ kind: AgentPaneAgentKind) async -> String? {
        guard let program = await AgentToolsServices.program(for: kind), !AgentAdapterInstaller.isAereProgram(program.executable.path) else { return nil }
        let said = await AgentDetector.run(program.executable.path, program.prefix + ["--version"], environment: program.environment, timeout: 10)
        return said.status == 0 ? version(in: said.output) : nil
    }

    private static let session = URLSession(configuration: .statelessEphemeral())

    private static func askForNewest(_ kind: AgentPaneAgentKind) async -> String? {
        let address: String? = switch kind {
        case .codex: "https://registry.npmjs.org/@openai%2Fcodex/latest"
        case .opencode: "https://api.github.com/repos/anomalyco/opencode/releases/latest"
        case .claude, .antigravity, .copilot: nil
        }
        guard let url = address.flatMap(URL.init(string:)) else { return nil }
        guard let (data, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 15)), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return newest(in: data)
    }

    private nonisolated struct Release: Decodable {
        var version: String?
        var tag_name: String?
    }

    /// npm's answer, or GitHub's.
    nonisolated static func newest(in answer: Data) -> String? {
        guard let release = try? JSONDecoder().decode(Release.self, from: answer) else { return nil }
        return (release.version ?? release.tag_name).flatMap(version(in:))
    }

    /// "codex-cli 0.180.0", "v2.6.4": the numbers. One that is only a try-out ("0.181.0-alpha.2") doesn't count.
    nonisolated static func version(in text: String) -> String? {
        guard let match = text.firstMatch(of: /(?:^|\s)v?(\d{1,6}\.\d{1,6}\.\d{1,6})(?![\w.\-])/) else { return nil }
        return String(match.1)
    }
}
