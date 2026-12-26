//
//  ThreadsScreen.swift
//  Aere Agents
//
//  A project's threads, by how they stand, with their branches and pull requests.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ThreadsScreen: View {
    let link: PhoneLink
    let project: UUID
    @State private var words = ""
    @State private var folded: Set<String> = ["resolved"]
    @FocusState private var isSearching: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private static let groups = [("needsYou", "Needs you"), ("review", "Ready for review"), ("working", "Working"), ("idle", "Idle")]

    var body: some View {
        if let found = link.project(project) {
            let wanted = words.trimmingCharacters(in: .whitespaces), threads = found.threads.filter { wanted.isEmpty || $0.title.localizedStandardContains(wanted) || $0.label == wanted.lowercased() || $0.branch?.localizedStandardContains(wanted) == true }
            ListPage(title: "Threads") {
                VStack(alignment: .leading, spacing: 0) {
                    if app.searchesThreads { search.transition(.opacity.combined(with: .offset(y: isCalm ? 0 : -10))) }
                    if let trouble = link.troubleText { TroubleView(link: link, text: trouble).padding(.bottom, 8) }
                    ForEach(Self.groups, id: \.0) { key, title in group(title, key, threads.filter { $0.group == key }, isLooking: !wanted.isEmpty) }
                    group("Resolved", "resolved", threads.filter { thread in !Self.groups.contains { $0.0 == thread.group } }, isLooking: !wanted.isEmpty)
                    if threads.isEmpty { Text(wanted.isEmpty ? "No threads yet" : "Nothing found").font(.subheadline).soft().padding(.leading, 6) }
                }
                .motion(value: threads.map(\.place))
                .animation(Feel.quiet.moving(isCalm) ?? .fade, value: app.searchesThreads)
            }
            .onChange(of: app.searchesThreads) {
                isSearching = app.searchesThreads
                if !app.searchesThreads { words = "" }
            }
            // It went into a folded group while its card was open.
            .onChange(of: app.naming) {
                guard let naming = app.naming, naming.place == .threads, let thread = found.threads.first(where: { $0.id == naming.chat }) else { return }
                withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { _ = folded.remove(Self.groups.contains { $0.0 == thread.group } ? thread.group : "resolved") }
            }
        } else {
            GoneView(text: "This project isn\u{2019}t on \(link.name) any more.")
        }
    }

    private var search: some View {
        HStack(spacing: 8) {
            PenMark(.search, side: 18).soft()
            TextField("Search threads", text: $words, prompt: Text("Search threads").foregroundStyle(Color.inkSoft)).focused($isSearching).accessibilityLabel("Search threads").submitLabel(.search).autocorrectionDisabled()
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 46)
        .onInk(corner: 16, shadow: 3)
        .padding(.bottom, 12)
        .padding(.trailing, 4)
        // (Not when the person comes back to what they found.)
        .onAppear { if words.isEmpty { isSearching = true } }
    }

    @ViewBuilder private func group(_ title: String, _ key: String, _ threads: [RemoteThread], isLooking: Bool) -> some View {
        if !threads.isEmpty {
            let isOpen = isLooking || !folded.contains(key)
            FoldHeading(title: "\(title) \u{00B7} \(threads.count)", isOpen: Binding { isOpen } set: { if $0 { folded.remove(key) } else { folded.insert(key) } }).padding(.leading, 6)
            if isOpen { ForEach(threads, id: \.place) { ThreadRow(link: link, project: project, thread: $0).transition(.opacity) } }
        }
    }
}

private struct ThreadRow: View {
    let link: PhoneLink
    let project: UUID
    let thread: RemoteThread
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize

    /// Where code begins or ends, with its language: the line comes without its breaks, so only a known one is told from the code.
    private static let fence = /\s*```(\w*\n|(swift|tsx?|jsx?|json|html|css|python|py|sh|bash|zsh|diff|yaml|toml|sql|rust|go|ruby|java|kotlin|text)\s)?\s*/

    /// An agent's last words, without the marks of code and bold ones. What it asks stays as it is: it may be a command.
    /// (Not all of a long answer: VoiceOver would read it to its end.)
    private var line: String {
        let line = String(thread.line.prefix(300))
        return thread.group == "needsYou" ? line : line.replacing(Self.fence, with: " ").replacing("`", with: "").replacing(/\*\*(\S|\S.*?\S)\*\*/) { $0.1 }
    }

    private var isLarge: Bool { textSize.isAccessibilitySize }

    @ViewBuilder private var marks: some View {
        if thread.isUnseen == true { NeedDot().alignmentGuide(.firstTextBaseline) { $0[.bottom] }.accessibilityHidden(false).accessibilityLabel("New") }
        // What its coordinator calls it.
        if let label = thread.label { Text(verbatim: label).font(.caption.weight(.semibold)).soft() }
        if let since = thread.since { TimelineView(.everyMinute) { _ in Text(PhoneText.ago(since)).font(.caption.weight(.semibold)).soft() } }
    }

    var body: some View {
        let pulls = (thread.pulls ?? []).compactMap(URL.init(string:)).filter { PhoneText.mayOpen($0) }
        VStack(alignment: .leading, spacing: 0) {
            Group {
                // (A field in a button would press it.)
                if app.naming == Naming(chat: thread.id, place: .threads) { row { NameField(name: thread.title) { app.rename(thread.id, $0, on: link) } } } else {
                    Button { app.openThread(thread.id, of: project, on: link.id) } label: { row { Text(verbatim: thread.title).lineLimit(isLarge ? 4 : 2) } }
                        .buttonStyle(.pressRow)
                        .accessibilityElement(children: .combine)
                }
            }
            .holds { app.acts(for: thread, of: project, on: link, in: .threads) }
            if !pulls.isEmpty || thread.branch != nil {
                HStack(spacing: 7) {
                    Twig().stroke(Color.line, style: .init(lineWidth: 2, lineCap: .round)).frame(width: 15, height: 30).padding(.leading, 14).padding(.top, -16).accessibilityHidden(true)
                    ForEach(pulls.prefix(3), id: \.self) { url in Link(destination: url) { Chip(text: "#\(url.lastPathComponent)", icon: .twig) }.buttonStyle(.press).accessibilityLabel("Pull request \(url.lastPathComponent)") }
                    if let branch = thread.branch { Chip(text: branch.split(separator: "/").last.map(String.init) ?? branch, icon: nil).accessibilityLabel("Branch \(branch)") }
                }
                .padding(.bottom, 7)
            }
        }
    }

    private func row(@ViewBuilder name: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            ThreadMark(group: link.isFresh || thread.group != "working" ? thread.group : "idle").alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            VStack(alignment: .leading, spacing: 1) {
                name().bold()
                if !thread.line.isEmpty { Text(verbatim: line).font(.subheadline).soft().lineLimit(isLarge ? 4 : 2) }
                // Beside the title they would leave it no room.
                if isLarge { HStack(alignment: .firstTextBaseline, spacing: 11) { marks } }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isLarge { marks }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 9)
        .contentShape(.rect)
    }
}

private struct Chip: View {
    let text: String
    let icon: PenIcon?
    var body: some View {
        HStack(spacing: 5) {
            if let icon { PenMark(icon, side: 13, weight: 2.6) }
            Text(verbatim: text).font(.caption.weight(.heavy)).lineLimit(1).truncationMode(.middle)
        }
        .soft()
        .padding(.horizontal, 9)
        .frame(minHeight: 27)
        .background(Color.ink.opacity(0.07), in: .rect(cornerRadius: 9, style: .continuous))
        // More to press than there is to see.
        .padding(.vertical, 6)
        .contentShape(.rect)
    }
}

/// From a thread's mark to what belongs to it.
nonisolated private struct Twig: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX + 1, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 9))
            path.addQuadCurve(to: CGPoint(x: rect.minX + 10, y: rect.maxY), control: CGPoint(x: rect.minX + 1, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
    }
}

private extension RemoteThread {
    /// A row that goes to another group is a new one: the same one moved there with its old words.
    var place: String { group + id.uuidString }
}
