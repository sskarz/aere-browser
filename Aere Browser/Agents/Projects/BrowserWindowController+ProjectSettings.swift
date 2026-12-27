//
//  BrowserWindowController+ProjectSettings.swift
//  Aere Browser
//
//  (Context tab redesign, 2026-12-26) The window's side of a project's settings (`ProjectSettingsCard`): opening them at a page,
//  coming back to them from a card that was opened there, and what their General page does.
//

import AppKit
import Foundation

/// The settings a card was opened from: they come back when it closes.
struct ProjectSettingsReturn {
    let project: UUID
    let place: ProjectSettingsCard.Place
    /// The card that is open now. (Any other one that takes its place has nothing to do with the settings.)
    weak var card: OverlayCardView?
}

extension BrowserWindowController {
    /// The open project's settings, while they are on screen.
    var projectSettingsCard: ProjectSettingsCard? { rootView.overlay?.card as? ProjectSettingsCard }

    func wireProjectSettings(_ context: ProjectContextActions) {
        context.popUpMenu = { [weak self] menu, view in self?.popUpProjectMenu(menu, from: view) }
        context.onOpenInstructions = { [weak self] in self?.showProjectSettings(at: .init(writes: true)) }
        context.onOpenSettings = { [weak self] section in self?.showProjectSettings(at: .init(section: section)) }
        context.onRenameProject = { [weak self] id, name in
            AereProjects.edit(id) { $0.name = name }
            self?.refreshProjectDesk()
        }
        context.onPickIcon = { [weak self] view in
            guard let self, let project = self.openProject else { return }
            let picker = ProjectIconPicker(icon: project.icon), id = project.id
            picker.onChange = { [weak self] icon in
                AereProjects.edit(id) { $0.icon = icon }
                self?.refreshProjectDesk()
            }
            Self.lastIconPicker = picker
            if !self.isTesting { picker.show(relativeTo: view) }
        }
        context.onSwitchNotifications = { [weak self] isOn in
            guard let self, let id = self.openProjectID else { return }
            ProjectSpaces.setMuted(id, !isOn)
            self.refreshProjectDesk()
        }
        context.onArchive = { [weak self] in
            guard let self, let id = self.openProjectID else { return }
            self.archiveProject(id)
        }
        context.onUnarchive = { [weak self] in self?.unarchiveOpenProject() }
        context.onDeleteProject = { [weak self] in
            guard let self, let id = self.openProjectID else { return }
            self.deleteProject(id)
        }
    }

    /// The archived page's "Unarchive", and the settings'.
    func unarchiveOpenProject() {
        guard let id = openProjectID else { return }
        projectDeskStorage?.settling {
            AereProjects.edit(id) { $0.isArchived = false }
            refreshProjectDesk()
        }
        rootView.pageNotice.show("\(AereProjects.project(id)?.name ?? "The project") is back.", kind: .saved)
        if hasAgentPaneController { agentPaneController.projectContextChanged() }
        refreshProjectDesk()
    }

    func showProjectSettings(at place: ProjectSettingsCard.Place = .init()) {
        guard let project = openProject, let actions = projectDeskStorage?.threadsPanel.context.actions else { return }
        commandBar.dismiss()
        presentCard(ProjectSettingsCard(model: contextModel(for: project), actions: actions, place: place), .centered)
    }

    /// Something else comes to the front (a page to sign in on). What was typed in the settings is in what this answers.
    @discardableResult
    func closeProjectSettings() -> ProjectSettingsCard.Place? {
        projectSettingsReturn = nil
        guard let card = projectSettingsCard else { return nil }
        let place = card.place
        rootView.dismissOverlay()
        return place
    }

    /// `card` is about to take the place of the one that is open.
    func noteProjectSettings(before card: OverlayCardView) {
        if card is ProjectSettingsCard {
            projectSettingsReturn = nil
        } else if let settings = projectSettingsCard, let project = settings.model.project {
            projectSettingsReturn = .init(project: project, place: settings.place, card: card)
        } else if let back = projectSettingsReturn, let open = rootView.overlay?.card, open === back.card {
            projectSettingsReturn?.card = card
        } else {
            projectSettingsReturn = nil
        }
    }

    /// `card` closed: the settings it was opened from are back. False: it wasn't opened from any.
    func returnToProjectSettings(from card: OverlayCardView?) -> Bool {
        guard let back = projectSettingsReturn, let card, back.card === card else { return false }
        projectSettingsReturn = nil
        guard openProjectID == back.project, showsProjectPage, !isClosingWindow else { return false }
        showProjectSettings(at: back.place)
        return true
    }
}
