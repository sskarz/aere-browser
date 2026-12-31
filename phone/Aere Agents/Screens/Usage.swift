//
//  Usage.swift
//  Aere Agents
//
//  How full a chat is and how much of each agent's plan is used, as the Mac's Inkwell shows it (docs/features/inkwell.md, "On the iPhone"): a ring
//  below a chat's box, what it opens in `SetupCard`, and a page with every agent. All of it is what the agents say, nothing is worked out here.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

extension RemoteUsageText.Tone {
    var ink: Color {
        switch self {
        case .calm: .ink
        case .low: Color(.warn)
        case .out: .signal
        }
    }
}

/// It fills as what it stands for does. Supports both single ring (single-window plans, context fallback, step progress)
/// and Concentric Twin Rings (a3 Option A: outer = 5-hour window, inner = weekly window).
struct UsageRing: View {
    let outer: RemoteUsageIndicator.Ring?
    let inner: RemoteUsageIndicator.Ring?
    @ScaledMetric private var side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(full: Double?, tone: RemoteUsageText.Tone, side: CGFloat = 17) {
        self.outer = full.map { RemoteUsageIndicator.Ring(fraction: $0, tone: tone) }
        self.inner = nil
        _side = ScaledMetric(wrappedValue: side, relativeTo: .footnote)
    }

    init(indicator: RemoteUsageIndicator, side: CGFloat = 17) {
        self.outer = indicator.outerRing
        self.inner = indicator.innerRing
        _side = ScaledMetric(wrappedValue: side, relativeTo: .footnote)
    }

    var body: some View {
        ZStack {
            if let outer, let inner {
                // Dual-window Concentric Twin Rings (a3 proportions at 16pt): outer = 5-hour, inner = weekly.
                ring(fraction: outer.fraction, tone: outer.tone, diameter: side * 0.775, lineWidth: side * 0.128, trackOpacity: 0.18, activeOpacity: 1)
                ring(fraction: inner.fraction, tone: inner.tone, diameter: side * 0.406, lineWidth: side * 0.1125, trackOpacity: 0.13, activeOpacity: inner.tone == .calm ? 0.56 : 1)
            } else {
                // Single-window plan, context fallback, or empty track (no dead inner ring).
                ring(fraction: outer?.fraction ?? 0, tone: outer?.tone ?? .calm, diameter: side * 0.76, lineWidth: side * 0.132, trackOpacity: 0.18, activeOpacity: 1)
            }
        }
        .frame(width: side, height: side)
        .animation(Feel.soft.moving(isCalm), value: outer)
        .animation(Feel.soft.moving(isCalm), value: inner)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func ring(fraction: Double, tone: RemoteUsageText.Tone, diameter: CGFloat, lineWidth: CGFloat, trackOpacity: Double, activeOpacity: Double) -> some View {
        let shown = fraction > 0 ? min(1, max(0.03, fraction)) : 0
        ZStack {
            Circle().stroke(Color.ink.opacity(trackOpacity), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(tone.ink.opacity(activeOpacity), style: .init(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(fraction > 0 ? 1 : 0)
        }
        .frame(width: diameter, height: diameter)
    }
}

/// One limit, or a chat: its name, how much of it is used, and a bar.
struct MeterLine: View {
    let name: String
    let line: String
    var note: String?
    /// Nil: a sum of money, say, has no bar.
    let used: Double?
    let tone: RemoteUsageText.Tone
    /// The bar runs out from the start when it comes on screen.
    @State private var isOut = false
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title.fixedSize()
                    Spacer(minLength: 4)
                    said.fixedSize()
                }
                VStack(alignment: .leading, spacing: 1) { title; said }
            }
            if let used {
                GeometryReader { space in
                    // Never less than its round ends, once anything is used.
                    let part = min(1, max(0, used)), width = part == 0 ? 0 : max(8, space.size.width * part)
                    Capsule().fill(tone.ink).frame(width: isOut || isCalm ? width : 0)
                }
                .frame(height: 8)
                .background { Capsule().strokeBorder(Color.ink, lineWidth: 1.6) }
                .animation(Feel.soft.moving(isCalm), value: used)
                .animation(Feel.soft.moving(isCalm), value: isOut)
            }
        }
        .animation(.fade, value: tone)
        .onAppear { isOut = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue([line, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private var title: some View { Text(verbatim: name).font(.system(.body, design: .rounded, weight: .bold)) }
    private var said: some View {
        // Large letters: below each other, or both would break in the middle.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) { parts }
            VStack(alignment: .leading, spacing: 1) { parts }
        }
        .monospacedDigit()
        .animation(.fade, value: line)
    }
    @ViewBuilder private var parts: some View {
        if !line.isEmpty { Text(verbatim: line).font(.system(.subheadline, design: .rounded, weight: .heavy)).foregroundStyle(tone.ink).contentTransition(.numericText()) }
        if let note { Text(verbatim: note).font(.small).soft() }
    }
}

/// What one agent says about its plan.
struct AgentLimits: View {
    let link: PhoneLink
    let agent: String

    var body: some View {
        let usage = link.usage(of: agent), rows = usage?.rows ?? []
        // A limit may begin anew while this is on screen.
        TimelineView(.everyMinute) { time in
            VStack(alignment: .leading, spacing: 14) {
                if rows.isEmpty || link.needsSignIn(agent) || link.signIn(of: agent) != nil { nothing(isKnown: usage != nil) } else {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 8) {
                            if let heading = row.heading { Text(verbatim: heading).font(.small).soft().accessibilityAddTraits(.isHeader) }
                            MeterLine(name: row.name, line: row.meter.line(time.date), note: row.meter.resets(time.date),
                                      used: row.meter.used.map { row.meter.isOver(time.date) ? 0 : $0 }, tone: row.meter.tone(time.date))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // From the last time that Mac was there.
            .opacity(link.isFresh ? 1 : 0.6)
            .animation(.fade, value: link.isFresh)
        }
        .motion(value: rows.map(\.id))
    }

    @ViewBuilder private func nothing(isKnown: Bool) -> some View {
        if link.needsSignIn(agent) || link.signIn(of: agent) != nil { SignInCard(link: link, agent: agent, isFlat: true).padding(.horizontal, -9).transition(.inTurn) }
        else if link.usage(of: agent)?.needsSignIn == true || link.agents?.first(where: { $0.kind == agent })?.isSignedOut == true { words("Sign in on your Mac") }
        else if link.looksForUsage(of: agent) { LoopMark(side: 20).frame(minHeight: 24).accessibilityLabel("Loading").transition(.inTurn) }
        else if isKnown { words("Not reported") }
        else if !link.isFresh { words(link.trouble == nil ? "Connecting" : "Away") }
    }
    private func words(_ text: String) -> some View { Text(text).font(.subheadline).soft().transition(.inTurn) }
}

// MARK: - From a chat

/// At the end of the line below its box. On narrow widths (Duo cover screen, tight split) `hasWords` is false so only the ring + urgency color show.
struct UsageButton: View {
    let link: PhoneLink
    let chat: UUID
    let hasWords: Bool
    @Binding var setup: Setup?

    var body: some View {
        let agent = link.agent(of: chat) ?? link.thread(chat)?.agent ?? ""
        TimelineView(.everyMinute) { time in
            let indicator = RemoteUsageIndicator.make(limits: link.usage(of: agent)?.limits ?? [], contextFraction: link.fullness(of: chat), now: time.date)
            Button { setup = setup == .usage ? nil : .usage } label: {
                HStack(spacing: 5) {
                    UsageRing(indicator: indicator)
                    if hasWords, indicator.primaryFraction != nil {
                        Text(indicator.labelText)
                            .foregroundStyle(indicator.primaryTone.ink)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .fixedSize()
                    }
                }
                .font(.system(.footnote, design: .rounded, weight: .heavy))
                .foregroundStyle(Color.ink)
                .padding(.leading, hasWords && indicator.primaryFraction != nil ? 7 : 3)
                .padding(.trailing, hasWords && indicator.primaryFraction != nil ? 8 : 3)
                .frame(minHeight: 30)
                .contentShape(Rectangle().inset(by: -7))
                .animation(.fade, value: indicator)
            }
            .buttonStyle(.press)
            .accessibilityLabel("Usage")
            .accessibilityValue(indicator.accessibilityValue)
        }
    }
}

/// In the card: plan limits first (5-hour + weekly), Context window cleanly below; falls back to Context at top when no plan limit applies.
/// In compact landscape (`verticalSizeClass == .compact`), places up to 3 meters side by side with zero scroll.
struct UsageOfChat: View {
    let link: PhoneLink
    let chat: UUID
    private let app = AppModel.shared
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let state = link.chats[chat]?.state, thread = link.thread(chat), agent = state?.agent ?? thread?.agent ?? "", full = link.fullness(of: chat), usage = link.usage(ofChat: chat)
        let agentUsage = link.usage(of: agent), rows = agentUsage?.rows ?? []
        let hasLimits = !rows.isEmpty && !link.needsSignIn(agent) && link.signIn(of: agent) == nil
        let isHorizontalCompact = height == .compact && !textSize.isAccessibilitySize && hasLimits && rows.count <= 2
        VStack(alignment: .leading, spacing: 14) {
            if hasLimits {
                AgentHeading(kind: agent, name: state?.agentName ?? thread?.agentName ?? agent, plan: agentUsage?.title)
                if isHorizontalCompact {
                    TimelineView(.everyMinute) { time in
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                if index > 0 { Rectangle().fill(Color.line).frame(width: 1).padding(.horizontal, 10) }
                                MeterLine(name: row.qualifiedName, line: row.meter.line(time.date), note: row.meter.resets(time.date),
                                          used: row.meter.used.map { row.meter.isOver(time.date) ? 0 : $0 }, tone: row.meter.tone(time.date))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if let full {
                                Rectangle().fill(Color.line).frame(width: 1).padding(.horizontal, 10)
                                MeterLine(name: "Context window", line: "\(RemoteUsageText.percent(full)) full", used: full, tone: RemoteUsageText.tone(full))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .opacity(link.isFresh ? 1 : 0.6)
                        .animation(.fade, value: link.isFresh)
                    }
                } else {
                    AgentLimits(link: link, agent: agent)
                    if let full {
                        Rectangle().fill(Color.line).frame(height: 1.5)
                        Text("Context").font(.small).soft().accessibilityAddTraits(.isHeader)
                        MeterLine(name: "Context window", line: "\(RemoteUsageText.percent(full)) full", used: full, tone: RemoteUsageText.tone(full))
                    }
                }
                if let spent = usage?.spent { MeterLine(name: "Spent", line: spent, used: nil, tone: .calm) }
            } else {
                if let full { MeterLine(name: "This chat", line: "\(RemoteUsageText.percent(full)) full", used: full, tone: RemoteUsageText.tone(full)) }
                if let spent = usage?.spent { MeterLine(name: "Spent", line: spent, used: nil, tone: .calm) }
                VStack(alignment: .leading, spacing: 12) {
                    AgentHeading(kind: agent, name: state?.agentName ?? thread?.agentName ?? agent, plan: agentUsage?.title)
                    AgentLimits(link: link, agent: agent)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, 9)
        .padding(.bottom, 8)
        .task { await link.followUsage() }
        if let usage { TokensOfChat(usage: usage).id(TokensOfChat.place) }
        let sessionTotals = usage?.sessionTokens.flatMap { $0.isEmpty ? nil : $0 }
        let projectFallback = link.chats[chat].flatMap { $0.project == RemoteWire.noProject ? nil : link.project($0.project)?.tokenTotals }
            ?? link.projects.first(where: { $0.chats.contains { $0.id == chat } })?.tokenTotals
        let projectTotals = (usage?.projectTokens ?? projectFallback).flatMap { $0.isEmpty ? nil : $0 }
        if sessionTotals != nil || projectTotals != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let sessionTotals {
                    MoneyLine(name: "This session", value: sessionTotals.compactValue, isBold: true)
                }
                if let projectTotals {
                    MoneyLine(name: "Project total", value: projectTotals.compactValue, isBold: true)
                }
            }
            .padding(.horizontal, 9)
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
        Button { app.showUsage(on: link.id) } label: {
            HStack {
                Text("All agents").bold().frame(maxWidth: .infinity, alignment: .leading)
                PenMark(.next, side: 13, weight: 2.8).soft()
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
    }
}

// MARK: What its tokens went to

/// It unfolds, as "Tokens" does in the Mac's menu (`AgentUsageDetailsView`).
struct TokensOfChat: View {
    let usage: RemoteUsage
    /// Where the card scrolls to as it unfolds.
    static let place = "tokens"
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let span = usage.span(app.tokenSpan), tokens = span.flatMap { usage.tokens($0) }
        if tokens != nil || usage.days != nil {
            VStack(spacing: 0) {
                if usage.hasDetails {
                    Button { app.showsTokens.toggle() } label: {
                        line(tokens) { PenMark(.down, side: 12, weight: 3).rotationEffect(.degrees(app.showsTokens ? 180 : 0)).opacity(0.7) }
                    }
                    .buttonStyle(.pressRow)
                    .accessibilityHint(app.showsTokens ? "Folds the details" : "Shows the details")
                    if app.showsTokens { details(span, tokens).padding(.horizontal, 9).padding(.top, 2).padding(.bottom, 12).transition(.opacity) }
                } else { line(tokens) { EmptyView() } }
            }
            .clipped()
            .animation(Feel.quiet.moving(isCalm) ?? .fade, value: app.showsTokens)
            .animation(Feel.quiet.moving(isCalm) ?? .fade, value: usage)
            .animation(Feel.quiet.moving(isCalm) ?? .fade, value: span)
        } else if let price = usage.atRates {
            MoneyLine(name: "This chat at API rates", value: price, isBold: true).padding(.horizontal, 9)
        }
    }

    private func line(_ tokens: RemoteUsage.Tokens?, @ViewBuilder arrow: () -> some View) -> some View {
        let name = Text("Tokens").bold().fixedSize()
        let count = tokens.map { Text(verbatim: RemoteUsageText.count($0.total)).font(.subheadline).soft().monospacedDigit().contentTransition(.numericText()).fixedSize() }
        return HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { name; Spacer(minLength: 0); count }
                VStack(alignment: .leading, spacing: 1) { name; count }.frame(maxWidth: .infinity, alignment: .leading)
            }
            arrow()
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 46)
        .contentShape(.rect)
    }

    private func details(_ span: RemoteUsage.Span?, _ tokens: RemoteUsage.Tokens?) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            if let span, let tokens {
                if usage.spans.count > 1 {
                    let option = RemoteOption(id: "span", name: "Whose tokens", kind: "span", value: span.rawValue,
                                              choices: [RemoteUsage.Span.reply, .whole].map { .init(value: $0.rawValue, name: Self.name($0)) })
                    let pick = { (value: String) in if let new = RemoteUsage.Span(rawValue: value) { app.tokenSpan = new } }
                    ViewThatFits(in: .horizontal) {
                        ModeLine(option: option, pick: pick)
                        ModeLine(option: option, isStacked: true, pick: pick)
                    }
                } else { Text(Self.name(span)).font(.small).soft() }
                if tokens.addsUp { TokenBar(tokens: tokens) }
                let read = tokens.parts.filter { !$0.isWritten }, written = tokens.parts.filter(\.isWritten)
                // Below each other where the letters are large.
                ViewThatFits(in: .horizontal) {
                    SideBySide(gap: 14) { TokenParts(parts: read); TokenParts(parts: written) }
                    VStack(spacing: 8) { TokenParts(parts: read); TokenParts(parts: written) }
                }
                if let models = tokens.models, !models.isEmpty {
                    rule
                    ForEach(models, id: \.name) { MoneyLine(name: $0.name, value: RemoteUsageText.count($0.total)) }
                }
            }
            if let price = usage.atRates {
                rule
                MoneyLine(name: "This chat at API rates", value: price, isBold: true)
            }
            if let days = usage.days, !days.isEmpty {
                rule
                TokenDays(days: days)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rule: some View { Rectangle().fill(Color.line).frame(height: 1.5) }
    private static func name(_ span: RemoteUsage.Span) -> String { span == .reply ? "Last reply" : "Whole chat" }
}

extension RemoteUsage.Tokens.Part.Kind {
    /// The Mac has the same in `AgentUsageDetails.swift`.
    fileprivate var ink: Color {
        switch self {
        case .cacheRead: Color(.tokenRead)
        case .cacheWrite: Color(.tokenWritten)
        case .newInput, .input: .ink
        case .answer: .signal
        case .thinking: Color(.tokenThought)
        }
    }
}

/// All of the tokens, each part as long as its share.
private struct TokenBar: View {
    let tokens: RemoteUsage.Tokens

    var body: some View {
        let kinds = RemoteUsage.Tokens.Part.Kind.allCases, parts = tokens.parts
        GeometryReader { space in
            let spots = RemoteUsage.Tokens.spots(kinds.map { kind in Double(parts.first { $0.kind == kind }?.count ?? 0) }, in: space.size.width)
            ZStack(alignment: .topLeading) {
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    Rectangle().fill(kind.ink).frame(width: spots[index].width).offset(x: spots[index].start)
                }
            }
        }
        .frame(height: 18)
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.ink, lineWidth: 1.6) }
        .accessibilityHidden(true)
    }
}

/// Columns that are as wide as what is in them, and share what is left. (An `HStack` gives each the same width, and a row too wide for
/// that stood out over the others of its column.)
private struct SideBySide: Layout {
    let gap: CGFloat

    private func widths(_ proposal: ProposedViewSize, _ columns: Subviews) -> [CGFloat] {
        let own = columns.map { $0.sizeThatFits(.unspecified).width }, sum = own.reduce(0, +) + gap * CGFloat(max(0, columns.count - 1))
        let spare = max(0, (proposal.width ?? sum) - sum) / CGFloat(max(1, columns.count))
        return own.map { $0 + spare }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let wide = widths(proposal, subviews)
        return CGSize(width: wide.reduce(0, +) + gap * CGFloat(max(0, wide.count - 1)),
                      height: zip(subviews, wide).map { $0.sizeThatFits(.init(width: $1, height: nil)).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (column, width) in zip(subviews, widths(.init(width: bounds.width, height: nil), subviews)) {
            column.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: nil))
            x += width + gap
        }
    }
}

private struct TokenParts: View {
    let parts: [RemoteUsage.Tokens.Part]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(parts) { part in
                let swatch = RoundedRectangle(cornerRadius: 4, style: .continuous).fill(part.kind.ink).frame(width: 12, height: 12)
                let name = Text(part.name).font(.subheadline)
                let count = Text(verbatim: RemoteUsageText.count(part.count)).font(.system(.subheadline, design: .rounded, weight: .heavy)).monospacedDigit().contentTransition(.numericText()).fixedSize()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) { swatch; name.fixedSize(); Spacer(minLength: 0); count }
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        swatch
                        VStack(alignment: .leading, spacing: 1) { name; count }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
    }
}

/// A name, and its number or price.
private struct MoneyLine: View {
    let name: String
    let value: String
    var isBold = false

    var body: some View {
        let name = Text(verbatim: name)
        let value = Text(verbatim: value).fontWeight(isBold ? .heavy : nil).foregroundStyle(isBold ? Color.ink : .inkSoft).monospacedDigit().contentTransition(.numericText())
        // Large letters: below each other.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) { name.fixedSize(); Spacer(minLength: 0); value.fixedSize() }
            VStack(alignment: .leading, spacing: 1) { name; value }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// The account's last days. A tap on one says how many it had.
private struct TokenDays: View {
    let days: [RemoteUsage.Day]
    @State private var picked: String?

    var body: some View {
        let shown = days.first { $0.date == picked } ?? days[days.count - 1], most = max(1, days.map(\.tokens).max() ?? 1)
        VStack(spacing: 10) {
            MoneyLine(name: "All chats, by day", value: "\(RemoteUsageText.day(shown.date)), \(RemoteUsageText.count(shown.tokens))")
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(days, id: \.date) { day in
                    UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous)
                        .fill(day == shown ? Color.ink : Color(.tokenRead))
                        .frame(maxWidth: 24)
                        .frame(height: max(3, 58 * Double(day.tokens) / Double(most)))
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .contentShape(.rect)
                        .onTapGesture { picked = day.date }
                }
            }
            .frame(height: 58)
            .animation(.fade, value: shown)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAdjustableAction { way in
            guard let index = days.firstIndex(of: shown) else { return }
            let next = way == .increment ? index + 1 : index - 1
            if days.indices.contains(next) { picked = days[next].date }
        }
    }
}

private struct AgentHeading: View {
    let kind: String
    let name: String
    let plan: String?

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(kind: kind)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title.fixedSize()
                    Spacer(minLength: 4)
                    said.fixedSize()
                }
                VStack(alignment: .leading, spacing: 1) { title; said }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var title: some View { Text(verbatim: name).font(.system(.body, design: .rounded, weight: .heavy)) }
    @ViewBuilder private var said: some View { if let plan { Text(verbatim: plan).font(.small).soft() } }
}

/// On an agent that is picked for a new chat: it has little left.
struct NearlyOut: View {
    let to: Addressee
    private let app = AppModel.shared
    var body: some View {
        ZStack { if let meter = app.scarce(to) { UsageRing(full: meter.used ?? 1, tone: meter.tone(), side: 14).transition(.opacity) } }.animation(.fade, value: app.scarce(to))
    }
}

// MARK: - All of them

struct UsageScreen: View {
    /// The one it starts with.
    let mac: UUID
    @State private var picked: UUID?
    private let app = AppModel.shared

    var body: some View {
        let links = app.shown.links, link = links.first { $0.id == picked ?? mac } ?? links.first
        ListPage(title: "Usage") {
            VStack(alignment: .leading, spacing: 20) {
                if links.count > 1 {
                    let option = RemoteOption(id: "mac", name: "Mac", kind: "mac", value: link?.id.uuidString ?? "", choices: links.map { .init(value: $0.id.uuidString, name: $0.name) })
                    let line = ModeLine(option: option) { picked = UUID(uuidString: $0) }
                    ViewThatFits(in: .horizontal) {
                        line.frame(maxWidth: 360)
                        ScrollView(.horizontal) { line.fixedSize() }.scrollIndicators(.hidden)
                    }
                }
                if let link { AgentsOfMac(link: link).id(link.id).transition(.inTurn) }
            }
            .padding(.horizontal, 6)
            .animation(.fade, value: link?.id)
        }
    }
}

private struct AgentsOfMac: View {
    let link: PhoneLink

    var body: some View {
        let agents = link.agentsAndSignedOut ?? []
        let tokenProjects = link.projects.filter { $0.tokenTotals.map { !$0.isEmpty } == true }
        let allProjectTotals = RemoteUsage.TokenTotals.sum(tokenProjects.compactMap(\.tokenTotals))
        VStack(alignment: .leading, spacing: 0) {
            MacTrouble(link: link, isInUse: true)
            if link.saysUsage || !link.isFresh {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 30, alignment: .top)], alignment: .leading, spacing: 28) {
                    ForEach(agents) { agent in
                        VStack(alignment: .leading, spacing: 13) {
                            AgentHeading(kind: agent.kind, name: agent.name, plan: link.usage(of: agent.kind)?.title)
                            AgentLimits(link: link, agent: agent.kind)
                        }
                    }
                }
                if agents.isEmpty, link.looksForAgents { LoopMark(side: 24).frame(maxWidth: .infinity, minHeight: 92).accessibilityLabel("Loading") }
                if !allProjectTotals.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Rectangle().fill(Color.line).frame(height: 1.5).padding(.top, 24)
                        Text("Tokens").font(.small).soft().accessibilityAddTraits(.isHeader)
                        MoneyLine(name: "Open projects", value: allProjectTotals.compactValue, isBold: true)
                        if let breakdown = allProjectTotals.breakdownLine {
                            Text(verbatim: breakdown).font(.small).soft()
                        }
                        ForEach(tokenProjects) { project in
                            if let totals = project.tokenTotals {
                                MoneyLine(name: project.name, value: totals.compactValue)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { Text("Update Aere on \(link.name) to see its usage.").font(.subheadline).soft() }
        }
        .motion(value: agents.map(\.kind))
        .task { await link.followUsage() }
    }
}

extension AppModel {
    func scarce(_ to: Addressee) -> RemoteUsage.Meter? { if case .agent(let mac, let kind) = to { shown[mac]?.usage(of: kind)?.scarce() } else { nil } }

    /// From a chat it lies over that, or beside it where a project's threads are. From the sidebar it is a page of its own (`Sidebar`).
    func showUsage(on mac: UUID) {
        setup = nil
        if case .usage? = path.last { return }
        path.append(.usage(mac: mac))
    }
}
