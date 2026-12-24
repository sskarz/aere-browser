//
//  FavoritePreview.swift
//  Aere Browser
//
//  (2026-12-10) Hover a Favorite tile and a card shows what is in that tab: the page's title, its host and a picture
//  of the page as it was. The picture is a snapshot of the tab's EXISTING web view: hovering never wakes, loads or
//  navigates anything. A tab that is not loaded (hibernated, or not woken since launch) shows a "Not loaded"
//  placeholder; a loaded tab that has not been in front since its last load shows "No preview yet".
//
//  Where the pictures come from: the web view of the tab in front is snapshotted while the pointer rests on its tile,
//  and the tab leaving the front is snapshotted as it leaves (`captureOutgoing`; only Favorites, only if loaded). They
//  are kept in memory per window, at most 12 (least recently used out), 240 pt wide. Nothing is written to disk, and
//  an incognito window's pictures die with the window. The card follows the tooltip rule: it appears after a short
//  rest (0.35 s; at once when another tile's card was just showing), and goes on leaving the tile, pressing it,
//  resigning key, a Space switch, a sidebar rebuild that removes the tile, or the window closing.
//

import AppKit
import SwiftUI
import WebKit

/// The card: `aere.favoritePreviewCard`; value "snapshot", "not-loaded" or "no-preview".
final class FavoritePreviewCardView: TransientCardView {
    static let identifier = "aere.favoritePreviewCard"
    static let imageSize = NSSize(width: 216, height: 132)
    static let size = NSSize(width: 240 + AereTheme.compactShadowOffset, height: 200 + AereTheme.compactShadowOffset)

    private let titleLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private let hostLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private let placeholderLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private(set) var image: NSImage?
    private(set) var itemID: UUID?

    init() {
        super.init(identifier: Self.identifier, label: "Preview")
        titleLabel.lineBreakMode = .byTruncatingTail
        hostLabel.lineBreakMode = .byTruncatingMiddle
        placeholderLabel.alignment = .center
        [titleLabel, hostLabel, placeholderLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var titleText: String { titleLabel.stringValue }
    var hostText: String { hostLabel.stringValue }
    var placeholderText: String { placeholderLabel.stringValue }
    var hasSnapshot: Bool { image != nil }

    func configure(itemID: UUID, title: String, host: String, image: NSImage?, placeholder: String) {
        self.itemID = itemID
        // One line, bounded: a page title is untrusted text.
        let line = String(title.prefix(200)).replacingOccurrences(of: "\n", with: " ")
        titleLabel.stringValue = line
        hostLabel.stringValue = host
        self.image = image
        placeholderLabel.stringValue = image == nil ? placeholder : ""
        placeholderLabel.isHidden = image != nil
        setAccessibilityLabel(line)
        setAccessibilityValue(image != nil ? "snapshot" : (placeholder == "Not loaded" ? "not-loaded" : "no-preview"))
        needsLayout = true
        needsDisplay = true
    }

    /// A snapshot arrived for the page this card shows.
    func setImage(_ image: NSImage) {
        self.image = image
        placeholderLabel.stringValue = ""
        placeholderLabel.isHidden = true
        setAccessibilityValue("snapshot")
        needsDisplay = true
    }

    private var imageRect: NSRect {
        NSRect(x: 12, y: 54, width: Self.imageSize.width, height: Self.imageSize.height)
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let width = bounds.width - off - 24
        titleLabel.frame = NSRect(x: 12, y: 10, width: width, height: titleLabel.fittingSize.height)
        hostLabel.frame = NSRect(x: 12, y: 30, width: width, height: hostLabel.fittingSize.height)
        placeholderLabel.frame = NSRect(x: imageRect.minX + 8, y: imageRect.midY - 9, width: imageRect.width - 16, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let (ctx, _, dark) = drawCardFace(seed: "favoritePreview", radius: AereTheme.cornerRadius) else { return }
        let rect = imageRect
        let outline = ScribblePen.roughRoundedRect(rect, radius: 6, seed: AereTheme.seed(for: "favoritePreviewImage"), wobble: 0.4, outline: true).cgPath
        if let image {
            ctx.saveGState()
            ctx.addPath(ScribblePen.roughRoundedRect(rect, radius: 6, seed: AereTheme.seed(for: "favoritePreviewImage"), wobble: 0.4, outline: false).cgPath)
            ctx.clip()
            // Fit the picture's width; keep its top (the page's top is what identifies it).
            let scale = rect.width / max(1, image.size.width)
            let height = image.size.height * scale
            image.draw(in: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: height), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            ctx.restoreGState()
        } else {
            ctx.addPath(ScribblePen.roughRoundedRect(rect, radius: 6, seed: AereTheme.seed(for: "favoritePreviewImage"), wobble: 0.4, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.18)!)
            ctx.fillPath()
        }
        ctx.addPath(outline)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark).copy(alpha: 0.7)!)
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}

@MainActor
final class FavoritePreviewController {
    /// How long the pointer rests on a tile before the card shows (tests set 0).
    nonisolated(unsafe) static var hoverDelay: TimeInterval = 0.35
    /// The most pictures a window keeps.
    static let maxSnapshots = 12
    static let snapshotWidth: CGFloat = 240

    weak var host: BrowserWindowController?
    private(set) var card: FavoritePreviewCardView?
    private var cache: [UUID: NSImage] = [:]
    private var order: [UUID] = []
    private var pending: DispatchWorkItem?
    private var hoveredID: UUID?
    private var resignObserver: NSObjectProtocol?
    /// Snapshots started and what they came to (tests).
    private(set) var snapshotRequests = 0
    private(set) var shownCount = 0

    var cachedIDs: [UUID] { order }
    var isShowing: Bool { card.map { !$0.isHidden } ?? false }
    var shownItemID: UUID? { isShowing ? card?.itemID : nil }

    // MARK: Hover

    /// The pointer entered `tile` (nil: it left every tile).
    func hover(_ tile: FavoriteTileView?) {
        guard let tile else {
            dismiss()
            return
        }
        let id = tile.tab.id
        if hoveredID == id, isShowing || pending != nil { return }
        pending?.cancel()
        hoveredID = id
        let delay = isShowing ? 0 : Self.hoverDelay
        let work = DispatchWorkItem { [weak self, weak tile] in
            guard let self, let tile, self.hoveredID == tile.tab.id else { return }
            self.show(for: tile)
        }
        pending = work
        if delay <= 0 {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func dismiss() {
        pending?.cancel()
        pending = nil
        hoveredID = nil
        guard let card, !card.isHidden else { return }
        let instant = AereTheme.reduceMotion || AereLaunchOptions.current.isXCTestHost
        if instant {
            card.isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = AereMotion.Timing.overlayOut
            card.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hoveredID == nil, let card = self.card, card.alphaValue < 0.05 else { return }
                card.isHidden = true
            }
        })
    }

    private func show(for tile: FavoriteTileView) {
        guard let host, let window = host.window, window.isKeyWindow || AereLaunchOptions.current.isXCTestHost,
              tile.window === window else { return }
        let tab = tile.tab
        let state = tab.state
        let loaded = tab.isLoaded
        let image = cache[tab.id]
        let card = self.card ?? FavoritePreviewCardView()
        self.card = card
        card.configure(itemID: tab.id, title: state.displayTitle, host: state.displayHost, image: image,
                       placeholder: loaded ? "No preview yet" : "Not loaded")
        if let image { remember(image, for: tab.id) }
        // On top of everything in the window, anchored below the tile, kept inside the sidebar's width.
        card.removeFromSuperview()
        host.rootView.addSubview(card)
        // (QA) Not `host.anchor(for:)`: it holds a collapsed sidebar open for an overlay card and nothing would release it.
        let tileRect = host.rootView.convert(tile.bounds, from: tile)
        let sidebarFrame = host.rootView.sidebar.frame
        let size = FavoritePreviewCardView.size
        var x = tileRect.midX - size.width / 2
        x = min(max(x, sidebarFrame.minX + 6), max(sidebarFrame.minX + 6, sidebarFrame.maxX - size.width - 6))
        let y = host.rootView.isFlipped ? tileRect.maxY + 6 : tileRect.minY - 6 - size.height
        card.frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        card.alphaValue = AereTheme.reduceMotion || AereLaunchOptions.current.isXCTestHost ? 1 : 0
        card.isHidden = false
        card.needsLayout = true
        if card.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = AereMotion.Timing.overlayIn
                context.timingFunction = AereMotion.Curve.fastStart.timingFunction
                card.animator().alphaValue = 1
            }
        }
        shownCount += 1
        observeResign(of: window)
        // The tab in front has a live picture to take now; any other tab keeps the last one it left.
        if let webTab = tab as? WebKitTab, loaded, webTab.webView?.shownWindow != nil {
            capture(webTab) { [weak card] image in
                guard let card, card.itemID == webTab.id, !card.isHidden else { return }
                card.setImage(image)
            }
        }
    }

    // MARK: Pictures

    /// Takes a picture of `tab`'s page (a loaded tab whose web view is in a window) and keeps it.
    func capture(_ tab: WebKitTab, then done: ((NSImage) -> Void)? = nil) {
        guard tab.isLoaded, tab.webView?.shownWindow != nil else { return }
        snapshotRequests += 1
        tab.snapshot(width: Self.snapshotWidth) { [weak self] data in
            guard let self, let data, let image = NSImage(data: data), image.size.width > 1, image.size.height > 1 else { return }
            self.remember(image, for: tab.id)
            done?(image)
        }
    }

    /// The tab in front changed (called on every selection refresh; acts only on a real change).
    func selectionChanged(to tab: BrowserTabHandle?) {
        guard front !== tab else { return }
        let outgoing = front
        front = tab
        captureOutgoing(outgoing)
    }

    private weak var front: BrowserTabHandle?

    /// The tab leaving the front: if it is a loaded Favorite, its picture is taken before its web view leaves the window.
    func captureOutgoing(_ tab: BrowserTabHandle?) {
        guard let tab = tab as? WebKitTab, host?.rootView.sidebar.favoritesGrid.tiles.contains(where: { $0.tab.id == tab.id }) == true else { return }
        capture(tab)
    }

    func remember(_ image: NSImage, for id: UUID) {
        cache[id] = image
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > Self.maxSnapshots {
            cache[order.removeFirst()] = nil
        }
    }

    /// The sidebar was rebuilt: a card for a tile that is gone goes, and so do pictures of tabs that are gone.
    func sidebarDidReload(favorites: Set<UUID>) {
        if let hoveredID, !favorites.contains(hoveredID) { dismiss() }
        for id in order where !favorites.contains(id) { cache[id] = nil }
        order.removeAll { cache[$0] == nil }
    }

    private func observeResign(of window: NSWindow) {
        guard resignObserver == nil else { return }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }

    func tearDown() {
        dismiss()
        card?.removeFromSuperview()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        cache.removeAll()
        order.removeAll()
    }
}

extension BrowserWindowController {
    /// Called once from `init`: wires the tiles' hover to the controller.
    func setUpFavoritePreviews() {
        favoritePreviews.host = self
        rootView.sidebar.onFavoriteHover = { [weak self] tile in self?.favoritePreviews.hover(tile) }
    }
}
