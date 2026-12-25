# Everyday workflows, measured every night

The same small set of everyday browsing, on real websites, run on the Mac mini each night. It answers one question: did today's
changes make Aere slower, hungrier or heavier? `tools/bench/everyday.py`; the steps are `EVERYDAY` and `PLAYBACK` in `tools/bench/realworld.py`.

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

## Videos

One launch, first left idle for 30 s, then each video for 45 s in each state, after 10 s to settle.

| Video | States | Why this one |
|---|---|---|
| Internet Archive, Big Buck Bunny (the site's own player page) | window, full screen | one fixed H.264 file for everyone, no sign-in, no ads |
| YouTube watch page, a 4K nature video | window, full screen, another tab in front | what people watch, at the highest quality it offers; mostly VP9 or AV1 |

The page is in dark mode, where YouTube lights the page around the video (its ambient mode) and that has to be drawn too. With another tab in front Aere floats a video that has sound in its miniplayer, as it does for a person.

- **Power and energy** are above the same launch's idle: the chip, its CPU and graphics parts, and what macOS counts for Aere's own
  processes (J per minute of video). `CPU, …` says which process did the work, in ms a second above idle. Those lines and the frame
  count explain a difference and are never called worse or better themselves. Memory and dropped frames (% of all) are as they are.
- **What played** is read by the bench copy itself every 5 s (`--bench-video-stats=<file>`, `DevTools/VideoStatsLog.swift`; every other
  copy ignores it): codec, served size, size on screen in pixels, dropped frames, the
  screen's refresh rate and how often the page may draw (counted once, before measuring). "In hardware" is what macOS says about that codec and
  size, not a look at the decoder; a lot of `CPU, sound and decoder` says otherwise.
- **Invalid:** paused, an ad, no video (consent page, error), less than 80 % played, not in the state it should be in.
- **Not comparable:** codec, served size, sound or the miniplayer differ between the builds, or changed while measuring. A build older than the switch can't
  say what it played: the report names it, compares its power anyway, and only checks that the picture moved (not in another tab).
- **Pinned:** the bench copy asks YouTube's player for its highest quality (`--bench-video-best`). An older build can't, so its YouTube
  part counts only with `--auto-quality`, where YouTube picks by the player's size and the network for both.
- **Not pinned:** YouTube's codec, ads (it waits up to a minute for one to end), whether YouTube starts muted, and the display's resolution and refresh rate: a 120 Hz screen costs more than a 60 Hz one.

Only the videos, about 14 minutes for two builds and up to 15 more to measure differences again: add `--only playback` to the command below.
Such a run is read against the history but not added to it, so trying out changes doesn't blur what is usual. `--light` runs it in light mode,
`--auto-quality` with the quality YouTube picks: beside a normal run it shows what the quality itself costs.
What one setting costs: give the same copy as `--new` and `--before`, and the setting to the first, for example
`--new-arg=-aere.rendering.matchDisplayRefreshRate --new-arg="<false/>"` (a value from the command line has to be a property list, lesson 270).

## Rules

- **Two builds, minutes apart.** Websites change daily, so a night isn't compared with last week's numbers but with last night's build
  (or the last beta) on the same evening. Both come from `tools/bench/build-bench-app.sh`, with storage of their own; never an installed
  Aere, an account or a real profile. Nothing is posted, bought or sent.
- **Only what is sure.** A difference above the usual spread is measured again with the builds in the other order, and counts only when
  it comes back. After five nights the usual spread comes from the history. What couldn't be measured twice is listed as not sure, and
  what only one build (or neither) has numbers for is named. With nothing to compare, the run ends with 1.
- **65 minutes at most** (50 for everything once, the rest to measure again). No workflow starts that can't end in time, one that hangs is stopped, and only what fits both builds is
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
