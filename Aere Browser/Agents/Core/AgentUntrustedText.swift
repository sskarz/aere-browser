//
//  AgentUntrustedText.swift
//  Aere Browser
//
//  (M18 review round) One rule for page-made text that lands OUTSIDE the `<untrusted nonce>` fence: in an action's
//  effect line, an error's message or next step (JavaScript dialog messages, element names, option labels, download
//  file names, addresses). Such text is one line: line breaks and tabs become spaces, control characters and
//  bidi / format characters (Unicode Cf: LRM, RLO, zero-width, BOM, …) are dropped, runs of spaces collapse, and it
//  is capped. A page can't forge a second "Aere" line or reorder what the agent reads. Details:
//  docs/features/m18-agent-safety.md "Review round (2026-12-11): fields".
//

import Foundation

nonisolated enum AgentUntrustedText {
    /// `text` as one plain line of at most `limit` characters (an ellipsis marks a cut).
    static func line(_ text: String, limit: Int = 200) -> String {
        var out = String.UnicodeScalarView()
        var lastWasSpace = false
        // (Review round QA, #1655) The cap counts characters, and one character can hold any number of combining
        // marks ("a" + 50,000 × U+0301 is one): stop at `maxScalarsPerCharacter` scalars a character, both while
        // reading (a long input isn't walked to its end) and in each kept character.
        let scalarBudget = max(1, limit) * Self.maxScalarsPerCharacter
        var kept = 0
        var truncated = false
        for scalar in text.unicodeScalars {
            if kept >= scalarBudget { truncated = true; break }
            kept += 1
            let value = scalar.value
            let isBreak = value == 0x0A || value == 0x0D || value == 0x09 || value == 0x0B || value == 0x0C
                || value == 0x85 || value == 0x2028 || value == 0x2029
            if isBreak || scalar.properties.generalCategory == .spaceSeparator {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned, .privateUse:
                continue
            default:
                out.append(scalar)
                lastWasSpace = false
            }
        }
        var flat = String(out).trimmingCharacters(in: .whitespaces)
        if flat.unicodeScalars.contains(where: { $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .enclosingMark }) {
            var capped = ""
            for character in flat {
                if character.unicodeScalars.count <= Self.maxScalarsPerCharacter { capped.append(character); continue }
                capped.unicodeScalars.append(contentsOf: character.unicodeScalars.prefix(Self.maxScalarsPerCharacter))
            }
            flat = capped
        }
        let cut = flat.count > limit || truncated
        guard limit > 1, cut else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }

    /// Unicode scalars one kept character may hold (a flag or a family emoji needs up to 7; stacked accents get cut).
    static let maxScalarsPerCharacter = 8
}

extension AgentError {
    /// (Review round) The one refusal for typing into a password, card or one-time-code field, whether the session's
    /// policy or the driver (right before the text goes in) found it.
    nonisolated static var sensitiveField: AgentError {
        AgentError(code: .blocked,
                   message: "Aere never types into password, card or one-time-code fields; ask the user to do it (handoff).",
                   nextStep: "Use handoff so the user can fill this field.")
    }
}
