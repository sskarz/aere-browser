//
//  ProjectSheet.swift
//  Aere Browser
//
//  (Agents redesign PR 3, 2026-12-14; simplified in Agent experience PR A, 2026-12-15) The New project sheet
//  (design.md "New project", mockup 07): only what a project is.
//    - Title "New project".
//    - One row: the icon button (44 pt, `aere.projectSheet.icon`; its popover has the 12 stamps in a 6 × 2 grid, the 6
//      inks and "Use a picture…") and the name field (`aere.projectSheet.name`, "Project name", focused). A new
//      project starts as the star in a random ink, so two don't look alike.
//    - Folders (optional): a drop zone "Drop folders here or Add folder…" (`aere.projectSheet.dropZone`,
//      `aere.projectSheet.addFolder`); each folder a row as in the Context tab, its own-copy choice in its `···`.
//    - Cancel (`aere.projectSheet.cancel`) and Create (`aere.projectSheet.create`, off until the name has a letter).
//    - (Your Machines, 2026-12-23) With other machines connected: "Where it lives", a tile for each (`aere.projectSheet.place.<n>`).
//      On another one the project gets a folder there (`RemoteFolderChoice`), and the sheet stays until that machine made it;
//      what it says against it stands above the buttons (`aere.projectSheet.problem`).
//  The coordinator's agent isn't picked here: it is the composer chip's agent at the first message (last used).
//  The same sheet edits a project from places with no page header ("Edit project").
//

import AereAgentKit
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
    /// (Your Machines) Another machine it is made on, in this folder there. `folders` is empty then.
    var machine: UUID?
    var remoteFolder: String?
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
    /// (Your Machines) Makes it on that machine, and answers why not.
    var makeThere: ((ProjectSheetResult, @escaping (String?) -> Void) -> Void)?
    private var observer: NSObjectProtocol?

    /// `asksWhere`: with other machines connected, on which it is made; `machine`: the one that is picked at first.
    init(mode: Mode, folders: [URL] = [], coordinator: AgentPaneAgentKind? = nil, focus: Focus = .name, asksWhere: Bool = false, machine: UUID? = nil) {
        self.mode = mode
        let start: ProjectSheetResult
        switch mode {
        case .new:
            let first = folders.first.map { ProjectSpaces.name(of: $0) } ?? ""
            // (PR A) The star, in a random ink.
            start = ProjectSheetResult(name: first, icon: .stamp(.star, ProjectStampColor.allCases.randomElement() ?? .red),
                                       folders: folders.map { AereProject.Folder(path: $0.path, mode: .inPlace, isGit: false) },
                                       coordinator: coordinator)
        case .edit(let project):
            start = ProjectSheetResult(name: project.name, icon: project.icon, folders: project.folders, coordinator: project.coordinator)
        }
        if case .new = mode {
            content = ProjectSheetView(title: "New project", button: "Create", value: start)
        } else {
            content = ProjectSheetView(title: "Edit project", button: "Save", value: start)
        }
        super.init()
        content.focus = focus
        content.onCancel = { [weak self] in self?.finish(nil) }
        content.onCreate = { [weak self] in
            guard let self else { return }
            let value = self.content.value
            guard value.machine != nil, let makeThere = self.makeThere else { return self.finish(value) }
            self.content.isMaking = true
            makeThere(value) { [weak self] problem in
                guard let self, self.done != nil else { return }
                self.content.isMaking = false
                if let problem { self.content.say(problem) } else { self.finish(value) }
            }
        }
        content.onAddFolder = { [weak self] in self?.pickFolders() }
        // Folders given at the start: find out which are git projects (their default is then "each thread its own copy").
        // Editing: folders are looked at again (one that became a git project can now get its own copy).
        switch mode {
        case .new: for folder in folders { content.checkGit(folder) }
        case .edit(let project): for folder in project.folders { content.checkGit(folder.url, blocksCreate: false) }
        }
        guard asksWhere, case .new = mode else { return }
        content.places = RemotePlaces.all
        if let machine { content.pick(place: machine) }
        observer = NotificationCenter.default.addObserver(forName: RemoteMachines.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.content.places = RemotePlaces.all }
        }
    }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    func begin(in window: NSWindow, done: @escaping (ProjectSheetResult?) -> Void) {
        self.done = done
        let size = content.fittingSize(width: ProjectSheetView.width)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .docModalWindow],
                            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = content
        panel.isReleasedWhenClosed = false
        self.panel = panel
        window.beginSheet(panel)
        panel.makeFirstResponder(content.focus == .name ? content.nameBox.field : nil)
        content.onPickPicture = { [weak panel] done in
            guard let panel else { return }
            let open = NSOpenPanel()
            open.allowedContentTypes = [.image]
            open.beginSheetModal(for: panel) { response in
                guard response == .OK, let url = open.url else { return }
                MainActor.assumeIsolated { done(url) }
            }
        }
    }

    private func finish(_ result: ProjectSheetResult?) {
        if let panel, let parent = panel.sheetParent { parent.endSheet(panel) }
        panel = nil
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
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
        open.directoryURL = AgentWorkplaceMemory.recentFolders.first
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
    /// "Use a picture…": the sheet's open panel (the controller shows it), then the picture's file.
    var onPickPicture: ((@escaping (URL) -> Void) -> Void)?
    var focus: ProjectSheetController.Focus = .name

    private(set) var value: ProjectSheetResult
    private let titleLabel: NSTextField
    let nameBox = ScribbleFieldBox(identifier: "aere.projectSheet.name", placeholder: "Project name")
    /// The 44 pt icon button; its popover holds the stamps, inks and "Use a picture…".
    let iconButton = ProjectSheetIconButton(frame: .zero)
    let iconPicker: ProjectIconPicker
    var stampButtons: [ProjectSheetChoiceView] { iconPicker.view.stampButtons }
    var colorButtons: [ProjectSheetChoiceView] { iconPicker.view.colorButtons }
    var pictureWell: ProjectSheetPictureWell { iconPicker.view.pictureWell }
    private let foldersLabel = ProjectSectionView.smallCaps("FOLDERS (OPTIONAL)")
    let dropZone = ProjectSheetDropZone(frame: .zero)
    var addFolderButton: ProjectTextLinkButton { dropZone.addButton }
    private(set) var folderRows: [ProjectFolderRowView] = []
    /// ⌫ on a folder takes it off the list.
    private let keyedFolders = KeyedItemList(markIdentifier: "aere.projectSheet.focusMark")
    /// (Nightly review B4) Folders just added whose git check hasn't answered: Create waits for them (a git project
    /// saved before the check would work in place instead of in its own copy).
    private(set) var gitChecksPending = Set<String>()
    let cancelButton: ScribbleNSButton
    let createButton: ScribbleNSButton
    /// (Your Machines) Where it can live; nobody is asked while there is only this Mac.
    var places: [RemotePlace] = [] { didSet { if places != oldValue { showPlaces() } } }
    private(set) var placeTiles: [RemotePlaceTile] = []
    private let placesLabel = ProjectSectionView.smallCaps("WHERE IT LIVES")
    private let remoteLabel = ProjectSectionView.smallCaps("FOLDER")
    private(set) var remoteChoice: RemoteFolderChoice?
    private let problemLabel = SettingsText.wrapping(ScribbleLabels.body("", size: 12.5, swatch: .warningText))
    /// What that machine said to the last try.
    private var refusal: String?
    /// It is being made on another machine.
    var isMaking = false { didSet { if isMaking != oldValue { refreshCreate(); relayout() } } }
    /// The name is the one of the folder that was picked: another folder brings its own.
    private var nameOfFolder: String?
    private let createTitle: String

    static let width: CGFloat = 480

    init(title: String, button: String, value: ProjectSheetResult) {
        self.value = value
        createTitle = button
        titleLabel = ScribbleLabels.body(title, size: 19, swatch: .ink, weight: .bold)
        cancelButton = .make("Cancel", identifier: "aere.projectSheet.cancel", target: nil, action: nil)
        createButton = .make(button, identifier: "aere.projectSheet.create", style: .primary, target: nil, action: nil)
        iconPicker = ProjectIconPicker(icon: value.icon)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 300))
        ScribbleLabels.identify(self, "aere.projectSheet", label: title)
        nameBox.field.stringValue = value.name
        nameBox.field.delegate = self
        iconButton.icon = value.icon
        iconButton.onPress = { [weak self] in
            guard let self else { return }
            self.iconPicker.show(relativeTo: self.iconButton)
        }
        iconPicker.onChange = { [weak self] icon in self?.setIcon(icon) }
        iconPicker.onPickPicture = { [weak self] in
            self?.onPickPicture? { url in self?.pictureWell.takeFile(url) }
        }
        dropZone.onAdd = { [weak self] in self?.onAddFolder?() }
        dropZone.onDrop = { [weak self] urls in urls.forEach { self?.addFolder($0) } }
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        createButton.target = self
        createButton.action = #selector(createPressed)
        createButton.keyEquivalent = "\r"
        ScribbleLabels.identify(problemLabel, "aere.projectSheet.problem")
        [titleLabel, iconButton, nameBox, placesLabel, foldersLabel, dropZone, remoteLabel, problemLabel, cancelButton, createButton].forEach(addSubview)
        for view in [placesLabel, remoteLabel, problemLabel] { view.isHidden = true }
        for folder in value.folders { appendRow(folder) }
        refreshCreate()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Where it lives

    private func showPlaces() {
        if places.count < 2 {
            placeTiles.forEach { $0.removeFromSuperview() }
            placeTiles = []
            if value.machine != nil { pick(place: nil) }
        } else if places.map(\.id) == placeTiles.map(\.place.id) {
            zip(placeTiles, places).forEach { $0.show($1) }
        } else {
            placeTiles.forEach { $0.removeFromSuperview() }
            placeTiles = places.enumerated().map { index, place in
                let tile = RemotePlaceTile(place, identifier: "aere.projectSheet.place.\(index)")
                tile.onPick = { [weak self] in self?.pick(place: place.id) }
                addSubview(tile)
                return tile
            }
            // The one that was picked was removed in Settings meanwhile.
            if let machine = value.machine, !places.contains(where: { $0.id == machine }) { pick(place: nil) }
        }
        placeTiles.forEach { $0.isChosen = $0.place.id == value.machine }
        refreshCreate()
        relayout()
    }

    private var place: RemotePlace? { value.machine.flatMap { id in places.first { $0.id == id } } }

    func pick(place id: UUID?) {
        guard !isMaking, id != value.machine else { return }
        value.machine = id
        value.remoteFolder = nil
        refusal = nil
        remoteChoice?.removeFromSuperview()
        remoteChoice = nil
        if let id, let place = places.first(where: { $0.id == id }) {
            remoteLabel.attributedStringValue = ProjectSectionView.smallCaps("FOLDER ON \(place.name.localizedUppercase)" + (place.needsFolder ? "" : " (OPTIONAL)")).attributedStringValue
            let choice = RemoteFolderChoice(machine: id)
            choice.onPick = { [weak self] folder in self?.took(folder) }
            choice.onResize = { [weak self] in self?.relayout() }
            addSubview(choice)
            remoteChoice = choice
            RemotePlaces.lookForAgents(on: id)
        }
        placeTiles.forEach { $0.isChosen = $0.place.id == id }
        refreshCreate()
        relayout(animated: true)
        guard !AereTheme.reduceMotion, window != nil else { return }
        for view in ([remoteChoice, folderRows.first, dropZone] as [NSView?]).compactMap({ $0 }) where !view.isHidden {
            view.alphaValue = 0
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; view.animator().alphaValue = 1 }
        }
    }

    private func took(_ folder: RemoteFolders.Folder?) {
        value.remoteFolder = folder?.path
        refusal = nil
        let typed = nameBox.field.stringValue.trimmingCharacters(in: .whitespaces)
        if let folder, typed.isEmpty || typed == nameOfFolder {
            let name = ProjectSpaces.name(of: URL(fileURLWithPath: folder.path))
            nameOfFolder = name
            setName(name)
        }
        refreshCreate()
        relayout()
    }

    /// Why it couldn't be made there.
    func say(_ problem: String) {
        refusal = problem
        refreshCreate()
        relayout()
        NSAccessibility.post(element: problemLabel, notification: .valueChanged)
    }

    // MARK: Changing

    func setName(_ name: String) {
        nameBox.field.stringValue = name
        value.name = name
        refreshCreate()
    }

    func pick(shape: ProjectStamp) { iconPicker.view.pick(shape: shape) }
    func pick(color: ProjectStampColor) { iconPicker.view.pick(color: color) }

    func setIcon(_ icon: ProjectIcon) {
        value.icon = icon
        iconButton.icon = icon
        if iconPicker.view.icon != icon { iconPicker.view.icon = icon }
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
            if index < self.folderRows.count { self.folderRows[index].apply(self.value.folders[index], missing: false) }
            self.relayout()
        }
    }

    func removeFolder(at index: Int) {
        guard value.folders.indices.contains(index) else { return }
        value.folders.remove(at: index)
        keyedFolders.update {
            folderRows.forEach { $0.removeFromSuperview() }
            folderRows = []
            for folder in value.folders { makeRow(folder) }
            return folderRows
        }
        relayout()
    }

    func setMode(_ mode: AereProject.Folder.Mode, at index: Int) {
        guard value.folders.indices.contains(index) else { return }
        value.folders[index].mode = value.folders[index].isGit ? mode : .inPlace
        folderRows[index].apply(value.folders[index], missing: false)
        relayout()
    }

    private func appendRow(_ folder: AereProject.Folder) {
        makeRow(folder)
        keyedFolders.update { folderRows }
    }

    private func makeRow(_ folder: AereProject.Folder) {
        let row = ProjectFolderRowView(identifier: "aere.projectSheet.folder.\(folderRows.count)", path: folder.path)
        row.inSheet = true
        row.apply(folder, missing: false)
        row.onDelete = { [weak self, weak row] in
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

    /// Create waits for a name with a letter in it (and for the git checks of folders just added).
    static func nameIsGood(_ name: String) -> Bool { name.contains { $0.isLetter } }

    private func refreshCreate() {
        let place = place
        let hasPlace = value.machine == nil || place.map { $0.problem == nil && (!$0.needsFolder || value.remoteFolder != nil) } == true
        createButton.isEnabled = Self.nameIsGood(value.name) && (value.machine != nil || gitChecksPending.isEmpty) && hasPlace && !isMaking
        createButton.title = isMaking ? "Creating\u{2026}" : createTitle
        problemLabel.stringValue = isMaking ? "" : place?.problem ?? refusal ?? ""
    }

    private func relayout(animated: Bool = false) {
        needsLayout = true
        guard let window, window.contentView === self else { return }
        let size = fittingSize(width: bounds.width)
        var frame = window.frame
        frame.origin.y += frame.height - size.height
        frame.size.height = size.height
        guard animated, window.isVisible, !AereTheme.reduceMotion else { return window.setFrame(frame, display: true, animate: false) }
        // What changes the sheet meanwhile, such as the folders of that machine, stops the movement halfway: it ends at the right height anyway.
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; window.animator().setFrame(frame, display: true) },
                                             completionHandler: { [weak self] in MainActor.assumeIsolated { self?.relayout() } })
    }

    func controlTextDidChange(_ obj: Notification) {
        value.name = nameBox.field.stringValue
        if refusal != nil { refusal = nil; relayout() }
        refreshCreate()
    }

    @objc private func cancelPressed() { onCancel?() }
    @objc private func createPressed() {
        value.name = nameBox.field.stringValue
        guard createButton.isEnabled else { return }
        refusal = nil
        onCreate?()
    }

    // MARK: Layout

    static let padding: CGFloat = 24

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
        set(titleLabel, NSRect(x: pad, y: y, width: inner, height: 26))
        y += 40
        set(iconButton, NSRect(x: pad, y: y, width: 44 + AereTheme.shadowOffset, height: 44 + AereTheme.shadowOffset))
        set(nameBox, NSRect(x: pad + 44 + 12, y: y + 1, width: inner - 56, height: 44))
        y += 44 + 22
        let isElsewhere = value.machine != nil
        if apply {
            placesLabel.isHidden = placeTiles.isEmpty
            remoteLabel.isHidden = !isElsewhere
            foldersLabel.isHidden = isElsewhere
            dropZone.isHidden = isElsewhere
            folderRows.forEach { $0.isHidden = isElsewhere }
            problemLabel.isHidden = problemLabel.stringValue.isEmpty
        }
        if !placeTiles.isEmpty {
            set(placesLabel, NSRect(x: pad, y: y, width: inner, height: 14))
            y += 22
            let columns = min(placeTiles.count, inner > 420 ? (placeTiles.count == 4 ? 2 : 3) : 2), gap: CGFloat = 8
            let tile = floor((inner - CGFloat(columns - 1) * gap) / CGFloat(columns))
            for (index, view) in placeTiles.enumerated() {
                set(view, NSRect(x: pad + CGFloat(index % columns) * (tile + gap), y: y + CGFloat(index / columns) * (RemotePlaceTile.height + gap), width: tile, height: RemotePlaceTile.height))
            }
            y += CGFloat((placeTiles.count + columns - 1) / columns) * (RemotePlaceTile.height + gap) - gap + 22
        }
        if let remoteChoice, isElsewhere {
            set(remoteLabel, NSRect(x: pad, y: y, width: inner, height: 14))
            y += 22
            let height = remoteChoice.height(forWidth: inner)
            set(remoteChoice, NSRect(x: pad, y: y, width: inner, height: height))
            y += height + 20
        } else {
            set(foldersLabel, NSRect(x: pad, y: y, width: inner, height: 14))
            y += 22
            for row in folderRows {
                let h = row.preferredHeight
                set(row, NSRect(x: pad - 6, y: y, width: inner + 12, height: h))
                y += h + 4
            }
            let zone: CGFloat = folderRows.isEmpty ? 64 : 44
            set(dropZone, NSRect(x: pad, y: y + (folderRows.isEmpty ? 0 : 4), width: inner, height: zone))
            y += zone + (folderRows.isEmpty ? 0 : 4) + 24
        }
        if !problemLabel.stringValue.isEmpty {
            let height = SettingsText.height(problemLabel, inner)
            set(problemLabel, NSRect(x: pad, y: y - 8, width: inner, height: height))
            y += height + 4
        }
        let buttonHeight: CGFloat = 32 + AereTheme.shadowOffset
        let createWidth = max(90, ceil(createButton.intrinsicContentSize.width))
        let cancelWidth = max(90, ceil(cancelButton.intrinsicContentSize.width))
        set(createButton, NSRect(x: width - pad - createWidth, y: y, width: createWidth, height: buttonHeight))
        set(cancelButton, NSRect(x: width - pad - createWidth - 12 - cancelWidth, y: y, width: cancelWidth, height: buttonHeight))
        y += buttonHeight + pad - 4
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
    }
}

/// The sheet's 44 pt icon button: the current stamp (or picture) in a card; a click opens the icon popover.
final class ProjectSheetIconButton: FlippedDrawnView {
    var onPress: (() -> Void)?
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            toolTip = isEnabled ? "Change the icon" : nil
            setAccessibilityRole(isEnabled ? .popUpButton : .image)
            setAccessibilityEnabled(isEnabled)
        }
    }
    var icon: ProjectIcon = .stamp(.star, .red) { didSet { if icon != oldValue { stamp.icon = icon } } }
    private let stamp = ProjectIconView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.projectSheet.icon", label: "Icon")
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        stamp.icon = icon
        stamp.setAccessibilityElement(false)
        addSubview(stamp)
        toolTip = "Change the icon"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isEnabled }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onPress?()
    }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
    /// (Tests) Presses it.
    func performClick(_ sender: Any?) { if isEnabled { onPress?() } }

    override func layout() {
        super.layout()
        let face = NSRect(x: 0, y: 0, width: bounds.width - AereTheme.shadowOffset, height: bounds.height - AereTheme.shadowOffset)
        stamp.frame = face.insetBy(dx: 9, dy: 9)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let face = NSRect(x: 1, y: 1, width: bounds.width - AereTheme.shadowOffset - 2, height: bounds.height - AereTheme.shadowOffset - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: 44, dark: AereTheme.Swatch.isDark(effectiveAppearance), radius: 9, offset: 2)
    }
}

/// "Drop folders here or Add folder…": a dashed zone; a folder dropped on it (or picked) is added.
final class ProjectSheetDropZone: FlippedDrawnView {
    var onAdd: (() -> Void)?
    var onDrop: (([URL]) -> Void)?
    private let label = ScribbleLabels.body("Drop folders here or", size: 12.5)
    let addButton = ProjectTextLinkButton(title: "Add folder…", identifier: "aere.projectSheet.addFolder")
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.projectSheet.dropZone", label: "Drop folders here")
        label.setAccessibilityElement(false)
        addButton.swatch = .accent
        addButton.onPress = { [weak self] in self?.onAdd?() }
        [label, addButton].forEach(addSubview)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func folders(_ sender: NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { AgentWorkplaceMemory.isFolder($0.path) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !folders(sender).isEmpty else { return [] }
        hovering = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { hovering = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hovering = false
        let urls = folders(sender)
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }

    override func layout() {
        super.layout()
        let lw = ceil(label.attributedStringValue.size().width) + 4
        let bw = addButton.preferredWidth
        let x = (bounds.width - lw - bw) / 2
        label.frame = NSRect(x: x, y: (bounds.height - 16) / 2, width: lw, height: 16)
        addButton.frame = NSRect(x: x + lw, y: (bounds.height - 22) / 2, width: bw, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 9, seed: 64, wobble: 0.4, outline: true).cgPath)
        ctx.setStrokeColor((hovering ? AereTheme.Swatch.accent : AereTheme.Swatch.inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(hovering ? AereTheme.line : 1.2)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.strokePath()
    }
}

/// The icon popover (New project's icon button, the project menu's "Change Icon…"): the 12 stamps in a 6 × 2 grid in
/// the chosen ink, the 6 inks, and "Use a picture…".
@MainActor
final class ProjectIconPicker: NSObject {
    let view: ProjectIconPickerView
    var onChange: ((ProjectIcon) -> Void)?
    /// "Use a picture…" (nil: the picker's own open panel).
    var onPickPicture: (() -> Void)?
    private(set) var popover: NSPopover?

    init(icon: ProjectIcon) {
        view = ProjectIconPickerView(icon: icon)
        super.init()
        view.onChange = { [weak self] icon in self?.onChange?(icon) }
        view.onUsePicture = { [weak self] in
            guard let self else { return }
            self.popover?.close()
            if let pick = self.onPickPicture { return pick() }
            let open = NSOpenPanel()
            open.allowedContentTypes = [.image]
            open.begin { response in
                guard response == .OK, let url = open.url else { return }
                MainActor.assumeIsolated { self.view.pictureWell.takeFile(url) }
            }
        }
    }

    func show(relativeTo anchor: NSView) {
        let controller = NSViewController()
        controller.view = view
        view.frame = NSRect(origin: .zero, size: view.preferredSize)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = view.preferredSize
        self.popover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }
}

final class ProjectIconPickerView: FlippedDrawnView {
    var onChange: ((ProjectIcon) -> Void)?
    var onUsePicture: (() -> Void)?
    var icon: ProjectIcon { didSet { if case .stamp(let shape, let color) = icon { lastShape = shape; lastColor = color }; refresh() } }
    private(set) var stampButtons: [ProjectSheetChoiceView] = []
    private(set) var colorButtons: [ProjectSheetChoiceView] = []
    /// Takes the picture "Use a picture…" picked (or one dropped on the popover).
    let pictureWell = ProjectSheetPictureWell()
    let usePictureButton = ProjectTextLinkButton(title: "Use a picture…", identifier: "aere.projectSheet.usePicture")
    private var lastColor: ProjectStampColor = .red
    private var lastShape: ProjectStamp = .star

    static let cell: CGFloat = 40
    static let gap: CGFloat = 10
    static let pad: CGFloat = 14

    init(icon: ProjectIcon) {
        self.icon = icon
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.projectSheet.iconPicker", label: "Icon")
        if case .stamp(let shape, let color) = icon {
            lastShape = shape
            lastColor = color
        }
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
        pictureWell.onPicture = { [weak self] icon in self?.choose(icon) }
        pictureWell.isHidden = true
        usePictureButton.onPress = { [weak self] in self?.onUsePicture?() }
        (stampButtons + colorButtons).forEach(addSubview)
        [pictureWell, usePictureButton].forEach(addSubview)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func pick(shape: ProjectStamp) {
        lastShape = shape
        choose(.stamp(shape, lastColor))
    }

    func pick(color: ProjectStampColor) {
        lastColor = color
        choose(.stamp(lastShape, color))
    }

    private func choose(_ icon: ProjectIcon) {
        self.icon = icon
        onChange?(icon)
    }

    private func refresh() {
        for (index, shape) in ProjectStamp.allCases.enumerated() {
            stampButtons[index].color = lastColor
            stampButtons[index].isChosen = icon == .stamp(shape, lastColor)
        }
        for (index, color) in ProjectStampColor.allCases.enumerated() {
            colorButtons[index].isChosen = { if case .stamp(_, let chosen) = icon { return chosen == color } else { return false } }()
        }
        pictureWell.isChosen = { if case .picture = icon { return true } else { return false } }()
    }

    var preferredSize: NSSize {
        let w = 2 * Self.pad + 6 * Self.cell + 5 * Self.gap
        let h = Self.pad + 2 * Self.cell + Self.gap + 14 + 26 + 12 + 1 + 10 + 22 + Self.pad
        return NSSize(width: w, height: h)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { pictureWell.draggingEntered(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { pictureWell.performDragOperation(sender) }

    override func layout() {
        super.layout()
        var y = Self.pad
        for (index, button) in stampButtons.enumerated() {
            let column = CGFloat(index % 6), row = CGFloat(index / 6)
            button.frame = NSRect(x: Self.pad + column * (Self.cell + Self.gap), y: y + row * (Self.cell + Self.gap),
                                  width: Self.cell, height: Self.cell)
        }
        y += 2 * Self.cell + Self.gap + 14
        for (index, button) in colorButtons.enumerated() {
            button.frame = NSRect(x: Self.pad + CGFloat(index) * (26 + 8), y: y, width: 26, height: 26)
        }
        y += 26 + 12
        divider = y
        y += 1 + 10
        usePictureButton.frame = NSRect(x: Self.pad - 4, y: y, width: usePictureButton.preferredWidth + 22, height: 22)
    }

    private var divider: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: Self.pad, y: divider + 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width - Self.pad, y: divider + 0.5))
        ctx.strokePath()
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
