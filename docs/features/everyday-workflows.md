# Everyday workflows, measured every night

The same small set of everyday browsing, on real websites, run on the Mac mini each night. It answers one question: did today's
changes make Aere slower, hungrier or heavier? `tools/bench/everyday.py`; the steps are `EVERYDAY` in `tools/bench/realworld.py`.

| Workflow | What it does |
|---|---|
| morning-news | The Verge, BBC News and Hacker News in three tabs, scrolling each, then back and forth between them |
| compare-shopping | A search from the address bar, two Amazon result pages in tabs, scrolling, switching (nothing goes in a cart) |
| looking-something-up | Wikipedia, find on page, Back and Forward, a GitHub project in a second tab |
| finding-a-place | Google Maps: zoom in, move around, zoom out |
| video-while-reading | A YouTube video, then an article in a new tab while the video floats, then back |
| many-tabs | Twelve busy sites, left alone, then through ten of them |
| aere-itself | The Command Bar opened and closed, the sidebar hidden and shown, quick tab switches |

Beside them: opening Aere from a link and with its last session, new tab, tab switch, new window, and how fast two sites appear.
Kept for each: delays as seen on the screen, CPU time, energy, the graphics chip's power, highest memory, bytes written, wakeups.

## Rules

- **Two builds, minutes apart.** Websites change daily, so a night isn't compared with last week's numbers but with last night's build
  (or the last beta) on the same evening. Both come from `tools/bench/build-bench-app.sh`, with storage of their own; never an installed
  Aere, an account or a real profile. Nothing is posted, bought or sent.
- **Only what is sure.** A difference above the usual spread is measured again with the builds in the other order, and counts only when
  it comes back. After five nights the usual spread comes from the history. What couldn't be measured twice is listed as not sure, and
  what only one build (or neither) has numbers for is named. With nothing to compare, the run ends with 1.
- **45 minutes at most.** No workflow starts that can't end in time, one that hangs is stopped, and only what fits both builds is
  measured again. For each build it waits 5 minutes at most for another benchmark, a build or mains power, then gives up.
- **Alone on the Mac.** It holds `/tmp/aere-bench/QUIET` while it measures. Stop it with Ctrl-C or SIGTERM: it cleans up first, a
  minute at most. Screen sharing and sound are not checked: disconnect the one and mute the other before it starts.
- Pictures of real sites can show where the Mac is: `frames/` and `videos/` never go into the repository.
- The set stays as it is. A changed step starts that workflow's history again (the history keeps a fingerprint of the steps).

## Running it

```
tools/bench/build-bench-app.sh /tmp/aere-bench-apps/$(git rev-parse --short HEAD)
tools/bench/everyday.py --new "<that folder>/Aere Browser Dev.app" --before "<last night's>/Aere Browser Dev.app" --out /tmp/aere-bench/everyday
```

Only that bench copy is accepted. Each run gets a dated folder inside `--out`, with its `report.md`; the numbers of all nights are in `~/aere-bench-stash/everyday/history.jsonl` on the Mini.

## The other apps

- **iPhone apps and the keyboard:** not measured yet. In the simulator only memory and "slower than yesterday" mean something. Battery,
  heat, real speed and smoothness need an iPhone with Developer Mode on, connected to the Mini.
