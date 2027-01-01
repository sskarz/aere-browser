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
    /// What is there now, with the image types UIKit knows as `UTType.image`.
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
        let words = board.hasStrings ? board.string : board.hasURLs ? board.url?.absoluteString : nil
        return PhoneClipboard(items: items, text: words)
    }
}

/// Puts a picture on the pasteboard: a moving GIF as itself, anything else as the `UIImage` (PNG and JPEG).
enum ImageCopy {
    @MainActor static func copy(from url: URL) { if let data = try? Data(contentsOf: url) { copy(data) } }

    @MainActor static func copy(_ data: Data) {
        guard let image = UIImage(data: data) else { return }
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) as String?, type == UTType.gif.identifier {
            UIPasteboard.general.setItems([[type: data]], options: [.localOnly: true])
        } else {
            UIPasteboard.general.image = image
        }
    }
}
