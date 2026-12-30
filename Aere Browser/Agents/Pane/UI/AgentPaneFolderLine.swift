//
//  AgentPaneFolderLine.swift
//  Aere Browser
//
//  (2026-12-25, docs/features/agent-chats-and-folders.md) Where a chat works, in plain words under the message box: "Add folder"
//  in a new chat, the folder's name once one is picked, and for a git project how the agent works there. Aere never picks a
//  folder by itself. After the first message the folder stays the chat's (agents keep a session by its folder); the line then
//  opens it in Finder or starts a new chat in another one. A chat without a folder has no line.
//

import AppKit

final class AgentPaneFolderLine: FlippedView {
    struct Content: Equatable {
        /// The folder's name (nil: none picked, "Add folder").
        var folder: String?
        /// The whole line, for the tooltip and VoiceOver ("aere-site · own copy · aere/claude-3f2a").
        var detail = ""
        /// "Own copy" or "Your files"; nil: nothing to choose there.
        var mode: String?
        /// Looking at the folder just picked.
        var isChecking = false
    }

    private static let usualHeight: CGFloat = 22
    /// How big the chat round it is drawn.
    var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            [folderButton, modeButton].forEach { $0.scale = scale }
            needsLayout = true
        }
    }
    var height: CGFloat { (Self.usualHeight * scale).rounded() }
    static let addWords = "Add folder"
    let folderButton = AgentPaneLinkButton(frame: .zero)
    let modeButton = AgentPaneLinkButton(frame: .zero)

    /// nil: the line isn't there.
    var content: Content? {
        didSet {
            guard content != oldValue else { return }
            refresh(from: oldValue)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for button in [folderButton, modeButton] {
            button.opensMenu = true
            button.textSize = 12.5
            addSubview(button)
        }
        folderButton.glyph = .folder
        ScribbleLabels.identify(folderButton, "aere.agentPane.workplace", label: "Folder")
        ScribbleLabels.identify(modeButton, "aere.agentPane.workplace.mode", label: "How the agent works there")
        modeButton.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func refresh(from old: Content?) {
        guard let content else { return }
        // (A change of the line itself, seen: the words cross over.)
        let run = old != nil && bounds.width > 0 ? InkSettle(in: self) : nil
        let before = run.flatMap { _ in InkPicture(of: self)?.ghost(bounds, frame: frame) }
        folderButton.title = content.folder ?? Self.addWords
        folderButton.isInked = content.folder != nil
        folderButton.setAccessibilityValue(content.detail)
        folderButton.toolTip = content.detail.isEmpty || content.detail == content.folder ? nil : content.detail
        folderButton.isDimmed = content.isChecking
        modeButton.title = content.mode ?? ""
        modeButton.isHidden = content.mode == nil
        needsLayout = true
        superview?.needsLayout = true
        guard let run, let superview, let before else { return }
        superview.addSubview(before, positioned: .above, relativeTo: self)
        run.leave(before)
        run.fadeIn(self)
        run.start()
    }

    override func layout() {
        super.layout()
        let modeWidth = modeButton.isHidden ? 0 : modeButton.textWidth + 4
        let gap: CGFloat = modeWidth > 0 ? 16 : 0
        let folder = min(folderButton.textWidth + 4, max(60, bounds.width - gap - modeWidth))
        folderButton.frame = NSRect(x: 0, y: 0, width: folder, height: bounds.height)
        modeButton.frame = NSRect(x: folder + gap, y: 0, width: min(modeWidth, max(0, bounds.width - folder - gap)), height: bounds.height)
    }
}
