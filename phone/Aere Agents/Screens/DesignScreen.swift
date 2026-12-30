//
//  DesignScreen.swift
//  Aere Agents
//
//  What a design (docs/features/designs.md) has besides its canvas (`ArtifactScreen`): one of its frames as the real page it is, on the whole
//  screen, and its frames for a coding thread.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

/// Its links lead from frame to frame. Held to the same rules as any page an agent made.
struct PlayScreen: View {
    let page: ArtifactPage
    /// Where a link out of it leads.
    @State private var leads: URL?
    @State private var isQuiet = false
    @Environment(\.accessibilityVoiceOverEnabled) private var isHeard
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            if page.isSlides {
                // (Beside the slide, too: upright, most of the screen is that.)
                Color.black.ignoresSafeArea().contentShape(.rect).accessibilityHidden(true)
                    .onTapGesture { page.isTouched() }
                    .gesture(DragGesture(minimumDistance: 30).onEnded { drag in
                        let (x, y) = (drag.translation.width, drag.translation.height)
                        if abs(x) > abs(y) { page.turn(x < 0 ? 1 : -1) }
                    })
                view.aspectRatio(ArtifactDesign.slide.width / ArtifactDesign.slide.height, contentMode: .fit)
            } else { view.ignoresSafeArea() }
            if page.isBroken { Text("It couldn\u{2019}t be opened.").soft() } else if !page.isThere { LoopMark(side: 30).accessibilityLabel("Loading") }
        }
        .animation(.fade, value: page.isThere)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            HStack(spacing: 14) {
                button(.stop, "Stop") { dismiss() }.keyboardShortcut(.cancelAction)
                if page.isSlides {
                    button(.back, "Previous") { page.turn(-1) }.disabled(!page.canTurn(-1)).keyboardShortcut(.leftArrow, modifiers: [])
                    button(.forward, "Next") { page.turn(1) }.disabled(!page.canTurn(1)).keyboardShortcut(.rightArrow, modifiers: [])
                } else { button(.reload, "Start Over") { page.startOver() } }
            }
            .padding(.bottom, 10)
            .opacity(isQuiet ? 0 : 1)
            .allowsHitTesting(!isQuiet)
        }
        .animation(.fade, value: isQuiet)
        // (On slides the buttons go after a moment, and come back with a touch.)
        .task(id: "\(page.touches) \(page.shown) \(isHeard)") {
            isQuiet = false
            guard page.isSlides, !isHeard else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { isQuiet = true }
        }
        .onPaper()
        .fontDesign(.rounded)
        .tint(.signal)
        .alert(leads.map(PhoneText.site) ?? "", isPresented: Binding { leads != nil } set: { if !$0 { leads = nil } }, presenting: leads) { url in
            Button("Open") { openURL(url) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: PhoneText.address($0)) }
    }

    private var view: some View { ArtifactView(page: page, asks: { leads = $0 }, comes: { $0.isThere = true }).opacity(page.isThere ? 1 : 0) }

    private func button(_ icon: PenIcon, _ name: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { PenMark(icon, side: 22).foregroundStyle(Color.ink).frame(width: 50, height: 50).onInk(corner: 25, shadow: 3) }
            .buttonStyle(.press)
            .accessibilityLabel(name)
            .dynamicTypeSize(.large)
    }
}

/// A thread that builds it for real: which frames, and by which agent. Outside projects the design's own chat builds it.
struct BuildSheet: View {
    let link: PhoneLink
    let project: UUID
    let artifact: UUID
    @State private var frames: [ArtifactDesign.Frame]?
    @State private var version = 0
    @State private var left: Set<String> = []
    @State private var agent: String?
    @State private var isSilent = false
    @State private var isStarting = false
    @State private var problem: String?
    @State private var tries = 0
    private let app = AppModel.shared
    @Environment(\.dismiss) private var dismiss

    private var agents: [RemoteAgent] { project == RemoteWire.noProject ? [] : link.agents ?? [] }
    private var picked: [String] { (frames ?? []).map(\.file).filter { !left.contains($0) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    MacTrouble(link: link)
                    if let frames {
                        heading("Frames")
                        ForEach(frames) { frame in
                            let isOn = !left.contains(frame.file)
                            row(isOn: isOn) { if isOn { left.insert(frame.file) } else { left.remove(frame.file) } } label: { Text(verbatim: frame.name) }
                        }
                        if !agents.isEmpty {
                            heading("With").padding(.top, 18)
                            ForEach(agents) { one in
                                row(isOn: one.kind == agent) { agent = one.kind } label: {
                                    HStack(spacing: 11) {
                                        AgentMark(kind: one.kind, side: 22)
                                        Text(verbatim: one.name)
                                    }
                                }
                            }
                        }
                    } else if isSilent {
                        Button("Try Again") { tries += 1 }.buttonStyle(.inkSmall).frame(maxWidth: .infinity, minHeight: 120)
                    } else if link.troubleText == nil { LoopMark(side: 26).frame(maxWidth: .infinity, minHeight: 120).accessibilityLabel("Loading") }
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .padding(18)
                .animation(.fade, value: frames)
            }
            .onPaper()
            .navigationTitle("Build This")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Start") { start() }.disabled(!link.isOn || picked.isEmpty || isStarting) }
            }
            .alert("It didn\u{2019}t work", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) { Button("OK") {} } message: { Text(verbatim: problem ?? "") }
        }
        .task(id: "\(tries) \(link.isOn)") { await look() }
    }

    private func heading(_ words: String) -> some View { Text(words).font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.bottom, 4).accessibilityAddTraits(.isHeader) }

    private func row(isOn: Bool, _ press: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: press) {
            HStack(spacing: 12) {
                label().bold().multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                DrawnTick(isOn: isOn, side: 20)
            }
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func look() async {
        guard frames == nil, link.isOn else { return }
        isSilent = false
        agent = agent ?? link.project(project)?.threadAgent ?? agents.first?.kind
        let one = link.artifacts.item(artifact, in: project)
        await one.look()
        guard let newest = one.about?.version, let file = await one.file(ArtifactRules.designFile, version: newest),
              let state = try? JSONDecoder().decode(RemoteDesignState.self, from: file.data) else { return isSilent = !Task.isCancelled }
        (version, frames) = (newest, ArtifactDesign(reading: Data(state.design.utf8)).frames)
    }

    private func start() {
        isStarting = true
        Task {
            problem = await link.edit(artifact: artifact, of: project, .design(.build(frames: picked, version: version, agent: agents.isEmpty ? nil : agent)))
            isStarting = false
            if problem == nil { dismiss() }
        }
    }
}
