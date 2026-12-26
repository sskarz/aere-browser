//
//  PhoneDemoArtifact.swift
//  AerePhoneKit
//
//  What an agent of the pretend Mac made (`PhoneDemo`): a page to open.
//

import AereAgentKit
import Foundation

enum PhoneDemoArtifact {
    static let id = UUID(uuidString: "A7E5D0C2-8B1F-4A53-9E66-1C0F5B7D2A10")!
    private static let title = "Porto in two days"

    static func card(_ entry: Int) -> RemoteEntry {
        var out = RemoteEntry(id: entry, kind: "card", text: "Made \(title)")
        // As a Mac writes its own card.
        out.card = #"{"id":"\#(UUID().uuidString)","kind":{"artifact":{"_0":{"artifact":"\#(id.uuidString)","by":"","handle":"a1","isFromThread":false,"isStorageFull":false,"kind":"page","note":"","state":"saved","title":"\#(title)","version":1}}}}"#
        return out
    }

    static func answer(_ ask: RemoteArtifactAsk) -> RemoteArtifact {
        guard ask.artifact == id else { return RemoteArtifact(.missing) }
        var out = RemoteArtifact(.here)
        guard let part = ask.part else {
            (out.title, out.kind, out.version, out.view, out.file, out.isAlone) = (title, "page", 1, "index.html", "index.html", true)
            return out
        }
        guard part.version == 1, part.file == "index.html" else { return RemoteArtifact(.missing) }
        let page = Data(page.utf8)
        out.part = .init(from: part.from, total: page.count, type: "text/html", data: Data(page.dropFirst(part.from)))
        return out
    }

    private static let page = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>\(title)</title><style>
    :root { color-scheme: light dark; --ink: #23211e; --paper: #faf6ec; --card: #fffdf7; --line: #d8d0bf; --red: #c8452f; }
    @media (prefers-color-scheme: dark) { :root { --ink: #f1ece0; --paper: #1d1b19; --card: #282522; --line: #4a453e; --red: #ea7a63; } }
    body { margin: 0; padding: 22px 20px 60px; background: var(--paper); color: var(--ink); font: 17px/1.5 ui-rounded, -apple-system, sans-serif; }
    h1 { font: 700 30px/1.15 ui-serif, Georgia, serif; margin: 0 0 20px; } h2 { font-size: 18px; margin: 0 0 8px; color: var(--red); }
    section { background: var(--card); border: 2px solid var(--line); border-radius: 16px; padding: 16px 18px; margin: 0 0 14px; }
    ol { margin: 0; padding-left: 22px; } li { margin: 6px 0; }
    </style></head><body><h1>\(title)</h1>
    <section><h2>Saturday</h2><ol><li>Ribeira, before the crowds</li><li>Over the Dom Lu\u{ED}s bridge, on the upper level</li><li>Port cellars in Gaia</li></ol></section>
    <section><h2>Sunday</h2><ol><li>Tram 1 along the river to Foz</li><li>Lunch by the sea</li><li>Back through the Crystal Palace gardens</li></ol></section>
    <section><h2>If it rains</h2><ol><li>Soares dos Reis museum, until 18:00</li><li>Livraria Lello, with a ticket for a fixed hour</li></ol></section>
    </body></html>
    """
}
