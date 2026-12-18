# Benchmark: Aere vs Ardia, Dia, Safari, Chrome, Zen (plan and runbook, 2026-12-18)

Owner's ask: a fair, verifiable benchmark of speed, power draw, CPU and memory, with Ardia and Dia added to the earlier
browsers, using published benchmarks or real websites (not local pages), on the Mac mini, then an agent that reads the
results and says where Aere should be optimized. Plan doc: https://claude.ai/artifact/RKQhgDdyBz59LBPWbj3s6c

Owner's picks: every browser **as shipped** (its own ad/tracker blocking on); **one lean night**; macOS stays on
**27.2.1** (Safari 27.2 is then not the newest; noted in the report). Aere is the **published** latest beta.

## Tools

| Tool | What it runs |
| --- | --- |
| `tools/bench/browserbench.py` | Speedometer 3.1, JetStream 3.0, MotionMark 1.3.2 from browserbench.org. Now also `ardia` and `dia` (Chromium: throwaway `--user-data-dir`, or a kept, signed-in profile with `--profile dia=DIR`), and `--aere-release` for the published app. |
| `tools/bench/realworld.py` | Real public sites: cold start, page loads scored by browsertime's `visualmetrics-portable.py` (pinned npm release, sha256 recorded) from 30 fps screen recordings, scripted workflows (reading, news, shopping, maps), muted YouTube playback, 30 real tabs idle. Power from `macmon` (no sudo), CPU / energy / wakeups / memory from `procstat`. |
| `tools/bench/aere-release-storage.sh` | Moves the owner's Aere data aside (`stash`), wipes it between runs (`wipe`, refuses without a stash), puts it back (`restore`). |
| `tools/bench/bbtool.swift` | New: `key`, `type`, `click`, `scroll` (HID events, like a person) and `colorbox` (finds the page area). |

## Runbook (Mac mini, through Remote Control, only after the coordinator says the Mac is free)

1. **Free and clean.** No `xcodebuild` / `swift-frontend`, no `/tmp/aere-e2e-slot-*.lock`. Save `ps` to the results.
   Quit apps with their own Quit (`bbtool quit <pid>`), never force; `xcrun simctl shutdown all`; stop only leftovers
   of finished threads. Unsaved-work apps stay, and are reported.
2. **Browsers.** Zen (`brew install --cask zen`), Ardia (arm64 dmg from github.com/ardia-browser/ardia releases), Dia
   (official dmg from diabrowser.com), each checked with `codesign --verify --deep --strict` and `spctl -a -vv`.
   Sparkle/brew updates to the newest; versions go in `session.json` at start and end.
3. **Owner at the Mac once:** sign in to Dia in a template profile used only for this
   (`open -na Dia --args --user-data-dir=$HOME/aere-bench-profiles/dia`, sign in, quit; first check in Activity Monitor
   or `ps` that Dia really runs with that folder, else the harness would need another route), and turn on Do Not
   Disturb. Each Dia launch then starts from a copy of that folder without its caches, history or sessions.
4. **Tools.** `brew install macmon`; `tools/bench/realworld.py --setup`; `realworld.py --check`;
   `browserbench.py --check`.
5. **Aere data aside.** Quit Aere, `tools/bench/aere-release-storage.sh stash`.
6. **Dry run** (one round, short): `realworld.py --plan loads:1 ...` on two sites per browser and look at every final
   frame and the `syncLagMs` values; fix before the night.
7. **The night**, from one terminal session with Screen Recording + Accessibility (Claude.app has both):

   ```
   B=aere,safari,chrome,zen,ardia,dia; A="/Applications/Aere Browser.app"; P=dia=$HOME/aere-bench-profiles/dia
   tools/bench/browserbench.py --aere-app "$A" --aere-release --profile $P --browsers $B --expect-fps 60 \
       --benchmarks speedometer,jetstream,motionmark --plan speedometer:3,jetstream:2,motionmark:2 \
       --out /tmp/aere-bench/2026-12-18/browserbench
   tools/bench/realworld.py --aere-app "$A" --aere-release --profile $P --browsers $B \
       --plan coldstart:3,loads:2,workflows:2,video:2,tabs:1 --budget-min 450 \
       --out /tmp/aere-bench/2026-12-18/realworld
   ```

8. **After.** `aere-release-storage.sh restore`; delete throwaway profiles; release QUIET (the tools do); reopen
   nothing for the owner unasked. Copy runs, summaries, frames and cut videos to the repo PR (videos may go to the
   project folder if large).
9. **Analysis agent** (independent of the runner): checks every score against its screenshot / final frame, applies the
   validity rules, separates engine cost (Aere vs Safari) from app cost, breaks gaps down by process
   (app / content / GPU / network), maps them to code, ranks optimizations.

## Fitting the night (owner wants results + analysis by about 9 AM PT)

Measured estimates (`--dry-run`, 6 browsers): browserbench `speedometer:3,jetstream:2,motionmark:2` 133 min,
`speedometer:3,jetstream:1,motionmark:1` 84 min, `speedometer:2,jetstream:1,motionmark:1` 72 min; realworld
`coldstart:3,loads:2,workflows:2,video:2,tabs:1` 416 min, `coldstart:3,loads:2,workflows:1,video:1,tabs:1` 308 min,
`coldstart:2,loads:1,workflows:1,video:1,tabs:1` 241 min. Allow ~60 min for cleanup, installs, setup and the dry run,
and ~60 min for analysis and the report. Pick the largest pair that fits between the go-ahead and 9 AM, run
browserbench first and analyze its results while realworld runs, and pass `--budget-min` so the last run never
overruns. Spotlight indexing (mds_stores) adds noise: wait until it is idle before starting (both tools also wait
for an idle CPU before each run).

## Known limits

- Real sites change between loads (ads, A/B tests). Browsers take turns every round; medians and ranges are reported.
- `visualmetrics` scores what is on screen in the page area only; address-bar animations are outside the crop.
- The recording clock is checked on every load (`syncLagMs`, the start page's black flash vs its reported paint time).
- Loads navigate from the start page itself (`location.assign`, like following a link), so no address-bar overlay is
  in the recording; workflows use the address bar like a person.
- CPU and energy are summed per process (first to last sample), so renderers that end on navigation count the same in
  every engine.
- Every browser idles 15 s on the start page after launch before anything is measured (first-run work).
- Safari's private window: memory-only caches and Advanced Fingerprinting Protection; Safari's cold start uses a normal
  window (its marker page lands in Safari's history).
- No battery on a Mac mini: power is whole-Mac watts from macmon (power-supply sensor) minus the idle baseline.

## Ardia-comparable rows (realworld.py `launch`, `tabops`, `memory`, `idle`, `power`)

The rows ardia.dev/benchmarks publishes, with Ardia's row ids. Ardia's harness (xbench) drives Chromium over CDP; ours
must also run Aere (WKWebView), Safari and Zen, so every row is measured from outside the browser: a 60 fps recording of
the whole main screen (ffmpeg avfoundation, wall-clock timestamps), local marker pages that paint one solid colour,
procstat (`proc_pid_rusage` over the browser's process tree and the XPC services it is responsible for), macmon and the
CG window list. All pages are local (127.0.0.1), so no row depends on the network.
`--plan launch:5,tabops:5,memory:5,idle:3,power:3,video:3` is Ardia's round (about 11 h for 6 browsers: `--dry-run`).

| Row (id) | How | End point |
| --- | --- | --- |
| Cold launch → page painted, link (`launch-link`) | browser not running; `open -a <app> <marker url>` (the URL through LaunchServices, as a link clicked in another app); fresh profile | first frame with ≥ half of the marker colour's eventual pixel count anywhere on screen; from the wall time just before `open` |
| Cold launch → window on screen (`launch-window`) | both launches of the run (link and restore) | first frame where the window's area (its frame once painted) has ≥ half of its eventual change from the frame before `open` |
| Cold launch → restored tab painted (`launch-restore`) | fresh launch through the bb-go page, its one tab sent to the marker page, 5 s, the app's own Quit menu item (profile kept), relaunch with no URL; Chrome gets `--restore-last-session` (Ardia gave it to Chrome and Helium), Zen `browser.startup.page=3`; Ardia, Dia and Aere as shipped | first frame with the marker colour; none within `--restore-wait` (20 s) is a null with a note |
| New tab → first paint (`newtab`) | ⌘T, the marker URL typed, Return; 5 per run, the run's median | first frame with the new page's colour over ≥ half of the page area, from the Return key |
| Tab switch → shown (`switch`) | tab 1 orange, tab 2 green; ⌘1 / ⌘2 (Safari ⌃⇧⇥ / ⌃⇥); 10 per run, the median | first frame with the target tab's colour, from the key |
| New window → first paint (`newwindow`) | ⌘N (Safari's private window ⌘⇧N), ⌘L, URL, Return; 5 per run, the median; the window closed by its close button | first frame with the colour over ≥ half of the new window, from the Return key |
| Memory, 1 / 10 / 20 tabs, back to 1 (`memory-*`) | local content pages (60 boxes, 120 paragraphs, a 1 s timer, one URL per tab; NOT the tabs suite's public sites); tabs by ⌘T, URL, Return; back to 1 by ⌘W ×19 | phys_footprint summed over the process tree at +30 s, +10 s, +15 s and +30 s (Ardia's timings) |
| Idle CPU / wakeups, 1 and 20 tabs (`idle-cpu-*`, `idle-wakeups-*`, `*-steady`) | the same pages, the window in front, pointer parked | rusage deltas over `--idle-window` (60 s) right after the load, and again `--idle-settled-after` (120 s) after the last load; wakeups = idle + interrupt wakeups /s |
| Power (`power-idle-visible`, `-idle-hidden`, `-scroll`, `-switch`) | a long local page (800 paragraphs); 60 s each after 10 s rest: idle in view; scrolling 20 px every 20 ms (1000 px/s, direction flipped every 10 s); ⌘1/⌘2 twice a second between two tabs; idle with the window **minimized** (⌘M, else Window > Minimize, checked off screen before and after) | macmon's whole-Mac power minus the session's idle baseline (mW); `energy-*` is the browser's own `ri_energy` over the same span (Ardia's power measure) |
| Power, video (`power-video`, `energy-video`) | the existing `video` suite (YouTube embed in a local page; network) | as above |

Cross-check rows (marked `x:` in the summary): the marker page's own FCP for the launches and new tab (Ardia's exact
end point), the page's visibilitychange + 2 rAF for a switch, ⌘T → the start colour gone (`newtab-ui`), ⌘N → the new
window on screen (`newwindow-ui`).

Validity, as for loads: the bb-go page's viewport assert (a link launch has no page before it paints: its page size is
recorded, not equalised), a black flash of a visible marker page in every recording, read in the recording and against
the page's reported rAF time (`syncLagMs`; a sample over 100 ms or without the flash does not count), the QUIET lock
held (`quietHeld`), the window in front (memory, idle, power), a cold launch only when no instance of that browser was
already running. Results: `rows.json` (bench.json's row shape: median, min, max, n, or a note) and the summary table.

Limits:
- Times are frame times: they include the capture pipeline's latency (about one frame, the same for every browser)
  and have a 16.7 ms resolution at 60 fps. Compare browsers with each other, not with Ardia's CDP figures in absolute
  terms (their switch and new-tab rows are 8–90 ms).
- Window on screen is a pixel change in the window's final frame; a window that opens somewhere else first, or looks
  like what was behind it, reads late or null. Use a plain dark desktop with nothing in the window's frame.
- Safari runs on the owner's own profile: no restore row (it needs a setting change); its memory counts the whole
  Safari (any pinned tabs of its normal windows too), as in the tabs suite.
- Dia leaves restored tabs hidden at launch (Ardia's note): expect a null with a note.
- Ardia's own new-window path (CDP) opened no window; here ⌘N is used, and a ⌘N that opens no window is a null with
  a note.
- Helium and Aside are not in browserbench's `APPS` table yet: add them there (Helium is Chromium: `CHROMIUM`, and
  `RESTORE_ARGS["helium"] = ["--restore-last-session"]` in realworld.py).
