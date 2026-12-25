# The agent driver

What a coding agent reads from a tab it controls and how its clicks and keys get there: snapshots with refs, diffs, frames,
screenshots, actions, waits, console and network. All of it is in `Aere Browser/Agents/Driver/`; each file's header says what it holds.
What reads reach, naming an element instead of using its ref, `full` and `rows`, scripts, drag and suggestions are in
[agent-reach.md](agent-reach.md); who may do what is in [m18-agent-safety.md](m18-agent-safety.md); the shared types are in
[m18-agents-groundwork.md](m18-agents-groundwork.md). Lessons #1450 to #1474, #1550 to #1552, #1556, #1557, #1560 to #1567, #1645 to
#1654, #1658, #1670 to #1677, #1693 to #1705 and 2333 in `docs/bugs-and-lessons.md`.

**The driver has almost no policy.** It asks only that the tab is agent-controlled and attached; sessions decide whether a call may
run. The exceptions are the checks that must hold at the moment of the event: "Fields it never types into" and "Stopping a step" below.

## Where its scripts run

- **Ordinary tabs get nothing:** no script and no handler. `AgentPageFeature` answers only for a tab that is agent-controlled and
  attached.
- **Everything runs in the isolated `aere-agent` world.** The page can't see `__aereAgent`, the refs (a map of `WeakRef`s, never
  attributes) or the `aereAgent` handler. The one script in the page's own world is the console wrapper.
- **The page's DOM is hostile there too:** `<form name="querySelectorAll">` replaces the document's own method in every world. Read
  Document and Node members through `D` (`AgentDocAccess`), never directly (#1460).
- **Attach to a page already loaded** uses WebKit's private `_addUserScriptImmediately:` (guarded), *before* the tab's scripts are
  rebuilt, so the next document gets one copy (#1454). Without it a frame that lacks the engine gets it on the first call.
- **Child frames get a small stub,** not the engine: it says hello, remembers password fields and runs the developer data. The engine
  goes in on the first call (#1697), since most frames are ads nobody reads.
- **Detach** drops the tab's state and disarms every known frame.
- **The role and name code is Playwright's** (`AgentRoleUtilsScript`, `core` in `AgentSnapshotScript`; Apache-2.0, see
  `THIRD_PARTY_NOTICES.md`). Don't change its logic unless you port it again. A syntax error in the joined script fails silently: no
  agent script runs at all (#1452).

## The snapshot format

A header, then one line per node, indented one space per level:

```
page r1 127.0.0.1:52311/agent/forms "Agent Forms"
h1 heading "Checkout" level=1
t3 textbox "Email" type=email placeholder="you@example.com"
t4 textbox "Password" type=password = (hidden, 7 chars)
c5 checkbox "Subscribe to news" checked
group "Delivery":
 r7 radio "Express" checked
s8 combobox "Country" = "Mexico" options: Canada | Mexico* | United States
| Alice | 42 | a1 link "Alice's page" → /a |
b5 button hint=icon:trash in:"Blue mug"
```

- Containers without meaning (generic, paragraph…) print no line; their children move up. No text is said twice: a label or caption
  already used as a name is dropped.
- A control without a name gets a hint (icon, else `id:` / `name:` / `test:`) and `in:"…"`, the nearest item, card or heading.
- **Folding:** more than 15 similar items (at least 60 % of the children, none with a form field) show 8, then
  `120 items, showing 8 (more: L18)`. Text over 280 characters is cut at 200 with `… (more: x19)`. Reading the L or x ref gives all.
  Short pages aren't folded or cut (agent-reach.md, "What a script reads"). The item the last action touched stays shown past the fold,
  else opening item 19 would change nothing (#1557).
- **An open modal** (`showModal()`, or a visible `aria-modal="true"`) is the whole snapshot.
- `<details>`: its summary is a button, `collapsed` or `expanded`; `find` names the closed one that hides a match.
- **Modes:** `overview` (default), `interactive` (controls, headings, dialogs), `text` (what the page says, no refs). `read` of a ref
  gives that element's subtree.
- `find` takes words or `/regex/flags`, and answers at most 40 lines.
- **Page text can't forge a line:** control, bidi and Unicode line-break characters are stripped from lines, names and the title (#1560).

### Refs

A letter for the kind and a number: `b` button, `a` link, `t` text field, `c` checkbox or switch, `r` radio, `s` select, combobox or
listbox, `o` option, `m` menu item, `g` tab, `d` dialog, `h` heading, `i` image, `e` anything else, `L` folded list, `x` long text.
`f2b4` is `b4` in child frame 2.

- **An element keeps its ref while its document lives, and a number is never given twice** in the tabs of a session: each call starts
  above the highest one so far (`refFloor`). An old ref is stale, it never hits another element. Frames number their own, and two reads at
  the same moment in two tabs can still give the same number.
- A stale ref is `staleRef` and names the nearest match. It is never carried over to the element drawn next (agent-reach.md, "Refs on
  pages that redraw").

### Revisions and diffs

- A read whose text changed raises the tab's revision. When the same mode was read before in this document and the diff is shorter, the
  answer is the diff, with `baseRevision`:

  ```
  r8 Δ r7 (+1 −1)
  @ h1 heading "Products" level=1
  - b140 button "Load more"
  + b141 button "Load more" disabled
  ```

  `@` is the unchanged line above. `-` lines carry old refs: take refs from `+` or unchanged lines (#1456).
- **A read of an unchanged page gives the full text again** with the same revision, so an agent that lost its copy gets it back
  (#1458). Only an action's reply says "no changes".
- An action's reply has the diff, or the whole page when that is shorter or nothing was read yet, up to 8,000 bytes.
- The diff runs off the main actor (#1695); the revision and the baseline are written before it, so a late one can't spoil the next.
- **The speculative snapshot:** the page as the last action left it answers the next overview read if nothing changed since (same
  document, frame filter and `fingerprint()`, at most 60 s, no child frames). The page's observer watches in full only while an action
  runs; a fingerprint taken while nobody watched counts as a change (#1699, #1704).

## Frames

- Each frame says `{type: "hello", path}`: its index path from the top, found by comparing WindowProxies, which works across origins
  (#1455). The message is checked strictly. **The frame and its origin come from WebKit's `WKFrameInfo`, never from the message or the
  page** (#1565). A new document in the same place gets a new frame id, so the old refs go stale.
- A frame's snapshot stands under its iframe's line. Rects are in the main frame's coordinates: `frameOffset` adds up the boxes each
  parent reports.

### Frame filter

`allowedFrameOrigins` (nil: all) is the set of origins the session may read, spelled like grants (`normalizedOrigin`).

- A frame outside it, the main one included, is never asked for its text. It is one line,
  `frame f2 http://localhost:5000 (not granted)`, without refs, and what is nested in it isn't shown. Reading a ref in it is `notGranted`. Opaque origins are never granted.
- **The filter stays on the tab** and holds for later finds, actions and their diffs, so sessions set it before every tool that answers
  with page text (`AgentSession.diffingTools`). A new filter forgets the diff baselines and the speculative snapshot; otherwise a diff
  could show lines from a frame that is no longer allowed (#1564).
- Console and network entries keep their frame's origin and are filtered too (#1674).
- **Not filtered:** `screenshot` (pixels; the boxes too), `run` (developer JavaScript in the agent world, allowed only in Settings) and
  the matching of `wait text`.

## Screenshots

The visible page or one element, at most 1,280 px wide. `boxes` numbers the visible controls (at most 200), drawn on the picture, never
in the page. Only `takeSnapshot` runs on the main actor (#1700).

# Actions, waits and developer data

Every action: resolve the ref, **probe** the element in the agent world (scroll it into view; refuse it when stale, inert, disabled,
read-only, hidden, off screen or covered), send the input, wait for the page, reply with one effect line, the changes and the revision.
Errors say what to do next: a stale ref names the nearest match, a cover its own dismiss button.

## Input

- **Real `NSEvent`s go straight to the web view,** never through the window (the first-mouse gate and Aere's shortcuts, #1466), never as
  `CGEvent`. Each is wrapped in `AgentInputHooks.deliveringAgentInput`, or Aere takes it for the person's press and pauses the agent.
- **No clipboard:** copy, cut and paste keys are refused. Of ⌘ with a letter only ⌘A, ⌘Z and ⇧⌘Z are sent: WebKit hands an unused ⌘ key
  to the main menu, where ⌘W would close a tab (#1562). Those three are taken back before the menu when the page doesn't use them, and
  undo works on that page's own undo stack (2333).
- `type` selects all, inserts everything but the last character and presses that one as a real key, so the page's key handlers run; then
  it reads the field back and warns when it differs. A `<select>` and date-like fields are set by value with `input` and `change`. An
  invalid date empties the field without an error, so the old value is put back and the reply names the format (#1468).
- Hidden checkboxes, radios and file fields go through their label or a script click.

### Fields it never types into

`target` gives an element's origin and kind: `password`, `card`, `oneTimeCode`, `text` or `none`. The rules are one table in
`AgentTargetScript`; a field that fits several is the stricter kind.

- **The driver refuses the first three itself,** right before the text goes in and again before the last key: the session looked earlier,
  and the page may have changed the field since (#1670). So it does for `key` into the focused field. No answer counts as secret.
- **A field that was a password stays one:** after "show password", when the element is swapped for one with the same `id` or `name`
  (#1658), and in a child frame from before the engine came (#1653). A field masked by CSS is a password too (#1654).
- Their value never leaves the page: `(hidden, N chars)` in reads, `inspect` and diffs (#1672), `(hidden)` in text mode.

### A window for the input

WebKit takes real events only in a window, and only a window's selected tab has one. `AgentInputHosting` (`Agents/Sessions/`) selects
the tab in an agent window nobody is looking at; otherwise it goes to `AgentOffscreenHost`, one borderless window far off screen.

- **Never select a tab in the person's window, never bring one forward, never activate Aere.** A web view that is in a window already
  (a pane, the monitor's lens) is used where it is.
- **Check again in the same main-actor turn as each event** (`webViewForInput`): during any `await` another session or the person can
  take the window, and an event without one is dropped without an error (#1693).
- The off-screen window lets go when the session ends, else the person's own page would run on as a visible one (#1694).

## Stopping a step

Stop, take over and an MCP cancel cancel the call's task; that alone stops nothing that is already on its way to the page.

- **`ensureStillDriving("…")` stands before every side effect:** not cancelled, tab open, same session, not paused, and the page isn't a
  checkout by now (`pageBlock`). A new kind of side effect needs its own check (#1645).
- **No inner task outlives its call.** Every page call goes through `AgentCallShot`, which ends with the tab or the caller even when
  WebKit never answers (#1646).
- A step that was taken over computes no reply: the page is the person's now (#1649).
- **A batch ends when the page moves to another site:** its steps were checked only against the first one's grants (#1676). Otherwise it
  stops at the first failure and says what was done. At most 50 steps, one diff at the end.
- A grant question that waited belongs to the task that asked it, so it isn't asked again after Stop (#1651).

## Waiting for the page

**The settle rule** (`AgentWaits.swift`), whichever comes first after an action:

- a navigation has finished (3 s at most);
- 80 ms without a DOM change (800 ms at most; only the first style change of an element counts, or an animation would never end, #1474);
- the quick exit: 24 ms without a change since the settle began and no sign of a navigation. The price: a first change 24 to 80 ms later
  isn't in the reply. Not between the steps of a batch;
- a JavaScript dialog.

Then one paint. Before it the driver waits until the page has *seen* the mouse-up or key-up, which WebKit holds back (#1463).

- **Wait on events, never on a sleep loop** in the main actor: `AgentTabEvents.waitFor` and `race` (#1647). Observation can't take a
  registration back, so all waits on a tab share one (#1705). `wait text` and `wait ref` poll inside the page (#1648).
- **A card about leaving the page** is waited for, 45 s at most per action: Codex gives a tool call 60 s. After Allow the reply has the
  new page; otherwise it says who or what refused, or that the card is still up.

## Dialogs, uploads, downloads

- **An open alert, confirm or prompt stops the page's script,** so no page call would return: the action answers at once with the dialog,
  and reads are refused until `key Enter` or `key Escape` (or `type` for a prompt) answers it.
- **Uploads** are `select` on a file field with full paths, at most 20 regular files. One outside the shared folders is asked about each
  time (m18-agent-safety.md, "Uploads"). The real open panel never shows for an agent tab, and a page that opens the chooser by itself
  gets nothing. The paths are checked again when the page asks: same file, same site.
- **Downloads:** the driver never accepts one; the reply says that it needs the person's OK.

## Developer data

Console, JavaScript errors and network (finished requests only) of attached tabs: in memory, 200 entries and 64 KB per tab and kind, gone
on detach. All of it is untrusted: kinds from a fixed list, text capped, 300 console messages a second at most.

- The page's world can't message Aere: the wrapper hands each line to the agent world as an event, which checks and posts it (#1465).
  It is added with the document, not at the first `console` call, which would lose the lines before.
- Entries go in batches of 60 ms, so flush before reading them (#1698) and on `pagehide`, after which no timer runs (#1703).
- `AereSettings.agentsConsoleCapture` off: no wrapper, no console entries, and the current pages get their own `console` back at once.
  The network log stays. On again counts from the next document.

## Sleeping tabs

An agent's tabs sleep like any other, except during a call, while the tab is the session's current one, and for 60 s after
(`AgentSleepRules`, `agentAllowsSleep`), or while it shows in a window. No cap on tabs per session: the budget bounds them. Agents open tabs and forget them (#1696). The next call wakes the tab and waits for its load.
Refs from before are stale and the error says why.

## Known gaps

- Closed shadow roots aren't read, so a password field in one isn't recognised either. Nor are one-digit code boxes without any label,
  or a password field turned into text before the script ran.
- `run` under a page's CSP: tested only not to hang; WebKit may refuse the eval.
- Frame offsets ignore CSS transforms on iframes, and nested scrolling frames are only as right as each parent's reported box.
- Not examined: a child frame that navigates while the engine is put into it. `childSnapshots` checks the frame's origin first; the
  call then reaches whatever document the frame holds by then.
- What is under a form that shadows its own members may lose its roles (#1460). Nothing deeper than 1,200 levels is read (#1461).
- `wait quiet` can answer though the page never went quiet. A value a script sets inside shadow DOM doesn't end the speculative snapshot.
- Not tested: real keys while the person is working in Aere (the test host is inactive), a script click on a file field without a label.
- Console lines of the last 60 ms are lost when a tab is put to sleep.

### Deferred

JSON-RPC parsing runs on the main actor (small, not measured). Frames are read one
after the other: they mostly share a web process, so reading them at once would gain little.

## Tests

- `AgentDriverE2ETests` (`Aere BrowserE2ETests/Features/AgentDriver/`), files named for their part; `+Perf` prints `PERF-AGENT` lines.
  Fixtures: `Harness/AgentDriverFixtures.swift`. `AgentDriverUnitTests` for the parts without a page.
- With real sessions, in `AgentSafetyE2ETests`: `+StopAndHosting` (Stop, take over, hosting), `+QAReview`, `+Sleep`, `+FrameFilter`,
  `+Fields`.
- The class switches the navigation gate off, since the driver has no policy, and puts tabs under control by hand (`openAgentTab`).
  `AgentDriver.resetForTests()` in tearDown; `AgentDriveGuard.beforeCheck` is where a test takes over between two side effects. Prove
  such a guard with a key, not a click: a click moves the focus, and the test passes without the guard (#1652).
- An isolated world can't call the page's functions: fixtures build pages with page scripts (#1451).
