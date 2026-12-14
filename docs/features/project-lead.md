# The Lead, project tools and Hand to (Project Spaces, step 3)

> **Superseded (2026-12-14, Agents redesign PR 3).** Projects are no longer Spaces: they are labels of a profile,
> listed on every Space's Agents side, with any number of folders. Project Spaces were moved over once. See
> `agents-redesign.md`, "PR 3: Projects as labels". The rest of this page describes the old model.
>
> **Superseded again (2026-12-14, Agents redesign PR 4).** The Lead is now the project's **coordinator**: one
> continuous chat that is the project's page (no Lead row, no "Add a Lead"), with a threads panel beside it, cards for
> threads, reports, questions and plans, and more tools on both sides. See `agents-redesign.md`, "PR 4: Coordinator".

2026-12-13. Step 3 of direction B (step 1: `agent-chats-and-folders.md`, step 2: `project-spaces.md`). A project can
have one **Lead**: an ordinary agent chat that also gets Aere's project MCP tools and the "Aere projects" skill, so it
can split the work across threads. Any thread can be **handed to** another agent with an editable note.

Rules this follows (owner): Aere provides only UI, skill and MCP. The Lead is the harness exactly as in Terminal: no
injected prompt, no forced mode or permissions; Aere adds tools and a skill file, nothing else. No model names in code.

## What people see

- **Add a Lead…** under LEAD in the project section: a menu of the agents set up on this Mac. The Lead starts in the
  project folder (not a copy) and opens in the pane; a notice says it can start up to 6 threads and that only the
  person answers their questions. Its row (`aere.project.lead`) sits above the threads; one Lead per project.
- **Threads the Lead started** say "from the Lead · …" in the sidebar and don't take the screen when they start.
- **"From the Lead"** under a message the Lead sent (`aere.agentPane.messageFrom.<entry id>`); a hand-off's first
  message says "From <thread> (hand-off)".
- **Reports** from threads (and the Lead) land in **Needs you** as "Report: <thread> · <text>".
- **Hand to ▸ <agent>** in a thread's right-click menu: Aere writes a note (what the thread was asked, where it works,
  its latest answer), the person edits it in a sheet ("Hand Off" / "Cancel"), and the other agent starts with it as its
  first message, in the same folder or copy. The first hand-off in a project adds one line: "The note goes to <agent>,
  and so to its provider, like anything you send it." The original thread goes on until the person ends it, and its
  copy is kept while the new chat works in it.

## The tools (`ProjectMCPTools`, served by `AgentMCPServer` to pane chats of a project)

| Tool | Who | What |
| --- | --- | --- |
| `list_threads` | Lead | ids (t1, t2…), agent, name, state line, where each works, started by the Lead, latest report |
| `start_thread(agent, task, workplace?)` | Lead | starts a thread in the Lead's window without showing it; own copy in a git project unless `project_folder`; refuses past `ProjectSpaces.maxThreadsForLead` (6) |
| `message_thread(thread, text)` | Lead | `AgentPaneChat.deliver(_:from: "the Lead")`: now if ready, else queued (at most 5) |
| `read_thread(thread, last?)` | Lead | the last 1–40 entries, newest last, each ≤ 1,500 characters, ≤ 12,000 in all; says when it waits for the person |
| `report(text)` | Lead and threads | `ProjectSpaces.addReport`: the inbox and `list_threads` (no message is pushed into the Lead's chat, so nothing loops) |

- Offered in `tools/list` only to a pane chat whose session belongs to a project chat (`paneSessionID`); external MCP
  clients and ordinary chats never see them and get "Unknown tool".
- Limits by design: one level deep (threads have only `report`), the Lead can't answer permission questions (there is
  no tool for it), a thread id only resolves inside the caller's own project, messages and tasks ≤ 8,000 characters.
- Thread numbers are per project and never reused while Aere runs (`ProjectSpaces.nextThreadNumber`).

## The skill (`ProjectSkill`)

`SKILL.md` named `aere-projects`, written when a Lead is added to that agent's own skills folder: `~/.claude/skills/`,
`~/.agents/skills/` (Codex), `~/.gemini/skills/` (Antigravity); none for Copilot. Rewritten only when its text
changed. It holds no key and changes no setting.

## Tests

`AgentPaneE2ETests+ProjectLead.swift` (fake agents, a real `AgentMCPServer` per chat session): adding a Lead (menu,
skill written, row, one per project), every tool end to end, the "From the Lead" marker (light/dark snapshots
`project-lead-*`), threads limited to `report`, the thread limit, bad arguments, another project's Lead refused, a
thread's question left to the person with Lead messages queued (cap 5) and sent in order after the answer, Hand to
(note, edit, privacy line once, Cancel), and the skill file.
