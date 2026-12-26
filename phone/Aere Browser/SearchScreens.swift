//
//  SearchScreens.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) In Settings: the words that search a site, and the Flight Paths. The same on all of the person's devices (`PhoneChoices`).
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit

struct SearchWordsPage: View {
    @Environment(BrowserModel.self) private var model
    var body: some View {
        SettingsPage(scene: .search(engine: model.browser.engineID, suggests: true)) {
            SettingsCard {
                ForEach(model.sidebar.searchWords) { word in SettingsLink(nil, word.name, value: word.keyword, to: .searchWord(word.id)) }
                SettingsLink(.plus, "New Site Search", to: .searchWord(nil))
            }
        }
    }
}

/// One of them. `id` nil: a new one.
struct SearchWordPage: View {
    let id: UUID?
    @Environment(BrowserModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var word = PhoneSearchWord()
    @State private var trouble: String?

    var body: some View {
        SettingsForm(trouble: trouble, canSave: !word.keyword.isEmpty && !word.name.isEmpty && !word.address.isEmpty, save: save, delete: id.map { id in { model.browser.change { $0.deleteSearchWord(id) } } }) {
            SettingsCard {
                SettingsField("Name", text: $word.name, example: "YouTube", capitals: .words)
                SettingsField("Keyword", text: $word.keyword, example: "yt")
                SettingsField("Address", text: $word.address, example: "youtube.com/results?search_query=%s").keyboardType(.URL)
            }
        }
        .onAppear { if let known = model.sidebar.searchWords.first(where: { $0.id == id }), word.id == nil { word = known } }
        .onChange(of: word) { trouble = nil }
    }

    private func save() {
        trouble = model.browser.change { $0.keep(word) }
        if trouble == nil { dismiss() }
    }
}

struct FlightPathsPage: View {
    @Environment(BrowserModel.self) private var model
    var body: some View {
        let paths = model.sidebar.flightPaths
        SettingsPage(scene: .paths) {
            SettingsCard {
                ForEach(paths) { path in
                    SettingsLink(nil, path.pattern, value: path.isOn ? path.place(in: model.sidebar) : "Off", to: .flightPath(path.id))
                        .contextMenu {
                            // (The first one that fits counts.)
                            if let id = path.id, let index = paths.firstIndex(of: path) {
                                if index > 0 { Button("Move Up") { model.browser.change { $0.moveFlightPaths([id], before: paths[index - 1].id) } } }
                                if index + 1 < paths.count { Button("Move Down") { model.browser.change { $0.moveFlightPaths([id], before: index + 2 < paths.count ? paths[index + 2].id : nil) } } }
                            }
                        }
                }
                SettingsLink(.plus, "New Flight Path", to: .flightPath(nil))
            }
            SettingsCard {
                SettingsSwitch(.tabs, "Also for Links in Pages", isOn: Binding { model.sidebar.takesPathsInAere } set: { on in model.browser.change { $0.setTakesPathsInAere(on) } }) { _ in .paths }
            }
        }
    }
}

private extension PhoneFlightPath {
    func place(in sidebar: PhoneSidebar) -> String { space.map { sidebar.space($0)?.name ?? "A deleted Space" } ?? "Paper Plane on your Mac" }
}

struct FlightPathPage: View {
    let id: UUID?
    @Environment(BrowserModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var path = PhoneFlightPath()
    @State private var trouble: String?

    private var example: String {
        switch path.match {
        case .host: "github.com"
        case .prefix: "github.com/sskarz/"
        case .regex: "^https://docs\\."
        }
    }

    var body: some View {
        SettingsForm(trouble: trouble, canSave: !path.pattern.isEmpty, save: save, delete: id.map { id in { model.browser.change { $0.deleteFlightPath(id) } } }) {
            SettingsChoice(label: "What it goes by", values: [(.host, "Site", "Site"), (.prefix, "Address", "Start of an address"), (.regex, "Pattern", "Pattern")], chosen: $path.match)
            SettingsCard {
                SettingsField("Links to", text: $path.pattern, example: example).keyboardType(.URL)
                SettingsMenu(nil, "Open in", choices: places, chosen: Binding { path.space?.uuidString ?? "" } set: { path.space = UUID(uuidString: $0) }) { _ in .paths }
                SettingsSwitch(nil, "On", isOn: $path.isOn) { _ in .paths }
            }
        }
        .onAppear {
            if let known = model.sidebar.flightPaths.first(where: { $0.id == id }) { if path.id == nil { path = known } } else if path.space == nil, path.pattern.isEmpty { path.space = model.sidebar.keptSpace.id }
        }
        .onChange(of: path) { trouble = nil }
    }

    private var places: [SettingsMenu.Choice] { model.sidebar.keptSpaces.map { .init(id: $0.id.uuidString, name: $0.name) } + [.init(id: "", name: "Paper Plane on your Mac")] }

    private func save() {
        trouble = model.browser.change { $0.keep(path) }
        if trouble == nil { dismiss() }
    }
}

/// Something with a few fields: kept with a button, and gone with another.
private struct SettingsForm<Content: View>: View {
    let trouble: String?
    let canSave: Bool
    let save: () -> Void
    var delete: (() -> Void)?
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SettingsPage {
            content
            VStack(spacing: 10) {
                if let trouble { Text(trouble).foregroundStyle(Color.signal).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).transition(.opacity) }
                Button("Save") {
                    Keyboard.putAway()
                    save()
                }
                .buttonStyle(.inkPrimary).disabled(!canSave)
                if let delete {
                    Button("Delete") {
                        dismiss()
                        delete()
                    }
                    .buttonStyle(.ink)
                }
            }
            .animation(.fade, value: trouble)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: trouble) { if let trouble { UIAccessibility.post(notification: .announcement, argument: trouble) } }
    }
}

/// A name, and what is written beside it.
private struct SettingsField: View {
    let name: String
    @Binding var text: String
    let example: String
    let capitals: TextInputAutocapitalization
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ name: String, text: Binding<String>, example: String, capitals: TextInputAutocapitalization = .never) {
        self.name = name
        _text = text
        self.example = example
        self.capitals = capitals
    }

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text(name).bold().foregroundStyle(Color.ink).accessibilityHidden(true)
            TextField(name, text: $text, prompt: Text(example).foregroundStyle(Color.inkSoft)).multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
                .textInputAutocapitalization(capitals).autocorrectionDisabled().submitLabel(.done)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 54)
    }
}
