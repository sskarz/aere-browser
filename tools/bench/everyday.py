#!/usr/bin/env python3 -I
"""The nightly's everyday workflows: tonight's Aere against an earlier one, on real websites, with the same steps every night.

  everyday.py --new APP [--before APP] --out DIR [--history FILE] [--budget-min 45]
  everyday.py --report DIR [--history FILE]      # the table again from what a run's folder holds; measures nothing
  everyday.py --self-test

Every run gets its own dated folder in --out. It ends with 1 when it has nothing to compare.

APP is a copy from build-bench-app.sh, never an installed Aere. Websites and the network change from night to night, so the two
builds are measured minutes apart and compared with each other; the history only says how far two builds usually differ, and
holds the plain numbers for a look over weeks.

One round of one build (about 18 minutes): realworld.py's `launch` (from another app's link, and with the last session),
`tabops` (new tab, tab switch, new window), `loads` of two sites, and its `--workflows everyday`. What is kept: delays as seen on the
screen, CPU time, energy, the graphics chip's power, highest memory, bytes written to disk, wakeups.

What differs by more than usual is measured once more, the builds in the other order, as far as the time allows. It counts as
worse or better only when both rounds agree; what couldn't be measured twice is listed as not sure.
"""
import argparse
import hashlib
import json
import math
import os
import plistlib
import signal
import statistics
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import realworld as rw  # noqa: E402

PLAN = "launch:1,tabops:1,loads:1,workflows:1"
SITES = "wikipedia,theverge"
DELAYS = ("launch-link", "launch-window", "launch-restore", "newtab", "switch", "newwindow")
# measure: (from a workflow's record, unit, smallest difference worth a word, as a share, and in its unit)
MEASURES = {
    "cpu": (lambda r: r["process"]["cpuSeconds"], "s", 0.10, 1.0),
    "energy": (lambda r: r["process"]["energyJ"], "J", 0.10, 2.0),
    "graphics power": (lambda r: r["power"].get("gpu_power"), "W", 0.20, 0.05),
    "highest memory": (lambda r: r["peakFootprintMB"], "MB", 0.10, 50),
    "written to disk": (lambda r: r["process"]["diskWrittenMB"], "MB", 0.30, 10),
    "wakeups": (lambda r: r["process"]["idleWakeupsPerSec"] + r["process"]["interruptWakeupsPerSec"], "/s", 0.20, 30),
}
DELAY_LIMITS = ("ms", 0.12, 25)       # a recording has a frame every 17 ms
BENCH_ID = "com.sanskarthapa.Aere-Browser.dev.bench"       # what build-bench-app.sh makes: storage of its own
PART_MIN = 2.5                        # the longest part (launch, tabops, loads or one workflow) with its launch and quit
WAIT_MIN = 5                          # for another benchmark, a build or mains power, for each build
CLEANUP_S = 60
STOP = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
KEPT_NIGHTS = 21
ENOUGH_NIGHTS = 5                     # before that the fixed shares above decide alone


def numbers(runs):
    """{"part: measure": value} of the runs that count."""
    ok = [r for r in runs if r.get("validity", {}).get("verdict") in ("VALID", "PARTIAL")]
    out = {}
    delays, _ = rw.ardia_values(ok)
    for row in DELAYS:
        if delays[row].get("aere"):
            out[f"delay: {row}"] = statistics.median(delays[row]["aere"])
    for r in ok:
        for one in r.get("loads", []):
            if rw.load_ok(one) and "SpeedIndex" in one:
                out[f"page: {one['site']}, {one['visit']} visit"] = one["SpeedIndex"]
        if r.get("suite") == "workflows" and not r.get("error"):
            for name, (value, *_) in MEASURES.items():
                v = value(r)
                if v is not None:
                    out[f"{r['workflow']}: {name}"] = v
    return out


def limits(key):
    return MEASURES[key.split(": ", 1)[1]][1:] if not key.startswith(("delay: ", "page: ")) else DELAY_LIMITS


def ratios(history, key):
    """How tonight's build stood to the one before it on earlier nights (natural logarithm)."""
    out = []
    for night in history[-KEPT_NIGHTS:]:
        new, before = night.get("new", {}).get(key), (night.get("before") or {}).get(key)
        if new and before and new > 0 and before > 0:
            out.append(math.log(new / before))
    return out


def differs(key, new, before, history):
    """The change as a share when it is more than usual, else None."""
    if before is None or new is None:
        return None
    _, share, least = limits(key)
    usual = ratios(history, key)
    if len(usual) >= ENOUGH_NIGHTS:
        middle = statistics.median(usual)
        share = max(share / 2, math.exp(3 * 1.4826 * statistics.median(abs(r - middle) for r in usual)) - 1)
    if abs(new - before) < least:
        return None
    if before == 0:                   # something from nothing: no share to tell, the smallest difference decides
        return math.inf
    ratio = new / before              # twice as much and half as much are equally far
    return ratio - 1 if ratio >= 1 + share or ratio <= 1 / (1 + share) else None


def compare(rounds, history):
    """rounds: [(new, before)] as numbers() gives them. ({key: [change per round]} on which both rounds agree,
    {key: change} seen in the first round and not measured again with both builds)."""
    agreed, unsure = {}, {}
    for k, v in rounds[0][0].items():
        change = differs(k, v, rounds[0][1].get(k), history)
        if change is None:
            continue
        if len(rounds) == 1 or k not in rounds[1][0] or k not in rounds[1][1]:
            unsure[k] = change
            continue
        again = differs(k, rounds[1][0][k], rounds[1][1][k], history)
        if again is not None and (again > 0) == (change > 0):
            agreed[k] = [change, again]
    return agreed, unsure


def part(key):
    """The part of a round that measures `key`: launch, tabops, loads or a workflow's name."""
    kind, what = key.split(": ", 1)
    return "loads" if kind == "page" else kind if kind != "delay" else "launch" if what.startswith("launch") else "tabops"


def fitting(changes, minutes):
    """The keys of {key: change} that both builds can measure once more in `minutes`, the parts with the biggest changes first."""
    count = max(0, int((minutes / 2 - 1) / PART_MIN))       # 1: compiling the tools, finding the screen
    parts = list(dict.fromkeys(part(k) for k in sorted(changes, key=lambda k: -abs(changes[k]))))[:count]
    return sorted(k for k in changes if part(k) in parts)


def plan_for(keys):
    """realworld.py's arguments that measure `keys` once more."""
    parts = {part(k) for k in keys}
    plan = [p for p in ("launch", "tabops", "loads") if p in parts]
    flows = sorted(parts - set(plan))
    plan += ["workflows"] if flows else []
    return ["--plan", ",".join(p + ":1" for p in plan), "--sites", SITES, *(["--workflows", ",".join(flows)] if flows else [])]


def gaps(new, before):
    """What only one build, or neither, has numbers for: a whole workflow by its name, else the single number."""
    has = [{*side, *map(part, side)} for side in (new, before)]
    out = []
    for k in sorted({*rw.EVERYDAY, "launch", "tabops", "loads", *map(part, (*new, *before))}):
        if not (k in has[0] and k in has[1]):
            out.append(k + (" (only tonight's build)" if k in has[0] else " (only the earlier build)" if k in has[1] else " (neither build)"))
    for k in sorted({*new} ^ {*before}):
        if part(k) in has[0] and part(k) in has[1]:
            out.append(k + (" (only tonight's build)" if k in new else " (only the earlier build)"))
    return out


def steps_now():
    """A short fingerprint of each workflow's steps: numbers from other steps aren't compared."""
    return {name: hashlib.sha256(json.dumps([steps, rw.VIDEO if ("video",) in steps else ""]).encode()).hexdigest()[:8]
            for name, steps in rw.EVERYDAY.items()}


def same_steps(history, steps):
    """The history without the numbers of workflows that had other steps then."""
    def keep(night, side):
        return {k: v for k, v in (night.get(side) or {}).items() if night.get("steps", {}).get(part(k)) == steps.get(part(k))}
    return [dict(night, new=keep(night, "new"), before=keep(night, "before")) for night in history]


def is_bench_app(app):
    try:
        return rw.bb.plist_version(app)[2] == BENCH_ID
    except Exception:      # noqa: BLE001 — no app, or no readable Info.plist
        return False


def run_child(cmd, minutes):
    """Runs cmd for at most `minutes`. When the time is up, or we are told to stop, it gets one SIGTERM and time to clean up.
    It has a session of its own, or Ctrl-C would reach it as well and cut that clean-up short."""
    p = subprocess.Popen(cmd, start_new_session=True)
    try:
        p.wait(minutes * 60)
    except subprocess.TimeoutExpired:
        print(f"note: stopped after {minutes:.1f} min", flush=True)
    finally:
        if p.poll() is None:
            told = []      # a signal now waits until the clean-up is over
            before = {s: signal.signal(s, lambda sig, _: told.append(sig)) for s in STOP}
            p.terminate()
            try:
                p.wait(CLEANUP_S)
            except subprocess.TimeoutExpired:
                print(f"note: no end after {CLEANUP_S} s of clean-up: killed, its browser may still be open", flush=True)
                os.killpg(p.pid, signal.SIGKILL)
                p.wait()
            for s, handler in before.items():
                signal.signal(s, handler)
            if told:
                sys.exit(128 + told[0])
    return p.returncode


def measure(app, out, what, minutes):
    os.makedirs(out)
    cmd = [os.path.join(rw.VENV, "bin", "python3"), "-I", os.path.join(HERE, "realworld.py"), "--browsers", "aere", "--aere-app", app,
           "--baseline-seconds", "0", "--cooldown", "5", "--tabops-n", "3", "--switch-n", "8", "--max-wait-min", str(WAIT_MIN),
           "--budget-min", f"{max(0.5, minutes - PART_MIN):.2f}", "--out", out, *what]       # the last part to start still fits
    code = run_child(cmd, minutes)
    if code:
        print(f"note: realworld.py ended with {code} for {out}", flush=True)
    path = os.path.join(out, "runs.jsonl")
    return numbers(rw.load(path)) if os.path.exists(path) else {}


def show(v):
    return "" if v is None else f"{v:.0f}" if abs(v) >= 100 else f"{v:.1f}" if abs(v) >= 1 else f"{v:.2f}"


def percent(change):
    return "up from 0" if change == math.inf else f"{change:+.0%}"


def report(rounds, history):
    agreed, unsure = compare(rounds, history)
    new, before = rounds[0]
    lines = [f"# Everyday workflows, {time.strftime('%Y-%m-%d')}", ""]
    if new.keys() & before.keys():
        for word, sign in (("Worse", 1), ("Better", -1)):
            hits = [f"{k} {percent(c[0])} and {percent(c[1])}" for k, c in sorted(agreed.items()) if c[0] * sign > 0]
            lines.append(f"{word} in both rounds: " + ("; ".join(hits) or "nothing") + ".")
        if unsure:
            lines.append("Not measured twice with both builds (no time left, or it failed), so not sure: "
                         + "; ".join(f"{k} {percent(c)}" for k, c in sorted(unsure.items())) + ".")
        if gaps(new, before):
            lines.append("Not compared: " + "; ".join(gaps(new, before)) + ".")
    else:
        lines.append("Nothing was compared: " + ("only tonight's build has numbers." if new else "only the earlier build has numbers."
                                                 if before else "nothing was measured."))
    past = history[-KEPT_NIGHTS:]
    lines += ["", f"| What | Tonight | Before | Usual (last {len(past)} nights) | Unit |", "|---|---|---|---|---|"]
    for k in sorted({*new, *before}):
        usual = [n["new"][k] for n in past if n.get("new", {}).get(k) is not None]
        lines.append(f"| {k} | {show(new.get(k))} | {show(before.get(k))} | {show(statistics.median(usual)) if usual else ''} | {limits(k)[0]} |")
    return "\n".join(lines) + "\n"


def load_history(path):
    if not path or not os.path.exists(path):
        return []
    with open(path) as f:
        return [json.loads(line) for line in f if line.strip()]


def self_test():
    flow = {"suite": "workflows", "workflow": "news", "browser": "aere", "validity": {"verdict": "VALID"}, "peakFootprintMB": 900,
            "power": {"gpu_power": 0.2}, "process": {"cpuSeconds": 20.0, "energyJ": 30.0, "diskWrittenMB": 12.0, "idleWakeupsPerSec": 40.0,
                                                    "interruptWakeupsPerSec": 60.0}}
    launch = {"suite": "launch", "browser": "aere", "validity": {"verdict": "VALID"},
              "timings": [{"row": "launch-link", "ms": 500, "syncLagMs": 5}]}
    got = numbers([flow, launch, dict(flow, workflow="broken", validity={"verdict": "INVALID"})])
    assert got["news: cpu"] == 20 and got["news: wakeups"] == 100 and got["delay: launch-link"] == 500, got
    assert not any(k.startswith("broken") for k in got)
    slow = dict(got, **{"news: cpu": 26.0})
    assert compare([(slow, got)], [])[0] == {} and list(compare([(slow, got)], [])[1]) == ["news: cpu"]
    assert list(compare([(slow, got), (slow, got)], [])[0]) == ["news: cpu"]
    assert compare([(slow, got), (got, got)], [])[0] == {}, "a difference that doesn't come back is chance"
    assert compare([(slow, got), (got, slow)], [])[0] == {}, "nor is one that turns round"
    for half in ((slow, {}), ({}, got), ({}, {})):
        assert compare([(slow, got), half], []) == ({}, {"news: cpu": slow["news: cpu"] / got["news: cpu"] - 1}), "measured again in one build only"
    assert compare([(dict(got, **{"delay: launch-link": 517}), got)], []) == ({}, {}), "one frame"
    noisy = [{"new": {"news: cpu": 20.0 * f}, "before": {"news: cpu": 20.0}} for f in (0.8, 1.2, 0.9, 1.3, 1.0, 0.75)]
    assert differs("news: cpu", 26.0, 20.0, noisy) is None, "usual for this one"
    wild = [{"new": {"news: cpu": 20.0 * f}, "before": {"news: cpu": 20.0}} for f in (0.6, 1.6, 0.7, 1.5, 1.0, 0.65)]
    assert differs("news: cpu", 1.0, 20.0, wild) is not None, "a big drop shows on a noisy one too"
    assert differs("news: cpu", 12.0, 20.0, wild) is None
    assert differs("news: graphics power", 0.5, 0, []) == math.inf and differs("news: graphics power", 0.01, 0, []) is None
    assert differs("news: graphics power", 0, 0.5, []) == -1 and differs("news: cpu", 0, 0, []) is None
    steady = [{"new": {"news: cpu": 20.0 * f}, "before": {"news: cpu": 20.0}} for f in (1.0, 1.01, 0.99, 1.0, 1.01)]
    assert differs("news: cpu", 21.5, 20.0, steady) is not None, "small, but never seen before"
    assert plan_for(["delay: switch", "news: cpu", "page: wikipedia, first visit"]) == [
        "--plan", "tabops:1,loads:1,workflows:1", "--sites", SITES, "--workflows", "news"]
    changes = {"news: cpu": 0.3, "news: energy": 0.2, "delay: switch": -0.5, "page: wikipedia, first visit": 0.2}
    assert fitting(changes, 4) == [], "no time for both builds"
    assert fitting(changes, 8) == ["delay: switch"] and fitting(changes, 13) == ["delay: switch", "news: cpu", "news: energy"]
    assert fitting(changes, 40) == sorted(changes)

    now = steps_now()
    assert set(now) == set(rw.EVERYDAY) and len(set(now.values())) == len(now)
    old = [{"steps": {"many-tabs": "other", "aere-itself": now["aere-itself"]}, "before": None,
            "new": {"many-tabs: cpu": 9, "aere-itself: cpu": 8, "delay: switch": 7}}, {"new": {"many-tabs: cpu": 9}}]
    assert [n["new"] for n in same_steps(old, now)] == [{"aere-itself: cpu": 8, "delay: switch": 7}, {}]

    text = report([(slow, got), (slow, got)], steady)
    assert "Worse in both rounds: news: cpu +30% and +30%." in text and "| news: cpu | 26.0 | 20.0 | 20.0 | s |" in text, text
    text = report([(slow, got), (slow, {})], [])
    assert "so not sure: news: cpu +30%." in text and "Worse in both rounds: nothing." in text, text
    text = report([(dict(got, **{"many-tabs: cpu": 9.0}), {k: v for k, v in got.items() if k != "news: graphics power"})], [])
    assert "many-tabs (only tonight's build)" in text and "news: graphics power (only tonight's build)" in text, text
    assert "morning-news (neither build)" in text and "news (" not in text.replace("morning-news (", ""), text
    for sides, said in (((got, {}), "only tonight's build"), (({}, got), "only the earlier build"), (({}, {}), "nothing was measured")):
        text = report([sides], [])
        assert f"Nothing was compared: {said}" in text and "Worse" not in text, text

    with tempfile.TemporaryDirectory() as d:
        os.makedirs(os.path.join(d, "Contents"))
        for name, ok in ((BENCH_ID, True), ("com.sanskarthapa.Aere-Browser", False)):
            with open(os.path.join(d, "Contents", "Info.plist"), "wb") as f:
                plistlib.dump({"CFBundleIdentifier": name}, f)
            assert is_bench_app(d) is ok, name
        assert not is_bench_app(os.path.join(d, "none"))
        child = "import sys, time\ntry: time.sleep(60)\nfinally: time.sleep(0.6); open(sys.argv[1], 'w').close()"
        child = "import signal, sys\nsignal.signal(signal.SIGTERM, lambda *_: sys.exit(143))\n" + child
        assert run_child([sys.executable, "-c", child, os.path.join(d, "clean")], 1 / 60) == 143, "out of time"
        assert os.path.exists(os.path.join(d, "clean")), "it had time to clean up"
    print("self-test: ok")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--new", help="tonight's copy")
    ap.add_argument("--before", help="the copy to compare with (last night's, or the last beta's)")
    ap.add_argument("--out", help="a folder; the run gets a dated one inside it")
    ap.add_argument("--history", default=os.path.expanduser("~/aere-bench-stash/everyday/history.jsonl"))
    ap.add_argument("--budget-min", type=float, default=45)
    ap.add_argument("--report", metavar="DIR")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    history = load_history(a.history)
    if a.report:
        with open(os.path.join(a.report, "night.json")) as f:
            night = json.load(f)
        earlier = [n for n in history if n["at"] < night["at"]]
        print(report([tuple(r) for r in night["rounds"]], same_steps(earlier, night.get("steps", {}))))
        return 0
    if not a.new or not a.out:
        ap.error("--new and --out are needed")
    for app in filter(None, (a.new, a.before)):
        if not is_bench_app(app):
            ap.error(f"{app}: not a copy from build-bench-app.sh (bundle id {BENCH_ID})")
    for s in STOP:
        if signal.getsignal(s) != signal.SIG_IGN:       # nohup keeps working
            signal.signal(s, lambda sig, _: sys.exit(128 + sig))
    out = os.path.join(a.out, time.strftime("%Y-%m-%d-%H%M%S"))
    os.makedirs(out)
    began, builds, steps = time.time(), {"new": a.new, "before": a.before}, steps_now()
    order = [b for b in (("new", "before") if len(history) % 2 else ("before", "new")) if builds[b]]
    history = same_steps(history, steps)

    def left():
        return a.budget_min - (time.time() - began + CLEANUP_S) / 60

    def one_round(n, what, order):
        got = {"new": {}, "before": {}}
        for i, name in enumerate(order):
            if left() > PART_MIN:
                got[name] = measure(builds[name], os.path.join(out, f"round{n}-{name}"), what, left() / (len(order) - i))
        return got["new"], got["before"]

    rounds = [one_round(1, ["--plan", PLAN, "--sites", SITES, "--workflows", "everyday"], order)]
    changes = compare(rounds, history)[1]
    again = fitting(changes, left())
    if len(again) < len(changes):
        print("note: no time to measure again: " + "; ".join(sorted({*changes} - {*again})), flush=True)
    if again:
        rounds.append(one_round(2, plan_for(again), order[::-1]))
    night = {"at": time.strftime("%Y-%m-%dT%H:%M:%S"), "minutes": round((time.time() - began) / 60), "builds": builds, "steps": steps,
             "new": rounds[0][0], "before": rounds[0][1] or None, "rounds": rounds}
    with open(os.path.join(out, "night.json"), "w") as f:
        json.dump(night, f, indent=1)
    text = report(rounds, history)
    with open(os.path.join(out, "report.md"), "w") as f:
        f.write(text)
    if night["new"]:
        os.makedirs(os.path.dirname(os.path.abspath(a.history)), exist_ok=True)
        with open(a.history, "a") as f:
            f.write(json.dumps({k: night[k] for k in ("at", "minutes", "builds", "steps", "new", "before")}) + "\n")
    print(text + f"\nIn {out}")
    new, before = rounds[0]
    return 0 if (new.keys() & before.keys() if a.before else new) else 1


if __name__ == "__main__":
    sys.exit(main())
