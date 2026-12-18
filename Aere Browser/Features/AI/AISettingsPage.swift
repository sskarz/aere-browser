//
//  AISettingsPage.swift
//  Aere Browser
//
//  (M16a) Settings ▸ AI (`aere.settings.page.ai`, tab `aere.settings.tab.ai`).
//    `aere.settings.ai.enabled`            "Use on-device AI" (key `aere.ai.enabled`, OFF by default)
//    `aere.settings.ai.note`               "On this Mac only — …"
//    `aere.settings.ai.status`             Available / Turn on Apple Intelligence / Model downloading / This Mac can't run
//                                          it / Off; accessibility help = the reason code (`available`, `turnedOff`,
//                                          `appleIntelligenceOff`, `modelNotReady`, `deviceNotEligible`)
//    `aere.settings.ai.openSystemSettings` only while Apple Intelligence is off system-wide (recorded, not opened, under
//                                          tests)
//    `aere.settings.ai.feature.<id>`       one per `AIFeature` (key `aere.ai.feature.<id>`), disabled while the master
//                                          switch is off (their values are kept)
//    `aere.settings.ai.deleteHistoryIndex` "Delete History Index…" with how many pages it has (shown while it has any)
//  AppKit like the other panes, so tests find and press everything.
//

import AppKit
import Foundation

final class AISettingsPageView: NSView, AereSettingsPage, NSTextFieldDelegate {
    private let titleLabel = ScribbleLabels.title("On-Device AI", size: 26)
    private(set) var enabledToggle: ScribbleToggle!
    private let enabledLabel = ScribbleLabels.body("Use on-device AI", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("Smart features that run entirely on this Mac with Apple's built-in model. Nothing is sent anywhere.",
                                        size: 12, swatch: .inkSecondary)
    let statusLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private(set) var systemSettingsButton: ScribbleNSButton!
    /// (#1407) Features in groups, three tiles per row (they were one long column taller than a laptop screen).
    static let featureGroups: [(title: String, features: [AIFeature])] = {
        var groups: [(title: String, features: [AIFeature])] = [
            ("When you ask", [.tidyTabs, .tidyTitles, .summarise, .askPage, .linkPreview, .askTabsHistory]),
            ("History", [.historySearch, .historyPageText]),
            ("Automatically · only when plugged in or above 50 % battery", [.tidyTitlesAutomatic, .tidyDownloads, .spaceSuggest]),
            ("Experimental", [.voiceControl]),
        ]
        let placed = Set(groups.flatMap(\.features))
        let rest = AIFeature.allCases.filter { !placed.contains($0) }
        if !rest.isEmpty { groups[groups.count - 1].features += rest }
        return groups
    }()
    private var groupLabels: [NSTextField] = []
    private(set) var featureToggles: [AIFeature: ScribbleToggle] = [:]
    private var featureLabels: [AIFeature: NSTextField] = [:]
    private var featureDetails: [AIFeature: NSTextField] = [:]
    // (M16d) "Ask AI with": a website of the user's choice, not on-device AI.
    private let askLabel = ScribbleLabels.body("Ask AI with", size: 13, swatch: .inkSecondary, weight: .semibold)
    let askNoteLabel = ScribbleLabels.body("Not on-device AI: an “Ask” row in the Command Bar opens this site in a new tab with only the question you typed, when you pick it. Works even when on-device AI is off.",
                                           size: 11.5, swatch: .inkSecondary)
    let askProviderPicker = ScribbleMenuButton(identifier: "aere.settings.ai.askProvider", title: "")
    let askTemplateBox = ScribbleFieldBox(identifier: "aere.settings.ai.askCustomTemplate",
                                          placeholder: "https://example.com/chat?q=%s")
    let askProblemLabel = ScribbleLabels.body("", size: 12, swatch: .accent)
    /// (Managing things) What "Search by meaning" keeps. No pages: neither is shown.
    let indexLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private(set) var deleteIndexButton: ScribbleNSButton!
    private var indexedPages = 0
    private var countingPages: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.ai", label: "AI")
        enabledToggle = ScribbleToggle(identifier: "aere.settings.ai.enabled", label: "Use on-device AI", target: self,
                                       action: #selector(enabledToggled))
        ScribbleLabels.identify(noteLabel, "aere.settings.ai.note")
        ScribbleLabels.identify(statusLabel, "aere.settings.ai.status")
        statusLabel.font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
        statusLabel.textColor = AereTheme.Swatch.ink.nsColor
        statusLabel.setAccessibilityElement(true)
        statusLabel.lineBreakMode = .byTruncatingTail
        systemSettingsButton = ScribbleNSButton.make("Open Apple Intelligence Settings", identifier: "aere.settings.ai.openSystemSettings",
                                                     target: self, action: #selector(openSystemSettings))
        for label in [noteLabel, askNoteLabel, askProblemLabel] { wrap(label) }
        ScribbleLabels.identify(askNoteLabel, "aere.settings.ai.askNote")
        ScribbleLabels.identify(askProblemLabel, "aere.settings.ai.askProblem")
        askProblemLabel.setAccessibilityElement(true)
        askProviderPicker.menuProvider = { [weak self] in self?.askMenu() ?? NSMenu() }
        askTemplateBox.field.delegate = self
        deleteIndexButton = ScribbleNSButton.make("Delete History Index…", identifier: "aere.settings.ai.deleteHistoryIndex", target: self,
                                                  action: #selector(deleteIndexClicked))
        ScribbleLabels.identify(indexLabel, "aere.settings.ai.historyIndexCount")
        [indexLabel, deleteIndexButton].forEach(addSubview)
        [askLabel, askNoteLabel, askProviderPicker, askTemplateBox, askProblemLabel].forEach(addSubview)
        addSubview(titleLabel)
        for view in [enabledToggle!, enabledLabel, noteLabel, statusLabel, systemSettingsButton!] as [NSView] {
            addSubview(view)
        }
        for group in Self.featureGroups {
            let label = ScribbleLabels.body(group.title, size: 13, swatch: .inkSecondary, weight: .semibold)
            groupLabels.append(label)
            addSubview(label)
        }
        for feature in AIFeature.allCases {
            let toggle = ScribbleToggle(identifier: "aere.settings.ai.feature.\(feature.id)", label: feature.title, target: self,
                                        action: #selector(featureToggled(_:)))
            toggle.tag = AIFeature.allCases.firstIndex(of: feature) ?? 0
            let tile = Self.tileText(feature)
            let label = ScribbleLabels.body(tile.title, size: 13, swatch: .ink, weight: .medium)
            wrap(label)
            featureToggles[feature] = toggle
            featureLabels[feature] = label
            addSubview(toggle)
            addSubview(label)
            let note = ScribbleLabels.body(tile.detail, size: 11.5, swatch: .inkSecondary)
            wrap(note)
            featureDetails[feature] = note
            addSubview(note)
        }
        observers.append(NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AIService.statusDidChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    private func wrap(_ label: NSTextField) {
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
    }

    override var isFlipped: Bool { true }

    /// A feature's tile: a short name and one or two lines (the toggle keeps the feature's full title for VoiceOver).
    static func tileText(_ feature: AIFeature) -> (title: String, detail: String) {
        switch feature {
        case .tidyTabs: ("Group Tabs", "Groups Today's tabs into folders when you ask.")
        case .tidyTitles: ("Shorten tab titles", "Shortens tab titles when you ask; Undo brings them back.")
        case .summarise: ("Summarise pages", "Summarises the page you're on (⌥⌘S).")
        case .askPage: ("Ask about a page", "Answers questions about a page from the find bar.")
        case .linkPreview: ("Link previews", "Previews a link while you hold ⇧ over it.")
        case .askTabsHistory: ("Find tabs and History", "Finds open tabs and History pages by topic in the Command Bar.")
        case .historySearch: ("Search by meaning", "Remembers page titles on this Mac so History finds pages by topic.")
        case .historyPageText: ("Index page text", "Also reads pages open 20 s or more. Cleared with History.")
        case .tidyTitlesAutomatic: ("Shorten new titles", "Shortens the titles of new pages as they load.")
        case .tidyDownloads: ("Name downloads", "Renames finished downloads readably; Undo keeps the original.")
        case .spaceSuggest: ("Suggest a Space", "Offers to move a new tab to a Space it fits better.")
        case .voiceControl: ("Plume voice control", "Hold ⌃⌥ and say a command: “new tab”, “switch to Work”, “open github.com”. Speech stays on this Mac.")
        }
    }

    // MARK: State

    /// The words and accessibility value of the status line.
    static func statusText(for status: AIAvailability) -> (text: String, code: String) {
        switch status {
        case .available: ("Available", "available")
        case .unavailable(let reason):
            switch reason {
            case .turnedOff: ("Off", reason.code)
            case .appleIntelligenceOff: ("Turn on Apple Intelligence", reason.code)
            case .modelNotReady: ("Model downloading", reason.code)
            case .deviceNotEligible: ("This Mac can't run it", reason.code)
            default: ("Not available", reason.code)
            }
        }
    }

    func refresh() {
        let settings = AereSettings.shared
        let service = AereAppController.shared.aiService
        enabledToggle.isOn = settings.aiEnabled
        let status = service.status
        let (text, code) = Self.statusText(for: status)
        statusLabel.stringValue = "Status: \(text)"
        statusLabel.setAccessibilityHelp(code)  // NSTextField always reports its text as its value
        let provider = settings.askProvider
        askProviderPicker.title = "\(provider.title) ▾"
        askProviderPicker.button.setAccessibilityValue(provider.rawValue)
        askTemplateBox.isHidden = provider != .custom
        if askTemplateBox.field.currentEditor() == nil { askTemplateBox.field.stringValue = settings.askCustomTemplate }
        if provider != .custom { askProblemLabel.stringValue = "" }
        systemSettingsButton.isHidden = !settings.aiEnabled || service.modelAvailability != .unavailable(.appleIntelligenceOff)
        for feature in AIFeature.allCases {
            featureToggles[feature]?.isOn = settings.aiFeatureSwitch(feature)
            featureToggles[feature]?.isEnabled = settings.aiEnabled
            let alpha: CGFloat = settings.aiEnabled ? 1 : 0.45
            featureLabels[feature]?.alphaValue = alpha
            featureDetails[feature]?.alphaValue = alpha
        }
        // (#1416) The automatic features skip work silently on battery below 50 %, in Low Power Mode or when hot; say so here.
        if let index = Self.featureGroups.firstIndex(where: { $0.features.contains(.tidyDownloads) }), index < groupLabels.count {
            var title = Self.featureGroups[index].title
            if settings.aiEnabled, let reason = Self.pausedReason(AIPolicy.powerRestriction(for: .automatic, service.powerSnapshot)) {
                title += " · paused now: \(reason)"
            }
            groupLabels[index].stringValue = title
        }
        countIndexedPages()
        needsLayout = true
    }

    private func countIndexedPages() {
        showIndexedPages(indexedPages)
        countingPages?.cancel()
        guard let store = AereAppController.shared.workspace?.store else { return }
        countingPages = Task { [weak self] in
            let count = await store.pageVectorCount()
            if !Task.isCancelled { self?.showIndexedPages(count) }
        }
    }

    private func showIndexedPages(_ count: Int) {
        indexedPages = count
        indexLabel.stringValue = count == 1 ? "1 page can be found by meaning." : "\(count.formatted()) pages can be found by meaning."
        for view in [indexLabel, deleteIndexButton!] as [NSView] { view.isHidden = count == 0 }
        needsLayout = true
    }

    @objc private func deleteIndexClicked() {
        ItemDeleteConfirm.ask("Delete the history index? Your History stays, but the pages in it can’t be found by topic any more. They are "
                                + "not added again, even if you turn “Search by meaning” on later. Only pages you visit from now on are, while it is on.",
                              identifier: "aere.settings.ai.deleteHistoryIndexConfirm", at: deleteIndexButton) { [weak self] in
            AereAppController.shared.workspace?.deleteHistoryIndex()
            self?.countIndexedPages()
        }
    }

    static func pausedReason(_ restriction: AIPowerRestriction?) -> String? {
        switch restriction {
        case .lowBattery(let percent)?: "battery at \(percent) %"
        case .lowPowerMode?: "Low Power Mode is on"
        case .hot?: "this Mac is running hot"
        case nil: nil
        }
    }

    @objc private func enabledToggled() {
        AereSettings.shared.setAIEnabled(enabledToggle.isOn)
    }

    @objc private func featureToggled(_ sender: ScribbleToggle) {
        guard AIFeature.allCases.indices.contains(sender.tag) else { return }
        AereSettings.shared.setAIFeature(AIFeature.allCases[sender.tag], sender.isOn)
    }

    private func askMenu() -> NSMenu {
        let menu = NSMenu()
        for provider in AskProvider.allCases {
            menu.addAction(provider.title, "aere.settings.ai.askProvider.\(provider.rawValue)") {
                AereSettings.shared.setAskProvider(provider)
            }
            menu.items.last?.state = provider == AereSettings.shared.askProvider ? .on : .off
        }
        return menu
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitCustomTemplate() }

    /// Saves the custom address when valid; otherwise says why and keeps the old one.
    func commitCustomTemplate() {
        let problem = AereSettings.shared.setAskCustomTemplate(askTemplateBox.field.stringValue)
        askProblemLabel.stringValue = problem.map { "That address won't work: \($0.message)" } ?? ""
        askProblemLabel.setAccessibilityValue(askProblemLabel.stringValue)
        needsLayout = true
    }

    @objc private func openSystemSettings() {
        AereAppController.shared.aiService.openAppleIntelligenceSettings()
    }

    // MARK: Layout

    private static var cachedHeight: CGFloat?

    /// The page's height at the Settings window's width.
    static func height() -> CGFloat {
        if let cachedHeight { return cachedHeight }
        let page = AISettingsPageView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 1000))
        let value = ceil(page.plan(applying: false)) + 24
        cachedHeight = value
        return value
    }

    override func layout() {
        super.layout()
        _ = plan(applying: true)
    }

    private func plan(applying: Bool) -> CGFloat {
        let x: CGFloat = 28
        let width = bounds.width - 2 * x
        var y: CGFloat = 24
        func put(_ view: NSView, _ frame: NSRect) { if applying { view.frame = frame } }
        func fit(_ label: NSTextField, _ maxWidth: CGFloat) -> CGFloat {
            label.preferredMaxLayoutWidth = maxWidth
            return ceil(label.sizeThatFits(NSSize(width: maxWidth, height: .greatestFiniteMagnitude)).height)
        }
        let titleSize = titleLabel.fittingSize
        put(titleLabel, NSRect(x: x, y: y, width: width, height: titleSize.height))
        y += titleSize.height + 16

        // Master switch, with the status on the same row at the right.
        let statusWidth = min(ceil(statusLabel.fittingSize.width) + 2, width / 2)
        let statusHeight = statusLabel.fittingSize.height
        put(statusLabel, NSRect(x: x + width - statusWidth, y: y + (24 - statusHeight) / 2, width: statusWidth, height: statusHeight))
        put(enabledToggle, NSRect(x: x - 3, y: y, width: 24, height: 24))
        let enabledHeight = enabledLabel.fittingSize.height
        put(enabledLabel, NSRect(x: x + 28, y: y + (24 - enabledHeight) / 2, width: width - 28 - statusWidth - 12, height: enabledHeight))
        y += 24 + 4
        let noteHeight = fit(noteLabel, width - 28)
        put(noteLabel, NSRect(x: x + 28, y: y, width: width - 28, height: noteHeight))
        y += noteHeight + 10
        if !systemSettingsButton.isHidden || !applying {
            put(systemSettingsButton, NSRect(x: x + 25, y: y, width: systemSettingsButton.intrinsicContentSize.width + 6, height: 34))
            y += 34 + 10
        }

        // Feature groups: three tiles per row (the page is as wide as the window right of the sidebar).
        let perRow = 3
        let gap: CGFloat = 16
        let column = floor((width - CGFloat(perRow - 1) * gap) / CGFloat(perRow))
        for (index, group) in Self.featureGroups.enumerated() {
            y += 12
            let label = groupLabels[index]
            let labelHeight = label.fittingSize.height
            put(label, NSRect(x: x, y: y, width: width, height: labelHeight))
            y += labelHeight + 8
            var rowStart = 0
            while rowStart < group.features.count {
                let row = Array(group.features[rowStart..<min(rowStart + perRow, group.features.count)])
                var rowHeight: CGFloat = 24
                for (slot, feature) in row.enumerated() {
                    let cx = x + CGFloat(slot) * (column + gap)
                    let textWidth = column - 28
                    let name = featureLabels[feature]!, detail = featureDetails[feature]!
                    let nameHeight = fit(name, textWidth)
                    let detailHeight = fit(detail, textWidth)
                    put(featureToggles[feature]!, NSRect(x: cx - 3, y: y, width: 24, height: 24))
                    let nameTop = y + max(0, (24 - min(nameHeight, 24)) / 2)
                    put(name, NSRect(x: cx + 28, y: nameTop, width: textWidth, height: nameHeight))
                    let detailTop = nameTop + nameHeight + 2
                    put(detail, NSRect(x: cx + 28, y: detailTop, width: textWidth, height: detailHeight))
                    rowHeight = max(rowHeight, detailTop + detailHeight - y)
                }
                y += rowHeight + 12
                rowStart += perRow
            }
            if group.features.contains(.historySearch), !applying || indexedPages > 0 {
                let size = deleteIndexButton.intrinsicContentSize
                let labelSize = indexLabel.fittingSize
                put(indexLabel, NSRect(x: x + 28, y: y + (34 - labelSize.height) / 2, width: ceil(labelSize.width) + 2, height: labelSize.height))
                put(deleteIndexButton, NSRect(x: x + 28 + ceil(labelSize.width) + 14, y: y, width: size.width + 6, height: 34))
                y += 34 + 8
            }
        }

        // Ask AI with: label and picker on one row, the note below.
        y += 12
        let picker = askProviderPicker.button.intrinsicContentSize
        let askWidth = ceil(askLabel.fittingSize.width) + 2
        let askHeight = askLabel.fittingSize.height
        put(askLabel, NSRect(x: x, y: y + (34 - askHeight) / 2, width: askWidth, height: askHeight))
        put(askProviderPicker, NSRect(x: x + askWidth + 12, y: y, width: max(picker.width, 200), height: 34))
        y += 34 + 6
        let askNoteHeight = fit(askNoteLabel, width)
        put(askNoteLabel, NSRect(x: x, y: y, width: width, height: askNoteHeight))
        y += askNoteHeight + 8
        if !askTemplateBox.isHidden || !applying {
            put(askTemplateBox, NSRect(x: x, y: y, width: width, height: 38))
            y += 38 + 6
        }
        if !askProblemLabel.stringValue.isEmpty {
            let problemHeight = fit(askProblemLabel, width)
            put(askProblemLabel, NSRect(x: x, y: y, width: width, height: problemHeight))
            y += problemHeight + 8
        }
        return y
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: AereTheme.Swatch.isDark(effectiveAppearance),
                                  scale: window?.backingScaleFactor ?? 2)
    }
}
