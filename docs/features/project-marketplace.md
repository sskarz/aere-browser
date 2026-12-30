# The marketplace for a project's tools and skills

(2026-12-22, part 4 of 5, after [a project's own tools](project-tools.md), [skills](project-skills.md) and [instructions](project-instructions.md). Sanskar's pick: "Add once, for every agent".) Claude Code, Codex and Antigravity each have a marketplace of plugins: tools (MCP servers), skills and more in one folder. Aere shows them as one. A person picks a plugin once, and every agent in that project has what it can use of it. Other projects, and chats of none, never load it. What an agent has for all of its chats is in [Settings ▸ Plugins & Skills](agent-plugins.md).

A service that needs a sign-in gets a **Sign In** button on the plugin's row ([how](project-sign-in.md)).

## For the person

The **Marketplace** tile in the project's Context tab, **+ ▸ Marketplace…** and **Marketplace** in the project's settings (Tools and skills) open it: search, Popular and five kinds down the side, and a menu to see one marketplace only or to add another. Popular leaves out what is only in Claude Code's wider directory (thousands, many hardly used); typing looks through all of them.

A card opens the plugin's details. Aere fetches its files first, so the card shows what is in it and not only what its maker says:

- what it brings, and what each agent has of it;
- where its tools are: the web address they connect to, or the program they run on this Mac;
- whether anything runs by itself in Claude Code's chats, and what (**See what it runs**, all of it, never cut);
- its keys, each with who gets it, in its maker's words where it has some. They go to the Keychain. So does an address of the person's own ("your n8n's address"), which shows while it is typed. A setting its maker names a default for can be left empty.

**Add to Project** adds it at once, then checks its tools in the background and says how it went. Its tile is in the Context tab, its row in the project's settings; both have **Details…**, **Update…** when its marketplace has another version, **Check Again**, **Turn Off** and **Remove from Project**, with Undo. Nothing updates by itself: a new version may run something new, so the person sees it first.

At the foot of the side, for what isn't in any marketplace: **Your Own Tool…** and **Skill Folder…** (parts 1 and 2), and **Marketplaces…**, whose menu shows one only, removes one, and has **Another Marketplace…**, which takes a GitHub repository with a `marketplace.json`.

Aere says a change is for new chats, and for an open one when its agent next starts, as with tools.

## Where the lists come from

| Marketplace | How Aere reads it |
|---|---|
| Claude Code | `.claude-plugin/marketplace.json` of `anthropics/claude-plugins-official`, and, when Claude Code is installed, `claude plugin list --available --json` (how often each was installed, the wider directory, and the marketplaces the person added to Claude Code). Of a marketplace that is a repository on GitHub, Aere reads the file in the copy Claude Code keeps (`claude plugin marketplace list --json` says where, `ProjectPluginCatalog.claudeOwn`): only that says which skills are whose when several plugins share a folder. A plugin in a folder on this Mac, or whose address its marketplace gives only as a place in something else than GitHub, isn’t listed |
| Codex | OpenAI's public repository `openai/plugins`: `.agents/plugins/api_marketplace.json` (the plugins that need no ChatGPT account; 54 on 2026-12-27), and each plugin's `.codex-plugin/plugin.json` for its name, words and picture (50 small files, 90 KB together); with or without Codex installed. And, when Codex is installed, `plugin/list` of `codex app-server` with `marketplaceKinds: ["local"]`, for the marketplaces the person added to Codex |
| Antigravity | its two files, Google's plugins and its partners' (`https://www.gstatic.com/antigravity/plugins/marketplace.json`, `…/plugins-partners/marketplace.json`; 170 plugins on 2026-12-22), with or without Antigravity installed. The ones it bundles (Gmail, Google Docs and the like) share a sign-in and programs only Antigravity has, so they are left out |
| One the person added | the same file in that repository |

They are read when the marketplace opens, at most once an hour (`ProjectMarketplace`); what the agents on this Mac say themselves is read again after 30 seconds, because the person may have added a marketplace to one in a terminal. A list that can't be read is named, and an older one is kept. The same plugin in several marketplaces is one card (`ProjectPluginCatalog.merged`): plugins called the same are one. That goes for the agents' own, chosen lists. In the wider directory and in a marketplace the person added, anyone can use any name, so one from there joins a card only when its files are in the same repository; else it is a card of its own, with its repository in its id. A project's plugin is matched to its card by where its files are from (`ProjectPluginSource.isSamePlace`), never by name alone, so an update can't come from someone else; and by its name there, because a marketplace may keep several plugins in one folder (`ProjectPlugin.isOne(of:)`).

A server that says it is busy (GitHub's file server does at times) is asked up to six times, with a longer rest each time. Each list is kept for an hour by itself (an agent's own for 30 seconds). One that couldn't be read, or only some of it, is asked for again when the marketplace is opened, two minutes later at the earliest, also when an older list of it is shown meanwhile; the good ones aren't asked again with it. When GitHub says it was asked too often, no more of OpenAI's small files are asked for that time. (Tests give `testAsks` and `now`.)

**Downloads.** GitHub gives a repository as one archive, whatever plugin in it is wanted, and OpenAI's is 31 MB. The last archive is kept for the next card from the same repository and version: one, for ten minutes, in the temporary folder, and never after Aere quits or a list offers something else than before (`ProjectPluginArchives`).

**Versions of OpenAI's plugins.** Their marketplace names no commit, so what is added is always the newest, while the list may be an hour old. The project keeps the version its files say, and an update is offered only for a higher one.

**Why not Codex's own list** (2026-12-27). Until then Aere asked Codex for all of `plugin/list`, which was a copy on this Mac. Codex 0.179 has `features.remote_plugin` on: it asks OpenAI's server, which gave no answer in 150 seconds on the Mac mini, and its entries have the source `remote`, with no files another agent could have. So no plugin of Codex's was ever shown there. Codex with that switched off does fetch the public list, but as a copy of the whole repository (113 MB on disk, 8 to 24 seconds the first time), in a home folder Aere would have to keep for it. It is the same repository and the same 54 plugins, so Aere reads it itself. A plugin a project added from the old copy is the same one (`ProjectPluginSource.isSamePlace`) and still gets its updates.

### Their pictures (`ProjectPluginIcons`)

A card, a tile and a row show the picture the marketplace has for the plugin, on a white tile (many are black). Counted on 2026-12-26: Antigravity has one for 172 of its 176 plugins, on `www.gstatic.com`; Codex for 48 of 54, in OpenAI's repository (`raw.githubusercontent.com/openai/plugins/`); Claude Code's marketplace has no field for one, so its plugins have the picture another marketplace has for the same card, else their first letter. Only PNG and SVG from those two places (and files on this Mac, in a marketplace the person added to Codex) are read, without cookies, up to 2 MB, only for what is on screen, and once: they are kept in the caches folder.

## What is fetched, and how it is read

`ProjectPluginDownload.fetch` takes the archive of the listed commit from `codeload.github.com` (or copies the folder on this Mac). A plugin of Antigravity's is a zip of its own on `www.gstatic.com`, and only the very zip whose SHA-256 the list names is taken; another one is an update. `ProjectPluginArchive` unpacks only the plugin's folder, with its own reader (a zip with `SafeZip`, as an extension's): no path or link may lead outside, an archive that isn't whole is refused, and there are limits on size and number of files. Nothing in it runs.

`ProjectPluginContents.read` finds, in Claude Code's, Codex's and Antigravity's ways of writing a plugin: skills, MCP servers, commands, helper agents, scripts that run by themselves (hooks) and language servers. A plugin without a manifest is what its marketplace says it is (`complete`).

What runs without anyone asking is shown before the plugin is added: hooks with their arguments, monitors, mods (`modules` in `hooks.json`), language servers, scripts named above the text of a skill, command or helper agent, and the programs in `bin`. When one of those lists is there and can't be read, the plugin is refused. Each list is written again as Aere understood it, so an agent can't read another meaning in it. This list of kinds is Claude Code's as of 2.1.355 ([its reference](https://code.claude.com/docs/en/plugins/manifest-reference)); a new kind has to be added to `ProjectPluginContents`.

A server becomes a `ProjectToolRecipe`: a command or a web address, with blanks. Only a blank that is the whole of where an address leads is the person's own address; one that is a part of it, or is sent anywhere else, is a key, and the card names the rest of the address. `${CLAUDE_PLUGIN_ROOT}` and its like are filled with the plugin's folder; `${HOME}` and the like with this Mac's; any other blank is a key the person gives, or its default. A sign-in made for another app (a client id in the file) is never used. A server Aere can't start is left out, and the card says why: among them those that use a sign-in, an address or a copy of Node that only Antigravity has (`auth.json`; a key of the person's named there is asked for like any other). A program that is given one of the plugin's files by its short name (`node dist/server.js`) starts in the plugin's folder. What only Antigravity reads (its rules, and hooks in a `hooks.json` at the top) no agent is given.

## What each agent has

| Part | Claude Code | Codex, Antigravity, OpenCode |
|---|---|---|
| MCP servers | tools of the project, through Aere's helper ([how](project-tools.md#how-a-tool-reaches-an-agent)): one key for all four, never in an agent's files | the same |
| Skills | with the plugin | with the project's skills ([how](project-skills.md#how-a-skill-reaches-an-agent)); `${CLAUDE_PLUGIN_ROOT}` in their text becomes the real folder |
| Commands, helper agents, scripts, language servers | the whole folder as a plugin of that chat: `_meta.claudeCode.options.plugins`, with `skipMcpDiscovery` so its servers don't start twice | they have no way to take them |

Agents get a read-only copy, never the project's own files. No agent's settings are changed, and nothing is installed in one: `claude plugin list` in Terminal looks the same before and after.

## Where things are

| What | Where |
|---|---|
| The project's plugins | `<storage folder>/Project Kits/<project>/plugins.json` (0600), their files in `plugins/<id>/` |
| Their servers | tools of the project (`tools.json`, `ProjectTool.plugin`), with their keys in the Keychain like any other's |
| What a plugin's program saves (`${CLAUDE_PLUGIN_DATA}`) | `~/.aere/plugin-data/<project>/<id>`; it goes with the plugin |
| Marketplaces the person added | `<storage folder>/Project Kits/marketplaces.json` |

An update keeps the plugin's keys and its sign-in (while the address stays the same), whether it is on, and the names agents know its tools by. A server the new version doesn't have goes, with its keys. When anything can't be saved, the version that was there stays, with its keys.

## Rules

- Only a person's press adds, updates or removes a plugin. No agent can: no MCP tool or command reaches `ProjectPlugins`.
- Nothing from a plugin runs before it is added.
- What is asked of the network: the list of a marketplace and a plugin's archive, from GitHub or (Antigravity's) Google, with no account and no word of the project.
- 20 plugins in a project, 10 servers in a plugin, 80 MB for an archive, 50 MB and 2,000 files for a plugin.

## Tests

`ProjectMarketplaceUnitTests` (the catalogs, one list out of several, archives good and bad, what is read from a plugin, blanks, adding, updating, Undo, words) and `AgentPaneE2ETests+ProjectMarketplace` (finding, adding, updating, turning off and removing one in the app, and what its next chat is given). They use their own lists (`ProjectMarketplace.testLists`) and archives (`ProjectPluginDownload.testArchive`).
