//
//  Composer.swift
//  Aere Agents
//
//  Something new for an agent: what it should do, who does it, and on which Mac. All of it is in the box and the line below it. What is pressed
//  there opens one card over the box (`SetupCard`), where a press counts at once: there is nothing to save.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct Composer: View {
    @FocusState private var isFocused: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        @Bindable var app = app
        let to = app.addressee
        VStack(alignment: .leading, spacing: 5) {
            InkBar {
                VStack(alignment: .leading, spacing: 0) {
                    TextField("Ask, or describe a job", text: $app.message.text, prompt: Text("Ask, or describe a job").foregroundStyle(Color.inkSoft), axis: .vertical).lineLimit(1...(height == .compact ? 2 : 6)).focused($isFocused)
                        // Made anew for another size of letters: it kept the height it had for larger ones.
                        .id(textSize)
                        .padding(.horizontal, 17).padding(.top, 14).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect).onTapGesture { isFocused = true }
                    HStack(alignment: .bottom, spacing: 0) {
                        WhoChip(to: to).padding(.leading, 7)
                        Spacer(minLength: 4)
                        SendButton(isOn: !app.message.isEmpty && to != nil, height: 48) { withAnimation(.fade) { app.sendMessage() } }
                    }
                }
            }
            .place("composer")
            .overlay(alignment: .topLeading) {
                ZStack {
                    if let setup = app.setup {
                        SetupCard(setup: setup).id(setup)
                            .transition(isCalm ? .opacity : .scale(scale: 0.3, anchor: UnitPoint(x: 0.12, y: 1)).combined(with: .opacity))
                    }
                }
                .alignmentGuide(.top) { $0[.bottom] + 11 }
            }
            .zIndex(1)
            if !isFocused || height != .compact { WhereLine(link: app.addressedMac) { app.pickMac() }.opacity(app.setup == .who ? 0.5 : 1) }
        }
        .standsAtBottom(isWriting: isFocused)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(Feel.panel.moving(isCalm) ?? .fade, value: app.setup)
        .animation(.fade, value: isFocused)
        .onAppear { app.bringMessageBack() }
        .onChange(of: isFocused) { if isFocused { app.write() } else if app.isWriting { app.stopWriting() } }
        .onChange(of: app.isWriting, initial: true) { if isFocused != app.isWriting { isFocused = app.isWriting } }
        // The card has the room of the keyboard.
        .onChange(of: app.setup) { if app.setup != nil { isFocused = false } }
        .accessibilityAction(.escape) { app.setup = nil; app.stopWriting() }
    }
}

extension AppModel {
    /// With one Mac there is nothing to pick: all there is to know about it, then.
    func pickMac() {
        if shown.links.count > 1 { setup = setup == .mac ? nil : .mac } else if demo == nil { sheet = .macs }
    }

    func name(of to: Addressee?) -> String {
        switch to {
        case .agent(let mac, let kind)?: shown[mac]?.agents?.first { $0.kind == kind }?.name ?? AgentBrandMark.forAgent(kind).map(\.name) ?? kind
        case .project(let mac, let id)?: shown[mac]?.project(id)?.name ?? ""
        case nil: ""
        }
    }
}

private extension AgentBrandMark {
    /// Until its Mac says how it is called there.
    var name: String {
        switch self {
        case .claude: "Claude Code"
        case .opencode: "OpenCode"
        default: rawValue.capitalized
        }
    }
}

private struct WhoMark: View {
    let to: Addressee
    var side: CGFloat = 19
    @Environment(AppModel.self) private var app
    var body: some View {
        switch to {
        case .agent(_, let kind): AgentMark(kind: kind, side: side)
        case .project(let mac, let id): ProjectMark(stored: app.shown[mac]?.project(id)?.icon, side: side + 3)
        }
    }
}

/// Who gets it.
private struct WhoChip: View {
    let to: Addressee?
    @Environment(AppModel.self) private var app

    var body: some View {
        let looks = app.addressedMac?.looksForAgents == true || app.shown.links.allSatisfy { !$0.isFresh && $0.trouble == nil }
        Button { app.setup = app.setup == .who ? nil : .who } label: {
            HStack(spacing: 8) {
                if let to {
                    WhoMark(to: to)
                    Text(verbatim: app.name(of: to)).lineLimit(1)
                } else if looks { LoopMark(side: 17) } else { Text("Pick an agent").lineLimit(1) }
                if to != nil || !looks { PenMark(.down, side: 11, weight: 3).rotationEffect(.degrees(app.setup == .who ? 180 : 0)).opacity(0.7) }
            }
            .font(.system(.subheadline, design: .rounded, weight: .heavy))
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .background { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.ink.opacity(app.setup == .who ? 0.1 : 0)) }
            .frame(minHeight: 48)
            .contentShape(.rect)
            .id(to)
            .transition(.opacity)
        }
        .buttonStyle(.press)
        .disabled(to == nil && looks)
        .animation(.fade, value: to)
        .accessibilityLabel(to == nil ? "Pick an agent" : app.name(of: to))
        .accessibilityHint("Picks who does it")
    }
}

/// Where it runs, below the box. `press` nil: that is so.
struct WhereLine: View {
    let link: PhoneLink?
    var press: (() -> Void)?

    var body: some View {
        if let link {
            HStack(spacing: 4) {
                if let press { Button(action: press) { mac(link) }.buttonStyle(.press).accessibilityHint("Picks the Mac it runs on") } else { mac(link) }
            }
            .padding(.leading, 6)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }

    private func mac(_ link: PhoneLink) -> some View {
        HStack(spacing: 7) {
            MacMark(link: link)
            Text(verbatim: link.name).font(.system(.footnote, design: .rounded, weight: .heavy)).lineLimit(1)
        }
        .foregroundStyle(link.isOn ? Color.ink : .inkSoft)
        .padding(.horizontal, 7)
        .frame(minHeight: 30)
        // More to press than there is to see, down to the tabs.
        .contentShape(Rectangle().inset(by: -7))
        .id(link.id)
        .transition(.opacity)
        .animation(.fade, value: link.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("On \(link.name)\(link.isOn ? "" : link.trouble == nil ? ", connecting" : ", away")")
    }
}

/// One question, over the box: who does it, or where.
private struct SetupCard: View {
    let setup: AppModel.Setup
    @State private var tall: CGFloat = 0
    @Environment(AppModel.self) private var app

    var body: some View {
        // As high as what is in it. A long list scrolls.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch setup {
                case .who: who
                case .mac: macs
                }
            }
            .padding(7)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(tall, 300))
        .frame(maxWidth: 410)
        .onInk(corner: 19, shadow: 5)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { app.setup = nil }
    }

    @ViewBuilder private var who: some View {
        if let link = app.addressedMac {
            ForEach(app.addressees(on: link), id: \.self) { to in
                row(app.name(of: to), isPicked: app.addressee == to) { WhoMark(to: to, side: 22) } action: { app.address(to) }
            }
        }
    }

    private var macs: some View {
        ForEach(app.shown.links) { link in
            row(link.name, note: link.isOn ? nil : link.trouble == nil ? "Connecting" : "Away", isPicked: app.addressedMac?.id == link.id) { MacMark(link: link, side: 26, hasLamp: false) } action: { app.address(link) }
                .disabled(app.addressees(on: link).isEmpty)
        }
    }

    private func row(_ name: String, note: String? = nil, isPicked: Bool, @ViewBuilder mark: () -> some View, action: @escaping () -> Void) -> some View {
        Button {
            action()
            // The tick is seen before the card goes.
            Task {
                try? await Task.sleep(for: .milliseconds(190))
                if app.setup == setup { app.setup = nil }
            }
        } label: {
            HStack(spacing: 12) {
                mark().frame(width: 28)
                Text(verbatim: name).bold().lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if let note { Text(note).font(.small).soft() }
                DrawnTick(isOn: isPicked, side: 20)
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

struct SendButton: View {
    let isOn: Bool
    var height = Floating.height
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            PenMark(.send, side: 21, weight: 2.7).foregroundStyle(isOn ? Color.card : .ink).frame(width: 38, height: 38).background(isOn ? Color.ink : .clear, in: .rect(cornerRadius: 12, style: .continuous))
                // (Its ground doesn't grow.)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: 52, height: height).contentShape(.rect)
        }
        .buttonStyle(.press)
        .disabled(!isOn)
        .animation(.fade, value: isOn)
        .accessibilityLabel("Send")
    }
}

/// What is behind a card steps back. A press there closes it, or puts the keyboard away.
struct ComposerVeil: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Color.black.opacity(app.setup == nil ? 0 : 0.22).ignoresSafeArea().contentShape(.rect).allowsHitTesting(app.setup != nil || app.isWriting)
            .onTapGesture {
                app.setup = nil
                app.stopWriting()
            }
            .animation(.fade, value: app.setup)
            .accessibilityHidden(true)
    }
}
