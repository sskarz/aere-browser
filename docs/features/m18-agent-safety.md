# M18 Phase 2: agent sessions and safety

Phase 2 of M18 (hooks: `docs/features/m18-agents-groundwork.md`). Two streams meet in
`Agents/Sessions/AgentSessionContracts.swift`. This file has one section per area; the merge combines them.

## Sessions, Agent profile, marking, take over

Stream sessions-profile. Code: `Aere Browser/Agents/Sessions/` (`AgentSessionManager`, `AgentSession`, `AgentProfile`,
`AgentWindow`, `AgentMarking`, `AgentControl`). Tests: `AgentSafetyE2ETests+Sessions*.swift`, fakes in
`Harness/AgentSafetyFixtures.swift`. Lessons #1475-#1486.

### What it does

- **Off rule.** `AgentSessionManager.install()` (at launch) sets hooks and one `agentsEnabledDidChange` observer; nothing
  else exists while `aere.agents.enabled` is off. Switching on makes the Agent profile; switching off closes every
  session and the agent window. `openSession(for:)` throws `.agentsOff` while off.
- **Agent profile.** `AgentProfile.ensure(in:)`: a persistent profile "Agent" (an existing name gets " 2", " 3"…) with one
  Space "Agents", then `workspace.setAgentProfile(id)`. Reused from `agentProfileID` (meta `agent_profile_id`), never
  duplicated. Its own `WKWebsiteDataStore`: a cookie set by an agent tab is not in Personal's store and the reverse (test).
- **Sessions.** `AgentSession` is both `AgentSessionHandle` (bridge side) and `AgentSessionContext` (safety side). Each open
  session has a ring colour from `AgentSessionManager.palette` (distinct among open sessions).
- **Call pipeline** (every tool, `AgentSession.runSingle`): session open and Agents on → task idle roll (15 min,
  `AgentSessionContextRules.taskIdleTimeout`) → tab is the session's and not incognito (`.noSuchTab` / `.blocked`) → tab
  not paused (`.paused`, refused before safety is asked) → arguments valid → `AgentSafetyServices.checker.authorize`
  (nil checker = `.internalError`, fail closed) → pause re-checked (a grant card may have been up) → driver
  (`AgentServices.shared.driver`, nil = `.unsupported`) → `checker.audit(..., decision:)`. Refused calls are audited too
  (`denied:<code>: <message>`; a driver failure after authorization is `allowed;failed:<code>`). `tabs` needs no grant
  (`authorization: .notNeeded`).
- **Batch.** Arguments of every step are validated, then every step is authorized one by one; one refusal refuses the whole
  batch before the driver sees anything, and every step gets an audit row (the refused one with its reason, the others
  `denied:batch refused (step n)`). `navigate`, `tabs` and nested `batch` aren't allowed inside a batch; a batch runs on one
  tab.
- **navigate.** `authorizeNavigation(to:in:)` first (any scheme: safety refuses what it must), then a new agent tab (when
  `newTab` or the session has none) or `tab.load` on the existing one, then waits for the load (30 s; page failures are
  `.pageError`). A new tab is created with `load: false`, gets `agentControl` and the driver's `attach` before its first
  document, then loads: the navigation gate and the driver's scripts see the first page.
- **Where tabs live.** Default: the Agents Space, shown in one agent window per workspace (`AgentWindowCoordinator`):
  `AereAppController.openBrowserWindow()` then `performSwitch(to:)`; it is put behind the user's windows and the key window
  is restored (real app; under tests the app already orders it back). Reused while open, reopened when the user closes it
  (tabs stay in the Agents Space). With `agentsUseSignedInSessions` on **and** `agentsSignedInConsentAt != nil`, tabs open in
  the user's front non-incognito, non-agent window's profile and Space and are woken without being selected. Never an
  incognito workspace (`.blocked`, also when a private window is in front).
  **(2026-12-12) A pane chat's tabs live in the person's sidebar.** A session opened by the Agent pane
  (`openSession(for:homeWindow:)`, `AgentSession.homeWindow`) opens its tabs in that window's current Space, as normal
  sidebar tabs marked as the agent's (ring, chip), not selected, so the person clicks one to watch it live. They keep the
  hidden Agent profile's data store (`Workspace.openTab(..., dataProfile:)`; history is recorded under `tab.profile.id`,
  so the agent's visits stay out of the person's history) unless signed-in sessions are on. When the home window is gone
  (or for external MCP / command-line agents) tabs go to the Agents Space as before.
- **Occlusion.** Each agent tab's web view gets `WebKitTab.ignoreWindowOcclusion` so WebKit doesn't throttle a page whose window
  sits behind others (it is a static function; no Engine edit needed).
- **Marking** (`AgentMarking`, subviews of the slots): `aere.agentRing.row` (hand-drawn ring, session colour),
  `aere.agentRing.card` + chip `aere.agentChip` (label `aere.agentChipLabel` "<Agent> is browsing" / "Paused — you have
  control", button `aere.agentTakeOver` or `aere.agentGiveBack` (one button that switches id, title and action), `aere.agentStop`),
  `aere.agentPillCaption` (2026-12-12: always empty. It used to say "Paused — you have control" next to the sidebar's
  address bar, which read like a bug; the paused state shows on the chip and the dashed ring only), cursor `aere.agentCursor` (a pen nib, `AgentNibCursorView`, one per tab: each `showCursor` glides it there
  along a dotted red ink trail (≤ 0.18 s; the click never waits for it); a click rings the spot with a red loop,
  `action: .type` makes it write on the field and `.rest` moves it to where the typed text ends; it
  fades 1.2 s after the last one; no glide or loop and an instant removal under Reduce Motion / the test host). Decorators are called on every state change and update
  in place; `(slot, nil)` removes everything. A paused ring is dashed and faded.
- **Control** (`AgentControl`): `AgentInputHooks.userInput`: a real mouse or key press pauses that tab (take over, calls in
  flight for the tab end with `.paused`); Esc twice within 0.8 s stops (first Esc takes over). ⌘. (`stopRequested`) stops and
  returns true, unless the user already has control (then ⌘. stops the page as before). Stop = every tab of the session
  paused + task ends (`checker.taskDidEnd`, new `taskID`) + every in-flight call returns `.paused` "Stopped by the user" at
  once (`AgentSession.guarded`: the driver call is cancelled and abandoned, the waiting caller doesn't wait for a driver that
  ignores cancellation). Give back clears one tab's pause (same task).
- **Session end.** `close()` / `closeSession`: tabs leave agent control (`agentControl = nil`, marks go), `driver.detach`, tabs
  stay open, `checker.sessionDidEnd`; idempotent; later calls are `.noSession`. A pop-up an agent tab opens
  (`AgentNavigationHooks.tabDidOpenChild`) joins the session and is attached.

### Tests (`AgentSafetyE2ETests`, 16 + the class's install test)

Off refuses and creates nothing; navigate creates profile + Space + marked tab + agent window; window reopened after close;
cookie isolation both ways in the real data stores; signed-in sessions (with and without consent); incognito refused (also
with a private window in front); distinct colours; marking appears / cursor fades / goes with the session; a real
`clickDirectly` on the page pauses while the fake driver's real in-page clicks don't; Take over / Give back / Stop buttons
pressed through `pressElement` (a waiting call returns `.paused` in well under the driver's 30 s hold); ⌘. through the window's key
handling and Esc twice (injectable clock `AgentControl.uptime`); no checker fails closed, no driver is unsupported; every call
audited; batch refused whole; refused navigation opens nothing; disabling Agents closes sessions and the window; task id
changes after stop and after an idle gap.

### Known gaps / follow-ups (need Lead-owned files)

Closed by the Lead's Core additions (see "Adopting the Core additions"): the agent window is `openBackgroundBrowserWindow(spaceID:)`
and hidden-profile windows are never saved or restored.

### Lessons

- **#1475** `deliveringAgentInput` takes a synchronous body: a driver wraps the synchronous `NSEvent` dispatch, not an `await`.
  A script's own `click()` makes no `NSEvent`, so it never counts as the user's.
- **#1476** An `NSButton` press in tests is `performClick` (`TestDriver.pressElement`); a synthetic mouse-down through
  `window.sendEvent` would sit in the button's tracking loop waiting for a mouse-up that comes after it returns.
- **#1477** Decorators are called on every tab-state change, not once: look the subview up by identifier and update it, or
  every change adds another ring.
- **#1478** Refusing a paused call before asking safety keeps the audit honest (`denied:paused`) and means a grant card never
  appears for a call the user already stopped; the pause is checked again after the authorization await because the card may
  have been up for minutes.
- **#1479** A call that must end at once on Stop can't depend on the driver honouring cancellation: the pipeline resumes the
  caller itself (`OneShot` with a checked continuation) and cancels the driver task in the background.


(Phase 2, stream grants-enforcement. Lessons #1487-#1499.) Code: `Aere Browser/Agents/Sessions/AgentSafety.swift`, `AgentNavigationPolicy.swift`, `AgentGrants.swift`, `AgentGrantCard.swift`, `AgentHardBlocks.swift`, `AgentStrictMode.swift`, `AgentAuditLog.swift`, `Persistence/AereStore+Agents.swift`. Tests: `AgentSafetyE2ETests` (34, real WebKit, real card clicks).

## Grants
- An origin is `scheme://host[:port]`, lower-cased, default ports dropped, exact match (`localhost` is not `127.0.0.1` or `[::1]`). `act` implies `read`.
- Scopes: `once` (spent by the first call it allows), `task` (until the task ends or the task id changes), `session`, `folder` (`agent_grants`, per profile, "Always" = 30 days; expired = absent and deleted on read).
- (2026-12-16) Forget This Site (`AgentSafety.forgetSite`, rule `AgentOrigin.isForgotten`) removes grants of every scope and the leases for the site held in the forgotten profile or in the hidden Agent profile, and those to read the person's own page there in that profile. Other profiles keep theirs; a running task goes on and asks again at its next call there.
- A grant comes only from the Aere-drawn card (`aere.agentGrantCard`: `aere.agentGrant.read|act|deny|allow`, scope `aere.agentGrant.scope.once|task|session|always`) or from the user typing an address in an agent tab (`AgentSafety.userTyped`, read for the session). The card ignores presses in its first 0.5 s and on a swapped card, has no Return/Esc default, is never first responder, queues (8), times out to deny after 120 s, denies when its tab or session goes. An act card is asked only when read is held. A download card has no scope.
- The card is a subview of the agent tab's window root view (not the overlay slot): page content cannot draw over it, and it cannot collide with another overlay.
- (2026-12-23) "Always allow" is kept for the site and profile, for every agent; the card names one agent, so it says so (`AgentGrantCardView.alwaysNote`; `testACardWithAlwaysAllowSaysItIsForEveryAgent`).
- (2026-12-12) Two more uses of the same card, for the user-context tools (`docs/features/m18-agent-bridge.md` "User-context tools"): `page` asks the ordinary read card for the origin of the USER's front page, shown in the user's window (the user's tab is never made an agent tab, strict mode is not attached to it); `history` asks `AgentGrantQuestion.history` ("<Agent> wants to search your history"), stored under the reserved key `aere:history:<profile uuid>` (`AgentOrigin.historyKey(profileID:)`; the `page` key is `aere:page:<profile uuid> <origin>`, both keyed by the profile read): read only, Allow = session, Always allow = `agent_grants` like a site (30 days), left out of `grantedOrigins` (strict mode, frame filter), kept as it is by `setStoredGrant`, shown as "Your history" in Settings. Audit: `card history`, `history query len=N results=M (B bytes)`, `page https://host/path text=N B`, `browser front=… tabs=N (B) selection=N B`.

## Enforcement
- `AgentNavigationHooks.gate` (sync): main-frame navigation and redirect check hard blocks, then the read set (no grant: card for a navigation; a redirect hop, 2026-12-18 by Sanskar's call: covered when it stays on the site the tab was let go to (`AgentSafety.redirectStaysOnSite`: the same registrable domain by the Public Suffix List, `SiteIdentity`, and the same or a stronger scheme, so iana.org → www.iana.org passes and https → http never does), the new origin getting the same level and scope (a lease for a lease; an "always" grant is carried for the session only, so a page's redirect never saves a grant), one host on another port counting as another site unless both are the scheme's own ports; else a card like a navigation's. A server redirect WebKit doesn't put through the policy callback stops loading while that card is up and loads the hop's address again on Allow if nothing navigated meanwhile (after a POST it's refused, not asked). `navigate` doesn't finish while a card about its tab is up, and that time doesn't count toward its 30 s. The source is the origin the tab's main frame was last let go to, dropped on a refusal and with the tab's other state); a link into a new window with no target frame is normalized to a pop-up (deny without a card unless the destination is granted); subframes load (their actions are checked by frame origin); POST (any non-GET/HEAD, also in subframes) needs act on the destination (read-only destination: card, from a redirect or pop-up: deny); external schemes always deny; downloads always ask (a text file the agent itself opened on a site it may read is shown instead, 2026-12-22, `agent-reach.md`). A session's own navigation call leaves a 30 s lease so the load and same-origin redirects pass.
- `authorize(step)`: private window blocked; hard-blocked page blocked; read tools need read, act tools act (`scroll` = read, `key` = act); refs and fill fields are described by the driver (`AgentDriving.target` → `AgentTargetInfo`) and the frame origin must hold the level; password/card/one-time-code fields are blocked; a driver whose `target` throws `.unsupported` (Core's default) refuses type/fill and has clicks checked against the page's origin only (other errors such as `.staleRef` pass through); a single printable `key` is blocked (it could type into a password field; ⌥ + character, `+` and `Shift++` count, only ⌘ / ⌃ make a key non-printable; review round #1671), and the driver refuses any key that can type (a character, Space, Enter in a multi-line field) while a password / card / code field has focus; watch mode (banks, medical, government) refuses acts unless a person can see the tab's live page: a user's window on screen, the agent window only while it is key, or the monitor's lens showing it live and unfolded (never the off-screen input host; review round #1686, `AgentWatchMode`).
- Strict mode (the switch "Block other sites on agents’ pages" in Settings, off by default, 2026-12-24; sessions follow it at once and before each step, `AgentSafety.followStrictSetting`): a `WKContentRuleList` blocks third-party requests except granted origins (one `ignore-previous-rules` per origin, no regex alternation), compiled in a temp store under the storage root, recompiled on grant change. `WebContentServices` clears every rule list at each main-frame navigation start, and strict mode puts its list back in `AgentNavigationHooks.contentRuleListsDidReset`, in the same turn (the old one-main-queue-turn re-attach is gone).

## Hard blocks
One table in `AgentHardBlocks.rules`: `file:`, `about:` (blank main frame inert, blank/srcdoc in subframes), every non-http(s) scheme, payment paths and processors, OAuth consent, account security, extension stores. Hard blocks win over any grant, also when stored by hand in Settings (`setStoredGrant` refuses them).

### Checkouts
(2026-12-22, Sanskar's call; before, agents never opened one.) A shop's checkout (`AgentHardBlocks.isCheckout`: the rules marked `isCheckout`, with other payment words only after them, so `/checkout/payment` yes, `/payment` and `/billing/checkout` no) asks the person each time: "<Agent> wants to check out on <host>", Deny or Allow, never "Always allow". The code is `AgentSafety+Checkout.swift`.
- Allow is a pass for that checkout in that tab, not a grant. The shop's own grant, "Always" included, never covers its checkout. The pass covers the checkout's steps, the form that places the order, and frames of the same shop (or Stripe's checkout host) inside it. Elements in a Stripe checkout frame can't be used by the agent.
- It ends when the tab leaves the checkout, by a load or by an app's own address change (`addressDidChange`); when the address becomes another checkout's (`checkoutID`: Shopify's id, a Stripe page); 15 minutes after the Allow; and with the task, the session or a lent tab's return. Once the address says the order was placed (`isOrderConfirmation`: "thank-you", "order-received", "success", …) it only covers reading that page, so an offer there asks again. While the form that places the order is on its way to another page, the agent may read but not press anything (`leavingSince`), and isn't asked about again. The agent opening a checkout address itself always asks anew.
- It is asked at the gate (a link, a form, a redirect), by `navigate`, and by any call on a checkout page the tab reached without a load. In a batch each step is checked when its turn comes.
- Until the Allow nothing of the page reaches the agent, and an action under way stops: `AgentDriveGuard.pageBlock` is asked before each input and before an action's reply describes the page (hard-blocked pages too), and after a read. `tabs` names such a tab by its site only.
- Password, card, card code and one-time-code fields stay refused, `run` is refused there, a pop-up to a checkout is refused, and wallets (Google Pay, PayPal), `/payment`, `/payments`, `/pay/` and `/billing` pages are still never opened. So is a checkout on a site watch mode covers (banks, health, government; a shop with such a word in its name counts too). The `page` tool and lending a tab still refuse checkouts.
- Known limits: a shop that sells without a checkout address (a one-click button, `/checkout.php`, `#/checkout`) isn't noticed, as before; an app that never changes its checkout address, or whose confirmation address has none of the known words, could take a second order within the same pass; a sign-in between the Allow and the checkout that takes over 5 minutes asks again; a shop whose checkout moves to another host asks a second time.

### Uploads

(Sanskar's pick, 2026-12-23: "Ask me for each file".) `select <file field> <full path>` puts a file into a page's file field:

- **In a folder the user shared** (Settings ▸ Agents, per session): at once, as before.
- **Any other file:** a card first, one per file: "<Agent> wants to upload “resume.txt” to example.com", with the folder it is in
  (`AgentGrantQuestion.upload`, `AgentSafety.askUpload`). Allow is for that file, that site and that one upload; it is kept
  nowhere and there is no "Always allow". Deny, no answer for 120 s, Stop or taking the tab over: nothing goes in. The card goes when the agent's call is cancelled or the agent quits. On a tab the
  person lent, where shared folders don't count, every file is asked about.
- **What the card says is what happens.** A link is asked about as the file it leads to. The site is the one of the frame the
  field is in. After the answer the field is looked up again (another page or site by then: nothing is uploaded), and when the
  page takes the files (`AgentDriver.answerOpenPanel`) each path must still lead to the same file, unchanged (`File.stamp`: inode, size, date), and the page asking must be
  of the site on the card. A page that opens a file chooser by itself still gets nothing.
- **Not asked:** a path that isn't a file, or two files for a field that takes one. The agent hears that at once.
- **Audit:** `card upload <file> <site>` with the answer.

## Launch grants (Dev only, agent benchmark)
(2026-12-18) `--agent-grant-origins=<origin>,<origin>,…` pre-grants sites for one launch so the agent benchmark (`tools/agent-bench`, `aere_side.py`) runs without a person answering cards. Code: `Agents/Sessions/AgentLaunchGrants.swift`, one hook in `AgentGrants.coverage` / `grantedOrigins`, read at launch by `AgentBridgeFeature.install`. Tests: `AgentLaunchGrantsUnitTests`, `AgentSafetyE2ETests+LaunchGrants`.
- **Dev only.** Compiled only with `AERE_DEV` (the Dev flavor in either configuration: the bench copy is a Release build of the Dev flavor, so not `#if DEBUG`); at run time also refused unless `AereBuildIdentity.isDev` and the bundle id is `com.sanskarthapa.Aere-Browser.dev`, `…dev.bench` or a play-test copy `…dev.playtest<10 hex>` (whole id). `tools/make-aere-browser-dmg.sh` refuses a Release app that contains the switch.
- **Only the named origins.** Each entry is lower-case `http://` or `https://`, then `127.0.0.1`, `localhost` or `[::1]`, then an optional port 1–65535; nothing else (no path, trailing `/`, query, user, wildcard, other host). Any bad entry, an empty list, more than 16 entries or the switch given twice refuses the whole switch. Origins are matched exactly (`AgentOrigin`): another port, scheme or loopback spelling is not covered.
- **Only this launch.** Held in memory (`AgentLaunchGrants.active`), never written to the defaults, `agent_grants` or Settings; a launch without the switch holds nothing. It isn't shown in Settings and Forget This Site doesn't remove it.
- **Only the pre-approved client.** At launch exactly one Connect key must be known (`aere.agents.bridge.clientTokens`) and answered "Always" (`aere.agents.bridge.allowedClients`); none or several refuse the switch. The grant then covers sessions whose client id is that key's `agent:<sha256>` through the same way in (MCP or command line), and only while the key is still known and allowed (revoking or reconnecting ends it). Unverified programs, other keys and the Agent pane see the normal card.
- **Never over a hard block.** The grant is read + act (`AgentCoverage(level: .act, scope: .session)`) and enters only through `AgentGrants.coverage`, which `authorize`, `authorizeNavigation` and the gate consult after hard blocks: blocked pages (payment, OAuth, security), password / card / one-time-code fields, private windows and watch mode still refuse; a checkout still asks on its own card every time (the grant never answers it); downloads still ask on their card (the gate asks before looking at grants); an upload from outside the folders shared in Aere's UI still asks for each file. The `page` key (the "read your page" card for the person's own tab) is covered read only, for the same origins and client, as that card's Always allow would; `history` and lent tabs are never covered.
- **One line at launch** (`agent-launch-grants` log category): the origins, the client's name, way in and id prefix, or why the switch was refused. Audit rows of calls it covers read `allowed` with scope `session` (no separate marker yet).

## Audit log
`agent_audit`: one row per call and per gate decision. `action` is built by `AgentAuditText` only: `type b7 len=12 field=text`, `fill 3 fields (text, text, text)`, `navigate https://host/path` (no query, fragment or credentials), `find len=N`, `run js len=N`, `gate redirect https://host/path`. Decisions: `allowed`, `allowed:same site as <origin>` (a covered redirect hop), `denied:<reason>`, `asked:<read|act|deny>`. Private windows leave a row with no address. Pruned after 30 days (when Agents turn on, then daily while on). Read, page, export (JSON Lines) and `clearAudit(since:)` for Clear Browsing Data.

## Lessons (grants, enforcement, hard blocks, audit)
- #1487 `WKContentRuleList` has no regex alternation: `(/|$)` made the whole list fail to compile and strict mode silently blocked nothing.
- #1488 `NSView.hitTest` takes superview coordinates; a flipped content view needs the theme frame's conversion (test click helper).
- #1489 A policy callback for a link into a new window has no target frame: gate it as a pop-up, not a navigation, or the page can raise cards.
- #1490 A download from a granted origin must still ask.

## The two halves together (QA, after the merge)

Sessions (`AgentSessionManager`, `AgentSession`) and safety (`AgentSafety`) were built apart against fakes and first compiled
together in the QA stream. What changed because of it, and what is now decided:

- **`run` is off by default.** A script in the agent world can set a password field's value or click anything, so it bypasses
  every field hard block. `authorize` refuses `run` (also as a step of a batch, which refuses the whole batch) with
  `.blocked` ("run is off for this session; the user can allow it in Settings > Agents") unless Aere's own UI called
  `AgentSafety.setRunAllowed(true, for:)`; there is no tool-call path to it. Even when allowed it needs `act` on the page's
  origin. The allowance ends with the session. (Settings ▸ Agents needs a row that calls it; none exists yet: Lead item.)
- **A refused load is not a success.** When the gate refuses a main-frame load or a redirect hop of a session's own `navigate`
  (an ungranted hop, a hard-blocked page), `navigate` now throws `.blocked` with the gate's reason instead of replying
  "ok navigate <the refused address>". `AgentSafety.mainFrameDenial(for:since:)` carries it from `didDecide` to the session.
- **Stop while a card is up** returns `.paused` (the denied card used to surface as `.notGranted`): a call whose task id
  changed while it waited maps its error to `stoppedByUser`.
- **One card per (session, origin, level).** Five concurrent calls that need act on the same site used to stack five
  identical cards; they now wait for the first answer and re-check the grant (a `once` answer is spent by its call, so the next
  one asks again). A waiter whose session ended meanwhile gets `.noSession`, no card.
- **Where the card shows:** in the window the person is looking at, when an agent asks (2026-12-23: it was
  the tab's own; the agent window never comes forward by itself, and a card in it ran out its 120 s unseen). When they go to
  another window, or close the one the card is in, the card goes along and its buttons wait their 0.5 s again
  (`AgentGrantPresenter.placeAgain`). A checkout asked about away from its page has "Show page", so the order can be
  looked at first. A question of a tab that no call of the agent works on, or did in the last 3 s, is the page's own doing: it stays in its
  tab's window, so a page can't put questions over the person's own. A page has two such questions
  waiting at most; when a call starts on the tab, one about the tab's own page comes to the person too (a `navigate` waits for it).
- **Which card goes first:** what a call itself asks for, then what a page asks while a call works on its tab, then what a page
  asks by itself. One that is up goes back in the queue for one before it, and a full queue drops one of a page's for it, so a
  page that asks and asks can't keep an agent's own question from the person (`AgentGrantPresenter.Asker`).
- **Check, then use (TOCTOU).** `authorize` describes every ref (and every step of a batch, every field of a fill) right before
  the driver call, each time; nothing is cached between calls. Between the describe and the driver's own action only one
  main-actor hop remains, and the driver's own re-check of the element it types into is the driver area's to keep. A
  batch of [text field, password field] is refused whole and none of it reaches the driver; a text field that turned into a
  password field between two calls is refused on the second.
- **Card spam:** a page that navigates 50 times to an ungranted origin gets one card up, 8 waiting, the other 41 denied
  (an agent's own question still gets in, and goes first); the main thread keeps running; closing the tab denies the waiting cards.
- **Origins:** credentials are not part of an origin; `http://127.0.0.1:P@evil.example/` is `evil.example`; case and a trailing
  dot are normalized; default ports are dropped; `127.0.0.1`, `localhost` and `[::1]` and different ports are different
  origins; punycode and Unicode spellings map to a valid host. `javascript:`, `data:`, `blob:`, `file:`, `about:` (except the
  inert main-frame `about:blank`), `view-source:`, `ftp:`, `ws:`, `mailto:` and a host-less address are refused before any tab,
  card, window or driver call.

### Tests added by QA (`AgentSafetyE2ETests`, 18 → 68 in the class)

| File | Test | What it proves |
|---|---|---|
| `+Integration` | `testRealPathCardReadThenActThenPasswordRefused` | Real sessions + real safety: ungranted navigate shows the card, a real press on Read loads, marks up, act card in the person's window and going along with them, password / card / code fields refused and audited, typed text nowhere in the database, rows carry session id and agent name |
| | `testPopupJoinsTheSessionsTabs` | Ungranted pop-up doesn't open; granted pop-up joins `tabs()` through `tabDidOpenChild` |
| | `testStopEndsTheTaskAndItsGrants` | ⌘. ends task grants, keeps session grants, next call `.paused` |
| | `testStopWhileACardIsUp` | Card goes, call returns `.paused`, no request reached the server |
| | `testCloseSessionEndsGrantsAndUnmarks` | Session grants gone, marks gone, tab stays |
| | `testDisablingAgentsClosesEverything` | Card, sessions, window, waiting call |
| `+Adversarial` | `testRunIsRefusedUnlessAllowedByAereAndNeedsAct` | `run` default off, batch refused whole, allowed still needs act |
| | `testTypeIsCheckedEveryTimeAndBatchesAreRefusedAsAWhole` | Re-describe every call, flipped field refused, [text, password] batch / fill refused whole |
| | `testCardSpamIsBoundedAndClearedByClosingTheTab` | 1 shown + 8 waiting + 41 denied, responsive, cleared |
| | `testPageAndKeysCannotAnswerTheCardAndEarlyPressesAreIgnored` | Page script, real Return / Space / Esc / Tab with the page focused, press in the first 0.5 s |
| | `testOriginSpellingsNeverBorrowAnotherOriginsGrant` | Credentials, case, dot, ports, loopback spellings, IDN |
| | `testNonWebAddressesAreRefused` | Twelve address kinds, nothing opened |
| | `testRedirectChainEndingUngrantedIsRefused` | granted → granted → another site: a card; Deny = `.blocked`, gate row `asked:deny`, call audited as failed |
| | `testRedirectToAnotherSiteAsksAndAllowCarriesOn` | the same chain, Allow: the call lands on the last hop, one card |
| | `testSameSiteRedirectIsCoveredWithoutACard` | a.agents.localhost → b.agents.localhost: no card, same level on the new origin (an always grant carried as session), row `allowed:same site as …` |
| | `AgentRedirectSiteTests` (unit) | same registrable domain, scheme and port rules: www, two-label suffixes, github.io, IPs, another port of one host, https → http |
| | `testLeaseIsNotSharedAcrossSessions` | A `once` lease belongs to its session |
| | `testTwoSessionsDoNotLeak` | Grants, stop, pause, tab ownership per session |
| | `testRapidCallsShareOneCard` | Five concurrent calls, one card |
| | `testCloseSessionWhileADriverCallIsInFlight` | Call ends at once with `.noSession` |
| | `testAuditAtTenThousandRowsAndPrivateRows` | 10k rows: page, JSON Lines export (no typed text) and prune quick; private rows have no address |

The sessions tests (`+Sessions*`) run with the navigation gate off (`AgentRig`): their fake checker grants nothing, so the real
gate would wait for a card on every first load (14 of them timed out after 30 s when the halves first met).

### Gaps (not built)

- **Known since the 2026-12-11 review, not fixed:** stored consent and grants have no integrity check, and a client allowed with
  Always never expires (`AgentBridgeConsent.allowedClients`); the socket falls back to `/private/tmp` when the other paths are too
  long (`AgentSocketPath.fallback`; the peer's signature is checked either way). The Connect key is briefly in `claude mcp add`'s
  arguments. "Started by" can be faked by a parent that `exec`s a signed program: information only. Card fields labelled only by
  CSS or a picture count as text. From the same list, not looked at since: strict mode by registrable domain, reuse of the
  loopback receiver's port, idle MCP connections, a limit on calls at once per connection and on the audit's rows, keys pressed
  into a child frame of another site that has no grant.
- **Cross-origin iframe text: closed for read, find, batch and action diffs** (Lead integration, `m18-integration`). `read`,
  `find` and `batch` get the session's readable origins as `allowedFrameOrigins` (a batch: every origin the session holds plus
  each step's authorized origin); before `click` / `type` / `fill` / `select` / `key` / `scroll` / `wait` / `inspect` the
  session calls `driver.setFrameFilter(allowed, for:)` (`AgentSession.diffingTools`), so a tab that was never read is
  filtered too. Proven against the REAL driver in `AgentSafetyE2ETests+FrameFilter.swift`. Left as a documented rule:
  `screenshot` is pixels and shows an ungranted frame that is on screen; it needs read on the page's origin. `run` needs act
  plus the user's per-session permission.
- ~~**Taking over a tab doesn't clear an open card**~~ closed: take over dismisses that tab's open and queued cards, and the waiting
  call returns `.paused`.
- ~~**Settings ▸ Agents has no switch for `run`**~~ closed: Settings ▸ Agents ▸ Active sessions (`AgentsActiveSessionsSection`)
  has Allow run… (guarded card) / Stop run, Add Upload Folder… (NSOpenPanel; `AgentSettingsHooks.chooseUploadFolder` under
  tests) and Revoke per open session; `AgentSafety.uploadFolders(forSession:)` lists them and `AgentSessionDirectory.didChangeNotification`
  (posted by `AgentSessionManager` on open / close) keeps the list current. Still open: an audit export row with a 10k-row guard.
- ~~Timing of the describe → driver action gap~~ closed in the review round (#1670): the driver re-checks the field kind right
  before focusing and in the turn the text goes in.

### Lessons (QA)

- **#1480** A fake checker that grants nothing plus the real navigation gate = every first load waits for a card. Tests of
  one half against a fake of the other must switch the other half's hooks off, not just fill its slot.
- **#1481** `navigate` waited for "loading finished" and reported ok even when the gate cancelled a hop on the way (the tab's
  `url` already showed the refused address). Success needs the gate's own word, not the tab's state.
- **#1482** Cancelling a pending question (Stop) resolves it as a denial; the waiting call must report why it was cancelled
  (stopped), not what the denial means (not granted).
- **#1483** Every call asks its own question: N concurrent calls = N identical cards. Serialize by (session, origin, level) and
  re-check the grant after the wait.
- **#1484** `run` is the one tool that can do what the field blocks forbid; a hard block per tool is only as good as the
  tools that remain.
- **#1491** A driver that can't give a ref's frame origin makes safety refuse everything on it (fails closed), so a test driver
  must read the real DOM (type, autocomplete, `location.origin`) instead of returning a stub.
- **#1492** WebKit keeps asking the gate for every `location` change while the first card is up: 50 changes = 50 questions;
  the bound is the presenter's (1 + 8 queued), and the rest are counted denials (`overflowDenials`).
- **#1493** With no tab yet there is no agent window to draw the first grant card in: it goes to the user's front window.

## Adopting the Core additions (main @ 565ef47)

Requests landed and what changed in Sessions:

- **Types.** The local stand-ins (`AgentRefTarget`, `AgentRefFieldKind`, `AgentTargetDescribing`, `AgentSafetyStoredGrant`) are
  gone; code and tests use Core's `AgentTargetInfo`, `AgentFieldKind`, `AgentStoredGrant`. Refs are described with
  `driver.target(tab, ref:)`; `.unsupported` (the default) fails closed as before, other errors pass through.
- **Settings slots.** `AgentSafety` conforms to `AgentGrantEditing` (`setStoredGrant` is `async throws`: it throws `.blocked` for an
  origin that isn't http(s) and for hard-blocked sites; a saved edit refreshes the strict lists of live sessions in that
  profile) and `AgentAuditReading`; `install()` fills `AgentServices.shared.grantEditor` / `.audit`, `resetForTests` clears
  and re-installs them and also nils the test overrides of `AgentDataHooks`.
- **Frame filter.** `read` passes `allowedFrameOrigins` = every origin the session holds in its profile (once / task /
  session / unexpired folder) plus the origins the call itself was authorized for (so a `once` grant spent by this very call
  still lets its page through), computed per call after `authorize` (`AgentSafetyChecking.readableOrigins(on:session:including:)`).
  Grants added later appear in the next read. Never nil.
- **Hooks.** `AgentNavigationHooks.userTypedAddress` → `AgentSafety.userTyped`; `.contentRuleListsDidReset` → strict mode adds
  its list to the controller WebKit is rebuilding. Data: `AgentDataHooks.clearAgentActivity` stays nil, so Clear Browsing Data's
  "Agent activity log" goes through `AgentServices.shared.audit` (tested through the real card).
- **Agent window.** `AgentWindowCoordinator` calls `AereAppController.openBackgroundBrowserWindow(spaceID:)`; the open-then-order-back
  and key-restore fix-up is gone.
- **Upload folders.** `AgentSafety.wireDriver(_:)` sets `driver.uploadFolders` (on install when a driver exists, whenever a session
  uses the driver, and before the driver's first `attach`). `AgentSafety.grantUploadFolder(_:for:)` / `revokeUploadFolders(for:)`
  are the only ways in (Aere's UI; no tool call reaches them): session scope, memory only, folders only, standardized with
  symlinks resolved, dropped at `sessionDidEnd`. Default `[]`: the user is asked about every file ("Uploads" above).
- **Take over.** `AgentSession.takeOver` tells the checker (`tabWasPaused`), which denies that tab's open and queued cards; a
  waiting call whose tab is paused reports `.paused`, not `.notGranted`.

### Tests added (`AgentSafetyE2ETests+Adoption.swift`, 68 → 76)

`testReadPassesTheGrantedFrameOrigins` (granted page in, iframe origin out, later grant appears, spent `once`),
`testTargetUnsupportedFailsClosedAndStaleRefPassesThrough`, `testGrantEditorAndAuditAreInstalledInTheServices` (+ hook reset),
`testClearBrowsingDataClearsTheAgentLogThroughTheSlot` (real card), `testTypedAddressHookGrantsReadForAnAgentTabOnly`,
`testAgentWindowIsOpenedInTheBackground`, `testUploadFoldersAreGrantedByUIOnlyAndPerSession`,
`testTakeOverDismissesTheTabsGrantCards` (open and queued). Changed: `testPageAndKeysCannotAnswerTheCardAndEarlyPressesAreIgnored`
(real keys in an agent tab are the user's input, so the user takes over and the card goes; keys still never answer it).

### Tests added (Lead integration, `AgentSafetyE2ETests+FrameFilter.swift`)

`testSessionFindNeverReturnsUngrantedFrameText` and `testSessionBatchAndClickDiffsLeaveUngrantedFrameOut` (real sessions, real
safety, the real `AgentDriver`, `/agent/int-frames` with a never-granted `localhost` iframe; find / batch / click on tabs never
read; an unfiltered driver call is the control), `testSessionPassesReadableOriginsToFindBatchAndActions` (recording driver: find,
batch and each diffing action get the set; screenshot doesn't touch it).

### Lessons

- **#1490** Real key events in an agent tab's page count as the user's input and take over: once take over dismisses cards, a test
  that sends keys "to the page" with a card up sees the card go. Assert that nothing was granted, not that the card stayed.

### Attention hooks in sessions (M18b)

Sessions feed the agent monitor (`Agents/Monitor/AgentAttention*.swift`, see `docs/features/m18-agent-monitor.md` "Attention
signals"): `AgentSession.navigate` / `runSingle` / `runBatch` / `tabs` are wrapped by an `AgentAttentionCall` (begin after the
checks that matter, end with the result or error), `AgentGrantPresenter` marks a session as needing the user while its card is
on screen, `setPaused` / `giveBack` / `stop` / `closeSession` tell the model, and `AgentMarking` shows the row dot and passes the
cursor to the monitor. One behaviour change: `handoff` is no longer a guarded call. Taking over the tab used to cancel the
handoff call itself (`takeOver` cancels every call in flight on the tab), so the agent got `.paused` instead of the plain
"The user has control of this tab" text; it now runs outside `guarded` and returns that text.

QA round: the grant card's attention need is cleared in every way the card can end (answer, timeout, take over, Stop, session
close, tab closed, Agents off); a queued card does not count until it is on screen, and the Dock badge counts sessions, not
cards. See `docs/features/m18-agent-monitor.md` lessons #1615-#1620.

## Review round (2026-12-11): fields

Findings of the M18 security / correctness review about sensitive fields, page text outside the fence and developer data.
Tests: `AgentSafetyE2ETests+Fields.swift` (8, real sessions + real safety + the REAL driver on real pages and frames).

- **#1670 The field kind was checked once, before the action.** `AgentSafety.authorize` asked `target(...).fieldKind`, but a
  batch is authorized whole before its first step runs and a single call can wait up to 120 s on a grant card; `typeInto` /
  `fillOne` only looked at `type == "password"` to hide the echo. A one-page sign-in (`[type email, click Next, type secret]`,
  Next turning the same `<input>` into `type=password` + `autocomplete=current-password`) typed the secret. Fix: the driver
  asks the classifier again (`AgentDriver+Actions.swift` `refuseIfSecret`) before clicking the field, `prepareText` /
  `afterText` (`AgentActionScript.swift`) ask it in the same JS turn as `insertText` (also after `focus()`, whose handlers run
  synchronously, and for whatever element has focus then), and the last character's real key press is preceded by both
  checks. `.value` inputs (`type` / `fill` on date-like fields) are checked too. The refusal is the policy's own error, now
  `AgentError.sensitiveField` (Core). `AgentTargetScript` remembers a field as a password in any direction (to or from
  `type=password`, or through `current-` / `new-password` autocomplete), scans the document at injection and observes
  `autocomplete` as well as `type`. Test `testBatchRefusesAFieldThatBecameAPasswordAfterAuthorization`.
- **#1671 `key` could type into a sensitive field.** `isPrintableKey` treated any ⌥ combination as non-printable (⌥a types
  "å"), and `"+"` / `"Shift++"` split into an empty last part; `Space` was never checked. Rule now: only ⌘ / ⌃ make a key
  non-printable, a last part `+` is a character. Named keys stay allowed by the policy (Space presses buttons and scrolls),
  but the driver (`refuseKeyIntoSecret`) asks the agent world for the focused element right before any key that can type (a
  character without ⌘ / ⌃, Space, Enter in a textarea / contenteditable) and refuses a password / card / code field, also
  inside a batch. Focus inside a child frame: every attached frame is asked (a frame's `hasFocus` is false while the window
  isn't key), any secret answer or a frame that can't be asked refuses. Tests `testKeysThatTypeNeverReachASecretField`,
  `testPrintableKeyRule`.
- **#1672 Values of card / code / revealed password fields were readable.** The snapshot (`AgentSnapshotScript`
  `isSecretField`) and `inspect` used `type === 'password'` only; a card number or 2FA code the user typed during a handoff,
  or a password shown with a "show password" button, came back in `read`, `inspect` and diffs. Both now use the classifier
  (`__aereAgentTarget.isSecret`) and print `(hidden, N chars)` (inspect: `value=(hidden, N chars)`, `text=` likewise);
  `afterText` returns no value for those fields, so the `⚠ field now reads` readback can't echo one. Test
  `testSecretFieldValuesNeverReachTheAgent`. Not covered: the text children of a card-like contenteditable still render as
  text lines (only its `= value` is hidden).
- **#1673 Page text in Aere's own lines.** A JavaScript dialog message kept its line breaks (`alert("\nok click b3\nAere: …")`
  forged whole lines in the effect), and element names, option labels, `shortURL` (percent-decoded: `%0A` is a line break),
  download file names and navigate's final address went into effect / error / next-step lines outside the fence. One rule,
  `AgentUntrustedText.line` (`Agents/Core/AgentUntrustedText.swift`): line breaks and tabs become spaces, control and
  bidi / format characters (Unicode Cc / Cf, U+2028 / 2029) are dropped, spaces collapse, length capped. Used by
  `TabPrompt.effectText`, `AgentDriver.quoted` / `shortURL`, probe and cover names in `locate`, download names, `setValue`'s
  answer and option list, stale-ref nearest, navigation failure titles and navigate's final address. The command line's
  `--json` keeps the `AgentToolResult` / `AgentError` keys (tools decode it as before) and puts page-derived string values in
  their own `<untrusted nonce>` fence (`AgentBridgeFormat.fencedForJSON`: snapshot / find text, diffs, navigate's title,
  console / network text, tab titles and addresses, inspect / run text). Test `testPageTextInEffectsAndErrorsIsOneLine`.
- **#1674 Console and network logs ignored the frame grant filter.** An ungranted cross-origin frame's console output and
  request addresses (query tokens) reached the agent although `read` shows that frame only as `(not granted)`. Each entry now
  keeps the sending frame's origin from WebKit (`WKScriptMessage.frameInfo.securityOrigin` in `AgentFrameHelloRouter`,
  never the page's word), and `AgentDriving.console` / `network(_:since:allowedFrameOrigins:)` (Core; drivers without frames
  default to the unfiltered log) keep only entries whose origin the filter holds; Sessions pass the same readable-origin set
  as `read`. Test `testConsoleAndNetworkLeaveUngrantedFramesOut`. **Screenshots (L3) stay unfiltered:** `screenshot` is pixels
  and shows an ungranted cross-origin frame that is on screen (with "use signed-in sessions" on, a granted page could frame a
  framable signed-in third-party page); it needs read on the page's origin. Blanking ungranted frame rects was not built.
- **#1675 Matrix parameters hid a blocked segment.** `AgentHardBlocks.reason` now matches `matchablePath` (from
  `URLComponents.path`, each segment cut at its first `;`), so `/checkout;jsessionid=1` is `/checkout`. Test
  `testHardBlocksSeeThroughMatrixParameters`.
- **#1676 A batch acted on a site it wasn't authorized for.** Every step is authorized against the page the batch starts on;
  a `click` that navigated to another (read-granted) origin let later ref-less steps (`key Enter`, `Space`, `scroll`) act there
  without an act grant. The driver's batch now stops after a step that moved the main document to another origin (an allowed
  main-frame navigation since the batch began, recorded by `AgentGateObserver` with `isMainFrame`, or the committed address;
  a load in flight is waited for ≤ 2 s): `error batch stopped after step N of M: the page moved to another site (…), and the
  remaining … were checked only against …`. Test `testBatchStopsWhenTheSiteChanges`.
- **#1677 Folds without an element.** A container whose aria node isn't an element (a shadow root, a fragment) could fold its
  items with no line or `L` ref to unfold them; such containers no longer fold. The fold threshold is "more than 15" items
  (16+), as this area's driver doc says; `docs/development.md` item 37's "15+" is one off.

## Review round (2026-12-11): signed-in switch, watch mode, small leaks (lessons #1685–#1694)

- **#1685 Turning off "Let agents use my signed-in sessions" left running sessions in the user's profile.** The setter only
  posted `didChangeNotification`; `AgentSession.usesSignedInSessions` / `profileID` are fixed at open, so a connected client
  kept acting with the user's cookies (a command-line session is renewed by every call). `setAgentsUseSignedInSessions` now
  also posts `AereSettings.agentsSignedInSessionsDidChange`; `AgentSessionManager` closes every session with
  `usesSignedInSessions` when `agentsMayUseSignedInSessions` (switch on **and** a consent time) is false (`closeSession`:
  agent control cleared, cards cancelled, calls in flight answered). Belt and braces: `AgentSession.preflight` refuses such a
  session with `noSession` "This session ended: the user turned off signed-in sessions for agents." whenever the switch or
  the consent is missing. Agent-profile sessions go on. Tests `testReviewSignedInSwitchOffEndsSignedInSessions`,
  `testReviewSignedInSessionRefusedWithoutConsentInPreflight` (both failed before).
- **#1686 Watch mode counted the agent window as "in front".** `isInFront` was "selected tab of a window with `isVisible`";
  the agent window is ordered behind the user's windows but `isVisible`, and its tab is always its selection. Now
  `AgentWatchMode.isInFront` (new `Sessions/AgentWatchMode.swift`) looks at where the tab's live web view is: a user's
  (non-agent, non-private) browser window that is on screen; the agent window only while it is the key window and on screen;
  the monitor panel only while `AgentMonitorController` lends this web view to the lens and is not folded; never the
  off-screen input host (`aere.agentOffscreenHost`) or another window. "On screen" = `isVisible`, not miniaturized,
  `occlusionState` contains `.visible`; it is the seam `AgentWatchMode.isOnScreen` (windows are ordered back and occluded
  under the XCTest host; reset by `AgentWatchMode.resetForTests()`, called from `AgentSessionsFeature.resetForTests()`).
  Split panes count (their web views are in the window). Tests `testReviewWatchModeAgentWindowIsNotInFront` (agent window
  and off-screen host refused, user window accepted / refused when not on screen),
  `AgentMonitorE2ETests.testReviewWatchModeAcceptsTheLiveLensOnly` (lens live: a watch-mode act passes; folded: refused);
  `testWatchModeNeedsTheTabInFront` now sets the seam.
- **#1687 A task act grant wiped a held session read grant.** `AgentGrants` kept one memory entry per origin, so (read,
  session) was replaced by (act, task) and `taskDidEnd` then dropped it (and the converse lost the session read when the
  task ended). Entries are now kept per origin **and scope** (`once` / `task` / `session`), the strongest level per scope;
  `coverage` answers from session, then task, then once; `consume` removes only the once entry; a broader grant that covers
  an unused once grant drops it; `taskDidEnd` keeps only session entries. Test `testReviewTaskActGrantKeepsSessionReadGrant`
  (failed before).
- **#1688 A deleted profile's "Always" grants stayed in the cache** (the rows cascade in the store, but Settings ▸ Agents ▸
  Sites listed them until relaunch and editing one failed on the foreign key). `AgentSettingsFeature.profileDeletedHook`
  (what `AgentProfileHooks.profileWasDeleted` holds) now also calls `AgentSafety.profileWasDeleted` →
  `AgentGrants.profileWasDeleted`. Test `testReviewDeletedProfileFolderGrantsLeaveTheCache` (failed before).
- **#1689 Per-tab bookkeeping in `AgentSafety` was never purged** for closed tabs (`fieldKinds` / `frameOrigins` /
  `authorizedOrigins` of a call that ended before its audit, `mainFrameDenials`, `gateNotes` of a card whose `didDecide`
  never came). `AgentSafety.purgeTabState()` keeps only tabs that are open and agent-controlled (gate notes by their tab key
  prefix); it runs in `sessionDidEnd` (after `AgentSession.end` cleared its tabs' control) and when a session forgets closed
  tabs (`AgentSession.pruneClosedTabs`). `tabStateCounts` for tests. Test `testReviewPerTabSafetyStateIsPurged`.
- **#1690 (perf #9) Attention caret.** `AgentAttentionMarksView.isOnScreen` treated an ordered-out window as on screen
  (meant for a panel not shown yet), so the 2 Hz caret blink kept running with the monitor hidden. It now counts a window
  that was visible once and is ordered out as off screen (`wasShown`, reset when the view moves to another window); the blink
  timer has `tolerance = 0.1`. Test `AgentMonitorE2ETests.testReviewCaretStopsBlinkingWhenOrderedOut`. Not done: boiling the
  working mark only while a call is in flight (a design change for the monitor area).
- **#1691 (perf #10) Unbounded driver bookkeeping.** `AgentSnapshotScript.pruneRefs` (runs past 20,000 refs) now also drops
  `descOf` entries of refs that left `byRef`, except the newest 5,000 (a stale-ref answer still names those).
  `AgentGateObserver` keeps absolute marks (`base` + `events.count`): `begin()` returns the action's mark, `end(_:)` takes it,
  and events below the lowest mark still in use are dropped, so overlapping actions of several sessions don't grow the list.
  Tests `AgentDriverE2ETests.testReviewRefDescriptionsArePrunedWithTheirRefs`,
  `testReviewGateObserverTrimsBelowTheLowestLiveMark`. Not done: a global cap on MCP resources across connections.


## Review round (2026-12-11): adversarial QA (security)

Attacks on the fields fixes (#1670–#1677) and the consent-identity fixes (#1660–#1667) with real sessions, real safety and
the REAL driver. Tests: `AgentSafetyE2ETests+QAReview.swift` (4), `AgentBridgeE2ETests+QAReview.swift` (3; bridge findings in
`m18-agent-bridge.md`, same section title). Every test below failed before its fix.

- **#1653 A password revealed in a child frame before the agent's first call there was readable.** Cause: since #1697 a child
  frame runs only the hello stub at document start; the classifier (`AgentTargetScript`, with its "was a password" memory)
  comes with the first call, and its scan sees only fields that are `type=password` then. A sign-in frame where the user typed
  and pressed "show password" (`type=text`) before that call read as a plain text field, value included. Fix: the stub
  (`AgentPageFeature.childStubSource`) remembers password fields from the frame's start: a `MutationObserver` filtered to
  `type` / `autocomplete` (old value `password` / `current-` / `new-password`) and capture `focusin` / `input` listeners (also
  through open shadow roots via `composedPath`), all removed on disarm; `__aereAgentStub.wasPassword(el)` is asked by the
  classifier (`stubSaw`). Test `testQARevealedPasswordInAChildFrameBeforeTheFirstCallStaysHidden` (value `(hidden, 13 chars)`,
  typing refused).
- **#1654 A CSS-masked password field was a text field.** `<input type=text style="-webkit-text-security: disc">` (a home-made
  password / PIN field that keeps browsers from offering to save it) shows dots to the user but was classified `text`: its value
  came back in `read` and the agent could type into it. Fix: a computed `-webkit-text-security` other than `none` makes a
  typable element a password (`isMasked`). Test `testQACSSMaskedFieldIsAPasswordField`.
- **#1655 The one-line cap counted characters.** `AgentUntrustedText.line` cut at `limit` Swift `Character`s, and one
  character can carry any number of combining marks: a download name or decoded address of "a" + 20,000 × U+0301 passed whole
  (one 40 KB effect line outside the fence). Fix: at most `limit × maxScalarsPerCharacter` (8) scalars are read (the rest is cut
  with "…"), and each kept character keeps at most 8 scalars (flags and accented letters unchanged). Test
  `testQAOneLineCapHoldsAgainstCombiningMarks` (also NEL, U+2028 / 2029, bidi isolates, ZWJ, BOM).
- **#1658 "Show password" that swaps the element.** A re-render that replaces the password `<input>` with a new `type=text`
  one carrying the value left nothing for the per-element memory. Fix: the classifier and the child stub also remember the
  `id` and `name` of every password field of the document (≤ 200), and a text input with one of them is a password. Test
  `testQASwappedRevealedPasswordStaysHidden`.

**Ideas that held** (tried or read, no change): bidi / NEL / U+2028 / zero-width characters in effect lines (dropped);
quotes in dialog text (`"` → `'`); console / network of frames that navigate between logging and reading (each entry keeps
the origin it was logged from), `about:blank` / `srcdoc` children (WebKit gives them their parent's origin, so an ungranted
parent's child stays out), `data:` and sandboxed frames (opaque origin: dropped under a filter), workers (read, not run: their console and
requests never reach the agent world); a page can't post console entries as another frame (WebKit's `frameInfo`); batch
origin check vs same-origin `pushState` / redirects (same origin, the batch goes on, as it should) and `window.open` (a new
tab, the batch's tab didn't move); keys into a secret field focused inside a child frame (every frame asked, unknown =
refused); `fill` / `select` of hidden fields (`hidden` inputs aren't typable; a `<select>` isn't text).

**Not fixed (deferred, needs a Core change):** named keys (`Tab`, `Enter`, `Space`, arrows) need act on the page's origin
only. `Tab` can move focus into a cross-origin child frame the agent holds no grant for, and `Enter` / `Space` then press its
buttons (a ref there would have needed the frame's grant). A fix needs the driver to report the focused frame's origin at
press time and the session to pass the act-granted origins (batches move focus between authorization and the press).
Still heuristic: card / code fields whose only label is drawn by CSS or an image are `text`; text children of a card-like
contenteditable still render (#1672).

**Lessons**

- **#1653 A lazy engine needs an early witness.** When a frame's script comes on demand, anything it must have watched from
  the start (a field that was a password) has to be recorded by the part that runs at document start, however small.
- **#1654 Classify by what the user sees.** `type=password` is one way to mask a field; `-webkit-text-security` is another,
  and the user can't tell them apart.
- **#1655 Cap scalars, not characters.** A grapheme is unbounded in bytes; a length rule meant to bound output must count
  Unicode scalars (or bytes).
- **#1658 Remember fields by name as well as by element.** Frameworks re-render instead of mutating; an element-keyed memory
  forgets across a swap.

## Review round (2026-12-11): orchestrator's merge check

- **#1706 A page's own hop after the destination loaded failed the agent's `navigate`.** `AgentSession.navigate` turned any main-frame denial since the call began into "Aere refused this navigation". With the event-driven wait (#1647) and the later QA changes, `AgentSafetyE2ETests.testCardSpamIsBoundedAndClearedByClosingTheTab` (a page that sends `location.href` to an ungranted site 50 times right after loading) got the overflow denials of the page's own navigations before `navigate` returned, and failed every time in isolation. Fix: once the tab's committed address is the destination (fragment ignored, `AgentSession.sameDocumentAddress`), later denials belong to navigations the page started and don't fail the call; a denied destination or redirect hop still does. The test passed 8 of 8 repeats after the fix.

## Lending a tab to an agent (2026-12-18)

Until now an agent only clicked and typed in tabs it opened itself. The person can now hand **one of their own tabs** to a
running agent: right-click the tab in the sidebar ▸ **Let an Agent Use This Tab** ▸ the agent. Choosing that tab is the
person's consent for it. Code: `AgentSessionManager.lend(_:to:)`, `lendRefusal(for:)`, `lendChoices()`;
`AgentSession.lentTabIDs` / `adoptLent` / `takeBack`; `AgentSafety.userLent`; the menu in
`BrowserWindowController+SidebarMenus.swift` (`agentLendEntries`). Tests: `AgentSafetyE2ETests+LendTab.swift`.

- **The menu.** The submenu lists the open sessions, oldest first, named as the monitor names them (a second "Claude Code"
  reads "Claude Code · 2"); with none it holds one disabled "No agent is running". There is no entry in a private window,
  with Agents off, on a tab an agent already uses (its own or one lent to it), on a folder, note or Sketchbook, or on a page
  agents may never open (not http(s), or hard-blocked). Identifiers: `aere.menu.lendTab`, `aere.menu.lendTab.<n>`,
  `aere.menu.lendTab.none`, `aere.menu.takeTabBack`. A refusal shows as a page notice and leaves the tab alone.
- **Handing it over** follows `openAgentTab`'s steps for a new tab: `agentControl` set (with `lentTabID` = the tab's own
  id), `adoptLent` (noted as lent, then `adopt`), `AgentSafety.wireDriver`, `driver.attach` (a failed attach takes the tab
  back at once), then `tab.wake()` and `WebKitTab.ignoreWindowOcclusion`. The tab keeps its window, Space, folder and its
  own website data; nothing moves it to the Agents Space or under a project's thread (`ProjectSpaces` uses
  `AgentSession.ownTabIDs`, which leaves lent tabs out).
  `lend` refuses private tabs, a tab with `agentControl` already set, hard-blocked or non-web pages, an ended session and
  Agents off.
- **What the agent may do.** The tab gets **read** on its current origin for the session (`AgentSafety.userLent`, the
  same audit row as typing an address in an agent tab, `userTyped`). Acting still asks the usual Allow card. The agent
  finds the tab with `tabs` (it lists every live tab of the session); no prompt or instruction is added.
- **Grants are kept per lent tab (review, 2026-12-18).** A lent tab runs on the person's own, signed-in data, so the
  grants the session already holds must not reach it. `AgentControlState.lentTabID` marks a lent tab (and the tabs its
  pages open, below); `AgentSafety.lentKey(tab)` reads it, and `ensure`, `authorize`, `authorizeNavigation`, the gate
  (`decide`, `askForNavigation`, `carryGrant`), `readableOrigins` and `userTyped` pass it to `AgentGrants` as `lentTab`.
  On such a tab ONLY the grants kept for it count (`AgentGrants.lentEntries`, per session and lent tab): the read from
  lending it, an address the person typed there and the cards answered there. The session's own memory grants and the
  profile's "Always" grants never apply, so acting there asks even when the session may act on the same site in its own
  tabs. Cards about a lent tab show no **Always allow** (`AgentGrantCardView(offersAlways:)`), and an "Always" answer that
  reaches `record` anyway is kept as a session grant for that tab, never stored for a profile. `run` is refused on a lent
  tab whatever the session's setting, and the session's upload folders don't apply there (`uploadFolders(for:)`): every file is asked about.
  Strict mode's list (one per session) lets the session's and its lent tabs' origins through (`AgentGrants.strictOrigins`).
- **Pop-ups from a lent tab.** A tab a lent tab's page opens runs on the same data, so `AgentSessionManager.tabDidOpenChild`
  adopts it as lent too (`adoptLent`; its `lentTabID` is the lent tab's, copied by `WebKitTab.inheritAgentControl`): it
  shares that tab's grants, is never one of `ownTabIDs`, is never closed with the session, and has its own **Take This Tab
  Back**. (Review 3) It inherits the lent tab's pause but not `personHasControl`: only a pop-up the person's own click
  opened while they browse the lent tab is theirs too (`decide` notes a user-initiated pop-up in `personOpenedPopups`,
  `AgentSafety.tabDidOpenChild` reads it); any other is gated until the person clicks or types in it. **Give back** on the
  lent tab also gives back the tabs its pages opened (`AgentSession.giveBack`), so none stays gate-free.
- **A call with no tab.** `resolveTab(nil)` uses the session's newest own tab, and a lent tab only when the session has none.
  `navigate` with no tab never loads a lent tab: with no own tab it opens a new agent tab, so the person's page is never
  taken elsewhere unless the agent names the tab.
- **The person's protections stay.** A lent tab still asks "Leave this page?" (beforeunload) when the person closes it,
  closes its window or quits, and when a navigation would leave a page they typed in: `WebKitTab+BeforeUnload.swift` and
  `LeavePageGate.tabsThatMayAsk` skip only the agent's own tabs (`WebKitTab.isAgentsOwnTab`).
- **Getting it back.** Take over / Give back and Stop work as on any agent tab (Stop pauses it; it stays open). **Take This
  Tab Back** in the tab's menu calls `AgentSession.takeBack`: calls waiting on the tab end (`.noSuchTab`, also one waiting
  on its card, `ifStopped`), its grant cards go, `agentControl` and `agentAwakeUntil` are cleared, the input host lets its
  web view go, the driver detaches, strict mode's list comes off it (`AgentStrictMode.detach(_:session:)` through
  `AgentSafety.tabWasReturned`), and the tab stays open where it is; the agent's next call on it is `.noSuchTab`. The tabs
  its pages opened go back with it, open. The grants kept for it go once no tab is under them (also when a lent tab
  closes). When the session ends (`AgentSession.end()`), a lent tab is unmarked like the others but is **never** in the
  list `BrowserWindowController.closeEndedAgentTabs` closes, even for a pane chat's session; the person keeps it, open.
  The session's end drops every grant kept for its lent tabs (`AgentGrants.sessionDidEnd`).
- **Leases per lent tab (review 2).** A lease (the 30 s pass a navigation the session was allowed gives the load and its
  same-origin hops) is kept per session AND lent tab: `AgentSafety.leases` for the session's own tabs, `lentLeases` per
  lent tab. `hasLease` / `setLease` take `lentTab` (`lentKey(tab)`) in `decide`, `carryGrant`, `ensure(leasing:)`,
  `askForNavigation` and `userTyped`, so the agent's own tab going to a site never lets the person's tab load it without a
  card (nor the other way round). A lent tab's leases go with its grants (`tabWasReturned`), at the task's and the
  session's end, and with Forget This Site.
- **The person's own browsing (review 2).** While the person uses their lent tab themselves, the agent is paused there
  (a click or a key in the page takes over; the Take over / Pause buttons and Stop pause too): `AgentSafety.isPersonBrowsing`.
  (Review 3) It needs `AgentControlState.personHasControl`, set only when the PERSON paused the tab
  (`AgentSessionManager.userDidInput` and `takeOver(tab:)` call `AgentSession.takeOver(_:byPerson: true)`; `stop()` sets it
  on every tab) and cleared on Give back. The agent's own `handoff` pauses the tab with it unset, so the gate stays on
  until the person actually clicks or types in the page (which sets it, though the tab was paused already). A redirect of a
  main-frame load the gate let through while the agent had control (`AgentSafety.agentMainFrameLoads`) is still gated
  after the person takes over mid-load; the load itself isn't stopped.
  The gate (`decide`) then lets everything the tab does through as on any tab of theirs (main-frame loads, redirects,
  forms and POSTs, pop-ups including the synchronous `resolveNow` paths of ⌘-click / middle-click / `target=_blank`,
  downloads and other apps' links go on to the normal handling), with no card and nothing recorded: no grant, no lease.
  (Review 3) None of it goes into the agent audit log (`didDecide` skips `personBrowsingNote`): the addresses are the
  person's, not the agent's activity. An address the person types there grants nothing either (`userTyped`), a card
  answered while the lent tab is paused (or after it went back) records no grant (`askForNavigation`), and a call that was
  waiting (`ensure`'s `stillHoldsTab`) ends `.paused` once the tab is paused, raising no card. The tab stays lent (marking, `lentTabID`); after Give back the agent's next call there is
  checked against the lent tab's own grants as ever, so reading a site the person went to asks.
- **Calls waiting on a lent tab (review 2).** `ensure` re-checks after each wait (the folder load and the wait behind
  another call's card): a cancelled call ends, and a call whose lent tab went back to the person (or to another session)
  ends `.noSuchTab` ("The user took this tab back."), so it raises no card and records nothing; the same check runs after
  its own card is answered. `AgentGrantPresenter.showNextIfNeeded` refuses a queued card whose tab the asking session
  controlled when it asked but no longer does.
- **Forget This Site and other profiles (review 2).** A lent tab's grants are about its own profile's data, which may not
  be the session's (a signed-in session lent a tab of another profile). `AgentGrants` keeps each lent tab's profile
  (`lentProfiles`, from `userLent` / `record` / `userTyped`) and `forgetSite` matches its grants and leases on it.
- **Tests** (`AgentSafetyE2ETests+LendTab.swift`, review): the session's own act and a profile's "Always" don't cover a lent
  tab (the card shows, without Always, and its answer is kept for the tab only), `run` and upload folders are refused there;
  a pop-up from a lent tab is lent and goes back with it; take back drops the tab's grants and strict list and ends a call
  waiting on its card as `.noSuchTab`; `navigate` / a call with no tab never take the lent tab while the session has its own;
  ending a pane chat's session keeps a lent tab open even when its row has the shape `closeEndedAgentTabs` closes.
  Review 2: an own tab's lease doesn't open the lent tab (its page going there still asks); the person's own click to
  another site in their lent tab passes with no card and grants nothing, and the agent's read there asks after Give back;
  a call waiting behind a lent tab's card raises no card after take back. Review 3: after the agent's own `handoff` a
  script navigation to an ungranted site still raises the card (and the person's later click makes it theirs); a pop-up
  the person opened is given back with the lent tab and gated again.
