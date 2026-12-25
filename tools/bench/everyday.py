#!/usr/bin/env python3 -I
"""The nightly's everyday workflows: tonight's Aere against an earlier one, on real websites, with the same steps every night.

  everyday.py --new APP [--before APP] --out DIR [--history FILE] [--budget-min 65] [--only playback]
  everyday.py --report DIR [--history FILE]      # the table again from what a run's folder holds; measures nothing
  everyday.py --self-test

Every run gets its own dated folder in --out. It ends with 1 when it has nothing to compare.

APP is a copy from build-bench-app.sh, never an installed Aere. Websites and the network change from night to night, so the two
builds are measured minutes apart and compared with each other; the history only says how far two builds usually differ, and
holds the plain numbers for a look over weeks.

One round of one build (about 25 minutes): realworld.py's `launch` (from another app's link, and with the last session),
`tabops` (new tab, tab switch, new window), `loads` of two sites, its `--workflows everyday`, and `playback` (videos, 7 minutes; --only playback measures nothing else). What is kept: delays
as seen on the screen, CPU time, energy, the graphics chip's power, highest memory, bytes written to disk, wakeups.

What differs by more than usual is measured once more, the builds in the other order, as far as the time allows. It counts as
worse or better only when both rounds agree; what couldn't be measured twice is listed as not sure.
"""
import argparse
import collections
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
import chip_power as cp  # noqa: E402
import realworld as rw  # noqa: E402

SUITES = ("launch", "tabops", "loads")
PARTS = (*SUITES, *rw.EVERYDAY, *rw.PLAYBACK)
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
# The same for a playing video, from (its phase, the launch's idle phase, all phases, its name): what it takes above idle. No share:
# shown to explain a difference, never judged by itself.
PROCESSES = ("the app", "web content", "GPU process", "networking", "WindowServer", "sound and decoder", "everything else")
PLAYBACK_MEASURES = {
    **{f"{what} power": (lambda d, idle, phases, name, field=field: positive(cp.above(phases, name, field)), "W", 0.10, 0.05)
       for what, field in (("chip", "chipW"), ("CPU", "cpuW"), ("graphics", "gpuW"))},
    "energy": (lambda d, idle, *_: positive(d["process"]["energyMilliwatts"] - idle["process"]["energyMilliwatts"]) * 0.06, "J/min",
               0.10, 1.0),
    "highest memory": (lambda d, *_: d["peakFootprintMB"], "MB", 0.10, 50),
    "dropped frames": (lambda d, *_: 100 * d["video"]["dropped"] / max(1, d["video"]["frames"]) if "frames" in d["video"] else None,
                       "%", 0.20, 1.0),
    "frames": (lambda d, *_: d["video"].get("frames"), "", None, 0),
    **{f"CPU, {who}": (lambda d, idle, *_, who=who: cpu_by_process(d)[who] - cpu_by_process(idle)[who], "ms/s", None, 0)
       for who in PROCESSES},
}
DELAY_LIMITS = ("ms", 0.12, 25)       # a recording has a frame every 17 ms
BENCH_ID = "com.sanskarthapa.Aere-Browser.dev.bench"       # what build-bench-app.sh makes: storage of its own
PART_MIN = 2.5                        # the longest part (launch, tabops, loads or one workflow) with its launch and quit
WAIT_MIN = 5                          # for another benchmark, a build or mains power, for each build
CLEANUP_S = 60
STOP = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
KEPT_NIGHTS = 21
ENOUGH_NIGHTS = 5                     # before that the fixed shares above decide alone


def positive(v):
    """Less than idle is noise, and a share of it would say nothing."""
    return None if v is None else max(0, v)


def process_group(name, app):
    return ("the app" if name == app else "web content" if "WebContent" in name else "GPU process" if name.endswith("WebKit.GPU")
            else "networking" if name.endswith("Networking") else name if name == "WindowServer"
            else "sound and decoder" if name.startswith(("coreaudiod", "VTDecoder")) else "everything else")


def cpu_by_process(phase):
    """CPU ms per second. macOS may count the decoder as the browser's or as its own, so both lists go through the same names."""
    out = collections.Counter()
    for name, row in phase["process"]["byName"].items():
        out[process_group(name, phase["process"].get("app"))] += row["cpuMsPerS"]
    for name, ms in phase["othersCpuMsPerS"].items():
        out[process_group(name, None)] += ms
    return out


def playback_numbers(phases):
    """Those of one playback run. A video that didn't play as it should gives only its `fault`; `video` is what must agree."""
    idle, out = phases.get("idle-visible") or {}, {}
    for name, d in phases.items():
        if d is idle:
            continue
        fault = d.get("fault") or (None if cp.middle(idle) is not None else "no idle to compare it with")
        if fault:
            out[f"{name}: fault"] = fault
            continue
        for measure, (value, *_) in PLAYBACK_MEASURES.items():
            v = value(d, idle, phases, name)
            if v is not None:
                out[f"{name}: {measure}"] = round(v, 3)
        video = d.get("video")
        if video:
            # sound and the miniplayer cost power too
            out[f"{name}: video"] = ", ".join([video["served"], *[w for w in ("muted", "miniplayer") if video[w]]])
            out[f"{name}: shown"] = ", ".join([video["shown"],
                                               *([f"{video['screenHz']} Hz screen, page drawn {video['pageHz']} times a second"]
                                                 if video.get("screenHz") and video.get("pageHz") else []),
                                               {True: "macOS decodes it in hardware", False: "macOS decodes it in software"}.get(
                                                   video["hardware"], "decoder unknown")])
    return out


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
        if r.get("suite") == "playback":
            out.update(playback_numbers(r.get("phases") or {}))
        if r.get("suite") == "workflows" and not r.get("error"):
            for name, (value, *_) in MEASURES.items():
                v = value(r)
                if v is not None:
                    out[f"{r['workflow']}: {name}"] = v
    return out


def is_playback(key):
    return part(key) in rw.PLAYBACK


def limits(key):
    if is_playback(key):
        return PLAYBACK_MEASURES[key.split(": ", 1)[1]][1:]
    return MEASURES[key.split(": ", 1)[1]][1:] if not key.startswith(("delay: ", "page: ")) else DELAY_LIMITS


def not_comparable(name, new, before):
    """Why the two builds' numbers for one video in one state say nothing about the builds, or None."""
    said = [f"{who} {side.get(f'{name}: fault', 'not measured')}" for who, side in (("tonight's build:", new), ("the earlier build:", before))
            if f"{name}: chip power" not in side]
    if said:
        return ", ".join(said)
    a, b = (side.get(f"{name}: video") for side in (new, before))
    return f"{a} tonight, {b} before" if (a and b and a != b) or "→" in f"{a}{b}" else None


def comparable(key, new, before):
    """Whether both builds have this number, and for the same thing. A build that can't say what it played still counts."""
    return key in new and key in before and not isinstance(new[key], str) and not (
        is_playback(key) and not_comparable(key.split(": ", 1)[0], new, before))


def ratios(history, key):
    """How tonight's build stood to the one before it on earlier nights (natural logarithm)."""
    out = []
    for night in history[-KEPT_NIGHTS:]:
        new, before = night.get("new", {}), night.get("before") or {}
        if comparable(key, new, before) and new[key] > 0 and before[key] > 0:
            out.append(math.log(new[key] / before[key]))
    return out


def differs(key, new, before, history):
    """The change as a share when it is more than usual, else None."""
    if before is None or new is None:
        return None
    _, share, least = limits(key)
    if share is None:
        return None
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
        change = differs(k, v, rounds[0][1][k], history) if comparable(k, *rounds[0]) else None
        if change is None:
            continue
        if len(rounds) == 1 or not comparable(k, *rounds[1]):
            unsure[k] = change
            continue
        again = differs(k, rounds[1][0][k], rounds[1][1][k], history)
        if again is not None and (again > 0) == (change > 0):
            agreed[k] = [change, again]
    return agreed, unsure


def part(key):
    """The part of a round that measures `key`: launch, tabops, loads, a workflow's name or a video's site."""
    kind, what = key.split(": ", 1)
    if kind.split(" ")[0] in rw.PLAYBACK:       # "youtube full screen"
        return kind.split(" ")[0]
    return "loads" if kind == "page" else kind if kind != "delay" else "launch" if what.startswith("launch") else "tabops"


def playback_states(site):
    return [f"{site} {step[1]}" for step in rw.PLAYBACK[site] if step[0] == "measure"]


def longest(parts):
    """Minutes of the longest piece of a round that can't be cut: all videos share one launch."""
    videos = [state for p in parts if p in rw.PLAYBACK for state in playback_states(p)]
    return max(PART_MIN, 2 + len(videos) if videos else 0)


def fitting(changes, minutes):
    """The keys of {key: change} that both builds can measure once more in `minutes`, the parts with the biggest changes first."""
    room, parts = minutes / 2 - 1, set()        # 1: compiling the tools, finding the screen
    for p in dict.fromkeys(part(k) for k in sorted(changes, key=lambda k: -abs(changes[k]))):
        if longest([p]) <= room:
            parts.add(p)
            room -= longest([p])
    return sorted(k for k in changes if part(k) in parts)


def plan_for(parts):
    """realworld.py's arguments that measure `parts` once."""
    plan, videos = [p for p in SUITES if p in parts], [p for p in rw.PLAYBACK if p in parts]
    flows = [p for p in parts if p not in (*plan, *videos)]
    named = [*(["--workflows", ",".join(flows)] if flows else []), *(["--playback", ",".join(videos)] if videos else [])]
    plan += ["workflows"] * bool(flows) + ["playback"] * bool(videos)
    return ["--plan", ",".join(p + ":1" for p in plan), "--sites", SITES, *named]


def gaps(new, before, parts):
    """What only one build, or neither, has numbers for: a whole workflow by its name, else the single number. Not the videos:
    not_comparable says more about them."""
    new, before = ({k: v for k, v in side.items() if not is_playback(k)} for side in (new, before))
    has = [{*side, *map(part, side)} for side in (new, before)]
    out = []
    for k in sorted({*(p for p in parts if p not in rw.PLAYBACK), *map(part, (*new, *before))}):
        if not (k in has[0] and k in has[1]):
            out.append(k + (" (only tonight's build)" if k in has[0] else " (only the earlier build)" if k in has[1] else " (neither build)"))
    for k in sorted({*new} ^ {*before}):
        if part(k) in has[0] and part(k) in has[1]:
            out.append(k + (" (only tonight's build)" if k in new else " (only the earlier build)"))
    return out


def steps_now():
    """A short fingerprint of each workflow's steps: numbers from other steps aren't compared."""
    used = {name: [steps, rw.VIDEO if ("video",) in steps else ""] for name, steps in rw.EVERYDAY.items()}
    used |= {site: [steps, rw.PLAYBACK_S, rw.PLAYBACK_IDLE_S] for site, steps in rw.PLAYBACK.items()}
    return {name: hashlib.sha256(json.dumps(what).encode()).hexdigest()[:8] for name, what in used.items()}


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


def measure(app, out, parts, minutes, options=()):
    os.makedirs(out)
    cmd = [os.path.join(rw.VENV, "bin", "python3"), "-I", os.path.join(HERE, "realworld.py"), "--browsers", "aere", "--aere-app", app,
           "--baseline-seconds", "0", "--cooldown", "5", "--tabops-n", "3", "--switch-n", "8", "--max-wait-min", str(WAIT_MIN),
           "--budget-min", f"{max(0.5, minutes - longest(parts)):.2f}", "--out", out, *plan_for(parts), *options]     # the last part to start still fits
    code = run_child(cmd, minutes)
    if code:
        print(f"note: realworld.py ended with {code} for {out}", flush=True)
    path = os.path.join(out, "runs.jsonl")
    return numbers(rw.load(path)) if os.path.exists(path) else {}


def show(v):
    return "" if v is None else v if isinstance(v, str) else f"{v:.0f}" if abs(v) >= 100 else f"{v:.1f}" if abs(v) >= 1 else f"{v:.2f}"


def percent(change):
    return "up from 0" if change == math.inf else f"{change:+.0%}"


def playback_notes(new, before, parts):
    """Which videos can't be compared and why, and which were compared without knowing what played."""
    names = [name for p in parts if p in rw.PLAYBACK for name in playback_states(p)]
    why = {name: not_comparable(name, new, before) for name in names}
    lines = ["Not comparable: " + "; ".join(f"{name} ({reason})" for name, reason in why.items() if reason) + "."] if any(why.values()) else []
    blind = [name for name in names if not why[name] and not (f"{name}: video" in new and f"{name}: video" in before)]
    return lines + (["Compared without knowing codec and size in both builds (one can't tell): " + "; ".join(blind) + "."] if blind else [])


def report(rounds, history, parts=PARTS, options={}):
    agreed, unsure = compare(rounds, history)
    new, before = rounds[0]
    lines = [f"# Everyday workflows, {time.strftime('%Y-%m-%d')}", ""]
    if any(options.values()):
        lines += ["Measured with " + "; ".join(k if v is True else f"{k}: {' '.join(v)}" for k, v in options.items() if v) + ".", ""]
    if any(comparable(k, new, before) for k in new):
        for word, sign in (("Worse", 1), ("Better", -1)):
            hits = [f"{k} {percent(c[0])} and {percent(c[1])}" for k, c in sorted(agreed.items()) if c[0] * sign > 0]
            lines.append(f"{word} in both rounds: " + ("; ".join(hits) or "nothing") + ".")
        if unsure:
            lines.append("Not measured twice with both builds (no time left, or it failed), so not sure: "
                         + "; ".join(f"{k} {percent(c)}" for k, c in sorted(unsure.items())) + ".")
        if gaps(new, before, parts):
            lines.append("Not compared: " + "; ".join(gaps(new, before, parts)) + ".")
    else:
        lines.append("Nothing was compared: " + ("no video played alike in both builds." if new and before else "only tonight's build has numbers."
                                                 if new else "only the earlier build has numbers." if before else "nothing was measured."))
    if before:
        lines += playback_notes(new, before, parts)
    past = history[-KEPT_NIGHTS:]

    def table(keys):
        yield from ("", f"| What | Tonight | Before | Usual (last {len(past)} nights) | Unit |", "|---|---|---|---|---|")
        for k in sorted(keys):
            words = any(isinstance(side.get(k), str) for side in (new, before))
            usual = [] if words else [n["new"][k] for n in past if n.get("new", {}).get(k) is not None]
            lines = show(new.get(k)), show(before.get(k)), show(statistics.median(usual)) if usual else "", "" if words else limits(k)[0]
            yield f"| {k} | " + " | ".join(lines) + " |"
    videos = {k for k in {*new, *before} if is_playback(k)}
    if {*new, *before} - videos:
        lines += table({*new, *before} - videos)
    if videos:
        lines += ["", "## Videos (above the same launch's idle; memory, frames and dropped frames as they are)", *table(videos)]
    return "\n".join(lines) + "\n"


def load_history(path):
    if not path or not os.path.exists(path):
        return []
    with open(path) as f:
        return [json.loads(line) for line in f if line.strip()]


def self_test_playback():
    def phase(watts, video=None, **other):
        return {"powerSamples": 9, "front": True, "chipW": [watts] * 3, "cpuW": [watts / 2] * 3, "gpuW": [watts / 4] * 3, "peakFootprintMB": 900,
                "process": {"app": "Aere", "energyMilliwatts": 1000 * watts, "byName": {
                    "Aere": {"cpuMsPerS": 10 * watts}, "com.apple.WebKit.GPU": {"cpuMsPerS": 50 * watts}, "VTDecoderXPCService": {"cpuMsPerS": 3.0}}},
                "othersCpuMsPerS": {"WindowServer": 20 * watts, "coreaudiod": 4.0, "launchd": 1.0}, "video": video or {}, **other}

    def run(watts, served="vp09 1920x1080", **other):
        video = {"served": served, "shown": "1400x788", "hardware": True, "muted": False, "miniplayer": False, "screenHz": 120, "pageHz": 60,
                 "frames": 2000, "dropped": 10}
        phases = {"idle-visible": phase(0.1), "youtube window": phase(watts, video if served else {}, **other)}
        return numbers([{"suite": "playback", "browser": "aere", "validity": {"verdict": "PARTIAL"}, "phases": phases}])
    name, fine = "youtube window", run(0.6)
    want = {"chip power": 0.5, "CPU power": 0.25, "graphics power": 0.125, "energy": 30, "CPU, GPU process": 25, "CPU, WindowServer": 10,
            "CPU, sound and decoder": 0, "dropped frames": 0.5, "frames": 2000, "highest memory": 900, "video": "vp09 1920x1080",
            "shown": "1400x788, 120 Hz screen, page drawn 60 times a second, macOS decodes it in hardware"}
    assert {k: fine[f"{name}: {k}"] for k in want} == want, fine
    assert part(f"{name}: energy") == "youtube" and limits(f"{name}: energy")[0] == "J/min"
    more = run(0.9)
    assert {f"{name}: chip power", f"{name}: energy"} <= set(compare([(more, fine)], [])[1])
    assert not any("CPU, " in k for k in compare([(more, fine)], [])[1]), "the split explains, it doesn't judge"
    assert f"{name}: chip power" in compare([(more, fine)] * 2, [])[0]
    text = report([(more, fine)], [], ["youtube"])
    assert "## Videos" in text and "news" not in text and "| youtube window: video | vp09 1920x1080 | vp09 1920x1080 |  |  |" in text, text
    assert "Not comparable: youtube full screen (tonight's build: not measured, the earlier build: not measured); youtube other tab" in text, text

    assert "Measured with light mode; launch arguments of the first build: -a b." in report(
        [(more, fine)], [], ["youtube"], {"light mode": True, "x": False, "launch arguments of the first build": ["-a", "b"]})
    quiet = dict(fine, **{f"{name}: video": "vp09 1920x1080, muted", f"{name}: chip power": 0.2})
    assert compare([(quiet, fine)] * 2, []) == ({}, {}), "without sound it is another measurement"

    paused, other, changing = run(0.2, fault="it was paused"), run(0.3, "av01 3840x2160"), run(0.6, "vp09 1280x720 → vp09 1920x1080")
    assert paused == {f"{name}: fault": "it was paused"}
    for side, said in ((paused, "tonight's build: it was paused"), (other, "av01 3840x2160 tonight, vp09 1920x1080 before")):
        assert compare([(side, fine)], []) == ({}, {}) and said in report([(side, fine)], [], ["youtube"]), said
        assert "Nothing was compared: no video played alike" in report([(side, fine)], [], ["youtube"])
    assert compare([(changing, dict(changing, **{f"{name}: chip power": 9.0}))], []) == ({}, {}), "nor a size that changed on the way"
    assert compare([(changing, run(0.9, None))], []) == ({}, {}), "also beside a build that can't say what it played"
    assert compare([(more, fine), (other, fine)], [])[0] == {}, "the second round played something else"
    blind = run(0.6, None)
    assert f"{name}: video" not in blind and f"{name}: dropped frames" not in blind
    assert f"{name}: chip power" in compare([(more, blind)], [])[1], "power counts without the statistics"
    assert "Compared without knowing codec and size in both builds (one can't tell): youtube window." in report([(more, blind)], [], ["youtube"])
    nights = [{"new": new, "before": fine} for new in (more, other, paused)]
    assert len(ratios(nights, f"{name}: chip power")) == 1, "only nights that compared the same video"

    assert longest(["launch", "news"]) == PART_MIN and longest(["youtube"]) == 5 and longest(PARTS) == 7
    changes = {f"{name}: energy": 0.5, "news: cpu": 0.3}
    assert fitting(changes, 8) == ["news: cpu"] and fitting(changes, 12) == [f"{name}: energy"] and fitting(changes, 17) == sorted(changes)
    assert plan_for(["youtube", "archive"]) == ["--plan", "playback:1", "--sites", SITES, "--playback", "archive,youtube"]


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
    assert plan_for([part(k) for k in ("delay: switch", "news: cpu", "page: wikipedia, first visit")]) == [
        "--plan", "tabops:1,loads:1,workflows:1", "--sites", SITES, "--workflows", "news"]
    changes = {"news: cpu": 0.3, "news: energy": 0.2, "delay: switch": -0.5, "page: wikipedia, first visit": 0.2}
    assert fitting(changes, 4) == [], "no time for both builds"
    assert fitting(changes, 8) == ["delay: switch"] and fitting(changes, 13) == ["delay: switch", "news: cpu", "news: energy"]
    assert fitting(changes, 40) == sorted(changes)

    self_test_playback()
    now = steps_now()
    assert set(now) == {*rw.EVERYDAY, *rw.PLAYBACK} and len(set(now.values())) == len(now)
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
    ap.add_argument("--budget-min", type=float, default=65)
    ap.add_argument("--only", choices=["playback"], help="just the videos, for trying a change: read against the history, not added to it")
    ap.add_argument("--auto-quality", action="store_true", help="with --only: YouTube chooses the quality, as an older build needs it")
    ap.add_argument("--light", action="store_true", help="with --only: the videos in light mode instead of dark")
    ap.add_argument("--new-arg", action="append", default=[], help="with --only: a launch argument for --new alone (repeatable, with =); "
                    "the same app as --before then shows what one setting costs")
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
        print(report([tuple(r) for r in night["rounds"]], [] if any(night.get("options", {}).values()) else same_steps(earlier, night.get("steps", {})), night.get("parts", [p for p in PARTS if p not in rw.PLAYBACK]),
                     night.get("options", {})))
        return 0
    if not a.new or not a.out:
        ap.error("--new and --out are needed")
    for app in filter(None, (a.new, a.before)):
        if not is_bench_app(app):
            ap.error(f"{app}: not a copy from build-bench-app.sh (bundle id {BENCH_ID})")
    options = {"light mode": a.light, "YouTube's own quality": a.auto_quality, "launch arguments of the first build": a.new_arg}
    if any(options.values()) and not a.only:
        ap.error("--light, --auto-quality and --new-arg need --only playback")
    if rw.low_power_mode():
        ap.error("Low Power Mode is on: WebKit draws half as often in it")
    for s in STOP:
        if signal.getsignal(s) != signal.SIG_IGN:       # nohup keeps working
            signal.signal(s, lambda sig, _: sys.exit(128 + sig))
    out = os.path.join(a.out, time.strftime("%Y-%m-%d-%H%M%S"))
    os.makedirs(out)
    began, builds, steps = time.time(), {"new": a.new, "before": a.before}, steps_now()
    order = [b for b in (("new", "before") if len(history) % 2 else ("before", "new")) if builds[b]]
    history = [] if any(options.values()) else same_steps(history, steps)
    parts = list(rw.PLAYBACK if a.only else PARTS)

    def left():
        return a.budget_min - (time.time() - began + CLEANUP_S) / 60

    def one_round(n, parts, order):
        got = {"new": {}, "before": {}}
        for i, name in enumerate(order):
            share = left() / (len(order) - i)
            if share > (longest(parts) if a.only else PART_MIN):
                got[name] = measure(builds[name], os.path.join(out, f"round{n}-{name}"), parts, share,
                                    ["--playback-light"] * a.light + ["--playback-auto-quality"] * a.auto_quality + [f"--aere-arg={arg}" for arg in a.new_arg if name == "new"])
        return got["new"], got["before"]

    rounds = [one_round(1, parts, order)]
    changes = compare(rounds, history)[1]
    again = fitting(changes, left())
    if len(again) < len(changes):
        print("note: no time to measure again: " + "; ".join(sorted({*changes} - {*again})), flush=True)
    if again:
        rounds.append(one_round(2, list(dict.fromkeys(map(part, again))), order[::-1]))
    night = {"at": time.strftime("%Y-%m-%dT%H:%M:%S"), "minutes": round((time.time() - began) / 60), "builds": builds, "steps": steps, "parts": parts,
             "options": options,
             "new": rounds[0][0], "before": rounds[0][1] or None, "rounds": rounds}
    with open(os.path.join(out, "night.json"), "w") as f:
        json.dump(night, f, indent=1)
    text = report(rounds, history, parts, options)
    with open(os.path.join(out, "report.md"), "w") as f:
        f.write(text)
    if night["new"] and not a.only:
        os.makedirs(os.path.dirname(os.path.abspath(a.history)), exist_ok=True)
        with open(a.history, "a") as f:
            f.write(json.dumps({k: night[k] for k in ("at", "minutes", "builds", "steps", "new", "before")}) + "\n")
    print(text + f"\nIn {out}")
    new, before = rounds[0]
    return 0 if any(comparable(k, new, before) if a.before else not isinstance(v, str) for k, v in new.items()) else 1


if __name__ == "__main__":
    sys.exit(main())
