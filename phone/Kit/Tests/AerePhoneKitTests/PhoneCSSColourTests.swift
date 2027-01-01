import AerePhoneKit
import XCTest

final class PhoneCSSColourTests: XCTestCase {
    func testHexColours() {
        let white = PhoneCSSColour("#fff")
        XCTAssertEqual(white?.red ?? -1, 1, accuracy: 0.0001)
        XCTAssertEqual(white?.green ?? -1, 1, accuracy: 0.0001)
        XCTAssertEqual(white?.blue ?? -1, 1, accuracy: 0.0001)

        let colour = PhoneCSSColour(" #112233 ")
        XCTAssertEqual(colour?.red ?? -1, 17.0 / 255, accuracy: 0.0001)
        XCTAssertEqual(colour?.green ?? -1, 34.0 / 255, accuracy: 0.0001)
        XCTAssertEqual(colour?.blue ?? -1, 51.0 / 255, accuracy: 0.0001)

        XCTAssertNotNil(PhoneCSSColour("#11223344"))
        XCTAssertNil(PhoneCSSColour("#1234"))
        XCTAssertNil(PhoneCSSColour("#gggggg"))
    }

    func testRGBColours() {
        let colour = PhoneCSSColour("rgb(255, 128, 0)")
        XCTAssertEqual(colour?.red ?? -1, 1, accuracy: 0.0001)
        XCTAssertEqual(colour?.green ?? -1, 128.0 / 255, accuracy: 0.0001)
        XCTAssertEqual(colour?.blue ?? -1, 0, accuracy: 0.0001)
        XCTAssertNotNil(PhoneCSSColour("rgba(10, 20, 30, 0.5)"))
        XCTAssertNil(PhoneCSSColour("rgb(nan, 20, 30)"))
        XCTAssertNil(PhoneCSSColour("rgb(10, inf, 30)"))
    }

    func testMalformedValuesNeverTrap() {
        for value in ["rgb)(", "rgb)(1,2,3", "rgb(", "rgb(1,2,3", ")(", "rgb()", "", "#", "red"] {
            XCTAssertNil(PhoneCSSColour(value), value)
        }
    }
}
