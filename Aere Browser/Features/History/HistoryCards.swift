//
//  HistoryCards.swift
//  Aere Browser
//
//  (M12a) The History card (⌘Y, History ▸ Show All History, "Show History" in the Command Bar) and the
//  Clear Browsing Data card. Both are in-window OverlayCardViews made of AppKit controls with `aere.*`
//  identifiers; BrowserWindowController fills them from the Workspace and handles their callbacks.
//
//  History card: `aere.historyCard`. A search field (`aere.historySearchField`, filters as you type), then a
//  scrolling list (`aere.historyList`) of day headers (`aere.historyDayHeader.<n>`: Today, Yesterday, then
//  dates) and rows (`aere.historyRow.<n>`, newest first): clicking a row or its open button
//  (`aere.historyOpenButton.<n>`) opens the page in a new tab; the × (`aere.historyDeleteButton.<n>`)
//  deletes that page from history. `aere.historyEmptyLabel` stands in for an empty list.
//

import AppKit
import Foundation
import SwiftUI

// MARK: - History card

final class HistoryCard: OverlayCardView {
    let searchBox = ScribbleFieldBox(identifier: "aere.historySearchField", placeholder: "Search history")
    private(set) var clearButton: ScribbleNSButton!
    /// (M16d) "By meaning": search by what pages are about (on-device index; shown only while AI history search is on).
    let meaningToggle = ScribbleToggle(identifier: "aere.historyMeaningToggle", label: "By meaning")
    private let meaningLabel = ScribbleLabels.body("By meaning", size: 12.5, swatch: .ink, weight: .medium)
    /// Shown when the on-device language data a meaning search needs isn't on this Mac; the button asks for it (the user
    /// presses it, nothing downloads by itself).
    let assetsNotice = ScribbleLabels.body("Meaning search needs language data that isn't on this Mac yet.", size: 12, swatch: .inkSecondary)
    private(set) var assetsButton: ScribbleNSButton!
    var onAssetsRequest: (() -> Void)?
    var byMeaning: Bool { !meaningToggle.isHidden && meaningToggle.isOn }
    private let scrollView = NSScrollView()
    private let list = FlippedView()
    private let emptyLabel = ScribbleLabels.body("", size: 12.5)
    /// The pages shown, newest first.
    private(set) var entries: [HistoryHit] = []
    private(set) var rows: [HistoryRowView] = []
    private(set) var dayHeaders: [NSTextField] = []
    /// The search text the shown entries answer (nil until the first load arrives).
    private(set) var loadedQuery: String?
    /// Bumped on every search so a slow answer for an older text never replaces a newer one.
    private(set) var generation = 0
    /// The search the shown entries answer (0 until the first load arrives).
    private var loadedGeneration = 0
    /// Return pressed before the answer for that search arrived: open its first match when it does.
    private var openFirstForGeneration: Int?
    /// Pages deleted with × while the card is open: an answer already on its way can't bring them back.
    private var deletedURLs: Set<URL> = []

    var onSearch: ((String) -> Void)?
    var onOpen: ((HistoryHit) -> Void)?
    var onDelete: ((HistoryHit) -> Void)?
    var onClear: (() -> Void)?
    /// "Now" for the day headers (tests may pin it).
    var now: () -> Date = Date.init

    /// At most this many pages are listed (newest first; searching reaches older ones).
    static let maxRows = 200
    static let rowHeight: CGFloat = 44
    static let headerHeight: CGFloat = 28
    static let maxListHeight: CGFloat = 420

    init() {
        super.init(identifier: "aere.historyCard", title: "History")
        searchBox.field.delegate = self
        clearButton = .make("Clear History…", identifier: "aere.historyClearButton", target: self,
                            action: #selector(clearClicked))
        ScribbleLabels.identify(emptyLabel, "aere.historyEmptyLabel")
        emptyLabel.setAccessibilityElement(true)
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.isHidden = true
        scrollView.documentView = list
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        ScribbleLabels.identify(scrollView, "aere.historyList")
        onSubmit = { [weak self] in
            guard let self else { return }
            // The rows may still answer an older text (Return right after typing): wait for this one.
            guard self.loadedGeneration == self.generation else {
                self.openFirstForGeneration = self.generation
                return
            }
            guard let first = self.entries.first else { return }
            self.onOpen?(first)
        }
        meaningToggle.target = self
        meaningToggle.action = #selector(meaningToggled)
        meaningToggle.isHidden = true
        meaningLabel.isHidden = true
        ScribbleLabels.identify(assetsNotice, "aere.historyAssetsNotice")
        assetsNotice.setAccessibilityElement(true)
        assetsNotice.isHidden = true
        assetsButton = .make("Download language data", identifier: "aere.historyAssetsButton", target: self,
                             action: #selector(assetsClicked))
        assetsButton.isHidden = true
        [searchBox, clearButton, scrollView, emptyLabel, meaningToggle, meaningLabel, assetsNotice, assetsButton].forEach(addSubview)
        focus(searchBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var searchText: String { searchBox.field.stringValue }

    /// Starts a search for the field's text (the controller answers with `show(_:for:generation:)`).
    func requestSearch() {
        generation += 1
        onSearch?(searchText)
    }

    @objc func controlTextDidChange(_ obj: Notification) { requestSearch() }

    @objc private func clearClicked() { onClear?() }

    @objc private func meaningToggled() { requestSearch() }
    @objc private func assetsClicked() { onAssetsRequest?() }

    /// Shows or hides the "By meaning" switch (AI history search on, not incognito).
    func setMeaningAvailable(_ available: Bool) {
        meaningToggle.isHidden = !available
        meaningLabel.isHidden = !available
        if !available { showAssetsNotice(false) }
        needsLayout = true
    }

    func showAssetsNotice(_ shown: Bool) {
        guard assetsNotice.isHidden == shown else { return }
        assetsNotice.isHidden = !shown
        assetsButton.isHidden = !shown
        needsLayout = true
        superview?.needsLayout = true
    }

    /// Shows `entries` for `query`, unless a newer search started since `generation`.
    func show(_ entries: [HistoryHit], for query: String, generation: Int) {
        guard generation == self.generation else { return }
        self.entries = entries.filter { !deletedURLs.contains($0.url) }
        loadedQuery = query
        loadedGeneration = generation
        rebuild()
        if openFirstForGeneration == generation {
            openFirstForGeneration = nil
            if let first = self.entries.first { onOpen?(first) }
        }
    }

    /// Drops one page (after its × was pressed).
    func remove(_ hit: HistoryHit) {
        deletedURLs.insert(hit.url)
        entries.removeAll { $0.url == hit.url }
        rebuild()
    }

    // MARK: Rows

    /// "Today", "Yesterday", then "Monday 30 November" (with the year when it isn't this year).
    static func dayTitle(for date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "EEEEdMMMM" : "EEEEdMMMMyyyy")
        return formatter.string(from: date)
    }

    private func rebuild() {
        list.subviews.forEach { $0.removeFromSuperview() }
        rows = []
        dayHeaders = []
        let calendar = Calendar.current
        let reference = now()
        let time = DateFormatter()
        time.timeStyle = .short
        time.dateStyle = .none
        var currentDay: Date?
        for (index, hit) in entries.enumerated() {
            let day = calendar.startOfDay(for: hit.lastVisitAt)
            if day != currentDay {
                currentDay = day
                let title = Self.dayTitle(for: hit.lastVisitAt, now: reference, calendar: calendar)
                let header = ScribbleLabels.body(title, size: 11.5, swatch: .inkSecondary, weight: .semibold)
                ScribbleLabels.identify(header, "aere.historyDayHeader.\(dayHeaders.count)", label: title)
                header.setAccessibilityElement(true)
                header.setAccessibilityValue(title)
                dayHeaders.append(header)
                list.addSubview(header)
            }
            let host = URLDisplay.host(of: hit.url)
            let detail = host.isEmpty ? time.string(from: hit.lastVisitAt) : "\(host) · \(time.string(from: hit.lastVisitAt))"
            let row = HistoryRowView(index: index, hit: hit, detail: detail)
            row.onOpen = { [weak self] in self?.onOpen?(hit) }
            row.onDelete = { [weak self] in self?.onDelete?(hit) }
            rows.append(row)
            list.addSubview(row)
        }
        if entries.isEmpty, let loadedQuery {
            emptyLabel.stringValue = loadedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "No history yet. Pages you visit show up here."
                : "Nothing in your history matches “\(loadedQuery)”."
            emptyLabel.setAccessibilityValue(emptyLabel.stringValue)
        }
        emptyLabel.isHidden = !(entries.isEmpty && loadedQuery != nil)
        scrollView.isHidden = entries.isEmpty
        // The card's height follows its rows: re-place it in the overlay now, so the rows are where they are
        // drawn (and clickable) before the next display pass.
        needsLayout = true
        if let overlay = superview {
            overlay.needsLayout = true
            overlay.layoutSubtreeIfNeeded()
        }
    }

    private var listContentHeight: CGFloat {
        CGFloat(rows.count) * Self.rowHeight + CGFloat(dayHeaders.count) * Self.headerHeight
    }

    private let width: CGFloat = 500

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14 + 38 + 12
        if !meaningToggle.isHidden { h += 30 }
        if !assetsNotice.isHidden { h += 44 }
        h += entries.isEmpty ? 44 : min(listContentHeight, Self.maxListHeight)
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        let clear = clearButton.intrinsicContentSize
        clearButton.frame = NSRect(x: r.maxX - clear.width, y: r.minY + 2, width: clear.width, height: clear.height)
        searchBox.frame = NSRect(x: r.minX, y: r.minY, width: clearButton.frame.minX - 10 - r.minX, height: 38)
        var top = r.minY + 38 + 12
        if !meaningToggle.isHidden {
            meaningToggle.frame = NSRect(x: r.minX, y: top, width: 24, height: 24)
            meaningLabel.frame = NSRect(x: r.minX + 28, y: top + 3, width: 120, height: 18)
            top += 30
        }
        if !assetsNotice.isHidden {
            assetsNotice.frame = NSRect(x: r.minX, y: top, width: r.width, height: 16)
            let size = assetsButton.intrinsicContentSize
            assetsButton.frame = NSRect(x: r.minX, y: top + 18, width: size.width, height: 26)
            top += 44
        }
        emptyLabel.frame = NSRect(x: r.minX, y: top + 4, width: r.width, height: 36)
        scrollView.frame = NSRect(x: r.minX - 6, y: top, width: r.width + 12, height: max(0, r.maxY - top))
        let rowWidth = scrollView.contentSize.width
        list.frame = NSRect(x: 0, y: 0, width: rowWidth, height: max(listContentHeight, scrollView.contentSize.height))
        var y: CGFloat = 0
        var headerIndex = 0
        var currentDay: Date?
        let calendar = Calendar.current
        for (index, row) in rows.enumerated() {
            let day = calendar.startOfDay(for: entries[index].lastVisitAt)
            if day != currentDay, dayHeaders.indices.contains(headerIndex) {
                currentDay = day
                dayHeaders[headerIndex].frame = NSRect(x: 6, y: y + 8, width: rowWidth - 12, height: 16)
                headerIndex += 1
                y += Self.headerHeight
            }
            row.frame = NSRect(x: 0, y: y, width: rowWidth, height: Self.rowHeight)
            y += Self.rowHeight
        }
    }
}

/// One page in the History card: title, "host · time", an open button and a ×. Clicking anywhere else on the
/// row opens it too.
final class HistoryRowView: PressableRowView {
    let hit: HistoryHit
    let titleLabel: NSTextField
    let detailLabel: NSTextField
    let openButton: ScribbleIconButton
    let deleteButton: ScribbleIconButton
    var onOpen: (() -> Void)?
    var onDelete: (() -> Void)?

    init(index: Int, hit: HistoryHit, detail: String) {
        self.hit = hit
        let title = hit.title.isEmpty ? URLDisplay.host(of: hit.url) : hit.title
        titleLabel = ScribbleLabels.body(title.isEmpty ? hit.url.absoluteString : title, size: 13, swatch: .ink,
                                         weight: .medium)
        detailLabel = ScribbleLabels.body(detail, size: 11)
        openButton = ScribbleIconButton(glyph: .forward, identifier: "aere.historyOpenButton.\(index)", label: "Open")
        deleteButton = ScribbleIconButton(glyph: .close, identifier: "aere.historyDeleteButton.\(index)",
                                          label: "Delete from History")
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.historyRow.\(index)", label: titleLabel.stringValue)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(hit.url.absoluteString)
        toolTip = URLDisplay.withoutCredentials(hit.url).absoluteString
        openButton.target = self
        openButton.action = #selector(openClicked)
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.removesAtOnce = true
        [titleLabel, detailLabel, openButton, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The labels never take the click: anywhere but the two buttons is the row itself (one click opens the page,
    /// even while the window is inactive).
    override func passesClick(to view: NSView) -> Bool { view === openButton || view === deleteButton }

    @objc private func openClicked() { onOpen?() }
    @objc private func deleteClicked() { onDelete?() }

    override func activate(byPointer pointer: Bool) { onOpen?() }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        deleteButton.frame = NSRect(x: bounds.width - button - 4, y: (bounds.height - button) / 2, width: button,
                                    height: button)
        openButton.frame = NSRect(x: deleteButton.frame.minX - button, y: deleteButton.frame.minY, width: button,
                                  height: button)
        let textWidth = max(0, openButton.frame.minX - 8 - 10)
        titleLabel.frame = NSRect(x: 10, y: 5, width: textWidth, height: 18)
        detailLabel.frame = NSRect(x: 10, y: 23, width: textWidth, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: 8,
                                                seed: AereTheme.seed(for: identifier?.rawValue ?? "historyRow"),
                                                wobble: 0.5, outline: false).cgPath
        ctx.addPath(face)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
        ctx.fillPath()
    }
}

// MARK: - Clear browsing data

/// "Clear Browsing Data": how far back (`aere.clearDataRange`: Last Hour, Today, Today and Yesterday, All
/// History) and what (`aere.clearDataHistory`, `aere.clearDataSiteData`, `aere.clearDataCache`, all on). Clear
/// (`aere.clearDataConfirmButton`) is off while nothing is ticked. `aere.clearDataCard`.
final class ClearBrowsingDataCard: OverlayCardView {
    let rangePicker = ScribbleMenuButton(identifier: "aere.clearDataRange", title: "")
    let historyToggle = ScribbleToggle(identifier: "aere.clearDataHistory", label: "Browsing history", isOn: true)
    let siteDataToggle = ScribbleToggle(identifier: "aere.clearDataSiteData", label: "Cookies and site data", isOn: true)
    let cacheToggle = ScribbleToggle(identifier: "aere.clearDataCache", label: "Cached files", isOn: true)
    /// (M18) "Agent activity log", unticked by default; only while Settings ▸ Agents is on (`AgentDataHooks`).
    let agentActivityToggle = ScribbleToggle(identifier: "aere.clearData.agentActivity", label: "Agent activity log",
                                             isOn: false)
    /// The card shows the agent activity row.
    let showsAgentActivity: Bool
    /// Clear also empties the agents' activity log for the range.
    var clearsAgentActivity: Bool { showsAgentActivity && agentActivityToggle.isOn }
    private var toggles: [ScribbleToggle] {
        showsAgentActivity ? [historyToggle, siteDataToggle, cacheToggle, agentActivityToggle]
            : [historyToggle, siteDataToggle, cacheToggle]
    }
    private let rangeCaption = ScribbleLabels.body("Clear", size: 13, swatch: .ink, weight: .medium)
    private var toggleLabels: [(title: NSTextField, detail: NSTextField)] = []
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var clearButton: ScribbleNSButton!
    private(set) var range: Workspace.ClearRange = .lastHour
    /// True from Clear until the card goes away: nothing in it can be changed or pressed again.
    private(set) var isBusy = false

    /// Range, history, cookies and site data, cached files.
    var onClear: ((Workspace.ClearRange, Bool, Bool, Bool) -> Void)?

    /// `showsAgentActivity` nil = `AgentDataHooks.showsOption` (Settings ▸ Agents on).
    init(range: Workspace.ClearRange = .lastHour, showsAgentActivity: Bool? = nil) {
        self.range = range
        self.showsAgentActivity = showsAgentActivity ?? AgentDataHooks.showsOption
        super.init(identifier: "aere.clearDataCard", title: "Clear Browsing Data")
        rangePicker.menuProvider = { [weak self] in self?.rangeMenu() ?? NSMenu() }
        let texts = [("Browsing history", "Pages in History and the Command Bar"),
                     ("Cookies and site data", "Signs you out of most sites"),
                     ("Cached files", "Pages may load more slowly next time"),
                     ("Agent activity log", "What agents did in Aere (Settings ▸ Agents)")]
        for (toggle, text) in zip(toggles, texts) {
            toggle.target = self
            toggle.action = #selector(toggled)
            let title = ScribbleLabels.body(text.0, size: 13, swatch: .ink, weight: .medium)
            let detail = ScribbleLabels.body(text.1, size: 11)
            toggleLabels.append((title, detail))
            [toggle, title, detail].forEach(addSubview)
        }
        cancelButton = .make("Cancel", identifier: "aere.clearDataCancelButton", target: self,
                             action: #selector(cancelClicked))
        clearButton = .make("Clear", identifier: "aere.clearDataConfirmButton", style: .primary, target: self,
                            action: #selector(clearClicked))
        [rangeCaption, rangePicker, cancelButton, clearButton].forEach(addSubview)
        select(range)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func rangeMenu() -> NSMenu {
        let menu = NSMenu()
        for range in Workspace.ClearRange.allCases {
            menu.addAction(range.title, "aere.clearDataRange.\(range.rawValue)") { [weak self] in self?.select(range) }
            menu.items.last?.state = range == self.range ? .on : .off
        }
        return menu
    }

    func select(_ range: Workspace.ClearRange) {
        self.range = range
        rangePicker.title = "\(range.title) ▾"
        rangePicker.button.setAccessibilityValue(range.rawValue)
        needsLayout = true
    }

    @objc private func toggled() {
        clearButton.isEnabled = !isBusy && toggles.contains(where: \.isOn)
    }

    @objc private func cancelClicked() { onCancel?() }

    @objc private func clearClicked() {
        guard clearButton.isEnabled, !isBusy else { return }
        onClear?(range, historyToggle.isOn, siteDataToggle.isOn, cacheToggle.isOn)
    }

    /// While clearing: the buttons rest and Clear says so.
    func setBusy(_ busy: Bool) {
        isBusy = busy
        clearButton.title = busy ? "Clearing…" : "Clear"
        // The boxes and the range rest too: a box ticked mid-clear used to wake Clear up for a second run.
        toggles.forEach { $0.isEnabled = !busy }
        rangePicker.button.isEnabled = !busy
        toggled()
        cancelButton.isEnabled = !busy
        needsLayout = true
    }

    private let width: CGFloat = 360
    private let toggleRowHeight: CGFloat = 42

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h = 16 + titleLabel.fittingSize.height + 14 + 34 + 12 + CGFloat(toggles.count) * toggleRowHeight + 14 + 36 + Self.padding
            + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        let picker = rangePicker.intrinsicContentSize
        let captionHeight = rangeCaption.fittingSize.height
        rangeCaption.frame = NSRect(x: r.minX, y: y + (picker.height - captionHeight) / 2,
                                    width: rangeCaption.fittingSize.width, height: captionHeight)
        rangePicker.frame = NSRect(x: rangeCaption.frame.maxX + 10, y: y, width: picker.width, height: picker.height)
        y += 34 + 12
        for (toggle, labels) in zip(toggles, toggleLabels) {
            toggle.frame = NSRect(x: r.minX - 3, y: y + 2, width: 24, height: 24)
            labels.title.frame = NSRect(x: r.minX + 28, y: y + 3, width: r.width - 28, height: 18)
            labels.detail.frame = NSRect(x: r.minX + 28, y: y + 21, width: r.width - 28, height: 16)
            y += toggleRowHeight
        }
        y += 14
        let clear = clearButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        clearButton.frame = NSRect(x: r.maxX - clear.width, y: y, width: clear.width, height: clear.height)
        cancelButton.frame = NSRect(x: clearButton.frame.minX - 8 - cancel.width, y: y, width: cancel.width,
                                    height: cancel.height)
    }
}
