//
//  Composer.swift
//  Aere Agents
//
//  Something new for an agent: what it should do, who does it, and where. All of it is in the box and the line below it (`SetupCard`).
//  A new thread works where its project's threads do.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct Composer: View {
    /// `.new` or `.thread`.
    var box = MessageBox.new
    @FocusState private var isFocused: Bool
    private let app = AppModel.shared
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.isOverKeyboard) private var isOverKeyboard

    var body: some View {
        @Bindable var app = app
        let thread: (mac: UUID, project: UUID)? = if case .thread(let mac, let project) = box { (mac, project) } else { nil }
        let to = app.addressee(in: box), link = thread.map { app.shown[$0.mac] } ?? app.addressedMac, options = app.options(in: box), folder = app.folder(in: .new)
        let hint = thread == nil ? "Ask, or describe a job" : "What should it do?"
        let looks = link?.looksForAgents == true || app.shown.links.allSatisfy { !$0.isFresh && $0.trouble == nil }
        // On a phone on its side, over the keyboard, every point counts.
        let isTight = height == .compact && isOverKeyboard && app.hasFiles(in: box)
        let maySend = !app[box].isEmpty && to != nil && app.coming[box]?.isEmpty != false
        let sendIt: () -> Void = { withAnimation(.fade) { if let thread { app.startThread(on: thread.mac, of: thread.project) } else { app.sendMessage() } } }
        VStack(alignment: .leading, spacing: 5) {
            InkBar {
                VStack(alignment: .leading, spacing: 0) {
                    FileTiles(box: box)
                    TextField(hint, text: $app[box].text, prompt: Text(hint).foregroundStyle(Color.inkSoft), axis: .vertical).lineLimit(1...(isTight ? 1 : height == .compact ? 2 : 6)).focused($isFocused).accessibilityLabel("Message")
                        .realKeys($isFocused, stays: { app.isOnTop(box) && (app.setup == nil || app.setup == .commands) }) { app.press($0, in: box, setup: app.setup, open: { app.setup = $0 }) { if maySend { sendIt() } } }
                        // Made anew for another size of letters: it kept the height it had for larger ones.
                        .id(textSize)
                        .padding(.horizontal, 17).padding(.top, isTight ? 6 : 14).padding(.bottom, isTight ? 0 : 6).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect).onTapGesture { isFocused = true }
                    HStack(alignment: .bottom, spacing: 0) {
                        if link?.takesFiles == true { AddButton(setup: $app.setup, height: 48).transition(.opacity) }
                        SetupChips(name: to == nil ? looks ? "" : link.map(app.isWithoutAgents) == true ? "Sign in on your Mac" : "Pick an agent" : app.isSignedOut(to) ? "Sign in to \(app.name(of: to))" : app.name(of: to), options: options, setup: $app.setup) { if let to { WhoMark(to: to) } else if looks { LoopMark(side: 17) } }
                            .disabled(to == nil && (looks || link == nil || (thread == nil ? link.map { app.addressees(on: $0) } ?? [] : app.addressees(in: box)).isEmpty))
                            .padding(.leading, link?.takesFiles == true ? 0 : 7)
                        Spacer(minLength: 4)
                        SendButton(isOn: maySend, height: 48, action: sendIt)
                    }
                }
            }
            .place(thread == nil ? "composer" : "newThread")
            .setupCard($app.setup, link: link, box: box)
            .offersCommands(in: box, isWriting: isFocused, setup: $app.setup)
            if thread == nil, !isOverKeyboard || height != .compact { WhereLine(link: link, folder: folder, isOwnCopy: folder?.isGit == true ? app.takesOwnCopy : nil, isNew: true, setup: Binding { app.setup } set: { app.ask($0) }) }
        }
        .standsAtBottom()
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .onAppear {
            app.bringMessageBack()
            app.boxComes(box)
        }
        .onDisappear { app.boxGoes(box) }
        .onChange(of: isFocused) { if isFocused { app.write(in: box) } else if app.writes == box { app.stopWriting(isGone: true) } }
        .onChange(of: app.writes == box, initial: true) { _, writes in if isFocused != writes { isFocused = writes } }
        .accessibilityAction(.escape) { app.setup = nil; app.stopWriting() }
        .background { if app.isAtRest(at: box) { ShortcutKey(name: "Write", key: .return, with: []) { app.write(in: box) } } }
    }
}

extension AppModel {
    /// With one Mac there is nothing to pick: all there is to know about it, then.
    func ask(_ asks: Setup?, in box: MessageBox = .new) {
        if asks == .mac, shown.links.count(where: { box == .new || $0.makesProjects }) < 2 { if demo == nil { sheet = .macs } } else { setup = asks }
    }

    func name(of to: Addressee?) -> String {
        switch to {
        case .agent(let mac, let kind)?: shown[mac]?.agentsAndSignedOut?.first { $0.kind == kind }?.name ?? AgentBrandMark.forAgent(kind).map(\.name) ?? kind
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
    private let app = AppModel.shared
    var body: some View {
        switch to {
        case .agent(_, let kind): AgentMark(kind: kind, side: side)
        case .project(let mac, let id): ProjectMark(stored: app.shown[mac]?.project(id)?.icon, side: side + 3)
        }
    }
}

struct SendButton: View {
    let isOn: Bool
    var name = "Send"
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
        .accessibilityLabel(name)
    }
}
