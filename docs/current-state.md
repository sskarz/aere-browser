# Where things stand

New here? Read [`start-here.md`](start-here.md) first. This page keeps only what no feature page says as a whole: decisions already made, open items, and what was never tried for real. Checked against the code on 2026-12-24. Earlier rounds, test counts and reviews are in Git and in the feature pages.

## Now

| | |
|---|---|
| Released | Betas, signed with Developer ID and notarized; Aere updates itself. The list with what each one brought: [updates-and-releases.md](features/updates-and-releases.md), "Published" |
| Built, but hidden | The iPhone app, until it is on TestFlight ([iphone-app.md](features/iphone-app.md)). Sync between Macs is in every beta since 48, and stays hidden only in builds not signed for iCloud ([sync-design.md](features/sync-design.md)) |
| Database | Schema v34; the next migration is v35 (`migrations` in `AereStore.swift`) |
| Lessons | Up to #2400, with gaps. Take a number above the highest one in `bugs-and-lessons.md` and in the open branches |
| Speed | [speed-and-power-2026-12-23](features/speed-and-power-2026-12-23/README.md) (newest), [the December benchmark against other browsers](features/benchmark-2026-12-18-results/README.md) |

## Decisions the owner has made (don't ask again)

**On-device AI**
- Only Apple's model on this Mac, never Private Cloud Compute. Off by default. Automatic work runs only on power or with at least 50 % battery.
- The local model gives no general-knowledge answers. "Ask <provider>" sends only the typed question, and only when that row is picked.
- A local MLX model is deferred.
- Tidy Tabs (⌃⌘T) sorts right away, with Undo and no preview.

**Agents**
- Aere gives agents its UI, a skill and MCP tools. It never changes how an agent's own program behaves, with one approved exception ([project-spaces.md](features/project-spaces.md)). No model names in code.
- Agents work in a logged-out Agent profile unless the person allows their signed-in sessions.
- Agents and on-device AI are separate modules.

**Tabs, Spaces, windows**
- ⌘W closes what is selected (tab, Sketchbook, note). ⌘T only opens tabs. ⇧⌘T reopens the last closed item of any kind. ⌃Tab goes by most recent use. ⇧⌘C copies the address. Every shortcut can be changed.
- A profile owns its Spaces; profiles share nothing.
- Space swipe: Zen's rules, wraps around, pushes the full width. It starts on the sidebar, header or window edge. Over the page a swipe goes back or forward.
- No compact mode: a collapsed sidebar floats in from the 8 pt window edge. Sidebar width 196 to 500 pt.
- A tab dropped on the middle of a split pane replaces it. The 2 × 2 grid stays.
- New Sketchbooks go to Today; × there archives them. Archived items are kept for 30 days.
- Background tabs sleep by a budget (10 loaded) and after a glance (120 s); the person can change the pace in Settings.

**Privacy, blocking, extensions**
- Scripts in the page's own world: only the `Notification` shim, the vetted scriptlets (`ScriptletCatalog.vettedNames`), and console capture in agent tabs. Never code from a filter list.
- Generic hiding rules are off by default (they cost Speedometer about 15 %). The blocked count shows in the Content Blocking card only, not in the address pill.
- Autofill is for addresses, never cards.
- Search suggestions are on by default.
- Google's publisher signature is not required for extensions.

**Video**
- The miniplayer is Aere's own panel and never changes the page's DOM or styles. Apple's picture in picture opens only when the page itself asks for it (or with the hidden default `aere.media.useNativePiP`).

**Tests on real things**
- Real sites, filter lists, extension stores and Apple's model: only in opt-in tests. Real browser data: read-only copies, Dev build, counts only.

More decisions, row by row: [playtest/results.md](playtest/results.md) ("DECIDED", "BUILT").

## Open

**Waiting on someone else**
- Passkeys: Apple's approval, asked for on 2026-12-09 ([roadmap.md](roadmap.md), "Requesting the passkey entitlement"). Settings says they don't work yet.

**Engineering, checked in the code on 2026-12-24**
- `PasswordHealth.healthMark` keeps an unsalted hash of a login's id in the defaults. Make it an HMAC with a key in the Keychain.
- `WebAppCenter.iconImage(of:)` and `chooseIconFile()` read and decode pictures on the main thread.
- Listen to Page: no speaker mark on the tab's row, though `speakingTabID` is there for it, and it looks for a closed tab every 0.25 s.
- Text typed in a field inside a frame from another site can't be read, so it can be lost when the tab sleeps.
- Tidy Titles and Tidy Tabs were never checked with titles that aren't English.
- Noted on 2026-12-10, not looked at since: some agent tests keep a web view alive at teardown, so its data store stays "in use" until the test host exits; agents get only part of the text of YouTube, Amazon and Reddit pages ([m18-agent-monitor.md](features/m18-agent-monitor.md), "Real sites").

Each agent page lists its own gaps: [driver](features/m18-agent-driver.md) ("Known gaps"), [safety](features/m18-agent-safety.md) ("Gaps").

## Never tried for real

The suites run in a test host, so these need a person or a play-test ([what a play-test can't do](playtest/real-input.md#what-still-needs-a-person-queue-for-the-daily-hand-test-session)):

- **Input and screen:** a trackpad's swipe, pinch and momentum; drags to the Dock or Finder; VoiceOver; media keys; smoothness by eye.
- **Apple services:** Touch ID and "Always Allow" prompts, notifications arriving, language downloads for translation, print and save panels, Handoff to a phone, a Focus filter, Shortcuts, Spotlight results.
- **Network:** captive portals, proxies, cookie banners of the platforms that only have fixtures, rate limits of the password check.
- **Over time:** backups over days, a crash in the middle of a restore.
- **Sync and phone:** two real Macs, an alert on a real iPhone from a released Aere (from a Dev one it arrived, 2026-12-29).

The 2026-12-10 feature pages (shell, privacy, system, security, reading, apps) have the details under "Untested".

## Benchmarks

They open browsers on the owner's screen: agree on a time first, and build or test nothing meanwhile. For runs at 60 Hz see [`tools/bench/display`](../tools/bench/display/README.md), and always set the display back to 120 Hz. How and why: [m17-performance.md](features/m17-performance.md).
