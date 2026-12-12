#!/bin/bash
# Adds a release to appcast.xml (the Sparkle feed at the repository root), newest first.
#
#   tools/update-appcast.sh dist/Aere-Browser-<version>-<build>.dmg <release tag> [notes.md]
#
# The feed is served from the public repository's main branch
# (https://raw.githubusercontent.com/sskarz/aere-browser/main/appcast.xml, Info.plist SUFeedURL), so commit
# appcast.xml and push it with the release. The download address is the GitHub release asset
# (https://github.com/sskarz/aere-browser/releases/download/<tag>/<dmg name>), so create the release with that tag.
#
# Signs the dmg with the Sparkle EdDSA key: the file in AERE_SPARKLE_KEY_FILE (default ~/aere-sparkle-private-key)
# when it exists, otherwise the key in the login Keychain. Notes (Markdown) are embedded in the item.
# Keeps the newest 10 items. Touches nothing else.
set -euo pipefail

dmg="${1:?usage: tools/update-appcast.sh <dmg> <release tag> [notes.md]}"
tag="${2:?usage: tools/update-appcast.sh <dmg> <release tag> [notes.md]}"
notes="${3:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
feed="$root/appcast.xml"

[[ -f "$dmg" ]] || { echo "No such file: $dmg" >&2; exit 1; }
name="$(basename "$dmg")"
if [[ ! "$name" =~ ^Aere-Browser-([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)\.dmg$ ]]; then
  echo "Expected Aere-Browser-<version>-<build>.dmg, got $name" >&2; exit 1
fi
version="${BASH_REMATCH[1]}"; build="${BASH_REMATCH[2]}"

# sign_update is handed the private EdDSA key, so only a copy this user owns is trusted: /tmp is shared, and a
# /tmp/aere-release-dd planted by another account (or a symlink to one) must never run with the key.
owned_by_me() { [[ -O "$1" && ! -L "$1" ]] && [[ -z "$(find "$1" -maxdepth 0 -perm -0002 2>/dev/null)" ]]; }
bin=""
while IFS= read -r candidate; do
  dd="${candidate%/SourcePackages/artifacts/sparkle/Sparkle/bin}"
  if owned_by_me "$dd" && owned_by_me "$candidate" && owned_by_me "$candidate/sign_update"; then bin="$candidate"; break; fi
  echo "warning: skipping $candidate (not owned by $(id -un), or writable by others)" >&2
done < <(ls -td "$HOME"/Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/sparkle/Sparkle/bin \
  /tmp/aere-release-dd/SourcePackages/artifacts/sparkle/Sparkle/bin 2>/dev/null || true)
[[ -n "$bin" && -x "$bin/sign_update" ]] || { echo "Sparkle's sign_update not found (build the app once first)" >&2; exit 1; }

key_file="${AERE_SPARKLE_KEY_FILE:-$HOME/aere-sparkle-private-key}"
key_args=()
if [[ -f "$key_file" ]]; then
  # The key file must be this user's and private (mode 600 or stricter); never print its contents.
  if ! owned_by_me "$key_file" || [[ -n "$(find "$key_file" -maxdepth 0 -perm +077 2>/dev/null)" ]]; then
    echo "error: $key_file must be owned by $(id -un) and readable by nobody else (chmod 600)" >&2; exit 1
  fi
  key_args=(--ed-key-file "$key_file")
fi
signature="$("$bin/sign_update" ${key_args[@]+"${key_args[@]}"} -p "$dmg")"
length="$(stat -f %z "$dmg")"
"$bin/sign_update" ${key_args[@]+"${key_args[@]}"} --verify "$dmg" "$signature" >/dev/null

mount="$(hdiutil attach -nobrowse -readonly -mountrandom /tmp "$dmg" 2>/dev/null | awk -F'\t' '/\/tmp\//{print $NF}')"
plist="$mount/Aere Browser.app/Contents/Info.plist"
minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist" 2>/dev/null || echo 26.0)"
built="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
plist_key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist" 2>/dev/null || true)"
hdiutil detach -quiet "$mount"
[[ "$built" == "$build" ]] || { echo "The app inside says build $built, the file name says $build" >&2; exit 1; }
[[ -n "$plist_key" ]] || { echo "The app has no SUPublicEDKey: it would never check this feed" >&2; exit 1; }

python3 -I - "$feed" "$version" "$build" "$tag" "$name" "$signature" "$length" "$minimum" "$notes" <<'PY'
import sys, os, html, re, datetime
feed, version, build, tag, name, sig, length, minimum, notes = sys.argv[1:]
url = f"https://github.com/sskarz/aere-browser/releases/download/{tag}/{name}"
date = datetime.datetime.now(datetime.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")
body = open(notes).read().replace("]]>", "]]&gt;") if notes else ""
desc = f'\n            <description sparkle:format="markdown"><![CDATA[{body}]]></description>' if body else ""
item = f"""        <item>
            <title>{html.escape(f"Aere Browser {version} ({tag})")}</title>
            <pubDate>{date}</pubDate>
            <sparkle:version>{build}</sparkle:version>
            <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
            <link>https://github.com/sskarz/aere-browser/releases/tag/{html.escape(tag)}</link>{desc}
            <enclosure url="{html.escape(url)}" length="{length}" type="application/octet-stream" sparkle:edSignature="{sig}"/>
        </item>
"""
items = []
if os.path.exists(feed):
    old = open(feed).read()
    items = [m.group(0) + "\n" for m in re.finditer(r"        <item>.*?</item>", old, re.S)]
    items = [i for i in items if f"<sparkle:version>{build}</sparkle:version>" not in i]
items = ([item] + items)[:10]
open(feed, "w").write("""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
    <channel>
        <title>Aere Browser</title>
        <link>https://raw.githubusercontent.com/sskarz/aere-browser/main/appcast.xml</link>
        <language>en</language>
""" + "".join(items) + """    </channel>
</rss>
""")
print(f"appcast.xml: build {build} ({version}, {tag}) first of {len(items)} item(s)")
PY
