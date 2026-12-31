//
//  RelayCapsuleView.swift
//  Aere Agents
//
//  (a19 Option A) Ink Relay Capsule + Grouped Thread Drawer sheet for Standard iPhone and iPhone Duo.
//  Consecutive coordinator↔thread handoffs collapse into one calm capsule:
//  - Live: blue-tinted opposing-arrow glyph with gentle motion, thread/handoff counts, status dots on wider
//    layouts (Duo Opened / Landscape), and latest live handoff subtitle.
//  - Settled: quiet subtle card surface without shadow showing total handoffs and threads.
//  - Tap: opens the Grouped Thread Drawer sheet with `By thread` and `Timeline` views; tapping any row
//    jumps straight to that thread.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct RelayCapsuleView: View {
    let run: CoordinatorRelay.Run
    let steps: [RemoteEntry]
    let link: PhoneLink
    let project: UUID
    let media: ChatMedia

    @State private var isSheetOpen = false
    @State private var selectedTab: CoordinatorRelay.Tab = .byThread
    @State private var pulse = false
    @State private var bump = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize
    private let app = AppModel.shared

    private var showDots: Bool {
        horizontalSizeClass == .regular && !textSize.isAccessibilitySize && !run.statusDots.isEmpty
    }

    private var borderColor: Color {
        if run.isLive || isSheetOpen { return .ink }
        return .line
    }

    private var borderWidth: CGFloat {
        run.isLive || isSheetOpen ? 1.7 : 1.3
    }

    private var shadowColor: Color {
        scheme == .dark ? Color.white.opacity(0.22) : Color.ink.opacity(0.88)
    }

    var body: some View {
        Button {
            isSheetOpen = true
        } label: {
            HStack(alignment: textSize.isAccessibilitySize ? .top : .center, spacing: 10) {
                relayGlyph
                VStack(alignment: .leading, spacing: 2) {
                    headerLine
                    if run.isLive, let subtitle = run.latestSubtitle {
                        Text(verbatim: subtitle)
                            .font(.system(.caption, design: .rounded, weight: .semibold))
                            .foregroundStyle(Color.inkSoft)
                            .lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                            .id(subtitle)
                            .transition(isCalm ? .opacity : .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 6)),
                                removal: .opacity.combined(with: .offset(y: -4))
                            ))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                PenMark(run.isLive || isSheetOpen ? .down : .next, side: 13, weight: 2.4)
                    .foregroundStyle(Color.inkSoft)
                    .rotationEffect(.degrees(isSheetOpen && run.isLive ? 180 : 0))
                    .animation(Feel.quiet.moving(isCalm) ?? .fade, value: isSheetOpen)
            }
            .padding(.leading, 11)
            .padding(.trailing, 13)
            .padding(.vertical, run.isLive ? 9 : 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(run.isLive || isSheetOpen ? Color.card : Color.card.opacity(scheme == .dark ? 0.85 : 0.94),
                        in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            }
            .background {
                if run.isLive {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(shadowColor)
                        .offset(x: 3, y: 3)
                }
            }
            .scaleEffect(bump && !isCalm ? 1.012 : 1)
            .contentShape(.rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.press)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("aere.relay.capsule.\(run.id)")
        .accessibilityLabel(run.spokenSummary)
        .accessibilityValue(isSheetOpen ? "Expanded" : "Collapsed")
        .accessibilityHint("Opens grouped thread handoffs")
        .accessibilityAddTraits(.isButton)
        .onChange(of: run.handoffCount) { _, _ in
            guard !isCalm else { return }
            withAnimation(.spring(duration: 0.28, bounce: 0.35)) { bump = true }
            Task {
                try? await Task.sleep(for: .milliseconds(220))
                withAnimation(Feel.quiet.animation) { bump = false }
            }
        }
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: run.isLive)
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: run.latest?.id)
        .sheet(isPresented: $isSheetOpen) {
            RelayDrawerSheet(
                run: run,
                steps: steps,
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

    private var headerLine: some View {
        HStack(spacing: 5) {
            Text(verbatim: run.headline)
                .font(.system(.subheadline, design: .rounded, weight: run.isLive ? .heavy : .bold))
                .foregroundStyle(run.isLive ? Color.ink : Color.ink.opacity(0.84))
                .lineLimit(1)
            Text(verbatim: "\u{00B7}")
                .foregroundStyle(Color.inkSoft.opacity(0.6))
                .fixedSize()
            Text(verbatim: run.countLabel)
                .font(.system(.subheadline, design: .rounded, weight: run.isLive ? .heavy : .semibold))
                .monospacedDigit()
                .foregroundStyle(run.isLive ? Color.ink : Color.inkSoft)
                .contentTransition(.numericText())
                .lineLimit(1)
                .fixedSize()
            if showDots {
                HStack(spacing: 3) {
                    ForEach(Array(run.statusDots.enumerated()), id: \.offset) { _, status in
                        Circle()
                            .fill(dotColor(for: status))
                            .frame(width: 6, height: 6)
                            .opacity(status == .running && !isCalm && pulse ? 0.42 : (status == .done ? 0.8 : 1))
                            .scaleEffect(status == .running && !isCalm && pulse ? 0.84 : 1)
                    }
                }
                .padding(.leading, 2)
                .fixedSize()
            }
        }
    }

    private var relayGlyph: some View {
        let tint: Color = run.isLive ? .stampBlue : .ink
        let bg: Color = run.isLive ? Color.stampBlue.opacity(scheme == .dark ? 0.24 : 0.12) : Color.ink.opacity(scheme == .dark ? 0.08 : 0.05)
        let stroke: Color = run.isLive ? Color.stampBlue.opacity(0.55) : .line
        return ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(bg)
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(stroke, lineWidth: 1.3)
            RelayOpposingArrows(isLive: run.isLive && !isCalm, phase: pulse)
                .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .frame(width: 15, height: 15)
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
        .onAppear { syncPulse() }
        .onChange(of: run.isLive) { _, _ in syncPulse() }
        .onChange(of: isCalm) { _, _ in syncPulse() }
    }

    private func syncPulse() {
        guard run.isLive, !isCalm else {
            pulse = false
            return
        }
        withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
            pulse = true
        }
    }

    private func dotColor(for status: CoordinatorRelay.ThreadStatus) -> Color {
        switch status {
        case .running: .stampBlue
        case .needsYou: Color(.warn)
        case .failed, .stuck: .signal
        case .done: .good
        }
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

/// Opposing arrows matching `a19` `relaySVG`, gently sliding in opposite directions while live.
nonisolated private struct RelayOpposingArrows: Shape {
    let isLive: Bool
    let phase: Bool

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 18.0
        let sy = rect.height / 18.0
        let shift: CGFloat = isLive ? (phase ? 1.8 * sx : -1.0 * sx) : 0
        return Path { p in
            // Top outgoing arrow (→)
            p.move(to: CGPoint(x: 2.5 * sx + shift, y: 6 * sy))
            p.addLine(to: CGPoint(x: 12.5 * sx + shift, y: 6 * sy))
            p.move(to: CGPoint(x: 9.5 * sx + shift, y: 3.2 * sy))
            p.addLine(to: CGPoint(x: 12.6 * sx + shift, y: 6 * sy))
            p.addLine(to: CGPoint(x: 9.5 * sx + shift, y: 8.8 * sy))
            // Bottom incoming arrow (←)
            p.move(to: CGPoint(x: 15.5 * sx - shift, y: 12 * sy))
            p.addLine(to: CGPoint(x: 5.5 * sx - shift, y: 12 * sy))
            p.move(to: CGPoint(x: 8.5 * sx - shift, y: 9.2 * sy))
            p.addLine(to: CGPoint(x: 5.4 * sx - shift, y: 12 * sy))
            p.addLine(to: CGPoint(x: 8.5 * sx - shift, y: 14.8 * sy))
        }
    }
}

// MARK: - Grouped Thread Drawer Sheet

private struct RelayDrawerSheet: View {
    let run: CoordinatorRelay.Run
    let steps: [RemoteEntry]
    @Binding var selectedTab: CoordinatorRelay.Tab
    let link: PhoneLink
    let project: UUID
    let media: ChatMedia
    let onOpenThread: (UUID) -> Void
    let onClose: () -> Void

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
                LazyVStack(alignment: .leading, spacing: 4) {
                    if selectedTab == .byThread {
                        ForEach(run.groups) { group in
                            groupRow(group)
                        }
                    } else {
                        ForEach(run.timeline) { handoff in
                            timelineRow(handoff)
                        }
                    }
                    if !steps.isEmpty {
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

    @ViewBuilder private func groupRow(_ group: CoordinatorRelay.ThreadGroup) -> some View {
        let openable = group.threadID.flatMap(reachableThread)
        let content = HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                threadPill(name: group.fullName, status: group.status)
                Text(verbatim: group.previewText)
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(Color.inkSoft)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5) {
                Text(verbatim: group.countBadge)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .foregroundStyle(Color.inkSoft)
                if openable != nil {
                    PenMark(.next, side: 12, weight: 2.4)
                        .foregroundStyle(Color.inkSoft.opacity(0.75))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect(cornerRadius: 10, style: .continuous))

        if let openable {
            Button { onOpenThread(openable) } label: { content }
                .buttonStyle(.pressRow)
                .accessibilityHint("Opens thread")
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func timelineRow(_ handoff: CoordinatorRelay.Handoff) -> some View {
        let openable = handoff.threadID.flatMap(reachableThread)
        let content = HStack(alignment: .center, spacing: 8) {
            Text(verbatim: handoff.direction.glyph)
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .foregroundStyle(handoff.direction == .outgoing ? Color.stampBlue : Color.inkSoft)
                .frame(width: 18, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                timelineText(handoff)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !handoff.detail.isEmpty {
                    Text(verbatim: handoff.detail)
                        .font(.caption2)
                        .foregroundStyle(Color.inkSoft)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !handoff.meta.isEmpty {
                Text(verbatim: handoff.meta)
                    .font(.caption2)
                    .foregroundStyle(Color.inkSoft)
                    .lineLimit(1)
                    .fixedSize()
            }
            if openable != nil {
                PenMark(.next, side: 11, weight: 2.4)
                    .foregroundStyle(Color.inkSoft.opacity(0.7))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .contentShape(.rect(cornerRadius: 8, style: .continuous))

        if let openable {
            Button { onOpenThread(openable) } label: { content }
                .buttonStyle(.pressRow)
                .accessibilityHint("Opens thread")
        } else {
            content.accessibilityElement(children: .combine)
        }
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
