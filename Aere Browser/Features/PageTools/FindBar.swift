//
//  FindBar.swift
//  Aere Browser
//
//  Find in page (M5, ⌘F): a small Scribble card at the top right of the page card. WKWebView.find selects
//  and scrolls to matches (wrapping, optionally case-sensitive); WKFindResult only says whether something
//  matched, so the "2 of 5" count comes from counting the needle in the page's visible text in Aere's script
//  world. Return / ⌘G go to the next match, ⇧Return / ⇧⌘G to the previous one, Esc closes. It always acts on
//  the focused tab (the focused pane in Split View).
//

import AppKit
import Foundation

final class FindBarView: ScribbleDrawnView, NSTextFieldDelegate {
    let inputBox = ScribbleFieldBox(identifier: "aere.findInput", placeholder: "Find on page")
    let matchLabel = ScribbleLabels.body("", size: 11.5)
    let previousButton = ScribbleIconButton(glyph: .chevronUp, identifier: "aere.findPrevButton", label: "Previous Match")
    let nextButton = ScribbleIconButton(glyph: .chevronDown, identifier: "aere.findNextButton", label: "Next Match")
    let caseToggle = ScribbleNSButton.make("Aa", identifier: "aere.findCaseSensitiveToggle", target: nil, action: nil)
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.findCloseButton", label: "Close Find")
    /// (M16c) Ask on Page: the toggle (only while AI and the "Ask about a page" switch are on), and a hint that
    /// takes the match label's place while the text reads like a question.
    let askToggle = ScribbleNSButton.make("Ask", identifier: "aere.findAskToggle", target: nil, action: nil)
    let askHint = ScribbleNSButton.make("Ask the page?", identifier: "aere.findAskHint", target: nil, action: nil)
    private(set) var isAskAvailable = false
    private(set) var isAskMode = false

    var onTextChange: ((String) -> Void)?
    /// (M16c) Ask mode on / off, and a question sent with Return in Ask mode.
    var onToggleAsk: ((Bool) -> Void)?
    var onAsk: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onToggleCase: (() -> Void)?
    var onClose: (() -> Void)?

    static let size = NSSize(width: 400, height: 50)
    /// (M16c) The bar is wider while it carries the Ask toggle.
    static let askWidth: CGFloat = 456
    var preferredWidth: CGFloat { isAskAvailable ? Self.askWidth : Self.size.width }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.findBar", label: "Find on Page")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(matchLabel, "aere.findMatchLabel", label: "Matches")
        matchLabel.alignment = .right
        inputBox.field.delegate = self
        caseToggle.setAccessibilityLabel("Match Case")
        caseToggle.toolTip = "Match Case"
        for (button, action) in [(previousButton, #selector(previousAction)), (nextButton, #selector(nextAction)),
                                 (closeButton, #selector(closeAction))] {
            button.target = self
            button.action = action
        }
        caseToggle.target = self
        caseToggle.action = #selector(caseAction)
        setCaseSensitive(false)
        askToggle.target = self
        askToggle.action = #selector(askToggleAction)
        askToggle.setAccessibilityLabel("Ask this page a question")
        askToggle.toolTip = "Ask this page a question (on this Mac)"
        askToggle.setAccessibilityValue("off")
        askToggle.isHidden = true
        askHint.target = self
        askHint.action = #selector(askHintAction)
        askHint.isHidden = true
        [inputBox, matchLabel, previousButton, nextButton, caseToggle, askToggle, askHint, closeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    func setCaseSensitive(_ on: Bool) {
        caseToggle.isCircled = on
        caseToggle.setAccessibilityValue(on ? "on" : "off")
    }

    func setMatches(current: Int, total: Int, hasText: Bool) {
        let text = !hasText ? "" : total == 0 ? "No matches" : "\(current) of \(total)"
        matchLabel.stringValue = text
        matchLabel.setAccessibilityValue(text)
        matchLabel.textColor = (hasText && total == 0 ? AereTheme.Swatch.accent : AereTheme.Swatch.inkSecondary).nsColor
        previousButton.isEnabled = total > 0
        nextButton.isEnabled = total > 0
    }

    /// (Basics) In a PDF: found or not is all WebKit says.
    func setFound(_ found: Bool) {
        setMatches(current: 0, total: found ? 1 : 0, hasText: true)
        guard found else { return }
        matchLabel.stringValue = "Found"
        matchLabel.setAccessibilityValue("Found")
    }

    override func layout() {
        super.layout()
        let face = bounds.insetBy(dx: 1, dy: 1)
        let size: CGFloat = 26
        let y = (face.height - AereTheme.compactShadowOffset - size) / 2 + 1
        closeButton.frame = NSRect(x: face.maxX - AereTheme.compactShadowOffset - 8 - size, y: y, width: size, height: size)
        var left = closeButton.frame.minX - 2
        if isAskAvailable {
            let askWidth: CGFloat = 44
            askToggle.frame = NSRect(x: left - askWidth, y: y - 3, width: askWidth, height: 32)
            left = askToggle.frame.minX - 2
        }
        if isAskMode {
            // Ask mode needs only the field: the match controls go.
            inputBox.frame = NSRect(x: 10, y: y - 2, width: left - 16, height: 30)
            return
        }
        nextButton.frame = NSRect(x: left - size, y: y, width: size, height: size)
        previousButton.frame = nextButton.frame.offsetBy(dx: -(size + 2), dy: 0)
        let caseWidth: CGFloat = 40
        caseToggle.frame = NSRect(x: previousButton.frame.minX - 4 - caseWidth, y: y - 3, width: caseWidth, height: 32)
        let labelWidth: CGFloat = 74
        let labelHeight = matchLabel.fittingSize.height
        matchLabel.frame = NSRect(x: caseToggle.frame.minX - 4 - labelWidth, y: y + (26 - labelHeight) / 2,
                                  width: labelWidth, height: labelHeight)
        askHint.frame = NSRect(x: matchLabel.frame.minX - 18, y: y - 3, width: labelWidth + 18, height: 32)
        inputBox.frame = NSRect(x: 10, y: y - 2, width: askHint.frame.minX - 8 - 10, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        ScribbleCardPainter.drawCard(ctx, rect: NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2),
                                     seed: AereTheme.seed(for: "findBar"), dark: dark, offset: off)
    }

    // MARK: Actions

    @objc private func previousAction() { onPrevious?() }
    @objc private func nextAction() { onNext?() }
    @objc private func caseAction() { onToggleCase?() }
    @objc private func closeAction() { onClose?() }
    @objc private func askToggleAction() { setAskMode(!isAskMode) }
    @objc private func askHintAction() { setAskMode(true) }

    // MARK: Ask on Page (M16c)

    /// Shows the Ask toggle (only while AI and the "Ask about a page" switch are on). Turning it off leaves Ask mode.
    func setAskAvailable(_ available: Bool) {
        guard available != isAskAvailable else { return }
        isAskAvailable = available
        if !available, isAskMode { setAskMode(false) }
        askToggle.isHidden = !available
        updateModeControls()
        superview?.needsLayout = true
        needsLayout = true
    }

    /// Ask mode: the field takes a question and Return sends it; the match controls are hidden. Find mode: the
    /// bar is exactly what it was.
    func setAskMode(_ on: Bool) {
        guard on != isAskMode, !on || isAskAvailable else { return }
        isAskMode = on
        askToggle.isCircled = on
        askToggle.setAccessibilityValue(on ? "on" : "off")
        inputBox.field.placeholderAttributedString = NSAttributedString(
            string: on ? "Ask this page a question" : "Find on page",
            attributes: [.font: AereTheme.nsBodyFont(size: 14), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor])
        updateModeControls()
        needsLayout = true
        onToggleAsk?(on)
    }

    /// A text that reads like a question: ends with "?" or starts with a question word.
    static func looksLikeQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return false }
        if trimmed.hasSuffix("?") { return true }
        let words = trimmed.lowercased().split(separator: " ")
        guard words.count >= 3, let first = words.first else { return false }
        return ["who", "what", "when", "where", "why", "how", "which", "is", "are", "can", "does", "do", "did", "should", "will"]
            .contains(String(first))
    }

    private func updateModeControls() {
        let find = !isAskMode
        for control in [matchLabel, previousButton, nextButton, caseToggle] as [NSView] { control.isHidden = !find }
        updateHint()
    }

    private func updateHint() {
        let show = isAskAvailable && !isAskMode && Self.looksLikeQuestion(inputBox.field.stringValue)
        askHint.isHidden = !show
        matchLabel.isHidden = isAskMode || show
    }

    func controlTextDidChange(_ obj: Notification) {
        if isAskMode { return }
        updateHint()
        onTextChange?(inputBox.field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            if isAskMode {
                let question = inputBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !question.isEmpty { onAsk?(question) }
                return true
            }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { onPrevious?() } else { onNext?() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        default:
            return false
        }
    }
}

/// Find state for one window: the text, case option and match position for the focused tab.
@MainActor
final class FindSession {
    let bar = FindBarView()
    private(set) weak var tab: WebKitTab?
    private(set) var text = ""
    private(set) var caseSensitive = false
    private(set) var total = 0
    private(set) var current = 0
    /// (Basics) In a PDF: something was found, how much isn't known.
    private(set) var isUncounted = false
    /// Drops results of searches that a newer keystroke superseded.
    private var generation = 0

    init() {
        bar.onTextChange = { [weak self] text in self?.setText(text) }
        bar.onNext = { [weak self] in self?.step(backwards: false) }
        bar.onPrevious = { [weak self] in self?.step(backwards: true) }
        bar.onToggleCase = { [weak self] in self?.toggleCase() }
        bar.setMatches(current: 0, total: 0, hasText: false)
    }

    /// Searches another tab (selection changed while the bar is open).
    func retarget(_ tab: WebKitTab?) {
        guard tab !== self.tab else { return }
        self.tab?.clearFindSelection()
        self.tab = tab
        search()
    }

    func setText(_ text: String) {
        self.text = text
        search()
    }

    func toggleCase() {
        caseSensitive.toggle()
        bar.setCaseSensitive(caseSensitive)
        search()
    }

    /// Recounts and selects the first match.
    func search() {
        generation += 1
        let generation = generation
        let text = text, caseSensitive = caseSensitive
        isUncounted = false
        guard let tab, !text.isEmpty else {
            total = 0
            current = 0
            self.tab?.clearFindSelection()
            bar.setMatches(current: 0, total: 0, hasText: !text.isEmpty)
            return
        }
        tab.clearFindSelection()
        tab.countMatches(of: text, caseSensitive: caseSensitive) { [weak self, weak tab] count in
            guard let self, let tab, generation == self.generation else { return }
            self.total = count ?? 0
            self.current = 0
            guard count != 0 else {
                self.bar.setMatches(current: 0, total: 0, hasText: true)
                return
            }
            tab.find(text, backwards: false, caseSensitive: caseSensitive) { [weak self] found in
                guard let self, generation == self.generation else { return }
                guard count != nil else {
                    self.isUncounted = found
                    return self.bar.setFound(found)
                }
                self.current = found ? 1 : 0
                self.bar.setMatches(current: self.current, total: self.total, hasText: true)
            }
        }
    }

    func step(backwards: Bool) {
        guard let tab, total > 0 || isUncounted else { return }
        let generation = generation
        tab.find(text, backwards: backwards, caseSensitive: caseSensitive) { [weak self] found in
            guard let self, found, !self.isUncounted, generation == self.generation else { return }
            if backwards {
                self.current = self.current <= 1 ? self.total : self.current - 1
            } else {
                self.current = self.current >= self.total ? 1 : self.current + 1
            }
            self.bar.setMatches(current: self.current, total: self.total, hasText: true)
        }
    }

    func end() {
        generation += 1
        tab?.clearFindSelection()
        tab = nil
    }
}
