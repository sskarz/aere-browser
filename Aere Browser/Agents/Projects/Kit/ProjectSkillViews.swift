//
//  ProjectSkillViews.swift
//  Aere Browser
//
//  (Project skills, 2026-12-22) The Context tab's Skills section: a row per skill of the project, and what its menu and
//  the marketplace's "Skill Folder…" do. Everything here is a press of the person's; no agent can reach it.
//

import AppKit
import Foundation

final class ProjectSkillRowView: ProjectKitItemView {
    private(set) var skill: ProjectOwnSkill
    var onShowInFinder: (() -> Void)?
    var onSwitch: ((Bool) -> Void)?

    init(skill: ProjectOwnSkill, identifier: String) {
        self.skill = skill
        super.init(itemID: skill.id, kind: "skill", identifier: identifier, optionsLabel: "Skill options")
        apply(skill)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// "Writes a beta announcement in our usual format", or why agents can't use it.
    var line: String { skill.problem ?? skill.summary }
    var detail: String {
        // Adding it here doesn't take it out of an agent's own skills, and then it isn't this project's only.
        let others = skill.alsoLoadedBy
        if !others.isEmpty {
            return (skill.isOn ? "" : "Off · ") + "\(others.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) \(others.count == 1 ? "has" : "have") it in every chat anyway"
        }
        return skill.isOn ? "This project only" : "Off · chats don’t load it"
    }

    func apply(_ skill: ProjectOwnSkill) {
        self.skill = skill
        show(.init(name: skill.name, line: line, detail: detail, isOn: skill.isOn, hasProblem: skill.isOn && skill.problem != nil, glyph: .reader))
    }

    override func rowMenu() -> ItemMenu {
        var menu = ItemMenu()
        menu.open = [.init("Open", "\(baseID).open") { [weak self] in self?.onOpen?() }]
        let isOn = skill.isOn
        menu.own = [.action(.init("Show in Finder", "\(baseID).finder") { [weak self] in self?.onShowInFinder?() })]
        if !isReadOnly {
            menu.own.append(.action(.init(isOn ? "Turn Off" : "Turn On", "\(baseID).switch") { [weak self] in self?.onSwitch?(!isOn) }))
        }
        menu.delete = [.init("Remove from Project", "\(baseID).remove") { [weak self] in self?.onDelete?() }]
        return menu
    }
}

extension BrowserWindowController {
    /// (Tests) Instead of the panel, and what Open opened.
    static var testPickedSkills: (() -> [URL])?
    static var testOpenedSkill: ((URL) -> Void)?

    func wireProjectSkills(_ context: ProjectContextView) {
        context.onAddSkill = { [weak self] in self?.showProjectMarket() }
        context.onOpenSkill = { [weak self] id in self?.openProjectSkill(id) }
        context.onShowSkillInFinder = { [weak self] id in
            guard let project = self?.openProjectID, AgentPaneController.testRevealsInFinder else { return }
            NSWorkspace.shared.activateFileViewerSelecting([ProjectSkills.folder(for: project).appendingPathComponent(id).appendingPathComponent("SKILL.md")])
        }
        context.onSwitchSkill = { [weak self] id, isOn in
            guard let self, let project = self.openProjectID else { return }
            let isSaved = ProjectSkills.setOn(isOn, id, in: project)
            guard isSaved else {
                self.refreshProjectDesk()
                return self.rootView.pageNotice.show(ProjectKit.saveFailure, kind: .problem)
            }
            self.projectKitChanged(in: project)
        }
        context.onRemoveSkill = { [weak self] id in self?.removeProjectSkill(id) }
    }

    /// "Skill Folder…" in the marketplace.
    func pickProjectSkills() {
        guard let project = openProjectID, openProject?.isArchived == false else { return }
        if let pick = Self.testPickedSkills { return addProjectSkills(pick(), to: project) }
        guard !isTesting, let window else { return }
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.allowsMultipleSelection = true
        // Agents keep skills in folders Finder hides (~/.claude/skills).
        open.showsHiddenFiles = true
        open.prompt = "Add Skill"
        open.message = "Pick a skill’s folder (the one with SKILL.md in it). Aere copies it, for this project’s chats only."
        open.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            let urls = open.urls
            MainActor.assumeIsolated { self?.addProjectSkills(urls, to: project) }
        }
    }

    func addProjectSkills(_ folders: [URL], to project: UUID) {
        guard !folders.isEmpty else { return }
        Task { @MainActor [weak self] in
            var added: [ProjectOwnSkill] = []
            var failure: String?
            for folder in folders {
                do { added.append(try await ProjectSkills.add(folder, to: project)) } catch { failure = failure ?? error.localizedDescription }
            }
            guard let self else { return }
            if added.isEmpty { self.refreshProjectDesk() } else { self.projectKitChanged(in: project, says: false) }
            let names = added.count == 1 ? added[0].name : "\(added.count) skills"
            if let failure {
                return self.rootView.pageNotice.show(added.isEmpty ? failure : "Added \(names). \(failure)", kind: .problem)
            }
            if !self.sayWhenKitApplies(in: project) { self.rootView.pageNotice.show("Added \(names) to this project.", kind: .saved) }
        }
    }

    private func openProjectSkill(_ id: String) {
        guard let project = openProjectID else { return }
        let file = ProjectSkills.folder(for: project).appendingPathComponent(id).appendingPathComponent("SKILL.md")
        guard FileManager.default.fileExists(atPath: file.path) else { return refreshProjectDesk() }
        if let opened = Self.testOpenedSkill { return opened(file) }
        guard !isTesting else { return }
        // A Mac with no app for Markdown files still has TextEdit.
        if NSWorkspace.shared.urlForApplication(toOpen: file) == nil || !NSWorkspace.shared.open(file) {
            let editor = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// At once, with Undo.
    private func removeProjectSkill(_ id: String) {
        guard let project = openProjectID else { return }
        guard let removed = ProjectSkills.remove(id, in: project) else {
            refreshProjectDesk()
            return rootView.pageNotice.show("Aere couldn’t move that skill to the Trash.", kind: .problem)
        }
        projectKitChanged(in: project, says: false)  // (the Undo note stands there)
        ItemUndoToast.show("Moved \(removed.skill.name) to the Trash", in: window,
                           failure: AereProjects.project(project) == nil ? "The project is gone"
                               : ProjectSkills.skills(in: project).contains { $0.id == id } ? "The project has another skill called \(removed.skill.name) now"
                               : "It isn’t in the Trash any more") { [weak self] in
            guard ProjectSkills.putBack(removed, in: project) else { return false }
            self?.projectKitChanged(in: project, says: false)
            return true
        }
    }
}
