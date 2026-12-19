# Benchmark night 2026-12-18: what was done on the Mac mini before and around the runs

Runner: Claude on the Mac mini (Sanskar's Mac Mini, Mac18,5, macOS 27.2.1 26B131), for the coordinator thread.

## Nightly test run skipped
- The automated 1 AM nightly (tools/nightly.sh --update, slot 90: e2e.sh --nightly --workers 3, xcodebuild
  test-without-building, three Aere Browser Dev test copies) was stopped at 01:21 PT with SIGTERM to its process tree.
  `tools/nightly.sh --status`: "DID NOT FINISH: it was stopped". **Nightly test run skipped 2026-12-18.**
- `xcrun simctl shutdown all`; Xcode quit (no simulator app was open).

## Apps quit (each through its own Quit menu item via accessibility, `bbtool quit`; none needed force)
Gemini, Antigravity, Discord, TextEdit (no open windows), Sill, Safari, Aere Browser (owner's 969 copy), Bitwarden,
Xcode. Not running: Activity Monitor, Shortcuts app (only the system ShortcutsViewService), Simulator.
SIGTERM: `opencode serve --service` (~/.opencode/bin, running 12 h).
Kept: Claude, Finder, Dock, Control Center, Tailscale, BetterDisplay, Rectangle, system agents.
Apps listed by lsappinfo afterwards: loginwindow, WindowManager, Tailscale, SystemUIServer, Control Center, Finder,
Rectangle, BetterDisplay (+ helpers), Claude (+ helpers), Dock, Notification Center, system agents (Siri, sharingd,
UserNotificationCenter, CoreServicesUIAgent, ...).

## Lockdown checks (01:22 PT)
- Power: AC. Time Machine: no destination configured (nothing can back up overnight). Screen sharing: no session on
  :5900. Do Not Disturb: on (Sanskar confirmed). caffeinate: run by the harness.
- Memory: 65 % free, swap 1.2 GB used of 2 GB (from before tonight). Load ~4-6 before cleanup, ~2 at start.
- Spotlight: spotlightknowledged.updater at ~66 % CPU at 01:22; idle by the start (02:32, load 2.0, top process
  WindowServer 7.7 %).
- Default https browser is com.sanskarthapa.aere-browser.dev.slot9 (a Dev copy); left as is (changing it raises a
  macOS dialog), every other app quit.

## Things done to the Mac that the owner may notice
- Pressed **Don't Allow** on a macOS alert "Allow 'Aere Browser Dev' to find devices on local networks?" left by the
  stopped nightly's Dev copy: it kept taking the front during dry runs. Undo: System Settings > Privacy & Security >
  Local Network.
- Closed (no choice made) two Notification Center cards: "Chromium Notifications" and "Ardia Notifications" (first-run
  notification permission cards; they sat over the page area).
- Aere 1.0.0 (969) moved to ~/browser-app-backups/20261218/Aere Browser 969.app; beta 37 (971) installed.
- Ardia 0.2.51 installed to /Applications/Ardia.app (new).
- macmon 0.12.2 installed with Homebrew.
- Owner's Aere data stashed at 01:27 (~/aere-bench-stash/20261218-012754) and restored after the runs (see below).
