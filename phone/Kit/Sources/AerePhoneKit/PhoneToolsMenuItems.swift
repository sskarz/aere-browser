//
//  PhoneToolsMenuItems.swift
//  AerePhoneKit
//
//  Pure item builders for the unified `•••` tools menu (a17 v2 Option A) across
//  Project/Coordinator screens, plain chats, and Thread screens.
//  Usage is intentionally excluded and remains separate at the bottom-right usage ring.
//

import Foundation

public enum PhoneToolsMenuItem: Equatable, Sendable, Identifiable {
    public enum Group: Equatable, Sendable {
        case machine
        case project
    }

    case terminal
    case screen
    case projectSettings

    public var id: Self { self }

    public var group: Group {
        switch self {
        case .terminal, .screen: .machine
        case .projectSettings: .project
        }
    }

    public var title: String {
        switch self {
        case .terminal: "Terminal"
        case .screen: "Screen"
        case .projectSettings: "Project Settings"
        }
    }

    public var systemImage: String {
        switch self {
        case .terminal: "terminal"
        case .screen: "display"
        case .projectSettings: "gearshape"
        }
    }

    public var accessibilityIdentifier: String {
        switch self {
        case .terminal: "aere.tools.menu.terminal"
        case .screen: "aere.tools.menu.screen"
        case .projectSettings: "aere.tools.menu.projectSettings"
        }
    }
}

public enum PhoneThreadMenuAction: Equatable, Sendable, Identifiable {
    case tasks
    case pin(isPinned: Bool)
    case copyID
    case rename
    case resolve(isResolved: Bool)
    case terminal
    case screen

    public var id: String {
        switch self {
        case .tasks: "tasks"
        case .pin: "pin"
        case .copyID: "copyID"
        case .rename: "rename"
        case .resolve: "resolve"
        case .terminal: "terminal"
        case .screen: "screen"
        }
    }

    public var title: String {
        switch self {
        case .tasks: "Tasks"
        case .pin(let isPinned): isPinned ? "Unpin" : "Pin"
        case .copyID: "Copy ID"
        case .rename: "Rename thread"
        case .resolve(let isResolved): isResolved ? "Reopen thread" : "Resolve thread"
        case .terminal: "Terminal"
        case .screen: "Screen"
        }
    }

    public var systemImage: String {
        switch self {
        case .tasks: "checklist"
        case .pin(let isPinned): isPinned ? "pin.slash" : "pin"
        case .copyID: "doc.on.doc"
        case .rename: "pencil"
        case .resolve(let isResolved): isResolved ? "arrow.counterclockwise" : "checkmark.circle"
        case .terminal: "terminal"
        case .screen: "display"
        }
    }

    public var accessibilityIdentifier: String {
        switch self {
        case .tasks: "aere.thread.menu.tasks"
        case .pin: "aere.thread.menu.pin"
        case .copyID: "aere.thread.menu.copyID"
        case .rename: "aere.thread.menu.rename"
        case .resolve: "aere.thread.menu.resolve"
        case .terminal: "aere.thread.menu.terminal"
        case .screen: "aere.thread.menu.screen"
        }
    }
}

public struct PhoneThreadMenuSection: Equatable, Sendable {
    public let header: String?
    public let actions: [PhoneThreadMenuAction]

    public init(header: String? = nil, actions: [PhoneThreadMenuAction]) {
        self.header = header
        self.actions = actions
    }
}

public enum PhoneToolsMenuItems {
    /// Builds the unified `•••` tools menu for Project/Coordinator screens and plain chats.
    /// Never includes Usage (which stays separate at the bottom-right usage ring).
    public static func topBarItems(
        hasTerminal: Bool,
        hasScreen: Bool,
        isOnline: Bool,
        hasProjectSettings: Bool
    ) -> [PhoneToolsMenuItem] {
        var items: [PhoneToolsMenuItem] = []
        if hasTerminal { items.append(.terminal) }
        if isOnline && hasScreen { items.append(.screen) }
        if hasProjectSettings { items.append(.projectSettings) }
        return items
    }

    /// Builds the `•••` menu sections for a project's Thread screen:
    /// preserves every `a10` thread action in order, and appends `Terminal` / `Screen`
    /// in a separate machine section below a divider when available.
    /// Never includes Usage.
    public static func threadSections(
        title: String,
        hasTasks: Bool,
        canPin: Bool,
        isPinned: Bool,
        hasThreadLabel: Bool,
        canEdit: Bool,
        isResolved: Bool,
        machineName: String?,
        hasTerminal: Bool,
        hasScreen: Bool,
        isOnline: Bool
    ) -> [PhoneThreadMenuSection] {
        var sections: [PhoneThreadMenuSection] = []
        if hasTasks {
            sections.append(PhoneThreadMenuSection(header: title, actions: [.tasks]))
        }

        var primary: [PhoneThreadMenuAction] = []
        if canPin { primary.append(.pin(isPinned: isPinned)) }
        if hasThreadLabel { primary.append(.copyID) }
        if canEdit { primary.append(.rename) }
        if !primary.isEmpty {
            sections.append(PhoneThreadMenuSection(header: hasTasks ? nil : title, actions: primary))
        }
        if canEdit {
            sections.append(PhoneThreadMenuSection(actions: [.resolve(isResolved: isResolved)]))
        }

        var machineActions: [PhoneThreadMenuAction] = []
        if hasTerminal { machineActions.append(.terminal) }
        if isOnline && hasScreen { machineActions.append(.screen) }
        if !machineActions.isEmpty {
            let trimmed = machineName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let header = trimmed.isEmpty ? "This Mac" : trimmed
            sections.append(PhoneThreadMenuSection(header: header, actions: machineActions))
        }
        return sections
    }
}
