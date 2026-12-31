//
//  TerminalPage.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) The terminals of a project, of a chat with a folder, or of a whole Mac: one fills the page, its name at the
//  top leads to the others, and the keys a phone hasn't got are in a row over the keyboard. Dark in both looks, as on the Mac. What stands in
//  the way shows in its place, Face ID first (Door.swift).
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
    @State private var door: Door
    @State private var hasControl = false
    /// Those of the Mac's keyboard.
    @State private var modifiers = PhoneModifiers()
    /// Half open like a laptop: a Mac's keyboard is on the lower half (`height`: from the bend down, `width`: the bend's own).
    @State private var fold = CGSize.zero
    @State private var ending: RemoteTerminal?
    /// One came in front while something was in the way.
    @State private var wantsKeyboard = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.clockStrip) private var strip

    init(link: PhoneLink, page: Page) {
        self.page = page
        var scope = PhoneTerminals.Scope()
        if case .terminal(_, let project, let chat) = page, project != RemoteWire.noProject || chat != nil { scope = .init(project: project, chat: chat) }
        let terminals = PhoneTerminals(link, scope)
        _terminals = State(initialValue: terminals)
        _door = State(initialValue: Door(terminals.gate, reason: "Open a terminal on \(link.name)") { terminals.unlock() })
    }

    var body: some View {
        let obstacle = terminals.obstacle, shown = terminals.shown, titles = TerminalInk.titles(shown)
        // While the line comes back it stays, only dimmed.
        let front = obstacle == nil || obstacle == .connecting ? terminals.front : nil
        ZStack {
            if let front {
                TerminalBox(terminal: front, onLink: { openURL($0) }, hasMacKeys: fold != .zero, onControl: { hasControl = $0 })
                    .opacity(obstacle == nil ? 1 : 0.45)
                    .allowsHitTesting(obstacle == nil)
                    .transition(isCalm ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(x: 26)), removal: .opacity))
                    .onAppear { takeKeyboard() }
                    // (Last: what stands after it is told of the first terminal alone.)
                    .id(front.id)
            }
            if let obstacle {
                if front == nil { InTheWay(door: door, obstacle: obstacle, needs: "Terminals need").padding(.bottom, fold.height).transition(.opacity) } else { LoopMark(side: 24).transition(.opacity) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(isCalm ? .fade : Feel.quiet.animation, value: terminals.selected)
        .animation(.fade, value: obstacle)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if obstacle == nil || front != nil {
                keys
                    .disabled(obstacle != nil)
                    .allowsHitTesting(obstacle == nil)
                    .transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 30)))
            }
        }
        .lyingBend { bend, room, _ in fold = bend.map { CGSize(width: $0.height, height: room.height - $0.minY) } ?? .zero }
        .onChange(of: fold == .zero) {
            modifiers.reset()
            takeKeyboard()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            // (What runs there isn't for the app switcher's picture either, nor for whoever holds a locked phone.)
            TopLine(title: front == nil || phase != .active ? "Terminal" : terminals.selected.flatMap { titles[$0] } ?? "Terminal", mark: .pen(.terminal), paper: Self.paper, menu: obstacle == nil ? AnyView(menu(shown, titles)) : nil)
        }
        .background { Self.paper.ignoresSafeArea(edges: app.fillsPage ? .all : [.vertical, .trailing]) }
        .environment(\.colorScheme, .dark)
        .background { ClockInk(style: door.isThere && (app.fillsPage || (app.isTerminalInPanel && strip == .trailing)) ? .lightContent : nil, hasStrip: true).accessibilityHidden(true) }
        .background {
            Color.clear.alert("End \(ending?.name ?? "")?", isPresented: Binding { ending != nil } set: { if !$0 { ending = nil } }, presenting: ending) { terminal in
                Button("End", role: .destructive) { terminals.close(terminal.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("It is running in this terminal.") }
                .inkQuestion()
        }
        .behind(door, paper: Self.paper) { terminals.lock() }
        .onAppear {
            app.terminals[page] = terminals
            terminals.onEmpty = { app.leave(terminals: page) }
        }
        .onDisappear {
            terminals.leave()
            if app.terminals[page] === terminals { app.terminals[page] = nil }
        }
        .onChange(of: terminals.changes, initial: true) { terminals.refresh() }
        .onChange(of: obstacle == nil) { if terminals.obstacle != nil { ending = nil } else if wantsKeyboard { takeKeyboard() } }
        // (Its question names what runs there.)
        .onChange(of: phase) { if phase != .active { ending = nil } }
        .navigationTitle("Terminal")
        .toolbar(.hidden, for: .navigationBar)
    }

    static let paper = Color(uiColor: UIColor(hex: TerminalInk.paper))

    private var screen: TerminalScreen? { terminals.front?.screen as? TerminalScreen }

    /// Over the phone's keyboard, or in its place.
    @ViewBuilder private var keys: some View {
        if fold == .zero {
            TerminalKeys(hasControl: hasControl) { key in screen?.press(key) } control: { screen?.holdControl(!hasControl) }
        } else {
            MacKeyboard(modifiers: [.shift, .control], held: modifiers.held, holder: .init(held: { modifiers.held }, tap: { modifiers.tap($0) }, down: { modifiers.down($0, by: $1) }, up: { modifiers.up($0, isCancelled: $1) })) { press, held in
                let key: TerminalKey = switch press {
                // (As printed: ⌃_ is ⌃ and ⇧ with the - key.)
                case .letter(_, let shown): .letter(shown)
                case .key(.return): .enter
                case .key(.tab): held.contains(.shift) ? .backTab : .tab
                case .key(.delete): .delete
                case .key(.escape): .esc
                case .key(.left): .left
                case .key(.right): .right
                case .key(.up): .up
                case .key(.down): .down
                }
                screen?.press(key, with: held)
                modifiers.wereUsed()
            }
            .frame(height: min(300, max(0, fold.height - fold.width - 40)))
            .padding(.horizontal, 16)
            .padding(.top, fold.width + 14)
            .frame(maxWidth: .infinity, maxHeight: fold.height, alignment: .top)
            .frame(height: fold.height, alignment: .top)
        }
    }

    /// Once it is on the page. Beside its chat the person may want to read both.
    private func takeKeyboard() {
        // (Also in the terminal itself: else the next D ends its shell.)
        hasControl = false
        screen?.holdControl(false)
        guard app.fillsPage else { return }
        Task {
            wantsKeyboard = door.isThere && terminals.obstacle != nil
            if door.isThere, !wantsKeyboard { screen?.focus() }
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

/// The keys that a phone's keyboard hasn't got, right above it.
private struct TerminalKeys: View {
    let hasControl: Bool
    let press: (TerminalKey) -> Void
    let control: () -> Void

    var body: some View {
        PenKeyRow { isWide in
            PenKey("esc", name: "Escape") { press(.esc) }
            PenKey("tab", name: "Tab") { press(.tab) }
            PenKey("ctrl", name: "Control", isHeld: hasControl, press: control)
            ForEach(isWide ? ["/", "-", "|", "~"] : ["/", "-"], id: \.self) { letter in PenKey(letter, name: letter) { press(.letter(letter)) } }
            PenArrows { way in
                let key: TerminalKey = switch way { case .left: .left; case .right: .right; case .up: .up; case .down: .down }
                press(key)
            }
        }
    }
}
