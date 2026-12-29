//
//  RemoteFolderLook.swift
//  AereAgentKit
//
//  (Your Machines, simpler, 2026-12-23) The folders of a machine for the person on another one, who picks one for a project or a chat
//  (`RemoteRequest.folders`). Folders only, never files; hidden ones and app bundles are left out.
//

import Foundation

nonisolated public enum RemoteFolderLook {
    /// `path`: nil: the home folder, with `recent` in front. "~/code" and "code" are in the home folder.
    public static func list(_ path: String?, home: String, recent: [String] = []) -> RemoteFolders {
        let manager = FileManager.default
        let place = path.map { whole($0, home: home) } ?? home
        func folder(_ path: String) -> RemoteFolders.Folder {
            let git = path + "/.git"
            return .init(path: path, name: path == home ? "Home" : (path as NSString).lastPathComponent, isGit: manager.fileExists(atPath: git) ? true : nil)
        }
        var out = RemoteFolders(path: place, parent: place == "/" ? nil : (place as NSString).deletingLastPathComponent, folders: [])
        if path == nil {
            var seen = Set<String>()
            out.recent = recent.filter { isFolder($0) && seen.insert($0).inserted }.prefix(8).map(folder)
        }
        guard isFolder(place) else {
            out.problem = "There is no folder \(short(place, home: home)) there."
            return out
        }
        let names: [String]
        do { names = try manager.contentsOfDirectory(atPath: place) } catch {
            out.problem = "\(short(place, home: home)) can\u{2019}t be looked into there."
            return out
        }
        let found = names.filter { !$0.hasPrefix(".") && !packages.contains(($0 as NSString).pathExtension.lowercased()) && !(place == home && $0 == "Library") }
            .map { (place == "/" ? "" : place) + "/" + $0 }.filter(isFolder)
            .sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
        out.folders = found.prefix(RemoteFolders.maxFolders).map(folder)
        if found.count > RemoteFolders.maxFolders { out.isCut = true }
        return out
    }

    private static let packages: Set = ["app", "bundle", "framework", "photoslibrary", "musiclibrary", "tvlibrary", "xcodeproj", "xcworkspace"]

    /// Whether `path` is one of those a phone is shown (`list`, without going up): in the home folder, wherever links in it lead, nothing
    /// hidden, no app's own. Or one that was used on this machine already.
    public static func isOffered(_ path: String, home: String, recent: [String]) -> Bool {
        let place = whole(path, home: home)
        if recent.contains(place) { return true }
        func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        let inside = real(home) + "/", there = real(place)
        guard there.hasPrefix(inside) else { return false }
        let names = there.dropFirst(inside.count).split(separator: "/")
        return !names.isEmpty && names.first?.lowercased() != "library" && !names.contains { $0.hasPrefix(".") || packages.contains((String($0) as NSString).pathExtension.lowercased()) }
    }

    /// Whether a phone may have a folder made there: in the home folder or one in it that it is shown, and one it would be shown itself.
    public static func mayMake(_ path: String, home: String) -> Bool {
        let place = whole(path, home: home) as NSString, parent = place.deletingLastPathComponent, name = place.lastPathComponent
        guard !name.hasPrefix("."), !packages.contains((name as NSString).pathExtension.lowercased()),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else { return false }
        return parent == whole("~", home: home) || isOffered(parent, home: home, recent: [])
    }

    /// Makes one new folder inside one that is there. Nil: done.
    public static func make(_ path: String, home: String) -> String? {
        let place = whole(path, home: home), name = (place as NSString).lastPathComponent
        guard isFolder((place as NSString).deletingLastPathComponent) else { return "The folder it goes into isn\u{2019}t there any more." }
        guard !name.isEmpty, name != "/", name.utf8.count <= 200, !name.hasPrefix(".") else { return "A folder can\u{2019}t have that name." }
        guard !FileManager.default.fileExists(atPath: place) else { return "There is already something called \(name)." }
        do { try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: false) } catch { return "\(name) couldn\u{2019}t be made there." }
        return nil
    }

    public static func whole(_ typed: String, home: String) -> String {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "~" { text = home } else if text.hasPrefix("~/") { text = home + text.dropFirst(1) }
        if !text.hasPrefix("/") { text = home + "/" + text }
        return URL(fileURLWithPath: text).standardizedFileURL.path
    }

    /// "~/code/app".
    public static func short(_ path: String, home: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func isFolder(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }
}
