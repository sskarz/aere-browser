//
//  ScreenPage.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) A Mac's screen: as wide as the page, closer with two fingers or two taps. Its name at the top leads to its
//  other displays and its terminals. What is in the way shows in its place (Door.swift), and so does why that Mac has nothing to show.
//
//  Where that Mac allows it, it is used too: fingers on the picture, a trackpad under it where there is room, and a row of a Mac's keys. The
//  button at the top brings the phone's keyboard. Half open like a laptop an iPhone Duo has a Mac's own keyboard and trackpad on its lower half.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI
import UIKit

struct ScreenPage: View {
    private let app = AppModel.shared
    @State private var screen: PhoneScreen
    @State private var door: Door
    /// A picture was drawn, and it is still there.
    @State private var hasPicture = false
    /// Less than all of it shows.
    @State private var isClose = false
    @State private var stage = ScreenStage()
    private let page: Page
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(link: PhoneLink) {
        let screen = PhoneScreen(link)
        page = .screen(mac: link.id)
        _screen = State(initialValue: screen)
        _door = State(initialValue: Door(screen.gate, reason: "See the screen of \(link.name)") { screen.unlock() })
    }

    /// Where the phone bends, when it stands half open like a laptop.
    @State private var bend: CGRect?

    var body: some View {
        let obstacle = screen.gate.obstacle, isLive = obstacle == nil && screen.state == .live, shows = isLive || (hasPicture && screen.comesBack)
        GeometryReader { space in
            let pad = bend == nil ? padHeight(in: space.size) : nil, hasMacKeys = bend != nil && screen.isInUse
            VStack(spacing: 0) {
                ZStack {
                    // (There from the start: it says how much room there is.)
                    ScreenBox(screen: screen, stage: stage, isShown: shows, isInUse: screen.isInUse, isWriting: screen.fingers.isWriting, takesKeys: app.fillsPage, hasPicture: $hasPicture, isClose: $isClose)
                        .opacity(isLive ? 1 : shows ? 0.45 : 0)
                        .scaleEffect(shows || isCalm ? 1 : 1.04)
                        .allowsHitTesting(isLive)
                        .accessibilityHidden(!isLive)
                        .accessibilityLabel("Screen of \(screen.link.name)")
                    if shows { if !isLive { LoopMark(side: 24).transition(.opacity) } } else if let obstacle { InTheWay(door: door, obstacle: obstacle, needs: "Its screen needs").transition(.opacity) } else { says.transition(.opacity) }
                }
                .frame(maxWidth: .infinity, minHeight: bend?.minY, maxHeight: bend?.minY ?? .infinity)
                if let bend, hasMacKeys { lower(half: space.size.height - bend.maxY).padding(.top, bend.height + 12).transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30))) }
                if let pad {
                    ScreenPad(screen: screen, stage: stage)
                        .onInk(corner: 22, shadow: 4)
                        .frame(height: pad)
                        .padding(.leading, 12)
                        .padding(.trailing, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                        .transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30)))
                }
            }
            .animation(isCalm ? .fade : Feel.quiet.animation, value: pad == nil)
            .frame(maxHeight: .infinity, alignment: .top)
            .animation(isCalm ? .fade : Feel.quiet.animation, value: bend)
            .animation(isCalm ? .fade : Feel.quiet.animation, value: hasMacKeys)
            .onChange(of: hasMacKeys, initial: true) { _, hasMacKeys in
                screen.fingers.hasMacKeys = hasMacKeys
                if hasMacKeys { screen.fingers.isWriting = false }
                // (The row of a folded phone has no ⇧ to show, or to let go with.)
                screen.fingers.forgetHeld()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(isCalm ? .fade : Feel.quiet.animation, value: isLive)
        .animation(.fade, value: obstacle)
        .animation(.fade, value: screen.state)
        .safeAreaInset(edge: .bottom, spacing: 0) { below(isLive).animation(isCalm ? .fade : Feel.quiet.animation, value: screen.isInUse) }
        // (After the row of keys: over the phone's keyboard that would hide the bend.)
        .lyingBend { place, _ in bend = place }
        .safeAreaInset(edge: .top, spacing: 0) { TopLine(title: name, mark: .pen(.screen), menu: hasMenu ? AnyView(menu) : nil) }
        .onPaper()
        .behind(door, paper: .paper) { screen.lock() }
        .onAppear {
            app.screens[page] = screen
            screen.onCopied = { copied($0) }
        }
        .onDisappear {
            screen.onCopied = nil
            if app.screens[page] === screen { app.screens[page] = nil }
            screen.lock()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: screen.changes, initial: true) { screen.refresh() }
        // Watching is using it.
        .onChange(of: isLive) { UIApplication.shared.isIdleTimerDisabled = isLive }
        .navigationTitle("Screen")
        .toolbar(.hidden, for: .navigationBar)
    }

    /// The display's, where there are several.
    private var name: String { screen.displays.count > 1 ? screen.displays.first { $0.id == screen.shown }?.name ?? screen.link.name : screen.link.name }
    private var hasMenu: Bool { screen.gate.obstacle == nil && (screen.state == .live || screen.displays.count > 1 || screen.link.hasTerminal) }

    /// What the picture leaves at the bottom, where that is enough for a trackpad.
    private func padHeight(in room: CGSize) -> CGFloat? {
        guard screen.isInUse, !isClose else { return nil }
        let display = screen.display, picture = (room.width - 24) * CGFloat(display.height) / CGFloat(max(display.width, 1)) + 24, left = room.height - picture - 16
        // (iOS' suggestions come and go over the keyboard: it only gets lower for them.)
        return left >= (screen.fingers.isWriting ? 66 : 110) ? left.rounded(.down) : nil
    }

    // MARK: Using it

    /// Half open like a laptop: a Mac's keyboard, and its trackpad in the middle under it.
    private func lower(half: CGFloat) -> some View {
        let fingers = screen.fingers, keys = min(250, (half - 40) * 0.6)
        return VStack(spacing: 14) {
            MacKeyboard(held: fingers.held, holder: .init(held: { fingers.held }, tap: { fingers.hold($0) }, down: { fingers.down($0, by: $1) }, up: { fingers.up($0, isCancelled: $1) })) { press, held in
                switch press {
                // (⌘⇧Z is Z with both held.)
                case .letter(let plain, let shown): fingers.type(held.subtracting(.shift).isEmpty ? shown : plain, with: held)
                case .key(let key): fingers.press(key, with: held)
                }
            }
            .frame(height: max(0, keys))
            .padding(.horizontal, 16)
            ScreenPad(screen: screen, stage: stage).onInk(corner: 22, shadow: 4).frame(maxWidth: 344, maxHeight: .infinity).padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A Mac's keys; where it is only seen, the way to them.
    @ViewBuilder private func below(_ isLive: Bool) -> some View {
        if screen.isInUse, screen.fingers.hasMacKeys {
        } else if screen.isInUse {
            ScreenKeys(fingers: screen.fingers).transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30)))
        } else if isLive {
            VStack(spacing: 10) {
                if screen.isAsked {
                    LoopMark(side: 22)
                    Text("Allow it on \(screen.link.name)").font(.headline2).multilineTextAlignment(.center)
                } else {
                    if screen.saidNo { Text("\(screen.link.name) said no.").soft() }
                    Button { screen.toggleControl() } label: { HStack(spacing: 8) { PenMark(.hand, side: 20); Text(screen.saidNo ? "Ask Again" : "Control") } }.buttonStyle(.inkSmall)
                }
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 24)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .animation(.fade, value: screen.isAsked)
            .transition(.opacity)
        }
    }

    private func paste() {
        guard UIPasteboard.general.hasStrings else { return screen.gate.problem = "There is no text to paste." }
        // (iOS asks the person here, where it does. After a no there is nothing to say that they don't know.)
        guard let text = UIPasteboard.general.string else { return }
        if !screen.fingers.paste(text) { screen.gate.problem = text.isEmpty ? "There is no text to paste." : "That is too much text to paste." }
    }

    private func copied(_ text: String?) {
        guard let text else { return screen.gate.problem = "Nothing was selected on \(screen.link.name)." }
        UIPasteboard.general.string = text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @ViewBuilder private var menu: some View {
        if screen.displays.count > 1 {
            Section {
                ForEach(screen.displays) { display in
                    Button { screen.show(display.id) } label: { if display.id == screen.shown { Label(display.name, systemImage: "checkmark") } else { Text(display.name) } }
                }
            }
        }
        if screen.state == .live {
            Section {
                Button(isClose ? "Zoom Out" : "Zoom In") { stage.view?.toggleZoom() }
                if screen.isInUse {
                    Button("Paste to Mac") { paste() }
                    Button("Copy from Mac") { screen.fingers.copy() }
                    Button("Only Look") { screen.toggleControl() }
                }
            }
        }
        if screen.link.hasTerminal { Button("Terminal") { app.openTerminal(on: screen.link.id) } }
    }

    private var says: some View {
        let says = screen.says
        return VStack(spacing: 18) {
            if says.isWorking { LoopMark(side: 26) }
            if !says.text.isEmpty { Text(says.text).multilineTextAlignment(.center).soft() }
            if let title = says.title { Button(title) { screen.tryAgain() }.buttonStyle(.inkSmall) }
        }
        .foregroundStyle(Color.ink)
        .padding(30)
        .frame(maxWidth: 440)
        .accessibilityElement(children: .contain)
    }
}

/// The keys of a Mac that a phone's keyboard hasn't got. ⌃, ⌥ and ⌘ are held for what comes next: a key, or a tap.
private struct ScreenKeys: View {
    let fingers: PhoneFingers

    var body: some View {
        PenKeyRow { isWide in
            PenKey("esc", name: "Escape") { fingers.press(.escape) }
            PenKey("tab", name: "Tab") { fingers.press(.tab) }
            held("⌃", "Control", .control)
            held("⌥", "Option", .option)
            held("⌘", "Command", .command)
            if isWide { held("⇧", "Shift", .shift) }
            PenArrows { way in
                let key: MacKey = switch way { case .left: .left; case .right: .right; case .up: .up; case .down: .down }
                fingers.press(key)
            }
        }
    }

    private func held(_ word: String, _ name: String, _ modifier: RemoteModifiers) -> some View {
        PenKey(word, name: name, isHeld: fingers.held.contains(modifier)) { fingers.hold(modifier) }
    }
}
