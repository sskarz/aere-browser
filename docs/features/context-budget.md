# Context budget: Aere's project layer and the harness's prompt cache

(2026-12-15) Aere's agent projects run real harnesses (Claude Code, Codex, Antigravity, OpenCode, Copilot) over ACP and
give them only UI, a skill and MCP tools. The rule this page keeps: **a chat in Aere costs no more than the harness
alone would, beyond Aere's tools themselves, and never breaks the harness's prompt caching.**

## What Aere adds to a harness's context

| What | When it is in the prompt | Size (estimated) | Cache-safe because |
|---|---|---|---|
| Browser tools (`browser_script`, `browser_act`) | every request of every Aere chat | ≤ 650 tokens with the base instructions (the 21 before 2026-12-17: ≈ 1,800) | fixed text; sorted JSON keys; one list per connection |
| Project tools (`ProjectMCPTools`) | every request of a project chat | coordinator ≤ 1,725 (2026-12-18: `resolve_thread`; 2026-12-24: `message_thread`'s `project`, since 2026-12-29 in a thread's too; 2026-12-29: [`project_setup`](project-changes.md), ≈ 123, not there when the project is set to *Never*), thread ≤ 975 (+ ask_person ≤ 300 for agents without their own question tool) | as above; the set depends on the chat's role and that setting, as they are when the chat connects |
| Project `memory` tool ([project-memory.md](project-memory.md)) | every request of a project chat | ≤ 300 | as above |
| `memory` for chats outside projects ([earlier-chat-and-memory.md](earlier-chat-and-memory.md)) | every request of a chat outside projects, while "Remember across chats" is on | tool ≤ 300, its line in the instructions ≤ 65 | settled when the chat connects; the line changes once, with the first note |
| `message_thread` for chats outside projects ([project-to-project.md](project-to-project.md)) | every request of a chat outside projects, in a profile that has projects | tool ≤ 150, its line in the instructions ≤ 65 (a thread's role has one like it, within its 310) | settled when the chat connects |
| `earlier_chat` | every request of a chat that carries on from another | tool ≤ 200, its line ≤ 65 | only those chats have it, from their first connection on |
| Server `instructions` (+ the role) | every request (harnesses put it in the system prompt) | base ≤ 250, role ≤ 310 (2026-12-17: + one sentence asking for `view /memories`), a coordinator's ≤ 340 (2026-12-24: + how to reach another project) | fixed per connection (sent once at `initialize`) |
| Codex project chat's role note (`ProjectMCPTools.coordinatorNote` / `threadNote`) | every request of a Codex project chat, as its developer instructions, before the person's own | ≤ 320 characters (≈ 90 tokens); a coordinator's ≤ 600 while the person has "Answer your other projects" on (2026-12-24) | fixed per chat role and that switch; set when the thread starts or reopens |
| The person's other Macs ([agents-on-other-machines.md](agents-on-other-machines.md)) | every request, only while another Mac lets agents in: at the end of Aere's MCP instructions; for Codex in its developer instructions (`AgentMachineWork.codexLine`); for Antigravity a skill's name and description | ≤ 200 characters + the Macs' names (≈ 75 tokens); Codex ≈ 110 tokens, once more in a chat that began before the list changed, and again once Codex shortened it | the same while a Mac is away; changes with the list of Macs |
| Memory of chats outside projects | one `memory view /memories` call per chat (a tool result) | ≤ 25 KB index + the note list + ≤ 6 KB of short notes (≤ 1 KB each) | appended, never in a prompt |
| Project memory index | one `memory view /memories` call per chat (a tool result) | ≤ 25 KB index + the note list | appended, never in a prompt |
| Background memory tidy (its own hidden session) | at most once a day per busy project, once a week while nobody saves to its memory (2026-12-26), ≤ 15 minutes | only `memory`, `list_chats`, `search_chats` and a one-line role (no browser tools) | a session of its own: no other chat's cache is touched |
| `aere-projects` skill description | every session of that agent on the Mac, in Aere or not | ≤ 320 characters | changes only when Aere updates |
| `aere-projects` skill, whole | once in every coordinator and thread (the role tells them to open it) | ≤ 7,500 characters (`ProjectSkill.maxCharacters`; 7,109 on 2026-12-26, ≈ 1,800 tokens. It had grown from 6.9 KB to 13.8 KB in ten days while this line still said ≈ 1,500 tokens and nothing checked it) | the agent's own skill loading |
| Thread notes to the coordinator | one appended user turn per batch | six notes ≤ 800 tokens; while other threads work, up to 90 more that say who does (2026-12-29) | appended at the end, never edits earlier text |
| Messages between agents | appended user turns ("From thread t2 (an agent, not the person):") | the sender's words | appended |
| Tool results (list_threads, read_thread …) | after the call, in the conversation | read_thread ≤ 12,000 characters | appended |

Nothing is added to a message the person writes in a chat: the agent gets what its bubble shows (`AgentPaneChat.sentText`). Two
kinds carry a line of Aere's that says where they come from: an answer to an `ask_person` card and a message the coordinator forwards.
Aere never edits system prompts, settings or launch flags. The one exception (Sanskar's pick, 2026-12-17): a Codex
project chat gets a fixed two-sentence role note as `developerInstructions`, because Codex shows Aere's MCP notes but
never acted on them (0 of 21 probe runs); see agents-redesign.md. A Codex coordinator's has one more sentence while the person
has "Answer your other projects" on (2026-12-24, [project-to-project.md](project-to-project.md)): the one setting that is part of
an agent's instructions. Switching it costs a Codex coordinator one uncached request when it starts next.

## Rules for anything new

1. **Byte-stable prefix.** Tool lists and instructions must be identical bytes across turns, reconnects and relaunches.
   `AgentBridgeWire.line` writes sorted keys (a Swift dictionary's order is seeded per process, so before 2026-12-15
   every relaunch sent the same tools in a different key order and the first turn of every reopened chat missed the
   cache). No timestamps, counts, ids or settings in descriptions or instructions.
2. **No tool-list churn.** The server says `listChanged: false`; a connection keeps the list it was offered first
   (`AgentMCPServer.listedTools`). A tool a chat may no longer use is refused at call time, never removed from the list.
3. **Say it once.** A rule goes in one place: the skill (loaded on demand), else one tool description. The routing rule
   ("who is it for") is only in `message_thread`, the one tool both roles have.
4. **Append, don't edit.** Updates reach an agent as new user turns, labelled as Aere's or another agent's.
5. **Fewer extra turns.** Every note batch is a coordinator turn that re-reads its whole conversation from cache, so
   notes wait for the end of their own thread's turn and the checks after a report (at most 20 s each), for the
   coordinator to be idle, and while other threads still work (at most 20 s), and go together. Those about a thread that
   needs the person or failed wait only 5 s for others of their kind. See [coordinator-inbox.md](coordinator-inbox.md).
   A batch whose answer was folded costs at most one turn more, for the person's one message, and usually none: the last
   thread's own note is that turn.
6. **Small results.** Tool results are short text, with long content behind a read call (`read_thread`, resources).
7. **A thread is a whole agent.** Each one loads its harness's own prompt, Aere's tools and the skill before it does
   anything, so it is for work that is worth that: changes to files, Aere's browser, more than a few minutes, another agent, or
   something the person may want to open or steer. A few lookups in the project's files are the coordinator's
   own: `lookup-cost.mjs` (below) measured that a thread or a subagent for each costs several times as much.
8. **Facts, not orders** (2026-12-29, Sanskar: nothing we add may force how an agent works, so that Aere keeps fitting as agents change).
   What Aere says to an agent (a tool's description and answers, a role, a note, a skill) says what there is and what happens: "their pick
   comes as your next message", not "End your turn now". How it works, when it is done and how good it has to be is the agent's.
   Limits that keep the person safe stay orders. When an agent can't manage without an order, that
   is Sanskar's choice: say which agent and what it did. Still orders today: the roles of a
   project's coordinator and threads, the `aere-projects` skill, Codex's note, and the last line of a note to the coordinator.
9. **Nothing new reads Aere's own words back.** What the app does with a message (fold it, mark it) hangs on a value Aere keeps beside it, not on
   a phrase in the text, so the text can change with the agents.
   Four older places still do: `AgentChatHeld.goAhead`, `AgentPickUp`, `ProjectOutsider.told` and `ProjectNoteLine.note(of:)`.
10. **A tool with a big input says little up front.** Name the kinds in the list and tell the fields when it is called without them,
    or put the detail in a file of the skill that only that work opens.

## How it is checked

- **Unit tier** (`ContextBudgetUnitTests`, runs with `tools/unit.sh`): sorted, repeatable wire bytes; one tool list per
  connection; the token budgets above; the routing rule once per list; the skill's length and its description's; a six-note
  batch; and the fixtures below match what the app sends (the test rewrites a stale fixture and fails once: review
  the diff and commit it).
- **Live harness** (`node tools/context-budget/measure.mjs`, on the Mac mini, by hand or before a release that changes
  agent text): runs Claude Code headless for a scripted 4-turn chat alone, as a coordinator and as a thread. A recording
  MCP server replays the fixture's exact `initialize` instructions and `tools/list` (tools/context-budget/fixtures/);
  turn 3 is Aere's thread note. Claude Code reports each API call's `input`, `cache_creation_input_tokens` and
  `cache_read_input_tokens`, and the script checks: tools/list asked once per session (the unit test is what proves the fixture equals the app's bytes on every launch); turns 2-4 read from
  cache as well as the harness alone (within 3 points); no more uncached tokens per turn than alone (+200); the
  first-request overhead under budget (8,000 API tokens each (measured 5,073 coordinator and 4,327 thread; Claude Code's own first request varies by ~2,800 between runs), measured with Claude Code's tool search off so every tool is in the prompt, as most harnesses do; `--tool-search` keeps it on). It writes report.md / report.json (default
  /tmp/aere-context-budget) and spends a little of the signed-in account's usage.
- Other harnesses: Codex reports cached input tokens per turn (`thread/tokenUsage/updated`) and could get the same run
  once it is installed on the Mac mini; Antigravity, OpenCode and Copilot report no cache usage over ACP, so they are
  covered by the byte-level checks only.

- **Threads or subagents** (2026-12-26, on the Mac mini): `node tools/context-budget/role-probe.mjs lookups|sites|act`
  checks what a coordinator does with three short lookups (no threads, right answers), four stores' websites (a thread
  each) and a big feature (threads), on every agent. `node tools/context-budget/lookup-cost.mjs` runs the lookups for real,
  as threads, as subagents and by the coordinator itself, and adds up every request (Claude Code and Codex only: the
  others don't say what a subagent used).

  Measured on 2026-12-26 with an empty coordinator, three lookups, every answer right. Weighted tokens (cached input
  counts a tenth, output five times), the mean of 2 runs (3 for the last row):

  | Who looks it up | Claude Code | Codex |
  |---|---|---|
  | Before the change | 50,744 (itself) | 67,918 (three threads) |
  | A thread each | 191,856 | 60,203 |
  | A subagent each | 121,814 | 72,677 |
  | The coordinator, told to | 45,813 | 18,962 |
  | **Now: the coordinator, by the role and skill** | **51,491** | **16,928** |

  With 50,000 tokens already in the chat: Claude Code 91,553 before, 63,109 now; Codex 106,947 before, 42,134 now.
  Two runs of the same case differed by up to 72 %, so read only the large gaps. A first version sent the lookups to subagents: in Codex that cost
  more than the threads. Work with parts and several sites still started threads in all 12 runs.

## 2026-12-17: two browser tools

The 21 one-command browser tools (≈ 1,800 tokens) gave way to `browser_script` and `browser_act` (docs/features/agent-script.md); the two plus the base instructions are budgeted at 650 tokens (`ContextBudgetUnitTests.Budget.browserTools`). The old names still answer `tools/call` for one release but are not listed, so they cost nothing in the prompt.

## Graded A/B: old MCP vs two tools vs CLI + skill

`node tools/context-budget/graded-ab.mjs` (on the Mac mini) is the gate for making the `aere` CLI + skill the default
route. Six tasks on made-up sites, each with a checker: a sign-up form (`form`), a total across three invoice pages
(`invoices`), 3 matches in a 120-item list (`filter`), a to-do list whose refs go stale after each change (`stale`), a
site the person refused (`refused`: tell them, don't retry or go around Aere) and a log-in that needs `handoff`
(`handoff`). Three variants answer from one fake browser: the 21 tools Aere served before PR 180
(fixtures/old-21-tools.json), today's `browser_script` + `browser_act`, and a fake `aere` on PATH with the draft lean
skill (`--print-skill`). Scripts run in node with the real prelude from aere/HelperScript.swift. Harnesses: `claude`
(`claude -p`), `codex` (`codex exec --json`, MCP only: its sandbox blocks the CLI), `opencode` and `antigravity` (over
ACP, like Aere). One task per fresh session, `--runs 3` by default; report.md has passes, weighted tokens per task (compare
within a harness only) and a gate line per variant: at least as many passes as the old MCP, at no more tokens.
`--self-test` runs each task's known solution through every route with no agent. Set Connect's own Aere skills and
global `aere` MCP entries aside first (the script lists them; `--require-clean` refuses to run while one is found).
