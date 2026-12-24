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
    """Median of the span's samples: one burst of somebody else's work doesn't move it."""
    samples = phase.get(field) or []
    return statistics.median(samples) if samples and not phase.get("error") and phase.get("front", True) else None


def mean(values):
    values = [v for v in values if v is not None]
    return sum(values) / len(values) if values else None


def minus(a, b):
    return None if a is None or b is None else a - b


def costs(phases):
    """Watts by COLUMNS: all but `idle` above idle, `switch` above the keys that switch nothing. The reading mix has
    bursts (pages loading), so its cost is its mean, not its median."""
    w = {name: middle(phases.get(name) or {}) for name in PHASES}
    if w["mix"] is not None:
        w["mix"] = mean(phases["mix"]["chipW"])
    idle = mean([w["idle-visible"], w["idle-visible-after"]])
    keys = mean([w["switch-none"], w["switch-none-after"]])
    return {"idle": idle, "scroll": minus(w["scroll"], w["idle-visible"]), "keys": minus(keys, idle),
            "switch": minus(w["switch"], keys), "clip": minus(w["video-clip"], idle),
            "youtube": minus(w["video-youtube"], idle), "mix": minus(w["mix"], idle)}


def kind(name):
    """What a browser's process does, from its name. Chromium's "Helper" is its GPU, network and utility processes, as
    WebKit's GPU and Networking are; `window` is the app itself. Gecko's names don't tell its helpers from its pages."""
    if re.search(r"WebContent|Renderer|plugin-container", name):
        return "pages"
    return "helpers" if re.search(r"WebKit\.|Helper|VTDecoder", name) else "window"


def by_kind(phase):
    """CPU ms per second of one phase by KINDS."""
    out = dict.fromkeys(KINDS, 0.0)
    for name, row in phase["process"]["byName"].items():
        out[kind(name)] += row["cpuMsPerS"]
    for name, ms in phase["othersCpuMsPerS"].items():
        out[name if name == "WindowServer" else "other"] += ms
    return out


def split(phases, name):
    """by_kind of a phase above its reference (idle; for `switch` the keys alone), and the chip's CPU and GPU watts."""
    before, after = ("switch-none", "switch-none-after") if name == "switch" else ("idle-visible", "idle-visible-after")
    phase, rest = phases.get(name) or {}, [phases.get(k) or {} for k in (before, after)]
    rest = [r for r in rest if middle(r) is not None and "othersCpuMsPerS" in r]
    if middle(phase) is None or not rest or "othersCpuMsPerS" not in phase:
        return None
    kinds, idle = by_kind(phase), [by_kind(r) for r in rest]
    out = {k: kinds[k] - mean([i[k] for i in idle]) for k in KINDS}
    for label, field in (("CPU W", "cpuW"), ("GPU W", "gpuW")):
        out[label] = minus(mean(phase.get(field) or []), mean([mean(r.get(field) or []) for r in rest]))
    return out


def runs(root):
    for path in sorted(pathlib.Path(root).rglob("*.jsonl")):
        for line in path.read_text().splitlines():
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if isinstance(rec, dict) and rec.get("suite") in ("power", "everyday") and rec.get("phases"):
                yield path, rec


def self_test():
    def span(*w):
        return {"chipW": list(w)}
    got = costs({"idle-visible": span(1.0, 1.0, 9.0), "idle-visible-after": span(1.2), "scroll": span(1.5),
                 "switch-none": span(1.3), "switch-none-after": span(1.5), "switch": span(2.0)})
    assert {k: round(v, 3) for k, v in got.items() if v is not None} == {"idle": 1.1, "scroll": 0.5, "keys": 0.3,
                                                                        "switch": 0.6}, got
    got = costs({"idle-visible": span(1.0), "mix": span(1.0, 1.0, 4.0), "video-clip": span(1.5)})
    assert (got["mix"], got["clip"], got["youtube"], got["switch"]) == (1.0, 0.5, None, None), got

    def busy(window, pages, server, gpu):
        return dict(span(1.0), cpuW=[1.0], gpuW=[gpu], othersCpuMsPerS={"WindowServer": server, "launchd": 1.0},
                    process={"byName": {"Safari": {"cpuMsPerS": window}, "com.apple.WebKit.WebContent": {"cpuMsPerS": pages},
                                        "com.apple.WebKit.GPU": {"cpuMsPerS": 2.0}}})
    got = split({"idle-visible": busy(1.0, 1.0, 5.0, 0.1), "scroll": busy(4.0, 11.0, 25.0, 0.3)}, "scroll")
    assert {k: round(v, 3) for k, v in got.items()} == {"window": 3.0, "pages": 10.0, "helpers": 0.0, "WindowServer": 20.0,
                                                        "other": 0.0, "CPU W": 0.0, "GPU W": 0.2}, got
    assert [kind(n) for n in ("Google Chrome Helper (Renderer)", "Google Chrome Helper", "Aere Browser Dev",
                              "plugin-container")] == ["pages", "helpers", "window", "pages"]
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
                table.setdefault(name, []).append(dict(row, fps=rec.get("rafFps")))
    print(f"{'':<20}{'fps':>5}" + "".join(f"{c if a.split else c + ' W':>22}" for c in columns))
    for name, rows in table.items():
        fps = "/".join(sorted({f"{r['fps']:.0f}" for r in rows if r["fps"]}))
        cells = []
        for column in columns:
            v = [r[column] for r in rows if r[column] is not None]
            digits = 2 if column.endswith("W") or not a.split else 0
            cells.append(f"{statistics.median(v):.{digits}f} ({min(v):.{digits}f} to {max(v):.{digits}f})" if v else "-")
        print(f"{name:<20}{fps:>5}" + "".join(f"{c:>22}" for c in cells))


if __name__ == "__main__":
    sys.exit(main())
