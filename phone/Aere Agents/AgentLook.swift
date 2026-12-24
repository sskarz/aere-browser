//
//  AgentLook.swift
//  Aere Agents
//
//  What only the agents' screens have. The paper and ink of both apps are in phone/Shared.
//

import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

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

/// A page with one box to write in (`WritingBox`), above buttons that stay.
struct WritingPage<Content: View>: View {
    /// Counts up when its start has to be seen.
    var toTop = 0
    @ViewBuilder var content: Content
    @State private var frame = CGRect.zero

    var body: some View {
        ScrollViewReader { page in
            ScrollView { content.id(WritingPlace.top) }
                .scrollDismissesKeyboard(.interactively)
                .environment(\.writingPage, WritingPlace(frame: frame, show: { page.scrollTo(WritingPlace.box, anchor: .bottom) }))
                // Without what the keyboard and the buttons take: they are safe area, which this ends at.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                .onChange(of: toTop) { withAnimation { page.scrollTo(WritingPlace.top, anchor: .top) } }
        }
    }
}

struct WritingPlace {
    static let box = "box", top = "top"
    /// The page's, on the screen.
    var frame = CGRect.zero
    var show: () -> Void = {}
}

extension EnvironmentValues { @Entry var writingPage = WritingPlace() }

/// It is never higher than the page has room for, and whole in sight while it is written in: then what doesn't fit scrolls inside it, and iOS
/// keeps the cursor in sight there. In a box that is higher than its page iOS loses it behind the buttons.
struct WritingBox: View {
    let hint: String
    @Binding var text: String
    let lines: ClosedRange<Int>
    var isSecret = false
    let isWriting: FocusState<Bool>.Binding
    @Environment(\.writingPage) private var page
    @Environment(\.verticalSizeClass) private var room
    @State private var seen = Seen()
    /// Where the box is. Not observed: it changes with every frame of a scroll.
    private final class Seen { var frame = CGRect.zero }
    /// One line of it, a little more than it takes.
    @ScaledMetric(relativeTo: .body) private var line = 22.0
    private static let padding: CGFloat = 14

    /// As many as there is room for, and always one.
    private var fitting: ClosedRange<Int> {
        guard page.frame.height > 0 else { return lines }
        let most = min(lines.upperBound, max(1, Int((page.frame.height - 2 * Self.padding - 8) / line)))
        return min(lines.lowerBound, most)...most
    }

    var body: some View {
        let prompt = Text(hint).foregroundStyle(Color.inkSoft)
        Group {
            if isSecret { SecureField(hint, text: $text, prompt: prompt) } else { TextField(hint, text: $text, prompt: prompt, axis: .vertical).lineLimit(fitting) }
        }
        // On its side, above a keyboard, the largest letters would leave no line of it to see.
        .dynamicTypeSize(...(room == .compact ? DynamicTypeSize.accessibility1 : .accessibility5))
        .focused(isWriting)
        .padding(.horizontal, Self.padding)
        .padding(.vertical, room == .compact ? 8 : Self.padding)
        .paperCard(corner: 14)
        // Around the field too: it is one line high at its top, however much room the box shows.
        .contentShape(.rect)
        .onTapGesture { isWriting.wrappedValue = true }
        .id(WritingPlace.box)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in show() }
        .onChange(of: isWriting.wrappedValue) { show() }
        // The keyboard came, or the phone was turned.
        .onChange(of: page.frame.height) { show() }
        // Once more when that has come to rest: a box that got smaller on the way can end up above the page.
        .task(id: page.frame) {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { showIfAway() }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { seen.frame = $0 }
        // The person had scrolled on, to pick something further up.
        .onChange(of: text) { showIfAway() }
    }

    private func show() { if isWriting.wrappedValue { page.show() } }
    private func showIfAway() { if !page.frame.insetBy(dx: 0, dy: -2).contains(seen.frame) { show() } }
}

extension View {
    /// The buttons of a question iOS asks for the app (`confirmationDialog`, `alert`), and of all that is inside. Red on iOS's grey can hardly
    /// be read (contrast 2.3): so none of them has the destructive role, whose red no tint changes.
    func inkQuestion() -> some View { tint(.ink) }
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
    @Environment(\.dismiss) private var dismiss
    var body: some View { if !hidesBack { BackBar { dismiss() } } }
}

/// The bar of a page with nothing to write: all of it leads back.
struct BackBar: View {
    var says = "Back"
    let action: () -> Void
    var body: some View {
        FloatingBar {
            Button(action: action) { BarMark(symbol: "chevron.left").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(says)
        }
    }
}

/// "Can't reach Mac mini", with what to do about it.
struct TroubleView: View {
    let link: PhoneLink
    let text: PhoneTroubleText
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        // It also tries by itself: then there is nothing to press.
        let isTrying = link.state == .connecting
        VStack(alignment: .leading, spacing: 8) {
            Text(text.title).font(.headline)
            Text(text.detail).font(.subheadline).soft()
            switch text.help {
            case .tryAgain: Button(isTrying ? "Trying" : "Try Again") { link.wake() }.buttonStyle(.inkSmall).disabled(isTrying)
            case .setUp: Button("Connect Again") { app.sheet = .setUp }.buttonStyle(.inkSmall)
            case .settings: Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }.buttonStyle(.inkSmall)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }
}
