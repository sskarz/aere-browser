//
//  ProjectMarketCard.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22, Sanskar's pick "Add once, for every agent") "Add to <project>": the agents' own
//  marketplaces as one, with search, five kinds and a filter by marketplace. A card opens what is known of its plugin
//  (`ProjectPluginCard`), where it is added. Under them, for what isn't in any: a tool or a skill of the person's own, and
//  another marketplace.
//

import AppKit
import Foundation

/// One plugin in the marketplace.
final class ProjectMarketItemView: PressableRowView {
    let listing: ProjectPluginListing
    var onOpen: (() -> Void)?
    private let name = ScribbleLabels.body("", size: 14, swatch: .ink, weight: .semibold)
    private let maker = ScribbleLabels.body("", size: 11.5)
    private let summary = ScribbleLabels.body("", size: 12.5, swatch: .ink)
    private let from = ScribbleLabels.body("", size: 11)
    private let isAdded: Bool

    static let height: CGFloat = 132

    init(listing: ProjectPluginListing, isAdded: Bool, identifier: String) {
        self.listing = listing
        self.isAdded = isAdded
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: listing.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(isAdded ? "added" : "")
        setAccessibilityHelp(listing.summary)
        name.stringValue = listing.name
        maker.stringValue = isAdded ? "Added to this project" : listing.maker.map { "By \($0)" } ?? listing.kind?.rawValue ?? ""
        if isAdded { maker.textColor = AereTheme.Swatch.ink.nsColor }
        summary.stringValue = listing.summary
        summary.lineBreakMode = .byWordWrapping
        summary.maximumNumberOfLines = 3
        summary.cell?.wraps = true
        summary.cell?.truncatesLastVisibleLine = true
        from.stringValue = listing.from
        for label in [name, maker, summary, from] {
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        toolTip = listing.summary
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func activate(byPointer pointer: Bool) { onOpen?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func layout() {
        super.layout()
        let width = bounds.width - 24
        name.frame = NSRect(x: 54, y: 12, width: width - 42, height: 18)
        maker.frame = NSRect(x: 54, y: 30, width: width - 42, height: 15)
        summary.frame = NSRect(x: 12, y: 54, width: width, height: 50)
        from.frame = NSRect(x: 12, y: bounds.height - 24, width: width, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1), seed: AereTheme.seed(for: listing.id), dark: dark, radius: 10, offset: 0,
                                     face: isHovering ? .paper : .card, lineWidth: isHovering ? 1.6 : AereTheme.hairline, wobble: 0.4)
        ProjectPluginPicture.draw(ctx, listing.name, logo: listing.logo, in: NSRect(x: 12, y: 12, width: 32, height: 32), dark: dark)
    }
}

/// A plugin's picture: its marketplace's, when that is on this Mac, else its first letter.
@MainActor
enum ProjectPluginPicture {
    private static var kept: [String: NSImage] = [:]

    static func draw(_ ctx: CGContext, _ name: String, logo: String?, in rect: NSRect, dark: Bool) {
        if let logo, let image = image(logo) {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        ScribbleCardPainter.drawCard(ctx, rect: rect, seed: AereTheme.seed(for: name), dark: dark, radius: 8, offset: 0, face: .paper,
                                     lineWidth: AereTheme.hairline, wobble: 0.4)
        let letter = NSAttributedString(string: String(name.prefix(1)).uppercased(), attributes: [
            .font: AereTheme.nsTitleFont(size: rect.height * 0.5, weight: .bold), .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ])
        let size = letter.size()
        letter.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    private static func image(_ path: String) -> NSImage? {
        if let image = kept[path] { return image }
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber, size.intValue < 2_000_000,
              let image = NSImage(contentsOfFile: path), image.isValid else { return nil }
        if kept.count > 200 { kept = [:] }
        kept[path] = image
        return image
    }
}

final class ProjectMarketCard: OverlayCardView {
    static let step = 60

    let searchBox = ScribbleFieldBox(identifier: "aere.market.search", placeholder: "Search")
    private let subtitle = ScribbleLabels.body("Tools and skills from your agents’ own marketplaces. Only this project’s chats will have what you add.", size: 12.5)
    private(set) var kindButtons: [ScribbleNSButton] = []
    let marketButton = ScribbleMenuButton(identifier: "aere.market.filter", title: "All marketplaces ▾")
    private let listScroll = NSScrollView()
    private let document = FlippedView()
    private(set) var items: [ProjectMarketItemView] = []
    let statusLabel = ScribbleLabels.body("", size: 12.5)
    let moreButton = ProjectTextLinkButton(title: "Show more", identifier: "aere.market.more")
    private let footHint = ScribbleLabels.body("Not here? Add your own.", size: 12.5)
    private(set) var ownButton: ScribbleNSButton!
    private(set) var skillButton: ScribbleNSButton!
    private(set) var anotherButton: ScribbleNSButton!
    private(set) var closeButton: ScribbleIconButton!
    // "Another marketplace…"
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

    /// Where a person was, for when they come back from a plugin.
    struct Place {
        var typed = ""
        var filter = ProjectPluginCatalog.Filter.popular
        var picked: ProjectMarket?
        var limit = ProjectMarketCard.step
        var scrolled: CGFloat = 0
    }

    var place: Place {
        .init(typed: searchBox.field.stringValue, filter: filter, picked: picked, limit: limit, scrolled: listScroll.contentView.bounds.minY)
    }

    private var scrollAfterShow: CGFloat?

    /// `isAdded`: whether the project has it.
    init(project: String, market: ProjectMarketplace, place: Place = Place(), isAdded: @escaping (ProjectPluginListing) -> Bool) {
        self.market = market
        self.isAdded = isAdded
        super.init(identifier: "aere.market", title: "Add to \(project)")
        titleLabel.lineBreakMode = .byTruncatingTail
        filter = place.filter
        picked = place.picked
        limit = place.limit
        scrollAfterShow = place.scrolled
        searchBox.field.stringValue = place.typed
        searchBox.field.delegate = self
        repoBox.field.delegate = self
        let kinds = [("Popular", "popular")] + ProjectPluginListing.Kind.allCases.map { ($0.rawValue, $0.rawValue.lowercased()) }
        kindButtons = kinds.map { title, slug in
            let button = ScribbleNSButton.make(title, identifier: "aere.market.kind.\(slug)", target: self, action: #selector(kindPressed(_:)))
            button.look = .flat
            return button
        }
        marketButton.menuProvider = { [weak self] in self?.marketMenu() ?? NSMenu() }
        ownButton = .make("Your Own Tool…", identifier: "aere.market.ownTool", target: self, action: #selector(ownPressed))
        skillButton = .make("Skill Folder…", identifier: "aere.market.ownSkill", target: self, action: #selector(skillPressed))
        anotherButton = .make("Another Marketplace…", identifier: "aere.market.another", target: self, action: #selector(anotherPressed))
        repoAdd = .make("Add", identifier: "aere.market.repo.add", style: .primary, target: self, action: #selector(repoAddPressed))
        repoCancel = .make("Cancel", identifier: "aere.market.repo.cancel", target: self, action: #selector(repoCancelPressed))
        closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.market.close", label: "Close")
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        subtitle.lineBreakMode = .byTruncatingTail
        for label in [statusLabel, repoStatus] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
            label.cell?.wraps = true
        }
        ScribbleLabels.identify(statusLabel, "aere.market.status")
        ScribbleLabels.identify(repoStatus, "aere.market.repo.status")
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.scrollerStyle = .overlay
        listScroll.documentView = document
        document.addSubview(moreButton)
        moreButton.onPress = { [weak self] in
            guard let self else { return }
            self.limit += Self.step
            self.showItems()
        }
        // (Typed: without it Swift takes some of these for `Any`.)
        let parts: [NSView] = [searchBox, subtitle, marketButton, statusLabel, listScroll, footHint, ownButton, skillButton, anotherButton, repoBox,
                               repoAdd, repoCancel, repoStatus, closeButton]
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
        if items.map(\.listing) != shown || items.map({ $0.accessibilityValue() as? String == "added" }) != shown.map({ added.contains($0.id) }) {
            items.forEach { $0.removeFromSuperview() }
            items = shown.enumerated().map { index, listing in
                let item = ProjectMarketItemView(listing: listing, isAdded: added.contains(listing.id), identifier: "aere.market.item.\(index)")
                item.onOpen = { [weak self] in self?.onOpen?(listing, self?.picked) }
                document.addSubview(item, positioned: .below, relativeTo: moreButton)
                return item
            }
        }
        moreButton.isHidden = found.count <= limit
        let failed = market.failed.map(\.name)
        statusLabel.stringValue = if market.isLoading { market.listings.isEmpty ? "Reading your agents’ marketplaces…" : "Still reading some of the marketplaces…" }
            else if market.listings.isEmpty { "Aere couldn’t read the marketplaces. Check your connection, then open this again." }
            else if !failed.isEmpty { "Couldn’t read \(failed.joined(separator: ", ")) this time." }
            else if found.isEmpty { "Nothing here by that name." }
            else { "" }
        statusLabel.setAccessibilityLabel(statusLabel.stringValue)
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let place = scrollAfterShow, !items.isEmpty {
            scrollAfterShow = nil
            listScroll.contentView.scroll(to: NSPoint(x: 0, y: min(place, max(0, document.frame.height - listScroll.contentSize.height))))
            listScroll.reflectScrolledClipView(listScroll.contentView)
        }
    }

    private func toTop() {
        limit = Self.step
        scrollAfterShow = 0
    }

    private func showFilter() {
        let chosen: String = switch filter {
        case .popular: "Popular"
        case .kind(let kind): kind.rawValue
        }
        for button in kindButtons {
            button.style = button.title == chosen ? .primary : .secondary
            button.setAccessibilityValue(button.title == chosen ? "selected" : "")
        }
        marketButton.title = "\(picked?.name ?? "All marketplaces") ▾"
    }

    @objc private func kindPressed(_ sender: ScribbleNSButton) {
        filter = ProjectPluginListing.Kind(rawValue: sender.title).map { .kind($0) } ?? .popular
        // (Typing looks through every kind, so picking one means what was typed is done with.)
        searchBox.field.stringValue = ""
        toTop()
        refresh()
    }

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
    @objc private func closePressed() { onCancel?() }
    @objc private func anotherPressed() {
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
        [footHint, ownButton, skillButton, anotherButton].forEach { $0?.isHidden = isShown }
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

    override func preferredSize(maxWidth: CGFloat) -> NSSize { NSSize(width: min(980, maxWidth), height: 760) }

    override func layout() {
        super.layout()
        let r = contentRect
        closeButton.frame = NSRect(x: r.maxX - 22, y: faceRect.minY + 14, width: 26, height: 26)
        titleLabel.frame.size.width = min(titleLabel.frame.width, r.width - 40)
        var y = r.minY - 4
        subtitle.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
        y += 28
        searchBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
        y += 48
        let menu = min(marketButton.intrinsicContentSize.width, 220), height = marketButton.intrinsicContentSize.height
        marketButton.frame = NSRect(x: r.maxX - menu, y: y, width: menu, height: height)
        // (A narrow window has no room for all of them beside the menu: the others go under it.)
        var x = r.minX, end = r.maxX - menu - 8
        for button in kindButtons {
            let size = button.intrinsicContentSize
            if x > r.minX, x + size.width > end {
                x = r.minX
                end = r.maxX
                y += height + 6
            }
            button.frame = NSRect(x: x, y: y + (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + 6
        }
        y += height + 10
        if !statusLabel.stringValue.isEmpty {
            let height = min(36, ceil(statusLabel.sizeThatFits(NSSize(width: r.width, height: 60)).height))
            statusLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: height)
            y += height + 6
        } else {
            statusLabel.frame = .zero
        }
        let foot = r.maxY - 40
        listScroll.frame = NSRect(x: r.minX, y: y, width: r.width, height: max(60, foot - 14 - y))
        layoutItems()
        if isAddingMarket {
            let add = repoAdd.intrinsicContentSize, cancel = repoCancel.intrinsicContentSize
            repoAdd.frame = NSRect(x: r.maxX - add.width, y: foot, width: add.width, height: add.height)
            repoCancel.frame = NSRect(x: repoAdd.frame.minX - 8 - cancel.width, y: foot, width: cancel.width, height: cancel.height)
            let left = repoCancel.frame.minX - 12 - r.minX
            repoBox.frame = NSRect(x: r.minX, y: foot, width: repoStatus.stringValue.isEmpty ? left : left * 0.5, height: 38)
            repoStatus.frame = NSRect(x: repoBox.frame.maxX + 10, y: foot + 2, width: max(0, r.minX + left - repoBox.frame.maxX - 10), height: 34)
        } else {
            var right = r.maxX
            for button in [anotherButton, skillButton, ownButton] as [ScribbleNSButton] {
                let size = button.intrinsicContentSize
                button.frame = NSRect(x: right - size.width, y: foot, width: size.width, height: size.height)
                right -= size.width + 8
            }
            footHint.isHidden = right - r.minX < 150
            footHint.frame = NSRect(x: r.minX, y: foot + 9, width: max(0, right - r.minX - 8), height: 18)
        }
    }

    private func layoutItems() {
        let width = listScroll.contentSize.width - 4, gap: CGFloat = 10
        let columns = max(1, Int((width + gap) / (260 + gap))), side = floor((width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        for (index, item) in items.enumerated() {
            item.frame = NSRect(x: CGFloat(index % columns) * (side + gap), y: CGFloat(index / columns) * (ProjectMarketItemView.height + gap), width: side,
                                height: ProjectMarketItemView.height)
        }
        var bottom = CGFloat((items.count + columns - 1) / columns) * (ProjectMarketItemView.height + gap)
        if !moreButton.isHidden {
            moreButton.frame = NSRect(x: (width - moreButton.preferredWidth) / 2, y: bottom, width: moreButton.preferredWidth, height: 24)
            bottom += 30
        }
        document.frame = NSRect(x: 0, y: 0, width: listScroll.contentSize.width, height: max(bottom, listScroll.contentSize.height))
    }
}
