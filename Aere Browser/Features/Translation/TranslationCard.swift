//
//  TranslationCard.swift
//  Aere Browser
//
//  (M12d) The translate card (`aere.translateCard`), anchored to the translate button over the address pill:
//
//    Translate Page
//    Translate from French to English          aere.translateSummary
//    To  [English ▾]                            aere.translateTargetPicker (items aere.translateTarget.<code>)
//    status line                                aere.translateStatus
//    [✓] Always translate French                aere.translateAlwaysToggle (not in incognito windows)
//    [Open Language Settings]                   aere.translateSettingsButton (download needed or failed)
//    [Show Original]          [Translate]       aere.translateShowOriginalButton, aere.translateConfirmButton
//
//  The card only shows state; BrowserWindowController (`TranslationCommands.swift`) decides what each control
//  does. "Translate" reads "Download and Translate" when the pair needs a download first, and is disabled when
//  this Mac can't translate the pair or the page is already translated.
//

import AppKit
import Foundation

final class TranslateCard: OverlayCardView {
    struct Model: Equatable {
        var source: String?
        var target: String
        var availability: TranslationAvailability?
        var translation = PageTranslationState()
        /// Nil hides the toggle (incognito).
        var alwaysTranslate: Bool?
        var showsSettings = false
        var targets: [String] = []
    }

    let summaryLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)
    private let toLabel = ScribbleLabels.body("To", size: 12)
    let targetPicker = ScribbleMenuButton(identifier: "aere.translateTargetPicker", title: "English")
    let statusLabel = ScribbleLabels.body("", size: 12)
    let alwaysToggle = ScribbleToggle(identifier: "aere.translateAlwaysToggle", label: "Always translate")
    private let alwaysLabel = ScribbleLabels.body("", size: 12.5, swatch: .ink, weight: .medium)
    private(set) var settingsButton: ScribbleNSButton!
    private(set) var showOriginalButton: ScribbleNSButton!
    private(set) var confirmButton: ScribbleNSButton!

    var onTranslate: (() -> Void)?
    var onShowOriginal: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onChooseTarget: ((String) -> Void)?
    var onAlwaysTranslate: ((Bool) -> Void)?
    /// Called once when the card goes (cancels the window's binding to the tab).
    var onDismissed: (() -> Void)?

    private(set) var model = Model(target: "en")

    init() {
        super.init(identifier: "aere.translateCard", title: "Translate Page")
        ScribbleLabels.identify(summaryLabel, "aere.translateSummary", label: "Languages")
        summaryLabel.lineBreakMode = .byWordWrapping
        summaryLabel.maximumNumberOfLines = 2
        ScribbleLabels.identify(statusLabel, "aere.translateStatus", label: "Status")
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 5
        alwaysToggle.target = self
        alwaysToggle.action = #selector(alwaysToggled)
        settingsButton = .make("Open Language Settings", identifier: "aere.translateSettingsButton", target: self,
                               action: #selector(settingsClicked))
        showOriginalButton = .make("Show Original", identifier: "aere.translateShowOriginalButton", target: self,
                                   action: #selector(showOriginalClicked))
        confirmButton = .make("Translate", identifier: "aere.translateConfirmButton", style: .primary, target: self,
                              action: #selector(translateClicked))
        targetPicker.menuProvider = { [weak self] in self?.targetMenu() ?? NSMenu() }
        [summaryLabel, toLabel, targetPicker, statusLabel, alwaysToggle, alwaysLabel, settingsButton, showOriginalButton,
         confirmButton].forEach(addSubview)
        apply(model)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ model: Model) {
        self.model = model
        let target = TranslationLanguage.name(model.target)
        if let source = model.source {
            summaryLabel.stringValue = "Translate from \(TranslationLanguage.name(source)) to \(target)"
        } else {
            summaryLabel.stringValue = "Translate this page to \(target)"
        }
        summaryLabel.setAccessibilityValue(summaryLabel.stringValue)
        targetPicker.title = "\(target) ▾"
        targetPicker.button.setAccessibilityValue(model.target)

        let phase = model.translation.phase
        let status = statusText(model)
        statusLabel.stringValue = status
        statusLabel.setAccessibilityValue(status)
        statusLabel.textColor = (phase == .failed || model.availability == .unsupported ? AereTheme.Swatch.warningText
                                                                                          : AereTheme.Swatch.inkSecondary).nsColor

        if let always = model.alwaysTranslate, let source = model.source {
            alwaysToggle.isHidden = false
            alwaysLabel.isHidden = false
            alwaysToggle.isOn = always
            alwaysLabel.stringValue = "Always translate \(TranslationLanguage.name(source))"
            alwaysToggle.setAccessibilityLabel(alwaysLabel.stringValue)
        } else {
            alwaysToggle.isHidden = true
            alwaysLabel.isHidden = true
        }

        let needsDownload = model.availability == .downloadable
        confirmButton.title = needsDownload ? "Download and Translate" : "Translate"
        confirmButton.setAccessibilityLabel(confirmButton.title)
        let canTranslate = model.source != nil && model.source != model.target
            && (model.availability == .installed || needsDownload) && !model.translation.isActive
        setEnabled(confirmButton, canTranslate)
        setEnabled(showOriginalButton, model.translation.isActive)
        settingsButton.isHidden = !model.showsSettings
        superview?.needsLayout = true
        needsLayout = true
    }

    private func statusText(_ model: Model) -> String {
        if !model.translation.message.isEmpty { return model.translation.message }
        guard let source = model.source else { return "Working out what language this page is in…" }
        if source == model.target { return "This page is already in \(TranslationLanguage.name(source))." }
        switch model.availability {
        case .installed: return "Translated on this Mac. Nothing from the page is sent anywhere."
        case .downloadable: return PageTranslationManager.downloadMessage(source, model.target)
        case .unsupported: return PageTranslationManager.unsupportedMessage(source, model.target)
        case nil: return "Checking the languages on this Mac…"
        }
    }

    /// Disabled Scribble buttons draw like enabled ones, so they fade.
    private func setEnabled(_ button: NSButton, _ enabled: Bool) {
        button.isEnabled = enabled
        button.alphaValue = enabled ? 1 : 0.4
    }

    private func targetMenu() -> NSMenu {
        let menu = NSMenu()
        for code in model.targets {
            let title = TranslationLanguage.name(code)
            menu.addAction(title, "aere.translateTarget.\(code)") { [weak self] in self?.onChooseTarget?(code) }
            if code == model.target { menu.items.last?.state = .on }
        }
        return menu
    }

    @objc private func translateClicked() { onTranslate?() }
    @objc private func showOriginalClicked() { onShowOriginal?() }
    @objc private func settingsClicked() { onOpenSettings?() }
    @objc private func alwaysToggled() { onAlwaysTranslate?(alwaysToggle.isOn) }

    override func overlayDidDismiss() {
        onDismissed?()
        onDismissed = nil
    }

    // MARK: Layout

    static let width: CGFloat = 340
    private var innerWidth: CGFloat { Self.width - AereTheme.shadowOffset - 2 - 2 * Self.padding }

    private func height(of label: NSTextField, width: CGFloat) -> CGFloat {
        label.preferredMaxLayoutWidth = width
        return ceil(label.fittingSize.height)
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = innerWidth
        var h = 16 + titleLabel.fittingSize.height + 14
        h += height(of: summaryLabel, width: width) + 10
        h += targetPicker.intrinsicContentSize.height + 10
        h += height(of: statusLabel, width: width) + 12
        if !alwaysToggle.isHidden { h += 24 + 10 }
        if !settingsButton.isHidden { h += settingsButton.intrinsicContentSize.height + 8 }
        h += confirmButton.intrinsicContentSize.height
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(Self.width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        var y = rect.minY
        let summaryHeight = height(of: summaryLabel, width: rect.width)
        summaryLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: summaryHeight)
        y += summaryHeight + 10
        let pickerSize = targetPicker.intrinsicContentSize
        let toHeight = toLabel.fittingSize.height
        toLabel.frame = NSRect(x: rect.minX, y: y + (pickerSize.height - AereTheme.shadowOffset - toHeight) / 2,
                               width: 22, height: toHeight)
        targetPicker.frame = NSRect(x: rect.minX + 26, y: y, width: min(pickerSize.width, rect.width - 26),
                                    height: pickerSize.height)
        y += pickerSize.height + 10
        let statusHeight = height(of: statusLabel, width: rect.width)
        statusLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: statusHeight)
        y += statusHeight + 12
        if !alwaysToggle.isHidden {
            alwaysToggle.frame = NSRect(x: rect.minX - 3, y: y, width: 24, height: 24)
            let labelHeight = alwaysLabel.fittingSize.height
            alwaysLabel.frame = NSRect(x: rect.minX + 26, y: y + (24 - labelHeight) / 2, width: rect.width - 26,
                                       height: labelHeight)
            y += 24 + 10
        }
        if !settingsButton.isHidden {
            let size = settingsButton.intrinsicContentSize
            settingsButton.frame = NSRect(x: rect.minX, y: y, width: min(size.width, rect.width), height: size.height)
            y += size.height + 8
        }
        let confirm = confirmButton.intrinsicContentSize
        confirmButton.frame = NSRect(x: rect.maxX - confirm.width, y: y, width: confirm.width, height: confirm.height)
        let original = showOriginalButton.intrinsicContentSize
        showOriginalButton.frame = NSRect(x: rect.minX, y: y, width: min(original.width, confirmButton.frame.minX - 8 - rect.minX),
                                          height: original.height)
    }
}
