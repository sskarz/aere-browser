//
//  SiteSearchEditorView.swift
//  Aere Browser
//
//  (M13b) Settings ▸ Site Search (`aere.siteSearchEditor`): the Command Bar's site-search keywords. Each row
//  (`aere.siteSearchEditor.row.<keyword>`) shows the keyword in a chip, the site's name and its URL, with Edit and
//  Delete (`aere.siteSearchEditor.edit.<keyword>` / `.delete.<keyword>`). The form below adds a site or, after
//  Edit, saves changes to it: Keyword / Name / URL with %s fields (`aere.siteSearchEditor.keywordField`,
//  `.nameField`, `.urlField`), Add or Save (`aere.siteSearchEditor.save`), Cancel while editing
//  (`aere.siteSearchEditor.cancel`); what's wrong shows in `aere.siteSearchEditor.message`. Restore Defaults
//  (`aere.siteSearchEditor.restoreDefaults`) puts the shipped list back.
//

import AppKit
import Foundation
import SwiftUI

/// One site: keyword chip, name, URL, Edit, Delete.
final class SiteSearchRowView: ScribbleDrawnView {
    let engine: SiteSearchEngine
    let editButton: ScribbleNSButton
    let deleteButton: ScribbleNSButton
    private let keywordLabel: NSTextField
    private let nameLabel: NSTextField
    private let urlLabel: NSTextField

    static let height: CGFloat = 48

    init(engine: SiteSearchEngine, target: AnyObject, edit: Selector, delete: Selector) {
        self.engine = engine
        editButton = ScribbleNSButton.make("Edit", identifier: "aere.siteSearchEditor.edit.\(engine.keyword)", target: target,
                                           action: edit)
        editButton.setAccessibilityLabel("Edit \(engine.name)")
        deleteButton = ScribbleNSButton.make("Delete", identifier: "aere.siteSearchEditor.delete.\(engine.keyword)",
                                             target: target, action: delete)
        deleteButton.setAccessibilityLabel("Delete \(engine.name)")
        keywordLabel = ScribbleLabels.body(engine.keyword, size: 12, swatch: .ink, weight: .bold)
        nameLabel = ScribbleLabels.body(engine.name, size: 13, swatch: .ink, weight: .medium)
        urlLabel = ScribbleLabels.body(engine.template, size: 11, swatch: .inkSecondary)
        urlLabel.lineBreakMode = .byTruncatingMiddle
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.siteSearchEditor.row.\(engine.keyword)",
                                label: "\(engine.keyword): \(engine.name)")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(engine.template)
        [keywordLabel, nameLabel, urlLabel, editButton, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private var chipRect: NSRect {
        let width = min(96, ceil(keywordLabel.fittingSize.width) + 20)
        return NSRect(x: 2, y: (bounds.height - 26) / 2, width: width, height: 26)
    }

    override func layout() {
        super.layout()
        let chip = chipRect
        let keywordHeight = keywordLabel.fittingSize.height
        keywordLabel.frame = NSRect(x: chip.minX + 10, y: chip.midY - keywordHeight / 2, width: chip.width - 18,
                                    height: keywordHeight)
        let deleteWidth = deleteButton.intrinsicContentSize.width
        deleteButton.frame = NSRect(x: bounds.width - deleteWidth, y: (bounds.height - 34) / 2, width: deleteWidth, height: 34)
        let editWidth = editButton.intrinsicContentSize.width
        editButton.frame = NSRect(x: deleteButton.frame.minX - 6 - editWidth, y: deleteButton.frame.minY, width: editWidth,
                                  height: 34)
        let textX = max(chip.maxX + 12, 110)
        let textWidth = max(0, editButton.frame.minX - 10 - textX)
        let nameHeight = nameLabel.fittingSize.height
        let urlHeight = urlLabel.fittingSize.height
        let top = (bounds.height - nameHeight - urlHeight) / 2
        nameLabel.frame = NSRect(x: textX, y: top, width: textWidth, height: nameHeight)
        urlLabel.frame = NSRect(x: textX, y: top + nameHeight, width: textWidth, height: urlHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        // The keyword in a small paper chip, like the Command Bar's "Search <site>" chip.
        ScribbleCardPainter.drawCard(ctx, rect: chipRect.insetBy(dx: 1, dy: 1),
                                     seed: AereTheme.seed(for: "siteSearchChip.\(engine.keyword)"), dark: dark, radius: 8,
                                     offset: AereTheme.compactShadowOffset - 1, face: .paper,
                                     lineWidth: AereTheme.hairline + 0.3, wobble: 0.4)
    }
}

final class SiteSearchEditorView: ScribbleDrawnView, AereSettingsPage {
    private let titleLabel = ScribbleLabels.title("Site Search", size: 22)
    private let hintLabel = ScribbleLabels.body("Type a keyword in the Command Bar, then press Tab to search that site.",
                                                size: 12)
    private(set) var restoreButton: ScribbleNSButton!
    let scrollView = NSScrollView()
    private let document = SettingsListDocumentView()
    private(set) var rows: [SiteSearchRowView] = []
    private let formTitle = ScribbleLabels.body("Add a site", size: 13, swatch: .ink, weight: .semibold)
    let keywordBox = ScribbleFieldBox(identifier: "aere.siteSearchEditor.keywordField", placeholder: "Keyword")
    let nameBox = ScribbleFieldBox(identifier: "aere.siteSearchEditor.nameField", placeholder: "Name")
    let urlBox = ScribbleFieldBox(identifier: "aere.siteSearchEditor.urlField",
                                  placeholder: "URL with %s for the search, e.g. https://example.com/search?q=%s")
    private(set) var saveButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    let banner = ScribbleBanner(identifier: "aere.siteSearchEditor.message")
    /// The site being edited (nil: the form adds one).
    private(set) var editingID: UUID?
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.siteSearchEditor", label: "Site Search")
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.maximumNumberOfLines = 2
        restoreButton = ScribbleNSButton.make("Restore Defaults", identifier: "aere.siteSearchEditor.restoreDefaults",
                                              target: self, action: #selector(restoreAction))
        saveButton = ScribbleNSButton.make("Add", identifier: "aere.siteSearchEditor.save", style: .primary, target: self,
                                           action: #selector(saveAction))
        cancelButton = ScribbleNSButton.make("Cancel", identifier: "aere.siteSearchEditor.cancel", target: self,
                                             action: #selector(cancelAction))
        cancelButton.isHidden = true
        ScribbleLabels.identify(scrollView, "aere.siteSearchEditor.list", label: "Sites")
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = document
        for box in [keywordBox, nameBox, urlBox] {
            // Return in any field saves (only Return: leaving a field must not try to save a half-typed site).
            box.field.cell?.sendsActionOnEndEditing = false
            box.field.target = self
            box.field.action = #selector(saveAction)
        }
        [titleLabel, hintLabel, restoreButton!, scrollView, formTitle, keywordBox, nameBox, urlBox, saveButton!,
         cancelButton!, banner].forEach(addSubview)
        observers.append(NotificationCenter.default.addObserver(forName: SiteSearchSettings.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }

    override var isFlipped: Bool { true }

    func row(forKeyword keyword: String) -> SiteSearchRowView? { rows.first { $0.engine.keyword == keyword } }

    /// Rebuilds the rows from the saved list.
    func refresh() {
        let engines = AereSettings.shared.siteSearch.engines
        if rows.map(\.engine) != engines {
            rows.forEach { $0.removeFromSuperview() }
            rows = engines.map {
                SiteSearchRowView(engine: $0, target: self, edit: #selector(editAction(_:)), delete: #selector(deleteAction(_:)))
            }
            rows.forEach(document.addSubview)
        }
        if let editingID, AereSettings.shared.siteSearch.engine(id: editingID) == nil { endEditing() }
        needsLayout = true
    }

    // MARK: Actions

    @objc private func saveAction() {
        let problem = AereSettings.shared.siteSearch.save(keyword: keywordBox.field.stringValue, name: nameBox.field.stringValue,
                                                          template: urlBox.field.stringValue, replacing: editingID)
        if let problem {
            banner.message = problem.message
            needsLayout = true
            return
        }
        endEditing()
    }

    @objc private func cancelAction() { endEditing() }

    @objc private func editAction(_ sender: ScribbleNSButton) {
        guard let row = rows.first(where: { $0.editButton === sender }) else { return }
        editingID = row.engine.id
        keywordBox.field.stringValue = row.engine.keyword
        nameBox.field.stringValue = row.engine.name
        urlBox.field.stringValue = row.engine.template
        formTitle.stringValue = "Edit \(row.engine.name)"
        saveButton.title = "Save"
        saveButton.setAccessibilityLabel("Save")
        cancelButton.isHidden = false
        banner.message = nil
        needsLayout = true
    }

    @objc private func deleteAction(_ sender: ScribbleNSButton) {
        guard let row = rows.first(where: { $0.deleteButton === sender }) else { return }
        AereSettings.shared.siteSearch.remove(id: row.engine.id)
    }

    @objc private func restoreAction() {
        AereSettings.shared.siteSearch.restoreDefaults()
        endEditing()
    }

    private func endEditing() {
        editingID = nil
        for box in [keywordBox, nameBox, urlBox] { box.field.stringValue = "" }
        formTitle.stringValue = "Add a site"
        saveButton.title = "Add"
        saveButton.setAccessibilityLabel("Add")
        cancelButton.isHidden = true
        banner.message = nil
        needsLayout = true
    }

    // MARK: Layout and drawing

    override func layout() {
        super.layout()
        let x: CGFloat = 28
        let width = bounds.width - 2 * x
        let titleSize = titleLabel.fittingSize
        titleLabel.frame = NSRect(x: x, y: 20, width: titleSize.width + 2, height: titleSize.height)
        let restoreWidth = restoreButton.intrinsicContentSize.width
        restoreButton.frame = NSRect(x: bounds.width - x - restoreWidth, y: titleLabel.frame.midY - 17, width: restoreWidth,
                                     height: 34)
        var y = titleLabel.frame.maxY + 12
        hintLabel.preferredMaxLayoutWidth = width
        let hintHeight = hintLabel.fittingSize.height
        hintLabel.frame = NSRect(x: x, y: y, width: width, height: hintHeight)
        y += hintHeight + 8

        // The form sits at the bottom; the list takes the room above it.
        let bannerHeight = banner.isHidden ? 0 : banner.height(forWidth: width) + 4
        let formHeight: CGFloat = 22 + 36 + 8 + 36 + 10 + 34 + bannerHeight
        let formTop = bounds.height - 16 - formHeight
        scrollView.frame = NSRect(x: x - 6, y: y + 2, width: width + 12, height: max(60, formTop - 14 - y))
        let rowWidth = scrollView.contentSize.width - 18
        var rowY: CGFloat = 4
        for row in rows {
            row.frame = NSRect(x: 6, y: rowY, width: rowWidth, height: SiteSearchRowView.height)
            rowY += SiteSearchRowView.height
        }
        document.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width, height: rowY + 6)

        var formY = scrollView.frame.maxY + 14
        let formTitleHeight = formTitle.fittingSize.height
        formTitle.frame = NSRect(x: x, y: formY, width: width, height: formTitleHeight)
        formY += 22
        keywordBox.frame = NSRect(x: x, y: formY, width: 110, height: 36)
        nameBox.frame = NSRect(x: keywordBox.frame.maxX + 10, y: formY, width: width - 120, height: 36)
        formY += 36 + 8
        urlBox.frame = NSRect(x: x, y: formY, width: width, height: 36)
        formY += 36 + 10
        let saveWidth = max(76, saveButton.intrinsicContentSize.width)
        saveButton.frame = NSRect(x: x, y: formY, width: saveWidth, height: 34)
        cancelButton.frame = NSRect(x: saveButton.frame.maxX + 10, y: formY, width: cancelButton.intrinsicContentSize.width,
                                    height: 34)
        formY += 34 + 4
        if !banner.isHidden {
            banner.frame = NSRect(x: x, y: formY, width: width, height: banner.height(forWidth: width))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: dark, scale: window?.backingScaleFactor ?? 2)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: titleLabel.fittingSize.width,
                                          seed: AereTheme.seed(for: "siteSearchEditor.title"), dark: dark)
        for y in [scrollView.frame.minY - 1, scrollView.frame.maxY + 4] {
            ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
                from: CGPoint(x: scrollView.frame.minX + 6, y: y), to: CGPoint(x: scrollView.frame.maxX - 6, y: y),
                seed: AereTheme.seed(for: "siteSearchEditor.rule\(Int(y))"), wobble: 0.5)).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.hairline)
            ctx.strokePath()
        }
    }
}
