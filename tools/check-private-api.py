#!/usr/bin/python3 -I
"""Fails when the app uses a private API name that isn't on the approved list, tools/private-api.txt.

  tools/check-private-api.py          check (tools/unit.sh runs it first, so every local run and --premerge does)
  tools/check-private-api.py --list   print every name found and the files that use it

Bug class: a WebKit update renames or removes a private call and the feature behind it stops, or a release ships one
nobody decided on. Adding a name is a decision: ask the owner, guard the call with `responds(to:)` and give it a
fallback, then add the line.

Looks at the app's Swift sources (comments left out): string literals handed to NSSelectorFromString, Selector(…),
NSClassFromString, NSProtocolFromString, objc_getClass, sel_registerName, dlsym, @_silgen_name and value /
setValue(forKey: or forKeyPath:), @objc(_…) names (WebKit's private delegate methods), and every other literal that is
one word starting with one underscore, or that reads like a method name with a colon (names kept in a constant first).
Not seen: a name put together at run time, other constants, and private strings that aren't names of calls (framework
paths, notification and setting names).
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCES = ("Aere Browser", "Aere AgentKit", "aere")
LIST = os.path.join(ROOT, "tools", "private-api.txt")
CALL = re.compile(r'(?:NSSelectorFromString\(|\bSelector\(\(?|NSClassFromString\(|NSProtocolFromString\(|objc_getClass\('
                  r'|sel_registerName\(|@_silgen_name\(|\bdlsym\([^"()]*,'
                  r'|\b(?:value|setValue)\((?:[^\n]*,)?\s*forKey(?:Path)?:)\s*"([^"\\\n]+)"')
UNDERSCORE = re.compile(r'"(_[A-Za-z][A-Za-z0-9_:]*)"')
SELECTOR = re.compile(r'"([a-z]+[A-Z][A-Za-z0-9]*:(?:[A-Za-z0-9]+:)*)"')
DELEGATE = re.compile(r'@objc\((_[A-Za-z0-9_:]+)\)')


def without_comments(text):
    """The source with // and /* */ comments blanked; string literals are kept."""
    pattern = r'("""(?:\\.|[^\\])*?"""|"(?:\\.|[^"\\\n])*")|//[^\n]*|/\*.*?\*/'
    return re.sub(pattern, lambda m: m.group(1) or " ", text, flags=re.S)


def names_in(text):
    text = without_comments(text)
    return {m.group(1) for pattern in (CALL, UNDERSCORE, SELECTOR, DELEGATE) for m in pattern.finditer(text)}


def found(root):
    uses = {}
    for source in SOURCES:
        for base, dirs, files in os.walk(os.path.join(root, source)):
            dirs.sort()
            for name in sorted(files):
                if name.endswith(".swift"):
                    path = os.path.join(base, name)
                    with open(path, encoding="utf-8") as f:
                        for literal in names_in(f.read()):
                            uses.setdefault(literal, []).append(os.path.relpath(path, root))
    return uses


def approved():
    names, errors = {}, []
    with open(LIST, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            name, _, reason = (part.strip() for part in line.partition("|"))
            if not reason:
                errors.append("tools/private-api.txt:{}: '{}' needs a reason after a |".format(n, name))
            if name in names:
                errors.append("tools/private-api.txt:{}: '{}' is listed twice".format(n, name))
            names[name] = n
    return names, errors


def main():
    if sys.argv[1:] not in ([], ["--list"]):
        print("usage: check-private-api.py [--list]", file=sys.stderr)
        return 64
    uses = found(ROOT)
    if sys.argv[1:]:
        for name in sorted(uses):
            print("{}  {}".format(name, ", ".join(uses[name])))
        return 0
    if not uses:
        print("error: check-private-api.py found no names at all; did the source folders move?", file=sys.stderr)
        return 65
    names, errors = approved()
    for name in sorted(set(uses) - set(names)):
        errors.append("'{}' in {} is not on the approved list (tools/private-api.txt)".format(name, ", ".join(uses[name])))
    for name in sorted(set(names) - set(uses)):
        errors.append("tools/private-api.txt:{}: the app no longer uses '{}'; remove the line".format(names[name], name))
    for error in errors:
        print("error: " + error, file=sys.stderr)
    if errors:
        print("A new private call needs the owner's yes, a responds(to:) guard and a fallback first. A name that isn't\n"
              "a private call goes in the list's last section, with no need to ask.", file=sys.stderr)
        return 1
    print("==> Private API names: {}, all approved".format(len(uses)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
