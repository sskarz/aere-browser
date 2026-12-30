# The agent monitor

While an agent acts in Aere, a small floating card (picture in picture) shows its live tab, and the monitor's marks, the tab row, the
Dock and a notification say when it needs the person. All of it is in `Aere Browser/Agents/Monitor/`, installed by
`AgentSessionsFeature`; the switch is in `Agents/Settings/AgentsMonitorSection.swift`. **Ids are not listed here**: the headers of
`AgentMonitorPanel.swift` (`aere.agentMonitor.*`) and `AgentAttentionMarks.swift` (`aere.agentAttention.*`) have them. Lessons #1590 to
#1598, #1610 to #1620, #1630 to #1637, #1640 to #1644, #1702 and 2365 in `docs/bugs-and-lessons.md`.

Two halves meet only in `AgentMonitorContracts.swift`. **Attention** (`AgentAttentionModel`) writes one `AgentMonitorEntry` per session
into `AgentMonitorCenter`; the **panel** (`AgentMonitorController`) reads it and hosts attention's marks (`AgentMonitorFactory`).

## Rules for both

- **Nothing runs without an entry:** the panel's side keeps one observer of the center; no panel, timer or display link. The thumbnails
  and the idle and removal delays are single work items, never a repeating timer.
- **Private windows never show:** sessions refuse them, and `displayEntries()` filters them again.
- **What the agent or a page wrote is not trusted.** Names, hosts, captions and failure reasons become one line without control, bidi or
  zero-width characters, cut to a limit (`AgentAttentionCaption.singleLine`, `AgentMonitorCardView.displayText`). Cursor points that
  aren't finite are dropped, the rest kept inside the page: `Int(Double.nan)` traps.
- A caption never holds typed text ("Typing into a field").
- **Off under the XCTest host** unless a test sets `AgentMonitorController.enabledUnderTests`: other agent tests expect the web view in
  the agent window.

## The panel

- **When it shows:** `aere.agents.showMonitor` (on by default), an entry exists, Aere isn't away (quit but still working for its agents),
  and the person isn't already looking at the page. When every listed page is in front of them (`isViewedByPerson`) the panel is ordered
  out, and it comes back where it was when they look elsewhere. Off closes it and gives the page back; the other signals go on.
- **Which session:** the one picked by its thumbnail, else the first that needs the person, else the newest; never one whose page they
  are looking at.
- **It never takes the focus:** never key or main, never activates Aere. Floating, on all Spaces. It starts in the bottom-right corner,
  or left of an open Agent pane it would cover; the place is chosen for the height the card gets once it has a page (2365). Folding to
  the pill keeps the bottom-right corner.
- **A session without a tab** has a card with only the name and the caption: no lens, no buttons (each needs a tab).
- **View only.** `AgentMonitorPanel.sendEvent` swallows keys, scrolls, gestures and every press over the page but a left click, which goes to
  the card's own picture button or dock (`takesPresses(on:)`), never to the web view. The agent still
  works there, because `AgentInput` calls the web view's own `mouseDown` / `keyDown` and never goes through `sendEvent`.
- **Press guard:** presses in the first 0.5 s after the panel appears or its buttons move are dropped, so nobody presses what just slid
  under the pointer. So it does when the buttons become others (Pause to Resume: a double-click must not do both). A change of words
  only (a caption) must not re-arm it.
- **Buttons act on a mouse-up inside, without AppKit's tracking loop,** and accept the first mouse: in a panel that is never key, the
  loop waits for events in its own run-loop mode.
- **Watch mode counts on the lens:** an unfolded card on screen that shows the tab live is "in front" for banking, health and government
  sites (`AgentWatchMode`); a folded one isn't.

### Lending the web view (`AgentMonitorLender`)

- The live `WKWebView` itself moves into the lens, at the frame size it has. Never resize, transform or reload it or touch its page:
  the lens's bounds are the whole page and its frame is the page fitted into the card, so AppKit scales it, and points convert right.
- It is taken only from nowhere, from the driver's off-screen host, or from an agent window that isn't key, main or just expanded.
  Never from a window of the person's, another panel or the miniplayer.
- A web view in no view yet gets the size of the agent window's pane, not WebKit's first frame, so the page is laid out once (#1632).
- `TabPaneView.syncContent` can take its web view back at any state change. The lens notices (`willRemoveSubview`) and the controller
  decides again one turn later. Never `detachAll()` the pane: that drops the agent's chip and ring.
- Given back on close, fold, switch, Expand and Take over: origin zero, autoresizing again, shown by its pane if that still hosts the
  tab. `MiniplayerPanel.repairStaleHiddenFlag` runs now and a turn later (#923). The web view of a closed tab goes to no pane.

### Buttons

(2026-12-29, [cards and their buttons](../design/cards-and-buttons.md)) The step stands under the name; Stop is a red ring beside Fold, also
in the pill. The other buttons lie on the page, on a dock (`AgentMonitorDockMode`):

| The agent | On the page | When it is there |
|---|---|---|
| works | Pause, **Take over** | the pointer is over the page (always with VoiceOver) |
| waits, paused here | **Resume** | always, the page dimmed |
| waits, its tab was taken over from the card | **Give back** | always, the page dimmed |
| needs you | **Take over** | always |
| is done, failed or left | **Open**, and no Stop | the pointer is over the page |

- **A press on the page** opens the agent's tab (`aere.agentMonitor.expand`; Expand in this document). **Take over** pauses the agent and
  expands; **Pause / Resume** brings nothing in front; **Stop** ends the task.
- **`AgentMonitorController.expandHandler` is the one way to show an agent's tab:** Expand, Open, Take over and the grant card's "show the
  page" call it. The default (`bringAgentTabInFront`) first asks `AgentPaneFeature.handleExpand` (a window of the person's that has the
  tab selects it and opens the chat's pane), else brings the agent window in front.

### Thumbnails (two or more sessions)

- In start order, at most 12, the shown one always among them. One still per session per second at most, only after its entry changed;
  none while folded or for a session not listed.
- `takeSnapshot` needs the web view in a window, so an unselected agent tab shows "…" until the lens has shown it. A still of one flat
  colour is never drawn: tried again 3 times, then "No page", as for a closed tab.
- Sessions of the same agent are numbered ("Claude Code · 2"); a label too long is cut in the name, never in the number. The numbers
  follow the listed entries, so they shift when an older one leaves.

## Attention signals

`AgentSession` wraps its calls in an `AgentAttentionCall`; `AgentGrantPresenter`, take over, give back, Stop and closing tell the model.
An entry starts when a call **begins**, so the first `navigate` has an entry before it has a tab: `tabID` is set when the tab opens, and
the row dot can't show for that first card. A retry on a tab the person has paused starts none.

| State | When | Goes |
|---|---|---|
| working | a call runs | |
| needs you: `grant`, `download` | a card is on screen (a queued one doesn't count) | the card ends, whatever ended it |
| needs you: `handoff` | the agent handed the tab over | the person gives it back |
| needs you: `blockedField`, `consent` | a password, card or code field, or a payment, sign-in or security page was refused | the next step succeeds, or give back |
| done | the client closed with nothing in flight, the Agent pane chat's turn ended, or 90 s without a call | 6 s later, and never while the pointer is over its page (#2488) |
| failed | the session ended in a call, an internal error, a crashed page | 20 s later, or a new call |

- The last open need is the one shown. Stop, and turning Agents off, remove the entry at once.
- **A need raised after done or failed starts the task again** (#1615). Idle is armed only for `working`, and arming a removal cancels
  it, so no work item outlives its entry (#1616). A failure stays though another call still runs and succeeds (#1619).
- **`handoff` runs outside `guarded`:** taking over a tab cancels its calls, and this one must answer (#1610).
- `classify` knows a refused field or page by the words of the error (`AgentHardBlocks`, "password, card or one-time-code"): change those
  words and this together.

**Ended while it needed you (#1640).** Agents often exit right after a hand-over. A session that ends in `handoff`, `blockedField` or
`consent` is not done: it stays "needs you", without timers, until the person looks (Take over, Expand, unfolding the pill); then it is
done. Turning Agents off removes it. A `grant` or `download` card goes with its session, since nothing is left to answer. The tab row
keeps its red dot too, though the agent let go of the tab: `AgentMarkingHooks.keepRowSlot`, asked by `AgentDecorationSlot.sync` (#1641).

### Marks

- Working: the window mark, moving. Needs you: a red loop around the card, a note and a caret. Done: a tick. Failed: a cross and the
  reason. **Red is only for the loop, the caret and the row dot.** The pill has smaller marks and no note or reason.
- The header mark sits left of Fold and the notes under the header, on cards of their own, so the name and Fold stay readable (#1631)
  and the reason can be read over any page (#1630). A card without a page has none: its caption line says it, on more lines when
  needed (`AgentMonitorCardView.message(for:)`).
- Reduce Motion: the same marks, drawn finished, nothing moves; switched on in the middle of a stroke, it ends the stroke (#1617).
  Off screen nothing moves either. Tests turn motion on with `AgentAttentionMarksView.animatesUnderTests`.

### Dock badge and notification (`AgentAttentionSignals`)

- The badge counts sessions that need the person, not cards. The notification is posted once per need, only while Aere isn't in front (or
  shows nothing), never for a muted project, and taken back when the need ends, not when Aere comes to the front (#1620).
- Clicking it only brings Aere forward. A project's own notes go to their chat (`KeepWorkingActions.follow(note:)`).
- Under tests `RecordingAgentAttentionSystem` replaces both.

## Tests

- `AgentMonitorE2ETests` (`Aere BrowserE2ETests/Features/AgentMonitor/`): `+View` and `+ViewQA` (panel, lens), `+Attention`,
  `+AttentionMarks` and `+AttentionQA` (signals), `+EndToEnd` (the real helper, driver and grant card), `+Finish` (ended sessions,
  thumbnails), `+ReviewMisc`. Fixtures: `Harness/AgentMonitorFixtures.swift`. Layout and text: `Aere BrowserUnitTests/AgentMonitor/`.
- A `navigate` already makes an entry. A test that feeds the center itself opens its session with `monitorViewSession` (#1633).
- `RealAgentsE2ETests` (opt-in: `TEST_RUNNER_AERE_REAL_AGENTS=1`) also checks the monitor's states in each scenario (`monitorProblem`);
  its plumbing test does so offline with a fake agent.

### Real sites

`AgentMonitorRealSitesE2ETests.swift` (`testRealSitesClaudeCode`, `testRealSitesCodex`) needs that flag and `tools/e2e.sh --real-sites`;
the command is in its header. Keep its rules: a read grant for the task's site only, no clicks, typing, sign-ins, purchases, cookie
banners or downloads, two pages at most. A bot check, consent wall or network trouble is a skip. An answer that says it couldn't find
the thing fails, though it shares words with the page (#1635).

## Known gaps

- Agents get only part of the text of some pages: YouTube channel names, Amazon prices under sponsored tiles, Reddit titles after its
  script check. That is the driver's reading, not the monitor.
- Every change of the center refreshes at once: refreshes aren't joined, and a lent web view keeps its full frame rate.
- Not covered by tests: the panel on a real screen (floating level, all Spaces, fade and fold, dragging, trackpad gestures), Expand
  activating Aere, the real Dock badge and Notification Center.
