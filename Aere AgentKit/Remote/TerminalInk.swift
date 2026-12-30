//
//  TerminalInk.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) What a terminal looks like on every device, and what its screen lets a program do: a program there
//  writes whatever it likes, also a file somebody else sent. So only web pages open from it, and a paste stays a paste.
//

import Foundation

nonisolated public enum TerminalInk {
    /// Dark slate, in the light look too.
    public static let paper = 0x1B1A18, ink = 0xEDEAE0, caret = 0xEDEAE0, picked = 0x4A4740
    /// The tab in front, and the words of the others.
    public static let raised = 0x2E2C28, quiet = 0xB9B5AA
    /// Black, red, green, yellow, blue, magenta, cyan, white; then the bright ones.
    public static let colors = [0x3A3833, 0xE5675F, 0x8FBF7A, 0xDDB45C, 0x7FA9D8, 0xC792C2, 0x7FBFB5, 0xCFCABD,
                                0x8A857A, 0xFF8A80, 0xA9D695, 0xF0CB7A, 0x9FC3EC, 0xDDAEDA, 0x9CD8CE, 0xF7F4EA]

    /// What goes to the shell for a paste. Nothing in it can act as a key: what looks like a line of text could else end the paste and
    /// run something (`ESC [ 201 ~`). `isMarked`: the program asked to be told what is pasted.
    public static func paste(_ text: String, isMarked: Bool) -> Data {
        var clean = String.UnicodeScalarView()
        var wasReturn = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A:
                if !wasReturn { clean.append("\r") }
            case 0x09, 0x0D: clean.append(scalar)
            case 0..<0x20, 0x7F..<0xA0: break
            default: clean.append(scalar)
            }
            wasReturn = scalar.value == 0x0D
        }
        guard !clean.isEmpty else { return Data() }
        return Data((isMarked ? "\u{1B}[200~\(String(clean))\u{1B}[201~" : String(clean)).utf8)
    }

    /// A link that was pressed in a terminal. Nil: nothing opens (a file, an app's own address).
    public static func link(_ text: String) -> URL? {
        guard text.utf8.count <= 8_192, let url = URL(string: text.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// What a tab is called: the program that runs in it, or else the folder it was opened in. Two of the same get a number.
    public static func titles(_ terminals: [RemoteTerminal]) -> [UUID: String] {
        var count: [String: Int] = [:], titles: [UUID: String] = [:]
        for terminal in terminals {
            let folder = terminal.folder == "~" ? "Home" : (terminal.folder as NSString).lastPathComponent
            let name = terminal.isBusy || folder.isEmpty ? terminal.name : folder
            count[name, default: 0] += 1
            titles[terminal.id] = count[name] == 1 ? name : "\(name) \(count[name]!)"
        }
        return titles
    }
}
