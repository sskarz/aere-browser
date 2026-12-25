//
//  FilterRules.swift
//  FilterRules
//
//  `swift run FilterRules <folder> [--lists <folder>]`: loads the lists, converts them as the Mac app does, has WebKit check the rules and
//  puts into the folder:
//
//    1/index.json   the names of the parts, and the rules WebKit has no form for (the Mac's `PlanCache`)
//    1/<hash>.txt   one part, a rule in each line
//    lists/…        the lists they were made from
//
//  `--lists`: takes them from a folder with such names instead. Ends with an error, and nobody gets new rules, if one of them is missing or
//  far fewer rules came out than usual.
//

import Foundation

@main struct FilterRules {
    /// The folder the phone looks in. Another one when an app that is out couldn't read the files any more; the old one stays then.
    static let format = 1

    /// The ones that are on in the Mac app, but for Peter Lowe's: its licence allows no such use.
    static let lists = ["ublock-filters", "ublock-quick-fixes", "easylist", "easyprivacy"]
    /// All of them together had 162,000 in December 2026.
    static let fewest = 100_000
    static let mostRefused = 50

    struct Problem: Error, CustomStringConvertible { let description: String }

    static func main() async {
        do { try await run(Array(CommandLine.arguments.dropFirst())) } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    static func run(_ arguments: [String]) async throws {
        guard let path = arguments.first, !path.hasPrefix("-"), arguments.count == 1 || (arguments.count == 3 && arguments[1] == "--lists") else {
            throw Problem(description: "swift run FilterRules <folder> [--lists <folder>]")
        }
        let folder = URL(filePath: path, directoryHint: .isDirectory), given = arguments.count == 3 ? URL(filePath: arguments[2], directoryHint: .isDirectory) : nil
        let rules = folder.appending(path: "\(format)"), texts = folder.appending(path: "lists")
        for new in [rules, texts] { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true) }

        var outputs: [FilterListConverter.Output] = []
        for id in lists {
            guard let source = FilterListManager.defaultSources.first(where: { $0.id == id }) else { throw Problem(description: "\(id): not a list of the Mac app's") }
            let text = try await load(source, from: given), output = FilterListConverter.convert(text)
            guard output.converted > 0 else { throw Problem(description: "\(id): nothing in it") }
            print("\(source.name): \(output.converted) filters, \(output.skippedTotal) skipped")
            try Data(text.utf8).write(to: texts.appending(path: id + ".txt"))
            outputs.append(output)
        }
        // (Generic hiding is off, as on the Mac: those thousands of rules cost every page more than they hide.)
        var plan = FilterListConverter.plan(FilterListConverter.merge(outputs), genericHiding: false)
        guard plan.filters >= fewest else { throw Problem(description: "Only \(plan.filters) filters") }
        plan = try await checked(plan)
        plan.scriptlets += ScriptletCatalog.own

        for (part, hash) in zip(plan.shards, plan.hashes) {
            guard !part.contains(where: { $0.contains(where: \.isNewline) }) else { throw Problem(description: "\(hash): a rule with more than one line") }
            try Data(part.joined(separator: "\n").utf8).write(to: rules.appending(path: hash + ".txt"))
        }
        guard FilterListManager.isPlausible(FilterListManager.PlanCache(key: "", plan: plan)) else { throw Problem(description: "The phone wouldn't take this index") }
        try index(plan).write(to: rules.appending(path: "index.json"))
        print("\(plan.ruleCount) rules in \(plan.shards.count) parts, \(plan.scriptlets.count) scriptlets, \(plan.extendedCss.count) styles, \(plan.removeParamRules.count) for addresses")
    }

    static func load(_ source: FilterListManager.Source, from folder: URL?) async throws -> String {
        let data: Data
        if let folder { data = try Data(contentsOf: folder.appending(path: source.id + ".txt")) } else {
            guard case .success(let new, _, _) = await FilterListManager.fetch(source.url, etag: nil, lastModified: nil) else { throw Problem(description: "\(source.id): didn't load") }
            data = new
        }
        let checked = FilterListManager.validatedText(data)
        guard let text = checked.text else { throw Problem(description: "\(source.id): \(checked.error ?? "no text")") }
        guard !text.drop(while: \.isWhitespace).hasPrefix("<") else { throw Problem(description: "\(source.id): a web page, not a list") }
        return text
    }

    /// The same bytes for the same rules, and a `key` for what is in it.
    static func index(_ plan: FilterListConverter.ShardPlan) throws -> Data {
        let encoded = try JSONEncoder().encode(FilterListManager.PlanCache(key: "", plan: plan))
        guard var index = try JSONSerialization.jsonObject(with: encoded) as? [String: Any], let domains = index["siteHidingDomains"] as? [String: [String]] else { throw Problem(description: "No index") }
        // (Sets there, in a new order each time.)
        index["siteHidingDomains"] = domains.mapValues { $0.sorted() }
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        index["key"] = FilterListConverter.hash(String(decoding: try JSONSerialization.data(withJSONObject: index, options: options), as: UTF8.self))
        return try JSONSerialization.data(withJSONObject: index, options: options)
    }

    /// WebKit takes a part as a whole or not at all, and phones would have to look for the rule it doesn't like. So it isn't in there.
    static func checked(_ plan: FilterListConverter.ShardPlan) async throws -> FilterListConverter.ShardPlan {
        let folder = FileManager.default.temporaryDirectory.appending(path: "filter-rules-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let blocker = ContentBlocker(directory: folder)
        for (part, hash) in zip(plan.shards, plan.hashes) { _ = try await blocker.filterShard(rules: part, hash: "f" + hash) }
        let refused = Set(blocker.refusedFilterRules)
        guard !refused.isEmpty else { return plan }
        refused.forEach { print("WebKit refuses \($0)") }
        guard refused.count <= mostRefused else { throw Problem(description: "WebKit refuses \(refused.count) rules") }
        var new = plan
        new.shards = plan.shards.map { $0.filter { !refused.contains($0) } }
        new.hashes = new.shards.map { FilterListConverter.hash($0.joined(separator: ",")) }
        new.siteHidingDomains = Dictionary(uniqueKeysWithValues: zip(plan.hashes, new.hashes).compactMap { old, hash in plan.siteHidingDomains[old].map { (hash, $0) } })
        return new
    }
}

// MARK: - What the Mac's files ask for by name

nonisolated enum FilterListManager {}

nonisolated enum ContentBlockingSettings {
    static func isLoopbackHost(_ host: String) -> Bool { false }
}

nonisolated struct AereLaunchOptions {
    static let current = AereLaunchOptions()
    let isXCTestHost = false
}
