//
//  FilterListConversion.swift
//  Aere Browser
//
//  (2026-12-25) From a list's text to `FilterListConverter.Output`: all that needs AdguardTeam/SafariConverterLib. That package
//  is under the GPL v3, which an App Store app can't keep to, so the iPhone app gets finished rules and none of this file.
//  They are made by phone/FilterRules, which uses it too (docs/features/iphone-browser.md, "Ads").
//

import ContentBlockerConverter
import Foundation

nonisolated extension FilterListConverter {
    /// Chunk size for ContentBlockerConverter.convertArray so large lists never hit SafariCbBuilder's 150k cap.
    static let maxLinesPerConverterBatch = 40_000
    static let maxLineLength = 8192
    /// Rules with a scriptlet name thousands of sites in one line.
    static let maxScriptletLineLength = 65_536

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
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { return }
            if line == "#" || line.hasPrefix("# ") { return }
            let isScriptlet = line.contains("#+js(")
            guard line.utf8.count <= (isScriptlet ? maxScriptletLineLength : maxLineLength) else { return skip("too-long") }
            if isScriptlet, let written = ScriptletCatalog.adguardLine(line) { line = written }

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
}

// MARK: - The rules a page gets

nonisolated extension ScriptletCatalog {
    /// uBlock Origin's `site##+js(name, argument)` in AdGuard's way of writing it. The package can do that too, but loses backslashes, and all
    /// rules with a quote inside an argument. Nil: it isn't one, or is one without a name.
    static func adguardLine(_ line: String) -> String? {
        for (mark, new) in [("##+js(", "#%#//scriptlet("), ("#@#+js(", "#@%#//scriptlet(")] {
            guard line.hasSuffix(")"), let start = line.range(of: mark) else { continue }
            let arguments = uboArguments(line[start.upperBound...].dropLast())
            guard arguments.first?.isEmpty == false else { return nil }
            let quoted = arguments.map { "\"" + $0.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\"" }
            return "\(line[..<start.lowerBound])\(new)\(quoted.joined(separator: ", ")))"
        }
        return nil
    }

    /// Split at commas. One inside an argument is written `\,`, or the argument stands in quotes, which aren't part of it then.
    static func uboArguments(_ text: Substring) -> [String] {
        var found: [String] = [], rest = text.drop { $0 == " " }
        while true {
            let argument: String
            if let quote = rest.first, "\"'`".contains(quote), let (inside, after) = quotedArgument(rest.dropFirst(), quote) {
                (argument, rest) = (inside, after)
            } else {
                var isEscaped = false, end = rest.startIndex
                while end < rest.endIndex, isEscaped || rest[end] != "," {
                    isEscaped = !isEscaped && rest[end] == "\\"
                    end = rest.index(after: end)
                }
                argument = unescaped(rest[..<end], ",").trimmingCharacters(in: .whitespaces)
                rest = rest[end...]
            }
            found.append(argument)
            if rest.isEmpty { return found }
            rest = rest.dropFirst().drop { $0 == " " }
        }
    }

    /// Nil: the quote is a part of the argument, as in `"wall":true`.
    private static func quotedArgument(_ text: Substring, _ quote: Character) -> (String, Substring)? {
        var isEscaped = false
        for place in text.indices {
            if !isEscaped, text[place] == quote {
                let after = text[text.index(after: place)...].drop { $0 == " " }
                return after.isEmpty || after.first == "," ? (unescaped(text[..<place], quote), after) : nil
            }
            isEscaped = !isEscaped && text[place] == "\\"
        }
        return nil
    }

    /// Without the backslashes before `mark`, and only those.
    private static func unescaped(_ text: Substring, _ mark: Character) -> String {
        var new = "", isEscaped = false
        for one in text {
            if isEscaped {
                if one != mark { new.append("\\") }
                new.append(one)
                isEscaped = false
            } else if one == "\\" { isEscaped = true } else { new.append(one) }
        }
        return isEscaped ? new + "\\" : new
    }

    static func parse(_ rule: CosmeticRule) -> ScriptletRule? {
        guard rule.isScript, rule.isScriptlet else { return nil }
        guard let parsed = try? ScriptletParser.parse(cosmeticRuleContent: rule.content),
              let canonical = canonicalName(for: parsed.name) else {
            return nil
        }
        return ScriptletRule(
            name: canonical,
            args: parsed.args,
            isException: rule.isWhiteList,
            permittedDomains: rule.permittedDomains.map { $0.lowercased() },
            restrictedDomains: rule.restrictedDomains.map { $0.lowercased() },
            pathRegex: rule.pathRegExpSource
        )
    }
}

nonisolated extension ExtendedCssEngine {
    static func parse(_ rule: CosmeticRule) -> ExtendedCssRule? {
        guard rule.isExtendedCss || rule.isInjectCss else { return nil }
        let content = rule.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        guard rule.isWhiteList || isSafeStyleContent(content) else { return nil }

        // `#$#selector { style }`, or a `#?#` selector ending in `:style(...)`; the style is checked on its own too.
        var selector = content
        var style: String?
        if rule.isInjectCss || content.range(of: ":style(", options: .caseInsensitive) != nil {
            guard let split = rule.isInjectCss ? splitSelectorAndStyle(content) : splitTrailingStylePseudo(content),
                  rule.isWhiteList || isSafeStyleContent(split.style) else { return nil }
            (selector, style) = (split.selector, split.style)
        }

        return ExtendedCssRule(
            rawContent: content,
            selector: selector,
            style: style,
            isException: rule.isWhiteList,
            isExtended: rule.isExtendedCss || containsExtendedSyntax(selector),
            permittedDomains: rule.permittedDomains.map { $0.lowercased() },
            restrictedDomains: rule.restrictedDomains.map { $0.lowercased() },
            pathRegex: rule.pathRegExpSource
        )
    }
}

nonisolated extension RemoveParamEngine {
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
