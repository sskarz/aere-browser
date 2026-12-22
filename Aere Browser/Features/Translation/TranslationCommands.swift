//
//  TranslationCommands.swift
//  Aere Browser
//
//  (M12d) Translate Page in the window: the translate button over the address pill opens the translate card;
//  the Command Bar's "Translate Page" and View ▸ Translate Page / Show Original toggle the page directly.
//  `TranslationMenuModel` gives the View menu its title for the browser window in front.
//

import AppKit
import Foundation
import Observation

/// The View menu's Translate Page / Show Original title (SwiftUI `.commands` read it).
@MainActor
@Observable
final class TranslationMenuModel {
    static let shared = TranslationMenuModel()
    /// The page in the front browser window is translated (or being translated).
    var showsOriginalItem = false

    static let translateTitle = "Translate Page"
    static let showOriginalTitle = "Show Original"

    var title: String { showsOriginalItem ? Self.showOriginalTitle : Self.translateTitle }

    /// SwiftUI re-reads a `.commands` title only when it rebuilds the menu (on opening it), so the menu bar item
    /// is also renamed directly: the title is right for anyone reading the menu (VoiceOver, the menu bar search,
    /// tests) the moment the page changes. SwiftUI's own rebuild gives the same title.
    func syncMenuBarItem() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let wanted = title
        let stale = showsOriginalItem ? Self.translateTitle : Self.showOriginalTitle
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if item.title == stale, item.submenu == nil { item.title = wanted }
                if let submenu = item.submenu { walk(submenu) }
            }
        }
        walk(mainMenu)
    }
}

extension BrowserWindowController {
    var translation: PageTranslationManager? { (engine as? WebKitTabEngine)?.translation }

    /// The page Translate Page acts on: an open Peek's, else the selected tab (the focused pane in Split View).
    var tabForTranslation: WebKitTab? { (peek?.tab ?? selectedTab) as? WebKitTab }

    /// The pill's translate button follows the selected tab (called from the page-tools binding, so it re-runs
    /// when the tab's language or translation changes).
    func updateTranslateButton(for tab: BrowserTabHandle?) {
        let offered = tab.map { translation?.offersTranslation($0) ?? false } ?? false
        let phase = tab?.state.translation.phase ?? .original
        rootView.sidebar.setTranslation(offered: offered && selectedEaselID == nil, phase: phase)
        if AereAppController.shared.currentBrowser === self { updateTranslationMenu() }
    }

    /// The View menu item reads "Show Original" while the page in front is translated.
    func updateTranslationMenu() {
        let active = tabForTranslation?.state.translation.isActive ?? false
        let model = TranslationMenuModel.shared
        if model.showsOriginalItem != active {
            model.showsOriginalItem = active
            model.syncMenuBarItem()
        }
    }

    /// Translate Page (Command Bar, View menu): translates the page, or shows the original when it is translated.
    /// A pair that needs a download, or can't be translated, opens the card to say so; other refusals show a
    /// notice at the bottom of the page.
    func toggleTranslation() {
        commandBar.dismiss()
        guard let manager = translation, let tab = tabForTranslation, tab.isLoaded,
              PageTranslationManager.isTranslatable(tab.state.url) else {
            refusedTranslationRequests += 1
            rootView.pageNotice.show("There's no page to translate here.", kind: .problem)
            return
        }
        if tab.state.translation.isActive {
            Task { await manager.showOriginal(tab) }
            return
        }
        Task { [weak self, weak tab] in
            guard let tab else { return }
            let outcome = await manager.translate(tab)
            self?.report(outcome, for: tab)
        }
    }

    private func report(_ outcome: PageTranslationManager.Outcome, for tab: WebKitTab) {
        switch outcome {
        case .needsDownload, .unsupported:
            if tab === selectedTab as? WebKitTab, peek == nil { showTranslateCard() }
            else { rootView.pageNotice.show(tab.state.translation.message, kind: .problem) }
        case .sameLanguage, .unknownLanguage, .nothingToTranslate, .failed, .downloadFailed:
            let message = tab.state.translation.message
            if !message.isEmpty { rootView.pageNotice.show(message, kind: .problem) }
        case .translated:
            noteMove(.translate)
        case .alreadyTranslated, .noPage, .cancelled:
            break
        }
    }

    /// The translate button: the card for the selected page.
    func showTranslateCard() {
        guard let manager = translation, let tab = selectedTab as? WebKitTab, tab.isLoaded,
              PageTranslationManager.isTranslatable(tab.state.url) else {
            AereSound.beep()
            return
        }
        commandBar.dismiss()
        let session = TranslateCardSession(tab: tab, manager: manager, isIncognito: isIncognito, window: window)
        session.onTargetChanged = { [weak self] in self?.updateTranslateButton(for: self?.selectedTab) }
        session.card.onDismissed = { [weak self, weak session] in
            session?.end()
            if self?.translateCardSession === session { self?.translateCardSession = nil }
        }
        translateCardSession = session
        rootView.presentOverlay(session.card, placement: .anchored(anchor(for: rootView.sidebar.translateButton))) {
            [weak self] in self?.dismissOverlay()
        }
    }
}

/// Keeps the translate card in step with its tab and turns its controls into manager calls.
@MainActor
final class TranslateCardSession {
    let card = TranslateCard()
    private weak var tab: WebKitTab?
    private let manager: PageTranslationManager
    private let isIncognito: Bool
    private weak var window: NSWindow?
    private var binding: ObservationLoop?
    /// The last status the translator gave, for the pair it was asked about.
    private var availability: (pair: String, status: TranslationAvailability)?
    private var checking: String?
    /// A download was refused or failed: the card offers Language Settings.
    private var downloadFailed = false
    var onTargetChanged: (() -> Void)?

    init(tab: WebKitTab, manager: PageTranslationManager, isIncognito: Bool, window: NSWindow?) {
        self.tab = tab
        self.manager = manager
        self.isIncognito = isIncognito
        self.window = window
        card.onTranslate = { [weak self] in self?.translate() }
        card.onShowOriginal = { [weak self] in self?.showOriginal() }
        card.onOpenSettings = { [weak self] in self?.manager.openLanguageSettings() }
        card.onChooseTarget = { [weak self] code in self?.choose(code) }
        card.onAlwaysTranslate = { [weak self] on in self?.setAlways(on) }
        binding = ObservationLoop { [weak self] in self?.refresh() }
    }

    func end() {
        binding?.cancel()
        binding = nil
    }

    private var source: String? { tab.map { $0.state.pageLanguage ?? $0.state.translation.source } ?? nil }

    private var target: String {
        guard let tab else { return manager.preferredLanguage }
        let state = tab.state.translation
        if state.isActive, let target = state.target { return target }
        return manager.target(for: tab)
    }

    /// Rebuilds the card from the tab's state (re-run by the binding whenever the state changes).
    func refresh() {
        guard let tab else { return }
        let state = tab.state
        let translationState = state.translation
        let source = state.pageLanguage ?? translationState.source
        let target = self.target
        let pair = "\(source ?? "?")>\(target)"
        if let source, availability?.pair != pair, checking != pair {
            checking = pair
            Task { [weak self] in
                guard let self else { return }
                let status = source == target ? TranslationAvailability.unsupported
                    : await self.manager.translator.status(from: source, to: target)
                if self.checking == pair { self.checking = nil }
                self.availability = (pair, status)
                self.refresh()
            }
        }
        let status = availability?.pair == pair ? availability?.status : nil
        var targets = Set(TranslationLanguage.pickerLanguages)
        targets.insert(manager.preferredLanguage)
        targets.insert(target)
        if let source { targets.remove(source) }
        let model = TranslateCard.Model(
            source: source, target: target, availability: status, translation: translationState,
            alwaysTranslate: isIncognito ? nil : source.map { AereSettings.shared.alwaysTranslateLanguages.contains($0) },
            showsSettings: downloadFailed || status == .downloadable,
            targets: targets.sorted { TranslationLanguage.name($0) < TranslationLanguage.name($1) })
        if model != card.model { card.apply(model) }
    }

    private func translate() {
        guard let tab else { return }
        let needsDownload = availability?.status == .downloadable
        Task { [weak self, weak tab] in
            guard let self, let tab else { return }
            if needsDownload {
                let outcome = await self.manager.downloadAndTranslate(tab, in: self.window)
                if case .downloadFailed = outcome { self.downloadFailed = true }
                self.availability = nil
            } else {
                _ = await self.manager.translate(tab)
            }
            self.refresh()
        }
    }

    private func showOriginal() {
        guard let tab else { return }
        Task { [weak self, weak tab] in
            guard let self, let tab else { return }
            await self.manager.showOriginal(tab)
            self.refresh()
        }
    }

    /// A new target: remembered (in memory for incognito), and a translated page is translated again into it.
    private func choose(_ code: String) {
        guard let tab else { return }
        let wasActive = tab.state.translation.isActive
        manager.setTarget(code, for: tab)
        availability = nil
        downloadFailed = false
        onTargetChanged?()
        if wasActive {
            Task { [weak self, weak tab] in
                guard let self, let tab else { return }
                _ = await self.manager.translate(tab, to: code)
                self.refresh()
            }
        } else if !tab.state.translation.message.isEmpty, tab.state.translation.phase != .translating {
            // The old pair's message (unsupported, needs download) no longer applies.
            tab.state.translation = PageTranslationState()
        }
        refresh()
    }

    /// "Always translate <language>": saved (never from incognito); turning it on translates this page too.
    private func setAlways(_ on: Bool) {
        guard !isIncognito, let tab, let source else { return }
        AereSettings.shared.setAlwaysTranslate(source, on)
        // Turning it on translates this page too (the manager says so when the pair needs a download or can't be
        // translated; the card's status may not have been checked yet).
        if on, !tab.state.translation.isActive, tab.state.translation.phase != .translating {
            Task { [weak self, weak tab] in
                guard let self, let tab else { return }
                _ = await self.manager.translate(tab)
                self.refresh()
            }
        }
        refresh()
    }
}
