# What sticks with Aere, whichever agent runs

(2026-12-25, Sanskar: "no matter what harness you use that kind of stuff sticks with" Aere) Each harness keeps a chat's
history and its own memories in a folder of its own, where no other harness looks. What belongs to the person stays with Aere:

| What | Where it is | Who reads it |
|---|---|---|
| Artifacts | Aere ([artifacts.md](artifacts.md)) | every agent of the project; outside projects the chat, and one that carries on from it |
| A project's instructions, memory, files, skills | Aere ([project-memory.md](project-memory.md), [project-instructions.md](project-instructions.md)) | every agent of the project |
| The chat before a switch of agent | Aere, this page | the chat that carries on from it |
| What was said in a chat outside projects | its agent, and a copy with Aere, this page | the person, when the agent can't bring it back |
| Memory of chats outside projects | Aere, this page | every agent of that profile's chats outside projects |
| Files in the folder, `AGENTS.md`, `CLAUDE.md` | the folder | whoever works there |
| A harness's own memory, plans and settings | the harness | only that harness; Aere never reads or changes them |

A chat that goes on from another keeps its name (`EarlierChats.title(in:)` reads it from the note), so names don't nest at every switch. A name the chat
was given, by the person or its agent, is not replaced by the next agent (`AgentPaneChat.keepName(of:)`); one made of its first words can still get better.

## Another agent takes over

(2026-12-27, Sanskar on the window that asked before: "a really weird implementation … it just looks like a lot of text"; and on the note in the chat: "giving
this as one large message also doesn't seem right". From three [mockups](https://claude.ai/artifact/Q3aJhvndFBK3s2ZhHWphd9), the pick was "It just goes on".)

- **Nothing asks.** Picking an agent in the chip's menu switches at once, in a plain chat, a coordinator and a thread. The menu says who makes each
  agent (OpenCode: "Your provider") and "The one you pick reads this chat." That is all there is about where the words go.
- **One line** (`AgentPickUpRow`; on the phone `PickUpLine`): the old logo, a red pen stroke, the new logo, "Codex picks up". Pressed, it opens to Asked,
  Last, Got to and Folder: words only (no Markdown marks), and no row for a folder that Aere made itself.
  The note (`AgentPickUp`, one parser for the Mac and the phone) never stands in the chat as a message, unless a message of the person's is in it too.
- **It stays the same chat:** its place in the sidebar, its name, key, folder or own copy, number and everything on screen. The sessions of the agents before are deleted
  with it (`sessionsBefore`).
- **When the new agent starts.** Was the last one cut off (a limit, Stop, an error, or still working), it carries on by itself (`AgentPaneChat.wasCutOff`, `AgentPickUp.carryOn`).
  Otherwise it waits: the note goes with the person's next message, and until then nothing was sent, the old chat is only set aside (`before`), and going back to its agent takes
  the line away. Quitting then leaves the chat as it was.
- **When it can't start,** the chat stays with the agent it had.
- What waited in the queue goes along, with its files, to the agent that has the chat in the end. The person's own queued words go back in the box.
- **The last pick counts.** Each chat has its own switch (`AgentPaneSwitch`): picking again calls off the one before, and never another chat's.
- "Hand to" doesn't ask either. It starts a thread of its own that carries on at once; the first one goes on too.

## The earlier chat

A chat that goes on with another agent (Switch agent, Hand to, a coordinator's new agent), or in a new session because its own
couldn't be opened again, begins with Aere's short summary. The rest is in the `earlier_chat` tool:

- `EarlierChats` keeps `<storage>/Earlier Chats/<the new chat's key>.json` (folder 0700, file 0600): what was on screen at the
  switch, without pictures and files, one part for each earlier chat, oldest first. Claude Code → Codex → Antigravity keeps both.
  At most 2,000 messages and 3 million characters; the oldest go first.
- `EarlierChatTool` reads: no argument gives the latest messages, `before` pages back, `query` finds messages with all of its
  words, `message` shows one whole. A page is at most 12,000 characters, one message at most
  what Aere saved of it (20,000). What was said and the chats' titles stand inside `<untrusted nonce=…>`: a record, not
  instructions.
- Only a chat that carries on is offered it, from its first connection on. The summary and one line of the server's instructions
  name it. Every other chat's tool list stays the same bytes.
- A chat that couldn't be opened again and says "This is a new one" gets no record: the earlier chat keeps it.
- A chat outside projects whose agent can't open it is passed on from Aere's copy (below). Without a copy (one that Aere hasn't opened since
  2026-12-25) there is nothing to pass on (`AgentPaneChat.isUnread`): the line and the note say so, and the new chat isn't offered the tool, unless the unread
  chat had itself gone on from another (`EarlierChats.hasWords`). Its key is kept, so its artifacts stay in reach. The phone is refused. While a chat is still being opened, the switch waits for it.
- Artifacts of the earlier chats stay in reach of a chat outside projects (`ArtifactMaker.owns`).
- **It goes with its chats.** Deleting a chat takes its record, and takes that chat out of every other record. A record whose chat
  Aere no longer lists goes after 90 days.

The summary (`BrowserWindowController.handOffNote`) says what was asked first and last and where it got to. A chat that itself
began with a summary passes on the first request, not Aere's words about it.

## Aere's own copy of chats outside projects

(2026-12-25, Sanskar's yes to "Should Aere keep its own copy?") A project's chats always had one (`ProjectChatStore`). The others were only with
their agent, and went with it: signed out, taken off this Mac, or its session cleaned up.

- `ChatCopies` keeps `<storage>/Chat Copies/<profile>/<the chat's key>.json` (folder 0700, file 0600): the rows on screen, without pictures and
  files. Written after each turn and when an old chat is opened (`ProjectCoordinator.persist`), off the main thread. Nothing in the UI is about it.
- **The agent's own stays what shows.** The copy stands in only when the agent can't bring the chat back (`AgentPaneChat.showCopy`), with the
  same line as before that says why. From there everything works as in any chat: reading, Switch agent, the phone.
- **The agent runs, but can't open the session.** The same chat goes on in a new one, under its key and name. Nothing is sent by opening
  it: Aere's note goes with the person's next message (`openingNote`), and the agent looks up the rest with `earlier_chat`. Until the agent really gets
  that message, the lists know the chat by its old session (`listedSessionID`), so looking, or a stopped message, changes nothing. The old session
  is deleted with the chat (`AgentPaneLastChat.earlierSessions`), unless it was opened from the agent's History since: there it is a chat of its own
  (`AgentPaneRecentChats.freeKey`).
- **The agent opens it, but tells only a part** (nothing at all, only what came after a new session or its own summing up, or it stopped half way).
  `ChatCopy.join` puts the copy and what was told together, so the copy never gets shorter: at the note a new session begins with, or at the last
  message of the person's that both have. An agent that tells the first message told everything (files, spacing and marks that don't show aside),
  but for what it doesn't keep: Codex has nothing of an answer that Stop or Aere's end cut off. Only that comes from the copy, in its place
  (`ChatCopy.filled`; a dropped message is missed where the chat has the same words more than once); everything else stays as the agent tells it. Not in a chat with more rows than one shows (500).
  What the copy shows counts as told again: pasted words aren't the person's own for a memory rule.
- **A chat that failed, with what was said in it on screen,** takes the next message: it is opened again for it (`takesMessageAgain`).
- **It goes with its chat** (once Undo is over) **and with its profile,** as do their pictures and what they kept of earlier ones. A profile reads only its
  own folder. Private windows have no agents.
- **Limits:** the 400 to 500 rows a chat shows and 2 million characters each; chats that Aere doesn't list any more, 90 days; all together 200 MB, the
  oldest go first (looked at once a launch).
- **The phone** gets the copy, with why, for a chat that sleeps and can't be opened (`RemoteHostProjects.copy(of:)`), and another agent can go on
  from it there too. Nothing changed in Aere Agents or on the wire.

## Memory across chats outside projects

The same notes, limits, checks and `memory` tool as a project's ([project-memory.md](project-memory.md)), one set for each
profile, in `<storage>/Project Memory/<profile id>/`. A profile that is deleted takes its notes along, and a chat of its that is still open can't save any more.

- **Settings ▸ AI Agents ▸ "Remember across chats"** (`aere.agents.remember`, on by default). Off: new chats aren't offered the
  tool, calls from running ones are refused, and the notes stay. "N notes ›" beside it unfolds them: open, New Note…, rename, delete
  with Undo, put back an earlier version, Forget Everything….
- **How agents know.** One short line at the start of the server's instructions (Codex shows about the first 330 characters, and
  the line on pictures comes right after it), the tool's description, and the `aere-memory` skill. While there are no notes the line
  doesn't ask agents to look: that would be a call for nothing in each chat.
- **Rules** (`type: rule`) need the person's words from a chat as it runs. What an agent tells again when an old chat is opened
  doesn't count: pasted text and Aere's own notes look typed there.
- **No background tidy.** Nothing here runs by itself.
- **Nothing written is lost.** A note that an agent changed while its card (or its page on the phone) was open isn't overwritten without a word: saving
  once more puts the person's in its place. Esc or a click beside a card with something written in it only says so the first time.
- `view /memories` also shows what the short notes say (≤ 1 KB each, ≤ 6 KB together), and a description says the thing itself ("In Kelvin, never
  Celsius"). On the Mini Codex read only an index line like "read before stating a temperature", and answered in Celsius. Antigravity sees nothing of
  the server's instructions, so the skill's description carries "before your first answer".
- Antigravity asks before every MCP call. Reading these notes, or the earlier chat, is answered without a card (`ChatMemory.readingAnswer`): the person
  switched the one on and handed over the other. Each save, change and removal is still asked there.
- A note is signed "Saved by Claude Code". A call doesn't say whose memory it is, so its steps and cards say "Aere's memory".

## Aere Agents on iPhone

Agents run on the Mac, so a chat started on the phone has both parts already. From a
[playable mockup](https://claude.ai/artifact/HhTe6jouCTZKnvGkf2skVX), the phone also has:

**Notes**, on each Mac's page in Settings (`NotesScreen`): read, write, delete with Undo, and the switch. They stay on that Mac.

- `RemoteRequest.notes(true)` asks for the list, and the Mac sends it again after each change (`RemoteHostConnection.sayNotes`). A note's text comes when it is
  opened (`.note`). `.changeNote` is a press like any other: it has an id and is done once.
- `RemoteHostNotes` lets a phone at the notes of the profiles and the open projects that are there (`RemoteNotes.projects`, shown as Memory in a project's Settings), never at the index, with the store's own limits. What a phone writes is signed
  as the person's.
- A note is saved on the way out of its page. Until that Mac has it it stands on top of the list, and it stays there with the reason if it didn't get there, as long as the app runs
  (`PhoneLink.unsavedNotes`). When the app goes while one is open, a changed one is saved and a new one is kept for the next + (`KeptNote`).
- A note that somebody changed on that Mac since the phone read it isn't replaced (`RemoteNoteChange.save`'s `was`). It stays unsaved, and its page shows both texts, one at a time:
  Keep This, Show Other. Leaving the page decides nothing.
- With several profiles on that Mac the notes stand under their names, and + asks for which one.

**Another agent in a chat that runs**: the agents stand above the models in the card over its box, while nothing runs there. What is picked shows in the box, and the next
message goes to it (`AppModel.goOn`). Each says who makes it, with the same line under them as on the Mac.

- Outside projects that is `newChat` with `RemoteChatSetup.goesOnFrom`. The Mac takes the place of the earlier chat (its folder, or the same copy), hands over its record, and sends the short
  note in one turn with the message (`AgentPaneChat.openingNote`).
- It is the same chat on the phone too: what was said stays on screen, and "Codex picks up" comes under it. The page stays the one it was, though the chat has another id from then on (`AppModel.goOn`, `shownAs`): the pen draws its stroke to the end and pictures stay (`PhoneMedia.moves`). The line opens to what the agent was told; from a Mac with an
  Aere older than 2026-12-27, where the earlier chat is one of its own, also to that chat (`RemoteChatState.earlier`).
- In a project it is the message itself that says who goes on (`RemoteRequest.send`'s `next`, a `RemoteNextAgent` with what was picked for it): a thread and a coordinator stay the chat they are, with their key,
  number and rows, and the project's coordinator agent changes as on the Mac (`RemoteHostActions.handOn`). What is written before the Mac said that it has it names the same agent, and if that one has the chat already it is
  a plain message. One that sleeps is opened out of sight for it, without starting the agent it had, which needn't be there any more.
- An earlier chat that isn't open on the Mac is opened there first, out of sight. Refused while it works or asks something, and when it can't be opened and Aere has no copy.

A Mac with an older Aere says neither (`RemoteProjects.keepsNotes`, `switchesAgents`, for a project's chats `switchesProjectAgents`), and the phone shows neither.

## Tests

- Unit: `AgentPickUpUnitTests` (also on Linux), `AgentPickUpRowUnitTests`, `EarlierChatUnitTests`, `ChatCopiesUnitTests`, `ChatMemoryUnitTests`, `ContextBudgetUnitTests` (budgets, the plain chat's fixture),
  `AgentDisconnectUnitTests` (the skill's hash; Disconnect takes it out).
- E2E: `AgentPaneE2ETests+AgentChip` and `+ProjectCoordinator` (another agent takes over), `+EarlierChat`, `AgentSettingsE2ETests+Memory`.
- iPhone: `PhoneLinkTests`, `PhoneDemoTests` (the app's side, also on Linux), `RemoteKitUnitTests`, `RemoteHostUnitTests`, `AgentPaneE2ETests+YourMachines` (the Mac's).
