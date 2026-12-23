#!/usr/bin/env python3
"""ab-table.py <harness dir> <OUT of ab-night.sh>: median, lowest to highest and number of runs of every row, a column per variant.

The Mac's power is the reading itself (W, idle included): each chunk has its own idle baseline, which only adds noise here."""
import glob
import json
import os
import re
import statistics
import sys

sys.path.insert(0, sys.argv[1])
import realworld as rw  # noqa: E402

ORDER = ["after", "freshskip", "blend", "clip", "blend,clip"]
rows, dropped = {}, []
for path in sorted(glob.glob(os.path.join(sys.argv[2], "*-r[0-9]-*", "runs.jsonl"))):
    suite, variant = re.match(r"(\w+)-r\d-(.+)", os.path.basename(os.path.dirname(path))).groups()
    with open(path) as file:
        runs = [json.loads(line) for line in file if line.strip()]
    runs = [run for run in runs if run.get("suite") == suite]
    for run in runs:
        validity = run.get("validity", {})
        if validity.get("verdict") != "VALID":
            dropped.append(f"{os.path.basename(os.path.dirname(path))}: {validity.get('verdict')} {validity.get('reasons')}")
        if validity.get("verdict") not in ("VALID", "PARTIAL"):
            continue
        for phase, span in (run.get("phases") or {}).items():
            watts = (span.get("power") or {}).get("sys_power")
            if watts is not None and not span.get("error") and span.get("front") is not False and span.get("stillHidden") is not False:
                rows.setdefault(f"whole Mac, {phase} (W)", {}).setdefault(variant, []).append(round(watts, 3))
    for row, by_browser in rw.ardia_values(runs)[0].items():
        if not row.startswith("power-"):
            for value in by_browser.get("aere", []):
                rows.setdefault(row, {}).setdefault(variant, []).append(value)
used = [v for v in ORDER if any(v in cells for cells in rows.values())]
print("| Row | " + " | ".join(used) + " |\n|---|" + "---|" * len(used))
for row, cells in rows.items():
    def cell(values):
        return f"{statistics.median(values):g} ({min(values):g} to {max(values):g}, n={len(values)})" if values else "–"
    print(f"| {row} | " + " | ".join(cell(cells.get(v)) for v in used) + " |")
if dropped:
    print("\nNot fully valid (PARTIAL: its good rows are counted; INVALID: left out):\n- " + "\n- ".join(dropped))
