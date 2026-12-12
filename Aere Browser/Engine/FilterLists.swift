//
//  FilterLists.swift
//  Aere Browser
//
//  (M9) Adblock Plus / uBlock Origin / AdGuard filter lists → sharded WebKit content-blocker JSON
//  plus extracted advanced rules (vetted scriptlets, ExtendedCss, $removeparam, and document/elemhide
//  exceptions) powered by AdguardTeam/SafariConverterLib. Everything here is pure and nonisolated:
//  it runs on a background task, never on the main actor.
//

import ContentBlockerConverter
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
    /// Chunk size for ContentBlockerConverter.convertArray so large lists never hit SafariCbBuilder's 150k cap.
    static let maxLinesPerConverterBatch = 40_000
    static let maxLineLength = 8192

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
                guard let regex = try? NSRegularExpression(pattern: urlRegex, options: [.caseInsensitive]),
                      regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) != nil else {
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
        /// WebKit rules this output becomes.
        var ruleCount: Int { blocking.count + exceptions.count + cosmetic.count }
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

    // MARK: Converting a list

    /// `trusted` is false for a list the user subscribed to by address: scriptlets that rewrite responses or assign
    /// arbitrary strings are then dropped (`ScriptletCatalog.isAllowedFromUntrustedList`, skipped as
    /// "untrusted-scriptlet").
    static func convert(_ text: String, trusted: Bool = true) -> Output {
        var output = Output()
        var blockingSeen = Set<String>()
        var exceptionSeen = Set<String>()
        var cosmeticSeen = Set<String>()
        var scriptletSeen = Set<ScriptletRule>()
        var extendedCssSeen = Set<ExtendedCssRule>()
        var docExceptionSeen = Set<AdvancedExceptionRule>()
        var rawRemoveParams: [RemoveParamRule] = []
        var removeParamBadfilterSeen = Set<RemoveParamRule>()

        var badfilterLines: [String] = []
        var cosmeticExceptionLines: [String] = []
        var cosmeticRuleLines: [String] = []
        var networkExceptionLines: [String] = []
        var blockingNetworkLines: [String] = []
        // (#1762) `@@…$generichide` / `$elemhide` exceptions: their WebKit form is a site-wide `ignore-previous-rules`
        // that would sit in the network shards and switch every network block off on that site.
        var cosmeticOnlyExceptionLines: [String] = []

        func skip(_ reason: String, count: Int = 1) {
            output.skipped[reason, default: 0] += count
        }

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { return }
            if line == "#" || line.hasPrefix("# ") { return }
            guard line.utf8.count <= maxLineLength else { return skip("too-long") }

            // Intercept $removeparam rules (not emitted by SafariConverterLib).
            if RemoveParamEngine.isRemoveParamLine(line) {
                if let rule = RemoveParamEngine.parse(line) {
                    rawRemoveParams.append(rule)
                    if rule.isBadfilter, removeParamBadfilterSeen.insert(rule).inserted {
                        output.removeParamBadfilters.append(rule)
                    }
                    output.converted += 1
                } else {
                    skip("removeparam")
                }
                return
            }

            // Strictly reject raw JS injection rules (#%# / #@%# that are NOT scriptlets).
            let markerInfo = CosmeticRuleMarker.findCosmeticRuleMarker(ruleText: line)
            if let marker = markerInfo.marker, markerInfo.index != -1,
               marker == .javascript || marker == .javascriptException {
                let contentStart = line.utf8.index(line.utf8.startIndex, offsetBy: markerInfo.index + marker.rawValue.utf8.count)
                let content = String(line[contentStart...])
                guard ScriptletParser.isScriptlet(cosmeticRuleContent: content) else {
                    skip("raw-js")
                    return
                }
            }

            if let marker = markerInfo.marker, markerInfo.index != -1 {
                if isCosmeticExceptionMarker(marker) {
                    cosmeticExceptionLines.append(line)
                } else {
                    cosmeticRuleLines.append(line)
                }
            } else if hasNetworkModifier("badfilter", in: line) {
                badfilterLines.append(line)
            } else if hasNetworkModifier("specifichide", in: line) || hasNetworkModifier("shide", in: line) {
                cosmeticExceptionLines.append(line)
            } else if line.hasPrefix("@@") {
                if isCosmeticOnlyException(line) {
                    cosmeticOnlyExceptionLines.append(line)
                } else {
                    networkExceptionLines.append(line)
                }
            } else {
                blockingNetworkLines.append(line)
            }
        }

        output.removeParamRules = RemoveParamEngine.resolveBadfilters(rawRemoveParams)

        let converter = ContentBlockerConverter()
        let version = SafariVersion.autodetect()

        @discardableResult
        func processBatch(
            _ lines: [String],
            sourceLineCount: Int,
            baseErrors: Int,
            ignoringAdvancedLines: Set<String> = [],
            keepsSafariRules: Bool = true
        ) -> (errorsCount: Int, advancedLines: Set<String>) {
            guard !lines.isEmpty else { return (0, []) }
            let result = converter.convertArray(rules: lines, safariVersion: version, advancedBlocking: true)

            if keepsSafariRules, result.safariRulesCount > 0 {
                for entry in splitJSONObjects(result.safariRulesJSON) {
                    if entry.contains("\"type\":\"css-display-none\"") {
                        if cosmeticSeen.insert(entry).inserted { output.cosmetic.append(entry) }
                    } else if entry.contains("\"type\":\"ignore-previous-rules\"") {
                        if exceptionSeen.insert(entry).inserted { output.exceptions.append(entry) }
                    } else {
                        if blockingSeen.insert(entry).inserted { output.blocking.append(entry) }
                    }
                }
            }

            var seenAdvancedInBatch = Set<String>()
            var rejectedAdvanced = 0
            if let advancedText = result.advancedRulesText, !advancedText.isEmpty {
                advancedText.enumerateLines { advLine, _ in
                    let trimmed = advLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    seenAdvancedInBatch.insert(trimmed)
                    if ignoringAdvancedLines.contains(trimmed) { return }
                    guard let parsedRule = try? RuleFactory.createRule(ruleText: trimmed, for: version) else {
                        return
                    }
                    if let cosmetic = parsedRule as? CosmeticRule {
                        if cosmetic.isScript {
                            guard cosmetic.isScriptlet else {
                                skip("raw-js")
                                rejectedAdvanced += 1
                                return
                            }
                            if let scriptlet = ScriptletCatalog.parse(cosmetic) {
                                if !trusted, !ScriptletCatalog.isAllowedFromUntrustedList(scriptlet) {
                                    skip("untrusted-scriptlet")
                                    rejectedAdvanced += 1
                                } else if scriptletSeen.insert(scriptlet).inserted {
                                    output.scriptlets.append(scriptlet)
                                }
                            } else {
                                skip("unsupported-scriptlet")
                                rejectedAdvanced += 1
                            }
                        } else if cosmetic.isExtendedCss || cosmetic.isInjectCss {
                            if let extCss = ExtendedCssEngine.parse(cosmetic) {
                                if extendedCssSeen.insert(extCss).inserted {
                                    output.extendedCss.append(extCss)
                                }
                            } else {
                                skip("unsafe-css")
                                rejectedAdvanced += 1
                            }
                        }
                    } else if let network = parsedRule as? NetworkRule, network.isWhiteList {
                        let doc = network.isOptionEnabled(option: .document)
                        let eh = network.isOptionEnabled(option: .elemhide)
                        let gh = network.isOptionEnabled(option: .generichide)
                        let sh = network.isOptionEnabled(option: .specifichide)
                        let ji = network.isOptionEnabled(option: .jsinject)
                        if doc || eh || gh || sh || ji {
                            let exc = AdvancedExceptionRule(
                                urlRegex: network.urlRegExpSource,
                                permittedDomains: network.permittedDomains.map { $0.lowercased() },
                                restrictedDomains: network.restrictedDomains.map { $0.lowercased() },
                                disablesDocument: doc,
                                disablesElemhide: eh,
                                disablesGenericHide: gh,
                                disablesSpecificHide: sh,
                                disablesJSInject: ji,
                                isImportant: network.isImportant
                            )
                            if docExceptionSeen.insert(exc).inserted {
                                output.documentExceptions.append(exc)
                            }
                        }
                    }
                }
            }

            let rawErrors = max(0, result.errorsCount - baseErrors) + result.discardedSafariRules
            let clampedErrors = min(sourceLineCount, rawErrors)
            if clampedErrors > 0 {
                skip("unsupported", count: clampedErrors)
            }
            let totalFailed = min(sourceLineCount, clampedErrors + rejectedAdvanced)
            output.converted += max(0, sourceLineCount - totalFailed)
            return (result.errorsCount, seenAdvancedInBatch)
        }

        let totalLines = badfilterLines.count + cosmeticExceptionLines.count
            + cosmeticRuleLines.count + networkExceptionLines.count + blockingNetworkLines.count
        if totalLines <= maxLinesPerConverterBatch {
            let combined = badfilterLines + cosmeticExceptionLines + cosmeticRuleLines
                + networkExceptionLines + blockingNetworkLines
            processBatch(combined, sourceLineCount: combined.count, baseErrors: 0)
        } else {
            // Process shared $badfilter and cosmetic exception context first so every chunk sees
            // every `#@#`, `$specifichide`, and `$badfilter` rule without splitting them across batches.
            let badfilterInfo = processBatch(badfilterLines, sourceLineCount: badfilterLines.count, baseErrors: 0)

            let fitBadfiltersForCosmetic = badfilterLines.count < maxLinesPerConverterBatch / 2 ? badfilterLines : []
            var cosmeticSharedErrors = badfilterInfo.errorsCount
            var cosmeticSharedAdvanced = badfilterInfo.advancedLines
            if !cosmeticExceptionLines.isEmpty {
                let excChunkLimit = max(1, maxLinesPerConverterBatch - fitBadfiltersForCosmetic.count)
                var excStart = 0
                while excStart < cosmeticExceptionLines.count {
                    let excEnd = min(excStart + excChunkLimit, cosmeticExceptionLines.count)
                    let slice = Array(cosmeticExceptionLines[excStart..<excEnd])
                    let batch = fitBadfiltersForCosmetic.isEmpty ? slice : (slice + fitBadfiltersForCosmetic)
                    let info = processBatch(
                        batch,
                        sourceLineCount: slice.count,
                        baseErrors: fitBadfiltersForCosmetic.isEmpty ? 0 : badfilterInfo.errorsCount,
                        ignoringAdvancedLines: fitBadfiltersForCosmetic.isEmpty ? [] : badfilterInfo.advancedLines
                    )
                    if cosmeticExceptionLines.count + badfilterLines.count < maxLinesPerConverterBatch {
                        cosmeticSharedErrors = info.errorsCount
                    }
                    cosmeticSharedAdvanced.formUnion(info.advancedLines)
                    excStart = excEnd
                }
            }

            let sharedCosmeticContext: [String]
            let sharedCosmeticContextErrors: Int
            let sharedCosmeticContextAdvanced: Set<String>
            if cosmeticExceptionLines.count + badfilterLines.count < maxLinesPerConverterBatch {
                sharedCosmeticContext = cosmeticExceptionLines + badfilterLines
                sharedCosmeticContextErrors = cosmeticSharedErrors
                sharedCosmeticContextAdvanced = cosmeticSharedAdvanced
            } else {
                sharedCosmeticContext = fitBadfiltersForCosmetic
                sharedCosmeticContextErrors = fitBadfiltersForCosmetic.isEmpty ? 0 : badfilterInfo.errorsCount
                sharedCosmeticContextAdvanced = fitBadfiltersForCosmetic.isEmpty ? [] : badfilterInfo.advancedLines
            }

            let cosmeticChunkSize = max(1, maxLinesPerConverterBatch - sharedCosmeticContext.count)
            var start = 0
            while start < cosmeticRuleLines.count {
                let end = min(start + cosmeticChunkSize, cosmeticRuleLines.count)
                let slice = Array(cosmeticRuleLines[start..<end])
                let chunk = sharedCosmeticContext.isEmpty ? slice : (slice + sharedCosmeticContext)
                processBatch(
                    chunk,
                    sourceLineCount: slice.count,
                    baseErrors: sharedCosmeticContextErrors,
                    ignoringAdvancedLines: sharedCosmeticContextAdvanced
                )
                start = end
            }

            let sharedNetBadfilters = badfilterLines.count < maxLinesPerConverterBatch / 2 ? badfilterLines : []
            let netBaseErrors = sharedNetBadfilters.isEmpty ? 0 : badfilterInfo.errorsCount
            let netIgnoredAdvanced = sharedNetBadfilters.isEmpty ? Set<String>() : badfilterInfo.advancedLines
            let netChunkSize = max(1, maxLinesPerConverterBatch - sharedNetBadfilters.count)

            for bucket in [networkExceptionLines, blockingNetworkLines] {
                var idx = 0
                while idx < bucket.count {
                    let end = min(idx + netChunkSize, bucket.count)
                    let slice = Array(bucket[idx..<end])
                    let chunk = sharedNetBadfilters.isEmpty ? slice : (slice + sharedNetBadfilters)
                    processBatch(
                        chunk,
                        sourceLineCount: slice.count,
                        baseErrors: netBaseErrors,
                        ignoringAdvancedLines: netIgnoredAdvanced
                    )
                    idx = end
                }
            }
        }

        // (#1762) Only their advanced form is kept (`documentExceptions`: generic / element hiding off for the site).
        var cosmeticStart = 0
        while cosmeticStart < cosmeticOnlyExceptionLines.count {
            let end = min(cosmeticStart + maxLinesPerConverterBatch, cosmeticOnlyExceptionLines.count)
            let slice = Array(cosmeticOnlyExceptionLines[cosmeticStart..<end])
            processBatch(slice, sourceLineCount: slice.count, baseErrors: 0, keepsSafariRules: false)
            cosmeticStart = end
        }

        return output
    }

    /// (#1762) An `@@` filter whose options only turn off element hiding (`$generichide` / `$ghide` / `$elemhide` /
    /// `$ehide`, plus `domain=` / `from=`). It must not become a network exception: SafariConverterLib makes it
    /// `{"url-filter":".*","if-domain":[site]}` + `ignore-previous-rules`, which in a network shard switched every
    /// network block off on that site (EasyList's `@@://127.0.0.1$generichide`, uBlock's `@@||site^$ghide`).
    static func isCosmeticOnlyException(_ line: String) -> Bool {
        guard line.hasPrefix("@@"), !line.hasSuffix("/"), let dollar = line.lastIndex(of: "$") else { return false }
        let options = line[line.index(after: dollar)...].lowercased().split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var hiding = false
        for option in options {
            switch option {
            case "generichide", "ghide", "elemhide", "ehide": hiding = true
            case _ where option.hasPrefix("domain=") || option.hasPrefix("from="): continue
            default: return false
            }
        }
        return hiding
    }

    private static func isCosmeticExceptionMarker(_ marker: CosmeticRuleMarker) -> Bool {
        switch marker {
        case .elementHidingException, .elementHidingExtCSSException,
             .cssException, .cssExtCSSException, .javascriptException, .htmlException:
            return true
        default:
            return false
        }
    }

    private static func hasNetworkModifier(_ token: String, in line: String) -> Bool {
        guard !line.hasSuffix("/"), let dollar = line.lastIndex(of: "$") else { return false }
        let opts = line[line.index(after: dollar)...].lowercased().split(separator: ",")
        return opts.contains { $0.trimmingCharacters(in: .whitespaces) == token }
    }

    /// Splits a JSON array `[{...},{...}]` emitted by SafariConverterLib into top-level JSON object strings.
    static func splitJSONObjects(_ json: String) -> [String] {
        var objects: [String] = []
        let utf8 = json.utf8
        var index = utf8.startIndex
        var depth = 0
        var inString = false
        var escaped = false
        var objStart: String.Index?

        while index < utf8.endIndex {
            let byte = utf8[index]
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
            } else {
                switch byte {
                case UInt8(ascii: "\""):
                    inString = true
                case UInt8(ascii: "{"):
                    if depth == 0 { objStart = index }
                    depth += 1
                case UInt8(ascii: "}"):
                    depth -= 1
                    if depth == 0, let start = objStart {
                        let end = utf8.index(after: index)
                        objects.append(String(json[start..<end]))
                        objStart = nil
                    }
                default:
                    break
                }
            }
            index = utf8.index(after: index)
        }
        return objects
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
        /// (`FilterListManager.applyBlocking`). Not in the plan cache: a placeholder plan attaches every shard.
        var siteHidingDomains: [String: Set<String>] = [:]
        var ruleCount: Int { shards.reduce(0) { $0 + $1.count } }
    }

    /// A `css-display-none` rule that applies on every site: no `if-domain` / `if-top-url` condition (an
    /// `unless-domain` list still leaves it generic).
    static func isGenericHiding(_ entry: String) -> Bool {
        !entry.contains("\"if-domain\"") && !entry.contains("\"if-top-url\"")
    }

    /// (Page speed) The domains of a hiding rule that applies only on the pages of some sites, exactly as SafariConverterLib
    /// writes one: `{"trigger":{"url-filter":".*","if-domain":["*example.com",…]},"action":{"type":"css-display-none",…}}`
    /// with plain lower-case names (leading `*` dropped). nil for any other rule (other triggers, conditions or names):
    /// those stay in shards every page gets.
    ///
    /// Why it matters (WebKit `ContentExtensionCompiler.cpp` / `ContentExtensionsBackend.cpp`): `.*` makes the rule
    /// "universal" in the URL automaton, and `if-domain` only filters it afterwards against the top URL, so every
    /// resource load of every page collects and tests every such rule of every attached list. Speedometer 3.1 lost ~2.7
    /// points to these rules on a site none of them names (docs/features/m17-performance.md, 2026-12-09).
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

    /// The JSON list for a shard plus an optional trailing rule.
    static func source(_ rules: [String], trailer: String?) -> String {
        var text = "["
        text.reserveCapacity(rules.reduce(2) { $0 + $1.utf8.count + 1 } + (trailer?.utf8.count ?? 0))
        text += rules.joined(separator: ",")
        if let trailer { text += (rules.isEmpty ? "" : ",") + trailer }
        text += "]"
        return text
    }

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
