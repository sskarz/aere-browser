import Foundation

/// (Tab import 2026-12-19) Writes a Chromium session file ("SNSS" command log, `<profile>/Sessions/Session_<time>`) the
/// way Chromium's session service does (components/sessions/core/session_service_commands.cc): a header, then commands
/// of a little-endian uint16 size, a uint8 id and the contents, plain structs or a "pickle" (uint32 payload size, then
/// 4-byte-aligned fields). Tests build Chrome, Brave, Edge… sessions with it instead of shipping binary files.
nonisolated struct ChromiumSessionFixture {
    /// Who writes the file. Vivaldi 8.3 has two commands of its own at 25 and 26, so Chromium's from 25 up move up by two;
    /// Opera 142 ends a rewrite with 252 and uses 255 for its own tab data (both seen in real files, 2026-12-21).
    enum Dialect { case chromium, vivaldi, opera }

    private(set) var bytes: [UInt8]
    private let dialect: Dialect

    /// `marker`: the empty command Chromium writes once a rewrite is complete (255; Opera 252); a format 3 file without it is
    /// skipped. Written first here, though a real browser writes it after the rewrite: the reader only asks whether it is there.
    init(version: Int32 = 3, marker: Bool = true, dialect: Dialect = .chromium) {
        bytes = []
        self.dialect = dialect
        Self.append(int32: 0x5353_4E53, to: &bytes)
        Self.append(int32: version, to: &bytes)
        if marker && version != 1 { command(dialect == .opera ? 252 : 255, []) }
    }

    var data: Data { Data(bytes) }

    private static func append(int32 value: Int32, to out: inout [UInt8]) {
        let raw = UInt32(bitPattern: value)
        out += [UInt8(raw & 255), UInt8(raw >> 8 & 255), UInt8(raw >> 16 & 255), UInt8(raw >> 24 & 255)]
    }

    private static func append(uint64 value: UInt64, to out: inout [UInt8]) {
        for i in 0..<8 { out.append(UInt8(value >> (8 * UInt64(i)) & 255)) }
    }

    private static func pad(_ out: inout [UInt8]) {
        while out.count % 4 != 0 { out.append(0) }
    }

    private static func append(string: String, to out: inout [UInt8]) {
        let utf8 = Array(string.utf8)
        append(int32: Int32(utf8.count), to: &out)
        out += utf8
        pad(&out)
    }

    private static func append(string16: String, to out: inout [UInt8]) {
        let units = Array(string16.utf16)
        append(int32: Int32(units.count), to: &out)
        for unit in units { out += [UInt8(unit & 255), UInt8(unit >> 8)] }
        pad(&out)
    }

    /// Any command: size (contents + the id byte), id, contents.
    mutating func command(_ id: UInt8, _ contents: [UInt8]) {
        let size = contents.count + 1
        let written = dialect == .vivaldi && (25..<252).contains(id) ? id + 2 : id
        bytes += [UInt8(size & 255), UInt8(size >> 8 & 255), written] + contents
    }

    /// The browser's own data about a window or tab (a pickle: id, text), as Vivaldi (25) and Opera (255) write it.
    mutating func ownData(_ target: Int32, _ text: String) {
        var body: [UInt8] = []
        Self.append(int32: target, to: &body)
        Self.append(string: text, to: &body)
        var contents: [UInt8] = []
        Self.append(int32: Int32(body.count), to: &contents)
        contents += body
        let size = contents.count + 1
        bytes += [UInt8(size & 255), UInt8(size >> 8 & 255), dialect == .opera ? 255 : 25] + contents
    }

    private mutating func ints(_ id: UInt8, _ values: Int32...) {
        var contents: [UInt8] = []
        for value in values { Self.append(int32: value, to: &contents) }
        command(id, contents)
    }

    private mutating func pickle(_ id: UInt8, _ body: [UInt8]) {
        var contents: [UInt8] = []
        Self.append(int32: Int32(body.count), to: &contents)
        command(id, contents + body)
    }

    mutating func setWindowType(window: Int32, type: Int32 = 0) { ints(9, window, type) }
    mutating func setTabWindow(window: Int32, tab: Int32) { ints(0, window, tab) }
    mutating func setTabIndex(tab: Int32, index: Int32) { ints(2, tab, index) }
    mutating func selectNavigation(tab: Int32, index: Int32) { ints(7, tab, index) }
    mutating func pruneFromBack(tab: Int32, index: Int32) { ints(5, tab, index) }
    mutating func pruneFromFront(tab: Int32, count: Int32) { ints(11, tab, count) }
    mutating func prune(tab: Int32, index: Int32, count: Int32) { ints(24, tab, index, count) }

    mutating func setPinned(tab: Int32, _ pinned: Bool = true) {
        var contents: [UInt8] = []
        Self.append(int32: tab, to: &contents)
        contents += [pinned ? 1 : 0, 0, 0, 0]
        command(12, contents)
    }

    mutating func tabClosed(tab: Int32) { closed(16, tab) }
    mutating func windowClosed(window: Int32) { closed(17, window) }

    private mutating func closed(_ id: UInt8, _ target: Int32) {
        var contents: [UInt8] = []
        Self.append(int32: target, to: &contents)
        contents += [0, 0, 0, 0]
        Self.append(uint64: 13_380_000_000_000_000, to: &contents)
        command(id, contents)
    }

    /// A navigation as Chromium writes it: tab, index, virtual URL, title, then page state, transition, type mask,
    /// referrer and more (read past by Aere).
    mutating func navigation(tab: Int32, index: Int32, url: String, title: String) {
        var body: [UInt8] = []
        Self.append(int32: tab, to: &body)
        Self.append(int32: index, to: &body)
        Self.append(string: url, to: &body)
        Self.append(string16: title, to: &body)
        Self.append(string: "page-state", to: &body)
        Self.append(int32: 1, to: &body)
        Self.append(int32: 0, to: &body)
        Self.append(string: "", to: &body)
        pickle(6, body)
    }

    /// A tab's group (`group` nil = taken out of its group): tab, 4 bytes padding, token high and low, has_group, padding.
    mutating func setGroup(tab: Int32, group: (high: UInt64, low: UInt64)?) {
        var contents: [UInt8] = []
        Self.append(int32: tab, to: &contents)
        contents += [0, 0, 0, 0]
        Self.append(uint64: group?.high ?? 0, to: &contents)
        Self.append(uint64: group?.low ?? 0, to: &contents)
        contents += [group == nil ? 0 : 1, 0, 0, 0, 0, 0, 0, 0]
        command(25, contents)
    }

    /// A group's title (SetTabGroupMetadata2): token, title, color, collapsed, saved.
    mutating func groupTitle(_ group: (high: UInt64, low: UInt64), _ title: String) {
        var body: [UInt8] = []
        Self.append(uint64: group.high, to: &body)
        Self.append(uint64: group.low, to: &body)
        Self.append(string16: title, to: &body)
        Self.append(int32: 3, to: &body)
        Self.append(int32: 0, to: &body)
        Self.append(int32: 0, to: &body)
        pickle(27, body)
    }

    /// A normal window with one tab per address, in order, each showing its only page.
    mutating func window(_ window: Int32, tabs: [(id: Int32, url: String, title: String)]) {
        setWindowType(window: window)
        for (position, tab) in tabs.enumerated() {
            setTabWindow(window: window, tab: tab.id)
            setTabIndex(tab: tab.id, index: Int32(position))
            navigation(tab: tab.id, index: 0, url: tab.url, title: tab.title)
            selectNavigation(tab: tab.id, index: 0)
        }
    }
}
