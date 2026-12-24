@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (2026-12-14) A /tmp play-test build pointed the person's real Claude Code, Codex and Antigravity at its own helper;
/// once it was deleted, every agent lost Aere. These tests pin both halves of the fix: a temporary or Dev copy never
/// writes an agent's settings by itself, and the Release app points an entry left on a gone or temporary copy back at
/// itself. Everything runs in a temp home; nothing reads the real one.
extension AgentBridgeUnitTests {
    private static let repairReleaseHelper = "/Applications/Aere Browser.app/Contents/Helpers/aere"
    private static let repairGoneHelper = "/private/tmp/aere-playtest-app/Aere Browser Dev.app/Contents/Helpers/aere"
    private static let repairDevInstalled = "/Users/someone/Applications/Aere Browser Dev.app/Contents/Helpers/aere"

    private func repairTempHome() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aere-bridge-repair-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            AgentConnectPolicy.overrideForTests = nil
        }
        return home
    }

    private func repairWrite(_ home: URL, _ relative: String, _ content: String) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    private func repairRead(_ home: URL, _ relative: String) -> String? {
        (try? Data(contentsOf: home.appendingPathComponent(relative))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func repairWrapper(_ helper: String) -> String {
        "#!/bin/sh\n# Written by Aere Browser (Settings > Agents > Connect). It holds this agent's private Aere key: don't share it.\n"
            + "# Connecting the agent again replaces the key.\nAERE_CLIENT_TOKEN='aere_old' exec '\(helper)' \"$@\"\n"
    }

    /// A `claude` that records its arguments and writes ~/.claude.json the way `claude mcp add/remove` would.
    private func repairFakeClaude(in home: URL) throws -> AgentConnectEnvironment {
        let bin = home.deletingLastPathComponent().appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("claude")
        let body = "#!/bin/sh\necho \"$@\" >> \"$HOME/argv.log\"\ncase \"$2\" in\n"
            + "  add) key=\"${7#AERE_CLIENT_TOKEN=}\"; printf '{\"mcpServers\":{\"aere\":{\"type\":\"stdio\",\"command\":\"%s\",\"args\":[\"%s\"],\"env\":{\"AERE_CLIENT_TOKEN\":\"%s\"}}}}\\n' \"$9\" \"${10}\" \"$key\" > \"$HOME/.claude.json\" ;;\n"
            + "  remove) printf '{\"mcpServers\":{}}\\n' > \"$HOME/.claude.json\" ;;\nesac\n"
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return AgentConnectEnvironment(claudeExecutable: { _ in script }, claudeRunner: AgentConnectEnvironment.live.claudeRunner)
    }

    // MARK: Placement and policy

    func testRepairTemporaryPlacesAreRecognised() {
        for path in ["/tmp/aere-playtest-app/Aere Browser Dev.app", "/private/tmp/x/Aere Browser Dev.app/Contents/Helpers/aere",
                     "/private/var/folders/ab/T/Aere Browser.app", "/Users/a/Library/Developer/Xcode/DerivedData/x/Build/Products/Debug/Aere Browser Dev.app",
                     "/Users/a/Developer/DerivedData/aere-browser/Build/Products/Release/Aere Browser.app",
                     "/private/var/folders/x/AppTranslocation/ABC/d/Aere Browser.app", "/Users/a/.Trash/Aere Browser.app",
                     "relative/Aere Browser.app", NSTemporaryDirectory() + "Aere Browser Dev.app"] {
            XCTAssertTrue(AgentConnectPlacement.isTemporary(path), path)
        }
        for path in ["/Applications/Aere Browser.app", "/Users/a/Applications/Aere Browser Dev.app",
                     "/Applications/Aere Browser.app/Contents/Helpers/aere", "/Users/a/tmpstuff/Aere Browser.app"] {
            XCTAssertFalse(AgentConnectPlacement.isTemporary(path), path)
        }
        // Only Aere's own helper is ever "stale"; a person's own `aere` command is never touched.
        XCTAssertTrue(AgentConnectPlacement.isStaleHelper(Self.repairGoneHelper, fileExists: { _ in true }))
        XCTAssertTrue(AgentConnectPlacement.isStaleHelper(Self.repairDevInstalled, fileExists: { _ in false }))
        XCTAssertFalse(AgentConnectPlacement.isStaleHelper(Self.repairDevInstalled, fileExists: { _ in true }))
        XCTAssertFalse(AgentConnectPlacement.isStaleHelper("/tmp/my-own/aere", fileExists: { _ in false }))
        XCTAssertFalse(AgentConnectPlacement.isStaleHelper("aere", fileExists: { _ in false }))
    }

    func testRepairPolicyOnlyLetsALastingReleaseCopyWriteByItself() {
        let release = AgentConnectPolicy.evaluate(isDev: false, isTestProcess: false, bundlePath: "/Applications/Aere Browser.app")
        XCTAssertEqual(release, AgentConnectPolicy(mayWriteAgentSettings: true, mayConnectAutomatically: true, mayRepairAtLaunch: true))
        // A Dev app installed in ~/Applications may connect on a press, never by itself.
        let devInstalled = AgentConnectPolicy.evaluate(isDev: true, isTestProcess: false, bundlePath: "/Users/a/Applications/Aere Browser Dev.app")
        XCTAssertEqual(devInstalled, AgentConnectPolicy(mayWriteAgentSettings: true, mayConnectAutomatically: false, mayRepairAtLaunch: false))
        // A play-test or build-folder copy, Dev or Release, writes nothing at all.
        for (dev, path) in [(true, "/private/tmp/aere-playtest-dd/Build/Products/Debug/Aere Browser Dev.app"),
                            (false, "/Users/a/Developer/DerivedData/aere-browser/Build/Products/Release/Aere Browser.app"),
                            (false, "/private/var/folders/x/AppTranslocation/y/d/Aere Browser.app")] {
            XCTAssertEqual(AgentConnectPolicy.evaluate(isDev: dev, isTestProcess: false, bundlePath: path),
                           AgentConnectPolicy(mayWriteAgentSettings: false, mayConnectAutomatically: false, mayRepairAtLaunch: false), path)
        }
        // The test host writes into an isolated home only, and never repairs the real one.
        let test = AgentConnectPolicy.evaluate(isDev: true, isTestProcess: true, bundlePath: "/private/tmp/dd/Aere Browser Dev.app")
        XCTAssertTrue(test.mayWriteAgentSettings)
        XCTAssertFalse(test.mayRepairAtLaunch)
    }

    func testRepairTemporaryCopyNeverConnectsAutomaticallyOrOnAPress() async throws {
        let home = try repairTempHome()
        try repairWrite(home, ".codex/config.toml", "model = \"x\"\n")
        let before = repairRead(home, ".codex/config.toml")
        let connector = AgentConnector(home: home, helperPath: Self.repairGoneHelper, environment: .none)
        AgentConnectPolicy.overrideForTests = AgentConnectPolicy.evaluate(isDev: true, isTestProcess: false,
                                                                         bundlePath: "/private/tmp/aere-playtest-dd/Aere Browser Dev.app")
        let saved = AgentConnectFlow.autoConnect
        defer { AgentConnectFlow.autoConnect = saved }
        AgentConnectFlow.autoConnect = true
        XCTAssertFalse(AgentConnectFlow.connectsAutomatically)
        do {
            _ = try await AgentConnectFlow.connect(.codex, using: connector)
            XCTFail("a temporary copy connected an agent")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .unsupported)
            // Settings shows the sentence, not "The operation couldn't be completed".
            XCTAssertTrue(AgentConnectFlow.describe(error).hasPrefix("This copy of Aere runs from a temporary folder"))
        }
        XCTAssertEqual(repairRead(home, ".codex/config.toml"), before)
        XCTAssertNil(repairRead(home, ".agents/skills/aere/aere"))
        // A Dev app in ~/Applications still connects on a press, but not by itself.
        AgentConnectPolicy.overrideForTests = AgentConnectPolicy.evaluate(isDev: true, isTestProcess: false,
                                                                         bundlePath: "/Users/a/Applications/Aere Browser Dev.app")
        XCTAssertFalse(AgentConnectFlow.connectsAutomatically)
    }

    /// Defence in depth: the connector a real launch makes refuses a helper in a temporary place, whoever calls it.
    func testRepairConnectorRefusesATemporaryHelper() async throws {
        let home = try repairTempHome()
        try repairWrite(home, ".codex/config.toml", "model = \"x\"\n")
        let connector = AgentConnector(home: home, helperPath: Self.repairGoneHelper, environment: .none)
        connector.refusesTemporaryHelper = true
        let preview = try await connector.preview(.codex)
        do {
            try await connector.apply(preview)
            XCTFail("wrote a temporary helper into Codex's settings")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .unsupported)
        }
        do {
            _ = try await connector.installSkill(for: .codex)
            XCTFail("wrote a skill wrapper for a temporary helper")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .unsupported)
        }
        XCTAssertEqual(repairRead(home, ".codex/config.toml"), "model = \"x\"\n")
        XCTAssertNil(repairRead(home, ".agents/skills/aere/aere"))
    }

    /// (Review) A helper on a drive that isn't mounted right now is left alone; a disk image's root is recognised.
    func testRepairVolumesAreHandled() {
        XCTAssertEqual(AgentConnectPlacement.volumeRoot("/Volumes/Aere Browser/Aere Browser.app"), "/Volumes/Aere Browser")
        XCTAssertNil(AgentConnectPlacement.volumeRoot("/Applications/Aere Browser.app"))
        let unmounted = "/Volumes/no-such-drive-\(UUID().uuidString)/Aere Browser.app/Contents/Helpers/aere"
        XCTAssertFalse(AgentConnectPlacement.isTemporary(unmounted))
        XCTAssertFalse(AgentConnectPlacement.isStaleHelper(unmounted, fileExists: { _ in false }))
    }

    /// (Review) The launch repair writes without a press, so it needs the Release policy, Agents on and the person's
    /// "Connect agents automatically".
    func testRepairAtLaunchFollowsPolicyAgentsAndAutoConnect() {
        let savedAuto = AgentConnectFlow.autoConnect
        let savedAgents = AereSettings.shared.agentsEnabled
        defer {
            AgentConnectFlow.autoConnect = savedAuto
            AereSettings.shared.setAgentsEnabled(savedAgents)
            AgentConnectPolicy.overrideForTests = nil
        }
        let release = AgentConnectPolicy.evaluate(isDev: false, isTestProcess: false, bundlePath: "/Applications/Aere Browser.app")
        AgentConnectPolicy.overrideForTests = release
        AereSettings.shared.setAgentsEnabled(true)
        AgentConnectFlow.autoConnect = true
        XCTAssertTrue(AgentConnectRepair.mayRunAtLaunch)
        AgentConnectFlow.autoConnect = false
        XCTAssertFalse(AgentConnectRepair.mayRunAtLaunch)
        AgentConnectFlow.autoConnect = true
        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertFalse(AgentConnectRepair.mayRunAtLaunch)
        AereSettings.shared.setAgentsEnabled(true)
        for policy in [AgentConnectPolicy.evaluate(isDev: true, isTestProcess: false, bundlePath: "/Users/a/Applications/Aere Browser Dev.app"),
                       AgentConnectPolicy.evaluate(isDev: true, isTestProcess: true, bundlePath: "/private/tmp/dd/Aere Browser Dev.app")] {
            AgentConnectPolicy.overrideForTests = policy
            XCTAssertFalse(AgentConnectRepair.mayRunAtLaunch)
        }
    }

    /// (Review) A repair stops writing as soon as it's told to (Agents turned off mid-way).
    func testRepairStopsWhenToldTo() async throws {
        let home = try repairTempHome()
        let codex = "[mcp_servers.aere]\ncommand = \"\(Self.repairGoneHelper)\"\nargs = [\"mcp\"]\n"
        try repairWrite(home, ".codex/config.toml", codex)
        let connector = AgentConnector(home: home, helperPath: Self.repairReleaseHelper, environment: .none)
        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == Self.repairReleaseHelper },
                                                      shouldContinue: { false })
        XCTAssertEqual(outcome, AgentConnectRepair.Outcome())
        XCTAssertEqual(repairRead(home, ".codex/config.toml"), codex)
    }

    /// (Coordinator, PR 102 play-test) Starting a project chat in a /tmp Dev copy rewrote the projects skill in the real
    /// home. With no home given, a temporary copy (and the test host) writes nothing; a given home is still written.
    func testRepairProjectSkillIsNeverWrittenToTheRealHomeByATemporaryCopy() throws {
        let home = try repairTempHome()
        let savedOverride = ProjectSkill.homeOverride
        defer { ProjectSkill.homeOverride = savedOverride }
        ProjectSkill.homeOverride = nil
        AgentConnectPolicy.overrideForTests = AgentConnectPolicy.evaluate(isDev: true, isTestProcess: false,
                                                                         bundlePath: "/private/tmp/aere-playtest-dd/Aere Browser Dev.app")
        XCTAssertFalse(ProjectSkill.mayWriteRealHome)
        XCTAssertNil(ProjectSkill.install(for: .codex))
        // The same call with a home (tests, a fixture) still writes there.
        XCTAssertNotNil(ProjectSkill.install(for: .codex, home: home))
        AgentConnectPolicy.overrideForTests = AgentConnectPolicy.evaluate(isDev: true, isTestProcess: false,
                                                                         bundlePath: "/Users/a/Applications/Aere Browser Dev.app")
        XCTAssertTrue(ProjectSkill.mayWriteRealHome)
        AgentConnectPolicy.overrideForTests = nil
        XCTAssertFalse(ProjectSkill.mayWriteRealHome, "the test host never writes the real home")
    }

    // MARK: Finding stale entries

    func testRepairFindsOnlyAereEntriesOnAGoneOrTemporaryCopy() throws {
        let home = try repairTempHome()
        // Codex: a deleted play-test build. Antigravity: another installed copy (left alone). Claude Code: the person's
        // own `aere` command (not Aere's helper, left alone).
        try repairWrite(home, ".codex/config.toml", "[mcp_servers.aere]\ncommand = \"\(Self.repairGoneHelper)\"\nargs = [\"mcp\"]\n")
        try repairWrite(home, ".gemini/config/mcp_config.json",
                        "{\"mcpServers\":{\"aere\":{\"command\":\"\(Self.repairDevInstalled)\",\"args\":[\"mcp\"]}}}")
        try repairWrite(home, ".claude.json", "{\"mcpServers\":{\"aere\":{\"command\":\"/usr/local/bin/aere\",\"args\":[\"mcp\"]}}}")
        try repairWrite(home, ".claude/skills/aere/aere", repairWrapper(Self.repairGoneHelper))
        try repairWrite(home, ".gemini/skills/aere/aere", repairWrapper(Self.repairDevInstalled))
        let exists: (String) -> Bool = { $0 == Self.repairDevInstalled || $0 == Self.repairReleaseHelper }
        let stale = AgentConnectRepair.stale(home: home, helper: Self.repairReleaseHelper, fileExists: exists)
        XCTAssertEqual(stale.entries, [.codex])
        XCTAssertEqual(stale.skills, [.claudeCode])
        // This app's own helper is never stale, even when it sits in a temporary place (the test host).
        XCTAssertTrue(AgentConnectRepair.stale(home: home, helper: Self.repairGoneHelper, fileExists: exists).entries.isEmpty)
        // An empty home has nothing to repair.
        XCTAssertTrue(AgentConnectRepair.stale(home: try repairTempHome(), helper: Self.repairReleaseHelper).isEmpty)
    }

    /// (Lean agent tools, step 3) A skill an older Aere wrote, word for word, is written again in today's words; one
    /// the person edited, or today's own, is left alone.
    func testRepairFindsSkillTextsAnOlderAereWrote() throws {
        // A home with a space: today's text quotes the path, so the plain-path wording counts as an older one.
        let home = try repairTempHome().appendingPathComponent("some one", isDirectory: true)
        let live: (String) -> Bool = { $0 == Self.repairReleaseHelper }
        let older = AgentConnectSkill.text(commandPath: "/Users/a/.claude/skills/aere/aere")
        try repairWrite(home, ".claude/skills/aere/aere", repairWrapper(Self.repairReleaseHelper))
        try repairWrite(home, ".claude/skills/aere/SKILL.md", older)
        try repairWrite(home, ".gemini/skills/aere/aere", repairWrapper(Self.repairReleaseHelper))
        try repairWrite(home, ".gemini/skills/aere/SKILL.md", older + "\nMy own note.\n")
        let current = AgentConnectSkill.text(commandPath: home.appendingPathComponent(".agents/skills/aere/aere").path)
        try repairWrite(home, ".agents/skills/aere/aere", repairWrapper(Self.repairReleaseHelper))
        try repairWrite(home, ".agents/skills/aere/SKILL.md", current)
        let stale = AgentConnectRepair.stale(home: home, helper: Self.repairReleaseHelper, fileExists: live)
        XCTAssertEqual(stale.skills, [.claudeCode])
        XCTAssertEqual(stale.entries, [])
    }

    // MARK: Repairing

    func testRepairPointsEveryStaleAgentBackAtThisApp() async throws {
        let home = try repairTempHome()
        let codex = "# my settings\nmodel = \"gpt-5\"\n\n[mcp_servers.aere]\ncommand = \"\(Self.repairGoneHelper)\"\nargs = [\"mcp\"]\n"
            + "env = { AERE_CLIENT_TOKEN = \"aere_old\" }\n\n[mcp_servers.other]\ncommand = \"other\"\n"
        try repairWrite(home, ".codex/config.toml", codex)
        try repairWrite(home, ".gemini/config/mcp_config.json",
                        "{\n  \"mcpServers\": {\n    \"keep\": { \"command\": \"k\" },\n    \"aere\": { \"command\": \"\(Self.repairGoneHelper)\", \"args\": [\"mcp\"] }\n  }\n}\n")
        try repairWrite(home, ".claude.json", "{\"mcpServers\":{\"aere\":{\"type\":\"stdio\",\"command\":\"\(Self.repairGoneHelper)\",\"args\":[\"mcp\"]}}}\n")
        for folder in [".claude/skills/aere", ".agents/skills/aere", ".gemini/skills/aere"] {
            try repairWrite(home, folder + "/aere", repairWrapper(Self.repairGoneHelper))
            try repairWrite(home, folder + "/SKILL.md", "old skill\n")
        }
        let connector = AgentConnector(home: home, helperPath: Self.repairReleaseHelper, environment: try repairFakeClaude(in: home))
        let exists: (String) -> Bool = { $0 == Self.repairReleaseHelper }

        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: exists)
        XCTAssertEqual(outcome.problems, [])
        XCTAssertEqual(Set(outcome.repaired), [.claudeCode, .codex, .antigravity])

        // Every entry now runs this app's helper with a key Aere knows; everything else in the files is kept.
        let statuses = await connector.targets()
        for target in [AgentConnectTarget.claudeCode, .codex, .antigravity] {
            XCTAssertEqual(AgentConnectRepair.entryCommand(target, home: home), Self.repairReleaseHelper, "\(target)")
            XCTAssertEqual(statuses.first { $0.target == target }?.isConnected, true, "\(target)")
        }
        let newCodex = repairRead(home, ".codex/config.toml") ?? ""
        XCTAssertTrue(newCodex.hasPrefix("# my settings\nmodel = \"gpt-5\"\n"))
        XCTAssertTrue(newCodex.contains("[mcp_servers.other]\ncommand = \"other\"\n"))
        XCTAssertFalse(newCodex.contains("aere_old"))
        XCTAssertTrue(repairRead(home, ".gemini/config/mcp_config.json")?.contains("\"keep\": { \"command\": \"k\" }") == true)
        for folder in [".claude/skills/aere", ".agents/skills/aere", ".gemini/skills/aere"] {
            XCTAssertEqual(AgentConnectRepair.wrapperCommand(home.appendingPathComponent(folder)), Self.repairReleaseHelper, folder)
        }

        // A second launch finds nothing left to do and writes nothing.
        let codexAfter = repairRead(home, ".codex/config.toml")
        let keys = Set(AgentClientTokens.shared.entries.map(\.clientID))
        XCTAssertTrue(AgentConnectRepair.stale(home: home, helper: Self.repairReleaseHelper, keys: keys, fileExists: exists).isEmpty)
        let again = await AgentConnectRepair.repair(using: connector, fileExists: exists)
        XCTAssertEqual(again, AgentConnectRepair.Outcome())
        XCTAssertEqual(repairRead(home, ".codex/config.toml"), codexAfter)
    }

    /// (Nightly 2026-12-15, SEC-B4) The key of the entry a repair replaces stops working, and the `.aere-backup` copy no
    /// longer holds it (the rest of the backup is kept).
    func testRepairRevokesTheReplacedKeyAndScrubsTheBackup() async throws {
        let home = try repairTempHome()
        let old = AgentClientTokens.newToken()
        let codex = "model = \"x\"\n[mcp_servers.aere]\ncommand = \"\(Self.repairGoneHelper)\"\nargs = [\"mcp\"]\n"
            + "env = { AERE_CLIENT_TOKEN = \"\(old)\" }\n"
        try repairWrite(home, ".codex/config.toml", codex)
        AgentClientTokens.shared.register(token: old, name: "Codex", target: AgentConnectTarget.codex.rawValue, via: "mcp")
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: old))
        let connector = AgentConnector(home: home, helperPath: Self.repairReleaseHelper, environment: .none)

        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == Self.repairReleaseHelper })
        XCTAssertEqual(outcome.problems, [])
        XCTAssertTrue(outcome.repaired.contains(.codex))
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: old), "The replaced key no longer works")
        let now = try XCTUnwrap(repairRead(home, ".codex/config.toml"))
        let newKey = try XCTUnwrap(AgentConnectTOML.entry(in: AgentConnectTOML.Document(now))?.token.flatMap(AgentKeyFile.key(from:)))
        XCTAssertNotEqual(newKey, old)
        XCTAssertNotNil(AgentClientTokens.shared.entry(forToken: newKey), "The new key is registered")
        let backup = try XCTUnwrap(repairRead(home, ".codex/config.toml.aere-backup"), "The first change keeps a backup")
        XCTAssertFalse(backup.contains(old), "The old key isn't left in the backup")
        XCTAssertTrue(backup.contains(AgentConnector.replacedKeyPlaceholder))
        XCTAssertTrue(backup.contains(Self.repairGoneHelper), "The rest of the backup is kept")

        // Connecting again later: the backup (already taken) holds no key that works, and the key just replaced goes too.
        let again = try await connector.preview(.codex)
        XCTAssertTrue(again.isAlreadyConnected)
        try repairWrite(home, ".codex/config.toml", codex.replacingOccurrences(of: old, with: newKey))
        try await connector.apply(try await connector.preview(.codex))
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: newKey))
    }

    /// A skill wrapper left on a gone copy is replaced on its own when the agent's entry is fine.
    func testRepairReplacesAStaleSkillWrapperAlone() async throws {
        let home = try repairTempHome()
        try repairWrite(home, ".codex/config.toml", "model = \"x\"\n")
        let connector = AgentConnector(home: home, helperPath: Self.repairReleaseHelper, environment: .none)
        _ = try await connector.apply(try await connector.preview(.codex))
        try repairWrite(home, ".agents/skills/aere/aere", repairWrapper(Self.repairGoneHelper))
        let configBefore = repairRead(home, ".codex/config.toml")
        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == Self.repairReleaseHelper })
        XCTAssertEqual(outcome, AgentConnectRepair.Outcome(repaired: [], skills: [.codex], problems: []))
        XCTAssertEqual(AgentConnectRepair.wrapperCommand(home.appendingPathComponent(".agents/skills/aere")), Self.repairReleaseHelper)
        XCTAssertEqual(repairRead(home, ".codex/config.toml"), configBefore)
    }

    /// Entries that run another installed copy, or a person's own command, are never touched.
    func testRepairLeavesOtherCopiesAndOwnCommandsAlone() async throws {
        let home = try repairTempHome()
        let codex = "[mcp_servers.aere]\ncommand = \"\(Self.repairDevInstalled)\"\nargs = [\"mcp\"]\n"
        let antigravity = "{\"mcpServers\":{\"aere\":{\"command\":\"/opt/homebrew/bin/aere\",\"args\":[\"mcp\"]}}}"
        try repairWrite(home, ".codex/config.toml", codex)
        try repairWrite(home, ".gemini/config/mcp_config.json", antigravity)
        let connector = AgentConnector(home: home, helperPath: Self.repairReleaseHelper, environment: .none)
        let outcome = await AgentConnectRepair.repair(using: connector, fileExists: { $0 == Self.repairDevInstalled })
        XCTAssertEqual(outcome, AgentConnectRepair.Outcome())
        XCTAssertEqual(repairRead(home, ".codex/config.toml"), codex)
        XCTAssertEqual(repairRead(home, ".gemini/config/mcp_config.json"), antigravity)
    }
}
