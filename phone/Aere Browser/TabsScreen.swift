//
//  TabsScreen.swift
//  Aere Browser (iPhone)
//
//  The Mac's sidebar, coming up over the page or beside it on an open iPhone Duo: Favorites, pinned tabs, Today, and at the
//  bottom the Space, the other Spaces and a new tab.
//

import AereBrowserKit
import Foundation
import SwiftUI

/// Over the page, only as high as the tabs are.
struct TabsPanel: View {
    @Environment(BrowserModel.self) private var model
    @State private var scrolls = false

    var body: some View {
        TabsList(scrolls: $scrolls)
            .rising(on: SpacePaper(look: model.sidebar.space.look))
            .modifier(SpaceInk(look: model.sidebar.space.look))
            // A list that scrolls keeps the finger for itself.
            .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { drag in
                if !scrolls, model.page != nil, drag.translation.height > 80, drag.translation.height > abs(drag.translation.width) * 2 { model.leaveSearch() }
            })
    }
}

/// Beside the page, from the top of the screen down. What is pressed most is at the bottom, as in the panel.
struct TabsScreen: View {
    @Environment(BrowserModel.self) private var model
    @State private var scrolls = false
    @Environment(\.topRow) private var row

    var body: some View {
        TabsList(scrolls: $scrolls, isBeside: true)
            // Clear of the screen's round corner.
            .padding(.top, row?.taken == 0 ? 10 : 0)
            .startsAtTop(row)
            .background { SpacePaper(look: model.sidebar.space.look).ignoresSafeArea() }
            .modifier(SpaceInk(look: model.sidebar.space.look))
    }
}

private struct TabsList: View {
    @Binding var scrolls: Bool
    var isBeside = false
    @Environment(BrowserModel.self) private var model
    @Environment(\.homeRoom) private var room

    var body: some View {
        let sidebar = model.sidebar, space = sidebar.space
        let favorites = sidebar.favorites(of: space.profile), pinned = sidebar.pinned(in: space.id), today = sidebar.today(in: space.id, folder: nil)
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                AsHighAsNeeded {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            SyncNote()
                            if !favorites.isEmpty { FavoritesRow(items: favorites, shown: space.selected) }
                            PinnedList(items: pinned, space: space.id)
                            if !today.isEmpty {
                                TodayLine()
                                TodayList(items: today, space: space.id)
                            } else if favorites.isEmpty, pinned.isEmpty {
                                Text("Nothing is open.").softOnSpace().padding(.horizontal, 10).frame(minHeight: 44)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 12)
                    }
                    .softTop()
                    .scrollBounceBehavior(.basedOnSize)
                    .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > $0.containerSize.height + 1 } action: { scrolls = $1 }
                }
                .frame(maxHeight: isBeside ? .infinity : nil, alignment: .top)
                // Where the person is, in a long list.
                .task(id: space.id) { if let shown = space.selected { reader.scrollTo(shown, anchor: .center) } }
            }
            // Beside a page, the page has it.
            if model.isOnTabs, let note = model.note { NoteView(note: note).padding(.top, 6).transition(.opacity) }
            SpaceRow().padding(.bottom, isBeside && model.isFinding ? 4 : Floating.below(room) - room)
        }
        .motion(value: model.note)
        .motion(value: model.isFinding)
    }
}

/// Between what stays and what is only open. No word above it: the line and what can be done with it say enough. While the tabs are sorted it
/// says so, in the same place.
private struct TodayLine: View {
    @Environment(BrowserModel.self) private var model
    var body: some View {
        let isSorting = model.sorting == model.sidebar.current
        HStack(spacing: 10) {
            if isSorting {
                Text("Sorting").font(.footnote.bold())
                ProgressView().controlSize(.mini)
            }
            Rectangle().fill(isSorting ? Color.signal : Color.ink.opacity(0.25)).frame(height: 1.5).accessibilityElement().accessibilityLabel("Today").accessibilityAddTraits(.isHeader)
            Button(isSorting ? "Stop" : "Clear") { if isSorting { model.stopSorting() } else { model.clearToday() } }.buttonStyle(.word).font(.footnote)
                // The line takes no more room than a line.
                .padding(.vertical, -5)
                .accessibilityLabel(isSorting ? "Stop Sorting" : "Clear Today")
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
    }
}

/// Only when there is something to do about it.
private struct SyncNote: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let sync = model.browser.sync
        if let trouble = sync.trouble, sync.isOn, trouble != .offline {
            line(trouble.words.title, "Sync Settings", .settings)
        } else if !sync.isOn, sync.stopped != nil || model.sidebar.spaces.count == 1 {
            line(sync.stopped?.words ?? "Your Spaces and pinned tabs from your Mac.", "Bring Over", .join)
        }
    }

    private func line(_ text: String, _ button: String, _ sheet: BrowserModel.Sheet) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Button(button) { model.sheet = sheet }.buttonStyle(.inkSmall)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

private struct FavoritesRow: View {
    let items: [PhoneItem]
    let shown: UUID?
    @Environment(BrowserModel.self) private var model
    @ScaledMetric private var side = 42.0

    var body: some View {
        let marks = PhonePageRules.marks(for: items.map { (url: $0.url, title: $0.shownTitle) })
        LazyVGrid(columns: [GridItem(.adaptive(minimum: side + 12), spacing: 0)], spacing: 6) {
            ForEach(Array(zip(items, marks)), id: \.0.id) { item, mark in
                Button { model.show(item.id) } label: {
                    Text(mark).font(.system(size: side * 0.42, weight: .heavy, design: .rounded)).foregroundStyle(Color.ink)
                        .frame(width: side, height: side)
                        .background(Color.card, in: .rect(cornerRadius: 13, style: .continuous))
                        .overlay { if item.id == shown { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.ink, lineWidth: 2) } }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .contextMenu { TabActions(item: item) }
                .accessibilityLabel(item.shownTitle)
                .accessibilityAddTraits(item.id == shown ? .isSelected : [])
            }
        }
        .padding(.bottom, 4)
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

    private var inset: CGFloat { CGFloat(min(depth, 4)) * 14 }
}

private struct TodayList: View {
    let items: [PhoneItem]
    let space: UUID
    @Environment(BrowserModel.self) private var model

    var body: some View {
        ForEach(items) { item in
            if item.kind == .folder {
                FolderRow(item: item)
                if item.isExpanded { ForEach(model.sidebar.today(in: space, folder: item.id)) { TabRow(item: $0).padding(.leading, 14) } }
            } else {
                TabRow(item: item)
            }
        }
    }
}

private struct FolderRow: View {
    let item: PhoneItem
    /// As wide as a tab's mark, at every text size.
    @ScaledMetric private var side = 28.0
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let count = count
        Button { model.browser.change { $0.expand(item.id, !item.isExpanded) } } label: {
            HStack(spacing: 11) {
                Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: side)
                Text(item.shownTitle).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if model.browser.feeds.reading.contains(item.id) { ProgressView().controlSize(.small) } else if item.feed?.trouble != nil {
                    Image(systemName: "exclamationmark").font(.footnote.bold()).foregroundStyle(Color.signal).frame(minWidth: 22, minHeight: 22).background(Color.card, in: .capsule)
                } else if count > 0 { Text("\(count)").font(.footnote.bold()).monospacedDigit().modifier(Count(isNew: item.feed != nil)) }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.shownTitle)
        .accessibilityValue([item.isExpanded ? "Open" : "Closed", count == 0 ? nil : item.feed == nil ? "\(count) tabs" : "\(count) new", item.feed?.trouble].compactMap { $0 }.joined(separator: ", "))
        .contextMenu {
            if let feed = item.feed {
                Section(feed.trouble ?? feed.readAt.map { "Read \($0.formatted(.relative(presentation: .named)))" } ?? "Not read yet") {
                    Button("Read Again", systemImage: "arrow.clockwise") { Task { await model.browser.feeds.read(item.id) } }
                    Button("Mark All as Read", systemImage: "checkmark") { model.browser.feeds.markAllRead(item.id) }.disabled(model.sidebar.newCount(in: item.id) == 0)
                }
            }
            Button("Rename", systemImage: "pencil") { model.rename(item) }
            if item.section == .today {
                Button("Ungroup", systemImage: "folder.badge.minus") { model.browser.change { $0.delete(item.id) } }
                Button("Close Folder and Tabs", systemImage: "xmark") { model.closeFolder(item.id) }
            } else {
                Button("Delete Folder", systemImage: "trash", role: .destructive) { model.deleting = item }
            }
        }
    }

    private var symbol: String { item.feed != nil ? "dot.radiowaves.up.forward" : item.isExpanded ? "folder" : "folder.fill" }

    /// Of a feed: what is new. Of a closed folder in Today: what is in it, since those tabs are open.
    private var count: Int {
        if item.feed != nil { return model.sidebar.newCount(in: item.id) }
        return item.section == .today && !item.isExpanded ? item.space.map { model.sidebar.today(in: $0, folder: item.id).count } ?? 0 : 0
    }
}

/// What is new is red, and red needs paper behind it: a Space can have any color.
private struct Count: ViewModifier {
    let isNew: Bool
    func body(content: Content) -> some View {
        if isNew { content.foregroundStyle(Color.signal).padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22).background(Color.card, in: .capsule) } else { content.softOnSpace() }
    }
}

private struct TabRow: View {
    let item: PhoneItem
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let isShown = model.sidebar.space.selected == item.id, name = model.name(of: item)
        HStack(spacing: 0) {
            Button { model.show(item.id) } label: {
                HStack(spacing: 11) {
                    SiteMark(url: model.address(of: item), title: name, paper: isShown ? .line : .card)
                    Text(name).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if item.entry?.isNew == true { Circle().fill(Color.signal).frame(width: 7, height: 7).padding(3).background(Color.card, in: .circle).padding(.trailing, 11) }
                }
                .padding(.leading, 10)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isShown ? .isSelected : [])
            .accessibilityValue(item.entry?.isNew == true ? "New" : "")
            if item.isAway { small("arrow.uturn.backward", "Back to its pinned page") { model.goHome(item.id) } }
            // A pinned tab has one only while its page is open: closing it puts it back to its own address.
            if item.section == .today || model.pages[item.id] != nil {
                small("xmark", "Close \(name)") { model.close(item.id) }
            }
        }
        .background { if isShown { UnevenRoundedRectangle.drawn(13).fill(Color.card) } }
        .contextMenu { TabActions(item: item) }
    }

    private func small(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.footnote.bold()).softOnSpace().frame(width: 42, height: 44).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(name)
    }
}

/// What can be done with a tab, wherever it is pressed.
struct TabActions: View {
    let item: PhoneItem
    @Environment(BrowserModel.self) private var model

    var body: some View {
        if item.isAway { Button("Back to Its Pinned Page", systemImage: "arrow.uturn.backward") { model.goHome(item.id) } }
        if item.section != .pinned { Button("Pin", systemImage: "pin") { model.browser.change { $0.pin(item.id) } }.disabled(item.url == nil) }
        if item.section != .favorite { Button("Add to Favorites", systemImage: "star") { model.browser.change { $0.favorite(item.id) } }.disabled(item.url == nil) }
        if item.section != .today { Button(item.section == .pinned ? "Unpin" : "Remove from Favorites", systemImage: "pin.slash") { model.unpin(item.id) } }
        if item.section != .favorite {
            Menu("Move to Folder", systemImage: "folder") {
                if item.parent != nil { Button("No Folder") { model.browser.change { $0.move(item.id, to: nil) } } }
                ForEach(model.sidebar.folders(for: item)) { folder in Button(folder.shownTitle) { model.browser.change { $0.move(item.id, to: folder.id) } } }
                Button("New Folder", systemImage: "folder.badge.plus") { model.moveToNewFolder(item.id) }
            }
        }
        Button("Rename", systemImage: "pencil") { model.rename(item) }
        if item.section == .today { Button("Close Tab", systemImage: "xmark") { model.close(item.id) } } else if item.entry != nil {
            // Only on this phone, and still on the site.
            Button("Take Out of the Folder", systemImage: "minus.circle") { model.delete(item.id) }
        } else {
            Button("Delete", systemImage: "trash", role: .destructive) { model.deleting = item }
        }
    }
}

/// The Space, the other Spaces and a new tab. The Space's name has the few things that are needed once a month.
private struct SpaceRow: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let sidebar = model.sidebar, others = sidebar.spaces.filter { $0.id != sidebar.current }
        HStack(spacing: 0) {
            Menu {
                Picker("Space", selection: Binding { sidebar.current } set: { model.go(to: $0) }) { ForEach(sidebar.spaces) { Text($0.name).tag($0.id) } }.pickerStyle(.inline)
                if model.canSort { Button("Sort Tabs", systemImage: "wand.and.stars") { model.sortTabs() } }
                Button("New Feed Folder", systemImage: "dot.radiowaves.up.forward") { model.sheet = .feed }
                Button("History", systemImage: "clock") { model.sheet = .history }
                Button("Settings", systemImage: "gearshape") { model.sheet = .settings }
            } label: {
                HStack(spacing: 5) {
                    Text(sidebar.space.name).font(.system(.title3, design: .serif, weight: .bold)).italic().fontDesign(.serif).lineLimit(1)
                    Image(systemName: "chevron.up").font(.caption2.bold()).softOnSpace()
                }
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 10)
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .accessibilityLabel("\(sidebar.space.name), Space")
            .accessibilityHint("Other Spaces, sorting, History and Settings")
            .layoutPriority(1)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(others) { space in
                        Button { model.go(to: space.id) } label: { SpaceMark(look: space.look).frame(width: 36, height: 48).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(space.name)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            // A long name leaves one of them to see: beside the page there is no room for more.
            .frame(minWidth: CGFloat(min(others.count, 1)) * 36)
            Button { model.newTab() } label: {
                Image(systemName: "plus").font(.body.bold()).foregroundStyle(Color.card).frame(width: 44, height: 44).background(Color.ink, in: .circle).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New Tab")
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// Its icon when it has one, else its color.
private struct SpaceMark: View {
    let look: PhoneLook
    var body: some View {
        switch look.icon {
        case .symbol(let name): Image(systemName: name).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.ink)
        case .emoji(let text): Text(text).font(.system(size: 17))
        case nil: SpaceDot(look: look, side: 18)
        }
    }
}
