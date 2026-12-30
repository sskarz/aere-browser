//
//  PhoneScreen.swift
//  AerePhoneKit
//
//  (Screen and terminal, 2026-12-29) One Mac's screen as a page of the phone shows it: what is in the way of it (`PhoneGate`), and what comes
//  (`RemoteScreenSight`). Drawing it is the app's.
//
//  To use it needs a yes of its own at that Mac, asked for only when the person wants it: to look is enough for the page.
//

import AereAgentKit
import Foundation
import Observation

@MainActor @Observable
public final class PhoneScreen {
    public let gate: PhoneGate
    public var link: PhoneLink { gate.link }
    public private(set) var state = RemoteScreenSight.State.off
    public private(set) var displays: [RemoteDisplay] = []
    /// The display it sees.
    public private(set) var shown: Int?
    /// Whether what is done here arrives there.
    public private(set) var control = RemoteControlState.off
    /// The person wants to use it, where they may, and not only to see it.
    public private(set) var wantsControl = true
    /// The picture has the whole upper half of an iPhone Duo that stands half open: no clock and no row of buttons over it.
    public var hasHalf = false
    /// What fingers and keys do there.
    @ObservationIgnored public private(set) lazy var fingers = PhoneFingers { [weak self] in if let self, wantsControl { sight.does($0) } }
    /// Something was copied there (nil: nothing was selected).
    @ObservationIgnored public var onCopied: ((String?) -> Void)? {
        get { sight.onCopied }
        set { sight.onCopied = newValue }
    }
    private var isAsking = false
    @ObservationIgnored private var before: RemoteGrantState?
    @ObservationIgnored public var onPicture: ((RemotePicture) -> Void)? {
        get { sight.onPicture }
        set { sight.onPicture = newValue }
    }
    @ObservationIgnored private var room = RemoteScreenSize(0, 0)
    @ObservationIgnored private let sight: RemoteScreenSight

    public init(_ link: PhoneLink) {
        let gate = PhoneGate(link, .look)
        self.gate = gate
        sight = RemoteScreenSight(second: link.second) { gate.obstacle == nil ? gate.link.bytes.open(.screen, $0) : nil }
        sight.onChange = { [weak self] in
            guard let self else { return }
            if state != sight.state { state = sight.state }
            if displays != sight.displays { displays = sight.displays }
            if shown != sight.shown { shown = sight.shown }
            if control != sight.control {
                control = sight.control
                fingers.startOver()
            }
        }
    }

    // MARK: Using it

    public var isInUse: Bool { control == .on && wantsControl && state == .live && gate.obstacle == nil }
    /// The question is on that Mac's screen, or on its way there.
    public var isAsked: Bool { link.grants?.grants.has(.control) == false && (isAsking || link.grants?.asking == .control) }
    public var saidNo: Bool { !isAsked && link.grants?.saidNo == .control }

    /// Only looks from now on, or uses it again; where that Mac hasn't allowed it yet, it is asked.
    public func toggleControl() {
        switch control {
        case .on:
            if wantsControl {
                fingers.letGoOfAll()
                fingers.isWriting = false
            }
            wantsControl.toggle()
        case .notAllowedThere:
            gate.problem = "macOS doesn\u{2019}t let Aere press for you there yet. Allow it on \(link.name), in Aere\u{2019}s Settings, Your Machines."
        case .off:
            wantsControl = true
            guard !isAsked, link.grants?.grants.has(.control) == false else { return }
            isAsking = true
            before = link.grants
            Task {
                let problem = await link.press { .askGrant(id: $0, .control) }
                if problem != nil || link.grants != before { isAsking = false }
                if let problem { gate.problem = problem }
            }
        }
    }

    /// What the page says in the picture's place.
    public var says: (text: String, title: String?, isWorking: Bool) {
        _ = state
        return sight.says(link.name)
    }
    /// What was seen may stay, dimmed: the line comes back.
    public var comesBack: Bool { gate.obstacle == .connecting || (gate.obstacle == nil && (state == .coming || state == .off)) }

    /// Something changed. (`changes` says when.)
    public func refresh() {
        if isAsking, link.grants != before { isAsking = false }
        if gate.follow() { sight.look(room: room) } else { sight.leave() }
    }
    public var changes: Changes { Changes(obstacle: gate.obstacle, grants: link.grants) }
    public struct Changes: Equatable { let obstacle: PhoneGate.Obstacle?, grants: RemoteGrantState? }

    /// The most pixels the page has a use for.
    public func fit(_ room: RemoteScreenSize) {
        self.room = room
        if state == .off { refresh() } else { sight.fit(room) }
    }

    public func unlock() {
        gate.unlock()
        refresh()
    }

    /// The page is away, or the phone is.
    public func lock() {
        fingers.letGoOfAll()
        fingers.isWriting = false
        gate.lock()
        sight.leave()
    }

    public func show(_ display: Int) {
        fingers.letGoOfAll()
        sight.show(display)
    }

    /// In points: what a finger's way across the picture is there.
    public var display: RemoteScreenSize { displays.first { $0.id == shown }?.size ?? .init(1_440, 900) }

    public func tryAgain() { sight.tryAgain() }
    /// What came couldn't be drawn.
    public func again() { sight.again() }
}
