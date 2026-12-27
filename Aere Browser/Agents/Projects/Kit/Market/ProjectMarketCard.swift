//
//  ProjectMarketCard.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22, Sanskar's pick "Add once, for every agent"; its window since 2026-12-26) The agents' own
//  marketplaces as one: search and five kinds in the column at the left, and at the right a card for each plugin with its
//  marketplace's picture and words, and the marks of the agents that offer it. A card opens what is known of its plugin
//  (`ProjectPluginCard`), where it is added. At the foot of the column, for what isn't in any: a tool or a skill of the
//  person's own, and the marketplaces, to look in only one or to add another.
//

import AppKit
import Foundation

/// One plugin in the marketplace.
final class ProjectMarketItemView: PressableRowView {
    let listing: ProjectPluginListing
    var onOpen: (() -> Void)?
    private let picture: ProjectItemPictureView
    private let name = ScribbleLabels.body("", size: 14.5, swatch: .ink, weight: .semibold)
    private let summary = ScribbleLabels.body("", size: 13)
    private let logos: [AgentBrandLogoView]
    /// The marketplace of the person's own it is from: that one has no mark.
    private let from = ScribbleLabels.body("", size: 11.5)
    let isAdded: Bool

    static let height: CGFloat = 205
    private static let edge: CGFloat = 15

    init(listing: ProjectPluginListing, isAdded: Bool, identifier: String) {
        self.listing = listing
        self.isAdded = isAdded
        picture = ProjectItemPictureView(.plugin(name: listing.name, logo: listing.logo))
        var brands: [AgentBrandLogo] = []
        for market in listing.markets {
            if let brand = market.agent.flatMap(AgentBrandLogo.forAgent), !brands.contains(brand) { brands.append(brand) }
        }
        logos = brands.map { AgentBrandLogoView(logo: $0, size: 15) }
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: listing.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(isAdded ? "added" : "")
        setAccessibilityHelp("\(listing.summary) \(listing.from)")
        name.stringValue = listing.name
        name.lineBreakMode = .byTruncatingTail
        summary.stringValue = listing.summary
        summary.lineBreakMode = .byWordWrapping
        summary.maximumNumberOfLines = 3
        summary.cell?.wraps = true
        summary.cell?.truncatesLastVisibleLine = true
        from.stringValue = brands.isEmpty ? listing.markets.first?.name ?? "" : ""
        from.lineBreakMode = .byTruncatingMiddle
        for label in [name, summary, from] {
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        addSubview(picture)
        logos.forEach(addSubview)
        toolTip = [listing.summary, listing.from].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func activate(byPointer pointer: Bool) { onOpen?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func layout() {
        super.layout()
        let edge = Self.edge, width = bounds.width - 2 * edge
        picture.place(NSRect(x: edge, y: edge, width: 46, height: 46))
        name.frame = NSRect(x: edge - 2, y: 73, width: width + 4, height: 20)
        summary.frame = NSRect(x: edge - 2, y: 93, width: width + 4, height: 56)
        var x = edge
        for logo in logos {
            logo.frame = NSRect(x: x, y: bounds.height - edge - 15, width: 15, height: 15)
            x += 22
        }
        from.frame = NSRect(x: edge - 2, y: bounds.height - edge - 16, width: width + 4, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ScribbleFlat.fill(ctx, face, .settingsCard, dark: dark)
        ScribbleFlat.stroke(ctx, face, isHovering ? .ink : .settingsLine, width: ScribbleFlat.softLine, dark: dark)
        // (Drawn, not a button of its own: anywhere on the card opens the plugin, and there it is added.)
        let words = NSAttributedString(string: isAdded ? "Added" : "Add", attributes: [
            .font: AereTheme.nsBodyFont(size: 13, weight: .semibold), .foregroundColor: (isAdded ? AereTheme.Swatch.inkSecondary : .ink).resolved(dark: dark),
        ])
        let size = words.size(), right = bounds.width - Self.edge
        guard isAdded else {
            let chip = CGRect(x: right - size.width - 24, y: Self.edge, width: size.width + 24, height: 29)
            ScribbleFlat.fill(ctx, CGPath(roundedRect: chip, cornerWidth: 9, cornerHeight: 9, transform: nil), .settingsField, dark: dark)
            return words.draw(at: NSPoint(x: chip.minX + 12, y: chip.midY - size.height / 2))
        }
        let middle = Self.edge + 14.5, x = right - size.width - 17, check = CGMutablePath()
        check.addLines(between: [CGPoint(x: x, y: middle + 0.5), CGPoint(x: x + 3.8, y: middle + 4.5), CGPoint(x: x + 11, y: middle - 4.5)])
        ScribbleFlat.stroke(ctx, check, .inkSecondary, width: 1.8, dark: dark)
        words.draw(at: NSPoint(x: right - size.width, y: middle - size.height / 2))
    }
}

/// A quiet line at the foot of the column: something else to add, or where to look.
final class ProjectSideButton: SettingsSidebarButton {
    private let glyph: ScribbleGlyph
    var words: String {
        didSet {
            guard words != oldValue else { return }
            setAccessibilityLabel(words)
            needsDisplay = true
        }
    }

    init(_ words: String, glyph: ScribbleGlyph, identifier: String) {
        self.glyph = glyph
        self.words = words
        super.init(identifier: identifier, label: words)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        drawFace(ctx, dark: dark, radius: 9)
        ScribbleFlat.stroke(ctx, glyph.path(in: CGRect(x: 10, y: bounds.midY - 9, width: 18, height: 18), seed: AereTheme.seed(for: glyph.rawValue)),
                            .settingsInkSecondary, width: 1.3, dark: dark)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: words, attributes: [.font: AereTheme.nsBodyFont(size: 13, weight: .medium), .paragraphStyle: style,
                                                                  .foregroundColor: AereTheme.Swatch.settingsInkSecondary.resolved(dark: dark)])
        let height = ceil(text.size().height)
        text.draw(in: CGRect(x: 39, y: (bounds.midY - height / 2).rounded(), width: max(0, bounds.width - 45), height: height))
    }
}

final class ProjectMarketCard: ProjectPanelCard {
    static let step = 60

    let searchBox = ScribbleFieldBox(identifier: "aere.market.search", placeholder: "Search")
    private(set) var kindButtons: [SettingsTabButton] = []
    private(set) var items: [ProjectMarketItemView] = []
    let statusLabel = ScribbleLabels.body("", size: 12.5)
    let moreButton = ProjectTextLinkButton(title: "Show more", identifier: "aere.market.more")
    // The foot of the column
    let ownButton = ProjectSideButton("Your Own Tool…", glyph: .plug, identifier: "aere.market.ownTool")
    let skillButton = ProjectSideButton("Skill Folder…", glyph: .reader, identifier: "aere.market.ownSkill")
    let marketButton = ProjectSideButton("Marketplaces…", glyph: .store, identifier: "aere.market.filter")
    // "Another Marketplace…"
    let repoBox = ScribbleFieldBox(identifier: "aere.market.repo", placeholder: "A repository on GitHub, like owner/name")
    private(set) var repoAdd: ScribbleNSButton!
    private(set) var repoCancel: ScribbleNSButton!
    private let repoStatus = ScribbleLabels.body("", size: 12, swatch: .warningText)
    private(set) var isAddingMarket = false

    private let market: ProjectMarketplace
    private let isAdded: (ProjectPluginListing) -> Bool
    private(set) var filter = ProjectPluginCatalog.Filter.popular
    private(set) var picked: ProjectMarket?
    private var limit = ProjectMarketCard.step
    private var found: [ProjectPluginListing] = []
    private var search: Task<Void, Never>?
    private var adding: Task<Void, Never>?

    /// A card, and the marketplace that is picked.
    var onOpen: ((ProjectPluginListing, ProjectMarket?) -> Void)?
    var onOwnTool: (() -> Void)?
    var onOwnSkill: (() -> Void)?
    var popUpMenu: ((NSMenu, NSView) -> Void)?

    /// Where a person was, for when they come back from a plugin.
    struct Place {
        var typed = ""
        var filter = ProjectPluginCatalog.Filter.popular
        var picked: ProjectMarket?
        var limit = ProjectMarketCard.step
        var scrolled: CGFloat = 0
    }

    var place: Place {
        .init(typed: searchBox.field.stringValue, filter: filter, picked: picked, limit: limit, scrolled: scroll.contentView.bounds.minY)
    }

    private var scrollAfterShow: CGFloat?
    private var settling: InkSettle?

    /// `isAdded`: whether the project has it.
    init(project: String, market: ProjectMarketplace, place: Place = Place(), isAdded: @escaping (ProjectPluginListing) -> Bool) {
        self.market = market
        self.isAdded = isAdded
        super.init(identifier: "aere.market", label: "Marketplace for \(project)", title: "Marketplace")
        filter = place.filter
        picked = place.picked
        limit = place.limit
        scrollAfterShow = place.scrolled
        searchBox.field.stringValue = place.typed
        searchBox.field.delegate = self
        repoBox.field.delegate = self
        kindButtons = Self.kinds.enumerated().map { index, kind in
            let title = Self.title(of: kind)
            let button = SettingsTabButton(title: title, icon: Self.icon(of: kind), tile: .settingsTileInk, identifier: "aere.market.kind.\(title.lowercased())")
            button.target = self
            button.action = #selector(kindPressed(_:))
            button.onMove = { [weak self] step in self?.moveKind(from: index, by: step) }
            return button
        }
        for (button, action) in [(ownButton, #selector(ownPressed)), (skillButton, #selector(skillPressed)), (marketButton, #selector(marketPressed))] {
            button.target = self
            button.action = action
        }
        marketButton.setAccessibilityRole(.popUpButton)
        repoAdd = .flat("Add", identifier: "aere.market.repo.add", style: .primary, target: self, action: #selector(repoAddPressed))
        repoCancel = .flat("Cancel", identifier: "aere.market.repo.cancel", target: self, action: #selector(repoCancelPressed))
        for label in [statusLabel, repoStatus] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
            label.cell?.wraps = true
        }
        ScribbleLabels.identify(statusLabel, "aere.market.status")
        ScribbleLabels.identify(repoStatus, "aere.market.repo.status")
        document.addSubview(moreButton)
        moreButton.onPress = { [weak self] in
            guard let self else { return }
            self.limit += Self.step
            self.showItems()
        }
        // (Typed: without it Swift takes some of these for `Any`.)
        let parts: [NSView] = [searchBox, ownButton, skillButton, marketButton, statusLabel, repoBox, repoAdd, repoCancel, repoStatus]
        parts.forEach(addSubview)
        kindButtons.forEach(addSubview)
        onSubmit = { [weak self] in self?.submitted() }
        showForm(false)
        showFilter()
        refresh()
        focus(searchBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: The list

    /// The marketplaces said something new, or what is typed or picked changed.
    func refresh() {
        if let picked, !market.isLoading, !market.markets.contains(picked) { self.picked = nil }
        showFilter()
        search?.cancel()
        let cards = market.listings, typed = searchBox.field.stringValue, filter = filter, picked = picked
        // (Thousands of cards: not on the main thread.)
        search = Task { @MainActor [weak self] in
            let found = await AgentToolsFiles.offMain { ProjectPluginCatalog.found(cards, typed: typed, filter: filter, market: picked) }
            guard let self, !Task.isCancelled else { return }
            self.found = found
            self.showItems()
        }
    }

    private func showItems() {
        let shown = Array(found.prefix(limit)), added = Set(found.prefix(limit).filter(isAdded).map(\.id))
        let old = items.map { ($0, InkSettle.place(of: $0)) }
        // (One that stays keeps its view: it glides to its new place.)
        let known = Dictionary(items.map { ($0.listing.id, $0) }, uniquingKeysWith: { first, _ in first })
        items = shown.enumerated().map { index, listing in
            let identifier = "aere.market.item.\(index)", isAdded = added.contains(listing.id)
            if let item = known[listing.id], item.listing == listing, item.isAdded == isAdded {
                ScribbleLabels.identify(item, identifier, label: listing.name)
                return item
            }
            let item = ProjectMarketItemView(listing: listing, isAdded: isAdded, identifier: identifier)
            item.onOpen = { [weak self] in self?.onOpen?(listing, self?.picked) }
            document.addSubview(item, positioned: .below, relativeTo: moreButton)
            return item
        }
        let staying = Set(items.map(ObjectIdentifier.init))
        for (item, _) in old where !staying.contains(ObjectIdentifier(item)) { item.removeFromSuperview() }
        moreButton.isHidden = found.count <= limit
        let failed = market.failed.map(\.name)
        statusLabel.stringValue = if market.isLoading { market.listings.isEmpty ? "Reading your agents’ marketplaces…" : "Still reading some of the marketplaces…" }
            else if market.listings.isEmpty { "Aere couldn’t read the marketplaces. Check your connection, then open this again." }
            else if !failed.isEmpty { "Couldn’t read \(failed.formatted(.list(type: .and))) this time." }
            else if found.isEmpty { "Nothing here by that name." }
            else { "" }
        statusLabel.setAccessibilityLabel(statusLabel.stringValue)
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let place = scrollAfterShow, !items.isEmpty {
            scrollAfterShow = nil
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(place, max(0, document.frame.height - scroll.contentSize.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        settle(from: old)
    }

    /// Only the ones on screen: the others are where they belong already.
    private func settle(from old: [(ProjectMarketItemView, InkSettle.Place)]) {
        guard window != nil, let run = InkSettle(in: self) else { return }
        run.take(over: settling)
        let seen = scroll.documentVisibleRect, places = Dictionary(old.map { (ObjectIdentifier($0.0), $0.1) }, uniquingKeysWith: { first, _ in first })
        for item in items where item.frame.intersects(seen) {
            guard let place = places[ObjectIdentifier(item)] else {
                run.fadeIn(item)
                continue
            }
            if place.frame.origin != item.frame.origin { run.glide(item, from: place) }
        }
        settling = run
        run.start()
    }

    private func toTop() {
        limit = Self.step
        scrollAfterShow = 0
    }

    private static let kinds: [ProjectPluginCatalog.Filter] = [.popular] + ProjectPluginListing.Kind.allCases.map { .kind($0) }

    private static func title(of filter: ProjectPluginCatalog.Filter) -> String {
        switch filter {
        case .popular: "Popular"
        case .kind(let kind): kind.rawValue
        }
    }

    private static func icon(of filter: ProjectPluginCatalog.Filter) -> SettingsIcon {
        switch filter {
        case .popular: .star
        case .kind(.work): .briefcase
        case .kind(.design): .brush
        case .kind(.data): .chart
        case .kind(.coding): .code
        case .kind(.writing): .pen
        }
    }

    private func showFilter() {
        // (Typing looks through every kind: none is chosen then.)
        let isSearching = !searchBox.field.stringValue.isEmpty
        for (button, kind) in zip(kindButtons, Self.kinds) {
            button.isChosen = kind == filter && !isSearching
            button.setAccessibilityValue(button.isChosen ? "selected" : "")
        }
        marketButton.words = picked?.name ?? "Marketplaces…"
        marketButton.isChosen = picked != nil
    }

    @objc private func kindPressed(_ sender: SettingsTabButton) {
        guard let index = kindButtons.firstIndex(where: { $0 === sender }) else { return }
        filter = Self.kinds[index]
        // (So picking a kind means what was typed is done with.)
        searchBox.field.stringValue = ""
        toTop()
        refresh()
    }

    private func moveKind(from index: Int, by step: Int) {
        guard kindButtons.indices.contains(index + step) else { return }
        window?.makeFirstResponder(kindButtons[index + step])
        kindButtons[index + step].performClick(nil)
    }

    /// Where to look, and which there are.
    func marketMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func pick(_ market: ProjectMarket?, _ title: String, _ id: String) {
            menu.addAction(title, "aere.market.filter.\(id)") { [weak self] in
                self?.picked = market
                self?.toTop()
                self?.refresh()
            }
            menu.items.last?.state = picked == market ? .on : .off
        }
        pick(nil, "All Marketplaces", "all")
        for market in market.markets { pick(market, market.name, market.rawValue) }
        let own = ProjectMarketplace.added
        if !own.isEmpty {
            menu.addItem(.separator())
            for repo in own {
                menu.addAction("Remove \(repo)", "aere.market.filter.remove.\(repo)") { [weak self] in self?.removeMarket(repo) }
            }
        }
        menu.addItem(.separator())
        menu.addAction("Another Marketplace…", "aere.market.another") { [weak self] in self?.anotherPressed() }
        return menu
    }

    /// At once: its name is all there is to type again. What projects have from it stays theirs.
    private func removeMarket(_ repo: String) {
        guard let undo = market.remove(repo) else { return }
        if picked == .repo(repo) { picked = nil }
        // (It works with this card closed, too.)
        ItemUndoToast.show("Removed the marketplace \(repo)", in: window, undo: undo)
    }

    // MARK: Your own

    @objc private func ownPressed() { onOwnTool?() }
    @objc private func skillPressed() { onOwnSkill?() }
    @objc private func marketPressed() { popUpMenu?(marketMenu(), marketButton) }
    private func anotherPressed() {
        showForm(true)
        focus(repoBox.field)
    }

    @objc private func repoCancelPressed() { _ = leaveForm() }

    override func leaveForm() -> Bool {
        guard isAddingMarket else { return false }
        adding?.cancel()
        showForm(false)
        focus(searchBox.field)
        return true
    }

    private func showForm(_ isShown: Bool) {
        isAddingMarket = isShown
        [repoBox, repoAdd, repoCancel, repoStatus].forEach { $0?.isHidden = !isShown }
        repoBox.field.stringValue = ""
        repoBox.field.isEditable = true
        repoAdd.isEnabled = true
        say("")
    }

    private func say(_ text: String, isProblem: Bool = false) {
        repoStatus.stringValue = text
        repoStatus.textColor = (isProblem ? AereTheme.Swatch.warningText : .inkSecondary).nsColor
        repoStatus.setAccessibilityLabel(text)
        needsLayout = true
    }

    @objc private func repoAddPressed() {
        guard isAddingMarket, repoAdd.isEnabled else { return }
        let typed = repoBox.field.stringValue
        repoAdd.isEnabled = false
        repoBox.field.isEditable = false
        say("Reading it…")
        adding = Task { @MainActor [weak self] in
            guard let market = self?.market else { return }
            let why = await market.add(typed)
            guard let self, !Task.isCancelled else { return }
            if let why {
                self.repoAdd.isEnabled = true
                self.repoBox.field.isEditable = true
                return self.say(why, isProblem: true)
            }
            self.showForm(false)
            // Its plugins, straight away.
            self.picked = ProjectPluginSource.repo(typed).map { .repo($0) }
            self.searchBox.field.stringValue = ""
            self.filter = .popular
            self.toTop()
            self.refresh()
        }
    }

    private func submitted() {
        if isAddingMarket { return repoAddPressed() }
        // The first of what was typed, not of what was there before it.
        let typed = searchBox.field.stringValue
        guard !typed.isEmpty, let search else { return }
        Task { @MainActor [weak self] in
            await search.value
            guard let self, !search.isCancelled, self.window != nil, self.searchBox.field.stringValue == typed else { return }
            self.items.first?.onOpen?()
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === searchBox.field else { return }
        toTop()
        refresh()
    }

    override func overlayDidDismiss() {
        search?.cancel()
        adding?.cancel()
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        layoutTitle(beside: [])
        // The column
        let side = sideRect, inset = Self.inset, x = side.minX + inset, width = side.width - 2 * inset, row = SettingsTabButton.rowHeight
        searchBox.frame = NSRect(x: x, y: side.minY + 15, width: width, height: 38)
        var y = side.minY + 66
        for button in kindButtons {
            button.frame = NSRect(x: x, y: y, width: width, height: row)
            y += row + 1
        }
        let foot = [ownButton, skillButton, marketButton]
        y = max(y + 8, side.maxY - inset - CGFloat(foot.count) * (row + 1))
        for button in foot {
            button.frame = NSRect(x: x, y: y, width: width, height: row)
            y += row + 1
        }
        // The page
        let page = pageRect, left = page.minX + SettingsMetrics.inset, wide = max(0, page.width - 2 * SettingsMetrics.inset)
        y = page.minY + 60
        if isAddingMarket {
            let add = repoAdd.intrinsicContentSize, cancel = repoCancel.intrinsicContentSize
            repoAdd.frame = NSRect(x: left + wide - add.width, y: y + (38 - add.height) / 2, width: add.width, height: add.height)
            repoCancel.frame = NSRect(x: repoAdd.frame.minX - 8 - cancel.width, y: y + (38 - cancel.height) / 2, width: cancel.width, height: cancel.height)
            repoBox.frame = NSRect(x: left, y: y, width: max(0, repoCancel.frame.minX - 10 - left), height: 38)
            y += 44
            repoStatus.frame = NSRect(x: left, y: y, width: wide, height: repoStatus.stringValue.isEmpty ? 0 : height(of: repoStatus, wide))
            y += repoStatus.frame.height + 8
        }
        statusLabel.frame = NSRect(x: left, y: y, width: wide, height: statusLabel.stringValue.isEmpty ? 0 : height(of: statusLabel, wide))
        if !statusLabel.stringValue.isEmpty { y += statusLabel.frame.height + 8 }
        scroll.frame = NSRect(x: page.minX, y: y, width: page.width, height: max(0, page.maxY - y - 4))
        layoutItems()
    }

    private func height(of label: NSTextField, _ width: CGFloat) -> CGFloat { min(36, ceil(label.sizeThatFits(NSSize(width: width, height: 60)).height)) }

    private func layoutItems() {
        let edge = SettingsMetrics.inset, width = scroll.contentSize.width - 2 * edge, gap: CGFloat = 12, step = ProjectMarketItemView.height + gap
        let columns = max(1, Int((width + gap) / (184 + gap))), side = floor((width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        for (index, item) in items.enumerated() {
            item.frame = NSRect(x: edge + CGFloat(index % columns) * (side + gap), y: 4 + CGFloat(index / columns) * step, width: side, height: ProjectMarketItemView.height)
        }
        var bottom = 4 + CGFloat((items.count + columns - 1) / columns) * step + 8
        if !moreButton.isHidden {
            moreButton.frame = NSRect(x: edge + (width - moreButton.preferredWidth) / 2, y: bottom - 6, width: moreButton.preferredWidth, height: 24)
            bottom += 32
        }
        document.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(bottom, scroll.contentSize.height))
    }
}
