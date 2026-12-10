//
//  ObservationLoop.swift
//  Aere Browser
//
//  Re-runs a closure whenever any @Observable property it read changes (withObservationTracking, re-armed
//  after each change). AppKit views use it to bind to one tab's TabWebState, so a title change redraws that
//  tab's row only. Changes are coalesced: one re-run per main-actor turn no matter how many writes.
//

import Foundation
import Observation

@MainActor
final class ObservationLoop {
    private let body: () -> Void
    private var isCancelled = false
    private var isScheduled = false

    init(_ body: @escaping () -> Void) {
        self.body = body
        run()
    }

    func cancel() { isCancelled = true }

    private func run() {
        isScheduled = false
        guard !isCancelled else { return }
        withObservationTracking {
            body()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.schedule() }
        }
    }

    private func schedule() {
        guard !isScheduled, !isCancelled else { return }
        isScheduled = true
        run()
    }
}
