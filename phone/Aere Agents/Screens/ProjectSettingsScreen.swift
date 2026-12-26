//
//  ProjectSettingsScreen.swift
//  Aere Agents
//
//  How a project is set up: the words its new chats start with, and the models it uses. What its Context tab has on the Mac beside this
//  (tools, skills, sign-ins, folders) is done there.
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
    /// The model whose choices are on screen.
    @State private var opened: String?
    @FocusState private var isWriting: Bool
    @Environment(AppModel.self) private var app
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
                    if let settings {
                        instructions(settings).disabled(!isThere || isSaving).transition(.opacity)
                        if !settings.models.isEmpty {
                            heading("Models").padding(.top, 26)
                            ForEach(settings.models) { model($0) }.disabled(!isThere).transition(.opacity)
                        }
                    } else if isSilent, isThere {
                        Button("Try Again") { Task { await look() } }.buttonStyle(.inkSmall).frame(maxWidth: .infinity, minHeight: 92).transition(.opacity)
                    } else if link.isOn || link.trouble == nil {
                        LoopMark(side: 24).frame(maxWidth: .infinity, minHeight: 92).accessibilityLabel("Loading").transition(.opacity)
                    }
                }
                .padding(.horizontal, 6)
                .animation(.fade, value: settings == nil)
                .animation(.fade, value: isSilent)
                .animation(Feel.quiet.moving(isCalm) ?? .fade, value: opened)
            }
            // Again when that Mac is back, when an agent there has said its models, when one was picked there, and when the instructions were saved.
            .task(id: "\(isThere) \(isSaving) \(link.agents?.count { link.options(for: $0.kind) != nil } ?? 0) \(found.threadModels?.sorted { $0.key < $1.key }.description ?? "")") { if isThere { await look() } }
        } else {
            GoneView(text: "This project isn\u{2019}t on \(link.name) any more.")
        }
    }

    private func heading(_ words: String) -> some View {
        Text(words).font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }

    private func look() async {
        isSilent = false
        guard let new = await link.settings(of: project) else { return isSilent = settings == nil && !Task.isCancelled }
        guard !Task.isCancelled else { return }
        settings = new
        // What is being written stays.
        if let mine = app.instructing[project], mine.text == mine.before || mine.text == new.instructions { app.instructing[project] = nil }
    }

    // MARK: Instructions

    @ViewBuilder private func instructions(_ settings: RemoteProjectSettings) -> some View {
        let mine = app.instructing[project] ?? .init(text: settings.instructions, before: settings.instructions)
        let isChanged = mine.text != mine.before, over = mine.text.count - settings.most
        heading("Instructions")
        WritingBox(hint: "What every new chat should know", text: Binding { mine.text } set: { app.instructing[project] = .init(text: $0, before: mine.before) },
                   lines: height == .compact ? 2...3 : 4...9, isWriting: $isWriting)
        if isChanged {
            HStack(spacing: 14) {
                if over > 0 { Text("\(over) too many").font(.small).foregroundStyle(Color.signal).monospacedDigit().contentTransition(.numericText()) }
                Spacer(minLength: 0)
                Button("Undo") {
                    Keyboard.putAway()
                    app.instructing[project] = nil
                }
                .buttonStyle(.word)
                ZStack {
                    Button("Save") { app.saveInstructions(mine, of: project, on: link) }.buttonStyle(.inkSmall).disabled(over > 0).opacity(isSaving ? 0 : 1)
                    if isSaving { LoopMark(side: 21).accessibilityLabel("Saving").transition(.opacity) }
                }
            }
            .animation(.fade, value: isSaving)
            .padding(.top, 12)
            .transition(.opacity)
        }
    }

    // MARK: Models

    @ViewBuilder private func model(_ option: RemoteOption) -> some View {
        let isOpen = opened == option.id
        Button {
            // (The models would come below it.)
            Keyboard.putAway()
            opened = isOpen ? nil : option.id
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text(verbatim: option.name).bold().fixedSize()
                    Spacer(minLength: 8)
                    value(of: option, isOpen: isOpen).fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: option.name).bold()
                    value(of: option, isOpen: isOpen)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(option.name)
        .accessibilityValue(option.choice?.name ?? option.value)
        .accessibilityHint(isOpen ? "Hides the models" : "Shows the models")
        if isOpen {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(option.choices) { choice in
                    let isPicked = choice.value == option.value
                    Button { pick(choice.value, for: option) } label: {
                        HStack(spacing: 12) {
                            Text(verbatim: choice.name).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                            DrawnTick(isOn: isPicked, side: 20)
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 4)
                        .frame(minHeight: 46)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.pressRow)
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                }
            }
            .transition(.opacity)
        }
    }

    private func value(of option: RemoteOption, isOpen: Bool) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: option.choice?.name ?? option.value).font(.subheadline).soft().contentTransition(.opacity)
            PenMark(.down, side: 12, weight: 3).rotationEffect(.degrees(isOpen ? 180 : 0)).opacity(0.7)
        }
    }

    /// At once, as in the card of a message box.
    private func pick(_ value: String, for option: RemoteOption) {
        opened = nil
        func show(_ value: String) {
            guard let index = settings?.models.firstIndex(where: { $0.id == option.id }) else { return }
            settings?.models[index].value = value
        }
        guard value != option.value else { return }
        show(value)
        Task {
            if let problem = await link.pick(model: value, for: option.id, in: project) {
                show(option.value)
                app.editProblem = problem
            }
            if let now = await link.settings(of: project) { settings = now }
        }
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
