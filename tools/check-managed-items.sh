#!/bin/zsh
# Fails when the app has a kind of thing nobody wrote down how to manage (docs/design/managing-things.md): everything a
# person can make, or that Aere or an agent makes for them, can be found, opened, renamed and removed.
#
#   tools/check-managed-items.sh               check (tools/unit.sh runs it first, with --self-test, so --quick does too)
#   tools/check-managed-items.sh --list        print every table, sidebar kind, Library section and list row found
#   tools/check-managed-items.sh --self-test   check the check itself on made-up sources (a temporary folder, < 0.1 s)
#
# Each of these needs an entry in `ManagedItems` ("Aere Browser/Design/ManagedItems*.swift"): in `all` with how it is
# found, opened, renamed and removed, or in `notManaged` with the reason a person doesn't manage it.
#
#   .table("notes")           a CREATE [VIRTUAL] TABLE [IF NOT EXISTS] in any string of the app, migrations too (a table
#                             that a migration renames counts under its last name; TEMP tables don't count, nor does one
#                             that is dropped later and that no INSERT, REPLACE or UPDATE in the app names)
#   .sidebarRow("folder")     a case of `SidebarItemKind`, or of `Kind` in SidebarView.swift's `PinnedRow`
#   .library("history")       a case of `LibrarySection`
#   .row("AddressRowView")    a class or struct in "Aere Browser/" whose name ends in Row, RowView, Cell or Tile;
#                             "<File name>.Row" for a plain `Row`, and "<File name>.<Type>" for a name two files use
#
# It also fails on an entry whose source is gone, on a source two entries claim, on a CREATE TABLE whose name it can't read
# (put together at run time: write the name out) and on a file that isn't UTF-8. Comments don't count, nor does Swift code
# in a string. A message that says "CREATE TABLE" is taken for SQL: word it another way. Not seen: things kept only in
# files, UserDefaults or the Keychain, and a list whose rows are called something else.
#
# One file for any shell: the shell part hands the rest to the system's Python.
exec /usr/bin/python3 -I - "$(cd "$(dirname "$0")/.." && pwd)" "$@" <<'PY'
import bisect
import os
import re
import sys
import tempfile

APP = "Aere Browser"
SOURCES = (APP, "Aere AgentKit", "aere")
REGISTRY = os.path.join(APP, "Design")
DOC = "docs/design/managing-things.md"

# Between two words of SQL: spaces, line breaks and comments.
GAP = r'(?:\s|--[^\n]*(?:\n|$)|/\*.*?\*/)'
CREATE = re.compile(r'\bCREATE{0}+(?:VIRTUAL{0}+)?TABLE\b(?:{0}+IF{0}+NOT{0}+EXISTS\b)?{0}*'.format(GAP), re.I | re.S)
NAME = r'(?:"([^"\n]+)"|\[([^\]\n]+)\]|`([^`\n]+)`|\'([^\'\n]+)\'|(\w+))'
TABLE_NAME = re.compile(r'(?:\w+\.)?{1}{0}*(?:\(|USING\b|AS\b)'.format(GAP, NAME), re.I | re.S)
# A migration that rebuilds a table renames the old or the new one: only the name at the end counts.
RENAME = re.compile(r'\bALTER\s+TABLE\s+["`\[]?(\w+)["`\]]?\s+RENAME\s+TO\s+["`\[]?(\w+)', re.I)
DROP = re.compile(r'\bDROP\s+TABLE\s+(?:IF\s+EXISTS\s+)?' + NAME, re.I)
ROW = re.compile(r'\b(?:class|struct)\s+(\w*(?:Row|RowView|Cell|Tile))\b')
CLAIM = re.compile(r'\.(table|sidebarRow|library|row)\(\s*"([^"\\\n]+)"\s*\)')
TOKEN = re.compile(r'//|/\*|(#*)("""|")|[()]')

WHAT = {"table": "the stored table", "sidebarRow": "the sidebar row kind", "library": "the Library section", "row": "the list row"}


def split(text):
    """(code, strings): the source with comments and strings blanked, and with everything but the strings' text blanked.
    Both keep every line break and offset. Code inside \\( ) in a string counts as code."""
    code, strings = list(text), [c if c == "\n" else " " for c in text]
    n = len(text)

    def blank(a, b):
        for k in range(a, min(b, n)):
            if code[k] != "\n":
                code[k] = " "

    def string(i, hashes, quote):
        """From just after the opening quote to just after the closing one."""
        end, escape = quote + hashes, "\\" + hashes
        while i < n:
            if text.startswith(end, i):
                blank(i, i + len(end))
                return i + len(end)
            if text[i] == "\n" and quote == '"':
                return i  # not a string after all (a quote in a regex): carry on from the next line
            if text.startswith(escape, i):
                after = i + len(escape)
                if text.startswith("(", after):
                    blank(i, after + 1)
                    strings[i:after + 1] = text[i:after + 1]
                    i = swift(after + 1, True)
                    continue
                if text.startswith('"', after):
                    strings[after] = '"'  # \" around a table's name
                blank(i, after + 1)
                i = after + 1
                continue
            strings[i] = text[i]
            blank(i, i + 1)
            i += 1
        return n

    def swift(i, inside):
        """Code from `i` to the end, or to just after the ) that closes an interpolation."""
        depth = 0
        while True:
            m = TOKEN.search(text, i)
            if not m:
                return n
            token = m.group()
            if token == "//":
                i = text.find("\n", m.start())
                i = n if i < 0 else i
                blank(m.start(), i)
            elif token == "/*":
                level, i = 1, m.end()
                while level and i < n:
                    c = re.compile(r'/\*|\*/').search(text, i)
                    if not c:
                        i = n
                        break
                    level += 1 if c.group() == "/*" else -1
                    i = c.end()
                blank(m.start(), i)
            elif token == "(":
                depth, i = depth + 1, m.end()
            elif token == ")":
                i = m.end()
                if inside and depth == 0:
                    blank(m.start(), i)
                    return i
                depth -= 1
            else:
                blank(m.start(), m.end())
                i = string(m.end(), m.group(1), m.group(2))

    swift(0, False)
    return "".join(code), "".join(strings)


class Source:
    def __init__(self, root, path):
        self.path = os.path.relpath(path, root)
        self.name = os.path.splitext(os.path.basename(path))[0]
        with open(path, "rb") as f:
            data = f.read()
        self.text = data.decode("utf-8", "replace").replace("\r\n", "\n")
        try:
            data.decode("utf-8")
            self.unreadable = None
        except UnicodeDecodeError as error:
            self.unreadable = data.count(b"\n", 0, error.start) + 1
        self._split = None
        self._lines = None

    @property
    def code(self):
        self._split = self._split or split(self.text)
        return self._split[0]

    @property
    def strings(self):
        self._split = self._split or split(self.text)
        return self._split[1]

    def at(self, offset):
        if self._lines is None:
            self._lines = [m.start() for m in re.finditer("\n", self.text)]
        return "{}:{}".format(self.path, bisect.bisect_left(self._lines, offset) + 1)


def sources(root):
    found = []
    for folder in SOURCES:
        for base, dirs, files in os.walk(os.path.join(root, folder)):
            dirs.sort()
            found += [Source(root, os.path.join(base, f)) for f in sorted(files) if f.endswith(".swift")]
    return found


def body(code, opening):
    """(start, end) of what is between the { at or after `opening` and its }."""
    start = code.find("{", opening)
    if start < 0:
        return None
    depth = 0
    for m in re.compile(r'[{}]').finditer(code, start):
        depth += 1 if m.group() == "{" else -1
        if depth == 0:
            return start + 1, m.start()
    return None


def enum_cases(code, name, within=(0, None)):
    """[(case, offset)] of `enum <name>` in that part of the code; None when there is no such enum. Only the enum's own
    cases: the ones of a `switch` in it are deeper."""
    declared = re.compile(r'\benum\s+' + name + r'\b').search(code, within[0], within[1] if within[1] is not None else len(code))
    span = body(code, declared.end()) if declared else None
    if not span:
        return None
    cases, depth, i = [], 0, span[0]
    token = re.compile(r'[{}]|\bcase\b')
    element = re.compile(r'\s*`?(\w+)`?')
    while True:
        m = token.search(code, i, span[1])
        if not m:
            return cases
        i = m.end()
        if m.group() in "{}":
            depth += 1 if m.group() == "{" else -1
            continue
        if depth:
            continue
        while True:  # tab(BrowserTabHandle), folder(name: String), note = "note"
            e = element.match(code, i, span[1])
            if not e:
                break
            cases.append((e.group(1), e.start(1)))
            i = e.end()
            values = re.compile(r'\s*\(').match(code, i, span[1])
            if values:
                level, i = 1, values.end()
                while level and i < span[1]:
                    level += {"(": 1, ")": -1}.get(code[i], 0)
                    i += 1
            raw = re.compile(r'\s*=[^,\n}]*').match(code, i, span[1])
            i = raw.end() if raw else i
            comma = re.compile(r'\s*,').match(code, i, span[1])
            if not comma:
                break
            i = comma.end()


def found_in(files):
    """({(kind, name): [where]}, errors) of everything that needs an entry."""
    found, errors, rows = {}, [], {}
    tables, dropped = [], {}  # [(name, where, file, dropped later there)], {name: the files that drop it}

    def add(kind, name, where):
        found.setdefault((kind, name), []).append(where)

    def named(m):
        return next(g for g in m.groups() if g).strip()

    def tables_of(source):
        text, now, aside, gone = source.strings, {}, set(), set()
        steps = [(m.start(), pattern, m) for pattern in (CREATE, RENAME, DROP) for m in pattern.finditer(text)]
        for start, pattern, m in sorted(steps, key=lambda step: step[0]):
            if pattern is CREATE:
                if source.code[start:start + len(m.group().rstrip())].strip(" \t\n+"):
                    continue  # words of two strings that aren't joined by + (a list of keywords)
                name = TABLE_NAME.match(text, m.end())
                if name:
                    now.setdefault(named(name), []).append(source.at(start))
                    gone.discard(named(name))
                else:
                    errors.append("{}: can't read which table this CREATE TABLE makes. Write its name out (not put together "
                                  "at run time); if it is a message and not SQL, word it without “CREATE TABLE”".format(
                                      source.at(start)))
            elif pattern is RENAME:
                if m.group(1) in now:
                    now[m.group(2)] = now.pop(m.group(1))
                    aside.add(m.group(2))
                    gone.discard(m.group(2))
            elif named(m) in aside:
                now.pop(named(m), None)
            else:
                gone.add(named(m))
                dropped.setdefault(named(m), set()).add(source.path)
        for name, places in now.items():
            tables.extend((name, where, source.path, name in gone) for where in places)

    def written(name):
        """Something in the app still puts rows in it, so a DROP of it is a reset and not its end."""
        puts = re.compile(r'\b(?:INTO|UPDATE(?:\s+OR\s+\w+)?)\s+(?:\w+\.)?\W{0,3}' + re.escape(name) + r'(?!\w)', re.I)
        return any(puts.search(source.text) for source in files)

    for source in files:
        if source.unreadable:
            errors.append("{}:{}: this file isn't UTF-8 text, so it can't be checked; save it as UTF-8".format(
                source.path, source.unreadable))
        if re.search(r'\b(?:CREATE|DROP)\b', source.text, re.I) and re.search(r'\bTABLE\b', source.text, re.I):
            tables_of(source)
        if source.path.startswith(APP + os.sep) and ROW.search(source.text):
            for m in ROW.finditer(source.code):
                rows.setdefault(m.group(1), []).append((source, source.at(m.start())))

    for name, where, path, later in tables:
        if not (later or dropped.get(name, set()) - {path}) or written(name):
            add("table", name, where)

    for name, places in rows.items():
        alone = name != "Row" and len({s.path for s, _ in places}) == 1
        for source, where in places:
            add("row", name if alone else "{}.{}".format(source.name, name), where)

    def enum(kind, name, file=None, within=None):
        seen = False
        for source in files:
            if not source.path.startswith(APP + os.sep) or (file and source.name != file):
                continue
            if not re.search(r'\benum\s+' + name + r'\b', source.text):
                continue
            span = (0, None)
            if within:
                outer = re.search(r'\bstruct\s+' + within + r'\b', source.code)
                span = body(source.code, outer.end()) if outer else None
                if not span:
                    continue
            cases = enum_cases(source.code, name, span)
            if cases:
                seen = True
                for case, offset in cases:
                    add(kind, case, source.at(offset))
        if not seen:
            shown = "{}.{}".format(within, name) if within else name
            errors.append("found no cases of `{}`{}; did it move? Change tools/check-managed-items.sh with it".format(
                shown, " in {}.swift".format(file) if file else ""))

    enum("sidebarRow", "SidebarItemKind")
    enum("sidebarRow", "Kind", file="SidebarView", within="PinnedRow")
    enum("library", "LibrarySection")
    return found, errors


def claims_in(files):
    """{(kind, name): [where]} of the sources the registry names."""
    claims = {}
    for source in files:
        if os.path.dirname(source.path) == REGISTRY and source.name.startswith("ManagedItems"):
            # A claim is code with a name in quotes, so it is matched in the text and must be code at its first letter.
            for m in CLAIM.finditer(source.text):
                if source.code[m.start()] == ".":
                    claims.setdefault((m.group(1), m.group(2)), []).append(source.at(m.start()))
    return claims


def check(root):
    """(errors, how many things were found)"""
    files = sources(root)
    found, errors = found_in(files)
    claims = claims_in(files)
    if not claims:
        errors.append('the registry names no sources ("{}/ManagedItems*.swift"); did it move?'.format(REGISTRY))
        return errors, len(found)
    for key in sorted(set(found) - set(claims)):
        errors.append('{}: {} “{}” has no entry in ManagedItems. Say how a person finds, opens, renames and removes it '
                      '(`.{}("{}")` in "{}/ManagedItems*.swift"), or in `notManaged` why they don\'t'.format(
                          found[key][0], WHAT[key[0]], key[1], key[0], key[1], REGISTRY)
                      + (". If this is a message and not SQL, word it without “CREATE TABLE”" if key[0] == "table" else ""))
    for key in sorted(set(claims) - set(found)):
        errors.append('{}: the app no longer has {} “{}”; take it out of ManagedItems (or rename it there)'.format(
            claims[key][0], WHAT[key[0]], key[1]))
    for key, places in sorted(claims.items()):
        if len(places) > 1:
            errors.append('{}: {} “{}” is claimed twice, also at {}; each has one entry'.format(
                places[1], WHAT[key[0]], key[1], places[0]))
    return errors, len(found)


# --- The check's own test: a small made-up app that passes, then one change at a time that must fail (or must not). ---

GOOD = {
    "Aere Browser/Persistence/Store.swift": '''
        // CREATE TABLE in_a_comment (id TEXT)
        /* CREATE TABLE /* nested */ in_a_block (id TEXT) */
        let words = "no table: \\(make("CREATE")) TABLE of contents", words = ["create", "table", "echo"]
        let sql = """
            CREATE TABLE notes (id TEXT PRIMARY KEY);
            CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(body);
            ALTER TABLE notes RENAME TO notes_v1; CREATE TABLE notes (id TEXT, title TEXT); DROP TABLE notes_v1;
            CREATE TABLE notes_v3 (id TEXT); DROP TABLE notes; ALTER TABLE notes_v3 RENAME TO notes;
            CREATE TEMP TABLE scratch (id TEXT);
            CREATE TABLE old_trips (id TEXT); INSERT INTO notes SELECT id, '' FROM old_trips;
            CREATE TABLE old_maps (id TEXT); DROP TABLE IF EXISTS "old_trips";
            """
        nonisolated enum SidebarItemKind: String, Sendable { case tab, folder }
        ''',
    "Aere Browser/Features/SidebarView.swift": '''
        struct Other { enum Kind { case ignored } }
        struct PinnedRow {
            enum Kind {
                case tab(Handle), folder(name: String, isExpanded: Bool)
                /// case commentedOut
                case agentChat(name: String,
                               detail: (Int, Int))
                var glyph: Int { switch self { case .tab: 1; case let other: 2 } }
            }
        }
        ''',
    "Aere Browser/Features/Library.swift": '''
        enum LibrarySection: String, CaseIterable {
            case downloads = "down, loads", history,
                 `notes`
            var title: String { switch self { case .downloads: "case fake" default: "" } }
        }
        ''',
    "Aere Browser/Features/Rows.swift": '''
        final class NoteRowView: NSView {}
        private struct Row { }  // class CommentRowView
        let text = "class StringRowView"
        let later = "DROP TABLE old_maps"
        func make(_ row: NoteRowView) {}
        ''',
    "Aere Browser/Design/ManagedItems.swift": '''
        enum ManagedItems {
            // .table("commented_out")
            static let all = [.table("notes"), .sidebarRow("tab"), .sidebarRow("folder"), .sidebarRow("agentChat"),
                .library("downloads"), .library("history"), .library("notes"), .row("NoteRowView"), .row("PinnedRow"), .row("Rows.Row")]
        }
        ''',
    "Aere Browser/Design/ManagedItems+More.swift": 'let notManaged = [.table("notes_fts")]',
}

STORE, SIDEBAR, LIBRARY = list(GOOD)[:3]
NEW = "Aere Browser/Features/New.swift"
BAD = [  # what it is, the file, the text to add (after a marker, or at the end), the words the one error must have
    ("a new table", STORE, None, 'let q = "CREATE TABLE trips (id TEXT)"', ["stored table “trips”", "Store.swift:15"]),
    ("a new virtual table in another file", NEW, None, 'let q = "create virtual table if not exists maps using fts5(a)"',
     ["stored table “maps”", "New.swift:1"]),
    ("a table in a package", "Aere AgentKit/Kit.swift", None, 'let q = #"CREATE TABLE "kit" (id TEXT)"#', ["stored table “kit”"]),
    ("a table in an interpolation", NEW, None, 'let q = "a \\(run("CREATE TABLE inner_one (id TEXT)")) b"', ["“inner_one”"]),
    ("a table name made at run time", NEW, None, 'let q = "CREATE TABLE \\(name) (id TEXT)"', ["can't read which table", "New.swift:1"]),
    ("a table name added on", NEW, None, 'let q = "CREATE TABLE " + name', ["can't read which table", "New.swift:1"]),
    ("a comment before the name", NEW, None, 'let q = """\n  CREATE TABLE -- where to?\n  trips (id TEXT)\n  """',
     ["stored table “trips”", "New.swift:2"]),
    ("comments between the words", NEW, None, 'let q = "CREATE /* a */ TABLE IF NOT /* b */ EXISTS trips /* c */ (id TEXT)"',
     ["stored table “trips”"]),
    ("words joined by +", NEW, None, 'let q = "CREATE " + "TABLE " + "trips (id TEXT)"', ["stored table “trips”"]),
    ("a name with a space", NEW, None, 'let q = "CREATE TABLE [my trips] (id TEXT)"', ["stored table “my trips”"]),
    ("a quoted name with a space", NEW, None, 'let q = "CREATE TABLE \\"my trips\\" (id TEXT)"', ["stored table “my trips”"]),
    ("a CREATE TABLE with no name", NEW, None, 'let q = "CREATE TABLE 7-trips (id TEXT)"', ["can't read which table"]),
    ("a message", NEW, None, 'let q = "CREATE TABLE failed (no disk)"', ["stored table “failed”", "word it without"]),
    ("a message with no bracket", NEW, None, 'let q = "CREATE TABLE failed: no disk"', ["word it without"]),
    ("a table dropped to start over", NEW, None,
     'let q = "CREATE TABLE trips (id TEXT)", add = "INSERT OR REPLACE INTO trips VALUES (?)", reset = "DROP TABLE trips"',
     ["stored table “trips”"]),
    ("a table dropped and made again", NEW, None, 'let q = "DROP TABLE IF EXISTS trips; CREATE TABLE trips (id TEXT)"',
     ["stored table “trips”"]),
    ("an entry whose table was dropped", "Aere Browser/Design/ManagedItems+More.swift", None, '\nlet x = [.table("old_trips")]',
     ["no longer has the stored table “old_trips”"]),
    ("a file that isn't UTF-8", NEW, None, b'let a = 1\nlet cafe = "caf\xe9"', ["New.swift:2", "isn't UTF-8"]),
    ("a new stored sidebar kind", STORE, "case tab, folder", ", easel", ["sidebar row kind “easel”"]),
    ("a new sidebar row", SIDEBAR, "case tab(Handle), folder(name: String, isExpanded: Bool)", ", board(id: UUID)",
     ["sidebar row kind “board”", "SidebarView.swift:5"]),
    ("a new Library section", LIBRARY, "`notes`", "\n            case highlights", ["Library section “highlights”", "Library.swift:5"]),
    ("a new Library section on the same line", LIBRARY, "`notes`", ", readingList", ["Library section “readingList”"]),
    ("a new row type", NEW, None, "final class TripRowView: NSView {}", ["list row “TripRowView”", "New.swift:1"]),
    ("a new generic cell", NEW, None, "struct TripCell<Kind> {}", ["list row “TripCell”"]),
    ("a new tile", NEW, None, "class TripTile: NSView {}", ["list row “TripTile”"]),
    ("a nested private Row", NEW, None, "class A { private final class Row {} }", ["list row “New.Row”"]),
    ("an entry whose table is gone", "Aere Browser/Design/ManagedItems+More.swift", None, '\nlet x = [.table("gone")]',
     ["no longer has the stored table “gone”", "ManagedItems+More.swift:2"]),
    ("an entry whose row is gone", "Aere Browser/Design/ManagedItems+More.swift", None, '\nlet x = [.row("GoneRowView")]',
     ["no longer has the list row “GoneRowView”"]),
    ("a source claimed twice", "Aere Browser/Design/ManagedItems+More.swift", None, '\nlet x = [.row("NoteRowView")]',
     ["“NoteRowView” is claimed twice"]),
]


def self_test():
    problems = []

    def run(changes):
        with tempfile.TemporaryDirectory(prefix="aere-managed-items-") as root:
            for path, text in dict(GOOD, **changes).items():
                full = os.path.join(root, path)
                os.makedirs(os.path.dirname(full), exist_ok=True)
                with open(full, "wb") as f:
                    f.write(text if isinstance(text, bytes) else text.encode("utf-8"))
            return check(root)[0]

    for error in run({}):
        problems.append("the made-up app should pass: " + error)
    for what, path, marker, added, words in BAD:
        text = GOOD.get(path, "")
        if isinstance(added, bytes):
            text = added
        elif marker:
            assert text.count(marker) == 1, marker
            text = text.replace(marker, marker + added)
        else:
            text = text.rstrip(" ") + added
        errors = run({path: text})
        if len(errors) != 1 or not all(word in errors[0] for word in words):
            problems.append("{}: expected one error with {}, got {}".format(what, words, errors or "none"))
    two = run({NEW: "class NoteRowView {}"})
    if not any("“New.NoteRowView”" in e for e in two) or not any("“Rows.NoteRowView”" in e for e in two):
        problems.append("a name two files use: expected both by file name, got {}".format(two or "none"))
    moved = run({LIBRARY: "enum LibraryPlace { case downloads }"})
    if not any("found no cases of `LibrarySection`" in e for e in moved):
        problems.append("a renamed enum: expected an error, got {}".format(moved or "none"))
    for problem in problems:
        print("error: check-managed-items.sh --self-test: " + problem, file=sys.stderr)
    return 1 if problems else 0


def main(root, options):
    if options == ["--self-test"]:
        return self_test()
    if options == ["--list"]:
        found, _ = found_in(sources(root))
        for kind, name in sorted(found):
            print('.{}("{}")  {}'.format(kind, name, ", ".join(found[(kind, name)])))
        return 0
    if options:
        print("usage: check-managed-items.sh [--list | --self-test]", file=sys.stderr)
        return 64
    errors, count = check(root)
    for error in errors:
        print("error: " + error, file=sys.stderr)
    if errors:
        print("Everything a person can make, or that Aere or an agent makes for them, can be found, opened, renamed and\n"
              "removed: {}.".format(DOC), file=sys.stderr)
        return 1
    print("==> Managed items: {} tables, sidebar kinds, Library sections and list rows, all written down".format(count))
    return 0


sys.exit(main(sys.argv[1], sys.argv[2:]))
PY
