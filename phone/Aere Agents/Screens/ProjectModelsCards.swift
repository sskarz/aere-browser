//
//  ProjectModelsCards.swift
//  Aere Agents
//
//  (`a16` Option A) Visual Role Cards for Project Settings ▸ Models on iPhone & iPhone Duo:
//    - Default state: calm 1-row ink card (`Using AI Agents defaults` + compact live summary + `Customize`).
//    - Customized state: Coordinator hero card + per-harness Thread cards with brand icons, smart-truncated model
//      pill, and inline Effort bar ONLY when that model supports live effort options.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ProjectModelsSection: View {
    let cards: ProjectModelCards
    let isExpanded: Bool
    let isDisabled: Bool
    let onCustomize: () -> Void
    let onReset: () -> Void
    let onPickModel: (ProjectModelCards.Card) -> Void
    let onPickEffort: (ProjectModelCards.Effort, String?) -> Void
    let onOpenEffortSheet: (ProjectModelCards.Card, ProjectModelCards.Effort) -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private var showsCards: Bool { cards.isCustomized || isExpanded }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !showsCards {
                defaultsCard
                    .transition(.opacity)
            } else {
                roleCards
                    .transition(.opacity)
            }
        }
        .disabled(isDisabled)
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: showsCards)
    }

    // MARK: Section header

    private var header: some View {
        HStack(spacing: 10) {
            Text("Models")
                .font(.system(.subheadline, design: .rounded, weight: .heavy))
                .soft()
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if showsCards, cards.canReset {
                Button("Use defaults") {
                    Keyboard.putAway()
                    onReset()
                }
                .buttonStyle(.inkSmall)
                .accessibilityLabel("Use AI Agents defaults")
                .accessibilityIdentifier("aere.project.models.useDefaults")
            }
        }
    }

    // MARK: Collapsed 1-row default card

    private var defaultsCard: some View {
        HStack(spacing: 12) {
            agentIconStack
            VStack(alignment: .leading, spacing: 2) {
                Text("Using AI Agents defaults")
                    .font(.subheadline.bold())
                    .lineLimit(2)
                if !cards.summaryText.isEmpty {
                    Text(verbatim: cards.summaryText)
                        .font(.footnote)
                        .soft()
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button("Customize") {
                Keyboard.putAway()
                onCustomize()
            }
            .buttonStyle(.inkSmall)
            .accessibilityIdentifier("aere.project.models.customize")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 58)
        .onInk()
    }

    @ViewBuilder private var agentIconStack: some View {
        let kinds = cards.summaryAgents
        if !kinds.isEmpty {
            HStack(spacing: -6) {
                ForEach(kinds, id: \.self) { kind in
                    AgentMark(kind: kind, side: 24)
                        .padding(3)
                        .background(Color.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.line, lineWidth: 1.5) }
                }
            }
            .accessibilityHidden(true)
        }
    }

    // MARK: Expanded visual Role Cards

    @ViewBuilder private var roleCards: some View {
        if let coordinator = cards.coordinator {
            coordinatorCard(coordinator)
        }
        if !cards.threads.isEmpty {
            Text("THREADS")
                .font(.system(.caption, design: .rounded, weight: .heavy))
                .soft()
                .padding(.top, cards.coordinator == nil ? 0 : 6)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)

            if horizontalSize == .regular && !textSize.isAccessibilitySize && cards.threads.count > 1 {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10, alignment: .top),
                                    GridItem(.flexible(), spacing: 10, alignment: .top)],
                          spacing: 10) {
                    ForEach(cards.threads) { threadCard($0) }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(cards.threads) { threadCard($0) }
                }
            }
        }
    }

    // MARK: Coordinator hero card

    private func coordinatorCard(_ card: ProjectModelCards.Card) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                Keyboard.putAway()
                onPickModel(card)
            } label: {
                HStack(spacing: 12) {
                    AgentMark(kind: card.agentKind, side: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("COORDINATOR")
                            .font(.system(.caption2, design: .rounded, weight: .heavy))
                            .soft()
                        modelValueLine(card.display, isHero: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    PenMark(.down, side: 12, weight: 2.8)
                        .soft()
                        .padding(.leading, 4)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Coordinator model, \(card.agentName)")
            .accessibilityValue(accessibleModelValue(card.display))
            .accessibilityIdentifier("aere.project.models.coordinator")

            if let effort = card.effort {
                effortControl(card: card, effort: effort)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onInk()
    }

    // MARK: Per-harness Thread card

    private func threadCard(_ card: ProjectModelCards.Card) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                Keyboard.putAway()
                onPickModel(card)
            } label: {
                HStack(spacing: 11) {
                    AgentMark(kind: card.agentKind, side: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(verbatim: card.agentName)
                                .font(.subheadline.bold())
                                .lineLimit(1)
                            if card.isPrimary {
                                DefaultRoleBadge()
                            }
                        }
                        modelValueLine(card.display, isHero: false)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    PenMark(.down, side: 12, weight: 2.8)
                        .soft()
                        .padding(.leading, 2)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(card.agentName) threads model\(card.isPrimary ? ", default" : "")")
            .accessibilityValue(accessibleModelValue(card.display))
            .accessibilityIdentifier("aere.project.models.thread.\(card.agentKind)")

            if let effort = card.effort {
                effortControl(card: card, effort: effort)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onInk()
    }

    // MARK: Shared role-card primitives

    private func modelValueLine(_ display: ProjectModelCards.DisplayModel, isHero: Bool) -> some View {
        HStack(spacing: 5) {
            if isHero {
                Text(verbatim: display.primary)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if let badge = display.badge {
                    ModelDisplayChip(text: badge, isGo: display.isGo)
                        .layoutPriority(0)
                }
            } else {
                if let badge = display.badge {
                    ModelDisplayChip(text: badge, isGo: display.isGo)
                        .layoutPriority(0)
                }
                Text(verbatim: display.primary)
                    .font(.footnote.weight(.semibold))
                    .soft()
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
            }
        }
    }

    @ViewBuilder private func effortControl(card: ProjectModelCards.Card, effort: ProjectModelCards.Effort) -> some View {
        if effort.usesInlineBar && !textSize.isAccessibilitySize {
            InlineEffortBar(
                identifierPrefix: "aere.project.models.effort.\(effort.optionID)",
                accessibilityPrefix: "\(card.role == "coordinator" ? "Coordinator" : card.agentName) \(effort.title)",
                choices: effort.choices,
                selected: effort.selected
            ) { chosen in
                onPickEffort(effort, chosen)
            }
        } else {
            Button {
                Keyboard.putAway()
                onOpenEffortSheet(card, effort)
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: effort.title)
                        .font(.footnote.weight(.bold))
                        .soft()
                    Spacer(minLength: 4)
                    Text(verbatim: effort.selectedName)
                        .font(.footnote.weight(.bold))
                    PenMark(.down, side: 10, weight: 2.6).soft()
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.line, lineWidth: 1.5) }
            }
            .buttonStyle(.press)
            .accessibilityIdentifier("aere.project.models.effort.\(effort.optionID)")
        }
    }

    private func accessibleModelValue(_ display: ProjectModelCards.DisplayModel) -> String {
        if let badge = display.badge { return "\(badge), \(display.primary)" }
        return display.primary
    }
}

/// Subtle **`Default`** badge placed beside the active default Threads harness name (`a16` Option A).
struct DefaultRoleBadge: View {
    var body: some View {
        Text("Default")
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .foregroundStyle(Color.card)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.ink, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
    }
}

/// Subtle leading chip inside model rows (`Auto`, `OpenCode Go`, or provider name).
/// Bounded horizontally so dynamic provider names never crowd out the model label on narrow cards.
struct ModelDisplayChip: View {
    let text: String
    var isGo = false

    var body: some View {
        Text(verbatim: text)
            .font(.system(.caption2, design: .rounded, weight: .heavy))
            .foregroundStyle(isGo ? Color.web : .inkSoft)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(maxWidth: 112, alignment: .leading)
            .background((isGo ? Color.web : Color.ink).opacity(isGo ? 0.12 : 0.08),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                if isGo {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.web.opacity(0.32), lineWidth: 1)
                }
            }
    }
}

/// Inline segmented Effort bar matching `a16` Option A (`Default` + live harness choices only).
struct InlineEffortBar: View {
    var identifierPrefix = "aere.project.models.effort"
    let accessibilityPrefix: String
    let choices: [AgentModelEffort]
    let selected: String?
    let onSelect: (String?) -> Void

    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        HStack(spacing: 2) {
            segment(title: "Default", value: nil, isSelected: selected == nil)
            ForEach(choices) { choice in
                segment(title: choice.name, value: choice.value, isSelected: selected == choice.value)
            }
        }
        .padding(3)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.line, lineWidth: 1.5) }
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: selected)
    }

    private func segment(title: String, value: String?, isSelected: Bool) -> some View {
        Button {
            Keyboard.putAway()
            if selected != value { onSelect(value) }
        } label: {
            Text(verbatim: title)
                .font(.system(.caption, design: .rounded, weight: isSelected ? .heavy : .semibold))
                .foregroundStyle(isSelected ? Color.card : .inkSoft)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 38)
                .padding(.horizontal, 4)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.ink)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityLabel("\(accessibilityPrefix): \(title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("\(identifierPrefix).\(value ?? "default")")
    }
}
