// Stands in for `aere attach` and Aere on the Mac: the real host side of the handshake and the real wire, over stdin and stdout.
import AereAgentKit
import Foundation
setvbuf(stdout, nil, _IONBF, 0)
let dir = ProcessInfo.processInfo.environment["FAKE_DIR"] ?? "/tmp/aere-ssh-test/state"
let args = CommandLine.arguments.dropFirst().joined(separator: " ")
func note(_ s: String) {
    let h = FileHandle(forWritingAtPath: dir + "/log")!; h.seekToEndOfFile(); h.write(Data((s + "\n").utf8))
}
note("started args=[\(args)] asked=[\(ProcessInfo.processInfo.environment["SSH_ORIGINAL_COMMAND"] ?? "-")]")
func say(_ d: Data) { FileHandle.standardOutput.write(d + Data([10])) }
// A shell's start-up files may print first.
print("Welcome to this Mac")
let identity = RemoteIdentity(secret: try! Data(contentsOf: URL(fileURLWithPath: dir + "/identity")))!
var shake = RemoteHostHandshake(identity: identity, name: "Mac mini")
var device: String?
var n = 0
func event(_ e: RemoteEvent) { n += 1; say(RemoteWire.line(RemoteNumbered(n: n, event: e))) }
let chat = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, project = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
func welcome() {
    say(RemoteWire.line(RemoteGreeting.welcome(app: "test")))
    event(.projects(RemoteProjects([RemoteProject(id: project, name: "Site", needsYou: 1, threads: [RemoteThread(id: chat, title: "Fix export", agent: "claude", agentName: "Claude Code", group: "needsYou")])])))
}
while let text = readLine(strippingNewline: true) {
    let line = Data(text.utf8)
    if device == nil {
        guard let g = RemoteWire.read(RemoteGreeting.self, from: line) else { continue }
        switch shake.receive(g) {
        case .send(let g): say(RemoteWire.line(g))
        case .refuse(let why): say(RemoteWire.line(RemoteGreeting.refused(why))); exit(0)
        case .proved(let id, let name, let kind, let code):
            device = id
            let allowed = (try? String(contentsOfFile: dir + "/allowed", encoding: .utf8)) ?? ""
            if !allowed.contains(id) {
                note("code \(code) for \(name) (\(kind.rawValue))")
                say(RemoteWire.line(RemoteGreeting.waiting(code: code)))
                Thread.sleep(forTimeInterval: 0.3)
                try! (allowed + id + "\n").write(toFile: dir + "/allowed", atomically: true, encoding: .utf8)
            }
            welcome()
        }
        continue
    }
    switch RemoteWire.read(RemoteRequest.self, from: line) {
    case .ping: event(.pong)
    case .watch(let id, _, let most):
        let entries = (0..<200).map { RemoteEntry(id: $0, kind: "agent", text: String(repeating: "é👩‍👩‍👧x", count: 750)) }
        let whole = RemoteChat(id: id, project: project, revision: 1, state: RemoteChatState(title: "Fix export", agent: "claude", agentName: "Claude Code"), entries: entries)
        event(.chat(most.map { whole.ending($0) } ?? whole))
    case .send(let id, _, _, let text, _, _, _, _): note("sent \(text.count)"); event(.done(id: id, problem: nil))
    case .register(let id, let key):
        let home = NSHomeDirectory()
        let file = home + "/.ssh/authorized_keys"
        let old = try! String(contentsOfFile: file, encoding: .utf8)
        let new = RemoteAuthorizedKeys.adding(RemoteAuthorizedKeys.line(key: key, helperPath: ProcessInfo.processInfo.environment["FAKE_HELPER"] ?? "/opt/Aere Browser.app/Contents/Helpers/aere", device: device)!, to: RemoteAuthorizedKeys.removingSetup(from: old))
        try! new.write(toFile: file, atomically: true, encoding: .utf8)
        chmod(file, 0o600)
        event(.done(id: id, problem: nil))
    case .stop: note("dying"); exit(3)
    default: note("?")
    }
}
note("stdin closed")
