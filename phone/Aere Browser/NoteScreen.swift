//
//  NoteScreen.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) A note, in the Library. It is written down a moment after the last letter, and whenever the person leaves it. A new one is a note once there is
//  something in it.
//

import AereBrowserKit
import Foundation
import Observation
import SwiftUI
import UIKit

@Observable
final class NoteKeeper {
    @ObservationIgnored let paper = NoteWriting()
    /// It was started here just now.
    let isNew: Bool
    private(set) var kind = NoteDocument.Kind.body
    private(set) var isBold = false

    @ObservationIgnored private let id: UUID
    @ObservationIgnored private let profile: UUID
    @ObservationIgnored private weak var model: BrowserModel?
    /// As it was read or written last.
    @ObservationIgnored private var kept: NoteDocument?
    @ObservationIgnored private var isWaiting = false
    @ObservationIgnored private var keeping: Task<Void, Never>?

    init(_ id: UUID, model: BrowserModel) {
        let note = model.browser.shelf.notes.first { $0.id == id }
        (self.id, self.model) = (id, model)
        isNew = note == nil
        profile = note?.profile ?? model.sidebar.keptSpace.profile
        kept = note.flatMap { NoteDocument.decode($0.body) }
        paper.load(kept ?? NoteDocument(blocks: [.init(kind: .h1)]))
        // (One from a newer Aere, which nobody can read here, stays as it is.)
        paper.isEditable = isNew || kept != nil
        paper.isChanged = { [weak self] in self?.keepSoon() }
        paper.isMoved = { [weak self] in self?.look() }
        paper.opens = { [weak model] url in
            guard url.scheme?.lowercased() != "mailto" else { return UIApplication.shared.open(url) }
            model?.sheet = nil
            model?.open(url)
        }
        look()
    }

    private func look() {
        if kind != paper.kind { kind = paper.kind }
        if isBold != paper.isBold { isBold = paper.isBold }
    }

    private func keepSoon() {
        isWaiting = true
        model?.browser.unwritten[id] = { [weak self] in self?.keep() }
        keeping?.cancel()
        keeping = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.keep() }
        }
    }

    func keep() {
        keeping?.cancel()
        guard isWaiting, let model else { return }
        isWaiting = false
        model.browser.unwritten[id] = nil
        let document = paper.document
        kept = document
        guard !document.isEmpty || model.browser.shelf.notes.contains(where: { $0.id == id }) else { return }
        model.browser.changeShelf { [id, profile] in $0.write(document.encoded(), to: id, profile: profile) }
    }

    /// A new one that has nothing in it any more isn't one.
    func leave() {
        keep()
        if isNew, paper.document.isEmpty { model?.browser.changeShelf { [id] in $0.remove([id]) } }
    }

    /// Another device wrote it. What the person is writing here counts more, and is kept in a moment.
    func follow(_ body: Data?) {
        guard !isWaiting, let new = body.flatMap(NoteDocument.decode), new != kept else { return }
        kept = new
        paper.load(new, keepsPlace: true)
    }
}

struct NotePage: View {
    let id: UUID
    @Environment(BrowserModel.self) private var model
    @Environment(SettingsShow.self) private var show
    @State private var keeper: NoteKeeper?

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if let keeper {
                NoteField(paper: keeper.paper).ignoresSafeArea(.container, edges: .bottom)
                if keeper.paper.isEditable { NoteTools(keeper: keeper) }
            }
        }
        .onAppear {
            if keeper == nil { keeper = NoteKeeper(id, model: model) }
            show.play(.notes)
        }
        .onDisappear { keeper?.leave() }
        .onChange(of: model.browser.shelf.notes.first { $0.id == id }?.body) { _, body in keeper?.follow(body) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in keeper?.keep() }
        .task {
            // (Once the page has come in.)
            guard keeper?.isNew == true, (try? await Task.sleep(for: .milliseconds(420))) != nil else { return }
            keeper?.paper.becomeFirstResponder()
        }
    }
}

private struct NoteField: UIViewRepresentable {
    let paper: NoteWriting
    func makeUIView(context: Context) -> NoteWriting { paper }
    func updateUIView(_ view: NoteWriting, context: Context) {}
}

private struct NoteTools: View {
    let keeper: NoteKeeper

    var body: some View {
        HStack(spacing: 2) {
            tool(.tick, "Checklist", isOn: keeper.kind == .check) { $0.setKind(.check) }
            tool(.bullet, "Bullets", isOn: keeper.kind == .bullet) { $0.setKind(.bullet) }
            tool(.head, "Heading", isOn: keeper.kind.isHeading) { $0.setKind($0.kind.isHeading ? $0.kind : .h2) }
            tool(.bold, "Bold", isOn: keeper.isBold) { $0.toggleBold() }
        }
        .padding(4)
        .onInk(corner: 17, shadow: 4)
        .padding(.bottom, 14)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func tool(_ icon: PenIcon, _ name: String, isOn: Bool, _ action: @escaping (NoteWriting) -> Void) -> some View {
        Button {
            action(keeper.paper)
            if !keeper.paper.isFirstResponder { keeper.paper.becomeFirstResponder() }
        } label: {
            PenMark(icon).foregroundStyle(isOn ? Color.card : Color.ink).frame(width: 52, height: 44).background(Color.ink.opacity(isOn ? 1 : 0), in: .rect(cornerRadius: 13, style: .continuous)).contentShape(.rect)
        }
        .buttonStyle(.press)
        .motion(value: isOn)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
