# Installing Aere: the disk image window and the install card (2026-12-16)

Owner's pick (2026-12-16): option A of the mockups (https://claude.ai/artifact/4BpvbgoPca33J4Ca9mjvPg) for the disk
image window, without the bottom note, plus the in-app animations (C and D).

## The disk image window

`tools/make-aere-browser-dmg.sh` builds the dmg with dmgbuild instead of a plain `hdiutil create`:

- `tools/dmg/dmg-settings.py`: window 660×400 (bounds 660×428 with the title bar), no toolbar / sidebar / status bar,
  128 pt icons, 13 pt names. Aere Browser at (165, 200), the Applications link at (495, 200) (icon centres, where the
  drawn arrow starts and ends). `LICENSE.txt` and `Third-Party Notices.txt` stay on the disk at y = 560, below the
  visible area. The volume icon is the app's `AppIcon.icns` when present.
- `tools/dmg/background.png` + `background@2x.png`: rendered from `tools/dmg/background.html` by
  `node tools/dmg/render-background.mjs` (Playwright). dmgbuild combines them into one Retina TIFF. Commit both PNGs
  after changing the HTML.
- dmgbuild 1.6.5 (+ ds_store 1.3.1, mac_alias 2.2.2: the last versions that run on the system Python 3.9) are vendored
  as wheels in `tools/dmg/wheels` and installed offline, hash-checked (`tools/dmg/requirements.txt`), into a venv in the
  staging folder that is deleted with it. No Finder scripting, so no Automation prompt.
- Finder limits: the background is one still picture (no animation, no light/dark switch, no way to know the drag
  happened). In dark mode Finder may draw the names in white on the light paper: check on a real Mac after each change.

## The install card (`Aere Browser/Features/Install`)

Shown before anything else at launch; the browser (and first-run onboarding) starts when it goes
(`AppDelegate.applicationDidFinishLaunching` → `InstallGreeter.startIfNeeded`). Links that arrive meanwhile wait.

| When | Card |
| --- | --- |
| Opened from the disk image (`InstallLocation.current` = `.diskImage`, also through App Translocation) | "Aere is still on the disk image": Not now / Move to Applications |
| Move to Applications | bar fills while `InstallMover.copy` copies under a temporary name next to `/Applications/Aere Browser.app`, drops the quarantine flag, then swaps the new one in and trashes the older copy last (a failed step puts the old app back), then a shell waits for this process to quit, ejects the disk image and opens the copy with `--installed-from-disk-image`. A newer build of Aere already there (an old disk image opened after an update) is kept: nothing is copied, the hand-over opens it |
| The copy opened with `--installed-from-disk-image` | "Aere is in Applications": ink ring + red tick draw in, a burst of ink marks, Let's go |
| First launch from an Applications folder with no database yet | "Aere is installed" (same drawing); "Put away the disk image" when a mounted read-only volume still holds Aere |
| Copy failed (no permission, another Aere open from Applications, other) | "Aere couldn't move itself": Not now / Show the disk image |

- Shown once: `aere.install.celebrated` in the standard defaults. Updates (database exists) never show it.
- Return presses the main button (Move to Applications, Let's go, Show the disk image). Drag the card's paper to move it.
- Reduce Motion: the finished drawing, no movement.
- Never under the XCTest host or `--ui-testing`, except `--install-greeter=offer|installed` in Dev builds only
  (play-tests and screenshots: shows the card and fakes the move, copies nothing).
- A link that opens Aere before launch finishes skips the card; links that arrive while it is up wait for it.
- Identifiers: `aere.install.card` (window), `aere.install.move`, `aere.install.later`, `aere.install.continue`,
  `aere.install.eject`, `aere.install.show`, `aere.install.progress`, `aere.install.check`.
- Tests: `Aere BrowserUnitTests/Install/InstallUnitTests` (location rule incl. translocation, which card shows, the
  copy into a fake Applications folder with quarantine removal, a read-only Applications folder, the hand-over script).
