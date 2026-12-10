//
//  RemoveParamEngine.swift
//  Aere Browser
//
//  Parses and applies AdGuard/uBO `$removeparam` rules on main-frame navigation URLs (SafariConverterLib
//  does not emit WebKit JSON for `$removeparam`). Supports `$removeparam`, `$removeparam=param`,
//  `$removeparam=/regex/`, `$removeparam=~param`, `$removeparam=~/regex/`, `$domain=a.com|~b.com`,
//  `$important`, `$badfilter`, and `@@...$removeparam...` exceptions.
//

import ContentBlockerConverter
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
    static func isRemoveParamLine(_ line: String) -> Bool {
        guard CosmeticRuleMarker.findCosmeticRuleMarker(ruleText: line).index == -1 else { return false }
        guard let parts = try? NetworkRuleParser.parseRuleText(ruleText: line),
              let options = parts.options, !options.isEmpty else {
            return false
        }
        return splitOptions(options).contains { opt in
            let lower = opt.lowercased()
            return lower == "removeparam" || lower.hasPrefix("removeparam=")
        }
    }

    static func parse(_ line: String) -> RemoveParamRule? {
        guard let parts = try? NetworkRuleParser.parseRuleText(ruleText: line),
              let optionsStr = parts.options, !optionsStr.isEmpty else {
            return nil
        }

        let options = splitOptions(optionsStr)
        var matcher: RemoveParamRule.Matcher?
        var permittedDomains: [String] = []
        var restrictedDomains: [String] = []
        var isImportant = false
        var isBadfilter = false
        var matchCase = false
        var explicitDocument = false
        var otherResourceTypes = false
        var requiresThirdParty = false

        for rawOpt in options {
            let option = rawOpt.trimmingCharacters(in: .whitespaces)
            guard !option.isEmpty else { continue }
            let name: String
            let value: String
            if let eq = option.firstIndex(of: "=") {
                name = String(option[..<eq]).lowercased()
                value = String(option[option.index(after: eq)...])
            } else {
                name = option.lowercased()
                value = ""
            }

            switch name {
            case "removeparam":
                guard let parsed = parseMatcher(value) else { return nil }
                matcher = parsed
            case "domain", "from":
                guard !value.isEmpty else { return nil }
                for rawDomain in value.split(separator: "|", omittingEmptySubsequences: false) {
                    let entry = rawDomain.trimmingCharacters(in: .whitespaces).lowercased()
                    guard !entry.isEmpty else { return nil }
                    if entry.hasPrefix("~") {
                        let d = String(entry.dropFirst())
                        guard !d.isEmpty else { return nil }
                        restrictedDomains.append(d)
                    } else {
                        permittedDomains.append(entry)
                    }
                }
            case "important":
                isImportant = true
            case "badfilter":
                isBadfilter = true
            case "match-case":
                matchCase = true
            case "document", "doc", "all":
                explicitDocument = true
            case "third-party", "3p", "~first-party", "~1p":
                // Main-frame top-level navigations are never third-party.
                requiresThirdParty = true
            case "~third-party", "~3p", "first-party", "1p":
                break
            case "script", "image", "stylesheet", "css", "xmlhttprequest", "xhr",
                 "font", "media", "subdocument", "frame", "ping", "websocket", "other":
                otherResourceTypes = true
            default:
                // Unknown or unsupported modifier alongside removeparam.
                return nil
            }
        }

        guard let matcher else { return nil }

        let pattern = parts.pattern
        let urlRegexPattern: String?
        if pattern.isEmpty || pattern == "*" || pattern == "||*" || pattern == "|*" {
            urlRegexPattern = nil
        } else if let regex = SimpleRegex.extractRegex(pattern) {
            urlRegexPattern = regex
        } else {
            let encoded = NetworkRuleParser.encodeDomainIfRequired(pattern: pattern) ?? pattern
            guard let built = try? SimpleRegex.createRegexText(pattern: encoded) else { return nil }
            urlRegexPattern = built
        }

        let appliesToDocument = !requiresThirdParty && (explicitDocument || !otherResourceTypes)

        return RemoveParamRule(
            isException: parts.whitelist,
            isImportant: isImportant,
            isBadfilter: isBadfilter,
            appliesToDocument: appliesToDocument,
            matchCase: matchCase,
            urlPattern: pattern,
            urlRegexPattern: urlRegexPattern,
            matcher: matcher,
            permittedDomains: permittedDomains,
            restrictedDomains: restrictedDomains
        )
    }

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
                guard let regex = try? NSRegularExpression(pattern: regexPattern, options: options),
                      regex.firstMatch(in: absolute, range: NSRange(absolute.startIndex..., in: absolute)) != nil else {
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
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return false }
            let target: String
            if pattern.contains("=") {
                target = value.map { "\(name)=\($0)" } ?? name
            } else {
                target = name
            }
            let hit = regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) != nil
            return negated ? !hit : hit
        }
    }

    private static func parseMatcher(_ rawValue: String) -> RemoveParamRule.Matcher? {
        if rawValue.isEmpty {
            return .all
        }
        var value = rawValue
        var negated = false
        if value.hasPrefix("~") {
            negated = true
            value.removeFirst()
            guard !value.isEmpty else { return nil }
        }
        if value.hasPrefix("/") {
            var caseInsensitive = false
            var regexBody = value
            if regexBody.hasSuffix("/i") && regexBody.count > 3 {
                caseInsensitive = true
                regexBody.removeLast(1)
            }
            guard regexBody.hasSuffix("/") && regexBody.count > 2 else { return nil }
            let inner = String(regexBody.dropFirst().dropLast())
            guard !inner.isEmpty,
                  (try? NSRegularExpression(pattern: inner, options: caseInsensitive ? [.caseInsensitive] : [])) != nil else {
                return nil
            }
            return .regex(pattern: inner, caseInsensitive: caseInsensitive, negated: negated)
        }
        return .exact(value, negated: negated)
    }

    /// Splits `$opt1,opt2=val` at `,` without splitting inside `/regex/` values.
    private static func splitOptions(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var insideRegex = false
        var escaped = false

        for ch in text {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "/" {
                // Enter regex right after `removeparam=/` or `removeparam=~/`, exit at next unescaped `/`
                if insideRegex {
                    insideRegex = false
                } else if current.lowercased().hasSuffix("removeparam=") || current.lowercased().hasSuffix("removeparam=~") {
                    insideRegex = true
                }
                current.append(ch)
                continue
            }
            if ch == "," && !insideRegex {
                result.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}
