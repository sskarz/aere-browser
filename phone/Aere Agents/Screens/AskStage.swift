//
//  AskStage.swift
//  Aere Agents
//
//  A question, larger: it grows out of the card that was pressed, over whatever is on screen, and goes back into it
//  (docs/features/iphone-look.md).
//

import AerePhoneKit
import Foundation
import SwiftUI

struct AskStage: View {
    let asking: Asking
    @State private var isOpen = false
    /// In front of the card it grows out of, which is still there: the one goes over into the other.
    @State private var isSeen = false
    /// Pulled down by its head.
    @State private var pulled: CGFloat = 0
    /// How high all of it would be.
    @State private var fits = AskFits()
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.clockStrip) private var strip
    @Environment(\.homeRoom) private var homeRoom

    var body: some View {
        GeometryReader { space in
            let whole = whole(space), from = source(space) ?? whole.insetBy(dx: whole.width * 0.06, dy: whole.height * 0.06)
            let now = isOpen || isCalm ? whole.offsetBy(dx: 0, dy: pulled) : from
            ZStack {
                Color.black.opacity(isOpen ? 0.34 : 0).ignoresSafeArea().onTapGesture { close() }.accessibilityHidden(true)
                Group {
                    if let link = app.shown[asking.mac] { AskScreen(link: link, project: asking.project, chat: asking.chat, close: close) } else { Color.clear }
                }
                .environment(fits)
                // Laid out as large as it gets: nothing is counted as read that wasn't on screen.
                .frame(width: whole.width, height: whole.height, alignment: .top)
                .frame(width: max(1, now.width), height: max(1, now.height), alignment: .top)
                .clipShape(.rect(cornerRadius: isOpen ? 24 : 18, style: .continuous))
                .background { InkSurface(corner: isOpen ? 24 : 18, shadow: 5) }
                // Not over the button that closes it.
                .overlay(alignment: .top) { Color.clear.frame(height: 40).contentShape(.rect).padding(.trailing, 60).gesture(pull).accessibilityHidden(true) }
                .opacity(isSeen ? 1 : 0)
                .position(x: now.midX, y: now.midY)
            }
            .animation(isCalm ? .fade : Feel.far.animation, value: whole)
        }
        .onAppear {
            withAnimation(.easeOut(duration: isCalm ? 0.2 : 0.12)) { isSeen = true }
            withAnimation(isCalm ? .fade : Feel.far.animation, completionCriteria: .logicallyComplete) { isOpen = true } completion: { fits.isAtRest = true }
        }
        .onDisappear { app.deck.release(asking.chat) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .onChange(of: app.shown[asking.mac] == nil) { _, isGone in if isGone { app.asking = nil } }
    }

    private var pull: some Gesture {
        DragGesture(coordinateSpace: .global)
            .onChanged { pulled = $0.translation.height > 0 ? $0.translation.height : $0.translation.height / 8 }
            .onEnded { drag in
                if drag.translation.height > 110 || drag.predictedEndTranslation.height > 320 { close() } else { withAnimation(Feel.far.animation) { pulled = 0 } }
            }
    }

    private func close() {
        guard isOpen else { return }
        // It stays until the Mac has the answer: if that fails, it says so here.
        if fits.isSending { return withAnimation(isCalm ? .fade : Feel.far.animation) { pulled = 0 } }
        Keyboard.putAway()
        withAnimation(isCalm ? .fade : .easeIn(duration: 0.16).delay(0.14)) { isSeen = false }
        withAnimation(isCalm ? .fade : Feel.far.animation, completionCriteria: .logicallyComplete) {
            isOpen = false
            pulled = 0
        } completion: { if app.asking == asking { app.asking = nil } }
    }

    /// Where the card is that was pressed, if it still is on screen.
    private func source(_ space: GeometryProxy) -> CGRect? {
        guard let place = app.places.frames[asking.place] else { return nil }
        let all = space.frame(in: .global), frame = place.offsetBy(dx: -all.minX, dy: -all.minY)
        return frame.intersects(CGRect(origin: .zero, size: space.size)) ? frame : nil
    }

    /// As high as what is in it, and no higher than the screen. On an iPhone it is where the thumb is, on an iPhone Duo in the middle.
    private func whole(_ space: GeometryProxy) -> CGRect {
        // Half open like a book: on one half, and nothing in the bend.
        let left = space.upright?.maxX ?? 0, top: CGFloat = app.coach.isRunning && app.showsCoach ? 68 : 0, room = CGSize(width: space.size.width - left, height: space.size.height - top)
        let isLow = strip == nil && space.size.width < 500, width = min(room.width - 24, 460), height = min(room.height - 16, max(230, fits.height))
        // Down to where the bar ends that it covers. Over a keyboard it only stands on that.
        let down = space.safeAreaInsets.bottom > homeRoom + 1 ? -4 : homeRoom - Floating.belowBar(homeRoom)
        return CGRect(x: left + (room.width - width) / 2, y: top + (isLow ? room.height - height + down : (room.height - height) / 2), width: width, height: height)
    }
}

/// What its parts need. The head is always there.
@Observable
final class AskFits {
    static let head: CGFloat = 60
    /// Very high until they are known: then the first layout has the whole screen.
    var content: CGFloat = 2000
    var buttons: CGFloat = 0
    var notice: CGFloat = 0
    /// An answer is on its way.
    var isSending = false
    /// It has grown out of its card.
    var isAtRest = false
    var height: CGFloat { Self.head + content + buttons + notice }
}
