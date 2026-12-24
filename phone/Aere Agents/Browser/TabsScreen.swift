//
//  TabsScreen.swift
//  Aere Agents
//
//  (iPhone browser) The Mac's sidebar as a page of its own, or beside the page on an open iPhone Duo: Favorites, pinned tabs, Today, and the Spaces at the bottom.
//

import AereBrowserKit
import AerePhoneKit
import Foundation
import SwiftUI

struct TabsScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(AppModel.self) private var agents
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.barEdge) private var barEdge

    /// iOS shows Settings and New Tab beside this page (`SideBar`).
    private var hasSideBar: Bool { barEdge != nil && model.isOnTabs }

    var body: some View {
        let sidebar = model.sidebar, space = sidebar.space
        let favorites = sidebar.favorites(of: space.profile), pinned = sidebar.pinned(in: space.id), today = sidebar.today(in: space.id)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(space.name).font(.display).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !hasSideBar { BarButton(name: "Settings", symbol: "gearshape") { model.sheet = .settings } }
                }
                .padding(.leading, 6)
                AgentsRow(needs: agents.shown.needs.count)
                SyncCard()
                if !favorites.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: textSize.isAccessibilitySize ? 2 : 4), spacing: 9) {
                        ForEach(favorites) { FavoriteTile(item: $0, isShown: space.selected == $0.id) }
                    }
                    .padding(.top, 12)
                }
                if !pinned.isEmpty {
                    Heading("Pinned")
                    PinnedList(items: pinned, space: space.id)
                }
                HStack {
                    Heading("Today")
                    Spacer()
                    if !today.isEmpty { Button("Clear") { model.clearToday() }.font(.subheadline.bold()).foregroundStyle(Color.ink).frame(minWidth: 44, minHeight: 44, alignment: .bottomTrailing).padding(.trailing, 8) }
                }
                ForEach(today) { TabRow(item: $0) }
                if today.isEmpty { Text("Nothing is open.").padding(.horizontal, 12).frame(minHeight: 48) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                // Beside a page, the page has it.
                if let note = model.note, model.isOnTabs { NoteView(note: note).padding(.horizontal, 10).transition(.opacity) }
                SpacesBar(hasNewTab: !hasSideBar)
            }
            .motion(value: model.note)
        }
    }
}

private struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        // (The design twice: at this size the app's own `fontDesign(.rounded)` wins over the font's.)
        Text(text).font(.system(.title3, design: .serif, weight: .bold)).italic().fontDesign(.serif)
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.signal).frame(height: 2.4) }
            .padding(.top, 17).padding(.leading, 6).padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct AgentsRow: View {
    let needs: Int
    @ScaledMetric private var side = 26.0
    @Environment(BrowserModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // Side by side, "Agents" would break in the middle of the word at the largest sizes.
        let words = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 11))
        Button { model.isShowingAgents = true } label: {
            HStack(spacing: 11) {
                Image(systemName: "cursorarrow").font(.body.bold()).frame(width: side)
                words {
                    Text("Agents").bold().frame(maxWidth: .infinity, alignment: .leading)
                    if needs > 0 { Text(needs == 1 ? "1 needs you" : "\(needs) need you").font(.small).foregroundStyle(Color.signal) }
                }
                Image(systemName: "chevron.right").font(.footnote.bold()).soft()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 50)
            .paperCard(corner: 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Only when there is something to do about it.
private struct SyncCard: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let sync = model.browser.sync
        if let trouble = sync.trouble, sync.isOn, trouble != .offline {
            card(trouble.words.title, "Sync Settings", .settings)
        } else if !sync.isOn, sync.stopped != nil || model.sidebar.spaces.count == 1 {
            card(sync.stopped?.words ?? "Bring your Spaces and pinned tabs from your Mac.", "Bring Them Over", .join)
        }
    }

    private func card(_ text: String, _ button: String, _ sheet: BrowserModel.Sheet) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(text).font(.subheadline)
            Button(button) { model.sheet = sheet }.buttonStyle(.inkSmall)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard(.line)
        .padding(.top, 8)
    }
}

private struct FavoriteTile: View {
    let item: PhoneItem
    let isShown: Bool
    @Environment(BrowserModel.self) private var model

    var body: some View {
        Button { model.show(item.id) } label: {
            VStack(spacing: 3) {
                SiteMark(url: item.url, title: item.shownTitle)
                Text(item.shownTitle).font(.caption2.bold()).lineLimit(1)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 60)
            .paperCard(isShown ? .signal : .ink, corner: 15)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { TabActions(item: item) }
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

private struct PinnedList: View {
    let items: [PhoneItem]
    let space: UUID
    var depth = 0
    @Environment(BrowserModel.self) private var model

    var body: some View {
        ForEach(items) { item in
            if item.kind == .folder {
                FolderRow(item: item).padding(.leading, inset)
                // (Type-erased, since a folder holds folders.)
                if item.isExpanded { AnyView(PinnedList(items: model.sidebar.pinned(in: space, folder: item.id), space: space, depth: depth + 1)) }
            } else {
                TabRow(item: item).padding(.leading, inset)
            }
        }
    }

    private var inset: CGFloat { CGFloat(min(depth, 4)) * 16 }
}

private struct FolderRow: View {
    let item: PhoneItem
    /// As wide as a tab's mark, at every text size.
    @ScaledMetric private var side = 26.0
    @State private var isRenaming = false
    @Environment(BrowserModel.self) private var model

    var body: some View {
        Button { model.browser.change { $0.expand(item.id, !item.isExpanded) } } label: {
            HStack(spacing: 11) {
                Image(systemName: item.isExpanded ? "folder" : "folder.fill").font(.body.weight(.semibold)).frame(width: side)
                Text(item.shownTitle).bold().lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(item.isExpanded ? "Open" : "Closed")
        .contextMenu {
            Button("Rename", systemImage: "pencil") { isRenaming = true }
            Button("Delete Folder", systemImage: "trash", role: .destructive) { model.deleting = item }
        }
        .modifier(Renaming(item: item, isShown: $isRenaming))
    }
}

private struct TabRow: View {
    let item: PhoneItem
    @State private var isRenaming = false
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let isShown = model.sidebar.space.selected == item.id
        HStack(spacing: 0) {
            Button { model.show(item.id) } label: {
                HStack(spacing: 11) {
                    SiteMark(url: item.address, title: item.shownTitle)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.shownTitle).bold().lineLimit(1)
                        if item.isAway { Text("Away from its pinned page").font(.caption).soft() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 12)
                .padding(.vertical, 4)
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isShown ? .isSelected : [])
            // A pinned tab has one only while its page is open: closing it puts it back to its own address.
            if item.section == .today || model.pages[item.id] != nil {
                Button { model.close(item.id) } label: { Image(systemName: "xmark").font(.footnote.bold()).soft().frame(width: 44, height: 48).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityLabel("Close \(item.shownTitle)")
            }
        }
        .background { if isShown { UnevenRoundedRectangle.drawn(14).fill(Color.card).shadow(color: .black.opacity(0.35), radius: 0, x: 4, y: 4) } }
        .overlay { if isShown { UnevenRoundedRectangle.drawn(14).strokeBorder(Color.ink, lineWidth: 2) } }
        .contextMenu { TabActions(item: item, rename: { isRenaming = true }) }
        .modifier(Renaming(item: item, isShown: $isRenaming))
    }
}

/// What can be done with a tab, wherever it is pressed.
struct TabActions: View {
    let item: PhoneItem
    var rename: (() -> Void)?
    @Environment(BrowserModel.self) private var model

    var body: some View {
        if item.isAway { Button("Back to Its Pinned Page", systemImage: "arrow.uturn.backward") { model.goHome(item.id) } }
        if item.section != .pinned { Button("Pin", systemImage: "pin") { model.browser.change { $0.pin(item.id) } }.disabled(item.url == nil) }
        if item.section != .favorite { Button("Add to Favorites", systemImage: "star") { model.browser.change { $0.favorite(item.id) } }.disabled(item.url == nil) }
        if item.section != .today { Button(item.section == .pinned ? "Unpin" : "Remove from Favorites", systemImage: "pin.slash") { model.unpin(item.id) } }
        if item.section == .pinned || item.parent != nil {
            let folders = item.space.map { space in model.sidebar.items.filter { $0.kind == .folder && $0.space == space && $0.id != item.parent } } ?? []
            Menu("Move to Folder", systemImage: "folder") {
                if item.parent != nil { Button("No Folder") { model.browser.change { $0.pin(item.id) } } }
                ForEach(folders) { folder in Button(folder.shownTitle) { model.browser.change { $0.pin(item.id, folder: folder.id) } } }
                Button("New Folder", systemImage: "folder.badge.plus") {
                    model.browser.change { sidebar in
                        guard let space = item.space, let folder = sidebar.makeFolder("Folder", in: space) else { return }
                        sidebar.pin(item.id, folder: folder)
                    }
                }
            }
        }
        if let rename { Button("Rename", systemImage: "pencil", action: rename) }
        if item.section == .today { Button("Close Tab", systemImage: "xmark") { model.close(item.id) } } else {
            Button("Delete", systemImage: "trash", role: .destructive) { model.deleting = item }
        }
    }
}

private struct Renaming: ViewModifier {
    let item: PhoneItem
    @Binding var isShown: Bool
    @State private var name = ""
    @Environment(BrowserModel.self) private var model

    func body(content: Content) -> some View {
        content
            .alert("Rename", isPresented: $isShown) {
                TextField("Name", text: $name)
                Button("Save") { model.browser.change { $0.rename(item.id, to: name) } }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: isShown) { if isShown { name = item.shownTitle } }
    }
}

private struct SpacesBar: View {
    let hasNewTab: Bool
    @Environment(BrowserModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(model.sidebar.spaces) { space in
                        let isCurrent = space.id == model.sidebar.current
                        Button { model.go(to: space.id) } label: {
                            SpaceMark(look: space.look).padding(5).overlay { if isCurrent { Circle().strokeBorder(Color.signal, lineWidth: 2.4) } }
                                .frame(width: 44, height: 48).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(space.name)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            if hasNewTab { Button { model.newTab() } label: { Label("New Tab", systemImage: "plus").fixedSize() }.buttonStyle(InkButton(isPrimary: true, isWide: false)) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background { SpacePaper(look: model.sidebar.space.look).ignoresSafeArea() }
    }
}

/// Its icon when it has one, else its color.
private struct SpaceMark: View {
    let look: PhoneLook
    var body: some View {
        switch look.icon {
        case .symbol(let name): Image(systemName: name).font(.system(size: 17, weight: .bold)).foregroundStyle(Color.ink).frame(width: 24, height: 24)
        case .emoji(let text): Text(text).font(.system(size: 18)).frame(width: 24, height: 24)
        case nil: SpaceDot(look: look).padding(1)
        }
    }
}
