//
//  PhoneDemoArtifact.swift
//  AerePhoneKit
//
//  What an agent of the pretend Mac made (`PhoneDemo`): pages to open.
//

import AereAgentKit
import Foundation

enum PhoneDemoArtifact {
    struct One {
        var item: RemoteArtifactItem
        let project: UUID
        let picture: Data?
        let page: String

        func copy(_ id: UUID, number: Int) -> One {
            var new = self
            new.item = RemoteArtifactItem(id: id, number: number, title: item.title + " copy", kind: item.kind, by: "you", chat: item.chat, changed: Date(), picture: item.picture)
            return new
        }
    }

    static let id = UUID(uuidString: "A7E5D0C2-8B1F-4A53-9E66-1C0F5B7D2A10")!
    private static let title = "Porto in two days"

    /// `threads`: those of `project` that made the others.
    static func all(chat: UUID, project: UUID, threads: (grid: UUID, login: UUID)) -> [One] {
        func one(_ id: UUID, _ number: Int, _ title: String, by: String, _ chat: UUID, minutes: Double, in project: UUID, picture: Data? = nil, _ page: String) -> One {
            One(item: RemoteArtifactItem(id: id, number: number, title: title, kind: "page", by: by, chat: chat, changed: Date().addingTimeInterval(-60 * minutes), picture: picture == nil ? 0 : 1),
                project: project, picture: picture, page: page)
        }
        return [
            one(id, 1, title, by: "chat", chat, minutes: 26, in: RemoteWire.noProject, picture: PhoneDemoPictures.bridgeFile(), porto),
            one(UUID(), 2, "Photo grid, two ways", by: "t4", threads.grid, minutes: 3, in: project, picture: PhoneDemoPictures.gardenFile(), page("Photo grid, two ways", [
                ("Same height", ["Rows fill the width", "Nothing is cropped", "Good for the archive"]), ("Same width", ["Columns, like a wall of prints", "Tall photos stand out", "Good for the front page"])])),
            one(UUID(), 1, "Why the login test fails", by: "t3", threads.login, minutes: 51, in: project, page("Why the login test fails", [
                ("What happens", ["The test waits for a button", "The page shows it after the fonts", "Slow machines run out of time"]), ("The fix", ["Wait for the form, not for the fonts", "Passed 50 times in a row"])])),
        ]
    }

    static func card(_ entry: Int) -> RemoteEntry {
        var out = RemoteEntry(id: entry, kind: "card", text: "Made \(title)")
        // As a Mac writes its own card.
        out.card = #"{"id":"\#(UUID().uuidString)","kind":{"artifact":{"_0":{"artifact":"\#(id.uuidString)","by":"","handle":"a1","isFromThread":false,"isStorageFull":false,"kind":"page","note":"","state":"saved","title":"\#(title)","version":1}}}}"#
        return out
    }

    /// `one`: nil: it isn't there.
    static func answer(_ ask: RemoteArtifactAsk, _ one: One?) -> RemoteArtifact {
        guard let one else { return RemoteArtifact(.gone) }
        var out = RemoteArtifact(.here)
        guard let part = ask.part else {
            (out.title, out.kind, out.version, out.view, out.file, out.isAlone, out.picture) = (one.item.title, "page", 1, "index.html", "index.html", true, one.picture)
            return out
        }
        guard part.version == 1, part.file == "index.html" else { return RemoteArtifact(.missing) }
        let page = Data(one.page.utf8)
        out.part = .init(from: part.from, total: page.count, type: "text/html", data: Data(page.dropFirst(part.from)))
        return out
    }

    private static let porto = page(title, [
        ("Saturday", ["Ribeira, before the crowds", "Over the Dom Lu\u{ED}s bridge, on the upper level", "Port cellars in Gaia"]),
        ("Sunday", ["Tram 1 along the river to Foz", "Lunch by the sea", "Back through the Crystal Palace gardens"]),
        ("If it rains", ["Soares dos Reis museum, until 18:00", "Livraria Lello, with a ticket for a fixed hour"]),
    ])

    private static func page(_ title: String, _ parts: [(String, [String])]) -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>\(title)</title><style>
        :root { color-scheme: light dark; --ink: #23211e; --paper: #faf6ec; --card: #fffdf7; --line: #d8d0bf; --red: #c8452f; }
        @media (prefers-color-scheme: dark) { :root { --ink: #f1ece0; --paper: #1d1b19; --card: #282522; --line: #4a453e; --red: #ea7a63; } }
        body { margin: 0; padding: 22px 20px 60px; background: var(--paper); color: var(--ink); font: 17px/1.5 ui-rounded, -apple-system, sans-serif; }
        h1 { font: 700 30px/1.15 ui-serif, Georgia, serif; margin: 0 0 20px; } h2 { font-size: 18px; margin: 0 0 8px; color: var(--red); }
        section { background: var(--card); border: 2px solid var(--line); border-radius: 16px; padding: 16px 18px; margin: 0 0 14px; }
        ol { margin: 0; padding-left: 22px; } li { margin: 6px 0; }
        </style></head><body><h1>\(title)</h1>
        """ + parts.map { "<section><h2>\($0.0)</h2><ol>\($0.1.map { "<li>\($0)</li>" }.joined())</ol></section>" }.joined(separator: "\n") + "\n</body></html>"
    }
}
