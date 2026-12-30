//
//  RemoteScreenSight.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) Another Mac's screen as a page of this device follows it: opens the stream, opens it again when it broke,
//  and knows what to say while there is no picture. The same for both apps; who may see it at all is the page's to find out before.
//

import Foundation

@MainActor
public final class RemoteScreenSight {
    public enum State: Equatable, Sendable {
        /// Nobody looks.
        case off
        /// No picture yet, or not again.
        case coming
        case live
        case away(RemoteScreenAway)
        /// Somebody at that Mac pressed Stop, a moment ago or just now.
        case stopped
        /// As many as may are looking already.
        case full
    }

    public private(set) var state = State.off { didSet { if state != oldValue { onChange?() } } }
    public private(set) var displays: [RemoteDisplay] = []
    /// The one it sees.
    public private(set) var shown: Int?
    /// Whether this device's pointer and keys arrive there.
    public private(set) var control = RemoteControlState.off { didSet { if control != oldValue { onChange?() } } }
    /// `state`, `displays`, `shown` or `control` is another.
    public var onChange: (() -> Void)?
    public var onPicture: ((RemotePicture) -> Void)?
    /// What the person copied there. Nil: nothing was selected.
    public var onCopied: ((String?) -> Void)?

    private let reader = RemoteScreenReader()
    /// Nil: something is in the way, and `look` is called again when it isn't.
    private let open: (RemoteScreenOpening) -> RemoteBytesEnd?
    private var room = RemoteScreenSize(0, 0)
    private var wanted: Int?
    /// It tries again when this is through.
    private var waiting: Task<Void, Never>?
    /// Until the person wants it again, whatever the line does meanwhile.
    private var wasStopped = false
    /// The person tried again, and that Mac still says no: it does for a moment after Stop.
    private var hasTriedAgain = false, isTooSoon = false
    /// How often it broke since the last picture.
    private var breaks = 0
    private let second: TimeInterval

    /// `second`: how long it waits before it tries again.
    public init(second: TimeInterval = 1, open: @escaping (RemoteScreenOpening) -> RemoteBytesEnd?) {
        self.second = second
        self.open = open
        reader.onPicture = { [weak self] picture in
            guard let self else { return }
            onPicture?(picture)
            state = .live
            breaks = 0
        }
        reader.onDisplays = { [weak self] list, now in
            guard let self, list != displays || now != shown else { return }
            // What shows is another display's until its own first picture is here.
            let isOther = shown != nil && now != shown
            displays = list
            shown = now
            if isOther, state == .live { state = .coming }
            onChange?()
        }
        reader.onAway = { [weak self] why in self?.state = why.map { .away($0) } ?? .coming }
        reader.onControl = { [weak self] in self?.control = $0 }
        reader.onCopied = { [weak self] in self?.onCopied?($0) }
        reader.onLost = { [weak self] problem, isStopped in self?.lost(problem, isStopped) }
    }

    /// The page is there and nothing is in the way: it opens what isn't open.
    public func look(room: RemoteScreenSize) {
        fit(room)
        guard !wasStopped else { return state = .stopped }
        guard state != .full, waiting == nil else { return }
        begin()
    }

    /// The person came for it: that it was stopped on an earlier visit is over.
    public func isWanted() { wasStopped = false }

    /// The person wants it again.
    public func tryAgain() {
        (wasStopped, hasTriedAgain) = (false, true)
        rest()
        state = .coming
        begin()
    }

    private func begin() {
        guard !reader.isOn, room.width > 0, room.height > 0 else { return }
        state = .coming
        if let end = open(RemoteScreenOpening(room: room, display: wanted)) { reader.take(up: end) }
    }

    /// The most pixels there is a use for.
    public func fit(_ room: RemoteScreenSize) {
        guard room != self.room else { return }
        self.room = room
        reader.fit(room)
    }

    public func show(_ display: Int) {
        guard display != shown else { return }
        wanted = display
        reader.show(display)
    }

    /// The person does something on it. Only on what they can see.
    public func does(_ hand: RemoteHand) { if state == .live, control == .on { reader.does(hand) } }

    /// What came couldn't be drawn.
    public func again() { reader.again() }

    /// The page is away.
    public func leave() {
        reader.leave()
        rest()
        control = .off
        state = .off
    }

    private func rest() {
        waiting?.cancel()
        waiting = nil
        breaks = 0
    }

    private func lost(_ problem: RemoteBytesProblem?, _ isStopped: Bool) {
        guard state != .off else { return }
        control = .off
        // (That Mac holds to it for a while.)
        if isStopped || problem == .stopped {
            wasStopped = true
            isTooSoon = !isStopped && hasTriedAgain
            hasTriedAgain = false
            return state = .stopped
        }
        if problem == .tooMany { return state = .full }
        state = .coming
        guard waiting == nil else { return }
        breaks += 1
        let wait = second * Double(1 << min(breaks - 1, 5))
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            waiting = nil
            if state == .coming { begin() }
        }
    }

    /// What the page says in the picture's place. `title`: what its button does.
    public func says(_ name: String) -> (text: String, title: String?, isWorking: Bool) {
        switch state {
        case .off, .live: ("", nil, false)
        case .coming, .away(.broken): ("", nil, true)
        case .away(.locked): ("\(name) is locked.", nil, false)
        case .away(.notAllowedThere): ("macOS doesn\u{2019}t show Aere this screen yet. Allow it on \(name), in Aere\u{2019}s Settings, Your Machines.", nil, false)
        case .away(.noDisplay): ("No display is on at \(name).", nil, false)
        case .stopped: (isTooSoon ? "It was just stopped on \(name). Wait a moment." : "It was stopped on \(name).", "Try Again", false)
        case .full: ("Two other devices see this screen now.", "Try Again", false)
        }
    }
}
