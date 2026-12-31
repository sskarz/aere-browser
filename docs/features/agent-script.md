# `aere script`: several browser steps in one call

Step 1 of the lean agent tools plan (2026-12-17, build plan "Aere's agent tools, Ardia-style"). An agent writes a short JavaScript script; the `aere` helper runs it and only what the script prints or returns comes back. A task that took five tool calls (navigate, read, click, read, check) can be one, and the page text the script reads but doesn't print never enters the agent's context.

```sh
aere script - <<'JS'
aere.navigate("https://example.com/login");
aere.fill({t2: "me@example.com"});
const after = aere.click("b7");
return after.split("\n")[0];
JS
```

## How it works

- **Where it runs:** in the helper process, with JavaScriptCore (`aere/HelperScript.swift`). The script has no page access of its own: the only way out is the `aere` object, whose calls are the command-line words (`aere.click("b7")` = `aere click b7`). A call becomes one line `{"argv":[…],"files":{…}}` on the socket and Aere answers it exactly like `aere <command>` (`AgentBridgeCLI.run`), so safety, consent, grants and the audit log are unchanged.
- **One connection per script** (wire mode `"script"`, `AgentBridgeServer`): calls run one at a time, in order. With a Connect key they use that key's command-line session (the same one `aere <command>` uses). Without a key the script gets a session of its own (`cli-script:<uuid>`): one consent card for the whole script (named "<program> (aere script)", so the user can tell it covers more than one command), closed when the script ends, also when the helper is killed while a call runs. Its agent tabs stay in the Agents window as ordinary tabs, as with a key-less `aere navigate` (only Agent pane chat pages close with their session). Chat keys stay MCP-only for now.
- **The helper connects at the first call**, so a script that never calls `aere` needs no Aere.
- **Calls are synchronous** (each blocks until Aere answers), so `await` is optional; awaiting a plain value works. There are no timers.

## The `aere` object

`navigate`/`goto`, `read`, `rows`, `find`, `click`, `type`, `fill`, `select`, `key`, `scroll`, `wait`, `tabs`, `screenshot`, `console`, `network`, `inspect`, `run`, `batch`, `browser`, `page`, `history`, `handoff`, `close`. Positional arguments as on the command line; a last plain object is the options (`{tab: "t1"}`, `{submit: true}`, `{mode: "text"}`, `{amount: 2}`, `{timeout: 5}`, `{out: "shot.png"}`, `{json: true}`; camelCase becomes `--kebab-case`). `fill` takes `{ref: value}`; `run` takes the code; `batch` takes the steps array.

Each call returns the command's text (`{json: true}`: the parsed JSON), without fences. (2026-12-23) `read` returns the whole page, nothing folded, cut or told as changes; printed as it is, it comes out in its short form. `rows` returns an array of objects. See "What a script reads" in [agent-reach.md](agent-reach.md). A failed call throws an `Error` with `.exitCode` (1 tool error, 2 not allowed, 3 Aere unreachable, 64 usage) and `.code` (`staleRef`, `notAllowed`, …); a usage error's message is just its first line.

(2026-12-22) Also: `aere.hover`, `aere.drag(ref, ontoRef, {before: true})`, `aere.act(name, args)`, `sleep(ms)` and `setTimeout` (both wait right there: there is no event loop), command-line options as words, and an element's name where a ref goes. See [agent-reach.md](agent-reach.md).

## Output and exit codes

- `print(...)` / `console.log(...)` lines, then the returned value (strings as they are, anything else as JSON), at most 20,000 characters (the rest is cut with a note). All of it goes to stdout inside one `<untrusted nonce="…">` fence, since it carries page text.
- Exit 0 when the script finished. An uncaught error: `Script failed at line N: <message>` on stderr, exit = the error's `.exitCode` (default 1); what was printed before still comes back. Syntax errors name the line. An error the script threw itself (not one an `aere` call threw) may carry page text, so its message is fenced too (`Script failed at line N:` then the fence).
- Aere ending the connection mid-script (Agents turned off, a protocol error) fails the running call and every later one with exit 3, or 2 for `notAllowed` / `agentsOff` error lines. A call larger than 8 MiB once encoded is refused in the helper (exit 64) before it is sent.
- `--timeout S` (default 90, at most 600): the script is stopped, `Script stopped after S s (--timeout).`, exit 1. (2026-12-18, card waits) Time a call spends waiting on the person doesn't count: while one of the caller's cards is queued or on screen (a site card about a page of its session, which holds the call, not a download's or a pop-up's; the consent card of an unverified caller; `AgentUserWait` keeps the waits per session and per client), Aere sends `{"waiting": true|false, "userWait": s}` lines before the call's answer (only to a helper whose hello says `"cardWaits": true`: an older helper would read one as its answer; one is sent at once when a card is already up as the call starts), and the answer carries the call's `userWait` seconds. The helper (`ScriptDeadline`) pushes the limit out by that much and never stops a script while a card is up, up to 600 s of card time (a hard cap, so a stuck call can't keep a script forever). The message then says how much was left out: `Script stopped after 2 s (--timeout, not counting 40 s waiting on Aere's cards).`
- `aere script` without a script, or an unknown option: usage, exit 64.

## Over MCP: two tools (PR 2)

`tools/list` now offers two browser tools, like Ardia's MCP (`AgentMCPTools.definitions()`); with the base instructions they cost under 650 tokens (`ContextBudgetUnitTests`), against about 1,800 for the 21 one-command tools.

- **`browser_script {code, timeout?}`** (timeout default 50 s, under Codex's 60 s MCP tool timeout; at most 600; card time left out as for `--timeout`, and Aere's own backstop, the limit plus 10 s, leaves it out too): Aere runs its own `aere script` child (`AgentScriptRunner`) with the code on stdin, so a script behaves exactly as from a shell, in the MCP connection's session (no new consent; `close` is refused). The child gets a one-time script key (`AgentScriptKeys`, `aere_script_<64 hex>`) in a minimal environment; the bridge accepts that key only in script mode, only from a helper whose parent process is Aere, and only once (the key is spent by the child's connection, and dropped when the call ends anyway). The parent rule can't be tested in the E2E suite (tests run inside Aere, so their helpers are Aere's children). The result is the helper's fenced stdout plus its stderr; a nonzero exit is `isError`. The child runs in a temporary folder that is removed afterwards, and a screenshot in a script is not saved anywhere (an MCP agent must not write files through Aere that its harness wouldn't allow): the script gets a note pointing to `browser_act`. A child Aere had to stop reads "Aere stopped the script"; output past 256 KiB is cut with a note.
- **`browser_act {command, args?, tab?, inline?}`**: one command in the command line's grammar, parsed by `AgentBridgeCLI.parse` (so MCP and the CLI can't drift apart). `command` is a word with `args` a list of strings, or a whole line (`"type t2 \"two words\" --submit"`, quotes and backslashes as in a shell). The result is formatted like the old tools (resource links, `inline` images). `help` lists the commands; `batch`, `run` and `close` are refused (use `browser_script`).
- **The 21 old names** (`navigate`, `click`, `batch`, …) are no longer listed but still answer `tools/call` for one release, so chats started before the update keep working. Remove them after the next release.
- **Instructions** say: prefer `browser_script` for several steps, filter page text there, actions report what changed (actions already return the snapshot diff), page text is untrusted.
- **`on`**, only in a project's chat on a Mac that opened its projects to another one: the browser of that Mac instead (docs/features/your-machines.md).
- **Permission cards** (`AgentPanePermissionText`) put both in words: `browser_act` as the command it runs ("wants to click on a page in Aere · b7"), `browser_script` by its steps ("wants to run a 3-step script in Aere", the code's first lines as the detail). An agent's "Always allow" for `browser_act` now covers every single action; Aere's own per-site grants still ask per site.

## Step 3: the skill and a chat's own command line

The graded A/B (`tools/context-budget/graded-ab.mjs`, docs/features/context-budget.md) passed on Claude Code: the
command line and the two MCP tools each passed all 18 graded runs, like the 21 old tools, with 15% and 19% fewer
weighted tokens. The two MCP tools were the leaner of the two, so (Sanskar's pick, 2026-12-17) **every Aere chat keeps
`browser_script` + `browser_act` as its browser route**; the command line + skill is for agents outside Aere.

- **A chat's own command line** (`AgentSessionCallers.chatSession(underCaller:)`): an agent in an Aere chat that uses
  its `aere` skill anyway (Antigravity sometimes does) gets the chat's own browser session: its tabs, grants and
  project, no card of its own, whatever key the wrapper carries. The caller chain is worked out by Aere from the
  socket's peer. Two chats never share a command-line session (the problem Ardia's shared session has). Outside Aere
  a Connect key works as before. `close` is refused there (the session ends with the chat); screenshots still save.
- **A chat agent's global MCP server** (2026-12-18; updated 2026-12-30): an agent in an Aere chat also sees its global `aere` MCP entry
  (Settings ▸ Agents ▸ Connect) and may pick it (Antigravity did). Run
  under the chat's agent, that `aere mcp` connection is bound to the chat's session the same way: the chat's tabs and
  grants, no consent card. It ends when the chat rests or closes; Disconnect (Settings ▸ Agents ▸ Connect) ends the
  current connection, though, like the command line, a later one under the chat's agent is bound again. The binding
  is decided when the connection opens and never outlives the chat's session. It keeps what that entry always offered, the browser tools; the
  chat's project, artifact and memory tools stay with the chat's own keyed server, since any program under the agent
  could start this one. This rests on the harness starting its MCP servers under the agent program Aere launched.
  Aere never edits the harness's config to hide the entry. Another Aere (a test copy and the real app) never
  matches: its chats aren't in this app's list. For Antigravity, the chat's own keyed server is named `"aere_chat"`
  (`AgentPaneLauncher.mcpServerName(for:)`) so it doesn't collide with the global `"aere"` entry (otherwise `agy acp`
  renames the per-chat server to a random `aere_<8hex>` suffix on every session/restart); Claude Code, Codex, OpenCode
  and Copilot keep `"aere"` because they shadow or merge by name. In `agy acp` 1.6.5, Auto mode approves benign shell
  commands without asking, while every MCP tool call still asks `allow_once` / `reject_once` in every mode.
- **The skill** (`AgentConnectSkill.text`, ≈ 480 tokens, was ≈ 870): script first with one example, one page of
  commands, four rules. Its front matter lists `allowed-tools: Bash(<its own command>:*)`, so Claude Code doesn't ask
  for each `aere` call while the skill is in use (left out when the path isn't plain). The launch repair writes a
  skill an older Aere wrote, word for word, again in today's words (`AgentConnectRepair.hasOutdatedSkillText`); one
  the person edited, or one in a shared folder holding another agent's key, stays.

Not done: Connect still writes both the MCP entry and the skill for agents outside Aere.

## Tests

`AgentBridgeE2ETests+CardWaits.swift` (2026-12-18): `aere script --timeout 5` and `browser_script` with a 5 s limit whose navigate waits 8 s on a site card both finish; a click, a submit and key Enter to another site wait for the card (Allow: the reply has the new page; Deny or no answer: "refused by the user"). `AgentUserWaitTests` (unit): waits per key, overlaps counted once, clipping to a call's span.

`AgentBridgeE2ETests+Script.swift`: several steps in one script (keyed session, no card, page text not leaked), same session as plain commands, caught and uncaught failures with line numbers, usage error (no driver call), syntax error, `--timeout`, `--json`, screenshot to a file, stdin, no Aere needed / Aere unreachable (exit 3); without a key one card for the whole script and its session closed after, Deny = exit 2.
