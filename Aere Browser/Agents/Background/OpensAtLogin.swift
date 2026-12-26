//
//  OpensAtLogin.swift
//  Aere Browser
//
//  (Update from the phone, 2026-12-26) While "Stay reachable" is on and a device may come in, macOS opens Aere when the person logs in. Without it a Mac
//  that restarted was out of reach until somebody opened Aere there: nothing else can open it, no other Mac and no phone.
//
//  Aere asks macOS once, each time that begins. Someone who then turns Aere off under Login Items in System Settings isn't
//  overruled at the next launch. Aere only takes back what it asked for: a login item the person made stays, and opens Aere with its windows as before.
//
//  Opened by its own login item Aere comes up put away (`KeepWorking.comesUpAway`): nobody asked for a window.
//

import AppKit
import OSLog
import ServiceManagement

nonisolated private let loginLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "login")

@MainActor
enum OpensAtLogin {
    /// Whose login item it is. Missing: Aere didn't look since the switch went on.
    enum Whose: String { case aere, person }

    /// What macOS is asked (tests have their own).
    struct Service {
        var isOn: () -> Bool
        var turnOn: () throws -> Void
        var turnOff: () throws -> Void

        static let system = Service(isOn: { SMAppService.mainApp.status == .enabled },
                                    turnOn: { try SMAppService.mainApp.register() },
                                    turnOff: { try SMAppService.mainApp.unregister() })
    }

    static let key = "aere.machines.loginItem"

    /// Only the released Aere in an Applications folder: a Dev build, a test or a copy on the disk image would open for good.
    static var isPossible: Bool {
        AereBuildIdentity.current.flavor == .release && !AereAppController.shared.launchOptions.isUITesting
            && !AereAppController.shared.launchOptions.isXCTestHost && InstallLocation.current == .applications
    }

    /// macOS opens Aere because Aere asked for it.
    static var isAeres: Bool { AereSettings.shared.defaults.string(forKey: key) == Whose.aere.rawValue }

    /// Called at launch, and when the switch, agents or the devices changed.
    static func follow() {
        guard isPossible, !wasRefused else { return }
        // (A Mac whose person hasn't said yes there may never come.)
        let wanted = KeepWorking.shared.isOn && KeepWorking.shared.isShared && RemoteHost.shared.devices.contains { $0.isUnconfirmed != true }
        wasRefused = !follow(wanted: wanted, defaults: AereSettings.shared.defaults, service: .system)
    }
    /// macOS said no: tried again at the next launch.
    private static var wasRefused = false

    /// False: macOS refused.
    @discardableResult
    static func follow(wanted: Bool, defaults: UserDefaults, service: Service) -> Bool {
        let whose = defaults.string(forKey: key).flatMap(Whose.init)
        do {
            if wanted, whose == nil {
                let isTheirs = service.isOn()
                if !isTheirs { try service.turnOn() }
                defaults.set((isTheirs ? Whose.person : .aere).rawValue, forKey: key)
            } else if !wanted, let whose {
                if whose == .aere, service.isOn() { try service.turnOff() }
                defaults.removeObject(forKey: key)
            }
            return true
        } catch {
            loginLog.error("login item: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// macOS opened Aere because the person logged in. Asked while Aere launches: the event is gone afterwards.
    static var isThisLaunch: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
