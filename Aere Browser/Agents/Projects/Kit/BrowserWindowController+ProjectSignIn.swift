//
//  BrowserWindowController+ProjectSignIn.swift
//  Aere Browser
//
//  (Project sign-in, 2026-12-22) "Sign In" on a row of the Context tab: the service's page opens in a tab, and when the person is
//  done there the tab closes, the project's page is back, and the tool is checked. Every sign-in is a press of the person's; no
//  agent can start one.
//

import AereAgentKit
import AppKit
import Foundation

extension ProjectContextView {
    /// How it stands with the sign-in of a tool, or of a plugin's tools.
    enum SignInLook: Equatable {
        /// It never asked for one.
        case none
        case wanted
        /// The person is signed in, and it needs them to allow more.
        case wantsMore
        /// The page is open.
        case waiting
        case done

        @MainActor
        init(_ tools: [ProjectTool]) {
            let isDone = tools.contains { $0.signIn?.isDone == true }
            if tools.contains(where: { ProjectToolSignIn.isRunning($0.id) }) {
                self = .waiting
            } else if tools.contains(where: { $0.isOn && $0.signIn?.isWanted == true }) {
                self = isDone ? .wantsMore : .wanted
            } else {
                self = isDone ? .done : .none
            }
        }

        /// The row's button.
        var action: String? {
            switch self {
            case .none, .done: nil
            case .wanted, .wantsMore: "Sign In"
            case .waiting: "Cancel"
            }
        }
    }
}

extension BrowserWindowController {
    func wireProjectSignIn(_ context: ProjectContextView) {
        context.onSignInTool = { [weak self] id in self?.signInToProjectTool(id) }
        context.onSignOutTool = { [weak self] id in self?.signOutOfProjectTools([id]) }
        context.onSignInPlugin = { [weak self] id in
            guard let self, let project = self.openProjectID else { return }
            let tools = ProjectPlugins.tools(of: id, in: project)
            // (One after the other, when it has several: the one that waits, else one that wants a sign-in, else again.)
            guard let next = tools.first(where: { ProjectToolSignIn.isRunning($0.id) }) ?? tools.first(where: { $0.signIn?.isWanted == true })
                    ?? tools.first(where: { $0.signIn != nil }) else { return }
            self.signInToProjectTool(next.id)
        }
        context.onSignOutPlugin = { [weak self] id in
            guard let self, let project = self.openProjectID else { return }
            self.signOutOfProjectTools(ProjectPlugins.tools(of: id, in: project).filter { $0.signIn?.isDone == true }.map(\.id))
        }
    }

    /// Opens the tool's sign-in page; while it is open, stops waiting for it.
    func signInToProjectTool(_ id: UUID) {
        guard let project = openProjectID, openProject?.isArchived == false, let tool = ProjectKit.tool(id, in: project) else { return }
        if ProjectToolSignIn.isRunning(id) { return ProjectToolSignIn.cancel(id) }
        let name = tool.plugin.flatMap { ProjectPlugins.plugin($0.id, in: project)?.name } ?? tool.name, space = currentSpace.id
        rootView.pageNotice.show("Opening \(name)’s sign-in page…", kind: .info)
        Task { @MainActor [weak self] in
            let shown = ShownPage()
            var failure: ProjectToolSignInError?
            do {
                try await ProjectToolSignIn.run(id, in: project) { [weak self] url in
                    guard let self, !self.isClosingWindow else { return ProjectToolSignIn.cancel(id) }
                    self.openTab(url: url)
                    shown.tab = self.selectedItemID
                }
            } catch {
                failure = error as? ProjectToolSignInError ?? .failed(error.localizedDescription)
            }
            switch failure {
            case .noPage?, .onlyKnownApps?:
                let instead = tool.plugin == nil ? "paste one in Edit…" : "add it with one, under Set Up a Tool…"
                ProjectKit.noteNoSignIn("\(failure?.localizedDescription ?? "") If it gives out keys, \(instead)", of: id, in: project)
            default: break
            }
            guard let self, !self.isClosingWindow else { return }
            // Its page is done with. One the person left open for too long stays: they may be in the middle of it.
            if let page = shown.tab, failure != .timedOut, self.workspace.items[page] != nil {
                let wasInFront = self.selectedItemID == page && !self.isShowingAgentChat
                self.closeTab(id: page)
                if wasInFront, self.currentSpace.id == space { self.openProjectPage(project) }
            }
            self.refreshProjectDesk()
            if let failure {
                return self.rootView.pageNotice.show(failure == .cancelled ? "You aren’t signed in to \(name)." : "\(name): \(failure.localizedDescription)",
                                                     kind: failure == .cancelled ? .info : .problem)
            }
            guard self.openProjectID == project else { return self.rootView.pageNotice.show("Signed in to \(name).", kind: .saved) }
            if let plugin = tool.plugin?.id { self.checkProjectPlugin(plugin, after: "Signed in to") } else { self.checkProjectTool(id, after: "Signed in to") }
        }
    }

    /// The tab its page is in.
    private final class ShownPage { var tab: UUID? }

    private func signOutOfProjectTools(_ ids: [UUID]) {
        guard let project = openProjectID, !ids.isEmpty else { return }
        Task { @MainActor [weak self] in
            for id in ids { await ProjectToolSignIn.signOut(of: id, in: project) }
            self?.refreshProjectDesk()
            self?.rootView.pageNotice.show("Signed out. Open chats lose it when their agent next starts.", kind: .saved)
        }
    }
}
