//
//  NoteWriting.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) What a note is written on. The text and what it is kept as are the Mac's (`NoteText`, `NoteDocument`): nothing gets into a note that has no place there.
//  Boxes, dots and numbers are drawn beside the text, never characters in it, and the red pen ticks a box off and strikes its words out.
//

import Foundation
import SwiftUI
import UIKit

/// Fonts and distances of the kinds of line. (The Mac has its own.)
@MainActor
enum NoteStyle {
    /// The room before the text of a list, for its box, dot or number.
    static var indent: CGFloat { UIFontMetrics(forTextStyle: .body).scaledValue(for: 38) }
    static let ink = UIColor(Color.ink), faded = UIColor(Color.inkSoft)
    private static var fonts: [String: UIFont] = [:]

    static func font(kind: NoteDocument.Kind, bold: Bool = false, italic: Bool = false) -> UIFont {
        let letters = UIApplication.shared.preferredContentSizeCategory, key = "\(letters.rawValue) \(kind.rawValue) \(bold) \(italic)"
        if let known = fonts[key] { return known }
        let (size, weight): (CGFloat, UIFont.Weight) = switch kind {
        case .h1: (32, bold ? .black : .bold)
        case .h2: (23, bold ? .black : .bold)
        default: (18, bold ? .heavy : .medium)
        }
        let plain = UIFont.systemFont(ofSize: size, weight: weight)
        // (The round letters have no italics.)
        var shape = kind.isHeading ? plain.fontDescriptor.withDesign(.serif) ?? plain.fontDescriptor : italic ? plain.fontDescriptor : plain.fontDescriptor.withDesign(.rounded) ?? plain.fontDescriptor
        if italic { shape = shape.withSymbolicTraits(shape.symbolicTraits.union(.traitItalic)) ?? shape }
        let font = UIFontMetrics(forTextStyle: kind == .h1 ? .title1 : kind == .h2 ? .title2 : .body).scaledFont(for: UIFont(descriptor: shape, size: size))
        fonts[key] = font
        return font
    }

    static func paragraphStyle(_ kind: NoteDocument.Kind) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = kind.isHeading ? 1 : 4
        style.paragraphSpacing = kind.isList ? 13 : kind == .h1 ? 12 : 9
        if kind == .h2 { style.paragraphSpacingBefore = 8 }
        if kind.isList { (style.firstLineHeadIndent, style.headIndent) = (indent, indent) }
        return style
    }

    static func attributes(kind: NoteDocument.Kind, checked: Bool = false, bold: Bool = false, italic: Bool = false, underline: Bool = false, strike: Bool = false, link: URL? = nil) -> [NSAttributedString.Key: Any] {
        var all: [NSAttributedString.Key: Any] = [.font: font(kind: kind, bold: bold, italic: italic), .paragraphStyle: paragraphStyle(kind), .foregroundColor: kind == .check && checked ? faded : ink, .noteKind: kind.rawValue]
        if kind == .check { all[.noteChecked] = checked }
        if bold { all[.noteBold] = true }
        if italic { all[.noteItalic] = true }
        if underline { all[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if strike { all[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link { all[.link] = link }
        return all
    }
}

nonisolated struct NoteLine: Equatable, Sendable {
    var kind = NoteDocument.Kind.body
    var checked = false
}

final class NoteWriting: UITextView, UITextViewDelegate {
    /// The person wrote or changed something. The caret is somewhere else, or what it would write.
    var isChanged: () -> Void = {}
    var isMoved: () -> Void = {}
    var opens: (URL) -> Void = { _ in }

    /// How long a note may be here. (One that is longer than what syncs stays on this iPhone.)
    private static let longest = 500_000
    private let words: NSTextStorage
    /// An empty last line has no letter that could carry what it is.
    private var last = NoteLine()
    /// The line the caret is in, before something is written.
    private var current = NoteLine()
    private var markers: [NoteMarker] = []
    /// The line whose box was pressed just now: only that one moves.
    private var pressed: Int?
    private let hint = UILabel()
    private let linkTap = LinkTap()

    init() {
        // (Where its lines are, only the older one of iOS's two ways to set text says.)
        let words = NSTextStorage(), manager = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        words.addLayoutManager(manager)
        self.words = words
        super.init(frame: .zero, textContainer: container)
        delegate = self
        backgroundColor = .clear
        tintColor = UIColor(Color.signal)
        // (Below it are the tools.)
        textContainerInset = UIEdgeInsets(top: 14, left: 24, bottom: 96, right: 22)
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        showsVerticalScrollIndicator = false
        allowsEditingTextAttributes = false
        allowedWritingToolsResultOptions = [.plainText]
        linkTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: UIColor(Color.signal)]
        accessibilityLabel = "Note"
        hint.isAccessibilityElement = false
        addSubview(hint)
        linkTap.addTarget(self, action: #selector(pressLink))
        linkTap.delegate = linkTap
        linkTap.isWanted = { [weak self] point in self.map { !$0.isFirstResponder && $0.link(at: point) != nil } ?? false }
        addGestureRecognizer(linkTap)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: NoteWriting, _: UITraitCollection) in view.setNeedsLayout() }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: NoteWriting, _: UITraitCollection) in view.load(view.document, keepsPlace: true) }
    }
    required init?(coder: NSCoder) { nil }

    // MARK: What is in it

    var document: NoteDocument { NoteText.document(from: words, trailing: (last.kind, last.checked)) }

    /// Another text, from another device or the disk. Nobody wrote it here, so there is nothing to undo.
    func load(_ document: NoteDocument, keepsPlace: Bool = false) {
        let place = selectedRange
        undoManager?.removeAllActions()
        inputDelegate?.textWillChange(self)
        words.setAttributedString(NoteText.attributed(document))
        inputDelegate?.textDidChange(self)
        last = NoteLine(kind: document.blocks.last?.kind ?? .body, checked: document.blocks.last?.checked ?? false)
        selectedRange = keepsPlace ? NSRange(location: min(place.location, words.length), length: 0) : NSRange(location: words.length, length: 0)
        settle(says: false)
    }

    /// Of the line the caret is in, and the letters it would write or that are held.
    var kind: NoteDocument.Kind { line(at: paragraph(at: selectedRange.location).location).kind }
    var isBold: Bool { (selectedRange.length > 0 ? words.attributes(at: selectedRange.location, effectiveRange: nil) : typingAttributes)[.noteBold] != nil }

    private func paragraph(at place: Int) -> NSRange { (words.string as NSString).paragraphRange(for: NSRange(location: min(place, words.length), length: 0)) }
    private func isBreak(_ place: Int) -> Bool { [10, 13, 0x2028, 0x2029].contains((words.string as NSString).character(at: place)) }
    private func isEmpty(_ paragraph: NSRange) -> Bool { paragraph.length == 0 || paragraph.length == 1 && isBreak(paragraph.location) }

    private func line(at start: Int) -> NoteLine {
        guard start < words.length else { return last }
        let all = words.attributes(at: start, effectiveRange: nil), kind = NoteText.kind(in: all)
        return NoteLine(kind: kind, checked: kind == .check && all[.noteChecked] as? Bool == true)
    }

    // MARK: Changes

    /// How it was, for Undo.
    private final class Before: NSObject {
        let text: NSAttributedString, place: NSRange, last: NoteLine
        init(_ text: NSAttributedString, _ place: NSRange, _ last: NoteLine) { (self.text, self.place, self.last) = (text, place, last) }
    }

    private func edit(_ change: (NSTextStorage) -> Void) {
        undoManager?.registerUndo(withTarget: self, selector: #selector(putBack(_:)), object: Before(NSAttributedString(attributedString: words), selectedRange, last))
        inputDelegate?.textWillChange(self)
        words.beginEditing()
        change(words)
        words.endEditing()
        inputDelegate?.textDidChange(self)
    }

    @objc private func putBack(_ old: Before) {
        edit { $0.setAttributedString(old.text) }
        last = old.last
        selectedRange = old.place
        settle()
    }

    /// Everything a line's letters carry follows from what it is, and from what the person made of them.
    private static func style(_ all: [NSAttributedString.Key: Any], as line: NoteLine, bold: Bool? = nil) -> [NSAttributedString.Key: Any] {
        NoteStyle.attributes(kind: line.kind, checked: line.checked, bold: bold ?? (all[.noteBold] != nil), italic: all[.noteItalic] != nil, underline: (all[.underlineStyle] as? Int ?? 0) != 0, strike: (all[.strikethroughStyle] as? Int ?? 0) != 0, link: all[.link] as? URL)
    }

    private static func restyle(_ text: NSMutableAttributedString, _ range: NSRange, as line: NoteLine? = nil, bold: Bool? = nil) {
        var runs: [(NSRange, [NSAttributedString.Key: Any])] = []
        text.enumerateAttributes(in: range) { all, run, _ in runs.append((run, all)) }
        for (run, all) in runs {
            let kind = NoteText.kind(in: all)
            text.setAttributes(style(all, as: line ?? NoteLine(kind: kind, checked: kind == .check && all[.noteChecked] as? Bool == true), bold: bold), range: run)
        }
    }

    /// The lines the selection touches become this, and plain text again if they are already.
    func setKind(_ kind: NoteDocument.Kind) {
        let place = selectedRange, range = (words.string as NSString).paragraphRange(for: place)
        if range.length == 0 {
            last = NoteLine(kind: last.kind == kind ? .body : kind)
            return settle()
        }
        var starts: [Int] = [], start = range.location
        while start < NSMaxRange(range) {
            starts.append(start)
            start = max(start + 1, NSMaxRange(paragraph(at: start)))
        }
        let new = NoteLine(kind: starts.allSatisfy { line(at: $0).kind == kind } ? .body : kind)
        edit { Self.restyle($0, range, as: new) }
        selectedRange = place
        settle()
    }

    /// As on the Mac.
    override var keyCommands: [UIKeyCommand]? { (super.keyCommands ?? []) + (isEditable ? [UIKeyCommand(title: "Bold", action: #selector(pressBold), input: "b", modifierFlags: .command)] : []) }
    @objc private func pressBold() { toggleBold() }

    func toggleBold() {
        let place = selectedRange, isBold = isBold
        guard place.length > 0 else {
            typingAttributes = Self.style(typingAttributes, as: line(at: paragraph(at: place.location).location), bold: !isBold)
            return isMoved()
        }
        edit { Self.restyle($0, place, bold: !isBold) }
        selectedRange = place
        settle()
    }

    /// The box of a line. (An empty last one isn't done.)
    fileprivate func toggleCheck(at start: Int) {
        guard start < words.length, line(at: start).kind == .check else { return }
        let place = selectedRange
        edit { Self.restyle($0, paragraph(at: start), as: NoteLine(kind: .check, checked: !line(at: start).checked)) }
        selectedRange = place
        pressed = start
        UISelectionFeedbackGenerator().selectionChanged()
        settle()
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            let start = paragraph(at: selectedRange.location).location, line = line(at: start)
            guard line.kind == .check else { return nil }
            return [UIAccessibilityCustomAction(name: line.checked ? "Mark as Not Done" : "Mark as Done") { [weak self] _ in self?.toggleCheck(at: start); return true }]
        }
        set {}
    }

    /// Return: the next line is one of the same list, after a heading comes text, and an empty one ends its list.
    private func startLine() {
        let place = selectedRange, now = paragraph(at: place.location), line = line(at: now.location)
        if line.kind.isList, place.length == 0, isEmpty(now) { return setKind(line.kind) }
        // (Before the first letter: the empty line is the new one.)
        let isBefore = place.location == now.location && !isEmpty(now), next = isBefore ? line : NoteLine(kind: line.kind.isHeading ? .body : line.kind)
        edit { words in
            words.replaceCharacters(in: place, with: NSAttributedString(string: "\n", attributes: Self.style([:], as: isBefore ? NoteLine(kind: line.kind) : line)))
            let rest = (words.string as NSString).paragraphRange(for: NSRange(location: place.location + 1, length: 0))
            if rest.length > 0 { Self.restyle(words, rest, as: next) }
        }
        if place.location + 1 == words.length { last = next }
        selectedRange = NSRange(location: place.location + 1, length: 0)
        settle()
        scrollRangeToVisible(selectedRange)
    }

    /// At the start of a heading, or of something in a list, it is plain text first.
    override func deleteBackward() {
        let place = selectedRange, start = paragraph(at: place.location).location, kind = line(at: start).kind
        if markedTextRange == nil, place.length == 0, place.location == start, kind != .body { return setKind(kind) }
        super.deleteBackward()
    }

    // MARK: From elsewhere

    override func paste(_ sender: Any?) {
        let board = UIPasteboard.general
        var found: NoteDocument?
        if let data = board.data(forPasteboardType: "public.html"), data.count <= 4 << 20, let html = String(data: data, encoding: .utf8) { found = NoteHTMLImporter.document(from: html) }
        if found?.isEmpty != false { found = (board.string ?? board.url?.absoluteString).map { NoteDocument.fromPlainText($0) } }
        if let found, !found.isEmpty { insert(found) }
    }

    /// Its first line goes into the one the caret is in, unless that one is empty.
    private func insert(_ document: NoteDocument) {
        let place = selectedRange, now = paragraph(at: place.location), line = line(at: now.location), new = NoteText.attributed(document)
        guard words.length - place.length + new.length <= Self.longest else { return }
        let first = (new.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
        if first.length > 0, !isEmpty(now) || line.kind != .body { Self.restyle(new, first, as: line) }
        edit { $0.replaceCharacters(in: place, with: new) }
        selectedRange = NSRange(location: place.location + new.length, length: 0)
        tidy(selectedRange.location)
        settle()
        scrollRangeToVisible(selectedRange)
    }

    // MARK: What iOS writes

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard words.length - range.length + (text as NSString).length <= Self.longest else { return false }
        guard text == "\n", markedTextRange == nil else { return true }
        if selectedRange != range { selectedRange = range }
        startLine()
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        // (Letters that are still being chosen belong to the keyboard.)
        guard markedTextRange == nil else { return hint.isHidden = true }
        let start = paragraph(at: selectedRange.location).location
        if start > 0 { tidy(start - 1) }
        tidy(start)
        settle()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard markedTextRange == nil else { return }
        follow()
        isMoved()
    }

    /// A line is one thing from its first letter to its last: what was joined, spoken or dropped takes after its start.
    private func tidy(_ place: Int) {
        let range = paragraph(at: place)
        guard range.length > 0 else { return }
        let all = words.attributes(at: range.location, effectiveRange: nil), right = all[.noteKind] == nil ? current : line(at: range.location)
        var isRight = true
        words.enumerateAttributes(in: range) { all, _, stop in
            if all[.noteKind] as? String != right.kind.rawValue || right.kind == .check && all[.noteChecked] as? Bool != right.checked || all[.font] == nil { (isRight, stop.pointee) = (false, true) }
        }
        if !isRight { Self.restyle(words, range, as: right) }
    }

    /// What is written next is what its line is. (iOS would take after the line above.)
    private func follow() {
        current = line(at: paragraph(at: selectedRange.location).location)
        guard selectedRange.length == 0 else { return }
        let now = typingAttributes
        guard now[.noteKind] as? String != current.kind.rawValue || current.kind == .check && now[.noteChecked] as? Bool != current.checked || now[.link] != nil else { return }
        // (iOS forgets what is only ours with every letter: bold goes on from the one before, in the same line.)
        let place = selectedRange.location
        var before = place > paragraph(at: place).location ? words.attributes(at: place - 1, effectiveRange: nil) : [:]
        before[.link] = nil
        typingAttributes = Self.style(before, as: current)
    }

    private func settle(says: Bool = true) {
        let end = paragraph(at: words.length)
        if end.length > 0 { last = line(at: end.location) }
        follow()
        setNeedsLayout()
        if says { isChanged() }
        isMoved()
    }

    // MARK: Links

    private func link(at point: CGPoint) -> URL? {
        guard words.length > 0 else { return nil }
        let place = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top), glyph = layoutManager.glyphIndex(for: place, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).insetBy(dx: -4, dy: -4).contains(place) else { return nil }
        return words.attribute(.link, at: min(layoutManager.characterIndexForGlyph(at: glyph), words.length - 1), effectiveRange: nil) as? URL
    }

    @objc private func pressLink() { if let url = link(at: linkTap.location(in: self)).flatMap({ NoteLink.sanitized($0.absoluteString) }) { opens(url) } }

    // MARK: Beside the text

    override func layoutSubviews() {
        super.layoutSubviews()
        hint.isHidden = words.length > 0 || markedTextRange != nil
        if !hint.isHidden {
            hint.attributedText = NSAttributedString(string: last.kind == .h1 ? "Title" : "Note", attributes: [.font: NoteStyle.font(kind: last.kind), .foregroundColor: NoteStyle.faded])
            hint.sizeToFit()
            hint.frame.origin = CGPoint(x: textContainerInset.left + (last.kind.isList ? NoteStyle.indent : 0), y: textContainerInset.top)
        }
        placeMarkers()
    }

    private func placeMarkers() {
        let text = words.string as NSString, left = textContainerInset.left, top = textContainerInset.top, body = NoteStyle.font(kind: .body)
        var used = 0
        func place(_ line: NoteLine, _ start: Int, middle: CGFloat, lines: [CGRect]) {
            if used == markers.count {
                let new = NoteMarker()
                new.addAction(UIAction { [weak self, weak new] _ in if let new { self?.toggleCheck(at: new.start) } }, for: .touchUpInside)
                markers.append(new)
                addSubview(new)
            }
            markers[used].show(line, start: start, number: line.kind == .number ? number(at: start) : 0, at: CGPoint(x: left, y: top + middle), lines: lines.map { $0.offsetBy(dx: left, dy: top) }, isMoving: pressed == start && window != nil, traits: traitCollection)
            used += 1
        }
        if words.length > 0 {
            let seen = layoutManager.glyphRange(forBoundingRect: CGRect(x: 0, y: bounds.minY - top - 60, width: max(1, textContainer.size.width), height: bounds.height + 120), in: textContainer), letters = layoutManager.characterRange(forGlyphRange: seen, actualGlyphRange: nil)
            var start = text.paragraphRange(for: NSRange(location: min(letters.location, words.length), length: 0)).location
            while start < words.length, start <= NSMaxRange(letters) {
                let range = text.paragraphRange(for: NSRange(location: start, length: 0)), line = line(at: start)
                if line.kind.isList {
                    let glyph = layoutManager.glyphIndexForCharacter(at: start), base = layoutManager.location(forGlyphAt: glyph).y
                    var lines: [CGRect] = []
                    if line.checked {
                        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { place, used, _, _, _ in
                            // (Through the middle of its small letters.)
                            if used.width > 2 { lines.append(CGRect(x: used.minX, y: place.minY + base - body.xHeight / 2, width: used.width, height: 0)) }
                        }
                    }
                    place(line, start, middle: layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + base - body.capHeight / 2, lines: lines)
                }
                start = NSMaxRange(range)
            }
        }
        if last.kind.isList, words.length == 0 || isBreak(words.length - 1) { place(last, words.length, middle: layoutManager.extraLineFragmentRect.minY + body.lineHeight / 2, lines: []) }
        markers.dropFirst(used).forEach { $0.isHidden = true }
        pressed = nil
    }

    private func number(at start: Int) -> Int {
        var number = 1, place = start
        while place > 0 {
            let before = paragraph(at: place - 1).location
            guard line(at: before).kind == .number else { break }
            (number, place) = (number + 1, before)
        }
        return number
    }

    /// An empty last line stands where its text is going to.
    override func caretRect(for position: UITextPosition) -> CGRect {
        var caret = super.caretRect(for: position)
        if last.kind.isList, offset(from: beginningOfDocument, to: position) == words.length, words.length == 0 || isBreak(words.length - 1) { caret.origin.x = max(caret.minX, textContainerInset.left + NoteStyle.indent) }
        return caret
    }
}

/// A link is opened while nobody writes. Otherwise a finger puts the caret there, as everywhere.
private final class LinkTap: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    var isWanted: (CGPoint) -> Bool = { _ in false }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { isWanted(touch.location(in: view)) }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other.view === view }
}

/// A line's box, dot or number.
private final class NoteMarker: UIButton {
    private(set) var start = 0
    private let drawn = CAShapeLayer(), tick = CAShapeLayer(), struck = CAShapeLayer()
    private let label = UILabel()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        for layer in [drawn, struck, tick] {
            layer.fillColor = nil
            (layer.lineCap, layer.lineJoin) = (.round, .round)
            // (What isn't asked to move is where it belongs at once.)
            layer.actions = ["path": NSNull(), "strokeEnd": NSNull(), "strokeColor": NSNull(), "fillColor": NSNull(), "opacity": NSNull(), "hidden": NSNull(), "position": NSNull()]
            self.layer.addSublayer(layer)
        }
        label.isUserInteractionEnabled = false
        addSubview(label)
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { nil }

    /// `place`: the left edge and the middle of the line. `lines`: where its words are struck out.
    func show(_ line: NoteLine, start: Int, number: Int, at place: CGPoint, lines: [CGRect], isMoving: Bool, traits: UITraitCollection) {
        let isSame = self.start == start
        self.start = start
        isHidden = false
        isUserInteractionEnabled = line.kind == .check
        let grown = NoteStyle.indent / 38, side = 24 * grown, ink = NoteStyle.ink.resolvedColor(with: traits).cgColor
        let new = CGRect(x: place.x - 10, y: place.y - 22 * grown, width: 44 * grown, height: 44 * grown)
        if frame != new { UIView.performWithoutAnimation { frame = new } }
        let box = CGRect(x: 10, y: new.height / 2 - side / 2, width: side, height: side)
        label.isHidden = line.kind != .number
        drawn.isHidden = line.kind == .number
        [tick, struck].forEach { $0.isHidden = line.kind != .check }
        switch line.kind {
        case .number:
            label.attributedText = NSAttributedString(string: "\(number).", attributes: [.font: NoteStyle.font(kind: .body, bold: true), .foregroundColor: NoteStyle.ink])
            label.sizeToFit()
            label.center = CGPoint(x: max(box.minX + label.bounds.width / 2, box.maxX - label.bounds.width / 2), y: box.midY)
        case .bullet:
            drawn.path = UIBezierPath(ovalIn: CGRect(x: box.midX - 3.5 * grown, y: box.midY - 3.5 * grown, width: 7 * grown, height: 7 * grown)).cgPath
            (drawn.fillColor, drawn.strokeColor) = (ink, nil)
        default:
            drawn.path = UIBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), cornerRadius: 7 * grown).cgPath
            (drawn.fillColor, drawn.strokeColor, drawn.lineWidth) = (nil, ink, 2.2)
            // It goes over the edge of its box, as a pen does.
            let scale = 1.28 * grown
            tick.path = PenDrawing.read("M4 11C8 13 10 16 11.5 20 14 12 18 6 24 1").applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: box.minX - 1 * grown, ty: box.minY - 5 * grown)).cgPath
            (tick.strokeColor, tick.lineWidth) = (UIColor(Color.signal).resolvedColor(with: traits).cgColor, 3.2 * grown)
            let path = UIBezierPath()
            for line in lines {
                path.move(to: CGPoint(x: line.minX - 2 - new.minX, y: line.minY - new.minY))
                path.addCurve(to: CGPoint(x: line.maxX + 2 - new.minX, y: line.minY - new.minY), controlPoint1: CGPoint(x: line.minX + line.width * 0.3 - new.minX, y: line.minY - 1.5 - new.minY), controlPoint2: CGPoint(x: line.minX + line.width * 0.7 - new.minX, y: line.minY + 1.5 - new.minY))
            }
            struck.path = path.cgPath
            (struck.strokeColor, struck.lineWidth) = (NoteStyle.faded.resolvedColor(with: traits).cgColor, 1.8)
            draw(tick, line.checked, isMoving: isMoving, isSame: isSame, after: 0)
            draw(struck, line.checked, isMoving: isMoving, isSame: isSame, after: 0.16)
        }
    }

    private func draw(_ line: CAShapeLayer, _ isThere: Bool, isMoving: Bool, isSame: Bool, after wait: Double) {
        line.strokeEnd = isThere ? 1 : 0
        // (A line without length still has its round end.)
        line.opacity = isThere ? 1 : 0
        // (While it is drawn the text may be laid out again.)
        if !isThere || !isSame { line.removeAnimation(forKey: "pen") }
        guard isMoving, isThere, !UIAccessibility.isReduceMotionEnabled else { return }
        let pen = CABasicAnimation(keyPath: "strokeEnd")
        (pen.fromValue, pen.toValue, pen.duration, pen.beginTime, pen.fillMode) = (0, 1, 0.26, CACurrentMediaTime() + wait, .backwards)
        pen.timingFunction = CAMediaTimingFunction(name: .easeOut)
        line.add(pen, forKey: "pen")
    }
}
