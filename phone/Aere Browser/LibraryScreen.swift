//
//  LibraryScreen.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) The Library: what the person keeps beside their tabs. Pages to read later, highlights and notes are the same on their Macs (`PhoneShelf`); the
//  downloads and History are this iPhone's own.
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit

enum LibraryPlace: String, CaseIterable {
    case reading, marks, notes, downloads, history

    var name: String {
        switch self {
        case .reading: "Reading List"
        case .marks: "Highlights"
        case .notes: "Notes"
        case .downloads: "Downloads"
        case .history: "History"
        }
    }

    fileprivate var icon: PenIcon {
        switch self {
        case .reading: .later
        case .marks: .marker
        case .notes: .note
        case .downloads: .drawer
        case .history: .clock
        }
    }

    fileprivate var scene: SettingsScene {
        switch self {
        case .reading: .read
        case .marks: .marks
        case .notes: .notes
        case .downloads: .files
        case .history: .history
        }
    }

    fileprivate var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

struct LibraryScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        SettingsSheet(title: "Library", scene: model.library.scene, wanted: Binding { model.wantedNote.map(SettingsPlace.note) } set: { if $0 == nil { model.wantedNote = nil } }) {} root: { _ in LibraryPages() }
            // (What was taken away can be brought back here too: the page's own place for it is behind the sheet.)
            .overlay(alignment: .bottom) {
                ZStack {
                    if let note = model.note, note.button == "Undo" { NoteView(note: note).frame(maxWidth: Floating.widest).padding(.horizontal, 18).padding(.bottom, 14).id(note.id).transition(isCalm ? .opacity : .offset(y: 26).combined(with: .opacity)) }
                }
                .animation(isCalm ? .fade : Feel.panel.animation, value: model.note)
            }
    }
}

private struct LibraryPages: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm
    /// The next place comes from the side its icon is on.
    @State private var goesOn = true

    var body: some View {
        let place = model.library
        VStack(spacing: 0) {
            LibraryTabs(chosen: place) { next in
                guard next != place else { return }
                Keyboard.putAway()
                goesOn = next.index > place.index
                model.sheet = .library(next)
            }
            ZStack {
                list(of: place).id(place).transition(isCalm ? .opacity : .asymmetric(insertion: .offset(x: goesOn ? 44 : -44).combined(with: .opacity), removal: .opacity.animation(.easeOut(duration: 0.1))))
            }
            .frame(maxHeight: .infinity)
        }
        .animation(isCalm ? .fade : Feel.page.animation, value: place)
    }

    @ViewBuilder private func list(of place: LibraryPlace) -> some View {
        switch place {
        case .reading: ReadingList()
        case .marks: MarksList()
        case .notes: NotesList()
        case .downloads: DownloadsList()
        case .history: HistoryList()
        }
    }
}

/// The chosen one says its name, the others are only their icons.
private struct LibraryTabs: View {
    let chosen: LibraryPlace
    let choose: (LibraryPlace) -> Void
    @Namespace private var row
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LibraryPlace.allCases, id: \.self) { place in
                let isChosen = place == chosen
                if place != LibraryPlace.allCases.first { Spacer(minLength: 0) }
                Button { choose(place) } label: {
                    HStack(spacing: 8) {
                        PenMark(place.icon, side: 22)
                        if isChosen { Text(place.name).font(.subheadline).fontWeight(.heavy).lineLimit(1).fixedSize().transition(.opacity) }
                    }
                    .foregroundStyle(isChosen ? Color.card : Color.ink)
                    .padding(.horizontal, isChosen ? 14 : 11)
                    .frame(height: 46)
                    .background { if isChosen { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.ink).matchedGeometryEffect(id: isCalm ? place.name : "chosen", in: row) } }
                    .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityLabel(place.name)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .sensoryFeedback(.selection, trigger: chosen)
    }
}

// MARK: - Reading List

private struct ReadingList: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let pages = model.browser.shelf.pages(of: model.sidebar.keptSpace.profile)
        SettingsList(scene: .read) {
            part("To read", pages.filter { $0.read == nil })
            part("Read", pages.filter { $0.read != nil })
        }
        .animation(isCalm ? .fade : Feel.quiet.animation, value: pages)
        .modifier(NothingYet(isEmpty: pages.isEmpty))
    }

    @ViewBuilder private func part(_ name: String, _ pages: [ShelfPage]) -> some View {
        if !pages.isEmpty {
            Section {
                ForEach(pages) { page in
                    Button { model.open(page) } label: {
                        HStack(spacing: 11) {
                            SiteMark(url: page.url, title: page.title)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(page.title).bold().lineLimit(2)
                                Text(page.host).font(.footnote).soft().lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if page.read == nil { NeedDot().transition(.opacity) }
                        }
                    }
                    .foregroundStyle(Color.ink)
                    .contextMenu {
                        Button(page.read == nil ? "Mark as Read" : "Mark as Unread", systemImage: page.read == nil ? "checkmark" : "circle") { model.browser.changeShelf { $0.setRead(page.read == nil, page.id) } }
                        Button("Copy Address", systemImage: "link") { model.copyAddress(page.url) }
                        Button("Delete", systemImage: "trash", role: .destructive) { remove([page.id]) }
                    }
                }
                .onDelete { places in remove(Set(places.map { pages[$0].id })) }
            } header: { Text(name).font(.small).soft().textCase(nil) }
        }
    }

    private func remove(_ ids: Set<UUID>) { model.removeFromShelf(ids, saying: "Page removed") }
}

private struct NothingYet: ViewModifier {
    let isEmpty: Bool
    func body(content: Content) -> some View { content.overlay { if isEmpty { Text("Nothing yet").soft().transition(.opacity) } }.animation(.fade, value: isEmpty) }
}

// MARK: - Highlights

private struct MarksList: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let pages = model.browser.shelf.markedPages(of: model.sidebar.keptSpace.profile)
        SettingsList(scene: .marks) {
            ForEach(pages) { page in
                Section {
                    ForEach(page.marks) { mark in
                        Button { model.open(mark) } label: { MarkRow(mark: mark) }
                            .foregroundStyle(Color.ink)
                            .contextMenu {
                                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = mark.text }
                                Button("Delete", systemImage: "trash", role: .destructive) { remove([mark.id]) }
                            }
                    }
                    .onDelete { places in remove(Set(places.map { page.marks[$0].id })) }
                } header: {
                    HStack(spacing: 9) {
                        SiteMark(url: page.url, title: page.title)
                        Text(page.title).font(.subheadline.bold()).foregroundStyle(Color.ink).lineLimit(1)
                    }
                    .textCase(nil)
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .animation(isCalm ? .fade : Feel.quiet.animation, value: pages)
        .modifier(NothingYet(isEmpty: pages.isEmpty))
    }

    private func remove(_ ids: Set<UUID>) { model.removeFromShelf(ids, saying: "Highlight removed") }
}

private struct MarkRow: View {
    let mark: ShelfMark

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(mark.text).font(.system(.body, design: .serif, weight: .medium)).lineSpacing(6).lineLimit(8).foregroundStyle(Color.inkLine).textRenderer(MarkedLines(color: .marker(mark.color)))
            if !mark.note.isEmpty { Text(mark.note).font(.subheadline.bold()) }
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The marker's color hugs every line.
private nonisolated struct MarkedLines: TextRenderer {
    let color: Color
    var displayPadding: EdgeInsets { EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.fill(Path(roundedRect: line.typographicBounds.rect.insetBy(dx: -5, dy: -2), cornerRadius: 4), with: .color(color)) }
        for line in layout { context.draw(line) }
    }
}

// MARK: - Notes

private struct NotesList: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm
    /// The next one has it from the start.
    @State private var next = UUID()
    @ScaledMetric(relativeTo: .body) private var side = 28.0

    var body: some View {
        let notes = model.browser.shelf.notes(of: model.sidebar.keptSpace.profile)
        SettingsList(scene: .notes) {
            NavigationLink(value: SettingsPlace.note(next)) {
                HStack(spacing: 11) {
                    PenMark(.plus, side: 17, weight: 2.6).foregroundStyle(Color.card).frame(width: side, height: side).background(Color.ink, in: .rect(cornerRadius: side * 0.32, style: .continuous))
                    Text("New Note").bold()
                }
            }
            .navigationLinkIndicatorVisibility(.hidden)
            ForEach(notes) { note in
                let lines = note.lines
                NavigationLink(value: SettingsPlace.note(note.id)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(lines.title).bold().lineLimit(1)
                        if !lines.rest.isEmpty { Text(lines.rest).font(.footnote).soft().lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                }
                .navigationLinkIndicatorVisibility(.hidden)
                .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { remove([note.id]) } }
            }
            .onDelete { places in remove(Set(places.map { notes[$0].id })) }
        }
        .foregroundStyle(Color.ink)
        .animation(isCalm ? .fade : Feel.quiet.animation, value: notes)
        .onAppear { if notes.contains(where: { $0.id == next }) { next = UUID() } }
    }

    private func remove(_ ids: Set<UUID>) { model.removeFromShelf(ids, saying: "Note deleted") }
}
