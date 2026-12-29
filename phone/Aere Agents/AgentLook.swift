//
//  AgentLook.swift
//  Aere Agents
//
//  What only the agents' screens have. The paper and ink of both apps are in phone/Shared.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import Observation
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
                Image(systemName: symbol).font(.system(size: side * 0.5, weight: .bold)).foregroundStyle(Color.ink)
                    .frame(width: side, height: side).background(name.map { Color($0).mix(with: .card, by: 0.45) } ?? .line)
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

    /// The Mac's stamps, in its order, and its colors.
    static let shapes = ["star", "rocket", "leaf", "bolt", "heart", "flag", "book", "pencil", "flask", "globe", "moon", "spiral"]
    static let colors = ["red", "blue", "moss", "ochre", "plum", "ink"]

    /// Which stamp it is, in which color. Nil: a picture.
    var picked: (shape: String, color: String)? { stamp.count == 3 && stamp[0] == "stamp" ? (stamp[1], stamp[2]) : nil }

    private var symbol: String {
        let symbols = ["star": "star.fill", "rocket": "paperplane.fill", "leaf": "leaf.fill", "bolt": "bolt.fill", "heart": "heart.fill", "flag": "flag.fill",
                       "book": "book.fill", "pencil": "pencil", "flask": "flask.fill", "globe": "globe", "moon": "moon.fill", "spiral": "hurricane"]
        return stamp.count == 3 ? symbols[stamp[1]] ?? "star.fill" : "star.fill"
    }

    /// Nil: ink, or a picture.
    var color: Color? { stored?.hasPrefix("stamp:") != true || picked == nil ? nil : name.map { Color($0) } }

    private var name: ColorResource? {
        switch stamp.last {
        case "red": .stampRed
        case "blue": .stampBlue
        case "moss": .stampMoss
        case "ochre": .stampOchre
        case "plum": .stampPlum
        default: nil
        }
    }
}

/// A page with one box to write in (`WritingBox`), above buttons that stay.
struct WritingPage<Content: View>: View {
    /// Counts up when its start has to be seen.
    var toTop = 0
    @ViewBuilder var content: Content
    @State private var frame = CGRect.zero
    /// By a finger, or it still runs on.
    @State private var isMoving = false

    /// How far it is below its end, or below its start where all of it fits.
    nonisolated private static func past(_ page: ScrollGeometry) -> CGFloat {
        let top = page.contentOffset.y + page.contentInsets.top
        return min(top, top + page.containerSize.height - page.contentSize.height)
    }

    var body: some View {
        ScrollViewReader { page in
            ScrollView { content.putsKeyboardAway().id(WritingPlace.top) }
                .scrollDismissesKeyboard(.interactively)
                .environment(\.writingPage, WritingPlace(frame: frame, show: { page.scrollTo($0, anchor: .bottom) }))
                // Without what the keyboard and the buttons take: they are safe area, which this ends at.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                .onChange(of: toTop) { withAnimation { page.scrollTo(WritingPlace.top, anchor: .top) } }
                // The card grows as the keyboard goes, and iOS left the page where it was: past its end, with the question cut off at the top.
                // (Under a finger once that is up.)
                .onScrollPhaseChange { _, now, at in
                    isMoving = now.isScrolling
                    if !isMoving, Self.past(at.geometry) > 1 { page.scrollTo(WritingPlace.top, anchor: .bottom) }
                }
                .onScrollGeometryChange(for: CGFloat.self) { Self.past($0) } action: { _, past in
                    if past > 1, !isMoving { page.scrollTo(WritingPlace.top, anchor: .bottom) }
                }
        }
    }
}

struct WritingPlace {
    static let box = "box", top = "top"
    /// The page's, on the screen.
    var frame = CGRect.zero
    /// Brings the box of that name into sight.
    var show: (String) -> Void = { _ in }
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
    /// Its own, where a page has more than one.
    var place = WritingPlace.box
    /// Return on a real keyboard. Nil: it makes a line.
    var send: (() -> Void)?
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
        .realKeys(isWriting, stays: { send == nil }) { key in
            if key == .send { if let send { send() } else { Keyboard.insertLine() } }
            return key == .send
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, room == .compact ? 8 : Self.padding)
        .background { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.card).strokeBorder(isWriting.wrappedValue ? Color.ink : .line, lineWidth: 2) }
        // Around the field too: it is one line high at its top, however much room the box shows.
        .contentShape(.rect)
        .onTapGesture {
            KeyboardFinger.wrote = .now
            isWriting.wrappedValue = true
        }
        .id(place)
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

    private func show() { if isWriting.wrappedValue { page.show(place) } }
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
            .onPaper()
            .toolbar(.hidden, for: .navigationBar)
    }
}

/// "Can't reach Mac mini", with what to do about it.
struct TroubleView: View {
    let link: PhoneLink
    let text: PhoneTroubleText

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.title).font(.headline)
            TroubleHelp(link: link, text: text)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onInk()
    }
}

/// Why, and the way out.
struct TroubleHelp: View {
    let link: PhoneLink
    let text: PhoneTroubleText
    private let app = AppModel.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        // It also tries by itself: then there is nothing to press.
        let isTrying = link.state == .connecting
        VStack(alignment: .leading, spacing: 8) {
            Text(text.detail).font(.subheadline).soft()
            switch text.help {
            case .tryAgain:
                // In one place: the one goes, then the other comes.
                ZStack(alignment: .leading) {
                    if isTrying { WorkingLine(text: "Trying again").font(.subheadline.bold()).transition(.inTurn) } else { Button("Try Again") { link.wake() }.buttonStyle(.inkSmall).transition(.inTurn) }
                }
                .frame(minHeight: 44)
            case .setUp: Button("Connect Again") { app.sheet = .setUp }.buttonStyle(.inkSmall)
            case .settings: Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }.buttonStyle(.inkSmall)
            }
        }
        .animation(.fade, value: isTrying)
    }
}

extension AnyTransition {
    /// For what takes the place of something else: the words of both would lie on each other.
    static var inTurn: AnyTransition { .asymmetric(insertion: .opacity.animation(.fade.delay(0.13)), removal: .opacity.animation(.easeOut(duration: 0.12))) }
}

// MARK: - Where things are

/// On the screen: for what grows out of them, and for the finger that shows them.
@Observable
final class Places {
    private(set) var frames: [String: CGRect] = [:]
    /// Which view said so last: a card that goes doesn't take the place of the one that came for it.
    @ObservationIgnored private var owners: [String: UUID] = [:]

    func note(_ id: String, _ frame: CGRect, by owner: UUID) { (frames[id], owners[id]) = (frame, owner) }
    func forget(_ id: String, by owner: UUID) { if owners[id] == owner { (frames[id], owners[id]) = (nil, nil) } }
}

extension View {
    func place(_ id: String) -> some View { modifier(Placed(id: id)) }
}

private struct Placed: ViewModifier {
    let id: String
    private let app = AppModel.shared
    @State private var owner = UUID()
    @State private var last = Last()
    /// Not observed: it changes with every frame of a scroll.
    private final class Last { var frame: CGRect? }

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            last.frame = $0
            app.places.note(id, $0, by: owner)
        }
        // Back from another page it is where it was, and nothing says so again.
        .onAppear { if let frame = last.frame { app.places.note(id, frame, by: owner) } }
        .onDisappear { app.places.forget(id, by: owner) }
    }
}

// MARK: - What needs the person

/// The cards of `NeedsScreen`. One that was answered here stays until its tick is drawn, whatever the Mac says meanwhile.
@Observable
final class NeedDeck {
    struct Card: Identifiable, Equatable {
        let need: PhoneNeed
        /// The next question of the same chat is another card.
        var id: String { "\(need.id) \(need.thread.question ?? "")" }
    }

    private(set) var cards: [Card] = []
    private(set) var ticked: Set<UUID> = []
    /// Those among them where the person said no: a tick would read like a yes.
    private(set) var refused: Set<UUID> = []
    /// An answer is on its way.
    private var held: Set<UUID> = []
    @ObservationIgnored private var newest: [PhoneNeed] = []

    static func place(_ chat: UUID) -> String { "need \(chat)" }
    /// Those that still wait.
    var count: Int { cards.count { !ticked.contains($0.need.id) } }

    func look(at needs: [PhoneNeed]) {
        newest = needs
        var next: [Card] = cards.compactMap { card in
            held.contains(card.need.id) || ticked.contains(card.need.id) ? card : needs.first { $0.id == card.need.id }.map { Card(need: $0) }
        }
        next += needs.filter { need in !next.contains { $0.need.id == need.id } }.map { Card(need: $0) }
        if next != cards { cards = next }
    }

    func hold(_ chat: UUID) { held.insert(chat) }

    func release(_ chat: UUID) {
        held.remove(chat)
        look(at: newest)
    }

    /// It was answered.
    func tick(_ chat: UUID, for shown: Double = 0.85, isNo: Bool = false) {
        if isNo { refused.insert(chat) }
        ticked.insert(chat)
        held.remove(chat)
        Task {
            try? await Task.sleep(for: .seconds(shown))
            // Its Mac may not have said yet that it is over.
            for _ in 0..<20 where newest.contains(where: { need in cards.contains { $0.id == Card(need: need).id && need.id == chat } }) { try? await Task.sleep(for: .milliseconds(100)) }
            ticked.remove(chat)
            refused.remove(chat)
            look(at: newest)
        }
    }

    func clear() { (cards, ticked, refused, held, newest) = ([], [], [], [], []) }
}
