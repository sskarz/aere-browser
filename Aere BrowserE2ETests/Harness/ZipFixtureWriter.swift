import Compression
import Foundation

/// Writes zip archives byte by byte so adversarial tests can build entries no archiver would produce:
/// `../` names, absolute paths, symbolic links, sizes that lie, and deflate bombs.
nonisolated struct ZipFixtureWriter {
    struct Entry {
        var name: String
        var data: Data
        /// Store the bytes (method 0) or raw-deflate them (method 8).
        var deflate = false
        /// Overrides the uncompressed size written to the headers (a lying entry).
        var declaredSize: UInt32?
        /// Unix mode written to the external attributes (`0o120777` marks a symbolic link).
        var unixMode: UInt32 = 0o100644
    }

    private(set) var entries: [Entry] = []

    mutating func add(_ entry: Entry) { entries.append(entry) }

    mutating func add(_ name: String, _ text: String) { entries.append(Entry(name: name, data: Data(text.utf8))) }

    func write(to url: URL) throws {
        var archive = Data()
        var central = Data()
        for entry in entries {
            let payload = entry.deflate ? Self.rawDeflate(entry.data) : entry.data
            let crc = Self.crc32(entry.data)
            let size = entry.declaredSize ?? UInt32(entry.data.count)
            let name = Data(entry.name.utf8)
            let offset = UInt32(archive.count)
            let method: UInt16 = entry.deflate ? 8 : 0

            archive.appendLE(UInt32(0x04034B50))
            archive.appendLE(UInt16(20))
            archive.appendLE(UInt16(0x0800))        // UTF-8 names
            archive.appendLE(method)
            archive.appendLE(UInt16(0))
            archive.appendLE(UInt16(0x21))
            archive.appendLE(crc)
            archive.appendLE(UInt32(payload.count))
            archive.appendLE(size)
            archive.appendLE(UInt16(name.count))
            archive.appendLE(UInt16(0))
            archive.append(name)
            archive.append(payload)

            central.appendLE(UInt32(0x02014B50))
            central.appendLE(UInt16(3 << 8 | 20))   // made by Unix
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(method)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(UInt32(payload.count))
            central.appendLE(size)
            central.appendLE(UInt16(name.count))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(entry.unixMode << 16)
            central.appendLE(offset)
            central.append(name)
        }
        let centralOffset = UInt32(archive.count)
        archive.append(central)
        archive.appendLE(UInt32(0x06054B50))
        archive.appendLE(UInt16(0))
        archive.appendLE(UInt16(0))
        archive.appendLE(UInt16(entries.count))
        archive.appendLE(UInt16(entries.count))
        archive.appendLE(UInt32(central.count))
        archive.appendLE(centralOffset)
        archive.appendLE(UInt16(0))
        try archive.write(to: url)
    }

    /// Raw deflate (no zlib header), what zip method 8 stores.
    static func rawDeflate(_ data: Data) -> Data {
        let capacity = max(64, data.count + data.count / 100 + 1024)
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { input in
                compression_encode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          input.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return output.prefix(written)
    }

    static func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
            table[i] = c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }
}

nonisolated private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
