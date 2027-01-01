//
//  PhoneLink.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) One Mac, as the phone has it: the line to it, what it says, and what the person does there
//  (docs/features/iphone-app.md). The counterpart of `RemoteMachineLink` on a Mac, with the same rules: the Mac keeps
//  everything, a press is done once however often it is sent, and it counts only when that Mac says so.
//
//  Different on a phone: iOS stops the app soon after it leaves the screen, so the line is closed then (`sleep`) and made anew
//  when the app is back (`wake`), and changes of network are the normal case (`check`). A press made while the line is being
//  made waits for it.
//

import AereAgentKit
import AereAlertKit
import Foundation
import Observation

/// What a link is made with. The tests have their own.
public struct PhoneWorld: Sendable {
    public var keys: any PhoneKeys
    /// How this phone is called on the Macs.
    public var name: String
    /// What alerts open with. Apart from `keys`: the part of the app that reads alerts gets these only.
    public var alertKeys: any PhoneKeys
    public var pipe: @Sendable (PhoneRoute, Data) -> any PhonePipe
    /// To a Mac without SSH.
    public var direct: @MainActor @Sendable (PhoneDirectPlace) -> any PhonePipe
    /// How long a second of waiting takes.
    public var second: Double { pace() }
    /// (Tests) Asked anew for each wait, so that a test can let time go faster from some moment on.
    public var pace: @Sendable () -> Double
    /// Where the files of messages are kept.
    public var files: URL

    public init(keys: any PhoneKeys, alertKeys: any PhoneKeys = InMemoryPhoneKeys(), name: String, second: Double = 1,
                files: URL = FileManager.default.temporaryDirectory.appendingPathComponent("message-files", isDirectory: true),
                pipe: @escaping @Sendable (PhoneRoute, Data) -> any PhonePipe = { PhoneSSHPipe($0, key: $1) },
                direct: @escaping @MainActor @Sendable (PhoneDirectPlace) -> any PhonePipe = PhoneWorld.dial) {
        self.keys = keys
        self.alertKeys = alertKeys
        self.name = name
        pace = { second }
        self.files = files
        self.pipe = pipe
        self.direct = direct
    }

    public static let dial: @MainActor @Sendable (PhoneDirectPlace) -> any PhonePipe = { place in
        #if canImport(Network)
        PhoneDirectPipe { await PhoneDialer.line(to: place) }
        #else
        PhoneDirectPipe { .failure(.unreachable) }
        #endif
    }
}

@MainActor @Observable
public final class PhoneLink: Identifiable {
    public enum State: Equatable, Sendable {
        case off
        case connecting
        /// That Mac asks its person: both show these digits.
        case waiting(code: String)
        case on
        case trouble(RemoteTrouble)
    }

    /// A message on its way.
    public struct Outgoing: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let project: UUID
        /// Nil: the project's coordinator, which it may not have yet.
        public let chat: UUID?
        /// Of one with files alone: `RemoteWire.filesOnly`.
        public let text: String
        public var files: [PhoneFile]?
        /// Why it isn't there. Nil: on its way.
        public var problem: String?
        /// That Mac has it, and the chat with it is about to come.
        public internal(set) var isThere = false
        /// And has had it for a moment.
        var isSettled = false
        /// It is the first one of a new chat (outside projects, or a thread of `project`), which has the id `chat` there too.
        public internal(set) var startsChat: Bool?
        /// How that chat starts.
        public internal(set) var start: Start?
        /// (A project's thread or its coordinator) The agent that goes on there from this message on.
        public internal(set) var next: RemoteNextAgent?
        /// The question that was on screen as it was sent, "" for none (`RemoteRequest.send`).
        var asked: String?
        /// Optional reference to an earlier message in the same chat (`a6` Option A).
        public var replyTo: AgentMessageReply?
        /// Another one may have started that chat before: that the chat is there says nothing about this one.
        var isChanged: Bool?
        /// It is here until its agent is signed in (`PhoneSignIn`), and then goes by itself. Kept with the app closed.
        public internal(set) var waits: Bool?
        /// That Mac had it, and its agent turned out to be signed out.
        var refused: Refused?

        struct Refused: Codable, Equatable, Sendable {
            /// What the person had said there before it.
            var before: String?
        }
        /// Sending it again as it is would change nothing.
        public var isTooLong: Bool { tooMuch != nil }
        var tooMuch: String? {
            if text.count > RemoteWire.maxMessageCharacters { return "It\u{2019}s too long for one message." }
            return (files?.count ?? 0) > RemoteWire.maxSentFiles ? "One message takes \(RemoteWire.maxSentFiles) files." : nil
        }

        private enum CodingKeys: String, CodingKey { case id, project, chat, text, files, problem, startsChat, start, isChanged, waits, refused, next, asked, replyTo }
    }

    /// What a new chat was given besides its first message.
    public struct Start: Codable, Equatable, Sendable {
        /// `RemoteAgent.kind`. Nil: that Mac picks.
        public var agent: String?
        /// Nil: none.
        public var folder: String?
        public var setup: RemoteChatSetup?
        /// It is to be one of its threads. Nil: a chat outside projects.
        var project: UUID?
    }

    /// An answer that is being written.
    public struct Answer: Equatable, Sendable {
        public var picked: Set<Int>
        public var words: String
        public init(picked: Set<Int>, words: String) {
            self.picked = picked
            self.words = words
        }
    }

    /// What pages know it by. It stays when the Mac is set up again, though `mac` is a new one then.
    public nonisolated let id: UUID
    public internal(set) var mac: PhoneMac
    public private(set) var state: State = .off {
        didSet {
            switch state {
            case .trouble(let why): lastTrouble = why
            case .on, .waiting: lastTrouble = nil
            case .off, .connecting: break
            }
        }
    }
    /// Why it isn't on, also while it tries again by itself: the words on screen don't come and go with each try.
    /// Nor while Aere there restarts for an update.
    public var trouble: RemoteTrouble? { lastTrouble.flatMap { isFromUpdate($0) ? nil : $0 } }
    private var lastTrouble: RemoteTrouble?
    /// This connection has said what there is. Until then `mac.projects` is from the last time.
    public private(set) var isFresh = false
    /// The agents that are ready there, for a new chat, or were when it was last connected. Nil: it hasn't said, or its Aere doesn't let a
    /// phone start one yet. Empty while `looksForAgents`: it just started there.
    public var agents: [RemoteAgent]? { mac.agents }
    public private(set) var looksForAgents = false
    /// The chats on screen.
    public private(set) var chats: [UUID: RemoteChat] = [:]
    /// When the turn that runs in a chat began, by this phone's clock.
    public private(set) var began: [UUID: Began] = [:]
    public struct Began: Equatable, Sendable {
        public var turn: Int?
        public var at: Date
    }
    /// Not there any more.
    public private(set) var gone: Set<UUID> = []
    public private(set) var outgoing: [Outgoing] { didSet { onKeep?() } }
    /// What is written and not sent yet, by chat.
    private var drafts: [String: String] { didSet { onKeep?() } }
    /// The files that go with it.
    private var draftFiles: [String: [PhoneFile]] { didSet { onKeep?() } }
    /// The same for questions. Not kept with the app closed: some are secrets.
    @ObservationIgnored private var answers: [UUID: [String: Answers]] = [:]
    /// Those of one form, by question, so that going back and on again loses none.
    private struct Answers {
        var each: [Int: Answer] = [:]
        /// It was asked last. Another question may come between two of a form, or none for a moment.
        var asked = Date()
    }
    /// That Mac took this phone's own key: from now on it is one of the person's Macs. False only while it is being set up.
    public private(set) var isAdded: Bool
    /// The phone has no network at all.
    public internal(set) var isOffline = false
    private var hint: PhoneTroubleText.Hint?

    /// Whether that Mac can tell this phone when an agent needs the person. Nil: it hasn't said (an Aere from before that).
    public var canAlert: Bool? { offer?.arrives }
    /// Why notifications cannot arrive from that Mac, distinguishing an older Aere from a current build without iCloud.
    public enum AlertProblem: Equatable, Sendable {
        case needsUpdate
        case noCloud
    }
    public var alertProblem: AlertProblem? {
        guard let offer, !offer.arrives else { return nil }
        return offer.way == RemoteAlertOffer.way ? .noCloud : .needsUpdate
    }
    private var offer: RemoteAlertOffer?
    public var hasAlerts: Bool { mac.alertKey != nil }
    /// The person is turning them on.
    @ObservationIgnored private var wantsAlerts = false

    /// Something worth keeping changed (`mac`).
    @ObservationIgnored var onKeep: (() -> Void)?
    @ObservationIgnored var onAdded: (() -> Void)?

    /// That Mac lets the person here pick a chat's folder, model, mode and thinking.
    public var takesPicks: Bool { mac.options != nil }
    /// Of the chats on screen.
    private var chatOptions: [UUID: [RemoteOption]] = [:]
    /// Whose they are: another agent may have the chat by now.
    private var optionsAgents: [UUID: String] = [:]
    /// What "/" offers in the chats on screen.
    private var chatCommands: [UUID: RemoteAgentCommands] = [:]
    /// How full they are, and what their tokens went to.
    private var chatUsage: [UUID: RemoteUsage] = [:]
    /// Picked here, and that Mac hasn't said yet that it is so.
    private var picking: [UUID: [String: (value: String, press: Int)]] = [:]
    private var pickProblems: [UUID: String] = [:]
    @ObservationIgnored private var picks = 0
    /// (PhoneFolders.swift) By chat, the first asked for first.
    var folderPresses: [UUID: [PhoneFolderPress]] = [:]
    @ObservationIgnored private var lookings: [String: CheckedContinuation<RemoteFolders?, Never>] = [:]
    @ObservationIgnored private var settingsAsks: [String: (project: UUID, answer: CheckedContinuation<RemoteProjectSettings?, Never>)] = [:]

    /// That Mac gives the pictures, videos and sounds of its chats.
    public private(set) var showsMedia = false
    @ObservationIgnored public private(set) lazy var media = PhoneMedia(self)
    @ObservationIgnored private var mediaAsks: [String: (chat: UUID, answer: CheckedContinuation<RemoteMedia?, Never>)] = [:]
    /// That Mac lets threads and chats be renamed, resolved, closed and deleted from here.
    private var takesEdits = false
    private var takesPins = false
    /// That Mac lets its projects be renamed, muted, archived and set up from here.
    private var changesProjects = false
    /// That Mac lets a phone do the rest of what is done with a project there: its folders, tools, icon and memory, and delete it.
    public private(set) var setsUpProjects = false
    /// That Mac lets designs be changed and commented on from here.
    public private(set) var changesDesigns = false
    /// That Mac lets artifacts be pinned and unpinned (`RemoteArtifactEdit.pin`).
    public private(set) var pinsArtifacts = false
    /// How those whose settings were asked for are set up, as that Mac said last.
    public private(set) var setups: [UUID: RemoteProjectSettings] = [:]
    /// Done here to a project, and not in that Mac's list yet, by project.
    private var projectEdits: [UUID: [ProjectEdit]] = [:]
    private struct ProjectEdit {
        let what: ProjectChange
        let number: Int
    }
    /// What is done with a project in a list.
    public enum ProjectChange: Equatable, Sendable {
        case rename(String), mute(Bool), archive
        /// (From here on only where `setsUpProjects` is true)
        case icon(String), delete
        /// Its coordinator's chat, `chat`, goes and it starts over.
        case newCoordinator(chat: UUID)
        /// The same thing done again: only the last one counts.
        func isSameKind(as other: ProjectChange) -> Bool {
            switch (self, other) {
            case (.rename, .rename), (.mute, .mute), (.archive, .archive), (.icon, .icon), (.delete, .delete), (.newCoordinator, .newCoordinator): true
            default: false
            }
        }
    }
    /// Done here to a thread or chat, and not in that Mac's list yet, by chat.
    private var edits: [UUID: [Edit]] = [:]
    private struct Edit {
        enum Kind: CaseIterable { case name, pin, state }
        let what: RemoteChatEdit
        let number: Int
        var kind: Kind {
            switch what {
            case .rename: .name
            case .pin: .pin
            case .resolve, .reopen, .close, .delete, .bringIn: .state
            }
        }
    }
    @ObservationIgnored private var editCount = 0
    /// Changes of designs that wait for this Mac, by the artifact as a FIFO queue (persisted across app termination by `PhoneMacs`).
    @ObservationIgnored private var keptChanges: [UUID: [KeptDesignChange]] = [:]
    @ObservationIgnored private var sendingKept: Set<UUID> = []
    @ObservationIgnored var onKeptChanges: ((_ urgent: Bool) -> Void)?
    /// Of artifacts, on their way.
    private var artifactEdits: [(artifact: UUID, what: RemoteArtifactEdit, number: Int)] = []
    /// That Mac lets a phone open what its agents made.
    public private(set) var showsArtifacts = false
    @ObservationIgnored public private(set) lazy var artifacts = PhoneArtifacts(self)
    @ObservationIgnored private var artifactAsks: [String: (chat: UUID, answer: CheckedContinuation<RemoteArtifact?, Never>)] = [:]
    var second: Double { world.second }
    /// (PhoneNotes.swift) That Mac's notes can be read and changed from here.
    public private(set) var keepsNotes = false
    var notes: RemoteNotes?
    /// Those on their way there, and those that didn't get there.
    public internal(set) var unsavedNotes: [PhoneNoteDraft] = []
    /// The text sent last for a draft.
    @ObservationIgnored var sentNotes: [UUID: String] = [:]
    /// Being deleted.
    var goingNotes: Set<PhoneNotePlace> = []
    /// (PhonePlugins.swift) The agents whose plugins and skills can be seen and changed from here. Nil: an Aere that doesn't let a phone.
    public private(set) var pluginAgents: [RemoteAgent]?
    /// As that Mac said last, by agent.
    var plugins: [String: RemotePlugins] = [:]
    var pluginEdits: [PhonePluginEdit] = []
    @ObservationIgnored var pluginEditCount = 0
    /// Those on screen, the one that came last at the end.
    @ObservationIgnored var followedPlugins: [String] = []
    /// By `RemoteKitPicture.key`, as long as the app runs.
    public private(set) var kitPictures: [String: PhoneKitPicture] = [:]
    private var leavingArchive: Set<UUID> = []
    /// Pages on screen that show them.
    @ObservationIgnored var notePages = 0
    @ObservationIgnored var readings: [String: CheckedContinuation<PhoneNoteText, Never>] = [:]

    /// (PhoneUpdates.swift) Which Aere that Mac runs, and whether a newer one can go in. Nil: it hasn't said, or doesn't.
    public internal(set) var update: RemoteUpdate?
    /// It is going in.
    var updating: Updating?
    /// It went in, a moment ago.
    var updated: RemoteUpdate.Version?
    /// Pressed here, and that Mac hasn't said it yet.
    var wantsToWait: Bool?
    /// Why the last try didn't end well.
    public internal(set) var updateProblem: String?
    @ObservationIgnored var updateClock: Task<Void, Never>?
    /// This connection has said something about updates.
    @ObservationIgnored var saysUpdates = false
    /// Agents whose update was asked for here, and that Mac hasn't said it yet.
    var agentsAsked: Set<String> = []
    /// (PhoneSignIn.swift) `RemoteProjects.signIns`.
    var offers: [RemoteSignInOffer]?
    /// By agent.
    var signIns: [String: PhoneSignIn] = [:]
    /// Those that Mac hasn't said a word about since the line was made again.
    @ObservationIgnored var unheard: Set<String> = []
    /// Those the person gave up.
    @ObservationIgnored var stoppedSignIns: Set<UUID> = []
    /// Messages the person sends although their agent is signed out.
    @ObservationIgnored private var anyway: Set<UUID> = []

    /// A chat outside projects can go on there with another agent (`startChat`), and a project's thread or its coordinator (`send`).
    public private(set) var switchesAgents = false
    private var switchesProjectAgents = false
    /// A folder can be made there (`makeFolder`).
    public private(set) var makesFolders = false
    /// (PhoneFolders.swift) Folders come and go in a chat there from here.
    public private(set) var takesFolders = false
    /// A mode in which an agent never asks can be picked there from here, and what one asks allowed for good. The person is warned first.
    public private(set) var takesFreeModes = false
    /// (PhoneSettings.swift) How the agents there work can be seen and changed.
    public private(set) var takesSettings = false
    /// As that Mac said last. Shown with what was just changed here: `shownSettings`.
    var settings: RemoteAgentSettings?
    var goingSettings: [(id: UUID, change: RemoteSettingChange)] = []
    @ObservationIgnored var settingsPages = 0

    /// (PhoneTerminals.swift) What the person allowed this phone there besides its projects. Nil: that Mac hasn't said yet, or its Aere can't.
    public private(set) var grants: RemoteGrantState?
    /// Its terminals, the oldest first, as it last said.
    public private(set) var terminals: [RemoteTerminal] = []
    /// It has terminals to offer: there is something to press for them. (As it last said, so that nothing moves when the line comes.)
    public var hasTerminal: Bool { mac.hasTerminal == true }
    /// Its screen can be seen from here.
    public var hasScreen: Bool { mac.hasScreen == true }
    func offers(_ kind: RemoteBytesKind) -> Bool { kind == .terminal ? hasTerminal : hasScreen }
    /// Plain bytes between here and there, for terminals and the screen.
    @ObservationIgnored private(set) lazy var bytes = RemoteBytesDesk { [weak self] stream, message in self?.ask(.stream(stream, message)) }

    @ObservationIgnored let world: PhoneWorld
    /// How long a second of waiting takes.
    /// While it is being set up: the link's ten-minute key, and the lasting one that Mac is asked to take.
    @ObservationIgnored private var setupKey: Data?
    @ObservationIgnored private let newKey: RemoteSSHKey?
    /// The Mac may have taken the new key though its answer got lost.
    @ObservationIgnored private var isKeySent = false
    @ObservationIgnored private var triesNewKey = false

    /// A Mac that was found and is being connected. Both people see the same digits and both say yes, in whatever order: a Mac that lets
    /// this phone in could still be another one than the person means.
    private struct Meeting {
        var sign: String
        /// The key it had when this phone knew it already: then no digits are needed.
        var known: String?
        var askedAgain = false
        /// It was told to ask its person, and a new line follows.
        var isLeaving = false
    }
    @ObservationIgnored private var meeting: Meeting?
    /// The digits both show, until it is added or over. Unlike `state`, also when that Mac's person was faster.
    public private(set) var digits: String?
    /// The person here pressed Yes. Now it is that Mac's turn.
    public private(set) var saidYes = false
    public var isDirect: Bool { mac.direct != nil }

    @ObservationIgnored private var pipe: (any PhonePipe)?
    @ObservationIgnored private var handshake: RemoteDeviceHandshake?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var isAwake = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var heard = 0
    @ObservationIgnored private var expected = 1

    @ObservationIgnored private var watching: [UUID: Int] = [:]
    /// The chats that Mac has said something of over this line.
    @ObservationIgnored private(set) var heardOf: Set<UUID> = []
    /// Those that are watched only until a refused message has gone (`turn`).
    @ObservationIgnored private(set) var lookedInto: Set<UUID> = []
    /// `seen`: what was there before it. `isAgain`: it had been refused before.
    struct Said { var message: UUID, text: String, seen: Set<Int>, isAgain: Bool }
    /// The last messages from here in each chat, until they have an answer.
    @ObservationIgnored var saidHere: [UUID: [Said]] = [:]
    /// The chats of `saidHere` were looked into since this line was made.
    @ObservationIgnored private(set) var lineLooked = false
    /// The entries whose text waits here instead, or was taken away here.
    var inVainHere: [UUID: Set<Int>] = [:] { didSet { if inVainHere != oldValue { onKeep?() } } }
    /// What was refused and has gone again since, by chat, the newest last.
    var saidAgain: [UUID: [String]] = [:] { didSet { if saidAgain != oldValue { onKeep?() } } }
    /// How many of a chat's newest entries are asked for.
    @ObservationIgnored private var most: [UUID: Int] = [:]
    /// Those whose earlier entries were asked for and haven't come yet.
    private var fetching: Set<UUID> = []
    public static let firstEntries = RemoteWire.endingEntries

    private struct Press {
        var request: RemoteRequest
        var at: Date
        var wasSent = false
        var done: (String?) -> Void
    }
    var connection: Int { generation }
    @ObservationIgnored private var presses: [String: Press] = [:]
    @ObservationIgnored private var order: [String] = []
    /// Not sent again after this long: the person has moved on, and so may that chat have.
    private static let pressLifetime: TimeInterval = 120

    /// A Mac this phone was let in by.
    public init(_ mac: PhoneMac, world: PhoneWorld) {
        id = mac.id
        var own = mac
        own.drafts = nil
        own.draftFiles = nil
        own.unsent = nil
        own.unstarted = nil
        own.inVain = nil
        own.saidAgain = nil
        unstarted = mac.unstarted ?? [:]
        inVainHere = Dictionary(uniqueKeysWithValues: (mac.inVain ?? [:]).compactMap { key, entries in UUID(uuidString: key).map { ($0, entries) } })
        saidAgain = Dictionary(uniqueKeysWithValues: (mac.saidAgain ?? [:]).compactMap { key, texts in UUID(uuidString: key).map { ($0, texts) } })
        self.mac = own
        self.world = world
        drafts = mac.drafts ?? [:]
        draftFiles = mac.draftFiles ?? [:]
        // The app was ended before that Mac said a word about it.
        outgoing = (mac.unsent ?? []).map { message in
            var message = message
            // One that waits never left the phone.
            guard message.waits != true else { return message }
            message.problem = message.problem ?? "It may not have arrived. Look at the chat before you try again."
            return message
        }
        newKey = nil
        isAdded = true
        queue = outgoing.filter { $0.waits == true && $0.problem == nil }.map(\.id)
    }

    /// One that is being set up. `known`: the id it has here already.
    public init(setUp link: RemoteSetupLink, known: UUID? = nil, world: PhoneWorld) {
        let mac = PhoneMac(link)
        id = known ?? mac.id
        self.mac = mac
        self.world = world
        drafts = [:]
        draftFiles = [:]
        outgoing = []
        unstarted = [:]
        setupKey = link.secret
        newKey = RemoteSSHKey()
        isAdded = false
    }

    /// One that was found on this network. `known`: as it is kept here already.
    init(meet found: PhoneFoundMac, known: PhoneMac?, world: PhoneWorld) {
        let mac = PhoneMac(found, known: known)
        id = known?.id ?? mac.id
        self.mac = mac
        self.world = world
        drafts = [:]
        draftFiles = [:]
        outgoing = []
        unstarted = [:]
        newKey = nil
        meeting = Meeting(sign: found.sign, known: known?.host)
        isAdded = false
    }

    public var isOn: Bool { state == .on }
    public var name: String { mac.name }
    /// With the threads that are being started from here in front.
    public var projects: [RemoteProject] {
        guard !edits.isEmpty || !projectEdits.isEmpty || !unstarted.isEmpty || outgoing.contains(where: { $0.startsChat == true }) else { return mac.projects }
        return mac.projects.compactMap { project in
            guard var project = edited(project) else { return nil }
            project.threads = beingStarted(in: project.id, there: project.threads) + edited(project.threads)
            return project
        }
    }
    public func project(_ id: UUID) -> RemoteProject? { projects.first { $0.id == id } }
    public func thread(_ id: UUID) -> RemoteThread? { projects.lazy.flatMap(\.chats).first { $0.id == id } ?? plainChats?.first { $0.id == id } }

    /// The chats there outside projects, the one used last first, with those that are being started from here in front. Their project is
    /// `RemoteWire.noProject`. Nil: that Mac's Aere is too old to say.
    public var plainChats: [RemoteThread]? {
        mac.chats.map { beingStarted(in: RemoteWire.noProject, there: $0) + edited($0) }
    }

    /// What that Mac hasn't got yet of a project's threads, or of the chats outside projects.
    private func beingStarted(in project: UUID, there: [RemoteThread]) -> [RemoteThread] {
        func row(_ id: UUID, _ text: String, _ start: Start?, isOnItsWay: Bool, waits: Bool = false) -> RemoteThread {
            let agent = start?.agent
            // (One that goes on from another keeps its name.)
            let earlier = start?.setup?.goesOnFrom.flatMap { before in there.first { $0.id == before }?.title ?? chats[before]?.state.title }
            return RemoteThread(id: id, title: earlier ?? RemoteNames.oneLine(text, limit: 80), agent: agent ?? "", agentName: agents?.first { $0.kind == agent }?.name ?? "",
                         group: isOnItsWay ? "working" : "idle", line: waits ? "Waits" : isOnItsWay ? "Starting" : "Not sent")
        }
        let started = outgoing.reversed().compactMap { message in message.startsChat == true && message.project == project ? message.chat.map { row($0, message.text, message.start, isOnItsWay: message.problem == nil && message.waits != true, waits: message.problem == nil && message.waits == true) } : nil }
        let changed = unstarted.filter { ($0.value.project ?? RemoteWire.noProject) == project }.sorted { $0.key < $1.key }.compactMap { key, start in
            UUID(uuidString: key).flatMap { id in
                (drafts[key] ?? draftFiles[key].map { RemoteWire.filesOnly($0.count) }).map { row(id, $0, start, isOnItsWay: false) }
            }
        }
        return (started + changed).filter { new in !there.contains { $0.id == new.id } }
    }

    /// What is kept of it with the app closed.
    var kept: PhoneMac {
        var kept = mac
        // It is written often, and some agents list hundreds of models: of a long list only what it is on, until that Mac says it again.
        kept.options = mac.options?.mapValues { $0.map { option in
            var option = option
            if option.choices.count > 40 { option.choices = option.choices.filter { $0.value == option.value } }
            return option
        } }
        kept.drafts = drafts.isEmpty ? nil : drafts
        kept.draftFiles = draftFiles.isEmpty ? nil : draftFiles
        let unsent = outgoing.filter { !$0.isThere }
        kept.unsent = unsent.isEmpty ? nil : unsent
        let changed = unstarted.filter { drafts[$0.key] != nil || draftFiles[$0.key] != nil }
        kept.unstarted = changed.isEmpty ? nil : changed
        kept.inVain = inVainHere.isEmpty ? nil : Dictionary(uniqueKeysWithValues: inVainHere.map { ($0.key.uuidString, $0.value) })
        kept.saidAgain = saidAgain.isEmpty ? nil : Dictionary(uniqueKeysWithValues: saidAgain.map { ($0.key.uuidString, $0.value) })
        return kept
    }

    /// Set up again: what the person wrote here stays, and their alerts.
    func takeOver(_ old: PhoneLink) {
        // What was on its way there hears that it may not have arrived.
        old.sleep()
        old.stopUploads()
        drafts = old.drafts
        draftFiles = old.draftFiles
        let waiting = old.outgoing.filter { $0.waits == true && $0.problem == nil }
        outgoing = old.undelivered + waiting + outgoing
        queue += waiting.map(\.id)
        unstarted = old.unstarted
        inVainHere = old.inVainHere
        saidAgain = old.saidAgain
        unsavedNotes = old.unsavedNotes.map { draft in
            var draft = draft
            draft.problem = draft.problem ?? Self.unsureOfNote
            return draft
        }
        var mergedAny = false
        for (artifact, entries) in old.keptChanges {
            for entry in entries {
                if enqueueKept(entry.change, of: artifact, in: entry.project, updatedAt: entry.updatedAt) {
                    mergedAny = true
                }
            }
        }
        old.keptChanges = [:]
        if mergedAny { onKeptChanges?(true) }
        mac.alertKey = old.mac.alertKey
        old.mac.alertKey = nil
    }

    /// What it last said still holds: that something works there, or waits. Only the moment it takes to connect again, after a look at
    /// another app, doesn't count.
    public var isCurrent: Bool { isFresh || (trouble == nil && mac.seen.map { Date().timeIntervalSince($0) < 600 } == true) }

    /// What waits for the person there. Nothing while it can't be asked: it may have been answered at the Mac.
    public var needs: [PhoneNeed] {
        guard isCurrent else { return [] }
        return projects.flatMap { project in
            project.chats.filter { $0.group == "needsYou" }.map { PhoneNeed(mac: id, project: project, thread: $0) }
        } + edited(mac.chats ?? []).filter { $0.group == "needsYou" }.map { PhoneNeed(mac: id, project: nil, thread: $0) }
    }

    public var troubleText: PhoneTroubleText? {
        trouble.map {
            if isUpdateLate, $0 == .aereNotOpen || $0 == .nothingAnswers { return PhoneTroubleText(neverBack: name) }
            return PhoneTroubleText($0, name: name, isAdded: isAdded, hint: isOffline ? .offline : hint)
        }
    }

    // MARK: Connecting

    /// The app is on screen, or the person wants it now.
    public func wake() {
        if !isAwake { wokeAt = Date() }
        isAwake = true
        attempt = 0
        followUpdate()
        if isOn { return check() }
        connect()
    }

    /// The app left the screen. A press that still has no answer is told so.
    public func sleep() {
        // That Mac's person may have said yes already, and the one here hasn't: it doesn't keep this phone.
        if meeting != nil, !isAdded { ask(.forgetMe) }
        isAwake = false
        retry?.cancel()
        retry = nil
        letGo()
        state = .off
        updateClock?.cancel()
        // What never left is for the Aere that comes: put away meanwhile, the phone sends it when it is back.
        finishPresses(keepsUnsent: isUpdating)
    }

    private func connect() {
        guard pipe == nil, isAwake else { return }
        retry?.cancel()
        retry = nil
        generation += 1
        state = .connecting
        guard let identity = identity() else { return stop(.other("This iPhone\u{2019}s keychain couldn\u{2019}t be read. Unlock the phone and try again.")) }
        expected = 1
        if let direct = mac.direct {
            let host = mac.host.isEmpty ? nil : mac.host
            return open(world.direct(PhoneDirectPlace(route: direct, sign: meeting?.sign ?? RemoteDirect.sign(of: mac.host), host: host)), as: identity, sayNow: false)
        }
        guard let route = mac.route else { return stop(.other(nil)) }
        let key: Data
        if let setupKey, let newKey { key = triesNewKey ? newKey.secret : setupKey } else {
            switch world.keys.secret(mac.keyName) {
            case .success(let secret?): key = secret
            // This phone was restored from a backup, say: only a new code helps.
            case .success(nil): return stop(.keyRefused)
            case .failure: return stop(.other("This iPhone\u{2019}s keychain couldn\u{2019}t be read. Unlock the phone and try again."))
            }
        }
        open(world.pipe(PhoneRoute(route), key), as: identity, sayNow: true)
    }

    /// `sayNow`: over SSH what is said waits until it is open. On a direct line the first word depends on the line.
    private func open(_ pipe: any PhonePipe, as identity: RemoteIdentity, sayNow: Bool) {
        self.pipe = pipe
        if sayNow { greet(as: identity, on: nil) }
        let current = generation
        Task { [weak self] in
            for await event in pipe.events {
                guard let self, self.generation == current else { break }
                guard case .opened(let binding?) = event else { self.take(event); continue }
                if self.meeting != nil { (pipe as? PhoneDirectPipe)?.saysConnect() }
                self.greet(as: identity, on: binding)
            }
        }
        // `ssh` got in, and then nothing answers.
        after(25) { link in if link.state == .connecting { link.hint = nil; link.stop(.unreachable) } }
    }

    private func greet(as identity: RemoteIdentity, on binding: String?) {
        let handshake = RemoteDeviceHandshake(identity: identity, name: world.name, kind: .phone, knownHost: mac.host.isEmpty ? nil : mac.host, binding: binding)
        self.handshake = handshake
        pipe?.send(RemoteWire.line(handshake.hello))
    }

    private func identity() -> RemoteIdentity? {
        switch world.keys.secret(PhoneMac.identityKey) {
        case .success(let secret?): return RemoteIdentity(secret: secret)
        case .success(nil):
            let new = RemoteIdentity()
            return world.keys.save(new.secret, as: PhoneMac.identityKey) ? new : nil
        case .failure: return nil
        }
    }

    private func take(_ event: PhonePipeEvent) {
        switch event {
        case .opened: break
        case .more: heard += 1
        case .line(let line):
            heard += 1
            if isOn { hear(line) } else { greet(line) }
        case .ended(let why): ended(why)
        }
    }

    private func greet(_ line: Data) {
        // What a shell's start-up files print comes first: only a line of the handshake counts.
        guard let greeting = RemoteWire.read(RemoteGreeting.self, from: line), let step = handshake?.receive(greeting) else { return }
        switch step {
        case .send(let answer):
            if case .challenge(_, let host, _, _, _) = greeting { (pipe as? PhoneDirectPipe)?.isProved(by: host) }
            pipe?.send(RemoteWire.line(answer))
        case .showCode(let code):
            state = .waiting(code: code)
            if meeting != nil { digits = code }
            // That Mac gives up asking long before.
            after(15 * 60) { $0.stop(.lost) }
        // It asks nobody about a device it doesn't know: this phone was taken off its list.
        case .refused(.notLooking) where isAdded: stop(.removed)
        case .refused(let why): stop(.init(why))
        case .otherHost(let name): stop(.otherMachine(name: name))
        case .welcome(let host, let hostName, _):
            attempt = 0
            saysUpdates = false
            // (What "/" offers stays, somebody may be looking at it: a new list comes with this line.)
            (chatOptions, optionsAgents) = ([:], [:])
            chatUsage = [:]
            mac.name = hostName
            state = .on
            if meeting != nil { meet(host) } else if !isAdded { register() }
            // Earlier entries that didn't come are only sent with all of it.
            for key in watching.keys { ask(.watch(chat: key, have: fetching.contains(key) || lookedInto.contains(key) || saidHere[key] != nil || holdsRefused(key) ? nil : chats[key]?.mark, most: most[key])) }
            artifacts.forgetOwn()
            for key in watching.keys {
                media.lookAgain(key)
                artifacts.lookAgain(key)
            }
            artifacts.lookAgainMissingThumbnails()
            sendWaitingPresses()
            sendKept()
            if digits == nil || isAdded { beat() }
        }
    }

    private func ended(_ why: PhoneSSHEnd) {
        // The setup link's key is taken out there as soon as the new one is in: its answer may have got lost.
        if !isAdded, isKeySent, why == .keyRefused, !triesNewKey {
            triesNewKey = true
            letGo()
            return connect()
        }
        let wasOn = isOn
        let trouble: RemoteTrouble = switch why {
        case .unreachable, .maybeRefused, .localNetworkOff: .unreachable
        case .refused: .remoteLoginOff
        case .hostKeyChanged: .hostKeyChanged
        case .keyRefused: .keyRefused
        case .exited(let code, let said): RemoteTrouble(exitCode: Int32(truncatingIfNeeded: code), errorText: said, wasConnected: wasOn)
        case .lost: .lost
        case .other(let why): why
        }
        hint = why == .maybeRefused ? .maybeLoginOff : why == .localNetworkOff ? .localNetworkOff : nil
        if meeting?.isLeaving == true { return comeBack() }
        stop(trouble)
    }

    /// Ends this try and says why; tries again later where that can help.
    private func stop(_ why: RemoteTrouble) {
        letGo()
        // It is back, and doesn't let this phone in.
        if updating != nil, !isOffline, !isFromUpdate(why), !triesAgain(why) { endUpdate(nil) }
        state = .trouble(why)
        guard isAwake, triesAgain(why) else { return finishPresses() }
        // At once the first time, then 2, 4, 8 … seconds, at most a minute: the person is looking.
        // (An update there takes seconds.)
        let wait = attempt == 0 ? 0.3 : min(isUpdating ? 3 : 60, pow(2, Double(min(attempt, 6))))
        attempt += 1
        let seconds = wait * world.second
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
        dropOldPresses()
    }

    private func triesAgain(_ why: RemoteTrouble) -> Bool {
        // The person is at the setup page and has a button.
        guard isAdded || isKeySent else { return false }
        return switch why {
        // On another network a stranger may have its address, and a Mac that was busy or closing is soon back.
        case .hostKeyChanged, .remoteLoginOff, .tryLater: mac.seen != nil
        // (Also for the moment in which the old app is gone and the new one isn't there.)
        case _ where isFromUpdate(why): true
        default: why.triesAgain
        }
    }

    private func letGo() {
        generation += 1
        clock?.cancel()
        clock = nil
        pipe?.close()
        pipe = nil
        handshake = nil
        digits = nil
        saidYes = false
        endLookings()
        endReadings()
        updateWasCut()
        // (What runs in a terminal there goes on.)
        grants = nil
        bytes.lineEnded()
        guard isFresh else { return }
        isFresh = false
        heardOf = []
        lineLooked = false
        comingOptions = []
        comingUsage = []
        mac.seen = Date()
        onKeep?()
    }

    private func after(_ seconds: Double, _ body: @escaping @MainActor (PhoneLink) -> Void) {
        clock?.cancel()
        let current = generation, seconds = seconds * world.second
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.generation == current else { return }
            body(self)
        }
    }

    /// Every half minute: a line that died without a word is noticed.
    private func beat() { after(30) { $0.knock(grace: 10) } }

    private func knock(grace: Double) {
        let before = heard
        ask(.ping)
        after(grace) { link in if link.heard == before { link.stop(.lost) } else { link.beat() } }
    }

    /// The app is back, or the phone is on another network: is the line still there?
    public func check() {
        guard isAwake else { return }
        if isOn { return knock(grace: 5) }
        guard case .trouble(let why) = state, triesAgain(why) else { return }
        attempt = 0
        connect()
    }

    // MARK: Being connected

    /// That Mac let this phone in.
    private func meet(_ host: String) {
        guard let meeting, !isAdded else { return }
        mac.host = host
        if meeting.known == host || saidYes { return keepMac() }
        // Its person was faster: the digits stay until the one here has compared them.
        guard digits == nil else {
            // They don't stay for good: a phone put away here must not say yes an hour later. Two Macs give each other as long.
            return after(300) { link in
                link.ask(.forgetMe)
                link.stop(.unanswered)
            }
        }
        // It knows this phone from before, but not the other way round. It could be any Mac, so both are asked.
        guard !meeting.askedAgain else { return stopSettingUp("Remove this iPhone there, then try again.") }
        self.meeting?.askedAgain = true
        self.meeting?.isLeaving = true
        ask(.askAgain)
        after(5) { $0.comeBack() }
    }

    private func comeBack() {
        meeting?.isLeaving = false
        letGo()
        connect()
    }

    /// The person here compared the digits. `code`: those that were on screen when they pressed.
    public func allow(_ code: String) {
        guard meeting != nil, !isAdded, digits == code, !saidYes else { return }
        saidYes = true
        if isOn { keepMac() }
    }

    /// No, Cancel, or the page was left.
    public func refuse() {
        guard meeting != nil, !isAdded else { return }
        sleep()
    }

    private func keepMac() {
        isAdded = true
        if isOn { beat() }
        meeting = nil
        onAdded?()
        if let offer { take(offer) }
        digits = nil
    }

    // MARK: Being set up

    private func register() {
        guard let newKey else { return }
        // It got in with the new key: that Mac has it.
        if triesNewKey { return keepKey() }
        // Asked before the connection dropped: that press is sent again by itself.
        guard !order.contains(where: { if case .register = presses[$0]?.request { true } else { false } }) else { return }
        isKeySent = true
        press({ .register(id: $0, key: newKey.publicLine) }) { [weak self] problem in
            guard let self, !self.isAdded else { return }
            guard let problem else { return self.keepKey() }
            // No answer: the next connection finds out.
            if self.isOn { self.stopSettingUp(problem) }
        }
    }

    private func keepKey() {
        guard let newKey, !isAdded else { return }
        guard world.keys.save(newKey.secret, as: mac.keyName) else {
            return stopSettingUp("This iPhone\u{2019}s keychain couldn\u{2019}t be written to. Unlock the phone and scan a new code.")
        }
        setupKey = nil
        isAdded = true
        drop { if case .register = $0 { true } else { false } }
        onAdded?()
        if let offer { take(offer) }
    }

    private func stopSettingUp(_ problem: String) {
        isKeySent = false
        letGo()
        state = .trouble(.other(problem))
    }

    // MARK: What that Mac says

    private func hear(_ line: Data) {
        guard let numbered = RemoteWire.read(RemoteNumbered.self, from: line) else { return }
        // None can go missing over one connection; if one did, everything on screen is asked for again.
        if numbered.n != expected { for key in watching.keys { ask(.watch(chat: key, have: nil, most: most[key])) } }
        expected = numbered.n + 1
        guard let event = numbered.event else { return }
        switch event {
        case .projects(let new):
            var projects = new.projects
            for index in projects.indices where projects[index].icon == nil { projects[index].icon = mac.projects.first { $0.id == projects[index].id }?.icon }
            mac.projects = projects
            // The first list of a connection is whole: an older Aere there says none.
            mac.chats = new.chats(after: isFresh ? mac.chats : nil)
            startedChatsAreThere()
            if !isFresh {
                dropFilesOfGoneChats()
                expectUpdate()
            }
            takesEdits = new.takesEdits ?? false
            takesPins = new.takesPins ?? false
            forgetEditsThatAreThere()
            changesProjects = new.changesProjects ?? false
            setsUpProjects = new.setsUpProjects ?? false
            if changesDesigns != (new.changesDesigns == true) { changesDesigns = new.changesDesigns == true }
            if pinsArtifacts != (new.pinsArtifacts == true) { pinsArtifacts = new.pinsArtifacts == true }
            // (Said when it changed.)
            mac.archived = setsUpProjects ? new.archived ?? mac.archived : nil
            if setups.keys.contains(where: { id in !mac.projects.contains { $0.id == id } }) { setups = setups.filter { id, _ in mac.projects.contains { $0.id == id } } }
            forgetProjectEditsThatAreThere()
            mac.takesFiles = new.takesFiles
            mac.startsThreads = new.startsThreads
            mac.makesProjects = new.makesProjects
            mac.agents = new.agents
            looksForAgents = new.looksForAgents ?? false
            if showsMedia != (new.showsMedia == true) { showsMedia = new.showsMedia == true }
            if showsArtifacts != (new.showsArtifacts == true) { showsArtifacts = new.showsArtifacts == true }
            // (Those there are, also one that is being archived or deleted from here: that Mac may refuse.)
            let lists = Set((projects.map(\.id) + [RemoteWire.noProject]).map(\.uuidString))
            mac.artifacts = new.listsArtifacts == true ? (mac.artifacts ?? [:]).filter { lists.contains($0.key) } : nil
            mac.options = new.takesPicks == true ? mac.options ?? [:] : nil
            mac.usage = new.saysUsage == true ? mac.usage ?? [:] : nil
            // The page was opened before that Mac said that it can.
            if usagePages > 0, !isFresh { askForUsage() }
            keepsNotes = new.keepsNotes == true
            switchesAgents = new.switchesAgents == true
            switchesProjectAgents = new.switchesProjectAgents == true
            makesFolders = new.makesFolders == true
            takesFolders = new.takesFolders == true
            takesFreeModes = new.takesFreeModes == true
            takesSettings = new.takesSettings == true
            if !keepsNotes { notes = nil }
            pluginAgents = new.pluginAgents
            if pluginAgents == nil { plugins = [:] }
            if !takesSettings { settings = nil }
            if !isFresh {
                askForNotes()
                askForSettings()
                askForPlugins()
            }
            offers = new.signIns
            if let addresses = new.addresses { mac.take(addresses: addresses) }
            if let about = new.about, mac.direct != nil {
                mac.kind = RemoteMachineKind(said: about.kind).rawValue
                if let route = about.route?.cleaned { mac.direct = route.keepingTailscale(of: mac.direct) }
            }
            mac.seen = Date()
            let isFirst = !isFresh
            isFresh = true
            onKeep?()
            signInsWereOffered()
            waitWithRefused()
            lineLooked = true
            if isFirst { signInsAreSaidAgain() }
            if isFirst || outgoing.contains(where: { $0.waits == true }) { goOn() }
        case .signIn(let new): hear(new)
        case .chat(let chat):
            guard watching[chat.id] != nil else { return }
            gone.remove(chat.id)
            fetching.remove(chat.id)
            // (An older Aere there began a chat of its own beside the earlier one, which keeps its pictures.)
            if let before = wentOnFrom[chat.id], chat.state.earlier != before { media.moves(from: before, to: chat.id) }
            media.comes(chat)
            chats[chat.id] = chat
            came(chat)
        case .changed(let change):
            guard watching[change.chat] != nil else { return }
            guard var chat = chats[change.chat], chat.apply(change) else {
                return ask(.watch(chat: change.chat, have: nil, most: most[change.chat]))
            }
            chats[change.chat] = chat
            came(chat)
        case .gone(let key):
            (chats[key], began[key]) = (nil, nil)
            // Opened here before that Mac has started it: it comes by itself then.
            guard !outgoing.contains(where: { $0.startsChat == true && $0.chat == key }), unstarted[key.uuidString] == nil else { return }
            gone.insert(key)
            forgetMedia(of: key)
            artifacts.forget(key)
            if holdsRefused(key) { goOn() }
        case .done(let id, let problem): finish(id, problem)
        case .alerts(let offer): take(offer)
        case .update(let new): take(new)
        case .options(let new):
            if let chat = new.chat { if watching[chat] != nil { (chatOptions[chat], optionsAgents[chat]) = (new.options, new.agent) } } else {
                if new.isComing == true { comingOptions.insert(new.agent) } else { comingOptions.remove(new.agent) }
                mac.options?[new.agent] = new.options
                onKeep?()
            }
        case .commands(let new):
            if let chat = new.chat { if watching[chat] != nil { chatCommands[chat] = new } } else {
                mac.commands = (mac.commands ?? [:]).merging([new.agent: new.commands]) { $1 }
                onKeep?()
            }
        case .usage(let new):
            if let chat = new.chat { if watching[chat] != nil { chatUsage[chat] = new } } else {
                if new.isComing == true { comingUsage.insert(new.agent) } else { comingUsage.remove(new.agent) }
                // While it asks it may know less than was known here.
                if new.isComing != true || !new.limits.isEmpty || new.needsSignIn == true { mac.usage?[new.agent] = new }
                onKeep?()
            }
        case .notes(let new): notes = new
        case .plugins(let new): plugins[new.agent] = new
        case .kitPicture(let key, let data, let isWhole): kitPictures[key] = PhoneKitPicture(data: data, isWhole: isWhole)
        case .settings(let new): settings = new
        case .keyChanged(let id, let answer): keyAsks.removeValue(forKey: id)?.resume(returning: answer)
        case .note(let id, let text): readings.removeValue(forKey: id)?.resume(returning: text.map(PhoneNoteText.text) ?? .gone)
        case .folders(let id, let folders): lookings.removeValue(forKey: id)?.resume(returning: folders)
        case .projectSetup(let project, let settings): setups[project] = settings
        case .projectSettings(let id, let settings):
            guard let ask = settingsAsks.removeValue(forKey: id) else {
                // (It was only pointed back at the open one, which may have changed meanwhile.)
                if let settings, let project = followedSetup, id == Self.follow(project) { setups[project] = settings }
                return
            }
            // It says only what is another than this.
            if let settings, followedSetup == ask.project, setsUpProjects { setups[ask.project] = settings }
            ask.answer.resume(returning: settings)
        case .media(let id, let one): mediaAsks.removeValue(forKey: id)?.answer.resume(returning: one)
        case .file(let id, let state): fileAsks.removeValue(forKey: id)?.resume(returning: state)
        case .mediaChanged(let chat): media.changed(chat)
        case .artifact(let id, let one): artifactAsks.removeValue(forKey: id)?.answer.resume(returning: one)
        case .artifactChanged(let id): artifacts.changed(id)
        case .artifacts(let project, let items):
            let had = mac.artifacts?[project.uuidString] ?? []
            guard mac.artifacts != nil, mac.artifacts?[project.uuidString] != items else { return }
            mac.artifacts?[project.uuidString] = items
            artifacts.changed(in: project, from: had, to: items)
            onKeep?()
        // For Macs only.
        case .stream(let stream, let message): bytes.hear(message, on: stream)
        case .grants(let state):
            grants = state
            if !state.grants.terminal { terminals = [] }
            if hasTerminal != state.offers(.terminal) || hasScreen != state.offers(.screen) {
                mac.hasTerminal = state.offers(.terminal)
                mac.hasScreen = state.offers(.screen)
                onKeep?()
            }
        case .terminals(let list): terminals = RemoteTerminal.list(list)
        case .port, .browse, .stopBrowsing, .browsingDone, .browsingOpen, .pong: break
        case .ended(let why): if meeting?.isLeaving == true { comeBack() } else { stop(.init(why)) }
        }
    }

    func ask(_ request: RemoteRequest) { if isOn { pipe?.send(RemoteWire.line(request)) } }

    // MARK: Chats on screen

    /// Every `watch` has its `unwatch`: a thread and its question are two pages of the same chat.
    public func watch(_ chat: UUID) {
        watching[chat, default: 0] += 1
        guard watching[chat] == 1 else { return }
        // (Where it goes on with another agent: as much as is on the page.)
        most[chat] = max(Self.firstEntries, wentOnFrom[chat].flatMap { most[$0] } ?? 0)
        ask(.watch(chat: chat, have: nil, most: most[chat]))
    }

    public func unwatch(_ chat: UUID) {
        guard let count = watching[chat] else { return }
        if count > 1 { watching[chat] = count - 1; return }
        watching[chat] = nil
        most[chat] = nil
        fetching.remove(chat)
        lastAsk[chat] = chats[chat].map { $0.state.ask?.id ?? "" } ?? lastAsk[chat]
        (chats[chat], began[chat]) = (nil, nil)
        (chatOptions[chat], optionsAgents[chat]) = (nil, nil)
        chatCommands[chat] = nil
        chatUsage[chat] = nil
        pickProblems[chat] = nil
        gone.remove(chat)
        media.leaves(chat)
        for (id, one) in mediaAsks where one.chat == chat {
            mediaAsks[id] = nil
            one.answer.resume(returning: nil)
        }
        artifacts.leaves(chat)
        for (id, one) in artifactAsks where one.chat == chat {
            artifactAsks[id] = nil
            one.answer.resume(returning: nil)
        }
        ask(.unwatch(chat: chat))
    }

    func isWatching(_ chat: UUID) -> Bool { watching[chat] != nil }

    /// Earlier entries, as far as that Mac has them.
    public func showMore(_ chat: UUID) {
        guard isOn, let now = most[chat], (chats[chat]?.hidden ?? 0) > 0 else { return }
        most[chat] = max(now, chats[chat]?.entries.count ?? 0) + Self.firstEntries * 2
        fetching.insert(chat)
        ask(.watch(chat: chat, have: nil, most: most[chat]))
    }
    public func isFetching(_ chat: UUID) -> Bool { fetching.contains(chat) }

    /// The person looked at what it did last.
    public func saySeen(_ chat: UUID) { if chats[chat]?.state.isUnseen == true { ask(.seen(chat: chat)) } }

    // MARK: Usage

    /// That Mac says what its agents say about their usage.
    public var saysUsage: Bool { mac.usage != nil }
    /// How full a chat on screen is, 0 to 1. Nil: its agent hasn't said.
    public func fullness(of chat: UUID) -> Double? { chatUsage[chat]?.full }
    /// What its agent says about a chat on screen: its tokens and what it cost. Nil: nothing yet.
    public func usage(ofChat chat: UUID) -> RemoteUsage? { chatUsage[chat] }
    /// What that agent said last about its plan. Nil: nothing yet.
    public func usage(of agent: String) -> RemoteUsage? { mac.usage?[agent] }
    /// It is being asked now.
    public func looksForUsage(of agent: String) -> Bool { isFresh && (comingUsage.contains(agent) || (usagePages > 0 && mac.usage?[agent] == nil)) }
    private var comingUsage: Set<String> = []
    /// Those on screen that show it.
    private var usagePages = 0

    /// The person looks at it: that Mac asks the agents nobody used there for a while. Until the task is cancelled.
    public func followUsage() async {
        usagePages += 1
        defer { usagePages -= 1 }
        while !Task.isCancelled {
            askForUsage()
            try? await Task.sleep(for: .seconds(300 * world.second))
        }
    }
    private func askForUsage() { if saysUsage { ask(.usage) } }

    // MARK: What can be picked

    /// For a new chat with `agent`, as it would start. Nil: that Mac doesn't let a phone pick, or hasn't heard from this agent yet.
    public func options(for agent: String) -> [RemoteOption]? { mac.options?[agent].flatMap { $0.isEmpty ? nil : $0 } }

    /// `options(for:)` is empty because that Mac is only now asking the agent, which takes a few seconds the first time.
    public func looksForOptions(of agent: String) -> Bool { isFresh && comingOptions.contains(agent) }
    private var comingOptions: Set<String> = []

    /// For a chat on screen (`watch`), as it is now, with what was just picked here. Nil: nothing can be picked, as while it is asleep.
    public func options(in chat: UUID) -> [RemoteOption]? {
        guard takesPicks, let options = chatOptions[chat], !options.isEmpty, chats[chat].map({ $0.state.agent == optionsAgents[chat] }) != false, nextAgent(in: chat) == nil else { return nil }
        return options.map { option in
            var option = option
            if let mine = picking[chat]?[option.id], option.takes(mine.value) { option.value = mine.value }
            return option
        }
    }

    /// What "/" offers there. Until that chat has said (it may be asleep): what its agent offers anywhere.
    public func commands(in chat: UUID) -> [RemoteAgentCommand] {
        // (Another agent may be on its way there, or have it by now.)
        let agent = nextAgent(in: chat)?.agent ?? chats[chat]?.state.agent ?? thread(chat)?.agent ?? ""
        return chatCommands[chat].flatMap { $0.agent == agent ? $0.commands : nil } ?? commands(for: agent)
    }
    public func commands(for agent: String) -> [RemoteAgentCommand] { mac.commands?[agent] ?? [] }

    /// Changes a chat that is there. Shown at once; if that Mac refuses, it goes back and `pickProblem` says why. `isSure`: the person was
    /// warned of a mode that may ask nothing.
    public func pick(_ value: String, for option: String, isSure: Bool = false, in chat: UUID) {
        guard let now = options(in: chat)?.first(where: { $0.id == option }), now.value != value, now.takes(value), RemotePhoneLimits.mayPick(value, for: now, isSure: isSure && takesFreeModes) else { return }
        pickProblems[chat] = nil
        picks += 1
        let mine = picks
        picking[chat, default: [:]][option] = (value, mine)
        press({ .option(id: $0, chat: chat, option: option, value: value, isSure: isSure ? true : nil) }) { [weak self] problem in
            // Another one was picked since.
            guard let self, self.picking[chat]?[option]?.press == mine else { return }
            self.picking[chat]?[option] = nil
            if let problem, self.watching[chat] != nil { self.pickProblems[chat] = problem }
        }
    }
    /// Why the last pick in this chat didn't work. Gone with the next one.
    public func pickProblem(in chat: UUID) -> String? { pickProblems[chat] }
    func clearPickProblem(in chat: UUID) { pickProblems[chat] = nil }
    func showPickProblem(_ problem: String, in chat: UUID) { if watching[chat] != nil { pickProblems[chat] = problem } }

    /// The folders there. `path` nil: where to begin, with those used last in front. Nil: no answer.
    public func folders(_ path: String? = nil) async -> RemoteFolders? {
        guard isOn, takesPicks else { return nil }
        let id = UUID().uuidString, seconds = 10 * world.second
        return await withCheckedContinuation { continuation in
            lookings[id] = continuation
            ask(.folders(id: id, path: path))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.lookings.removeValue(forKey: id)?.resume(returning: nil)
            }
        }
    }

    private func endLookings() {
        let waiting = lookings.values, settings = settingsAsks.values, media = mediaAsks.values, files = fileAsks.values, made = artifactAsks.values, keys = keyAsks.values
        (lookings, settingsAsks, mediaAsks, fileAsks, artifactAsks, keyAsks) = ([:], [:], [:], [:], [:], [:])
        waiting.forEach { $0.resume(returning: nil) }
        settings.forEach { $0.answer.resume(returning: nil) }
        media.forEach { $0.answer.resume(returning: nil) }
        files.forEach { $0.resume(returning: nil) }
        made.forEach { $0.answer.resume(returning: nil) }
        keys.forEach { $0.resume(returning: nil) }
    }

    /// That Mac says what its agents made.
    public var listsArtifacts: Bool { mac.artifacts != nil }
    /// All that was made in a project, or in the chats outside projects (`RemoteWire.noProject`), pinned first then newest change first.
    public func artifacts(of project: UUID) -> [RemoteArtifactItem] {
        let all = mac.artifacts?[project.uuidString] ?? []
        let resolved: [RemoteArtifactItem] = artifactEdits.isEmpty ? all : all.compactMap { item in
            var item = item
            for edit in artifactEdits where edit.artifact == item.id {
                switch edit.what {
                case .rename(let title): item.title = title
                case .delete: return nil
                case .pin(let isPinned): item.pinned = isPinned ? true : nil
                case .makeLatest, .duplicate, .design: break
                }
            }
            return item
        }
        return resolved.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            return a.changed != b.changed ? a.changed > b.changed : a.number > b.number
        }
    }
    /// Shown at once. Returns why that Mac didn't do it, and it is as before then.
    public func edit(artifact: UUID, of project: UUID, _ edit: RemoteArtifactEdit) async -> String? {
        if case .pin = edit, !pinsArtifacts {
            return "Update Aere on \(name) to pin artifacts."
        }
        var what = edit
        if case .rename(let words) = edit {
            let name = RemoteNames.oneLine(words, limit: 80)
            guard !name.isEmpty, name != artifacts(of: project).first(where: { $0.id == artifact })?.title else { return nil }
            what = .rename(name)
        }
        editCount += 1
        let mine = editCount
        artifactEdits.append((artifact, what, mine))
        let problem = await press { .artifactEdit(id: $0, project: project, artifact: artifact, what) }
        // (That Mac's new list comes before its answer.)
        artifactEdits.removeAll { $0.number == mine }
        return problem
    }

    /// Offline design edits persisted for this Mac (FIFO order per artifact).
    var allKeptChanges: [KeptDesignChange] { keptChanges.values.flatMap { $0 } }

    /// Coalesces `change` into the tail of `artifact`'s queue when under `maxBytes`, or appends a separate queued item
    /// so an earlier unacknowledged edit is never silently overwritten.
    @discardableResult
    private func enqueueKept(_ change: RemoteDesignEdit.Change, of artifact: UUID, in project: UUID, updatedAt: Date = Date(), forceFresh: Bool = false) -> Bool {
        guard change.bytes <= RemoteDesignEdit.Change.maxBytes else { return false }
        var queue = keptChanges[artifact] ?? []
        if let last = queue.last, last.project == project, !sendingKept.contains(artifact) || queue.count > 1 {
            let merged = last.change.then(change)
            if merged.bytes <= RemoteDesignEdit.Change.maxBytes {
                queue[queue.count - 1] = KeptDesignChange(mac: id, artifact: artifact, project: project, change: merged, updatedAt: max(last.updatedAt, updatedAt))
                keptChanges[artifact] = queue
                return true
            }
        }
        queue.append(KeptDesignChange(mac: id, artifact: artifact, project: project, change: forceFresh ? change.again : change, updatedAt: updatedAt))
        keptChanges[artifact] = queue
        return true
    }

    func restoreKeptChanges(_ items: [KeptDesignChange]) {
        var changed = false
        for item in items.sorted(by: { $0.updatedAt < $1.updatedAt }) where item.mac == id && item.change.bytes <= RemoteDesignEdit.Change.maxBytes {
            if keptChanges[item.artifact]?.contains(where: { $0.change.id == item.change.id }) == true { continue }
            if enqueueKept(item.change, of: item.artifact, in: item.project, updatedAt: item.updatedAt) {
                changed = true
            }
        }
        if changed, isOn { sendKept() }
    }

    /// What was changed on a design whose screen went before this Mac had it.
    func keep(_ change: RemoteDesignEdit.Change, of artifact: UUID, in project: UUID) {
        if enqueueKept(change, of: artifact, in: project, forceFresh: true) {
            onKeptChanges?(false)
        }
        if isOn { sendKept() }
    }

    private func sendKept() {
        guard isOn else { return }
        for (artifact, queue) in keptChanges where !sendingKept.contains(artifact) {
            guard let head = queue.first else { continue }
            sendingKept.insert(artifact)
            let sent = head.change
            Task { [weak self] in
                guard let self else { return }
                let problem = await self.edit(artifact: artifact, of: head.project, .design(.change(sent)))
                self.sendingKept.remove(artifact)
                guard var current = self.keptChanges[artifact], current.first?.change.id == sent.id else {
                    if self.isOn, self.keptChanges[artifact]?.isEmpty == false { self.sendKept() }
                    return
                }
                if problem == nil {
                    // Only remove once the Mac acknowledged it; remaining queued edits follow in FIFO order.
                    current.removeFirst()
                    self.keptChanges[artifact] = current.isEmpty ? nil : current
                    self.onKeptChanges?(false)
                    if self.isOn, !current.isEmpty { self.sendKept() }
                } else {
                    // Next try gets a fresh id and `on: ""` so the Mac joins it cleanly.
                    current[0].change = sent.again
                    self.keptChanges[artifact] = current
                    self.onKeptChanges?(false)
                }
            }
        }
    }

    public func mayEditArtifacts(of project: UUID) -> Bool { isFresh && listsArtifacts && isList(project) }
    /// It is a project here, and no chat.
    private func isList(_ place: UUID) -> Bool { place == RemoteWire.noProject || project(place) != nil }

    /// Nil: no answer, or nobody looks at that chat any more. `chat`: or the project that lists it.
    func artifact(_ one: RemoteArtifactAsk, in chat: UUID) async -> RemoteArtifact? {
        guard isOn, isWatching(chat) || isList(chat) else { return nil }
        let id = UUID().uuidString, seconds = 120 * world.second
        return await withCheckedContinuation { continuation in
            artifactAsks[id] = (chat, continuation)
            ask(.artifact(id: id, chat: chat, one))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.artifactAsks.removeValue(forKey: id)?.answer.resume(returning: nil)
            }
        }
    }

    /// Nil: no answer. (That Mac may have to ask a slow website first.)
    func media(_ one: RemoteMediaAsk, in chat: UUID) async -> RemoteMedia? {
        guard isOn else { return nil }
        let id = UUID().uuidString, seconds = 70 * world.second
        return await withCheckedContinuation { continuation in
            mediaAsks[id] = (chat, continuation)
            ask(.media(id: id, chat: chat, one))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.mediaAsks.removeValue(forKey: id)?.answer.resume(returning: nil)
            }
        }
    }

    // MARK: Threads and chats, renamed, settled and taken away

    /// A thread or a chat that is there, on a Mac that lets it be changed from here. Never a project's coordinator.
    public func mayEdit(_ chat: UUID) -> Bool {
        isFresh && takesEdits && isOnMac(chat) && !gone.contains(chat) && !mac.projects.contains { $0.coordinator?.id == chat }
    }

    public func mayPin(_ chat: UUID) -> Bool {
        mayEdit(chat) && takesPins && !isPlain(chat)
    }

    private func isPlain(_ chat: UUID) -> Bool {
        mac.chats?.contains { $0.id == chat } == true
    }

    /// Shown at once. Returns why that Mac didn't do it, and it is as before then.
    public func edit(_ chat: UUID, _ edit: RemoteChatEdit) async -> String? {
        if case .pin = edit, !takesPins {
            return "That Mac\u{2019}s Aere doesn\u{2019}t support pinning threads yet."
        }
        var what = edit
        if case .rename(let words) = edit {
            let name = RemoteNames.oneLine(words, limit: 80)
            // Nothing typed keeps the name it has.
            guard !name.isEmpty, name != thread(chat)?.title else { return nil }
            what = .rename(name)
        }
        editCount += 1
        let mine = editCount
        edits[chat, default: []].append(Edit(what: what, number: mine))
        if let problem = await press({ .edit(id: $0, chat: chat, what) }) {
            forgetEdits(of: chat) { $0.number == mine }
            return problem
        }
        if what == .delete {
            media.forget(chat)
            drafts[chat.uuidString] = nil
            if let written = draftFiles.removeValue(forKey: chat.uuidString) { files.remove(written) }
            letGo { $0.chat == chat }
        }
        // Its list says so any moment. If it never does, that Mac knows better.
        let seconds = 5 * world.second
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.forgetEdits(of: chat) { $0.number == mine }
        }
        return nil
    }

    /// A thread's work is merged into the branch it was shown with (`RemoteThread.merge`). Nothing is shown before it is done.
    public func bringIn(_ chat: UUID, _ merge: RemoteMerge) async -> String? { await press { .edit(id: $0, chat: chat, .bringIn(into: merge.into, commit: merge.commit)) } }

    /// What to ask a thread for whose work doesn't fit yet goes in front of what is in its box: it is the person who sends it.
    public func suggest(_ words: String, project: UUID, chat: UUID) {
        let old = draft(project: project, chat: chat)
        guard !old.contains(words) else { return }
        setDraft([words, old].filter { !$0.isEmpty }.joined(separator: "\n\n"), project: project, chat: chat)
    }

    private func forgetEdits(of chat: UUID, where isOver: (Edit) -> Bool) {
        guard let kept = edits[chat]?.filter({ !isOver($0) }) else { return }
        edits[chat] = kept.isEmpty ? nil : kept
    }

    private func edited(_ rows: [RemoteThread]) -> [RemoteThread] {
        guard !edits.isEmpty else { return rows }
        return rows.compactMap { row in
            var row = row
            for edit in edits[row.id] ?? [] {
                switch edit.what {
                case .rename(let title): row.title = title
                case .resolve: (row.group, row.isUnseen, row.question) = ("resolved", nil, nil)
                case .reopen: row.group = "idle"
                case .pin(let pinned): row.isPinned = pinned ? true : nil
                case .close, .delete: return nil
                case .bringIn: break
                }
            }
            return row
        }
    }

    private func forgetEditsThatAreThere() {
        for chat in edits.keys {
            let row = mac.projects.lazy.flatMap(\.threads).first { $0.id == chat } ?? mac.chats?.first { $0.id == chat }
            let mine = edits[chat] ?? []
            // Only what was done last per field counts: pinning and resolving quickly never drop each other's optimistic state.
            for kind in Edit.Kind.allCases {
                guard let last = mine.last(where: { $0.kind == kind }) else { continue }
                let isThere = switch last.what {
                case .rename(let title): row?.title == title
                case .resolve: row?.group == "resolved"
                case .reopen: row.map { $0.group != "resolved" } ?? false
                case .pin(let pinned): (row?.isPinned == true) == pinned
                case .close, .delete: row == nil
                case .bringIn: true
                }
                if isThere { forgetEdits(of: chat) { $0.kind == kind } }
            }
        }
    }

    // MARK: Projects, renamed, muted, put away and set up

    /// One that is there, on a Mac that lets it be changed from here.
    public func mayChange(project id: UUID) -> Bool { isFresh && changesProjects && mac.projects.contains { $0.id == id } }

    /// Shown at once. Returns why that Mac didn't do it, and it is as before then.
    public func change(project id: UUID, _ change: ProjectChange) async -> String? {
        var what = change
        if case .rename(let words) = change {
            let name = RemoteNames.oneLine(words, limit: 80)
            guard !name.isEmpty, name != project(id)?.name else { return nil }
            what = .rename(name)
        }
        editCount += 1
        let mine = editCount
        projectEdits[id, default: []].append(ProjectEdit(what: what, number: mine))
        let problem = await press({ press in
            switch what {
            case .rename(let name): .project(id: press, .rename(project: id, name: name))
            case .mute(let isMuted): .project(id: press, .mute(project: id, isMuted))
            case .archive: .project(id: press, .archive(project: id))
            case .icon(let icon): .project(id: press, .icon(project: id, icon))
            case .newCoordinator(let chat): .project(id: press, .newCoordinator(project: id, chat: chat))
            case .delete: .project(id: press, .remove(project: id))
            }
        })
        if let problem {
            forgetEdits(ofProject: id) { $0.number == mine }
            return problem
        }
        let seconds = 5 * world.second
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.forgetEdits(ofProject: id) { $0.number == mine }
        }
        return nil
    }

    private func forgetEdits(ofProject id: UUID, where isOver: (ProjectEdit) -> Bool) {
        guard let kept = projectEdits[id]?.filter({ !isOver($0) }) else { return }
        projectEdits[id] = kept.isEmpty ? nil : kept
    }

    private func edited(_ project: RemoteProject) -> RemoteProject? {
        var project = project
        for edit in projectEdits[project.id] ?? [] {
            switch edit.what {
            case .rename(let name): project.name = name
            case .mute(let isMuted): project.isMuted = isMuted ? true : nil
            case .icon(let icon): project.icon = icon
            case .newCoordinator(let chat): if project.coordinator?.id == chat { project.coordinator = nil }
            case .archive, .delete: return nil
            }
        }
        return project
    }

    private func forgetProjectEditsThatAreThere() {
        for (id, all) in projectEdits {
            let there = mac.projects.first { $0.id == id }
            // Only the last of each kind counts: muted and heard again, the list from before says the same.
            forgetEdits(ofProject: id) { edit in
                switch all.last(where: { $0.what.isSameKind(as: edit.what) })?.what ?? edit.what {
                case .rename(let name): there?.name == name
                case .mute(let isMuted): (there?.isMuted == true) == isMuted
                case .icon(let icon): there?.icon == icon
                case .newCoordinator(let chat): there?.coordinator?.id != chat
                case .archive, .delete: there == nil
                }
            }
        }
    }

    /// How one is set up there now. Nil: no answer, or it isn't open there any more.
    public func settings(of project: UUID) async -> RemoteProjectSettings? {
        guard isOn, mayChange(project: project) else { return nil }
        let id = UUID().uuidString, seconds = 10 * world.second
        let answer = await withCheckedContinuation { continuation in
            settingsAsks[id] = (project, continuation)
            ask(.projectSettings(id: id, project: project))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.settingsAsks.removeValue(forKey: id)?.answer.resume(returning: nil)
            }
        }
        // (Whoever is asked goes on saying what changes: only the project whose page is open is to be heard of.)
        if setupPages[project] == nil, isOn, setsUpProjects { ask(.projectSettings(id: followedSetup.map(Self.follow) ?? "", project: followedSetup ?? RemoteWire.noProject)) }
        return answer
    }
    private static func follow(_ project: UUID) -> String { "follow/" + project.uuidString }
    /// Its page is gone: that Mac needn't say its changes any more.
    public func endSettings(of project: UUID) {
        setupPages[project] = setupPages[project].flatMap { $0 > 1 ? $0 - 1 : nil }
        guard followedSetup == project, setupPages[project] == nil else { return }
        followedSetup = nil
        setups[project] = nil
        if isOn, setsUpProjects { ask(.projectSettings(id: "", project: RemoteWire.noProject)) }
    }
    private var followedSetup: UUID?
    /// One of the pages about it comes on screen, and `endSettings` when it goes: one opens over another.
    public func beginSettings(of project: UUID) {
        setupPages[project, default: 0] += 1
        followedSetup = project
    }
    @ObservationIgnored private var setupPages: [UUID: Int] = [:]

    /// `before`: what was there when it was opened here.
    public func instruct(_ project: UUID, _ text: String, before: String) async -> String? {
        await press { .project(id: $0, .instruct(project: project, text, before: before)) }
    }

    /// One of its folders. `path`: with `.add`, one that Mac shows (`folders`).
    public func change(folder path: String, of project: UUID, _ change: RemoteFolderChange) async -> String? { await press { .project(id: $0, .folder(project: project, path: path, change)) } }

    public func change(part: String, of project: UUID, _ change: RemotePartChange) async -> String? { await press { .project(id: $0, .part(project: project, part: part, change)) } }

    public func disallow(_ rule: String, in project: UUID) async -> String? { await press { .project(id: $0, .disallow(project: project, rule: rule)) } }

    /// Clears custom per-project model overrides so the project uses global AI Agents defaults again.
    public func resetModels(of project: UUID) async -> String? { await press { .project(id: $0, .resetModels(project: project)) } }

    /// Picks a per-project effort level for `option` (`<role>.<agent>`) on `model`. Empty `effort` clears to default.
    public func pick(effort: String, for option: String, model: String, in project: UUID) async -> String? {
        await press { .project(id: $0, .modelEffort(project: project, option: option, model: model, value: effort)) }
    }

    /// (Only where its settings say what is so now, and so for the next.) Whether its agents may change it.
    public func change(agentsMay rule: RemoteProjectSettings.AgentsMay, of project: UUID) async -> String? { await press { .project(id: $0, .agentsMay(project: project, rule.rawValue)) } }

    /// Undoes what an agent changed about it, or puts it back.
    public func change(agentChange change: UUID, of project: UUID, isUndone: Bool) async -> String? {
        await press { .project(id: $0, .agentChange(project: project, change: change, isUndone: isUndone)) }
    }

    // MARK: Archived projects

    /// Those that aren't in its list now. Without one that was brought back or deleted a moment ago.
    public var archived: [RemoteProject] {
        (mac.archived ?? []).filter { !leavingArchive.contains($0.id) }
    }
    /// Why its page has nothing to show.
    public func goneText(of project: UUID) -> String {
        archived.contains { $0.id == project } ? "This project is archived." : "This project isn\u{2019}t on \(name) any more."
    }
    public var mayChangeArchived: Bool { isFresh && setsUpProjects }

    /// Back into the list, or gone for good. Returns why that Mac didn't do it.
    public func change(archived id: UUID, deletes: Bool) async -> String? {
        leavingArchive.insert(id)
        defer { leavingArchive.remove(id) }
        if let problem = await press({ .project(id: $0, deletes ? .remove(project: id) : .unarchive(project: id)) }) { return problem }
        // (The list says so a moment later.)
        let end = Date().addingTimeInterval(5 * world.second)
        while mac.archived?.contains(where: { $0.id == id }) == true, Date() < end { try? await Task.sleep(for: .seconds(0.05 * world.second)) }
        return nil
    }

    public func pick(model value: String, for option: String, in project: UUID) async -> String? {
        await press { .project(id: $0, .model(project: project, option: option, value: value)) }
    }

    // MARK: Alerts

    private func take(_ offer: RemoteAlertOffer) {
        self.offer = offer
        // While it is being set up nothing of it is kept (`keepKey`).
        guard isAdded else { return }
        let key = offer.arrives ? offer.key : nil
        // That Mac still sends them from before this phone was set up anew, or in the way of an older Aere. Here nothing opens them,
        // so they are off there too.
        if let sent = offer.key, !offer.arrives || (sent.name != mac.alertKey && !wantsAlerts) {
            forgetAlerts()
            onKeep?()
            press({ .alerts(id: $0, on: false, account: nil) }) { _ in }
            return
        }
        if let key, !world.alertKeys.save(key.secret, as: key.name) { return }
        guard key?.name != mac.alertKey else { return }
        forgetAlerts()
        mac.alertKey = key?.name
        onKeep?()
    }

    func forgetAlerts() {
        if let old = mac.alertKey { world.alertKeys.remove(old) }
        mac.alertKey = nil
    }

    /// `account`: whose iCloud this phone uses (`RemoteAlertAccount.word`). Returns why not, in words.
    public func setAlerts(_ on: Bool, account: String?) async -> String? {
        wantsAlerts = on
        defer { wantsAlerts = false }
        return await press { .alerts(id: $0, on: on, account: account) }
    }
    /// One alert in a few seconds.
    public func tryAlert() async -> String? { await press { .tryAlert(id: $0) } }

    // MARK: Presses

    /// Sends what the person did. Returns the problem in plain words; nil: that Mac did it.
    public func press(_ make: (_ id: String) -> RemoteRequest) async -> String? {
        await withCheckedContinuation { continuation in press(make) { continuation.resume(returning: $0) } }
    }

    func press(_ make: (_ id: String) -> RemoteRequest, done: @escaping (String?) -> Void) {
        let id = UUID().uuidString
        let request = make(id)
        guard isOn || state == .connecting || retry != nil else { return done(unsent) }
        presses[id] = Press(request: request, at: Date(), wasSent: isOn, done: done)
        order.append(id)
        ask(request)
        // The next try to connect can be a minute away: the person hears that it didn't go when it is given up, not then.
        let seconds = Self.pressLifetime * world.second
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !self.isOn else { return }
            self.dropOldPresses()
        }
    }

    private var unsent: String { "It wasn\u{2019}t sent: \(name) can\u{2019}t be reached now." }
    var unsure: String { "The connection dropped, so it may not have arrived. Look at the chat before you try again." }
    public var hasPresses: Bool { !order.isEmpty || queue.contains { id in outgoing.first { $0.id == id }?.waits != true } }

    private func finish(_ id: String, _ problem: String?) {
        order.removeAll { $0 == id }
        presses.removeValue(forKey: id)?.done(problem)
    }

    private func finishPresses(keepsUnsent: Bool = false) {
        for id in order {
            guard let press = presses[id] else { continue }
            if keepsUnsent, !press.wasSent, press.request.isMessage { continue }
            finish(id, press.wasSent ? unsure : unsent)
        }
    }

    private func drop(where isOne: (RemoteRequest) -> Bool) {
        for id in order where presses[id].map({ isOne($0.request) }) ?? true { finish(id, nil) }
    }

    private func sendWaitingPresses() {
        dropOldPresses()
        for id in order {
            guard let request = presses[id]?.request else { continue }
            presses[id]?.wasSent = true
            ask(request)
        }
    }

    func isPressed(_ isOne: (RemoteRequest) -> Bool) -> Bool { presses.values.contains { isOne($0.request) } }

    func dropOldPresses() {
        // They wait for it, however long it takes.
        guard !isUpdating else { return }
        let lifetime = Self.pressLifetime * world.second
        for id in order where presses[id].map({ Date().timeIntervalSince($0.at) >= lifetime }) ?? true {
            finish(id, presses[id]?.wasSent == true ? unsure : unsent)
        }
    }

    // MARK: Messages

    /// `next`: another agent goes on with this chat of a project from this message on, only where `mayGoOn(from:)`.
    /// `replyTo`: optional reference to an earlier message in the same chat (`a6` Option A).
    public func send(_ text: String, files: [PhoneFile] = [], project: UUID, chat: UUID?, next: RemoteNextAgent? = nil, replyTo: AgentMessageReply? = nil) {
        let baseText = Self.said(text, with: files)
        guard !baseText.isEmpty else { return }
        let formatted = replyTo?.formattedMessage(baseText) ?? baseText
        // (Written behind the one that brings it: it is for that agent too, whatever becomes of the first.)
        send(Outgoing(id: UUID(), project: project, chat: chat, text: formatted, files: files.isEmpty ? nil : files, next: next ?? chat.flatMap(nextAgent(in:)), asked: asked(in: chat, of: project), replyTo: replyTo))
    }

    /// The question on screen there, "" for none. A chat that was left shows what it had until that Mac has sent it again.
    private func asked(in chat: UUID?, of project: UUID) -> String? {
        guard let chat = chat ?? self.project(project)?.coordinator?.id else { return "" }
        return chats[chat].map { $0.state.ask?.id ?? "" } ?? lastAsk[chat]
    }
    @ObservationIgnored private var lastAsk: [UUID: String] = [:]

    /// The agent that is about to go on with this chat of a project: a message to it is on its way.
    public func nextAgent(in chat: UUID) -> RemoteNextAgent? {
        guard let next = outgoing.last(where: { $0.chat == chat && $0.next != nil && $0.problem == nil })?.next, next.agent != chats[chat]?.state.agent else { return nil }
        return next
    }

    /// What waits in this chat for an agent to be signed in goes back into its box: another one was picked. `forAnother`: only what was for one that
    /// isn't the chat's own, which was picked again.
    public func takeBackWaiting(in chat: UUID, forAnother: Bool) {
        for message in outgoing.reversed() where message.chat == chat && message.waits == true && (!forAnother || message.next != nil) { edit(message.id) }
    }

    private static func said(_ text: String, with files: [PhoneFile]) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty && !files.isEmpty ? RemoteWire.filesOnly(files.count) : text
    }
    /// `PhoneMac.unstarted`.
    private var unstarted: [String: Start] { didSet { onKeep?() } }
    /// How a chat that isn't on its Mac yet is to start: its first message is on its way, or back in the box. Nil: it is there, or isn't one.
    public func start(of chat: UUID) -> Start? {
        unstarted[chat.uuidString] ?? outgoing.first { $0.startsChat == true && $0.chat == chat }?.start
    }

    /// Which chat one goes on from with another agent, and that one's agent. Known here before its Mac says so.
    public func earlier(of chat: UUID) -> (chat: UUID, agentName: String)? {
        guard let before = start(of: chat)?.setup?.goesOnFrom, let name = thread(before)?.agentName ?? chats[before]?.state.agentName, !name.isEmpty else { return nil }
        return (before, name)
    }

    /// Starts a chat outside projects with its first message, which mustn't be empty (it may have only files). Returns the id it has from now on, here and there, so
    /// that its page can be opened at once. `agent`: one of `agents`; nil: that Mac picks. `folder`: a path there (`folders`); nil: none.
    /// `ownCopy`: for a git folder (`RemoteFolders.Folder.isGit`); nil: as that Mac did last. `picks`: what the person changed in
    /// `options(for:)`, by `RemoteOption.id`. All but the agent only where `takesPicks` is true. `goesOnFrom`: a chat of that Mac outside
    /// projects that this one goes on from, where that one worked: only where `mayGoOn(from:)`. `isSure`: as in `pick`. `more`: further folders, only where `takesFolders` is true.
    @discardableResult
    public func startChat(agent: String?, text: String, files: [PhoneFile] = [], folder: String? = nil, ownCopy: Bool? = nil, picks: [String: String] = [:], isSure: Bool = false, goesOnFrom: UUID? = nil, more: [RemoteChatFolder] = []) -> UUID {
        let chat = UUID(), setup = picks.isEmpty && ownCopy == nil && goesOnFrom == nil && more.isEmpty ? nil : RemoteChatSetup(picks: picks, ownCopy: ownCopy, goesOnFrom: goesOnFrom, isSure: isSure ? true : nil, folders: more.isEmpty ? nil : more)
        wentOnFrom[chat] = goesOnFrom
        send(Outgoing(id: UUID(), project: RemoteWire.noProject, chat: chat, text: Self.said(text, with: files), files: files.isEmpty ? nil : files, startsChat: true,
                      start: Start(agent: agent, folder: folder, setup: setup)))
        return chat
    }
    /// Which chat one went on from, by the new one's id, since the app started.
    @ObservationIgnored private var wentOnFrom: [UUID: UUID] = [:]

    /// Not where it goes on under another id: what is on screen stays there.
    private func forgetMedia(of chat: UUID) {
        if let next = wentOnFrom.first(where: { one in one.value == chat && (chats[one.key] != nil || outgoing.contains { $0.chat == one.key }) })?.key { media.moves(from: chat, to: next) } else { media.forget(chat) }
    }

    /// Whether this chat outside projects is still on that Mac.
    public func isThere(_ chat: UUID) -> Bool { !gone.contains(chat) && thread(chat) != nil }

    /// Whether another agent can take over this chat now: it is there, awake, and its agent isn't in the middle of something.
    public func mayGoOn(from chat: UUID) -> Bool { isOn && couldGoOn(from: chat) }

    /// The same as far as this phone knows, also while the line is down.
    public func couldGoOn(from chat: UUID) -> Bool {
        // (One that is signed out isn't among them: then a single other one is enough.)
        guard let there = chats[chat], there.project == RemoteWire.noProject ? switchesAgents : switchesProjectAgents, there.state.closed == nil,
              agents?.contains(where: { $0.kind != there.state.agent }) == true else { return false }
        return there.state.ask == nil && !PhoneText.canStop(there.state) && !["starting", "working", "waiting", "needsYou"].contains(there.state.status) && !outgoing.contains { $0.chat == chat && $0.problem == nil && $0.waits != true }
    }

    /// A new folder `name` in the one that `folders` showed at `place`: where it is now, or why not. Only where `makesFolders` is true.
    public func makeFolder(_ name: String, in place: String) async -> (path: String, problem: String?) {
        let name = RemoteNames.oneLine(name, limit: 80).replacingOccurrences(of: "/", with: "-"), path = (place as NSString).appendingPathComponent(name)
        guard !name.isEmpty else { return (place, "A folder needs a name.") }
        return (path, await press { .project(id: $0, .makeFolder(path: path)) })
    }

    /// That Mac makes a project for this phone, in one of the folders it shows it.
    public var makesProjects: Bool { mac.makesProjects == true }

    /// `folder`: its path there. Nil: in none of the person's. Without a name it has the folder's. Answered once it is in the list, or with why
    /// not. `id`: the same when it is tried again, so that one that was made after all isn't made twice.
    public func makeProject(_ id: UUID, name: String, folder: String?, agent: String?) async -> String? {
        let name = RemoteNames.oneLine(name, limit: 80)
        if let problem = await press({ .project(id: $0, .add(folder: folder ?? "", name: name.isEmpty ? nil : name, agent: agent, id: id)) }) { return project(id) == nil ? problem == unsure ? Self.unsureOfProject : problem : nil }
        let end = Date().addingTimeInterval(20 * world.second)
        while project(id) == nil, Date() < end { try? await Task.sleep(for: .seconds(0.05 * world.second)) }
        return project(id) == nil ? Self.unsureOfProject : nil
    }

    /// (With the same `id` it makes no second one.)
    static var unsureOfProject: String { "The connection dropped. Try again." }

    /// That Mac starts threads of its projects for this phone.
    public var startsThreads: Bool { mac.startsThreads == true }

    /// The same for a new thread of `project`, in its folder or a copy of its own, as the project says. Only where `startsThreads` is true.
    @discardableResult
    public func startThread(in project: UUID, agent: String?, text: String, files: [PhoneFile] = [], picks: [String: String] = [:], isSure: Bool = false, more: [RemoteChatFolder] = []) -> UUID {
        let chat = UUID()
        send(Outgoing(id: UUID(), project: project, chat: chat, text: Self.said(text, with: files), files: files.isEmpty ? nil : files, startsChat: true,
                      start: Start(agent: agent, setup: picks.isEmpty && more.isEmpty ? nil : RemoteChatSetup(picks: picks, isSure: isSure ? true : nil, folders: more.isEmpty ? nil : more), project: project)))
        return chat
    }

    /// That Mac has it, not only this phone.
    private func isOnMac(_ chat: UUID) -> Bool { mac.chats?.contains { $0.id == chat } == true || mac.projects.contains { $0.chats.contains { $0.id == chat } } }

    private func send(_ new: Outgoing) {
        var message = new
        if let chat = new.chat {
            let earlier = outgoing.first { $0.startsChat == true && $0.chat == chat }, changed = unstarted.removeValue(forKey: chat.uuidString)
            // The chat's first message didn't get there: this one starts it.
            if isOnMac(chat) || (earlier != nil && earlier?.problem == nil) {
                (message.startsChat, message.start) = (nil, nil)
            } else if let start = changed ?? earlier.map({ $0.start ?? Start() }) {
                (message.startsChat, message.start, message.isChanged) = (true, start, true)
            }
        }
        send(as: message)
    }

    /// The Mac has the chats that were started here: their first messages did arrive, whatever became of the answer.
    private func startedChatsAreThere() {
        for message in outgoing where message.startsChat == true && message.problem != nil && message.chat.map(isOnMac) == true {
            if message.isChanged != true { discard(message.id) }
            else if let index = outgoing.firstIndex(where: { $0.id == message.id }) { (outgoing[index].startsChat, outgoing[index].start) = (nil, nil) }
        }
        for key in unstarted.keys where UUID(uuidString: key).map(isOnMac) == true { unstarted[key] = nil }
    }

    /// One that was refused, before what was written there since.
    func wait(_ message: Outgoing) {
        let since = Set(outgoing.filter { $0.refused == nil && chatOf($0) == message.chat }.map(\.id))
        outgoing.insert(message, at: outgoing.firstIndex { since.contains($0.id) } ?? outgoing.endIndex)
        queue.insert(message.id, at: queue.firstIndex(where: since.contains) ?? queue.endIndex)
        goOn()
    }

    /// All of that chat has to come (again), whether it is on screen or not.
    func lookInto(_ chat: UUID) {
        guard lookedInto.insert(chat).inserted else { return }
        let isShown = watching[chat] != nil
        watch(chat)
        if isShown { ask(.watch(chat: chat, have: nil, most: most[chat])) }
    }

    func lookAway() {
        for chat in lookedInto where !holdsRefused(chat) && isLookedThrough(chat) {
            lookedInto.remove(chat)
            unwatch(chat)
        }
    }

    func chatOf(_ message: Outgoing) -> UUID? { message.chat ?? project(message.project)?.coordinator?.id }
    private func holdsRefused(_ chat: UUID) -> Bool { outgoing.contains { $0.refused != nil && $0.problem == nil && $0.chat == chat } }

    private func came(_ chat: RemoteChat) {
        keepBeginning(of: chat)
        let isFirst = heardOf.insert(chat.id).inserted
        tidy(after: chat)
        waitWithRefused(anew: isFirst ? chat.id : nil)
        if holdsRefused(chat.id) { goOn() }
    }

    /// The Mac says how long a turn runs, once: later news of the same turn has the number from then. The earliest beginning is right.
    private func keepBeginning(of chat: RemoteChat) {
        guard let seconds = chat.state.turnSeconds else { return began[chat.id] = nil }
        let at = Date().addingTimeInterval(-min(max(0, seconds), 864_000))
        if let known = began[chat.id], known.turn == chat.state.turn, known.at <= at.addingTimeInterval(0.5) { return }
        began[chat.id] = Began(turn: chat.state.turn, at: at)
    }

    /// Nil: that chat has to be looked into first. Else whether it goes; one that is needless goes away.
    private func mayGo(_ message: Outgoing) -> Bool? {
        guard let refused = message.refused, let chat = message.chat, !anyway.contains(message.id) else { return true }
        switch turn(of: refused, message.text, in: chat) {
        case .now: return true
        case .notYet:
            lookInto(chat)
            return nil
        case .saidAlready: letGo { $0.id == message.id }
        case .wentOn: note("Somebody went on in this chat meanwhile. Send it again if it\u{2019}s still needed.", for: message.id)
        }
        return false
    }

    private func send(as message: Outgoing) {
        outgoing.append(message)
        if let problem = message.tooMuch { return note(problem, for: message.id) }
        queue.append(message.id)
        goOn()
    }

    /// Those that weren't said to that Mac yet, in the order they were written.
    private var queue: [UUID] = []
    /// Their files are there.
    @ObservationIgnored private var given: Set<UUID> = []
    @ObservationIgnored private var upload: Task<Void, Never>?

    /// Says those that can go. One whose files are still on their way holds up what was written after it in the same chat.
    private func goOn() {
        var held: Set<String> = []
        for id in queue {
            guard let message = outgoing.first(where: { $0.id == id }), message.problem == nil else {
                queue.removeAll { $0 == id }
                continue
            }
            // What starts its chat didn't get there.
            if message.startsChat != true, let chat = message.chat, outgoing.contains(where: { $0.startsChat == true && $0.chat == chat && $0.problem != nil }) {
                queue.removeAll { $0 == id }
                note("It wasn\u{2019}t sent: the message before it wasn\u{2019}t either.", for: id)
                continue
            }
            let place = draftKey(message.project, message.chat)
            var waits = waitsForSignIn(message)
            if !waits, !held.contains(place) {
                switch mayGo(message) {
                case true?: break
                case false?:
                    queue.removeAll { $0 == id }
                    continue
                case nil: waits = true
                }
            }
            if (message.waits == true) != waits, let index = outgoing.firstIndex(where: { $0.id == id }) { outgoing[index].waits = waits ? true : nil }
            if waits {
                held.insert(place)
                continue
            }
            if message.files?.isEmpty == false, !given.contains(id) {
                held.insert(place)
                if upload == nil { give(message) }
            } else if message.startsChat == true, message.start?.project != nil, !isFresh {
                // Whether that Mac (still) starts threads comes with its first list.
                held.insert(place)
                if late.insert(id).inserted { giveUp(on: id) }
            } else if !held.contains(place) {
                queue.removeAll { $0 == id }
                say(message)
            }
        }
        lookAway()
    }

    /// Its agent has to be signed in first. While that Mac can't be asked, one that waits goes on waiting.
    private func waitsForSignIn(_ message: Outgoing) -> Bool {
        guard !anyway.contains(message.id) else { return false }
        guard isFresh else { return message.waits == true }
        // (`start` of a chat that isn't there yet may leave the agent to that Mac.)
        guard let agent = message.start?.agent ?? message.next?.agent ?? (message.chat ?? project(message.project)?.coordinator?.id).flatMap(agent(of:)) else { return false }
        return needsSignIn(agent) || (message.waits == true && saysDone(agent))
    }

    func waitingMayGo() { goOn() }

    /// That Mac didn't take it, because its agent turned out to be signed out: it goes once that is over.
    private func waitInstead(_ message: UUID) {
        guard let index = outgoing.firstIndex(where: { $0.id == message }), waitsForSignIn(outgoing[index]) else { return }
        outgoing[index].problem = nil
        queue.append(message)
        goOn()
    }

    /// The person doesn't wait for the sign-in.
    public func sendNow(_ message: UUID) {
        guard isOn, let now = outgoing.first(where: { $0.id == message }), now.waits == true, let last = queue.firstIndex(of: message) else { return }
        // With what was written there before it: they go in their order.
        let earlier = queue[...last].filter { id in outgoing.contains { $0.id == id && $0.project == now.project && $0.chat == now.chat } }
        anyway.formUnion(earlier)
        goOn()
    }

    /// Those that have so long to go, as a press has (`pressLifetime`).
    @ObservationIgnored private var late: Set<UUID> = []
    @ObservationIgnored private var wokeAt = Date.distantPast

    /// While the app is away it only waits.
    private func giveUp(on id: UUID) {
        let seconds = Self.pressLifetime * world.second, start = Date()
        Task { [weak self] in
            var left = seconds
            while left > 0 {
                try? await Task.sleep(for: .seconds(left))
                guard let self, queue.contains(id), !isFresh else { break }
                left = isAwake && !isUpdating ? seconds - Date().timeIntervalSince(max(start, wokeAt)) : seconds
                if left <= 0 { note(unsent, for: id) }
            }
            self?.late.remove(id)
            self?.goOn()
        }
    }

    private func say(_ message: Outgoing) {
        // (An older Aere is there again: it would start a chat outside the project.)
        if message.startsChat == true, message.start?.project != nil, mac.startsThreads != true {
            given.remove(message.id)
            return note("Aere on \(name) is too old to start threads from here.", for: message.id)
        }
        let files = message.files?.map(\.id), chat = chatOf(message), said = Said(message: message.id, text: message.text, seen: Set(chat.flatMap { chats[$0] }?.entries.map(\.id) ?? []), isAgain: message.refused != nil)
        press({ id in
            if message.startsChat == true, let chat = message.chat { return .newChat(id: id, chat: chat, folder: message.start?.folder, agent: message.start?.agent, text: message.text, setup: message.start?.setup, files: files, project: message.start?.project) }
            return .send(id: id, project: message.project, chat: message.chat, text: message.text, files: files, next: message.next, asked: message.asked, replyTo: message.replyTo)
        }) { [weak self] problem in
            guard let self else { return }
            given.remove(message.id)
            guard let problem else {
                arrived(message.id)
                if files == nil, let chat = chat ?? chatOf(message) {
                    saidHere[chat] = (saidHere[chat] ?? []).suffix(4) + [said]
                    if message.refused != nil { saidAgain[chat] = (saidAgain[chat] ?? []).suffix(7) + [message.text] }
                }
                return waitWithRefused()
            }
            note(problem, for: message.id)
            waitInstead(message.id)
        }
    }

    // MARK: Files

    /// That Mac takes files with a message from here.
    public var takesFiles: Bool { mac.takesFiles == true }
    public nonisolated var files: PhoneFiles { PhoneFiles(folder: world.files) }
    @ObservationIgnored var keyAsks: [String: CheckedContinuation<RemoteKeyAnswer?, Never>] = [:]
    @ObservationIgnored private var fileAsks: [String: CheckedContinuation<RemoteFileState?, Never>] = [:]
    /// How much of a message's files is there, from 0 to 1.
    private var progress: [UUID: Double] = [:]
    /// Nil: its files aren't on their way (any more).
    public func progress(of message: UUID) -> Double? { progress[message] ?? (queue.contains(message) && outgoing.contains { $0.id == message && $0.files?.isEmpty == false } ? 0 : nil) }

    private func give(_ message: Outgoing) {
        upload = Task { [weak self] in
            let problem = await self?.giveFiles(of: message)
            guard let self, !Task.isCancelled else { return }
            self.upload = nil
            self.progress[message.id] = nil
            if let problem { self.note(problem, for: message.id) } else { self.given.insert(message.id) }
            self.goOn()
        }
    }

    /// Nil: that Mac has them all. While the app is away it only waits.
    private func giveFiles(of message: Outgoing) async -> String? {
        let all = message.files ?? [], total = max(1, all.reduce(0) { $0 + $1.bytes })
        var before = 0, size = PhonePartSize()
        for file in all {
            guard let handle = try? FileHandle(forReadingFrom: files.url(of: file)) else { return "\(file.name) isn\u{2019}t on this iPhone any more." }
            defer { try? handle.close() }
            var have = 0, tries = 0, isThere = false, silent: Date?
            while !isThere {
                // (Taken back or removed meanwhile.)
                guard !Task.isCancelled, outgoing.contains(where: { $0.id == message.id }) else { return unsent }
                guard isOn, isFresh else {
                    if !isAwake || isUpdating { silent = nil } else if let since = silent {
                        if Date().timeIntervalSince(since) > Self.pressLifetime * world.second { return unsent }
                    } else { silent = Date() }
                    try? await Task.sleep(for: .seconds(0.2 * world.second))
                    continue
                }
                guard takesFiles else { return "Aere on \(name) is too old to take files." }
                guard (try? handle.seek(toOffset: UInt64(have))) != nil, let data = try? handle.read(upToCount: min(size.bytes, file.bytes - have)) ?? Data(),
                      data.count > 0 || file.bytes == have else { return "\(file.name) couldn\u{2019}t be read." }
                let asked = Date()
                guard let answer = await ask(for: RemoteFilePart(file: file.id, name: file.name, total: file.bytes, from: have, data: data)) else {
                    // The line dropped, or nothing came back over it.
                    if isOn { tries += 1 }
                    if tries > 4 { return unsent }
                    size.took(10)
                    continue
                }
                silent = nil
                if let problem = answer.problem { return problem }
                size.took(Date().timeIntervalSince(asked))
                tries = answer.have > have ? 0 : tries + 1
                have = min(max(0, answer.have), file.bytes)
                isThere = have == file.bytes
                if !isThere, tries > 4 { return "\(name) didn\u{2019}t take \(file.name)." }
                progress[message.id] = Double(before + have) / Double(total)
            }
            before += file.bytes
        }
        return nil
    }

    private func ask(for part: RemoteFilePart) async -> RemoteFileState? {
        let id = UUID().uuidString, seconds = 45 * world.second
        return await withCheckedContinuation { continuation in
            fileAsks[id] = continuation
            ask(.file(id: id, part))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.fileAsks.removeValue(forKey: id)?.resume(returning: nil)
            }
        }
    }

    /// This one goes: what was on its way there isn't.
    func stopUploads() {
        upload?.cancel()
        upload = nil
        for id in queue where outgoing.first(where: { $0.id == id })?.waits != true { note(unsent, for: id) }
        (queue, progress) = ([], [:])
    }

    /// Out of the list, with their files.
    func letGo(where isOne: (Outgoing) -> Bool) {
        let gone = outgoing.filter(isOne)
        guard !gone.isEmpty else { return }
        outgoing.removeAll { one in gone.contains { $0.id == one.id } }
        gone.forEach { files.remove($0.files ?? []) }
    }

    /// Those that were picked for a chat that has been deleted there. (What was written for it is only a few words.) It may only be too far
    /// down for that Mac's list, so they stay for a while.
    private func dropFilesOfGoneChats() {
        guard !draftFiles.isEmpty, let chats = mac.chats else { return }
        let there = Set((mac.projects.flatMap { [$0.id] + $0.chats.map(\.id) } + chats.map(\.id) + outgoing.compactMap(\.chat)).map(\.uuidString)).union(unstarted.keys)
        for (key, gone) in draftFiles where !there.contains(key) && gone.allSatisfy(files.isOld) {
            draftFiles[key] = nil
            files.remove(gone)
        }
    }

    /// What is kept for messages here.
    var keptFiles: [PhoneFile] { draftFiles.values.flatMap { $0 } + outgoing.flatMap { $0.files ?? [] } }

    public func draftFiles(project: UUID, chat: UUID?) -> [PhoneFile] { draftFiles[draftKey(project, chat)] ?? [] }
    /// Those that are left out stay on the phone until they are removed (`PhoneFiles.remove`).
    public func setDraftFiles(_ files: [PhoneFile], project: UUID, chat: UUID?) {
        let key = draftKey(project, chat), new = files.isEmpty ? nil : files
        if draftFiles[key] != new { draftFiles[key] = new }
    }

    /// What was written for a chat outside projects that isn't there goes before what is in the box of the one it went on from.
    public func moveDraft(from chat: UUID, to before: UUID) {
        let project = RemoteWire.noProject
        setDraft([draft(project: project, chat: chat), draft(project: project, chat: before)].filter { !$0.isEmpty }.joined(separator: "\n\n"), project: project, chat: before)
        setDraftFiles(draftFiles(project: project, chat: chat) + draftFiles(project: project, chat: before), project: project, chat: before)
        setDraft("", project: project, chat: chat)
        setDraftFiles([], project: project, chat: chat)
        unstarted[chat.uuidString] = nil
    }

    // MARK: Messages on their way

    /// It stays until the chat shows it, so that it doesn't go and come back.
    private func arrived(_ message: UUID) {
        guard let index = outgoing.firstIndex(where: { $0.id == message }) else { return }
        outgoing[index].isThere = true
        let seconds = 2 * world.second
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, let index = outgoing.firstIndex(where: { $0.id == message }) else { return }
            outgoing[index].isSettled = true
            // (Its pictures stand on the page until the chat has them.)
            if !isInLine(outgoing[index]) { discard(message) }
        }
    }

    /// Its Mac has it, and the agent will get it after its turn.
    public func isInLine(_ message: Outgoing) -> Bool {
        message.isThere && message.files?.isEmpty == false && chats.values.contains { belongs(message, to: $0.id) && $0.state.waiting.contains(RemoteWire.inLine(message.text)) }
    }

    /// A message that waits in line there.
    public struct Waiting: Identifiable, Equatable, Sendable {
        /// Its place in line (from the end) if there is no better one.
        public let id: Int
        public let text: String
        /// Nil: it only waits.
        public let held: RemoteHeld?
    }
    /// Taken away or back here, until that Mac says so too.
    private var takenFromLine: [UUID: Set<Int>] = [:]
    /// Chats with a message in the box that their Mac hasn't given up yet. Sent now, it could go twice.
    private var takingBack: [UUID: Int] = [:]
    public func isTakingBack(in chat: UUID) -> Bool { takingBack[chat, default: 0] > 0 }

    /// What waits in line there and isn't on the page as a message from here.
    public func waiting(in chat: RemoteChat) -> [Waiting] {
        let own = Set(ownPlaces(in: chat).values), taken = takenFromLine[chat.id] ?? []
        return chat.state.waiting.indices.filter { !own.contains($0) }.map { waiting(at: $0, in: chat) }.filter { $0.held.map { !taken.contains($0.id) } ?? true }
    }

    /// The same for one that is on the page as a message from here.
    public func waiting(as message: Outgoing) -> Waiting? {
        guard let chat = message.chat.flatMap({ chats[$0] }) ?? project(message.project)?.coordinator.flatMap({ chats[$0.id] }) else { return nil }
        return ownPlaces(in: chat)[message.id].map { waiting(at: $0, in: chat) }
    }

    private func waiting(at place: Int, in chat: RemoteChat) -> Waiting {
        let all = chat.state.waiting, held = chat.state.held.flatMap { $0.indices.contains(place) ? $0[place] : nil }
        return Waiting(id: held?.id ?? place - all.count, text: all[place], held: held)
    }

    private func ownPlaces(in chat: RemoteChat) -> [UUID: Int] {
        var free = Array(chat.state.waiting.indices), places: [UUID: Int] = [:]
        let own = outgoing.filter { belongs($0, to: chat.id) && isInLine($0) }
        func held(_ place: Int) -> RemoteHeld? { chat.state.held.flatMap { $0.indices.contains(place) ? $0[place] : nil } }
        for message in own {
            if let at = free.firstIndex(where: { held($0)?.files == message.files?.map(\.id) }) { places[message.id] = free.remove(at: at) }
        }
        // The agent has it already, or an older Aere's: by what it says. Nothing can be done with it then.
        for message in own where places[message.id] == nil {
            if let at = free.firstIndex(where: { held($0) == nil && chat.state.waiting[$0] == RemoteWire.inLine(message.text) }) { places[message.id] = free.remove(at: at) }
        }
        return places
    }

    /// It can be changed here: all that goes with it is here too.
    public func mayTakeBack(_ waiting: Waiting, as message: UUID? = nil) -> Bool { waiting.held != nil && (waiting.held?.hasMore != true || message != nil) }

    /// `message`: it is on the page as this one. Taken back it is in the box at once, so that it is never nowhere. `answer`: why that Mac
    /// didn't do it.
    public func change(_ waiting: Waiting, in chat: RemoteChat, _ edit: RemoteQueueEdit, as message: UUID? = nil, answer: @escaping (String?) -> Void) {
        guard let held = waiting.held else { return }
        let old = message.flatMap { id in outgoing.first { $0.id == id } }, words = draft(project: chat.project, chat: chat.id), with = draftFiles(project: chat.project, chat: chat.id)
        var put: (words: String, files: [PhoneFile])?
        if edit != .sendNow { takenFromLine[chat.id, default: []].insert(held.id) }
        if edit == .takeBack {
            let mine = old?.files ?? [], text = old?.text ?? waiting.text, said = mine.isEmpty || text != RemoteWire.filesOnly(mine.count) ? [text] : []
            let new = ((said + [words]).filter { !$0.isEmpty }.joined(separator: "\n\n"), mine + with)
            put = new
            takingBack[chat.id, default: 0] += 1
            setDraft(new.0, project: chat.project, chat: chat.id)
            setDraftFiles(new.1, project: chat.project, chat: chat.id)
            outgoing.removeAll { $0.id == message }
        }
        press({ .queue(id: $0, chat: chat.id, item: held.id, text: waiting.text, edit) }) { [weak self] problem in
            guard let self else { return }
            if edit == .takeBack { takingBack[chat.id, default: 1] -= 1 }
            if problem == nil { if edit == .remove, let message { letGo { $0.id == message } } } else {
                takenFromLine[chat.id]?.remove(held.id)
                // The agent has it: it doesn't stay in the box as well, unless something was made of it. (Nor if nobody knows whether the
                // press arrived: then it may be nowhere else.)
                if let put, problem != unsure, draft(project: chat.project, chat: chat.id) == put.words, draftFiles(project: chat.project, chat: chat.id) == put.files {
                    setDraft(words, project: chat.project, chat: chat.id)
                    setDraftFiles(with, project: chat.project, chat: chat.id)
                    if let old, !outgoing.contains(where: { $0.id == old.id }) {
                        outgoing.append(old)
                        chats[chat.id].map(tidy)
                    }
                }
            }
            answer(problem)
        }
    }

    /// `chat` came or changed: what it shows now isn't on its way any more, and an answer to an earlier question is over.
    private func tidy(after chat: RemoteChat) {
        if let taken = takenFromLine[chat.id] {
            let left = taken.intersection((chat.state.held ?? []).compactMap { $0?.id })
            takenFromLine[chat.id] = left.isEmpty ? nil : left
        }
        if let kept = answers[chat.id] {
            if let ask = chat.state.ask { answers[chat.id]?[Self.place(of: ask).form]?.asked = Date() }
            for (form, one) in kept where Date().timeIntervalSince(one.asked) > 5 * 60 { answers[chat.id]?[form] = nil }
        }
        guard outgoing.contains(where: \.isThere) else { return }
        let all = chat.entries.suffix(6).filter { $0.kind == "user" }, said = saidHere[chat.id] ?? []
        letGo { message in
            guard message.isThere, message.project == chat.project, belongs(message, to: chat.id) else { return false }
            // (Not the same words from before.)
            let before = said.first { $0.message == message.id }?.seen ?? [], last = all.filter { !before.contains($0.id) }
            let files = message.files ?? []
            func name(of file: PhoneFile) -> RemoteMediaName? {
                last.lazy.flatMap { $0.media ?? [] }.first { $0.target.lowercased() == (RemoteMediaName.sentScheme + file.id.uuidString).lowercased() }
            }
            let isShown = files.isEmpty ? chat.state.waiting.contains(RemoteWire.inLine(message.text)) || last.contains { $0.text == message.text }
                : files.contains { name(of: $0) != nil } || last.contains { $0.text == message.text && $0.media?.isEmpty != false && $0.files?.count == files.count }
                    || (message.isSettled && !chat.state.waiting.contains(RemoteWire.inLine(message.text)))
            guard isShown else { return false }
            // (What it had is on the page at once, not only when that Mac has given it back.)
            for file in files {
                guard let name = name(of: file) else { continue }
                media.item(PhoneMediaName(name), in: chat.id).has(try? Data(contentsOf: self.files.smallURL(of: file)), size: file.size)
            }
            return true
        }
    }

    public func sendAgain(_ message: UUID) {
        guard let old = outgoing.first(where: { $0.id == message }), old.problem != nil else { return }
        outgoing.removeAll { $0.id == message }
        send(Outgoing(id: UUID(), project: old.project, chat: old.chat, text: old.text, files: old.files, startsChat: old.startsChat, start: old.start, next: old.next, asked: old.asked, replyTo: old.replyTo, isChanged: old.isChanged))
    }

    /// Back in the box, to be changed: for one that is too long, or that was meant for something else. Also one whose files are still on
    /// their way.
    public func edit(_ message: UUID) {
        guard var old = outgoing.first(where: { $0.id == message }), old.problem != nil || old.waits == true || progress(of: message) != nil else { return }
        // That Mac would refuse it for ever: it starts by itself.
        if let before = old.start?.setup?.goesOnFrom, !isThere(before) { old.start?.setup?.goesOnFrom = nil }
        let mine = old.files ?? [], said = mine.isEmpty || old.text != RemoteWire.filesOnly(mine.count) ? [old.text] : []
        setDraft((said + [draft(project: old.project, chat: old.chat)].filter { !$0.isEmpty }).joined(separator: "\n\n"), project: old.project, chat: old.chat)
        setDraftFiles(mine + draftFiles(project: old.project, chat: old.chat), project: old.project, chat: old.chat)
        outgoing.removeAll { $0.id == message }
        lookAway()
        if !passOn(old), let chat = old.chat, old.startsChat == true { unstarted[chat.uuidString] = old.start ?? Start() }
    }

    public func discard(_ message: UUID) {
        guard let old = outgoing.first(where: { $0.id == message }) else { return }
        letGo { $0.id == message }
        lookAway()
        if old.problem != nil || old.waits == true { passOn(old) }
    }

    /// The first message of a chat that isn't there yet is gone from the list: one written after it starts the chat then.
    @discardableResult
    private func passOn(_ old: Outgoing) -> Bool {
        guard old.startsChat == true, old.chat.map(isOnMac) != true,
              let next = outgoing.firstIndex(where: { $0.chat == old.chat && ($0.problem != nil || queue.contains($0.id)) }) else { return false }
        (outgoing[next].startsChat, outgoing[next].start, outgoing[next].isChanged) = (true, old.start, true)
        return true
    }

    /// Those that didn't arrive.
    public var undelivered: [Outgoing] { outgoing.filter { $0.problem != nil } }

    private func note(_ problem: String, for message: UUID) {
        if let index = outgoing.firstIndex(where: { $0.id == message }) { outgoing[index].problem = problem }
    }

    public func outgoing(project: UUID, chat: UUID?) -> [Outgoing] {
        outgoing.filter { message in message.project == project && (chat.map { belongs(message, to: $0) } ?? (message.chat == nil)) }
    }

    /// One to a project that had no coordinator yet went to the one it has now.
    private func belongs(_ message: Outgoing, to chat: UUID) -> Bool {
        message.chat == chat || (message.chat == nil && self.project(message.project)?.coordinator?.id == chat)
    }

    // MARK: Writing

    /// A project's coordinator has the project's: it is there before its chat is.
    private func draftKey(_ project: UUID, _ chat: UUID?) -> String {
        (chat.flatMap { $0 == self.project(project)?.coordinator?.id ? nil : $0 } ?? project).uuidString
    }
    public func draft(project: UUID, chat: UUID?) -> String { drafts[draftKey(project, chat)] ?? "" }
    public func setDraft(_ text: String, project: UUID, chat: UUID?) {
        let key = draftKey(project, chat), text = text.isEmpty ? nil : text
        if drafts[key] != text { drafts[key] = text }
    }

    public func answer(to ask: RemoteAsk, in chat: UUID) -> Answer? {
        let place = Self.place(of: ask)
        return answers[chat]?[place.form]?.each[place.index]
    }
    /// Nil once it was given: from then on the Mac says what the answer is. What must not be shown again isn't kept, as on the Mac.
    public func setAnswer(_ answer: Answer?, to ask: RemoteAsk, in chat: UUID) {
        let place = Self.place(of: ask)
        answers[chat, default: [:]][place.form, default: Answers()].each[place.index] = ask.question?.hidesAnswer == true ? nil : answer
    }

    /// A question of a form gets a new id each time it is asked.
    private static func place(of ask: RemoteAsk) -> (form: String, index: Int) { (ask.form ?? ask.id, ask.form == nil ? 0 : ask.question?.position?.index ?? 0) }
}

private extension RemoteRequest {
    var isMessage: Bool {
        switch self {
        case .send, .newChat: true
        default: false
        }
    }
}
