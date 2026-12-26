import Foundation
import Testing
@testable import AereBrowserKit

struct MarkScriptTests {
    @Test func nothingIsLeftToFillIn() throws {
        let source = PhoneMarkScript.source
        #expect(!source.contains("__COLOURS__") && !source.contains("__MAX_TEXT__") && !source.contains("__CONTEXT__"))
        #expect(source.contains("yellow: 'rgba("))
        // (`AERE_SCRIPTS=<folder>` writes it down, to try it in a browser.)
        if let folder = ProcessInfo.processInfo.environment["AERE_SCRIPTS"] { try source.write(toFile: folder + "/marks.js", atomically: true, encoding: .utf8) }
    }
}
