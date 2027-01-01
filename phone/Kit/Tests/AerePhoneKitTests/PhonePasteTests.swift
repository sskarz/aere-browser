import AerePhoneKit
import Foundation
import XCTest

/// What pasting into a message takes: pictures first, then text (Linux-safe classifier).
final class PhonePasteTests: XCTestCase {
    func testAPictureWinsOverTheURLThatCameWithIt() {
        let url = "https://example.com/cat.png"
        let board = PhoneClipboard(items: [.init(types: ["public.png", "public.url"], text: url)], text: url)
        XCTAssertEqual(board.paste, .images([0]))
    }

    func testSeveralPicturesKeepTheirOrderAndSkipTextItems() {
        let board = PhoneClipboard(
            items: [.init(types: ["public.png"]), .init(types: ["public.url"], text: "https://example.com"), .init(types: ["com.compuserve.gif"])],
            text: "https://example.com"
        )
        XCTAssertEqual(board.paste, .images([0, 2]))
    }

    func testPlainTextPastesWhenThereIsNoPicture() {
        XCTAssertEqual(PhoneClipboard(items: [.init(types: ["public.utf8-plain-text"], text: "Hello")], text: "Hello").paste, .text("Hello"))
        XCTAssertEqual(PhoneClipboard(text: "Hello").paste, .text("Hello"))
        XCTAssertEqual(PhoneClipboard(items: [.init(types: ["public.url"], text: "https://example.com")]).paste, .text("https://example.com"))
    }

    func testAnImageItemWithAltWordsIsStillAPicture() {
        let board = PhoneClipboard(items: [.init(types: ["public.heic", "public.utf8-plain-text"], text: "A cat")], text: "A cat")
        XCTAssertEqual(board.paste, .images([0]))
    }

    func testNothingToPaste() {
        XCTAssertEqual(PhoneClipboard().paste, .empty)
        XCTAssertEqual(PhoneClipboard(items: [.init(types: ["public.url"])], text: "").paste, .empty)
    }

    func testCommonImageIdentifiers() {
        for type in ["public.image", "public.png", "public.jpeg", "public.heic", "com.compuserve.gif", "org.webmproject.webp", "public.tiff"] {
            XCTAssertTrue(PhoneClipboard.isImage(type), type)
            XCTAssertTrue(PhoneClipboard.isImage(type.uppercased()), type)
        }
        XCTAssertFalse(PhoneClipboard.isImage("public.url"))
        XCTAssertFalse(PhoneClipboard.isImage("public.utf8-plain-text"))
    }
}
