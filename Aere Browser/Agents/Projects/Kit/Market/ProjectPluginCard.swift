//
//  ProjectPluginCard.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) One plugin, before it is added and after: what its maker says, and what Aere found in its
//  files (they are fetched when the card opens; nothing in them has run): what it brings, what each agent has of it, where its
//  tools are, whether something runs by itself, and the keys it needs. "Add to Project" puts it in this project only.
//

import AppKit
import Foundation

final class ProjectPluginCard: OverlayCardView {
    enum State: Equatable {
        case loading
        /// It can't be fetched, or has nothing agents can use.
        case failed(String)
        case ready
        case saving
    }

    /// What the button at the right does.
    enum Purpose: Equatable {
        case add
        case update
        /// It is in the project as it is: only its keys can be changed.
        case added
    }

    private(set) var state = State.loading
    private(set) var purpose: Purpose
    private(set) var contents: ProjectPluginContents?
    private let listing: ProjectPluginListing
    private let savedKeys: Set<String>
    private let picture: ProjectItemPictureView
    private let byLabel: NSTextField
    private let listScroll = NSScrollView()
    private let document = FlippedView()
    private var lines: [(heading: NSTextField?, text: NSTextField)] = []
    private(set) var keyBoxes: [(name: String, label: NSTextField, box: ScribbleFieldBox, use: NSTextField)] = []
    private let keyHint = ScribbleLabels.body("Kept in your Keychain, for this project only.", size: 11.5)
    let statusLabel = ScribbleLabels.body("", size: 12.5)
    let pageButton: ProjectTextLinkButton
    /// What it runs, while it is shown.
    private(set) weak var scriptLabel: NSTextField?
    let scriptsButton = ProjectTextLinkButton(title: "See what it runs", identifier: "aere.pluginCard.scripts", size: 11.5)
    private(set) var saveButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var retryButton: ScribbleNSButton!
    private var showsScripts = false
    /// Its new version couldn't be fetched.
    private var isUpdateMissing = false
    private var task: Task<Void, Never>?

    /// Fetches it, and answers with what is in it. Throws, in a sentence.
    var fetch: (() async throws -> ProjectPluginContents)?
    /// Adds or updates it, or saves its keys, and puts the card away. Why it couldn't, or nil.
    var save: (([String: String]) async -> String?)?
    var onOpenPage: ((URL) -> Void)?
    /// The card is gone: what was fetched for it goes.
    var onGone: (() -> Void)?

    /// `known`: what is in it, when the project has it already (nothing is fetched unless there is an update).
    init(listing: ProjectPluginListing, purpose: Purpose, known: ProjectPluginContents? = nil, savedKeys: Set<String> = [], backTitle: String) {
        self.listing = listing
        self.purpose = purpose
        self.savedKeys = savedKeys
        picture = ProjectItemPictureView(.plugin(name: listing.name, logo: listing.logo))
        let maker = listing.maker.map { "By \($0) · " } ?? ""
        byLabel = ScribbleLabels.body("\(maker)\(listing.from)", size: 12.5)
        let page = listing.homepage ?? listing.offers.first?.source.page
        pageButton = ProjectTextLinkButton(title: "Open its page", identifier: "aere.pluginCard.page", size: 11.5)
        super.init(identifier: "aere.pluginCard", title: listing.name)
        keepsTabInside = true
        ScribbleLabels.identify(statusLabel, "aere.pluginCard.status")
        for label in [statusLabel, keyHint] { wrap(label, lines: 4) }
        byLabel.lineBreakMode = .byTruncatingTail
        byLabel.toolTip = byLabel.stringValue
        pageButton.isHidden = page == nil
        pageButton.onPress = { [weak self] in page.map { self?.onOpenPage?($0) } }
        scriptsButton.onPress = { [weak self] in
            guard let self else { return }
            self.showsScripts.toggle()
            self.scriptsButton.title = self.showsScripts ? "Hide what it runs" : "See what it runs"
            self.showContents()
        }
        saveButton = .make("Add to Project", identifier: "aere.pluginCard.save", style: .primary, target: self, action: #selector(saveClicked))
        cancelButton = .make(backTitle, identifier: "aere.pluginCard.cancel", target: self, action: #selector(cancelClicked))
        retryButton = .make("Try Again", identifier: "aere.pluginCard.retry", target: self, action: #selector(retryClicked))
        onSubmit = { [weak self] in self?.saveClicked() }
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.scrollerStyle = .overlay
        listScroll.documentView = document
        titleLabel.lineBreakMode = .byTruncatingTail
        let parts: [NSView] = [picture, byLabel, pageButton, listScroll, statusLabel, saveButton, cancelButton, retryButton]
        parts.forEach(addSubview)
        contents = known
        showContents()
        show(known == nil || purpose == .update ? .loading : .ready)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func wrap(_ label: NSTextField, lines: Int) {
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = lines
        label.cell?.wraps = true
    }

    /// Fetches it, once it is on screen.
    func load() {
        guard state == .loading, let fetch else { return }
        task = Task { @MainActor [weak self] in
            do {
                let contents = try await fetch()
                guard let self, !Task.isCancelled else { return }
                self.contents = contents
                self.showContents()
                self.show(.ready)
                if let first = self.keyBoxes.first(where: { !self.savedKeys.contains($0.name) }) { self.focus(first.box.field) }
            } catch {
                guard let self, !Task.isCancelled else { return }
                // The project's own version is still there, and its keys can be changed.
                guard self.purpose == .update, self.contents != nil else { return self.show(.failed(error.localizedDescription)) }
                self.purpose = .added
                self.isUpdateMissing = true
                self.show(.ready, problem: "The new version: \(error.localizedDescription)")
            }
        }
    }

    /// Return in what it runs, which can be selected, adds nothing.
    override func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), (control as? NSTextField)?.isEditable == false { return true }
        return super.control(control, textView: textView, doCommandBy: commandSelector)
    }

    // MARK: What is in it

    private func showContents() {
        // What has the keyboard is made anew here, or taken out and put back: it keeps it, or Tab would start from the window.
        let writesIn = keyBoxes.first { $0.box.field.currentEditor() != nil }?.name, isOnScripts = window?.firstResponder === scriptsButton
        defer {
            if let field = keyBoxes.first(where: { $0.name == writesIn })?.box.field {
                window?.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
            } else if isOnScripts, scriptsButton.superview != nil {
                window?.makeFirstResponder(scriptsButton)
            }
        }
        let typed = Dictionary(keyBoxes.map { ($0.name, $0.box.field.stringValue) }, uniquingKeysWith: { first, _ in first })
        document.subviews.forEach { $0.removeFromSuperview() }
        lines = []
        keyBoxes = []
        func add(_ heading: String?, _ text: String, id: String, swatch: AereTheme.Swatch = .ink, most: Int = 6) {
            guard !text.isEmpty else { return }
            let label = ScribbleLabels.body(text, size: 13, swatch: swatch), title = heading.map { ScribbleLabels.body($0, size: 13, swatch: .ink, weight: .semibold) }
            wrap(label, lines: most)
            label.isSelectable = id == "script"
            // (So that Tab in it stays in the card.)
            if label.isSelectable {
                label.delegate = self
                scriptLabel = label
            }
            ScribbleLabels.identify(label, "aere.pluginCard.\(id)", label: heading.map { "\($0): \(text)" } ?? text)
            title?.setAccessibilityElement(false)
            [title, label].compactMap { $0 }.forEach(document.addSubview)
            lines.append((title, label))
        }
        add(nil, listing.summary, id: "summary", most: 12)
        if let contents {
            add("Brings", ProjectPluginWords.brings(contents), id: "brings")
            for (index, agent) in ProjectPluginWords.agents(contents).enumerated() { add(agent.name, agent.has, id: "agent.\(index)", swatch: .inkSecondary) }
            add("Its tools", ProjectPluginWords.places(contents), id: "places")
            for (index, server) in contents.unusable.sorted(by: { $0.key < $1.key }).enumerated() {
                add("Left out", "\(server.key): \(server.value)", id: "unusable.\(index)", swatch: .inkSecondary)
            }
            if let scripts = ProjectPluginWords.scripts(contents) {
                add("Runs things by itself", scripts, id: "runs", swatch: .warningText)
                document.addSubview(scriptsButton)
                if showsScripts { add(nil, ProjectPluginWords.runs(contents), id: "script", swatch: .inkSecondary, most: 0) }
            }
            for (index, name) in contents.keyNames.enumerated() {
                let isSaved = savedKeys.contains(name), isAddress = ProjectPluginWords.isAddress(name, in: contents), title = ProjectPluginWords.ask(name, in: contents)
                let box = ScribbleFieldBox(identifier: "aere.pluginCard.key.\(index)",
                                           placeholder: isSaved ? "Saved. Paste a new one to change it" : isAddress ? "Paste the address" : contents.asks?[name] == nil ? "Paste the key" : "Paste it here",
                                           isSecret: !isAddress)
                box.field.stringValue = typed[name] ?? ""
                box.field.delegate = self
                box.field.setAccessibilityLabel(title)
                let label = ScribbleLabels.body(title, size: 12.5, swatch: .ink, weight: .medium), use = ScribbleLabels.body(ProjectPluginWords.help(name, in: contents), size: 11.5)
                wrap(use, lines: 6)
                [label, box, use].forEach(document.addSubview)
                keyBoxes.append((name, label, box, use))
            }
            if !keyBoxes.isEmpty { document.addSubview(keyHint) }
        }
        superview?.needsLayout = true
        needsLayout = true
    }

    private func ask(_ name: String) -> String { contents.map { ProjectPluginWords.ask(name, in: $0) } ?? name }

    private var typedKeys: [String: String] {
        Dictionary(keyBoxes.map { ($0.name, $0.box.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) }, uniquingKeysWith: { first, _ in first })
            .filter { !$0.value.isEmpty }
    }

    func show(_ state: State, problem: String? = nil) {
        self.state = state
        let words: String = switch state {
        case .loading: purpose == .update ? "Fetching the new version…" : "Fetching it to see what is inside…"
        case .failed(let why): why
        case .saving: "Saving…"
        case .ready: problem ?? ""
        }
        let isBad = if case .failed = state { true } else { problem != nil }
        statusLabel.stringValue = words
        statusLabel.textColor = (isBad ? AereTheme.Swatch.warningText : .inkSecondary).nsColor
        statusLabel.setAccessibilityLabel(words)
        let title = switch purpose {
        case .add: "Add to Project"
        case .update: "Update"
        case .added: "Save"
        }
        saveButton.title = title
        saveButton.setAccessibilityLabel(title)
        saveButton.isHidden = purpose == .added && keyBoxes.isEmpty
        saveButton.isEnabled = state == .ready
        keyBoxes.forEach { $0.box.field.isEditable = state != .saving }
        retryButton.isHidden = if case .failed = state { false } else { !isUpdateMissing || state != .ready }
        superview?.needsLayout = true
        needsLayout = true
    }

    func controlTextDidChange(_ obj: Notification) {
        if state == .ready, !statusLabel.stringValue.isEmpty { show(.ready) }
    }

    @objc private func cancelClicked() { onCancel?() }

    @objc private func retryClicked() {
        if isUpdateMissing {
            isUpdateMissing = false
            purpose = .update
        }
        show(.loading)
        load()
    }

    @objc func saveClicked() {
        guard state == .ready, !saveButton.isHidden, let save else { return }
        let keys = typedKeys
        let draft = keyBoxes.map { ProjectToolDraft.Key(name: $0.name, value: keys[$0.name]) }
        if let missing = draft.first(where: { key in
            key.value == nil && !savedKeys.contains(key.name) && contents.map { ProjectPluginWords.isOptional(key.name, in: $0) } != true
        }) {
            return show(.ready, problem: contents?.asks?[missing.name] == nil ? "Paste the key for \(missing.name)." : "\(ask(missing.name)) is still empty.")
        }
        if let bad = keys.first(where: { $0.value.count > 8000 || $0.value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } }) {
            return show(.ready, problem: "\(contents?.asks?[bad.key] == nil ? "The key for \(bad.key)" : ask(bad.key)) has a line break or another hidden character in it. Paste it again.")
        }
        if let contents, let bad = keys.keys.sorted().first(where: { !contents.isAddress(filledWith: keys, for: $0) }) {
            return show(.ready, problem: "\(ask(bad)) isn’t an address Aere can use. Look at how its maker writes it.")
        }
        if purpose == .added, keys.isEmpty { return cancelClicked() }
        show(.saving)
        task = Task { @MainActor [weak self] in
            if let why = await save(keys) { self?.show(.ready, problem: why) }
        }
    }

    /// Typed keys don't stay in the fields. What is being saved is saved.
    override func overlayDidDismiss() {
        if state != .saving { task?.cancel() }
        keyBoxes.forEach { $0.box.field.stringValue = "" }
        onGone?()
        onGone = nil
    }

    // MARK: Layout

    private static let column: CGFloat = 128

    private func height(of label: NSTextField, width: CGFloat) -> CGFloat {
        label.stringValue.isEmpty ? 0 : ceil(label.sizeThatFits(NSSize(width: width, height: 100_000)).height)
    }

    /// Lays out what is in the scrolling part (or only measures it).
    @discardableResult
    private func layoutDocument(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        func put(_ view: NSView, _ x: CGFloat, _ width: CGFloat, _ height: CGFloat) { if apply { view.frame = NSRect(x: x, y: y, width: width, height: height) } }
        for line in lines {
            let x = line.heading == nil ? 0 : Self.column
            let isScripts = line.text.accessibilityIdentifier() == "aere.pluginCard.runs"
            if isScripts, let heading = line.heading {
                put(heading, 0, width, 17)
                y += 19
                let height = height(of: line.text, width: width)
                put(line.text, 0, width, height)
                y += height + 2
                put(scriptsButton, -4, scriptsButton.preferredWidth, 20)
                y += 30
                continue
            }
            let height = max(17, height(of: line.text, width: width - x))
            if let heading = line.heading { put(heading, 0, Self.column - 8, 17) }
            put(line.text, x, width - x, height)
            y += height + (line.heading == nil ? 14 : 7)
        }
        if !keyBoxes.isEmpty { y += 8 }
        for key in keyBoxes {
            put(key.label, 0, width, 17)
            y += 20
            put(key.box, 0, width - 4, 38)
            y += 41
            let height = max(15, height(of: key.use, width: width))
            put(key.use, 0, width, height)
            y += height + 9
        }
        if !keyBoxes.isEmpty {
            let height = height(of: keyHint, width: width)
            put(keyHint, 0, width, height)
            y += height + 4
        }
        return y
    }

    private var fixedHeight: CGFloat { 16 + titleLabel.fittingSize.height + 10 + 20 + 14 + 12 + 40 + Self.padding + AereTheme.shadowOffset + 2 }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(540, maxWidth), inner = width - AereTheme.shadowOffset - 2 - 2 * Self.padding
        let status = height(of: statusLabel, width: inner)
        return NSSize(width: width, height: fixedHeight + layoutDocument(width: inner, apply: false) + (status == 0 ? 0 : status + 10))
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY - 4
        let page = pageButton.isHidden ? 0 : pageButton.preferredWidth
        // Its picture stands before its name and its maker.
        let side: CGFloat = 46, beside = side + 13
        picture.place(NSRect(x: r.minX, y: (titleLabel.frame.minY + y + 18 - side) / 2 + 1, width: side, height: side))
        titleLabel.frame.origin.x += beside
        titleLabel.frame.size.width -= beside
        byLabel.frame = NSRect(x: r.minX + beside, y: y, width: max(0, r.width - beside - page - 6), height: 18)
        pageButton.frame = NSRect(x: r.maxX - page, y: y - 2, width: page, height: 22)
        y += 32
        let foot = r.maxY - 38, status = height(of: statusLabel, width: r.width)
        let bottom = foot - (status == 0 ? 0 : status + 10) - 8
        listScroll.frame = NSRect(x: r.minX, y: y, width: r.width, height: max(20, bottom - y))
        let height = layoutDocument(width: r.width, apply: true)
        document.frame = NSRect(x: 0, y: 0, width: r.width, height: max(height, listScroll.contentSize.height))
        statusLabel.frame = NSRect(x: r.minX, y: foot - status - 10, width: r.width, height: status)
        var x = r.maxX
        for button in [saveButton, retryButton, cancelButton] as [ScribbleNSButton] where !button.isHidden {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: x - size.width, y: foot, width: size.width, height: size.height)
            x -= size.width + 8
        }
    }
}
