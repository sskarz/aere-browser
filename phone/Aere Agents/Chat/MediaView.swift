//
//  MediaView.swift
//  Aere Agents
//
//  (Media in chats, 2026-12-25) The pictures, videos and sounds of an answer, a step or a message (docs/features/chat-media.md, "On the
//  iPhone"). One picture stands alone, several in rows, and what isn't shown is a line with its name: one of a website the agent didn't
//  read waits there for a press. A row has its height before its picture is there, and only the picture fades in: the page never jumps.
//

import AereAgentKit
import AerePhoneKit
import CoreFoundation
import Foundation
import ImageIO
import Observation
import QuickLook
import SwiftUI
import UIKit
import WebKit

/// Where a chat's pictures come from.
struct ChatMedia {
    let link: PhoneLink
    let chat: UUID
    /// False: an Aere there that gives none yet.
    var isShown: Bool { link.showsMedia }
}

/// Pictures further up than the reader got another height: the chat keeps their place (`ChatView`).
final class MediaHeights { var changed: ((_ old: CGRect, _ new: CGRect) -> Void)? }
extension EnvironmentValues { @Entry var mediaHeights: MediaHeights? }

/// Something in a row is about to open or fold under the finger: what was pressed stays there. `shows`: what opens has to be seen.
final class Unfolding { var starts: ((_ row: AnyHashable, _ shows: Bool) -> Void)? }
extension EnvironmentValues {
    @Entry var unfolding: Unfolding?
    /// The row of the page this stands in.
    @Entry var chatRow: AnyHashable?
}

struct MediaView: View {
    let names: [PhoneMediaName]
    let from: ChatMedia
    /// What the person sent stands at the right.
    var isTrailing = false
    @ScaledMetric(relativeTo: .subheadline) private var line = 46.0
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.mediaHeights) private var heights

    var body: some View {
        let items = names.map { from.link.media.item($0, in: from.chat) }
        MediaRows(shapes: items.map(\.shape), lineHeight: textSize.isAccessibilitySize ? line * 1.5 : line, isTrailing: isTrailing) {
            ForEach(Array(zip(names, items).enumerated()), id: \.offset) { _, one in MediaTile(name: one.0, item: one.1, mac: from.link.name).id(one.0.target) }
        }
        .frame(maxWidth: .infinity)
        .font(.subheadline)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { old, new in if old.width == new.width, old.height != new.height { heights?.changed?(old, new) } }
    }
}

nonisolated struct MediaRows: Layout {
    let shapes: [PhoneMediaRows.Shape]
    let lineHeight: CGFloat
    let isTrailing: Bool

    private func frames(_ width: CGFloat) -> [CGRect] {
        let frames = PhoneMediaRows.frames(shapes, width: width, lineHeight: lineHeight)
        guard isTrailing else { return frames }
        let ends = Dictionary(grouping: frames, by: \.minY).mapValues { $0.map(\.maxX).max() ?? 0 }
        return frames.map { $0.offsetBy(dx: width - (ends[$0.minY] ?? width), dy: 0) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // (Asked for its smallest and largest too.)
        let width = proposal.width.map { min(max($0, 40), 2_000) } ?? 320
        return CGSize(width: width, height: frames(width).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// One plays at a time.
@Observable
private final class MediaStage {
    static let shared = MediaStage()
    var playing: UUID?
}

private struct MediaTile: View {
    /// `item` may have been made for the same one with other words.
    let name: PhoneMediaName
    let item: PhoneMediaItem
    let mac: String
    /// As large as a pen mark in a line gets. (Not with the largest letters: names and websites need the room.)
    @ScaledMetric(relativeTo: .body) private var letters = 22.0
    private var mark: CGFloat { min(letters, 34) }
    /// How far it is from what the person sees.
    nonisolated private enum Place { case seen, near, far }
    @State private var id = UUID()
    @State private var place = Place.far
    @State private var image: UIImage?
    @State private var source: URL?
    @State private var preview: URL?
    /// The person wants to see the whole of it, or to play it.
    @State private var opens: Task<Void, Never>?
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize

    private var isLine: Bool { item.shape == .line }
    private var isPlaying: Bool { source != nil && MediaStage.shared.playing == id }
    private var known: RemoteMedia.State? { if case .known(let state) = item.state { state } else { nil } }

    var body: some View {
        ZStack {
            if !isPlaying {
                Button(action: press) { Group { if isLine { row } else { face } }.contentShape(.rect(cornerRadius: 12)) }
                    .buttonStyle(.pressRow)
                    .holds {
                        guard item.kind == .picture, known == .here || known == .web else { return [] }
                        return [HoldAct(name: "Copy Image", icon: .copy, works: {
                            if let file = await item.whole() {
                                let place = UUID()
                                item.holds(true, at: place)
                                defer { item.holds(false, at: place) }
                                return await ImageCopy.copy(from: file)
                            }
                            guard let picture = item.picture else { return false }
                            return await ImageCopy.copy(picture)
                        }) {}]
                    }
                    // (Not paler: what is only on its Mac still has its name.)
                    .allowsHitTesting(leads)
                    .accessibilityLabel(label).accessibilityValue(value).accessibilityHint(hint)
                    .accessibilityRemoveTraits(leads ? [] : .isButton).accessibilityAddTraits(item.kind == .picture && known == .here ? .isImage : [])
            } else if let source {
                // Its name stands above it where the letters are very large.
                let beside = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 10))
                beside {
                    if isLine, !title.isEmpty {
                        if textSize.isAccessibilitySize { Text(verbatim: title).lineLimit(1).soft().padding([.top, .horizontal], 14) }
                        else { Text(verbatim: title).lineLimit(1).soft().frame(maxWidth: 110, alignment: .leading).fixedSize(horizontal: true, vertical: false).padding(.leading, 14) }
                    }
                    MediaPlayer(source: source, kind: item.kind) { stop(); item.cantPlay = true }
                }
                .background(isLine ? Color.codeBack : .black)
                .clipShape(.rect(cornerRadius: 12))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.fade, value: isPlaying)
        .onGeometryChange(for: Place.self) { page in
            guard let seen = page.bounds(of: .scrollView) else { return .seen }
            let own = CGRect(origin: .zero, size: page.size)
            return seen.intersects(own) ? .seen : seen.insetBy(dx: 0, dy: -seen.height).intersects(own) ? .near : .far
        } action: {
            place = $0
            item.comes(near: $0 != .far, at: id)
            if $0 == .far { stop() }
        }
        .onAppear { item.comes(near: place != .far, at: id); item.look() }
        .onDisappear {
            item.comes(near: false, at: id)
            stop()
            item.holds(false, at: id)
        }
        .task(id: Drawn(version: item.picture == nil ? nil : item.version, isNear: place != .far)) {
            guard place != .far, let data = item.picture else { return image = nil }
            let read = UIImage(data: data)
            var drawn = await read?.byPreparingForDisplay()
            // (iOS prepares no png with a palette and nothing to see through, but makes a smaller one of it, as large as it is.)
            if drawn == nil, let read { drawn = await read.byPreparingThumbnail(ofSize: read.size) }
            guard !Task.isCancelled else { return }
            if let drawn { image = drawn } else { item.gaveUp() }
        }
        .task(id: moves) { if moves { await move() } }
        .quickLookPreview($preview)
        .onChange(of: source ?? preview) { _, file in item.holds(file != nil, at: id) }
    }

    private struct Drawn: Equatable {
        var version: Int?
        var isNear: Bool
    }

    // MARK: How it looks

    private var face: some View {
        ZStack {
            // (A drawing one can see through is nearly always made for a white page.)
            item.isSeeThrough && image != nil && scheme == .dark ? Color(white: 0.95) : Color.codeBack
            if let image { Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.transition(.opacity) }
            if opens != nil { MediaWait(progress: item.progress).transition(.opacity) }
            else if item.kind == .video, known != nil { PenMark(.play, side: 20, weight: 2.6).foregroundStyle(.white).dynamicTypeSize(.large).frame(width: 48, height: 48).background(.black.opacity(0.55), in: .circle).transition(.opacity) }
            // (Far away nothing is drawn, and a mark that turns there would cost all the same.)
            else if image == nil, place != .far { LoopMark(side: 24).transition(.opacity) }
        }
        .overlay(alignment: .bottomLeading) { if known == .web, let host { Text(verbatim: host).font(.small).soft().lineLimit(1).truncationMode(.head).padding(12).dynamicTypeSize(...DynamicTypeSize.xxxLarge) } }
        .clipShape(.rect(cornerRadius: 12))
        .animation(.fade, value: image != nil)
        .animation(.fade, value: opens != nil)
    }

    private var row: some View {
        HStack(spacing: 11) {
            Group {
                if place != .far, item.isWaiting || item.state == .looking { LoopMark(side: mark * 0.73) }
                else if opens != nil { MediaWait(progress: item.progress, side: mark * 0.82) }
                else { PenMark(icon, side: 19).dynamicTypeSize(...DynamicTypeSize.accessibility1) }
            }
            .frame(width: mark)
            let lines = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 12))
            lines {
                Text(verbatim: title.isEmpty ? kindName : title).strikethrough(known == .missing).lineLimit(textSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(textSize.isAccessibilitySize ? 0.6 : 1).frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
                // Its own words in a place of their own: the agent's could say any website. (Its end counts most.)
                if let host = known == .there ? "Only on \(mac)" : host { Text(verbatim: host).font(.small).soft().lineLimit(1).truncationMode(known == .there ? .tail : .head).minimumScaleFactor(textSize.isAccessibilitySize ? 0.4 : 1).layoutPriority(1) }
            }
        }
        .foregroundStyle(known == .missing || known == .there ? Color.inkSoft : .ink)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.codeBack, in: .rect(cornerRadius: 12))
        .animation(.fade, value: item.isWaiting)
    }

    private var title: String { name.name }
    private var kindName: String {
        switch item.kind {
        case .picture: "Picture"
        case .video: "Video"
        case .audio: "Sound"
        }
    }
    /// Where it comes from, while nothing of it is here: a press asks there.
    private var host: String? { known == .here || item.state == .looking ? nil : name.address?.host() }

    private var icon: PenIcon {
        switch known {
        case .offline: .reload
        case .link: .out
        case .missing: name.address == nil ? .picture : .out
        default: item.cantPlay ? .out : item.kind == .picture ? .picture : item.kind == .audio ? .speaker : .play
        }
    }

    private var label: String { [title.isEmpty ? kindName : title, host].compactMap { $0 }.joined(separator: ", ") }
    private var value: String {
        switch known {
        case .missing: "Not found"
        case .there: "Only on \(mac)"
        case .offline: "Couldn\u{2019}t be reached"
        case nil: "Loading"
        default: ""
        }
    }
    private var hint: String {
        switch known {
        case .asks: "Shows it"
        case .offline: "Tries again"
        case .link: "Opens it"
        case .web, .here: opens != nil ? "Stops" : item.kind == .picture || item.cantPlay ? "Opens it" : "Plays it"
        default: ""
        }
    }

    // MARK: Pressing

    private var link: URL? { name.link.flatMap { PhoneText.mayOpen($0) ? $0 : nil } }
    private var leads: Bool { known != nil && known != .there }

    private func press() {
        if let link, known != .asks { return openURL(link) }
        switch known {
        case .asks, .offline: item.press()
        case .missing: if let address = name.address { openURL(address) } else { item.press() }
        case .link: if let address = name.address { openURL(address) }
        case .web where item.cantPlay: if let address = name.address { openURL(address) }
        case .web, .here: if opens != nil { stop() } else { open() }
        case .there, nil: break
        }
    }

    private func open() {
        let plays = item.kind != .picture && !item.cantPlay
        opens = Task {
            let found = plays ? await item.source() : await item.whole()
            guard !Task.isCancelled else { return }
            opens = nil
            guard let found else { return item.gaveUp() }
            // The page would be laid out for it once more behind the picture.
            Keyboard.putAway()
            guard plays else { return preview = found }
            (source, MediaStage.shared.playing) = (found, id)
        }
    }

    private func stop() {
        if opens != nil { item.stop() }
        opens?.cancel()
        (opens, source) = (nil, nil)
        if MediaStage.shared.playing == id { MediaStage.shared.playing = nil }
    }

    // MARK: A picture that moves

    /// Not while it is off screen, for people who asked for less motion, or for very big ones: those stand still.
    private var moves: Bool { item.moves && known == .here && item.kind == .picture && place == .seen && !isCalm && (item.bytes ?? .max) <= 12 * 1024 * 1024 }

    private func move() async {
        guard let file = await item.whole(), !Task.isCancelled else { return }
        let run = Run(), playing = UUID()
        item.holds(true, at: playing)
        defer { item.holds(false, at: playing) }
        _ = CGAnimateImageAtURLWithBlock(file as CFURL, nil) { _, frame, stop in
            MainActor.assumeIsolated { if run.isOver { stop.pointee = true } else { image = UIImage(cgImage: frame) } }
        }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3_600)) }
        run.isOver = true
    }

    private final class Run { var isOver = false }
}

/// A file on its way: how much of it is here.
struct MediaWait: View {
    let progress: Double?
    var side: CGFloat = 30

    var body: some View {
        Group {
            if let progress, progress > 0 {
                ZStack {
                    Circle().stroke(Color.ink.opacity(0.16), lineWidth: side / 9)
                    Circle().trim(from: 0, to: progress).stroke(Color.signal, style: .init(lineWidth: side / 9, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                .frame(width: side, height: side)
                .animation(.fade, value: progress)
            } else { LoopMark(side: side) }
        }
        .padding(side / 3)
        .background(Color.card, in: .circle)
    }
}

/// WebKit's own player in a page with nothing else in it (`PhoneMediaPage`).
private struct MediaPlayer: UIViewRepresentable {
    let source: URL
    let kind: AgentMediaType.Kind
    let failed: () -> Void

    func makeCoordinator() -> Guard { Guard(failed: failed) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsInlineMediaPlayback = true
        let page = WKWebView(frame: .zero, configuration: configuration)
        page.navigationDelegate = context.coordinator
        page.isOpaque = false
        page.backgroundColor = .clear
        page.scrollView.isScrollEnabled = false
        page.scrollView.contentInsetAdjustmentBehavior = .never
        if !source.isFileURL { page.loadHTMLString(PhoneMediaPage.html(source.absoluteString, kind: kind), baseURL: nil) }
        else if let own = PhoneMediaPage.write(for: source, kind: kind) { page.loadFileURL(own, allowingReadAccessTo: own.deletingLastPathComponent()) }
        context.coordinator.watch(page)
        return page
    }

    func updateUIView(_ page: WKWebView, context: Context) {}

    static func dismantleUIView(_ page: WKWebView, coordinator: Guard) {
        coordinator.watching?.cancel()
        page.pauseAllMediaPlayback(completionHandler: nil)
        page.loadHTMLString("", baseURL: nil)
    }

    final class Guard: NSObject, WKNavigationDelegate {
        private let failed: () -> Void
        var watching: Task<Void, Never>?
        init(failed: @escaping () -> Void) { self.failed = failed }

        /// Whether the player gave up. (The page has no scripts to say so.)
        func watch(_ page: WKWebView) {
            watching = Task { [weak page, failed] in
                for _ in 0..<40 {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, let page else { return }
                    let state = try? await page.evaluateJavaScript("(() => { const m = document.getElementById('m'); return !m ? 0 : m.error ? 2 : m.readyState > 0 ? 1 : 0 })()", in: nil, contentWorld: .defaultClient) as? Int
                    if state == 1 || Task.isCancelled { return }
                    if state == 2 { return failed() }
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Only the page made here.
            let url = action.request.url
            let isOwn = url?.absoluteString == "about:blank" || (url?.isFileURL == true && url?.lastPathComponent == "player.html")
            decisionHandler(isOwn && action.targetFrame?.isMainFrame == true && !action.shouldPerformDownload ? .allow : .cancel)
        }
    }
}
