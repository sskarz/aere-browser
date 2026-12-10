@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

extension AereE2ETestCase {
    /// Gives the next part of a consolidated test the same clean start a separate test had: the old session is
    /// ended, the fixture server is replaced (no routes, request log or cookies of the earlier part) and a default
    /// session is started. The first part of a test needs no reset (the class `setUp` just did it).
    @discardableResult
    func resetScenarioState() throws -> NSWindow {
        teardownSession(removeStorage: true)
        fixtureServer?.stop()
        fixtureServer = LocalHTTPFixtureServer()
        try fixtureServer.start()
        return startSession()
    }
}

/// Icon byte builders (PNG, a PNG claiming a huge size, ICO) used by the Media, Profiles and ContentBlocking tests
/// (moved out of the former FaviconsSmokeE2ETests class).
enum IconBytes {
    // MARK: Icon bytes

    static func png(side: Int, color: NSColor) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: side, height: side)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// A valid 1×1 PNG whose header claims `width` × `height` (CRC fixed up), i.e. a decompression bomb's header.
    static func pngClaiming(width: UInt32, height: UInt32) -> Data {
        var bytes = [UInt8](png(side: 1, color: .black))
        func put(_ value: UInt32, at offset: Int) {
            for i in 0..<4 { bytes[offset + i] = UInt8((value >> (24 - 8 * UInt32(i))) & 0xFF) }
        }
        put(width, at: 16)
        put(height, at: 20)
        put(crc32(Array(bytes[12..<29])), at: 29)
        return Data(bytes)
    }

    /// An .ico container (Vista style) holding one PNG image.
    static func ico(wrapping png: Data) -> Data {
        var data = Data([0, 0, 1, 0, 1, 0])
        let size = UInt32(png.count)
        data.append(contentsOf: [32, 32, 0, 0, 1, 0, 32, 0])
        data.append(contentsOf: withUnsafeBytes(of: size.littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: UInt32(22).littleEndian, Array.init))
        data.append(png)
        return data
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
