//
//  ChatsHome.swift
//  Aere Agents
//
//  The first page: how things stand, and the box for something new.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ChatsHome: View {
    private let app = AppModel.shared
    /// Under these heights there is no room for the drawing: on a screen on its side, below a card about a Mac, in large letters. Mostly with the keyboard.
    nonisolated private static let rooms: [CGFloat] = [190, 330, 400]
    /// How many of them the page is under.
    @State private var tightness = 0
    private var isLow: Bool { tightness > (textSize.isAccessibilitySize ? 0 : app.addressedMac?.trouble != nil ? 1 : 2) }
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(app.shown.links) { MacTrouble(link: $0, isInUse: $0.id == app.addressedMac?.id) }
                Greeting(isLow: isLow)
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .motion(value: app.shown.links.map { $0.trouble == nil || $0.id != app.addressedMac?.id })
            .putsKeyboardAway()
        }
        .onGeometryChange(for: Int.self) { room in Self.rooms.count { room.size.height < $0 } } action: { tightness = $0 }
        // In the middle of what the box and the keyboard leave.
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { app.shown.wake(); try? await Task.sleep(for: .seconds(1)) }
        .overlay { SetupVeil(isDark: app.setup != nil, isOn: app.setup != nil || app.isWriting) { app.setup = nil; app.stopWriting() } }
        .safeAreaInset(edge: .top, spacing: 0) { TopRoom() }
        .safeAreaInset(edge: .bottom, spacing: 0) { Composer() }
        .background { PaperDots().ignoresSafeArea() }
        .onPaper()
        .navigationTitle("Chats")
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Where the buttons are that lie over a page without a name.
struct TopRoom: View {
    @Environment(\.rowButtons) private var buttons
    var body: some View {
        Color.clear
            .modifier(AtTop(isOver: buttons.isEmpty))
            .topBarScrim(isOver: buttons.isEmpty, isVisible: !buttons.isEmpty)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// How things stand, as a drawing and in words.
private struct Greeting: View {
    let isLow: Bool
    private let app = AppModel.shared
    @Environment(\.isOverKeyboard) private var isOverKeyboard

    private static let numbers = ["One thing needs", "Two things need", "Three things need", "Four things need", "Five things need", "Six things need", "Seven things need", "Eight things need", "Nine things need"]

    /// The chats of the Macs that are there, in one of these groups.
    private func chats(_ groups: String...) -> Set<UUID> {
        Set(app.shown.links.filter(\.isFresh).flatMap { $0.projects.flatMap(\.chats) + ($0.plainChats ?? []) }.filter { groups.contains($0.group) }.map(\.id))
    }
    private var isAway: Bool { app.shown.links.allSatisfy { $0.trouble != nil } }
    private var title: String {
        let count = app.needsCount, links = app.shown.links
        if count > 0 { return count <= Self.numbers.count ? "\(Self.numbers[count - 1]) you" : "\(count) things need you" }
        if isAway { return links.count == 1 ? "\(links[0].name) is away" : "Your Macs are away" }
        if !links.contains(where: \.isFresh) { return "One moment" }
        return !chats("working").isEmpty ? "Nothing needs you" : "All quiet"
    }

    var body: some View {
        let needs = app.needsSomething
        VStack(spacing: 12) {
            if !isLow { HomeMac(news: .init(needs: app.needsCount, working: chats("working"), done: chats("idle", "review"), isAway: isAway)).scaleEffect(1.12).padding(.vertical, 6).zIndex(1).transition(.opacity) }
            Button { app.show(.needs) } label: {
                Text(title).font(.display).fontDesign(.serif).multilineTextAlignment(.center).contentTransition(.opacity).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            // Only words, unless they lead somewhere.
            .allowsHitTesting(needs)
            .accessibilityRemoveTraits(needs ? [] : .isButton)
            .accessibilityAddTraits(.isHeader)
            if app.demo != nil, !isOverKeyboard { Button("Connect Your Mac") { AgentsFirstRun.shared.connect(app) }.buttonStyle(.inkSmall) }
        }
        .animation(.fade, value: title)
        .animation(.fade, value: isLow)
    }
}

/// The phone, the Mac, and Cue behind it (`HomeCue`): up while something needs the person. Loops run along the cord only while an agent works.
struct HomeMac: View {
    let news: HomeCue.News
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private var isWorking: Bool { !news.working.isEmpty }
    private var isAway: Bool { news.isAway }

    /// How far Cue pushes the Mac down.
    @State private var push: CGFloat = 0

    private static let size = CGSize(width: 132, height: 118)

    var body: some View {
        let pen = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
        ZStack {
            HomeCueView(view: HomeCue.shared.back)
            Group {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isAway ? Color.line : .pictureBlue).stroke(Color.ink, style: pen).frame(width: 82, height: 54).position(x: 83, y: 69 + push)
                Path { path in
                    path.addLines([CGPoint(x: 75, y: 96), CGPoint(x: 73, y: 107), CGPoint(x: 93, y: 107), CGPoint(x: 91, y: 96)])
                    path.move(to: CGPoint(x: 65, y: 108))
                    path.addLine(to: CGPoint(x: 101, y: 108))
                }
                .fill(Color.card).stroke(Color.ink, style: pen)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isWorking || isCalm)) { time in
                    Cord(curl: isAway ? 0 : isWorking ? 1 : 0.22, run: (time.date.timeIntervalSinceReferenceDate / 1.6).truncatingRemainder(dividingBy: 1))
                        .stroke(Color.signal.opacity(isAway ? 0.35 : 1), style: .init(lineWidth: 3.2, lineCap: .round))
                }
                RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Color.pictureCoral).stroke(Color.ink, lineWidth: 3.6).frame(width: 21, height: 37).position(x: 14.5, y: 92.5)
            }
            .allowsHitTesting(false)
            HomeCueView(view: HomeCue.shared.front).allowsHitTesting(false)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onChange(of: news, initial: true) { HomeCue.shared.show($1) }
        .task {
            HomeCue.shared.onBump = { points in
                withAnimation(.easeOut(duration: 0.06)) { push = points / 2 } completion: { withAnimation(Feel.panel.animation) { push = 0 } }
            }
            await HomeCue.shared.live()
        }
        .animation(isCalm ? .fade : Feel.soft.animation, value: isWorking)
        .animation(.fade, value: isAway)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// From the phone to the Mac's foot. `run`: how far its loops are along, in loops.
nonisolated private struct Cord: Shape {
    var curl: Double
    let run: Double
    var animatableData: Double {
        get { curl }
        set { curl = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let k = curl * 0.42, start = CGPoint(x: 26, y: 92), end = CGPoint(x: 65, y: 108), middle = CGPoint(x: 45.5 + k * 16, y: 122)
        return Path { path in
            for step in 0...90 {
                let t = Double(step) / 90, u = 1 - t, round = 15 * k * sin(.pi * t), angle = t * 11 * .pi - run * 2 * .pi
                let x = u * u * start.x + 2 * u * t * middle.x + t * t * end.x + round * sin(angle), y = u * u * start.y + 2 * u * t * middle.y + t * t * end.y - round * (1 - cos(angle)) * 0.9
                if step == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
        }
    }
}

/// Only while something is wrong with it. Of a Mac that isn't in use here its page in Settings says that.
struct MacTrouble: View {
    let link: PhoneLink
    var isInUse = true

    var body: some View {
        if isInUse, let trouble = link.troubleText { TroubleView(link: link, text: trouble).padding(.bottom, 17) }
        // It doesn't know this iPhone any more and asks its person anew.
        if case .waiting(let code) = link.state {
            AskedAnew(link: link, code: code).padding(15).onInk().padding(.bottom, 17)
        }
    }
}

struct AskedAnew: View {
    let link: PhoneLink
    let code: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Press Allow on \(link.name) if it shows this number.").font(.headline)
            DigitsView(code: code)
        }
    }
}
