//
//  ProjectShellPlace.swift
//  Aere Browser
//
//  (2026-12-29) Which folder an agent's command runs in when the agent doesn't say (Claude Code): the chat's, as long as nothing
//  the agent ran could have taken its shell somewhere else. The rules for a project's commands go by it (`ProjectCoordinator.rule`).
//  Aere only reads the steps that the agent reports. What it can't read counts as having left.
//

import AereAgentKit
import Foundation

nonisolated struct ProjectShellPlace: Sendable {
    /// Once left, a shell counts as elsewhere for the rest of the chat.
    private(set) var hasLeft = false
    /// Steps that haven't ended and leave the folder, or don't say yet what they run.
    private var open: Set<String> = []
    /// The step read last: an agent sends the same one with every bit of its output.
    private var last: (id: String, kind: String, input: String?)?
    private static let maxOpen = 100
    /// A longer command isn't read (some agents send one again with every word they add).
    private static let maxRead = 16_000

    /// Whether the shell may be somewhere else than in the chat's folder. `id`: the step that is asked about, which hasn't run.
    func mayHaveLeft(besides id: String) -> Bool { hasLeft || open.contains { $0 != id } }

    /// A step of the agent's arrived or changed.
    mutating func note(_ call: AgentChatToolCall, folder: String?) {
        guard !hasLeft else { return }
        let input = call.input ?? call.detail
        if last?.id != call.id || last?.kind != call.kind || last?.input != input {
            last = (call.id, call.kind, input)
            // (An update that no longer says which step it is takes nothing back.)
            if Self.leaves(call, folder: folder) { open.insert(call.id) } else if call.kind == "execute" || call.isHelper { open.remove(call.id) }
        }
        if open.count > Self.maxOpen || !call.isOpen && open.contains(call.id) {
            hasLeft = true
            (open, last) = ([], nil)
        }
    }

    /// Whether the agent may stand somewhere else than in `folder` after this step.
    static func leaves(_ call: AgentChatToolCall, folder: String?) -> Bool {
        guard call.kind == "execute" else {
            // (Claude Code: EnterWorktree and ExitWorktree, and helpers in a folder of their own whose steps may not say whose they are.)
            if call.isHelper { return !worksHere(call) }
            return ["", "other", "think", "switch_mode"].contains(call.kind) && (call.title.lowercased().contains("worktree") || call.title.hasPrefix("Workflow"))
        }
        guard let input = call.input ?? call.detail, input.utf8.count <= maxRead, let data = input.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return true }
        let values = [object["command"], object["cmd"], object["CommandLine"]].compactMap { $0 }
        guard values.count == 1 else { return true }
        let value = values[0]
        guard let command = value as? String ?? (value as? [String])?.joined(separator: " ") else { return true }
        return leaves(command, folder: folder)
    }

    /// A helper that Claude Code itself comes with, in the same folder. (One of the person's own may always have another.)
    private static func worksHere(_ helper: AgentChatToolCall) -> Bool {
        guard let data = (helper.input ?? helper.detail)?.data(using: .utf8),
              let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any], input["isolation"] == nil else { return false }
        let kind = input["subagent_type"] as? String ?? "general-purpose"
        return ["general-purpose", "explore", "plan", "claude-code-guide", "statusline-setup"].contains(kind.lowercased())
    }

    // MARK: One command

    /// Whether a shell that stood in `folder` may stand somewhere else after `command`. A program doesn't move the shell it was
    /// started from: only what the shell does itself counts.
    static func leaves(_ command: String, folder: String?) -> Bool {
        // "cd /the/chats/folder && …" stays.
        if let folder, let start = start(of: command), trimmed(start.folder) == trimmed(folder) { return moves(start.rest) }
        return moves(command)
    }

    /// Whether `command` says itself where all of it runs, so that it doesn't matter where the shell is: "cd /a/folder && npm test".
    static func namesItsFolder(_ command: String) -> Bool {
        guard let start = start(of: command), !start.rest.isEmpty, !start.rest.contains("\\"), !moves(start.rest) else { return false }
        // Without the folder nothing may run: no `;`, `||`, `&` or new line after it.
        let rest = start.rest.replacingOccurrences(of: ">&", with: "", options: .literal).replacingOccurrences(of: "&&", with: "", options: .literal)
        return rest.range(of: "||", options: .literal) == nil && !rest.unicodeScalars.contains { ";&\n\r".unicodeScalars.contains($0) }
    }

    private static func trimmed(_ folder: String) -> Substring { folder.count > 1 && folder.hasSuffix("/") ? folder.dropLast() : folder[...] }

    /// The whole path that `command` goes to first, written out, if any (`cd /a/folder && ...`).
    static func startFolder(of command: String) -> String? { start(of: command)?.folder }

    /// The whole path that `command` goes to first, written out, and what follows its "&&".
    private static func start(of command: String) -> (folder: String, rest: String)? {
        let whole = NSRange(command.startIndex..., in: command)
        guard let found = goes.firstMatch(in: command, range: whole), let all = Range(found.range, in: command),
              let folder = (1...3).lazy.compactMap({ Range(found.range(at: $0), in: command) }).first else { return nil }
        return (String(command[folder]), String(command[all.upperBound...]))
    }

    private static let goes = try! NSRegularExpression(
        pattern: #"\A[ \t]*cd[ \t]+(?:"(/[^"$`\\!\r\n]*)"|'(/[^'\r\n]*)'|(/[A-Za-z0-9_./@%+,:-]*))[ \t]*(?:\z|&&(?!&))"#)

    /// Whether the shell itself may go somewhere in `command`. Only what is wholly understood says no (`ProjectShellReader`).
    static func moves(_ command: String, readsNotes: Bool = hasZsh) -> Bool {
        var reader = ProjectShellReader(command, readsNotes: readsNotes)
        return !reader.stays()
    }

    /// The old bash that comes with macOS reads a message in `"$(cat <<'EOF' … EOF )"` its own way.
    private static let hasZsh = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0).hasSuffix("/zsh") } ?? false
}

/// Reads one command line, as zsh and bash both read it, to tell that nothing in it moves the shell or gives a word another
/// meaning. It knows the everyday part of their language, and stops at anything else: that counts as moving.
private nonisolated struct ProjectShellReader {
    private struct Unclear: Error {}

    private struct Word {
        /// With U+0001 for what is filled in, and U+0002 after it if that can be many words. U+0003: a number is.
        var text = ""
        /// Letters as they stand, nothing quoted or filled in.
        var isPlain = true
        /// One word whatever is filled in: that stands in quotes.
        var isSolid = true
        /// `NAME=…`: the name.
        var sets: String?
    }

    private let all: [Unicode.Scalar]
    private let readsNotes: Bool
    private var at = 0
    /// In how many shells of their own (`( … )`, `$( … )`): those take no other along.
    private var depth = 0
    /// Texts (`<<EOF`) that start with the next line.
    private var texts: [(mark: [Unicode.Scalar], isQuoted: Bool)] = []

    init(_ command: String, readsNotes: Bool) {
        all = Array(command.unicodeScalars)
        self.readsNotes = readsNotes
    }

    mutating func stays() -> Bool {
        guard !all.contains(where: { $0.value < 32 && $0 != "\t" && $0 != "\n" || $0.value == 127 }) else { return false }
        do {
            try list()
            return texts.isEmpty
        } catch { return false }
    }

    // MARK: Names

    private static let goers: Set<String> = ["cd", "chdir", "pushd", "popd"]
    /// What the shells do themselves, except what is harmless, and names that many people have for something that goes somewhere.
    private static let movers: Set<String> = [
        ".", "source", "eval", "alias", "unalias", "builtin", "function", "trap", "setopt", "unsetopt", "shopt", "enable", "disable", "emulate", "exec",
        "autoload", "typeset", "declare", "local", "readonly", "private", "integer", "float", "functions", "unfunction", "hash", "unhash", "rehash",
        "zmodload", "zle", "zstyle", "zparseopts", "zregexparse", "zformat", "zcompile", "sched", "vared", "bind", "bindkey", "compadd", "compcall", "compctl",
        "compgen", "complete", "compopt", "compset", "caller", "coproc", "noglob", "nocorrect", "fc", "r", "history", "getln", "getopts", "let",
        "mapfile", "readarray", "dirs", "case", "esac", "select", "foreach", "end", "repeat", "always", "in", "log", "ttyctl", "limit", "unlimit", "suspend", "logout", "bye",
        "z", "zi", "j", "take", "zoxide", "autojump", "aliases",
    ]
    private static let prefixes: Set<String> = ["do", "then", "else", "elif", "if", "while", "until", "time", "!"]
    private static let settings: Set<String> = ["-e", "-u", "-x", "-o", "-ex", "-eu", "-eux", "-euo", "-exo", "-eo", "-euxo", "-uo", "+e", "+u", "+x", "+o",
                                                "pipefail", "errexit", "nounset", "xtrace"]

    /// A setting that changes how a shell reads or what it runs.
    private static func isSpecial(_ name: String) -> Bool {
        let name = name.lowercased()
        return ["alias", "function", "prompt", "nullcmd", "histchars", "command", "options", "opts", "posix", "dis_", "hack"].contains(where: name.contains)
            || name == "fpath" || name == "module_path" || name.hasPrefix("ps") || name.hasPrefix("bash")
    }

    /// Settings that are numbers: what one is given is worked out, and that can run something.
    private static let numbers: Set<String> = ["COLUMNS", "LINES", "SECONDS", "EPOCHSECONDS", "RANDOM", "SRANDOM", "LINENO", "SHLVL", "HISTSIZE", "SAVEHIST", "HISTCMD",
                                               "OPTIND", "TMOUT", "KEYTIMEOUT", "MAILCHECK", "LISTMAX", "TTYIDLE", "ERRNO", "UID", "EUID", "GID", "EGID",
                                               "FUNCNEST", "TRY_BLOCK_ERROR", "TRY_BLOCK_INTERRUPT"]

    private static func isNumberSetting(_ name: String) -> Bool { numbers.contains(name) }

    /// A number as it stands: nothing to work out.
    private static func isNumber(_ text: Substring) -> Bool {
        let digits = (text.hasPrefix("-") ? text.dropFirst() : text).unicodeScalars
        return !digits.isEmpty && digits.allSatisfy { isDigit($0) || $0 == "\u{3}" }
    }

    /// Whether `word`, a `NAME=…`, sets something that doesn't matter here.
    private static func isHarmless(_ word: Word, _ name: String) -> Bool {
        if isSpecial(name) { return false }
        let value = word.text.drop { $0 != "=" }.dropFirst()
        return !isNumberSetting(name) || value.isEmpty || isNumber(value)
    }

    private static func isName(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, isLetter(first) else { return false }
        return text.unicodeScalars.allSatisfy { isLetter($0) || isDigit($0) }
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool { scalar == "_" || scalar.isASCII && scalar.properties.isAlphabetic }
    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }

    // MARK: Commands

    private var next: Unicode.Scalar? { at < all.count ? all[at] : nil }
    private func after(_ count: Int = 1) -> Unicode.Scalar? { at + count < all.count ? all[at + count] : nil }

    /// Spaces, and lines that go on after a backslash that stands alone.
    private mutating func skipSpaces() {
        while let scalar = next {
            if scalar == " " || scalar == "\t" {
                at += 1
            } else if scalar == "\\", after() == "\n", at == 0 || " \t\n;&|".unicodeScalars.contains(all[at - 1]) {
                at += 2
            } else { return }
        }
    }

    /// Commands up to the end, or to the ")" of a shell of its own.
    private mutating func list() throws {
        while true {
            skipSpaces()
            guard let scalar = next else {
                if depth > 0 { throw Unclear() }
                return
            }
            switch scalar {
            case ")":
                guard depth > 0, texts.isEmpty else { throw Unclear() }
                at += 1
                return
            case "\n":
                at += 1
                try skipTexts()
            case "#": try skipNote()
            case ";", "|": at += 1
            case "&" where after() != ">": at += 1
            default: try command()
            }
        }
    }

    private mutating func skipNote() throws {
        if depth > 0, !readsNotes { throw Unclear() }
        while let scalar = next, scalar != "\n" { at += 1 }
    }

    private var isAtEnd: Bool {
        guard let next else { return true }
        return ");|\n".unicodeScalars.contains(next) || next == "&" && after() != ">"
    }

    /// `( … )` or `$( … )`, after its "(".
    private mutating func inner() throws {
        guard depth < 30, next != "\\" else { throw Unclear() }
        depth += 1
        try list()
        depth -= 1
    }

    private mutating func command() throws {
        var name: String?, arguments: [Word] = [], isClosed = false, isTest = false, isAfterCommand = false
        if next == "(" {
            at += 1
            guard next != "(" else { throw Unclear() }
            try inner()
            guard isAtEnd || next.map({ " \t<>&".unicodeScalars.contains($0) }) == true else { throw Unclear() }
            isClosed = true
        }
        while true {
            skipSpaces()
            if isAtEnd { break }
            if next == "#" {
                if isTest { throw Unclear() }
                try skipNote()
                continue
            }
            if next == "<", after() == "(" {
                guard name != nil, !isTest, !isClosed, texts.isEmpty else { throw Unclear() }
                at += 2
                try inner()
                guard isAtEnd || next == " " || next == "\t" else { throw Unclear() }
                arguments.append(Word(text: "\u{1}", isPlain: false))
                continue
            }
            if let next, "<>&".unicodeScalars.contains(next) {
                if isTest { throw Unclear() }
                try redirect()
                continue
            }
            let word = try word()
            // `2>file`.
            if word.isPlain, word.text.unicodeScalars.allSatisfy(Self.isDigit), next == "<" || next == ">", after() != "(" {
                if isTest { throw Unclear() }
                try redirect()
                continue
            }
            // (`{name[…]}>file` puts a number there.)
            if let next, next == "<" || next == ">", word.text.hasPrefix("{"), word.text.hasSuffix("}"), word.text.contains("[") { throw Unclear() }
            // (`1&>file` is read in two ways.)
            if word.isPlain, word.text.unicodeScalars.allSatisfy(Self.isDigit), next == "&" { throw Unclear() }
            if isClosed || word.isPlain && ["{", "}"].contains(word.text) { throw Unclear() }
            if name != nil {
                if isTest, word.isPlain, word.text == "]]" { (isTest, isClosed) = (false, true) }
                arguments.append(word)
                continue
            }
            if let set = word.sets {
                if !Self.isHarmless(word, set) { throw Unclear() }
                continue
            }
            if word.isPlain, Self.prefixes.contains(word.text) { continue }
            if word.isPlain, word.text == "command" {
                isAfterCommand = true
                continue
            }
            if isAfterCommand, word.isPlain, ["-v", "-V"].contains(word.text) {
                name = "which"
                continue
            }
            try check(name: word)
            name = word.text
            isTest = word.text == "[["
            isClosed = word.text == "done" || word.text == "fi"
        }
        if isTest { throw Unclear() }
        if let name { try check(arguments, of: name, isAfterCommand: isAfterCommand) }
    }

    /// The word that a command starts with. A path is a program, which can't move the shell.
    private func check(name word: Word) throws {
        let name = word.text, isPath = name.contains("/")
        guard word.isSolid, !name.hasPrefix("-"), !name.contains("\u{2}"), isPath || word.isPlain && !name.contains("~") else { throw Unclear() }
        if isPath { return }
        // (Also a person's own "..." or "mkcd".)
        if name.isEmpty || Self.movers.contains(name) || name.allSatisfy({ $0 == "." }) || depth == 0 && (Self.goers.contains(name) || name.contains("cd")) { throw Unclear() }
        if name.contains("="), name != "=" { throw Unclear() }
    }

    /// What the shell does itself, but only with some words after it does it change how it goes on.
    private func check(_ words: [Word], of name: String, isAfterCommand: Bool) throws {
        let isFine: Bool
        switch name {
        case "for":
            isFine = words.count > 1 && words[0].isPlain && Self.isName(words[0].text) && !Self.isSpecial(words[0].text) && !Self.isNumberSetting(words[0].text)
                && words[1].isPlain && words[1].text == "in"
        case "[", "[[", "test":
            isFine = Self.isFineTest(words, of: name)
        case "return", "shift", "break", "continue":
            isFine = words.allSatisfy { Self.isNumber($0.text[...]) }
        case "printf", "print", "echo", "wait":
            // (`{-v,x}` and `?v` are more than they look.)
            isFine = name == "echo" || (name != "printf" || Self.isFinePrintf(words)) && words.first.map { word in
                !word.text.hasPrefix("-") && !word.text.hasPrefix("\u{1}") && (word.isSolid || !word.text.contains { "*?[{^".contains($0) })
            } ?? true
        case "export":
            isFine = !isAfterCommand && words.allSatisfy { word in
                word.sets.map { Self.isHarmless(word, $0) } ?? (word.isPlain && Self.isName(word.text) && !Self.isSpecial(word.text))
            }
        case "read", "unset":
            isFine = words.allSatisfy { word in
                word.isPlain && !Self.isSpecial(word.text) && !Self.isNumberSetting(word.text) && word.text.unicodeScalars.allSatisfy { Self.isLetter($0) || Self.isDigit($0) || $0 == "-" || $0 == "." }
            }
        case "set":
            isFine = !words.isEmpty && words.allSatisfy { $0.isPlain && Self.settings.contains($0.text) }
        case "jobs":
            isFine = words.isEmpty
        default:
            isFine = true
        }
        if !isFine { throw Unclear() }
    }

    /// The words of `[ … ]`, `[[ … ]]` and `test …`: numbers and names have to stand there as they are.
    private static func isFineTest(_ all: [Word], of name: String) -> Bool {
        let isNew = name == "[["
        var words = all[...]
        if let last = words.last, last.isPlain, last.text == (isNew ? "]]" : name == "[" ? "]" : "") { words.removeLast() }
        func isNumber(_ index: Int) -> Bool { words.indices.contains(index) && Self.isNumber(words[index].text[...]) }
        for (index, word) in zip(words.indices, words) {
            let next = words.indices.contains(index + 1) ? words[index + 1] : nil
            switch word.text {
            // (`[` wants the number itself.)
            case "-eq", "-ne", "-lt", "-le", "-gt", "-ge":
                if isNew, !isNumber(index - 1) || !isNumber(index + 1) { return false }
            case "-t":
                if next != nil, !isNumber(index + 1) { return false }
            case "-v", "-R":
                if let next, !next.isPlain || !isName(next.text) { return false }
            default: break
            }
        }
        if isNew { return true }
        // Here a word that is filled in can be a sign itself, or many words.
        guard words.allSatisfy({ $0.isSolid && !$0.text.contains("\u{2}") || Self.isNumber($0.text[...]) }) else { return false }
        if !words.contains(where: { $0.text.unicodeScalars.contains("\u{1}") }) { return true }
        if let first = words.first, first.isPlain, first.text == "!" { words.removeFirst() }
        func isSign(_ word: Word?, _ signs: Set<String>) -> Bool { word.map { $0.isPlain && signs.contains($0.text) } ?? false }
        switch words.count {
        case 1: return true
        case 2: return isSign(words.first, ["-n", "-z", "-e", "-f", "-d", "-s", "-r", "-w", "-x", "-L", "-h", "-S", "-p"])
        case 3: return isSign(words.dropFirst().first, ["=", "==", "!=", "-eq", "-ne", "-lt", "-le", "-gt", "-ge", "-nt", "-ot", "-ef"])
        default: return false
        }
    }

    /// What `printf` is given for a number is worked out in zsh.
    private static func isFinePrintf(_ words: [Word]) -> Bool {
        guard let format = words.first else { return true }
        if words.dropFirst().allSatisfy({ isNumber($0.text[...]) }) { return true }
        let text = format.text.replacingOccurrences(of: "%%", with: "", options: .literal)
        if ["\u{1}", "\\u", "\\U"].contains(where: { text.contains($0) }) { return false }
        return !text.unicodeScalars.split(separator: "%", omittingEmptySubsequences: false).dropFirst().contains { part in
            part.first { !isDigit($0) && !"-+ #.'$lhjztLq".unicodeScalars.contains($0) }.map { "diouxXeEfFgGaA*\\".unicodeScalars.contains($0) } ?? false
        }
    }

    /// Where a command's words come from or go: `> file`, `2>&1`, `<<EOF`.
    private mutating func redirect() throws {
        if next == "&" { at += 1 }
        guard let sign = next, sign == "<" || sign == ">" else { throw Unclear() }
        at += 1
        var isText = false, isCopy = false
        if sign == "<", next == "<" {
            at += 1
            if next == "<" { at += 1 } else { isText = true }
        } else if let more = next, more == "&" || more == ">" || sign == ">" && more == "|" {
            isCopy = more == "&"
            at += 1
        }
        guard next != "\\", next != "(" else { throw Unclear() }
        skipSpaces()
        let word = try word()
        // (zsh's `>!`.)
        if word.isPlain, word.text == "!" { throw Unclear() }
        // (Right behind `>&-` bash reads on.)
        if isCopy {
            guard word.isPlain, word.text == "-" || word.text.unicodeScalars.allSatisfy(Self.isDigit), isAtEnd || next == " " || next == "\t" else { throw Unclear() }
        }
        guard isText else { return }
        guard !word.text.isEmpty, word.text.unicodeScalars.allSatisfy({ Self.isLetter($0) || Self.isDigit($0) }) else { throw Unclear() }
        texts.append((Array(word.text.unicodeScalars), !word.isPlain))
    }

    /// The texts that were announced in the line before.
    private mutating func skipTexts() throws {
        for text in texts {
            while true {
                guard at < all.count else { throw Unclear() }
                let end = all[at...].firstIndex(of: "\n") ?? all.count, line = all[at..<end]
                at = min(end + 1, all.count)
                if line.elementsEqual(text.mark) {
                    // (The line's own end still counts, for a comment that follows.)
                    break
                }
                if depth > 0, line.starts(with: text.mark + [")"]) || !readsNotes && line.contains(where: { "'\"()`\\".unicodeScalars.contains($0) }) { throw Unclear() }
                if !text.isQuoted { try checkFilled(line) }
            }
        }
        texts = []
    }

    /// A line of a text in which the shell fills in names: only those.
    private func checkFilled(_ line: ArraySlice<Unicode.Scalar>) throws {
        var index = line.startIndex
        while index < line.endIndex {
            let following = index + 1 < line.endIndex ? line[index + 1] : nil
            switch line[index] {
            case "`": throw Unclear()
            case "\\":
                guard following != nil else { throw Unclear() }
                index += 1
            case "$":
                if following == "{" {
                    guard let end = line[index...].firstIndex(of: "}"), Self.isName(String(String.UnicodeScalarView(line[(index + 2)..<end]))) else { throw Unclear() }
                    index = end
                }
                if let following, "([".unicodeScalars.contains(following) { throw Unclear() }
                if index + 1 < line.endIndex, line[index] == "}", line[index + 1] == "[" { throw Unclear() }
                if let following, Self.isLetter(following) {
                    let rest = line[(index + 1)...].drop { Self.isLetter($0) || Self.isDigit($0) }
                    if rest.first == "[" { throw Unclear() }
                }
            default: break
            }
            index += 1
        }
    }

    // MARK: Words

    private mutating func word() throws -> Word {
        var word = Word(), text = String.UnicodeScalarView(), isEmpty = true
        reading: while let scalar = next {
            switch scalar {
            case " ", "\t", "\n", ";", "&", "|", ")", "<", ">": break reading
            case "'":
                word.isPlain = false
                at += 1
                while let inside = next, inside != "'" { text.append(inside); at += 1; try checkLine(inside) }
                guard next == "'" else { throw Unclear() }
                at += 1
            case "\"":
                word.isPlain = false
                at += 1
                try quoted(&text)
            case "$":
                (word.isPlain, word.isSolid) = (false, false)
                at += 1
                try filled(&text, isQuoted: false)
            case "\\":
                guard let escaped = after(), escaped != "\n" else { throw Unclear() }
                (word.isPlain, word.isSolid) = (false, false)
                text.append(escaped)
                at += 2
            case "=":
                if word.isPlain, word.sets == nil {
                    var name = String(text)
                    if name.hasSuffix("+") { name.removeLast() }
                    if Self.isName(name) { word.sets = name }
                }
                text.append(scalar)
                at += 1
            case "*", "?", "[", "]", "{", "}", "^", "%", "#", "!":
                // ("!" only alone: zsh has signs with it.)
                if scalar == "!", !isEmpty || !(after().map { " \t".unicodeScalars.contains($0) } ?? false) { throw Unclear() }
                if !("[]".unicodeScalars.contains(scalar) || scalar == "!") { word.isSolid = false }
                text.append(scalar)
                at += 1
            default:
                guard Self.isLetter(scalar) || Self.isDigit(scalar) || "./:@,+-~".unicodeScalars.contains(scalar) else { throw Unclear() }
                text.append(scalar)
                at += 1
            }
            isEmpty = false
        }
        if isEmpty { throw Unclear() }
        word.text = String(text)
        // (Brackets in a name are a pattern, unless they are the whole of it.)
        if word.isPlain, word.text.contains("[") || word.text.contains("]"), !["[", "[[", "]", "]]"].contains(word.text) { word.isSolid = false }
        return word
    }

    /// A line can't end in quotes while a text waits for the next one.
    private func checkLine(_ scalar: Unicode.Scalar) throws { if scalar == "\n", !texts.isEmpty { throw Unclear() } }

    /// Up to the end of `"…"`.
    private mutating func quoted(_ text: inout String.UnicodeScalarView) throws {
        while let scalar = next {
            at += 1
            switch scalar {
            case "\"": return
            case "`": throw Unclear()
            case "\\":
                guard let escaped = next else { throw Unclear() }
                try checkLine(escaped)
                // (It stays before anything else, which matters to `printf`.)
                if !"$`\"\\\n".unicodeScalars.contains(escaped) { text.append("\\") }
                text.append(escaped)
                at += 1
            case "$": try filled(&text, isQuoted: true)
            default:
                try checkLine(scalar)
                text.append(scalar)
            }
        }
        throw Unclear()
    }

    /// What the shell fills in after a "$": a name, or what another command says.
    private mutating func filled(_ text: inout String.UnicodeScalarView, isQuoted: Bool) throws {
        guard let scalar = next else {
            text.append("$")
            return
        }
        let start = at
        if scalar == "(" {
            at += 1
            guard texts.isEmpty else { throw Unclear() }
            if next == "(" {
                at += 1
                while let sign = next, Self.isDigit(sign) || " +-*/%".unicodeScalars.contains(sign) { at += 1 }
                guard next == ")", after() == ")" else { throw Unclear() }
                at += 2
            } else {
                try inner()
            }
        } else if scalar == "{" {
            at += 1
            while let sign = next, sign != "}" {
                guard Self.isLetter(sign) || Self.isDigit(sign) || "[]@*:-./".unicodeScalars.contains(sign) else { throw Unclear() }
                at += 1
            }
            guard next == "}", isKnown(all[(start + 1)..<at]) else { throw Unclear() }
            at += 1
        } else if Self.isLetter(scalar) {
            while let sign = next, Self.isLetter(sign) || Self.isDigit(sign) { at += 1 }
            if next == "\\" { throw Unclear() }
        } else if Self.isDigit(scalar) || "?#@*!$-".unicodeScalars.contains(scalar) {
            at += 1
            if let next, Self.isLetter(next) || Self.isDigit(next) || "{$#?@*!\\".unicodeScalars.contains(next) { throw Unclear() }
            if "?#$".unicodeScalars.contains(scalar), next != "[" {
                text.append("\u{3}")
                return
            }
        } else {
            // Only the sign.
            guard (isQuoted ? " /.,|)%'\"\n" : " \t\n").unicodeScalars.contains(scalar) else { throw Unclear() }
            text.append("$")
            return
        }
        if next == "[" { throw Unclear() }
        text.append("\u{1}")
        // Many words, also in quotes.
        if all[start..<at].contains("@") { text.append("\u{2}") }
    }

    /// `NAME`, `NAME[0]`, `NAME[@]`, `NAME:-other`, `NAME-other`.
    private func isKnown(_ inside: ArraySlice<Unicode.Scalar>) -> Bool {
        var rest = inside.drop { Self.isLetter($0) || Self.isDigit($0) }
        guard Self.isName(String(String.UnicodeScalarView(inside[..<rest.startIndex]))) else { return false }
        if rest.first == "[" {
            guard let end = rest.firstIndex(of: "]") else { return false }
            let place = rest[(rest.startIndex + 1)..<end]
            guard !place.isEmpty, place.allSatisfy(Self.isDigit) || place.elementsEqual(["@" as Unicode.Scalar]) || place.elementsEqual(["*" as Unicode.Scalar]) else { return false }
            rest = rest[(end + 1)...]
        }
        if rest.isEmpty { return true }
        if rest.first == ":" { rest = rest.dropFirst() }
        return rest.first == "-" && !rest.contains(where: { "[]*@:".unicodeScalars.contains($0) })
    }
}
