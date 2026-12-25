//
//  Coach.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  (New look, 2026-12-25) After the first run: a few moves, tried in the real app. One line says what, a finger shows how over and over, and
//  the next one comes when the person did it (docs/features/iphone-first-run.md).
//

import Foundation
import Observation
import SwiftUI

@Observable
final class Coach {
    struct Move: Equatable, Identifiable {
        /// What the app calls it, for `did`.
        let id: String
        let words: String
    }

    private(set) var move: Move?
    /// It was done: the tick is drawn, then the next one comes.
    private(set) var isDone = false
    /// Also between two moves.
    private(set) var isRunning = false
    @ObservationIgnored private var next: [Move] = []
    @ObservationIgnored private var turning: Task<Void, Never>?

    func run(_ moves: [Move], after seconds: Double = 0.6) {
        stop()
        next = moves
        isRunning = !moves.isEmpty
        turning = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.turn() }
        }
    }

    private func turn() {
        isDone = false
        move = next.isEmpty ? nil : next.removeFirst()
        isRunning = move != nil
        guard isRunning else { return }
        // Nobody has to do it. What was left alone goes by itself.
        turning = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func did(_ id: String) {
        // What was tried by itself needn't be shown later.
        next.removeAll { $0.id == id }
        guard move?.id == id, !isDone else { return }
        isDone = true
        turning?.cancel()
        turning = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.move = nil
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.turn() }
        }
    }

    /// It is this one's turn, also while the one before it is being ticked.
    func isNow(_ id: String) -> Bool { move?.id == id || (move == nil || isDone) && next.first?.id == id }

    /// What can't be done any more, on a phone that was folded or opened.
    func leaveOut(_ ids: Set<String>) {
        next.removeAll { ids.contains($0.id) }
        guard let move, ids.contains(move.id), !isDone else { return }
        turning?.cancel()
        turn()
    }

    func stop() {
        turning?.cancel()
        next = []
        isRunning = false
        move = nil
        isDone = false
    }
}

struct CoachCard: View {
    let coach: Coach
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack(alignment: .top) {
            if let move = coach.move {
                HStack(spacing: 8) {
                    Text(move.words).font(.system(.body, design: .rounded, weight: .heavy)).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
                    ZStack {
                        Button { coach.stop() } label: { PenMark(.close, side: 17).opacity(0.7).frame(width: 44, height: 44) }.buttonStyle(.press).opacity(coach.isDone ? 0 : 1).accessibilityLabel("Skip the tips")
                        DrawnTick(isOn: coach.isDone, color: .pictureMoss, side: 32)
                    }
                }
                .foregroundStyle(Color.card)
                .padding(.leading, 18)
                .padding(.trailing, 6)
                .frame(minHeight: 56)
                .background { InkSurface(corner: 17, fill: .ink, shadow: 0) }
                .overlay { InkOutline(corner: 17, color: .card) }
                .accessibilityElement(children: .contain)
                .id(move.id)
                .transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: -90)))
            }
        }
        .frame(maxWidth: 440)
        .animation(isCalm ? .fade : Feel.panel.animation, value: coach.move)
        .animation(.fade, value: coach.isDone)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .sensoryFeedback(.success, trigger: coach.isDone) { _, isDone in isDone }
        .onChange(of: coach.move) { _, move in if let move { AccessibilityNotification.Announcement(move.words).post() } }
    }
}

/// Presses at `from`, and goes to `to` if there is somewhere to go.
struct DrawnFinger: View {
    let from: CGPoint
    let to: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private struct Place { var way = 0.0, press = 0.0, opacity = 0.0 }

    var body: some View {
        let to = isCalm ? from : to ?? from
        KeyframeAnimator(initialValue: Place(), repeating: true) { place in
            ZStack {
                Circle().fill(Color.signal.opacity(0.2 + 0.15 * place.press))
                PenDrawing(data: "M14 2.5C6 1.4 1.8 6.6 2.2 12.6 2.6 18.8 7.4 22.2 12.8 21.8 18.6 21.4 22.2 17 21.8 11.4 21.4 6 18.6 3.2 14 2.5Z", box: CGSize(width: 24, height: 24))
                    .stroke(Color.signal, style: .init(lineWidth: 3, lineCap: .round))
            }
            .frame(width: 52, height: 52)
            .scaleEffect(1.15 - 0.25 * place.press)
            .opacity(place.opacity)
            .position(x: from.x + (to.x - from.x) * place.way, y: from.y + (to.y - from.y) * place.way)
        } keyframes: { _ in
            KeyframeTrack(\.opacity) {
                LinearKeyframe(0, duration: 0.5)
                LinearKeyframe(1, duration: 0.2)
                LinearKeyframe(1, duration: 1.05)
                LinearKeyframe(0, duration: 0.25)
                LinearKeyframe(0, duration: 0.6)
            }
            KeyframeTrack(\.press) {
                LinearKeyframe(0, duration: 0.85)
                CubicKeyframe(1, duration: 0.16)
                LinearKeyframe(1, duration: 0.7)
                CubicKeyframe(0, duration: 0.2)
                LinearKeyframe(0, duration: 0.69)
            }
            KeyframeTrack(\.way) {
                LinearKeyframe(0, duration: 1.05)
                SpringKeyframe(1, duration: 0.7, spring: Feel.far.spring)
                LinearKeyframe(1, duration: 0.85)
                MoveKeyframe(0)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
