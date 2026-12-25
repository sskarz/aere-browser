@testable import Aere_Browser
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class SiteIconUnitTests: AereUnitTestCase {
    /// Bug class (2026-12-25, apod.nasa.gov): a site's icon is a picture with nothing in it, and its tile stays empty.
    func testAnEmptyPictureIsNoIcon() throws {
        func picture(_ size: CGFloat) throws -> Data {
            let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 14, y: 14, width: size, height: size))
            let data = NSMutableData()
            let file = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(file, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(file))
            return data as Data
        }
        XCTAssertNil(SiteIconFetch.decode(try picture(0)) as (Data, Data)?)
        XCTAssertNotNil(SiteIconFetch.decode(try picture(3)) as (Data, Data)?)
        // One that was kept before.
        XCTAssertNil(SiteIconFetch.decode(try picture(0)) as CGImage?)
        XCTAssertNotNil(SiteIconFetch.decode(try picture(3)) as CGImage?)
    }
}
