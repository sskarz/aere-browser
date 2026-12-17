//
//  ContentBlockingCard.swift
//  Aere Browser
//
//  (M6) The content-blocking card: blocking on/off for the current Space, and the custom rules (WebKit
//  content-blocker JSON) with a warning banner when they don't validate or compile — the built-in list keeps
//  working either way. The per-site switch lives in the site settings card.
//  (M9) Filter lists: runtime HTTPS filter lists (never bundled), per-list toggles, custom subscription URLs,
//  update status (rule count, last update, skipped filters), runtime protection summary, and "Update Now".
//  (2026-12-10 round 2) "Privacy Report…" (`aere.privacyReportButton`) opens the 30-day report card.
//

import AppKit
import Foundation

final class ContentBlockingCard: OverlayCardView {
    let settings: ContentBlockingSettings
    let services: WebContentServices
    let spaceID: UUID

    private let scrollView = NSScrollView()
    private let bodyView = FlippedView()

    let spaceToggle: ScribbleToggle
    private let spaceLabel: NSTextField
    private let builtInLabel = ScribbleLabels.body(
        "Built-in list: blocks /ads/, /trackers/ and /analytics/ requests and hides ad slots.", size: 11.5)

    // (2026-12-08) What was actually blocked on the page the focused tab shows.
    let blockedLabel = ScribbleLabels.body("", size: 12.5, swatch: .ink, weight: .semibold)
    let blockedHosts = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    // (Privacy round 2026-12-10) The cookie banner rejected / hidden on that page.
    let cookieBannerLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private var cookieObserver: UUID?
    /// (2026-12-10 round 2) Opens the 30-day Privacy Report (`PrivacyReport.perform(in:)`).
    private(set) var privacyReportButton: ScribbleNSButton!
    /// The tab whose count is shown; defaults to the window's selected tab (a test can replace it).
    var focusedTab: () -> WebKitTab? = { nil }
    private var refreshQueued = false
    private var blockedObserver: UUID?

    // Filter lists.
    let filterToggle: ScribbleToggle
    private let filterLabel = ScribbleLabels.body("Use extra ad and tracker lists", size: 13, swatch: .ink, weight: .medium)
    let filterStatus = ScribbleLabels.body("", size: 11.5)
    let runtimeStatus = ScribbleLabels.body("", size: 11.5, swatch: .ink, weight: .medium)
    private let filterNote = ScribbleLabels.body(
        // (Bundle fixes 2026-12-13) Plain words: no server or publisher names.
        "Downloaded only when switched on, from the public lists' publishers, and kept up to date automatically. "
            + "Never bundled with Aere.", size: 10.5)
    let filterBanner = ScribbleBanner(identifier: "aere.contentBlockerFilterListsBanner")
    // (2026-12-09) Generic element hiding (off by default: it slows every page; see ContentBlockingSettings.genericHidingKey).
    let genericToggle: ScribbleToggle
    private let genericLabel = ScribbleLabels.body("Hide ad boxes on every site", size: 12, swatch: .ink, weight: .medium)
    private let genericNote = ScribbleLabels.body(
        "Uses the lists' rules for all sites, not only the sites they name. Hides more empty ad boxes "
            + "but slows every page (about 9 % in Speedometer).", size: 10.5)
    private(set) var updateButton: ScribbleNSButton!

    // Per-list toggles.
    private let perListCaption = ScribbleLabels.body("Filter lists", size: 11, weight: .semibold)
    private(set) var perListRows: [FilterListRowView] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.contentBlocker.focusMark")
    private var renderedSourceIDs: [String] = []

    // Custom subscription URLs.
    private let customListCaption = ScribbleLabels.body("Subscribe to filter list (HTTPS URL)", size: 11, weight: .semibold)
    let customListBox = ScribbleFieldBox(identifier: "aere.contentBlockerCustomListURLInput",
                                         placeholder: "https://example.com/filters.txt")
    private(set) var addCustomListButton: ScribbleNSButton!
    let customListBanner = ScribbleBanner(identifier: "aere.contentBlockerCustomListBanner")

    // Custom WebKit content-blocker JSON rules.
    private let customCaption = ScribbleLabels.body("Custom rules (WebKit content-blocker JSON)", size: 11, weight: .semibold)
    let customBox = ScribbleCodeBox(identifier: "aere.contentBlockerCustomInput",
                                    placeholder: #"[{"trigger": {"url-filter": "/promo/"}, "action": {"type": "block"}}]"#)
    let errorBanner = ScribbleBanner(identifier: "aere.contentBlockerErrorBanner")
    private(set) var saveButton: ScribbleNSButton!

    init(settings: ContentBlockingSettings, services: WebContentServices, space: Space) {
        self.settings = settings
        self.services = services
        spaceID = space.id
        spaceToggle = ScribbleToggle(identifier: "aere.contentBlockerSpaceToggle",
                                     label: "Block ads and trackers in \(space.name)",
                                     isOn: settings.isEnabled(inSpace: space.id))
        spaceLabel = ScribbleLabels.body("Block ads and trackers in \(space.name)", size: 13, swatch: .ink, weight: .medium)
        filterToggle = ScribbleToggle(identifier: "aere.contentBlockerFilterListsToggle",
                                      label: "Use extra ad and tracker lists",
                                      isOn: settings.filterListsEnabled)
        genericToggle = ScribbleToggle(identifier: "aere.contentBlockerGenericHidingToggle",
                                       label: "Hide ad boxes on every site",
                                       isOn: settings.genericHidingEnabled)
        super.init(identifier: "aere.contentBlockingCard", title: "Content Blocking")
        focusedTab = { [weak self] in
            (self?.window?.windowController as? BrowserWindowController)?.selectedTab as? WebKitTab
        }
        ScribbleLabels.identify(blockedLabel, "aere.contentBlockerBlockedCount")
        ScribbleLabels.identify(blockedHosts, "aere.contentBlockerBlockedHosts")
        ScribbleLabels.identify(cookieBannerLabel, "aere.cookieBannersHandled")
        cookieBannerLabel.setAccessibilityElement(true)
        blockedLabel.setAccessibilityElement(true)
        blockedHosts.setAccessibilityElement(true)
        for label in [blockedLabel, blockedHosts, cookieBannerLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }

        scrollView.documentView = bodyView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        addSubview(scrollView)

        builtInLabel.lineBreakMode = .byWordWrapping
        builtInLabel.maximumNumberOfLines = 2

        spaceToggle.target = self
        spaceToggle.action = #selector(spaceToggled)

        filterToggle.target = self
        filterToggle.action = #selector(filterToggled)
        genericToggle.target = self
        genericToggle.action = #selector(genericToggled)
        ScribbleLabels.identify(genericNote, "aere.contentBlockerGenericHidingNote")
        genericNote.lineBreakMode = .byWordWrapping
        genericNote.maximumNumberOfLines = 3

        privacyReportButton = .make("Privacy Report…", identifier: "aere.privacyReportButton", target: self,
                                    action: #selector(privacyReportClicked))
        updateButton = .make("Update Now", identifier: "aere.contentBlockerFilterListsUpdateButton", target: self,
                             action: #selector(updateClicked))

        ScribbleLabels.identify(filterStatus, "aere.contentBlockerFilterListsStatus")
        ScribbleLabels.identify(runtimeStatus, "aere.contentBlockerRuntimeStatus")
        runtimeStatus.setAccessibilityElement(true)
        ScribbleLabels.identify(filterNote, "aere.contentBlockerFilterListsNote")
        for label in [filterStatus, runtimeStatus, filterNote] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 3
        }

        keyed.onEscape = { [weak self] in self?.onCancel?() }
        customListBox.field.delegate = self
        addCustomListButton = .make("Add List", identifier: "aere.contentBlockerCustomListAddButton", target: self,
                                    action: #selector(addCustomListClicked))
        onSubmit = { [weak self] in
            guard let self else { return }
            let trimmed = self.customListBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.addCustomListClicked()
        }

        customBox.text = settings.customRulesJSON
        saveButton = .make("Save Rules", identifier: "aere.contentBlockerSaveButton", style: .primary, target: self,
                           action: #selector(saveClicked))

        [spaceToggle, spaceLabel, builtInLabel, blockedLabel, blockedHosts, cookieBannerLabel, privacyReportButton,
         filterToggle, filterLabel, filterStatus, runtimeStatus, filterNote, updateButton,
         genericToggle, genericLabel, genericNote, filterBanner,
         perListCaption,
         customListCaption, customListBox, addCustomListButton, customListBanner,
         customCaption, customBox, errorBanner, saveButton].forEach(bodyView.addSubview)

        services.onBlockingRebuilt = { [weak self] in self?.showStatus() }
        blockedObserver = services.filterLists.blockedCounter.addObserver { [weak self] in self?.scheduleBlockedRefresh() }
        cookieObserver = services.cookieBanners.addObserver { [weak self] in self?.scheduleBlockedRefresh() }
        showStatus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refreshBlocked() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func overlayDidDismiss() {
        services.onBlockingRebuilt = nil
        services.filterLists.blockedCounter.removeObserver(blockedObserver)
        blockedObserver = nil
        services.cookieBanners.removeObserver(cookieObserver)
        cookieObserver = nil
    }

    /// Coalesces bursts of blocked loads into one label update.
    private func scheduleBlockedRefresh() {
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshBlocked()
        }
    }

    /// Updates the "blocked on this page" lines (never re-lays the card out: both lines are one fixed-height row).
    func refreshBlocked() {
        refreshQueued = false
        let counter = services.filterLists.blockedCounter
        guard let tab = focusedTab() else {
            blockedLabel.stringValue = "Open a page to see what is blocked."
            blockedLabel.setAccessibilityValue("")
            blockedHosts.stringValue = ""
            blockedHosts.isHidden = true
            cookieBannerLabel.stringValue = ""
            cookieBannerLabel.setAccessibilityValue("none")
            return
        }
        let cookies = services.cookieBanners.results(for: tab.id)
        cookieBannerLabel.stringValue = services.cookieBanners.summary(for: tab.id)
        cookieBannerLabel.setAccessibilityValue(cookies.first.map { $0.outcome.rawValue } ?? "none")
        let n = counter.count(for: tab.id)
        blockedLabel.setAccessibilityValue(String(n))
        if !BlockedContentCounter.isSupported {
            blockedLabel.stringValue = "Blocked count unavailable on this macOS."
        } else if !settings.isEnabled(inSpace: spaceID) && n == 0 {
            blockedLabel.stringValue = "Blocking is off here: 0 requests blocked."
        } else {
            blockedLabel.stringValue = "Blocked on this page: \(n.formatted()) \(n == 1 ? "request" : "requests")"
        }
        let hosts = counter.topHosts(for: tab.id)
        blockedHosts.stringValue = hosts.isEmpty ? "" : "Most: " + hosts.map { "\($0.host) (\($0.count))" }.joined(separator: ", ")
        blockedHosts.setAccessibilityValue(blockedHosts.stringValue)
        blockedHosts.isHidden = hosts.isEmpty
    }

    private func showStatus() {
        errorBanner.message = services.customRulesError
        let manager = services.filterLists
        filterToggle.isOn = settings.filterListsEnabled
        filterStatus.stringValue = Self.filterStatusText(manager: manager, services: services)
        filterStatus.setAccessibilityValue(manager.phase.rawValue)
        runtimeStatus.stringValue = Self.runtimeStatusText(manager: manager, services: services)
        runtimeStatus.setAccessibilityValue(runtimeStatus.stringValue)
        updateButton.isHidden = !manager.isEnabled
        genericToggle.isOn = settings.genericHidingEnabled
        for view in [genericToggle, genericLabel, genericNote] as [NSView] { view.isHidden = !manager.isEnabled }
        let problems = (services.filterListsError.map { [$0] } ?? []) + manager.errors
        filterBanner.message = manager.isEnabled && !problems.isEmpty ? problems.joined(separator: "\n") : nil
        syncPerListRows(manager: manager)
        refreshBlocked()
        relayout()
    }

    /// The card's size depends on its banners and rows: the overlay sizes it again now.
    private func relayout() {
        needsLayout = true
        bodyView.needsLayout = true
        if let overlay = superview {
            overlay.needsLayout = true
            overlay.layoutSubtreeIfNeeded()
        }
    }

    private func syncPerListRows(manager: FilterListManager) {
        let all = manager.allSources
        let ids = all.map(\.id)
        if ids != renderedSourceIDs {
            renderedSourceIDs = ids
            keyed.update {
                perListRows.forEach { $0.removeFromSuperview() }
                var customIndex = 0
                perListRows = all.map { source in
                    let row = FilterListRowView(source: source, customIndex: source.isCustom ? customIndex : nil)
                    if source.isCustom { customIndex += 1 }
                    connect(row, source)
                    bodyView.addSubview(row)
                    return row
                }
                return perListRows
            }
        }
        perListCaption.isHidden = all.isEmpty
        for (row, source) in zip(perListRows, all) {
            let isOn = settings.isSourceEnabled(source)
            let state = manager.isEnabled && isOn ? manager.states[source.url.absoluteString] : nil
            row.update(isOn: isOn, detail: Self.detailText(for: source, state: state))
        }
    }

    private func connect(_ row: FilterListRowView, _ source: FilterListManager.Source) {
        let id = source.id, url = source.url.absoluteString
        let turn = { [weak self] (on: Bool) in
            self?.settings.setSourceEnabled(on, id: id)
            self?.showStatus()
        }
        row.onToggle = turn
        row.onSpace = { [weak self] in self.map { turn(!$0.settings.isSourceEnabled(source)) } }
        if source.isCustom { row.onDelete = { [weak self] in self?.removeList(url, name: source.name) } }
        row.itemMenu = { [weak self] in
            let isOn = self?.settings.isSourceEnabled(source) == true
            return ItemMenu(
                own: [.action(.init("Use This List", "aere.menu.filterList.on", isOn: isOn) { turn(!isOn) })],
                // (The lists Aere comes with can only be switched off.)
                delete: source.isCustom ? [.init("Remove List", "aere.menu.filterList.remove") { self?.removeList(url, name: source.name) }] : [])
        }
    }

    /// At once, with Undo.
    private func removeList(_ url: String, name: String) {
        guard let removed = settings.removeCustomFilterListURL(url) else { return showStatus() }
        showStatus()
        ItemUndoToast.show("Removed the list \(name)", in: window, failure: "There is no room for another list") { [settings, weak window] in
            guard settings.putBack(removed) else { return false }
            ((window?.windowController as? BrowserWindowController)?.rootView.overlay?.card as? ContentBlockingCard)?.showStatus()
            return true
        }
    }

    static func detailText(for source: FilterListManager.Source, state: FilterListManager.ListState?) -> String {
        var parts: [String] = []
        if source.isCustom {
            parts.append("Custom")
        } else if !source.enabledByDefault {
            parts.append("Optional")
        } else if let interval = source.updateInterval, interval < FilterListManager.defaultUpdateInterval {
            let hours = max(1, Int(round(interval / 3600)))
            parts.append("\(hours)h")
        }
        if let state {
            if state.error != nil {
                parts.append("Error")
            } else if state.filters > 0 {
                let word = state.filters == 1 ? "filter" : "filters"
                parts.append("\(state.filters.formatted()) \(word)")
                if state.skipped > 0 { parts.append("\(state.skipped.formatted()) skipped") }
            }
            if state.error == nil, let fetched = state.fetchedAt {
                parts.append(fetched.formatted(.dateTime.month(.abbreviated).day()))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// The filter-list status line.
    static func filterStatusText(manager: FilterListManager, services: WebContentServices) -> String {
        guard manager.isEnabled else { return "Off. Nothing is downloaded until you switch this on." }
        if manager.allSources.isEmpty { return "No filter lists to download." }
        if manager.activeSources.isEmpty { return "All filter lists are turned off." }
        let active = services.activeFilterPlanVersion != 0 ? manager.plan : nil
        switch manager.phase {
        case .downloading where active == nil: return "Downloading the filter lists…"
        case .converting where active == nil: return "Converting the filter lists…"
        case .compiling where active == nil:
            return "Compiling \((manager.plan?.ruleCount ?? 0).formatted()) rules…"
        default: break
        }
        guard let plan = active ?? manager.plan, services.activeFilterPlanVersion != 0 else {
            return "The filter lists couldn't be downloaded."
        }
        var parts = ["\(plan.ruleCount.formatted()) rules from \(plan.filters.formatted()) filters"]
        if let updated = manager.lastUpdated {
            parts.append("updated \(updated.formatted(date: .abbreviated, time: .shortened))")
        }
        if plan.skipped > 0 { parts.append("\(plan.skipped.formatted()) skipped") }
        if [.downloading, .converting, .compiling].contains(manager.phase) { parts.append("updating…") }
        return parts.joined(separator: " · ")
    }

    static func runtimeStatusText(manager: FilterListManager, services: WebContentServices) -> String {
        guard manager.isEnabled, services.activeFilterPlanVersion != 0, let plan = manager.plan else {
            return "Starter protection active"
        }
        let lists = manager.activeLoadedSourceCount
        let scriptlets = plan.scriptlets.count
        let extCss = plan.extendedCss.count
        let params = plan.removeParamRules.count
        let shards = services.activeFilterShardCount
        return "\(lists) \(lists == 1 ? "list" : "lists") active · "
            + "\(scriptlets) \(scriptlets == 1 ? "scriptlet" : "scriptlets") · "
            + "\(extCss) extended CSS · "
            + "\(params) \(params == 1 ? "param cleaner" : "param cleaners") · "
            + "\(shards) \(shards == 1 ? "shard" : "shards") compiled"
    }

    @objc private func filterToggled() {
        settings.setFilterListsEnabled(filterToggle.isOn)
        showStatus()
    }

    @objc private func genericToggled() {
        settings.setGenericHidingEnabled(genericToggle.isOn)
        showStatus()
    }

    @objc private func privacyReportClicked() {
        guard let controller = window?.windowController as? BrowserWindowController else { return }
        PrivacyReport.perform(in: controller)
    }

    @objc private func updateClicked() {
        services.filterLists.checkForUpdates(force: true)
    }

    @objc private func spaceToggled() {
        settings.setEnabled(spaceToggle.isOn, inSpace: spaceID)
    }

    @objc private func addCustomListClicked() {
        switch settings.addCustomFilterListURL(customListBox.field.stringValue,
                                               existingBuiltInURLs: services.filterLists.sources.map(\.url)) {
        case .success:
            customListBox.field.stringValue = ""
            if let editor = customListBox.field.currentEditor() as? NSTextView {
                editor.string = ""
            }
            customListBanner.message = nil
            showStatus()
        case .failure(let error):
            customListBanner.message = error.localizedDescription
            relayout()
        }
    }

    @objc private func saveClicked() {
        settings.setCustomRules(customBox.text)
    }

    // MARK: Layout

    private let width: CGFloat = 480
    private let maxCardHeight: CGFloat = 648
    private let boxHeight: CGFloat = 104
    private let scrollHorizontalPad: CGFloat = 6

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let w = min(width, maxWidth)
        let contentWidth = w - 2 * Self.padding - AereTheme.shadowOffset - 2
        let bodyHeight = layoutBody(x: 0, width: contentWidth, apply: false)
        let desired = 16 + titleLabel.fittingSize.height + 14 + bodyHeight + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: w, height: min(desired, maxCardHeight))
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        scrollView.frame = NSRect(x: rect.minX - scrollHorizontalPad, y: rect.minY,
                                  width: rect.width + 2 * scrollHorizontalPad, height: max(0, rect.height))
        let viewportWidth = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : scrollView.frame.width
        let x = scrollHorizontalPad
        let contentWidth = max(120, viewportWidth - 2 * scrollHorizontalPad)

        let y = layoutBody(x: x, width: contentWidth, apply: true)
        bodyView.frame = NSRect(x: 0, y: 0, width: viewportWidth, height: max(y, scrollView.contentSize.height))
    }

    /// Lays the body out top to bottom from `x` in `contentWidth` and returns its height. With `apply` false it only
    /// measures (the card's preferred size), so the size and the layout can't disagree.
    private func layoutBody(x: CGFloat, width contentWidth: CGFloat, apply: Bool) -> CGFloat {
        func place(_ view: NSView, _ frame: NSRect) { if apply { view.frame = frame } }
        let indented = contentWidth - 28
        builtInLabel.preferredMaxLayoutWidth = contentWidth
        for label in [filterStatus, runtimeStatus, filterNote, genericNote] { label.preferredMaxLayoutWidth = indented }

        place(spaceToggle, NSRect(x: x - 3, y: 0, width: 24, height: 24))
        let labelHeight = spaceLabel.fittingSize.height
        place(spaceLabel, NSRect(x: x + 28, y: (24 - labelHeight) / 2, width: indented, height: labelHeight))
        var y: CGFloat = 28
        /// A full-width row of `view`'s fitting height, then `gap`.
        func row(_ view: NSView, x rowX: CGFloat, width: CGFloat, gap: CGFloat) {
            let height = view.fittingSize.height
            place(view, NSRect(x: rowX, y: y, width: width, height: height))
            y += height + gap
        }
        row(builtInLabel, x: x, width: contentWidth, gap: 6)
        row(blockedLabel, x: x, width: contentWidth, gap: 2)
        row(blockedHosts, x: x, width: contentWidth, gap: 2)
        row(cookieBannerLabel, x: x, width: contentWidth, gap: 6)
        let reportSize = privacyReportButton.intrinsicContentSize
        place(privacyReportButton, NSRect(x: x, y: y, width: reportSize.width, height: reportSize.height))
        y += reportSize.height + 10

        place(filterToggle, NSRect(x: x - 3, y: y, width: 24, height: 24))
        let filterLabelHeight = filterLabel.fittingSize.height
        place(filterLabel, NSRect(x: x + 28, y: y + (24 - filterLabelHeight) / 2, width: indented, height: filterLabelHeight))
        y += 24 + 4
        row(filterStatus, x: x + 28, width: indented, gap: 3)
        row(runtimeStatus, x: x + 28, width: indented, gap: 4)
        row(filterNote, x: x + 28, width: indented, gap: 0)
        if !updateButton.isHidden {
            let size = updateButton.intrinsicContentSize
            place(updateButton, NSRect(x: x + 28, y: y + 6, width: size.width, height: size.height))
            y += 6 + size.height
        }
        if !genericToggle.isHidden {
            y += 10
            place(genericToggle, NSRect(x: x + 25, y: y, width: 24, height: 24))
            let genericLabelHeight = genericLabel.fittingSize.height
            place(genericLabel, NSRect(x: x + 56, y: y + (24 - genericLabelHeight) / 2, width: indented - 28,
                                       height: genericLabelHeight))
            y += 24 + 2
            genericNote.preferredMaxLayoutWidth = indented - 28
            row(genericNote, x: x + 56, width: indented - 28, gap: 0)
        }
        let filterBannerHeight = filterBanner.height(forWidth: contentWidth)
        place(filterBanner, NSRect(x: x, y: y + 6, width: contentWidth, height: filterBannerHeight))
        if filterBannerHeight > 0 { y += 6 + filterBannerHeight }
        y += 12

        if !perListRows.isEmpty {
            place(perListCaption, NSRect(x: x, y: y, width: contentWidth, height: perListCaption.fittingSize.height))
            y += 18
            for listRow in perListRows {
                place(listRow, NSRect(x: x, y: y, width: contentWidth, height: FilterListRowView.height))
                y += FilterListRowView.height
            }
            y += 10
        }

        place(customListCaption, NSRect(x: x, y: y, width: contentWidth, height: customListCaption.fittingSize.height))
        y += 18
        let addSize = addCustomListButton.intrinsicContentSize
        let fieldWidth = max(120, contentWidth - addSize.width - 8)
        place(customListBox, NSRect(x: x, y: y, width: fieldWidth, height: 34))
        place(addCustomListButton, NSRect(x: x + fieldWidth + 8, y: y + (34 - addSize.height) / 2,
                                          width: addSize.width, height: addSize.height))
        y += 34 + 6
        let customBannerHeight = customListBanner.height(forWidth: contentWidth)
        place(customListBanner, NSRect(x: x, y: y, width: contentWidth, height: customBannerHeight))
        if customBannerHeight > 0 { y += customBannerHeight + 6 }
        y += 10

        place(customCaption, NSRect(x: x, y: y, width: contentWidth, height: customCaption.fittingSize.height))
        y += 18
        place(customBox, NSRect(x: x, y: y, width: contentWidth, height: boxHeight))
        y += boxHeight + 8
        let errorBannerHeight = errorBanner.height(forWidth: contentWidth)
        place(errorBanner, NSRect(x: x, y: y, width: contentWidth, height: errorBannerHeight))
        if errorBannerHeight > 0 { y += errorBannerHeight + 6 }
        let saveSize = saveButton.intrinsicContentSize
        place(saveButton, NSRect(x: x + contentWidth - saveSize.width, y: y, width: saveSize.width, height: saveSize.height))
        return y + saveSize.height + 6
    }
}

final class FilterListRowView: KeyedItemView {
    static let height: CGFloat = 28

    let toggle: ScribbleToggle
    private let nameLabel: NSTextField
    private let detailLabel: NSTextField
    private var removeButton: ScribbleIconButton?
    var onToggle: ((Bool) -> Void)?

    init(source: FilterListManager.Source, customIndex: Int?) {
        toggle = ScribbleToggle(identifier: "aere.contentBlockerListToggle.\(source.id)",
                                label: source.name,
                                isOn: source.enabledByDefault)
        nameLabel = ScribbleLabels.body(source.name, size: 12.5, swatch: .ink, weight: .medium)
        detailLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
        // (The focus line must not go from a list of your own to one of Aere's by itself.)
        super.init(itemID: source.id, kind: source.isCustom ? "custom" : "builtIn")
        ScribbleLabels.identify(self, "aere.contentBlockerList.\(source.id)", label: source.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        toggle.target = self
        toggle.action = #selector(toggled)
        detailLabel.alignment = .right
        addSubview(toggle)
        addSubview(nameLabel)
        addSubview(detailLabel)
        if let customIndex {
            let button = ScribbleIconButton(glyph: .close,
                                            identifier: "aere.contentBlockerCustomListRemove.\(customIndex)",
                                            label: "Remove \(source.name)")
            button.target = self
            button.action = #selector(removeClicked)
            button.removesAtOnce = true
            removeButton = button
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(isOn: Bool, detail: String) {
        toggle.isOn = isOn
        detailLabel.stringValue = detail
        detailLabel.isHidden = detail.isEmpty
        needsLayout = true
    }

    @objc private func toggled() { onToggle?(toggle.isOn) }
    @objc private func removeClicked() { onDelete?() }

    override func layout() {
        super.layout()
        toggle.frame = NSRect(x: -3, y: (bounds.height - 24) / 2, width: 24, height: 24)
        var rightEdge = bounds.width
        if let removeButton {
            let size: CGFloat = 24
            removeButton.frame = NSRect(x: bounds.width - size, y: (bounds.height - size) / 2, width: size, height: size)
            rightEdge = removeButton.frame.minX - 4
        }
        let detailWidth = detailLabel.isHidden ? 0 : min(200, detailLabel.fittingSize.width + 4)
        if detailWidth > 0 {
            let dh = detailLabel.fittingSize.height
            detailLabel.frame = NSRect(x: rightEdge - detailWidth, y: (bounds.height - dh) / 2,
                                       width: detailWidth, height: dh)
            rightEdge = detailLabel.frame.minX - 8
        }
        let nameX: CGFloat = 28
        let nh = nameLabel.fittingSize.height
        nameLabel.frame = NSRect(x: nameX, y: (bounds.height - nh) / 2,
                                 width: max(40, rightEdge - nameX), height: nh)
    }
}
