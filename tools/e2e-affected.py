#!/usr/bin/python3 -I
"""Picks the E2E test classes a change touches, for quick review runs (tools/e2e.sh --changed).

    tools/e2e-affected.py                 changes against origin/main (committed, staged, unstaged, untracked)
    tools/e2e-affected.py --base <ref>    changes against another ref
    tools/e2e-affected.py --explain       also say why each class was picked (on stderr)
    tools/e2e-affected.py --rank          instead, "<score> <tab> <test file>" for every test file near the change, nearest
                                          first (tools/e2e.sh --premerge fills its 3 minutes from the top)

Prints one test class name per line, or the single word ALL when the change needs the whole suite, or nothing
when no test can be affected (docs, brand art, benchmarks). Exit status 0, or 2 if git fails.

How a class is picked (the full suite still runs before every release):
  - a changed test file picks the classes it declares or extends;
  - a changed app or AgentKit file picks every class whose test files name a type the file declares or
    extends, and every class named after the file's feature folder (Features/Notes -> NotesE2ETests);
    agent plumbing (Aere AgentKit, Aere Browser/Agents) also picks every Agent* class;
  - shared plumbing (project, scheme, Info.plist, entitlements, build identity, the test harness, tools/e2e.sh)
    and any app file that maps to no class at all pick ALL, so a change never runs zero tests by accident;
  - types most classes touch (the window controller, the store) don't select by themselves;
  - so does a selection of more than 60 % of the classes, where the full run is about the same cost.
"""
import os
import re
import subprocess
import sys

APP_DIRS = ("Aere Browser/", "Aere AgentKit/")
TEST_DIR = "Aere BrowserE2ETests/"
ALL_PREFIXES = (
    "Aere Browser.xcodeproj/",
    "Aere Browser/Info.plist",
    "Aere Browser/Aere_Browser.entitlements",
    "Aere Browser/AereBuildIdentity.swift",
    "Aere Browser/Aere_BrowserApp.swift",
    TEST_DIR + "Harness/",
    "tools/e2e.sh",
    "tools/ai-guard.sh",
)
# The unit tier (tools/unit.sh) is no E2E class's business: its tests run in their own target.
IGNORED_PREFIXES = ("docs/", "brand/", "tools/bench/", "tools/logo-concepts/", "Aere BrowserUITests/",
                    "Aere BrowserUnitTests/")
IGNORED_SUFFIXES = (".md", ".png", ".jpg", ".gif", ".mp4", ".txt")
IGNORED_FILES = {"appcast.xml", "VERSION", "LICENSE", ".gitignore"}

DECL = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|open|final|nonisolated|indirect)\s+)*"
                  r"(class|struct|enum|actor|protocol|extension)\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)
TEST_CLASS = re.compile(r"\b(?:class|extension)\s+([A-Za-z_][A-Za-z0-9_]*E2ETests)\b")
# Names too generic to say anything about which tests use them.
BROAD = 0.25      # a type named by more than this share of the classes is too common to select by
GENERIC = {"String", "URL", "Array", "Dictionary", "Optional", "Notification", "NSView", "NSWindow", "View",
           "Color", "Date", "Data", "Int", "Double", "Bool", "CGFloat", "CGRect", "CGPoint", "CGSize",
           "NSColor", "NSImage", "Error", "Result", "Task", "Set", "Character", "Substring"}


def git(*args):
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout


def changed_files(base):
    files = set()
    merge_base = git("merge-base", base, "HEAD").strip()
    files.update(git("diff", "--name-only", merge_base, "HEAD").splitlines())
    files.update(git("diff", "--name-only", "HEAD").splitlines())          # staged + unstaged
    files.update(git("ls-files", "--others", "--exclude-standard").splitlines())
    return sorted(f for f in files if f)


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""          # deleted in the change


def test_files():
    out = []
    for root, _, names in os.walk(TEST_DIR):
        out += [os.path.join(root, n) for n in names if n.endswith(".swift")]
    return out


def rank(files, base, tests, file_classes, all_classes):
    """How near each test file is to the change. A changed test file comes first, then the tests named after a changed
    feature folder, then those naming a changed type: the fewer tests name it, the more it says."""
    score = {}

    def add(path, points):
        score[path] = score.get(path, 0) + points

    for f in files:
        if f.startswith(TEST_DIR):
            if f in tests:
                add(f, 1000)
                # Its tests may live elsewhere: many files hold only a class's helpers, set-up or test bodies.
                classes = set(file_classes[f])
                m = re.match(r"([A-Za-z0-9_]+E2ETests)\+", os.path.basename(f))
                if m and m.group(1) in all_classes:
                    classes.add(m.group(1))
                for p, own in file_classes.items():
                    if p != f and own & classes:
                        add(p, 100)
            else:
                folder = os.path.dirname(f) + "/"
                for p in tests:
                    if p.startswith(folder):
                        add(p, 100)
            continue
        if not f.startswith(APP_DIRS) or not f.endswith(".swift"):
            continue
        text = read(f)
        if not text:
            try:
                text = git("show", f"{base}:{f}")
            except subprocess.CalledProcessError:
                continue
        for name in {n for _, n in DECL.findall(text)} - GENERIC:
            word = re.compile(rf"\b{re.escape(name)}\b")
            users = [p for p, t in tests.items() if file_classes[p] and word.search(t)]
            for p in users:
                add(p, 50 / len(users))
        parts = f.split("/")
        if "Features" in parts and parts.index("Features") + 1 < len(parts) - 1:
            area = parts[parts.index("Features") + 1].lower()
            for p, classes in file_classes.items():
                if any(c.lower().startswith(area) for c in classes):
                    add(p, 20)
        if f.startswith("Aere AgentKit/") or f.startswith("Aere Browser/Agents/"):
            for p, classes in file_classes.items():
                if any(c.startswith("Agent") for c in classes):
                    add(p, 1)
    for p, points in sorted(score.items(), key=lambda kv: (-kv[1], kv[0])):
        if file_classes.get(p):
            print(f"{points:.2f}\t{p}")
    return 0


def main():
    argv = sys.argv[1:]
    base = "origin/main"
    explain = "--explain" in argv
    if "--base" in argv:
        base = argv[argv.index("--base") + 1]
    os.chdir(git("rev-parse", "--show-toplevel").strip())

    try:
        files = changed_files(base)
    except subprocess.CalledProcessError as e:
        print(f"error: git failed: {e.stderr.strip()}", file=sys.stderr)
        return 2

    tests = {p: read(p) for p in test_files()}
    joined = "\n".join(tests.values())
    declared = set(re.findall(r"\bclass\s+([A-Za-z_][A-Za-z0-9_]*E2ETests)\b", joined))
    all_classes = {c for text in tests.values() for c in TEST_CLASS.findall(text)} & declared
    # Which classes each test file belongs to (a file extending FooE2ETests belongs to Foo).
    file_classes = {p: {c for c in TEST_CLASS.findall(t) if c in all_classes} for p, t in tests.items()}

    if "--rank" in argv:
        return rank(files, base, tests, file_classes, all_classes)

    picked, why = set(), {}

    def pick(classes, reason):
        for c in classes:
            if c not in picked:
                picked.add(c)
                why[c] = reason

    def need_all(reason):
        if explain:
            print(f"ALL: {reason}", file=sys.stderr)
        print("ALL")
        return 0

    for f in files:
        if f.startswith(ALL_PREFIXES):
            return need_all(f"{f} is shared plumbing")
        in_code = f.startswith(APP_DIRS) or f.startswith(TEST_DIR)
        if f in IGNORED_FILES or f.startswith(IGNORED_PREFIXES) or (f.endswith(IGNORED_SUFFIXES) and not in_code):
            continue
        if f.startswith(TEST_DIR):
            classes = file_classes.get(f) or {c for c in TEST_CLASS.findall(read(f)) if c in all_classes}
            if not classes:
                # Foo+Bar.swift holds Foo's tests even when it only declares helpers.
                m = re.match(r"([A-Za-z0-9_]+E2ETests)\+", os.path.basename(f))
                if m and m.group(1) in all_classes:
                    classes = {m.group(1)}
            if not classes and not f.endswith(".swift"):
                # A fixture (page, script, hostile agent) belongs to the classes in its folder.
                folder = os.path.dirname(f) + "/"
                classes = {c for p, cs in file_classes.items() if os.path.dirname(p) + "/" == folder for c in cs}
            if not classes:
                return need_all(f"{f} is a test helper outside any class")
            pick(classes, f"test file {f}")
            continue
        if f.startswith(APP_DIRS):
            if not f.endswith(".swift"):
                return need_all(f"{f} is an app resource")
            text = read(f)
            names = {n for _, n in DECL.findall(text)} - GENERIC
            if not text:
                # Deleted file: what it declared is gone, so look at its last committed content.
                try:
                    text = git("show", f"{base}:{f}")
                except subprocess.CalledProcessError:
                    text = ""
                names = {n for _, n in DECL.findall(text)} - GENERIC
            hits = set()
            for name in names:
                word = re.compile(rf"\b{re.escape(name)}\b")
                users = set()
                for p, t in tests.items():
                    if word.search(t):
                        users |= file_classes[p]
                # A type most classes touch (the window controller, the store) says nothing about which
                # tests this file matters to; if nothing narrower maps, the file falls through to ALL below.
                if len(users) <= BROAD * len(all_classes):
                    hits |= users
            parts = f.split("/")
            if "Features" in parts and parts.index("Features") + 1 < len(parts) - 1:
                area = parts[parts.index("Features") + 1].lower()
                hits |= {c for c in all_classes if c.lower().startswith(area)}
            if f.startswith("Aere AgentKit/") or f.startswith("Aere Browser/Agents/"):
                # Agent plumbing (harness clients, the driver, the bridge) is exercised by the Agent* classes.
                hits |= {c for c in all_classes if c.startswith("Agent")}
            if not hits:
                return need_all(f"{f} maps to no test class")
            pick(hits, f"app file {f}")
            continue
        if f.startswith("tools/"):
            continue       # other scripts aren't run by the E2E target
        return need_all(f"{f} is outside the known folders")

    if all_classes and len(picked) > 0.6 * len(all_classes):
        return need_all(f"{len(picked)} of {len(all_classes)} classes picked")
    for c in sorted(picked):
        if explain:
            print(f"{c}: {why[c]}", file=sys.stderr)
        print(c)
    return 0


if __name__ == "__main__":
    sys.exit(main())
