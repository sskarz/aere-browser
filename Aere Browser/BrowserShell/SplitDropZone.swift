//
//  SplitDropZone.swift
//  Aere Browser
//
//  (M15a) Drag a sidebar tab into the page card to open it as a Split View pane, as in Arc. While a sidebar drag
//  is over the card, the half of the card (or of the pane under the pointer) the tab would take is shown as a
//  paper wash with an inked, hand-drawn outline and one short red cursor tick on the edge the new pane opens
//  from. Dropping there splits:
//  - one tab shown: the nearest edge of the card decides — left / right make a side-by-side split with the new
//    tab on that side, top / bottom a stacked one. The card's middle (half its width and height) does nothing;
//  - a split shown: the middle of a pane (half its width and height) replaces that pane, as in Arc — the whole
//    pane is washed and the red tick sits in its centre; the dropped tab takes the pane's place (layout and sizes
//    kept) and the replaced tab goes back to being a normal tab in the sidebar, still loaded. Elsewhere in the
//    pane, its half along the split's own axis (left / right side by side and in the grid, top / bottom stacked)
//    puts the new tab before or after that pane. A full split (4 panes) takes no more panes, but still replaces.
//  The dropped tab's live web view joins the split like any other pane (reparented, never reloaded).
//
//  `SplitDropZoneView` (`aere.splitDropZone`, accessibility value the target: "left", "bottom", "pane:1:right",
//  "pane:2:replace"…)
//  draws the zone. In the app it is also the AppKit drag destination over the card while a sidebar drag is on
//  (the web view below would take the drag's URL otherwise); under the XCTest host the sidebar routes its
//  in-process drag here through the window (`SidebarView.dragElsewhere`).
//

import AppKit
import Foundation
import SwiftUI

/// Where a tab dropped on the page card goes.
struct SplitDropTarget: Equatable, CustomStringConvertible {
    enum Edge: String { case left, right, top, bottom }

    /// The pane the pointer is over (nil: no split yet, the whole card).
    var paneIndex: Int?
    /// The edge the new pane opens along; nil = the tab replaces pane `paneIndex` (dropped on its middle).
    var edge: Edge?
    /// The new tab's place in the split's pane order (a replacement: the pane's own).
    var insertIndex: Int
    /// The layout of a new split (an existing split keeps its own).
    var layout: SplitLayout
    /// The highlighted zone, in the page card's (`WebViewHostContainerView`) coordinates.
    var zone: CGRect

    var replacesPane: Bool { edge == nil }

    var description: String {
        let action = edge?.rawValue ?? "replace"
        return paneIndex.map { "pane:\($0):\(action)" } ?? action
    }

    /// The middle of a pane or of the card: half its width and half its height, centred.
    static func middle(of rect: NSRect) -> NSRect { rect.insetBy(dx: rect.width / 4, dy: rect.height / 4) }
}

extension WebViewHostContainerView {
    /// The drop target under `point` (window coordinates): the nearest card edge when one tab is shown full-card
    /// (its middle: nothing), else the pane under the pointer — replaced from its middle, else split at its half.
    /// Nil off the card, over the start page or an Easel, or off the middle of a full split's pane. Which tab may
    /// be dropped is the window's call.
    func splitDropTarget(atWindowPoint point: NSPoint) -> SplitDropTarget? {
        let local = convert(point, from: nil)
        let card = dropZone.frame
        guard card.contains(local) else { return nil }
        if isShowingSplit {
            let split = splitView
            guard let index = split.paneIndex(atWindowPoint: point) else { return nil }
            let pane = convert(split.panes[index].frame, from: split)
            let p = convert(point, from: nil)
            if SplitDropTarget.middle(of: pane).contains(p) {
                return SplitDropTarget(paneIndex: index, edge: nil, insertIndex: index, layout: split.kind, zone: pane)
            }
            guard split.panes.count < SplitGroup.maxPanes else { return nil }
            if split.kind == .vertical {
                let top = p.y < pane.midY
                let zone = top ? NSRect(x: pane.minX, y: pane.minY, width: pane.width, height: pane.height / 2)
                    : NSRect(x: pane.minX, y: pane.midY, width: pane.width, height: pane.height / 2)
                return SplitDropTarget(paneIndex: index, edge: top ? .top : .bottom, insertIndex: top ? index : index + 1,
                                       layout: .vertical, zone: zone)
            }
            let left = p.x < pane.midX
            let zone = left ? NSRect(x: pane.minX, y: pane.minY, width: pane.width / 2, height: pane.height)
                : NSRect(x: pane.midX, y: pane.minY, width: pane.width / 2, height: pane.height)
            return SplitDropTarget(paneIndex: index, edge: left ? .left : .right, insertIndex: left ? index : index + 1,
                                   layout: split.kind, zone: zone)
        }
        guard hostedTab != nil, hostedEasel == nil, !SplitDropTarget.middle(of: card).contains(local) else { return nil }
        // The nearest edge, measured as a fraction of the card's size (so a wide card still offers top and bottom).
        let fx = (local.x - card.minX) / max(1, card.width), fy = (local.y - card.minY) / max(1, card.height)
        let distances: [(SplitDropTarget.Edge, CGFloat)] = [(.left, fx), (.right, 1 - fx), (.top, fy), (.bottom, 1 - fy)]
        let edge = distances.min { $0.1 < $1.1 }!.0
        let zone: NSRect = switch edge {
        case .left: NSRect(x: card.minX, y: card.minY, width: card.width / 2, height: card.height)
        case .right: NSRect(x: card.midX, y: card.minY, width: card.width / 2, height: card.height)
        case .top: NSRect(x: card.minX, y: card.minY, width: card.width, height: card.height / 2)
        case .bottom: NSRect(x: card.minX, y: card.midY, width: card.width, height: card.height / 2)
        }
        return SplitDropTarget(paneIndex: nil, edge: edge, insertIndex: edge == .left || edge == .top ? 0 : 1,
                               layout: edge == .left || edge == .right ? .horizontal : .vertical, zone: zone)
    }
}

/// The drop-zone highlight over the page card. Hidden unless a sidebar drag is on; draws nothing until a target is
/// shown. Never takes clicks; in the app it takes sidebar drags while armed (`onUpdate` / `onDrop`).
final class SplitDropZoneView: ScribbleDrawnView {
    private(set) var target: SplitDropTarget?
    /// A sidebar drag is on (the zone covers the card as a drag destination).
    private(set) var isArmed = false
    /// AppKit dragging session over the zone: the item and the point (window coordinates); nil point = left.
    var onUpdate: ((UUID, NSPoint?) -> Bool)?
    var onDrop: ((UUID, NSPoint) -> Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.splitDropZone", label: "Split View drop zone")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityValue("")
        isHidden = true
        registerForDraggedTypes([.aereSidebarItem])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Clicks always reach the page; only an armed zone stands in the way of drags (see the file comment).
    override func hitTest(_ point: NSPoint) -> NSView? {
        isArmed && NSEvent.pressedMouseButtons != 0 ? super.hitTest(point) : nil
    }

    func arm(_ armed: Bool) {
        isArmed = armed
        if !armed { show(nil) }
        isHidden = !armed
    }

    /// Shows `target`'s zone (nil clears it).
    func show(_ target: SplitDropTarget?) {
        guard target != self.target else { return }
        let old = self.target
        self.target = target
        setAccessibilityValue(target?.description ?? "")
        needsDisplay = true
        glide(from: old)
    }

    /// (Ink spring) The zone pops up a little smaller, and springs from one place to the next. The whole picture moves: it
    /// is drawn once at its new place.
    private func glide(from old: SplitDropTarget?) {
        guard let layer else { return }
        typealias T = AereMotion.Timing.SplitSpring
        let key = "aere.split.zone", fade = "aere.split.zoneFade"
        guard let zone = target.map({ convert($0.zone, from: superview) }), zone.width > 0, zone.height > 0,
              let plan = ToastMotion.plan(for: self), !plan.reduced else {
            layer.removeAnimation(forKey: key)
            layer.removeAnimation(forKey: fade)
            return
        }
        let from: CGRect
        if let old { from = convert(old.zone, from: superview) } else {
            from = zone.insetBy(dx: zone.width * (1 - T.zoneFrom) / 2, dy: zone.height * (1 - T.zoneFrom) / 2)
            ToastMotion.add(ToastMotion.basic("opacity", from: 0, to: 1, duration: T.zoneIn), to: layer, key: fade)
        }
        // From the place it has on screen, also in the middle of another glide.
        let shown = old == nil ? CATransform3DIdentity : (layer.presentation()?.transform ?? CATransform3DIdentity)
        let sx = from.width / zone.width, sy = from.height / zone.height
        let start = CATransform3DConcat(CATransform3D(m11: sx, m12: 0, m13: 0, m14: 0, m21: 0, m22: sy, m23: 0, m24: 0,
                                                      m31: 0, m32: 0, m33: 1, m34: 0, m41: from.minX - zone.minX * sx,
                                                      m42: from.minY - zone.minY * sy, m43: 0, m44: 1), shown)
        ToastMotion.add(ToastMotion.spring("transform", from: NSValue(caTransform3D: start), to: AereMotion.identityTransform,
                                           zeta: T.zoneDamping, omega: T.zoneOmega, duration: T.zoneSettle), to: layer, key: key)
    }

    // MARK: NSDraggingDestination (the app)

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let id = SidebarView.draggedItemID(sender) else { return [] }
        return onUpdate?(id, sender.draggingLocation) == true ? .move : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let sender, let id = SidebarView.draggedItemID(sender) { _ = onUpdate?(id, nil) } else { show(nil) }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let id = SidebarView.draggedItemID(sender) else { return false }
        return onDrop?(id, sender.draggingLocation) ?? false
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let target, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let zone = convert(target.zone, from: superview).insetBy(dx: 8, dy: 8)
        let seed = AereTheme.seed(for: "splitDropZone.\(target.edge?.rawValue ?? "replace")")
        let face = ScribblePen.roughRoundedRect(zone, radius: AereTheme.cornerRadius, seed: seed, wobble: 0.5,
                                                outline: false).cgPath
        // A paper wash over the page (no blur, no gradient), its dot grid, then the hand-drawn outline.
        ctx.addPath(face)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark).copy(alpha: 0.82)!)
        ctx.fillPath()
        ctx.saveGState()
        ctx.addPath(face)
        ctx.clip()
        if let tile = ScribbleTexture.dots(AereTheme.Swatch.dots.cgColor(dark: dark), spacing: 12, dot: 1.5,
                                           scale: window?.backingScaleFactor ?? 2) {
            ctx.draw(tile, in: CGRect(x: zone.minX, y: zone.minY, width: 12, height: 12), byTiling: true)
        }
        ctx.restoreGState()
        ctx.addPath(ScribblePen.roughRoundedRect(zone, radius: AereTheme.cornerRadius, seed: seed, wobble: 0.5,
                                                 outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        if target.replacesPane {
            // A replacement covers the whole pane: a second, thinner pass of the pen inside the first sets it apart
            // from an edge's half at a glance.
            ctx.addPath(ScribblePen.roughRoundedRect(zone.insetBy(dx: 6, dy: 6), radius: AereTheme.cornerRadius,
                                                     seed: seed &+ 1, wobble: 0.5, outline: true).cgPath)
            ctx.setLineWidth(AereTheme.line / 2)
            ctx.strokePath()
        }
        // The one red accent: a short cursor tick in the middle of the edge the new pane opens along, or (a
        // replacement) a taller one in the centre of the pane, where the dropped page will sit.
        let tick: (CGPoint, CGPoint) = switch target.edge {
        case nil: (CGPoint(x: zone.midX, y: zone.midY - 14), CGPoint(x: zone.midX, y: zone.midY + 14))
        case .left: (CGPoint(x: zone.maxX, y: zone.midY - 9), CGPoint(x: zone.maxX, y: zone.midY + 9))
        case .right: (CGPoint(x: zone.minX, y: zone.midY - 9), CGPoint(x: zone.minX, y: zone.midY + 9))
        case .top: (CGPoint(x: zone.midX - 9, y: zone.maxY), CGPoint(x: zone.midX + 9, y: zone.maxY))
        case .bottom: (CGPoint(x: zone.midX - 9, y: zone.minY), CGPoint(x: zone.midX + 9, y: zone.minY))
        }
        ctx.move(to: tick.0)
        ctx.addLine(to: tick.1)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker)
        ctx.strokePath()
    }
}
