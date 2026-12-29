# Settings ▸ AI Agents: how it works underneath

What the page shows (the four blocks), its words and its rules for keys: [agents-redesign.md](agents-redesign.md), "PR 1:
Settings". This page is what lies under it. **Ids are not listed here**: each file in `Aere Browser/Agents/Settings/` starts
with the ids, setting keys and accessibility values of what it draws. What an agent has (plugins, skills, tools) is a page of its own: [agent-plugins.md](agent-plugins.md). Lessons #1500 to #1524, #1554, #1555, #1568, #1660 to
#1667, #1685 to #1694, #1940 and #1941 in `docs/bugs-and-lessons.md`.

## Rules of the page

- **Off means nothing runs.** With the master switch off (`aere.agents.enabled`, the default) no detection, connector call, grants
  read, log read or Keychain query starts. Loads start only while the page is in a window and Agents are on; results are reused
  for 30 s because every setting's change refreshes the page; a result that arrives after the switch went off is dropped. The
  sections stay on the page, dimmed and disabled. `AgentSettingsFeature.install()` only registers closures.
- **Cards** (signed-in sessions, "Allow run…") ignore their buttons for the first 0.5 s (`AgentSettingsHooks.answerDelay`). Esc
  cancels at once.
- **Signed-in sessions:** the switch only opens the card; the setting changes at Agree, with the time. Off needs no card, forgets the
  time and ends every session that uses the person's own profile. `AereSettings.agentsMayUseSignedInSessions` = switch and time.
- **One list of agents:** Settings, the Agent pane, onboarding, "@agent" and Hand to all read `AereAgent`
  (`Agents/Core/AereAgentRoster.swift`). `AereAgentRoster.merge` gives an agent one state from both detections: here or not from the
  chats' (`AgentPaneLaunching.choices()`), connected from the connector.

## Finding the agents (`AgentDetector`)

- A Finder-launched app has launchd's short PATH, so the login shell is asked for its own: interactive first, its environment read after
  a marker, then once more without (5 s each; the last line that isn't empty, so rc-file noise does no harm). When both fail, the
  usual folders are searched instead; the agents' and package managers' own (`~/.bun/bin`, `~/.volta/bin` …) always are. Only absolute folders and regular executable files count.
- `--version` has 3 s per program; one that hangs is found without a version. Children write to a temporary file, not a pipe.
  Colour codes, control and bidi characters are taken out of the answer.
- Under the test host nothing real runs: without `AgentSettingsHooks.detectorEnvironment` there is no shell and no folder.

## Sites, activity and sessions

- **Sites** edits `AgentServices.shared.grantEditor`. A typed origin is normalised first: no user name or password, port 1 to 65535,
  valid labels, IDN to punycode, IPv6 through `inet_pton`. It goes to the hidden Agent profile. A refusal shows its own words. At most
  200 rows are drawn.
- **Activity log** reads `AgentServices.shared.audit`: 500 read, 100 shown, one line of at most 300 characters each. The log holds the
  length of typed text, never the text. JSON Lines exports the whole log, CSV the filtered view (cells that start with `= + - @` get a
  `'`); files are 0600. Clear all clears every profile's log.
- **Running now** lists the open sessions. Two permissions can be given only here, never by a tool call: `run`, through its card, and
  upload folders. Both live in memory and end with the session.
- **Agents that connect without asking** are the clients answered "Always", known by the key Connect gave them (`agent:<sha256>`), so no
  other program can claim one by its name. Forget makes the next connection ask; an open one goes on.
- Deleting a profile deletes its accounts and its cached site grants, also while Agents are off.

## Keys (`Aere AgentKit`, `AgentCredentials`)

- **Store:** the login Keychain, one item per profile, provider and account, only while unlocked and only on this Mac, never synced.
  The value is the credential; the listing (masked hint, last check) is a separate attribute, so showing the page never reads a
  secret. Reading one asks the person to confirm, once per five minutes. Under tests the store is in memory.
- `AgentProvider`'s raw values are part of the Keychain account: never rename one.
- **A write can outlive its profile:** a save that ends after the profile was deleted is taken back (`TombstoningAgentCredentialStore`).
- **OpenRouter's browser sign-in** (`AgentOpenRouterConnect`): PKCE, and a callback path with 192 random bits, because OpenRouter returns
  no `state`. The receiver (`AgentLoopbackReceiver`) listens on 127.0.0.1 only; a wrong path, a second code or a flood of connections
  gets an error and the wait goes on. The answer is read to 1 MiB at most and no redirect is followed. Projects' tools sign in with the
  same parts (`ProjectToolOAuth`).
- **The other sign-ins are the agents' own** (`AgentSignInSheet`; ChatGPT is Codex's, through `CodexAccount`). Aere never holds them.
- **Starting an agent with a key:** only OpenCode gets saved keys, in its environment (`AgentOpenCodeEnvironment.swift`); the person's own
  variables win. The other agents use their own login. `AgentCredentialLaunch.plan` could hand a key to one: to the direct child only,
  never in an argument or a file, with other key-like variables taken out.

## Known limits

- OpenRouter's docs show the limit ($10) and the end date (30 days) on another call. If its page ignores them, the key has no limit, while
  Aere still says that it has one.
- A program that forks before it hangs at `--version` leaves its child behind. One that prints without end fills a temporary file until it is
  stopped (3 s).
- Tests can't touch the real Keychain, its confirmation, the save panels, real logins or the live services.

## Tests

`AgentSettingsE2ETests` (files named for their part: `+UI`, `+UIQA`, `+Wiring`, `+KeysTable`, `+SignIn`, `+Credentials…`),
`AgentPaneE2ETests+AgentLists` for the one list, and `ProjectSignInUnitTests` for a token endpoint's answers. Fake programs, shells,
grants and services are in `Harness/AgentSettingsFixtures.swift`, `AgentOAuthFixture.swift` and `AgentServiceCheckFixture.swift`.
A test that sets a hook resets it (`resetForTests()`), and puts `AgentSettingsFeature.profileDeletedHook` back.
