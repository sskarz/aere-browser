//
//  PasswordCSV.swift
//  Aere Browser
//
//  (Security round 2026-12-10) Reading a passwords export (CSV) and planning its import. Everything here is pure and
//  `nonisolated`: the file is read once, off the main actor, and nothing is logged or copied.
//
//  Formats (columns found by header name, case- and space-insensitive, any order):
//    Safari         Title, URL, Username, Password, Notes, OTPAuth
//    Chrome / Edge / Brave   name, url, username, password, note
//    Firefox        "url","username","password","httpRealm","formActionOrigin","guid","timeCreated",…
//    1Password      Title, Url, Username, Password, OTPAuth, Favorite, Archived, Tags, Notes
//    Bitwarden      folder, favorite, type, name, notes, fields, reprompt, login_uri, login_username, login_password, login_totp
//  Address: url / website / origin / login_uri / "login uri" / "web site" / hostname; user name: username / login /
//  user / login_username / "user name" / email; password: password / login_password / pass. A file without an address
//  and a password column is not a passwords export. Names and notes are read past (Aere's store keeps neither).
//
//  Limits: 20 MB file, 50,000 rows (more is refused, never cut), UTF-8 (a BOM is fine) or UTF-16 with its BOM; a file
//  with NUL bytes or invalid UTF-8 is refused as not text. RFC 4180: quoted fields with "" escapes, commas and line
//  breaks inside quotes, CRLF / LF / CR line ends, ragged rows (missing columns read as empty).
//

import Foundation

nonisolated enum PasswordCSVError: Error, Equatable, Sendable {
    case unreadable
    case notAFile
    case tooLarge(Int)
    case notText
    case empty
    case notPasswordExport
    case tooManyRows
    case unterminatedQuote

    var message: String {
        switch self {
        case .unreadable: "Aere couldn't read that file."
        case .notAFile: "That isn't a file Aere can import."
        case let .tooLarge(bytes):
            "That file is too large to be a passwords export (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)); the limit is 20 MB)."
        case .notText: "That file isn't a text (CSV) file."
        case .empty: "That file is empty."
        case .notPasswordExport: "That file doesn't look like a passwords export: it needs a website and a password column."
        case .unterminatedQuote: "That file has a quoted value that never ends, so it can't be read safely. Nothing was imported."
        case .tooManyRows: "That file has more than \(PasswordCSV.maxRows.formatted()) rows, so nothing was imported."
        }
    }
}

nonisolated enum PasswordCSV {
    static let maxBytes = 20 * 1024 * 1024
    static let maxRows = 50_000

    /// Decodes the file's bytes: UTF-8 (BOM dropped), or UTF-16 with a BOM.
    static func decode(_ data: Data) throws -> String {
        if data.isEmpty { throw PasswordCSVError.empty }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: data, encoding: .utf16) else { throw PasswordCSVError.notText }
            if text.unicodeScalars.contains(where: { $0.value == 0 }) { throw PasswordCSVError.notText }
            return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        }
        if data.contains(0) { throw PasswordCSVError.notText }
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard let text = String(data: bytes, encoding: .utf8) else { throw PasswordCSVError.notText }
        return text
    }

    /// RFC 4180 rows (header included). Blank lines are dropped. Throws `tooManyRows` past `maxRows` data rows.
    static func rows(_ text: String) throws -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var fieldStarted = false
        var iterator = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar?

        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
            fieldStarted = false
        }
        func endRow() throws {
            endField()
            if !(row.count == 1 && row[0].isEmpty) {
                rows.append(row)
                if rows.count > maxRows + 1 { throw PasswordCSVError.tooManyRows }
            }
            row = []
        }

        while let scalar = pending ?? iterator.next() {
            pending = nil
            if inQuotes {
                if scalar == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" { field.append("\"") } else { inQuotes = false; pending = next }
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"" where !fieldStarted:
                inQuotes = true
                fieldStarted = true
            case ",":
                endField()
            case "\r":
                if let next = iterator.next(), next != "\n" { pending = next }
                try endRow()
            case "\n":
                try endRow()
            default:
                field.append(scalar)
                fieldStarted = true
            }
        }
        // A quote that never closes would swallow every later row into one field: refuse the file, never cut it.
        if inQuotes { throw PasswordCSVError.unterminatedQuote }
        if !field.isEmpty || !row.isEmpty || fieldStarted { try endRow() }
        return rows
    }

    enum Column: Sendable { case url, username, password, type }

    static let headerNames: [String: Column] = [
        "url": .url, "website": .url, "web site": .url, "origin": .url, "login_uri": .url, "login uri": .url,
        "loginuri": .url, "hostname": .url, "login url": .url, "web address": .url, "address": .url,
        "username": .username, "user name": .username, "login": .username, "user": .username, "login_username": .username,
        "login username": .username, "email": .username, "e-mail": .username, "login name": .username,
        "password": .password, "login_password": .password, "login password": .password, "pass": .password,
        "type": .type,
    ]

    /// Column index per kind from the header row (the first match of each wins).
    static func columns(of header: [String]) -> [Column: Int] {
        var found: [Column: Int] = [:]
        for (index, name) in header.enumerated() {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let column = headerNames[key], found[column] == nil { found[column] = index }
        }
        return found
    }

    /// One login read from a data row.
    struct Entry: Sendable, Equatable {
        var row: Int
        var url: String
        var username: String
        var password: String
        var type: String
    }

    /// The file's logins (header detected), or an error.
    static func entries(of data: Data) throws -> [Entry] {
        let rows = try rows(decode(data))
        guard let header = rows.first else { throw PasswordCSVError.empty }
        let columns = columns(of: header)
        guard let urlColumn = columns[.url], let passwordColumn = columns[.password] else {
            throw PasswordCSVError.notPasswordExport
        }
        func value(_ row: [String], _ index: Int?) -> String {
            guard let index, index < row.count else { return "" }
            return row[index]
        }
        return rows.dropFirst().enumerated().map { offset, row in
            Entry(row: offset + 2, url: value(row, urlColumn), username: value(row, columns[.username]),
                  password: value(row, passwordColumn), type: value(row, columns[.type]))
        }
    }
}

// MARK: - The plan

nonisolated enum PasswordImportSkip: String, Sendable, CaseIterable {
    case badAddress, notWebsite, insecure, noPassword, tooLong, duplicate, notALogin

    var title: String {
        switch self {
        case .badAddress: "address not readable"
        case .notWebsite: "not a website address"
        case .insecure: "plain http site"
        case .noPassword: "no password"
        case .tooLong: "too long"
        case .duplicate: "repeated in the file"
        case .notALogin: "not a login"
        }
    }
}

nonisolated struct PasswordImportItem: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    enum Status: Sendable, Equatable { case new, same, conflict }
    var origin: String
    var username: String
    fileprivate(set) var password: String
    var status: Status
    var id: String { PasswordPolicy.key(origin: origin, username: username) }
    var host: String { PasswordPolicy.displayHost(ofOrigin: origin) }

    var description: String { "PasswordImportItem(\(origin), user: \(username), \(status), password: <redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror {
        Mirror(self, children: ["origin": origin, "username": username, "status": status, "password": "<redacted>"])
    }
}

nonisolated struct PasswordImportPlan: Sendable, Equatable {
    /// What an export's address gives: a login origin, or why the row is skipped.
    enum AddressOutcome: Sendable, Equatable {
        case origin(String)
        case skipped(PasswordImportSkip)
    }

    var items: [PasswordImportItem] = []
    var skipped: [PasswordImportSkip: Int] = [:]

    var newCount: Int { items.filter { $0.status == .new }.count }
    var sameCount: Int { items.filter { $0.status == .same }.count }
    var conflicts: [PasswordImportItem] { items.filter { $0.status == .conflict } }
    var skippedCount: Int { skipped.values.reduce(0, +) }

    /// "new=3,same=1,conflict=1,skipped=2" (the counts label's accessibility value).
    var countsValue: String { "new=\(newCount),same=\(sameCount),conflict=\(conflicts.count),skipped=\(skippedCount)" }

    /// The origin of an export's address: http(s) only; a bare host ("example.com") is read as https. Bitwarden can
    /// hold several addresses in one field: the first counts.
    static func origin(ofAddress raw: String) -> AddressOutcome {
        let first = raw.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        guard !first.isEmpty else { return .skipped(.badAddress) }
        var text = first
        if !text.contains("://") {
            if let colon = text.firstIndex(of: ":") {
                // "javascript:…", "data:…", "mailto:…" are not websites; "example.com:8443/login" is a host and a port.
                let scheme = text[..<colon].lowercased()
                let rest = text[text.index(after: colon)...]
                let port = rest.prefix { $0 != "/" }
                if notWebsiteSchemes.contains(scheme) || port.isEmpty || !port.allSatisfy(\.isNumber) {
                    return .skipped(.notWebsite)
                }
            }
            text = "https://" + text
        }
        // A backslash or a user name in the address is refused: URL and WebKit can read "https://a.example\\@b.example"
        // as different hosts, so the login could land on a site the file's row doesn't seem to name (#1296).
        guard !text.contains(where: { $0.isWhitespace || $0 == "\\" }), let url = URL(string: text),
              let scheme = url.scheme?.lowercased() else { return .skipped(.badAddress) }
        guard scheme == "http" || scheme == "https" else { return .skipped(.notWebsite) }
        guard url.user == nil, url.password == nil else { return .skipped(.badAddress) }
        guard let origin = PasswordPolicy.origin(of: url) else { return .skipped(.badAddress) }
        guard PasswordPolicy.allowsPasswords(origin: origin) else { return .skipped(.insecure) }
        return .origin(origin)
    }

    static let notWebsiteSchemes: Set<String> = ["javascript", "data", "file", "vbscript", "blob", "about", "mailto",
                                                  "chrome", "edge", "android", "ftp", "ws", "wss"]

    /// Plans `entries` against what is saved: `saved` maps login ids to their current passwords.
    static func make(entries: [PasswordCSV.Entry], saved: [String: String]) -> PasswordImportPlan {
        var plan = PasswordImportPlan()
        var seen = Set<String>()
        for entry in entries {
            let type = entry.type.trimmingCharacters(in: .whitespaces).lowercased()
            if !type.isEmpty, type != "login", type != "1" {
                plan.skipped[.notALogin, default: 0] += 1
                continue
            }
            let origin: String
            switch Self.origin(ofAddress: entry.url) {
            case let .origin(value): origin = value
            case let .skipped(reason):
                plan.skipped[reason, default: 0] += 1
                continue
            }
            guard !entry.password.isEmpty else {
                plan.skipped[.noPassword, default: 0] += 1
                continue
            }
            guard entry.password.count <= PasswordPolicy.maxPasswordLength,
                  let username = PasswordPolicy.cleanUsername(entry.username) else {
                plan.skipped[.tooLong, default: 0] += 1
                continue
            }
            let id = PasswordPolicy.key(origin: origin, username: username)
            guard seen.insert(id).inserted else {
                plan.skipped[.duplicate, default: 0] += 1
                continue
            }
            let status: PasswordImportItem.Status = saved[id].map { $0 == entry.password ? .same : .conflict } ?? .new
            plan.items.append(PasswordImportItem(origin: origin, username: username, password: entry.password, status: status))
        }
        return plan
    }

    /// "Skipped: 2 not a website address, 1 no password" (empty when nothing was skipped).
    var skippedText: String {
        let parts = PasswordImportSkip.allCases.compactMap { reason in skipped[reason].map { "\($0) \(reason.title)" } }
        return parts.isEmpty ? "" : "Skipped: " + parts.joined(separator: ", ")
    }
}
