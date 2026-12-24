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

    var body: some View {
        GeometryReader { space in
            // Half open like a book: one on each half, and nothing in the bend.
            let fold = showsSide ? space.upright : nil
            HStack(spacing: 0) {
                if showsSide {
                    side.frame(width: fold?.minX ?? min(340, space.size.width * 0.42))
                        .padding(.trailing, fold?.width ?? 0)
                        // What is written is on the other side.
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                main.frame(maxWidth: .infinity, maxHeight: .infinity)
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
    /// Where iOS puts an app's buttons one below the other: closed or open on its side, an iPhone Duo has them beside the page. Nil: above and below it.
    @Entry var barEdge: HorizontalEdge?
}

extension View {
    @ViewBuilder func findsBarEdge() -> some View {
        if #available(iOS 27.1, *) { modifier(BarEdge()) } else { self }
    }
}

@available(iOS 27.1, *)
private struct BarEdge: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge
    func body(content: Content) -> some View { content.environment(\.barEdge, edge) }
}
