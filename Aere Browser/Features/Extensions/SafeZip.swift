//
//  SafeZip.swift
//  Aere Browser
//
//  (M7) A small, strict unzipper for extension archives (.zip and the zip inside a .crx). It replaces
//  `ditto -x -k`, which has no size limit: a 100 KB "zip bomb" unpacked to 100 MB (measured) on
//  the user's disk, before the manifest was even read. ditto did refuse "../" names and wrote symbolic-link
//  entries as plain files in a check (M7 lesson #66); this extractor states those rules itself, so they don't
//  depend on a tool's behaviour.
//
//  Rules, all checked against the central directory before anything is written:
//    • only "stored" (0) and "deflate" (8) entries, no encryption, no zip64, no multi-disk archives;
//    • names are relative and stay inside the destination: no leading "/", no "..", no backslashes, no NUL;
//    • no symbolic links (Unix mode S_IFLNK in the external attributes);
//    • at most `maxEntries` entries, `maxEntrySize` bytes per entry and `maxTotalSize` bytes in all — and
//      the declared sizes are enforced while inflating, so an archive that lies about them stops at the lie;
//    • every entry's CRC-32 must match.
//  Everything is `nonisolated` file work for a detached task.
//

import Compression
import Foundation

nonisolated enum SafeZip {
    static let maxEntries = 5_000
    static let maxEntrySize: UInt64 = 64 * 1024 * 1024
    static let maxTotalSize: UInt64 = 128 * 1024 * 1024
    /// The archive file itself.
    static let maxArchiveSize = 256 * 1024 * 1024

    enum Failure: Error, Equatable, CustomStringConvertible {
        case notAZip
        case unsupported(String)
        case unsafeName(String)
        case symbolicLink(String)
        case tooLarge(String)
        case damaged(String)

        var description: String {
            switch self {
            case .notAZip: "it isn't a zip archive."
            case .unsupported(let what): "it uses \(what), which isn't supported."
            case .unsafeName(let name): "the entry “\(name)” would be written outside the extension's folder."
            case .symbolicLink(let name): "the entry “\(name)” is a symbolic link."
            case .tooLarge(let what): "it is too large (\(what))."
            case .damaged(let what): "it is damaged (\(what))."
            }
        }
    }

    struct Entry {
        var name: String
        var method: UInt16
        var crc: UInt32
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var localHeaderOffset: UInt64
        /// Whether an archive made on Unix says it is a program.
        var isProgram = false
        var isDirectory: Bool { name.hasSuffix("/") }
    }

    /// Extracts `archive` into `destination` (created; must not exist yet). On failure the caller deletes
    /// `destination`.
    static func extract(_ archive: URL, to destination: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: archive.path)
        if let size = attributes[.size] as? Int, size > maxArchiveSize { throw Failure.tooLarge("archive over 256 MB") }
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        let entries = try centralDirectory(of: data)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let root = destination.standardizedFileURL.path
        for entry in entries {
            let target = destination.appendingPathComponent(entry.name).standardizedFileURL
            guard target.path.hasPrefix(root + "/") else { throw Failure.unsafeName(entry.name) }
            if entry.isDirectory {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let contents = try read(entry, from: data)
            try contents.write(to: target, options: .withoutOverwriting)
        }
    }

    // MARK: Central directory

    static func centralDirectory(of data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        // End of central directory: signature 0x06054b50 within the last 64 KiB + 22 bytes.
        guard bytes.count >= 22 else { throw Failure.notAZip }
        var eocd = -1
        var index = bytes.count - 22
        let lowest = max(0, bytes.count - 22 - 65_535)
        while index >= lowest {
            if u32(bytes, index) == 0x0605_4b50 {
                eocd = index
                break
            }
            index -= 1
        }
        guard eocd >= 0 else { throw Failure.notAZip }
        let disk = u16(bytes, eocd + 4), cdDisk = u16(bytes, eocd + 6)
        let count = Int(u16(bytes, eocd + 10))
        let cdSize = Int(u32(bytes, eocd + 12)), cdOffset = Int(u32(bytes, eocd + 16))
        guard disk == 0, cdDisk == 0 else { throw Failure.unsupported("multiple disks") }
        guard count != 0xFFFF, cdOffset != 0xFFFF_FFFF, cdSize != 0xFFFF_FFFF else { throw Failure.unsupported("zip64") }
        guard count <= maxEntries else { throw Failure.tooLarge("more than \(maxEntries) files") }
        guard cdOffset + cdSize <= eocd else { throw Failure.damaged("central directory out of range") }

        var entries: [Entry] = []
        var seen = Set<String>()
        var total: UInt64 = 0
        var offset = cdOffset
        for _ in 0..<count {
            guard offset + 46 <= bytes.count, u32(bytes, offset) == 0x0201_4b50 else {
                throw Failure.damaged("bad central directory record")
            }
            let madeBy = u16(bytes, offset + 4)
            let flags = u16(bytes, offset + 8)
            let method = u16(bytes, offset + 10)
            let crc = u32(bytes, offset + 16)
            let compressed = UInt64(u32(bytes, offset + 20))
            let uncompressed = UInt64(u32(bytes, offset + 24))
            let nameLength = Int(u16(bytes, offset + 28))
            let extraLength = Int(u16(bytes, offset + 30))
            let commentLength = Int(u16(bytes, offset + 32))
            let external = u32(bytes, offset + 38)
            let localOffset = UInt64(u32(bytes, offset + 42))
            guard offset + 46 + nameLength <= bytes.count else { throw Failure.damaged("name out of range") }
            let nameBytes = Array(bytes[(offset + 46)..<(offset + 46 + nameLength)])
            let name = String(decoding: nameBytes, as: UTF8.self)
            offset += 46 + nameLength + extraLength + commentLength

            if compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                throw Failure.unsupported("zip64")
            }
            if flags & 0x1 != 0 { throw Failure.unsupported("encryption") }
            guard method == 0 || method == 8 else { throw Failure.unsupported("compression method \(method)") }
            try checkName(name, raw: nameBytes)
            // Unix archives keep the file mode in the high 16 bits of the external attributes.
            let mode = (external >> 16) & 0o170000
            if madeBy >> 8 == 3, mode == 0o120000 { throw Failure.symbolicLink(name) }
            guard uncompressed <= maxEntrySize else { throw Failure.tooLarge("“\(name)” is over 64 MB") }
            total += uncompressed
            guard total <= maxTotalSize else { throw Failure.tooLarge("over 128 MB unpacked") }
            guard seen.insert(name.lowercased()).inserted else { throw Failure.damaged("“\(name)” appears twice") }
            entries.append(Entry(name: name, method: method, crc: crc, compressedSize: compressed,
                                 uncompressedSize: uncompressed, localHeaderOffset: localOffset,
                                 isProgram: madeBy >> 8 == 3 && (external >> 16) & 0o100 != 0))
        }
        return entries
    }

    /// A name must be a plain relative path: no absolute paths, no `..` or `.` components, no backslashes
    /// (Windows separators), no NUL or other control characters, nothing empty.
    static func checkName(_ name: String, raw: [UInt8]) throws {
        guard !name.isEmpty, !raw.contains(0), !name.hasPrefix("/"), !name.hasPrefix("~"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw Failure.unsafeName(name)
        }
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        for (index, component) in components.enumerated() {
            if component == ".." || component == "." { throw Failure.unsafeName(name) }
            // Only a directory entry's trailing "/" may leave an empty last component.
            if component.isEmpty, index != components.count - 1 { throw Failure.unsafeName(name) }
        }
    }

    // MARK: Entries

    static func read(_ entry: Entry, from data: Data) throws -> Data {
        let base = data.startIndex
        let local = Int(entry.localHeaderOffset)
        guard local + 30 <= data.count, u32(data, base + local) == 0x0403_4b50 else {
            throw Failure.damaged("bad local header for “\(entry.name)”")
        }
        let nameLength = Int(u16(data, base + local + 26)), extraLength = Int(u16(data, base + local + 28))
        let start = local + 30 + nameLength + extraLength
        let end = start + Int(entry.compressedSize)
        guard end <= data.count else { throw Failure.damaged("“\(entry.name)” is cut short") }
        let compressed = data.subdata(in: (base + start)..<(base + end))
        let output: Data
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else { throw Failure.damaged("stored size mismatch") }
            output = compressed
        default:
            output = try inflate(compressed, expected: entry.uncompressedSize, name: entry.name)
        }
        guard UInt64(output.count) == entry.uncompressedSize else {
            throw Failure.damaged("“\(entry.name)” isn't the size it claims")
        }
        guard crc32(output) == entry.crc else { throw Failure.damaged("checksum of “\(entry.name)”") }
        return output
    }

    /// Raw deflate → bytes, stopping as soon as the output would exceed `expected` (the declared size).
    static func inflate(_ input: Data, expected: UInt64, name: String) throws -> Data {
        var output = Data()
        output.reserveCapacity(Int(min(expected, 1 << 20)))
        let chunk = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var stream = compression_stream(dst_ptr: buffer, dst_size: chunk, src_ptr: buffer, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure.damaged("can't start inflating")
        }
        defer { compression_stream_destroy(&stream) }
        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let source = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.src_ptr = source
            stream.src_size = input.count
            while true {
                stream.dst_ptr = buffer
                stream.dst_size = chunk
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.dst_size
                if produced > 0 {
                    guard UInt64(output.count + produced) <= expected else {
                        throw Failure.tooLarge("“\(name)” inflates past its declared size")
                    }
                    output.append(buffer, count: produced)
                }
                switch status {
                case COMPRESSION_STATUS_END: return
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && stream.src_size == 0 { throw Failure.damaged("“\(name)” ends early") }
                default: throw Failure.damaged("“\(name)” doesn't inflate")
                }
            }
        }
        return output
    }

    // MARK: Helpers

    /// Little-endian integers at `offset`, an index of `bytes` itself (a `Data` slice's indices start where it does).
    private static func u16<Bytes: RandomAccessCollection>(_ bytes: Bytes, _ offset: Int) -> UInt16
    where Bytes.Element == UInt8, Bytes.Index == Int {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func u32<Bytes: RandomAccessCollection>(_ bytes: Bytes, _ offset: Int) -> UInt32
    where Bytes.Element == UInt8, Bytes.Index == Int {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }

    private static let crcTable: [UInt32] = (0..<256).map { value -> UInt32 in
        var c = UInt32(value)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { raw in
            for byte in raw { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
