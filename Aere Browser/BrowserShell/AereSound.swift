//
//  AereSound.swift
//  Aere Browser
//
//  The one place Aere beeps. Under the XCTest host (or --ui-testing) beeps are counted, not played: the E2E
//  suite runs on the owner's Mac while they work, and tests check state, not sound.
//

import AppKit
import Foundation

enum AereSound {
    /// True when sounds are suppressed (the XCTest host or a UI-testing launch).
    static let isSilenced: Bool = {
        let info = ProcessInfo.processInfo
        return info.environment["XCTestConfigurationFilePath"] != nil || info.arguments.contains("--ui-testing")
    }()

    /// Beeps that were suppressed (tests may read it).
    private(set) static var silencedBeeps = 0

    /// NSSound.beep(), except under tests.
    static func beep() {
        if isSilenced {
            silencedBeeps += 1
        } else {
            NSSound.beep()
        }
    }
}
