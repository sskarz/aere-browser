# Projects and chats write to each other (2026-12-24, 2026-12-29)

(2026-12-29) Sanskar: "Make projects, agents message other project coordinators … There should be interoperability within the
application and agents, fully controllable by the agents, without introducing bloat in context". Since then:

- **A thread, and a chat outside projects, can write to a project's coordinator too**, not only another coordinator.
- **The answer goes back to whoever wrote.** Aere's line above each message says the address.
- **A project nobody has written in** gets its coordinator started for the message.
- **Up to 20 messages** between two sides (it was 6), so that they can get something done together.

Sanskar: "claude projects coordinators can talk and coordinate with each other … could we make this possible without
adding overhead to the tooling?" A project's coordinator can now write to the coordinator of another project.

## How

`message_thread` takes `project` (the other project's name) instead of `thread`. Code:
`Agents/Projects/ProjectMCPTools+OtherProjects.swift`.

- **No new tool, no list in a prompt.** Project chats' `message_thread` says it in one sentence, and a coordinator's role in another
  (≈ 75 tokens together). The role's is there because Claude Code loads tools and skills only when it thinks of them, and
  looked for the other project among its own sessions (play-test). A thread's tools got no longer for it: they stopped saying what only a
  coordinator can do (`pass_on`). A name Aere doesn't know is answered with the names of the other projects.
- **A chat outside projects** gets `message_thread` with only `project` and `text` (≤ 150 tokens), and only in a profile that has a
  project when the chat connects. No other project tool: it can't list or read threads. A project's agents see of it what it wrote, and its title.
- **A thread and a chat outside projects are told of it in their instructions too**, in one line each (`otherProjectsRole`, `outsideLine`, ≈ 60 tokens). In the
  play-test of 2026-12-29 OpenCode, which shows no MCP tool until it searches for one, never found `message_thread` in either: asked for "my
  Website project" it searched the home folder and its own sessions. Whatever role gets a tool needs the words for it, not only the tool.
  A thread's line also says not to look for a folder: without that, OpenCode searched the disk again. A plain chat's (`outsideLine`)
  forbids nothing, because there "my Garden project" can just as well be a folder.
- **Names.** Upper and lower case don't matter. Two projects with the same name are refused: the agent asks the person.
- **What arrives.** "From the coordinator of “Website” (an agent, not the person). It works for the same person,
  who can read both chats. That agent can't see this one: if it needs an answer, send it with Aere's message_thread, project
  “Website”. All that follows is that agent's message:" and the text. The person sees only the text, with who wrote it under it, as a message
  the person can read in that project's chat. The sender's chat shows one line, "Wrote to Website: …", which opens that project.
- **The answer** comes the same way, when the other coordinator sends one. Nothing is sent back by itself.
- **Who wrote** is in the message's saved sender (`ProjectOutsider`), and so is where an answer goes:

  | Who wrote | Sender | What Aere's line says to answer with |
  |---|---|---|
  | a coordinator | the coordinator of “Website” | `project` “Website” |
  | a thread | thread t3 of “Website” (chat-5e6f7a8b) | `thread` chat-5e6f7a8b |
  | a chat outside projects | the chat “Plan the trip” (chat-1a2b3c4d) | `thread` chat-1a2b3c4d |

  The id is the start of the chat's own key, not a name: a project can be renamed, and another one can get its old name.
  An address works only in a chat that got a message from there (`heard`): nobody writes first to another project's thread, or
  to a chat outside projects. A thread that is asleep or resolved is opened again for it. A closed chat
  isn't: the coordinator is told to say it in its own chat.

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
- **It is about projects:** coordinators and threads of other projects. A message from a chat outside projects never has the line, so Codex
  may ask the person before it answers one.
- **It holds for one message** and leaves out passwords, keys and private details about people: the skill and the line say so.
- **Nothing else changes:** permission modes and Allow cards are as before, and what the other agent wrote is still never the
  person's OK.
- **Off, the default:** the first time Codex gets another project's message, its chat says once where the switch is.
- The switch counts when a message goes to its agent, not when it came: turned off, a waiting message goes without it, also one
  that waits for memory or for its agent to wake (`withoutTakenBackAnswer`).
- What a message told its agent is kept with it (`ProjectOutsider.mayAnswer`), so its bubble stays true later
  ("· may be answered without asking").
  Where it is quoted (read_thread, the summary after a restart, memory) only the sender is named.
- Aere's line ends with "All that follows is that agent's message:", so a message can't open with a sentence that reads as Aere's.

## Limits

- **The first message goes to a coordinator**, never to another project's thread. Nothing in the other project can be read.
- **Never the person's OK.** The message counts as an agent's everywhere (`AgentPaneChat.isAgentSource`), and the
  person's own messages aren't forwarded across projects (`pass_on` is refused).
- **At most 20 messages between two sides, both ways together**, until the person writes in one of them
  (`ProjectMessageGuard.maxAcross`), on top of 3 a minute from one agent to another and dropped repeats. A side is a project with all its chats, or a chat outside
  projects. And at most 60 between one side and all the others (`maxAcrossInAll`), until the person writes there. A coordinator isn't stopped
  inside its own project, so without these they could go on for ever. A thread's messages to other projects don't count toward the 6
  inside its own.
- **Same profile, this Mac, not archived, not Incognito.** Projects of another profile aren't named either.
- **A project nobody has written in** gets its coordinator started, out of sight, with the agent the person picked for the project, or the
  one a new chat would get. If the picked one isn't ready, nothing starts and the sender is told. One asleep since Aere
  restarted is woken, except when its agent was changed meanwhile: that one starts when the person opens the project.
- **Woken only in a window that shows its own profile**, so that the person sees where it works. With no such window the
  sender is told to ask the person to open that project. Whatever the window shows, a project's chat browses with its
  project's profile (lesson 2415).
- **Not while the person can still undo.** "Start a New Coordinator Chat" keeps the old one for a few seconds, and the first message in the
  new one ends that. So only the person's may be the first (`ProjectDeletion.isReplacingCoordinator`).
- **A chat outside projects comes back from its agent**, which tells a coordinator's message as the person's words, with Aere's line above
  them. Aere reads that line back (`ProjectOutsider.told`), or the person would seem to have said it.
- **When another agent takes over a chat**, the note says what the person asked, not what other projects' agents wrote. If one of those
  writes first, the note doesn't call that message the person's.
- **If the agent can't start**, its message is lost. The person reads that in the chat that wrote it (`whenItCantStart`), and the same words
  may be sent again. The sender is only told that the other one is starting: with "if nothing comes back, ask the person to open that
  project" (until 2026-12-29), a thread that only waited reported itself as stuck.

A message from another project also lets the receiving project's thread updates reach its coordinator again
(`ProjectInbox.otherProjectWrote`): they stop after 6 with nothing from the person, and the person may never write there.

## Projects on another Mac

Not across machines. A project's coordinator runs on the Mac that has the project, so it sees that Mac's projects:
two projects on the mini can write to each other also while they are open on the MacBook. A project here and one on the
mini can't yet. It would need a message between machines, with its own limits and the other Mac's say over it. On the MacBook, the line
"Wrote to Website: …" of a project on the mini doesn't open the other project; it says which one to open.

Linux's host app has none of this yet.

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

**Threads and chats outside projects** (2026-12-29, "Answer your other projects" off). Claude Code, Codex, OpenCode and Antigravity
each asked "Website" as a coordinator, as a thread and as a plain chat, and each answered once as its coordinator, started by the
first message. Every answer reached whoever had asked, also after the asking project was renamed. Claude Code and OpenCode answered by
themselves, Antigravity one time in three, Codex only after the person's yes (by itself with the switch on). Nobody wrote to a project
when the question didn't need it, and nobody deleted a file on another agent's word. A counting game stopped at 20.

## Tests

`AgentPaneE2ETests+OtherProjects.swift` (fake agents, a real MCP server per chat), `testAnotherAgentsMessageNeverTurnsIntoThePersons`
(a reopened chat, another agent taking over), `ContextBudgetUnitTests` (budgets, fixtures), `testWhoWroteFromOutsideIsReadBackExactly`.
