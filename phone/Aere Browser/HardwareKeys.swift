//
//  HardwareKeys.swift
//  Aere Browser (iPhone)
//
//  (2026-12-29) A keyboard beside the phone. The keys are the Mac's (`PhoneKey`); Esc takes away what is in front, the arrows and Return go through the
//  tabs, and a page is moved with Space and the arrows without being touched first. docs/features/iphone-browser.md, "A keyboard".
//

import AereBrowserKit
import Foundation
import GameController
import Observation
import SwiftUI
import UIKit
import WebKit

/// Whether there is one. (Only for what is of no use without it: the keys themselves don't ask.)
@Observable
final class HardwareKeyboard {
    static let shared = HardwareKeyboard()
    private(set) var isThere = GCKeyboard.coalesced != nil

    private init() {
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isThere = GCKeyboard.coalesced != nil }
            }
        }
    }
}

/// Of two that may come.
private final class FirstAnswer { var isThere = false }

extension BrowserModel {
    /// The keys are for the browser, and not for a sheet, a box or the first run in front of it.
    var takesKeys: Bool { !hasBox && asked == nil && firstRun?.run == nil }
    /// Then only the way to other Spaces is open, as on the cover itself.
    private var isCovered: Bool { isPrivateLocked && showsPrivate }
    /// What lies over a pinned tab is no tab of its own yet.
    private var foldIDs: Set<UUID> { Set(folds.filter { !$0.value.isGrowing }.keys) }
    private var shownRow: UUID? { row(of: sidebar.space) }

    /// The row in the list that Return opens: the one on screen, until the arrows go to another one.
    func marked(in space: PhoneSpace) -> UUID? { space.id == sidebar.current && picked.map { sidebar[$0] != nil } == true ? picked : row(of: space) }

    func press(_ key: PhoneKey) {
        // (Also not under iOS's own sheets and menus.)
        guard takesKeys, !Self.isPresenting else { return }
        if isCovered {
            guard case .space(let number) = key, let space = space(number), !sidebar.isPrivate(space: space) else { return }
            return change(to: space)
        }
        switch key {
        case .newTab: newTab()
        case .newPrivateTab: newPrivateTab()
        case .closeTab:
            // What is in front goes first.
            if screen == .search || screen == .menu || screen == .space { leaveSearch() } else if isOnTabs { closePicked() } else if isFolded { closeFold() } else if let page { close(page.id) }
        case .reopenTab:
            guard let last = sidebar.closed.first else { return }
            // (It says "Undo", for the same tab.)
            dismissNote()
            reopen(last.id)
        case .nextTab: step(1)
        case .previousTab: step(-1)
        case .lastUsedTab: if let last = sidebar.lastUsedTab(before: shownRow, in: sidebar.current, without: foldIDs) { show(last) }
        case .tab(let number):
            let tabs = sidebar.tabsInSight(in: sidebar.current, without: foldIDs)
            if let index = PhoneKey.index(number, of: tabs.count) { show(tabs[index]) }
        case .space(let number): if let space = space(number) { change(to: space) }
        case .tabs: if page != nil || !isWide && !isOnTabs { pressTabs() }
        case .pin: pinOrUnpin()
        case .sortTabs:
            guard canSort else { return }
            showTabs()
            sortTabs()
        case .address: if screen != .search { search() }
        case .newNote: bring { wantedNote = UUID(); return .library(.notes) }
        case .history: bring { .library(.history) }
        case .library: bring { .library(library) }
        case .settings: bring { .settings }
        case .back, .forward, .reload, .stop, .copyAddress, .reader, .ask, .print, .save, .find, .findNext, .findPrevious, .larger, .smaller, .usualSize:
            // (While something is written, the page isn't what the person looks at.)
            guard let page, screen != .search, screen != .space else { return }
            if screen == .menu { leaveSearch() }
            press(key, on: page)
        }
    }

    private func press(_ key: PhoneKey, on page: TabPage) {
        let isThere = page.url != nil && page.problem == nil
        /// It is to be seen what happens.
        func onPage(_ work: () -> Void) {
            if isOnTabs { screen = .page }
            work()
        }
        switch key {
        case .back: if canGoBack { back() }
        case .forward:
            guard page.canGoForward else { return }
            page.closeReader()
            page.web.goForward()
        case .reload: page.reload()
        case .stop: if page.isLoading { page.web.stopLoading() }
        case .copyAddress: if let url = page.url { copyAddress(url) }
        case .reader: if isThere { onPage { if page.reader == nil { page.openReader() } else { page.closeReader() } } }
        case .ask: if page.canBeAsked { onPage { page.startAsking() } }
        case .print: if isThere { page.printPage() }
        case .save: if isThere { page.savePDF() }
        case .find: if isThere { onPage { page.find() } }
        case .findNext: if page.isFinding { page.web.findInteraction?.findNext() }
        case .findPrevious: if page.isFinding { page.web.findInteraction?.findPrevious() }
        case .larger: if isThere, !page.isFile { page.stepText(1) }
        case .smaller: if isThere, !page.isFile { page.stepText(-1) }
        case .usualSize: if isThere, !page.isFile { page.stepText(0) }
        default: break
        }
    }

    /// The page in front, or the row that is picked in the list. What lies over a pinned tab is a page without a row yet, and a Favorite stays one, as on the Mac.
    private func pinOrUnpin() {
        guard isOnTabs || page != nil, screen != .search, screen != .space else { return }
        guard let id = isOnTabs ? marked(in: sidebar.space) : page?.id, !foldIDs.contains(id), let item = sidebar[id], item.kind == .tab else { return }
        if screen == .menu { leaveSearch() }
        switch item.section {
        case .favorite: return
        case .pinned: unpin(id)
        case .today:
            guard item.url != nil, !sidebar.isPrivate(item) else { return }
            browser.change { $0.pin(id) }
            // (In the list the row is seen to move.)
            if !isOnTabs { say("\(item.shownTitle) is pinned now", button: "Undo") { [weak self] in self?.browser.change { $0.unpin(id) } } }
        }
    }

    private func step(_ way: Int) { if let next = sidebar.tab(after: shownRow, step: way, in: sidebar.current, without: foldIDs) { show(next) } }

    private func space(_ number: Int) -> UUID? { PhoneKey.index(number, of: sidebar.spaces.count).map { sidebar.spaces[$0].id } }

    /// From the list to the next one's list, from a page to the next one's page.
    private func change(to space: UUID) {
        guard space != sidebar.current else { return }
        let wasOnTabs = isOnTabs
        go(to: space)
        if !isWide { screen = page == nil || wasOnTabs ? .tabs : .page }
    }

    private func bring(_ new: () -> Sheet) {
        if screen != .page, screen != .tabs { leaveSearch() }
        sheet = new()
    }

    private func closePicked() {
        guard let id = marked(in: sidebar.space), pages[id] != nil || sidebar[id]?.section == .today else { return }
        // The next one is picked then: several can go one after the other.
        let next = sidebar.pick(from: id, step: 1, in: sidebar.current, without: foldIDs), before = sidebar.pick(from: id, step: -1, in: sidebar.current, without: foldIDs), wasPicked = picked != nil
        let goes = sidebar[id]?.section == .today
        close(id)
        if wasPicked, goes { picked = next != id ? next : before != id ? before : nil }
    }

    // MARK: Esc, the arrows, Return

    /// Esc, and VoiceOver's scrub: is there anything it takes away? If not, the page gets it.
    var canPutAway: Bool {
        guard takesKeys, !isCovered else { return false }
        switch screen {
        case .search, .menu, .space: return true
        case .tabs where !isWide: return page != nil || picked != nil
        case .page, .tabs: return page.map { $0.isHiding || $0.asking != nil || $0.marking != nil || $0.reader != nil || $0.isFinding } == true || isFolded
        }
    }

    func putAway() {
        if isOnTabs {
            if picked != nil, page == nil { picked = nil } else { leaveTabs() }
        } else if ![.page, .tabs].contains(screen) { leaveSearch() } else if let page, page.isFinding { page.web.findInteraction?.dismissFindNavigator() } else if let page, page.isHiding || page.asking != nil || page.marking != nil {
            // (A field that leaves with the focus takes it back.)
            Keyboard.putAway()
            page.putDown()
        } else if let page, page.reader != nil { page.closeReader() } else if isFolded, let page { leaveWords(of: page) }
    }

    /// A page over a pinned tab closes, as on the Mac. While something is written in it, that ends first: it would be lost.
    private func leaveWords(of page: TabPage) {
        // (Some pages take the words back at once: the next Esc closes them anyway.)
        if let last = wordsLeft, last.page == page.id, last.at.timeIntervalSinceNow > -4 {
            wordsLeft = nil
            return closeFold()
        }
        let first = FirstAnswer()
        func end(wrote: Bool) {
            guard !first.isThere else { return }
            first.isThere = true
            if wrote { wordsLeft = (page.id, Date()) } else if self.page === page, isFolded { closeFold() }
        }
        Task {
            // (`focus`: a frame that was touched would count as written in for ever.)
            let wrote = try? await page.web.callAsyncJavaScript("""
            let at = document.activeElement;
            while (at?.shadowRoot?.activeElement) at = at.shadowRoot.activeElement;
            const isField = at?.tagName === "INPUT" ? !/^(button|checkbox|color|file|image|radio|range|reset|submit)$/.test(at.type) : at && (at.isContentEditable || /^(TEXTAREA|SELECT|IFRAME)$/.test(at.tagName));
            if (!isField) return false;
            at.blur();
            window.focus();
            return true;
            """, in: nil, contentWorld: .corner) as? Bool
            end(wrote: wrote == true)
        }
        // A page that hangs says nothing.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            end(wrote: false)
        }
    }

    /// The tabs are all there is on screen: the arrows are for them.
    var picksTabs: Bool { isOnTabs && takesKeys && !isCovered }

    fileprivate func pick(_ step: Int) { picked = sidebar.pick(from: marked(in: sidebar.space), step: step, in: sidebar.current, without: foldIDs) }

    fileprivate func openPicked() { if let picked, sidebar[picked] != nil { show(picked) } else { leaveTabs() } }

    fileprivate func goBeside(_ step: Int) {
        let index = spaceIndex + step
        if sidebar.spaces.indices.contains(index) { go(to: sidebar.spaces[index].id) }
    }

    // MARK: The page

    /// The page that Space and the arrows move: it is on screen with nothing before it. (Without a keyboard nobody needs it, and iOS keeps its own order.)
    fileprivate var pageForKeys: UUID? {
        guard HardwareKeyboard.shared.isThere, screen == .page, takesKeys, !isCovered, let page, page.problem == nil, page.reader == nil, page.asking == nil, page.marking == nil, !page.isFinding else { return nil }
        return page.id
    }

    /// Over the page, and nothing over it.
    fileprivate func isReading(_ page: TabPage) -> Bool { screen == .page && takesKeys && !isCovered && self.page === page && page.reader != nil && page.asking == nil && page.marking == nil && !page.isFinding }

    fileprivate func giveKeys(to new: UUID?, from old: UUID?) {
        // (Behind a sheet or a box too: neither would hear Return or Esc.)
        if let old, old != new, new != nil || screen != .page || isCovered || !takesKeys { pages[old]?.web.resignFirstResponder() }
        guard new != nil else { return }
        Task { [weak self] in
            // (What was in front holds on to them until it is gone.)
            var given = 0
            for wait in [50, 450, 200, 300, 500, 1000] where given < 2 {
                try? await Task.sleep(for: .milliseconds(wait))
                guard let self, let new, pageForKeys == new, let web = pages[new]?.web, web.window != nil, !Self.isPresenting, !isFinding else { continue }
                // (Twice: a field on its way out may have taken it.)
                web.becomeFirstResponder()
                given += 1
            }
        }
    }
}

// MARK: - In the window

extension PhoneKey.Stroke {
    fileprivate var shortcut: KeyboardShortcut {
        let key: KeyEquivalent = switch key {
        case "tab": .tab
        case "up": .upArrow
        case "down": .downArrow
        case "left": .leftArrow
        case "right": .rightArrow
        default: KeyEquivalent(key.first ?? " ")
        }
        var held: EventModifiers = []
        if command { held.insert(.command) }
        if shift { held.insert(.shift) }
        if option { held.insert(.option) }
        if control { held.insert(.control) }
        // (On another country's keyboard iOS puts "[" where it can be reached.)
        return KeyboardShortcut(key, modifiers: held)
    }
}

/// Nobody sees them: a button is SwiftUI's way to have a key.
struct BrowserKeys: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        ZStack {
            // (Under a sheet or a box they aren't there, or its own fields would miss them.)
            if model.takesKeys {
                // (⌘, is in `SettingsKey`.)
                ForEach(PhoneKey.all.filter { $0 != .settings }, id: \.self) { key in
                    ForEach(key.strokes + key.familiar, id: \.self) { stroke in Button(key.title) { model.press(key) }.keyboardShortcut(stroke.shortcut) }
                }
                // (A "+" with a key of its own, as on a German or Swedish keyboard: the Mac folds it into "=".)
                Button(PhoneKey.larger.title) { model.press(.larger) }.keyboardShortcut(KeyboardShortcut("+", modifiers: .command, localization: .custom))
            }
            // Only while there is something to do: everything else without ⌘ is the page's, or a field's.
            if model.canPutAway { Button("Close") { if !BrowserModel.isPresenting { model.putAway() } }.keyboardShortcut(.escape, modifiers: []) }
            if model.picksTabs {
                Button("Tab Above") { model.pick(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("Tab Below") { model.pick(1) }.keyboardShortcut(.downArrow, modifiers: [])
                Button("Space Before") { model.goBeside(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Space After") { model.goBeside(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Open Tab") { model.openPicked() }.keyboardShortcut(.return, modifiers: [])
            }
        }
        .modifier(OnlyKeys())
        .onChange(of: model.pageForKeys, initial: true) { old, new in model.giveKeys(to: new, from: old) }
    }
}

/// In a sheet: it closes, as with its ×. Whatever is in front of it comes first.
struct SheetKeys: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        ZStack {
            // (iOS's own question over the sheet has the key while it is there. What is written in a form is only kept with its button: the first Esc ends the writing.)
            if !model.asksInSheet { Button("Close") { if Keyboard.field != nil { Keyboard.putAway() } else { close() } }.keyboardShortcut(.escape, modifiers: []) }
            Button("Close", action: close).keyboardShortcut("w", modifiers: .command)
        }
        .modifier(OnlyKeys())
    }

    private func close() {
        let root = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        if root?.presentedViewController?.presentedViewController == nil { model.sheet = nil }
    }
}

extension View {
    /// What iOS has over a sheet, a question or a file: Esc is for that one.
    func asksInSheet(_ isAsking: Bool) -> some View { modifier(AsksInSheet(isAsking: isAsking)) }
}

private struct AsksInSheet: ViewModifier {
    let isAsking: Bool
    @Environment(BrowserModel.self) private var model
    func body(content: Content) -> some View {
        content.onChange(of: isAsking) { model.asksInSheet = isAsking }.onDisappear { model.asksInSheet = false }
    }
}

/// ⌘, is iOS's own for the app's page in its Settings, and opens that wherever ours isn't there: so it is taken in its place, and always there.
struct SettingsKey: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appSettings) { Button(PhoneKey.settings.title) { BrowserModel.shared.press(.settings) }.keyboardShortcut(",") }
    }
}

/// Reader has no web page to move: the same keys as there.
struct ReaderKeys: View {
    final class Scroll {
        weak var view: UIScrollView?
        /// Where it is on its way to, and since when: the next press goes on from there.
        fileprivate var goal: (place: CGFloat, at: Date)?
    }

    let page: TabPage
    let scroll: Scroll
    /// What is in front of the text.
    let clear: EdgeInsets
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack {
            if model.isReading(page) {
                key("Down", .downArrow) { $0 + 60 }
                key("Up", .upArrow) { $0 - 60 }
                key("Page Down", .space) { $0 + screenful }
                key("Page Up", .space, .shift) { $0 - screenful }
                key("To the End", .downArrow, .command) { _ in .infinity }
                key("To the Beginning", .upArrow, .command) { _ in -.infinity }
            }
        }
        .modifier(OnlyKeys())
    }

    private func reachEnd(of view: UIScrollView) {
        Task {
            for _ in 0..<4 {
                let at = scroll.goal?.at
                try? await Task.sleep(for: .milliseconds(400))
                let last = max(-view.adjustedContentInset.top, view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
                guard scroll.goal?.at == at, !view.isTracking, abs(last - view.contentOffset.y) > 1 else { return }
                scroll.goal = (last, Date())
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: last), animated: !isCalm)
            }
        }
    }

    /// Two lines stay, to read on from.
    private var screenful: CGFloat { max(60, (scroll.view?.bounds.height ?? 0) - clear.top - clear.bottom - 60) }

    private func key(_ name: String, _ key: KeyEquivalent, _ held: EventModifiers = [], to place: @escaping (CGFloat) -> CGFloat) -> some View {
        Button(name) {
            guard let view = scroll.view, !BrowserModel.isPresenting else { return }
            let first = -view.adjustedContentInset.top, last = max(first, view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
            let from = scroll.goal.flatMap { $0.at.timeIntervalSinceNow > -0.35 && !view.isTracking ? $0.place : nil } ?? view.contentOffset.y, goal = min(last, max(first, place(from)))
            scroll.goal = (goal, Date())
            view.setContentOffset(CGPoint(x: view.contentOffset.x, y: goal), animated: !isCalm)
            // The text is only measured as it comes: its end is further down, or nearer, than it seemed.
            if place(0) == .infinity { reachEnd(of: view) }
        }
        .keyboardShortcut(key, modifiers: held)
    }
}

private struct OnlyKeys: ViewModifier {
    func body(content: Content) -> some View { content.frame(width: 0, height: 0).opacity(0).allowsHitTesting(false).accessibilityHidden(true) }
}

// MARK: - Settings

/// What the keys are. An iPhone doesn't list them while ⌘ is held, as an iPad does.
struct KeysPage: View {
    var body: some View {
        SettingsPage {
            ForEach(PhoneKey.groups) { group in
                SettingsCard(group.title) {
                    ForEach(group.lines, id: \.self) { line in
                        SettingsRow(icon: nil, name: line.title) { Text(line.keys).font(.subheadline).bold().monospacedDigit().soft() }.accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}
