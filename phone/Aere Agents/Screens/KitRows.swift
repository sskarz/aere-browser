//
//  KitRows.swift
//  Aere Agents
//
//  What a list of plugins and skills is made of, for an agent (`PluginsScreen`) and for a project (`ProjectKitScreen`): a heading, a card, and rows
//  with a picture, a name and a switch, as on the Mac.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

/// A heading and its rows, with a line between them. Nothing without rows.
struct KitGroup<Item: Identifiable, Row: View>: View {
    let title: String
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.leading, 6).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        VStack(spacing: 0) {
                            if item.id != items.first?.id { Rectangle().fill(Color.line).frame(height: 1.5) }
                            row(item).padding(.horizontal, 12)
                        }
                        .transition(.opacity)
                    }
                }
                .background { RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.card).strokeBorder(Color.line, lineWidth: 2) }
            }
            .padding(.top, 22)
            .transition(.opacity)
        }
    }
}

/// The picture and the words of a row, and what stands at its end.
struct KitRow<Below: View, End: View>: View {
    let link: PhoneLink
    let picture: RemoteKitPicture
    let name: String
    var isDim = false
    @ViewBuilder let below: Below
    @ViewBuilder let end: End
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                KitPicture(picture: picture, name: name, loaded: picture.key.flatMap { link.kitPictures[$0] }).opacity(isDim ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).bold().lineLimit(2).foregroundStyle(isDim ? Color.inkSoft : .ink)
                    below
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) { end }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 58)
        .contentShape(.rect)
        .animation(.fade, value: isDim)
    }
}

/// A plugin's own picture on a tile, the first letter of its name, or a drawing of what it is.
struct KitPicture: View {
    let picture: RemoteKitPicture
    let name: String
    /// Nil: there is none, or it hasn't come yet.
    let loaded: PhoneKitPicture?
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 34
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
        ZStack {
            if let loaded, let key = picture.key, let image = Self.image(loaded, key) {
                Color.white
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit().padding(loaded.isWhole ? 0 : side * 0.17).transition(.opacity)
            } else if picture.drawing == .letter {
                tint
                Text(verbatim: name.prefix(1).uppercased()).font(.system(size: side * 0.5, weight: .bold, design: .serif)).foregroundStyle(Color.ink)
            } else {
                Color.ink.opacity(0.07)
                PenDrawing(data: icon.rawValue, box: CGSize(width: 24, height: 24)).stroke(Color.ink, style: .init(lineWidth: side * 0.052, lineCap: .round, lineJoin: .round)).padding(side * 0.18)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.line, lineWidth: 1) }
        .animation(.fade, value: loaded == nil)
        .accessibilityHidden(true)
    }

    private var icon: PenIcon {
        switch picture.drawing {
        case .skill: .reader
        case .command: .terminal
        case .helper: .helper
        case .plug, .letter: .plug
        }
    }

    /// The colors and the choice among them are the Mac's (`ProjectPluginPicture`): the same plugin looks the same on both.
    private static let tints: [(light: UInt32, dark: UInt32)] = [(0xF3DED8, 0x4A2F2A), (0xDCE4F5, 0x2B3756), (0xDDEBDD, 0x2A4232), (0xF4E8CC, 0x4A3F24), (0xE8DEF0, 0x3E3050)]
    private var tint: Color {
        var seed: UInt64 = 0xCBF29CE484222325
        for byte in name.utf8 { seed = (seed ^ UInt64(byte)) &* 0x100000001B3 }
        let pair = Self.tints[Int(seed & 0x7FFF_FFFF) % Self.tints.count], hex = scheme == .dark ? pair.dark : pair.light
        return Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// Read once.
    private static let images = NSCache<NSString, UIImage>()
    private static func image(_ loaded: PhoneKitPicture, _ key: String) -> UIImage? {
        if let known = images.object(forKey: key as NSString) { return known }
        guard let image = UIImage(data: loaded.data) else { return nil }
        images.setObject(image, forKey: key as NSString)
        return image
    }
}

/// One line below a name.
struct KitLine: View {
    let text: String
    var isProblem = false
    var body: some View { if !text.isEmpty { Text(verbatim: text).font(.subheadline).foregroundStyle(isProblem ? Color.signal : .inkSoft).lineLimit(isProblem ? 3 : 1) } }
}

/// Its name is beside it already.
struct KitSwitch: View {
    let name: String
    let isOn: Bool
    let set: (Bool) -> Void
    var body: some View { Toggle(isOn: Binding { isOn } set: { set($0) }) { Text(verbatim: name) }.labelsHidden() }
}
