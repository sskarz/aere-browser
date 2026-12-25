//
//  HomeScreen.swift
//  Aere Agents
//
//  What needs the person first, then every Mac with its projects.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

struct HomeScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.topRow) private var row

    var body: some View {
        // Without a Mac the first run is over it.
        Group { if app.shown.links.isEmpty { Color.clear.onPaper() } else { list } }
            .toolbar(.hidden, for: .navigationBar)
    }

    private var list: some View {
        let macs = app.shown
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if app.demo != nil { DemoNote() }
                AlertOffer()
                if !macs.needs.isEmpty { Caption(text: "Needs you") }
                ForEach(macs.needs) { need in
                    Button { app.open(need) } label: { NeedRow(need: need, isShown: app.isShowing(need.thread.id)) }.buttonStyle(.plain).accessibilityHint(need.isQuestion ? "Shows exactly what it asks" : "Opens its chat")
                }
                ForEach(macs.links) { UndeliveredRows(link: $0) }
                ForEach(macs.links) { MacSection(link: $0) }
            }
            .padding(.horizontal, 8)
            .padding(.top, row?.taken == 0 ? 10 : 0)
            .padding(.bottom, 12)
            .motion(value: macs.needs.map(\.id))
            .motion(value: macs.links.map { "\($0.trouble == nil)\($0.projects.count)\($0.undelivered.count)" })
        }
        .startsAtTop(row)
        .refreshable { macs.wake(); try? await Task.sleep(for: .seconds(1)) }
        .overlay(alignment: .top) { if row?.taken != 0 { ClockFade() } }
        .safeAreaInset(edge: .bottom, spacing: 0) { HomeBar() }
        .onPaper()
    }
}

/// A message, and the Macs.
private struct HomeBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let canWrite = app.shown.links.contains { !$0.projects.isEmpty }, tipWaits = !app.shown.links.contains { !$0.projects.isEmpty && $0.isFresh } || app.demo != nil || app.sheet != nil
        VStack(spacing: 6) {
            TipLine(.message, waits: tipWaits, alignment: .center)
            bar(canWrite, tipWaits)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func bar(_ canWrite: Bool, _ tipWaits: Bool) -> some View {
        FloatingBar {
            Button { Tip.message.end(); app.sheet = .write(to: nil) } label: {
                // (In the middle of the bar, although only its other end has a button.)
                Text("New Message").font(.subheadline.bold()).foregroundStyle(Color.ink).opacity(canWrite ? 1 : 0.35).lineLimit(1).minimumScaleFactor(0.7).padding(.leading, 48)
                    .frame(maxWidth: .infinity, minHeight: Floating.height).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canWrite)
            .looped(by: .message, waits: tipWaits)
            Menu {
                if app.demo == nil { Button("Your Macs", systemImage: "macbook.and.iphone") { app.sheet = .macs } } else {
                    Button("Connect Your Mac", systemImage: "macbook.and.iphone") { AgentsFirstRun.shared.connect(app) }
                }
            } label: { BarMark(symbol: "ellipsis") }
            .accessibilityLabel("More")
        }
    }
}

private struct Caption: View {
    let text: String
    var note = ""
    var isBusy = false
    var body: some View {
        HStack {
            Text(text).bold().accessibilityAddTraits(.isHeader)
            Spacer()
            if isBusy { ProgressView().controlSize(.mini).frame(height: 0).accessibilityHidden(true) }
            Text(note)
        }
        .font(.footnote)
        .soft()
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 3)
        .accessibilityElement(children: .combine)
    }
}

/// One line for what is asked, one for whose it is.
private struct NeedRow: View {
    let need: PhoneNeed
    let isShown: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 12) {
            ProjectMark(stored: need.project.icon, side: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text([need.thread.label, need.thread.title].compactMap { $0 }.joined(separator: ", ")).fontWeight(.semibold).lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                Text(need.thread.line.isEmpty ? need.project.name : need.thread.line).font(.subheadline).soft().lineLimit(textSize.isAccessibilitySize ? 4 : 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            NeedDot()
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 54)
        .background { if isShown { UnevenRoundedRectangle.drawn(13).fill(Color.card) } }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\([need.thread.label, need.thread.title].compactMap { $0 }.joined(separator: ", ")) in \(need.project.name), \(need.thread.question == nil ? "needs you" : "asks you"). \(need.thread.line)")
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

/// Messages that didn't arrive: nobody would look for them in their chats.
private struct UndeliveredRows: View {
    let link: PhoneLink
    /// Its project is gone, so there is no page that could show it.
    @State private var lost: PhoneLink.Outgoing?
    @Environment(AppModel.self) private var app

    var body: some View {
        if !link.undelivered.isEmpty { Caption(text: "Didn\u{2019}t reach \(link.name)") }
        ForEach(link.undelivered) { message in
            let project = link.project(message.project)
            Button { if project == nil { lost = message } else { app.open(message, on: link) } } label: {
                HStack(spacing: 12) {
                    ProjectMark(stored: project?.icon, side: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project?.name ?? "A project that is gone").fontWeight(.semibold).lineLimit(1)
                        Text(message.text).font(.subheadline).soft().lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 54)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows it, to send it again or remove it")
            .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { link.discard(message.id) } }
            .alert("Its project is gone", isPresented: Binding { lost?.id == message.id } set: { if !$0 { lost = nil } }) {
                Button("Copy") { UIPasteboard.general.string = message.text; link.discard(message.id) }
                Button("Remove") { link.discard(message.id) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: message.text) }
            .inkQuestion()
        }
    }
}

private struct MacSection: View {
    let link: PhoneLink
    @Environment(AppModel.self) private var app

    var body: some View {
        Caption(text: link.name, note: link.isFresh ? "" : link.trouble == nil ? "Connecting" : "Away", isBusy: !link.isFresh && link.trouble == nil)
        if let trouble = link.troubleText {
            TroubleView(link: link, text: trouble).padding(.horizontal, 4)
            if let seen = link.mac.seen, !link.projects.isEmpty {
                TimelineView(.everyMinute) { _ in Text("This is how it looked \(Date().timeIntervalSince(seen) < 60 ? "a moment ago" : seen.formatted(.relative(presentation: .named))).\(mayStillWork ? " Agents there may still be working." : "")").font(.subheadline).soft().padding(.horizontal, 12).padding(.vertical, 6) }
            }
        }
        // It doesn't know this iPhone any more and asks its person anew.
        if case .waiting(let code) = link.state {
            Text("\(link.name) asks whether to let this iPhone in. Press Allow there if it shows \(code).").font(.subheadline).padding(.horizontal, 12).padding(.vertical, 6)
        }
        ForEach(link.projects) { project in
            Button { app.path = [.project(mac: link.id, project.id)] } label: { ProjectRow(project: project, isFresh: link.isFresh, isShown: isShown(project)) }.buttonStyle(.plain)
                .accessibilityAddTraits(isShown(project) ? .isSelected : [])
        }
        .opacity(link.isFresh ? 1 : 0.7)
        if link.isFresh, link.projects.isEmpty { Text("No projects yet. Make one in Aere on \(link.name), and it shows up here by itself.").font(.subheadline).soft().padding(.horizontal, 12) }
    }

    /// It can't be reached, which says nothing about its agents. Where Aere is closed, or answers itself, nothing is left to guess.
    private var mayStillWork: Bool {
        switch link.trouble {
        case .unreachable, .lost, .unknownName, .tailscaleCheck, .remoteLoginOff: true
        default: false
        }
    }

    /// Its page is beside this list, on an open iPhone Duo. A question of one of its threads is marked in the rows above.
    private func isShown(_ project: RemoteProject) -> Bool {
        guard let page = app.path.first, page.mac == link.id, page.project == project.id else { return false }
        return !app.shown.needs.contains { app.isShowing($0.thread.id) }
    }
}

private struct ProjectRow: View {
    let project: RemoteProject
    let isFresh: Bool
    let isShown: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // Large letters: what it does goes below its name, both whole.
        let isLarge = textSize.isAccessibilitySize
        let words = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 12) {
            ProjectMark(stored: project.icon, side: 28)
            words {
                Text(project.name).fontWeight(.semibold).lineLimit(isLarge ? 2 : 1).frame(maxWidth: .infinity, alignment: .leading)
                Text(project.shortLine).font(.subheadline).foregroundStyle(isFresh && project.shortLine == "needs you" ? Color.signal : .inkSoft).lineLimit(isLarge ? 2 : 1)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 12)
        .padding(.vertical, isLarge ? 6 : 0)
        .frame(minHeight: 46)
        .background { if isShown { UnevenRoundedRectangle.drawn(13).fill(Color.card) } }
        .contentShape(.rect)
    }
}

private struct DemoNote: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text("You\u{2019}re looking around with a pretend Mac. Nothing here leaves your iPhone.").font(.footnote).soft().frame(maxWidth: .infinity, alignment: .leading)
            Button("Connect Your Mac") { AgentsFirstRun.shared.connect(app) }.buttonStyle(.inkSmall)
        }
        // Not at the largest sizes: the list below it is what people came for.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }
}
