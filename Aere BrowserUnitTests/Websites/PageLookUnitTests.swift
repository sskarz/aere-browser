@testable import Aere_Browser
import Foundation
import XCTest

/// Which pages follow Aere's look, and the script that turns them.
@MainActor
final class PageLookUnitTests: AereUnitTestCase {
    func testSitesOnThisMacAreLocal() {
        for address in ["http://localhost:3000/", "http://app.localhost/", "http://127.0.0.1:8080", "http://127.1.2.3/", "http://0.0.0.0:5173/", "http://[::1]:4000/"] {
            XCTAssertTrue(PageLook.isLocal(URL(string: address)), address)
        }
        for address in ["https://example.com/", "https://localhost.example.com/", "https://notlocalhost/", "https://128.0.0.1/"] {
            XCTAssertFalse(PageLook.isLocal(URL(string: address)), address)
        }
        XCTAssertFalse(PageLook.isLocal(nil))
    }

    func testTheScriptIsFilledIn() {
        let both = PageLookScript.source(on: true, makesDark: true), light = PageLookScript.source(on: false, makesDark: false)
        XCTAssertTrue(both.contains("const ON = true;") && both.contains("'dark light'"))
        XCTAssertTrue(light.contains("const ON = false;") && light.contains("'light'.split"))
        XCTAssertFalse((both + light).contains("__ON__") || (both + light).contains("__MAKES__"))
    }
}
