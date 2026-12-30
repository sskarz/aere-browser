# Agents set up their own project

(2026-12-29, Sanskar: "Make the agents be able to configure more on it's own environment and abilities".) An agent that misses a [tool](project-tools.md), a [skill](project-skills.md), other [instructions](project-instructions.md) or other [models](project-models.md) in its project asks for them. The person sees the whole change on a card, says yes or no, and can undo it later. The agent goes on by itself with what is new.

## For the person

- **The card** stands where an agent's questions stand: "Add Parcels to Shop?" with what it is. A tool shows the command it runs or its address, and a field for each key it needs. A skill shows all of its text, instructions show the lines that go and come, models show old and new.
- **The line** in the chat afterwards says "Parcels added to Shop", with **Undo**. Undone, it says "Parcels removed".
- **Settings of the project ▸ Allowed ▸ Agents may change this project**: *Ask me* (from the start), *By themselves*, *Never*. Under it, everything agents changed, newest first, each with Undo or Put Back.
- **The iPhone** has the same card, line and settings, and Allow needs Face ID as any other yes there.

## For the agent

One tool, `project_setup {kind, with}` (`ProjectMCPTools+Setup.swift`), for the coordinator and threads alike. Every request of every project chat carries its definition, so that only names the kinds: ≈ 123 tokens ([context budget](context-budget.md)). What `with` takes is in its answers, to a call without arguments and to one that got it wrong. A project set to *Never* doesn't offer it to chats that start.

| `kind` | `with` |
|---|---|
| none | Nothing. It says which tools, skills, models and instructions there are, whether the person is asked, and what each kind takes. Never what a tool runs, or what it said when it failed: a person may have put a key there |
| `tool` | `name`, `run`, `keys`: asks for an MCP server. `keys` are only names |
| `skill` | `name`, `description`, `text`: asks for a skill of one SKILL.md |
| `instructions` | `text`, and any of the models' for both on one card |
| `models` | any of `coordinator`, `threads`, `threads_agent` |

Its answers say what is so and leave to the agent what it does next, as agents change. The one rule in them: never ask for a key in the chat.

The question holds no turn, like `ask_person`'s: the agent hears the answer as its next message (`AgentPaneChat.hearAboutChange`). An agent reads its tools, skills and instructions only when its program starts. So before that message its program closes and starts again with the same conversation, unless something of its runs in the background; then it has them from its next start on.

## Rules

- **Only a card that shows all of it can say yes** (`AgentPaneChat.approveChange`, `RemoteRequest.approve`). Everything else that can answer a question, a row under "Needs you", a key, an older app, can only say no.
- **"By themselves" is for skills, instructions and models. A tool always asks.** A program an agent picked would run outside that agent's own sandbox and permissions, in every chat of the project, and Aere itself would talk to a web address it picked. A skill with commands that Claude Code runs as it reads it (``!`…` ``) asks too, wherever in its file they stand, and so does one that could make such a mark of its arguments. After five changes in a row that nobody was asked about, the next one asks, until the person writes in the project again: each change gives its agent another turn.
- **Keys are typed on the card** and go to the Keychain. They are never in the chat, in `changes.json`, or in what the agent is told.
- **An agent never changes its permission mode, nor this setting.** The tool has no word for either.
- **What the card shows is what is done.** Text with characters that don't show is refused (`AgentProjectChange.hidesText`). Instructions or models that changed while the card waited are left alone, and the agent hears so.
- **A skill's front matter is only a name and a description**, written by Aere (`ProjectChanges.file(of:)`), so a skill can't bring along what an agent may do unasked. Names of Aere's own skills are refused.
- **A tool is started once before it is added.** One that doesn't answer isn't added, and the agent hears why. One that wants a sign-in is added, and the person signs in to it in the project's settings.
- **Undo takes back only what the agent did.** What somebody changed since stays: instructions, a model, a tool's address or keys, a skill's text. An agent that runs keeps an undone tool until it starts next.

## Where things are

`<storage folder>/Project Kits/<project>/changes.json` (0600): the setting and the last 60 changes with what it takes to undo them. It goes with the project. Keys and sign-ins of an undone tool are only in memory: Put Back after Aere was started again brings the tool back switched off; its row says that the key has to be typed again, Edit… has the field for it, and saving switches it on.

| | |
|---|---|
| `Aere AgentKit/AgentProjectChange.swift` | the change itself, its words, the lines of a text that go and come. Shared with the iPhone and the Linux host |
| `ProjectChanges.swift` | whether to ask, make, undo, put back |
| `AgentProjectChangeCard.swift`, `AgentProjectChangeRow.swift` | the card and the line on the Mac |
| `ChangeAskView.swift`, `ChangeLine.swift`, `AgentsMay.swift` | the same on the iPhone |

## Not there

- Changing or removing a tool or skill that is there, and plugins from the marketplace: an agent says what it would do, and the person does it.
- A project on a [Linux host](linux-host.md) has no tools, skills or instructions of its own, so agents there don't get the tool.
- Chats outside projects: what they have is the agent's own, and Aere doesn't change an agent's settings.

## Tests

`ProjectChangesUnitTests` (who is asked, make, undo, put back, keys, what is refused), `AgentProjectChangeUnitTests` and `PhoneProjectSetupTests` in `phone/Kit` (words, lines, hidden characters, what a phone sends), `ContextBudgetUnitTests`.
