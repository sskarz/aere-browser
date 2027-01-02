//
//  HoldMenu.swift
//  Aere Agents
//
//  What pressing and holding something offers: a small card that grows out from under the finger. A thread or a chat is renamed, resolved,
//  closed or deleted with it, a project renamed, muted, put away or deleted, a message is copied or shared. Deleting is asked for in the card itself.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

/// One line of it.
struct HoldAct: Identifiable {
    let name: String
    let icon: PenIcon
    /// Asked first, in the same card: it can't be undone.
    var question: String?
    /// The card shows a tick before it goes: nothing else on screen says that it was done.
    var ticks = false
    /// What it asks isn't a loss.
    var isMild = false
    /// Takes a while: the card stays, shows that it is under way, and ticks when it is done. Returns false when it wasn't.
    var works: (() async -> Bool)?
    let run: () -> Void
    var id: String { name }
}

/// The card, and what it is about.
struct Held {
    let id = UUID()
    /// On the screen.
    let frame: CGRect
    let finger: CGPoint
    let acts: [HoldAct]
    /// It opens with this one's question.
    var asks: HoldAct?
    /// What could be done by now: it is another row's by then, or gone.
    let now: () -> [HoldAct]
}

/// A thread, chat, project or artifact whose name is typed over, and where: the same one can be on screen twice.
struct Naming: Equatable {
    enum Place { case side, projects, threads, artifacts, top }
    let chat: UUID
    let place: Place
}

// MARK: - What is held

extension View {
    /// `acts` is asked when the finger has rested. Empty: nothing opens, and the press is an ordinary one.
    func holds(_ acts: @escaping () -> [HoldAct]) -> some View { modifier(Holds(acts: acts)) }
}

private struct Holds: ViewModifier {
    let acts: () -> [HoldAct]
    @State private var held: UUID?
    @State private var last = Last()
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm
    /// Not observed: it changes with every frame of a scroll. An open card asks it what can be done by now: an answer gets longer meanwhile.
    private final class Last {
        var frame = CGRect.zero
        var acts: () -> [HoldAct] = { [] }
    }

    func body(content: Content) -> some View {
        last.acts = acts
        return content
            // (Of something tall the end would move over what is below it.)
            .scaleEffect(held != nil && held == app.held?.id && !isCalm && last.frame.height <= 130 ? 1.02 : 1)
            .animation(Feel.panel.moving(isCalm), value: app.held?.id)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { last.frame = $0 }
            .gesture(FingerRest(begins: { !acts().isEmpty }) { open(acts(), at: $0) })
            .accessibilityActions {
                ForEach(acts()) { act in
                    Button(act.name) { if act.question == nil { act.run() } else { open([act], at: CGPoint(x: last.frame.midX, y: last.frame.midY), asks: act) } }
                }
            }
    }

    private func open(_ acts: [HoldAct], at finger: CGPoint, asks: HoldAct? = nil) {
        guard !acts.isEmpty else { return }
        // (The keyboard stays: without it the page would move away from under the card.)
        let new = Held(frame: last.frame, finger: finger, acts: acts, asks: asks, now: { [last] in last.acts() })
        (held, app.held) = (new.id, new)
    }
}

/// A finger that rests where it is. What it is on isn't pressed then.
private struct FingerRest: UIGestureRecognizerRepresentable {
    let begins: () -> Bool
    /// Where, on the screen.
    let rested: (CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Judge { Judge(begins: begins) }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.4
        press.delegate = context.coordinator
        return press
    }

    func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context: Context) { context.coordinator.begins = begins }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        if press.state == .began { rested(context.converter.location(in: .global)) }
    }

    final class Judge: NSObject, UIGestureRecognizerDelegate {
        var begins: () -> Bool
        init(begins: @escaping () -> Bool) { self.begins = begins }
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool { begins() }
        /// A button waits until the finger is up before it is pressed, so this one gets its turn. Scrolling and swipes don't wait.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { !(other is UIPanGestureRecognizer) }
    }
}

// MARK: - The card

struct HoldCard: View {
    let held: Held
    @State private var isOpen = false
    @State private var asks: HoldAct?
    @State private var done: String?
    @State private var isUnderWay = false
    @State private var size = CGSize.zero
    /// Below or above, as it opened: with other words in it, it doesn't change sides.
    @State private var opensBelow: Bool?
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 212
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.verticalSizeClass) private var height

    init(held: Held) {
        self.held = held
        _asks = State(initialValue: held.asks)
    }

    var body: some View {
        let now = held.now()
        // What it is about is gone, or something else was done to it meanwhile.
        let isPast = !isUnderWay && done == nil && !(asks.map { [$0] } ?? held.acts).allSatisfy { act in now.contains { $0.name == act.name } }
        GeometryReader { space in
            let all = space.frame(in: .global), finger = CGPoint(x: held.finger.x - all.minX, y: held.finger.y - all.minY)
            // Something small stays in sight, above or below the card. Of a long answer that is where the finger is.
            let isTall = held.frame.height > 130, top = isTall ? finger.y - 14 : held.frame.minY - all.minY, bottom = isTall ? finger.y + 14 : held.frame.maxY - all.minY
            let isBelow = opensBelow ?? true
            let y = max(8, isBelow ? min(bottom + 10, space.size.height - 8 - size.height) : top - 10 - size.height), x = place(finger.x, in: space)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(isOpen ? 0.18 : 0).contentShape(.rect.inset(by: -200)).ignoresSafeArea().onTapGesture { close() }.accessibilityHidden(true)
                card
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
                        // It opens once it is known where it goes.
                        guard size == .zero else { return withAnimation(Feel.quiet.moving(isCalm)) { size = new } }
                        (size, opensBelow) = (new, bottom + 10 + new.height < space.size.height - 8)
                        if isPast { return app.held = nil }
                        withAnimation(isCalm ? .fade : Feel.panel.animation) { isOpen = true }
                    }
                    .scaleEffect(isOpen || isCalm ? 1 : 0.55, anchor: UnitPoint(x: size.width > 0 ? (finger.x - x) / size.width : 0.5, y: isBelow ? 0 : 1))
                    .opacity(isOpen ? 1 : 0)
                    .offset(x: x, y: y)
            }
            // Unfolded or turned: what it is about is somewhere else then.
            .onChange(of: space.size.width) { close() }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: isOpen) { _, isOpen in isOpen }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .closesByEscape { close() }
        .onChange(of: isPast) { if isPast { close() } }
        // An alert that was tapped opens its thread.
        .onChange(of: app.path) { close() }
        .onChange(of: app.tab) { close() }
    }

    /// Under the finger, inside the screen, and on one side of the bend of a half open phone.
    private func place(_ finger: CGFloat, in space: GeometryProxy) -> CGFloat {
        var from: CGFloat = 12, to = space.size.width - 12
        if let bend = space.upright { if finger < bend.midX { to = bend.minX - 12 } else { from = bend.maxX + 12 } }
        return min(max(from, finger - size.width / 2), max(from, to - size.width))
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let asks {
                // (What is merged is what was shown.)
                Text((asks.works == nil ? held.now().first { $0.name == asks.name }?.question : nil) ?? asks.question ?? "").font(.subheadline).soft().fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 4)
                row(done == asks.id ? .check : asks.icon, asks.name, isRed: !asks.isMild, isUnderWay: isUnderWay) { go(asks) }
                if asks.works == nil { row(.back, "Keep") { close() } } else { row(.back, isUnderWay || done != nil ? "Close" : "Not Now") { close() } }
            } else {
                ForEach(held.acts) { act in
                    row(done == act.id ? .check : act.icon, act.name, isRed: act.question != nil && !act.isMild) { press(act) }
                }
            }
        }
        .id(asks?.id)
        .transition(.opacity)
        .padding(6)
        .frame(width: min(300, width), alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .onInk(corner: 18, shadow: 4)
        .animation(.fade, value: asks?.id)
    }

    private func row(_ icon: PenIcon, _ name: String, isRed: Bool = false, isUnderWay: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if isUnderWay { LoopMark(side: 20).accessibilityLabel("Under way").transition(.opacity) } else { PenMark(icon, side: 20).id(icon).transition(.opacity) }
                Text(name).bold()
            }
            .foregroundStyle(isRed ? Color.signal : .ink)
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
    }

    private func press(_ act: HoldAct) {
        guard done == nil, !isUnderWay else { return }
        if act.question != nil {
            // On its side a phone has no room for a question above the keyboard.
            if height == .compact { Keyboard.putAway() }
            return asks = act
        }
        if act.works != nil { return go(act) }
        (held.now().first { $0.name == act.name } ?? act).run()
        guard act.ticks else { return close() }
        tick(act)
    }

    private func tick(_ act: HoldAct) {
        withAnimation(.fade) { (isUnderWay, done) = (false, act.id) }
        Task {
            try? await Task.sleep(for: .milliseconds(550))
            close()
        }
    }

    /// What was asked first.
    private func go(_ act: HoldAct) {
        guard done == nil, !isUnderWay else { return }
        guard let works = act.works else {
            close()
            return act.run()
        }
        withAnimation(.fade) { isUnderWay = true }
        // (It goes on when the card is closed meanwhile.)
        Task { if await works() { tick(act) } else { close() } }
    }

    private func close() {
        guard isOpen else { return }
        withAnimation(.easeOut(duration: 0.14), completionCriteria: .logicallyComplete) { isOpen = false } completion: { if app.held?.id == held.id { app.held = nil } }
    }
}

// MARK: - A name that is typed over

/// The words are the app's (`AppModel.newName`): a row that moves to another group, or a phone that is unfolded, makes this field anew.
struct NameField: View {
    let name: String
    /// Once, with what is written then: also when the keyboard is put away.
    let done: (String) -> Void
    @State private var picked: TextSelection?
    @State private var id = UUID()
    @State private var last = Last()
    @FocusState private var isOn: Bool
    private let app = AppModel.shared
    /// Not observed: it changes with every frame of a scroll.
    private final class Last { var frame = CGRect.zero }

    var body: some View {
        @Bindable var app = app
        TextField(text: $app.newName, selection: $picked) { Text("Name") }
            .focused($isOn)
            .submitLabel(.done)
            .onSubmit {
                // Before the field goes: one that leaves with the focus takes it back.
                Keyboard.putAway()
                finish()
            }
            .onAppear {
                app.nameField = .init(id: id, frame: last.frame) { [app] in done(app.newName) }
                isOn = true
            }
            // Its row is gone. One that only moved has a new field by then.
            .onDisappear { Task { [app, id] in
                try? await Task.sleep(for: .milliseconds(100))
                if app.nameField?.id == id { app.endNaming() }
            } }
            .onChange(of: isOn) {
                guard isOn else { return finish() }
                // (Before it has the focus nothing can be selected in it.)
                let words = app.newName
                if words == app.nameWas { picked = TextSelection(range: words.startIndex..<words.endIndex) }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                last.frame = $0
                if app.nameField?.id == id { app.nameField?.frame = $0 }
            }
            .accessibilityLabel("Name")
    }

    private func finish() { if app.nameField?.id == id { app.endNaming() } }
}

/// The one that is typed in.
struct NamedField {
    let id: UUID
    /// On the screen.
    var frame: CGRect
    let done: () -> Void
}

extension View {
    /// A tap beside the field that a name is typed in ends it, and does what it does besides.
    func endsNaming() -> some View { modifier(EndsNaming()) }
}

private struct EndsNaming: ViewModifier {
    private let app = AppModel.shared

    func body(content: Content) -> some View {
        content.simultaneousGesture(SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
            guard let field = app.nameField, !field.frame.insetBy(dx: -12, dy: -12).contains(tap.location) else { return }
            Task {
                // Another field that was tapped has the keyboard by then.
                try? await Task.sleep(for: .milliseconds(60))
                guard app.nameField?.id == field.id else { return }
                Keyboard.putAway()
                app.endNaming()
            }
        }, including: app.naming == nil ? .subviews : .all)
    }
}

// MARK: - Threads, chats and messages

extension AppModel {
    /// Empty: its Mac can't be asked now, or its Aere is too old for that.
    func acts(for thread: RemoteThread, of project: UUID, on link: PhoneLink, in place: Naming.Place) -> [HoldAct] {
        // (A card asks again while it is open.)
        let id = thread.id, now = link.thread(id) ?? thread, isPlain = project == RemoteWire.noProject
        guard link.mayEdit(id), naming?.chat != id else { return [] }
        let settle = isPlain ? HoldAct(name: "Close", icon: .close) { self.edit(id, .close, on: link) }
            : now.group == "resolved" ? HoldAct(name: "Reopen", icon: .reload) { self.edit(id, .reopen, on: link) }
            : HoldAct(name: "Resolve", icon: .check) { self.edit(id, .resolve, on: link) }
        // By its name: its row may be somewhere else by the time that it is answered.
        let name = short(now.title), asks = "Delete \u{201C}\(name)\u{201D} for good?"
        return [HoldAct(name: "Rename", icon: .pencil) { self.startNaming(Naming(chat: id, place: place), now.title) }] + (now.merge.map { [bring($0, of: now, of: project, on: link, in: place)] } ?? []) + [settle,
                HoldAct(name: "Delete", icon: .bin, question: ["working", "needsYou"].contains(now.group) ? "It isn\u{2019}t finished. \(asks)" : asks) { self.edit(id, .delete, on: link) }]
    }

    func short(_ name: String) -> String { name.count > 40 ? name.prefix(40).trimmingCharacters(in: .whitespaces) + "\u{2026}" : name }

    /// Its work into the project's folder, or what it is asked for first.
    private func bring(_ merge: RemoteMerge, of thread: RemoteThread, of project: UUID, on link: PhoneLink, in place: Naming.Place) -> HoldAct {
        if let asks = merge.asks {
            return HoldAct(name: "Fix Conflicts", icon: .twig) {
                link.suggest(asks, project: project, chat: thread.id)
                // (From the sidebar its project isn't below it yet.)
                if place == .side { self.show([.project(mac: link.id, project), .chat(mac: link.id, project: project, thread.id)]) } else { self.openThread(thread.id, of: project, on: link.id) }
            }
        }
        let commits = merge.commits == 1 ? "1 commit" : "\(merge.commits) commits"
        return HoldAct(name: "Bring In", icon: .twig, question: "Merge \(commits) into \(merge.into) on \(link.name)?", isMild: true, works: {
            let problem = await link.bringIn(thread.id, merge)
            if let problem { self.editProblem = problem }
            return problem == nil
        }) {}
    }

    func edit(_ chat: UUID, _ edit: RemoteChatEdit, on link: PhoneLink) {
        if edit == .close || edit == .delete { leave(chat) }
        Task { if let problem = await link.edit(chat, edit) { editProblem = problem } }
    }

    func startNaming(_ new: Naming, _ name: String) {
        if nameField != nil {
            Keyboard.putAway()
            endNaming()
        }
        (newName, nameWas, naming) = (name, name, new)
        // Its row isn't there any more: no field came for it, and none ends it.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if naming == new, nameField == nil { naming = nil }
        }
    }

    /// Once for each field, with what is written then: whatever ended it.
    func endNaming() {
        guard let field = nameField else { return }
        nameField = nil
        field.done()
    }

    /// Typed over in place. An empty one keeps the name it had.
    func rename(_ chat: UUID, _ name: String, on link: PhoneLink) {
        if naming?.chat == chat { naming = nil }
        // Nothing typed: the Mac may have another name for it by now.
        guard name != nameWas else { return }
        edit(chat, .rename(name), on: link)
    }

    /// Of a project. Empty: as for a thread.
    func acts(for project: RemoteProject, on link: PhoneLink, in place: Naming.Place) -> [HoldAct] {
        // (As for a thread.)
        let id = project.id, now = link.project(id) ?? project
        guard link.mayChange(project: id), naming?.chat != id else { return [] }
        func change(_ what: PhoneLink.ProjectChange) { Task { if let problem = await link.change(project: id, what) { editProblem = problem } } }
        return [HoldAct(name: "Rename", icon: .pencil) { self.startNaming(Naming(chat: id, place: place), now.name) },
                now.isMuted == true ? HoldAct(name: "Unmute", icon: .bell) { change(.mute(false)) } : HoldAct(name: "Mute", icon: .mute) { change(.mute(true)) },
                HoldAct(name: "Settings", icon: .gear) { self.showSettings(of: id, on: link.id) },
                HoldAct(name: "Archive", icon: .stack, question: "Archive \u{201C}\(short(now.name))\u{201D}?" + (link.setsUpProjects ? "" : " You can bring it back on \(link.name)."), isMild: link.setsUpProjects) {
                    self.leave(project: id)
                    change(.archive)
                }] + (link.setsUpProjects ? [HoldAct(name: "Delete", icon: .bin, question: deleting(now)) {
                    self.leave(project: id)
                    change(.delete)
                }] : [])
    }

    /// (Its folders are never touched.)
    private func deleting(_ project: RemoteProject) -> String {
        let isWorking = (project.threads + (project.coordinator.map { [$0] } ?? [])).contains { $0.group == "working" }
        return (isWorking ? "An agent is still working. " : "") + "Delete \u{201C}\(short(project.name))\u{201D}, its chats and what they made for good? Your folders stay."
    }

    /// Of one that is archived.
    func acts(forArchived project: RemoteProject, on link: PhoneLink) -> [HoldAct] {
        guard link.mayChangeArchived, link.archived.contains(where: { $0.id == project.id }) else { return [] }
        func change(deletes: Bool) { Task { if let problem = await link.change(archived: project.id, deletes: deletes) { editProblem = problem } } }
        return [HoldAct(name: "Bring Back", icon: .undo) { change(deletes: false) }, HoldAct(name: "Delete", icon: .bin, question: deleting(project)) { change(deletes: true) }]
    }

    /// Typed over in place, as a thread's.
    func rename(project: UUID, _ name: String, on link: PhoneLink) {
        if naming?.chat == project { naming = nil }
        guard name != nameWas else { return }
        Task { if let problem = await link.change(project: project, .rename(name)) { editProblem = problem } }
    }

    /// Of a message, or an answer.
    func acts(for text: String) -> [HoldAct] {
        let text = PhoneText.shared(text)
        return [HoldAct(name: "Copy", icon: .copy, ticks: true) { UIPasteboard.general.string = text }, HoldAct(name: "Share", icon: .share) { self.share(text) }]
    }

    /// Of a message that waits in line on its Mac.
    func acts(for waiting: PhoneLink.Waiting, in chat: RemoteChat, on link: PhoneLink, as message: UUID? = nil) -> [HoldAct] {
        guard link.isOn, waiting.held != nil else { return [] }
        func act(_ name: String, _ icon: PenIcon, _ edit: RemoteQueueEdit) -> HoldAct {
            HoldAct(name: name, icon: icon) { withAnimation(.fade) { link.change(waiting, in: chat, edit, as: message) { if let problem = $0 { self.editProblem = problem } } } }
        }
        return [act("Send Now", .send, .sendNow)] + (link.mayTakeBack(waiting, as: message) ? [act("Edit", .pencil, .takeBack)] : []) + acts(for: waiting.displayBody) + [act("Remove", .bin, .remove)]
    }

    /// Of a message that waits here until its agent is signed in.
    func acts(forWaiting message: PhoneLink.Outgoing, on link: PhoneLink) -> [HoldAct] {
        (link.isOn ? [HoldAct(name: "Send Now", icon: .send) { link.sendNow(message.id) }] : [])
            + [HoldAct(name: "Edit", icon: .pencil) { self.takeBack(message, on: link, edits: true) }] + acts(for: AgentMessageReply.displayText(from: message.text, replyTo: message.replyTo))
            + [HoldAct(name: "Remove", icon: .bin) { self.takeBack(message, on: link) }]
    }

    /// iOS's own sheet. (A `ShareLink` would go with the card it is in.)
    private func share(_ text: String) { share([text]) }

    /// As a file of that name, which is there until the sheet is gone. False: it can't be written.
    func share(_ data: Data, named name: String) -> Bool {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shared-" + UUID().uuidString, isDirectory: true), file = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch { return false }
        return share([file]) { try? FileManager.default.removeItem(at: folder) }
    }

    /// The app was ended while one was shared, or iOS never said that the sheet was gone.
    nonisolated static func tidyShared() {
        let files = FileManager.default, all = (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for folder in all where folder.lastPathComponent.hasPrefix("shared-") { try? files.removeItem(at: folder) }
    }

    @discardableResult
    private func share(_ items: [Any], done: @escaping () -> Void = {}) -> Bool {
        let window = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        // (Over an alert or another sheet it would never come.)
        guard let root = window?.rootViewController, root.presentedViewController == nil else {
            done()
            return false
        }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in done() }
        sheet.popoverPresentationController?.sourceView = root.view
        // (VoiceOver has no finger there.)
        let from = held?.finger ?? CGPoint(x: root.view.bounds.midX, y: root.view.bounds.midY)
        sheet.popoverPresentationController?.sourceRect = CGRect(origin: from, size: CGSize(width: 1, height: 1))
        root.present(sheet, animated: true)
        return true
    }
}
