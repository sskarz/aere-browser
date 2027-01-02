//
//  NotesScreen.swift
//  Aere Agents
//
//  What the agents on one Mac remember across chats (docs/features/earlier-chat-and-memory.md, "Aere Agents on iPhone"): read, written, deleted
//  and put back from here. The notes are that Mac's, nothing is saved anywhere.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import Observation
import SwiftUI
import UIKit

/// The note that was deleted last, to have it back.
@Observable
final class DeletedNote {
    private struct Place { let link: PhoneLink, file: String, owner: UUID, deleting: Task<String?, Never> }
    private var last: Place?
    var problem: String?
    @ObservationIgnored private var timer: Task<Void, Never>?

    /// Of that Mac's.
    func isOffered(on link: PhoneLink) -> Bool { last?.link === link }

    func delete(_ file: String, of owner: UUID, on link: PhoneLink) {
        let deleting = Task { await link.deleteNote(file, owner: owner) }
        last = Place(link: link, file: file, owner: owner, deleting: deleting)
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.last = nil }
        }
        UIAccessibility.post(notification: .announcement, argument: "Deleted")
        Task {
            guard let problem = await deleting.value else { return }
            // It is still there.
            if last?.deleting == deleting { last = nil }
            self.problem = problem
        }
    }

    func undo() {
        guard let place = last else { return }
        last = nil
        // Not before it is gone.
        Task { if await place.deleting.value == nil { problem = await place.link.putNoteBack(place.file, owner: place.owner) } }
    }
}

/// On a Mac's page.
struct NotesRow: View {
    let link: PhoneLink

    var body: some View {
        if link.keepsNotes {
            NavigationLink(value: SettingsPage.notes(mac: link.id)) {
                HStack(spacing: 11) {
                    Text("Notes").bold().frame(maxWidth: .infinity, alignment: .leading)
                    if hasProblem { NeedDot() }
                    if let count = link.shownNotes?.count, count > 0 { Text(verbatim: "\(count)").soft().monospacedDigit().contentTransition(.numericText()).transition(.opacity) }
                    PenMark(.next, side: 13, weight: 2.8).soft()
                }
                .frame(minHeight: 50)
                .contentShape(.rect)
                .animation(.fade, value: link.shownNotes?.count)
            }
            .buttonStyle(.pressRow)
            .accessibilityValue(!hasProblem ? "" : "One wasn\u{2019}t saved")
            .task { await link.followNotes() }
        }
    }

    private var hasProblem: Bool { link.unsavedNotes(of: nil).contains { $0.problem != nil } }
}

/// What one project's chats remember, over its settings.
struct MemorySheet: View {
    let link: PhoneLink
    let project: UUID
    @State private var pages: [SettingsPage] = []
    @State private var deleted = DeletedNote()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $pages) {
            NotesScreen(link: link, deleted: deleted, pages: $pages, project: project)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
                .navigationDestination(for: SettingsPage.self) { page in
                    if case .note(_, let draft, let by, let mode) = page { NoteScreen(link: link, deleted: deleted, draft: draft, by: by, project: project, mode: mode) }
                }
        }
    }
}

/// A new note that is being written when the app goes: iOS may end it.
private struct KeptNote: Codable {
    var mac: UUID
    var draft: PhoneNoteDraft
    private static let key = "newNote"

    static func keep(_ draft: PhoneNoteDraft, on mac: UUID) { UserDefaults.standard.set(try? JSONEncoder().encode(KeptNote(mac: mac, draft: draft)), forKey: key) }
    static func forget() { UserDefaults.standard.removeObject(forKey: key) }
    static func draft(for owner: UUID, on mac: UUID) -> PhoneNoteDraft? {
        guard let data = UserDefaults.standard.data(forKey: key), let kept = try? JSONDecoder().decode(KeptNote.self, from: data), kept.mac == mac, kept.draft.owner == owner else { return nil }
        return kept.draft
    }
}

struct NotesScreen: View {
    let link: PhoneLink
    let deleted: DeletedNote
    @Binding var pages: [SettingsPage]
    /// Whose memory it is. Nil: of the chats outside projects.
    var project: UUID?
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let notes = link.shownNotes, isOn = project != nil || notes?.isOn ?? true, groups = notes.map { self.groups(of: $0) }, unsaved = link.unsavedNotes(of: project)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let trouble = link.troubleText { TroubleView(link: link, text: trouble).padding(.bottom, 14) }
                if let groups {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(unsaved) { self.unsaved($0) }
                        let shown = shown(of: groups, without: unsaved)
                        ForEach(shown) { group in
                            if let name = group.name, groups.count > 1 { Text(verbatim: name).font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.top, 18).padding(.bottom, 4).accessibilityAddTraits(.isHeader) }
                            ForEach(group.notes) { row($0, of: group.id) }
                        }
                        if shown.isEmpty, unsaved.isEmpty { Text("Nothing yet").soft().frame(maxWidth: .infinity, minHeight: 120).transition(.opacity) }
                    }
                    .opacity(isOn ? 1 : 0.5)
                    .animation(.fade, value: isOn)
                    .animation(Feel.quiet.moving(isCalm) ?? .fade, value: groups)
                    .animation(.fade, value: unsaved)
                } else if link.troubleText == nil { LoopMark(side: 30).frame(maxWidth: .infinity, minHeight: 160).accessibilityLabel("Loading") }
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .padding(18)
            .padding(.bottom, 60)
        }
        .overlay(alignment: .bottom) { undo }
        .onPaper()
        .navigationTitle(project == nil ? "Notes" : "Memory")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { if let groups, let first = groups.first { new(in: groups, first) } } }
        .task { await link.followNotes() }
        .tells(Bindable(deleted).problem)
    }

    private func groups(of notes: RemoteNotes) -> [RemoteNotes.Group] { project.map { id in notes.projects?.filter { $0.id == id } ?? [] } ?? notes.groups }

    /// Without those that are on top, changed here.
    private func shown(of groups: [RemoteNotes.Group], without unsaved: [PhoneNoteDraft]) -> [RemoteNotes.Group] {
        groups.map { group in
            var group = group
            group.notes.removeAll { note in unsaved.contains { $0.owner == group.id && $0.file == note.file } }
            return group
        }.filter { !$0.notes.isEmpty }
    }

    /// With several profiles there: in which.
    @ViewBuilder private func new(in groups: [RemoteNotes.Group], _ first: RemoteNotes.Group) -> some View {
        let mark = PenMark(.plus, side: 20).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.rect)
        if groups.count > 1 {
            Menu { ForEach(groups) { group in Button(group.name ?? "") { begin(in: group.id) } } } label: { mark }.accessibilityLabel("New Note")
        } else { Button { begin(in: first.id) } label: { mark }.accessibilityLabel("New Note") }
    }

    private func begin(in owner: UUID) {
        let kept = KeptNote.draft(for: owner, on: link.id) ?? PhoneNoteDraft(owner: owner)
        open(kept, mode: .editing)
    }
    private func open(_ draft: PhoneNoteDraft, by: String? = nil, mode: NoteScreen.Mode = .reading) {
        pages.append(.note(mac: link.id, draft, by: by, mode: mode))
    }

    private func row(_ note: RemoteNote, of owner: UUID) -> some View {
        let draft = PhoneNoteDraft(owner: owner, file: note.file, name: note.name)
        let view = { open(draft, by: note.by, mode: .reading) }
        let edit = { open(draft, by: note.by, mode: .editing) }
        return line(note.name, below: PhoneText.plainPreview(note.line), action: view) {
            if let changed = note.changed { TimelineView(.everyMinute) { _ in Text(PhoneText.ago(changed)).font(.small).soft() } }
        }
        .padding(.horizontal, Self.margin)
        .contextMenu {
            Button("Edit", systemImage: "pencil", action: edit)
            Button("Delete", systemImage: "trash", role: .destructive) { deleted.delete(note.file, of: owner, on: link) }
        }
        .padding(.horizontal, -Self.margin)
    }

    /// Beside the words of a row that is held and lifts out.
    private static let margin: CGFloat = 12

    /// One that was written here and is on its way, or didn't get there.
    private func unsaved(_ draft: PhoneNoteDraft) -> some View {
        let isOnItsWay = draft.problem == nil
        let preview = PhoneText.plainPreview(draft.text)
        return line(draft.name.isEmpty ? preview : draft.name, below: draft.problem ?? preview, isProblem: !isOnItsWay) { open(draft, mode: .reading) } end: {
            if isOnItsWay { LoopMark(side: 15).accessibilityLabel("Saving") } else { NeedDot() }
        }
        // Nobody knows yet what it is called there: written on now, it could end up there twice.
        .allowsHitTesting(!isOnItsWay)
        .padding(.horizontal, Self.margin)
        .contextMenu { if !isOnItsWay { Button("Remove", systemImage: "trash", role: .destructive) { link.dropUnsavedNote(draft.id) } } }
        .padding(.horizontal, -Self.margin)
    }

    private func line(_ name: String, below: String, isProblem: Bool = false, action: @escaping () -> Void, @ViewBuilder end: () -> some View) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                // With large letters the time would leave no room for the name.
                let isLarge = textSize.isAccessibilitySize, row = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
                row {
                    Text(verbatim: name).bold().lineLimit(isLarge ? 3 : 1).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    end()
                }
                if !below.isEmpty { Text(verbatim: below).font(.subheadline).foregroundStyle(isProblem ? Color.signal : .inkSoft).lineLimit(isProblem ? 3 : textSize.isAccessibilitySize ? 2 : 1).multilineTextAlignment(.leading) }
            }
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Color.line).frame(height: 1.5) }
            .background(Color.paper)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .transition(.opacity)
    }

    private var undo: some View {
        ZStack {
            if deleted.isOffered(on: link) {
                HStack(spacing: 11) {
                    PenMark(.bin, side: 19)
                    Text("Deleted").font(.subheadline.bold())
                    Button("Undo") { deleted.undo() }.font(.subheadline.bold()).foregroundStyle(Color.signal).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .padding(.leading, 16)
                .padding(.trailing, 10)
                .padding(.vertical, 3)
                .onInk(corner: 16)
                .padding(.bottom, 14)
                .transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 26)))
            }
        }
        .animation(isCalm ? .fade : Feel.panel.animation, value: deleted.isOffered(on: link))
    }
}

/// One note. Renders Markdown when reading, edits raw Markdown when editing; changes save on Done and on the way out.
struct NoteScreen: View {
    enum Mode: Hashable { case reading, editing }

    let link: PhoneLink
    let deleted: DeletedNote
    let by: String?
    /// Set for project memory notes so inline thread/artifact references resolve cleanly.
    let project: UUID?
    private let start: PhoneNoteDraft
    @State private var draft: PhoneNoteDraft
    @State private var mode: Mode
    /// As that Mac has it. Nil: its text isn't here yet.
    @State private var there: PhoneNoteDraft?
    @State private var problem: PhoneNoteText?
    /// Counts the times somebody asked for it again.
    @State private var tries = 0
    /// Deleted from here: nothing of it is saved.
    @State private var isDone = false
    @State private var why: String?
    /// (In conflict) What was written here, while the Mac's is shown.
    @State private var mine: PhoneNoteDraft?
    /// (In conflict) The Mac's text, once it was shown.
    @State private var theirs: String?
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var height
    private enum Field { case name, text }

    init(link: PhoneLink, deleted: DeletedNote, draft: PhoneNoteDraft, by: String?, project: UUID? = nil, mode: Mode = .reading) {
        (self.link, self.deleted, self.by, self.project, start) = (link, deleted, by, project, draft)
        _draft = State(initialValue: draft)
        _mode = State(initialValue: (draft.file == nil && draft.isEmpty) ? .editing : mode)
        _there = State(initialValue: Self.hasText(draft) ? draft : nil)
        _why = State(initialValue: draft.problem)
    }

    /// A new one, or one that was written here.
    private static func hasText(_ draft: PhoneNoteDraft) -> Bool { draft.file == nil || draft.problem != nil }

    var body: some View {
        Group {
            if mode == .reading {
                readingBody
            } else {
                editingBody
            }
        }
        .animation(.fade, value: mode)
        .animation(.fade, value: there == nil)
        .animation(.fade, value: problem)
        // On its side, above a keyboard, the largest letters would leave no line of it to see.
        .dynamicTypeSize(...(height == .compact && mode == .editing ? DynamicTypeSize.xxxLarge : .accessibility5))
        .onPaper()
        .navigationTitle("Note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if mode == .editing {
                    Button { finishEditing() } label: { PenMark(.check, side: 20, weight: 2.6).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.rect) }.accessibilityLabel("Done")
                } else if there != nil, mine == nil {
                    Button { beginEditing() } label: { PenMark(.write, side: 20).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.rect) }.accessibilityLabel("Edit")
                }
                if draft.file != nil, problem != .gone, !start.isInConflict { Button { delete() } label: { PenMark(.bin, side: 20).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.rect) }.accessibilityLabel("Delete") }
            }
        }
        // Read again once somebody asks for it, or that Mac is back.
        .task(id: "\(tries) \(link.isOn)") { if there == nil, problem != .gone { await read() } }
        // Once the page is there: the keyboard would come up in the middle of its way.
        .task {
            guard mode == .editing, there != nil else { return }
            try? await Task.sleep(for: .milliseconds(450))
            if focus == nil, mode == .editing, !Task.isCancelled { focus = start.file == nil && draft.name.isEmpty ? .name : .text }
        }
        // Back, or the whole sheet is put away.
        .onDisappear { save() }
        .onChange(of: phase) { if phase == .background { keep() } }
    }

    @ViewBuilder private var headerBanners: some View {
        if let why { Text(verbatim: why).font(.subheadline).foregroundStyle(Color.signal) }
        if start.isInConflict {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { choice }
                VStack(alignment: .leading, spacing: 10) { choice }
            }
            .padding(.vertical, 4)
        }
    }

    private var readingBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerBanners
                if !draft.name.isEmpty {
                    Text(verbatim: draft.name)
                        .font(.headline2)
                        .fontDesign(.serif)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                }
                if there != nil {
                    let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        Text("What agents should know")
                            .soft()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                            .contentShape(.rect)
                            .onTapGesture { if mine == nil { beginEditing() } }
                    } else if let project {
                        BlocksView(text: draft.text).modifier(KnowsRefs(link: link, project: project))
                    } else {
                        BlocksView(text: draft.text)
                    }
                } else {
                    loadingOrProblem
                }
                if let by {
                    Text(verbatim: by)
                        .font(.small)
                        .soft()
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }

    private var editingBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerBanners
            TextField("Name", text: $draft.name, prompt: Text("Name").foregroundStyle(Color.inkSoft)).font(.headline2).fontDesign(.serif).focused($focus, equals: .name).submitLabel(.next).onSubmit { focus = .text }
                .frame(minHeight: 44)
                .disabled(there == nil || mine != nil)
            ZStack(alignment: .topLeading) {
                if there != nil {
                    // (iOS's own stands 5 points in.)
                    TextEditor(text: $draft.text).scrollContentBackground(.hidden).focused($focus, equals: .text).padding(.horizontal, -5).disabled(mine != nil).accessibilityLabel("Note")
                    if draft.text.isEmpty { Text("What agents should know").soft().padding(.top, 8).allowsHitTesting(false).accessibilityHidden(true) }
                } else {
                    loadingOrProblem
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let by, focus == nil { Text(verbatim: by).font(.small).soft().transition(.opacity) }
        }
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var loadingOrProblem: some View {
        if let problem {
            VStack(alignment: .leading, spacing: 10) {
                Text(problem == .gone ? "It was deleted on \(link.name)." : "\(link.name) isn\u{2019}t answering").soft()
                if problem != .gone { Button("Try Again") { tries += 1 }.buttonStyle(.inkSmall) }
            }
            .padding(.top, 8)
            .transition(.inTurn)
        } else {
            LoopMark(side: 26).frame(maxWidth: .infinity, minHeight: 120).accessibilityLabel("Loading").transition(.inTurn)
        }
    }

    private func beginEditing() {
        guard there != nil, mine == nil else { return }
        mode = .editing
        focus = draft.name.isEmpty ? .name : .text
    }

    private func finishEditing() {
        Keyboard.putAway()
        focus = nil
        if !start.isInConflict, draft.file != nil, let there, draft != there {
            link.save(draft)
            self.there = draft
        }
        mode = .reading
    }

    private func read() async {
        guard let file = start.file else { return }
        problem = nil
        switch await link.text(of: file, owner: start.owner) {
        case .text(let text):
            guard there == nil else { return }
            (draft.text, draft.was) = (text, text)
            there = draft
            if mode == .editing, focus == nil { focus = .text }
        case let other: if !Task.isCancelled { problem = other }
        }
    }

    /// Which of the two stays. The one that is shown.
    @ViewBuilder private var choice: some View {
        Button("Keep This") { keepShown() }.buttonStyle(.inkSmall)
        Button(mine == nil ? "Show Other" : "Show Mine") { Task { await showOther() } }.font(.subheadline.bold()).foregroundStyle(Color.ink).frame(minHeight: 44).contentShape(.rect)
    }

    private func keepShown() {
        isDone = true
        Keyboard.putAway()
        if mine != nil { link.dropUnsavedNote(draft.id) } else {
            draft.was = theirs
            link.save(draft)
        }
        dismiss()
    }

    private func showOther() async {
        guard let file = draft.file else { return }
        Keyboard.putAway()
        mode = .reading
        if let mine {
            (draft, self.mine) = (mine, nil)
            return
        }
        let answer = await link.text(of: file, owner: draft.owner)
        guard mine == nil, !isDone else { return }
        switch answer {
        case .text(let text):
            mine = draft
            theirs = text
            draft.text = text
            if let notes = link.shownNotes, let there = (notes.groups + (notes.projects ?? [])).first(where: { $0.id == draft.owner })?.notes.first(where: { $0.file == file }) { draft.name = there.name }
            why = start.problem
        case .gone: (theirs, why) = (nil, "It was deleted on \(link.name).")
        case .noAnswer: why = "\(link.name) isn\u{2019}t answering"
        }
    }

    private func save() {
        if start.isInConflict {
            if !isDone { link.hold(mine ?? draft) }
            return
        }
        // One that didn't get there is tried again by looking at it.
        if draft.file == nil { KeptNote.forget() }
        guard !isDone, let there, draft != there || start.problem != nil || start.file == nil else { return }
        link.save(draft)
    }

    /// iOS may end the app now. A new one isn't saved yet: the person may still be at it, and it would be there twice.
    private func keep() {
        if start.isInConflict { return save() }
        guard !isDone, let there, draft != there else { return }
        if draft.file == nil { KeptNote.keep(draft, on: link.id) } else {
            link.save(draft)
            self.there = draft
        }
    }

    private func delete() {
        guard let file = draft.file else { return }
        isDone = true
        Keyboard.putAway()
        link.dropUnsavedNote(draft.id)
        deleted.delete(file, of: draft.owner, on: link)
        dismiss()
    }
}
