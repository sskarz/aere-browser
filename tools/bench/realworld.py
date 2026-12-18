#!/usr/bin/env python3 -I
"""Real-world benchmark on PUBLIC websites: Aere vs Safari, Chrome, Zen, Ardia and Dia (2026-12-18).

Companion to browserbench.py (Speedometer / JetStream / MotionMark). Nothing here is a made-up page: every page that is
measured is a real public site; the only local pages are a blank start page (white, with a one-off colour used to find
the page area) and, for cold start, a tiny marker page that reports the browser's first paint.

  tools/bench/realworld.py --setup                       # venv with numpy + Pillow, visualmetrics from a pinned
                                                         # browsertime release (npm), macmon check; launches nothing
  tools/bench/realworld.py --check [--aere-app ...]      # preflight: permissions, tools, screen index, sites reachable
  tools/bench/realworld.py --dry-run [--plan ...]        # the plan and its time estimate
  tools/bench/realworld.py --self-test                   # parsers and plan, offline
  tools/bench/realworld.py --aere-app "/Applications/Aere Browser.app" --aere-release \
        --browsers aere,safari,chrome,zen,ardia,dia [--profile dia=~/aere-bench-profiles/dia] \
        [--plan coldstart:3,loads:2,workflows:2,video:2,tabs:1] --out DIR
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

Fairness: browser order rotates every round; every browser runs as shipped (its own blocking on); versions are
recorded at the start and the end; a run is INVALID only by these rules: the browser errored, the page area is not the
common viewport, the window was not in front, the Mac was on battery, a page refused us (the final frame is kept, so a
captcha or "access denied" page is visible to the reviewer), or the clock check is off by more than 100 ms.

Session rules (as browserbench.py): mains power; /tmp/aere-bench/QUIET for the whole session; starts only when no build
or E2E run is going; only pids it started are ever signalled. Results: <out>/runs.jsonl, <out>/summary.md,
<out>/videos/ (the cut recordings) and <out>/frames/ (last frame of every load).
"""
import argparse
import html
import json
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

SUITES = ["coldstart", "loads", "workflows", "video", "tabs"]
DEFAULT_PLAN = "coldstart:3,loads:2,workflows:2,video:2,tabs:1"
EST_MIN = {"coldstart": 0.8, "loads": 10.5, "workflows": 11.0, "video": 7.0, "tabs": 9.0}   # one browser, one round
CALIB = "ff00ff"          # the start page's colour while the page area is found
LOAD_SECONDS = 20         # recording after the Return key of each load
SYNC_MAX_MS = 100         # recording clock check: more than this off is INVALID


def log(msg):
    bb.log(msg)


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


def estimate(plan, browsers, video_s, tabs_idle):
    est = dict(EST_MIN)
    est["video"] = video_s / 60 + 1.0
    est["tabs"] = len(TABS) * 6 / 60 + 1 + tabs_idle / 60 + 1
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


COUNTERS = ("cpuNs", "energyNJ", "idleWakeups", "interruptWakeups")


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
                d = p[k] - (f[k] if f else 0)
                tot[k] += max(d, 0)
        b = self.end
        return {"seconds": round(dt, 1),
                "cpuPercent": round(100 * tot["cpuNs"] / 1e9 / dt, 2),
                "cpuSeconds": round(tot["cpuNs"] / 1e9, 2),
                "energyJ": round(tot["energyNJ"] / 1e9, 2),
                "energyMilliwatts": round(tot["energyNJ"] / 1e6 / dt, 1),
                "idleWakeupsPerSec": round(tot["idleWakeups"] / dt, 1),
                "interruptWakeupsPerSec": round(tot["interruptWakeups"] / dt, 1),
                "processes": b["count"], "processesSeen": len(self.last),
                "footprintMB": round(b["footprint"] / 2**20)}


def proc_delta(a, b, dt):
    """Two procstat samples -> CPU %, energy (J and mW), wakeups/s, process count, footprint MB at the end."""
    acc = ProcAccount(a)
    acc.add(b)
    return acc.delta(dt)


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


VIDEO_PAGE = """<!doctype html><meta charset="utf-8"><title>bb-video</title>
<body style="margin:0;background:#000;overflow:hidden">
<iframe src="{src}" style="border:0;width:100vw;height:100vh;display:block" referrerpolicy="strict-origin-when-cross-origin"
  allow="autoplay; encrypted-media; picture-in-picture" allowfullscreen></iframe>"""


class Server(bb.LocalServer):
    """browserbench's server (bb-go page, /state, /beacon) plus /blank, /mark and /video (the YouTube embed inside a
    page of ours: opened as a top-level page the embed URL now shows "Error 153", since it gets no embedding origin)."""

    def __init__(self):
        super().__init__()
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
            else:
                outer_get(handler)
        self.httpd.RequestHandlerClass.do_GET = do_get

    def url(self, path, gid):
        return f"http://127.0.0.1:{self.port}/{path}?id={urllib.parse.quote(gid)}"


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


class ScreenRecorder:
    """ffmpeg avfoundation screen capture of one rectangle (screen pixels), 30 fps, wall-clock timestamps."""

    def __init__(self, screen_index, rect_px, path):
        x, y, w, h = rect_px
        self.path = path
        self.log_path = path + ".log"
        self.err = open(self.log_path, "w")
        self.p = subprocess.Popen(
            ["ffmpeg", "-hide_banner", "-f", "avfoundation", "-capture_cursor", "0", "-framerate", "30",
             "-use_wallclock_as_timestamps", "1", "-i", f"{screen_index}:none",
             "-vf", f"crop={w}:{h}:{x}:{y},scale=trunc(iw/4)*2:trunc(ih/4)*2", "-c:v", "libx264",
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

class RealWorld(bb.Session):
    def __init__(self, args):
        super().__init__(args)
        self.macmon = shutil.which("macmon") or "/opt/homebrew/bin/macmon"
        self.screen_index = None
        self.scale = None          # screen pixels per point
        self.baseline_w = None     # idle power of the Mac (W, sys_power) measured at the start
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
        r = subprocess.run([self.bbtool, *[str(x) for x in a]], capture_output=True, text=True, timeout=120, env=env)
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
        if not front:
            w = self.window_by_id(wid)
            if w:
                self.bb("raise", root, f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}')
                time.sleep(0.8)
            front, over = self.front_state(wid)
        if not front:
            raise RuntimeError("the window is not in front: " + ", ".join(over))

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

    def page_rect(self, root, wid, gid, rec):
        """The page area in screen points: the start page shows the calibration colour; its box in a window shot."""
        self.server.state[gid] = "calib"
        time.sleep(0.6)
        w = self.window_by_id(wid)
        shot = os.path.join(self.out, "frames", f"calib-{gid}.png")
        if not self.shot(wid, shot):
            raise RuntimeError("window screenshot failed")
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
        rec["peakFootprintMB"] = round(max(peak + [b["footprint"]]) / 2**20)
        rec["power"] = power
        rec["powerSamples"] = n
        if self.baseline_w and power.get("sys_power") is not None:
            rec["powerAboveIdleW"] = round(power["sys_power"] - self.baseline_w, 2)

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

    # -- one run ---------------------------------------------------------------------------------------------
    def run_rw(self, suite, rnd, name, order, extra=None):
        rec = {"suite": suite, "round": rnd, "browser": name, "order": order,
               "startedAt": time.strftime("%Y-%m-%dT%H:%M:%S"), "onAC": bb.on_ac_power()}
        if extra:
            rec.update(extra)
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
        except Exception as e:      # noqa: BLE001 — one browser's trouble mustn't lose the session
            rec["error"] = repr(e)
            log(f"      error: {e!r}")
        finally:
            rec["durationS"] = round(time.time() - t0)
            roots = [root] if root is not None else [p for p in self.started if p not in started_before]
            for r in roots:
                try:
                    self.quit(name, r, our_windows)
                except Exception as e:      # noqa: BLE001
                    rec["quitError"] = repr(e)
            self.note_system(rec, "after")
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

    def run_all(self):
        self.compile_tools()
        perm = self.bb("perm")
        if not (perm.get("accessibility") and perm.get("screenCapture")):
            sys.exit("this terminal lacks Screen Recording or Accessibility; see --check")
        for need in (os.path.join(VENV, "bin", "python3"), os.path.join(VM_DIR, "visualmetrics-portable.py"),
                     self.macmon):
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
            with open(os.path.join(self.out, "session.json"), "w") as f:
                json.dump({"versionsAtStart": self.versions(), "frame": self.frame, "viewport": self.viewport,
                           "args": vars(self.args), "screenScale": self.scale, "sites": SITES,
                           "workflows": WORKFLOWS, "video": VIDEO, "tabs": TABS,
                           "startedAt": time.strftime("%Y-%m-%dT%H:%M:%S")}, f, indent=1)
            self.idle_baseline(self.args.baseline_seconds)
            for suite, rnd, order, name in schedule(plan, browsers):
                if self.args.budget_min and (time.time() - self.t_start) / 60 > self.args.budget_min:
                    log(f"time budget of {self.args.budget_min} min used up: skipping {suite} r{rnd} {name}")
                    continue
                while not bb.on_ac_power():
                    log("on battery: waiting for mains power")
                    time.sleep(30)
                if name == order[0]:
                    log(f"== {suite} round {rnd}: {', '.join(order)}")
                if suite == "workflows":
                    for wf in WORKFLOWS:
                        log(f"-> {suite} r{rnd} {name} {wf}")
                        self.run_rw(suite, rnd, name, order, {"workflow": wf})
                else:
                    log(f"-> {suite} r{rnd} {name}")
                    self.run_rw(suite, rnd, name, order)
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
            md = summarize(load(self.runs_path))
            with open(os.path.join(self.out, "summary.md"), "w") as f:
                f.write(md + "\n")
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
        for url in [u for _, u, _ in SITES] + TABS + [VIDEO]:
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
    verdict = "VALID" if not reasons else ("PARTIAL" if rec.get("loads") and not rec.get("error") else "INVALID")
    return {"verdict": verdict, "reasons": reasons}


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
    ap.add_argument("--browsers", default="aere,safari,chrome,zen,ardia,dia")
    ap.add_argument("--plan", default=DEFAULT_PLAN)
    ap.add_argument("--sites", default="",
                    help="only these SITES keys for loads (comma-separated), e.g. a short dry run: wikipedia,cnn")
    ap.add_argument("--video-seconds", type=int, default=360)
    ap.add_argument("--tabs-idle", type=int, default=300)
    ap.add_argument("--baseline-seconds", type=int, default=180)
    ap.add_argument("--viewport", default=bb.DEFAULT_VIEWPORT)
    ap.add_argument("--frame", default="100,50,1400,1000")
    ap.add_argument("--settle", type=int, default=15,
                    help="seconds on the start page after launch before anything is measured (first-run work: filter "
                         "lists, profile setup), the same for every browser")
    ap.add_argument("--budget-min", type=int, default=0,
                    help="no new run starts after this many minutes (0: no limit); keeps the input off the Mac by morning")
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
    a = ap.parse_args()
    if a.self_test:
        sys.exit(self_test())
    if a.setup:
        setup()
        sys.exit(0)
    if a.summarize:
        print(summarize(load(a.summarize)))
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
    try:
        plan = parse_plan(a.plan)
        bb.kept_profiles(a.profile, check=True)
    except ValueError as e:
        sys.exit(f"error: {e}")
    if a.dry_run:
        print("plan:", plan, "| browsers:", ", ".join(browsers))
        print("order:", " -> ".join(f"{s}:r{r}" for s, r, o, n in schedule(plan, browsers) if n == o[0]))
        print(f"estimated total: {estimate(plan, browsers, a.video_seconds, a.tabs_idle):.0f} min "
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
