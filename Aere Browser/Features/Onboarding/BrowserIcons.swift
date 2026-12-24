//
//  BrowserIcons.swift
//  Aere Browser
//
//  (Importers) The icon of a browser in the import list. An installed app's own icon is used when the app
//  can be found under any of its bundle identifiers (`BrowserKind.bundleIdentifiers`: stable channel first,
//  then Beta / Dev / Canary / Nightly / Developer Edition / GX). Otherwise (the browser's data is still on
//  disk but the app is gone, or never was) a neutral Scribble icon is drawn: the browser's initial in New York
//  italic inside a hand-drawn box with a checker shadow. Aere never bundles or draws another company's logo.
//  Only browsers whose app is installed are offered (`ImportSources.requiresInstalledApp`), and Arc after its app was
//  deleted (`BrowserKind.offeredWithoutApp`), so in the app the fallback is Arc's then, or a safety net for an icon that
//  cannot be read; tests use it for fixture homes.
//

import AppKit
import Foundation

enum BrowserIconSource: String {
    case app, fallback
}

enum BrowserFallbackIcon {
    /// Draws the fallback icon into `rect` (a square). Seeded per browser so each box wobbles differently.
    static func draw(_ ctx: CGContext, kind: BrowserKind, in rect: CGRect, dark: Bool) {
        let seed = AereTheme.seed(for: "icon." + kind.rawValue)
        let box = rect.insetBy(dx: 1, dy: 1)
        ScribbleCardPainter.drawCard(ctx, rect: CGRect(x: box.minX, y: box.minY, width: box.width - 3, height: box.height - 3),
                                     seed: seed, dark: dark, radius: 8, offset: 3, face: .paper,
                                     lineWidth: AereTheme.line, wobble: 0.5)
        let letter = String(kind.displayName.prefix(1)).uppercased() as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsTitleFont(size: 22),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ]
        let size = letter.size(withAttributes: attributes)
        letter.draw(at: CGPoint(x: box.minX + (box.width - 3 - size.width) / 2, y: box.minY + (box.height - 3 - size.height) / 2),
                    withAttributes: attributes)
    }
}

/// Apps in the Applications folders by bundle identifier: a second way to find an installed browser when Launch
/// Services doesn't know it yet (just copied in, never opened). Scanned on each detection (off the main thread):
/// `/Applications` and `~/Applications`, plus one folder level below them (a vendor or Setapp folder). Only each
/// app's `Info.plist` is read.
nonisolated enum InstalledApps {
    static func inApplicationsFolders() -> [String: URL] {
        scan([
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Applications", isDirectory: true),
        ])
    }

    /// A Launch Services answer is used only when the app is really there: not a stale entry, not in the Trash and
    /// not on a mounted disk image (an installer that was never copied in). (IMP-1) Only a read-only volume counts as
    /// one: a browser kept on a second or external drive (`/Volumes/Apps/Applications/…`) is installed.
    static func usable(_ url: URL?, isReadOnlyVolume: (String) -> Bool = InstalledApps.isOnReadOnlyVolume) -> URL? {
        guard let url else { return nil }
        let path = url.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path), !path.contains("/.Trash/"), !isReadOnlyVolume(path)
        else { return nil }
        return url
    }

    /// `/Volumes/<name>/…` on a read-only volume (a mounted disk image).
    static func isOnReadOnlyVolume(_ path: String) -> Bool {
        guard let root = AgentConnectPlacement.volumeRoot(path) else { return false }
        let values = try? URL(fileURLWithPath: root, isDirectory: true).resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly == true
    }

    static func scan(_ roots: [URL], depth: Int = 1) -> [String: URL] {
        let fm = FileManager.default
        var found: [String: URL] = [:]
        func visit(_ folder: URL, _ level: Int) {
            guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles]) else { return }
            for entry in entries {
                if entry.pathExtension == "app" {
                    let plist = entry.appendingPathComponent("Contents/Info.plist")
                    if let info = NSDictionary(contentsOf: plist), let id = info["CFBundleIdentifier"] as? String,
                       found[id] == nil {
                        found[id] = entry
                    }
                } else if level < depth,
                          (try? entry.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    visit(entry, level + 1)
                }
            }
        }
        for root in roots { visit(root, 0) }
        return found
    }
}
