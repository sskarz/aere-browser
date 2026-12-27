//
//  Sidebar.swift
//  Aere Agents
//
//  Everything there is on the person's Macs, and the search over it. It is beside the page on an open iPhone Duo on its side, and behind it anywhere else
//  (`Shell`).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct Sidebar: View {
    let isOut: Bool
    @State private var words = ""
    @FocusState private var isSearching: Bool
    @AppStorage("sidebarProjects") private var showsProjects = true
    @AppStorage("sidebarChats") private var showsChats = true
    /// Any of it is on screen. What moves in it stands still otherwise.
    let isSeen: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.isOverKeyboard) private var isOverKeyboard

    private var links: [PhoneLink] { app.shown.links }
    /// Of all Macs, the one used last first.
    private var chats: [Row] {
        let all = links.flatMap { link in (link.plainChats ?? []).map { Row(link: link, project: nil, thread: $0) } }
        // One Mac has them in their order already.
        guard links.count > 1 else { return all }
        return all.enumerated().sorted { a, b in
                // On its way: in front. Two of the same minute stay as they came.
                let (one, two) = (a.element.thread?.since ?? .distantFuture, b.element.thread?.since ?? .distantFuture)
                return one == two ? a.offset < b.offset : one > two
            }.map(\.element)
    }
    private var projects: [Row] { links.flatMap { link in link.projects.map { Row(link: link, project: $0, thread: nil) } } }

    /// A project, one of its threads, or a chat outside projects.
    fileprivate struct Row: Identifiable {
        let link: PhoneLink
        let project: RemoteProject?
        let thread: RemoteThread?
        var id: String { "\(link.id) \((thread?.id ?? project?.id)?.uuidString ?? "")" }
        var title: String { thread?.title ?? project?.name ?? "" }
        var page: Page { thread.map { .chat(mac: link.id, project: project?.id ?? RemoteWire.noProject, $0.id) } ?? .project(mac: link.id, project?.id ?? UUID()) }
    }

    private var found: [Row] {
        let threads = links.flatMap { link in link.projects.flatMap { project in project.threads.map { Row(link: link, project: project, thread: $0) } } }
        return (projects + threads + chats).filter { $0.title.localizedStandardContains(wanted) || $0.thread != nil && $0.project?.name.localizedStandardContains(wanted) == true }
    }
    private var wanted: String { words.trimmingCharacters(in: .whitespaces) }
    private var isLooking: Bool { !wanted.isEmpty }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLooking {
                    let hits = found
                    ForEach(hits) { row($0) }
                    if hits.isEmpty { Text("Nothing found").font(.subheadline).soft().padding(.horizontal, 10).padding(.top, 14) }
                } else {
                    place(.projects)
                    place(.needs)
                    if links.contains(where: \.listsArtifacts) {
                        SideRow(title: "Artifacts", isShown: app.isWide && showsArtifacts) { PenMark(.file, side: 21) } end: {} action: { app.showArtifacts() }
                    }
                    if let link = links.first(where: \.saysUsage) {
                        SideRow(title: "Usage", isShown: app.isWide && showsUsage) { PenMark(.meter, side: 21) } end: {} action: { app.show([.usage(mac: link.id)]) }
                    }
                    if !projects.isEmpty {
                        FoldHeading(title: "Projects", isOpen: $showsProjects).padding(.leading, 10).padding(.top, 8)
                        if showsProjects { ForEach(projects) { row($0) } }
                    }
                    let all = chats
                    if !all.isEmpty {
                        FoldHeading(title: "Chats", isOpen: $showsChats).padding(.leading, 10).padding(.top, 8)
                        if showsChats { ForEach(all) { row($0) } }
                    }
                    // Its chats would be missed here.
                    ForEach(links.filter { $0.isFresh && $0.plainChats == nil }) { Text("Update Aere on \($0.name) to see its chats.").font(.footnote).soft().padding(.horizontal, 10).padding(.top, 14) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
            .motion(value: isLooking)
            // What was closed or deleted leaves room for the others.
            .motion(value: chats.count)
            .motion(value: projects.map { "\($0.id)\($0.project?.isMuted == true)" })
            .putsKeyboardAway()
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) { top }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
        .onChange(of: app.isSearching) { if app.isSearching { isSearching = true } }
        .onChange(of: isSearching) { if app.isSearching != isSearching { app.isSearching = isSearching } }
        .onChange(of: isOut) {
            guard !isOut else { return }
            isSearching = false
            words = ""
        }
        .accessibilityAction(.escape) { app.toggleSide() }
    }

    private var top: some View {
        HStack(spacing: 0) {
            Text("Aere").font(.headline2).fontDesign(.serif).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            // Beside the page it is one of `ShellMarks`.
            if !app.isWide { round(.sidebar, "Hide Sidebar") { app.toggleSide() } }
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .modifier(AtTop())
        .background { LinearGradient(stops: [.init(color: .card, location: 0.6), .init(color: .card.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom).padding(.bottom, -8).ignoresSafeArea(edges: .top).allowsHitTesting(false) }
    }

    private var bottom: some View {
        HStack(spacing: 10) {
            round(.gear, "Your Macs") { app.showMacs() }
            HStack(spacing: 8) {
                PenMark(.search, side: 18).soft()
                TextField("Search", text: $words, prompt: Text("Search").foregroundStyle(Color.inkSoft)).focused($isSearching).accessibilityLabel("Search").submitLabel(.search).autocorrectionDisabled()
                if !words.isEmpty { Button { words = "" } label: { PenMark(.close, side: 13).soft().frame(width: 30, height: 44) }.buttonStyle(.press).accessibilityLabel("Clear") }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.leading, 13)
            .padding(.trailing, words.isEmpty ? 13 : 4)
            .frame(height: 46)
            .onInk(corner: 23, shadow: 3)
            .contentShape(.rect)
            .onTapGesture { isSearching = true }
            round(.write, "New Chat", isDark: true) { app.newChat() }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, isOverKeyboard ? 10 : 6)
        .background { LinearGradient(colors: [.card.opacity(0), .card], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.4)).ignoresSafeArea(.container, edges: .bottom).allowsHitTesting(false) }
    }

    private func round(_ icon: PenIcon, _ name: String, isDark: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PenMark(icon, side: 21).foregroundStyle(isDark ? Color.card : .ink).frame(width: 46, height: 46).background { InkSurface(corner: 23, fill: isDark ? .ink : .card, shadow: 3) }
        }
        .buttonStyle(.press)
        .dynamicTypeSize(.large)
        .accessibilityLabel(name)
    }

    /// Over a chat too: only its own row is marked then.
    private var showsUsage: Bool { if case .usage? = app.path.last { true } else { false } }

    private var showsArtifacts: Bool { if case .artifacts? = app.path.first { !showsUsage } else { false } }

    /// A tab, which has no other name here.
    private func place(_ tab: Tab) -> some View {
        SideRow(title: tab.name, isShown: app.isWide && app.tab == tab && app.path.isEmpty) { PenMark(tab.icon, side: 21) } end: { if tab == .needs, app.needsSomething { NeedDot() } } action: { app.show(tab) }
    }

    private func row(_ row: Row) -> some View {
        let isAlone = links.count == 1, group = row.thread?.group ?? row.project.map { project in project.chats.contains { $0.group == "needsYou" } ? "needsYou" : project.isWorking ? "working" : "" } ?? ""
        let isNamed = (row.thread?.id ?? row.project?.id).map { app.naming == Naming(chat: $0, place: .side) } ?? false
        return SideRow(title: row.title, isShown: app.isWide && !showsUsage && app.path.contains(row.page), rename: isNamed ? { name in
            if let chat = row.thread?.id { app.rename(chat, name, on: row.link) } else if let project = row.project { app.rename(project: project.id, name, on: row.link) }
        } : nil) {
            if let project = row.project { ProjectMark(stored: project.icon, side: 26) } else { AgentMark(kind: row.thread?.agent ?? "") }
        } end: {
            if row.thread == nil, row.project?.isMuted == true { PenMark(.mute, side: 15).soft().transition(.opacity) }
            RowState(group: row.link.isFresh && (isSeen || group != "working") ? group : "", isUnseen: row.thread?.isUnseen == true)
            // On which of them.
            if !isAlone { MacMark(link: row.link, hasLamp: false).opacity(row.link.isOn ? 0.9 : 0.4) }
        } action: {
            let isThread = row.project != nil && row.thread != nil
            app.show(isThread ? [.project(mac: row.page.mac, row.page.project), row.page] : [row.page])
        }
        .holds { row.thread.map { app.acts(for: $0, of: row.page.project, on: row.link, in: .side) } ?? row.project.map { app.acts(for: $0, on: row.link, in: .side) } ?? [] }
        .accessibilityValue([group == "needsYou" ? "Needs you" : group == "working" ? "Working" : nil, row.thread == nil && row.project?.isMuted == true ? "Muted" : nil, isAlone ? nil : row.link.name].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct SideRow<Mark: View, End: View>: View {
    let title: String
    let isShown: Bool
    /// Its name is typed over.
    var rename: ((String) -> Void)?
    @ViewBuilder var mark: Mark
    @ViewBuilder var end: End
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // (A field in a button would press it.)
        if let rename { row { NameField(name: title, done: rename) } } else {
            // (One word gets smaller before it breaks.)
            let isWord = title.count <= 12 && !title.contains(" ")
            Button(action: action) { row { Text(verbatim: title).lineLimit(textSize.isAccessibilitySize && !isWord ? 2 : 1).minimumScaleFactor(isWord ? 0.7 : 1).multilineTextAlignment(.leading) } }
                .buttonStyle(.pressRow)
                .accessibilityAddTraits(isShown ? .isSelected : [])
        }
    }

    private func row(@ViewBuilder name: () -> some View) -> some View {
        HStack(spacing: 12) {
            mark.frame(minWidth: 28)
            name().bold().frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 9) { end }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .background { if isShown { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.ink.opacity(0.08)) } }
        .contentShape(.rect)
    }
}
