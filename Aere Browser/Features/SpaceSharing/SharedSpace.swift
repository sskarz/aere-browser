//
//  SharedSpace.swift
//  Aere Browser
//
//  (2026-12-10) Space sharing without a server: the document a Space (or a pinned folder, or a Split View) is
//  exported as, its three outputs (a self-contained Scribble web page with a hidden JSON payload, Markdown, a list of
//  links) and the strict reader that turns a file back into a document. Nothing here runs anything from a file: the
//  payload is found by a literal scan, decoded as data, cleaned, and counted against hard limits.
//

import Foundation

/// A tab or a folder in a shared document.
nonisolated struct SharedSpaceNode: Equatable, Sendable {
    var title: String
    /// nil for a folder.
    var url: URL?
    var children: [SharedSpaceNode] = []

    var isFolder: Bool { url == nil }

    static func tab(_ title: String, _ url: URL) -> SharedSpaceNode { SharedSpaceNode(title: title, url: url) }
    static func folder(_ title: String, _ children: [SharedSpaceNode]) -> SharedSpaceNode {
        SharedSpaceNode(title: title, url: nil, children: children)
    }
}

nonisolated struct SharedSpaceDocument: Equatable, Sendable {
    enum Kind: String, Sendable { case space, folder, split }

    var kind: Kind = .space
    var name: String
    /// A Space's icon, theme and colour as saved in the store (checked again when a Space is made from them).
    var icon: String?
    var theme: String?
    var color: String?
    /// A Space's pinned tree, or a folder's contents.
    var pinned: [SharedSpaceNode] = []
    /// A Space's Today tabs (one folder level), or a Split View's panes.
    var today: [SharedSpaceNode] = []
    var splitLayout: String?
    /// Links the reader dropped (not http / https, too long, malformed). Always 0 for a document built for export.
    var skipped = 0

    /// Tabs (not folders) anywhere in the document.
    var tabCount: Int { Self.tabs(in: pinned) + Self.tabs(in: today) }
    var folderCount: Int { Self.folders(in: pinned) + Self.folders(in: today) }
    var pinnedTabCount: Int { Self.tabs(in: pinned) }
    var todayTabCount: Int { Self.tabs(in: today) }

    /// Every address, depth first, pinned then Today.
    var allURLs: [URL] { Self.urls(in: pinned) + Self.urls(in: today) }

    /// The document cut to the first `limit` entries (folders count, as the reader counts them), pinned then Today, and
    /// how many tabs were left out: a larger file would be refused by `SharedSpaceCodec.decode`.
    func capped(to limit: Int = SharedSpaceLimits.maxTabs) -> (document: SharedSpaceDocument, droppedTabs: Int) {
        var remaining = limit
        var dropped = 0
        func trim(_ nodes: [SharedSpaceNode]) -> [SharedSpaceNode] {
            var kept: [SharedSpaceNode] = []
            for var node in nodes {
                guard remaining > 0 else {
                    dropped += node.isFolder ? Self.tabs(in: node.children) : 1
                    continue
                }
                remaining -= 1
                if node.isFolder { node.children = trim(node.children) }
                kept.append(node)
            }
            return kept
        }
        var copy = self
        copy.pinned = trim(pinned)
        copy.today = trim(today)
        return (copy, dropped)
    }

    private static func tabs(in nodes: [SharedSpaceNode]) -> Int {
        nodes.reduce(0) { $0 + ($1.isFolder ? tabs(in: $1.children) : 1) }
    }

    private static func folders(in nodes: [SharedSpaceNode]) -> Int {
        nodes.reduce(0) { $0 + ($1.isFolder ? 1 + folders(in: $1.children) : 0) }
    }

    private static func urls(in nodes: [SharedSpaceNode]) -> [URL] {
        nodes.flatMap { $0.isFolder ? urls(in: $0.children) : [$0.url].compactMap { $0 } }
    }
}

nonisolated enum SharedSpaceError: Error, Equatable, Sendable {
    case unreadable
    case tooLarge
    case noPayload
    case badPayload
    case wrongFormat
    case unsupportedVersion
    case tooManyTabs
    case tooDeep

    var message: String {
        switch self {
        case .unreadable: "That file couldn't be read."
        case .tooLarge: "That file is too large to be a shared Space."
        case .noPayload: "That page isn't a Space shared from Aere."
        case .badPayload: "The shared Space in that file is damaged."
        case .wrongFormat: "That file isn't a shared Space."
        case .unsupportedVersion: "That shared Space was made by a newer version of Aere."
        case .tooManyTabs: "That shared Space has too many tabs (the limit is \(SharedSpaceLimits.maxTabs))."
        case .tooDeep: "That shared Space has folders nested too deeply."
        }
    }
}

nonisolated enum SharedSpaceLimits {
    static let maxFileBytes = 2 * 1024 * 1024
    static let maxTabs = 500
    /// A folder inside a folder is the deepest nesting kept.
    static let maxFolderDepth = 2
    static let maxTitle = 300
    static let maxURL = 4096
    static let format = "aere-space"
    static let version = 1
}

// MARK: - Cleaning

nonisolated enum SharedSpaceText {
    /// One line without control characters and invisible direction marks (a right-to-left override in a title would
    /// reorder the text around it), at most `limit` characters.
    static func line(_ text: String, limit: Int = SharedSpaceLimits.maxTitle) -> String {
        String(Workspace.cleanedName(text).prefix(limit))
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
}

// MARK: - Payload (JSON)

nonisolated enum SharedSpaceCodec {
    static let tagOpen = #"<script type="application/json" id="aere-shared-space">"#
    static let tagClose = "</script>"

    // MARK: Writing

    static func jsonObject(_ document: SharedSpaceDocument) -> [String: Any] {
        func node(_ entry: SharedSpaceNode) -> [String: Any] {
            if let url = entry.url { return ["title": entry.title, "url": url.absoluteString] }
            return ["title": entry.title, "children": entry.children.map(node)]
        }
        var object: [String: Any] = [
            "format": SharedSpaceLimits.format, "version": SharedSpaceLimits.version, "kind": document.kind.rawValue,
            "name": document.name, "pinned": document.pinned.map(node), "today": document.today.map(node),
        ]
        if let icon = document.icon { object["icon"] = icon }
        if let theme = document.theme { object["theme"] = theme }
        if let color = document.color { object["color"] = color }
        if let layout = document.splitLayout { object["splitLayout"] = layout }
        return object
    }

    /// The JSON text, safe inside a `<script>` element: `<`, `>`, `&` and the two line separators become \u escapes
    /// (every one of them can only occur inside a string, where the escape means the same character).
    static func payloadText(_ document: SharedSpaceDocument) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: jsonObject(document),
                                                options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        var text = String(decoding: data, as: UTF8.self)
        for (raw, escaped) in [("<", "\\u003c"), (">", "\\u003e"), ("&", "\\u0026"), ("\u{2028}", "\\u2028"),
                               ("\u{2029}", "\\u2029")] {
            text = text.replacingOccurrences(of: raw, with: escaped)
        }
        return text
    }

    // MARK: Reading

    /// The payload text of an exported page: what lies between the literal opening tag and the next `</script>`. No
    /// HTML parsing; a page whose tag differs in any way has no payload.
    static func extractPayload(from bytes: Data) -> String? {
        let text = String(decoding: bytes, as: UTF8.self)
        guard let open = text.range(of: tagOpen),
              let close = text.range(of: tagClose, range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }

    static func decode(payload: String) throws -> SharedSpaceDocument {
        guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            throw SharedSpaceError.badPayload
        }
        guard object["format"] as? String == SharedSpaceLimits.format else { throw SharedSpaceError.wrongFormat }
        guard let version = object["version"] as? Int, version >= 1 else { throw SharedSpaceError.badPayload }
        guard version <= SharedSpaceLimits.version else { throw SharedSpaceError.unsupportedVersion }
        guard let rawName = object["name"] as? String else { throw SharedSpaceError.badPayload }
        let kind = (object["kind"] as? String).flatMap(SharedSpaceDocument.Kind.init(rawValue:)) ?? .space
        var document = SharedSpaceDocument(kind: kind, name: String(SharedSpaceText.line(rawName).prefix(Workspace.maxNameLength)))
        if document.name.isEmpty { document.name = "Shared Space" }
        document.icon = (object["icon"] as? String).map { SharedSpaceText.line($0, limit: 40) }
        document.theme = (object["theme"] as? String).map { SharedSpaceText.line($0, limit: 20) }
        document.color = (object["color"] as? String).flatMap { $0.utf8.count <= 4096 ? $0 : nil }
        document.splitLayout = (object["splitLayout"] as? String).map { SharedSpaceText.line($0, limit: 20) }

        var seen = 0
        var skipped = 0
        func nodes(_ value: Any?, depth: Int) throws -> [SharedSpaceNode] {
            guard let list = value as? [Any] else { return [] }
            var result: [SharedSpaceNode] = []
            for entry in list {
                seen += 1
                guard seen <= SharedSpaceLimits.maxTabs else { throw SharedSpaceError.tooManyTabs }
                guard let dictionary = entry as? [String: Any] else { skipped += 1; continue }
                let title = SharedSpaceText.line(dictionary["title"] as? String ?? "")
                if dictionary["children"] != nil {
                    guard depth < SharedSpaceLimits.maxFolderDepth else { throw SharedSpaceError.tooDeep }
                    result.append(.folder(title.isEmpty ? "Folder" : title, try nodes(dictionary["children"], depth: depth + 1)))
                } else if let raw = dictionary["url"] as? String, let url = SharedSpaceText.address(raw) {
                    result.append(.tab(title.isEmpty ? (url.host() ?? "Untitled") : title, url))
                } else {
                    skipped += 1
                }
            }
            return result
        }
        document.pinned = try nodes(object["pinned"], depth: 0)
        document.today = try nodes(object["today"], depth: 0)
        document.skipped = skipped
        return document
    }

    /// A whole file: size limits, the payload scan, the strict decode. Blocking: run it off the main actor.
    static func read(file original: URL) throws -> SharedSpaceDocument {
        // A link to a file (Dropbox, a symlinked Downloads folder) reads as the file; a link to a device or a pipe
        // resolves to something that is not a regular file and is refused below.
        let url = original.isFileURL ? original.resolvingSymlinksInPath() : original
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true else { throw SharedSpaceError.unreadable }
        if let size = values.fileSize, size > SharedSpaceLimits.maxFileBytes { throw SharedSpaceError.tooLarge }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw SharedSpaceError.unreadable }
        defer { try? handle.close() }
        // One byte more than the limit: a file that grew after the size check is refused too.
        guard let bytes = try? handle.read(upToCount: SharedSpaceLimits.maxFileBytes + 1) else { throw SharedSpaceError.unreadable }
        if bytes.count > SharedSpaceLimits.maxFileBytes { throw SharedSpaceError.tooLarge }
        guard let payload = extractPayload(from: bytes) else { throw SharedSpaceError.noPayload }
        return try decode(payload: payload)
    }
}

// MARK: - Outputs

nonisolated enum SharedSpaceExport {
    // MARK: Web page

    static func escapeHTML(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }

    /// A self-contained page: no external loads (its policy forbids them), readable with JavaScript off, the list as
    /// real links, the payload in a data block Aere reads back.
    static func html(_ document: SharedSpaceDocument) -> String {
        func list(_ nodes: [SharedSpaceNode]) -> String {
            var out = "<ul>\n"
            for node in nodes {
                if let url = node.url {
                    out += "<li><a href=\"\(escapeHTML(url.absoluteString))\">\(escapeHTML(node.title))</a></li>\n"
                } else {
                    out += "<li class=\"folder\"><span>\(escapeHTML(node.title))</span>\n\(list(node.children))</li>\n"
                }
            }
            return out + "</ul>\n"
        }
        let count = document.tabCount
        let noun: String
        switch document.kind {
        case .space: noun = "Space"
        case .folder: noun = "folder"
        case .split: noun = "Split View"
        }
        let heading = (document.icon.flatMap(emojiOnly).map { $0 + " " } ?? "") + document.name
        var body = "<h1>\(escapeHTML(heading))</h1>\n"
        body += "<p class=\"note\">\(count) link\(count == 1 ? "" : "s") in this shared \(noun). Open this file in Aere Browser to add it as a \(noun).</p>\n"
        if !document.pinned.isEmpty {
            body += "<h2>\(document.kind == .space ? "Pinned" : "Links")</h2>\n" + list(document.pinned)
        }
        if !document.today.isEmpty {
            body += "<h2>\(document.kind == .split ? "Panes" : "Today")</h2>\n" + list(document.today)
        }
        let paper = String(AereTheme.Swatch.paper.light, radix: 16), card = String(AereTheme.Swatch.card.light, radix: 16)
        let ink = String(AereTheme.Swatch.ink.light, radix: 16), secondary = String(AereTheme.Swatch.inkSecondary.light, radix: 16)
        let accent = String(AereTheme.Swatch.accent.light, radix: 16), dots = String(AereTheme.Swatch.dots.light, radix: 16)
        func hex(_ value: String) -> String { "#" + String(repeating: "0", count: max(0, 6 - value.count)) + value }
        let style = """
        html{background:\(hex(paper));background-image:radial-gradient(\(hex(dots)) 1.6px,transparent 1.7px);background-size:18px 18px}
        body{margin:0;padding:40px 20px;color:\(hex(ink));font:16px/1.5 -apple-system,"SF Pro Rounded",system-ui,sans-serif}
        main{max-width:640px;margin:0 auto;background:\(hex(card));border:2px solid \(hex(ink));border-radius:12px;padding:24px 28px;
        box-shadow:5px 5px 0 \(hex(ink));background-clip:padding-box}
        h1{font:italic 600 30px/1.2 "New York",Georgia,serif;margin:0 0 4px;display:inline-block;border-bottom:3px solid \(hex(accent))}
        h2{font-size:13px;letter-spacing:.08em;text-transform:uppercase;color:\(hex(secondary));margin:24px 0 6px}
        .note{color:\(hex(secondary));margin:8px 0 0;font-size:14px}
        ul{list-style:none;margin:0;padding-left:0}ul ul{padding-left:20px;border-left:2px dotted \(hex(secondary));margin-left:6px}
        li{margin:3px 0}a{color:\(hex(ink));text-decoration-color:\(hex(secondary))}a:hover{text-decoration-color:\(hex(accent))}
        .folder>span{font-weight:600}
        """
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <meta name="generator" content="Aere Browser">
        <title>\(escapeHTML(document.name)) - shared from Aere</title>
        <style>
        \(style)
        </style>
        </head>
        <body>
        <main>
        \(body)</main>
        \(SharedSpaceCodec.tagOpen)\(SharedSpaceCodec.payloadText(document))\(SharedSpaceCodec.tagClose)
        </body>
        </html>

        """
    }

    /// The icon as page text: only an emoji is text (a symbol has no character).
    fileprivate static func emojiOnly(_ icon: String) -> String? { icon.hasPrefix(SpaceIconKey.symbolPrefix) ? nil : icon }

    // MARK: Markdown

    static func escapeMarkdown(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\`*_[]()<>#!|{}~".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    static func markdownURL(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
            .replacingOccurrences(of: " ", with: "%20")
    }

    static func markdown(_ document: SharedSpaceDocument) -> String {
        func list(_ nodes: [SharedSpaceNode], indent: Int) -> String {
            let pad = String(repeating: "  ", count: indent)
            var out = ""
            for node in nodes {
                if let url = node.url {
                    out += "\(pad)- [\(escapeMarkdown(node.title))](\(markdownURL(url)))\n"
                } else {
                    out += "\(pad)- \(escapeMarkdown(node.title))\n" + list(node.children, indent: indent + 1)
                }
            }
            return out
        }
        var out = "# \(escapeMarkdown(document.name))\n"
        if !document.pinned.isEmpty { out += "\n## \(document.kind == .space ? "Pinned" : "Links")\n\n" + list(document.pinned, indent: 0) }
        if !document.today.isEmpty { out += "\n## \(document.kind == .split ? "Panes" : "Today")\n\n" + list(document.today, indent: 0) }
        return out
    }

    // MARK: Links

    static func links(_ document: SharedSpaceDocument) -> String {
        document.allURLs.map(\.absoluteString).joined(separator: "\n")
    }
}

/// The prefix `SpaceIcon` stores symbols under (kept here so the nonisolated exporter doesn't touch the main-actor type).
nonisolated enum SpaceIconKey {
    static let symbolPrefix = "sf:"
}
