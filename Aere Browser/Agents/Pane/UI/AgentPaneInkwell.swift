//
//  AgentPaneInkwell.swift
//  Aere Browser
//
//  (Inkwell, 2026-12-16) The chat's usage meter: a small ring in the chat's header (the pane's, or a project page's)
//  that fills as the chat's context fills ("42%"). A press opens the Inkwell menu: the context, the account's plan
//  limits (or what the chat cost), and under Details the last reply's tokens (cache reads and writes, new input, the
//  answer, thinking), the whole chat's when the agent keeps that total, the tokens by model, and for an agent with a
//  `/context` command a row that runs it.
//
//  Everything comes from the agent (`AgentChatUsage`, AereAgentKit): a part the agent doesn't report is left out, never
//  estimated. The ring hides until the agent reports something.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// The ring in the header.
final class AgentInkwellButton: FlippedDrawnView {
    var onPress: ((NSView) -> Void)?
    /// How full the context is (0…1); nil: not reported (the ring stays empty and the word "Usage" shows).
    private(set) var fraction: Double?

    init(identifier: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: "Usage")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = "How full this chat is, and your limits"
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The agent reported something to show (the header that holds the ring hides it otherwise).
    private(set) var hasUsage = false

    /// Shows `usage` (nil or nothing worth showing: the ring hides).
    func show(_ usage: AgentChatUsage?) {
        let shows = usage.map { AgentInkwell.hasSomethingToShow($0) } ?? false
        let next = shows ? usage?.contextFraction : nil
        guard shows != hasUsage || next != fraction else { return }
        hasUsage = shows
        fraction = next
        isHidden = !shows
        setAccessibilityValue(text)
        needsDisplay = true
        superview?.needsLayout = true
    }

    var text: String { fraction.map { AgentInkwell.percent($0) } ?? "Usage" }
    private var font: NSFont { AereTheme.nsBodyFont(size: 11.5, weight: .semibold) }
    /// The whole pill: the ring and its words.
    var preferredWidth: CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 6 + 15 + 5 + 9 }
    /// Just the ring, for a header with no room for the words (they stay the accessibility value).
    static let compactWidth: CGFloat = 24
    var isCompact = false { didSet { if isCompact != oldValue { needsDisplay = true } } }
    /// (Roomier project page) No pill round it: the ring and its words sit right on the header, tinted under the pointer.
    var isQuiet = false { didSet { if isQuiet != oldValue { needsDisplay = true } } }
    private var hovering = false { didSet { if hovering != oldValue, isQuiet { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityPerformPress() -> Bool { onPress?(self); return true }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?(self) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let tone = AgentInkwell.tone(fraction ?? 0)
        let ink = tone.resolved(dark: dark)
        let face = bounds.insetBy(dx: 1, dy: 1)
        if !isQuiet || hovering {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: face.height / 2, seed: 29, wobble: 0.4, outline: false).cgPath)
            ctx.setFillColor((isQuiet ? AereTheme.Swatch.hover : AereTheme.Swatch.card).cgColor(dark: dark))
            ctx.fillPath()
        }
        if !isQuiet {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: face.height / 2, seed: 29, wobble: 0.4, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
        }
        // The ring: faint all round, inked as far as the context is full (clockwise from the top).
        let ring = CGRect(x: isCompact ? bounds.midX - 7.5 : 6, y: bounds.midY - 7.5, width: 15, height: 15).insetBy(dx: 1.3, dy: 1.3)
        ctx.setLineWidth(2.4)
        ctx.addEllipse(in: ring)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.strokePath()
        if let fraction, fraction > 0 {
            let center = CGPoint(x: ring.midX, y: ring.midY)
            // Flipped view: -π/2 is the top, and a growing angle runs clockwise on screen.
            ctx.addArc(center: center, radius: ring.width / 2, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * CGFloat(max(0.03, fraction)),
                       clockwise: false)
            ctx.setStrokeColor(tone.cgColor(dark: dark))
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        guard !isCompact else { return }
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: fraction == nil ? AereTheme.Swatch.ink.resolved(dark: dark) : ink])
        let size = label.size()
        label.draw(at: NSPoint(x: ring.maxX + 6, y: bounds.midY - size.height / 2))
    }
}

/// What the Inkwell menu says, in words (no AppKit beyond the menu rows; unit-tested).
enum AgentInkwell {
    static let detailsID = "aere.agentPane.usage.details"
    static let contextCommandID = "aere.agentPane.usage.contextCommand"
    static let updateAgentID = "aere.agentPane.usage.updateAgent"

    /// The agent reported something the ring and its menu can show.
    static func hasSomethingToShow(_ usage: AgentChatUsage) -> Bool {
        usage.contextFraction != nil || usage.hasLimits || usage.cost != nil || usage.lastTurn != nil || usage.chatTotal != nil
    }

    /// Ink up to 80 %, orange from 80 %, red from 95 % (or a limit reached).
    static func tone(_ fraction: Double, exceeded: Bool = false) -> AereTheme.Swatch {
        if exceeded || fraction >= 0.95 { return .accent }
        return fraction >= 0.8 ? .warningText : .ink
    }

    static func percent(_ fraction: Double) -> String {
        let value = fraction * 100
        if value > 0 && value < 1 { return "<1%" }
        // Never "100%" before it is.
        if value < 100 && value >= 99 { return "99%" }
        return "\(Int(value.rounded()))%"
    }

    /// 950 · 84k · 1.2M (tokens).
    static func count(_ n: Int) -> String {
        switch n {
        case ..<1_000: return "\(n)"
        case ..<10_000: return trimmed(Double(n) / 1_000, digits: 1) + "k"
        case ..<1_000_000: return "\(Int((Double(n) / 1_000).rounded()))k"
        case ..<10_000_000: return trimmed(Double(n) / 1_000_000, digits: 2) + "M"
        default: return trimmed(Double(n) / 1_000_000, digits: 1) + "M"
        }
    }

    private static func trimmed(_ value: Double, digits: Int) -> String {
        var text = String(format: "%.\(digits)f", value)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// $3.12 (an ISO currency), "12.5 credits" (another unit), or the bare number when the agent named no unit (never a
    /// guessed currency).
    static func money(_ amount: Double, currency: String?) -> String {
        guard let currency, !currency.isEmpty else { return trimmed(amount, digits: 2) }
        let code = currency.uppercased()
        if code.count == 3, code.allSatisfy(\.isLetter) {
            let formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = code
            formatter.locale = Locale(identifier: "en_US")
            formatter.maximumFractionDigits = amount > 0 && amount < 0.01 ? 4 : 2
            if let text = formatter.string(from: NSNumber(value: amount)) { return text }
        }
        return "\(trimmed(amount, digits: 2)) \(currency)"
    }

    /// "resets 4:10 PM" today or tomorrow before this hour, else "resets Mon 9 AM"; nil when past or unknown.
    static func resets(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        // To the minute: agents send a window's end a second or so either side of it.
        guard let date = date.map({ Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 60).rounded() * 60) }), date > now else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = calendar.timeZone
        let minutes = calendar.component(.minute, from: date)
        if date.timeIntervalSince(now) < 20 * 3600 {
            formatter.dateFormat = minutes == 0 ? "h a" : "h:mm a"
        } else {
            formatter.dateFormat = minutes == 0 ? "EEE h a" : "EEE h:mm a"
        }
        return "resets " + formatter.string(from: date)
    }

    /// One plan meter's row: "31% used · resets 4:10 PM", "$12.40 of $50.00", "$37.60 left", or its text.
    static func meterItem(_ meter: AgentChatUsage.Meter, poolID: String, now: Date) -> AgentPaneMenuItem {
        var parts: [String] = []
        if let text = meter.text { parts.append(text) }
        if let percent = meter.usedPercent { parts.append("\(AgentInkwell.percent(percent / 100)) used") }
        if let used = meter.used {
            let unit = meter.unit
            parts.append(meter.limit.map { "\(money(used, currency: unit)) of \(money($0, currency: unit))" } ?? money(used, currency: unit))
        }
        if let remaining = meter.remaining { parts.append("\(money(remaining, currency: meter.unit)) left") }
        if meter.status == "exceeded", meter.usedPercent == nil { parts.append("limit reached") }
        if let resets = resets(meter.resetsAt, now: now) { parts.append(resets) }
        let fraction = meter.usedPercent.map { $0 / 100 }
        return .meter("aere.agentPane.usage.\(poolID).\(meter.id)", meter.label, value: parts.joined(separator: " · "), fraction: fraction,
                      tone: tone(fraction ?? 0, exceeded: meter.status == "exceeded"))
    }

    /// A token breakdown: cache reads, cache writes, new input, the answer (and its thinking), each with its share.
    static func tokenItems(_ tokens: AgentChatUsage.Tokens, prefix: String, agent: String) -> [AgentPaneMenuItem] {
        let total = max(1, tokens.total)
        var items: [AgentPaneMenuItem] = []
        func row(_ id: String, _ title: String, _ n: Int?) {
            guard let n, n > 0 else { return }
            let share = Double(n) / Double(total)
            items.append(.meter("\(prefix).\(id)", title, value: "\(count(n)) · \(percent(share))", fraction: share, tone: .inkSecondary))
        }
        row("cacheRead", "Read from cache", tokens.cacheRead)
        row("cacheWrite", "Written to cache", tokens.cacheWrite)
        // New input only when the counts add up in a known way; otherwise the agent's own input count, named as such.
        if let fresh = tokens.newInput { row("newInput", "New input", fresh) } else { row("input", "Input", tokens.input) }
        row("output", "Written by \(agent)", tokens.output)
        if let thought = tokens.thought, thought > 0 {
            switch tokens.thoughtInsideOutput {
            case true?: items.append(.meter("\(prefix).thought", "of which thinking", value: count(thought), fraction: nil, tone: .inkSecondary))
            case false?: row("thought", "Thinking", thought)
            case nil: items.append(.meter("\(prefix).thought", "Thinking", value: count(thought), fraction: nil, tone: .inkSecondary))
            }
        }
        if items.isEmpty { items.append(.meter("\(prefix).total", "Tokens", value: count(tokens.total), fraction: nil, tone: .inkSecondary)) }
        return items
    }

    /// The Inkwell menu's rows. `details`: the advanced part is open. `offersContextCommand`: the agent lists `/context`.
    /// `tooOldForLimits`: the agent's version (or "" when unknown) is too old to report plan limits a newer one does
    /// (Antigravity before 1.5.31): the menu says so and offers to update it instead of saying it reports none.
    /// `updateNote`: an update started from here runs or ran ("Updating Antigravity…"): said instead of the offer.
    static func items(_ usage: AgentChatUsage, agent: String, details: Bool, offersContextCommand: Bool, tooOldForLimits: String? = nil,
                      updateNote: String? = nil, now: Date = Date()) -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = []
        if let used = usage.contextUsed, let size = usage.contextSize, let fraction = usage.contextFraction {
            items.append(.heading("Context"))
            items.append(.meter("aere.agentPane.usage.context", "\(count(used)) of \(count(size)) tokens", value: "\(percent(fraction)) full",
                                fraction: fraction, tone: tone(fraction)))
        }
        if usage.hasLimits {
            for pool in usage.pools where !pool.meters.isEmpty || pool.description != nil {
                let title = pool.label ?? (pool.id == usage.pools.first?.id ? usage.accountLabel : nil) ?? "Limits"
                items.append(.heading(title))
                for meter in pool.meters { items.append(meterItem(meter, poolID: pool.id, now: now)) }
                if let description = pool.description { items.append(.note(description)) }
            }
        }
        // Money: what the session cost when the account pays per token (or the agent didn't say); on a plan it's only
        // the agent's own price at API rates, so it waits under Details with a note saying so.
        if let cost = usage.cost, usage.isSubscription != true {
            items.append(.heading("Spent"))
            items.append(.meter("aere.agentPane.usage.cost", "This chat", value: money(cost, currency: usage.costCurrency), fraction: nil, tone: .ink))
        }
        if !usage.hasLimits, let old = tooOldForLimits {
            let which = old.isEmpty ? "This version of \(agent)" : "\(agent) \(old)"
            items.append(.note("\(which) doesn't report plan limits. A newer one does."))
            if let updateNote {
                items.append(.note(updateNote))
            } else {
                items.append(AgentPaneMenuItem(kind: .action, id: updateAgentID, title: "Update \(agent)", detail: "Gets its newest version"))
            }
        } else if !usage.hasLimits {
            items.append(.note("\(agent) doesn't report plan limits, so none are shown."))
        }
        let hasDetails = usage.lastTurn != nil || usage.chatTotal != nil || (usage.cost != nil && usage.isSubscription == true)
            || offersContextCommand
        guard hasDetails else { return items }
        let hasTokens = usage.lastTurn != nil || usage.chatTotal != nil
        let summary = hasTokens ? (usage.lastTurn?.cacheRead != nil || usage.chatTotal?.cacheRead != nil ? "Tokens and cache reads" : "Tokens")
            : (usage.cost != nil && usage.isSubscription == true ? "Price at API rates" : "What fills the context")
        items.append(AgentPaneMenuItem(kind: .action, id: detailsID, title: details ? "Hide details" : "Details",
                                       detail: details ? nil : summary))
        guard details else { return items }
        if let turn = usage.lastTurn {
            items.append(.heading("Last reply"))
            items += tokenItems(turn, prefix: "aere.agentPane.usage.turn", agent: agent)
            if let share = turn.cacheShare, share > 0 {
                items.append(.note("\(percent(share)) of what \(agent) read came from the cache, the cheap part."))
            }
        }
        if let total = usage.chatTotal {
            items.append(.heading("Whole chat"))
            items += tokenItems(total, prefix: "aere.agentPane.usage.total", agent: agent)
        }
        if !usage.lastTurnModels.isEmpty {
            items.append(.heading("Last reply by model"))
            for (index, row) in usage.lastTurnModels.enumerated() {
                items.append(.meter("aere.agentPane.usage.model.\(index)", row.model, value: "\(count(row.tokens.total)) tokens", fraction: nil,
                                    tone: .inkSecondary))
            }
        }
        if let cost = usage.cost, usage.isSubscription == true {
            items.append(.heading("Price at API rates"))
            items.append(.meter("aere.agentPane.usage.cost", "This chat", value: money(cost, currency: usage.costCurrency), fraction: nil, tone: .ink))
            items.append(.note("\(agent)'s own count. Your plan doesn't charge this; it's what the same work would cost with an API key."))
        }
        if offersContextCommand {
            items.append(AgentPaneMenuItem(kind: .action, id: contextCommandID, title: "See what fills the context",
                                           detail: "Runs \(agent)'s own /context in this chat"))
        }
        return items
    }
}
