//
//  UnreadBadge.swift
//  Aere Browser
//
//  (2026-12-10) Unread counts on Favorites and pinned rows. Mail, chat and feed sites put the number of new items in
//  the page title, "(3) Inbox" or "Inbox (12)"; the sidebar shows it on the tile / row so it can be seen without
//  opening the tab. Only the page's own live title is read (a sleeping tab keeps the count it had when it slept; a
//  tab that has not loaded since launch shows the one in its saved title). Nothing is shown in incognito windows.
//
//  The rule is deliberately tight, because a title is page-supplied text:
//    - a count is `(N)` or `(N+)` at the very start followed by more text, or `(N)` at the very end after a space;
//    - N is 1…9999 in ASCII digits ("(0)", "(-1)", "(1e3)", "(1/3)", "(999999)" and "($5)" are not counts);
//    - a 4-digit number from 1900 to 2100 is a year, not a count ("Report (2026)");
//    - the badge reads "99+" from 100 up, and "(99+)" always reads "99+".
//

import AppKit
import SwiftUI

nonisolated struct UnreadCount: Equatable {
    let count: Int
    /// The title said "N+".
    let plus: Bool

    /// The text on the badge.
    var text: String { plus || count > 99 ? "99+" : String(count) }

    /// The longest part of a title the parser reads at each end.
    private static let window = 160

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\u{00A0}" || scalar == "\t" }

    static func parse(title: String) -> UnreadCount? {
        // Only the two ends are read, and only up to `window` scalars of each: a page's title can be megabytes long and
        // change many times a second, so nothing here may walk or copy the whole of it.
        let all = title.unicodeScalars
        guard all.prefix(3).count == 3 else { return nil }
        // Leading: "(N) text" / "(N+) text".
        let head = Array(Array(all.prefix(window)).drop(while: isSpace))
        if head.first == "(", let close = head.firstIndex(of: ")"), close + 1 < head.count, isSpace(head[close + 1]),
           head.dropFirst(close + 1).contains(where: { !isSpace($0) }),
           let parsed = number(Array(head[1..<close])) {
            return parsed
        }
        // Trailing: "text (N)" (a space before the bracket, and some text before it).
        let lastScalars = Array(all.reversed().prefix(window))
        let tail = Array(lastScalars.drop(while: isSpace).reversed())
        if tail.last == ")", let open = tail.lastIndex(of: "("), open > 0, isSpace(tail[open - 1]),
           tail.prefix(open).contains(where: { !isSpace($0) }),
           let parsed = number(Array(tail[(open + 1)..<(tail.count - 1)])), !parsed.plus {
            return parsed
        }
        return nil
    }

    /// `digits` or `digits+`: 1…9999, ASCII only, no sign, no leading zero, not a year.
    private static func number(_ body: [Unicode.Scalar]) -> UnreadCount? {
        var digits = body
        var plus = false
        if digits.last == "+" {
            plus = true
            digits.removeLast()
        }
        guard (1...4).contains(digits.count), digits.allSatisfy({ $0.value >= 48 && $0.value <= 57 }), digits.first != "0" else { return nil }
        var value = 0
        for digit in digits { value = value * 10 + Int(digit.value - 48) }
        if digits.count == 4, (1900...2100).contains(value) { return nil }
        return UnreadCount(count: value, plus: plus)
    }
}

/// The small inked box with the count (`aere.unreadBadge.<item id>`, value = the text). Never takes the mouse.
final class UnreadBadgeView: ScribbleDrawnView {
    let itemID: UUID
    private(set) var text = ""

    init(itemID: UUID) {
        self.itemID = itemID
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.unreadBadge.\(itemID.uuidString)", label: "Unread")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue("")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static let height: CGFloat = 15
    private static let font = AereTheme.nsBodyFont(size: 10, weight: .bold)

    /// The width the current text needs.
    var idealWidth: CGFloat {
        text.isEmpty ? 0 : max(Self.height, ((text as NSString).size(withAttributes: [.font: Self.font]).width + 9).rounded(.up))
    }

    /// Shows `count` (nil hides). Returns whether the visible state changed (the owner then lays out again).
    @discardableResult
    func setCount(_ count: UnreadCount?) -> Bool {
        let newText = count?.text ?? ""
        guard newText != text else { return false }
        text = newText
        isHidden = newText.isEmpty
        setAccessibilityValue(newText)
        needsDisplay = true
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = bounds.insetBy(dx: 0.5, dy: 0.5)
        let seed = AereTheme.seed(for: itemID.uuidString)
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 6, seed: seed, wobble: 0.3, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 6, seed: seed, wobble: 0.3, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: AereTheme.Swatch.accent.resolved(dark: dark)]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2 + 0.5), withAttributes: attributes)
    }
}
