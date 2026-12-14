//
//  ProjectSheet.swift
//  Aere Browser
//
//  (Agents redesign PR 3, 2026-12-14) The New project sheet (and the same sheet editing a project: "Rename and change
//  icon…", "Folders…"): a name, an icon (one of 12 stamps in one of 6 colours, or any picture dropped in), the folders
//  agents can work in (git folders: each thread its own copy, or right in it; plain folders: right in it), and the
//  coordinator agent. Only a name is required. Notebook style, light and dark.
//
//  Identifiers (tests): the sheet `aere.projectSheet`, name `aere.projectSheet.name`, stamps
//  `aere.projectSheet.stamp.<shape>`, colours `aere.projectSheet.color.<colour>`, the picture well
//  `aere.projectSheet.picture`, "+ Add folder" `aere.projectSheet.addFolder`, folder rows `aere.projectSheet.folder.<n>`
//  with `….mode` and `….remove`, the coordinator `aere.projectSheet.coordinator`, `aere.projectSheet.cancel` and
//  `aere.projectSheet.create`.
//

import AppKit
import Foundation
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// What the sheet hands back.
struct ProjectSheetResult: Equatable {
    var name: String
    var icon: ProjectIcon
    var folders: [AereProject.Folder]
    var coordinator: AgentPaneAgentKind?
}

@MainActor
final class ProjectSheetController: NSObject {
    enum Mode {
        case new
        case edit(AereProject)
    }

    enum Focus { case name, folders }

    /// (Tests) What "+ Add folder" picks (the panel isn't shown).
    static var testFolderPanelResult: [URL]?

    let mode: Mode
    let content: ProjectSheetView
    private var panel: NSPanel?
    private var done: ((ProjectSheetResult?) -> Void)?

    init(mode: Mode, folders: [URL] = [], coordinator: AgentPaneAgentKind? = nil, focus: Focus = .name) {
        self.mode = mode
        let start: ProjectSheetResult
        switch mode {
        case .new:
            let first = folders.first.map { ProjectSpaces.name(of: $0) } ?? ""
            let shapes = ProjectStamp.allCases
            let colors = ProjectStampColor.allCases
            let pick = AereTheme.seed(for: first.isEmpty ? UUID().uuidString : first)
            start = ProjectSheetResult(name: first,
                                       icon: .stamp(shapes[abs(pick) % shapes.count], colors[abs(pick / 7) % colors.count]),
                                       folders: folders.map { AereProject.Folder(path: $0.path, mode: .inPlace, isGit: false) },
                                       coordinator: coordinator)
        case .edit(let project):
            start = ProjectSheetResult(name: project.name, icon: project.icon, folders: project.folders, coordinator: project.coordinator)
        }
        if case .new = mode {
            content = ProjectSheetView(title: "New project", subtitle: "A name, an icon, and the folders agents may work in.",
                                       button: "Create project", value: start)
        } else {
            content = ProjectSheetView(title: "Edit project", subtitle: "Its name, its icon, and the folders agents may work in.",
                                       button: "Save", value: start)
        }
        super.init()
        content.focus = focus
        content.onCancel = { [weak self] in self?.finish(nil) }
        content.onCreate = { [weak self] in
            guard let self else { return }
            self.finish(self.content.value)
        }
        content.onAddFolder = { [weak self] in self?.pickFolders() }
        // Folders given at the start: find out which are git projects (their default is then "each thread its own copy").
        // Editing: folders are looked at again (one that became a git project can now get its own copy).
        switch mode {
        case .new: for folder in folders { content.checkGit(folder) }
        case .edit(let project): for folder in project.folders { content.checkGit(folder.url, blocksCreate: false) }
        }
    }

    func begin(in window: NSWindow, done: @escaping (ProjectSheetResult?) -> Void) {
        self.done = done
        let size = content.fittingSize(width: 520)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .docModalWindow],
                            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = content
        panel.isReleasedWhenClosed = false
        self.panel = panel
        window.beginSheet(panel)
        panel.makeFirstResponder(content.focus == .name ? content.nameBox.field : nil)
    }

    private func finish(_ result: ProjectSheetResult?) {
        if let panel, let parent = panel.sheetParent { parent.endSheet(panel) }
        panel = nil
        let done = self.done
        self.done = nil
        done?(result)
    }

    private func pickFolders() {
        if let picked = Self.testFolderPanelResult {
            picked.forEach { content.addFolder($0) }
            return
        }
        guard let window = panel ?? NSApp.keyWindow else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.canCreateDirectories = true
        open.prompt = "Add"
        open.message = "Pick the folders agents may work in."
        open.directoryURL = AgentWorkplaceMemory.folder
        open.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            let urls = open.urls
            MainActor.assumeIsolated { urls.forEach { self?.content.addFolder($0) } }
        }
    }
}

/// The sheet's face.
final class ProjectSheetView: FlippedDrawnView, NSTextFieldDelegate {
    var onCancel: (() -> Void)?
    var onCreate: (() -> Void)?
    var onAddFolder: (() -> Void)?
    var focus: ProjectSheetController.Focus = .name

    private(set) var value: ProjectSheetResult
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    let nameBox = ScribbleFieldBox(identifier: "aere.projectSheet.name", placeholder: "Project name")
    private let preview = ProjectIconView()
    private let nameLabel = ProjectSectionView.smallCaps("NAME")
    private let iconLabel = ProjectSectionView.smallCaps("ICON")
    private(set) var stampButtons: [ProjectSheetChoiceView] = []
    private(set) var colorButtons: [ProjectSheetChoiceView] = []
    let pictureWell = ProjectSheetPictureWell()
    private let foldersLabel = ProjectSectionView.smallCaps("FOLDERS AGENTS CAN WORK IN")
    let addFolderButton = NSButton(title: "", target: nil, action: nil)
    private(set) var folderRows: [ProjectSheetFolderRow] = []
    /// (Nightly review B4) Folders just added whose git check hasn't answered: Create waits for them (a git project
    /// saved before the check would work in place instead of in its own copy).
    private(set) var gitChecksPending = Set<String>()
    private let foldersNote = ScribbleLabels.body("No folders? Agents get an empty scratch folder for this project. You can add or remove folders any time.",
                                                  size: 11.5)
    private let coordinatorLabel = ProjectSectionView.smallCaps("COORDINATOR")
    let coordinatorButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let coordinatorNote = ScribbleLabels.body("The one you used last. Threads can use any agent.", size: 11.5)
    let cancelButton: ScribbleNSButton
    let createButton: ScribbleNSButton
    private var lastColor: ProjectStampColor = .ink
    private var lastShape: ProjectStamp = .star

    init(title: String, subtitle: String, button: String, value: ProjectSheetResult) {
        self.value = value
        titleLabel = ScribbleLabels.title(title, size: 21)
        subtitleLabel = ScribbleLabels.body(subtitle, size: 12.5)
        cancelButton = .make("Cancel", identifier: "aere.projectSheet.cancel", target: nil, action: nil)
        createButton = .make(button, identifier: "aere.projectSheet.create", style: .primary, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 600))
        ScribbleLabels.identify(self, "aere.projectSheet", label: title)
        if case .stamp(let shape, let color) = value.icon {
            lastShape = shape
            lastColor = color
        }
        nameBox.field.stringValue = value.name
        nameBox.field.delegate = self
        preview.icon = value.icon
        preview.seed = 3
        for shape in ProjectStamp.allCases {
            let choice = ProjectSheetChoiceView(kind: .stamp(shape), identifier: "aere.projectSheet.stamp.\(shape.rawValue)", label: shape.label)
            choice.onPick = { [weak self] in self?.pick(shape: shape) }
            stampButtons.append(choice)
        }
        for color in ProjectStampColor.allCases {
            let choice = ProjectSheetChoiceView(kind: .color(color), identifier: "aere.projectSheet.color.\(color.rawValue)", label: color.label)
            choice.onPick = { [weak self] in self?.pick(color: color) }
            colorButtons.append(choice)
        }
        pictureWell.onPicture = { [weak self] icon in self?.setIcon(icon) }
        addFolderButton.isBordered = false
        addFolderButton.attributedTitle = NSAttributedString(string: "+ Add folder", attributes: [
            .font: AereTheme.nsBodyFont(size: 12, weight: .semibold), .foregroundColor: AereTheme.Swatch.accent.nsColor,
        ])
        addFolderButton.target = self
        addFolderButton.action = #selector(addFolderPressed)
        ScribbleLabels.identify(addFolderButton, "aere.projectSheet.addFolder", label: "Add folder")
        foldersNote.maximumNumberOfLines = 2
        foldersNote.lineBreakMode = .byWordWrapping
        coordinatorButton.identifier = NSUserInterfaceItemIdentifier("aere.projectSheet.coordinator")
        coordinatorButton.setAccessibilityIdentifier("aere.projectSheet.coordinator")
        coordinatorButton.font = AereTheme.nsBodyFont(size: 12.5)
        coordinatorButton.target = self
        coordinatorButton.action = #selector(coordinatorPicked)
        fillCoordinators(ProjectSpaces.availableKinds)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        createButton.target = self
        createButton.action = #selector(createPressed)
        createButton.keyEquivalent = "\r"
        [titleLabel, subtitleLabel, nameLabel, preview, nameBox, iconLabel, pictureWell, foldersLabel, addFolderButton, foldersNote,
         coordinatorLabel, coordinatorButton, coordinatorNote, cancelButton, createButton].forEach(addSubview)
        (stampButtons + colorButtons).forEach(addSubview)
        for folder in value.folders { appendRow(folder) }
        refreshChoices()
        refreshCreate()
        Task { @MainActor [weak self] in
            _ = await ProjectSpaces.availableChoice(AgentThreadCommand.aliases.first?.kind ?? .claude)
            self?.fillCoordinators(ProjectSpaces.availableKinds)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Changing

    func setName(_ name: String) {
        nameBox.field.stringValue = name
        value.name = name
        refreshCreate()
    }

    func pick(shape: ProjectStamp) {
        lastShape = shape
        setIcon(.stamp(shape, lastColor))
    }

    func pick(color: ProjectStampColor) {
        lastColor = color
        setIcon(.stamp(lastShape, color))
    }

    func setIcon(_ icon: ProjectIcon) {
        value.icon = icon
        preview.icon = icon
        refreshChoices()
    }

    func addFolder(_ url: URL) {
        let url = url.standardizedFileURL
        guard AgentWorkplaceMemory.isFolder(url.path), !value.folders.contains(where: { $0.path == url.path }) else { return }
        let folder = AereProject.Folder(path: url.path, mode: .inPlace, isGit: false)
        value.folders.append(folder)
        appendRow(folder)
        if value.name.trimmingCharacters(in: .whitespaces).isEmpty { setName(ProjectSpaces.name(of: url)) }
        checkGit(url)
        relayout()
    }

    /// Finds out whether `folder` is a git project: then its default is "each thread its own copy". (Nightly review B4)
    /// It only ever upgrades: a check that fails (a timeout, git missing or refusing the folder) can't tell a plain
    /// folder from a git one, so a folder already known as git keeps its mode. `blocksCreate`: Create waits for it.
    func checkGit(_ folder: URL, blocksCreate: Bool = true) {
        let path = folder.standardizedFileURL.path
        if blocksCreate {
            gitChecksPending.insert(path)
            refreshCreate()
        }
        Task { @MainActor [weak self] in
            defer {
                if blocksCreate, let self {
                    self.gitChecksPending.remove(path)
                    self.refreshCreate()
                }
            }
            // A folder that isn't there now (an unplugged disk) keeps what it had.
            let present = await Task.detached { AgentWorkplaceMemory.isFolder(folder.path) }.value
            guard present else { return }
            var isGit = false
            if case .project = await AgentWorktrees.kind(of: folder) { isGit = true }
            guard let self, let index = self.value.folders.firstIndex(where: { $0.path == path }) else { return }
            guard isGit, !self.value.folders[index].isGit else { return }
            self.value.folders[index].isGit = true
            self.value.folders[index].mode = .ownCopy
            if index < self.folderRows.count { self.folderRows[index].apply(self.value.folders[index]) }
        }
    }

    func removeFolder(at index: Int) {
        guard value.folders.indices.contains(index) else { return }
        value.folders.remove(at: index)
        folderRows.forEach { $0.removeFromSuperview() }
        folderRows = []
        for folder in value.folders { appendRow(folder) }
        relayout()
    }

    func setMode(_ mode: AereProject.Folder.Mode, at index: Int) {
        guard value.folders.indices.contains(index) else { return }
        value.folders[index].mode = value.folders[index].isGit ? mode : .inPlace
        folderRows[index].apply(value.folders[index])
    }

    func setCoordinator(_ kind: AgentPaneAgentKind?) {
        value.coordinator = kind
        fillCoordinators(ProjectSpaces.availableKinds)
    }

    private func appendRow(_ folder: AereProject.Folder) {
        let index = folderRows.count
        let row = ProjectSheetFolderRow(index: index)
        row.apply(folder)
        row.onRemove = { [weak self, weak row] in
            guard let self, let row, let at = self.folderRows.firstIndex(where: { $0 === row }) else { return }
            self.removeFolder(at: at)
        }
        row.onMode = { [weak self, weak row] mode in
            guard let self, let row, let at = self.folderRows.firstIndex(where: { $0 === row }) else { return }
            self.setMode(mode, at: at)
        }
        addSubview(row)
        folderRows.append(row)
    }

    private func fillCoordinators(_ kinds: Set<AgentPaneAgentKind>?) {
        coordinatorButton.removeAllItems()
        var list = AgentThreadCommand.aliases.filter { kinds?.contains($0.kind) ?? true }
        if let chosen = value.coordinator, !list.contains(where: { $0.kind == chosen }),
           let alias = AgentThreadCommand.aliases.first(where: { $0.kind == chosen }) {
            list.insert(alias, at: 0)
        }
        for agent in list {
            coordinatorButton.addItem(withTitle: agent.name)
            coordinatorButton.lastItem?.representedObject = agent.kind.rawValue
            coordinatorButton.lastItem?.identifier = NSUserInterfaceItemIdentifier("aere.projectSheet.coordinator.\(agent.kind.rawValue)")
        }
        if list.isEmpty {
            coordinatorButton.addItem(withTitle: "No agent is ready yet")
            coordinatorButton.isEnabled = false
        } else {
            coordinatorButton.isEnabled = true
        }
        if value.coordinator == nil, let first = list.first { value.coordinator = first.kind }
        if let chosen = value.coordinator, let index = list.firstIndex(where: { $0.kind == chosen }) {
            coordinatorButton.selectItem(at: index)
        }
    }

    private func refreshChoices() {
        for (index, shape) in ProjectStamp.allCases.enumerated() {
            stampButtons[index].color = lastColor
            stampButtons[index].isChosen = value.icon == .stamp(shape, lastColor)
        }
        for (index, color) in ProjectStampColor.allCases.enumerated() {
            colorButtons[index].isChosen = { if case .stamp(_, let chosen) = value.icon { return chosen == color } else { return false } }()
        }
        pictureWell.isChosen = { if case .picture = value.icon { return true } else { return false } }()
    }

    private func refreshCreate() {
        createButton.isEnabled = !value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && gitChecksPending.isEmpty
    }

    private func relayout() {
        needsLayout = true
        guard let window, window.contentView === self else { return }
        let size = fittingSize(width: bounds.width)
        var frame = window.frame
        frame.origin.y += frame.height - size.height
        frame.size.height = size.height
        window.setFrame(frame, display: true, animate: false)
    }

    func controlTextDidChange(_ obj: Notification) {
        value.name = nameBox.field.stringValue
        refreshCreate()
    }

    @objc private func addFolderPressed() { onAddFolder?() }
    @objc private func cancelPressed() { onCancel?() }
    @objc private func createPressed() {
        value.name = nameBox.field.stringValue
        guard createButton.isEnabled else { return }
        onCreate?()
    }
    @objc private func coordinatorPicked() {
        guard let raw = coordinatorButton.selectedItem?.representedObject as? String else { return }
        value.coordinator = AgentPaneAgentKind(rawValue: raw)
    }

    // MARK: Layout

    static let padding: CGFloat = 26

    func fittingSize(width: CGFloat) -> NSSize {
        NSSize(width: width, height: layoutContent(width: width, apply: false))
    }

    override func layout() {
        super.layout()
        _ = layoutContent(width: bounds.width, apply: true)
    }

    @discardableResult
    private func layoutContent(width: CGFloat, apply: Bool) -> CGFloat {
        let pad = Self.padding
        let inner = width - 2 * pad
        var y: CGFloat = pad
        func set(_ view: NSView, _ rect: NSRect) { if apply { view.frame = rect } }
        set(titleLabel, NSRect(x: pad, y: y, width: inner, height: 28))
        y += 40
        set(subtitleLabel, NSRect(x: pad, y: y, width: inner, height: 18))
        y += 30
        set(nameLabel, NSRect(x: pad + 66, y: y, width: inner - 66, height: 14))
        y += 18
        set(preview, NSRect(x: pad, y: y - 14, width: 54, height: 54))
        set(nameBox, NSRect(x: pad + 66, y: y, width: inner - 66, height: 34))
        y += 48
        set(iconLabel, NSRect(x: pad, y: y, width: inner, height: 14))
        y += 20
        let cell: CGFloat = 36
        let gap: CGFloat = (inner - 6 * cell) / 5
        for (index, button) in stampButtons.enumerated() {
            let column = CGFloat(index % 6), row = CGFloat(index / 6)
            set(button, NSRect(x: pad + column * (cell + gap), y: y + row * (cell + 8), width: cell, height: cell))
        }
        y += 2 * (cell + 8) + 4
        let swatch: CGFloat = 24
        for (index, button) in colorButtons.enumerated() {
            set(button, NSRect(x: pad + CGFloat(index) * (swatch + 10), y: y, width: swatch, height: swatch))
        }
        let wellX = pad + 6 * (swatch + 10) + 8
        set(pictureWell, NSRect(x: wellX, y: y - 4, width: width - pad - wellX, height: 32))
        y += 44
        set(foldersLabel, NSRect(x: pad, y: y + 3, width: inner - 110, height: 14))
        set(addFolderButton, NSRect(x: width - pad - 100, y: y - 1, width: 100, height: 22))
        y += 24
        for row in folderRows {
            set(row, NSRect(x: pad, y: y, width: inner, height: ProjectSheetFolderRow.height))
            y += ProjectSheetFolderRow.height + 4
        }
        set(foldersNote, NSRect(x: pad, y: y + 2, width: inner, height: 32))
        y += 44
        set(coordinatorLabel, NSRect(x: pad, y: y + 6, width: 100, height: 14))
        set(coordinatorButton, NSRect(x: pad + 104, y: y, width: 170, height: 26))
        y += 30
        set(coordinatorNote, NSRect(x: pad + 104, y: y, width: inner - 104, height: 16))
        y += 34
        let buttonHeight: CGFloat = 32 + AereTheme.shadowOffset
        let createWidth = max(120, ceil(createButton.intrinsicContentSize.width))
        let cancelWidth = max(90, ceil(cancelButton.intrinsicContentSize.width))
        set(createButton, NSRect(x: width - pad - createWidth, y: y, width: createWidth, height: buttonHeight))
        set(cancelButton, NSRect(x: width - pad - createWidth - 12 - cancelWidth, y: y, width: cancelWidth, height: buttonHeight))
        y += buttonHeight + pad
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame.offsetBy(dx: 0, dy: 4), textWidth: titleLabel.intrinsicContentSize.width,
                                          seed: 11, dark: dark)
    }
}

/// One stamp or colour to pick.
final class ProjectSheetChoiceView: FlippedDrawnView {
    enum Kind {
        case stamp(ProjectStamp)
        case color(ProjectStampColor)
    }

    let kind: Kind
    var onPick: (() -> Void)?
    var isChosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(isChosen ? "chosen" : "")
        }
    }
    var color: ProjectStampColor = .ink { didSet { needsDisplay = true } }
    private let seed: Int

    init(kind: Kind, identifier: String, label: String) {
        self.kind = kind
        seed = AereTheme.seed(for: identifier)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onPick?()
    }
    override func accessibilityPerformPress() -> Bool {
        onPick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        switch kind {
        case .stamp(let shape):
            ProjectStampPainter.draw(.stamp(shape, color), in: bounds.insetBy(dx: 3, dy: 3), ctx: ctx, dark: dark, seed: seed)
        case .color(let color):
            let dot = bounds.insetBy(dx: 4, dy: 4)
            ctx.addPath(ScribblePen.loop(in: dot, seed: seed, extraTurn: 0.05, tilt: 0, drift: 0, wobble: 0.02).cgPath)
            ctx.setFillColor(color.swatch.cgColor(dark: dark))
            ctx.fillPath()
        }
        if isChosen {
            ctx.addPath(ScribblePen.loop(in: bounds.insetBy(dx: 0.5, dy: 0.5), seed: seed &+ 3).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

/// "or drop in any picture": takes an image dragged in (or picked with a click).
final class ProjectSheetPictureWell: FlippedDrawnView {
    var onPicture: ((ProjectIcon) -> Void)?
    var isChosen = false { didSet { needsDisplay = true } }
    private let label = ScribbleLabels.body("or drop in any picture", size: 12)
    private var hovering = false { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.projectSheet.picture", label: "Drop in a picture")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.alignment = .center
        addSubview(label)
        registerForDraggedTypes([.fileURL, .tiff, .png])
        toolTip = "Drop a picture here, or click to pick one"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Takes `image` as the project's icon (tests, drops, the picker).
    func take(_ image: NSImage) {
        guard let icon = ProjectIcon.picture(from: image) else { return }
        onPicture?(icon)
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 6, y: (bounds.height - 16) / 2, width: bounds.width - 12, height: 16)
    }

    // (PR 3 review) Nothing is decoded while dragging over; a dropped picture is read as a small thumbnail (never the
    // whole image), off the main thread, and files over 64 MB are refused.
    static let maxPictureBytes = 64 * 1024 * 1024

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let board = sender.draggingPasteboard
        let images = board.canReadObject(forClasses: [NSURL.self],
                                         options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]])
            || board.canReadItem(withDataConformingToTypes: [UTType.png.identifier, UTType.tiff.identifier])
        guard images else { return [] }
        hovering = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { hovering = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hovering = false
        let board = sender.draggingPasteboard
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            takeFile(url)
            return true
        }
        guard let data = board.data(forType: .png) ?? board.data(forType: .tiff), data.count <= Self.maxPictureBytes else { return false }
        Task { @MainActor [weak self] in
            let png = await Task.detached(priority: .userInitiated) { ProjectIcon.thumbnailPNG(data: data) }.value
            if let png { self?.onPicture?(.picture(png)) }
        }
        return true
    }

    /// Takes the picture in `url` (a thumbnail of it, made off the main thread).
    func takeFile(_ url: URL) {
        Task { @MainActor [weak self] in
            let png = await Task.detached(priority: .userInitiated) { () -> Data? in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size > 0, size <= ProjectSheetPictureWell.maxPictureBytes else { return nil }
                return ProjectIcon.thumbnailPNG(url: url)
            }.value
            if let png { self?.onPicture?(.picture(png)) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let window else { return }
        let open = NSOpenPanel()
        open.allowedContentTypes = [.image]
        open.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = open.url else { return }
            MainActor.assumeIsolated { self?.takeFile(url) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = bounds.insetBy(dx: 1, dy: 1)
        let path = ScribblePen.roughRoundedRect(face, radius: 8, seed: 21, wobble: 0.4, outline: true).cgPath
        ctx.addPath(path)
        ctx.setStrokeColor((isChosen || hovering ? AereTheme.Swatch.accent : AereTheme.Swatch.inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(isChosen ? AereTheme.line : 1.2)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.strokePath()
    }
}

/// One folder of the sheet: its name, "parent path · git / plain folder", how threads work in it, and ×.
final class ProjectSheetFolderRow: FlippedDrawnView {
    static let height: CGFloat = 46

    var onRemove: (() -> Void)?
    var onMode: ((AereProject.Folder.Mode) -> Void)?
    private let nameLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private let pathLabel = ScribbleLabels.body("", size: 11)
    let modeButton = NSPopUpButton(frame: .zero, pullsDown: false)
    let removeButton = ScribbleIconButton(glyph: .close, identifier: "", label: "Remove folder")
    private let index: Int

    init(index: Int) {
        self.index = index
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.projectSheet.folder.\(index)", label: "Folder")
        nameLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.lineBreakMode = .byTruncatingMiddle
        modeButton.font = AereTheme.nsBodyFont(size: 12)
        modeButton.identifier = NSUserInterfaceItemIdentifier("aere.projectSheet.folder.\(index).mode")
        modeButton.setAccessibilityIdentifier("aere.projectSheet.folder.\(index).mode")
        modeButton.target = self
        modeButton.action = #selector(modePicked)
        ScribbleLabels.identify(removeButton, "aere.projectSheet.folder.\(index).remove", label: "Remove folder")
        removeButton.target = self
        removeButton.action = #selector(removePressed)
        [nameLabel, pathLabel, modeButton, removeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ folder: AereProject.Folder) {
        nameLabel.stringValue = folder.name
        let parent = ProjectSpaces.shortPath(folder.url.deletingLastPathComponent())
        pathLabel.stringValue = "\(parent) · " + (folder.isGit ? "git" : "plain folder")
        modeButton.removeAllItems()
        if folder.isGit {
            modeButton.addItems(withTitles: ["Each thread gets its own copy", "Work right in it"])
            modeButton.selectItem(at: folder.mode == .ownCopy ? 0 : 1)
            modeButton.isEnabled = true
        } else {
            modeButton.addItem(withTitle: "Work right in it")
            modeButton.isEnabled = false
        }
        setAccessibilityValue(folder.mode.rawValue)
        toolTip = folder.path
    }

    @objc private func modePicked() { onMode?(modeButton.indexOfSelectedItem == 0 && modeButton.numberOfItems > 1 ? .ownCopy : .inPlace) }
    @objc private func removePressed() { onRemove?() }

    override func layout() {
        super.layout()
        let right = bounds.width - 30
        removeButton.frame = NSRect(x: right + 4, y: (bounds.height - 26) / 2, width: 26, height: 26)
        modeButton.frame = NSRect(x: right - 214, y: (bounds.height - 26) / 2, width: 210, height: 26)
        nameLabel.frame = NSRect(x: 12, y: 6, width: right - 230, height: 17)
        pathLabel.frame = NSRect(x: 12, y: 24, width: right - 230, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1), seed: AereTheme.seed(for: "folder\(index)"), dark: dark,
                                     radius: 8, offset: 0, face: .paper, lineWidth: AereTheme.hairline, wobble: 0.4)
    }
}

extension ProjectIcon {
    /// (PR 3 review) A PNG thumbnail (at most 128 px a side) read straight from the file or data, without decoding the
    /// whole picture.
    nonisolated static func thumbnailPNG(url: URL) -> Data? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(thumbnailPNG(source:))
    }

    nonisolated static func thumbnailPNG(data: Data) -> Data? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(thumbnailPNG(source:))
    }

    private nonisolated static func thumbnailPNG(source: CGImageSource) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 128,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
