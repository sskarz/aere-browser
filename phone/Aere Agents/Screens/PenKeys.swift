//
//  PenKeys.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) A row of keys that a phone's keyboard hasn't got, right above it: a terminal's and a Mac's screen's look
//  and feel the same.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

/// As many keys as there is room for.
struct PenKeyRow<Keys: View>: View {
    @ViewBuilder let keys: (_ isWide: Bool) -> Keys
    @Environment(\.homeRoom) private var room
    @Environment(\.isOverKeyboard) private var isOverKeyboard

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) { keys(true) }.frame(minWidth: 500)
            HStack(spacing: 7) { keys(false) }
        }
        .dynamicTypeSize(.large)
        .frame(maxWidth: 680)
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, isOverKeyboard ? 7 : max(0, 10 - room))
        .frame(maxWidth: .infinity)
    }
}

struct PenKey: View {
    private let word: String
    private let name: String
    /// For what comes next.
    private let isHeld: Bool
    private let press: () -> Void

    init(_ word: String, name: String, isHeld: Bool = false, press: @escaping () -> Void) {
        self.word = word
        self.name = name
        self.isHeld = isHeld
        self.press = press
    }

    var body: some View {
        Button(action: press) {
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
}

/// All four on one key: left and right at its ends, up and down between them. They go on while they are held.
struct PenArrows: View {
    enum Way { case left, right, up, down }
    let press: (Way) -> Void

    var body: some View {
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

    private func arrow(_ way: Way, _ name: String, turn: Double) -> some View {
        Button { press(way) } label: {
            PenMark(.down, side: 12, weight: 3.4).rotationEffect(.degrees(turn)).foregroundStyle(Color.ink).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        }
        .buttonStyle(.press)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(name)
    }
}
