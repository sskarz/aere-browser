//
//  SpaceSharing.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) A Space or folder for somebody else, in the Mac's own file, and one from somebody else: out of Files, a message or a page's download. Before
//  anything is added the person is asked (`PhoneShare`).
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit

struct ShareMenu: View {
    /// (Only read when it is pressed: a Space can have hundreds of tabs.)
    let share: (PhoneSidebar) -> PhoneShare?
    @Environment(BrowserModel.self) private var model

    var body: some View {
        Menu("Share", systemImage: "square.and.arrow.up") {
            Button("Web Page", systemImage: "doc.richtext") { model.send(share(model.sidebar), as: "html") { $0.page } }
            Button("Markdown", systemImage: "doc.plaintext") { model.send(share(model.sidebar), as: "md") { $0.markdown } }
            Button("Copy Links", systemImage: "link") { model.copyLinks(share(model.sidebar)) }
        }
    }
}

extension BrowserModel {
    private static var outbox: URL { URL.temporaryDirectory.appending(path: "Shared Spaces", directoryHint: .isDirectory) }

    func send(_ share: PhoneShare?, as ending: String, _ text: (PhoneShare) -> String) {
        guard let share = canSend(share) else { return }
        // (What was sent before has long arrived.)
        try? FileManager.default.removeItem(at: Self.outbox)
        let file = Self.outbox.appending(path: "\(share.fileName).\(ending)")
        do {
            try FileManager.default.createDirectory(at: Self.outbox, withIntermediateDirectories: true)
            try Data(text(share).utf8).write(to: file)
        } catch { return say("That didn\u{2019}t work", detail: "This iPhone may be full.") }
        self.share(file)
    }

    func copyLinks(_ share: PhoneShare?) {
        guard let share = canSend(share) else { return }
        UIPasteboard.general.string = share.links
        if share.left == 0 { say(share.count == 1 ? "1 link copied" : "\(share.count) links copied") }
    }

    private func canSend(_ share: PhoneShare?) -> PhoneShare? {
        guard let share else { say("There are no web pages in it yet"); return nil }
        if share.left > 0 { say("Only the first \(share.count) links fit") }
        return share
    }

    // MARK: One from somebody else

    /// iOS brings a file: a copy of it, which goes once it is read.
    func opens(_ file: URL) {
        guard file.isFileURL else { return }
        Task {
            let isOurs = file.startAccessingSecurityScopedResource()
            let read = await Self.read(file)
            if isOurs { file.stopAccessingSecurityScopedResource() }
            if file.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: file) }
            guard firstRun?.run == nil else { return }
            switch read {
            case .success(let share): offer(share)
            case .failure(let why): say(why.words)
            }
        }
    }

    static func read(_ file: URL) async -> Result<PhoneShare, PhoneShare.Refusal> { await Task.detached { PhoneShare.read(file) }.value }

    /// Asks, once nothing else is in front.
    func offer(_ share: PhoneShare) {
        closePrivateThings { [self] in
            sheet = nil
            if screen == .search || screen == .menu || screen == .space { leaveSearch() }
            Task {
                for _ in 0..<20 where Self.isPresenting { try? await Task.sleep(for: .milliseconds(100)) }
                adding = share
            }
        }
    }

    func add(_ share: PhoneShare) {
        browser.change { $0.add(share) }
        showSelected()
        screen = .tabs
        if !share.isSpace { say("Added to \(sidebar.space.name)") }
    }

    /// What the box asks.
    func question(about share: PhoneShare) -> String {
        let what = share.isSpace ? "the Space " : share.isFolder ? "the folder " : "", name = share.isSpace || share.isFolder ? "\u{201C}\(share.name)\u{201D}" : "these tabs"
        return ["Add \(what)\(name) with \(share.count == 1 ? "1 link" : "\(share.count) links")?", share.skipped == 0 ? nil : share.skipped == 1 ? "1 more isn\u{2019}t a web address." : "\(share.skipped) more aren\u{2019}t web addresses."].compactMap { $0 }.joined(separator: " ")
    }
}
