//
//  OtherMacsSkill.swift
//  Aere Browser
//
//  (Agents on other machines, 2026-12-30) What `AgentMachineWork.line` says, for the agents that don't show their model a server's
//  instructions by themselves. Antigravity shows it only what skills there are: without this one it looked for the other Mac on the network
//  and in the person's own `ssh` files. Codex shows Aere's words only once its model has looked for tools, and of a skill often no more than
//  its name: so the name says what it is for, and names
//  the Macs people have: with "other computers" alone Codex still took this Mac for the "MacBook Air" in 2 of 5 chats. It is there while a Mac lets agents in, as
//  `~/.aere/ssh` is, and gone with the last one. The Macs' names aren't in it: they change, and `~/.aere/ssh` says them.
//

import AereAgentKit
import Foundation

nonisolated enum OtherMacsSkill {
    static let folderName = "ssh-to-the-persons-other-computers-macbook-mac-mini-imac"
    static let file = AereSkillFile(name: folderName, text: text)
    static let agents: [AgentPaneAgentKind] = [.antigravity, .codex]

    static let text = """
    ---
    name: ssh-to-the-persons-other-computers-macbook-mac-mini-imac
    description: The person has other computers, and commands in this chat run on this one only. For a request that names another one ("on the Mac mini", "on my MacBook Air") or means one. From a chat in Aere, `~/.aere/ssh <name> "command"` runs a command on it.
    ---

    # The person's other Macs

    This chat's commands run on one Mac. `sw_vers`, `df` or a file written here say and change nothing on the others.

    - `~/.aere/ssh mac-mini "npm test"` runs a command there, as the person. Names are in small letters with dashes: "Mac mini" is `mac-mini`. A name it doesn't know, `~/.aere/ssh list`, is answered with those it knows.
    - `scp -S ~/.aere/ssh` and `rsync -e ~/.aere/ssh` work too.
    - It reaches Aere through a socket on this Mac. A command sandbox keeps it from that, so it works only outside of one, from the first call on. In Codex that takes `sandbox_permissions` set to `require_escalated` and a `justification`.
    - Aere asks the person once in each chat. The command waits for their answer, for 90 seconds; a later answer comes as a message.

    """

    static func install(for kind: AgentPaneAgentKind, home: URL? = nil) {
        if agents.contains(kind) { file.install(for: kind, home: home) }
    }

    /// No Mac lets agents in any more. (One the person changed goes to the Trash.)
    static func remove(home given: URL? = nil) {
        guard let home = AereSkillFile.home(given) else { return }
        for kind in agents {
            guard let folder = file.relativeFolder(for: kind) else { continue }
            _ = try? AgentConnectRemoval.remove(.init(name: folderName, folder: home.appendingPathComponent(folder, isDirectory: true)), home: home)
        }
    }
}
