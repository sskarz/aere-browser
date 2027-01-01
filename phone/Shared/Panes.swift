//
//  Panes.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  (iPhone Duo, 2026-12-23) What an iPhone Duo has that no other phone has: a bend, a strip with the clock at its side, or a corner with it
//  (docs/features/iphone-app.md, "iPhone Duo").
//

import Foundation
import SwiftUI
import UIKit

extension GeometryProxy {
    /// The bend of a phone that is half open, where it runs from top to bottom. Beside another app it is at this one's edge: nothing to give way to.
    var upright: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).map(\.frame).first { $0.height > $0.width && $0.minX > 0 && $0.maxX < size.width - 1 }
    }
}

extension View {
    /// The bend in this page where it runs from side to side (the phone stands half open like a laptop), and the page's size. The phone's keyboard
    /// doesn't count: it would cover the bend. Last: how far below the top of the screen the page starts.
    func lyingBend(_ found: @escaping (CGRect?, CGSize, CGFloat) -> Void) -> some View {
        background {
            Color.clear
                .onGeometryChange(for: LyingBend.self) { space in
                    guard #available(iOS 27.1, *) else { return LyingBend(size: space.size, top: 0) }
                    return LyingBend(place: space.reservedRegions(kind: .division).map(\.frame).first { $0.width > $0.height && $0.minY > 0 && $0.maxY < space.size.height - 1 }, size: space.size, top: space.frame(in: .global).minY)
                } action: { found($0.place, $0.size, $0.top) }
                .ignoresSafeArea(.keyboard)
                .accessibilityHidden(true)
        }
    }
}

private nonisolated struct LyingBend: Equatable, Sendable {
    var place: CGRect?
    var size: CGSize
    var top: CGFloat
}

nonisolated enum Panes {
    /// Two stand beside each other from this width on. An open iPhone Duo that is upright has 669, and iOS calls that wide too: a page beside a sidebar was
    /// cramped there. On its side it has 867 beside the strip with the clock, and a large iPhone more than 800.
    static let leastWidth: CGFloat = 700
}

/// An open iPhone Duo that stands upright has the clock and the battery in one corner, not in a row from side to side. (Its camera is under the display.)
/// Keeps `minY` and `maxY` distinct from `size.height` so fractional origins and tight status glyph frames stay exact.
nonisolated struct ClockCorner: Equatable {
    /// From the corner of the screen (`height` is the corner depth from the top edge for flush callers like `PageScreen`).
    let size: CGSize
    let isLeading: Bool
    /// Top and bottom edges of the reserved region in screen coordinates.
    let minY: CGFloat
    let maxY: CGFloat
    /// Exact measured center Y of an isolated side-edge camera cutout (`duoCamera`); `nil` for corner status regions.
    let measuredCenterY: CGFloat?
    var centerY: CGFloat { measuredCenterY ?? ((minY + maxY) / 2) }

    init(size: CGSize, isLeading: Bool, minY: CGFloat = 0, maxY: CGFloat? = nil, measuredCenterY: CGFloat? = nil) {
        self.size = size
        self.isLeading = isLeading
        self.minY = minY
        self.maxY = maxY ?? size.height
        self.measuredCenterY = measuredCenterY
    }
}

/// The row beside that corner, which is free for a page or a list. `taken`: how much of its width the corner has, none in a pane that is beside it.
struct TopRow: Equatable {
    let height: CGFloat
    let minY: CGFloat
    let maxY: CGFloat
    let taken: CGFloat
    let isLeading: Bool
    var centerY: CGFloat { (minY + maxY) / 2 }

    init(corner: ClockCorner, isInPane: Bool) {
        height = corner.size.height
        minY = corner.minY
        maxY = corner.maxY
        taken = isInPane ? corner.size.width : 0
        isLeading = corner.isLeading
    }

    /// Beside iOS's strip nothing is at the top.
    static let free = TopRow(corner: ClockCorner(size: .zero, isLeading: false), isInPane: false)
}

nonisolated private struct CornerMatch {
    let corner: ClockCorner
    let isTight: Bool
}

nonisolated private enum CornerGeometry {
    /// Maximum gap between glyph frames that belong to one tight status cluster (clock + Wi-Fi/battery ring).
    /// Keeps an isolated camera cutout beside the status row (closed iPhone Duo) as its own cluster.
    static let tightClusterGap: CGFloat = 24

    static func gap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let dx = max(0, max(a.minX, b.minX) - min(a.maxX, b.maxX))
        let dy = max(0, max(a.minY, b.minY) - min(a.maxY, b.maxY))
        return max(dx, dy)
    }

    static func tightClusters(of frames: [CGRect]) -> [[CGRect]] {
        var clusters: [[CGRect]] = []
        for frame in frames {
            var touching: [Int] = []
            for (index, cluster) in clusters.enumerated() where cluster.contains(where: { gap($0, frame) <= tightClusterGap }) {
                touching.append(index)
            }
            if touching.isEmpty {
                clusters.append([frame])
                continue
            }
            var merged = [frame]
            for index in touching.reversed() {
                merged.append(contentsOf: clusters.remove(at: index))
            }
            clusters.append(merged)
        }
        return clusters
    }
}

nonisolated private extension GeometryProxy {
    /// For a view as large as the screen. Mirrors `PhoneTopBarLayout.cornerRegion(from:in:)` (kept local so `Aere Browser` does not link `AerePhoneKit`).
    /// Prefers flush top-corner regions (`minY < 4`), falling back to tight status glyph clusters (`minY >= 4 && maxY < 120`, clustered within
    /// 24 pt, width >= 60 pt) while ignoring the centered Dynamic Island and isolated side camera holes (`duoCamera`).
    var clockCorner: ClockCorner? { cornerMatch()?.corner }

    private func cornerMatch() -> CornerMatch? {
        guard #available(iOS 27.1, *) else { return nil }
        let occlusion = reservedRegions(kind: .occlusion).map(\.frame)
        let flush = occlusion.filter { $0.minY < 4 }
        if let first = flush.first {
            // (The camera is a second one inside the first.)
            let all = flush.reduce(first) { $0.union($1) }, isLeading = all.minX < 4
            // In the middle, as on other iPhones: that is no corner. Nor is the clock's whole row: while an iPhone turns, iOS still names it as it was upright, on a screen that is wide already.
            if isLeading || all.maxX > size.width - 4, max(all.width, all.height) < min(size.width, size.height) / 2 {
                return CornerMatch(corner: ClockCorner(size: CGSize(width: isLeading ? all.maxX : size.width - all.minX, height: all.maxY), isLeading: isLeading, minY: all.minY, maxY: all.maxY), isTight: false)
            }
        }
        let upper = occlusion.filter { $0.minY >= 4 && $0.maxY < 120 }
        let half = size.width / 2
        for isLeading in [true, false] {
            let side = upper.filter { isLeading ? $0.midX < half : $0.midX >= half }
            let clusters = CornerGeometry.tightClusters(of: side)
                .map { $0.dropFirst().reduce($0[0]) { $0.union($1) } }
                .sorted { isLeading ? $0.minX < $1.minX : $0.maxX > $1.maxX }
            for all in clusters {
                let nearEdge = isLeading ? all.minX < 36 : all.maxX > size.width - 36
                guard nearEdge, all.width >= 60, max(all.width, all.height) < min(size.width, size.height) / 2 else { continue }
                return CornerMatch(corner: ClockCorner(size: CGSize(width: isLeading ? all.maxX : size.width - all.minX, height: all.maxY), isLeading: isLeading, minY: all.minY, maxY: all.maxY), isTight: true)
            }
        }
        return nil
    }

    /// Only the isolated side camera cutout in it, with a little room around. Mirrors `PhoneTopBarLayout.sideCamera(from:in:)`.
    /// Preserves the exact unpadded `hole.midY` in `measuredCenterY` so side-strip top bars can lock to the real camera baseline,
    /// and excludes a rect belonging to a *tight* status glyph cluster (a Wi-Fi ring without a flush corner). A flush corner keeps its
    /// camera cutout: a closed iPhone Duo has both the status row and the camera in the same corner.
    var duoCamera: ClockCorner? {
        guard #available(iOS 27.1, *) else { return nil }
        var statusRect: CGRect?
        if let status = cornerMatch(), status.isTight {
            let corner = status.corner
            statusRect = CGRect(x: corner.isLeading ? 0 : size.width - corner.size.width, y: corner.minY, width: corner.size.width, height: max(0, corner.maxY - corner.minY))
        }
        guard let hole = reservedRegions(kind: .occlusion).map(\.frame).first(where: {
                  $0.minY >= 4 && $0.maxY < 100 && $0.width < 60 && $0.height < 60 && ($0.maxX < 100 || $0.minX > size.width - 100) && statusRect?.intersects($0) != true
              }) else { return nil }
        let isLeading = hole.midX < size.width / 2
        return ClockCorner(
            size: CGSize(width: (isLeading ? hole.maxX : size.width - hole.minX) + 8, height: hole.maxY + 8),
            isLeading: isLeading,
            minY: hole.minY,
            maxY: hole.maxY,
            measuredCenterY: hole.midY
        )
    }
}

private struct FindsClockCorner: ViewModifier {
    @State private var corner: ClockCorner?
    @State private var camera: ClockCorner?
    /// Once one of its corners was seen: without the clock an open one has none.
    @State private var isDuo = false
    func body(content: Content) -> some View {
        content.findsClockStrip().environment(\.clockCorner, corner).environment(\.duoCamera, camera).environment(\.isDuo, isDuo)
            .onChange(of: corner != nil || camera != nil, initial: true) { _, isSeen in if isSeen { isDuo = true } }
            // (Measured inside, where it is as large as the screen. Outside of `ignoresSafeArea` it is only as large as the safe area.)
            .background { Color.clear.onGeometryChange(for: ClockCorner?.self) { $0.clockCorner } action: { corner = $0 }.onGeometryChange(for: ClockCorner?.self) { $0.duoCamera } action: { camera = $0 }.ignoresSafeArea().accessibilityHidden(true) }
    }
}

/// The part of the strip that iOS leaves for an app's own buttons: how far it is from the edges of the screen.
nonisolated struct StripBar: Equatable {
    /// Of the buttons in it.
    static let width: CGFloat = 46
    let top: CGFloat
    let bottom: CGFloat
    /// From the edge that the strip is at.
    let side: CGFloat
}

@available(iOS 27.1, *)
private struct FindsClockStrip: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge
    @State private var bar: StripBar?
    func body(content: Content) -> some View {
        content.environment(\.clockStrip, edge).environment(\.stripBar, edge == nil ? nil : bar)
            .background { if let edge { FindsStripBar(edge: edge) { bar = $0 }.ignoresSafeArea().accessibilityHidden(true) } }
            // The next strip is in another posture: its buttons don't come from this place.
            .onChange(of: edge) { if edge == nil { bar = nil } }
    }
}

/// Nothing to see: it lies where iOS lays out a bar of an app's own in the strip, and says so whenever that moves, as it does when a call comes in.
@available(iOS 27.1, *)
private struct FindsStripBar: UIViewRepresentable {
    let edge: HorizontalEdge
    let found: (StripBar) -> Void

    func makeUIView(context: Context) -> StripBarView { StripBarView() }
    func updateUIView(_ view: StripBarView, context: Context) {
        view.found = found
        view.edge = edge
    }
}

@available(iOS 27.1, *)
private final class StripBarView: UIView {
    var found: (StripBar) -> Void = { _ in }
    var edge: HorizontalEdge? { didSet { if edge != oldValue { pin() } } }
    private let bar = UIView()
    private var pins: [NSLayoutConstraint] = []
    private var last: StripBar?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func pin() {
        NSLayoutConstraint.deactivate(pins)
        let edge: NSDirectionalRectEdge = edge == .leading ? .leading : .trailing
        let room = layoutGuide(for: .bar(onEdge: edge, extent: StripBar.width))
        pins = [bar.leadingAnchor.constraint(equalTo: room.leadingAnchor), bar.trailingAnchor.constraint(equalTo: room.trailingAnchor), bar.topAnchor.constraint(equalTo: room.topAnchor), bar.bottomAnchor.constraint(equalTo: room.bottomAnchor)]
        NSLayoutConstraint.activate(pins)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frame = bar.frame
        guard !frame.isEmpty else { return }
        let now = StripBar(top: frame.minY, bottom: bounds.maxY - frame.maxY, side: edge == .leading ? frame.minX : bounds.maxX - frame.maxX)
        guard now != last else { return }
        last = now
        // (Not while SwiftUI lays out.)
        Task { found(now) }
    }
}

extension EnvironmentValues {
    /// Nil on every phone that has no such corner, or has it at the bottom.
    @Entry var clockCorner: ClockCorner?
    /// The corner with the camera of a closed iPhone Duo. It stays the same whether the clock is there or not.
    @Entry var duoCamera: ClockCorner?
    @Entry var isDuo = false
    /// The side with iOS's strip: closed, and open on its side, an iPhone Duo has the clock, Wi-Fi and battery one below the other there. iOS keeps the
    /// app's screens clear of it, as of any edge, so all there is to do is to paint what is behind it.
    @Entry var clockStrip: HorizontalEdge?
    /// Nil without that strip.
    @Entry var stripBar: StripBar?
    @Entry var topRow: TopRow?
}

extension View {
    func findsClockCorner() -> some View { modifier(FindsClockCorner()) }

    /// No strip with the clock at the side of an iPhone Duo, as iOS has it: the width is the app's. The clock lies over the app then, unless it is hidden too.
    @ViewBuilder func withoutStrip() -> some View {
        if #available(iOS 27.1, *) { toolbarVerticalBehavior(.disabled) } else { self }
    }

    /// The clock goes while `isAway`. Else it is as iOS has it: some phones on their side show none, which `statusBarHidden(false)` would change.
    @ViewBuilder func withoutClock(_ isAway: Bool) -> some View {
        if #available(iOS 27.1, *) { toolbarVisibility(isAway ? .hidden : .automatic, for: .statusBar) } else { self }
    }

    @ViewBuilder fileprivate func findsClockStrip() -> some View {
        if #available(iOS 27.1, *) { modifier(FindsClockStrip()) } else { self }
    }
}

/// iOS turns the swipe from the edge off where a page has no bar at the top. This turns it on again. It belongs on every page of a `NavigationStack`: the one that appears takes over.
struct SwipeBack: UIViewControllerRepresentable {
    /// Whether there is something to go back to.
    let isOn: Bool

    func makeUIViewController(context: Context) -> SwipeBackController { SwipeBackController() }
    func updateUIViewController(_ controller: SwipeBackController, context: Context) { controller.isOn = isOn }
}

final class SwipeBackController: UIViewController, UIGestureRecognizerDelegate {
    var isOn = false

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        takeOver()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        takeOver()
    }

    private func takeOver() {
        for swipe in [navigationController?.interactivePopGestureRecognizer, navigationController?.interactiveContentPopGestureRecognizer] {
            swipe?.delegate = self
            swipe?.isEnabled = true
        }
    }

    /// Never on the first page, and never while another page still comes or goes: UIKit would stop answering.
    func gestureRecognizerShouldBegin(_ swipe: UIGestureRecognizer) -> Bool {
        guard isOn, let navigationController else { return false }
        guard navigationController.viewControllers.count > 1, navigationController.transitionCoordinator == nil else { return false }
        let begins = swipe !== navigationController.interactiveContentPopGestureRecognizer || isFromEdgeBesideList(swipe, in: navigationController.view)
        // The page leaves with the finger: its keyboard is gone before.
        if begins { Keyboard.putAway() }
        return begins
    }

    /// The usual swipe starts at the edge of the screen. Beside its list a page has its own edge, and iOS's other swipe, which starts anywhere, counts from there.
    private func isFromEdgeBesideList(_ swipe: UIGestureRecognizer, in page: UIView) -> Bool {
        guard let pan = swipe as? UIPanGestureRecognizer, let window = page.window, page.bounds.width < window.bounds.width else { return false }
        let start = pan.location(in: page).x - pan.translation(in: page).x
        return (page.effectiveUserInterfaceLayoutDirection == .rightToLeft ? page.bounds.width - start : start) < 30
    }
}
