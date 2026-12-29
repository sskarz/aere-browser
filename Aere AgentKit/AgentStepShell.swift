//
//  AgentStepShell.swift
//  AereAgentKit
//
//  A shell line in plain words: what its first command does ("Listing files", from `cd src && ls -la`), and what it deletes. Never
//  the line itself. (Aere Agents' Rust app reads them the same way: crates/aere-steps/src/shell.rs. Change both.)
//

import Foundation

nonisolated extension AgentStepWords {
    /// Aere's reading of a shell line: what its first command does (after `cd …`, `env`, assignments). One that deletes is said
    /// wherever it stands: "Listing files and deleting build".
    public static func command(_ line: String) -> Phrase {
        guard !line.isEmpty else { return Phrase(verb: verb("run"), rest: "a command", isVague: true) }
        let programs = programs(of: line), deleted = deleted(programs)
        if isAereCommand(shellCommand(line)) {
            var phrase = Phrase(verb: verb("use"), rest: "the browser")
            phrase.deletes = deleted
            return phrase
        }
        guard let first = programs.first else { return Phrase(verb: verb("run"), rest: "a command") }
        if first.deletes != nil { return Phrase(verb: verb("delete"), rest: deleted ?? "files") }
        var phrase = commandPhrase(first.name, first.args, writes: first.writes)
        phrase.deletes = deleted
        return phrase
    }

    /// What a line deletes, if it does.
    static func deletion(in line: String) -> String? { deleted(programs(of: line)) }

    private static func deleted(_ programs: [Program]) -> String? {
        let all = programs.compactMap(\.deletes)
        guard let one = all.first else { return nil }
        // (A name that the shell fills in says nothing.)
        guard all.count == 1, one.count == 1, !one[0].contains(where: { "$*?[{".contains($0) }) else { return "files" }
        return oneLine(lastPart(one[0]), limit: 40)
    }

    // MARK: The programs of a line

    /// A program that a line runs, wherever in it.
    private struct Program {
        var name: String
        var args: [String]
        /// The file that what it prints goes to.
        var writes: String?

        /// The names it deletes: none when only the program knows them. Nil: it deletes nothing.
        var deletes: [String]? {
            switch name {
            case "find", "fd":
                return args.indices.contains { args[$0] == "-delete" && !($0 > 0 && ["-name", "-iname"].contains(args[$0 - 1])) } ? [] : nil
            case "git":
                let rest = withoutFlags(args[...], valued: ["-C", "-c", "--git-dir", "--work-tree"])
                guard let sub = rest.first else { return nil }
                let args = rest.dropFirst()
                // (Those that only say what they would delete.)
                let isTrial = args.contains { ["--dry-run", "--cached"].contains($0) || $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("n") }
                return isTrial ? nil : sub == "clean" ? [] : sub == "rm" ? args.filter { !$0.hasPrefix("-") } : nil
            default:
                return ["rm", "rmdir", "trash", "unlink", "shred"].contains(name) ? args.filter { !$0.hasPrefix("-") } : nil
            }
        }
    }

    /// How deep a command is looked for in another one: `bash -c '…'`, `$(…)`, `find -exec …`.
    private static func programs(of line: String) -> [Program] {
        var line = String(line.trimmingPrefix(while: \.isWhitespace).prefix(4_096)).trimmingCharacters(in: .whitespacesAndNewlines)
        // (Some send it as code: `ls -la`.)
        if line.count > 1, line.hasPrefix("`"), line.hasSuffix("`"), !line.dropFirst().dropLast().contains("`") { line = String(line.dropFirst().dropLast()) }
        return programs(in: line, depth: 3)
    }

    private static func programs(in line: String, depth: Int) -> [Program] {
        ShellSplit.commands(of: line, depth: depth).flatMap { programs(of: $0.words[...], writes: $0.writes, depth: depth) }
    }

    /// The program of a command and those it runs itself. None of what only prepares others: `cd …`, `[ -f a ]`.
    private static func programs(of words: ArraySlice<String>, writes: String?, depth: Int) -> [Program] {
        let words = withoutPrefixes(words)
        guard let name = words.first.map(lastPart) else { return [] }
        let args = words.dropFirst()
        var inner: [Program] = []
        switch name {
        case "cd", "pushd", "popd", "export", "source", ".", "set", "[", "[[", "test", "true", ":": return []
        case "sh", "bash", "zsh":
            if depth > 0, let code = code(in: args) { return programs(in: code, depth: depth - 1) }
        case "find", "fd":
            let runs = ["-exec", "-execdir", "-ok", "-okdir", "-x", "-X", "--exec", "--exec-batch"]
            if depth > 0, let start = args.firstIndex(where: runs.contains) {
                inner = programs(of: args[(start + 1)...].prefix { $0 != ";" && $0 != "+" }, writes: nil, depth: depth - 1)
            }
        default: break
        }
        return [Program(name: name, args: Array(args), writes: writes)] + inner
    }

    /// The code that a shell is given to run: `-lc 'ls -la'`.
    private static func code(in args: ArraySlice<String>) -> String? {
        let hasCode = args.prefix { $0.hasPrefix("-") || $0.hasPrefix("+") }.contains { !$0.hasPrefix("--") && $0.contains("c") }
        return hasCode ? withoutFlags(args, valued: ["-o", "+o", "-O"]).first : nil
    }

    /// `words` from the program on: without `sudo -u me`, `A=1`, `then`.
    private static func withoutPrefixes(_ all: ArraySlice<String>) -> ArraySlice<String> {
        var words = all
        while let first = words.first {
            let rest = words.dropFirst()
            if first.contains("="), !first.hasPrefix("-") {
                words = rest
                continue
            }
            // Flags whose next word is theirs.
            let valued: Set<String>, name = lastPart(first)
            switch name {
            case "do", "then", "else", "elif", "if", "while", "until", "{", "!", "time", "nohup", "exec": valued = []
            case "command":
                if let next = rest.first, ["-v", "-V"].contains(next) { return words }
                valued = []
            case "sudo": valued = ["-u", "-g", "-h", "-p", "-C", "-T", "-U", "-D", "-R"]
            case "env": valued = ["-u", "-C", "-S"]
            case "nice": valued = ["-n"]
            case "timeout": valued = ["-s", "-k"]
            case "xargs": valued = ["-n", "-P", "-I", "-L", "-s", "-d", "-E", "-a"]
            default: return words
            }
            words = withoutFlags(rest, valued: valued)
            // (How long.)
            if name == "timeout" { words = words.dropFirst() }
        }
        return words
    }

    /// `all` from the first one on that is no flag, nor the value of one of `valued`.
    private static func withoutFlags(_ all: ArraySlice<String>, valued: Set<String>) -> ArraySlice<String> {
        var args = all
        while let flag = args.first, flag.hasPrefix("-") || flag.hasPrefix("+") {
            args = args.dropFirst(valued.contains(flag) ? 2 : 1)
            if flag == "--" { break }
        }
        return args
    }

    // MARK: What a program does

    private static func commandPhrase(_ program: String, _ args: [String], writes: String?) -> Phrase {
        // Plain words (no flags, nor the value of a flag that takes one: `git -C dir`, `rg -t swift`, `head -n 20`).
        let valued: Set<String>
        switch program {
        case "git": valued = ["-C", "-c"]
        case "rg", "grep", "egrep", "fgrep", "ag", "ack": valued = ["-t", "-T", "-g", "--type", "--glob", "-m", "-A", "-B", "-C"]
        case "head", "tail": valued = ["-n", "-c"]
        default: valued = []
        }
        var plain: [String] = []
        var skipNext = false
        for arg in args {
            if skipNext { skipNext = false; continue }
            if arg.hasPrefix("-") { skipNext = valued.contains(arg); continue }
            plain.append(arg)
        }
        let sub = plain.first ?? ""
        // A redirect writes a file (`cat > notes.md << 'EOF'`, `echo hi >> log.txt`).
        if let writes, ["cat", "echo", "printf"].contains(program) { return Phrase(verb: verb("write"), rest: lastPart(writes)) }
        if program == "tee", let path = plain.first { return Phrase(verb: verb("write"), rest: lastPart(path)) }
        func target(_ fallback: String) -> String { plain.last.map(lastPart) ?? fallback }
        switch program {
        case "ls", "tree", "eza", "exa": return Phrase(verb: verb("list"), rest: "files")
        case "cat", "head", "tail", "less", "more", "bat", "nl": return Phrase(verb: verb("read"), rest: target("a file"))
        case "rg" where args.contains("--files"): return Phrase(verb: verb("list"), rest: "files")
        case "grep", "rg", "ag", "ack", "egrep", "fgrep":
            return plain.first.map { Phrase(verb: verb("search"), link: "for", rest: "“\(oneLine($0, limit: 60))”") }
                ?? Phrase(verb: verb("search"), rest: "files")
        case "find", "fd", "mdfind", "locate": return Phrase(verb: verb("find"), rest: "files")
        case "mkdir": return Phrase(verb: verb("make"), rest: "a folder")
        case "cp", "rsync", "ditto": return Phrase(verb: verb("copy"), rest: "files")
        case "mv": return Phrase(verb: verb("move"), rest: "files")
        case "touch": return Phrase(verb: verb("create"), rest: target("a file"))
        case "curl", "wget", "http", "xh":
            let site = plain.lazy.compactMap(page).first?.split(separator: "/").first
            return Phrase(verb: verb("download"), rest: site.map { "from \($0)" } ?? "from the web")
        case "git":
            switch sub {
            case "status": return Phrase(verb: verb("check"), rest: "the changes")
            case "diff": return Phrase(verb: verb("look"), rest: "at the changes")
            case "log", "show", "blame": return Phrase(verb: verb("read"), rest: "the history")
            case "commit": return Phrase(verb: verb("save"), rest: "a commit")
            case "push": return Phrase(verb: verb("push"), rest: "changes")
            case "pull", "fetch": return Phrase(verb: verb("get"), rest: "the latest changes")
            case "clone": return Phrase(verb: verb("download"), rest: "a project")
            case "checkout", "switch": return Phrase(verb: verb("switch"), rest: "branches")
            case "add": return Phrase(verb: verb("stage"), rest: "changes")
            default: return Phrase(verb: verb("run"), rest: sub.isEmpty ? "git" : "git \(oneLine(sub, limit: 30))")
            }
        case "gh": return Phrase(verb: verb("use"), rest: "GitHub")
        case "npm", "pnpm", "yarn", "bun", "pip", "pip3", "brew", "cargo", "swift", "go", "gem", "uv", "poetry":
            if ["install", "i", "add", "ci", "sync"].contains(sub) { return Phrase(verb: verb("install"), rest: "packages") }
            if sub == "test" || args.contains(where: { $0 == "test" || $0.hasPrefix("test:") }) { return Phrase(verb: verb("run"), rest: "the tests") }
            if sub == "build" || args.contains("build") { return Phrase(verb: verb("build"), rest: "the project") }
            if sub == "run" || sub == "start" || sub == "dev" { return Phrase(verb: verb("run"), rest: "the project") }
            return Phrase(verb: verb("run"), rest: program)
        case "xcodebuild", "make", "cmake", "gradle", "ninja", "tsc", "swiftc", "clang", "gcc":
            return args.contains("test") ? Phrase(verb: verb("run"), rest: "the tests") : Phrase(verb: verb("build"), rest: "the project")
        case "pytest", "jest", "vitest", "rspec": return Phrase(verb: verb("run"), rest: "the tests")
        case "python", "python3", "node", "ruby", "perl", "bash", "sh", "zsh", "deno", "osascript":
            // (With `-c` the word is the code itself.)
            let isCode = args.prefix { $0.hasPrefix("-") }.contains { ["-c", "-e", "-lc"].contains($0) }
            if !isCode, let script = plain.first, script.contains(".") || script.contains("/") { return Phrase(verb: verb("run"), rest: lastPart(script)) }
            return Phrase(verb: verb("run"), rest: "a script")
        case "echo", "printf": return Phrase(verb: verb("print"), rest: "a message")
        case "pwd": return Phrase(verb: verb("check"), rest: "the current folder")
        case "whoami", "id": return Phrase(verb: verb("check"), rest: "the user name")
        case "hostname", "scutil", "uname", "sw_vers", "system_profiler": return Phrase(verb: verb("check"), rest: "this computer")
        case "df": return Phrase(verb: verb("check"), rest: "free disk space")
        case "du": return Phrase(verb: verb("check"), rest: "folder sizes")
        case "ps", "top", "pgrep", "lsof": return Phrase(verb: verb("check"), rest: "running programs")
        case "kill", "pkill", "killall": return Phrase(verb: verb("stop"), rest: "a program")
        case "which", "type", "whereis", "command": return Phrase(verb: verb("look"), rest: "up a program")
        case "date", "cal": return Phrase(verb: verb("check"), rest: "the date")
        case "open": return Phrase(verb: verb("open"), rest: target("a file"))
        case "sleep": return Phrase(verb: verb("wait"), rest: "a moment")
        case "diff", "cmp": return Phrase(verb: verb("compare"), rest: "files")
        case "wc": return Phrase(verb: verb("count"), rest: "lines")
        case "chmod", "chown": return Phrase(verb: verb("change"), rest: "file permissions")
        case "zip", "gzip": return Phrase(verb: verb("pack"), rest: "files")
        case "unzip", "gunzip": return Phrase(verb: verb("unpack"), rest: "files")
        case "tar": return Phrase(verb: verb(unpacks(args) ? "unpack" : "pack"), rest: "files")
        case "jq": return Phrase(verb: verb("read"), rest: "JSON")
        case "sed", "awk":
            if args.contains("-i") { return Phrase(verb: verb("edit"), rest: target("a file")) }
            // (Its first word says what it does.)
            return Phrase(verb: verb("read"), rest: plain.count > 1 ? target("a file") : "text")
        default: return Phrase(verb: verb("run"), rest: "a command")
        }
    }

    /// `tar xf a.tar`, `tar -C b -xf a.tar`.
    private static func unpacks(_ args: [String]) -> Bool {
        args.first.map { $0.contains("x") && $0.allSatisfy { $0.isASCII && $0.isLetter } } == true
            || args.contains { $0 == "--extract" || $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("x") }
    }
}

/// The commands of a line, then those in its `$(…)`, by their words without the quotes. One that was cut may end inside a quote.
nonisolated private struct ShellSplit {
    struct Command {
        var words: [String] = []
        var writes: String?
    }

    /// The word after an arrow is no word of the command.
    private enum Arrow {
        case writes, other
        /// `<<`: what ends the text that follows the line.
        case text
    }

    // (By scalars: "\r\n" is one character of Swift's, and so is a quote with an accent after it.)
    typealias Letter = Unicode.Scalar

    private var commands: [Command] = []
    private var word: String?
    private var arrow: Arrow?
    /// The ends of the texts that follow this line.
    private var texts: [String] = []

    private mutating func add(_ letter: Letter) {
        if word == nil { word = "" }
        word?.unicodeScalars.append(letter)
    }

    private mutating func endWord() {
        guard let done = word else { return }
        word = nil
        if commands.isEmpty { commands.append(Command()) }
        let last = commands.count - 1
        switch arrow {
        case nil: commands[last].words.append(done)
        case .writes: if !done.hasPrefix("/dev/") { commands[last].writes = done }
        case .other: break
        case .text: texts.append(done)
        }
        arrow = nil
    }

    private mutating func endCommand() {
        endWord()
        arrow = nil
        commands.append(Command())
    }

    static func commands(of line: String, depth: Int) -> [Command] {
        let letters = Array(line.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars)
        var split = ShellSplit(), inner: [String] = [], quote: Letter?, at = 0
        func text(_ range: Range<Int>) -> String {
            var text = String.UnicodeScalarView()
            text.append(contentsOf: letters[range])
            return String(text)
        }
        while at < letters.count {
            let start = at, c = letters[at]
            at += 1
            let next = at < letters.count ? letters[at] : nil
            if quote == "'" {
                if c == "'" { quote = nil } else { split.add(c) }
                continue
            }
            let isQuoted = quote != nil
            switch c {
            case "\\":
                // (The line goes on in the next one.)
                if next == "\n" {
                    at += 1
                } else if let next, !isQuoted || "\"\\$`".unicodeScalars.contains(next) {
                    split.add(next)
                    at += 1
                } else {
                    split.add(c)
                }
            case _ where c == "\"" || c == "'" && !isQuoted:
                quote = isQuoted ? nil : c
                if split.word == nil { split.word = "" }
            case "$" where next == "(":
                let close = closing(letters, at) ?? letters.count
                if !(at + 1 < letters.count && letters[at + 1] == "(") { inner.append(text(min(at + 1, close)..<close)) }
                split.add("$")
                at = min(letters.count, close + 1)
            case "`":
                let close = letters[at...].firstIndex(of: "`") ?? letters.count
                inner.append(text(at..<close))
                split.add("$")
                at = min(letters.count, close + 1)
            case _ where isQuoted: split.add(c)
            case "#" where split.word == nil: at = lineEnd(letters, at)
            // A sum: `((a << 2))`.
            case "(" where next == "(" && isSum(letters, start): at = (closing(letters, start) ?? start) + 1
            case _ where c == "<" || c == ">" || c == "&" && next == ">":
                // (The 2 of "2>" belongs to the arrow: that is no output.)
                let number = split.word.flatMap { !$0.isEmpty && $0.unicodeScalars.allSatisfy { ("0"..."9").contains($0) } ? $0 : nil }
                if number != nil { split.word = nil }
                split.endWord()
                while at < letters.count, "<>&|-".unicodeScalars.contains(letters[at]) { at += 1 }
                let arrow = text(start..<at)
                split.arrow = arrow.hasPrefix("<<") && !arrow.hasPrefix("<<<") ? .text
                    : arrow.contains(">") && !arrow.hasSuffix("&") && (number ?? "1") == "1" ? .writes : .other
            case "\n":
                split.endCommand()
                for end in split.texts {
                    while at < letters.count {
                        let line = at..<lineEnd(letters, at)
                        at = min(letters.count, line.upperBound + 1)
                        if text(line).trimmingCharacters(in: .whitespacesAndNewlines) == end { break }
                    }
                }
                split.texts = []
            case ";", "&", "|", "(", ")": split.endCommand()
            case _ where c.properties.isWhitespace: split.endWord()
            default: split.add(c)
            }
        }
        split.endWord()
        let deeper = depth > 0 ? inner.flatMap { commands(of: $0, depth: depth - 1) } : []
        return (split.commands + deeper).filter { !$0.words.isEmpty }
    }

    /// Where the line at `at` ends.
    private static func lineEnd(_ letters: [Letter], _ at: Int) -> Int { letters[at...].firstIndex(of: "\n") ?? letters.count }

    private static func isSum(_ letters: [Letter], _ open: Int) -> Bool { closing(letters, open).map { letters[$0 - 1] == ")" } == true }

    /// The bracket that closes the one at `open`.
    private static func closing(_ letters: [Letter], _ open: Int) -> Int? {
        var depth = 0, quote: Letter?, isEscaped = false
        for at in open..<letters.count {
            let c = letters[at]
            if isEscaped {
                isEscaped = false
                continue
            }
            switch (c, quote) {
            case ("\\", nil), ("\\", "\""): isEscaped = true
            case (_, .some): if c == quote { quote = nil }
            case ("\"", nil), ("'", nil): quote = c
            case ("(", nil): depth += 1
            case (")", nil):
                if depth == 1 { return at }
                depth -= 1
            default: break
            }
        }
        return nil
    }
}
