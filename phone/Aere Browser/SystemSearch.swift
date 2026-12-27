//
//  SystemSearch.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) Pinned tabs, Favorites and notes in iOS's own search, once the person turns it on: names and addresses only (`PhoneFinding`). Turned off, all of it goes.
//

import AereBrowserKit
@preconcurrency import CoreSpotlight
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class SystemSearch {
    private static let key = "browser.isInSpotlight", mayHoldKey = "browser.mayBeInSpotlight"
    private(set) var isOn = UserDefaults.standard.bool(forKey: SystemSearch.key)
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Something may be there. Written down before the first word goes, since the app can be stopped before it knows what went.
    @ObservationIgnored private var mayHold = UserDefaults.standard.bool(forKey: SystemSearch.mayHoldKey) { didSet { UserDefaults.standard.set(mayHold, forKey: Self.mayHoldKey) } }
    /// Once after each start all of it is told: iOS may have lost it (a new phone from a backup has the list of what was told, not Spotlight's).
    @ObservationIgnored private var wasTold = false
    @ObservationIgnored private let index = CSSearchableIndex(name: "tabs")

    func turn(_ on: Bool, _ browser: PhoneBrowser) {
        isOn = on
        if on { mayHold = true }
        UserDefaults.standard.set(on, forKey: Self.key)
        follow(browser)
    }

    /// A moment after the last change, and only what is different.
    func follow(_ browser: PhoneBrowser) {
        guard isOn || mayHold else { return }
        let last = work
        last?.cancel()
        work = Task { [weak self] in
            await last?.value
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await self?.tell(browser)
        }
    }

    private func tell(_ browser: PhoneBrowser) async {
        // (A sidebar that can't be read yet has nothing in it.)
        guard !browser.store.isBroken else { return }
        guard isOn else {
            // (All of it, whatever the list of what was told says.)
            guard (try? await index.deleteAllSearchableItems()) != nil else { return }
            browser.told = [:]
            // (Turned on again meanwhile: that is told next.)
            wasTold = false
            if !isOn { mayHold = false }
            return
        }
        // (A note's title is read out of all of its text.)
        let sidebar = browser.sidebar, shelf = browser.shelf, old = browser.told
        let new = await Task.detached { PhoneFinding.all(of: sidebar, shelf) }.value
        var change = PhoneFinding.changes(from: old, to: new)
        if !wasTold { change.changed = new }
        guard !Task.isCancelled else { return }
        guard !change.gone.isEmpty || !change.changed.isEmpty else { return }
        do {
            if new.isEmpty { try await index.deleteAllSearchableItems() } else {
                if !change.gone.isEmpty { try await index.deleteSearchableItems(withIdentifiers: change.gone) }
                if !change.changed.isEmpty { try await index.indexSearchableItems(change.changed.map(Self.item)) }
            }
            browser.told = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            wasTold = true
        } catch {} // (It is told again with the next change.)
    }

    private static func item(_ finding: PhoneFinding) -> CSSearchableItem {
        let about = CSSearchableItemAttributeSet(contentType: finding.kind == .note ? .text : .url)
        about.title = finding.title
        about.contentDescription = finding.detail
        about.contentURL = finding.url
        let item = CSSearchableItem(uniqueIdentifier: finding.id, domainIdentifier: nil, attributeSet: about)
        item.expirationDate = .distantFuture
        return item
    }
}

extension BrowserModel {
    func tellSystemSearch() { if !isDemo { systemSearch.follow(browser) } }

    /// One was chosen there.
    func opensFound(_ activity: NSUserActivity) {
        guard firstRun?.run == nil, let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, let found = PhoneFinding.parse(id) else { return }
        // (Deleted a moment ago, iOS may still show it.)
        switch found.kind {
        case .note: if browser.shelf.notes.contains(where: { $0.id == found.item }) { showNote(found.item) }
        case .favorite, .pinned:
            guard sidebar[found.item] != nil else { return }
            clearFront { [self] in
                if sidebar.isPrivate { go(to: sidebar.keptSpace.id) }
                show(found.item)
            }
        }
    }

    /// In the Library. Nil: a new one.
    func showNote(_ id: UUID?) {
        clearFront { [self] in
            // (The Library shows those of the Space the person is in.)
            if let note = browser.shelf.notes.first(where: { $0.id == id }), note.profile != sidebar.keptSpace.profile, let space = sidebar.keptSpaces.first(where: { $0.profile == note.profile }) { go(to: space.id) }
            wantedNote = id ?? UUID()
            sheet = .library(.notes)
        }
    }
}
