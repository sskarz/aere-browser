//
//  AIQueue.swift
//  Aere Browser
//
//  (M16a) One AI request at a time (the system serialises model requests anyway, so a background job would delay the
//  user's), ordered by `AIPriority` then arrival.
//    • A higher-priority submission cancels the running lower-priority job and requeues it (it starts over; a
//      stream's snapshots restart from the beginning).
//    • `cancel(_:)` stops a queued or running job for good.
//    • A job's `deadline` is an absolute date and is enforced at all times: already past at submit or dequeue =
//      `.timedOut` without running; reached while QUEUED = the job leaves `pending` at its deadline and completes
//      `.timedOut` (it never runs); reached while RUNNING = the job is cancelled and completes `.timedOut`. A
//      preempted job that is requeued keeps its original deadline.
//    • Timers: the running job's deadline sleep, plus at most ONE timer for the earliest deadline among pending jobs
//      (armed only while some pending job has a deadline, re-armed when jobs come or go, cancelled when none
//      remain). An empty queue, or one whose jobs have no deadline, holds no timer.
//  The queue knows nothing about models: a job is a re-runnable closure plus a completion.
//

import Foundation

@MainActor
final class AIQueue {
    final class Job {
        let id = UUID()
        let priority: AIPriority
        let sequence: Int
        let deadline: Date?
        let run: @Sendable () async throws -> Void
        let complete: @MainActor (Result<Void, AIFailure>) -> Void
        fileprivate(set) var task: Task<Void, Never>?
        fileprivate(set) var preempted = false
        fileprivate(set) var cancelRequested = false
        /// How many times this job was preempted and restarted.
        fileprivate(set) var restarts = 0

        fileprivate init(priority: AIPriority, sequence: Int, deadline: Date?,
                         run: @escaping @Sendable () async throws -> Void,
                         complete: @escaping @MainActor (Result<Void, AIFailure>) -> Void) {
            self.priority = priority
            self.sequence = sequence
            self.deadline = deadline
            self.run = run
            self.complete = complete
        }
    }

    private(set) var running: Job?
    private(set) var pending: [Job] = []
    private var nextSequence = 0
    /// Called whenever the running job or the pending list changes.
    var onChange: (() -> Void)?
    private var deadlineTimer: Task<Void, Never>?
    private var deadlineTimerDate: Date?
    /// True while the pending-deadline timer exists (test hook).
    var hasDeadlineTimer: Bool { deadlineTimer != nil }

    var isIdle: Bool { running == nil && pending.isEmpty }
    /// Ids in the order they will run (the running one first).
    var order: [UUID] { (running.map { [$0.id] } ?? []) + pending.map(\.id) }

    /// Queues a job; returns its id (for `cancel`).
    @discardableResult
    func submit(priority: AIPriority, deadline: Date?, run: @escaping @Sendable () async throws -> Void,
                complete: @escaping @MainActor (Result<Void, AIFailure>) -> Void) -> UUID {
        nextSequence += 1
        let job = Job(priority: priority, sequence: nextSequence, deadline: deadline, run: run, complete: complete)
        if let deadline, deadline <= Date() {
            complete(.failure(.timedOut))
            return job.id
        }
        insert(job)
        if let running, priority > running.priority, !running.preempted {
            running.preempted = true
            running.task?.cancel()
        }
        startNextIfIdle()
        onChange?()
        return job.id
    }

    func cancel(_ id: UUID) {
        if let index = pending.firstIndex(where: { $0.id == id }) {
            let job = pending.remove(at: index)
            job.complete(.failure(.cancelled))
            rearmDeadlineTimer()
            onChange?()
        } else if let running, running.id == id {
            running.cancelRequested = true
            running.task?.cancel()
        }
    }

    // MARK: Internals

    private func insert(_ job: Job) {
        let index = pending.firstIndex { ($0.priority, -$0.sequence) < (job.priority, -job.sequence) } ?? pending.endIndex
        pending.insert(job, at: index)
    }

    private func startNextIfIdle() {
        defer { rearmDeadlineTimer() }
        guard running == nil, !pending.isEmpty else { return }
        let job = pending.removeFirst()
        if let deadline = job.deadline, deadline <= Date() {
            job.complete(.failure(.timedOut))
            startNextIfIdle()
            return
        }
        running = job
        job.task = Task { [weak self] in
            let result = await Self.execute(run: job.run, deadline: job.deadline)
            self?.finished(job, result)
        }
    }

    /// One timer for the earliest deadline among pending jobs; none when no pending job has one.
    private func rearmDeadlineTimer() {
        guard let earliest = pending.compactMap(\.deadline).min() else {
            deadlineTimer?.cancel()
            deadlineTimer = nil
            deadlineTimerDate = nil
            return
        }
        if deadlineTimer != nil, deadlineTimerDate == earliest { return }
        deadlineTimer?.cancel()
        deadlineTimerDate = earliest
        deadlineTimer = Task { [weak self] in
            let wait = earliest.timeIntervalSinceNow
            if wait > 0 {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
            self?.expirePending(armedFor: earliest)
        }
    }

    private func expirePending(armedFor date: Date) {
        guard deadlineTimerDate == date else { return }
        deadlineTimer = nil
        deadlineTimerDate = nil
        let now = Date()
        let due = pending.filter { ($0.deadline ?? .distantFuture) <= now }
            .sorted { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
        pending.removeAll { job in due.contains { $0 === job } }
        for job in due { job.complete(.failure(.timedOut)) }
        rearmDeadlineTimer()
        if !due.isEmpty { onChange?() }
    }

    private func finished(_ job: Job, _ result: Result<Void, Error>) {
        running = nil
        switch result {
        case .success:
            job.complete(.success(()))
        case .failure(let error):
            if job.cancelRequested {
                job.complete(.failure(.cancelled))
            } else if job.preempted, error is CancellationError || (error as? AIFailure) == .cancelled {
                job.preempted = false
                job.restarts += 1
                job.task = nil
                insert(job)
            } else if let failure = error as? AIFailure {
                job.complete(.failure(failure))
            } else if error is CancellationError {
                job.complete(.failure(.cancelled))
            } else {
                job.complete(.failure(AppleFoundationEngine.failure(from: error)))
            }
        }
        startNextIfIdle()
        onChange?()
    }

    /// Runs the job body, racing the deadline when there is one.
    private nonisolated static func execute(run: @escaping @Sendable () async throws -> Void,
                                            deadline: Date?) async -> Result<Void, Error> {
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await run() }
                if let deadline {
                    group.addTask {
                        try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                        throw AIFailure.timedOut
                    }
                }
                try await group.next()
                group.cancelAll()
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}
