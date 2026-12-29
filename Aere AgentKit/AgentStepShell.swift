//
//  AgentStepShell.swift
//  AereAgentKit
//
//  A shell line in plain words: what its first command does ("Listing files", from `cd src && ls -la`), and what it deletes,
//  commits or pushes. Never the line itself. (Aere Agents' Rust app reads them the same way: crates/aere-steps/src/shell.rs. Change both.)
//

import Foundation

nonisolated extension AgentStepWords {
    /// Aere's reading of a shell line: what its first command does (after `cd …`, `env`, assignments). One that deletes is said
    /// wherever it stands: "Listing files and deleting build". So is a commit or a push: `git add -A && git commit` is a commit.
    public static func command(_ line: String) -> Phrase {
        guard !line.isEmpty else { return Phrase(verb: verb("run"), rest: "a command", isVague: true) }
        let programs = programs(of: line), deleted = deleted(programs)
        if isAereCommand(shellCommand(line)) {
            var phrase = Phrase(verb: verb("use"), rest: "the browser")
            (phrase.deletes, phrase.saves) = (deleted, saves(programs, besides: nil))
            return phrase
        }
        guard var first = programs.first else { return Phrase(verb: verb("run"), rest: "a command") }
        // (What is only staged for it goes without saying.)
        if first.git?.sub == "add", let commit = programs.first(where: { $0.saves == .commits }) { first = commit }
        let isDeletion = first.deletes != nil
        var phrase = isDeletion ? Phrase(verb: verb("delete"), rest: deleted ?? "files") : commandPhrase(first.name, first.args, writes: first.writes)
        (phrase.deletes, phrase.saves) = (isDeletion ? nil : deleted, saves(programs, besides: first.saves))
        return phrase
    }

    /// A push says that there is a commit.
    private static func saves(_ programs: [Program], besides first: Phrase.Saves?) -> Phrase.Saves? {
        let all = programs.compactMap(\.saves), most = all.contains(.pushes) ? Phrase.Saves.pushes : all.first
        return first == .pushes || most == first ? nil : most
    }

    /// So much of a command is read. (By scalars: a letter can carry any number of accents.)
    static func beginning(of line: String) -> String { String(String.UnicodeScalarView(line.unicodeScalars.prefix(4_096))) }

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

    private static let shells: Set<String> = ["sh", "bash", "zsh"]

    /// A program that a line runs, wherever in it.
    private struct Program {
        var name: String
        var args: [String]
        /// The file that what it prints goes to.
        var writes: String?

        /// A shell that reads what it runs.
        var isBareShell: Bool {
            let (flags, rest) = shellFlags(args[...])
            return shells.contains(name) && (rest.isEmpty || flags.contains("s"))
        }

        /// What git is to do, and the words after that.
        var git: (sub: String, args: ArraySlice<String>)? {
            guard name == "git" else { return nil }
            let rest = withoutFlags(args[...], valued: ["-C", "-c", "--git-dir", "--work-tree"])
            return rest.first.map { ($0, rest.dropFirst()) }
        }

        var saves: Phrase.Saves? {
            // (Those that only say what they would do.)
            guard let git, !git.args.contains("--dry-run") else { return nil }
            return git.sub == "commit" ? .commits : git.sub == "push" ? .pushes : nil
        }

        /// The names it deletes: none when only the program knows them. Nil: it deletes nothing.
        var deletes: [String]? {
            switch name {
            case "find", "fd":
                return args.indices.contains { args[$0] == "-delete" && !($0 > 0 && ["-name", "-iname"].contains(args[$0 - 1])) } ? [] : nil
            case "git":
                guard let (sub, args) = git else { return nil }
                // (Those that only say what they would delete.)
                let isTrial = args.contains { ["--dry-run", "--cached"].contains($0) || $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("n") }
                return isTrial ? nil : sub == "clean" ? [] : sub == "rm" ? args.filter { !$0.hasPrefix("-") } : nil
            default:
                return ["rm", "rmdir", "trash", "unlink", "shred", "rimraf"].contains(name) ? args.filter { !$0.hasPrefix("-") } : nil
            }
        }
    }

    /// How deep a command is looked for in another one: `bash -c '…'`, `$(…)`, `find -exec …`.
    private static func programs(of line: String) -> [Program] {
        var line = beginning(of: line).trimmingCharacters(in: .whitespacesAndNewlines)
        // (Some send it as code: `ls -la`.)
        if line.count > 1, line.hasPrefix("`"), line.hasSuffix("`"), !line.dropFirst().dropLast().contains("`") { line = String(line.dropFirst().dropLast()) }
        return programs(in: line, depth: 3)
    }

    private static func programs(in line: String, depth: Int) -> [Program] {
        ShellSplit.commands(of: line, depth: depth).flatMap { command in
            let all = programs(of: command.words[...], writes: command.writes, depth: depth)
            // (What a shell is given to read is code, too: `bash <<EOF`.)
            guard depth > 0, let text = command.text, all.first?.isBareShell == true else { return all }
            return programs(in: text, depth: depth - 1)
        }
    }

    /// The program of a command and those it runs itself. None of what only prepares others: `cd …`, `[ -f a ]`.
    private static func programs(of words: ArraySlice<String>, writes: String?, depth: Int) -> [Program] {
        let words = withoutPrefixes(words)
        guard let name = words.first.map(lastPart) else { return [] }
        let args = words.dropFirst()
        var inner: [Program] = []
        switch name {
        case "cd", "pushd", "popd", "export", "source", ".", "set", "[", "[[", "test", "true", ":": return []
        case _ where shells.contains(name):
            if depth > 0, let code = code(in: args) { return programs(in: code, depth: depth - 1) }
        case "eval":
            if depth > 0 { return programs(in: args.joined(separator: " "), depth: depth - 1) }
        case "find", "fd":
            let runs = ["-exec", "-execdir", "-ok", "-okdir", "-x", "-X", "--exec", "--exec-batch"]
            if depth > 0 {
                var rest = args
                while let at = rest.firstIndex(where: runs.contains) {
                    let command = rest[(at + 1)...].prefix { $0 != ";" && $0 != "+" }
                    inner += programs(of: command, writes: nil, depth: depth - 1)
                    rest = rest[command.endIndex...]
                }
            }
        default: break
        }
        return [Program(name: name, args: Array(args), writes: writes)] + inner
    }

    /// The code that a shell is given to run: `-lc 'ls -la'`, `-euo pipefail -c ls`.
    private static func code(in args: ArraySlice<String>) -> String? {
        let (flags, rest) = shellFlags(args)
        return flags.contains("c") ? rest.first : nil
    }

    /// The letters of a shell's flags, and what follows those.
    private static func shellFlags(_ all: ArraySlice<String>) -> (flags: String, rest: ArraySlice<String>) {
        var args = all, flags = ""
        while let flag = args.first, flag.hasPrefix("-") || flag.hasPrefix("+") {
            args = args.dropFirst()
            if flag.hasPrefix("--") { continue }
            flags += flag.dropFirst()
            if flag.hasSuffix("o") || flag.hasSuffix("O") { args = args.dropFirst() }
        }
        return (flags, args)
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
            case "doas": valued = ["-u", "-C"]
            case "npx", "bunx": valued = ["-p", "--package"]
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
        case "awk": valued = ["-f", "-v", "-F", "-i"]
        default: valued = []
        }
        var plain: [String] = []
        var skipNext = false
        for arg in args {
            if skipNext { skipNext = false; continue }
            if arg.hasPrefix("-") { skipNext = valued.contains(arg) || program == "sed" && takesScript(arg); continue }
            if !arg.isEmpty { plain.append(arg) }
        }
        let sub = plain.first ?? ""
        // A redirect writes a file (`cat > notes.md << 'EOF'`, `echo hi >> log.txt`).
        if let writes, ["cat", "echo", "printf"].contains(program) { return Phrase(verb: verb("write"), rest: lastPart(writes)) }
        if program == "tee", let path = plain.first { return Phrase(verb: verb("write"), rest: lastPart(path)) }
        // (With an option some may be its value, not a file: `touch -t 2026 a.txt`. `cat` has none of those.)
        let areFiles = program == "cat" || !args.contains { $0.hasPrefix("-") || $0.hasPrefix("+") }
        func target(_ fallback: String) -> String { areFiles && plain.count > 1 ? "\(plain.count) files" : plain.last.map(lastPart) ?? fallback }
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
            default:
                let isName = !sub.isEmpty && sub.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "-" }
                return Phrase(verb: verb("run"), rest: isName ? "git \(oneLine(sub, limit: 30))" : "git")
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
            let isCode = args.prefix { $0.hasPrefix("-") }.contains { takesCode(program, $0) }
            let isFile = (sub.contains(".") || sub.contains("/")) && sub.allSatisfy { $0.isLetter || $0.isNumber || "._-/~+@\\:".contains($0) }
            if !isCode, isFile { return Phrase(verb: verb("run"), rest: lastPart(sub)) }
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
        case "open":
            // (What follows is for the app.)
            return Phrase(verb: verb("open"), rest: args.prefix { $0 != "--args" }.last { !$0.hasPrefix("-") }.map(lastPart) ?? "a file")
        case "sleep": return Phrase(verb: verb("wait"), rest: "a moment")
        case "diff", "cmp": return Phrase(verb: verb("compare"), rest: "files")
        case "wc": return Phrase(verb: verb("count"), rest: "lines")
        case "chmod", "chown": return Phrase(verb: verb("change"), rest: "file permissions")
        case "zip", "gzip": return Phrase(verb: verb("pack"), rest: "files")
        case "unzip", "gunzip": return Phrase(verb: verb("unpack"), rest: "files")
        case "tar": return Phrase(verb: verb(unpacks(args) ? "unpack" : "pack"), rest: "files")
        case "jq": return Phrase(verb: verb("read"), rest: "JSON")
        case "sed", "awk":
            // What it does isn't said, it can be anything: its first word, if no flag has it.
            let hasOwn = args.contains { $0 == "-f" || program == "sed" && takesScript($0) }
            let file = plain.dropFirst(hasOwn ? 0 : 1).last.map(lastPart)
            let isEdit = args.contains { $0 == "-i" || program == "sed" && $0.hasPrefix("-i") }
            return Phrase(verb: verb(isEdit ? "edit" : "read"), rest: file ?? (isEdit ? "a file" : "text"))
        default: return Phrase(verb: verb("run"), rest: "a command")
        }
    }

    /// Whether the word after this flag of sed's is what it does, or a file with that: `-e`, `-Ee`.
    private static func takesScript(_ flag: String) -> Bool {
        if flag.hasPrefix("--") { return ["--expression", "--file"].contains(flag) }
        return flag.hasPrefix("-") && !flag.hasPrefix("-i.") && (flag.hasSuffix("e") || flag.hasSuffix("f"))
    }

    /// Whether the word after this flag is code: `-c`, `-uc`, `--eval`.
    private static func takesCode(_ program: String, _ flag: String) -> Bool {
        if flag.hasPrefix("--") { return ["--eval", "--print", "--command"].contains(flag) }
        let ends = switch program {
        case "node": "ep"
        case "perl": "eE"
        case "ruby", "osascript": "e"
        default: "c"
        }
        return flag.last.map(ends.contains) == true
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
        /// What follows its line: `<<EOF`.
        var text: String?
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
    /// Within a list, `names=(rm ls)`: its words are no command.
    private var isInList = false
    /// The texts that follow this line: whose they are, and what ends them.
    private var texts: [(whose: Int, end: String)] = []

    private mutating func add(_ letter: Letter) {
        if word == nil { word = "" }
        word?.unicodeScalars.append(letter)
    }

    private mutating func endWord() {
        guard let done = word else { return }
        word = nil
        guard !isInList else { return }
        if commands.isEmpty { commands.append(Command()) }
        let last = commands.count - 1
        switch arrow {
        case nil: commands[last].words.append(done)
        case .writes: if !done.hasPrefix("/dev/") { commands[last].writes = done }
        case .other: break
        case .text: texts.append((last, done))
        }
        arrow = nil
    }

    /// `[[ $a =~ ^(rm|ls)$ ]]`: until its end, brackets and arrows are words.
    private var isInTest: Bool {
        guard let words = commands.last?.words else { return false }
        return words.first { !["if", "elif", "while", "until", "!"].contains($0) } == "[[" && words.last != "]]" && word != "]]"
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
            // `$'it\'s'`
            case "$" where next == "'" && !isQuoted:
                let close = closingQuote(letters, at + 1)
                if split.word == nil { split.word = "" }
                at += 1
                while at < close {
                    if letters[at] == "\\", at + 1 < close { at += 1 }
                    split.add(letters[at])
                    at += 1
                }
                at = min(letters.count, close + 1)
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
            case _ where split.isInTest && "()<>&|".unicodeScalars.contains(c): split.add(c)
            case ")" where split.isInList:
                split.word = nil
                split.isInList = false
            case _ where split.isInList && "(<>&|;\n".unicodeScalars.contains(c): split.endWord()
            case "(" where split.word?.unicodeScalars.last == "=":
                split.endWord()
                split.isInList = true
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
                for (whose, end) in split.texts {
                    let from = at
                    at = afterText(letters, at, end)
                    split.commands[whose].text = text(from..<at)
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

    /// Where the line after `end` begins, or the text does.
    private static func afterText(_ letters: [Letter], _ start: Int, _ end: String) -> Int {
        var at = start
        while at < letters.count {
            var line = String.UnicodeScalarView()
            line.append(contentsOf: letters[at..<lineEnd(letters, at)])
            at = min(letters.count, lineEnd(letters, at) + 1)
            if String(line).trimmingCharacters(in: .whitespacesAndNewlines) == end { break }
        }
        return at
    }

    /// The end of the text in `$'…'` that begins at `start`.
    private static func closingQuote(_ letters: [Letter], _ start: Int) -> Int {
        var at = start
        while at < letters.count, letters[at] != "'" { at += letters[at] == "\\" ? 2 : 1 }
        return min(at, letters.count)
    }

    /// The bracket that closes the one at `open`.
    private static func closing(_ letters: [Letter], _ open: Int) -> Int? {
        // `texts`: the ends of the texts that follow this line. A commit's message in `$(cat <<'EOF' …)` has quotes and brackets of its own.
        var depth = 0, quote: Letter?, texts: [String] = [], at = open
        let isSum = open + 1 < letters.count && letters[open + 1] == "("
        while at < letters.count {
            let c = letters[at], next = at + 1 < letters.count ? letters[at + 1] : nil
            at += 1
            switch (c, quote) {
            case ("\\", nil), ("\\", "\""): at += 1
            case (_, .some): if c == quote { quote = nil }
            case ("$", nil) where next == "'": at = closingQuote(letters, at + 1) + 1
            case ("\"", nil), ("'", nil): quote = c
            case ("(", nil): depth += 1
            case (")", nil):
                if depth == 1 { return at - 1 }
                depth -= 1
            case ("#", nil) where at > 1 && (letters[at - 2].properties.isWhitespace || ";&|()".unicodeScalars.contains(letters[at - 2])): at = lineEnd(letters, at)
            case ("<", nil) where next == "<" && !isSum:
                let arrow = letters[at...].prefix { $0 == "<" }.count
                at += arrow
                guard arrow == 1 else { break }
                let word = letters[at...].drop { "- \t".unicodeScalars.contains($0) }.prefix { !$0.properties.isWhitespace && !";&|<>()".unicodeScalars.contains($0) }
                var end = String.UnicodeScalarView()
                end.append(contentsOf: word.filter { !"'\"\\".unicodeScalars.contains($0) })
                texts.append(String(end))
            case ("\n", nil):
                for end in texts { at = afterText(letters, at, end) }
                texts = []
            default: break
            }
        }
        return nil
    }
}
