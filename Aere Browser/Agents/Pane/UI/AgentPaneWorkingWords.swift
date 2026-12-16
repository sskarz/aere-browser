//
//  AgentPaneWorkingWords.swift
//  Aere Browser
//
//  (Progress phrases, 2026-12-16) Like Claude Code's rotating "spinner verbs", the working mark writes a playful
//  phrase while an agent works, a new one every few seconds, picked at random. Claude Code's own list ships in its
//  proprietary package ("All rights reserved"), so this is Aere's own list in the same spirit, on Aere's paper, ink
//  and flight theme. What the agent actually does stays beside it in plain words ("reading files · 12 s").
//

import Foundation

enum AgentPaneWorkingWords {
    /// Aere's phrases (each ends with "…" when shown).
    static let all: [String] = [
        "Inking", "Sketching", "Doodling", "Scribbling", "Penciling it in", "Jotting it down", "Dog-earing pages",
        "Flipping pages", "Sharpening pencils", "Folding paper planes", "Smoothing the paper", "Blotting the ink",
        "Underlining", "Filling the margins", "Connecting the dots", "Drawing arrows", "Making a list",
        "Checking it twice", "Leafing through", "Cross-referencing", "Annotating", "Outlining", "Drafting",
        "Polishing", "Tidying up", "Untangling", "Following the thread", "Piecing it together", "Musing",
        "Chewing the pencil", "Catching a thought", "Chasing an idea", "Gathering thoughts", "Lining things up",
        "Sorting the pile", "Shuffling index cards", "Pinning notes up", "Taking flight", "Gliding",
        "Catching an updraft", "Charting a course", "Plotting the route", "Reading the wind", "Stirring the inkwell",
        "Refilling the pen", "Turning a new leaf", "Squinting at it", "Erasing gently", "Rummaging",
        "Thinking in ink", "Sketching it out", "Writing between the lines", "Tracing the outline", "Clipping it together",
    ]

    /// How long one phrase stays (seconds).
    static let holdSeconds: TimeInterval = 4

    /// A random phrase that isn't one of `recent` (the last few shown), with its "…".
    static func next(avoiding recent: [String], random: () -> Int = { Int.random(in: 0..<Int.max) }) -> String {
        let recentSet = Set(recent)
        let fresh = all.map { $0 + "…" }.filter { !recentSet.contains($0) }
        let pool = fresh.isEmpty ? all.map { $0 + "…" } : fresh
        return pool[random() % pool.count]
    }
}
