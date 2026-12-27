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

/// It fills as what it stands for does.
struct UsageRing: View {
    /// 0 to 1. Nil: not known, so it is empty.
    let full: Double?
    let tone: RemoteUsageText.Tone
    @ScaledMetric private var side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(full: Double?, tone: RemoteUsageText.Tone, side: CGFloat = 17) {
        self.full = full
        self.tone = tone
        _side = ScaledMetric(wrappedValue: side, relativeTo: .footnote)
    }

    var body: some View {
        ZStack {
            Circle().stroke(Color.line, lineWidth: side * 0.17)
            Circle().trim(from: 0, to: full ?? 0).stroke(tone.ink, style: .init(lineWidth: side * 0.17, lineCap: .round)).rotationEffect(.degrees(-90)).opacity((full ?? 0) > 0 ? 1 : 0)
        }
        .padding(side * 0.085)
        .frame(width: side, height: side)
        .animation(Feel.soft.moving(isCalm), value: full)
        .animation(.fade, value: tone)
        .accessibilityHidden(true)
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

/// At the end of the line below its box.
struct UsageButton: View {
    let link: PhoneLink
    let chat: UUID
    let hasWords: Bool
    @Binding var setup: Setup?

    var body: some View {
        let full = link.fullness(of: chat)
        Button { setup = setup == .usage ? nil : .usage } label: {
            HStack(spacing: 6) {
                UsageRing(full: full, tone: RemoteUsageText.tone(full ?? 0))
                if hasWords, let full { Text(RemoteUsageText.percent(full)).monospacedDigit().contentTransition(.numericText()).fixedSize() }
            }
            .font(.system(.footnote, design: .rounded, weight: .heavy))
            .foregroundStyle(Color.ink)
            .padding(.leading, hasWords ? 8 : 2)
            .padding(.trailing, 8)
            .frame(minHeight: 30)
            .contentShape(Rectangle().inset(by: -7))
            .animation(.fade, value: full)
        }
        .buttonStyle(.press)
        .accessibilityLabel("Usage")
        .accessibilityValue(full.map { "\(RemoteUsageText.percent($0)) full" } ?? "")
    }
}

/// In the card: this chat, its agent's plan, and the way to all of them.
struct UsageOfChat: View {
    let link: PhoneLink
    let chat: UUID
    @Environment(AppModel.self) private var app

    var body: some View {
        let state = link.chats[chat]?.state, thread = link.thread(chat), agent = state?.agent ?? thread?.agent ?? "", full = link.fullness(of: chat), usage = link.usage(ofChat: chat)
        VStack(alignment: .leading, spacing: 15) {
            if let full { MeterLine(name: "This chat", line: "\(RemoteUsageText.percent(full)) full", used: full, tone: RemoteUsageText.tone(full)) }
            if let spent = usage?.spent { MeterLine(name: "Spent", line: spent, used: nil, tone: .calm) }
            VStack(alignment: .leading, spacing: 12) {
                AgentHeading(kind: agent, name: state?.agentName ?? thread?.agentName ?? agent, plan: link.usage(of: agent)?.title)
                AgentLimits(link: link, agent: agent)
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, 9)
        .padding(.bottom, 8)
        .task { await link.followUsage() }
        if let usage { TokensOfChat(usage: usage) }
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
private struct TokensOfChat: View {
    let usage: RemoteUsage
    @Environment(AppModel.self) private var app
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
            MoneyLine(name: "This chat at API rates", value: price).padding(.horizontal, 9)
        }
    }

    private func line(_ tokens: RemoteUsage.Tokens?, @ViewBuilder arrow: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text("Tokens").bold().frame(maxWidth: .infinity, alignment: .leading)
            if let tokens { Text(verbatim: RemoteUsageText.count(tokens.total)).font(.subheadline).soft().monospacedDigit().contentTransition(.numericText()) }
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
                    ModeLine(option: option) { if let new = RemoteUsage.Span(rawValue: $0) { app.tokenSpan = new } }
                } else { Text(Self.name(span)).font(.small).soft() }
                if tokens.addsUp { TokenBar(tokens: tokens) }
                let read = tokens.parts.filter { !$0.isWritten }, written = tokens.parts.filter(\.isWritten)
                // Below each other where the letters are large.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) { TokenParts(parts: read); TokenParts(parts: written) }
                    VStack(spacing: 8) { TokenParts(parts: read); TokenParts(parts: written) }
                }
                if let models = tokens.models, !models.isEmpty {
                    rule
                    ForEach(models, id: \.name) { MoneyLine(name: $0.name, value: RemoteUsageText.count($0.total)) }
                }
            }
            if let price = usage.atRates {
                rule
                MoneyLine(name: "This chat at API rates", value: price)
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

private struct TokenParts: View {
    let parts: [RemoteUsage.Tokens.Part]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(parts) { part in
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(part.kind.ink).frame(width: 12, height: 12)
                    Text(part.name).font(.subheadline).fixedSize()
                    Spacer(minLength: 4)
                    Text(verbatim: RemoteUsageText.count(part.count)).font(.system(.subheadline, design: .rounded, weight: .heavy)).monospacedDigit().contentTransition(.numericText()).fixedSize()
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

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: name).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: value).soft().monospacedDigit().contentTransition(.numericText()).fixedSize()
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
    @Environment(AppModel.self) private var app
    var body: some View {
        ZStack { if let meter = app.scarce(to) { UsageRing(full: meter.used ?? 1, tone: meter.tone(), side: 14).transition(.opacity) } }.animation(.fade, value: app.scarce(to))
    }
}

// MARK: - All of them

struct UsageScreen: View {
    /// The one it starts with.
    let mac: UUID
    @State private var picked: UUID?
    @Environment(AppModel.self) private var app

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
