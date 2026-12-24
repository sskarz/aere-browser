# A Linux machine as the home of projects (2026-12-23)

A project can live on a Linux machine: a server, a workstation, a box in a cupboard. The person opens it from Aere on their Mac as
they open another Mac's ([your-machines.md](your-machines.md)): coordinator chat, threads, permission cards. The agents work there
with the Mac asleep. There is no Aere app for Linux, so a small program (`aere`, the package `linux/`) takes its place.

**Not offered yet.** The Mac downloads the program from a release, and none is out: `RemoteLinuxInstaller.released` is empty. As
long as it is, the guide says nothing of Linux, and a Linux machine that is picked is told that Aere doesn't work with it yet.

## What the person does

| Step | What happens |
|---|---|
| Settings ▸ Your Machines ▸ Add a Machine… ▸ I already use SSH, then picks the machine | Aere connects with the person's own `ssh`, finds Linux and no Aere |
| **Put Aere on workbox?** ▸ the button | The program is downloaded on the Mac, checked, and sent over that same `ssh`. This Mac is let in at once: no digits |
| New Project under the machine's name in the sidebar | Asks for a folder there and a name. Rename and Remove are in the project's menu |

Before: the first connection to a machine SSH doesn't know has to be made once in Terminal, where SSH shows the key and asks. An
agent has to be installed and signed in on the machine; without one the guide says so, and what to do.

In a terminal there, `aere` does the same and more: `aere projects [add|remove]`, `aere devices [allow|remove]`, `aere agents`,
`aere status`, `aere stop`.

## What it does there, and doesn't yet

- **There:** the coordinator and up to 6 open threads for each project, each thread in its own copy (a git worktree in
  `~/.local/share/aere/copies`, branch `aere/t3-short-title`) when the folder is a repository; reports, questions, permission cards,
  stop, the mode and model menus, a machine's localhost sites on the Mac.
- **Not yet:** project memory, artifacts, a project's own tools, skills and instructions, plan cards, the Mac's browser for its
  agents (`on:`), setup links, pictures. The role texts don't speak of them (`HostTools`).
- **Agents:** Claude Code, Codex, Antigravity, OpenCode and GitHub Copilot, found on the login shell's PATH and started with the
  person's whole login environment, each with its own sign-in (`HostAgents`). Claude Code is talked to through its adapter: where it
  is missing it goes into Aere's own folder with the machine's npm (Node.js 22 or newer).
- **Limits:** an agent sleeps after 15 minutes without work and picks its session up again; at most 40 turns of a chat start without
  the person; 10 messages a minute from each agent to others; the last 400 entries of a chat are kept.

## How it works

    Mac: Aere ─ ssh ─▶ workbox: aere attach ─ host.sock ─▶ aere host ─▶ agents
                                                              ◀─ aere mcp ─┘

- **One program, three parts.** `aere host` stays and has everything (`HostCenter`, `HostChat`); `aere attach` is a Mac's line to it and
  starts it when it isn't there; `aere mcp` gives an agent its project tools, with the key of its chat. No network port is opened.
- **The same protocol** as between two Macs (`RemoteWire`, the handshake, `RemoteTranscript`): the package compiles the files of
  `Aere AgentKit` through links in `linux/Sources/AereAgentKit`. A file of the kit that the program needs has to build on Linux: no AppKit,
  no Keychain, no `os`. Only what a Linux machine can do is added: `RemoteRequest.project` (add, rename, remove), which a Mac refuses, and
  `RemoteProjects.agents` and `linuxProgram`.
- **Everything is in `~/.local/share/aere`** (0700): the program, `projects.json`, `devices.json`, `identity`, `chats/`, `copies/`, `agents/`,
  `host.log`. `XDG_DATA_HOME` is not followed: a terminal may have it and an SSH command doesn't, and there would be two Aeres.
- **It ends** with `aere stop` or a restart of the machine, and starts again when a Mac connects. A machine that ends a person's programs
  at logout (`KillUserProcesses=yes` in systemd's logind.conf) ends it with the connection; `loginctl enable-linger` keeps it.
- **An update.** The Mac knows which version it brings (`RemoteLinux.version`); Settings then offers Update Aere There…. The new program asks
  the old one to go (`retire`); chats are on disk and go on.

## Who may do what

- **SSH is the first lock.** Whoever can log in as the person can put a program there and let a device in, so the install lets its own Mac
  in without digits. Every other device asks, and `aere devices allow` there shows the same six digits.
- **The machine's key is a file** that only the person can read; there is no Keychain. It keeps devices apart. It protects nothing from a
  program that runs as the person, and an agent is one.
- **Aere's own commands refuse agents.** `attach`, `devices` and `projects` from a program under one of its chats do nothing, so an
  agent doesn't open the door by mistake or because a page told it to. One that sets out to can change the files.
- **What is sent there** is the program and this Mac's public key and name. Never sign-ins, keys, permissions or chats.
- **The download** is checked against a SHA-256 that is part of the app. An answer that is larger or different is thrown away.

## Building and releasing it

    cd linux && swift build && swift test       # on Linux, Swift 6.2 or newer
    tools/linux-host.sh ~/linux-programs        # on a Mac: both processors, one file each without any library beside it

`tools/linux-host.sh` needs a swift.org toolchain with its Static Linux SDK. It prints the entry for `RemoteLinuxInstaller.released`; the
files belong to the release `linux-<version>`, uploaded before an app with that entry goes out. A change to the program that is given out
gets a new `RemoteLinux.version`. To try a build first, point the Dev app at the folder:
`defaults write com.sanskarthapa.Aere-Browser.dev aere.machines.linuxPrograms ~/linux-programs`.

## Code and tests

| Part | Where |
|---|---|
| The program | `linux/Sources/AereHost/` (`HostCenter`, `HostChat`, `HostAgents`, `HostTools`, `HostGit`, `HostDevices`) |
| What is run over `ssh` to look and to install | `Aere AgentKit/Remote/RemoteLinux.swift` |
| Download and install on the Mac | `Aere Browser/Agents/Remote/Setup/RemoteLinuxInstaller.swift` |
| Guide, sidebar, the sheet for a new project | `RemoteJoinGuide`, `ProjectSectionView`, `BrowserWindowController+Remote` |

Tests: `linux/Tests` runs the built program with a stand-in agent, and once installs and connects through a real `sshd`
(`AERE_TEST_PROGRAM` names a finished program to test instead). On the Mac `RemoteLinuxUnitTests` and
`AgentPaneE2ETests+LinuxMachine` (a stand-in for the machine, no `ssh`).
