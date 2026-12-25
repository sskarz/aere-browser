//
//  Composer.swift
//  Aere Agents
//
//  Something new for an agent: what it should do, who does it, and where. All of it is in the box and the line below it (`SetupCard`).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct Composer: View {
    @FocusState private var isFocused: Bool
    /// The card's search has the keyboard.
    @State private var isFinding = false
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        @Bindable var app = app
        let to = app.addressee, link = app.addressedMac, options = app.options(of: to), folder = app.message.folder
        let looks = link?.looksForAgents == true || app.shown.links.allSatisfy { !$0.isFresh && $0.trouble == nil }
        VStack(alignment: .leading, spacing: 5) {
            InkBar {
                VStack(alignment: .leading, spacing: 0) {
                    TextField("Ask, or describe a job", text: $app.message.text, prompt: Text("Ask, or describe a job").foregroundStyle(Color.inkSoft), axis: .vertical).lineLimit(1...(height == .compact ? 2 : 6)).focused($isFocused)
                        // Made anew for another size of letters: it kept the height it had for larger ones.
                        .id(textSize)
                        .padding(.horizontal, 17).padding(.top, 14).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect).onTapGesture { isFocused = true }
                    HStack(alignment: .bottom, spacing: 0) {
                        SetupChips(name: to == nil ? looks ? "" : "Pick an agent" : app.name(of: to), options: options, setup: $app.setup) { if let to { WhoMark(to: to) } else if looks { LoopMark(side: 17) } }
                            .disabled(to == nil && (looks || link.map { app.addressees(on: $0).isEmpty } != false))
                            .padding(.leading, 7)
                        Spacer(minLength: 4)
                        SendButton(isOn: !app.message.isEmpty && to != nil, height: 48) { withAnimation(.fade) { app.sendMessage() } }
                    }
                }
            }
            .place("composer")
            .setupCard($app.setup, isFinding: $isFinding, link: link)
            if !isFocused || height != .compact { WhereLine(link: link, folder: folder, isOwnCopy: folder?.isGit == true ? app.ownsCopy : nil, isNew: true, setup: Binding { app.setup } set: { app.ask($0) }) }
        }
        .standsAtBottom(isWriting: isFocused || isFinding)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(Feel.panel.moving(isCalm) ?? .fade, value: app.setup)
        .animation(.fade, value: isFocused)
        .animation(.fade, value: isFinding)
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
    func ask(_ asks: Setup?) {
        if asks == .mac, shown.links.count < 2 { if demo == nil { sheet = .macs } } else { setup = asks }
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

struct WhoMark: View {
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
