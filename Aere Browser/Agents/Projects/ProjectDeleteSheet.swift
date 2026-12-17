//
//  ProjectDeleteSheet.swift
//  Aere Browser
//
//  (Agent experience PR B) The "Delete “Aere Site”?" sheet (`aere.projectDelete`, 440 pt; mockup 10-DeleteProject):
//  the project's stamp and the question; "THIS DELETES" with exact counts and "THIS KEEPS", each line with a mark;
//  in warning ink, the threads that are working; the copies with uncommitted changes and "Keep these copies (moved to
//  ~/.aere/kept)" (`aere.projectDelete.keepCopies`, on); (managing things) it comes up only when Undo can't bring everything
//  back or there are such copies; Cancel (Esc) and Delete project (red,
//  `aere.projectDelete.confirm`). No typing of the name: the 8 s Undo makes a slip recoverable.
//

import AppKit
import SwiftUI

@MainActor
final class ProjectDeleteSheetController: NSObject {
    let content: ProjectDeleteSheetView
    private var panel: NSPanel?
    private var done: ((Bool?) -> Void)?

    init(summary: ProjectDeletion.Summary, icon: ProjectIcon) {
        content = ProjectDeleteSheetView(summary: summary, icon: icon)
        super.init()
        content.onCancel = { [weak self] in self?.finish(nil) }
        content.onDelete = { [weak self] in
            guard let self else { return }
            self.finish(self.content.keepCopies)
        }
    }

    /// `done(keepCopies)` after Delete, `done(nil)` after Cancel.
    func begin(in window: NSWindow, done: @escaping (Bool?) -> Void) {
        self.done = done
        let size = content.fittingSize(width: ProjectDeleteSheetView.width)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .docModalWindow],
                            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = content
        panel.isReleasedWhenClosed = false
        self.panel = panel
        window.beginSheet(panel)
        panel.makeFirstResponder(content.cancelButton)
    }

    private func finish(_ result: Bool?) {
        if let panel, let parent = panel.sheetParent { parent.endSheet(panel) }
        panel = nil
        let done = self.done
        self.done = nil
        done?(result)
    }
}

final class ProjectDeleteSheetView: FlippedDrawnView {
    var onCancel: (() -> Void)?
    var onDelete: (() -> Void)?

    let summary: ProjectDeletion.Summary
    private let stamp = ProjectIconView()
    let titleLabel: NSTextField
    private let deletesHeading = ProjectSectionView.smallCaps("THIS DELETES")
    private let keepsHeading = ProjectSectionView.smallCaps("THIS KEEPS")
    let deleteLines: [NSTextField]
    let keepLines: [NSTextField]
    let warningLabel: NSTextField?
    let copiesHeading: NSTextField?
    let copyLines: [NSTextField]
    let keepCopiesBox: NSButton?
    let cancelButton: ScribbleNSButton
    let deleteButton: ScribbleNSButton

    static let width: CGFloat = 440
    static let padding: CGFloat = 24

    var keepCopies: Bool { keepCopiesBox.map { $0.state == .on } ?? true }

    init(summary: ProjectDeletion.Summary, icon: ProjectIcon) {
        self.summary = summary
        titleLabel = ScribbleLabels.body("Delete “\(summary.name)”?", size: 19, swatch: .ink, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        deleteLines = summary.deletes.enumerated().map { index, text in
            let label = ScribbleLabels.body(text, size: 13, swatch: .ink)
            ScribbleLabels.identify(label, "aere.projectDelete.deletes.\(index)", label: text)
            return label
        }
        keepLines = summary.keeps.enumerated().map { index, text in
            let label = ScribbleLabels.body(text, size: 13, swatch: .ink)
            ScribbleLabels.identify(label, "aere.projectDelete.keeps.\(index)", label: text)
            return label
        }
        if let warning = summary.workingWarning {
            let label = ScribbleLabels.body(warning, size: 13, swatch: .warningText)
            ScribbleLabels.identify(label, "aere.projectDelete.working", label: warning)
            warningLabel = label
        } else {
            warningLabel = nil
        }
        if let heading = summary.copiesHeading {
            let label = ScribbleLabels.body(heading, size: 13, swatch: .ink)
            ScribbleLabels.identify(label, "aere.projectDelete.copies", label: heading)
            copiesHeading = label
            copyLines = summary.copies.enumerated().map { index, copy in
                let line = ScribbleLabels.body(copy.line, size: 12, swatch: .inkSecondary)
                line.lineBreakMode = .byTruncatingMiddle
                ScribbleLabels.identify(line, "aere.projectDelete.copy.\(index)", label: copy.line)
                line.toolTip = copy.url.path
                return line
            }
            let box = NSButton(checkboxWithTitle: "Keep these copies (moved to ~/.aere/kept)", target: nil, action: nil)
            box.font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
            box.state = .on
            ScribbleLabels.identify(box, "aere.projectDelete.keepCopies", label: "Keep these copies")
            keepCopiesBox = box
        } else {
            copiesHeading = nil
            copyLines = []
            keepCopiesBox = nil
        }
        cancelButton = .make("Cancel", identifier: "aere.projectDelete.cancel", target: nil, action: nil)
        deleteButton = .make("Delete project", identifier: "aere.projectDelete.confirm", style: .primary, target: nil, action: nil)
        deleteButton.faceSwatch = .accent
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 400))
        ScribbleLabels.identify(self, "aere.projectDelete", label: "Delete “\(summary.name)”?")
        stamp.icon = icon
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        var views: [NSView] = [stamp, titleLabel, deletesHeading, keepsHeading, cancelButton, deleteButton]
        views += deleteLines + keepLines + copyLines
        views += [warningLabel, copiesHeading, keepCopiesBox].compactMap { $0 }
        views.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func cancelPressed() { onCancel?() }
    @objc private func deletePressed() { onDelete?() }

    func fittingSize(width: CGFloat) -> NSSize { NSSize(width: width, height: layoutContent(width: width, apply: false)) }

    override func layout() {
        super.layout()
        _ = layoutContent(width: bounds.width, apply: true)
    }

    private var warningRect: NSRect = .zero
    private var copiesRect: NSRect = .zero

    @discardableResult
    private func layoutContent(width: CGFloat, apply: Bool) -> CGFloat {
        let pad = Self.padding
        let inner = width - 2 * pad
        var y: CGFloat = pad
        func set(_ view: NSView, _ rect: NSRect) { if apply { view.frame = rect } }
        set(stamp, NSRect(x: pad, y: y, width: 28, height: 28))
        set(titleLabel, NSRect(x: pad + 38, y: y + 1, width: inner - 38, height: 26))
        y += 44
        set(deletesHeading, NSRect(x: pad, y: y, width: inner, height: 14))
        y += 22
        for line in deleteLines {
            set(line, NSRect(x: pad + 22, y: y, width: inner - 22, height: 18))
            y += 23
        }
        y += 12
        set(keepsHeading, NSRect(x: pad, y: y, width: inner, height: 14))
        y += 22
        for line in keepLines {
            set(line, NSRect(x: pad + 22, y: y, width: inner - 22, height: 18))
            y += 23
        }
        if let warningLabel {
            y += 10
            let box = NSRect(x: pad, y: y, width: inner, height: 36)
            if apply { warningRect = box }
            set(warningLabel, NSRect(x: pad + 36, y: y + 9, width: inner - 48, height: 18))
            y += 36
        } else if apply {
            warningRect = .zero
        }
        if let copiesHeading, let keepCopiesBox {
            y += 12
            let top = y
            y += 12
            set(copiesHeading, NSRect(x: pad + 12, y: y, width: inner - 24, height: 18))
            y += 24
            for line in copyLines {
                set(line, NSRect(x: pad + 12, y: y, width: inner - 24, height: 16))
                y += 20
            }
            y += 6
            set(keepCopiesBox, NSRect(x: pad + 10, y: y, width: inner - 20, height: 20))
            y += 20 + 12
            if apply { copiesRect = NSRect(x: pad, y: top, width: inner, height: y - top) }
        } else if apply {
            copiesRect = .zero
        }
        y += 22
        let buttonHeight: CGFloat = 32 + AereTheme.shadowOffset
        let deleteWidth = max(120, ceil(deleteButton.intrinsicContentSize.width))
        let cancelWidth = max(90, ceil(cancelButton.intrinsicContentSize.width))
        set(deleteButton, NSRect(x: width - pad - deleteWidth, y: y, width: deleteWidth, height: buttonHeight))
        set(cancelButton, NSRect(x: width - pad - deleteWidth - 12 - cancelWidth, y: y, width: cancelWidth, height: buttonHeight))
        y += buttonHeight + pad - 4
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        // A mark before each line: a bin for what goes, a tick for what stays.
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        for line in deleteLines {
            let r = NSRect(x: line.frame.minX - 19, y: line.frame.midY - 6, width: 10, height: 12)
            ctx.move(to: CGPoint(x: r.minX - 1, y: r.minY + 2)); ctx.addLine(to: CGPoint(x: r.maxX + 1, y: r.minY + 2))
            ctx.move(to: CGPoint(x: r.minX + 3, y: r.minY)); ctx.addLine(to: CGPoint(x: r.maxX - 3, y: r.minY))
            ctx.addRect(CGRect(x: r.minX + 1, y: r.minY + 3, width: r.width - 2, height: r.height - 3))
        }
        for line in keepLines {
            let x = line.frame.minX - 18, y = line.frame.midY
            ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x + 3.5, y: y + 3.5)); ctx.addLine(to: CGPoint(x: x + 10, y: y - 4))
        }
        ctx.strokePath()
        if warningRect != .zero {
            let warn = AereTheme.Swatch.warningText.cgColor(dark: dark)
            ctx.addPath(ScribblePen.roughRoundedRect(warningRect, radius: 6, seed: 11, wobble: 0.4, outline: false).cgPath)
            ctx.setStrokeColor(warn)
            ctx.setLineWidth(1.2)
            ctx.strokePath()
            // A triangle with "!" before the words.
            let t = CGRect(x: warningRect.minX + 12, y: warningRect.midY - 7, width: 14, height: 13)
            ctx.move(to: CGPoint(x: t.midX, y: t.minY)); ctx.addLine(to: CGPoint(x: t.maxX, y: t.maxY))
            ctx.addLine(to: CGPoint(x: t.minX, y: t.maxY)); ctx.closePath()
            ctx.move(to: CGPoint(x: t.midX, y: t.minY + 4.5)); ctx.addLine(to: CGPoint(x: t.midX, y: t.maxY - 4.5))
            ctx.strokePath()
        }
        if copiesRect != .zero {
            ctx.addPath(ScribblePen.roughRoundedRect(copiesRect, radius: 6, seed: 12, wobble: 0.4, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.12)!)
            ctx.fillPath()
        }
    }
}
