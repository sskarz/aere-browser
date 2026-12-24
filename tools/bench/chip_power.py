#!/usr/bin/env python3
"""Chip power of each browser's work above its OWN idle, from realworld.py's power and everyday suites.

Whole-Mac power above one idle baseline moves by more than the browsers differ between two hours of the same day. Here
every phase is compared with the same launch's idle spans (before and after), and tab switching with the same key presses
that switch nothing.

    chip_power.py <results dir>... [--label <name>=<part of the path>]
    chip_power.py <results dir>... --split scroll      where one phase's extra work was done: CPU ms per second above
                                                       idle by kind of process, and the chip's CPU and GPU watts
    chip_power.py --self-test
"""
import argparse
import json
import pathlib
import re
import statistics
import sys

PHASES = ("idle-visible", "scroll", "switch-none", "switch", "switch-none-after", "idle-visible-after", "idle-hidden",
          "video-clip", "video-youtube", "mix")
COLUMNS = ("idle", "scroll", "keys", "switch", "clip", "youtube", "mix")
KINDS = ("window", "pages", "helpers", "WindowServer", "other")


def middle(phase, field="chipW"):
    """Median of the span's samples: one burst of somebody else's work doesn't move it. None for a phase that doesn't
    count (realworld.py's phase_fault)."""
    samples = phase.get(field) or []
    counts = not phase.get("error") and not phase.get("fault") and phase.get("front", True)
    return statistics.median(samples) if samples and counts else None


def mean(values):
    values = [v for v in values if v is not None]
    return sum(values) / len(values) if values else None


def minus(a, b):
    return None if a is None or b is None else a - b


IDLE, KEYS = ("idle-visible", "idle-visible-after"), ("switch-none", "switch-none-after")


def above(phases, name, field="chipW"):
    """Watts of a phase above idle; `switch` above the keys that switch nothing. Medians, but the reading mix is bursts
    (pages loading), so it is compared by its mean, and so is its idle."""
    phase = phases.get(name) or {}
    rest = [r for r in (phases.get(k) or {} for k in (KEYS if name == "switch" else IDLE)) if middle(r, field) is not None]
    if middle(phase, field) is None or not rest:
        return None
    take = (lambda p: mean(p[field])) if name == "mix" else (lambda p: middle(p, field))
    return take(phase) - mean([take(r) for r in rest])


def costs(phases):
    """Watts by COLUMNS: all but `idle` are above it."""
    keys = [above(phases, name) for name in KEYS]
    return {"idle": mean([middle(phases.get(k) or {}) for k in IDLE]), "scroll": above(phases, "scroll"), "keys": mean(keys),
            "switch": above(phases, "switch"), "clip": above(phases, "video-clip"),
            "youtube": above(phases, "video-youtube"), "mix": above(phases, "mix")}


def kind(name, app):
    """What a browser's process does: the app itself, a page, or anything else it needs (GPU, network, video decoding).
    Gecko's "plugin-container" is mostly pages but also some of its helpers."""
    if name == app:
        return "window"
    return "pages" if re.search(r"WebContent|Renderer|plugin-container", name) else "helpers"


def by_kind(phase):
    """CPU ms per second of one phase by KINDS."""
    out = dict.fromkeys(KINDS, 0.0)
    for name, row in phase["process"]["byName"].items():
        out[kind(name, phase["process"].get("app"))] += row["cpuMsPerS"]
    for name, ms in phase["othersCpuMsPerS"].items():
        out[name if name == "WindowServer" else "other"] += ms
    return out


def split(phases, name):
    """by_kind of a phase above what `above` compares it with, and the chip's CPU and GPU watts."""
    phase = phases.get(name) or {}
    rest = [r for r in (phases.get(k) or {} for k in (KEYS if name == "switch" else IDLE)) if middle(r) is not None]
    if middle(phase) is None or not rest or any("othersCpuMsPerS" not in p for p in (phase, *rest)):
        return None
    kinds, quiet = by_kind(phase), [by_kind(r) for r in rest]
    return {**{k: kinds[k] - mean([q[k] for q in quiet]) for k in KINDS},
            "CPU W": above(phases, name, "cpuW"), "GPU W": above(phases, name, "gpuW")}


def work(phases):
    """What the browser got done, beside the watts: pixels scrolled a second, frames the clip dropped."""
    scroll, clip = phases.get("scroll") or {}, (phases.get("video-clip") or {}).get("playback") or {}
    px = scroll.get("scrolledPx")
    dropped = [clip.get(k, {}).get("dropped") for k in ("start", "end")]
    return {"px/s": px / scroll["process"]["seconds"] if px is not None else None,
            "drops": dropped[1] - dropped[0] if None not in dropped else None}


def runs(root):
    for path in sorted(pathlib.Path(root).rglob("*.jsonl")):
        for line in path.read_text().splitlines():
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if isinstance(rec, dict) and rec.get("suite") in ("power", "everyday") and rec.get("phases") \
                    and (rec.get("validity") or {}).get("verdict") != "INVALID":
                yield path, rec


def self_test():
    def span(*w):
        return {"chipW": list(w)}
    got = costs({"idle-visible": span(1.0, 1.0, 9.0), "idle-visible-after": span(1.2), "scroll": span(1.5),
                 "switch-none": span(1.3), "switch-none-after": span(1.5), "switch": span(2.0)})
    assert {k: round(v, 3) for k, v in got.items() if v is not None} == {"idle": 1.1, "scroll": 0.4, "keys": 0.3,
                                                                        "switch": 0.6}, got
    got = costs({"idle-visible": span(1.0, 1.0, 1.6), "mix": span(1.2, 1.2, 4.2), "video-clip": span(1.5),
                 "video-youtube": dict(span(1.0), fault="the video did not play through")})
    assert (round(got["mix"], 3), got["clip"], got["youtube"], got["switch"]) == (1.0, 0.5, None, None), got

    def busy(window, pages, server, gpu):
        return dict(span(1.0), cpuW=[1.0], gpuW=[gpu], othersCpuMsPerS={"WindowServer": server, "launchd": 1.0},
                    process={"app": "Safari", "byName": {"Safari": {"cpuMsPerS": window}, "com.apple.WebKit.WebContent": {"cpuMsPerS": pages},
                                        "com.apple.WebKit.GPU": {"cpuMsPerS": 2.0}}})
    got = split({"idle-visible": busy(1.0, 1.0, 5.0, 0.1), "scroll": busy(4.0, 11.0, 25.0, 0.3)}, "scroll")
    assert {k: round(v, 3) for k, v in got.items()} == {"window": 3.0, "pages": 10.0, "helpers": 0.0, "WindowServer": 20.0,
                                                        "other": 0.0, "CPU W": 0.0, "GPU W": 0.2}, got
    assert [kind(n, "Google Chrome") for n in ("Google Chrome Helper (Aperitif Renderer)", "Google Chrome Helper (Renderer)",
                                               "Google Chrome Helper", "Google Chrome", "chrome_crashpad_handler")] == [
        "pages", "pages", "helpers", "window", "helpers"]
    assert costs({"idle-visible": {"error": "x"}})["idle"] is None
    print("self-test: ok")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("roots", nargs="*")
    ap.add_argument("--label", action="append", default=[], help="name=part of the path; else the browser's name")
    ap.add_argument("--split", choices=("scroll", "switch", "video-clip", "video-youtube", "mix"))
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    labels = [x.split("=", 1) for x in a.label]
    columns = (*KINDS, "CPU W", "GPU W") if a.split else COLUMNS
    table = {}
    for root in a.roots:
        for path, rec in runs(root):
            name = next((n for n, part in labels if part in str(path)), rec.get("browser") or "?")
            row = split(rec["phases"], a.split) if a.split else costs(rec["phases"])
            if row:
                table.setdefault(name, []).append(dict(row, fps=rec.get("rafFps"), **work(rec["phases"])))
    def middle_of(rows, column):
        v = [r[column] for r in rows if r.get(column) is not None]
        return f"{statistics.median(v):.0f}" if v else "-"
    print(f"{'':<24}{'fps':>5}{'px/s':>6}{'drops':>6}" + "".join(f"{c if a.split else c + ' W':>22}" for c in columns))
    for name, rows in table.items():
        fps = "/".join(sorted({f"{r['fps']:.0f}" for r in rows if r["fps"]}))
        cells = []
        for column in columns:
            v = [r[column] for r in rows if r[column] is not None]
            digits = 2 if column.endswith("W") or not a.split else 0
            cells.append(f"{statistics.median(v):.{digits}f} ({min(v):.{digits}f} to {max(v):.{digits}f})" if v else "-")
        print(f"{name:<24}{fps:>5}{middle_of(rows, 'px/s'):>6}{middle_of(rows, 'drops'):>6}" + "".join(f"{c:>22}" for c in cells))


if __name__ == "__main__":
    sys.exit(main())
