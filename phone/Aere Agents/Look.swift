//
//  Look.swift
//  Aere Agents
//
//  Aere's paper and ink on a phone. The colors are in Assets.xcassets, light and dark.
//

import AerePhoneKit
import Foundation
import SwiftUI

extension Font {
    static let display = Font.system(.largeTitle, design: .serif, weight: .bold).italic()
    static let headline2 = Font.system(.title2, design: .serif, weight: .bold).italic()
    static let digits = Font.system(size: 30, weight: .bold, design: .serif)
    static let code = Font.system(.subheadline, design: .monospaced, weight: .medium)
    static let small = Font.system(.footnote, design: .rounded, weight: .semibold)
}

extension Shape where Self == UnevenRoundedRectangle {
    /// Four corners that differ a little, as drawn by hand.
    static func drawn(_ size: CGFloat = 18) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: size, bottomLeadingRadius: size - 2, bottomTrailingRadius: size + 1, topTrailingRadius: size - 1, style: .continuous)
    }
}

extension View {
    func paperCard(_ line: Color = .ink, width: CGFloat = 2, corner: CGFloat = 18) -> some View {
        background(Color.card, in: .drawn(corner)).overlay { UnevenRoundedRectangle.drawn(corner).strokeBorder(line, lineWidth: width) }
    }

    /// A page's paper, also behind the bar above it.
    func onPaper(_ color: Color = .paper) -> some View {
        background(color.ignoresSafeArea()).toolbarBackground(color, for: .navigationBar)
    }

    func soft() -> some View { foregroundStyle(Color.inkSoft) }
}

struct InkButton: ButtonStyle {
    var isPrimary = false
    var isWide = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded, weight: .bold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, isWide ? 14 : 9)
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: 44)
            .foregroundStyle(isPrimary ? Color.card : Color.ink)
            .background(isPrimary ? Color.ink : Color.card, in: .drawn(14))
            .overlay { UnevenRoundedRectangle.drawn(14).strokeBorder(Color.ink, lineWidth: 1.8) }
            .contentShape(.rect)
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.65 : 1)
    }
}

extension ButtonStyle where Self == InkButton {
    static var ink: InkButton { InkButton() }
    static var inkPrimary: InkButton { InkButton(isPrimary: true) }
    static var inkSmall: InkButton { InkButton(isWide: false) }
}

/// The buttons at the bottom of a page, where a thumb is.
struct BottomBar<Content: View>: View {
    var color: Color = .paper
    @ViewBuilder var content: Content
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        // On its side a phone has no room for buttons on top of each other, least of all above a keyboard.
        let layout = height == .compact ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
        layout { content }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(color)
    }
}

/// A project's icon: one of Aere's stamps, or a picture. `stored`: as `RemoteProject.icon` has it.
struct ProjectMark: View {
    let stored: String?
    var side: CGFloat = 26

    var body: some View {
        Group {
            if let picture {
                Image(uiImage: picture).resizable().scaledToFill()
            } else {
                Image(systemName: symbol).font(.system(size: side * 0.52, weight: .bold)).foregroundStyle(Color(name))
                    .frame(width: side, height: side).background(Color.card)
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: side * 0.3))
        .overlay { RoundedRectangle(cornerRadius: side * 0.3).strokeBorder(Color.ink, lineWidth: 1.5) }
        .accessibilityHidden(true)
    }

    private var parts: [String] { (stored ?? "").split(separator: "\n", maxSplits: 1).map(String.init) }
    private var stamp: [String] { (parts.first ?? "").split(separator: ":").map(String.init) }

    private var picture: UIImage? {
        guard parts.first == "picture", parts.count == 2, let data = Data(base64Encoded: parts[1]) else { return nil }
        return UIImage(data: data)
    }

    private var symbol: String {
        let symbols = ["star": "star.fill", "rocket": "paperplane.fill", "leaf": "leaf.fill", "bolt": "bolt.fill", "heart": "heart.fill", "flag": "flag.fill",
                       "book": "book.fill", "pencil": "pencil", "flask": "flask.fill", "globe": "globe", "moon": "moon.fill", "spiral": "hurricane"]
        return stamp.count == 3 ? symbols[stamp[1]] ?? "star.fill" : "star.fill"
    }

    private var name: ColorResource {
        switch stamp.last {
        case "red": .stampRed
        case "blue": .stampBlue
        case "moss": .stampMoss
        case "ochre": .stampOchre
        case "plum": .stampPlum
        default: .ink
        }
    }
}

/// Nothing to show, and why.
struct GoneView: View {
    let text: String
    var body: some View {
        Text(text).multilineTextAlignment(.center).soft().padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity).onPaper()
    }
}

/// "Can't reach Mac mini", with what to do about it.
struct TroubleView: View {
    let text: PhoneTroubleText
    let again: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.title).font(.headline)
            Text(text.detail).font(.subheadline).soft()
            switch text.help {
            case .tryAgain: Button("Try Again", action: again).buttonStyle(.inkSmall)
            case .setUp: Button("Scan a New Code") { app.sheet = .setUp }.buttonStyle(.inkSmall)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard(.line)
    }
}
