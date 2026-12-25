#!/usr/bin/env python3 -I
"""The nightly's everyday workflows: tonight's Aere against an earlier one, on real websites, with the same steps every night.

  everyday.py --new APP [--before APP] --out DIR [--history FILE] [--budget-min 45]
  everyday.py --report DIR [--history FILE]      # the table again from what DIR holds; measures nothing
  everyday.py --self-test

APP is a copy from build-bench-app.sh, never an installed Aere. Websites and the network change from night to night, so the two
builds are measured minutes apart and compared with each other; the history only says how far two builds usually differ, and
holds the plain numbers for a look over weeks.

One round of one build (about 18 minutes): realworld.py's `launch` (from another app's link, and with the last session),
`tabops` (new tab, tab switch, new window), `loads` of two sites, and its `--workflows everyday`. What is kept: delays as seen on the
screen, CPU time, energy, the graphics chip's power, highest memory, bytes written to disk, wakeups.

What differs by more than usual is measured once more, the builds in the other order, and is reported only when both rounds agree.
"""
import argparse
import json
import math
import os
import statistics
import subprocess
import sys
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
    if not before or new is None:
        return None
    _, share, least = limits(key)
    change = new / before - 1
    usual = ratios(history, key)
    if len(usual) >= ENOUGH_NIGHTS:
        middle = statistics.median(usual)
        share = max(share / 2, math.exp(3 * 1.4826 * statistics.median(abs(r - middle) for r in usual)) - 1)
    return change if abs(change) >= share and abs(new - before) >= least else None


def compare(rounds, history):
    """rounds: [(new, before)] as numbers() gives them. ({key: [change per round]} on which every round agrees, keys to repeat)."""
    first = {k: differs(k, v, rounds[0][1].get(k), history) for k, v in rounds[0][0].items()}
    first = {k: c for k, c in first.items() if c is not None}
    if len(rounds) == 1:
        return {}, sorted(first)
    agreed = {}
    for k, c in first.items():
        again = differs(k, rounds[1][0].get(k), rounds[1][1].get(k), history)
        if again is not None and (again > 0) == (c > 0):
            agreed[k] = [c, again]
    return agreed, []


def plan_for(keys):
    """realworld.py's arguments that measure `keys` once more."""
    flows = sorted({k.split(": ", 1)[0] for k in keys} - {"delay", "page"})
    plan = []
    if any(k.startswith("delay: launch") for k in keys):
        plan.append("launch:1")
    if any(k.startswith("delay: ") and not k.startswith("delay: launch") for k in keys):
        plan.append("tabops:1")
    if any(k.startswith("page: ") for k in keys):
        plan.append("loads:1")
    if flows:
        plan.append("workflows:1")
    return ["--plan", ",".join(plan), "--sites", SITES, *(["--workflows", ",".join(flows)] if flows else [])]


def measure(app, out, what, budget_min):
    os.makedirs(out, exist_ok=True)
    cmd = [os.path.join(rw.VENV, "bin", "python3"), "-I", os.path.join(HERE, "realworld.py"), "--browsers", "aere", "--aere-app", app,
           "--baseline-seconds", "0", "--cooldown", "5", "--tabops-n", "3", "--switch-n", "8", "--budget-min", str(max(1, round(budget_min))), "--out", out, *what]
    r = subprocess.run(cmd)
    if r.returncode:
        print(f"note: realworld.py ended with {r.returncode} for {out}", flush=True)
    path = os.path.join(out, "runs.jsonl")
    return numbers(rw.load(path)) if os.path.exists(path) else {}


def show(v):
    return "" if v is None else f"{v:.0f}" if abs(v) >= 100 else f"{v:.1f}" if abs(v) >= 1 else f"{v:.2f}"


def report(rounds, history):
    agreed, open_ = compare(rounds, history)
    lines = [f"# Everyday workflows, {time.strftime('%Y-%m-%d')}", ""]
    for word, sign in (("Worse", 1), ("Better", -1)):
        hits = [f"{k} {c[0]:+.0%} and {c[1]:+.0%}" for k, c in sorted(agreed.items()) if c[0] * sign > 0]
        lines.append(f"{word} in both rounds: " + ("; ".join(hits) or "nothing") + ".")
    if open_:
        lines.append("Not measured twice, so not sure: " + "; ".join(open_) + ".")
    past = history[-KEPT_NIGHTS:]
    lines += ["", f"| What | Tonight | Before | Usual ({len(past)} nights) | Unit |", "|---|---|---|---|---|"]
    new, before = rounds[0]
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
    assert compare([(slow, got)], []) == ({}, ["news: cpu"])
    assert list(compare([(slow, got), (slow, got)], [])[0]) == ["news: cpu"]
    assert compare([(slow, got), (got, got)], [])[0] == {}, "a difference that doesn't come back is chance"
    assert compare([(slow, got), (got, slow)], [])[0] == {}, "nor is one that turns round"
    assert compare([(dict(got, **{"delay: launch-link": 517}), got)], []) == ({}, []), "one frame"
    noisy = [{"new": {"news: cpu": 20.0 * f}, "before": {"news: cpu": 20.0}} for f in (0.8, 1.2, 0.9, 1.3, 1.0, 0.75)]
    assert differs("news: cpu", 26.0, 20.0, noisy) is None, "usual for this one"
    steady = [{"new": {"news: cpu": 20.0 * f}, "before": {"news: cpu": 20.0}} for f in (1.0, 1.01, 0.99, 1.0, 1.01)]
    assert differs("news: cpu", 21.5, 20.0, steady) is not None, "small, but never seen before"
    assert plan_for(["delay: switch", "news: cpu", "page: wikipedia, first visit"]) == [
        "--plan", "tabops:1,loads:1,workflows:1", "--sites", SITES, "--workflows", "news"]
    text = report([(slow, got), (slow, got)], steady)
    assert "Worse in both rounds: news: cpu +30% and +30%." in text and "| news: cpu | 26.0 | 20.0 | 20.0 | s |" in text, text
    assert "Before" in report([(got, {})], [])
    print("self-test: ok")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--new", help="tonight's copy")
    ap.add_argument("--before", help="the copy to compare with (last night's, or the last beta's)")
    ap.add_argument("--out")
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
        print(report([tuple(r) for r in night["rounds"]], earlier))
        return
    if not a.new or not a.out:
        ap.error("--new and --out are needed")
    for app in filter(None, (a.new, a.before)):
        if not os.path.isdir(app) or os.path.realpath(app).startswith("/Applications/"):
            ap.error(f"{app}: not a copy from build-bench-app.sh")
    began, builds = time.time(), {"new": a.new, "before": a.before}

    def left():
        return a.budget_min - (time.time() - began) / 60

    def one_round(n, what, order):
        got = {"new": {}, "before": {}}
        for i, name in enumerate(order):
            if builds[name] and left() > 2:
                got[name] = measure(builds[name], os.path.join(a.out, f"round{n}-{name}"), what, left() / (len(order) - i))
        return got["new"], got["before"]

    everything = ["--plan", PLAN, "--sites", SITES, "--workflows", "everyday"]
    rounds = [one_round(1, everything, ["new", "before"] if len(history) % 2 else ["before", "new"])]
    again = compare(rounds, history)[1]
    if again and left() > 5:
        rounds.append(one_round(2, plan_for(again), ["before", "new"] if len(history) % 2 else ["new", "before"]))
    night = {"at": time.strftime("%Y-%m-%dT%H:%M:%S"), "minutes": round((time.time() - began) / 60), "builds": builds,
             "new": rounds[0][0], "before": rounds[0][1] or None, "rounds": rounds}
    with open(os.path.join(a.out, "night.json"), "w") as f:
        json.dump(night, f, indent=1)
    text = report(rounds, history)
    with open(os.path.join(a.out, "report.md"), "w") as f:
        f.write(text)
    if rounds[0][0]:
        os.makedirs(os.path.dirname(a.history), exist_ok=True)
        with open(a.history, "a") as f:
            f.write(json.dumps({k: night[k] for k in ("at", "minutes", "builds", "new", "before")}) + "\n")
    print(text)


if __name__ == "__main__":
    main()
