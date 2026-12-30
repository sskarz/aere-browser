//
//  AgentPickUpRow.swift
//  Aere Browser
//
//  (2026-12-27, docs/features/earlier-chat-and-memory.md) Where another agent picks a chat up, in one line: the logo of the one
//  before, a red pen stroke, the new one's logo, "Codex picks up". Pressed, it opens to what the new one was told
//  (`AgentPickUp`). The note itself never stands in the chat as a message.
//

import AereAgentKit
import AppKit
import SwiftUI

/// Identifiers: `aere.agentPane.pickUp.<entry id>` (the line, pressed to open it) and `aere.agentPane.pickUpDetails.<entry id>`.
final class AgentPickUpRow: AgentPaneRowView {
    typealias T = AereMotion.Timing.PickUp

    static let lineHeight: CGFloat = 24
    /// One of the rows it opens to shows this many lines of what was said.
    static let mostLines = 4
    private static let logoSize: CGFloat = 18
    private static let gap: CGFloat = 8
    private static let labelWidth: CGFloat = 52
    /// What it opens to stands under the line, beside a quiet stroke.
    private static let indent: CGFloat = 20
    private static let detailsTop: CGFloat = 8
    private static let rowGap: CGFloat = 7

    /// Who it is about. The transcript knows it: the note only names the agent before.
    struct Agents: Equatable {
        var before: String?
        var now: String?
        var isSwitch: Bool { before != nil && now != nil && before != now }
    }

    var agents = Agents() { didSet { if agents != oldValue { apply() } } }
    /// (Set right after the row is made.)
    weak var memory: AgentPaneExpansionMemory? { didSet { apply() } }

    let toggle = NSButton(title: "", target: nil, action: nil)
    private let details = FlippedView()
    private let beforeLogo = AgentBrandLogoView(logo: nil, size: 18)
    private let nowLogo = AgentBrandLogoView(logo: nil, size: 18)
    private let stroke = AgentPickUpStroke(frame: NSRect(x: 0, y: 0, width: 34, height: 14))
    private let words = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13), selectable: false)
    private var rows: [(label: NSTextField, text: NSTextField)] = []
    private var isOpenHere = false

    /// Whether `entry` is drawn as such a line. (One that has the person's message in it too stays a message.)
    static func isPickUp(_ entry: AgentPaneEntry) -> Bool {
        guard case .user(let text, _) = entry.kind, EarlierChats.isNote(from: entry.from), AgentPickUp(note: text) != nil else { return false }
        guard let end = AgentPickUp.end(in: text) else { return true }
        return text[end...].allSatisfy(\.isWhitespace)
    }

    /// The agents of each such line in `entries`, by its place: a chat can go from one to the next more than once. `now`: the chat's own.
    static func agents(in entries: [AgentPaneEntry], now: String?) -> [Int: Agents] {
        var after = now
        var found: [Int: Agents] = [:]
        for (index, entry) in entries.enumerated().reversed() where isPickUp(entry) {
            guard case .user(let text, _) = entry.kind else { continue }
            let before = AgentPickUp(note: text)?.agent
            found[index] = Agents(before: before, now: after)
            after = before ?? after
        }
        return found
    }

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        toggle.isTransparent = true
        toggle.target = self
        toggle.action = #selector(pressed)
        toggle.refusesFirstResponder = true
        words.maximumNumberOfLines = 1
        words.lineBreakMode = .byTruncatingTail
        words.cell?.setAccessibilityElement(false)  // (Of a label it is the cell that is read: the line was there twice.)
        stroke.setAccessibilityElement(false)
        ScribbleLabels.identify(details, "aere.agentPane.pickUpDetails.\(entry.id)", label: "What it was told")
        details.setAccessibilityElement(true)
        details.setAccessibilityRole(.group)
        [beforeLogo, stroke, nowLogo, words, details, toggle].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    override func restyle() {
        super.restyle()
        apply()
    }

    var pickUp: AgentPickUp? { if case .user(let text, _) = entry.kind { AgentPickUp(note: text) } else { nil } }
    var isOpen: Bool { memory?.openPickUps.contains(entry.id) ?? isOpenHere }
    /// What the line says, and what it opens to (tests).
    var line: String { agents.now.map(AgentPickUp.line) ?? "Picks up" }
    var told: [(row: AgentPickUp.Row, text: String)] { pickUp?.rows(home: NSHomeDirectory()) ?? [] }

    @objc private func pressed() {
        unfolding(details) {
            isOpenHere.toggle()
            if memory?.openPickUps.remove(entry.id) == nil { memory?.openPickUps.insert(entry.id) }
            apply()
            onHeightChange?()
        }
    }

    private func apply() {
        beforeLogo.logo = agents.isSwitch ? agents.before.flatMap(AgentBrandLogo.forAgent) : nil
        nowLogo.logo = agents.now.flatMap(AgentBrandLogo.forAgent)
        stroke.isHidden = beforeLogo.logo == nil || nowLogo.logo == nil
        let size = style.stepSize
        let text = NSMutableAttributedString(string: line, attributes: [
            .font: AereTheme.nsBodyFont(size: size, weight: .medium), .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ])
        text.append(NSAttributedString(string: isOpen ? "  ⌄" : "  ›", attributes: [
            .font: AereTheme.nsBodyFont(size: size), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ]))
        words.attributedStringValue = text
        let from = agents.isSwitch ? agents.before.map { " from \($0)" } : nil
        ScribbleLabels.identify(toggle, "aere.agentPane.pickUp.\(entry.id)", label: line + (from ?? ""))
        toggle.setAccessibilityValue(isOpen ? "expanded" : "collapsed")
        details.isHidden = !isOpen
        let told = isOpen ? told : []
        details.setAccessibilityValue(told.map { "\($0.row.label): \($0.text)" }.joined(separator: "\n"))
        rows.forEach { $0.label.removeFromSuperview(); $0.text.removeFromSuperview() }
        rows = told.map { row, said in
            let label = Self.label(row.label, font: AereTheme.nsBodyFont(size: size), swatch: .inkSecondary, selectable: false)
            let text = Self.label(said, font: AereTheme.nsBodyFont(size: size))
            text.maximumNumberOfLines = Self.mostLines
            text.cell?.truncatesLastVisibleLine = true
            [label, text].forEach(details.addSubview)
            return (label, text)
        }
        needsLayout = true
        needsDisplay = true
    }

    private var lineRoom: CGFloat { style.room(Self.lineHeight) }
    private var labelWidth: CGFloat { style.room(Self.labelWidth) }
    private var textX: CGFloat { Self.indent + labelWidth + Self.gap }

    override func height(forWidth width: CGFloat) -> CGFloat {
        guard isOpen, !rows.isEmpty else { return lineRoom }
        let heights = rows.reduce(0) { $0 + Self.textHeight($1.text, width: max(60, width - textX)) }
        return lineRoom + Self.detailsTop + heights + CGFloat(rows.count - 1) * Self.rowGap + 2
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for logo in [beforeLogo, nowLogo] where logo.logo != nil {
            if logo === nowLogo, !stroke.isHidden {
                stroke.setFrameOrigin(NSPoint(x: x, y: 5))
                x += stroke.frame.width + Self.gap
            }
            logo.frame = NSRect(x: x, y: 3, width: Self.logoSize, height: Self.logoSize)
            x += Self.logoSize + Self.gap
        }
        // (A label draws its words 2 pt in from its sides.)
        let natural = ceil(words.attributedStringValue.size().width) + 5
        words.frame = NSRect(x: x - 2, y: 3, width: min(natural, max(20, bounds.width - x + 2)), height: style.room(18))
        toggle.frame = NSRect(x: 0, y: 0, width: min(bounds.width, words.frame.maxX + 6), height: lineRoom)
        details.frame = NSRect(x: 0, y: lineRoom, width: bounds.width, height: max(0, bounds.height - lineRoom))
        var y = Self.detailsTop
        for (label, text) in rows {
            let width = max(60, bounds.width - textX)
            let height = Self.textHeight(text, width: width)
            label.frame = NSRect(x: Self.indent, y: y, width: labelWidth, height: Self.textHeight(label, width: labelWidth))
            text.frame = NSRect(x: textX, y: y, width: width, height: height)
            y += height + Self.rowGap
        }
    }

    override var wordsRect: NSRect { isOpen ? bounds : toggle.frame }

    override func draw(_ dirtyRect: NSRect) {
        guard isOpen, !rows.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let x = Self.logoSize / 2
        let points = ScribblePen.linePoints(from: CGPoint(x: x, y: lineRoom + Self.detailsTop), to: CGPoint(x: x, y: bounds.height - 3),
                                            seed: AereTheme.seed(for: "aere.pickUp.\(entry.id)"))
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.resolved(dark: AereTheme.Swatch.isDark(effectiveAppearance)).withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }

    // MARK: Motion

    /// The pen goes from the one logo to the other, which lands, and the words follow (Reduce Motion: it fades in). It is all there
    /// already for everything but the eye.
    func reveal() {
        guard window != nil, !stroke.isHidden else { return }
        if AereTheme.reduceMotion {
            Self.animate(self, "opacity", from: 0, to: 1, after: 0, for: AereMotion.reducedMaximum)
            return
        }
        stroke.drawItself()
        Self.animate(nowLogo, "opacity", from: 0, to: 1, after: T.landAt, for: T.fade)
        nowLogo.wantsLayer = true
        if let layer = nowLogo.layer {
            let land = CAKeyframeAnimation(keyPath: "transform")
            // (About its middle: a view's layer turns round its corner.)
            let middle = CGPoint(x: (0.5 - layer.anchorPoint.x) * layer.bounds.width, y: (0.5 - layer.anchorPoint.y) * layer.bounds.height)
            land.values = [T.landFrom, T.landOver, 1].map { size in
                var move = CATransform3DMakeTranslation(middle.x, middle.y, 0)
                move = CATransform3DScale(move, size, size, 1)
                return CATransform3DTranslate(move, -middle.x, -middle.y, 0)
            }
            land.keyTimes = [0, 0.6, 1]
            land.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            land.beginTime = CACurrentMediaTime() + T.landAt
            land.duration = T.land
            land.fillMode = .backwards
            layer.add(land, forKey: "aere.pickUp.land")
        }
        Self.animate(words, "opacity", from: 0, to: 1, after: T.wordsAt, for: T.words)
        Self.animate(words, "transform.translation.x", from: -T.wordsSlide, to: 0, after: T.wordsAt, for: T.words)
    }

    static func animate(_ view: NSView, _ key: String, from: CGFloat, to: CGFloat, after delay: TimeInterval, for length: TimeInterval) {
        view.wantsLayer = true
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = CACurrentMediaTime() + delay
        animation.duration = length
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.layer?.add(animation, forKey: "aere.pickUp.\(key)")
    }
}

/// The red pen stroke from one agent to the next, with a head like an arrow's.
final class AgentPickUpStroke: FlippedView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: 2, y: 8.5))
        ctx.addCurve(to: CGPoint(x: 13, y: 7.5), control1: CGPoint(x: 7, y: 3), control2: CGPoint(x: 10, y: 4))
        ctx.addCurve(to: CGPoint(x: 22.5, y: 7.5), control1: CGPoint(x: 16, y: 11), control2: CGPoint(x: 19, y: 11))
        ctx.addCurve(to: CGPoint(x: 31.5, y: 7), control1: CGPoint(x: 24.5, y: 5.5), control2: CGPoint(x: 26.5, y: 6))
        ctx.move(to: CGPoint(x: 27.5, y: 3.5))
        ctx.addLine(to: CGPoint(x: 31.8, y: 7))
        ctx.addLine(to: CGPoint(x: 27.3, y: 11))
        ctx.strokePath()
    }

    /// The pen makes it from left to right.
    func drawItself() {
        wantsLayer = true
        guard let layer else { return }
        let mask = CALayer()
        mask.backgroundColor = .black
        mask.anchorPoint = .zero
        mask.frame = bounds
        layer.mask = mask
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak layer, weak mask] in
            if let layer, layer.mask === mask { layer.mask = nil }
        }
        let wipe = CABasicAnimation(keyPath: "bounds.size.width")
        wipe.fromValue = 0
        wipe.toValue = bounds.width
        wipe.beginTime = CACurrentMediaTime() + AgentPickUpRow.T.drawAt
        wipe.duration = AgentPickUpRow.T.draw
        wipe.fillMode = .backwards
        wipe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        mask.add(wipe, forKey: "aere.pickUp.draw")
        CATransaction.commit()
    }
}
