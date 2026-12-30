//
//  DesignScreen.swift
//  Aere Agents
//
//  What a design (docs/features/designs.md) has besides its canvas (`ArtifactScreen`): one of its frames as the real page it is, on the whole
//  screen.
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
