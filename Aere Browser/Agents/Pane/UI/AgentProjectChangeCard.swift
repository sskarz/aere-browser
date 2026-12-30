//
//  AgentProjectChangeCard.swift
//  Aere Browser
//
//  (Agents set up their project, 2026-12-29, docs/features/project-changes.md) An agent asks for a tool or a skill for its project, or for
//  other instructions or models: a card that shows all of what a yes does. A tool with its whole command or address and a field for each
//  key it needs, a skill with all of its text, instructions with the lines that go and come. It scrolls when the pane is too short.
//
//  It is an `AgentPanePermissionCard` and keeps its guard. This card (and a phone's) is the only way to say yes to such a change
//  (`AgentPaneChat.approveChange`). A key goes from its field to the Keychain: it is never in the chat, and never read out.
//
//  Identifiers: `aere.agentPane.change.yes`, `.no`, `.key.<n>`, `.problem`.
//

import AereAgentKit
import AppKit

final class AgentProjectChangeCard: AgentPanePermissionCard, NSTextFieldDelegate {
    let change: AgentProjectChange
    /// The yes, with the keys by name.
    var onYes: (([String: String]) -> Void)?
    /// It got a sentence more, or less, to show.
    var onHeightChange: (() -> Void)?
    /// Answered: it only stands here until the answer has got there (another Mac's chat).
    var isSettled = false

    private let titleLabel = AgentPaneRowView.label("", font: AereTheme.nsTitleFont(size: 17, weight: .bold), selectable: false)
    private let problemLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .accent, selectable: false)
    let yesButton = ScribbleNSButton(frame: .zero)
    let noButton = ScribbleNSButton(frame: .zero)
    private(set) var keyBoxes: [(name: String, box: ScribbleFieldBox)] = []
    /// What a yes does, one under the other. Each with its words at their usual size and the room above it.
    private var parts: [(view: NSTextField, words: NSAttributedString, gap: CGFloat)] = []
    let scroll = AgentPaneInnerScrollView()
    private let document = Document(frame: .zero)

    init(request: AgentChatPermissionRequest, change: AgentProjectChange, agentName: String) {
        self.change = change
        super.init(request: request, agentName: agentName)
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: "\(agentName) asks: \(change.question)")
        setAccessibilityValue(change.question)
        titleLabel.stringValue = change.question
        addSubview(titleLabel)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        // Always in sight when there is more than shows: what is cut off may be the part that matters.
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        addSubview(scroll)
        setUpParts()
        setUpKeys()
        setUpFooter()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Setting up

    private static let body = AereTheme.nsBodyFont(size: 13.5), small = AereTheme.nsBodyFont(size: 12.5)
    private static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    private func setUpParts() {
        func add(_ text: NSAttributedString, gap: CGFloat = 8) {
            let label = AgentPaneRowView.label("", font: Self.body)
            label.allowsEditingTextAttributes = true  // (or a click makes it plain)
            label.attributedStringValue = text
            document.addSubview(label)
            parts.append((label, text, gap))
        }
        if let tool = change.tool {
            // (A command is broken anywhere, so that all of it shows.)
            add(Self.words(tool.target, Self.mono, .ink, breaksAnywhere: true), gap: 0)
            if tool.isProgram { add(Self.words("A program that runs on your Mac", Self.small, .inkSecondary), gap: 6) }
        }
        if let skill = change.skill {
            add(Self.words(skill.summary, Self.body, .ink), gap: 0)
            add(Self.words(skill.text, Self.small, .inkSecondary), gap: 10)
        }
        if let instructions = change.instructions {
            add(Self.words("Instructions", Self.small, .inkSecondary), gap: 0)
            for (index, line) in instructions.shortLines.enumerated() {
                // (An empty line that comes or goes is a change too.)
                let text = line.text.isEmpty ? " " : line.text
                let words = switch line.kind {
                case .same: Self.words(text, Self.body, .inkSecondary)
                case .gone: Self.words("\u{2212} " + text, Self.body, .accent, isStruck: true)
                case .new: Self.words("+ " + text, AereTheme.nsBodyFont(size: 13.5, weight: .semibold), .ink)
                }
                add(words, gap: index == 0 ? 4 : 2)
            }
        }
        for model in change.models ?? [] {
            let line = NSMutableAttributedString(attributedString: Self.words("\(model.title) ", Self.body, .inkSecondary))
            line.append(Self.words(model.old, Self.body, .accent, isStruck: true))
            line.append(Self.words("  \u{2192}  ", Self.body, .inkSecondary))
            line.append(Self.words(model.new, AereTheme.nsBodyFont(size: 13.5, weight: .semibold), .ink))
            add(line, gap: parts.isEmpty ? 0 : 10)
        }
    }

    private static func words(_ text: String, _ font: NSFont, _ swatch: AereTheme.Swatch, isStruck: Bool = false, breaksAnywhere: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = breaksAnywhere ? .byCharWrapping : .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: swatch.nsColor, .paragraphStyle: paragraph]
        if isStruck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: text, attributes: attributes)
    }

    private func setUpKeys() {
        for (index, name) in change.keys.enumerated() {
            let box = ScribbleFieldBox(identifier: "aere.agentPane.change.key.\(index)", placeholder: change.hint(forKey: name), isSecret: true)
            box.field.delegate = self
            box.field.target = self
            box.field.action = #selector(returnPressed(_:))
            box.toolTip = name
            document.addSubview(box)
            keyBoxes.append((name, box))
        }
    }

    private func setUpFooter() {
        problemLabel.isHidden = true
        ScribbleLabels.identify(problemLabel, "aere.agentPane.change.problem")
        addSubview(problemLabel)
        for (button, title, id, style) in [(noButton, change.no, "no", ScribbleNSButton.Style.secondary), (yesButton, change.yes, "yes", .primary)] {
            let identifier = "aere.agentPane.change.\(id)"
            button.title = title
            button.style = style
            button.seed = AereTheme.seed(for: identifier)
            ScribbleLabels.identify(button, identifier, label: title)
            button.target = self
            button.refusesFirstResponder = true
            addSubview(button)
        }
        noButton.action = #selector(noPressed)
        yesButton.action = #selector(yesPressed)
        if let skip = request.options.first(where: { $0.id == AgentChatQuestion.skipID }) { buttons = [(skip, noButton)] }
    }

    /// The words again at the chat's size.
    override func resize() {
        super.resize()
        titleLabel.font = AereTheme.nsTitleFont(size: style.sized(17), weight: .bold)
        problemLabel.font = AereTheme.nsBodyFont(size: style.sized(12.5))
        for part in parts { part.view.attributedStringValue = style.sized(part.words) }
    }

    // MARK: Answering

    override var acceptsAnswer: Bool { !isSettled && super.acceptsAnswer }

    private var keys: [String: String] {
        Dictionary(keyBoxes.map { ($0.name, $0.box.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) }, uniquingKeysWith: { first, _ in first })
    }

    private var canSayYes: Bool { keys.values.allSatisfy { !$0.isEmpty } }

    private func refresh() {
        yesButton.isEnabled = canSayYes
        yesButton.alphaValue = canSayYes ? 1 : 0.45
    }

    @objc private func yesPressed() {
        guard canSayYes, acceptsAnswer else { return }
        say(nil)
        onYes?(keys)
    }

    @objc private func noPressed() {
        guard acceptsAnswer else { return }
        onAnswer?(AgentChatQuestion.skipID)
    }

    /// Return in a key's field: on to the next empty one, then it is the yes.
    @objc private func returnPressed(_ sender: NSTextField) {
        if let empty = keyBoxes.first(where: { $0.box.field.stringValue.isEmpty }) {
            window?.makeFirstResponder(empty.box.field)
        } else {
            yesPressed()
        }
    }

    func controlTextDidChange(_ notification: Notification) { refresh() }

    /// Why the yes couldn't be taken.
    func say(_ problem: String?) {
        guard problemLabel.stringValue != problem ?? "" else { return }
        problemLabel.stringValue = problem ?? ""
        problemLabel.isHidden = problem == nil
        needsLayout = true
        onHeightChange?()
        guard let problem else { return }
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested,
                             userInfo: [.announcement: problem, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Layout

    private static let pad: CGFloat = 16, footerHeight: CGFloat = 34, keyHeight: CGFloat = 34
    private static func inner(_ width: CGFloat) -> CGFloat { max(60, width - margins.left - margins.right - 2 * pad) }

    private func titleHeight(_ width: CGFloat) -> CGFloat { AgentPaneRowView.textHeight(titleLabel, width: width) }
    private func problemHeight(_ width: CGFloat) -> CGFloat { problemLabel.isHidden ? 0 : AgentPaneRowView.textHeight(problemLabel, width: width) + 10 }

    /// Everything but the parts.
    private func fixedHeight(_ inner: CGFloat) -> CGFloat {
        Self.margins.top + 14 + titleHeight(inner) + 10 + problemHeight(inner) + 12 + Self.footerHeight + 12 + Self.margins.bottom
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        let inner = Self.inner(width)
        return fixedHeight(inner) + placeParts(width: inner, place: false)
    }

    @discardableResult
    private func placeParts(width: CGFloat, place: Bool) -> CGFloat {
        var y: CGFloat = 0
        for (index, part) in parts.enumerated() {
            y += index == 0 ? 0 : part.gap
            let height = AgentPaneRowView.textHeight(part.view, width: width)
            // (A label draws its words 2 pt in from its sides.)
            if place { part.view.frame = NSRect(x: -2, y: y, width: width + 2, height: height) }
            y += height
        }
        for (_, box) in keyBoxes {
            y += 10
            if place { box.frame = NSRect(x: 0, y: y, width: width, height: Self.keyHeight) }
            y += Self.keyHeight
        }
        return y + 1
    }

    override func layout() {
        super.layout()
        noteWhereItIs()
        let sheet = sheetRect, left = sheet.minX + Self.pad, inner = Self.inner(bounds.width)
        let titleHeight = titleHeight(inner)
        titleLabel.frame = NSRect(x: left - 2, y: sheet.minY + 14, width: inner + 2, height: titleHeight)
        let footerY = sheet.maxY - 12 - Self.footerHeight
        let problemHeight = problemHeight(inner)
        if !problemLabel.isHidden { problemLabel.frame = NSRect(x: left - 2, y: footerY - 12 - problemHeight + 10, width: inner + 2, height: problemHeight - 10) }
        let top = titleLabel.frame.maxY + 10, room = max(1, footerY - 12 - problemHeight - top)
        let isLong = placeParts(width: inner, place: false) > room + 1
        if scroll.hasVerticalScroller != isLong { scroll.hasVerticalScroller = isLong }
        scroll.frame = NSRect(x: left, y: top, width: inner, height: room)
        let width = isLong ? inner - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) - 4 : inner
        document.frame = NSRect(x: 0, y: 0, width: width, height: placeParts(width: width, place: true))
        ScribbleButtonRow.layout(trailing: [noButton, yesButton], in: NSRect(x: left, y: footerY, width: inner, height: Self.footerHeight))
        needsDisplay = true
    }

    /// What a yes does, in the card's scroll view. Dragging on it never moves the window.
    private final class Document: FlippedView {
        override var mouseDownCanMoveWindow: Bool { false }
    }
}
