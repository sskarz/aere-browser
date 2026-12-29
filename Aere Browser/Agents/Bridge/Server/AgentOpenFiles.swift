//
//  AgentOpenFiles.swift
//  Aere Browser
//
//  (2026-12-29) macOS lets a program opened from the Dock have 256 files open. Each agent that runs takes a few of them (the
//  pipes to its program, its connection to Aere's socket) beside what the browser itself needs, so with a few dozen agents at
//  once nothing could be opened any more. The system lets every program raise its own number up to the hard limit.
//

import Darwin

nonisolated enum AgentOpenFiles {
    static let wanted: rlim_t = 8_192

    /// Called when the agents' socket opens. Never lowers what is there.
    static func makeRoom() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < wanted else { return }
        limit.rlim_cur = min(wanted, limit.rlim_max)
        setrlimit(RLIMIT_NOFILE, &limit)
    }
}
