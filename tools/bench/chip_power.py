#!/usr/bin/env python3
"""Chip power of each browser's work above its OWN idle, from realworld.py's power suite.

Whole-Mac power above one idle baseline moves by more than the browsers differ between two hours of the same day. Here
every phase is compared with the same launch's idle spans (before and after), and tab switching with the same key presses
that switch nothing.

    chip_power.py <results dir>... [--label <name>=<part of the path>]
    chip_power.py --self-test
"""
import argparse
import json
import pathlib
import statistics
import sys

PHASES = ("idle-visible", "scroll", "switch-none", "switch", "switch-none-after", "idle-visible-after", "idle-hidden")


def middle(phase):
    """Median of the span's samples: one burst of somebody else's work doesn't move it."""
    samples = phase.get("chipW") or []
    return statistics.median(samples) if samples and not phase.get("error") and phase.get("front", True) else None


def mean(values):
    values = [v for v in values if v is not None]
    return sum(values) / len(values) if values else None


def minus(a, b):
    return None if a is None or b is None else a - b


def costs(phases):
    """{idle, scroll, keys, switch} in watts: the last three above idle, `switch` above the keys that switch nothing."""
    w = {name: middle(phases.get(name) or {}) for name in PHASES}
    idle = mean([w["idle-visible"], w["idle-visible-after"]])
    keys = mean([w["switch-none"], w["switch-none-after"]])
    return {"idle": idle, "scroll": minus(w["scroll"], w["idle-visible"]), "keys": minus(keys, idle),
            "switch": minus(w["switch"], keys)}


def runs(root):
    for path in sorted(pathlib.Path(root).rglob("*.jsonl")):
        for line in path.read_text().splitlines():
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if isinstance(rec, dict) and rec.get("suite") == "power" and rec.get("phases"):
                yield path, rec


def self_test():
    def span(*w):
        return {"chipW": list(w)}
    got = costs({"idle-visible": span(1.0, 1.0, 9.0), "idle-visible-after": span(1.2), "scroll": span(1.5),
                 "switch-none": span(1.3), "switch-none-after": span(1.5), "switch": span(2.0)})
    assert {k: round(v, 3) for k, v in got.items()} == {"idle": 1.1, "scroll": 0.5, "keys": 0.3, "switch": 0.6}, got
    assert costs({"idle-visible": {"error": "x"}})["idle"] is None
    print("self-test: ok")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("roots", nargs="*")
    ap.add_argument("--label", action="append", default=[], help="name=part of the path; else the browser's name")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    labels = [x.split("=", 1) for x in a.label]
    table = {}
    for root in a.roots:
        for path, rec in runs(root):
            name = next((n for n, part in labels if part in str(path)), rec.get("browser") or "?")
            table.setdefault(name, []).append(costs(rec["phases"]))
    print(f"{'':<24}{'runs':>5}" + "".join(f"{c + ' W':>24}" for c in ("idle", "scroll", "keys", "switch")))
    for name, rows in table.items():
        cells = []
        for column in ("idle", "scroll", "keys", "switch"):
            v = [r[column] for r in rows if r[column] is not None]
            cells.append(f"{statistics.median(v):.2f} ({min(v):.2f} to {max(v):.2f})" if v else "-")
        print(f"{name:<24}{len(rows):>5}" + "".join(f"{c:>24}" for c in cells))


if __name__ == "__main__":
    sys.exit(main())
