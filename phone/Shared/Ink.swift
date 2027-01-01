//
//  Ink.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  (New look, 2026-12-25) What both apps are drawn with: the springs of the Mac's InkSettle, cards with an ink outline and a printed
//  shadow, headings underlined by the red pen, icons of one pen, and the marks for "something is on its way" (docs/features/iphone-look.md).
//

import Foundation
import SwiftUI
import UIKit

// MARK: - How things move

/// How far past its mark something goes and how fast, as on the Mac (docs/features/smooth-transitions.md).
nonisolated enum Feel {
    /// What is as large as the screen, or lands on it. What travels far. What fills the screen: no further than its mark. The rest. Drawings.
    case panel, far, page, quiet, soft

    var spring: Spring {
        let (damping, speed): (Double, Double) = switch self {
        case .panel: (0.72, 17)
        case .far: (0.82, 16)
        case .page: (0.98, 16)
        case .quiet: (0.86, 24)
        case .soft: (1, 9)
        }
        return Spring(mass: 1, stiffness: speed * speed, damping: 2 * damping * speed)
    }

    var animation: Animation { .spring(spring) }
    /// Nil for people who asked for less motion: things are where they belong at once, and only fade.
    func moving(_ isCalm: Bool) -> Animation? { isCalm ? nil : animation }
}

extension Animation {
    /// The only one there is with less motion.
    static let fade = Animation.easeInOut(duration: 0.14)
}

/// Under a finger: no animation, and what comes after goes on at the finger's speed.
func followFinger(_ body: () -> Void) {
    var transaction = Transaction()
    transaction.isContinuous = true
    transaction.tracksVelocity = true
    withTransaction(transaction, body)
}

/// New rows come from just above, and what goes fades where it was.
struct Settling: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View { content.modifier(Settled(phase: phase)) }
}

private struct Settled: ViewModifier {
    let phase: TransitionPhase
    @Environment(\.accessibilityReduceMotion) private var isCalm
    func body(content: Content) -> some View {
        let comes = phase == .willAppear && !isCalm
        content.opacity(phase.isIdentity ? 1 : 0).offset(y: comes ? -10 : 0).scaleEffect(comes ? 0.97 : 1)
    }
}

/// Smaller while a finger is on it.
struct InkPress: ButtonStyle {
    var scale = 0.9
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var isCalm
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(.rect)
            .scaleEffect(configuration.isPressed && !isCalm ? scale : 1)
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.7 : 1)
            .animation(isCalm ? .fade : Feel.panel.animation, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == InkPress {
    static var press: InkPress { InkPress() }
    /// For what is as wide as the screen.
    static var pressRow: InkPress { InkPress(scale: 0.98) }
}

// MARK: - Paper with an outline

enum Ink {
    static let line: CGFloat = 2.2
}

/// The shadow of Aere's cards: small squares, as a stamp leaves them.
struct CheckerPaper: View {
    var color = Color.ink
    private static let tile = UIGraphicsImageRenderer(size: CGSize(width: 5, height: 5)).image { context in
        for place in [CGPoint.zero, CGPoint(x: 2.5, y: 2.5)] { context.fill(CGRect(origin: place, size: CGSize(width: 2.5, height: 2.5))) }
    }.withRenderingMode(.alwaysTemplate)

    var body: some View { Image(uiImage: Self.tile).resizable(resizingMode: .tile).foregroundStyle(color).accessibilityHidden(true) }
}

/// Behind whatever lies on the page: paper, its outline and its shadow.
struct InkSurface: View {
    var corner: CGFloat = 18
    var fill = Color.card
    /// 0: it lies flat.
    var shadow: CGFloat = 5

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack {
            if shadow > 0 { CheckerPaper().clipShape(shape).offset(x: shadow, y: shadow) }
            shape.fill(fill)
            InkOutline(corner: corner)
        }
        .accessibilityHidden(true)
    }
}

/// Around something, not over it.
struct InkOutline: View {
    var corner: CGFloat = 18
    var color = Color.ink
    var body: some View { RoundedRectangle(cornerRadius: corner + Ink.line / 2, style: .continuous).stroke(color, lineWidth: Ink.line).padding(-Ink.line / 2).allowsHitTesting(false) }
}

extension View {
    func onInk(corner: CGFloat = 18, fill: Color = .card, shadow: CGFloat = 5) -> some View { background { InkSurface(corner: corner, fill: fill, shadow: shadow) } }
}

/// Paper has dots, whatever color it is.
struct PaperDots: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Canvas { canvas, size in
            var dots = Path()
            for x in stride(from: 9, to: size.width, by: 18) { for y in stride(from: 9, to: size.height, by: 18) { dots.addEllipse(in: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4)) } }
            canvas.fill(dots, with: .color(scheme == .dark ? .white.opacity(0.08) : .black.opacity(0.11)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - The pen

/// A word with the red pen under it.
struct PenHeading: View {
    let text: String
    @ScaledMetric private var size: CGFloat

    init(text: String, size: CGFloat = 19) {
        self.text = text
        _size = ScaledMetric(wrappedValue: size, relativeTo: .headline)
    }

    var body: some View {
        Text(text).font(.system(size: size, weight: .bold, design: .serif).italic()).fontDesign(.serif).lineLimit(1)
            .overlay(alignment: .bottom) {
                PenDrawing(data: "M1 3.2C20 1.6 52 4.6 79 1.8", box: CGSize(width: 80, height: 6), fills: true).stroke(Color.signal, style: .init(lineWidth: 2.4, lineCap: .round)).frame(height: 6).offset(y: 5)
            }
            .accessibilityAddTraits(.isHeader)
    }
}

/// Icons, all by the same pen, 24 by 24.
nonisolated enum PenIcon: String, CaseIterable {
    case back = "M15 4.5C12 7.3 9.6 9.8 7.8 12.1 9.9 14.7 12.3 17 15.2 19.5"
    case forward = "M9 4.5C12 7.3 14.4 9.8 16.2 12.1 14.1 14.7 11.7 17 8.8 19.5"
    case plus = "M12 4.5V19.5M4.5 12H19.5"
    case close = "M6 6L18 18M18 6L6 18"
    case slash = "M15.6 4.4C13.1 9.3 10.8 14.3 8.5 19.6"
    case search = "M10.5 4A6.5 6.5 0 1 0 10.6 17 6.5 6.5 0 0 0 10.5 4M15.5 15.5L20.5 20.5"
    case more = "M4.5 12A.7 .7 0 1 0 4.5 11.9M11.7 12A.7 .7 0 1 0 11.7 11.9M18.9 12A.7 .7 0 1 0 18.9 11.9"
    /// Six teeth: more run together at the size of a button.
    case gear = "M9.9 5.4L10.3 2.3L13.7 2.3L14.1 5.4A7 7 0 0 1 16.7 6.8L19.6 5.7L21.3 8.6L18.8 10.5A7 7 0 0 1 18.7 13.7L21.3 15.2L19.4 18.3L16.9 17.1A7 7 0 0 1 14 18.7L13.6 21.6L10.2 21.6L9.9 18.6A7 7 0 0 1 7.1 17.1L4.5 18.2L2.9 15.3L5.2 13.5A7 7 0 0 1 5.3 10.5L2.7 8.6L4.6 5.7L7.3 6.9ZM12 9.1A2.9 2.9 0 1 0 12.1 14.9 2.9 2.9 0 0 0 12 9.1"
    case folder = "M3.5 18.5V6.5C3.5 5.4 4.2 5 5 5H9.3L11.5 7.5H19C20 7.5 20.5 8 20.5 9V18C20.5 19 20 19.5 19 19.5H4.6C3.9 19.5 3.5 19.1 3.5 18.5Z"
    case reload = "M19 12A7 7 0 1 1 16.5 6.6M17.3 2.8L16.9 7 12.7 6.7"
    case share = "M12 15V3.5M8 7L12 3.2 16 7M6 11H5V20.5H19V11H18"
    case pin = "M9 3.5H15.5L14.6 9.5 17.5 13H6.8L9.7 9.5 9 3.5M12.1 13V20.5"
    case find = "M4 6H14M4 11H10M4 16H9M15.5 11A3.8 3.8 0 1 0 15.6 18.6 3.8 3.8 0 0 0 15.5 11M18.3 17.7L21 20.5"
    case send = "M12 19.5V5M6 10.5C8.3 9 10.3 7.1 12 4.6 13.7 7.1 15.7 9 18 10.5"
    case broom = "M19.5 4L12.5 11.5M10 10L14.5 14.5C13 18 10 20 5 20 6.5 18.5 5.5 17 4 16.5 6 13 7.5 11 10 10Z"
    case check = "M5 12.5C7 14.3 8.6 16.2 10 18.5 12.5 12.8 15.5 8.6 19.5 5.5"
    case play = "M8 5.2C12 7.4 15.4 9.6 18.5 12 15.2 14.4 12 16.7 8 18.8Z"
    case pause = "M8.5 5.5V18.5M15.5 5.5V18.5"
    case before = "M17.5 6L10.5 12 17.5 18M6.5 6.5V17.5"
    case after = "M6.5 6L13.5 12 6.5 18M17.5 6.5V17.5"
    case speaker = "M4 9.5V14.5H7.5L12.5 18.8V5.2L7.5 9.5ZM16 9C17.6 10.8 17.6 13.2 16 15M18.7 6.6C21.6 9.8 21.6 14.2 18.7 17.4"
    case reader = "M5.5 4H18.5V20H5.5ZM8.8 8.3H15.2M8.8 12H15.2M8.8 15.7H12.8"
    case translate = "M3.5 6H13M8.2 3.8V6M11 6C10.2 10 7.5 13 4 14.5M5.8 8.5C7 11 9 13 11.5 14M12.5 20L16.5 10.5 20.5 20M14 17H19"
    case next = "M8 5L15.5 12 8 19"
    case down = "M5 9L12 16 19 9"
    case get = "M12 4V15.5M6.8 10.7C8.9 12.2 10.6 13.8 12 15.9 13.4 13.8 15.1 12.2 17.2 10.7M5 20H19"
    case clock = "M12 3.5A8.5 8.5 0 1 0 12.1 20.5 8.5 8.5 0 0 0 12 3.5M12 7.5V12.5L15.5 14.5"
    case bell = "M6 16.5C7.5 14.5 6.5 12 7.2 9.5 8 6 16 6 16.8 9.5 17.5 12 16.5 14.5 18 16.5ZM10 19.5C11 20.8 13 20.8 14 19.5"
    case stop = "M7 7H17V17H7Z"
    case face = "M4 8V5.5C4 4.5 4.5 4 5.5 4H8M16 4H18.5C19.5 4 20 4.5 20 5.5V8M20 16V18.5C20 19.5 19.5 20 18.5 20H16M8 20H5.5C4.5 20 4 19.5 4 18.5V16M9 9V10.5M15 9V10.5M12 9.5V13H11M9 15.5C10.8 16.9 13.2 16.9 15 15.5"
    case mac = "M4 4.5H20V16H4ZM10 16L9.5 20H14.5L14 16M7.5 20H16.5"
    case screen = "M3.5 5H20.5V16H3.5ZM9 20H15M12 16V20"
    case hand = "M8.5 12.5V5.8C8.5 3.8 11.2 3.8 11.2 5.8V10.8C11.6 9.4 13.9 9.5 14 11.2 14.6 10 16.7 10.3 16.7 12 17.4 11.1 19.2 11.5 19.2 13.2 19.2 17.6 17.6 20.5 13.4 20.5 9.8 20.5 8.4 18.2 5.2 14.2 4 12.6 6 11 7.2 12.1Z"
    case laptop = "M5 6.5C5 5.5 5.5 5 6.5 5H17.5C18.5 5 19 5.5 19 6.5V15H5ZM2.5 18.8H21.5M5 15L2.7 18.6M19 15L21.3 18.6"
    case phone = "M7.5 5C7.5 3.9 8.1 3.3 9.2 3.3H14.8C15.9 3.3 16.5 3.9 16.5 5V19C16.5 20.1 15.9 20.7 14.8 20.7H9.2C8.1 20.7 7.5 20.1 7.5 19ZM11 6H13"
    case bolt = "M13 3L5.5 13.5H11L10 21 18.5 10H13Z"
    case grid = "M4 4H10V10H4ZM14 4H20V10H14ZM4 14H10V20H4ZM14 14H20V20H14Z"
    case sidebar = "M3.5 6.5C3.5 5.4 4.1 5 5 5H19C20 5 20.5 5.5 20.5 6.5V17.5C20.5 18.5 20 19 19 19H4.6C3.9 19 3.5 18.6 3.5 18ZM9.8 5V19"
    case house = "M4 11.5L12 4.5 20 11.5M6 10.5V19.5H18V10.5M10 19.5V14H14V19.5"
    case leaf = "M5 19C4 11 9 5 19.5 4.5 20 14 14 19.5 7 17.5M5 20C7 15 10 12 14 10"
    case brief = "M4 8H20V19H4ZM9 8V5H15V8M4 13H20"
    case lines = "M5 9H19M5 15H14.5"
    case chats = "M3.5 5H15.5V13H8.5L5 16V13H3.5ZM18.5 9H20.5V17H19V20L15.5 17H10.5V15.5"
    case stack = "M4 10H20V19.5H4ZM6 7H18M8 4H16"
    case write = "M11 5H4.5V19.5H19V13M9.5 14.5L10.5 11 18 3.5 20.5 6 13 13.5Z"
    case threads = "M4 6.5L5.5 8 8 5M4 12.5L5.5 14 8 11M11.5 6.8H20M11.5 12.8H20M11.5 18.5H17M5.5 18.5H6"
    case twig = "M6 3.5V20.5M6 14C6 10.5 9 11.5 13 10.5 15.5 9.8 16.5 8 16.5 6"
    case copy = "M8.5 8V4.5H19.5V15.5H16M4.5 8.5H15.5V19.5H4.5Z"
    case here = "M3.5 18.5V6.5C3.5 5.4 4.2 5 5 5H9.3L11.5 7.5H19C20 7.5 20.5 8 20.5 9V18C20.5 19 20 19.5 19 19.5H4.6C3.9 19.5 3.5 19.1 3.5 18.5ZM9 13.5L11 15.5 15 11.5"
    case meter = "M12 4.2A7.8 7.8 0 1 0 12.1 4.2M12 4.2V12L17 15.5"
    case shield = "M12 3L19.5 5.8C19.7 12.5 17.5 18 12 21 6.5 18 4.3 12.5 4.5 5.8ZM8.8 12L11.2 14.5 15.5 9.3"
    case cookie = "M12 2.5C6.5 2.5 2.5 6.8 2.5 12 2.5 17.2 6.8 21.5 12 21.5 17.2 21.5 21.5 17.2 21.5 12.6 19.6 13.3 18 12.4 17.7 10.7 15.6 11.2 13.9 9.6 14.2 7.6 12.4 7 11.6 4.8 12 2.5ZM8 9.5V9.6M8.5 15.5V15.6M14 15.5V15.6M12 12V12.1"
    case drawer = "M4 13V19.5H20V13L17 5H7ZM4 13H9C9.5 16 14.5 16 15 13H20"
    case small = "M20.5 10V5H3.5V17.5H9.5M12.5 13H20.5V19H12.5Z"
    case tabs = "M7 7H20.5V19.5H7ZM3.5 15.5V4H16"
    case power = "M12 3.5V11.5M7.5 6.5A7.5 7.5 0 1 0 16.5 6.5"
    case pencil = "M5 19L6 15 16 5 19 8 9 18ZM14 7L17 10"
    case mute = "M6 16.5C7.5 14.5 6.5 12 7.2 9.5 8 6 16 6 16.8 9.5 17.5 12 16.5 14.5 18 16.5ZM10 19.5C11 20.8 13 20.8 14 19.5M4 4L20 20"
    case keyboard = "M3 6.5H21V17.5H3ZM6.8 10.2H6.9M10.3 10.2H10.4M13.7 10.2H13.8M17.1 10.2H17.2M8.2 14.2H15.8"
    case look = "M12 4A8 8 0 1 0 12.1 4M12 4V20M14.6 4.6V19.4M17.2 6.3V17.7"
    case letters = "M4 8V5H20V8M12 5V19M9 19H15"
    case picture = "M3.5 5.5C9 5 15 5.2 20.5 5.5V18.5C15 19 9 18.8 3.5 18.5ZM4 16.5L9 11.5 12.8 15.3 15.3 12.8 20 17M15.8 8.4A1 1 0 1 0 15.8 8.5"
    case camera = "M4 8H8L9.5 5.5H14.5L16 8H20V18.5H4ZM12 10A3 3 0 1 0 12.1 10"
    case file = "M6 3.5H14L18.5 8V20.5H6ZM14 3.5V8H18.5"
    case note = "M6 3.5H18V20.5H6ZM9 8H15M9 12H15M9 16H12.5"
    case bin = "M4.5 7H19.5M9.5 7V4.5H14.5V7M6.5 7L7.5 20H16.5L17.5 7M10.3 10.5V16.5M13.7 10.5V16.5"
    case out = "M9 6H5V19H18V15M12.5 4.5H19.5V11.5M19 5L11.5 12.5"
    case undo = "M8 5L4 9.5 8.5 13.5M4.5 9.5H14C18 9.5 20 12 20 14.8 20 17.6 17.5 20 14 20H9"
    case warning = "M12 4.2C14.6 9 17.4 14 20.6 19.4 15 19.7 9 19.7 3.4 19.4 6.6 14 9.4 9 12 4.2M12 10V14.2M12 16.6V16.8"
    case key = "M8 11.5A4 4 0 1 0 8.1 19.5 4 4 0 0 0 8 11.5M11 12.7L19.5 4.2M16 7.7L18.5 10.2"
    case ask = "M4.5 5H19.5V16H12L7.5 20V16H4.5ZM8.5 9H15.5M8.5 12.3H13"
    case one = "M3.5 5H20.5V19H3.5Z"
    case none = "M12 4A8 8 0 1 0 12.1 4M6.5 17.5L17.5 6.5"
    case shelf = "M4 4.5V19.5M4 5H8.5V19.5M8.5 7H13V19.5M14.2 7.8L18 6.8 21 18.3 17.2 19.3ZM3 19.5H15"
    case later = "M6 4H18V20L12 15.5 6 20Z"
    case marker = "M9 15L5.5 11.5 15 3.5 20 8.5 12 18ZM5.5 11.5L4.5 16 7.5 17.5M4 20.5H20"
    case plug = "M9 3.5V8M15 3.5V8M6.5 8H17.5V11.8C17.5 14.8 15.2 16.8 12 16.8 8.8 16.8 6.5 14.8 6.5 11.8ZM12 16.8V20.5"
    case terminal = "M3.5 5H20.5V19H3.5ZM7 9.3L10.2 12 7 14.7M12.5 15H16.5"
    case helper = "M5.5 8.5H18.5V18.5H5.5ZM12 8.5V4.5M9.8 4.5H14.2M9.5 12.5V13.8M14.5 12.5V13.8M3 12V15M21 12V15"
    case tick = "M4.5 4.5H19.5V19.5H4.5ZM8 12C9.5 13.3 10.5 14.5 11.2 16 12.8 12 14.5 9.5 16.5 8"
    case head = "M6 5V19M18 5V19M6 12H18"
    case bullet = "M5 7V7.1M5 12V12.1M5 17V17.1M10 7H20M10 12H20M10 17H20"
    case bold = "M7 5H12.5C17.5 5 17.5 11.5 12.5 11.5H7ZM7 11.5H13.5C19 11.5 19 19 13.5 19H7Z"
    /// The canvas's Dials and Comment marks (`a26`).
    case dials = "M4 8H9.8M14.2 8H20M10.2 8A2.2 2.2 0 1 0 14.6 8 2.2 2.2 0 1 0 10.2 8M4 16H13.8M18.2 16H20M14.2 16A2.2 2.2 0 1 0 18.6 16 2.2 2.2 0 1 0 14.2 16"
    case comment = "M5.5 12A6.8 6.8 0 1 1 12.3 18.8H6.2L5.5 15.2Z"
}

struct PenMark: View {
    let icon: PenIcon
    @ScaledMetric private var side: CGFloat
    private let weight: CGFloat

    init(_ icon: PenIcon, side: CGFloat = 22, weight: CGFloat = 2.2) {
        self.icon = icon
        self.weight = weight
        _side = ScaledMetric(wrappedValue: side, relativeTo: .body)
    }

    var body: some View {
        PenDrawing(data: icon.rawValue, box: CGSize(width: 24, height: 24)).stroke(style: .init(lineWidth: weight * side / 24, lineCap: .round, lineJoin: .round))
            .frame(width: side, height: side).accessibilityHidden(true)
    }
}

/// What an SVG path says (only M, L, H, V, C, A with round arcs, Z, all absolute), scaled to its frame.
nonisolated struct PenDrawing: Shape {
    let data: String
    let box: CGSize
    /// Stretched to the frame, or as large as fits.
    var fills = false

    func path(in rect: CGRect) -> Path {
        let across = rect.width / box.width, up = rect.height / box.height
        let scale = min(across, up)
        let move = fills ? CGAffineTransform(a: across, b: 0, c: 0, d: up, tx: rect.minX, ty: rect.minY)
            : CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: rect.midX - box.width * scale / 2, ty: rect.midY - box.height * scale / 2)
        return Self.read(data).applying(move)
    }

    private static let known = PenCache()

    static func read(_ data: String) -> Path {
        if let path = known[data] { return path }
        var path = Path(), at = CGPoint.zero, start = CGPoint.zero, command: Character = "M", numbers: [CGFloat] = []
        func step() {
            func point(_ index: Int) -> CGPoint { CGPoint(x: numbers[index], y: numbers[index + 1]) }
            switch command {
            // More points after the first one are lines.
            case "M" where numbers.count == 2: at = point(0); start = at; path.move(to: at); command = "L"
            case "L" where numbers.count == 2: at = point(0); path.addLine(to: at)
            case "H" where numbers.count == 1: at.x = numbers[0]; path.addLine(to: at)
            case "V" where numbers.count == 1: at.y = numbers[0]; path.addLine(to: at)
            case "C" where numbers.count == 6: at = point(4); path.addCurve(to: at, control1: point(0), control2: point(2))
            case "A" where numbers.count == 7: arc(&path, from: at, to: point(5), radius: numbers[0], isLarge: numbers[3] != 0, isClockwise: numbers[4] != 0); at = point(5)
            default: return
            }
            numbers = []
        }
        var text = ""
        func number() { if let value = Double(text) { numbers.append(CGFloat(value)); step() }; text = "" }
        for letter in data {
            switch letter {
            case "0"..."9": text.append(letter)
            case ".": if text.contains(".") { number() }; text.append(letter)
            case "-": if !text.isEmpty { number() }; text.append(letter)
            case " ", ",", "\n": number()
            case "Z": number(); path.closeSubpath(); at = start
            default: number(); command = letter; numbers = []
            }
        }
        number()
        known[data] = path
        return path
    }

    private static func arc(_ path: inout Path, from: CGPoint, to: CGPoint, radius: CGFloat, isLarge: Bool, isClockwise: Bool) {
        let dx = to.x - from.x, dy = to.y - from.y, half = hypot(dx, dy) / 2
        guard half > 0 else { return }
        let radius = max(radius, half), rise = (radius * radius - half * half).squareRoot() * (isLarge == isClockwise ? -1 : 1)
        let center = CGPoint(x: (from.x + to.x) / 2 - dy / (2 * half) * rise, y: (from.y + to.y) / 2 + dx / (2 * half) * rise)
        // (SwiftUI's clockwise is the other way round where y goes down.)
        path.addArc(center: center, radius: radius, startAngle: .radians(atan2(from.y - center.y, from.x - center.x)), endAngle: .radians(atan2(to.y - center.y, to.x - center.x)), clockwise: !isClockwise)
    }
}

nonisolated private final class PenCache: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String: Path] = [:]
    subscript(_ data: String) -> Path? {
        get { lock.withLock { paths[data] } }
        set { lock.withLock { paths[data] = newValue } }
    }
}

// MARK: - Something is on its way

/// For a moment: the pen goes round and round. Used wherever iOS's grey wheel would be.
struct LoopMark: View {
    var side: CGFloat = 22
    var color = Color.signal
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        TimelineView(.animation(minimumInterval: isCalm ? 1 / 10 : 1 / 60)) { time in
            let seconds = time.date.timeIntervalSinceReferenceDate, at = isCalm ? 0 : (seconds / 1.1).truncatingRemainder(dividingBy: 1), style = StrokeStyle(lineWidth: side / 9, lineCap: .round)
            ZStack {
                PenRound().stroke(Color.ink.opacity(0.16), style: style)
                PenRound().trim(from: at, to: min(1, at + 0.36)).stroke(color, style: style)
                PenRound().trim(from: 0, to: max(0, at - 0.64)).stroke(color, style: style)
            }
            // With less motion it stays where it is and fades a little, on and on.
            .opacity(isCalm ? 0.65 + 0.35 * cos(seconds * .pi) : 1)
        }
        .frame(width: side, height: side)
        .padding(side * 0.06)
        .accessibilityElement()
        .accessibilityLabel("One moment")
    }
}

/// Closed, and not quite round.
nonisolated private struct PenRound: Shape {
    func path(in rect: CGRect) -> Path {
        PenDrawing(data: "M14 2.5C6 1.4 1.8 6.6 2.2 12.6 2.6 18.8 7.4 22.2 12.8 21.8 18.6 21.4 22.2 17 21.8 11.4 21.4 6 18.6 3.2 14 2.5Z", box: CGSize(width: 24, height: 24)).path(in: rect)
    }
}

/// For as long as something loads: ink that runs along a line, as wide as how much of it is there where that is known. (What works has an `InkTrail`.)
struct InkLine: View {
    var color = Color.signal
    var line: CGFloat = 2.6
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        TimelineView(.animation(minimumInterval: isCalm ? 1 / 10 : 1 / 60)) { time in
            let seconds = time.date.timeIntervalSinceReferenceDate
            Squiggle(run: isCalm ? 0 : (seconds / 0.62).truncatingRemainder(dividingBy: 1)).stroke(color, style: .init(lineWidth: line, lineCap: .round, lineJoin: .round))
                .opacity(isCalm ? 0.65 + 0.35 * cos(seconds * .pi) : 1)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// `run`: how much of one wave it has gone on.
nonisolated struct Squiggle: Shape {
    var run = 0.0
    var wave: CGFloat = 24

    func path(in rect: CGRect) -> Path {
        let half = wave / 2, high = max(0, rect.height / 2 - 1.5)
        return Path { path in
            var x = rect.minX - wave + wave * run, up = true
            path.move(to: CGPoint(x: x, y: rect.midY))
            while x < rect.maxX + wave {
                let end = CGPoint(x: x + half, y: rect.midY), y = rect.midY + (up ? -high : high) * 1.33
                path.addCurve(to: end, control1: CGPoint(x: x + half * 0.33, y: y), control2: CGPoint(x: x + half * 0.67, y: y))
                x += half
                up.toggle()
            }
        }
    }
}

/// Said beside what works: the line, and what it does.
struct WorkingLine: View {
    let text: String
    var body: some View {
        HStack(spacing: 12) {
            InkTrail().frame(width: 46, height: 14).accessibilityHidden(true)
            Text(text).contentTransition(.opacity)
        }
        .animation(.fade, value: text)
        .accessibilityElement(children: .combine)
    }
}

/// Drawn when something is done.
struct DrawnTick: View {
    let isOn: Bool
    var color = Color.signal
    var side: CGFloat = 58
    @Environment(\.accessibilityReduceMotion) private var isCalm
    var body: some View {
        PenDrawing(data: PenIcon.check.rawValue, box: CGSize(width: 24, height: 24)).trim(from: 0, to: isOn ? 1 : 0)
            .stroke(color, style: .init(lineWidth: side / 8, lineCap: .round, lineJoin: .round))
            .frame(width: side, height: side)
            .opacity(isOn ? 1 : 0)
            .animation(isCalm ? .fade : .easeOut(duration: 0.4), value: isOn)
            .accessibilityHidden(true)
    }
}

// MARK: - Fingers

/// A finger that goes one way. It never takes what a list or a button is meant to have: it begins only where `begins` says so.
struct FingerPan: UIGestureRecognizerRepresentable {
    enum Way { case sideways, upright }

    /// `way`, and the direction: left and up are less than 0.
    let begins: (_ way: Way, _ direction: CGFloat) -> Bool
    let moved: (_ way: Way, _ by: CGSize) -> Void
    /// `velocity`: points in a second.
    let ended: (_ way: Way, _ by: CGSize, _ velocity: CGSize) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Judge { Judge(begins: begins) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.begins = begins }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        // (In the window: what is moved may be what the finger is on.)
        let judge = context.coordinator, way = judge.way, all = pan.translation(in: pan.view?.window)
        // What it took to see where the finger goes is not a part of it: everything would start with a jump.
        if pan.state == .began { judge.start = all }
        let by = CGPoint(x: all.x - judge.start.x, y: all.y - judge.start.y)
        switch pan.state {
        case .began, .changed: moved(way, CGSize(width: by.x, height: by.y))
        case .ended:
            let velocity = pan.velocity(in: pan.view?.window)
            ended(way, CGSize(width: by.x, height: by.y), CGSize(width: velocity.x, height: velocity.y))
        // A call, or another finger: back to where it was.
        case .cancelled, .failed: ended(way, .zero, .zero)
        default: break
        }
    }

    /// Where it was let go, and where it was on its way to by then. 0 when it was on its way back: it started this, and it takes it back.
    static func aim(_ by: CGFloat, _ velocity: CGFloat) -> CGFloat {
        let end = by + velocity * 0.18
        // (A very short flick has nothing but its speed.)
        return by == 0 || by * end > 0 ? end : 0
    }

    final class Judge: NSObject, UIGestureRecognizerDelegate {
        var begins: (Way, CGFloat) -> Bool
        private(set) var way = Way.upright
        var start = CGPoint.zero
        init(begins: @escaping (Way, CGFloat) -> Bool) { self.begins = begins }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            // (The way so far. The speed is that of the last few points only, and 0 under a slow finger.)
            let way = pan.translation(in: pan.view?.window), speed = pan.velocity(in: pan.view?.window)
            // (Not `== .zero`: on an open iPhone Duo it is off by a hair, either way.)
            let by = hypot(way.x, way.y) < 1 ? speed : way
            self.way = abs(by.x) > abs(by.y) ? .sideways : .upright
            if self.way == .sideways, slides(under: pan) { return false }
            return begins(self.way, self.way == .sideways ? by.x : by.y)
        }

        /// A row that has more than fits goes sideways itself.
        private func slides(under pan: UIPanGestureRecognizer) -> Bool {
            var view = pan.view?.hitTest(pan.location(in: pan.view), with: nil)
            while let one = view {
                if let row = one as? UIScrollView, row.isScrollEnabled, row.contentSize.width > row.bounds.width + 1 { return true }
                view = one.superview
            }
            return false
        }
    }
}
