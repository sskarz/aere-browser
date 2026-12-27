import Foundation
import Testing
@testable import AereBrowserKit

/// WebKit's own packing (LegacySessionStateCoding.cpp, as on the Mac), by hand: what a real page gives is tried in the Mac app's
/// `SavedTabStateUnitTests`.
enum SavedStates {
    struct Page {
        var address: String
        var typed: [String] = []
        /// The body of the form that made the page, and a file sent with it.
        var form: Data?
        var file: String?
        /// history.state
        var object: Data?
        var frames: [Page] = []
    }

    private struct Packer {
        var bytes: [UInt8] = []

        mutating func put(_ data: some Collection<UInt8>, at alignment: Int) {
            while bytes.count % alignment != 0 { bytes.append(0) }
            bytes.append(contentsOf: data)
        }
        mutating func put<T: FixedWidthInteger>(_ number: T) { withUnsafeBytes(of: number.littleEndian) { put($0, at: MemoryLayout<T>.size) } }
        mutating func put(_ data: Data) {
            put(UInt64(data.count))
            put(data, at: 1)
        }
        mutating func put(_ text: String?) {
            guard let text else { return put(UInt32.max) }
            put(UInt32(text.utf16.count))
            put(UInt64(text.utf16.count * 2))
            put(text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }, at: 2)
        }

        mutating func put(_ page: Page) {
            put(UInt64(page.frames.count))
            for frame in page.frames {
                put(frame.address)
                put(frame.address)
                put(frame)
            }
            put(Int64(7))
            put(UInt64(page.typed.count))
            page.typed.forEach { put($0) }
            let isForm = page.form != nil || page.file != nil
            put(isForm ? "application/x-www-form-urlencoded" : nil)
            put(UInt8(isForm ? 1 : 0))
            if isForm {
                put(UInt8(0))
                put(Data("boundary".utf8))
                put(UInt64((page.form == nil ? 0 : 1) + (page.file == nil ? 0 : 1)))
                if let form = page.form {
                    put(UInt32(0))
                    put(form)
                }
                if let file = page.file {
                    put(UInt32(1))
                    put(file)
                    put(String?.none)
                    put(UInt8(0))
                    put(Int64(0))
                    put(Int64(-1))
                    put(Double(0).bitPattern)
                }
                put(UInt8(1))
                put(Int64(99))
            }
            put(Int64(8))
            put("https://before.example/")
            put(UInt32(0))
            put(UInt32(640))
            put(Float(1).bitPattern)
            put(UInt8(page.object == nil ? 0 : 1))
            if let object = page.object { put(object) }
            put("_top")
        }
    }

    static func packed(_ page: Page) -> Data {
        var packer = Packer()
        packer.put(UInt64(0))
        packer.put(UInt32(2))
        packer.put(page)
        return Data(packer.bytes)
    }

    static func state(packed pages: [(address: String, data: Data?)]) -> Data {
        let entries = pages.map { page in
            var entry: [String: Any] = ["SessionHistoryEntryURL": page.address, "SessionHistoryEntryTitle": "A page", "SessionHistoryEntryOriginalURL": page.address]
            entry["SessionHistoryEntryData"] = page.data
            return entry
        }
        let list: [String: Any] = ["SessionHistory": ["SessionHistoryVersion": 1, "SessionHistoryCurrentIndex": entries.count - 1, "SessionHistoryEntries": entries], "RenderTreeSize": 12]
        return Data([0, 0, 0, 2]) + (try! PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0))
    }

    static func state(_ pages: [Page]) -> Data { state(packed: pages.map { ($0.address, packed($0)) }) }

    static func pages(of state: Data) throws -> [(address: String, data: Data?)] {
        let list = try #require(try PropertyListSerialization.propertyList(from: state.dropFirst(4), format: nil) as? [String: Any])
        #expect(list["RenderTreeSize"] as? Int == 12)
        let history = try #require(list["SessionHistory"] as? [String: Any]), entries = try #require(history["SessionHistoryEntries"] as? [[String: Any]])
        #expect(history["SessionHistoryCurrentIndex"] as? Int == entries.count - 1)
        return entries.map { ($0["SessionHistoryEntryURL"] as? String ?? "", $0["SessionHistoryEntryData"] as? Data) }
    }
}

/// Bug class: a password or what else a form sent lies in the file that says what is behind Back, or taking it out breaks the list.
@Suite struct SavedTabStateTests {
    private let secret = "hunter2"
    private var signIn: SavedStates.Page {
        .init(address: "https://a.example/in", typed: ["name", "sam"], form: Data("name=sam&password=hunter2".utf8), file: "/Users/sam/hunter2.txt", object: Data([1, 2, 3]),
              frames: [.init(address: "https://frame.example/", typed: ["x"], form: Data("hunter2".utf8)), .init(address: "https://b.example/", object: Data("abcde".utf8))])
    }
    /// The same page as WebKit would have packed it had there been no form.
    private func without(typed: Bool, _ page: SavedStates.Page) -> SavedStates.Page {
        var page = page
        (page.form, page.file) = (nil, nil)
        if typed { page.typed = [] }
        page.frames = page.frames.map { without(typed: typed, $0) }
        return page
    }

    @Test(arguments: [true, false]) func aSentFormIsLeftOut(keepsTyped: Bool) throws {
        let other = SavedStates.Page(address: "https://a.example/", object: Data("state".utf8))
        let kept = try #require(SavedTabState.forDisk(SavedStates.state([other, signIn, other]), keepsTyped: keepsTyped))
        let pages = try SavedStates.pages(of: kept)
        #expect(pages.map(\.address) == [other.address, signIn.address, other.address])
        #expect(pages[0].data == SavedStates.packed(other) && pages[2].data == SavedStates.packed(other))
        #expect(pages[1].data == SavedStates.packed(without(typed: !keepsTyped, signIn)), "the rest as it was, each value in its place")
        #expect(kept.range(of: Data(secret.utf8)) == nil && kept.range(of: Data(secret.utf16.flatMap { [UInt8($0), 0] })) == nil)
        #expect(SavedTabState.forDisk(kept, keepsTyped: keepsTyped) == kept, "nothing is left to take out")
    }

    @Test func whatWasTypedStaysOnThePhoneOnly() throws {
        let state = SavedStates.state([.init(address: "https://a.example/", typed: ["name", "sam"])])
        #expect(SavedTabState.forDisk(state, keepsTyped: true) == state)
        let kept = try #require(SavedTabState.forDisk(state))
        #expect(try SavedStates.pages(of: kept).first?.data == SavedStates.packed(.init(address: "https://a.example/")))
    }

    /// Cut anywhere, with something after the end, or not packed data at all: the page keeps its address, never its bytes.
    @Test func aPageThatCantBeReadKeepsItsAddressOnly() throws {
        let whole = SavedStates.packed(signIn)
        for broken in (0..<whole.count).map({ whole.prefix($0) }) + [whole + [0], Data(repeating: 0xFF, count: 400), Data("hunter2".utf8)] {
            let kept = try #require(SavedTabState.forDisk(SavedStates.state(packed: [("https://a.example/", Data(broken)), ("https://b.example/", nil)]), keepsTyped: true))
            let pages = try SavedStates.pages(of: kept)
            #expect(pages.map(\.address) == ["https://a.example/", "https://b.example/"])
            #expect(pages.allSatisfy { $0.data == nil })
        }
    }

    @Test func aStateThatCantBeReadIsNotKept() throws {
        let state = SavedStates.state([signIn])
        for broken in [Data(), Data([0, 0]), Data([0, 0, 0, 2]), Data([0, 0, 0, 3]) + state.dropFirst(4), state.dropLast(40), Data("one".utf8)] { #expect(SavedTabState.forDisk(broken) == nil) }
        #expect(SavedTabState.forDisk((Data([9]) + state).dropFirst()) != nil, "a slice")
        let empty = Data([0, 0, 0, 2]) + (try PropertyListSerialization.data(fromPropertyList: ["RenderTreeSize": 1], format: .binary, options: 0))
        #expect(SavedTabState.forDisk(empty) == empty)
    }

    /// Any byte changed: it may be read as something else, but never crashes or hangs.
    @Test func damageNeverStopsIt() {
        let whole = SavedStates.packed(signIn)
        for index in whole.indices {
            for value in [0, 1, 0x7F, 0xFF] as [UInt8] {
                var damaged = whole
                damaged[index] = value
                _ = SavedTabState.forDisk(SavedStates.state(packed: [("https://a.example/", damaged)]))
            }
        }
    }

    @Test func placesKeptBeforeAreCleanedOnce() throws {
        struct Place: Codable { var address: String, website: UUID, state: Data }
        let folder = FileManager.default.temporaryDirectory.appending(path: "aere-\(UUID().uuidString)", directoryHint: .isDirectory), old = folder.appending(path: "Places", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let one = UUID(), two = UUID(), website = UUID(), page = URL(string: signIn.address)!
        try PropertyListEncoder().encode(Place(address: signIn.address, website: website, state: SavedStates.state([signIn]))).write(to: old.appending(path: one.uuidString))
        try PropertyListEncoder().encode(Place(address: signIn.address, website: website, state: Data("junk".utf8))).write(to: old.appending(path: two.uuidString))
        let store = PhoneStore(folder: folder)
        let state = try #require(store.place(of: one, at: page, website: website))
        #expect(try SavedStates.pages(of: state).first?.data == SavedStates.packed(without(typed: false, signIn)))
        #expect(store.place(of: two, at: page, website: website) == nil)
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    /// The phone is full: a file stands where the new folder would.
    @Test func oneThatCantBeWrittenStaysForTheNextStart() throws {
        struct Place: Codable { var address: String, website: UUID, state: Data }
        let folder = FileManager.default.temporaryDirectory.appending(path: "aere-\(UUID().uuidString)", directoryHint: .isDirectory), old = folder.appending(path: "Places", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let tab = UUID(), website = UUID(), page = URL(string: signIn.address)!, block = folder.appending(path: "Tab Places")
        try PropertyListEncoder().encode(Place(address: signIn.address, website: website, state: SavedStates.state([signIn]))).write(to: old.appending(path: tab.uuidString))
        try Data().write(to: block)
        PhoneStore(folder: folder).finish()
        #expect(FileManager.default.fileExists(atPath: old.appending(path: tab.uuidString).path))
        try FileManager.default.removeItem(at: block)
        #expect(PhoneStore(folder: folder).place(of: tab, at: page, website: website) != nil)
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }
}
