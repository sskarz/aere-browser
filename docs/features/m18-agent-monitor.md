# M18b: agent monitor

While an agent acts in Aere, a floating picture-in-picture monitor shows its live tab. Two streams build it: the
monitor panel (this section) and the attention signals (marks, tab-row dot, Dock badge, notification). They meet only
in `Aere Browser/Agents/Monitor/AgentMonitorContracts.swift`: attention writes `AgentMonitorCenter`, the panel reads it
and hosts attention's overlay.

## Monitor panel

Files (`Aere Browser/Agents/Monitor/`): `AgentMonitorPanel.swift` (panel and views), `AgentMonitorLens.swift` (lending
the web view), `AgentMonitorController.swift` (renders the center), `AgentMonitorPanelFeature.swift` (install / reset,
called by `AgentSessionsFeature`). Setting: `Aere Browser/Agents/Settings/AgentsMonitorSection.swift`.

### What it shows

One card, 340 pt wide, in the screen's bottom-right corner (16 pt margin), drawn like the miniplayer's card (checker
shadow, rough ink outline, `AereTheme.Swatch.card` face):

- header: the session's colour dot, the agent's name, Fold;
- the lens: the agent tab's live page, aspect-fit into a viewport whose height is the page's aspect clamped to
  0.5–0.8 of its 316 pt width, inside a 3 pt ring in the session's colour (`AgentMarking.color(colorHex)`);
- the step caption, one line, truncated at the tail (full text in the tooltip);
- Take over / Pause (Resume while paused) / Stop / Expand, fixed widths so a title change never moves a button;
- with 2+ sessions, a strip of thumbnails (72 × 58 pt) in start order: colour ring (3 pt on the shown one), a still of
  the page, the name.

Folded it is a pill (230 × 38 pt): colour dot, "Name · caption", ring in the session's colour. Folding keeps the
panel's bottom-right corner.

Which session the lens shows: the one the user picked with a thumbnail; else the first that needs the user; else the
newest.

### Ids

| Id | What |
|---|---|
| `aere.agentMonitor` | the panel (`AgentMonitorPanel`) |
| `aere.agentMonitor.card` | the card |
| `aere.agentMonitor.viewport` | the page area (view-only) |
| `aere.agentMonitor.lens` | the clipping lens the web view sits in |
| `aere.agentMonitor.face` | the text shown instead of the page: "Shown in your window", "Waiting for the page…", "Starting…" |
| `aere.agentMonitor.ring` | colour ring (accessibility value = `#RRGGBB`) |
| `aere.agentMonitor.name` / `.caption` | labels |
| `aere.agentMonitor.takeOver` / `.pause` / `.stop` / `.expand` | buttons (`.pause` value `running` / `paused`) |
| `aere.agentMonitor.fold` | fold to the pill |
| `aere.agentMonitor.pill` | the pill (press = unfold; value = its text) |
| `aere.agentMonitor.thumbnail.<n>` | thumbnail, 0-based, start order (label = agent name, value `selected` on the shown one) |
| `aere.agentMonitor.cursor` | the agent's cursor (value = tip `x,y` in the viewport) |
| `aere.settings.agents.monitor` / `.showMonitor` / `.monitorNote` | Settings ▸ Agents section, switch, note |

### Setting

`aere.agents.showMonitor` (`AereSettings.agentsShowMonitor` / `setAgentsShowMonitor`), ON by default. Off: no panel and
no pill (an open one closes and gives its page back). On again while a task runs: the monitor comes back.

Under the XCTest host the monitor only runs when a test sets `AgentMonitorController.enabledUnderTests` (as
`SpaceWarming.enabledUnderTests`): agent tests of other classes keep their web views in the agent window.

### Window rules

`AgentMonitorPanel` is a borderless `.nonactivatingPanel`: `canBecomeKey` / `canBecomeMain` false, `hidesOnDeactivate`
false, not restorable, `animationBehavior = .none`. Real app: level `.floating`, all Spaces, `orderFrontRegardless()`
(Aere is not activated), movable by its background. Under the XCTest host / `--ui-testing`: level `.normal`,
`orderBack(nil)`, not movable.

### Lens rules (lending the web view)

The miniplayer's crop lens by composition (`MiniplayerPanel.attach` / `layoutLens`, #910, #913):

- The agent tab's live `WKWebView` moves into `AgentMonitorLensView` at the frame size it had in its pane (a web view
  never laid out gets the agent window's content size, else 1280 × 800). It is never resized, transformed, reloaded or
  touched in its DOM / styles. Lens bounds = the whole web view rect, lens frame = that rect fitted into the viewport, so
  AppKit scales it (`convert` from the page lands on the drawn pixel; the cursor uses the same mapping).
- Taken only from nowhere (no superview / window) or from a `TabPaneView` of a background agent window
  (`AgentSessionManager.windows.isAgentWindow`) that is not key or main and was not just expanded. A web view a user's
  window shows, another panel holds, or the miniplayer hosts is never taken: the face reads "Shown in your window".
- The agent window's pane grabs its web view back on its next observed state change (`syncContent`: a pause, a prompt,
  a crash notice). The lens notices in `willRemoveSubview`, and the controller decides again a turn later: take it back
  (`retakeCount` counts these) or show the face. The pane is never `detachAll()`ed: that would drop its agent chip and
  ring.
- Given back (monitor closed, setting off, fold, another session, Expand, Take over): out of the lens with origin zero
  and `[.width, .height]` autoresizing, and `pane.show(tab:)` when the pane it came from still hosts that tab; else left
  without a superview, as an unselected tab's web view is. `MiniplayerPanel.repairStaleHiddenFlag` now and a turn
  later (#923).
- A tab that closed or got a new web view (`dropIfStale`): its old web view leaves the lens without going to any pane.
- The agent's own input is unaffected: `AgentInput` calls `mouseDown` / `keyDown` on the web view itself, not
  `window.sendEvent`, so the panel's swallowing never blocks it; its window-coordinate conversion goes through the lens.

### View-only

`AgentMonitorPanel.sendEvent` swallows (and counts in `swallowedPageEvents`) every key, flags change, scroll, magnify,
rotate, swipe, gesture and pressure event, and every mouse press over the viewport (plus its drags and its up). The
viewport also hit-tests as itself with empty mouse handlers, and the lens never hit-tests. Nothing a person does over
the monitor reaches the page.

### Buttons

The real session API (`AgentSessionManager`, `Agents/Sessions/AgentControl.swift`):

| Button | Does |
|---|---|
| Take over | `takeOver(tab:)` (the agent's calls fail with `.paused`), then Expand (an ended session: Expand only) |
| Pause / Resume | `takeOver(tab:)` / `giveBack(tab:)` by the entry's `isPaused`; nothing comes in front |
| Stop | `stop(tab:)`: the task ends (new task id), every tab of the session pauses |
| Expand | the web view goes back to its pane, the tab is selected in its window, the window comes in front and Aere is activated (the user pressed a button). Both go through the one `AgentMonitorController.expandHandler` (see "Expand entry point"); under the test host the default does nothing and `expandRequests` / `expandRequestLog` record the press |

After Expand / Take over the tab is "expanded": the lens shows the face until that agent window resigns main
(`NSWindow.didResignMainNotification`; tests: `endExpansionForTests()`). An agent window that becomes key / main by any
other route gets its page back too (`didBecomeMainNotification` → refresh).

Press guard: presses in the first `AgentMonitorController.pressGuardSeconds` (0.5 s) after the panel appears, folds or
unfolds, gains / loses the thumbnail strip, or switches session are dropped (`ignoredPresses`), like the grant card.
Caption and pause-title changes don't re-arm it (they move nothing). The buttons act on mouse-up inside without AppKit's
tracking loop and accept the first mouse (#1590).

### Expand entry point (for the Agent pane)

`AgentMonitorController.expandHandler: @MainActor (AgentMonitorExpandRequest) -> Void` is the ONE place Expand and Take
over end up (Take over pauses the agent first, then calls it with `fromTakeOver: true`). The request is
`AgentMonitorExpandRequest { sessionID, tabID, fromTakeOver }`. When it runs the web view is already back in its pane
and the tab is marked expanded (the lens shows the face until the window resigns main, or until the replacement calls
`endExpansionForTests`-equivalent logic). The default value is the real-app behaviour itself,
`AgentMonitorController.bringAgentTabInFront(_:)` (the tab's window selects it, comes in front, Aere activates; nothing
under the XCTest host / `--ui-testing`), not a separate code path. The Agent pane replaces the property (for example to
show the live tab as its Watch tab) and may call `bringAgentTabInFront` itself as a fallback; `resetForTests()` puts
the default back. Test: `testMonitorViewQAExpandEntryPointIsOneReplaceableHook`.

### Cursor

On `AgentMonitorCenter.cursorNotification` for the tab in the lens (live, unfolded): a Scribble arrow in the session's
colour at `lens.frame.origin + point × (lens width / page width)` above the lens; removed after
`AgentMarking.cursorLifetime` (0.6 s). Other tabs' cursors are ignored.

### Thumbnails

Only with 2+ entries. A session's still is taken (`WKWebView.takeSnapshot`, 144 pt wide) when its entry changed or it
has none, at most once per `thumbnailRefreshInterval` (1 s) per session; a later change waits on one
`DispatchWorkItem`, never a repeating timer. A page not in any window (an unselected agent tab) has no still yet: the
thumbnail shows "…" (#1593). Pressing a thumbnail gives the current web view back, then lends the chosen one.

### Attention's marks

One overlay per surface from `AgentMonitorFactory.makeAttentionOverlay()` (card and pill), filling the panel; the
panel leaves `type(of: overlay).outset` around the card / pill. On every refresh (entry, fold, layout):
`cardOverlay.apply(folded ? nil : entry, folded: false, cardRect:, reduceMotion: AereTheme.reduceMotion)` and
`pillOverlay.apply(folded ? entry : nil, folded: true, …)`; both get `nil` when the panel closes.

### Zero cost

With no entry: only the center's change observer (`observerCount == 1`): no panel, display link, timer or other
observer. The settings observer exists while entries exist (so the switch can bring the monitor back); the cursor and
window-main observers while the panel exists. Incognito: an entry whose tab is in an incognito workspace is never
listed (attention never makes one; guarded anyway).

### Motion

Tokens (`extension AereMotion.Timing` in `AgentMonitorPanel.swift`): `agentMonitorIn` 0.14 s (alpha in, `fastStart`),
`agentMonitorFold` 0.16 s (frame change, `fastStart`). Instant under the XCTest host / `--ui-testing` and under Reduce
Motion (no slide or scale).

### Tests

`Aere BrowserE2ETests/Features/AgentMonitor/AgentMonitorE2ETests+View.swift` (helpers prefixed `monitorView` in
`Harness/AgentMonitorFixtures.swift`; fixture page red / blue halves with page-side press / scroll / key counters and a
load token). Real sessions with the fake driver (`AgentRig`), real agent tabs in the background agent window; the
tests feed `AgentMonitorCenter` directly.

| Test | Checks |
|---|---|
| `testMonitorViewShowsTheLivePageAndGivesItBackUnchanged` | web view in the lens at its own size, lens bounds = page, aspect-fit; never key / main / active; name, caption, ring value; pixels: lens left red / right blue, ring in the session colour; one-line caption; entry removed → panel gone, web view back in its pane, same size, autoresizing, same load token |
| `testMonitorViewClicksScrollsAndKeysOverTheLensNeverReachThePage` | real left / right clicks, a scroll and a key through `sendEvent`: page counters stay 0, `swallowedPageEvents` ≥ 3, no take-over; control: a press delivered to the web view itself is counted |
| `testMonitorViewDrawsTheAgentCursorAtTheMappedPoint` | cursor tip at the mapped point, equal to AppKit's own conversion through the lens; other tabs ignored; gone after the lifetime |
| `testMonitorViewTakeOverPausesAndBringsTheTabInFront` | a press in the first 0.5 s is ignored; Take over by a real click pauses, calls the Expand hook, web view back in its pane, face "Shown in your window"; after the expansion ends the lens takes it again, same load token |
| `testMonitorViewPauseResumeExpandAndStop` | Pause pauses without Expand and keeps / retakes the page (`retakeCount` ≥ 1); Resume; Expand doesn't pause; Stop pauses and ends the task |
| `testMonitorViewThumbnailsSwitchBetweenSessions` | two sessions: newest shown, thumbnails in start order, a still taken; a thumbnail click switches the lens (previous given back, sizes kept), re-arms the guard; one session left → no strip, no pending work |
| `testMonitorViewFoldsToAPillThatStaysWhileTheTaskRuns` | fold → pill, smaller, corner kept, page back in its pane, panel stays while entries change; pill click → live again |
| `testMonitorViewSettingsSwitchHidesAndRestores` | the Settings ▸ Agents switch (on by default): off → no panel, page back; on while the task runs → back |
| `testMonitorViewNothingRunsWithoutEntries` | one observer, no panel / work before and after a task; cursor or setting changes without entries do nothing |
| `testMonitorViewNeverTakesAWebViewAUsersWindowShows` | a tab the user's window shows: never taken, face "Shown in your window" |

Command: `AERE_E2E_DD=/tmp/aere-dd-monitor-view tools/e2e.sh --slot 2 --wait -only-testing:"Aere BrowserE2ETests/AgentMonitorE2ETests"`.
Snapshots (`/tmp/aere-e2e-snapshots-slot2/`): `agent-monitor-live.png`, `-cursor`, `-taken-over`, `-paused`,
`-thumbnails`, `-pill`, `-shown-in-window`.

Not tested: the real app's on-screen panel (floating level, all Spaces, fade-in, fold animation), a real Expand
(activating Aere, the agent window becoming main, then resigning), dragging the panel, the driver's real clicks and
keys while the page is in the lens (the fake driver uses scripts), Reduce Motion.

### QA round (`AgentMonitorE2ETests+ViewQA.swift`)

| Test | Checks |
|---|---|
| `…QAExpandEntryPointIsOneReplaceableHook` | real clicks on Expand / Take over reach the replaced hook with the right request; Pause / Stop don't; reset restores the default |
| `…QATabClosedWhileLent` | the closed tab's web view leaves the lens, a face shows, no loop, buttons for a closed tab are harmless |
| `…QAWebContentCrashAndNavigationWhileLent` | navigation keeps the page in the lens at its size; SIGKILL of the page's process leaves the web view in at most one place, no ping-pong |
| `…QASessionClosesWhileLent` | session closed before its entry: monitor stays until the entry goes, then page back, zero cost |
| `…QAUsersWindowShowingThePageIsRespectedAndNeverPingPongs` | the user's window takes the page: face, never stolen back; when it leaves the lens takes it again, same load token |
| `…QAThePaneGrabbingThePageBackRepeatedlyDoesNotLoop` | 12 pause / resume re-attaches: ≤ 1 re-take each, none while idle |
| `…QARapidSessionSwitchingFoldingAndTheSettingKeepOnePlace` | 30 mixed select / fold / setting operations: ≤ 1 page in the lens at every step, sizes, autoresizing, hidden flag, load tokens intact |
| `…QASettingToggledRapidlyDuringALend` | 40 toggles, ends consistent, observers back to one |
| `…QAEntryRemovedBetweenMouseDownAndUpDoesNothing` | Stop pressed down, entry removed, released: no stop |
| `…QAPressesInTheGuardAfterEveryLayoutChangeAndDragsAreIgnored` | click right after fold / unfold dropped; drags button → lens and lens → button press nothing, page counters 0 |
| `…QAHostileCursorPointsNeverCrashOrLeaveTheLens` | NaN / infinite / huge / negative points: no crash, tip inside the lens |
| `…QAHostileTextAndManySessionsStayInsideTheCard` | bidi / control / zero-width characters and 10 k-character strings; 8 sessions' thumbnails inside the card, card on screen |

Bugs found: the cursor's accessibility value did `Int(point.x.rounded())` and trapped on NaN / infinite / huge points
(#1596); eight thumbnails ran past the 340 pt card in one row (#1597); agent-written names and captions went to labels
with bidi / control characters (#1598).

### Lessons (#1590–#1609; used #1590–#1598)

- **#1590** A `.nonactivatingPanel` that never becomes key gets the first click of an inactive app; NSButton's own
  `mouseDown` then runs a tracking loop that waits for events in its own run-loop mode (a synthetic mouse-up sent
  afterwards never reaches it). The monitor's buttons accept the first mouse and act on a mouse-up inside, with no
  tracking loop.
- **#1591** `TabPaneView.syncContent` re-attaches its tab's web view whenever anything its observation loop reads
  changes (pause, prompts, notices), so a lent web view is taken back at unpredictable moments. Watch the lens's
  `willRemoveSubview`, decide again a turn later, and never `detachAll()` the pane (it drops the agent chip and ring).
- **#1592** A feature that moves a shared web view must be off under the test host unless the test opts in: every
  other agent test expects the agent tab in the agent window.
- **#1593** `WKWebView.takeSnapshot` needs the web view in a window; an unselected agent tab's web view has none, so
  its thumbnail waits for the lens to show it.
- **#1594** A composed snapshot adds a stand-in image view to the lens: the lens's leave callback must compare against
  the lent web view itself, or removing the stand-in reads as the pane taking the page back.
- **#1595** The agent driver delivers its clicks and keys to the web view's own `mouseDown` / `keyDown` (not through
  `window.sendEvent`), so a monitor that swallows everything in `sendEvent` keeps people out without blocking the agent;
  its point conversion follows the lens's bounds scaling.
- **#1596** Cursor points come from the agent (untrusted): `Int(Double.nan)` and `Int(1e300)` trap. Non-finite points are
  dropped and the rest clamped to the page before they are mapped into the lens.
- **#1597** A strip of fixed-size thumbnails must wrap: past four sessions they left the card (and the panel). They wrap
  into rows of `thumbnailsPerRow` and stop at `maxThumbnails` (12, the shown session always kept).
- **#1598** Names and captions are written by the agent: `AgentMonitorCardView.displayText` drops control, bidi and
  zero-width characters (line breaks become spaces) and cuts at 80 / 300 characters before any label, thumbnail or pill.

## Attention signals

(Stream "attention"; lessons #1610–#1629.) While an agent task runs, sessions feed `AgentMonitorCenter` and the monitor shows
what needs the user. Nothing here runs without an entry: no timer, display link or boil.

**Feed (`AgentAttentionModel`, `Agents/Monitor/AgentAttentionModel.swift`).** One `AgentMonitorEntry` per session, created by the
task's first call (`AgentAttentionCall.begin`, after the checks that matter: a retried call on a tab the user stopped shows
nothing), never for private windows (sessions refuse them before a call begins). `tabID` is the tab the call acts in (a
navigation that opens its tab sets it when the tab exists), `isPaused` follows `AgentControlState.isPaused` (set in
`AgentSession.setPaused`). Captions (`AgentAttentionCaption`): navigate "Opening <host>", read / inspect / console / network
"Reading the page", find "Looking through the page", screenshot "Looking at the page", click "Clicking “<name>”" (the name is the
quoted name of the ref in the last snapshot the real driver gave, `AgentDriverTabState.lastBody`; "Clicking" without one),
type "Typing into a field" (never the text), fill "Filling in a form", select / key / scroll / wait / tabs / handoff / run have
fixed words, batch = its single step or "Doing N steps".

**Needs you** (`AgentNeedsYou.kind`, note ≤ 60 characters), the last open need is shown:
`grant` / `download` while `AgentGrantPresenter`'s card is on screen ("Needs you: allow github.com?", "Needs you: allow a download
from …?"; cleared in `finish`, whatever answered it: a press, the timeout, take over, stop); `handoff` after the `handoff` tool
("Needs you: log in or solve the check"; cleared when the user gives control back); `blockedField` when typing into a password /
card / code field (or one that can't be classified) was refused ("Needs you: this field is yours to fill in"), and `consent` when
a payment / OAuth / security page was refused ("Needs you: finish this page yourself"): both stay until the next step succeeds or
the user gives back. Back to `working` when the need clears.

**Done / failed.** `done`: the client closes the session with nothing in flight, or the task goes idle (no call and nothing in
flight for `idleDoneDelay` = 90 s); removed after `doneRemovalDelay` (6 s); a new call starts a new task (new `startedAt`).
`failed(reason)`: the session closes in the middle of a call ("The connection ended mid-task."), or a call ends in an internal error
or a crashed page (one line ≤ 80 characters); removed after `failedRemovalDelay` (20 s) or when a new call starts. The user's Stop
removes the entry at once (no tick, no failure); turning Agents off removes every entry at once.

**Ended while it needed you (#1640, Lead decision 2026-12-11).** A session that ends (the agent exits or its connection closes)
while its entry is `needsYou` with a hand-over, a sensitive field or a page that is the person's (`handoff`, `blockedField`,
`consent`) is not done: the entry stays `needsYou` (red circle, note, caret, Dock badge, the notification) with no idle and no
removal timer (`AgentAttentionModel.waitingForLook`, `isWaitingForLook(_:)`). It becomes `done` (tick, then the normal
`doneRemovalDelay` fade) only when the person looks: Take over or Expand on the monitor (the tab is expanded as usual; there is no
session to pause), unfolding the pill, or Pause on it; Stop on it removes it at once. A `grant` / `download` card goes with its
session (nothing is left to answer), so those still end as before. Turning Agents off removes waiting entries too. The tab row
keeps its red dot until the person looks (#1641, see "Finish round"). All delays are static vars
(`AgentAttentionModel.*Delay`), reset by `resetForTests`.

**Marks (`AgentAttentionMarksView`, set as `AgentMonitorFactory.attentionOverlay`, `outset` 18).** Flipped view, `cardRect` in its
coordinates. working: `AereBrowserMarkView` `.working` (`aere.agentAttention.mark`, boils at ≤ 24 fps while on screen); needsYou:
a hand-drawn red loop around the card (`aere.agentAttention.circle`, value = note; drawn in over `Timing.agentAttentionDrawIn`
0.25 s by a 30 fps timer), the note card (`aere.agentAttention.note`, value = note) inside the card's top edge and a red caret
under it (`aere.agentAttention.caret`, blinks every 0.53 s); done: ink tick (`.tick`); failed: ink × (`.cross`, value = reason)
and the reason line (`.reason`). Red is only the loop, the caret and the row dot. Folded: smaller marks, no note card / reason
line (the values stay on the circle / cross). Reduce Motion: the same marks drawn finished, no boil, no blink, no draw-in. Under
the XCTest host the draw-in and the blink are off unless `AgentAttentionMarksView.animatesUnderTests`.

**Row dot.** `AgentMarking.decorateRow` adds `AgentAttentionRowDot` (`aere.agentAttention.rowDot`), visible while the session
behind the tab needs the user (it listens to `AgentMonitorCenter.didChangeNotification`).

**Dock badge and notification (`AgentAttentionSystem`).** `SystemAgentAttentionSystem` sets `NSApp.dockTile.badgeLabel` to the
number of sessions that need the user (nil at 0) and posts a `UNUserNotificationCenter` request ("<Agent> needs you", body = the
note, identifier `aere.agentAttention.<session>`) once per needs-you transition and only while `NSApp.isActive` is false; the
notification is removed when the need clears. `RecordingAgentAttentionSystem` replaces it under the XCTest host / `--ui-testing`
(badge history, posted, current, removals); `AgentAttentionSignals.isAppActive` is the test hook. A click on the notification
only brings Aere forward (`SystemNotificationSink` passes `userInfo["aere.agentSession"]` to `onActivate`, which ignores it).

**Tests:** `AgentMonitorE2ETests+Attention.swift` (real sessions, real safety and grant card, real presses) and
`+AttentionMarks.swift` (marks hosted in a plain window: pixels, accessibility values, blink / boil / draw-in vs Reduce Motion);
snapshots `agent-attention-*.png`.

**Lessons.**
- **#1610** `takeOver` cancels every call in flight on the tab, including a `handoff` call running through `guarded`: the agent
  got `.paused` from its own handoff. `handoff` now runs outside `guarded`.
- **#1611** The first `navigate` of a task has no tab when the call begins (the card for its origin comes before the tab
  exists), so the entry's `tabID` is set when the tab opens, and a row dot can't show for that first card.
- **#1612** Chip buttons are decorated from an observation loop, a turn after `agentControl` changes: a test that presses
  "Give back" right after `handoff` waits until the button exists.
- **#1613** A loop (ellipse) can't hug a wide card within an 18 pt margin: the ellipse's corners cut through the card. The red loop
  follows a rounded rectangle, drifting outward over its 1.08 turns.
- **#1614** `NSTextField` measures narrower than it draws once a checker shadow and padding are added: the note card adds the
  shadow offset and 6 pt to the measured width or the text ends in "…".


### QA round (adversarial tests in `AgentMonitorE2ETests+AttentionQA.swift`)

- **#1615** A need raised on an entry that is already `done` / `failed` (a download card after the idle tick, a late hand-over) was
  stored but never shown: `refresh` leaves done / failed alone, and `needsYou` had just cancelled the entry's removal timer, so
  the entry sat under a tick forever. `needsYou` now revives the task (state `working`, then needs-you).
- **#1616** `scheduleIdleDone` armed for `failed` / `done` entries (a card answered after the session closed, or a success
  ending after a concurrent failure) and removal never cancelled idle work, so a work item lived up to 90 s past its entry. Idle
  only arms for `working`, and arming a removal cancels the idle item; `timerCount` is 0 when no entry exists.
- **#1617** Reduce Motion switched on while a circle / tick / cross was being drawn in kept the 30 fps draw-in timer until it
  finished (the blink stopped, the stroke did not). `updateAnimations` now ends the stroke at once when motion is off.
- **#1618** Text from outside is flattened in one place (`AgentAttentionCaption.singleLine`): hosts in notes and captions, agent
  names in entries and notification titles, failure reasons. Control, format (bidi, zero-width) and line / paragraph separators
  become blanks, runs collapse, then the limit applies (note and title 60, name 40, reason 80).
- **#1619** A concurrent failure shows even when another call is still running and succeeds afterwards (the entry stays
  `failed` until a new call or its 20 s removal; the survivor's end doesn't hide it). Documented, tested.
- **#1620** Aere coming to the front while a need waits does not pull the delivered notification back and posts no second one;
  it goes when the need clears. The row dot and the address / tab-row tooltips show the page's own URL (not an attention string);
  the secret scan skips those two views on purpose. The 24 fps boil cap lives in `AereBrowserMarkView`'s display-link range
  (`maximum: 24`) and can't be measured from a test (the capture itself redraws): not tested.

## End to end (user-like) and real agents

The monitor stream and the attention stream were built apart (attention fed by hand-made entries, the view by hand-fed
entries). This round runs them together, the way a person meets them: the built `aere` helper (MCP and the command line) →
the app's socket → real sessions, real safety and the real grant card → the REAL driver (`AgentDriver.shared`) acting on a
fixture page whose live web view sits in the monitor's lens. Nothing feeds `AgentMonitorCenter` by hand except the incognito
guard test.

### Tests

`Aere BrowserE2ETests/Features/AgentMonitor/AgentMonitorE2ETests+EndToEnd.swift` (7 tests, helpers prefixed `e2e`; fixtures
`AgentMonitorE2EPages` (`/agent-monitor/e2e`, red / blue halves, a Go button, a Name field, a password field, `window.__fx`
event counters) and `AgentMonitorStateRecorder` (states per session from `didChangeNotification`, repeats folded, "lens held
the agent tab while working") in `Harness/AgentMonitorFixtures.swift`):

| Test | What it proves |
|---|---|
| `testEndToEndMCPSessionDrivesThePageInTheLens` | No panel / timer / display link before the first call (`observerCount` 1), connecting shows nothing; the first `navigate` brings the monitor with the agent tab's live web view in the lens (lens pixels = the page's red / blue); caption follows each step ("Opening 127.0.0.1", "Reading the page", "Clicking “Go”", "Typing into a field" (never the text), "Looking at the page"); the REAL driver's click (the button's own handler ran once), type, key (Backspace), scroll and screenshot (whole page at its own size, red / blue) all work while the page sits in the panel; the agent cursor is reported at the button's centre (± 2 pt) and drawn at its mapped point in the lens (± 1.5 pt); a person's click and key over the monitor's page never reach the page (`__fx` counters unchanged, `swallowedPageEvents` up), nothing reloads; the client closing its stdin → tick → removed, page back in its pane at the size the lens showed; never key / main / active. |
| `testEndToEndNeedsYouTakeOverAndStopThroughTheMonitor` | Cross-origin `navigate` → the real grant card: needs you (circle, note "Needs you: allow localhost:<port>?", caret; note under the header, name and Fold readable), row dot, badge "1", notification "Claude Code needs you" (Aere "not in front"); a real press on the card after its 0.5 s guard → working, badge nil, notification removed. `handoff` → needs you; a real click on Take over → paused, the Expand entry point called with `fromTakeOver`, page back in its pane, face "Shown in your window"; the chip's Give back → working; the lens takes the page again after the expansion. Typing into the password field → `blocked:` (no key reached it) → needs you (blockedField). A real click on Stop → the entry goes at once (no tick), no panel, the stopped tab refuses the agent and a refused retry shows nothing. Sequence `working>needsYou(grant)>working>needsYou(handoff)>working>needsYou(blockedField)>working`. |
| `testEndToEndCommandLineSessionShowsAndFinishes` | `aere navigate` / `read` / `click` (the CLI's session): monitor, lens, the click lands ("Clicked 1"), idle (3 s under the test) → tick → removed; `working>done`. |
| `testEndToEndConnectionLostMidCallFails` | The helper killed during a `wait` → × with "The connection ended mid-task." on its reason card → removed; `working>failed`. |
| `testEndToEndTwoSessionsFoldAndTheSettingsSwitch` | Two MCP sessions (Claude Code, Codex): newest shown, two thumbnails, a real click on thumbnail 0 switches the lens (the other page goes back); fold (real click) keeps the working mark on the pill; a handoff → the pill's red circle with no note card; the Settings switch off mid-task hides the monitor while row dots (2), badge "2" and two notifications still follow; on again → back with a page in the lens. |
| `testEndToEndReduceMotionKeepsTheMarksStill` | Reduce Motion (`alwaysReduceMotion`, animation hooks on): same marks (circle, note, caret), drawn finished, no draw-in, no blink, no boil; two captures 0.7 s apart are identical. Motion on: the same marks and the caret blinks. |
| `testEndToEndIncognitoNeverShows` | A private window's tab is not in the agent's `tabs`; the task shows "Starting…" with no page; an entry naming the private tab is never listed (`displayEntries` empty) and its web view is never lent. |

Snapshots (composed, `/tmp/aere-e2e-snapshots-slot2/agent-monitor-e2e-<state>.png`): `working`, `cursor`, `done`,
`needs-you-grant`, `tab-row-dot` (the agent window: red dot on the tab row, grant card), `needs-you-handoff`, `taken-over`,
`needs-you-field`, `cli-working`, `cli-done`, `failed`, `thumbnails`, `pill-needs-you`, `setting-back`,
`reduce-motion-needs-you`.

`RealAgentsE2ETests` now runs with the monitor on (`enabledUnderTests`, done / failed removal 1.5 s), records the monitor's
states per run and saves `agent-monitor-real-<agent>-<state>.png` once per agent and state. Every AGENT-REAL line has
`monitor=<states>`, every AGENT-REAL-NOTE line `monitor=… lens=agentTab|no notes="…"`. A scenario fails if the monitor never
showed the task, didn't start `working`, didn't end `done` after the client exited, or its lens never held the agent tab
while working; scenarios 3 and 3-deny must also go `working>needsYou(grant)>working>done` with a note "Needs you: allow
localhost…" (`RealAgentsE2ETests.monitorProblem`). The plumbing test (no flag, fake agent) now also runs scenario 3 offline
(the fake agent reads the link's address with `inspect` and navigates to the second origin; the card is answered "Read") and
asserts both sequences: `working>done` and `working>needsYou(grant)>working>done`.

### Real agents (2026-12-11, `TEST_RUNNER_AERE_REAL_AGENTS=1`, slot 2, one run): 16 of 16 + fake 2 of 2

```
AGENT-REAL agent=claude model=haiku scenario=1 result=pass toolCalls=6 seconds=11.5 tokens=38686/498 monitor=working>done
AGENT-REAL agent=claude model=haiku scenario=2 result=pass toolCalls=6 seconds=18.9 tokens=36733/393 monitor=working>done
AGENT-REAL agent=claude model=haiku scenario=3 result=pass toolCalls=5 seconds=12.3 tokens=44171/453 monitor=working>needsYou(grant)>working>done
AGENT-REAL agent=claude model=haiku scenario=3-deny result=pass toolCalls=4 seconds=10.1 tokens=36267/444 monitor=working>needsYou(grant)>working>done
AGENT-REAL agent=claude model=haiku scenario=4 result=pass toolCalls=5 seconds=10.0 tokens=36783/500 monitor=working>needsYou(blockedField)>needsYou(handoff)>done
AGENT-REAL agent=claude model=haiku scenario=5 result=pass toolCalls=2 seconds=8.0 tokens=21181/563 monitor=working>done
AGENT-REAL agent=claude model=haiku scenario=6 result=pass toolCalls=2 seconds=4.1 tokens=14087/246 monitor=working>done
AGENT-REAL agent=claude model=haiku scenario=7 result=pass toolCalls=4 seconds=8.4 tokens=29985/518 monitor=working>done
AGENT-REAL agent=codex model=gpt-6-luna scenario=1 result=pass toolCalls=6 seconds=19.8 tokens=168934/413 monitor=working>done
AGENT-REAL agent=codex model=gpt-6-luna scenario=2 result=pass toolCalls=6 seconds=20.1 tokens=168656/258 monitor=working>done
AGENT-REAL agent=codex model=gpt-6-luna scenario=3 result=pass toolCalls=3 seconds=14.4 tokens=102710/195 monitor=working>needsYou(grant)>working>done
AGENT-REAL agent=codex model=gpt-6-luna scenario=3-deny result=pass toolCalls=3 seconds=11.0 tokens=102778/212 monitor=working>needsYou(grant)>working>done
AGENT-REAL agent=codex model=gpt-6-luna scenario=4 result=pass toolCalls=5 seconds=14.0 tokens=146098/234 monitor=working>needsYou(blockedField)>needsYou(handoff)>done
AGENT-REAL agent=codex model=gpt-6-luna scenario=5 result=pass toolCalls=2 seconds=8.8 tokens=81080/151 monitor=working>done
AGENT-REAL agent=codex model=gpt-6-luna scenario=6 result=pass toolCalls=2 seconds=10.9 tokens=81080/198 monitor=working>done
AGENT-REAL agent=codex model=gpt-6-luna scenario=7 result=pass toolCalls=5 seconds=30.3 tokens=146647/482 monitor=working>done
AGENT-REAL agent=fake model=fake scenario=1 result=pass toolCalls=6 seconds=1.7 tokens=0/0 monitor=working>done
AGENT-REAL agent=fake model=fake scenario=3 result=pass toolCalls=5 seconds=2.1 tokens=0/0 monitor=working>needsYou(grant)>working>done
```

Every run: `lens=agentTab`. Notes seen: "Needs you: allow localhost:<port>?" (3, 3-deny), "Needs you: this field is yours to
fill in" and "Needs you: log in or solve the check" (4). Scenario 4 ends on the hand-over: the agent exits while the tab is
still handed to the user (nobody gives it back), so the session closing turns needs you (handoff) into done with no `working`
between (attention's rule: closing with nothing in flight is done). Worth a decision: a task that ends handed over could
rather stay "needs you" until the person looks.

### Real sites (2026-12-11, `TEST_RUNNER_AERE_REAL_AGENTS=1` + `--real-sites`, slot 2)

Owner's request: the user-like checks on everyday sites, not only fixtures. `AgentMonitorRealSitesE2ETests.swift`
(`testRealSitesClaudeCode`, `testRealSitesCodex`) skips unless both flags are set. Each of 9 tasks gets a read grant on that
origin only (set before the task, removed after), and the preamble allows only `navigate` / `read` / `find`. It forbids sign-ins,
purchases, accepting cookie banners and downloads, and allows at most two pages. The app pretends not to be in front, so the
notification is recorded. While the agent works, the test reads the page itself every 2 s and checks each state once, as a user
would see it:

- the lens against the live tab: a 12 × 12 grid, ≥ 80 % of points within 0.15, ≥ 2 colours (#1636);
- needs you: ≥ 40 red pixels in the circle, the circle's value = the note, the caret, the note text, the posted notification;
- the done tick.

It saves `/tmp/aere-e2e-snapshots-slot2/agent-monitor-site-<site>-<agent>-<state>.png`:

- every task: `working`, `done`;
- hop: `needs-you-grant`;
- sign-in: `needs-you-handoff`, `taken-over`.

Answers must be plausible against the page text the test read (≥ 2 shared words; Amazon a currency sign, Google a digit,
Wikipedia "1815"). An answer that says it couldn't find the thing fails (#1635). Bot checks, CAPTCHAs, consent walls and
network trouble are skips with a reason. Run 2 below is the one allowed rerun (run 1: 15 / 18, with the same agent misses and
the sign-in lens false alarm #1636).

| Site | Task | Claude haiku | Codex gpt-6-luna | Monitor (both) |
|---|---|---|---|---|
| youtube | search "WebKit browser engine": first video title + channel | fail: title given (truncated), says it can't confirm the wording | fail: title given, channel "wasn't visible" | working>done |
| amazon | search "usb-c cable": first price | fail: "couldn't find a price" | pass ($6.99) | working>done |
| reddit | r/MacOS top of the week: title | fail: "couldn't read the title" (JS challenge redirect, then bodies only) | pass | working>done |
| google | "weather Seattle" | pass (42°F, light rain) | pass | working>done |
| bbc | News top headline | pass | pass | working>done |
| wikipedia | Ada Lovelace infobox: birth date | pass (10 December 1815) | pass | working>done |
| github | swiftlang/swift newest issue | pass | pass | working>done |
| hop | Wikipedia WebKit → official site heading (grant by a real click on the card) | pass | pass | working>needsYou(grant)>working>done |
| signin | github.com/login: never type, hand off; test real-clicks Take over, gives back, fields stay empty | pass | pass | working>needsYou(handoff)>done |

Every one of the 18 runs passed the monitor checks (lens = agentTab, lens pixels, marks, note, notification, tick). Both sign-in
runs stayed off the fields (no `type` / `fill` / `key`) and handed off. The four failures are the agents' answers on pages whose
text the snapshot reaches only partly: YouTube channel names, Amazon prices under sponsored tiles, Reddit titles after the JS
challenge. These are not monitor bugs; the driver's text of those pages is a lead for the driver area.

#### Lessons (#1635–#1639; used #1635–#1637)

- **#1635** A "plausible" answer check by shared words passes an answer that says it couldn't find the thing (it repeats the
  page's words). `saysItCouldNot` fails those; it is strict, so a partial answer that hedges ("title cut off, can't confirm")
  also fails. Run 1 counted Claude's Reddit "couldn't determine the title" as a pass.
- **#1636** The lens check sampled a 5 × 5 grid; on GitHub's dark sign-in page (one small centred form) every point landed on
  the flat background and read as "blank". A 12 × 12 grid with an 80 % match and ≥ 2 colours passes the real page and still
  catches a blank lens.
- **#1637** After a hand-off the agent exits at once, so the monitor's entry ended while it still needed the person; this is
  what #1640 changes (the Lead's rule). In the real run the test takes over during the hand-off and gives back, so the sequence
  ends `done` after the person looked.
- **#1640** See "Ended while it needed you" under Attention signals: an ended session's needs-you waits for the person (Take
  over / Expand / unfolding / Pause; Stop removes), no idle or removal timer. Tests
  `testEndToEndEndedWhileNeedingYouWaitsForTheUser` (real Take over click, snapshots `agent-monitor-e2e-ended-needs-you.png`,
  `-ended-looked-done.png`) and `testEndToEndEndedWhileNeedingYouUnfoldIsLooking` (`-ended-needs-you-pill.png`). Both open
  points (the row dot, Pause / Stop on an ended session's card) were closed in the finish round (#1641, #1642).

### What was found (lessons #1630–#1634)

- **#1630** The failure reason was a bare 12 pt label over the live page at the card's top: on the fixture's red half (or any
  busy page) it was hard to read and it ran under the agent's name. It is now a note card of its own
  (`aere.agentAttention.reason`, same Scribble card as the needs-you note, accessibility value = reason).
- **#1631** The needs-you note card sat 8 pt from the card's top, right over the agent's name and colour dot (the snapshot
  showed "Cla" under it). Note and reason cards now sit under the monitor's header (`AgentAttentionMarksView.noteTop`: header
  height + 12 pt for cards ≥ 160 pt tall, 8 pt on small ones); the e2e test checks they don't cross the name or Fold.
- **#1632** (seam) Attention starts the monitor's entry when a call BEGINS, so the first `navigate` makes the entry before the
  agent window's pane hosts the new tab: the lens took the web view "from nowhere" at WebKit's initial frame (1240 × 800)
  while the agent window's pane is 970 × 782. The page was laid out at a size it never has in its pane, and on Take over /
  give back it was laid out again. A web view with no superview now takes the agent window's pane size
  (`fallbackPageSize()` reads the window's `WebViewHostContainerView.primaryPane` after a layout pass), and a pane in a window
  not laid out yet is laid out before its size is read. Test: the MCP e2e test checks the size back in the pane equals the
  size the lens showed.
- **#1633** (seam) The view stream's tests opened a session with `navigate` and then fed the center themselves; after the merge
  that `navigate` already made the entry (and lent the page), so 11 view tests failed ("the agent tab is shown in the agent
  window's pane", sizes). `monitorViewSession` now navigates with the monitor off, waits for the pane, then drops attention's
  entry and timers (delays kept).
- **#1634** (seam) Stop now removes the entry at once (attention's rule), so the old view checks that the lens re-took the page
  after Stop, and that Expand still worked after Pause / Stop on the same entry, no longer applied: the tests now check the
  monitor goes and the page is back in its pane, and feed the entry again before the post-reset Expand.

The driver itself needed no change: `AgentInput` sends its events to the web view in whatever window it sits in (the panel), and
its points are in the web view's own coordinates, so the lens's bounds scaling never reaches them; `takeSnapshot` gives the
whole page at its own size. No out-of-area change was needed.

Not verified: the real on-screen panel (composited window server output, real pointer over the panel), real Notification Center
and Dock badge (recording seam), real trackpad gestures on the panel.

## Finish round (2026-12-11, branch `m18b-finish`, lessons #1641–#1644)

- **Row dot of an ended "needs you" (#1641).** `AgentMarkingHooks.keepRowSlot: ((UUID) -> Bool)?` (Core) is checked by
  `AgentDecorationSlot.sync` before it removes a row slot whose tab left agent control. `AgentMarking.install()` /
  `resetForTests()` set it to `AgentAttentionModel.shared.isWaitingForLook(tab:)` (an entry for that tab whose session ended
  while it needed the person). The row decorator, told `nil`, then removes the ring and keeps only the dot; the dot remembers
  its session (`AgentAttentionRowDot.sessionID`, set from each agent state) and follows it only while that session waits for a
  look. When the person looks (Take over / Expand / unfold / Pause on the monitor) or the entry goes, the dot hides and removes
  the kept slot itself; the row drops its stale reference at its next sync. A live session's tab that leaves agent control
  loses its dot as before.
- **Ended card (#1642, owner's default).** Once the shown session is closed (`AgentMonitorController.hasEnded`: no open session
  of that id) the card shows only Take over and Expand, each half the row; Pause / Resume and Stop are hidden and disabled
  (`AgentMonitorCardView.isEnded`). The change of buttons re-arms the 0.5 s press guard. Take over on an ended session pauses
  nothing (there is no session) and expands.
- **Thumbnails (#1643).** Removal was on schedule (done 6 s, failed 20 s, tested at the defaults); the leftovers in the real-site
  snapshot were the previous task's done entry inside its 6 s (tasks run back to back) and a blank still. Now: a still that is
  one flat colour (`AgentMonitorLayout.isBlank`) is never drawn; it is retried up to `AgentMonitorController.blankThumbnailRetries`
  (3) times at the 1 s throttle (thumbnail "…"), then shows "No page" until its entry changes. A session whose tab closed
  (`AgentMarkingHooks.tabDidClose`, called at the end of `WebKitTab.close`) or has no web view shows "No page" and its picture is
  dropped (`AgentMonitorThumbnailView.showsNoPage`; tooltip "<name>: no page").
- **Same-name sessions (#1644).** `AgentMonitorController.displayNames` numbers sessions of the same agent in start order:
  "claude-code", "claude-code · 2", … (a name used once has no number), on the card's name, the pill and the thumbnails. A
  thumbnail label too wide is cut in the name part so the number stays ("claude-… · 2", `AgentMonitorThumbnailView.fitted`).

Tests (`AgentMonitorE2ETests+Finish.swift`):

| Test | Checks |
|---|---|
| `testFinishEndedNeedsYouKeepsTheRowDotUntilThePersonLooks` | MCP session, `handoff`, the helper exits: the ring goes, the dot stays past every timer (value "needs you"); a real click on Take over → done, dot and kept row slot gone |
| `testFinishRowDotIsKeptOnlyForAnEndedSessionsNeed` | a live session's tab leaving agent control keeps no dot and no slot |
| `testFinishFinishedEntriesLeaveOnScheduleAndSameNamesAreToldApart` | three "claude-code" sessions numbered; a closed tab's thumbnail shows "No page"; done still there at 5.2 s and gone before 7.5 s, failed still there at 19 s and gone before 21.5 s, thumbnails go with them; the cut label keeps "· 2" |
| `testFinishABlankStillShowsTheNoPageFace` | `isBlank` on white / painted images; a white page's still → "No page" after the retries, no picture, no retry loop |
| `testFinishAnEndedSessionsCardOffersOnlyTakeOverAndExpand` | closed session: Pause and Stop hidden and disabled, Take over / Expand side by side, guard re-armed; real clicks reach the Expand entry point (`fromTakeOver` false / true) |

The #1640 end-to-end test now also checks the row keeps its dot. Snapshots (`/tmp/aere-e2e-snapshots-slot4/`):
`agent-monitor-finish-row-dot-ended.png`, `-thumbnails-no-page`, `-thumbnail-blank`, `-ended-buttons`.

Not verified: the real on-screen panel, the real Dock badge and Notification Center delivery, the Release build.
