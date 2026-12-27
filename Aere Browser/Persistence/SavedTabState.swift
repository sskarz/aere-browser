//
//  SavedTabState.swift
//  Aere Browser
//
//  (2026-12-26) What WebKit says of a tab (`WKWebView.interactionState`: what is behind Back, how far each page was scrolled),
//  as it may be written to disk: without the forms that were sent, and on the Mac without what was typed. WebKit has no public
//  way to leave them out, so this reads its format (LegacySessionStateCoding.cpp: a version, then a property list with a packed
//  tree of frames per page). A page it can't read keeps its address and title only, which WebKit takes too; a state it can't
//  read isn't kept, and the tab loads its page anew.
//

import Foundation

nonisolated enum SavedTabState {
    /// Nil: nothing of it can be kept. The same bytes come back when there is nothing to leave out.
    static func forDisk(_ state: Data, keepsTyped: Bool = false) -> Data? {
        let version = state.prefix(4)
        guard version.elementsEqual([0, 0, 0, 2]),
              var top = try? PropertyListSerialization.propertyList(from: state.dropFirst(4), format: nil) as? [String: Any] else { return nil }
        guard let given = top[historyKey] else { return state }
        guard var history = given as? [String: Any] else { return nil }
        guard let pages = history[pagesKey] else { return state }
        guard var pages = pages as? [[String: Any]] else { return nil }
        var isChanged = false
        for index in pages.indices {
            guard let packed = pages[index][packedKey] else { continue }
            var frames = PackedFrames(packed as? Data ?? Data(), keepsTyped: keepsTyped)
            let isRead = (try? frames.rewrite()) != nil
            guard !isRead || frames.leftOut else { continue }
            pages[index][packedKey] = isRead ? Data(frames.output) : nil
            isChanged = true
        }
        guard isChanged else { return state }
        history[pagesKey] = pages
        top[historyKey] = history
        return (try? PropertyListSerialization.data(fromPropertyList: top, format: .binary, options: 0)).map { Data(version) + $0 }
    }

    private static let historyKey = "SessionHistory", pagesKey = "SessionHistoryEntries", packedKey = "SessionHistoryEntryData"
}

/// One page's frames, written again value by value: each value stands at a multiple of its size, so nothing can be cut out in place.
nonisolated private struct PackedFrames {
    private struct Unreadable: Error {}

    private let input: [UInt8]
    private let keepsTyped: Bool
    private var position = 0
    private(set) var output: [UInt8] = []
    private(set) var leftOut = false

    init(_ data: Data, keepsTyped: Bool) {
        input = Array(data)
        self.keepsTyped = keepsTyped
        output.reserveCapacity(input.count)
    }

    mutating func rewrite() throws {
        _ = try copyNumber(UInt64.self)
        guard try copyNumber(UInt32.self) == 2 else { throw Unreadable() }
        try frame(depth: 0)
        guard position == input.count else { throw Unreadable() }
    }

    private mutating func frame(depth: Int) throws {
        guard depth < 100 else { throw Unreadable() }
        let children = try copyNumber(UInt64.self)
        // (A wrong count ends at the end of the bytes.)
        var child: UInt64 = 0
        while child < children {
            try copyText()
            try copyText()
            try frame(depth: depth + 1)
            child += 1
        }
        _ = try copyNumber(Int64.self)
        try typed()
        try sentForm()
        _ = try copyNumber(Int64.self)
        try copyText()  // the page it came from
        for _ in 0..<3 { _ = try copyNumber(UInt32.self) }  // scrolled to x and y, page scale
        if try copyFlag() { try copyBytes() }  // history.state
        try copyText()
        #if os(iOS)
        for _ in 0..<12 { _ = try copyNumber(UInt32.self) }  // what is seen of it, and its sizes
        _ = try copyFlag()
        #endif
    }

    /// What was typed into the page's fields. A password shown with a site's "Show password" is a plain field to WebKit.
    private mutating func typed() throws {
        let count = try number(UInt64.self)
        put(keepsTyped ? count : 0)
        var index: UInt64 = 0
        while index < count {
            let text = try self.text()
            if keepsTyped { put(text) } else { leftOut = true }
            index += 1
        }
    }

    /// The body of the request that made the page.
    private mutating func sentForm() throws {
        let kind = try text(), isThere = try flag()
        guard isThere else {
            put(kind)
            return put(UInt8(0))
        }
        leftOut = true
        put(Text(length: .max, bytes: []))
        put(UInt8(0))
        _ = try flag()
        _ = try bytes()
        let parts = try number(UInt64.self)
        var part: UInt64 = 0
        while part < parts {
            switch try number(UInt32.self) {
            case 0: _ = try bytes()
            case 1:  // a file
                _ = try text()
                _ = try text()
                _ = try flag()
                for _ in 0..<3 { _ = try number(UInt64.self) }
            case 2: _ = try text()
            default: throw Unreadable()
            }
            part += 1
        }
        _ = try flag()
        _ = try number(Int64.self)
    }

    // MARK: Reading

    /// `length` in UTF-16 units; `UInt32.max`: no text at all, and no bytes follow.
    private struct Text {
        var length: UInt32
        var bytes: ArraySlice<UInt8>
    }

    private mutating func take(_ count: Int, at alignment: Int) throws -> ArraySlice<UInt8> {
        let start = (position + alignment - 1) / alignment * alignment
        guard count >= 0, start <= input.count, count <= input.count - start else { throw Unreadable() }
        position = start + count
        return input[start..<position]
    }

    private mutating func number<T: FixedWidthInteger>(_: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        // (Little endian, as every Mac and iPhone writes it.)
        return try take(size, at: size).reversed().reduce(0) { $0 << 8 | T(truncatingIfNeeded: $1) }
    }

    private mutating func flag() throws -> Bool { try number(UInt8.self) != 0 }

    private mutating func bytes() throws -> ArraySlice<UInt8> {
        guard let count = Int(exactly: try number(UInt64.self)) else { throw Unreadable() }
        return try take(count, at: 1)
    }

    private mutating func text() throws -> Text {
        let length = try number(UInt32.self)
        guard length != .max else { return Text(length: length, bytes: []) }
        guard try number(UInt64.self) == UInt64(length) * 2 else { throw Unreadable() }
        return Text(length: length, bytes: try take(Int(length) * 2, at: 2))
    }

    // MARK: Writing

    private mutating func put(_ bytes: some Collection<UInt8>, at alignment: Int) {
        while output.count % alignment != 0 { output.append(0) }
        output.append(contentsOf: bytes)
    }

    private mutating func put<T: FixedWidthInteger>(_ number: T) {
        withUnsafeBytes(of: number.littleEndian) { put($0, at: MemoryLayout<T>.size) }
    }

    private mutating func put(_ text: Text) {
        put(text.length)
        guard text.length != .max else { return }
        put(UInt64(text.bytes.count))
        put(text.bytes, at: 2)
    }

    private mutating func copyNumber<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let value = try number(type)
        put(value)
        return value
    }

    private mutating func copyFlag() throws -> Bool { try copyNumber(UInt8.self) != 0 }
    private mutating func copyText() throws { put(try text()) }
    private mutating func copyBytes() throws {
        let value = try bytes()
        put(UInt64(value.count))
        put(value, at: 1)
    }
}
