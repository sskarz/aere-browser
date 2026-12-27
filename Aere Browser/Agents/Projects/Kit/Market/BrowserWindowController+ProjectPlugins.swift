//
//  BrowserWindowController+ProjectPlugins.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) The marketplace of the project that is open, and the Context tab's rows for what came from
//  it. Everything here is a press of the person's; no agent can reach it.
//

import AereAgentKit
import AppKit
import Foundation

/// A plugin of the project, in the Context tab.
final class ProjectPluginRowView: ProjectKitItemView {
    private(set) var item: ProjectContextView.PluginItem
    var onCheck: (() -> Void)?
    var onUpdate: (() -> Void)?
    var onSignOut: (() -> Void)?

    init(item: ProjectContextView.PluginItem, identifier: String) {
        self.item = item
        super.init(itemID: item.id, kind: "plugin", identifier: identifier, optionsLabel: "Plugin options")
        apply(item)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ item: ProjectContextView.PluginItem) {
        self.item = item
        show(.init(name: item.name, line: item.line, detail: item.detail, isOn: item.isOn, hasProblem: item.hasProblem,
                   picture: .plugin(name: item.name, logo: item.logo),
                   action: item.signIn.action))
    }

    override func rowMenu() -> ItemMenu {
        var menu = ItemMenu()
        menu.delete = [.init("Remove from Project", "\(baseID).remove") { [weak self] in self?.onDelete?() }]
        guard !isReadOnly else { return menu }
        menu.open = [.init("Details…", "\(baseID).open") { [weak self] in self?.onOpen?() }]
        let isOn = item.isOn
        if item.hasUpdate { menu.own.append(.action(.init("Update…", "\(baseID).update") { [weak self] in self?.onUpdate?() })) }
        if item.hasTools { menu.own.append(.action(.init("Check Again", "\(baseID).check", isEnabled: isOn) { [weak self] in self?.onCheck?() })) }
        menu.own += signInItems(item.signIn, onSignOut: { [weak self] in self?.onSignOut?() })
        menu.own.append(.action(.init(isOn ? "Turn Off" : "Turn On", "\(baseID).switch") { [weak self] in self?.onSwitch?(!isOn) }))
        return menu
    }
}

extension ProjectContextView {
    struct PluginItem: Equatable {
        var id: String
        var name: String
        var line: String
        var detail: String
        var logo: String?
        var isOn = true
        var hasProblem = false
        var hasTools = false
        var hasUpdate = false
        var signIn = SignInLook.none

        @MainActor
        init(_ plugin: ProjectPlugin, in project: UUID) {
            let tools = ProjectPlugins.tools(of: plugin.id, in: project)
            // (Only what the marketplace said when it was last open: nothing is asked for a row.)
            hasUpdate = ProjectMarketplace.shared.update(for: plugin) != nil
            signIn = SignInLook(tools)
            let words = ProjectPluginWords.row(plugin, tools: tools, hasUpdate: hasUpdate, isSigningIn: signIn == .waiting)
            id = plugin.id
            name = plugin.name
            isOn = plugin.isOn
            logo = plugin.logo
            hasTools = !tools.isEmpty
            line = words.line
            detail = words.detail
            hasProblem = words.hasProblem
        }
    }
}

extension BrowserWindowController {
    func wireProjectPlugins(_ context: ProjectContextActions) {
        context.onOpenMarket = { [weak self] in self?.showProjectMarket() }
        context.onOpenPlugin = { [weak self] id in self?.openProjectPlugin(id) }
        context.onUpdatePlugin = { [weak self] id in self?.openProjectPlugin(id) }
        context.onCheckPlugin = { [weak self] id in self?.checkProjectPlugin(id) }
        context.onSwitchPlugin = { [weak self] id, isOn in
            guard let self, let project = self.openProjectID else { return }
            ProjectPlugins.setOn(isOn, id, in: project)
            self.projectKitChanged(in: project)
        }
        context.onRemovePlugin = { [weak self] id in self?.removeProjectPlugin(id) }
    }

    /// "Marketplace" in the Context tab and in the project's settings. `place`: where the person was in it, coming back from a plugin.
    func showProjectMarket(at place: ProjectMarketCard.Place = .init()) {
        guard let project = openProject, !project.isArchived else { return }
        let id = project.id, market = ProjectMarketplace.shared
        let card = ProjectMarketCard(project: project.name, market: market, place: place) { listing in ProjectPlugins.plugin(of: listing, in: id) != nil }
        card.popUpMenu = { [weak self] menu, view in self?.popUpProjectMenu(menu, from: view) }
        card.onOwnTool = { [weak self] in self?.addProjectTool() }
        card.onOwnSkill = { [weak self] in
            self?.dismissOverlay()
            self?.pickProjectSkills()
        }
        card.onOpen = { [weak self, weak card] listing, picked in
            let place = card?.place ?? .init()
            self?.showProjectPlugin(listing, from: picked) { [weak self] in self?.showProjectMarket(at: place) }
        }
        presentCard(card, .centered)
        market.watch(card) { [weak self, weak card] in
            card?.refresh()
            // (A row may say "update available" now, or have its picture.)
            ProjectPlugins.keepLogos(in: id)
            self?.refreshProjectDesk()
        }
        // (Tests give it their own lists.)
        if !isTesting || ProjectMarketplace.testLists != nil { market.load() }
    }

    /// A row's plugin, from the marketplace as it was last read; one that is gone from there still opens, with what it has.
    private func openProjectPlugin(_ id: String) {
        guard let project = openProjectID, let plugin = ProjectPlugins.plugin(id, in: project) else { return refreshProjectDesk() }
        showProjectPlugin(ProjectMarketplace.shared.listing(of: plugin) ?? Self.listing(of: plugin), back: nil)
    }

    /// A card made of what the project knows of it.
    private static func listing(of plugin: ProjectPlugin) -> ProjectPluginListing {
        .init(id: plugin.listing, name: plugin.name, summary: plugin.summary, logo: plugin.logo,
              offers: [.init(market: plugin.market, source: plugin.source, version: plugin.offered)])
    }

    /// `from`: the marketplace whose version to add, when one is picked. `back`: what Back does; nil: there is nothing behind it,
    /// and it closes.
    private func showProjectPlugin(_ listing: ProjectPluginListing, from picked: ProjectMarket? = nil, back: (() -> Void)?) {
        guard let project = openProjectID, openProject?.isArchived == false else { return }
        let plugin = ProjectPlugins.plugin(of: listing, in: project)
        let update = plugin.flatMap { ProjectMarketplace.shared.update(for: $0) }
        guard let offer = update ?? listing.offers.first(where: { $0.market == plugin?.market ?? picked }) ?? listing.offers.first else { return }
        let saved = Set(plugin.map { ProjectPlugins.tools(of: $0.id, in: project).flatMap(\.keyNames) } ?? [])
        let card = ProjectPluginCard(listing: listing.showing(offer), purpose: plugin == nil ? .add : update != nil ? .update : .added, known: plugin?.contents,
                                     savedKeys: saved, backTitle: back == nil ? "Close" : "Back")
        // What was fetched, until it is added or the card goes.
        var fetched: ProjectPluginDownload?
        card.fetch = { [weak card] in
            let download = try await ProjectPluginDownload.fetch(offer)
            guard card != nil, !Task.isCancelled else {
                download.erase()
                throw CancellationError()
            }
            fetched = download
            return download.contents
        }
        // (The person may close the card while it saves: then it says how it went at the top of the page.)
        card.save = { [weak self, weak card] keys in
            let why: String?, download = fetched
            if let download {
                why = await ProjectPlugins.add(download, from: offer, of: listing, keys: keys, to: project)
                if why == nil { fetched = nil }
            } else if let plugin {
                why = await ProjectPlugins.save(keys: keys, of: plugin.id, in: project)
            } else {
                why = ProjectKit.saveFailure
            }
            let isOpen = card != nil && self?.rootView.overlay?.card === card
            if let why {
                if !isOpen {
                    fetched?.erase()
                    self?.rootView.pageNotice.show("\(listing.name) wasn’t saved. \(why)", kind: .problem)
                }
                return why
            }
            if isOpen { self?.dismissOverlay() }
            self?.projectKitChanged(in: project, says: false)
            self?.checkProjectPlugin(listing, in: project, after: plugin == nil ? "Added" : download == nil ? "Saved your changes to" : "Updated")
            return nil
        }
        card.onGone = { [weak card] in
            // (While it is being added, its files are on their way into the project.)
            if card?.state != .saving { fetched?.erase() }
        }
        card.onOpenPage = { [weak self] url in
            self?.projectSettingsReturn = nil
            self?.dismissOverlay()
            self?.openTab(url: url)
        }
        presentCard(card, .centered)
        // (After it: showing a card makes its Cancel close it.)
        if let back { card.onCancel = back }
        card.load()
    }

    func checkProjectPlugin(_ id: String, after done: String? = nil) {
        guard let project = openProjectID, let plugin = ProjectPlugins.plugin(id, in: project),
              !ProjectPlugins.tools(of: id, in: project).isEmpty else { return }
        checkProjectPlugin(Self.listing(of: plugin), in: project, after: done)
    }

    /// Starts each of its tools as an agent would, and says how it went. `done`: what was done to it just before.
    private func checkProjectPlugin(_ listing: ProjectPluginListing, in project: UUID, after done: String?) {
        guard let plugin = ProjectPlugins.plugin(of: listing, in: project) else { return }
        let tools = ProjectPlugins.tools(of: plugin.id, in: project), did = done.map { "\($0) \(plugin.name)." }
        // (Nothing of one that is off is started.)
        guard plugin.isOn, !tools.isEmpty else {
            if plugin.isOn, sayWhenKitApplies(in: project) { return }
            return rootView.pageNotice.show("\(did ?? "")\(plugin.isOn ? "" : " It is still off.")", kind: .saved)
        }
        rootView.pageNotice.show("\(did.map { $0 + " " } ?? "")Checking \(did == nil ? "\(plugin.name)’s" : "its") tools…", kind: .info)
        Task { @MainActor [weak self] in
            var problem: String?, count = 0, wantsSignIn = false
            for tool in tools {
                var found = ProjectToolStarter.Checked(problem: "Aere couldn't read its key from your Keychain.")
                if let keys = tool.keyNames.isEmpty ? [:] : await ProjectKit.keys.keys(of: tool.id, project: project) {
                    do {
                        found = await ProjectToolStarter.check(tool, keys: keys, places: try await ProjectPlugins.places(for: tool, in: project), in: project)
                    } catch {
                        found = .init(problem: error.localizedDescription)
                    }
                }
                // (It may have been updated or removed while it was checked.)
                guard ProjectKit.tool(tool.id, in: project)?.plugin == tool.plugin else { return }
                ProjectKit.note(found, of: tool.id, in: project)
                if found.signIn != nil { wantsSignIn = true } else { problem = problem ?? found.problem }
                count += found.tools.count
            }
            guard let self else { return }
            self.refreshProjectDesk()
            if let problem { return self.rootView.pageNotice.show("\(plugin.name)’s tools couldn’t start: \(problem)", kind: .problem) }
            if wantsSignIn { return self.rootView.pageNotice.show("\(did.map { $0 + " " } ?? "")\(plugin.name) wants you to sign in.", kind: .info) }
            let when = done != nil && self.hasOpenChat(in: project) ? " Open chats have it when their agent next starts." : ""
            self.rootView.pageNotice.show("\(plugin.name) works: \(count) \(count == 1 ? "tool" : "tools").\(when)", kind: .saved)
        }
    }

    /// At once, with Undo.
    private func removeProjectPlugin(_ id: String) {
        guard let project = openProjectID, let plugin = ProjectPlugins.plugin(id, in: project) else { return }
        guard let removed = ProjectPlugins.remove(id, in: project) else {
            return rootView.pageNotice.show("\(plugin.name) wasn’t removed. \(ProjectKit.saveFailure)", kind: .problem)
        }
        let keys = Task {
            var taken: [UUID: ProjectKit.TakenKeys] = [:]
            for tool in removed.tools where !tool.keyNames.isEmpty || tool.signIn != nil { taken[tool.id] = await ProjectKit.takeKeys(of: tool.id, in: project) }
            return taken
        }
        projectKitChanged(in: project, says: false)  // (the Undo note stands there)
        ItemUndoToast.show("Removed \(removed.plugin.name) from the project", in: window,
                           failure: AereProjects.project(project) == nil ? "The project is gone" : "Already deleted") { [weak self] in
            guard ProjectPlugins.putBack(removed, in: project) else { return false }
            Task { @MainActor [weak self] in
                for (tool, taken) in await keys.value { await ProjectKit.giveBackKeys(taken, of: tool, in: project) }
                self?.projectKitChanged(in: project, says: false)  // (with its keys: an agent that starts now needs them)
            }
            self?.refreshProjectDesk()
            return true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ItemUndo.seconds + 2))
            ProjectPlugins.finish(removed, in: project)
        }
    }
}
