//
//  PageMarks.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) Highlights on a page. "Highlight" stands in iOS's menu for words that are held, and the marker runs over them. Pressed, marked words get a card
//  in the bar: another color, a note, or away. The page is found and drawn on by the script the Mac has too (`PhoneMarkScript`); what is kept is in
//  `PhoneShelf`. Nothing of it in private tabs.
//

import AereBrowserKit
import Foundation
import Observation
import SwiftUI
import UIKit
import WebKit

/// The one whose card is open.
@Observable
final class PageMark {
    let id: UUID
    /// Written down when the person is done, or stops for a moment. What another device writes meanwhile stands here too, until somebody types.
    var note: String { didSet { if note != oldValue, !isFollowing { keepSoon() } } }
    @ObservationIgnored private var isChanged = false
    @ObservationIgnored private var isFollowing = false
    /// As it was read or written last: what is kept has no space at its end, the one being typed may.
    @ObservationIgnored private var kept: String
    @ObservationIgnored private weak var model: BrowserModel?
    @ObservationIgnored private var keeping: Task<Void, Never>?

    init(_ mark: ShelfMark, model: BrowserModel) { (id, note, kept, self.model) = (mark.id, mark.note, mark.note, model) }

    private func keepSoon() {
        isChanged = true
        model?.browser.unwritten[id] = { [weak self] in self?.keep() }
        keeping?.cancel()
        keeping = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.keep() }
        }
    }

    func follow(_ new: String) {
        guard !isChanged, new != kept else { return }
        kept = new
        isFollowing = true
        note = new
        isFollowing = false
    }

    func keep() {
        keeping?.cancel()
        guard isChanged else { return }
        isChanged = false
        model?.browser.unwritten[id] = nil
        // (Deleted on a Mac meanwhile: nothing changes.)
        guard let old = model?.browser.shelf.marks.first(where: { $0.id == id }), old.note != note else { return }
        model?.browser.changeShelf { [id, note] in $0.change(id, note: note) }
        kept = model?.browser.shelf.marks.first { $0.id == id }?.note ?? kept
    }
}

extension TabPage {
    /// Whose highlights these are. Nil: nothing is kept here.
    private var marksOf: UUID? { isPrivate ? nil : model?.sidebar[id].flatMap { model?.sidebar.profile(of: $0) }?.id }
    /// The address in the bar, as the page's script knows it: a page can go on to another one without loading anything.
    private var site: URL? { web.url ?? url }
    var canBeMarked: Bool { problem == nil && reader == nil && !isFile && marksOf != nil && PhoneShelf.key(url) != nil }

    /// The words that are held.
    func markSelection() {
        guard canBeMarked else { return }
        Task { _ = await run("return await window.__aereHL?.create('yellow')") }
    }

    /// The words that are held, with the person's search engine, in a tab of their own.
    func searchSelection() {
        Task {
            let words = await run("return String(getSelection())") as? String ?? ""
            guard let model, model.page === self else { return }
            // (Words in a frame of another site: only iOS's own Copy gets them.)
            guard let url = model.browser.searchURL(forHeld: words) else { return model.say("Aere can\u{2019}t read these words", detail: "Copy them and search from the address") }
            model.open(url)
        }
    }

    /// The list is another one now: changed here, in the Library or on another device.
    func writeMarks() {
        guard let profile = marksOf, let model else { return }
        let marks = model.browser.shelf.marks(on: site, of: profile), look = marks.map { "\($0.id) \($0.color)" }
        if let marking { if let mark = marks.first(where: { $0.id == marking.id }) { marking.follow(mark.note) } else { stopMarking() } }
        guard look != writtenMarks else { return }
        writtenMarks = look
        Task { _ = await run("window.__aereHL?.set(key, list)", ["key": PhoneShelf.key(site) ?? "", "list": marks.map(PhoneMarkScript.value)]) }
    }

    /// The address changed, and nothing was loaded.
    func checkMarks() {
        stopMarking()
        Task { _ = await run("window.__aereHL?.check()") }
    }

    func show(mark id: UUID) { Task { _ = await run("window.__aereHL?.scrollTo(id)", ["id": id.uuidString]) } }

    /// What the page's script says and asks.
    func heardMark(_ news: [String: Any], in frame: WKFrameInfo) -> [String: Any]? {
        guard let profile = marksOf, let model, let kind = news["kind"] as? String else { return nil }
        // (Its own address, as long as it is one of the site that is there.)
        func page() -> URL? { (news["url"] as? String).flatMap(URL.init(string:)).flatMap { $0.host()?.lowercased() == frame.securityOrigin.host.lowercased() ? $0 : nil } }
        switch kind {
        case "hello":
            guard let url = page(), let key = PhoneShelf.key(url) else { return nil }
            let marks = model.browser.shelf.marks(on: url, of: profile)
            writtenMarks = marks.map { "\($0.id) \($0.color)" }
            var answer: [String: Any] = ["key": key, "highlights": marks.map(PhoneMarkScript.value)]
            if let wanted = model.takeWantedMark(among: marks) { answer["scrollTo"] = wanted.uuidString }
            return answer
        case "create":
            guard let url = page(), let text = news["text"] as? String else { return nil }
            let made = model.browser.changeShelf {
                $0.mark(text, before: news["prefix"] as? String ?? "", after: news["suffix"] as? String ?? "", color: news["color"] as? String ?? "", on: url, title: news["title"] as? String ?? "", profile: profile)
            }
            switch made {
            case .success(let mark):
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                UIAccessibility.post(notification: .announcement, argument: "Highlighted")
                return PhoneMarkScript.value(of: mark)
            case .failure(let why):
                switch why {
                case .tooLong: say("That is too long to highlight")
                case .tooMany: say("This page has 200 highlights already")
                case .notHere: say("This can\u{2019}t be highlighted")
                }
                return ["error": "refused"]
            }
        case "refused":
            switch news["reason"] as? String {
            case "long", "huge": say("That is too long to highlight")
            default: say("This can\u{2019}t be highlighted")
            }
        case "click": if let id = (news["id"] as? String).flatMap(UUID.init(uuidString:)) { startMarking(id) }
        default: break
        }
        return nil
    }

    // MARK: Read later

    var canBeReadLater: Bool { problem == nil && !isFile && marksOf != nil && PhonePageRules.isSite(site) }
    /// It is in the Reading List, and not read yet.
    var later: ShelfPage? {
        guard let profile = marksOf, let listed = model?.browser.shelf.page(at: site, of: profile), listed.read == nil else { return nil }
        return listed
    }

    /// Into the list, or out of it again.
    func readLater() {
        guard canBeReadLater, let model, let profile = marksOf, let url = site else { return }
        if let later { return model.removeFromShelf([later.id], saying: "Not in your Reading List any more") }
        let title = web.title ?? "", now = Date()
        model.browser.changeShelf { _ = $0.readLater(url, title: title, profile: profile, now: now) }
        say("In your Reading List")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // (The Mac shows a few words of the page below its title.)
        Task { [weak self] in
            guard let words = await self?.run("return document.querySelector('meta[name=\"description\"],meta[property=\"og:description\"]')?.content ?? ''") as? String, !words.isEmpty, let model = self?.model, model.browser.shelf.page(at: url, of: profile)?.added == now else { return }
            model.browser.changeShelf { _ = $0.readLater(url, title: title, excerpt: words, profile: profile, now: now) }
        }
    }

    // MARK: The card

    private func startMarking(_ id: UUID) {
        guard let model, model.isInFront(self), model.screen == .page, canBeMarked, !isHiding, !isFinding, let mark = model.browser.shelf.marks.first(where: { $0.id == id }) else { return }
        model.touched(self)
        guard model.page === self else { return }
        web.endEditing(true)
        stopReading()
        stopAsking()
        stopMarking()
        marking = PageMark(mark, model: model)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func stopMarking() {
        guard let marking else { return }
        marking.keep()
        self.marking = nil
    }

    /// They aren't to stay behind the card.
    func keepMarkInSight(over room: CGFloat) {
        guard let id = marking?.id, room > 0 else { return }
        Task { [weak self] in
            guard let self, let over = await run("return window.__aereHL?.covered(id, room) ?? 0", ["id": id.uuidString, "room": Double(room / max(0.1, web.scrollView.zoomScale))]) as? Double, over > 0, marking?.id == id else { return }
            let scroll = web.scrollView, end = max(-scroll.contentInset.top, scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.height)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(end, scroll.contentOffset.y + over * scroll.zoomScale)), animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    func removeMark() {
        guard let id = marking?.id else { return }
        stopMarking()
        model?.removeFromShelf([id], saying: "Highlight removed")
    }
}

final class MarkMessages: NSObject, WKScriptMessageHandlerWithReply {
    private weak var page: TabPage?
    init(page: TabPage) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let page, message.frameInfo.isMainFrame, let news = message.body as? [String: Any] else { return (nil, nil) }
        return (page.heardMark(news, in: message.frameInfo), nil)
    }
}

/// WebKit's view, with "Highlight" and a search among what iOS offers for words that are held.
final class PageWeb: WKWebView {
    weak var page: TabPage?

    /// iOS's bar with arrows and a tick belongs to the keyboard on the screen. With a real one Tab and Esc do the same, and it would lie over the address.
    override var inputAccessoryView: UIView? { HardwareKeyboard.shared.isThere ? nil : super.inputAccessoryView }

    /// ⌘F in the page, and "Find Selection": the app has to know that iOS's box is there.
    override func find(_ sender: Any?) {
        super.find(sender)
        Task { [weak page] in
            try? await Task.sleep(for: .milliseconds(100))
            page?.watchFinding()
        }
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        // (What can be cut is a field.)
        guard builder.system == .context, let page, !canPerformAction(#selector(UIResponderStandardEditActions.cut(_:)), withSender: nil) else { return }
        // (iOS's own "Search Web" leaves for Safari.)
        // (With only a cursor in an empty field there is nothing to copy.)
        if let engine = page.model?.browser.engineName, canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil) {
            let search = UIAction(title: "Search with \(engine)", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in self?.page?.searchSelection() }
            builder.insertSibling(UIMenu(options: .displayInline, children: [search]), afterMenu: .standardEdit)
        }
        guard page.canBeMarked else { return }
        let mark = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in self?.page?.markSelection() }
        builder.insertSibling(UIMenu(options: .displayInline, children: [mark]), beforeMenu: .standardEdit)
    }
}

extension BrowserModel {
    /// It goes, and can be brought back.
    func removeFromShelf(_ ids: Set<UUID>, saying words: String) {
        let old = browser.shelf
        browser.changeShelf { $0.remove(ids) }
        say(words, button: "Undo") { [weak self] in self?.browser.changeShelf { $0.putBack(ids, from: old) } }
    }

    /// One of the Reading List. Opened, it counts as read.
    func open(_ page: ShelfPage) {
        sheet = nil
        browser.changeShelf { $0.setRead(true, page.id) }
        open(page.url)
    }

    /// The page of a highlight, at its words.
    func open(_ mark: ShelfMark) {
        sheet = nil
        if let page, page.canBeMarked, PhoneShelf.key(page.url) == PhoneShelf.key(mark.url) {
            screen = .page
            return page.show(mark: mark.id)
        }
        wantedMark = (mark.id, Date())
        open(mark.url)
    }

    func takeWantedMark(among marks: [ShelfMark]) -> UUID? {
        guard let wanted = wantedMark, Date().timeIntervalSince(wanted.since) < 20 else { return nil }
        guard marks.contains(where: { $0.id == wanted.id }) else { return nil }
        wantedMark = nil
        return wanted.id
    }

    func writeMarks() { pages.values.forEach { $0.writeMarks() } }
}

// MARK: - The bar

extension Color {
    /// A marker's, on paper.
    static func marker(_ name: String) -> Color {
        switch name {
        case "green": Color(rgb: 0xA5DDB0)
        case "blue": Color(rgb: 0xA9CCFA)
        case "pink": Color(rgb: 0xF8B4D2)
        default: Color(rgb: 0xFFD84D)
        }
    }
}

struct MarkFace: View {
    let marking: PageMark
    /// As high as it may be.
    let most: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @FocusState private var isWriting: Bool

    var body: some View {
        @Bindable var marking = marking
        let color = model.browser.shelf.marks.first { $0.id == marking.id }?.color
        ScrollView {
            VStack(spacing: 4) {
                HStack(spacing: 2) {
                    ForEach(PhoneShelf.colors, id: \.self) { swatch($0, isOn: $0 == color) }
                    Spacer(minLength: 0)
                    Button {
                        model.turn()
                        model.page?.removeMark()
                    } label: { PenMark(.bin).frame(width: 44, height: 46).contentShape(.rect) }
                        .buttonStyle(.press).accessibilityLabel("Remove Highlight")
                    Button {
                        isWriting = false
                        // (The address has its "…" there.)
                        model.turn()
                        model.page?.stopMarking()
                    } label: { PenMark(.check, side: 20, weight: 2.8).foregroundStyle(Color.card).frame(width: 42, height: 42).background(Color.ink, in: .rect(cornerRadius: 13, style: .continuous)).frame(width: 46, height: 48) }
                        .buttonStyle(.press).accessibilityLabel("Done")
                }
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                TextField("Note", text: $marking.note, prompt: Text("Add a note").foregroundStyle(Color.inkSoft), axis: .vertical)
                    .font(.body.weight(.semibold))
                    .lineLimit(1...5)
                    .focused($isWriting)
                    // Return is enough, and Shift with it makes a line.
                    .realKeys($isWriting) { key in
                        guard key == .send else { return false }
                        isWriting = false
                        return true
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 12)
                    .overlay(alignment: .top) { Line().stroke(Color.line, style: .init(lineWidth: 2, lineCap: .round, dash: [0.1, 5])).frame(height: 2).accessibilityHidden(true) }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stage.markHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(height: max(0, min(stage.markHeight, most)))
        .foregroundStyle(Color.ink)
        .sensoryFeedback(.selection, trigger: color)
    }

    private func swatch(_ name: String, isOn: Bool) -> some View {
        Button { model.browser.changeShelf { $0.change(marking.id, color: name) } } label: {
            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.marker(name))
                .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.ink.opacity(0.14), lineWidth: 1.5) }
                .frame(width: 33, height: 33)
                .padding(5)
                // (The red pen goes around the one it has.)
                .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.signal, lineWidth: 2.4).opacity(isOn ? 1 : 0).scaleEffect(isOn ? 1 : 0.86) }
                .frame(width: 46, height: 48)
                .contentShape(.rect)
        }
        .buttonStyle(InkPress(scale: 0.86))
        .motion(value: isOn)
        .accessibilityLabel(name.capitalized)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
