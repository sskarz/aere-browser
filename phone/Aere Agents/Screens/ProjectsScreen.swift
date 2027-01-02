//
//  ProjectsScreen.swift
//  Aere Agents
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ProjectsScreen: View {
    private let app = AppModel.shared

    var body: some View {
        let links = app.shown.links
        ListPage(title: "Projects") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(links) { MacTrouble(link: $0, isInUse: links.count == 1) }
                ForEach(links) { link in
                    // With several Macs each has its name over its projects.
                    if links.count > 1 { MacHeading(link: link) }
                    ForEach(link.projects) { project in
                        Group {
                            // (A field in a button would press it.)
                            if app.naming == Naming(chat: project.id, place: .projects) { ProjectRow(project: project, isFresh: link.isFresh) { app.rename(project: project.id, $0, on: link) } } else {
                                Button { app.show([.project(mac: link.id, project.id)]) } label: { ProjectRow(project: project, isFresh: link.isFresh) }.buttonStyle(.pressRow)
                            }
                        }
                        .holds { app.acts(for: project, on: link, in: .projects) }
                    }
                    .opacity(link.isFresh ? 1 : 0.6)
                    if !link.archived.isEmpty { ArchivedProjects(link: link) }
                    if link.isFresh, link.projects.isEmpty, !link.makesProjects { Text("Make one in Aere on \(link.name).").font(.subheadline).soft().padding(.horizontal, 8) }
                }
            }
            .motion(value: links.map { "\($0.trouble == nil)\($0.projects.count) \($0.archived.count)" })
        }
    }
}

/// Those that were put away. A press offers what holding a project does.
private struct ArchivedProjects: View {
    let link: PhoneLink
    @State private var isOpen = false
    private let app = AppModel.shared

    var body: some View {
        FoldHeading(title: "Archived \u{00B7} \(link.archived.count)", isOpen: $isOpen).padding(.leading, 8).padding(.top, 6)
        if isOpen {
            ForEach(link.archived) { project in
                HStack(spacing: 13) {
                    ProjectMark(stored: project.icon, side: 30).opacity(0.6)
                    Text(verbatim: project.name).soft().lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Bring Back") { app.acts(forArchived: project, on: link).first?.run() }.buttonStyle(.inkSmall).disabled(!link.mayChangeArchived)
                }
                .padding(.leading, 8)
                .padding(.trailing, 12)
                .frame(minHeight: 54)
                .contentShape(.rect)
                .holds { app.acts(forArchived: project, on: link) }
                .transition(.opacity)
            }
        }
    }
}

/// The name of a Mac over what it has.
struct MacHeading: View {
    let link: PhoneLink
    private let app = AppModel.shared

    var body: some View {
        HStack(spacing: 10) {
            MacMark(link: link, side: 24)
            Text(link.name).font(.headline).accessibilityAddTraits(.isHeader)
            if link.trouble != nil {
                Button { app.showSettings() } label: { Text("Away").font(.subheadline).soft().frame(minWidth: 44, minHeight: 44).contentShape(.rect) }
                    .buttonStyle(.press).padding(.vertical, -11).accessibilityLabel("\(link.name) is away").transition(.opacity)
            }
        }
        .padding(.leading, 8).padding(.top, 14).padding(.bottom, 6)
    }
}

extension RemoteProject {
    var isWorking: Bool { chats.contains { $0.group == "working" } }
    /// Of the chat that matters most right now.
    var newest: String {
        let line = (chats.first { $0.group == "needsYou" } ?? chats.first { $0.group == "working" } ?? coordinator ?? threads.first)?.line ?? ""
        return line.isEmpty && isWorking ? "Working" : line
    }
}

private struct ProjectRow: View {
    let project: RemoteProject
    let isFresh: Bool
    var rename: ((String) -> Void)?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let isLarge = textSize.isAccessibilitySize, needs = project.chats.contains { $0.group == "needsYou" }
        let rawLine = project.newest, line = needs ? rawLine : PhoneText.plainPreview(rawLine)
        HStack(spacing: 13) {
            ProjectMark(stored: project.icon, side: 38)
            VStack(alignment: .leading, spacing: 1) {
                Group { if let rename { NameField(name: project.name, done: rename) } else { Text(project.name).lineLimit(isLarge ? 2 : 1) } }.bold()
                if !line.isEmpty { Text(verbatim: line).font(.subheadline).soft().lineLimit(isLarge ? 2 : 1).id(line).transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if project.isMuted == true { PenMark(.mute, side: 16).soft().transition(.opacity) }
            ZStack(alignment: .trailing) {
                if isFresh, project.isWorking { InkTrail().frame(width: 44, height: 14).accessibilityHidden(true).transition(.opacity) }
                else if needs { NeedDot().transition(.scale.combined(with: .opacity)) }
                else { PenMark(.next, side: 15).opacity(0.5).transition(.opacity) }
            }
        }
        .animation(.easeOut(duration: 0.26), value: line)
        .animation(Feel.panel.animation, value: "\(needs)\(project.isWorking)\(project.isMuted == true)")
        .multilineTextAlignment(.leading)
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 62)
        .contentShape(.rect)
        .accessibilityElement(children: rename == nil ? .combine : .contain)
        .accessibilityValue([needs ? "Needs you" : project.isWorking ? "Working" : nil, project.isMuted == true ? "Muted" : nil].compactMap { $0 }.joined(separator: ", "))
    }
}
