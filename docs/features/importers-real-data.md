# Importers: Zen, icons, real-data verification

Owner's request (2026-12-05): add Zen as an import source, make every browser in the import list show an icon, and check the importers against the real browsers on this Mac without touching their data (Dev build only).

## 1. Zen

Zen is Firefox-based. `BrowserKind.zen` (family `.zen`) reads `~/Library/Application Support/zen/`:

| File | Use |
|---|---|
| `profiles.ini` | Profiles (same reader as Firefox, `firefoxProfiles(at:)`; the Install default comes first) |
| `Profiles/<x>/places.sqlite` | Bookmarks + history through the Firefox reader (`loadFirefox`, copy of the DB + `-wal`) |
| `Profiles/<x>/zen-sessions.jsonlz4` | Workspaces (Spaces) and pinned tabs (`BrowserImportFormats.zenSpaces`) |

`zen-sessions.jsonlz4` is mozLz4: 8-byte magic `mozLz40\0`, 4-byte little-endian size, one raw LZ4 block. `mozLz4Decompress` is hand written and bounds checked (declared size <= 64 MB, output never past the declared size, match offsets checked, sequences must end exactly at the size), so a damaged or hostile file only throws. Not Apple's Compression framework (its LZ4_RAW would need the same bounds checks and an output buffer sized from an untrusted header).

Session JSON (checked against the real file's key names only, never its contents): `spaces[]` (`uuid`, `name`), `groups[]` (`id`, `name`, `splitView`), `tabs[]` (`pinned`, `zenEssential`, `zenWorkspace`, `groupId`, `hidden`, `zenIsEmpty`, `entries[]`, `index`, `_zenPinnedInitialState.entry`).
- Each workspace becomes a Space (name <= 60 chars, one line; max 32 Spaces).
- A pinned tab goes into its workspace's pinned list; with a `groupId` it goes into a pinned folder named after the group. Its address is its remembered home (`_zenPinnedInitialState`), else the entry it shows. Hidden tabs, empty tabs, tabs of an unknown workspace and split-view groups are skipped. Max 20,000 tabs read; then `capped` limits to `bookmarkLimit` and folder depth.
- Essentials (`zenEssential`, shared by every workspace in Zen) go to an "Essentials" folder in the first Space.
- Open, unpinned tabs are not imported (same as Arc).
- A missing session file is normal (places only); a damaged one adds a problem note ("Zen's workspaces") and bookmarks + history still import.
- Not imported: Zen themes, live folders (`zen-live-folders.jsonlz4`), sync data, containers.

## 2. Icons

Cause of the missing icons: a tile's icon was the installed app's icon, found with ONE bundle id per browser (`NSWorkspace.urlForApplication(withBundleIdentifier:)`). This Mac has only Chrome, Safari and Zen installed, but data folders for Arc, Brave, Chromium, Edge, Vivaldi and Opera, so those browsers were offered without an app and the tile fell back to a faint sketched window that did not read as an icon. Channels (Chrome Beta, Firefox Developer Edition ...) were never looked up.

Now:
- `BrowserKind.bundleIdentifiers` lists every id (stable first) and `BrowserImporter.locateApp` tries them in order:

| Browser | Bundle ids |
|---|---|
| Safari | `com.apple.Safari`, `com.apple.SafariTechnologyPreview` |
| Chrome | `com.google.Chrome`, `.beta`, `.dev`, `.canary` |
| Arc | `company.thebrowser.Browser` |
| Brave | `com.brave.Browser`, `.beta`, `.dev`, `.nightly` |
| Edge | `com.microsoft.edgemac`, `.Beta`, `.Dev`, `.Canary` |
| Firefox | `org.mozilla.firefox`, `org.mozilla.firefoxdeveloperedition`, `org.mozilla.nightly` |
| Zen | `app.zen-browser.zen` (read from `/Applications/Zen.app`), `app.zen-browser.twilight` |
| Vivaldi | `com.vivaldi.Vivaldi`, `.snapshot` |
| Opera | `com.operasoftware.Opera`, `OperaNext`, `OperaDeveloper`, `OperaGX` |
| Chromium | `org.chromium.Chromium` |

- No installed app: `BrowserFallbackIcon` (Design-system tokens only): the browser's initial in New York italic inside a rough box with a checker shadow, seeded per browser. Never another company's logo. `OnboardingBrowserTile.iconSource` is `.app` or `.fallback`; every tile also draws its name.
- (2026-12-14, Sanskar) Browsers whose app isn't installed are no longer offered at all, so in the app every tile shows the real app icon and the fallback is only a safety net. (2026-12-24) Except Arc, which shut down: it is offered from its `StorableSidebar.json` after the app is deleted, with the fallback icon.
- Tests install nothing: `--import-installed-apps=<id>,<id>` (with `--import-home`) makes `<import home>/Applications/<id>.app` count as installed and turns on the installed-app requirement (only those browsers show); without it no browser is "installed" and every browser with data shows with the fallback icon.

## 3. Real-data verification (opt-in)

`RealBrowserImportE2ETests` (Suite/), run only with `tools/e2e.sh --slot N --real-import -only-testing:"Aere BrowserE2ETests/RealBrowserImportE2ETests"` (sets `TEST_RUNNER_AERE_REAL_IMPORT=1`, host sees `AERE_REAL_IMPORT=1`); otherwise it skips. Rules enforced in code:
- Refuses unless the host bundle id starts with `com.sanskarthapa.Aere-Browser.dev`, the flavor is dev, and the id is not the Release id.
- Only plain reads of the browsers' files (profiles, Bookmarks / Preferences / History, `StorableSidebar.json`, `places.sqlite`, `zen-sessions.jsonlz4`, Safari plist / History.db, plus `-wal` / `-shm` / `-journal`) into `/tmp/aere-real-import-<uuid>/home/`. Nothing is opened with SQLite, written, moved, deleted, locked or chmod-ed under a browser's folder; no browser is launched; the copy is deleted at teardown.
- The importers run against the copy, then the whole onboarding path imports into the test session's ephemeral `--ui-testing` storage.
- A folder macOS will not list (Safari, and in practice Chrome / Brave / Edge) is skipped as "needs Full Disk Access"; no prompt, no System Settings.
- Output is only `REAL-IMPORT <browser> found=… bookmarks=… folders=… history=… spaces=… pinned=… favorites=… ms=… problems=…`. No titles, URLs, profile or folder names anywhere; no snapshots.
- Sanity asserts: caps respected, folder depth bounded, no folder explosion, history dates within 1995..tomorrow, http(s) only, import < 60 s.

### Results on the owner's Mac (2026-12-05, counts only)

| Browser | Result |
|---|---|
| Safari | skipped, needs Full Disk Access |
| Chrome | skipped, needs Full Disk Access (folder is "Operation not permitted" to the test host) |
| Brave | skipped, same |
| Edge | skipped, same |
| Firefox | no data folder |
| Arc | found: 5 Spaces, 134 pinned tabs, 0 bookmarks, 0 history (no `User Data` folder), 3 ms |
| Zen | found: 4 bookmarks (2 folders), 4,643 history entries, 4 Spaces, 14 pinned tabs (all Essentials), 196-203 ms |
| Vivaldi / Opera / Chromium | folder exists, nothing to import |

The full onboarding path imported Arc and Zen into throwaway storage (4,643 history rows reached the store). Data stores left: 0.

Bug found: for Chrome / Brave / Edge the first run reported Brave, Edge "nothing to import" (a private folder looks empty from outside). Fixed in `BrowserImporter.load` (#522).

## 4. Tests

`ImportersSmokeE2ETests` (10): Zen spaces / pinned / essentials / home beats shown page; mozLz4 round trip and hostile input; 20k-tab cap; Zen detect + import through the tile (Spaces, pinned folder, "From Zen" folder, status text); no session file; damaged session; every tile has icon pixels in Light and Dark (apps found under channel ids) with snapshots `importers-tiles-{light,dark}.png`; no app installed, every tile is the fallback (`importers-tiles-fallback-{light,dark}.png`); bundle id table; an unlistable folder gives `permissionDenied`. `RealBrowserImportE2ETests` (1, opt-in). Plus `OnboardingSmokeE2ETests` (17) unchanged and passing.

Not tested: real app icons (`NSWorkspace` resolves a simulated empty `.app` to the generic icon, so tests only check that something is drawn), Chrome / Brave / Edge / Safari contents (blocked by macOS privacy), Firefox real data (not installed).

## 5. QA findings (adversarial pass)

`AdversarialImportersQAE2ETests` (19 tests, all pass, 0 data stores left). Bugs found and fixed (lessons #524-#527):

| Bug | Fix | Test |
|---|---|---|
| Unreadable file inside a listable folder named Safari in the permission answer | `load` re-throws `permissionDenied(browser.kind)` | `testUnreadableFilesInsideAListableFolderNameTheRightBrowser`, `testFullDiskAccessCardForAnUnreadableChromeFileAndRecordedPrivacyPress` |
| Duplicate workspace uuid doubled pinned tabs | duplicates skipped | `testDuplicateWorkspaceIDsDoNotDuplicatePinnedTabs` |
| `Path=` / `Path=/x` / repeated `Path` / unclean name in `profiles.ini` | empty components rejected, one profile per path, name sanitized | `testProfilesIniEdgeCases` |
| Link to a device (`/dev/zero`) as the session file would never end | regular file required | `testSessionFileThatIsAFolderALinkToADeviceOrHuge` |

Attacks that held (no change needed): every truncation of a valid mozLz4 file, declared size >= 2 GB / over the cap / wrong either way, offset 0 or before the start, match and length-extension overruns, 3,000 random corruptions; a valid stream of exactly 64 MB decodes (about 5 s in a Debug build, bounded; Release is much faster) and 64 MB + 1 or 70 MB is refused; 100,000-deep JSON arrays and 5,000-deep objects throw; wrong JSON types; 10,000 workspaces (32 kept), 22,000 pinned tabs (20,000 read, <= 5,000 per Space, parsed in 0.4 s); empty / 5,000-character / control / bidi / line-separator workspace and folder names; javascript: / data: / file: / ftp: / about: addresses dropped; tabs of missing workspaces dropped; `Path=../../etc`, absolute and nested-traversal profile paths refused; CRLF ini; a locked (`BEGIN EXCLUSIVE`) places.sqlite and a WAL database with committed-only-in-WAL and uncommitted rows (read from a copy, < 5 s, uncommitted row absent); a unreadable Chrome / Zen / Safari file shows the Full Disk Access card and the privacy press is recorded; 10 tiles with unique ids and labels, names fit the 104 pt card, Light / Dark / Reduce Motion, the replayed import list over a browser window; same Zen import twice then relaunch (see below); closing onboarding mid-import creates nothing; a second press while one import runs is ignored.

Behaviour to know (not changed, owner's call):
- A profile folder that is a symlink pointing outside the Zen folder is followed (the link is the user's own; `Path` itself can never leave the folder; only fixed file names are read, as copies).
- (Changed 2026-12-13, K4: the owner decided to dedupe.) Importing the same browser twice adds nothing the second time. The Zen Spaces are reused, their pinned tabs and the "From Zen" folder dedupe by address, and history merges by address. The summary reads "Nothing new to import from Zen. Already here: …". This still holds after a relaunch (`testImportRunsAreIdempotentSurviveClosingOnboardingAndIgnoreASecondPress`). Rules: `docs/features/onboarding.md` §4 "Importing again"; Chrome / Arc cases: `ImportersE2ETests.testImportingAgainSkipsWhatIsAlreadyHere`.
- The tile name is drawn at 13 pt without truncation; all ten English names fit with room to spare, a long localized name would need a shrink or tail truncation (names are not localized today).
- An unreadable `zen-sessions.jsonlz4` (permissions) is a "Zen's workspaces" note, not a Full Disk Access card, because places.sqlite already imported.
