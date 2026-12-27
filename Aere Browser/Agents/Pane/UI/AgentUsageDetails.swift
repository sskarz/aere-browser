//
//  AgentUsageDetails.swift
//  Aere Browser
//
//  (2026-12-27, docs/features/inkwell.md) What unfolds under "Tokens" in the Inkwell menu: the tokens of the last reply or of the whole
//  chat as one bar with what each part of it is, the models they went to, the chat's price at API rates, and the account's last days.
//  Only what the agent reported (`RemoteUsage`, which Aere Agents on the iPhone shows the same way).
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

extension RemoteUsage.Tokens.Part.Kind {
    /// The phone has the same in `Usage.swift`.
    var swatch: AereTheme.Swatch {
        switch self {
        case .cacheRead: .init(light: 0xCBC7BC, dark: 0x55524B)
        case .cacheWrite: .init(light: 0x85817A, dark: 0x97938A)
        case .newInput, .input: .ink
        case .answer: .accent
        case .thinking: .init(light: 0xEBA9A2, dark: 0x8C3F3F)
        }
    }
}

final class AgentUsageDetailsView: FlippedDrawnView {
    typealias Span = RemoteUsage.Span
    typealias Tokens = RemoteUsage.Tokens

    private(set) var usage = RemoteUsage(agent: "")
    /// The one picked; `shownSpan` when the agent has it.
    private(set) var span = Span.reply
    var onSpan: ((Span) -> Void)?
    /// It needs another height now.
    var onResize: (() -> Void)?
    /// 0: the last reply, 1: the whole chat.
    private let side = InkTween(0)
    private let buttons = [Span.reply, .whole].map { AgentUsageSpanButton($0) }
    private var hoveredDay: Int? { didSet { if hoveredDay != oldValue { needsDisplay = true } } }
    private var daysArea: NSTrackingArea?

    private static let nameFont = AereTheme.nsBodyFont(size: 12)
    private static let countFont = AereTheme.nsBodyFont(size: 12, weight: .semibold)
    private static let switchFont = AereTheme.nsBodyFont(size: 11.5, weight: .semibold)
    private static let margin: CGFloat = 10
    private static let head: CGFloat = 26
    private static let bar: CGFloat = 16
    private static let line: CGFloat = 21
    private static let gap: CGFloat = 16
    private static let chart: CGFloat = 48
    private static let swatchRoom: CGFloat = 16

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        ScribbleLabels.identify(self, "aere.agentPane.usage.tokens", label: "Tokens")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        for button in buttons {
            button.target = self
            button.action = #selector(spanPressed(_:))
            addSubview(button)
        }
        side.onStep = { [weak self] in
            self?.needsDisplay = true
            self?.onResize?()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ usage: RemoteUsage, span: Span) {
        if usage != self.usage { (self.usage, columns) = (usage, Self.columns(of: usage)) }
        self.span = span
        if let hoveredDay, hoveredDay >= days.count { self.hoveredDay = nil }
        let shown = shownSpan
        side.go(to: shown == .whole ? 1 : 0, in: self)
        for button in buttons {
            button.isHidden = usage.spans.count < 2
            button.setAccessibilityValue(button.span == shown ? "on" : "off")
        }
        setAccessibilityValue(words)
        needsLayout = true
        needsDisplay = true
    }

    private var shownSpan: Span? { usage.span(span) }
    private var days: [RemoteUsage.Day] { usage.days ?? [] }

    static func name(_ span: Span) -> String { span == .reply ? "Last reply" : "Whole chat" }

    /// All of it that shows, for VoiceOver (and tests).
    var words: String {
        var words: [String] = []
        if let shown = shownSpan, let tokens = usage.tokens(shown) {
            words.append(Self.name(shown))
            words += tokens.parts.map { "\($0.name) \(RemoteUsageText.count($0.count))" }
            words += (tokens.models ?? []).map { "\($0.name) \(RemoteUsageText.count($0.total))" }
        }
        if let price = usage.atRates { words.append("This chat at API rates \(price)") }
        if let day = days.last { words.append("All chats, \(Self.dayLine(day))") }
        return words.joined(separator: ", ")
    }

    private static func dayLine(_ day: RemoteUsage.Day) -> String { "\(RemoteUsageText.day(day.date)), \(RemoteUsageText.count(day.tokens))" }

    @objc private func spanPressed(_ sender: AgentUsageSpanButton) { onSpan?(sender.span) }

    // MARK: Sizes

    /// How wide the names and numbers of the two columns are, in either span, so that nothing moves aside between them.
    private var columns: (read: CGFloat, written: CGFloat) = (0, 0)

    private static func columns(of usage: RemoteUsage) -> (read: CGFloat, written: CGFloat) {
        func widest(_ isWritten: Bool) -> CGFloat {
            usage.spans.compactMap { usage.tokens($0) }.flatMap(\.parts).filter { $0.isWritten == isWritten }.map { part in
                swatchRoom + width(part.name, nameFont) + 8 + width(RemoteUsageText.count(part.count), countFont)
            }.max() ?? 0
        }
        return (widest(false), widest(true))
    }

    /// The width with the two columns side by side.
    var fullWidth: CGFloat {
        let (read, written) = columns
        return ceil(read + written + (read > 0 && written > 0 ? Self.gap : 0)) + 2 * Self.margin
    }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }

    private struct Heights {
        var bar: CGFloat = 0
        var legend: CGFloat = 0
        var models: CGFloat = 0
    }

    private func heights(of span: Span, width: CGFloat) -> Heights {
        guard let tokens = usage.tokens(span) else { return Heights() }
        let written = tokens.parts.filter(\.isWritten).count, read = tokens.parts.count - written
        let lines = width >= fullWidth ? max(read, written) : read + written
        let models = tokens.models?.count ?? 0
        return Heights(bar: tokens.addsUp ? Self.bar + 8 : 0, legend: CGFloat(lines) * Self.line, models: models == 0 ? 0 : CGFloat(models) * Self.line + 11)
    }

    /// Between the two spans' heights while one goes over into the other.
    private func heightsNow(width: CGFloat) -> Heights {
        guard usage.spans.count > 1 else { return shownSpan.map { heights(of: $0, width: width) } ?? Heights() }
        let reply = heights(of: .reply, width: width), whole = heights(of: .whole, width: width)
        return Heights(bar: between(reply.bar, whole.bar), legend: between(reply.legend, whole.legend), models: between(reply.models, whole.models))
    }

    private var place: CGFloat { min(1, max(0, side.value)) }
    private func between(_ reply: CGFloat, _ whole: CGFloat) -> CGFloat { reply + (whole - reply) * place }

    private var headHeight: CGFloat { shownSpan == nil ? 0 : Self.head + 8 }
    private var priceHeight: CGFloat { usage.atRates == nil ? 0 : Self.line + 11 }
    private var daysHeight: CGFloat { days.isEmpty ? 0 : 11 + Self.line + 5 + Self.chart + 4 }

    func height(forWidth width: CGFloat) -> CGFloat {
        let now = heightsNow(width: width)
        return headHeight + now.bar + now.legend + now.models + priceHeight + daysHeight + 6
    }

    // MARK: Laying out

    private var switchFrame: CGRect {
        let half = max(Self.width(Self.name(.reply), Self.switchFont), Self.width(Self.name(.whole), Self.switchFont)) + 20
        return CGRect(x: bounds.width - Self.margin - 2 * half, y: 2, width: 2 * half, height: 23)
    }

    override func layout() {
        super.layout()
        let (left, right) = switchFrame.divided(atDistance: switchFrame.width / 2, from: .minXEdge)
        for (button, frame) in zip(buttons, [left, right]) { button.frame = frame }
    }

    /// Where the bars stand. (It doesn't depend on how far this is unfolded.)
    private var chartFrame: CGRect {
        CGRect(x: Self.margin, y: height(forWidth: bounds.width) - 10 - Self.chart, width: bounds.width - 2 * Self.margin, height: Self.chart)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let daysArea { removeTrackingArea(daysArea) }
        daysArea = nil
        guard !days.isEmpty else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        daysArea = area
    }

    override func mouseMoved(with event: NSEvent) { point(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hoveredDay = nil }

    func point(at spot: CGPoint) {
        let chart = chartFrame
        guard !days.isEmpty, chart.insetBy(dx: 0, dy: -4).contains(spot) else { return hoveredDay = nil }
        hoveredDay = min(days.count - 1, Int((spot.x - chart.minX) / (chart.width / CGFloat(days.count))))
    }

    /// What the line over the days says now.
    var dayWords: String { days.isEmpty ? "" : Self.dayLine(days[hoveredDay ?? days.count - 1]) }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), now = heightsNow(width: bounds.width)
        var y: CGFloat = 0
        if shownSpan != nil {
            drawHead(ctx, dark: dark)
            y += headHeight
            drawBar(ctx, y: y, height: now.bar, dark: dark)
            y += now.bar
            faded(ctx) { drawLegend(ctx, $0, y: y, dark: dark) }
            y += now.legend
            faded(ctx) { drawModels(ctx, $0, y: y, dark: dark) }
            y += now.models
        }
        if let price = usage.atRates {
            rule(ctx, y: y + 5, dark: dark)
            row("This chat at API rates", price, x: Self.margin, width: bounds.width - 2 * Self.margin, y: y + 11, isBold: true, dark: dark)
            y += priceHeight
        }
        if !days.isEmpty {
            rule(ctx, y: y + 5, dark: dark)
            // (As the menu's own headings, `AgentPaneMenuRow`.)
            ("ALL CHATS, BY DAY" as NSString).draw(at: NSPoint(x: Self.margin, y: y + 15.5), withAttributes: [
                .font: AereTheme.nsBodyFont(size: 10, weight: .bold), .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark), .kern: 0.6,
            ])
            let said = dayWords
            text(said, Self.nameFont, .inkSecondary, x: bounds.width - Self.margin - Self.width(said, Self.nameFont), y: y + 14, dark: dark)
            drawDays(ctx, dark: dark)
        }
    }

    /// Draws the span that shows; both while one goes over into the other.
    private func faded(_ ctx: CGContext, _ draw: (Span) -> Void) {
        for span in usage.spans {
            let opacity = usage.spans.count < 2 ? 1 : span == .whole ? place : 1 - place
            guard opacity > 0 else { continue }
            ctx.saveGState()
            ctx.setAlpha(opacity)
            draw(span)
            ctx.restoreGState()
        }
    }

    private func drawHead(_ ctx: CGContext, dark: Bool) {
        guard usage.spans.count > 1 else {
            text(Self.name(shownSpan ?? .reply), Self.nameFont, .inkSecondary, x: Self.margin, y: 6, dark: dark)
            return
        }
        let frame = switchFrame, half = frame.width / 2
        let outline = ScribblePen.roughRoundedRect(frame.insetBy(dx: 0.8, dy: 0.8), radius: 9, seed: 41, wobble: 0.2, outline: false).cgPath
        let thumb = CGRect(x: frame.minX + half * place, y: frame.minY, width: half, height: frame.height)
        ctx.saveGState()
        ctx.addPath(outline)
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.fill(thumb)
        ctx.restoreGState()
        // The words change colour where the thumb is.
        func names(_ swatch: AereTheme.Swatch) {
            for (index, span) in [Span.reply, .whole].enumerated() {
                let name = Self.name(span)
                text(name, Self.switchFont, swatch, x: frame.minX + half * CGFloat(index) + (half - Self.width(name, Self.switchFont)) / 2, y: frame.minY + 4.5, dark: dark)
            }
        }
        names(.ink)
        ctx.saveGState()
        ctx.clip(to: thumb)
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.addPath(outline)
        ctx.fillPath()
        names(.card)
        ctx.restoreGState()
        ScribbleFlat.stroke(ctx, outline, .ink, width: 1.4, dark: dark)
    }

    /// Each part's start and width, for every kind (nothing: no width).
    private func spots(of span: Span, in frame: CGRect) -> [(x: CGFloat, width: CGFloat)] {
        let tokens = usage.tokens(span), parts = tokens?.addsUp == true ? tokens?.parts ?? [] : []
        let shares = Tokens.Part.Kind.allCases.map { kind in Double(parts.first { $0.kind == kind }?.count ?? 0) }
        return Tokens.spots(shares, in: Double(frame.width)).map { (x: frame.minX + CGFloat($0.start), width: CGFloat($0.width)) }
    }

    private func drawBar(_ ctx: CGContext, y: CGFloat, height: CGFloat, dark: Bool) {
        guard height > 1 else { return }
        let frame = CGRect(x: Self.margin, y: y, width: bounds.width - 2 * Self.margin, height: Self.bar)
        let spans = usage.spans.filter { usage.tokens($0)?.addsUp == true }
        guard let first = spans.first else { return }
        // From an agent whose other count can't be drawn: it comes and goes.
        let opacity = spans.count > 1 || usage.spans.count < 2 ? 1 : first == .whole ? place : 1 - place
        let from = spots(of: first, in: frame), to = spots(of: spans.last ?? first, in: frame)
        let outline = ScribblePen.roughRoundedRect(frame.insetBy(dx: 0.8, dy: 0.8), radius: 7, seed: 43, wobble: 0.2, outline: false).cgPath
        ctx.saveGState()
        ctx.setAlpha(opacity)
        ctx.saveGState()
        ctx.addPath(outline)
        ctx.clip()
        for (index, kind) in Tokens.Part.Kind.allCases.enumerated() {
            let x = between(from[index].x, to[index].x), width = between(from[index].width, to[index].width)
            guard width > 0.2 else { continue }
            ctx.setFillColor(kind.swatch.cgColor(dark: dark))
            ctx.fill(CGRect(x: x, y: frame.minY, width: width, height: frame.height))
        }
        ctx.restoreGState()
        ScribbleFlat.stroke(ctx, outline, .ink, width: 1.4, dark: dark)
        ctx.restoreGState()
    }

    private func drawLegend(_ ctx: CGContext, _ span: Span, y: CGFloat, dark: Bool) {
        guard let parts = usage.tokens(span)?.parts, !parts.isEmpty else { return }
        let width = bounds.width - 2 * Self.margin, isWide = bounds.width >= fullWidth
        let read = parts.filter { !$0.isWritten }, written = parts.filter(\.isWritten)
        let needs = columns, spare = max(0, width - needs.read - needs.written - Self.gap) / 2
        let first = isWide && needs.read > 0 && needs.written > 0 ? needs.read + spare : width
        func column(_ parts: [Tokens.Part], x: CGFloat, width: CGFloat, y: CGFloat) {
            for (index, part) in parts.enumerated() {
                let top = y + CGFloat(index) * Self.line
                let mark = CGRect(x: x + 0.5, y: top + 5.5, width: 10, height: 10)
                ScribbleFlat.fill(ctx, ScribblePen.roughRoundedRect(mark, radius: 3.5, seed: 47 + index, wobble: 0.2, outline: false).cgPath, part.kind.swatch, dark: dark)
                row(part.name, RemoteUsageText.count(part.count), x: x + Self.swatchRoom, width: width - Self.swatchRoom, y: top, isBold: true, dark: dark)
            }
        }
        column(read, x: Self.margin, width: first, y: y)
        if isWide {
            let x = read.isEmpty && needs.read == 0 ? Self.margin : Self.margin + first + Self.gap
            column(written, x: x, width: bounds.width - Self.margin - x, y: y)
        } else {
            column(written, x: Self.margin, width: width, y: y + CGFloat(read.count) * Self.line)
        }
    }

    private func drawModels(_ ctx: CGContext, _ span: Span, y: CGFloat, dark: Bool) {
        guard let models = usage.tokens(span)?.models, !models.isEmpty else { return }
        rule(ctx, y: y + 5, dark: dark)
        for (index, model) in models.enumerated() {
            row(model.name, RemoteUsageText.count(model.total), x: Self.margin, width: bounds.width - 2 * Self.margin, y: y + 11 + CGFloat(index) * Self.line, dark: dark)
        }
    }

    private func drawDays(_ ctx: CGContext, dark: Bool) {
        let frame = chartFrame, step = frame.width / CGFloat(days.count), most = CGFloat(max(1, days.map(\.tokens).max() ?? 1))
        let picked = hoveredDay ?? days.count - 1
        for (index, day) in days.enumerated() {
            let height = max(2, frame.height * CGFloat(day.tokens) / most)
            // (Never wider than a finger's width of ink, when there are only a few.)
            let width = min(22, step - 4), column = CGRect(x: frame.minX + step * CGFloat(index) + (step - width) / 2, y: frame.maxY - height, width: width, height: height)
            let radius = min(3, height / 2, width / 2)
            ScribbleFlat.fill(ctx, CGPath(roundedRect: column, cornerWidth: radius, cornerHeight: radius, transform: nil),
                              index == picked ? .ink : Tokens.Part.Kind.cacheRead.swatch, dark: dark)
        }
    }

    private func rule(_ ctx: CGContext, y: CGFloat, dark: Bool) {
        ctx.setFillColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.fill(CGRect(x: Self.margin, y: y, width: max(0, bounds.width - 2 * Self.margin), height: 1))
    }

    private func text(_ text: String, _ font: NSFont, _ swatch: AereTheme.Swatch, x: CGFloat, y: CGFloat, dark: Bool) {
        (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: swatch.resolved(dark: dark)])
    }

    /// A name, and its number at the right end.
    private func row(_ name: String, _ value: String, x: CGFloat, width: CGFloat, y: CGFloat, isBold: Bool = false, dark: Bool) {
        let font = isBold ? Self.countFont : Self.nameFont, room = Self.width(value, font)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (name as NSString).draw(with: NSRect(x: x, y: y + 3, width: max(0, width - room - 6), height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: Self.nameFont, .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark), .paragraphStyle: style])
        text(value, font, isBold ? .ink : .inkSecondary, x: x + width - room, y: y + 3, dark: dark)
    }
}

/// One half of the switch (`AgentUsageDetailsView` draws it).
final class AgentUsageSpanButton: ScribbleDrawnButton {
    let span: RemoteUsage.Span

    init(_ span: RemoteUsage.Span) {
        self.span = span
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        ScribbleLabels.identify(self, "aere.agentPane.usage.span.\(span.rawValue)", label: AgentUsageDetailsView.name(span))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {}
}
