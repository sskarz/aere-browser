//
//  RelayCapsuleView.swift
//  Aere Agents
//
//  (a23 Option A) Quiet borderless coordinator handoff row + Grouped Thread Drawer sheet for Standard iPhone and iPhone Duo.
//  Consecutive coordinator↔thread handoffs collapse into one calm disclosure row:
//  - Live: blue live dot, `Working · N threads` with the latest handoff subtitle.
//  - Settled: quiet `N handoffs · N threads` without a border or card fill.
//  - Tap: opens the Grouped Thread Drawer sheet with `By thread` and `Timeline` views. Each row
//    expands inline to show full unclipped handoff text, folded replies, and attached steps; a
//    separate `Open` button jumps directly to that thread.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct RelayCapsuleView: View {
    let run: CoordinatorRelay.Run
    let steps: [RemoteEntry]
    let stepsByEntry: [Int: [RemoteEntry]]
    let link: PhoneLink
    let project: UUID
    let media: ChatMedia

    @State private var isSheetOpen = false
    @State private var selectedTab: CoordinatorRelay.Tab = .byThread
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize
    private let app = AppModel.shared

    var body: some View {
        Button { isSheetOpen = true } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    if run.isLive {
                        Circle()
                            .fill(Color(.stampBlue))
                            .frame(width: 7, height: 7)
                            .opacity(!isCalm && pulse ? 0.45 : 1)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: run.rowTitle)
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .foregroundStyle(run.isLive ? Color.ink.opacity(0.86) : Color.inkSoft)
                        .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                    PenMark(.next, side: 13, weight: 2.5)
                        .foregroundStyle(Color.inkSoft.opacity(0.75))
                        .rotationEffect(.degrees(isSheetOpen ? 90 : 0))
                        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: isSheetOpen)
                }
                if run.isLive, let subtitle = run.latestSubtitle {
                    Text(verbatim: subtitle)
                        .font(.system(.caption, design: .rounded, weight: .semibold))
                        .foregroundStyle(Color.inkSoft.opacity(0.8))
                        .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                        .id(subtitle)
                        .padding(.leading, 14)
                        .transition(isCalm ? .opacity : .asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 6)),
                            removal: .opacity.combined(with: .offset(y: -4))
                        ))
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("aere.relay.capsule.\(run.id)")
        .accessibilityLabel(run.spokenSummary)
        .accessibilityValue(isSheetOpen ? "Expanded" : "Collapsed")
        .accessibilityHint("Opens grouped thread handoffs")
        .accessibilityAddTraits(.isButton)
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: run.isLive)
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: run.latest?.id)
        .onAppear { syncPulse() }
        .onChange(of: run.isLive) { _, _ in syncPulse() }
        .onChange(of: isCalm) { _, _ in syncPulse() }
        .sheet(isPresented: $isSheetOpen) {
            RelayDrawerSheet(
                run: run,
                steps: steps,
                stepsByEntry: stepsByEntry,
                selectedTab: $selectedTab,
                link: link,
                project: project,
                media: media,
                onOpenThread: openThread(_:),
                onClose: { isSheetOpen = false }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func syncPulse() {
        guard run.isLive, !isCalm else {
            pulse = false
            return
        }
        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
    }

    private func openThread(_ id: UUID) {
        isSheetOpen = false
        let owner = link.projects.first { $0.chats.contains { $0.id == id } }
        if let owner, owner.coordinator?.id == id {
            app.path.append(.project(mac: link.id, owner.id))
        } else {
            app.openThread(id, of: owner?.id ?? project, on: link.id)
        }
    }
}

// MARK: - Grouped Thread Drawer Sheet

private struct RelayDrawerSheet: View {
    let run: CoordinatorRelay.Run
    let steps: [RemoteEntry]
    let stepsByEntry: [Int: [RemoteEntry]]
    @Binding var selectedTab: CoordinatorRelay.Tab
    let link: PhoneLink
    let project: UUID
    let media: ChatMedia
    let onOpenThread: (UUID) -> Void
    let onClose: () -> Void

    @State private var expandedGroups: Set<String> = []
    @State private var expandedHandoffs: Set<Int> = []
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(verbatim: run.drawerTitle)
                    .font(.system(.title3, design: .serif, weight: .bold).italic())
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(action: onClose) {
                    PenMark(.close, side: 13, weight: 2.4)
                        .foregroundStyle(Color.ink)
                        .frame(width: 32, height: 32)
                        .background(Color.paper, in: .circle)
                        .overlay { Circle().strokeBorder(Color.ink, lineWidth: 1.6) }
                }
                .buttonStyle(.press)
                .accessibilityIdentifier("aere.relay.drawer.close")
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider().overlay(Color.line.opacity(0.7))

            HStack(spacing: 2) {
                tabButton(.byThread, title: "By thread (\(run.threadCount))")
                tabButton(.timeline, title: "Timeline (\(run.handoffCount))")
            }
            .padding(3)
            .background(Color.ink.opacity(scheme == .dark ? 0.1 : 0.05), in: .rect(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.line, lineWidth: 1.2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            ScrollView {
                // Assign ONE owner handoff per entryID across the entire run so sibling handoffs
                // never render duplicate StepsView blocks in either `By thread` or `Timeline`.
                let globalStepOwnerByEntry: [Int: Int] = Dictionary(
                    run.handoffs.map { ($0.entryID, $0.id) },
                    uniquingKeysWith: { first, _ in first }
                )
                LazyVStack(alignment: .leading, spacing: 4) {
                    if selectedTab == .byThread {
                        ForEach(run.groups) { group in
                            groupRow(group, globalStepOwnerByEntry: globalStepOwnerByEntry)
                        }
                    } else {
                        ForEach(run.timeline) { handoff in
                            timelineRow(handoff, ownsEntrySteps: globalStepOwnerByEntry[handoff.entryID] == handoff.id)
                        }
                    }
                    if !steps.isEmpty, expandedGroups.isEmpty, expandedHandoffs.isEmpty {
                        StepsView(steps: steps, media: media)
                            .padding(.top, 8)
                            .padding(.horizontal, 6)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 24)
            }
        }
        .background(Color.card)
        .accessibilityIdentifier("aere.relay.drawer")
    }

    private func tabButton(_ tab: CoordinatorRelay.Tab, title: String) -> some View {
        let active = selectedTab == tab
        return Button {
            withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { selectedTab = tab }
        } label: {
            Text(verbatim: title)
                .font(.system(.caption, design: .rounded, weight: .heavy))
                .foregroundStyle(active ? Color.card : Color.inkSoft)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? Color.ink : Color.clear, in: .rect(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.press)
        .accessibilityIdentifier(tab == .byThread ? "aere.relay.drawer.tab.grouped" : "aere.relay.drawer.tab.timeline")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder private func groupRow(_ group: CoordinatorRelay.ThreadGroup, globalStepOwnerByEntry: [Int: Int]) -> some View {
        let openable = group.threadID.flatMap(reachableThread)
        let isOpen = expandedGroups.contains(group.id)
        let safeID = group.id.replacingOccurrences(of: ":", with: ".").replacingOccurrences(of: "|", with: ".")
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    withAnimation(Feel.quiet.moving(isCalm) ?? .fade) {
                        expandedGroups.formSymmetricDifference([group.id])
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        threadPill(name: group.fullName, status: group.status)
                        Text(verbatim: group.previewText)
                            .font(.system(.caption, design: .rounded, weight: .semibold))
                            .foregroundStyle(Color.inkSoft)
                            .lineLimit(isOpen ? nil : 2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.pressRow)
                .accessibilityIdentifier("aere.relay.drawer.group.\(safeID).toggle")
                .accessibilityLabel(group.spokenSummary)
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityHint(isOpen ? "Hides handoff details" : "Shows full handoff details")

                VStack(alignment: .trailing, spacing: 6) {
                    Text(verbatim: group.countBadge)
                        .font(.system(.caption2, design: .monospaced, weight: .semibold))
                        .foregroundStyle(Color.inkSoft)
                    if let openable {
                        Button {
                            onOpenThread(openable)
                        } label: {
                            HStack(spacing: 3) {
                                Text("Open")
                                    .font(.caption2.weight(.bold))
                                PenMark(.next, side: 10, weight: 2.4)
                            }
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.paper, in: .capsule)
                            .overlay { Capsule().strokeBorder(Color.line, lineWidth: 1.2) }
                        }
                        .buttonStyle(.press)
                        .accessibilityIdentifier("aere.relay.drawer.group.\(safeID).open")
                        .accessibilityLabel("Open \(group.fullName)")
                    }
                }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(group.handoffs) { handoff in
                        handoffDetailCard(handoff, showsEntrySteps: globalStepOwnerByEntry[handoff.entryID] == handoff.id)
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.line).frame(width: 1.5)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func timelineRow(_ handoff: CoordinatorRelay.Handoff, ownsEntrySteps: Bool) -> some View {
        let openable = handoff.threadID.flatMap(reachableThread)
        let isOpen = expandedHandoffs.contains(handoff.id)
        let entrySteps = ownsEntrySteps ? (stepsByEntry[handoff.entryID] ?? []) : []
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    withAnimation(Feel.quiet.moving(isCalm) ?? .fade) {
                        expandedHandoffs.formSymmetricDifference([handoff.id])
                    }
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text(verbatim: handoff.direction.glyph)
                            .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                            .foregroundStyle(handoff.direction == .outgoing ? Color.stampBlue : Color.inkSoft)
                            .frame(width: 18, alignment: .center)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            timelineText(handoff)
                                .lineLimit(isOpen ? nil : 2)
                                .multilineTextAlignment(.leading)
                            if !handoff.detail.isEmpty, !isOpen {
                                Text(verbatim: handoff.detail)
                                    .font(.caption2)
                                    .foregroundStyle(Color.inkSoft)
                                    .lineLimit(1)
                            }
                            if !handoff.meta.isEmpty {
                                Text(verbatim: handoff.meta)
                                    .font(.caption2)
                                    .foregroundStyle(Color.inkSoft)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.pressRow)
                .accessibilityIdentifier("aere.relay.drawer.timeline.\(handoff.id).toggle")
                .accessibilityLabel(handoff.spokenSummary)
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityHint(isOpen ? "Hides full message" : "Shows full message and steps")

                if let openable {
                    Button {
                        onOpenThread(openable)
                    } label: {
                        HStack(spacing: 3) {
                            Text("Open")
                                .font(.caption2.weight(.bold))
                            PenMark(.next, side: 10, weight: 2.4)
                        }
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.paper, in: .capsule)
                        .overlay { Capsule().strokeBorder(Color.line, lineWidth: 1.2) }
                    }
                    .buttonStyle(.press)
                    .accessibilityIdentifier("aere.relay.drawer.timeline.\(handoff.id).open")
                    .accessibilityLabel("Open \(handoff.fullName)")
                }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    if !handoff.detail.isEmpty {
                        Text(verbatim: handoff.detail)
                            .font(.subheadline)
                            .foregroundStyle(Color.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !entrySteps.isEmpty {
                        StepsView(steps: entrySteps, media: media)
                    } else if ownsEntrySteps {
                        ForEach(Array(handoff.foldedReplies.enumerated()), id: \.offset) { _, reply in
                            Text(verbatim: reply)
                                .font(.footnote)
                                .foregroundStyle(Color.inkSoft)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 26)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func handoffDetailCard(_ handoff: CoordinatorRelay.Handoff, showsEntrySteps: Bool) -> some View {
        let entrySteps = showsEntrySteps ? (stepsByEntry[handoff.entryID] ?? []) : []
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(handoff.direction.glyph) \(handoff.lineText)")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.ink)
            if !handoff.detail.isEmpty {
                Text(verbatim: handoff.detail)
                    .font(.footnote)
                    .foregroundStyle(Color.inkSoft)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !entrySteps.isEmpty {
                StepsView(steps: entrySteps, media: media)
            } else if showsEntrySteps {
                ForEach(Array(handoff.foldedReplies.enumerated()), id: \.offset) { _, reply in
                    Text(verbatim: reply)
                        .font(.footnote)
                        .foregroundStyle(Color.inkSoft)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func timelineText(_ handoff: CoordinatorRelay.Handoff) -> Text {
        let base = Text(verbatim: handoff.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
        if handoff.verb.isEmpty { return base }
        return Text(verbatim: "\(handoff.verb) ").font(.subheadline).foregroundStyle(Color.inkSoft) + base
    }

    private func threadPill(name: String, status: CoordinatorRelay.ThreadStatus) -> some View {
        let isDone = status == .done
        return HStack(spacing: 5) {
            statusIcon(status)
            Text(verbatim: name)
                .font(.system(.caption, design: .rounded, weight: .heavy))
                .foregroundStyle(isDone ? Color.ink.opacity(0.85) : Color.ink)
                .lineLimit(1)
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .background(Color.card, in: .rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isDone ? Color.line : Color.ink, lineWidth: isDone ? 1.2 : 1.4)
        }
    }

    @ViewBuilder private func statusIcon(_ status: CoordinatorRelay.ThreadStatus) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
                .tint(Color.stampBlue)
                .frame(width: 13, height: 13)
        case .needsYou:
            Circle().fill(Color(.warn)).frame(width: 9, height: 9)
        case .failed, .stuck:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.signal)
        case .done:
            Image(systemName: "checkmark.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.good)
        }
    }

    private func reachableThread(_ id: UUID) -> UUID? {
        link.projects.contains { $0.chats.contains { $0.id == id } } ? id : nil
    }
}
