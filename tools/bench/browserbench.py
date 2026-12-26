#!/usr/bin/env python3 -I
"""Standard benchmarks from browserbench.org (Speedometer 3.1, MotionMark 1.3.2, JetStream 3.0): Aere vs Safari vs
Chrome vs Zen vs Firefox, each run in a fresh launch of each browser, frontmost, with the same page size.

  tools/bench/browserbench.py --check [--aere-app <.app>]          # preflight only: launches no browser
  tools/bench/browserbench.py --aere-app <.app> --expect-fps 60 [--plan speedometer:5,motionmark:3] [--out DIR]
  tools/bench/browserbench.py --probe-safari-private               # opens Safari once: does the private window work?
  tools/bench/browserbench.py --jetstream-diagnostic --browsers safari [--aere-app ...]   # JetStream's own session
  tools/bench/browserbench.py --summarize DIR[/runs.jsonl] [--reocr] [--expect-fps 60] [--summary-out FILE]

RUN IT FROM A TERMINAL APP (or another terminal whose app has Screen Recording and Accessibility):
it reads windows with `screencapture -l` and the Vision framework, and moves windows, presses menu items and sets
Safari's address field with the accessibility API. Nothing uses Apple Events (no Automation prompt). `--check` says
whether this terminal has both permissions. It changes no browser or system setting.

Default plan (`--dry-run` prints it with the estimate, `--self-test` checks parsers, gates, plan and viewport logic
without launching anything): Speedometer 5 rounds, then MotionMark 3 rounds (`--plan speedometer:5,motionmark:3`),
the browser order rotated each round. The cheap benchmark runs ALL its rounds first, so a long one can never starve it
of the time budget (`--budget-min`, default: the estimate + 30 %). JetStream is not in the default plan: it gets its
own session (`--benchmarks jetstream --plan jetstream:1`, or `--jetstream-diagnostic` for one browser, 30 min cap and
a screenshot every 60 s).

Per run:
  1. Fresh state: Aere is the isolated `.bench` build (tools/bench/build-bench-app.sh), wiped before each launch by
     cleanup-bench-app.sh; Chrome, Zen and Firefox get a new throwaway profile per launch; Safari is the owner's own Safari,
     but the benchmark runs in a PRIVATE window (owner's decision: extensions such as Bitwarden are off there, and
     pinned tabs don't show). `--safari-normal` falls back to a normal window.
       Safari: launched with no URL (`open -a Safari`), 60 s settle (`--safari-settle`) so its pinned tabs finish
       loading, then File > New Private Window pressed through accessibility (`bbtool newprivate`), the address field
       of that window set to the local bb-go page and confirmed (`bbtool seturl`: AXConfirm, else one Return key
       event posted to Safari). The normal window(s) Safari opened at our launch are closed (only when the harness
       started Safari; a Safari that was already running keeps all of the owner's windows). The run records
       safariWindow=private and the accessibility strings of the window's chrome that say "Private"; without them
       the run is INVALID (`--safari-private-check menu` accepts the menu press + new window alone).
       Zen: launched with no URL; the throwaway profile's user.js makes the bb-go page its startup home page, so it
       loads in the MAIN window, and zen-space-routing.jsonlz4 sets Zen's "external links" route to the most recent
       Space instead of a "Little Zen" window (the route Zen keeps in that file, `defaultRouteExternal`; there is no
       pref for it), so MotionMark's further tabs (`-new-tab`) open there too. A page whose window title says
       "Little Zen" makes the run INVALID (zenMainWindow=false).
       Firefox: like Zen (the same Gecko launch, `-profile <throwaway> -new-instance`, no URL, the bb-go page as the
       profile's startup home page), with a user.js that also turns off Firefox's first-run, welcome, default-browser,
       import, privacy-notice and update prompts (FIREFOX_PREFS); Firefox has no Little Zen window or routing file.
  2. The bb-go page (local 127.0.0.1 server) reports its viewport; the window is resized until the PAGE is
     `--viewport 1160,850`; the window must be the front window; then the page measures its requestAnimationFrame
     rate for 1 s, reports it and replaces itself with the benchmark:
       Speedometer 3.1:  https://browserbench.org/Speedometer3.1/?startAutomatically
       JetStream 3.0:    https://browserbench.org/JetStream3.0/?startDelay=2000 (a JetStream 3.0 parameter: the
                         driver starts that many ms after prefetching; `startAutomatically` is a JetStream 3.0
                         parameter too, kept out so the page shows only one non-standard parameter)
       MotionMark 1.3.2: each of the 8 tests through its developer.html link with the official default options, one
                         fresh tab per test; `frame-rate` and `system-frame-rate` are the page's measured rAF rate
                         rounded to 60 or 120 (what the official runner's determineFrameRate does), never a fixed 60
                         on a 120 Hz page (that saturated Multiply at its tile cap: "1.00"). Score = geometric mean
                         of the 8 tests, only when all 8 are valid.
  3. While it runs the harness samples the browser's CPU (tools/bench/procstat.c) and the window list every few
     seconds. Completion: Speedometer's "Results Summary" title; MotionMark's "<score> @ <fps>fps" on screen;
     JetStream's "Test Again" / score summary on screen (OCR every 30 s) or busy-then-idle CPU. Scores are read by
     Vision OCR of the window (`bbtool ocr` groups lines into rows by vertical overlap, each row left to right) and,
     after the run, through accessibility. Any timeout saves a screenshot and the last OCR lines in the record.
  4. Quit (SIGTERM to the pids it started; Safari: our windows are closed and its own Quit menu item is pressed,
     but only when Safari was not running before the run), wait, next.

Validity (every record carries `validity` = {verdict, reasons}, plus refreshTarget, rafFps, fpsTarget, safariWindow,
zenMainWindow): INVALID when the run errored, when `--expect-fps N` is given and a page's measured rAF differs from N
by more than 3 Hz, when Safari's window is not verified private (unless --safari-normal), or when Zen's page was in a
Little Zen window. A MotionMark TEST is FAILED (never retried, never in a mean) when its score is < 10, its raw
complexity reads 1.00, or its 80 % confidence interval is degenerate (lower bound <= 1 or wider than 100 % of the
score); such a run is PARTIAL and its 8-test mean reads "n/a (k valid)". The summary adds, per MotionMark pass, the
geometric mean over only the tests that are valid in EVERY browser of that pass (like-for-like).

A MotionMark Multiply test is also FAILED at the tile ceiling (score >= 8000, or raw complexity more than 50 % from
the score); Suits may take 180 s, the other tests 120 s. Tests that finished before a timeout stay in the record (the run
is PARTIAL). Every record carries `system` (idle % and `pmset -g therm` before / after each run and between MotionMark tests, never while a test measures) and,
for Zen and Firefox, `zenGfx` / `firefoxGfx` (its gfx prefs read from the quit profile before it is deleted; the active
compositor is only on about:support, which is never written to disk).

Session rules: on mains power; /tmp/aere-bench/QUIET exists for the whole session (other agents wait while it does) and
is removed at the end, also on error; the session starts only when no E2E run holds a /tmp/aere-e2e-slot-*.lock with a
live pid and no xcodebuild / swift-frontend is running. Nothing is killed by name: only pids it started. Browsers are
only ever started through `open` (LaunchServices); the harness never executes a browser binary itself (lesson #280).
Results: <out>/runs.jsonl (one line per run), <out>/summary.md, screenshots in <out>/shots/.
"""
import argparse
import json
import tempfile
import os
import plistlib
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
APPS = {"safari": "/Applications/Safari.app", "chrome": "/Applications/Google Chrome.app", "zen": "/Applications/Zen.app",
        "firefox": "/Applications/Firefox.app", "ardia": "/Applications/Ardia.app", "dia": "/Applications/Dia.app",
        "helium": "/Applications/Helium.app", "aside": "/Applications/Aside.app"}
# Chromium-based browsers: launched the same way, with a throwaway --user-data-dir per launch. With --profile
# NAME=TEMPLATE the throwaway folder starts as a copy of TEMPLATE (a profile signed in once: Dia needs its owner's
# sign-in), minus its caches and its saved sessions, so every launch still starts alike and nothing carries over.
# Helium (imputnet/helium-macos) and Aside (aside.com) are Chromium browsers too (added 2026-12-18 for the catch-up
# round). Aside's built-in agent needs its owner's sign-in; plain page benchmarks need none, so Aside starts from an
# empty --user-data-dir unless --profile aside=TEMPLATE is given (as for Dia).
CHROMIUM = ("chrome", "ardia", "dia", "helium", "aside")
# Gecko (Firefox-based) browsers: a throwaway -profile per launch whose user.js sets the start page (GECKO_PREFS);
# the executable is Contents/MacOS/<name> (gecko_exe). Zen-only parts (zen.* prefs, zen-space-routing.jsonlz4, the
# Little Zen check, zenHomepageFallback) stay keyed on "zen". Firefox added 2026-12-19.
GECKO = ("zen", "firefox")
TITLE_NOT_PAGE = ("ardia", "dia")   # window titles are not the page title (host / app name): found by pid + frame
QUIET = "/tmp/aere-bench/QUIET"
ORDER = ["aere", "safari", "chrome", "zen", "firefox", "ardia", "dia", "helium", "aside"]
AERE_NEEDLE = "--skip-onboarding"    # the bench app is always started with it; an owner's own launch never is
NAMES = {"aere": "Aere", "safari": "Safari", "chrome": "Chrome", "zen": "Zen", "firefox": "Firefox", "ardia": "Ardia",
         "dia": "Dia", "helium": "Helium", "aside": "Aside"}

BENCHMARKS = {
    # minBusy: seconds of busy CPU before an idle spell counts as "done"; timeout: the longest one run may wait
    # (a hung run costs at most this); estMin: minutes one run of one browser takes, used for the plan estimate and
    # to schedule the cheap benchmark's rounds first.
    # JetStream 3.0's driver reads `startDelay` (ms after its resources are prefetched) and `startAutomatically` (both
    # are JetStream 3.0 parameters; the round-1 comment saying otherwise was wrong). startDelay alone is used.
    "speedometer": {"name": "Speedometer 3.1", "url": "https://browserbench.org/Speedometer3.1/?startAutomatically",
                    "minBusy": 30, "timeout": 300, "estMin": 1.3},
    "motionmark": {"name": "MotionMark 1.3.2", "url": "https://browserbench.org/MotionMark1.3.2/",
                   "minBusy": 20, "timeout": 120, "estMin": 7.5},  # timeout is per test in "tests" mode
    "jetstream": {"name": "JetStream 3.0", "url": "https://browserbench.org/JetStream3.0/?startDelay=2000",
                  "minBusy": 120, "timeout": 900, "estMin": 7.0},
}
# Plausible scores; a value outside is refused (recorded as an error with the raw reading), never averaged in.
PLAUSIBLE = {"speedometer": (3.0, 300.0), "jetstream": (5.0, 3000.0)}
# A MotionMark test is FAILED (saturated or degenerate ramp) when any of these holds; it is never retried.
MM_MIN_TEST = 10.0          # score below this: the ramp never took off (the page shows 1.00)
MM_TEST_CAPS = {"Suits": 180}   # seconds per test where the default cap is too short (Aere and Safari were still animating at 121 s)
MM_CEILING = {"Multiply": 8000.0}   # a Multiply score at or above this is MotionMark's tile cap, not a measurement
MM_RAW_GAP = 0.5            # Multiply: |raw complexity - score| / score above this = ceiling (Chrome 8,325 vs raw 261-311)
MM_MAX_CI_WIDTH = 1.0       # (high - low) / score of the 80 % confidence interval
MM_MIN_CI_LOW = 1.0         # a lower bound at or below this is the floor value, not a measurement
FPS_TOLERANCE = 3           # Hz between --expect-fps and a page's measured rAF
DEFAULT_BENCHMARKS = "speedometer,motionmark"
DEFAULT_PLAN = "speedometer:5,motionmark:3"
DEFAULT_VIEWPORT = "1160,850"   # page area every browser is brought to (the narrowest one, Safari with its sidebar)
SAFARI_SETTLE = 60              # seconds after OUR Safari launch before a run (its pinned tabs finish loading)
MM_TESTS = ["Multiply", "Canvas Arcs", "Leaves", "Paths", "Canvas Lines", "Images", "Design", "Suits"]
# MotionMark 1.3.2's benchmarkController.benchmarkDefaultParameters; the frame rate is added per page.
MM_OPTIONS = [("test-interval", "30"), ("display", "minimal"), ("tiles", "big"), ("controller", "ramp"),
              ("kalman-process-error", "1"), ("kalman-measurement-error", "4"), ("time-measurement", "performance"),
              ("warmup-length", "2000"), ("warmup-frame-count", "30"), ("first-frame-minimum-length", "0")]
FPS_PLACEHOLDER = "__FPS__"     # the bb-go page replaces it with its measured rAF rate rounded to 60 or 120
# user.js prefs of every throwaway Gecko profile (browser.startup.homepage is added per launch: the start page)
# Tab sleeping is switched off in the throwaway profiles wherever a browser has a setting for it, so that every browser
# holds the same pages. BENCH_TAB_SLEEP=shipped leaves each browser's own default (the separate "as shipped" memory row).
TAB_SLEEP = "shipped" if os.environ.get("BENCH_TAB_SLEEP") == "shipped" else "off"
GECKO_PREFS = [("browser.shell.checkDefaultBrowser", "false"), ("browser.startup.page", "1"),
               ("browser.aboutwelcome.enabled", "false"), ("browser.startup.homepage_override.mstone", '"ignore"'),
               ("datareporting.policy.dataSubmissionEnabled", "false"),
               ("toolkit.telemetry.reportingpolicy.firstRun", "false"), ("app.update.auto", "false"),
               ("browser.sessionstore.resume_from_crash", "false"),
               *([("browser.tabs.unloadOnLowMemory", "false")] if TAB_SLEEP == "off" else [])]
# Zen puts a developer toolbar and a callout over pages served from this Mac; a website gets neither.
ZEN_PREFS = GECKO_PREFS + [("zen.welcome-screen.seen", "true"), ("zen.browser-toolbar.enabled", "false"),
                           ("zen.developer-mode.show-callout", "false")]
# Firefox's own first-run pieces: welcome / onboarding (about:welcome, the "import from another browser" step is part
# of it), the Terms of Use / pre-onboarding modal (TelemetryReportingPolicy: termsofuse.bypassNotification,
# browser.preonboarding.enabled), the welcome / what's-new / privacy-notice tabs, the data-reporting notice, the
# default-browser check, the upgrade dialog, update download + install, quit / close-tab warnings, crash-session
# restore and the password-save prompt. browser.startup.firstrunSkipsHomepage is FALSE on purpose: true (Firefox's
# default) lets a new profile's first run skip the start page, and the start page IS the bb-go page; with
# homepage_override.mstone "ignore" Firefox should never see a first run anyway, so this is only a guard.
FIREFOX_PREFS = GECKO_PREFS + [
    ("startup.homepage_welcome_url", '""'), ("startup.homepage_welcome_url.additional", '""'),
    ("browser.startup.firstrunSkipsHomepage", "false"), ("trailhead.firstrun.didSeeAboutWelcome", "true"),
    ("browser.preonboarding.enabled", "false"), ("termsofuse.bypassNotification", "true"),
    ("browser.startup.upgradeDialog.enabled", "false"),
    ("datareporting.policy.firstRunURL", '""'), ("datareporting.policy.dataSubmissionPolicyBypassNotification", "true"),
    ("browser.newtabpage.activity-stream.feeds.section.topstories", "false"),
    ("app.update.disabledForTesting", "true"), ("browser.tabs.warnOnClose", "false"), ("browser.warnOnQuit", "false"),
    ("browser.privacySegmentation.preferences.show", "false"), ("signon.rememberSignons", "false")]
GECKO_PROFILE_PREFS = {"zen": ZEN_PREFS, "firefox": FIREFOX_PREFS}
# Zen's route for links from other apps lives in <profile>/zen-space-routing.jsonlz4 ({"routes": [],
# "defaultRouteExternal": ...}, ZenSpaceRoutingManager.sys.mjs; default "little-window"); "most-recent-space" opens
# them as tabs of the main window.
ZEN_ROUTING = {"routes": [], "defaultRouteExternal": "most-recent-space"}


def mm_test_url(test, fps=FPS_PLACEHOLDER):
    """A MotionMark test's developer.html link. `fps` is a number, or the placeholder the bb-go page fills in with
    its measured rAF rate (rounded to 60 or 120), so frame-rate and system-frame-rate match the page's real rate."""
    query = "&".join(f"{k}={v}" for k, v in MM_OPTIONS + [("system-frame-rate", str(fps)), ("frame-rate", str(fps))])
    name = "".join(ch for ch in test if ch.isalnum() or ch == "_")
    return (f"https://browserbench.org/MotionMark1.3.2/developer.html?{query}"
            f"&suite-name=%5EMotionMark%24&test-name=%5E{name}%24")


def fps_target(raf):
    """The frame-rate target for a measured rAF rate: the nearer of 60 and 120 (the bb-go page does the same)."""
    return 120 if raf >= 90 else 60


def mozlz4(data):
    """Firefox's mozLz4 file: magic, little-endian size, one LZ4 block. The block is a single literals-only sequence
    (valid LZ4, as LZ4 itself writes incompressible data), so no compressor is needed."""
    n = len(data)
    token = min(n, 15) << 4
    out = bytearray(b"mozLz40\0" + n.to_bytes(4, "little") + bytes([token]))
    if n >= 15:
        rest = n - 15
        while rest >= 255:
            out.append(255)
            rest -= 255
        out.append(rest)
    return bytes(out + data)


def unmozlz4(blob):
    """Decoder for self-test (literals and matches)."""
    assert blob[:8] == b"mozLz40\0"
    size, src, out, i = int.from_bytes(blob[8:12], "little"), blob[12:], bytearray(), 0
    while i < len(src):
        token = src[i]; i += 1
        lit = token >> 4
        if lit == 15:
            while True:
                b = src[i]; i += 1; lit += b
                if b != 255:
                    break
        out += src[i:i + lit]; i += lit
        if i >= len(src):
            break
        off = src[i] | (src[i + 1] << 8); i += 2
        ml = (token & 15) + 4
        if token & 15 == 15:
            while True:
                b = src[i]; i += 1; ml += b
                if b != 255:
                    break
        for _ in range(ml):
            out.append(out[-off])
    assert len(out) == size
    return bytes(out)


def log(msg):
    print(time.strftime("%H:%M:%S ") + msg, flush=True)


# ---- local server: the "bb-go" page and its reports ----------------------------------------------------------

GO_PAGE = """<!doctype html><meta charset="utf-8"><meta name="referrer" content="no-referrer">
<title>bb-go {id}</title>
<body style="font: 22px -apple-system, sans-serif; margin: 40px; background: #fff; color: #222">
<p>Aere browserbench harness: <b>{label}</b> starts in a moment. Please don't touch the keyboard or mouse.</p>
<script>
const id = {id_json}, to = {to_json}, settle = {settle};
const sleep = ms => new Promise(r => setTimeout(r, ms));
(async () => {{
  for (;;) {{
    try {{ if ((await (await fetch('/state?id=' + id + '&w=' + innerWidth + '&h=' + innerHeight,
        {{cache: 'no-store'}})).text()) === 'go') break; }} catch (e) {{}}
    await sleep(500);
  }}
  await sleep(Math.max(0, settle * 1000 - 1200));
  let n = 0, t0;
  await new Promise(done => {{
    const f = t => {{ if (t0 === undefined) t0 = t; else n++; if (t - t0 < 1000) requestAnimationFrame(f); else done(); }};
    requestAnimationFrame(f);
  }});
  const rafFps = Math.round(n * 1000 / (performance.now() - t0));
  // MotionMark's frame-rate / system-frame-rate: the measured rate rounded to 60 or 120 (as its own runner does)
  const fpsTarget = rafFps >= 90 ? 120 : 60;
  navigator.sendBeacon('/beacon', JSON.stringify({{id, innerWidth, innerHeight, dpr: devicePixelRatio,
    rafFps, fpsTarget, usesFpsTarget: to.includes({ph_json}), visibility: document.visibilityState,
    ua: navigator.userAgent}}));
  await sleep(200);
  location.replace(to.split({ph_json}).join(String(fpsTarget)));
}})();
</script>"""


class LocalServer:
    def __init__(self):
        self.state = {}
        self.beacons = {}
        self.viewports = {}      # page id -> (innerWidth, innerHeight, time of the report)
        self.polled = {}         # page id -> time of its last /state poll (pages whose window title is not theirs)
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def reply(self, code, body, ctype="text/plain"):
                data = body.encode()
                self.send_response(code)
                self.send_header("Content-Type", ctype + "; charset=utf-8")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                u = urllib.parse.urlparse(self.path)
                q = dict(urllib.parse.parse_qsl(u.query))
                if u.path == "/go":
                    page = GO_PAGE.format(id=q["id"], id_json=json.dumps(q["id"]), to_json=json.dumps(q["to"]),
                                          settle=int(q.get("settle", "15")), label=q.get("label", "benchmark"),
                                          ph_json=json.dumps(FPS_PLACEHOLDER))
                    self.reply(200, page, "text/html")
                elif u.path == "/probe":
                    self.reply(200, '<!doctype html><title>bb-probe {}</title><p>Aere browserbench: Safari private '
                               'window probe.</p>'.format(urllib.parse.quote(q.get("id", ""))), "text/html")
                elif u.path == "/state":
                    outer.polled[q.get("id")] = time.time()
                    if "w" in q and "h" in q:       # the waiting page reports its viewport every 0.5 s
                        try:
                            outer.viewports[q.get("id")] = (int(q["w"]), int(q["h"]), time.time())
                        except ValueError:
                            pass
                    self.reply(200, outer.state.get(q.get("id"), "wait"))
                else:
                    self.reply(404, "")

            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length", "0") or 0))
                try:
                    d = json.loads(body)
                    outer.beacons[d["id"]] = d
                except (ValueError, KeyError):
                    pass
                self.reply(204, "")

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def go_url(self, gid, to, settle, label):
        return (f"http://127.0.0.1:{self.port}/go?" +
                urllib.parse.urlencode({"id": gid, "to": to, "settle": settle, "label": label}))

    def stop(self):
        self.httpd.shutdown()


# ---- processes ------------------------------------------------------------------------------------------------

def urls(url):
    """One URL, or a list of them for `open` (realworld.py's linktabs row)."""
    return [url] if isinstance(url, str) else list(url)


def ps():
    """[(pid, comm)] — comm is the executable path; never matched with a pattern over whole command lines."""
    out = subprocess.run(["ps", "-axo", "pid=,comm="], capture_output=True, text=True).stdout
    rows = []
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[0].isdigit():
            rows.append((int(parts[0]), parts[1]))
    return rows


def args_of(pid):
    return subprocess.run(["ps", "-o", "args=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def safari_pids():
    return {p for p, c in ps() if c.endswith("Safari.app/Contents/MacOS/Safari")}


def plist_version(app):
    with open(os.path.join(app, "Contents", "Info.plist"), "rb") as f:
        p = plistlib.load(f)
    return p.get("CFBundleShortVersionString"), p.get("CFBundleVersion"), p.get("CFBundleIdentifier")


def app_exe(app):
    """The app's main executable (CFBundleExecutable), as `ps` prints it."""
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as f:
            name = plistlib.load(f).get("CFBundleExecutable")
    except (OSError, ValueError):
        name = None
    return os.path.join(app, "Contents", "MacOS", name or os.path.basename(app)[:-4])


# Left out of the copy of a --profile template (cookies and the sign-in stay): caches and saved sessions.
CHROMIUM_CACHES = ["Sessions", "Current Session", "Current Tabs", "Last Session", "Last Tabs", "History",
                   "History-journal", "Visited Links", "Top Sites", "Shortcuts", "Network Action Predictor",
                   "Network Persistent State", "TransportSecurity", "Reporting and NEL", "Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GrShaderCache",
                   "GraphiteDawnCache", "ShaderCache", os.path.join("Service Worker", "CacheStorage"),
                   os.path.join("Service Worker", "ScriptCache")]


def chromium_roots(folder):
    """The Chromium user-data roots inside a --user-data-dir folder: the folder itself and, for Dia (which given
    --user-data-dir=X keeps everything in X/User Data), its "User Data" subfolder."""
    inner = os.path.join(folder, "User Data")
    return [folder] + ([inner] if os.path.isdir(inner) and not os.path.islink(inner) else [])


def kept_profiles(spec, check=False):
    """--profile NAME=TEMPLATE (repeatable) -> {name: absolute template dir}. TEMPLATE is the folder that was passed
    as --user-data-dir when the owner signed in. With check, it must hold a Chromium "Local State" (at its top, or in
    "User Data" for Dia), so a typo such as dia=~ can never be copied or touched."""
    out = {}
    for item in spec or []:
        name, _, path = item.partition("=")
        if name not in CHROMIUM or not path:
            raise ValueError(f"--profile wants <{'|'.join(CHROMIUM)}>=<folder>, got {item!r}")
        out[name] = os.path.abspath(os.path.expanduser(path))
        if check and not any(os.path.isfile(os.path.join(r, "Local State")) for r in chromium_roots(out[name])):
            raise ValueError(f"--profile {name}: {out[name]} is not a Chromium profile folder (no 'Local State')")
    return out


def copy_profile_template(template, dest):
    """A fresh throwaway profile from a signed-in template: copied whole, then its caches and sessions removed."""
    shutil.rmtree(dest, ignore_errors=True)
    shutil.copytree(template, dest, symlinks=True,
                    ignore=shutil.ignore_patterns("Singleton*", "*.lock", "lockfile", "RunningChromeVersion"))
    empty_chromium_caches(dest)


# Ardia (0.2.51) ignores --user-data-dir: it keeps everything in ~/Library/Application Support/com.ardia.browser
# unless started with `--data-dir <path>` (its own switch; unknown --switches still go to Chromium). Its first launch
# shows onboarding (skipped with --no-onboarding) and opens a URL handed in from outside in a small "Little Ardia"
# window whose title is not the page's; this seed (its session.json settings) opens it as a tab of the main window.
ARDIA_SEED = {"settings": {"openLinksInLittleArdia": False, "littleArdiaOpensNewTabLinks": False,
                           **({"memorySaver": False} if TAB_SLEEP == "off" else {})}, "version": 11}


def seed_ardia(data_dir):
    os.makedirs(data_dir, exist_ok=True)
    with open(os.path.join(data_dir, "session.json"), "w") as f:
        json.dump(ARDIA_SEED, f)


def dia_instance_domain(user_data_dir):
    """Dia keeps per-profile app state (onboarding done, what's-new seen) in the defaults domain
    com.dia.instance.<djb2 of the --user-data-dir path as given>. A copied template under another path starts with an
    empty one, so Dia shows its onboarding / "Meet the new Splits!" tab in front of the page under test."""
    h = 5381
    for c in user_data_dir.encode():
        h = (h * 33 + c) & 0xFFFFFFFFFFFFFFFF
    return f"com.dia.instance.{h}"


def seed_dia_instance(template, profile):
    """Copies the template's Dia instance defaults (minus its saved windows and machine id) to the copy's domain."""
    src, dst = dia_instance_domain(template), dia_instance_domain(profile)
    if src == dst:
        raise RuntimeError("a Dia copy must not share the template's path")
    with tempfile.TemporaryDirectory() as tmp:
        plist = os.path.join(tmp, "dia.plist")
        def exported(domain):       # `defaults export` of a domain that does not exist writes an empty dictionary
            if subprocess.run(["defaults", "export", domain, plist], capture_output=True).returncode != 0:
                return {}
            with open(plist, "rb") as f:
                return plistlib.load(f)
        d = exported(src)
        if not d and os.path.abspath(template) == os.path.expanduser("~/Library/Application Support/Dia"):
            d = exported("company.thebrowser.dia")      # Dia's own default profile keeps this state in its main domain
        if not d:
            return False
        for k in ("persistedWindowData", "machineID"):
            d.pop(k, None)
        with open(plist, "wb") as f:
            plistlib.dump(d, f)
        subprocess.run(["defaults", "delete", dst], capture_output=True)
        return subprocess.run(["defaults", "import", dst, plist], capture_output=True).returncode == 0


def drop_dia_instance(profile, template=None):
    """Deletes a throwaway copy's Dia instance domain (never the template's)."""
    dst = dia_instance_domain(profile)
    if template and dst == dia_instance_domain(template):
        return
    subprocess.run(["defaults", "delete", dst], capture_output=True)


def empty_chromium_caches(profile):
    """Removes the CHROMIUM_CACHES entries of a COPIED profile (each root's top level, Default and Profile * folders;
    Dia's roots are the folder and its "User Data")."""
    subs = []
    for root in (chromium_roots(profile) if os.path.isdir(profile) else []):
        subs += [root] + [os.path.join(root, d) for d in os.listdir(root) if d == "Default" or d.startswith("Profile ")]
    for sub in subs:
        for c in CHROMIUM_CACHES:
            path = os.path.join(sub, c)
            if os.path.isdir(path) and not os.path.islink(path):
                shutil.rmtree(path, ignore_errors=True)
            elif os.path.lexists(path):
                os.remove(path)


def ini_value(path, key):
    try:
        with open(path) as f:
            for line in f:
                if line.startswith(key + "="):
                    return line.split("=", 1)[1].strip()
    except OSError:
        pass
    return None


def on_ac_power():
    out = subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True).stdout
    return "AC Power" in out


def parse_pmset_therm(text):
    """`pmset -g therm`: "Note: No thermal warning level has been recorded" (and the performance / CPU power
    lines) when all is well; else "CPU_Scheduler_Limit = 100", "CPU_Available_CPUs = 10", "CPU_Speed_Limit = 75",
    "Thermal warning level set to 2" style lines. Returns {"cpuSpeedLimit", "cpuAvailable", "schedulerLimit",
    "thermalWarning", "performanceWarning"} (ints / None) and "throttled": True when a limit is below 100 or a
    warning level is recorded."""
    import re
    out = {"cpuSpeedLimit": None, "cpuAvailable": None, "schedulerLimit": None, "thermalWarning": 0, "performanceWarning": 0}
    for key, name in (("CPU_Speed_Limit", "cpuSpeedLimit"), ("CPU_Available_CPUs", "cpuAvailable"),
                      ("CPU_Scheduler_Limit", "schedulerLimit")):
        m = re.search(key + r"\s*=\s*(\d+)", text)
        if m:
            out[name] = int(m.group(1))
    for word, name in (("thermal", "thermalWarning"), ("performance", "performanceWarning")):
        for line in text.splitlines():
            if word in line.lower() and "warning" in line.lower() and "no " + word not in line.lower():
                m = re.search(r"(\d+)\s*$", line.strip())
                out[name] = int(m.group(1)) if m else 1
    out["throttled"] = bool(out["thermalWarning"] or out["performanceWarning"]
                            or any(v is not None and v < 100 for v in (out["cpuSpeedLimit"], out["schedulerLimit"])))
    return out


def parse_top_idle(text):
    """The idle % of the LAST "CPU usage:" line of `top -l 2` output (the first sample is the average since boot)."""
    import re
    vals = re.findall(r"CPU usage:.*?([\d.]+)%\s*idle", text)
    return float(vals[-1]) if vals else None


def system_sample():
    """{"idlePct", "therm": parsed `pmset -g therm`}: how quiet the machine is and whether it is throttled. Runs
    pmset and top (about 1.2 s); reads only."""
    try:
        therm = parse_pmset_therm(subprocess.run(["pmset", "-g", "therm"], capture_output=True, text=True, timeout=10).stdout)
    except (OSError, subprocess.SubprocessError):
        therm = None
    try:
        idle = parse_top_idle(subprocess.run(["top", "-l", "2", "-n", "0", "-s", "1"], capture_output=True,
                                             text=True, timeout=20).stdout)
    except (OSError, subprocess.SubprocessError):
        idle = None
    return {"idlePct": idle, "therm": therm}


def gecko_gfx_info(profile):
    """What a quit Gecko browser (Zen, Firefox) left on disk about graphics, read before its throwaway profile is
    deleted: the gfx / layers / webrender / canvas / accelerat prefs in prefs.js (user-set and app-written), the gfx
    lines of compatibility.ini, and which gfx files exist. The ACTIVE compositor (WebRender vs software) and
    `gfx.canvas.accelerated`'s effective value are only on about:support, which the browser computes at run time and
    never writes to disk; reading it needs a page load (about:support) in a run plus a screenshot OCR or an
    accessibility read."""
    import re
    info = {"prefs": {}, "files": []}
    try:
        # bounded: at most 8 MB read, lines cut at 4 KB, 200 prefs, values 200 characters; bytes that are not
        # UTF-8 are replaced; a missing / unreadable / odd file only sets prefsError
        with open(os.path.join(profile, "prefs.js"), "rb") as f:
            data = f.read(8 * 1024 * 1024).decode("utf-8", errors="replace")
        for line in data.splitlines():
            m = re.match(r'user_pref\("([^"]+)",\s*(.*)\);\s*$', line[:4096])
            if m and re.search(r"gfx|layers|webrender|canvas|accelerat|webgl|hardware|compositor", m.group(1), re.I) \
                    and len(info["prefs"]) < 200:
                info["prefs"][m.group(1)[:120]] = m.group(2)[:200]
    except (OSError, TypeError, ValueError) as e:
        info["prefsError"] = repr(e)
    try:
        info["files"] = sorted(n for n in os.listdir(profile) if re.search(r"gfx|compat|crash|blocklist", n, re.I))[:20]
    except (OSError, TypeError):
        pass
    return info


zen_gfx_info = gecko_gfx_info     # the name the Zen-only harness used


def busy_reasons():
    reasons = []
    for p, c in ps():
        if os.path.basename(c) in ("xcodebuild", "swift-frontend"):
            reasons.append(f"{os.path.basename(c)} (pid {p})")
    try:
        locks = [n for n in os.listdir("/tmp") if n.startswith("aere-e2e-slot-") and n.endswith(".lock")]
    except OSError:
        locks = []
    for n in locks:
        try:
            with open(os.path.join("/tmp", n, "pid")) as f:
                pid = int(f.read().strip())
        except (OSError, ValueError):
            continue
        if alive(pid):
            reasons.append(f"E2E run {n} (pid {pid})")
    return reasons


def gecko_exe(name):
    """The executable of a Gecko browser as `ps` prints it: /Applications/Zen.app/Contents/MacOS/zen,
    /Applications/Firefox.app/Contents/MacOS/firefox."""
    return os.path.join(APPS[name], "Contents", "MacOS", name)


def gecko_version(name):
    """Zen: "<Zen version> (Firefox <platform milestone>)"; Firefox: application.ini's Version, e.g. "147.0"."""
    res = os.path.join(APPS[name], "Contents", "Resources")
    version = ini_value(os.path.join(res, "application.ini"), "Version")
    if name == "zen":
        return "{} (Firefox {})".format(version, ini_value(os.path.join(res, "platform.ini"), "Milestone"))
    return version


def write_gecko_profile(name, profile, home_url, f):
    """user.js (GECKO_PROFILE_PREFS[name] + `home_url` as the startup home page) and xulstore.json (main window frame)
    for a throwaway Zen / Firefox profile; for Zen also zen-space-routing.jsonlz4 (external links -> most recent
    Space, not Little Zen)."""
    with open(os.path.join(profile, "user.js"), "w") as fh:
        for k, v in GECKO_PROFILE_PREFS[name] + [("browser.startup.homepage", json.dumps(home_url))]:
            fh.write(f'user_pref("{k}", {v});\n')
    with open(os.path.join(profile, "xulstore.json"), "w") as fh:
        json.dump({"chrome://browser/content/browser.xhtml": {
            "main-window": {"screenX": str(f["x"]), "screenY": str(f["y"]), "width": str(f["w"]),
                            "height": str(f["h"]), "sizemode": "normal"}}}, fh)
    if name == "zen":
        with open(os.path.join(profile, "zen-space-routing.jsonlz4"), "wb") as fh:
            fh.write(mozlz4(json.dumps(ZEN_ROUTING).encode()))


def write_zen_profile(profile, home_url, f):
    """write_gecko_profile for Zen (the name the Zen-only harness used)."""
    write_gecko_profile("zen", profile, home_url, f)


# ---- the session ----------------------------------------------------------------------------------------------

class Session:
    last_sys = 0.0       # time of the last system_sample during a run
    gecko_gfx = None     # gecko_gfx_info of the last Zen / Firefox quit

    def __init__(self, args):
        self.args = args
        self.out = os.path.abspath(args.out)
        os.makedirs(os.path.join(self.out, "shots"), exist_ok=True)
        self.tools = os.path.join(self.out, "tools")
        os.makedirs(self.tools, exist_ok=True)
        x, y, w, h = (int(v) for v in args.frame.split(","))
        self.frame = {"x": x, "y": y, "w": w, "h": h}
        self.started = []        # pids we launched (only these are ever signalled)
        self.aside_daemons_before = {p for p, c in ps() if os.path.basename(c) == "Aside Daemon"}
        self.server = None
        self.caffeinate = None
        self.quiet_owned = False
        self.safari_was_running = bool(safari_pids())
        self.safari_is_ours = False
        self.aere_before = None   # None until captured: the final sweep never runs on a guess
        self.seq = 0
        vw, vh = (int(v) for v in args.viewport.split(","))
        self.viewport = {"w": vw, "h": vh}
        self.aere_exe = None
        self.t_start = time.time()
        self.safari_private = not getattr(args, "safari_normal", False)
        self.safari_window = None   # (pid, CG window id) of the private window the current run uses

    # -- helpers --------------------------------------------------------------------------------------------
    @property
    def no_ax(self):
        """--no-ax (a stubbed Session in --self-test has no args: off)."""
        return bool(getattr(getattr(self, "args", None), "no_ax", False))

    def compile_tools(self):
        self.bbtool = os.path.join(self.tools, "bbtool")
        self.procstat = os.path.join(self.tools, "procstat")
        subprocess.run(["swiftc", "-O", os.path.join(HERE, "bbtool.swift"), "-o", self.bbtool], check=True)
        subprocess.run(["clang", "-O2", "-o", self.procstat, os.path.join(HERE, "procstat.c")], check=True)

    def bb(self, *a, timeout=60):
        r = subprocess.run([self.bbtool, *[str(x) for x in a]], capture_output=True, text=True, timeout=timeout)
        try:
            return json.loads(r.stdout)
        except ValueError:
            return {"error": (r.stdout + r.stderr).strip()[:300]}

    def cpu_ns(self, root):
        r = subprocess.run([self.procstat, str(root)], capture_output=True, text=True)
        try:
            return json.loads(r.stdout)["cpuNs"]
        except (ValueError, KeyError):
            return None

    def windows(self):
        w = self.bb("windows")
        return w if isinstance(w, list) else []

    def find_window(self, pids, title_part, timeout=45):
        end = time.time() + timeout
        while time.time() < end:
            for w in self.windows():
                if w["pid"] in pids and w["layer"] == 0 and title_part in w["title"]:
                    return w
            time.sleep(0.25)
        return None

    def find_window_of_page(self, pids, gid, our_windows, timeout=45):
        """Dia and Ardia title their windows with the site's host, not the page title: wait until the bb-go page
        reports its viewport (so it is loaded and showing), then take that process's window: a new one if there is
        one, else the largest (a fresh process with a throwaway profile has only ours)."""
        end = time.time() + timeout
        while time.time() < end:
            if gid in self.server.viewports:
                ws = [w for w in self.windows() if w["pid"] in pids and w["layer"] == 0 and w.get("alpha", 1) > 0
                      and w["w"] >= 300 and w["h"] >= 300]
                fresh = [w for w in ws if w["id"] not in our_windows]
                pick = fresh or ws
                if pick:
                    return max(pick, key=lambda w: w["w"] * w["h"])
            time.sleep(0.25)
        return None

    def frame_is_unique(self, w, tol=3.0):
        """The close button is found by frame (+-3 pt): never press it when another window of the same app has that
        frame too (an owner's window of the same size), so a close can only hit the window this run opened."""
        same = [o for o in self.windows() if o["pid"] == w["pid"] and o["layer"] == 0 and o["id"] != w["id"]
                and all(abs(o[k] - w[k]) <= tol for k in "xywh")]
        return not same

    def window_by_id(self, wid):
        for w in self.windows():
            if w["id"] == wid:
                return w
        return None

    def front_state(self, wid):
        """(is our window the front window, ids of other apps' windows overlapping it in front of it)."""
        ws = [w for w in self.windows() if w["layer"] == 0 and w["alpha"] > 0 and w["w"] * w["h"] > 400]
        ours = next((w for w in ws if w["id"] == wid), None)
        if not ours:
            return False, ["missing"]
        over = []
        front = True
        for w in ws:
            if w["id"] == wid:
                break
            if w["pid"] == ours["pid"]:
                continue
            front = False  # another app's window is above ours
            if w["x"] < ours["x"] + ours["w"] and ours["x"] < w["x"] + w["w"] and \
               w["y"] < ours["y"] + ours["h"] and ours["y"] < w["y"] + w["h"]:
                over.append(f'{w["owner"]}:{w["title"][:30]}')
        return front, over

    def frame_ok(self, w):
        f = self.frame
        return w and all(abs(w[k] - f[k]) <= 2 for k in ("x", "y", "w", "h"))

    def shot(self, wid, path):
        r = subprocess.run(["screencapture", "-l", str(wid), "-o", "-x", "-t", "png", path], capture_output=True)
        return r.returncode == 0 and os.path.exists(path)

    def ocr(self, path):
        d = self.bb("ocr", path)
        return d.get("lines", []) if isinstance(d, dict) else []

    # -- validity ---------------------------------------------------------------------------------------------
    def take_quiet(self):
        os.makedirs(os.path.dirname(QUIET), exist_ok=True)
        while True:
            try:
                fd = os.open(QUIET, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
                os.write(fd, f"{os.getpid()} browserbench\n".encode())
                os.close(fd)
                self.quiet_owned = True
                return
            except FileExistsError:
                log(f"{QUIET} exists (another benchmark?) — waiting")
                time.sleep(30)

    def release_quiet(self):
        if self.quiet_owned:
            try:
                with open(QUIET) as f:
                    mine = f.read().split()[:1] == [str(os.getpid())]
                if mine:
                    os.remove(QUIET)
            except OSError:
                pass
            self.quiet_owned = False

    def wait_until_quiet(self):
        started = time.time()
        while True:
            reasons = busy_reasons()
            if not on_ac_power():
                reasons.append("on battery")
            if not reasons:
                return
            if self.args.max_quiet_wait and (time.time() - started) / 60 >= self.args.max_quiet_wait \
                    and reasons != ["on battery"]:
                # (--max-quiet-wait) other agents' builds / tests still running: go on, and every record says so
                self.busy_at_start = reasons
                log("still busy after --max-quiet-wait, starting anyway: " + ", ".join(reasons))
                return
            log("waiting: " + ", ".join(reasons))
            time.sleep(30)

    # -- browsers ------------------------------------------------------------------------------------------------
    def profile_dir(self, name):
        return os.path.join(self.out, "profiles", f"{name}-{self.seq}")

    def profile_template(self, name):
        return kept_profiles(getattr(self.args, "profile", None)).get(name)

    def launch_safari_private(self, url, rec):
        """Safari in a private window, through accessibility only (no Apple Events, so no Automation prompt):
        `open -a Safari` (no URL), a settle while the owner's pinned tabs load (only when WE started Safari), File >
        New Private Window (bbtool newprivate), the normal windows our launch opened are closed, then the private
        window's address field is set to `url` and confirmed. Returns Safari's pid."""
        before = safari_pids()
        self.safari_is_ours = not before
        if before:
            pid = sorted(before)[0]
            rec["safariWasRunning"] = True
        else:
            subprocess.run(["open", "-a", APPS["safari"]], check=True)
            pid = self.wait_new_pid(lambda c: c.endswith("Safari.app/Contents/MacOS/Safari"), before)
            self.started.append(pid)
            settle = self.args.safari_settle
            log(f"      Safari launched: {settle} s settle before the private window")
            time.sleep(settle)
            rec["safariSettleS"] = settle
        launch_windows = [w for w in self.windows() if w["pid"] == pid and w["layer"] == 0]
        res = self.bb("newprivate", pid)
        if "error" in res:
            raise RuntimeError(f"Safari private window: {res['error']}")
        check = {"menuItem": res.get("menuItem"), "markersAtOpen": res.get("markers", []),
                 "chromeStrings": res.get("chromeCount")}
        rec["privateCheck"] = check
        if self.safari_is_ours:            # the normal window(s) our launch opened (never the owner's own)
            for w in launch_windows:
                cur = self.window_by_id(w["id"])
                if cur and self.frame_is_unique(cur):
                    self.bb("close", pid, f'frame:{cur["x"]},{cur["y"]},{cur["w"]},{cur["h"]}')
                    time.sleep(0.5)
            time.sleep(1)
            left = [w for w in launch_windows if self.window_by_id(w["id"])]
            rec["normalWindowsClosed"] = f"{len(launch_windows) - len(left)}/{len(launch_windows)}"
            if left:
                log(f"      {len(left)} normal Safari window(s) did not close (a confirmation sheet?); run goes on")
        frame = f'frame:{res["x"]},{res["y"]},{res["w"]},{res["h"]}'
        self.safari_set_url(pid, frame, url)
        return pid

    def safari_set_url(self, pid, match, url, needle=None):
        """Loads `url` in the Safari window `match`: address field value + AXConfirm, and if the page has not
        arrived after 6 s, one Return key event (posted to Safari only). Records how it went in self.last_seturl."""
        gid = urllib.parse.parse_qs(urllib.parse.urlparse(url).query).get("id", [""])[0]
        res = self.bb("seturl", pid, match, url)
        if "error" in res:
            raise RuntimeError(f"Safari address field: {res['error']}")
        how = "AXConfirm"
        needle = needle or (f"bb-go {gid}" if gid else url)
        if not self.find_window({pid}, needle, timeout=6):
            res = self.bb("seturl", pid, match, url, "return")
            how = "return key"
            if "error" in res:
                raise RuntimeError(f"Safari address field: {res['error']}")
        self.last_seturl = how

    def launch(self, name, url, rec=None):
        """Starts the browser with `url` through LaunchServices; returns its root pid."""
        f = self.frame
        if name == "safari" and self.safari_private:
            return self.launch_safari_private(url, rec if rec is not None else {})
        if name == "safari":
            before = safari_pids()
            # Decided at THIS launch, not at session start: a Safari that is running now is the owner's (they may have
            # opened it since the session began) and is never quit or signalled; only one we start is ours.
            self.safari_is_ours = not before
            self.last_open_at = time.time()   # realworld.py cold start counts from here
            subprocess.run(["open", "-a", APPS["safari"], url], check=True)
            if before:
                return sorted(before)[0]
            pid = self.wait_new_pid(lambda c: c.endswith("Safari.app/Contents/MacOS/Safari"), before)
            self.started.append(pid)
            return pid
        if name == "aere":
            if not self.args.aere_keep_storage:
                self.aere_cleanup()
            match = self.aere_match()
            before = {p for p, c in ps() if match(c)}
            self.last_open_at = time.time()   # realworld.py cold start counts from here
            # (beta 37) a first launch from /Applications with no data shows the "Aere is installed" card before the
            # browser starts; the wiped published app is a first launch every time, so it is marked as already seen
            # (argument domain only: nothing is written)
            seen = ["-aere.install.celebrated", "YES"] if getattr(self.args, "aere_release", False) else []
            subprocess.run(["open", "-n", "-a", self.args.aere_app, *urls(url), "--args", "--skip-onboarding",
                            "--external-links-as-tabs", *seen, *self.args.aere_arg], check=True)
            pid = self.wait_new_pid(match, before, AERE_NEEDLE)
            self.started.append(pid)
            return pid
        profile = self.profile_dir(name)
        if self.profile_template(name):
            copy_profile_template(self.profile_template(name), profile)
        else:
            shutil.rmtree(profile, ignore_errors=True)
            os.makedirs(profile)
        if name == "dia" and self.profile_template(name):
            seed_dia_instance(self.profile_template(name), profile)
        if name == "ardia":
            seed_ardia(profile)
        if name in CHROMIUM:
            exe = app_exe(APPS[name])
            before = {p for p, c in ps() if c == exe}
            self.last_open_at = time.time()   # realworld.py cold start counts from here
            data = ["--data-dir", profile, "--no-onboarding"] if name == "ardia" else [f"--user-data-dir={profile}"]
            subprocess.run(["open", "-n", "-a", APPS[name], "--args", *data,
                            "--no-first-run", "--no-default-browser-check", "--disable-sync",
                            f"--window-position={f['x']},{f['y']}", f"--window-size={f['w']},{f['h']}", url],
                           check=True)
            pid = self.wait_new_pid(lambda c: c == exe, before, profile)
            self.started.append(pid)
            return pid
        if name in GECKO:
            write_gecko_profile(name, profile, url, f)
            exe = gecko_exe(name)
            before = {p for p, c in ps() if c == exe}
            # No URL argument: a page handed in from outside opens in a "Little Zen" window (round 1: MotionMark
            # 2-20x lower there). The bb-go page is the profile's startup home page, so it loads in the MAIN window.
            # Firefox is launched the same way (its first window then shows the start page, as Zen's does).
            self.last_open_at = time.time()   # realworld.py cold start counts from here
            subprocess.run(["open", "-n", "-a", APPS[name], "--args", "-profile", profile, "-new-instance"],
                           check=True)
            pid = self.wait_new_pid(lambda c: c == exe, before, profile)
            if name == "zen":       # on a new profile Zen starts itself again within seconds, as another process
                end = time.time() + 6
                while time.time() < end:
                    if not alive(pid):
                        pid = self.wait_new_pid(lambda c: c == exe, before | {pid}, profile)
                        break
                    time.sleep(0.2)
            self.started.append(pid)
            return pid
        raise ValueError(name)

    def open_more(self, name, url, root=None, wid=None):
        """Opens `url` as another page of the running browser (MotionMark's tests)."""
        if name == "safari" and self.safari_private:
            # a new tab of OUR private window: raise it, File > New Tab (accessibility), then its address field
            w = self.window_by_id(wid) if wid else None
            if not w or not self.frame_is_unique(w):
                raise RuntimeError("the private Safari window is gone or shares its frame with another window")
            match = f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}'
            self.bb("raise", root, match)
            time.sleep(0.5)
            r = self.bb("menu", root, "File", "New Tab", "T", 0)
            if "error" in r:
                raise RuntimeError(f"Safari File > New Tab: {r['error']}")
            time.sleep(1.0)
            self.safari_set_url(root, match, url)
        elif name == "safari":
            subprocess.run(["open", "-a", APPS["safari"], url], check=True)
        elif name == "aere":
            subprocess.run(["open", "-a", self.args.aere_app, url], check=True)
        elif name in TITLE_NOT_PAGE:
            # Ardia: a second launch on the same --data-dir does not hand its URL over; Dia: a handed-over URL opens
            # behind (the page never reports in). A new tab, like a person (⌘T, the URL, Return)
            w = self.window_by_id(wid) if wid else None
            if not w:
                raise RuntimeError(f"{name}'s window is gone")
            self.bb("raise", root, f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}')
            time.sleep(0.8)
            env = dict(os.environ, BB_FRONT_PID=str(root))
            for a, pause in ((("key", "cmd+t"), 0.8), (("type", url), 0.4), (("key", "return"), 0)):
                r = subprocess.run([self.bbtool, *a], capture_output=True, text=True, timeout=120, env=env)
                if '"error"' in r.stdout or r.returncode != 0:
                    raise RuntimeError(f"{name} new tab ({a[0]}): {(r.stdout + r.stderr).strip()[:200]}")
                time.sleep(pause)
        elif name in CHROMIUM:
            subprocess.run(["open", "-n", "-a", APPS[name], "--args",
                            f"--user-data-dir={self.profile_dir(name)}", url], check=True)
        elif name in GECKO:
            subprocess.run(["open", "-n", "-a", APPS[name], "--args", "-profile", self.profile_dir(name),
                            "-new-tab", url], check=True)

    def aere_cleanup(self):
        """Wipes the Aere under test's storage: the .bench build's (cleanup-bench-app.sh), or with --aere-release the
        published app's, whose owner data aere-release-storage.sh moved aside first (it refuses otherwise)."""
        if getattr(self.args, "aere_release", False):
            r = subprocess.run([os.path.join(HERE, "aere-release-storage.sh"), "wipe"], capture_output=True, text=True)
            if r.returncode != 0:
                raise RuntimeError("aere-release-storage.sh wipe: " + (r.stderr or r.stdout).strip()[:300])
        else:
            subprocess.run([os.path.join(HERE, "cleanup-bench-app.sh")], stdout=subprocess.DEVNULL)

    def aere_match(self):
        """Matcher for the bench app's executable path as `ps` prints it. LaunchServices reports the REAL path
        (/private/tmp/... for an app under /tmp, a symlink), so compare real paths: comparing the path given on the
        command line never matched and every Aere run failed with "browser did not start" (lesson #774)."""
        macos = os.path.realpath(os.path.join(self.args.aere_app, "Contents", "MacOS")) + os.sep
        return lambda c: os.path.realpath(c).startswith(macos)

    @staticmethod
    def new_matching(match, before, needle=None, rows=None):
        """New pids (not in `before`) whose executable matches and, when a needle is given, whose command line holds it."""
        return [p for p, c in (ps() if rows is None else rows)
                if p not in before and match(c) and (needle is None or needle in args_of(p))]

    def wait_new_pid(self, match, before, needle=None, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            found = self.new_matching(match, before, needle)
            if found:
                return found[0]
            time.sleep(0.2)
        # Whatever `open` started must not outlive a failed start: stop the new processes that are OURS. Same filter
        # as the search above (executable AND the needle: our profile path / our --skip-onboarding), so an owner's own
        # Chrome / Zen / Firefox / bench-less Aere started meanwhile is never touched.
        stray = self.new_matching(match, before, needle)
        self.terminate(stray)
        raise RuntimeError("browser did not start" + (f" (stopped stray pids {stray})" if stray else ""))

    @staticmethod
    def terminate(pids, wait=8):
        for p in pids:
            try:
                os.kill(p, signal.SIGTERM)
            except OSError:
                pass
        end = time.time() + wait
        while time.time() < end and any(alive(p) for p in pids):
            time.sleep(0.25)
        for p in pids:
            if alive(p):
                try:
                    os.kill(p, signal.SIGKILL)
                except OSError:
                    pass

    def end_aside_daemon(self, root):
        """Aside leaves its "Aside Daemon" running after it quits. Left over from a throwaway profile that is deleted
        next, it held up the following cold launch (10.7 s instead of 2.2 s, 22 Dec 2026). Only a daemon of this
        session's launches is ended: one that was running before the session is the owner's."""
        for p, c in ps():
            if os.path.basename(c) == "Aside Daemon" and p not in self.aside_daemons_before:
                try:
                    os.kill(p, signal.SIGTERM)
                except OSError:
                    pass

    def quit(self, name, root, our_windows):
        if name == "safari":
            for wid in our_windows:          # close only the windows this run opened
                w = self.window_by_id(wid)
                if w and self.frame_is_unique(w):
                    self.bb("close", root, f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}')
                    time.sleep(0.5)
            if not (self.safari_is_ours and root in self.started):
                return                       # the owner's own Safari: never quit, its other windows stay
            self.bb("quit", root)
        elif root in self.started:          # only ever a pid this session started
            try:
                os.kill(root, signal.SIGTERM)
            except OSError:
                pass
        end = time.time() + 20
        while time.time() < end and alive(root):
            time.sleep(0.25)
        if alive(root) and root in self.started:
            try:
                os.kill(root, signal.SIGTERM if name == "safari" else signal.SIGKILL)
            except OSError:
                pass
            time.sleep(5)
            if alive(root):
                try:
                    os.kill(root, signal.SIGKILL)
                except OSError:
                    pass
        if root in self.started:
            self.started.remove(root)
            if name == "aside":
                self.end_aside_daemon(root)
            if name == "zen":               # one that started itself again later than launch() waits: ours by its profile
                self.terminate(self.new_matching(lambda c: c == gecko_exe(name), set(), self.profile_dir(name)))
        if name in CHROMIUM or name in GECKO:
            time.sleep(2)
            if name in GECKO:       # prefs.js is written at quit; read it before the throwaway profile goes
                self.gecko_gfx = gecko_gfx_info(self.profile_dir(name))
            if name == "dia":
                drop_dia_instance(self.profile_dir(name), self.profile_template(name))
            shutil.rmtree(self.profile_dir(name), ignore_errors=True)
        if name == "aere":
            time.sleep(2)
            if not self.args.aere_keep_storage:
                self.aere_cleanup()

    def page_viewport(self, gid, after, timeout=6):
        """The (innerWidth, innerHeight) the waiting bb-go page reported after time `after`, or None."""
        end = time.time() + timeout
        while time.time() < end:
            v = self.server.viewports.get(gid)
            if v and v[2] > after:
                return v[0], v[1]
            time.sleep(0.2)
        return None

    def ax_match(self, w, gid):
        """How bbtool finds our window through accessibility: by the page title, or for Ardia (its AX window title is
        always "Ardia"; Dia's is the site's host) by the window's current frame."""
        if getattr(self, "cur_name", None) in TITLE_NOT_PAGE and w.get("w"):
            return f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}'
        return f"title:bb-go {gid}"

    def fit_viewport(self, root, w, gid):
        """Brings the window to the common PAGE size (args.viewport), not a common window size: Safari's sidebar and
        toolbars, Chrome's tab strip and Zen's popup windows all take different amounts of the window, so a common
        frame gave Safari 1160x894 and the others 1400x913-954 (round 1). The waiting page reports its viewport; the
        window is resized by the difference (accessibility, window only) until it matches within 1 px.
        Returns (window, how); raises with the numbers when a browser refuses (e.g. a minimum size)."""
        if self.no_ax:
            # (--no-ax) No window can be resized: the window keeps its launch size (Chrome / Zen / Firefox: --frame; Aere: its
            # own default), and the run records the page size it got (`viewport`) instead of matching --viewport.
            return w, "launch (no accessibility)"
        tw, th = self.viewport["w"], self.viewport["h"]
        f = dict(self.frame)
        via = "launch"
        seen = None
        for attempt in range(6):
            cur = self.page_viewport(gid, 0 if attempt == 0 else t_set)
            seen = cur
            if cur and abs(cur[0] - tw) <= 1 and abs(cur[1] - th) <= 1 and abs(w["x"] - f["x"]) <= 2 \
                    and abs(w["y"] - f["y"]) <= 2:
                return w, via
            if cur:   # the new window size = the current one plus what the page lacks
                f["w"], f["h"] = w["w"] + (tw - cur[0]), w["h"] + (th - cur[1])
            if not (300 <= f["w"] <= 3200 and 300 <= f["h"] <= 2400):
                raise RuntimeError(f"cannot reach a {tw}x{th} page: window would be {f['w']}x{f['h']}")
            t_set = time.time()
            self.bb("setframe", root, self.ax_match(w, gid), f["x"], f["y"], f["w"], f["h"])
            via = "accessibility"
            time.sleep(0.7)
            nw = self.window_by_id(w["id"])
            if nw:
                w = nw
        raise RuntimeError(f"page viewport is {seen} not {tw}x{th} after resizing (window {w['w']}x{w['h']} "
                           f"at {w['x']},{w['y']}); the browser did not take the size")

    # -- one page through the bb-go page --------------------------------------------------------------------
    def go(self, name, root, to, label, settle, first, rec, our_windows):
        """Opens a bb-go page for `to`, sets the window frame, brings it to front and releases the page.
        Returns the window id (the same window keeps its id through the navigation)."""
        self.seq += 1 if first else 0
        self.cur_name = name
        gid = f"{name}-{os.getpid()}-{time.time_ns() % 10**9}"
        url = self.server.go_url(gid, to, settle, label)
        if first:
            root = self.launch(name, url, rec)
        else:
            self.open_more(name, url, root, self.cur_wid)
        pids = {root}
        if name in TITLE_NOT_PAGE:
            w = self.find_window_of_page(pids, gid, our_windows, timeout=45)
        else:
            w = self.find_window(pids, f"bb-go {gid}", timeout=25 if (first and name in GECKO) else 45)
        if not w and first and name in GECKO:
            # the start page did not show the home page (the browser's own startup won): hand the URL in; Zen's
            # routing file sends it to the main window, and the Little Zen check below still applies.
            # Recorded as zenHomepageFallback / firefoxHomepageFallback.
            self.open_more(name, url)
            rec[f"{name}HomepageFallback"] = True
            w = self.find_window(pids, f"bb-go {gid}", timeout=25)
        if not w:
            raise RuntimeError(f"no window titled bb-go {gid}")
        our_windows.add(w["id"])
        self.cur_wid = w["id"]
        if name == "safari":
            rec["safariWindow"] = "private" if self.safari_private else "normal"
            if self.safari_private:
                rec.setdefault("addressConfirm", []).append(getattr(self, "last_seturl", None))
        if name == "zen":
            main = "Little Zen" not in w["title"]
            rec["zenMainWindow"] = rec.get("zenMainWindow", True) and main
            if not main:
                rec.setdefault("zenLittleWindowTitles", []).append(w["title"][:80])
        w, via = self.fit_viewport(root, w, gid)
        rec.setdefault("frameVia", via)
        rec.setdefault("windowFrames", []).append({k: w[k] for k in "xywh"})
        front, over = self.front_state(w["id"])
        if not front and not self.no_ax:
            self.bb("raise", root, self.ax_match(self.window_by_id(self.cur_wid) or {}, gid))   # window raise + app frontmost (window level only)
            time.sleep(1)
            front, over = self.front_state(w["id"])
            rec["raisedVia"] = "accessibility"
        if not front:
            raise RuntimeError("the benchmark window is not the front window: " + ", ".join(over))
        self.server.state[gid] = "go"
        end = time.time() + settle + 30
        while time.time() < end and gid not in self.server.beacons:
            time.sleep(0.25)
        b = self.server.beacons.get(gid)
        if not b:
            raise RuntimeError("the bb-go page did not report (did it load?)")
        rec.setdefault("viewport", f'{b["innerWidth"]}x{b["innerHeight"]}@{b["dpr"]}x')
        if not self.no_ax and (abs(b["innerWidth"] - self.viewport["w"]) > 2
                                    or abs(b["innerHeight"] - self.viewport["h"]) > 2):
            raise RuntimeError(f"page viewport {b['innerWidth']}x{b['innerHeight']} differs from the common "
                               f"{self.viewport['w']}x{self.viewport['h']}")
        rec.setdefault("rafFps", b["rafFps"])
        rec.setdefault("rafFpsPages", []).append(b["rafFps"])
        if b.get("usesFpsTarget"):
            rec.setdefault("fpsTargets", []).append(b.get("fpsTarget"))
        rec.setdefault("ua", b["ua"])
        if b.get("visibility") != "visible":
            rec["notVisibleAtStart"] = b.get("visibility")
        return root, w["id"]

    def monitor(self, name, root, wid, kind, rec, check, tag=None, trace=False, every=None, cap=None):
        """Polls until check(state) returns a result dict (or raises on timeout). `check` gets the elapsed
        time, whether the CPU has gone idle after a busy phase, and the window title. `trace` keeps a per-poll CPU
        trace in the record; `every` = (seconds, fn(elapsed)) runs fn that often (JetStream's diagnostic shots).
        On a timeout the window is captured (<tag>-timeout.png) and its last OCR lines kept in the record."""
        spec = BENCHMARKS[kind]
        t0 = time.time()
        last_t, last_c = t0, self.cpu_ns(root)
        busy = 0.0
        idle_streak = 0
        next_every = every[0] if every else None
        polls = rec.setdefault("polls", 0)
        while True:
            time.sleep(self.args.poll)
            now = time.time()
            c = self.cpu_ns(root)
            pct = (c - last_c) / 1e9 / (now - last_t) * 100 if c is not None and last_c is not None else 0
            if pct >= 50:
                busy += now - last_t
            idle_streak = idle_streak + 1 if pct < 20 else 0
            last_t, last_c = now, c
            if trace:
                rec.setdefault("cpuTrace", []).append([round(now - t0), round(pct)])
            w = self.window_by_id(wid)
            if not w:
                raise RuntimeError("the benchmark window went away")
            front, over = self.front_state(wid)
            polls += 1
            rec["polls"] = polls
            if not front:
                rec["notFrontPolls"] = rec.get("notFrontPolls", 0) + 1
            if over:
                rec.setdefault("occludedBy", sorted(set(over)))
            if not on_ac_power():
                rec["onBatteryPolls"] = rec.get("onBatteryPolls", 0) + 1
            # No system sampling here: `top -l 2` (about 1.2 s of work, a few % CPU) while a benchmark measures
            # would add noise to the very browser under test. It is sampled before and after each run and
            # between MotionMark tests (a finished test's page is idle), never inside this loop.
            self.mon_busy = busy
            rec["busyS"] = round(busy)
            if every and now - t0 >= next_every:
                every[1](now - t0)
                next_every += every[0]
            settled = busy >= spec["minBusy"] and idle_streak >= 2
            result = check(now - t0, settled, w["title"])
            if result:
                return result
            if now - t0 > (cap or self.timeout_for(kind)):
                self.save_timeout(wid, tag or f"{name}-{kind}", rec)
                raise RuntimeError(f"timed out after {int(now - t0)} s (title {w['title']!r}, CPU busy "
                                   f"{busy:.0f} s); see {rec.get('timeoutShot')}")

    def note_system(self, rec, where):
        """Adds one system_sample to rec["system"]: "before" / "after" (dicts) or "samples" (idle % list)."""
        try:
            smp = system_sample()
        except Exception:      # noqa: BLE001 — a missing / failing pmset or top never breaks a run
            smp = {"idlePct": None, "therm": None}
        sysrec = rec.setdefault("system", {})
        if where == "samples":
            if smp.get("idlePct") is not None:
                sysrec.setdefault("idleSamples", []).append(round(smp["idlePct"], 1))
            if smp.get("therm") and smp["therm"].get("throttled"):
                sysrec["throttledSamples"] = sysrec.get("throttledSamples", 0) + 1
                sysrec["throttledAt"] = smp["therm"]
        else:
            sysrec[where] = smp

    def save_timeout(self, wid, tag, rec):
        """A screenshot and the last OCR lines (row order) of a run that timed out."""
        path, lines = self.capture(wid, f"{tag}-timeout")
        rec["timeoutShot"] = os.path.basename(path)
        rec["timeoutOcr"] = [l["text"] for l in ocr_rows_sorted(lines)][-40:]

    def timeout_for(self, kind):
        return {"jetstream": self.args.jetstream_timeout}.get(kind, BENCHMARKS[kind]["timeout"])

    # -- benchmarks -------------------------------------------------------------------------------------------
    def capture(self, wid, tag):
        path = os.path.join(self.out, "shots", f"{tag}.png")
        if not self.shot(wid, path):
            return path, []
        return path, self.ocr(path)

    def read_ax(self, root, wid, tries=4):
        if self.no_ax:
            return []        # (--no-ax) the OCR reads stand alone
        w = self.window_by_id(wid)
        for _ in range(tries):
            d = self.bb("axtext", root, f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}')
            text = d.get("text") if isinstance(d, dict) else None
            if text:
                return text
            time.sleep(2)
        return []

    def read_score_twice(self, lines, path):
        """Speedometer's score from the OCR lines, confirmed by a second, enlarged read (speedometer_read)."""
        return speedometer_read(self.bb, lines, path)

    def run_speedometer(self, name, root, wid, rec, tag):
        attempts = []
        unconfirmed = []     # scores read once from the full window while the enlarged read returned nothing

        def check(elapsed, settled, title):
            # Dia cuts long window titles ("Speedometer 3.1 Results…"): "Results" is enough, the OCR read decides
            if "Results" not in title and not settled:
                return None
            path, lines = self.capture(wid, tag)
            if any("Error" == l["text"].strip() for l in lines):
                raise RuntimeError("Speedometer reported Error")
            score, conf, notes = self.read_score_twice(lines, path)
            if score is not None:
                verdict = score_verdict(score, notes.get("crop"), unconfirmed, notes.get("firstText"))
                if verdict == "repeated":
                    notes["acceptedBy"] = "the same full-window read twice (the enlarged read returned nothing)"
                if verdict in ("agreed", "repeated"):
                    return {"score": score, "confidence": conf, "notes": notes}
                unconfirmed.append(score)      # seen once: the next poll's read decides
                return None
            if any(is_details(l["text"]) for l in lines):   # the summary is up but unreadable/inconsistent
                attempts.append(notes)
                if len(attempts) >= 4:
                    raise RuntimeError(f"Speedometer score not read consistently: {attempts}")
            return None
        res = self.monitor(name, root, wid, "speedometer", rec, check, tag=tag)
        rec["score"], rec["confidence"], rec["source"] = res["score"], res["confidence"], "ocr"
        rec["ocrReads"] = res["notes"]
        ax = parse_speedometer_ax(self.read_ax(root, wid))
        if ax:
            rec["axScore"] = ax["score"]
            if rec["confidence"] is None and ax.get("confidence") is not None:
                rec["confidence"], rec["confidenceSource"] = ax["confidence"], "accessibility"
            if ax["score"] != res["score"]:
                rec["ocrMismatch"] = res["score"]
                rec["score"], rec["confidence"], rec["source"] = ax["score"], ax.get("confidence"), "accessibility"
        check_plausible("speedometer", rec["score"])

    def run_jetstream(self, name, root, wid, rec, tag):
        """Done when the page says so (OCR every --jetstream-ocr-every s: "Test Again" or the score summary, while
        "Running..." means not yet), or when the CPU was busy >= 120 s and then idle; then the score from the
        page's accessibility text, else OCR. Keeps a per-poll CPU trace; a timeout saves a screenshot and the last
        OCR lines. --jetstream-diagnostic adds a screenshot every 60 s and never gives up before its 30 min cap."""
        misses = [0]
        last_ocr = [0.0]
        diag = self.args.jetstream_diagnostic

        def diag_shot(elapsed):
            path, lines = self.capture(wid, f"{tag}-t{int(elapsed):04d}")
            rec.setdefault("diagnostic", []).append({"t": int(elapsed), "shot": os.path.basename(path),
                                                     "busyS": round(self.mon_busy),
                                                     "status": jetstream_status(lines)})

        def check(elapsed, settled, title):
            # Fail fast when the run never started (round 1: the page waited on "Start Test" for 25 min).
            if not diag and elapsed > self.args.jetstream_start_grace and self.mon_busy < 20:
                self.save_timeout(wid, tag, rec)
                raise RuntimeError(f"JetStream did not start: CPU busy only {self.mon_busy:.0f} s after "
                                   f"{int(elapsed)} s (see {rec.get('timeoutShot')})")
            page_done = False
            if elapsed - last_ocr[0] >= self.args.jetstream_ocr_every:
                last_ocr[0] = elapsed
                lines = self.capture(wid, tag)[1]
                status = jetstream_status(lines)
                rec["jetstreamStatus"] = status
                if status == "done":
                    page_done = True
                    parsed = parse_jetstream_ocr(lines)
                    if parsed:
                        rec["jetstreamOcrScore"] = parsed["score"]
            if not (settled or page_done):
                return None
            text = self.read_ax(root, wid, tries=2)
            parsed = parse_jetstream_ax(text)
            if not parsed and (misses[0] >= 2 or page_done):   # accessibility empty / off screen: read the picture
                parsed = parse_jetstream_ocr(self.capture(wid, tag)[1])
                if parsed:
                    rec["jetstreamSource"] = "ocr"
            if not parsed and any("ERROR" in t or "Errors were encountered" in t for t in text):
                raise RuntimeError("JetStream reported errors while loading or running")
            if not parsed:
                misses[0] += 1
                rec["axReadBeforeDone"] = misses[0]       # an idle spell that wasn't the end (or no readable text)
                if misses[0] >= 25:
                    rec["axTextSample"] = text[:40]
                    self.save_timeout(wid, tag, rec)
                    raise RuntimeError("JetStream finished (CPU idle) but its score could not be read "
                                       f"({len(text)} text items); see {rec.get('timeoutShot')}")
            return parsed
        res = self.monitor(name, root, wid, "jetstream", rec, check, tag=tag, trace=True,
                           every=(60, diag_shot) if diag else None)
        self.capture(wid, tag)
        rec["score"], rec["sub"] = res["score"], res["sub"]
        rec.setdefault("source", "accessibility")
        check_plausible("jetstream", rec["score"])

    def run_motionmark_tests(self, name, root, wid, rec, tag, our_windows, fps):
        """The 8 tests, one fresh tab each, frame rate = the page's rounded rAF (or --mm-fps). Each test is read
        from the screen ("<score> @ <fps>fps" plus its row: confidence interval and raw complexity) and gated; a
        failed test is recorded with its reasons and never retried. The run's score is the geometric mean only when
        all 8 are valid."""
        tests = {}
        for i, test in enumerate(MM_TESTS):
            if i > 0:
                root, wid = self.go(name, root, mm_test_url(test, fps), f"MotionMark: {test}",
                                    self.args.settle_test, False, rec, our_windows)
            shot = f"{tag}-{test.replace(' ', '')}"

            def check(elapsed, settled, title, test=test, shot=shot):
                # a test runs 30 s after its 2 s warm-up: look at the page from then on, every poll
                if elapsed < 30:
                    return None
                path, lines = self.capture(wid, shot)
                head = parse_motionmark_ocr(lines)
                if head:
                    head["detail"] = parse_motionmark_detail(lines, test)
                return head
            try:
                res = self.monitor(name, root, wid, "motionmark", rec, check, tag=shot, cap=MM_TEST_CAPS.get(test))
            except Exception as e:      # the tests that finished stay in the record; this one is noted as failed
                tests[test] = {"score": None, "fps": None, "valid": False, "reasons": [f"did not finish: {str(e)[:120]}"]}
                rec["mmTests"] = tests
                rec["sub"] = {k: v["score"] for k, v in tests.items() if v["score"] is not None}
                raise
            target = (rec.get("fpsTargets") or [None])[-1] if fps == FPS_PLACEHOLDER else int(fps)
            t = mm_test_entry(res["score"], res["fps"], res.get("detail"), target, test)
            tests[test] = t
            self.note_system(rec, "samples")   # between tests: the page of the test that just finished is idle
            rec["mmTests"] = tests          # kept as each test finishes: a later timeout must not lose them
            rec["sub"] = {k: v["score"] for k, v in tests.items() if v["score"] is not None}
            log(f"      {test}: {res['score']} @ {res['fps']} fps"
                + ("" if t["valid"] else f"  FAILED: {'; '.join(t['reasons'])}"))
        valid = [v["score"] for v in tests.values() if v["valid"]]
        if len(valid) == len(MM_TESTS):
            rec["score"] = round(statistics.geometric_mean(valid), 2)
        else:
            rec["score"] = None
            rec["scoreNote"] = f"n/a ({len(valid)} valid)"
        rec["source"] = "ocr"
        return root

    def run_motionmark_official(self, name, root, wid, rec, tag):
        log(f"      >>> click 'Run Benchmark' in {NAMES[name]} now (the harness waits up to 10 min)")
        subprocess.run(["afplay", "/System/Library/Sounds/Ping.aiff"])

        def check(elapsed, settled, title):
            if not settled:
                return None
            return parse_motionmark_ocr(self.capture(wid, tag)[1])
        old = BENCHMARKS["motionmark"]["timeout"]
        BENCHMARKS["motionmark"]["timeout"] = 900
        try:
            res = self.monitor(name, root, wid, "motionmark", rec, check, tag=tag)
        finally:
            BENCHMARKS["motionmark"]["timeout"] = old
        rec["score"], rec["fps"], rec["source"] = res["score"], res["fps"], "ocr"

    def run_one(self, rnd, name, kind):
        label = BENCHMARKS[kind]["name"]
        mm_tests = kind == "motionmark" and self.args.motionmark_mode == "tests"
        fps = FPS_PLACEHOLDER if self.args.mm_fps == "auto" else int(self.args.mm_fps)
        rec = {"round": rnd, "browser": name, "benchmark": label, "frame": self.frame,
               "startedAt": time.strftime("%Y-%m-%dT%H:%M:%S"), "onAC": on_ac_power(),
               "refreshTarget": self.args.expect_fps}
        if self.no_ax:
            rec["noAccessibility"] = True
        if getattr(self, "busy_at_start", None):
            rec["busyAtStart"] = self.busy_at_start
        if name == "safari":
            rec["safariMode"] = "private" if self.safari_private else "normal"
            rec["safariPrivateCheck"] = self.args.safari_private_check
        tag = f"r{rnd}-{name}-{kind}"
        self.note_system(rec, "before")
        self.last_sys = time.time()
        self.gecko_gfx = None
        our_windows = set()
        root = None
        wid = None
        started_before = set(self.started)
        self.cur_wid = None
        t0 = time.time()
        try:
            if mm_tests:
                first_url, page_label = mm_test_url(MM_TESTS[0], fps), f"MotionMark: {MM_TESTS[0]}"
            elif kind == "motionmark":
                first_url, page_label = BENCHMARKS[kind]["url"], "MotionMark (click Run Benchmark)"
            else:
                first_url, page_label = BENCHMARKS[kind]["url"], BENCHMARKS[kind]["name"]
            root, wid = self.go(name, None, first_url, page_label, self.args.settle, True, rec, our_windows)
            if mm_tests:
                target = (rec.get("fpsTargets") or [fps])[0]
                rec["fpsTarget"] = target
                rec["benchmark"] = f"{label} ({target} fps)"
                log(f"      MotionMark frame-rate target {target} fps (page rAF {rec.get('rafFps')} Hz)")
            if kind == "speedometer":
                self.run_speedometer(name, root, wid, rec, tag)
            elif kind == "jetstream":
                self.run_jetstream(name, root, wid, rec, tag)
            elif mm_tests:
                root = self.run_motionmark_tests(name, root, wid, rec, tag, our_windows, fps)
                wid = self.cur_wid
            else:
                self.run_motionmark_official(name, root, wid, rec, tag)
        except Exception as e:  # one browser's trouble mustn't lose the session
            rec["error"] = repr(e)
        finally:
            rec["durationS"] = round(time.time() - t0)
            self.note_system(rec, "after")
            idle = rec.get("system", {}).get("idleSamples")
            if idle:
                rec["system"]["idleMinPct"], rec["system"]["idleMeanPct"] = min(idle), round(sum(idle) / len(idle), 1)
            if name == "safari" and self.safari_private and root is not None and self.cur_wid:
                try:   # after the run: the window's own chrome (never its web content) must still say Private
                    w = self.window_by_id(self.cur_wid)
                    if w:
                        d = self.bb("chromeinfo", root, f'frame:{w["x"]},{w["y"]},{w["w"]},{w["h"]}')
                        rec.setdefault("privateCheck", {})["markersAfterRun"] = d.get("markers", [])[:10]
                except Exception as e:      # noqa: BLE001 — recorded; the verdict then says unverified
                    rec.setdefault("privateCheck", {})["afterRunError"] = repr(e)
            # a browser launched but the run failed before `go` returned its pid (no window, no beacon): quit it too
            roots = [root] if root is not None else [p for p in self.started if p not in started_before]
            for r in roots:
                try:
                    self.quit(name, r, our_windows)
                except Exception as e:
                    rec["quitError"] = repr(e)
            if name in GECKO and self.gecko_gfx is not None:
                rec[f"{name}Gfx"] = self.gecko_gfx      # zenGfx / firefoxGfx
        verdict, reasons = assess(rec)
        rec["validity"] = {"verdict": verdict, "reasons": reasons}
        return rec

    def record(self, rec, order, runs_path):
        rec["order"] = order
        with open(runs_path, "a") as f:
            f.write(json.dumps(rec) + "\n")
        log("   " + json.dumps({k: rec.get(k) for k in
                                ("benchmark", "score", "scoreNote", "confidence", "durationS", "viewport",
                                 "refreshTarget", "rafFps", "fpsTarget", "safariWindow", "zenMainWindow", "error")
                                if k in rec}))
        log("   validity: " + rec["validity"]["verdict"] + (": " + "; ".join(rec["validity"]["reasons"])
                                                            if rec["validity"]["reasons"] else ""))
        time.sleep(self.args.cooldown)

    # -- whole session ------------------------------------------------------------------------------------------
    def versions(self):
        v = {"macOS": subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip(),
             "macOSBuild": subprocess.run(["sw_vers", "-buildVersion"], capture_output=True, text=True).stdout.strip()}
        for name in ("safari",) + CHROMIUM:
            if os.path.exists(APPS[name]):
                v[name] = "{} ({})".format(*plist_version(APPS[name])[:2])
        for name in GECKO:
            if os.path.exists(APPS[name]):
                v[name] = gecko_version(name)
        if self.args.aere_app and os.path.exists(self.args.aere_app):
            short, build, bid = plist_version(self.args.aere_app)
            v["aere"] = f"{short} ({build}) {bid}"
        v["tabSleep"] = TAB_SLEEP
        v["benchmarks"] = {k: b["name"] for k, b in BENCHMARKS.items()}
        return v

    def check(self):
        ok = True
        if not os.path.exists(os.path.join(self.tools, "bbtool")):
            self.compile_tools()
        else:   # built by an earlier --check: the paths must still be set (a second --check failed with no .bbtool)
            self.bbtool = os.path.join(self.tools, "bbtool")
            self.procstat = os.path.join(self.tools, "procstat")
        perm = self.bb("perm")
        print("permissions of this terminal:", perm)
        if not (perm.get("accessibility") and perm.get("screenCapture")):
            print("  -> run from a terminal app (or a terminal app that has Screen Recording and"
                  " Accessibility); this harness never asks for or changes either.")
            ok = False
        print("on mains power:", on_ac_power())
        print("Safari running now:", self.safari_was_running)
        print("busy:", busy_reasons() or "nothing")
        print("QUIET exists:", os.path.exists(QUIET))
        print("versions:", json.dumps(self.versions(), indent=1))
        for name in self.args.browsers.split(","):
            app = self.args.aere_app if name == "aere" else APPS.get(name)
            if not app or not os.path.exists(app):
                print(f"missing app for {name}: {app}")
                ok = False
        try:
            index = urllib.request.urlopen("https://browserbench.org/", timeout=15).read().decode()
            for want in ("Speedometer3.1", "JetStream3.0", "MotionMark1.3.2"):
                print(f"browserbench.org lists {want}:", want in index)
                ok &= want in index
        except OSError as e:
            print("browserbench.org unreachable:", e)
            ok = False
        main = subprocess.run(["system_profiler", "SPDisplaysDataType"], capture_output=True, text=True).stdout
        print("displays:", " / ".join(l.strip() for l in main.splitlines() if "Resolution" in l or "Main Display" in l))
        print("frame:", self.frame)
        return ok

    def probe_safari_private(self):
        """Opens Safari once the way a run does (launch, short settle, File > New Private Window, address field),
        loads a local probe page, prints what proves the window private, closes our window and quits Safari if we
        started it. Run it before a session to see whether the accessibility route works on this Mac."""
        self.compile_tools()
        perm = self.bb("perm")
        if not perm.get("accessibility"):
            sys.exit("this terminal lacks Accessibility; see --check")
        self.server = LocalServer()
        rec = {}
        pid = None
        try:
            self.args.safari_settle = min(self.args.safari_settle, 10)
            gid = f"probe-{os.getpid()}"
            url = f"http://127.0.0.1:{self.server.port}/probe?id={gid}"
            before = safari_pids()
            self.safari_is_ours = not before
            if before:
                pid = sorted(before)[0]
            else:
                subprocess.run(["open", "-a", APPS["safari"]], check=True)
                pid = self.wait_new_pid(lambda c: c.endswith("Safari.app/Contents/MacOS/Safari"), before)
                self.started.append(pid)
                time.sleep(self.args.safari_settle)
            res = self.bb("newprivate", pid)
            print("newprivate:", json.dumps(res, indent=1))
            if "error" in res:
                return 1
            frame = f'frame:{res["x"]},{res["y"]},{res["w"]},{res["h"]}'
            self.safari_set_url(pid, frame, url, needle=f"bb-probe {gid}")
            w = self.find_window({pid}, f"bb-probe {gid}", timeout=8)
            print("page loaded through:", self.last_seturl, "| window found:", bool(w))
            info = self.bb("chromeinfo", pid, frame)
            print("chrome strings that say Private:", info.get("markers"))
            print("all chrome strings (first 60):", json.dumps((info.get("strings") or [])[:60], indent=1))
            ok = bool(w) and bool(res.get("markers") or info.get("markers"))
            print("verdict:", "private window verified" if ok else
                  "NOT verified: runs would be INVALID with --safari-private-check ax (see the strings above; "
                  "--safari-private-check menu accepts the menu press + new window, --safari-normal falls back)")
            if w:
                self.bb("close", pid, frame)
            return 0 if ok else 1
        finally:
            if pid and self.safari_is_ours and pid in self.started:
                self.bb("quit", pid)
                end = time.time() + 20
                while time.time() < end and alive(pid):
                    time.sleep(0.25)
                self.terminate([p for p in self.started if alive(p)])
            self.server.stop()

    def run(self):
        self.compile_tools()
        perm = self.bb("perm")
        if self.no_ax:
            if not perm.get("screenCapture"):
                sys.exit("this terminal lacks Screen Recording; see --check")
        elif not (perm.get("accessibility") and perm.get("screenCapture")):
            sys.exit("this terminal lacks Screen Recording or Accessibility; see --check (--no-ax runs Aere, Chrome, "
                     "Zen and Firefox with Screen Recording alone)")
        browsers = self.args.browsers.split(",")
        kinds = self.args.benchmarks.split(",")
        runs_path = os.path.join(self.out, "runs.jsonl")
        if "aere" in browsers and self.args.aere_app:      # before anything starts: what is NOT ours to sweep later
            match = self.aere_match()
            self.aere_before = {p for p, c in ps() if match(c)}
        try:
            self.take_quiet()
            log(f"took {QUIET}")
            self.wait_until_quiet()
            self.caffeinate = subprocess.Popen(["caffeinate", "-d", "-i", "-m", "-w", str(os.getpid())])
            self.server = LocalServer()
            with open(os.path.join(self.out, "session.json"), "w") as f:
                json.dump({"versions": self.versions(), "frame": self.frame, "args": vars(self.args),
                           "safariWasRunning": self.safari_was_running,
                           "startedAt": time.strftime("%Y-%m-%dT%H:%M:%S")}, f, indent=1)
            for kind, rnd, order, name in schedule(self.args):
                if (time.time() - self.t_start) / 60 > self.args.budget_min:
                    log(f"time budget of {self.args.budget_min} min used up: skipping round {rnd} {name} {kind}")
                    continue
                if name == order[0]:
                    log(f"== {BENCHMARKS[kind]['name']} round {rnd}: {', '.join(order)}")
                while not on_ac_power():
                    log("on battery — waiting for mains power")
                    time.sleep(30)
                log(f"-> round {rnd} {name} {kind}")
                rec = self.run_one(rnd, name, kind)
                self.record(rec, order, runs_path)
        finally:
            # every step on its own: one failing cleanup (or a second Ctrl-C) must not skip releasing QUIET
            def step(fn):
                try:
                    fn()
                except BaseException as e:     # noqa: BLE001 — cleanup continues whatever happened
                    log(f"cleanup step failed: {e!r}")
            step(lambda: self.terminate([pid for pid in self.started if alive(pid)]))
            if self.aere_before is not None and self.args.aere_app:   # a bench app that outlived its run
                def sweep():
                    match = self.aere_match()
                    left = self.new_matching(match, self.aere_before, AERE_NEEDLE)
                    if left:
                        log(f"stopping bench app processes still running: {left}")
                        self.terminate(left)
                step(sweep)
            if self.server:
                step(self.server.stop)
            if self.caffeinate:
                step(self.caffeinate.terminate)
            step(lambda: shutil.rmtree(os.path.join(self.out, "profiles"), ignore_errors=True))
            step(self.release_quiet)
            log(f"released {QUIET}")
        if os.path.exists(runs_path):
            md = summarize(load(runs_path), self.args.expect_fps)
            with open(os.path.join(self.out, "summary.md"), "w") as f:
                f.write(md + "\n")
            print(md)


# ---- plan ---------------------------------------------------------------------------------------------------

def plan_rounds(args):
    """{benchmark: number of rounds} from --plan ("speedometer:5,motionmark:3"); --rounds N overrides all. A benchmark
    selected by --benchmarks but not named in --plan gets 1 round."""
    kinds = args.benchmarks.split(",")
    if args.rounds:
        if args.rounds < 0:
            raise ValueError(f"--rounds must be >= 0, got {args.rounds}")
        return {k: args.rounds for k in kinds}
    out = {k: 1 for k in kinds}
    named = set()
    for part in args.plan.split(","):
        k, _, n = part.strip().partition(":")
        if k not in BENCHMARKS:
            raise ValueError(f"--plan: unknown benchmark {k!r} in {part!r} (known: {', '.join(BENCHMARKS)})")
        try:
            count = int(n) if n.strip() else 1
        except ValueError:
            raise ValueError(f"--plan: {part!r} needs a whole number of rounds") from None
        if count < 0 or count > 20:
            raise ValueError(f"--plan: {part!r}: rounds must be 0-20")
        named.add(k)
        if k in out:                # a benchmark not selected by --benchmarks is ignored
            out[k] = count
    if not any(out.values()):
        raise ValueError(f"--plan {args.plan!r} schedules nothing for --benchmarks {args.benchmarks!r}")
    return out


def schedule(args):
    """[(benchmark, round, order, browser)]: the cheapest benchmark's rounds ALL come first (round 1 of the
    expensive one never starts before the cheap one is done, so the budget can't starve it), browser order rotated
    every round of each benchmark."""
    browsers = args.browsers.split(",")
    plan = plan_rounds(args)
    out = []
    for kind in sorted(plan, key=lambda k: (BENCHMARKS[k]["estMin"], k)):
        for i in range(plan[kind]):
            rnd = args.start_round + i
            k = (rnd - 1) % len(browsers)
            order = browsers[k:] + browsers[:k]
            out += [(kind, rnd, order, name) for name in order]
    return out


def validate_args(a):
    """Clean one-line errors for bad command-line values (instead of a traceback an hour in). Returns the plan."""
    for label, names, known in (("--browsers", a.browsers, ORDER), ("--benchmarks", a.benchmarks, list(BENCHMARKS))):
        parts = names.split(",")
        bad = [n for n in parts if n not in known]
        if bad or len(set(parts)) != len(parts):
            raise ValueError(f"{label}: unknown or repeated {bad or parts} (known: {', '.join(known)})")
    if a.budget_min < 0:
        raise ValueError(f"--budget-min must be > 0 (0 = the estimate + 30 %), got {a.budget_min}")
    for label, v, n, minimum in (("--frame", a.frame, 4, 0), ("--viewport", a.viewport, 2, 300)):
        try:
            nums = [int(x) for x in v.split(",")]
        except ValueError:
            nums = []
        sizes = nums[-2:]       # w,h of --frame / --viewport
        if len(nums) != n or any(x <= minimum for x in sizes) or (label == "--frame" and min(sizes) < 300):
            raise ValueError(f"{label} {v!r}: expected {n} whole numbers" + (" (x,y,w,h, w and h >= 300)" if n == 4 else " (w,h > 300)"))
    if a.mm_fps != "auto" and a.mm_fps not in ("60", "120"):
        raise ValueError(f"--mm-fps: auto, 60 or 120, got {a.mm_fps!r}")
    if a.expect_fps is not None and not 20 <= a.expect_fps <= 240:
        raise ValueError(f"--expect-fps {a.expect_fps}: expected a refresh rate in Hz (e.g. 60)")
    if getattr(a, "no_ax", False) and "safari" in a.browsers.split(","):
        raise ValueError("--no-ax: Safari needs accessibility for its private window; leave it out of --browsers")
    kept_profiles(getattr(a, "profile", None), check=not getattr(a, "self_test", False))   # raises on a bad --profile
    if getattr(a, "aere_release", False) and not getattr(a, "aere_app", ""):
        raise ValueError("--aere-release needs --aere-app (the published app)")
    if a.jetstream_diagnostic and len(a.browsers.split(",")) != 1:
        raise ValueError("--jetstream-diagnostic runs ONE browser: pass --browsers <name>")
    return plan_rounds(a)


def run_minutes(args, kind, browser):
    """Minutes one run takes: the benchmark's own estimate, launch + settle + cooldown + quit, Safari's settle."""
    m = BENCHMARKS[kind]["estMin"] + (args.cooldown + args.settle + 12) / 60
    if browser == "safari" and not args.safari_normal:
        m += (args.safari_settle + 15) / 60       # settle after our launch + private window + address field
    if kind == "jetstream" and args.jetstream_diagnostic:
        m = args.jetstream_timeout / 60
    return m


def estimate_minutes(args):
    """(total minutes, lines): sum over the schedule of the per-run estimates."""
    total, per = 0.0, {}
    for kind, rnd, order, name in schedule(args):
        m = run_minutes(args, kind, name)
        runs, mins = per.get(kind, (0, 0.0))
        per[kind] = (runs + 1, mins + m)
        total += m
    plan = plan_rounds(args)
    lines = [f"  {k}: {plan[k]} round(s) x {len(args.browsers.split(','))} browsers = {r} runs, about {m:.0f} min"
             for k, (r, m) in per.items()]
    return total, lines


# ---- parsing --------------------------------------------------------------------------------------------------

def speed_number(s):
    """A Speedometer score as the page prints it: digits, ONE decimal ("46.8"). OCR sometimes reads the point as a
    comma ("46,8"): that is a decimal comma here, never a thousands separator. A number with no decimal is refused
    (a lost point would turn 46.8 into 468)."""
    import re
    m = re.fullmatch(r"\s*(\d{1,4})[.,](\d)\s*", s)
    return float(f"{m.group(1)}.{m.group(2)}") if m else None


def check_plausible(kind, score):
    lo, hi = PLAUSIBLE[kind]
    if score is None or not lo <= score <= hi:
        raise RuntimeError(f"implausible {BENCHMARKS[kind]['name']} score {score} (expected {lo}-{hi}): not recorded")


def number(s):
    """A plain number as a page prints it: "1,234.5" (thousands commas), "46,8" (OCR's decimal comma), "187.4".
    A comma followed by exactly three digits is a thousands separator; a lone comma otherwise is a decimal comma."""
    import re
    s = s.strip()
    if re.fullmatch(r"\d{1,3}(,\d{3})+(\.\d+)?", s):
        s = s.replace(",", "")
    elif re.fullmatch(r"\d+,\d+", s):
        s = s.replace(",", ".")
    elif not re.fullmatch(r"\d+(\.\d+)?", s):
        return None
    return float(s)


def is_details(text):
    """The summary's "Details" button as OCR may read it: Zen printed "Det1ils" (every run waited out its 301 s
    with the score on screen). Deliberately narrow, so no other word on the page ends a run early: 7 characters
    (a trailing "." or ":" is dropped), the first three exactly "det" and at most one more character off after
    OCR's usual i / l / 1 / | / ! mix-ups are treated as equal. "Det1ils", "Detai1s", "Detaiis" match;
    "Detail", "Detailed", "Retails", "Betails", "Detour" and "Details of the run" do not."""
    t = text.strip().lower().rstrip(".:")
    if len(t) != 7:
        return False
    fold = str.maketrans("1|!il", "lllll")
    t, want = t.translate(fold), "details".translate(fold)
    return t[:3] == want[:3] and sum(a != b for a, b in zip(t, want)) <= 1


def parse_speedometer_ocr(lines):
    """The summary: "Score", the big number, "± delta", "Details". The score is the tallest number below "Score"."""
    score_label = next((l for l in lines if l["text"].strip() == "Score"), None)
    if not score_label or not any(is_details(l["text"]) for l in lines):
        return None
    def head(t):    # "46.8 ± 1.2" read as one line: the score is what stands before the ±
        return t.split("±")[0]
    nums = [l for l in lines if l["y"] > score_label["y"] and speed_number(head(l["text"])) is not None]
    if not nums:
        return None
    big = max(nums, key=lambda l: l["h"])
    conf = None
    for l in lines:
        if l["y"] > big["y"] and plusminus_value(l["text"]) is not None:
            conf = plusminus_value(l["text"])
            break
    return {"score": speed_number(head(big["text"])), "confidence": conf, "text": big["text"].strip(),
            "box": (big["x"], big["y"], big["w"], big["h"])}


def score_verdict(first, second, earlier, text=None):
    """How far a Speedometer score is confirmed: "agreed" (the enlarged read gives the same value within 0.05),
    "mismatch" (it gives another value: never accepted), "repeated" (the enlarged read returned nothing, but this
    exact full-window value was read before: accepted, and the accessibility text after the run still overrides a
    different value), "unconfirmed" (the enlarged read returned nothing and the value is new). `earlier` holds
    only this run's own earlier polls (never a previous run's score). When the number's text is given
    (`text`), a repeat only counts if it was read with a decimal point: a repeated "46,8" -> 468 or "468"
    would be the same misread twice, not a confirmation."""
    import re
    if second is not None:
        return "agreed" if abs(second - first) <= 0.05 else "mismatch"
    if text is not None and not re.search(r"\d\.\d", text):
        return "unconfirmed"
    return "repeated" if first in earlier else "unconfirmed"


def speedometer_read(bb, lines, path):
    """Score and ± of a Speedometer summary screenshot. `bb` runs bbtool (Session.bb, or a plain runner for
    --reocr). The score comes from the full-window OCR; a second read of the number's own rectangle (2x, then 1x,
    then 2x with stretched contrast; the first that parses) confirms it. Round 1: "46,8" (a comma) became 468.0;
    the enlarged read said "46.8". Returns (score, confidence, notes): (None, None, notes) when the first read is
    missing or the second read disagrees; when the second returns nothing the score is returned with
    notes["crop"] = None and the caller decides (score_verdict)."""
    first = parse_speedometer_ocr(lines)
    if not first or first["score"] is None:
        return None, None, {"first": first}
    x, y, w, h = first["box"]
    second = None
    for scale, mode in ((2, "plain"), (1, "plain"), (2, "contrast")):
        crop = bb("ocrcrop", path, max(0, x - 120), max(0, y - 40), w + 240, h + 80, scale,
                  *(["contrast"] if mode == "contrast" else []))
        if isinstance(crop, dict):
            second = next((speed_number(l["text"].split("±")[0]) for l in crop.get("lines", [])
                           if speed_number(l["text"].split("±")[0]) is not None), None)
        if second is not None:
            break
    notes = {"first": first["score"], "firstText": first["text"], "crop": second}
    if second is not None and abs(second - first["score"]) > 0.05:
        return None, None, notes
    conf, how = speedometer_confidence(bb, lines, path, first)
    notes["confidenceReads"] = how
    return first["score"], conf, notes


def speedometer_confidence(bb, lines, path, first):
    """Speedometer's "± 5.3" is grey on dark grey and the full-window OCR often misses it (Aere and Safari in
    round 1). Two more reads of the strip between the score and the "Details" button (2x, plain and with
    stretched contrast; the button's bright border stays out of the crop, it spoils both). Returns the value
    when two of the three reads agree, else the only read there is, plus every read. (None when nothing reads
    it: the accessibility text after the run is the last resort.)"""
    reads = {"full": first.get("confidence")}
    details = next((l for l in lines if is_details(l["text"])), None)
    x, y, w, h = first["box"]
    bottom = y + h
    gap = (details["y"] - bottom) if details and details["y"] > bottom else h * 0.5
    cy, ch = bottom - 0.1 * h, 0.1 * h + 0.75 * gap
    for mode in ("plain", "contrast"):
        d = bb("ocrcrop", path, max(0, x - 150), max(0, cy), w + 300, ch, 2, *(["contrast"] if mode == "contrast" else []))
        reads[mode] = next((v for v in (plusminus_value(l["text"]) for l in (d.get("lines", []) if isinstance(d, dict) else []))
                            if v is not None), None)
    return pick_agreed(reads), reads


def parse_speedometer_ax(text):
    for i, t in enumerate(text):
        if t == "Score":
            nums = [number(x) for x in text[i + 1:i + 4]]
            score = next((n for n in nums if n is not None), None)
            conf = next((number(x.lstrip("± ")) for x in text[i + 1:i + 5] if x.startswith("±") and number(x.lstrip("± ")) is not None), None)
            if conf is None:     # "±" and the number as two accessibility items
                conf = next((number(text[j + 1]) for j in range(i + 1, min(i + 5, len(text) - 1)) if text[j].strip() == "±"), None)
            if score is not None:
                return {"score": score, "confidence": conf}
    return None


def parse_jetstream_ax(text):
    """#result-summary: "<score>", "Score", then "<value>", "<category>" pairs (First / Worst / Average …), then
    "<n> ms", "<category>" times."""
    for i, t in enumerate(text):
        if t == "Score" and i > 0 and number(text[i - 1]) is not None:
            sub = {}
            j = i + 1
            while j + 1 < len(text) and number(text[j]) is not None and number(text[j + 1]) is None \
                    and len(text[j + 1]) < 20:
                sub[text[j + 1]] = number(text[j])
                j += 2
            return {"score": number(text[i - 1]), "sub": sub}
    return None


def parse_jetstream_ocr(lines):
    """Fallback when the page's accessibility text is empty: the big number directly above the "Score" label."""
    for l in lines:
        if l["text"].strip() == "Score":
            above = [n for n in lines if n["y"] < l["y"] and l["y"] - n["y"] < 400 and number(n["text"]) is not None
                     and abs((n["x"] + n["w"] / 2) - (l["x"] + l["w"] / 2)) < 200]
            if above:
                big = max(above, key=lambda n: n["h"])
                return {"score": number(big["text"]), "sub": {}}
    return None


def ocr_rows(lines):
    """OCR lines grouped into rows the way `bbtool ocr` does (a line joins the row whose seed line it overlaps
    vertically by >= half the smaller height), rows top to bottom, each row left to right. Lines without a box
    (synthetic input) are one row each, in their order."""
    rows = []      # [seed, members]
    loose = []
    for i, l in enumerate(sorted((l for l in lines if "y" in l and "h" in l), key=lambda l: l["y"] + l["h"] / 2)):
        best, best_overlap = None, 0.0
        for r in rows:
            seed = r[0]
            overlap = min(l["y"] + l["h"], seed["y"] + seed["h"]) - max(l["y"], seed["y"])
            if overlap >= 0.5 * min(l["h"], seed["h"]) and overlap > best_overlap:
                best, best_overlap = r, overlap
        if best is None:
            rows.append([l, [l]])
        else:
            best[1].append(l)
    rows.sort(key=lambda r: r[0]["y"])
    out = [sorted(r[1], key=lambda l: l.get("x", 0)) for r in rows]
    for l in lines:
        if not ("y" in l and "h" in l):
            loose.append([l])
    return out + loose


def ocr_rows_sorted(lines):
    return [l for row in ocr_rows(lines) for l in row]


def row_text(row):
    return " ".join(l["text"] for l in row)


# "fp" plus at most one more character of anything: Vision read "60fps" as "60fpśłąłą" (Chrome, Images)
MM_HEAD = r"(?<![\d.,])(\d[\d,]*\.\d\d)\s*@\s*(\d+)\s*fp\S{0,8}"


def parse_motionmark_ocr(lines):
    """MotionMark's "<score> @ <fps>fps", in any reading order: first within each OCR row (left to right), then as
    a pair of separate lines (a bare score and an "@ N fps") whose vertical centres lie within half the taller
    box (Vision returned "@ 120fps" at y 368 before "3880.05" at y 369, so the old (y, x) order split them)."""
    import re
    for row in ocr_rows(lines):
        m = re.search(MM_HEAD, row_text(row))
        if m:
            return {"score": float(m.group(1).replace(",", "")), "fps": int(m.group(2))}
    nums = [l for l in lines if re.fullmatch(r"\s*\d[\d,]*\.\d\d\s*", l["text"]) and "y" in l]
    fpss = [l for l in lines if re.fullmatch(r"\s*@\s*\d+\s*fp\S{0,8}\s*", l["text"]) and "y" in l]
    pairs = []
    for n in nums:
        for f in fpss:
            dy = abs((n["y"] + n["h"] / 2) - (f["y"] + f["h"] / 2))
            if dy <= max(n["h"], f["h"]) / 2:
                pairs.append((dy, n, f))
    if pairs:
        _, n, f = min(pairs, key=lambda p: p[0])
        score = number(n["text"].strip())
        if score is not None:
            return {"score": score, "fps": int(re.search(r"\d+", f["text"]).group())}
    m = re.search(MM_HEAD, " ".join(l["text"] for l in lines))      # synthetic input without boxes
    if m:
        return {"score": float(m.group(1).replace(",", "")), "fps": int(m.group(2))}
    return None


def parse_motionmark_detail(lines, test):
    """The test's row of the results table: score, 80 % confidence interval "lo - hi", time complexity
    "x ± y%", raw complexity "x ± y ms" (OCR reads ± as +, ‡ or ÷, and may merge cells in any order)."""
    import re
    key = test.replace(" ", "").lower()
    num = r"(\d[\d,]*\.\d+)"
    pm = r"\s*[±+‡÷土]?\s*"
    found = None
    for row in ocr_rows(lines):
        t = row_text(row)
        if key in t.replace(" ", "").lower() and re.search(num + r"\s*[-–—]\s*" + num, t):
            found = t
    if not found:
        return None
    last = test.split()[-1]
    tail = found.split(last, 1)[1] if last in found else found
    out = {"text": found[:200]}
    m = re.search(num, tail)
    out["score"] = number(m.group(1)) if m else None
    m = re.search(num + r"\s*[-–—]\s*" + num, tail)
    if m:
        out["ciLow"], out["ciHigh"] = number(m.group(1)), number(m.group(2))
    raws = re.findall(num + pm + r"\d[\d.,]*\s*ms", tail)
    out["rawComplexity"] = number(raws[-1]) if raws else None
    m = re.search(num + r"\s*[±+‡÷土]\s*\d[\d.,]*\s*%", tail)
    out["timeComplexity"] = number(m.group(1)) if m else None
    return out


def mm_test_entry(score, fps, detail, target, test=None):
    """One MotionMark test with its gate: FAILED (saturated / degenerate) when the score is < 10, the raw
    complexity reads 1.00, or the 80 % confidence interval is degenerate (lower bound <= 1, or wider than 100 % of
    the score); also when the page ran at another frame rate than its target; and a Multiply test at the ceiling
    (score >= 8000, or its raw complexity more than 50 % away from the score: Chrome printed 8,325.00 in every
    round with raw complexity 261-311 and an upper CI bound of +0 %)."""
    reasons, notes = [], []
    if score is None or score < MM_MIN_TEST:
        reasons.append(f"score {score} < {MM_MIN_TEST:g}")
    if detail:
        raw, lo, hi = detail.get("rawComplexity"), detail.get("ciLow"), detail.get("ciHigh")
        if raw is not None and abs(raw - 1.0) < 0.005:
            reasons.append("raw complexity 1.00")
        if lo is not None and lo <= MM_MIN_CI_LOW:
            reasons.append(f"CI lower bound {lo:.2f} <= {MM_MIN_CI_LOW:g}")
        if lo is not None and hi is not None and score and (hi - lo) / score > MM_MAX_CI_WIDTH:
            reasons.append(f"CI {lo:.2f}-{hi:.2f} is {100 * (hi - lo) / score:.0f} % of the score (> {100 * MM_MAX_CI_WIDTH:.0f} %)")
        if test in MM_CEILING and raw is not None and score and abs(raw - score) / score > MM_RAW_GAP:
            reasons.append(f"{test} raw complexity {raw:.2f} is {100 * abs(raw - score) / score:.0f} % away from the "
                           f"score (> {100 * MM_RAW_GAP:.0f} %): at the tile cap")
        if lo is None or raw is None:
            notes.append("row partly read: " + ", ".join(k for k, v in (("CI", lo), ("raw complexity", raw)) if v is None)
                         + " unchecked")
    else:
        notes.append("results row not read: CI and raw complexity unchecked")
    if test in MM_CEILING and score is not None and score >= MM_CEILING[test]:
        reasons.append(f"{test} score {score:.2f} >= {MM_CEILING[test]:g}: at MotionMark's tile cap (ceiling)")
    if target and fps and fps != target:
        reasons.append(f"ran at {fps} fps, target {target}")
    entry = {"score": score, "fps": fps, "valid": not reasons, "reasons": reasons}
    if detail:
        entry.update({k: detail.get(k) for k in ("ciLow", "ciHigh", "rawComplexity", "timeComplexity")})
    if notes:
        entry["notes"] = notes
    return entry


def plusminus_value(text):
    """Speedometer's "± 5.3" as OCR reads it ("± 5.3", "+ 5.3", "‡ 5.3", "÷ 3.7", "土 3.7", or just "5.3")."""
    t = text.strip().lstrip("±+‡÷土 ").strip()
    return speed_number(t) if t else None


def pick_agreed(reads):
    """The value two reads agree on; else the only value there is; else None (reads disagree)."""
    vals = [v for v in reads.values() if v is not None]
    for v in vals:
        if sum(1 for w in vals if abs(w - v) < 0.05) >= 2:
            return v
    return vals[0] if len(set(vals)) == 1 else None


def jetstream_status(lines):
    """What JetStream's page shows: "running" (its "Running..." label), "done" ("Test Again" or the score
    summary), "waiting" ("Start Test"), "loading", else "unknown"."""
    texts = [l["text"].strip() for l in lines]
    if any(t.startswith("Running") for t in texts):
        return "running"
    if any("Test Again" in t or "Test again" in t for t in texts) or parse_jetstream_ocr(lines):
        return "done"
    if any("Start Test" in t for t in texts):
        return "waiting"
    if any(t.startswith("Loading") for t in texts):
        return "loading"
    return "unknown"


def assess(rec, expect_fps=None):
    """(verdict, reasons): "invalid" (error, refresh rate off the expected one, Safari not verified private, Zen in
    a Little Zen window, MotionMark frame-rate target changed mid-run), "partial" (a MotionMark run with failed
    tests: its valid tests still count like-for-like), "valid", or "skipped". Reasons starting "note:" don't
    change the verdict (e.g. older records that didn't record the window type)."""
    if "skipped" in rec:
        return "skipped", [rec["skipped"]]
    hard, notes = [], []
    if "error" in rec:
        hard.append("error: " + str(rec["error"])[:160])
    exp = expect_fps if expect_fps is not None else rec.get("refreshTarget")
    pages = rec.get("rafFpsPages") or ([rec["rafFps"]] if rec.get("rafFps") else [])
    if exp:
        off = [r for r in pages if abs(r - exp) > FPS_TOLERANCE]
        if off:
            hard.append(f"measured rAF {sorted(set(off))} Hz differs from the expected {exp} Hz by > {FPS_TOLERANCE} Hz")
    if len(set(rec.get("fpsTargets") or [])) > 1:
        hard.append(f"MotionMark frame-rate target changed between tests: {rec['fpsTargets']}")
    if rec.get("browser") == "safari":
        mode = rec.get("safariMode")
        if mode == "private":
            check = rec.get("privateCheck") or {}
            if rec.get("safariPrivateCheck", "ax") == "menu":
                ok = bool(check.get("menuItem"))
            else:
                ok = bool(check.get("markersAtOpen") or check.get("markersAfterRun"))
            if not ok and "error" not in rec:
                hard.append("Safari window not verified private (no chrome string says Private)")
        elif mode is None:
            notes.append("note: Safari window type not recorded (older harness: the owner's normal window)")
    if rec.get("browser") == "zen":
        if rec.get("zenMainWindow") is False:
            hard.append("Zen page in a Little Zen window, not the main window")
        elif "zenMainWindow" not in rec:
            notes.append("note: Zen window not recorded (older harness: Little Zen)")
    failed = []
    tests = mm_tests_of(rec)
    for k, v in tests.items():
        if not v["valid"]:
            failed.append(f"{k} failed: saturated/degenerate ({', '.join(v['reasons'])})")
    if tests and not rec.get("mmTests"):
        notes.append("note: MotionMark CI / raw complexity not recorded (score gate only; --reocr reads the shots)")
    if hard and tests and all(h.startswith("error:") for h in hard) and any(v["valid"] for v in tests.values()):
        # the run stopped early (a timeout) but its finished tests are real: PARTIAL, they count like-for-like
        return "partial", hard + failed + notes
    if hard:
        return "invalid", hard + failed + notes
    if failed:
        return "partial", failed + notes
    return "valid", notes


def mm_tests_of(rec):
    """The record's MotionMark tests, gated with the CURRENT rules: recorded tests are gated again from their saved
    score, CI, raw complexity and frame rate (so a gate added later applies to old runs); older records without
    mmTests get the score gate alone. A test that never finished has score None and stays failed."""
    if rec.get("mmTests"):
        target = rec.get("fpsTarget") or (rec.get("fpsTargets") or [None])[0]
        out = {}
        for k, e in rec["mmTests"].items():
            if e.get("score") is None:
                out[k] = e
                continue
            has_detail = any(e.get(x) is not None for x in ("ciLow", "ciHigh", "rawComplexity"))
            g = mm_test_entry(e["score"], e.get("fps"), e if has_detail else None, target, k)
            if e.get("notes") and not has_detail:
                g["notes"] = e["notes"]
            out[k] = g
        return out
    if rec.get("benchmark", "").startswith(BENCHMARKS["motionmark"]["name"]) and rec.get("sub") and "error" not in rec:
        return {k: mm_test_entry(v, None, None, None, k) for k, v in rec["sub"].items()}
    return {}


# ---- summary --------------------------------------------------------------------------------------------------

def load(path):
    if os.path.isdir(path):  # a results folder works as well as its runs.jsonl
        path = os.path.join(path, "runs.jsonl")
    with open(path) as f:
        return [json.loads(line) for line in f if line.strip()]


def fmt(values, digits):
    if not values:
        return "–"
    med = statistics.median(values)
    f = f"{{:.{digits}f}}"
    if len(values) > 1 and min(values) != max(values):
        return f"{f.format(med)} ({f.format(min(values))}–{f.format(max(values))})"
    return f.format(med)


def geomean(values):
    return round(statistics.geometric_mean(values), 2) if values else None


def summarize(rows, expect_fps=None):
    """Markdown tables. Every row is re-assessed (assess) so older records get the current gates. Only VALID runs
    give Speedometer / JetStream scores; INVALID runs are counted, never averaged in. MotionMark: per pass (60 /
    120 fps) the 8-test mean (only for runs whose 8 tests are all valid, else "n/a (k valid)") and the like-for-like
    mean over the tests that are valid in every run of every browser of that pass."""
    for r in rows:
        r["_verdict"], r["_reasons"] = assess(r, expect_fps)
    browsers = [b for b in ORDER if any(r["browser"] == b for r in rows)]
    benches = []
    for b in BENCHMARKS.values():  # "MotionMark 1.3.2 (60 fps)" and "(120 fps)" follow their benchmark
        benches += sorted({r["benchmark"] for r in rows if r["benchmark"].startswith(b["name"])},
                          key=lambda n: (len(n), n))
    mm_name = BENCHMARKS["motionmark"]["name"]
    out = ["| Benchmark (higher is better) | " + " | ".join(NAMES[b] for b in browsers) + " |",
           "|---|" + "---|" * len(browsers)]
    mm_tables = []
    for bench in benches:
        cells = []
        is_mm = bench.startswith(mm_name)
        if is_mm:
            mm_tables.append(mm_pass_table(bench, [r for r in rows if r["benchmark"] == bench], browsers))
        for b in browsers:
            mine = [r for r in rows if r["browser"] == b and r["benchmark"] == bench]
            usable = [r for r in mine if r["_verdict"] in ("valid", "partial")]
            invalid = len([r for r in mine if r["_verdict"] == "invalid"])
            note = f" ({invalid} invalid)" if invalid else ""
            if not mine:
                cells.append("–")
                continue
            if is_mm:
                full = [geomean([t["score"] for t in mm_tests_of(r).values()]) for r in usable
                        if mm_tests_of(r) and all(t["valid"] for t in mm_tests_of(r).values())
                        and len(mm_tests_of(r)) == len(MM_TESTS)]
                partial = [sum(t["valid"] for t in mm_tests_of(r).values()) for r in usable
                           if not (mm_tests_of(r) and all(t["valid"] for t in mm_tests_of(r).values()))]
                cell = (fmt(full, 2) + f" [n={len(full)}]") if full else ""
                if partial:
                    cell += ("; " if cell else "") + "n/a (" + "/".join(str(k) for k in partial) + " valid)"
                cells.append((cell or "–") + note)
                continue
            vals = [r["score"] for r in usable if r.get("score") is not None]
            kept = vals
            for kind, (lo, hi) in PLAUSIBLE.items():   # old data: a misread score is dropped, not averaged in
                if bench.startswith(BENCHMARKS[kind]["name"]):
                    kept = [v for v in vals if lo <= v <= hi]
            dropped, vals = len(vals) - len(kept), kept
            digits = 1 if bench.startswith("Speedometer") else 2
            confs = [r["confidence"] for r in usable if r.get("confidence") is not None]
            cells.append(fmt(vals, digits) + (f" [n={len(vals)}]" if vals else "")
                         + (f" ±{statistics.median(confs):.1f}" if confs and bench.startswith("Speedometer") else "")
                         + (f" ({dropped} implausible dropped)" if dropped else "") + note)
        out.append(f"| {bench} | " + " | ".join(cells) + " |")
    raf = []
    for b in browsers:
        vals = sorted({x for r in rows if r["browser"] == b for x in (r.get("rafFpsPages") or [])})
        raf.append("/".join(str(x) for x in vals) or "–")
    out.append("| Page requestAnimationFrame rate (Hz, all runs) | " + " | ".join(raf) + " |")
    win = []
    for b in browsers:
        mine = [r for r in rows if r["browser"] == b]
        if b == "safari":
            kinds = sorted({r.get("safariWindow") or ("private?" if r.get("safariMode") == "private" else "not recorded")
                            for r in mine})
        elif b == "zen":
            kinds = sorted({{True: "main", False: "Little Zen"}.get(r.get("zenMainWindow"), "not recorded") for r in mine})
        else:
            kinds = ["main"]
        win.append("/".join(kinds))
    out.append("| Window | " + " | ".join(win) + " |")
    for t in mm_tables:
        out += [""] + t
    for bench in benches:
        keys = []
        for r in rows:
            if r["benchmark"] == bench:
                keys += [k for k in (r.get("sub") or {}) if k not in keys]
        if not keys:
            continue
        out += ["", f"| {bench} detail | " + " | ".join(NAMES[b] for b in browsers) + " |",
                "|---|" + "---|" * len(browsers)]
        for k in keys:
            cells = []
            for b in browsers:
                mine = [r for r in rows if r["browser"] == b and r["benchmark"] == bench and r["_verdict"] != "invalid"]
                entries = [mm_tests_of(r).get(k) for r in mine] if bench.startswith(mm_name) else []
                entries = [e for e in entries if e]
                if entries:
                    ok = [e["score"] for e in entries if e["valid"]]
                    bad = [e for e in entries if not e["valid"]]
                    cell = fmt(ok, 2) if ok else ""
                    for e in bad:
                        cell += ("; " if cell else "") + f"{('%.2f' % e['score']) if e['score'] is not None else 'no score'} failed: saturated/degenerate ({', '.join(e['reasons'])})"
                    cells.append(cell or "–")
                else:
                    vs = [r["sub"][k] for r in mine if k in (r.get("sub") or {})]
                    cells.append(fmt(vs, 2))
            out.append(f"| {k} | " + " | ".join(cells) + " |")
    flagged = [r for r in rows if r["_verdict"] not in ("valid",) or r["_reasons"]]
    if flagged:
        out += ["", "Run validity (anything but a clean valid run):"]
        for r in flagged:
            out.append(f"- round {r['round']} {NAMES.get(r['browser'], r['browser'])} {r['benchmark']}: "
                       f"{r['_verdict'].upper()}" + (": " + "; ".join(r["_reasons"]) if r["_reasons"] else ""))
    for r in rows:
        r.pop("_verdict", None)
        r.pop("_reasons", None)
    return "\n".join(out)


def mm_pass_table(bench, rows, browsers):
    """One MotionMark pass: per browser the 8-test mean, the like-for-like mean and the valid-test count."""
    usable = [r for r in rows if r["_verdict"] in ("valid", "partial") and mm_tests_of(r)]
    present = [b for b in browsers if any(r["browser"] == b for r in usable)]
    common = [t for t in MM_TESTS if present and all(
        any(r["browser"] == b for r in usable) and all(mm_tests_of(r).get(t, {}).get("valid") for r in usable
                                                        if r["browser"] == b) for b in present)]
    out = [f"| {bench} | 8-test mean (all 8 valid) | Like-for-like mean over {len(common)} tests valid in every "
           f"browser | Valid tests per run | Runs valid / partial / invalid |",
           "|---|---|---|---|---|"]
    for b in browsers:
        mine = [r for r in rows if r["browser"] == b]
        if not mine:
            continue
        use = [r for r in usable if r["browser"] == b]
        full = [geomean([t["score"] for t in mm_tests_of(r).values()]) for r in use
                if len(mm_tests_of(r)) == len(MM_TESTS) and all(t["valid"] for t in mm_tests_of(r).values())]
        counts = [sum(t["valid"] for t in mm_tests_of(r).values()) for r in use]
        eight = (fmt(full, 2) + f" [n={len(full)}]") if full and len(full) == len(use) else \
            ("n/a (" + "/".join(str(k) for k in counts) + " valid)" if use else "–")
        like = [geomean([mm_tests_of(r)[t]["score"] for t in common]) for r in use] if common else []
        verdicts = [r["_verdict"] for r in mine]
        out.append(f"| {NAMES[b]} | {eight} | {fmt([v for v in like if v], 2) if like else '–'} | "
                   f"{'/'.join(str(k) for k in counts) or '–'} | {verdicts.count('valid')} / {verdicts.count('partial')}"
                   f" / {verdicts.count('invalid')} |")
    out.append(f"\nLike-for-like tests: {', '.join(common) or 'none'}.")
    return out


def reocr_rows(folder, rows, tool=None):
    """Read saved screenshots again (bbtool, compiled into a temporary folder unless `tool` is given; the results
    folder is not written):
      - older MotionMark records hold only the test scores: each test's shot is read for its CI and raw
        complexity, so the current gates apply;
      - a MotionMark run that stopped early (no mmTests saved by the old code): every test whose shot reads is
        rebuilt; when all 8 read, the run's error was a read failure and is moved to `errorRecovered`;
      - a Speedometer run that failed on a read (score not read consistently, or the 301 s wait with the score
        on screen): its shot (or the -timeout shot) is read with the current code; a plausible score replaces
        the error (moved to `errorRecovered`).
    Rows change in memory only. Returns {"read": MotionMark rows read, "recovered": [(browser, round, benchmark,
    what)]}."""
    import re
    import tempfile
    tmp = None
    if tool is None:
        tmp = tempfile.mkdtemp(prefix="bb-reocr-")
        tool = os.path.join(tmp, "bbtool")
        subprocess.run(["swiftc", "-O", os.path.join(HERE, "bbtool.swift"), "-o", tool], check=True)

    def bb(*a):
        d = subprocess.run([tool, *[str(x) for x in a]], capture_output=True, text=True)
        try:
            return json.loads(d.stdout)
        except ValueError:
            return {}

    def lines_of(path):
        return bb("ocr", path).get("lines", []) if path else []

    def shot(row, kind_tag, *suffixes):
        for suf in suffixes:
            path = os.path.join(folder, "shots", f"r{row['round']}-{row['browser']}-{kind_tag}{suf}.png")
            if os.path.exists(path):
                return path
        return None

    out = {"read": 0, "recovered": []}
    try:
        for r in rows:
            mm = r["benchmark"].startswith(BENCHMARKS["motionmark"]["name"])
            if r["benchmark"].startswith(BENCHMARKS["speedometer"]["name"]):
                if "error" not in r or r.get("score") is not None:
                    continue
                path = shot(r, "speedometer", "", "-timeout")
                if not path:
                    continue
                score, conf, notes = speedometer_read(bb, lines_of(path), path)
                if score is None:
                    continue
                try:
                    check_plausible("speedometer", score)
                except RuntimeError:
                    continue
                r["errorRecovered"] = r.pop("error")
                r.update({"score": score, "confidence": conf, "source": f"ocr (re-read from {os.path.basename(path)})",
                          "ocrReads": notes})
                out["recovered"].append((r["browser"], r["round"], r["benchmark"], f"{score} ± {conf}"))
                continue
            if not mm:
                continue
            m = re.search(r"\((\d+) fps\)", r["benchmark"])
            fps = int(m.group(1)) if m else None
            tests = {}
            if r.get("mmTests"):
                continue
            if r.get("sub"):
                items = [(t, r["sub"][t]) for t in MM_TESTS if t in r["sub"]]
            elif "error" in r:
                items = [(t, None) for t in MM_TESTS]       # the old code kept nothing when a test timed out
            else:
                continue
            for test, score in items:
                name = test.replace(" ", "")
                path = shot(r, "motionmark", f"-{name}") or shot(r, f"motionmark{fps}", f"-{name}")
                lines = lines_of(path)
                head = parse_motionmark_ocr(lines) if lines else None
                detail = parse_motionmark_detail(lines, test) if lines else None
                if score is None:
                    if not head:
                        if r.get("sub") is None:
                            break           # this test and the later ones never finished
                        continue
                    score = head["score"]
                elif detail and detail.get("score") is not None and abs(detail["score"] - score) > 0.01:
                    detail = None          # the shot shows another reading than the record: don't mix them
                e = mm_test_entry(score, head["fps"] if head else None, detail, fps, test)
                e.setdefault("notes", []).append("re-read from " + (os.path.basename(path) if path else "no screenshot"))
                tests[test] = e
                out["read"] += bool(detail)
            if tests:
                r["mmTests"] = tests
                if "error" in r and len(tests) == len(MM_TESTS):
                    r["errorRecovered"] = r.pop("error")
                    r["score"] = geomean([t["score"] for t in tests.values() if t["valid"]]) \
                        if all(t["valid"] for t in tests.values()) else None
                    out["recovered"].append((r["browser"], r["round"], r["benchmark"], f"{len(tests)} tests re-read"))
                elif "error" in r:
                    out["recovered"].append((r["browser"], r["round"], r["benchmark"],
                                             f"{len(tests)} of {len(MM_TESTS)} tests re-read, run stopped early"))
    finally:
        if tmp:
            shutil.rmtree(tmp, ignore_errors=True)
    return out


def self_test():
    """Pure checks of the parsers, gates, plan, Zen profile and viewport fit; launches nothing (the saved round-1
    screenshot is read with a freshly compiled bbtool: OCR of a PNG only)."""
    import re
    import tempfile
    failures = []

    def expect(label, got, want):
        if got != want:
            failures.append(f"{label}: got {got!r}, wanted {want!r}")

    def raises(label, fn):
        try:
            fn()
            failures.append(f"{label}: did not raise")
        except RuntimeError:
            pass

    # Speedometer numbers: round 1 read "46,8" and kept 468.0
    expect("comma decimal", speed_number("46,8"), 46.8)
    expect("point decimal", speed_number("59.8"), 59.8)
    expect("no decimal refused", speed_number("468"), None)
    expect("thousands refused", speed_number("1,234"), None)
    raises("468 implausible", lambda: check_plausible("speedometer", 468.0))
    check_plausible("speedometer", 46.8)
    lines = [{"text": "Score", "x": 1296, "y": 533, "w": 100, "h": 68}, {"text": "46,8", "x": 1088, "y": 1012, "w": 700, "h": 369},
             {"text": "± 3.4", "x": 1310, "y": 1285, "w": 200, "h": 80}, {"text": "Details", "x": 1322, "y": 1443, "w": 90, "h": 48}]
    got = parse_speedometer_ocr(lines)
    expect("ocr line 46,8", got and got["score"], 46.8)
    lines[1]["text"] = "468"
    expect("ocr line 468", parse_speedometer_ocr(lines), None)
    # MotionMark: the exact lines Vision returned for Aere's finished 120 fps Multiply (round 1): "@ 120fps" one
    # pixel ABOVE "3880.05", so the old (y, x) order put them apart and the run timed out
    mm_lines = [{"text": "Today", "x": 42, "y": 341, "w": 96, "h": 33},
                {"text": "@ 120fps", "x": 1297, "y": 368, "w": 395, "h": 94},
                {"text": "3880.05", "x": 902, "y": 369, "w": 366, "h": 92},
                {"text": "+ New Tab", "x": 62, "y": 415, "w": 154, "h": 25},
                {"text": "-0.47% / +0.55%", "x": 1106, "y": 457, "w": 378, "h": 46},
                {"text": "Test Name", "x": 910, "y": 623, "w": 171, "h": 34},
                {"text": "+0.55% 3876.64 + 1.76% 3872.43 + 0.95ms", "x": 1750, "y": 702, "w": 690, "h": 42},
                {"text": "Multiply", "x": 955, "y": 705, "w": 127, "h": 39},
                {"text": "3861.95 - 3901.48 -0.47%", "x": 1376, "y": 706, "w": 378, "h": 29},
                {"text": "3880.05", "x": 1089, "y": 706, "w": 137, "h": 33}]
    expect("mm 3880.05 with @ 120fps a pixel higher", parse_motionmark_ocr(mm_lines), {"score": 3880.05, "fps": 120})
    expect("mm any input order", parse_motionmark_ocr(list(reversed(mm_lines))), {"score": 3880.05, "fps": 120})
    old_order = sorted(mm_lines, key=lambda l: (l["y"], l["x"]))
    expect("old (y, x) order joined text lacked 'number @ fps'",
           re.search(MM_HEAD, " ".join(l["text"] for l in old_order)) is None, True)
    expect("mm pair without a row (separate boxes)", parse_motionmark_ocr(
        [{"text": "@ 60fps", "x": 500, "y": 100, "w": 200, "h": 90},
         {"text": "1,234.56", "x": 100, "y": 130, "w": 300, "h": 90}]), {"score": 1234.56, "fps": 60})
    d = parse_motionmark_detail(mm_lines, "Multiply") or {}
    expect("mm detail CI", (d.get("score"), d.get("ciLow"), d.get("ciHigh")), (3880.05, 3861.95, 3901.48))
    expect("mm detail complexity", (d.get("timeComplexity"), d.get("rawComplexity")), (3876.64, 3872.43))
    expect("mm Multiply 3880 valid", mm_test_entry(3880.05, 120, d, 120)["valid"], True)
    # the gates: Multiply 1.00 (saturated at 60 fps on a 120 Hz page) and Chrome's 120 fps Design 45.00
    design = parse_motionmark_detail([
        {"text": "Design", "x": 455, "y": 800, "w": 90, "h": 34}, {"text": "45.00", "x": 576, "y": 800, "w": 75, "h": 34},
        {"text": "1.00 - 210.34", "x": 808, "y": 800, "w": 176, "h": 34}, {"text": "-97.78%", "x": 1008, "y": 802, "w": 90, "h": 28},
        {"text": "+367.43%", "x": 1124, "y": 802, "w": 110, "h": 28}, {"text": "59.56 ± 149.57%", "x": 1264, "y": 800, "w": 226, "h": 34},
        {"text": "1.00 ± 7.12ms", "x": 1532, "y": 800, "w": 190, "h": 34}], "Design") or {}
    expect("design detail", (design.get("ciLow"), design.get("ciHigh"), design.get("rawComplexity")), (1.0, 210.34, 1.0))
    e = mm_test_entry(45.0, 120, design, 120)
    expect("Design 45.00 failed", e["valid"], False)
    expect("Design 45.00 reasons", [r.split(" ")[0] for r in e["reasons"]], ["raw", "CI", "CI"])
    e = mm_test_entry(1.0, 60, {"ciLow": 1.0, "ciHigh": 1.0, "rawComplexity": 1.0}, 60)
    expect("Multiply 1.00 failed", (e["valid"], e["reasons"][0]), (False, "score 1.0 < 10"))
    expect("fps mismatch fails a test", mm_test_entry(500.0, 60, {"ciLow": 490.0, "ciHigh": 510.0, "rawComplexity": 499.0}, 120)["valid"], False)
    expect("no detail: score gate only, noted", mm_test_entry(500.0, 60, None, 60)["notes"][0][:19], "results row not rea")
    expect("fps target", (fps_target(59), fps_target(61), fps_target(119), fps_target(123)), (60, 60, 120, 120))
    expect("mm url placeholder", mm_test_url("Multiply").count(FPS_PLACEHOLDER), 2)
    expect("mm url fixed", "frame-rate=60&" in mm_test_url("Multiply", 60) and "system-frame-rate=60" in mm_test_url("Multiply", 60), True)
    # the saved screenshot itself, read by the current bbtool when it can be compiled here (OCR only, no browser)
    png = "/tmp/aere-bench-results/2026-12-06-browserbench/shots/r1-aere-motionmark120-Multiply.png"
    if os.path.exists(png) and shutil.which("swiftc") and not os.path.exists(QUIET):   # no compile while a benchmark measures
        with tempfile.TemporaryDirectory() as d3:
            tool = os.path.join(d3, "bbtool")
            if subprocess.run(["swiftc", "-O", os.path.join(HERE, "bbtool.swift"), "-o", tool],
                              capture_output=True).returncode == 0:
                got = json.loads(subprocess.run([tool, "ocr", png], capture_output=True, text=True).stdout)["lines"]
                expect("saved PNG: score read", parse_motionmark_ocr(got), {"score": 3880.05, "fps": 120})
                head = [l["text"] for l in got if l["text"] in ("3880.05", "@ 120fps")][:2]
                expect("saved PNG: bbtool rows put 3880.05 before @ 120fps", head, ["3880.05", "@ 120fps"])
                dd = parse_motionmark_detail(got, "Multiply") or {}
                expect("saved PNG: detail", (dd.get("ciLow"), dd.get("ciHigh"), dd.get("rawComplexity")),
                       (3861.95, 3901.48, 3872.43))
                print("saved PNG checked with the compiled bbtool")
            else:
                failures.append("bbtool.swift did not compile")
    else:
        print("saved PNG or swiftc not here: PNG check skipped")
    # ---- 2026-12-07 rerun findings -------------------------------------------------------------------------
    # 1. "Details" read loosely (Zen: "Det1ils"), the score kept when the enlarged read returns nothing
    for t, want in (("Details", True), ("Det1ils", True), ("Detai1s", True), ("Score", False), ("Detour", False),
                    ("Details of the run", False), ("", False)):
        expect(f"is_details {t!r}", is_details(t), want)
    zen_ocr = [{"text": t, "x": 100, "y": 100 + 100 * i, "w": 300, "h": 40 + (300 if t == "46.8" else 0)}
               for i, t in enumerate(["browserbench.org", "Speedometer 3.1 Results S", "speedometer 3.1", "Score",
                                      "20", "46.8", "‡ 3.7", "Det1ils"])]   # the exact lines of r4-zen-speedometer-timeout
    got = parse_speedometer_ocr(zen_ocr)
    expect("zen Det1ils: score and ± read", got and (got["score"], got["confidence"]), (46.8, 3.7))
    expect("score_verdict agreed", score_verdict(57.1, 57.1, []), "agreed")
    expect("score_verdict mismatch", score_verdict(57.1, 46.8, []), "mismatch")
    expect("score_verdict first sight, enlarged read empty", score_verdict(57.1, None, []), "unconfirmed")
    expect("score_verdict repeated, enlarged read empty", score_verdict(57.1, None, [57.1]), "repeated")
    expect("score_verdict another value is not repeated", score_verdict(57.2, None, [57.1]), "unconfirmed")
    shot_lines = [{"text": "Score", "x": 1296, "y": 533, "w": 100, "h": 68}, {"text": "57.1", "x": 1088, "y": 1012, "w": 700, "h": 369},
                  {"text": "Details", "x": 1322, "y": 1443, "w": 90, "h": 48}]
    nothing = lambda *a: {"lines": []}        # every enlarged read comes back empty (Aere r1, Safari r3)
    sc, cf, nt = speedometer_read(nothing, shot_lines, "x.png")
    expect("empty enlarged read keeps the score for score_verdict", (sc, nt["crop"], cf), (57.1, None, None))
    sc, cf, nt = speedometer_read(lambda *a: {"lines": [{"text": "46.8", "x": 0, "y": 0, "w": 1, "h": 1}]}, shot_lines, "x.png")
    expect("a disagreeing enlarged read rejects", sc, None)
    sc, cf, nt = speedometer_read(lambda *a: {"lines": [{"text": "57.1", "x": 0, "y": 0, "w": 1, "h": 1}]}, shot_lines, "x.png")
    expect("an agreeing enlarged read accepts", (sc, nt["crop"]), (57.1, 57.1))
    expect("ax ± as two items", parse_speedometer_ax(["Score", "57.1", "±", "5.1"]), {"score": 57.1, "confidence": 5.1})
    expect("ax ± in one item", parse_speedometer_ax(["Score", "57.1", "± 5.1"]), {"score": 57.1, "confidence": 5.1})
    # 2. MotionMark's head with OCR junk after "fps" (Chrome r1 Images)
    for t in ("983.19 @ 60fpśłąłą", "983.19 @ 60fps", "983.19 @ 60 fp", "983.19 @ 60fpś"):
        expect(f"mm head {t!r}", parse_motionmark_ocr([{"text": t}]), {"score": 983.19, "fps": 60})
    expect("mm head split lines with junk", parse_motionmark_ocr(
        [{"text": "983.19", "x": 10, "y": 100, "w": 300, "h": 60}, {"text": "@ 60fpśłąłą", "x": 330, "y": 101, "w": 200, "h": 60}]),
        {"score": 983.19, "fps": 60})
    # 3. Suits' own cap
    expect("Suits cap", (MM_TEST_CAPS.get("Suits"), MM_TEST_CAPS.get("Multiply"), BENCHMARKS["motionmark"]["timeout"]), (180, None, 120))
    # 4. Multiply ceiling gate (the exact values of the 2026-12-07 run)
    for label, score, raw, lo, hi, want in (("Chrome 8,325", 8325.0, 261.8, 7904.0, 8325.0, False),
                                            ("Chrome r3", 8325.0, 300.42, 7896.0, 8325.0, False),
                                            ("Aere 7,925", 7925.0, 197.0, 2480.0, 8325.0, False),
                                            ("Safari 6,251", 6251.05, 7702.86, 5418.39, 7661.98, True),
                                            ("Zen 3,482", 3482.0, 3432.67, 3421.19, 3534.01, True)):
        e = mm_test_entry(score, 60, {"ciLow": lo, "ciHigh": hi, "rawComplexity": raw}, 60, "Multiply")
        expect(f"Multiply gate {label}", e["valid"], want)
    expect("score >= 8000 alone fails Multiply", mm_test_entry(8100.0, 60, None, 60, "Multiply")["valid"], False)
    expect("the gate is for Multiply only", mm_test_entry(8100.0, 60, {"ciLow": 8000.0, "ciHigh": 8200.0, "rawComplexity": 8050.0}, 60, "Suits")["valid"], True)
    old_row = {"round": 3, "browser": "chrome", "benchmark": "MotionMark 1.3.2 (60 fps)", "fpsTarget": 60, "rafFpsPages": [60],
               "mmTests": {"Multiply": {"score": 8325.0, "fps": 60, "valid": True, "ciLow": 7896.0, "ciHigh": 8325.0, "rawComplexity": 300.42},
                           "Suits": {"score": 5388.5, "fps": 60, "valid": True, "ciLow": 5266.52, "ciHigh": 5459.56, "rawComplexity": 5379.01}}}
    expect("--summarize re-gates a stored Multiply", [mm_tests_of(old_row)[k]["valid"] for k in ("Multiply", "Suits")], [False, True])
    expect("a run with one gated test is partial", assess(old_row)[0], "partial")
    # 6. pmset / top
    clean = "Note: No thermal warning level has been recorded\nNote: No performance warning level has been recorded\nNote: No CPU power status has been recorded\n"
    expect("pmset clean", parse_pmset_therm(clean), {"cpuSpeedLimit": None, "cpuAvailable": None, "schedulerLimit": None,
                                                    "thermalWarning": 0, "performanceWarning": 0, "throttled": False})
    hot = "CPU_Scheduler_Limit \t= 100\nCPU_Available_CPUs \t= 10\nCPU_Speed_Limit \t= 72\n"
    t = parse_pmset_therm(hot)
    expect("pmset limited", (t["cpuSpeedLimit"], t["cpuAvailable"], t["schedulerLimit"], t["throttled"]), (72, 10, 100, True))
    expect("pmset warning level", parse_pmset_therm("Thermal warning level set to 2\n")["thermalWarning"], 2)
    top = ("CPU usage: 8.8% user, 10.94% sys, 80.97% idle \nProcesses: 1\nCPU usage: 11.29% user, 4.24% sys, 84.46% idle\n")
    expect("top: second sample", parse_top_idle(top), 84.46)
    expect("top: nothing", parse_top_idle(""), None)
    # 7. Zen's graphics prefs from a quit profile
    with tempfile.TemporaryDirectory() as zp:
        with open(os.path.join(zp, "prefs.js"), "w") as fh:
            fh.write('user_pref("gfx.canvas.accelerated", true);\nuser_pref("browser.startup.page", 1);\n'
                     'user_pref("gfx.webrender.all", false);\nuser_pref("layers.acceleration.disabled", false);\n')
        open(os.path.join(zp, "compatibility.ini"), "w").close()
        gi = zen_gfx_info(zp)
        expect("zen gfx prefs", gi["prefs"], {"gfx.canvas.accelerated": "true", "gfx.webrender.all": "false",
                                              "layers.acceleration.disabled": "false"})
        expect("zen gfx files", gi["files"], ["compatibility.ini"])
        expect("zen gfx no prefs.js", "prefsError" in zen_gfx_info(os.path.join(zp, "nope")), True)
    # QA of the 2026-12-07 fixes
    for t, want in (("Detail", False), ("Retails", False), ("Detailed", False), ("Betails", False), ("Details:", True),
                    ("Details.", True), ("Detai1s", True), ("Deta|ls", True), ("Details Details", False), ("Re-run", False),
                    ("DETAILS", True)):
        expect(f"QA is_details {t!r}", is_details(t), want)
    expect("repeated needs a decimal point in the read", score_verdict(468.0, None, [468.0], "468"), "unconfirmed")
    expect("repeated with a decimal point", score_verdict(46.8, None, [46.8], "46.8"), "repeated")
    expect("a previous run's score is not in this run's list", score_verdict(46.8, None, [], "46.8"), "unconfirmed")
    for txt, want in (("3880.05 @ 120fps", (3880.05, 120)), ("3880.05 @ 60fpśłąłą", (3880.05, 60)),
                      ("3880.05 @ 60fps1234.56", (3880.05, 60)), ("12.34 @ 60 fp5 99.99 @ 30fps", (12.34, 60)),
                      ("1,234.50 @ 60fps", (1234.5, 60)), ("1234.5 @ 60fps", None)):
        got = parse_motionmark_ocr([{"text": txt, "x": 0, "y": 0, "w": 10, "h": 10}])
        expect(f"QA MM_HEAD {txt!r}", got and (got["score"], got["fps"]), want)
    ok = lambda sc, raw: mm_test_entry(sc, 60, {"ciLow": 1000.0, "ciHigh": 1100.0, "rawComplexity": raw}, 60, "Multiply")["valid"]
    expect("Multiply 7999.99 passes", ok(7999.99, 7999.0), True)
    expect("Multiply exactly 8000 fails", ok(8000.0, 8000.0), False)
    expect("Multiply raw 0 fails", ok(1000.0, 0.0), False)
    expect("Multiply raw missing is only a note", mm_test_entry(1000.0, 60, {"ciLow": 900.0, "ciHigh": 1100.0}, 60, "Multiply")["valid"], True)
    expect("Multiply score 0 fails", mm_test_entry(0.0, 60, {"ciLow": 1.0, "ciHigh": 2.0, "rawComplexity": 5.0}, 60, "Multiply")["valid"], False)
    expect("Multiply score None fails", mm_test_entry(None, 60, None, 60, "Multiply")["valid"], False)
    expect("Multiply gate at exactly 50 % passes", ok(1000.0, 1500.0), True)
    # old rows without `system` / `zenGfx` / `mmTests` still summarize
    md = summarize([{"round": 1, "browser": "zen", "benchmark": "Speedometer 3.1", "score": 40.0, "confidence": 2.0}])
    expect("summarize a row without system / zenGfx", "40.0" in md, True)
    # zen_gfx_info: garbled, non-UTF-8 and huge prefs.js
    with tempfile.TemporaryDirectory() as zp:
        with open(os.path.join(zp, "prefs.js"), "wb") as fh:
            fh.write(b'user_pref("gfx.a", "\xff\xfe");\n\x00\x01garbage\nuser_pref("layers.b", ' + b"x" * 100000 + b');\n')
            fh.write(b"user_pref(\"gfx.c%d\", 1);\n" * 3)
        gi = zen_gfx_info(zp)
        expect("zen gfx non-UTF-8 does not raise", isinstance(gi["prefs"], dict), True)
        expect("zen gfx long values are cut", all(len(v) <= 200 for v in gi["prefs"].values()), True)
        with open(os.path.join(zp, "prefs.js"), "wb") as fh:
            fh.write(b'user_pref("gfx.n", 1);\n' * 400000)     # ~10 MB: read bounded, 200 prefs at most
        expect("zen gfx huge prefs.js bounded", len(zen_gfx_info(zp)["prefs"]) <= 200, True)
        os.remove(os.path.join(zp, "prefs.js"))
        os.mkdir(os.path.join(zp, "prefs.js"))      # a directory where the file should be
        expect("zen gfx prefs.js is a directory", "prefsError" in zen_gfx_info(zp), True)
    expect("zen gfx profile None", "prefsError" in zen_gfx_info(None), True)
    import inspect
    expect("monitor never samples the system while measuring", "note_system" in inspect.getsource(Session.monitor), False)
    # the saved screenshots of the 2026-12-07 run (small crops under tools/bench/fixtures), read with a freshly
    # compiled bbtool: OCR of images only, no browser. Skipped while a benchmark holds QUIET.
    fx = os.path.join(HERE, "fixtures")
    if shutil.which("swiftc") and os.path.isdir(fx) and not os.path.exists(QUIET):
        with tempfile.TemporaryDirectory() as d5:
            tool = os.path.join(d5, "bbtool")
            if subprocess.run(["swiftc", "-O", os.path.join(HERE, "bbtool.swift"), "-o", tool], capture_output=True).returncode == 0:
                def bbrun(*a):
                    try:
                        return json.loads(subprocess.run([tool, *[str(x) for x in a]], capture_output=True, text=True).stdout)
                    except ValueError:
                        return {}
                for fname, want_score, want_pm in (("speedometer-aere-r1.jpg", 57.1, 5.1), ("speedometer-safari-r3.jpg", 46.2, 3.6),
                                                   ("speedometer-zen-r1-detiils.jpg", 46.9, 3.8)):
                    path = os.path.join(fx, fname)
                    ln = bbrun("ocr", path).get("lines", [])
                    sc, cf, nt = speedometer_read(bbrun, ln, path)
                    expect(f"fixture {fname}: score", sc, want_score)
                    if sc is not None:
                        expect(f"fixture {fname}: accepted", score_verdict(sc, nt["crop"], [sc]) in ("agreed", "repeated"), True)
                    expect(f"fixture {fname}: ± (OCR crops)", cf, want_pm)
                path = os.path.join(fx, "motionmark-chrome-r1-images.jpg")
                ln = bbrun("ocr", path).get("lines", [])
                expect("fixture chrome Images head", parse_motionmark_ocr(ln), {"score": 983.19, "fps": 60})
                dd = parse_motionmark_detail(ln, "Images") or {}
                expect("fixture chrome Images detail", (dd.get("ciLow"), dd.get("ciHigh"), dd.get("rawComplexity")), (966.10, 994.48, 984.34))
                print("2026-12-07 fixtures checked with the compiled bbtool")
            else:
                failures.append("bbtool.swift did not compile (fixtures)")
    else:
        print("fixture OCR checks skipped (no swiftc, no fixtures, or a benchmark holds QUIET)")
    # Speedometer's grey ± as OCR reads it
    for text, want in (("± 5.3", 5.3), ("+ 2.2", 2.2), ("‡ 4.5", 4.5), ("÷ 3.7", 3.7), ("5.3", 5.3), ("4L.I", None),
                       ("‡ L.L", None), ("", None)):
        expect(f"plusminus {text!r}", plusminus_value(text), want)
    expect("agreed", pick_agreed({"full": None, "plain": 2.2, "contrast": 2.2}), 2.2)
    expect("two of three", pick_agreed({"full": 4.5, "plain": 4.5, "contrast": 5.5}), 4.5)
    expect("only one", pick_agreed({"full": None, "plain": 3.7, "contrast": None}), 3.7)
    expect("disagree", pick_agreed({"full": None, "plain": 3.7, "contrast": 3.1}), None)
    # JetStream page status
    expect("js running", jetstream_status([{"text": "Running..."}]), "running")
    expect("js done", jetstream_status([{"text": "Test Again"}]), "done")
    expect("js waiting", jetstream_status([{"text": "Start Test"}]), "waiting")
    # validity
    base = {"browser": "aere", "benchmark": "Speedometer 3.1", "round": 1, "score": 50.0, "rafFpsPages": [60]}
    expect("valid", assess(dict(base), 60)[0], "valid")
    expect("refresh rate off", assess(dict(base, rafFpsPages=[60, 120]), 60)[0], "invalid")
    expect("within 3 Hz", assess(dict(base, rafFpsPages=[61, 63, 57]), 60)[0], "valid")
    expect("no --expect-fps: no check", assess(dict(base, rafFpsPages=[120]))[0], "valid")
    expect("recorded refreshTarget used", assess(dict(base, rafFpsPages=[120], refreshTarget=60))[0], "invalid")
    sp = dict(base, browser="safari", safariMode="private", safariPrivateCheck="ax")
    expect("safari private unverified", assess(dict(sp, privateCheck={"menuItem": "New Private Window", "markersAtOpen": []}))[0], "invalid")
    expect("safari private verified", assess(dict(sp, privateCheck={"menuItem": "New Private Window", "markersAtOpen": ["AXButton.desc=Private"]}))[0], "valid")
    expect("safari menu check", assess(dict(sp, safariPrivateCheck="menu", privateCheck={"menuItem": "New Private Window"}))[0], "valid")
    expect("safari normal fallback", assess(dict(base, browser="safari", safariMode="normal"))[0], "valid")
    expect("zen little window", assess(dict(base, browser="zen", zenMainWindow=False))[0], "invalid")
    expect("zen main", assess(dict(base, browser="zen", zenMainWindow=True))[0], "valid")
    mmrec = {"browser": "chrome", "benchmark": "MotionMark 1.3.2 (60 fps)", "round": 1,
             "sub": dict(zip(MM_TESTS, [1.0, 45000, 6000, 60000, 90000, 900, 700, 5000]))}
    expect("mm legacy score gate", assess(mmrec)[0], "partial")
    expect("mm target changed", assess(dict(mmrec, fpsTargets=[60, 120]))[0], "invalid")
    # signed-in profile templates: Chrome-style (Local State at the top) and Dia-style (everything in "User Data")
    with tempfile.TemporaryDirectory() as d6:
        def touch(*parts):
            os.makedirs(os.path.join(d6, *parts[:-1]), exist_ok=True)
            open(os.path.join(d6, *parts), "w").close()
        touch("dia", "User Data", "Local State")
        touch("dia", "User Data", "Default", "Cookies")
        touch("dia", "User Data", "Default", "Cache", "data_0")
        touch("dia", "User Data", "Default", "Current Session")
        touch("dia", "User Data", "SingletonLock")
        touch("dia", "User Data", "GrShaderCache", "x")
        touch("chrome", "Local State")
        touch("chrome", "Profile 1", "History")
        touch("chrome", "Profile 1", "Login Data")
        touch("empty", "Default", "Cookies")
        spec = [f"dia={d6}/dia", f"chrome={d6}/chrome"]
        expect("templates: Dia's User Data counts", sorted(kept_profiles(spec, check=True)), ["chrome", "dia"])
        try:
            kept_profiles([f"dia={d6}/empty"], check=True)
            expect("template without Local State refused", "accepted", "refused")
        except ValueError:
            expect("template without Local State refused", "refused", "refused")
        copy_profile_template(f"{d6}/dia", f"{d6}/out-dia")
        ud = os.path.join(d6, "out-dia", "User Data")
        expect("dia copy keeps sign-in", [os.path.exists(os.path.join(ud, *x)) for x in
                                          (("Local State",), ("Default", "Cookies"))], [True, True])
        expect("dia copy drops caches, sessions, locks", [os.path.lexists(os.path.join(ud, *x)) for x in
               (("Default", "Cache"), ("Default", "Current Session"), ("SingletonLock",), ("GrShaderCache",))],
               [False, False, False, False])
        copy_profile_template(f"{d6}/chrome", f"{d6}/out-chrome")
        expect("chrome copy: history gone, logins kept",
               [os.path.exists(os.path.join(d6, "out-chrome", "Profile 1", x)) for x in ("History", "Login Data")],
               [False, True])
        expect("template itself untouched", os.path.exists(os.path.join(d6, "dia", "User Data", "Default", "Cache")), True)

    # Zen profile: home page, main-window frame, routing file away from Little Zen
    with tempfile.TemporaryDirectory() as d4:
        write_zen_profile(d4, "http://127.0.0.1:1/go?id=z", {"x": 1, "y": 2, "w": 1400, "h": 1000})
        js = open(os.path.join(d4, "user.js")).read()
        expect("zen homepage", 'user_pref("browser.startup.homepage", "http://127.0.0.1:1/go?id=z");' in js, True)
        expect("zen startup page", 'user_pref("browser.startup.page", 1);' in js, True)
        blob = open(os.path.join(d4, "zen-space-routing.jsonlz4"), "rb").read()
        expect("zen routing decodes", json.loads(unmozlz4(blob)), ZEN_ROUTING)
        expect("xulstore main window only", list(json.load(open(os.path.join(d4, "xulstore.json")))
                                                  ["chrome://browser/content/browser.xhtml"]), ["main-window"])
    # Firefox profile: the same home page and frame as Zen, its first-run prefs, no Zen-only pieces
    with tempfile.TemporaryDirectory() as d5:
        write_gecko_profile("firefox", d5, "http://127.0.0.1:1/go?id=f", {"x": 1, "y": 2, "w": 1400, "h": 1000})
        js = open(os.path.join(d5, "user.js")).read()
        expect("firefox homepage", 'user_pref("browser.startup.homepage", "http://127.0.0.1:1/go?id=f");' in js, True)
        expect("firefox startup page", 'user_pref("browser.startup.page", 1);' in js, True)
        for line in ('user_pref("browser.shell.checkDefaultBrowser", false);',
                     'user_pref("browser.aboutwelcome.enabled", false);',
                     'user_pref("startup.homepage_welcome_url", "");',
                     'user_pref("datareporting.policy.firstRunURL", "");',
                     'user_pref("app.update.disabledForTesting", true);',
                     'user_pref("browser.sessionstore.resume_from_crash", false);'):
            expect(f"firefox user.js {line[11:50]}", line in js, True)
        expect("firefox no zen prefs", "zen." in js, False)
        expect("firefox no routing file", os.path.exists(os.path.join(d5, "zen-space-routing.jsonlz4")), False)
        expect("firefox xulstore frame", json.load(open(os.path.join(d5, "xulstore.json")))
               ["chrome://browser/content/browser.xhtml"]["main-window"]["width"], "1400")
        keys = [k for k, _ in FIREFOX_PREFS]
        expect("firefox prefs not repeated", len(keys), len(set(keys)))
        expect("zen prefs keep zen.*", {("zen.welcome-screen.seen", "true"), ("zen.browser-toolbar.enabled", "false"),
                                        ("zen.developer-mode.show-callout", "false")} <= set(ZEN_PREFS), True)
    expect("gecko exe firefox", gecko_exe("firefox"), "/Applications/Firefox.app/Contents/MacOS/firefox")
    expect("gecko exe zen", gecko_exe("zen"), "/Applications/Zen.app/Contents/MacOS/zen")
    expect("firefox known", ("firefox" in ORDER, NAMES.get("firefox"), ORDER.index("firefox") == ORDER.index("zen") + 1),
           (True, "Firefox", True))
    expect("firefox has no Little Zen gate", assess(dict(base, browser="firefox"))[0], "valid")
    for n in (0, 14, 15, 270, 300):     # literal-length encodings around 15 and 255
        expect(f"mozlz4 round trip {n}", unmozlz4(mozlz4(b"x" * n)), b"x" * n)
    # rows grouping
    expect("row of the score", row_text(ocr_rows(mm_lines)[1]), "+ New Tab 3880.05 @ 120fps")
    expect("mm", parse_motionmark_ocr([{"text": "1.00 @ 60fps"}]), {"score": 1.0, "fps": 60})
    expect("mm no decimals", parse_motionmark_ocr([{"text": "100 @ 60fps"}]), None)
    expect("mm big", parse_motionmark_ocr([{"text": "MotionMark score 6414.52 @ 120 fps"}]), {"score": 6414.52, "fps": 120})
    # JetStream
    ax = ["JetStream 3.0", "187.4", "Score", "182.1", "First", "190.0", "Worst", "30 ms", "Startup"]
    expect("jetstream ax score", (parse_jetstream_ax(ax) or {}).get("score"), 187.4)
    expect("jetstream ocr", (parse_jetstream_ocr([{"text": "187.4", "x": 900, "y": 300, "w": 300, "h": 120},
                                                   {"text": "Score", "x": 980, "y": 440, "w": 100, "h": 30}]) or {}).get("score"), 187.4)
    raises("jetstream implausible", lambda: check_plausible("jetstream", 0.4))
    # URLs
    expect("jetstream url", BENCHMARKS["jetstream"]["url"].endswith("?startDelay=2000"), True)
    expect("mm url", "test-name=%5EMultiply%24" in mm_test_url("Multiply"), True)
    # plan and estimate
    class A:  # stands in for the parsed arguments
        pass
    a = A()
    a.benchmarks, a.browsers, a.plan, a.rounds = DEFAULT_BENCHMARKS, "aere,safari,chrome,zen", DEFAULT_PLAN, 0
    a.cooldown, a.settle, a.motionmark_mode, a.start_round = 6, 8, "tests", 1
    a.safari_normal, a.safari_settle, a.jetstream_diagnostic, a.jetstream_timeout = False, SAFARI_SETTLE, False, 900
    expect("plan", plan_rounds(a), {"speedometer": 5, "motionmark": 3})
    total, _ = estimate_minutes(a)
    print(f"default plan estimate: {total:.0f} min")
    if not 120 <= total <= 165:
        failures.append(f"default plan estimate {total:.0f} min is far from ~2 h 20 min")
    sched = schedule(a)
    kinds_in_order = [k for k, *_ in sched]
    expect("cheap benchmark first: every Speedometer run before any MotionMark run",
           kinds_in_order, ["speedometer"] * 20 + ["motionmark"] * 12)
    expect("order rotated each round", [o[0] for k, rnd, o, n in sched if n == o[0]][:3], ["aere", "safari", "chrome"])
    expect("MotionMark round 1 starts with aere again", [o[0] for k, rnd, o, n in sched if k == "motionmark"][0], "aere")
    expect("jetstream not in the default plan", "jetstream" in plan_rounds(a), False)
    b2 = A()
    b2.__dict__.update(a.__dict__)
    b2.benchmarks, b2.plan = "speedometer,jetstream", "speedometer:2"
    expect("selected but unnamed benchmark gets 1 round", plan_rounds(b2), {"speedometer": 2, "jetstream": 1})
    # the Aere matcher compares real paths (an app under a symlinked folder)
    with tempfile.TemporaryDirectory() as d:
        real = os.path.join(d, "real", "Aere Browser Dev.app", "Contents", "MacOS")
        os.makedirs(real)
        open(os.path.join(real, "Aere Browser Dev"), "w").close()
        os.symlink(os.path.join(d, "real"), os.path.join(d, "link"))
        s = Session.__new__(Session)
        s.args = A()
        s.args.aere_app = os.path.join(d, "link", "Aere Browser Dev.app")      # as given on the command line
        match = s.aere_match()
        expect("symlinked app matches its real ps path", match(os.path.join(real, "Aere Browser Dev")), True)
        expect("other process", match("/usr/bin/true"), False)
        # viewport fit against a fake browser: window 1400x1000 gives a page 240 narrower and 106 shorter (Safari)
        class FakeServer:
            viewports = {}
        for label, off, min_w in (("safari-like", (240, 106), 0), ("chrome-like", (0, 87), 0), ("refuses", (240, 106), 1500)):
            win = {"id": 7, "x": 100.0, "y": 50.0, "w": 1400.0, "h": 1000.0}
            fs = FakeServer()
            fs.viewports = {"g": (int(win["w"] - off[0]), int(win["h"] - off[1]), time.time())}
            sess = Session.__new__(Session)
            sess.server = fs
            sess.viewport = {"w": 1160, "h": 850}
            sess.frame = {"x": 100, "y": 50, "w": 1400, "h": 1000}

            def bb(*args, win=win, fs=fs, off=off, min_w=min_w, **kw):
                if args[0] == "windows":
                    return [dict(win)]
                if args[0] == "setframe":
                    x, y, w, h = (float(v) for v in args[3:7])
                    win.update(x=x, y=y, w=max(w, min_w), h=h)
                    fs.viewports["g"] = (int(win["w"] - off[0]), int(win["h"] - off[1]), time.time() + 0.01)
                return {}
            sess.bb = bb
            sess.page_viewport = lambda gid, after, timeout=6, s=sess: (
                fs.viewports["g"][:2] if fs.viewports["g"][2] > after else None)
            try:
                w2, via = sess.fit_viewport(1, dict(win), "g")
                got = fs.viewports["g"][:2]
                expect(f"fit {label}", got, (1160, 850) if min_w == 0 else None)
            except RuntimeError as e:
                if min_w == 0:
                    failures.append(f"fit {label} raised {e}")
    # number parsing on odd strings
    for text, want in (("46,8", 46.8), ("1,234.5", 1234.5), ("1,234", 1234.0), ("187.4", 187.4), ("1.234,5", None),
                       ("4 6.8", None), ("—", None), ("", None), ("468", 468.0), ("46.8 ± 1.2", None), ("nan", None),
                       ("-3", None), ("1e5", None)):
        expect(f"number({text!r})", number(text), want)
    for text, want in (("46,8", 46.8), ("46.8", 46.8), ("1.234,5", None), ("4 6.8", None), ("—", None), ("", None),
                       ("468", None), ("46.8 ± 1.2", None), ("046.8", 46.8), ("12345.6", None), (" 46.8 ", 46.8)):
        expect(f"speed_number({text!r})", speed_number(text), want)
    # a score and its delta on ONE line ("46.8 ± 1.2"); an empty line must not crash the confidence scan
    one = [{"text": "Score", "x": 1, "y": 10, "w": 5, "h": 5}, {"text": "46.8 ± 1.2", "x": 1, "y": 50, "w": 9, "h": 90},
           {"text": "", "x": 1, "y": 60, "w": 1, "h": 1}, {"text": "Details", "x": 1, "y": 200, "w": 5, "h": 5}]
    expect("one-line score", (parse_speedometer_ocr(one) or {}).get("score"), 46.8)
    expect("ocr without Details", parse_speedometer_ocr(one[:3]), None)
    expect("ocr empty", parse_speedometer_ocr([]), None)
    expect("mm thousands comma", parse_motionmark_ocr([{"text": "1,234.56 @ 60 fps"}]), {"score": 1234.56, "fps": 60})
    expect("mm european refused", parse_motionmark_ocr([{"text": "1.234,56 @ 60 fps"}]), None)
    expect("mm empty", parse_motionmark_ocr([]), None)
    expect("jetstream ocr comma", (parse_jetstream_ocr([{"text": "187,4", "x": 900, "y": 300, "w": 300, "h": 120},
                                                        {"text": "Score", "x": 980, "y": 440, "w": 100, "h": 30}]) or {}).get("score"), 187.4)
    # plausible-range edges (inclusive) and non-numbers
    for kind, (lo, hi) in PLAUSIBLE.items():
        check_plausible(kind, lo)
        check_plausible(kind, hi)
        for bad in (lo - 0.1, hi + 0.1, None, float("nan"), float("inf")):
            raises(f"{kind} {bad} implausible", lambda bad=bad, kind=kind: check_plausible(kind, bad))
    # plan / argument parsing
    def plan_of(plan, **kw):
        b = A()
        b.benchmarks, b.rounds, b.plan = kw.get("benchmarks", "speedometer,jetstream,motionmark"), kw.get("rounds", 0), plan
        return plan_rounds(b)
    def value_error(label, fn):
        try:
            fn()
            failures.append(f"{label}: did not raise")
        except ValueError:
            pass
    expect("plan 2", plan_of("speedometer:2,jetstream:0,motionmark")["speedometer"], 2)
    expect("plan bare name", plan_of("speedometer,jetstream:0,motionmark:0")["speedometer"], 1)
    expect("plan not selected ignored", plan_of("speedometer:1,jetstream:1", benchmarks="speedometer"), {"speedometer": 1})
    expect("--rounds overrides", plan_of("garbage", rounds=2)["jetstream"], 2)
    for label, bad in (("typo", "jetstrem:1"), ("text count", "speedometer:x"), ("negative", "speedometer:-1"),
                       ("huge", "speedometer:999"), ("empty", ""), ("all zero", "speedometer:0,jetstream:0,motionmark:0")):
        value_error(f"plan {label}", lambda bad=bad: plan_of(bad))
    value_error("negative rounds", lambda: plan_of(DEFAULT_PLAN, rounds=-1))
    def args_for(**kw):
        b = A()
        b.browsers, b.benchmarks, b.plan, b.rounds = "aere,safari,chrome,zen", DEFAULT_BENCHMARKS, DEFAULT_PLAN, 0
        b.budget_min, b.frame, b.viewport, b.mm_fps, b.expect_fps = 100, "100,50,1400,1000", DEFAULT_VIEWPORT, "auto", 60
        b.jetstream_diagnostic = False
        for k, v in kw.items():
            setattr(b, k, v)
        return b
    validate_args(args_for())
    for label, kw in (("browser typo", {"browsers": "aere,firefx"}), ("repeated browser", {"browsers": "aere,aere"}),
                      ("benchmark typo", {"benchmarks": "speedometer,jet"}),
                      ("budget negative", {"budget_min": -5}), ("frame short", {"frame": "100,50,1400"}),
                      ("frame text", {"frame": "a,b,c,d"}), ("frame tiny", {"frame": "0,0,100,100"}),
                      ("viewport text", {"viewport": "wide,tall"}), ("viewport one number", {"viewport": "1160"}),
                      ("mm-fps", {"mm_fps": "90"}), ("expect-fps", {"expect_fps": 5}),
                      ("diagnostic with 2 browsers", {"jetstream_diagnostic": True, "browsers": "aere,safari"})):
        value_error(f"args {label}", lambda kw=kw: validate_args(args_for(**kw)))
    # which processes may be touched: only new ones carrying OUR needle (profile path / --skip-onboarding)
    global args_of
    real_args_of = args_of
    cmd = {101: "/Applications/Zen.app/Contents/MacOS/zen -profile /Users/me/Library/Application Support/zen",   # owner's, new
           102: "/Applications/Zen.app/Contents/MacOS/zen -profile /tmp/b/profiles/zen-1 -new-instance",         # ours
           103: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",                                  # owner's
           104: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome --user-data-dir=/tmp/b/profiles/chrome-1",
           105: "/tmp/x y/Aere Browser Dev.app/Contents/MacOS/Aere Browser Dev",                                 # owner's launch
           106: "/tmp/x y/Aere Browser Dev.app/Contents/MacOS/Aere Browser Dev --skip-onboarding"}
    args_of = lambda pid: cmd.get(pid, "")
    try:
        rows = [(1, "/usr/bin/true"), (100, "/Applications/Zen.app/Contents/MacOS/zen"),
                (101, "/Applications/Zen.app/Contents/MacOS/zen"), (102, "/Applications/Zen.app/Contents/MacOS/zen"),
                (103, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
                (104, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
                (105, "/tmp/x y/Aere Browser Dev.app/Contents/MacOS/Aere Browser Dev"),
                (106, "/tmp/x y/Aere Browser Dev.app/Contents/MacOS/Aere Browser Dev")]
        zen = lambda c: c == "/Applications/Zen.app/Contents/MacOS/zen"
        chrome = lambda c: c == "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        expect("zen strays: ours only", Session.new_matching(zen, {100}, "/tmp/b/profiles/zen-1", rows), [102])
        expect("chrome strays: ours only", Session.new_matching(chrome, set(), "/tmp/b/profiles/chrome-1", rows), [104])
        expect("pid already there is never new", Session.new_matching(zen, {100, 101, 102}, "/tmp/b/profiles/zen-1", rows), [])
        expect("no match, no pid", Session.new_matching(zen, set(), "/tmp/b/profiles/zen-9", rows), [])
        with tempfile.TemporaryDirectory() as d2:
            app = os.path.join(d2, "x y", "Aere Browser Dev.app")
            os.makedirs(os.path.join(app, "Contents", "MacOS"))
            s2 = Session.__new__(Session)
            s2.args = A()
            s2.args.aere_app = app
            m2 = s2.aere_match()
            macos = os.path.realpath(os.path.join(app, "Contents", "MacOS"))
            cmd[201], cmd[202] = macos + "/Aere Browser Dev", macos + "/Aere Browser Dev --skip-onboarding"
            rows2 = [(201, macos + "/Aere Browser Dev"), (202, macos + "/Aere Browser Dev"),
                     (203, macos + "-other/Aere Browser Dev")]   # a sibling folder with the same prefix
            expect("spaces in the app path; owner's launch spared; sibling folder not matched",
                   Session.new_matching(m2, set(), AERE_NEEDLE, rows2), [202])
    finally:
        args_of = real_args_of
    # the owner's Safari is never quit; one we started is. Fake windows / bb record every call.
    for owner_safari, expect_quit in ((True, False), (False, True)):
        calls = []
        sess = Session.__new__(Session)
        sess.safari_was_running, sess.safari_is_ours = owner_safari, not owner_safari
        sess.started = [] if owner_safari else [os.getpid()]
        w = {"id": 5, "pid": os.getpid(), "layer": 0, "x": 1.0, "y": 2.0, "w": 1160.0, "h": 900.0, "title": "t"}
        sess.windows = lambda w=w: [w, dict(w, id=6, x=500.0)]     # another window elsewhere (not the same frame)
        sess.window_by_id = lambda wid, w=w: w
        sess.bb = lambda *args, calls=calls, **kw: calls.append(args[0]) or {}
        sess.frame = {"x": 1, "y": 2, "w": 1160, "h": 900}
        real_sleep, real_alive = time.sleep, globals()["alive"]
        time.sleep = lambda *_: None
        globals()["alive"] = lambda pid: False
        try:
            sess.quit("safari", os.getpid(), {5})
        finally:
            time.sleep, globals()["alive"] = real_sleep, real_alive
        expect(f"safari quit called (owner's={owner_safari})", "quit" in calls, expect_quit)
        expect(f"safari window closed (owner's={owner_safari})", "close" in calls, True)
        # another window with the same frame -> the close is skipped
        sess.windows = lambda w=w: [w, dict(w, id=6)]
        expect("close skipped when the frame is shared", sess.frame_is_unique(w), False)
    # run_one end to end against fakes (no browser): MotionMark with one saturated test, Safari private + Speedometer
    def fake_session(name, raf, markers, mm_scores=None):
        sess = Session.__new__(Session)
        sess.args = A()
        sess.args.__dict__.update(dict(mm_fps="auto", motionmark_mode="tests", expect_fps=60, settle=8, settle_test=2,
                                       safari_private_check="ax", cooldown=0, poll=0))
        sess.frame, sess.started, sess.safari_private, sess.out = {"x": 1, "y": 2, "w": 3, "h": 4}, [], True, "/nonexistent"
        pages = iter(range(100))

        def go(nm, root, to, label, settle, first, rec, our_windows):
            rec.setdefault("rafFpsPages", []).append(raf)
            rec.setdefault("rafFps", raf)
            if FPS_PLACEHOLDER in to:
                rec.setdefault("fpsTargets", []).append(fps_target(raf))
            if nm == "safari":
                rec["safariWindow"] = "private"
                rec.setdefault("privateCheck", {"menuItem": "New Private Window", "markersAtOpen": markers})
            sess.cur_wid = 7
            return 42, next(pages)
        sess.go = go
        scores = iter(mm_scores or [])

        def monitor(nm, root, wid, kind, rec, check, **kw):
            if kind == "motionmark":
                sc = next(scores)
                det = {"ciLow": sc * 0.99 if sc > 1 else 1.0, "ciHigh": sc * 1.01 if sc > 1 else 1.0,
                       "rawComplexity": sc}
                return {"score": sc, "fps": fps_target(raf), "detail": det}
            return {"score": 50.0, "confidence": 2.2, "notes": {}}
        sess.monitor = monitor
        sess.quit = lambda *a, **k: None
        sess.window_by_id = lambda wid: {"x": 1, "y": 2, "w": 3, "h": 4}
        sess.bb = lambda *a, **k: {"markers": markers}
        sess.read_ax = lambda *a, **k: []
        return sess
    real_log = globals()["log"]
    real_sample = globals()["system_sample"]
    globals()["log"] = lambda *a: None
    globals()["system_sample"] = lambda: {"idlePct": 91.5, "therm": parse_pmset_therm("")}
    try:
        r = fake_session("chrome", 60, [], [1.0] + [500.0] * 7).run_one(1, "chrome", "motionmark")
        expect("mm fake: label from the page's target", r["benchmark"], "MotionMark 1.3.2 (60 fps)")
        expect("mm fake: one failed test -> no 8-test mean", (r["score"], r["scoreNote"]), (None, "n/a (7 valid)"))
        expect("mm fake: partial", r["validity"]["verdict"], "partial")
        caps = []
        fs = fake_session("chrome", 60, [], [500.0] * 8)
        inner = fs.monitor
        fs.monitor = lambda *a, **k: (caps.append(k.get("cap")), inner(*a, **k))[1]
        fs.run_one(1, "chrome", "motionmark")
        expect("per-test caps passed to the monitor", caps, [None] * 7 + [180])
        # 5. a timeout in test 4 keeps tests 1-3 and notes test 4
        fs = fake_session("chrome", 60, [], [500.0] * 8)
        inner2, n_calls = fs.monitor, [0]

        def dying(*a, **k):
            n_calls[0] += 1
            if n_calls[0] == 4:
                raise RuntimeError("timed out after 121 s")
            return inner2(*a, **k)
        fs.monitor = dying
        r = fs.run_one(1, "chrome", "motionmark")
        expect("timeout keeps finished tests", (list(r["mmTests"]), [v["valid"] for v in r["mmTests"].values()]),
               (MM_TESTS[:4], [True, True, True, False]))
        expect("timeout: sub holds the finished scores", list(r["sub"]), MM_TESTS[:3])
        expect("timeout: partial, not invalid", r["validity"]["verdict"], "partial")
        expect("system before / after in the record", sorted(r["system"]), ["after", "before", "idleMeanPct", "idleMinPct", "idleSamples"])
        expect("system sampled between tests only (3 finished tests)", len(r["system"]["idleSamples"]), 3)
        expect("system idle recorded", r["system"]["before"]["idlePct"], 91.5)
        # a timeout in test 1: nothing valid -> INVALID, never partial
        fs = fake_session("chrome", 60, [], [500.0] * 8)
        fs.monitor = lambda *a, **k: (_ for _ in ()).throw(RuntimeError("timed out after 121 s"))
        r = fs.run_one(1, "chrome", "motionmark")
        expect("timeout at test 1 is invalid", (r["validity"]["verdict"], [v["valid"] for v in r["mmTests"].values()]), ("invalid", [False]))
        # pmset / top raising never breaks a run
        globals()["system_sample"] = lambda: (_ for _ in ()).throw(OSError("no top"))
        r = fake_session("chrome", 60, [], [500.0] * 8).run_one(1, "chrome", "motionmark")
        expect("system_sample raising: the run still finishes", r["validity"]["verdict"], "valid")
        globals()["system_sample"] = lambda: {"idlePct": None, "therm": None}
        r = fake_session("chrome", 60, [], [500.0] * 8).run_one(1, "chrome", "motionmark")
        expect("system_sample all None: the run still finishes", r["validity"]["verdict"], "valid")
        globals()["system_sample"] = lambda: {"idlePct": 91.5, "therm": parse_pmset_therm("")}
        r = fake_session("aere", 120, [], [500.0] * 8).run_one(1, "aere", "motionmark")
        expect("mm fake: 120 Hz page at --expect-fps 60 is invalid", r["validity"]["verdict"], "invalid")
        expect("mm fake: target 120", (r["fpsTarget"], r["score"]), (120, 500.0))
        r = fake_session("safari", 60, ["AXButton.desc=Private Browsing"]).run_one(1, "safari", "speedometer")
        expect("safari fake: valid private", (r["validity"]["verdict"], r["safariMode"], r["refreshTarget"]),
               ("valid", "private", 60))
        r = fake_session("safari", 60, []).run_one(1, "safari", "speedometer")
        expect("safari fake: unverified private is invalid", r["validity"]["verdict"], "invalid")
    finally:
        globals()["log"] = real_log
        globals()["system_sample"] = real_sample
    # the saved round-1 data summarizes: 468.0 dropped, no crash on a row without a score
    saved = "/tmp/aere-bench-results/2026-12-06-part2/runs.jsonl"
    if os.path.exists(saved):
        md = summarize(load(saved) + [{"round": 1, "browser": "aere", "benchmark": "JetStream 3.0", "error": "x"}])
        expect("zen 468 dropped", "468" not in md.split("\n")[2], True)
    expect("summarize empty", summarize([]).count("|") > 0, True)
    for f in failures:
        print("FAIL", f)
    print("self-test:", "FAILED" if failures else "ok")
    return 1 if failures else 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--aere-app", default="")
    ap.add_argument("--aere-keep-storage", action="store_true",
                    help="don't wipe the bench app's storage around each launch (downloaded and compiled filter lists "
                         "stay, as in daily use); the first launch still starts from whatever is there")
    ap.add_argument("--aere-arg", action="append", default=[],
                    help="extra launch argument for Aere (repeatable), e.g. --aere-arg=--blocklist-urls= for no filter lists")
    ap.add_argument("--aere-release", action="store_true",
                    help="--aere-app is the PUBLISHED app (e.g. /Applications/Aere Browser.app): its storage is wiped "
                         "around each launch by aere-release-storage.sh, which refuses unless `stash` moved the "
                         "owner's data aside first (`restore` puts it back after the session)")
    ap.add_argument("--profile", action="append", default=[], metavar="NAME=DIR",
                    help="start this Chromium browser from a copy of a signed-in profile folder (caches, history and "
                         "sessions left out) instead of an empty one, e.g. --profile dia=~/aere-bench-profiles/dia")
    ap.add_argument("--browsers", default="aere,safari,chrome,zen",
                    help="comma list of " + ",".join(ORDER) + " (default aere,safari,chrome,zen)")
    ap.add_argument("--benchmarks", default=DEFAULT_BENCHMARKS,
                    help="default speedometer,motionmark (JetStream gets its own session)")
    ap.add_argument("--plan", default=DEFAULT_PLAN,
                    help="rounds per benchmark, e.g. speedometer:5,motionmark:3 (the default); the cheapest "
                         "benchmark's rounds all run first")
    ap.add_argument("--rounds", type=int, default=0, help="run every benchmark this many rounds (overrides --plan)")
    ap.add_argument("--expect-fps", type=int, default=None,
                    help="display refresh rate the session expects (e.g. 60): a run whose page measured a "
                         "requestAnimationFrame rate more than 3 Hz away is INVALID (default: no check)")
    ap.add_argument("--mm-fps", default="auto",
                    help="MotionMark frame-rate target: auto (the page's rAF rounded to 60/120, the official "
                         "runner's behaviour; default) or a fixed 60 / 120 for diagnostics")
    ap.add_argument("--safari-normal", action="store_true",
                    help="run Safari in a normal window (fallback when the private window does not work)")
    ap.add_argument("--safari-settle", type=int, default=SAFARI_SETTLE,
                    help="seconds after launching Safari before a run (its pinned tabs load)")
    ap.add_argument("--safari-private-check", choices=["ax", "menu"], default="ax",
                    help="ax: the window's chrome must say Private (default); menu: New Private Window pressed and "
                         "a new window appeared is enough")
    ap.add_argument("--probe-safari-private", action="store_true",
                    help="open Safari once, make a private window through accessibility, load a local page, print "
                         "what proves it private, close it; no benchmark")
    ap.add_argument("--viewport", default=DEFAULT_VIEWPORT,
                    help="page size w,h every browser is brought to (the window is resized by the difference)")
    ap.add_argument("--jetstream-timeout", type=int, default=BENCHMARKS["jetstream"]["timeout"])
    ap.add_argument("--jetstream-start-grace", type=int, default=150,
                    help="seconds after which a JetStream page whose CPU never went busy is called not started")
    ap.add_argument("--jetstream-ocr-every", type=int, default=30,
                    help="seconds between OCR looks at JetStream's page (Running... / Test Again / score)")
    ap.add_argument("--jetstream-diagnostic", action="store_true",
                    help="JetStream on ONE browser (--browsers x), 30 min cap, a screenshot every 60 s, CPU trace")
    ap.add_argument("--budget-min", type=int, default=0,
                    help="no new run starts after this many minutes (default 0 = the estimate + 30 %%)")
    ap.add_argument("--dry-run", action="store_true", help="print the plan and its time estimate; launch nothing")
    ap.add_argument("--self-test", action="store_true", help="check the parsers, gates and plan; launch nothing")
    ap.add_argument("--start-round", type=int, default=1, help="number of the first round (to add rounds)")
    ap.add_argument("--out", default="/tmp/aere-bench/browserbench")
    ap.add_argument("--frame", default="100,50,1400,1000", help="window x,y,w,h in points (top-left origin)")
    ap.add_argument("--settle", type=int, default=8, help="seconds between launch and the benchmark")
    ap.add_argument("--settle-test", type=int, default=2, help="seconds before each further MotionMark test")
    ap.add_argument("--poll", type=float, default=3)
    ap.add_argument("--cooldown", type=int, default=6)
    ap.add_argument("--motionmark-mode", choices=["tests", "official"], default="tests")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--no-ax", action="store_true",
                    help="run without Accessibility (Screen Recording alone): Aere, Chrome, Zen and Firefox only; windows keep "
                         "their launch size (no fit to --viewport, the page size is recorded), no raise, OCR only")
    ap.add_argument("--max-quiet-wait", type=int, default=0,
                    help="minutes to wait for other builds / E2E runs to end before starting anyway (0: wait for good); "
                         "records then carry busyAtStart")
    ap.add_argument("--summarize", metavar="RUNS_JSONL")
    ap.add_argument("--reocr", action="store_true",
                    help="with --summarize: re-read older MotionMark screenshots for CI / raw complexity")
    ap.add_argument("--bbtool", metavar="PATH", help="with --reocr: an already compiled bbtool (else it is compiled)")
    ap.add_argument("--summary-out", metavar="FILE", help="with --summarize: also write the tables to FILE")
    a = ap.parse_args()
    if a.self_test:
        sys.exit(self_test())
    if a.jetstream_diagnostic:
        a.benchmarks, a.plan, a.rounds = "jetstream", "jetstream:1", 0
        a.jetstream_timeout = max(a.jetstream_timeout, 1800)
    if not a.summarize:
        try:
            validate_args(a)
        except ValueError as e:
            sys.exit(f"error: {e}")
        est, est_lines = estimate_minutes(a)
        if not a.budget_min:
            a.budget_min = int(est * 1.3 + 0.999)
    if a.dry_run:
        print("plan:", plan_rounds(a), "browsers:", a.browsers, "| MotionMark frame rate:", a.mm_fps,
              "| expect fps:", a.expect_fps, "| Safari:", "normal window" if a.safari_normal else
              f"private window ({a.safari_private_check} check), {a.safari_settle} s settle after our launch")
        print("order:", " -> ".join(f"{k}:r{rnd}" for k, rnd, o, n in schedule(a) if n == o[0]))
        print("\n".join(est_lines))
        print(f"estimated total: {est:.0f} min; budget {a.budget_min} min (no new run starts after it). Per run: "
              f"Speedometer ~{BENCHMARKS['speedometer']['estMin']} min, MotionMark ~{BENCHMARKS['motionmark']['estMin']}"
              f" min per browser per pass, JetStream ~{BENCHMARKS['jetstream']['estMin']} min (unconfirmed), plus "
              f"launch / settle / cooldown; hung runs are capped: Speedometer {BENCHMARKS['speedometer']['timeout']} s, "
              f"JetStream {a.jetstream_timeout} s, a MotionMark test {BENCHMARKS['motionmark']['timeout']} s "
              f"({', '.join(f'{t} {c} s' for t, c in MM_TEST_CAPS.items())})")
        sys.exit(0)
    if a.summarize:
        rows = load(a.summarize)
        if a.reocr:
            folder = a.summarize if os.path.isdir(a.summarize) else os.path.dirname(a.summarize)
            res = reocr_rows(folder, rows, a.bbtool or None)
            print(f"re-read {res['read']} MotionMark result rows from screenshots; recovered runs:", file=sys.stderr)
            for b, rnd, bench, what in res["recovered"]:
                print(f"  round {rnd} {b} {bench}: {what}", file=sys.stderr)
        md = summarize(rows, a.expect_fps)
        print(md)
        if a.summary_out:
            with open(a.summary_out, "w") as f:
                f.write(md + "\n")
        sys.exit(0)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda *_: sys.exit(128 + 15))
    s = Session(a)
    if a.check:
        sys.exit(0 if s.check() else 1)
    if a.probe_safari_private:
        sys.exit(s.probe_safari_private())
    if "aere" in a.browsers.split(",") and not os.path.exists(a.aere_app):
        sys.exit("--aere-app is required when aere is benchmarked")
    if a.aere_app:
        a.aere_app = os.path.realpath(a.aere_app)
    s.run()
