# The build Mac

One Mac mini builds, tests, play-tests, signs, notarizes and releases Aere, runs the 1 AM nightly test run, and takes
Claude's Remote Control sessions. It runs with nobody at it. This page says what it holds and how to move it to a new
Mac. `tools/build-mac/check.sh` checks all of it.

## What it holds

| Part | What | Moves with Migration Assistant? |
| --- | --- | --- |
| Account | short name `sanskarthapa`; computer name "Sanskar's Mac Mini" | yes (the computer name may need setting) |
| Xcode | Xcode 27.x in `/Applications/Xcode.app`, selected with `xcode-select`; iOS simulator runtimes for Aere Keyboard | the app yes; first-launch setup and simulator runtimes may need redoing |
| Homebrew | `tools/build-mac/Brewfile` (gh, uv, ffmpeg, macmon, asc, xcodegen, tmux; BetterDisplay, Zen) | usually; else `brew bundle --file=tools/build-mac/Brewfile` |
| Node and Python | nvm with Node 26 (Claude Code's chat in Aere needs it), uv's Python 3.15 as `~/.local/bin/python3` | yes (they live in the home folder) |
| Agents | Claude Code (native installer, `~/.local/bin/claude`), Codex (`npm i -g @openai/codex`), Antigravity (`~/.local/bin/agy`), OpenCode (`~/.opencode/bin/opencode`), each signed in | yes, sign-ins included |
| Signing | "Developer ID Application" and "Apple Development" identities in the login keychain; notarytool profile `aere-browser-notary` | yes, in the login keychain |
| Update key | `~/aere-sparkle-private-key` (mode 600). Its public half is `SUPublicEDKey` in `Aere Browser/Info.plist`: lose it and installed copies can never update again. Keep a copy in a password manager | yes |
| Release history | `~/aere-release-staging/<tag>/` (build/publish scripts, logs, notes of each beta) | yes |
| Nightly | launchd agent `com.sanskarthapa.aere.nightly` and its checkout in `~/Library/Application Support/Aere Nightly` (`tools/nightly.sh`) | yes, and it starts running on the new Mac at once |
| Test history | `~/Library/Logs/Aere/e2e-flakes.tsv` and nightly reports | yes |
| Running headless | never sleeps, screen saver never starts, automatic login (FileVault off), restarts after a power cut, Remote Login and Screen Sharing on, BetterDisplay's "Virtual 16:10" screen (1728 x 1117 HiDPI) | partly: power, login and sharing settings need checking |
| Claude | Claude for Mac, open at login, Remote Control on for new sessions, Accessibility and Screen Recording allowed | the app and settings yes; privacy grants usually need granting again |
| Remote access | Tailscale, the Mac named `mini` | yes, with its identity: never run the old and new Mac on Tailscale at the same time |
| Benchmarks | Ardia, Dia, Zen, Helium, Aside, Firefox and Chrome, each opened once; macmon, ffmpeg, Python 3 | yes |

## Moving to a new Mac with Migration Assistant

1. On the old Mac: let running work finish and get pushed (`/tmp` doesn't move). Run `tools/build-mac/check.sh` and keep
   its output to compare with.
2. Stop the old Mac's own jobs so the two never both run them: `launchctl bootout gui/$(id -u)/com.sanskarthapa.aere.nightly`
   and `launchctl disable gui/$(id -u)/com.sanskarthapa.aere.nightly` (the second keeps it off after a restart and isn't
   copied), quit Tailscale and Claude and turn off their open-at-login.
3. Transfer: Migration Assistant on both Macs, ideally over a Thunderbolt cable. Bring the user account, applications,
   other files and folders, and computer and network settings.
4. On the new Mac: set the computer name, sign in to the Apple Account, follow the headless settings (FileVault off,
   automatic login, never sleep, Remote Login, Screen Sharing), open Tailscale, Claude (Remote Control on, open at login,
   privacy grants) and Xcode once.
5. Run `tools/build-mac/check.sh` from a Claude session until nothing is MISSING.
6. Prove it: `tools/unit.sh`, the full E2E suite, `tools/playtest/pt perm`, a release build that publishes nothing
   (`AERE_NOTARY_PROFILE=aere-browser-notary tools/make-aere-browser-dmg.sh`), then a restart with nobody touching it.
7. Keep the old Mac switched off but unwiped for a week, then erase it.
