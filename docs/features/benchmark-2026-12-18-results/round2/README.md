# Round 2: Ardia-style speed rows, night of 18–19 Dec 2026 (Mac mini)

`summary.md` and `rows.json` hold the combined table (median, min–max, n); `all-runs.jsonl` holds every run. Each chunk
folder keeps its own summary and `session.json` (versions at start and end).

## What ran

| Chunk | Time (PT) | Browsers |
|---|---|---|
| preflight (launch ×1) | 02:02–02:16 | Zen, Helium, Aside: all passed (no system prompt, valid run) |
| launch-r1 | 02:19–02:28 | 6, but no Aere (see below) |
| tabops-r1 | 02:29–02:49 | 6 |
| memory-r1 | 02:50–03:14 | 6, all valid |
| launch-r2, launch-r3 | 03:15–03:41 | 6 |

Not run: tabops-r2/r3 and memory-r2/r3 (would have ended after the 03:40 stop), idle, power, the Dog-ear before/after
check, and the agent round (postponed until the Claude plan's weekly limit resets, 22 Dec).

## Versions

Aere beta 42, 1.0.0 (991), the published build run from an empty profile (`--aere-release`; the owner's data was
stashed and restored at 03:41) · Ardia 0.2.51 (155) · Chrome 159.0.8154.113 · Zen 1.26b (Firefox 162.0) · Helium
0.23.4.1 · Aside 2.0.2651.161 (it auto-updated from 2.0.2650.118 after install) · macOS 27.2.1 (26B131).

## Caveats

- **A system dialog was on screen for every run.** It said "Allow 'claude' to find devices on local networks?"
  (UserNotificationCenter, 410×416 at 659,145) and came from another session. It was not answered, so it stayed for the
  whole night, the same for all six browsers. A Chrome check run first was valid: the marker read 4257 ms and the
  page's own FCP 4241 ms. The gates ignored only that one window; any other dialog would have stopped the runs.
- **Aere has no launch row from launch-r1**, so its launch rows have n=2 where the others have n=3. The published Aere in
  /Applications (1.0.0 build 971) had been opened at 18:07 by something outside the benchmark, so the profile wipe
  refused to run. It was quit at 02:29. Every Aere measurement ran build 991 from the beta 42 disk image.
- **Tab switch (⌘1/⌘2) and new window (⌘N) are blank for Aere, Ardia and Zen.** The marker colours were never seen, or
  were already showing before the key. The page clock says the same thing: visibilitychange came after about 2.9 s
  against about 30 ms on the Chromium browsers. These three browsers most likely map those keys differently, so the
  rows are not comparable for them yet. The harness needs per-browser keys before the next round.
- **Zen**: every restore launch timed out (the restored tab did not paint within 20 s, and its window was not seen).
- One repeat for tabs and memory, so those rows have n=1.
