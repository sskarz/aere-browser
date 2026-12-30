//
//  Door.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) In front of a Mac's terminals and its screen, the same for both: Face ID on every visit, and again when
//  the phone was locked or the app was left; nothing of them in the app switcher's picture; and what else stands in the way, in the page's
//  middle (`PhoneGate.Obstacle`). Whoever wants can switch Face ID off for them in Settings, with Face ID.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI
import UIKit

@MainActor @Observable
final class Door {
    let gate: PhoneGate
    /// Face ID is asked for.
    private(set) var isUnlocking = false
    /// This iPhone has no passcode.
    private(set) var isOpenToAll = false
    /// Its page is on screen.
    fileprivate(set) var isThere = false
    /// The app was left with the page open.
    @ObservationIgnored fileprivate var wasAway = false
    @ObservationIgnored private let reason: String
    @ObservationIgnored private let open: () -> Void

    init(_ gate: PhoneGate, reason: String, open: @escaping () -> Void) {
        self.gate = gate
        self.reason = reason
        self.open = open
    }

    func unlock() {
        guard !isUnlocking, !gate.isUnlocked else { return }
        guard Owner.guardsMacs else { return open() }
        isUnlocking = true
        isOpenToAll = false
        Task {
            let answer = await Owner.confirm(reason)
            isUnlocking = false
            // The page or the phone may have gone away meanwhile.
            guard isThere, UIApplication.shared.applicationState != .background else { return }
            switch answer {
            case .yes: open()
            case .no: break
            // (Nothing real happens on the pretend Mac.)
            case .noPasscode: if AppModel.shared.demo != nil { open() } else { isOpenToAll = true }
            }
        }
    }
}

extension View {
    /// `lock`: the phone or the app is left. `paper`: what covers the page in the app switcher.
    func behind(_ door: Door, paper: Color, lock: @escaping () -> Void) -> some View { modifier(BehindDoor(door: door, paper: paper, lock: lock)) }
}

private struct BehindDoor: ViewModifier {
    let door: Door
    let paper: Color
    let lock: () -> Void
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .overlay { paper.opacity(phase == .active ? 0 : 1).animation(nil, value: phase).ignoresSafeArea().allowsHitTesting(false) }
            .background {
                Color.clear.alert("It didn\u{2019}t work", isPresented: Binding { door.gate.problem != nil } set: { if !$0 { door.gate.problem = nil } }) { Button("OK") {} } message: { Text(door.gate.problem ?? "") }.inkQuestion()
            }
            .onAppear {
                door.isThere = true
                door.unlock()
            }
            .onDisappear { door.isThere = false }
            .onChange(of: phase) {
                if phase == .background {
                    door.wasAway = true
                    Keyboard.putAway()
                    var atOnce = Transaction()
                    atOnce.disablesAnimations = true
                    withTransaction(atOnce) { lock() }
                } else if phase == .active, door.wasAway {
                    door.wasAway = false
                    door.unlock()
                }
            }
    }
}

/// What the person does about it, or waits for.
struct InTheWay: View {
    let door: Door
    let obstacle: PhoneGate.Obstacle
    /// "Terminals need": a newer Aere there.
    let needs: String

    var body: some View {
        let link = door.gate.link
        VStack(spacing: 18) {
            switch obstacle {
            case .locked:
                PenMark(.face, side: 46, weight: 2).soft()
                if door.isOpenToAll { words("This iPhone has no passcode, so anyone holding it could use your Mac. Set one in Settings first.") }
                Button("Unlock") { door.unlock() }.buttonStyle(.inkSmall).opacity(door.isUnlocking ? 0 : 1).disabled(door.isUnlocking)
            case .connecting:
                LoopMark(side: 26)
                words("Connecting to \(link.name)")
            case .away(let why): words(why)
            case .cannot: words("\(needs) a newer Aere on \(link.name).")
            case .asks(let isAsked, let saidNo):
                MacMark(link: link, side: 92, hasLamp: false)
                if isAsked {
                    Text("Allow it on \(link.name)").font(.headline2).multilineTextAlignment(.center)
                    LoopMark(side: 24)
                } else {
                    if saidNo { words("\(link.name) said no.") }
                    Button(saidNo ? "Ask Again" : "Ask \(link.name)") { door.gate.ask() }.buttonStyle(.inkSmall)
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
