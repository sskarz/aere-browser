//
//  EdgeStripsView.swift
//  Aere Browser
//
//  (M17 pass 2) Artwork that only touches a view's edges — the Space bezel's ring, the page card's outline and its
//  checker shadow — drawn into four thin strips instead of one bitmap the size of the view. A layer-backed view
//  that overrides `draw(_:)` gets a backing store as big as its bounds (15 MB for a 1240 × 800 pt window at 2×),
//  however little of it is painted; the strips together are about 1–2 MB. Each strip draws the same artwork in the
//  host's coordinates, clipped to itself, so the pixels are the ones a single full-size view drew.
//
//  (#635) A strip's picture never stretches its corners: with `cornerExtent` set, a size change slices the picture
//  like a nine-slice (`contentsCenter`) and the settled size is drawn once afterwards.
//

import AppKit

final class EdgeStripsView: NSView {
    /// Draws the artwork in the host's (flipped) coordinates: `bounds` is the host's bounds, `dirty` the part being
    /// drawn (a strip; anything outside it is clipped away anyway).
    typealias Artwork = (_ ctx: CGContext, _ bounds: NSRect, _ dirty: NSRect) -> Void

    /// How far the artwork reaches in from each edge, in points.
    var depth: CGFloat {
        didSet {
            guard depth != oldValue else { return }
            layoutStrips()
            redraw()
        }
    }
    /// How far the artwork may reach out past the host's bounds (a rough outline's wobble and overshoot). A
    /// full-size view drew that overhang too (views don't clip to their bounds), so the strips reach out as far.
    let outset: CGFloat
    /// (#635) When set, the artwork's size-dependent parts all lie within this distance (points, measured from the
    /// host's corners) and the rest of each edge is straight: a size change then keeps every strip's picture,
    /// stretched like a nine-slice (corners at their drawn size, only the straight middle grows) instead of
    /// redrawing, and one redraw follows once the size has been still for `settleDelay` (or `settle()`).
    let cornerExtent: CGFloat?
    /// How long a size must stay unchanged before a sliced strip is redrawn at it.
    static let settleDelay: TimeInterval = 0.12
    /// (Tests) Draws the strips' pictures at this many pixels per point instead of the window's backing scale. The
    /// outline tests read the pictures at 2 px per point; on a 1x display (a non-Retina external screen) the real
    /// pictures are 1 px per point, and reading them at 2x interpolates every pixel (a 1 pt checker blurs to an even
    /// grey), so those tests ask for 2x pictures to compare like with like. Nil in the app.
    nonisolated(unsafe) static var pictureScaleOverride: CGFloat?
    private var settleWork: DispatchWorkItem?
    /// The pictures on the strips were drawn at a size that can be sliced.
    private var drawnSliceable = false
    /// (Tests) Redraws that came from settling (not from `redraw()`).
    private(set) var settledRedraws = 0
    private let artwork: Artwork
    private let strips = (0..<4).map { _ in EdgeStripView() }

    /// `depth` must cover everything `artwork` paints inside the edges (corner arcs, strokes, offset shadows),
    /// `outset` everything it paints outside them.
    init(depth: CGFloat, outset: CGFloat = 0, cornerExtent: CGFloat? = nil, artwork: @escaping Artwork) {
        self.depth = depth
        self.outset = outset
        self.cornerExtent = cornerExtent
        self.artwork = artwork
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        strips.forEach(addSubview)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// (Tests) How many times the host asked for a redraw.
    private(set) var redrawRequests = 0

    /// Redraws every strip (the host's look changed).
    func redraw() {
        settleWork?.cancel()
        settleWork = nil
        redrawRequests += 1
        strips.forEach { $0.markDirty() }
    }

    /// Redraws now if a size change is waiting to be drawn (a transition or live resize ended).
    func settle() {
        guard settleWork != nil else { return }
        settledRedraws += 1
        redraw()
    }

    /// (Tests) A size change is waiting for its redraw.
    var hasPendingRedraw: Bool { settleWork != nil }

    /// Whether every strip is long enough to keep two corners and a stretchable middle.
    private var canSlice: Bool {
        guard let e = cornerExtent else { return false }
        let o = outset
        return bounds.width + 2 * o > 2 * (e + o) + 8 && bounds.height > 2 * e + 8
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        layoutStrips()
        guard changed else { return }
        if cornerExtent != nil, canSlice, drawnSliceable {
            // Corners keep their drawn size, the middles stretch; the settled size is drawn once it stops changing.
            settleWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.settle() }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
        } else {
            // The artwork depends on the whole size (a corner's place), so every strip redraws.
            redraw()
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        settle()
    }

    private func layoutStrips() {
        let w = bounds.width, h = bounds.height, o = outset
        let dy = min(depth, (h / 2).rounded(.down)), dx = min(depth, (w / 2).rounded(.down))
        strips[0].frame = NSRect(x: -o, y: -o, width: w + 2 * o, height: dy + o)
        strips[1].frame = NSRect(x: -o, y: h - dy, width: w + 2 * o, height: dy + o)
        strips[2].frame = NSRect(x: -o, y: dy, width: dx + o, height: max(0, h - 2 * dy))
        strips[3].frame = NSRect(x: w - dx, y: dy, width: dx + o, height: max(0, h - 2 * dy))
    }

    /// The strip's picture is about to be drawn at its current size: remember where its fixed corner pieces end so
    /// a later size change stretches only the part between them.
    fileprivate func sliceCenter(of strip: EdgeStripView) -> CGRect {
        drawnSliceable = canSlice
        guard let e = cornerExtent, canSlice, let index = strips.firstIndex(where: { $0 === strip }) else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let size = strip.bounds.size
        guard size.width > 0, size.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let o = outset
        // Distance from the strip's own end to the host's corner artwork's far end.
        if index < 2 {
            let inset = e + o
            return CGRect(x: inset / size.width, y: 0, width: max(0.01, 1 - 2 * inset / size.width), height: 1)
        }
        let dy = min(depth, (bounds.height / 2).rounded(.down))
        let inset = max(0, e - dy)
        return CGRect(x: 0, y: inset / size.height, width: 1, height: max(0.01, 1 - 2 * inset / size.height))
    }

    /// (Tests) How many strip pictures were drawn.
    private(set) var drawCount = 0
    /// (Tests) How many pictures were made for the layers (a size change keeps the old one).
    private(set) var layerPictureCount = 0

    /// (Tests) Draws all four strips from the artwork, in the host's coordinates, at the current size, without
    /// touching the layers' pictures: what a redraw would put on screen.
    func drawFresh(in ctx: CGContext) {
        for strip in strips {
            ctx.saveGState()
            ctx.clip(to: strip.frame)
            artwork(ctx, bounds, strip.frame)
            ctx.restoreGState()
        }
    }

    fileprivate func madeLayerPicture() { layerPictureCount += 1 }

    /// (#1020) A strip's picture is made in the window's colour space and Core Animation's native pixel order
    /// (BGRA), as AppKit's own backing stores are. An sRGB / ARGB picture was converted pixel by pixel (vImage) when
    /// Core Animation committed it, every time a strip got a new picture (each Space switch repaints the bezel ring).
    static func pictureColorSpace(for window: NSWindow?) -> CGColorSpace {
        // Only an RGB space can hold the picture (premultiplied ARGB): a grey or CMYK window space would make no context.
        if let space = window?.colorSpace?.cgColorSpace, space.model == .rgb { return space }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    static let pictureBitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    fileprivate func drawStrip(_ strip: EdgeStripView, in ctx: CGContext) {
        drawCount += 1
        ctx.saveGState()
        ctx.translateBy(x: -strip.frame.minX, y: -strip.frame.minY)
        ctx.clip(to: strip.frame)
        artwork(ctx, bounds, strip.frame)
        ctx.restoreGState()
    }
}

private final class EdgeStripView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The picture on the layer, and whether the host asked for a new one. AppKit marks a layer-backed view for
    /// display whenever its size changes, whatever its redraw policy (#635: the "frozen" strips were redrawn on
    /// every frame anyway), so the picture is made here by hand: `updateLayer` only draws when `isDirty`.
    private var isDirty = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func markDirty() {
        isDirty = true
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        markDirty()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        markDirty()
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard isDirty || layer?.contents == nil, let owner = superview as? EdgeStripsView,
              bounds.width > 0, bounds.height > 0 else { return }
        let scale = EdgeStripsView.pictureScaleOverride ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let w = Int((bounds.width * scale).rounded(.up)), h = Int((bounds.height * scale).rounded(.up))
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: EdgeStripsView.pictureColorSpace(for: window),
                                  bitmapInfo: EdgeStripsView.pictureBitmapInfo) else { return }
        // y down, like the flipped view the artwork was written for.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        owner.madeLayerPicture()
        owner.drawStrip(self, in: ctx)
        NSGraphicsContext.current = previous
        // (#642) A new picture or slice never cross-fades or slides, even inside an animation group that allows
        // implicit animation (a layout animation): the layer's contents are swapped, not animated.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer?.contents = ctx.makeImage()
        layer?.contentsCenter = owner.sliceCenter(of: self)
        layer?.contentsScale = scale
        layer?.contentsGravity = .resize
        isDirty = false
    }

    /// `cacheDisplay` (snapshots) draws through here, at the current size.
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let owner = superview as? EdgeStripsView else { return }
        owner.drawStrip(self, in: ctx)
    }
}
