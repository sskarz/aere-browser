//
//  Rising.swift
//  Aere Browser (iPhone)
//
//  The tabs and the search come up over the page, only as high as what is in them.
//

import Foundation
import SwiftUI

/// Over the page while something stands before it. A press on it goes back to the page, or from a search to the tabs when there is none.
struct PageShade: View {
    let close: () -> Void
    var body: some View {
        Button(action: close) { Color.black.opacity(0.28).contentShape(.rect) }.buttonStyle(.plain).ignoresSafeArea().accessibilityLabel("Close")
    }
}

extension View {
    /// From the bottom, in a paper that goes on under the keyboard and the edge of the screen. Some of the page stays free to press.
    func rising(on paper: some View) -> some View {
        modifier(Rising(paper: paper))
    }
}

private struct Rising<Paper: View>: ViewModifier {
    let paper: Paper
    @Environment(\.clockStrip) private var strip

    func body(content: Content) -> some View {
        // (The clock's strip beside it stays the page's: its letters are as dark or light as the page needs them.)
        content
            .background { paper.clipShape(RisingEdge.shape).overlay { RisingEdge() }.ignoresSafeArea(edges: strip == .trailing ? [.bottom, .leading] : strip == .leading ? [.bottom, .trailing] : [.bottom, .horizontal]) }
            .padding(.top, 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// Dark paper over a dark page needs a line to be seen.
private struct RisingEdge: View {
    static let shape = UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
    @Environment(\.colorScheme) private var scheme
    // (Its other sides are outside the screen, except where it ends at the clock's strip.)
    var body: some View { if scheme == .dark { Self.shape.stroke(Color.ink.opacity(0.22), lineWidth: 1).padding([.horizontal, .bottom], -1) } }
}

extension View {
    /// A list that doesn't fit ends softly at the top, not in the middle of a letter. (What fits has nothing there: `padding(.top, 12)`.)
    func softTop() -> some View {
        mask { VStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 12); Color.black } }
    }
}

/// A scroll view as high as what is in it, or as there is room for.
struct AsHighAsNeeded: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? whole.width, height: min(whole.height, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
