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

/// A page with a box to write in, above buttons that stay. iOS brings only the line with the cursor into sight, and the next one then
/// goes in behind the buttons: `keptInSight` brings the whole box.
struct WritingPage<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollViewReader { page in
            ScrollView { content }
                .environment(\.writingPage, WritingPlace(height: height, show: { page.scrollTo(WritingPlace.box, anchor: .bottom) }))
                // Without what the keyboard and the buttons take: they are safe area, which this ends at.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
    }
}

struct WritingPlace {
    static let box = "box"
    var height: CGFloat = 0
    var show: () -> Void = {}
}

extension EnvironmentValues { @Entry var writingPage = WritingPlace() }

extension View {
    /// The one box of a `WritingPage`.
    func keptInSight(while isWriting: Bool) -> some View { modifier(KeptInSight(isWriting: isWriting)) }
}

extension View {
    /// The buttons of a question iOS asks for the app (`confirmationDialog`, `alert`), and of all that is inside. Red on iOS's grey can hardly
    /// be read (contrast 2.3): so none of them has the destructive role, whose red no tint changes.
    func inkQuestion() -> some View { tint(.ink) }
}

private struct KeptInSight: ViewModifier {
    let isWriting: Bool
    @Environment(\.writingPage) private var page
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content.id(WritingPlace.box)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0; showWhole() }
            .onChange(of: isWriting) { showWhole() }
            // The keyboard came.
            .onChange(of: page.height) { showWhole() }
    }

    /// One that is higher than the page can't be seen whole: then iOS's own way is better, which shows where the cursor is.
    private func showWhole() { if isWriting, height <= page.height { page.show() } }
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
