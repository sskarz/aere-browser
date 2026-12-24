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

struct HomeScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group { if app.shown.links.isEmpty { WelcomeView() } else { list } }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) { BackToBrowser() }
    }

    private var list: some View {
        let macs = app.shown
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Agents").font(.display).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if app.demo == nil {
                        Button { app.sheet = .macs } label: { Image(systemName: "gearshape").font(.title3.bold()).frame(width: 44, height: 44).contentShape(.rect) }
                            .buttonStyle(.plain).accessibilityLabel("Your Macs")
                    }
                }
                if app.demo != nil { DemoNote() }
                AlertOffer()
                ForEach(macs.needs) { need in
                    NeedCard(caption: need.thread.question == nil ? "\(need.project.name), needs you" : "\(need.project.name), asks you",
                             title: [need.thread.label, need.thread.title].compactMap { $0 }.joined(separator: ", "), line: need.thread.line) { app.open(need) }
                }
                if macs.needs.isEmpty, macs.links.contains(where: \.isFresh) { Text("Nothing needs you right now.").padding(.bottom, 4) }
                ForEach(macs.links) { MacSection(link: $0) }
            }
            .padding(18)
        }
        .refreshable { macs.wake(); try? await Task.sleep(for: .seconds(1)) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar(color: .moss) {
                Button("New Message") { app.sheet = .write(to: nil) }.buttonStyle(.inkPrimary).disabled(!macs.links.contains { !$0.projects.isEmpty })
            }
        }
        .onPaper(.moss)
    }
}

private struct BackToBrowser: View {
    @Environment(BrowserModel.self) private var browser
    @Environment(\.barEdge) private var edge
    var body: some View {
        Button { browser.isShowingAgents = false } label: { Label("Browser", systemImage: "chevron.left").bold().frame(minHeight: 44).contentShape(.rect) }
            .buttonStyle(.plain).foregroundStyle(Color.ink)
            .padding(.horizontal, 18).frame(maxWidth: .infinity, alignment: .leading)
            // With no bar above it, the screen's round corner is right there.
            .padding(.top, edge == nil ? 0 : 14)
            .background(Color.moss.ignoresSafeArea())
    }
}

private struct MacSection: View {
    let link: PhoneLink
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "macbook.and.iphone").font(.subheadline.bold()).accessibilityHidden(true)
                Text(link.name).font(.subheadline.bold())
                Spacer()
                Text(status).font(.small)
                Circle().fill(link.isFresh ? Color.good : .clear).strokeBorder(Color.ink, lineWidth: 1.7).frame(width: 11, height: 11).accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .padding(.top, 12)
            if let trouble = link.troubleText {
                TroubleView(text: trouble) { link.wake() }
                if let seen = link.mac.seen, !link.projects.isEmpty {
                    Text("This is how it looked \(seen, format: .relative(presentation: .named)). Agents there may still be working.").font(.subheadline)
                }
            }
            ForEach(link.projects) { project in
                Button { app.path = [.project(mac: link.id, project.id)] } label: { ProjectRow(project: project, isFresh: link.isFresh, isShown: isShown(project)) }.buttonStyle(.plain)
                    .accessibilityAddTraits(isShown(project) ? .isSelected : [])
            }
            .opacity(link.isFresh ? 1 : 0.75)
            if link.isFresh, link.projects.isEmpty { Text("No projects yet. Make one in Aere on \(link.name).").font(.subheadline) }
        }
    }

    /// Its page is beside this list, on an open iPhone Duo.
    private func isShown(_ project: RemoteProject) -> Bool { app.path.first.map { $0.mac == link.id && $0.project == project.id } ?? false }

    private var status: String {
        if link.isFresh { return "" }
        return link.trouble == nil ? "connecting" : "away"
    }
}

private struct ProjectRow: View {
    let project: RemoteProject
    let isFresh: Bool
    let isShown: Bool

    var body: some View {
        HStack(spacing: 11) {
            ProjectMark(stored: project.icon)
            Text(project.name).bold().frame(maxWidth: .infinity, alignment: .leading)
            Text(project.shortLine).font(.subheadline).foregroundStyle(isFresh && project.shortLine == "needs you" ? Color.signal : .inkSoft)
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 54)
        .paperCard(isShown ? .signal : .ink, width: 1.7, corner: 14)
        .contentShape(.rect)
    }
}

private struct DemoNote: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("You\u{2019}re looking around with a pretend Mac. Nothing here leaves your iPhone.").font(.subheadline)
            Button("Set Up Your Mac") { app.stopLookingAround(); app.sheet = .setUp }.buttonStyle(.inkSmall)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard(.line)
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
            .padding(.top, 50)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar(color: .moss) {
                Button("Set Up Your Mac") { app.sheet = .setUp }.buttonStyle(.inkPrimary)
                Button("Look Around First") { app.lookAround() }.buttonStyle(.ink)
            }
        }
        .onPaper(.moss)
    }
}
