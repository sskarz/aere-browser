#!/usr/bin/env python3
"""CPU time of every process on the Mac over a span, by process name.

The benchmark counts only the processes a browser is responsible for. Drawing that WindowServer does for a window, or
work in a system daemon, shows up in the whole-Mac power and nowhere else; this names it. Needs no root: `ps` reports
the CPU time of every user's processes.

    system_cpu.py watch --seconds 60 --label "blend off, round 1" --out cpu.jsonl
    system_cpu.py compare cpu.jsonl          a column per label, median over its rows
    system_cpu.py --self-test
"""
import argparse
import json
import os
import re
import statistics
import subprocess
import sys
import time


def cpu_seconds(text):
    """`ps` CPU time ([dd-][hh:]mm:ss.cc) in seconds."""
    days, _, clock = text.rpartition("-")
    total = 0.0
    for part in clock.split(":"):
        total = total * 60 + float(part)
    return total + int(days or 0) * 86_400


def parse(ps_text):
    """{pid: (name, seconds)} from `ps -axo pid=,time=,comm=`."""
    rows = {}
    for line in ps_text.splitlines():
        found = re.match(r"\s*(\d+)\s+([\d:.-]+)\s+(.+?)\s*$", line)
        if found:
            rows[int(found[1])] = (os.path.basename(found[3]), cpu_seconds(found[2]))
    return rows


def used(before, after, seconds):
    """Milliseconds of CPU per second by name. A process that started during the span counts from zero; one that ended
    is lost (its last value can't be read)."""
    total = {}
    for pid, (name, end) in after.items():
        start = before[pid][1] if pid in before and before[pid][0] == name else 0.0
        if end > start:
            total[name] = total.get(name, 0.0) + (end - start) * 1000 / seconds
    return {name: round(ms, 2) for name, ms in sorted(total.items(), key=lambda item: -item[1])}


def snapshot():
    return parse(subprocess.run(["ps", "-axo", "pid=,time=,comm="], capture_output=True, text=True, check=True).stdout)


def table(rows, top):
    labels = list(dict.fromkeys(row["label"] for row in rows))

    def middle(label, name):
        return statistics.median(row["ms_per_s"].get(name, 0.0) for row in rows if row["label"] == label)
    names = {name for row in rows for name in row["ms_per_s"]}
    ranked = sorted(names, key=lambda name: -max(middle(label, name) for label in labels))[:top]
    lines = ["| CPU ms per second | " + " | ".join(labels) + " |", "|---|" + "---|" * len(labels)]
    lines += [f"| {name} | " + " | ".join(f"{middle(label, name):.1f}" for label in labels) + " |" for name in ranked]
    totals = [statistics.median(sum(row["ms_per_s"].values()) for row in rows if row["label"] == label) for label in labels]
    return "\n".join(lines + ["| **all processes** | " + " | ".join(f"{total:.1f}" for total in totals) + " |"])


def self_test():
    before = parse("    1   1:00.00 /sbin/launchd\n  150  10:00.50 /System/A b/WindowServer\n  9 0:01.00 /old\n")
    after = parse("    1   1:00.00 /sbin/launchd\n  150  10:03.50 /System/A b/WindowServer\n  200 0:00.30 /x/new\n")
    assert cpu_seconds("1-02:03:04.50") == 93_784.5
    assert used(before, after, 10) == {"WindowServer": 300.0, "new": 30.0}, used(before, after, 10)
    rows = [{"label": "a", "ms_per_s": {"W": ms}} for ms in (1, 9, 2)] + [{"label": "b", "ms_per_s": {"X": 4}}]
    assert "| W | 2.0 | 0.0 |" in table(rows, 5), table(rows, 5)
    print("self-test ok")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--self-test", action="store_true")
    commands = parser.add_subparsers(dest="command")
    watch = commands.add_parser("watch")
    watch.add_argument("--seconds", type=float, default=60)
    watch.add_argument("--label", required=True)
    watch.add_argument("--out", required=True)
    compare = commands.add_parser("compare")
    compare.add_argument("file")
    compare.add_argument("--top", type=int, default=15)
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if args.command == "watch":
        before, start = snapshot(), time.monotonic()
        time.sleep(args.seconds)
        after, seconds = snapshot(), time.monotonic() - start
        row = {"label": args.label, "seconds": round(seconds, 2), "ms_per_s": used(before, after, seconds)}
        with open(args.out, "a") as file:
            file.write(json.dumps(row) + "\n")
        return print(table([row], 12))
    if args.command == "compare":
        with open(args.file) as file:
            return print(table([json.loads(line) for line in file if line.strip()], args.top))
    parser.print_help()
    sys.exit(64)


if __name__ == "__main__":
    main()
