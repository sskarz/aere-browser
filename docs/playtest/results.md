# Play-test sweep, 2026-12-13: results

The rows are from [feature-inventory.md](feature-inventory.md). Tested on the Mac mini from `origin/main` Dev builds, using E2E slots 8–9.

**What "tested" means here.** Real-input play-testing through computer use was **BLOCKED** because nobody was at the Mac to approve screen access. So each area was checked in three steps:
1. A subagent read the code and the feature doc, row by row, and looked for bugs and doc mismatches.
2. Every suspected bug got an E2E probe: a test that drives the real app with posted NSEvents (keys, clicks, scrolls) inside the test host. The probe had to **fail on unmodified main** first.
3. The bug was fixed and the probe now passes.

Status legend:
- **COVERED**: an existing E2E test exercises the row with real events, and it passes on main.
- **FIXED**: a bug found in this sweep, fixed in the PR named, with a regression test (E2E; property tests for #58).
- **CODE-READ**: checked only by reading code. Not a PASS.
- **GAP**: works as built, but the inventory expects something not built, or the docs disagree. Needs a product decision.
- **BUILT (#N)**: a GAP the owner decided to build, built and tested in the PR named (2026-12-13 decisions).
- **DECIDED**: a GAP the owner decided to keep as it is; the docs now say so.
- **NEEDS-REAL-INPUT**: can only be judged by a person or by computer use. These rows are listed at the bottom for the morning.

## Fixes merged

| PR | Area | What was wrong (#59–#63: each confirmed by an E2E probe that failed on main; #58: found by property tests) |
|---|---|---|
| #58 | tear | `tools/props` property and model tests (tear 0.3.1). They found 3 bugs, all fixed: `AgentRPCChannel` took `"id": true` as response 1; `AgentChatText.line` left a trailing space after cutting at 300; `SpaceColor` hue normalisation drifted by one ulp on a second pass for hues in (−1, 0), and −0.0 wasn't folded to 0 |
| #59 | E (downloads), F/G (capture) | A failed download left the cut-off file under its real name and showed no notice. The tag said "Saved to Downloads" for files saved elsewhere. Capturing a window into a Sketchbook made an `about:blank` clip with a dead link |
| #60 | A (tabs, Spaces) | ⇧⌘T lost back history. Delete Space didn't ask first (pinned tabs, notes and Sketchbooks were gone for good). Move to Space un-pinned pinned tabs. An empty Today folder was left behind. The tab menu had no Copy URL. Folder rename skipped name cleaning. Archiving a tab didn't select the neighbour |
| #61 | B (Command Bar) | Exact command titles ran the wrong command ("Import Passwords" → Import from Another Browser, "Capture Whole Page" → Capture Region). Short text matching many commands pushed the web search and open tabs off the card. `@github` with Agents off started nothing instead of searching |
| #62 | I/K (settings, menus) | ⌘W with Settings in front closed a browser tab behind it, and Settings stayed open. "Block ads" switched off in Settings didn't cover Spaces made later. Page and Notes menu items stayed enabled and did nothing with no browser window |
| #63 | H (agents) | Reopening a chat whose own copy was removed said "Resource not found". ⌘Q left agent process groups running. Timeouts read "The agent answered something Aere doesn't understand". Closing a chat removed its copy while the agent was still writing. A failed chat kept the Lead's queued messages forever |

## Per area

### A. Tabs, sidebar, Spaces, folders, profiles, windows

| Row | Status | Note |
|---|---|---|
| A1, A4, A6, A9–A12, A16, A17 | COVERED | Spaces, sidebar, windows, profiles and split E2E classes |
| A2 | FIXED #60 | ⇧⌘T now keeps back history (up to 10 entries) |
| A3 | DECIDED | ⌃Tab stays most-recently-used order (owner, 2026-12-13); documented in `features/m13b-shortcuts-search-pip.md` and the inventory; ⌘1–9 fine |
| A5 | FIXED #60 | Copy URL added to the tab menu |
| A7 | BUILT (#69) | ⌃1–⌃8 switch to Space N, ⌃9 to the last Space (rebindable, View ▸ Switch to Space); Settings ▸ Shortcuts warns when macOS Mission Control takes ⌃1–9. Swipe is still NEEDS-REAL-INPUT. `docs/features/space-keys-archive-pinned-peek.md` |
| A8 | FIXED #60 | Delete Space asks first |
| A13 | BUILT (#69) | Settings ▸ Browsing ▸ "Archive Today tabs after": 12 hours (default), 1 day, 1 week, 1 month, Never. Shortening never archives open tabs at once (their clock restarts at the change) |
| A14 | BUILT (#69, sign-in hand-back #82) | A plain click in a pinned tab or Favorite on a link to another site (registrable domain) opens Peek; same-site links, modifier clicks, target=_blank, scripts, redirects and forms unchanged. (Beta 26 review) A sign-in in that Peek that heads back to the pinned site finishes in the pinned tab (Peek closes, tab selected) |
| A15 | DECIDED | ⇧⌘C stays Copy URL (owner, 2026-12-13); documented in `features/m13b-shortcuts-search-pip.md` and the inventory |
| A10 naming | BUILT (this PR) | "Incognito" is "Private" in every visible string (File ▸ New Private Window ⇧⌘N, switcher, manager, sidebar footer, start page, window title, Command Bar "New Private Window" also found by "incognito") |
| B intranet names | BUILT (this PR) | `jira.acme`: Return searches, "Open" one row down (#70, verified); once opened, the name opens first for that profile (not private windows; forgotten by Clear Browsing Data / Forget This Site) |
| Edge 200 tabs, drag to Dock/desktop | NEEDS-REAL-INPUT | |
| Edge long/RTL/emoji titles, ⌘W spam, last tab, delete only Space | CODE-READ | |

### B. Address bar and Command Bar

| Row | Status | Note |
|---|---|---|
| B1–B3, B6, B7 | COVERED | |
| B4 | FIXED (#61) | Every title and every keyword runs its own command (tested for all AppCommands) |
| B5 | BUILT (#70) | `yt cats` makes "Search YouTube for cats" the first row, so Return searches the site; exact command titles/aliases still win, loose command matches come after (`CommandBarCommandsE2ETests+AddressBar`) |
| B8 | DECIDED | Search suggestions stay ON by default (owner, 2026-12-13); `features/apps-2026-12-10.md` and the inventory now say so |
| B8 (beta 26 review) | BUILT (this PR) | An `@` agent task ("@claude fix the auth bug") is never sent to the suggestion provider, Agents on or off (`SearchSuggestionsE2ETests+AgentTasks.swift`, #1992) |
| Edge `@claude` with Agents off | FIXED (#61) | Searches |
| Edge `javascript:`, `data:`, long paste, IDN | COVERED | |
| Edge | BUILT (#70) | `node.js`, `notes.txt` (not a real TLD per the public suffix list) and bare `readme.md` / `setup.py` (file-type TLDs) search; the address is one ↓ away and a visited site of that name opens first |
| Edge | GAP | Loose "keyword + words" runs the command first (deliberate, per the code comment), and the exact keyword "github" beats a visited github.com |

### C. Pages

| Row | Status | Note |
|---|---|---|
| C2–C13 | COVERED | |
| C1 swipe feel | NEEDS-REAL-INPUT | |
| Edge | BUILT (#76) | HTTP Basic / Digest sign-in sheet (Passwords prefill + Remember), "Leave this page?" for `beforeunload` (⌘W, reload, navigation, window close, quit), certificate card "Show details" + "Visit anyway (not safe)", "The connection was lost" distinct from "You're offline" (`docs/features/pages-2026-12-13.md`, `PageSafetyE2ETests`) |
| C14, C16 (beta 26 review) | BUILT (this PR) | No "Visit anyway" for HSTS hosts (recorded per profile, saved with expiry, never for private windows, forgotten by Forget This Site / Clear Browsing Data) or preloaded TLDs, with a line saying why; exceptions per host and port; a wrong HTTP password (403, or a background request) is never saved (`PageSafetyE2ETests+BundleFixes.swift`, #1990, #1991) |
| Edge | GAP | zoom is allowed on `file://` and agent tabs |
| C15 ⌘Q while asking | BUILT (this PR) | ⌘Q while "Leave this page?" (from ⌘W / ⌘R / a window close) is showing brings it forward; Leave goes on with the quit, Stay cancels it (was: quit cancelled silently). `PageSafetyE2ETests/testQuitWhileLeavePageQuestionIsShowing` |
| Edge (commands) | BUILT (#70) | Reader, Find on Page, Zoom In, Zoom Out, Actual Size and Web Inspector are Command Bar commands, offered only with a web page in front (Reader only on an article) |

### D. Media

| Row | Status | Note |
|---|---|---|
| D1, D4 | COVERED | |
| D2 real PiP, D3 smoothness, D5 media keys | NEEDS-REAL-INPUT | |
| GAP: Now Playing has no scrub or skip | BUILT (#71) | Skip ±10 s, timeline with times, previous / next where offered, live streams: media card, miniplayer, Now Playing (D6) |
| Media card PiP closed the miniplayer | BUILT (#71) | Opens Apple's PiP, handing over from the miniplayer (#1901, D7) |
| Miniplayer grab zone too small | BUILT (#71) | Edges + 26 pt corners, controls keep clicks (#1902, D8) |

### E. Downloads

| Row | Status | Note |
|---|---|---|
| E1, E3, E4 | COVERED | |
| Edge failure | FIXED #59 | |
| E2 | BUILT (#81) | Pause / Resume (kept across a relaunch) and Try Again in the download tag, the Downloads card and the Library; `docs/features/download-pause-retry-2026-12-13.md` |

### F. Capture, G. Sketchbooks / Notes / Library / Feeds

| Row | Status | Note |
|---|---|---|
| F1–F4, G1–G4 | COVERED | |
| F3 window → Sketchbook | FIXED #59 | |
| G4 edge, feed over 5 MB | BUILT (#68) | Cut at 5 MB while downloading, back to the last whole item; the 25 newest are kept and the folder's status says only part of the feed was read (#1920) |
| Labels | BUILT (#68) | Capture notes count screens ("only the top 19 screens of about 24 were captured"); the damaged-Sketchbook message names no folder or file |

### H. AI, agents, Project Spaces

| Row | Status | Note |
|---|---|---|
| H1–H3, H5–H7, H9, H10 | COVERED | Fake-agent E2E |
| H8 | FIXED (#63) | |
| Edge quit with running chats, timeouts, close while writing, Lead queue | FIXED (#63) | |
| H4 live agents | NEEDS-REAL-INPUT | |
| H4/H10 agent lists disagree (Settings had Cursor, not Copilot; the pane had Copilot, not Cursor) | BUILT (#74) | One roster (`AereAgentRoster`) for Settings, the pane, onboarding, @agent, Hand to, Add a Lead; same order, names, logos, states; Cursor's pane row and Copilot's Settings row say what Aere can't do; Copilot has Set up in Settings. `AgentPaneE2ETests+AgentLists` |
| H9 Needs you pill on a new project (beta 25) | BUILT (#77) | The pill shows only while something waits ("Needs you · N", red), fades in and out; Mute stays in the Space menu |

### I. Privacy, security

| Row | Status | Note |
|---|---|---|
| I1 | FIXED (#62) | Later Spaces |
| I2–I5, I8, private window | COVERED | |
| I3 privacy report on clear | BUILT (#68) | Clear Browsing Data removes only its range's days from the Privacy Report (it emptied all 30 days); Forget This Site removes only that site's rows, proven by real clicks (#1921) |
| Privacy labels | BUILT (#68) | "Use extra ad and tracker lists" with a plain line naming EasyList and EasyPrivacy; "Show a developer bar on sites running on this Mac" with a line saying what it shows |
| I6 camera/mic/location, I7 Touch ID | NEEDS-REAL-INPUT | The location prompt only exists on macOS 27 |

### J. Extensions, web apps, Flight Paths

| Row | Status | Note |
|---|---|---|
| J3 | COVERED | |
| J1, J5 | CODE-READ | |
| J2 open from Dock, J4 default browser and links from Mail | NEEDS-REAL-INPUT | J2 launcher: BUILT (#68): it opens the installed Aere with its bundle id (/Applications, then ~/Applications, then LaunchServices), never a stray build; old launchers are rewritten (#1923). Release launchers no longer carry the test switches (BUILT (this PR), #1993). The Dock click itself still needs a person |
| K ChatGPT plan line | BUILT (#68) | "Checking…" forever: the check gives up after 10 s with "Couldn't check your plan" and Try Again (#1922) |

### K. Settings, onboarding, import, updates

| Row | Status | Note |
|---|---|---|
| K1–K3, K5 | COVERED | |
| K6 | FIXED (#62) | Menus with no window |
| K4 | BUILT (#67, folders by origin #82) | The owner decided to dedupe. Re-import reuses the folders that source made (tracked by id, never by title), skips links that were already in the same folder before the import, reuses Spaces it made (even renamed) and never doubles history. The summary says "Already here: …". (Beta 26 review) Fragments count, sibling same-named folders stay two, a person's own "From Chrome" or another file's folder is never merged into |
| Edge VoiceOver, ultrawide | NEEDS-REAL-INPUT | |

## NEEDS-REAL-INPUT (for a person or computer use)

- C1 swipe feel
- D2 real PiP
- D3 miniplayer smoothness
- D5 media keys
- I6 camera, mic and location prompts
- I7 Touch ID
- J2 open from Dock
- J4 default browser and links from Mail
- Edge drag to the Dock and desktop
- 200-tab smoothness
- Offline behaviour
- VoiceOver
- Live agents (H4)
- A real-click check, in the installed app, of every fix merged above
