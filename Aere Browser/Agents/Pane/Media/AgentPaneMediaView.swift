//
//  AgentPaneMediaView.swift
//  Aere Browser
//
//  (Media in chats, 2026-12-25) Pictures, videos and sounds in an answer or a step. One picture stands alone, several stand in
//  rows of one height. What isn't shown (it waits for a press, it is gone, there is no connection) is a small line with its
//  name. A picture is looked for once it is about to be seen, comes in softly, and the rows under it make room.
//  docs/features/chat-media.md
//

import AereAgentKit
import AppKit
import ImageIO
import Quartz
import UniformTypeIdentifiers

final class AgentPaneMediaView: FlippedView {
    private(set) var tiles: [AgentPaneMediaTile] = []
    /// Its height changed by itself (a picture came).
    var onHeightChange: (() -> Void)?
    var onOpenLink: ((URL) -> Void)?
    static let gap: CGFloat = 8

    func show(_ items: [AgentPaneMediaItem]) {
        guard items != tiles.map(\.item) else { return }
        var spare = tiles
        tiles = items.map { item in
            if let index = spare.firstIndex(where: { $0.item == item }) { return spare.remove(at: index) }
            let tile = AgentPaneMediaTile(item: item, desk: desk)
            tile.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
            tile.onShapeChange = { [weak self] in self?.changeHeight() }
            addSubview(tile)
            return tile
        }
        spare.forEach { $0.removeFromSuperview() }
        needsLayout = true
        loadWhatIsNear()
    }

    private var transcript: AgentPaneTranscriptView? { enclosingScrollView as? AgentPaneTranscriptView }
    /// Where the pictures come from: given before the first is shown, so a picture the chat has already takes its room at once.
    var givenDesk: AgentPaneMediaDesk?
    private var desk: AgentPaneMediaDesk? { givenDesk ?? transcript?.mediaDesk }

    private func changeHeight() {
        unfolding {
            needsLayout = true
            onHeightChange?()
            transcript?.rowGrew(with: self)
        }
    }

    // MARK: Layout

    /// How a tile stands: a picture of this size, or a line this wide.
    enum Shape: Equatable {
        case picture(NSSize)
        case line(CGFloat)
    }

    static let lineHeight: CGFloat = 44

    static func frames(_ shapes: [Shape], width: CGFloat) -> [NSRect] {
        let width = max(40, width)
        let pictures = shapes.filter { if case .picture = $0 { true } else { false } }.count
        let row: CGFloat = width < 420 ? 130 : 180
        var frames: [NSRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, tallest: CGFloat = 0
        for shape in shapes {
            let size: NSSize
            switch shape {
            case .line(let wide): size = NSSize(width: min(width, max(120, wide)), height: lineHeight)
            case .picture(let own):
                let own = NSSize(width: max(1, own.width), height: max(1, own.height))
                if pictures == 1 {
                    let scale = min(1, min(width, 520) / own.width, 400 / own.height)
                    size = NSSize(width: max(28, (own.width * scale).rounded()), height: max(28, (own.height * scale).rounded()))
                } else {
                    // (Cut at the sides rather than a sliver or a banner.)
                    let height = min(row, max(28, own.height))
                    size = NSSize(width: min(width, 360, max(height * 0.6, (own.width / own.height * height).rounded())), height: height)
                }
            }
            if x > 0, x + size.width > width { x = 0; y += tallest + gap; tallest = 0 }
            frames.append(NSRect(origin: NSPoint(x: x, y: y), size: size))
            x += size.width + gap
            tallest = max(tallest, size.height)
        }
        return frames
    }

    func height(forWidth width: CGFloat) -> CGFloat { Self.frames(tiles.map(\.shape), width: width).map(\.maxY).max() ?? 0 }

    override func layout() {
        super.layout()
        for (tile, frame) in zip(tiles, Self.frames(tiles.map(\.shape), width: bounds.width)) where tile.frame != frame { tile.frame = frame }
        loadWhatIsNear()
    }

    // MARK: Near the reader

    private var watchers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers = []
        guard let window else { return tiles.forEach { $0.isSeen = false } }
        func watch(_ name: Notification.Name, _ object: AnyObject, _ act: @escaping @MainActor (AgentPaneMediaView) -> Void) {
            watchers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
        }
        if let clip = enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            watch(NSView.boundsDidChangeNotification, clip) { $0.loadWhatIsNear() }
        }
        watch(NSWindow.didChangeOcclusionStateNotification, window) { $0.loadWhatIsNear() }
        if let desk { watch(AgentPaneMediaDesk.didAllowNotification, desk) { view in view.tiles.forEach { $0.lookAgain() } } }
        tiles.forEach { $0.desk = desk }
        loadWhatIsNear()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        loadWhatIsNear()
    }

    isolated deinit { watchers.forEach(NotificationCenter.default.removeObserver) }

    private func loadWhatIsNear() {
        guard let window, !isHiddenOrHasHiddenAncestor else { return }
        let seen = visibleRect
        let reach = (enclosingScrollView?.contentSize.height ?? 0) * 1.5
        // (`visibleRect` is empty out of sight: where the reader is, in this view's place.)
        let around = enclosingScrollView.map { convert($0.contentView.bounds, from: $0.contentView).insetBy(dx: -1000, dy: -reach) } ?? bounds.insetBy(dx: -1, dy: -1)
        for tile in tiles where tile.frame.height > 0 {
            if tile.frame.intersects(around) { tile.load() }
            tile.isSeen = window.occlusionState.contains(.visible) && tile.frame.intersects(seen)
        }
    }
}

extension AgentPaneTranscriptView {
    /// The row that holds `view` has another height: the end stays in view, or else what the person reads.
    func rowGrew(with view: NSView) {
        guard let index = rows.firstIndex(where: { view.isDescendant(of: $0) }) else { return }
        remeasure(index, from: view.convert(view.bounds, to: documentView).minY)
    }
}

// MARK: - One of them

final class AgentPaneMediaTile: PressableRowView, NSMenuItemValidation, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let item: AgentPaneMediaItem
    weak var desk: AgentPaneMediaDesk?
    var onOpenLink: ((URL) -> Void)?
    /// It has another shape now.
    var onShapeChange: (() -> Void)?
    private(set) var found: AgentPaneMediaFound?
    private(set) var picture: AgentPanePicture?
    private(set) var player: AgentPaneMediaPlayer?
    private(set) var cantPlay = false
    private var kind: AgentMediaType.Kind
    private var knownSize: NSSize?
    /// It is looked for again: a line until it is found.
    private var wasLine = false
    private var loading: Task<Void, Never>?
    /// Asked to look again while it was looking.
    private var looksAgain = false
    private let face = AgentPanePictureFace(frame: .zero)
    private let name: String

    init(item: AgentPaneMediaItem, desk: AgentPaneMediaDesk?) {
        self.item = item
        self.desk = desk
        kind = AgentPaneMediaDesk.kind(of: item.target)
        name = AgentPaneMediaDesk.name(of: item)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(face)
        ScribbleLabels.identify(self, "aere.agentPane.media")
        setAccessibilityElement(true)
        if let desk, kind == .picture {
            knownSize = desk.knownSize(of: item)
            if let ready = desk.drawn(item) { picture = ready; face.show(ready) }
        }
        describe()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var shape: AgentPaneMediaView.Shape {
        if let size = picture?.size ?? knownSize { return .picture(size) }
        // A video is a picture's size before it is known; so is a picture on its way.
        let isLine = switch found {
        case .asks, .link, .offline, .missing: true
        case .web, .file: cantPlay || kind == .audio
        case nil: kind == .audio || wasLine
        }
        return isLine ? .line(playsSound ? max(lineWidth, soundNameEnd + 8 + 300) : lineWidth) : .picture(kind == .video ? NSSize(width: 480, height: 270) : NSSize(width: 240, height: 180))
    }

    // MARK: Loading

    func load(again: Bool = false) {
        guard found == nil || again, loading == nil else { return }
        loading = Task { [weak self, item, desk] in
            // (No desk, another Mac's chat: its files aren't here, and nothing is asked of the web for it.)
            guard let desk else {
                self?.loading = nil
                self?.take(AgentPaneMediaDesk.webAddress(item.target).map(AgentPaneMediaFound.link) ?? .missing, nil)
                return
            }
            let found = await desk.find(item)
            var picture: AgentPanePicture?
            if case .file(let file, let type) = found, type.kind != .audio { picture = await desk.picture(of: item, in: file, type) }
            guard let self else { return }
            self.loading = nil
            defer {
                if self.looksAgain {
                    self.looksAgain = false
                    self.lookAgain()
                }
            }
            // (A file with a picture's name that is none.)
            if case .file(_, let type) = found, type.kind == .picture, picture == nil { return self.take(desk.unshown(item), nil) }
            self.take(found, picture)
        }
    }

    private func take(_ found: AgentPaneMediaFound, _ picture: AgentPanePicture?) {
        if found == self.found, picture == nil { return }
        let before = shape
        let isNew = picture != nil && self.picture == nil
        self.found = found
        self.picture = picture
        switch found {
        case .file(_, let type), .web(_, let type): kind = type.kind
        default: knownSize = nil
        }
        if let picture { face.show(picture, isVideo: kind == .video) } else { face.clear() }
        if shape != before { onShapeChange?() }
        if isNew { face.comeIn() }
        describe()
        needsDisplay = true
        moveIfSeen()
    }

    /// The person pressed another picture of the chat, or a step ended. (It stays as it is until there is something new.)
    func lookAgain() {
        if loading != nil { looksAgain = true } else if found == .asks || found == .missing && webAddress == nil { load(again: true) }
    }

    private func tryAgain() {
        guard loading == nil else { return }
        wasLine = true
        found = nil
        desk?.lookAfresh(item)
        load()
    }

    // MARK: A picture that moves

    var isSeen = false { didSet { if isSeen != oldValue { moveIfSeen() } } }

    private func moveIfSeen() {
        guard isSeen, !AereTheme.reduceMotion, let picture, picture.moves, case .file(let file, _) = found else { return face.stop() }
        face.play(file)
    }

    // MARK: Pressing

    override func activate(byPointer pointer: Bool) {
        if let link = item.link.flatMap(AgentPaneMediaDesk.webAddress), found != .asks { onOpenLink?(link); return }
        switch found {
        case .asks:
            tryAgain()
            desk?.allow(item)
        case .offline: tryAgain()
        case .link(let url): if url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { onOpenLink?(url) }
        case .missing: if let url = webAddress { onOpenLink?(url) } else { tryAgain() }
        case .web(let url, let type):
            if cantPlay { onOpenLink?(url) } else { play(url, type) }
        case .file(let file, let type):
            if kind == .picture || cantPlay { look() } else { play(file, type) }
        case nil: break
        }
    }

    override func passesClick(to view: NSView) -> Bool { player.map { view.isDescendant(of: $0) } ?? false }

    private var webAddress: URL? { AgentPaneMediaDesk.webAddress(item.target) }

    private func play(_ source: URL, _ type: AgentMediaType) {
        guard player == nil else { return }
        let player = AgentPaneMediaPlayer(source, type: type, dark: AereTheme.Swatch.isDark(effectiveAppearance))
        player.onStop = { [weak self, weak player] in
            guard let self, self.player === player else { return }
            self.player = nil
            self.setAccessibilityElement(true)
            self.needsDisplay = true
            if self.kind == .audio { self.onShapeChange?() }
        }
        player.onFailure = { [weak self] in
            guard let self else { return }
            self.cantPlay = true
            self.onShapeChange?()
            self.describe()
            self.needsDisplay = true
        }
        self.player = player
        // (VoiceOver finds the player's own buttons.)
        setAccessibilityElement(false)
        addSubview(player)
        needsLayout = true
        needsDisplay = true
        if kind == .audio { onShapeChange?() }
    }

    // MARK: Quick Look

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // (The panel doesn't keep its source: it would ask a tile that is gone.)
        guard newWindow == nil, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.dataSource === self else { return }
        endPreviewPanelControl(panel)
        panel.orderOut(nil)
    }

    private var file: URL? { if case .file(let url, _) = found { url } else { nil } }

    private func look() {
        guard file != nil, let panel = QLPreviewPanel.shared() else { return }
        window?.makeFirstResponder(self)
        if panel.isVisible { panel.orderOut(nil) } else { panel.makeKeyAndOrderFront(nil) }
    }

    override var acceptsFirstResponder: Bool { file != nil }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { file != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { file == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        file.map { AgentPaneQuickLookItem($0, title: name) }
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        window.map { $0.convertToScreen(convert(bounds, to: nil)) } ?? .zero
    }

    // MARK: The menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard player == nil || playsSound else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        if picture != nil, kind == .picture { add("Copy", #selector(copyPicture)) }
        if file != nil { add("Save As…", #selector(save)) }
        if webAddress != nil { add("Open in New Tab", #selector(openInTab)) }
        if isPersonsFile { add("Show in Finder", #selector(showInFinder)) }
        return menu.items.isEmpty ? nil : menu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { true }

    /// Not one Aere keeps for the chat.
    private var isPersonsFile: Bool { file.map { !ArtifactFiles.isInside($0, AgentPaneMediaDesk.rootFolder) } ?? false }

    @objc private func copyPicture() {
        guard let file, let picture else { return }
        NSPasteboard.general.clearContents()
        // The picture itself; the file too when it is one the person can see.
        let whole = NSImage(contentsOf: file) ?? NSImage(cgImage: picture.image, size: picture.size)
        NSPasteboard.general.writeObjects(isPersonsFile ? [whole, file as NSURL] : [whole])
    }

    @objc private func save() {
        guard let file, let window else { return }
        let panel = NSSavePanel()
        let plain = name.components(separatedBy: CharacterSet(charactersIn: "/:\n")).joined(separator: " ").prefix(80).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let base = plain.isEmpty ? (kind == .picture ? "Picture" : kind == .video ? "Video" : "Sound") : plain
        let ending = file.pathExtension
        panel.nameFieldStringValue = base.lowercased().hasSuffix("." + ending.lowercased()) ? base : base + "." + ending
        if let type = UTType(filenameExtension: ending) { panel.allowedContentTypes = [type] }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let target = MainActor.assumeIsolated({ panel.url }) else { return }
            Task.detached(priority: .userInitiated) {
                do {
                    let data = try Data(contentsOf: file, options: .mappedIfSafe)
                    try data.write(to: target, options: .atomic)
                } catch { await MainActor.run { _ = NSApp.presentError(error) } }
            }
        }
    }

    @objc private func openInTab() { if let webAddress { onOpenLink?(webAddress) } }
    @objc private func showInFinder() { if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) } }

    // MARK: Drawing

    private static let radius: CGFloat = 12

    override func layout() {
        super.layout()
        face.frame = bounds
        player?.frame = playerFrame
    }

    private var playsSound: Bool { player != nil && kind == .audio }

    /// Where a sound's name ends while it plays; the player stands after it.
    private var soundNameEnd: CGFloat { 42 + min(160, ceil(title.size().width)) }

    /// A sound's player stands beside its name where both have room. (Narrower, WebKit's has only its button.)
    private var playerFrame: NSRect {
        let start = soundNameEnd + 8
        guard kind == .audio, bounds.width - start >= 200 else { return bounds }
        return NSRect(x: start, y: 0, width: bounds.width - start, height: bounds.height)
    }

    private static func text(_ words: String, _ swatch: AereTheme.Swatch, _ size: CGFloat, cut: NSLineBreakMode) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = cut
        return NSAttributedString(string: words, attributes: [.font: AereTheme.nsBodyFont(size: size), .foregroundColor: swatch.nsColor, .paragraphStyle: style])
    }

    /// The line's words: the agent's name for it, struck out when there is no such file or nothing to see in it.
    private var title: NSAttributedString {
        let words = Self.text(name.isEmpty ? kindName : AgentAttentionCaption.singleLine(name, limit: 120), .inkSecondary, 13, cut: .byTruncatingTail)
        // (No desk, another Mac's chat: it is over there.)
        guard found == .missing, desk != nil else { return words }
        let struck = NSMutableAttributedString(attributedString: words)
        struck.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: struck.length))
        return struck
    }

    /// Where it comes from, while nothing of it is here: a press asks there. Its own words in a place of their own, because the
    /// agent's could say any site. (Its end counts most.)
    private var hostName: String? { picture == nil && found != nil ? webAddress?.host() : nil }
    private var host: NSAttributedString? { hostName.map { Self.text($0, .inkSecondary, 12, cut: .byTruncatingHead) } }

    private static let hostGap: CGFloat = 14

    private var lineWidth: CGFloat {
        let words = ceil(title.size().width) + 58
        guard let host else { return min(360, words) }
        let own = ceil(host.size().width) + Self.hostGap
        return max(min(360, words + own), own + 58 + 60)
    }

    private var kindName: String {
        switch kind {
        case .picture: "Picture"
        case .video: "Video"
        case .audio: "Sound"
        }
    }

    private var glyph: ScribbleGlyph {
        switch found {
        case .offline: .reload
        case .link: .expand
        case .missing: webAddress == nil ? .photo : .expand
        default: cantPlay ? .expand : kind == .picture ? .photo : playsSound ? .speaker : .play
        }
    }

    private func describe() {
        let what = name.isEmpty ? kindName : name
        let help: String? = switch found {
        case .asks: "Show it"
        case .offline: "Try again"
        default: nil
        }
        // (Where a press leads: the host it asks, or the page the picture is a link to.)
        let place = (found == .asks ? nil : item.link.flatMap(AgentPaneMediaDesk.webAddress)?.host()) ?? hostName
        let tip = [name.isEmpty ? nil : name, place].compactMap { $0 }.joined(separator: "\n")
        toolTip = tip.isEmpty ? nil : tip
        setAccessibilityLabel([what, place].compactMap { $0 }.joined(separator: ", "))
        setAccessibilityHelp(help)
        setAccessibilityRole(kind == .picture && picture != nil ? .image : .button)
        setAccessibilityValue(found == nil ? "loading" : found == .missing ? "not found" : "")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, player == nil || playsSound else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let isPress = switch found {
        case .asks, .offline, .link: true
        case .missing: webAddress != nil
        case .web, .file: kind != .picture
        case nil: false
        }
        if let picture {
            // (A see-through drawing is nearly always made for a white page.)
            if picture.isSeeThrough, dark {
                ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil))
                ctx.setFillColor(CGColor(gray: 0.95, alpha: 1))
                ctx.fillPath()
            }
            return
        }
        AgentPaneStyle.drawField(ctx, bounds, radius: Self.radius, dark: dark)
        let ink = (isPress && isHovering ? AereTheme.Swatch.ink : .inkSecondary).cgColor(dark: dark)
        guard case .line = shape else {
            if kind == .video { Self.drawPlay(ctx, in: bounds, ink: ink, ground: nil) }
            if let host {
                let size = host.size()
                host.draw(with: NSRect(x: 14, y: bounds.maxY - 12 - size.height, width: max(0, bounds.width - 28), height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            return
        }
        ctx.addPath(glyph.path(in: NSRect(x: 14, y: bounds.midY - 9, width: 18, height: 18), seed: 7))
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        let words = title, size = words.size()
        var room = max(0, bounds.width - 54)
        if playsSound {
            room = min(room, soundNameEnd - 42)
        } else if let host {
            let size = host.size(), width = min(room, ceil(size.width))
            host.draw(with: NSRect(x: bounds.width - 12 - width, y: bounds.midY - size.height / 2, width: width, height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            room = max(0, room - width - Self.hostGap)
        }
        words.draw(with: NSRect(x: 42, y: bounds.midY - size.height / 2, width: room, height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func drawPlay(_ ctx: CGContext, in rect: NSRect, ink: CGColor, ground: CGColor?) {
        let circle = NSRect(x: rect.midX - 22, y: rect.midY - 22, width: 44, height: 44)
        if let ground {
            ctx.setFillColor(ground)
            ctx.fillEllipse(in: circle)
        }
        ctx.addPath(ScribbleGlyph.play.path(in: circle.insetBy(dx: 11, dy: 11), seed: 7))
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

private final class AgentPaneQuickLookItem: NSObject, QLPreviewItem {
    let previewItemURL: URL!
    let previewItemTitle: String!
    init(_ url: URL, title: String) { (previewItemURL, previewItemTitle) = (url, title.isEmpty ? "Picture" : title) }
}

/// The picture itself, over the tile's ground; a video's has the play mark on it.
private final class AgentPanePictureFace: NSView {
    private let mark = AgentPanePlayMark(frame: .zero)
    private var running: AgentPaneMotionRun?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspectFill
        layer?.minificationFilter = .trilinear
        mark.isHidden = true
        addSubview(mark)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ picture: AgentPanePicture, isVideo: Bool = false) {
        layer?.contents = picture.image
        mark.isHidden = !isVideo
    }

    func clear() {
        stop()
        layer?.contents = nil
        mark.isHidden = true
    }

    func comeIn() {
        guard !AereTheme.reduceMotion, window != nil else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.25
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(fade, forKey: "aere.media.comeIn")
    }

    func play(_ file: URL) {
        guard running == nil else { return }
        let run = AgentPaneMotionRun()
        running = run
        let status = CGAnimateImageAtURLWithBlock(file as CFURL, nil) { [weak self] _, frame, stop in
            MainActor.assumeIsolated {
                guard let self, self.running === run else { stop.pointee = true; return }
                self.layer?.contents = frame
            }
        }
        if status != noErr { running = nil }
    }

    /// (The run sees it isn't the current one and ends with its next frame.)
    func stop() { running = nil }

    override func layout() {
        super.layout()
        mark.frame = NSRect(x: bounds.midX - 22, y: bounds.midY - 22, width: 44, height: 44)
    }
}

private final class AgentPaneMotionRun {}

private final class AgentPanePlayMark: ScribbleDrawnView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        AgentPaneMediaTile.drawPlay(ctx, in: bounds, ink: CGColor(gray: 1, alpha: 1), ground: CGColor(gray: 0, alpha: 0.55))
    }
}
