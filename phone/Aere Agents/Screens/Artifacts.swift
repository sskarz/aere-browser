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

/// Those of every project on every Mac, and of the chats outside projects: the Quiet Ink Index (`a28`, Option C),
/// newest first across machines, with one machine/kind chip strip and light recency groups.
struct ArtifactsScreen: View {
    @State private var words = ""
    @State private var filter: PhoneArtifactFilter = .all
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private func entries(of links: [PhoneLink], wanted: String) -> [PhoneArtifactEntry] {
        links.flatMap { link in
            (link.projects.map { ($0.id, $0.name) } + [(RemoteWire.noProject, "Chats")]).flatMap { project, name in
                link.artifacts(of: project).filter { $0.fits(wanted) }.map { item in
                    PhoneArtifactEntry(item: item, machineID: link.id, machineName: link.name, isOnline: link.isOn, projectID: project, projectName: name)
                }
            }
        }
    }

    private func makeChips(machines: [PhoneArtifactMachine], kinds: [PhoneArtifactKind]) -> [ArtifactChip] {
        [ArtifactChip(filter: .all, title: "All", mark: .none)]
            + machines.map { ArtifactChip(filter: .machine($0.id), title: $0.name, mark: $0.isOnline ? .online : .away) }
            + kinds.map { ArtifactChip(filter: .kind($0), title: $0.title, mark: .none) }
    }

    var body: some View {
        let links = app.shown.links, wanted = words.trimmingCharacters(in: .whitespaces)
        let all = entries(of: links, wanted: ""), found = wanted.isEmpty ? all : entries(of: links, wanted: wanted)
        let machines = PhoneArtifactIndex.orderedMachines(links.map { PhoneArtifactMachine(id: $0.id, name: $0.name, isOnline: $0.isOn) })
        let chipItems = makeChips(machines: machines, kinds: PhoneArtifactIndex.kinds(in: all))
        let active = chipItems.contains { $0.filter == filter } ? filter : .all
        let showing = PhoneArtifactIndex.filter(found, by: active), sections = PhoneArtifactIndex.sections(showing, now: Date())
        ListPage(title: "Artifacts") {
            VStack(alignment: .leading, spacing: 0) {
                if app.searchesPage { PageSearch(name: "Search artifacts", words: $words).transition(.opacity.combined(with: .offset(y: isCalm ? 0 : -10))) }
                ForEach(links) { MacTrouble(link: $0, isInUse: links.count == 1) }
                ArtifactFilterStrip(chips: chipItems, picked: active) { filter = $0 }
                ForEach(links) { link in
                    if link.isFresh, !link.listsArtifacts { Text("Update Aere on \(link.name) to see its artifacts.").font(.subheadline).soft().padding(.horizontal, 6).padding(.bottom, 8) }
                }
                if sections.isEmpty, links.contains(where: \.listsArtifacts) {
                    Text(wanted.isEmpty && active == .all ? "No artifacts yet" : "Nothing found").font(.subheadline).soft().padding(.leading, 6)
                } else {
                    ForEach(sections) { section in ArtifactIndexSection(title: section.recency.title, entries: section.entries, links: links) }
                }
            }
            .motion(value: showing.map(\.id))
            .animation(Feel.quiet.moving(isCalm) ?? .fade, value: app.searchesPage)
        }
        .onChange(of: app.searchesPage) { if !app.searchesPage { words = "" } }
    }
}

private struct ArtifactChip: Identifiable {
    enum Mark { case none, online, away }

    let filter: PhoneArtifactFilter
    let title: String
    let mark: Mark
    var id: PhoneArtifactFilter { filter }
}

/// The horizontal strip of filter chips: All, each Mac (online first), then the kinds present.
private struct ArtifactFilterStrip: View {
    let chips: [ArtifactChip]
    let picked: PhoneArtifactFilter
    let pick: (PhoneArtifactFilter) -> Void
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(chips) { chip in
                    let isOn = chip.filter == picked
                    Button { withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { pick(chip.filter) } } label: {
                        HStack(spacing: 5) {
                            if chip.mark != .none { Circle().fill(dotColor(chip.mark, isOn: isOn)).frame(width: 6.5, height: 6.5) }
                            Text(verbatim: chip.title).font(.system(.footnote, design: .rounded, weight: .bold)).lineLimit(1)
                        }
                        .foregroundStyle(isOn ? Color.card : Color.inkSoft)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 31)
                        .background(isOn ? Color.ink : Color.card, in: Capsule())
                        .overlay { Capsule().strokeBorder(isOn ? Color.ink : Color.line, lineWidth: 1.8) }
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel(accessibilityLabel(chip))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .accessibilityLabel("Filter artifacts")
        .padding(.bottom, 8)
    }

    private func dotColor(_ mark: ArtifactChip.Mark, isOn: Bool) -> Color {
        switch mark {
        case .online: return isOn ? Color.good.mix(with: .card, by: 0.45) : Color.good
        case .away: return isOn ? Color.card.opacity(0.55) : Color.inkSoft.opacity(0.55)
        case .none: return .clear
        }
    }

    private func accessibilityLabel(_ chip: ArtifactChip) -> String {
        switch chip.mark {
        case .online: "\(chip.title), Online"
        case .away: "\(chip.title), Away"
        case .none: chip.title
        }
    }
}

/// A serif italic recency heading with a hairline, and its single-column rows.
private struct ArtifactIndexSection: View {
    let title: String
    let entries: [PhoneArtifactEntry]
    let links: [PhoneLink]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(verbatim: title).font(.system(.subheadline, design: .serif, weight: .bold).italic()).foregroundStyle(Color.inkSoft)
                Rectangle().fill(Color.line).frame(height: 1.2).frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 2)
            .padding(.top, 2)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(entries) { entry in
                if let link = links.first(where: { $0.id == entry.machineID }) {
                    ArtifactIndexRow(link: link, entry: entry).transition(.opacity)
                }
            }
        }
        .padding(.bottom, 10)
    }
}

/// One artifact in the Quiet Ink Index: a 48pt thumbnail (cached picture or crisp kind mark), readable title, and one quiet meta line.
private struct ArtifactIndexRow: View {
    let link: PhoneLink
    let entry: PhoneArtifactEntry
    @State private var picture: UIImage?
    private let app = AppModel.shared
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .subheadline) private var thumb: CGFloat = 48

    var body: some View {
        let item = entry.item, project = entry.projectID
        let one = link.artifacts.item(item.id, in: project), isNew = link.thread(item.chat)?.isUnseen == true
        Group {
            // (A field in a button would press it.)
            if app.naming == Naming(chat: item.id, place: .artifacts) {
                row(item, isNew: isNew) { NameField(name: item.title) { app.rename(artifact: item.id, of: project, $0, on: link) } }
            } else {
                Button { app.open(artifact: item.id, in: project, of: project, on: link.id) } label: {
                    row(item, isNew: isNew) { Text(verbatim: item.title).lineLimit(textSize.isAccessibilitySize ? 3 : 2).fixedSize(horizontal: false, vertical: true) }
                }
                .buttonStyle(.pressRow)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.title)
                .accessibilityValue([isNew ? "New" : nil, item.isPinned ? "Pinned" : nil, entry.projectName, entry.machineName, entry.isOnline ? "Online" : "Away", PhoneText.ago(item.changed)].compactMap { $0 }.joined(separator: ", "))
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

    private func row(_ item: RemoteArtifactItem, isNew: Bool, @ViewBuilder _ name: () -> some View) -> some View {
        HStack(spacing: 11) {
            thumbnail(item, isNew: isNew)
            VStack(alignment: .leading, spacing: 2.5) {
                name().font(.system(.subheadline, design: .rounded, weight: .bold)).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    Circle().fill(entry.isOnline ? Color.good : Color.inkSoft.opacity(0.55)).frame(width: 6, height: 6)
                    Text(verbatim: "\(entry.projectName) \u{00B7} \(entry.machineName)").font(.system(.caption, design: .rounded, weight: .semibold)).foregroundStyle(Color.inkSoft).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                if item.isPinned { PenMark(.pin, side: 12, weight: 2.5).foregroundStyle(Color.signal) }
                TimelineView(.everyMinute) { _ in
                    Text(verbatim: PhoneText.ago(item.changed)).font(.system(.caption2, design: .rounded, weight: .bold)).foregroundStyle(Color.inkSoft.opacity(0.7)).monospacedDigit()
                }
            }
            .padding(.top, 1)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        .contentShape(.rect)
    }

    private func thumbnail(_ item: RemoteArtifactItem, isNew: Bool) -> some View {
        let kind = PhoneArtifactKind(item.kind), shape = RoundedRectangle(cornerRadius: thumb * 0.25, style: .continuous)
        return ZStack {
            shape.fill(kind.tint.opacity(0.16))
            if let picture {
                Image(uiImage: picture).resizable().scaledToFill().frame(width: thumb, height: thumb).clipped().transition(.opacity)
            } else {
                PenMark(kind.icon, side: thumb * 0.44, weight: 2).foregroundStyle(kind.tint).transition(.opacity)
            }
        }
        .frame(width: thumb, height: thumb)
        .clipShape(shape)
        .overlay { shape.strokeBorder(isNew ? Color.ink : Color.line, lineWidth: 1.6) }
        .overlay(alignment: .topLeading) {
            if isNew {
                ZStack {
                    Circle().fill(Color.card).frame(width: 10.5, height: 10.5)
                    Circle().fill(Color.signal).frame(width: 7, height: 7)
                }
                .padding(4)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .accessibilityHidden(true)
    }
}

private extension PhoneArtifactKind {
    var icon: PenIcon {
        switch self {
        case .design: .grid
        case .doc: .note
        case .slides: .one
        case .diagram: .twig
        case .image: .picture
        case .other: .file
        }
    }

    var tint: Color {
        switch self {
        case .design: Color.stampBlue
        case .doc: Color.stampOchre
        case .slides, .diagram: Color.stampMoss
        case .image: Color.stampPlum
        case .other: Color.inkSoft
        }
    }
}

extension AppModel {
    /// Where there is one that says what its agents made.
    func showArtifacts() { if let link = shown.links.first { show([.artifacts(mac: link.id)]) } }

    /// Of one in a list, or that is open. Its Mac's own menu has the same.
    func acts(for item: RemoteArtifactItem, of project: UUID, on link: PhoneLink, in place: Naming.Place) -> [HoldAct] {
        let now = link.artifacts(of: project).first(where: { $0.id == item.id }) ?? item
        let copy = now.kind == "image" ? [HoldAct(name: "Copy Image", icon: .copy, works: {
            let one = link.artifacts.item(now.id, in: now.chat)
            if one.about == nil { await one.look() }
            guard let about = one.about, about.kind == "image", let version = about.version, let file = about.file else { return false }
            guard let found = await one.file(file, version: version) else { return false }
            return await ImageCopy.copy(found.data, type: found.type)
        }) {}] : []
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
