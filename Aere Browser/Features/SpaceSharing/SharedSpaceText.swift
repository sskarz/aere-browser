//
//  SharedSpaceText.swift
//  Aere Browser
//
//  Names and addresses that come from somewhere else (a shared Space, iCloud), made safe to show and open.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

nonisolated enum SharedSpaceLimits {
    static let maxFileBytes = 2 * 1024 * 1024
    static let maxTabs = 500
    /// A folder inside a folder is the deepest nesting kept.
    static let maxFolderDepth = 2
    static let maxTitle = 300
    /// A Space's or folder's name (`Workspace.maxNameLength`).
    static let maxName = 60
    static let maxURL = 4096
    static let format = "aere-space"
    static let version = 1
}

nonisolated enum SharedSpaceText {
    /// One line without control characters and invisible direction marks (a right-to-left override in a title would
    /// reorder the text around it), at most `limit` characters.
    static func line(_ text: String, limit: Int = SharedSpaceLimits.maxTitle) -> String {
        cut(cleaned(text), limit, bytes: limit * mostBytes)
    }

    /// What a letter takes at most, on average: a family of four as an emoji is one letter and takes 25.
    static let mostBytes = 30
    /// Hundreds of accents on one letter are still one letter: counting letters alone, a name could be of any size.
    static func cut(_ text: String, _ limit: Int = .max, bytes: Int) -> String {
        if text.utf8.count <= bytes { return limit == .max ? text : String(text.prefix(limit)) }
        var end = text.startIndex, letters = 0, size = 0
        while end < text.endIndex, letters < limit {
            let next = text.index(after: end)
            size += text.utf8.distance(from: end, to: next)
            if size > bytes { break }
            (end, letters) = (next, letters + 1)
        }
        return String(text[..<end])
    }

    /// An address a shared document may hold: http / https with a host, at most 4096 characters, no control characters
    /// or spaces, credentials dropped. nil otherwise.
    static func address(_ text: String) -> URL? {
        guard text.utf8.count <= SharedSpaceLimits.maxURL,
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0 == " " }),
              var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty else { return nil }
        parts.user = nil
        parts.password = nil
        parts.scheme = scheme
        return parts.url
    }

    /// Without control characters and invisible direction marks, on one line, trimmed. The joiner that holds an emoji sequence
    /// together stays.
    static func cleaned(_ name: String) -> String {
        let kept = name.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x200D, 0x09, 0x0A, 0x0D: return true  // (tabs and line breaks become spaces below)
            case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0x061C, 0xFEFF: return false
            default: return scalar.properties.generalCategory != .control
            }
        }
        var cleaned = String(String.UnicodeScalarView(kept))
            .replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        while cleaned.contains("  ") { cleaned = cleaned.replacingOccurrences(of: "  ", with: " ") }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
