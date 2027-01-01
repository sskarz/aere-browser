#!/usr/bin/env python3
"""Helpers for tools/e2e.sh: the expectations file, result bundles, retries, the flake log and --verify.

Run with /usr/bin/python3 -I (no third-party modules). Subcommands:

  expectations check                 validate tools/e2e-expectations.txt against the test sources; exit 65 on errors
  expectations list <section>...     print the ids in the given sections (solo, flaky, slow, quarantined, nightly,
                                     ultrawide), one per line
  failures <xcresult>...             print the failed tests of result bundles: "<id>\t<seconds>\t<first message line>"
  verdict ...                        combine the main / solo / retry passes into passed, flaky and failed, append
                                     them to the flake log and print the summary. Exit 0 clean (or only known
                                     flaky), 1 failed, 2 a result bundle unreadable (a failure), 3 only NEW flaky
  flake-report [--days N] [--log P]  top offenders in the flake log
  changed-tests [--base REF]         the test methods the branch adds or changes against REF (default origin/main),
                                     committed or not, as <Class>/<testMethod>
  times <xcresult>...                write the seconds of every passed test to tools/e2e-times.tsv (after a full run)
  premerge [--workers N] [--seconds S] [--base REF]
                                     the tests tools/e2e.sh --premerge runs: the [premerge] list, the tests this branch
                                     changes, then those nearest the change that still fit S seconds on N workers
  plan-lpt [--workers N] [--summary] [--only ID ...] [--skip ID ...]
                                     read-only LPT shard planner / estimated makespan diagnostic using recorded
                                     timings in tools/e2e-times.tsv (does not alter XCTest selection or dispatch)

Test ids are written as <Class>/<testMethod> (no "()"), the form -only-testing takes after "Aere BrowserE2ETests/".
"""
import argparse
import datetime as dt
import json
import math
import os
import re
import subprocess
import sys
from collections import Counter, defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TESTS_DIR = os.path.join(ROOT, "Aere BrowserE2ETests")
EXPECTATIONS = os.path.join(ROOT, "tools", "e2e-expectations.txt")
SECTIONS = ("solo", "flaky", "slow", "quarantined", "nightly", "ultrawide", "premerge", "release")
TIMES = os.path.join(ROOT, "tools", "e2e-times.tsv")
DEFAULT_LOG = os.path.expanduser("~/Library/Logs/Aere/e2e-flakes.tsv")
LOG_FIELDS = ("time", "commit", "branch", "slot", "workers", "test", "outcome", "seconds", "message")


# MARK: Test sources

MODIFIERS = r"(?:(?:public|internal|private|fileprivate|open|final|nonisolated|override|static|class|mutating)\s+)*"
TYPE_RE = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*" + MODIFIERS + r"(class|extension|struct|enum|actor)\s+(\w+)\s*(?::\s*(\w+))?")
FUNC_RE = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*" + MODIFIERS + r"func\s+(\w+)\s*[(<]")
LEAD_RE = re.compile(r"^\s*(?:///|//|@\w+)")       # doc comments and attributes belong to the method below


def swift_files(folder=TESTS_DIR):
    for base, dirs, files in os.walk(folder):
        dirs.sort()
        for name in sorted(files):
            if name.endswith(".swift"):
                yield os.path.join(base, name)


def test_classes(files):
    """Names of the XCTestCase subclasses declared in the files (directly or through another test class)."""
    parents = {}
    for path in files:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                m = TYPE_RE.match(line)
                if m and m.group(1) == "class" and m.group(3):
                    parents[m.group(2)] = m.group(3)
    found = set()
    for name in parents:
        seen, cur = set(), name
        while cur in parents and cur not in seen:
            seen.add(cur)
            cur = parents[cur]
        if cur == "XCTestCase":
            found.add(name)
    found.discard("AereE2ETestCase")
    return found


def body_end(lines, start):
    """1-based last line of the declaration starting on line `start`: where its braces balance again. Skips
    comments and string literals (single-line and \"\"\"multi-line\"\"\"); interpolations hold no braces here."""
    depth, opened = 0, False
    in_block, in_multi = 0, False
    for i in range(start - 1, len(lines)):
        line = lines[i]
        j, in_str = 0, False
        while j < len(line):
            two, ch = line[j:j + 2], line[j]
            if in_block:
                if two == "*/":
                    in_block -= 1; j += 2; continue
                if two == "/*":
                    in_block += 1; j += 2; continue
                j += 1; continue
            if in_multi:
                if line.startswith('"""', j):
                    in_multi = False; j += 3; continue
                j += 2 if ch == "\\" else 1; continue
            if in_str:
                if ch == "\\":
                    j += 2; continue
                if ch == '"':
                    in_str = False
                j += 1; continue
            if two == "//":
                break
            if two == "/*":
                in_block += 1; j += 2; continue
            if line.startswith('"""', j):
                in_multi = True; j += 3; continue
            if ch == '"':
                in_str = True
            elif ch == "{":
                depth += 1; opened = True
            elif ch == "}":
                depth -= 1
                if opened and depth <= 0:
                    return i + 1
            j += 1
    return len(lines)


def test_methods(path, classes):
    """[(class, method, first line, last line)] for the test methods in one file, first line including the doc
    comment and attributes above the method, last line its closing brace. Lines are 1-based."""
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().split("\n")
    out = []
    current_type = None
    i = 0
    while i < len(lines):
        line = lines[i]
        t = TYPE_RE.match(line)
        if t and not line.startswith((" ", "\t")):
            current_type = t.group(2) if t.group(2) in classes else None
            i += 1
            continue
        m = FUNC_RE.match(line)
        if m and current_type and m.group(1).startswith("test"):
            first = i + 1
            while first > 1 and LEAD_RE.match(lines[first - 2]):
                first -= 1
            last = body_end(lines, i + 1)
            out.append((current_type, m.group(1), first, last))
            i = last
            continue
        i += 1
    return out


def all_tests():
    files = list(swift_files())
    classes = test_classes(files)
    tests = set()
    for path in files:
        for cls, method, _, _ in test_methods(path, classes):
            tests.add("{}/{}".format(cls, method))
    return classes, tests


# MARK: Expectations file

def parse_expectations(path=EXPECTATIONS):
    """[(section, id, added, expires, reason, line number)] and a list of syntax errors."""
    entries, errors = [], []
    section = None
    if not os.path.exists(path):
        return entries, ["{} is missing".format(path)]
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            m = re.fullmatch(r"\[(\w+)\]", line)
            if m:
                section = m.group(1).lower()
                if section not in SECTIONS:
                    errors.append("line {}: unknown section [{}] (use {})".format(n, m.group(1), ", ".join(SECTIONS)))
                continue
            if section is None:
                errors.append("line {}: entry before any [section]".format(n))
                continue
            parts = [p.strip() for p in line.split("|")]
            if len(parts) != 4:
                errors.append("line {}: expected '<test id> | <added> | <expires or -> | <reason>'".format(n))
                continue
            test_id, added, expires, reason = parts
            dates = []
            for label, value in (("added", added), ("expires", expires)):
                if label == "expires" and value == "-":
                    dates.append(None)
                    continue
                try:
                    dates.append(dt.date.fromisoformat(value))
                except ValueError:
                    errors.append("line {}: {} date '{}' is not YYYY-MM-DD".format(n, label, value))
                    dates.append(None)
            if not reason:
                errors.append("line {}: every entry needs a reason".format(n))
            if section == "quarantined" and expires == "-":
                errors.append("line {}: a quarantined test needs an expiry date".format(n))
            entries.append((section, test_id, dates[0], dates[1], reason, n))
    return entries, errors


def check_expectations(today=None):
    today = today or dt.date.today()
    entries, errors = parse_expectations()
    warnings = []
    classes, tests = all_tests()
    seen = {}
    for section, test_id, added, expires, reason, n in entries:
        cls, _, method = test_id.partition("/")
        if method:
            if test_id not in tests:
                errors.append("line {}: no test {} in Aere BrowserE2ETests (renamed or deleted? update the file)".format(n, test_id))
        elif cls not in classes:
            errors.append("line {}: no test class {} in Aere BrowserE2ETests".format(n, cls))
        if (section, test_id) in seen:
            errors.append("line {}: {} is already in [{}] on line {}".format(n, test_id, section, seen[(section, test_id)]))
        seen[(section, test_id)] = n
        if expires and expires < today:
            if section == "quarantined":
                errors.append("line {}: the quarantine of {} expired on {}: fix the test or renew it with a reason".format(n, test_id, expires))
            else:
                warnings.append("line {}: [{}] {} expired on {}: is it still true?".format(n, section, test_id, expires))
    special = {i for section, i, *_ in entries if section in ("solo", "quarantined", "nightly")}
    for section, test_id, _, _, _, n in entries:
        if section == "premerge" and (test_id in special or test_id.split("/")[0] in special):
            errors.append("line {}: {} can't be in [premerge] and in [solo], [quarantined] or [nightly]".format(n, test_id))
    return entries, errors, warnings


def stale_times(tests):
    """Rows of tools/e2e-times.tsv that name no test any more (renamed or deleted): harmless, but worth a cleanup."""
    return sorted(i for i in read_times() if i not in tests)


# MARK: Result bundles

def xcresult_tests(path):
    """The `tests` JSON of a result bundle, or None."""
    try:
        out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", path, "--compact"],
                             capture_output=True, text=True, check=False).stdout
        return json.loads(out)
    except Exception:
        return None


def secs(node):
    d = node.get("durationInSeconds")
    if isinstance(d, (int, float)):
        return float(d)
    total = 0.0
    for part in str(node.get("duration", "")).split():
        try:
            if part.endswith("ms"):
                total += float(part[:-2]) / 1000
            elif part.endswith("s"):
                total += float(part[:-1])
            elif part.endswith("m"):
                total += float(part[:-1]) * 60
            elif part.endswith("h"):
                total += float(part[:-1]) * 3600
        except ValueError:
            pass
    return total


def failures_outside_tests(root):
    """Failure messages that belong to no test case: a class's setUp / tearDown, a crashed or never-started host.
    [(where, message)]."""
    found = []

    def walk(node, where):
        kind = node.get("nodeType", "")
        if kind == "Test Case":
            return
        if kind == "Failure Message":
            found.append((where, (node.get("name") or "").splitlines()[0] if node.get("name") else ""))
            return
        name = node.get("name") or where
        for child in node.get("children", []) or []:
            walk(child, name)

    for node in (root or {}).get("testNodes", []) or []:
        walk(node, "?")
    return found


def test_cases(root):
    """{id: (result, seconds, first failure or skip message)} for every test case in a `tests` JSON."""
    cases = {}

    def walk(node, cls=None):
        kind = node.get("nodeType", "")
        if kind == "Test Suite":
            cls = node.get("name", cls)
        if kind == "Test Case":
            ident = node.get("nodeIdentifier") or "{}/{}".format(cls, node.get("name", "?"))
            ident = ident.split("/", 1)[1] if ident.startswith("Aere BrowserE2ETests/") else ident
            if ident.endswith("()"):
                ident = ident[:-2]
            message = ""
            stack = list(node.get("children", []) or [])
            while stack and not message:
                child = stack.pop(0)
                if child.get("nodeType") in ("Failure Message", "Skip Message"):
                    message = (child.get("name") or "").splitlines()[0] if child.get("name") else ""
                stack.extend(child.get("children", []) or [])
            result = node.get("result", "?")
            prev = cases.get(ident)
            if prev and prev[0] == "Failed":
                result = "Failed"
            cases[ident] = (result, secs(node), message)
            return
        for child in node.get("children", []) or []:
            walk(child, cls)

    for node in (root or {}).get("testNodes", []) or []:
        walk(node)
    return cases


def cmd_failures(args):
    for path in args.bundles:
        root = xcresult_tests(path) if os.path.isdir(path) else None
        for ident, (result, seconds, message) in sorted(test_cases(root).items()):
            if result == "Failed":
                print("{}\t{:.1f}\t{}".format(ident, seconds, message.replace("\t", " ")))
    return 0


# MARK: Verdict and flake log

def load_cases(paths, outside=None):
    merged, readable = {}, True
    for path in paths:
        root = xcresult_tests(path) if os.path.isdir(path) else None
        if root is None:
            readable = False
            continue
        for ident, case in test_cases(root).items():
            if ident not in merged or case[0] == "Failed":
                merged[ident] = case
        if outside is not None:
            outside.extend(failures_outside_tests(root))
    return merged, readable


def append_log(path, rows):
    if not rows:
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    new = not os.path.exists(path)
    with open(path, "a", encoding="utf-8") as f:
        if new:
            f.write("\t".join(LOG_FIELDS) + "\n")
        for row in rows:
            f.write("\t".join(str(row.get(k, "")).replace("\t", " ").replace("\n", " ") for k in LOG_FIELDS) + "\n")


# Verdict exit codes (tools/e2e.sh maps them to its own exit status).
VERDICT_OK, VERDICT_FAILED, VERDICT_UNREADABLE, VERDICT_NEW_FLAKY = 0, 1, 2, 3


def cmd_verdict(args):
    """0: nothing failed, or every failure passed alone and is listed under [flaky]. 1: a test failed again alone (or
    wasn't retried), or something failed outside a test. 2: a result bundle (main or solo) couldn't be read: the run
    can't be trusted, a failure. 3: the only problem is NEW flaky tests (failed, passed alone, not listed)."""
    outside = []
    main, main_ok = load_cases(args.main, outside)
    if not main:
        print("    (could not read the test results; the run counts as failed)")
        return VERDICT_UNREADABLE
    failed_first = {i: c for i, c in main.items() if c[0] == "Failed"}
    retry, retry_ok = load_cases(args.retry) if args.retry else ({}, True)
    known_flaky = set()
    entries, _ = parse_expectations()
    for section, test_id, *_ in entries:
        if section == "flaky":
            known_flaky.add(test_id)

    def is_known(ident):
        return ident in known_flaky or ident.split("/", 1)[0] in known_flaky

    flaky, failed = [], []
    for ident in sorted(failed_first):
        r = retry.get(ident)
        if r and r[0] in ("Passed", "Expected Failure"):
            flaky.append(ident)
        else:
            failed.append(ident)
    passed = sum(1 for c in main.values() if c[0] in ("Passed", "Expected Failure"))
    skipped = sum(1 for c in main.values() if c[0] == "Skipped")

    now = dt.datetime.now().astimezone().isoformat(timespec="seconds")
    rows = []
    for ident in sorted(failed_first):
        outcome = "failed" if ident in failed else ("flaky-known" if is_known(ident) else "flaky")
        if args.no_retry:
            outcome = "failed-no-retry"
        result, seconds, message = failed_first[ident]
        rows.append(dict(time=now, commit=args.commit, branch=args.branch, slot=args.slot, workers=args.workers,
                         test=ident, outcome=outcome, seconds="{:.1f}".format(seconds), message=message[:300]))
    if args.log:
        try:
            append_log(args.log, rows)
        except OSError as e:
            print("    (could not write the flake log {}: {})".format(args.log, e))

    new_flaky = [ident for ident in flaky if not is_known(ident)]
    print("==> Verdict: {} passed, {} flaky ({} new), {} failed, {} skipped{}".format(
        passed, len(flaky), len(new_flaky), len(failed), skipped,
        ", {} failure(s) outside a test".format(len(outside)) if outside else ""))
    if args.name_skipped:
        for ident in sorted(i for i, c in main.items() if c[0] == "Skipped"):
            print("    SKIPPED {}  [check this one by hand] {}".format(ident, main[ident][2][:200]))
    for ident in flaky:
        if is_known(ident):
            print("    FLAKY {}  [known flaky (tools/e2e-expectations.txt)]".format(ident))
        else:
            # (Review C2) Fails the run: an order-dependent regression looks exactly like this.
            print("    NEW FLAKY {}  [failed in the run, passed alone, not listed under [flaky]: fails the run]".format(ident))
        print("          first failure: {}".format(failed_first[ident][2][:200]))
    for ident in failed:
        why = "failed again alone" if ident in retry else ("not retried" if args.no_retry or not args.retry else "failed; no retry result")
        print("    FAILED {}  [{}]".format(ident, why))
        print("          {}".format(failed_first[ident][2][:200]))
    for where, message in outside:
        print("    FAILED outside a test, in {}  [a class's setUp/tearDown or the test host; never retried]".format(where))
        print("          {}".format(message[:200]))
    if args.retry and not retry_ok:
        print("    (the retry pass left no readable result; its failures count as failed)")
    if not main_ok:
        print("    (a result bundle of the run (main or solo pass) could not be read: its tests may not have run;"
              " the run counts as failed)")
    if rows and args.log:
        print("    flake log: {} (tools/e2e.sh --flake-report)".format(args.log))
    if failed or outside:
        return VERDICT_FAILED
    if not main_ok:
        return VERDICT_UNREADABLE
    if new_flaky:
        return VERDICT_NEW_FLAKY
    return VERDICT_OK


def read_log(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8", errors="replace") as f:
        header = f.readline().rstrip("\n").split("\t")
        return [dict(zip(header, line.rstrip("\n").split("\t"))) for line in f if line.strip()]


def cmd_flake_report(args):
    rows = read_log(args.log)
    since = dt.datetime.now().astimezone() - dt.timedelta(days=args.days)
    recent = []
    for r in rows:
        try:
            if dt.datetime.fromisoformat(r.get("time", "")) >= since:
                recent.append(r)
        except ValueError:
            pass
    if not recent:
        print("No failures logged in the last {} days ({}).".format(args.days, args.log))
        return 0
    entries, _ = parse_expectations()
    listed = defaultdict(list)
    for section, test_id, *_ in entries:
        listed[test_id].append(section)
    by_test = defaultdict(Counter)
    for r in recent:
        by_test[r.get("test", "?")][r.get("outcome", "?")] += 1
    runs = len({(r.get("time"), r.get("slot")) for r in recent})
    print("Failures in the last {} days ({} runs with a failure, {}):".format(args.days, runs, args.log))
    print("  total  flaky  failed  test")
    ranked = sorted(by_test.items(), key=lambda kv: (-sum(kv[1].values()), kv[0]))
    for test, counts in ranked[:args.top]:
        flaky = counts["flaky"] + counts["flaky-known"]
        hard = counts["failed"] + counts["failed-no-retry"]
        sections = listed.get(test) or listed.get(test.split("/", 1)[0]) or []
        note = "  [{}]".format(", ".join(sections)) if sections else ("  <- not in tools/e2e-expectations.txt" if flaky >= 2 else "")
        print("  {:5d}  {:5d}  {:6d}  {}{}".format(sum(counts.values()), flaky, hard, test, note))
    return 0


# MARK: Changed tests (--verify)

def git(*cmd):
    return subprocess.run(["git", "-C", ROOT, *cmd], capture_output=True, text=True, check=False)


def changed_tests(base):
    mb = git("merge-base", base, "HEAD")
    if mb.returncode != 0:
        raise SystemExit("error: no merge base with {} (fetch it first)".format(base))
    merge_base = mb.stdout.strip()
    rel_tests = os.path.relpath(TESTS_DIR, ROOT)
    touched = defaultdict(set)    # file -> new-side line numbers (None = whole file)
    diff = git("diff", "-U0", "--no-ext-diff", "--no-renames", merge_base, "--", rel_tests).stdout
    current = None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            name = line[4:].rstrip("\t")    # git ends a name holding a space with a tab
            if name.startswith('"'):
                name = name[1:-1].encode("latin-1").decode("unicode_escape").encode("latin-1").decode("utf-8")
            current = None if name == "/dev/null" else os.path.join(ROOT, name[2:] if name.startswith("b/") else name)
        elif line.startswith("@@") and current:
            m = re.match(r"@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@", line)
            if m:
                start, count = int(m.group(1)), int(m.group(2) or "1")
                touched[current].update(range(start, start + max(count, 1)))
    untracked = git("ls-files", "-o", "--exclude-standard", "-z", "--", rel_tests).stdout
    for name in filter(None, untracked.split("\0")):
        touched[os.path.join(ROOT, name)] = None
    files = list(swift_files())
    classes = test_classes(files)
    picked, helpers = [], set()
    for path, lines in sorted(touched.items()):
        if not path.endswith(".swift") or not os.path.exists(path):
            continue
        methods = test_methods(path, classes)
        covered = set()
        for cls, method, first, last in methods:
            span = set(range(first, last + 1))
            if lines is None or span & lines:
                picked.append("{}/{}".format(cls, method))
                covered |= span
        if lines:
            with open(path, encoding="utf-8", errors="replace") as f:
                text = f.read().split("\n")
            outside = {n for n in lines - covered if 0 < n <= len(text) and text[n - 1].strip()}
            if outside:
                helpers.add(os.path.relpath(path, ROOT))
    return sorted(set(picked)), sorted(helpers)


def cmd_changed_tests(args):
    picked, helpers = changed_tests(args.base)
    for ident in picked:
        print(ident)
    for path in helpers:
        print("note: {} changed outside test methods (helpers, fixtures); those changes are covered only by the tests above".format(path), file=sys.stderr)
    return 0


# MARK: --premerge

NEW_TEST_SECONDS = 4.0      # what a test without a recorded time counts as


def cmd_times(args):
    cases, readable = load_cases(args.bundles)
    if not readable or not cases:
        print("error: could not read every result bundle", file=sys.stderr)
        return 1
    passed = {i: s for i, (result, s, _) in cases.items() if result in ("Passed", "Expected Failure")}
    _, known = all_tests()
    passed = {**read_times(), **passed}      # a partial run updates its own tests and leaves the rest
    with open(TIMES, "w", encoding="utf-8") as f:
        f.write("# Seconds each E2E test took in the last recorded full run (tools/e2e-support.py times <xcresult>...).\n"
                "# tools/e2e.sh --premerge uses them to stay under its time limit; a test not listed was skipped or is new.\n")
        for ident in sorted(i for i in passed if i in known):
            f.write("{}\t{:.1f}\n".format(ident, max(passed[ident], 0.1)))
    print("{} tests, {:.0f} s".format(len(passed), sum(passed.values())))
    return 0


def read_times():
    """Read validated finite nonnegative test timings from tools/e2e-times.tsv."""
    times = {}
    if not os.path.exists(TIMES):
        return times
    with open(TIMES, encoding="utf-8") as f:
        for line_no, line in enumerate(f, 1):
            raw = line.rstrip("\n")
            if not raw or raw.startswith("#"):
                continue
            ident, sep, seconds = raw.partition("\t")
            if not sep or not ident:
                continue
            try:
                value = float(seconds)
            except ValueError:
                print("warning: ignoring invalid timing row {}: {}".format(line_no, raw), file=sys.stderr)
                continue
            if not math.isfinite(value) or value < 0.0 or value > 86_400.0:
                print("warning: ignoring non-finite, negative, or oversized (>24h) timing row {}: {}".format(line_no, raw), file=sys.stderr)
                continue
            times[ident] = value
    return times


def longest_worker(class_seconds, workers):
    """The most seconds the busiest worker can need. XCTest hands out whole classes, to whichever worker is free, in an
    order of its own: at worst the longest class starts last, after everything else was shared out evenly."""
    longest = max(class_seconds.values(), default=0.0)
    return (sum(class_seconds.values()) - longest) / workers + longest


def plan_lpt_shards(times, workers=1, only_selectors=(), skip_selectors=()):
    """Assign recorded classes into deterministic LPT shards across `workers`.

    Returns (shards, class_weights, makespan) where shards is a list of (total_seconds, [class_names]).
    Uses only validated finite nonnegative recorded durations from tools/e2e-times.tsv and sorted reduction
    so floating-point totals never depend on hash iteration order.
    """
    target = "Aere BrowserE2ETests"
    prefix = target + "/"
    norm_only = [s[len(prefix):] if s.startswith(prefix) else s for s in only_selectors]
    norm_skip = [s[len(prefix):] if s.startswith(prefix) else s for s in skip_selectors]
    whole_target = not norm_only or any(s == target for s in norm_only)

    def is_selected(ident):
        cls = ident.split("/", 1)[0]
        if any(s == ident or s == cls or s == target for s in norm_skip):
            return False
        if whole_target:
            return True
        return any(s == ident or s == cls for s in norm_only)

    by_class = defaultdict(list)
    for ident in sorted(times):
        if is_selected(ident):
            by_class[ident.split("/", 1)[0]].append(ident)

    class_weights = {}
    for cls, members in sorted(by_class.items()):
        try:
            total = math.fsum(times[ident] for ident in sorted(members))
        except OverflowError:
            print("warning: ignoring class {} due to timing sum overflow".format(cls), file=sys.stderr)
            continue
        if math.isfinite(total):
            class_weights[cls] = total
    if not class_weights:
        return [], {}, 0.0

    worker_count = max(1, workers)
    loads = [0.0] * worker_count
    buckets = [[] for _ in range(worker_count)]
    for cls, sec in sorted(class_weights.items(), key=lambda kv: (-kv[1], kv[0])):
        idx = min(range(worker_count), key=lambda i: (loads[i], i))
        updated = loads[idx] + sec
        if not math.isfinite(updated):
            print("warning: ignoring class {} due to worker load overflow".format(cls), file=sys.stderr)
            continue
        loads[idx] = updated
        buckets[idx].append(cls)
    shards = [(loads[i], buckets[i]) for i in range(worker_count) if buckets[i]]
    return shards, class_weights, max(loads)


def cmd_plan_lpt(args):
    times = read_times()
    if not times:
        print("    LPT plan: no usable timing data in tools/e2e-times.tsv (native XCTest selection unchanged)")
        return 0
    shards, weights, est = plan_lpt_shards(times, args.workers, args.only, args.skip)
    if not weights:
        print("    LPT plan: no matching recorded classes in tools/e2e-times.tsv (native XCTest selection unchanged)")
        return 0
    top = sorted(weights.items(), key=lambda kv: (-kv[1], kv[0]))[:3]
    top_text = ", ".join("{} {:.0f}s".format(c, s) for c, s in top)
    print("    LPT plan (diagnostic only; native XCTest dispatch): {} recorded classes, ~{:.0f}s est. makespan on {} worker(s); top: {}".format(
        len(weights), est, max(1, args.workers), top_text))
    if not args.summary:
        for idx, (load, classes) in enumerate(shards, 1):
            print("    shard {}: {:.1f}s ({} classes): {}".format(idx, load, len(classes), ", ".join(classes)))
    return 0


def cmd_premerge(args):
    entries, errors = parse_expectations()
    if errors:
        print("error: fix tools/e2e-expectations.txt first", file=sys.stderr)
        return 65
    listed = defaultdict(set)
    for section, ident, *_ in entries:
        listed[section].add(ident)
    # Never in a parallel, capped run: they need the screen to themselves, are parked, or are slow by design.
    out = listed["solo"] | listed["quarantined"] | listed["nightly"]

    def held(ident):
        return ident in out or ident.split("/")[0] in out

    times = read_times()
    class_seconds, picked = defaultdict(float), []

    def add(ident, must=False):
        seconds, cls = times.get(ident, NEW_TEST_SECONDS), ident.split("/")[0]
        class_seconds[cls] += seconds
        if not must and longest_worker(class_seconds, args.workers) > args.seconds:
            class_seconds[cls] -= seconds
            return False
        picked.append(ident)
        return True

    core = [i for section, i, *_ in entries if section == "premerge"]
    for ident in core:
        add(ident, must=True)
    if longest_worker(class_seconds, args.workers) > args.seconds:
        print("error: the [premerge] list alone needs more than {:.0f} s; shorten it".format(args.seconds), file=sys.stderr)
        return 65
    changed, helpers = changed_tests(args.base)
    changed = [i for i in changed if i not in picked]
    left_changed = [i for i in changed if held(i) or not add(i)]

    def affected(*options):
        run = subprocess.run([sys.executable, "-I", os.path.join(ROOT, "tools", "e2e-affected.py"), *options, "--base", args.base],
                             capture_output=True, text=True, check=False)
        if run.returncode != 0:
            raise SystemExit("error: tools/e2e-affected.py failed: {}".format(run.stderr.strip()))
        return run.stdout

    ranked = affected("--rank")
    classes = test_classes(list(swift_files()))
    near = left_near = untimed = 0
    for line in ranked.splitlines():
        path = os.path.join(ROOT, line.split("\t", 1)[1])
        tests = ["{}/{}".format(cls, method) for cls, method, _, _ in test_methods(path, classes)]
        # The quick ones first: more of the change is touched before the time is used up.
        for ident in sorted(tests, key=lambda i: times.get(i, 0)):
            if ident in picked or ident in changed or held(ident):
                continue
            if ident not in times:       # skipped in the recorded run (opt-in), or newer than it
                untimed += 1
                continue
            # One class gets at most half the time: a long one that starts last would cost all the others their share.
            if class_seconds[ident.split("/")[0]] + times[ident] <= args.seconds / 2 and add(ident):
                near += 1
            else:
                left_near += 1
    for ident in picked:
        print(ident)
    print("    {} always, {} changed by this branch, {} near the change; at most about {:.0f} s on {} worker(s)".format(
        len(core), len(changed) - len(left_changed), near, longest_worker(class_seconds, args.workers), args.workers), file=sys.stderr)
    if left_changed:
        print("    NOT run, though this branch changes them (no room, or they need a run of their own): {}".format(
            ", ".join(left_changed)), file=sys.stderr)
    if left_near:
        print("    left for the nightly run: {} more tests near the change".format(left_near), file=sys.stderr)
    if untimed:
        print("    not run: {} near the change with no time in tools/e2e-times.tsv (opt-in, or new since)".format(untimed), file=sys.stderr)
    # Lines starting with "!" are for tools/e2e.sh to say again at the end.
    if affected().strip() == "ALL":
        print("!This change reaches the whole app or its test harness: run the full suite before merging it.")
        return 0
    picked_classes = {i.split("/")[0] for i in picked}
    for path in helpers:
        with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as f:
            own = set(re.findall(r"\b(?:class|extension)\s+(\w+)", f.read())) & set(classes)
        if not own & picked_classes:
            print("!NOT covered: {} changed, and no test that uses it was picked.".format(path))
    return 0


# MARK: Exported attachments

def cmd_name_attachments(args):
    """Rename the <UUID>.<ext> files `xcresulttool export attachments` writes to <test>--<attachment name>.<ext>,
    from its manifest.json (the readable names live only there). The manifest stays as it is."""
    path = os.path.join(args.folder, "manifest.json")
    try:
        with open(path, encoding="utf-8") as f:
            manifest = json.load(f)
    except (OSError, ValueError):
        return 1

    def safe(text):
        return re.sub(r"[^A-Za-z0-9._-]+", "-", text).strip("-")[:120]

    renamed = 0

    def walk(node, test):
        nonlocal renamed
        if isinstance(node, list):
            for item in node:
                walk(item, test)
            return
        if not isinstance(node, dict):
            return
        test = node.get("testIdentifier") or node.get("testIdentifierString") or test
        exported = node.get("exportedFileName")
        human = node.get("suggestedHumanReadableName") or node.get("humanReadableName") or node.get("name")
        if exported and human:
            src = os.path.join(args.folder, exported)
            ext = os.path.splitext(exported)[1]
            # Xcode appends "_<n>_<UUID>" to the name the test gave; drop it (clashes get "-2", "-3" below).
            human = re.sub(r"_\d+_[0-9A-Fa-f]{8}-[0-9A-Fa-f-]{27}(?=\.\w+$|$)", "", human)
            stem = safe("{}--{}".format(test, os.path.splitext(human)[0]) if test else os.path.splitext(human)[0])
            dst = os.path.join(args.folder, stem + ext)
            n = 2
            while os.path.exists(dst):
                dst = os.path.join(args.folder, "{}-{}{}".format(stem, n, ext))
                n += 1
            if os.path.isfile(src):
                os.rename(src, dst)
                renamed += 1
        for value in node.values():
            if isinstance(value, (list, dict)):
                walk(value, test)

    walk(manifest, None)
    print(renamed)
    return 0


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("expectations")
    e.add_argument("action", choices=("check", "list"))
    e.add_argument("sections", nargs="*")
    f = sub.add_parser("failures")
    f.add_argument("bundles", nargs="+")
    v = sub.add_parser("verdict")
    v.add_argument("--main", nargs="+", required=True, help="result bundles of the first passes (parallel + solo)")
    v.add_argument("--retry", nargs="*", default=[], help="result bundle of the retry pass")
    v.add_argument("--no-retry", action="store_true", help="--strict: failures were not retried")
    v.add_argument("--name-skipped", action="store_true", help="--release-checks: name each skipped test and why")
    v.add_argument("--log", default="")
    v.add_argument("--commit", default="")
    v.add_argument("--branch", default="")
    v.add_argument("--slot", default="")
    v.add_argument("--workers", default="")
    r = sub.add_parser("flake-report")
    r.add_argument("--days", type=int, default=7)
    r.add_argument("--top", type=int, default=25)
    r.add_argument("--log", default=DEFAULT_LOG)
    a = sub.add_parser("name-attachments")
    a.add_argument("folder")
    c = sub.add_parser("changed-tests")
    c.add_argument("--base", default="origin/main")
    t = sub.add_parser("times")
    t.add_argument("bundles", nargs="+")
    m = sub.add_parser("premerge")
    m.add_argument("--workers", type=int, required=True)
    # With the unit tier (94 s alone on the M5 Pro Mac mini, 2026-12-29), starting and collecting (about 14 s) about 190 s;
    # the rest of e2e.sh's `premerge_cap` is for a Mac that is busy.
    m.add_argument("--seconds", type=float, default=80)
    m.add_argument("--base", default="origin/main")
    o = sub.add_parser("plan-lpt")
    o.add_argument("--workers", type=int, default=1)
    o.add_argument("--summary", action="store_true")
    o.add_argument("--only", action="append", default=[])
    o.add_argument("--skip", action="append", default=[])
    args = p.parse_args()

    if args.cmd == "expectations":
        if args.action == "check":
            _, errors, warnings = check_expectations()
            for w in warnings:
                print("warning: tools/e2e-expectations.txt " + w, file=sys.stderr)
            for ident in stale_times(all_tests()[1]):
                print("warning: tools/e2e-times.tsv names no test {} (renamed or deleted? drop the row)".format(ident), file=sys.stderr)
            for err in errors:
                print("error: tools/e2e-expectations.txt " + err, file=sys.stderr)
            return 65 if errors else 0
        entries, errors = parse_expectations()
        if errors:
            for err in errors:
                print("error: tools/e2e-expectations.txt " + err, file=sys.stderr)
            return 65
        bad = [s for s in args.sections if s not in SECTIONS]
        if bad:
            print("error: unknown section(s) {}".format(", ".join(bad)), file=sys.stderr)
            return 64
        seen = set()
        for section, test_id, *_ in entries:
            if section in args.sections and test_id not in seen:
                seen.add(test_id)
                print(test_id)
        return 0
    if args.cmd == "failures":
        return cmd_failures(args)
    if args.cmd == "verdict":
        return cmd_verdict(args)
    if args.cmd == "flake-report":
        return cmd_flake_report(args)
    if args.cmd == "name-attachments":
        return cmd_name_attachments(args)
    if args.cmd == "changed-tests":
        return cmd_changed_tests(args)
    if args.cmd == "times":
        return cmd_times(args)
    if args.cmd == "premerge":
        return cmd_premerge(args)
    if args.cmd == "plan-lpt":
        return cmd_plan_lpt(args)
    return 64


if __name__ == "__main__":
    sys.exit(main())
