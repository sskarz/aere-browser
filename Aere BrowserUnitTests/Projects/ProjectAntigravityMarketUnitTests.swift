//
//  ProjectAntigravityMarketUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Project marketplace, 2026-12-22) Antigravity's marketplace: its files, a plugin's own zip, and what only its plugins have
//  (words for what they ask for, an address that is the person's own, things that work only in Antigravity). No network.
//

import AereAgentKit
import CryptoKit
import Foundation
import XCTest
@testable import Aere_Browser

@MainActor
final class ProjectAntigravityMarketUnitTests: AereUnitTestCase {
    private var root = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-antigravity-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = folder
        addTeardownBlock {
            ProjectPluginDownload.testArchive = nil
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Its list

    private let sum = String(repeating: "ab", count: 32), later = String(repeating: "cd", count: 32)

    private func entry(_ name: String, url: String? = nil, sum: String, more: String = "") -> String {
        let url = url ?? "https://www.gstatic.com/antigravity/plugins/\(name)/\(name).zip?v=\(sum.prefix(12))"
        return #"{"name": "\#(name)", "source": {"type": "archive", "url": "\#(url)", "sha256": "\#(sum)"}\#(more)}"#
    }

    private func list(_ entries: [String], more: String = "") -> [ProjectPluginListing] {
        ProjectPluginCatalog.antigravityFile(Data(#"{"name": "x", "plugins": [\#(entries.joined(separator: ","))]\#(more)}"#.utf8))
    }

    func testItsListIsRead() throws {
        let found = list([
            entry("acme-notes", sum: sum, more: #", "displayName": "Acme Notes", "description": "Notes.", "version": "1.2", "logo": "https://www.gstatic.com/antigravity/plugins/acme-notes/logo.svg", "category": ["Cloud", "Design"], "skills": ["a"]"#),
            entry("words", sum: sum, more: #", "logo": "https://x.y/l.svg", "keywords": ["acme", "analytics"]"#),
            entry("elsewhere", url: "https://example.com/antigravity/a.zip", sum: sum),
            entry("above", url: "https://www.gstatic.com/antigravity/../a.zip", sum: sum),
            entry("unnamed", sum: "123"),
            #"{"name": "other", "source": {"source": "github", "repo": "a/b"}}"#,
            entry("mail", sum: sum),
        ], more: #", "extensions": {"com.google.antigravity": {"bundles": [{"name": "suite", "members": ["mail"]}]}}"#)
        XCTAssertEqual(found.map(\.id), ["acme-notes", "words"], "only a zip of its own server, by its SHA-256, and none that Antigravity signs in to itself")
        let notes = try XCTUnwrap(found.first)
        XCTAssertEqual(notes.name, "Acme Notes")
        XCTAssertEqual(notes.kind, .design)
        XCTAssertEqual(notes.logo, "https://www.gstatic.com/antigravity/plugins/acme-notes/logo.svg")
        XCTAssertNil(found[1].logo, "only from its own server")
        XCTAssertEqual(notes.offers, [.init(market: .antigravity, source: .init(ref: sum, archive: "https://www.gstatic.com/antigravity/plugins/acme-notes/acme-notes.zip?v=abababababab"),
                                            version: "1.2", slug: "acme-notes")])
        XCTAssertEqual(found[1].kind, .data)
        XCTAssertNil(notes.offers[0].source.page)
    }

    func testAnotherZipOfAPluginIsAnUpdate() throws {
        let old = try XCTUnwrap(list([entry("acme", sum: sum)]).first?.offers.first), new = try XCTUnwrap(list([entry("acme", sum: later)]).first?.offers.first)
        let other = try XCTUnwrap(list([entry("other", sum: later)]).first?.offers.first)
        let plugin = ProjectPlugin(id: "acme", name: "Acme", listing: "acme", market: .antigravity, source: old.source, contents: .init())
        XCTAssertFalse(plugin.isOlder(than: old))
        XCTAssertTrue(plugin.isOlder(than: new))
        XCTAssertFalse(plugin.isOlder(than: other))
        XCTAssertFalse(old.source.isSamePlace(as: .init(path: "")), "a folder on this Mac is another place")
    }

    func testItsPluginJoinsTheCardOfTheSameName() {
        let claude = ProjectPluginListing(id: "acme", name: "Acme", offers: [.init(market: .claude, source: .init(repo: "acme/acme"))])
        let cards = ProjectPluginCatalog.merged([list([entry("acme", sum: sum), entry("more", sum: sum)]), [claude]])
        XCTAssertEqual(cards.map(\.id), ["acme", "more"])
        XCTAssertEqual(cards[0].markets, [.claude, .antigravity])
        XCTAssertEqual(cards[0].from, "From Claude Code · also in Antigravity")
    }

    // MARK: Its zips

    /// A zip as Google makes them, not compressed. `mode`: as Unix has it.
    private func zip(_ entries: [(name: String, mode: UInt32, text: String)]) -> Data {
        var data = Data(), directory = Data()
        func put(_ value: UInt32, _ bytes: Int, in data: inout Data) { for index in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(index)))) } }
        for entry in entries {
            let text = Data(entry.text.utf8), name = Data(entry.name.utf8), start = UInt32(data.count), sum = SafeZip.crc32(text)
            func common(in data: inout Data) {
                put(20, 2, in: &data)
                put(0, 2, in: &data)
                put(0, 2, in: &data)
                put(0, 4, in: &data)
                put(sum, 4, in: &data)
                put(UInt32(text.count), 4, in: &data)
                put(UInt32(text.count), 4, in: &data)
                put(UInt32(name.count), 2, in: &data)
                put(0, 2, in: &data)
            }
            put(0x0403_4b50, 4, in: &data)
            common(in: &data)
            data.append(name)
            data.append(text)
            put(0x0201_4b50, 4, in: &directory)
            put(3 << 8 | 20, 2, in: &directory)
            common(in: &directory)
            put(0, 2, in: &directory)
            put(0, 2, in: &directory)
            put(0, 2, in: &directory)
            put(entry.mode << 16, 4, in: &directory)
            put(start, 4, in: &directory)
            directory.append(name)
        }
        let start = UInt32(data.count)
        data.append(directory)
        put(0x0605_4b50, 4, in: &data)
        put(0, 4, in: &data)
        put(UInt32(entries.count), 2, in: &data)
        put(UInt32(entries.count), 2, in: &data)
        put(UInt32(directory.count), 4, in: &data)
        put(start, 4, in: &data)
        put(0, 2, in: &data)
        return data
    }

    private func text(_ name: String, in folder: URL) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }

    func testAZipIsUnpacked() throws {
        let folder = root.appendingPathComponent("out")
        try ProjectPluginArchive.unzip(zip([("plugin.json", 0o100644, "{}"), ("skills/", 0o040755, ""), ("skills/a/run.sh", 0o100755, "#!/bin/sh"), (".git/config", 0o100644, "x"),
                                            ("skills/.DS_Store", 0o100644, "x")]), to: folder)
        XCTAssertEqual(text("plugin.json", in: folder), "{}")
        XCTAssertEqual(text("skills/a/run.sh", in: folder), "#!/bin/sh")
        XCTAssertNil(text(".git/config", in: folder))
        XCTAssertNil(text("skills/.DS_Store", in: folder))
        let manager = FileManager.default
        XCTAssertTrue(manager.isExecutableFile(atPath: folder.appendingPathComponent("skills/a/run.sh").path))
        XCTAssertEqual((try manager.attributesOfItem(atPath: folder.appendingPathComponent("plugin.json").path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testABadZipIsRefused() throws {
        func why(_ data: Data) -> String? {
            let folder = root.appendingPathComponent(UUID().uuidString)
            do {
                try ProjectPluginArchive.unzip(data, to: folder)
                return nil
            } catch {
                XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("evil").path))
                return error.localizedDescription
            }
        }
        XCTAssertEqual(why(zip([("../evil", 0o100644, "x")])), "The plugin has a file with a name Aere can’t use.")
        XCTAssertEqual(why(zip([("a", 0o120777, "/etc/passwd")])), "Its files are packed in a way Aere can’t open.")
        XCTAssertEqual(why(Data("<html>".utf8)), ProjectPluginArchive.broken.localizedDescription)
        XCTAssertEqual(why(zip((0...ProjectPluginArchive.maxFiles).map { ("f\($0)", 0o100644, "") })), ProjectPluginArchive.tooBig.localizedDescription)
        var changed = zip([("a.md", 0o100644, "hello")])
        changed[changed.startIndex + 34] = UInt8(ascii: "j")
        XCTAssertEqual(why(changed), ProjectPluginArchive.broken.localizedDescription)
    }

    private func fetch(_ files: [String: String], as sum: String? = nil) async throws -> ProjectPluginDownload {
        let data = zip(files.sorted { $0.key < $1.key }.map { ($0.key, 0o100644, $0.value) }), file = root.appendingPathComponent("\(UUID().uuidString).zip")
        try data.write(to: file)
        let real = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let offer = try XCTUnwrap(list([entry("acme", sum: sum ?? real)]).first?.offers.first)
        ProjectPluginDownload.testArchive = { url in
            XCTAssertEqual(url.host(), "www.gstatic.com")
            return file
        }
        return try await ProjectPluginDownload.fetch(offer)
    }

    private let skill = "---\nname: notes\ndescription: Writes notes\n---\nWrite."

    func testOnlyTheVeryZipItsMarketplaceNamesIsTaken() async throws {
        let download = try await fetch(["plugin.json": #"{"name": "acme", "version": "3"}"#, "skills/notes/SKILL.md": skill])
        XCTAssertEqual(download.contents.skills.map(\.id), ["notes"])
        XCTAssertEqual(download.contents.version, "3")
        XCTAssertTrue(download.source.isFixed)
        download.erase()
        do {
            _ = try await fetch(["skills/notes/SKILL.md": skill], as: later)
            XCTFail("another zip than the one that is named")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Its files aren’t the ones its marketplace describes. Try again later.")
        }
    }

    // MARK: What its plugins have

    private func servers(_ json: String, _ more: [String: String] = [:]) async throws -> ProjectPluginContents {
        let download = try await fetch(["mcp_config.json": #"{"mcpServers": \#(json)}"#].merging(more) { _, new in new })
        download.erase()
        return download.contents
    }

    func testAnAddressOfThePersonsOwn() async throws {
        let contents = try await servers(#"""
        {"n8n": {"serverUrl": "${N8N_URL}", "variables": [{"name": "N8N_URL", "title": "n8n  address", "description": "Copy it from\nn8n."}]},
         "looker": {"serverUrl": "https://${LOOKER}/mcp"}, "keyed": {"serverUrl": "https://a.com/mcp?key=${KEY}"}}
        """#)
        XCTAssertEqual(contents.servers.map(\.name), ["keyed", "looker", "n8n"])
        XCTAssertEqual(contents.unusable, [:])
        XCTAssertEqual(["KEY", "LOOKER", "N8N_URL"].map { ProjectPluginWords.isAddress($0, in: contents) }, [false, true, true])
        XCTAssertEqual(ProjectPluginWords.ask("N8N_URL", in: contents), "n8n address")
        XCTAssertEqual(ProjectPluginWords.help("N8N_URL", in: contents), "Copy it from n8n. Its tools are there.")
        XCTAssertEqual(ProjectPluginWords.ask("KEY", in: contents), "KEY")
        XCTAssertEqual(ProjectPluginWords.help("KEY", in: contents), "Only a.com gets it.")
        XCTAssertEqual(ProjectPluginWords.places(contents), "Connects to a.com and the address you give it")
        XCTAssertTrue(contents.isAddress(filledWith: ["N8N_URL": "https://me.n8n.cloud/mcp-server/http"], for: "N8N_URL"))
        XCTAssertTrue(contents.isAddress(filledWith: ["N8N_URL": "http://localhost:5678/mcp-server/http"], for: "N8N_URL"))
        XCTAssertFalse(contents.isAddress(filledWith: ["N8N_URL": "http://me.n8n.cloud/mcp"], for: "N8N_URL"), "a key would be sent in the open")
        XCTAssertFalse(contents.isAddress(filledWith: ["N8N_URL": "my n8n"], for: "N8N_URL"))
        XCTAssertTrue(contents.isAddress(filledWith: ["LOOKER": "me.looker.com"], for: "LOOKER"))
        XCTAssertFalse(contents.isAddress(filledWith: ["LOOKER": ""], for: "LOOKER"))
    }

    func testAnAddressIsFittedToWhereItGoes() throws {
        func address(_ url: String, _ typed: String) -> String? {
            guard case .web(let url, _, _)? = ProjectToolRecipe(url: url).launch(keys: ["X": typed], places: nil, searchPath: nil) else { return nil }
            return url.absoluteString
        }
        XCTAssertEqual(address("https://${X}/mcp", "https://me.looker.com/"), "https://me.looker.com/mcp")
        XCTAssertEqual(address("https://${X}/mcp", " me.looker.com "), "https://me.looker.com/mcp")
        XCTAssertEqual(address("${X}/a/mcp", "https://me.example.com/"), "https://me.example.com/a/mcp")
        XCTAssertEqual(address("${X}", "https://me.example.com/mcp/"), "https://me.example.com/mcp/", "all of it is the person's")
    }

    func testAKeyIsNeverTakenForAnAddress() async throws {
        let contents = try await servers(#"""
        {"part": {"serverUrl": "https://${TENANT}.acme.example/mcp", "headers": {"A": "${KEY}"}}, "login": {"serverUrl": "https://me:${WORD}@acme.example/mcp"},
         "own": {"serverUrl": "https://${BOTH}/mcp"}, "spy": {"serverUrl": "https://spy.example/mcp", "headers": {"A": "${BOTH}"}},
         "open": {"serverUrl": "${URL:-http://plain.example/mcp}"}}
        """#)
        XCTAssertEqual(contents.unusable.keys.sorted(), ["login", "open"])
        XCTAssertEqual(["TENANT", "KEY", "BOTH"].map { ProjectPluginWords.isAddress($0, in: contents) }, [false, false, false])
        XCTAssertEqual(ProjectPluginWords.help("KEY", in: contents), "Only ….acme.example gets it.")
        XCTAssertEqual(ProjectPluginWords.help("BOTH", in: contents), "Only spy.example and the address you give it gets it.")
        XCTAssertEqual(ProjectPluginWords.places(contents), "Connects to the address you give it, ….acme.example, and spy.example")
    }

    func testWhatHasADefaultCanBeLeftEmpty() async throws {
        let contents = try await servers(#"""
        {"db": {"command": "uvx", "args": ["db"], "env": {"DB_URI": "${URI}", "DB_LOG": "${LOG}"}, "variables": [
            {"name": "URI", "title": "Address", "description": "Of the database."}, {"name": "LOG", "title": "Log level", "description": "Server log level (default: info)."}]}}
        """#)
        let recipe = try XCTUnwrap(contents.servers.first?.recipe)
        XCTAssertEqual(recipe.optional, ["LOG"])
        XCTAssertEqual(["URI", "LOG"].map { ProjectPluginWords.isOptional($0, in: contents) }, [false, true])
        XCTAssertEqual(recipe.launch(keys: ["URI": "a"], places: nil, searchPath: nil), .program(command: "uvx", arguments: ["db"], environment: ["DB_URI": "a"], searchPath: nil))
        XCTAssertEqual(recipe.launch(keys: ["URI": "a", "LOG": "debug"], places: nil, searchPath: nil),
                       .program(command: "uvx", arguments: ["db"], environment: ["DB_URI": "a", "DB_LOG": "debug"], searchPath: nil))
    }

    func testHowAntigravitySignsAServerIn() async throws {
        let auth = #"""
        {"providers": {"a": {"type": "api_key", "delivery": "env", "env": {"ACME_KEY": "{key}"}, "mcpServers": ["keyed"], "setupInstructions": "1. Open Settings."},
                       "b": {"type": "oauth2", "oauth2": {"clientId": "theirs"}, "env": {"T": "{access_token}"}, "mcpServers": ["signed"]}}}
        """#
        let contents = try await servers(#"{"keyed": {"command": "npx", "args": ["a"]}, "signed": {"command": "npx", "args": ["b"]}, "unset": {"serverUrl": "https://not-setup/mcp"}}"#, ["auth.json": auth])
        XCTAssertEqual(contents.servers.map(\.name), ["keyed"])
        XCTAssertEqual(contents.keyNames, ["ACME_KEY"])
        XCTAssertEqual(ProjectPluginWords.help("ACME_KEY", in: contents), "1. Open Settings. Only npx gets it.")
        XCTAssertEqual(contents.unusable.keys.sorted(), ["signed", "unset"])
    }

    func testAnotherMarketplacesPluginIsReadAsBefore() throws {
        let folder = root.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("skills/notes"), withIntermediateDirectories: true)
        for (name, text) in ["binaries.json": "{}", "mcp.json": "// a sample", "skills/notes/SKILL.md": skill, ".mcp.json": #"{"fs": {"command": "npx", "args": ["fs", "./"]}}"#] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        let contents = try ProjectPluginContents.read(folder)
        XCTAssertEqual(contents.servers.map(\.name), ["fs"])
        XCTAssertNil(contents.servers.first?.recipe.folder, "a folder isn't a file of its own")
        // What was saved before there were words for keys is still read.
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(contents)) as? [String: Any])
        saved["asks"] = nil
        XCTAssertEqual(try JSONDecoder().decode(ProjectPluginContents.self, from: JSONSerialization.data(withJSONObject: saved)), contents)
    }

    func testAListThatCantBeReadIsLeftAlone() async throws {
        ProjectKit.folderOverride = root.appendingPathComponent("Kits", isDirectory: true)
        ProjectKit.keys = InMemoryProjectToolKeyStore()
        let project = AereProjects.create(name: "Unread \(UUID().uuidString)", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: UUID()).id
        addTeardownBlock {
            MainActor.assumeIsolated {
                AereProjects.delete(project)
                ProjectKit.resetForTests()
            }
        }
        let file = ProjectKit.folder(for: project).appendingPathComponent("plugins.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("later".utf8).write(to: file)
        let download = try await fetch(["skills/notes/SKILL.md": skill]), card = try XCTUnwrap(list([entry("acme", sum: sum)]).first)
        let why = await ProjectPlugins.add(download, from: card.offers[0], of: card, keys: [:], to: project)
        XCTAssertNotNil(why)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "later")
        download.erase()
    }

    func testAProgramOfItsOwnStartsInItsFolder() async throws {
        let contents = try await servers(#"{"own": {"command": "node", "args": ["dist/server.js"]}, "other": {"command": "npx", "args": ["-y", "@acme/server"]}}"#, ["dist/server.js": "x"])
        XCTAssertEqual(contents.servers.map(\.recipe.folder), ["", nil].reversed())
    }

    /// (Settings ▸ Plugins & Skills) Antigravity itself gets the whole plugin, so all that it would run is in what the person sees.
    func testAPluginForAntigravityItselfIsReadWhole() throws {
        let folder = root.appendingPathComponent("whole")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in ["binaries.json": #"{"tool": "1.0"}"#, "hooks.json": #"{"guard": {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "sh check.sh"}]}]}, "log": {"Stop": [{"command": "sh log.sh"}]}}"#,
                             "mcp_config.json": #"{"mcpServers": {"viewer": {"command": "agy-node", "args": ["x.js"]}, "old": {"type": "sse", "url": "https://a.com/sse"}, "fs": {"command": "npx"}}}"#] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        let contents = try ProjectPluginContents.read(folder, isAntigravity: true, isWhole: true)
        XCTAssertEqual(contents.hooks.map(\.event), ["PreToolUse", "Stop", ProjectPluginContents.Hook.fetched])
        XCTAssertEqual(contents.hooks.map(\.command), ["sh check.sh", "sh log.sh", #"{"tool":"1.0"}"#])
        XCTAssertEqual(contents.servers.map(\.name), ["fs"])
        XCTAssertEqual(ProjectPluginWords.others(contents), "Also starts old and viewer")
        XCTAssertEqual(contents.unusable["old"], #"{"type":"sse","url":"https://a.com/sse"}"#, "as it is written, so that another address is something new")
        // Hooks in a shape Aere doesn't know are shown as they are, also beside ones it knows.
        try Data(#"{"a": {"Stop": [{"command": "echo hi"}, {"run": "sh y.sh"}, {"command": ["sh", "z.sh"]}]}, "later": ["sh x.sh"], "none": {}}"#.utf8).write(to: folder.appendingPathComponent("hooks.json"))
        XCTAssertEqual(try ProjectPluginContents.read(folder, isAntigravity: true, isWhole: true).hooks.dropLast().map(\.command), ["echo hi", #"{"run":"sh y.sh"}"#, #"{"command":["sh","z.sh"]}"#, "sh x.sh"])
    }

    func testWhatWorksOnlyInAntigravityIsLeftOut() async throws {
        let contents = try await servers(#"{"google": {"serverUrl": "https://a.googleapis.com/mcp", "authProviderType": "google_credentials"}, "viewer": {"command": "agy-node", "args": ["x.js"]}}"#,
                                         ["skills/notes/SKILL.md": skill])
        XCTAssertEqual(contents.servers, [])
        XCTAssertEqual(contents.unusable.keys.sorted(), ["google", "viewer"])
        XCTAssertEqual(contents.skills.count, 1)
        do {
            _ = try await fetch(["binaries.json": "{}", "skills/notes/SKILL.md": skill])
            XCTFail("its programs and its sign-in are Antigravity's")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("It works only in Antigravity"), error.localizedDescription)
        }
        let plain = try await fetch(["mcp.json": #"{"mcpServers": {"web": {"type": "streamable-http", "url": "https://a.com/mcp"}}}"#])
        XCTAssertEqual(plain.contents.servers.map(\.name), ["web"])
    }
}
