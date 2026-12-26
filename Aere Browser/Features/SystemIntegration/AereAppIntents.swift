//
//  AereAppIntents.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) App Intents: what Shortcuts, Siri and Spotlight can ask Aere Browser to do. Every
//  `perform()` hands over to `IntentActions` (main actor); none of them touches a private window.
//

import AppIntents
import Foundation

nonisolated struct OpenSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Space"
    static let description = IntentDescription("Switches the front Aere Browser window to a Space.")
    static let openAppWhenRun = true

    @Parameter(title: "Space") var space: SpaceEntity

    init() {}
    init(space: SpaceEntity) { self.space = space }

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$space)") }

    func perform() async throws -> some IntentResult {
        let id = space.id
        _ = try await MainActor.run { try IntentActions.openSpace(id) }
        return .result()
    }
}

nonisolated struct OpenURLInSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Open URL in Space"
    static let description = IntentDescription("Opens a web address in a new tab, in a Space you choose.")
    static let openAppWhenRun = true

    @Parameter(title: "URL") var url: URL
    @Parameter(title: "Space") var space: SpaceEntity?

    init() {}
    init(url: URL, space: SpaceEntity? = nil) {
        self.url = url
        self.space = space
    }

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$url) in \(\.$space)") }

    func perform() async throws -> some IntentResult {
        let address = url
        let spaceID = space?.id
        try await MainActor.run { _ = try IntentActions.openURL(address, in: spaceID) }
        return .result()
    }
}

nonisolated struct NewTabIntent: AppIntent {
    static let title: LocalizedStringResource = "New Tab"
    static let description = IntentDescription("Opens the new tab bar in Aere Browser.")
    static let openAppWhenRun = true

    @Parameter(title: "Space") var space: SpaceEntity?

    init() {}
    init(space: SpaceEntity?) { self.space = space }

    static var parameterSummary: some ParameterSummary { Summary("New tab in \(\.$space)") }

    func perform() async throws -> some IntentResult {
        let spaceID = space?.id
        try await MainActor.run { try IntentActions.newTab(in: spaceID) }
        return .result()
    }
}

nonisolated struct SearchTabsIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Tabs"
    static let description = IntentDescription("Finds open tabs by title or address.")
    /// (Siri would read titles aloud from a locked Mac.)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Search") var query: String

    init() {}
    init(query: String) { self.query = query }

    static var parameterSummary: some ParameterSummary { Summary("Search tabs for \(\.$query)") }

    func perform() async throws -> some IntentResult & ReturnsValue<[TabEntity]> {
        let text = query
        let found = await MainActor.run { EntityLookup.tabs(matching: text) }
        return .result(value: found)
    }
}

nonisolated struct SummariseCurrentPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Summarise Current Page"
    static let description = IntentDescription("Summarises the page in the front window, on this Mac. Needs on-device AI turned on in Settings.")
    static let openAppWhenRun = true

    init() {}

    func perform() async throws -> some IntentResult {
        try await MainActor.run { try IntentActions.summariseCurrentPage() }
        return .result()
    }
}

nonisolated struct CreateNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Note"
    static let description = IntentDescription("Makes a new note in Aere Browser.")
    static let openAppWhenRun = true

    @Parameter(title: "Text") var text: String?

    init() {}
    init(text: String?) { self.text = text }

    static var parameterSummary: some ParameterSummary { Summary("Create note \(\.$text)") }

    func perform() async throws -> some IntentResult {
        let body = text
        try await MainActor.run { _ = try IntentActions.createNote(text: body) }
        return .result()
    }
}

nonisolated struct AereShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenSpaceIntent(), phrases: ["Open \(\.$space) in \(.applicationName)"],
                    shortTitle: "Open Space", systemImageName: "square.grid.2x2")
        AppShortcut(intent: NewTabIntent(), phrases: ["New tab in \(.applicationName)"],
                    shortTitle: "New Tab", systemImageName: "plus.square")
        AppShortcut(intent: CreateNoteIntent(), phrases: ["Create a note in \(.applicationName)"],
                    shortTitle: "Create Note", systemImageName: "note.text")
        AppShortcut(intent: SearchTabsIntent(), phrases: ["Search tabs in \(.applicationName)"],
                    shortTitle: "Search Tabs", systemImageName: "magnifyingglass")
        AppShortcut(intent: SummariseCurrentPageIntent(), phrases: ["Summarise the page in \(.applicationName)"],
                    shortTitle: "Summarise Page", systemImageName: "text.append")
        AppShortcut(intent: OpenURLInSpaceIntent(), phrases: ["Open a link in \(.applicationName)"],
                    shortTitle: "Open URL in Space", systemImageName: "link")
    }
}
