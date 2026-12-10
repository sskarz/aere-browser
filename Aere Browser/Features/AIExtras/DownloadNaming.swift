//
//  DownloadNaming.swift
//  Aere Browser
//
//  (AI extras, Tidy Downloads) The deterministic part: is a download's name already readable, what name can the page
//  title or the address give it, and is a name (from here or from the model) safe and honest. Pure functions on
//  strings, no model, no disk. See docs/features/m16-ai-extras.md.
//
//  "Readable" (document of record): a name's base (without extension) is split into tokens at everything that is not
//  a letter or digit. Per token:
//    • camera / capture prefixes (img, dsc, dscn, dscf, pxl, mvi, vid, pic) and generic words (download, file, document,
//      untitled, image, photo, data, export, …) are NOT words;
//    • id-like: 5 or more digits only ("20261207"); letters and digits with 6+ characters that are all hex digits
//      ("f8a1c3e9"); 6+ characters of which 40 % or more are digits ("IMG20261207"); 8+ hex letters ("deadbeef"); or
//      24+ letters in one token (base64-ish);
//    • word: 3+ letters only, not id-like, not a prefix or generic word;
//    • neutral: everything else (short numbers such as 2026, 11, 07, and short letter-digit mixes such as "h264").
//  A base is readable when it has at least one word and at most one id-like token. "report", "invoice_83747382",
//  "Screenshot 2026-12-07 at 10.22.33" are readable; "f8a1c3e9", "IMG_20261207_8841", "download (3)" are not.
//

import Foundation

nonisolated enum DownloadNaming {
    static let maxBaseCharacters = 80
    static let maxTitleWords = 8
    static let maxTitleCharacters = 60

    private static let cameraPrefixes: Set<String> = ["img", "dsc", "dscn", "dscf", "pxl", "mvi", "vid", "pic"]
    private static let genericWords: Set<String> = [
        "download", "downloads", "file", "files", "document", "documents", "doc", "untitled", "unnamed", "attachment",
        "index", "data", "export", "output", "new", "copy", "image", "images", "photo", "photos", "picture", "pictures",
        "video", "audio", "unknown", "default", "temp", "tmp", "blob",
    ]
    private static let genericTitles: Set<String> = [
        "untitled", "new tab", "loading", "loading…", "loading...", "download", "downloads", "about:blank", "blank", "home",
        "index", "error", "404", "not found",
    ]

    // MARK: Names

    /// `(base, extension)` of a file name. `.tar.gz` style double extensions keep both parts in the extension.
    static func split(_ filename: String) -> (base: String, ext: String) {
        let ns = filename as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        if !ext.isEmpty, (base as NSString).pathExtension.lowercased() == "tar" {
            return ((base as NSString).deletingPathExtension, "tar." + ext)
        }
        return (base, ext)
    }

    static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in text {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func isHex(_ token: String) -> Bool {
        token.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    static func isIDLike(_ token: String) -> Bool {
        let digits = token.filter(\.isNumber).count
        let letters = token.filter(\.isLetter).count
        if letters == 0 { return token.count >= 5 }
        if digits == 0 { return (token.count >= 8 && isHex(token)) || token.count >= 24 }
        guard token.count >= 6 else { return false }
        return isHex(token) || Double(digits) / Double(token.count) >= 0.4
    }

    static func isWord(_ token: String) -> Bool {
        let lower = token.lowercased()
        return token.count >= 3 && token.allSatisfy(\.isLetter) && !isIDLike(token)
            && !cameraPrefixes.contains(lower) && !genericWords.contains(lower)
    }

    static func isReadable(base: String) -> Bool {
        let parts = tokens(base)
        return parts.contains(where: isWord) && parts.filter(isIDLike).count <= 1
    }

    // MARK: Inputs

    /// What the rules and the model get to see. Every field is untrusted text.
    struct Inputs: Equatable, Sendable {
        var originalName: String
        /// The registrable host label ("bank" for www.bank.example), nil for an address without one.
        var hostLabel: String?
        /// Words of the last path segments (no ids, no query).
        var pathPhrase: String
        var title: String?
    }

    static func inputs(originalName: String, sourceURL: URL?, pageTitle: String?) -> Inputs {
        let (host, phrase) = addressWords(sourceURL, originalBase: split(originalName).base)
        return Inputs(originalName: originalName, hostLabel: host, pathPhrase: phrase, title: pageTitle.map(limited))
    }

    /// Titles are cut to 200 characters before anything reads them.
    private static func limited(_ text: String) -> String { String(text.prefix(200)) }

    /// Host label and path words of an address. The query and the fragment are never read; segments with id-like
    /// tokens are dropped; the file's own last segment is skipped.
    static func addressWords(_ url: URL?, originalBase: String) -> (host: String?, phrase: String) {
        guard let url, let rawHost = url.host(percentEncoded: false)?.lowercased(), !rawHost.isEmpty else { return (nil, "") }
        let labels = rawHost.split(separator: ".").map(String.init)
        var host: String?
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
            host = nil  // an IPv4 address
        } else {
            host = labels.count >= 2 ? labels[labels.count - 2] : labels.first
        }
        if let h = host, !isWord(h) { host = nil }
        let originalTokens = Set(tokens(originalBase).map { $0.lowercased() })
        var segments: [String] = []
        for raw in url.path(percentEncoded: false).split(separator: "/").map(String.init) {
            let segment = (raw as NSString).deletingPathExtension.isEmpty ? raw : (raw as NSString).deletingPathExtension
            let parts = tokens(segment)
            guard !parts.isEmpty, !parts.contains(where: isIDLike) else { continue }
            if Set(parts.map { $0.lowercased() }) == originalTokens { continue }
            let numericOnly = parts.allSatisfy { $0.allSatisfy(\.isNumber) }
            segments.append(numericOnly ? parts.joined(separator: "-") : parts.joined(separator: " "))
        }
        let kept = Array(segments.suffix(2))
        return (host, kept.joined(separator: " "))
    }

    // MARK: Rules

    enum TitleVerdict: Equatable {
        case name(String)
        /// A usable title that is too long to be a file name: the model may shorten it.
        case tooLong
        case unusable
    }

    /// The characters a tidy name may hold: letters, numbers, marks, spaces and `- _ ' ( ) , &`.
    static func cleaned(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            let category = scalar.properties.generalCategory
            switch category {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber, .nonspacingMark, .spacingMark, .enclosingMark:
                result.unicodeScalars.append(scalar)
            case .spaceSeparator:
                result.append(" ")
            default:
                if "-_'(),&".unicodeScalars.contains(scalar) { result.unicodeScalars.append(scalar) }
                else if scalar == "\t" || scalar == "\n" { result.append(" ") }
            }
        }
        while result.contains("  ") { result = result.replacingOccurrences(of: "  ", with: " ") }
        let trimSet = CharacterSet(charactersIn: " -_,&'()")
        return result.trimmingCharacters(in: trimSet)
    }

    private static let titleSeparators = [" | ", " - ", " – ", " — ", " · ", " • ", " :: "]

    static func title(_ raw: String?, host: String?) -> TitleVerdict {
        guard let raw else { return .unusable }
        var segments = [raw]
        for separator in titleSeparators { segments = segments.flatMap { $0.components(separatedBy: separator) } }
        let candidates = segments.map(cleaned).filter { !$0.isEmpty }
        guard var chosen = candidates.first else { return .unusable }
        if tokens(chosen).filter(isWord).isEmpty, let longest = candidates.max(by: { $0.count < $1.count }) { chosen = longest }
        let lower = chosen.lowercased()
        guard tokens(chosen).contains(where: isWord), !genericTitles.contains(lower), lower != host else { return .unusable }
        if tokens(chosen).count > maxTitleWords || chosen.count > maxTitleCharacters { return .tooLong }
        return .name(chosen)
    }

    /// "Bank statements 2026-11" from host + path words; nil without a real word in the path.
    static func addressName(_ inputs: Inputs) -> String? {
        guard tokens(inputs.pathPhrase).contains(where: isWord) else { return nil }
        let text = [inputs.hostLabel, inputs.pathPhrase].compactMap { $0 }.joined(separator: " ")
        let name = cleaned(text)
        guard tokens(name).count >= 2 else { return nil }  // one word ("Tidy") is not a name
        return String(name.prefix(1).uppercased() + name.dropFirst()).prefix(maxBaseCharacters).description
    }

    enum Plan: Equatable {
        case keep
        case rules(String)
        case needsModel
        case none
    }

    /// What to do with a download called `inputs.originalName`.
    static func plan(_ inputs: Inputs) -> Plan {
        let (base, _) = split(inputs.originalName)
        if isReadable(base: base) { return .keep }
        let verdict = title(inputs.title, host: inputs.hostLabel)
        if case .name(let name) = verdict, let valid = validate(name, inputs: inputs) { return .rules(valid) }
        // A real title that is too long to be a file name is shortened by the model, not replaced by address scraps.
        if verdict == .tooLong { return .needsModel }
        if let name = addressName(inputs), let valid = validate(name, inputs: inputs) { return .rules(valid) }
        return inputs.pathPhrase.isEmpty ? .none : .needsModel
    }

    // MARK: Validation

    private static func stem(_ token: String) -> String {
        var t = token.lowercased()
        if t.count > 3, t.hasSuffix("s") { t.removeLast() }
        return t
    }

    /// The words a name may use: every token of the title, the address words and the original name, singular or plural.
    static func allowedWords(_ inputs: Inputs) -> Set<String> {
        var all = tokens(inputs.originalName) + tokens(inputs.pathPhrase)
        if let host = inputs.hostLabel { all.append(host) }
        if let title = inputs.title { all += tokens(title) }
        return Set(all.map(stem))
    }

    /// `candidate` as a base name (no extension), or nil: it must hold only allowed characters, 80 or fewer, at least one
    /// word, every token from the inputs (no invented words), readable, and different from the original.
    static func validate(_ candidate: String, inputs: Inputs) -> String? {
        var raw = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = split(inputs.originalName).ext
        if !ext.isEmpty, raw.lowercased().hasSuffix("." + ext.lowercased()) { raw = String(raw.dropLast(ext.count + 1)) }
        var name = cleaned(raw)
        if name.count > maxBaseCharacters {
            name = String(name.prefix(maxBaseCharacters))
            if let space = name.lastIndex(of: " ") { name = String(name[..<space]) }
            name = cleaned(name)
        }
        guard !name.isEmpty, isReadable(base: name) else { return nil }
        let allowed = allowedWords(inputs)
        guard tokens(name).allSatisfy({ allowed.contains(stem($0)) }) else { return nil }
        guard name.lowercased() != split(inputs.originalName).base.lowercased() else { return nil }
        return name
    }

    /// The final file name: the validated base plus the original extension, exactly as it was (none added to a name
    /// that had none).
    static func filename(base: String, originalName: String) -> String {
        let ext = split(originalName).ext
        // Whole bytes, not characters: 80 four-byte characters would not fit APFS's 255 bytes, and the sanitizer would
        // then cut from the END of the name, the extension first. The base gives way; the extension never does.
        var base = base
        let budget = max(1, maxFilenameBytes - (ext.isEmpty ? 0 : ext.utf8.count + 1))
        while base.utf8.count > budget, !base.isEmpty { base.removeLast() }
        base = base.trimmingCharacters(in: .whitespaces)
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    /// 255 UTF-8 bytes minus room for " (99)" that `DownloadCenter.uniqueDestination` may add.
    static let maxFilenameBytes = DownloadCenter.maxFilenameBytes - 12
}
