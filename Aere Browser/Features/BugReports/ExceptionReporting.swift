//
//  ExceptionReporting.swift
//  Aere Browser
//
//  (Report Bug) AppKit catches an Objective-C exception thrown while it handles an event, logs it and carries on; the part of
//  Aere that threw just stops working. `-[NSApplication reportException:]` is where it lands: this swaps in a version that
//  tells `BugReportCenter` (which offers "Report Bug") and then does what AppKit always does. A public method, swapped once.
//

import AppKit
import ObjectiveC

@MainActor
enum ExceptionReporting {
    private(set) static var isInstalled = false

    static func install() {
        guard !isInstalled,
              let original = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.reportException(_:))),
              let replacement = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.aereReportException(_:)))
        else { return }
        method_exchangeImplementations(original, replacement)
        isInstalled = true
    }
}

extension NSApplication {
    /// After `ExceptionReporting.install()` this runs as `reportException(_:)`, and calling it calls AppKit's own.
    /// Nonisolated: AppKit can report an exception from any thread; `BugReportCenter` hops to the main thread itself.
    @objc dynamic nonisolated func aereReportException(_ exception: NSException) {
        BugReportCenter.exceptionCaught(name: exception.name.rawValue, reason: exception.reason,
                                        stack: exception.callStackSymbols)
        aereReportException(exception)
    }
}
