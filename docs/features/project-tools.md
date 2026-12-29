# A project's own tools

(2026-12-22, part 1 of 5; its own skills are in [project-skills.md](project-skills.md), its instructions in [project-instructions.md](project-instructions.md), the marketplace in [project-marketplace.md](project-marketplace.md), signing in to a tool in [project-sign-in.md](project-sign-in.md).) A project can have MCP servers of its own, a Discord one for example. Only that project's chats load them. A chat of another project, or of none, is never told about them, so they cost it no context.

## For the person

**Marketplace** in the project's Context tab, or in its settings under Tools and skills, opens the [marketplace](project-marketplace.md), made of the agents' own. A tool that isn't in it: **Your Own Tool…** lists the tools the person's agents already have, each with **Move Here** ([below](#the-agents-own-tools)). **Set Up a Tool…** opens a card for a new one: a name, the command it runs or its web address, and its keys. **Add to Project** first tries the tool ("It works: 14 tools found."). When it doesn't work the card says why, and **Add Anyway** adds it all the same. Each row says what the tool is and whether it works; its `···` or right-click has **Edit…**, **Check Again**, **Turn Off** and **Remove from Project** (with Undo).

Chats read the list when their agent starts. New chats have a change at once; an open chat has it the next time its agent starts, and a notice says so.

A web address takes a key in a header, or [a sign-in on the service's page](project-sign-in.md).

## How a tool reaches an agent

1. **The chat starts.** `ProjectToolStarter.servers(for:beside:)` adds one MCP server per tool that is on to the chat's session options (`AgentChatSessionOptions.projectServers`), beside Aere's own. ACP agents get them in `session/new` and `session/load` (`mcpServers`), Codex in the thread's `config.mcp_servers`. No agent's settings are edited.
2. **Each one is Aere's helper:** `aere project-tool <id>`, with the chat's key. That is all the agent is handed. Antigravity writes the environment of its MCP servers in plain text into its saved conversations, and others log it, so a tool's own key must not be in there.
3. **The helper asks Aere** (wire mode `"tool"`, `AgentBridgeServer`). Aere answers when the key is an open chat's, the chat's project has that tool turned on, and the helper runs under the chat's own agent program (not when that can't be told either). An agent may start all its tools at once and Aere takes 16 connections, so a helper that finds no room tries again for 10 s. The answer is one line with what to start and its keys.
4. **The helper starts it** (`aere/HelperProjectTool.swift`):
   - a command: it becomes that program (`execve`), so the agent talks to it directly. The program gets the agent's environment without Aere's variables, the login PATH, and its keys as environment variables. It starts in the home folder: `npx` and others read files of the folder they start in, and a project's folder may hold anyone's.
   - a web address: it relays each line to the address (`ProjectToolWebBridge`, MCP's Streamable HTTP) with the keys as headers.

A tool that can't start never stops a chat. The helper then answers as an MCP server with no tools, its tile in the Context tab gets a red mark, its row in the project's settings turns to "Couldn't start: …", and the chat says it once. That goes for a web address that refuses the key too. Some agents open a session only when its MCP servers have answered: when that takes longer than their 30 s, the chat opens without the project's tools and says so.

**Check** does the same with a one-time key (`aere_toolcheck_…`, accepted once and only from a helper Aere itself started), then asks the tool for `initialize` and `tools/list` and stops it (90 s at most: a first `npx` run downloads).

## The agents' own tools

An agent also has MCP servers of its own, in its own settings, and loads them in every chat. A project can do two things about one (part 3, `ProjectSharedTools`).

**Go without it.** Under the project's tools, "From your agents' own settings" opens a switch for each. Off: this project's chats start without it. The agent's settings aren't touched, and its other chats have it. A name that its agent doesn't have any more is forgotten when the list is opened, so another server given that name later starts on.

| Agent | How one chat goes without a server |
|---|---|
| Claude Code | `_meta.claudeCode.options.settings.deniedMcpServers`, a layer of settings for that session |
| Codex | the thread's `config.mcp_servers.<name>.enabled = false`. Only for a name its settings have (`config/read`): Codex refuses the whole thread for any other |
| OpenCode | in `OPENCODE_CONFIG_CONTENT`, a stand-in entry of the same name with `disabled: true`. `disabled` alone doesn't count |
| Antigravity | it has no way. Its row has no switch and says so |

**Move Here.** It becomes the project's own tool, and leaves the settings of every agent that has it. This is the one thing in a project that changes an agent's settings, and only a press of that button does it. In this order, so it is always in at least one place:

1. Aere tries it from here (Check). When it doesn't work, nothing moves.
2. The agents' settings are read again. When they changed meanwhile, nothing moves.
3. It is saved in the project, with its keys in the Keychain.
4. Each agent's own command takes it out (`claude mcp remove`, `codex mcp remove`, `agy mcp remove`; OpenCode's config file is edited, which keeps its comments). What the agent's settings say afterwards counts, not how the command ended: one that ran out of time may have done its work. When every agent still has it, the project's copy goes again. When one still has it, or its settings can't be read, the project keeps its copy and the notice says so. When the project or the tool was deleted meanwhile, it goes back to the agents.

One tool moves at a time.

**Undo**, or **Move Back to …** in the row's menu, does the reverse: each agent's own `mcp add`, then it leaves the project. It is all or nothing, and it never replaces a server that has taken the name since, nor goes on when the settings can't be read. What a failed command printed is shown without the keys. The key is on that command's line for the moment it runs, as when the person types it in Terminal.

Some can't move, and the card says why: one with a setting only its agent understands (a timeout, a working folder, Codex's `bearer_token_env_var`), one that connects by SSE, one that wants the person to sign in, and one whose text the agent fills in (`${TOKEN}`). A tool with a web address and a key can't go back to Codex, whose command has no option for it. Aere refuses before it changes anything.

The lists are read when they are opened, from the agents' own files (Codex: `codex mcp list --json`), and start no server. Not in them: servers of one folder (`.mcp.json`, a project's config), a plugin's, and the ones connected on claude.ai.

## Where things are

| What | Where |
|---|---|
| The list: names, commands or addresses, key **names**, the agents a tool came from | `<storage folder>/Project Kits/<project>/tools.json` (0600) |
| The agents' own tools that are off here, by name | `shared.json` beside it |
| The keys | the login Keychain, one item per tool, service `….project-tools.<project>`; no Touch ID, because chats start tools while the person is away. A sign-in is an item of its own |

Removing a tool takes its keys out of the Keychain at once; Undo has them in memory for its few seconds. Deleting the project removes all of it: its folder is renamed to `<project>.deleted` until the Keychain is done, so a quit in between is finished at the next launch.

The command and the address are saved as typed. A key typed inside one is in that file in plain text and shows in **Edit…**: put it in a key's own field.

## Rules

- Only the person changes or removes a tool. An agent can ask for a new one (2026-12-29, [agents set up their own project](project-changes.md)): the person sees what it runs and says yes. Only web tools without a key can come without a question, once the person lets agents of that project do it by themselves.
- A key is never written to a file, a log, a command line (but for the moment of Move Back), an accessibility value or an error sentence (`ProjectToolCheck.line` takes it out of what a crashed program printed).
- A web address is `https`, or on this Mac or the home network. A redirect within its site is followed, one to another site is not.
- A program is a whole path or a name on the login PATH, never a path relative to a folder.
- Agents know a tool as `discord_3f9a` (its name and a piece of its id), so it is never taken for the person's own global server of that name, and never for Aere's own (`aere…` becomes `my-aere…`). Cards and steps say "Discord: send message" (`ProjectToolNames`).

What this doesn't do: once a tool runs, its key is in that program's environment, and an agent that may run any command can look at the person's other programs. The rules above keep the key out of what agents store and send, not away from an agent that goes looking for it with the person's permission to run commands.

## Limits

Check runs a program in the person's login environment. In a chat it gets what the agent passes on to its MCP servers, plus the login PATH and its keys; Codex passes on little. A tool that needs another variable (a proxy, say) should have it as one of its keys.

20 tools of the person's own in a project (a plugin's come on top), 6 keys in a tool. A project's tools come on top of the agents' own, but for the ones turned off in the project.

## Tests

`ProjectSharedToolsUnitTests` (what each agent's settings say, the switches, moving and what stops it) and `AgentPaneE2ETests+ProjectInstructions` (the same in the project's settings). `ProjectToolsUnitTests` (names, what may be typed, the file and the keys, check sentences, the event stream) and `AgentPaneE2ETests+ProjectTools` (the real helper with a chat's key: a program, a web address, one that can't start, the refusals; the Context tab and its card).
