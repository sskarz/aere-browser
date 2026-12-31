//
//  ThreadTasksViews.swift
//  Aere Agents
//
//  Approved `a10` v3 thread header chrome for iPhone and Duo:
//  - Live Tasks Progress Pill (`◐ Current task title… 2/4` while working, `✓ 4/4` when complete; hidden when empty)
//  - Expandable Tasks Checklist Sheet with vertical timeline connector, checked strikethrough, active highlight
//  - Focused `•••` Overflow Menu: title header, Tasks, Pin/Unpin, Copy ID, Rename thread, Resolve/Reopen thread
//    (no "Add a reminder" and no "Share link").
//

import AereAgentKit
import AerePhoneKit
import SwiftUI
import UIKit

/// Resolves the live task checklist for a chat (prefers `state.tasks`, falls back to legacy `state.steps` from older hosts).
func resolvedTasks(for state: RemoteChatState?) -> [AgentTaskItem] {
    if let tasks = state?.tasks { return tasks }
    if let steps = state?.steps { return AgentTaskItem.fromRemoteSteps(steps) }
    return []
}

/// Top pinned progress pill (`◐ Current task title… 2/4` or `✓ 4/4`). Hidden when `tasks.isEmpty`.
struct ThreadTasksPill: View {
    let tasks: [AgentTaskItem]
    let isExpanded: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var spin = false

    var body: some View {
        let progress = AgentTaskItem.progress(in: tasks)
        let label = progress.isComplete ? "All tasks done" : (progress.current?.title ?? "Tasks")
        Button(action: action) {
            HStack(spacing: 8) {
                pillIcon(progress: progress)
                    .frame(width: 17, height: 17)
                Text(verbatim: label)
                    .font(.system(.subheadline, design: .rounded, weight: .heavy))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                Text(verbatim: progress.countText)
                    .font(.system(.caption, design: .rounded, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(progress.isComplete ? Color.good : .inkSoft)
                    .fixedSize()
                    .contentTransition(.numericText())
            }
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .frame(height: 36)
            .background(isExpanded ? Color.line.opacity(0.45) : Color.card, in: .capsule)
            .overlay { Capsule().strokeBorder(Color.ink, lineWidth: 1.9) }
            .background {
                Capsule()
                    .fill(scheme == .dark ? Color.white.opacity(0.22) : Color.ink)
                    .offset(x: 2.5, y: 2.5)
            }
        }
        .buttonStyle(.press)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityIdentifier("aere.thread.tasks.pill")
        .accessibilityLabel("Tasks")
        .accessibilityValue("\(label), \(progress.menuSubtitle)")
        .accessibilityHint("Shows task checklist")
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
    }

    @ViewBuilder private func pillIcon(progress: AgentTaskItem.Progress) -> some View {
        if progress.isComplete {
            ZStack {
                Circle().fill(Color.good.opacity(0.18))
                Circle().strokeBorder(Color.good, lineWidth: 1.9)
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.good)
            }
        } else {
            ZStack {
                Circle().strokeBorder(Color.ink.opacity(0.22), lineWidth: 2.1)
                Circle()
                    .trim(from: 0, to: max(0.18, progress.fraction))
                    .stroke(Color.ink, style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 270 : -90))
            }
            .onAppear {
                guard !isCalm else { return }
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                    spin = true
                }
            }
        }
    }
}

/// Focused `•••` thread overflow menu (`a10` v3 + `a17` v2 Option A machine tools):
/// title header, Tasks, Pin, Copy ID, Rename thread, Resolve/Reopen, plus Mac Terminal/Screen below a divider.
struct ThreadOverflowMenuButton: View {
    let title: String
    let threadLabel: String?
    let isPinned: Bool
    let isResolved: Bool
    let tasks: [AgentTaskItem]
    let canEdit: Bool
    let canPin: Bool
    let machineName: String
    let isOnline: Bool
    let hasTerminal: Bool
    let hasScreen: Bool
    let onOpenTasks: () -> Void
    let onTogglePin: () -> Void
    let onCopyID: () -> Void
    let onRename: () -> Void
    let onToggleResolve: () -> Void
    let onOpenTerminal: () -> Void
    let onOpenScreen: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let progress = AgentTaskItem.progress(in: tasks)
        let sections = PhoneToolsMenuItems.threadSections(
            title: title,
            hasTasks: !tasks.isEmpty,
            canPin: canPin,
            isPinned: isPinned,
            hasThreadLabel: threadLabel?.isEmpty == false,
            canEdit: canEdit,
            isResolved: isResolved,
            machineName: machineName,
            hasTerminal: hasTerminal,
            hasScreen: hasScreen,
            isOnline: isOnline
        )
        let hasMachineTools = sections.flatMap(\.actions).contains { $0 == .terminal || $0 == .screen }
        if !sections.isEmpty {
            Menu {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    if let header = section.header {
                        Section(header) {
                            ForEach(section.actions) { action in
                                menuButton(for: action, progress: progress)
                            }
                        }
                    } else {
                        Section {
                            ForEach(section.actions) { action in
                                menuButton(for: action, progress: progress)
                            }
                        }
                    }
                }
            } label: {
                PenMark(.more, side: 20, weight: 2.6)
                    .foregroundStyle(Color.ink)
                    .frame(width: 36, height: 36)
                    .background(Color.card, in: .circle)
                    .overlay { Circle().strokeBorder(Color.ink, lineWidth: 1.9) }
                    .background {
                        Circle()
                            .fill(scheme == .dark ? Color.white.opacity(0.2) : Color.ink)
                            .offset(x: 2, y: 2)
                    }
            }
            .buttonStyle(.press)
            .accessibilityIdentifier("aere.thread.menu")
            .accessibilityLabel("Thread menu")
            .accessibilityHint(hasMachineTools ? "Shows thread actions and Mac tools" : "Shows tasks, pin, copy ID, rename, and resolve")
        }
    }

    @ViewBuilder private func menuButton(for action: PhoneThreadMenuAction, progress: AgentTaskItem.Progress) -> some View {
        switch action {
        case .tasks:
            Button(action: onOpenTasks) {
                Label {
                    Text(verbatim: action.title)
                    Text(verbatim: progress.menuSubtitle)
                } icon: {
                    Image(systemName: action.systemImage)
                }
            }
            .accessibilityIdentifier(action.accessibilityIdentifier)
        case .pin:
            Button(action: onTogglePin) {
                Label(action.title, systemImage: action.systemImage)
            }
            .accessibilityIdentifier(action.accessibilityIdentifier)
        case .copyID:
            Button(action: onCopyID) {
                Label(action.title, systemImage: action.systemImage)
            }
            .accessibilityIdentifier(action.accessibilityIdentifier)
        case .rename:
            Button(action: onRename) {
                Label(action.title, systemImage: action.systemImage)
            }
            .accessibilityIdentifier(action.accessibilityIdentifier)
        case .resolve:
            Button(action: onToggleResolve) {
                Label(action.title, systemImage: action.systemImage)
            }
            .accessibilityIdentifier(action.accessibilityIdentifier)
        case .terminal:
            Button(action: onOpenTerminal) {
                Label(action.title, systemImage: action.systemImage)
            }
            .accessibilityIdentifier(action.accessibilityIdentifier)
        case .screen:
            Button(action: onOpenScreen) {
                Label(action.title, systemImage: action.systemImage)
            }
            .accessibilityIdentifier(action.accessibilityIdentifier)
        }
    }
}

/// Slide-up Tasks checklist sheet with vertical timeline connector, checked strikethrough, active highlight, and upcoming items.
struct ThreadTasksSheet: View {
    let tasks: [AgentTaskItem]
    let threadTitle: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let progress = AgentTaskItem.progress(in: tasks)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tasks")
                        .font(.system(.title3, design: .serif, weight: .bold).italic())
                        .foregroundStyle(Color.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: threadTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.inkSoft)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(verbatim: progress.menuSubtitle)
                    .font(.system(.caption, design: .rounded, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(progress.isComplete ? Color.good : .inkSoft)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background((progress.isComplete ? Color.good : Color.ink).opacity(0.09), in: .capsule)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 16)

            Divider().overlay(Color.line)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                        ThreadTaskTimelineRow(task: task, index: index, isLast: index == tasks.count - 1)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
        }
        .background(Color.card.ignoresSafeArea())
        .accessibilityIdentifier("aere.thread.tasks.sheet")
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(26)
        .closesByEscape { dismiss() }
    }
}

private struct ThreadTaskTimelineRow: View {
    let task: AgentTaskItem
    let index: Int
    let isLast: Bool
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var pulse = false

    private var statusWord: String {
        switch task.status {
        case .completed: "Done"
        case .inProgress: "In progress"
        case .pending: "To do"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                node
                    .frame(width: 22, height: 22)
                if !isLast {
                    Rectangle()
                        .fill(task.status == .completed ? Color(.stampBlue).opacity(0.45) : Color.line)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, 2)
                }
            }
            .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: task.title)
                        .font(.system(.subheadline, design: .rounded, weight: task.status == .inProgress ? .heavy : (task.status == .completed ? .semibold : .semibold)))
                        .strikethrough(task.status == .completed, color: Color.inkSoft.opacity(0.75))
                        .foregroundStyle(task.status == .inProgress ? Color.ink : .inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                    if task.status == .inProgress {
                        Text("Now")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(Color.signal)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.signal.opacity(0.14), in: .capsule)
                            .fixedSize()
                    }
                }
                if let detail = task.detail, !detail.isEmpty, task.status == .inProgress {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(Color.inkSoft)
                        .lineLimit(2)
                }
            }
            .padding(.top, 1)
            .padding(.bottom, isLast ? 4 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("aere.thread.tasks.row.\(index)")
        .accessibilityLabel(task.title)
        .accessibilityValue(statusWord)
    }

    @ViewBuilder private var node: some View {
        switch task.status {
        case .completed:
            ZStack {
                Circle().fill(Color(.stampBlue))
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.card)
            }
        case .inProgress:
            ZStack {
                Circle()
                    .fill(Color.signal.opacity(0.16))
                    .overlay { Circle().strokeBorder(Color.signal, lineWidth: 2) }
                Circle()
                    .fill(Color.signal)
                    .frame(width: 7, height: 7)
                    .scaleEffect(pulse ? 0.85 : 1.05)
            }
            .onAppear {
                guard !isCalm else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
        case .pending:
            Circle()
                .fill(Color.card)
                .overlay { Circle().strokeBorder(Color.inkSoft.opacity(0.45), lineWidth: 1.8) }
        }
    }
}

/// Thread top bar combining the live Tasks progress pill (when tasks exist), focused `•••` overflow menu,
/// and compact project/thread title strip (with pin + resolved badges and inline rename).
struct ThreadTopBar: View {
    let projectName: String?
    let title: String
    let mark: PageMark
    let threadLabel: String?
    let isPinned: Bool
    let isResolved: Bool
    let tasks: [AgentTaskItem]
    let canEdit: Bool
    let canPin: Bool
    let machineName: String
    let isOnline: Bool
    let hasTerminal: Bool
    let hasScreen: Bool
    let rename: ((String) -> Void)?
    let works: (link: PhoneLink, chat: UUID)
    @Binding var showTasksSheet: Bool
    let onTogglePin: () -> Void
    let onCopyID: () -> Void
    let onRename: () -> Void
    let onToggleResolve: () -> Void
    let onOpenTerminal: () -> Void
    let onOpenScreen: () -> Void
    let acts: () -> [HoldAct]

    @Environment(\.rowButtons) private var buttons
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var subtitleHeight: CGFloat = 0

    var body: some View {
        let hasTasks = !tasks.isEmpty
        let rowSpacing: CGFloat = hasTasks && !buttons.isFull ? 4 : 6
        VStack(spacing: rowSpacing) {
            HStack(spacing: 8) {
                if hasTasks {
                    ThreadTasksPill(tasks: tasks, isExpanded: showTasksSheet) {
                        showTasksSheet = true
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    HStack(spacing: 9) {
                        mark
                        if isPinned {
                            PenMark(.pin, side: 13, weight: 2.6)
                                .foregroundStyle(Color.signal)
                                .accessibilityLabel("Pinned")
                        }
                        Group {
                            if let rename {
                                NameField(name: title, done: rename)
                            } else {
                                Text(verbatim: title).lineLimit(1)
                            }
                        }
                        .font(.system(.callout, design: .rounded, weight: .heavy))
                    }
                    .padding(.leading, mark == .none ? 15 : 7)
                    .padding(.trailing, 15)
                    .frame(height: 40)
                    .onInk(corner: 16, shadow: 3)
                    .holds(acts)
                    .frame(maxWidth: .infinity, alignment: .center)
                }

                ThreadOverflowMenuButton(
                    title: title,
                    threadLabel: threadLabel,
                    isPinned: isPinned,
                    isResolved: isResolved,
                    tasks: tasks,
                    canEdit: canEdit,
                    canPin: canPin,
                    machineName: machineName,
                    isOnline: isOnline,
                    hasTerminal: hasTerminal,
                    hasScreen: hasScreen,
                    onOpenTasks: { showTasksSheet = true },
                    onTogglePin: onTogglePin,
                    onCopyID: onCopyID,
                    onRename: onRename,
                    onToggleResolve: onToggleResolve,
                    onOpenTerminal: onOpenTerminal,
                    onOpenScreen: onOpenScreen
                )
            }
            .padding(.leading, buttons.isFull ? 14 : max(14, buttons.leading))
            .padding(.trailing, buttons.isFull ? 14 : max(14, buttons.trailing))
            .modifier(AtTop(isOver: false, isBelow: buttons.isFull))

            if hasTasks {
                HStack(spacing: 6) {
                    if isPinned {
                        PenMark(.pin, side: 12, weight: 2.6)
                            .foregroundStyle(Color.signal)
                            .accessibilityLabel("Pinned")
                    }
                    if let rename {
                        NameField(name: title, done: rename)
                            .font(.system(.subheadline, design: .serif, weight: .bold).italic())
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.card, in: .rect(cornerRadius: 8))
                            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.ink, lineWidth: 1.5) }
                    } else {
                        Group {
                            if let projectName, !projectName.isEmpty {
                                Text("\(Text(verbatim: projectName).foregroundStyle(Color.inkSoft)) · \(Text(verbatim: title).foregroundStyle(Color.ink))")
                            } else {
                                Text(verbatim: title).foregroundStyle(Color.ink)
                            }
                        }
                        .font(.system(.footnote, design: .rounded, weight: .bold))
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if isResolved {
                        Text("Resolved")
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(Color.inkSoft)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.line.opacity(0.6), in: .capsule)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { subtitleHeight = $0 }
                .transition(.opacity)
            }
        }
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: hasTasks)
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: isPinned)
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: isResolved)
        .topBarScrim(
            isBelow: buttons.isFull,
            extraContentBelow: hasTasks ? rowSpacing + subtitleHeight : 0
        )
    }
}
