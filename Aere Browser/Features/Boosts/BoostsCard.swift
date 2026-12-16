//
//  BoostsCard.swift
//  Aere Browser
//
//  (M6) The Boost editor for the selected page's origin: CSS and JS fields, on/off, Save, Zap (pick an
//  element to hide for good) and Delete. An in-window overlay card opened from the address pill's bolt
//  button or the Command Bar ("Boost This Site").
//

import AppKit
import Foundation

final class BoostsCard: OverlayCardView {
    let cssBox = ScribbleCodeBox(identifier: "aere.boostsCSSInput", placeholder: "CSS — e.g. body { font-size: 18px; }")
    let jsBox = ScribbleCodeBox(identifier: "aere.boostsJSInput", placeholder: "JavaScript — runs in its own world after load")
    let enabledToggle: ScribbleToggle
    private let enabledLabel = ScribbleLabels.body("Touch-up on", size: 13, swatch: .ink, weight: .medium)
    private let originLabel: NSTextField
    private let cssCaption = ScribbleLabels.body("CSS", size: 11, weight: .semibold)
    private let jsCaption = ScribbleLabels.body("JavaScript", size: 11, weight: .semibold)
    private(set) var saveButton: ScribbleNSButton!
    private(set) var zapButton: ScribbleNSButton!
    private(set) var deleteButton: ScribbleNSButton!
    private(set) var allButton: ScribbleNSButton!

    var onSave: ((_ css: String, _ js: String, _ enabled: Bool) -> Void)?
    var onToggle: ((Bool) -> Void)?
    var onZap: (() -> Void)?
    var onDelete: (() -> Void)?
    var onShowAll: (() -> Void)?

    /// `canZap`: the site is in front, so an element can be picked on it.
    init(origin: String, boost: BoostRecord?, canZap: Bool) {
        originLabel = ScribbleLabels.body(origin, size: 12)
        enabledToggle = ScribbleToggle(identifier: "aere.boostsToggle", label: "Touch-up on", isOn: boost?.isEnabled ?? true)
        super.init(identifier: "aere.boostsEditor", title: "Touch-up")
        originLabel.lineBreakMode = .byTruncatingMiddle
        cssBox.text = boost?.css ?? ""
        jsBox.text = boost?.js ?? ""
        enabledToggle.target = self
        enabledToggle.action = #selector(toggled)
        saveButton = .make("Save", identifier: "aere.boostsSaveButton", style: .primary, target: self, action: #selector(saveClicked))
        zapButton = .make("Zap an Element", identifier: "aere.boostsZapButton", target: self, action: #selector(zapClicked))
        deleteButton = .make("Delete", identifier: "aere.boostsDeleteButton", target: self, action: #selector(deleteClicked))
        deleteButton.isHidden = boost == nil
        deleteButton.removesAtOnce = true
        zapButton.isHidden = !canZap
        allButton = .make("All Touch-ups…", identifier: "aere.boostsAllButton", target: self, action: #selector(allClicked))
        [originLabel, enabledToggle, enabledLabel, cssCaption, cssBox, jsCaption, jsBox, saveButton, zapButton, deleteButton, allButton]
            .forEach(addSubview)
        focus(cssBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func toggled() { onToggle?(enabledToggle.isOn) }
    @objc private func saveClicked() { onSave?(cssBox.text, jsBox.text, enabledToggle.isOn) }
    @objc private func zapClicked() { onZap?() }
    @objc private func deleteClicked() { onDelete?() }
    @objc private func allClicked() { onShowAll?() }

    // MARK: Layout

    private let width: CGFloat = 460
    private let boxHeight: CGFloat = 96

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14
        h += 30 + 2 * (20 + boxHeight + 10) + saveButton.intrinsicContentSize.height
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        let titleWidth = titleLabel.attributedStringValue.size().width
        originLabel.frame = NSRect(x: titleLabel.frame.minX + titleWidth + 12, y: titleLabel.frame.midY - 7,
                                   width: max(0, faceRect.maxX - Self.padding - (titleLabel.frame.minX + titleWidth + 12)),
                                   height: originLabel.fittingSize.height)
        enabledToggle.frame = NSRect(x: rect.minX - 3, y: rect.minY, width: 24, height: 24)
        let labelHeight = enabledLabel.fittingSize.height
        enabledLabel.frame = NSRect(x: rect.minX + 28, y: rect.minY + (24 - labelHeight) / 2, width: 200, height: labelHeight)
        let all = allButton.intrinsicContentSize
        allButton.frame = NSRect(x: rect.maxX - all.width, y: rect.minY - 6, width: all.width, height: all.height)
        var y = rect.minY + 30
        for (caption, box) in [(cssCaption, cssBox), (jsCaption, jsBox)] {
            caption.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: caption.fittingSize.height)
            y += 20
            box.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: boxHeight)
            y += boxHeight + 10
        }
        let save = saveButton.intrinsicContentSize
        saveButton.frame = NSRect(x: rect.maxX - save.width, y: y, width: save.width, height: save.height)
        let zap = zapButton.intrinsicContentSize
        zapButton.frame = NSRect(x: rect.minX, y: y, width: zap.width, height: zap.height)
        let delete = deleteButton.intrinsicContentSize
        deleteButton.frame = NSRect(x: saveButton.frame.minX - 8 - delete.width, y: y, width: delete.width, height: delete.height)
    }
}
