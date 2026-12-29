# A Linux machine as the home of projects (2026-12-23)

A project can live on a Linux machine: a server, a workstation, a box in a cupboard. The person opens it from Aere on their Mac as
they open another Mac's ([your-machines.md](your-machines.md)): coordinator chat, threads, permission cards. The agents work there
with the Mac asleep. There is no Aere app for Linux, so a small program (`aere`, the package `linux/`) takes its place.

**Not offered yet.** The Mac downloads the program from a release, and none is out: `RemoteLinuxInstaller.released` is empty. As
long as it is, the guide says nothing of Linux, and a Linux machine that is picked is told that Aere doesn't work with it yet.

## What the person does

| Step | What happens |
|---|---|
| Settings ▸ Your Machines ▸ It Doesn't Show Up… ▸ Use an Address…, then picks the machine | Aere connects with the person's own `ssh`, finds Linux and no Aere |
| **Put Aere on workbox?** ▸ the button | The program is downloaded on the Mac, checked, and sent over that same `ssh`. This Mac is let in at once: no digits |
| New Project, with the machine's tile, or + beside its name in the sidebar | Asks for a folder there and a name. Rename and Remove are in the project's menu |

Before: the first connection to a machine SSH doesn't know has to be made once in Terminal, where SSH shows the key and asks. An
agent has to be installed and signed in on the machine; without one the guide says so, and what to do.

In a terminal there, `aere` does the same and more: `aere projects [add|remove]`, `aere devices [allow|remove]`, `aere agents`,
`aere status`, `aere stop`, `aere start`.

A second Mac picks the machine the same way. It finds Aere there and shows six digits; `aere devices allow` in a terminal there shows
the same and lets it in. Someone who installs an agent afterwards presses **Look Again**, or New Project.

## What it does there, and doesn't yet

- **There:** the coordinator and as many threads as it starts for each project, each thread in its own copy (a git worktree in
  `~/.local/share/aere/copies`, branch `aere/t3-short-title`) when the folder is a repository; reports, questions, permission cards,
  stop, a machine's localhost sites on the Mac. Agents start in the mode in which they work on their own and ask when something is risky.
- **Not yet:** project memory, artifacts, a project's own tools, skills and instructions, plan cards, the Mac's browser for its
  agents (`on:`), setup links, pictures, choosing a chat's mode or model. The role texts don't speak of them (`HostTools`).
- **Agents:** Claude Code, Codex, Antigravity, OpenCode and GitHub Copilot, found on the login shell's PATH and started with the
  person's whole login environment, each with its own sign-in (`HostAgents`). Claude Code is talked to through its adapter: where it
  is missing it goes into Aere's own folder with the machine's npm (Node.js 22 or newer).
  When a new version of `aere` brings another one, it is downloaded beside the old one and used once it has started; running chats keep
  theirs, and older copies go at the next start (`AgentAdapterCopies`, shared with the Mac). The person's own
  Claude Code runs the chats when it is newer and has opened one (`AgentOwnClaudeCode`).
- **Limits:** an agent sleeps after 15 minutes without work and picks its session up again; at most 40 turns of a chat start without
  the person (for a coordinator three for each open thread, those it started for the person's message included, when that is more),
  then the chat says that its agents wait for the person; 10 messages a minute from one agent to another; the last 400 entries of a chat are kept; 20 messages of the person's wait
  for one agent, and other agents' never take their place.
- **A copy goes when its thread is resolved**, but only if nothing is only in it, as on the Mac: a change that isn't committed, a file git
  ignores (`.env`), a commit on no branch, a merge under way, a repository inside keep it (`HostGit.isSafeToRemove`). Its branch
  stays. A thread that is written to again gets its copy back from the branch, or from the project when the branch was deleted.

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
- **It ends** with a restart of the machine, and starts again when a Mac connects. `aere stop` lasts until `aere start` or a new install: a
  Mac tries again by itself, and would start it at once (the file `stopped`). A turn that was cut off says so in its chat, and nothing
  starts to work by itself. A machine that ends a person's programs
  at logout (`KillUserProcesses=yes` in systemd's logind.conf) ends it with the connection; `loginctl enable-linger` keeps it.
- **An update.** The Mac knows which version it brings (`RemoteLinux.version`); Settings then offers Update Aere There…. The new program asks
  the old one to go (`retire`), which it does when no agent works; until then the guide says so. Chats are on disk and go on.
- **Starting programs.** Everything is started with `aere_spawn` (C): Foundation's `Process` waits until all who got a copy of its files are
  gone, so an `ssh-agent` in a start-up file or an agent started meanwhile held it for ever. `aere_spawn` also closes every
  other file and unblocks the signals that a Dispatch thread has blocked. What reads the login environment is ended after 15 seconds.
- **Files that can't be read** (another version wrote them) are left out and kept beside the new one as `projects.json.unread-…`; the log says it.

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
files belong to the GitHub release `linux-<version>`, uploaded before an app with that entry goes out. Mark that release as a pre-release:
otherwise GitHub calls it the latest Aere (the announcement on Discord leaves out `linux-` tags). A change to the program that is given out
gets a new `RemoteLinux.version`. To try a build first, point the Dev app at the folder:
`defaults write com.sanskarthapa.Aere-Browser.dev aere.machines.linuxPrograms ~/linux-programs`.

## Code and tests

| Part | Where |
|---|---|
| The program | `linux/Sources/AereHost/` (`HostCenter`, `HostChat`, `HostAgents`, `HostTools`, `HostGit`, `HostDevices`) |
| What is run over `ssh` to look and to install | `Aere AgentKit/Remote/RemoteLinux.swift` |
| Download and install on the Mac | `Aere Browser/Agents/Remote/Setup/RemoteLinuxInstaller.swift` |
| Guide, sidebar, the sheet for a new project | `RemoteJoinGuide`, `ProjectSectionView`, `BrowserWindowController+Remote` |

Tests: `linux/Tests` runs the built program with a stand-in agent (`HostTests`, and `HostSafetyTests` for what goes wrong), and once installs and connects through a real `sshd`
(`AERE_TEST_PROGRAM` names a finished program to test instead). On the Mac `RemoteLinuxUnitTests` and
`AgentPaneE2ETests+LinuxMachine` (a stand-in for the machine, no `ssh`).

| Verified on the real thing | With stand-ins only | Not at all |
|---|---|---|
| Installing and connecting through OpenSSH's `sshd` (x86_64, glibc); the login shell bash; git worktrees; that a Claude Code that isn't signed in is reported | Chats, threads, cards, questions (a stand-in agent); the guide and the sidebar | A signed-in agent; the static build; aarch64; a machine other than the test's own; systemd ending it at logout |
