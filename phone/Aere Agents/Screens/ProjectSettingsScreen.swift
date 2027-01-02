//
//  ProjectSettingsScreen.swift
//  Aere Agents
//
//  How a project is set up, as its Context tab has it on the Mac: its icon, the words its new chats start with, the models it uses, its folders,
//  its plugins and skills (`ProjectKitScreen`), its memory, and what its threads do without asking.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ProjectSettingsScreen: View {
    let link: PhoneLink
    let project: UUID
    @State private var settings: RemoteProjectSettings?
    /// That Mac was asked and said nothing.
    @State private var isSilent = false
    /// The model card whose picker sheet is open (`a16` Option A).
    @State private var openedModel: ProjectModelCards.Card?
    /// The effort sheet currently open for a role option (when > 4 choices or accessibility dynamic type).
    @State private var openedEffort: EffortAsk?
    /// True once the user taps "Customize" on the collapsed 1-row Models state (`a16` Option A).
    @State private var customizesModels = false
    @State private var picksIcon = false

    private struct EffortAsk: Identifiable {
        let optionID: String
        let model: String
        let title: String
        let choices: [AgentModelEffort]
        let selected: String?
        var id: String { "\(optionID).\(model)" }
    }
    /// How many changes are on their way: what that Mac says meanwhile is from before them.
    @State private var going = 0
    /// In-flight model changes keyed by slot ID (`"<role>.<agent>"`) to suppress stale effort bars while saving.
    @State private var pendingModelRequests: [String: Int] = [:]
    /// Monotonic counter for independent `look()` reads so they cannot overwrite active writes.
    @State private var lookGeneration = 0
    /// Monotonic counter incremented on every model/effort/reset write so recovery fetches never apply stale snapshots.
    @State private var writeGeneration = 0
    /// Monotonic counter uniquely identifying each model write.
    @State private var modelWriteID = 0
    @State private var asksForNewChat = false
    /// The folder whose × was pressed.
    @State private var removes: RemoteProjectSettings.Folder?
    private enum InstructionsMode { case reading, editing }
    @State private var instructionsMode: InstructionsMode = .reading
    @FocusState private var isWriting: Bool
    private let app = AppModel.shared
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private var isSaving: Bool { app.savesInstructions.contains(project) }
    /// It is connected and has said what there is.
    private var isThere: Bool { link.isOn && link.mayChange(project: project) }

    var body: some View {
        if let found = link.project(project) {
            ListPage(title: "Settings") {
                VStack(alignment: .leading, spacing: 0) {
                    MacTrouble(link: link, isInUse: true)
                    if link.setsUpProjects { icon(found).disabled(!isThere) }
                    if let settings {
                        all(of: settings, found)
                    } else if isSilent, isThere {
                        Button("Try Again") { Task { await look() } }.buttonStyle(.inkSmall).frame(maxWidth: .infinity, minHeight: 92).transition(.opacity)
                    } else if link.isOn || link.trouble == nil {
                        LoopMark(side: 24).frame(maxWidth: .infinity, minHeight: 92).accessibilityLabel("Loading").transition(.opacity)
                    }
                }
                .padding(.horizontal, 6)
                .animation(.fade, value: settings == nil)
                .animation(.fade, value: isSilent)
                .animation(Feel.quiet.moving(isCalm) ?? .fade, value: picksIcon)
                .motion(value: "\(settings?.folders?.map(\.path) ?? []) \(settings?.parts?.map(\.id) ?? []) \(settings?.allowed?.map(\.id) ?? [])")
                .animation(Feel.quiet.moving(isCalm) ?? .fade, value: customizesModels)
            }
            // Again when that Mac is back, when an agent there has said its models, when one was picked there, and when the instructions were saved.
            .task(id: "\(isThere) \(isSaving) \(link.agents?.count { link.options(for: $0.kind) != nil } ?? 0) \(found.threadModels?.sorted { $0.key < $1.key }.description ?? "") \(found.threadAgent ?? "")") { if isThere { await look() } }
            // Changed on that Mac, or from another phone, while this is open.
            .onChange(of: link.setups[project]) {
                if going == 0, pendingModelRequests.isEmpty, let new = link.setups[project] { take(new) }
            }
            .onAppear { link.beginSettings(of: project) }
            .onDisappear { link.endSettings(of: project) }
            .sheet(item: $openedModel) { card in
                let defaultChoice = card.option.choices.first { $0.value.isEmpty }
                let nonDefaultChoices = card.option.choices.filter { !$0.value.isEmpty }
                let sheetOption = RemoteOption(id: card.option.id, name: card.option.name, kind: card.option.kind,
                                               value: card.option.value, choices: nonDefaultChoices)
                GroupedModelPickerSheet(
                    title: card.role == "coordinator" ? "Coordinator \u{00B7} \(card.agentName)" : "\(card.agentName) threads",
                    agentKind: card.agentKind,
                    option: sheetOption,
                    selected: card.option.value.isEmpty ? nil : card.option.value,
                    allowsAutomatic: defaultChoice != nil,
                    automaticTitle: defaultChoice?.name ?? "Automatic"
                ) { chosen in
                    pick(chosen ?? "", for: card.option)
                }
                .fontDesign(.rounded)
                .tint(.ink)
            }
            .sheet(item: $openedEffort) { ask in
                EffortPickerSheet(title: ask.title, choices: ask.choices, selected: ask.selected) { chosen in
                    pickEffort(chosen ?? "", for: ask.optionID, model: ask.model)
                }
                .fontDesign(.rounded)
                .tint(.ink)
            }
            .coversPages(removes != nil || asksForNewChat)
            .background {
                Color.clear.alert("Remove \u{201C}\(app.short(removes?.name ?? ""))\u{201D} from this project?", isPresented: Binding { removes != nil } set: { if !$0 { removes = nil } }, presenting: removes) { folder in
                    Button("Remove") { change { $0.folders?.removeAll { $0.path == folder.path } } _: { await link.change(folder: folder.path, of: project, .remove) } }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in Text("The folder itself stays.") }
                    .inkQuestion()
            }
            .background {
                Color.clear.alert("Start a new coordinator chat?", isPresented: $asksForNewChat, presenting: found.coordinator?.id) { chat in
                    Button("Start New Chat") { change(.newCoordinator(chat: chat)) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in Text("The old one is deleted. The threads stay.") }
                    .inkQuestion()
            }
        } else {
            GoneView(text: link.goneText(of: project))
        }
    }

    @ViewBuilder private func all(of settings: RemoteProjectSettings, _ found: RemoteProject) -> some View {
        instructions(settings).disabled(!isThere || isSaving).transition(.opacity)
        if !settings.models.isEmpty {
            modelsSection(of: settings, found).padding(.top, 26).transition(.opacity)
        }
        if let all = settings.folders { folders(all).disabled(!isThere).transition(.opacity) }
        VStack(alignment: .leading, spacing: 0) {
            ProjectKitRow(link: link, project: project, settings: settings).transition(.opacity)
            if link.setsUpProjects, link.keepsNotes { MemoryRow(link: link, project: project) }
        }
        .padding(.top, 20)
        if settings.agentsMay != nil { AgentsMay(link: link, project: project, settings: settings) { change($0, $1) }.disabled(!isThere).padding(.top, 26).transition(.opacity) }
        if let allowed = settings.allowed, !allowed.isEmpty {
            heading("Allowed without asking").padding(.top, 26)
            ForEach(allowed) { allow($0) }.disabled(!isThere).transition(.opacity)
        }
        if link.setsUpProjects, found.coordinator != nil {
            Button("Start a New Coordinator Chat") { asksForNewChat = true }.buttonStyle(.inkSmall).disabled(!isThere).padding(.top, 34).transition(.opacity)
        }
    }

    private func heading(_ words: String) -> some View {
        Text(words).font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }

    private func look() async {
        isSilent = false
        lookGeneration += 1
        let myLook = lookGeneration
        guard let new = await link.settings(of: project) else {
            if myLook == lookGeneration, going == 0 { isSilent = settings == nil && !Task.isCancelled }
            return
        }
        guard !Task.isCancelled, myLook == lookGeneration, going == 0, pendingModelRequests.isEmpty else { return }
        take(new)
    }

    private func take(_ new: RemoteProjectSettings) {
        settings = new
        // What is being written stays.
        if let mine = app.instructing[project], mine.text == mine.before || mine.text == new.instructions { app.instructing[project] = nil }
    }

    private func change(_ what: PhoneLink.ProjectChange) {
        Task { if let problem = await link.change(project: project, what) { app.editProblem = problem } }
    }

    /// Here at once. What that Mac made of it comes after the last one.
    private func change(_ now: (inout RemoteProjectSettings) -> Void, _ send: @escaping () async -> String?) {
        if var new = settings {
            now(&new)
            settings = new
        }
        lookGeneration += 1
        writeGeneration += 1
        going += 1
        Task {
            let problem = await send()
            if let problem { app.editProblem = problem }
            await settleWrite()
        }
    }

    // MARK: Its icon

    @ViewBuilder private func icon(_ found: RemoteProject) -> some View {
        let picked = ProjectMark(stored: found.icon).picked
        Button {
            Keyboard.putAway()
            picksIcon.toggle()
        } label: {
            HStack(spacing: 13) {
                ProjectMark(stored: found.icon, side: 46)
                Text(verbatim: found.name).font(.headline).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                PenMark(.down, side: 12, weight: 3).rotationEffect(.degrees(picksIcon ? 180 : 0)).opacity(0.7)
            }
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityLabel("Icon")
        .accessibilityValue(picked.map { "\($0.shape), \($0.color)" } ?? "A picture")
        .accessibilityHint(picksIcon ? "Hides the icons" : "Shows the icons")
        if picksIcon {
            let shape = picked?.shape ?? ProjectMark.shapes[0], color = picked?.color ?? ProjectMark.colors[0]
            VStack(alignment: .leading, spacing: 8) {
                choices(ProjectMark.colors, picked: picked?.color) { ("stamp:\(shape):\($0)", $0) }
                Rectangle().fill(Color.line).frame(height: 1.5)
                choices(ProjectMark.shapes, picked: picked?.shape) { ("stamp:\($0):\(color)", $0) }
            }
            .padding(.top, 6)
            .transition(.opacity)
        }
        Color.clear.frame(height: 18)
    }

    private func choices(_ all: [String], picked: String?, _ what: @escaping (String) -> (stored: String, name: String)) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 4)], alignment: .leading, spacing: 4) {
            ForEach(all, id: \.self) { one in
                let (stored, name) = what(one), isPicked = one == picked
                Button { if !isPicked { change(.icon(stored)) } } label: {
                    ProjectMark(stored: stored, side: 36).padding(4)
                        .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.ink, lineWidth: 2.4).opacity(isPicked ? 1 : 0) }
                        .frame(width: 48, height: 48)
                        .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityLabel(name)
                .accessibilityAddTraits(isPicked ? .isSelected : [])
            }
        }
        .animation(.fade, value: picked)
    }

    // MARK: Its folders

    @ViewBuilder private func folders(_ all: [RemoteProjectSettings.Folder]) -> some View {
        heading("Folders").padding(.top, 26)
        ForEach(all) { folder in
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    PenMark(.folder, side: 21)
                    words(folder.name, folder.isMissing == true ? "Can\u{2019}t find this folder" : folder.line, isProblem: folder.isMissing == true)
                    cross("Remove \(folder.name)") { removes = folder }
                }
                if let isOwn = folder.ownCopy {
                    Toggle(isOn: Binding { isOwn } set: { on in
                        change { settings in if let index = settings.folders?.firstIndex(where: { $0.path == folder.path }) { settings.folders?[index].ownCopy = on } } _: { await link.change(folder: folder.path, of: project, .ownCopy(on)) }
                    }) { Text("Own copy per thread").font(.subheadline).soft() }
                        .padding(.leading, 33)
                        .padding(.bottom, 6)
                }
            }
            .transition(.opacity)
        }
        if link.takesPicks { Button("Add Folder") { app.sheet = .folder(mac: link.id, project: project) }.buttonStyle(.inkSmall).padding(.top, all.isEmpty ? 0 : 8) }
    }

    // MARK: What is allowed

    private func allow(_ rule: RemoteProjectSettings.Allowed) -> some View {
        HStack(spacing: 12) {
            words(rule.name, "")
            cross("Ask again for \(rule.name)") { change { $0.allowed?.removeAll { $0.id == rule.id } } _: { await link.disallow(rule.id, in: project) } }
        }
        .transition(.opacity)
    }

    private func words(_ name: String, _ line: String, isProblem: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: name).bold().lineLimit(2)
            if !line.isEmpty { Text(verbatim: line).font(.subheadline).foregroundStyle(isProblem ? Color.signal : .inkSoft).lineLimit(2) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func cross(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { PenMark(.close, side: 16, weight: 2.6).soft().frame(width: 44, height: 44).contentShape(.rect) }.buttonStyle(.press).accessibilityLabel(name)
    }

    // MARK: Instructions

    @ViewBuilder private func instructions(_ settings: RemoteProjectSettings) -> some View {
        let mine = app.instructing[project] ?? .init(text: settings.instructions, before: settings.instructions)
        let isChanged = mine.text != mine.before, over = mine.text.count - settings.most
        let hasText = !mine.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let showsEditor = instructionsMode == .editing || isChanged || !hasText
        HStack(spacing: 8) {
            heading("Instructions")
            Spacer(minLength: 0)
            if !showsEditor {
                Button("Edit") {
                    instructionsMode = .editing
                    isWriting = true
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.ink)
                .buttonStyle(.press)
                .padding(.bottom, 8)
            }
        }
        if showsEditor {
            WritingBox(hint: "What every new chat should know", text: Binding { mine.text } set: { app.instructing[project] = .init(text: $0, before: mine.before) },
                       lines: height == .compact ? 2...3 : 4...9, isWriting: $isWriting)
            if isChanged || hasText {
                HStack(spacing: 14) {
                    if over > 0 { Text("\(over) too many").font(.small).foregroundStyle(Color.signal).monospacedDigit().contentTransition(.numericText()) }
                    Spacer(minLength: 0)
                    if isChanged {
                        Button("Undo") {
                            Keyboard.putAway()
                            app.instructing[project] = nil
                            instructionsMode = .reading
                        }
                        .buttonStyle(.word)
                        ZStack {
                            Button("Save") {
                                app.saveInstructions(mine, of: project, on: link)
                                instructionsMode = .reading
                            }
                            .buttonStyle(.inkSmallPrimary).disabled(over > 0).opacity(isSaving ? 0 : 1)
                            if isSaving { LoopMark(side: 21).accessibilityLabel("Saving").transition(.opacity) }
                        }
                    } else {
                        Button("Done") {
                            Keyboard.putAway()
                            instructionsMode = .reading
                        }
                        .buttonStyle(.word)
                    }
                }
                .animation(.fade, value: isSaving)
                .padding(.top, 12)
                .transition(.opacity)
            }
        } else {
            BlocksView(text: mine.text)
                .font(.subheadline)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperCard()
                .transition(.opacity)
        }
    }

    // MARK: Models (`a16` Option A)

    @ViewBuilder private func modelsSection(of settings: RemoteProjectSettings, _ found: RemoteProject) -> some View {
        let cards = ProjectModelCards.from(settings: settings, agents: link.agents ?? [],
                                           threadAgent: found.threadAgent,
                                           pendingModelOptions: Set(pendingModelRequests.keys))
        ProjectModelsSection(
            cards: cards,
            isExpanded: customizesModels,
            isDisabled: !isThere,
            onCustomize: { customizesModels = true },
            onReset: { resetModels(of: settings) },
            onPickModel: { card in openedModel = card },
            onPickEffort: { effort, chosen in
                pickEffort(chosen ?? "", for: effort.optionID, model: effort.model)
            },
            onOpenEffortSheet: { card, effort in
                let label = card.role == "coordinator" ? "Coordinator" : card.agentName
                openedEffort = EffortAsk(optionID: effort.optionID, model: effort.model,
                                         title: "\(label) \(effort.title)",
                                         choices: effort.choices, selected: effort.selected)
            }
        )
    }

    private func settleWrite(resetProblem: String? = nil, isReset: Bool = false) async {
        // Only the last active write owns reconciliation; while it fetches, `going` stays >= 1 so any overlapping
        // write bumps `writeGeneration`, decrements `going`, and lets this loop re-fetch a snapshot taken after it.
        guard going == 1 else {
            going -= 1
            if isReset, resetProblem != nil { customizesModels = true }
            return
        }
        while true {
            let startedAt = writeGeneration
            let now = await link.settings(of: project)
            if startedAt != writeGeneration {
                // If the newer write already finished its RPC while we fetched, loop once to re-fetch after it.
                // If it is still in flight, hand reconciliation ownership to it without spinning.
                if going == 1, pendingModelRequests.isEmpty { continue }
                going -= 1
                if isReset, resetProblem != nil { customizesModels = true }
                return
            }
            going -= 1
            if going == 0, pendingModelRequests.isEmpty {
                let reconciled = now ?? link.setups[project]
                if let reconciled { take(reconciled) }
                if isReset {
                    let stillCustom = reconciled.map { ProjectModelCards.from(settings: $0, agents: link.agents ?? []).isCustomized } ?? false
                    customizesModels = resetProblem != nil || stillCustom
                }
            } else if isReset, resetProblem != nil {
                customizesModels = true
            }
            return
        }
    }

    private func resetModels(of settings: RemoteProjectSettings) {
        openedModel = nil
        openedEffort = nil
        lookGeneration += 1
        writeGeneration += 1
        going += 1
        Task {
            var resetProblem: String?
            if settings.usesCustomModels != nil {
                resetProblem = await link.resetModels(of: project)
            } else {
                // Legacy host without `resetModels`: clear every non-empty model and effort override explicitly.
                for option in settings.models where !option.value.isEmpty {
                    if let problem = await link.pick(model: "", for: option.id, in: project) {
                        resetProblem = problem
                        break
                    }
                }
                if resetProblem == nil, let efforts = settings.modelEfforts {
                    for (optionID, effortOpt) in efforts where !effortOpt.value.isEmpty {
                        guard let model = effortOpt.line?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else {
                            resetProblem = "Update Aere on \(link.name) to reset effort overrides."
                            break
                        }
                        if let problem = await link.pick(effort: "", for: optionID, model: model, in: project) {
                            resetProblem = problem
                            break
                        }
                    }
                }
            }
            if let resetProblem { app.editProblem = resetProblem }
            await settleWrite(resetProblem: resetProblem, isReset: true)
        }
    }

    private func pickEffort(_ value: String, for optionID: String, model: String) {
        guard pendingModelRequests[optionID] == nil,
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              settings?.modelEfforts?[optionID]?.line == model else { return }
        if var effort = settings?.modelEfforts?[optionID] {
            effort.value = value
            settings?.modelEfforts?[optionID] = effort
        }
        lookGeneration += 1
        writeGeneration += 1
        going += 1
        Task {
            if let problem = await link.pick(effort: value, for: optionID, model: model, in: project) {
                app.editProblem = problem
            }
            await settleWrite()
        }
    }

    /// At once, as in the card of a message box. Suppresses the previous model's effort option until reconciled.
    private func pick(_ value: String, for option: RemoteOption) {
        openedModel = nil
        openedEffort = nil
        let previousValue = option.value
        let previousEffort = settings?.modelEfforts?[option.id]
        func show(_ newValue: String, effort: RemoteOption?) {
            guard let index = settings?.models.firstIndex(where: { $0.id == option.id }) else { return }
            settings?.models[index].value = newValue
            if let effort {
                settings?.modelEfforts?[option.id] = effort
            } else {
                settings?.modelEfforts?.removeValue(forKey: option.id)
            }
        }
        // (Picked for another agent than the threads have, it makes that one theirs.)
        let used = link.project(project)?.threadAgent
        guard value != option.value || used != nil && option.id.hasPrefix("thread.") && option.id != "thread.\(used ?? "")" else { return }
        lookGeneration += 1
        writeGeneration += 1
        modelWriteID += 1
        let myWriteID = modelWriteID
        pendingModelRequests[option.id] = myWriteID
        going += 1
        show(value, effort: nil)
        Task {
            let problem = await link.pick(model: value, for: option.id, in: project)
            if let problem {
                if pendingModelRequests[option.id] == myWriteID {
                    show(previousValue, effort: previousEffort)
                }
                app.editProblem = problem
            }
            if pendingModelRequests[option.id] == myWriteID {
                pendingModelRequests.removeValue(forKey: option.id)
            }
            await settleWrite()
        }
    }
}

/// What its chats remember.
private struct MemoryRow: View {
    let link: PhoneLink
    let project: UUID
    private let app = AppModel.shared

    var body: some View {
        let count = link.memory(of: project)?.count, hasProblem = link.unsavedNotes(of: project).contains { $0.problem != nil }
        Button { app.sheet = .memory(mac: link.id, project: project) } label: {
            HStack(spacing: 11) {
                PenMark(.note, side: 21)
                Text("Memory").bold().frame(maxWidth: .infinity, alignment: .leading)
                if hasProblem { NeedDot() }
                if let count, count > 0 { Text(verbatim: "\(count)").soft().monospacedDigit().contentTransition(.numericText()).transition(.opacity) }
                PenMark(.next, side: 13, weight: 2.8).soft()
            }
            .frame(minHeight: 50)
            .contentShape(.rect)
            .animation(.fade, value: count)
        }
        .buttonStyle(.pressRow)
        .accessibilityValue(hasProblem ? "One wasn\u{2019}t saved" : "")
        .task { await link.followNotes() }
    }
}

/// One of that Mac's folders, for the project. It opens at those that were used last.
struct FolderSheet: View {
    let link: PhoneLink
    let project: UUID
    @State private var path: [RemoteFolders.Folder] = []
    /// That Mac's home folder, once it said where that is.
    @State private var home: String?
    private let app = AppModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            FolderList(link: link, folder: nil, home: $home) { if path.isEmpty { path.append($0) } }
                .navigationTitle("Add a Folder")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
                .navigationDestination(for: RemoteFolders.Folder.self) { folder in
                    FolderList(link: link, folder: folder, home: $home) { if path.last == folder { path.append($0) } }
                        .navigationTitle(folder.name)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Choose") { choose(folder) }.disabled(!link.isOn).accessibilityLabel("Choose \(folder.name)") } }
                }
        }
    }

    private func choose(_ folder: RemoteFolders.Folder) {
        dismiss()
        Task { [app, link, project] in if let problem = await link.change(folder: folder.path, of: project, .add) { app.editProblem = problem } }
    }
}

private struct FolderList: View {
    let link: PhoneLink
    /// Nil: where to begin.
    let folder: RemoteFolders.Folder?
    @Binding var home: String?
    let open: (RemoteFolders.Folder) -> Void
    @State private var look: RemoteFolders?
    @State private var isSilent = false
    @State private var tries = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let trouble = link.troubleText { TroubleView(link: link, text: trouble).padding(.bottom, 14) }
                if let look {
                    let recent = look.recent ?? []
                    ForEach(recent) { row($0) }
                    if !recent.isEmpty { Text(verbatim: link.name).font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.top, 18).padding(.bottom, 4).accessibilityAddTraits(.isHeader) }
                    ForEach(look.folders.filter { one in !recent.contains { $0.path == one.path } }) { row($0) }
                    if let problem = look.problem { Text(verbatim: problem).soft().frame(minHeight: 46) } else if look.folders.isEmpty { Text("No folders").soft().frame(minHeight: 46) }
                    if let place = look.path, NewFolderRow.isShown(in: look, home: home, on: link) {
                        NewFolderRow(link: link, place: place, mark: 21) { new in
                            self.look = look.with(new)
                            open(new)
                        }
                    }
                } else if isSilent {
                    Button("Try Again") { tries += 1 }.buttonStyle(.inkSmall).frame(maxWidth: .infinity, minHeight: 120)
                } else if link.troubleText == nil { LoopMark(side: 26).frame(maxWidth: .infinity, minHeight: 120).accessibilityLabel("Loading") }
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .padding(18)
            .animation(.fade, value: look)
        }
        .showsNewFolder()
        .onPaper()
        .navigationBarTitleDisplayMode(.inline)
        // Again when that Mac is back.
        .task(id: "\(tries) \(link.isOn)") {
            guard look == nil, link.isOn else { return }
            isSilent = false
            look = await link.folders(folder?.path)
            if folder == nil, let look, look.problem == nil { home = look.path }
            isSilent = look == nil && !Task.isCancelled
        }
    }

    private func row(_ one: RemoteFolders.Folder) -> some View {
        Button { open(one) } label: {
            HStack(spacing: 12) {
                PenMark(.folder, side: 21)
                Text(verbatim: one.name).bold().lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                PenMark(.next, side: 13, weight: 2.8).soft()
            }
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
    }
}

extension AppModel {
    /// (Not the page's: a phone that is unfolded meanwhile makes that anew.)
    func saveInstructions(_ mine: Instructing, of project: UUID, on link: PhoneLink) {
        guard savesInstructions.insert(project).inserted else { return }
        Keyboard.putAway()
        instructing[project] = mine
        Task {
            let problem = await link.instruct(project, mine.text, before: mine.before)
            // Until the page has asked again, its words are what was saved.
            var before = mine.text
            if let problem {
                editProblem = problem
                // Written there meanwhile: the next Save knows it.
                before = await link.settings(of: project)?.instructions ?? mine.before
            }
            if instructing[project] == mine { instructing[project]?.before = before }
            savesInstructions.remove(project)
        }
    }

    func showSettings(of project: UUID, on mac: UUID) {
        let page = Page.projectSettings(mac: mac, project)
        guard path.last != page else { return isSideOut = false }
        // Over the project, or the list it was held in. From the sidebar with the project below it.
        guard path.last?.project == project || (path.isEmpty && tab == .projects && !isSideOut) else { return show([.project(mac: mac, project), page]) }
        stopWriting()
        setup = nil
        isSideOut = false
        path.append(page)
    }
}
