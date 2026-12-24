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
    /// Lighter paper on paper. A `line` only around what is picked, or wrong.
    func paperCard(_ line: Color? = nil, corner: CGFloat = 16) -> some View {
        background(Color.card, in: .drawn(corner)).overlay { if let line { UnevenRoundedRectangle.drawn(corner).strokeBorder(line, lineWidth: 2) } }
    }

    /// Over the page: glass, with enough paper in it that words can be read on anything behind it.
    func floating() -> some View { glassEffect(.regular.tint(Color.card.opacity(0.72)), in: .rect(cornerRadius: Floating.height / 2, style: .continuous)) }

    func findsHomeRoom() -> some View { modifier(HomeRoom()) }

    /// A page's paper, also behind a bar above it.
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
            .background(isPrimary ? Color.ink : Color.line.opacity(0.6), in: .drawn(14))
            .contentShape(.rect)
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.65 : 1)
    }
}

extension ButtonStyle where Self == InkButton {
    static var ink: InkButton { InkButton() }
    static var inkPrimary: InkButton { InkButton(isPrimary: true) }
    static var inkSmall: InkButton { InkButton(isWide: false) }
}

/// Only its word, and as much to press as any button.
struct WordButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.bold().foregroundStyle(Color.ink).frame(minWidth: 44, minHeight: 44).contentShape(.rect).opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
    }
}

extension ButtonStyle where Self == WordButton { static var word: WordButton { WordButton() } }

// MARK: - The bar over a page

enum Floating {
    static let height: CGFloat = 46
    static let widest: CGFloat = 440
    /// From the screen's edge. `room`: what iOS keeps for the line that leads home, which needs less.
    static func below(_ room: CGFloat) -> CGFloat { max(10, room - 14) }
    /// The same for a bar no wider than `widest`. On a closed iPhone Duo on its side the camera is in a corner at the bottom, and the bar beside it.
    static func belowBar(_ room: CGFloat) -> CGFloat { below(min(room, 34)) }
}

/// One line for everything there is to press, over a page that has the whole screen.
struct FloatingBar<Content: View>: View {
    /// The keyboard is up: right above it.
    var isWriting = false
    @ViewBuilder var content: Content
    @Environment(\.isInList) private var isInList
    @Environment(\.homeRoom) private var room

    var body: some View {
        // From where iOS wants it to end: down into the room for the line that leads home.
        let down = isWriting ? -8 : room - (isInList ? Floating.below(room) : Floating.belowBar(room))
        HStack(alignment: .bottom, spacing: 0) { content }
            .frame(minHeight: Floating.height)
            .floating()
            .frame(maxWidth: Floating.widest)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            // A view can't give away more height than it has: the rest of the way it is only drawn lower.
            .padding(.bottom, -min(down, Floating.height))
            .offset(y: max(0, down - Floating.height))
            .frame(maxWidth: .infinity)
    }
}

/// A symbol in it.
struct BarMark: View {
    let symbol: String
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        Image(systemName: symbol).font(.body.weight(.bold)).foregroundStyle(Color.ink).opacity(isEnabled ? 1 : 0.35).frame(width: 48, height: Floating.height).contentShape(.rect)
    }
}

/// Something waits for the person.
struct NeedDot: View {
    var body: some View { Circle().fill(Color.signal).frame(width: 9, height: 9).accessibilityHidden(true) }
}

extension EnvironmentValues {
    /// What iOS keeps free at the bottom of the screen, without the keyboard.
    @Entry var homeRoom: CGFloat = 0
    /// In the list beside a page: its bar goes into the corner of the screen, where a camera can be.
    @Entry var isInList = false
    /// What was picked stands beside its list: there is nowhere to go back to.
    @Entry var hidesBack = false
}

private struct HomeRoom: ViewModifier {
    @State private var room: CGFloat = 0
    func body(content: Content) -> some View {
        content.environment(\.homeRoom, room)
            .background { Color.clear.ignoresSafeArea(.keyboard).onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { room = $0 }.accessibilityHidden(true) }
    }
}

/// What scrolls runs on behind the clock, and fades there so that the clock can be read.
struct ClockFade: View {
    var color: Color = .paper
    var strength = 0.9
    var body: some View {
        Color.clear.frame(height: 6)
            .background { LinearGradient(colors: [color.opacity(strength), color.opacity(0)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: [.top, .horizontal]) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The same where the clock has only a corner of the page.
struct CornerFade: View {
    let row: TopRow
    /// How much of its height, from the top. (It is soft at its end, so it ends a little before.)
    var depth = 1.0
    let color: Color
    var strength = 0.85
    var body: some View {
        RoundedRectangle(cornerRadius: 24).fill(color.opacity(strength)).frame(width: row.taken, height: max(0, depth < 1 ? row.height * depth - 8 : row.height)).blur(radius: 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: row.isLeading ? .topLeading : .topTrailing)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Where the person is, in one small line. `place`: what it is part of.
struct TitleLine<Trailing: View>: View {
    let title: String
    var place = ""
    /// Only where no bar at the bottom has it.
    var hasBack = false
    @ViewBuilder var trailing: Trailing
    @Environment(\.hidesBack) private var hidesBack
    @Environment(\.dismiss) private var dismiss
    @Environment(\.topRow) private var row
    private static var height: CGFloat { 44 }

    var body: some View {
        // Beside the clock, where there is room: as high as that, and the page starts right below it.
        let up = row.map { ($0.height + Self.height) / 2 } ?? 0
        HStack(spacing: 10) {
            if hasBack, !hidesBack { Button { dismiss() } label: { BarMark(symbol: "chevron.left").frame(width: 30) }.buttonStyle(.plain).accessibilityLabel("Back") }
            HStack(spacing: 0) {
                Text(verbatim: title).bold().layoutPriority(1)
                if !place.isEmpty { Text(verbatim: ", \(place)").soft() }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            trailing.buttonStyle(.word)
        }
        .font(.subheadline)
        .padding(.horizontal, 20)
        .padding(row?.isLeading == true ? .leading : .trailing, max(0, (row?.taken ?? 0) - 12))
        .frame(minHeight: Self.height)
        .background(Color.paper.padding(.bottom, row == nil ? 0 : -(up - Self.height)).ignoresSafeArea(edges: [.top, .horizontal]))
        // (A view can't give away more height than it has.)
        .padding(.top, -min(up, Self.height))
        .offset(y: -max(0, up - Self.height))
    }
}

/// Back, in the bar at the bottom.
struct BackMark: View {
    @Environment(\.hidesBack) private var hidesBack
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if !hidesBack { Button { dismiss() } label: { BarMark(symbol: "chevron.left") }.buttonStyle(.plain).accessibilityLabel("Back") }
    }
}

// MARK: - Pages to decide something on

/// The buttons at the bottom of such a page, where a thumb is.
struct BottomBar<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        // On its side a phone has no room for buttons on top of each other, least of all above a keyboard.
        let layout = height == .compact ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
        layout { content }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color.paper)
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
                    .frame(width: side, height: side).background(Color.line.opacity(0.6))
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: side * 0.3))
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, alignment: .leading, spacing: 0) { FloatingBack() }
            .onPaper()
            .toolbar(.hidden, for: .navigationBar)
    }
}

private struct FloatingBack: View {
    @Environment(\.hidesBack) private var hidesBack
    var body: some View { if !hidesBack { FloatingBar { BackMark(); Spacer() } } }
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
        .paperCard()
    }
}
