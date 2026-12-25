//
//  Panes.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  (iPhone Duo, 2026-12-23) An open iPhone Duo has room for the list and what was picked from it (docs/features/iphone-app.md, "iPhone Duo").
//

import Foundation
import SwiftUI
import UIKit

/// The list beside what was picked from it. `main` is the same view with and without the list, so what is written or scrolled there stays
/// while the phone is opened, closed or folded.
struct Panes<Side: View, Main: View>: View {
    let showsSide: Bool
    /// What stands at the bottom of the screen, as iOS's box for finding in a page does, would cover the end of the list.
    var sideClearsKeyboard = false
    @ViewBuilder let side: Side
    @ViewBuilder let main: Main
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.clockCorner) private var corner
    @Environment(\.clockStrip) private var strip

    var body: some View {
        GeometryReader { space in
            // Half open like a book: one on each half, and nothing in the bend.
            let fold = showsSide ? space.upright : nil
            HStack(spacing: 0) {
                if showsSide {
                    side.frame(width: fold?.minX ?? min(textSize.isAccessibilitySize ? 340 : 272, space.size.width * 0.42))
                        .padding(.trailing, fold?.width ?? 0)
                        // What is written is on the other side.
                        .ignoresSafeArea(sideClearsKeyboard ? [] : .keyboard, edges: .bottom)
                        .environment(\.topRow, strip != nil ? .free : corner.map { TopRow(corner: $0, isInPane: $0.isLeading) })
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                main.frame(maxWidth: .infinity, maxHeight: .infinity).environment(\.bend, showsSide ? nil : space.upright)
                    .environment(\.topRow, strip != nil ? .free : corner.map { TopRow(corner: $0, isInPane: !showsSide || !$0.isLeading) })
            }
        }
    }
}

extension GeometryProxy {
    /// The bend of a phone that is half open, where it runs from top to bottom.
    var upright: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).map(\.frame).first { $0.height > $0.width && $0.minX > 0 }
    }
}

/// An open iPhone Duo that stands upright has the clock, the battery and its camera in one corner, not in a row from side to side.
nonisolated struct ClockCorner: Equatable {
    /// From the corner of the screen.
    let size: CGSize
    let isLeading: Bool
}

/// The row beside that corner, which is free for a page or a list. `taken`: how much of its width the corner has, none in a pane that is beside it.
struct TopRow: Equatable {
    let height: CGFloat
    let taken: CGFloat
    let isLeading: Bool

    init(corner: ClockCorner, isInPane: Bool) {
        height = corner.size.height
        taken = isInPane ? corner.size.width : 0
        isLeading = corner.isLeading
    }

    /// Beside iOS's strip nothing is at the top.
    static let free = TopRow(corner: ClockCorner(size: .zero, isLeading: false), isInPane: false)
}

nonisolated private extension GeometryProxy {
    /// For a view as large as the screen.
    var clockCorner: ClockCorner? {
        guard #available(iOS 27.1, *) else { return nil }
        // (The camera is a second one inside the first.)
        let frames = reservedRegions(kind: .occlusion).map(\.frame).filter { $0.minY < 4 }
        guard let first = frames.first else { return nil }
        let all = frames.reduce(first) { $0.union($1) }, isLeading = all.minX < 4
        // In the middle, as on other iPhones: that is no corner.
        guard isLeading || all.maxX > size.width - 4, all.width < size.width / 2 else { return nil }
        return ClockCorner(size: CGSize(width: isLeading ? all.maxX : size.width - all.minX, height: all.maxY), isLeading: isLeading)
    }

    /// Only the camera in it, with a little room around. An open iPhone Duo names none.
    var duoCamera: ClockCorner? {
        guard #available(iOS 27.1, *), let hole = reservedRegions(kind: .occlusion).map(\.frame).first(where: { $0.minY >= 4 && $0.maxY < 100 && ($0.maxX < 100 || $0.minX > size.width - 100) }) else { return nil }
        let isLeading = hole.midX < size.width / 2
        return ClockCorner(size: CGSize(width: (isLeading ? hole.maxX : size.width - hole.minX) + 8, height: hole.maxY + 8), isLeading: isLeading)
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

@available(iOS 27.1, *)
private struct FindsClockStrip: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge
    func body(content: Content) -> some View { content.environment(\.clockStrip, edge) }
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
    @Entry var topRow: TopRow?
    /// The bend, where one page runs across it.
    @Entry var bend: CGRect?
}

extension View {
    func findsClockCorner() -> some View { modifier(FindsClockCorner()) }

    /// Up into the row beside the clock, for what scrolls. In a pane that has the clock, only as far as the clock.
    func startsAtTop(_ row: TopRow?) -> some View { ignoresSafeArea(.container, edges: row?.taken == 0 ? .top : []) }

    /// No strip with the clock at the side of an iPhone Duo, as iOS has it: the width is the app's. The clock lies over the app then, unless it is hidden too.
    @ViewBuilder func withoutStrip() -> some View {
        if #available(iOS 27.1, *) { toolbarVerticalBehavior(.disabled) } else { self }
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
        return swipe !== navigationController.interactiveContentPopGestureRecognizer || isFromEdgeBesideList(swipe, in: navigationController.view)
    }

    /// The usual swipe starts at the edge of the screen. Beside its list a page has its own edge, and iOS's other swipe, which starts anywhere, counts from there.
    private func isFromEdgeBesideList(_ swipe: UIGestureRecognizer, in page: UIView) -> Bool {
        guard let pan = swipe as? UIPanGestureRecognizer, let window = page.window, page.bounds.width < window.bounds.width else { return false }
        let start = pan.location(in: page).x - pan.translation(in: page).x
        return (page.effectiveUserInterfaceLayoutDirection == .rightToLeft ? page.bounds.width - start : start) < 30
    }
}
