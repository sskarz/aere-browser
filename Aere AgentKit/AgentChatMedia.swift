//
//  AgentChatMedia.swift
//  AereAgentKit
//
//  (Media in chats, 2026-12-25) A picture, video or sound an agent hands over: as content of its answer or of a tool's
//  result (ACP `image`, `audio`, `resource_link` and `resource` blocks, the same blocks in Codex's MCP results), or as
//  Codex's own picture items. Until now the clients read only text and dropped the rest.
//  docs/features/chat-media.md
//

#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation

nonisolated public struct AgentChatMedia: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case data(Data)
        /// An absolute path on this Mac.
        case file(String)
        /// An https address.
        case web(String)
    }

    public var source: Source
    public var type: AgentMediaType
    /// What it is, in the agent's words or the file's name (one line).
    public var name: String?
    /// The bytes' hash, made where they were decoded (that is off the main thread).
    public private(set) var digest: String?

    public static func == (a: AgentChatMedia, b: AgentChatMedia) -> Bool { a.source == b.source && a.type == b.type && a.name == b.name }

    public init(source: Source, type: AgentMediaType, name: String? = nil) {
        self.source = source
        self.type = type
        self.name = name
    }

    /// Of one tool call.
    public static let maxPerCall = 8
    public static let maxBytes = 32 * 1024 * 1024

    /// One content block; nil when it is text or anything else that isn't media.
    static func block(_ value: Any?) -> AgentChatMedia? {
        guard let block = value as? [String: Any] else { return nil }
        let mime = block["mimeType"] as? String
        switch block["type"] as? String {
        case "image", "audio":
            if let encoded = block["data"] as? String, !encoded.isEmpty { return data(encoded, mime: mime, name: name(block["uri"])) }
            return address(block["uri"], mime: mime, name: nil)
        case "resource_link":
            return address(block["uri"], mime: mime, name: block["name"] as? String)
        case "resource":
            guard let resource = block["resource"] as? [String: Any], let encoded = resource["blob"] as? String else { return nil }
            return data(encoded, mime: resource["mimeType"] as? String, name: name(resource["uri"]))
        case "inputImage", "inputAudio":  // (Codex's dynamic tools: an address, or a data: one)
            guard let url = (block["imageUrl"] as? String) ?? (block["audioUrl"] as? String) else { return nil }
            return dataAddress(url) ?? address(url, mime: nil, name: nil)
        default:
            return nil
        }
    }

    static func blocks(_ values: [Any]) -> [AgentChatMedia] { Array(values.lazy.compactMap(block).prefix(maxPerCall)) }

    /// Codex's `imageGeneration` (the picture itself, or where it saved it) and `imageView` (the picture it looked at).
    static func codexItem(_ item: [String: Any]) -> AgentChatMedia? {
        switch item["type"] as? String {
        case "imageGeneration":
            let words = (item["revisedPrompt"] as? String).map { String(AgentChatText.line($0).prefix(120)) }
            if let encoded = item["result"] as? String, !encoded.isEmpty, let made = data(encoded, mime: "image/png", name: words) { return made }
            return address(item["savedPath"], mime: nil, name: words)
        case "imageView":
            return address(item["path"], mime: nil, name: nil)
        default:
            return nil
        }
    }

    /// "data:image/png;base64,…"
    public static func dataAddress(_ url: String) -> AgentChatMedia? {
        guard url.prefix(5).lowercased() == "data:", let comma = url.firstIndex(of: ",") else { return nil }
        let head = url[url.index(url.startIndex, offsetBy: 5)..<comma].lowercased().split(separator: ";")
        guard head.last == "base64", let mime = head.first else { return nil }
        return data(String(url[url.index(after: comma)...]), mime: String(mime), name: nil)
    }

    /// Nil where nobody keeps the bytes (the Linux host).
    public static func digest(of data: Data) -> String? {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        #else
        return nil
        #endif
    }

    private static func data(_ encoded: String, mime: String?, name: String?) -> AgentChatMedia? {
        guard encoded.utf8.count <= maxBytes / 3 * 4 + 4, let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters), !data.isEmpty,
              // (What the bytes are counts more than what they are said to be.)
              let type = AgentMediaType.sniffed(data) ?? AgentMediaType(mime: mime ?? "") else { return nil }
        var media = AgentChatMedia(source: .data(data), type: type, name: name)
        media.digest = digest(of: data)
        return media
    }

    /// A file's path or `file:` address, or an https one, of something that is media by its type or its name.
    private static func address(_ value: Any?, mime: String?, name given: String?) -> AgentChatMedia? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= 4096 else { return nil }
        let source: Source, path: String
        if text.hasPrefix("/") {
            (source, path) = (.file(text), text)
        } else {
            guard let url = URL(string: text) else { return nil }
            path = url.path
            switch url.scheme?.lowercased() {
            case "file" where !path.isEmpty: source = .file(path)
            case "https": source = .web(text)
            default: return nil
            }
        }
        guard let type = AgentMediaType(mime: mime ?? "") ?? AgentMediaType(fileName: path) else { return nil }
        return AgentChatMedia(source: source, type: type, name: given.map { AgentChatText.line($0) } ?? name(text))
    }

    private static func name(_ uri: Any?) -> String? {
        guard let uri = uri as? String else { return nil }
        let last = AgentChatText.line(((uri.removingPercentEncoding ?? uri) as NSString).lastPathComponent)
        return last.isEmpty ? nil : String(last.prefix(120))
    }
}
