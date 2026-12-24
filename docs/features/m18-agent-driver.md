# M18 Phase 1: agent driver, perception (2026-12-10)

This doc covers the agent driver's perception half: what a coding agent reads from an agent-controlled tab. That means snapshots in three modes, subtree reads, find, refs, revisions and diffs, frames, and screenshots. Actions (click, type, fill and the rest) are stubs in `AgentDriver+Actions.swift` that throw `unsupported` until the actions stream fills them in. The plan is in `docs/features/m18-agents-plan.md` and the shared types and hooks are in `m18-agents-groundwork.md`.

## Files (`Aere Browser/Agents/Driver/`)

| File | What it is |
|---|---|
| `AgentDriverFeature.swift` | `install()` registers `AgentPageFeature.shared` with `AerePageFeatures` and sets `AgentServices.shared.driver = AgentDriver.shared`. `AgentsFeature.install()` calls it once at launch. |
| `AgentDriver.swift` | `@MainActor final class AgentDriver: AgentDriving`, `.shared`. It holds per-tab state (`AgentDriverTabState`: frames, ref floor, revision, last body per mode, document generation) and provides attach / detach, `read`, `find`, `inspect`, `run`, `snapshotDiff(tab:)`, and the helpers the actions stream uses: `webTab`, `evaluate`, `callAgent`, `resolve`, `frameOffset`, `state(of:)`, `isAttached`, `resetForTests()`. |
| `AgentDriver+Actions.swift` | Action stubs (`unsupported`). |
| `AgentPageFeature.swift` | The `AerePageFeature`. Scripts go to agent tabs only: document start, world `AgentPageScripts.world` ("aere-agent"); the full engine in the main frame, a small hello stub (`__aereAgentStub`) plus the developer-data capture in child frames, the engine injected into a child on its first call (review round 2026-12-11, #1697). It also holds the `aereAgent` hello handler (`AgentFrameHelloRouter`, a `WKScriptMessageHandlerWithReply`), plus `extraAgentWorldSources` / `pageWorldScripts` for the actions stream (empty here). |
| `AgentRoleUtilsScript.swift` | Ported Playwright `roleUtils` + `domUtils` (ARIA roles, accessible names and descriptions, hidden checks) and a minimal CSS `content` tokenizer. |
| `AgentSnapshotScript.swift` | `core`: the ported Playwright aria tree builder (`ai` mode) and distiller. `aere`: Aere's renderer and the `__aereAgent` API. |
| `AgentSnapshotDiff.swift` | Line diff (lines interned to integers, Myers distance with a bail-out, then a banded LCS over the diagonals it needs; output identical to the old LCS; run off the main actor; review round 2026-12-11, #1695). |
| `AgentScreenshot.swift` | `screenshot(_:ref:boxes:)`: takeSnapshot, scaled to ≤ 1,280 px, optional crop to a ref, numbered boxes drawn natively. |

The JS lives in Swift raw strings. It was transpiled from Playwright's TypeScript (ES2020) and keeps Playwright's Apache-2.0 header; `THIRD_PARTY_NOTICES.md` lists the files and what changed.

## The snapshot format

Header: `page r<revision> <host:port/path> "<title>"`, plus ` (interactive)` or ` (text)` for those modes. Then one line per node, indented one space per level.

```
page r1 127.0.0.1:52311/agent/forms "Agent Forms"
h1 heading "Checkout" level=1
t2 textbox "Full name"
t3 textbox "Email" type=email placeholder="you@example.com"
t4 textbox "Password" type=password = (hidden, 7 chars)
c5 checkbox "Subscribe to news" checked
group "Delivery":
 r6 radio "Standard"
 r7 radio "Express" checked
s8 combobox "Country" = "Mexico" options: Canada | Mexico* | United States
t9 textbox "Delivery date" type=date = "2026-12-24"
t12 editable "Notes" = "Leave it at the blue door"
b13 button "Place order"
b14 button "Reset" disabled
```

Rules:
- **Transparent containers.** generic, paragraph, rowgroup and similar print no line of their own; their children move up. A container that matters prints `role "name":` (group, navigation, article, table, list, dialog, iframe).
- **No double text.** A label's text next to the control it names is dropped, and so is a table caption already used as the table's name. Plain-text children of a named control (an "x" inside "Remove") are dropped too.
- **Values.** Values are quoted and capped at 120 characters. A password, card or one-time-code field (the `AgentTargetScript` classifier, including a password revealed as `type=text`) shows only `(hidden, N chars)` in read, inspect and diffs; the value never leaves the page (review round, #1672). A closed select prints its options on one line with `*` on the chosen one. Links print `→ /path`. Contenteditable roots print `editable`.
- **Tables.** A row of simple cells prints `| a | b |`, and a cell's own control keeps its ref (`| Alice | 42 | a1 link "Alice's page" → /a |`).
- **Lists.** A list item with one line prints `- line`.
- **Clickables.** A generic element with `cursor:pointer` and a click target prints `e20 clickable "text"`.
- **Hints for unnamed controls.** The hint is an icon taken from `data-icon`, an SVG `<use href>`, an SVG `<title>`, an image's file name, or icon class patterns (`fa-heart`, `icon-trash`…). Failing that, it is an `id:` / `name:` / `test:` attribute. Then comes `in:"…"`, the heading or name of the nearest list item, row, article or card: `b5 button hint=icon:trash in:"Blue mug"`.
- **Long text.** Text over 280 characters is cut at 200 on a word boundary, followed by `… (more: x19)`. Reading `x19` gives the whole text.
- **Folding.** A container folds when it has more than 15 children with the same item signature (≥ 60 % of them) and none of them holds a form field. It shows the first 8, then `120 items, showing 8 (more: L18)`. Reading `L18` gives every item. A page that fits in 8,000 characters with them (at most 100 hidden) isn't folded (2026-12-24).
- **Modal scoping.** When a modal dialog (`showModal()`, or `aria-modal="true"` visible) is open, only it is shown, under `modal open, the rest of the page is hidden until it closes:`.
- **Modes.**
  - `overview` (the default) is everything above.
  - `interactive` keeps controls, headings and dialogs, with their container lines.
  - `text` is what the page says, from the same tree as `overview`, without refs (2026-12-23; it was `AIPageText`, which left tables out): ≤ 200,000 characters a frame, nothing folded or cut by the 280 rule. See "What a script reads" in agent-reach.md.

  A ref read in `text` mode gives that element's text.
- **Subtree read.** `read(ref:)` answers `ref <ref> r<revision>` followed by that element's subtree, with nothing folded or cut at the top level.
- **find.** `find("Product 77")` or `find("/Product 11\d\b/")` (a JS regex, flags allowed) answers `find "q" rN: N matches`, then at most 40 matching lines with refs. A plain text match prints `text "…" in:"<nearest item or card>"` (with a ref when the text has its own element). A bad regex is `invalidArguments`.

### Ref letters

| Letter | Kind |
|---|---|
| `b` | button |
| `a` | link |
| `t` | textbox, searchbox, textarea, contenteditable |
| `c` | checkbox, switch |
| `r` | radio |
| `s` | select, combobox, listbox |
| `o` | option |
| `m` | menuitem |
| `g` | tab |
| `L` | folded list ("more") |
| `x` | long text ("more") |
| `d` | dialog |
| `h` | heading |
| `i` | image |
| `e` | anything else (clickable, iframe, table cell…) |

Every ref has a letter and a number. The number comes from one counter per document (`globalThis.__aereAgentSeq` in the agent world), so a number is never reused. Each frame's document has its own counter.

- **Holding refs.** An element keeps its ref through a `WeakRef` map plus an expando in the agent world, which the page can't see. So the same element keeps its ref across snapshots, and a new element never gets an old number.
- **Floor.** The native side passes the main frame the highest number the tab has handed out, so a new document continues above it. Old refs are stale and never alias a new element.
- **Frames.** A ref in a child frame carries `f<frame id>`, for example `f2b4`.
- **Stale refs.** A stale ref is `staleRef`, and its `nextStep` names the nearest current match with the same role and name (`b21 button "Place order"`).

## Frames

1. Every frame's agent script posts `{type: "hello", path}` to the `aereAgent` handler. `path` is the frame's index path from the top window, computed in the agent world by comparing WindowProxies (`parent.frames[i] === window`). That works across origins.
2. The native side checks the message shape:
   - exactly two keys;
   - `type == "hello"`;
   - `path` holds ≤ 16 integers, each 0–9,999, with no booleans.

   It takes the frame from WebKit's `WKScriptMessage.frameInfo`, never from the message. It keeps that `WKFrameInfo` keyed by path, gives a new id per document (main = 0), and replies with the id.
3. When the parent snapshot meets an iframe, it prints `e4 iframe "Child":` followed by a private marker line holding the iframe's index in `window.frames`. The driver replaces the marker with that frame's own snapshot, indented under the iframe line, with `f<id>` prefixed to every ref. A frame that hasn't said hello prints nothing.
4. Offsets. The parent's agent world reports each child iframe's content box in its own viewport (`frameBox(index)`). The driver sums those boxes up the path (`frameOffset`). Rects, crops and boxes in a cross-origin frame are therefore in main-frame coordinates without asking WebKit, and the same goes for same-origin frames.
5. Calls into a frame use `callAsyncJavaScript(…, in: frameInfo, in: AgentPageScripts.world)`.

## Getting the script in, and taking it out

- **Zero scripts in ordinary tabs.** `AgentPageFeature.userScripts` returns scripts only when `tab.isAgentControlled && AgentDriver.shared.isAttached(tab)`, and the handler is added to that tab's controller only. The tests check that an ordinary tab has no `__aereAgent` script, no handler, and `typeof __aereAgent === "undefined"` in the agent world.
- **Attach.**
  1. Attach calls WebKit's private `-[WKUserContentController _addUserScriptImmediately:]` (guarded with `responds(to:)`), which injects into the documents already loaded, frames included.
  2. Then `AerePageFeatures.refreshUserScripts(of:)` rebuilds the list, so the rebuild drops the immediate copy and the next document gets one copy.
  3. If the private call is missing, the first call into a frame without the API answers a private "missing" value, and the driver evaluates the source in that frame and world, then retries (`injectedOnDemand`).
- **Detach.** Detach drops the tab's state and rebuilds the user scripts without the agent script. Then it calls `__aereAgent.disarm()` in every known frame, which deletes the global and drops the ref map; the counter stays. The current document has no API left, and the next document has no script.
- **The page world can't see it.** `__aereAgent` and `__aereAgentSeq` are agent-world globals (non-enumerable). Refs are expandos in the agent world, not attributes. The handler exists in the agent world only. Test: the page world reads `undefined,undefined,false,false`.
- **`run`.** It evaluates the agent's code by indirect eval in the agent world (never the page world). The JSON result is capped at 100 KB.

## Revisions and diffs

- Each tab has a revision counter. A read whose body equals the last body of the same mode and document keeps the revision; otherwise the counter goes up.
- When the last read of the same mode and document exists and differs, the driver builds a line diff. If the diff is shorter than the full answer, it answers the diff with `baseRevision` set:

```
r8 Δ r7 (+2 −1)
@ h1 heading "Products" level=1
- h1 heading "Products" level=1
+ h1 heading "Products (120)" level=1
@ a140 link "Next page" → /agent/list?page=2
+ b141 button "Load more"
```

- `@` lines are the nearest unchanged line above a change, as an anchor.
- A new document, a first read, or a diff longer than the snapshot gives the full text and `baseRevision` nil.
- A full read of an unchanged page gives the full text with the same revision, so an agent that lost its copy can always get it.
- `snapshotDiff(tab:)` (for the actions stream, after an action) answers `rN Δ rM: no changes` when nothing changed, or the diff.

## Screenshots

- `WKWebView.takeSnapshot` with `afterScreenUpdates`, covering the visible viewport.
- The image is scaled to at most 1,280 px wide (`AgentDriver.maxScreenshotWidth`) and encoded as PNG. The size takes page zoom × magnification into account.
- **`ref:`** scrolls the element into view if it is off screen, adds its frame offset, intersects it with the viewport, and crops to it.
- **`boxes: true`** collects every control the snapshot would give a ref to (`__aereAgent.boxes()` in every frame, frame offsets added, at most 200). It draws each as a red box with a number tag, natively on the bitmap (never in the page), and returns `AgentBox(number, ref, x, y, width, height)` in the image's pixels. Numbers run 1…n in document order.

## Measured (Debug build, test host, Apple silicon)

| Page | Elements | Snapshot | Size |
|---|---|---|---|
| `/agent/big?n=1000` | 1,007 | 8.4 ms | 14,303 chars |
| `/agent/big?n=1500` | 1,514 | **12.5 ms** (target ≤ 50 ms) | 21,676 chars |
| `/agent/big?n=10000` | 10,003 | 120.7 ms | 149,132 chars |
| `/agent/big?n=50000` | 50,004 | 1,501 ms | 771,839 chars |

Times are medians of 5 full reads of an unchanged page (1 for 50k), measured in the driver from call to answer. Almost all of the time is the page script.

Other numbers from the same runs:
- **Coverage.** 58 of 58 critical elements and texts across the 8 fixtures (forms, long list, modal, same- and cross-origin frames, shadow DOM, table, long text, hints).
- **Snapshot sizes.**

  | Fixture | Overview | Interactive |
  |---|---|---|
  | Forms | 633 chars | 627 chars |
  | List | 508 chars | 382 chars |
  | Table | 156 chars | 91 chars |

- **Diff size.** A diff after two changes was 160 characters against a 508-character snapshot.
- **Frame offset.** The cross-origin iframe's offset was (50, 227.3).
- **Screenshot.** 1,280 × 1,083 px (61 KB); the crop of a button was 158 × 38 px; 7 boxes.

## Tests

`Aere BrowserE2ETests/Features/AgentDriver/AgentDriverE2ETests.swift` (class, helpers) and `+Perception.swift` (11 tests). Fixtures with their critical lists are in `Aere BrowserE2ETests/Harness/AgentDriverFixtures.swift`. Run:

```
tools/e2e.sh --slot 1 --wait -only-testing:"Aere BrowserE2ETests/AgentDriverE2ETests"
```

Tests put a tab under agent control (`tab.state.agentControl = AgentControlState(…)`), attach, and then load the page (or attach to a page already loaded). `tearDownWithError` clears the control state and calls `AgentDriver.shared.resetForTests()`.

## Untested / known limits

- **Closed shadow roots.** They are not entered (Playwright doesn't either).
- **`run` under a strict CSP.** Untested; indirect eval may be refused by a page's CSP in the agent world.
- **Frame offsets under transforms.** Offsets ignore CSS transforms on iframes, and nested scrolling frames are only as right as each parent's reported box.
- **Release build.** Untested.
- **Real sites.** Not run (no opt-in real-site class for the driver yet).

## Lessons (#1450–#1459)

- **#1450 Playwright's distiller drops names that a renderer still needs.** After the `ai` distiller, table cells and captions had lost their names, so rows printed `|  |  |`. The renderer falls back to the cell's computed name, and a caption already used as the table's name is skipped.
- **#1451 An isolated world can't call page functions.** A test fixture's `build()` defined in a page `<script>` was invisible from the agent world. Anything the agent world needs must be in its own script; tests that build pages use page scripts and only read from the agent world.
- **#1452 Concatenated ports clash.** Playwright's `domUtils` and `roleUtils` each declare `let cachesCounter`. Joined in one closure that is a SyntaxError, and the whole agent script silently never runs. The dom one is renamed `domCachesCounter`; the generator syntax-checks the assembled script.
- **#1453 A `@MainActor` static as a default argument.** `frame: AgentFrameHandle = .main` warns ("main actor-isolated static property … nonisolated context") because default arguments are evaluated nonisolated. Use an optional parameter and `?? .main` inside.
- **#1454 WebKit never runs a newly added user script in a loaded document.** Attaching to a tab already showing a page needs `_addUserScriptImmediately:` (private, guarded). Call it before the rebuild, so that the rebuild's `removeAllUserScripts` drops the immediate copy and the next document gets exactly one. Fallback: evaluate on demand when a frame answers "missing".
- **#1455 Frame identity without private frame trees.** WindowProxy comparisons work across origins: `parent.frames[i] === window` in the child, `frames[i] === iframe.contentWindow` in the parent. Together they give a stable index path that the parent and the native side agree on, so the native side keys `WKFrameInfo` by path, taken from WebKit's message, not from the page.
- **#1456 A diff answer's removed lines carry the old refs.** The first line naming an element in a diff can be its `- ` line. A test helper picking "the first line with this text" read the removed ref. Agents and tests must take refs from `+ ` or unchanged lines.
- **#1457 A closed `<dialog>` is hidden.** After a modal closes, `find` no longer matches its buttons. That is right (they're not rendered), but it can look like a missing match.
- **#1458 Revision only moves when the text changes.** A full read of an unchanged page must answer the full text with the same revision, not "no changes". Otherwise an agent that lost its copy has no way to get it back. Only `snapshotDiff` (after an action) answers "no changes".
- **#1459 Never read password values.** The ported name computation reads `value` for textboxes. The renderer replaces a password's value with its length before it ever enters the text. A test checks that the fixture's password never appears.

# Actions, waits and developer data (actions stream)

Files: `AgentDriver+Actions.swift` (click / type / fill / select / key / scroll / wait / batch / console / network), `AgentActionScript.swift` (agent-world probe, value setting, settle), `AgentInput.swift` (real events), `AgentWaits.swift` (settle rule, `wait`), `AgentActionSupport.swift` (per-tab state, gate observer, upload policy, dialog text), `AgentDevData.swift` (rings + console / error / network scripts). Tests: `AgentDriverE2ETests+Actions.swift` (fixtures `AgentDriverFixtures.registerActions`).

## Input path

Every action resolves the ref in its frame, runs the **probe** in the agent world, then sends input. Clicks and keys are real `NSEvent`s delivered straight to the `WKWebView` (`mouseMoved`, `mouseDown`/`mouseUp`, `keyDown`/`keyUp`), never `CGEvent`, and each one is wrapped in `AgentInputHooks.deliveringAgentInput` so Sessions' user-input pause does not see the agent's own events. Going to the web view (as the harness's `clickDirectly`) avoids the inactive-window first-mouse gate and Aere's own shortcuts. The agent cursor is shown with `AgentMarkingHooks.showCursor`. Copy / cut / paste keys are refused (no clipboard access); Meta+A also selects all; Meta+Z / Meta+Shift+Z undo or redo only when the page leaves the key unused.

## Probe rules

`probe` scrolls the element into view (centre, nearest, start, end), then rejects in this order: stale (names the nearest match), inert, disabled, read-only (typing), `pointer-events: none`, hidden / zero-size, covered, offscreen. Covered is decided by `elementFromPoint` through open shadow roots; the cover is reported with its ref, description and, when there is one, a dismiss button ("Click b3 button \"Accept cookies\" first, then try again."). Hidden checkboxes / radios / file inputs fall back to their label or a script click.

## Typing and values

`type`: click to focus, select all, `insertText` of all but the last character, the last character as a real key press (so key handlers run), then the field is read back; a mismatch adds `⚠ field now reads …` to the effect. Passwords are never read back (the effect says `(N chars)`); the driver refuses to type into password, card or one-time-code fields at all (checked again right before focusing, in the same turn as the text goes in, and before the last key press; review round #1670). `submit` presses a real Enter. `fill` is several of these with one diff at the end. `<select>` (label, case-insensitive label or value, several for `multiple`) and date / time / datetime-local / month / week / color / range inputs are set by value plus `input` and `change` events; an invalid date text restores the old value and says the format. A prompt() dialog is answered by typing its text and pressing Enter.

## The wait rule

After an action the driver returns when the first of these happens: a navigation commits and finishes (cap 3 s), or the page has had 80 ms without DOM mutations (only the first style change per element counts; cap 800 ms), or (2026-12-18, quick settle; an action's final settle, not between batch steps) 24 ms have passed with no DOM mutation since the settle began and no sign of a navigation in the page (submit, formdata, a click on a link or a form's submit control, `beforeunload`) in the last second, followed by one paint. A navigation the page can't see coming (`location.assign`, `form.submit()`, a jump menu) is caught natively from its allowed main-frame decision (`WebKitTab.mainFrameNavigationAllowedAt`). Trade-off: a change 24-80 ms after the settle began, with none before it, is no longer in the reply (`_doAfterNextPresentationUpdate:`, guarded, 120 ms cap). The page counts real `mouseup` / `keyup` events and the driver waits for them first, because WebKit queues a mouse-up behind the mouse-down's ack. `wait` takes `time`, `quiet`, `navigation`, `text`, `ref` with a timeout that ends in `.timeout` and a next step.

## Reply format

`AgentActionReply { effect, diff, revision, elapsedMilliseconds, navigated }`. Examples:

- `ok click b7 → nav 127.0.0.1:5000/agent/act-next (412 ms)`
- `ok type b4 "Ada Lovelace" + Enter → nav 127.0.0.1:5000/agent/act-submitted?name=Ada+Lovelace (233 ms)`
- `ok click b2 → dialog alert "Saved!" (key Enter accepts, key Escape dismisses) (91 ms)`
- `error batch step 2 of 3 (select b5): b5 has no option "Purple". Options: Red | Green | Blue. Done before: type b4 "Batch".`

Errors are actionable: stale refs name the nearest match, covered names the cover and what closes it, disabled / hidden say so. A batch runs click / type / fill / select / key / scroll / wait in order, stops at the first failure and gives one diff.

## Dialogs, uploads, downloads

- **Dialogs:** an action that raises alert / confirm / prompt returns at once with the dialog in the effect line (a JavaScript dialog freezes the page's script, so no diff and no read until it is answered). `key Enter` accepts, `key Escape` dismisses. Anything else says to answer the dialog first.
- **Uploads:** `select(ref: <file input>, values: [absolute paths])`. Every path (symlinks resolved, `..` standardised) must be a regular file (at most 20). One outside the folders from `AgentDriver.uploadFolders` is asked about first, file by file (`AgentDriveGuard.askUpload`, 2026-12-23; see `m18-agent-safety.md` "Uploads"). The paths are armed, the input is clicked, and the agent-tab open-panel hook answers with them after validating again. The real `NSOpenPanel` is never shown for an agent tab; a page opening the chooser by itself gets nothing.
- **Leaving the page through a card (2026-12-18):** a click, a submit, key Enter or a batch / script step whose navigation the gate asks about (a link to a site the session hasn't been granted) waits for the person's answer to that card (`awaitPageQuestions`; `AgentGateObserver` notes each card's answer and wakes the action). Allow: the navigation is settled from the answer on (`settleAfterAllow`, a fresh 3 s cap), so the reply has `→ nav …` and the new page's diff. Deny: `navigation to … was refused by the user`; the card's own timeout: `… got no answer from the user`; a question answered before any card was up (a full card queue, no window): `… was blocked`. An action waits at most 45 s in all (`AgentDriver.cardWaitCap`, under Codex's 60 s tool timeout; one allowance per action, so a batch doesn't wait again for the same card), then says `… is still waiting for the user's OK`. The wait ends with the tab, the call, the session's Stop or a takeover.
- **Downloads:** the driver never accepts one. A download the gate asks about is reported (`download of report.zip needs the user's OK (nothing saved yet)`).

## Developer data (agent tabs only, memory only)

Console: a page-world wrapper (added only to attached agent tabs through `AgentPageFeature.pageWorldScripts`) dispatches a `CustomEvent`; the agent world relays validated shapes to `aereAgent` in batches (60 ms, ≤ 50 entries a message; `console` / `network` flush the page's batch first; review round 2026-12-11, #1698). JS errors and unhandled rejections come from the agent world; network entries from a `PerformanceObserver` (url, status, duration, size; finished requests only). Rings: 200 entries and 64 KB per tab and kind, entries cut at 1,000 characters, the page sends at most 300 console messages a second. `console(since:)` / `network(since:)` return `{entries, next, dropped}`. Detach and tab close drop the data and disarm the current document's capture; a new document gets no script.

## Speed (Debug build, test host)

- click to the page's handler: p50 1-2 ms, p95 3-6 ms (25 clicks, includes the probe).
- click + settle + diff: p50 about 90 ms, p95 about 93 ms (target 150 ms; the 80 ms quiet window is most of it). (2026-12-18) The quick settle targets actions whose effect is immediate; `AgentDriverE2ETests/testQuickSettleAnswersAnImmediateChangeQuickly` and the opt-in `AgentBridgeE2ETests/testAgentToolTiming` measure it.
- next overview `read` after an action: 0.3-0.6 ms from the speculative snapshot against 1.3-3.6 ms cold (small fixture). The speculative body is used only when the document generation and a fingerprint (mutation epoch, control values, focus) are unchanged.

Run: `tools/e2e.sh --slot 1 --wait -only-testing:"Aere BrowserE2ETests/AgentDriverE2ETests"`: 30 tests (perception + actions) pass.

## Untested / limits

Real key delivery while the user's app is active (tested only in the inactive test host); a hidden file input's script click may lack user activation (label route is the tested one); programmatic value changes inside shadow DOM don't invalidate the speculative snapshot; `wait quiet` doesn't report `.timeout` when the settle was capped; agent tabs must be in a window for real input (since the 2026-12-11 review round the driver hosts them itself first, see the last section).

## Lessons (#1463–#1474)

- **#1463 A real mouse-up can arrive after the next JS call.** WebKit queues mouse-up behind the mouse-down ack, so reading the page right after a click raced the click. The page counts real `mouseup` / `keyup`; the driver waits on the counters.
- **#1464 A JavaScript dialog hangs every pending `callAsyncJavaScript`.** Reads and probes behind an open alert never return. Poll for a blocking prompt (`raced`) and refuse reads with the dialog named.
- **#1465 The page world can't message native code.** The console wrapper dispatches a `CustomEvent` with a JSON string; the isolated agent world listens and posts.
- **#1466 Deliver to the web view, not the window.** `window.sendEvent` hits the first-mouse gate and Aere shortcuts (⌘W); `webView.mouseDown(with:)` doesn't.
- **#1467 Accessible-name helpers return `{text, elements}`.** Treating the result as a string printed `[object Object]` in cover descriptions.
- **#1468 A date input sanitises silently.** Setting `"tomorrow"` clears the field; read back, restore the previous value, then refuse.
- **#1469 Rejection stacks have no message in WebKit.** Log `reason.message` as well as the stack.
- **#1470 Rings need a rate limit before the byte cap.** 300 messages a second in the page stops a log loop from flooding the bridge; tests that log in bursts must wait for the window.
- **#1471 Page-side truncation changes ring maths.** Serialised console text is shorter than the fixture's 990 characters; assert the byte cap with enough entries to exceed it.
- **#1472 Booleans come back as 0 / 1** from `evaluateJavaScript`; compare accordingly.
- **#1473 XCTest autoclosures can't `await`.** Evaluate into a local first (as #55); a `failure` helper avoids `XCTUnwrap(await …)`.
- **#1474 Only the first style change per element counts as activity.** Otherwise a CSS animation keeps the page "busy" until the cap.

## QA findings (driver, perception + actions)

New tests: `AgentDriverE2ETests+QA.swift` (isolation, refs, odd and huge pages) and `+QAActions.swift` (odd elements, typing, select / date, keys, scroll / wait / batch limits, concurrency, close / detach mid-wait, navigation, cross-origin frames, uploads, dialogs, screenshots). Real bugs found and fixed:

- **#1460 Named elements clobber `document` and form properties in every world.** `<form name="querySelectorAll">` made `doc.querySelectorAll` an element, so every read threw "not a function" (isolated worlds share the DOM's named properties). The scripts now read Document / Node members through `D` (`AgentDocAccess`, prototype getters and methods captured once: `body`, `documentElement`, `activeElement`, `qsa`, `createRange`, `elementFromPoint`, `getElementById`, `createTreeWalker`, `baseURI`, `firstChild`, `nextSibling`, `childNodes`, `nodeType`) and `getComputedStyle` comes from `window`. One element that still throws (a form shadowing its own `getAttribute`, `children`, …) is skipped with its children still walked instead of failing the read. Limit: the descendants of such a form may lose their roles (their text is still read).
- **#1461 A 10,000-deep page overflowed the stack in `find`.** The aria walk is capped at `MAX_DOM_DEPTH` 1200 levels (deeper content isn't read).
- **#1462 Closed tabs hung or lingered.** `read` / `find` / every action on a tab that closes meanwhile now ends with `noSuchTab` (`untilTabCloses`); a page call on a closed web view never answers. `read` frees the state of closed tabs too (`purgeClosedTabs`), not only actions.
- **#1560** QA: control, bidi and Unicode line-break characters (U+0085, U+2028, U+2029, overrides) are stripped from snapshot lines, `read-text` and the header title.
- **#1561** QA: `Meta+` / `Shift+` (no key) and control or format characters are not keys.
- **#1562** QA: ⌘ + a letter other than A / Z is refused with `invalidArguments`: WebKit gives an unused ⌘ key to the main menu, so ⌘N opened windows and ⌘W closed tabs even though the event went to the web view only. (2026-12-22, lesson 2333) ⌘A and ⌘Z / ⇧⌘Z given back this way are stopped before the menu; ⌘Z / ⇧⌘Z then undo or redo that page, which has an undo stack of its own (`AereWebView.undoManager`).
- **#1563** QA: a screenshot or click on an element inside a frame below the fold failed ("no visible area" / "outside the visible page"): the frame chain is now scrolled into view.
- Not testable here: real NSOpenPanel (never appears by design, covered by the upload policy tests), real trackpad / pointer.
- QA note: `testQADialogsFromTimersAndNesting` leaves one slot WebKit data store behind (the test ends with page dialogs and a beforeunload handler; the session's 5 s store removal gives up, #26). The next class's `setUp` sweep removes it through the ledger; the other QA tests leave none.

## Integration (frame filter, `target`, console switch)

Added when the driver was merged with Sessions / Safety (protocol change in `Agents/Core`).

### Frame filter

`read(_:mode:ref:allowedFrameOrigins:)`: `nil` = every frame (as before). Otherwise a frame (the main frame included) whose `WKFrameInfo.securityOrigin` is not in the set, or has no origin (opaque), is one placeholder line with no text and no refs: `frame f2 http://localhost:5000 (not granted)` (`frame main …` for the main frame; `(opaque origin)` when there is none). Origins are spelled exactly like grants (`AgentDriver.normalizedOrigin`: `scheme://host[:port]`, default ports dropped, lower-cased host, IPv6 in brackets; http(s) only, via `AgentOrigin`). The main frame's origin is WebKit's `WKFrameInfo` from this document's hello, else the committed URL's origin.

- A filtered frame is never asked for its text (no JS runs in it for a read). Its nested frames are not shown (only reachable through its text). The 3-argument `read` (protocol extension) means `nil`.
- The filter is **per tab state** (`AgentDriverTabState.allowedFrameOrigins`): every `read` sets it (a `nil` read clears it); the `find` / `batch` overloads below set it too; everything else without its own filter (plain `find`, `click`, `type`, … and the diff they end with, `inspect`, subtree reads) uses the tab's current one. Changing the filter forgets the diff baselines (`lastBody` / `lastRevision`) and the speculative snapshot, so a diff is never computed against a read made under another filter and the answer after a change is always a full snapshot. The speculative snapshot also records its filter and is served only under an equal one.
- A subtree read by ref (`read(ref:)` in any mode) or `inspect` of a ref inside an ungranted frame (or an ungranted main frame) throws `.notGranted` with a next step.
- `find(_:query:allowedFrameOrigins:)` and `batch(_:steps:allowedFrameOrigins:)` are driver-level overloads. `find` skips ungranted frames (they add a placeholder line after the matches, not counted); `batch`'s final diff leaves them out. `AgentDriver.setFrameFilter(_:for:)` puts a filter in effect without reading, for a session that wants every later action diff filtered.
- Not filtered: `screenshot` (pixels), `run` (JS in the agent world, which Sessions treats as a developer tool), `wait text` conditions.

#### Core change (landed, Lead integration on `m18-integration`)

`AgentDriving` now requires `find(_:query:allowedFrameOrigins:)`, `batch(_:steps:allowedFrameOrigins:)` and `setFrameFilter(_:for:)`; the driver's existing overloads conform. In the `extension AgentDriving` the two-argument `find` / `batch` forward `nil` (every frame), like `read(_:mode:ref:)`, and `setFrameFilter` defaults to doing nothing (for drivers without diffs). Called on the concrete `AgentDriver` type, the two-argument forms are still the driver's own and keep the tab's last filter; through `any AgentDriving` they mean `nil`. Sessions now passes its readable-origin set to `read`, `find` and `batch`, and calls `setFrameFilter` before `click`, `type`, `fill`, `select`, `key`, `scroll`, `wait` and `inspect` (`AgentSession.diffingTools`), so no reply carries an ungranted frame's text even on a tab that was never read. Still not frame-filtered: `screenshot` (pixels; Sessions needs read on the page origin), `run` (needs act plus the per-session permission from Settings ▸ Agents ▸ Active sessions), `wait text` conditions (the wait's own matching; its reply diff is filtered). Console / network logs are filtered since the review round (#1674): each entry keeps its frame's `WKFrameInfo.securityOrigin` and Sessions call `console` / `network(_:since:allowedFrameOrigins:)`.

### `target(_:ref:)`

Returns `AgentTargetInfo(ref, frameOrigin, isMainFrame, fieldKind)`. The origin comes from WebKit (`WKFrameInfo`, `f<n>` refs → that frame; others → the main frame). Stale or made-up refs throw `.staleRef` (nearest match as the next step), malformed ones `.invalidArguments`. `fieldKind` is decided in the agent world (`AgentTargetScript`, `__aereAgentTarget.fieldKind`), by the same rules as the password and address page scripts in one table:

| Kind | When |
|---|---|
| `none` | not typable: buttons, links, checkboxes / radios, files, selects, … |
| `password` | `type=password`; a field that was a password earlier in the document (a mutation observer + focus / input listeners remember it, so a "show password" toggle doesn't help; in a child frame the hello stub does so until the classifier comes, #1653), or a text input with the `id` / `name` of an earlier password field (a re-render swap, #1658); `autocomplete` `current-password` / `new-password`; a computed `-webkit-text-security` other than `none` (#1654) |
| `card` | any `cc-*` autocomplete token, or a card-like name / id / label / placeholder / aria-label / title (card number, cardholder, CVC / CVV / CSC, security code, expiry, MM/YY, IBAN, routing / account number, …) |
| `oneTimeCode` | `autocomplete=one-time-code`, or OTP-like text (otp, totp, one-time, verification code, 2fa, two-factor, sms code, authentication code) |
| `text` | any other `input`, `textarea` or contenteditable that takes text |

A field that matches several is the stricter kind (password, card, one-time code, text). Known gaps: split one-digit OTP boxes without any label, text fields in closed shadow roots, a password field turned into text before the script ran.

### Console switch

`AereSettings.agentsConsoleCapture` (Settings ▸ Agents, on by default): off = `agentPageWorldScripts` returns none (no page-world capture in new documents) and `devDataMessage` drops every `console`-type message (calls, uncaught errors, failed loads); the network log is unchanged. Switching it posts the settings notification; the driver rebuilds each attached tab's scripts (the next document gets or loses the capture) and, turning off, dispatches the capture's stop event in every known frame, so the browser's own `console.*` are back at once. Turning it on again starts with the next document.

### Integration lessons (#1564–#1567, overflow numbers: #1450–#1474 were all used by perception, actions and QA)

- **#1564** A diff against an older read can show lines the new read must not show. Any change of what a read may include (the frame filter) therefore resets the diff baselines, and the speculative cache keys on the filter.
- **#1565** A frame's origin is WebKit's, never the page's: the placeholder and `target` read `WKFrameInfo.securityOrigin`, the main frame's from the hello's frame info of the same document generation (else the committed URL).
- **#1566** `WKSecurityOrigin.protocol` is a Swift keyword: write it with backticks.
- **#1567** A "show password" toggle flips `type=password` to `text`; only remembering that the field *was* a password (`MutationObserver` with `attributeOldValue`) keeps it blocked.

## Finish round (2026-12-10, `m18-finish`)

`<details>` support, found by real agents failing to open a folded shelf (details and transcripts: `m18-agent-bridge.md` "Finish round"): a `<details>`' own summary is a `button` with `collapsed` / `expanded` (#1550); a childless generic with a name says it in overview (#1551); `find` names the closed `<details>` hiding a match and its toggle (#1552); the element the last action targeted stays shown past a fold (#1557). Also `raced` checks task cancellation, so a cancelled call stops waiting (#1556).

## Review round (2026-12-11): Stop halts a running step

Review findings H1 / perf #2 (Stop, take over and MCP cancel didn't stop a step already running; main-actor sleep-polling), H2 (real input only reached the tab a window showed), M2 (calls queued behind a grant card raised a new card after Stop), and L8 (a batch kept acting after the page moved to another site).

**What changed**

- **No inner task outlives a call.** `untilTabCloses` used to run the step in an unstructured `Task` and poll every 2 ms; cancelling the caller (`AgentSession.guarded` cancels its work on Stop, take over and caller cancellation, #1556) ended the poll but left the step running. It now runs the step in the caller's task. Every page call (`AgentDriver.evaluate`, `inject`, `detach`'s disarm) goes through `AgentCallShot.run` (`Driver/AgentDriveControl.swift`): it ends with `.noSuchTab` when the tab closes and `.cancelled` when the caller is cancelled, whether or not WebKit ever answers, and a late answer only finds a finished shot, so neither the continuation nor the web view is kept. `raced` / `settle` use `AgentTabEvents.race`: the page call runs in a child task that is cancelled on every way out.
- **One guard before every side effect.** `AgentDriveGuard.ensure(tab, session:, at:)` (as `ctx.ensureStillDriving("…")` on an `AgentActionContext`, which now remembers `sessionID`) throws unless the call isn't cancelled, the tab is open, still controlled by the same session and not paused. Checkpoints: `begin` (every action and batch), `locate` (the probe may scroll), `click` (before `AgentInput.click` and the script `el.click()`), `type.text` (after the focus click, before `prepareText`), `type.key` (before the last key), `type.submit` (before Enter), `fill.field` (before each field), `setValue`, `key`, `scroll`, `dialog` (before answering a dialog), `batch.step`, `wait` (each turn of `wait text` / `ref`). `AgentDriveGuard.beforeCheck` is the test hook (reset in `AgentSafetyE2ETests.tearDownWithError`). A batch rethrows `.paused` / `.cancelled` instead of computing a reply on the user's tab.
- **Event-driven waits.** `AgentTabEvents.waitFor(tab, timeout:) { check }` re-runs `check` only when the tab closes (`WebKitTab.watchClose`, new one-shot close callbacks run at the end of `close()`), an observed `TabWebState` property changes (`isLoading`, `url`, `pendingPrompt`, `navigationFailure`, `agentControl`; `withObservationTracking`), the driver signals the tab (`AgentTabEvents.signal`: every `pageDidCommit`, every open-panel answer), the deadline passes (one `DispatchWorkItem`) or the caller is cancelled. Moved to it: `untilTabCloses` (was 2 ms), `raced` (3 ms), `settle` (3 ms), `finishNavigation` (4 ms), `wait navigation` (10 ms), the upload answer (10 ms), `AgentSession.waitForNavigation` (20 ms, plus one work item at 0.65 s for a load that never shows as loading), and the grant card's tab-closed watcher (0.5 s repeating timer → `watchClose`). `wait text` / `wait ref` now let the page's own `waitFor` wait up to 1 s per call (250 ms when there are child frames, which get a quick check each turn) instead of a native round trip every 30 ms; a failed call (the document went away) waits for the next tab change or 0.1 s.
- **Polls that remain:** only inside the page's agent world (`awaitInput` 2 ms, `settle`'s timer, `waitFor` 25 ms: JavaScript in the web process, no main-actor wake-up), `wait time` (one sleep), `presented` (one 120 ms work item) and the grant card's 120 s answer timeout (one work item).
- **Real input reaches every tab of a session.** Before `click` / `type` / `fill` / `select` / `key` (and a batch with one of them) the driver calls `AgentDriverHooks.hostForInput` when the tab's web view is in no window, then waits one presentation update (≤ 0.3 s) so the probe sees the hosted size. `AgentInputHosting` (`Agents/Sessions/AgentInputHosting.swift`, set in `AgentSessionManager.applyHooks`): an Agent-profile tab of an agent window's Agents Space is selected there when the window isn't key / main; anything else (a signed-in tab, which lives in the user's profile and is never selected in the user's window; an agent window the user is looking at; no agent window) goes into `AgentOffscreenHost`: one borderless window at (−32,000, −32,000), ordered back, never key, excluded from the Windows menu and Mission Control (`.transient`), id `aere.agentOffscreenHost`, one web view at a time, released when its session ends (QA #1694), closed when Agents go off and in `AgentSessionManager.resetForTests`. The web view is checked again right before each real event and hosted again if it left its window meanwhile (QA #1693). A web view already in a window (agent pane, the monitor's lens, a user's window that shows the tab) is acted on where it is; the lens may take a web view from the off-screen host (`AgentMonitorLender.isShownToUser` treats it as unseen). The app is never activated and no window is ordered front. The error when hosting fails is now "The tab couldn't be put in a window…".
- **Stop ends queued grant questions.** `AgentSafety.ensure` captures `session.taskID` at entry and throws `AgentError.stoppedByUser` when it changed after the folder load, after each wait behind another call's card and after its own card (the answer is audited with its usual word but not recorded as a grant). `navigateNow`, `runSingleNow` and `runBatchNow` check the task right after `authorizeNavigation` / `authorize`, so a navigate with no tab opens nothing after Stop.
- **L8:** a batch remembers the main document's origin (scheme, host, port) when it starts; a later step on another origin ends the batch with "The page moved to another site, so the rest of the batch didn't run." (steps done before are listed).

**Measured** (`AgentSafetyE2ETests.testPerfAgentWakeupsPerAction`, Debug, test host; `PERF-AGENT` lines; wake-ups = poll-loop turns before, event wake-ups after; page-call completions not counted either time):

| Action | Before | After |
|---|---|---|
| `click` (in-page change, 90 ms) | 56 | 3 |
| `wait text` appearing after 400 ms | 163 (and 13 page round trips) | 3 (1 page call) |
| `type … submit` (navigation, 133 ms) | 63 | 6 |

**Tests** (`Aere BrowserE2ETests/Features/AgentSafety/AgentSafetyE2ETests+StopAndHosting.swift`, real sessions + real safety, real driver unless noted): `testTakeOverAfterFocusClickStopsTypingAndSubmit` (a real click right after the focus click: `.paused`, the field stays empty, no submit), `testTakeOverMidTextStopsTheLastKeyAndSubmit` (a real → key before the last key: the field reads "hell", no Enter), `testStopMidFillStopsAtTheCurrentField` (Stop at the third field: `["one", "two", "", ""]`), `testCallerCancellationEndsAWaitsPageCalls` (no page call after the caller's cancel, `AgentDriver.pageCallCount`), `testTwoSessionsActInTheAgentWindowInTurn`, `testNewTabSessionActsOnItsOlderTab`, `testSignedInTabActsWithTheMonitorOff` (off-screen host, the user's window keeps its selection), `testStopEndsCallsQueuedBehindTheSameCard` and `testStopEndsQueuedNavigationsWithoutOpeningATab` (fake driver: one card, no grant, no tab), `testPerfAgentWakeupsPerAction`. With the fixes switched off (guard returning early, hosting hook nil, task checks removed, the old unstructured `untilTabCloses`) all nine regression tests fail.

**Lessons**

- **#1645 Cancel the call, then check before every side effect.** Cancelling the caller's task stops nothing an unstructured inner task is doing; a step that sends real events must re-check (cancelled, paused, same session) right before each one, since the user's press arrives between two awaits.
- **#1646 A page call must end with its tab and its caller.** `callAsyncJavaScript` on a closing web view may never answer; a continuation resumed by the answer, the tab's close callback or cancellation (whichever first) keeps nothing alive and lets the driver run its steps in the caller's own task.
- **#1647 Wait on events, not sleeps.** Nested 2–4 ms polls made 500–800 main-actor wake-ups a second per call; observing the few `TabWebState` properties a wait reads, the tab's close and the driver's commit signal brought a click from 56 wake-ups to 3. `withObservationTracking` fires once per arm (re-arm after each change) and on `willSet` (re-check on the next turn).
- **#1648 Let the page wait for text.** A 30 ms native loop of `callAsyncJavaScript` round trips is replaced by one page-side `waitFor` of up to 1 s; the page's own timers are cheap and don't wake the UI process.
- **#1649 A step that was taken over doesn't compute a reply.** A batch used to turn every step error into a reply (settle + diff); for `.paused` / `.cancelled` that meant more page work on a tab the user now holds.
- **#1650 Real input needs a window; give it one without touching the user's.** Only a window's selected tab has its web view in a window, so a second session (or `newTab`, or a signed-in tab) couldn't act. Select it in the agent window when nobody looks at that window, else host it in an off-screen borderless window; never select a signed-in tab in the user's window and never activate Aere. Wait one presentation update after hosting so the probe's coordinates match the hosted size.
- **#1651 A queued question belongs to the task that asked it.** A waiter woken after Stop saw an empty question set and asked again for the new task; capture the task id at entry and re-check it after every wait, and after authorization in the session's call paths.
- **#1652 Prove the guard with a key, not a click.** A user's click in the middle of the page also moves the focus, so the agent's last key and Enter went nowhere even without the guard; the mid-text test takes over with a real → key (the caret stays in the field) so it fails without the fix.

## Review round (2026-12-11): agent performance

Review findings perf #1 (agent tabs never slept), #3 (snapshot diff on the main actor, O(n·m)), #4 (the full engine and an always-on `MutationObserver` in every frame), #5 (one message per console call), #6 (screenshot rendering on the main actor), and the low ones #8 (monitor thumbnails) and #11 (helper line reader).

- **Agent tabs sleep (#1).** `TabWebState.agentAwakeUntil` is the session's hold: `.distantFuture` while a call runs on the tab (`AgentSession.guarded`) or while it is the session's current tab (the tab of its last call: `markCurrent` in `run` / `batch` / `navigate`), then now + `AgentSleepRules.untouchedSeconds` (60 s). `TabWebState.agentAllowsSleep()` replaces the old `agentControl == nil` exemption in `WebKitTab.checkCanHibernate` and `Workspace.mayUnloadUnderPressure`, so the background-tab budget, the glance rule, the 30-minute sweep and memory pressure treat a released agent tab like any other; a web view in a visible window (the monitor's lens, the input host, a window showing it) is never slept. The next call on a slept tab wakes it in `attachedTab` (`tab.wake()`, then waits for the load; the tab stays attached, so its new configuration carries the agent scripts); a ref from before is stale with "is from before this tab slept; it reloaded when you used it again" / "Read the page again". `tabs` lists `isAsleep` and the flag "asleep: wakes on the next call, read it again". No per-session cap on live agent tabs: the budget already bounds them.
- **Diff (#3).** `AgentSnapshotDiff` splits into `Substring`s, trims the common head and tail, interns lines to `Int32`, runs Myers for the edit distance (bails out past the cell budget) and a DP only over the diagonals within that distance, walking with the old tie-break, so the output is byte for byte the old LCS's (20,000 random cases, and the probe's 2,000-line page). `AgentDriver.answer` runs it in `Task.detached` and compares `utf8.count`.
- **Page scripts (#4).** Child frames get a hello stub (`__aereAgentStub`: frame id, disarm handlers) and the developer-data capture; `callAgent`'s missing-engine path injects the engine on a frame's first call and the engine takes the stub's frame id (no second hello). Sources are compacted once (`AerePageScript.compact`). The action script's `MutationObserver` watches in full only from an action's first call until its settle ends (and during `waitFor` / `awaitInput`), 3 s at most after the last call; when idle its first callback bumps the epoch and disconnects; the next call reconnects it.
- **Console (#5).** Console calls, errors and rejections are queued in the agent world and sent like the network log (60 ms, ≤ 50 entries, `{type: "console", items}`), frame origins kept (each batch comes from its frame); `console` / `network` flush every known frame before reading. The page-world wrapper is still added with the document (arming it on the first `console` call would lose the lines logged before it).
- **Screenshot (#6).** Box drawing, scaling and PNG encoding run in `Task.detached`; only `takeSnapshot` stays on the main actor.
- **Monitor (#8).** No thumbnail snapshots while folded into the pill or for sessions the strip doesn't list.
- **Helper (#11).** `HelperLineReader` remembers how far it searched for a newline and reuses one read buffer, so a long reply line is scanned once.
- **Deferred:** #7 (parsing JSON-RPC off the main actor: lines are small apart from screenshots, which are encoded off main now), building the MCP / CLI reply data off main (a 92 KB PNG becomes ~123 KB of base64 + JSON; not measured), the monitor's refresh coalescing and the lent web view's frame rate (#8, need the monitor's own timing tests), #13 (reading frames concurrently: the frames share one web process, so the calls serialize there anyway).

**Measured** (`AgentDriverE2ETests+Perf.swift`, Debug, test host, slot 3; `PERF-AGENT` lines; "main" = longest main-run-loop stall seen by a 1 ms timer during the call):

| Probe | Before | After |
|---|---|---|
| Diff, 2,000 lines, 52 scattered changes (pure) | 250 ms | 56 ms |
| `read` of a 1,989-line page after 49 renames | 276 ms, main stalled 261 ms | 110 ms, main stalled 2 ms |
| Injected agent-world script, main frame | 160,240 B | 126,317 B |
| Injected agent-world script, each child frame | 160,240 B | 5,434 B (engine on demand) |
| Per navigation, page with 2 frames | 480,720 B | 137,185 B |
| `MutationObserver` callbacks, 1.5 s idle on a 16 ms ticker | ~94 (one per change) | 0 |
| Messages for a 200-line console burst | 200 | 4 |
| `screenshot` with boxes, 1280×1083, main stall | 17 ms | 1 ms |

**Tests:** `AgentDriverE2ETests+Perf.swift`: `testPerfAgentSnapshotDiff` (new diff equals the old algorithm on scattered changes, inserts and removals; the page diff off main), `testPerfAgentInjectedBytes` (children run the stub only, the engine goes in once per child on the first read, frame ids kept, detach disarms the stubs), `testPerfAgentIdleMutationObserver`, `testPerfAgentConsoleBatches` (all 200 lines, in order, ≤ 8 messages), `testPerfAgentScreenshot`. `AgentSafetyE2ETests+Sleep.swift`: `testUntouchedAgentTabsSleepUnderTheBudgetButNotTheCurrentOne` (4 tabs, budget 1: untouched tabs sleep, the current one doesn't, `tabs` says which; under the old exemption no agent tab could sleep — not re-run on the base), `testActingOnASleptAgentTabWakesItAndOldRefsAreStale` (the call wakes the tab, the old ref is stale saying why, a fresh ref clicks).

**Lessons**

- **#1695 Diff on integers, and only as far as the edits reach.** The LCS table was n·m cells of string compares on the main actor (250 ms for 2,000 lines); interning lines and banding the DP by the Myers distance keeps the same answer at a fraction of the work, and running it detached keeps the UI free.
- **#1696 "Never sleep" doesn't scale with an agent's tabs.** An agent opens tabs and forgets them; exempt only what is in use (a call in flight, the current tab, a short grace) and wake on demand. A woken tab reloads, so refs from before must fail with a reason, not a generic "stale".
- **#1697 Child frames need an address, not an engine.** Most frames are ads and embeds the agent never touches; a 5 KB stub that says hello keeps frame ids stable, and the engine goes in on the first call through the existing missing-engine path.
- **#1698 Batch what the page sends.** One `postMessage` per console line is one IPC and one main-actor hop each; a 60 ms batch keeps order and origin and turns a 200-line burst into 4 messages. Flush before reading, or the tool misses the last lines.
- **#1699 An observer the agent isn't waiting on is wasted.** Watching the document for its whole life ran a callback per frame on animated pages; watching only while an action settles, and otherwise noting "something changed" once and disconnecting, keeps the speculative snapshot's staleness check.
- **#1700 Only the snapshot call needs the main actor.** Drawing boxes, scaling and PNG encoding on the main actor stalled it ~17 ms per screenshot; `CGImage` work is thread-safe, so do it detached.
- **#1701 Remember where you stopped looking.** Re-scanning a growing buffer for a newline after every 64 KB chunk is quadratic in the line's length.
- **#1702 Don't draw what nobody sees.** The folded monitor and unlisted sessions took thumbnails no view showed.

## Review round (2026-12-11): adversarial QA (runtime)

Adversarial pass over the runtime half of the review fixes (Stop / take over / cancel, input hosting, sleep, diff off main, child-frame stubs, idle observer, console batches, screenshots off main). Five bugs found, each with a test that failed before its fix (run on the unfixed base, then fixed; all pass after). Tests: `AgentSafetyE2ETests+QAReview.swift`, `AgentDriverE2ETests+QAReview.swift` (REAL driver; the Safety ones under real sessions and safety).

**Bugs found and fixed**

- **#1693 Real input dropped when the web view left its window mid-action.** `hostForInput` ran once, at the start of an action; the action then awaits (probe, focus click, `prepareText`, secret checks), and during any of those another session's action could select its own tab in the agent window (`AgentInputHosting` step 1), the user could select another tab there, or the agent window could close. `AgentInput.click` / `press` return silently for a web view with no window, so A's click, its last typed key and its Enter went nowhere while the reply said `ok click` / `type`. Fix: `AgentDriver.webViewForInput` (`AgentDriver+Actions.swift`) re-hosts synchronously through the new `AgentDriverHooks.hostForInputNow` (same `AgentInputHosting.host`) in the same main-actor turn as each real event (click, the last key, Enter, `key`), and the early sanity checks use it too; the probe's size holds (same agent window page, or the web view's own frame off screen). Two sessions in the agent window now ping-pong the selection per event, each event landing in its own page. Tests `testQAReviewClickLandsWhenAnotherSessionTakesTheAgentWindowMidAction` (B's hosting lands at A's `click` checkpoint: before, A's page read `start`), `testQAReviewTypingLandsWhenTheAgentWindowSelectsAnotherTabMidAction` (the agent window selects B's tab before A's last key and Enter: before, no submit).
- **#1694 The off-screen input host kept a web view after its session ended.** `AgentOffscreenHost` held the last hosted web view until another one came; for a signed-in session that is the user's own tab, left in a window on the window list with occlusion detection off, so WebKit ran its page as visible (timers, frames, media) for as long as Aere ran. Fix: `AgentOffscreenHost.release(_:)`, called by `AgentSession.end` for every tab it lets go (removes the view, orders the empty window out). Test `testQAReviewEndedSessionLeavesNoWebViewInTheOffscreenHost` (before: the tab's web view was still in `aere.agentOffscreenHost`).
- **#1703 Console lines logged as a page leaves were lost.** The #1698 batch waits 60 ms for its timer; a document that navigates, reloads or closes runs no more timers, so `console.log(…); location.href = …` and anything logged in the page's own `pagehide` / `unload` handlers never reached the driver (before #1698 each line went at once). Fix (`AgentDevData.swift`, agent world): on `pagehide` everything waiting is flushed and every later line is sent at once; `pageshow` (back/forward cache) batches again; both listeners go on disarm. Test `testQAReviewConsoleLinesLoggedAsThePageLeavesAreKept` (before: no lines at all).
- **#1704 The speculative snapshot vouched for a page nobody watched.** Idle, the action script's observer notes the first change and disconnects ('off', #1699). A change landing between an action's settle and its `fingerprint()` call put the observer 'off' before the fingerprint was taken, so every later change was unseen and the next overview `read` answered from the old snapshot (`lastReadWasSpeculative`). Fix (`AgentActionScript.swift`): `fingerprint()` taken while 'off' counts the unwatched stretch as a change (epoch + 1) and reconnects ('idle'). Test `testQAReviewSpeculativeReadAfterAnUnwatchedChange` (a wrapped `fingerprint` makes one page change right before the real one, as a page timer could; before: the read was speculative and missed "Changed later"). `testActionMetrics` (speculative hit on an unchanged page) still passes.
- **#1705 Every event-driven wait left an observation registration behind.** `AgentTabWatch` armed `withObservationTracking` per wait; Observation can't withdraw a registration, and ending the wait only made its callback a no-op, so on a page whose loading / address / dialog / control never changed they piled up (~3 per action: settle, raced diff, waits) until the next navigation fired them all as a burst of main-actor tasks. Probe `AgentTabEvents.armedObservations`: 3 → 93 after 30 clicks. Fix (`AgentDriveControl.swift`): one registration per tab in `AgentTabEvents`, shared by every wait on that tab and re-armed after a change only while a wait still listens. After: 1 → 1. `testPerfAgentWakeupsPerAction` unchanged (click 3, wait text 3, type + submit 7 wake-ups; was 3 / 3 / 6). Test `testQAReviewWaitsLeaveNoObservationsBehind`.

**Ideas that held (no change)**

- Stop / take over while a slept tab is being woken: the wake's wait is event-driven and ends with the caller (`.cancelled`); the pause is checked before the driver runs, and the guard stops the step at its first side effect.
- Take over while the web view is in the off-screen host or lent to the monitor lens: control is per tab (`agentControl.isPaused`), so the guard throws `.paused` wherever the web view sits; the lens taking the web view from the host just puts it in another window (the driver acts there).
- Agents switched off or the agent window closed mid-hosting: sessions end and the host closes; with #1693 a closed agent window sends the next event to the off-screen host.
- Sleep against a pending grant card, a `wait` of any length, a JS dialog, a download or the lens: the session marks the tab current before authorizing and `guarded` pins it while the call runs; prompts, downloads and visible windows are refused by `checkCanHibernate` / `checkCanSleep`.
- Detached diff answering late (session ended, page navigated, two reads at once): `answer` writes `lastBody` / `lastRevision` before it awaits the diff, so the next diff's base is always the newest body; the late result only describes the bodies it was given.
- MutationObserver after an action that throws: `arm()` leaves it 'full', `relax` drops it to 'idle' after 3 s, the next call reconnects from 'off'.
- Leaks after many cancels (counted): 20 `wait text` calls cancelled by their caller leave 0 waits (`AgentTabEvents.waitCount`), 0 close callbacks (`WebKitTab.closeWatcherCount`) and no extra observation (`testQAReviewCancelledWaitsLeaveNothingBehind`).

**Not examined deeply:** the child-frame engine injected on demand racing a frame navigation (the call uses the frame's `WKFrameInfo`, so it reaches whatever document the frame holds then; frame ids and grants of that case belong with the frame-filter work); console lines still waiting in the 60 ms batch when a tab is put to sleep (teardown fires no `pagehide`); an agent tab hosted off screen doesn't sleep while its session lives (one web view at most, released at session end).

**Lessons**

- **#1693 Host at the moment of the event, not at the start of the action.** Any await can hand the window to someone else; an event to a web view with no window is dropped without an error, so check (and re-host) in the same turn as each event.
- **#1694 A borrowed window must be given back.** Whatever the host takes for one call has to be released when the session that needed it ends, or a user's page keeps running as a visible one.
- **#1703 A batch needs a flush on the way out.** Timers don't run after `pagehide`; flush there and send everything logged after it at once.
- **#1704 A fingerprint is only as good as the watching behind it.** Taking one while the observer was off promises "unchanged" for a stretch nobody saw; count that stretch as a change and watch again.
- **#1705 Observation registrations can't be cancelled, so share them.** One per waiter accumulates until the next change; one per observed object, re-armed only while someone listens, stays bounded.

