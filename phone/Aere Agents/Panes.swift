//
//  Panes.swift
//  Aere Agents
//
//  (iPhone Duo, 2026-12-23) An open iPhone Duo has room for the list and what was picked from it (docs/features/iphone-app.md, "iPhone Duo").
//

import Foundation
import SwiftUI

/// The list beside what was picked from it. `main` is the same view with and without the list, so what is written or scrolled there stays
/// while the phone is opened, closed or folded.
struct Panes<Side: View, Main: View>: View {
    let showsSide: Bool
    @ViewBuilder let side: Side
    @ViewBuilder let main: Main
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        GeometryReader { space in
            // Half open like a book: one on each half, and nothing in the bend.
            let fold = showsSide ? space.upright : nil
            HStack(spacing: 0) {
                if showsSide {
                    side.frame(width: fold?.minX ?? min(textSize.isAccessibilitySize ? 340 : 272, space.size.width * 0.42))
                        .padding(.trailing, fold?.width ?? 0)
                        // What is written is on the other side.
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                main.frame(maxWidth: .infinity, maxHeight: .infinity).environment(\.bend, showsSide ? nil : space.upright)
            }
        }
    }
}

private extension GeometryProxy {
    /// The bend of a phone that is half open, where it runs from top to bottom.
    var upright: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).map(\.frame).first { $0.height > $0.width && $0.minX > 0 }
    }
}

extension EnvironmentValues {
    /// The bend, where one page runs across it.
    @Entry var bend: CGRect?
}

extension View {
    /// No strip of buttons beside the page, as iOS has it on a closed iPhone Duo: the width is the page's. Everything to press is in a `FloatingBar`.
    @ViewBuilder func withoutSideBar() -> some View {
        if #available(iOS 27.1, *) { toolbarVerticalBehavior(.disabled) } else { self }
    }
}
