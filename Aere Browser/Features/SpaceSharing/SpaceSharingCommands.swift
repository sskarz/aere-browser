//
//  SpaceSharingCommands.swift
//  Aere Browser
//
//  (2026-12-10) Share Space… / Share Folder… / Share Split View…, Open Shared Space…, dropping a shared file on the
//  sidebar and the offer over an open shared page. Files are read natively off the main actor; the preview comes before
//  anything is added; nothing from a file is ever run.
//

import AppKit
import UniformTypeIdentifiers

/// Where sharing writes and reads: test hooks, and the pasteboard Copy Links uses.
@MainActor
enum SpaceSharing {
    private static var isTesting: Bool {
        AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting
    }

    /// Test hook: answers the Save panel (suggested file name, extension); nil = cancelled. Without it a test host never
    /// shows a panel.
    static var savePanelResponder: ((String, String) -> URL?)?
    /// Test hook: answers the Open panel; nil = cancelled.
    static var openPanelResponder: (() -> URL?)?
    /// Files written and links copied in this session (tests).
    private(set) static var savedFiles: [URL] = []
    private(set) static var copiedLinks: [String] = []

    private static var testPasteboard: NSPasteboard?

    static var pasteboard: NSPasteboard {
        guard isTesting else { return .general }
        if let testPasteboard { return testPasteboard }
        let name = "\(AereBuildIdentity.current.testNamePrefix).test-share.\(AereLaunchOptions.current.storageID)"
        let board = NSPasteboard(name: NSPasteboard.Name(name))
        testPasteboard = board
        return board
    }

    static func recordSaved(_ url: URL) { savedFiles.append(url) }

    @discardableResult
    static func copyLinks(_ text: String) -> Bool {
        let board = pasteboard
        board.clearContents()
        guard board.setString(text, forType: .string) else { return false }
        if isTesting { copiedLinks.append(text) }
        return true
    }

    /// Forgets every hook and record (tests call this in tearDown).
    static func resetForTests() {
        savePanelResponder = nil
        openPanelResponder = nil
        savedFiles = []
        copiedLinks = []
        testPasteboard?.releaseGlobally()
        testPasteboard = nil
    }

    static func fileName(for name: String) -> String {
        let cleaned = Workspace.cleanedName(name).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return String((trimmed.isEmpty ? "Shared Space" : trimmed).prefix(120))
    }
}

extension BrowserWindowController {
    // MARK: Export

    func showShareSpace(spaceID: UUID) {
        guard let space = workspace.space(spaceID) else { return }
        presentShare(workspace.sharedSpaceDocument(for: space), title: "Share Space")
    }

    func showShareFolder(folderID: UUID) {
        guard let document = workspace.sharedFolderDocument(folderID: folderID) else { return }
        presentShare(document, title: "Share Folder")
    }

    func showShareSplit(groupID: UUID) {
        guard let document = workspace.sharedSplitDocument(groupID: groupID) else { return }
        presentShare(document, title: "Share Split View")
    }

    private func presentShare(_ full: SharedSpaceDocument, title: String) {
        guard !isIncognito else {
            rootView.pageNotice.show("Sharing isn't available in a private window.", kind: .problem)
            return
        }
        commandBar.dismiss()
        // The reader refuses more than the limit, so a bigger Space is cut here and the card says so.
        let (document, dropped) = full.capped()
        guard document.tabCount > 0 else {
            rootView.pageNotice.show("There are no web pages to share here yet.", kind: .problem)
            return
        }
        let count = document.tabCount
        let card = ShareSpaceCard(title: title, summary: "\(document.name): \(count) link\(count == 1 ? "" : "s")"
                                  + (dropped > 0 ? " (the first \(SharedSpaceLimits.maxTabs); \(dropped) more left out)" : "")
                                  + ". Titles and addresses only, no passwords, history or page contents.")
        card.onAction = { [weak self] action in self?.performShare(action, document: document) }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        presentCard(card, .centered)
    }

    private func performShare(_ action: ShareSpaceCard.Action, document: SharedSpaceDocument) {
        switch action {
        case .links:
            let text = SharedSpaceExport.links(document)
            dismissOverlay()
            if SpaceSharing.copyLinks(text) {
                rootView.pageNotice.show("Copied \(document.tabCount) link\(document.tabCount == 1 ? "" : "s")", kind: .saved)
            }
        case .webPage:
            save(text: SharedSpaceExport.html(document), name: document.name, fileExtension: "html", type: .html)
        case .markdown:
            save(text: SharedSpaceExport.markdown(document), name: document.name, fileExtension: "md",
                 type: UTType(filenameExtension: "md") ?? .plainText)
        }
    }

    private func save(text: String, name: String, fileExtension: String, type: UTType) {
        let suggested = SpaceSharing.fileName(for: name)
        let finish: (URL?) -> Void = { [weak self] url in
            guard let self, let url else { return }
            self.dismissOverlay()
            Task { [weak self] in
                let failure: String? = await Task.detached {
                    do {
                        try Data(text.utf8).write(to: url, options: .atomic)
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }.value
                guard let self else { return }
                if let failure {
                    self.rootView.pageNotice.show("Couldn't save: \(failure)", kind: .problem)
                } else {
                    SpaceSharing.recordSaved(url)
                    self.rootView.pageNotice.show("Saved “\(url.lastPathComponent)”", kind: .saved)
                }
            }
        }
        if let responder = SpaceSharing.savePanelResponder {
            finish(responder(suggested, fileExtension))
            return
        }
        guard !isTesting, let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(suggested).\(fileExtension)"
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { response in
            finish(response == .OK ? panel.url : nil)
        }
    }

    // MARK: Import

    /// "Open Shared Space…": an Open panel for the exported .html file.
    func openSharedSpace() {
        guard !isIncognito else {
            rootView.pageNotice.show("Shared Spaces can't be added in a private window.", kind: .problem)
            return
        }
        commandBar.dismiss()
        if let responder = SpaceSharing.openPanelResponder {
            if let url = responder() { openSharedSpace(file: url) }
            return
        }
        guard !isTesting, let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a Space shared from Aere Browser."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.openSharedSpace(file: url)
        }
    }

    /// Reads `url` (off the main actor) and shows the preview card; any problem is a notice.
    @discardableResult
    func openSharedSpace(file url: URL) -> Bool {
        guard !isIncognito else {
            rootView.pageNotice.show("Shared Spaces can't be added in a private window.", kind: .problem)
            return false
        }
        Task { [weak self] in
            let result = await Task.detached { Result { try SharedSpaceCodec.read(file: url) } }.value
            guard let self else { return }
            switch result {
            case .success(let document): self.presentSharedPreview(document)
            case .failure(let error):
                let message = (error as? SharedSpaceError)?.message ?? SharedSpaceError.unreadable.message
                self.rootView.pageNotice.show(message, kind: .problem)
            }
        }
        return true
    }

    func presentSharedPreview(_ document: SharedSpaceDocument) {
        guard !isIncognito else { return }
        commandBar.dismiss()
        let card = SharedSpacePreviewCard(document: document)
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        card.onAdd = { [weak self] in
            self?.dismissOverlay()
            self?.addShared(document)
        }
        presentCard(card, .centered)
    }

    private func addShared(_ document: SharedSpaceDocument) {
        switch document.kind {
        case .space:
            guard let space = workspace.importSharedSpace(document, profileID: currentSpace.profileID) else { return }
            switchToSpace(space.id)
            rootView.pageNotice.show("Added Space “\(space.name)”", kind: .saved)
        case .folder:
            guard let folder = workspace.importSharedFolder(document, into: currentSpace) else { return }
            rootView.pageNotice.show("Added folder “\(folder.title)”", kind: .saved)
        case .split:
            let ids = workspace.importSharedSplit(document, into: currentSpace)
            if let first = ids.first {
                selectTab(id: first)
                rootView.pageNotice.show("Added a Split View of \(ids.count) tabs", kind: .saved)
            } else {
                rootView.pageNotice.show("A shared Split View needs at least two links.", kind: .problem)
            }
        }
    }

    // MARK: The offer over an open shared page

    /// Shows "Add as Space" while the selected tab shows a local .html file that is a shared-Space export.
    func updateSharedSpaceOffer(for tab: BrowserTabHandle?) {
        let offer = rootView.sharedSpaceOffer
        offer.onAdd = { [weak self, weak offer] in
            guard let url = offer?.fileURL else { return }
            self?.openSharedSpace(file: url)
        }
        offer.onDismiss = { [weak offer] in offer?.hide() }
        guard !isIncognito, let tab, !tab.state.isLoading, let url = tab.state.url, url.isFileURL,
              ["html", "htm"].contains(url.pathExtension.lowercased()) else {
            offer.hide()
            offer.forgetChecked()
            return
        }
        guard offer.checkedURL != url else { return }
        offer.checkedURL = url
        offer.hide()
        Task { [weak self] in
            let result = await Task.detached { Result { try SharedSpaceCodec.read(file: url) } }.value
            guard let self, case .success(let document) = result,
                  self.rootView.sharedSpaceOffer.checkedURL == url, self.selectedTab?.state.url == url else { return }
            let count = document.tabCount
            let noun = document.kind == .space ? "Space" : document.kind == .folder ? "folder" : "Split View"
            self.rootView.sharedSpaceOffer.show("This page is a shared \(noun) (\(count) link\(count == 1 ? "" : "s")).", file: url)
        }
    }
}
