//
//  AlwaysTranslateCard.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) Settings ▸ Websites & Extensions ▸ "Always-translated languages": the languages
//  whose pages are translated by themselves (`aere.alwaysTranslateCard`, rows `aere.alwaysTranslate.<code>`). One is added
//  on the Translate card of a page in it ("Always translate French"); here it is taken away, with Undo.
//

import AppKit

/// A language with its remove button.
final class AlwaysTranslateRowView: KeyedItemView {
    private let label: NSTextField
    private let removeButton: ScribbleIconButton

    static let height: CGFloat = 36

    init(code: String) {
        let name = TranslationLanguage.name(code)
        label = ScribbleLabels.body(name, size: 13.5, swatch: .ink, weight: .medium)
        removeButton = ScribbleIconButton(glyph: .close, identifier: "aere.alwaysTranslate.remove.\(code)", label: "Remove \(name)")
        super.init(itemID: code)
        ScribbleLabels.identify(self, "aere.alwaysTranslate.\(code)", label: name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        removeButton.removesAtOnce = true
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        itemMenu = { [weak self] in
            ItemMenu(delete: [.init("Remove from List", "aere.menu.alwaysTranslate.remove") { self?.onDelete?() }])
        }
        [label, removeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func removeClicked() { onDelete?() }

    override func layout() {
        super.layout()
        removeButton.frame = NSRect(x: bounds.width - 32, y: (bounds.height - 28) / 2, width: 28, height: 28)
        label.frame = NSRect(x: 8, y: (bounds.height - 18) / 2, width: max(0, removeButton.frame.minX - 14), height: 18)
    }
}

final class AlwaysTranslateCard: OverlayCardView {
    private let intro = ScribbleLabels.body("Pages in these languages are translated by themselves. To add one, use Translate on a page in it.", size: 12)
    private let emptyLabel = ScribbleLabels.body("No language yet.", size: 12.5)
    private let scrollView = NSScrollView()
    private let list = FlippedView()
    private let keyed = KeyedItemList(markIdentifier: "aere.alwaysTranslate.focusMark")
    private(set) var rows: [AlwaysTranslateRowView] = []
    private let settings = AereSettings.shared
    private var observer: NSObjectProtocol?

    init() {
        super.init(identifier: "aere.alwaysTranslateCard", title: "Always-Translated Languages")
        intro.lineBreakMode = .byWordWrapping
        intro.maximumNumberOfLines = 2
        ScribbleLabels.identify(emptyLabel, "aere.alwaysTranslate.empty")
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = list
        keyed.onEscape = { [weak self] in self?.onCancel?() }
        [intro, emptyLabel, scrollView].forEach(addSubview)
        observer = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    private func reload() {
        let codes = settings.alwaysTranslateLanguages.sorted { TranslationLanguage.name($0) < TranslationLanguage.name($1) }
        guard rows.isEmpty || codes != rows.map(\.itemID) else { return }
        keyed.update {
            rows.forEach { $0.removeFromSuperview() }
            rows = codes.map { code in
                let row = AlwaysTranslateRowView(code: code)
                row.onDelete = { [weak self] in self?.remove(code) }
                list.addSubview(row)
                return row
            }
            return rows
        }
        emptyLabel.isHidden = !rows.isEmpty
        needsLayout = true
        superview?.needsLayout = true
    }

    private func remove(_ code: String) {
        guard settings.alwaysTranslateLanguages.contains(code) else { return }
        settings.setAlwaysTranslate(code, false)
        ItemUndoToast.show("\(TranslationLanguage.name(code)) pages are no longer always translated", in: window) { [settings] in
            settings.setAlwaysTranslate(code, true)
            return true
        }
    }

    private var listHeight: CGFloat { rows.isEmpty ? 22 : CGFloat(min(rows.count, 8)) * AlwaysTranslateRowView.height }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(400, maxWidth)
        intro.preferredMaxLayoutWidth = width - 2 * Self.padding - AereTheme.shadowOffset - 2
        let top = 16 + titleLabel.fittingSize.height + 14 + intro.fittingSize.height + 10
        return NSSize(width: width, height: top + listHeight + Self.padding + AereTheme.shadowOffset + 2)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        intro.preferredMaxLayoutWidth = rect.width
        let introHeight = intro.fittingSize.height
        intro.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: introHeight)
        let y = intro.frame.maxY + 10
        emptyLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: 18)
        scrollView.frame = NSRect(x: rect.minX - 6, y: y, width: rect.width + 12, height: listHeight)
        list.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width, height: CGFloat(rows.count) * AlwaysTranslateRowView.height)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * AlwaysTranslateRowView.height, width: list.frame.width, height: AlwaysTranslateRowView.height)
        }
    }
}
