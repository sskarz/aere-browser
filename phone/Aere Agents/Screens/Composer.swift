//
//  Composer.swift
//  Aere Agents
//
//  A message to a project's coordinator: the bar at the bottom of the first page grows, and says who gets it.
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

    private var links: [PhoneLink] { app.shown.links.filter { !$0.projects.isEmpty } }

    var body: some View {
        @Bindable var app = app
        let isOpen = app.isWriting
        FloatingBar(isWriting: isOpen) {
            VStack(alignment: .leading, spacing: 0) {
                if isOpen {
                    to.transition(.opacity)
                    HStack(alignment: .bottom, spacing: 0) {
                        TextField("What should it do?", text: $app.message.text, prompt: Text("What should it do?").foregroundStyle(Color.inkSoft), axis: .vertical).lineLimit(1...(height == .compact ? 2 : 6)).focused($isFocused)
                            .id(textSize)
                            .padding(.leading, 18).padding(.vertical, 15).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect).onTapGesture { isFocused = true }
                        SendButton(isOn: !app.message.isEmpty && app.message.to != nil) { move { app.sendMessage() } }
                    }
                    .transition(.opacity)
                    .onAppear { isFocused = true }
                } else {
                    Button { move { app.write() } } label: {
                        HStack(spacing: 12) {
                            PenMark(.plus, side: 19, weight: 2.8).foregroundStyle(Color.card).frame(width: 34, height: 34).background(Color.ink, in: .rect(cornerRadius: 11, style: .continuous))
                            Text("Tell an agent something").bold().soft().lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: Floating.height, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.pressRow)
                    .disabled(links.isEmpty)
                    .transition(.opacity)
                }
            }
        }
        .place("composer")
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(Feel.far.moving(isCalm) ?? .fade, value: isOpen)
        .onChange(of: isOpen) { if !isOpen { isFocused = false } }
        // The keyboard was put away.
        .onChange(of: isFocused) { _, isFocused in if !isFocused, app.isWriting { move { app.stopWriting() } } }
        // Deleted on the Mac meanwhile.
        .onChange(of: links.flatMap { link in link.projects.map(\.id) }) { _, all in if let picked = app.message.to, !all.contains(picked.project) { app.message.to = nil } }
        .accessibilityAction(.escape) { move { app.stopWriting() } }
    }

    private func move(_ body: () -> Void) { withAnimation(Feel.far.moving(isCalm) ?? .fade, body) }

    private var to: some View {
        ScrollViewReader { row in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(links) { link in
                        ForEach(link.projects) { project in
                            let id = ProjectID(mac: link.id, project: project.id), isPicked = app.message.to == id
                            Button { app.message.to = id } label: {
                                HStack(spacing: 7) {
                                    ProjectMark(stored: project.icon, side: 28)
                                    Text(project.name).font(.subheadline.weight(.heavy))
                                    if links.count > 1 { Text(link.name).font(.small).soft() }
                                }
                                .padding(.leading, 6)
                                .padding(.trailing, 11)
                                .frame(minHeight: 44)
                                .background { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isPicked ? Color.ink : .clear, lineWidth: Ink.line) }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.press)
                            .animation(.fade, value: isPicked)
                            .id(id)
                            .accessibilityAddTraits(isPicked ? .isSelected : [])
                        }
                    }
                }
                .padding(8)
            }
            .scrollIndicators(.hidden)
            .onAppear { if let to = app.message.to { row.scrollTo(to, anchor: .center) } }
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

/// What is behind it steps back; a press there closes it.
struct ComposerVeil: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm
    var body: some View {
        Color.black.opacity(app.isWriting ? 0.34 : 0).ignoresSafeArea().allowsHitTesting(app.isWriting)
            .onTapGesture { withAnimation(Feel.far.moving(isCalm) ?? .fade) { app.stopWriting() } }
            .animation(.fade, value: app.isWriting)
            .accessibilityHidden(true)
    }
}
