//
//  StrongPassword.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) "Use Strong Password" (Safari's): on a new-password field the suggestions card
//  (`aere.passwordSuggestions`) offers one row that generates a password and fills it into the field and its
//  confirmation field. The existing save banner then offers to save it when the form is submitted.
//
//  Format (Safari's): 20 characters, three groups of six separated by "-" (6 + 1 + 6 + 1 + 6), at least one
//  upper-case letter, one lower-case letter and one digit. Alphabet, without the characters that look alike:
//  lower a–z minus l and o, upper A–Z minus I and O, digits 2–9. 18 symbols from 56 are about 104 bits.
//  Every random choice is an unbiased draw from `SecRandomCopyBytes` (rejection sampling), the shuffle is
//  Fisher–Yates over the same source.
//
//  Constraints of the field: `maxlength` / `minlength` shorten or lengthen it (the grouped form is only used at
//  exactly 20 characters, else plain symbols); Apple's `passwordrules` attribute (required / allowed / minlength /
//  maxlength / max-consecutive; classes upper, lower, digit, special, ascii-printable, unicode and `[custom]`
//  sets) is parsed and obeyed; `pattern` can't be checked natively, so the page script (which has the browser's
//  own regular expression engine) receives several candidates (the grouped form first, then plain forms) and fills
//  the first one every target field accepts; none → nothing is filled. A password is never logged, never put in an
//  accessibility value, and is generated only for a focused new-password field of a main frame, never in incognito.
//

import Foundation
import Security
import WebKit

/// A password rule set from Apple's `passwordrules` attribute (developer.apple.com "Password Rules Validation Tool").
nonisolated struct PasswordRules: Equatable, Sendable {
    /// Each set must contribute at least one character.
    var required: [[Character]] = []
    /// The characters that may appear besides the required sets (nil: no `allowed` rule).
    var allowed: [Character]?
    var minLength = 0
    var maxLength = Int.max
    var maxConsecutive: Int?
    /// True when the attribute held at least one rule.
    var isEmpty: Bool { required.isEmpty && allowed == nil && minLength == 0 && maxLength == Int.max && maxConsecutive == nil }

    static let upper = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let lower = Array("abcdefghijklmnopqrstuvwxyz")
    static let digit = Array("0123456789")
    static let special = Array("-~!@#$%^&*_+=`|(){}[:;\"'<>,.?]")
    static let asciiPrintable = Array("!\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~")

    private static func characters(of token: String) -> [Character]? {
        switch token.lowercased() {
        case "upper": return upper
        case "lower": return lower
        case "digit": return digit
        case "special": return special
        case "ascii-printable", "unicode": return asciiPrintable
        default: break
        }
        if token.hasPrefix("["), token.hasSuffix("]"), token.count >= 3 {
            return Array(token.dropFirst().dropLast())
        }
        return nil
    }

    /// Splits a rule's value into tokens, keeping `[...]` groups (which may hold commas) whole.
    private static func tokens(_ value: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inBracket = false
        var bracketLength = 0
        for character in value {
            if inBracket {
                current.append(character)
                bracketLength += 1
                if character == "]", bracketLength > 1 { inBracket = false }
            } else if character == "[" {
                inBracket = true
                bracketLength = 0
                current.append(character)
            } else if character == "," {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result.filter { !$0.isEmpty }
    }

    static func parse(_ text: String) -> PasswordRules {
        var rules = PasswordRules()
        for part in String(text.prefix(512)).split(separator: ";") {
            let pieces = part.split(separator: ":", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard pieces.count == 2 else { continue }
            let value = pieces[1]
            switch pieces[0].lowercased() {
            case "required":
                let set = Array(Set(tokens(value).compactMap(characters(of:)).flatMap { $0 })).sorted()
                if !set.isEmpty { rules.required.append(set) }
            case "allowed":
                // Unknown classes and empty sets mean nothing (Safari ignores them), they must not shrink the alphabet to none.
                let set = tokens(value).compactMap(characters(of:)).flatMap { $0 }
                if !set.isEmpty { rules.allowed = Array(Set((rules.allowed ?? []) + set)).sorted() }
            case "minlength":
                if let n = Int(value), n >= 0 { rules.minLength = max(rules.minLength, min(n, 512)) }
            case "maxlength":
                if let n = Int(value), n > 0 { rules.maxLength = min(rules.maxLength, n) }
            case "max-consecutive":
                if let n = Int(value), n > 0 { rules.maxConsecutive = n }
            default: break
            }
        }
        return rules
    }
}

nonisolated enum StrongPasswordGenerator {
    static let defaultLength = 20
    /// Without the look-alikes: l, o, I, O, 0, 1.
    static let lower = Array("abcdefghijkmnpqrstuvwxyz")
    static let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
    static let digits = Array("23456789")

    /// Unbiased random number in `0..<bound` from `SecRandomCopyBytes`.
    static func randomInt(below bound: Int) -> Int {
        precondition(bound > 0)
        if bound == 1 { return 0 }
        let limit = UInt32.max - UInt32.max % UInt32(bound)
        while true {
            var value: UInt32 = 0
            let status = withUnsafeMutableBytes(of: &value) { SecRandomCopyBytes(kSecRandomDefault, 4, $0.baseAddress!) }
            precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
            if value < limit { return Int(value % UInt32(bound)) }
        }
    }

    private static func pick(_ set: [Character]) -> Character { set[randomInt(below: set.count)] }

    private static func shuffle(_ characters: inout [Character]) {
        guard characters.count > 1 else { return }
        for i in stride(from: characters.count - 1, to: 0, by: -1) { characters.swapAt(i, randomInt(below: i + 1)) }
    }

    /// `set` without look-alikes when it is one of the standard letter / digit classes' own characters.
    private static func clean(_ set: [Character]) -> [Character] {
        let ambiguous: Set<Character> = ["l", "o", "I", "O", "0", "1"]
        let cleaned = set.filter { !ambiguous.contains($0) }
        return cleaned.isEmpty ? set : cleaned
    }

    private static func hasLongRun(_ characters: [Character], over limit: Int) -> Bool {
        var run = 1
        for i in 1..<max(1, characters.count) {
            run = characters[i] == characters[i - 1] ? run + 1 : 1
            if run > limit { return true }
        }
        return false
    }

    /// One password of exactly `length` characters from the rules, `grouped` as three groups of six when asked and
    /// possible (length 20, "-" allowed). Nil when the rules can't be met in that length.
    static func generate(length: Int, rules: PasswordRules, grouped: Bool) -> String? {
        var required = rules.required
        let standard = lower + upper + digits
        var alphabet: [Character]
        if rules.isEmpty || (rules.required.isEmpty && rules.allowed == nil) {
            alphabet = standard
            required = [lower, upper, digits]
        } else {
            var union = Set(rules.required.flatMap { $0 })
            if let allowed = rules.allowed { union.formUnion(allowed) }
            alphabet = clean(Array(union).sorted())
            // Without a `required` rule the usual three classes are asked for where the rules allow them.
            if rules.required.isEmpty {
                required = [lower, upper, digits].filter { set in set.contains { union.contains($0) } }
                    .map { set in set.filter { union.contains($0) } }
            } else {
                required = rules.required.map { clean($0) }
            }
        }
        let useGroups = grouped && length == defaultLength && rules.isEmpty
        let bodyLength = useGroups ? length - 2 : length
        guard required.count <= bodyLength, !alphabet.isEmpty else { return nil }
        for _ in 0..<200 {
            var body = required.map(pick)
            while body.count < bodyLength { body.append(pick(alphabet)) }
            shuffle(&body)
            if let limit = rules.maxConsecutive, hasLongRun(body, over: limit) { continue }
            if useGroups {
                var out = Array(body[0..<6]) + ["-"] + Array(body[6..<12]) + ["-"] + Array(body[12..<18])
                if let limit = rules.maxConsecutive, hasLongRun(out, over: limit) { out = body }
                return String(out)
            }
            return String(body)
        }
        return nil
    }

    /// Candidates for a field with these limits (`maxLength` / `minLength` from the attributes, -1 / 0 when absent):
    /// the grouped form first, then plain forms. The page script fills the first one whose fields accept it.
    static func candidates(maxLength: Int, minLength: Int, rulesText: String, count: Int = 12) -> [String] {
        let rules = PasswordRules.parse(rulesText)
        var length = defaultLength
        let ceiling = min(maxLength >= 0 ? maxLength : Int.max, rules.maxLength)
        let floor = max(minLength, rules.minLength)
        if length > ceiling { length = ceiling }
        if length < floor { length = floor }
        if ceiling < floor { length = ceiling }
        guard length > 0 else { return [] }
        var result: [String] = []
        for index in 0..<count {
            // The first half keeps the grouped form where it fits; the rest is plain (a `pattern` may refuse hyphens).
            let grouped = index < count / 2
            if let password = generate(length: length, rules: rules, grouped: grouped), !result.contains(password) {
                result.append(password)
            }
        }
        // Simpler forms for a `pattern` the richer ones fail (no capitals or hyphens): lower-case + digits, then
        // lower-case only. The page script keeps the first one every field accepts.
        if rules.isEmpty {
            let simple = PasswordRules(required: [lower, digits], allowed: nil, minLength: 0, maxLength: Int.max, maxConsecutive: nil)
            let letters = PasswordRules(required: [lower], allowed: nil, minLength: 0, maxLength: Int.max, maxConsecutive: nil)
            for extra in [simple, simple, letters] {
                if let password = generate(length: length, rules: extra, grouped: false), !result.contains(password) {
                    result.append(password)
                }
            }
        }
        return result
    }
}

// MARK: - The suggestions card row

extension SavedLogin {
    /// The card's "Use Strong Password" row travels as a login with this marker user name; it never reaches the store.
    static let strongPasswordMarker = "\u{0}aere.strongPassword"

    static func strongPasswordRow(origin: String) -> SavedLogin {
        SavedLogin(origin: origin, username: strongPasswordMarker, created: .distantPast, modified: .distantPast, lastUsed: nil)
    }

    var isStrongPasswordRow: Bool { username == Self.strongPasswordMarker }
}

// MARK: - Filling

extension PasswordManager {
    /// "Use Strong Password" was chosen on the suggestions card of `tab`: asks the page script for the field's limits,
    /// generates candidates and has the script fill the new-password fields with the first one they all accept.
    func fillStrongPassword(in tab: WebKitTab) {
        guard let suggestions = tab.state.passwordSuggestions, suggestions.offersStrong else { return }
        let origin = suggestions.origin
        let sequence = suggestions.focusSequence
        tab.state.passwordSuggestions = nil
        guard !tab.profile.isIncognito, !tab.isAgentControlled, PasswordPolicy.allowsPasswords(origin: origin),
              PasswordPolicy.origin(of: tab.webView?.url) == origin else {
            record("strong refused \(origin)")
            return
        }
        tab.callInAereWorld("return window.__aerePasswords ? window.__aerePasswords.newFieldInfo(origin, seq) : null;",
                            arguments: ["origin": origin, "seq": sequence]) { [weak self, weak tab] info in
            guard let self, let tab, !tab.isClosed, PasswordPolicy.origin(of: tab.webView?.url) == origin,
                  let info = info as? [String: Any] else {
                self?.record("strong no field \(origin)")
                return
            }
            let maxLength = (info["maxlength"] as? Int) ?? -1
            let minLength = (info["minlength"] as? Int) ?? 0
            let rules = String((info["rules"] as? String ?? "").prefix(512))
            let candidates = StrongPasswordGenerator.candidates(maxLength: maxLength, minLength: minLength, rulesText: rules)
            guard !candidates.isEmpty else {
                self.record("strong none \(origin)")
                return
            }
            tab.callInAereWorld("return window.__aerePasswords.fillNew(candidates, origin, seq);",
                                arguments: ["candidates": candidates, "origin": origin, "seq": sequence]) { [weak self] value in
                guard let self else { return }
                let result = value as? String ?? "failed"
                self.lastStrongResult = result
                if result.hasPrefix("password") { self.strongFillCount += 1 }
                self.record("strong \(result) \(origin)")
            }
        }
    }
}
