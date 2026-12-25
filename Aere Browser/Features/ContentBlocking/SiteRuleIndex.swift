//
//  SiteRuleIndex.swift
//  Aere Browser
//
//  (Page speed round 2, 2026-12-23) Which of the filter lists' page rules (scriptlets, extended hiding rules, `@@`
//  document exceptions) can apply on a host, without testing every rule: thousands of them were matched against the
//  address on the main thread before every page load. The index files each rule under the domains it names; a lookup
//  collects the rules filed under the host's own names plus those that name no plain domain. It only narrows the list,
//  in the lists' order: callers still run the exact tests (`ScriptletCatalog.applying`, `AdvancedExceptionRule.matches`).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation and WebKit in here.
//

import Foundation
import WebKit

nonisolated struct SiteRuleIndex<Rule: Sendable>: Sendable {
    private let rules: [Rule]
    /// Rules that name no domain, or name one by a pattern: tested on every host.
    private let anywhere: [Int]
    /// "example.com" → its rules; "*example" → the rules naming "example.*" or "example.sub.*" (any public suffix).
    private let named: [String: [Int]]

    init(_ rules: [Rule], permittedDomains: (Rule) -> [String]) {
        self.rules = rules
        var anywhere: [Int] = []
        var named: [String: [Int]] = [:]
        for (index, rule) in rules.enumerated() {
            let domains = permittedDomains(rule)
            var keys = Set<String>()
            var isAnywhere = domains.isEmpty
            for domain in domains {
                if let key = Self.key(for: domain) { keys.insert(key) } else { isAnywhere = true }
            }
            if isAnywhere { anywhere.append(index) } else { for key in keys { named[key, default: []].append(index) } }
        }
        self.anywhere = anywhere
        self.named = named
    }

    /// Where a rule naming `domain` is filed; nil for a name only the exact test can decide (`/pattern/`, no name).
    private static func key(for domain: String) -> String? {
        if domain.isEmpty || domain.hasPrefix("/") { return nil }
        guard domain.hasSuffix(".*") else { return domain }
        guard let label = domain.dropLast(2).split(separator: ".", omittingEmptySubsequences: false).first,
              !label.isEmpty else { return nil }
        return "*" + label
    }

    /// The rules that may apply on `host` (lower case), in their own order. Never leaves out one that does.
    func candidates(for host: String) -> [Rule] {
        var found = anywhere
        var rest = Substring(host)
        while true {
            if let hits = named[String(rest)] { found += hits }
            let label = rest.prefix { $0 != "." }
            if let hits = named["*" + label] { found += hits }
            guard label.endIndex < rest.endIndex else { break }
            rest = rest[rest.index(after: label.endIndex)...]
        }
        if found.count == anywhere.count { return found.map { rules[$0] } }  // already in order
        found.sort()
        var last = -1
        return found.compactMap { index in
            if index == last { return nil }
            last = index
            return rules[index]
        }
    }
}

/// The three kinds of page rules of one plan, filed by site. Built off the main thread whenever the plan changes; until
/// it is there `FilterListManager` tests every rule, which gives the same answer.
nonisolated struct SiteRules: Sendable {
    let scriptlets: SiteRuleIndex<ScriptletRule>
    let extendedCss: SiteRuleIndex<ExtendedCssRule>
    let documentExceptions: SiteRuleIndex<FilterListConverter.AdvancedExceptionRule>

    init(_ plan: FilterListConverter.ShardPlan) {
        scriptlets = SiteRuleIndex(plan.scriptlets) { $0.permittedDomains }
        extendedCss = SiteRuleIndex(plan.extendedCss) { $0.permittedDomains }
        documentExceptions = SiteRuleIndex(plan.documentExceptions) { rule in
            if let host = rule.urlRegex.flatMap(Self.host(inPattern:)) { return [host] }
            return rule.permittedDomains
        }
    }

    /// The host an `@@||example.com^` exception's pattern asks for, exactly as SafariConverterLib writes one
    /// (`^[^:]+://+([^:/]+\.)?example\.com[/:]…`); nil for any other pattern. Such a rule only matches on that host and
    /// its subdomains. (The pattern alone would also take `https://example.com:x@other.site/` for example.com; filed by
    /// the address's real host, a user name in an address can't switch blocking off.)
    static func host(inPattern pattern: String) -> String? {
        let head = #"^[^:]+://+([^:/]+\.)?"#
        guard pattern.hasPrefix(head) else { return nil }
        var host = ""
        var rest = pattern.dropFirst(head.count)
        while let character = rest.first {
            if rest.hasPrefix(#"\."#) {
                host += "."
                rest = rest.dropFirst(2)
            } else if character == "-" || (character.isASCII && (character.isLetter || character.isNumber)) {
                host += character.lowercased()
                rest = rest.dropFirst()
            } else {
                break
            }
        }
        // The name must end here: `[/:]` (a `^`) or a written `/`, not made optional. Anything else may go on
        // (`example*`, `example.`).
        guard let end = ["[/:]", #"\/"#].first(where: { rest.hasPrefix($0) }), host.contains("."), !host.hasPrefix("."),
              !host.hasSuffix("."), !pattern.contains("|") else { return nil }
        if let next = rest.dropFirst(end.count).first, "?*{".contains(next) { return nil }
        return host
    }
}

// MARK: - What one page gets

extension FilterListConverter.ShardPlan {
    /// (Page speed) The shards among `hashes` that hold only site-specific hiding rules (`siteHidingDomains`) none of which
    /// can apply on the page at `topURL`. Empty when that can't be told (an unusual address): then every shard is attached.
    nonisolated func skippedSiteHidingShards(_ hashes: [String], topURL: URL?) -> Set<String> {
        guard !siteHidingDomains.isEmpty, !hashes.isEmpty,
              let keys = FilterListConverter.siteHidingKeys(in: topURL) else { return [] }
        return Set(hashes.filter { hash in siteHidingDomains[hash].map { keys.isDisjoint(with: $0) } ?? false })
    }

    /// `filed`: this plan's page rules by site; nil tests every rule, with the same answer.
    nonisolated func documentExceptions(matching url: URL, filed: SiteRules?) -> [FilterListConverter.AdvancedExceptionRule] {
        let rules = filed?.documentExceptions.candidates(for: url.host?.lowercased() ?? "") ?? documentExceptions
        return rules.filter { $0.matches(url: url) }
    }

    /// The scriptlets and extended hiding rules for the page at `url`, on a site where blocking is on.
    @MainActor func userScripts(for url: URL, filed: SiteRules?) -> [WKUserScript] {
        let matchingExceptions = documentExceptions(matching: url, filed: filed)
        if matchingExceptions.contains(where: \.disablesDocument) { return [] }

        let disableJSInject = matchingExceptions.contains(where: \.disablesJSInject)
        let disableElemhide = matchingExceptions.contains(where: \.disablesElemhide)
        let disableGenericHide = disableElemhide || matchingExceptions.contains(where: \.disablesGenericHide)
        let disableSpecificHide = disableElemhide || matchingExceptions.contains(where: \.disablesSpecificHide)

        let host = url.host?.lowercased() ?? ""
        var scripts: [WKUserScript] = []
        if !disableJSInject, !scriptlets.isEmpty {
            let rules = filed?.scriptlets.candidates(for: host) ?? scriptlets
            if let script = ScriptletCatalog.userScript(for: ScriptletCatalog.matchingRules(from: rules, for: url)) {
                scripts.append(script)
            }
        }
        if !disableElemhide, !extendedCss.isEmpty {
            let rules = filed?.extendedCss.candidates(for: host) ?? extendedCss
            let matched = ExtendedCssEngine.matchingRules(from: rules, for: url,
                                                          disableGeneric: disableGenericHide, disableSpecific: disableSpecificHide)
            if let script = ExtendedCssEngine.userScript(for: matched) { scripts.append(script) }
        }
        return scripts
    }
}
