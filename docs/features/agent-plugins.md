# Plugins & Skills: what each agent has, for all of its chats

(2026-12-29. Sanskar's picks: "One page for each agent", plugins and tools as one list, no page of what "only this agent" has.) Every agent has plugins, skills and tools of its own, from its own marketplace, and until now only a project's could be set up in Aere. **Settings ▸ Plugins & Skills** is where the agent's own are, for all chats and projects. A project can leave one out, and can still have [its own](project-marketplace.md).

## For the person

The agents stand across the top: Claude Code, Codex, Antigravity, OpenCode. Under the chosen one:

- **Plugins**: its plugins, the tools (MCP servers) the person connected and, for Codex, the apps of the ChatGPT account. One list, because all of them give the agent something to work with; the line under a name says what it does or where it is from.
- **Skills**, with its own /commands. A row says when other agents have the same skill.
- **Helper agents**, and one **Instructions** row, where the agent has any. These are the person's own files: Aere shows and opens them and changes nothing in them.

A row has a switch where the agent has one, **Update** when its marketplace has a newer version, **Sign In** when a service needs it, and Remove (··· menu, right-click, ⌫). A skill or a file goes to the Trash with Undo; what is gone only from the agent's settings asks first.

**Marketplace** shows what *this agent's* marketplaces have. A card opens the plugin's page: a switch for each agent that can have it, what is in it, and **what it runs by itself**. Aere fetches the files to say that, and it can't be added before they were read. Hooks, servers and programs that only the agent itself can use are named too. OpenCode has no marketplace, only npm packages: the person types a name (a version may follow it), and the page has what npm says of it.

**+** is for the person's own: a tool by its address or command, a skill's folder, another marketplace (a repository on GitHub), OpenCode's plugin folder, and for Antigravity bringing over Claude Code's plugins. Those come all at once, without their pages: when any of them runs or reaches something by itself (a script, a tool's program or address), or can't be read, a question names it and says what, and nothing comes before the person says yes. Aere looks again after the yes, and asks again if there is something else by then. It names every plugin Claude Code has that does so, a project’s and one that is off too: which ones come is up to Antigravity (1.6.5 leaves those two out). A long question scrolls.

### In a project

The Context tab and the project's settings have **From your agents**: everything that is on in Settings, each once, with the agents that have it. Off there means that this project's chats start without it. The agent's settings stay as they are, and its other chats have it. A picture says "Off here" only when no agent has it here any more; when one that can't leave it out (Antigravity) still does, only the others' logos are dim.

### On the iPhone

Each Mac on the page **Macs** has **Plugins & Skills**: the same agents and lists. It switches, updates and removes. It adds nothing, and a sign-in is done at the Mac ([what a phone may do](iphone-app.md#what-a-phone-may-do)). A project's settings have **Plugins and skills**: "Only in this project" and "From your agents".

An update that would run something the installed version doesn't (a script, a program, another server) says so on the phone and is done only after a second press. The Mac makes that comparison and holds the phone to it: the second request has to name exactly what the person was told (`ProjectPluginContents.more(than:)`), and what goes in is what was compared. For OpenCode's npm packages there is nothing to compare, on either.

## How each agent does it

Aere has no list of its own. It asks the agent and changes things the way the agent does, and only when the person presses something. No agent can reach any of this.

| | Plugins | A tool off | A skill off | Off in one project |
|---|---|---|---|---|
| Claude Code | `claude plugin list --json`, `install`, `enable`, `disable`, `update`, `uninstall`, always with `--scope user` | `deniedMcpServers` in its user settings | `skillOverrides` | in the settings of the one session: `enabledPlugins`, `deniedMcpServers`, `skillOverrides` |
| Codex | `codex app-server`: `plugin/list` (`marketplaceKinds: ["local"]`), `plugin/install`, `plugin/uninstall`, `marketplace/add`, `marketplace/upgrade` | `config/value/write` | `skills/config/write` | in the thread's `config`: `plugins`, `mcp_servers`, `apps`, `skills.config` |
| Antigravity | `agy plugin list --json`, `install <folder>`, `enable`, `disable`, `uninstall`, `import claude` | `agy mcp enable`, `disable` | it can't | it can't: "Always on" |
| OpenCode | npm packages in its settings; OpenCode 2 `plugin add`, `remove`, `update` | `disabled` in its settings | `permissions` | its inline config: servers and skills |

- **Settings files** are only changed where the agent has no command for it: one line, with comments and everything else byte for byte as it was (`AgentToolsConfigEdit`). Aere never prints or logs one; they can hold keys.
- **OpenCode has no "off" for a plugin.** Aere takes its entry out and remembers it, options and all, and puts it back as it was. It is in a file for the person alone (`Agent Plugins/opencode-off.json` in Aere's folder), not in a backup: an entry may have a key in it.
- **Antigravity installs from a folder only**, so Aere fetches the very files the person was shown, checks them and hands it that folder.
- **Claude Code and Codex fetch a plugin themselves**, a moment after the person saw what is in it. Aere then reads the copy the agent runs (Codex's is in `plugins/cache` of its folder): one that does more by itself than its page said, or that can't be read, is turned off, and the person is told. What Claude Code's copy of the marketplace says of it by then counts too: Claude Code adds an entry's skills, commands, helper agents and hooks to those in the plugin's files, and its page shows them. Codex installs from its own copy of a marketplace, so a marketplace of the person's own is refreshed first.
- **The page shows whatever any of the plugin's lists says** (`ProjectPluginContents.read(isWhole:)`): each agent has its own order of the manifests, and of two servers with one name. A server entry with a word Aere doesn't know is listed as it is written, and a command that makes a server's headers, or draws the line under a helper agent, counts as a script that runs by itself.
- **A marketplace the person adds in a terminal** shows the next time a marketplace opens: the lists the agents on this Mac give are asked for again then, unless they were read in the last 30 seconds. The others are kept for an hour.
- **A plugin that several marketplaces have is one card**, and on an agent's page it is described in the words of that agent's marketplace (`ProjectPluginListing.words`).
- **OpenCode lists a skill as a command** even in a chat that goes without it, so Aere takes it out of the chat's "/" list.
- **A private marketplace’s plugins** are listed, but Aere asks GitHub for their files without a sign-in: they can’t be opened or added here, only in the agent.
- An "Only in a Project" that would bring another version than the one here is refused: nobody saw what that one does.
- **One change at a time for each agent**: two of its commands at once could write the same file. A switch moves at once and goes back, with the reason, when the agent says no. A sign-in, which takes as long as the person does, and asking the servers how they are hold nothing up.
- **What a plugin runs by itself** is read by the marketplace's own reader (`ProjectPluginContents`), always from a copy: it writes its lists beside what it reads, and an installed plugin's folder is the agent's.

**Reading.** An agent is read when its page (or a project that shows its things) is looked at, never before, and not at all while Agents are off; nothing is changed then either. Plugins and switches come first, then the state of its servers, for which some agents start each one. For a project what was read in the last minute counts.

**What is sent.** Claude Code's, Codex's and Antigravity's lists come from where [the marketplace](project-marketplace.md#where-the-lists-come-from) has them. npm is asked about a package only when it is in OpenCode's settings or the person typed it, and is told nothing but its name and the version, if one was typed. For account connectors and plugins that have no marketplace logo (including Antigravity's bundled Google entries), and for approved public remote MCP endpoints (matched only by their verified host), Aere can fetch a live favicon from `https://www.google.com/s2/favicons?domain=<domain>&sz=128` (redirecting only to same-host `www.google.com`, `t0..t3.gstatic.com`, or `www.gstatic.com`) strictly for exact domains in `ProjectPluginIcons.approvedFaviconDomains`. That request discloses only which approved public connector domain is displayed. Requests use `NWConnection` bound directly to the validated public IP literal (no second DNS lookup; TLS SNI and X.509 hostname verification stay bound to the allowlisted hostname), verify `currentPath?.remoteEndpoint` is public before sending any bytes, send no cookies, allow at most 3 redirects, require HTTP 200, enforce a strict 512 KB pre-append streaming cap, use raster-only ImageIO decoding (no SVG fallback for favicons), reject blank rasters, and share the bounded LRU + 30-day disk cache. Local stdio servers, custom/private endpoints, and unverified or non-remote account entries never trigger favicon requests.

## The code

| Where | What |
|---|---|
| `Agents/Plugins/AgentPlugins.swift` | `AgentPluginsHarness`, what each agent can do; `AgentPluginsHarnesses`, `CodexPluginsHarness` do it |
| `AgentPluginsBoard` (`+Changes`) | what is shown of each agent, and every change; `AgentPluginInside`, a plugin's files before it is added |
| `AgentPluginsPage`, `AgentPluginMarketPage`, `AgentPluginViews` | the pages; their ids are in the heads of the files |
| `Agents/Projects/Kit/ProjectAgentItems.swift` (`…Views`) | "From your agents"; what is off is in the project's `shared.json` (`ProjectSharedTools`) and goes to a chat as `AgentChatSessionOptions.leftOut` |
| `Aere AgentKit/Remote/RemotePlugins.swift`, `Agents/Remote/Host/RemoteHostPlugins.swift` | the wire, and the Mac's side of the phone |
| `phone/`: `PhonePlugins.swift`, `PluginsScreen.swift`, `ProjectKitScreen.swift`, `KitRows.swift` | the phone's |

A phone knows a row by a short sum of its ID, because some IDs are places on the Mac. It gets a picture once for each connection, by a key made from its address, and only of what it was shown (`RemoteEvent.kitPicture`).

## Limits

- Copilot has plugins too (`copilot plugin …`); there is no account to try them with, so it isn't on the page.
- Codex's apps need a ChatGPT sign-in, and aren't listed without one.
- OpenCode's "/" list says only names: a command of the person's own that is called like a skill that is off is left out with it.
- A change is for new chats, and for an open one when its agent next starts.

## Tests

`AgentPluginsUnitTests` (what the real programs answer, the commands, the one line in each settings file, the board, a project's items), `AgentSettingsE2ETests+Plugins` (the pages), `testThePhoneChangesAnAgentsPlugins`, and on the phone's side `PhonePluginsTests`. Without the real agents none of them says that an agent honours "off in one project": that is tried by hand with each of them.
