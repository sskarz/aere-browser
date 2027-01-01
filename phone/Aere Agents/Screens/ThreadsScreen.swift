//
//  ThreadsScreen.swift
//  Aere Agents
//
//  A project's threads, by how they stand, with their branches and pull requests. What its agents made stands above them.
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
    @State private var filter: PhoneThreadFilter?
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private static let groups = [("needsYou", "Needs you"), ("review", "Ready for review"), ("working", "Working"), ("idle", "Idle")]

    var body: some View {
        if let found = link.project(project) {
            let wanted = words.trimmingCharacters(in: .whitespaces), all = Dictionary(grouping: link.artifacts(of: project), by: \.chat), makers = Set(all.keys), filters = PhoneThreadFilter.all(for: found.threads, artifacts: makers)
            // (The last one it stood for may be gone by now.)
            let filter = filter.flatMap { filters.contains($0) ? $0 : nil }, isLooking = !wanted.isEmpty || filter != nil
            let threads = found.threads.filter { $0.fits(wanted) && filter?.takes($0, artifacts: makers) != false }
            let made = filter == nil ? link.artifacts(of: project).filter { $0.fits(wanted) } : [], isShelfOpen = !wanted.isEmpty || !folded.contains("artifacts")
            ListPage(title: "Threads") {
                VStack(alignment: .leading, spacing: 0) {
                    if app.searchesPage { PageSearch(name: "Search threads and artifacts", words: $words).transition(.opacity.combined(with: .offset(y: isCalm ? 0 : -10))) }
                    if app.searchesPage || filter != nil, !filters.isEmpty { FilterRow(filters: filters, picked: $filter).transition(.opacity) }
                    // (Beside its chat that says it, with the way out.)
                    if app.panel == nil, let trouble = link.troubleText { TroubleView(link: link, text: trouble).padding(.bottom, 8) }
                    if !made.isEmpty {
                        FoldHeading(title: "Artifacts \u{00B7} \(made.count)", isOpen: Binding { isShelfOpen } set: { if $0 { folded.remove("artifacts") } else { folded.insert("artifacts") } }).padding(.leading, 6)
                        if isShelfOpen { ArtifactShelf(link: link, project: project, items: made).transition(.opacity) }
                    }
                    ForEach(Self.groups, id: \.0) { key, title in group(title, key, sorted(threads.filter { $0.group == key }), made: all, isLooking: isLooking) }
                    group("Resolved", "resolved", sorted(threads.filter { thread in !Self.groups.contains { $0.0 == thread.group } }), made: all, isLooking: isLooking)
                    if threads.isEmpty, made.isEmpty || !isLooking { Text(!isLooking ? "No threads yet" : "Nothing found").font(.subheadline).soft().padding(.leading, 6) }
                }
                .motion(value: threads.map(\.place))
                .motion(value: made.isEmpty)
                .animation(Feel.quiet.moving(isCalm) ?? .fade, value: app.searchesPage)
            }
            .onChange(of: app.searchesPage) { if !app.searchesPage { (words, self.filter) = ("", nil) } }
            // It went into a folded group while its card was open.
            .onChange(of: app.naming) {
                guard let naming = app.naming, naming.place == .threads, let thread = found.threads.first(where: { $0.id == naming.chat }) else { return }
                withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { _ = folded.remove(Self.groups.contains { $0.0 == thread.group } ? thread.group : "resolved") }
            }
        } else {
            GoneView(text: link.goneText(of: project))
        }
    }

    private func sorted(_ rows: [RemoteThread]) -> [RemoteThread] {
        rows.sorted { a, b in
            if (a.isPinned == true) != (b.isPinned == true) { return a.isPinned == true }
            return false
        }
    }

    @ViewBuilder private func group(_ title: String, _ key: String, _ threads: [RemoteThread], made: [UUID: [RemoteArtifactItem]], isLooking: Bool) -> some View {
        if !threads.isEmpty {
            let isOpen = isLooking || !folded.contains(key)
            FoldHeading(title: "\(title) \u{00B7} \(threads.count)", isOpen: Binding { isOpen } set: { if $0 { folded.remove(key) } else { folded.insert(key) } }).padding(.leading, 6)
            if isOpen { ForEach(threads, id: \.place) { ThreadRow(link: link, project: project, thread: $0, made: made[$0.id] ?? []).transition(.opacity) } }
        }
    }
}

/// Under the search: only those threads.
private struct FilterRow: View {
    let filters: [PhoneThreadFilter]
    @Binding var picked: PhoneThreadFilter?
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.self) { filter in
                    let isOn = filter == picked
                    Button { withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { picked = isOn ? nil : filter } } label: {
                        Text(verbatim: name(of: filter)).font(.system(.footnote, design: .rounded, weight: .heavy))
                            .foregroundStyle(isOn ? Color.card : .ink)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background(isOn ? Color.ink : .ink.opacity(0.07), in: .rect(cornerRadius: 11, style: .continuous))
                            // More to press than there is to see.
                            .padding(.vertical, 6)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.press)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .padding(.bottom, 8)
    }

    private func name(of filter: PhoneThreadFilter) -> String {
        switch filter {
        case .new: "New"
        case .withPullRequest: "Pull request"
        case .withArtifact: "Artifact"
        case .agent(_, let name): name
        }
    }
}

private struct ThreadRow: View {
    let link: PhoneLink
    let project: UUID
    let thread: RemoteThread
    /// By it, the newest change first.
    let made: [RemoteArtifactItem]
    private let app = AppModel.shared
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

    private var marks: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if thread.isPinned == true { PenMark(.pin, side: 12, weight: 2.5).foregroundStyle(Color.signal).accessibilityLabel("Pinned") }
            if thread.isUnseen == true { NeedDot().alignmentGuide(.firstTextBaseline) { $0[.bottom] }.accessibilityHidden(false).accessibilityLabel("New") }
            AgentMark(kind: thread.agent, side: 15)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                .accessibilityHidden(thread.agentName.isEmpty)
                .accessibilityLabel(thread.agentName)
            // What its coordinator calls it.
            if let label = thread.label { Text(verbatim: label).font(.caption.weight(.semibold)).soft().lineLimit(1) }
            if let since = thread.since { TimelineView(.everyMinute) { _ in Text(PhoneText.ago(since)).font(.caption.weight(.semibold)).soft().lineLimit(1) } }
        }
    }

    var body: some View {
        let pulls = thread.requests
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
            if !pulls.isEmpty || thread.branch != nil || !made.isEmpty {
                HStack(spacing: 7) {
                    Twig().stroke(Color.line, style: .init(lineWidth: 2, lineCap: .round)).frame(width: 15, height: 30).padding(.leading, 14).padding(.top, -16).accessibilityHidden(true)
                    ForEach(pulls.prefix(3)) { pull in Link(destination: pull.url) { Chip(text: "#\(pull.number)", icon: .twig, color: Self.color(of: pull.state)) }.buttonStyle(.press).accessibilityLabel("Pull request \(pull.number)").accessibilityValue(pull.state ?? "") }
                    if let first = made.first {
                        Group {
                            if made.count == 1 { Button { open(first) } label: { Chip(text: "1 artifact", icon: .file) } } else {
                                Menu { ForEach(made) { one in Button(one.title) { open(one) } } } label: { Chip(text: "\(made.count) artifacts", icon: .file) }
                            }
                        }
                        .buttonStyle(.press)
                        .layoutPriority(1)
                    }
                    if let branch = thread.branch { Chip(text: branch.split(separator: "/").last.map(String.init) ?? branch, icon: nil).accessibilityLabel("Branch \(branch)") }
                }
                .padding(.bottom, 7)
            }
        }
    }

    private func open(_ one: RemoteArtifactItem) { app.open(artifact: one.id, in: project, of: project, on: link.id) }

    /// GitHub's, as on the Mac.
    private static func color(of state: String?) -> Color {
        switch state {
        case "open": .good
        case "merged": Color(.stampPlum)
        case "closed": .signal
        default: .inkSoft
        }
    }

    private func row(@ViewBuilder name: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            ThreadMark(group: link.isFresh || thread.group != "working" ? thread.group : "idle").alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            VStack(alignment: .leading, spacing: 1) {
                name().bold()
                if !thread.line.isEmpty { Text(verbatim: line).font(.subheadline).soft().lineLimit(isLarge ? 4 : 2) }
                // Beside the title they would leave it no room.
                if isLarge { marks }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isLarge { marks.fixedSize(horizontal: true, vertical: false).layoutPriority(1) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 9)
        .contentShape(.rect)
    }
}

private struct Chip: View {
    let text: String
    let icon: PenIcon?
    var color = Color.inkSoft
    var body: some View {
        HStack(spacing: 5) {
            if let icon { PenMark(icon, side: 13, weight: 2.6).foregroundStyle(color) }
            Text(verbatim: text).font(.caption.weight(.heavy)).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(Color.inkSoft)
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
