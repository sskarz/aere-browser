#!/usr/bin/env python3 -I
"""Cross-browser benchmark: Aere vs Safari vs Chrome vs Zen on the same local page set (M17).

  tools/bench/bench.py --aere-app <path to .app> [--browsers aere,safari,chrome,zen] [--runs 4] [--out DIR]
                       [--max-tabs 30|60|100]

Per browser and run (browsers interleaved inside each run, run 1 is a warm-up and is reported but not used for
medians):
  1. cold start: time from launching the browser with /launch to that page's first contentful paint;
  2. 10 tabs (5 articles + 4 dashboards + launch page): settle 20 s, then memory, then 45 s idle CPU / wakeups /
     energy;
  3. 30 tabs (20 more): settle 20 s, memory, 45 s idle;
  4. the JS + DOM workload in a new front tab;
  (optional, --max-tabs 60|100) more tabs in the same 2:1 article/dashboard mix up to 60 (and 100): settle 20 s,
     memory, 45 s idle at each step;
  5. quit (SIGTERM, then SIGKILL after 15 s).

Memory and CPU are summed over every process the browser is responsible for (tools/bench/procstat.c). Chrome and
Zen use throwaway profiles under the output folder; Aere is a separate ".bench" build with its own bundle id and
storage; Safari is the owner's Safari (no throwaway profile exists; WebDriver is off), so the localhost pages land
in its history. Nothing leaves 127.0.0.1.
"""
import argparse
import json
import os
import signal
import socket
import statistics
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
ZEN = "/Applications/Zen.app/Contents/MacOS/zen"


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Bench:
    def __init__(self, args):
        self.args = args
        self.out = os.path.abspath(args.out)
        os.makedirs(self.out, exist_ok=True)
        self.results_file = os.path.join(self.out, "beacons.jsonl")
        self.port = free_port()
        self.base = f"http://127.0.0.1:{self.port}"
        self.procstat = os.path.join(self.out, "procstat")
        subprocess.run(["clang", "-O2", "-o", self.procstat, os.path.join(HERE, "procstat.c")], check=True)
        self.server = subprocess.Popen([sys.executable, "-I", os.path.join(HERE, "bench_server.py"), str(self.port),
                                        self.results_file])
        time.sleep(1)
        self.records = []

    # ---- beacons -------------------------------------------------------------------------------------------
    def beacons(self, **match):
        if not os.path.exists(self.results_file):
            return []
        out = []
        with open(self.results_file) as f:
            for line in f:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if all(str(r.get(k)) == str(v) for k, v in match.items()):
                    out.append(r)
        return out

    def wait_beacons(self, count, timeout, **match):
        end = time.time() + timeout
        while time.time() < end:
            found = self.beacons(**match)
            if len(found) >= count:
                return found
            time.sleep(0.25)
        return self.beacons(**match)

    # ---- processes ----------------------------------------------------------------------------------------
    def stat(self, root):
        out = subprocess.run([self.procstat, str(root)], capture_output=True, text=True).stdout
        d = json.loads(out)
        d.pop("processes", None)
        return d

    def stat_full(self, root):
        out = subprocess.run([self.procstat, str(root)], capture_output=True, text=True).stdout
        return json.loads(out)

    @staticmethod
    def kind_of(name, pid, root):
        if pid == root:
            return "app"
        if any(k in name for k in ("WebContent", "Renderer", "plugin-container", "contentproc", "Web Content")):
            return "content"
        if "GPU" in name or "gpu" in name:
            return "gpu"
        if "Networking" in name or "NetworkService" in name or "Network" in name or "socket" in name.lower():
            return "networking"
        return "other"

    def breakdown(self, a, b, root, dt):
        """Per process kind between two full procstat samples: count, CPU %, wakeups/s (idle exits and interrupts kept
        apart), energy mW. Content processes are split into the busiest one ("contentBusiest", normally the page in
        front) and the rest summed ("contentOthers", the hidden pages). A pid missing from the first sample counts from 0."""
        before = {p["pid"]: p for p in a["processes"]}
        rows = {}
        content = []
        for p in b["processes"]:
            old = before.get(p["pid"])
            # A pid that was reused by another process between the samples (different name, or counters that went down)
            # counts from 0, never as a negative delta.
            if old is None or old["name"] != p["name"] or p["cpuNs"] < old["cpuNs"]:
                old = {"cpuNs": 0, "idleWakeups": 0, "interruptWakeups": 0, "energyNJ": 0}
            d = {"cpuNs": p["cpuNs"] - old["cpuNs"], "idleWakeups": p["idleWakeups"] - old["idleWakeups"],
                 "interruptWakeups": p["interruptWakeups"] - old["interruptWakeups"],
                 "energyNJ": p["energyNJ"] - old["energyNJ"]}
            kind = self.kind_of(p["name"], p["pid"], root)
            if kind == "content":
                content.append(d)
                continue
            self.add_row(rows, kind, d)
        content.sort(key=lambda d: d["cpuNs"], reverse=True)
        for i, d in enumerate(content):
            self.add_row(rows, "contentBusiest" if i == 0 else "contentOthers", d)
        out = {}
        for kind, r in rows.items():
            out[kind] = {"count": r["count"], "cpuPercent": round(100 * r["cpuNs"] / 1e9 / dt, 2),
                         "idleWakeupsPerSec": round(r["idleWakeups"] / dt, 1),
                         "interruptWakeupsPerSec": round(r["interruptWakeups"] / dt, 1),
                         "energyMilliwatts": round(r["energyNJ"] / 1e6 / dt, 1)}
        return out

    @staticmethod
    def add_row(rows, kind, d):
        r = rows.setdefault(kind, {"count": 0, "cpuNs": 0, "idleWakeups": 0, "interruptWakeups": 0, "energyNJ": 0})
        r["count"] += 1
        for k in ("cpuNs", "idleWakeups", "interruptWakeups", "energyNJ"):
            r[k] += d[k]

    def idle_window(self, root, seconds):
        a = self.stat_full(root)
        t0 = time.time()
        time.sleep(seconds)
        b = self.stat_full(root)
        dt = time.time() - t0
        return {
            "seconds": round(dt, 1),
            "cpuPercent": round(100 * (b["cpuNs"] - a["cpuNs"]) / 1e9 / dt, 2),
            # idleWakeupsPerSec = package idle exits (ri_pkg_idle_wkups), kept as before. It reads far lower than
            # Activity Monitor's wakeups, which are interruptWakeupsPerSec (ri_interrupt_wkups): sum them to compare.
            "idleWakeupsPerSec": round((b["idleWakeups"] - a["idleWakeups"]) / dt, 1),
            "interruptWakeupsPerSec": round((b["interruptWakeups"] - a["interruptWakeups"]) / dt, 1),
            "energyMilliwatts": round((b["energyNJ"] - a["energyNJ"]) / 1e6 / dt, 1),
            "processes": b["count"],
            "breakdown": self.breakdown(a, b, root, dt),
        }

    # ---- browsers -----------------------------------------------------------------------------------------
    def url(self, path, name, run, i=0):
        return f"{self.base}{path}?b={name}&run={run}&i={i}"

    def aere_app(self, name):
        # "aere" is the build under test; "aerebase" is an older build (--aere-base-app) measured in the same session.
        return self.args.aere_base_app if name == "aerebase" else self.args.aere_app

    def launch(self, name, url):
        if name == "safari":
            subprocess.run(["open", "-a", "Safari", url], check=True)
            return self.find_root(lambda: self.pgrep_exact("Safari"))
        if name == "chrome":
            profile = os.path.join(self.out, "chrome-profile")
            p = subprocess.Popen([CHROME, f"--user-data-dir={profile}", "--no-first-run",
                                  "--no-default-browser-check", "--disable-sync", url],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return p.pid
        if name == "zen":
            profile = os.path.join(self.out, "zen-profile")
            os.makedirs(profile, exist_ok=True)
            with open(os.path.join(profile, "user.js"), "w") as f:
                for k, v in [("browser.shell.checkDefaultBrowser", "false"),
                             ("browser.startup.page", "1"),
                             ("browser.startup.homepage", '"about:blank"'),
                             ("browser.aboutwelcome.enabled", "false"),
                             ("zen.welcome-screen.seen", "true"),
                             ("browser.startup.homepage_override.mstone", '"ignore"'),
                             ("datareporting.policy.dataSubmissionEnabled", "false"),
                             ("toolkit.telemetry.reportingpolicy.firstRun", "false"),
                             ("app.update.auto", "false"),
                             ("browser.sessionstore.resume_from_crash", "false")]:
                    f.write(f'user_pref("{k}", {v});\n')
            p = subprocess.Popen([ZEN, "-profile", profile, "-new-instance", url],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return p.pid
        if name.startswith("aere"):
            # A fresh start every run, like Chrome's and Zen's throwaway profiles: Aere restores the last session's
            # windows and Today tabs, so a previous run's 30 tabs would otherwise come back.
            subprocess.run([os.path.join(HERE, "cleanup-bench-app.sh")], stdout=subprocess.DEVNULL)
            subprocess.run(["open", "-n", "-a", self.aere_app(name), url, "--args", "--skip-onboarding",
                            "--external-links-as-tabs"] + self.args.aere_args.split(), check=True)
            exe = os.path.join(self.aere_app(name), "Contents", "MacOS")
            return self.find_root(lambda: self.pgrep_full(exe))
        raise ValueError(name)

    def open_tab(self, name, url):
        if name == "safari":
            subprocess.run(["open", "-g", "-a", "Safari", url], check=True)
        elif name == "chrome":
            subprocess.run([CHROME, f"--user-data-dir={os.path.join(self.out, 'chrome-profile')}", url],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
        elif name == "zen":
            subprocess.run([ZEN, "-profile", os.path.join(self.out, "zen-profile"), "-new-tab", url],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
        elif name.startswith("aere"):
            subprocess.run(["open", "-g", "-a", self.aere_app(name), url], check=True)

    @staticmethod
    def pgrep_exact(name):
        out = subprocess.run(["pgrep", "-x", name], capture_output=True, text=True).stdout.split()
        return int(out[0]) if out else None

    @staticmethod
    def pgrep_full(pattern):
        out = subprocess.run(["pgrep", "-f", pattern], capture_output=True, text=True).stdout.split()
        return int(out[0]) if out else None

    @staticmethod
    def find_root(fn, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            pid = fn()
            if pid:
                return pid
            time.sleep(0.1)
        raise RuntimeError("browser did not start")

    @staticmethod
    def alive(pid):
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False

    def quit(self, root):
        try:
            os.kill(root, signal.SIGTERM)
        except OSError:
            return
        end = time.time() + 15
        while time.time() < end and self.alive(root):
            time.sleep(0.25)
        if self.alive(root):
            os.kill(root, signal.SIGKILL)
        time.sleep(3)

    # ---- one run ------------------------------------------------------------------------------------------
    def run_one(self, name, run):
        rec = {"browser": name, "run": run}
        t0 = time.time()
        root = self.launch(name, self.url("/launch", name, run))
        found = self.wait_beacons(1, 60, kind="launch", b=name, run=run)
        rec["coldStartMs"] = round(found[0]["paintedAt"] - t0 * 1000) if found else None
        time.sleep(3)
        if name in ("chrome", "zen"):
            # The process we started may be a launcher that hands over; the real root is the browser process.
            rec["rootPid"] = root
        tabs = [("/article", k) for k in range(1, 6)] + [("/app", k) for k in range(1, 5)]
        for path, k in tabs:
            self.open_tab(name, self.url(path, name, run, k))
            time.sleep(0.6)
        loaded10 = self.wait_beacons(9, 60, b=name, run=run)
        rec["pagesReported10"] = len([b for b in loaded10 if b["kind"] in ("article", "app")])
        loads = [b["load"] for b in loaded10 if b["kind"] == "article" and b.get("load")]
        rec["articleLoadMsMedian"] = round(statistics.median(loads), 1) if loads else None
        time.sleep(20)
        rec["mem10"] = self.stat(root)
        rec["idle10"] = self.idle_window(root, 45)
        more = [("/article", k) for k in range(6, 21)] + [("/app", k) for k in range(5, 10)]
        for path, k in more:
            self.open_tab(name, self.url(path, name, run, k))
            time.sleep(0.6)
        loaded30 = self.wait_beacons(29, 90, b=name, run=run)
        rec["pagesReported30"] = len([b for b in loaded30 if b["kind"] in ("article", "app")])
        time.sleep(20)
        rec["mem30"] = self.stat(root)
        rec["idle30"] = self.idle_window(root, 45)
        self.open_tab(name, self.url("/workload", name, run))
        work = self.wait_beacons(1, 180, kind="workload", b=name, run=run)
        rec["workload"] = {"total": round(work[0]["total"], 1),
                           "medians": {k: round(v, 2) for k, v in work[0]["medians"].items()},
                           "visible": work[0].get("visible")} if work else None
        rec["ua"] = (found[0]["ua"] if found else None)
        # Optional larger steps (--max-tabs 60 / 100), after the workload so the default steps stay as they were.
        # Same mix as the first 30: two articles for every dashboard. The workload tab stays open (one more tab).
        opened = {"/article": 20, "/app": 9}
        for target in (60, 100):
            if self.args.max_tabs < target:
                break
            while opened["/article"] + opened["/app"] < target - 1:
                path = "/app" if (opened["/article"] + opened["/app"]) % 3 == 2 else "/article"
                opened[path] += 1
                self.open_tab(name, self.url(path, name, run, opened[path]))
                time.sleep(0.6)
            loaded = self.wait_beacons(target - 1, 120 + target, b=name, run=run)
            rec[f"pagesReported{target}"] = len([b for b in loaded if b["kind"] in ("article", "app")])
            time.sleep(20)
            rec[f"mem{target}"] = self.stat(root)
            rec[f"idle{target}"] = self.idle_window(root, 45)
        self.quit(root)
        return rec

    def run(self):
        browsers = self.args.browsers.split(",")
        for run in range(self.args.start_run, self.args.start_run + self.args.runs):
            for name in browsers:
                print(f"==> run {run} {name}", flush=True)
                try:
                    rec = self.run_one(name, run)
                except Exception as e:  # keep going: one browser's trouble mustn't lose the night
                    rec = {"browser": name, "run": run, "error": repr(e)}
                self.records.append(rec)
                with open(os.path.join(self.out, "runs.jsonl"), "a") as f:
                    f.write(json.dumps(rec) + "\n")
                print("    " + json.dumps({k: rec.get(k) for k in ("coldStartMs", "pagesReported10", "pagesReported30",
                                                                   "error")}), flush=True)
                time.sleep(10)
        self.server.terminate()


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--aere-app", required=False, default="")
    ap.add_argument("--aere-base-app", default="", help="an older Aere build, measured as browser 'aerebase'")
    ap.add_argument("--browsers", default="aere,safari,chrome,zen")
    ap.add_argument("--runs", type=int, default=4)
    ap.add_argument("--start-run", type=int, default=1, help="number of the first run (to add runs to a folder)")
    ap.add_argument("--out", default="/tmp/aere-bench/run")
    ap.add_argument("--aere-args", default="", help="extra launch arguments for both Aere builds "
                    "(e.g. --hibernation-threshold-seconds=60)")
    ap.add_argument("--max-tabs", type=int, default=30, choices=(30, 60, 100),
                    help="also measure memory and idle at 60 (and 100) tabs, after the workload")
    Bench(ap.parse_args()).run()
