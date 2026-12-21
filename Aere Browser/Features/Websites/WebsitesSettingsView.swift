//
//  WebsitesSettingsView.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) Settings ▸ Websites & Extensions ▸ All websites (`aere.websites`): every website Aere remembers
//  something about in one profile, with a search field (`aere.websites.search`) and, with more than one, the profile
//  (`aere.websites.profile`). A row (`aere.websites.site.<site>`) says what is remembered; Show, Return or a double-click
//  opens it:
//
//    ‹ All Websites                                    aere.websites.back
//    Camera                       [Allow ▾]  ×         aere.websites.answer.<kind>.<host>, .value…, .remove…
//    Zoom · docs.example.com      [125 % ▾]  ×
//    Cookies and website data                [Delete…] aere.websites.data.delete
//    [Forget This Site…]                               aere.websites.forget
//
//  Removing an answer can be undone; deleting data and Forget This Site ask first. Opening the page only reads: the answers
//  from memory (`WebsiteAnswers`), the sites with data from the engine, which creates nothing for a profile without any.
//

import AppKit
import Foundation

/// A website in the list.
final class WebsiteRowView: KeyedItemView {
    let entry: WebsiteEntry
    private let nameLabel: NSTextField
    private let summaryLabel: NSTextField
    private let showButton: ScribbleNSButton

    static let height: CGFloat = 48

    init(_ entry: WebsiteEntry) {
        self.entry = entry
        let summary = entry.summary  // (Perf, n6) made once, not three times
        nameLabel = ScribbleLabels.body(entry.site, size: 13, swatch: .ink, weight: .medium)
        summaryLabel = ScribbleLabels.body(summary, size: 12, swatch: .settingsInkSecondary)
        showButton = .make("Show", identifier: "aere.websites.show.\(entry.site)", target: nil, action: nil)
        super.init(itemID: entry.site)
        ScribbleLabels.identify(self, "aere.websites.site.\(entry.site)", label: entry.site)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(summary)
        toolTip = summary
        showButton.setAccessibilityLabel("Show \(entry.site)")
        showButton.look = .flat
        showButton.target = self
        showButton.action = #selector(showClicked)
        for label in [nameLabel, summaryLabel] { label.lineBreakMode = .byTruncatingTail }
        [nameLabel, summaryLabel, showButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func showClicked() { onOpen?() }

    override func layout() {
        super.layout()
        let width = showButton.intrinsicContentSize.width
        showButton.frame = NSRect(x: bounds.width - 6 - width, y: (bounds.height - ScribbleNSButton.flatHeight) / 2, width: width, height: ScribbleNSButton.flatHeight)
        let textWidth = max(0, showButton.frame.minX - 18)
        nameLabel.frame = NSRect(x: 8, y: 5, width: textWidth, height: 19)
        summaryLabel.frame = NSRect(x: 8, y: 25, width: textWidth, height: 16)
    }
}

/// One answer of the website that is open, or its data (`answer` nil).
final class WebsiteAnswerRowView: KeyedItemView {
    let answer: WebsiteAnswer?
    let site: String
    private let label: NSTextField
    private let detailLabel: NSTextField
    private(set) var valuePicker: ScribbleMenuButton?
    private let removeButton: NSButton

    static let height: CGFloat = 44

    init(_ answer: WebsiteAnswer?, site: String, choices: @escaping () -> NSMenu) {
        self.answer = answer
        self.site = site
        let place = answer.map { $0.origin.hasPrefix("http://") ? $0.origin : $0.shownHost }
        label = ScribbleLabels.body(answer?.kind.label ?? "Cookies and website data", size: 13, swatch: .ink, weight: .medium)
        detailLabel = ScribbleLabels.body(place.map { $0 == site ? "" : $0 } ?? "What keeps you signed in, and files the site saved", size: 12, swatch: .settingsInkSecondary)
        let name = answer.map { "answer.\($0.kind.rawValue).\($0.shownHost)" } ?? "data"
        if answer == nil {
            let button = ScribbleNSButton.make("Delete…", identifier: "aere.websites.data.delete", target: nil, action: nil)
            button.look = .flat
            removeButton = button
        } else {
            let button = ScribbleIconButton(glyph: .close, identifier: "aere.websites.\(name).remove", label: "Remove This Answer")
            button.removesAtOnce = true
            removeButton = button
        }
        super.init(itemID: answer?.id ?? "data", kind: answer == nil ? "data" : "answer")
        ScribbleLabels.identify(self, "aere.websites.\(name)", label: label.stringValue)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(answer?.title)
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        [label, detailLabel, removeButton].forEach(addSubview)
        if let answer {
            let picker = ScribbleMenuButton(identifier: "aere.websites.\(name).value", title: "\(answer.title)  ▾")
            picker.usePopUpLook()
            picker.button.setAccessibilityLabel(answer.kind.label)
            picker.button.setAccessibilityValue(answer.title)
            picker.menuProvider = choices
            addSubview(picker)
            valuePicker = picker
            onOpen = { [weak picker] in picker?.button.performClick(nil) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func removeClicked() { onDelete?() }

    override func layout() {
        super.layout()
        let height = ScribbleNSButton.flatHeight
        let size = removeButton is ScribbleIconButton ? NSSize(width: 28, height: 28)
            : NSSize(width: removeButton.intrinsicContentSize.width, height: height)
        removeButton.frame = NSRect(x: bounds.width - 6 - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        var right = removeButton.frame.minX - 8
        if let valuePicker {
            let width = valuePicker.intrinsicContentSize.width
            valuePicker.frame = NSRect(x: right - width, y: (bounds.height - height) / 2, width: width, height: height)
            right = valuePicker.frame.minX - 8
        }
        let width = max(0, right - 8)
        let isAlone = detailLabel.stringValue.isEmpty
        label.frame = NSRect(x: 8, y: isAlone ? (bounds.height - 18) / 2 : 5, width: width, height: 18)
        detailLabel.frame = NSRect(x: 8, y: 23, width: width, height: 15)
    }
}

final class WebsitesSettingsView: ScribbleDrawnView, AereSettingsPage, NSTextFieldDelegate {
    /// The open website (the list is under the window's own title).
    private let titleLabel = ScribbleLabels.title("Websites", size: 18)
    private let hintLabel = ScribbleLabels.body("What Aere remembers about each website: the answers you gave it and the data it keeps.", size: 12, swatch: .settingsInkSecondary)
    private let profilePicker = ScribbleMenuButton(identifier: "aere.websites.profile", title: "")
    let searchBox = ScribbleFieldBox(identifier: "aere.websites.search", placeholder: "Search by site, or by what it may do")
    private let siteScroll = NSScrollView()
    private let siteList = SettingsListDocumentView()
    private let siteKeys = KeyedItemList(markIdentifier: "aere.websites.focusMark")
    private let noteLabel = ScribbleLabels.body("", size: 12, swatch: .settingsInkSecondary)
    private(set) var siteRows: [WebsiteRowView] = []

    private var backButton: ScribbleNSButton!
    private var forgetButton: ScribbleNSButton!
    private let answerScroll = NSScrollView()
    private let answerList = SettingsListDocumentView()
    private let answerKeys = KeyedItemList(markIdentifier: "aere.websites.answerFocusMark")
    private(set) var answerRows: [WebsiteAnswerRowView] = []

    /// The website that is open (nil: the list).
    private(set) var openSite: String?
    private(set) var profileID: UUID?
    private(set) var entries: [WebsiteEntry] = []
    /// The sites with data as the engine last listed them, for `profileID`.
    private var dataSites: [String] = []
    /// Only the newest reading counts.
    private var readings = 0
    private var observers: [NSObjectProtocol] = []

    /// More rows than this are not made; the search finds the rest.
    static let mostRows = 200

    override init(frame: NSRect) {
        super.init(frame: frame)
        ScribbleLabels.identify(self, "aere.websites", label: "Websites")
        ScribbleLabels.identify(titleLabel, "aere.websites.title")
        ScribbleLabels.identify(noteLabel, "aere.websites.note")
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.maximumNumberOfLines = 2
        hintLabel.lineBreakMode = .byTruncatingTail
        backButton = .make("‹ All Websites", identifier: "aere.websites.back", target: self, action: #selector(backClicked))
        forgetButton = .make("Forget This Site…", identifier: "aere.websites.forget", target: self, action: #selector(forgetClicked))
        [backButton, forgetButton].forEach { $0.look = .flat }
        profilePicker.usePopUpLook()
        profilePicker.button.setAccessibilityLabel("Profile")
        searchBox.field.delegate = self
        profilePicker.menuProvider = { [weak self] in self?.profileMenu() ?? NSMenu() }
        for (scroll, list, name) in [(siteScroll, siteList, "aere.websites.list"), (answerScroll, answerList, "aere.websites.answers")] {
            ScribbleLabels.identify(scroll, name, label: "Websites")
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.documentView = list
        }
        siteKeys.onLeaveTop = { [weak self] in self?.window?.makeFirstResponder(self?.searchBox.field) }
        answerKeys.onEscape = { [weak self] in self?.backClicked() }
        [titleLabel, hintLabel, profilePicker, searchBox, siteScroll, noteLabel, backButton, answerScroll, forgetButton].forEach(addSubview)
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, self.window != nil, self.window === window else { return }
                self.refresh()
            }
        })
        showPart()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    override var isFlipped: Bool { true }

    // MARK: Reading

    private var workspace: Workspace? { AereAppController.shared.workspace }
    private var profiles: [Profile] { workspace.map { space in space.profiles.filter { !space.isProfileHidden($0.id) } } ?? [] }
    private var answers: WebsiteAnswers? {
        guard let workspace, let profile = profileID.flatMap(workspace.profile) else { return nil }
        return WebsiteAnswers(workspace: workspace, profile: profile.tabProfile)
    }

    /// Reads the answers now and the sites with data a moment later.
    func refresh() {
        if !profiles.contains(where: { $0.id == profileID }) {
            let front = AereAppController.shared.orderedBrowserControllers.first { !$0.isIncognito }?.currentSpace.profileID
            dataSites = []
            openSite = nil
            profileID = profiles.first { $0.id == front }?.id ?? profiles.first?.id
        }
        list()
        readings += 1
        let reading = readings
        guard let answers else { return }
        Task { [weak self] in
            await PrivacySiteSettings.current?.whenLoaded()
            await PopupSiteSettings.current.whenLoaded()
            let sites = await answers.workspace.engine.websiteDataSites(for: answers.profile)
            guard let self, self.readings == reading else { return }
            self.dataSites = sites
            self.list()
        }
    }

    private func list() {
        entries = answers.map { WebsiteEntry.list(answers: $0.all, dataSites: dataSites) } ?? []
        profilePicker.title = "\(profiles.first { $0.id == profileID }?.name ?? "")  ▾"
        profilePicker.isHidden = profiles.count < 2
        listSites()
        if openSite != nil { listAnswers() }
        showPart()
    }

    private func listSites() {
        let query = searchBox.field.stringValue
        let found = entries.filter { $0.matches(query) }
        let shown = Array(found.prefix(Self.mostRows))
        if shown != siteRows.map(\.entry) {
            siteKeys.update {
                siteRows.forEach { $0.removeFromSuperview() }
                siteRows = shown.map(makeSiteRow)
                siteRows.forEach(siteList.addSubview)
                return siteRows
            }
        }
        noteLabel.stringValue = if entries.isEmpty { "Nothing is remembered about any website yet." }
            else if found.isEmpty { "No website matches “\(query)”." }
            else if found.count > shown.count { "\(shown.count) of \(found.count) websites. Search to find the others." }
            else { "" }
        needsLayout = true
    }

    private func makeSiteRow(_ entry: WebsiteEntry) -> WebsiteRowView {
        let row = WebsiteRowView(entry), site = entry.site
        row.onOpen = { [weak self] in self?.open(site) }
        row.onDelete = { [weak self] in self?.askToForget(site) }
        row.itemMenu = { [weak self] in
            ItemMenu(open: [.init("Show", "aere.menu.website.show") { self?.open(site) }],
                     delete: [.init("Forget This Site…", "aere.menu.website.forget") { self?.askToForget(site) }])
        }
        return row
    }

    private var openEntry: WebsiteEntry? { openSite.map { site in entries.first { $0.site == site } ?? WebsiteEntry(site: site) } }

    private func listAnswers() {
        guard let entry = openEntry else { return }
        titleLabel.stringValue = entry.site
        let shown: [WebsiteAnswer?] = entry.answers + (entry.hasData ? [nil] : [])
        if shown != answerRows.map(\.answer) || answerRows.first?.site != entry.site {
            answerKeys.update {
                answerRows.forEach { $0.removeFromSuperview() }
                answerRows = shown.map { makeAnswerRow($0, site: entry.site) }
                answerRows.forEach(answerList.addSubview)
                return answerRows
            }
        }
        needsLayout = true
    }

    private func makeAnswerRow(_ answer: WebsiteAnswer?, site: String) -> WebsiteAnswerRowView {
        guard let answer else {
            let row = WebsiteAnswerRowView(nil, site: site) { NSMenu() }
            row.onDelete = { [weak self] in self?.askToDeleteData(of: site) }
            row.itemMenu = { [weak self] in
                ItemMenu(delete: [.init("Delete…", "aere.menu.website.deleteData") { self?.askToDeleteData(of: site) }])
            }
            return row
        }
        let choices = { [weak self] in
            answer.kind.choices.map { choice in
                ItemMenu.Action(choice.title, "aere.websites.choice.\(choice.value ?? "none")", isOn: choice.value == answer.value) {
                    self?.choose(choice.value, for: answer)
                }
            }
        }
        let row = WebsiteAnswerRowView(answer, site: site) { ItemMenu(open: choices()).build() ?? NSMenu() }
        row.onDelete = { [weak self] in self?.remove(answer) }
        row.itemMenu = { [weak self] in
            ItemMenu(own: choices().map { .action($0) },
                     delete: [.init("Remove This Answer", "aere.menu.website.removeAnswer") { self?.remove(answer) }])
        }
        return row
    }

    // MARK: Actions

    func open(_ site: String) {
        let hadKeyboard = siteKeys.focusedItem != nil
        openSite = site
        listAnswers()
        showPart()
        layoutSubtreeIfNeeded()
        answerScroll.documentView?.scroll(.zero)
        if hadKeyboard, !answerKeys.focusFirst() { window?.makeFirstResponder(backButton) }
    }

    @objc private func backClicked() {
        guard let site = openSite else { return }
        let hadKeyboard = (window?.firstResponder as? NSView).map { $0.isDescendant(of: self) } ?? false
        openSite = nil
        showPart()
        if hadKeyboard, !siteKeys.focus(site) { window?.makeFirstResponder(nil) }
    }

    private func choose(_ value: String?, for answer: WebsiteAnswer) {
        guard let value else { return remove(answer) }
        let lasts = value == "off" && answers?.lastsUntilReload(answer) == true
        answers?.set(value, for: answer.kind, origin: answer.origin)
        list()
        if lasts { ItemUndoToast.say("\(answer.shownHost) keeps your location until its page is reloaded", in: window) }
    }

    /// At once, with Undo.
    private func remove(_ answer: WebsiteAnswer) {
        guard let answers, let now = answers.answer(answer.kind, origin: answer.origin) else { return list() }
        answers.removeWithUndo(now, in: window) { [weak self] in self?.list() }
    }

    private func askToDeleteData(of site: String) {
        guard let answers, let row = answerRows.first(where: { $0.answer == nil }) else { return }
        ItemDeleteConfirm.ask("Delete the cookies and data of \(site)? You'll be signed out there. Your answers for it stay. This can’t be undone.",
                              identifier: "aere.websites.dataAsk", at: row) { [weak self] in
            Task {
                await answers.workspace.engine.forgetWebsiteData(for: answers.profile, site: site)
                self?.refresh()
            }
        }
    }

    @objc private func forgetClicked() { openSite.map(askToForget) }

    private func askToForget(_ site: String) {
        guard let answers else { return }
        let anchor: NSView = openSite == nil ? siteRows.first { $0.entry.site == site } ?? siteScroll : forgetButton
        ItemDeleteConfirm.ask(WebsiteAnswers.forgetQuestion(site), identifier: "aere.websites.forgetAsk", deleteTitle: "Forget", at: anchor) { [weak self] in
            Task {
                await answers.workspace.forgetSite(host: site, profileID: answers.profile.id)
                guard let self else { return }
                if self.openSite == site { self.backClicked() }
                self.refresh()
            }
        }
    }

    private func profileMenu() -> NSMenu {
        ItemMenu(open: profiles.map { profile in
            .init(profile.name, "aere.websites.profile.\(profile.name)", isOn: profile.id == profileID) { [weak self] in self?.show(profile.id) }
        }).build() ?? NSMenu()
    }

    private func show(_ id: UUID) {
        guard id != profileID else { return }
        profileID = id
        dataSites = []
        openSite = nil
        refresh()
    }

    func controlTextDidChange(_ notification: Notification) { listSites() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): return siteKeys.focusFirst()
        case #selector(NSResponder.cancelOperation(_:)) where !control.stringValue.isEmpty:
            control.stringValue = ""
            listSites()
            return true
        default: return false
        }
    }

    // MARK: Layout and drawing

    /// The list, or the open website.
    private func showPart() {
        let isOpen = openSite != nil
        if !isOpen { titleLabel.stringValue = "Websites" }
        titleLabel.isHidden = !isOpen
        [hintLabel, searchBox, siteScroll].forEach { $0.isHidden = isOpen }
        [backButton, answerScroll, forgetButton].forEach { $0.isHidden = !isOpen }
        if isOpen { noteLabel.stringValue = answerRows.isEmpty ? "Nothing is remembered about this website any more." : "" }
        if isOpen { profilePicker.isHidden = true }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let x = SettingsMetrics.inset, width = bounds.width - 2 * x, bottom = bounds.height - 16, buttonHeight = ScribbleNSButton.flatHeight
        var y: CGFloat = 0
        if openSite != nil {
            backButton.frame = NSRect(x: x, y: y, width: backButton.intrinsicContentSize.width, height: buttonHeight)
            let titleX = backButton.frame.maxX + 12, size = titleLabel.fittingSize
            titleLabel.frame = NSRect(x: titleX, y: y + (buttonHeight - size.height) / 2, width: min(bounds.width - x - titleX, size.width + 2), height: size.height)
            y += buttonHeight + 14
        } else {
            let picker = profilePicker.isHidden ? NSSize.zero : profilePicker.intrinsicContentSize
            profilePicker.frame = NSRect(x: bounds.width - x - picker.width, y: 0, width: picker.width, height: buttonHeight)
            hintLabel.frame = NSRect(x: x + 3, y: (buttonHeight - 17) / 2, width: width - 6 - (picker.width > 0 ? picker.width + 12 : 0), height: 17)
            searchBox.frame = NSRect(x: x, y: buttonHeight + 6, width: width, height: 36)
            y = searchBox.frame.maxY + 12
        }
        let noteHeight: CGFloat = noteLabel.stringValue.isEmpty ? 0 : 24
        noteLabel.frame = NSRect(x: x + 3, y: y, width: width - 6, height: noteHeight)
        y += noteHeight
        siteScroll.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
        let forgetSize = forgetButton.intrinsicContentSize
        forgetButton.frame = NSRect(x: x, y: bottom - buttonHeight, width: forgetSize.width, height: buttonHeight)
        answerScroll.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, forgetButton.frame.minY - 12 - y))
        for (scroll, list, rows, height) in [(siteScroll, siteList, siteRows as [NSView], WebsiteRowView.height),
                                             (answerScroll, answerList, answerRows as [NSView], WebsiteAnswerRowView.height)] {
            let box = NSRect(x: x, y: 2, width: width, height: CGFloat(rows.count) * height)
            list.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: box.maxY + SettingsMetrics.pageBottom)
            list.boxes = [.init(frame: box, lines: rows.indices.dropFirst().map { box.minY + CGFloat($0) * height })]
            for (index, row) in rows.enumerated() {
                row.frame = NSRect(x: box.minX + 5, y: box.minY + CGFloat(index) * height, width: box.width - 10, height: height)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.settingsPaper.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(dirtyRect)
    }
}
