//
//  SchemelessAddresses.swift
//  Aere Browser
//
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation
import Synchronization

/// Addresses `AddressResolver` built from text typed without a scheme (`example.com` → `https://example.com`), so
/// the tab can fall back to http when https fails — what the user typed never named https. Bounded (the newest
/// 32); `AddressResolver` is nonisolated, so this is lock-protected.
nonisolated enum SchemelessAddresses {
    private static let recent = Mutex<[URL]>([])
    static let capacity = 32

    static func note(_ url: URL) {
        recent.withLock { list in
            list.removeAll { $0 == url }
            list.append(url)
            if list.count > capacity { list.removeFirst(list.count - capacity) }
        }
    }

    static func contains(_ url: URL) -> Bool { recent.withLock { $0.contains(url) } }

    static func forget() { recent.withLock { $0.removeAll() } }
}
