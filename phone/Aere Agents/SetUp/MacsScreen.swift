//
//  MacsScreen.swift
//  Aere Agents
//
//  The Macs this iPhone was let in by: add one, take one off.
//

import AerePhoneKit
import Foundation
import SwiftUI

struct MacsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var removing: PhoneLink?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(app.macs.links) { link in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(link.name).bold()
                                    HStack(spacing: 6) {
                                        Text(link.isOn ? "Connected" : link.trouble == nil ? "Connecting" : "Away").font(.subheadline).soft()
                                        if !link.isOn, link.trouble == nil { LoopMark(side: 13).frame(height: 0).accessibilityHidden(true) }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Button("Remove") { removing = link }.buttonStyle(.inkSmall)
                            }
                            if let trouble = link.troubleText { TroubleHelp(link: link, text: trouble) }
                            if case .waiting(let code) = link.state { AskedAnew(link: link, code: code) }
                            AlertSwitch(link: link)
                        }
                        .padding(14)
                        .onInk()
                        .motion(value: link.trouble == nil)
                    }
                    Text("Lost this iPhone? Take it off in Aere on each Mac: Settings, Your Machines.").font(.subheadline).soft().padding(.top, 6)
                    Text("Aere Agents \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))").font(.caption).soft()
                }
                .padding(18)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { BottomBar { Button("Connect Another Mac") { app.sheet = .setUp }.buttonStyle(.inkPrimary) } }
            .onPaper()
            .navigationTitle("Your Macs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            // (Behind it, so that only the question's button is in ink.)
            .background {
                Color.clear.alert("Take \(removing?.name ?? "") off this iPhone?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { link in
                    Button("Remove") { app.goHome(); Alerts.shared.forget(link); app.macs.remove(link) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in Text("To shut this iPhone out there too, take it off in Aere: Settings, Your Machines.") }
                    .inkQuestion()
            }
        }
    }
}
