//
//  RemoveParamEngine.swift
//  Aere Browser
//
//  Parses and applies AdGuard/uBO `$removeparam` rules on main-frame navigation URLs (SafariConverterLib
//  does not emit WebKit JSON for `$removeparam`). Supports `$removeparam`, `$removeparam=param`,
//  `$removeparam=/regex/`, `$removeparam=~param`, `$removeparam=~/regex/`, `$domain=a.com|~b.com`,
//  `$important`, `$badfilter`, and `@@...$removeparam...` exceptions.
//  The iPhone app uses this file too (docs/features/iphone-browser.md).
//

import Foundation

nonisolated struct RemoveParamRule: Sendable, Equatable, Hashable, Codable {
    enum Matcher: Sendable, Equatable, Hashable, Codable {
        case all
        case exact(String, negated: Bool)
        case regex(pattern: String, caseInsensitive: Bool, negated: Bool)
    }

    let isException: Bool
    let isImportant: Bool
    let isBadfilter: Bool
    let appliesToDocument: Bool
    let matchCase: Bool
    let urlPattern: String
    let urlRegexPattern: String?
    let matcher: Matcher
    let permittedDomains: [String]
    let restrictedDomains: [String]
}

nonisolated enum RemoveParamEngine {
    static func resolveBadfilters(_ rules: [RemoveParamRule]) -> [RemoveParamRule] {
        let badfilters = rules.filter(\.isBadfilter)
        guard !badfilters.isEmpty else { return rules }
        return rules.filter { rule in
            guard !rule.isBadfilter else { return false }
            return !badfilters.contains { bf in
                bf.isException == rule.isException
                    && bf.appliesToDocument == rule.appliesToDocument
                    && bf.urlPattern == rule.urlPattern
                    && bf.matcher == rule.matcher
                    && bf.permittedDomains == rule.permittedDomains
                    && bf.restrictedDomains == rule.restrictedDomains
            }
        }
    }

    static func clean(url: URL, rules: [RemoveParamRule]) -> URL? {
        guard !rules.isEmpty,
              let query = url.query, !query.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.percentEncodedQueryItems, !items.isEmpty else {
            return nil
        }

        let host = url.host?.lowercased() ?? ""
        let absolute = FilterListConverter.matchTarget(for: url)

        var matchingBlocks: [RemoveParamRule] = []
        var matchingExceptions: [RemoveParamRule] = []

        for rule in rules where rule.appliesToDocument {
            if !host.isEmpty || !rule.permittedDomains.isEmpty || !rule.restrictedDomains.isEmpty {
                guard !host.isEmpty,
                      ScriptletCatalog.matchesDomain(host: host,
                                                     permitted: rule.permittedDomains,
                                                     restricted: rule.restrictedDomains) else {
                    continue
                }
            }
            if let regexPattern = rule.urlRegexPattern {
                let options: NSRegularExpression.Options = rule.matchCase ? [] : [.caseInsensitive]
                guard let regex = FilterRegexCache.regex(regexPattern, options: options),
                      FilterRegexCache.matches(regex, absolute) == true else {
                    continue
                }
            }
            if rule.isException {
                matchingExceptions.append(rule)
            } else {
                matchingBlocks.append(rule)
            }
        }

        guard !matchingBlocks.isEmpty else { return nil }

        let hasImportantBlock = matchingBlocks.contains(where: \.isImportant)
        let hasGlobalException = matchingExceptions.contains { $0.matcher == .all }
        if hasGlobalException && !hasImportantBlock {
            return nil
        }

        var kept: [URLQueryItem] = []
        kept.reserveCapacity(items.count)
        var removedAny = false

        for item in items {
            let decodedName = item.name.removingPercentEncoding ?? item.name
            let decodedValue = item.value?.removingPercentEncoding ?? item.value

            let importantBlocks = matchingBlocks.filter(\.isImportant)
            let normalBlocks = matchingBlocks.filter { !$0.isImportant }

            let stripImportant = importantBlocks.contains {
                matcherMatches($0.matcher, name: decodedName, value: decodedValue)
            }
            if stripImportant {
                removedAny = true
                continue
            }

            if hasGlobalException {
                kept.append(item)
                continue
            }

            let excepted = matchingExceptions.contains {
                matcherMatches($0.matcher, name: decodedName, value: decodedValue)
            }
            if excepted {
                kept.append(item)
                continue
            }

            let stripNormal = normalBlocks.contains {
                matcherMatches($0.matcher, name: decodedName, value: decodedValue)
            }
            if stripNormal {
                removedAny = true
                continue
            }

            kept.append(item)
        }

        guard removedAny else { return nil }
        components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        guard let cleaned = components.url, cleaned != url else { return nil }
        return cleaned
    }

    private static func matcherMatches(_ matcher: RemoveParamRule.Matcher, name: String, value: String?) -> Bool {
        switch matcher {
        case .all:
            return true
        case .exact(let target, let negated):
            let hit = (name == target)
            return negated ? !hit : hit
        case .regex(let pattern, let caseInsensitive, let negated):
            let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
            guard let regex = FilterRegexCache.regex(pattern, options: options) else { return false }
            let target: String
            if pattern.contains("=") {
                target = value.map { "\(name)=\($0)" } ?? name
            } else {
                target = name
            }
            guard let hit = FilterRegexCache.matches(regex, target) else { return false }
            return negated ? !hit : hit
        }
    }
}
