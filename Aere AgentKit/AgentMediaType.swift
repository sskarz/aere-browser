//
//  AgentMediaType.swift
//  AereAgentKit
//
//  (Media in chats, 2026-12-25) The formats a chat shows, on a Mac and on an iPhone (docs/features/chat-media.md).
//

import Foundation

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
