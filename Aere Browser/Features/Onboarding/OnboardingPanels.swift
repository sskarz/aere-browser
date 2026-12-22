//
//  OnboardingPanels.swift
//  Aere Browser
//
//  (M8) The two interactive scenes' AppKit panels, laid over the canvas below their typed titles:
//
//    Import     the browsers found on this Mac (tiles), Import / profile picker / "Import a bookmarks file…",
//               the progress-and-summary status, the Full Disk Access card, and the privacy note.
//    Customize  first Space name and colour, profile name, search engine, content blocking, Reduce Motion,
//               "Make Aere your default browser", and a live preview.
//
//  The panels only show state and report choices through closures; OnboardingWindowController applies them
//  (through Workspace and AereSettings) and feeds the new state back.
//

import AppKit
import Foundation
import SwiftUI

// MARK: - Import

final class OnboardingImportPanel: NSView {
    var onImport: ((DetectedBrowser, String?) -> Void)?
    var onImportFile: (() -> Void)?
    var onOpenPrivacySettings: (() -> Void)?

    private(set) var browsers: [DetectedBrowser] = []
    private(set) var tiles: [OnboardingBrowserTile] = []
    private(set) var chosen: BrowserKind?
    /// The profile chosen per browser (Chromium / Firefox profile folder); nil = the browser's first profile.
    private var chosenProfiles: [BrowserKind: String] = [:]

    private(set) var importButton: OnboardingButton!
    private(set) var fileButton: OnboardingButton!
    let profilePicker = ScribbleMenuButton(identifier: "aere.onboarding.importProfilePicker", title: "Profile")
    let status = OnboardingImportStatusView(frame: .zero)
    private(set) var permissionCard: OnboardingNoticeCard!
    private let emptyNote = ScribbleLabels.body("", size: 14, swatch: .inkSecondary, weight: .medium)
    private let searchingNote = ScribbleLabels.body("Looking for other browsers on this Mac…", size: 14,
                                                    swatch: .inkSecondary, weight: .medium)
    private let privacyNote = ScribbleLabels.body(
        "Passwords, cookies and credit cards are never imported here. You can bring passwords in later from a CSV file "
            + "(Tools ▸ Import Passwords…).",
        size: 12, swatch: .inkSecondary)
    private var hasDetected = false

    var isBusy = false {
        didSet {
            importButton.isEnabled = !isBusy && chosen != nil
            fileButton.isEnabled = !isBusy
            profilePicker.button.isEnabled = !isBusy
            for tile in tiles { tile.isEnabled = !isBusy }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.onboarding.importPanel", label: "Import")
        importButton = OnboardingButton.labelled("Import", identifier: "aere.onboarding.importButton", style: .primary,
                                             target: self, action: #selector(importChosen))
        fileButton = OnboardingButton.labelled("Import a bookmarks file…", identifier: "aere.onboarding.importFileButton",
                                           target: self, action: #selector(importFile))
        let openSettings = OnboardingButton.labelled("Open Privacy Settings",
                                                 identifier: "aere.onboarding.openPrivacySettingsButton", style: .primary,
                                                 target: self, action: #selector(openPrivacySettings))
        let retry = OnboardingButton.labelled("Try Again", identifier: "aere.onboarding.retryImportButton", target: self,
                                          action: #selector(importChosen))
        permissionCard = OnboardingNoticeCard(
            identifier: "aere.onboarding.fullDiskAccessCard", title: "Safari needs your permission",
            message: "macOS keeps Safari's bookmarks and history private. Give Aere Full Disk Access in System Settings › Privacy & Security, then try again.",
            buttons: [openSettings, retry])
        permissionCard.isHidden = true
        ScribbleLabels.identify(privacyNote, "aere.onboarding.privacyNote", label: privacyNote.stringValue)
        ScribbleLabels.identify(emptyNote, "aere.onboarding.noBrowsersNote")
        for label in [privacyNote, emptyNote, searchingNote] {
            label.alignment = .center
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
        }
        emptyNote.isHidden = true
        profilePicker.isHidden = true
        profilePicker.menuProvider = { [weak self] in self?.profileMenu() ?? NSMenu() }
        for view in [importButton!, profilePicker, fileButton!, status, permissionCard!, privacyNote, emptyNote, searchingNote]
            as [NSView] { addSubview(view) }
        importButton.isEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    // MARK: State

    func setBrowsers(_ browsers: [DetectedBrowser], icons: [BrowserKind: NSImage]) {
        hasDetected = true
        searchingNote.isHidden = true
        self.browsers = browsers
        tiles.forEach { $0.removeFromSuperview() }
        tiles = browsers.map { browser in
            let tile = OnboardingBrowserTile(browser: browser, icon: icons[browser.kind], target: self,
                                             action: #selector(tileClicked(_:)))
            addSubview(tile)
            return tile
        }
        emptyNote.isHidden = !browsers.isEmpty
        emptyNote.stringValue = "Aere didn't find another browser to import from on this Mac. If you exported your bookmarks to a file, import that instead."
        importButton.isHidden = browsers.isEmpty
        choose(browsers.first?.kind)
        needsLayout = true
    }

    func choose(_ kind: BrowserKind?) {
        chosen = kind
        for tile in tiles { tile.isChosen = tile.browser.kind == kind }
        importButton.isEnabled = !isBusy && kind != nil
        if let kind, let browser = browsers.first(where: { $0.kind == kind }) {
            importButton.title = "Import from \(kind.displayName)"
            importButton.setAccessibilityLabel(importButton.title)
            profilePicker.isHidden = browser.profiles.count < 2
            let profileID = chosenProfiles[kind] ?? browser.profiles.first?.id
            profilePicker.title = browser.profiles.first { $0.id == profileID }.map { "Profile: \($0.name)" } ?? "Profile"
        } else {
            profilePicker.isHidden = true
        }
        hidePermissionCard()
        needsLayout = true
    }

    func showPermissionCard(for kind: BrowserKind) {
        // (Import test 2026-12-19) The card names the browser macOS kept private: it said "Safari" for every browser.
        permissionCard.title = Self.permissionTitle(for: kind)
        permissionCard.message = Self.permissionMessage(for: kind)
        permissionCard.isHidden = false
        status.state = .idle
        needsLayout = true
    }

    static func permissionTitle(for kind: BrowserKind) -> String { "\(kind.displayName) needs your permission" }

    static func permissionMessage(for kind: BrowserKind) -> String {
        // Tabs only for the browsers whose tabs Aere brings over (every one but Safari).
        let tabs = kind != .safari
        let what = tabs ? "\(kind.displayName)'s bookmarks, history and tabs" : "\(kind.displayName)'s bookmarks and history"
        return "macOS keeps \(what) private. Give Aere Full Disk Access in System Settings › Privacy & Security, then try again."
    }

    func hidePermissionCard() {
        guard !permissionCard.isHidden else { return }
        permissionCard.isHidden = true
        needsLayout = true
    }

    private func profileMenu() -> NSMenu {
        let menu = NSMenu()
        guard let kind = chosen, let browser = browsers.first(where: { $0.kind == kind }) else { return menu }
        let current = chosenProfiles[kind] ?? browser.profiles.first?.id
        for (index, profile) in browser.profiles.enumerated() {
            let item = NSMenuItem(title: profile.name, action: #selector(profileChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.id
            item.identifier = NSUserInterfaceItemIdentifier("aere.onboarding.importProfile.\(index)")
            item.state = profile.id == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Actions

    @objc private func tileClicked(_ sender: OnboardingBrowserTile) {
        choose(sender.browser.kind)
    }

    @objc private func profileChosen(_ sender: NSMenuItem) {
        guard let kind = chosen, let id = sender.representedObject as? String else { return }
        chosenProfiles[kind] = id
        choose(kind)
    }

    @objc private func importChosen() {
        guard !isBusy, let kind = chosen, let browser = browsers.first(where: { $0.kind == kind }) else { return }
        hidePermissionCard()
        onImport?(browser, chosenProfiles[kind])
    }

    @objc private func importFile() {
        guard !isBusy else { return }
        onImportFile?()
    }

    @objc private func openPrivacySettings() { onOpenPrivacySettings?() }

    // MARK: Layout

    /// The result area's least height (the progress bar and three rows), so the panel doesn't jump as results come in.
    private static let minimumStatusHeight: CGFloat = 64 + 22 * 3

    override func layout() {
        super.layout()
        let width = bounds.width
        var y: CGFloat = 0
        let tileSize = CGSize(width: 108, height: 100)
        let gap: CGFloat = 14
        let perRow = max(1, min(5, Int((width + gap) / (tileSize.width + gap))))
        // Laid out from y = 0, then the whole block is moved down to sit in the middle of the free space
        // between the caption and the privacy note (the result area keeps at least a fixed height, so nothing jumps
        // when the progress bar turns into a summary or the Full Disk Access card).
        var placed: [NSView] = []
        if !hasDetected {
            searchingNote.frame = NSRect(x: 0, y: 36, width: width, height: 22)
            placed.append(searchingNote)
            y = 100
        } else if tiles.isEmpty {
            emptyNote.preferredMaxLayoutWidth = min(560, width)
            let height = emptyNote.fittingSize.height
            emptyNote.frame = NSRect(x: (width - min(560, width)) / 2, y: 30, width: min(560, width), height: height)
            placed.append(emptyNote)
            y = 30 + height + 30
        } else {
            for row in stride(from: 0, to: tiles.count, by: perRow) {
                let rowTiles = Array(tiles[row..<min(tiles.count, row + perRow)])
                let rowWidth = CGFloat(rowTiles.count) * tileSize.width + CGFloat(rowTiles.count - 1) * gap
                var x = (width - rowWidth) / 2
                for tile in rowTiles {
                    tile.frame = NSRect(origin: CGPoint(x: x, y: y), size: tileSize)
                    placed.append(tile)
                    x += tileSize.width + gap
                }
                y += tileSize.height + 8
            }
            y += 12
        }

        // Import · profile · file, centred on one row.
        var row: [NSView] = []
        if !importButton.isHidden { row.append(importButton) }
        if !profilePicker.isHidden { row.append(profilePicker) }
        row.append(fileButton)
        let widths = row.map { max(96, $0.intrinsicContentSize.width + 8) }
        var x = (width - widths.reduce(0, +) - CGFloat(row.count - 1) * 12) / 2
        for (index, view) in row.enumerated() {
            view.frame = NSRect(x: x, y: y, width: widths[index], height: 34)
            placed.append(view)
            x += widths[index] + 12
        }
        y += 34 + 22

        let statusWidth = min(560, width)
        let cardHeight = permissionCard.height(forWidth: statusWidth)
        permissionCard.frame = NSRect(x: (width - statusWidth) / 2, y: y, width: statusWidth, height: cardHeight)
        privacyNote.preferredMaxLayoutWidth = min(620, width)
        let noteHeight = privacyNote.fittingSize.height
        let free = bounds.height - noteHeight - 24

        // The result area: the progress bar / summary, then earlier imports listed underneath.
        // (K4 play-test) Tall enough for what it shows: a long summary wraps and pushes the earlier rows down.
        // (Real-browser import check 2026-12-21) But never past the privacy note: after several imports in one sitting
        // the oldest summaries ran over the note and the page dots. The status view draws only the rows that fit, newest
        // first, so the oldest ones drop off instead.
        // At least the newest summary, even in a short window: only the earlier rows give way.
        let currentOnly = status.textLayout(width: statusWidth).current.maxY + 4
        let statusHeight = min(max(Self.minimumStatusHeight, status.height(forWidth: statusWidth)),
                               max(currentOnly, free - y))
        status.frame = NSRect(x: (width - statusWidth) / 2, y: y, width: statusWidth, height: statusHeight)
        placed += [permissionCard, status]
        y += max(cardHeight, statusHeight)

        privacyNote.frame = NSRect(x: (width - min(620, width)) / 2, y: bounds.height - noteHeight - 2,
                                   width: min(620, width), height: noteHeight)

        let dy = max(0, ((free - y) / 2).rounded())
        if dy > 0 { for view in placed { view.frame.origin.y += dy } }
    }
}

// MARK: - Customize

/// (M18) An opt-in row a feature adds under "Use on-device AI" in Customize (Agents: "Use your coding agents in Aere").
/// Rows come from `OnboardingCustomizePanel.extraRowFactories`, one fresh row per panel.
@MainActor
protocol OnboardingExtraRow: AnyObject {
    var view: NSView { get }
    /// Height at `width` (the form's toggle column: from the toggle's left edge to the form's right edge).
    func height(forWidth width: CGFloat) -> CGFloat
    /// Onboarding ended (after the first-run browser window opened); `completed` false when skipped.
    func onboardingDidFinish(completed: Bool)
    /// (2026-12-12) True when this row's choice adds the agents step after Customize.
    var wantsAgentsStep: Bool { get }
    /// Called whenever the row's choice changes (the window updates its steps).
    var onChange: (() -> Void)? { get set }
}

extension OnboardingExtraRow {
    var wantsAgentsStep: Bool { false }
    var onChange: (() -> Void)? { get { nil } set {} }
}

/// (2026-12-12, Sanskar: "when toggling for AI Agents to be set up, there should be another onboarding screen after
/// that to actually get that set up and configured … if users don't select it then they skip that screen.") The
/// agents step's panel, made by `OnboardingAgentsStepFactory.make` (set by `AgentSettingsFeature.install()`, so
/// Onboarding needn't know Agents).
@MainActor
protocol OnboardingAgentsStep: AnyObject {
    var view: NSView { get }
    /// The step is about to show (it looks for agents).
    func willShow()
    /// Next was pressed: connect what the person picked, then call `done` (the tour moves on). While it works the
    /// window's Next is disabled and says "Connecting…".
    func commit(_ done: @escaping () -> Void)
    /// Onboarding ended; `completed` false when skipped.
    func onboardingDidFinish(completed: Bool)
}

@MainActor
enum OnboardingAgentsStepFactory {
    static var make: (() -> OnboardingAgentsStep)?
}

final class OnboardingCustomizePanel: NSView, NSTextFieldDelegate {
    var onSpaceName: ((String) -> Void)?
    var onSpaceTheme: ((SpaceTheme) -> Void)?
    var onProfileName: ((String) -> Void)?
    var onSearchEngine: ((SearchEngine) -> Void)?
    var onContentBlocking: ((Bool) -> Void)?
    /// (M9) "Also use extra ad and tracker lists" (EasyList and EasyPrivacy; only while blocking is on).
    var onFilterLists: ((Bool) -> Void)?
    /// "Show search suggestions as you type" (off unless chosen here or in Settings ▸ Privacy). "Always reduce
    /// motion" left onboarding (Aere follows the macOS setting; the switch stays in Settings ▸ Appearance).
    var onSearchSuggestions: ((Bool) -> Void)?
    /// (M16a) "Use on-device AI" (off unless chosen here or in Settings ▸ AI).
    var onAIEnabled: ((Bool) -> Void)?
    var onDefaultBrowser: (() -> Void)?

    let spaceField = ScribbleFieldBox(identifier: "aere.onboarding.spaceNameField", placeholder: "Space name")
    let profileField = ScribbleFieldBox(identifier: "aere.onboarding.profileNameField", placeholder: "Profile name")
    private(set) var swatches: [OnboardingSwatchButton] = []
    private(set) var engineChips: [OnboardingButton] = []
    private(set) var contentBlockingToggle: ScribbleToggle!
    private(set) var filterListsToggle: ScribbleToggle!
    private(set) var searchSuggestionsToggle: ScribbleToggle!
    private(set) var aiToggle: ScribbleToggle!
    private(set) var defaultBrowserButton: OnboardingButton!
    let defaultBrowserNote = ScribbleLabels.body("macOS asks you to confirm. Nothing changes until you do.", size: 12)
    let preview = OnboardingPreviewView(frame: .zero)

    private let spaceLabel = OnboardingCustomizePanel.label("Space")
    private let profileLabel = OnboardingCustomizePanel.label("Profile")
    private let engineLabel = OnboardingCustomizePanel.label("Search with")
    private let blockingLabel = ScribbleLabels.body("Block ads and trackers", size: 13, swatch: .ink, weight: .medium)
    private let filterListsLabel = ScribbleLabels.body("Also use extra ad and tracker lists",
                                                       size: 12, swatch: .inkSecondary, weight: .medium)
    /// What is already on without asking (Settings ▸ Privacy has each switch).
    let privacyDefaultsNote = ScribbleLabels.body(
        "Always on: cookie banners rejected, tracking stripped from links, HTTPS first.", size: 12)
    private let suggestionsLabel = ScribbleLabels.body("Show search suggestions as you type", size: 13, swatch: .ink,
                                                       weight: .medium)
    /// What is sent, and to whom (follows the chosen search engine).
    let suggestionsNote = ScribbleLabels.body("", size: 12)
    private let aiLabel = ScribbleLabels.body("Use on-device AI", size: 13, swatch: .ink, weight: .medium)
    let aiNote = ScribbleLabels.body("Runs on this Mac only; nothing is sent to Apple.", size: 12)

    /// (M18) Set once at launch by feature areas (`AgentSettingsFeature.install()`); each panel makes its rows from them.
    static var extraRowFactories: [@MainActor () -> OnboardingExtraRow] = []
    /// This panel's extra rows, in factory order (placed after the AI note).
    private(set) var extraRows: [OnboardingExtraRow] = []

    private static func label(_ text: String) -> NSTextField {
        ScribbleLabels.body(text, size: 13, swatch: .inkSecondary, weight: .semibold)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.onboarding.customizePanel", label: "Customize")
        swatches = SpaceTheme.allCases.map { OnboardingSwatchButton(theme: $0, target: self, action: #selector(swatchClicked(_:))) }
        engineChips = SearchEngine.allCases.map { engine in
            let chip = OnboardingButton.labelled(engine.displayName, identifier: "aere.onboarding.searchEngine.\(engine.rawValue)",
                                             target: self, action: #selector(engineClicked(_:)))
            chip.tag = SearchEngine.allCases.firstIndex(of: engine) ?? 0
            return chip
        }
        contentBlockingToggle = ScribbleToggle(identifier: "aere.onboarding.contentBlockingToggle",
                                               label: "Block ads and trackers", target: self, action: #selector(blockingToggled))
        searchSuggestionsToggle = ScribbleToggle(identifier: "aere.onboarding.searchSuggestionsToggle",
                                                 label: "Show search suggestions as you type", target: self,
                                                 action: #selector(suggestionsToggled))
        ScribbleLabels.identify(privacyDefaultsNote, "aere.onboarding.privacyDefaultsNote")
        ScribbleLabels.identify(suggestionsNote, "aere.onboarding.searchSuggestionsNote")
        for note in [privacyDefaultsNote, suggestionsNote] {
            note.lineBreakMode = .byWordWrapping
            note.maximumNumberOfLines = 2
        }
        aiToggle = ScribbleToggle(identifier: "aere.onboarding.aiToggle", label: "Use on-device AI", target: self,
                                  action: #selector(aiToggled))
        ScribbleLabels.identify(aiNote, "aere.onboarding.aiNote")
        aiNote.lineBreakMode = .byWordWrapping
        aiNote.maximumNumberOfLines = 2
        filterListsToggle = ScribbleToggle(identifier: "aere.onboarding.filterListsToggle", label: "Also use extra ad and tracker lists",
                                           target: self, action: #selector(filterListsToggled))
        defaultBrowserButton = OnboardingButton.labelled("Make \(AereBuildIdentity.current.shortName) your default browser",
                                                     identifier: "aere.onboarding.defaultBrowserButton", target: self,
                                                     action: #selector(defaultBrowserClicked))
        ScribbleLabels.identify(defaultBrowserNote, "aere.onboarding.defaultBrowserNote")
        defaultBrowserNote.lineBreakMode = .byWordWrapping
        defaultBrowserNote.maximumNumberOfLines = 2
        spaceField.field.delegate = self
        profileField.field.delegate = self
        let views: [NSView] = [spaceLabel, spaceField, profileLabel, profileField, engineLabel, contentBlockingToggle,
                               blockingLabel, filterListsToggle, filterListsLabel, privacyDefaultsNote, searchSuggestionsToggle, suggestionsLabel, suggestionsNote, aiToggle, aiLabel, aiNote, defaultBrowserButton, defaultBrowserNote, preview]
            + swatches + engineChips
        for view in views { addSubview(view) }
        extraRows = Self.extraRowFactories.map { $0() }
        for row in extraRows { addSubview(row.view) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    // MARK: State

    func configure(state: OnboardingArtState, contentBlocking: Bool, filterLists: Bool = false,
                   searchSuggestions: Bool = false, aiEnabled: Bool = false) {
        if spaceField.field.currentEditor() == nil { spaceField.field.stringValue = state.spaceName }
        if profileField.field.currentEditor() == nil { profileField.field.stringValue = state.profileName }
        for swatch in swatches { swatch.isChosen = swatch.theme == state.spaceTheme }
        for (index, chip) in engineChips.enumerated() {
            let selected = SearchEngine.allCases[index] == state.searchEngine
            chip.style = selected ? .primary : .secondary
            chip.setAccessibilityValue(selected ? "selected" : "")
        }
        contentBlockingToggle.isOn = contentBlocking
        filterListsToggle.isOn = contentBlocking && filterLists
        filterListsToggle.isEnabled = contentBlocking
        filterListsLabel.alphaValue = contentBlocking ? 1 : 0.45
        searchSuggestionsToggle.isOn = searchSuggestions
        let note = AereSettings.shared.searchSuggestionsExplanation
        if suggestionsNote.stringValue != note {
            suggestionsNote.stringValue = note
            needsLayout = true
        }
        aiToggle.isOn = aiEnabled
        preview.state = state
    }

    // MARK: Actions

    @objc private func swatchClicked(_ sender: OnboardingSwatchButton) { onSpaceTheme?(sender.theme) }

    @objc private func engineClicked(_ sender: OnboardingButton) {
        guard SearchEngine.allCases.indices.contains(sender.tag) else { return }
        onSearchEngine?(SearchEngine.allCases[sender.tag])
    }

    @objc private func blockingToggled() { onContentBlocking?(contentBlockingToggle.isOn) }
    @objc private func suggestionsToggled() { onSearchSuggestions?(searchSuggestionsToggle.isOn) }
    @objc private func aiToggled() { onAIEnabled?(aiToggle.isOn) }
    @objc private func filterListsToggled() { onFilterLists?(filterListsToggle.isOn) }
    @objc private func defaultBrowserClicked() { onDefaultBrowser?() }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === spaceField.field { onSpaceName?(field.stringValue) }
        if field === profileField.field { onProfileName?(field.stringValue) }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let formWidth = min(520, bounds.width * 0.58)
        let labelWidth: CGFloat = 100
        let x0: CGFloat = 0
        let x1 = x0 + labelWidth
        var y: CGFloat = 4
        func label(_ view: NSTextField, rowHeight: CGFloat) {
            let height = view.fittingSize.height
            view.frame = NSRect(x: x0, y: y + (rowHeight - height) / 2, width: labelWidth - 8, height: height)
        }

        label(spaceLabel, rowHeight: 36)
        spaceField.frame = NSRect(x: x1, y: y, width: 176, height: 36)
        var sx = spaceField.frame.maxX + 10
        for swatch in swatches {
            swatch.frame = NSRect(x: sx, y: y, width: 36, height: 36)
            sx += 38
        }
        y += 36 + 16

        label(profileLabel, rowHeight: 36)
        profileField.frame = NSRect(x: x1, y: y, width: 176, height: 36)
        y += 36 + 16

        label(engineLabel, rowHeight: 34)
        var cx = x1
        for chip in engineChips {
            let width = chip.intrinsicContentSize.width + 4
            if cx + width > formWidth + 4, cx > x1 {
                cx = x1
                y += 34 + 8
            }
            chip.frame = NSRect(x: cx, y: y, width: width, height: 34)
            cx += width + 8
        }
        y += 34 + 20

        func toggleRow(_ toggle: ScribbleToggle, _ text: NSTextField, indent: CGFloat = 0) {
            toggle.frame = NSRect(x: x1 - 3 + indent, y: y, width: 24, height: 24)
            let height = text.fittingSize.height
            text.frame = NSRect(x: x1 + 28 + indent, y: y + (24 - height) / 2, width: formWidth - x1 - 28 - indent,
                                height: height)
            y += 24
        }
        func noteRow(_ note: NSTextField, after gap: CGFloat = 2) {
            y += gap
            note.preferredMaxLayoutWidth = formWidth - x1 - 28
            note.frame = NSRect(x: x1 + 28, y: y, width: formWidth - x1 - 28, height: note.fittingSize.height)
            y += note.frame.height
        }
        // Tight: the form must fit the panel's 540 stage points with two rows of search chips (#1410).
        toggleRow(contentBlockingToggle, blockingLabel)
        y += 8
        toggleRow(filterListsToggle, filterListsLabel, indent: 28)
        noteRow(privacyDefaultsNote, after: 6)
        y += 10
        toggleRow(searchSuggestionsToggle, suggestionsLabel)
        noteRow(suggestionsNote)
        y += 10
        toggleRow(aiToggle, aiLabel)
        noteRow(aiNote)
        y += 12

        let buttonWidth = defaultBrowserButton.intrinsicContentSize.width + 6
        defaultBrowserButton.frame = NSRect(x: x1, y: y, width: buttonWidth, height: 34)
        y += 34 + 4
        defaultBrowserNote.preferredMaxLayoutWidth = formWidth - x1
        defaultBrowserNote.frame = NSRect(x: x1 + 2, y: y, width: formWidth - x1, height: defaultBrowserNote.fittingSize.height)

        let formHeight = defaultBrowserNote.frame.maxY
        let previewX = formWidth + 36
        let previewWidth = max(120, bounds.width - previewX)
        // (M18) Extra rows sit under the preview: the form has no room left at 540 stage points (#1410), so the
        // preview gives up the height they need.
        let rowHeights = extraRows.map { $0.height(forWidth: previewWidth) }
        let rowsHeight = rowHeights.reduce(0) { $0 + $1 + 12 }
        let previewHeight = max(80, min(bounds.height - 20 - rowsHeight, previewWidth * 300 / 440))
        let columnHeight = previewHeight + rowsHeight
        // The form and the preview are centred on each other, and the pair is centred in the panel (instead of
        // hugging the caption and leaving the lower third empty).
        let blockHeight = max(formHeight, columnHeight)
        let dy = max(0, ((bounds.height - blockHeight) / 2).rounded())
        let formDY = dy + ((blockHeight - formHeight) / 2).rounded()
        let extraViews = extraRows.map(\.view)
        for view in subviews where view !== preview && !extraViews.contains(where: { $0 === view }) {
            view.frame.origin.y += formDY
        }
        let columnY = dy + ((blockHeight - columnHeight) / 2).rounded()
        preview.frame = NSRect(x: previewX, y: columnY, width: previewWidth, height: previewHeight)
        var rowY = preview.frame.maxY
        for (row, height) in zip(extraRows, rowHeights) {
            rowY += 12
            row.view.frame = NSRect(x: previewX, y: rowY, width: previewWidth, height: height)
            rowY += height
        }
    }
}
