//
//  Look.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  Aere's paper and ink on a phone, for both apps (docs/features/iphone-app.md, "Two apps"). The colors are in Colors.xcassets, light and dark.
//

import Foundation
import SwiftUI
import UIKit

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
    /// The main one of a row of small ones.
    static var inkSmallPrimary: InkButton { InkButton(isPrimary: true, isWide: false) }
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
    static let height: CGFloat = 52
    static let widest: CGFloat = 440
    /// What the line below a bar takes, where there is one.
    static let line: CGFloat = 35
    /// From the screen's edge. `room`: what iOS keeps for the line that leads home, which needs less.
    static func below(_ room: CGFloat) -> CGFloat { max(10, room - 14) }
    /// The same for a bar no wider than `widest`. On a closed iPhone Duo on its side the camera is in a corner at the bottom, and the bar beside it.
    static func belowBar(_ room: CGFloat) -> CGFloat { below(min(room, 34)) }
}

/// The box over a page that has the whole screen. What comes and goes in it moves with it.
struct InkBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) { content }
            .frame(minHeight: Floating.height)
            .clipShape(.rect(cornerRadius: 17, style: .continuous))
            .onInk(corner: 17, shadow: 4)
            .geometryGroup()
    }
}

extension View {
    /// Where a bar is: near the edge of the screen, or right above the keyboard. What scrolls fades behind it.
    func standsAtBottom(inset: CGFloat = 14, widest: CGFloat = 0) -> some View {
        modifier(StandsAtBottom(inset: inset, widest: widest))
    }
}

private struct StandsAtBottom: ViewModifier {
    var inset: CGFloat = 14
    var widest: CGFloat = 0
    @Environment(\.isOverKeyboard) private var isOverKeyboard
    @Environment(\.keyboardHeight) private var keyboard
    @Environment(\.homeRoom) private var room
    @Environment(\.barLift) private var lift
    @Environment(\.barWidest) private var envWidest
    @Environment(\.horizontalSizeClass) private var horizontalSize

    func body(content: Content) -> some View {
        // From where iOS wants it to end: down into the room for the line that leads home, or up over what stands below it.
        // A finger may still hold the last of the keyboard: what is above the line below the bar stays on it, until it is where it belongs.
        let rest = room + keyboard - Floating.belowBar(room) - lift, down = isOverKeyboard ? -8 : keyboard > 0 ? min(rest, Floating.line - 8) : rest
        let preferred = widest > 0 ? widest : envWidest
        let barWidth = horizontalSize == .compact ? min(preferred, envWidest) : preferred
        content
            .frame(maxWidth: barWidth)
            .padding(.horizontal, inset)
            .padding(.top, 6)
            // A view can't give away more height than it has: the rest of the way it is only drawn lower.
            .padding(.bottom, -min(down, Floating.height))
            .offset(y: max(0, down - Floating.height))
            .frame(maxWidth: .infinity)
            // (Into iOS's strip at the side too: it would end in an edge there.)
            .background { LinearGradient(colors: [.paper.opacity(0), .paper], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45)).ignoresSafeArea(.container, edges: [.bottom, .horizontal]).allowsHitTesting(false) }
    }
}

/// Something waits for the person.
struct NeedDot: View {
    var body: some View { Circle().fill(Color.signal).frame(width: 9, height: 9).accessibilityHidden(true) }
}

extension EnvironmentValues {
    /// What iOS keeps free at the bottom of the screen, without the keyboard.
    @Entry var homeRoom: CGFloat = 0
    /// The keyboard is out. Known from the room iOS leaves, never from what has the focus: whatever stands on the keyboard then moves in the same
    /// moment, in the same way, as the keyboard itself.
    @Entry var isOverKeyboard = false
    /// How much of it there is, above `homeRoom`.
    @Entry var keyboardHeight: CGFloat = 0
    /// How much stands below a page's bar.
    @Entry var barLift: CGFloat = 0
    @Entry var barWidest = Floating.widest
}

@MainActor
enum Keyboard {
    /// Before the page changes that its field is on. A field that goes with the focus takes it back on its way out, and the keyboard comes up
    /// once more.
    static func putAway() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
}

private struct HomeRoom: ViewModifier {
    @State private var room: CGFloat = 0
    func body(content: Content) -> some View {
        content.environment(\.homeRoom, room)
            // (Measured inside: outside of `ignoresSafeArea` the keyboard counts too.)
            .background { Color.clear.onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { room = $0 }.ignoresSafeArea(.keyboard).accessibilityHidden(true) }
    }
}

// MARK: - Motion

extension View {
    /// Screens fade over quickly, and not at all for people who asked for less motion.
    func motion(value: some Equatable) -> some View { modifier(Motion(value: value)) }
}

private struct Motion<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var isReduced
    func body(content: Content) -> some View { content.animation(isReduced ? nil : .snappy(duration: 0.2), value: value) }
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
            .dynamicTypeSize(...(height == .compact ? DynamicTypeSize.xxxLarge : .accessibility5))
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color.paper)
    }
}
