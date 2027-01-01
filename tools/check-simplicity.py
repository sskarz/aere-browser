#!/usr/bin/env python3
"""Ratchet-gated Swift simplicity & strict-typing checks (zero external deps, <1s).

  tools/check-simplicity.py                  # check against tools/simplicity-budget.json
  tools/check-simplicity.py --update         # lower budgets to current counts (never raises)
  tools/check-simplicity.py --against=<ref>  # fail only on violations newly added since merge-base(<ref>, HEAD)
  tools/check-simplicity.py --list [rule]    # print current violations (optionally filtered to one rule)
  tools/check-simplicity.py --self-test      # run built-in unit tests

Scans non-test Swift sources in: Aere Browser/, Aere AgentKit/, phone/, linux/.
Symlinks (e.g. phone/ and linux/ links into Aere AgentKit/) and test/build directories are skipped.
Comments and string literals are masked while preserving line numbers and string interpolations.

Explicit inline waivers require a non-empty reason on the same or previous line:
  // simplicity:allow <rule> — <reason>
"""
from __future__ import annotations

import io
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import unittest
from dataclasses import dataclass

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUDGET_FILE = os.path.join(ROOT, "tools", "simplicity-budget.json")
SCAN_ROOTS = ("Aere Browser", "Aere AgentKit", "phone", "linux")
SKIP_DIRS = frozenset({".build", "DerivedData", "Pods", "Tests", "UITests"})
MAX_FILE_LINES = 800
MAX_STORED_BOOLS = 3

RULES: dict[str, str] = {
    "empty_catch": (
        "Don't swallow errors in empty `catch {}` blocks. Log, propagate, or handle the error "
        "explicitly (use a discriminated union `enum` result when failure is a valid state)."
    ),
    "force_op": (
        "Don't use `as!` or `try!` force operations. Use `as?` / `try?` / `do-catch` with typed "
        "`guard let` or model invalid states with a discriminated union `enum`."
    ),
    "optional_bool": (
        "Avoid optional `Bool?` (3-state boolean hack). Replace with a discriminated union `enum` "
        "(e.g. `enum Setting { case unknown, enabled, disabled }`) so every state is explicit."
    ),
    "any_bag": (
        "Avoid untyped `[String: Any]` / `: Any` bags. Use a strict `Codable` struct or "
        "discriminated union `enum`; at real Codable/FFI/ObjC boundaries add "
        "`// simplicity:allow any_bag — <reason>`."
    ),
    "switch_default": (
        "Avoid catch-all `default:` in `switch` statements so new enum cases fail to compile until "
        "handled. Match exhaustively (`@unknown default:` is allowed for non-frozen Apple enums)."
    ),
    "bool_soup": (
        f"Avoid >{MAX_STORED_BOOLS} stored `Bool` properties on a single `struct`/`class`/`actor`. "
        "Combine related or mutually exclusive flags into a discriminated union `enum` "
        "(with associated values) so illegal states are unrepresentable."
    ),
    "oversized_file": (
        f"Avoid creating new Swift files over {MAX_FILE_LINES} lines. Split cohesive types or "
        "features into smaller, focused files instead of growing a monolith."
    ),
}

# Compiled scanners
_RE_CODE_TOK = re.compile(r'//[^\n]*|/\*|(#+)/|(#*)("""|")|[()]')
_RE_NON_NL = re.compile(r"[^\n]")
_RE_EMPTY_CATCH = re.compile(r"\bcatch\b(?!\s*:)[^{};]*\{\s*\}")
_RE_FORCE_OP = re.compile(r"(?<![.\w])(?:as|try)!(?!\s*=)")
_RE_OPTIONAL_BOOL = re.compile(r":\s*Bool\?(?![A-Za-z0-9_])")
_RE_ANY_BAG = re.compile(r"\[\s*String\s*:\s*Any\s*\]|:\s*Any\b")
_RE_UNKNOWN_DEFAULT = re.compile(r"@unknown\s+default\s*:")
_RE_DEFAULT = re.compile(r"default\s*:")
_RE_WAIVER = re.compile(r"//\s*simplicity:allow\s+([a-z_]+)\s*(?:—|–|-|:)\s*(.+)")

_RE_TYPE_DECL = re.compile(r"\b(struct|class|actor)\s+([A-Za-z_][A-Za-z0-9_]*)\b")
_RE_TYPE_PREFIX = re.compile(
    r"^(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|private|internal|fileprivate|open|final|indirect|nonisolated)\s+)*$"
)
_RE_STORED_BOOL = re.compile(
    r"^(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|private|internal|fileprivate|open|nonisolated|final|lazy|weak|unowned)"
    r"(?:\(\s*(?:set|unsafe)\s*\))?\s+)*"
    r"(?:var|let)\s+([A-Za-z_][A-Za-z0-9_]*)"
    r"(?:\s*:\s*Bool(?![A-Za-z0-9_?])(?:\s*=\s*(?:true|false|[^;{\n]+))?"
    r"|\s*=\s*(?:true|false)\b)"
    r"(?:\s*(\{)([^}]*))?"
)
_RE_STATIC_DECL = re.compile(r"\b(?:static|class)\s+(?:var|let)\b")
_RE_OBSERVER = re.compile(r"\b(?:didSet|willSet)\b")


@dataclass(frozen=True)
class Violation:
    rule: str
    path: str
    line: int
    detail: str


def _blank_keeping_newlines(segment: str) -> str:
    return _RE_NON_NL.sub(" ", segment)


def mask_swift(text: str) -> str:
    """Replace comments, extended regexes, and string contents with spaces, preserving newlines and `\\(...)` code."""
    n = len(text)
    out: list[str] = []

    def scan_string(start: int, hashes: int, multiline: bool) -> int:
        quote = '"""' if multiline else '"'
        open_len = hashes + len(quote)
        end_delim = quote + "#" * hashes
        interp = "\\" + "#" * hashes + "("
        out.append(" " * open_len)
        i = start + open_len
        if hashes == 0:
            stop_rx = re.compile(r'\\(?:\(|.)|"""' if multiline else r'\\(?:\(|.)|["\n]')
        else:
            esc_delim = re.escape(end_delim)
            esc_interp = re.escape(interp)
            stop_rx = re.compile(esc_interp + "|" + esc_delim + ("" if multiline else r"|\n"))
        while i < n:
            m = stop_rx.search(text, i)
            if not m:
                out.append(_blank_keeping_newlines(text[i:]))
                return n
            s, e = m.span()
            out.append(_blank_keeping_newlines(text[i:s]))
            tok = m.group(0)
            if tok == "\n":
                return s
            if tok == interp:
                out.append(" " * (len(interp) - 1))
                out.append("(")
                i = scan_code(e, stop_on_close_paren=True)
                continue
            if tok == end_delim:
                out.append(" " * len(end_delim))
                return e
            # Escaped char (`\\`, `\"`, etc.)
            out.append(_blank_keeping_newlines(tok))
            i = e
        return n

    def scan_code(start: int, stop_on_close_paren: bool) -> int:
        i = start
        paren_depth = 1 if stop_on_close_paren else 0
        while i < n:
            m = _RE_CODE_TOK.search(text, i)
            if not m:
                out.append(text[i:])
                return n
            s, e = m.span()
            out.append(text[i:s])
            tok = m.group(0)
            if tok == "(":
                out.append("(")
                if stop_on_close_paren:
                    paren_depth += 1
                i = e
            elif tok == ")":
                out.append(")")
                i = e
                if stop_on_close_paren:
                    paren_depth -= 1
                    if paren_depth == 0:
                        return i
            elif tok.startswith("//"):
                out.append(" " * (e - s))
                i = e
            elif tok == "/*":
                depth = 1
                j = e
                while j < n and depth > 0:
                    if text[j] == "/" and j + 1 < n and text[j + 1] == "*":
                        depth += 1
                        j += 2
                    elif text[j] == "*" and j + 1 < n and text[j + 1] == "/":
                        depth -= 1
                        j += 2
                    else:
                        j += 1
                out.append(_blank_keeping_newlines(text[s:j]))
                i = j
            elif m.group(1) is not None:
                # Extended regex literal `#/.../#` (may contain `"`, `//`, `{`, `}`).
                close_delim = "/" + m.group(1)
                k = text.find(close_delim, e)
                if k == -1:
                    out.append(_blank_keeping_newlines(text[s:]))
                    return n
                out.append(_blank_keeping_newlines(text[s : k + len(close_delim)]))
                i = k + len(close_delim)
            else:
                hashes = len(m.group(2))
                multiline = m.group(3) == '"""'
                i = scan_string(s, hashes, multiline)
        return n

    scan_code(0, stop_on_close_paren=False)
    return "".join(out)


def _is_waived(raw_lines: list[str], line_no: int, rule: str) -> bool:
    for idx in (line_no - 1, line_no - 2):
        if 0 <= idx < len(raw_lines):
            m = _RE_WAIVER.search(raw_lines[idx])
            if m and m.group(1) == rule and len(m.group(2).strip()) >= 3:
                return True
    return False


def _line_of(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def _find_switch_defaults(masked_lines: list[str], raw_lines: list[str], rel_path: str) -> list[Violation]:
    hits: list[Violation] = []
    paren_depth = 0
    for idx, line in enumerate(masked_lines, 1):
        at_stmt_start = True
        i = 0
        n = len(line)
        while i < n:
            ch = line[i]
            if ch in " \t":
                i += 1
                continue
            if ch == "(":
                paren_depth += 1
                at_stmt_start = False
                i += 1
                continue
            if ch == ")":
                paren_depth = max(0, paren_depth - 1)
                at_stmt_start = False
                i += 1
                continue
            if ch in "{;}":
                at_stmt_start = True
                i += 1
                continue
            if at_stmt_start and paren_depth == 0:
                m_unknown = _RE_UNKNOWN_DEFAULT.match(line, i)
                if m_unknown:
                    i = m_unknown.end()
                    at_stmt_start = False
                    continue
                m_def = _RE_DEFAULT.match(line, i)
                if m_def:
                    if not _is_waived(raw_lines, idx, "switch_default"):
                        hits.append(Violation("switch_default", rel_path, idx, raw_lines[idx - 1].strip()))
                    i = m_def.end()
                    at_stmt_start = False
                    continue
            at_stmt_start = False
            i += 1
    return hits


def _find_bool_soup(masked_lines: list[str], raw_lines: list[str], rel_path: str) -> list[Violation]:
    hits: list[Violation] = []
    type_stack: list[tuple[str, str, int, int, list[str]]] = []
    pending_type: tuple[str, str, int] | None = None
    brace_depth = paren_depth = bracket_depth = 0

    for idx, line in enumerate(masked_lines, 1):
        stripped = line.strip()
        if type_stack and type_stack[-1][3] == brace_depth and paren_depth == 0 and bracket_depth == 0:
            if not _RE_STATIC_DECL.search(stripped):
                m_prop = _RE_STORED_BOOL.match(stripped)
                if m_prop:
                    prop_name, open_brace, after_brace = m_prop.group(1), m_prop.group(2), m_prop.group(3)
                    is_stored = True
                    if open_brace:
                        body_head = (after_brace or "").strip()
                        if not body_head:
                            for peek in range(idx, min(len(masked_lines), idx + 3)):
                                nb = masked_lines[peek].strip()
                                if nb:
                                    body_head = nb
                                    break
                        if not _RE_OBSERVER.match(body_head) and not _RE_OBSERVER.search(after_brace or ""):
                            is_stored = False
                    if is_stored:
                        type_stack[-1][4].append(prop_name)

        if paren_depth == 0 and bracket_depth == 0:
            m_type = _RE_TYPE_DECL.search(line)
            if m_type:
                before = line[: m_type.start()].strip()
                after = line[m_type.end() :].lstrip()
                kind, name = m_type.group(1), m_type.group(2)
                if not (kind == "class" and re.match(r"(?:func|var|let|subscript)\b", after)):
                    if _RE_TYPE_PREFIX.match(before) and not (";" in line and "{" not in line):
                        pending_type = (kind, name, idx)

        for ch in line:
            if ch == "(":
                paren_depth += 1
            elif ch == ")":
                paren_depth = max(0, paren_depth - 1)
            elif ch == "[":
                bracket_depth += 1
            elif ch == "]":
                bracket_depth = max(0, bracket_depth - 1)
            elif ch == "{":
                brace_depth += 1
                if pending_type is not None:
                    kind, name, decl_line = pending_type
                    type_stack.append((kind, name, decl_line, brace_depth, []))
                    pending_type = None
            elif ch == "}":
                if type_stack and type_stack[-1][3] == brace_depth:
                    kind, name, decl_line, _, props = type_stack.pop()
                    if len(props) > MAX_STORED_BOOLS and not _is_waived(raw_lines, decl_line, "bool_soup"):
                        detail = f"{kind} {name} has {len(props)} stored Bool properties: {', '.join(props)}"
                        hits.append(Violation("bool_soup", rel_path, decl_line, detail))
                brace_depth = max(0, brace_depth - 1)

    return hits


def scan_source(rel_path: str, raw: str) -> list[Violation]:
    raw_lines = raw.splitlines()
    hits: list[Violation] = []

    if len(raw_lines) > MAX_FILE_LINES and not _is_waived(raw_lines, 1, "oversized_file"):
        hits.append(Violation("oversized_file", rel_path, len(raw_lines), f"{len(raw_lines)} lines (limit {MAX_FILE_LINES})"))

    masked = mask_swift(raw)
    masked_lines = masked.splitlines()

    for rule, pattern in (
        ("empty_catch", _RE_EMPTY_CATCH),
        ("force_op", _RE_FORCE_OP),
        ("optional_bool", _RE_OPTIONAL_BOOL),
        ("any_bag", _RE_ANY_BAG),
    ):
        for m in pattern.finditer(masked):
            ln = _line_of(masked, m.start())
            if _is_waived(raw_lines, ln, rule):
                continue
            detail = " ".join(raw_lines[ln - 1].split()) if 0 < ln <= len(raw_lines) else m.group(0)
            hits.append(Violation(rule, rel_path, ln, detail))

    hits.extend(_find_switch_defaults(masked_lines, raw_lines, rel_path))
    hits.extend(_find_bool_soup(masked_lines, raw_lines, rel_path))
    return hits


def _is_skipped_relpath(rel_path: str) -> bool:
    parts = rel_path.split("/")
    if not parts or parts[0] not in SCAN_ROOTS or not parts[-1].endswith(".swift"):
        return True
    return any(seg in SKIP_DIRS or seg.endswith("Tests") for seg in parts[1:-1])


def scan_directory(root: str) -> list[Violation]:
    violations: list[Violation] = []
    for top in SCAN_ROOTS:
        base_top = os.path.join(root, top)
        if not os.path.isdir(base_top):
            continue
        for base, dirs, files in os.walk(base_top):
            dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS and not d.endswith("Tests"))
            for name in sorted(files):
                if not name.endswith(".swift"):
                    continue
                fp = os.path.join(base, name)
                if os.path.islink(fp):
                    continue
                rel = os.path.relpath(fp, root).replace(os.sep, "/")
                with open(fp, encoding="utf-8", errors="replace") as f:
                    violations.extend(scan_source(rel, f.read()))
    return violations


def scan_git_ref(repo_root: str, ref: str) -> list[Violation]:
    listing = subprocess.run(
        ["git", "-C", repo_root, "ls-tree", "--name-only", ref],
        check=True,
        capture_output=True,
        text=True,
    )
    present = [d for d in SCAN_ROOTS if d in set(listing.stdout.splitlines())]
    if not present:
        return []
    archive = subprocess.run(
        ["git", "-C", repo_root, "archive", "--format=tar", ref, "--", *present],
        check=True,
        capture_output=True,
    )
    violations: list[Violation] = []
    with tarfile.open(fileobj=io.BytesIO(archive.stdout), mode="r:") as tf:
        for member in tf.getmembers():
            if not member.isfile():  # skips directories and symlinks
                continue
            rel = member.name.lstrip("./")
            if _is_skipped_relpath(rel):
                continue
            extracted = tf.extractfile(member)
            if extracted is None:
                continue
            text = extracted.read().decode("utf-8", errors="replace")
            violations.extend(scan_source(rel, text))
    return violations


def count_by_rule(violations: list[Violation]) -> dict[str, int]:
    counts = {rule: 0 for rule in RULES}
    for v in violations:
        counts[v.rule] += 1
    return counts


def count_by_rule_and_file(violations: list[Violation]) -> dict[str, dict[str, int]]:
    per: dict[str, dict[str, int]] = {rule: {} for rule in RULES}
    for v in violations:
        per[v.rule][v.path] = per[v.rule].get(v.path, 0) + 1
    return per


def load_budget(path: str) -> dict[str, int]:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise ValueError(f"{path} must be a JSON object")
    missing = [r for r in RULES if r not in data]
    if missing:
        raise ValueError(f"{path} is missing rules: {', '.join(missing)}")
    return {r: int(data[r]) for r in RULES}


def save_budget(path: str, counts: dict[str, int]) -> None:
    ordered = {r: counts[r] for r in RULES}
    with open(path, "w", encoding="utf-8") as f:
        json.dump(ordered, f, indent=2)
        f.write("\n")


def evaluate(
    repo_root: str,
    budget_path: str,
    against: str | None = None,
    update: bool = False,
    list_rule: str | None = None,
) -> tuple[int, list[str]]:
    lines: list[str] = []
    current = scan_directory(repo_root)
    counts = count_by_rule(current)

    if list_rule is not None:
        selected = [v for v in current if list_rule == "all" or v.rule == list_rule]
        for v in selected:
            lines.append(f"{v.rule}\t{v.path}:{v.line}\t{v.detail}")
        lines.append(f"==> Listed {len(selected)} violation(s)")
        return 0, lines

    if update:
        if not os.path.isfile(budget_path):
            save_budget(budget_path, counts)
            lines.append(f"==> Wrote initial budget to {os.path.relpath(budget_path, repo_root)}: {counts}")
            return 0, lines
        budget = load_budget(budget_path)
        new_budget = {r: min(budget[r], counts[r]) for r in RULES}
        lowered = [f"{r}: {budget[r]} -> {new_budget[r]}" for r in RULES if new_budget[r] < budget[r]]
        if lowered:
            save_budget(budget_path, new_budget)
            lines.append("==> Budget lowered: " + ", ".join(lowered))
        else:
            lines.append("==> Budget unchanged (--update never raises a budget)")
        return 0, lines

    budget = load_budget(budget_path)
    summary = ", ".join(f"{r}={counts[r]}/{budget[r]}" for r in RULES)
    lines.append(f"==> Simplicity counts: {summary}")

    before_violations: list[Violation] | None = None
    before_counts: dict[str, int] | None = None
    base_sha = ""
    if against is not None:
        mb = subprocess.run(
            ["git", "-C", repo_root, "merge-base", against, "HEAD"],
            capture_output=True,
            text=True,
        )
        if mb.returncode != 0:
            lines.append(f"error: no merge base with {against} (fetch it first)")
            return 1, lines
        base_sha = mb.stdout.strip()
        before_violations = scan_git_ref(repo_root, base_sha)
        before_counts = count_by_rule(before_violations)

    failed = False
    for rule in RULES:
        cur = counts[rule]
        bud = budget[rule]
        if before_counts is not None:
            bef = before_counts[rule]
            if cur > bef:
                failed = True
                lines.append(f"error: [{rule}] branch adds {cur - bef} violation(s) ({bef} -> {cur}, budget {bud})")
                lines.append(f"       fix: {RULES[rule]}")
                _append_increased_files(lines, rule, before_violations or [], current)
            elif cur > bud:
                lines.append(f"    note: [{rule}] over budget ({cur} > {bud}), but branch adds none ({bef} -> {cur})")
        elif cur > bud:
            failed = True
            lines.append(f"error: [{rule}] {cur} exceeds budget {bud}")
            lines.append(f"       fix: {RULES[rule]}")

    if failed:
        return 1, lines
    if against is not None:
        lines.append(f"==> Simplicity ratchet passed against {against} (merge-base {base_sha[:8]})")
    else:
        lines.append("==> All simplicity checks within budget")
    return 0, lines


def _append_increased_files(
    lines: list[str], rule: str, before: list[Violation], current: list[Violation]
) -> None:
    bef_files = count_by_rule_and_file(before)[rule]
    cur_files = count_by_rule_and_file(current)[rule]
    grown = sorted(
        ((path, cur_files[path] - bef_files.get(path, 0)) for path in cur_files if cur_files[path] > bef_files.get(path, 0)),
        key=lambda item: (-item[1], item[0]),
    )
    for path, delta in grown[:10]:
        sample = next((v for v in current if v.rule == rule and v.path == path), None)
        loc = f":{sample.line}" if sample else ""
        lines.append(f"       +{delta} in {path}{loc}")


class _SelfTests(unittest.TestCase):
    def _rules(self, code: str, path: str = "Aere Browser/Sample.swift") -> list[Violation]:
        return scan_source(path, code)

    def _counts(self, code: str, path: str = "Aere Browser/Sample.swift") -> dict[str, int]:
        return count_by_rule(self._rules(code, path))

    def test_empty_catch_real_vs_comment_and_js_string(self) -> None:
        code = '''
        func f() {
            do { try a() } catch {}
            do { try b() } catch SomeError.foo { /* ignored */ }
            do { try c() } catch {
                logError()
            }
            let js = """
            try { x(); } catch (e) {}
            try { y(); } catch (_) {}
            """
            // catch {}
            doSomething(catch: {})
        }
        '''
        self.assertEqual(self._counts(code)["empty_catch"], 2)

    def test_force_op_ignores_comments_and_strings(self) -> None:
        code = '''
        let a = x as! Int
        let b = try! load()
        let c = x as? Int
        let d = try? load()
        let s = "try! as!"
        // try! as!
        /* nested /* try! */ as! */
        let ok = foo.try != bar
        '''
        self.assertEqual(self._counts(code)["force_op"], 2)

    def test_string_interpolation_and_extended_regex_balance(self) -> None:
        code = '''
        func render(_ target: String, _ words: String) -> String {
            let m = target.matches(of: #/https?://[^\\s"'<>]+/#)
            return "![\\(words)](<\\(target.filter { !\"<>\\n\".contains($0) })>)"
        }
        func check() {
            do { try work() } catch {}
        }
        '''
        masked = mask_swift(code)
        self.assertEqual(masked.count("{"), masked.count("}"))
        self.assertEqual(self._counts(code)["empty_catch"], 1)

    def test_optional_bool(self) -> None:
        code = '''
        struct S {
            var enabled: Bool?
            var normal: Bool = false
            // var commented: Bool?
            let s = "x: Bool?"
            func f(flag: Bool?) -> Bool { return flag ?? false }
        }
        '''
        self.assertEqual(self._counts(code)["optional_bool"], 2)

    def test_any_bag_and_waiver(self) -> None:
        code = '''
        func f(_ a: [String: Any], _ b: Any, _ c: AnyObject, _ d: any Hashable) {}
        func g(_ ok: [String: Any]) {} // simplicity:allow any_bag — ObjC FFI boundary
        // simplicity:allow any_bag — Codable legacy payload
        let h: [String: Any] = [:]
        func badWaiver(_ z: [String: Any]) {} // simplicity:allow any_bag
        '''
        c = self._counts(code)
        self.assertEqual(c["any_bag"], 3)  # a, b, z

    def test_switch_default_vs_unknown_and_arg_label(self) -> None:
        code = '''
        func f(_ e: E, _ x: Int) {
            switch e {
            case .a: break
            default: break
            }
            switch e {
            case .a: break
            @unknown default: break
            }
            call(
                default: 42
            )
            // default:
            let s = "default: foo"
            switch x {
            case 1: break
            default:
                break
            }
        }
        '''
        self.assertEqual(self._counts(code)["switch_default"], 2)

    def test_bool_soup(self) -> None:
        code = '''
        struct Fine {
            var a = false
            var b: Bool = true
            var c: Bool
            var computed: Bool { return a }
            static let k = true
        }
        struct Soup {
            var a = false
            @Published var b: Bool = true
            private(set) var c = false
            var d: Bool {
                didSet { print(d) }
            }
            func helper() {
                let local1 = true
                let local2 = true
                let local3 = true
                let local4 = true
            }
        }
        // simplicity:allow bool_soup — legacy wire flags pending enum migration
        struct Waived {
            var a = false
            var b = false
            var c = false
            var d = false
        }
        '''
        hits = [v for v in self._rules(code) if v.rule == "bool_soup"]
        self.assertEqual(len(hits), 1)
        self.assertIn("Soup", hits[0].detail)

    def test_oversized_file(self) -> None:
        small = "\n".join("let x = 1" for _ in range(800)) + "\n"
        large = "\n".join("let x = 1" for _ in range(801)) + "\n"
        self.assertEqual(self._counts(small)["oversized_file"], 0)
        self.assertEqual(self._counts(large)["oversized_file"], 1)

    def test_against_ratchet_and_update_in_git_repo(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                **os.environ,
                "GIT_AUTHOR_NAME": "Test",
                "GIT_AUTHOR_EMAIL": "test@example.invalid",
                "GIT_COMMITTER_NAME": "Test",
                "GIT_COMMITTER_EMAIL": "test@example.invalid",
            }
            def git(*args: str) -> None:
                subprocess.run(["git", "-C", tmp, *args], check=True, capture_output=True, env=env)

            os.makedirs(os.path.join(tmp, "Aere Browser"), exist_ok=True)
            os.makedirs(os.path.join(tmp, "tools"), exist_ok=True)
            sample = os.path.join(tmp, "Aere Browser", "App.swift")
            budget = os.path.join(tmp, "tools", "simplicity-budget.json")
            with open(sample, "w", encoding="utf-8") as f:
                f.write("func a() { do { try x() } catch {} }\n")
            save_budget(budget, {r: (1 if r == "empty_catch" else 0) for r in RULES})

            git("init", "-b", "main")
            git("add", ".")
            git("commit", "-m", "base")

            # Clean branch passes --against=main
            code, _ = evaluate(tmp, budget, against="main")
            self.assertEqual(code, 0)

            # Adding 1 new violation fails --against=main
            with open(sample, "a", encoding="utf-8") as f:
                f.write("func b() { do { try y() } catch {} }\n")
            code, out = evaluate(tmp, budget, against="main")
            self.assertEqual(code, 1)
            self.assertTrue(any("empty_catch" in line and "branch adds 1" in line for line in out))

            # Removing violation passes and --update lowers budget (never raises)
            with open(sample, "w", encoding="utf-8") as f:
                f.write("func a() {}\n")
            code, _ = evaluate(tmp, budget, update=True)
            self.assertEqual(code, 0)
            self.assertEqual(load_budget(budget)["empty_catch"], 0)

            # --update never raises budget back up
            with open(sample, "w", encoding="utf-8") as f:
                f.write("func a() { do { try x() } catch {} }\n")
            evaluate(tmp, budget, update=True)
            self.assertEqual(load_budget(budget)["empty_catch"], 0)


def run_self_tests() -> int:
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(_SelfTests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    return 0 if result.wasSuccessful() else 1


def main(argv: list[str]) -> int:
    update = False
    against: str | None = None
    list_rule: str | None = None

    if len(argv) == 1:
        pass
    elif argv[1] == "--self-test" and len(argv) == 2:
        return run_self_tests()
    elif argv[1] == "--update" and len(argv) == 2:
        update = True
    elif argv[1].startswith("--against=") and len(argv) == 2:
        against = argv[1].split("=", 1)[1]
        if not against:
            print("error: --against requires a ref", file=sys.stderr)
            return 64
    elif argv[1] == "--list" and len(argv) in (2, 3):
        list_rule = argv[2] if len(argv) == 3 else "all"
        if list_rule != "all" and list_rule not in RULES:
            print(f"error: unknown rule '{list_rule}'. Choices: {', '.join(RULES)}", file=sys.stderr)
            return 64
    else:
        print(
            "usage: check-simplicity.py [--update | --against=<ref> | --list [rule] | --self-test]",
            file=sys.stderr,
        )
        return 64

    code, lines = evaluate(ROOT, BUDGET_FILE, against=against, update=update, list_rule=list_rule)
    stream = sys.stderr if code != 0 else sys.stdout
    for line in lines:
        print(line, file=stream if line.startswith("error:") or line.startswith("       ") else sys.stdout)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv))
