@testable import Aere_Browser
import AppKit
import XCTest

/// The grey behind code words in an answer (`AgentPaneLayoutManager`): one box a line, without the space to the next line.
@MainActor
final class AgentPaneCodeShadeUnitTests: AereUnitTestCase {
    private let scale = 2
    private let page = AgentPaneStyle(kind: .page)

    /// The heights of what is drawn behind the words, from top to bottom, and those of the lines without the space between them, all in
    /// pixels. The words themselves are clear, so only their shade is in the picture.
    private func shades(_ markdown: String, _ style: AgentPaneStyle) throws -> (drawn: [Int], lines: [CGFloat]) {
        let text = NSMutableAttributedString(attributedString: AgentPaneMarkdownStyle.text(AgentPaneMarkdownParser.parse(markdown), style: style))
        text.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: 0, length: text.length))
        let view = AgentPaneTextBlockView()
        view.style = style
        view.show(text)
        let size = NSSize(width: 300, height: view.height(forWidth: 300))
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)

        let layout = try XCTUnwrap(view.layoutManager)
        var lines: [CGFloat] = [], glyph = 0
        while glyph < layout.numberOfGlyphs {
            var line = NSRange(location: 0, length: 0)
            let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &line)
            let end = NSMaxRange(layout.characterRange(forGlyphRange: line, actualGlyphRange: nil))
            let endsParagraph = end >= text.length || (text.string as NSString).character(at: end - 1) == 10
            lines.append((used.height - (endsParagraph ? 0 : style.lineSpacing)) * CGFloat(scale))
            glyph = NSMaxRange(line)
        }

        let wide = Int(size.width) * scale, high = Int(size.height) * scale
        let picture = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        picture.size = size
        view.cacheDisplay(in: view.bounds, to: picture)
        var drawn: [Int] = [], height = 0
        for y in 0..<high {
            if (0..<wide).contains(where: { (picture.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.1 }) {
                height += 1
            } else if height > 0 {
                drawn.append(height)
                height = 0
            }
        }
        if height > 0 { drawn.append(height) }
        return (drawn, lines)
    }

    private let code = "`" + Array(repeating: "swift build --configuration release", count: 6).joined(separator: " ") + "`"

    func testCodeThatWrapsHasTheSameBoxOnEveryLine() throws {
        for style in [AgentPaneStyle.side, page] {
            let drawn = try shades(code, style).drawn
            XCTAssertGreaterThan(drawn.count, 3)
            let last = try XCTUnwrap(drawn.last)
            for height in drawn { XCTAssertEqual(Double(height), Double(last), accuracy: 1, "\(drawn)") }
        }
    }

    /// A paragraph also ends in the middle of the text, and in a list the lines after the first start further in.
    func testEveryLineOfCodeHasABoxWithoutTheSpaceBelowIt() throws {
        for markdown in [code + "\n\n" + code, "- " + code + "\n- " + code] {
            for style in [AgentPaneStyle.side, page] {
                let (drawn, lines) = try shades(markdown, style)
                XCTAssertGreaterThan(lines.count, 6)
                XCTAssertEqual(drawn.count, lines.count, "a box of its own on every line")
                for (box, line) in zip(drawn, lines) { XCTAssertEqual(Double(box), Double(line), accuracy: 1, "\(drawn), \(lines)") }
                // (In a list the marker's font makes its line higher.)
                if !markdown.hasPrefix("-") { for box in drawn { XCTAssertEqual(Double(box), Double(drawn[drawn.count - 1]), accuracy: 1, "\(drawn)") } }
            }
        }
    }
}
