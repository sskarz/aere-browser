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
        Group { if app.shown.links.isEmpty { WelcomeView() } else { list } }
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
        FloatingBar {
            let canWrite = app.shown.links.contains { !$0.projects.isEmpty }
            Button { app.sheet = .write(to: nil) } label: {
                // (In the middle of the bar, although only its other end has a button.)
                Text("New Message").font(.subheadline.bold()).foregroundStyle(Color.ink).opacity(canWrite ? 1 : 0.35).lineLimit(1).minimumScaleFactor(0.7).padding(.leading, 48)
                    .frame(maxWidth: .infinity, minHeight: Floating.height).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canWrite)
            Menu {
                if app.demo == nil { Button("Your Macs", systemImage: "macbook.and.iphone") { app.sheet = .macs } } else {
                    Button("Set Up Your Mac", systemImage: "macbook.and.iphone") { app.stopLookingAround(); app.sheet = .setUp }
                }
            } label: { BarMark(symbol: "ellipsis") }
            .accessibilityLabel("More")
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

private struct Caption: View {
    let text: String
    var note = ""
    var body: some View {
        HStack {
            Text(text).bold().accessibilityAddTraits(.isHeader)
            Spacer()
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

    var body: some View {
        HStack(spacing: 12) {
            ProjectMark(stored: need.project.icon, side: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text([need.thread.label, need.thread.title].compactMap { $0 }.joined(separator: ", ")).fontWeight(.semibold).lineLimit(1)
                Text(need.thread.line.isEmpty ? need.project.name : need.thread.line).font(.subheadline).soft().lineLimit(2)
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

/// Messages that didn't arrive, a page handed over in the browser too: nobody would look for them in their chats.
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
                Button("Remove", role: .destructive) { link.discard(message.id) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: message.text) }
        }
    }
}

private struct MacSection: View {
    let link: PhoneLink
    @Environment(AppModel.self) private var app

    var body: some View {
        Caption(text: link.name, note: link.isFresh ? "" : link.trouble == nil ? "Connecting" : "Away")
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
        if link.isFresh, link.projects.isEmpty { Text("No projects yet. Make one in Aere on \(link.name).").font(.subheadline).soft().padding(.horizontal, 12) }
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

    var body: some View {
        HStack(spacing: 12) {
            ProjectMark(stored: project.icon, side: 28)
            Text(project.name).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(project.shortLine).font(.subheadline).foregroundStyle(isFresh && project.shortLine == "needs you" ? Color.signal : .inkSoft).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 46)
        .background { if isShown { UnevenRoundedRectangle.drawn(13).fill(Color.card) } }
        .contentShape(.rect)
    }
}

private struct DemoNote: View {
    var body: some View {
        Text("You\u{2019}re looking around with a pretend Mac. Nothing here leaves your iPhone.").font(.footnote).soft().padding(.horizontal, 12).padding(.top, 8)
    }
}

private struct WelcomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Your agents,\nfrom anywhere").font(.display).accessibilityAddTraits(.isHeader)
                Text("Read, write to and answer the agents that work in Aere on your Mac. The work stays on the Mac.").font(.title3)
                Label("No account and no password", systemImage: "checkmark")
                Label("A straight, encrypted line to your own Mac", systemImage: "checkmark")
                Label("Lasting permissions stay on the Mac", systemImage: "checkmark")
            }
            .padding(24)
            .padding(.top, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar {
                Button("Set Up Your Mac") { app.sheet = .setUp }.buttonStyle(.inkPrimary)
                Button("Look Around First") { app.lookAround() }.buttonStyle(.ink)
            }
        }
        .onPaper()
    }
}
