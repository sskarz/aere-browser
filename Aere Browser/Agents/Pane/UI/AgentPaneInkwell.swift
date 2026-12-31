//
//  AgentPaneInkwell.swift
//  Aere Browser
//
//  (Inkwell, 2026-12-16) The chat's usage meter: a small ring in the chat's header (the pane's, or a project page's)
//  that fills as the chat's context fills ("42%"). A press opens the Inkwell menu: the context, the account's plan
//  limits (or what the chat cost), "Tokens", which unfolds what they went to (`AgentUsageDetailsView`), and for an agent
//  with a `/context` command a row that runs it.
//
//  Everything comes from the agent (`AgentChatUsage`, AereAgentKit): a part the agent doesn't report is left out, never
//  estimated. The ring hides until the agent reports something.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// The ring in the header (Option A: Concentric Twin Rings for 5-hour + weekly plans, collapsing to one ring for
/// single-window plans or falling back to context window when no plan limit applies).
final class AgentInkwellButton: FlippedDrawnView {
    var onPress: ((NSView) -> Void)?
    /// Current indicator model driving the rings, readout, color, and accessibility value.
    private(set) var indicator = RemoteUsageIndicator(mode: .none)
    /// Optional chat context fraction (0…1), shown in the tooltip alongside plan limits.
    private(set) var contextFraction: Double?
    /// Primary displayed fraction (0…1); nil when nothing numeric is known.
    var fraction: Double? { indicator.primaryFraction }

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

    private enum Source {
        case none
        case local(AgentChatUsage, sessionTokens: RemoteUsage.TokenTotals?, projectTokens: RemoteUsage.TokenTotals?)
        case remote(usage: RemoteUsage?, limits: RemoteUsage?)
    }

    private var source: Source = .none
    private var resetTimer: Timer?
    /// Earliest upcoming meter reset time for which a refresh is currently scheduled (exposed for tests).
    private(set) var scheduledResetDate: Date?

    isolated deinit {
        resetTimer?.invalidate()
        resetTimer = nil
    }

    /// Shows `usage` (nil or nothing worth showing: the ring hides).
    func show(_ usage: AgentChatUsage?, sessionTokens: RemoteUsage.TokenTotals? = nil,
              projectTokens: RemoteUsage.TokenTotals? = nil, now: Date = Date()) {
        source = usage.map { .local($0, sessionTokens: sessionTokens, projectTokens: projectTokens) } ?? .none
        recompute(at: now)
    }

    /// Shows remote usage from another Mac (`RemoteUsage`).
    func show(remote usage: RemoteUsage?, limits: RemoteUsage?, now: Date = Date()) {
        source = .remote(usage: usage, limits: limits)
        recompute(at: now)
    }

    /// Re-evaluates the indicator and schedules the next reset refresh (called automatically by `resetTimer`).
    func refreshForReset(now: Date = Date()) {
        recompute(at: now)
    }

    private func recompute(at now: Date) {
        let shows: Bool
        let next: RemoteUsageIndicator
        let nextContext: Double?
        let nextReset: Date?

        switch source {
        case .none:
            shows = false
            next = RemoteUsageIndicator(mode: .none)
            nextContext = nil
            nextReset = nil
        case .local(let usage, let sessionTokens, let projectTokens):
            shows = AgentInkwell.hasSomethingToShow(usage, sessionTokens: sessionTokens, projectTokens: projectTokens)
            let limits = AgentInkwell.remoteLimits(usage)
            next = shows ? RemoteUsageIndicator.make(limits: limits, contextFraction: usage.contextFraction, now: now) : RemoteUsageIndicator(mode: .none)
            nextContext = shows ? usage.contextFraction : nil
            nextReset = shows ? RemoteUsageIndicator.nextReset(in: limits, after: now) : nil
        case .remote(let usage, let limits):
            shows = AgentInkwell.hasSomethingToShow(remote: usage, limits: limits)
            let groups = limits?.limits ?? []
            next = shows ? RemoteUsageIndicator.make(limits: groups, contextFraction: usage?.full, now: now) : RemoteUsageIndicator(mode: .none)
            nextContext = shows ? usage?.full : nil
            nextReset = shows ? RemoteUsageIndicator.nextReset(in: groups, after: now) : nil
        }

        scheduleReset(nextReset, now: now)
        apply(shows: shows, indicator: next, contextFraction: nextContext)
    }

    private func scheduleReset(_ date: Date?, now: Date) {
        resetTimer?.invalidate()
        resetTimer = nil
        scheduledResetDate = date
        guard let date else { return }
        // Clamp to 30 days so Timer interval stays bounded; if it fires early, recompute reschedules the remainder.
        let delay = max(0.05, min(date.timeIntervalSince(now) + 0.05, 86_400 * 30))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshForReset() }
        }
        RunLoop.main.add(timer, forMode: .common)
        resetTimer = timer
    }

    private func apply(shows: Bool, indicator next: RemoteUsageIndicator, contextFraction nextContext: Double?) {
        guard shows != hasUsage || next != indicator || nextContext != contextFraction else { return }
        hasUsage = shows
        indicator = next
        contextFraction = nextContext
        isHidden = !shows
        setAccessibilityValue(next.accessibilityValue)
        toolTip = next.tooltip(contextFraction: nextContext)
        needsDisplay = true
        superview?.needsLayout = true
    }

    var text: String { indicator.labelText }
    private var font: NSFont { AereTheme.nsBodyFont(size: 11.5, weight: .semibold) }
    private static let ringBox: CGFloat = 16
    /// The whole pill: the ring and its words.
    var preferredWidth: CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 6 + Self.ringBox + 5 + 9 }
    /// Just the ring, for a header with no room for the words (they stay the accessibility value).
    static let compactWidth: CGFloat = 24
    var isCompact = false { didSet { if isCompact != oldValue { needsDisplay = true } } }
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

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
        let primarySwatch = AgentInkwell.swatch(indicator.primaryTone)
        let face = bounds.insetBy(dx: 1, dy: 1)
        // The ring and its words sit right on the header, tinted under the pointer.
        if hovering {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: face.height / 2, seed: 29, wobble: 0.4, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.hover.cgColor(dark: dark))
            ctx.fillPath()
        }
        let ringRect = CGRect(x: isCompact ? bounds.midX - Self.ringBox / 2 : 5, y: bounds.midY - Self.ringBox / 2, width: Self.ringBox, height: Self.ringBox)
        let center = CGPoint(x: ringRect.midX, y: ringRect.midY)
        let inkColor = AereTheme.Swatch.ink.resolved(dark: dark)
        let outerTrack = inkColor.withAlphaComponent(dark ? 0.19 : 0.16).cgColor
        let innerTrack = inkColor.withAlphaComponent(dark ? 0.14 : 0.12).cgColor
        ctx.setLineCap(.round)

        if let outer = indicator.outerRing, let inner = indicator.innerRing {
            // Dual-window Concentric Twin Rings (a3/0.html proportions at 16×16): outer = 5h, inner = weekly.
            drawRing(ctx, center: center, radius: 6.2, lineWidth: 2.05, fraction: outer.fraction, track: outerTrack,
                     stroke: AgentInkwell.swatch(outer.tone).cgColor(dark: dark), alpha: 1)
            drawRing(ctx, center: center, radius: 3.25, lineWidth: 1.8, fraction: inner.fraction, track: innerTrack,
                     stroke: AgentInkwell.swatch(inner.tone).cgColor(dark: dark), alpha: inner.tone == .calm ? 0.56 : 1)
        } else {
            // Single-window plan, context fallback, or empty track (no dead inner ring).
            let single = indicator.outerRing
            drawRing(ctx, center: center, radius: 6.1, lineWidth: 2.1, fraction: single?.fraction ?? 0, track: outerTrack,
                     stroke: AgentInkwell.swatch(single?.tone ?? .calm).cgColor(dark: dark), alpha: 1)
        }

        guard !isCompact else { return }
        let labelColor = indicator.primaryFraction == nil ? inkColor : primarySwatch.resolved(dark: dark)
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: labelColor])
        let size = label.size()
        label.draw(at: NSPoint(x: ringRect.maxX + 6, y: bounds.midY - size.height / 2))
    }

    private func drawRing(_ ctx: CGContext, center: CGPoint, radius: CGFloat, lineWidth: CGFloat, fraction: Double, track: CGColor, stroke: CGColor, alpha: CGFloat) {
        ctx.setLineWidth(lineWidth)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
        ctx.setStrokeColor(track)
        ctx.strokePath()
        guard fraction > 0 else { return }
        ctx.saveGState()
        ctx.setAlpha(alpha)
        // Flipped view: -π/2 is the top, and a growing angle runs clockwise on screen.
        let clamped = min(1, max(0.03, fraction))
        ctx.addArc(center: center, radius: radius, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * CGFloat(clamped), clockwise: false)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// What the Inkwell menu says, in words (no AppKit beyond the menu rows; unit-tested).
enum AgentInkwell {
    static let detailsID = "aere.agentPane.usage.details"
    static let sessionTotalID = "aere.agentPane.usage.sessionTotal"
    static let projectTotalID = "aere.agentPane.usage.projectTotal"
    static let contextCommandID = "aere.agentPane.usage.contextCommand"
    static let updateAgentID = "aere.agentPane.usage.updateAgent"
    static let allAgentsID = "aere.agentPane.usage.allAgents"

    /// The agent reported something the ring and its menu can show.
    static func hasSomethingToShow(_ usage: AgentChatUsage, sessionTokens: RemoteUsage.TokenTotals? = nil,
                                   projectTokens: RemoteUsage.TokenTotals? = nil) -> Bool {
        usage.contextFraction != nil || usage.hasLimits || usage.cost != nil || usage.lastTurn != nil || usage.chatTotal != nil
            || sessionTokens.map { !$0.isEmpty } == true || projectTokens.map { !$0.isEmpty } == true
    }

    /// Remote usage reported something worth showing.
    static func hasSomethingToShow(remote usage: RemoteUsage?, limits: RemoteUsage?,
                                   projectTokens: RemoteUsage.TokenTotals? = nil) -> Bool {
        usage?.full != nil || usage?.reply != nil || usage?.whole != nil || usage?.spent != nil || usage?.atRates != nil
            || usage?.sessionTokens.map { !$0.isEmpty } == true
            || (usage?.projectTokens ?? projectTokens).map { !$0.isEmpty } == true
            || limits?.limits.contains(where: { !$0.meters.isEmpty }) == true || limits?.needsSignIn == true
    }

    /// Converts local `AgentChatUsage` pools to the shared `RemoteUsage.Limits` representation for ring selection.
    static func remoteLimits(_ usage: AgentChatUsage) -> [RemoteUsage.Limits] {
        usage.pools.filter { !$0.meters.isEmpty }.map { pool in
            RemoteUsage.Limits(id: pool.id, name: pool.label, meters: pool.meters.map { meter in
                RemoteUsage.Meter(id: meter.id, name: meter.label, used: meter.usedPercent.map { $0 / 100 }, text: amounts(meter),
                                  resetsAt: meter.resetsAt, isReached: meter.status == "exceeded" ? true : nil)
            })
        }
    }

    static func indicator(_ usage: AgentChatUsage, now: Date = Date()) -> RemoteUsageIndicator {
        RemoteUsageIndicator.make(limits: remoteLimits(usage), contextFraction: usage.contextFraction, now: now)
    }

    static func indicator(remote usage: RemoteUsage?, limits: RemoteUsage?, now: Date = Date()) -> RemoteUsageIndicator {
        RemoteUsageIndicator.make(limits: limits?.limits ?? [], contextFraction: usage?.full, now: now)
    }

    static func swatch(_ tone: RemoteUsageText.Tone) -> AereTheme.Swatch {
        switch tone {
        case .out: .accent
        case .low: .warningText
        case .calm: .ink
        }
    }

    /// Inkwell menu rows for a remote chat on another Mac (plan limits first, Context cleanly below).
    static func items(remote usage: RemoteUsage?, limits: RemoteUsage?, agent: String, details: Bool, span: RemoteUsage.Span = .reply,
                      projectTokensFallback: RemoteUsage.TokenTotals? = nil, showAllAgents: Bool = false, now: Date = Date()) -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = []
        let hasLimits = limits?.limits.contains(where: { !$0.meters.isEmpty }) == true
        if let limits, hasLimits {
            for pool in limits.limits where !pool.meters.isEmpty {
                items.append(.heading(pool.name ?? limits.plan ?? "Plan limits"))
                for meter in pool.meters {
                    let parts = [meter.line(now), meter.resets(now)].compactMap { $0 }.filter { !$0.isEmpty }
                    let fraction = meter.used.map { meter.isOver(now) ? 0 : $0 }
                    items.append(.meter("aere.agentPane.usage.\(pool.id).\(meter.id)", meter.name, value: parts.joined(separator: " · "), fraction: fraction, tone: swatch(meter.tone(now))))
                }
            }
        }
        if let full = usage?.full {
            if hasLimits { items.append(.separator) }
            items.append(.heading("Context"))
            items.append(.meter("aere.agentPane.usage.context", "Context window", value: "\(percent(full)) full", fraction: full, tone: tone(full)))
        }
        if !hasLimits {
            if limits?.isComing == true {
                items.append(.note("Asking \(agent) for limits…"))
            } else if limits?.needsSignIn == true {
                items.append(.note("Sign in to \(agent) on that Mac to see limits."))
            }
        }
        if let spent = usage?.spent {
            items.append(.heading("Spent"))
            items.append(.meter("aere.agentPane.usage.cost", "This chat", value: spent, fraction: nil, tone: .ink))
        }
        let sessionTotals = usage?.sessionTokens.flatMap { $0.isEmpty ? nil : $0 }
        let projectTotals = (usage?.projectTokens ?? projectTokensFallback).flatMap { $0.isEmpty ? nil : $0 }
        var showedSessionLine = false
        if let usage {
            let shown = usage.span(span).flatMap { usage.tokens($0) }
            if (shown != nil || usage.days != nil) && usage.hasDetails {
                items += AgentPaneMenuItem.fold(detailsID, "Tokens", value: shown.map { count($0.total) } ?? "", isOpen: details, usage: usage, span: span)
            } else if let sessionTotals {
                items.append(.meter(sessionTotalID, "This session", value: sessionTotals.compactValue, fraction: nil, tone: .ink))
                showedSessionLine = true
                if let price = usage.atRates { items.append(.meter("aere.agentPane.usage.atRates", "This chat at API rates", value: price, fraction: nil, tone: .ink)) }
            } else {
                if let shown { items.append(.meter("aere.agentPane.usage.total", "Tokens", value: count(shown.total), fraction: nil, tone: .ink)) }
                if let price = usage.atRates { items.append(.meter("aere.agentPane.usage.atRates", "This chat at API rates", value: price, fraction: nil, tone: .ink)) }
            }
        }
        if let sessionTotals, !showedSessionLine {
            items.append(.meter(sessionTotalID, "This session", value: sessionTotals.compactValue, fraction: nil, tone: .ink))
        }
        if let projectTotals {
            items.append(.meter(projectTotalID, "Project total", value: projectTotals.compactValue, fraction: nil, tone: .ink))
        }
        if items.isEmpty { items.append(.note("No usage reported by \(agent) yet.")) }
        if showAllAgents {
            items.append(AgentPaneMenuItem(kind: .action, id: allAgentsID, title: "All agents", isApart: true))
        }
        return items
    }

    /// Ink up to 80 %, orange from 80 %, red from 95 % (or a limit reached).
    static func tone(_ fraction: Double, exceeded: Bool = false) -> AereTheme.Swatch {
        swatch(RemoteUsageText.tone(fraction, isReached: exceeded))
    }

    static func percent(_ fraction: Double) -> String { RemoteUsageText.percent(fraction) }

    static func count(_ n: Int) -> String { RemoteUsageText.count(n) }

    private static func trimmed(_ value: Double, digits: Int) -> String { RemoteUsageText.short(value, digits: digits) }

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

    static func resets(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? { RemoteUsageText.resets(date, now: now, calendar: calendar) }

    /// What a meter says besides its share: its text, "$12.40 of $50.00", "$37.60 left". Nil: nothing.
    static func amounts(_ meter: AgentChatUsage.Meter) -> String? {
        let parts = [meter.text, sums(meter)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{B7} ")
    }

    private static func sums(_ meter: AgentChatUsage.Meter) -> String? {
        let unit = meter.unit
        let parts = [meter.used.map { used in meter.limit.map { "\(money(used, currency: unit)) of \(money($0, currency: unit))" } ?? money(used, currency: unit) },
                     meter.remaining.map { "\(money($0, currency: unit)) left" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{B7} ")
    }

    /// One plan meter's row: "31% used · resets 4:10 PM", "$12.40 of $50.00", "$37.60 left", or its text.
    static func meterItem(_ meter: AgentChatUsage.Meter, poolID: String, now: Date) -> AgentPaneMenuItem {
        var parts = [meter.text, meter.usedPercent.map { "\(AgentInkwell.percent($0 / 100)) used" }, sums(meter)].compactMap { $0 }
        if meter.status == "exceeded", meter.usedPercent == nil { parts.append("limit reached") }
        if let resets = resets(meter.resetsAt, now: now) { parts.append(resets) }
        let fraction = meter.usedPercent.map { $0 / 100 }
        return .meter("aere.agentPane.usage.\(poolID).\(meter.id)", meter.label, value: parts.joined(separator: " · "), fraction: fraction,
                      tone: tone(fraction ?? 0, exceeded: meter.status == "exceeded"))
    }

    /// The tokens as they are shown: the thinking apart from the answer it is counted in, the new input apart from what came from the cache.
    static func tokens(_ tokens: AgentChatUsage.Tokens?, models: [AgentChatUsage.ModelTokens]) -> RemoteUsage.Tokens? {
        guard let tokens else { return nil }
        let isInside = tokens.thoughtInsideOutput == true, thinking = tokens.thought ?? 0
        let answer = tokens.output.map { isInside ? max(0, $0 - thinking) : $0 }
        // New input only when the counts add up in a known way; otherwise the agent's own input count, named as such.
        let fresh = tokens.newInput
        return RemoteUsage.Tokens(total: tokens.total, cacheRead: tokens.cacheRead, cacheWrite: tokens.cacheWrite, newInput: fresh, input: fresh == nil ? tokens.input : nil,
                                  answer: answer, thinking: tokens.thought, models: models.isEmpty ? nil : models.map { .init(name: $0.model, total: $0.tokens.total) })
    }

    /// What a chat's usage says besides its context and the plan's limits, for the menu and for the phone.
    static func report(_ usage: AgentChatUsage, of agent: String, chat: UUID? = nil) -> RemoteUsage {
        var report = RemoteUsage(agent: agent, chat: chat)
        report.reply = tokens(usage.lastTurn, models: usage.lastTurnModels)
        report.whole = tokens(usage.chatTotal, models: usage.chatTotalModels)
        // On a plan it is only what the same work would cost with an API key.
        let price = usage.cost.map { money($0, currency: usage.costCurrency) }
        if usage.isSubscription == true { report.atRates = usage.cost == 0 ? nil : price } else { report.spent = price }
        report.days = usage.days.isEmpty ? nil : usage.days.map { .init(date: $0.date, tokens: $0.tokens) }
        return report
    }

    /// The Inkwell menu's rows. `details`: what is under "Tokens" is unfolded; `span`: whose tokens. `offersContextCommand`: the agent lists `/context`.
    /// `tooOldForLimits`: the agent's version (or "" when unknown) is too old to report plan limits a newer one does
    /// (Antigravity before 1.5.31): the menu says so and offers to update it instead of saying it reports none.
    /// `notesMissingLimits`: false for OpenCode, whose limits depend on the chat's model and on its website answering.
    /// `updateNote`: an update started from here runs or ran ("Updating Antigravity…"): said instead of the offer.
    static func items(_ usage: AgentChatUsage, agent: String, details: Bool, span: RemoteUsage.Span = .reply, offersContextCommand: Bool, tooOldForLimits: String? = nil, notesMissingLimits: Bool = true,
                      updateNote: String? = nil, sessionTokens: RemoteUsage.TokenTotals? = nil, projectTokens: RemoteUsage.TokenTotals? = nil,
                      showAllAgents: Bool = false, now: Date = Date()) -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = []
        if usage.hasLimits {
            for pool in usage.pools where !pool.meters.isEmpty || pool.description != nil {
                let title = pool.label ?? (pool.id == usage.pools.first?.id ? usage.accountLabel : nil) ?? "Plan limits"
                items.append(.heading(title))
                for meter in pool.meters { items.append(meterItem(meter, poolID: pool.id, now: now)) }
                if let description = pool.description { items.append(.note(description)) }
            }
        }
        if let used = usage.contextUsed, let size = usage.contextSize, let fraction = usage.contextFraction {
            if usage.hasLimits { items.append(.separator) }
            items.append(.heading("Context"))
            items.append(.meter("aere.agentPane.usage.context", "\(count(used)) of \(count(size)) tokens", value: "\(percent(fraction)) full",
                                fraction: fraction, tone: tone(fraction)))
        }
        // Money: what the session cost when the account pays per token (or the agent didn't say); on a plan it's only
        // the agent's own price at API rates, so it waits under Tokens, named as such.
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
        } else if !usage.hasLimits, notesMissingLimits {
            items.append(.note("\(agent) doesn't report plan limits."))
        }
        let said = report(usage, of: "")
        let shown = said.span(span).flatMap { said.tokens($0) }
        let sessionTotals = sessionTokens.flatMap { $0.isEmpty ? nil : $0 }
        let projectTotals = projectTokens.flatMap { $0.isEmpty ? nil : $0 }
        var showedSessionLine = false
        if (shown != nil || said.days != nil) && said.hasDetails {
            items += AgentPaneMenuItem.fold(detailsID, "Tokens", value: shown.map { count($0.total) } ?? "", isOpen: details, usage: said, span: span)
        } else if let sessionTotals {
            items.append(.meter(sessionTotalID, "This session", value: sessionTotals.compactValue, fraction: nil, tone: .ink))
            showedSessionLine = true
            if let price = said.atRates { items.append(.meter("aere.agentPane.usage.atRates", "This chat at API rates", value: price, fraction: nil, tone: .ink)) }
        } else {
            if let shown { items.append(.meter("aere.agentPane.usage.total", "Tokens", value: count(shown.total), fraction: nil, tone: .ink)) }
            if let price = said.atRates { items.append(.meter("aere.agentPane.usage.atRates", "This chat at API rates", value: price, fraction: nil, tone: .ink)) }
        }
        if let sessionTotals, !showedSessionLine {
            items.append(.meter(sessionTotalID, "This session", value: sessionTotals.compactValue, fraction: nil, tone: .ink))
        }
        if let projectTotals {
            items.append(.meter(projectTotalID, "Project total", value: projectTotals.compactValue, fraction: nil, tone: .ink))
        }
        if offersContextCommand {
            items.append(AgentPaneMenuItem(kind: .action, id: contextCommandID, title: "See what fills the context",
                                           help: "Runs \(agent)'s own /context in this chat", isApart: true))
        }
        if showAllAgents {
            items.append(AgentPaneMenuItem(kind: .action, id: allAgentsID, title: "All agents", isApart: true))
        }
        return items
    }
}
