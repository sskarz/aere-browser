//
//  ProjectArtifactSpecSection.swift
//  Aere Browser
//
//  (Artifact standards Phase 2) Minimal, calm editor for a project's optional Artifact Spec
//  in Project Settings → Artifacts (`artifact-spec.json` in Project Kit, with read-only
//  `.aere/artifacts.json` repo fallback). Almost no explaining text per `taste.md`.
//

import AppKit

/// Per-project Artifact Spec editor embedded inside `ProjectSettingsCard`.
final class ProjectArtifactSpecSection: FlippedDrawnView {
    private var projectID: UUID?
    private var isReadOnly = false
    private var spec = ArtifactProjectSpec()
    private var source: ArtifactSpecSource = .none
    private var saveFailed = false
    private var selectedKind: ArtifactSpecKind = .design

    private let kindMenu = ScribbleMenuButton.popUp(identifier: "aere.projectSettings.artifacts.kindMenu", title: "Design", label: "Artifact kind")
    private let baseMenu = ScribbleMenuButton.popUp(identifier: "aere.projectSettings.artifacts.baseMenu", title: "None", label: "Base artifact")
    private let overrideToggle = ScribbleToggle(identifier: "aere.projectSettings.artifacts.requireOverride", label: "Require override reason")
    private let sourceNote = SettingsText.note("")

    private let surfacesEditor = SpecTagChipsBlock(title: "Surfaces", identifier: "aere.projectSettings.artifacts.surfaces")
    private let modesEditor = SpecTagChipsBlock(title: "Modes", identifier: "aere.projectSettings.artifacts.modes")
    private let statesEditor = SpecTagChipsBlock(title: "States", identifier: "aere.projectSettings.artifacts.states")
    private let sectionsEditor = SpecTagChipsBlock(title: "Sections", identifier: "aere.projectSettings.artifacts.sections")

    private let coreGroup = SettingsGroupView([])
    private let checklistGroup = SettingsGroupView("Expected", [])
    private let form = SettingsFormView()

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        kindMenu.menuProvider = { [weak self] in self?.buildKindMenu() ?? NSMenu() }
        baseMenu.menuProvider = { [weak self] in self?.buildBaseMenu() ?? NSMenu() }
        overrideToggle.look = .onOff
        overrideToggle.target = self
        overrideToggle.action = #selector(overrideSwitched)

        let baseRow = SettingsRowView(rowID: "aere.projectSettings.artifacts.base", label: "Base artifact", controls: [baseMenu])
        let overrideRow = SettingsRowView(rowID: "aere.projectSettings.artifacts.requireOverride", label: "Require override reason", controls: [overrideToggle])
        let kindControlRow = SettingsRowView(rowID: "aere.projectSettings.artifacts.kind", label: "Kind", notes: [sourceNote], controls: [kindMenu])
        coreGroup.setBlocks([kindControlRow, baseRow, overrideRow])

        surfacesEditor.onChange = { [weak self] items in self?.updateCurrent { $0.surfaces = items } }
        modesEditor.onChange = { [weak self] items in self?.updateCurrent { $0.modes = items } }
        statesEditor.onChange = { [weak self] items in self?.updateCurrent { $0.states = items } }
        sectionsEditor.onChange = { [weak self] items in self?.updateCurrent { $0.sections = items } }

        form.setGroups([coreGroup, checklistGroup])
        addSubview(form)
        refreshUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(projectID: UUID?, isReadOnly: Bool) {
        self.projectID = projectID
        self.isReadOnly = isReadOnly
        saveFailed = false
        if let projectID {
            let loaded = ArtifactSpecStore.load(for: projectID)
            spec = loaded.spec
            source = loaded.source
        } else {
            spec = ArtifactProjectSpec()
            source = .none
        }
        refreshUI()
    }

    func pageHeight(forWidth width: CGFloat) -> CGFloat? { form.pageHeight(forWidth: width) }

    override func layout() {
        super.layout()
        form.frame = bounds
    }

    private var currentSpec: ArtifactKindSpec {
        spec[selectedKind] ?? ArtifactKindSpec()
    }

    private func updateCurrent(_ mutate: (inout ArtifactKindSpec) -> Void) {
        guard let projectID, !isReadOnly else { return }
        var candidate = spec
        var current = candidate[selectedKind] ?? ArtifactKindSpec()
        mutate(&current)
        candidate[selectedKind] = current
        guard ArtifactSpecStore.save(candidate, for: projectID) else {
            saveFailed = true
            refreshUI()
            return
        }
        saveFailed = false
        // Reload active state so clearing the last local override immediately reflects any repo fallback.
        let reloaded = ArtifactSpecStore.load(for: projectID)
        spec = reloaded.spec
        source = reloaded.source
        refreshUI()
    }

    @objc private func overrideSwitched() {
        let next: ArtifactKindSpec.Mode = overrideToggle.isOn ? .requireOverride : .factual
        updateCurrent { $0.mode = next }
    }

    private func buildKindMenu() -> NSMenu {
        let menu = NSMenu()
        for kind in ArtifactSpecKind.allCases {
            menu.addAction(kind.label, "aere.projectSettings.artifacts.kind.\(kind.rawValue)") { [weak self] in
                guard let self else { return }
                self.selectedKind = kind
                self.refreshUI()
            }.state = kind == selectedKind ? .on : .off
        }
        return menu
    }

    private func buildBaseMenu() -> NSMenu {
        let menu = NSMenu()
        let current = currentSpec.base
        menu.addAction("None", "aere.projectSettings.artifacts.base.none") { [weak self] in
            self?.updateCurrent { $0.base = nil }
        }.state = current == nil ? .on : .off

        guard let projectID, let profileID = AereProjects.project(projectID)?.profileID else { return menu }
        let items = AereArtifacts.list(projectID: projectID, profileID: profileID)
            .filter { $0.kind == selectedKind.artifactKind }
        if !items.isEmpty {
            menu.addItem(.separator())
            for item in items {
                let prefix = item.pinned ? "★ " : ""
                menu.addAction("\(prefix)\(item.handle) · \(item.title)", "aere.projectSettings.artifacts.base.\(item.handle)") { [weak self] in
                    self?.updateCurrent { $0.base = item.handle }
                }.state = current == item.handle ? .on : .off
            }
        }
        return menu
    }

    private func refreshUI() {
        let current = currentSpec
        kindMenu.title = selectedKind.label
        kindMenu.button.isEnabled = true

        if let base = current.base, let projectID, let profileID = AereProjects.project(projectID)?.profileID,
           let artifact = AereArtifacts.artifact(named: base, projectID: projectID, profileID: profileID) {
            baseMenu.title = "\(artifact.handle) · \(artifact.title)"
        } else if let base = current.base {
            baseMenu.title = base
        } else {
            baseMenu.title = "None"
        }
        baseMenu.button.isEnabled = !isReadOnly

        overrideToggle.isOn = current.mode == .requireOverride
        overrideToggle.isEnabled = !isReadOnly

        if saveFailed {
            sourceNote.stringValue = "Couldn't save spec."
            sourceNote.isHidden = false
        } else if source == .repoFallback {
            sourceNote.stringValue = "From \(ArtifactSpecStore.repoRelativePath)"
            sourceNote.isHidden = false
        } else {
            sourceNote.stringValue = ""
            sourceNote.isHidden = true
        }

        if selectedKind.usesVisualGroups {
            surfacesEditor.show(current.surfaces, isReadOnly: isReadOnly)
            modesEditor.show(current.modes, isReadOnly: isReadOnly)
            statesEditor.show(current.states, isReadOnly: isReadOnly)
            checklistGroup.setBlocks([surfacesEditor, modesEditor, statesEditor])
        } else {
            sectionsEditor.show(current.sections, isReadOnly: isReadOnly)
            checklistGroup.setBlocks([sectionsEditor])
        }
        for group in form.groups {
            for block in group.blocks { block.needsLayout = true }
            group.needsLayout = true
        }
        form.needsLayout = true
        needsLayout = true
        superview?.needsLayout = true
    }
}

/// Compact tag-chip editor row: clean removable chips + inline add field (Return adds, Backspace removes last).
final class SpecTagChipsBlock: FlippedDrawnView, SettingsMeasured, NSTextFieldDelegate {
    private let heading: NSTextField
    private let inputBox: ScribbleFieldBox
    private var chips: [SpecChipView] = []
    private var items: [String] = []
    private var isReadOnly = false
    var onChange: (([String]) -> Void)?

    init(title: String, identifier: String) {
        heading = ScribbleLabels.body(title, size: 13.5, swatch: .ink, weight: .medium)
        inputBox = ScribbleFieldBox(identifier: "\(identifier).add", placeholder: "Add \(title.lowercased().dropLast())…")
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(false)
        inputBox.field.delegate = self
        addSubview(heading)
        addSubview(inputBox)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ items: [String], isReadOnly: Bool) {
        self.items = items
        self.isReadOnly = isReadOnly
        chips.forEach { $0.removeFromSuperview() }
        chips = items.enumerated().map { index, name in
            let chip = SpecChipView(title: name, isReadOnly: isReadOnly)
            chip.onRemove = { [weak self] in
                guard let self, !self.isReadOnly, self.items.indices.contains(index) else { return }
                var next = self.items
                next.remove(at: index)
                self.onChange?(next)
            }
            addSubview(chip)
            return chip
        }
        inputBox.isHidden = isReadOnly
        inputBox.field.isEditable = !isReadOnly
        needsLayout = true
        settingsHeightChanged()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let cleaned = ArtifactKindSpec.cleanItem(inputBox.field.stringValue)
            inputBox.field.stringValue = ""
            guard !cleaned.isEmpty, !items.contains(where: { $0.lowercased() == cleaned.lowercased() }) else { return true }
            var next = items
            next.append(cleaned)
            onChange?(ArtifactKindSpec.cleanList(next))
            return true
        }
        if commandSelector == #selector(NSResponder.deleteBackward(_:)), inputBox.field.stringValue.isEmpty, !items.isEmpty {
            var next = items
            next.removeLast()
            onChange?(next)
            return true
        }
        return false
    }

    private func layoutChips(width: CGFloat) -> CGFloat {
        let inset = SettingsMetrics.rowInset
        let maxX = max(inset + 80, width - inset)
        var x = inset
        var y: CGFloat = 34
        let chipHeight: CGFloat = 24
        let gap: CGFloat = 6
        for chip in chips {
            let chipWidth = min(maxX - inset, chip.preferredWidth)
            if x > inset && x + chipWidth > maxX {
                x = inset
                y += chipHeight + gap
            }
            chip.frame = NSRect(x: x, y: y, width: chipWidth, height: chipHeight)
            x += chipWidth + gap
        }
        if !chips.isEmpty { y += chipHeight + 8 }
        if !inputBox.isHidden {
            let fieldWidth = min(220, maxX - inset)
            inputBox.frame = NSRect(x: inset, y: y, width: fieldWidth, height: 28)
            y += 38
        }
        return max(44, y + 4)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        layoutChips(width: width)
    }

    override func layout() {
        super.layout()
        let inset = SettingsMetrics.rowInset
        heading.frame = NSRect(x: inset, y: 10, width: max(0, bounds.width - 2 * inset), height: 18)
        _ = layoutChips(width: bounds.width)
    }
}

private final class SpecChipView: FlippedDrawnView {
    private let label: NSTextField
    private let removeButton = NSButton(title: "×", target: nil, action: nil)
    private let isReadOnly: Bool
    var onRemove: (() -> Void)?

    init(title: String, isReadOnly: Bool) {
        self.isReadOnly = isReadOnly
        label = ScribbleLabels.body(title, size: 12, swatch: .ink, weight: .medium)
        super.init(frame: .zero)
        setAccessibilityElement(false)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        if !isReadOnly {
            removeButton.isBordered = false
            removeButton.font = AereTheme.nsBodyFont(size: 13, weight: .medium)
            removeButton.contentTintColor = AereTheme.Swatch.inkSecondary.nsColor
            removeButton.target = self
            removeButton.action = #selector(removed)
            removeButton.setAccessibilityLabel("Remove \(title)")
            addSubview(removeButton)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var preferredWidth: CGFloat {
        ceil(label.attributedStringValue.size().width) + (isReadOnly ? 18 : 34)
    }

    @objc private func removed() { onRemove?() }

    override func layout() {
        super.layout()
        let h = ceil(label.fittingSize.height)
        label.frame = NSRect(x: 9, y: (bounds.height - h) / 2, width: max(0, bounds.width - (isReadOnly ? 18 : 32)), height: h)
        if !isReadOnly {
            removeButton.frame = NSRect(x: bounds.width - 21, y: 2, width: 18, height: bounds.height - 4)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pill = CGPath(roundedRect: box, cornerWidth: box.height / 2, cornerHeight: box.height / 2, transform: nil)
        ScribbleFlat.fill(ctx, pill, .field, dark: dark)
        ScribbleFlat.stroke(ctx, pill, .inkFaint, width: 1, dark: dark)
    }
}
