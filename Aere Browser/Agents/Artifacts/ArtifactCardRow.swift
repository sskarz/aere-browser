//
//  ArtifactCardRow.swift
//  Aere Browser
//
//  (Agent experience PR C, 2026-12-15; mockup 12) An artifact's card in a chat's transcript (`ArtifactCard`): being made
//  (the ink trail in a dashed box), saved (picture, handle, title, Open, Open in tab), updated (smaller and quiet),
//  refused (warning ink, the sentence the agent got) and deleted. It follows the artifact: a new picture, a rename, a
//  delete and its Undo show at once.
//
//  Identifiers: the card `aere.card.<entry id>` (value: making, saved, updated, refused or deleted), its buttons
//  `aere.card.<entry id>.open`, `.openTab` and `.manage` (storage full).
//

import AereAgentKit
import AppKit
import SwiftUI

final class ArtifactCardRow: AgentPaneRowView {
    var onAction: ((AgentPaneCard, String) -> Void)?
    /// Test hooks for remote artifact cards rendered outside a `RemoteChatView` hierarchy.
    var remoteStoreOverride: RemoteArtifactStore? { didSet { if remoteStoreOverride !== oldValue { apply() } } }
    var remoteProjectOverride: UUID? { didSet { if remoteProjectOverride != oldValue { apply() } } }

    static let maxWidth: CGFloat = 520
    static let cardHeight: CGFloat = 88
    static let pictureSize = NSSize(width: 120, height: 72)
    static let smallPictureSize = NSSize(width: 58, height: 34)
    /// Narrower than this, the buttons go under the picture and title.
    private static let wideWidth: CGFloat = 400
    private static let pad: CGFloat = 11
    private static let buttonHeight: CGFloat = 30

    private let handleLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 10.5, weight: .bold), swatch: .inkSecondary, selectable: false)
    private let titleLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 14, weight: .bold), selectable: false)
    private let detailLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12), swatch: .inkSecondary, selectable: false)
    let trail = ArtifactTrailView(showsPen: false)
    private(set) var buttons: [ScribbleNSButton] = []
    private var actions: [String] = []
    private var lastTitle: String?
    private var picture: NSImage?
    private var pictureData: Data?
    private var pictureRect = NSRect.zero
    private struct ArtifactIdentity: Equatable {
        var isRemote: Bool
        var store: ObjectIdentifier?
        var project: UUID?
        var artifact: UUID?
    }
    private struct RefreshKey: Equatable {
        var store: ObjectIdentifier
        var project: UUID
        var artifact: UUID
    }
    private var lastIdentity: ArtifactIdentity?
    private var sawRemoteItem = false
    /// Key for which a background `fetchInfo` refresh was already started when absent from cached remote inventory.
    private var refreshedMissingKey: RefreshKey?
    private var pendingRefreshTask: Task<Void, Never>?

    /// "making", "saved", "updated", "refused" or "deleted".
    private(set) var look = ""

    private var card: AgentPaneCard? { if case .card(let card) = entry.kind { card } else { nil } }
    private var artifactCard: ArtifactCard? { if case .artifact(let artifact)? = card?.kind { artifact } else { nil } }
    private var enclosingRemoteChatView: RemoteChatView? {
        var node = superview
        while let view = node {
            if let remote = view as? RemoteChatView { return remote }
            node = view.superview
        }
        return nil
    }
    private var isRemoteCard: Bool { artifactCard?.isRemote == true || remoteStoreOverride != nil || enclosingRemoteChatView != nil }
    private var activeRemoteStore: RemoteArtifactStore? { remoteStoreOverride ?? enclosingRemoteChatView?.remoteArtifactStore }
    private var activeRemoteProject: UUID? { remoteProjectOverride ?? enclosingRemoteChatView?.remoteProjectID }

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        for label in [handleLabel, titleLabel] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
        }
        [handleLabel, titleLabel, detailLabel, trail].forEach(addSubview)
        // (Selectors, so they go with the row.)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(artifactsChanged(_:)), name: AereArtifacts.changed, object: nil)
        center.addObserver(self, selector: #selector(remoteArtifactsChanged(_:)), name: RemoteArtifactStore.changed, object: nil)
        center.addObserver(self, selector: #selector(remoteArtifactsChanged(_:)), name: RemoteArtifactStore.thumbnailsChanged, object: nil)
        center.addObserver(self, selector: #selector(remoteLinkArtifactsChanged(_:)), name: RemoteMachineLink.artifactsDidChange, object: nil)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if isRemoteCard { apply() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, isRemoteCard { apply() }
    }

    override func update(_ entry: AgentPaneEntry) {
        let old = card
        super.update(entry)
        if old != card { apply() }
    }

    override func restyle() {
        super.restyle()
        apply()
    }

    @objc private func artifactsChanged(_ note: Notification) {
        guard !isRemoteCard, let id = artifactCard?.artifact, note.object == nil || note.object as? UUID == id else { return }
        apply()
    }

    @objc private func remoteArtifactsChanged(_ note: Notification) {
        guard isRemoteCard, let id = artifactCard?.artifact else { return }
        if let store = activeRemoteStore, let sender = note.object as? RemoteArtifactStore, sender !== store { return }
        let noteArtifact = note.userInfo?["artifact"] as? UUID
        let noteProject = note.userInfo?["project"] as? UUID
        if let noteArtifact, noteArtifact != id { return }
        if let noteProject, let activeRemoteProject, noteProject != activeRemoteProject { return }
        guard noteArtifact != nil || noteProject != nil else { return }
        apply()
    }

    @objc private func remoteLinkArtifactsChanged(_ note: Notification) {
        guard isRemoteCard, let id = artifactCard?.artifact else { return }
        if let link = activeRemoteStore?.link, let sender = note.object as? RemoteMachineLink, sender !== link { return }
        let noteArtifact = note.userInfo?["artifact"] as? UUID
        let noteProject = note.userInfo?["project"] as? UUID
        if let noteArtifact, noteArtifact != id { return }
        if let noteProject, let activeRemoteProject, noteProject != activeRemoteProject { return }
        guard noteArtifact != nil || noteProject != nil else { return }
        // Explicit host artifact-change events revalidate even if a prior eviction cleared cached state.
        if noteArtifact == id { refreshedMissingKey = nil }
        apply()
    }

    private func apply() {
        guard let shown = artifactCard else { return }
        let remote = isRemoteCard
        let store = remote ? activeRemoteStore : nil
        let remoteProject = remote ? activeRemoteProject : nil
        let identity = ArtifactIdentity(isRemote: remote, store: store.map(ObjectIdentifier.init), project: remoteProject, artifact: shown.artifact)
        if identity != lastIdentity {
            lastIdentity = identity
            lastTitle = nil
            sawRemoteItem = false
            refreshedMissingKey = nil
            pendingRefreshTask?.cancel()
            pendingRefreshTask = nil
        }
        let remoteItem = remote ? shown.artifact.flatMap { store?.item($0, in: remoteProject) } : nil
        let remoteInfo = remote ? shown.artifact.flatMap { store?.remoteInfo($0) } : nil
        if remoteItem != nil {
            sawRemoteItem = true
        } else if sawRemoteItem, remoteInfo == nil {
            // Artifact was previously in inventory and is now absent/evicted: allow revalidation.
            sawRemoteItem = false
            refreshedMissingKey = nil
        }
        let live = remote ? nil : AereArtifacts.artifact(shown.artifact)
        // Remote cards never consult local `AereArtifacts.isGone`: show deleted only when the remote host confirms `.gone`.
        let isGone: Bool = {
            guard shown.state != .refused, let id = shown.artifact else { return false }
            return remote ? (store?.isGone(id) ?? false) : AereArtifacts.isGone(id)
        }()
        // The person may have renamed it since (and deleted it after that).
        if remote {
            if let name = remoteInfo?.title ?? remoteItem?.title, !name.isEmpty { lastTitle = name }
        } else if let name = shown.artifact.flatMap({ AereArtifacts.all[$0]?.title }) {
            lastTitle = name
        }
        let title = shown.state == .refused ? shown.title : lastTitle ?? shown.title
        // Trigger a scoped background refresh when a newly created or evicted remote artifact is absent from cached inventory.
        if remote, !isGone, shown.state != .refused, let id = shown.artifact, let store, let remoteProject,
           remoteItem == nil, remoteInfo == nil, !store.isMissing(id), store.isConnected,
           !store.isInfoInFlight(id) {
            let key = RefreshKey(store: ObjectIdentifier(store), project: remoteProject, artifact: id)
            if refreshedMissingKey != key {
                refreshedMissingKey = key
                pendingRefreshTask?.cancel()
                pendingRefreshTask = Task { @MainActor [weak self, weak store] in
                    guard !Task.isCancelled, let self, let store else { return }
                    guard self.activeRemoteStore === store,
                          self.activeRemoteProject == remoteProject,
                          self.artifactCard?.artifact == id,
                          self.artifactCard?.state != .refused,
                          !store.isGone(id),
                          !store.isMissing(id),
                          store.item(id, in: remoteProject) == nil,
                          store.remoteInfo(id) == nil,
                          !store.isInfoInFlight(id) else { return }
                    _ = await store.fetchInfo(id, in: remoteProject, force: true)
                    if self.refreshedMissingKey == key { self.pendingRefreshTask = nil }
                }
            }
        }
        look = isGone ? "deleted" : shown.state.rawValue
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        actions = []
        handleLabel.stringValue = ""
        titleLabel.stringValue = ""
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.toolTip = nil
        detailLabel.maximumNumberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.toolTip = nil
        trail.isHidden = look != "making"
        func add(_ name: String, _ action: String, primary: Bool = false) {
            let identifier = "aere.card.\(entry.id).\(action)"
            let button = ScribbleNSButton.make(name, identifier: identifier, style: primary ? .primary : .secondary,
                                               target: self, action: #selector(pressed(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(identifier)
            button.titleSize = 12
            button.refusesFirstResponder = true
            button.setAccessibilityLabel(action == "manage" ? "Manage artifacts" : (action == "open" ? "Open " : "Open in tab ") + "\(shown.handle), \(title)")
            addSubview(button)
            buttons.append(button)
            actions.append(action)
        }
        switch look {
        case "making":
            titleLabel.stringValue = "Making “\(title)”…"
            detailLabel.stringValue = shown.meta
        case "saved":
            handleLabel.stringValue = shown.handle.uppercased()
            titleLabel.stringValue = title
            detailLabel.stringValue = shown.meta
            add("Open", "open", primary: true)
            add("↗ Open in tab", "openTab")
        case "updated":
            detailLabel.attributedStringValue = updatedLine(shown, title: title)
            detailLabel.maximumNumberOfLines = 2
            detailLabel.lineBreakMode = .byWordWrapping
            detailLabel.cell?.truncatesLastVisibleLine = true
            detailLabel.toolTip = shown.note
            add("Open", "open")
        case "refused":
            titleLabel.stringValue = "Couldn’t save “\(title)”"
            titleLabel.textColor = AereTheme.Swatch.warningText.nsColor
            detailLabel.stringValue = shown.note
            detailLabel.maximumNumberOfLines = 0
            detailLabel.lineBreakMode = .byWordWrapping
            if shown.isStorageFull { add("Manage…", "manage") }
        default:
            detailLabel.stringValue = "\(shown.handle) · \(title) was deleted"
        }
        titleLabel.font = AereTheme.nsBodyFont(size: style.sized(look == "refused" ? 13 : 14), weight: .bold)
        handleLabel.font = AereTheme.nsBodyFont(size: style.sized(10.5), weight: .bold)
        // (An updated card's line has its own fonts.)
        if look != "updated" { detailLabel.font = AereTheme.nsBodyFont(size: style.sized(12)) }
        if titleLabel.stringValue.count > 20 { titleLabel.toolTip = title }
        if remote {
            if let id = shown.artifact, let store, let remoteProject,
               (remoteItem?.picture ?? 0) > 0 || store.thumbnailData(for: id) != nil {
                picture = store.picture(for: id, in: remoteProject)
                pictureData = nil
            } else {
                picture = nil
                pictureData = nil
            }
        } else if pictureData != live?.thumbnail || picture == nil {
            pictureData = live?.thumbnail
            picture = live.flatMap(ArtifactLook.picture)
        }
        // (By the name it has now, as it is written.)
        var named = shown
        named.title = title
        ScribbleLabels.identify(self, "aere.card.\(entry.id)", label: named.spoken(isGone: isGone))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(look)
        needsLayout = true
        needsDisplay = true
        onHeightChange?()
    }

    /// "Updated **a4 · Pricing page** to v2 — Shorter heading, red CTA".
    private func updatedLine(_ shown: ArtifactCard, title: String) -> NSAttributedString {
        let quiet: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: style.sized(12)), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor]
        let line = NSMutableAttributedString(string: "Updated ", attributes: quiet)
        line.append(NSAttributedString(string: "\(shown.handle) · \(title)", attributes: [
            .font: AereTheme.nsBodyFont(size: style.sized(12), weight: .bold), .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ]))
        var rest = " to v\(shown.version)"
        if shown.isFromThread { rest += " · from \(shown.by)" }
        if !shown.note.isEmpty { rest += " — \(shown.note)" }
        line.append(NSAttributedString(string: rest, attributes: quiet))
        return line
    }

    /// The menu every artifact card has (nil while it is being made, and once it is gone).
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let id = artifactCard?.artifact, look == "saved" || look == "updated",
              let browser = window?.windowController as? BrowserWindowController else { return super.menu(for: event) }
        return browser.artifactCardMenu(id, card: self)
    }

    @objc private func pressed(_ sender: NSButton) {
        guard let card, let index = buttons.firstIndex(where: { $0 === sender }) else { return }
        onAction?(card, actions[index])
    }

    /// The button for `action`, and what the card says (tests).
    func button(for action: String) -> ScribbleNSButton? { actions.firstIndex(of: action).map { buttons[$0] } }
    var texts: [String] { [handleLabel, titleLabel, detailLabel].map(\.stringValue).filter { !$0.isEmpty } }

    // MARK: Layout

    override func height(forWidth width: CGFloat) -> CGFloat { measure(width: width, place: false) }

    override func layout() {
        super.layout()
        _ = measure(width: bounds.width, place: true)
    }

    /// The card without its hard shadow.
    private func cardRect(_ size: NSSize) -> NSRect {
        NSRect(x: 2, y: 2, width: min(size.width, Self.maxWidth) - 4 - AereTheme.shadowOffset, height: size.height - 4 - AereTheme.shadowOffset)
    }

    @discardableResult
    private func measure(width: CGFloat, place: Bool) -> CGFloat {
        // Only its width and top count here (any height that leaves a card: a negative one would move `minY`).
        let rect = cardRect(NSSize(width: width, height: Self.cardHeight))
        let extra = 4 + AereTheme.shadowOffset
        let right = rect.maxX - Self.pad
        func buttonWidth(_ button: NSButton) -> CGFloat { button.intrinsicContentSize.width }
        switch look {
        case "making", "saved":
            let isWide = rect.width >= Self.wideWidth
            let column = isWide ? buttons.map(buttonWidth).max() ?? 0 : 0
            // The handle, the title and what it is, each on its line, beside the picture.
            let words = style.room(55), top = max(Self.cardHeight, words + 33)
            let height = top + (isWide || buttons.isEmpty ? 0 : Self.buttonHeight + 8)
            if place {
                pictureRect = NSRect(origin: NSPoint(x: rect.minX + Self.pad, y: rect.minY + (top - Self.pictureSize.height) / 2), size: Self.pictureSize)
                trail.frame = NSRect(x: pictureRect.midX - 22, y: pictureRect.midY - 9, width: 44, height: 18)
                let x = pictureRect.maxX + 14
                let textWidth = max(40, right - x - (column > 0 ? column + 10 : 0))
                var y = rect.minY + floor((top - words) / 2) + (handleLabel.stringValue.isEmpty ? style.room(10) : 0)
                let glyph = style.room(14) + 6
                handleLabel.frame = NSRect(x: x + glyph, y: y, width: max(20, textWidth - glyph), height: style.room(14))
                if !handleLabel.stringValue.isEmpty { y += style.room(18) }
                titleLabel.frame = NSRect(x: x, y: y, width: textWidth, height: style.room(20))
                detailLabel.frame = NSRect(x: x, y: y + style.room(21), width: textWidth, height: style.room(16))
                if isWide {
                    var buttonY = rect.minY + (top - CGFloat(buttons.count) * Self.buttonHeight - 4) / 2
                    for button in buttons {
                        button.frame = NSRect(x: right - buttonWidth(button), y: buttonY, width: buttonWidth(button), height: Self.buttonHeight)
                        buttonY += Self.buttonHeight + 4
                    }
                } else {
                    var left = rect.minX + Self.pad
                    for button in buttons {
                        button.frame = NSRect(x: left, y: rect.minY + top, width: buttonWidth(button), height: Self.buttonHeight)
                        left += buttonWidth(button) + 6
                    }
                }
            }
            return height + extra
        case "updated":
            let button = buttons.first
            let x = rect.minX + Self.pad + Self.smallPictureSize.width + 10
            let textWidth = max(40, right - x - (button.map(buttonWidth) ?? 0) - 10)
            let textHeight = min(style.room(34), Self.textHeight(detailLabel, width: textWidth))
            let height = max(52, textHeight + 18)
            if place {
                pictureRect = NSRect(origin: NSPoint(x: rect.minX + Self.pad, y: rect.minY + (height - Self.smallPictureSize.height) / 2), size: Self.smallPictureSize)
                detailLabel.frame = NSRect(x: x, y: rect.minY + (height - textHeight) / 2, width: textWidth, height: textHeight)
                if let button {
                    button.frame = NSRect(x: right - buttonWidth(button), y: rect.minY + (height - Self.buttonHeight) / 2, width: buttonWidth(button), height: Self.buttonHeight)
                }
            }
            return height + extra
        case "refused":
            let button = buttons.first
            let x = rect.minX + Self.pad + 32
            let textWidth = max(40, right - x - (button.map { buttonWidth($0) + 10 } ?? 0))
            let textHeight = Self.textHeight(detailLabel, width: textWidth)
            let height = max(52, 10 + style.room(19) + textHeight + 10)
            if place {
                titleLabel.frame = NSRect(x: x, y: rect.minY + 10, width: textWidth, height: style.room(18))
                detailLabel.frame = NSRect(x: x, y: rect.minY + 10 + style.room(19), width: textWidth, height: textHeight)
                if let button {
                    button.frame = NSRect(x: right - buttonWidth(button), y: rect.minY + (height - Self.buttonHeight) / 2, width: buttonWidth(button), height: Self.buttonHeight)
                }
            }
            return height + extra
        default:
            if place { detailLabel.frame = NSRect(x: rect.minX + Self.pad, y: rect.minY + 11, width: right - rect.minX - Self.pad, height: style.room(16)) }
            return 22 + style.room(16) + extra
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let shown = artifactCard else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.card.\(entry.id)")
        let rect = cardRect(bounds.size)
        func outline(_ rect: NSRect, radius: CGFloat, _ swatch: AereTheme.Swatch, dashed: Bool = false, width: CGFloat = 1.2) {
            ctx.saveGState()
            ctx.addPath(ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, wobble: 0.4, outline: true, anchored: true).cgPath)
            ctx.setStrokeColor(swatch.cgColor(dark: dark))
            ctx.setLineWidth(width)
            if dashed { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
            ctx.strokePath()
            ctx.restoreGState()
        }
        switch look {
        case "making":
            AgentPaneStyle.drawField(ctx, rect, dark: dark)
            outline(pictureRect, radius: 6, .inkFaint, dashed: true)
        case "saved":
            AgentPaneStyle.drawField(ctx, rect, dark: dark)
            drawPicture(ctx, shown, dark: dark)
            drawGlyph(ctx, shown.kind ?? .page, in: NSRect(x: titleLabel.frame.minX, y: handleLabel.frame.minY, width: style.room(14), height: style.room(14)), .inkSecondary, dark: dark)
        case "updated":
            AgentPaneStyle.drawField(ctx, rect, dark: dark)
            drawPicture(ctx, shown, dark: dark)
        case "refused":
            outline(rect, radius: AereTheme.cornerRadius, .warningText, width: 1.5)
            drawWarning(ctx, in: NSRect(x: rect.minX + Self.pad + 2, y: rect.minY + 14, width: 18, height: 17), dark: dark)
        default:
            outline(rect, radius: AereTheme.cornerRadius, .inkFaint, dashed: true)
        }
    }

    /// The picture from its top, filling the box; none yet (or it couldn't be made): the kind's glyph on paper.
    private func drawPicture(_ ctx: CGContext, _ shown: ArtifactCard, dark: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(CGPath(roundedRect: pictureRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(pictureRect)
        guard let picture, picture.size.width > 0, picture.size.height > 0 else {
            let side = min(26, pictureRect.height * 0.5)
            return drawGlyph(ctx, shown.kind ?? .page, in: NSRect(x: pictureRect.midX - side / 2, y: pictureRect.midY - side / 2, width: side, height: side),
                             .inkSecondary, dark: dark)
        }
        let scale = max(pictureRect.width / picture.size.width, pictureRect.height / picture.size.height)
        let size = NSSize(width: picture.size.width * scale, height: picture.size.height * scale)
        picture.draw(in: NSRect(x: pictureRect.midX - size.width / 2, y: pictureRect.minY, width: size.width, height: size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    private func drawGlyph(_ ctx: CGContext, _ kind: ArtifactKind, in rect: NSRect, _ swatch: AereTheme.Swatch, dark: Bool) {
        ctx.addPath(ArtifactLook.glyph(kind).path(in: rect, seed: AereTheme.seed(for: "aere.card.glyph")))
        ctx.setStrokeColor(swatch.cgColor(dark: dark))
        ctx.setLineWidth(max(1.2, rect.width / 14))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    /// A hand-drawn triangle with its exclamation mark.
    private func drawWarning(_ ctx: CGContext, in rect: NSRect, dark: Bool) {
        ctx.setStrokeColor(AereTheme.Swatch.warningText.cgColor(dark: dark))
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: rect.midX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        ctx.closePath()
        ctx.move(to: CGPoint(x: rect.midX, y: rect.minY + 6))
        ctx.addLine(to: CGPoint(x: rect.midX, y: rect.minY + 10.5))
        ctx.move(to: CGPoint(x: rect.midX, y: rect.maxY - 3.2))
        ctx.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - 3))
        ctx.strokePath()
    }
}

/// The ink trail in a making card's box: one endless wavy line sliding through a fade, no pen.
final class ArtifactTrailView: InkFeedView {
    override func layout() {
        super.layout()
        let box = bounds.insetBy(dx: 3, dy: 3)
        show(.init(penX: box.maxX, midY: box.midY, amplitude: box.height * 0.38, wavelength: 15,
                   lineWidth: 2, fadeLeft: min(12, box.width / 3), fadeRight: min(8, box.width / 4)), ink: .ink)
    }
}
