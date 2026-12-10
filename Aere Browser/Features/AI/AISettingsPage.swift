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
//  AppKit like the other panes, so tests find and press everything.
//

import AppKit
import Foundation

final class AISettingsPageView: NSView, AereSettingsPage, NSTextFieldDelegate {
    private let titleLabel = ScribbleLabels.title("AI", size: 26)
    private(set) var enabledToggle: ScribbleToggle!
    private let enabledLabel = ScribbleLabels.body("Use on-device AI", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("On this Mac only — Apple's on-device model; nothing is sent to Apple's servers.",
                                        size: 12, swatch: .inkSecondary)
    let statusLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private(set) var systemSettingsButton: ScribbleNSButton!
    private let featuresLabel = ScribbleLabels.body("Features", size: 13, swatch: .inkSecondary, weight: .semibold)
    private(set) var featureToggles: [AIFeature: ScribbleToggle] = [:]
    private var featureLabels: [AIFeature: NSTextField] = [:]
    private var featureDetails: [AIFeature: NSTextField] = [:]
    // (M16d) "Ask AI with": a website of the user's choice, not on-device AI.
    private let askLabel = ScribbleLabels.body("Ask AI with", size: 13, swatch: .inkSecondary, weight: .semibold)
    let askNoteLabel = ScribbleLabels.body("Not on-device AI: picking an “Ask” row in the Command Bar opens this website in a new tab with your question filled in, in the current profile. Only the question you typed is sent, only when you pick the row. It works even when on-device AI is off.",
                                           size: 12, swatch: .inkSecondary)
    let askProviderPicker = ScribbleMenuButton(identifier: "aere.settings.ai.askProvider", title: "")
    let askTemplateBox = ScribbleFieldBox(identifier: "aere.settings.ai.askCustomTemplate",
                                          placeholder: "https://example.com/chat?q=%s")
    let askProblemLabel = ScribbleLabels.body("", size: 12, swatch: .accent)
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
        [askLabel, askNoteLabel, askProviderPicker, askTemplateBox, askProblemLabel].forEach(addSubview)
        addSubview(titleLabel)
        for view in [enabledToggle!, enabledLabel, noteLabel, statusLabel, systemSettingsButton!, featuresLabel] as [NSView] {
            addSubview(view)
        }
        for feature in AIFeature.allCases {
            let toggle = ScribbleToggle(identifier: "aere.settings.ai.feature.\(feature.id)", label: feature.title, target: self,
                                        action: #selector(featureToggled(_:)))
            toggle.tag = AIFeature.allCases.firstIndex(of: feature) ?? 0
            let label = ScribbleLabels.body(feature.title, size: 13, swatch: .ink, weight: .medium)
            wrap(label)
            featureToggles[feature] = toggle
            featureLabels[feature] = label
            addSubview(toggle)
            addSubview(label)
            if let detail = feature.detail {
                let note = ScribbleLabels.body(detail, size: 12, swatch: .inkSecondary)
                wrap(note)
                featureDetails[feature] = note
                addSubview(note)
            }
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
        needsLayout = true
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
        let page = AISettingsPageView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.width, height: 1000))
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
        let textWidth = bounds.width - x - 56
        var y: CGFloat = 24
        func put(_ view: NSView, _ frame: NSRect) { if applying { view.frame = frame } }
        let titleSize = titleLabel.fittingSize
        put(titleLabel, NSRect(x: x, y: y, width: bounds.width - 2 * x, height: titleSize.height))
        y += titleSize.height + 20

        func toggleRow(_ toggle: NSView, _ label: NSTextField, indent: CGFloat = 0) {
            put(toggle, NSRect(x: x - 3 + indent, y: y, width: 24, height: 24))
            let height = label.fittingSize.height
            put(label, NSRect(x: x + 28 + indent, y: y + (24 - height) / 2, width: textWidth - indent, height: height))
            y += 24 + 6
        }
        func note(_ label: NSTextField, indent: CGFloat) {
            label.preferredMaxLayoutWidth = textWidth - indent
            let size = label.sizeThatFits(NSSize(width: textWidth - indent, height: .greatestFiniteMagnitude))
            put(label, NSRect(x: x + 28 + indent, y: y, width: textWidth - indent, height: size.height))
            y += size.height + 8
        }

        toggleRow(enabledToggle, enabledLabel)
        note(noteLabel, indent: 0)
        y += 4
        let statusHeight = statusLabel.fittingSize.height
        put(statusLabel, NSRect(x: x + 28, y: y, width: textWidth, height: statusHeight))
        y += statusHeight + 10
        if !systemSettingsButton.isHidden || !applying {
            put(systemSettingsButton, NSRect(x: x, y: y, width: systemSettingsButton.intrinsicContentSize.width + 6, height: 34))
            y += 34 + 14
        }
        y += 6
        let featuresHeight = featuresLabel.fittingSize.height
        put(featuresLabel, NSRect(x: x, y: y, width: textWidth, height: featuresHeight))
        y += featuresHeight + 10
        for feature in AIFeature.allCases {
            let label = featureLabels[feature]!
            label.preferredMaxLayoutWidth = textWidth
            let labelSize = label.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude))
            put(featureToggles[feature]!, NSRect(x: x - 3, y: y, width: 24, height: 24))
            put(label, NSRect(x: x + 28, y: y, width: textWidth, height: labelSize.height))
            y += max(24, labelSize.height) + 4
            if let detail = featureDetails[feature] { note(detail, indent: 0) }
            y += 6
        }
        y += 10
        let askHeight = askLabel.fittingSize.height
        put(askLabel, NSRect(x: x, y: y, width: textWidth, height: askHeight))
        y += askHeight + 6
        note(askNoteLabel, indent: -28)
        let picker = askProviderPicker.button.intrinsicContentSize
        put(askProviderPicker, NSRect(x: x, y: y, width: max(picker.width, 200), height: 34))
        y += 34 + 8
        if !askTemplateBox.isHidden || !applying {
            put(askTemplateBox, NSRect(x: x, y: y, width: textWidth, height: 38))
            y += 38 + 6
        }
        if !askProblemLabel.stringValue.isEmpty { note(askProblemLabel, indent: -28) }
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
