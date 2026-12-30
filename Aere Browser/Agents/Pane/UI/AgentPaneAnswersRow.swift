//
//  AgentPaneAnswersRow.swift
//  Aere Browser
//
//  (Question card, 2026-12-22) What the person answered to an agent's questions, in the chat that asked
//  (`AgentPaneCard.Kind.answered`): "You answered Codex", then each question's topic with its answer. A click folds it to
//  its first line. A secret or an answer for an MCP server's form says only that it was given.
//
//  Identifiers: the card `aere.card.<entry id>` (value: the answers), its first line `aere.card.<entry id>.fold`.
//

import AppKit
import SwiftUI

final class AgentPaneAnswersRow: AgentPaneRowView {
    let foldButton = NSButton(title: "", target: nil, action: nil)
    private let heading = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13, weight: .semibold), selectable: false)
    private var lines: [(topic: NSTextField, answer: NSTextField)] = []
    /// Which of these cards the person folded, so a row made again keeps it.
    var memory: AgentPaneExpansionMemory? { didSet { apply() } }
    private(set) var isFolded = false

    private static let pad: CGFloat = 12
    private static let textX: CGFloat = 36
    private var headHeight: CGFloat { style.room(36) }
    private static let shortTopic = 40

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        heading.maximumNumberOfLines = 1
        heading.lineBreakMode = .byTruncatingTail
        heading.setAccessibilityElement(false)
        foldButton.isTransparent = true
        foldButton.isBordered = false
        foldButton.target = self
        foldButton.action = #selector(foldPressed)
        foldButton.refusesFirstResponder = true
        [heading, foldButton].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) {
        let isSame = self.entry.kind == entry.kind
        super.update(entry)
        if !isSame { apply() }
    }

    override func restyle() {
        super.restyle()
        apply()
    }

    /// "You answered Codex", or that they skipped every question.
    static func title(agent: String, answers: [AgentPaneCard.Answered]) -> String {
        guard answers.allSatisfy(\.isSkipped) else { return "You answered \(agent)" }
        return answers.count == 1 ? "You skipped \(agent)’s question" : "You skipped \(agent)’s questions"
    }

    private func apply() {
        guard case .card(let card) = entry.kind, case .answered(let agent, let answers) = card.kind else { return }
        isFolded = memory.map { $0.foldedAnswers.contains(entry.id) } ?? isFolded
        lines.forEach { $0.topic.removeFromSuperview(); $0.answer.removeFromSuperview() }
        lines = isFolded ? [] : answers.map { answered in
            let topic = AgentPaneRowView.label(answered.topic, font: AereTheme.nsBodyFont(size: style.sized(12.5)), swatch: .inkSecondary, selectable: false)
            let isGiven = !answered.isSkipped && !answered.words.isEmpty
            let answer = AgentPaneRowView.label(AgentAttentionCaption.withoutMarks(answered.line), font: AereTheme.nsBodyFont(size: style.sized(12.5), weight: .medium),
                                                swatch: isGiven ? .ink : .inkSecondary)
            addSubview(topic)
            addSubview(answer)
            return (topic, answer)
        }
        heading.font = AereTheme.nsBodyFont(size: style.sized(13), weight: .semibold)
        heading.stringValue = Self.title(agent: agent, answers: answers)
        ScribbleLabels.identify(self, "aere.card.\(entry.id)", label: heading.stringValue)
        setAccessibilityValue(answers.map { "\($0.topic): \($0.line)" }.joined(separator: "\n"))
        ScribbleLabels.identify(foldButton, "aere.card.\(entry.id).fold", label: isFolded ? "Show the answers" : "Hide the answers")
        needsLayout = true
        needsDisplay = true
    }

    @objc private func foldPressed() {
        unfolding {
            isFolded.toggle()
            if isFolded { memory?.foldedAnswers.insert(entry.id) } else { memory?.foldedAnswers.remove(entry.id) }
            apply()
            onHeightChange?()
        }
    }

    // MARK: Layout

    override func height(forWidth width: CGFloat) -> CGFloat { measure(width: width, place: false) }

    override func layout() {
        super.layout()
        _ = measure(width: bounds.width, place: true)
    }

    private func measure(width: CGFloat, place: Bool) -> CGFloat {
        if place {
            heading.frame = NSRect(x: Self.textX - 2, y: (headHeight - style.room(18)) / 2, width: max(20, width - Self.textX - 32), height: style.room(18))
            foldButton.frame = NSRect(x: 0, y: 0, width: width, height: headHeight)
        }
        guard !lines.isEmpty else { return headHeight }
        // The topic beside its answer; above it in a narrow pane, or when it is a whole question (it had no short name).
        let inner = max(60, width - Self.textX - Self.pad)
        let isWide = inner >= 320 && lines.allSatisfy { $0.topic.stringValue.count <= Self.shortTopic }
        let topicWidth = isWide ? min(150, floor(inner * 0.34)) : inner
        let answerX = Self.textX + (isWide ? topicWidth + 12 : 0)
        let answerWidth = isWide ? inner - topicWidth - 12 : inner
        var y = headHeight
        for line in lines {
            let topicHeight = Self.textHeight(line.topic, width: topicWidth), answerHeight = Self.textHeight(line.answer, width: answerWidth)
            if place {
                line.topic.frame = NSRect(x: Self.textX - 2, y: y, width: topicWidth, height: topicHeight)
                line.answer.frame = NSRect(x: answerX - 2, y: isWide ? y : y + topicHeight, width: answerWidth, height: answerHeight)
            }
            y += (isWide ? max(topicHeight, answerHeight) : topicHeight + answerHeight) + 6
        }
        return y + 6
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let shape = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 13, cornerHeight: 13, transform: nil)
        ctx.addPath(shape)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(shape)
        ctx.setStrokeColor(AereTheme.Swatch.rowEdge.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let seed = AereTheme.seed(for: "aere.card.\(entry.id)")
        ctx.addPath(ScribblePen.checkmark(in: NSRect(x: Self.pad + 1, y: headHeight / 2 - 7, width: 15, height: 13), seed: seed).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker)
        ctx.strokePath()
        let glyph: ScribbleGlyph = isFolded ? .chevronDown : .chevronUp
        ctx.addPath(glyph.path(in: NSRect(x: bounds.width - 28, y: headHeight / 2 - 8, width: 16, height: 16), seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.strokePath()
    }
}
