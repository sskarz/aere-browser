//
//  ExtensionPackage.swift
//  Aere Browser
//
//  (M6, F4.4) Turns what the user picked — an unpacked extension folder, a .zip or a .crx — into an unpacked
//  folder under `<storage root>/Extensions/` (Application Support, or the isolated test root under tests) and
//  checks its manifest. Everything here is file work and runs off the main actor (`nonisolated`); the caller
//  hops to a detached task. Nothing in the extension is executed here. Archives are unpacked by `SafeZip`
//  (M7): no entry may land outside the new folder, symbolic links are refused, and sizes are capped.
//
//  .crx: Chrome's CRX3 container is "Cr24", a little-endian version (3), a little-endian header length, the
//  (protobuf) header, then an ordinary zip. (M15b) Its signatures are verified before anything is unpacked
//  (`CRXVerifier`): unsigned, tampered or mis-signed files and CRX2 are refused with a readable message. Anything
//  else is rejected with an error, never a crash.
//

import Foundation

nonisolated enum ExtensionPackageError: LocalizedError, Equatable {
    case unsupportedFile(String)
    case notCRX
    case unsupportedCRXVersion(UInt32)
    case truncatedCRX
    case unzipFailed(String)
    case missingManifest
    case invalidManifest(String)
    /// (M15b) Signature checks.
    case crx2NotAccepted
    case unsignedCRX
    case badCRXSignature
    case malformedCRXHeader
    case crxIDMismatch(expected: String, found: String)
    case downgradeRejected(installed: String, package: String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFile(let name): "\(name) isn't an extension folder, .zip, .xpi or .crx file."
        case .notCRX: "This .crx file is damaged: it doesn't start with a CRX header."
        case .unsupportedCRXVersion(let version): "CRX version \(version) isn't supported (only CRX3)."
        case .truncatedCRX: "This .crx file is damaged: its header is cut short or isn't followed by a zip archive."
        case .unzipFailed(let reason): "The archive couldn't be unpacked: \(reason)"
        case .missingManifest: "There's no manifest.json in this extension."
        case .invalidManifest(let reason): "manifest.json is invalid: \(reason)"
        case .crx2NotAccepted: "This .crx file uses the old CRX2 format, which can't be verified. Use a CRX3 file, a .zip or a folder."
        case .unsignedCRX: "This .crx file isn't signed by its developer, so it can't be trusted. Use a signed .crx, a .zip or a folder."
        case .badCRXSignature: "This .crx file's signature doesn't match its contents: it was changed after it was signed."
        case .malformedCRXHeader: "This .crx file is damaged: its signature header can't be read."
        case .crxIDMismatch(let expected, let found):
            "The downloaded .crx is signed as extension \(found), not \(expected) that was asked for."
        case .downgradeRejected(let installed, let package):
            "The update package version (\(package)) isn't newer than the installed version (\(installed))."
        }
    }
}

nonisolated enum ExtensionPackage {
    /// (#931) Written by Aere next to manifest.json when the package was a .crx whose developer signature verified:
    /// the proven Chrome extension id. Any file of that name shipped inside a package is deleted before unpacking
    /// finishes, so a zip or folder can't claim an id it can't sign for.
    static let verifiedIDMarker = ".aere-verified-crx-id"

    struct ManifestMetadata: Sendable, Equatable {
        var name: String
        var version: String
        var updateURL: String? = nil
        var geckoID: String? = nil
        var sidePanelPath: String? = nil
    }

    struct Unpacked: Sendable, Equatable {
        /// The folder holding manifest.json, relative to the extensions root ("<uuid>" or "<uuid>/<sub>").
        var relativePath: String
        var name: String
        var version: String
        /// (M15b) The verified extension id of a .crx (nil for folders, zips and xpis).
        var crxID: String? = nil
        var geckoID: String? = nil
        var updateURL: String? = nil
        var sidePanelPath: String? = nil
    }

    /// Unpacks `source` into a new folder under `root`. On failure nothing is left behind. (M15b) A .crx must be
    /// validly signed, and with `expectedCRXID` (a store install) signed as that extension.
    static func install(from source: URL, into root: URL, expectedCRXID: String? = nil,
                        offscreenSupport: ExtensionManifestNormalizer.NativeOffscreenSupport = ExtensionManifestNormalizer.defaultNativeOffscreenSupport) throws -> Unpacked {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let folderName = UUID().uuidString
        let destination = root.appendingPathComponent(folderName, isDirectory: true)
        do {
            var crxID: String?
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
                throw ExtensionPackageError.unsupportedFile(source.lastPathComponent)
            }
            if isDirectory.boolValue {
                try fileManager.copyItem(at: source, to: destination)
                try rejectSymbolicLinks(in: destination)
            } else {
                switch source.pathExtension.lowercased() {
                case "zip", "xpi":
                    try unzip(source, to: destination)
                case "crx":
                    let verified = try CRXVerifier.verify(Data(contentsOf: source), expectedID: expectedCRXID)
                    crxID = verified.extensionID
                    let zip = verified.archive
                    let temporary = root.appendingPathComponent(".\(folderName).zip", isDirectory: false)
                    defer { try? fileManager.removeItem(at: temporary) }
                    try zip.write(to: temporary)
                    try unzip(temporary, to: destination)
                default:
                    throw ExtensionPackageError.unsupportedFile(source.lastPathComponent)
                }
            }
            let base = try manifestFolder(in: destination)
            let manifest = try parsedManifest(at: base.appendingPathComponent("manifest.json"))
            try ExtensionManifestNormalizer.normalize(
                folder: base,
                replaceExisting: true,
                offscreenSupport: offscreenSupport
            )
            try writeVerifiedID(crxID, in: base)
            let relative = base.standardizedFileURL.path == destination.standardizedFileURL.path
                ? folderName : "\(folderName)/\(base.lastPathComponent)"
            return Unpacked(relativePath: relative, name: manifest.name, version: manifest.version,
                            crxID: crxID, geckoID: manifest.geckoID, updateURL: manifest.updateURL,
                            sidePanelPath: manifest.sidePanelPath)
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    /// (#931) Replaces any shipped marker with Aere's own (only for a verified .crx).
    static func writeVerifiedID(_ crxID: String?, in folder: URL) throws {
        let marker = folder.appendingPathComponent(verifiedIDMarker, isDirectory: false)
        if FileManager.default.fileExists(atPath: marker.path) {
            try FileManager.default.removeItem(at: marker)
        }
        guard let crxID, ChromeWebStore.isExtensionID(crxID) else { return }
        try Data(crxID.utf8).write(to: marker, options: .atomic)
    }

    /// The verified Chrome id written at install, if any (nil when missing, unreadable or not an id).
    static func verifiedID(in folder: URL) -> String? {
        let marker = folder.appendingPathComponent(verifiedIDMarker, isDirectory: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: marker.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let data = try? Data(contentsOf: marker), data.count == 32,
              let text = String(data: data, encoding: .utf8), ChromeWebStore.isExtensionID(text) else { return nil }
        return text
    }

    /// Resolves `relativePath` inside `root`, returning nil if it escapes `root` via traversal, symlinks, or absolute paths.
    static func resolvedContainedFolder(relativePath: String, inside root: URL) -> URL? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\\"),
              !relativePath.contains("\0") else { return nil }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty,
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let standardizedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = standardizedRoot.appendingPathComponent(relativePath, isDirectory: true).standardizedFileURL
        guard candidate.path.hasPrefix(standardizedRoot.path + "/") else { return nil }
        if FileManager.default.fileExists(atPath: candidate.path) {
            let resolved = candidate.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(standardizedRoot.path + "/") else { return nil }
        }
        return candidate
    }

    /// Atomically swaps `stagedFolder` into `targetFolder`, rolling back from a sibling backup if moving fails.
    static func replaceDirectoryAtomically(from stagedFolder: URL, to targetFolder: URL) throws {
        let fileManager = FileManager.default
        let parent = targetFolder.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let hadExisting = fileManager.fileExists(atPath: targetFolder.path)
        let backup = parent.appendingPathComponent(".backup-\(UUID().uuidString)", isDirectory: true)
        if hadExisting {
            try fileManager.moveItem(at: targetFolder, to: backup)
        }
        do {
            try fileManager.moveItem(at: stagedFolder, to: targetFolder)
        } catch {
            if hadExisting, fileManager.fileExists(atPath: backup.path), !fileManager.fileExists(atPath: targetFolder.path) {
                try? fileManager.moveItem(at: backup, to: targetFolder)
            }
            throw error
        }
        if hadExisting {
            try? fileManager.removeItem(at: backup)
        }
    }

    /// Unpacks with `SafeZip` (M7): no paths outside `destination`, no symbolic links, size and entry limits,
    /// checksums. `ditto -x -k` was used before; it has no size limit, so a zip bomb filled the disk.
    static func unzip(_ archive: URL, to destination: URL) throws {
        do {
            try SafeZip.extract(archive, to: destination)
        } catch let failure as SafeZip.Failure {
            throw ExtensionPackageError.unzipFailed(failure.description)
        }
    }

    /// An unpacked folder must not contain symbolic links: WebKit would follow one out of the extension's
    /// folder (to ~/.ssh, say) when the extension asks for that resource.
    static func rejectSymbolicLinks(in folder: URL) throws {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return }
        for case let item as URL in enumerator {
            if (try? item.resourceValues(forKeys: Set(keys)).isSymbolicLink) == true {
                throw ExtensionPackageError.unzipFailed("“\(item.lastPathComponent)” is a symbolic link.")
            }
        }
    }

    /// The folder with manifest.json: the unpacked folder itself, or its only subfolder (archives made from a
    /// parent folder).
    static func manifestFolder(in folder: URL) throws -> URL {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) { return folder }
        let children = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                             options: [.skipsHiddenFiles])) ?? []
        let folders = children.filter { child in
            child.lastPathComponent != "__MACOSX"
                && (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        if folders.count == 1, fileManager.fileExists(atPath: folders[0].appendingPathComponent("manifest.json").path) {
            return folders[0]
        }
        throw ExtensionPackageError.missingManifest
    }

    /// Parses manifest.json including store/update/side-panel metadata.
    static func parsedManifest(at url: URL) throws -> ManifestMetadata {
        guard let data = try? Data(contentsOf: url) else { throw ExtensionPackageError.missingManifest }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ExtensionPackageError.invalidManifest("it isn't valid JSON.")
        }
        guard let manifest = object as? [String: Any] else {
            throw ExtensionPackageError.invalidManifest("it isn't a JSON object.")
        }
        guard let version = manifest["manifest_version"] as? Int, version == 2 || version == 3 else {
            throw ExtensionPackageError.invalidManifest("manifest_version must be 2 or 3.")
        }
        guard let name = manifest["name"] as? String, !name.isEmpty else {
            throw ExtensionPackageError.invalidManifest("it has no name.")
        }
        let geckoSettings = ((manifest["browser_specific_settings"] as? [String: Any])?["gecko"] as? [String: Any])
            ?? ((manifest["applications"] as? [String: Any])?["gecko"] as? [String: Any])
        let geckoID = ExtensionManifestNormalizer.nonEmptyTrimmed(geckoSettings?["id"] as? String)
        let rawUpdateURL = ExtensionManifestNormalizer.nonEmptyTrimmed(manifest["update_url"] as? String)
            ?? ExtensionManifestNormalizer.nonEmptyTrimmed(geckoSettings?["update_url"] as? String)
        let rawSidePanel = ExtensionManifestNormalizer.nonEmptyTrimmed((manifest["side_panel"] as? [String: Any])?["default_path"] as? String)
            ?? ExtensionManifestNormalizer.nonEmptyTrimmed((manifest["sidebar_action"] as? [String: Any])?["default_panel"] as? String)
        let sidePanelPath = ExtensionManifestNormalizer.sanitizedRelativePath(rawSidePanel)
        return ManifestMetadata(name: name, version: manifest["version"] as? String ?? "",
                                updateURL: rawUpdateURL, geckoID: geckoID, sidePanelPath: sidePanelPath)
    }
}
