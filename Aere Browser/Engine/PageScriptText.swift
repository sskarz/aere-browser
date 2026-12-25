//
//  PageScriptText.swift
//  Aere Browser
//
//  How a page script of Aere's is written down for WebKit. Beside `AerePageScript` (AereWebView.swift) so that the iPhone app can
//  use this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

extension AerePageScript {
    /// (M17) A script as injected: every line without its leading indentation, and without blank lines and whole-line
    /// `//` comments. Nothing else changes (string and regex contents included). If a kept line has a backtick the
    /// script is left as it is: a line inside a multi-line template literal is string content (none of Aere's
    /// scripts has one, only comments mention backticks; a test checks).
    nonisolated static func compact(_ script: String) -> String {
        let kept = script.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.drop { $0 == " " || $0 == "\t" } }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") }
        guard !kept.contains(where: { $0.contains("`") }) else { return script }
        return kept.joined(separator: "\n")
    }
}
