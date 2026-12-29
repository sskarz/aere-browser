//
//  AgentNpmPackages.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) OpenCode's plugins are npm packages. What npm says of one, before the person adds
//  it, and the newest version of the ones OpenCode has. Only names that are in OpenCode's settings, or that the person typed, are
//  asked for, and nothing else is sent.
//

import Foundation

nonisolated struct AgentNpmPackage: Equatable, Sendable {
    var name: String
    var version: String
    var summary = ""
    var maker: String?
    /// The version the person asked for; without one OpenCode always takes the newest.
    var asked: String?

    /// What OpenCode is to add. A version by another name ("next") is the one npm said that is now, as it was shown.
    var id: String { asked == nil ? name : "\(name)@\(version)" }

    /// npm's answer to `/<name>/<version>`.
    init?(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = object["name"] as? String, let version = object["version"] as? String, !name.isEmpty, !version.isEmpty else { return nil }
        func line(_ value: Any?) -> String? {
            let words = (value as? String)?.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            return words.flatMap { $0.isEmpty ? nil : String($0.prefix(300)) }
        }
        self.name = name
        self.version = version
        summary = line(object["description"]) ?? ""
        // ("Ann <ann@example.com> (https://…)", or the same in parts.)
        let author = line((object["author"] as? [String: Any])?["name"]) ?? line(object["author"]).flatMap { line(String($0.prefix { $0 != "<" && $0 != "(" })) }
        maker = author ?? line((object["_npmUser"] as? [String: Any])?["name"])
    }

    /// "1.2.0" of "@scope/name@1.2.0".
    static func version(of typed: String) -> String? {
        let name = AgentPluginRules.npmName(typed)
        return name == typed ? nil : String(typed.dropFirst(name.count + 1))
    }

    static func address(_ name: String) -> URL? {
        // ("@scope/name" is one part of the address.)
        guard AgentPluginRules.problem(npm: name) == nil else { return nil }
        return URL(string: "https://registry.npmjs.org/\(AgentPluginRules.npmName(name).replacingOccurrences(of: "/", with: "%2F"))/\(version(of: name) ?? "latest")")
    }
}

@MainActor
final class AgentNpmPackages {
    static let shared = AgentNpmPackages()
    /// (Tests) Instead of asking npm.
    static var testAnswer: ((URL) async throws -> Data)?

    /// By name.
    private(set) var known: [String: AgentNpmPackage] = [:]
    private var askedAt: [String: Date] = [:]
    static let keptFor: TimeInterval = 3600, most = 30

    func find(_ typed: String) async throws -> AgentNpmPackage {
        guard AereSettings.shared.agentsEnabled else { throw AgentToolsFailure(AgentPluginsBoard.areOff) }
        guard let url = AgentNpmPackage.address(typed) else { throw AgentToolsFailure(AgentPluginRules.problem(npm: typed) ?? "That name can’t be used.") }
        let data: Data
        do {
            if let answer = Self.testAnswer { data = try await answer(url) } else { data = try await ProjectPluginDownload.get(url, limit: 2_097_152, staysOnHost: true, tries: 2) }
        } catch ProjectPluginDownload.Failure.notThere {
            throw AgentToolsFailure("npm has nothing called \(typed).")
        } catch {
            throw AgentToolsFailure("Aere couldn’t reach npm. Try again in a moment.")
        }
        guard var found = AgentNpmPackage(data) else { throw AgentToolsFailure("Aere can’t read npm’s answer.") }
        found.asked = AgentNpmPackage.version(of: typed)
        // (Only the newest says whether there is a newer one.)
        if found.asked == nil { known[found.name] = found }
        return found
    }

    /// The newest version of each, asked for once an hour. True when something new is known.
    func check(_ names: [String]) async -> Bool {
        let now = Date(), before = known
        for name in names.prefix(Self.most) where askedAt[name].map({ now.timeIntervalSince($0) > Self.keptFor }) ?? true {
            askedAt[name] = now
            _ = try? await find(name)
        }
        return known != before
    }

    func resetForTests() {
        known = [:]
        askedAt = [:]
        Self.testAnswer = nil
    }
}
