# Agents on another of the person's Macs (2026-12-29)

An agent in a chat works on another Mac the person connected, with plain `ssh`: `~/.aere/ssh mac-mini "npm test"`. No Remote Login, no open
port, no new tool, and nothing of the agent's or the person's own `ssh` is changed. The person says yes once in each chat.

## What the person sees

| Where | What |
|---|---|
| The chat, at the first command | "Let this chat work on Mac mini?" with the command: Deny, Always allow, Allow in this chat. The same question on an iPhone and on another Mac |
| The chat's header, from the yes on | The Mac's picture and name (`AgentMachineChip`). A press: Stop Working There. Beside the chat's name on an iPhone |
| The steps | "On Mac mini · npm test" (`AgentPaneToolText`) |
| Settings ▸ Your Machines ▸ Agents may work on | This Mac (for the agents of the others) and each other Mac: Ask in each chat, Always, Never |

## What an agent sees

One line at the end of its instructions (`AgentMachineWork.line`), only while the person has such a Mac: which there are, and how a command
looks. It stays the same while a Mac is away, so that instructions an agent keeps don't change with every lost line. What goes wrong is said on
`ssh`'s own error output, as what is so: no answer yet, a no, not connected. After a no, or no answer for 90 seconds, `ssh` ends; an answer that
comes later reaches the agent as a message that says it is from Aere.

## Who may

1. **It is a whole shell**, as the person's account there, past the cards that Mac's own agents would show. The question says so. It isn't a
   sandbox.
2. **Never on either Mac wins**, then Always on either, else the chat asks (`RemoteWorkRule.both`). The Mac that is worked on looks at its own
   setting for every message (`RemoteHostWork.mayWork`): changed to Never, what runs there ends at once.
3. **"Always" counts only with the Mac's own signature** (`RemoteIdentity.workVoucher`): another program can write the setting, not sign it.
   A yes for one chat is only in memory, and gone when Aere quits.
4. **Which chat asks is what the Mac's process list says** (`AgentSessionCallers`), not what the caller says. A program outside of Aere's
   chats is refused, and so is an agent that came in by this way and wants to go on to a third Mac.
5. **A phone never opens one.** It may answer the question, but not with "Always".
6. No project rule and no coordinator answers the question for the person (`ProjectCoordinator`).

## How it works

`~/.aere/ssh` is two lines: the system's `ssh` with Aere's file (`RemoteWork.clientConfig`), whose `ProxyCommand` is `aere machine <id>`. That
helper reaches the app over its socket; the app finds the chat, asks, opens a stream of the kind `ssh` on the encrypted line the two Macs have
already ([your-machines.md](your-machines.md)), and passes the bytes on (`RemoteBytesPump`). `scp -S ~/.aere/ssh` and `rsync -e ~/.aere/ssh` work
the same way, and `git` with `GIT_SSH=~/.aere/ssh`.

There, Aere starts Apple's `sshd -i` for this one connection, as the person, with a file and keys made for it in a folder only they can read
(`RemoteWorkSession`). Forwarding is off. Measured on macOS 27.3:

- `sshd` as an ordinary user works only on a TCP socket. So Aere listens on 127.0.0.1 at a port of the moment, connects to itself, stops
  listening, and makes sure that the one who came is itself.
- A command without a terminal goes on when `sshd` is gone. Aere ends the whole group.
- About 0.13 s for each command.

`~/.aere/ssh`, its file and its key are there while a Mac lets agents in, and removed with the last one. The key alone opens nothing: that
`sshd` is reached only through Aere. A second copy of Aere for development has `~/.aere-dev/ssh`.

A Linux machine isn't in it: the person's own `ssh` reaches those already.

Tests: `linux/Tests/AereHostTests/RemoteWorkTests.swift` (the real `ssh`, `sshd`, `scp`, `rsync` and `git`), `AgentMachineWorkUnitTests`,
`PhoneAskTests`.
