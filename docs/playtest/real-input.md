# Play-testing with real input (`tools/playtest/pt`)

Agents play-test Aere like a person: a throwaway Dev copy driven with **real** clicks, keys, drags and scrolls
(CGEvent through the HID event tap, the same path a mouse and keyboard take), read through the Accessibility API and
photographed with `screencapture`. No computer-use screen prompt is involved, so nobody has to approve anything.

**Mac mini only.** It moves the real pointer and types on the real keyboard. Never run it on a machine someone is
using (the MacBook Pro), and never alongside a computer-use session on the same Mac.

## Permissions (one-time, already done on the Mac mini)

The shell that runs `pt` needs Accessibility (input, reading windows) and Screen Recording (screenshots) for the app
that owns it. On the Mac mini the Remote Control shell belongs to **Claude** (`/Applications/Claude.app`), which has
both (checked 2026-12-14). `pt perm` prints `{"accessibility", "postEvents", "screenCapture"}`; if one is `false`,
the owner ticks **Claude** in System Settings ▸ Privacy & Security ▸ Accessibility (or Screen Recording).

## The loop

```sh
cd /tmp/<your worktree>
tools/playtest/pt build                 # Debug build of this checkout's own copy (bundle id …dev.playtest<checkout>)
tools/playtest/pt start                 # fresh data, onboarding skipped, window in front
tools/playtest/pt key cmd+t && tools/playtest/pt wait role:AXTextField --timeout 5
tools/playtest/pt type "example.com"
tools/playtest/pt key return
tools/playtest/pt wait "Example Domain" --timeout 20
tools/playtest/pt shot after-load        # → /tmp/aere-playtest-<user>/<checkout>/shots/001-after-load.png
tools/playtest/pt click "New Tab"        # finds the element by its accessible name, clicks its centre for real
tools/playtest/pt click 220 340 --right  # or by screen point
tools/playtest/pt drag 120 300 120 420   # press, hold, move like a hand, release
tools/playtest/pt scroll 0 -800 --at 900 600
tools/playtest/pt stop                   # quit, wipe the data, park the pointer top-left, free the lock
tools/playtest/pt clean --dd             # when the thread is done: also remove the build
```

Look before you click: `pt tree --depth 8` prints the front window's accessibility tree (role, name, value, frame),
`pt find role:AXButton Settings` lists matches with their centres (`cx`, `cy`), `pt text` reads the visible text.
**Look at every screenshot you take** (Read the PNG) and judge it like a person would; a step that "ran" proves
nothing. Coordinates are global screen points, top-left origin, the same as the frames `find` and `tree` print.

`type` presses the real keys of this Mac's keyboard layout (with real ⇧/⌥) and, when a text field has focus,
checks the text arrived: it exits 7 ("doesn't show the text") instead of claiming success. After a shortcut that
opens a field (⌘T, ⌘L), wait for it first: `pt wait role:AXTextField --timeout 5`, then `pt type`.

`pt shot` captures the screen area under all the app's windows (panels such as the Command Bar are separate windows),
so whatever lies on top there shows up too, as a person would see it. `--window 0` is one window only.

`pt state` prints what Aere itself believes is open, as JSON: windows, Spaces, tabs, what is selected and what is loaded. Compare
it with the screen: a difference is a bug. Private windows, notes' text, and the passwords, query values and fragments of addresses are left out, and
only Dev builds can do it (`DevTools/StateDump.swift`).

Queries match title, description, value, help, placeholder or identifier (case-insensitive substring). Narrow with
`role:AXButton`, `title:=Exact_Name` (`_` for spaces), `id:`, `desc:`, `value:`; `--index N` picks the Nth match.

## In a virtual Mac of its own (`tools/playtest/space`)

`space` runs the same play-test inside a virtual Mac (macOS under [Tart](https://tart.run)) with its own screen, pointer,
keyboard and clipboard, so it doesn't take over the Mac mini's screen or wait for `tools/e2e.sh` runs. Every `pt` command
but `build` works with `space` in its place:

```sh
tools/playtest/space setup                # once per Mac: 33.7 GB download, about 40 GB on disk
tools/playtest/pt build                   # on the Mac mini itself; the virtual Mac has no Xcode
tools/playtest/space start --wait=5       # about 43 s until Aere is ready
tools/playtest/space click "New Tab"
tools/playtest/space shot after-click     # copied back to the Mac mini; prints the path
tools/playtest/space appearance dark      # or light, while Aere is open
tools/playtest/space reset                # clean Aere, about 2 s; restart keeps the data
tools/playtest/space stop                 # throws the virtual Mac away
```

- It takes about 4.4 GB of the Mac mini's memory and 4 processors (`AERE_SPACE_MEMORY=6144` for long sessions with many
  tabs). Two at once is Apple's limit; only one at a time has been tried.
- There is no sound to hear, but Aere still sees which tab plays, so mute buttons can be tested. MP4, WebM and YouTube play.
- Typing is slow (0.11 s per character): put long text on its clipboard with `space exec` and press ⌘V.
- At the start the script answers one macOS question inside the virtual Mac: Allow, for Tart's helper to record that
  virtual screen. The question would otherwise take every key.
- Not for: speed and power numbers, smooth motion by eye, camera, Touch ID, iCloud. The throwaway copies have no agents and no
  one's accounts belong in them; agents have a virtual Mac of their own (next).

### Agents (`space start --agents`)

Play-tests that need a real Claude Code, Codex, Antigravity or OpenCode run in one lasting virtual Mac, `aere-space-agents`:

```sh
tools/playtest/space setup --agents           # once; again to update the agents
tools/playtest/space signin                   # once, by the owner, in a Terminal window on the Mac mini
tools/playtest/space start --agents --wait=5  # prints which agents are signed in; then every space command as above
tools/playtest/space stop                     # shuts it down; the sign-ins stay
```

- It is kept instead of copied because an agent renews its sign-in as it is used, and that can end the old one: copies of one
  sign-in would sign each other out. So one agent play-test at a time in a virtual Mac; the second space stays free for others.
- Every start puts it back to how it was after `setup` or `signin`: Aere's data, chats, new folders in the
  home and the agents' settings from the last play-test are gone. Only sign-ins stay.
- OpenCode isn't signed in: it uses its free models. There is no Copilot.
- It holds the owner's accounts. Never clone, export or push it, and never print the agents' sign-in or settings files with `space exec`.

## Modes

- **real** (default): the app as a person gets it: its own Application Support folder ("Aere Browser Dev
  playtest<checkout>"), WebKit data, UserDefaults and caches under its own bundle id (one per checkout, so two
  threads never share or wipe each other's data), real network, real agents (read-only: a copy in /tmp never writes
  `~/.claude.json`, skills or other agent settings, PR 101; their shell's `aere` command can't reach the installed
  Aere, but `open` still opens the default browser: tell them to use only the chat's own tools). Downloads go to the session
  folder, not `~/Downloads`.
  Wiped on `start` and `stop`, except Keychain items (saved passwords, agent keys) under the copy's own bundle id:
  don't save real secrets in a play-test. To check that agents' settings are unchanged, compare checksums (`shasum`); never print
  or `diff` them, they can hold keys (#2401).
- **--test**: a `--ui-testing` session (storage in `/tmp/aere-uitest-playtest-<checkout>/`, fakes, fixture hooks;
  pass `-- --seed-fixture=…` and other launch switches after `--`).
- `--keep` / `pt restart`: keep the data across a quit and relaunch (session restore, settings that must stick).
- `--onboarding`: show onboarding instead of skipping it.

## The local network question

macOS asks "Allow Aere Browser Dev to find devices on local networks?" anew for every build, and only a person may answer. So test
runs and `pt start` don't look for other machines at all (`--no-local-network`). Connecting machines is tried in virtual Macs
(`tools/playtest/space`), where the flag isn't set. A Dev build listens on Tailscale without the Your Machines page only with
`--waits-on-tailscale`, or the person's other Macs would find it instead of their own Aere. Real web pages can raise the question too, by looking at the network
themselves: open unknown sites in a virtual Mac, not with a Dev build on the Mini's own screen.

## Safety rails (built in)

- Input only reaches the play-test app: ptool brings it to the front first and refuses if it isn't frontmost, and
  refuses a pointer action whose point is covered by another app's window (`--force` skips only that check).
- Before every single event it checks the play-test app is still frontmost; if anything takes the front mid-command
  (another thread's Dev Aere launched by hand, a system dialog), it stops with exit status 5 and "lost the front",
  never reporting success for input that may have gone elsewhere. `pt start` warns about other Aere copies running
  (`pt others` lists them). Launching a Dev build by hand takes no lock, so threads that do should use `pt` instead.
- It only ever launches or targets this checkout's play-test copy (exact bundle id; never the person's own Dev app,
  another thread's copy or a test host). `pt` doesn't pass `--pid` or `--any-app` through; use `ptool` directly
  on purpose (e.g. comparing with Safari). Clicks re-check, right before each press and release, that the target owns
  the window under the pointer (drags check the drop point too); menu bar clicks only hit the target's own menus.
- One play-test per Mac at a time (one pointer): `pt start` takes `/tmp/aere-playtest-<user>/input.lock`;
  `--wait[=MIN]` queues behind another checkout's play-test. A lock whose app has gone is taken over.
- Play-tests and E2E runs wait for each other: real input steals focus and moves the pointer, which flakes pointer
  and focus tests. `pt start` waits for running `tools/e2e.sh` test runs (not `--build-only`; fails at once without
  `--wait`; `--with-e2e` overlaps on purpose), and `tools/e2e.sh` waits up to 20 min for a running play-test, then
  runs anyway with a warning. A Dev build launched by hand takes no lock: launch through `pt` instead.
- `pt stop` parks the pointer top-left: Miniplayer E2E tests fail with it parked bottom-right.

## What still needs a person (queue for the daily hand-test session)

Real trackpad gestures (two-finger history swipe, Space swipe, pinch): `scroll --gesture` sends phased scroll
events, which drive many scroll paths but are not a trackpad. Also camera, microphone, Touch ID, system permission
dialogs (Location, Notifications, default browser), Keychain "Always Allow" prompts, drag to the Dock or Finder,
media keys, VoiceOver, and anything that needs judging sound or motion smoothness by eye at full frame rate.
