//
//  PagePrints.swift
//  Aere Browser
//
//  (2026-12-29) How often a page may open the print window by itself. The iPhone browser uses it too.
//

import Foundation

/// Which of a page's own prints open the print window: one for each press on the page, and those nobody was seen to press for
/// (a "print view" as it opens, a press made by VoiceOver or in the page that opened this one) with a longer and longer wait
/// between them. So a page that prints over and over holds nobody.
nonisolated struct PagePrints: Equatable, Sendable {
    /// How long a press counts (a site may make a PDF first), and the longest wait.
    static let minute: TimeInterval = 60

    /// The last press that has had its print. Times are the system's uptime, like a press's.
    private var spentPress: TimeInterval?
    private var unpressed = 0
    private var lastAt: TimeInterval?

    /// 2, 8, 32, then 60 seconds.
    private var wait: TimeInterval { min(Self.minute, 2 * pow(4, TimeInterval(max(0, min(unpressed, 4) - 1)))) }

    mutating func mayPrint(lastPress: TimeInterval?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let lastPress, now - lastPress <= Self.minute, lastPress > spentPress ?? -.infinity {
            spentPress = lastPress
        } else if let lastAt, now - lastAt < wait {
            return false
        } else {
            unpressed += 1
        }
        lastAt = now
        return true
    }

    /// Whether a print that isn't known to be a PDF's may be one all the same: a PDF came into a frame at `pdfAt`, and no
    /// press after that asks for this print. (A long PDF has no time limit: it may still be loading.)
    static func mayBePDF(at pdfAt: TimeInterval?, lastPress: TimeInterval?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let pdfAt else { return false }
        guard let lastPress, lastPress > pdfAt else { return true }
        return now - lastPress > 2
    }

    /// The print window is gone (it may have stood there for long).
    mutating func ended(now: TimeInterval = ProcessInfo.processInfo.systemUptime) { lastAt = now }

    /// A press or an address the person opened led to a new page.
    mutating func personOpenedPage() {
        unpressed = 0
        lastAt = nil
    }
}
