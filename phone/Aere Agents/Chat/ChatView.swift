//
//  ChatView.swift
//  Aere Agents
//
//  A chat with a project's coordinator or with a thread: what was said, what waits, and the box to write in.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

/// One horizontal edge column and one vertical breathing rhythm for prose, handoffs, cards, and the composer.
enum ChatLayout {
    static let inset: CGFloat = 16
    static let gap: CGFloat = 12
    static let maxWidth: CGFloat = 700
}

struct ChatView: View {
    let link: PhoneLink
    let project: UUID
    /// Nil: nobody has written to this project's coordinator yet.
    let chat: UUID?
    let placeholder: String
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm

    @Environment(\.verticalSizeClass) private var height
    /// At the end of the page while its agent works: for Cue, who looks over the box then. (Not on a phone on its side.)
    private var room: CGFloat { height == .compact ? 0 : 30 }

    private var shown: RemoteChat? { chat.flatMap { link.chats[$0] ?? (left?.id == $0 && !link.gone.contains($0) ? left : nil) } }
    /// As it was when another page came over this one, until its Mac sends it again: the page stays where the reader was.
    @State private var left: RemoteChat?
    private var outgoing: [PhoneLink.Outgoing] { link.outgoing(project: project, chat: chat) }

    private var box: MessageBox { .chat(mac: link.id, project: project, chat == link.project(project)?.coordinator?.id ? nil : chat) }

    /// The chat this one goes on from with another agent, until its Mac has it with all that was said: that stays on the page.
    private var before: RemoteChat? {
        guard let chat, shown?.entries.isEmpty != false, !link.gone.contains(chat) else { return nil }
        // (The Mac lets go of it a moment before it shows the new one.)
        return link.earlier(of: chat).flatMap { link.chats[$0.chat] } ?? kept.flatMap { $0.next == chat ? $0.chat : nil }
    }
    @State private var kept: (next: UUID, chat: RemoteChat)?
    /// What the page shows.
    private var there: RemoteChat? { before ?? shown }

    /// What stands on the page, or the line where another agent took over while the chat was open here (by the chat that went on). That one
    /// stays the same, with its pen, once its Mac says it too.
    private struct Row: Identifiable {
        enum ID: Hashable { case entry(Int), pickUp(UUID), relay(Int) }
        let id: ID
        /// Nil: its Mac doesn't say that line yet.
        let row: PhoneChatRow?
        /// Collapsed coordinator↔thread relay capsule (`a19` Option A).
        var relay: (run: CoordinatorRelay.Run, steps: [RemoteEntry], stepsByEntry: [Int: [RemoteEntry]], gap: Double)?
        var gap: Double { relay?.gap ?? row?.gap ?? 22 }
        var entry: RemoteEntry? { if case .entry(let entry, _)? = row?.kind { entry } else { nil } }
    }

    /// `rows`: as the page has them.
    private func rows(_ rows: [PhoneChatRow], isBefore: Bool, _ chat: UUID, in there: RemoteChat) -> [Row] {
        let projectThreads = link.project(there.project)?.threads ?? []
        let display = PhoneChatRow.displayItems(
            from: rows,
            inCoordinator: there.state.isCoordinator,
            rawEntries: entries,
            projectScope: project.uuidString,
            thread: { label in
                projectThreads.first { $0.label == label }.map { ($0.id, $0.title) }
            },
            threadStatus: { id in
                CoordinatorRelay.threadStatus(for: id, in: link.projects)
            },
            isCoordinatorActive: there.state.status == "working" && there.state.turnSeconds != nil
        )
        var built = display.map { item -> Row in
            switch item {
            case .row(let row):
                return Row(id: .entry(row.id), row: row)
            case .relay(let id, let run, _, let gap, let steps, let stepsByEntry):
                return Row(id: .relay(id), row: nil, relay: (run, steps, stepsByEntry, gap))
            }
        }
        var one = isBefore ? app.wentOn[chat] : chat
        for index in built.indices.reversed() {
            guard let now = one, let before = app.wentOn[now] else { break }
            guard let entry = built[index].entry, PhoneText.agentBefore(entry) != nil else { continue }
            built[index] = Row(id: .pickUp(now), row: built[index].row)
            one = before
        }
        return built + (isBefore ? [Row(id: .pickUp(chat), row: nil)] : [])
    }

    /// `entries` by the Mac's rules.
    private func standing(_ there: RemoteChat) -> [PhoneChatRow] {
        let threads = link.project(there.project)?.threads ?? []
        return PhoneChatRow.rows(entries, inCoordinator: there.state.isCoordinator, isWhole: !there.isCut && (there.hidden ?? 0) == 0, live: live?.id, open: openSteps) { label in threads.first { $0.label == label }.map { ($0.id, $0.title) } }
    }

    private var entries: [RemoteEntry] {
        let all = PhoneText.shown(there.map(link.entries) ?? [], isOver: there.map { PhoneText.isOver($0.state) } ?? false)
        // The card says so, and here it isn't done in that Mac's Settings.
        return signsIn == nil ? all : all.filter { !PhoneText.saysSignedOut($0) }
    }

    /// Its agent has to be signed in first, or somebody does it right now. (Not where another one was picked to go on.)
    private var signsIn: String? {
        guard let agent = chat.flatMap({ link.nextAgent(in: $0)?.agent ?? link.agent(of: $0) }) ?? link.project(project)?.coordinator?.agent, app.nextAgent(of: chat) == nil, shown?.state.closed == nil else { return nil }
        return link.needsSignIn(agent) || link.signIn(of: agent) != nil ? agent : nil
    }

    private static let all = "all", place = "place"
    /// How far down the reader was when earlier messages came in above. `number`: the same place may be meant twice.
    private struct Place: Equatable { var y: CGFloat = 0, number = 0 }
    @State private var place = Place()
    @State private var seen = Seen()
    @State private var heights = MediaHeights()
    @State private var unfolding = Unfolding()
    /// A row that opens or folds: until that is over iOS doesn't hold the end of the page, or what was pressed would leave the finger.
    @State private var unfolds: Unfolds?
    private struct Unfolds: Equatable { let row: AnyHashable, shows: Bool, number: Int }
    /// The newest entry when the page opened: what comes after it draws itself.
    @State private var opened: Int?
    /// The newest line is far below.
    @State private var isAway = false
    /// It is at its end, where Cue has room over the box: further up he would stand on words.
    @State private var isAtEnd = true
    /// What the line at the end takes, with the room below it: it stays for a moment when that goes, or the page would drop.
    @State private var tail: CGFloat = 0
    /// The entries whose steps are open.
    @State private var openSteps: Set<Int> = []
    /// (Beta 60, a6 Option A) Jump request and highlighted row (composer reply target lives in `PhoneLink.draftReply`).
    @State private var jumpRequest: (id: Int, nonce: Int)?
    @State private var highlightedEntry: HighlightedEntry?
    @State private var highlightTask: Task<Void, Never>?
    /// Counts the presses that lead there.
    @State private var jumps = 0
    /// Counts the times the box rose over the newest line.
    @State private var rises = 0
    /// The card over the box.
    @State private var setup: Setup?
    /// Not observed: it changes with every frame of a scroll.
    private final class Seen {
        var top: CGFloat = 0
        weak var scroll: UIScrollView?
        /// The end of the page was in sight, before the page got another height too.
        var isAtEnd = true
        /// Or next to it: what comes in below is looked at.
        var isClose = true
        /// Where the newest line ends.
        var newest: CGFloat = 0
        var isFar = false
        /// How far below what is to be seen it is, and whether that was next to nothing when iOS's page to pick files on opened over this one.
        var gap: CGFloat = 0, wasNear: Bool?
        /// Until then the end stays in sight, however often the box grows: the chips come a moment after the files.
        var follows = Date.distantPast
        /// It goes along with its end until somebody moves it up. The lowest place it had since it was there, and whether it is on its way back.
        var keepsEnd = true, lowest: CGFloat = 0, returns = false
        var isUnderFinger: Bool { scroll.map { $0.isTracking || $0.isDecelerating } == true }
        /// How high each row is.
        var rows: [AnyHashable: CGFloat] = [:]
        /// The first message there was when the page last changed its size.
        var first: Int?
        /// The newest one, how many were on their way, and when either last changed.
        var last: RemoteEntry?, going = 0, came = Date.distantPast
    }

    var body: some View {
        // The box below stays with what is written there when the list is made anew.
        ZStack {
            ScrollViewReader { page in
                chatScrollView(page: page)
            }
            // A new one once its messages are there: the one that showed the wait ends up below them, on an empty page. (A chat that was asleep comes
            // without them first, and stayed at its top.)
            .id(entries.isEmpty)
        }
        .animation(.fade, value: app.wentOn)
        .watching(shown?.entries.isEmpty == false ? nil : chat.flatMap { link.earlier(of: $0)?.chat }, on: link)
        .onChange(of: before?.entries, initial: true) { kept = before.flatMap { before in chat.map { ($0, before) } } }
        .scrollDismissesKeyboard(.interactively)
        .overlay { SetupVeil(isDark: setup != nil, isOn: setup != nil) { Keyboard.putAway(); setup = nil } }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .onPaper()
        .environment(\.mediaHeights, heights)
        .environment(\.unfolding, unfolding)
        .environment(\.openSteps, $openSteps)
        .environment(\.onReply) { reply in
            withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { link.setDraftReply(reply, project: project, chat: chat) }
        }
        .environment(\.onJumpToMessage) { messageID in
            jumpRequest = (messageID, (jumpRequest?.nonce ?? 0) + 1)
        }
        .environment(\.highlightedEntry, highlightedEntry)
        // (Another chat's entries have the same numbers.)
        .onChange(of: chat) {
            openSteps = []
            highlightedEntry = nil
            highlightTask?.cancel()
        }
        .environment(\.stampColor, ProjectMark(stored: link.project(project)?.icon).color)
        .onChange(of: entries.last?.id, initial: true) { if opened == nil || entries.isEmpty { opened = entries.last?.id } }
        .modifier(KnowsRefs(link: link, project: project, chat: chat, profileID: shown?.state.profileID))
        .onAppear {
            heights.changed = keepPlace
            unfolding.starts = { unfolds = Unfolds(row: $0, shows: $1, number: (unfolds?.number ?? 0) + 1) }
        }
        // (They hold this page, which holds them.)
        .onDisappear {
            (heights.changed, unfolding.starts) = (nil, nil)
            // (`watching` lets go of it a moment later.)
            left = chat.flatMap { link.gone.contains($0) ? nil : link.chats[$0] ?? left }
        }
        // (Set up again, or another Mac.)
        .onChange(of: ObjectIdentifier(link)) { left = nil }
        .onChange(of: chat.map { link.chats[$0] != nil }) { _, isHere in
            // What came meanwhile doesn't draw itself.
            if isHere == true, left != nil { (left, opened) = (nil, entries.last?.id) }
        }
        .watching(chat, on: link)
        .onChange(of: shown?.state.isUnseen, initial: true) { if let chat { link.saySeen(chat) } }
    }

    private func chatScrollView(page: ScrollViewProxy) -> some View {
        rawScrollView
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { old, new in
                seen.top = new.minY
                if old.width == new.width, new.maxY < old.maxY, seen.newest > new.maxY, seen.newest <= old.maxY + 1 || seen.follows > .now && !seen.isFar && !seen.isUnderFinger {
                    seen.follows = .now + 1
                    rises += 1
                }
            }
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { was, now in
                handleScrollGeometry(was: was, now: now)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(unfolds == nil ? .bottom : .top, for: .sizeChanges)
            .defaultScrollAnchor(.top, for: .alignment)
            .onChange(of: entries.last) { (seen.last, seen.came) = (entries.last, .now) }
            .onChange(of: jumps) { (seen.keepsEnd, seen.lowest) = (true, -.infinity); withAnimation { page.scrollTo(Self.all, anchor: .bottom) } }
            .onChange(of: rises) { withAnimation(Feel.panel.moving(isCalm) ?? .fade) { page.scrollTo(Self.all, anchor: .bottom) } }
            .onChange(of: app.picksFrom) { if app.picksFrom != nil { seen.wasNear = app.picksFor == box && seen.gap < 60 } }
            .onChange(of: app.hasFiles(in: box)) { _, hasFiles in handleHasFiles(hasFiles) }
            .onChange(of: place) { page.scrollTo(Self.place, anchor: .top) }
            .onChange(of: jumpRequest?.nonce) { handleJump(with: page) }
            .onChange(of: unfolds) { handleUnfolds(with: page) }
            .onChange(of: shown?.state.ask?.id) { if shown?.state.ask != nil, seen.keepsEnd || seen.isClose { withAnimation { page.scrollTo(Self.all, anchor: .bottom) } } }
            .onChange(of: link.troubleText) { if link.troubleText != nil, seen.keepsEnd || seen.isClose { withAnimation { page.scrollTo(Self.all, anchor: .bottom) } } }
            .onChange(of: outgoing.last?.problem != nil) { if outgoing.last?.problem != nil, seen.keepsEnd || seen.isClose { withAnimation { page.scrollTo(Self.all, anchor: .bottom) } } }
            .onChange(of: outgoing.map(\.id)) { old, new in
                if let last = new.last, !old.contains(last) { (seen.keepsEnd, seen.lowest) = (true, -.infinity); withAnimation { page.scrollTo(Self.all, anchor: .bottom) } }
            }
            .onChange(of: chat) { handleChatPickedUp() }
    }

    private var rawScrollView: some View {
        ScrollView {
            // Not a lazy one: that guesses how tall what it hasn't drawn is, so after a very long answer the chat opened on an empty
            // page. What comes at once is little (`PhoneLink.firstEntries`).
            VStack(alignment: .leading, spacing: ChatLayout.gap) {
                if let chat {
                    if let there { all(of: there, chat) }
                    else if link.gone.contains(chat) { NoticeView(text: link.archived.contains { $0.id == project } ? link.goneText(of: project) : "This chat isn\u{2019}t on \(link.name) any more.") }
                    // (Not for one that starts with a message here: that Mac has nothing of it yet.)
                    else if link.trouble == nil, link.start(of: chat) == nil { LoopMark(side: 34).frame(maxWidth: .infinity).padding(.top, 60) }
                } else if outgoing.isEmpty {
                    Text("What should it do?").font(.headline2).fontDesign(.serif).soft().frame(maxWidth: .infinity).padding(.top, 70)
                }
                if there == nil, let chat, let earlier = link.earlier(of: chat) { PickUpLine(before: earlier.agentName, now: agentName(of: chat)) }
                // The agent that goes on in a project's chat, until its Mac says that line. (22 is what `Row` has above it.)
                let next = chat.flatMap(link.nextAgent(in:))
                if let next, let there { PickUpLine(before: there.state.agentName, now: name(of: next.agent), isNew: true).padding(.top, 7) }
                if !outgoing.isEmpty {
                    let activeRendered: RenderedEntries = (there.flatMap { t in chat.map { renderedEntries(of: t, $0) } }) ?? .empty
                    VStack(spacing: 8) {
                        ForEach(outgoing) { OutgoingView(link: link, message: $0).environment(\.chatRow, $0.id) }
                    }
                    .environment(\.renderedEntries, activeRendered)
                    .padding(.top, next == nil ? spaceToMessage : 0)
                }
                if let signsIn { SignInCard(link: link, agent: signsIn, chat: chat).id("sign in \(signsIn)").transition(.opacity) }
                if let line = UpdateLine(link) { line.transition(.opacity) }
                // At the end: a chat opens at its newest line, and what is above that isn't on screen.
                if let trouble = link.troubleText { TroubleView(link: link, text: trouble) }
            }
            .padding(.bottom, work == nil ? tail : there?.state.ask == nil ? room : 0)
            // (Also as the page is made anew: the turn can end while another page is over this one.)
            .onChange(of: work == nil, initial: true) { if work == nil { withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { tail = 0 } } }
            .motion(value: UpdateLine(link) == nil)
            .motion(value: signsIn)
            .modifier(OnThePage())
            .background { ScrollFinder { seen.scroll = $0 } }
            .putsKeyboardAway()
            .background(alignment: .top) { Color.clear.frame(height: 1).id(Self.place).padding(.top, place.y).accessibilityHidden(true) }
            .id(Self.all)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { old, new in
                seen.newest = new.maxY
                // While it only scrolls nothing came, or it isn't laid out yet.
                if seen.first != nil, new.height == old.height { return }
                // Asked here: `onChange` of the messages comes only after this.
                let first = entries.first?.id, was = seen.first
                seen.first = first
                guard let was, let first, first < was, new.height > old.height else { return }
                place = Place(y: max(0, seen.top - old.minY) + new.height - old.height, number: place.number + 1)
            }
        }
    }

    private func handleScrollGeometry(was: ScrollGeometry, now: ScrollGeometry) {
        let before = abs(was.contentSize.height - now.contentSize.height) < 1 ? now : was
        let beforeGap = before.contentSize.height - before.contentOffset.y - before.contentInsets.top - before.containerSize.height
        (seen.isAtEnd, seen.isClose) = (beforeGap < 1, beforeGap < 60)
        seen.gap = now.contentSize.height - now.contentOffset.y - now.contentInsets.top - now.containerSize.height
        let y = (seen.scroll?.contentOffset.y ?? now.contentOffset.y) + min(seen.gap, 0), hasSameRoom = was.containerSize == now.containerSize && was.contentInsets == now.contentInsets
        if seen.gap < 4, seen.keepsEnd || !seen.isUnderFinger || !hasSameRoom || y >= seen.lowest - 4 { (seen.lowest, seen.keepsEnd) = (y, true) }
        else if unfolds != nil || hasSameRoom && y < seen.lowest - 4 { seen.keepsEnd = false }
        else { seen.lowest = hasSameRoom ? max(seen.lowest, y) : y }
        if seen.keepsEnd, seen.gap >= 4, !seen.returns {
            seen.returns = true
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                for _ in 0..<3 {
                    while seen.isUnderFinger { try? await Task.sleep(for: .milliseconds(50)) }
                    guard seen.keepsEnd, seen.gap >= 4 else { break }
                    rises += 1
                    try? await Task.sleep(for: .milliseconds(450))
                }
                seen.returns = false
            }
        }
        seen.isFar = seen.gap > 260
        if was.contentSize.height != now.contentSize.height, seen.last != entries.last || seen.going != outgoing.count {
            (seen.last, seen.going, seen.came) = (entries.last, outgoing.count, .now)
        }
        if seen.isUnderFinger { seen.follows = .distantPast } else if was.contentSize.height > 1, was.containerSize.width > 1 {
            if was.containerSize.width != now.containerSize.width {
                if was.contentSize.height - was.contentOffset.y - was.contentInsets.top - was.containerSize.height < 60 {
                    Task {
                        rises += 1
                        try? await Task.sleep(for: .milliseconds(400))
                        if seen.gap > 1, !seen.isUnderFinger { rises += 1 }
                    }
                }
            } else if was.contentSize.height <= was.containerSize.height + 1, now.contentSize.height > was.contentSize.height, now.contentSize.height > now.containerSize.height + 1 {
                Task { if unfolds == nil, seen.came.timeIntervalSinceNow > -1 { rises += 1 } }
            }
        }
        if isAway != seen.isFar { Task { if isAway != seen.isFar { isAway = seen.isFar } } }
        if seen.gap < 4 ? !isAtEnd : seen.gap > 14 && isAtEnd { Task { if seen.gap < 4 { isAtEnd = true } else if seen.gap > 14 { isAtEnd = false } } }
    }

    private func handleHasFiles(_ hasFiles: Bool) {
        guard hasFiles else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            let follows = seen.wasNear ?? (seen.gap < 150)
            seen.wasNear = nil
            guard follows, !seen.isUnderFinger else { return }
            seen.follows = .now + 1
            rises += 1
        }
    }

    private func handleUnfolds(with page: ScrollViewProxy) {
        guard let now = unfolds else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            if now.shows, !seen.isUnderFinger, let row = now.row.base as? Row.ID {
                let room = seen.scroll.map { $0.bounds.height - $0.adjustedContentInset.top - $0.adjustedContentInset.bottom } ?? 0
                withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { page.scrollTo(row, anchor: seen.rows[now.row, default: 0] > room ? .top : nil) }
            }
            try? await Task.sleep(for: .milliseconds(450))
            if unfolds == now { unfolds = nil }
        }
    }

    private func handleChatPickedUp() {
        guard let chat, app.picksUp == chat else { return }
        Task {
            rises += 1
            try? await Task.sleep(for: .milliseconds(400))
            if seen.gap > 1, !seen.isUnderFinger { rises += 1 }
        }
    }

    private func handleJump(with page: ScrollViewProxy) {
        guard let target = jumpRequest?.id else { return }
        seen.keepsEnd = false
        withAnimation(isCalm ? nil : Feel.quiet.animation) {
            page.scrollTo(Row.ID.entry(target), anchor: .center)
        }
        highlightTask?.cancel()
        let nextToken = (highlightedEntry?.token ?? 0) + 1
        highlightedEntry = HighlightedEntry(id: target, token: nextToken)
        highlightTask = Task {
            try? await Task.sleep(for: .milliseconds(2000))
            guard !Task.isCancelled else { return }
            if highlightedEntry?.token == nextToken { highlightedEntry = nil }
        }
    }

    @ViewBuilder private var bottomBar: some View {
        Group {
            if let closed = shown?.state.closed {
                InkBar {
                    Text(closed).font(.subheadline).soft()
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.standsAtBottom(inset: ChatLayout.inset, widest: ChatLayout.maxWidth)
            } else {
                let draftBinding = Binding<String>(
                    get: { link.draft(project: project, chat: chat) },
                    set: { link.setDraft($0, project: project, chat: chat) }
                )
                let replyBinding = Binding<AgentMessageReply?>(
                    get: { link.draftReply(project: project, chat: chat) },
                    set: { link.setDraftReply($0, project: project, chat: chat) }
                )
                WriteBox(link: link, box: box, chat: chat, placeholder: placeholder, hasRoomAbove: isAtEnd, setup: $setup, replyTo: replyBinding, draft: draftBinding) { send($0) }
            }
        }
        .overlay(alignment: .top) { if setup == nil { jump.transition(.opacity) } }
    }

    private func send(_ text: String) {
        let reply = link.draftReply(project: project, chat: chat)
        link.setDraftReply(nil, project: project, chat: chat)
        link.send(text, files: link.draftFiles(project: project, chat: chat), project: project, chat: chat, replyTo: reply)
        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { link.setDraftFiles([], project: project, chat: chat) }
    }

    /// What the reader looks at stays where it is. By the row's own height: where it is changes with every scroll, a height is rounded another
    /// way there, and iOS holds the end of the page itself. At once: `scrollTo` came some frames later, and never under a finger.
    private func keepPlace(_ old: CGRect, _ new: CGRect) {
        // (A picture's size can come long after its message.)
        seen.came = .now
        guard old.height > 0, old.maxY <= seen.top, abs(new.height - old.height) >= 1, !seen.isAtEnd else { return }
        seen.scroll?.contentOffset.y += new.height - old.height
    }

    /// `entry`: what the Mac says of it. Nil: that is still to come. `chat`: the one that went on there.
    private func pickUp(_ entry: RemoteEntry?, in chat: UUID, of there: RemoteChat) -> some View {
        PickUpLine(before: entry.flatMap(PhoneText.agentBefore) ?? there.state.agentName,
                   now: entry.map { PhoneText.agentAfter($0, in: there.entries, now: there.state.agentName) } ?? agentName(of: chat),
                   told: entry.flatMap(PhoneText.pickUp)?.rows() ?? [],
                   earlier: entry == nil ? nil : there.state.earlier.map { .chat(mac: link.id, project: RemoteWire.noProject, $0) }, isNew: app.picksUp == chat)
    }

    /// Of a chat its Mac hasn't got yet.
    private func agentName(of chat: UUID) -> String? {
        link.start(of: chat)?.agent.map(name(of:)) ?? link.thread(chat)?.agentName
    }
    private func name(of kind: String) -> String { link.agents?.first { $0.kind == kind }?.name ?? kind }

    private var jump: some View {
        Button { jumps += 1 } label: { PenMark(.down, side: 17, weight: 2.6).foregroundStyle(Color.ink).frame(width: 40, height: 40).onInk(corner: 20, shadow: 3).frame(width: 48, height: 48).contentShape(.rect) }
            .buttonStyle(.press)
            .dynamicTypeSize(.large)
            .scaleEffect(isAway || isCalm ? 1 : 0.5)
            .opacity(isAway ? 1 : 0)
            .allowsHitTesting(isAway)
            .offset(y: isAway || isCalm ? -48 : -24)
            .animation(Feel.panel.moving(isCalm) ?? .fade, value: isAway)
            .accessibilityLabel("To the Newest")
            .accessibilityHidden(!isAway)
    }

    /// Entry IDs that actually have a rendered `.entry` scroll target in `there`, tagged with `there.id`.
    private func renderedEntries(of there: RemoteChat, _ chat: UUID) -> RenderedEntries {
        let ids = Set(rows(standing(there), isBefore: there.id != chat, chat, in: there).compactMap { built -> Int? in
            guard case .entry(let id) = built.id, case .entry = built.row?.kind else { return nil }
            return id
        })
        return RenderedEntries(chatID: there.id, ids: ids)
    }

    /// `there`: `chat`, or the one before it.
    @ViewBuilder private func all(of there: RemoteChat, _ chat: UUID) -> some View {
        if (there.hidden ?? 0) > 0 {
            ZStack { if link.isFetching(there.id) { LoopMark() } else { Button("Show Earlier") { link.showMore(there.id) }.buttonStyle(.inkSmall).disabled(!link.isOn) } }.frame(maxWidth: .infinity, minHeight: 44)
        } else if there.isCut {
            Text("Earlier messages are on \(link.name).").font(.small).soft().frame(maxWidth: .infinity)
        }
        // Each keeps its own distance to the one above.
        let builtRows = rows(standing(there), isBefore: there.id != chat, chat, in: there)
        let rendered = RenderedEntries(
            chatID: there.id,
            ids: Set(builtRows.compactMap { built -> Int? in
                guard case .entry(let id) = built.id, case .entry = built.row?.kind else { return nil }
                return id
            })
        )
        VStack(alignment: .leading, spacing: 0) {
            ForEach(builtRows) { row in
                Group {
                    if case .pickUp(let next) = row.id { pickUp(row.entry, in: next, of: there) }
                    else if let relay = row.relay {
                        RelayCapsuleView(run: relay.run, steps: relay.steps, stepsByEntry: relay.stepsByEntry, link: link, project: project, media: ChatMedia(link: link, chat: there.id))
                    } else if let row = row.row { self.row(row, in: there) }
                }
                .padding(.top, row.gap)
                .environment(\.chatRow, row.id)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { seen.rows[row.id] = $0 }
            }
        }
        .environment(\.renderedEntries, rendered)
        ForEach(link.waiting(in: there)) { one in
            let targetAvailable = one.replyTo.map { reply in
                reply.isNavigable && rendered.chatID == there.id && rendered.ids.contains(reply.messageID)
            } ?? false
            VStack(spacing: 8) {
                Bubble(
                    text: one.text,
                    replyTo: one.replyTo,
                    isTargetAvailable: targetAvailable,
                    acts: { app.acts(for: one, in: there, on: link) }
                )
                .opacity(0.6)
                Text("Next in line").font(.small).soft().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .environment(\.chatRow, one.id)
            .environment(\.renderedEntries, rendered)
            .transition(.opacity)
        }
        // (The one before has nothing to say any more.)
        if there.id == chat { ending(of: there) }
    }

    @ViewBuilder private func ending(of there: RemoteChat) -> some View {
        // (Also above a question that it doesn't wait for.)
        if let work {
            // (`ChatLayout.gap` is the page's own space above it.)
            WorkLine(work: work, isOpen: live.flatMap { $0.activity?.tools.isEmpty == false ? openSteps.contains($0.id) : nil }) { [id = live?.id] in
                // (No `unfolding`: the page holds its end, so what was pressed stays under the finger and the steps open above it.)
                if let id { withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { openSteps.formSymmetricDifference([id]) } }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tail = $0 + ChatLayout.gap + (there.state.ask == nil ? room : 0) }
        }
        if let ask = there.state.ask {
            let words = PhoneText.waiting(ask, agent: there.state.agentName)
            AskCard(title: words.title, line: words.line, asking: Asking(mac: link.id, project: project, chat: there.id, place: "ask \(there.id)"))
        } else if let what = PhoneText.waitsAtTheMac(there.state) {
            NeedNote(title: "Needs you on \(link.name)", line: what)
        }
    }

    @ViewBuilder private func row(_ row: PhoneChatRow, in there: RemoteChat) -> some View {
        switch row.kind {
        case .entry(let entry, let isUnder): EntryView(entry: entry, link: link, project: project, chat: there.id, isUnder: isUnder, isLive: row.isLive)
        case .note(let line, let steps): NoteLine(line: line, steps: steps, link: link, project: project, media: ChatMedia(link: link, chat: there.id), isNew: opened.map { row.id > $0 } ?? false)
        case .startedBy(let words): BeganLine(text: words)
        case .permissionHistory(let items): PermissionHistoryLine(items: items, link: link, project: project)
        }
    }

    /// What its agent does, as long as it doesn't wait for the person.
    private var work: PhoneWork? {
        guard let there, there.id == chat, PhoneText.waitsAtTheMac(there.state) == nil, link.isCurrent else { return nil }
        return PhoneWork.of(there.state, entries: entries, began: link.began[there.id]?.at)
    }

    /// The steps that the line at the end says, or what waits for the person there: folded, they aren't in the chat until they are over.
    private var live: RemoteEntry? {
        guard let there, there.id == chat else { return nil }
        return PhoneWork.live(there.state, entries: entries, isCurrent: link.isCurrent)
    }

    /// From the last of the chat to a message on its way, beside the page's own space: once it is there, nothing jumps.
    private var spaceToMessage: Double {
        guard let there, there.id == chat, there.state.ask == nil, link.waiting(in: there).isEmpty, PhoneText.waitsAtTheMac(there.state) == nil, work == nil else { return 0 }
        let rows = standing(there)
        return rows.isEmpty ? 0 : PhoneChatRow.gapToMessage(below: rows) - ChatLayout.gap
    }
}

private struct OnThePage: ViewModifier {
    func body(content: Content) -> some View {
        // On a wide screen lines stay as long as they are good to read.
        content.frame(maxWidth: ChatLayout.maxWidth).frame(maxWidth: .infinity).padding(.horizontal, ChatLayout.inset).padding(.top, ChatLayout.gap).padding(.bottom, 8)
    }
}

/// It goes out once the agent is signed in.
private struct Waits: View {
    var body: some View {
        HStack(spacing: 5) {
            PenMark(.clock, side: 14)
            Text("Waits")
        }
        .font(.small).soft()
        .accessibilityElement(children: .combine)
    }
}

/// A message that isn't on the Mac yet.
private struct OutgoingView: View {
    let link: PhoneLink
    let message: PhoneLink.Outgoing
    private let app = AppModel.shared
    @Environment(\.renderedEntries) private var renderedEntries
    /// Most are there before anybody could press.
    @State private var isSlow = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let files = message.files ?? [], shown = files.filter(SentPictures.areShown), others = files.filter { !SentPictures.areShown($0) }
            VStack(alignment: .trailing, spacing: 8) {
                if !shown.isEmpty { SentPictures(files: shown, copies: link.files).padding(.leading, 50) }
                let activeChatID = message.chat ?? link.project(message.project)?.coordinator?.id
                let activeChat = activeChatID.flatMap { link.chats[$0] }
                let targetAvailable = message.replyTo.map { reply in
                    reply.isNavigable && renderedEntries.chatID == activeChatID && renderedEntries.ids.contains(reply.messageID)
                } ?? false
                Bubble(text: message.text, note: others.map(\.name).joined(separator: ", "), replyTo: message.replyTo, isTargetAvailable: targetAvailable, acts: {
                    if message.waits == true, message.problem == nil { return app.acts(forWaiting: message, on: link) }
                    guard let one = link.waiting(as: message), let chat = activeChat else { return [] }
                    return app.acts(for: one, in: chat, on: link, as: message.id)
                })
            }
            .opacity(message.problem == nil ? 0.6 : 1)
            if let problem = message.problem {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    PenMark(.warning, side: 15).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }.accessibilityHidden(true)
                    Text(problem).multilineTextAlignment(.trailing)
                }
                .font(.small).foregroundStyle(Color.signal)
                // Below each other where the letters are too large.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) { buttons }
                    VStack(alignment: .trailing, spacing: 9) { buttons }
                }
            } else if message.waits == true {
                Waits()
            } else if link.isInLine(message) {
                Text("Next in line").font(.small).soft()
            } else if link.isAwayForUpdate {
                HStack(spacing: 5) {
                    PenMark(.clock, side: 14)
                    Text("Waits")
                }
                .font(.small).soft().accessibilityElement(children: .combine)
            } else {
                let progress = link.progress(of: message.id)
                HStack(spacing: 9) {
                    // Until all of it is there it can be had back.
                    if isSlow, progress != nil { Button("Edit") { edit() }.buttonStyle(.inkSmall).transition(.opacity) }
                    if let progress, progress > 0 { MediaWait(progress: progress, side: 15).accessibilityElement().accessibilityLabel("Sending").accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0)))) }
                    else { LoopMark(side: 15).accessibilityLabel("Sending") }
                }
                .animation(.fade, value: progress == nil)
                .animation(.fade, value: isSlow)
                .task {
                    try? await Task.sleep(for: .seconds(1.5))
                    isSlow = true
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func edit() {
        // The words are in the box again, to be written on.
        KeyboardFinger.wrote = .now
        app.takeBack(message, on: link, edits: true)
    }

    @ViewBuilder private var buttons: some View {
        Button { app.takeBack(message, on: link) } label: { PenMark(.bin, side: 20).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.rect) }.buttonStyle(.press).accessibilityLabel("Remove")
        if message.isTooLong {
            Button("Edit") { edit() }.buttonStyle(.inkSmallPrimary)
        } else {
            Button("Edit") { edit() }.buttonStyle(.word).padding(.trailing, 6)
            Button("Send Again") { link.sendAgain(message.id) }.buttonStyle(.inkSmallPrimary)
        }
    }
}

private struct WriteBox: View {
    let link: PhoneLink
    let box: MessageBox
    /// Nil: as `ChatView.chat`.
    let chat: UUID?
    let placeholder: String
    /// Nothing stands right over it.
    let hasRoomAbove: Bool
    @Binding var setup: Setup?
    @Binding var replyTo: AgentMessageReply?
    /// Kept by the link: this view comes and goes with the page.
    @Binding var draft: String
    let send: (String) -> Void
    @State private var isWriting = false
    /// Which box this is, for `AppModel.writer`.
    @State private var own = UUID()
    /// The keyboard came for this box, not for one beside it. Until it is gone, which is later than the focus.
    private var isMine: Bool { app.writer == own }
    private let app = AppModel.shared
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.isOverKeyboard) private var isOverKeyboard
    @Environment(\.keyboardHeight) private var keyboard
    @Environment(\.accessibilityReduceMotion) private var isCalm
    /// One line of writing: what is beside it is as high, so that it stands in its middle at any size of letters.
    @ScaledMetric(relativeTo: .body) private var line = 22.0
    /// Looks over the box while the agent works.
    @State private var cue: HomeCue?
    private var tall: CGFloat { max(Floating.height, line + 28) }

    private func nextKind(_ next: Addressee?) -> String? { if case .agent(_, let kind)? = next { kind } else { nil } }
    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && app.files(in: box).isEmpty }

    var body: some View {
        // `goes`: the agent that a message on its way brings to this chat of a project.
        let state = chat.flatMap { link.chats[$0]?.state }, next = app.nextAgent(of: chat), goes = chat.flatMap { link.nextAgent(in: $0)?.agent }, agent = nextKind(next) ?? goes ?? state?.agent ?? chat.flatMap { link.thread($0)?.agent }
        // The agent that just took over here, until its Mac says how it works: the chips stay as they were.
        let its = chat.flatMap { link.options(in: $0) }, taking = next == nil && (goes != nil || its == nil && chat.map { (app.wentOn[$0] != nil || app.tookOver[$0] == agent) && !link.couldGoOn(from: $0) } == true) ? agent.map { Addressee.agent(mac: link.id, $0) } : nil
        let options = next == nil && taking == nil ? its ?? [] : app.options(in: box, of: next ?? taking)
        let canStop = chat != nil && state.map { PhoneText.canStop($0) } == true, ends: CGFloat = canStop && !isEmpty ? 96 : 52
        // On a phone on its side, over the keyboard, there is room for the files or for how it works.
        let isTight = height == .compact && isOverKeyboard && app.hasFiles(in: box)
        // How it works, once there is something to send, or it was asked for. An agent that was picked for the next message stays in sight.
        // Another agent can take over, or was picked to. That's all there is to pick where its own can't open the chat.
        let mayGoOn = chat.map { link.mayGoOn(from: $0) } == true, couldGoOn = chat.map { link.couldGoOn(from: $0) } == true
        let hasKeyboard = isOverKeyboard && isMine, hasChips = !isTight && (next != nil || (!options.isEmpty || couldGoOn || taking != nil) && ((isMine && keyboard > 0) || !isEmpty || setup == .who || setup == .mode))
        let name = next == nil && taking == nil ? state?.agentName ?? "" : app.name(of: next ?? taking)
        // An Aere there that takes no files: only who it is, and how it works.
        let hasAdd = link.takesFiles || !options.isEmpty || next != nil || couldGoOn || chat.map(link.changesFolders(in:)) == true
        // The card has the room of the keyboard.
        let asks = Binding { setup } set: { new in
            if new != setup, new != nil || !isWriting { Keyboard.putAway() }
            setup = new
        }
        let steps = state?.steps ?? []
        // (Where somebody writes, and under a card, there is no room for him.)
        let cueComes = link.isCurrent && state?.status == "working" && state?.turnSeconds != nil && state?.ask == nil && hasRoomAbove && !isOverKeyboard && setup == nil && height != .compact
        let isProjectChat = chat.flatMap { link.chats[$0] }.map { $0.project != RemoteWire.noProject && !$0.state.isCoordinator } == true
        let hasBottomSteps = !steps.isEmpty && !isProjectChat
        // The to-do list he looks over leaves at once as the keyboard comes: he would hang in the air.
        let isCueAlone = hasKeyboard && hasBottomSteps
        let maySend = !isEmpty && app.coming[box]?.isEmpty != false && chat.map(link.isTakingBack) != true && (next == nil || mayGoOn)
        let sendIt: () -> Void = {
            if app.runsCommand(in: box, open: { asks.wrappedValue = $0 }) { return }
            // (As any other message: the keyboard stays.)
            let text = app.spelled(draft, in: box)
            if let chat, next != nil {
                draft = ""
                app.goOn(from: chat, in: box, with: text)
            } else {
                send(text)
                draft = ""
            }
        }
        let fieldLines = 1...(isTight ? 1 : height == .compact ? 3 : 8)
        let fieldKeys: (BoxKey) -> Bool = { app.press($0, in: box, setup: setup, open: { asks.wrappedValue = $0 }) { if maySend { sendIt() } } }
        let fieldPasted: ([PickedFile]) -> Void = { app.paste($0, in: box, on: link) }
        VStack(alignment: .leading, spacing: 5) {
            // Project threads show the approved top pinned Tasks pill in `ThreadTopBar`; keep bottom `StepsChip` only for plain chats.
            if hasBottomSteps, !hasKeyboard { StepsChip(steps: steps, setup: asks).padding(.trailing, 60).transition(.leavesAtOnce) }
            InkBar {
                VStack(alignment: .leading, spacing: 0) {
                    if let activeReply = replyTo?.sanitized() {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 1.25)
                                .fill(Color.signal)
                                .frame(width: 2.5, height: 18)
                            Text(activeReply.speaker.isEmpty ? "Message" : activeReply.speaker)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.ink)
                                .lineLimit(1)
                            Text(activeReply.excerpt)
                                .font(.caption)
                                .foregroundStyle(Color.inkSoft)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { replyTo = nil }
                            } label: {
                                PenMark(.close, side: 12, weight: 2.6)
                                    .foregroundStyle(Color.inkSoft)
                                    .frame(width: 32, height: 32)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.press)
                            .accessibilityLabel("Cancel reply")
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                        .transition(.opacity)
                        .closesByEscape {
                            withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { replyTo = nil }
                        }
                    }
                    FileTiles(box: box)
                    ComposerField(text: $draft, placeholder: placeholder, accessibilityLabel: placeholder, lineLimit: fieldLines, isFocused: isWriting, showsCommands: setup == .commands, staysWriting: { app.goesOnWriting(in: box, setup: setup) }, onFocus: { isWriting = $0 }, onKey: fieldKeys, fileRoom: { app.room(in: box) }, onPasteImages: fieldPasted)
                        // Made anew for another size of letters: it kept the height it had for larger ones.
                        .id(textSize)
                        .onChange(of: textSize) { if isWriting { Task { isWriting = true } } }
                        .padding(.top, 14).padding(.bottom, hasChips ? 6 : 14).frame(maxWidth: .infinity, minHeight: hasChips ? nil : Floating.height, alignment: .leading)
                        .padding(.leading, hasAdd && !hasChips ? 46 : 18)
                        // (Send is there.)
                        .padding(.trailing, hasChips ? 17 : ends)
                        // Above and below the line too.
                        .background { Color.clear.contentShape(.rect).onTapGesture { isWriting = true } }
                    if hasChips {
                        SetupChips(name: app.isSignedOut(next) ? "Sign in to \(name)" : name, options: options, setup: asks) { if let agent { AgentMark(kind: agent, side: 19) } }
                            // Room for Stop and Send from the start: they come and go, and the chips keep their place and what they say.
                            .disabled(!link.isOn).allowsHitTesting(taking == nil).padding(.leading, hasAdd ? 42 : 7).padding(.trailing, chat == nil ? 52 : 96)
                            .modifier(ComesLate(waits: isMine || setup == .who || setup == .mode)).transition(.leavesAtOnce)
                    }
                }
                .overlay(alignment: .bottomLeading) { if hasAdd { AddButton(setup: asks, height: hasChips ? 48 : tall) } }
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: -8) {
                        // What is written while it works waits in line. Stop stays beside it.
                        if canStop, let chat { StopButton(link: link, chat: chat, isQuiet: !isEmpty, height: hasChips ? 48 : tall, hasKey: app.isOnTop(box) && (app.panel == nil || isMine)).transition(.scale(scale: 0.6).combined(with: .opacity)) }
                        if !canStop || !isEmpty {
                            SendButton(isOn: maySend, height: hasChips ? 48 : tall, action: sendIt).transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .animation(.fade, value: isEmpty)
                    .animation(.fade, value: canStop)
                }
            }
            .setupCard(asks, link: link, chat: chat, box: box, isBelowTitle: true)
            .offersCommands(in: box, isWriting: isWriting, setup: $setup)
            if !hasKeyboard, !isOverKeyboard || height != .compact { WhereLine(link: link, chat: chat, setup: asks).transition(.leavesAtOnce) }
        }
        // (Behind the to-do list where there is one: that has some air above it.)
        .background(alignment: .topLeading) { if let cue { HomeCueView(view: cue.back, isAway: isCueAlone).frame(width: 150, height: HomeCue.Place.box.edge).offset(y: (!hasBottomSteps || hasKeyboard ? 0 : 4) - HomeCue.Place.box.edge).accessibilityHidden(true) } }
        .overlay(alignment: .topLeading) { if let cue { HomeCueView(view: cue.front, isAway: isCueAlone).frame(width: 150, height: HomeCue.Place.box.edge).offset(y: (!hasBottomSteps || hasKeyboard ? 0 : 4) - HomeCue.Place.box.edge).allowsHitTesting(false).accessibilityHidden(true) } }
        .task(id: cueComes) {
            if cue == nil { cue = HomeCue(.box) }
            // Once the box has come to rest: he doesn't ride on it as the keyboard goes.
            if cueComes { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            cue?.show(.init(working: cueComes ? [own] : []))
        }
        .task(id: cue == nil) { await cue?.live() }
        .animation(Feel.panel.moving(isCalm) ?? .fade, value: steps.isEmpty)
        // A new turn begins without one.
        .onChange(of: steps.isEmpty) { if steps.isEmpty, setup == .steps { setup = nil } }
        // (What comes and goes with the keyboard has no motion of its own: it takes the keyboard's.)
        .standsAtBottom(inset: ChatLayout.inset, widest: ChatLayout.maxWidth)
        .onChange(of: setup != nil) { if setup != nil { app.openCard = (own, { setup = nil }) } else if app.openCard?.box == own { app.openCard = nil } }
        .background { if app.isAtRest(at: box) { ShortcutKey(name: "Write", key: .return, with: []) { isWriting = true } } }
        .onChange(of: isWriting) {
            guard isWriting else {
                // (With a real keyboard there may never have been one on the screen, which would go.)
                if isMine, keyboard == 0 { app.writer = nil }
                return
            }
            // From the box beside it: the keyboard stays, and they have a motion of their own.
            let stays = setup == .commands ? setup : nil
            app.leaveCommands()
            if keyboard > 0, app.writer != nil, !isMine { withAnimation(Feel.quiet.moving(isCalm)) { (app.writer, setup) = (own, stays) } } else { (app.writer, setup) = (own, stays) }
        }
        // (It is gone for a moment while the phone is turned.)
        .onChange(of: keyboard > 0) { if keyboard > 0 { if isWriting, app.writer == nil { app.writer = own } } else if isMine { app.writer = nil } }
        // The box beside this one has the keyboard now: a "/" that is looked for here isn't typed any more.
        .onChange(of: app.writer) { if setup == .commands, !isMine, app.writer != nil || app.writes != nil { setup = nil } }
        .onDisappear {
            if isMine { app.writer = nil }
            if app.openCard?.box == own { app.openCard = nil }
            // Back on the page he comes as at the beginning.
            cue?.show(.init())
        }
        // Left in the field, iOS brings the keyboard back with this page, but over the bar: nothing makes room for it then.
        .onChange(of: app.path) {
            // (Another agent goes on with this one: the page is the same.)
            if let chat, app.picksUp == chat, app.path.last == .chat(mac: link.id, project: RemoteWire.noProject, chat) { return setup = nil }
            (isWriting, setup) = (false, nil)
        }
        // A question opened over this page.
        .onChange(of: app.asking) { if app.asking != nil { (isWriting, setup) = (false, nil) } }
    }
}

private extension AnyTransition {
    /// The box grows or shrinks over it.
    static var leavesAtOnce: AnyTransition { .asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.06))) }
}

/// The chips are at once where they will be, which is below the box until it has grown: they show a moment later. (iOS moves the box, with
/// the keyboard, and no transition runs in that.)
private struct ComesLate: ViewModifier {
    @State private var isIn: Bool

    /// `waits`: not with the page, which brings them along.
    init(waits: Bool) { _isIn = State(initialValue: !waits) }

    func body(content: Content) -> some View {
        content.opacity(isIn ? 1 : 0).onAppear { withAnimation(.fade.delay(0.12)) { isIn = true } }
    }
}

/// Where Send is, while something runs, and beside it once there is something to send.
private struct StopButton: View {
    let link: PhoneLink
    let chat: UUID
    /// Send is beside it.
    let isQuiet: Bool
    let height: CGFloat
    /// A real keyboard's ⌘. is for this one.
    let hasKey: Bool
    @State private var isAsking = false
    @State private var isSending = false
    @State private var problem: String?

    var body: some View {
        Button { isAsking = true } label: {
            PenMark(.stop, side: 19, weight: 2.7).foregroundStyle(isQuiet ? Color.ink : .card).frame(width: 38, height: 38).background(Color.ink.opacity(isQuiet ? 0.1 : 1), in: .rect(cornerRadius: 12, style: .continuous))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: 52, height: height).contentShape(.rect)
        }
        .buttonStyle(.press)
        .keyboardShortcut(hasKey ? KeyboardShortcut(".", modifiers: .command) : nil)
        .disabled(isSending || !link.isOn)
        .accessibilityLabel("Stop")
        .alert("Stop it?", isPresented: $isAsking) {
            Button("Stop") {
                isSending = true
                Task {
                    problem = await link.press { .stop(id: $0, chat: chat) }
                    isSending = false
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("It may still be running", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) { Button("OK") {} } message: { Text(problem ?? "") }
        .inkQuestion()
        .coversPages(isAsking || problem != nil)
    }
}

extension View {
    /// Keeps `chat` coming from the Mac while this is on screen.
    func watching(_ chat: UUID?, on link: PhoneLink) -> some View { modifier(Watching(chat: chat, link: link)) }
}

private struct Watching: ViewModifier {
    let chat: UUID?
    let link: PhoneLink
    @State private var watched: UUID?
    @State private var isOnScreen = false

    func body(content: Content) -> some View {
        content
            .onAppear { isOnScreen = true; change(to: chat) }
            .onDisappear { isOnScreen = false; change(to: nil) }
            // The coordinator's chat is there once its first message arrived.
            .onChange(of: chat) { if isOnScreen { change(to: chat) } }
            // Set up again with this page open: the new line hasn't been asked for it.
            .onChange(of: ObjectIdentifier(link)) {
                watched = nil
                if isOnScreen { change(to: chat) }
            }
    }

    private func change(to new: UUID?) {
        guard watched != new else { return }
        let old = watched
        watched = new
        // The new one first: a page of the same chat may be taking over.
        if let new { link.watch(new) }
        // And the old one a moment later: when the phone is turned, this page goes before the one that takes over comes.
        if let old { Task { link.unwatch(old) } }
    }
}
