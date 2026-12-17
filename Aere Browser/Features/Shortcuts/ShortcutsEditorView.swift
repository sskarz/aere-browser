//
//  ShortcutsEditorView.swift
//  Aere Browser
//
//  (M13b) Settings ▸ Shortcuts (`aere.shortcutsEditor`): every `BrowserShortcut` in sections, each with a recorder
//  (`aere.shortcutsEditor.recorder.<id>`) and a Reset button that shows once it was changed
//  (`aere.shortcutsEditor.reset.<id>`), plus Reset All. Click a recorder (or press it with VoiceOver), then press
//  the new keys: Esc cancels, ⌫ / ⌦ removes the shortcut. Refusals (no ⌘ or ⌃, a macOS shortcut) show in the
//  banner (`aere.shortcutsEditor.message`); a combo another shortcut has offers Swap / Keep Current
//  (`aere.shortcutsEditor.swap` / `.keep`). Changes apply at once to every window and the menu bar.
//
//  (Managing things) A row can have the keyboard (`KeyedItemView`): Return records, ⌫ removes its keys, right-click has both and
//  Reset. Removing, Reset and Reset All can be undone.
//
//  AppKit only, drawn in Scribble (paper, ink outlines, the red cursor while recording), so tests find and press
//  everything and drive the recorder with real key events.
//

import AppKit
import Foundation
import SwiftUI

/// A page of the Settings window (`AereSettingsTabsView`).
@MainActor
protocol AereSettingsPage: NSView {
    /// Re-read the settings (the window was shown, or another window changed them).
    func refresh()
}

extension AereSettingsPaneView: AereSettingsPage {}

/// One shortcut's key field. Click to record; the next key press (with ⌘ or ⌃) is offered to the editor.
final class ShortcutRecorderView: ScribbleDrawnView {
    /// A combo was pressed (the editor decides whether it is taken).
    var onRecord: ((KeyCombo) -> Void)?
    /// ⌫ / ⌦ while recording: remove the shortcut.
    var onClear: (() -> Void)?
    /// Recording started (the editor clears an old message and stops other recorders).
    var onBegin: (() -> Void)?

    private(set) var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            heldModifiers = []
            updateAccessibility()
            needsDisplay = true
        }
    }
    /// The bound keys ("⇧⌘T", "None").
    var displayText = "" {
        didSet {
            guard displayText != oldValue else { return }
            updateAccessibility()
            needsDisplay = true
        }
    }
    /// Modifiers held while recording (drawn as "⌘…" so the person sees what will be recorded).
    private var heldModifiers: KeyCombo.Modifiers = [] { didSet { needsDisplay = true } }

    init(shortcut: BrowserShortcut) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.shortcutsEditor.recorder.\(shortcut.id)", label: "\(shortcut.title) shortcut")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Press to record a new shortcut")
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated {
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        }
    }

    /// (M13b QA, #234) Ends recording when the window closes. A closed Settings window keeps its first responder,
    /// so the recorder would still say "recording" (and take the next key) when the window came back.
    private var closeObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        isRecording = false
        guard let window else { return }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                               queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.endRecording() }
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// The first click into an inactive Settings window starts recording (otherwise it only activates the window; #38).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    private func updateAccessibility() {
        setAccessibilityValue(isRecording ? "recording" : displayText)
    }

    func beginRecording() {
        onBegin?()
        isRecording = true
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    func endRecording() {
        isRecording = false
        let row = returnsTo
        returnsTo = nil
        if window?.firstResponder === self { window?.makeFirstResponder(row) }
    }

    /// Records for a row that has the keyboard, and gives it back to the row.
    func beginRecording(returningTo row: NSView) {
        beginRecording()
        returnsTo = row
    }

    private weak var returnsTo: NSView?

    override func mouseDown(with event: NSEvent) { beginRecording() }

    override func accessibilityPerformPress() -> Bool {
        beginRecording()
        return true
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        returnsTo = nil
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            // Space or Return on a focused recorder starts recording, like pressing a button.
            if event.keyCode == 49 || event.keyCode == 36 { beginRecording() } else { super.keyDown(with: event) }
            return
        }
        handle(event)
    }

    /// ⌘ and ⌃ combos arrive here before `keyDown` (and before the menu bar): while recording they are the
    /// shortcut being recorded, not commands.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        handle(event)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else { return super.flagsChanged(with: event) }
        heldModifiers = KeyCombo.Modifiers(event.modifierFlags)
    }

    private func handle(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if modifiers.isEmpty, event.keyCode == 53 {
            endRecording()
            return
        }
        if modifiers.isEmpty, event.keyCode == 51 || event.keyCode == 117 {
            endRecording()
            onClear?()
            return
        }
        guard let combo = KeyCombo(event: event) else { return AereSound.beep() }
        endRecording()
        onRecord?(combo)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "recorder")
        let box = bounds.insetBy(dx: 1, dy: 2)
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: seed, dark: dark, radius: 8, offset: 0,
                                     face: isRecording ? .card : .paper,
                                     lineWidth: isRecording ? AereTheme.line : AereTheme.hairline, wobble: 0.4)
        let text: String
        let swatch: AereTheme.Swatch
        if isRecording {
            text = heldModifiers.isEmpty ? "Type shortcut…" : heldModifiers.symbols + "…"
            swatch = .inkSecondary
            // The red text cursor: this field is listening.
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fill(CGRect(x: box.minX + 9, y: box.midY - 8, width: 3, height: 16))
        } else {
            text = displayText
            swatch = displayText == "None" ? .inkSecondary : .ink
        }
        let font = isRecording || displayText == "None" ? AereTheme.nsBodyFont(size: 12) : AereTheme.nsBodyFont(size: 13, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: swatch.resolved(dark: dark)]
        let size = (text as NSString).size(withAttributes: attributes)
        let maxWidth = box.width - 26
        let drawn = size.width > maxWidth ? NSRect(x: box.minX + 18, y: box.midY - size.height / 2, width: maxWidth,
                                                   height: size.height)
            : NSRect(x: box.midX - size.width / 2 + (isRecording ? 4 : 0), y: box.midY - size.height / 2,
                     width: size.width, height: size.height)
        (text as NSString).draw(with: drawn, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin],
                                attributes: attributes)
    }
}

/// One row: the shortcut's name, its recorder, and Reset (only once changed); below them, when macOS itself takes
/// the row's keys (Mission Control's desktop switching), a line that says so (`aere.shortcutsEditor.systemNote.<id>`).
final class ShortcutRowView: KeyedItemView {
    let shortcut: BrowserShortcut
    let recorder: ShortcutRecorderView
    let resetButton: ScribbleNSButton
    let systemNote: NSTextField
    private let titleLabel: NSTextField

    static let height: CGFloat = 36
    /// Room for the focus line round the row.
    static let inset: CGFloat = 6

    init(shortcut: BrowserShortcut, target: AnyObject, resetAction: Selector) {
        self.shortcut = shortcut
        recorder = ShortcutRecorderView(shortcut: shortcut)
        resetButton = ScribbleNSButton.make("Reset", identifier: "aere.shortcutsEditor.reset.\(shortcut.id)", target: target,
                                            action: resetAction)
        resetButton.setAccessibilityLabel("Reset \(shortcut.title)")
        titleLabel = ScribbleLabels.body(shortcut.title, size: 13, swatch: .ink, weight: .medium)
        systemNote = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
        systemNote.lineBreakMode = .byWordWrapping
        systemNote.maximumNumberOfLines = 3
        systemNote.isHidden = true
        super.init(itemID: shortcut.id)
        ScribbleLabels.identify(self, "aere.shortcutsEditor.row.\(shortcut.id)", label: shortcut.title)
        ScribbleLabels.identify(systemNote, "aere.shortcutsEditor.systemNote.\(shortcut.id)")
        [titleLabel, recorder, resetButton, systemNote].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The macOS note (nil hides it).
    var systemNoteText: String? {
        get { systemNote.isHidden ? nil : systemNote.stringValue }
        set {
            systemNote.stringValue = newValue ?? ""
            systemNote.isHidden = newValue == nil
            needsLayout = true
        }
    }

    /// The row's height at `width`: the key row, plus the note when it shows.
    func height(forWidth width: CGFloat) -> CGFloat {
        guard !systemNote.isHidden else { return Self.height }
        systemNote.preferredMaxLayoutWidth = max(40, width)
        return Self.height + ceil(systemNote.fittingSize.height) + 6
    }

    override func layout() {
        super.layout()
        let resetWidth = resetButton.intrinsicContentSize.width
        resetButton.frame = NSRect(x: bounds.width - Self.inset - resetWidth, y: (Self.height - 34) / 2, width: resetWidth, height: 34)
        let recorderWidth: CGFloat = 150
        recorder.frame = NSRect(x: resetButton.frame.minX - 10 - recorderWidth, y: 3, width: recorderWidth,
                                height: Self.height - 6)
        let height = titleLabel.fittingSize.height
        titleLabel.frame = NSRect(x: Self.inset, y: (Self.height - height) / 2, width: max(0, recorder.frame.minX - 10 - Self.inset),
                                  height: height)
        if !systemNote.isHidden {
            let width = bounds.width - 2 * Self.inset
            systemNote.preferredMaxLayoutWidth = max(40, width)
            systemNote.frame = NSRect(x: Self.inset, y: Self.height, width: width, height: ceil(systemNote.fittingSize.height))
        }
    }
}

/// A flipped container for the scrolling lists in Settings.
final class SettingsListDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class ShortcutsEditorView: ScribbleDrawnView, AereSettingsPage {
    private let titleLabel = ScribbleLabels.title("Keyboard Shortcuts", size: 22)
    private let hintLabel = ScribbleLabels.body("Click a shortcut, then press the new keys. ⌫ removes it, Esc cancels.",
                                                size: 12)
    let banner = ScribbleBanner(identifier: "aere.shortcutsEditor.message")
    private(set) var swapButton: ScribbleNSButton!
    private(set) var keepButton: ScribbleNSButton!
    private(set) var resetAllButton: ScribbleNSButton!
    let scrollView = NSScrollView()
    private let document = SettingsListDocumentView()
    private var sectionLabels: [(BrowserShortcut.Section, NSTextField)] = []
    private(set) var rows: [ShortcutRowView] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.shortcutsEditor.focusMark")
    /// A combo another shortcut has, waiting for Swap or Keep Current.
    private(set) var pendingConflict: (shortcut: BrowserShortcut, combo: KeyCombo, other: BrowserShortcut)?
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.shortcutsEditor", label: "Keyboard Shortcuts")
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.maximumNumberOfLines = 2
        swapButton = ScribbleNSButton.make("Swap", identifier: "aere.shortcutsEditor.swap", style: .primary, target: self,
                                           action: #selector(swapAction))
        keepButton = ScribbleNSButton.make("Keep Current", identifier: "aere.shortcutsEditor.keep", target: self,
                                           action: #selector(keepAction))
        resetAllButton = ScribbleNSButton.make("Reset All", identifier: "aere.shortcutsEditor.resetAll", target: self,
                                               action: #selector(resetAllAction))
        swapButton.isHidden = true
        keepButton.isHidden = true
        ScribbleLabels.identify(scrollView, "aere.shortcutsEditor.list", label: "Shortcuts")
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = document

        for section in BrowserShortcut.Section.allCases {
            let label = ScribbleLabels.body(section.rawValue.uppercased(), size: 11, swatch: .inkSecondary, weight: .bold)
            sectionLabels.append((section, label))
            document.addSubview(label)
            for shortcut in BrowserShortcut.all where shortcut.section == section {
                let row = ShortcutRowView(shortcut: shortcut, target: self, resetAction: #selector(resetAction(_:)))
                row.recorder.onBegin = { [weak self] in self?.recorderWillBegin(shortcut) }
                row.recorder.onRecord = { [weak self] combo in self?.record(combo, for: shortcut) }
                row.recorder.onClear = { [weak self] in self?.clear(shortcut) }
                row.onOpen = { [weak row] in row.map { $0.recorder.beginRecording(returningTo: $0) } }
                row.onDelete = { [weak self] in self?.clear(shortcut) }
                row.itemMenu = { [weak self, weak row] in self?.menu(for: shortcut, row) ?? ItemMenu() }
                rows.append(row)
                document.addSubview(row)
            }
        }
        keyed.update { rows }
        [titleLabel, hintLabel, resetAllButton!, banner, swapButton!, keepButton!, scrollView].forEach(addSubview)
        observers.append(NotificationCenter.default.addObserver(forName: ShortcutBindings.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        // (2026-12-13) Back from System Settings: the macOS notes follow what was turned on or off there.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }

    override var isFlipped: Bool { true }

    func row(for shortcut: BrowserShortcut) -> ShortcutRowView? { rows.first { $0.shortcut == shortcut } }

    /// Re-reads every binding.
    func refresh() {
        let bindings = AereSettings.shared.shortcuts
        // (2026-12-13) Keys macOS takes first (Mission Control's ⌃1–⌃9 when on), read fresh on every refresh.
        let systemCombos = MacSystemShortcuts.desktopSwitchCombos()
        for row in rows {
            row.recorder.displayText = bindings.display(for: row.shortcut)
            row.resetButton.isHidden = !bindings.isCustomised(row.shortcut)
            row.systemNoteText = MacSystemShortcuts.note(for: bindings.combos(for: row.shortcut), in: systemCombos)
        }
        resetAllButton.isEnabled = bindings.hasCustomisations
        needsLayout = true
    }

    // MARK: Recording

    private func recorderWillBegin(_ shortcut: BrowserShortcut) {
        for row in rows where row.shortcut != shortcut && row.recorder.isRecording { row.recorder.endRecording() }
        show(nil)
    }

    /// A pressed combo for `shortcut`: bound, refused, or held as a conflict to swap.
    func record(_ combo: KeyCombo, for shortcut: BrowserShortcut) {
        let bindings = AereSettings.shared.shortcuts
        // The message pushes the list down: keep the row it is about in sight.
        scrollTarget = shortcut
        switch bindings.problem(for: combo, binding: shortcut) {
        case nil:
            bindings.bind(combo, to: shortcut)
            show(nil)
        case .conflict(let other)?:
            pendingConflict = (shortcut, combo, other)
            let othersKeys = bindings.combos(for: other).filter { $0 != combo } + bindings.combos(for: shortcut)
            let othersShare = othersKeys.isEmpty ? "would have no shortcut"
                : "would take \(othersKeys.map(\.display).joined(separator: " or "))"
            show(ShortcutBindingProblem.conflict(other).message(for: combo) + " \(shortcut.title) would take \(combo.display)"
                 + " and \(other.title) \(othersShare).", offersSwap: true)
        case let problem?:
            show(problem.message(for: combo))
        }
    }

    func clear(_ shortcut: BrowserShortcut) {
        undoable("Removed the shortcut for \(shortcut.title)") { $0.unbind(shortcut) }
    }

    private func reset(_ shortcut: BrowserShortcut) {
        undoable("Reset the shortcut for \(shortcut.title)") { $0.reset(shortcut) }
    }

    /// Does it at once and offers Undo (nothing is said when nothing changed).
    private func undoable(_ message: String, _ body: (ShortcutBindings) -> Void) {
        let bindings = AereSettings.shared.shortcuts
        let change = bindings.recordingChange { body(bindings) }
        show(nil)
        guard let change else { return }
        ItemUndoToast.show(message, in: window, failure: "Those keys were changed since, so they stay as they are") { bindings.undo(change) }
    }

    private func menu(for shortcut: BrowserShortcut, _ row: ShortcutRowView?) -> ItemMenu {
        let bindings = AereSettings.shared.shortcuts
        return ItemMenu(
            own: [.action(.init("Record New Keys…", "aere.menu.shortcut.record") { [weak row] in row.map { $0.recorder.beginRecording(returningTo: $0) } }),
                  .action(.init("Reset", "aere.menu.shortcut.reset", isEnabled: bindings.isCustomised(shortcut)) { [weak self] in self?.reset(shortcut) })],
            delete: [.init("Remove Shortcut", "aere.menu.shortcut.remove", isEnabled: !bindings.combos(for: shortcut).isEmpty) { [weak self] in
                self?.clear(shortcut)
            }])
    }

    private func show(_ message: String?, offersSwap: Bool = false) {
        if !offersSwap { pendingConflict = nil }
        banner.message = message
        swapButton.isHidden = !offersSwap
        keepButton.isHidden = !offersSwap
        needsLayout = true
    }

    @objc private func swapAction() {
        guard let pending = pendingConflict else { return }
        AereSettings.shared.shortcuts.bind(pending.combo, to: pending.shortcut, swapping: true)
        show(nil)
    }

    @objc private func keepAction() { show(nil) }

    @objc private func resetAction(_ sender: ScribbleNSButton) {
        guard let row = rows.first(where: { $0.resetButton === sender }) else { return }
        reset(row.shortcut)
    }

    @objc private func resetAllAction() { undoable("Reset every shortcut") { $0.resetAll() } }

    // MARK: Layout and drawing

    override func layout() {
        super.layout()
        let x: CGFloat = 28
        let width = bounds.width - 2 * x
        let titleSize = titleLabel.fittingSize
        titleLabel.frame = NSRect(x: x, y: 20, width: titleSize.width + 2, height: titleSize.height)
        let resetAllWidth = resetAllButton.intrinsicContentSize.width
        resetAllButton.frame = NSRect(x: bounds.width - x - resetAllWidth, y: titleLabel.frame.midY - 17,
                                      width: resetAllWidth, height: 34)
        var y = titleLabel.frame.maxY + 12
        hintLabel.preferredMaxLayoutWidth = width
        let hintHeight = hintLabel.fittingSize.height
        hintLabel.frame = NSRect(x: x, y: y, width: width, height: hintHeight)
        y += hintHeight + 8
        if !banner.isHidden {
            let height = banner.height(forWidth: width)
            banner.frame = NSRect(x: x, y: y, width: width, height: height)
            y += height + 4
        }
        if !swapButton.isHidden {
            let swapWidth = swapButton.intrinsicContentSize.width
            swapButton.frame = NSRect(x: x + 12, y: y, width: swapWidth, height: 34)
            keepButton.frame = NSRect(x: swapButton.frame.maxX + 10, y: y, width: keepButton.intrinsicContentSize.width,
                                      height: 34)
            y += 34 + 6
        }
        scrollView.frame = NSRect(x: x - 6, y: y + 2, width: width + 12, height: max(60, bounds.height - y - 14))

        let rowWidth = scrollView.contentSize.width - 18
        var rowY: CGFloat = 6
        for (section, label) in sectionLabels {
            let height = label.fittingSize.height
            label.frame = NSRect(x: 6, y: rowY + 8, width: rowWidth, height: height)
            rowY += height + 12
            for row in rows where row.shortcut.section == section {
                let height = row.height(forWidth: rowWidth)
                row.frame = NSRect(x: 6 - ShortcutRowView.inset, y: rowY, width: rowWidth + 2 * ShortcutRowView.inset, height: height)
                rowY += height
            }
            rowY += 6
        }
        document.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width, height: rowY + 8)
        if let target = scrollTarget, let row = row(for: target) {
            scrollTarget = nil
            row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -6))
        }
    }

    /// A row to scroll into view at the next layout (the one a message is about).
    private var scrollTarget: BrowserShortcut?

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: dark, scale: window?.backingScaleFactor ?? 2)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: titleLabel.fittingSize.width,
                                          seed: AereTheme.seed(for: "shortcutsEditor.title"), dark: dark)
        // A faint ink rule above the list.
        let y = scrollView.frame.minY - 1
        ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
            from: CGPoint(x: scrollView.frame.minX + 6, y: y), to: CGPoint(x: scrollView.frame.maxX - 6, y: y),
            seed: AereTheme.seed(for: "shortcutsEditor.rule"), wobble: 0.5)).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}
