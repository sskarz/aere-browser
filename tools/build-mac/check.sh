#!/bin/zsh
# Checks that this Mac can do the build Mac's jobs: build, test, play-test, sign, notarize and release Aere, run the 1 AM
# nightly, take Remote Control sessions and stay reachable with nobody at it. Made for moving to a new Mac mini
# (docs/build-mac.md): run it on the old Mac for a reference, then on the new one until nothing is MISSING.
#
#   tools/build-mac/check.sh             every check
#   tools/build-mac/check.sh --offline   skips the one check that asks Apple's notary service
#
# It only reads: it changes no setting, launches no app and prints no secret (side effects are caches: swift's module
# cache, zsh's completion dump, the simulator service starting). Run it from a Claude session (Remote Control): the
# privacy lines then show Claude's own grants, and the login keychain is unlocked for the notary check. On a Mac with
# no Xcode yet, macOS may offer to install the developer tools.
#
# Each line is "ok", "MISSING" (part of the job can't be done until it's fixed; the line says how) or "note" (worth a
# look, nothing breaks). The exit status is the number of MISSING lines.
set -u

ROOT="${0:A:h:h:h}"
OFFLINE=0
while (( $# )); do
  case "$1" in
    --offline) OFFLINE=1; shift ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) print -u2 "error: unknown argument '$1' (use --offline)"; exit 64 ;;
  esac
done

EXPECTED_USER="sanskarthapa"
EXPECTED_NAME="Sanskar's Mac Mini"
EXPECTED_NAME_CURLY="Sanskar’s Mac Mini"   # macOS's own default name has a curly apostrophe (U+2019); both count
DEV_ID="Developer ID Application: Sanskar Thapa (UK7W47N4TX)"
APPLE_DEV="Apple Development: Sanskar Thapa"
NOTARY_PROFILE="aere-browser-notary"
SPARKLE_KEY="$HOME/aere-sparkle-private-key"
NIGHTLY_LABEL="com.sanskarthapa.aere.nightly"
CLAUDE_CONFIG="$HOME/Library/Application Support/Claude/claude_desktop_config.json"

missing=0 notes=0
ok()      { print -r -- "  ok       $*"; return 0; }
bad()     { print -r -- "  MISSING  $*"; (( missing++ )); return 0; }
note()    { print -r -- "  note     $*"; (( notes++ )); return 0; }
section() { print -r -- ""; print -r -- "$*"; }
# The environment Terminal and Aere's agents get: login + interactive zsh (nvm loads from ~/.zshrc).
login() { /bin/zsh -lic "$1" </dev/null 2>/dev/null; }
# The first line a command prints in that environment, marked so nothing ~/.zshrc prints can pass for the answer.
login_value() { login "print -r -- \"@@\$($1 2>/dev/null)\"" | sed -n 's/^@@//p' | tail -1; }
# Runs a command for at most $1 seconds (macOS has no timeout(1)).
with_timeout() {
  local secs=$1; shift
  "$@" & local pid=$!
  # The watcher takes its sleep down with it when it's stopped, so no stray sleep outlives the check.
  ( s=; trap '[[ -n "$s" ]] && kill "$s" 2>/dev/null; exit 0' TERM; sleep "$secs" & s=$!; wait "$s"; kill "$pid" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
  local watcher=$!
  wait "$pid"; local rc=$?
  kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
  return $rc
}
tmp="$(mktemp -d -t aere-build-mac-check)" || { print -u2 "error: no temp folder"; exit 1; }
trap 'rm -rf "$tmp"' EXIT

print -r -- "Build Mac check on $(scutil --get ComputerName 2>/dev/null), $(date '+%Y-%m-%d %H:%M')"

# ---------------------------------------------------------------------------------------------------------------------
section "This Mac"
print -r -- "  info     macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(sysctl -n hw.model), $(( $(sysctl -n hw.memsize) / 1073741824 )) GB memory, $(sysctl -n hw.ncpu) cores"
name="$(scutil --get ComputerName 2>/dev/null)"
[[ "$name" == "$EXPECTED_NAME" || "$name" == "$EXPECTED_NAME_CURLY" ]] && ok "computer name is \"$name\"" \
  || bad "computer name is \"$name\", not \"$EXPECTED_NAME\" (System Settings > General > Sharing; rename the old Mac first)"
[[ "$(id -un)" == "$EXPECTED_USER" && "$HOME" == "/Users/$EXPECTED_USER" ]] && ok "account $EXPECTED_USER at /Users/$EXPECTED_USER" \
  || bad "account is $(id -un) at $HOME; scripts, memory and Aere's connections expect $EXPECTED_USER at /Users/$EXPECTED_USER"
[[ "$(uname -m)" == arm64 ]] && ok "Apple silicon" || bad "not Apple silicon ($(uname -m))"
free_gb="$(df -g /System/Volumes/Data 2>/dev/null | awk 'NR==2 {print $4}')"
if [[ -n "$free_gb" ]] && (( free_gb >= 60 )); then ok "${free_gb} GB free"
else note "only ${free_gb:-?} GB free; a full suite plus a release build wants about 60 GB"; fi

# ---------------------------------------------------------------------------------------------------------------------
section "Xcode"
dev_dir="$(xcode-select -p 2>/dev/null)"
xc_version="$(xcodebuild -version 2>/dev/null | head -1)"
if [[ "$dev_dir" == *Xcode*.app/Contents/Developer && "$xc_version" == "Xcode 27."* ]]; then
  ok "$xc_version ($(xcodebuild -version 2>/dev/null | sed -n 2p)) at ${dev_dir%/Contents/Developer}"
else
  bad "Xcode 27 isn't the selected developer folder (now: ${dev_dir:-none}, ${xc_version:-no xcodebuild}); install Xcode, then: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
fi
if xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then ok "Xcode's first-launch setup is done"
else bad "Xcode's first-launch setup isn't done: sudo xcodebuild -runFirstLaunch"; fi
if xcodebuild -license check >/dev/null 2>&1; then ok "Xcode license accepted"
else bad "Xcode license not accepted: sudo xcodebuild -license accept"; fi
runtimes="$(xcrun simctl list runtimes 2>/dev/null | grep -c '^iOS')"
(( runtimes > 0 )) && ok "$runtimes iOS simulator runtime(s) (Aere Keyboard only)" \
  || note "no iOS simulator runtime (only Aere Keyboard needs one): xcodebuild -downloadPlatform iOS"

# ---------------------------------------------------------------------------------------------------------------------
section "Command-line tools (as a login shell sees them)"
if [[ -x /opt/homebrew/bin/brew ]]; then
  ok "Homebrew $(/opt/homebrew/bin/brew --version 2>/dev/null | head -1 | awk '{print $2}')"
  for f in asc ffmpeg gh macmon tmux uv xcodegen; do
    v="$(/opt/homebrew/bin/brew list --versions "$f" 2>/dev/null)"
    [[ -n "$v" ]] && ok "$v" || bad "$f isn't installed: brew bundle --file=tools/build-mac/Brewfile"
  done
  [[ -d "/Applications/BetterDisplay.app" ]] && ok "BetterDisplay" || bad "BetterDisplay isn't installed (the virtual screen): brew install --cask betterdisplay"
else
  bad "no Homebrew at /opt/homebrew (headless guide's Homebrew step, then: brew bundle --file=tools/build-mac/Brewfile)"
fi
node_v="$(login_value 'node -v')"
if [[ "$node_v" == v26.* ]]; then ok "Node $node_v (nvm)"
elif [[ -n "$node_v" ]]; then note "Node $node_v; this Mac used Node 26 (nvm install 26 && nvm alias default 26)"
else bad "no node in a login shell (Claude Code's chat in Aere needs it): install nvm 0.41, then nvm install 26"; fi
py="$(login_value 'command -v python3') $(login_value 'python3 --version')"
if [[ "$py" == "$HOME/.local/bin/python3 Python 3.15"* ]]; then ok "$py"
elif [[ "$py" != " " ]]; then note "python3 is $py (this Mac used uv's 3.15: uv python install 3.15 --default)"
else bad "no python3 (the test tools and benchmarks use it): uv python install 3.15 --default"; fi
git_name="$(login_value 'git config --global user.name')"
[[ -n "$git_name" ]] && ok "git name: $git_name" \
  || bad "git has no user.name (git config --global user.name ...)"
if login 'gh auth status' >/dev/null 2>&1; then ok "gh is signed in to GitHub"
else bad "gh isn't signed in: gh auth login (choose SSH; the nightly run and pushes need it)"; fi

# ---------------------------------------------------------------------------------------------------------------------
section "Agents Aere connects to (all four are play-tested here)"
for spec in "claude:Claude Code" "codex:Codex" "agy:Antigravity"; do
  cmd="${spec%%:*}" label="${spec#*:}"
  v="$(login_value "$cmd --version")"
  [[ -n "$v" ]] && ok "$label: $v" || bad "$label ($cmd) isn't on the login PATH"
done
oc="$HOME/.opencode/bin/opencode"
if [[ -x "$oc" ]] || login 'command -v opencode' | grep -q .; then
  ok "OpenCode: $( if [[ -x "$oc" ]]; then "$oc" --version 2>/dev/null | head -1; else login_value 'opencode --version'; fi )"
else bad "OpenCode isn't installed (curl -fsSL https://opencode.ai/install | bash)"; fi
[[ -d "$HOME/.claude/skills/aere" ]] && ok "Aere's skill is in ~/.claude/skills" \
  || note "no ~/.claude/skills/aere yet (Aere's Settings > AI Agents > Connect puts it there)"

# ---------------------------------------------------------------------------------------------------------------------
section "Signing and releases"
ids="$(security find-identity -v -p codesigning 2>/dev/null)"
[[ "$ids" == *"$DEV_ID"* ]] && ok "$DEV_ID" || bad "no \"$DEV_ID\" with its private key in the keychain (releases can't be signed)"
[[ "$ids" == *"$APPLE_DEV"* ]] && ok "$APPLE_DEV" || bad "no \"$APPLE_DEV\" signing identity (Xcode > Settings > Accounts > Manage Certificates)"
if (( OFFLINE )); then
  note "notary profile $NOTARY_PROFILE not checked (--offline)"
elif with_timeout 90 xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  ok "notary profile $NOTARY_PROFILE answers"
else
  bad "notary profile $NOTARY_PROFILE doesn't answer (over ssh the login keychain may be locked; run from a Claude session). To store it: xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <full Apple Account email> --team-id UK7W47N4TX (new app-specific password from account.apple.com)"
fi
if [[ -f "$SPARKLE_KEY" ]]; then
  mode="$(stat -f %Lp "$SPARKLE_KEY")"
  (( (8#$mode & 8#077) == 0 )) || bad "$SPARKLE_KEY is mode $mode, readable by others; chmod 600 it"
  # Its public half must be the SUPublicEDKey every installed Aere trusts, or updates stop installing for everyone. The
  # key goes to the checker on stdin, never as an argument; only the public half comes out.
  shipped="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$ROOT/Aere Browser/Info.plist" 2>/dev/null)"
  cat > "$tmp/edkey.swift" <<'SWIFT'
import CryptoKit
import Foundation
let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { exit(2) }
switch raw.count {
case 32: // Sparkle 2's exported seed
    guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { exit(2) }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case 96: // the older 64-byte private key followed by the public key (only that stored public half is compared)
    print(raw.suffix(32).base64EncodedString())
default: exit(2)
}
SWIFT
  derived="$(swift "$tmp/edkey.swift" < "$SPARKLE_KEY" 2>/dev/null)"
  if [[ -z "$shipped" ]]; then note "couldn't read SUPublicEDKey from $ROOT/Aere Browser/Info.plist to compare the Sparkle key"
  elif [[ -z "$derived" ]]; then note "couldn't read $SPARKLE_KEY to compare it (swift failed or the file isn't a Sparkle key)"
  elif [[ "$derived" == "$shipped" ]]; then ok "Sparkle key matches the SUPublicEDKey installed copies trust"
  else bad "$SPARKLE_KEY is NOT the key installed copies trust; don't publish with it (find the right one in Bitwarden)"; fi
else
  bad "no $SPARKLE_KEY (tools/update-appcast.sh can fall back to a login-Keychain copy, but release runs use the file; restore it from Bitwarden, chmod 600)"
fi
p8s=( $HOME/asc-keys/AuthKey_*.p8(N) )
(( ${#p8s} )) && ok "App Store Connect key present" || note "no ~/asc-keys/AuthKey_*.p8 (Aere Keyboard uploads only)"
staging=( $HOME/aere-release-staging/v*(N/om) )
(( ${#staging} )) && ok "release staging: ${#staging} folders, newest ${staging[1]:t}" || note "no ~/aere-release-staging (release history and the latest build.sh/publish.sh)"

# ---------------------------------------------------------------------------------------------------------------------
section "Running with nobody at it"
sleep_v="$(pmset -g 2>/dev/null | awk '$1 == "sleep" {print $2}')"
[[ "$sleep_v" == 0 ]] && ok "never sleeps" || bad "the Mac sleeps after ${sleep_v:-?} min: sudo pmset -a sleep 0 (headless guide)"
for setting in displaysleep:0 autorestart:1; do
  key="${setting%%:*}" want="${setting#*:}"
  v="$(pmset -g 2>/dev/null | awk -v k="$key" '$1 == k {print $2}')"
  [[ "$v" == "$want" ]] && ok "pmset $key $v" || note "pmset $key is ${v:-unset}, the old Mac had $want (sudo pmset -a $key $want)"
done
idle="$(defaults -currentHost read com.apple.screensaver idleTime 2>/dev/null)"
[[ "$idle" == 0 ]] && ok "screen saver never starts" \
  || bad "screen saver starts after ${idle:-the default} s and locks play-tests out: defaults -currentHost write com.apple.screensaver idleTime -int 0"
auto="$(defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null)"
[[ "$auto" == "$EXPECTED_USER" ]] && ok "signs in by itself as $auto after a restart" \
  || bad "automatic login is off, so after a restart Claude never opens (needs FileVault off; System Settings > Users & Groups)"
fdesetup status 2>/dev/null | grep -q "FileVault is Off" && ok "FileVault off (needed for automatic login)" || note "FileVault is on, which blocks automatic login"
/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>/dev/null | grep -qi enabled && ok "firewall on" \
  || note "firewall off (System Settings > Network > Firewall; the old Mac had it off too)"
nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1 && ok "Remote Login (ssh) on" || bad "Remote Login (ssh) is off (System Settings > General > Sharing)"
nc -z -G 2 127.0.0.1 5900 >/dev/null 2>&1 && ok "Screen Sharing on" || bad "Screen Sharing is off (System Settings > General > Sharing)"
displays="$(system_profiler SPDisplaysDataType 2>/dev/null)"
if [[ "$displays" == *"3456 x 2234"* ]]; then ok "virtual screen 3456 x 2234 (looks like 1728 x 1117)"
else note "no 3456 x 2234 screen; play-tests and screenshots were tuned on BetterDisplay's \"Virtual 16:10\" (1728 x 1117 HiDPI)"; fi
ts=/Applications/Tailscale.app/Contents/MacOS/Tailscale
if [[ -x "$ts" ]]; then
  dns="$(with_timeout 10 "$ts" status --json 2>/dev/null | plutil -extract Self.DNSName raw -o - - 2>/dev/null)"
  if [[ "${dns%%.*}" == mini ]]; then ok "Tailscale: this Mac is \"mini\" ($(with_timeout 10 "$ts" ip -4 2>/dev/null | head -1))"
  elif [[ -n "$dns" ]]; then note "Tailscale calls this Mac \"${dns%%.*}\", not \"mini\""
  else note "Tailscale isn't connected"; fi
else
  note "Tailscale isn't installed"
fi

# ---------------------------------------------------------------------------------------------------------------------
section "Claude and Remote Control"
[[ -d /Applications/Claude.app ]] && ok "Claude $(defaults read /Applications/Claude.app/Contents/Info.plist CFBundleShortVersionString 2>/dev/null)" \
  || bad "Claude for Mac isn't in /Applications"
if [[ -f "$CLAUDE_CONFIG" ]] && grep -Eq '"ccRemoteControlDefaultEnabled"[[:space:]]*:[[:space:]]*true' "$CLAUDE_CONFIG"; then
  ok "Remote Control on for new sessions"
else
  bad "Remote Control isn't on for new sessions (Claude > Settings)"
fi
pgrep -ax Claude >/dev/null &&  # -a: Claude is an ancestor of a Claude session's shell, which pgrep skips otherwise
  ok "Claude is running" || note "Claude isn't running (it should open at login)"
cat > "$tmp/perm.swift" <<'SWIFT'
import ApplicationServices
import CoreGraphics
print(AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess())
SWIFT
perm="$(swift "$tmp/perm.swift" 2>/dev/null)"
case "$perm" in
  "true true true") ok "Accessibility, Screen Recording and input events allowed (for the app this runs in)" ;;
  "") note "couldn't check privacy grants (swift failed)" ;;
  *) bad "privacy grants for the app this runs in are incomplete (Accessibility, Screen Recording, events = $perm); allow Claude in System Settings > Privacy & Security, then reopen it" ;;
esac

# ---------------------------------------------------------------------------------------------------------------------
section "Aere's own jobs"
if launchctl print "gui/$(id -u)/$NIGHTLY_LABEL" >/dev/null 2>&1; then ok "1 AM nightly test run scheduled"
else bad "the 1 AM nightly run isn't scheduled: tools/nightly.sh --install (from a clone of aere-browser)"; fi
[[ -d "$HOME/Library/Application Support/Aere Nightly/aere-browser/.git" ]] && ok "nightly checkout present" \
  || note "no nightly checkout (tools/nightly.sh --install makes it)"
[[ -f "$HOME/Library/Logs/Aere/e2e-flakes.tsv" ]] && ok "flake history ($(wc -l < "$HOME/Library/Logs/Aere/e2e-flakes.tsv" | tr -d ' ') lines)" \
  || note "no ~/Library/Logs/Aere/e2e-flakes.tsv (flaky-test history starts over)"
[[ -d "$HOME/Documents/GitHub/aere-browser/.git" ]] && ok "~/Documents/GitHub/aere-browser (Sanskar's checkout)" \
  || note "no ~/Documents/GitHub/aere-browser (Remote Control's folder is ~/Documents/GitHub)"
[[ -d "/Applications/Aere Browser.app" ]] && ok "Aere Browser $(defaults read "/Applications/Aere Browser.app/Contents/Info.plist" CFBundleVersion 2>/dev/null) in /Applications" \
  || note "Aere Browser isn't in /Applications"

section "Benchmark browsers"
absent=()
for app in Ardia Dia Zen Helium Aside Firefox "Google Chrome"; do
  [[ -d "/Applications/$app.app" ]] || absent+=("$app")
done
(( ${#absent} )) && note "not installed: ${(j:, :)absent} (install and open each once before a benchmark)" || ok "Ardia, Dia, Zen, Helium, Aside, Firefox, Chrome"

print -r -- ""
if (( missing )); then print -r -- "$missing MISSING, $notes note(s)."
else print -r -- "Nothing missing ($notes note(s))."; fi
exit $(( missing > 125 ? 125 : missing ))
