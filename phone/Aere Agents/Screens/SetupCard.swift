//
//  SetupCard.swift
//  Aere Agents
//
//  How an agent works, and where: chips in the message box, a line below it, and one card over the box for whatever is pressed there. A press
//  counts at once, there is nothing to save. All of it is what that Mac says its agents offer (`RemoteOption`), nothing here knows a model.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

/// What the card asks.
enum Setup: Hashable {
    /// What goes with the message.
    case add
    /// Which agent, and how it works.
    case who
    /// What it may do by itself.
    case mode
    case mac
    /// The one a new project begins in. A chat's are in `add`.
    case folder
    /// Where a chat runs can't be changed: a new one there instead.
    case again
    /// How full a chat is, and what is left of its agent's plan.
    case usage
    /// What "/" offers.
    case commands
    /// The agent's own to-do list.
    case steps
}

extension RemoteOption {
    /// Whether this boolean option can be toggled from a phone (`RemotePhoneLimits.mayPick` fails closed on empty `choices`).
    var canToggleBoolean: Bool {
        isBoolean == true && RemotePhoneLimits.mayPick("true", for: self) && RemotePhoneLimits.mayPick("false", for: self)
    }

    /// What can be picked from here, and what is picked now.
    var offered: [Choice] {
        if canToggleBoolean { return [Choice(value: "false", name: "Off"), Choice(value: "true", name: "On")] }
        return choices.filter { $0.onlyThere != true || $0.value == value }
    }

    /// Concise value shown in chips and rows, handling boolean toggles even without explicit choices.
    var displayValue: String {
        if isBoolean == true { return value == "true" ? "On" : "Off" }
        return choice.map { Self.short($0.name) } ?? value
    }

    /// "Claude Opus 5 (recommended)" and "OpenCode / Big Pickle": without what is said around the name.
    static func short(_ name: String) -> String {
        let last = name.range(of: " / ", options: .backwards).map { name[$0.upperBound...] } ?? name[...]
        return String(last.range(of: " (").map { last[..<$0.lowerBound] } ?? last)
    }

    /// "Ask for approval" as "Ask", where the box has no room for it. The same words as on the Mac.
    static func brief(_ name: String, look: AgentModeLook?) -> String {
        let name = short(name)
        guard name.count > 11 else { return name }
        return switch look {
        case .reads: "Read"
        case .asks: "Ask"
        case .edits: "Edit"
        case .checks: "Auto"
        case .free: "Full"
        case nil: name
        }
    }

    /// How much it thinks, beside the model's name. Nil for the agent's own default: "Opus Default" says nothing.
    var level: String? { choice.map { Self.level($0.name) }.flatMap { ["", "default"].contains($0.lowercased()) ? nil : $0 } }

    /// "high" as "High", however an agent writes it.
    static func level(_ name: String) -> String { let name = short(name); return name.prefix(1).uppercased() + name.dropFirst() }
}

extension [RemoteOption] {
    /// What pays for the model that is picked.
    var pay: AgentPay? { first { $0.kind == "model" }?.choice?.pay }
}

// MARK: - In the box

/// What goes with the message. It turns into a cross while its card is open.
struct AddButton: View {
    @Binding var setup: Setup?
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        Button { setup = setup == .add ? nil : .add } label: {
            PenMark(.plus, side: 20, weight: 2.6).rotationEffect(.degrees(setup == .add ? 45 : 0)).frame(width: 48, height: height).contentShape(.rect)
                .animation(Feel.quiet.moving(isCalm), value: setup == .add)
        }
        .buttonStyle(.press)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityLabel("Add")
    }
}

/// Who does it and how: the model with how much it thinks, and what it may do by itself.
struct SetupChips<Mark: View>: View {
    /// Without a model to show.
    let name: String
    let options: [RemoteOption]
    @Binding var setup: Setup?
    @ViewBuilder var mark: Mark
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let model = options.first { $0.kind == "model" }?.choice, mode = options.first { $0.kind == "mode" }?.choice
        let others = options.filter { $0.kind != "model" && $0.kind != "mode" && ($0.canToggleBoolean || ($0.isBoolean != true && !$0.choices.isEmpty)) }
        let primary = others.first { $0.kind == "thought_level" && $0.isBoolean != true } ?? others.first
        // Long names and large letters need the room: the marks that it opens go first, then how much it thinks, then all but a word of what it may do.
        ZStack(alignment: .leading) {
            ViewThatFits(in: .horizontal) {
                ForEach([2, 1, 0], id: \.self) { room in
                    HStack(spacing: 0) { chips(model, primary, others, mode, room: room) }
                }
                if !textSize.isAccessibilitySize { HStack(spacing: 0) { chips(model, primary, others, mode, room: 0, isBrief: true) } }
                // Side by side the largest leave "G…" of a name.
                if textSize.isAccessibilitySize { VStack(alignment: .leading, spacing: 0) { chips(model, primary, others, mode, room: 0, isStacked: true) } }
            }
            // Made anew for another agent: one that didn't fit for a while came back as wide as what it had said before, with its mark over "Auto".
            .id([name] + options.map(\.id))
            .transition(.inTurn)
        }
        .animation(.fade, value: options)
        .animation(.fade, value: name)
    }

    @ViewBuilder private func chips(_ model: RemoteOption.Choice?, _ primary: RemoteOption?, _ others: [RemoteOption], _ mode: RemoteOption.Choice?, room: Int, isStacked: Bool = false, isBrief: Bool = false) -> some View {
        // Beside what pays the largest left "Opu…" of a name: there it goes below it.
        let lines = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 8))
        let secondaryLabel: String? = primary.flatMap { option in
            if option.isBoolean == true { return option.value == "true" ? RemoteOption.short(option.name) : nil }
            return option.level
        }
        let spoken = others.map { option in
            option.kind == "thought_level" && option.isBoolean != true
                ? "Thinking: \(option.choice?.name ?? option.value)"
                : "\(option.name): \(option.displayValue)"
        }.joined(separator: ", ")
        chip("Picks who does it", isWhole: room == 2) {
            lines {
                HStack(spacing: 8) {
                    mark
                    Text(verbatim: model.map { RemoteOption.short($0.name) } ?? name).lineLimit(1).minimumScaleFactor(room == 0 ? 0.85 : 1).contentTransition(.opacity)
                }
                if let pay = model?.pay { PayTag(pay: pay) }
            }
            .padding(.vertical, isStacked && model?.pay != nil ? 5 : 0)
            if room > 0, let secondaryLabel { Text(verbatim: secondaryLabel).soft().lineLimit(1).contentTransition(.opacity).accessibilityHidden(true) }
        }
        .accessibilityValue(spoken)
        if let mode {
            let look = AgentModeLook(value: mode.value, name: mode.name)
            chip("Picks what it may do", opens: .mode, isWhole: room == 2) {
                if room > 0, let look { ModeMark(look: look, side: 17) }
                Text(verbatim: isBrief ? RemoteOption.brief(mode.name, look: look) : RemoteOption.short(mode.name)).lineLimit(1).contentTransition(.opacity)
            }
            .accessibilityLabel(Text(verbatim: RemoteOption.short(mode.name)))
            .foregroundStyle(look == .free ? Color.signal : .ink)
            .layoutPriority(1)
        }
    }

    private func chip(_ hint: String, opens asks: Setup = .who, isWhole: Bool, @ViewBuilder label: () -> some View) -> some View {
        Button { setup = setup == asks ? nil : asks } label: {
            HStack(spacing: 8) {
                label()
                if isWhole { PenMark(.down, side: 11, weight: 3).rotationEffect(.degrees(setup == asks ? 180 : 0)).opacity(0.7) }
            }
            .font(.system(.subheadline, design: .rounded, weight: .heavy))
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .background { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.ink.opacity(setup == asks ? 0.1 : 0)) }
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityHint(hint)
    }
}

// MARK: - Below the box

/// Where it runs: the Mac, and a new project's folder. (A chat's folders are behind the + in the box.)
struct WhereLine: View {
    let link: PhoneLink?
    var takesFolder = false
    var folder: RemoteFolders.Folder?
    /// The next new chat: all of it can be picked.
    var isNew = false
    /// The chat it is about. Nil: a new one.
    var chat: UUID?
    @Binding var setup: Setup?
    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var textSize
    private let app = AppModel.shared

    var body: some View {
        if let link {
            let pay = pay
            HStack(spacing: 0) {
                part(isNew ? .mac : .again, hint: isNew ? "Picks the Mac it runs on" : "Offers a new chat here") {
                    MacMark(link: link)
                    Text(verbatim: link.name)
                }
                .foregroundStyle(link.isOn ? Color.ink : .inkSoft)
                .accessibilityLabel("On \(link.name)\(link.isOn ? "" : link.trouble == nil ? ", connecting" : ", away")")
                // A long name, or large letters, share the room with the folder's: "fern" was only "f". A short one stays whole.
                .layoutPriority(link.name.count > 12 || textSize > .xLarge ? 0 : 1)
                if takesFolder, folder != nil || link.takesPicks {
                    part(.folder, hint: "Picks the folder it works in") {
                        PenMark(.folder, side: 16, weight: 2.4)
                        Text(verbatim: folder?.name ?? "Add folder").truncationMode(.middle)
                    }
                    .foregroundStyle(folder == nil ? Color.inkSoft : .ink)
                    .id(folder?.path)
                    .transition(.opacity)
                }
                if pay != nil || showsUsage { Spacer(minLength: 0) }
                // (A new one has it on the model, in the box.)
                if let pay {
                    Button { setup = setup == .who ? nil : .who } label: { PayTag(pay: pay).padding(.horizontal, 4).frame(minHeight: 30).contentShape(Rectangle().inset(by: -7)) }
                        .buttonStyle(.press)
                        .accessibilityLabel("Model, \(pay.name)")
                        .accessibilityHint("Picks the model")
                        .layoutPriority(2)
                        .transition(.opacity)
                }
                if let chat, showsUsage {
                    // Where the names need the room the ring says it alone.
                    UsageButton(link: link, chat: chat, hasWords: textSize <= .xLarge && width > 300, setup: $setup).fixedSize().transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.leading, 4)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .animation(.fade, value: link.id)
            .animation(.fade, value: folder)
            .animation(.fade, value: showsUsage)
            .animation(.fade, value: pay)
        }
    }

    /// Of a chat that runs. Not while another agent is about to take it over: that one's is on its chip.
    private var pay: AgentPay? {
        guard let link, let chat, app.nextAgent(of: chat) == nil else { return nil }
        return link.options(in: chat)?.pay
    }

    /// Something is known of it.
    private var showsUsage: Bool {
        guard let link, let chat, link.saysUsage else { return false }
        let agent = link.agent(of: chat) ?? link.thread(chat)?.agent ?? ""
        return link.fullness(of: chat) != nil || link.usage(ofChat: chat)?.spans.isEmpty == false || link.usage(of: agent)?.limits.contains(where: { !$0.meters.isEmpty }) == true
    }

    private func part(_ asks: Setup, hint: String, @ViewBuilder label: () -> some View) -> some View {
        Button { setup = setup == asks ? nil : asks } label: {
            HStack(spacing: 7) { label() }
                .font(.system(.footnote, design: .rounded, weight: .heavy))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minHeight: 30)
                // More to press than there is to see, down to the tabs.
                .contentShape(Rectangle().inset(by: -7))
        }
        .buttonStyle(.press)
        .accessibilityHint(hint)
    }
}

// MARK: - The card

struct SetupCard: View {
    let asks: Setup
    @Binding var setup: Setup?
    let link: PhoneLink?
    /// Nil: the next new chat.
    var chat: UUID?
    /// The one it stands on.
    let box: MessageBox
    /// How high it can be: never more than `most`.
    let room: CGFloat
    /// What a chat's usage unfolds is read as a whole, so it takes the room there is. The others are lists that scroll.
    private var most: CGFloat { asks == .usage ? 680 : 380 }

    /// A page further in: the choices of an option with many, or a folder.
    private enum Deep: Hashable {
        case option(String)
        /// `path` nil: where to begin.
        case folder(path: String?, name: String)
        /// The chat's folders and those it could have, then one of its own.
        case folders
        case mine(path: String, name: String)
    }
    @State private var deep: [Deep] = []
    @State private var isGoingBack = false
    /// What `deep` is about to be.
    @State private var next: [Deep] = []
    @State private var words = ""
    /// What that Mac said is in each folder, "" where to begin. One that didn't answer has a nil in it.
    @State private var looks: [String: RemoteFolders?] = [:]
    @State private var tall: CGFloat = 0
    /// "Tokens" was just unfolded.
    @State private var reveals = false
    @State private var headTall: CGFloat = 0
    /// Whether there was a folder to go without when one was taken: the list stays as it is until the card is gone.
    @State private var hadFolder: Bool?
    /// Given to the project from here: it says so itself a moment later.
    @State private var joined: Set<String> = []
    @State private var joinProblem: String?
    /// A mode in which the agent never asks was pressed.
    @State private var warning: FreeMode?
    @FocusState private var hasKeyboard: Bool
    private let app = AppModel.shared
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var isCalm

    /// Who the card is about when it isn't the chat's own agent: whoever gets a new chat, or this one's next message.
    private var to: Addressee? { chat == nil ? app.addressee(in: box) : app.nextAgent(of: chat) }
    private var options: [RemoteOption] { chat.flatMap { app.nextAgent(of: $0) == nil ? link?.options(in: $0) ?? [] : nil } ?? app.options(in: box, of: to) }
    private var wanted: String { words.trimmingCharacters(in: .whitespaces) }
    private func isWanted(_ name: String) -> Bool { wanted.isEmpty || name.localizedStandardContains(wanted) }

    /// A long list of steps opens at the one that is worked on.
    private var start: UnitPoint? {
        guard asks == .steps, let chat, let steps = link?.chats[chat]?.state.steps, steps.count > 1, let now = steps.firstIndex(where: { $0.state != RemoteStep.done }) else { return nil }
        return UnitPoint(x: 0, y: Double(now) / Double(steps.count - 1))
    }

    var body: some View {
        let away: CGFloat = isCalm ? 0 : isGoingBack ? -50 : 50
        VStack(spacing: 0) {
            // One piece: what is typed, the name and Choose each moved by themselves when the card got higher or lower.
            head.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headTall = $0 }.geometryGroup()
            // As high as what is in it. A long list scrolls, each page on its own.
            ZStack(alignment: .top) {
                ScrollViewReader { scroll in ScrollView {
                    VStack(alignment: .leading, spacing: 0) { page }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(7)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [deep] new in if deep == self.deep { tall = new } }
                        // (Not by a tap: after a command or a model the person writes on.)
                        .putsKeyboardAway(byTap: false)
                }
                .defaultScrollAnchor(start)
                .showsNewFolder()
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                // (No further than it has to.)
                .onChange(of: app.keyedCommand) { if asks == .commands, let name = app.keyedCommand { scroll.scrollTo(name) } }
                .onChange(of: app.showsTokens) { reveals = asks == .usage && app.showsTokens }
                // On a small phone what unfolds is below the card's edge: its row goes to the top.
                .onChange(of: tall) {
                    guard reveals else { return }
                    reveals = false
                    if tall > min(most, room) - headTall { withAnimation(Feel.quiet.moving(isCalm)) { scroll.scrollTo(TokensOfChat.place, anchor: .top) } }
                }
                }
                .id(deep)
                .transition(.asymmetric(insertion: .offset(x: away).combined(with: .opacity), removal: .offset(x: -away).combined(with: .opacity)))
            }
            .frame(height: min(tall, max(44, min(most, room) - headTall)))
            // The page that goes stays below the top, which moves meanwhile.
            .geometryGroup()
            .clipped()
        }
        .clipShape(.rect(cornerRadius: 19, style: .continuous))
        .onInk(corner: 19, shadow: 5)
        // It stands on the box in here, in a frame that never changes: with the room's height the card leapt when the keyboard went.
        .frame(height: most, alignment: .bottom)
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: deep)
        .animation(Feel.quiet.moving(isCalm), value: tall)
        .animation(Feel.quiet.moving(isCalm), value: room)
        // With the box it stands on, not at its own pace.
        .geometryGroup()
        // Of the whole card: a page that goes while it is asked for would take the answer with it.
        .onChange(of: next) { (words, deep) = ("", next) }
        // A list that got short meanwhile has nothing to change them with.
        .onChange(of: hasSearch) { if !hasSearch { words = "" } }
        // Asked for again before it was gone.
        .onChange(of: setup) { if setup == asks { hadFolder = nil } }
        .warns(of: $warning)
        // Asked again when that Mac is back.
        .task(id: "\(link?.isOn == true) \(placeOnScreen ?? "-")") { if let place = placeOnScreen { await look(in: place.isEmpty ? nil : place) } }
        // Taken out of the chat on its Mac, while its page is open here.
        .onChange(of: chatFolders.map(\.path)) { _, paths in if case .mine(let path, _)? = deep.last, next == deep, !paths.contains(path) { back() } }
        // (The words that look for a command are written in the box.)
        .accessibilityAddTraits(asks == .commands ? [] : .isModal)
        .accessibilityAction(.escape) { if deep.isEmpty { setup = nil } else { back() } }
    }

    // MARK: Its top

    /// One row: a search field says itself what is searched, so it stands where the page's name would.
    private var head: some View {
        VStack(spacing: 0) {
            if !deep.isEmpty || hasSearch {
                HStack(spacing: 4) {
                    if !deep.isEmpty { Button { back() } label: { PenMark(.back, side: 19).frame(width: 44, height: 46).contentShape(.rect) }.buttonStyle(.press).accessibilityLabel("Back").transition(.inTurn) }
                    ZStack(alignment: .leading) {
                        if hasSearch { search.transition(.inTurn) } else if let page = deep.last {
                            Text(verbatim: name(of: page)).font(.system(.callout, design: .rounded, weight: .heavy)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader).id(page).transition(.inTurn)
                        }
                    }
                    // Not beside what is typed: that would read as if it took the one that was found.
                    if case .folder(let path?, let name)? = deep.last, wanted.isEmpty {
                        Button("Choose") { choose(RemoteFolders.Folder(path: path, name: name, isGit: isGit(path))) }.buttonStyle(.inkSmall).accessibilityLabel("Choose \(name)").transition(.inTurn)
                    }
                }
                .padding(.leading, deep.isEmpty ? 16 : 5)
                .padding(.trailing, 10)
                .frame(height: 52)
                .overlay(alignment: .bottom) { if hasSearch { Rectangle().fill(Color.line).frame(height: 1.5).transition(.opacity) } }
                .transition(.inTurn)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var search: some View {
        let isModel = if case .option(let id)? = deep.last { options.first { $0.id == id }?.kind == "model" } else { false }
        // A folder's name needs the room, and the mark says the rest.
        let here = deep.last == .folders ? nil : deep.last.map(name(of:)), hint = isModel ? "Search models" : here ?? "Search folders", said = isModel ? hint : here.map { "Search \($0)" } ?? hint
        return HStack(spacing: 8) {
            PenMark(.search, side: 17).soft()
            TextField(hint, text: $words, prompt: Text(verbatim: hint).foregroundStyle(Color.inkSoft)).focused($hasKeyboard).accessibilityLabel(said).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
        }
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
        .onTapGesture { hasKeyboard = true }
    }

    private var hasSearch: Bool {
        switch deep.last {
        case .option(let id)?: (options.first { $0.id == id }?.offered.count ?? 0) > 9
        case .folder(let path, _)?: (looks[path ?? ""]??.folders.count ?? 0) > 9
        case .folders?: takesFolders
        case .mine?: false
        case nil: asks == .folder && (box == .newProject || takesFolders)
        }
    }

    private func name(of page: Deep) -> String {
        switch page {
        case .option(let id): options.first { $0.id == id }?.name ?? ""
        case .folder(_, let name), .mine(_, let name): name
        case .folders: "Folder"
        }
    }

    private func go(_ page: Deep) {
        turn(to: deep + [page], isBack: false)
    }

    private func back() {
        turn(to: deep.dropLast(), isBack: true)
    }

    /// The page on screen has to know which way before it goes: `deep` follows once it was drawn with that.
    private func turn(to pages: [Deep], isBack: Bool) {
        Keyboard.putAway()
        (isGoingBack, next) = (isBack, pages)
    }

    private var folderOnScreen: String? { if case .folder(let path, _)? = deep.last { path } else { nil } }
    /// What its Mac is asked for: "" where to begin. Nil: nothing.
    private var placeOnScreen: String? {
        switch deep.last {
        case .folder(let path, _)?: path ?? ""
        case .folders?: takesFolders ? "" : nil
        case .option?, .mine?: nil
        case nil: asks == .folder ? "" : nil
        }
    }

    /// The tick is seen before the card goes.
    private func close() {
        Task {
            try? await Task.sleep(for: .milliseconds(190))
            if setup == asks { setup = nil }
        }
    }

    // MARK: What is in it

    @ViewBuilder private var page: some View {
        switch deep.last {
        case .option(let id)?: if let option = options.first(where: { $0.id == id }) { if option.kind == "mode" { modes(of: option) } else { choices(of: option) } }
        case .folder(let path, _)?: folders(in: path)
        case .folders?: ofChat
        case .mine(let path, _)?: if let folder = chatFolders.first(where: { $0.path == path }) { mine(folder) }
        case nil:
            switch asks {
            case .add: add
            case .who: who
            case .mode:
                if let option = options.first(where: { $0.kind == "mode" }) {
                    Text(verbatim: "What \(agentName) may do").font(.system(.footnote, design: .rounded, weight: .heavy)).soft().padding(.horizontal, 9).padding(.top, 7).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                    modes(of: option)
                }
                if let chat, to == nil, let problem = link?.pickProblem(in: chat) { Text(verbatim: problem).font(.footnote).foregroundStyle(Color.signal).padding(9).transition(.opacity) }
            case .mac: macs
            case .folder: if box == .newProject { places } else { ofChat }
            case .usage: if let link, let chat { UsageOfChat(link: link, chat: chat) }
            case .commands: commands
            case .steps: if let link, let chat { StepsOfChat(steps: link.chats[chat]?.state.steps ?? []) }
            case .again:
                row("New chat here", isPicked: false) { PenMark(.write, side: 21) } action: {
                    setup = nil
                    if let link { app.newChat(on: link, like: chat) }
                }
            }
        }
    }

    // MARK: What goes along

    private var nextKind: String? { if case .agent(_, let kind)? = app.nextAgent(of: chat) { kind } else { nil } }

    @ViewBuilder private var add: some View {
        // (In a new one its chip is beside the button.)
        let next = app.nextAgent(of: chat)
        if let chat, let link, !options.isEmpty || next != nil || link.mayGoOn(from: chat), let agent = nextKind ?? link.chats[chat]?.state.agent ?? link.thread(chat)?.agent {
            Button { setup = .who } label: { deeper(options.first { $0.kind == "model" }?.choice.map { RemoteOption.short($0.name) } ?? (next == nil ? link.chats[chat]?.state.agentName ?? agent : app.name(of: next))) { AgentMark(kind: agent, side: 22) } }
                .buttonStyle(.pressRow)
                .disabled(!link.isOn)
        }
        if link?.takesFiles == true {
            ForEach(FileSource.all, id: \.self) { source in
                row(source.name, isPicked: false) { PenMark(source.icon, side: 21) } action: {
                    setup = nil
                    app.pickFiles(from: source, for: box)
                }
            }
            .disabled(app.room(in: box) == 0)
        }
        if takesFolders || !chatFolders.isEmpty {
            Button { go(.folders) } label: { deeper("Folder", note: chatFolders.isEmpty ? nil : "\(chatFolders.count)") { PenMark(.folder, side: 21) } }.buttonStyle(.pressRow)
        }
        if !app.offeredCommands(in: box).isEmpty {
            // (A command is the beginning of a message.)
            let words = app.words(in: box)
            row("Commands", isPicked: false) { PenMark(.slash, side: 21) } action: {
                if words.isEmpty { app.setWords("/", in: box) }
                setup = .commands
            }
            .disabled(!words.isEmpty && PhoneCommands.query(words) == nil)
        }
    }

    // MARK: "/"

    private var commands: some View {
        let found = app.foundCommands(in: box)
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(found) { command in
                row("/" + command.name, note: command.inNewChat == true ? "In a new chat" : nil, below: command.line.isEmpty ? command.hint : command.line, isPicked: false) { EmptyView() } action: {
                    app.take(command, in: box) { setup = $0 }
                }
                .background { if command.name == app.keyedCommand { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(0.08)) } }
                .id(command.name)
            }
            if found.isEmpty { nothing("Nothing by that name") }
        }
    }

    // MARK: Who, and how

    @ViewBuilder private var who: some View {
        let all = everyone(for: chat), options = options, looks = box != .newProject && app.looksForOptions(of: to), hasAgents = all.contains { if case .agent = $0 { true } else { false } }
        if all.count > 1 || options.isEmpty {
            // Agents beside each other, projects (an older Aere there) and very large letters below each other.
            if hasAgents {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { ForEach(all, id: \.self) { tile($0) } }
                    VStack(spacing: 0) { ForEach(all, id: \.self) { line($0) } }
                }
                .padding(.bottom, 5)
            } else { ForEach(all, id: \.self) { line($0) } }
            if chat != nil, hasAgents { Text(AgentPickUp.footnote).font(.small).soft().padding(.horizontal, 9).padding(.bottom, 9) }
        }
        if looks, options.isEmpty { LoopMark(side: 24).frame(maxWidth: .infinity, minHeight: 92).accessibilityLabel("Loading").transition(.inTurn) }
        let signsIn = signsIn
        if let link, let signsIn { SignInCard(link: link, agent: signsIn, isFlat: true).id(signsIn).transition(.inTurn) }
        else if !looks, app.isSignedOut(to) { nothing("Sign in on your Mac").transition(.inTurn) }
        ForEach(signsIn != nil ? [] : options.sorted { Self.place(of: $0) < Self.place(of: $1) }) { option in
            Group {
                if option.isBoolean == true {
                    if option.canToggleBoolean {
                        Toggle(option.name, isOn: Binding { option.value == "true" } set: { pick($0 ? "true" : "false", for: option) })
                            .bold()
                            .padding(.horizontal, 9)
                            .frame(minHeight: 46)
                            .accessibilityHint(option.line ?? "")
                    }
                } else if option.kind == "thought_level", option.offered.count > 1 { ThinkLine(option: option) { pick($0, for: option) } }
                else if option.kind == "model", option.offered.count <= 5 { choices(of: option) }
                else { further(option) }
            }
            .transition(.inTurn)
        }
        if let chat, to == nil, let problem = link?.pickProblem(in: chat) { Text(verbatim: problem).font(.footnote).foregroundStyle(Color.signal).padding(9).transition(.opacity) }
    }

    /// Whoever was picked has to be signed in first, and that can be done here.
    private var signsIn: String? {
        guard case .agent(let mac, let kind)? = to, let link, link.id == mac, link.needsSignIn(kind) || link.signIn(of: kind) != nil else { return nil }
        return kind
    }

    /// Whoever can be picked. For a chat that runs only while another one can take it over, or was picked to.
    private func everyone(for chat: UUID?) -> [Addressee] {
        guard let link else { return [] }
        guard let chat else { return box == .new || box == .newProject ? app.addressees(on: link) : app.addressees(in: box) }
        guard link.couldGoOn(from: chat) || app.nextAgent(of: chat) != nil else { return [] }
        // Its own is missing there while it is signed out, and it can be picked again after another one.
        let all = app.addressees(on: link)
        return ownAgent.map { all.contains($0) ? all : [$0] + all } ?? all
    }

    /// The agent of a chat that runs.
    private var ownAgent: Addressee? {
        guard let chat, let link, let kind = link.chats[chat]?.state.agent ?? link.thread(chat)?.agent else { return nil }
        return .agent(mac: link.id, kind)
    }

    /// The model first, then thinking, extra harness categories (e.g. Speed), toggles, and mode last.
    private static func place(of option: RemoteOption) -> Int {
        if option.isBoolean == true { return 3 }
        return switch option.kind {
        case "model": 0
        case "thought_level": 1
        case "mode": 4
        default: 2
        }
    }

    /// `isSure`: the person was warned of it.
    private func pick(_ value: String, for option: RemoteOption, isSure: Bool = false) {
        guard value != option.value else { return }
        if let chat, to == nil { link?.pick(value, for: option.id, isSure: isSure, in: chat) } else { app.pick(value, for: option.id, of: chat == nil ? nil : to, in: box, isSure: isSure) }
    }

    private func tile(_ to: Addressee) -> some View {
        let isPicked = to == self.to ?? ownAgent
        return Button { choose(to) } label: {
            VStack(spacing: 5) {
                WhoMark(to: to, side: 22).overlay(alignment: .topTrailing) { NearlyOut(to: to).offset(x: 17, y: -4) }
                Text(verbatim: app.name(of: to)).font(.system(.caption, design: .rounded, weight: .bold)).lineLimit(1).fixedSize()
                if let maker = maker(of: to) { Text(verbatim: maker).font(.caption2).soft().lineLimit(1).fixedSize().padding(.top, -4) }
            }
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: chat == nil ? 62 : 72)
            .background { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.ink.opacity(isPicked ? 0.09 : 0)).strokeBorder(Color.ink.opacity(isPicked ? 1 : 0), lineWidth: 2) }
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .animation(.fade, value: isPicked)
        .accessibilityValue(scarcity(of: to) ?? "")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    /// "92% used", once little is left.
    private func scarcity(of to: Addressee) -> String? { app.scarce(to)?.line() }

    private func line(_ to: Addressee) -> some View {
        row(app.name(of: to), note: scarcity(of: to) ?? maker(of: to), isPicked: to == self.to ?? ownAgent) { WhoMark(to: to, side: 22) } action: { choose(to) }
    }

    /// Who gets what was said here, once it is picked for this chat.
    private func maker(of to: Addressee) -> String? { if chat != nil, case .agent(_, let kind) = to { AgentPickUp.maker(of: kind) } else { nil } }

    /// Without more to pick or to say that was all.
    private func choose(_ to: Addressee) {
        if let chat {
            withAnimation(.fade) { app.hand(chat, to: to, isItsOwn: to == ownAgent) }
        } else { withAnimation(.fade) { app.address(to, in: box) } }
        if box == .newProject || (app.options(of: to).isEmpty && !app.looksForOptions(of: to) && !app.isSignedOut(to)) { close() }
    }

    /// An option with many choices: its page.
    private func further(_ option: RemoteOption) -> some View {
        Button { go(.option(option.id)) } label: {
            HStack(spacing: 8) {
                // With very large letters one below the other: side by side both were cut.
                let isLarge = textSize.isAccessibilitySize, pair = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
                pair {
                    Text(verbatim: option.name).bold().lineLimit(1).minimumScaleFactor(isLarge ? 0.7 : 1)
                    if !isLarge { Spacer(minLength: 4) }
                    HStack(spacing: 8) {
                        Text(verbatim: option.displayValue).soft().lineLimit(1).contentTransition(.opacity)
                        if let pay = option.choice?.pay { PayTag(pay: pay) }
                    }
                }
                if isLarge { Spacer(minLength: 0) }
                PenMark(.next, side: 13, weight: 2.8).soft()
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
    }

    private func choices(of option: RemoteOption) -> some View {
        let all = option.offered.filter { isWanted($0.name) || isWanted($0.group ?? "") && !wanted.isEmpty }
        // (Of all that is there, not only of what was found.)
        let isGrouped = option.offered.contains { $0.group?.isEmpty == false }, pays = Dictionary(grouping: option.offered) { isGrouped ? $0.group ?? "" : "" }.mapValues { AgentPay.shared($0.map(\.pay)) }
        let one = isGrouped ? nil : pays[""] ?? nil
        return LazyVStack(alignment: .leading, spacing: 0) {
            // (On the card from the start: when what pays came later, it pushed the rows away from under the finger.)
            if !all.isEmpty, one != nil || deep.isEmpty && !isGrouped { PayHeading(name: option.name, pay: one).padding(.top, 6).padding(.bottom, 2).transition(.inTurn) }
            ForEach(Array(all.enumerated()), id: \.element.value) { index, choice in
                let over = isGrouped ? choice.group.flatMap { $0.isEmpty ? nil : pays[$0] ?? nil } : one
                if let group = choice.group, !group.isEmpty, index == 0 || all[index - 1].group != group {
                    if index > 0 { Rectangle().fill(Color.line).frame(height: 1.5).padding(.horizontal, 9).padding(.top, 6) }
                    PayHeading(name: group, pay: over).padding(.top, index == 0 ? 4 : 10).padding(.bottom, 2)
                }
                // What it is for: only where there is a page for it.
                row(choice.name, below: deep.isEmpty ? nil : choice.line, pay: choice.pay == over ? nil : choice.pay, isPicked: choice.value == option.value) { EmptyView() } action: { pick(choice.value, for: option) }
            }
            if all.isEmpty { nothing("Nothing found") }
        }
    }

    private var agentName: String { chat.flatMap { to == nil ? link?.chats[$0]?.state.agentName : nil } ?? app.name(of: to) }

    /// Each with its symbol and the agent's words for it. Those in which it never asks come after a warning. (An older Aere there takes them only
    /// at the Mac: they stand here all the same, so that nobody looks for them.)
    private func modes(of option: RemoteOption) -> some View {
        ForEach(option.choices) { choice in
            let look = AgentModeLook(value: choice.value, name: choice.name), isPicked = choice.value == option.value, isFree = choice.onlyThere == true && !isPicked, isThere = isFree && link?.takesFreeModes != true
            row(RemoteOption.short(choice.name), note: isThere ? "On the Mac" : nil, below: choice.line, isPicked: isPicked) { if let look { ModeMark(look: look, side: 22) } } action: {
                if isFree, let link {
                    warning = FreeMode(link: link, agent: agentName, value: choice.value, name: choice.name) {
                        pick(choice.value, for: option, isSure: true)
                        if asks == .mode { close() }
                    }
                    return
                }
                pick(choice.value, for: option)
                if asks == .mode { close() }
            }
            .foregroundStyle(look == .free ? Color.signal : .ink)
            .disabled(isThere)
        }
    }

    // MARK: Where

    private var macs: some View {
        ForEach(app.shown.links.filter { box != .newProject || $0.makesProjects }) { link in
            row(link.name, note: app.isWithoutAgents(link) ? "No agent signed in" : link.isOn ? nil : link.trouble == nil ? "Connecting" : "Away", isPicked: app.addressedMac(in: box)?.id == link.id) { MacMark(link: link, side: 26, hasLamp: false) } action: {
                app.address(link, in: box)
                close()
            }
            .disabled(app.addressees(on: link).isEmpty)
        }
    }

    // MARK: A chat's folders

    private var chatFolders: [RemoteChatFolder] { chat.flatMap { link?.folders(in: $0) } ?? app.folders(in: box) }

    /// Folders come and go now.
    private var takesFolders: Bool {
        guard let link else { return false }
        if let chat { return link.changesFolders(in: chat) }
        return switch box {
        case .new: link.takesPicks && app.addressee(in: box).map { if case .agent = $0 { true } else { false } } != false
        case .thread: link.takesFolders && link.takesPicks
        case .newProject, .chat: false
        }
    }

    private enum FolderLine: Identifiable {
        case mine(RemoteChatFolder), rule, other(RemoteFolders.Folder)
        var id: String {
            switch self {
            case .mine(let folder): folder.path
            case .rule: "-"
            case .other(let folder): folder.path
            }
        }
    }

    /// Its own first, then those used last there. What is typed looks through all of them.
    private var folderLines: [FolderLine] {
        let own = chatFolders, start = looks[""] ?? nil, recent = start?.recent ?? []
        let mine = own.filter { isWanted($0.name) }.map { FolderLine.mine($0) }
        var others: [RemoteFolders.Folder] = []
        if takesFolders {
            others = (recent + (wanted.isEmpty ? [] : (start?.folders ?? []).filter { folder in !recent.contains { $0.path == folder.path } }))
                .filter { folder in isWanted(folder.name) && !own.contains { $0.path == folder.path } }
            if wanted.isEmpty { others = Array(others.prefix(6)) }
        }
        return mine + (mine.isEmpty || others.isEmpty ? [] : [.rule]) + others.map { .other($0) }
    }

    private var ofChat: some View {
        let lines = folderLines, hasStart = (looks[""] ?? nil) != nil
        return VStack(alignment: .leading, spacing: 0) {
            // A folder that is taken in or let go runs to its new place.
            ForEach(lines) { line in
                switch line {
                case .mine(let folder): Button { go(.mine(path: folder.path, name: folder.name)) } label: { own(folder) }.buttonStyle(.pressRow)
                case .rule: Rectangle().fill(Color.line).frame(height: 1.5).padding(.horizontal, 9).padding(.vertical, 5).transition(.opacity)
                case .other(let folder): row(folder.name, isPicked: false) { PenMark(.folder, side: 21) } action: { add(folder) }.transition(.opacity)
                }
            }
            if takesFolders, let link {
                if !hasStart { folders(in: nil) }
                else if wanted.isEmpty { Button { go(.folder(path: nil, name: link.name)) } label: { deeper("On \(link.name)") { MacMark(link: link, side: 26, hasLamp: false) } }.buttonStyle(.pressRow) }
                else if lines.isEmpty { nothing("Nothing found") }
            }
            folderProblem
        }
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: chatFolders)
    }

    @ViewBuilder private var folderProblem: some View {
        if let problem = joinProblem ?? chat.flatMap({ link?.pickProblem(in: $0) }) { Text(verbatim: problem).font(.footnote).foregroundStyle(Color.signal).padding(9).transition(.opacity) }
    }

    /// Dashed while it waits for the agent's answer to end, then ticked.
    private func own(_ folder: RemoteChatFolder) -> some View {
        let waits = folder.waits == true
        return deeper(folder.name, note: folder.ownCopy.map { $0 ? "Own copy" : "Your files" }) {
            ZStack {
                PenDrawing(data: PenIcon.folder.rawValue, box: CGSize(width: 24, height: 24)).stroke(style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [3, 4])).frame(width: 21, height: 21).opacity(waits ? 1 : 0)
                DrawnTick(isOn: !waits, side: 20)
            }
        }
        .foregroundStyle(waits ? Color.inkSoft : .ink)
        .accessibilityLabel(folder.name)
        .accessibilityValue([waits ? "Waits for the answer" : nil, folder.ownCopy.map { $0 ? "Own copy" : "Your files" }].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isSelected)
    }

    /// One of them. The one a chat began in stays.
    @ViewBuilder private func mine(_ folder: RemoteChatFolder) -> some View {
        let isOpen = folder.isOpen == true && (chat == nil || takesFolders)
        if isOpen {
            ForEach([true, false], id: \.self) { isOwn in
                row(isOwn ? "Own copy" : "Your files", note: isOwn ? "You merge it" : "Changes them", isPicked: folder.ownCopy == isOwn) { PenMark(isOwn ? .copy : .here, side: 21) } action: {
                    if let chat { link?.change(folder, .ownCopy(isOwn), in: chat) } else { app.setOwnCopy(isOwn, of: folder.path, in: box) }
                }
            }
        }
        if folder.isFirst == true {
            row("New chat here", isPicked: false) { PenMark(.write, side: 21) } action: {
                setup = nil
                if let link { app.newChat(on: link, like: chat) }
            }
        } else if takesFolders {
            if isOpen { Rectangle().fill(Color.line).frame(height: 1.5).padding(.horizontal, 9).padding(.vertical, 5) }
            if let link, let project, folder.isInProject != true, !joined.contains(folder.path) {
                row("Add to \(project.name)", isPicked: false) { PenMark(.stack, side: 21) } action: { join(folder, to: project.id, on: link) }.transition(.opacity)
            }
            row("Remove", isPicked: false) { PenMark(.close, side: 21) } action: {
                turn(to: folderRoot, isBack: true)
                // Its page goes with what is on it, and in the list it is seen to go.
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { if let chat { link?.change(folder, .remove, in: chat) } else { app.remove(folder: folder.path, in: box) } }
                }
            }
        }
        folderProblem
    }

    /// The one its chat or new thread is in, where folders can be given to it from here.
    private var project: RemoteProject? {
        guard let link, link.setsUpProjects else { return nil }
        return switch box {
        case .thread(_, let project), .chat(_, let project, _): link.project(project)
        case .new, .newProject: nil
        }
    }

    private func join(_ folder: RemoteChatFolder, to project: UUID, on link: PhoneLink) {
        joinProblem = nil
        withAnimation(.fade) { _ = joined.insert(folder.path) }
        Task {
            var problem = await link.change(folder: folder.path, of: project, .add)
            // As in the chat: its threads each get a copy of their own, or share it.
            if problem == nil, let isOwn = folder.ownCopy { problem = await link.change(folder: folder.path, of: project, .ownCopy(isOwn)) }
            if let problem { withAnimation(.fade) { (joinProblem, _) = (problem, joined.remove(folder.path)) } }
        }
    }

    /// The page with all of them, wherever the card was opened.
    private var folderRoot: [Deep] { asks == .folder ? [] : [.folders] }

    private func add(_ folder: RemoteFolders.Folder) {
        guard let link else { return }
        joinProblem = nil
        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) {
            // (Whether it gets its own copy is up to that Mac, as for a folder picked there.)
            if let chat { link.change(RemoteChatFolder(path: folder.path, name: folder.name), .add, in: chat) } else { app.add(folder, on: link, in: box) }
            words = ""
        }
    }

    /// The folder whose page is open.
    private func choose(_ folder: RemoteFolders.Folder) {
        if box == .newProject { return take(folder) }
        turn(to: folderRoot, isBack: true)
        add(folder)
    }

    // MARK: A new project's folder

    /// The folders used last, and the way to all others.
    @ViewBuilder private var places: some View {
        let start = looks[""] ?? nil, recent = start?.recent ?? []
        if wanted.isEmpty {
            if hadFolder ?? (app.folder(in: box) != nil) { row("No folder", isPicked: false) { PenMark(.none, side: 21) } action: { take(nil) } }
            if recent.isEmpty { folders(in: nil) } else {
                ForEach(recent.prefix(6)) { folder in
                    row(folder.name, isPicked: app.folder(in: box)?.path == folder.path) { PenMark(.folder, side: 21) } action: { take(folder) }
                }
                if let link {
                    Button { go(.folder(path: nil, name: link.name)) } label: { deeper(link.name) { MacMark(link: link, side: 26, hasLamp: false) } }.buttonStyle(.pressRow)
                }
            }
        } else {
            let known = recent + (start?.folders ?? []).filter { folder in !recent.contains { $0.path == folder.path } }, hits = known.filter { isWanted($0.name) }
            ForEach(hits) { folder in row(folder.name, isPicked: app.folder(in: box)?.path == folder.path) { PenMark(.folder, side: 21) } action: { take(folder) } }
            if start == nil { folders(in: nil) } else if hits.isEmpty { nothing("Nothing found") }
        }
    }

    @ViewBuilder private func folders(in path: String?) -> some View {
        ZStack(alignment: .topLeading) {
            if let look = looks[path ?? ""] {
                if let look {
                    let all = look.folders.filter { isWanted($0.name) }
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(all) { folder in
                            Button { go(.folder(path: folder.path, name: folder.name)) } label: { deeper(folder.name) { PenMark(.folder, side: 21) } }.buttonStyle(.pressRow)
                        }
                        if let problem = look.problem { nothing(problem) } else if all.isEmpty { nothing(look.folders.isEmpty ? "No folders" : "Nothing found") }
                        if let link, wanted.isEmpty, let place = look.path, NewFolderRow.isShown(in: look, home: (looks[""] ?? nil)?.path, on: link) {
                            NewFolderRow(link: link, place: place, inset: 9) { new in
                                looks[path ?? ""] = look.with(new)
                                // (There is nothing in it to ask that Mac for.)
                                looks[new.path] = RemoteFolders(path: new.path, parent: look.path, folders: [])
                                if folderOnScreen == path { go(.folder(path: new.path, name: new.name)) }
                            }
                        }
                    }
                } else {
                    HStack {
                        nothing("\(link?.name ?? "The Mac") isn\u{2019}t answering").frame(maxWidth: .infinity, alignment: .leading)
                        Button("Try Again") {
                            looks[path ?? ""] = nil
                            Task { await self.look(in: path) }
                        }
                        .buttonStyle(.inkSmall)
                    }
                    .padding(.trailing, 4)
                }
            } else { LoopMark(side: 24).frame(maxWidth: .infinity, minHeight: 92) }
        }
    }

    private func look(in path: String?) async {
        // One that didn't answer is asked again.
        if case .some(.some) = looks[path ?? ""] { return }
        guard let found = await link?.folders(path) else {
            if !Task.isCancelled { looks[path ?? ""] = .some(nil) }
            return
        }
        withAnimation(.fade) { looks[path ?? ""] = found }
    }

    /// As the list it was found in said.
    private func isGit(_ path: String) -> Bool? {
        looks.values.lazy.compactMap { $0 }.flatMap { ($0.recent ?? []) + $0.folders }.first { $0.path == path }?.isGit
    }

    private func take(_ folder: RemoteFolders.Folder?) {
        hadFolder = hadFolder ?? (app.folder(in: box) != nil)
        if let link { app.take(folder, on: link.id, in: box) }
        Keyboard.putAway()
        close()
    }

    // MARK: Rows

    private func row(_ name: String, note: String? = nil, below: String? = nil, pay: AgentPay? = nil, isPicked: Bool, @ViewBuilder mark: () -> some View, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                mark().frame(minWidth: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).bold().lineLimit(textSize.isAccessibilitySize ? 2 : 1).multilineTextAlignment(.leading)
                    if let below, !below.isEmpty { Text(verbatim: below).font(.footnote).soft().lineLimit(textSize.isAccessibilitySize ? 4 : 2).multilineTextAlignment(.leading) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let note { Text(note).font(.small).soft() }
                if let pay { PayTag(pay: pay) }
                DrawnTick(isOn: isPicked, side: 20)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, below == nil ? 0 : 6)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func deeper(_ name: String, note: String? = nil, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: 12) {
            mark().frame(minWidth: 28)
            Text(verbatim: name).bold().lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            if let note { Text(verbatim: note).font(.small).soft().contentTransition(.opacity).transition(.opacity) }
            PenMark(.next, side: 13, weight: 2.8).soft()
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 46)
        .contentShape(.rect)
    }

    private func nothing(_ words: String) -> some View { Text(verbatim: words).font(.subheadline).soft().padding(.horizontal, 9).frame(minHeight: 46) }
}

// MARK: - How it works

/// How much it thinks: a drawn line from little to much, with a stop for each step the agent has.
struct ThinkLine: View {
    let option: RemoteOption
    let pick: (String) -> Void
    @State private var held: Int?
    /// Where the knob was when the finger came.
    @State private var start: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var isCalm
    private static let knob: CGFloat = 24

    var body: some View {
        let all = option.offered, now = min(held ?? all.firstIndex { $0.value == option.value } ?? 0, all.count - 1)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Think").soft()
                Text(verbatim: RemoteOption.level(all[now].name)).contentTransition(.opacity)
            }
            .font(.system(.subheadline, design: .rounded, weight: .heavy))
            .animation(.fade, value: now)
            GeometryReader { space in
                let width = space.size.width - Self.knob, at = width * CGFloat(now) / CGFloat(max(1, all.count - 1))
                ZStack(alignment: .leading) {
                    Drawn().stroke(Color.line, style: .init(lineWidth: 4, lineCap: .round)).padding(.horizontal, Self.knob / 2)
                    Drawn().stroke(Color.ink, style: .init(lineWidth: 4, lineCap: .round)).padding(.horizontal, Self.knob / 2)
                        .mask(alignment: .leading) { Rectangle().frame(width: at + Self.knob / 2) }
                    Circle().fill(Color.card).strokeBorder(Color.ink, lineWidth: 2.4).frame(width: Self.knob, height: Self.knob).scaleEffect(held == nil || isCalm ? 1 : 1.18).offset(x: at)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .onTapGesture { pick(all[step($0.x, width, all.count)].value) }
                // Only sideways: up and down is the list's.
                .gesture(FingerPan(begins: { way, _ in way == .sideways }, moved: { _, by in
                    let from = start ?? at + Self.knob / 2
                    start = from
                    held = step(from + by.width, width, all.count)
                }, ended: { _, by, _ in
                    // (Nothing moved: the finger was taken away from it.)
                    if let held, by != .zero, all.indices.contains(held) { pick(all[held].value) }
                    (held, start) = (nil, nil)
                }))
                .animation(Feel.quiet.moving(isCalm) ?? .fade, value: now)
            }
            .frame(height: 44)
        }
        .padding(.horizontal, 9)
        .padding(.top, 9)
        .sensoryFeedback(.selection, trigger: now)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Thinking")
        .accessibilityValue(all[now].name)
        .accessibilityAdjustableAction { way in
            let next = way == .increment ? now + 1 : now - 1
            if all.indices.contains(next) { pick(all[next].value) }
        }
    }

    private func step(_ x: CGFloat, _ width: CGFloat, _ count: Int) -> Int {
        let part = (x - Self.knob / 2) / max(1, width)
        return min(count - 1, max(0, Int((part * CGFloat(count - 1)).rounded())))
    }

    /// By hand: it isn't quite straight.
    private struct Drawn: Shape {
        nonisolated func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY + 0.5))
            path.addCurve(to: CGPoint(x: rect.midX, y: rect.midY - 0.4), control1: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.midY - 1.8), control2: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.midY + 1.6))
            path.addCurve(to: CGPoint(x: rect.maxX, y: rect.midY), control1: CGPoint(x: rect.minX + rect.width * 0.7, y: rect.midY - 1.7), control2: CGPoint(x: rect.minX + rect.width * 0.88, y: rect.midY + 1.2))
            return path
        }
    }
}

/// The symbol of a mode, the same as on the Mac.
struct ModeMark: View {
    let look: AgentModeLook
    @ScaledMetric private var side: CGFloat

    init(look: AgentModeLook, side: CGFloat) {
        self.look = look
        _side = ScaledMetric(wrappedValue: side, relativeTo: .body)
    }

    var body: some View {
        PenDrawing(data: look.drawing, box: CGSize(width: 24, height: 24)).stroke(style: .init(lineWidth: 2.2 * side / 24, lineCap: .round, lineJoin: .round))
            .frame(width: side, height: side).accessibilityHidden(true)
    }
}

/// What it may do by itself, where all of it fits beside each other. A blot of ink runs to the one that is picked.
struct ModeLine: View {
    let option: RemoteOption
    /// Below each other, for letters too large to stand side by side.
    var isStacked = false
    let pick: (String) -> Void
    @Namespace private var blot
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let layout = isStacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(option.offered, id: \.value) { choice in
                let isPicked = choice.value == option.value
                Button { pick(choice.value) } label: {
                    Text(verbatim: RemoteOption.short(choice.name)).font(.system(.subheadline, design: .rounded, weight: .heavy)).lineLimit(1).fixedSize()
                        .foregroundStyle(isPicked ? Color.card : .ink)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background { if isPicked { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.ink).matchedGeometryEffect(id: "blot", in: blot) } }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityAddTraits(isPicked ? .isSelected : [])
            }
        }
        .padding(.horizontal, 3)
        .background { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.ink.opacity(0.07)) }
        .padding(.top, 6)
        .animation(Feel.panel.moving(isCalm) ?? .fade, value: option.value)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(option.name)
    }
}

// MARK: - Around it

extension View {
    /// The card over a message box. It grows out of where it was pressed.
    func setupCard(_ setup: Binding<Setup?>, link: PhoneLink?, chat: UUID? = nil, box: MessageBox = .new, isBelowTitle: Bool = false) -> some View {
        modifier(WithSetupCard(setup: setup, link: link, chat: chat, message: box, isBelowTitle: isBelowTitle))
    }
}

extension EnvironmentValues {
    /// What the clock takes at the top.
    @Entry var clockRoom: CGFloat = 62
}

private struct WithSetupCard: ViewModifier {
    @Binding var setup: Setup?
    let link: PhoneLink?
    let chat: UUID?
    let message: MessageBox
    /// The page has its name at the top, also where the buttons are in the strip.
    let isBelowTitle: Bool
    /// Where the box is on the screen: only up and down, so that a sidebar that moves it says nothing.
    @State private var box = CGRect.zero
    /// The card is, or was last, what "/" finds: the person sees what they type for it, and there is a place left to press that closes it.
    @State private var isTyped = false
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.clockStrip) private var strip
    @Environment(\.clockRoom) private var clock

    /// The clock and the buttons at the top end here, or the page's name where those are in the strip at the side.
    private var edge: CGFloat { strip == nil ? clock + AtTop.height : isBelowTitle ? AtTop.height + 10 : 12 }
    /// Not even one row fits between them and the box, as on a phone on its side with the keyboard up: then the card lies over the box. Higher up
    /// its Back would be under the buttons' row, where a press closes the card.
    private var isOver: Bool { !isTyped && box.minY - 11 - edge < 96 }
    private var room: CGFloat {
        let free = box.minY - 11 - edge
        // (On its side, over the keyboard, there may be room for one row of what is looked for: writing on makes the list shorter.)
        return isTyped ? free > 200 ? free - 44 : max(58, free) : max(96, isOver ? box.maxY - edge : free)
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { CGRect(x: 0, y: $0.frame(in: .global).minY, width: 0, height: $0.size.height) } action: { box = $0 }
            .onChange(of: setup, initial: true) { if let setup { isTyped = setup == .commands } }
            .overlay(alignment: .topLeading) {
                ZStack {
                    if let asks = setup {
                        SetupCard(asks: asks, setup: $setup, link: link, chat: chat, box: message, room: room).id("\(asks) \(link?.id.uuidString ?? "")")
                            .transition(isCalm ? .opacity : .scale(scale: 0.3, anchor: UnitPoint(x: start(of: asks), y: 1)).combined(with: .opacity))
                    }
                }
                .alignmentGuide(.top) { [gap = isOver ? -box.height : 11] in $0[.bottom] + gap }
                .animation(Feel.quiet.moving(isCalm), value: isOver)
            }
            // Not of the whole box: where that stands moves with the keyboard.
            .animation(Feel.panel.moving(isCalm) ?? .fade, value: setup)
            .zIndex(1)
    }

    private func start(of asks: Setup) -> CGFloat {
        switch asks {
        case .add, .commands, .steps: 0.06
        case .who, .mac, .again: 0.12
        case .mode: 0.4
        case .folder: 0.45
        case .usage: 0.94
        }
    }
}

/// What is behind a card steps back. A press there closes it, or puts the keyboard away.
struct SetupVeil: View {
    let isDark: Bool
    let isOn: Bool
    let close: () -> Void
    var body: some View {
        Color.black.opacity(isDark ? 0.22 : 0).ignoresSafeArea().contentShape(.rect).allowsHitTesting(isOn).onTapGesture(perform: close)
            // Pulled down, as a keyboard is.
            .gesture(FingerPan(begins: { way, direction in isOn && way == .upright && direction > 0 }, moved: { _, by in if by.height > 24 { close() } }, ended: { _, _, _ in }))
            .animation(.fade, value: isDark).accessibilityHidden(true)
    }
}
