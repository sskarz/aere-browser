//
//  PhoneIntents.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) What Shortcuts, Siri and a Focus can ask of the browser: the Mac's own actions (`AereAppIntents`, `FocusFilter`), by the same names. None of them
//  sees or touches a private tab. (Apple's review refuses words like "iPhone" or "Mac" in what stands here for Siri.)
//

import AereBrowserKit
import AppIntents
import Foundation
import WebKit

nonisolated struct SpaceEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Space")
    static let defaultQuery = SpaceEntityQuery()

    let id: UUID
    let name: String
    let profile: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(profile)") }
}

nonisolated struct TabEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Tab")
    static let defaultQuery = TabEntityQuery()

    let id: UUID
    let title: String
    let address: String
    let space: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(space) \u{00B7} \(address)") }
}

nonisolated struct SpaceEntityQuery: EnumerableEntityQuery, EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [SpaceEntity] { await MainActor.run { SystemAsks.spaces.filter { identifiers.contains($0.id) } } }
    func suggestedEntities() async throws -> [SpaceEntity] { await MainActor.run { SystemAsks.spaces } }
    func allEntities() async throws -> [SpaceEntity] { await MainActor.run { SystemAsks.spaces } }
    func entities(matching string: String) async throws -> [SpaceEntity] { await MainActor.run { SystemAsks.spaces.filter { $0.name.localizedCaseInsensitiveContains(string) } } }
}

nonisolated struct TabEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [TabEntity] { await MainActor.run { SystemAsks.tabs { identifiers.contains($0.id) } } }
    func suggestedEntities() async throws -> [TabEntity] { await MainActor.run { SystemAsks.tabs { _ in true } } }
    func entities(matching string: String) async throws -> [TabEntity] { await MainActor.run { SystemAsks.tabs(matching: string) } }
}

nonisolated enum SystemAskProblem: Error, CustomLocalizedStringResourceConvertible {
    case notReady, noSpace, noAddress, noPage, noModel

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Open Aere Browser once first."
        case .noSpace: "That Space isn\u{2019}t there any more."
        case .noAddress: "Only web addresses can be opened."
        case .noPage: "There is no page to summarise."
        case .noModel: "Apple Intelligence is off."
        }
    }
}

/// The work, on the main thread.
@MainActor
enum SystemAsks {
    /// As many tabs as a list there can take.
    private static let most = 50, longestNote = 100_000
    private static var model: BrowserModel { .shared }

    static var spaces: [SpaceEntity] { model.sidebar.keptSpaces.map { SpaceEntity(id: $0.id, name: $0.name, profile: model.sidebar.profile($0.profile)?.name ?? "") } }

    /// Used last first.
    static func tabs(where isOne: (PhoneItem) -> Bool) -> [TabEntity] {
        let sidebar = model.sidebar
        return sidebar.items.filter { $0.kind == .tab && !sidebar.isPrivate($0) && $0.address != nil && isOne($0) }.sorted { $0.used > $1.used }.prefix(most).map { item in
            TabEntity(id: item.id, title: item.shownTitle, address: item.plainAddress?.absoluteString ?? "", space: item.space.flatMap(sidebar.space(_:))?.name ?? "Favorites")
        }
    }
    static func tabs(matching words: String) -> [TabEntity] {
        tabs { $0.shownTitle.localizedCaseInsensitiveContains(words) || $0.address?.absoluteString.localizedCaseInsensitiveContains(words) == true }
    }

    /// With nothing private on screen, and in that Space.
    private static func start(in space: UUID? = nil, _ work: @escaping (BrowserModel) -> Void) throws {
        let model = Self.model
        guard model.firstRun?.run == nil else { throw SystemAskProblem.notReady }
        if let space, !model.sidebar.keptSpaces.contains(where: { $0.id == space }) { throw SystemAskProblem.noSpace }
        model.clearFront {
            let space = space ?? model.sidebar.keptSpace.id
            if model.sidebar.current != space { model.go(to: space) }
            work(model)
        }
    }

    static func openSpace(_ id: UUID) throws { try start(in: id) { _ in } }

    static func open(_ url: URL, in space: UUID?) throws {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host()?.isEmpty == false else { throw SystemAskProblem.noAddress }
        try start(in: space) { $0.open(url) }
    }

    static func newTab(in space: UUID?) throws { try start(in: space) { $0.newTab() } }

    static func writeNote(_ text: String?) throws {
        let text = String((text ?? "").prefix(longestNote)).trimmingCharacters(in: .whitespacesAndNewlines)
        try start { model in
            guard !text.isEmpty else { return model.showNote(nil) }
            let id = UUID(), profile = model.sidebar.keptSpace.profile
            model.browser.changeShelf { $0.write(NoteDocument.fromPlainText(text).encoded(), to: id, profile: profile) }
            model.showNote(id)
        }
    }

    static func summarise() async throws {
        // (Never a private one, and not the page behind it either.)
        guard !model.sidebar.isPrivate, let page = model.page else { throw SystemAskProblem.noPage }
        // The app may have been started for this: the page is on its way.
        for _ in 0..<80 where page.url == nil || page.web.isLoading { try await Task.sleep(for: .milliseconds(100)) }
        guard page === model.page else { throw SystemAskProblem.noPage }
        guard PhoneAsker.isOffered else { throw SystemAskProblem.noModel }
        guard page.canBeAsked else { throw SystemAskProblem.noPage }
        try start { model in
            model.screen = .page
            model.page?.startAsking()
        }
    }
}

// MARK: - The actions
// (Not marked `nonisolated`, though they are: with it Swift 6 refuses `@Parameter`. Each asks for the phone to be unlocked: without that Siri would read
// titles aloud from a locked one.)

struct OpenSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Space"
    static let description = IntentDescription("Shows a Space in Aere Browser.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let supportedModes: IntentModes = .foreground(.immediate)
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$space)") }

    @Parameter(title: "Space") var space: SpaceEntity

    func perform() async throws -> some IntentResult {
        let id = space.id
        try await MainActor.run { try SystemAsks.openSpace(id) }
        return .result()
    }
}

struct OpenURLInSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Open URL in Space"
    static let description = IntentDescription("Opens a web address in a new tab, in a Space you choose.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let supportedModes: IntentModes = .foreground(.immediate)
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$url) in \(\.$space)") }

    @Parameter(title: "URL") var url: URL
    @Parameter(title: "Space") var space: SpaceEntity?

    func perform() async throws -> some IntentResult {
        let address = url, id = space?.id
        try await MainActor.run { try SystemAsks.open(address, in: id) }
        return .result()
    }
}

struct NewTabIntent: AppIntent {
    static let title: LocalizedStringResource = "New Tab"
    static let description = IntentDescription("Opens a new tab in Aere Browser.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let supportedModes: IntentModes = .foreground(.immediate)
    static var parameterSummary: some ParameterSummary { Summary("New tab in \(\.$space)") }

    @Parameter(title: "Space") var space: SpaceEntity?

    func perform() async throws -> some IntentResult {
        let id = space?.id
        try await MainActor.run { try SystemAsks.newTab(in: id) }
        return .result()
    }
}

struct SearchTabsIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Tabs"
    static let description = IntentDescription("Finds open tabs by title or address.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var parameterSummary: some ParameterSummary { Summary("Search tabs for \(\.$query)") }

    @Parameter(title: "Search") var query: String

    func perform() async throws -> some IntentResult & ReturnsValue<[TabEntity]> {
        let words = query
        return .result(value: await MainActor.run { SystemAsks.tabs(matching: words) })
    }
}

struct SummariseCurrentPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Summarise Current Page"
    static let description = IntentDescription("Tells what the page in Aere Browser says, on this device.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let supportedModes: IntentModes = .foreground(.immediate)

    func perform() async throws -> some IntentResult {
        try await SystemAsks.summarise()
        return .result()
    }
}

struct CreateNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Note"
    static let description = IntentDescription("Makes a new note in Aere Browser.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let supportedModes: IntentModes = .foreground(.immediate)
    static var parameterSummary: some ParameterSummary { Summary("Create note \(\.$text)") }

    @Parameter(title: "Text") var text: String?

    func perform() async throws -> some IntentResult {
        let words = text
        try await MainActor.run { try SystemAsks.writeNote(words) }
        return .result()
    }
}

nonisolated struct AereShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenSpaceIntent(), phrases: ["Open \(\.$space) in \(.applicationName)"], shortTitle: "Open Space", systemImageName: "square.grid.2x2")
        AppShortcut(intent: NewTabIntent(), phrases: ["New tab in \(.applicationName)"], shortTitle: "New Tab", systemImageName: "plus.square")
        AppShortcut(intent: CreateNoteIntent(), phrases: ["Create a note in \(.applicationName)"], shortTitle: "Create Note", systemImageName: "note.text")
        AppShortcut(intent: SearchTabsIntent(), phrases: ["Search tabs in \(.applicationName)"], shortTitle: "Search Tabs", systemImageName: "magnifyingglass")
        AppShortcut(intent: SummariseCurrentPageIntent(), phrases: ["Summarise the page in \(.applicationName)"], shortTitle: "Summarise Page", systemImageName: "text.append")
        AppShortcut(intent: OpenURLInSpaceIntent(), phrases: ["Open a link in \(.applicationName)"], shortTitle: "Open URL in Space", systemImageName: "link")
    }
}

// MARK: - A Focus

/// iOS runs it when a Focus with it begins, and once more with nothing in it when that ends. The app may not be on screen, or not running before.
struct AereFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Show a Space"
    static let description = IntentDescription("Shows a Space in Aere Browser while this Focus is on.")

    @Parameter(title: "Space") var space: SpaceEntity?

    var displayRepresentation: DisplayRepresentation {
        guard let space else { return DisplayRepresentation(title: "Aere Browser", subtitle: "No Space chosen") }
        return DisplayRepresentation(title: "\(space.name)")
    }

    func perform() async throws -> some IntentResult {
        let id = space?.id
        await MainActor.run { BrowserModel.shared.follow(focus: id) }
        return .result()
    }
}

extension BrowserModel {
    private static let focusKey = "browser.focus"

    func follow(focus space: UUID?) {
        guard !isDemo, firstRun?.run == nil else { return }
        let last = UserDefaults.standard.data(forKey: Self.focusKey).flatMap { try? JSONDecoder().decode(PhoneFocus.self, from: $0) }
        var new = sidebar
        let focus = new.follow(focus: space, after: last)
        UserDefaults.standard.set(focus.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.focusKey)
        guard new != sidebar else { return }
        // (The name that is being written belongs to the Space that goes.)
        if screen == .space { leaveSearch() }
        if new.current != sidebar.current { go(to: new.current) } else { browser.change { _ = $0.follow(focus: space, after: last) } }
        // (iOS may have started the app for nothing else, and stop it right after.)
        browser.saveAtOnce()
    }
}
