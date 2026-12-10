#!/usr/bin/env python3 -I
"""Summarises tools/bench/bench.py runs as Markdown tables (median of the measured runs, with min–max).

  tools/bench/summarize.py <run folder or runs.jsonl> [--warmup 1]

Run 1 is a warm-up by default and is left out of the medians.
"""
import argparse
import json
import os
import statistics

ORDER = ["aerebase", "aere", "safari", "chrome", "zen"]
NAMES = {"aerebase": "Aere before", "aere": "Aere", "safari": "Safari", "chrome": "Chrome", "zen": "Zen"}


def load(folder):
    rows = []
    path = folder if os.path.isfile(folder) else os.path.join(folder, "runs.jsonl")
    with open(path) as f:
        for line in f:
            rows.append(json.loads(line))
    return rows


def metric(rows, fn):
    values = []
    for r in rows:
        try:
            v = fn(r)
        except (KeyError, TypeError):
            v = None
        if v is not None:
            values.append(v)
    if not values:
        return None, None, None, 0
    return statistics.median(values), min(values), max(values), len(values)


def fmt(m, unit="", digits=0):
    med, lo, hi, n = m
    if med is None:
        return "–"
    f = f"{{:.{digits}f}}"
    if n > 1 and lo != hi:
        return f"{f.format(med)}{unit} ({f.format(lo)}–{f.format(hi)})"
    return f"{f.format(med)}{unit}"


MB = 2 ** 20
METRICS = [
    ("Cold start to first paint", lambda r: r["coldStartMs"], " ms", 0),
    ("Article load (median of 5 tabs)", lambda r: r["articleLoadMsMedian"], " ms", 0),
    ("Memory, 10 tabs", lambda r: r["mem10"]["footprint"] / MB, " MB", 0),
    ("Memory, 30 tabs", lambda r: r["mem30"]["footprint"] / MB, " MB", 0),
    ("Processes, 30 tabs", lambda r: r["mem30"]["count"], "", 0),
    ("Idle CPU, 10 tabs", lambda r: r["idle10"]["cpuPercent"], " %", 1),
    ("Idle CPU, 30 tabs", lambda r: r["idle30"]["cpuPercent"], " %", 1),
    ("Idle energy, 10 tabs", lambda r: r["idle10"]["energyMilliwatts"], " mW", 1),
    ("Idle energy, 30 tabs", lambda r: r["idle30"]["energyMilliwatts"], " mW", 1),
    ("Idle wakeups/s, 30 tabs", lambda r: r["idle30"]["interruptWakeupsPerSec"] + r["idle30"]["idleWakeupsPerSec"], "", 0),
    # Only with bench.py --max-tabs 60 / 100 (rows without data are left out of the table).
    ("Memory, 60 tabs", lambda r: r["mem60"]["footprint"] / MB, " MB", 0),
    ("Memory, 100 tabs", lambda r: r["mem100"]["footprint"] / MB, " MB", 0),
    ("Processes, 100 tabs", lambda r: r["mem100"]["count"], "", 0),
    ("Idle CPU, 60 tabs", lambda r: r["idle60"]["cpuPercent"], " %", 1),
    ("Idle CPU, 100 tabs", lambda r: r["idle100"]["cpuPercent"], " %", 1),
    ("Idle energy, 100 tabs", lambda r: r["idle100"]["energyMilliwatts"], " mW", 1),
    ("Idle wakeups/s, 100 tabs", lambda r: r["idle100"]["interruptWakeupsPerSec"] + r["idle100"]["idleWakeupsPerSec"], "", 0),
    ("JS + DOM workload (lower is better)", lambda r: r["workload"]["total"], " ms", 0),
]


def table(rows, warmup):
    browsers = [b for b in ORDER if any(r["browser"] == b for r in rows)]
    measured = {b: [r for r in rows if r["browser"] == b and r["run"] > warmup and "error" not in r] for b in browsers}
    out = ["| Measure | " + " | ".join(NAMES[b] for b in browsers) + " |",
           "|---|" + "---|" * len(browsers)]
    for title, fn, unit, digits in METRICS:
        if all(metric(measured[b], fn)[0] is None for b in browsers):
            continue
        out.append(f"| {title} | " + " | ".join(fmt(metric(measured[b], fn), unit, digits) for b in browsers) + " |")
    runs = ", ".join(f"{NAMES[b]} {len(measured[b])}" for b in browsers)
    errors = [r for r in rows if "error" in r]
    out.append("")
    out.append(f"Measured runs per browser: {runs} (warm-up runs left out: {warmup}).")
    if errors:
        out.append("Runs with errors: " + "; ".join(f"{r['browser']} run {r['run']}: {r['error']}" for r in errors))
    return "\n".join(out)


def workload_table(rows, warmup):
    browsers = [b for b in ORDER if any(r["browser"] == b for r in rows)]
    tests = ["domBuild", "styleLayout", "json", "regex", "sort", "canvas"]
    out = ["| Workload test (median ms) | " + " | ".join(NAMES[b] for b in browsers) + " |",
           "|---|" + "---|" * len(browsers)]
    for t in tests:
        cells = []
        for b in browsers:
            m = metric([r for r in rows if r["browser"] == b and r["run"] > warmup and r.get("workload")],
                       lambda r, t=t: r["workload"]["medians"][t])
            cells.append(fmt(m, "", 1))
        out.append(f"| {t} | " + " | ".join(cells) + " |")
    return "\n".join(out)


def breakdown_table(rows, warmup):
    """Per process kind, idle windows (needs runs made after the breakdown was added): median CPU % / wakeups per s
    (idle exits + interrupts) / mW / process count per browser, tab step and kind."""
    browsers = [b for b in ORDER if any(r["browser"] == b for r in rows)]
    kinds = ["app", "contentBusiest", "contentOthers", "gpu", "networking", "other"]
    out = []
    for step in ("idle10", "idle30", "idle60", "idle100"):
        lines = []
        for kind in kinds:
            cells = []
            for b in browsers:
                sel = [r for r in rows if r["browser"] == b and r["run"] > warmup and "error" not in r
                       and kind in r.get(step, {}).get("breakdown", {})]
                if not sel:
                    cells.append("–")
                    continue
                def med(key):
                    return statistics.median(r[step]["breakdown"][kind][key] for r in sel)
                wake = statistics.median(r[step]["breakdown"][kind]["idleWakeupsPerSec"]
                                         + r[step]["breakdown"][kind]["interruptWakeupsPerSec"] for r in sel)
                cells.append(f"{med('cpuPercent'):.2f} % / {wake:.0f} w/s / {med('energyMilliwatts'):.1f} mW / "
                             f"n={med('count'):.0f}")
            if any(c != "–" for c in cells):
                lines.append(f"| {kind} | " + " | ".join(cells) + " |")
        if lines:
            out += [f"**{step}**", "", "| Kind | " + " | ".join(NAMES[b] for b in browsers) + " |",
                    "|---|" + "---|" * len(browsers)] + lines + [""]
    return "\n".join(out)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("folder")
    ap.add_argument("--warmup", type=int, default=1)
    args = ap.parse_args()
    rows = load(args.folder)
    print(table(rows, args.warmup))
    print()
    print(workload_table(rows, args.warmup))
    extra = breakdown_table(rows, args.warmup)
    if extra:
        print()
        print("Idle windows by process kind (CPU % / wakeups per s / energy / process count; contentBusiest = the busiest "
              "content process, normally the page in front, contentOthers = the rest summed):")
        print()
        print(extra)
