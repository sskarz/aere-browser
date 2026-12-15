//
//  UndoToastView.swift
//  Aere Browser
//
//  The "<what happened>   [Undo]" notice at the bottom of the page card, shared by Tidy Tabs (`TidyUndoNoticeView`) and
//  Tidy Tab Titles (`TidyTitlesUndoNoticeView`) and Delete Folder (`FolderDeletedNoticeView`): they differ only in their
//  ids, label and card seed.
//

import AppKit

class UndoToastView: NSView {
    private let label = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private var button: ScribbleNSButton!
    private var hideWork: DispatchWorkItem?
    private let seedName: String
    var onUndo: (() -> Void)?
    private(set) var message = ""
    /// (Agent experience PR B) An optional second button before Undo ("Show in Finder" after Delete project).
    private(set) var linkButton: ScribbleNSButton?
    private var onLink: (() -> Void)?

    init(identifier: String, label accessibilityLabel: String, undoIdentifier: String, seedName: String) {
        self.seedName = seedName
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: accessibilityLabel)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        button = ScribbleNSButton.make("Undo", identifier: undoIdentifier, style: .secondary, target: self,
                                       action: #selector(undoPressed))
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}

    /// Adds "Show in Finder"-like button before Undo (before `present`).
    func addLink(_ title: String, identifier: String, action: @escaping () -> Void) {
        let link = ScribbleNSButton.make(title, identifier: identifier, style: .secondary, target: self, action: #selector(linkPressed))
        addSubview(link)
        linkButton = link
        onLink = action
    }

    @objc private func linkPressed() { onLink?() }

    /// The Undo button's title ("Undo · 8").
    var undoTitle: String {
        get { button.title }
        set { hasOwnUndoTitle = true; if button.title != newValue { button.title = newValue; button.invalidateIntrinsicContentSize(); needsLayout = true } }
    }

    /// Toasts that never set `undoTitle` keep the fixed size they always had (PerfAndDeadCodeE2ETests+Features).
    private var hasOwnUndoTitle = false
    private var undoWidth: CGFloat { hasOwnUndoTitle ? max(64, ceil(button.intrinsicContentSize.width)) + 8 : 64 }
    private var linkWidth: CGFloat { linkButton.map { ceil($0.intrinsicContentSize.width) + 8 } ?? 0 }

    func present(_ message: String, seconds: TimeInterval, in host: NSView, anchor: NSRect) {
        self.message = message
        label.stringValue = message
        setAccessibilityValue(message)
        let off = AereTheme.compactShadowOffset
        let buttonWidth: CGFloat = undoWidth + linkWidth
        let width = min(max(260, anchor.width - 40), ceil(label.fittingSize.width) + buttonWidth + 56 + off)
        let height: CGFloat = 46 + off
        frame = NSRect(x: (anchor.midX - width / 2).rounded(), y: (anchor.maxY - height - 16).rounded(), width: width, height: height)
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        host.addSubview(self)
        needsLayout = true
        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    @objc private func undoPressed() {
        hideWork?.cancel()
        onUndo?()
    }

    /// A notice that is replaced or removed has no timer left behind (QA finding, feature doc). Test hook: the fade is still scheduled.
    var isFadeScheduled: Bool { hideWork.map { !$0.isCancelled } ?? false }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { hideWork?.cancel() }
    }

    private func fadeOut() {
        let instant = AereTheme.reduceMotion || AereLaunchOptions.current.isXCTestHost
        guard !instant else {
            removeFromSuperview()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = AereMotion.Timing.toastFade
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        })
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let buttonWidth: CGFloat = undoWidth - (hasOwnUndoTitle ? 8 : 0)
        let buttonHeight: CGFloat = 28
        button.frame = NSRect(x: bounds.width - off - buttonWidth - 12, y: (bounds.height - off - buttonHeight) / 2,
                              width: buttonWidth, height: buttonHeight)
        var labelEnd = button.frame.minX
        if let linkButton {
            let w = linkWidth - 8
            linkButton.frame = NSRect(x: button.frame.minX - 8 - w, y: button.frame.minY, width: w, height: buttonHeight)
            labelEnd = linkButton.frame.minX
        }
        let labelHeight = label.fittingSize.height
        label.frame = NSRect(x: 16, y: (bounds.height - off - labelHeight) / 2,
                             width: max(0, labelEnd - 24), height: labelHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: seedName), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: off)
    }
}

extension BrowserWindowController {
    /// An AI-unavailable notice (`aere.aiNotice`) centred near the bottom of `anchor`, or a page notice when the failure has none.
    func presentAINotice(for failure: AIFailure, fallback: String, anchor: NSRect) {
        guard let notice = AINoticeView(failure: failure) else {
            rootView.pageNotice.show(fallback, kind: .problem)
            return
        }
        let width = min(340, max(220, anchor.width - 40))
        let height = notice.height(forWidth: width)
        notice.frame = NSRect(x: anchor.midX - width / 2, y: anchor.maxY - height - 16, width: width, height: height)
        notice.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        rootView.addSubview(notice)
    }
}

/// "Deleted “Trips” and 3 tabs" with an Undo button, at the bottom of the page card, after Delete Folder.
final class FolderDeletedNoticeView: UndoToastView {
    convenience init() {
        self.init(identifier: "aere.folderDeletedNotice", label: "Folder deleted", undoIdentifier: "aere.folderDeletedUndo",
                  seedName: "folderDeletedNotice")
    }

    /// Plain words for what went: "Deleted “Trips”", "Deleted “Trips” and 1 tab", "Deleted “Work” and 5 items".
    static func message(for deleted: DeletedFolder) -> String {
        let name = deleted.title.isEmpty ? "Folder" : deleted.title
        let count = deleted.contentCount
        guard count > 0 else { return "Deleted “\(name)”" }
        let noun = deleted.holdsOnlyTabs ? (count == 1 ? "tab" : "tabs") : (count == 1 ? "item" : "items")
        return "Deleted “\(name)” and \(count) \(noun)"
    }
}
