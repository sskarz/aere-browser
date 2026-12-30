//
//  BrowserWindowController+ProjectChanges.swift
//  Aere Browser
//
//  (Agents set up their project, 2026-12-29) The window's side of the project's settings ▸ Allowed: whether agents may change the
//  project, and Undo and Put Back for what they changed (`ProjectChanges`).
//

import AereAgentKit
import AppKit

extension BrowserWindowController {
    func wireProjectChanges(_ context: ProjectContextActions) {
        context.onAgentsMay = { [weak self] rule in
            guard let self, let id = self.openProjectID, ProjectChanges.rule(in: id) != rule else { return }
            if !ProjectChanges.setRule(rule, in: id) { self.rootView.pageNotice.show(ProjectKit.saveFailure, kind: .problem) }
            self.refreshProjectDesk()
        }
        context.onUndoChange = { [weak self] change, isUndone in
            guard let id = self?.openProjectID else { return }
            Task { [weak self] in
                if let problem = await ProjectChanges.setUndone(isUndone, change, in: id) {
                    self?.rootView.pageNotice.show(problem, kind: .problem)
                }
                self?.refreshProjectDesk()
            }
        }
    }
}
