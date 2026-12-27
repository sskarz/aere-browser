#!/usr/bin/env python3 -I
"""Real-world benchmark on PUBLIC websites: Aere vs Safari, Chrome, Zen, Ardia and Dia (2026-12-18); Firefox is
available too (--browsers ...,firefox; launched like Zen: throwaway -profile, browserbench.FIREFOX_PREFS).

Companion to browserbench.py (Speedometer / JetStream / MotionMark). The original suites measure only real public
sites; their only local pages are a blank start page (white, with a one-off colour used to find the page area) and, for
cold start, a tiny marker page that reports the browser's first paint. The Ardia-comparable suites (launch, tabops,
memory, idle, power; below) use LOCAL pages only, as Ardia does, so no row there depends on the network.

  tools/bench/realworld.py --setup                       # venv with numpy + Pillow, visualmetrics from a pinned
                                                         # browsertime release (npm), macmon check; launches nothing
  tools/bench/realworld.py --check [--aere-app ...]      # preflight: permissions, tools, screen index, sites reachable
  tools/bench/realworld.py --dry-run [--plan ...]        # the plan and its time estimate
  tools/bench/realworld.py --self-test                   # parsers and plan, offline
  tools/bench/realworld.py --aere-app "/Applications/Aere Browser.app" --aere-release \
        --browsers aere,safari,chrome,zen,ardia,dia[,firefox] [--profile dia=~/aere-bench-profiles/dia] \
        [--plan coldstart:3,loads:2,workflows:2,video:2,tabs:1] --out DIR
  tools/bench/realworld.py ... --plan launch:5,tabops:5,memory:5,idle:3,power:3,video:3 --out DIR   # Ardia's rows
  tools/bench/realworld.py --summarize DIR/runs.jsonl

Suites (each run starts its browser fresh through browserbench.Session: throwaway profile, Safari private window, the
Aere under test wiped; the page area is brought to --viewport, 1160x850, the same for every browser):

  coldstart  `open` -> first contentful paint of the marker page (performance.timeOrigin + FCP, wall clock).
  loads      SITES, each loaded twice in a row (first visit: nothing cached for that site; repeat visit: warm) from the
             white start page by typing the URL in the address bar (⌘L, the URL, Return; real key events). The page area
             is screen-recorded at 30 fps (ffmpeg avfoundation, wall-clock timestamps); the recording is cut at the
             Return key and scored by visualmetrics-portable.py from sitespeed.io's browsertime (WebPageTest's
             visual metrics: First Visual Change, Speed Index, Visually Complete 85/95/99, Last Visual Change). CPU time
             and energy of the browser's processes (procstat) and the Mac's power (macmon) are kept for each load.
             A black flash of the start page just before each load (its paint time reported by the page) checks the
             recording's clock: `syncLagMs` (should be one or two frames, alike for every browser).
  workflows  WORKFLOWS: scripted like a person (address bar, scrolling, keys), each from a fresh launch. Measured over
             the whole workflow: CPU time, energy, wakeups (procstat), peak and end memory (footprint), the Mac's average
             power above the idle baseline (macmon).
  video      VIDEO: one YouTube video, muted autoplay (allowed in every browser), for --video-seconds; same measures.
  tabs       TABS: the sites opened one per tab (⌘T, URL, Return), 60 s settle, then --tabs-idle seconds untouched:
             memory, idle CPU, wakeups, energy, power.

Ardia-comparable rows (the rows ardia.dev/benchmarks publishes; Ardia drives Chromium over CDP, this measures every
browser from outside: the screen, local marker pages that paint one solid colour, procstat, macmon, the window list).
All pages here are LOCAL (127.0.0.1); `--plan launch:5,tabops:5,memory:5,idle:3,power:3,video:3` is Ardia's round.

  launch     two cold launches per run, the screen recorded at --timing-fps (60) from just before `open`:
             link: `open -a <app> <marker url>` with the browser not running -> the first frame with the marker colour
               on screen (launch-link); the page's own FCP is kept as a cross-check (launch-link-fcp).
             restore: a fresh launch whose one tab is left on the marker page, quit through the app's own Quit menu item
               (profile kept), relaunched with no URL (Chrome: --restore-last-session; Zen / Firefox:
               browser.startup.page=3) -> the first frame with the marker colour (launch-restore). Safari is the owner's own profile and restores
               only with a setting the harness never changes: null with a note. A browser that never paints the restored
               tab gets a null with a note (as Ardia had for Dia).
             Both: -> the first frame where the browser window's area (its frame once painted) has at least half of
               its eventual change from the frame before `open` (launch-window).
  tabops     one launch; each sample its own recording with its own clock check:
             newtab: ⌘T, the marker URL typed, Return -> the first frame with its colour in the page area (newtab);
               ⌘T -> the start page's colour gone (newtab-ui). 5 per run, the run's median counts.
             switch: tab 1 orange, tab 2 green, ⌘1 / ⌘2 (Safari ⌃⇧⇥ / ⌃⇥) -> the first frame with the other colour
               (switch); the page's visibilitychange + 2 rAF as a cross-check. 10 per run, the median counts.
             newwindow: ⌘N (Safari private ⌘⇧N), ⌘L, the URL, Return -> the first frame with its colour in the new
               window (newwindow); ⌘N -> the new window on screen (newwindow-ui). 5 per run, the median counts.
  memory     local pages (60 boxes, 120 paragraphs, a 1 s timer; the tabs suite's public sites are NOT used): the
             process tree's footprint (procstat) at 1 tab (+30 s), 10 tabs (+10 s), 20 tabs (+15 s), back to 1 tab
             after closing 19 with ⌘W (+30 s).
  idle       the same local pages; CPU % and wakeups/s (idle + interrupt) over --idle-window (60) s right after the
             load and again --idle-settled-after (120) s after the last load, at 1 tab and at 20 tabs.
  power      a long local page; macmon's whole-Mac power minus the session's idle baseline (mW), and the browser's
             own energy (procstat ri_energy, Ardia's measure) over --power-seconds (60) each: idle with the window in
             view; scrolling at 1000 px/s (pixel wheel events, 20 px every 20 ms, direction flipped every 10 s);
             switching between two tabs twice a second, with a Shift press at the same pace before and after
             (switch-none: what the keys cost); idle in view again; idle with the window MINIMIZED (⌘M, checked off
             screen). chip_power.py compares browsers against their own idle.
             The video row is the video suite's (power-video).
             Each switch phase also counts the pages that reported themselves shown (switchesSeen), and the long page
             reports how far it was scrolled (scrolledPx): a browser that did less work must not look thriftier.
  everyday   what people use a browser for, one launch, every phase against that launch's own idle: idle; a local
             1080p30 H.264 clip (video-clip: the same bytes for everyone); the VIDEO embed (video-youtube: YouTube picks
             the codec); MIX, --mix-seconds of reading three public sites in two tabs at a fixed pace; idle again. The
             pages report what the players did (`playback`), and every MIX part keeps a last frame to look at.
  playback   PLAYBACK: videos on their own sites in a window, in full screen and with another tab in front, above the same
             launch's idle. Aere's bench copy also says what played (--bench-video-stats, DevTools/VideoStatsLog.swift);
             for anything else only the picture is checked. everyday.py reads it.
  Validity of the timings: the viewport assert of the launch through the bb-go page (a link launch has no page before
  it paints: its page size is recorded, not equalised), a black-flash clock check in EVERY recording (|syncLagMs| <=
  100, else that sample is dropped), the QUIET lock held, the window in front. Times are frame times: they include the
  capture pipeline's latency (about one frame, the same for every browser) and have the frame period's resolution.

Fairness: browser order rotates every round; every browser runs as shipped (its own blocking on); versions are
recorded at the start and the end; a run is INVALID only by these rules: the browser errored, the page area is not the
common viewport, the window was not in front, the Mac was on battery, a page refused us (the final frame is kept, so a
captcha or "access denied" page is visible to the reviewer), or the clock check is off by more than 100 ms.

Session rules (as browserbench.py): mains power; /tmp/aere-bench/QUIET for the whole session (one left by a benchmark that
was killed is removed); starts only when no build or E2E run is going; only pids it started are ever signalled. Results: <out>/runs.jsonl, <out>/summary.md,
<out>/rows.json (the Ardia-comparable rows: id, label, unit, per browser median / min / max / n or a note),
<out>/videos/ (the cut recordings) and <out>/frames/ (last frame of every load).
"""
import argparse
import html
import json
import math
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import tarfile
import threading
import time
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import browserbench as bb  # noqa: E402  (the shared launch / window / validity code)
import system_cpu  # noqa: E402

VENV = "/tmp/aere-bench/venv"
VM_DIR = "/tmp/aere-bench/visualmetrics"
BROWSERTIME_VERSION = "29.9.0"   # pinned; --setup records the tarball's sha256 and the script's in setup.json

# ---- what is measured ----------------------------------------------------------------------------------------

SITES = [  # (key, url, what kind of page)
    ("wikipedia", "https://en.wikipedia.org/wiki/Web_browser", "long article"),
    ("cnn", "https://www.cnn.com/", "news with ads"),
    ("theverge", "https://www.theverge.com/", "news with ads"),
    ("google", "https://www.google.com/search?q=weather+new+york", "search results"),
    ("amazon", "https://www.amazon.com/s?k=wireless+headphones", "shopping"),
    ("reddit", "https://www.reddit.com/r/popular/", "social feed"),
    ("youtube", "https://www.youtube.com/", "video home"),
    ("maps", "https://www.google.com/maps/@40.7580,-73.9855,15z", "web app (maps)"),
    ("github", "https://github.com/microsoft/vscode", "developer site"),
    ("airbnb", "https://www.airbnb.com/s/San-Francisco--CA/homes", "heavy script"),
]

# Steps: ("nav", url) | ("wait", s) | ("scroll", px_per_step, steps, ms_between) | ("keys", combo, ...) |
#        ("click", "center") | ("repeat", n, [steps])
WORKFLOWS = {
    "reading": [("nav", "https://en.wikipedia.org/wiki/Internet"), ("wait", 6),
                ("repeat", 20, [("scroll", 60, 5, 40), ("wait", 2)]),
                ("nav", "https://en.wikipedia.org/wiki/World_Wide_Web"), ("wait", 5),
                ("repeat", 12, [("scroll", 60, 5, 40), ("wait", 2)]),
                ("nav", "https://en.wikipedia.org/wiki/Hypertext"), ("wait", 5),
                ("repeat", 12, [("scroll", 60, 5, 40), ("wait", 2)])],
    "news": [("nav", "https://www.theverge.com/"), ("wait", 8),
             ("repeat", 15, [("scroll", 80, 5, 40), ("wait", 2)]),
             ("nav", "https://www.theverge.com/tech"), ("wait", 8),
             ("repeat", 10, [("scroll", 80, 5, 40), ("wait", 2)]),
             ("nav", "https://www.theverge.com/reviews"), ("wait", 8),
             ("repeat", 10, [("scroll", 80, 5, 40), ("wait", 2)])],
    "shopping": [("nav", "https://www.amazon.com/s?k=wireless+headphones"), ("wait", 8),
                 ("repeat", 10, [("scroll", 80, 5, 40), ("wait", 2)]),
                 ("nav", "https://www.amazon.com/s?k=running+shoes"), ("wait", 8),
                 ("repeat", 10, [("scroll", 80, 5, 40), ("wait", 2)]),
                 ("nav", "https://www.amazon.com/s?k=coffee+maker"), ("wait", 8),
                 ("repeat", 10, [("scroll", 80, 5, 40), ("wait", 2)])],
    "maps": [("nav", "https://www.google.com/maps/@40.7580,-73.9855,14z"), ("wait", 12), ("click", "center"),
             ("wait", 2), ("repeat", 4, [("keys", "equal"), ("wait", 3)]),
             ("repeat", 8, [("keys", "right"), ("wait", 1.5), ("keys", "down"), ("wait", 1.5)]),
             ("repeat", 4, [("keys", "minus"), ("wait", 3)]),
             ("repeat", 8, [("keys", "left"), ("wait", 1.5), ("keys", "up"), ("wait", 1.5)])],
}
# `--workflows everyday`: the nightly's fixed set (everyday.py), the same steps every night. Real public sites, nobody signed in;
# nothing is posted, bought or sent. More steps: ("tab", url) a new tab | ("text", words) typed into whatever has the keys |
# ("video",) the video below, in its own tab.
DOWN, UP = "opt+cmd+down", "opt+cmd+up"      # next and previous tab
EVERYDAY = {
    "morning-news": [("nav", "https://www.theverge.com/"), ("wait", 6), ("repeat", 6, [("scroll", 80, 5, 40), ("wait", 1)]),
                     ("tab", "https://www.bbc.com/news"), ("wait", 6), ("repeat", 6, [("scroll", 80, 5, 40), ("wait", 1)]),
                     ("tab", "https://news.ycombinator.com/"), ("wait", 4), ("repeat", 3, [("scroll", 60, 5, 40), ("wait", 1)]),
                     ("repeat", 4, [("keys", UP), ("wait", 1.5), ("keys", DOWN), ("wait", 1.5)])],
    "compare-shopping": [("nav", "best wireless headphones"), ("wait", 5), ("repeat", 4, [("scroll", 80, 5, 40), ("wait", 1)]),
                         ("tab", "https://www.amazon.com/s?k=wireless+headphones"), ("wait", 7),
                         ("repeat", 6, [("scroll", 80, 5, 40), ("wait", 1)]),
                         ("tab", "https://www.amazon.com/s?k=noise+cancelling+headphones"), ("wait", 7),
                         ("repeat", 6, [("scroll", 80, 5, 40), ("wait", 1)]),
                         ("repeat", 4, [("keys", UP), ("wait", 1.5), ("keys", DOWN), ("wait", 1.5)])],
    "looking-something-up": [("nav", "https://en.wikipedia.org/wiki/Internet"), ("wait", 5),
                             ("repeat", 5, [("scroll", 60, 5, 40), ("wait", 1)]),
                             ("keys", "cmd+f"), ("wait", 1), ("text", "protocol"), ("wait", 1),
                             ("repeat", 5, [("keys", "return"), ("wait", 1)]), ("keys", "escape"),
                             ("nav", "https://en.wikipedia.org/wiki/World_Wide_Web"), ("wait", 4),
                             ("repeat", 3, [("keys", "cmd+["), ("wait", 2.5), ("keys", "cmd+]"), ("wait", 2.5)]),
                             ("tab", "https://github.com/microsoft/vscode"), ("wait", 5),
                             ("repeat", 5, [("scroll", 80, 5, 40), ("wait", 1)])],
    "finding-a-place": [("nav", "https://www.google.com/maps/@40.7580,-73.9855,14z"), ("wait", 10), ("click", "center"), ("wait", 2),
                        ("repeat", 3, [("keys", "equal"), ("wait", 2)]),
                        ("repeat", 8, [("keys", "right"), ("wait", 1), ("keys", "down"), ("wait", 1)]),
                        ("repeat", 3, [("keys", "minus"), ("wait", 2)])],
    "video-while-reading": [("video",), ("wait", 30), ("tab", "https://en.wikipedia.org/wiki/Web_browser"), ("wait", 4),
                            ("repeat", 12, [("scroll", 60, 5, 40), ("wait", 1.5)]), ("keys", UP), ("wait", 10)],
    "many-tabs": [("nav", "https://en.wikipedia.org/wiki/Web_browser"), ("wait", 3)]
                 + [step for url in ("https://www.theverge.com/", "https://www.bbc.com/news", "https://github.com/microsoft/vscode",
                                     "https://www.reddit.com/r/popular/", "https://www.youtube.com/", "https://www.apple.com/",
                                     "https://www.amazon.com/", "https://stackoverflow.com/questions", "https://www.imdb.com/",
                                     "https://developer.mozilla.org/en-US/", "https://www.nasa.gov/")
                    for step in (("tab", url), ("wait", 3))]
                 + [("wait", 15), ("repeat", 10, [("keys", UP), ("wait", 1)]), ("wait", 15)],
    "aere-itself": [("nav", "https://en.wikipedia.org/wiki/Web_browser"), ("wait", 5),
                    ("repeat", 5, [("keys", "cmd+t"), ("wait", 0.7), ("text", "wiki"), ("wait", 0.8), ("keys", "escape"), ("wait", 0.7),
                                   ("keys", "escape"), ("wait", 0.5)]),
                    ("repeat", 6, [("keys", "cmd+s"), ("wait", 1.2)]),
                    ("tab", "https://en.wikipedia.org/wiki/Internet"), ("wait", 4),
                    ("repeat", 12, [("keys", UP), ("wait", 0.8), ("keys", DOWN), ("wait", 0.8)])],
}
# `playback`: videos on their own sites, in one launch, measured in every state a person watches them in (everyday.py). Two more steps:
# ("start", step) that step if the picture stands still | ("measure", state) PLAYBACK_S of it.
# The Internet Archive serves everyone the same H.264 file; YouTube picks codec and size itself, mostly VP9 or AV1. Its embed page is
# the player alone, so the middle of the page is always the video, and the click that starts it also gives it the keys. YouTube
# comes last: its video goes on in the other tab.
PLAYBACK_S, PLAYBACK_IDLE_S = 45, 30
PLAYBACK = {
    "archive": [("nav", "https://archive.org/embed/BigBuckBunny_124"), ("wait", 8), ("start", ("click", "center")), ("wait", 3),
                ("measure", "window"), ("keys", "f"), ("wait", 3), ("measure", "full screen"), ("keys", "f"), ("wait", 3)],
    "youtube": [("nav", "https://www.youtube.com/watch?v=LXb3EKWsInQ"), ("wait", 12), ("start", ("keys", "k")), ("wait", 3),
                ("measure", "window"), ("keys", "f"), ("wait", 3), ("measure", "full screen"), ("keys", "f"), ("wait", 3),
                ("tab", "https://en.wikipedia.org/wiki/Web_browser"), ("wait", 4), ("measure", "other tab")],
}
# One long-lived 4K nature video, through YouTube's embed player: muted autoplay starts in every browser without a
# click (an unmuted watch page is blocked from autoplay in Safari, which would be unfair).
VIDEO = "https://www.youtube.com/embed/LXb3EKWsInQ?autoplay=1&mute=1&loop=1&playlist=LXb3EKWsInQ&controls=1"
TABS = ["https://en.wikipedia.org/wiki/Web_browser", "https://www.youtube.com/", "https://www.reddit.com/r/popular/",
        "https://www.amazon.com/", "https://github.com/microsoft/vscode", "https://stackoverflow.com/questions",
        "https://www.nytimes.com/", "https://www.cnn.com/", "https://www.bbc.com/news", "https://www.theverge.com/",
        "https://www.espn.com/", "https://weather.com/", "https://www.imdb.com/", "https://www.apple.com/",
        "https://www.microsoft.com/", "https://www.twitch.tv/", "https://www.pinterest.com/", "https://www.ebay.com/",
        "https://www.walmart.com/", "https://www.target.com/", "https://medium.com/", "https://www.booking.com/",
        "https://www.airbnb.com/", "https://www.yelp.com/", "https://www.nasa.gov/", "https://www.wikipedia.org/",
        "https://developer.mozilla.org/en-US/", "https://news.ycombinator.com/", "https://www.washingtonpost.com/",
        "https://www.google.com/maps"]

# everyday's reading part: (tab, address or None = as it was left). The parts share --mix-seconds equally, and the clock,
# not the browser, decides when the next one starts, so watts compare. Reading is 300 px every 3 s.
MIX = [(0, "https://en.wikipedia.org/wiki/Internet"), (1, "https://www.theverge.com/"),
       (0, "https://github.com/microsoft/vscode"), (1, None), (0, None),
       (1, "https://en.wikipedia.org/wiki/World_Wide_Web")]
CLIP = "/tmp/aere-bench/clip-1080p30.mp4"       # made once by make_clip()
# Bytes a second, a 20 Mbit/s connection. Without a limit WebKit got the rest of the file each time it asked for a little
# more (2.9 GB a minute, Chrome 66 MB) and the test measured that (docs/features/video-power.md).
CLIP_SPEED = 2_500_000

SUITES = ["coldstart", "loads", "workflows", "video", "tabs", "launch", "tabops", "memory", "idle", "power",
          "linktabs", "everyday", "playback"]
DEFAULT_PLAN = "coldstart:3,loads:2,workflows:2,video:2,tabs:1"
ARDIA_PLAN = "launch:5,tabops:5,memory:5,idle:3,power:3,video:3"   # the rows ardia.dev/benchmarks publishes
EST_MIN = {"coldstart": 0.8, "loads": 10.5, "workflows": 11.0, "video": 7.0, "tabs": 9.0,   # one browser, one round
           "launch": 1.8, "tabops": 3.5, "memory": 3.5, "linktabs": 5.5, "playback": 7.0}
CALIB = "ff00ff"          # the start page's colour while the page area is found
LOAD_SECONDS = 20         # recording after the Return key of each load
SYNC_MAX_MS = 100         # recording clock check: more than this off is INVALID

# Ardia-comparable rows: marker colours (sRGB) and the palette a recorded pixel is matched against. A pixel counts as
# a marker colour when that colour is its nearest palette entry and it is within MATCH_DIST: a display profile or P3
# capture shifts colours by tens of units, never across this palette.
MARKS = {"green": (0, 200, 0), "blue": (0, 64, 255), "orange": (255, 128, 0), "violet": (140, 0, 255)}
PALETTE = dict(MARKS, white=(255, 255, 255), light=(225, 225, 225), grey=(128, 128, 128), dark=(40, 40, 40),
               black=(0, 0, 0), magenta=(255, 0, 255), red=(220, 0, 0), cyan=(0, 200, 220))
MATCH_DIST = 110
TIMING_REC_W = 640        # timing recordings: the whole screen, scaled to this width (cheap to encode)
DECODE_W = 160            # ... and analysed at this width
CHANGE_THRESHOLD = 40     # a pixel has "changed" when a channel moved by more than this
MIN_WINDOW_PT = 300       # the smallest window / page (pt per side) a full-screen detection accepts
RESTORE_ARGS = {"chrome": ["--restore-last-session"], "helium": ["--restore-last-session"],
                "aside": ["--restore-last-session"]}   # Ardia gave Chrome and Helium this; Ardia / Dia restore anyway
RESTORE_UNSUPPORTED = {"safari": "Safari runs on the owner's own profile and restores its last session only with "
                                 "Settings > General > Safari opens with: All windows from last session; the harness "
                                 "never changes a setting, so this row is not measured"}
SWITCH_KEYS = {"safari": ("ctrl+shift+tab", "ctrl+tab")}   # default ⌘1 / ⌘2; with two tabs ⌃⇥ / ⌃⇧⇥ toggle too
# Where a new tab lands differs (Aere and Zen put it on top, Ardia keeps a start tab first), so "tab 1" is not the same
# tab in every browser. The keys are therefore probed before any timing (probe_switch_keys): each of PROBE_KEYS is
# pressed and the page that reports itself shown tells which tab it opened. SWITCH_KEYS is only for browsers whose
# digit keys are not tried (Safari: they can open favourites instead).
PROBE_KEYS = ("cmd+1", "cmd+2", "cmd+3", "cmd+4")
# Dia's digit keys count its four built-in favourites first (Calendar, Gmail, Slack ...): never pressed, they would load.
PROBE_KEYS_FOR = {"dia": ("cmd+5", "cmd+6", "cmd+7", "cmd+8")}
# A new window of these shows the tabs of the first one, so a URL typed over the shown page would replace the marker
# page: the new window's page gets its own tab (cmd+T), which is closed again before the window.
SHARED_TABS = ("aere", "zen")
NEW_WINDOW_KEYS = {"safari-private": "cmd+shift+n"}          # default ⌘N
CONTENT_PARAS, LONG_PARAS = 120, 800
# summary rows, Ardia's ids: (id, label, unit, per-run median first). Rows marked "x" are cross-checks.
ARDIA_ROWS = [
    ("launch-link", "Cold launch → page painted (link opened from another app)", "ms", False),
    ("launch-window", "Cold launch → window on screen", "ms", False),
    ("launch-restore", "Cold launch → restored tab painted", "ms", False),
    ("newtab", "New tab → first paint", "ms", True),
    ("switch", "Tab switch → shown", "ms", True),
    ("newwindow", "New window → first paint", "ms", True),
    ("memory-1", "Memory, 1 tab", "MB", False),
    ("memory-10", "Memory, 10 tabs", "MB", False),
    ("memory-20", "Memory, 20 tabs", "MB", False),
    ("memory-closed", "Memory, back to 1 tab after 20", "MB", False),
    ("idle-cpu-1", "Idle CPU, 1 tab", "%", False),
    ("idle-cpu-20", "Idle CPU, 20 tabs", "%", False),
    ("idle-wakeups-1", "Idle wakeups, 1 tab", "/s", False),
    ("idle-wakeups-20", "Idle wakeups, 20 tabs", "/s", False),
    ("idle-cpu-1-steady", "Idle CPU, 1 tab, settled (2 min after load)", "%", False),
    ("idle-cpu-20-steady", "Idle CPU, 20 tabs, settled (2 min after the last load)", "%", False),
    ("idle-wakeups-1-steady", "Idle wakeups, 1 tab, settled", "/s", False),
    ("idle-wakeups-20-steady", "Idle wakeups, 20 tabs, settled", "/s", False),
    ("power-idle-visible", "Power, idle, window in view (Mac above idle)", "mW", False),
    ("power-idle-hidden", "Power, idle, window minimized (Mac above idle)", "mW", False),
    ("power-scroll", "Power, scrolling (Mac above idle)", "mW", False),
    ("power-switch", "Power, switching tabs (Mac above idle)", "mW", False),
    ("power-video", "Power, playing a video (Mac above idle)", "mW", False),
    ("energy-idle-visible", "Browser energy, idle, window in view (ri_energy)", "mW", False),
    ("energy-idle-hidden", "Browser energy, idle, window minimized (ri_energy)", "mW", False),
    ("energy-scroll", "Browser energy, scrolling (ri_energy)", "mW", False),
    ("energy-switch", "Browser energy, switching tabs (ri_energy)", "mW", False),
    ("energy-video", "Browser energy, playing a video (ri_energy)", "mW", False),
    ("launch-link-fcp", "x: cold launch (link) → page's own FCP", "ms", False),
    ("launch-restore-fcp", "x: cold launch (restore) → page's own FCP", "ms", False),
    ("newtab-fcp", "x: new tab, Return → page's own FCP", "ms", True),
    ("newtab-ui", "x: ⌘T → new tab shown", "ms", True),
    ("switch-page", "x: tab switch → visibilitychange + 2 rAF (page clock)", "ms", True),
    ("newwindow-ui", "x: ⌘N → new window on screen", "ms", True),
]
PAGE_REPORTED = {"launch-link-fcp", "launch-restore-fcp", "newtab-fcp", "switch-page"}   # no recording: no clock check


def log(msg):
    bb.log(msg)


class NotMeasurable(Exception):
    """A row this browser cannot give (e.g. ⌘N opens no window): recorded as a null with a note, not an error."""


def quiet_is_stale(path):
    """True when the benchmark that wrote this QUIET file ("<pid> <tool>") no longer runs. A file made by hand, or a process of
    another account, counts as in use."""
    try:
        with open(path) as f:
            words = f.read().split()
        if len(words) != 2 or not words[0].isdigit() or words[1] not in ("browserbench", "realworld", "agent-bench"):
            return False
        os.kill(int(words[0]), 0)
    except ProcessLookupError:
        return True
    except (OSError, OverflowError):
        pass
    return False


# ---- parsers (offline-testable) -------------------------------------------------------------------------------

def parse_plan(text):
    plan = {}
    for part in (text or "").split(","):
        if not part:
            continue
        k, _, n = part.partition(":")
        if k not in SUITES or not n.isdigit() or int(n) < 1:
            raise ValueError(f"--plan: {part!r} (suites: {', '.join(SUITES)}; e.g. loads:2)")
        plan[k] = int(n)
    return plan


def schedule(plan, browsers):
    """[(suite, round, order, browser)] with the browser order rotated every round (as browserbench)."""
    out = []
    for suite in SUITES:
        for rnd in range(1, plan.get(suite, 0) + 1):
            k = (rnd - 1) % len(browsers)
            order = browsers[k:] + browsers[:k]
            for name in order:
                out.append((suite, rnd, order, name))
    return out


def suite_minutes(video_s, tabs_idle, idle_window=60, idle_after=120, power_s=60, power_settle=10, settle=15, mix_s=180,
                  hidden=True):
    """Minutes of one run of each suite for one browser (launch, settle, quit and the cooldown included)."""
    est = dict(EST_MIN)
    est["video"] = video_s / 60 + 1.0
    est["tabs"] = len(TABS) * 6 / 60 + 1 + tabs_idle / 60 + 1
    # 2 x (fresh window, then a wait until `idle_after` s after the load, then the settled window), 19 tabs, launch
    est["idle"] = 2 * (max(idle_after, idle_window) + idle_window) / 60 + 19 * 2.5 / 60 + 1.5
    # 20 s first settle, 7 phases of (settle + span), tab 2 and the minimize, launch and quit
    phases = 7 if hidden else 6
    est["power"] = (20 + phases * (power_settle + power_s) + 15 + settle - 15) / 60 + 1.5
    # two idles, two videos (10 s to start playing), the mix; launch and quit, the second tab and its keys
    est["everyday"] = (20 + 5 * power_settle + 4 * power_s + 2 * 10 + mix_s + 30 + settle - 15) / 60 + 1.5
    return est


def estimate(plan, browsers, video_s, tabs_idle, **kw):
    est = suite_minutes(video_s, tabs_idle, **kw)
    return sum(est[s] * n * len(browsers) for s, n in plan.items())


def parse_ffmpeg_start(stderr_text):
    """The input's start time (wall-clock seconds with -use_wallclock_as_timestamps) from ffmpeg's banner."""
    m = re.search(r"Input #0, avfoundation.*?start:\s*([0-9.]+)", stderr_text, re.S)
    return float(m.group(1)) if m else None


def parse_screen_index(list_devices_text):
    """`ffmpeg -f avfoundation -list_devices true -i ""` -> the index of "Capture screen 0"."""
    m = re.search(r"\[(\d+)\]\s+Capture screen 0", list_devices_text)
    return int(m.group(1)) if m else None


def parse_stream_size(text):
    """The first video stream's size in an ffmpeg banner ("Video: rawvideo (UYVY ...), uyvy422, 3456x2234, ...")."""
    m = re.search(r"Stream #0:0.*?Video:.*?(\d{3,5})x(\d{3,5})", text)
    return (int(m.group(1)), int(m.group(2))) if m else None


def parse_yavg(text):
    """ffmpeg signalstats metadata=print output -> [(pts_time, YAVG)]."""
    out, t = [], None
    for line in text.splitlines():
        m = re.search(r"pts_time:([0-9.]+)", line)
        if m:
            t = float(m.group(1))
        m = re.search(r"lavfi\.signalstats\.YAVG=([0-9.]+)", line)
        if m and t is not None:
            out.append((t, float(m.group(1))))
    return out


def flash_onset(series, start_after=0.0):
    """Time of the first frame (after start_after) whose brightness is at most a third of the frame before: the black
    flash. None when there is none."""
    prev = None
    for t, y in series:
        if t >= start_after and prev is not None and prev > 60 and y < prev / 3:
            return t
        prev = y
    return None


def parse_macmon(lines):
    """macmon pipe JSON lines -> means of the power fields (W) and the sample count."""
    keys = ("sys_power", "all_power", "cpu_power", "gpu_power", "ram_power", "ane_power")
    sums, n = {k: 0.0 for k in keys}, 0
    for line in lines:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if not isinstance(d, dict):
            continue
        n += 1
        for k in keys:
            v = d.get(k)
            if isinstance(v, (int, float)):
                sums[k] += v
    return ({k: round(v / n, 3) for k, v in sums.items()} if n else {}), n


def parse_visualmetrics(text):
    """visualmetrics-portable.py --json output -> {metric: ms}. Keeps the numeric ones."""
    try:
        d = json.loads(text)
    except ValueError:
        return {}
    keep = ("FirstVisualChange", "LastVisualChange", "SpeedIndex", "PerceptualSpeedIndex", "ContentfulSpeedIndex",
            "LastLargeVisualChange")
    out = {k: d[k] for k in keep if isinstance(d.get(k), (int, float))}
    # Visually Complete 85/95/99 the way browsertime derives them: the first time the progress curve reaches X %
    progress = []
    for part in str(d.get("VisualProgress", "")).split(","):
        t, _, pct = part.strip().partition("=")
        if t.isdigit() and pct.isdigit():
            progress.append((int(t), int(pct)))
    for x in (85, 95, 99):
        hit = next((t for t, pct in progress if pct >= x), None)
        if hit is not None:
            out[f"VisualComplete{x}"] = hit
    return out


COUNTERS = ("cpuNs", "energyNJ", "idleWakeups", "interruptWakeups", "diskRead", "diskWritten")


class ProcAccount:
    """Per-process counters over a span, from repeated procstat samples. A process is keyed by (pid, name); its share
    is its last sample minus its first (or minus 0 when it started during the span). So processes that come and go
    (Chromium and Firefox renderers end on navigation; WebKit keeps them cached) are counted alike up to their last
    sample, and a process that ended is never subtracted, unlike a difference of two totals."""

    def __init__(self, first):
        self.first = {(p["pid"], p["name"]): p for p in first["processes"]}
        self.last = dict(self.first)
        self.end = first

    def add(self, sample):
        for p in sample["processes"]:
            self.last[(p["pid"], p["name"])] = p
        self.end = sample

    def delta(self, dt):
        tot = {k: 0 for k in COUNTERS}
        for key, p in self.last.items():
            f = self.first.get(key)
            for k in COUNTERS:
                d = p.get(k, 0) - (f.get(k, 0) if f else 0)
                tot[k] += max(d, 0)
        b = self.end
        names = {}
        for key, p in self.last.items():
            f = self.first.get(key)
            row = names.setdefault(p["name"], [0, 0])
            for i, k in enumerate(("cpuNs", "energyNJ")):
                row[i] += max(p[k] - (f[k] if f else 0), 0)
        return {"seconds": round(dt, 1),
                "byName": {n: {"cpuMsPerS": round(c / 1e6 / dt, 2), "milliwatts": round(e / 1e6 / dt, 1)}
                           for n, (c, e) in sorted(names.items(), key=lambda x: -x[1][0])},
                "cpuPercent": round(100 * tot["cpuNs"] / 1e9 / dt, 2),
                "cpuSeconds": round(tot["cpuNs"] / 1e9, 2),
                "energyJ": round(tot["energyNJ"] / 1e9, 2),
                "energyMilliwatts": round(tot["energyNJ"] / 1e6 / dt, 1),
                "idleWakeupsPerSec": round(tot["idleWakeups"] / dt, 1),
                "interruptWakeupsPerSec": round(tot["interruptWakeups"] / dt, 1),
                "diskReadMB": round(tot["diskRead"] / 2**20, 1), "diskWrittenMB": round(tot["diskWritten"] / 2**20, 1),
                "processes": b["count"], "processesSeen": len(self.last),
                "footprintMB": round(b["footprint"] / 2**20)}


def proc_delta(a, b, dt):
    """Two procstat samples -> CPU %, energy (J and mW), wakeups/s, process count, footprint MB at the end."""
    acc = ProcAccount(a)
    acc.add(b)
    return acc.delta(dt)


# ---- frame analysis for the Ardia-comparable timings (offline-testable) ---------------------------------------
# A decoded recording is {"w", "h", "t": [pts seconds], "frames": [rgb24 bytes]}; frame i's wall time is the
# recording's start (ffmpeg's wall-clock input start) + t[i]. Regions are (x0, y0, x1, y1) in decoded pixels.

def parse_showinfo(text):
    """ffmpeg showinfo lines -> (w, h, [pts_time of each frame, in order])."""
    size, times = None, []
    for line in text.splitlines():
        m = re.search(r"\bn:\s*\d+\s+pts:\s*-?\d+\s+pts_time:\s*([-0-9.e]+)", line)
        if not m:
            continue
        times.append(float(m.group(1)))
        if size is None:
            s = re.search(r"\bs:(\d+)x(\d+)", line)
            if s:
                size = (int(s.group(1)), int(s.group(2)))
    return (size[0], size[1], times) if size else (0, 0, times)


def decode_frames(video, width=DECODE_W):
    """The whole recording, scaled to `width` px (area average), as rgb24 frames with their pts."""
    r = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", video, "-an",
                        "-vf", f"scale={width}:-2:flags=area,showinfo", "-fps_mode", "passthrough",
                        "-f", "rawvideo", "-pix_fmt", "rgb24", "pipe:1"], capture_output=True, timeout=300)
    w, h, times = parse_showinfo(r.stderr.decode(errors="replace"))
    size = w * h * 3
    if not size:
        raise RuntimeError("could not decode the recording: " + r.stderr.decode(errors="replace")[-300:])
    n = min(len(times), len(r.stdout) // size)
    return {"w": w, "h": h, "t": times[:n], "frames": [r.stdout[i * size:(i + 1) * size] for i in range(n)]}


def pt_region(rect, screen_pt, fw, fh, inset=0.0):
    """A rect in screen points ({"x","y","w","h"}) -> a region in decoded pixels, clipped; `inset` trims that share
    of the width and height off each side. None (the whole frame) stays None."""
    if not rect:
        return None
    f = fw / screen_pt[0]
    x, y, w, h = rect["x"] + rect["w"] * inset, rect["y"] + rect["h"] * inset, rect["w"] * (1 - 2 * inset), \
        rect["h"] * (1 - 2 * inset)
    x0, y0 = max(0, int(x * f)), max(0, int(y * f))
    x1, y1 = min(fw, math.ceil((x + w) * f)), min(fh, math.ceil((y + h) * f))
    return (x0, y0, x1, y1) if x1 > x0 and y1 > y0 else None


def _pixels(frame, w, h, region, step):
    x0, y0, x1, y1 = region or (0, 0, w, h)
    for y in range(y0, y1, step):
        row = y * w * 3
        for x in range(x0, x1, step):
            i = row + x * 3
            yield frame[i], frame[i + 1], frame[i + 2]


def colour_matcher(name, palette=None, max_dist=MATCH_DIST):
    """fn(r, g, b) -> True when `name` is the pixel's nearest palette colour and within max_dist (memoised)."""
    palette = palette or PALETTE
    target = palette[name]
    others = [v for k, v in palette.items() if k != name]
    lim = max_dist * max_dist
    cache = {}

    def match(r, g, b):
        key = (r >> 2, g >> 2, b >> 2)
        hit = cache.get(key)
        if hit is None:
            d = (r - target[0]) ** 2 + (g - target[1]) ** 2 + (b - target[2]) ** 2
            hit = d <= lim and all(d < (r - o[0]) ** 2 + (g - o[1]) ** 2 + (b - o[2]) ** 2 for o in others)
            cache[key] = hit
        return hit
    return match


def colour_series(fr, region, name, step=1):
    """[(t, share of the region's pixels that are the marker colour `name`)]."""
    match = colour_matcher(name)
    out = []
    for t, frame in zip(fr["t"], fr["frames"]):
        n = hit = 0
        for r, g, b in _pixels(frame, fr["w"], fr["h"], region, step):
            n += 1
            hit += match(r, g, b)
        out.append((t, hit / n if n else 0.0))
    return out


def settled_onset(fr, region, t_act, t_seen, step=1, near=0.05):
    """The first frame from `t_seen` on whose mean colour is within `near` of the way from the frame before the action
    to the last one: the end of a fade. (colour_series can't tell: every pixel of a plain page changes to the nearest
    marker colour in the same frame, somewhere in the middle of the fade.)"""
    first = last_index_before(fr["t"], t_act)
    if first is None:
        return None

    def mean(frame):
        n, total = 0, [0, 0, 0]
        for px in _pixels(frame, fr["w"], fr["h"], region, step):
            n += 1
            for i in range(3):
                total[i] += px[i]
        return [v / max(n, 1) for v in total]

    def distance(a, b):
        return sum((x - y) ** 2 for x, y in zip(a, b)) ** 0.5
    end = mean(fr["frames"][-1])
    way = distance(mean(fr["frames"][first]), end)
    return next((t for t, frame in zip(fr["t"], fr["frames"]) if t >= t_seen and distance(mean(frame), end) <= near * way), None)


def luma_series(fr, region, step=1):
    """[(t, mean luma 0-255 of the region)]: the black clock-check flash, as flash_onset reads it."""
    out = []
    for t, frame in zip(fr["t"], fr["frames"]):
        n = s = 0
        for r, g, b in _pixels(frame, fr["w"], fr["h"], region, step):
            n += 1
            s += 0.299 * r + 0.587 * g + 0.114 * b
        out.append((t, s / n if n else 0.0))
    return out


def changed_series(fr, region, ref_index, step=1, threshold=CHANGE_THRESHOLD):
    """[(t, share of the region's pixels that differ from frame ref_index by more than `threshold` in a channel)]."""
    ref = list(_pixels(fr["frames"][ref_index], fr["w"], fr["h"], region, step))
    out = []
    for t, frame in zip(fr["t"], fr["frames"]):
        n = hit = 0
        for (r, g, b), (r0, g0, b0) in zip(_pixels(frame, fr["w"], fr["h"], region, step), ref):
            n += 1
            hit += abs(r - r0) > threshold or abs(g - g0) > threshold or abs(b - b0) > threshold
        out.append((t, hit / n if n else 0.0))
    return out


def picture_moves(fr, region=None):
    """Whether a recording shows more than a still page: a slow pan changes many pixels a little, a spinner few."""
    return max((share for _, share in changed_series(fr, region, 0, step=2, threshold=8)), default=0) >= 0.02


def last_index_before(times, t):
    """Index of the last frame strictly before t (None when there is none)."""
    idx = None
    for i, x in enumerate(times):
        if x < t:
            idx = i
        else:
            break
    return idx


def rise_onset(series, t_from, t_to=None, rel=0.5, min_peak=0.3):
    """(t, peak, why): the first frame at or after t_from (up to t_to) whose value reaches rel x the peak of that span.
    why: None, or why there is no onset: nothing after the action, never seen (peak < min_peak), or already on
    screen in the 0.5 s before the action."""
    seg = [(t, v) for t, v in series if t >= t_from and (t_to is None or t <= t_to)]
    if not seg:
        return None, 0.0, "no frames after the action"
    peak = max(v for _, v in seg)
    if peak < min_peak:
        return None, peak, "never seen"
    level = rel * peak
    before = [v for t, v in series if t_from - 0.5 <= t < t_from]
    if before and max(before) >= level:
        return None, peak, "already on screen before the action"
    return next(t for t, v in seg if v >= level), peak, None


def fall_onset(series, t_from, t_to=None, rel=0.5, min_base=0.3):
    """(t, why): the first frame at or after t_from whose value is at most rel x its level in the 0.5 s before."""
    before = sorted(v for t, v in series if t_from - 0.5 <= t < t_from)
    if not before or before[len(before) // 2] < min_base:
        return None, "the start colour was not on screen before the action"
    base = before[len(before) // 2]
    for t, v in series:
        if t >= t_from and (t_to is None or t <= t_to) and v <= rel * base:
            return t, None
    return None, "never left the screen"


def analyse_frames(fr, item, beacons):
    """One timing recording -> timing records ({"row", "ms", "fullMs", "syncLagMs" | "clockUnchecked", "error" | "note"}).
    item: start (wall s), screenPt, flash {key, setAt, region}, tAct (open / Return / switch key), tUi (⌘T / ⌘N) or
    None, target (marker colour), before (the colour that should go at tUi) or None, paintRegion (None = whole
    screen), windowRegion, rows {paint, window, ui, fcp, page}, i, nullNote (a never-seen paint is a note, not an
    error: the restored tab), base (copied into each record), fcpKey, shownPrefix."""
    start, sp, w, h = item["start"], item["screenPt"], fr["w"], fr["h"]
    rows, base = item.get("rows", {}), dict(item.get("base", {}), i=item.get("i"))
    out = []

    def rec(row, ms=None, **kw):
        if row:
            r = dict(base, row=row, ms=None if ms is None else round(ms, 1), **kw)
            out.append(r)
            return r
    t_act = item["tAct"] - start
    fl = item.get("flash") or {}
    clock = {"clockUnchecked": True}
    if fl.get("key") and fr["t"]:
        lser = luma_series(fr, pt_region(fl.get("region"), sp, w, h, inset=0.2))
        onset = flash_onset(lser, start_after=fl["setAt"] - start - 0.05)
        fb = beacons.get(fl["key"])
        if onset is not None and fb:
            clock = {"syncLagMs": round((start + onset) * 1000 - fb["at"])}
    t_to = (fl["setAt"] - start) if fl.get("setAt") and fl["setAt"] > item["tAct"] else None
    preg = pt_region(item.get("paintRegion"), sp, w, h)
    if preg is None:
        f = w / sp[0]
        min_peak = (MIN_WINDOW_PT * f) ** 2 / (w * h)
    else:
        min_peak = 0.3
    paint_t = None
    if rows.get("paint"):
        cs = colour_series(fr, preg, item["target"], step=1 if preg else 2)
        paint_t, peak, why = rise_onset(cs, t_act, t_to, 0.5, min_peak)
        if paint_t is not None:
            # `ms`: the page's colour is there (partway through a fade); `fullMs`: the fade is over.
            full_t = settled_onset(fr, preg, t_act, paint_t) if preg else None
            rec(rows["paint"], (paint_t - t_act) * 1000, fullMs=full_t and round((full_t - t_act) * 1000, 1), **clock)
        elif why == "never seen" and item.get("nullNote"):
            rec(rows["paint"], note=item["nullNote"])
        else:
            rec(rows["paint"], error=f"{item['target']} {why}", **clock)
    wreg = pt_region(item.get("windowRegion"), sp, w, h)
    if rows.get("window"):
        ref = last_index_before(fr["t"], t_act)
        if wreg is None or ref is None:
            rec(rows["window"], error="no window to look at" if wreg is None else "no frame before the launch")
        else:
            ch = changed_series(fr, wreg, ref)
            on, _, why = rise_onset(ch, t_act, paint_t if paint_t is not None else t_to, 0.5, 0.3)
            if on is not None:
                rec(rows["window"], (on - t_act) * 1000, **clock)
            else:
                rec(rows["window"], error=f"window {why}", **clock)
    if rows.get("ui") and item.get("tUi") is not None:
        t_ui = item["tUi"] - start
        if item.get("before"):
            fs = colour_series(fr, preg, item["before"])
            on, why = fall_onset(fs, t_ui, t_act)
        else:
            ref = last_index_before(fr["t"], t_ui)
            on, why = (None, "no window to look at") if wreg is None or ref is None else \
                rise_onset(changed_series(fr, wreg, ref), t_ui, t_act, 0.5, 0.3)[::2]
        if on is not None:
            rec(rows["ui"], (on - t_ui) * 1000, **clock)
        else:       # a cross-check (e.g. a command bar drawn over the old page): a note, never a reason
            rec(rows["ui"], note=why)
    if rows.get("fcp") and item.get("fcpKey"):
        b = beacons.get(item["fcpKey"])
        if b and isinstance(b.get("fcp"), (int, float)):
            rec(rows["fcp"], b["timeOrigin"] + b["fcp"] - item["tAct"] * 1000, pageReported=True)
    if rows.get("page") and item.get("shownPrefix"):
        ats = [b["at"] for k, b in beacons.items() if k.startswith(item["shownPrefix"])
               and isinstance(b.get("at"), (int, float)) and b["at"] >= item["tAct"] * 1000]
        if ats:
            rec(rows["page"], min(ats) - item["tAct"] * 1000, pageReported=True)
    return out


def timing_ok(t):
    """A timing that counts: a value, no error, a cold launch really cold, and (unless the page reported it) its
    recording clock checked and within SYNC_MAX_MS."""
    if t.get("ms") is None or t.get("error") or t.get("alreadyRunning"):
        return False
    if t.get("pageReported"):
        return True
    lag = t.get("syncLagMs")
    return lag is not None and abs(lag) <= SYNC_MAX_MS


def stats(values):
    v = sorted(x for x in values if isinstance(x, (int, float)))
    if not v:
        return None
    return {"median": round(statistics.median(v), 2), "min": v[0], "max": v[-1], "n": len(v)}


def fmt_stats(s, note=None):
    if not s:
        return "–" + (f" ({note[:90]})" if note else "")
    return f"{s['median']:g} ({s['min']:g}–{s['max']:g}, n={s['n']})"


# ---- the local start / marker pages ---------------------------------------------------------------------------

BLANK_PAGE = """<!doctype html><meta charset="utf-8"><title>bb-blank {id}</title>
<meta name="theme-color" content="#ffffff">
<body style="margin:0;background:#{calib}">
<script>
const id = {id_json}; let last = '';
const set = c => document.body.style.background = c;
(async () => {{
  for (;;) {{
    try {{
      const s = await (await fetch('/state?id=' + id, {{cache: 'no-store'}})).text();
      if (s !== last) {{
        last = s;
        if (s === 'white') set('#fff');
        else if (s === 'calib') set('#{calib}');
        else if (s === 'stop') return;
        else if (s.startsWith('go:')) {{
          // the page navigates itself (like following a link): nothing of the browser's own UI is over the page
          // area when the recording is cut at this moment
          const at = performance.timeOrigin + performance.now();
          navigator.sendBeacon('/beacon', JSON.stringify({{id: id + '-go', at}}));
          location.assign(s.slice(3));
          return;
        }}
        else if (s.startsWith('flash')) {{
          set('#000');
          requestAnimationFrame(t => {{
            navigator.sendBeacon('/beacon', JSON.stringify({{id: id + '-' + s, at: performance.timeOrigin + t}}));
            setTimeout(() => set('#fff'), 300);
          }});
        }}
      }}
    }} catch (e) {{}}
    await new Promise(r => setTimeout(r, 25));
  }}
}})();
</script>"""

MARK_PAGE = """<!doctype html><meta charset="utf-8"><title>bb-mark {id}</title>
<body style="font: 28px -apple-system, sans-serif; margin: 40px">Aere real-world benchmark: cold start marker.
<script>
const id = {id_json};
const send = fcp => navigator.sendBeacon('/beacon', JSON.stringify({{id, timeOrigin: performance.timeOrigin, fcp,
  ua: navigator.userAgent}}));
try {{
  new PerformanceObserver(l => {{ for (const e of l.getEntries()) if (e.name === 'first-contentful-paint') send(e.startTime); }})
    .observe({{type: 'paint', buffered: true}});
}} catch (e) {{ requestAnimationFrame(t => send(t)); }}
</script>"""


COLOR_PAGE = """<!doctype html><meta charset="utf-8"><title>bb-color {id}</title>
<body style="margin:0;min-height:100vh;background:#{c};color:{fg};font:15px -apple-system,sans-serif">
<p style="margin:0;padding:6px 10px">Aere benchmark marker</p>
<script>
const id = {id_json}, poll = {poll};
let bg = '#{c}', last = '', shown = 0;
const set = c => document.body.style.background = c;
const send = d => navigator.sendBeacon('/beacon', JSON.stringify(d));
const fcp = t => send({{id: id + '-fcp', timeOrigin: performance.timeOrigin, fcp: t, w: innerWidth, h: innerHeight,
  dpr: devicePixelRatio, ua: navigator.userAgent}});
try {{
  new PerformanceObserver(l => {{ for (const e of l.getEntries()) if (e.name === 'first-contentful-paint') fcp(e.startTime); }})
    .observe({{type: 'paint', buffered: true}});
}} catch (e) {{ requestAnimationFrame(t => fcp(t)); }}
document.addEventListener('visibilitychange', () => {{
  if (document.visibilityState !== 'visible') return;
  const k = ++shown;
  requestAnimationFrame(() => requestAnimationFrame(t => send({{id: id + '-shown-' + k, at: performance.timeOrigin + t}})));
}});
(async () => {{
  if (!poll) return;
  await new Promise(r => setTimeout(r, 500));   // after the paint the launch rows measure
  for (;;) {{
    try {{
      const s = await (await fetch('/state?id=' + id, {{cache: 'no-store'}})).text();
      if (s !== last) {{
        last = s;
        if (s === 'stop') return;
        if (s.startsWith('bg:')) {{ bg = s.slice(3); set(bg); }}
        else if (s.startsWith('flash')) {{
          set('#000');
          requestAnimationFrame(t => {{
            send({{id: id + '-' + s, at: performance.timeOrigin + t}});
            setTimeout(() => set(bg), 300);
          }});
        }}
      }}
    }} catch (e) {{}}
    await new Promise(r => setTimeout(r, 25));
  }}
}})();
</script>"""

CONTENT_PAGE = """<!doctype html><meta charset="utf-8"><title>bb-page {n}</title>
<style>body{{margin:0;background:#fff;color:#222;font:15px/1.5 -apple-system,sans-serif}}
.b{{display:inline-block;width:64px;height:40px;margin:4px;border-radius:6px}} p{{margin:8px 16px;max-width:880px}}</style>
<h1 style="margin:12px 16px;font-size:22px">Aere benchmark page {n}</h1>
<div id="clock" style="margin:0 16px;color:#666">0</div>
<div style="margin:8px 12px">{boxes}</div>
{paras}
<script>
const id = {id_json};
const fcp = t => navigator.sendBeacon('/beacon', JSON.stringify({{id: id + '-fcp', timeOrigin: performance.timeOrigin,
  fcp: t, w: innerWidth, h: innerHeight}}));
try {{
  new PerformanceObserver(l => {{ for (const e of l.getEntries()) if (e.name === 'first-contentful-paint') fcp(e.startTime); }})
    .observe({{type: 'paint', buffered: true}});
}} catch (e) {{ requestAnimationFrame(t => fcp(t)); }}
let shown = 0;
document.addEventListener('visibilitychange', () => {{
  if (document.visibilityState === 'visible')
    navigator.sendBeacon('/beacon', JSON.stringify({{id: id + '-shown-' + (++shown), at: performance.timeOrigin + performance.now()}}));
}});
let k = 0, at = 0, moved = 0;
setInterval(() => {{
  document.getElementById('clock').textContent = String(++k);
  moved += Math.abs(scrollY - at); at = scrollY;
}}, 1000);
document.addEventListener('visibilitychange', () => {{
  if (document.visibilityState === 'hidden')
    navigator.sendBeacon('/beacon', JSON.stringify({{id: id + '-moved', moved, height: document.body.scrollHeight}}));
}});
</script>"""

WORDS = ("browser window page tab memory power screen frame paint load idle timer engine layout style text image "
         "network cache process thread energy battery scroll switch launch restore marker local server request "
         "response render compositor display refresh pixel colour measure median sample round").split()


def color_page(gid, c, poll):
    """A page of one solid colour `c` (rrggbb) with one line of text (so it has a first contentful paint). It reports
    its FCP and every time it is shown (visibilitychange + 2 rAF); with poll it follows /state (bg:#rrggbb, flashN,
    stop) from 0.5 s after it starts."""
    c = c if re.fullmatch(r"[0-9a-fA-F]{6}", c or "") else "ffffff"
    luma = 0.299 * int(c[0:2], 16) + 0.587 * int(c[2:4], 16) + 0.114 * int(c[4:6], 16)
    return COLOR_PAGE.format(id=html.escape(gid), id_json=json.dumps(gid), c=c, poll="true" if poll else "false",
                             fg="#111" if luma > 140 else "#f4f4f4")


def content_page(gid, n, long=False):
    """Ardia's kind of test page, made here: 60 coloured boxes, 120 paragraphs (800 for the long page), a 1 s timer,
    an FCP report. Deterministic for a given n: every browser gets the same bytes."""
    seed = 1000003 * (n + 1)

    def rnd():
        nonlocal seed
        seed = (seed * 1103515245 + 12345) % 2**31
        return seed
    boxes = "".join(f'<span class="b" style="background:hsl({(n * 37 + i * 6) % 360},65%,{55 + i % 3 * 10}%)"></span>'
                    for i in range(60))
    paras = []
    for _ in range(LONG_PARAS if long else CONTENT_PARAS):
        words = [WORDS[rnd() % len(WORDS)] for _ in range(30 + rnd() % 31)]
        paras.append("<p>" + " ".join(words).capitalize() + ".</p>")
    return CONTENT_PAGE.format(n=int(n), id_json=json.dumps(gid), boxes=boxes, paras="\n".join(paras))


VIDEO_PAGE = """<!doctype html><meta charset="utf-8"><title>bb-video</title>
<body style="margin:0;background:#000;overflow:hidden">
<iframe src="{src}" style="border:0;width:100vw;height:100vh;display:block" referrerpolicy="strict-origin-when-cross-origin"
  allow="autoplay; encrypted-media; picture-in-picture" allowfullscreen></iframe>"""

# The everyday suite's players: each tells the server every 5 s how far it is (YouTube through its embed's own messages).
CLIP_PAGE = """<!doctype html><meta charset="utf-8"><title>bb-clip</title>
<body style="margin:0;background:#000;overflow:hidden">
<video src="/clip.mp4" autoplay muted loop playsinline style="width:100vw;height:100vh;display:block"></video>
<script>
const id = {id_json}, v = document.querySelector('video');
setInterval(() => {{
  const q = v.getVideoPlaybackQuality ? v.getVideoPlaybackQuality() : {{}};
  navigator.sendBeacon('/beacon', JSON.stringify({{id: id + '-player', at: v.currentTime, length: v.duration,
    frames: q.totalVideoFrames, dropped: q.droppedVideoFrames, size: v.videoWidth + 'x' + v.videoHeight}}));
}}, 5000);
</script>"""

TUBE_PAGE = VIDEO_PAGE + """
<script>
const id = {id_json}, frame = document.querySelector('iframe'), seen = {{}};
addEventListener('message', e => {{
  if (e.source !== frame.contentWindow) return;
  try {{ Object.assign(seen, JSON.parse(e.data).info || {{}}); }} catch (_) {{}}
}});
setInterval(() => {{
  frame.contentWindow.postMessage(JSON.stringify({{event: 'listening', id: 1, channel: 'widget'}}), '*');
  navigator.sendBeacon('/beacon', JSON.stringify({{id: id + '-player', at: seen.currentTime, length: seen.duration,
    quality: seen.playbackQuality, muted: seen.muted}}));
}}, 5000);
</script>"""


def make_clip(path=CLIP, seconds=180):
    """A 1080p30 H.264 clip, no sound, every frame different (ffmpeg's test pattern with noise), about 8 Mbit/s."""
    if os.path.exists(path):
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    part = path + ".part.mp4"
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                    f"testsrc2=size=1920x1080:rate=30:duration={seconds},noise=alls=12:allf=t", "-c:v", "libx264", "-preset",
                    "veryfast", "-b:v", "8M", "-maxrate", "8M", "-bufsize", "16M", "-pix_fmt", "yuv420p", "-g", "60",
                    "-movflags", "+faststart", part], check=True)
    os.replace(part, path)


def byte_range(header, size):
    """(first, last) of a `Range: bytes=` header for a file of `size` bytes, or None for the whole file (Safari plays
    nothing from a server without ranges)."""
    m = re.fullmatch(r"bytes=(\d*)-(\d*)", header or "")
    if not m or not (m[1] or m[2]):
        return None
    if not m[1]:
        return max(size - int(m[2]), 0), size - 1
    first, last = int(m[1]), min(int(m[2]) if m[2] else size - 1, size - 1)
    return (first, last) if first <= last else None


def send_clip(handler, path=CLIP):
    size = os.path.getsize(path)
    span = byte_range(handler.headers.get("Range"), size)
    first, last = span or (0, size - 1)
    handler.send_response(206 if span else 200)
    handler.send_header("Content-Type", "video/mp4")
    handler.send_header("Accept-Ranges", "bytes")
    handler.send_header("Content-Length", str(last - first + 1))
    if span:
        handler.send_header("Content-Range", f"bytes {first}-{last}/{size}")
    handler.end_headers()
    try:
        with open(path, "rb") as f:
            f.seek(first)
            left, due = last - first + 1, time.monotonic()
            while left > 0:
                chunk = f.read(min(left, 1 << 16))
                if not chunk:
                    break
                handler.wfile.write(chunk)
                left -= len(chunk)
                due = max(due, time.monotonic()) + len(chunk) / CLIP_SPEED
                time.sleep(max(0, due - time.monotonic()))
    except (BrokenPipeError, ConnectionResetError):
        pass        # the player has enough and asks again later


class Server(bb.LocalServer):
    """browserbench's server (bb-go page, /state, /beacon) plus /blank, /mark and /video (the YouTube embed inside a
    page of ours: opened as a top-level page the embed URL now shows "Error 153", since it gets no embedding origin)."""

    def __init__(self):
        super().__init__()
        self.pages_served = set()
        outer_get = self.httpd.RequestHandlerClass.do_GET

        def do_get(handler):
            u = urllib.parse.urlparse(handler.path)
            q = dict(urllib.parse.parse_qsl(u.query))
            if u.path == "/blank":
                handler.reply(200, BLANK_PAGE.format(id=q.get("id", ""), id_json=json.dumps(q.get("id", "")),
                                                     calib=CALIB), "text/html")
            elif u.path == "/mark":
                handler.reply(200, MARK_PAGE.format(id=q.get("id", ""), id_json=json.dumps(q.get("id", ""))),
                              "text/html")
            elif u.path == "/video":
                handler.reply(200, VIDEO_PAGE.format(src=html.escape(VIDEO, quote=True)), "text/html")
            elif u.path == "/tube":
                handler.reply(200, TUBE_PAGE.format(src=html.escape(VIDEO + "&enablejsapi=1", quote=True),
                                                    id_json=json.dumps(q.get("id", ""))), "text/html")
            elif u.path == "/clip":
                handler.reply(200, CLIP_PAGE.format(id_json=json.dumps(q.get("id", ""))), "text/html")
            elif u.path == "/clip.mp4":
                send_clip(handler)
            elif u.path == "/color":
                handler.reply(200, color_page(q.get("id", ""), q.get("c", ""), q.get("poll") == "1"), "text/html")
            elif u.path == "/page":
                try:
                    n = int(q.get("n", "1"))
                except ValueError:
                    n = 1
                self.pages_served.add(q.get("id", ""))
                handler.reply(200, content_page(q.get("id", ""), n, q.get("long") == "1"), "text/html")
            else:
                outer_get(handler)
        self.httpd.RequestHandlerClass.do_GET = do_get

    def url(self, path, gid):
        return f"http://127.0.0.1:{self.port}/{path}?id={urllib.parse.quote(gid)}"

    def color_url(self, gid, colour, poll):
        return self.url("color", gid) + f"&c={'%02x%02x%02x' % MARKS[colour]}&poll={1 if poll else 0}"

    def page_url(self, gid, n, long=False):
        return self.url("page", f"{gid}-p{n}") + f"&n={n}" + ("&long=1" if long else "")


# ---- recorders ------------------------------------------------------------------------------------------------

class Macmon:
    """`macmon pipe` in the background for one measured span."""

    def __init__(self, exe, interval_ms=1000):
        self.lines = []
        self.p = subprocess.Popen([exe, "pipe", "-i", str(interval_ms)], stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True)
        self.t = threading.Thread(target=self._read, daemon=True)
        self.t.start()

    def _read(self):
        for line in self.p.stdout:
            self.lines.append(line)

    def stop(self):
        self.p.terminate()
        try:
            self.p.wait(5)
        except subprocess.TimeoutExpired:
            self.p.kill()
        return parse_macmon(self.lines)

    def values(self, key):
        """Every sample of one power field, in order (a mean alone hides a burst of someone else's work)."""
        out = []
        for line in self.lines:
            try:
                v = json.loads(line).get(key)
            except (ValueError, AttributeError):
                continue
            if isinstance(v, (int, float)):
                out.append(round(v, 3))
        return out


class ScreenRecorder:
    """ffmpeg avfoundation screen capture of one rectangle (screen pixels), 30 fps, wall-clock timestamps."""

    def __init__(self, screen_index, rect_px, path, fps=30, out_w=None):
        x, y, w, h = rect_px
        self.path = path
        self.log_path = path + ".log"
        self.err = open(self.log_path, "w")
        scale = f"scale={int(out_w)}:-2" if out_w else "scale=trunc(iw/4)*2:trunc(ih/4)*2"
        self.p = subprocess.Popen(
            ["ffmpeg", "-hide_banner", "-f", "avfoundation", "-capture_cursor", "0", "-framerate", str(fps),
             "-use_wallclock_as_timestamps", "1", "-i", f"{screen_index}:none",
             "-vf", f"crop={w}:{h}:{x}:{y},{scale}", "-c:v", "libx264",
             "-preset", "ultrafast", "-crf", "18", "-pix_fmt", "yuv420p", "-y", path],
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=self.err)

    def start_time(self, timeout=6):
        end = time.time() + timeout
        while time.time() < end:
            with open(self.log_path) as f:        # its own handle: ffmpeg keeps writing through self.err
                t = parse_ffmpeg_start(f.read())
            if t:
                return t
            time.sleep(0.1)
        return None

    def stop(self):
        try:
            self.p.stdin.write(b"q")
            self.p.stdin.close()
        except OSError:
            pass
        try:
            self.p.wait(15)
        except subprocess.TimeoutExpired:
            self.p.kill()
        self.err.close()
        with open(self.log_path) as f:
            return f.read()


def brightness_series(video, seconds):
    r = subprocess.run(["ffmpeg", "-hide_banner", "-t", str(seconds), "-i", video, "-vf",
                        "scale=64:-2,signalstats,metadata=print:key=lavfi.signalstats.YAVG", "-f", "null", "-"],
                       capture_output=True, text=True)
    return parse_yavg(r.stderr + r.stdout)


# ---- the session ----------------------------------------------------------------------------------------------

def low_power_mode():
    """True / False, or None when pmset doesn't say. WebKit draws at half rate in Low Power Mode."""
    # "lowpowermode 1", or "powermode 1" on Macs that also have High Power Mode (2)
    m = re.search(r"(?:low)?powermode\s+(\d)", subprocess.run(["pmset", "-g"], capture_output=True, text=True).stdout)
    return m[1] == "1" if m else None


class RealWorld(bb.Session):
    def __init__(self, args):
        super().__init__(args)
        self.macmon = shutil.which("macmon") or "/opt/homebrew/bin/macmon"
        self.screen_index = None
        self.scale = None          # screen pixels per point
        self.baseline_w = None     # idle power of the Mac (W, sys_power) measured at the start
        self.pending = []          # timing recordings of the current run, analysed after its browser quit
        self.switch_keys = {n: tuple(k.split(",")) for n, _, k in (x.partition("=") for x in args.switch_keys)}
        self.runs_path = os.path.join(self.out, "runs.jsonl")
        os.makedirs(os.path.join(self.out, "videos"), exist_ok=True)
        os.makedirs(os.path.join(self.out, "frames"), exist_ok=True)

    # -- helpers ---------------------------------------------------------------------------------------------
    def stat(self, root):
        out = subprocess.run([self.procstat, str(root)], capture_output=True, text=True).stdout
        return json.loads(out)

    def find_screen(self):
        r = subprocess.run(["ffmpeg", "-hide_banner", "-f", "avfoundation", "-list_devices", "true", "-i", ""],
                           capture_output=True, text=True)
        self.screen_index = parse_screen_index(r.stderr + r.stdout)
        if self.screen_index is None:
            raise RuntimeError("ffmpeg lists no 'Capture screen 0' (Screen Recording permission?)")
        # screen pixels per point = the width ffmpeg captures / the main display's width in points
        try:
            r = subprocess.run(["ffmpeg", "-hide_banner", "-f", "avfoundation", "-capture_cursor", "0", "-i",
                                f"{self.screen_index}:none", "-frames:v", "1", "-f", "null", "-"],
                               capture_output=True, text=True, timeout=30)
        except subprocess.TimeoutExpired:
            raise RuntimeError("ffmpeg screen capture test hung (Screen Recording permission prompt?)")
        cap = parse_stream_size(r.stderr)
        sp = subprocess.run(["system_profiler", "SPDisplaysDataType"], capture_output=True, text=True).stdout
        pt = re.search(r"UI Looks like:\s*(\d+)\s*x\s*(\d+)", sp)
        if not cap or not pt:
            raise RuntimeError(f"cannot tell the capture scale (capture {cap}, points {pt and pt.groups()})")
        self.capture_size = cap
        self.scale = cap[0] / int(pt.group(1))

    def inp(self, root, *a):
        """bbtool input command (key / type / click / scroll / move) that stops if `root` is not the frontmost app."""
        env = dict(os.environ, BB_FRONT_PID=str(root))
        r = subprocess.run([self.bbtool, *[str(x) for x in a]], capture_output=True, text=True, timeout=120 + self.args.power_seconds, env=env)
        try:
            d = json.loads(r.stdout)
        except ValueError:
            d = {"error": (r.stdout + r.stderr).strip()[:300]}
        if "error" in d:
            raise RuntimeError(f"input {a[0]}: {d['error']}")
        return d

    def park_pointer(self):
        """Pointer to the top-left corner (menu bar), away from every page: no hover effects differ between runs."""
        self.bb("move", 2, 2)

    def front(self, root, wid):
        front, over = self.front_state(wid)
        if not front and self.full_screen(root):
            return
        if not front:
            w = self.window_by_id(wid)
            if w:
                self.bb("raise", root, f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}')
                time.sleep(0.8)
            front, over = self.front_state(wid)
        if not front:
            raise RuntimeError("the window is not in front: " + ", ".join(over))

    def full_screen(self, root):
        """Whether the front window is the browser's and as big as the screen: a video in full screen has a window of its own."""
        top = next((w for w in self.windows() if w["layer"] == 0 and w["alpha"] > 0 and w["w"] * w["h"] > 400), None)
        return bool(top) and top["pid"] == root and all(top[k] >= size - 1 for k, size in zip("wh", self.screen_pt))

    def nav(self, root, wid, url):
        """Address bar: ⌘L, the URL, Return (real key events). Returns the wall time of the Return key."""
        self.front(root, wid)
        self.inp(root, "key", "cmd+l")
        time.sleep(0.4)
        self.inp(root, "type", url)
        time.sleep(0.5)
        return self.inp(root, "key", "return").get("postedAt") or time.time()

    def new_tab(self, root, wid, url):
        self.front(root, wid)
        self.inp(root, "key", "cmd+t")
        time.sleep(0.8)
        self.inp(root, "type", url)
        time.sleep(0.4)
        self.inp(root, "key", "return")

    def dismiss_dia_sheet(self, root, w, shot):
        """Dia's "Set Dia to default" sheet lies over the page: clicks its "Not now" where the text is read in the
        window shot. Never a key: Return is "Set as default"."""
        seen = self.bb("ocr", shot)
        lines = {line["text"].strip().lower(): line for line in seen.get("lines", [])}
        button = lines.get("not now")
        if "set dia to default" not in lines or not button:
            return False
        s = seen["width"] / w["w"]
        self.inp(root, "click", round(w["x"] + (button["x"] + button["w"] / 2) / s),
                 round(w["y"] + (button["y"] + button["h"] / 2) / s))
        time.sleep(1.5)
        return True

    def page_rect(self, root, wid, gid, rec):
        """The page area in screen points: the start page shows the calibration colour; its box in a window shot."""
        self.server.state[gid] = "calib"
        time.sleep(0.6)
        w = self.window_by_id(wid)
        shot = os.path.join(self.out, "frames", f"calib-{gid}.png")
        if not self.shot(wid, shot):
            raise RuntimeError("window screenshot failed")
        box = self.bb("colorbox", shot, CALIB)
        if "error" in box and self.cur_name == "dia" and self.dismiss_dia_sheet(root, w, shot):
            rec["diaDefaultSheet"] = "Not now"
            self.shot(wid, shot)
            box = self.bb("colorbox", shot, CALIB)
        if "error" in box:
            raise RuntimeError(f"page area not found: {box['error']}")
        s = box["imageW"] / w["w"]
        rect = {"x": w["x"] + box["x"] / s, "y": w["y"] + box["y"] / s, "w": box["w"] / s, "h": box["h"] / s}
        vw, vh = self.viewport["w"], self.viewport["h"]
        if rect["h"] > vh + 3 and abs(rect["w"] - vw) <= 3:
            # a toolbar tinted with the page colour sits above the page: the page is the bottom vh points
            rec["pageRectTrimmedPt"] = round(rect["h"] - vh, 1)
            rect["y"] += rect["h"] - vh
            rect["h"] = vh
        if abs(rect["w"] - vw) > 3 or abs(rect["h"] - vh) > 3:
            raise RuntimeError(f"page area found is {rect['w']:.0f}x{rect['h']:.0f} pt, not {vw}x{vh}")
        if not self.scale:
            self.scale = s
        rec["pageRect"] = {k: round(v, 1) for k, v in rect.items()}
        os.remove(shot)
        self.server.state[gid] = "white"
        time.sleep(0.4)
        return rect

    def rect_px(self, rect):
        s = self.scale
        x, y = int(round(rect["x"] * s)) // 2 * 2, int(round(rect["y"] * s)) // 2 * 2
        return x, y, int(rect["w"] * s) // 2 * 2, int(rect["h"] * s) // 2 * 2

    def start(self, name, rec, our_windows, settle=None):
        """Fresh launch through the bb-go page (viewport fit, front window), then the white start page."""
        gid = f"{name}-{os.getpid()}-{time.time_ns() % 10**9}"
        blank = self.server.url("blank", gid)
        settle = self.args.settle if settle is None else settle
        since = time.time()
        root, wid = self.go(name, None, blank, "real-world run", settle, True, rec, our_windows)
        if not self.page_up(root, f"bb-blank {gid}", gid, since, 20):
            raise RuntimeError("the start page did not load")
        return root, wid, gid

    def page_up(self, root, title, gid, since, timeout):
        """The page `gid` is showing: its window title (most browsers), or for Dia / Ardia, whose window titles are
        the host / app name, a /state poll from it after `since`."""
        if getattr(self, "cur_name", None) in bb.TITLE_NOT_PAGE:
            end = time.time() + timeout
            while time.time() < end:
                if self.server.polled.get(gid, 0) > since:
                    return True
                time.sleep(0.2)
            return False
        return bool(self.find_window({root}, title, timeout=timeout))

    def to_blank(self, root, wid, gid):
        self.server.state[gid] = "white"
        since = self.nav(root, wid, self.server.url("blank", gid))
        if not self.page_up(root, f"bb-blank {gid}", gid, since, 15):
            raise RuntimeError("could not get back to the start page")
        time.sleep(1.5)

    # -- suites ----------------------------------------------------------------------------------------------
    def run_coldstart(self, name, rec, our_windows):
        gid = f"cold-{name}-{os.getpid()}-{time.time_ns() % 10**9}"
        url = self.server.url("mark", gid)
        keep = self.safari_private
        self.safari_private = False   # a launch with a URL; the private window route opens its window afterwards
        if name == "safari" and bb.safari_pids():
            raise RuntimeError("Safari is already running: not a cold start")
        try:
            self.seq += 1
            self.last_open_at = None
            root = self.launch(name, url, rec)
        finally:
            self.safari_private = keep
        t_open = self.last_open_at
        end = time.time() + 60
        while time.time() < end and gid not in self.server.beacons:
            time.sleep(0.1)
        b = self.server.beacons.get(gid)
        if not b:
            raise RuntimeError("the marker page never reported its first paint")
        rec["coldStartMs"] = round(b["timeOrigin"] + b["fcp"] - t_open * 1000)
        rec["ua"] = b.get("ua")
        if name in bb.TITLE_NOT_PAGE:
            ws = [x for x in self.windows() if x["pid"] == root and x["layer"] == 0 and x["w"] >= 300 and x["h"] >= 300]
            w = max(ws, key=lambda x: x["w"] * x["h"]) if ws else None
        else:
            w = self.find_window({root}, f"bb-mark {gid}", timeout=10)
        if w:
            our_windows.add(w["id"])
        time.sleep(3)
        return root

    def run_loads(self, name, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        rect = self.page_rect(root, wid, gid, rec)
        px = self.rect_px(rect)
        rec["loads"] = []
        for key, url, kind in SITES:
            for visit in ("first", "repeat"):
                one = {"site": key, "url": url, "kind": kind, "visit": visit}
                try:
                    self.one_load(name, root, wid, gid, url, px, one, rec)
                except Exception as e:      # noqa: BLE001 — one site's trouble is recorded; the round goes on
                    one["error"] = repr(e)
                rec["loads"].append(one)
                log(f"      {key} {visit}: " + json.dumps({k: one.get(k) for k in
                                                           ("SpeedIndex", "FirstVisualChange", "VisualComplete95",
                                                            "syncLagMs", "error") if k in one}))
                try:
                    self.to_blank(root, wid, gid)
                except Exception as e:      # noqa: BLE001
                    rec["error"] = f"lost the start page after {key}: {e!r}"
                    return root
        return root

    def one_load(self, name, root, wid, gid, url, px, one, rec):
        tag = f"r{rec['round']}-{name}-{one['site']}-{one['visit']}"
        raw = os.path.join(self.out, "videos", tag + "-raw.mp4")
        self.park_pointer()
        self.front(root, wid)
        recd = ScreenRecorder(self.screen_index, px, raw)
        start = recd.start_time()
        time.sleep(1.0)
        flash_id = f"flash{time.time_ns() % 10**6}"
        self.server.state[gid] = flash_id
        time.sleep(0.8)
        mm = Macmon(self.macmon)
        acc = ProcAccount(self.stat(root))
        t_a = time.time()
        self.server.beacons.pop(f"{gid}-go", None)
        self.server.state[gid] = "go:" + url
        end = time.time() + 5
        while time.time() < end and f"{gid}-go" not in self.server.beacons:
            time.sleep(0.02)
        go = self.server.beacons.get(f"{gid}-go")
        stop_at = t_a + LOAD_SECONDS
        while time.time() < stop_at:
            time.sleep(min(2.0, max(0.0, stop_at - time.time())))
            acc.add(self.stat(root))
        dt = time.time() - t_a
        log_text = recd.stop()
        power, n = mm.stop()
        self.server.state[gid] = "white"
        if not go:
            raise RuntimeError("the start page did not navigate (no go report)")
        t_ret = go["at"] / 1000
        start = start or parse_ffmpeg_start(log_text)
        if start is None or not os.path.exists(raw):
            raise RuntimeError("the screen recording did not start: " + log_text[-300:])
        one["process"] = acc.delta(dt)
        one["power"] = power
        one["powerSamples"] = n
        # clock check: the start page's black flash, painted at `at` (page clock = wall clock), seen in the video
        fb = self.server.beacons.get(f"{gid}-{flash_id}")
        series = brightness_series(raw, max(1.0, t_ret - start + 0.2))
        onset = flash_onset(series)
        if fb and onset is not None:
            one["syncLagMs"] = round((start + onset) * 1000 - fb["at"])
        else:
            one["clockUnchecked"] = True
        offset = t_ret - start
        one["cutAtS"] = round(offset, 3)
        cut = os.path.join(self.out, "videos", tag + ".mp4")
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-ss", f"{offset:.3f}", "-i", raw,
                        "-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p", "-y", cut],
                       check=True)
        os.remove(raw)
        os.remove(recd.log_path)
        frames = os.path.join(self.out, "vm-frames", tag)
        # visualmetrics makes only the last folder of --dir and, without -v, exits 1 silently when its parent is missing
        os.makedirs(os.path.dirname(frames), exist_ok=True)
        r = subprocess.run([os.path.join(VENV, "bin", "python3"), "-I", os.path.join(VM_DIR, "visualmetrics-portable.py"),
                            "--video", cut, "--dir", frames, "--json", "--force", "--perceptual",
                            "--screenshot", os.path.join(self.out, "frames", tag + ".jpg")],
                           capture_output=True, text=True, timeout=300)
        shutil.rmtree(frames, ignore_errors=True)
        metrics = parse_visualmetrics(r.stdout)
        if not metrics:
            raise RuntimeError(f"visualmetrics gave no result (exit {r.returncode}): " + (r.stderr or r.stdout)[-300:])
        one.update(metrics)
        one["video"] = os.path.relpath(cut, self.out)

    def run_steps(self, root, wid, steps, rect, rec):
        for st in steps:
            kind = st[0]
            if kind == "nav":
                self.nav(root, wid, st[1])
            elif kind == "tab":
                self.new_tab(root, wid, st[1])
            elif kind == "text":
                self.front(root, wid)
                self.inp(root, "type", st[1])
            elif kind == "video":
                self.nav(root, wid, self.server.url("video", f"video-{time.time_ns() % 10**9}"))
            elif kind == "wait":
                time.sleep(st[1])
            elif kind == "scroll":
                self.front(root, wid)
                cx, cy = rect["x"] + rect["w"] / 2, rect["y"] + rect["h"] / 2
                self.inp(root, "scroll", round(cx), round(cy), st[1], st[2], st[3])
            elif kind == "keys":
                self.front(root, wid)
                self.inp(root, "key", *st[1:])
            elif kind == "click":
                self.front(root, wid)
                self.inp(root, "click", round(rect["x"] + rect["w"] / 2), round(rect["y"] + rect["h"] / 2))
            elif kind == "repeat":
                for _ in range(st[1]):
                    self.run_steps(root, wid, st[2], rect, rec)
            else:
                raise ValueError(kind)

    def measured(self, root, rec, body, sample_every=3):
        """Runs body() while sampling: procstat over the span (+ memory every few s for the peak), macmon."""
        rec.update(self.span(root, body, sample_every))

    def span(self, root, body, sample_every=3):
        """measured() as a dict: process, peakFootprintMB, power, powerSamples, powerAboveIdleW."""
        rec = {}
        everyone, t_all = system_cpu.snapshot(), time.time()
        a = self.stat(root)
        acc = ProcAccount(a)
        peak = [a["footprint"]]
        stop = threading.Event()

        def sampler():
            while not stop.wait(sample_every):
                try:
                    smp = self.stat(root)
                    acc.add(smp)
                    peak.append(smp["footprint"])
                except (ValueError, KeyError, OSError):
                    pass
        th = threading.Thread(target=sampler, daemon=True)
        mm = Macmon(self.macmon)
        t0 = time.time()
        th.start()
        try:
            body()
        finally:
            stop.set()
            th.join(10)
            b = self.stat(root)
            acc.add(b)
            dt = time.time() - t0
            power, n = mm.stop()
        rec["process"] = acc.delta(dt)
        rec["process"]["app"] = next((p["name"] for p in a["processes"] if p["pid"] == root), None)
        rec["peakFootprintMB"] = round(max(peak + [b["footprint"]]) / 2**20)
        rec["power"] = power
        rec["powerSamples"] = n
        rec["chipW"] = mm.values("all_power")
        rec["cpuW"], rec["gpuW"] = mm.values("cpu_power"), mm.values("gpu_power")
        # every other process on the Mac (WindowServer draws for the browser; an owner's open app only adds noise)
        after, own = system_cpu.snapshot(), {pid for pid, _ in acc.last}
        others = system_cpu.used(everyone, {p: v for p, v in after.items() if p not in own}, time.time() - t_all)
        rec["othersCpuMsPerS"] = {n: ms for n, ms in others.items() if ms >= 0.5}
        if self.baseline_w and power.get("sys_power") is not None:
            rec["powerAboveIdleW"] = round(power["sys_power"] - self.baseline_w, 3)
        return rec

    def run_workflow(self, name, wf, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        rect = self.page_rect(root, wid, gid, rec)
        rec["workflow"] = wf
        self.park_pointer()
        self.measured(root, rec, lambda: self.run_steps(root, wid, WORKFLOWS[wf], rect, rec))
        self.final_frame(wid, rec, f"r{rec['round']}-{name}-{wf}")
        return root

    def run_video(self, name, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        self.page_rect(root, wid, gid, rec)
        self.nav(root, wid, self.server.url("video", gid))
        time.sleep(10)          # the player loads; the measured span is playback only
        self.final_frame(wid, rec, f"r{rec['round']}-{name}-video-start")
        self.measured(root, rec, lambda: time.sleep(self.args.video_seconds))
        self.final_frame(wid, rec, f"r{rec['round']}-{name}-video-end")
        return root

    def run_tabs(self, name, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        self.page_rect(root, wid, gid, rec)
        self.server.state[gid] = "stop"       # the start page (tab 1) stops polling: idle means idle
        time.sleep(0.5)
        t0 = time.time()
        for url in TABS:
            self.new_tab(root, wid, url)
            time.sleep(4)
        rec["openS"] = round(time.time() - t0)
        time.sleep(60)
        rec["footprintAfterSettleMB"] = round(self.stat(root)["footprint"] / 2**20)
        self.measured(root, rec, lambda: time.sleep(self.args.tabs_idle), sample_every=15)
        self.final_frame(wid, rec, f"r{rec['round']}-{name}-tabs")
        return root

    def final_frame(self, wid, rec, tag):
        path = os.path.join(self.out, "frames", tag + ".png")
        if self.shot(wid, path):
            rec.setdefault("frames", []).append(os.path.relpath(path, self.out))

    # -- Ardia-comparable rows: helpers ------------------------------------------------------------------------
    @property
    def screen_pt(self):
        return (self.capture_size[0] / self.scale, self.capture_size[1] / self.scale)

    def wait_beacon(self, key, timeout):
        end = time.time() + timeout
        while time.time() < end:
            b = self.server.beacons.get(key)
            if b:
                return b
            time.sleep(0.05)
        return None

    def shown_count(self, gid):
        return sum(1 for k in list(self.server.beacons) if k.startswith(f"{gid}-shown-"))

    def probe_switch_keys(self, name, root, wid, g1, g2, rec):
        """(key that shows page g1, key that shows page g2), found by pressing PROBE_KEYS while g2 is shown. Untimed.
        Raises when no key shows one of them: a wrong key must never be timed."""
        given = self.switch_keys.get(name) or SWITCH_KEYS.get(name)
        if given:
            for want, key in ((g1, given[0]), (g2, given[1])):      # one press each: a wrong key must never be repeated
                before = self.shown_count(want)
                self.front(root, wid)
                self.inp(root, "key", key)
                end = time.time() + 3
                while self.shown_count(want) == before:
                    if time.time() > end:
                        raise RuntimeError(f"{key} does not show {want}")
                    time.sleep(0.05)
                time.sleep(1.0)
            rec["switchKeys"] = list(given)
            return given
        found = {}
        probe = PROBE_KEYS_FOR.get(name, PROBE_KEYS)
        for want in (g1, g2):
            for key in probe * 2:       # twice: Firefox and Zen ignored a key sent right after the switch before it
                if key in found.values():
                    continue
                before = self.shown_count(want)
                self.front(root, wid)
                self.inp(root, "key", key)
                end = time.time() + 1.2
                while time.time() < end and self.shown_count(want) == before:
                    time.sleep(0.05)
                if self.shown_count(want) > before:
                    found[want] = key
                    time.sleep(1.0)
                    break
            else:
                raise RuntimeError(f"no key of {probe} shows {want}")
        rec["switchKeys"], rec["switchKeysProbed"] = [found[g1], found[g2]], True
        time.sleep(0.6)
        return found[g1], found[g2]

    @staticmethod
    def sleep_until(t):
        while time.time() < t:
            time.sleep(min(1.0, max(0.0, t - time.time())))

    def flash(self, gid, region):
        """Turns the page `gid` black for 300 ms (its rAF time is reported): the recording's clock check."""
        fid = f"flash{time.time_ns() % 10**7}"
        self.server.state[gid] = fid
        return {"key": f"{gid}-{fid}", "setAt": time.time(), "region": region}

    def browser_windows(self, root, exclude=()):
        return [w for w in self.windows() if w["pid"] == root and w["layer"] == 0 and w.get("alpha", 1) > 0
                and w["w"] >= MIN_WINDOW_PT and w["h"] >= 200 and w["id"] not in exclude]

    def sample(self, rec, tag, row, body):
        """One timing sample in its own screen recording (the whole main screen, --timing-fps). body(item) does the
        action and fills the item analyse_frames reads; the recording is analysed after the browser has quit (no
        decoding while a browser is measured). A failure is recorded against `row` and the run goes on."""
        path = os.path.join(self.out, "videos", tag + ".mp4")
        recd = ScreenRecorder(self.screen_index, (0, 0, *self.capture_size), path, fps=self.args.timing_fps,
                              out_w=TIMING_REC_W)
        item = {"video": path, "start": recd.start_time(), "screenPt": self.screen_pt}
        try:
            if item["start"] is None:
                raise RuntimeError("the screen recording did not start")
            time.sleep(0.3)
            body(item)
        except NotMeasurable as e:
            rec.setdefault("timings", []).append({"row": row, "i": item.get("i"), "ms": None, "note": str(e)})
            item.pop("tAct", None)
        except Exception as e:      # noqa: BLE001 — one sample's trouble is recorded; the run goes on
            rec.setdefault("timings", []).append({"row": row, "i": item.get("i"), "ms": None, "error": repr(e)[:200]})
            item.pop("tAct", None)
        finally:
            text = recd.stop()
            item["start"] = item["start"] or parse_ffmpeg_start(text)
            try:
                os.remove(recd.log_path)
            except OSError:
                pass
            if item.get("tAct") is not None and item["start"] and os.path.exists(path):
                self.pending.append(item)
            elif os.path.exists(path) and not self.args.keep_timing_videos:
                os.remove(path)

    def analyse_pending(self, rec):
        """Decodes and reads the run's timing recordings (after the browser quit)."""
        timings = rec.setdefault("timings", [])
        beacons = dict(self.server.beacons)
        for item in self.pending:
            try:
                timings.extend(analyse_frames(decode_frames(item["video"]), item, beacons))
            except Exception as e:      # noqa: BLE001
                timings.append({"row": item.get("rows", {}).get("paint"), "i": item.get("i"), "ms": None,
                                "error": f"analysis: {e!r}"[:200]})
            if self.args.keep_timing_videos:
                rec.setdefault("timingVideos", []).append(os.path.relpath(item["video"], self.out))
            else:
                try:
                    os.remove(item["video"])
                except OSError:
                    pass
        self.pending = []
        by_row = {}
        for t in timings:
            if timing_ok(t):
                by_row.setdefault(t["row"], []).append(t["ms"])
        log("      timings (median ms): " + ", ".join(f"{k} {statistics.median(v):g} (n={len(v)})"
                                                     for k, v in by_row.items()))

    def instances_running(self, name):
        """Pids of this browser already running before a cold launch (an owner's own instance): not cold then."""
        if name == "safari":
            return sorted(bb.safari_pids())
        if name == "aere":
            match = self.aere_match()
        else:
            exe = bb.gecko_exe(name) if name in bb.GECKO else bb.app_exe(bb.APPS[name])
            match = lambda c: c == exe      # noqa: E731
        return [p for p, c in bb.ps() if match(c)]

    def prep_profile(self, name):
        """A throwaway profile for a Chromium or Gecko browser (Zen, Firefox), as browserbench.Session.launch makes it."""
        profile = self.profile_dir(name)
        if self.profile_template(name):
            bb.copy_profile_template(self.profile_template(name), profile)
        else:
            shutil.rmtree(profile, ignore_errors=True)
            os.makedirs(profile)
        if name == "dia" and self.profile_template(name):
            bb.seed_dia_instance(self.profile_template(name), profile)
        if name == "ardia":
            bb.seed_ardia(profile)
        return profile

    @staticmethod
    def chromium_data(name, profile):
        return ["--data-dir", profile, "--no-onboarding"] if name == "ardia" else [f"--user-data-dir={profile}"]

    def open_new(self, name, exe, open_args, needle):
        before = {p for p, c in bb.ps() if c == exe}
        self.last_open_at = time.time()
        subprocess.run(["open", "-n", "-a", bb.APPS[name], *open_args], check=True)
        pid = self.wait_new_pid(lambda c: c == exe, before, needle)
        self.started.append(pid)
        return pid

    def launch_link(self, name, url, rec):
        """`open -a <app> <url>` with the browser not running: the URL comes through LaunchServices, as a link
        clicked in another app does (not in argv). Fresh profile; Safari in a normal window (its owner's profile)."""
        self.cur_name = name
        if name in ("safari", "aere"):          # browserbench's own launch already hands the URL to `open`
            keep = self.safari_private
            self.safari_private = False
            try:
                return self.launch(name, url, rec)
            finally:
                self.safari_private = keep
        profile = self.prep_profile(name)
        f = self.frame
        if name in bb.CHROMIUM:
            return self.open_new(name, bb.app_exe(bb.APPS[name]), [*bb.urls(url), "--args", *self.chromium_data(name, profile),
                                 "--no-first-run", "--no-default-browser-check", "--disable-sync",
                                 f"--window-position={f['x']},{f['y']}", f"--window-size={f['w']},{f['h']}"], profile)
        if name in bb.GECKO:
            # Zen: the routing file sends the link to the main window; Firefox opens it in its first window
            bb.write_gecko_profile(name, profile, "about:blank", f)
            return self.open_new(name, bb.gecko_exe(name), [*bb.urls(url), "--args", "-profile", profile, "-new-instance"], profile)
        raise ValueError(name)

    def launch_restore(self, name, rec):
        """Relaunch with no URL on the profile the last run left (its one tab on the marker page)."""
        profile = self.profile_dir(name)
        if name == "aere":
            match = self.aere_match()
            before = {p for p, c in bb.ps() if match(c)}
            seen = ["-aere.install.celebrated", "YES"] if getattr(self.args, "aere_release", False) else []
            self.last_open_at = time.time()
            subprocess.run(["open", "-n", "-a", self.args.aere_app, "--args", "--skip-onboarding",
                            "--external-links-as-tabs", *seen, *self.args.aere_arg], check=True)
            pid = self.wait_new_pid(match, before, bb.AERE_NEEDLE)
            self.started.append(pid)
            return pid
        if name in bb.CHROMIUM:
            # no --window-size / --window-position: the restored window keeps the frame it was quit with
            return self.open_new(name, bb.app_exe(bb.APPS[name]), ["--args", *self.chromium_data(name, profile),
                                 "--no-first-run", "--no-default-browser-check", "--disable-sync",
                                 *RESTORE_ARGS.get(name, [])], profile)
        if name in bb.GECKO:
            with open(os.path.join(profile, "user.js"), "a") as fh:     # a later user_pref wins: restore the session
                fh.write('user_pref("browser.startup.page", 3);\n')
            return self.open_new(name, bb.gecko_exe(name), ["--args", "-profile", profile, "-new-instance"], profile)
        raise ValueError(name)

    def quit_keep(self, name, root):
        """Quits through the app's own Quit menu item (the session is saved as on a person's ⌘Q); the profile and
        Aere's storage stay for the restore launch. SIGTERM only when the app is still up after 25 s."""
        how = "menu"
        self.bb("quit", root)
        end = time.time() + 25
        while time.time() < end and bb.alive(root):
            time.sleep(0.25)
        if bb.alive(root) and root in self.started:
            how = "sigterm"
            self.terminate([root], wait=10)
        if root in self.started:
            self.started.remove(root)
        time.sleep(3)       # helpers end after the app
        return how

    def cold_launch(self, name, kind, gid, url, rec, our_windows):
        """One recorded cold launch (kind link / restore) of a marker page `gid`. Returns the browser's pid."""
        one = {"kind": kind}
        rec.setdefault("launches", []).append(one)
        others = self.instances_running(name)
        base = {"launch": kind}
        if others:
            one["alreadyRunning"] = base["alreadyRunning"] = others[:5]
        self.server.beacons.pop(f"{gid}-fcp", None)
        self.server.state[gid] = "wait"
        wait = 30 if kind == "link" else self.args.restore_wait
        root = None

        def body(item):
            nonlocal root
            item.update(target="green", i=len(rec["launches"]) - 1, fcpKey=f"{gid}-fcp", base=base,
                        rows={"paint": f"launch-{kind}", "window": "launch-window", "fcp": f"launch-{kind}-fcp"})
            if kind == "restore":
                item["nullNote"] = f"the restored tab did not paint within {wait} s"
            time.sleep(0.5)
            self.last_open_at = None
            root = self.launch_link(name, url, rec) if kind == "link" else self.launch_restore(name, rec)
            if self.last_open_at is None:
                raise RuntimeError("the launch recorded no `open` time")
            item["tAct"] = self.last_open_at
            b = self.wait_beacon(f"{gid}-fcp", wait)
            one["painted"] = bool(b)
            if b:
                one["viewport"] = f'{b.get("w")}x{b.get("h")}@{b.get("dpr")}x'
                rec.setdefault("ua", b.get("ua"))
            time.sleep(1.5)
            ws = self.browser_windows(root)
            if ws:
                win = max(ws, key=lambda w: w["w"] * w["h"])
                our_windows.add(win["id"])
                one["window"] = item["windowRegion"] = {k: win[k] for k in "xywh"}
            if b:
                item["flash"] = self.flash(gid, one.get("window"))
                time.sleep(1.0)
        self.sample(rec, f"r{rec['round']}-{name}-launch-{kind}", f"launch-{kind}", body)
        if root is None:
            raise RuntimeError(f"the {kind} launch did not start: " + str((rec.get("timings") or [{}])[-1].get("error")))
        return root

    def load_first_page(self, root, gid, rec, long=False):
        """The start page (tab 1) goes to local content page 1 (it stops polling as it leaves); returns its load time."""
        self.server.state[gid] = "go:" + self.server.page_url(gid, 1, long)
        if not self.wait_beacon(f"{gid}-p1-fcp", 20):
            raise RuntimeError("local page 1 did not load")
        rec["pages"] = "local /page: 60 boxes, %d paragraphs, a 1 s timer; one URL per tab" % (
            LONG_PARAS if long else CONTENT_PARAS)
        return time.time()

    def open_pages(self, root, wid, gid, ns, rec):
        """Local content pages n in ns, one new tab each (⌘T, URL, Return), 1 s apart; returns the last load's time."""
        for n in ns:
            self.new_tab(root, wid, self.server.page_url(gid, n))
            if not self.wait_beacon(f"{gid}-p{n}-fcp", 10):
                rec.setdefault("pagesNotReported", []).append(n)
            time.sleep(1.0)
        return time.time()

    def mem_sample(self, root, wid):
        s = self.stat(root)
        top = sorted(s["processes"], key=lambda p: -p.get("footprint", 0))[:12]
        return {"footprintMB": round(s["footprint"] / 2**20), "processes": s["count"],
                "webContent": s.get("webContent"), "front": self.front_state(wid)[0],
                "top": [[p["name"], round(p.get("footprint", 0) / 2**20)] for p in top],
                "at": time.strftime("%H:%M:%S")}

    # -- Ardia-comparable rows: suites -------------------------------------------------------------------------
    def run_launch(self, name, rec, our_windows):
        if name == "safari" and bb.safari_pids():
            raise RuntimeError("Safari is already running: not a cold start")
        self.seq += 1
        gid = f"ll-{name}-{os.getpid()}-{time.time_ns() % 10**9}"
        root = self.cold_launch(name, "link", gid, self.server.color_url(gid, "green", True), rec, our_windows)
        if name in RESTORE_UNSUPPORTED:
            rec.setdefault("timings", []).append({"row": "launch-restore", "ms": None,
                                                  "note": RESTORE_UNSUPPORTED[name]})
            return root
        self.quit(name, root, our_windows)
        time.sleep(3)
        # restore: a fresh launch through the bb-go page (common viewport, front window), its one tab sent to the
        # marker page, the app's own Quit, then a launch with no URL
        root, wid, sgid = self.start(name, rec, our_windows)
        rgid = f"lr-{name}-{os.getpid()}-{time.time_ns() % 10**9}"
        self.server.state[sgid] = "go:" + self.server.color_url(rgid, "green", True)
        if not self.wait_beacon(f"{rgid}-fcp", 20):
            raise RuntimeError("the marker page did not load before the quit")
        time.sleep(5)        # session files are written on a timer (Chromium: 2.5 s)
        rec["seedQuit"] = self.quit_keep(name, root)
        time.sleep(2)
        return self.cold_launch(name, "restore", rgid, None, rec, our_windows)

    def run_tabops(self, name, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        rect = self.page_rect(root, wid, gid, rec)
        tag = f"r{rec['round']}-{name}"
        g1, g2 = f"{gid}-t1", f"{gid}-t2"
        self.server.state[gid] = "go:" + self.server.color_url(g1, "orange", True)
        if not self.wait_beacon(f"{g1}-fcp", 15):
            raise RuntimeError("tab 1's marker page did not load")
        time.sleep(1.5)
        self.park_pointer()

        # new tab: ⌘T, the URL, Return -> blue in the page area; the new tab closed again (⌘W)
        for i in range(self.args.tabops_n):
            gi = f"{gid}-n{i}"

            def newtab(item, gi=gi, i=i):
                item.update(rows={"paint": "newtab", "ui": "newtab-ui", "fcp": "newtab-fcp"}, target="blue",
                            before="orange", paintRegion=rect, i=i, fcpKey=f"{gi}-fcp")
                item["flash"] = self.flash(g1, rect)
                time.sleep(1.0)
                self.front(root, wid)
                item["tUi"] = self.inp(root, "key", "cmd+t")["postedAt"]
                time.sleep(0.8)
                self.inp(root, "type", self.server.color_url(gi, "blue", False))
                time.sleep(0.4)
                item["tAct"] = self.inp(root, "key", "return")["postedAt"]
                time.sleep(1.5)
            self.sample(rec, f"{tag}-newtab{i}", "newtab", newtab)
            self.front(root, wid)
            self.inp(root, "key", "cmd+w")
            time.sleep(1.0)

        # tab switch: tab 1 orange, tab 2 green, alternate
        self.new_tab(root, wid, self.server.color_url(g2, "green", True))
        if not self.wait_beacon(f"{g2}-fcp", 15):
            raise RuntimeError("tab 2's marker page did not load")
        time.sleep(1.5)
        keys = self.probe_switch_keys(name, root, wid, g1, g2, rec)
        shown = g2
        for i in range(self.args.switch_n):
            to = 0 if i % 2 == 0 else 1
            tg, colour = (g1, "orange") if to == 0 else (g2, "green")

            def switch(item, tg=tg, colour=colour, to=to, i=i, shown=shown):
                item.update(rows={"paint": "switch", "page": "switch-page"}, target=colour, paintRegion=rect, i=i,
                            shownPrefix=f"{tg}-shown-")
                item["flash"] = self.flash(shown, rect)
                time.sleep(1.0)
                self.front(root, wid)
                item["tAct"] = self.inp(root, "key", keys[to])["postedAt"]
                time.sleep(1.0)
            self.sample(rec, f"{tag}-switch{i}", "switch", switch)
            shown = tg
        self.front(root, wid)
        if shown != g2:
            self.inp(root, "key", keys[1])
            time.sleep(0.6)
        if name in SHARED_TABS:                 # tab 2 stays (see below); tab 1 is shown
            self.inp(root, "key", keys[0])
        else:
            self.inp(root, "key", "cmd+w")      # tab 2 closes; tab 1 (orange) is shown again
        time.sleep(1.0)

        # new window: ⌘N, ⌘L, the URL, Return -> violet in the new window; the window closed again (its close button)
        key = NEW_WINDOW_KEYS.get("safari-private" if name == "safari" and self.safari_private else name, "cmd+n")
        rec["newWindowKey"] = key
        for i in range(self.args.tabops_n):
            gi = f"{gid}-w{i}"
            opened = {}

            def newwindow(item, gi=gi, i=i, opened=opened):
                item.update(rows={"paint": "newwindow", "ui": "newwindow-ui"}, target="violet", i=i)
                before = {w["id"] for w in self.windows() if w["pid"] == root}
                item["flash"] = self.flash(g1, rect)
                time.sleep(1.0)
                self.front(root, wid)
                item["tUi"] = self.inp(root, "key", key)["postedAt"]
                time.sleep(1.2)
                ws = self.browser_windows(root, exclude=before)
                if not ws:      # nothing is typed then: the main window's page stays as it is
                    raise NotMeasurable(f"{key} opened no new window")
                nw = max(ws, key=lambda w: w["w"] * w["h"])
                opened["w"] = nw
                our_windows.add(nw["id"])
                item["windowRegion"] = item["paintRegion"] = {k: nw[k] for k in "xywh"}
                self.inp(root, "key", "cmd+t" if name in SHARED_TABS else "cmd+l")
                time.sleep(0.8 if name in SHARED_TABS else 0.4)
                self.inp(root, "type", self.server.color_url(gi, "violet", False))
                time.sleep(0.4)
                item["tAct"] = self.inp(root, "key", "return")["postedAt"]
                time.sleep(1.5)
            self.sample(rec, f"{tag}-newwindow{i}", "newwindow", newwindow)
            nw = self.window_by_id(opened["w"]["id"]) if opened.get("w") else None
            if nw and name in SHARED_TABS and self.wait_beacon(f"{gi}-fcp", 3):
                self.front(root, nw["id"])      # only the violet tab, and only once it is known to have loaded
                self.inp(root, "key", "cmd+w")
                time.sleep(0.8)
                nw = self.window_by_id(nw["id"])
            if nw and self.frame_is_unique(nw):
                self.bb("close", root, f'frame:{nw["x"]},{nw["y"]},{nw["w"]},{nw["h"]}')
                time.sleep(1.0)
            self.front(root, wid)
            if name in SHARED_TABS:
                # Aere (beta 44) leaves the first window's page blank once the second one closes, so the clock flash of
                # the next try would not be seen: tab 2 and back to tab 1 brings the page back. Untimed.
                for k in (keys[1], keys[0]):
                    self.inp(root, "key", k)
                    time.sleep(0.8)
        return root

    def run_memory(self, name, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        t = self.load_first_page(root, gid, rec)
        self.park_pointer()
        mem = rec["memory"] = {}
        self.sleep_until(t + 30)
        mem["1"] = self.mem_sample(root, wid)
        t = self.open_pages(root, wid, gid, range(2, 11), rec)
        self.park_pointer()
        self.sleep_until(t + 10)
        mem["10"] = self.mem_sample(root, wid)
        t = self.open_pages(root, wid, gid, range(11, 21), rec)
        self.park_pointer()
        self.sleep_until(t + 15)
        mem["20"] = self.mem_sample(root, wid)
        self.front(root, wid)
        for _ in range(19):                     # the active tab is the last one opened: back to tab 1
            self.inp(root, "key", "cmd+w")
            time.sleep(0.5)
        if not self.window_by_id(wid):
            raise RuntimeError("the window closed with the tabs")
        t = time.time()
        self.park_pointer()
        self.sleep_until(t + 30)
        mem["closed"] = self.mem_sample(root, wid)
        return root

    def run_linktabs(self, name, rec, our_windows):
        """Memory with 1 / 10 / 20 local pages and idle CPU at 1 / 20, without one key press or click: for a Mac where a
        permission prompt is on screen. Each count is a fresh launch handed all its links at once (`open -a <app> u1 u2
        ...`, as from another app), so the background tabs have loaded but were never shown. Safari: its private window
        instead, tabs opened through accessibility (each is shown once). Not comparable to the `memory` / `idle` rows."""
        mem, idle, served = rec.setdefault("memory", {}), rec.setdefault("idle", {}), rec.setdefault("pagesServed", {})
        settle = {1: 30, 10: 30, 20: 30}

        def loaded(gid, n, wait=40):
            want = {f"{gid}-p{i}" for i in range(1, n + 1)}
            end = time.time() + wait
            while time.time() < end and not want <= self.server.pages_served:
                time.sleep(0.5)
            served[str(n)] = len(want & self.server.pages_served)
            if served[str(n)] < n:
                rec.setdefault("pagesNotReported", []).append(f"{n - served[str(n)]} of {n} never loaded")
            return time.time()

        def measure(root, wid, n, t):
            self.park_pointer()
            self.sleep_until(t + settle[n])
            mem[str(n)] = self.mem_sample(root, wid)
            if n != 10:
                idle[str(n)] = {"after30s": self.idle_span(root, wid, self.args.idle_window)}

        if name == "safari":
            root, wid, gid = self.start(name, rec, our_windows)
            measure(root, wid, 1, self.load_first_page(root, gid, rec))
            for upto in (10, 20):
                for n in range(upto - 9 if upto > 10 else 2, upto + 1):
                    self.open_more(name, self.server.page_url(gid, n), root, wid)
                    time.sleep(1.0)
                measure(root, wid, upto, loaded(gid, upto))
            return root
        root = None
        for n in (1, 10, 20):
            if root is not None:
                self.quit(name, root, our_windows)
                time.sleep(3)
            gid = f"lt{n}-{name}-{os.getpid()}-{time.time_ns() % 10**9}"
            root = self.launch_link(name, [self.server.page_url(gid, i) for i in range(1, n + 1)], rec)
            t = loaded(gid, n)
            time.sleep(1)
            ws = self.browser_windows(root)
            if not ws:
                raise RuntimeError("no window")
            rec.setdefault("windowsOpen", {})[str(n)] = len(ws)
            w = max(ws, key=lambda w: w["w"] * w["h"])
            our_windows.add(w["id"])
            f = self.frame
            match = f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}'
            rec.setdefault("windowFrames", []).append(self.bb("setframe", root, match, f["x"], f["y"], f["w"], f["h"]))
            measure(root, w["id"], n, t)
        return root

    def idle_span(self, root, wid, seconds):
        d = self.span(root, lambda: time.sleep(seconds), sample_every=15)
        d["front"] = self.front_state(wid)[0]
        return d

    def run_idle(self, name, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        window, after = self.args.idle_window, self.args.idle_settled_after
        t = self.load_first_page(root, gid, rec)
        self.park_pointer()
        idle = rec["idle"] = {"1": {}, "20": {}}
        idle["1"]["fresh"] = self.idle_span(root, wid, window)
        self.sleep_until(t + after)
        idle["1"]["settled"] = self.idle_span(root, wid, window)
        t = self.open_pages(root, wid, gid, range(2, 21), rec)
        self.park_pointer()
        idle["20"]["fresh"] = self.idle_span(root, wid, window)
        self.sleep_until(t + after)
        idle["20"]["settled"] = self.idle_span(root, wid, window)
        return root

    def phase(self, phases, root, wid, key, body, visible=True):
        """One measured span, after --power-settle seconds of rest, into phases[key]."""
        try:
            if visible:
                self.front(root, wid)
            time.sleep(self.args.power_settle)
            d = self.span(root, body, sample_every=10)
            if visible:
                d["front"] = self.front_state(wid)[0] or self.full_screen(root)
            phases[key] = d
        except Exception as e:      # noqa: BLE001 — one phase's trouble is recorded; the others go on
            phases[key] = {"error": repr(e)[:200]}
        log(f"      {key}: " + json.dumps({k: phases[key].get(k) for k in ("powerAboveIdleW", "error") if k in phases[key]}))

    def second_tab(self, name, root, wid, gid, rec):
        """Opens local page 2 beside page 1; the keys that show each."""
        self.new_tab(root, wid, self.server.page_url(gid, 2))
        if not self.wait_beacon(f"{gid}-p2-fcp", 15):
            rec.setdefault("pagesNotReported", []).append(2)
        return self.probe_switch_keys(name, root, wid, f"{gid}-p1", f"{gid}-p2", rec)

    def run_power(self, name, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        rect = self.page_rect(root, wid, gid, rec)
        P = self.args.power_seconds
        self.load_first_page(root, gid, rec, long=True)
        self.park_pointer()
        time.sleep(20)
        ph = rec["phases"] = {}

        def phase(key, body, visible=True):
            self.phase(ph, root, wid, key, body, visible)

        phase("idle-visible", lambda: time.sleep(P))
        cx, cy = round(rect["x"] + rect["w"] / 2), round(rect["y"] + rect["h"] / 2)

        def scroll():       # 20 px every 20 ms (1000 px/s), the direction flipped every 10 s
            end, d = time.time() + P, 1
            while time.time() < end:
                steps = max(1, min(500, int((end - time.time()) * 50)))
                self.inp(root, "scroll", cx, cy, 20 * d, steps, 20)
                d = -d
        phase("scroll", scroll)
        self.park_pointer()
        keys = self.second_tab(name, root, wid, gid, rec)
        if "error" not in ph["scroll"]:
            ph["scroll"]["scrolledPx"] = (self.wait_beacon(f"{gid}-p1-moved", 2) or {}).get("moved")
            ph["scroll"]["wantedPx"] = 1000 * P

        def press(key, first, second):      # two presses a second, all from one process
            pressed = {}

            def body():
                pressed.update(self.inp(root, "alternate", first, second, 500, P))
                if abs(pressed["seconds"] - P) > 2:
                    raise RuntimeError(f"the keys took {pressed['seconds']:.0f} s, not {P}")
            phase(key, body)
            ph[key]["pressed"] = pressed.get("pressed", 0)

        # Presses at the same pace that no browser acts on (Shift alone), right before and after: what the keys themselves
        # cost this Mac. A tab's own key won't do: Safari's cycles, and Aere selects the tab again.
        press("switch-none", "shift", "shift")
        shown = lambda: self.shown_count(f"{gid}-p1") + self.shown_count(f"{gid}-p2")   # noqa: E731
        before = shown()
        press("switch", keys[0], keys[1])
        ph["switch"]["switches"] = ph["switch"]["pressed"]
        time.sleep(0.5)
        ph["switch"]["switchesSeen"] = shown() - before
        press("switch-none-after", "shift", "shift")
        phase("idle-visible-after", lambda: time.sleep(P))
        if self.args.no_hidden:
            return root
        self.front(root, wid)
        self.inp(root, "key", keys[0])
        time.sleep(1.0)
        # hidden: the window minimized (⌘M, else Window > Minimize), checked off screen before and after
        self.inp(root, "key", "cmd+m")
        time.sleep(2.0)
        via = "cmd+m"
        if self.window_by_id(wid):
            self.bb("menu", root, "Window", "Minimize")
            time.sleep(2.0)
            via = "Window > Minimize"
        if self.window_by_id(wid):
            ph["idle-hidden"] = {"error": "the window could not be minimized"}
        else:
            phase("idle-hidden", lambda: time.sleep(P), visible=False)
            ph["idle-hidden"]["hiddenVia"] = f"minimized ({via})"
            ph["idle-hidden"]["stillHidden"] = self.window_by_id(wid) is None
        return root

    # -- waiting ---------------------------------------------------------------------------------------------
    def over_budget(self):
        return bool(self.args.budget_min) and (time.time() - self.t_start) / 60 > self.args.budget_min

    def wait_while(self, why):
        """Waits as long as why() gives a reason. Ends the session after --max-wait-min of it, or when the time budget is used up."""
        began = time.time()
        while reason := why():
            waited = (time.time() - began) / 60
            if self.over_budget() or (self.args.max_wait_min and waited >= self.args.max_wait_min):
                sys.exit(f"gave up after waiting {waited:.0f} min: {reason}")
            log("waiting: " + reason)
            time.sleep(30)

    def take_quiet(self):
        def held():
            if quiet_is_stale(bb.QUIET):
                log(f"{bb.QUIET} was left by a benchmark that no longer runs: removing it")
                try:
                    os.remove(bb.QUIET)
                except FileNotFoundError:       # someone else was quicker
                    pass
            try:
                fd = os.open(bb.QUIET, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            except FileExistsError:
                return f"{bb.QUIET} exists (another benchmark?)"
            os.write(fd, f"{os.getpid()} realworld\n".encode())
            os.close(fd)
            self.quiet_owned = True
        os.makedirs(os.path.dirname(bb.QUIET), exist_ok=True)
        self.wait_while(held)

    def wait_until_quiet(self):
        began = time.time()

        def busy():
            reasons = bb.busy_reasons()
            if reasons and self.args.max_quiet_wait and (time.time() - began) / 60 >= self.args.max_quiet_wait:
                self.busy_at_start = reasons        # every record says so
                log("still busy after --max-quiet-wait, starting anyway: " + ", ".join(reasons))
                reasons = []
            return ", ".join(reasons + ([] if bb.on_ac_power() else ["on battery"]))
        self.wait_while(busy)

    def run_everyday(self, name, rec, our_windows):
        root, wid, gid = self.start(name, rec, our_windows)
        rect = self.page_rect(root, wid, gid, rec)
        P = self.args.power_seconds
        self.load_first_page(root, gid, rec, long=True)
        self.park_pointer()
        time.sleep(20)
        ph, tag = rec.setdefault("phases", {}), f"r{rec['round']}-{name}"
        self.phase(ph, root, wid, "idle-visible", lambda: time.sleep(P))

        for key, path in (("video-clip", "clip"), ("video-youtube", "tube")):
            player = f"{gid}-{path}"
            self.nav(root, wid, self.server.url(path, player))
            self.park_pointer()
            time.sleep(10)
            self.final_frame(wid, rec, f"{tag}-{key}")
            seen = []       # the player's reports at the span's start and end

            def play():
                seen.append(dict(self.server.beacons.get(f"{player}-player") or {}))
                time.sleep(P)
                seen.append(dict(self.server.beacons.get(f"{player}-player") or {}))
            self.phase(ph, root, wid, key, play)
            if len(seen) == 2:
                ph[key]["playback"] = {"start": seen[0], "end": seen[1]}

        first = f"{gid}-again"      # tab 1 becomes a local page again: the keys are looked up on pages that answer
        self.nav(root, wid, self.server.page_url(first, 1, long=True))
        if not self.wait_beacon(f"{first}-p1-fcp", 15):
            rec.setdefault("pagesNotReported", []).append(1)
        keys = self.second_tab(name, root, wid, first, rec)
        self.phase(ph, root, wid, "mix", lambda: self.read_mix(root, wid, keys, rect, rec, tag))
        for tab, url in ((0, self.server.page_url(gid, 3, long=True)), (1, self.server.page_url(gid, 4, long=True))):
            self.inp(root, "key", keys[tab])
            time.sleep(1.0)
            self.nav(root, wid, url)
            time.sleep(1.0)
        self.park_pointer()
        self.phase(ph, root, wid, "idle-visible-after", lambda: time.sleep(P))
        return root

    def run_playback(self, name, rec, our_windows):
        stats = os.path.join(os.path.abspath(self.out), "video-stats", f"r{rec['round']}-{name}-{time.time_ns()}.jsonl")
        os.makedirs(os.path.dirname(stats), exist_ok=True)
        given = self.args.aere_arg
        # YouTube follows it, and in the dark it lights the page around the video (ambient mode), which has to be drawn too
        self.args.aere_arg = ["-AppleInterfaceStyle", "Light" if self.args.playback_light else "Dark", *given, f"--bench-video-stats={stats}",
                              *["--bench-video-best"] * (not self.args.playback_auto_quality)]
        try:
            root, wid, gid = self.start(name, rec, our_windows)
        finally:
            self.args.aere_arg = given
        rect = self.page_rect(root, wid, gid, rec)
        self.server.state[gid] = "stop"         # the start page stops polling: idle means idle
        self.park_pointer()
        phases = rec["phases"] = {}
        self.phase(phases, root, wid, "idle-visible", lambda: time.sleep(PLAYBACK_IDLE_S))
        for site in self.args.playback.split(","):
            try:
                if self.full_screen(root):      # left there by a site that failed
                    self.inp(root, "key", "escape")
                    time.sleep(3)
                for step in PLAYBACK[site]:
                    if step[0] == "measure":
                        self.measure_playback(root, wid, rec, site, step[1], stats)
                    elif step[0] == "start":
                        now = latest_video(read_stats(stats), video_host(site), time.time())
                        if now["paused"] if now else not self.picture_moves(rect):
                            self.run_steps(root, wid, [step[1]], rect, rec)
                        self.wait_for_ad(stats, video_host(site))
                    else:
                        self.run_steps(root, wid, [step], rect, rec)
            except Exception as e:      # noqa: BLE001 — the other site can still be measured
                log(f"      {site}: {e!r}")
                for _, state in (s for s in PLAYBACK[site] if s[0] == "measure"):
                    phases.setdefault(f"{site} {state}", {"error": repr(e)[:200]})
        return root

    def wait_for_ad(self, stats, host):
        for _ in range(12):
            time.sleep(5)       # the next line is written within that
            if not (latest_video(read_stats(stats), host, time.time()) or {}).get("ad"):
                return

    def measure_playback(self, root, wid, rec, site, state, stats):
        key, full, span = f"{site} {state}", state == "full screen", []
        if full:        # at the top edge it would bring the menu bar down
            self.bb("move", round(self.screen_pt[0]) - 2, round(self.screen_pt[1] / 2))
        else:
            self.park_pointer()

        def play():
            span.append(time.time())
            time.sleep(PLAYBACK_S)
            span.append(time.time())
        self.phase(rec["phases"], root, wid, key, play)
        if not full:
            self.final_frame(wid, rec, f"r{rec['round']}-{key.replace(' ', '-')}")
        if rec["phases"][key].get("error"):
            return
        lines = read_stats(stats)
        video = rec["phases"][key]["video"] = what_played(lines, video_host(site), state, *span)
        if self.full_screen(root) != full:
            video.setdefault("fault", "not in full screen" if full else "still in full screen")
        elif lines is None and site == "youtube" and not self.args.playback_auto_quality:
            video["fault"] = "this build can't choose YouTube's highest quality (compare it with --auto-quality)"
        elif lines is None:     # behind another tab there is no picture to look at: what the video did before that counts
            before = [d.get("video", {}).get("fault") for k, d in rec["phases"].items() if k.startswith(site)]
            if "the picture stood still" in before if state == "other tab" else self.picture_moves() is False:
                video["fault"] = "the picture stood still"

    def picture_moves(self, rect=None):
        """picture_moves() of a two-second look at the screen, outside any measured span. None: it couldn't be recorded."""
        path = os.path.join(self.out, "videos", "look.mp4")
        look = ScreenRecorder(self.screen_index, (0, 0, *self.capture_size), path, out_w=TIMING_REC_W)
        try:
            look.start_time()
            time.sleep(2)
        finally:
            look.stop()
        try:
            fr = decode_frames(path)
            return picture_moves(fr, pt_region(rect, self.screen_pt, fr["w"], fr["h"]))
        except RuntimeError as e:
            log(f"      {e}")
            return None
        finally:
            for used in (path, look.log_path):
                if os.path.exists(used):
                    os.remove(used)

    def read_mix(self, root, wid, keys, rect, rec, tag):
        cx, cy = round(rect["x"] + rect["w"] / 2), round(rect["y"] + rect["h"] / 2)
        part, start, current = self.args.mix_seconds / len(MIX), time.time(), 1      # the second tab is in front
        for i, (tab, url) in enumerate(MIX):
            end = start + (i + 1) * part
            self.front(root, wid)
            if tab != current:
                self.inp(root, "key", keys[tab])
                current = tab
                time.sleep(1.0)
            if url:
                self.nav(root, wid, url)
                time.sleep(5)
            while time.time() + 3 < end:
                step = time.time()
                self.inp(root, "scroll", cx, cy, 60, 5, 40)
                self.sleep_until(step + 3)
            self.final_frame(wid, rec, f"{tag}-mix{i + 1}")
            self.sleep_until(end)

    def launch(self, name, url, rec=None):
        """browserbench's, but only ever a Safari of our own: its windows and tabs are driven and closed. A normal
        window is a new one too (`open <url>` can land in a window Safari has just restored)."""
        if name != "safari":
            return super().launch(name, url, rec)
        if bb.safari_pids():
            raise RuntimeError("Safari is open: somebody is using it")
        if self.safari_private:
            return super().launch(name, url, rec)
        self.safari_is_ours = True
        subprocess.run(["open", "-a", bb.APPS["safari"]], check=True)
        pid = self.wait_new_pid(lambda c: c.endswith("Safari.app/Contents/MacOS/Safari"), set())
        self.started.append(pid)
        time.sleep(self.args.safari_settle)         # as long as the private window waits
        before = {w["id"] for w in self.windows() if w["pid"] == pid}
        res = self.bb("menu", pid, "File", "New Window", "N", 0)
        if "error" in res:
            raise RuntimeError(f"Safari File > New Window: {res['error']}")
        time.sleep(2)
        new = [w for w in self.windows() if w["pid"] == pid and w["layer"] == 0 and w["id"] not in before
               and w["w"] >= MIN_WINDOW_PT and w["h"] >= 200]
        if len(new) != 1 or not self.frame_is_unique(new[0]):
            raise RuntimeError(f"{len(new)} new Safari windows, or two in one place")
        self.safari_set_url(pid, "frame:{x},{y},{w},{h}".format(**new[0]), url)
        return pid

    # -- one run ---------------------------------------------------------------------------------------------
    def run_rw(self, suite, rnd, name, order, extra=None):
        rec = {"suite": suite, "round": rnd, "browser": name, "order": order,
               "startedAt": time.strftime("%Y-%m-%dT%H:%M:%S"), "onAC": bb.on_ac_power()}
        if extra:
            rec.update(extra)
        rec["quietHeld"] = bool(self.quiet_owned and os.path.exists(bb.QUIET))
        self.pending = []
        self.wait_idle(rec)
        self.note_system(rec, "before")
        our_windows, root = set(), None
        started_before = set(self.started)
        self.cur_wid = None
        t0 = time.time()
        try:
            if suite == "coldstart":
                root = self.run_coldstart(name, rec, our_windows)
            elif suite == "loads":
                root = self.run_loads(name, rec, our_windows)
            elif suite == "workflows":
                root = self.run_workflow(name, rec["workflow"], rec, our_windows)
            elif suite == "video":
                root = self.run_video(name, rec, our_windows)
            elif suite == "tabs":
                root = self.run_tabs(name, rec, our_windows)
            elif suite in ("launch", "tabops", "memory", "idle", "power", "linktabs", "everyday", "playback"):
                root = getattr(self, "run_" + suite)(name, rec, our_windows)
        except Exception as e:      # noqa: BLE001 — one browser's trouble mustn't lose the session
            rec["error"] = repr(e)
            log(f"      error: {e!r}")
        except BaseException:       # told to stop: this run isn't kept, so its recordings needn't be decoded
            self.pending = []
            raise
        finally:
            rec["durationS"] = round(time.time() - t0)
            roots = [root] if root is not None else [p for p in self.started if p not in started_before]
            for r in roots:
                try:
                    self.quit(name, r, our_windows)
                except Exception as e:      # noqa: BLE001
                    rec["quitError"] = repr(e)
            if self.pending:            # decoded only now: nothing is analysed while a browser is measured
                try:
                    self.analyse_pending(rec)
                except Exception as e:      # noqa: BLE001
                    rec["analysisError"] = repr(e)[:200]
            self.note_system(rec, "after")
        for key, d in (rec.get("phases") or {}).items():
            d["fault"] = phase_fault(d)         # chip_power.py leaves these out
        rec["validity"] = assess_rw(rec, self.viewport)
        with open(self.runs_path, "a") as f:
            f.write(json.dumps(rec) + "\n")
        log("   " + rec["validity"]["verdict"] + (": " + "; ".join(rec["validity"]["reasons"])
                                                 if rec["validity"]["reasons"] else ""))
        time.sleep(self.args.cooldown)

    def wait_idle(self, rec, want=85.0, cap=180):
        """Waits (at most `cap` s) until the Mac is at least `want` % idle with no browser of ours open: Spotlight,
        backups or updates finishing in the background would otherwise land on one browser's run."""
        t0 = time.time()
        while True:
            idle = bb.system_sample().get("idlePct")
            if idle is None or idle >= want or time.time() - t0 > cap:
                rec["idleBeforeRun"] = idle
                if time.time() - t0 > 5:
                    rec["waitedForIdleS"] = round(time.time() - t0)
                return
            log(f"      waiting for the Mac to settle (idle {idle:.0f} %)")
            time.sleep(15)

    def idle_baseline(self, seconds):
        log(f"idle baseline: {seconds} s with no browser open")
        mm = Macmon(self.macmon)
        time.sleep(seconds)
        power, n = mm.stop()
        self.baseline_w = power.get("sys_power")
        rec = {"suite": "baseline", "seconds": seconds, "power": power, "powerSamples": n,
               "startedAt": time.strftime("%Y-%m-%dT%H:%M:%S")}
        self.note_system(rec, "after")
        with open(self.runs_path, "a") as f:
            f.write(json.dumps(rec) + "\n")
        log(f"   idle power {self.baseline_w} W")

    def run_plan(self, plan, browsers):
        for suite, rnd, order, name in schedule(plan, browsers):
            if name == order[0]:
                log(f"== {suite} round {rnd}: {', '.join(order)}")
            for wf in (WORKFLOWS if suite == "workflows" else [None]):
                what = f"{suite} r{rnd} {name}" + (f" {wf}" if wf else "")
                if self.over_budget():
                    log(f"time budget of {self.args.budget_min:g} min used up: skipping {what}")
                    continue
                self.wait_while(lambda: None if bb.on_ac_power() else "on battery")
                log(f"-> {what}")
                self.run_rw(suite, rnd, name, order, {"workflow": wf} if wf else None)

    def run_all(self):
        self.compile_tools()
        perm = self.bb("perm")
        if not (perm.get("accessibility") and perm.get("screenCapture")):
            sys.exit("this terminal lacks Screen Recording or Accessibility; see --check")
        vm = [os.path.join(VM_DIR, "visualmetrics-portable.py")] if "loads" in self.args.plan else []   # only page loads
        for need in (os.path.join(VENV, "bin", "python3"), *vm, self.macmon):
            if not os.path.exists(need):
                sys.exit(f"missing {need}: run --setup (and brew install macmon)")
        self.find_screen()
        browsers = self.args.browsers.split(",")
        plan = parse_plan(self.args.plan)
        if "aere" in browsers:
            match = self.aere_match()
            self.aere_before = {p for p, c in bb.ps() if match(c)}
        try:
            self.take_quiet()
            log(f"took {bb.QUIET}")
            self.wait_until_quiet()
            self.caffeinate = subprocess.Popen(["caffeinate", "-d", "-i", "-m", "-w", str(os.getpid())])
            self.server = Server()
            if "everyday" in plan:
                make_clip()
            with open(os.path.join(self.out, "session.json"), "w") as f:
                json.dump({"versionsAtStart": self.versions(), "lowPowerMode": low_power_mode(), "frame": self.frame, "viewport": self.viewport,
                           "args": vars(self.args), "screenScale": self.scale, "sites": SITES,
                           "workflows": WORKFLOWS, "video": VIDEO, "tabs": TABS,
                           "timingFps": self.args.timing_fps, "screenPt": self.screen_pt,
                           "localPages": {"marker": "/color (one solid colour, FCP + visibility reports)",
                                          "content": f"/page ({CONTENT_PARAS} paragraphs, 60 boxes, 1 s timer; "
                                                     f"long: {LONG_PARAS} paragraphs)"},
                           "startedAt": time.strftime("%Y-%m-%dT%H:%M:%S")}, f, indent=1)
            if self.args.baseline_seconds:
                self.idle_baseline(self.args.baseline_seconds)
            self.run_plan(plan, browsers)
        finally:
            def step(fn):
                try:
                    fn()
                except BaseException as e:      # noqa: BLE001
                    log(f"cleanup step failed: {e!r}")
            step(lambda: self.terminate([p for p in self.started if bb.alive(p)]))
            if self.aere_before is not None:
                def sweep():
                    left = self.new_matching(self.aere_match(), self.aere_before, bb.AERE_NEEDLE)
                    if left:
                        self.terminate(left)
                step(sweep)
            if self.server:
                step(self.server.stop)
            if self.caffeinate:
                step(self.caffeinate.terminate)
            step(lambda: shutil.rmtree(os.path.join(self.out, "profiles"), ignore_errors=True))
            step(lambda: shutil.rmtree(os.path.join(self.out, "vm-frames"), ignore_errors=True))
            step(lambda: self.end_versions())
            step(self.release_quiet)
            log(f"released {bb.QUIET}")
        if os.path.exists(self.runs_path):
            rows = load(self.runs_path)
            md = summarize(rows)
            with open(os.path.join(self.out, "summary.md"), "w") as f:
                f.write(md + "\n")
            write_rows_json(rows, os.path.join(self.out, "rows.json"))
            print(md)

    def end_versions(self):
        path = os.path.join(self.out, "session.json")
        with open(path) as f:
            d = json.load(f)
        d["versionsAtEnd"] = self.versions()
        d["endedAt"] = time.strftime("%Y-%m-%dT%H:%M:%S")
        with open(path, "w") as f:
            json.dump(d, f, indent=1)

    def check_rw(self):
        ok = self.check() if not self.args.skip_browserbench_check else True
        for tool in ("ffmpeg", "macmon"):
            path = shutil.which(tool) or (self.macmon if tool == "macmon" and os.path.exists(self.macmon) else None)
            print(f"{tool}:", path or "MISSING")
            ok &= bool(path)
        print("visualmetrics:", os.path.exists(os.path.join(VM_DIR, "visualmetrics-portable.py")),
              "| venv:", os.path.exists(os.path.join(VENV, "bin", "python3")))
        try:
            self.find_screen()
            print("screen index:", self.screen_index, "| scale:", self.scale)
        except RuntimeError as e:
            print("screen:", e)
            ok = False
        ls = subprocess.run(["defaults", "read", "com.apple.LaunchServices/com.apple.launchservices.secure",
                             "LSHandlers"], capture_output=True, text=True).stdout
        m = re.search(r'LSHandlerRoleAll = "([^"]+)";\s*LSHandlerURLScheme = https;', ls)
        default = m.group(1) if m else "unknown"
        print("default browser (https):", default)
        if "aere-browser" in default.lower() and getattr(self.args, "aere_release", False):
            print("  -> the published Aere is the default browser: a link opened by any app overnight would start it "
                  "outside the harness. Make Safari the default for the session, or keep every other app quit.")
        for url in [u for _, u, _ in SITES] + TABS + [VIDEO] + [steps[0][1] for steps in PLAYBACK.values()]:
            try:
                req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (Macintosh)"})
                code = urllib.request.urlopen(req, timeout=15).status
            except Exception as e:      # noqa: BLE001
                code = getattr(e, "code", repr(e)[:60])
            print(f"  {code}  {url}")
        return ok


# ---- validity and summary -------------------------------------------------------------------------------------

def assess_rw(rec, viewport):
    reasons = []
    if rec.get("error"):
        reasons.append("error: " + rec["error"][:160])
    if not rec.get("onAC", True):
        reasons.append("on battery")
    vp = rec.get("viewport")
    if vp and not vp.startswith(f'{viewport["w"]}x{viewport["h"]}'):
        reasons.append(f"viewport {vp}")
    for one in rec.get("loads", []):
        if one.get("error"):
            reasons.append(f'{one["site"]} {one["visit"]}: {one["error"][:80]}')
        lag = one.get("syncLagMs")
        if lag is not None and abs(lag) > SYNC_MAX_MS:
            reasons.append(f'{one["site"]} {one["visit"]}: recording clock off by {lag} ms')
        if one.get("clockUnchecked"):
            reasons.append(f'{one["site"]} {one["visit"]}: recording clock unchecked (no flash seen)')
    if rec.get("suite") in ("workflows", "video", "tabs") and not rec.get("error") and not rec.get("powerSamples"):
        reasons.append("no power samples (macmon)")
    if not rec.get("quietHeld", True):
        reasons.append(f"{bb.QUIET} not held")
    if rec.get("analysisError"):
        reasons.append("analysis: " + rec["analysisError"][:120])
    for one in rec.get("launches", []):
        if one.get("alreadyRunning"):
            reasons.append(f'{one["kind"]} launch: already running (pids {one["alreadyRunning"]}): not a cold launch')
    for t in rec.get("timings", []):
        label = str(t.get("row")) + (f' #{t["i"]}' if t.get("i") is not None else "")
        if t.get("error"):
            reasons.append(f"{label}: {t['error'][:100]}")
        elif t.get("ms") is not None and not t.get("pageReported"):
            lag = t.get("syncLagMs")
            if lag is None:
                reasons.append(f"{label}: recording clock unchecked (no flash seen)")
            elif abs(lag) > SYNC_MAX_MS:
                reasons.append(f"{label}: recording clock off by {lag} ms")
    for k, m in (rec.get("memory") or {}).items():
        if not m.get("front", True):
            reasons.append(f"memory {k}: the window was not in front")
    if rec.get("pagesNotReported"):
        reasons.append(f"local pages that never reported their paint: {rec['pagesNotReported']}")
    for k, spans in (rec.get("idle") or {}).items():
        for phase, sp in spans.items():
            if not sp.get("front", True):
                reasons.append(f"idle {k} tab(s) {phase}: the window was not in front")
    for k, d in (rec.get("phases") or {}).items():
        if phase_fault(d):
            reasons.append(f"power {k}: {phase_fault(d)}")
    measured = rec.get("loads") or rec.get("timings") or rec.get("phases") or rec.get("memory") or rec.get("idle")
    verdict = "VALID" if not reasons else ("PARTIAL" if measured and not rec.get("error") else "INVALID")
    return {"verdict": verdict, "reasons": reasons}


def played(phase):
    """Whether the player moved on for at least 80 % of the span; a video that starts over must have been near its end.
    It reports every 5 s."""
    start, end = phase["playback"]["start"], phase["playback"]["end"]
    if start.get("at") is None or end.get("at") is None:
        return False
    moved = end["at"] - start["at"]
    if moved < 0:
        moved += start.get("length") or 0
    return moved >= 0.8 * phase["process"]["seconds"] - 5


def phase_fault(d):
    """Why a power phase doesn't count, or None. Doing less must not look like using less."""
    if d.get("error"):
        return d["error"][:100]
    if not d.get("powerSamples"):
        return "no power samples (macmon)"
    if d.get("front") is False:
        return "the window was not in front"
    if d.get("stillHidden") is False:
        return "the window came back on screen"
    if "switchesSeen" in d and d["switchesSeen"] < 0.9 * d.get("switches", 0):
        return f"{d['switchesSeen']} of {d['switches']} switches seen"
    if "scrolledPx" in d and (d["scrolledPx"] is None or d["scrolledPx"] < 0.5 * d["wantedPx"]):
        return f"scrolled {d['scrolledPx']} of {d['wantedPx']} px"
    if "playback" in d and not played(d):
        return "the video did not play through"
    if (d.get("video") or {}).get("fault"):
        return d["video"]["fault"]
    return None


def read_stats(path):
    """The lines of a --bench-video-stats file; None when the build wrote none (it doesn't know the argument)."""
    if not os.path.exists(path):
        return None
    lines = []
    with open(path) as f:
        for text in f:
            try:
                lines.append(json.loads(text))
            except ValueError:      # the last one, half written
                pass
    return [d for d in lines if isinstance(d, dict)]


def video_host(site):
    return urllib.parse.urlparse(PLAYBACK[site][0][1]).hostname.removeprefix("www.")


def latest_video(lines, host, now):
    """The biggest video of `host` in the newest lines, or None: no build that says it, or nothing within the last two reads."""
    fresh = [d for d in lines or [] if now - 11 <= d.get("time", 0) and ("." + d["host"]).endswith("." + host)]
    return max(fresh, key=lambda d: (d["time"], d["shownWidth"] * d["shownHeight"]), default=None)


def what_played(lines, host, state, begin, end):
    """What the biggest video of `host` did from begin to end, with a `fault` when that wasn't playing in `state`. {}: unknown."""
    if lines is None:
        return {}
    reads = {}
    for d in lines:
        if begin <= d.get("time", 0) <= end and ("." + d["host"]).endswith("." + host):
            reads.setdefault(d["time"], []).append(d)
    seen = [max(reads[t], key=lambda d: d["shownWidth"] * d["shownHeight"]) for t in sorted(reads)]
    if len(seen) < 3:
        return {"fault": "no video in the page"}
    first, last = seen[0], seen[-1]
    again = last["frames"] < first["frames"]        # the player started its count again
    frames, dropped = (last[k] - (0 if again else first[k]) for k in ("frames", "dropped"))
    moved, passed = last["at"] - first["at"], last["time"] - first["time"]
    fault = ("an ad played" if any(d["ad"] for d in seen) else "it was paused" if any(d["paused"] for d in seen)
             else f"it played {moved:.0f} of {passed:.0f} s" if moved < 0.8 * passed
             else "not in full screen" if state == "full screen" and not all(d["fullScreen"] for d in seen)
             else "its tab was in front" if state == "other tab" and any(d["front"] for d in seen)
             else "its tab was not in front" if state != "other tab" and not all(d["front"] for d in seen) else None)
    return {"served": " → ".join(dict.fromkeys(f'{d["codec"] or "unknown codec"} {d["width"]}x{d["height"]}' for d in seen)),
            "shown": f'{last["shownWidth"]}x{last["shownHeight"]}', "hardware": last["hardware"], "muted": last["muted"],
            "screenHz": last.get("screenHz"), "pageHz": last.get("pageHz"), "miniplayer": last["miniplayer"], "frames": frames, "dropped": dropped, **({"fault": fault} if fault else {})}


def load_ok(one):
    """A load that counts: no error, and its recording clock checked and within SYNC_MAX_MS."""
    lag = one.get("syncLagMs")
    return not one.get("error") and lag is not None and abs(lag) <= SYNC_MAX_MS


def load(path):
    with open(path) as f:
        return [json.loads(l) for l in f if l.strip()]


def med(values):
    v = [x for x in values if isinstance(x, (int, float))]
    if not v:
        return "n/a"
    m = statistics.median(v)
    spread = f" ({min(v):g}–{max(v):g})" if len(v) > 1 else ""
    return f"{m:g}{spread}"


def ardia_values(runs):
    """{row id: {browser: [values]}} and {row id: {browser: note}} from the VALID / PARTIAL runs."""
    ids = [rid for rid, *_ in ARDIA_ROWS]
    per_run = {rid for rid, _, _, pr in ARDIA_ROWS if pr}
    vals, notes = {rid: {} for rid in ids}, {rid: {} for rid in ids}

    def add(rid, b, v):
        if rid in vals and isinstance(v, (int, float)):
            vals[rid].setdefault(b, []).append(v)
    for r in runs:
        if r.get("validity", {}).get("verdict") not in ("VALID", "PARTIAL"):
            continue
        b = r["browser"]
        by_row = {}
        for t in r.get("timings", []):
            if t.get("row") not in vals:
                continue
            if timing_ok(t):
                by_row.setdefault(t["row"], []).append(t["ms"])
            elif t.get("ms") is None and t.get("note"):
                notes[t["row"]].setdefault(b, t["note"])
        for rid, vs in by_row.items():
            if rid in per_run:
                add(rid, b, round(statistics.median(vs), 1))
            else:
                for v in vs:
                    add(rid, b, v)
        for k, m in (r.get("memory") or {}).items():
            if m.get("front", True):
                add(f"memory-{k}", b, m.get("footprintMB"))
        for k, spans in (r.get("idle") or {}).items():
            for phase, suffix in (("fresh", ""), ("settled", "-steady")):
                sp = spans.get(phase) or {}
                p = sp.get("process")
                if p and sp.get("front", True):
                    add(f"idle-cpu-{k}{suffix}", b, p.get("cpuPercent"))
                    add(f"idle-wakeups-{k}{suffix}", b,
                        round((p.get("idleWakeupsPerSec") or 0) + (p.get("interruptWakeupsPerSec") or 0), 1))
        spans = dict(r.get("phases") or {})
        if r.get("suite") == "video" and not r.get("error"):
            spans["video"] = r
        for ph, d in spans.items():
            if phase_fault(d):
                continue
            if d.get("powerAboveIdleW") is not None:
                add(f"power-{ph}", b, round(d["powerAboveIdleW"] * 1000))
            if (d.get("process") or {}).get("energyMilliwatts") is not None:
                add(f"energy-{ph}", b, d["process"]["energyMilliwatts"])
    return vals, notes


def ardia_rows(runs, browsers):
    """The rows in bench.json's shape: [{id, label, unit, browsers: {b: {median, min, max, n}}, notes: {b: note}}];
    rows nobody measured are left out."""
    vals, notes = ardia_values(runs)
    out = []
    for rid, label, unit, _ in ARDIA_ROWS:
        cells = {b: stats(vals[rid].get(b, [])) for b in browsers}
        row_notes = {b: notes[rid][b] for b in browsers if b in notes[rid] and not cells[b]}
        if any(cells.values()) or row_notes:
            out.append({"id": rid, "label": label, "unit": unit, "browsers": {b: c for b, c in cells.items() if c},
                        "notes": row_notes})
    return out


def write_rows_json(rows, path):
    """The Ardia-comparable rows as JSON (bench.json's row shape), next to summary.md."""
    runs = [r for r in rows if r.get("suite") != "baseline"]
    browsers = []
    for r in runs:
        if r["browser"] not in browsers:
            browsers.append(r["browser"])
    out = {"written": time.strftime("%Y-%m-%dT%H:%M:%S"), "browsers": browsers,
           "method": "docs/features/benchmark-2026-12-18-plan.md (Ardia-comparable rows)",
           "rows": ardia_rows(runs, browsers)}
    with open(path, "w") as f:
        json.dump(out, f, indent=1)


def summarize(rows):
    lines = ["# Real-world benchmark summary", "",
             "Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; "
             "memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the "
             "recording clock checked (|syncLagMs| <= %d)." % SYNC_MAX_MS, ""]
    base = [r for r in rows if r.get("suite") == "baseline"]
    if base:
        lines += [f"Idle Mac power: {base[0].get('power', {}).get('sys_power')} W", ""]
    runs = [r for r in rows if r.get("suite") != "baseline"]
    browsers = []
    for r in runs:
        if r["browser"] not in browsers:
            browsers.append(r["browser"])
    ok = lambda r: r.get("validity", {}).get("verdict") in ("VALID", "PARTIAL")   # noqa: E731
    cs = [r for r in runs if r["suite"] == "coldstart" and ok(r)]
    if cs:
        lines += ["## Cold start (ms, median and range; lower is better)", "", "| Browser | Cold start |", "| --- | --- |"]
        lines += [f"| {bb.NAMES.get(b, b)} | {med([r.get('coldStartMs') for r in cs if r['browser'] == b])} |"
                  for b in browsers]
        lines.append("")
    loads = [(r["browser"], one) for r in runs if r["suite"] == "loads" and ok(r) for one in r.get("loads", [])
             if load_ok(one)]
    if loads:
        for visit in ("first", "repeat"):
            lines += [f"## Page loads, {visit} visit: Speed Index (ms, median over sites and rounds; lower is better)",
                      "", "| Site | " + " | ".join(bb.NAMES.get(b, b) for b in browsers) + " |",
                      "| --- |" + " --- |" * len(browsers)]
            for key, _, _ in SITES:
                cells = [med([o.get("SpeedIndex") for bn, o in loads if bn == b and o["site"] == key
                              and o["visit"] == visit]) for b in browsers]
                lines.append(f"| {key} | " + " | ".join(cells) + " |")
            cells = [med([o.get("SpeedIndex") for bn, o in loads if bn == b and o["visit"] == visit]) for b in browsers]
            lines += ["| all sites | " + " | ".join(cells) + " |", ""]
    for suite, title in (("workflows", "Workflows"), ("video", "Video playback"), ("tabs", "30 tabs, idle")):
        rs = [r for r in runs if r["suite"] == suite and ok(r)]
        if not rs:
            continue
        groups = sorted({r.get("workflow", suite) for r in rs})
        lines += [f"## {title} (median and range)", "",
                  "| What | Browser | CPU s | Energy J | Power above idle W | Peak memory MB | Wakeups/s |",
                  "| --- | --- | --- | --- | --- | --- | --- |"]
        for g in groups:
            for b in browsers:
                sel = [r for r in rs if r["browser"] == b and r.get("workflow", suite) == g]
                if not sel:
                    continue
                p = [r.get("process", {}) for r in sel]
                lines.append(f"| {g} | {bb.NAMES.get(b, b)} | {med([x.get('cpuSeconds') for x in p])} | "
                             f"{med([x.get('energyJ') for x in p])} | {med([r.get('powerAboveIdleW') for r in sel])} | "
                             f"{med([r.get('peakFootprintMB') for r in sel])} | "
                             f"{med([(x.get('interruptWakeupsPerSec') or 0) + (x.get('idleWakeupsPerSec') or 0) for x in p])} |")
        lines.append("")
    rows_out = ardia_rows(runs, browsers)
    if rows_out:
        lines += ["## Ardia-comparable rows (median (min–max, n); lower is better)", "",
                  "Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle "
                  "and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); "
                  "energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no "
                  "measurement (the note says why).", "",
                  "| Row | " + " | ".join(bb.NAMES.get(b, b) for b in browsers) + " |",
                  "| --- |" + " --- |" * len(browsers)]
        for row in rows_out:
            cells = [fmt_stats(row["browsers"].get(b), row["notes"].get(b)) for b in browsers]
            lines.append(f"| {row['label']} ({row['unit']}) | " + " | ".join(cells) + " |")
        lines.append("")
    bad = [r for r in runs if r.get("validity", {}).get("verdict") != "VALID"]
    if bad:
        lines += ["## Runs not fully valid", ""]
        lines += [f"- {r['suite']} r{r['round']} {r['browser']} {r.get('workflow', '')}: "
                  f"{r['validity']['verdict']}: {'; '.join(r['validity']['reasons'])[:300]}" for r in bad]
    return "\n".join(lines)


# ---- setup ----------------------------------------------------------------------------------------------------

def setup():
    """A private venv with numpy + Pillow and visualmetrics-portable.py from the pinned browsertime release on npm."""
    import hashlib
    os.makedirs(os.path.dirname(VENV), exist_ok=True)
    if not os.path.exists(os.path.join(VENV, "bin", "python3")):
        subprocess.run([sys.executable, "-m", "venv", VENV], check=True)
    subprocess.run([os.path.join(VENV, "bin", "python3"), "-m", "pip", "install", "--quiet", "numpy", "pillow"],
                   check=True)
    os.makedirs(VM_DIR, exist_ok=True)
    tgz = os.path.join(VM_DIR, f"browsertime-{BROWSERTIME_VERSION}.tgz")
    url = f"https://registry.npmjs.org/browsertime/-/browsertime-{BROWSERTIME_VERSION}.tgz"
    urllib.request.urlretrieve(url, tgz)
    sha = hashlib.sha256(open(tgz, "rb").read()).hexdigest()
    with tarfile.open(tgz) as t:
        member = next((m for m in t.getmembers() if m.name.endswith("visualmetrics/visualmetrics-portable.py")), None)
        if member is None:
            sys.exit(f"browsertime {BROWSERTIME_VERSION} has no visualmetrics-portable.py")
        data = t.extractfile(member).read()
    with open(os.path.join(VM_DIR, "visualmetrics-portable.py"), "wb") as f:
        f.write(data)
    info = {"browsertime": BROWSERTIME_VERSION, "tarball": url, "tarballSha256": sha,
            "visualmetricsSha256": hashlib.sha256(data).hexdigest(), "macmon": shutil.which("macmon")}
    with open(os.path.join(VM_DIR, "setup.json"), "w") as f:
        json.dump(info, f, indent=1)
    print(json.dumps(info, indent=1))


# ---- self-test ------------------------------------------------------------------------------------------------

def self_test_ardia_rows(expect):
    """Offline checks of the Ardia-comparable rows: plan, pages, colour matching, onsets on synthetic recordings,
    validity and the summary rows."""
    plan = parse_plan(ARDIA_PLAN)
    expect("ardia plan", plan, {"launch": 5, "tabops": 5, "memory": 5, "idle": 3, "power": 3, "video": 3})
    expect("ardia plan order", [s for s, r, o, n in schedule(plan, ["a"]) if r == 1],
           ["video", "launch", "tabops", "memory", "idle", "power"])
    est = estimate(plan, ["a"] * 6, 360, 300)
    expect("ardia estimate in hours", 8 < est / 60 < 14, True)
    per = suite_minutes(360, 300, idle_window=60, idle_after=120, power_s=60, power_settle=10)
    expect("idle minutes", round(per["idle"], 1), 8.3)
    # pages
    page = content_page("g-p3", 3)
    expect("content page boxes / paragraphs", (page.count('class="b"'), page.count("<p>")), (60, CONTENT_PARAS))
    expect("content page deterministic", page == content_page("g-p3", 3) and page != content_page("g-p4", 4), True)
    expect("long page", content_page("g", 1, True).count("<p>"), LONG_PARAS)
    cp = color_page("ll-x-1", "00c800", True)
    expect("color page", ("#00c800" in cp, "bb-color ll-x-1" in cp, "const id = \"ll-x-1\", poll = true" in cp),
           (True, True, True))
    expect("color page bad colour", "background:#ffffff" in color_page("x", "red;x", False), True)
    # ffmpeg showinfo (ffmpeg 9.1's line)
    si = ("[Parsed_showinfo_1 @ 0x7974c0e1c0] n:   0 pts:      0 pts_time:0       duration:    256 "
          "duration_time:0.0166667 fmt:rgb24 cl:left sar:10/9 s:16x10 i:P iskey:1 type:I checksum:755B7D00\n"
          "[Parsed_showinfo_1 @ 0x7974c0e1c0] n:   1 pts:    256 pts_time:0.0166667 duration:    256 "
          "duration_time:0.0166667 fmt:rgb24 cl:left sar:10/9 s:16x10 i:P iskey:0 type:P checksum:755B7D00\n"
          "[Parsed_showinfo_1 @ 0x7974c0e1c0] color_range:tv color_space:unknown\n")
    expect("showinfo", parse_showinfo(si), (16, 10, [0.0, 0.0166667]))
    # colour matching: a display / P3 shift stays its colour; greys and other colours do not match
    g, o = colour_matcher("green"), colour_matcher("orange")
    expect("match green", (g(0, 200, 0), g(80, 197, 56), g(200, 200, 200), g(0, 64, 255)), (True, True, False, False))
    expect("match orange", (o(240, 140, 40), o(255, 255, 255), o(220, 0, 0)), (True, False, False))
    win = {"x": 200, "y": 100, "w": 400, "h": 300}
    expect("pt region", (pt_region(win, (800, 400), 8, 4), pt_region(win, (800, 400), 8, 4, inset=0.2),
                         pt_region(None, (800, 400), 8, 4)), ((2, 1, 6, 4), (2, 1, 6, 4), None))

    def frame(bg, rects=(), w=16, h=8):
        px = [bg] * (w * h)
        for x0, y0, x1, y1, c in rects:
            for y in range(y0, y1):
                for x in range(x0, x1):
                    px[y * w + x] = c
        return bytes(v for p in px for v in p)
    dark, light, green, black = (40, 40, 40), (225, 225, 225), MARKS["green"], (0, 0, 0)
    ts = [round(0.1 * i, 3) for i in range(31)]

    def launch_at(t, paints=True):
        if t < 0.8:
            return frame(dark)
        c = light if t < 1.2 or not paints else black if 2.1 <= t < 2.4 else green
        return frame(dark, [(4, 2, 12, 8, c)])     # the window: 400 x 300 pt at 200, 100
    fr = {"w": 16, "h": 8, "t": ts, "frames": [launch_at(t) for t in ts]}
    item = {"start": 1000.0, "screenPt": (800, 400), "tAct": 1000.5, "target": "green", "windowRegion": win,
            "flash": {"key": "g-flash1", "setAt": 1002.0, "region": win}, "fcpKey": "g-fcp", "i": 0,
            "rows": {"paint": "launch-link", "window": "launch-window", "fcp": "launch-link-fcp"},
            "base": {"launch": "link"}}
    beacons = {"g-flash1": {"at": 1002067.0}, "g-fcp": {"timeOrigin": 1000600.0, "fcp": 650.0}}
    got = {t["row"]: t for t in analyse_frames(fr, item, beacons)}
    expect("launch paint / window / fcp", (got["launch-link"]["ms"], got["launch-window"]["ms"],
                                           got["launch-link-fcp"]["ms"]), (700.0, 300.0, 750.0))
    expect("launch clock", (got["launch-link"].get("syncLagMs"), got["launch-link"]["launch"]), (33, "link"))
    expect("launch timings ok", [timing_ok(got[r]) for r in ("launch-link", "launch-window", "launch-link-fcp")],
           [True, True, True])
    fr2 = {"w": 16, "h": 8, "t": ts, "frames": [launch_at(t, paints=False) for t in ts]}
    item2 = dict(item, rows={"paint": "launch-restore", "window": "launch-window"}, flash={},
                 nullNote="the restored tab did not paint within 20 s")
    got2 = {t["row"]: t for t in analyse_frames(fr2, item2, {})}
    expect("restore never painted: a note, no error", (got2["launch-restore"]["ms"], got2["launch-restore"].get("note"),
                                                       got2["launch-restore"].get("error")),
           (None, "the restored tab did not paint within 20 s", None))
    expect("restore window, clock unchecked", (got2["launch-window"]["ms"], got2["launch-window"].get("clockUnchecked"),
                                               timing_ok(got2["launch-window"])), (300.0, True, False))
    # new tab: orange start page, its black flash at 0.3 s, ⌘T at 1.0 (a white new-tab page from 1.1), Return at
    # 2.0, blue from 2.2
    full = {"x": 0, "y": 0, "w": 800, "h": 400}

    def newtab_at(t):
        c = black if 0.3 <= t < 0.6 else MARKS["orange"] if t < 1.1 else (255, 255, 255) if t < 2.2 else MARKS["blue"]
        return frame(c)
    fr3 = {"w": 16, "h": 8, "t": ts, "frames": [newtab_at(t) for t in ts]}
    item3 = {"start": 1000.0, "screenPt": (800, 400), "tUi": 1001.0, "tAct": 1002.0, "target": "blue",
             "before": "orange", "paintRegion": full, "flash": {"key": "t1-flash2", "setAt": 1000.2, "region": full},
             "rows": {"paint": "newtab", "ui": "newtab-ui"}, "i": 3}
    got3 = {t["row"]: t for t in analyse_frames(fr3, item3, {"t1-flash2": {"at": 1000284.0}})}
    expect("new tab paint / ui / clock", (got3["newtab"]["ms"], got3["newtab-ui"]["ms"], got3["newtab"]["syncLagMs"],
                                          got3["newtab"]["i"]), (200.0, 100.0, 16, 3))
    # a fade from orange to green, 1.0 s to 2.0 s after the action at 0.95: seen partway, full at its end
    def fade_at(t):
        k = min(1.0, max(0.0, t - 1.0))
        return frame(tuple(round(a + (b - a) * k) for a, b in zip(MARKS["orange"], MARKS["green"])))
    fr5 = {"w": 16, "h": 8, "t": ts, "frames": [fade_at(t) for t in ts]}
    got5 = analyse_frames(fr5, dict(item3, target="green", tUi=None, tAct=1000.95, flash={}, rows={"paint": "switch"}), {})[0]
    expect("fade: seen, then full", (400 < got5["ms"] < 800, got5["fullMs"]), (True, 1050.0))
    # a switch whose target colour was already showing: an error, not a time
    item4 = dict(item3, target="orange", tAct=1000.8, rows={"paint": "switch"})
    expect("switch already on screen", analyse_frames(fr3, item4, {})[0].get("error"),
           "orange already on screen before the action")
    # fall / rise helpers on their own
    expect("rise", rise_onset([(0, 0), (0.1, 0), (0.2, 0.4), (0.3, 0.9)], 0.05), (0.3, 0.9, None))
    expect("rise never", rise_onset([(0, 0), (0.1, 0.1)], 0.05)[2], "never seen")
    expect("fall", fall_onset([(0, 1), (0.1, 1), (0.2, 0.9), (0.3, 0.2)], 0.15), (0.3, None))
    # validity and the summary rows
    v = assess_rw({"suite": "tabops", "viewport": "1160x850@2x", "timings": [
        {"row": "switch", "i": 0, "ms": 20, "syncLagMs": 250}, {"row": "switch", "i": 1, "ms": 22, "syncLagMs": 8}]},
        {"w": 1160, "h": 850})
    expect("timing sync gate", (v["verdict"], len(v["reasons"])), ("PARTIAL", 1))
    v = assess_rw({"suite": "launch", "launches": [{"kind": "link", "alreadyRunning": [12]}], "quietHeld": False,
                   "timings": [{"row": "launch-restore", "ms": None, "note": "n/a"}]}, {"w": 1160, "h": 850})
    expect("launch gates (warm, QUIET), a note is no reason", (v["verdict"], len(v["reasons"])), ("PARTIAL", 2))
    v = assess_rw({"suite": "power", "phases": {"idle-hidden": {"powerSamples": 60, "stillHidden": False},
                                                "scroll": {"powerSamples": 60, "front": True}}}, {"w": 1160, "h": 850})
    expect("power gate", v["reasons"], ["power idle-hidden: the window came back on screen"])
    ok = {"verdict": "VALID"}

    def sw(ms):
        return {"row": "switch", "ms": ms, "syncLagMs": 5}
    span = {"process": {"cpuPercent": 0.2, "idleWakeupsPerSec": 4.0, "interruptWakeupsPerSec": 2.5}, "front": True}
    rows = [{"suite": "baseline", "power": {"sys_power": 1.5}},
            {"suite": "tabops", "round": 1, "browser": "aere", "validity": ok, "timings": [sw(10), sw(12), sw(14),
                                                                                          dict(sw(9), syncLagMs=None)]},
            {"suite": "tabops", "round": 2, "browser": "aere", "validity": ok, "timings": [sw(20)]},
            {"suite": "launch", "round": 1, "browser": "safari", "validity": ok,
             "timings": [{"row": "launch-link", "ms": 900.0, "syncLagMs": 20},
                         {"row": "launch-restore", "ms": None, "note": RESTORE_UNSUPPORTED["safari"]}]},
            {"suite": "memory", "round": 1, "browser": "aere", "validity": ok,
             "memory": {"1": {"footprintMB": 300, "front": True}, "20": {"footprintMB": 900, "front": False}}},
            {"suite": "idle", "round": 1, "browser": "aere", "validity": ok, "idle": {"1": {"fresh": span}}},
            {"suite": "power", "round": 1, "browser": "aere", "validity": ok,
             "phases": {"scroll": {"powerSamples": 60, "powerAboveIdleW": 0.1234, "front": True,
                                   "process": {"energyMilliwatts": 55.5}}}},
            {"suite": "video", "round": 1, "browser": "aere", "validity": ok, "powerSamples": 300,
             "powerAboveIdleW": 0.5, "process": {"energyMilliwatts": 80.0}}]
    out = {r["id"]: r for r in ardia_rows(rows[1:], ["aere", "safari"])}
    expect("switch row: per-run medians", out["switch"]["browsers"]["aere"], {"median": 16.0, "min": 12.0,
                                                                             "max": 20.0, "n": 2})
    expect("restore row: Safari's note", (out["launch-restore"]["browsers"], "owner" in
                                          out["launch-restore"]["notes"]["safari"]), ({}, True))
    expect("memory rows", (out["memory-1"]["browsers"]["aere"]["median"], "memory-20" in out), (300, False))
    expect("idle rows", (out["idle-cpu-1"]["browsers"]["aere"]["median"],
                         out["idle-wakeups-1"]["browsers"]["aere"]["median"]), (0.2, 6.5))
    expect("power rows", (out["power-scroll"]["browsers"]["aere"]["median"],
                          out["energy-scroll"]["browsers"]["aere"]["median"],
                          out["power-video"]["browsers"]["aere"]["median"]), (123, 55.5, 500))
    md = summarize(rows)
    expect("summary row", "| Tab switch → shown (ms) | 16 (12–20, n=2) | – |" in md, True)
    expect("summary note", "| – (Safari runs on the owner's own profile" in md, True)
    expect("fmt", (fmt_stats(stats([54, 50, 60])), fmt_stats(None)), ("54 (50–60, n=3)", "–"))


def self_test_playback(expect):
    line = {"host": "www.youtube.com", "codec": "vp09.00.51.08", "width": 1920, "height": 1080, "shownWidth": 1400, "shownHeight": 788,
            "hardware": True, "screenHz": 120, "pageHz": 60, "paused": False, "muted": False, "ad": False, "front": True, "fullScreen": False, "miniplayer": False}

    def lines(**other):
        return [dict(line, time=100 + 5 * i, at=7 + 5 * i, frames=600 + 300 * i, dropped=i, **other) for i in range(9)]

    def fault(got, state="window"):
        return what_played(got, "youtube.com", state, 100, 145).get("fault")
    good = what_played(lines(), "youtube.com", "window", 100, 145)
    expect("what played", good, {"served": "vp09.00.51.08 1920x1080", "shown": "1400x788", "hardware": True, "muted": False,
                                 "screenHz": 120, "pageHz": 60, "miniplayer": False, "frames": 2400, "dropped": 8})
    preview = [dict(d, shownWidth=100, shownHeight=50, paused=True) for d in lines()]
    expect("the biggest video counts", what_played(lines() + preview, "youtube.com", "window", 100, 145), good)
    expect("the end of the span counts, not later", what_played(lines() + lines(paused=True)[-1:], "youtube.com", "window", 100, 139), good
           | {"frames": 2100, "dropped": 7})
    expect("now", [latest_video(got, "youtube.com", now) for got, now in (
        (lines() + preview, 141), (lines(), 152), (None, 141), ([{"started": True}], 141), (lines(host="other.org"), 141))], [lines()[-1]] + [None] * 4)
    expect("not playing", [fault(lines(paused=True)), fault(lines(ad=True)), fault([dict(d, at=7) for d in lines()]), fault([]),
                           fault([{"started": True}]), fault(lines(host="notyoutube.com"))],
           ["it was paused", "an ad played", "it played 0 of 40 s"] + ["no video in the page"] * 3)
    expect("where it played", [fault(lines(), "full screen"), fault(lines(fullScreen=True), "full screen"), fault(lines(), "other tab"),
                               fault(lines(front=False), "other tab"), fault(lines(front=False))],
           ["not in full screen", None, "its tab was in front", None, "its tab was not in front"])
    half = lines()[:4] + [dict(d, height=2160, width=3840) for d in lines()[4:]]
    expect("a new size on the way", what_played(half, "youtube.com", "window", 100, 145)["served"],
           "vp09.00.51.08 1920x1080 → vp09.00.51.08 3840x2160")
    expect("a build that can't say", (what_played(None, "youtube.com", "window", 100, 145), read_stats("/none")), ({}, None))
    expect("a fault counts", (phase_fault({"powerSamples": 9, "video": {"fault": "it was paused"}}), phase_fault({"powerSamples": 9, "video": {}})),
           ("it was paused", None))
    import tempfile
    with tempfile.NamedTemporaryFile("w", suffix=".jsonl") as f:
        f.write('{"started":true}\n' + json.dumps(line) + '\n{"host": "www.you')
        f.flush()
        expect("half a line", read_stats(f.name), [{"started": True}, line])

    def film(change):
        return {"w": 20, "h": 10, "t": [0, 1], "frames": [bytes(600), bytes([change] * 60) + bytes(540)]}
    expect("moving", [picture_moves(film(change)) for change in (20, 3)] + [picture_moves(film(20), (0, 5, 20, 10))], [True, False, False])

    window, video = {"id": 7, "pid": 5, "layer": 0, "alpha": 1, "w": 1400, "h": 1000}, {"id": 9, "pid": 5, "layer": 0, "alpha": 1, "w": 1920, "h": 1080}
    rw = RealWorld.__new__(RealWorld)
    rw.capture_size, rw.scale = (3840, 2160), 2
    seen = []
    for shown in ([window], [video, window], [dict(video, pid=6), video], []):
        rw.windows = lambda shown=shown: shown
        seen.append(rw.full_screen(5))
    expect("full screen", seen, [False, True, False, False])
    for site, steps in PLAYBACK.items():
        expect(f"{site}: starts with its address", steps[0][0], "nav")


def self_test_waiting(expect):
    """The QUIET file, the bounded waits and the time budget; nothing starts, and the real QUIET file isn't touched."""
    import tempfile
    from unittest import mock
    ended = subprocess.Popen([sys.executable, "-c", ""])
    ended.wait()
    with tempfile.TemporaryDirectory() as d, mock.patch.object(bb, "QUIET", os.path.join(d, "QUIET")), \
            mock.patch.object(bb, "on_ac_power", lambda: True), mock.patch.object(time, "sleep"), mock.patch.object(bb, "log"):
        def quiet(text):
            with open(bb.QUIET, "w") as f:
                f.write(text)
            return quiet_is_stale(bb.QUIET)
        expect("QUIET: no file", quiet_is_stale(bb.QUIET), False)
        expect("QUIET: in use, by hand, empty", (quiet(f"{os.getpid()} realworld\n"), quiet(f"{ended.pid}\n"), quiet("")), (False,) * 3)
        expect("QUIET: its benchmark is gone", quiet(f"{ended.pid} agent-bench\n"), True)
        s = RealWorld.__new__(RealWorld)
        s.args, s.t_start, s.quiet_owned = argparse.Namespace(budget_min=0, max_wait_min=1e-9), time.time(), False
        s.take_quiet()
        with open(bb.QUIET) as f:
            expect("QUIET: a stale one is replaced", (f.read(), s.quiet_owned), (f"{os.getpid()} realworld\n", True))
        try:
            s.take_quiet()
            expect("a wait ends", "went on", "gave up")
        except SystemExit as e:
            expect("a wait ends", str(e).startswith("gave up"), True)
        ran = []

        def one(suite, rnd, name, order, extra):
            ran.append((extra or {}).get("workflow", suite))
            if len(ran) == 2:
                s.t_start -= 600        # the budget runs out during the second run
        s.run_rw, s.args.budget_min = one, 5
        s.run_plan({"loads": 1, "workflows": 1, "tabops": 1}, ["aere"])
        expect("the budget ends a round between workflows", ran, ["loads", list(WORKFLOWS)[0]])


def self_test():
    fails = []

    def expect(label, got, want):
        if got != want:
            fails.append(f"{label}: got {got!r}, want {want!r}")

    expect("plan", parse_plan("coldstart:3,loads:2"), {"coldstart": 3, "loads": 2})
    try:
        parse_plan("loads:0")
        fails.append("plan loads:0 accepted")
    except ValueError:
        pass
    sch = schedule({"loads": 2}, ["a", "b", "c"])
    expect("rotation", [n for _, r, _, n in sch], ["a", "b", "c", "b", "c", "a"])
    banner = ("Input #0, avfoundation, from '3:none':\n  Duration: N/A, start: 1766041234.567890, bitrate: N/A\n"
              "  Stream #0:0: Video: rawvideo")
    expect("ffmpeg start", parse_ffmpeg_start(banner), 1766041234.56789)
    devs = ("[AVFoundation indev @ 0x1] AVFoundation video devices:\n[AVFoundation indev @ 0x1] [0] FaceTime\n"
            "[AVFoundation indev @ 0x1] [2] Capture screen 0\n")
    expect("screen index", parse_screen_index(devs), 2)
    expect("stream size", parse_stream_size("  Stream #0:0: Video: rawvideo (UYVY / 0x59565955), uyvy422, "
                                            "3456x2234, 1000k tbr"), (3456, 2234))
    yv = ("[Parsed_metadata_2 @ 0x1] frame:0    pts:0  pts_time:0\nlavfi.signalstats.YAVG=235.1\n"
          "frame:1 pts:1 pts_time:0.033333\nlavfi.signalstats.YAVG=234.9\n"
          "frame:2 pts:2 pts_time:0.066667\nlavfi.signalstats.YAVG=16.0\n"
          "frame:3 pts:3 pts_time:0.1\nlavfi.signalstats.YAVG=16.2\n")
    series = parse_yavg(yv)
    expect("yavg count", len(series), 4)
    expect("flash onset", flash_onset(series), 0.066667)
    p, n = parse_macmon(['{"sys_power": 10.0, "cpu_power": 2.0}', 'junk', '{"sys_power": 12.0, "cpu_power": 4.0}'])
    expect("macmon", (p["sys_power"], p["cpu_power"], n), (11.0, 3.0, 2))
    expect("vm", parse_visualmetrics('{"SpeedIndex": 812, "FirstVisualChange": 400, '
                                     '"VisualProgress": "0=0, 400=50, 600=90, 900=96, 1200=100"}'),
           {"SpeedIndex": 812, "FirstVisualChange": 400, "VisualComplete85": 600, "VisualComplete95": 900,
            "VisualComplete99": 1200})
    p0 = {"pid": 9, "name": "app", "cpuNs": 0, "energyNJ": 0, "idleWakeups": 0, "interruptWakeups": 0}
    p1 = dict(p0, cpuNs=2e9, energyNJ=5e9, idleWakeups=100, interruptWakeups=300)
    a = {"processes": [p0], "count": 3, "footprint": 0}
    b = {"processes": [p1], "count": 4, "footprint": 2**30}
    d = proc_delta(a, b, 10.0)
    expect("delta", (d["cpuPercent"], d["energyJ"], d["energyMilliwatts"], d["footprintMB"]), (20.0, 5.0, 500.0, 1024))
    expect("by name", d["byName"], {"app": {"cpuMsPerS": 200.0, "milliwatts": 500.0}})
    expect("ranges", [byte_range(h, 100) for h in (None, "bytes=0-1", "bytes=90-", "bytes=-10", "bytes=0-500", "bytes=200-")],
           [None, (0, 1), (90, 99), (90, 99), (0, 99), None])
    clip = {"process": {"seconds": 40.0}, "powerSamples": 9, "playback": {"start": {"at": 10}, "end": {"at": 50}}}
    expect("played", [played(dict(clip, playback=p)) for p in
                      (clip["playback"], {"start": {"at": 170, "length": 180}, "end": {"at": 30}},
                       {"start": {"at": 90, "length": 180}, "end": {"at": 0}}, {"start": {"at": 10}, "end": {"at": 10}},
                       {"start": {}, "end": {}})], [True, True, True, False, False])
    still = {"start": {"at": 9, "length": 180}, "end": {"at": 0}}
    expect("a player that went back to the start", played(dict(clip, process={"seconds": 300.0}, playback=still)), False)
    expect("scroll", [phase_fault({"powerSamples": 9, "wantedPx": 30000, "scrolledPx": px}) for px in (27000, 0, None)],
           [None, "scrolled 0 of 30000 px", "scrolled None of 30000 px"])
    few = {"phases": {"switch": {"powerSamples": 9, "switches": 80, "switchesSeen": 40}}}
    expect("switches seen", assess_rw(few, {"w": 1160, "h": 850})["reasons"], ["power switch: 40 of 80 switches seen"])
    for page in (CLIP_PAGE.format(id_json='"a"'), TUBE_PAGE.format(src="x", id_json='"a"'), content_page("a", 1)):
        expect("page braces", "{{" in page or "}}" in page.replace("}});", ""), False)
    acc = ProcAccount({"processes": [{"pid": 1, "name": "app", "cpuNs": 1e9, "energyNJ": 0, "idleWakeups": 0,
                                      "interruptWakeups": 0},
                                     {"pid": 2, "name": "renderer", "cpuNs": 5e9, "energyNJ": 0, "idleWakeups": 0,
                                      "interruptWakeups": 0}], "count": 2, "footprint": 0})
    acc.add({"processes": [{"pid": 1, "name": "app", "cpuNs": 2e9, "energyNJ": 0, "idleWakeups": 0,
                            "interruptWakeups": 0},
                           {"pid": 3, "name": "renderer", "cpuNs": 3e9, "energyNJ": 0, "idleWakeups": 0,
                            "interruptWakeups": 0}], "count": 2, "footprint": 0})
    expect("per-pid: ended renderer not subtracted, new one from 0", acc.delta(1.0)["cpuSeconds"], 4.0)
    expect("load_ok", (load_ok({"syncLagMs": 20}), load_ok({"syncLagMs": 200}), load_ok({})), (True, False, False))
    rec = {"loads": [{"site": "cnn", "visit": "first", "syncLagMs": 250}], "viewport": "1160x850@2x"}
    v = assess_rw(rec, {"w": 1160, "h": 850})
    expect("sync gate", v["verdict"], "PARTIAL")
    expect("viewport gate", assess_rw({"viewport": "1200x850@2x"}, {"w": 1160, "h": 850})["verdict"], "INVALID")
    rows = [{"suite": "baseline", "power": {"sys_power": 6.1}},
            {"suite": "coldstart", "round": 1, "browser": "aere", "coldStartMs": 500, "validity": {"verdict": "VALID"}},
            {"suite": "coldstart", "round": 2, "browser": "aere", "coldStartMs": 520, "validity": {"verdict": "VALID"}}]
    md = summarize(rows)
    expect("summary cold start", "| Aere | 510 (500–520) |" in md, True)
    est = estimate(parse_plan(DEFAULT_PLAN), ["a"] * 6, 360, 300)
    expect("estimate in hours", 6 < est / 60 < 12, True)
    self_test_ardia_rows(expect)
    # Firefox: launched like Zen (throwaway -profile, no Zen routing file), named in the summary; nothing starts
    md = summarize([{"suite": "coldstart", "round": 1, "browser": "firefox", "coldStartMs": 700,
                     "validity": {"verdict": "VALID"}}])
    expect("summary names Firefox", "| Firefox |" in md, True)
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        rw = RealWorld.__new__(RealWorld)
        rw.frame = {"x": 1, "y": 2, "w": 1400, "h": 1000}
        rw.prep_profile = rw.profile_dir = lambda name: d
        rw.open_new = lambda name, exe, args, needle: (exe, args, needle)
        expect("firefox link launch", rw.launch_link("firefox", "http://127.0.0.1:1/m", {}),
               ("/Applications/Firefox.app/Contents/MacOS/firefox",
                ["http://127.0.0.1:1/m", "--args", "-profile", d, "-new-instance"], d))
        js = open(os.path.join(d, "user.js")).read()
        expect("firefox link: about:blank home", 'user_pref("browser.startup.homepage", "about:blank");' in js, True)
        expect("firefox link: no routing file", os.path.exists(os.path.join(d, "zen-space-routing.jsonlz4")), False)
        expect("firefox restore launch", rw.launch_restore("firefox", {}),
               ("/Applications/Firefox.app/Contents/MacOS/firefox", ["--args", "-profile", d, "-new-instance"], d))
        expect("firefox restore: startup.page 3 last",
               open(os.path.join(d, "user.js")).read().rstrip().splitlines()[-1],
               'user_pref("browser.startup.page", 3);')
    self_test_playback(expect)
    self_test_waiting(expect)
    for f in fails:
        print("FAIL", f)
    print("self-test:", "FAILED" if fails else "ok")
    return 1 if fails else 0


# ---- main -----------------------------------------------------------------------------------------------------

if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--aere-app", default="")
    ap.add_argument("--aere-release", action="store_true",
                    help="--aere-app is the published app; its owner data must be stashed (aere-release-storage.sh)")
    ap.add_argument("--aere-keep-storage", action="store_true")
    ap.add_argument("--aere-arg", action="append", default=[])
    ap.add_argument("--profile", action="append", default=[], metavar="NAME=DIR",
                    help="keep a Chromium browser's signed-in profile (caches emptied before each launch)")
    ap.add_argument("--browsers", default="aere,safari,chrome,zen,ardia,dia",
                    help="comma list of " + ",".join(bb.ORDER) + " (default aere,safari,chrome,zen,ardia,dia)")
    ap.add_argument("--plan", default=DEFAULT_PLAN,
                    help=f"suite:rounds,... (suites: {', '.join(SUITES)}); default {DEFAULT_PLAN}; Ardia's rows: "
                         f"{ARDIA_PLAN}")
    ap.add_argument("--sites", default="",
                    help="only these SITES keys for loads (comma-separated), e.g. a short dry run: wikipedia,cnn")
    ap.add_argument("--workflows", default="",
                    help="everyday: the nightly's set; or names (comma-separated) of either set")
    ap.add_argument("--playback", default=",".join(PLAYBACK), help="playback: only these sites")
    ap.add_argument("--playback-auto-quality", action="store_true", help="playback: leave YouTube's quality to YouTube, not at its highest")
    ap.add_argument("--playback-light", action="store_true", help="playback: in light mode (YouTube has no glow around the video there)")
    ap.add_argument("--video-seconds", type=int, default=360)
    ap.add_argument("--tabs-idle", type=int, default=300)
    ap.add_argument("--baseline-seconds", type=int, default=180)
    ap.add_argument("--timing-fps", type=int, default=60,
                    help="launch / tabops: screen recording rate (the timings' resolution is one frame)")
    ap.add_argument("--keep-timing-videos", action="store_true",
                    help="keep every launch / tabops recording in <out>/videos (default: deleted once analysed)")
    ap.add_argument("--restore-wait", type=int, default=20,
                    help="launch: seconds a restored tab gets to paint before its row is a null with a note")
    ap.add_argument("--tabops-n", type=int, default=5, help="tabops: new tabs and new windows per run")
    ap.add_argument("--switch-n", type=int, default=10, help="tabops: tab switches per run")
    ap.add_argument("--idle-window", type=int, default=60, help="idle: seconds of each CPU / wakeups window")
    ap.add_argument("--idle-settled-after", type=int, default=120,
                    help="idle: the settled window starts this many seconds after the last load")
    ap.add_argument("--power-seconds", type=int, default=60, help="power: seconds of each phase")
    ap.add_argument("--power-settle", type=int, default=10, help="power: seconds of rest before each phase")
    ap.add_argument("--no-hidden", action="store_true", help="power: leave out the last phase, the minimized window")
    ap.add_argument("--mix-seconds", type=int, default=180, help="everyday: seconds of reading")
    ap.add_argument("--safari-normal", action="store_true",
                    help="Safari in a normal window (its owner's extensions and pinned tabs), not a private one")
    ap.add_argument("--switch-keys", action="append", default=[], metavar="NAME=KEY1,KEY2",
                    help="the keys that show the first and the second tab, e.g. chrome=ctrl+shift+tab,ctrl+tab")
    ap.add_argument("--viewport", default=bb.DEFAULT_VIEWPORT)
    ap.add_argument("--frame", default="100,50,1400,1000")
    ap.add_argument("--settle", type=int, default=15,
                    help="seconds on the start page after launch before anything is measured (first-run work: filter "
                         "lists, profile setup), the same for every browser")
    ap.add_argument("--budget-min", type=float, default=0,
                    help="no new run or workflow starts after this many minutes (0: no limit); keeps the input off the Mac by morning")
    ap.add_argument("--max-wait-min", type=float, default=0,
                    help="give up after waiting this long for another benchmark, a build or mains power (0: no limit)")
    ap.add_argument("--cooldown", type=int, default=10)
    ap.add_argument("--poll", type=float, default=3)
    ap.add_argument("--safari-settle", type=int, default=bb.SAFARI_SETTLE)
    ap.add_argument("--safari-private-check", choices=["ax", "menu"], default="ax")
    ap.add_argument("--max-quiet-wait", type=int, default=0)
    ap.add_argument("--out", default="/tmp/aere-bench/realworld")
    ap.add_argument("--setup", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--skip-browserbench-check", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--summarize", metavar="RUNS_JSONL")
    ap.add_argument("--rows-json", metavar="PATH", help="with --summarize: also write the Ardia-comparable rows")
    a = ap.parse_args()
    if a.self_test:
        sys.exit(self_test())
    if a.setup:
        setup()
        sys.exit(0)
    if a.summarize:
        print(summarize(load(a.summarize)))
        if a.rows_json:
            write_rows_json(load(a.summarize), a.rows_json)
        sys.exit(0)
    browsers = a.browsers.split(",")
    bad = [b for b in browsers if b not in bb.ORDER]
    if bad:
        sys.exit(f"--browsers: unknown {bad} (known: {', '.join(bb.ORDER)})")
    if a.sites:
        keys = a.sites.split(",")
        unknown = [k for k in keys if k not in [key for key, _, _ in SITES]]
        if unknown:
            sys.exit(f"--sites: unknown {unknown} (known: {', '.join(key for key, _, _ in SITES)})")
        SITES[:] = [site for site in SITES if site[0] in keys]   # in place: the loads suite, estimate and summary share it
    if a.workflows:
        named = EVERYDAY if a.workflows == "everyday" else {k: dict(WORKFLOWS, **EVERYDAY).get(k) for k in a.workflows.split(",")}
        if None in named.values():
            sys.exit(f"--workflows: unknown name (known: everyday, {', '.join([*WORKFLOWS, *EVERYDAY])})")
        WORKFLOWS.clear()
        WORKFLOWS.update(named)
    if not set(a.playback.split(",")) <= set(PLAYBACK):
        sys.exit(f"--playback: unknown name (known: {', '.join(PLAYBACK)})")
    if a.timing_fps not in (30, 60) or min(a.tabops_n, a.switch_n, a.idle_window, a.power_seconds) < 1:
        sys.exit("--timing-fps is 30 or 60; --tabops-n, --switch-n, --idle-window, --power-seconds at least 1")
    if any(not re.fullmatch(r"\w+=[^,=]+,[^,=]+", x) for x in a.switch_keys):
        sys.exit("--switch-keys NAME=KEY1,KEY2")
    try:
        plan = parse_plan(a.plan)
        if a.safari_normal and set(plan) != {"power"}:
            raise ValueError("--safari-normal is for the power suite, whose pages are all local: real sites would "
                             "land in the owner's history")
        bb.kept_profiles(a.profile, check=True)
    except ValueError as e:
        sys.exit(f"error: {e}")
    if a.dry_run:
        print("plan:", plan, "| browsers:", ", ".join(browsers))
        print("order:", " -> ".join(f"{s}:r{r}" for s, r, o, n in schedule(plan, browsers) if n == o[0]))
        kw = {"idle_window": a.idle_window, "idle_after": a.idle_settled_after, "power_s": a.power_seconds,
              "power_settle": a.power_settle, "settle": a.settle, "mix_s": a.mix_seconds, "hidden": not a.no_hidden}
        per = suite_minutes(a.video_seconds, a.tabs_idle, **kw)
        print("per run and browser:", ", ".join(f"{s} {per[s]:.1f} min" for s in plan))
        print(f"estimated total: {estimate(plan, browsers, a.video_seconds, a.tabs_idle, **kw):.0f} min "
              f"(+ {a.baseline_seconds // 60} min idle baseline)")
        sys.exit(0)
    a.benchmarks, a.rounds, a.expect_fps, a.mm_fps, a.no_ax = "", 0, None, "auto", False
    a.jetstream_diagnostic = False
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda *_: sys.exit(128 + 15))
    if a.aere_app:
        a.aere_app = os.path.realpath(a.aere_app)
    s = RealWorld(a)
    if a.check:
        sys.exit(0 if s.check_rw() else 1)
    if "aere" in browsers and not os.path.exists(a.aere_app):
        sys.exit("--aere-app is required when aere is benchmarked")
    s.run_all()
