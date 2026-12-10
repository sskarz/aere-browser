//
//  FilterListTestSupport.swift
//  Aere BrowserE2ETests
//
//  One-line checks of the filter-list converter that only the tests use (moved out of the app's FilterLists.swift on
//  2026-12-09): `networkRule` converts one network filter alone, `isAcceptableSelector` says whether an element-hiding
//  selector is plain CSS WebKit can apply.
//

@testable import Aere_Browser
import ContentBlockerConverter
import Foundation

extension FilterListConverter {
    struct Reason: Error, Equatable {
        let text: String
        init(_ text: String) { self.text = text }
    }

    static func networkRule(_ line: String) -> Result<[String], Reason> {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("!"), !trimmed.hasPrefix("[") else {
            return .failure(Reason("comment"))
        }
        guard CosmeticRuleMarker.findCosmeticRuleMarker(ruleText: trimmed).index == -1 else {
            return .failure(Reason("cosmetic"))
        }
        let result = ContentBlockerConverter().convertArray(
            rules: [trimmed],
            safariVersion: .autodetect(),
            advancedBlocking: false
        )
        guard result.errorsCount == 0, result.safariRulesCount > 0 else {
            return .failure(Reason("unsupported"))
        }
        let entries = splitJSONObjects(result.safariRulesJSON)
        guard !entries.isEmpty else { return .failure(Reason("unsupported")) }
        return .success(entries)
    }

    static func isAcceptableSelector(_ selector: String) -> Bool {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("::"),
              !trimmed.contains("{"), !trimmed.contains("}") else {
            return false
        }
        var brackets = 0, parens = 0
        var quote: Character?
        var escaped = false
        for ch in trimmed {
            if escaped { escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if let q = quote { if ch == q { quote = nil }; continue }
            switch ch {
            case "\"", "'": quote = ch
            case "[": brackets += 1
            case "]": brackets -= 1; if brackets < 0 { return false }
            case "(": parens += 1
            case ")": parens -= 1; if parens < 0 { return false }
            default: break
            }
        }
        guard quote == nil, brackets == 0, parens == 0 else { return false }
        guard let rule = try? CosmeticRule(ruleText: "##" + trimmed, for: .autodetect()) else {
            return false
        }
        return !rule.isExtendedCss && !rule.isInjectCss
    }
}
