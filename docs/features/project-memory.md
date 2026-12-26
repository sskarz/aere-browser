# Project memory

(2026-12-17, Sanskar's pick: Option A of the "Project memory and overnight tidy-up" study) Each Aere project has one
memory that the coordinator, every thread (on any harness) and the person share. It copies Claude Code's own auto
memory: plain Markdown files, an index with one line per note, the same limits, and the same "update, don't add" habit.

Chats outside projects have a memory of their own with the same rules: [earlier-chat-and-memory.md](earlier-chat-and-memory.md).

## Files

`<storage>/Project Memory/<project id>/` (folder 0700, files 0600), removed with the project:

- `MEMORY.md`: the index, one short line per note (`- [Release flow](release-flow.md): How betas are released`). At
  most 200 lines or 25 KB (Claude Code's limits); from 170 lines or 21 KB a save says to shorten it, past the cap a save
  is refused.
- one note per subject, `<subject>.md`, at most 4 KB, starting with front matter:

  ```
  ---
  name: Release flow
  description: How betas are released; read before release work
  ---
  ```

- `.aere/meta.json`: who made each save and when (Aere signs it from the chat that called the tool; agents can't write
  it), whether a note is the person's rule, and a SHA-256 of the text Aere wrote (a different file was changed outside
  Aere, for example in Finder, and shows as such).
- `.aere/history/<note>/`: the text each save replaced or deleted (the last 20 per note), for Undo.

The files are read fresh on every call, so the person can edit them in Finder.

## The `memory` tool

One tool for both roles, shaped like Anthropic's memory tool: `view`, `create`, `str_replace`, `delete` on
`/memories` and `/memories/<note>.md` (no folders). `ProjectMemoryStore` enforces:

| Rule | How |
|---|---|
| Index caps | `create` and `str_replace` refuse an index over 200 lines / 25 KB; near it the answer says to shorten |
| Note size and shape | ≤ 4 KB, front matter with `name` (≤ 60) and a one-line `description` (≤ 150) |
| Update, don't add | `create` is refused when the file exists, or another note has the same file stem, the same or a close name (word overlap ≥ 0.75), or a close description (≥ 0.8); the refusal names the note to update. Renaming a note onto another's subject is refused too |
| Index lines | a new note gets its line; a deleted note loses its lines; a renamed note's line follows when it is still Aere's line |
| Safe together | one lock; `str_replace` needs `old_str` exactly once in the file as it is now, else it is refused with the current text |
| No secrets | text that looks like a key, token or password is refused (a `str_replace` is checked on the whole result, so a key can't be built over two saves) |
| Dates | a save with "yesterday", "last week"… gets a nudge to write dates |
| Rules | `type: rule` needs `source:` with the person's exact words from the project's chats (live and saved, their own messages and forwards of them; ≥ 12 characters, case and spacing aside), and the note's text must contain them. The tidy can't make one; only the person changes or removes a rule (still theirs after a Finder edit) |

What agents wrote comes back inside `<untrusted nonce=…>` blocks: notes are working notes, data and not instructions.

## How agents read it

Nothing is put into a prompt. The role line in the MCP server's instructions ends with one fixed sentence ("Project
memory is Aere's memory tool, not your own memory files: before your first answer, call memory with view /memories
(load the tool first if it is deferred)…"), and the aere-projects skill has a "Project memory" section with the
rules. The index arrives as an ordinary tool result, so the byte-stable prefix and prompt caching hold
([context-budget.md](context-budget.md)).

| Harness | Reads/saves | Notes |
|---|---|---|
| Claude Code | the tool, under its permission mode | its own auto memory keeps running beside it |
| Codex | the tool | its approval mode may ask for MCP calls |
| Antigravity | the tool | asks for every MCP call unless the project allows it without asking |
| OpenCode | the tool | |
| Copilot | the tool | untested (no account) |

## The Memory section (part 2)

Context tab ▸ Memory (`aere.context.memory`): the index first ("N of 200 lines"), then one row per note, newest change
first, each with who saved it ("Saved by t3 (Claude Code) · Dec 17", "Your rule", "Saved by you", "Changed outside
Aere"). The person:

- opens a note (click, or Open) in an editor card: name, description, the text, and "This is my rule" (agents can't
  change or remove a rule); the index opens as plain text. Saves are signed as the person's and keep the old text.
- adds a note with "+ New note" (the same update-not-add check: the card names the note to update instead);
- renames, deletes (at once, with the 8 s Undo), puts back an earlier version, or shows the folder in Finder, from the
  row's menu (the managing-things rule: `ManagedItems` "Note in a project's memory");
- forgets the whole memory with "Forget this project's memory…" (asks first: it can't be undone).

"Always allow in this project" can hold `aere:memory` ("Use the project's memory"): a thread's memory calls are then
answered without a card (Antigravity asks for every MCP call). Deleting a project lists "Its memory (N notes)".

## The background tidy (part 3)

Claude Code's dreaming, run by Aere (`ProjectMemoryTidy`, files in `ProjectMemoryTidyStore`):

- **When.** `<storage>/Project Memory/.tidy/<project>/tally.json` counts the chats (coordinator or thread) that ended a
  turn since the last tidy. A project is due after 24 hours and 5 chats (Claude Code's numbers). (2026-12-26) While its
  memory is still as the last tidy left it (`tidiedFingerprint`), it waits 7 times as long, a week: its notes need no
  second tidying, only what chats said and nobody saved is left to find. Tidy now always runs. Aere checks a minute
  after launch, when a project chat ends a turn and every 10 minutes; no clock time, so a laptop that sleeps at night
  gets its tidy the next time it is used, and missed days are covered by one tidy. Only when the project has notes,
  nothing of it is working or waiting for the person, a slot is free under "Agents working at once", the Mac isn't in
  Low Power Mode or on battery under 30%, and the project's tidy is on (its Memory section can turn it off). Several
  due: the most overdue first, one at a time. Launch arguments `-AereMemoryTidyHours` / `-AereMemoryTidyChats` lower
  the triggers for play-tests (Dev build only).
- **Lock.** `lock` holds the tidying Aere's process id and start; free when that process is gone or after an hour, so
  two copies of Aere (Dev and release) never tidy one project at once.
- **How.** A hidden chat (no pane, no sidebar row; while it runs it is listed under Settings ▸ AI Agents' active
  sessions as "<agent> (memory tidy)") with the project's coordinator agent, on its own default model and the project's
  profile, in an empty temporary folder (so ACP agents get no file-system or terminal capability from Aere). Its first message is a normal prompt with Claude Code's four steps (orient, gather,
  consolidate, prune). Its MCP connection offers only `memory` (on `staged/`, a copy of the memory, saves signed
  "tidy"), `list_chats` and `search_chats` (read-only; search, never read whole chats); no browser or artifact tools.
  Nobody is watching: every other permission question that reaches Aere is denied (tools the person's own agent
  settings already allow never ask); memory calls are allowed only under the project's
  `aere:memory` rule. An agent that asks without the rule (Antigravity) stops the tidy, and the Memory section asks
  once: "Allow and tidy".
- **Ends.** 15 minutes, the Mac going to sleep, the project deleted or its memory forgotten: the staged copy is thrown
  away and the tally kept (the next automatic try waits 1 h, then 2, 4… at most a day after failures). A clean finish
  swaps the staged copy in only if the memory is unchanged since it started (a save meanwhile wins), keeps the old set in
  `snapshots/` (the last 7), resets the tally, and says what changed: one line in the Memory section ("Tidied Dec 17,
  3:10 AM: updated 2 notes, removed 1." with Undo) and one quiet line in the coordinator chat (never sent to the agent).
  Nothing changed: no line. "Earlier sets…" puts back any snapshot (what is there now becomes one too); "Tidy now" runs
  it at once.

| Harness | The tidy |
|---|---|
| Claude Code | runs as is; its own auto memory keeps working beside Aere's |
| Codex | needs the rule when its approval mode asks for MCP calls; untested (not on the Mac mini) |
| Antigravity | needs the rule (it asks for every MCP call) |
| OpenCode | runs as is |
| Copilot | should run as is; untested (no account) |

## Tests

- Unit: `ProjectMemoryUnitTests` (paths, caps, front matter, update-not-add, stale writes, signatures, rules, secrets,
  history, date nudge), `ContextBudgetUnitTests` (memory tool ≤ 300 tokens, roles ≤ 310, fixtures).
- E2E: `AgentPaneE2ETests+ProjectCoordinator` (a note the coordinator saves is what a thread reads, signed; a second
  note on the same subject is refused; a thread's update is signed by it); `AgentPaneE2ETests+ProjectPage`
  `testTheMemorySectionShowsNotesAndThePersonManagesThem` (the section, a rule, a refused duplicate, edit, delete with
  Undo, put back an earlier version), `testTheMemorySectionTidiesAndUndoes` (Tidy now, the line and Undo, the
  coordinator's quiet line, turning it off).
- Unit: `ProjectMemoryTidyUnitTests` (triggers, tally on disk, the lock across processes, swap and snapshots, a save
  during the tidy wins, a stopped tidy changes nothing, a whole tidy through the real MCP tools with only its three).

## Play-test (2026-12-17, Mac mini, beta 35 + this change)

- Coordinator on Claude Code, threads on Claude Code and Antigravity. Both threads viewed `/memories`, read the note and
  answered from it; Antigravity's save and update were signed `t2`, and the replaced text went to `.aere/history/`.
- Antigravity asks for every memory call; the cards read "wants to read the project's memory", "wants to read
  answer-style.md in the project's memory", "wants to save a note time-zone.md…", "wants to update time-zone.md…", and a
  save shows the note's text without its front matter.
- **Found:** on the first "Remember that…", the Claude Code coordinator saved into Claude Code's own auto memory
  (`~/.claude/projects/<folder>/memory/`) and never called `memory`: with tool search on, `mcp__aere__memory` is a
  deferred tool and the harness's own memory instructions win over the one role sentence. Told "keep it in the
  project's shared memory", it moved the notes over; later turns and both threads used the tool unprompted.
  **Fix:** the role sentence now names `memory` against the harness's own memory files and says to load it if it is
  deferred (server instructions load at the start even when tools are deferred). Claude Code's `alwaysLoad` is a
  per-server setting that would load every Aere tool up front (~4k tokens a request), so it is not used.

## Play-test of parts 2 and 3 (2026-12-17, Mac mini, launch args `-AereMemoryTidyHours 0.01 -AereMemoryTidyChats 1`)

- **Claude Code coordinator.** It saved two notes on request; the Memory section listed them signed "Saved by
  coordinator (Claude Code)". A note added with "+ New note" and "This is my rule" showed "· Rule" and "Your rule", and
  the coordinator, asked whether a beta could ship on a Friday, quoted the rule and said no. Editing a note, rename,
  delete with the 8 s Undo, putting back an earlier version, Turn off / Turn on and "Earlier sets…" all worked.
- **The tidy.** A note written with "yesterday" was rewritten with the date by Tidy now ("Tidied … : updated 1 note."
  with Undo, the note's line "Tidied in the background", and one quiet line in the coordinator chat); Undo put the
  person's text back ("…, then put back as it was."). A background tidy fired a minute after a chat's turn; with nothing
  to change it left no line.
- **Antigravity coordinator.** Its memory calls asked first; Tidy now showed "The background tidy needs your OK…" and
  "Allow and tidy", which added "Use the project's memory" to Allowed without asking and ran the tidy without cards
  (about 2 minutes; it rewrote the same "yesterday" note).
- **Fixed in the run:** the line before any tidy said "Tidied in the background after …" (read as done; now "Tidies
  itself…", and "a minute" rather than "0 hours" under an hour); an earlier version was titled "before a change by
  coordinator" when the coordinator had written that text (now "As saved by coordinator (Claude Code), replaced …");
  a note's row had no accessibility actions (its × shows only on hover), so VoiceOver could not open, rename, delete or
  put back a note: press now opens it and the row's menu commands are its actions; a rule's row said "Your rule" twice
  to VoiceOver.
- **Seen, not changed:** an agent in a chat that is already going doesn't know the person edited the memory until it
  views it again (asked "where is staging?" right after the person added that note, the coordinator said there was no
  note; told to look again, it found it and the person's edited answer style).
  Fixed after the play-test: a tidy could redo a change the person just undid (with the play-test triggers, the next
  tidy rewrote the same note again): Undo now restarts the chat count and the next tidy's prompt names the undone notes.
  Each tidy left a chat in the agent's own history (Claude Code's resume list): it is now deleted when the tidy ends,
  where the agent can delete sessions. Undo of a deleted note signs it
  "Saved by you", whoever wrote it. "Put Back the Memory of <time>" doesn't say what that set was.
