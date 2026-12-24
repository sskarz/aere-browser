// What the phone does, against the sshd that run.sh started.
import AereAgentKit
import AereAlertKit
import AerePhoneKit
import Foundation

let folder = "/tmp/aere-ssh-test", user = "aerehost", port = 2222
func file(_ name: String) -> String { ((try? String(contentsOfFile: folder + "/" + name, encoding: .utf8)) ?? "").trimmingCharacters(in: .newlines) }
let hostKey = RemoteSSHKey.cleanedPublicLine(file("hostkey.pub"))!
nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  ok   " : "  FAIL ", what); if !ok { failures += 1 } }
func milliseconds(since start: Date) -> String { String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000) }
func pipe(_ key: Data, hostKey: String = hostKey, addresses: [String] = ["127.0.0.1"], port: Int = port, command: String = "aere attach", seconds: Int64 = 5) -> PhoneSSHPipe {
    PhoneSSHPipe(PhoneRoute(user: user, addresses: addresses, port: port, hostKey: hostKey), key: key, command: command, seconds: seconds)
}
func end(_ pipe: PhoneSSHPipe) async -> PhoneSSHEnd? { for await event in pipe.events { if case .ended(let why) = event { return why } }; return nil }
@MainActor func wait(_ what: String, seconds: Double = 10, _ isSo: () -> Bool) async {
    let last = Date().addingTimeInterval(seconds)
    while !isSo() {
        guard Date() < last else { return check(false, "never: " + what) }
        try? await Task.sleep(for: .milliseconds(5))
    }
}
func run(_ program: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    try! process.run()
    process.waitUntilExit()
}

let keys = InMemoryPhoneKeys()
let world = PhoneWorld(keys: keys, name: "iPhone", pipe: { route, key in
    PhoneSSHPipe(PhoneRoute(user: route.user, addresses: route.addresses, port: port, hostKey: route.hostKey), key: key, seconds: 5)
})

print("1. The setup code")
let macs = PhoneMacs(file: URL(fileURLWithPath: folder + "/macs.json"), world: world)
var code: String?
var start = Date()
let link = try! macs.setUp(file("link")).get()
await wait("added") { if case .waiting(let digits) = link.state { code = digits }; return link.isAdded }
check(code != nil && file("state/log").contains("code \(code!) for iPhone (phone)"), "both sides show the same six digits: \(code ?? "-")")
check(file("state/log").contains("args=[attach]"), "the Mac ran its own forced command")
check(!file("sshd2.log").contains("Accepted"), "the other machine at one of the addresses got no key it takes")
check(!file("sshd2.log").contains("userauth"), "it wasn't even offered one")
await wait("projects") { link.isFresh }
check(link.needs.first?.thread.title == "Fix export", "the projects came")
let own: Data = { if case .success(let key?) = keys.secret("ssh:" + link.id.uuidString.lowercased()) { key } else { Data() } }()

print("2. Again, with its own key")
macs.sleep()
let again = PhoneMacs(file: URL(fileURLWithPath: folder + "/macs.json"), world: world)
start = Date()
again.wake()
let mac = again.links[0]
await wait("on") { mac.isFresh }
check(true, "let in with no question, \(milliseconds(since: start))")
let chat = UUID()
start = Date()
mac.watch(chat)
await wait("chat") { mac.chats[chat] != nil }
let first = mac.chats[chat]?.entries.count ?? 0
check((1...40).contains(first) && mac.chats[chat]?.hidden == 200 - first, "the end of a big chat, \(milliseconds(since: start))")
for _ in 0..<3 { let had = mac.chats[chat]?.entries.count ?? 0; mac.showMore(chat); await wait("more") { (mac.chats[chat]?.entries.count ?? 0) > had || mac.chats[chat]?.hidden == nil } }
check((mac.chats[chat]?.entries.count ?? 0) > 100, "more of it on request (\(mac.chats[chat]?.entries.count ?? 0) entries, a new key every megabyte)")
mac.send(String(repeating: "a", count: 100_000), project: UUID(), chat: nil)
await wait("message") { mac.outgoing.isEmpty }
check(file("state/log").contains("sent 100000"), "the longest message arrives and is confirmed")

print("3. The connection drops")
run("/usr/bin/pkill", ["-KILL", "-u", user])
await wait("noticed") { !mac.isOn }
mac.send("again", project: UUID(), chat: nil)
start = Date()
await wait("back") { mac.isFresh && mac.outgoing.isEmpty }
check(file("state/log").contains("sent 5"), "back by itself, and what was written meanwhile arrived")
try? await Task.sleep(for: .seconds(7))
mac.check()
try? await Task.sleep(for: .milliseconds(300))
check(mac.isOn, "still there after 7 silent seconds, with sshd asking every second and giving up after two")
again.sleep()

print("4. What it must not do")
let shell = pipe(own, command: "cat /etc/passwd")
var lines: [String] = []
let shake = RemoteDeviceHandshake(identity: RemoteIdentity(), name: "iPhone", kind: .phone, knownHost: nil)
shell.send(RemoteWire.line(shake.hello))
for await event in shell.events { if case .line(let line) = event { lines.append(String(decoding: line, as: UTF8.self)); if lines.count == 2 { break } } }
check(lines.last?.contains("challenge") == true && !lines.contains { $0.contains("root:") }, "asking for another command still gets only aere attach")
shell.close()
let other = RemoteSSHKey(), used = try! RemoteSetupLink.read(file("link")).get()
let old = try! Data(contentsOf: URL(fileURLWithPath: folder + "/expired"))
var why = await end(pipe(own, hostKey: other.publicLine)); check(why == .hostKeyChanged, "another machine at that address")
why = await end(pipe(other.secret)); check(why == .keyRefused, "a key that was never let in")
why = await end(pipe(used.secret)); check(why == .keyRefused, "the setup code's key is gone after use")
why = await end(pipe(old)); check(why == .keyRefused, "a setup code that ran out")
why = await end(pipe(own, port: 2299)); check(why == .refused, "nothing takes SSH there")
why = await end(pipe(own, addresses: ["127.0.0.2", "127.0.0.3"], seconds: 2)); check(why == .hostKeyChanged || why == .unreachable, "only other machines")
let deaf = pipe(own, addresses: ["127.0.0.4"], port: 2223, seconds: 2)
start = Date()
why = await end(deaf); check(why == .unreachable && Date().timeIntervalSince(start) < 7, "something answers and says nothing: given up after \(milliseconds(since: start))")

print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
