# Agents on another of the person's Macs (2026-12-29)

An agent in a chat works on another Mac the person connected, with plain `ssh`: `~/.aere/ssh mac-mini "npm test"`. No Remote Login, no open
port, no new tool, and nothing of the agent's or the person's own `ssh` is changed. The person says yes once in each chat.

## What the person sees

| Where | What |
|---|---|
| The chat, at the first command | "Let this chat work on Mac mini?" with the command: Deny, Always allow, Allow in this chat. The same question on an iPhone and on another Mac |
| The chat's header, from the yes on | The Mac's picture and name (`AgentMachineChip`). A press: Stop Working There. Beside the chat's name on an iPhone |
| The steps | "Ran the tests on Mac mini", several "Ran 3 commands on Mac mini" (`AgentStepWords`). An iPhone and another Mac say `mac-mini` |
| Settings ▸ Your Machines ▸ Agents may work on | This Mac (for the agents of the others) and each other Mac: Ask in each chat, Always, Never |

## What an agent sees

One line at the end of its instructions (`AgentMachineWork.line`), only while the person has such a Mac: which there are, and how a command
looks. Two agents don't show that to their model by themselves. Antigravity shows only what skills there are, so it gets one
(`OtherMacsSkill`), written when a chat starts and removed with the last such Mac. Codex shows Aere's words only once its model has looked for
tools, so it has the line in its own instructions, with where its commands run (`AgentMachineWork.codexLine`, by way of the note its project
chats have): with a skill instead its small model answered with this Mac's numbers in 3 of 8 chats. In a chat that goes on Codex (0.180)
heeds changed instructions only once it shortens the chat, so one that began before a Mac was connected gets the line as a developer's
words beside the person's next message (`AgentPaneChat.tellOfMacs`, Codex's `thread/inject_items`). Aere keeps for each chat a hash of the Macs' names
it was told last (`AgentChatMacs`), so it hears again only when those change, or when Codex shortened the chat, which drops such words, and the
instructions it runs with are older than the Mac.
The line stays the same while a Mac is away, so that instructions an agent keeps don't change with every lost line. What goes wrong is said on
`ssh`'s own error output, as what is so: no answer yet, a no, not connected. After a no, or no answer for 90 seconds, `ssh` ends; an answer that
comes later reaches the agent as a message that says it is from Aere. A name that isn't known is answered with those that are.

In a sandbox that keeps commands from Aere's socket (Codex and Antigravity in Auto) `ssh` says that it is the sandbox. The agent then asks for a
run outside of it as it does for any other command: Aere changes no sandbox. Codex is told by which words it asks for that
(`AgentMachineWork.codexSandbox`): with general words it gave up at the sandbox.

## Who may

1. **It is a whole shell**, as the person's account there, past the cards that Mac's own agents would show. The question says so. It isn't a
   sandbox: what an agent runs there can reach whatever a program of the person's can there, Aere included.
2. **Never on either Mac wins**, then Always on either, else the chat asks (`RemoteWorkRule.both`). The Mac that is worked on looks at its own
   setting for every message (`RemoteHostWork.mayWork`): changed to Never, what runs there ends at once. (What a finished command had left running there, with `nohup` say, stays,
   as after any `ssh`.)
3. **"Always" counts only with the Mac's own signature, kept in its Keychain** (`RemoteWorkWord`): another program can write the setting, but
   neither sign it nor put an old one back. A yes for one chat is only in memory, and gone when Aere quits.
4. **Never takes every yes back**, those of single chats and questions that still stand there too. Always back to Ask leaves only what a chat was
   allowed itself; what runs for another one ends. Stop Working There is for that chat until it is closed, and so is a no: "Always" doesn't
   let it on again by itself, it asks. Under "Always" a new chat starts again, and what other chats ask at that moment is answered. A Mac that
   was taken out and is connected again starts at Ask in each chat.
5. **The question is asked where the chat is.** A Mac that is connected is trusted to ask: the one that is worked on asks nothing itself.
   (A terminal there has a yes of its own, given on that Mac.) Connecting two Macs says so (`RemoteHost.Asking.powers`), and Never is there for one that shouldn't.
6. **Which chat asks is what the Mac's process list says** (`AgentSessionCallers`), not what the caller says. A program outside of Aere's
   chats is refused, and so is an agent that came in by this way and wants to go on to a third Mac.
7. **A phone never opens one.** It may answer the question, "Always allow" too, after its warning and Face ID (`FreeMode`), as any other
   lasting yes there.
8. No project rule and no coordinator answers the question for the person (`ProjectCoordinator`).

## How it works

A Mac keeps its alias until it is renamed, and no other Mac gets that alias while Aere runs: an agent that still knows it must not end up on
another machine. Two Macs of one name are "Mac mini (mac-mini)" and "Mac mini (mac-mini-2)" on the card. Any other name is looked for nowhere.

`~/.aere/ssh` is two lines: the system's `ssh` with Aere's file (`RemoteWork.clientConfig`), whose `ProxyCommand` is `aere machine <id>`. That
helper reaches the app over its socket; the app finds the chat, asks, opens a stream of the kind `ssh` on the encrypted line the two Macs have
already ([your-machines.md](your-machines.md)), and passes the bytes on (`RemoteBytesPump`). `scp -S ~/.aere/ssh` and `rsync -e ~/.aere/ssh` work
the same way, and `git` with `GIT_SSH=~/.aere/ssh`.

There, Aere starts Apple's `sshd -i` for this one connection, as the person, with a file and keys made for it in `Agents/ssh-sessions` of
Aere's own storage (`RemoteWorkSession`). Not in the temporary folder: agents in a sandbox can write there, and whoever swaps the keys as `sshd`
starts is let in. Forwarding is off. Measured on macOS 27.3:

- `sshd` as an ordinary user works only on a TCP socket. So Aere listens on 127.0.0.1 at a port of the moment, connects to itself, stops
  listening, and makes sure that the one who came is itself.
- A command without a terminal goes on when `sshd` is gone. Aere ends all it started, also what that starts
  while it ends.
- About 0.13 s for each command.

`~/.aere/ssh`, its file and its key are there while a Mac lets agents in, and removed with the last one. The key alone opens nothing: that
`sshd` is reached only through Aere. A second copy of Aere for development has `~/.aere-dev/ssh`.

A Linux machine isn't in it: the person's own `ssh` reaches those already.

Tests: `linux/Tests/AereHostTests/RemoteWorkTests.swift` (the real `ssh`, `sshd`, `scp`, `rsync` and `git`), `AgentMachineWorkUnitTests`,
`PhoneAskTests`.
