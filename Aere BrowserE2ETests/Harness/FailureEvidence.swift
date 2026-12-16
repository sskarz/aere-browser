@testable import Aere_Browser
import AppKit
import WebKit
import XCTest

/// What a failing test leaves behind so a failure from an overnight run can be read in the morning: a picture of
/// each visible app window and a text dump of its view tree (types, frames, hidden flags, identifiers, labels,
/// text and the web views' addresses), and what the app itself believes is open (`StateDump`).
/// `AereE2ETestCase.record(_:)` attaches these to the first issue of a failing test; tools/e2e.sh exports them to `<derived data>/Logs/e2e/e2e-<time>-failures/`.
///
/// The picture comes from AppKit's own drawing (`cacheDisplay`), so it needs no Screen Recording permission and
/// never shows other apps. Web content drawn by the WebKit process can come out blank in it; the view tree names
/// each web view's address and title instead.
@MainActor
enum FailureEvidence {
    static let maxWindows = 4
    static let maxTreeLines = 3000

    /// One file of evidence. Plain data, so it can leave the main actor (XCTAttachment is not Sendable).
    nonisolated struct Item: Sendable {
        let name: String
        let data: Data
        let typeIdentifier: String

        var attachment: XCTAttachment {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: typeIdentifier)
            attachment.name = name
            attachment.lifetime = .keepAlways
            return attachment
        }
    }

    static func capture(testName: String) -> [Item] {
        var out: [Item] = []
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }.prefix(maxWindows)
        for (index, window) in windows.enumerated() {
            let label = safeName(window.identifier?.rawValue ?? String(describing: type(of: window)))
            if let png = snapshotPNG(of: window) {
                out.append(Item(name: "failure-\(index)-\(label).png", data: png, typeIdentifier: "public.png"))
            }
            out.append(Item(name: "failure-\(index)-\(label)-views.txt",
                            data: Data(viewTree(of: window, testName: testName).utf8), typeIdentifier: "public.plain-text"))
        }
        let browsers = AereAppController.shared.orderedBrowserControllers
        if !browsers.isEmpty {
            out.append(Item(name: "failure-state.json", data: StateDump.json(windows: browsers, workspace: AereAppController.shared.workspace),
                            typeIdentifier: "public.json"))
        }
        if windows.isEmpty {
            out.append(Item(name: "failure-no-window.txt",
                            data: Data("\(testName): no visible app window when the test failed\n".utf8),
                            typeIdentifier: "public.plain-text"))
        }
        return out
    }

    /// The whole window (title bar included) as AppKit draws it.
    static func snapshotPNG(of window: NSWindow) -> Data? {
        guard let view = window.contentView?.superview ?? window.contentView else { return nil }
        let bounds = view.bounds
        guard bounds.width >= 1, bounds.height >= 1, bounds.width * bounds.height < 60_000_000,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    static func viewTree(of window: NSWindow, testName: String) -> String {
        var lines: [String] = []
        lines.append("test: \(testName)")
        lines.append("window: \(type(of: window)) id=\(window.identifier?.rawValue ?? "-") title=\(quoted(window.title)) frame=\(NSStringFromRect(window.frame))")
        lines.append("  key=\(window.isKeyWindow) main=\(window.isMainWindow) level=\(window.level.rawValue) app active=\(NSApp.isActive)")
        lines.append("  first responder: \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "-")")
        if let screen = window.screen {
            lines.append("  screen: \(NSStringFromRect(screen.frame)) scale=\(screen.backingScaleFactor)")
        }
        if let root = window.contentView?.superview ?? window.contentView {
            describe(root, depth: 0, into: &lines)
        }
        if lines.count >= maxTreeLines {
            lines.append("… (cut at \(maxTreeLines) lines)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func describe(_ view: NSView, depth: Int, into lines: inout [String]) {
        guard lines.count < maxTreeLines, depth < 60 else { return }
        var line = String(repeating: "  ", count: depth) + String(describing: type(of: view))
        if view is WKWebView, type(of: view) != WKWebView.self { line += " (WKWebView)" }
        line += " \(NSStringFromRect(view.frame))"
        if view.isHidden { line += " HIDDEN" }
        if view.alphaValue < 1 { line += " alpha=\(String(format: "%.2f", view.alphaValue))" }
        if let id = view.identifier?.rawValue, !id.isEmpty { line += " id=\(id)" }
        let axID = view.accessibilityIdentifier()
        if !axID.isEmpty, axID != view.identifier?.rawValue { line += " ax=\(axID)" }
        if let label = view.accessibilityLabel(), !label.isEmpty { line += " label=\(quoted(label))" }
        switch view {
        case let web as WKWebView:
            line += " url=\(web.url?.absoluteString ?? "-") title=\(quoted(web.title ?? "")) loading=\(web.isLoading)"
        case let button as NSButton:
            if !button.title.isEmpty { line += " title=\(quoted(button.title))" }
            line += " state=\(button.state.rawValue) enabled=\(button.isEnabled)"
        case let field as NSTextField:
            line += " text=\(quoted(field.stringValue))"
        case let text as NSTextView:
            line += " text=\(quoted(text.string))"
        default:
            break
        }
        lines.append(line)
        for child in view.subviews {
            describe(child, depth: depth + 1, into: &lines)
        }
    }

    private static func quoted(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: "⏎")
        return "\"" + (flat.count > 120 ? String(flat.prefix(120)) + "…" : flat) + "\""
    }

    private static func safeName(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = String(text.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        return String(cleaned.prefix(60))
    }
}
