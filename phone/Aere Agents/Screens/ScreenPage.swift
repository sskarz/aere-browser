//
//  ScreenPage.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) A Mac's screen: as wide as the page, closer with two fingers or two taps. Its name at the top leads to its
//  other displays and its terminals. What is in the way shows in its place (Door.swift), and so does why that Mac has nothing to show.
//
//  Where that Mac allows it, it is used too: fingers on the picture, a trackpad under it where there is room, and a row of a Mac's keys. The
//  button at the top brings the phone's keyboard. Half open like a laptop an iPhone Duo is one: the picture has the whole upper half, from edge to
//  edge and without the clock, and a Mac's own keyboard, its trackpad and the page's buttons are on the lower one.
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
    @Environment(\.colorScheme) private var scheme

    init(link: PhoneLink) {
        let screen = PhoneScreen(link)
        page = .screen(mac: link.id)
        _screen = State(initialValue: screen)
        _door = State(initialValue: Door(screen.gate, reason: "See the screen of \(link.name)") { screen.unlock() })
    }

    /// Where the phone bends, when it stands half open like a laptop: on the screen, and how much of the page is above it.
    @State private var bend: CGRect?
    @State private var above: CGFloat?
    /// The same bend, while the picture has the half above it.
    @State private var half: CGRect?
    @State private var turning: Task<Void, Never>?

    var body: some View {
        let obstacle = screen.gate.obstacle, isLive = obstacle == nil && screen.state == .live, shows = isLive || (hasPicture && screen.comesBack)
        GeometryReader { space in
            let pad = bend == nil && half == nil ? padHeight(in: space.size) : nil, hasMacKeys = half != nil && screen.isInUse
            VStack(spacing: 0) {
                ZStack {
                    // (There from the start: it says how much room there is.)
                    ScreenBoxInMotion(fill: half == nil ? 0 : 1) { fill in ScreenBox(screen: screen, stage: stage, isShown: shows, isInUse: screen.isInUse, isWriting: screen.fingers.isWriting, takesKeys: app.fillsPage, fill: fill, hasPicture: $hasPicture, isClose: $isClose) }
                        .opacity(isLive ? 1 : shows ? 0.45 : 0)
                        .scaleEffect(shows || isCalm ? 1 : 1.04)
                        .allowsHitTesting(isLive)
                        .accessibilityHidden(!isLive)
                        .accessibilityLabel("Screen of \(screen.link.name)")
                    if shows { if !isLive { LoopMark(side: 24).environment(\.colorScheme, half == nil ? scheme : .dark).transition(.opacity) } } else if let obstacle { InTheWay(door: door, obstacle: obstacle, needs: "Its screen needs").transition(.opacity) } else { says.transition(.opacity) }
                }
                // (`above` only where words stand in the picture's place: the picture goes to its half in one glide.)
                .frame(maxWidth: .infinity, minHeight: half?.midY ?? (shows ? nil : above), maxHeight: half?.midY ?? (shows ? nil : above) ?? .infinity)
                .background { Color.black.opacity(half == nil ? 0 : 1) }
                if let half { lower(isLive, height: space.size.height - half.maxY).padding(.top, half.height / 2 + 12).transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30))) }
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
        .safeAreaInset(edge: .bottom, spacing: 0) { below(isLive, isHalf: half != nil).animation(isCalm ? .fade : Feel.quiet.animation, value: screen.isInUse) }
        // (After the row of keys: over the phone's keyboard that would hide the bend.)
        .lyingBend { place, _, top in
            above = place?.minY
            // (In whole points: while the page moves the two are a hair apart.)
            bend = place.map { CGRect(x: 0, y: ($0.minY + top).rounded(), width: $0.width.rounded(), height: $0.height.rounded()) }
        }
        .ignoresSafeArea(.container, edges: half == nil ? [] : .top)
        .safeAreaInset(edge: .top, spacing: 0) { if half == nil { TopLine(title: name, mark: .pen(.screen), menu: hasMenu ? AnyView(menu) : nil).transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.1)))) } }
        // (A finger from the top edge is that Mac's first.)
        .defersSystemGestures(on: half == nil ? [] : .top)
        // (Once there is a picture for it.)
        .onChange(of: shows ? bend : nil, initial: true) { _, bend in turn(to: bend) }
        .onPaper()
        .behind(door, paper: .paper) { screen.lock() }
        .onAppear {
            app.screens[page] = screen
            screen.hasHalf = half != nil
            turn(to: shows ? bend : nil)
            screen.onCopied = { copied($0) }
        }
        .onDisappear {
            screen.onCopied = nil
            screen.hasHalf = false
            turning?.cancel()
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

    /// Folded, or opened again. When the clock comes back iOS moves the page down by its row all at once. The picture over the whole half doesn't follow
    /// that, so the clock comes first, and then the picture glides back below it.
    private func turn(to bend: CGRect?) {
        turning?.cancel()
        // (Also when it is folded again before the glide began.)
        if screen.hasHalf != (bend != nil) { withAnimation(.easeInOut(duration: bend == nil ? 0.2 : 0.1)) { screen.hasHalf = bend != nil } }
        guard bend != half else { return }
        let glide = isCalm ? Animation.fade : Feel.quiet.animation
        if bend != nil { return withAnimation(glide) { half = bend } }
        turning = Task {
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            withAnimation(glide) { half = nil }
        }
    }

    // MARK: Using it

    /// Half open like a laptop: a Mac's keyboard, and its trackpad in the middle under it. The page's buttons stand beside that, in the same place
    /// whether the Mac is used or only seen.
    private func lower(_ isLive: Bool, height: CGFloat) -> some View {
        let keys = max(0, min(250, (height - 40) * 0.6))
        return VStack(spacing: 14) {
            ZStack { if screen.isInUse { keyboard.transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30))) } }.frame(maxWidth: .infinity).frame(height: keys)
            HStack(alignment: .top, spacing: 22) {
                Button { app.goBack() } label: { ownMark(.back) }.buttonStyle(.press).accessibilityLabel("Back")
                ZStack {
                    if screen.isInUse {
                        ScreenPad(screen: screen, stage: stage).onInk(corner: 22, shadow: 4).transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30)))
                    } else if isLive { wayToUse.transition(.opacity) }
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .frame(maxWidth: 344, maxHeight: .infinity)
                Menu { menu } label: { ownMark(.more) }.buttonStyle(.press).accessibilityLabel(name).opacity(hasMenu ? 1 : 0).disabled(!hasMenu).accessibilityHidden(!hasMenu)
            }
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// As those over any other page.
    private func ownMark(_ icon: PenIcon) -> some View {
        PenMark(icon, side: 22).foregroundStyle(Color.ink).frame(width: 46, height: 46).onInk(corner: 23, shadow: 3).contentShape(.circle).dynamicTypeSize(.large)
    }

    private var keyboard: some View {
        let fingers = screen.fingers
        return MacKeyboard(held: fingers.held, holder: .init(held: { fingers.held }, tap: { fingers.hold($0) }, down: { fingers.down($0, by: $1) }, up: { fingers.up($0, isCancelled: $1) })) { press, held in
            switch press {
            // (⌘⇧Z is Z with both held.)
            case .letter(let plain, let shown): fingers.type(held.subtracting(.shift).isEmpty ? shown : plain, with: held)
            case .key(let key): fingers.press(key, with: held)
            }
        }
        .padding(.horizontal, 16)
    }

    /// A Mac's keys; where it is only seen, the way to them.
    @ViewBuilder private func below(_ isLive: Bool, isHalf: Bool) -> some View {
        if isHalf {
            // On the lower half.
        } else if screen.isInUse {
            ScreenKeys(fingers: screen.fingers).transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30)))
        } else if isLive {
            wayToUse.padding(.horizontal, 24).padding(.bottom, 14).frame(maxWidth: .infinity).transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.1))))
        }
    }

    private var wayToUse: some View {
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
        .animation(.fade, value: screen.isAsked)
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
