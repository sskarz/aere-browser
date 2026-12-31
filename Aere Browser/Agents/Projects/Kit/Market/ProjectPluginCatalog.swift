//
//  ProjectPluginCatalog.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) The agents' own marketplaces as one list. Aere has no list of its own: every plugin here
//  is one that Claude Code, Codex or Antigravity offers, or that a marketplace the person added does.
//
//  This file reads what each of them says (`ProjectPluginCatalog`, no network and no programs) and puts it together: a
//  plugin that several offer is one card, with where each of them has its files (`Offer`). `ProjectMarketplace` fetches it.
//

import Foundation

/// Where a plugin is offered.
nonisolated struct ProjectMarket: RawRepresentable, Codable, Hashable, Sendable {
    var rawValue: String

    static let claude = ProjectMarket(rawValue: "claude")
    static let codex = ProjectMarket(rawValue: "codex")
    static let antigravity = ProjectMarket(rawValue: "antigravity")
    /// Claude Code's second, much longer list, which anyone can be on.
    static let directory = ProjectMarket(rawValue: "directory")
    /// One the person added to Aere, on GitHub ("owner/name").
    static func repo(_ name: String) -> ProjectMarket { ProjectMarket(rawValue: "github:" + name) }
    /// One the person added to an agent.
    static func own(_ agent: String, _ name: String) -> ProjectMarket { ProjectMarket(rawValue: "\(agent):\(name)") }

    var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .directory: "Claude Code’s wider directory"
        default: rawValue.split(separator: ":", maxSplits: 1).last.map(String.init) ?? rawValue
        }
    }

    /// The agent it belongs to; nil: one the person added to Aere.
    var agent: String? {
        if self == .directory { return ProjectMarket.claude.rawValue }
        let agent = rawValue.split(separator: ":", maxSplits: 1).first.map(String.init)
        return agent == "github" ? nil : agent
    }

    /// Whose files are taken when several offer the same plugin.
    var order: Int {
        switch self {
        case .claude: 0
        case .codex: 1
        case .antigravity: 2
        case .directory: 4
        default: 3
        }
    }
}

/// Where a plugin's files are.
nonisolated struct ProjectPluginSource: Codable, Hashable, Sendable {
    /// "owner/name" on GitHub; nil: a zip of its own (`archive`), or a folder on this Mac (in a marketplace the
    /// person added to Codex).
    var repo: String?
    /// A commit, or a branch or tag; nil: the newest. Of a zip: its SHA-256.
    var ref: String?
    /// The plugin's folder in the repository ("": all of it), or on this Mac.
    var path = ""
    /// The address of the plugin's zip in Antigravity's marketplace, with its version at the end ("…/notion.zip?v=0143…").
    var archive: String?

    /// A commit's whole name, or a zip's SHA-256: what is there never changes.
    var isFixed: Bool { ref?.range(of: archive == nil ? "^[0-9a-f]{40}$" : "^[0-9a-f]{64}$", options: .regularExpression) != nil }

    /// Whether it is the same plugin's, in whichever version.
    func isSamePlace(as other: ProjectPluginSource) -> Bool {
        func place(_ archive: String?) -> Substring? { archive?.prefix { $0 != "?" } }
        let mine = onTheWeb, its = other.onTheWeb
        return mine.repo?.lowercased() == its.repo?.lowercased() && place(archive) == place(other.archive)
            && mine.path.split(separator: "/").filter { $0 != "." } == its.path.split(separator: "/").filter { $0 != "." }
    }

    /// In OpenAI's repository, with no commit named.
    var isNewestOfOpenAI: Bool { repo == ProjectPluginCatalog.codexRepo && ref == nil }

    /// One added from Codex's copy of OpenAI's marketplace on this Mac (until 2026-12-27) is the one in OpenAI's repository.
    private var onTheWeb: ProjectPluginSource {
        guard repo == nil, archive == nil, let copy = path.range(of: "/.tmp/plugins/plugins/") else { return self }
        return .init(repo: ProjectPluginCatalog.codexRepo, path: "plugins/" + path[copy.upperBound...])
    }

    /// "owner/name" from the ways a marketplace writes a GitHub address; nil for anything else.
    static func repo(_ address: String) -> String? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["git+", "https://", "http://", "ssh://", "git@", "www."] where text.lowercased().hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.lowercased().hasPrefix("github.com") {
            text.removeFirst("github.com".count)
            guard let mark = text.first, mark == "/" || mark == ":" else { return nil }
            text.removeFirst()
        } else if address.contains(":") || address.contains("@") {
            return nil
        }
        while text.hasSuffix("/") { text.removeLast() }
        if text.lowercased().hasSuffix(".git") { text.removeLast(4) }
        guard text.range(of: "^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$", options: .regularExpression) != nil, !text.hasSuffix("/.."), !text.hasSuffix("/.") else { return nil }
        return text
    }

    /// The page a person can look at it on.
    var page: URL? {
        guard let repo else { return nil }
        let path = path.split(separator: "/").joined(separator: "/")
        var parts = URLComponents(string: "https://github.com")
        parts?.path = "/\(repo)" + (path.isEmpty && ref == nil ? "" : "/tree/\(ref ?? "HEAD")\(path.isEmpty ? "" : "/" + path)")
        return parts?.url
    }
}

/// One card of the marketplace.
nonisolated struct ProjectPluginListing: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case work = "Work", design = "Design", data = "Data", coding = "Coding", writing = "Writing"
    }

    struct Offer: Codable, Hashable, Sendable {
        var market: ProjectMarket
        var source: ProjectPluginSource
        var version: String?
        /// What the marketplace says is in it, as a plugin's own manifest would, for one whose files have none.
        var manifest: String?
        /// Its name in that marketplace, letter for letter: what the marketplace's own agent installs it by.
        var slug: String?
    }

    var id: String
    var name: String
    var summary = ""
    var maker: String?
    var kind: Kind?
    var homepage: URL?
    /// How often Claude Code says it was installed.
    var installs = 0
    /// Its marketplace's picture of it: a file on this Mac (Codex's), or an address on Antigravity's server (`ProjectPluginIcons`).
    var logo: String?
    /// The preferred one first.
    var offers: [Offer]
    /// What the other marketplaces say it does, where that isn't `summary`, by the marketplace.
    var words: [String: String]?

    var markets: [ProjectMarket] { offers.map(\.market) }

    /// "From Claude Code · also in Codex": the first is the one Aere adds.
    var from: String {
        let names = markets.filter { $0 != .directory || $0 == markets.first || !markets.contains(.claude) }.map(\.name)
        guard let first = names.first, names.count > 1 else { return "From \(names.first ?? "")" }
        return "From \(first) · also in \(names.dropFirst().joined(separator: ", "))"
    }

    /// The same plugin with `offer` as the one it is from, for the card that adds that one.
    func showing(_ offer: Offer) -> ProjectPluginListing {
        var listing = self
        listing.offers = [offer] + offers.filter { $0.market != offer.market }
        return listing
    }
}

nonisolated enum ProjectPluginCatalog {
    /// Claude Code's own marketplace.
    static let claudeRepo = "anthropics/claude-plugins-official"

    // MARK: What each of them says

    /// Antigravity's two marketplace files: Google's own plugins, and its partners'.
    static let antigravityFiles = ["plugins", "plugins-partners"].map { antigravityHome + $0 + "/marketplace.json" }
    private static let antigravityHome = "https://www.gstatic.com/antigravity/"

    /// One of Antigravity's marketplace files. Each plugin in it is a zip on the same server, named with its SHA-256. The ones
    /// it bundles (Gmail, Google Docs…) share a sign-in and programs that only Antigravity has: they are left out.
    static func antigravityFile(_ data: Data) -> [ProjectPluginListing] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let more = (object["extensions"] as? [String: Any])?["com.google.antigravity"] as? [String: Any]
        let bundled = Set((more?["bundles"] as? [[String: Any]] ?? []).flatMap { $0["members"] as? [String] ?? [] })
        return (object["plugins"] as? [[String: Any]] ?? []).compactMap { plugin in
            guard !bundled.contains(plugin["name"] as? String ?? "") else { return nil }
            var plugin = plugin
            // (Few say what kind they are; most have words for it.)
            let kinds = [plugin["category"], plugin["keywords"]].flatMap { $0 as? [String] ?? words($0).map { [$0] } ?? [] }
            plugin["category"] = kinds.first { kind($0) != nil }
            guard let place = plugin["source"] as? [String: Any], place["type"] as? String == "archive", let address = words(place["url"]),
                  address.hasPrefix(antigravityHome), !address.contains("/..") else { return nil }
            let source = ProjectPluginSource(ref: words(place["sha256"])?.lowercased(), archive: address)
            guard source.isFixed else { return nil }
            var found = listing(plugin, market: .antigravity, at: source)
            // (Each has a manifest of its own: what is said here is for people.)
            found?.offers[0].manifest = nil
            found?.logo = words(plugin["logo"]).flatMap { ProjectPluginIcons.isWeb($0) ? $0 : nil }
            return found
        }
    }

    /// Logos from Antigravity's bundled plugins (Gmail, Google Docs, etc.) that are excluded from installable
    /// marketplace listings because they share Antigravity's own sign-in/runtime, keyed by normalized name.
    /// Canonical slug keys take precedence over display-name aliases. Validated strictly with `ProjectPluginIcons.isWeb`.
    static func antigravityBundledLogos(_ data: Data) -> [String: String] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        let more = (object["extensions"] as? [String: Any])?["com.google.antigravity"] as? [String: Any]
        let bundled = Set((more?["bundles"] as? [[String: Any]] ?? []).flatMap { $0["members"] as? [String] ?? [] })
        guard !bundled.isEmpty else { return [:] }
        let entries = (object["plugins"] as? [[String: Any]] ?? []).compactMap { plugin -> (slug: String, displayName: String?, logo: String)? in
            guard let name = plugin["name"] as? String, bundled.contains(name),
                  let logo = words(plugin["logo"]), ProjectPluginIcons.isWeb(logo) else { return nil }
            return (name, words(plugin["displayName"]), logo)
        }
        var logos: [String: String] = [:]
        // First pass: canonical slugs always win.
        for entry in entries {
            let slugKey = ProjectPluginIcons.normalizedName(entry.slug)
            if !slugKey.isEmpty, logos[slugKey] == nil { logos[slugKey] = entry.logo }
        }
        // Second pass: display-name aliases only fill unoccupied keys.
        for entry in entries {
            guard let displayName = entry.displayName else { continue }
            let displayKey = ProjectPluginIcons.normalizedName(displayName)
            if !displayKey.isEmpty, logos[displayKey] == nil { logos[displayKey] = entry.logo }
        }
        return logos
    }

    /// Parses an Antigravity marketplace file into installable listings plus bundled-entry logos.
    /// Returns `nil` only for invalid JSON or payloads missing a `plugins` array — a valid catalog containing
    /// only bundled plugins succeeds with an empty `list` and its harvested `bundledLogos`.
    static func antigravityReading(_ data: Data) -> ProjectMarketplace.Reading? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["plugins"] is [[String: Any]] else { return nil }
        return .init(list: antigravityFile(data), bundledLogos: antigravityBundledLogos(data))
    }

    /// A marketplace file, as Claude Code and Codex write them (`.claude-plugin/marketplace.json`,
    /// `.agents/plugins/marketplace.json`), of the repository `repo`. `ref`: the commit, branch or tag of it that the file is from.
    static func file(_ data: Data, market: ProjectMarket, repo: String, ref: String? = nil) -> [ProjectPluginListing] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let base = (object["metadata"] as? [String: Any])?["pluginRoot"] as? String
        return (object["plugins"] as? [[String: Any]] ?? []).compactMap { plugin in
            // (Codex's word for one that nobody can add now.)
            guard (plugin["policy"] as? [String: Any])?["installation"] as? String != "NOT_AVAILABLE" else { return nil }
            return listing(plugin, market: market, repo: repo, ref: ref, base: base)
        }
    }

    /// `claude plugin list --available --json`: how often each was installed, the wider directory, and marketplaces the person
    /// added to Claude Code themselves. `own`: those of them whose file was read (`claudeOwn`). That says more: which of the
    /// repository's skills are whose, and plugins that Claude Code has already, which its list leaves out. `entries`: what the
    /// files of the others say (`claudeEntries`).
    static func claudeList(_ data: Data, own: [String: [ProjectPluginListing]] = [:], entries: [String: ProjectPluginListing.Offer] = [:]) -> [ProjectPluginListing] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let listed = (object["available"] as? [[String: Any]] ?? []).compactMap { plugin -> ProjectPluginListing? in
            let market = plugin["marketplaceName"] as? String ?? ""
            guard own[market] == nil else { return nil }
            var found = switch market {
            case "claude-plugins-official": listing(plugin, market: .claude, repo: claudeRepo, base: nil)
            case "anthropic-plugin-directory": listing(plugin, market: .directory, repo: nil, base: nil)
            default: listing(plugin, market: .own("claude", market), repo: nil, base: nil)
            }
            if let slug = found?.offers[0].slug, let entry = entries["\(slug)@\(market)"] { found?.offers[0].manifest = entry.manifest }
            return found
        }
        return listed + own.sorted { $0.key < $1.key }.flatMap(\.value)
    }

    /// The marketplaces the person added to Claude Code that are repositories on GitHub, by name. `data`: `claude plugin
    /// marketplace list --json`. `file`: what is at a path; the files are read from the copies Claude Code keeps and installs from.
    static func claudeOwn(_ data: Data, file read: (String) -> Data? = { copy($0) }) -> [String: [ProjectPluginListing]] {
        var own: [String: [ProjectPluginListing]] = [:]
        for market in (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? [] {
            guard ["github", "git"].contains(market["source"] as? String ?? ""), let name = words(market["name"]),
                  !["claude-plugins-official", "anthropic-plugin-directory"].contains(name),
                  let repo = (words(market["repo"]) ?? words(market["url"])).flatMap(ProjectPluginSource.repo),
                  let copy = words(market["installLocation"]), let data = read(copy + "/.claude-plugin/marketplace.json") else { continue }
            let list = file(data, market: .own("claude", name), repo: repo, ref: words(market["ref"]))
            if !list.isEmpty { own[name] = list }
        }
        return own
    }

    /// What the marketplaces Claude Code knows say is in each of their plugins, by what Claude Code installs it by
    /// ("docs@my-market"): of all of them, wherever they are from. `data`, `file`: as for `claudeOwn`.
    static func claudeEntries(_ data: Data, file read: (String) -> Data? = { copy($0) }) -> [String: ProjectPluginListing.Offer] {
        var entries: [String: ProjectPluginListing.Offer] = [:]
        for market in (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? [] {
            // (One that is only a file on the web is kept as that file.)
            guard let name = words(market["name"]), let copy = words(market["installLocation"]) ?? words(market["path"]),
                  let data = read(copy + "/.claude-plugin/marketplace.json") ?? read(copy),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            for plugin in object["plugins"] as? [[String: Any]] ?? [] {
                guard let slug = words(plugin["name"]) else { continue }
                entries["\(slug)@\(name)"] = .init(market: .own("claude", name), source: .init(), version: words(plugin["version"]), manifest: manifest(plugin), slug: slug)
            }
        }
        return entries
    }

    /// A marketplace's file on this Mac.
    static func copy(_ path: String) -> Data? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size <= 20 * 1_048_576 else { return nil }
        return try? Data(contentsOf: URL(fileURLWithPath: path))
    }

    /// OpenAI's public repository of plugins, and its marketplace file for anyone: the plugins that need no ChatGPT account.
    static let codexRepo = "openai/plugins", codexFile = ".agents/plugins/api_marketplace.json"
    static let codexHome = "https://raw.githubusercontent.com/\(codexRepo)/HEAD/"

    private static func codexManifest(_ source: ProjectPluginSource) -> String? {
        source.repo == codexRepo && source.ref == nil && !source.path.isEmpty ? source.path + "/.codex-plugin/plugin.json" : nil
    }

    /// The manifests to read for `codexPublic`, by their path in the repository.
    static func codexManifests(_ data: Data) -> [String] { file(data, market: .codex, repo: codexRepo).compactMap { codexManifest($0.offers[0].source) } }

    /// OpenAI's marketplace file, with what each plugin's manifest says of it.
    static func codexPublic(_ data: Data, manifests: [String: Data], older: [ProjectPluginListing] = []) -> [ProjectPluginListing] {
        file(data, market: .codex, repo: codexRepo).map { plugin in
            var offer = plugin.offers[0]
            guard let path = codexManifest(offer.source) else { return plugin }
            guard let manifest = manifests[path].flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] else {
                return older.first { $0.id == plugin.id && $0.offers[0].source == offer.source } ?? plugin
            }
            offer.version = words(manifest["version"])
            let look = manifest["interface"] as? [String: Any] ?? [:]
            let logo = (words(look["logo"]) ?? words(look["composerIcon"])).flatMap { try? ProjectPluginArchive.parts(offer.source.path + "/" + $0) }
                .flatMap { $0.joined(separator: "/").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }.map { codexHome + $0 }
            var made = made(plugin.id, name: words(look["displayName"]) ?? plugin.name,
                            summary: words(look["shortDescription"]) ?? words(look["longDescription"]) ?? words(manifest["description"]),
                            maker: words(look["developerName"]) ?? words((manifest["author"] as? [String: Any])?["name"]), category: words(look["category"]),
                            homepage: words(look["websiteURL"]) ?? words(manifest["homepage"]), logo: logo.flatMap { ProjectPluginIcons.isWeb($0) ? $0 : nil }, offer: offer)
            if made?.kind == nil { made?.kind = plugin.kind }
            return made ?? plugin
        }
    }

    /// The answer to Codex's `plugin/list`: the marketplaces the person added to Codex. OpenAI's own is read by `codexPublic`, and
    /// a plugin Codex keeps on its server has no files to give another agent.
    static func codexList(_ answer: [String: Any]) -> [ProjectPluginListing] {
        (answer["marketplaces"] as? [[String: Any]] ?? []).flatMap { market -> [ProjectPluginListing] in
            let name = market["name"] as? String ?? ""
            guard !name.hasPrefix("openai") else { return [] }
            let from = ProjectMarket.own("codex", name)
            return (market["plugins"] as? [[String: Any]] ?? []).compactMap { plugin in
                guard plugin["installPolicy"] as? String != "NOT_AVAILABLE", let slug = plugin["name"] as? String,
                      let place = plugin["source"] as? [String: Any] else { return nil }
                var source = ProjectPluginSource()
                switch place["type"] as? String {
                case "local":
                    guard let path = place["path"] as? String, path.hasPrefix("/") else { return nil }
                    source.path = path
                case "git":
                    guard let repo = (place["url"] as? String).flatMap(ProjectPluginSource.repo) else { return nil }
                    source = .init(repo: repo, ref: words(place["sha"]) ?? words(place["refName"]), path: place["path"] as? String ?? "")
                default:
                    return nil
                }
                let look = plugin["interface"] as? [String: Any] ?? [:]
                let logo = words(look["logo"]) ?? words(look["composerIcon"])
                return made(slug, name: words(look["displayName"]), summary: words(look["shortDescription"]) ?? words(look["longDescription"]),
                            maker: words(look["developerName"]), category: words(look["category"]), homepage: words(look["websiteUrl"]),
                            logo: logo.flatMap { ProjectPluginIcons.isFile($0) ? $0 : nil },
                            offer: .init(market: from, source: source, version: words(plugin["localVersion"]) ?? words(plugin["version"])))
            }
        }
    }

    private static func words(_ value: Any?) -> String? {
        (value as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func listing(_ plugin: [String: Any], market: ProjectMarket, repo: String?, ref: String? = nil, base: String?) -> ProjectPluginListing? {
        source(plugin["source"], repo: repo, ref: ref, base: base).flatMap { listing(plugin, market: market, at: $0) }
    }

    private static func listing(_ plugin: [String: Any], market: ProjectMarket, at source: ProjectPluginSource) -> ProjectPluginListing? {
        guard let slug = words(plugin["name"]) else { return nil }
        let maker = words((plugin["author"] as? [String: Any])?["name"]) ?? words(plugin["author"])
        var made = made(slug, name: words(plugin["displayName"]), summary: words(plugin["description"]), maker: maker,
                        category: words(plugin["category"]), homepage: words(plugin["homepage"]), logo: nil,
                        offer: .init(market: market, source: source, version: words(plugin["version"]), manifest: manifest(plugin)))
        made?.installs = (plugin["installCount"] as? NSNumber)?.intValue ?? 0
        return made
    }

    /// What a marketplace says is in a plugin, as the plugin's own manifest would; nil: nothing.
    private static func manifest(_ plugin: [String: Any]) -> String? {
        let kinds: Set<String> = ["skills", "commands", "agents", "hooks", "mcpServers", "lspServers"]
        guard plugin["strict"] as? Bool == false || plugin.keys.contains(where: kinds.contains) else { return nil }
        let parts = plugin.filter { ["name", "description", "version"].contains($0.key) || kinds.contains($0.key) }
        return (try? JSONSerialization.data(withJSONObject: parts, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func source(_ value: Any?, repo: String?, ref: String? = nil, base: String?) -> ProjectPluginSource? {
        if let path = value as? String {
            // In the marketplace's own repository.
            guard let repo else { return nil }
            // (The folder a marketplace names for its plugins is for bare names: "./plugins/x" is whole already.)
            let whole = path.hasPrefix(".") ? path : [base, path].compactMap { $0 }.joined(separator: "/")
            return (try? ProjectPluginArchive.parts(whole)).map { ProjectPluginSource(repo: repo, ref: ref, path: $0.joined(separator: "/")) }
        }
        guard let object = value as? [String: Any], !["npm", "pip", "command"].contains(object["source"] as? String ?? "") else { return nil }
        if object["source"] as? String == "local" { return source(object["path"], repo: repo, ref: ref, base: base) }
        guard let found = (words(object["repo"]) ?? words(object["url"])).flatMap(ProjectPluginSource.repo),
              let path = try? ProjectPluginArchive.parts(words(object["path"]) ?? "") else { return nil }
        return .init(repo: found, ref: words(object["sha"]) ?? words(object["ref"]), path: path.joined(separator: "/"))
    }

    private static func made(_ slug: String, name: String?, summary: String?, maker: String?, category: String?, homepage: String?, logo: String?,
                             offer: ProjectPluginListing.Offer) -> ProjectPluginListing? {
        let id = ProjectTool.dashed(slug, limit: 64)
        guard !id.isEmpty, id != "aere", !id.hasPrefix("aere-") else { return nil }
        var offer = offer
        offer.slug = offer.slug ?? slug
        let page = homepage.flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        return ProjectPluginListing(id: id, name: oneLine(name ?? title(slug), 60), summary: oneLine(summary ?? "", 600), maker: maker.map { oneLine($0, 60) },
                                    kind: category.flatMap(kind), homepage: page, logo: logo, offers: [offer])
    }

    private static func oneLine(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? line.prefix(limit - 1) + "…" : line
    }

    /// "frontend-design" as "Frontend Design".
    static func title(_ slug: String) -> String {
        slug.split { "-_ ".contains($0) }.map { word in
            ["ai", "api", "aws", "ci", "cli", "css", "db", "gcp", "ios", "lsp", "mcp", "pr", "sdk", "seo", "sql", "ui", "ux"].contains(word.lowercased())
                ? word.uppercased() : word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    /// Their categories, in five words of Aere's.
    static func kind(_ category: String) -> ProjectPluginListing.Kind? {
        let category = category.lowercased()
        func has(_ words: String...) -> Bool { words.contains { category.contains($0) } }
        if has("design", "creativ", "media") { return .design }
        if has("data", "analytic", "financ", "research", "scien") { return .data }
        if has("writ", "content", "education", "learn", "docs", "documentation") { return .writing }
        if has("develop", "deploy", "code", "coding", "test", "secur", "monitor", "migration", "engineer") { return .coding }
        if has("productiv", "communicat", "business", "sales", "market", "project", "support", "operation", "automation", "location") { return .work }
        return nil
    }

    // MARK: One list

    /// All of them as one: what the agents' own, chosen lists call the same is one card. In the wider directory, and in a
    /// marketplace a person added, anyone can call theirs "notion". So one from there joins a card only when its files are in
    /// the same repository; else it is a card of its own, with its repository in its id whatever the order of the lists.
    static func merged(_ lists: [[ProjectPluginListing]]) -> [ProjectPluginListing] {
        var order: [String] = [], cards: [String: ProjectPluginListing] = [:]
        let all = lists.flatMap { $0 }.enumerated().sorted {
            let a = $0.element.offers[0].market.order, b = $1.element.offers[0].market.order
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
        for listing in all {
            var listing = listing
            let offer = listing.offers[0], isChosen = [.claude, .codex, .antigravity].contains(offer.market), slug = listing.id
            let place = (offer.source.repo ?? offer.market.rawValue).lowercased()
            // Its name; its name and repository; and, for two that one repository calls alike, where in it.
            for (index, id) in [slug, "\(slug)@\(place)", "\(slug)@\(place)/\(offer.source.path)"].enumerated() {
                guard let card = cards[id] else {
                    if index == 0, !isChosen { continue }
                    listing.id = id
                    cards[id] = listing
                    order.append(id)
                    break
                }
                let own = card.offers.first { $0.market == offer.market }
                let isSame = if let own { own.source.isSamePlace(as: offer.source) } else {
                    index == 0 && isChosen || offer.source.repo != nil && card.offers.contains { $0.source.repo?.lowercased() == offer.source.repo?.lowercased() }
                }
                if isSame {
                    cards[id] = joined(card, listing)
                    break
                }
            }
        }
        return order.compactMap { cards[$0] }
    }

    private static func joined(_ card: ProjectPluginListing, _ other: ProjectPluginListing) -> ProjectPluginListing {
        var card = card
        let offer = other.offers[0]
        if let index = card.offers.firstIndex(where: { $0.market == offer.market }) {
            // The same marketplace read twice (its file, and what Claude Code says of it): the one that names a commit.
            if offer.source.isFixed, !card.offers[index].source.isFixed { card.offers[index].source = offer.source }
            card.offers[index].version = card.offers[index].version ?? offer.version
            card.offers[index].manifest = card.offers[index].manifest ?? offer.manifest
        } else {
            card.offers.append(offer)
            if !card.summary.isEmpty, !other.summary.isEmpty, other.summary != card.summary { card.words = (card.words ?? [:]).merging([offer.market.rawValue: other.summary]) { $1 } }
        }
        // Codex's catalog has names and words for people; the others' are often for the agent.
        if offer.market == .codex, card.name == title(card.id) { card.name = other.name }
        if card.summary.isEmpty { card.summary = other.summary }
        card.maker = card.maker ?? other.maker
        card.kind = card.kind ?? other.kind
        card.homepage = card.homepage ?? other.homepage
        card.logo = card.logo ?? other.logo
        card.installs = max(card.installs, other.installs)
        return card
    }

    // MARK: Finding one

    enum Filter: Equatable, Sendable {
        case popular
        case kind(ProjectPluginListing.Kind)
    }

    /// The cards to show, the likeliest first. Something typed looks through all of them, whatever the filter.
    static func found(_ cards: [ProjectPluginListing], typed: String, filter: Filter, market: ProjectMarket?) -> [ProjectPluginListing] {
        let cards = market.map { market in cards.filter { $0.markets.contains(market) } } ?? cards
        let words = folded(typed).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            let shown = switch filter {
            // (Thousands nobody picked or counted: they are found by typing, or by picking that marketplace.)
            case .popular: market == nil ? cards.filter { $0.markets != [.directory] } : cards
            case .kind(let kind): cards.filter { $0.kind == kind }
            }
            return sorted(shown) { _ in 0 }
        }
        let phrase = words.joined(separator: " ")
        var ranks: [String: Int] = [:]
        let matches = cards.filter { card in
            let name = folded(card.name), all = name + " " + card.id + " " + folded(card.maker ?? "") + " " + folded(card.summary)
            guard words.allSatisfy(all.contains) else { return false }
            ranks[card.id] = name == phrase ? 0 : name.hasPrefix(phrase) ? 1 : words.allSatisfy((name + " " + card.id).contains) ? 2 : 3
            return true
        }
        return sorted(matches) { ranks[$0.id] ?? 3 }
    }

    private static func folded(_ text: String) -> String { text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }

    /// Only Claude Code counts installs; being in several marketplaces, or in a picked one, speaks for a plugin too.
    private static func weight(_ card: ProjectPluginListing) -> Int {
        let picked = card.markets.filter { $0 != .directory }.count
        return card.installs + picked * 30_000 + (card.markets.contains(.codex) ? 20_000 : 0)
    }

    private static func sorted(_ cards: [ProjectPluginListing], by rank: (ProjectPluginListing) -> Int) -> [ProjectPluginListing] {
        cards.map { (card: $0, rank: rank($0), weight: weight($0)) }
            .sorted { ($0.rank, -$0.weight, $0.card.name) < ($1.rank, -$1.weight, $1.card.name) }.map(\.card)
    }
}
