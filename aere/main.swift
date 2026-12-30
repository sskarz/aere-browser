//
//  main.swift
//  aere
//
//  (M18) The `aere` helper, embedded at "Aere Browser.app/Contents/Helpers/aere" and signed with the app. One binary,
//  three front doors: `aere mcp` is an MCP server over stdio for coding agents (Claude Code, Codex, Antigravity,
//  GitHub Copilot, OpenCode), `aere <command>` is the same tool set as a command line, and `aere script` runs a
//  JavaScript file whose `aere.*` calls are those commands, over one connection (HelperScript.swift). `aere project-tool
//  <id>` becomes one of a project's own tools (HelperProjectTool.swift). All the others only relay to the running app over
//  its Unix socket (`AgentSocketPath`); the helper itself never touches pages. The app checks the helper's code
//  signature on every connection (docs/features/m18-agent-bridge.md).
//
//  Environment: `AERE_SOCKET` (socket path), `AERE_CLIENT_TOKEN` (the agent's Connect key, or "file:" and the
//  file it is in; sent in the hello and removed from this process's environment at once, never logged or passed on), `AERE_HELPER_NO_LAUNCH=1` (never start
//  Aere), `AERE_HELPER_LAUNCHER` (Debug builds only: program run instead of starting Aere, tests),
//  `AERE_HELPER_CONNECT_TIMEOUT` (seconds to wait for Aere, 20), `AERE_HELPER_DRAIN_TIMEOUT` (`aere mcp`: seconds to
//  wait for answers after stdin ends, 300).
//

import AereAgentKit
import Foundation

// The key is read once and taken out of the environment, so nothing this helper starts inherits it.
HelperEnvironment.takeClientToken()

var arguments = Array(CommandLine.arguments.dropFirst())
var socketOverride: String?
// Only before the command word (#1664): later, "--socket" is a command's own text (`aere type b1 -- --socket x`).
if arguments.first == "--socket" {
    guard arguments.count >= 2 else { HelperText.fail("--socket needs a path.", code: 64) }
    socketOverride = arguments[1]
    arguments.removeFirst(2)
}

if arguments == ["--version"] {
    print("aere (Aere Browser helper), protocol \(AereAgentKit.version)")
    exit(0)
}

let usage = """
usage: aere mcp                           run the MCP server on stdin/stdout (for coding agents)
       aere <command> [args] [--tab <id>] [--json]
  navigate <url> [--new-tab]          read [ref] [--mode overview|interactive|text|full]
  rows [ref] (a table, a list or a CSV page as JSON)
  find <query>                        click <ref> [--double]
  hover <ref>                         drag <ref> <onto ref> [--before|--after]
  type <ref> <text> [--submit] [--append | --replace <old words>]
  fill <ref>=<value>...
  select <ref> <value>...             key <key>
  scroll <up|down|left|right> [ref] [--amount N]
  wait <navigation|quiet|text|ref|time> [value] [--timeout S]
  tabs                                screenshot [ref] [--boxes] [--out file]
  batch <file.json|->                 console [--since N]      network [--since N]
  inspect <ref>                       handoff                  run <script.js|->
  close                               help
  <ref>: one from read (b7), or a name: Save, 'button "Save"', '"Edit" in "Order 7"'
       aere script <file.js|-> | -e '<code>' [--timeout S]   several commands in one go (aere script --help)
       aere devices allow             lets the Mac that is asking right now open this Mac's projects
       aere --version | --socket-path, and --socket <path> before anything else
exit codes: 0 ok, 1 tool error, 2 not allowed, 3 Aere unreachable, 64 usage

Aere Browser must be running with Settings > Agents > Let coding agents use Aere switched on.
"""

if arguments.isEmpty || arguments == ["--help"] || arguments == ["-h"] || arguments == ["help"] {
    let text = Data((usage + "\n").utf8)
    if arguments.isEmpty {
        FileHandle.standardError.write(text)
        exit(64)
    }
    FileHandle.standardOutput.write(text)
    exit(0)
}

let socketPath = HelperEnvironment.socketPath(override: socketOverride)
if arguments == ["--socket-path"] {
    print(socketPath)
    exit(0)
}

if arguments == ["mcp"] {
    HelperMCP.run(socketPath: socketPath)
}
// (Project tools) Only Aere writes this one, into the chats of a project that has tools of its own; not in the usage.
if arguments.first == "project-tool", arguments.count == 2 {
    HelperProjectTool.run(id: arguments[1], socketPath: socketPath)
}
if arguments.first == "script" {
    HelperScript.run(argv: Array(arguments.dropFirst()), socketPath: socketPath)
}
// (Your Machines) Only another Mac's Aere runs this one, over SSH; not in the usage.
if arguments == ["attach"] {
    HelperAttach.run(socketPath: socketPath)
}
// (Agents on other machines) Only `ssh` with Aere's own file runs this one; not in the usage.
if arguments.first == "machine", arguments.count == 2 {
    HelperMachine.run(id: arguments[1], socketPath: socketPath)
}
// (Screen and terminal) Only Aere itself runs this one; not in the usage.
if arguments.first == TerminalStart.mode, arguments.count == 2 {
    exit(TerminalStart.run(arguments[1]))
}
if arguments.first == "devices" {
    HelperDevices.run(argv: Array(arguments.dropFirst()), socketPath: socketPath)
}
HelperCLI.run(argv: arguments, socketPath: socketPath)
