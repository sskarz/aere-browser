//
//  PhoneDemoTerminals.swift
//  AerePhoneKit
//
//  (Screen and terminal, 2026-12-29) The terminals of the Mac that isn't there (PhoneDemo.swift): a few commands with made-up answers, over the
//  real stream. Nothing runs.
//

import AereAgentKit
import Foundation

@MainActor
final class PhoneDemoTerminals {
    private final class Shell {
        let id: UUID, chat: UUID?, project: UUID?, folder: String, began = Date()
        var log = RemoteTerminalLog(), viewers: [RemoteTerminalViewer] = [], typed = ""
        /// In the middle of `ESC [ A`, which a real shell takes for a key.
        var isInKey = false
        init(_ id: UUID, chat: UUID?, project: UUID?, folder: String) { (self.id, self.chat, self.project, self.folder) = (id, chat, project, folder) }
    }

    private var shells: [Shell] = []
    private let desk: RemoteBytesDesk
    private let folder: (UUID) -> String?
    private let saysList: ([RemoteTerminal]) -> Void
    var given = RemoteGrants.none

    init(folder: @escaping (UUID) -> String?, say: @escaping (Int, RemoteBytesMessage) -> Void, saysList: @escaping ([RemoteTerminal]) -> Void) {
        self.folder = folder
        self.saysList = saysList
        desk = RemoteBytesDesk(say: say)
        desk.mayUse = { [weak self] in self?.given.allows($0) == true }
        desk.onOpen = { [weak self] in self?.open($0, $1) }
    }

    var list: [RemoteTerminal] { shells.map { RemoteTerminal(id: $0.id, name: "zsh", folder: $0.folder, chat: $0.chat, project: $0.project, began: $0.began) } }
    func hear(_ message: RemoteBytesMessage, on stream: Int) { desk.hearOpener(message, on: stream) }
    func lineEnded() { desk.lineEnded() }

    private func open(_ end: RemoteBytesEnd, _ what: String) -> RemoteBytesProblem? {
        if end.kind == .screen {
            guard let open = PhoneDemo.openScreen, let opening = RemoteWire.read(RemoteScreenOpening.self, from: Data(what.utf8)) else { return .refused }
            open(end, opening)
            return nil
        }
        guard let opening = RemoteWire.read(RemoteTerminalOpening.self, from: Data(what.utf8)) else { return .refused }
        let shell: Shell
        if let there = shells.first(where: { $0.id == opening.terminal }) { shell = there } else {
            guard !opening.isKnown else { return .nothingThere }
            guard shells.count < 12 else { return .refused }
            shell = Shell(opening.terminal, chat: opening.chat, project: opening.project, folder: opening.chat.flatMap(folder) ?? "~")
            shells.append(shell)
            write(prompt(shell), to: shell)
            saysList(list)
        }
        let viewer = RemoteTerminalViewer(end, log: shell.log, have: opening.have)
        shell.viewers.append(viewer)
        end.onBytes = { [weak self, weak shell] data, through in
            if let shell { self?.typed(data, in: shell) }
            through()
        }
        end.onWord = { [weak self, weak shell] text in
            if let shell, case .close? = RemoteWire.read(RemoteTerminalWord.self, from: Data(text.utf8)) { self?.close(shell) }
        }
        end.onRoom = { [weak shell, weak viewer] in if let shell { viewer?.send(from: shell.log) } }
        end.onEnd = { [weak shell, weak viewer] _ in shell?.viewers.removeAll { $0 === viewer } }
        viewer.send(from: shell.log)
        return nil
    }

    private func write(_ text: String, to shell: Shell) {
        shell.log.append(Data(text.utf8))
        shell.viewers.forEach { $0.send(from: shell.log) }
    }

    private func close(_ shell: Shell) {
        shells.removeAll { $0 === shell }
        // (In a real Mac's order.)
        saysList(list)
        for viewer in shell.viewers {
            viewer.end.say(RemoteTerminalWord.ended(code: 0))
            viewer.end.finish()
        }
    }

    // MARK: What it says

    private func prompt(_ shell: Shell) -> String { "\u{1B}[1m\((shell.folder as NSString).lastPathComponent)\u{1B}[0m \u{1B}[33m%\u{1B}[0m " }

    private func typed(_ data: Data, in shell: Shell) {
        for letter in String(decoding: data, as: UTF8.self).unicodeScalars {
            if shell.isInKey {
                if letter != "[", letter != "O", letter.value >= 0x40 { shell.isInKey = false }
                continue
            }
            switch letter.value {
            case 0x1B: shell.isInKey = true
            case 0x0D:
                let words = shell.typed.split(separator: " ").map(String.init)
                shell.typed = ""
                if words.first == "exit" { return close(shell) }
                write("\r\n" + answer(words, in: shell) + prompt(shell), to: shell)
            case 0x7F, 0x08: if !shell.typed.isEmpty { shell.typed.removeLast(); write("\u{8} \u{8}", to: shell) }
            case 0x03: shell.typed = ""; write("^C\r\n" + prompt(shell), to: shell)
            case 0x0C: write("\u{1B}[2J\u{1B}[H" + prompt(shell) + shell.typed, to: shell)
            case 0..<0x20: break
            default: shell.typed.unicodeScalars.append(letter); write(String(letter), to: shell)
            }
        }
    }

    private func answer(_ words: [String], in shell: Shell) -> String {
        func lines(_ lines: String...) -> String { lines.map { $0 + "\r\n" }.joined() }
        return switch words.first {
        case nil: ""
        case "ls": shell.folder == "~" ? lines("Desktop    Documents  Downloads  Pictures   code") : lines("README.md     package.json  \u{1B}[34msrc\u{1B}[0m", "\u{1B}[34mpublic\u{1B}[0m        \u{1B}[34mtests\u{1B}[0m")
        case "pwd": lines(shell.folder.replacingOccurrences(of: "~", with: "/Users/you"))
        case "echo": lines(words.dropFirst().joined(separator: " "))
        case "clear": "\u{1B}[2J\u{1B}[H"
        case "git": lines("On branch \u{1B}[32mmain\u{1B}[0m", "nothing to commit, working tree clean")
        case "npm": lines("\u{1B}[32m\u{2713}\u{1B}[0m opens the page  \u{1B}[2m41 ms\u{1B}[0m", "\u{1B}[32m\u{2713}\u{1B}[0m sorts the pictures  \u{1B}[2m12 ms\u{1B}[0m", "\u{1B}[1m2 passed\u{1B}[0m")
        case let name?: lines("zsh: command not found: \(name)")
        }
    }
}
