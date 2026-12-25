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

/// The formats a chat shows.
nonisolated public enum AgentMediaType: String, Sendable, CaseIterable, Codable {
    case png, jpeg, gif, webp, svg, heic, avif, tiff, bmp, ico
    case mp4, mov, webm
    case mp3, m4a, wav, aiff, flac, ogg

    public enum Kind: Sendable { case picture, video, audio }

    public var kind: Kind {
        switch self {
        case .png, .jpeg, .gif, .webp, .svg, .heic, .avif, .tiff, .bmp, .ico: .picture
        case .mp4, .mov, .webm: .video
        case .mp3, .m4a, .wav, .aiff, .flac, .ogg: .audio
        }
    }

    /// The name's ending for a file of this type.
    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

    public init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "jpg", "jpeg", "jpe", "jfif": self = .jpeg
        case "heic", "heif": self = .heic
        case "tif", "tiff": self = .tiff
        case "m4v", "mp4": self = .mp4
        case "mov", "qt": self = .mov
        case "m4a", "aac", "m4b": self = .m4a
        case "aif", "aiff", "aifc": self = .aiff
        case "ogg", "oga", "opus": self = .ogg
        case "wav", "wave": self = .wav
        case "apng": self = .png
        case let other:
            guard let type = Self(rawValue: other) else { return nil }
            self = type
        }
    }

    public init?(fileName: String) { self.init(fileExtension: (fileName as NSString).pathExtension) }

    public init?(mime: String) {
        let plain = mime.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        switch plain {
        case "image/jpeg", "image/jpg", "image/pjpeg": self = .jpeg
        case "image/svg+xml": self = .svg
        case "image/heic", "image/heif": self = .heic
        case "image/apng", "image/x-png": self = .png
        case "image/x-ms-bmp": self = .bmp
        case "image/x-icon", "image/vnd.microsoft.icon": self = .ico
        case "video/quicktime": self = .mov
        case "video/x-m4v": self = .mp4
        case "audio/mpeg": self = .mp3
        case "audio/mp4", "audio/x-m4a", "audio/aac", "audio/aacp": self = .m4a
        case "audio/x-wav", "audio/wave", "audio/vnd.wave": self = .wav
        case "audio/x-aiff": self = .aiff
        case "audio/x-flac": self = .flac
        case "audio/opus", "application/ogg": self = .ogg
        case "audio/webm": self = .webm
        default:
            // "image/png", "video/mp4", "audio/ogg": the word after the slash, when it is that kind.
            let parts = plain.split(separator: "/")
            guard parts.count == 2, let type = Self(rawValue: String(parts[1])),
                  parts[0] == (type.kind == .picture ? "image" : type.kind == .video ? "video" : "audio") else { return nil }
            self = type
        }
    }

    /// By a file's first bytes; nil when they are none of these.
    public static func sniffed(_ data: Data) -> AgentMediaType? {
        let head = [UInt8](data.prefix(512))
        func has(_ bytes: [UInt8], at offset: Int = 0) -> Bool { head.count >= offset + bytes.count && Array(head[offset..<offset + bytes.count]) == bytes }
        func word(_ text: String, at offset: Int = 0) -> Bool { has(Array(text.utf8), at: offset) }
        if has([0x89, 0x50, 0x4E, 0x47]) { return .png }
        if has([0xFF, 0xD8, 0xFF]) { return .jpeg }
        if word("GIF8") { return .gif }
        if word("RIFF"), word("WEBP", at: 8) { return .webp }
        if word("RIFF"), word("WAVE", at: 8) { return .wav }
        if has([0x49, 0x49, 0x2A, 0x00]) || has([0x4D, 0x4D, 0x00, 0x2A]) { return .tiff }
        if word("BM"), has([0, 0, 0, 0], at: 6) { return .bmp }
        if has([0, 0, 1, 0]), head.count > 5, head[5] == 0, head[4] > 0 { return .ico }
        if word("ftyp", at: 4), head.count >= 12 {
            switch String(decoding: head[8..<12], as: UTF8.self) {
            case "heic", "heix", "hevc", "heim", "heis", "mif1", "msf1": return .heic
            case "avif", "avis": return .avif
            case "qt  ": return .mov
            case "M4A ", "M4B ": return .m4a
            default: return .mp4
            }
        }
        if has([0x1A, 0x45, 0xDF, 0xA3]) { return .webm }
        if word("OggS") { return .ogg }
        if word("fLaC") { return .flac }
        if word("FORM"), word("AIF", at: 8) { return .aiff }
        if word("ID3") || (head.count > 1 && head[0] == 0xFF && head[1] & 0xE6 == 0xE2) { return .mp3 }
        if head.count > 1, head[0] == 0xFF, head[1] & 0xF6 == 0xF0 { return .m4a }
        let text = String(decoding: head, as: UTF8.self).drop { $0.isWhitespace || $0 == "\u{FEFF}" }.lowercased()
        if text.hasPrefix("<svg") || (text.hasPrefix("<?xml") || text.hasPrefix("<!--") || text.hasPrefix("<!doctype svg")) && text.contains("<svg") { return .svg }
        return nil
    }
}
