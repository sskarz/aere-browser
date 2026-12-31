//
//  ProjectKit.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22, Sanskar's pick "Build all three") A project's own tools: MCP servers the person added to one
//  project, which only that project's chats load. A chat of another project, or of none, never hears of them, so they cost
//  it nothing.
//
//    - Kept in `<storage folder>/Project Kits/<project>/tools.json` (only the person's account may read it): what each
//      tool is called, what it runs or where it is, and the NAMES of its keys. The keys themselves are in the Keychain
//      (`ProjectToolKeyStore`); the file, logs and accessibility values never hold one.
//    - The person adds, changes and removes tools (the Context tab, `ProjectToolCard`). An agent can ask for one: `ProjectChanges`.
//    - An agent is given `aere project-tool <id>` for each tool that is on, with its chat's key (`ProjectToolStarter`):
//      Aere's helper starts the tool, so nothing the agent saves about its MCP servers holds a tool's key.
//    - Chats read the list when their agent starts. A change reaches an open chat the next time its agent does.
//

import AereAgentKit
import Foundation

/// One MCP server of a project.
nonisolated struct ProjectTool: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// What the person typed: a command line, or an http(s) address.
    var target: String
    /// The environment variables (a command) or headers (an address) whose values are in the Keychain, in the order typed.
    var keyNames: [String] = []
    var isOn = true
    /// How many tools it had when last checked; nil: never checked, or the last check failed.
    var toolCount: Int?
    /// Why it couldn't start the last time Aere tried it, in a sentence (nil: it could, or wasn't tried).
    var problem: String?
    /// The next start that gets as far as the program or the address shows that `problem` is over (its key was missing, say).
    /// Not for what only Check can see: a program that starts and then gives up.
    var startsClearProblem: Bool?
    /// (Agents set up their project) The names of its keys, which are gone: it was undone, Aere started again, and it was put back. The
    /// person types them again (Edit…), and then it is on.
    var missingKeys: [String]?
    /// (Part 3) The agents it was moved here from, to move it back; nil: it was made here.
    var origin: Origin?
    /// (Project sign-in) It wants the person to sign in, or they did; nil: it never asked.
    var signIn: SignIn?
    /// (Project marketplace) The plugin it came with (`ProjectPlugin.id`), what that one calls it, and how it starts. Such a tool is
    /// turned on, changed and removed with its plugin.
    var plugin: Part?

    struct SignIn: Codable, Equatable, Sendable {
        /// The person's sign-in is in the Keychain (`ProjectToolSignIn`).
        var isDone = false
        /// It wants one, or another that allows more.
        var isWanted = true
        /// What it said about it (`ProjectToolSignInChallenge`).
        var metadata: String?
        var scope: String?
        /// The person is signed in, and it needs them to allow more. (Else a wish while they are signed in is over as soon as it works.)
        var wantsMore: Bool?
    }

    struct Part: Codable, Equatable, Sendable {
        var id: String
        var server: String
        var recipe: ProjectToolRecipe
    }

    struct Origin: Codable, Equatable, Sendable {
        /// What it is called in their settings.
        var name: String
        var agents: [AgentPaneAgentKind]
    }

    var isWeb: Bool { plugin?.recipe.isWeb ?? AgentToolsDraft(name: "", commandOrURL: target, scope: .project).isURL }

    /// What agents know the server by: "discord_3f9a". Part of its id is in it, so two tools called the same, or the
    /// person's own global server of that name, are never taken for each other (Codex merges the settings of servers with one
    /// name), and it stays the same when nothing but the case or the marks of the name change.
    var serverName: String {
        "\(Self.slug(name))_\(id.uuidString.lowercased().prefix(4))"
    }

    /// 1 to 20 letters, digits and dashes. Never one that reads as Aere's own server ("aere",
    /// "aere_5bf1d3d7"): what that one may do without a card must not pass to a tool with its name.
    static func slug(_ name: String) -> String {
        let out = dashed(name, limit: 20)
        if out.isEmpty { return "tool" }
        return out.hasPrefix("aere") ? "my-" + out : out
    }

    /// `name` in lower-case letters, digits and dashes, `limit` of them at most; "" when it has none.
    static func dashed(_ name: String, limit: Int) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        var out = ""
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) { out.unicodeScalars.append(scalar) }
            else if !out.isEmpty, !out.hasSuffix("-") { out += "-" }
        }
        out = String(out.prefix(limit))
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// What to start, with its keys filled in. Nil: what was typed can't be read as a command or an address. `places`: where the
    /// files of the plugin it came with are.
    func launch(keys: [String: String], searchPath: String?, places: ProjectToolRecipe.Places? = nil) -> ProjectToolLaunch? {
        let keys = keys.filter { keyNames.contains($0.key) }
        if let plugin { return plugin.recipe.launch(keys: keys, places: places, searchPath: searchPath) }
        if isWeb {
            guard let url = URL(string: target), ProjectToolLaunch.isWebAddress(url) else { return nil }
            return .web(url: url, headers: keys)
        }
        guard let words = ProjectToolDraft.words(target), let command = words.first else { return nil }
        return .program(command: command, arguments: Array(words.dropFirst()), environment: keys, searchPath: searchPath)
    }
}

/// A tool as the person types it in the card.
nonisolated struct ProjectToolDraft: Equatable, Sendable {
    struct Key: Equatable, Sendable {
        var name: String
        /// Nil: keep the one that is saved.
        var value: String?
    }

    var name: String
    var target: String
    var keys: [Key] = []

    static let maxTools = 20
    static let maxKeys = 6

    var trimmedName: String { Workspace.cleanedName(name) }
    var trimmedTarget: String { target.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isWeb: Bool { AgentToolsDraft(name: "", commandOrURL: target, scope: .project).isURL }
    /// The rows with anything in them.
    var filledKeys: [Key] {
        keys.map { Key(name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines),
                       value: $0.value?.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.name.isEmpty || !($0.value ?? "").isEmpty }
    }

    /// The command's words as a shell would split them, with "~/" at the start of one read as the home folder.
    static func words(_ line: String) -> [String]? {
        let words = AgentToolsDraft.split(line.trimmingCharacters(in: .whitespacesAndNewlines)).map { word in
            word == "~" ? NSHomeDirectory() : word.hasPrefix("~/") ? NSHomeDirectory() + word.dropFirst(1) : word
        }
        return words.first.map { !$0.isEmpty } == true ? words : nil
    }

    /// What is wrong with it, in one sentence (nil: it can be checked and added). `others`: the project's other tools.
    /// `savedKeys`: the names whose values are saved already.
    func problem(others: [ProjectTool], savedKeys: Set<String> = []) -> String? {
        if trimmedName.isEmpty { return "Give it a name." }
        if trimmedName.count > 40 { return "Use a shorter name (40 letters or fewer)." }
        if others.contains(where: { $0.name.localizedCaseInsensitiveCompare(trimmedName) == .orderedSame }) {
            return "This project already has a tool called \(trimmedName)."
        }
        if others.count(where: { $0.plugin == nil }) >= Self.maxTools { return "A project can have \(Self.maxTools) tools of its own." }
        if trimmedTarget.isEmpty { return "Type the command it runs, or its web address." }
        if trimmedTarget.count > 4000 || trimmedTarget.contains(where: \.isNewline) { return "Type the command on one line." }
        if isWeb {
            guard let url = URL(string: trimmedTarget), ProjectToolLaunch.isWebAddress(url) else { return "That isn't a web address." }
            if !ProjectToolLaunch.mayReach(url) { return "Use an address that starts with https." }
        } else {
            guard let command = Self.words(trimmedTarget)?.first else { return "Type the command it runs, or its web address." }
            if command.contains("/"), !command.hasPrefix("/") { return "Type the program's whole path, starting with / or ~/." }
        }
        return keysProblem(savedKeys: savedKeys)
    }

    private func keysProblem(savedKeys: Set<String>) -> String? {
        let keys = filledKeys
        if keys.count > Self.maxKeys { return "A tool can have \(Self.maxKeys) keys." }
        let pattern = isWeb ? "^[A-Za-z0-9-]+$" : "^[A-Za-z_][A-Za-z0-9_]*$"
        // What decides which program runs, or what is loaded into it, isn't a key.
        let kept: Set<String> = isWeb ? ["host", "content-length", "content-type", "accept", "connection", "transfer-encoding",
                                         "mcp-session-id", "mcp-protocol-version"] : ["path", "home"]
        var seen: Set<String> = []
        for key in keys {
            if key.name.isEmpty { return isWeb ? "Type the header each key goes in, like Authorization." : "Type each key's name, like DISCORD_TOKEN." }
            guard key.name.range(of: pattern, options: .regularExpression) != nil, key.name.count <= 100 else {
                return isWeb ? "“\(key.name)” can't be a header's name. Use letters, numbers and dashes."
                    : "“\(key.name)” can't be a key's name. Use letters, numbers and underscores."
            }
            let lower = key.name.lowercased()
            if kept.contains(lower) || lower.hasPrefix("dyld_") || lower.hasPrefix("aere_") { return "“\(key.name)” can't be set here." }
            guard seen.insert(lower).inserted else { return "\(key.name) is there twice." }
            guard let value = key.value else {
                if savedKeys.contains(key.name) { continue }
                return "Paste the key for \(key.name)."
            }
            if value.isEmpty { return "Paste the key for \(key.name)." }
            if value.count > 8000 || value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                return "The key for \(key.name) has a line break or another hidden character in it. Paste it again."
            }
        }
        return nil
    }
}

/// The tools of every project, on disk.
@MainActor
enum ProjectKit {
    /// (Tests) Where the projects' folders go instead of the app's storage folder.
    static var folderOverride: URL? { didSet { loaded = [:] } }
    /// (Tests may put their own here.)
    static var keys: any ProjectToolKeyStore = makeKeyStore()

    private static var loaded: [UUID: [ProjectTool]] = [:]

    private struct File: Codable { var tools: [ProjectTool] }

    private static func makeKeyStore() -> any ProjectToolKeyStore {
        AgentCredentials.isRealApp ? KeychainProjectToolKeyStore(servicePrefix: AereBuildIdentity.current.projectToolKeychainServicePrefix)
            : InMemoryProjectToolKeyStore()
    }

    static func folder(for project: UUID) -> URL {
        (folderOverride ?? AereLaunchOptions.current.isolatedStorageRoot.appendingPathComponent("Project Kits", isDirectory: true))
            .appendingPathComponent(project.uuidString, isDirectory: true)
    }

    private static func file(for project: UUID) -> URL { folder(for: project).appendingPathComponent("tools.json") }

    static func tools(in project: UUID) -> [ProjectTool] {
        if let tools = loaded[project] { return tools }
        let tools = (try? Data(contentsOf: file(for: project))).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.tools ?? []
        loaded[project] = tools
        return tools
    }

    /// The tools of every project read so far (a chat of a project reads its project's).
    static var known: [ProjectTool] { loaded.values.flatMap { $0 } }

    static func tool(_ id: UUID, in project: UUID) -> ProjectTool? { tools(in: project).first { $0.id == id } }

    /// Test hook: when set, called before writing `tools.json`; returning true simulates a write failure.
    static var shouldFailWriteForTests: (() -> Bool)?

    /// Writes the list; false (and nothing changed) when it couldn't be.
    @discardableResult
    private static func write(_ tools: [ProjectTool], in project: UUID) -> Bool {
        if shouldFailWriteForTests?() == true { return false }
        let folder = folder(for: project)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let url = file(for: project)
            try encoder.encode(File(tools: tools)).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            return false
        }
        loaded[project] = tools
        ProjectSpaces.changed()
        return true
    }

    static let saveFailure = "Aere couldn't save this. Check that your disk isn't full, then try again."
    static let keyFailure = "Aere couldn't save the key in your Keychain. Unlock it, then try again."

    /// Adds the tool (or replaces the one with its id, in its place) and its keys. Why it couldn't, in a sentence, or nil.
    static func save(_ tool: ProjectTool, keys newKeys: [String: String], in project: UUID) async -> String? {
        let old = self.tool(tool.id, in: project)
        let kept = await keys.keys(of: tool.id, project: project)
        // Before anything changes: keys that can't be read now must not be lost to a save.
        if kept == nil, tool.keyNames.contains(where: { newKeys[$0] == nil }) { return keyFailure }
        let merged = (kept ?? [:]).merging(newKeys) { _, new in new }.filter { tool.keyNames.contains($0.key) }
        if !merged.isEmpty || !(kept ?? [:]).isEmpty {
            guard await keys.save(merged, of: tool.id, project: project) else { return keyFailure }
        }
        // (The project may be gone, or the list changed, since the Keychain was asked.)
        var tools = self.tools(in: project)
        var tool = tool
        // (With a key of its own that says who asks, there is nothing to sign in to.)
        let hasOwn = tool.keyNames.contains { $0.lowercased() == "authorization" }
        if hasOwn { tool.signIn = nil }
        if let index = tools.firstIndex(where: { $0.id == tool.id }) {
            // (The person may have signed in since it was read.)
            let now = tools[index]
            if !hasOwn, now.signIn?.isDone == true, tool.signIn?.isDone != true, now.target == tool.target, now.plugin == tool.plugin { tool.signIn = now.signIn }
            tools[index] = tool
        } else if old == nil, AereProjects.project(project) != nil {
            tools.append(tool)
        } else {
            await keys.remove(tool: tool.id, project: project)
            return "This project's tools changed while you were typing. Try again."
        }
        guard write(tools, in: project) else {
            // The list still names the old keys.
            if old == nil { await keys.remove(tool: tool.id, project: project) } else if let kept { await keys.save(kept, of: tool.id, project: project) }
            return saveFailure
        }
        // Another address: the sign-in was for the old one.
        if let old, old.signIn != nil, old.target != tool.target || tool.signIn == nil { await ProjectToolSignIn.forget(tool.id, in: project) }
        return nil
    }

    /// (Project marketplace) The tools of plugin `plugin` are these from now on, in place of the ones it had. False when that
    /// couldn't be saved.
    static func setTools(_ tools: [ProjectTool], ofPlugin plugin: String, in project: UUID) -> Bool {
        write(self.tools(in: project).filter { $0.plugin?.id != plugin } + tools, in: project)
    }

    static func setOn(_ isOn: Bool, _ id: UUID, in project: UUID) { edit(id, in: project) { $0.isOn = isOn } }

    static func setOrigin(_ origin: ProjectTool.Origin, of id: UUID, in project: UUID) { edit(id, in: project) { $0.origin = origin } }

    /// What a check, or a chat that started it, found.
    static func note(count: Int?, problem: String?, startsClearIt: Bool = false, of id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            tool.problem = problem
            tool.startsClearProblem = problem != nil && startsClearIt ? true : nil
            if problem == nil { tool.missingKeys = nil }
            if problem == nil, let count { tool.toolCount = count }
        }
    }

    /// What a check found.
    static func note(_ found: ProjectToolStarter.Checked, of id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            // (It started without the sign-in it couldn't start without before.)
            guard found.problem == nil, let signIn = tool.signIn else { return }
            if !signIn.isDone, tool.problem != nil {
                tool.signIn = nil
            } else if signIn.isDone, signIn.wantsMore != true {
                tool.signIn?.isWanted = false
            }
        }
        note(count: found.tools.count, problem: found.problem, of: id, in: project)
        if let signIn = found.signIn { noteSignIn(signIn, of: id, in: project) }
    }

    /// The tool wants a sign-in, or one that allows more.
    static func noteSignIn(_ wanted: ProjectToolSignInChallenge, of id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            guard tool.isWeb else { return }
            tool.signIn = .init(isDone: tool.signIn?.isDone ?? false, isWanted: true, metadata: wanted.metadata ?? tool.signIn?.metadata,
                                scope: wanted.scope ?? tool.signIn?.scope, wantsMore: wanted.wantsMore ? true : nil)
        }
    }

    static func noteSignedIn(_ id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            tool.signIn = .init(isDone: true, isWanted: false, metadata: tool.signIn?.metadata, scope: tool.signIn?.scope)
            tool.problem = nil
            tool.startsClearProblem = nil
        }
    }

    static func noteSignedOut(_ id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            guard tool.signIn != nil else { return }
            tool.signIn?.isDone = false
            tool.signIn?.isWanted = true
            tool.signIn?.wantsMore = nil
        }
    }

    /// Its sign-in was renewed, so it works.
    static func noteRenewed(_ id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            if tool.signIn?.isDone == true, tool.signIn?.wantsMore != true { tool.signIn?.isWanted = false }
        }
    }

    /// Sign Out couldn't be done: it is as it was.
    static func noteStillSignedIn(_ signIn: ProjectTool.SignIn?, of id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            if tool.signIn?.isDone == false { tool.signIn = signIn }
        }
    }

    /// It can't be signed in to: `why` says what to do instead. (One that the person is signed in to stays so.)
    static func noteNoSignIn(_ why: String, of id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            guard tool.signIn?.isDone != true else { return }
            tool.signIn = nil
            tool.problem = why
            tool.startsClearProblem = true
        }
    }

    /// A chat's agent is starting it.
    static func noteStart(of id: UUID, in project: UUID) {
        edit(id, in: project) { tool in
            guard tool.startsClearProblem == true, tool.signIn?.isWanted != true else { return }
            tool.problem = nil
            tool.startsClearProblem = nil
        }
    }

    private static func edit(_ id: UUID, in project: UUID, _ change: (inout ProjectTool) -> Void) {
        var tools = tools(in: project)
        guard let index = tools.firstIndex(where: { $0.id == id }) else { return }
        let before = tools[index]
        change(&tools[index])
        if tools[index] != before { write(tools, in: project) }
    }

    /// A tool that was taken out, for Undo.
    struct Removed: Sendable {
        let tool: ProjectTool
        let index: Int
    }

    /// Takes the tool out of the list at once (its keys: `takeKeys`).
    static func remove(_ id: UUID, in project: UUID) -> Removed? {
        var tools = tools(in: project)
        guard let index = tools.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = Removed(tool: tools.remove(at: index), index: index)
        return write(tools, in: project) ? removed : nil
    }

    static func putBack(_ removed: Removed, in project: UUID) -> Bool {
        var tools = tools(in: project)
        guard AereProjects.project(project) != nil, !tools.contains(where: { $0.id == removed.tool.id }) else { return false }
        tools.insert(removed.tool, at: min(removed.index, tools.count))
        return write(tools, in: project)
    }

    /// A removed tool's keys leave the Keychain at once, so none is left behind if Aere quits before Undo is over; Undo has
    /// them only in memory, to save again (`giveBackKeys`).
    /// Keys that can't be read now (a locked Keychain) stay there: Undo has them again, and they go with the project.
    static func takeKeys(of id: UUID, in project: UUID) async -> TakenKeys {
        guard let taken = await keys.keys(of: id, project: project), let signIn = await ProjectToolSignIn.take(id, in: project) else { return .init() }
        await keys.remove(tool: id, project: project)
        return .init(keys: taken, signIn: signIn)
    }

    struct TakenKeys: Equatable, Sendable {
        var keys: [String: String] = [:]
        var signIn: [String: String] = [:]
    }

    /// Saves removed keys and sign-in back to the Keychain. Returns any entries that could not be restored
    /// (empty means everything was saved cleanly).
    @discardableResult
    static func giveBackKeys(_ taken: TakenKeys, of id: UUID, in project: UUID) async -> TakenKeys {
        guard tool(id, in: project) != nil else { return taken }
        var unrestored = TakenKeys()
        if !taken.keys.isEmpty, !(await keys.save(taken.keys, of: id, project: project)) {
            unrestored.keys = taken.keys
        }
        if !taken.signIn.isEmpty {
            if await keys.save(taken.signIn, of: id, project: project, part: .signIn) {
                // (A chat that started in between found none.)
                if tool(id, in: project)?.signIn?.isDone == false { noteSignedIn(id, in: project) }
            } else {
                unrestored.signIn = taken.signIn
            }
        }
        return unrestored
    }

    /// The project was deleted: its tools, their keys and its skills go with it.
    static func forget(_ project: UUID) {
        tools(in: project).forEach { ProjectToolSignIn.cancel($0.id) }
        loaded[project] = []
        ProjectSkills.forgetCopies(of: project)
        ProjectPlugins.forget(project)
        // The folder's name says it is deleted until the Keychain is done: Aere may quit first (`finishForgetting`).
        let folder = folder(for: project), gone = folder.appendingPathExtension(deletedExtension)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let isMarked = (try? FileManager.default.moveItem(at: folder, to: gone)) != nil
        erase(isMarked ? gone : folder, of: project)
    }

    private static let deletedExtension = "deleted"

    @discardableResult
    private static func erase(_ folder: URL, of project: UUID) -> Task<Void, Never> {
        let keys = keys
        return Task.detached(priority: .utility) {
            await keys.removeAll(project: project)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// At launch: projects deleted just before Aere quit.
    static func finishForgetting() async {
        let root = folder(for: UUID()).deletingLastPathComponent()
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where folder.pathExtension == deletedExtension {
            guard let project = UUID(uuidString: folder.deletingPathExtension().lastPathComponent) else { continue }
            await erase(folder, of: project).value
        }
    }

    static func resetForTests() {
        folderOverride = nil
        loaded = [:]
        shouldFailWriteForTests = nil
        keys = makeKeyStore()
        ProjectToolStarter.resetForTests()
        ProjectToolSignIn.resetForTests()
        ProjectSkills.resetForTests()
        ProjectPlugins.resetForTests()
        ProjectChanges.resetForTests()
        ProjectMarketplace.shared.resetForTests()
    }
}
