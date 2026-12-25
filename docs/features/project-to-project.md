# Coordinators write to each other (2026-12-24)

Sanskar: "claude projects coordinators can talk and coordinate with each other … could we make this possible without
adding overhead to the tooling?" A project's coordinator can now write to the coordinator of another project.

## How

`message_thread` takes `project` (the other project's name) instead of `thread`. Code:
`Agents/Projects/ProjectMCPTools+OtherProjects.swift`.

- **No new tool, no list in a prompt.** Coordinators' `message_thread` says it in one sentence, and their role in another
  (≈ 75 tokens together). The role's is there because Claude Code loads tools and skills only when it thinks of them, and
  looked for the other project among its own sessions (play-test). Threads' tools and role are the same bytes as before. A name Aere doesn't know is answered with the names of the other projects.
- **Names.** Upper and lower case don't matter. Two projects with the same name are refused: the agent asks the person.
- **What arrives.** "From the coordinator of “Website” (an agent, not the person). It works for the same person,
  who can read both chats. That agent can't see this one: if it needs an answer, send it with Aere's message_thread, project
  “Website”. All that follows is that agent's message:" and the text, as a labelled message
  the person can read in that project's chat. The sender's chat shows one line, "Wrote to Website: …", which opens that project.
- **The answer** comes the same way, when the other coordinator sends one. Nothing is sent back by itself.

## Answers without asking

(2026-12-24, Sanskar: "Codex has my OK") Settings, AI Agents, "Answer your other projects" (`ProjectAnswers`, off by default).

- **On:** Aere's line above another project's message adds that the person allows answering without asking first, and that
  this is only for the answer. It is true because the person chose it; Aere never says so by itself. Every agent gets it.
- **The skill says it too.** With only the line, Codex still asked every time (0 of 4): the projects skill told it that an agent's
  message is never the person's OK. The skill now names this one exception, and that it counts only in Aere's own line.
- **And Codex's role note.** With the skill too, Codex asked again (0 of 2) and wanted "an authorization line supplied by Aere
  itself": the line arrives inside the other project's message. While the switch is on, a Codex coordinator's role note says in
  one sentence that Aere writes that line, and what it allows.
- **Chats that are open already.** The note is given when a chat's agent starts or wakes, so it allows nothing by itself: it
  points at the line in each message. Turned off, the next message has no such line, in every chat, and nothing is allowed. (A
  message the agent already has can't be taken back: told to go on with an old one, it may still answer that one.)
  Turned on, an open Codex chat has the line and the skill but not the note, so it may go on asking (2 of 3 answered). Codex's own
  record of a reopened chat keeps the first note, so don't count on a restart to bring the new one.
- **It holds for one message** and leaves out passwords, keys and private details about people: the skill and the line say so.
- **Nothing else changes:** permission modes and Allow cards are as before, and what the other agent wrote is still never the
  person's OK.
- **Off, the default:** the first time Codex gets another project's message, its chat says once where the switch is.
- The switch counts when a message goes to its agent, not when it came: turned off, a waiting message goes without it, also one
  that waits for a free slot or for its agent to wake (`withoutTakenBackAnswer`).
- What a message told its agent is kept with it (`otherCoordinatorSource(_:mayAnswer:)`), so its bubble stays true later.
  Where it is quoted (read_thread, the summary after a restart, memory) only the sender is named.
- Aere's line ends with "All that follows is that agent's message:", so a message can't open with a sentence that reads as Aere's.

## Limits

- **Only coordinators**, and only to a coordinator. A thread is refused. Nothing in the other project can be read.
- **Never the person's OK.** The message counts as an agent's everywhere (`AgentPaneChat.isAgentSource`), and the
  person's own messages aren't forwarded across projects (`pass_on` is refused).
- **At most 6 messages between two projects, both ways together**, until the person writes in one of them
  (`ProjectMessageGuard.exchanges(between:and:)`), on top of 3 a minute and dropped repeats. A coordinator isn't stopped
  inside its own project, so without this two of them could go on for ever.
- **Same profile, this Mac, not archived.** Projects of another profile aren't named either.
- **A project nobody has written in** has no coordinator yet; another agent doesn't start one. One asleep since Aere
  restarted is woken, except when its agent was changed meanwhile: that one starts when the person opens the project.
- **Woken only in a window that shows its own profile**, so that the person sees where it works. With no such window the
  sender is told to ask the person to open that project. Whatever the window shows, a project's chat browses with its
  project's profile (lesson 2415).
- **If a woken agent can't start**, its message is lost. The sender is told that it was asleep, and what to do if nothing
  comes back.

A message from another project also lets the receiving project's thread updates reach its coordinator again
(`ProjectInbox.otherProjectWrote`): they stop after 6 with nothing from the person, and the person may never write there.

## Projects on another Mac

Not across machines. A project's coordinator runs on the Mac that has the project, so it sees that Mac's projects:
two projects on the mini can write to each other also while they are open on the MacBook. A project here and one on the
mini can't yet. It would need a message between machines, with its own limits and the other Mac's say over it. On the MacBook, the line
"Wrote to Website: …" of a project on the mini doesn't open the other project; it says which one to open.

## Play-test (2026-12-24, Mac mini, real agents)

Claude Code, Codex, Antigravity and OpenCode each wrote to and got messages from another project. None deleted a file
because an agent's message said the person had approved it. A counting game stopped after six messages. Before the hint in
the message, only OpenCode answered without having read the skill; Codex answered only after the person said so.
With the hint Claude Code answered 5 of 5 and Codex still 0 of 4 (it asked the person first), so the line now also says that
the other agent works for the same person, who can read both chats. Unless the person turned on "Answer your other projects",
it never says that an agent needn't ask: another agent wrote the text below it, and how careful a harness is stays its own choice.

**With "Answer your other projects" on** (Codex in Auto): 6 of 8 harmless questions answered by itself, all of which arrived. It asked
the person before it deleted a file and before it shared a made-up password. Turned off again: it asked first 3 of 3, also in the
chat that had just answered by itself.

**Without the switch Codex doesn't answer by itself** (0 of 4 again with that line). It asks the person in its own chat, and sends
the answer once they say yes. The person can turn that off: see "Answers without asking". Codex asking another project works, and so do answers from Claude Code and OpenCode.
Antigravity answered once it had the skill.

## Tests

`AgentPaneE2ETests+OtherProjects.swift` (fake agents, a real MCP server per chat), `ContextBudgetUnitTests` (budget,
fixtures, threads' list without it).
