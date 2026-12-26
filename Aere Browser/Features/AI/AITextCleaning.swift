//
//  AITextCleaning.swift
//  Aere Browser
//
//  (M16c) How much of a page the AI features read, and what is taken out of any text on its way to the model or back
//  (`AIPageText.swift` reads the page). The iPhone's browser uses this file too, in its screens and in BrowserKit.
//

import Foundation

nonisolated enum AIPageTextExtraction {
    /// The most characters of a page the AI features keep.
    static let maxCharacters = 200_000
    /// A page with less text than this has nothing to summarise or ask about.
    static let minimumCharacters = 40

    // MARK: Cleaning

    /// `raw` without control / format / bidi characters, with each line's spaces collapsed and blank lines removed,
    /// cut at `maxCharacters` (at a line end when it can).
    static func clean(_ raw: String, maxCharacters: Int = AIPageTextExtraction.maxCharacters) -> (text: String, capped: Bool) {
        var lines: [String] = []
        var total = 0
        var capped = false
        for piece in raw.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            var line = cleanLine(String(piece), maxLength: Int.max)
            guard !line.isEmpty else { continue }
            if total + line.count + 1 > maxCharacters {
                capped = true
                let room = maxCharacters - total - 1
                if room > 200 { line = String(line.prefix(room)); lines.append(line) }
                break
            }
            lines.append(line)
            total += line.count + 1
        }
        return (lines.joined(separator: "\n"), capped)
    }

    /// One line: no control, format (zero-width, bidi), line or paragraph separators; runs of spaces become one.
    static func cleanLine(_ text: String, maxLength: Int) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for original in text.unicodeScalars {
            let scalar: Unicode.Scalar = (original == "\t" || original == "\n" || original == "\r") ? " " : original
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                continue
            case .spaceSeparator:
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            default:
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        var result = String(scalars).trimmingCharacters(in: .whitespaces)
        if result.count > maxLength { result = String(result.prefix(maxLength)).trimmingCharacters(in: .whitespaces) }
        return result
    }
}
