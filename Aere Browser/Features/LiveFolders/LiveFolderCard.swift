//
//  LiveFolderCard.swift
//  Aere Browser
//
//  (M14 Live Folders) The in-window card that makes a Live Folder from a feed address (`aere.liveFolderCard`).
//  (2026-12-10) An address that is a GitHub repository (`owner/repo`, `github.com/owner/repo`) turns it into a GitHub
//  pull requests folder: a state chooser (`aere.liveFolderGitHubState`) and an optional token field
//  (`aere.liveFolderGitHubToken`, hidden characters) appear.
//  (Managing things) Edit Feed… is the same card with the folder's address in it. When a token is saved for the profile it says
//  so, never which, with Remove Token… (`aere.liveFolderRemoveToken`).
//

import AppKit

final class LiveFolderCard: OverlayCardView, ErrorLabelCard {
    let urlBox: ScribbleFieldBox
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private(set) var createButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    /// The address typed; return true when it became a folder (the card closes), false to keep it open.
    var onCreate: ((String) -> Bool)?
    /// (GitHub) The repository and the token typed (nil = none); true when it became a folder.
    var onCreateGitHub: ((GitHubSource, String?) -> Bool)?
    let stateButton = ScribbleMenuButton(identifier: "aere.liveFolderGitHubState", title: GitHubSource.State.open.label + " ▾")
    let tokenBox = GitHubTokenBox()
    let tokenHint = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private(set) var removeTokenButton: ScribbleNSButton!
    /// Remove Token… was confirmed.
    var onRemoveToken: (() -> Void)?
    private(set) var githubState: GitHubSource.State = .open
    var isGitHubMode: Bool { GitHubSource(typed: urlBox.field.stringValue) != nil }

    /// `editing`: the address and the GitHub list of a folder that exists already; `initialAddress` is for a new one.
    init(initialAddress: String = "", editing source: URL? = nil) {
        urlBox = ScribbleFieldBox(identifier: "aere.liveFolderURLField", placeholder: "Feed or GitHub repository")
        super.init(identifier: "aere.liveFolderCard", title: source == nil ? "New Feed Folder" : "Edit Feed Folder")
        let github = source.flatMap(GitHubSource.init(stored:))
        urlBox.field.stringValue = github.map { "github.com/\($0.owner)/\($0.repo)" } ?? source?.absoluteString ?? initialAddress
        urlBox.field.delegate = self
        errorLabel.isHidden = true
        removeTokenButton = .make("Remove Token…", identifier: "aere.liveFolderRemoveToken", target: self, action: #selector(removeTokenClicked))
        createButton = .make(source == nil ? "Create" : "Save", identifier: "aere.liveFolderCreateButton", style: .primary, target: self,
                             action: #selector(createClicked))
        cancelButton = .make("Cancel", identifier: "aere.liveFolderCancelButton", target: self, action: #selector(cancelClicked))
        onSubmit = { [weak self] in self?.createClicked() }
        tokenHint.maximumNumberOfLines = 4
        tokenHint.lineBreakMode = .byWordWrapping
        stateButton.menuProvider = { [weak self] in self?.stateMenu() ?? NSMenu() }
        [urlBox, stateButton, tokenBox, tokenHint, removeTokenButton, errorLabel, cancelButton, createButton].forEach(addSubview)
        if let github { choose(github.state) }
        updateMode()
        focus(urlBox.field)
    }

    private func stateMenu() -> NSMenu {
        let menu = NSMenu()
        for state in GitHubSource.State.allCases {
            menu.addAction(state.label, "aere.liveFolderGitHubState.\(state.rawValue)") { [weak self] in self?.choose(state) }
            if state == githubState { menu.items.last?.state = .on }
        }
        return menu
    }

    func choose(_ state: GitHubSource.State) {
        githubState = state
        stateButton.title = state.label + " ▾"
    }

    func controlTextDidChange(_ notification: Notification) {
        updateMode()
    }

    /// Shows the GitHub rows only while the address reads as a repository.
    private func updateMode() {
        let github = isGitHubMode
        stateButton.isHidden = !github
        tokenBox.isHidden = !github
        tokenHint.isHidden = !github
        removeTokenButton.isHidden = !github || !hasSavedToken
        tokenHint.stringValue = hasSavedToken
            ? "Saved in your Keychain. Paste another to replace it."
            : "For private repositories and reviews: a fine-grained token that can read pull requests. Kept in your Keychain."
        if github { errorLabel.isHidden = true }
        needsLayout = true
        superview?.needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func cancelClicked() { onCancel?() }

    @objc private func createClicked() {
        let address = urlBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            showError("Type the feed's address first.")
            return
        }
        if let source = GitHubSource(typed: address, state: githubState) {
            let typedToken = tokenBox.field.stringValue
            let token = GitHubTokens.cleaned(typedToken)
            if !typedToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, token == nil {
                showError("That doesn't look like a GitHub token.")
                return
            }
            if source.state.needsToken, token == nil, !hasSavedToken {
                showError("\(source.state.label) needs a token: paste one above.")
                return
            }
            _ = onCreateGitHub?(source, token)
            return
        }
        guard LiveFeedText.link(address, relativeTo: nil) != nil else {
            showError("That isn't a web address (http or https).")
            return
        }
        if onCreate?(address) == false { return }
    }

    /// A token is already saved for the profile the folder will belong to (set by the window).
    var hasSavedToken = false { didSet { updateMode() } }

    @objc private func removeTokenClicked() {
        ItemDeleteConfirm.ask("Remove the GitHub token? The Feed Folders of this profile can’t show private repositories, or what waits for "
                              + "your review, until you paste one again.", identifier: "aere.liveFolderRemoveTokenConfirm",
                              deleteTitle: "Remove", at: removeTokenButton) { [weak self] in
            self?.onRemoveToken?()
            self?.hasSavedToken = false
        }
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let github = isGitHubMode ? 30 + 8 + 38 + 8 + (hasSavedToken ? 16 + 8 + 30 : 44) : 0
        let h = 16 + titleLabel.fittingSize.height + 14 + 38 + 8 + CGFloat(github) + (errorLabel.isHidden ? 0 : 22) + 8 + 30
            + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(380, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        urlBox.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: 38)
        var y = urlBox.frame.maxY + 8
        if isGitHubMode {
            let size = stateButton.intrinsicContentSize
            stateButton.frame = NSRect(x: r.minX, y: y + 4, width: min(r.width, size.width), height: 30)
            tokenBox.frame = NSRect(x: r.minX, y: stateButton.frame.maxY + 8, width: r.width, height: 38)
            tokenHint.frame = NSRect(x: r.minX, y: tokenBox.frame.maxY + 8, width: r.width, height: hasSavedToken ? 16 : 44)
            y = tokenHint.frame.maxY
            if hasSavedToken {
                let remove = removeTokenButton.intrinsicContentSize
                removeTokenButton.frame = NSRect(x: r.minX, y: y + 8, width: remove.width, height: 30)
                y = removeTokenButton.frame.maxY
            }
        }
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
            y = errorLabel.frame.maxY + 4
        }
        let size = createButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        createButton.frame = NSRect(x: r.maxX - size.width, y: y + 8, width: size.width, height: size.height)
        cancelButton.frame = NSRect(x: createButton.frame.minX - 8 - cancel.width, y: y + 8, width: cancel.width, height: cancel.height)
    }
}


/// A boxed field whose characters are hidden (a token). Same look as `ScribbleFieldBox`.
final class GitHubTokenBox: ScribbleDrawnView {
    let field = NSSecureTextField(string: "")

    init() {
        super.init(frame: .zero)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 14), multiline: false, placeholder: "ghp_… or github_pat_…")
        ScribbleLabels.identify(field, "aere.liveFolderGitHubToken", label: "GitHub token (optional)")
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let height = field.fittingSize.height
        field.frame = NSRect(x: 10, y: (bounds.height - height) / 2, width: bounds.width - 20, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1), seed: AereTheme.seed(for: "aere.liveFolderGitHubToken"),
                                     dark: dark, radius: 8, offset: 0, face: .paper, lineWidth: AereTheme.hairline, wobble: 0.4)
    }
}
