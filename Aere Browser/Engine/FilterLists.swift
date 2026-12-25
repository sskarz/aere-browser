//
//  FilterLists.swift
//  Aere Browser
//
//  (M9) Adblock Plus / uBlock Origin / AdGuard filter lists → sharded WebKit content-blocker JSON
//  plus extracted advanced rules (vetted scriptlets, ExtendedCss, $removeparam, and document/elemhide
//  exceptions) powered by AdguardTeam/SafariConverterLib. Everything here is pure and nonisolated:
//  it runs on a background task, never on the main actor.
//
//  The converting itself is in FilterListConversion.swift. The iPhone app uses this file too, without that one: it gets
//  finished rules (docs/features/iphone-browser.md).
//

import CryptoKit
import Foundation

nonisolated enum FilterListConverter {
    /// WebKit refuses lists with more than 150 000 rules; shards stay well under it.
    static let maxRulesPerShard = 50_000
    /// (Page speed) Site-specific hiding rules go in smaller shards of their own, attached only to pages on their sites
    /// (`siteHidingDomains`), so a page carries the few thousand rules of its own shard, not every site's.
    static let maxRulesPerSiteHidingShard = 5_000
    /// The most `@@` exceptions copied into each network shard.
    static let maxExceptions = 20_000

    struct AdvancedExceptionRule: Sendable, Equatable, Hashable, Codable {
        let urlRegex: String?
        let permittedDomains: [String]
        let restrictedDomains: [String]
        let disablesDocument: Bool
        let disablesElemhide: Bool
        let disablesGenericHide: Bool
        let disablesSpecificHide: Bool
        let disablesJSInject: Bool
        let isImportant: Bool

        func matches(url: URL) -> Bool {
            guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
            if !permittedDomains.isEmpty || !restrictedDomains.isEmpty {
                guard ScriptletCatalog.matchesDomain(host: host,
                                                     permitted: permittedDomains,
                                                     restricted: restrictedDomains) else {
                    return false
                }
            }
            if let urlRegex {
                let target = FilterListConverter.matchTarget(for: url)
                guard let regex = FilterRegexCache.regex(urlRegex, options: [.caseInsensitive]),
                      FilterRegexCache.matches(regex, target) == true else {
                    return false
                }
            }
            return true
        }
    }

    struct Output: Sendable, Equatable {
        /// Block rules (JSON objects as text).
        var blocking: [String] = []
        /// `ignore-previous-rules` rules for `@@` filters.
        var exceptions: [String] = []
        /// css-display-none rules.
        var cosmetic: [String] = []
        /// Vetted scriptlets (both AdGuard `#%#//scriptlet(...)` and uBO `##+js(...)`).
        var scriptlets: [ScriptletRule] = []
        /// ExtendedCss / CSS injection rules (`#?#`, `#$#`, `:has-text`, `:upward`, `:style`, etc.).
        var extendedCss: [ExtendedCssRule] = []
        /// `$document`, `$elemhide`, `$generichide`, `$specifichide`, `$jsinject` exception rules.
        var documentExceptions: [AdvancedExceptionRule] = []
        /// `$removeparam` navigation query-parameter rules (active after same-list `$badfilter`).
        var removeParamRules: [RemoveParamRule] = []
        /// `$removeparam` `$badfilter` rules preserved so `merge(_:)` resolves cross-list cancellations.
        var removeParamBadfilters: [RemoveParamRule] = []
        /// Filters (lines) converted.
        var converted = 0
        /// Filters skipped, by reason.
        var skipped: [String: Int] = [:]

        var skippedTotal: Int { skipped.values.reduce(0, +) }
    }

    /// The address a rule's URL pattern is matched against: the URL as written, with "/" for an empty path (as
    /// filter lists expect "https://site.com/").
    static func matchTarget(for url: URL) -> String {
        guard url.path.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.path = "/"
        return components.url?.absoluteString ?? url.absoluteString
    }

    /// Several lists as one (duplicates across lists dropped; skipped counts summed).
    static func merge(_ outputs: [Output]) -> Output {
        var merged = Output()
        var seen = Set<String>()
        var scriptletSeen = Set<ScriptletRule>()
        var extendedCssSeen = Set<ExtendedCssRule>()
        var docExcSeen = Set<AdvancedExceptionRule>()
        var removeParamSeen = Set<RemoveParamRule>()
        var badfilterSeen = Set<RemoveParamRule>()

        for output in outputs {
            for rule in output.blocking where seen.insert(rule).inserted { merged.blocking.append(rule) }
            for rule in output.exceptions where seen.insert(rule).inserted { merged.exceptions.append(rule) }
            for rule in output.cosmetic where seen.insert(rule).inserted { merged.cosmetic.append(rule) }
            for rule in output.scriptlets where scriptletSeen.insert(rule).inserted { merged.scriptlets.append(rule) }
            for rule in output.extendedCss where extendedCssSeen.insert(rule).inserted { merged.extendedCss.append(rule) }
            for rule in output.documentExceptions where docExcSeen.insert(rule).inserted {
                merged.documentExceptions.append(rule)
            }
            for rule in output.removeParamRules where removeParamSeen.insert(rule).inserted {
                merged.removeParamRules.append(rule)
            }
            for bf in output.removeParamBadfilters where badfilterSeen.insert(bf).inserted {
                merged.removeParamBadfilters.append(bf)
            }
            merged.converted += output.converted
            for (reason, count) in output.skipped { merged.skipped[reason, default: 0] += count }
        }
        merged.removeParamRules = RemoveParamEngine.resolveBadfilters(merged.removeParamRules + merged.removeParamBadfilters)
        return merged
    }

    // MARK: Shards

    /// Rules cut into WebKit lists: network shards (block rules, the top-level allowance (#1761), rules that name documents,
    /// then every exception) and cosmetic shards.
    struct ShardPlan: Sendable, Equatable {
        var shards: [[String]]
        /// SHA-256 prefix of each shard's rules.
        var hashes: [String]
        var filters: Int
        var skipped: Int
        var scriptlets: [ScriptletRule] = []
        var extendedCss: [ExtendedCssRule] = []
        var documentExceptions: [AdvancedExceptionRule] = []
        var removeParamRules: [RemoveParamRule] = []
        /// Generic hiding rules left out (`plan(…, genericHiding: false)`).
        var genericHidingOmitted = 0
        /// (Page speed) Shards (by hash) that hold only site-specific hiding rules (`siteHidingDomains(of:)`), with every
        /// domain their rules name. A page whose address can't be on any of them doesn't need the shard
        /// (`FilterListManager.blockingLists`). In the plan cache too, so it holds from the first page after a launch.
        var siteHidingDomains: [String: Set<String>] = [:]
        var ruleCount: Int { shards.reduce(0) { $0 + $1.count } }
    }

    /// A `css-display-none` rule that applies on every site: no `if-domain` / `if-top-url` / `if-frame-url`
    /// condition (an `unless-domain` list still leaves it generic). The last one is how a site in all countries
    /// (`www.google.*`) is written.
    static func isGenericHiding(_ entry: String) -> Bool {
        !["\"if-domain\"", "\"if-top-url\"", "\"if-frame-url\""].contains { entry.contains($0) }
    }

    /// (Page speed) The domains of a hiding rule that applies only on the pages of some sites, exactly as SafariConverterLib
    /// writes one: `{"trigger":{"url-filter":".*","if-domain":["*example.com",…]},"action":{"type":"css-display-none",…}}`
    /// with plain lower-case names (leading `*` dropped). nil for any other rule (other triggers, conditions or names):
    /// those stay in shards every page gets.
    ///
    /// Why it matters (WebKit `ContentExtensionCompiler.cpp` / `ContentExtensionsBackend.cpp`): `.*` makes the rule
    /// "universal" in the URL automaton, and `if-domain` only filters it afterwards against the top URL, so every
    /// resource load of every page collects and tests every such rule of every attached list. Speedometer 3.1 lost ~2.7
    /// points to these rules on a site none of them names (docs/features/m17-performance.md, "Ad blocking and page speed").
    static func siteHidingDomains(of entry: String) -> [String]? {
        let head = "{\"trigger\":{\"url-filter\":\".*\",\"if-domain\":["
        let tail = "]},\"action\":{\"type\":\"css-display-none\",\"selector\":\""
        guard entry.hasPrefix(head), let end = entry.range(of: tail) else { return nil }
        let start = entry.index(entry.startIndex, offsetBy: head.count)
        guard start < end.lowerBound else { return nil }
        var domains: [String] = []
        for item in entry[start..<end.lowerBound].split(separator: ",", omittingEmptySubsequences: false) {
            guard item.count >= 3, item.first == "\"", item.last == "\"" else { return nil }
            var name = item.dropFirst().dropLast()
            if name.first == "*" { name = name.dropFirst() }
            guard !name.isEmpty, name.utf8.allSatisfy({ byte in
                (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
                    || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
            }) else { return nil }
            domains.append(String(name))
        }
        return domains
    }

    /// (Page speed) Every name an `if-domain` entry could match in the top-level address `url`, or nil if that can't be
    /// told (no address, non-ASCII or percent-encoded, a pathological address): then every shard is attached.
    ///
    /// WebKit (`ContentExtensionParser.cpp` `getDomainList`) turns `*example.com` into the unanchored, case-insensitive
    /// pattern `[a-z][a-z+.-]*://([^/]*\.)*example\.com[:/]` (`example.com`: the same without the subdomain part) and
    /// matches it against the whole page address. So after every `://` the text up to the next `/` is cut at its start
    /// or after any `.`, and before any `:` or at its end: the pieces are a superset of the names any rule can match there.
    static func siteHidingKeys(in url: URL?) -> Set<String>? {
        guard let url else { return nil }
        let bytes = Array(url.absoluteString.lowercased().utf8)
        guard bytes.allSatisfy({ $0 < 0x80 }) else { return nil }
        let slash = UInt8(ascii: "/"), colon = UInt8(ascii: ":"), dot = UInt8(ascii: ".")
        var keys = Set<String>()
        var index = 0
        while index + 2 < bytes.count {
            guard bytes[index] == colon, bytes[index + 1] == slash, bytes[index + 2] == slash else {
                index += 1
                continue
            }
            let start = index + 3
            var end = start
            while end < bytes.count, bytes[end] != slash { end += 1 }
            var starts = [start]
            var ends: [Int] = []
            for position in start..<end {
                if bytes[position] == dot { starts.append(position + 1) } else if bytes[position] == colon { ends.append(position) }
                // A percent-encoded host (an IDN Foundation didn't turn into punycode) may be another name to WebKit.
                if bytes[position] == UInt8(ascii: "%") { return nil }
            }
            ends.append(end)
            guard starts.count * ends.count <= 1_024 else { return nil }
            for first in starts {
                for last in ends where last > first { keys.insert(String(decoding: bytes[first..<last], as: UTF8.self)) }
            }
            index = start
        }
        return keys
    }

    /// (#1761) Lets a top-level page load through every block rule before it in its shard. SafariConverterLib gives a
    /// filter without type options (`||t.co^`, Peter Lowe's list) no `resource-type`, and WebKit applies such a rule to
    /// every type, the main document included, so clicking an X link (t.co) showed "blocked by a content blocker".
    /// uBlock Origin and Safari's blockers don't stop a page the user opens because a list names its host for
    /// subresources. Child-frame documents (ad iframes) and every subresource stay blocked; a rule that names documents
    /// on purpose (`$document`, `$popup`) comes after this one (`namesDocuments`) and still blocks.
    static let topLevelDocumentAllowance =
        "{\"trigger\":{\"url-filter\":\".*\",\"resource-type\":[\"document\",\"popup\"],\"load-context\":[\"top-frame\"]},"
        + "\"action\":{\"type\":\"ignore-previous-rules\"}}"

    /// A converted rule that must keep acting on top-level pages: one that names the `document` type (`$document`,
    /// `$popup`), or any action other than a plain block. SafariConverterLib writes the action last and strings escaped,
    /// so an unescaped `"document"` can only be a `resource-type` value.
    static func namesDocuments(_ entry: String) -> Bool {
        !entry.hasSuffix(",\"action\":{\"type\":\"block\"}}") || entry.contains("\"document\"")
    }

    /// `genericHiding: false` leaves out the hiding rules that apply on every site (`isGenericHiding`); they are
    /// counted in `genericHidingOmitted`, not as skipped filters.
    static func plan(_ output: Output, maxRules: Int = maxRulesPerShard, genericHiding: Bool = true) -> ShardPlan {
        var shards: [[String]] = []
        let exceptions = Array(output.exceptions.prefix(min(maxExceptions, maxRules / 2)))
        // (#1761) Each network shard: rules that may hit any type, the top-level allowance, rules that name documents,
        // then the `@@` exceptions (room kept for the allowance and a profile's trailing rule).
        var anyType: [String] = []
        var documentRules: [String] = []
        anyType.reserveCapacity(output.blocking.count)
        for entry in output.blocking {
            if namesDocuments(entry) { documentRules.append(entry) } else { anyType.append(entry) }
        }
        let ordered = anyType + documentRules
        let capacity = max(1, maxRules - 2 - exceptions.count)
        var start = 0
        while start < ordered.count {
            let end = min(start + capacity, ordered.count)
            let split = min(max(start, anyType.count), end)
            var shard = Array(ordered[start..<split])
            if split > start { shard.append(topLevelDocumentAllowance) }
            shard.append(contentsOf: ordered[split..<end])
            shards.append(shard + exceptions)
            start = end
        }
        if output.blocking.isEmpty && !exceptions.isEmpty {
            shards.append(exceptions)
        }
        // (Fix round 2026-12-08, follow-up) SafariConverterLib emits the same domain-specific `css-display-none` rules in
        // a different order from one conversion to the next (same rules, another order), and a shard is named by the
        // hash of its text, so the plan cache's compiled shards stopped matching at random launches and were compiled
        // again. Their order means nothing to WebKit (hiding rules don't override each other; exceptions live in the
        // blocking shards), so they go in a fixed order.
        let allCosmetic = output.cosmetic.sorted()
        let cosmetic = genericHiding ? allCosmetic : allCosmetic.filter { !isGenericHiding($0) }
        // (Page speed) Site-specific hiding rules (`siteHidingDomains(of:)`) get shards of their own, cut in the same fixed
        // order; each such shard records its domains so pages on other sites go without it. The rest as before.
        var everywhere: [String] = []
        var siteSpecific: [(entry: String, domains: [String])] = []
        for entry in cosmetic {
            if let domains = siteHidingDomains(of: entry) {
                siteSpecific.append((entry: entry, domains: domains))
            } else {
                everywhere.append(entry)
            }
        }
        start = 0
        while start < everywhere.count {
            let end = min(start + maxRules - 1, everywhere.count)
            shards.append(Array(everywhere[start..<end]))
            start = end
        }
        let siteShardSize = max(1, min(maxRules - 1, maxRulesPerSiteHidingShard))
        var siteShardDomains: [Int: Set<String>] = [:]
        start = 0
        while start < siteSpecific.count {
            let end = min(start + siteShardSize, siteSpecific.count)
            let slice = siteSpecific[start..<end]
            siteShardDomains[shards.count] = Set(slice.flatMap { $0.domains })
            shards.append(slice.map { $0.entry })
            start = end
        }
        let hashes = shards.map { hash($0.joined(separator: ",")) }
        var gates: [String: Set<String>] = [:]
        for (index, domains) in siteShardDomains { gates[hashes[index]] = domains }
        let dropped = output.exceptions.count - exceptions.count
        return ShardPlan(
            shards: shards,
            hashes: hashes,
            filters: output.converted,
            skipped: output.skippedTotal + dropped,
            scriptlets: output.scriptlets,
            extendedCss: output.extendedCss,
            documentExceptions: output.documentExceptions,
            removeParamRules: output.removeParamRules,
            genericHidingOmitted: allCosmetic.count - cosmetic.count,
            siteHidingDomains: gates
        )
    }

    /// The JSON list for a shard.
    static func source(_ rules: [String]) -> String {
        var text = "["
        text.reserveCapacity(rules.reduce(2) { $0 + $1.utf8.count + 1 })
        text += rules.joined(separator: ",")
        text += "]"
        return text
    }

    /// The first 12 bytes of the SHA-256, in hex: the compiled-list cache key (also used by `ContentRuleSource`).
    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// A string as a JSON string literal.
    static func json(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    static func json(_ items: [String]) -> String {
        "[" + items.map { json($0) }.joined(separator: ",") + "]"
    }
}
