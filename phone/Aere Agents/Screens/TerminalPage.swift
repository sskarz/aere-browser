//
//  TerminalPage.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) The terminals of a project, of a chat with a folder, or of a whole Mac: one fills the page, its name at the
//  top leads to the others, and the keys a phone hasn't got are in a row over the keyboard. Dark in both looks, as on the Mac. What stands in
//  the way shows in its place (`PhoneTerminals.Obstacle`): Face ID, the line, the yes at that Mac.
//
//  It is as good as sitting at that Mac, so Face ID is asked for on every visit, and again when the phone was locked or the app was left.
//  Whoever wants can switch that off in Settings, with Face ID.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

struct TerminalPage: View {
    let page: Page
    private let app = AppModel.shared
    @State private var terminals: PhoneTerminals
    @State private var isUnlocking = false
    /// This iPhone has no passcode.
    @State private var isOpenToAll = false
    /// The app was left with the page open.
    @State private var wasAway = false
    @State private var isThere = false
    @State private var hasControl = false
    @State private var ending: RemoteTerminal?
    /// One came in front while something was in the way.
    @State private var wantsKeyboard = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(link: PhoneLink, page: Page) {
        self.page = page
        var scope = PhoneTerminals.Scope()
        if case .terminal(_, let project, let chat) = page, project != RemoteWire.noProject || chat != nil { scope = .init(project: project, chat: chat) }
        _terminals = State(initialValue: PhoneTerminals(link, scope))
    }

    var body: some View {
        let obstacle = terminals.obstacle, shown = terminals.shown, titles = TerminalInk.titles(shown)
        // While the line comes back it stays, only dimmed.
        let front = obstacle == nil || obstacle == .connecting ? terminals.front : nil
        ZStack {
            if let front {
                TerminalBox(terminal: front, onLink: { openURL($0) }, onControl: { hasControl = $0 })
                    .opacity(obstacle == nil ? 1 : 0.45)
                    .allowsHitTesting(obstacle == nil)
                    .transition(isCalm ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(x: 26)), removal: .opacity))
                    .onAppear { takeKeyboard() }
                    // (Last: what stands after it is told of the first terminal alone.)
                    .id(front.id)
            }
            if let obstacle {
                if front == nil { InTheWay(terminals: terminals, obstacle: obstacle, isUnlocking: isUnlocking, isOpenToAll: isOpenToAll, unlock: unlock).transition(.opacity) } else { LoopMark(side: 24).transition(.opacity) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(isCalm ? .fade : Feel.quiet.animation, value: terminals.selected)
        .animation(.fade, value: obstacle)
        // Not in the app switcher's picture.
        .overlay { Self.paper.opacity(phase == .active ? 0 : 1).animation(nil, value: phase).allowsHitTesting(false) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if obstacle == nil || front != nil {
                TerminalKeys(hasControl: hasControl) { key in screen?.press(key) } control: { screen?.holdControl(!hasControl) }
                    .disabled(obstacle != nil)
                    .transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30)))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            // (What runs there isn't for the app switcher's picture either, nor for whoever holds a locked phone.)
            TopLine(title: front == nil || phase != .active ? "Terminal" : terminals.selected.flatMap { titles[$0] } ?? "Terminal", mark: .pen(.terminal), menu: obstacle == nil ? AnyView(menu(shown, titles)) : nil)
        }
        .background { Self.paper.ignoresSafeArea(edges: app.fillsPage ? .all : .vertical) }
        .environment(\.colorScheme, .dark)
        .background { ClockInk(style: isThere && app.fillsPage ? .lightContent : nil, hasStrip: true).accessibilityHidden(true) }
        .background {
            Color.clear.alert("End \(ending?.name ?? "")?", isPresented: Binding { ending != nil } set: { if !$0 { ending = nil } }, presenting: ending) { terminal in
                Button("End", role: .destructive) { terminals.close(terminal.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("It is running in this terminal.") }
                .inkQuestion()
        }
        .background {
            Color.clear.alert("It didn\u{2019}t work", isPresented: Binding { terminals.problem != nil } set: { if !$0 { terminals.problem = nil } }) { Button("OK") {} } message: { Text(terminals.problem ?? "") }.inkQuestion()
        }
        .onAppear {
            isThere = true
            app.terminals[page] = terminals
            terminals.onEmpty = { app.leave(terminals: page) }
            unlock()
        }
        .onDisappear {
            isThere = false
            terminals.leave()
            if app.terminals[page] === terminals { app.terminals[page] = nil }
        }
        .onChange(of: terminals.changes, initial: true) { terminals.refresh() }
        .onChange(of: obstacle == nil) { if terminals.obstacle != nil { ending = nil } else if wantsKeyboard { takeKeyboard() } }
        .onChange(of: phase) {
            // (Its question names what runs there.)
            if phase != .active { ending = nil }
            if phase == .background {
                wasAway = true
                Keyboard.putAway()
                var atOnce = Transaction()
                atOnce.disablesAnimations = true
                withTransaction(atOnce) { terminals.lock() }
            } else if phase == .active, wasAway {
                wasAway = false
                unlock()
            }
        }
        .navigationTitle("Terminal")
        .toolbar(.hidden, for: .navigationBar)
    }

    static let paper = Color(uiColor: UIColor(hex: TerminalInk.paper))

    private var screen: TerminalScreen? { terminals.front?.screen as? TerminalScreen }

    /// Once it is on the page. Beside its chat the person may want to read both.
    private func takeKeyboard() {
        hasControl = false
        guard app.fillsPage else { return }
        Task {
            wantsKeyboard = isThere && terminals.obstacle != nil
            if isThere, !wantsKeyboard { screen?.focus() }
        }
    }

    private func unlock() {
        guard !isUnlocking, !terminals.isUnlocked else { return }
        guard Owner.guardsTerminals else { return terminals.unlock() }
        isUnlocking = true
        isOpenToAll = false
        Task {
            let answer = await Owner.confirm("Open a terminal on \(terminals.link.name)")
            isUnlocking = false
            // The page or the phone may have gone away meanwhile.
            guard isThere, UIApplication.shared.applicationState != .background else { return }
            switch answer {
            case .yes: terminals.unlock()
            case .no: break
            // (Nothing real happens on the pretend Mac.)
            case .noPasscode: if app.demo != nil { terminals.unlock() } else { isOpenToAll = true }
            }
        }
    }

    @ViewBuilder private func menu(_ shown: [RemoteTerminal], _ titles: [UUID: String]) -> some View {
        Section {
            ForEach(shown) { terminal in
                Button { terminals.select(terminal.id) } label: { if terminal.id == terminals.selected { Label(titles[terminal.id] ?? terminal.name, systemImage: "checkmark") } else { Text(titles[terminal.id] ?? terminal.name) } }
            }
        }
        Section {
            Button("New Terminal") { terminals.openNew() }
            if let front = shown.first(where: { $0.id == terminals.selected }) {
                Button("Close Terminal", role: .destructive) { if front.isBusy { ending = front } else { terminals.close(front.id) } }
            }
        }
    }
}

/// What the person does about it, or waits for.
private struct InTheWay: View {
    let terminals: PhoneTerminals
    let obstacle: PhoneTerminals.Obstacle
    let isUnlocking: Bool
    let isOpenToAll: Bool
    let unlock: () -> Void

    var body: some View {
        let link = terminals.link
        VStack(spacing: 18) {
            switch obstacle {
            case .locked:
                PenMark(.face, side: 46, weight: 2).soft()
                if isOpenToAll { words("This iPhone has no passcode, so anyone holding it could use your Mac. Set one in Settings first.") }
                Button("Unlock", action: unlock).buttonStyle(.inkSmall).opacity(isUnlocking ? 0 : 1).disabled(isUnlocking)
            case .connecting:
                LoopMark(side: 26)
                words("Connecting to \(link.name)")
            case .away(let why): words(why)
            case .cannot: words("Terminals need a newer Aere on \(link.name).")
            case .asks(let isAsked, let saidNo):
                MacMark(link: link, side: 92, hasLamp: false)
                if isAsked {
                    Text("Allow it on \(link.name)").font(.headline2).multilineTextAlignment(.center)
                    LoopMark(side: 24)
                } else {
                    if saidNo { words("\(link.name) said no.") }
                    Button(saidNo ? "Ask Again" : "Ask \(link.name)") { terminals.ask() }.buttonStyle(.inkSmall)
                }
            }
        }
        .foregroundStyle(Color.ink)
        .padding(30)
        .frame(maxWidth: 440)
        .accessibilityElement(children: .contain)
    }

    private func words(_ text: String) -> some View { Text(text).multilineTextAlignment(.center).soft() }
}

/// The keys that a phone's keyboard hasn't got, right above it.
private struct TerminalKeys: View {
    let hasControl: Bool
    let press: (TerminalKey) -> Void
    let control: () -> Void
    @Environment(\.homeRoom) private var room
    @Environment(\.isOverKeyboard) private var isOverKeyboard

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(["/", "-", "|", "~"]).frame(minWidth: 500)
            row(["/", "-"])
        }
        .dynamicTypeSize(.large)
        .frame(maxWidth: 680)
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, isOverKeyboard ? 7 : max(0, 10 - room))
        .frame(maxWidth: .infinity)
    }

    private func row(_ letters: [String]) -> some View {
        HStack(spacing: 7) {
            key("esc", name: "Escape") { press(.esc) }
            key("tab", name: "Tab") { press(.tab) }
            key("ctrl", name: "Control", isHeld: hasControl, control)
            ForEach(letters, id: \.self) { letter in key(letter, name: letter) { press(.letter(letter)) } }
            arrows
        }
    }

    private func key(_ word: String, name: String, isHeld: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(word).font(.system(size: 15.5, weight: .heavy, design: .rounded))
                .foregroundStyle(isHeld ? Color.card : .ink)
                .frame(maxWidth: 86, minHeight: 44)
                .background(isHeld ? Color.ink : .card, in: .rect(cornerRadius: 13, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.ink, lineWidth: 2) }
                .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isHeld ? .isSelected : [])
        .animation(.fade, value: isHeld)
    }

    /// All four on one key: left and right at its ends, up and down between them. They go on while they are held.
    private var arrows: some View {
        HStack(spacing: 0) {
            arrow(.left, "Left", turn: 90).frame(width: 30)
            VStack(spacing: 0) {
                arrow(.up, "Up", turn: 180)
                arrow(.down, "Down", turn: 0)
            }
            .frame(width: 26)
            arrow(.right, "Right", turn: -90).frame(width: 30)
        }
        .frame(width: 86, height: 44)
        .background(Color.card, in: .rect(cornerRadius: 13, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.ink, lineWidth: 2).allowsHitTesting(false) }
    }

    private func arrow(_ key: TerminalKey, _ name: String, turn: Double) -> some View {
        Button { press(key) } label: {
            PenMark(.down, side: 12, weight: 3.4).rotationEffect(.degrees(turn)).foregroundStyle(Color.ink).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        }
        .buttonStyle(.press)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(name)
    }
}
