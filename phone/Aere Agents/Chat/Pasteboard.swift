//
//  Pasteboard.swift
//  Aere Agents
//
//  (iPhone, 2026-12-31) What the message box sees on the pasteboard, and what copying a picture puts there.
//

import AerePhoneKit
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

extension PhoneClipboard {
    /// What is there now, with the image types UIKit knows as `UTType.image`. Read only when the person pastes.
    @MainActor static func current() -> PhoneClipboard {
        let board = UIPasteboard.general
        var items = board.itemProviders.map { provider -> PhoneClipboard.Item in
            var types = provider.registeredTypeIdentifiers
            if types.contains(where: { UTType($0)?.conforms(to: .image) == true }) || provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                types.append(UTType.image.identifier)
            }
            return PhoneClipboard.Item(types: types)
        }
        if board.hasImages, !items.contains(where: { $0.types.contains(where: PhoneClipboard.isImage) }) {
            items.append(PhoneClipboard.Item(types: [UTType.image.identifier]))
        }
        let hasPictures = items.contains { $0.types.contains(where: PhoneClipboard.isImage) }
        let words = hasPictures ? nil : board.hasStrings ? board.string : board.hasURLs ? board.url?.absoluteString : nil
        return PhoneClipboard(items: items, text: words)
    }

    /// Whether Paste should be offered. Only pasteboard metadata is read, so no paste banner comes before a press.
    @MainActor static func hasAnything() -> Bool {
        let board = UIPasteboard.general
        if board.hasImages || board.hasStrings || board.hasURLs { return true }
        return board.itemProviders.contains { provider in
            provider.registeredTypeIdentifiers.contains(where: PhoneClipboard.isImage)
                || provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
    }
}

/// Puts a picture on the pasteboard as it was encoded: a GIF stays moving, a HEIC stays a HEIC, a PNG keeps its alpha.
nonisolated enum ImageCopy {
    /// Reads the file off the main actor, then writes the pasteboard on it. False when there was no picture to copy.
    static func copy(from url: URL, type: String? = nil) async -> Bool {
        let found = await Task.detached(priority: .userInitiated) { () -> (data: Data, uti: String)? in
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            return Self.prepared(data, type: type)
        }.value
        guard let found else { return false }
        return await Self.put(found.data, type: found.uti)
    }

    static func copy(_ data: Data, type: String? = nil) async -> Bool {
        let found = await Task.detached(priority: .userInitiated) { () -> (data: Data, uti: String)? in
            Self.prepared(data, type: type)
        }.value
        guard let found else { return false }
        return await Self.put(found.data, type: found.uti)
    }

    /// The picture's own type and bytes, without re-encoding it. Nil when the data is not a picture.
    private static func prepared(_ data: Data, type: String?) -> (data: Data, uti: String)? {
        guard !data.isEmpty else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let uti = CGImageSourceGetType(source) as String?, UTType(uti)?.conforms(to: .image) == true {
            return (data, uti)
        }
        if let type, let uti = UTType(mimeType: type) ?? UTType(filenameExtension: type), uti.conforms(to: .image) {
            return (data, uti.identifier)
        }
        return nil
    }

    @MainActor private static func put(_ data: Data, type: String) -> Bool {
        UIPasteboard.general.setItems([[type: data]])
        return true
    }
}
