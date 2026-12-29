# The agent bridge

How a coding agent on this Mac reaches Aere. It runs the helper inside the app, `<app>/Contents/Helpers/aere`: `aere mcp` as an MCP
server, or `aere <command>` from a shell. The helper only passes lines to the running app over a Unix socket. Aere checks the
helper's signature, asks the person, and runs each call in an agent session. Code: `Aere Browser/Agents/Bridge/` and `aere/`; each
file's header says what it holds.

Elsewhere: what a session may do in [m18-agent-safety.md](m18-agent-safety.md), what a page looks like to an agent in
[m18-agent-driver.md](m18-agent-driver.md) and [agent-reach.md](agent-reach.md), scripts and the two MCP tools in
[agent-script.md](agent-script.md), a project's own tools in [project-tools.md](project-tools.md), `aere attach` and `aere devices`
in [your-machines.md](your-machines.md). Lessons #1525 to #1557, #1569 to #1589, #1656, #1657, #1660 to #1667, 2002, 2351 and 2401
in `docs/bugs-and-lessons.md`.

**Nothing listens while Agents are off.** Turning them off removes the socket, closes every connection, ends its session, answers
waiting cards with no and ends the chats' keys.

## The socket

- **Path:** `<storage folder>/Agents/aere.sock`, so Release, Dev, each test slot and each test session have their own. A path over
  103 bytes goes to the person's temporary folder instead (`AgentSocketPath`). The helper works out the same path from the app it
  sits in (#1537); `AERE_SOCKET`, or `--socket <path>` as the very first argument (#1664), overrides it. `aere --socket-path` prints
  it.
- The folder is 0700, the socket 0600. A leftover socket file is replaced; anything else at the path means no start. On stop the
  file goes only if it is still the one this listener made (#1528).
- **Limits** (`AgentBridgeLimits`): 512 connections (16 before 2026-12-29: each agent at work holds one), the next one is told `busy`; one JSON value per line, at most 8 MiB, a longer
  line ends the connection. Without a hello within 10 s a connection is closed (#1569).
- Reading and writing have their own queues, never the main actor. A reader that stalls for 30 s loses only its own connection
  (#1530, #1575). `SO_NOSIGPIPE` is set on the listener: on an accepted socket it can be too late, and Aere dies of SIGPIPE (2351).

### Peer check

Before a byte is read (`AgentBridgePeerCheck`):

1. The peer runs as the same user.
2. Its code, found by the audit token and not the pid, which can be reused (#1527), has the identifier `<app bundle id>.helper` and
   Aere's team. A build without a team requires the path of its own embedded helper instead.

Anything else gets one `notAllowed` line. The helper checks the other side too: it sends its key only to a socket of the same user.

This proves that the caller is Aere's helper, not which agent started it. For that there are keys (below).

### Wire protocol 1

The helper's first line is a hello, and Aere answers `{"ready":true}` or `{"error":{"code","message","nextStep"}}`:

```json
{"hello":{"protocol":1,"mode":"cli","parent":"zsh","token":"aere_…","argv":["batch","steps.json"],"files":{"steps.json":"<contents>"}}}
```

- `mode` is `mcp` (JSON-RPC lines both ways, unchanged), `cli` (one answer `{"output","exitCode","png"?}`, then the end), `script`,
  `tool`, `attach` or `devices`. The header of `AgentBridgeServer.swift` has the lines of `script`.
- **The helper reads the files of `batch` and `run` itself** (4 MiB each, `-` is stdin). Aere never opens a path that an agent names
  here (#1539).
- `parent` is a name to show, used only when Aere can't find out itself who started the helper.
- **End of input:** `aere mcp` sends `{"aere":"endOfInput"}`, closes its writing side and still passes on the answers of running
  calls, for at most 300 s (#1663).

## The helper

- **When nothing listens** it starts the app it sits in once, hidden, and tries for 20 s. That doesn't turn Agents on. The variables
  are in the header of `aere/main.swift`; the one that names another program to start exists only in Debug builds (#1667).
- **`aere mcp` without Aere,** or when Aere refuses it, is a small MCP server with no tools whose instructions and errors say why.
  In MCP mode stdout carries only MCP lines; everything else goes to stderr.
- **Exit codes** of a command: 0 fine, 1 the tool failed (also a site the person refused, or a blocked page), 2 the agent itself
  isn't let in or Agents are off, 3 Aere can't be reached or ended the connection, 64 wrong usage (nobody is asked).

## Who an agent is

### Connect keys

A name that a program gives itself proves nothing, so an agent is known by a key that Connect made (`AgentClientTokens`; #1660).

- 32 random bytes, `aere_…`. Aere stores only its SHA-256, with the name Connect gave the agent. The helper sends the key in its
  hello, takes it out of its environment and never logs it.
- **With a known key** the agent has its name from Aere, one session per key on the command line, and may be answered "Always".
- **Without one** (or with a key Aere doesn't know) it is unverified: every MCP connection, command or script asks again, and
  nothing is remembered.
- An agent has two keys: one for its MCP entry, one for the `aere` command, a wrapper beside its skill.
- **A dropped key ends what it opened,** at once: connections, session and "Always" (#1656). Connecting an agent anew or
  disconnecting it drops its old key.
- **Aere's own chats** have a key per chat, in memory only (`AgentPaneKeys`): their session is open already, without a card. A key
  of an ended chat is refused. A chat's agent that uses its global `aere` entry or command gets the chat's session too
  (agent-script.md, step 3).

### The consent card

"<Agent> wants to use Aere" (`AgentBridgeConsent`): Allow once (this connection, command or script; with a key, the command-line
session), Always, Deny.

- It comes at `initialize`, so the person sees it while the agent still starts (#1532).
- An unverified name is in quotes and marked so, without Always. The card says which program started the helper and how that is
  signed (#1661): information, not proof.
- Presses in the first 0.5 s don't count, and Return and Esc do nothing. It is never shown in a private window. No answer in 120 s
  is Deny.
- One card at a time. Connections with the same key share one question (#1533). At most 8 unverified questions wait, 2 with the same
  name; more are denied. An agent with a key goes before them and is never turned away for that (#1666, #1657).
- A question goes when everyone who waited for it is gone (#1570). The name can't change once it was asked (#1571).
- **Always** is kept in `aere.agents.bridge.allowedClients` and listed in Settings ▸ AI Agents, "Agents that connect without
  asking". Forget makes the next connection ask; an open one goes on.

## MCP

`AgentMCPServer`, one per connection, versions 2024-11-05 to 2025-11-25. An unknown version gets the newest.

- **`tools/list` has two browser tools,** `browser_script` and `browser_act`. Chats in Aere also get their project and artifact
  tools. The 21 older one-command tools (`navigate`, `click`, `batch` …) aren't listed but still answer `tools/call`.
- **The list never changes during a connection,** and keys are sent sorted: other bytes would break the agent's prompt cache.
- **Budgets,** estimated as bytes / 3.5: instructions 250 tokens, both tools and instructions together 650.
- Calls run at the same time and are answered by id. A cancelled call stops the work as well as the answer (#1556); a second call
  with the same id cancels the first. An id must be text or a number (#1573, #1665).
- At most 2 scripts per connection and 16 in all, since each holds one of the connections.
- **A `batch` step** is a tool's arguments plus `"tool"`; the shapes agents write first (`{"click":{…}}`, `"type"` for `"tool"`) are
  understood too. An unknown key refuses the whole batch and names the step: silently dropped keys made steps that did nothing
  (#1553).

### What comes back

- **Everything a page wrote stands in `<untrusted nonce="…">`,** with a new random nonce per block, so a page can't close the block.
  That includes tab titles, addresses, console lines, change lists and the title in `navigate`'s answer (#1536, #1574), and the
  values in the command line's `--json`. Only Aere's own lines are outside; an element's name, a dialog's
  text or a file name inside one of them is cleaned and cut to one line (#1673, m18-agent-safety.md). A new kind of answer needs
  the same (`AgentBridgeFormat`).
- A read of over 12,000 characters, and a picture from the old `screenshot` tool, come as a `resource_link` for `resources/read`,
  unless `inline` is true. `browser_act screenshot` answers with the picture. A connection keeps its own last 8 resources, 16 MiB
  together.
- Errors are `<code>: <message> Next: <what to do>`.

## Command line

`aere help` lists the commands, `AgentBridgeCLI.parse` is the grammar, and `browser_act` uses the same one, so the two can't differ.

- `--tab <id>` and `--json` work with every command. `--` ends the options, for text that starts with dashes (#1576).
- **Sessions:** with a key, one that lasts until 15 minutes without a call or `aere close`. Without one, each command has its own
  and asks (#1662); a script has one for all its calls.

How long commands take: [agent-tool-timing](agent-tool-timing/README.md).

## User-context tools

`browser`, `page` and `history` let any agent look up what the person has open, reads or visited. They look at the front window that
is neither private nor the Agents window; a chat in Aere looks at its own window. Code: `AgentSession+UserContext.swift`,
`AgentSafety+UserContext.swift`.

| Tool | Asks | Answer |
|---|---|---|
| `browser` | nothing | The tab in front and up to 50 others of the Space: titles and addresses without their query. The selected text (8,000 characters) only once `page` is allowed for that site, and never from a form field |
| `page` | "read your page on <site>" | The front page's text, at most 40,000 characters, never what is in fields. Nothing after 3 s: `timeout` |
| `history` | "search your history" | 20 visits (50 at most), newest first, of the front Space's profile; `query` matches titles and addresses |

- **These two permissions are their own,** per profile (`page` also per site), and only for reading: what the agent may do on the
  site in its own tabs doesn't count, nor the other way round. Their reserved keys (`aere:page:…`, `aere:history:…`) are never seen
  by strict mode or the frame filter.
- Never shown: private windows, tabs an agent controls, and the text of a page agents may not read (payment, sign-in, account
  security).
- When the page moves to another site, or the Space to another profile, while the card is up, the call fails.
- The activity log gets sizes and the page's address or site, never text or the words searched for.
- They can't be steps of a `batch`. An agent outside Aere whose first call is `page` may get the address in a tab of its own
  instead, without a question (agent-reach.md, "Fewer round trips").

## One-click setup

`AgentConnector` adds `aere mcp` to an agent after a preview, and Aere's skill with it. Everything else in the agent's files stays
byte for byte.

| Agent | Settings | Skill folder |
|---|---|---|
| Claude Code | its own `claude mcp add --scope user`; Aere only reads `~/.claude.json` | `~/.claude/skills/aere` |
| Codex | `~/.codex/config.toml`, `[mcp_servers.aere]` | `~/.agents/skills/aere` (not `~/.codex/skills`, #1545) |
| Antigravity | `~/.gemini/config/mcp_config.json`, `mcpServers.aere` | `~/.gemini/skills/aere` |

Gemini CLI and Cursor are no longer offered. What Aere once wrote into their files stays there; the key Cursor had is dropped at
launch.

- **Connected** means: the entry runs this app's helper with a key Aere knows.
- **The home folder is always a parameter.** Only `makeDefault()` picks the real one; under tests it is a folder in the test's
  storage, and there is no `claude`.
- **Edits** change byte ranges, so comments, order and line ends stay (#1540), and the result is read again before it is written.
  What Aere can't read for sure (invalid JSON, inline TOML tables, dotted keys) is refused with the reason. Antigravity leaves its
  own file empty; that counts as no servers yet.
- **Writes** are atomic, keep the file's mode and go through a link. Aere refuses when the file changed since the preview. The first
  change saves `<file>.aere-backup`, never overwritten. New files are 0600 from their first byte (#1580). A skill folder linked to a
  place outside the home is refused (#1582).
- `claude` runs without a shell, with only `HOME` and `PATH`, for at most 20 s. Its settings file says whether an add worked.

### Which copy of Aere may write

- **A copy in a temporary place never writes an agent's settings,** not even on a press: `/tmp`, Xcode's build folders, the Trash, a
  disk image or a removable drive (`AgentConnectPlacement`). Test builds once pointed the real agents at themselves and were then
  deleted (2002).
- Only the Release app connects by itself ("Connect agents automatically", on by default); a Dev app in a lasting place on a press.
- **Repair at launch** (`AgentConnectRepair`; Release app, Agents and that switch on): an entry or command whose Aere helper is gone
  or in a temporary place is pointed back at this app. Another installed copy, a command of the person's own and a helper on a drive
  that isn't mounted are left alone.

### Disconnect

- Takes out the `aere` entry, Aere's skills (`aere`, `aere-projects`, `aere-artifacts`, `aere-memory`) and both keys, after a question. It changes
  nothing when it can't read the file for sure. An `aere` entry that runs something else is the person's own and always stays;
  only what Aere left beside it (a skill, a key) goes, with "Remove What Aere Added…".
- **Skills:** a text Aere shipped is deleted, one the person changed goes to the Trash. A changed skill text needs its SHA-256 in
  `AgentSkillVersions`.
- **It stays disconnected** (`aere.agents.disconnected`): nothing automatic adds it again until Connect is pressed. Chats in Aere
  with that agent still work.

### Keys in files of their own

Agents open their settings files all the time, and what they read ends up in their logs. So no key stands in them (2401).

- **The key is alone** in `~/Library/Application Support/<storage folder>/Agents/keys/<agent>-<mcp|cli>` (0600). Settings and
  wrappers say `AERE_CLIENT_TOKEN=file:<that path>`.
- **The helper reads it** (`AgentKeyFile`): only a regular file, no link, that holds nothing but an Aere key. Anything else is no
  key: the helper says so on stderr and the card comes. A plain key in the variable still works.
- **Plain keys from before** are replaced by the repair at launch. "Always" and open sessions go on, since only the key's bytes
  change. The old key works until the next launch, because an open agent has it in memory; one that the settings may still hold
  stays longer.
- **Claude Code** can only remove an entry and add it anew; a failed add is tried again, also at the next launch. An entry with
  settings of the person's own is left alone. A key file that is gone gets a new key at launch.

## Real agents (opt-in)

`RealAgentsE2ETests` lets the real Claude Code and Codex use the test host on fixture pages, with real cards. It needs a flag, since
it uses the signed-in accounts of the Mac:

```bash
TEST_RUNNER_AERE_REAL_AGENTS=1 tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/RealAgentsE2ETests"
```

- **The person's own settings are never touched:** the server is given for one run (`--strict-mcp-config`, `--ignore-user-config`).
- Eight scenarios per agent, among them a denied site, a password and an injected order. The checks read what the page's server
  received, not only what the agent says. A failed one is tried once more. `testScenarioPlumbingWithFakeAgent` runs the same runner
  with a Python script and needs no flag.
- **A test must not end right after a navigation:** WebKit keeps the profile's data store in use for some seconds, and teardown
  can't remove it. Each run ends with 4 s of waiting (#1589).

### Finish round

The first run (2026-12-10) failed on closed `<details>`, which had nothing to click, and on `batch`, which refused Codex's shapes
(#1550 to #1553, #1557). After the fixes all 16 passed, once. Both had the older one-command tools listed.

## Review round (2026-12-11): adversarial QA (security)

What a program of the same user can and can't do.

- **Held:** guessing a key (256 bits); finding one in Settings, the activity log, errors or resources; using an MCP key on the
  command line (it gets that agent's command-line session, never the MCP one); getting a remembered agent's "Always" by using its
  name; using a chat's key. That key is in its helper's environment, which other programs can read, so it works only for a helper
  that runs under the chat's own agent (`AgentSessionCallers.paneKeyCaller`), and not where that can't be told.
- **Not prevented:**
  - It can read an agent's key file and edit Aere's stored list of keys. Keys tell agents that were set up from programs that only
    claim a name, no more.
  - "Started by" is read by pid. A parent that becomes a signed program after starting the helper shows that program's signature.

## Known limits

- The consent card isn't moved when its window closes: the question then waits for the 120 s to end.
- A `batch` or `run` file under 4 MiB that passes 8 MiB as JSON (mostly quotes) ends with exit 3 instead of 64.
- An agent that stays open over two launches of Aere and reconnects with its old key is asked about until it restarts.
- Plain keys in old Gemini CLI files aren't moved. Claude Code's own backups (`~/.claude/backups`) keep an old key until it ends.
- Settings synced to a Mac with another user name point at a key file that isn't there: the agent is asked about.
- After going back to an Aere from before the key files, agents ask each time until Connect is pressed there.

## Tests

- **`AgentBridgeE2ETests`** (`Aere BrowserE2ETests/Features/AgentBridge/`): the real built helper, sessions and safety. Most use a
  fake driver (`BridgeFakeDriver`); `+RealDriver`, `+RealAgentFixes` and `+CardWaits` use the real one. Attacks and odd input:
  `+QA…`, `+ConsentIdentity`.
- **Unit tier** (`Aere BrowserUnitTests/AgentBridge/`): the editors, the repair, Disconnect, key files and the budgets, each with a
  home folder of its own and a made-up `claude`.
- A test that installs a fake driver puts the old one back, not nil (#1584). Prove an action by what the page or server saw, not the
  reply (#1586).
- Read a child's output with a `readabilityHandler`: a blocking read stops Aere too, in the same process (#1538).
- **Not tested:** an allowed upload, downloads, dialogs, frames of other sites, `network`, `scroll` and `handoff` through the bridge
  with the real driver; starting the real app from the helper (a script stands in), the path rule for builds without a team, a Release
  build's signature.
