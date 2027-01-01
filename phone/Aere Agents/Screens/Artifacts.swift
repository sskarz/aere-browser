//
//  Artifacts.swift
//  Aere Agents
//
//  What the agents made, as lists (docs/features/artifacts.md, "On the iPhone"): a project's at the top of its threads, as on the Mac, and all of
//  them on a page of their own. A press opens one (`ArtifactScreen`), whether its chat is still there or not.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

extension RemoteArtifactItem {
    /// Each word is in its name, or it is what the project calls it ("a4").
    func fits(_ words: String) -> Bool {
        words.split(separator: " ").allSatisfy { title.localizedStandardContains($0) || "a\(number)" == $0.lowercased() }
    }
}

/// A project's, side by side, the newest change first.
struct ArtifactShelf: View {
    let link: PhoneLink
    let project: UUID
    let items: [RemoteArtifactItem]
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 156

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 11) {
                ForEach(items) { ArtifactCard(link: link, project: project, item: $0).frame(width: min(width, 260)).transition(.scale(scale: 0.9).combined(with: .opacity)) }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
            .motion(value: items.map(\.id))
        }
        .scrollIndicators(.hidden)
        // To the edges of the page.
        .scrollClipDisabled()
        .padding(.bottom, 10)
    }
}

struct ArtifactCard: View {
    let link: PhoneLink
    /// `RemoteWire.noProject`: made in a chat outside projects.
    let project: UUID
    let item: RemoteArtifactItem
    @State private var picture: UIImage?
    private let app = AppModel.shared
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let one = link.artifacts.item(item.id, in: project), isNew = link.thread(item.chat)?.isUnseen == true
        Group {
            // (A field in a button would press it.)
            if app.naming == Naming(chat: item.id, place: .artifacts) { card(isNew) { NameField(name: item.title) { app.rename(artifact: item.id, of: project, $0, on: link) } } } else {
                Button { app.open(artifact: item.id, in: project, of: project, on: link.id) } label: { card(isNew) { Text(verbatim: item.title).lineLimit(textSize.isAccessibilitySize ? 2 : 1).fixedSize(horizontal: false, vertical: true) } }
                    .buttonStyle(.press)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(item.title)
                    .accessibilityValue([isNew ? "New" : nil, item.isPinned ? "Pinned" : nil, item.kind, "by \(item.by)", PhoneText.ago(item.changed)].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityAddTraits(.isButton)
            }
        }
        .holds { app.acts(for: item, of: project, on: link, in: .artifacts) }
        .task(id: "\(ObjectIdentifier(one)) \(link.isOn) \(item.version) \(item.picture)") {
            one.syncListItem(item)
            if item.picture == 0 {
                picture = nil
                if one.about == nil, link.isOn { await one.look() }
            } else if link.isOn, one.about == nil || one.pictureStamp != item.picture {
                await one.look()
            }
        }
        .onChange(of: one.about?.picture, initial: true) { old, new in
            let new = item.picture == 0 ? nil : new.flatMap(UIImage.init(data:))
            // (One that is known is there from the start.)
            if picture == nil, old == one.about?.picture { picture = new } else { withAnimation(.fade) { picture = new } }
        }
    }

    private func card(_ isNew: Bool, @ViewBuilder _ name: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            Color.ink.opacity(0.06).aspectRatio(1.6, contentMode: .fit)
                .overlay(alignment: .top) { if let picture { Image(uiImage: picture).resizable().scaledToFill().transition(.opacity) } }
                .overlay { if picture == nil { PenMark(item.kind == "image" ? .picture : ArtifactRules.usesCanvas(item.kind) ? .grid : .file, side: 26).opacity(0.5).transition(.opacity) } }
                .clipped()
                .overlay(alignment: .bottom) { Color.line.frame(height: 1.5) }
            VStack(alignment: .leading, spacing: 1) {
                name().font(.system(.subheadline, design: .rounded, weight: .bold))
                TimelineView(.everyMinute) { _ in Text(verbatim: line).font(.caption.weight(.semibold)).soft().lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
        }
        .background(Color.card)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.line, lineWidth: 2) }
        .overlay(alignment: .topLeading) {
            if isNew || item.isPinned {
                HStack(spacing: 4) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 18, height: 18)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.line, lineWidth: 1) }
                    }
                    if isNew { NeedDot() }
                }
                .padding(9)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .contentShape(shape)
    }

    /// "t3 · 5m ago", or what it is where only one chat could have made it.
    private var line: String {
        let by = item.by.replacing(" (deleted)", with: "")
        return "\(project == RemoteWire.noProject || by == "you" ? item.kind.capitalized : by == "coordinator" ? "Coordinator" : by) \u{00B7} \(PhoneText.ago(item.changed))"
    }
}

/// Those of every project on every Mac, and of the chats outside projects.
struct ArtifactsScreen: View {
    @State private var words = ""
    @State private var folded: Set<String> = []
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize

    private struct Group: Identifiable {
        let link: PhoneLink
        let project: UUID
        let name: String
        let items: [RemoteArtifactItem]
        var id: String { "\(link.id) \(project)" }
    }

    private func groups(of link: PhoneLink, _ wanted: String) -> [Group] {
        (link.projects.map { ($0.id, $0.name) } + [(RemoteWire.noProject, "Chats")]).compactMap { project, name in
            let items = link.artifacts(of: project).filter { $0.fits(wanted) }
            return items.isEmpty ? nil : Group(link: link, project: project, name: name, items: items)
        }
    }

    var body: some View {
        let links = app.shown.links, wanted = words.trimmingCharacters(in: .whitespaces), all = links.map { ($0, groups(of: $0, wanted)) }
        ListPage(title: "Artifacts") {
            VStack(alignment: .leading, spacing: 0) {
                if app.searchesPage { PageSearch(name: "Search artifacts", words: $words).transition(.opacity.combined(with: .offset(y: isCalm ? 0 : -10))) }
                ForEach(links) { MacTrouble(link: $0, isInUse: links.count == 1) }
                ForEach(all, id: \.0.id) { link, groups in
                    if links.count > 1, !groups.isEmpty || (link.isFresh && !link.listsArtifacts) { MacHeading(link: link) }
                    ForEach(groups) { group($0, isLooking: !wanted.isEmpty) }
                    if link.isFresh, !link.listsArtifacts { Text("Update Aere on \(link.name) to see its artifacts.").font(.subheadline).soft().padding(.horizontal, 6).padding(.bottom, 8) }
                }
                if all.allSatisfy(\.1.isEmpty), links.contains(where: \.listsArtifacts) { Text(wanted.isEmpty ? "No artifacts yet" : "Nothing found").font(.subheadline).soft().padding(.leading, 6) }
            }
            .motion(value: all.map { $0.1.map { "\($0.id)\($0.items.map(\.id))" } })
            .animation(Feel.quiet.moving(isCalm) ?? .fade, value: app.searchesPage)
        }
        .onChange(of: app.searchesPage) { if !app.searchesPage { words = "" } }
    }

    @ViewBuilder private func group(_ group: Group, isLooking: Bool) -> some View {
        let isOpen = isLooking || !folded.contains(group.id)
        FoldHeading(title: "\(group.name) \u{00B7} \(group.items.count)", isOpen: Binding { isOpen } set: { if $0 { folded.remove(group.id) } else { folded.insert(group.id) } }).padding(.leading, 6)
        if isOpen {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 240 : 148), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                ForEach(group.items) { ArtifactCard(link: group.link, project: group.project, item: $0).transition(.opacity) }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 14)
            .transition(.opacity)
        }
    }
}

extension AppModel {
    /// Where there is one that says what its agents made.
    func showArtifacts() { if let link = shown.links.first { show([.artifacts(mac: link.id)]) } }

    /// Of one in a list, or that is open. Its Mac's own menu has the same.
    func acts(for item: RemoteArtifactItem, of project: UUID, on link: PhoneLink, in place: Naming.Place) -> [HoldAct] {
        let now = link.artifacts(of: project).first(where: { $0.id == item.id }) ?? item
        let copy = now.kind == "image" ? [HoldAct(name: "Copy Image", icon: .copy, ticks: true) {
            let one = link.artifacts.item(now.id, in: now.chat)
            Task {
                if one.about == nil { await one.look() }
                guard let about = one.about, about.kind == "image", let version = about.version, let file = about.file else { return }
                guard let found = await one.file(file, version: version) else { return }
                ImageCopy.copy(found.data)
            }
        }] : []
        guard link.mayEditArtifacts(of: project), naming?.chat != item.id else { return copy }
        let isCoordinators = link.project(project)?.coordinator?.id == now.chat, isChatThere = isCoordinators || link.thread(now.chat) != nil
        return copy + (isChatThere ? [HoldAct(name: "Open Its Chat", icon: .chats) {
            if isCoordinators { self.show([.project(mac: link.id, project)]) } else if project == RemoteWire.noProject { self.show([.chat(mac: link.id, project: project, now.chat)]) } else { self.openThread(now.chat, of: project, on: link.id) }
        }] : [])
            + (link.pinsArtifacts ? [HoldAct(name: now.isPinned ? "Unpin" : "Pin", icon: .pin) { self.edit(artifact: item.id, of: project, .pin(!now.isPinned), on: link) }] : [])
            + [HoldAct(name: "Rename", icon: .pencil) { self.startNaming(Naming(chat: item.id, place: place), now.title) }]
            + (link.setsUpProjects ? [HoldAct(name: "Duplicate", icon: .copy, ticks: true) { self.edit(artifact: item.id, of: project, .duplicate(as: UUID()), on: link) }] : []) + [
                HoldAct(name: "Delete", icon: .bin, question: "Delete \u{201C}\(short(now.title))\u{201D} for good?") {
                    self.leave(artifact: item.id)
                    self.edit(artifact: item.id, of: project, .delete, on: link)
                }]
    }

    /// Typed over in place, as a thread's.
    func rename(artifact: UUID, of project: UUID, _ name: String, on link: PhoneLink) {
        if naming?.chat == artifact { naming = nil }
        guard name != nameWas else { return }
        edit(artifact: artifact, of: project, .rename(name), on: link)
    }

    func edit(artifact: UUID, of project: UUID, _ edit: RemoteArtifactEdit, on link: PhoneLink) {
        Task { if let problem = await link.edit(artifact: artifact, of: project, edit) { editProblem = problem } }
    }
}
