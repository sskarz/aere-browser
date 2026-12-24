# M18 Phase 4: Settings ▸ Agents, onboarding and credentials (settings area)

> **Superseded in part (Agents redesign PR 1, 2026-12-14):** the page is now four blocks (Your agents · Your own keys · What agents can do · More). "Agent programs on this Mac", Developer tools (the console capture switch), "Other AI services", "Show advanced settings" and Cursor are gone. See `docs/features/agents-redesign.md`.

Groundwork: `docs/features/m18-agents-groundwork.md`. Lessons #1500–#1524. E2E slot 4,
class `AgentSettingsE2ETests`.

## File split between the two streams

| Stream | Owns |
|---|---|
| settings-ui | `Aere Browser/Agents/Settings/*.swift` except `Accounts/`; `Aere BrowserE2ETests/Features/AgentSettings/AgentSettingsE2ETests.swift`, `AgentSettingsE2ETests+UI.swift` (+ any `+UI*.swift`); `Aere BrowserE2ETests/Harness/AgentSettingsFixtures.swift` |
| credentials | `Aere AgentKit/` (new files); `Aere Browser/Agents/Settings/Accounts/`; `Aere BrowserE2ETests/Features/AgentSettings/AgentSettingsE2ETests+Credentials*.swift` and `AgentOAuthFixture*.swift` |

The page embeds the Accounts section only through `AgentAccountsSectionView` (`init(frame:)`, `refresh()`,
`height(forWidth:)`, `onNeedsRelayout`).

(Sections below are filled in by each stream: what was built, ids, keys, tests, lessons.)

## settings-ui stream: Settings ▸ Agents page, detection, Connect, consent, sites, audit, onboarding row

Lessons #1500–#1511 and #1516–#1520 (this stream). E2E: `AgentSettingsE2ETests` (`AgentSettingsE2ETests+UI.swift`), fixtures
`Harness/AgentSettingsFixtures.swift` (fake CLIs, fake login shells, fake `AgentConnecting`, fake grants source).

### What was built (all in `Aere Browser/Agents/Settings/`)

| File | What |
|---|---|
| `AgentsSettingsPage.swift` | The page (`aere.settings.page.agents`): title, master switch `aere.settings.agents.enabled` + note, then the sections in order. Taller than the window: it is the document of the tabs view's scroll view (`aere.settings.pageScroll.agents`); its height follows its content (`measuredHeight`, set after each layout, the tabs view re-reads it). Sections stay on the page, dimmed and disabled, while Agents are off |
| `AgentDetector.swift` | `nonisolated` detection: login shell PATH (`$SHELL -l -c 'printf "%s\n" "$PATH"'`, 5 s), resolve `claude codex agy copilot claude-agent-acp codex-acp` (also in the installer folders, `alsoSearched`, beta 21), `--version` (3 s, killed). Children write to a temp file, not a pipe. Injectable `Environment` (shell, HOME, extra env, timeouts, fallback folders), `launchCount` |
| `AgentsInstalledSection.swift` | Installed agents rows + "Check again" |
| `AgentsConnectSection.swift` | Connect rows, preview card, Confirm / Cancel, Install skill |
| `AgentsProfileSection.swift` | Agent profile vs signed-in sessions (consent card), and the console capture section |
| `AgentsSitesSection.swift` | Folder grants (level / expiry menus, two-press remove, add by typing an origin) |
| `AgentsAuditSection.swift` | Audit log from `AgentServices.shared.audit` (newest first, ≤ 500 read / 100 shown, filter, Export JSONL = the store's `exportAudit` JSON Lines of the whole log, Export CSV = the filtered view, two-press Clear all) + `AgentAuditExport` (CSV) |
| `AgentsInlineCard.swift` | `AgentsInlineCardView` (guarded in-page card), `AgentsSectionView` (base), `AgentsLayout` |
| `AgentSettingsSeams.swift` | The test hooks (`AgentSettingsHooks`) and `AgentSettingsOrigin` (typed origins) |
| `AgentsOnboardingRow.swift` | The onboarding row (`OnboardingExtraRow`, registered by `AgentSettingsFeature.install()`) |

### Ids and keys

- Page: `aere.settings.page.agents`, `aere.settings.agents.enabled` (key `aere.agents.enabled`), `.note`.
- Installed: `.installed`, `.detectRefresh`, `.detectStatus` (value idle / checking / done / shellFailed), `.detectNote`,
  `.detected.<claude|codex|agy|copilot|claude-agent-acp|codex-acp>` (value `found:<path>` / `missing` / `checking` / `unknown`).
  (Beta 21) `agy` is Antigravity, which replaced Gemini CLI; it signs in with Google itself, so there is no "API key only" note.
- Connect: `.connect`, `.connectUnavailable`, `.connectStatus.<target>` (connected / notConnected / notFound / unknown),
  `.connect.<target>`, `.installSkill.<target>`, `.connectCard`, `.connectPath`, `.connectChange`, `.connectError`,
  `.connectConfirm`, `.connectCancel`, `.connectMessage`. `<target>` = `AgentConnectTarget.rawValue`.
- Profile: `.profile`, `.profileNote`, `.signedInSessions` (key `aere.agents.useSignedInSessions`), `.consentCard`,
  `.consentAgree`, `.consentCancel`, `.consentInfo`; the time is `aere.agents.signedInConsentAt`.
- Sites: `.sites`, `.sitesUnavailable`, `.sitesEmpty`, `.grant.<n>`, `.grantLevel.<n>` (items `….read` / `….act`),
  `.grantExpiry.<n>` (`….never|day|week|month`), `.grantRemove.<n>` (value `armed` after the first press),
  `.grantAddField`, `.grantAddLevel` (`….read|act`), `.grantAdd`, `.grantAddProblem`.
- Audit: `.audit`, `.auditUnavailable`, `.auditEmpty`, `.auditFilter` (`….all`, `….agent.<name>`), `.auditRow.<n>`,
  `.auditExportJSON`, `.auditExportCSV`, `.auditExportStatus`, `.auditClear` (two presses).
- Console: `.console`, `.consoleCapture` (key `aere.agents.consoleCapture`, **default on**, nothing stored for the default),
  `.consoleNote`.
- Onboarding: `aere.onboarding.agentsToggle` (off), `aere.onboarding.agentsNote`.

### Rules

- **Off rule:** while the master switch is off nothing runs. Detection, the connector's `targets()`, the grants and audit reads start
  only when the page is in a window and Agents are on (`AgentsSectionView.setAgentsOn` / `refresh`); results are reused for 30 s
  (`AgentsInstalledSection.staleAfter`) so the many settings notifications don't re-run them; a result that arrives after the
  switch went off is dropped. `AgentSettingsFeature.install()` registers nothing.
- **Detection:** the login shell is asked for its PATH because a Finder-launched app has launchd's short one. A shell that fails,
  doesn't exist or hangs gives a reason (`shellFailed` status, "Looked in the usual folders instead") and the fallback folders
  (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`) are searched. Only absolute PATH entries, regular executable files count.
  A program whose `--version` hangs is found without a version ("version didn't answer"). Under the XCTest host a test that
  forgets `AgentSettingsHooks.detectorEnvironment` gets an environment with no shell and no fallback: no login shell starts by accident.
- **Cards** (Connect preview, consent) ignore both buttons for the first 0.5 s (`AgentSettingsHooks.answerDelay`, counted in
  `ignoredPresses`); Esc cancels at once; nothing is written by a preview.
- **Consent:** turning the switch on only shows the card; the setting changes at Agree (`setAgentsUseSignedInSessions(true, consentAt:)`).
  Turning it off needs no card and forgets the time. Turning Agents off dismisses an open card.
- **Typed text** never appears in the audit log (the entry type has only a `detail` such as "typed 12 chars"); CSV cells starting
  with `= + - @` get a leading `'` so a spreadsheet doesn't run them.
- **Export** uses an `NSSavePanel` sheet in the app, `AgentSettingsHooks.exportDestination` under tests; files are written atomically, 0600.

### Wired to the Core (the Lead's requests landed on main)

| Request | Now |
|---|---|
| R1 grants / audit | Sites use `AgentServices.shared.grantEditor` (`AgentGrantEditing`: `storedGrants(profileID: nil)`, `setStoredGrant` insert-or-replace for level / expiry edits and typed origins, `removeStoredGrant`); a refusal (`AgentError`, e.g. a hard-blocked site) shows its message in `aere.settings.agents.grantAddProblem`. Typed origins go to the hidden Agent profile (`Workspace.agentProfileID`), else the first profile. Audit uses `AgentServices.shared.audit` (`AgentAuditReading`): `auditEntries(profileID: nil, before: nil, limit: 500)`, `exportAudit` for **Export JSONL** (`aere-agent-audit.jsonl`, the whole log, read from the store when pressed), `clearAudit(since: nil)` for **Clear all**. There is no per-profile clear, so the button says "Clear all" and clears every profile's log. CSV export stays (filtered view, formula-neutralised cells). `AgentSettingsGrantsSource` and the settings' own grant / audit types are gone; tests set `FakeGrantsSource` (conforms to both protocols, `install()`) on both slots and `resetUIStreamHooks()` sets them back to nil |
| R2 console capture | `AereSettings.shared.agentsConsoleCapture` / `setAgentsConsoleCapture(_:)` / `agentsConsoleCaptureKey`; `AgentSettingsConsole` deleted |
| R3 profile deleted | `AgentSettingsFeature.install()` sets `AgentProfileHooks.profileWasDeleted = AgentSettingsFeature.profileDeletedHook` (calls `AgentCredentials.shared.profileWasDeleted`; registered even while agents are off, it only forgets accounts). Test: a real second profile deleted through `Workspace.deleteProfile` loses its accounts, another profile's stay |
| R4 onboarding row | `AgentsOnboardingRow: OnboardingExtraRow`, factory appended once in `install()`. It sits at the preview column's width under the preview (test checks column, position, fit of the note, the form still fits). `onboardingDidFinish(completed:)` runs after the first-run browser window opened and also on a replay (no extra window); with the toggle on and `completed` it turns Agents on, selects the Agents tab and calls `showSettings()` (hook under tests), otherwise nothing changes |
| (Connect) `AgentServices.shared.connectors` | used directly; nil: "Connect isn't available in this build." |
| Safety's per-session `run` permission | not on main, not used |

### Tests (class `AgentSettingsE2ETests`, `+UI`)

`testPageIdsDefaultsOrderAndMasterSwitch`, `testDetectionFindsMissingAndHangingProgramsThroughTheLoginShell`,
`testDetectorSurvivesFailingMissingAndHangingShells`, `testNothingRunsWhileAgentsAreOff`,
`testConnectPreviewConfirmCancelGuardAndErrors`, `testSignedInSessionsConsentCard`, `testConsoleCaptureSwitchPersists`,
`testSitesGrantsEditRemoveAndAdd`, `testAuditLogFilterExportAndClear`, `testOnboardingRowBehaviour`; (`+Wiring`) `testOnboardingRowInRealCustomizePanel`, `testOnboardingRowOnReplay`, `testDeletingProfileRemovesItsAgentAccounts`, `testRefusedGrantShowsItsMessage`. Real `Process` runs of fake
CLIs (sh scripts printing a version, one `exec sleep`), fake login shells, real presses through the in-process driver, a real
Esc key event, real relaunches with the same storage id. Run: `tools/e2e.sh --slot 4 --wait -only-testing:"Aere BrowserE2ETests/AgentSettingsE2ETests"`.

### Untested

The real `NSSavePanel` sheet for exports; the real login shell and real installed CLIs (never touched by tests); the Settings window's
own resize when the page grows after load (the page scrolls; the window keeps the height it opened with); real Gemini sign-in rules
(nothing launches it); `AereAppController.showSettings()` from
the onboarding row (replaced by a hook under tests); the real grant store and audit log behind the two Core slots (Sessions area).

### Lessons (block #1500–#1511)

- **#1500** A page's `height()` is read by the tabs view on every layout and must not build a page that starts work: the measuring
  page has no window, and loads start only in a window (`refresh()` guards on `window != nil`).
- **#1501** Section ids must stay findable while Agents are off (dimmed, disabled), so a test can tell "off" from "missing".
- **#1502** A pipe from a child that hangs never reaches EOF while a grandchild holds it: detection writes the child's output to a
  temp file, terminates the child at its deadline and reads the file afterwards.
- **#1503** `--version` of a hung program must not block the page: each check is its own task with a 3 s kill; the UI never awaits it on the main actor.
- **#1504** A login shell can print rc-file noise: only the last non-empty line is the PATH.
- **#1505** `AereSettings.didChangeNotification` fires for every setting, so a section that loaded on every refresh would re-run detection constantly: loads are reused for 30 s and dropped when the switch goes off.
- **#1506** A guarded card needs the guard counted, not just applied (`ignoredPresses`), or a test can't tell "ignored" from "never received".
- **#1507** A disabled confirm button still receives `performClick` in tests without effect; `setControls(enabled:)` re-run after a render must not re-enable a button the card disabled on purpose (already connected).
- **#1508** The toggle must not flip to on when the consent card opens: set it back to the stored value and change the setting only at Agree.
- **#1509** The default for console capture is "on" with nothing stored: `object(forKey:) as? Bool ?? true`, not `bool(forKey:)`.
- **#1510** Two-press buttons keep their armed state in the accessibility value, so tests assert "armed" without reading titles.
- **#1516** An `NSTextField` reports its text as its accessibility value and ignores `setAccessibilityValue`: status rows use `AgentsValueLabel` (`accessibilityValue() -> String?`, set with `expose(value:)`).
- **#1517** A fake CLI that runs `sleep` must use `/bin/sleep`: the detector gives programs only the PATH the login shell reported, which in a test holds only the fake folders.
- **#1511** `ClosureMenuItem` already exists (BrowserWindowController.swift): a second class of the same name in the module fails the build.

### QA (settings-ui): bugs found and fixed

Tests: `AgentSettingsE2ETests+UIQA.swift` (`testQAOriginNormalizerRefusesHostileInput`, `testQADetectorEdgeCases`,
`testQAHangingChildIsKilledAndRapidChecksStartOneShell`, `testQAConnectRacesAndInterruptions`, `testQAConsentDoubleAgreeAndInterruptions`,
`testQAAuditHugeHostileEntriesAndExportFailure`, `testQASitesHugeHostileAndArmedStates`).

- **Origins:** punycode names (`xn--…`) and IPv6 were wrongly refused / accepted by the first normaliser, ports 0 and > 65535, empty labels
  (`a..b`, `.`), leading / trailing `-` and user names / passwords (silently dropped, so `google.com@evil.com` became `evil.com`) were accepted.
  Now: no userinfo, port 1–65535, valid labels, IDN → punycode, IPv6 checked with `inet_pton`.
- **Detector:** the shell's output kept only its first 64 KB, so a long rc-file banner (or a huge PATH) cut the PATH line: the shell's tail is
  kept now. Colour escape codes and control / bidi characters in `--version` are stripped.
- **Check again** pressed while a check ran started another shell + six programs each time: ignored while checking. After Agents went off and
  on again within 30 s the page stayed on "—" (the fresh result was reused although the check had been dropped): a new check starts.
- **Connect:** a preview that arrived after Agents went off showed a card with an enabled Connect button; confirm now needs Agents on, the
  connector that made the preview (a swapped `AgentServices.shared.connectors` drops the card with a note) and a not-already-connected
  preview; turning Agents off closes the card; a failure after Esc during apply was invisible (now a message).
- **Consent:** a second Agree (or Agree after the setting was turned on elsewhere) re-stamped the consent time; Agree is only valid on an open card with Agents on.
- **Audit / Sites:** a row is one line of ≤ 300 characters whatever the entry holds (newlines, bidi, 5,000-character fields); Sites draws ≤ 200 rows
  (`aere.settings.agents.sitesMore` says how many are left); armed Remove / Clear are forgotten when Agents go off.
- Lessons: **#1518** a normaliser that trusts `URLComponents.host` accepts what URL parsing tolerates (empty labels, userinfo): validate labels yourself.
  **#1519** `URL.host` returns punycode, `URLComponents.host` the decoded form. **#1520** A section that reuses a fresh result must still restart
  after a dropped check, or the page shows nothing after off/on.
- Untested / left: a child that forks a grandchild (`sleep` without `exec`) is orphaned after the kill (no process group); a program printing
  endless output for 3 s fills a temp file until killed; the real save sheet; accessibility of typed text in the add field (it is the user's own text).
### Active sessions (Lead integration, `m18-integration`)

`AgentsActiveSessionsSection` (between Sites and Audit log) lists the open sessions (`AgentServices.shared.sessions?.openSessionIDs`
→ `AgentSessionDirectory.session`), re-rendered on `AgentSessionDirectory.didChangeNotification`. Per session n:
`aere.settings.agents.session.<n>` (name; value = session id), `sessionRun.<n>` ("Allow run…" / "Stop run", value `off` / `on`),
`sessionFolders.<n>` (value = granted paths, one per line), `sessionAddFolder.<n>`, `sessionRevoke.<n>` (run off + every folder,
hidden when there is nothing to revoke); `aere.settings.agents.runCard` (`runAllow` / `runCancel`, guarded like the consent
card), `aere.settings.agents.sessionProblem` (a file chosen instead of a folder, a session that ended meanwhile),
`aere.settings.agents.activeSessionsEmpty`. Allowing `run` always goes through the card; stopping it and revoking are immediate.
Add Upload Folder… shows an `NSOpenPanel` (folders only) as a sheet on the Settings window; under tests
`AgentSettingsHooks.chooseUploadFolder` answers (reset in `resetForTests`) and without it the XCTest host shows no panel.
Both permissions are memory only and end with the session (`AgentSafety.sessionDidEnd`). Tests:
`AgentSettingsE2ETests+ActiveSessions.swift` (list, guarded run card incl. a session ending under an open card, per-session
scope, folders add / dedupe / cancel / file refused / revoke / dropped on close).

## Credentials stream: AgentCredentialStore, sign-ins, credential passing, Accounts section

### What was built

`Aere AgentKit/` (framework `AereAgentKit`, all types `nonisolated`; provider names, env var names and endpoints live only here):

| File | Contents |
|---|---|
| `AgentProviders.swift` | `AgentProvider` (raw value is part of the Keychain account, never rename), `AgentAccountCatalog` (the seven Accounts rows, Claude / Copilot notes, key shape checks, `hint` / `masked`, local model presets, `normalizedLocalURL`) |
| `AgentCredentialStore.swift` | `AgentCredential` (redacted `description`), `AgentAccountInfo` (no secrets), protocol `AgentCredentialStore`, `InMemoryAgentCredentialStore`, `KeychainAgentCredentialStore`, `AgentSecretAuthorizer` + `LocalAuthenticationAuthorizer` |
| `AgentLoopbackReceiver.swift` | NWListener bound to 127.0.0.1, one valid callback, wrong state / path refused without ending the wait, tiny HTML reply, timeout, cancel |
| `AgentOAuth.swift` | `AgentPKCE`, `AgentChatGPTConfig` / `AgentChatGPTSignIn`, `AgentOAuthRefresher` (actor), `AgentOpenRouterConfig` / `AgentOpenRouterConnect` |
| `AgentCredentialLaunch.swift` | delivery choice, plan builder, env scrubbing, `makeProcess` / `deliverStandardInput` |

App side, `Aere Browser/Agents/Settings/Accounts/`: `AgentCredentials` (picks the store, runs sign-ins, profile target, `profileWasDeleted`) and `AgentAccountsSectionView` (the section, same interface as the placeholder).

### Keychain store

Same shape as `KeychainPasswordStore`: private serial queue, login keychain (`kSecUseDataProtectionKeychain = false`), service = `AereBuildIdentity.current.agentKeychainServicePrefix` + profile id lower-cased, account `<provider>:<account>`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `kSecAttrSynchronizable = false`. The value is the credential JSON, `kSecAttrGeneric` the listing metadata (so `accounts(profileID:)` never reads a secret and never asks for confirmation). One `SecItemUpdate` replaces value and listing together; `SecItemAdd` only when nothing exists. Reading a secret asks the injected `AgentSecretAuthorizer` first (the app: `LAContext` `.deviceOwnerAuthentication`, one confirmation covers five minutes). It refuses to do anything under the XCTest host / `--ui-testing`; `AgentCredentials` then uses the in-memory store.

### Sign-ins (parameters)

- **ChatGPT**: authorize URL gets `response_type=code`, `client_id`, `redirect_uri=http://127.0.0.1:<port><path>`, `scope`, `code_challenge` (S256 of a 32-byte `SecRandomCopyBytes` verifier), `state` (24 random bytes), plus configurable extras. Exchange: form POST `grant_type=authorization_code` with `code_verifier`, ephemeral URLSession (no cookies / cache). Refresh: form POST `grant_type=refresh_token`.
- **OpenRouter**: `https://openrouter.ai/auth?callback_url=…&code_challenge=…&code_challenge_method=S256&limit=10&expires_at=<now+30d>`; the callback path is `/openrouter/<192-bit random>` because OpenRouter returns only `?code=` (the secret path takes the place of `state`); exchange: JSON POST `/api/v1/auth/keys` `{code, code_verifier, code_challenge_method}` → `{key, user_id}`.
- **Refresh serialization**: `AgentOAuthRefresher` runs read-check-refresh-save as one task per (profile, account); concurrent callers join it, a later caller re-reads the store and finds the rotated token. The rotated refresh token is saved before any caller returns.

### Unverified against the live services (no real accounts were used)

- ChatGPT: client id `dynamic_agent_client` (from the 2026-12-10 plan, in Git), the `auth.openai.com` authorize / token endpoints, the scope list, the extra `id_token_add_organizations` parameter and the redirect port 1455 (the port OpenAI's own CLI uses; its client registration decides what is accepted). All are in `AgentChatGPTConfig.live`; change them there only.
- OpenRouter: the docs show `limit` / `expires_at` on the code-creation endpoint (`POST /auth/keys/code`, management key); that the consent page honours them on its URL is unconfirmed. If ignored, the user sets them on OpenRouter's page and the key is simply unlimited by Aere; `metadata.limit` then overstates it. Check before shipping.
- Claude has no sign-in; Copilot is a note only.

### Accounts section ids

`aere.settings.agents.accounts` (+ `.caption` (accessibility help = profile name), `.claudeNote`, `.copilotNote`); per option `aere.settings.agents.account.<chatgpt|openrouter|anthropic|openai|gemini|openrouterKey|local>` + `.title .detail .status (value connected|notConnected|waiting) .problem .connect (title Cancel + value waiting while the browser is open) .field .save .remove (two presses, value armed, wears off after 4 s) .preset.<ollama|lmstudio>`. The key field is an `NSSecureTextField`; a saved key shows `••••` + its last four characters; the field is cleared on save. The section works on the front window's profile (not incognito), else the first visible profile; the caption says which.

### Wiring to the Core (done)

- R3 is wired (see above).
- Nothing else of R1, R2, R4 is used by this stream.
- Lesson **#1568** (overflow number, the block is full): `OnboardingCustomizePanel.extraRowFactories` is static and set once at launch; a test that replaces it must restore it, and a test that sets `AgentProfileHooks.profileWasDeleted = nil` leaves later classes without the credentials cleanup (restore `AgentSettingsFeature.profileDeletedHook`).
- The page (settings-ui) embeds `AgentAccountsSectionView`; nothing to change.

### Tests (`AgentSettingsE2ETests`, slot 4)

`testCredentialStoreRoundTripAndRemoveAll`, `testCredentialPassingScrubsEnvironmentAndKeepsSecretOutOfArguments` (real `Process` with a fake CLI script in a temp dir), `testSignInWithChatGPTAgainstFixtureServer`, `testConnectOpenRouterPKCEExchange`, `testRefreshTokensRotateOneRequestAtATime`, `testAccountsSectionSavesRemovesAndSignsInThroughRealControls`. Fixture: `Aere BrowserE2ETests/Features/AgentSettings/AgentOAuthFixture.swift`. Reset in `resetCredentialsStreamHooks()`. The Keychain store itself, `LocalAuthenticationAuthorizer` and opening the real browser are untested (tests must not touch them).

### Lessons

(block #1512–#1515, QA #1521–#1524; text for the Lead to add to `docs/bugs-and-lessons.md`)

- #1512 A loopback OAuth receiver must not end its wait on a bad request: a wrong state or path gets 400 / 404 and the wait goes on, otherwise any local process can cancel a sign-in; only the first valid callback is consumed, and the listener is cancelled in the same turn.
- #1513 Rotating refresh tokens need the whole read-check-refresh-save inside one task per account. Checking "is a refresh running" before an `await store.read` leaves a window in which a caller that read the old token starts a second refresh after the first finished.
- #1514 OpenRouter's callback carries only `?code=`, so there is no `state` to compare; use a random single-use callback path instead.
- #1515 An agent child must get `FileHandle.nullDevice` as standard input unless Aere pipes a secret into it, or it inherits (and may block on) the host's.

### Credentials stream QA (adversarial round)

Tests (same class, `AgentSettingsE2ETests+CredentialsQA*.swift`): `testLoopbackReceiverSurvivesHostileRequests`, `testLoopbackReceiverLifecycleEdges`, `testPKCEMeetsRFC7636`, `testSignInAgainstMisbehavingTokenEndpoints`, `testRefreshUnderConcurrencyFailuresAndCancellation`, `testStoreOddNamesRacesAndNoSecretsInListings`, `testCredentialPassingEdgeCases`, `testAccountsSectionUnderHostileAndRapidInput`. Helpers: raw BSD-socket client (`RawLoopback`), `HostileTokenServer`, `RotatingTokenServer`, `SlowSaveStore`, `SlowAuthorizer`. The Keychain store and `LocalAuthenticationAuthorizer` stay untested (tests must not touch them).

Bugs found and fixed:

| Bug | Cause | Fix | Test |
|---|---|---|---|
| Sign in with ChatGPT could never start in the real app | `NWListener(using:on: <fixed port>)` throws EINVAL when `requiredLocalEndpoint` also carries a port; the live flow uses port 1455, so it always ended in `couldNotListen` (port 0 worked, which is all the fixture tests used) | pin only the host (`port: .any`) in `requiredLocalEndpoint`; the port comes from `on:` | lifecycle: fixed-port receiver starts, answers, is unreachable from a non-loopback address; sign-in retry on a fixed port |
| A token endpoint redirect was followed | the ephemeral session had no delegate, so a 307 / 308 re-sent the code, PKCE verifier or refresh token to the `Location` | `AgentNoRedirectDelegate` per request | `testSignInAgainstMisbehavingTokenEndpoints` (301 / 307 sink never hit, also for OpenRouter's key exchange) |
| Token response read without a cap | `session.data(for:)` | stream bytes, 1 MiB cap, early refusal on `Content-Length`; 90 s resource timeout | 3 MB answer refused; slow answer times out |
| Writing the secret to a child's stdin killed Aere | child exited early, `write` on the pipe raised SIGPIPE (exit 141 reproduced in a scratch tool) | `F_SETNOSIGPIPE` on the write end | "a child that exits without reading" |
| A profile deleted during a sign-in or refresh got its account back | the save after the answer re-created the item after `removeAll` | `TombstoningAgentCredentialStore` (`markRemoved` from `profileWasDeleted`; a save in flight is taken back out) | sign-in racing `profileWasDeleted`; slow-save race |
| Loopback receiver: second `start()` leaked a listener, a cancelled receiver could start, a second `waitForCode()` orphaned the first wait or hung after the first finished, a flood of idle sockets was never limited, a repeated `state` / `code` (good one first) passed | missing guards | one listener, no start after finish, second concurrent wait refused, outcome always kept, 32 connections with the oldest evicted + 10 s per connection, duplicate query names refused, failed listener cancelled | lifecycle + hostile-request tests, 150 idle sockets |
| Sign-in cancelled while the listener started still opened a browser tab; a forced refresh joined a task that only returned the stored token (the 401'd one) | no cancellation check; join without checking `refreshed` | check before `openURL`; refresher tasks report `refreshed` and a forced caller starts its own | cancel-during-start; "forced refresh" with a slow confirmation |
| Local model address with port 0 / 99999 accepted; bare `API_TOKEN` / `SECRET_KEY` / `BEARER_TOKEN` variables were not scrubbed; `AgentLaunchPlan` printed the environment; env name `""` / `A=B` / NUL accepted; `expires_in` as a string ignored, 1e300 stored; Remove stayed armed after a new key was saved | validation gaps | each fixed in place | catalogue / launch / UI tests |

Lessons (for `docs/bugs-and-lessons.md`):

- #1521 A fixture that binds port 0 cannot prove the fixed-port path: `NWListener` rejects a `requiredLocalEndpoint` with a port plus `on: <port>` (EINVAL). Test the configuration the real flow uses (a free port found first, then asked for by number).
- #1522 A token endpoint session must refuse redirects (a 307 keeps the POST body) and cap what it reads; set `urlSession(_:task:willPerformHTTPRedirection:)` to answer nil per request.
- #1523 `FileHandle.write(contentsOf:)` on a pipe whose reader is gone raises SIGPIPE before it can throw; set `F_SETNOSIGPIPE` on the write end.
- #1524 A background save can outlive the thing it saves for: anything that stores a result after an `await` (sign-in, refresh) must be refused once its profile is deleted, and a write that was already running must be taken back.

Untested: the Keychain store and `LocalAuthentication` prompt, a real browser opening the sign-in address, the live ChatGPT / OpenRouter services, a real Intel / non-loopback network (the non-loopback reachability check skips without a second interface).

### Allowed agents (finish round, #1555)

`AgentsAllowedClientsSection`, between Active sessions and Audit log: the MCP / command-line clients remembered with "Always" (`AgentBridgeConsent.allowedClients`), sorted by name. Ids `aere.settings.agents.allowedClients`, `…allowedClientsEmpty`, `…allowedClientsNote`, `…allowedClient.<n>` (value = client id), `…forgetClient.<n>`. Forget removes the entry at once (no confirmation; taking a permission back is safe), only while Agents is on; the agent's next connection meets the consent card again; a connection already open keeps its session. Since #1660 the entries are Connect keys (`agent:<sha256>`, named by Connect), so another program can't claim one by its name; the note says only agents connected through Connect can be remembered and that connecting again gives a new key. Test: `AgentSettingsE2ETests+AllowedClients.swift`.

### Detector test timeouts (#1554)

`AgentFakeCLIs.environment` now defaults to a 10 s shell / 3 s version timeout (was 2 s / 0.6 s): a fresh fake-shell script's first exec is slow under full-suite load. Tests about the timeouts pass short ones explicitly.

## Review round (2026-12-11): consent identity (lessons #1660–#1667)

Settings parts of the bridge fix (details in `m18-agent-bridge.md`, same section title):

- **#1660** Connect gives each agent its own key (`env.AERE_CLIENT_TOKEN` in its MCP entry, since #2401 the path of the key's own file; only the SHA-256 is kept, under `aere.agents.bridge.clientTokens`); Connect again rotates it. "Connected" now also needs a key Aere issued. **Allowed agents** lists only key entries (`…allowedClient.<n>` value = `agent:<sha256 hex>`, label = the name Connect gave), and Forget removes the "Always" answer (the key stays known, so the agent asks again). Old name-keyed answers are dropped at launch. Note text `aere.settings.agents.allowedClientsNote`: "Agents you answered "Always" connect without the card. Only agents connected from Connect above can be remembered: each has its own key in its settings. Connecting one again gives it a new key and asks again; forget any you no longer use." Test: `AgentSettingsE2ETests.testAllowedAgentsListAndForget`.
- **#1662** "Install skill" also writes the `aere` wrapper next to `SKILL.md` (0700) with the agent's command-line key (since #2401 its file's path); the skill names the wrapper, not the helper. Test: `AgentBridgeE2ETests.testConnectInstallSkill`.

## Review round (2026-12-11): signed-in switch, watch mode, small leaks (lessons #1685–#1694)

- **#1685** "Let agents use my signed-in sessions" off now ends every session already using the user's profile
  (`AereSettings.agentsSignedInSessionsDidChange`, posted by `setAgentsUseSignedInSessions`; details in
  `m18-agent-safety.md`, same section). `AereSettings.agentsMayUseSignedInSessions` = switch on and a consent time.
- **#1688** `AgentSettingsFeature.profileDeletedHook` also drops the deleted profile's cached "Always" grants
  (`AgentSafety.profileWasDeleted`), so Settings ▸ Agents ▸ Sites no longer lists them until relaunch.
- **#1692 (perf #12)** Every `AereSettings.didChangeNotification` refreshed the whole page, and the Accounts section started a
  Keychain query each time, even with Agents off and the page in no window. `AgentsSettingsPageView.refresh` now refreshes
  Accounts only when Agents are on and the page is in a window (showing the page or turning Agents on reads them; the
  section still reads once when built and on credential changes while in a window). `AgentAccountsSectionView.refreshCount`
  for tests. Test `AgentSettingsE2ETests.testReviewAccountsRefreshOnlyInAWindowWithAgentsOn`.


## One list of agents (2026-12-13, lessons #1940–#1941)

Sanskar's report (beta): "Your agents" listed Claude Code, Codex, Antigravity and Cursor but not GitHub Copilot, while the
Agent pane's chooser listed GitHub Copilot but not Cursor. Root cause: Settings drew `AgentConnectTarget.allCases` (the
agents Aere connects for browsing by writing its MCP entry), the pane `AgentPaneAgentKind.allCases` (the agents whose chats
Aere hosts). Cursor has an MCP config but no chat protocol Aere speaks; Copilot's chats run over ACP but Aere has no
connector for its MCP config.

Now every list reads one roster, `AereAgent` in `Agents/Core/AereAgentRoster.swift`: Claude Code, Codex, Antigravity,
GitHub Copilot, Cursor, in that order, with their names, logos (`AgentBrandLogo`), "@" words, `connectTarget` (nil:
can't be connected for browsing) and `paneKind` (nil: Aere can't run its chats). `AereAgentRoster.merge(choices:statuses:)`
gives each agent one state from both detections: here or not from the chat detection (`AgentPaneLaunching.choices()`)
for agents Aere can chat with, from the connector for the others; connected from the connector. Its words
(`AereAgentState.line`: "✓ Connected", "Not connected", "✓ On this Mac", "Not on this Mac yet", "✓ Connected · chat needs
setup", "On this Mac · chat needs a one-time setup") are what both Settings and the pane show.

"Your agents" (`AgentsConnectSection`) now has a row for every agent, always (the "Not on this Mac: …" line is gone):

- `aere.settings.agents.connectStatus.<agent>` (agent = `claudeCode`, `codex`, `antigravity`, `copilot`, `cursor`): the
  roster's words; values as before (`connected`, `notConnected`, `connectedNeedsSetup`, `notFound`, `notInstalled`,
  `connecting`, `unknown`) plus `ready` (here, nothing to connect) and `needsSetup`.
- `aere.settings.agents.connect.<agent>`: "Connect", or "Set up" for an agent that isn't here when Aere can install it
  (the same one press as the pane's "Set it up": `AgentPaneLaunching.setUp`, Aere's own folder, no password; installing
  always takes a press), or for a missing chat part.
- `aere.settings.agents.limit.copilot`: "GitHub Copilot chats in the Agent pane, but Aere can't connect it for browsing
  outside Aere yet." (Aere doesn't write Copilot's config: no connector exists, and harness configs are only changed by
  the existing connect flow.)
- `aere.settings.agents.name.<agent>`: accessibility value = the roster's state value.

Advanced: no custom or other agents can be configured there. "Agent programs on this Mac" lists the roster agents'
programs and chat adapters under the roster's names (`AgentsInstalledSection.programAgents`), "Agents that connect
without asking" only agents connected through Connect. `AgentSettingsE2ETests+AgentLists` proves every program there
belongs to a roster agent.

The onboarding agents step's "Not on this Mac" line, "@agent" in the Command Bar (`AgentThreadCommand.aliases` from the
roster; "@cursor" gives one row, "Cursor: Aere can't run its chats yet" / "Use it in Cursor", short enough to show whole
in the bar; Return shows the full sentence as a notice, action `.agentCantChat`), "Hand to" and "Add a
Lead" (a disabled Cursor line when Cursor was last seen on this Mac) read the roster too.

Cursor's CLI (`cursor-agent`) was not installed on the build Mac, so whether it speaks a chat protocol Aere already
speaks couldn't be checked live; nothing was assumed and its pane row says Aere can't run its chats yet.

Tests: `AgentPaneE2ETests+AgentLists` (Settings and the pane side by side: same agents, order, names, logos and states;
Cursor's row; Copilot's Set up in Settings and the pane agreeing afterwards; "@cursor"; Hand to; the merge rules),
`AgentSettingsE2ETests+AgentLists`. Snapshots `agent-lists-{settings,pane}-{light,dark}.png`.
