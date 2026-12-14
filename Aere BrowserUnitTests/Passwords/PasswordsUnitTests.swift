@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) The strong-password generator's shape, alphabet and site rules. From `PasswordsE2ETests+StrongPassword`,
/// whose tests on real forms stay in the E2E tier.
@MainActor
final class PasswordsUnitTests: AereUnitTestCase {
    private static let groupedShape = "^[a-km-z A-HJ-NP-Z2-9]{6}-[a-km-zA-HJ-NP-Z2-9]{6}-[a-km-zA-HJ-NP-Z2-9]{6}$"

    func testStrongPasswordGeneratorShapeAlphabetAndRules() throws {
        var seen = Set<String>()
        for _ in 0..<300 {
            let password = try XCTUnwrap(StrongPasswordGenerator.generate(length: 20, rules: PasswordRules(), grouped: true))
            XCTAssertNotNil(password.range(of: Self.groupedShape, options: .regularExpression), "Shape")
            XCTAssertNotNil(password.range(of: "[a-z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[A-Z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[0-9]", options: .regularExpression))
            XCTAssertNil(password.range(of: "[lIoO01]", options: .regularExpression), "No look-alikes")
            seen.insert(password)
        }
        XCTAssertEqual(seen.count, 300, "Every password differs")
        XCTAssertEqual(StrongPasswordGenerator.candidates(maxLength: 8, minLength: 0, rulesText: "").first?.count, 8)
        XCTAssertEqual(StrongPasswordGenerator.candidates(maxLength: -1, minLength: 24, rulesText: "").first?.count, 24)
        XCTAssertTrue(StrongPasswordGenerator.candidates(maxLength: 0, minLength: 0, rulesText: "").isEmpty)

        let rules = PasswordRules.parse("required: upper; required: [!@]; allowed: lower, digit; minlength: 10; maxlength: 12; max-consecutive: 1")
        XCTAssertEqual(rules.required.count, 2)
        XCTAssertEqual(rules.minLength, 10)
        XCTAssertEqual(rules.maxLength, 12)
        XCTAssertEqual(rules.maxConsecutive, 1)
        for password in StrongPasswordGenerator.candidates(maxLength: -1, minLength: 0,
            rulesText: "required: upper; required: [!@]; allowed: lower, digit; minlength: 10; maxlength: 12; max-consecutive: 1") {
            XCTAssertTrue((10...12).contains(password.count))
            XCTAssertNotNil(password.range(of: "[A-Z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[!@]", options: .regularExpression))
            XCTAssertNil(password.range(of: "(.)\\1", options: .regularExpression))
        }
        XCTAssertTrue(PasswordRules.parse("garbage ; : ; required:").isEmpty)
    }
}
