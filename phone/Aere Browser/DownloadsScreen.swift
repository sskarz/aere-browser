//
//  DownloadsScreen.swift
//  Aere Browser (iPhone)
//
//  In the Library: the files that pages gave, by day, and those on their way. iOS shows a file, and saves or sends it on from there. The newest few also have a
//  short sheet of their own: where "Show" goes as a file comes.
//

import AereBrowserKit
import Foundation
import QuickLook
import SwiftUI

struct DownloadsList: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var shown: URL?

    private var files: [PhoneFile] { model.downloads.files.files }

    var body: some View {
        let files = files
        SettingsList(scene: .files) {
            ForEach(Self.days(files), id: \.day) { day in
                Section {
                    ForEach(day.files) { file in FileRow(file: file, shown: $shown) }
                        .onDelete { places in model.downloads.remove(Set(places.map { day.files[$0].id })) }
                } header: { Text(HistoryList.name(of: day.day)).font(.small).soft().textCase(nil) }
            }
        }
        .animation(isCalm ? .fade : Feel.quiet.animation, value: files.map(\.id))
        .overlay { if files.isEmpty { Text("Nothing yet").soft().transition(.opacity) } }
        .animation(.fade, value: files.isEmpty)
        .quickLookPreview($shown)
        .asksInSheet(shown != nil)
        // What is in the list has been seen.
        .onChange(of: model.downloads.files.unseen.map(\.id), initial: true) { _, new in new.filter { !model.downloads.files.isPrivate($0) }.forEach(model.downloads.files.seen) }
    }

    private static func days(_ files: [PhoneFile]) -> [(day: Date, files: [PhoneFile])] {
        Dictionary(grouping: files) { Calendar.current.startOfDay(for: $0.date) }.map { (day: $0.key, files: $0.value) }.sorted { $0.day > $1.day }
    }
}

/// As high as what is in it. The rest is a tap away.
struct NewestDownloads: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height
    @State private var shown: URL?
    @State private var high = 320.0

    var body: some View {
        let files = model.downloads.files.newest()
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    PenHeading(text: "Downloads", size: 24).padding(.leading, 6).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    // (On its side a phone gives it the whole screen, without the handle.)
                    if height == .compact { RoundButton(icon: .close, name: "Close") { dismiss() } }
                }
                SettingsCard {
                    ForEach(files) { FileRow(file: $0, shown: $shown).padding(.horizontal, 14).padding(.vertical, 8) }
                    library
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 28)
            .padding(.bottom, 12)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { high = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        // (Below a closed iPhone Duo's clock and camera: nothing to keep clear of at its side.)
        .withoutStrip()
        .background(Color.paper.ignoresSafeArea())
        .quickLookPreview($shown)
        .asksInSheet(shown != nil)
        .onChange(of: files.filter { $0.isNew && $0.state == .here }.map(\.id), initial: true) { _, new in new.forEach(model.downloads.files.seen) }
        // (The last one was deleted.)
        .onChange(of: files.isEmpty) { _, isEmpty in if isEmpty, model.sheet == .downloads { model.sheet = nil } }
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.height(high)])
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.paper)
    }

    private var library: some View {
        Button { model.sheet = .library(.downloads) } label: {
            HStack(spacing: 11) {
                PenMark(.shelf, side: 22).frame(width: 30)
                Text("Library").bold().frame(maxWidth: .infinity, alignment: .leading)
                PenMark(.next, side: 14).foregroundStyle(Color.ink.opacity(0.5))
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 54)
            .contentShape(.rect)
        }
        .buttonStyle(.press)
    }
}

private struct FileRow: View {
    let file: PhoneFile
    /// The one that iOS has on screen.
    @Binding var shown: URL?
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize

    private var name: String { PhonePageRules.title(file.name) }
    private var size: String { file.got.formatted(.byteCount(style: .file)) }

    var body: some View {
        HStack(spacing: 11) {
            Button(action: show) {
                HStack(spacing: 11) {
                    FileMark(ending: (file.name as NSString).pathExtension)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).bold().lineLimit(textSize.isAccessibilitySize ? 3 : 1).truncationMode(.middle).multilineTextAlignment(.leading)
                        // (With the largest letters the name needs the whole row.)
                        if file.state == .here, textSize.isAccessibilitySize { sizeText }
                        if file.state == .failed { Text("Didn\u{2019}t arrive").font(.footnote).soft().transition(.opacity) }
                        if file.state == .coming || file.state == .paused { FileLine(share: file.share, isRunning: file.state == .coming).transition(.opacity) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .allowsHitTesting(file.state == .here)
            .accessibilityLabel(name)
            .accessibilityValue(state)
            .accessibilityRemoveTraits(file.state == .here ? [] : .isButton)
            ZStack(alignment: .trailing) {
                switch file.state {
                case .here: if !textSize.isAccessibilitySize { sizeText.transition(isCalm ? .opacity : .offset(y: 6).combined(with: .opacity)) }
                case .coming: button(.pause, "Pause") { model.downloads.pause(file.id) }
                case .paused: button(.play, "Go On") { model.downloads.goOn(file.id) }
                case .failed: if file.canGoOn { button(.reload, "Try Again") { model.downloads.goOn(file.id) } }
                }
            }
        }
        // (Two buttons in one row of a list: each hears only its own touches.)
        .buttonStyle(.borderless)
        .foregroundStyle(Color.ink)
        .frame(minHeight: 40)
        .animation(isCalm ? .fade : Feel.quiet.animation, value: file.state)
        .contextMenu {
            if let url = model.downloads.files.url(of: file.id) { ShareLink(item: url) { Label("Save or Share", systemImage: "square.and.arrow.up") } }
            Button("Delete", systemImage: "trash", role: .destructive) { model.downloads.remove([file.id]) }
        }
    }

    /// (One that somebody shared a Space with is offered as that.)
    private func show() {
        guard let url = model.downloads.files.url(of: file.id), PhoneShare.canBe(url) else { return shown = model.downloads.files.url(of: file.id) }
        Task { if case .success(let share) = await BrowserModel.read(url) { model.offer(share) } else { shown = url } }
    }

    private var sizeText: some View { Text(size).font(.footnote).soft().monospacedDigit().accessibilityHidden(true) }

    private func button(_ icon: PenIcon, _ word: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { PenMark(icon, side: 18, weight: 2.6).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.rect) }
            .padding(.trailing, -10)
            .accessibilityLabel("\(word), \(name)")
            .transition(.opacity)
    }

    private var state: String {
        let share = file.share?.formatted(.percent.precision(.fractionLength(0)))
        return switch file.state {
        case .here: size
        case .coming: share ?? "On its way"
        case .paused: ["Paused", share].compactMap(\.self).joined(separator: ", ")
        case .failed: "Didn\u{2019}t arrive"
        }
    }
}

/// The pen draws as much of the line as there is of the file. Where the site doesn't say how much that is, the line just runs.
private struct FileLine: View {
    let share: Double?
    let isRunning: Bool
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack(alignment: .leading) {
            Squiggle(wave: 18).stroke(Color.line, style: Self.pen)
            if share == nil, isRunning { InkLine(line: 2.2).transition(.opacity) } else {
                Squiggle(wave: 18).stroke(isRunning ? Color.signal : Color.inkSoft, style: Self.pen)
                    .mask(alignment: .leading) { GeometryReader { space in Rectangle().frame(width: space.size.width * (share ?? 0)) } }
                    .transition(.opacity)
            }
        }
        .clipped()
        .frame(height: 9)
        .animation(isCalm ? .fade : .linear(duration: 0.25), value: share)
        .animation(.fade, value: isRunning)
    }

    private static let pen = StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
}

/// A sheet of paper with its kind on a colored band, by day and by night.
private struct FileMark: View {
    let ending: String
    @ScaledMetric(relativeTo: .body) private var side = 30.0

    var body: some View {
        Canvas { canvas, size in
            canvas.scaleBy(x: size.width / 24, y: size.height / 24)
            let sheet = PenDrawing.read("M5 2.5H15L19.5 7V21.5H5Z")
            canvas.fill(sheet, with: .color(Color(rgb: 0xFFFDF8)))
            canvas.stroke(sheet, with: .color(Color(rgb: 0x151515)), style: .init(lineWidth: 1.5, lineJoin: .round))
            canvas.fill(Path(CGRect(x: 5, y: 12, width: 14.5, height: 6)), with: .color(color))
            let word = canvas.resolve(Text(ending.prefix(4).uppercased()).font(.system(size: ending.count > 3 ? 4.2 : 5, weight: .heavy, design: .rounded)).foregroundStyle(.white))
            canvas.draw(word, at: CGPoint(x: 12.25, y: 15))
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private var color: Color {
        switch ending.lowercased() {
        case "pdf": Color(rgb: 0xC92A2A)
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "svg", "avif": Color(rgb: 0x3F66A8)
        case "mp4", "mov", "webm", "m4v", "mp3", "m4a", "wav", "ogg", "flac", "aac": Color(rgb: 0x7A4F9A)
        case "doc", "docx", "pages", "txt", "md", "rtf", "xls", "xlsx", "numbers", "csv", "ppt", "pptx", "key", "epub": Color(rgb: 0x3E7A4E)
        default: Color(rgb: 0x5C584F)
        }
    }
}
