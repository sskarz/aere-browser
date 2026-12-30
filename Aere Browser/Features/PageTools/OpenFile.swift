//
//  OpenFile.swift
//  Aere Browser
//
//  (Basics, 2026-12-29) File ▸ Open File… (⌘O): files from this Mac in tabs. What a page can show, for the panel and for a file
//  dropped on a page. Files other apps hand over keep their own, shorter list (`AereAppController.isOpenableLocalFile`).
//

import AppKit
import UniformTypeIdentifiers

nonisolated enum LocalFiles {
    /// What WebKit shows in a page by itself. Anything else would be "downloaded" from the Mac to the Mac.
    static let extensions: Set<String> = [
        "html", "htm", "shtml", "xhtml", "xht", "webarchive", "svg", "pdf", "txt", "text", "json", "xml",
        "png", "jpg", "jpeg", "gif", "webp", "heic", "avif", "bmp", "tif", "tiff", "ico",
        "mp4", "m4v", "mov", "mp3", "m4a", "wav", "aac",
    ]

    static func canShow(_ url: URL) -> Bool {
        guard url.isFileURL, extensions.contains(url.pathExtension.lowercased()) else { return false }
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
        return values?.isRegularFile == true && values?.isReadable == true
    }

    static var contentTypes: [UTType] {
        var types: [UTType] = []
        for type in extensions.sorted().compactMap({ UTType(filenameExtension: $0) }) where !types.contains(type) { types.append(type) }
        return types
    }
}

extension BrowserWindowController {
    /// Tests answer the panel here.
    static var openFileResponder: (() -> [URL])?

    func openFile() {
        // (Learn Aere) The practice window opens nothing of the person's.
        guard !workspace.isPractice else { return AereSound.beep() }
        if let respond = Self.openFileResponder { return openFiles(respond()) }
        guard !AereLaunchOptions.current.isNonIntrusiveTesting, let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = LocalFiles.contentTypes
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.openFiles(panel.urls) }
        }
    }

    private func openFiles(_ files: [URL]) {
        for file in files where LocalFiles.canShow(file) { openTab(url: file) }
    }
}
