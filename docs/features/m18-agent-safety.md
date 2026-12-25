# Agent sessions and safety

Who may do what when a coding agent uses Aere. The code is in `Aere Browser/Agents/Sessions/`; each file's header says what it holds. How
clicks and reads work is in [m18-agent-driver.md](m18-agent-driver.md), what they reach in [agent-reach.md](agent-reach.md), how a program connects and
proves who it is in [m18-agent-bridge.md](m18-agent-bridge.md), the switches in [m18-agent-settings.md](m18-agent-settings.md), agents of
another Mac in [your-machines.md](your-machines.md). Lessons #1475 to #1484, #1487 to #1493, #1645, #1651, #1653 to #1655, #1658, #1670 to
#1677, #1685 to #1691, #1706, 2246, 2336 to 2338, 2415 and 2443 in `docs/bugs-and-lessons.md`.

**The rules everything here keeps:**

- **Nothing in a tool call or on a page can make or widen a grant.** Grants come from Aere's own card, an address the person types in an
  agent's tab, a tab they lend, and Settings. (Dev builds have one more way: "Launch grants".)
- **When in doubt, refuse:** no checker, no session behind a tab, a driver that can't describe an element, Agents off.
- **Whatever the grants:** no private windows, no hard-blocked pages, no text into password, card or one-time-code fields.
- **Off means nothing runs:** `install()` sets hooks and observers. Switching Agents off closes every session, card and agent window.

## Sessions

- **Agent profile** (`AgentProfile`): a hidden profile "Agent" with one Space "Agents", made when Agents is switched on or a session opens,
  then reused. It has cookies, storage and history of its own, apart from the person's.
- **Signed-in sessions:** with the switch on *and* the consent given, a session uses one of the person's profiles: its chat's own, else the
  one their window shows. A chat whose profile is gone gets no logins (2415). Turning the switch off ends these sessions at once
  (#1685) and gives back every lent tab.
- Passwords and addresses are never filled in on agent tabs.

### Where tabs live

- **Chats of Aere's pane:** in the sidebar of the chat's window, marked, not selected. Without signed-in sessions they still use the
  Agent profile's data; those tabs close with the session, so that nobody signs in on one that is no longer marked.
- **Other agents:** in the person's front window with signed-in sessions, else in the Agents Space, in one agent window that opens
  behind the others and never takes the focus. These tabs stay open after the session.
- A tab is marked and has the driver and the gate before its first page loads.
- A pop-up of an agent's page joins the session.

### One call (`AgentSession`)

Session open and Agents on → the tab is the session's and not private → not paused → a name becomes a ref → arguments valid →
`AgentSafety.authorize` → open, on and not paused, once more, since a card may have been up for minutes → driver → log. A paused call is
refused before safety is asked, so no card comes up for it (#1478).

- **Nothing is remembered between calls:** every ref of every step is described again before the driver acts, and the driver checks the
  field itself once more (#1670).
- **A batch** is authorized step by step before anything runs, and one refusal refuses all of it. `navigate`, `tabs`, `batch` and the tools for
  the person's own pages can't be steps, and a batch stays on one tab. A step whose element comes up later, or that finds a page with more rules
  than the site's grant, is authorized again at its turn (2336). When the page moves to another site the batch stops (#1676).
- **`navigate`** is an error when the gate refused the load or a hop (#1481). Once the address itself has opened, a later refusal is about
  the page's own doing and doesn't fail the call (#1706). While a card about the tab is up it waits, and that time isn't counted.
- **`run` is off** for every session: a script could fill a password field or press anything (#1484). Only the person can allow it, per
  session, in Settings ▸ AI Agents ("Allow run…"); it then still needs act on the site. Never on a lent tab or a checkout.

### Take over, give back, stop

- A real click or key in the page takes over: the tab is paused, its calls end with `.paused` and its cards go. The driver's own input is
  marked (`deliveringAgentInput`) and doesn't count. The agent's `handoff` pauses the tab too.
- Esc twice within 0.8 s, ⌘. or the chip's Stop pauses every tab, ends the task and answers every waiting call at once, also when the
  driver doesn't react (#1479).
- A task also ends after 15 minutes without a call. A cancelled call stops its work too.
- **Marks** (`AgentMarking`): a ring on the row and the page, a chip with Take over or Give back and Stop, and the nib where the agent acts.
  Between tasks only the row's ring stays. The decorators run at every change: update, never add (#1477).

## Grants

- **An origin is `scheme://host[:port]`,** exact, in lower case, without default ports, user names or a final dot. `localhost`, `127.0.0.1`
  and `[::1]` are three. `act` includes `read`.
- **The card** (`AgentGrantCardView`): Deny, Always allow, Allow. Allow is read and act on the site until the session ends. **Always allow** is
  kept 30 days for the site and profile, for every agent on this Mac, and the card says so. Settings can change the level and the end, also to
  no end. Typing an address in an agent's own tab gives read only; acting there asks.
- The scopes `once` and `task` have no button now. A narrower grant never replaces a broader one (#1687).
- **Nobody presses it by accident, and no page can:** it lies in the window above the page, ignores presses for 0.5 s (again after it moved),
  has no Return or Esc and never takes the focus. No answer in 120 s is a no, and so is the end of its tab, task or session.
- **One card per question:** calls that need the same grant wait for the first answer (#1483). Stop ends the waiting ones too (#1651).
- **Where it shows:** in the window the person looks at, and it goes along when they change windows. A question that a page asks by itself, more
  than 3 s after the agent's last call there, stays in the window of its tab: a page can't put questions over the person's own.
- **Order:** what a call asks, what a page asks during a call, what agents of another Mac ask, what a page asks by itself. Eight can wait; a full
  queue drops one of lower rank, else refuses. At most two of one page by itself, four of other Macs' agents.
- **The person's own page and history** (`page`, `history`) have cards and keys of their own, read only and per profile: a grant for the
  agent's tabs never opens them, nor the other way round. `browser` needs no card, but shows selected text only with the `page` grant.
- **Forget This Site** takes the grants of every scope for that profile, and those of the hidden Agent profile. A running task asks again.
- **The first read of a session** may open the address the person has in front, in a tab of its own; what that tab would ask is refused
  without a card (`quietTabs`; agent-reach.md).

## Enforcement

**The gate** (`AgentNavigationPolicy.swift`) judges everything a page in an agent's tab does by itself:

| What | Rule |
|---|---|
| Page load, GET form | Hard blocks, then read on the destination, else the card |
| Redirect | The same, except within one site (below). After a POST, a hop that WebKit tells of late is refused, not asked |
| Pop-up, also a link into a new window (#1489) | Needs read already; never a card |
| POST, also in a frame | Needs act on the *destination*. The card only if the site may be read already, and never for a redirect or pop-up |
| Frame | Loads unless hard-blocked; what is done or read in it is checked by its own origin |
| Another app's link | Never |
| Download | Always asks, whatever the grant (#1490). Only a text file that the agent itself opened on an allowed site is shown instead (agent-reach.md) |

- **Redirects within a site** (`redirectStaysOnSite`: same registrable domain, never https to http, no other port on the same host) need
  no card. The new origin gets the same level only when the host is the same apart from `www.`; a sibling host gets read at most.
  "Always" is carried for the session only.
- **A lease:** what `navigate` was allowed lets that load and its hops pass for 30 s, per session.

**Every call** (`authorize`):

- Reading, waiting, screenshots, logs and scrolling need read on the page's origin; clicking, typing, dragging and keys need act. An element
  in a frame needs the same on the frame's origin. A frame without a readable origin is refused.
- **Text of frames that aren't allowed never reaches the agent:** the session gives the driver its readable origins before every tool that
  answers with page text, and for console and network (#1674).
- **An allowed child frame's script checks its own origin before anything else** and answers that the frame has gone when it is on
  another site by now (`AgentDriver.callAgent`, 2443). WebKit runs a call in whatever document the frame holds, so a check beside the call
  isn't enough.
- **Single characters as keys are refused** (⌥ with a letter and `+` too): they could land in a password field. Before Space, or Enter in a field
  of several lines, the driver asks what has the focus (#1671).
- **Watch mode** (`AgentWatchMode`; banks, health, government): acting is refused unless a person can see the live page: in their own window on
  screen, in the agent window only while it is the key window, or in the unfolded monitor (#1686). It counts for a frame of such a site too.
  The sites are a short list plus words in the host name.

**Strict mode** (`AgentStrictMode`; Settings ▸ AI Agents, "Block other sites on agents’ pages", off by default): a content rule list blocks
what agents' pages load from other sites, except origins the session holds. Open sessions follow the switch at once, and it is checked again
before each step. The list is made anew when a grant is added and put back whenever the tab's lists are set up. Never on the person's own tab,
unless lent. The format has no "or": one rule per origin, or the whole list fails (#1487).

## Hard blocks

One table, `AgentHardBlocks.rules`; no grant opens these, not even one typed in Settings:

- every address that isn't http or https (`file:`, `data:`, `javascript:`, other apps'), except an empty `about:blank`, and `about:srcdoc` in a frame;
- payment pages (`/payment`, `/pay/`, `/billing`, Google Pay, PayPal's checkout), OAuth consent, account security, extension stores.

They match host and path at whole segments, ignoring a final dot in the host and `;` parameters (#1675). The page on screen is checked too.

### Checkouts

(Sanskar's call, 2026-12-22.) A shop's checkout (`AgentHardBlocks.isCheckout`) asks for each order: "<Agent> wants to check out on <host>", Deny or
Allow, never Always. No grant covers it. The rules are in `AgentSafety+Checkout.swift`.

- **Allow is a pass** for that checkout in that tab: its steps, the form that places the order, and frames of the same shop or Stripe. The
  agent can't use elements in Stripe's frame.
- **It ends** when the tab leaves the checkout (also without a load), when it becomes another checkout, after 15 minutes, and with the task, the
  session or a lent tab's return. When the agent opens a checkout's address itself, it always asks anew.
- **No second order:** while the order's form is on its way the agent may read but not press. On the confirmation page the pass covers only reading.
- **Before the Allow nothing of the page reaches the agent:** `pageBlock` is asked before each input, before a reply describes the page and after a
  read (2338). `tabs` shows only the site.
- Still refused: password, card and code fields, `run`, a pop-up to a checkout, checkouts on watch-mode sites, `page` and lending there.
  "/billing/checkout" isn't a shop's: a payment word counts as part of a checkout only after it.

### Uploads

(Sanskar's call, 2026-12-23.) `select <file field> <full path>` puts a file into a page.

- **From a folder shared for the session** ("Add Upload Folder…" in Settings; symlinks resolved, in memory, gone with the session): at once.
- **Any other file asks, one card each,** with the file, its folder and the site. Allow is for that file, that site, that once. The card goes when the
  call is cancelled. Two files for a field that takes one, or a path that is no file, are refused without a card.
- **What the card says is what happens:** the site is that of the field's frame; field and site are checked again after the answer, and the file
  (inode, size, date) when the page takes it. A page that opens a file chooser by itself gets nothing.

## Launch grants (Dev only, agent benchmark)

`--agent-grant-origins=<origin>,…` allows sites for one launch, so that `tools/agent-bench` runs without a person (`AgentLaunchGrants.swift`).

- Only in Dev builds (`AERE_DEV`) whose bundle id is the Dev, bench or a play-test copy. The release script refuses an app that has the switch.
- Only `http(s)://` with `127.0.0.1`, `localhost` or `[::1]` and a port; at most 16. One bad entry, or the switch given twice, refuses all.
- Only for the one Connect key that is answered "Always" at launch, while it stays so. With none or several the switch is refused.
- In memory only. It isn't in Settings, and Forget This Site doesn't take it. A redirect never carries it on.
- Read and act, after the hard blocks: fields, watch mode, private windows, checkouts, downloads and uploads stay as they are. It also answers
  the `page` card for these origins, read only; never `history` or a lent tab.
- One log line at launch (`agent-launch-grants`). The activity log shows its calls like any session grant's.

## Lending a tab to an agent

Right-click a tab ▸ **Let an Agent Use This Tab** ▸ the agent. It gets read on that page's site; acting asks.

- **Only with signed-in sessions on** (SEC-H2: the tab has the person's own logins), and only to an agent with a Connect key, or of the
  pane (SEC-H3). Not a private tab, one an agent has, a hard-blocked page or a checkout.
- **Its grants are its own** (`AgentControlState.lentTabID`): neither the session's grants nor "Always" count on it, its cards have no Always allow, and
  what is allowed there counts nowhere else. The same for leases. No `run`, no shared folders. Forget This Site goes by the tab's own profile.
- **Pop-ups it opens** are lent with it, share its grants and go back with it.
- **A call without a tab** uses the session's own tab used last, a lent one only when there is no other. `navigate` never takes a lent tab unless
  it is named.
- **While the person uses it** the agent is paused, and what they do there passes the gate as in any tab: no card, no grant, no log. That holds
  only when the *person* took over (`personHasControl`: a click, a key, a typed address, the buttons, Stop), not after the agent's `handoff`. A
  redirect of a load the agent began is still judged. A pop-up is theirs only when their click opened it.
- **`tabs` tells only the site,** with a fixed title, while they use it or when the agent may not read the page (SEC-H1).
- **It stays the person's:** it keeps its place and asks "Leave this page?" as usual. **Take This Tab Back** ends waiting calls (`.noSuchTab`), cards,
  grants and strict mode there. It stays open, also when the session ends.

## Audit log

`agent_audit` has a row for each call and each decision of the gate, refused ones too. `AgentAuditText` alone words it: lengths and kinds
(`type b7 len=12 field=text`), addresses without query, fragment or user name. Never typed text, a file's folder or an element's name. Decisions:
`allowed` (with a reason or `;failed:<code>`), `denied:<why>`, `asked:<answer>`. Rows go after 30 days, with their profile, with Clear all in Settings
or with Clear Browsing Data.

## Review round (2026-12-11): fields

Which fields are secret is one table in the driver (m18-agent-driver.md, "Fields it never types into").

- **Checked again in the turn the text goes in,** since a page can turn a text field into a password field after the card (#1670).
- **Values stay hidden** in reads, `inspect` and diffs: `(hidden, N chars)` (#1672).
- **Page text in Aere's own lines is one line** (`AgentUntrustedText.line`): dialogs, names, addresses and file names lose line breaks, control and
  direction characters and are cut, or a page could write a line that looks like Aere's (#1673). In the command line's `--json`, page text has
  a fence of its own.

## Review round (2026-12-11): adversarial QA (security)

Attacks that worked once, and the rule each left:

- A password shown in a child frame before the agent's first call there: the frame's small script remembers it from the start (#1653).
- A text field masked by CSS is a password field (#1654). One swapped for a new element is known by its `id` or `name` (#1658).
- A length limit counts Unicode scalars: one character can carry thousands of marks (#1655).

Held when attacked: quotes and direction characters in dialogs, console entries sent in another frame's name, `about:blank` and `srcdoc` children
(they have their parent's origin), sandboxed frames (no origin, so left out), keys while a child frame has the focus on a secret field.

## Gaps

Pages and fields:

- **`select` can set a card's end date.** On a date-like input that counts as a card field (`<input type="month" autocomplete="cc-exp">`) neither
  `authorize` nor the driver's `doSelect` asks what kind of field it is; `type` and `fill` do. A `<select>` never counts as a secret field.
- **Named keys go where the focus is.** Tab, Enter, Space and arrows need act on the page's origin only: Tab can move into a frame of another
  site without a grant, and Enter press its button. A fix needs the driver to report the focused frame's origin at the press.
- A card or code field that only CSS or a picture labels counts as text. So does the text of an editable table cell or list item (#1672; from reading).
- **`screenshot` is pixels:** it shows frames that aren't allowed when they are on screen. So does a page that frames a signed-in site. `run`,
  once allowed, isn't filtered either.
- **Checkouts:** a shop without a checkout address (one-click buttons, `/checkout.php`, `#/checkout`) isn't noticed. An app that never changes its
  address, or whose confirmation has none of the known words, could place a second order within one pass. A sign-in of over 5 minutes before
  the checkout opens, or a move to another host, asks again.

Strict mode (from reading):

- It fails open: when the list can't be made, the step goes on without it and nobody is told. The next step tries again.
- "Other site" is WebKit's third party: hosts of the same registrable domain always load. A site removed in Settings stays in a running session's
  list until the list is made anew.

Consent and connection (known since the review of 2026-12-11):

- Stored grants and consents have no integrity check: a program that can write Aere's files can add one. An agent answered "Always" never expires.
- The socket falls back to `/private/tmp` when the other paths are too long; the peer's signature is checked either way.
- "Started by" on the consent card can be faked by a parent that `exec`s a signed program. It is information only.
- No limit on idle MCP connections (16 in all), on calls at once per connection, or on the log's rows. Reuse of the
  sign-in receiver's port (`AgentLoopbackReceiver`) wasn't looked at.

## Tests

- `AgentSafetyE2ETests`, one file per part. With the real driver: `+Fields`, `+FrameFilter`, `+QAReview*`, `+StopAndHosting`, `+Upload`, `+Sleep`. With a
  fake one: `+Integration`, `+Adversarial`, `+Checkout`, `+LendTab*`. `+Injection` is a hostile page.
- Pure rules are unit tests: `AgentSafetyUnitTests` (origins, hard blocks, checkouts, watch mode, log words), `AgentRedirectSiteTests`,
  `AgentLaunchGrantsUnitTests`, `AgentGrantsForgetSiteUnitTests`.
- The strict switch is tested in `AgentSettingsE2ETests+UI`, "Allow run…" and folders in `+ActiveSessions`, watch mode in the monitor in
  `AgentMonitorE2ETests+ReviewMisc`.
- `+Sessions*` use a fake checker that grants nothing, so they switch the gate off; with it every first load would wait for a card (#1480).
  A fake driver must describe refs from the real page, or safety refuses everything (#1491).
- Real keys in an agent's page take over, so its card goes: assert that nothing was granted (the second #1490).
