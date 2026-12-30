//
//  MacScreen.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) This Mac's screen for the person's other devices: who looks at it now, and what each one sees.
//
//  Who may is `RemoteHostGrants`' to say, at every message. While somebody looks, a red line runs round that display and a pill names the
//  device, with Stop (`ScreenShareMarks`): nobody is watched without seeing it. A device that was stopped can't come back at once.
//  Behind the log-in window there is nothing to see. No picture is kept, and none is written anywhere.
//

import AereAgentKit
import AppKit
import CoreGraphics
import IOKit.pwr_mgt

@MainActor
final class MacScreen {
    static let shared = MacScreen()
    /// Each one keeps the encoder busy.
    static let most = 2
    static let quietAfterStop: TimeInterval = 20

    private(set) var shares: [ScreenShare] = []
    private var stoppedAt: [String: Date] = [:]
    /// When each one opened it lately: each time takes a camera and two windows.
    private var openedAt: [String: [Date]] = [:]
    static let mostOpenings = 5, openingsWithin: TimeInterval = 10
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isLocked = false
    private var awake: IOPMAssertionID?, activity: IOPMAssertionID = 0

    private init() {}

    /// (Tests) What macOS lets Aere do, instead of asking it.
    static var systemForTests: (shows: Bool, presses: Bool)?

    /// macOS asks the person at this Mac, once: right after they allowed a device, not when it comes.
    static func askSystem() { if !AereLaunchOptions.current.isXCTestHost, !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() } }

    func open(_ opening: RemoteScreenOpening, on end: RemoteBytesEnd, for device: String, name: String) -> RemoteBytesProblem? {
        if let at = stoppedAt[device] {
            guard Date().timeIntervalSince(at) > Self.quietAfterStop else { return .stopped }
            stoppedAt[device] = nil
        }
        let lately = openedAt[device, default: []].filter { Date().timeIntervalSince($0) < Self.openingsWithin }
        guard lately.count < Self.mostOpenings else { return .refused }
        openedAt[device] = lately + [Date()]
        guard shares.count(where: { $0.device != device }) < Self.most else { return .tooMany }
        // It looks once. What it had before is a line that broke; the marks stay.
        for old in shares where old.device == device {
            old.onOver = nil
            old.leave()
        }
        shares.removeAll { $0.device == device }
        let share = ScreenShare(end, device: device, name: name, opening)
        share.onStopHere = { [weak self] in self?.stop(device) }
        share.onChange = { [weak self] in self?.follow() }
        share.onOver = { [weak self, weak share] in
            guard let self, let share else { return }
            shares.removeAll { $0 === share }
            follow()
        }
        shares.append(share)
        watch()
        // (A display that sleeps shows nothing.)
        IOPMAssertionDeclareUserActivity("Aere: \(name)" as CFString, kIOPMUserActiveRemote, &activity)
        follow()
        return nil
    }

    /// A device may use this screen now, not only see it.
    var isUsed: Bool { shares.contains(where: \.isUsed) }

    /// A device may more or less than before.
    func grantsChanged() { if !shares.isEmpty { follow() } }

    /// The person at this Mac pressed Stop.
    func stop(_ device: String) {
        stoppedAt[device] = Date()
        shares.filter { $0.device == device }.forEach { $0.stop() }
    }

    /// Something changed: who looks, which displays there are, whether it is locked.
    private func follow() {
        let away: RemoteScreenAway? = isLocked ? .locked : !ScreenCamera.isAllowed ? .notAllowedThere : NSScreen.screens.isEmpty ? .noDisplay : nil
        ScreenShareMarks.shared.show(away == nil ? shares : []) { [weak self] in self?.stop($0) }
        shares.forEach { $0.follow(away) }
        ScreenHands.watchPerson(isUsed)
        // (With nothing to see, the display may sleep.)
        if shares.isEmpty || away != nil, let on = awake {
            IOPMAssertionRelease(on)
            awake = nil
        }
        if shares.isEmpty {
            observers.forEach { $0.0.removeObserver($0.1) }
            observers = []
            looking?.invalidate()
            looking = nil
        } else if away == nil, awake == nil {
            var made: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Aere shows this screen on another device" as CFString, &made) == kIOReturnSuccess {
                awake = made
            }
        }
    }

    // MARK: What happens to the screen

    /// macOS says nothing when the person gives the permission, and a camera that didn't start is tried again.
    private var looking: Timer?

    private func watch() {
        guard observers.isEmpty else { return }
        isLocked = Self.isLockedNow
        func on(_ center: NotificationCenter, _ name: Notification.Name) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLocked = Self.isLockedNow || name.rawValue == "com.apple.screenIsLocked" || name == NSWorkspace.sessionDidResignActiveNotification
                    self?.follow()
                }
            }))
        }
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] { on(DistributedNotificationCenter.default(), .init(name)) }
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification] { on(NSWorkspace.shared.notificationCenter, name) }
        on(.default, NSApplication.didChangeScreenParametersNotification)
        let looking = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLocked = Self.isLockedNow
                self?.follow()
            }
        }
        // (Also while a menu is open.)
        RunLoop.main.add(looking, forMode: .common)
        self.looking = looking
    }

    /// The log-in window is in front, or another person's session.
    private static var isLockedNow: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true || session["kCGSSessionOnConsoleKey"] as? Bool == false
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}

/// One device that looks.
@MainActor
final class ScreenShare {
    let device: String, name: String
    private(set) var display: CGDirectDisplayID?
    var onOver: (() -> Void)?
    /// It sees another display now.
    var onChange: (() -> Void)?
    /// The person at this Mac ended it with macOS's own Stop.
    var onStopHere: (() -> Void)?

    private let end: RemoteBytesEnd
    private var room: RemoteScreenSize
    private var wanted: Int?
    private var camera: ScreenCamera?
    private let hands = ScreenHands()
    private var control: RemoteControlState?
    /// What it asked for last, and not yet done: however fast it asks, a few times in a second.
    private var newRoom: RemoteScreenSize?, newDisplay: Int?, isResting = false
    private var size = RemoteScreenSize(0, 0)
    private var pace = RemoteScreenPace(pixels: 0)
    /// The camera makes one.
    private var isMaking = false
    private var said: (displays: [RemoteDisplay], shown: Int?)?
    private var away: RemoteScreenAway?
    private var isOver = false
    /// Which camera it is: what one before it still says doesn't count.
    private var turn = 0

    init(_ end: RemoteBytesEnd, device: String, name: String, _ opening: RemoteScreenOpening) {
        self.end = end
        self.device = device
        self.name = name
        room = opening.room.bounded
        wanted = opening.display
        end.onTook = { [weak self] in self?.took() }
        hands.onCopied = { [weak self] text in
            guard let self, !isOver, mayControl == .on else { return }
            let parts = text.flatMap(RemoteClip.parts) ?? [""]
            for (index, part) in parts.enumerated() { self.end.say(RemoteScreenWord.copied(part, isLast: index == parts.count - 1)) }
        }
        end.onRoom = { [weak self] in self?.next() }
        end.onEnd = { [weak self] _ in self?.over() }
        end.onFinish = { [weak self] in self?.leave() }
        end.onWord = { [weak self] text in
            guard let self, !isOver, let word = RemoteWire.read(RemoteScreenWord.self, from: Data(text.utf8)) else { return }
            switch word {
            case .room(let room):
                newRoom = room.bounded
                heed()
            case .show(let display):
                newDisplay = display
                heed()
            case .again: camera?.again()
            case .hands(let does): use(does)
            case .displays, .away, .control, .copied, .stopped: break
            }
        }
    }

    // MARK: Its pointer and keys

    /// Looked up again at every word, as everything a device may.
    private var mayControl: RemoteControlState {
        guard RemoteHostGrants.shared.grants(of: device).screen == .control else { return .off }
        return ScreenHands.isAllowed || ScreenHands.onAct != nil ? .on : .notAllowedThere
    }

    var isUsed: Bool { control == .on && !isOver }
    /// A picture of this display went out.
    private var hasSent = false

    /// (Only while it sees what it does, and the person here sees that it does.)
    private func use(_ does: [RemoteHand]) {
        followControl()
        guard control == .on, camera != nil, hasSent, away == nil, let display, ScreenShareMarks.shared.shows(self) else { return hands.letGo() }
        hands.heed(does, on: display)
    }

    private func followControl() {
        let now = mayControl
        guard now != control else { return }
        if now != .on { hands.letGo() }
        control = now
        end.say(RemoteScreenWord.control(now))
        ScreenHands.watchPerson(MacScreen.shared.isUsed)
    }

    private func heed() {
        guard !isOver, !isResting, newRoom != nil || newDisplay != nil else { return }
        isResting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in MainActor.assumeIsolated {
            self?.isResting = false
            self?.heed()
        } }
        let isOther = newDisplay != nil && newDisplay != wanted
        if let newRoom { room = newRoom }
        if let newDisplay { wanted = newDisplay }
        (newRoom, newDisplay) = (nil, nil)
        if isOther { onChange?() } else { refit() }
    }

    /// The display it sees: the one it asked for, while there is one like that.
    var screen: NSScreen? {
        let screens = NSScreen.screens
        return screens.first { $0.displayID.map { Int($0) } == wanted } ?? screens.first
    }

    /// Nil: there is something to see.
    func follow(_ away: RemoteScreenAway?) {
        guard !isOver else { return }
        followControl()
        let screens = NSScreen.screens.compactMap { screen in screen.displayID.map { (screen, $0) } }
        let displays = screens.map { RemoteDisplay(id: Int($1), name: $0.localizedName, size: .init(Int($0.frame.width), Int($0.frame.height))) }
        let shown = screen.flatMap { screen in screens.first { $0.0 === screen } }
        if said == nil || said?.displays != displays || said?.shown != shown.map({ Int($0.1) }) { end.say(RemoteScreenWord.displays(displays, shown: shown.map { Int($0.1) })) }
        said = (displays, shown.map { Int($0.1) })
        guard away == nil || away == .broken, let shown else {
            say(away ?? .noDisplay)
            return dropCamera()
        }
        // Nobody is watched without seeing it.
        guard ScreenShareMarks.shared.shows(self) else {
            say(.broken)
            return dropCamera()
        }
        if display != shown.1 { dropCamera() }
        display = shown.1
        guard camera == nil else { return refit() }
        size = fitted(shown.0)
        start(shown.1)
    }

    private func say(_ away: RemoteScreenAway?) {
        guard away != self.away else { return }
        self.away = away
        end.say(RemoteScreenWord.away(away))
    }

    private func fitted(_ screen: NSScreen) -> RemoteScreenSize {
        let pixels = screen.convertRectToBacking(screen.frame).size
        // What the hardware takes.
        return RemoteScreenSize(Int(pixels.width), Int(pixels.height)).fitted(in: .init(min(room.width, 3_840), min(room.height, 2_304)))
    }

    private func refit() {
        guard let camera, let display, let screen = NSScreen.screens.first(where: { $0.displayID == display }) else { return }
        let new = fitted(screen)
        if new != size {
            size = new
            pace.fit(pixels: new.width * new.height)
            camera.carry(pace.rate)
        }
        camera.fit(new, of: display, leavingOut: ScreenShareMarks.shared.windows)
    }

    private func start(_ display: CGDirectDisplayID) {
        pace = RemoteScreenPace(pixels: size.width * size.height)
        isMaking = false
        turn += 1
        let turn = turn
        let camera = ScreenCamera(rate: pace.rate, onPicture: { [weak self] picture in
            guard let self, turn == self.turn, self.camera != nil else { return }
            isMaking = false
            if let data = picture?.data { if data.count <= RemotePicture.maxBytes { send(data) } else { self.camera?.again() } }
            next()
        }, onEnd: { [weak self] isStopped in
            guard let self, turn == self.turn else { return }
            if isStopped { onStopHere?() } else { failed() }
        })
        self.camera = camera
        Task { [weak self, size, windows = ScreenShareMarks.shared.windows] in
            let isOn = await camera.start(display, size: size, leavingOut: windows)
            guard let self, turn == self.turn, self.camera != nil else { return camera.end() }
            guard isOn else { return failed() }
            say(nil)
            next()
        }
    }

    /// `MacScreen` has it try again.
    private func failed() {
        dropCamera()
        say(.broken)
    }

    // MARK: Pictures on their way

    private func send(_ data: Data) {
        hasSent = true
        pace.send(data.count, at: ProcessInfo.processInfo.systemUptime)
        end.send(data)
    }

    private func next() {
        guard let camera, !isMaking, pace.mayGo, end.hasRoom else { return }
        isMaking = true
        camera.next()
    }

    private func took() {
        if pace.took(underWay: end.waiting + end.underWay, at: ProcessInfo.processInfo.systemUptime) { camera?.carry(pace.rate) }
        next()
    }

    // MARK: The end

    /// By the person here.
    func stop() {
        guard !isOver else { return }
        // Nor the rest of a picture that is on its way.
        end.dropWaiting()
        end.say(RemoteScreenWord.stopped)
        dropCamera()
        // It ends the stream itself when it hears that, unless it doesn't want to.
        let end = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { end.end(.stopped) } }
        over()
    }

    func leave() {
        end.end()
        over()
    }

    private func over() {
        guard !isOver else { return }
        isOver = true
        dropCamera()
        onOver?()
    }

    private func dropCamera() {
        hands.letGo()
        camera?.end()
        camera = nil
        isMaking = false
        hasSent = false
    }
}
