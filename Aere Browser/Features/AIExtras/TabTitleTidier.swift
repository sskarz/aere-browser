//
//  TabTitleTidier.swift
//  Aere Browser
//
//  (AI extras, Tidy Tab Titles) The pure part: the deterministic rules that clean a tab title, the model's prompt /
//  schema, and the validation every model answer passes. Everything here is `nonisolated` (no main actor, no model), so
//  tests call it directly.
//
//  Rules (no model, no network), in this order, on the title as the page reported it:
//    1. Control / format / bidi characters dropped, white space collapsed (`TidyText.collapsed`).
//    2. A leading notification count "(3) " / "[12] " / "(99+) " is dropped, so is a count that ends a part ("Inbox (3)").
//    3. The title is cut into parts at separators: ` | `, ` - `, ` – `, ` — `, ` · `, ` • `, ` » `, ` / ` (spaces around), and
//       `|`, `·`, `•`, `»`, and an em / en dash not touching a digit, with or without spaces.
//    4. A part at the start or the end that names the site (the host's registrable name, "the" + it, it with the TLD,
//       a sub-domain label joined to it, a small alias table: "Gmail", "Twitter" / "X", …) is dropped; so is an e-mail
//       address part ("you@x.com", Gmail's account line) when something else remains; and a leading "Site: " (also "Amazon.com: ").
//    5. The remaining parts are joined with the separator that stood before them.
//  Never: an empty result (the original is kept), only the site's name (a title that is just the site name is left as it
//  is), a change to a title that has none of the above. The rules never cut words or add an ellipsis: a title still longer
//  than `maxLength` afterwards is the model's job (and stays as the rules left it when the model can't help).
//
//  Model answers (`accepts`): one line, 1…`maxLength` characters, SHORTER than what the rules left, not only a site name,
//  and every word of it appears in the ORIGINAL title in the same order (case, diacritics and punctuation ignored): the
//  model may drop words but never invent, reorder or rephrase them (titles are untrusted page text, so this also keeps a
//  hostile title from putting new words in the sidebar). Symbols (emoji, currency) must come from the title too.
//

import Foundation
import FoundationModels

nonisolated enum TabTitleTidier {
    /// The longest title the model may return (and the length above which the rules' result goes to the model).
    static let maxLength = 40
    /// Tabs per model call.
    static let maxTabsPerCall = 10
    /// Tabs per run (on demand).
    static let maxTabsPerRun = 400

    // MARK: Rules

    /// `title` cleaned by the rules above for a page on `host` (nil or empty: no site names are recognised).
    static func rules(title: String, host: String?) -> String {
        let cleaned = TidyText.collapsed(title)
        guard !cleaned.isEmpty else { return cleaned }
        var text = dropLeadingCount(cleaned)
        if text.isEmpty { return cleaned }
        let names = SiteNames(host: host)
        var parts = split(text)
        for index in parts.indices { parts[index].text = dropTrailingCount(parts[index].text) }
        parts.removeAll { $0.text.isEmpty }
        guard !parts.isEmpty else { return text }

        // A site name or an e-mail address only counts at the start or the end (a middle part is content).
        var lo = 0
        var hi = parts.count - 1
        func droppable(_ part: Part) -> Bool { names.isSiteName(part.text) || isEmailAddress(part.text) }
        let others = parts.filter { !droppable($0) }
        guard !others.isEmpty else { return text }
        while lo < hi, droppable(parts[lo]) { lo += 1 }
        while hi > lo, droppable(parts[hi]) { hi -= 1 }
        var kept = Array(parts[lo...hi])
        // Gmail's account line sits in the middle of "Inbox - you@x.com - Gmail": e-mail parts go wherever they are.
        if kept.contains(where: { !isEmailAddress($0.text) }) { kept.removeAll { isEmailAddress($0.text) } }
        guard !kept.isEmpty else { return text }

        // "GitHub: Where the world builds software", "Amazon.com: Blue Mug": a leading "Site: ".
        if let colon = kept[0].text.range(of: ": "), names.isSiteName(String(kept[0].text[..<colon.lowerBound])) {
            let rest = String(kept[0].text[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { kept[0].text = rest }
        }

        var result = kept[0].text
        for part in kept.dropFirst() { result += (part.separator.isEmpty ? " - " : part.separator) + part.text }
        text = TidyText.collapsed(result)
        return text.isEmpty ? cleaned : text
    }

    /// Whether a title still needs the model after the rules.
    static func needsModel(_ afterRules: String) -> Bool { afterRules.count > maxLength }

    // MARK: Parts

    private struct Part {
        var text: String
        /// " | ", " - ", … the separator that stood before this part ("" for the first).
        var separator: String
    }

    private static func split(_ text: String) -> [Part] {
        let chars = Array(text)
        var parts: [Part] = []
        var current = ""
        var lastSeparator = ""
        func flush(next separator: String) {
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { parts.append(Part(text: trimmed, separator: parts.isEmpty ? "" : lastSeparator)) }
            if !separator.isEmpty { lastSeparator = separator }
            current = ""
        }
        var index = 0
        while index < chars.count {
            let char = chars[index]
            let before: Character? = index > 0 ? chars[index - 1] : nil
            let after: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            let spaced = before == " " && after == " "
            var isSeparator = false
            switch char {
            case "|", "·", "•", "»", "›": isSeparator = true
            case "-", "/": isSeparator = spaced
            case "–", "—":
                isSeparator = spaced || !((before?.isNumber ?? false) || (after?.isNumber ?? false))
            default: break
            }
            if isSeparator {
                flush(next: " \(char) ")
            } else {
                current.append(char)
            }
            index += 1
        }
        flush(next: "")
        return parts
    }

    private static func dropLeadingCount(_ text: String) -> String {
        var rest = Substring(text)
        while let first = rest.first, first == "(" || first == "[" {
            guard let close = rest.firstIndex(where: { $0 == ")" || $0 == "]" }) else { break }
            let inside = rest[rest.index(after: rest.startIndex)..<close]
            guard isCount(inside) else { break }
            rest = rest[rest.index(after: close)...].drop { $0 == " " }
        }
        return String(rest)
    }

    private static func dropTrailingCount(_ text: String) -> String {
        guard let last = text.last, last == ")" || last == "]",
              let open = text.lastIndex(where: { $0 == "(" || $0 == "[" }), open > text.startIndex else { return text }
        let inside = text[text.index(after: open)..<text.index(before: text.endIndex)]
        guard isCount(inside) else { return text }
        let head = text[..<open].trimmingCharacters(in: .whitespaces)
        return head.isEmpty ? text : head
    }

    /// "3", "12", "99+" (at most 4 digits).
    private static func isCount(_ text: Substring) -> Bool {
        var digits = text
        if digits.last == "+" { digits = digits.dropLast() }
        return !digits.isEmpty && digits.count <= 4 && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isEmailAddress(_ text: String) -> Bool {
        guard text.count <= 254, !text.contains(" "), let at = text.firstIndex(of: "@"), at != text.startIndex else { return false }
        let domain = text[text.index(after: at)...]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".") && !domain.contains("@")
    }

    // MARK: Site names

    /// The ways a page on one host names its own site.
    struct SiteNames {
        private(set) var names: Set<String> = []

        /// Letters and digits only, lower case, diacritics folded: "The Verge" → "theverge", "Amazon.com" → "amazoncom".
        static func normalised(_ text: String) -> String {
            let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
            return String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
        }

        static let aliases: [String: [String]] = [
            "mail.google.com": ["Gmail", "Google Mail"],
            "docs.google.com": ["Google Docs", "Google Sheets", "Google Slides", "Google Forms"],
            "drive.google.com": ["Google Drive"],
            "google.com": ["Google Search", "Google"],
            "x.com": ["X", "Twitter"],
            "twitter.com": ["Twitter", "X"],
            "wikipedia.org": ["Wikipedia", "Wikipedia, the free encyclopedia"],
            "bbc.co.uk": ["BBC", "BBC News", "BBC Sport"],
            "bbc.com": ["BBC", "BBC News"],
            "nytimes.com": ["The New York Times", "New York Times", "NYT"],
            "stackoverflow.com": ["Stack Overflow", "Stack Exchange"],
            "youtube.com": ["YouTube"],
            "reddit.com": ["Reddit"],
            "linkedin.com": ["LinkedIn"],
            "amazon.com": ["Amazon", "Amazon.com"],
            "developer.apple.com": ["Apple Developer", "Apple Developer Documentation"],
            "apple.com": ["Apple"],
            "github.com": ["GitHub"],
            "medium.com": ["Medium"],
        ]

        private static let genericLabels: Set<String> = ["www", "m", "mobile", "en", "web", "app", "amp"]
        private static let secondLevel: Set<String> = ["co", "com", "org", "net", "gov", "ac", "edu", "ne", "or", "go"]

        init(host: String?) {
            guard var host = host?.lowercased(), !host.isEmpty else { return }
            if let colon = host.lastIndex(of: ":"), !host.hasSuffix("]") { host = String(host[..<colon]) }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            let labels = host.split(separator: ".").map(String.init)
            guard !labels.isEmpty, !host.contains(":"), !labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return }
            names.insert(Self.normalised(host))
            guard labels.count >= 2 else { names.insert(Self.normalised(labels[0])); return }
            var registrableIndex = labels.count - 2
            if labels.count >= 3, labels[labels.count - 1].count == 2, Self.secondLevel.contains(labels[labels.count - 2]) {
                registrableIndex = labels.count - 3
            }
            let registrable = labels[registrableIndex]
            let tld = labels[(registrableIndex + 1)...].joined()
            let base = Self.normalised(registrable)
            guard !base.isEmpty else { return }
            names.formUnion([base, "the" + base, base + Self.normalised(tld)])
            for sub in labels[..<registrableIndex] where !Self.genericLabels.contains(sub) {
                let label = Self.normalised(sub)
                names.formUnion([label + base, base + label])
            }
            let registrableDomain = labels[registrableIndex...].joined(separator: ".")
            for key in [host, registrableDomain] {
                for alias in Self.aliases[key] ?? [] { names.insert(Self.normalised(alias)) }
            }
            names.remove("")
        }

        func isSiteName(_ part: String) -> Bool {
            let key = Self.normalised(part)
            return !key.isEmpty && names.contains(key)
        }
    }

    // MARK: Model answers

    /// The words of `text`: letters and digits, lower case, diacritics folded.
    static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        return folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static func isSymbol(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .otherSymbol, .mathSymbol, .currencySymbol, .modifierSymbol: true
        default: false
        }
    }

    /// The model's `answer` for `original` (the title as the page reported it), or nil when it fails a check. `afterRules` is
    /// what the rules left (the answer must be shorter); `host` is the page's.
    static func accepts(_ answer: String, original: String, afterRules: String, host: String?) -> String? {
        let text = TidyText.collapsed(answer)
        guard !text.isEmpty, text.count <= maxLength, text.count < afterRules.count else { return nil }
        let outputWords = words(text)
        guard !outputWords.isEmpty else { return nil }
        // An ordered subset of the original's words.
        let source = words(original)
        var cursor = source.startIndex
        for word in outputWords {
            guard let found = source[cursor...].firstIndex(of: word) else { return nil }
            cursor = source.index(after: found)
        }
        // Symbols only from the title.
        let originalSymbols = Set(original.unicodeScalars.filter(isSymbol))
        for scalar in text.unicodeScalars where isSymbol(scalar) && !originalSymbols.contains(scalar) { return nil }
        // Not only the site's name.
        if SiteNames(host: host).isSiteName(text) { return nil }
        return text
    }
}

// MARK: - The model call

extension AITask {
    nonisolated static let tidyTitles = AITask(id: "tidyTitles",
        instructions: "You are a helpful assistant inside a web browser. You shorten web page titles for a sidebar. "
            + "Keep only words that already appear in the title, in the same order. Never add, reword or translate words. "
            + "Remove the site's name, counts, and filler so that the title is at most \(TabTitleTidier.maxLength) characters.",
        maxResponseTokens: 1200)
}

nonisolated enum TabTitlePrompt {
    static let trusted = "Shorten every tab title in the data block to at most \(TabTitleTidier.maxLength) characters, using only "
        + "its own words in their original order. Each title must be at most \(TabTitleTidier.maxLength) characters: keep only "
        + "the main phrase and cut the rest. Answer once for every id."

    /// One tab as the model sees it: `id | title | host`. Only the temporary id, the title as the rules left it (cut at 160
    /// characters) and the host.
    static func line(id: String, title: String, host: String?) -> String {
        var shown = TidyText.collapsed(title).replacingOccurrences(of: "|", with: "/")
        if shown.count > 160 { shown = String(shown.prefix(159)) + "…" }
        let hostText = TidyText.host(host ?? "")
        return [id, shown, hostText.isEmpty ? "-" : hostText].joined(separator: " | ")
    }

    static func schema(ids: [String]) throws -> GenerationSchema {
        let idSchema = DynamicGenerationSchema(name: "TabID", anyOf: ids)
        let entry = DynamicGenerationSchema(name: "TabTitle", properties: [
            .init(name: "id", schema: DynamicGenerationSchema(referenceTo: "TabID")),
            .init(name: "title", description: "The shortened title, at most \(TabTitleTidier.maxLength) characters, only words of the original in order",
                  schema: DynamicGenerationSchema(type: String.self)),
        ])
        let root = DynamicGenerationSchema(name: "TabTitles", properties: [
            .init(name: "titles", schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(referenceTo: "TabTitle"))),
        ])
        return try GenerationSchema(root: root, dependencies: [idSchema, entry])
    }

    /// `{titles: [{id, title}]}` → id → title (the first answer for an id wins). Anything else: nil.
    static func decode(json: String, ids: Set<String>) -> [String: String]? {
        guard let data = json.data(using: .utf8), let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = root["titles"] as? [Any] else { return nil }
        var result: [String: String] = [:]
        for case let entry as [String: Any] in list {
            guard let id = entry["id"] as? String, ids.contains(id), let title = entry["title"] as? String,
                  result[id] == nil else { continue }
            result[id] = title
        }
        return result
    }
}
