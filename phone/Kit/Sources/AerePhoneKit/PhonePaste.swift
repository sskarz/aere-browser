//
//  PhonePaste.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-31) What a paste into a message does: pictures attach, with no trailing URL or alt words; anything else pastes as text.
//

import Foundation

/// What a pasteboard offers, without UIKit.
public nonisolated struct PhoneClipboard: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        /// Type identifiers it offers, such as `public.png` or `public.url`.
        public var types: [String]
        /// Plain words it carries, if any.
        public var text: String?

        public init(types: [String], text: String? = nil) {
            (self.types, self.text) = (types, text)
        }
    }

    public enum Paste: Equatable, Sendable {
        /// The items that are pictures, in order.
        case images([Int])
        case text(String)
        case empty
    }

    public var items: [Item]
    public var text: String?

    public init(items: [Item] = [], text: String? = nil) {
        (self.items, self.text) = (items, text)
    }

    /// A picture wins over the URL or words that travel with it (copied from Safari, Photos or a screenshot).
    public var paste: Paste {
        let pictures = items.indices.filter { items[$0].types.contains(where: Self.isImage) }
        if !pictures.isEmpty { return .images(pictures) }
        let words = text.flatMap { $0.isEmpty ? nil : $0 } ?? items.compactMap(\.text).first { !$0.isEmpty }
        return words.map(Paste.text) ?? .empty
    }

    /// Type identifiers a pasteboard puts a picture under: its own, or `UTType.image` (`public.image`).
    public static func isImage(_ type: String) -> Bool { imageTypes.contains(type.lowercased()) }

    private static let imageTypes: Set<String> = [
        "public.image", "public.png", "public.jpeg", "public.tiff", "public.heic", "public.heif",
        "public.bmp", "public.icns", "public.svg-image", "public.camera-raw-image", "public.jpeg-2000",
        "com.compuserve.gif", "org.webmproject.webp", "com.microsoft.bmp", "com.adobe.photoshop-image",
        "com.apple.uikit.image", "com.apple.icns", "com.apple.pict",
    ]
}
