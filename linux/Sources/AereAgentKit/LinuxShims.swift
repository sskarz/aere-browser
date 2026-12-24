//
//  LinuxShims.swift
//
//  (Linux host, 2026-12-23) What the shared files use from Apple's `os`, for Linux.
//

import Foundation

#if !canImport(os)
/// The same few calls as Apple's: a value behind a lock.
nonisolated final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State
    init(initialState: State) { state = initialState }

    func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}
#endif

#if !canImport(Darwin)
/// Whether a number read from JSON was `true` or `false`, asked the way the shared files do.
typealias CFTypeRef = AnyObject
nonisolated func CFBooleanGetTypeID() -> Int { 1 }
nonisolated func CFGetTypeID(_ value: CFTypeRef) -> Int {
    guard let number = value as? NSNumber else { return 0 }
    return String(cString: number.objCType) == "c" ? 1 : 0
}
#endif
