//  A Mac on a direct line for the tests: the real secure line and the real host side of the handshake, without a network.

import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation

@MainActor
final class FakeDirectMac {
    let identity = RemoteIdentity()
    var name = "Mac mini", kind = RemoteMachineKind.macMini
    /// Its Your Machines page is open.
    var isLooking = true
    var isReachable = true
    /// On its own network. With false only its Tailscale address gets through, and only while the phone is on Tailscale too.
    var isNear = true, phoneHasTailscale = false
    /// It says where it is on Tailscale while its page is open. Nil: an Aere from before that.
    var numbers: [String]? = []
    private(set) var places: [PhoneDirectPlace] = []
    /// What its person does at once when asked. Nil: `answer` says it later.
    var answersAtOnce: Bool?
    var allowed: Set<String> = []
    var route = RemoteDirectRoute(addresses: ["mini.local", "100.64.0.2"], port: 47_371)
    /// An impostor on another line shows other digits.
    private(set) var code: String?
    private(set) var asked = 0
    private(set) var heard: [RemoteRequest] = []
    private var lines: [Line] = []
    private var asksAgain: Set<String> = []
    /// As `RemoteHost`: after a No nobody new is asked about for ten seconds, longer each time, and five beginnings in five minutes are enough.
    private var quietUntil = Date.distantPast, refusals = 0, tries = 0
    private let second = 0.02
    var isAsking: Bool { lines.last?.isAsking == true }
    /// Sent with its projects: how large the first line is.
    var projects: [RemoteProject] = []

    var found: PhoneFoundMac { PhoneFoundMac(RemoteNearby(name: name, kind: kind.rawValue, sign: RemoteDirect.sign(of: identity.id), addresses: numbers, port: numbers.map { _ in 47_371 })) }
    var invite: String { RemoteDirectInvite(name: name, kind: kind, sign: found.sign, route: RemoteDirectRoute(addresses: ["mini.local"] + (numbers ?? []), port: 47_371)).text }

    func world(_ keys: any PhoneKeys = InMemoryPhoneKeys(), second: Double = 0.02) -> PhoneWorld {
        PhoneWorld(keys: keys, name: "iPhone", second: second, direct: { [weak self] place in PhoneDirectPipe { await self?.dial(place) ?? .failure(.unreachable) } })
    }

    func dial(_ place: PhoneDirectPlace) async -> Result<RemoteDirectLine, RemoteTrouble> {
        places.append(place)
        let overTailscale = phoneHasTailscale && numbers?.contains(where: place.route.addresses.contains) == true
        guard isReachable, isNear || overTailscale, place.sign == found.sign else { return .failure(.unreachable) }
        let here = Wire(), there = Wire()
        here.other = there
        there.other = here
        let phone = RemoteDirectLine(.dials, socket: here), mac = Line(self, RemoteDirectLine(.listens, socket: there))
        lines.append(mac)
        mac.line.start()
        phone.start()
        for _ in 0..<500 where !phone.isOpen { try? await Task.sleep(for: .milliseconds(1)) }
        return phone.isOpen ? .success(phone) : .failure(.nothingAnswers)
    }

    /// The person at the Mac.
    func answer(_ allow: Bool) { lines.last?.answer(allow) }
    func giveUp() { lines.last?.refuse(.unanswered) }
    func drop() { lines.last?.line.close(); lines.last?.breaks() }
    func say(_ event: RemoteEvent) { lines.last?.send(event) }

    @MainActor final class Wire: RemoteDirectSocket {
        var onData: ((Data) -> Void)?
        var onEnd: (() -> Void)?
        weak var other: Wire?
        private var isOver = false
        private var keeps: Wire?
        func send(_ data: Data) { let other = other; DispatchQueue.main.async { MainActor.assumeIsolated { other?.onData?(data) } } }
        func close() {
            guard !isOver else { return }
            isOver = true
            let other = other
            DispatchQueue.main.async { MainActor.assumeIsolated { other?.onEnd?() } }
        }
    }

    @MainActor final class Line {
        let line: RemoteDirectLine
        private unowned let mac: FakeDirectMac
        private var shake: RemoteHostHandshake?
        private var asking: String?, device: String?
        private var number = 0

        init(_ mac: FakeDirectMac, _ line: RemoteDirectLine) {
            self.mac = mac
            self.line = line
            line.onWord = { [weak line] word in if word == .connects { line?.isToConnect = true } }
            line.onTheirs = { [weak self] said in if case .line(let data) = said { self?.take(data) } else { self?.asking = nil } }
        }

        var isAsking: Bool { asking != nil }
        func breaks() { line.endAnswering() }
        private func say(_ greeting: RemoteGreeting) { line.answer(RemoteWire.line(greeting)) }
        func send(_ event: RemoteEvent) { number += 1; line.answer(RemoteWire.line(RemoteNumbered(n: number, event: event))) }
        func refuse(_ why: RemoteRefusal) { say(.refused(why)); line.endAnswering() }

        func answer(_ allow: Bool) {
            guard let asking else { return }
            self.asking = nil
            guard allow else {
                mac.quietUntil = Date().addingTimeInterval(10 * pow(2, Double(mac.refusals)) * mac.second)
                mac.refusals += 1
                return refuse(.denied)
            }
            mac.tries = 0
            mac.refusals = 0
            mac.allowed.insert(asking)
            welcome(asking)
        }

        private func welcome(_ id: String) {
            device = id
            // From here on the real one takes long lines too (`RemoteDirectCenter.isKnown`).
            line.peer = id
            say(.welcome(app: "1"))
            send(.projects(RemoteProjects(mac.projects, about: RemoteAbout(kind: mac.kind, route: mac.route))))
        }

        private func take(_ data: Data) {
            if let device {
                guard let request = RemoteWire.read(RemoteRequest.self, from: data) else { return }
                mac.heard.append(request)
                switch request {
                case .ping: send(.pong)
                case .forgetMe: mac.allowed.remove(device)
                case .askAgain:
                    mac.asksAgain.insert(device)
                    send(.ended(.removed))
                    line.endAnswering()
                default: break
                }
                return
            }
            guard let greeting = RemoteWire.read(RemoteGreeting.self, from: data) else { return }
            if case .hello(_, _, let id, _, _, _) = greeting {
                guard mac.isLooking && line.isToConnect || mac.allowed.contains(id) else { return refuse(.notLooking) }
                if !mac.allowed.contains(id) || mac.asksAgain.contains(id) {
                    guard mac.tries < 5 else { return refuse(.tryLater) }
                    mac.tries += 1
                }
                shake = RemoteHostHandshake(identity: mac.identity, name: mac.name, binding: line.binding)
            }
            switch shake?.receive(greeting) {
            case .send(let next): say(next)
            case .refuse(let why): refuse(why)
            case .proved(let id, _, let kind, let digits):
                precondition(kind == .phone)
                if mac.allowed.contains(id), !mac.asksAgain.contains(id) { return welcome(id) }
                guard Date() >= mac.quietUntil else { return refuse(.tryLater) }
                mac.asksAgain.remove(id)
                mac.code = digits
                mac.asked += 1
                asking = id
                say(.waiting(code: digits))
                if let answer = mac.answersAtOnce { self.answer(answer) }
            case nil: break
            }
        }
    }
}
