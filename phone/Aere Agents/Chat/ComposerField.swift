//
//  ComposerField.swift
//  Aere Agents
//
//  (iPhone, 2026-12-31) The box a message is written in. A `UITextView` with its own `paste(_:)`: pictures attach as files, text pastes as before.
//

import AerePhoneKit
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension AppModel {
    func paste(_ picked: [PickedFile], in box: MessageBox, on link: PhoneLink?) {
        guard link?.takesFiles == true else { return }
        add(picked, to: box)
    }
}

struct ComposerField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let accessibilityLabel: String
    let lineLimit: ClosedRange<Int>
    let isFocused: Bool
    let showsCommands: Bool
    let staysWriting: () -> Bool
    let onFocus: (Bool) -> Void
    let onKey: (BoxKey) -> Bool
    let fileRoom: () -> Int
    let onPasteImages: ([PickedFile]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ComposerTextView {
        let view = ComposerTextView(frame: .zero)
        view.setUpField()
        view.delegate = context.coordinator
        configure(view, context: context)
        return view
    }

    func updateUIView(_ view: ComposerTextView, context: Context) {
        context.coordinator.parent = self
        configure(view, context: context)
    }

    static func dismantleUIView(_ view: ComposerTextView, coordinator: Coordinator) {
        view.tearDown()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let font = Self.font(for: context.environment.dynamicTypeSize)
        let line = ceil(font.lineHeight)
        let least = line * CGFloat(lineLimit.lowerBound), most = line * CGFloat(lineLimit.upperBound)
        return CGSize(width: width, height: min(max(uiView.fittingHeight(width: width, font: font), least), most))
    }

    private func configure(_ view: ComposerTextView, context: Context) {
        let font = Self.font(for: context.environment.dynamicTypeSize)
        if view.font != font {
            view.font = font
            view.placeholderLabel.font = font
            view.typingAttributes = [.font: font, .foregroundColor: UIColor(Color.ink)]
        }
        view.textColor = UIColor(Color.ink)
        view.tintColor = UIColor(Color.signal)
        view.placeholderLabel.textColor = UIColor(Color.inkSoft)
        view.placeholderLabel.text = placeholder
        view.placeholderLabel.numberOfLines = lineLimit.upperBound
        view.accessibilityLabel = accessibilityLabel
        view.showsCommands = showsCommands
        view.staysWriting = staysWriting
        view.onFocus = onFocus
        view.onKey = onKey
        view.fileRoom = fileRoom
        view.onPasteImages = onPasteImages
        view.wantsFocus = isFocused
        if view.text != text, view.markedTextRange == nil {
            view.text = text
            view.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            if text.isEmpty { view.contentOffset = .zero }
        }
        view.refreshPlaceholder()
    }

    static func font(for size: DynamicTypeSize) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: Self.category(size))
        let base = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        let descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    private static func category(_ size: DynamicTypeSize) -> UIContentSizeCategory {
        switch size {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerField

        init(_ parent: ComposerField) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            let words = textView.text ?? ""
            (textView as? ComposerTextView)?.refreshPlaceholder()
            if parent.text != words { parent.text = words }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            (textView as? ComposerTextView)?.reportFocus(true)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            (textView as? ComposerTextView)?.reportFocus(false)
        }
    }
}

final class ComposerTextView: UITextView {
    let placeholderLabel = UILabel()
    var onPasteImages: (([PickedFile]) -> Void)?
    var onFocus: ((Bool) -> Void)?
    var onKey: ((BoxKey) -> Bool)?
    var fileRoom: (() -> Int)?
    var staysWriting: (() -> Bool)?
    var wantsFocus = false {
        didSet { if wantsFocus != oldValue { scheduleFocusUpdate() } }
    }
    var showsCommands = false {
        didSet { if showsCommands != oldValue, isFirstResponder { scheduleReloadInputViews() } }
    }
    private var pasteTask: Task<Void, Never>?
    private var focusTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?

    func setUpField() {
        backgroundColor = .clear
        isEditable = true
        isSelectable = true
        isScrollEnabled = true
        alwaysBounceVertical = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInset = .zero
        contentInsetAdjustmentBehavior = .never
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        allowsEditingTextAttributes = false
        autocorrectionType = .default
        autocapitalizationType = .sentences
        spellCheckingType = .default
        smartQuotesType = .default
        smartDashesType = .default
        dataDetectorTypes = []
        linkTextAttributes = [:]
        allowedWritingToolsResultOptions = [.plainText]
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.numberOfLines = 0
        placeholderLabel.backgroundColor = .clear
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)
    }

    func tearDown() {
        delegate = nil
        pasteTask?.cancel()
        pasteTask = nil
        focusTask?.cancel()
        focusTask = nil
        reloadTask?.cancel()
        reloadTask = nil
        onFocus = nil
        onKey = nil
        fileRoom = nil
        staysWriting = nil
        onPasteImages = nil
    }

    func refreshPlaceholder() { placeholderLabel.isHidden = !(text ?? "").isEmpty }

    func fittingHeight(width: CGFloat, font: UIFont) -> CGFloat {
        guard width.isFinite, width > 0 else { return ceil(font.lineHeight) }
        let words = text ?? ""
        let measured = words.isEmpty ? " " : words + (words.hasSuffix("\n") ? " " : "")
        let string = NSMutableAttributedString(string: measured)
        string.addAttribute(.font, value: font, range: NSRange(location: 0, length: string.length))
        return ceil(string.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshPlaceholder()
        let width = max(0, bounds.width), height = max(0, bounds.height)
        let size = placeholderLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(x: 0, y: 0, width: width, height: min(height, size.height))
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            focusTask?.cancel()
            focusTask = nil
            reloadTask?.cancel()
            reloadTask = nil
        } else {
            scheduleFocusUpdate()
        }
    }

    /// Responder changes run on the next main turn, never inside a SwiftUI update or layout pass.
    func scheduleFocusUpdate() {
        focusTask?.cancel()
        focusTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            await Task.yield()
            guard let self, !Task.isCancelled, self.window != nil, self.wantsFocus != self.isFirstResponder else { return }
            if self.wantsFocus {
                _ = self.becomeFirstResponder()
            } else {
                _ = self.resignFirstResponder()
            }
        }
    }

    /// Input view reloads run on the next main turn, never inside a SwiftUI update pass.
    func scheduleReloadInputViews() {
        reloadTask?.cancel()
        reloadTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            await Task.yield()
            guard let self, !Task.isCancelled, self.window != nil, self.isFirstResponder else { return }
            self.reloadInputViews()
        }
    }

    /// Only report a real change: a responder move that matches the desired state cannot bounce back into SwiftUI.
    func reportFocus(_ focused: Bool) {
        guard focused != wantsFocus else { return }
        onFocus?(focused)
    }

    // MARK: Paste

    // simplicity:allow any_bag — UIKit's edit-menu override takes `Any?` as the sender.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(ComposerTextView.paste(_:)) {
            return PhoneClipboard.hasAnything()
        }
        if action == #selector(ComposerTextView.plainReturn(_:)) || action == #selector(ComposerTextView.lineReturn(_:))
            || action == #selector(ComposerTextView.commandDown(_:)) || action == #selector(ComposerTextView.commandUp(_:))
            || action == #selector(ComposerTextView.commandFill(_:)) || action == #selector(ComposerTextView.commandClose(_:)) {
            return !Keyboard.isComposing
        }
        return super.canPerformAction(action, withSender: sender)
    }

    // simplicity:allow any_bag — UIKit's paste override takes `Any?` as the sender.
    override func paste(_ sender: Any?) {
        switch PhoneClipboard.current().paste {
        case .images(let indexes):
            pasteImages(at: indexes)
        case .text, .empty:
            super.paste(sender)
        }
    }

    private func pasteImages(at indexes: [Int]) {
        let room = max(0, fileRoom?() ?? 0)
        let wanted = Array(indexes.prefix(room))
        guard !wanted.isEmpty else { return }
        let earlier = pasteTask
        pasteTask = Task { [weak self] in
            _ = await earlier?.value
            guard let self, !Task.isCancelled else { return }
            let picked = await self.pickedFiles(at: wanted)
            guard !Task.isCancelled, !picked.isEmpty else { return }
            self.onPasteImages?(picked)
        }
    }

    private func pickedFiles(at indexes: [Int]) async -> [PickedFile] {
        let board = UIPasteboard.general
        let providers = board.itemProviders
        var fallbackImages: [UIImage]?
        var picked: [PickedFile] = []
        for (ordinal, index) in indexes.enumerated() {
            if Task.isCancelled { return [] }
            if providers.indices.contains(index), let file = await Self.pickedFile(from: providers[index]) {
                picked.append(file)
                continue
            }
            if fallbackImages == nil { fallbackImages = board.images ?? [] }
            let image: UIImage? = if let fallbackImages, ordinal < fallbackImages.count {
                fallbackImages[ordinal]
            } else if index >= providers.count {
                board.image
            } else {
                nil
            }
            if let image, let file = Self.fallbackFile(from: image) { picked.append(file) }
        }
        return picked
    }

    private static func fallbackFile(from image: UIImage) -> PickedFile? {
        let alpha = image.cgImage?.alphaInfo
        let hasAlpha = alpha == CGImageAlphaInfo.first || alpha == CGImageAlphaInfo.last || alpha == CGImageAlphaInfo.premultipliedFirst
            || alpha == CGImageAlphaInfo.premultipliedLast || alpha == CGImageAlphaInfo.alphaOnly
        if (hasAlpha || image.cgImage == nil), let data = image.pngData() { return .pasted(data, ending: "png") }
        if let data = image.jpegData(compressionQuality: 0.95) { return .pasted(data, ending: "jpg") }
        if let data = image.pngData() { return .pasted(data, ending: "png") }
        return nil
    }

    private static func pickedFile(from provider: NSItemProvider) async -> PickedFile? {
        for type in Self.preferredImageTypes(of: provider) {
            if let data = await Self.data(from: provider, type: type), !data.isEmpty {
                return .pasted(data, ending: type.preferredFilenameExtension ?? "png")
            }
        }
        return nil
    }

    private static func preferredImageTypes(of provider: NSItemProvider) -> [UTType] {
        let found = provider.registeredTypeIdentifiers.compactMap(UTType.init).filter { $0.conforms(to: .image) }
        let order: [UTType] = [.gif, .webP, .png, .heic, .heif, .jpeg, .tiff]
        var types: [UTType] = []
        for wanted in order {
            if let one = found.first(where: { $0.conforms(to: wanted) && !types.contains($0) }) { types.append(one) }
        }
        for one in found where !types.contains(one) { types.append(one) }
        return types
    }

    private static func data(from provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    // MARK: Real keyboard

    override var keyCommands: [UIKeyCommand]? {
        // What is being put together, in Japanese for one, isn't written yet: the key is for that.
        guard !Keyboard.isComposing else { return super.keyCommands }
        var commands = super.keyCommands ?? []
        commands.append(Self.keyCommand("\r", [], #selector(plainReturn(_:))))
        commands.append(Self.keyCommand("\r", .shift, #selector(lineReturn(_:))))
        commands.append(Self.keyCommand("\r", .alternate, #selector(lineReturn(_:))))
        commands.append(Self.keyCommand("\r", [.shift, .alternate], #selector(lineReturn(_:))))
        if showsCommands {
            commands += [
                Self.keyCommand(UIKeyCommand.inputDownArrow, [], #selector(commandDown(_:))),
                Self.keyCommand(UIKeyCommand.inputUpArrow, [], #selector(commandUp(_:))),
                Self.keyCommand("\t", [], #selector(commandFill(_:))),
                Self.keyCommand(UIKeyCommand.inputEscape, [], #selector(commandClose(_:))),
            ]
        }
        return commands
    }

    private static func keyCommand(_ input: String, _ flags: UIKeyModifierFlags, _ action: Selector) -> UIKeyCommand {
        let command = UIKeyCommand(title: "", action: action, input: input, modifierFlags: flags)
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    @objc private func plainReturn(_ command: UIKeyCommand) {
        guard !Keyboard.isComposing else { return }
        Keyboard.dropPrediction()
        if !(onKey?(.take) ?? false) { _ = onKey?(.send) }
        if staysWriting?() != true { resignFirstResponder() }
    }

    @objc private func lineReturn(_ command: UIKeyCommand) {
        guard !Keyboard.isComposing else { return }
        insertText("\n")
        scrollRangeToVisible(selectedRange)
    }

    @objc private func commandDown(_ command: UIKeyCommand) { guard !Keyboard.isComposing else { return }; _ = onKey?(.down) }
    @objc private func commandUp(_ command: UIKeyCommand) { guard !Keyboard.isComposing else { return }; _ = onKey?(.up) }
    @objc private func commandFill(_ command: UIKeyCommand) { guard !Keyboard.isComposing else { return }; _ = onKey?(.fill) }
    @objc private func commandClose(_ command: UIKeyCommand) { guard !Keyboard.isComposing else { return }; _ = onKey?(.close) }
}
