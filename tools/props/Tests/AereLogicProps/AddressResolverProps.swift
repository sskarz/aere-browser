import Foundation
import Testing
import TearPBT
import TearPBTSwiftTesting
@testable import AereLogic

// Properties of "Aere Browser/Engine/AddressResolver.swift" (symlinked into AereLogic).

/// Odd characters a user (or a paste) could put around or inside "javascript:".
let oddScalars: [String] = [
    "", " ", "\t", "\n", "\r\n", "\u{00A0}", "\u{0085}", "\u{2028}", "\u{2029}", "\u{3000}",
    "\u{200B}", "\u{200D}", "\u{FEFF}", "\u{0000}", "\u{0001}", "\u{001F}", "\u{007F}", "\u{00AD}",
    "\u{0301}", "\u{FE0F}", "\u{180E}",
]

/// Every scalar with the Unicode White_Space property, plus whitespace with a combining mark attached.
let whitespaceChunks: [String] = [
    " ", "\t", "\n", "\u{0B}", "\u{0C}", "\r", "\r\n", "\u{0085}", "\u{00A0}", "\u{1680}",
    "\u{2000}", "\u{2001}", "\u{2002}", "\u{2003}", "\u{2004}", "\u{2005}", "\u{2006}", "\u{2007}",
    "\u{2008}", "\u{2009}", "\u{200A}", "\u{2028}", "\u{2029}", "\u{202F}", "\u{205F}", "\u{3000}",
    " \u{0301}", "\u{00A0}\u{0301}", "\t\u{0308}", " \u{200D}",
]

func escaped(_ text: String) -> String {
    text.unicodeScalars.map { $0.value >= 0x20 && $0.value < 0x7F ? String($0) : "\\u{\(String($0.value, radix: 16))}" }.joined()
}

struct JSInput: Sendable, CustomStringConvertible {
    let text: String
    var description: String { escaped(text) }

    static let gen = Gen.record { d in
        let lead = try d.draw(Gen.array(Gen.constantFrom(oddScalars), maxLength: 3)).joined()
        let flips = try d.draw(Gen.array(Gen.bool(), minLength: 10, maxLength: 10))
        let word = zip("javascript", flips).map { $1 ? String($0).uppercased() : String($0) }.joined()
        let afterColon = try d.draw(Gen.constantFrom(oddScalars))
        let slashes = try d.draw(Gen.constantFrom(["", "/", "//", "///", "\\\\"]))
        let body = try d.draw(Gen.string(maxLength: 12, charset: .unicode))
        let tail = try d.draw(Gen.array(Gen.constantFrom(oddScalars), maxLength: 2)).joined()
        return JSInput(text: lead + word + ":" + afterColon + slashes + "alert(1)" + body + tail)
    }
}

func isJavaScriptURL(_ url: URL) -> Bool {
    if url.scheme?.lowercased() == "javascript" { return true }
    // How WebKit's WHATWG parser would read it: strip leading C0/space, drop tab/newline anywhere.
    let s = url.absoluteString.unicodeScalars.drop { $0.value <= 0x20 }.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" }
    var view = String.UnicodeScalarView()
    view.append(contentsOf: s)
    return String(view).lowercased().hasPrefix("javascript:")
}

@Test(.tearProperty(maxRuns: 5000))
func javascriptNeverBecomesAnAddress() throws {
    try checkProperty(JSInput.gen) { cx, input in
        let url = AddressResolver.url(from: input.text)
        cx.collect(url == nil ? "nil" : "url:\(url!.scheme ?? "?")")
        if let url { try cx.assert(!isJavaScriptURL(url), "javascript URL \(url.absoluteString) from \(input)") }
    }
}

@Test(.tearProperty(maxRuns: 5000))
func arbitraryUnicodeNeverYieldsJavascript() throws {
    try checkProperty(Gen.string(maxLength: 40, charset: .unicode)) { cx, text in
        if let url = AddressResolver.url(from: text) {
            try cx.assert(!isJavaScriptURL(url), "javascript URL from arbitrary input \(escaped(text))")
        }
    }
}

struct InnerWS: Sendable {
    let left: String, ws: String, right: String
    static let gen = Gen.record { d in
        InnerWS(
            left: try d.draw(Gen.string(minLength: 1, maxLength: 12, charset: .asciiPrintable)),
            ws: try d.draw(Gen.constantFrom(whitespaceChunks)),
            right: try d.draw(Gen.string(minLength: 1, maxLength: 12, charset: .asciiPrintable))
        )
    }
}

@Test(.tearProperty(maxRuns: 5000))
func innerWhitespaceIsAlwaysASearch() throws {
    try checkProperty(InnerWS.gen) { cx, v in
        // Only meaningful when both sides keep something after trimming.
        try assume(!v.left.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        try assume(!v.right.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let input = v.left + v.ws + v.right
        let url = AddressResolver.url(from: input)
        try cx.assert(url == nil, "inner whitespace gave \(url?.absoluteString ?? "nil") for \(escaped(input))")
    }
}

/// Decodes the q parameter the way a search engine does (application/x-www-form-urlencoded).
func decodedQ(_ url: URL) -> String? {
    guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery else { return nil }
    for pair in query.split(separator: "&", omittingEmptySubsequences: false) where pair.hasPrefix("q=") {
        return String(pair.dropFirst(2)).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
    return nil
}

@Test(.tearProperty(maxRuns: 5000))
func searchQueryRoundTrips() throws {
    let gen = Gen.oneOf([
        Gen.string(maxLength: 30, charset: .unicode),
        Gen.string(maxLength: 30, charset: .asciiPrintable),
        Gen.array(Gen.constantFrom(["+", "%", "%20", "%2B", "&", "=", "#", "?", "/", " ", "a", "é", "%s", "\u{0301}", "\u{0000}", ";"]), maxLength: 8).map { $0.joined() },
    ])
    try checkProperty(gen) { cx, query in
        let url = AddressResolver.searchURL(for: query)
        try cx.assert(url != nil, "searchURL returned nil for \(escaped(query))")
        let expected = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let got = decodedQ(url!)
        try cx.assert(got == expected, "q decoded to \(got.map(escaped) ?? "nil"), expected \(escaped(expected)) (url \(url!.absoluteString))")
    }
}

// Sanity check that the harness catches a planted bug: a case-sensitive javascript: check.
@Test(.tearProperty(maxRuns: 2000))
func plantedBugIsFound() throws {
    func buggyBlocks(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("javascript:") }
    withKnownIssue {
        try checkProperty(JSInput.gen) { cx, input in
            let t = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isJS = t.lowercased().hasPrefix("javascript:")
            try cx.assert(!isJS || buggyBlocks(input.text), "case-sensitive check missed \(input)")
        }
    }
}
