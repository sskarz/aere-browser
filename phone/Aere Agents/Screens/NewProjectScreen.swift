//
//  NewProjectScreen.swift
//  Aere Agents
//
//  A new project: its name, the agent that leads it, and where it works. All of it is in the box and the line below it, as for a new chat.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct NewProjectScreen: View {
    /// The keyboard, or a phone on its side, leaves no room for the picture.
    @State private var isLow = false
    private let app = AppModel.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let link = app.addressedMac(in: .newProject) { MacTrouble(link: link) }
                VStack(spacing: 14) {
                    if !isLow { PenMark(.folder, side: 46, weight: 2).frame(width: 72, height: 72).transition(.opacity) }
                    Text("New project").font(.display).fontDesign(.serif).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                }
                .animation(.fade, value: isLow)
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .motion(value: app.addressedMac(in: .newProject)?.trouble == nil)
            .putsKeyboardAway()
        }
        .onGeometryChange(for: Bool.self) { $0.size.height < 230 } action: { isLow = $0 }
        // In the middle of what the box and the keyboard leave.
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .overlay { SetupVeil(isDark: app.setup != nil, isOn: app.setup != nil || app.isWriting) { app.setup = nil; app.stopWriting() } }
        .safeAreaInset(edge: .top, spacing: 0) { TopRoom() }
        .safeAreaInset(edge: .bottom, spacing: 0) { NameBox() }
        .background { PaperDots().ignoresSafeArea() }
        .onPaper()
        .navigationTitle("New Project")
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct NameBox: View {
    private let box = MessageBox.newProject
    @FocusState private var isFocused: Bool
    private let app = AppModel.shared
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.isOverKeyboard) private var isOverKeyboard

    var body: some View {
        @Bindable var app = app
        let to = app.addressee(in: box), link = app.addressedMac(in: box), folder = app.folder(in: box), looks = link?.looksForAgents == true || link?.isFresh == false
        let hint = folder?.name ?? "Name", isOn = to != nil && link?.isOn == true && !app.isMakingProject && (!app[box].isEmpty || folder != nil)
        VStack(alignment: .leading, spacing: 5) {
            InkBar {
                VStack(alignment: .leading, spacing: 0) {
                    TextField(hint, text: $app[box].text, prompt: Text(verbatim: hint).foregroundStyle(Color.inkSoft)).focused($isFocused).accessibilityLabel("Name")
                        .realKeys($isFocused) { key in
                            if key == .send, isOn { Task { await app.makeProject() } }
                            return key == .send
                        }
                        .submitLabel(.done)
                        .onSubmit { app.stopWriting() }
                        .padding(.horizontal, 17).padding(.top, 14).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect).onTapGesture { isFocused = true }
                    HStack(alignment: .bottom, spacing: 0) {
                        SetupChips(name: to == nil ? looks ? "" : "Pick an agent" : app.isSignedOut(to) ? "Sign in to \(app.name(of: to))" : app.name(of: to), options: [], setup: $app.setup) { if let to { WhoMark(to: to) } else if looks { LoopMark(side: 17) } }
                            .disabled(app.addressees(in: box).isEmpty)
                            .padding(.leading, 7)
                        Spacer(minLength: 4)
                        ZStack {
                            if app.isMakingProject { LoopMark(side: 21).frame(width: 52, height: 48).accessibilityLabel("Making the project").transition(.opacity) }
                            else { SendButton(isOn: isOn, name: "Make Project", height: 48) { Task { await app.makeProject() } }.transition(.opacity) }
                        }
                        .animation(.fade, value: app.isMakingProject)
                    }
                }
            }
            .setupCard($app.setup, link: link, box: box)
            if !isOverKeyboard || height != .compact { WhereLine(link: link, takesFolder: true, folder: folder, isNew: true, setup: Binding { app.setup } set: { app.ask($0, in: box) }) }
        }
        .disabled(app.isMakingProject)
        // The answer to an earlier try was lost, and it was made after all.
        .onChange(of: app[box].asked.map { app.shown[$0.mac]?.project($0.id) != nil } == true, initial: true) { _, isThere in if isThere { app.openMadeProject() } }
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
