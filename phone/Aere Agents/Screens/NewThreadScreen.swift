//
//  NewThreadScreen.swift
//  Aere Agents
//
//  The box for a new thread of a project.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct NewThreadScreen: View {
    let link: PhoneLink
    let project: UUID
    /// The keyboard, or a phone on its side, leaves no room for the project's picture.
    @State private var isLow = false
    @Environment(AppModel.self) private var app

    var body: some View {
        if let found = link.project(project) {
            ScrollView {
                VStack(spacing: 16) {
                    MacTrouble(link: link)
                    VStack(spacing: 14) {
                        if !isLow { ProjectMark(stored: found.icon, side: 72).transition(.opacity) }
                        Text("New thread").font(.display).fontDesign(.serif).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    }
                    .animation(.fade, value: isLow)
                }
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .motion(value: link.trouble == nil)
                .putsKeyboardAway()
            }
            .onGeometryChange(for: Bool.self) { $0.size.height < 230 } action: { isLow = $0 }
            // In the middle of what the box and the keyboard leave.
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .overlay { SetupVeil(isDark: app.setup != nil, isOn: app.setup != nil || app.isWriting) { app.setup = nil; app.stopWriting() } }
            .safeAreaInset(edge: .top, spacing: 0) { TopRoom() }
            .safeAreaInset(edge: .bottom, spacing: 0) { Composer(box: .thread(mac: link.id, project: project)) }
            .background { PaperDots().ignoresSafeArea() }
            .onPaper()
            .navigationTitle("New Thread")
            .toolbar(.hidden, for: .navigationBar)
        } else {
            GoneView(text: link.goneText(of: project))
        }
    }
}
