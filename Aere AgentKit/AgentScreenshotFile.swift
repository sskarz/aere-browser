//
//  AgentScreenshotFile.swift
//  AereAgentKit
//
//  (Security audit SEC-G6) Where `aere screenshot --out <path>` (and a script's `--out=`) may write its PNG. The path
//  must end in ".png"; a symbolic or hard link there is refused (the last path part is never followed; folders above it are), and so is anything that isn't a regular file
//  (a folder, a pipe, a device). A new file is created exclusively; an existing regular .png file is replaced. The
//  checks are made again on the file that was opened, so a name swapped in between can't redirect the write.
//  The default name (`aere-screenshot-N.png` in the current folder) is chosen by the helper and written as before.
//

import Darwin
import Foundation

nonisolated public enum AgentScreenshotFile {
    /// Why `path` can't take a screenshot, or nil when it can (it ends in .png and is nothing yet, or a regular file).
    public static func refusal(forOutPath path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard !path.isEmpty, name.lowercased().hasSuffix(".png"), name.count > ".png".count else {
            return "the file name must end in .png."
        }
        var facts = stat()
        guard lstat(path, &facts) == 0 else {
            return errno == ENOENT ? nil : "Aere couldn't check it (\(String(cString: strerror(errno))))."
        }
        switch facts.st_mode & S_IFMT {
        case S_IFREG: return facts.st_nlink == 1 ? nil : "it is linked to another file, which Aere never writes through."
        case S_IFLNK: return "it is a symbolic link, which Aere never writes through."
        default: return "something that isn't a PNG file is already there."
        }
    }

    /// Writes `png` to `path` after `refusal(forOutPath:)`; throws with the reason otherwise.
    public static func write(_ png: Data, toOutPath path: String) throws {
        if let reason = refusal(forOutPath: path) { throw Refusal(message: reason) }
        // A new file: created here, never through a link. Otherwise the regular .png already there (checked again on
        // the opened file, since the name may have changed meanwhile), emptied only once it is known to be one.
        var descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        if descriptor < 0, errno == EEXIST {
            descriptor = open(path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if descriptor >= 0 {
                var facts = stat()
                guard fstat(descriptor, &facts) == 0, facts.st_mode & S_IFMT == S_IFREG, facts.st_nlink == 1 else {
                    close(descriptor)
                    throw Refusal(message: "something that isn't a PNG file is already there.")
                }
                guard ftruncate(descriptor, 0) == 0 else {
                    let reason = String(cString: strerror(errno))
                    close(descriptor)
                    throw Refusal(message: reason)
                }
            }
        }
        guard descriptor >= 0 else {
            throw Refusal(message: errno == ELOOP ? "it is a symbolic link, which Aere never writes through."
                                                  : String(cString: strerror(errno)))
        }
        defer { close(descriptor) }
        var offset = 0
        try png.withUnsafeBytes { buffer in
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Refusal(message: String(cString: strerror(errno)))
                }
                offset += written
            }
        }
    }

    public struct Refusal: Error, LocalizedError, Sendable, Equatable {
        public var message: String
        public init(message: String) { self.message = message }
        public var errorDescription: String? { message }
    }
}
