# M8 — First-Run Onboarding

The first time Aere opens, a separate onboarding window plays a short hand-drawn introduction. It explains Spaces, Split View, Peek and Little Arc. It then offers to import bookmarks and history from other browsers on the Mac, and to set a few preferences. When you finish or skip, it hands over to the real browser window.

Everything is AppKit and Core Graphics, drawn in the Scribble style (see `logo-and-design-system.md`). There is no `WKWebView` in onboarding and nothing goes to the network.

Code: `Aere Browser/Features/Onboarding/` (11 files). Tests: `Aere BrowserE2ETests/Smoke/OnboardingSmokeE2ETests.swift` (17 tests), `Smoke/OnboardingDemoVideoE2ETests.swift` (opt-in video), `Harness/OnboardingFixtures.swift`, `Harness/OnboardingTestSupport.swift`.

---

## 1. Files

| File | What it holds |
|---|---|
| `OnboardingTimeline.swift` | `OnboardingClock` (`SystemOnboardingClock`, `ManualOnboardingClock`), `OnboardingScene` (ids, intro durations), `OnboardingTimeline` (current scene, local time, page-turn transition, exit flourish) |
| `OnboardingPainter.swift` | `OnboardingEase` (segments, the pen curve), `OnboardingPainter` (partial ink strokes, typed and written text, checker shadows, caret, small boxes), `OnboardingStage` (1200×720 stage scaled into the view) |
| `OnboardingArt.swift` | The drawings for each scene, the caption (typed title + written body), and the exit flourish. Pure functions of `(scene, localTime, state)` |
| `OnboardingViews.swift` | Canvas, `OnboardingButton`, swatches, progress pips, bottom bar, browser tiles, import status line, notice card, Customize preview, demo pointer |
| `OnboardingPanels.swift` | `OnboardingImportPanel` and `OnboardingCustomizePanel` (real controls laid over the stage) |
| `OnboardingWindowController.swift` | `OnboardingWindow` (key handling), `OnboardingRootView` (layout), `OnboardingWindowController` (navigation, ticking, import runs, Customize handlers, test hooks) |
| `BrowserImporter.swift` | Detection and reading of other browsers' data (all `nonisolated`, run in a detached task) |
| `BrowserImportFormats.swift` | Parsers: Chromium JSON / SQLite / Preferences, Firefox `places.sqlite`, Safari plist / `History.db`, Arc `StorableSidebar.json`, Netscape HTML |
| `AereSettings.swift` | `SearchEngine`, `AereSettings` (onboarding flags, search engine, always-reduce-motion), stored in the launch's `UserDefaults` suite |
| `AereSettingsPane.swift` | The Settings window's content (`AereSettingsPaneView`, AppKit) |
| `OnboardingDemoRecorder.swift` (now `Aere BrowserE2ETests/Harness/`, not in the app) | Off-screen H.264 recorder for the demo video |

Changed elsewhere:
- `Aere_BrowserApp.swift`: launch flags, `presentOnboarding(replay:startAt:)`, `onboardingDidFinish`, URL queueing, `requestDefaultBrowser()`.
- `Workspace.swift`: `importBookmarks(_:folderName:into:)`, `importPinned(_:into:)`, `importSpaces(_:)`.
- `AereStore.swift`: `importHistory(profileID:entries:) async -> Int`.
- `CommandBarController.swift`: commands "Import from Another Browser" and "Replay Onboarding"; searches use `AereSettings.shared.searchTemplate`.
- `AereTheme.swift`: `reduceMotion` also honours "Always reduce motion".
- `ScribbleControls.swift`: `ScribbleNSButton` is no longer `final` (lesson #71).

---

## 2. When it shows

`AereAppController.launch()` checks whether `aere.sqlite` existed *before* the store opened, then calls `wantsOnboarding(databaseExisted:)`:

1. `--skip-onboarding` → never.
2. `--show-onboarding` → always (as a first run).
3. Under the XCTest host → never, unless `--onboarding-if-needed` is passed.
4. Otherwise `AereSettings.shouldShowOnboarding(databaseExisted:)`: `!onboardingCompleted && (!databaseExisted || onboardingPending)`.

- **Fresh install** (no database): it shows.
- **Existing user** (a database from before M8): it does not show. They can replay it from the Command Bar ("Replay Onboarding") or Settings.
- **Interrupted first run**: `aere.onboarding.pending` is set when a first-run onboarding opens and cleared when it completes. If the app quits during onboarding, it shows again next launch even though the database now exists.
- **Completed** (`aere.onboarding.completed`): set when a first-run onboarding finishes or is skipped.

Both flags live in the launch's defaults suite. Under tests that is the isolated `…uitest.<uuid>` suite, so `relaunchSession(storageID:)` sees them persist (`testFirstLaunchFlagPersistsAcrossRelaunch`).

**Links never get lost.** During a first-run onboarding, `openBrowserWindow(urls:)` and `handleExternalURLs` queue http/https URLs on the controller instead of opening a window. A "A link is waiting" card (`aere.onboarding.pendingLinkBanner`) shows the count, with **Open It Now** (skips to the browser). The queued URLs open as tabs when onboarding ends. Refused schemes are still recorded and dropped, as before.

**Replay** (`presentOnboarding(replay: true, startAt:)`): opens over the current browser window, applies Customize choices to that window's current Space, and closes without opening another window. "Import from Another Browser" (Command Bar, Settings) is a replay that starts at the import scene.

---

## 3. Scenes and timing

One timeline drives everything. `OnboardingTimeline` stores the scene's start time from an `OnboardingClock`. The canvas computes `localTime = now − sceneStart` inside `draw(_:)` and draws that frame (the same rule as lesson #13). `cacheDisplay` therefore always captures "now", and a `ManualOnboardingClock` makes every frame reproducible.

| # | Scene (`--onboarding-scene=`) | Intro | What is drawn |
|---|---|---|---|
| 1 | `welcome` | 6.4 s | The "Window" mark draws itself (0.3–2.3 s, `AereBrowserMarkView` geometry), boils once, the red cursor leaves the window and glides down. "Aere" is written in New York italic 112 pt (4.05–4.95 s), an ink swash underlines it, and "Untangle the web." is typed with the red caret |
| 2 | `spaces` | 4.6 s | A sketched browser window. The Space dots switch twice (blue at 2.5 s, green at 3.7 s); each switch wipes the sidebar and recolours the frame |
| 3 | `split` | 3.8 s | The page splits into two panes (1.15 s), then three (2.45 s), with dividers drawn in |
| 4 | `peek` | 3.9 s | The pointer shift-clicks a link (1.1 s), a loop circles it (1.75 s), and the Peek card pops over a hatched page (2.15 s) |
| 5 | `littleArc` | 3.9 s | A chat card with a link. An arrow is drawn to a small window that pops in (2.45 s) with "Open in Space" |
| 6 | `import` | 2.2 s | Title and body, then the import panel (§4) |
| 7 | `tabs` | 1.9 s | "Where do you like your tabs?": two pictures, left and top (`TabsPlacePicker`, `aere.onboarding.tabsPlace.left/top`, see `tabs-on-top.md`). Left is marked; going on without a pick changes nothing |
| 8 | `customize` | 1.9 s | Title and body, then the Customize panel (§6) |
| 9 | `agents` | 1.9 s | Only when it was ticked in Customize: the coding agents to use in Aere |
| 10 | `done` | 2.8 s | A disc, a loop and a tick, a burst, "You're all set.", and tags for what was chosen and imported |

- **Captions:** the title is typed at 0.034 s per character with the red caret at its end (the one accent). Body lines are written in after it.
- **Between scenes:** a page turn (0.72 s, the pen ease curve). The scene on top is a sheet of paper that slides sideways, with a hand-inked right edge and a hard checker shadow 10 pt down and right (the Scribble light direction).
  - Going forward, the old sheet, frozen at the frame it was left on (`Transition.fromTime`), slides off to the left and uncovers the new scene, which is already drawing underneath.
  - Going back, the earlier scene slides in from the left over the current one.
  - It replaced an earlier marker wipe (`ScribbleWipeShape`) whose edge was paper over paper and hard to see.
- **Exit:** a 1.25 s flourish. The paper card shrinks into a window outline, then the real browser window opens in the same frame.
- **Panels** (import, tabs, Customize) appear once a scene has settled and `localTime ≥ 0.8 s` (at once under Reduce Motion). They hide during page turns and the exit. Each panel centres its content vertically in its area, so the lower third of the window isn't left empty.
- **Frame rate:** a `Timer` ticks at 1/30 s while anything moves (a scene intro, a wipe, an import, the exit). At rest it ticks at 0.265 s, only for the caret blink. It stops entirely when the window is occluded (outside tests), under Reduce Motion at rest, and with the manual clock.
- **Reduce Motion** (system setting, `--reduce-motion`, or "Always reduce motion"): `localTime` is pinned to the scene's finished time, so each scene is a still of its last frame. Scene changes are 0.3 s crossfades, and the caret does not blink. It switches live when the setting changes (`settingsDidChange`).

**Controls:** Skip, Back, Next / Get Started / Start Browsing, progress pips (`aere.onboarding.progress`, value "N of" how many scenes there are), and Scribble traffic lights. Closing the window counts as Skip (with the flourish).

**Keyboard:**
- Return = Next, unless a text field is being edited or keyboard navigation is on a button (then Return presses that button). Esc = Skip. ← / → = Back / Next.
- Tab / ⇧Tab walk every visible focusable control, top to bottom then left to right (`focusableViews()`, lesson #72). Next has focus at the start.
- After Tab is used, the focused button gets a red hand-drawn focus loop. A mouse click turns the loops off again. Space or Return presses the focused button.

---

## 4. Import

### Detection
`BrowserImporter.detect(sources:)` runs in `Task.detached`. A browser counts as found when its app is installed AND its data folder exists under `ImportSources.home` (an installed but never-used browser has nothing to import; a data folder without the app is usually a leftover and is not offered: `ImportSources.requiresInstalledApp`, on in the app, and in tests when `--import-installed-apps` is given). Arc is the exception (2026-12-24): it shut down on 2026-12-22 and people delete the app, so it is offered as long as its `StorableSidebar.json` is there (`BrowserKind.offeredWithoutApp`), with the drawn icon. The app is looked up under every bundle id with `NSWorkspace.urlForApplication(withBundleIdentifier:)`, then in `/Applications` and `~/Applications` (`InstalledApps`, one folder level deep) for apps Launch Services doesn't know yet. With none found, the note offers "Import a bookmarks file…". Tiles (`aere.onboarding.browser.<kind>`) use the installed app's icon: `NSWorkspace.urlForApplication(withBundleIdentifier:)` finds the app and `NSWorkspace.icon(forFile:)` gives its icon. Under tests (fixture homes without `--import-installed-apps`), or if an app's icon can't be read, the fallback is drawn instead: the browser's initial in New York italic in a rough box (`BrowserFallbackIcon`). The first browser found is chosen.

**Where data is read from.** Under tests it comes from `--import-home=<path>` (a generated fake home). Without that flag, the test host uses a non-existent `/tmp/aere-no-import-home-<storageID>`. **Tests never read the real `~/Library`.** The app uses the real home folder.

### Formats

Paths are relative to the home folder.

| Browser | Data folder | Bookmarks | History | Also |
|---|---|---|---|---|
| Chrome | `Library/Application Support/Google/Chrome` | `<profile>/Bookmarks` JSON: `roots.bookmark_bar` at the top level, `roots.other` → "Other Bookmarks", `roots.synced` → "Mobile Bookmarks" | `<profile>/History` SQLite: `urls` where `hidden = 0` and `last_visit_time` (µs since 1601) is in the window | Profiles from `Local State` → `profile.info_cache` (name per folder); default engine from `<profile>/Preferences` → `default_search_provider_data.template_url_data`. Open tabs (2026-12-19) from the newest `<profile>/Sessions/Session_<time>` (or an old browser's `Current Session`), Chromium's "SNSS" command log, replayed like Chromium's own session restore (`BrowserImportFormats.chromiumTabs`; see below). Also Brave, Edge, Vivaldi, Opera and Chromium |
| Brave | `…/BraveSoftware/Brave-Browser` | as Chrome | as Chrome | as Chrome |
| Edge | `…/Microsoft Edge` | as Chrome | as Chrome | as Chrome |
| Vivaldi | `…/Vivaldi` | as Chrome | as Chrome | as Chrome |
| Opera | `…/com.operasoftware.Opera` | as Chrome. Opera 142 keeps its profile in `Default` like Chrome; older versions keep one profile in the data folder itself (told apart by `Default/Preferences`, `History` or `Bookmarks`) | as Chrome | — |
| Chromium | `…/Chromium` | as Chrome | as Chrome | as Chrome |
| Arc | `…/Arc` | `StorableSidebar.json`: `sidebar.containers[*].spaces` and `items`. Each Space's `newContainerIDs` (else the older `containerIDs`) alternate kind and id; the `pinned` container's `childrenIds` are tabs (`data.tab.savedURL`, title) and folders (`data.list`). These become **Spaces with pinned tabs**, not a bookmarks folder. `topAppsContainerIDs` alternates an Arc profile and the container of its Favorites: every profile's become Aere Favorites (2026-12-24; not yet tried on a real Arc folder) | `User Data/<profile>/History` (Chromium) | `User Data/<profile>/Bookmarks` if present; engine from `Preferences` |
| Firefox | `…/Firefox` | `<profile>/places.sqlite`: `moz_bookmarks` ⋈ `moz_places`. Toolbar contents at the top level, then "Bookmarks Menu", "Other Bookmarks", "Mobile Bookmarks"; tags and separators skipped | `moz_places` where `hidden = 0`, `visit_count > 0`, `last_visit_date` (µs since 1970) after 1995, web addresses only | Profiles from `profiles.ini` (relative `Path=` only; absolute paths are ignored, so a crafted file can't point outside the folder). Open and pinned tabs from the newest of `sessionstore.jsonlz4` / `sessionstore-backups/recovery.jsonlz4` (mozLz4), as "Pinned Tabs" and "Open Tabs" folders at the top of "From Firefox", tab groups (`windows[*].groups` + tab `groupId`) as folders inside, saved groups (`savedGroups`) in "Saved Tab Groups" (container tabs come over as plain tabs; closed windows aren't read). Default engine from `search.json.mozlz4` → `metaData.defaultEngineId` (2026-12-19). A keyword search bookmark (one with a `moz_keywords` row, or `SHORTCUTURL` in an exported file; `…?q=%s`) keeps its search page with the `%s` dropped. Firefox's own `place:` queries ("Most Visited") are dropped without being counted |
| Safari | `Library/Safari` | `Bookmarks.plist` (binary): the Favourites bar (`BookmarksBar`) at the top level, the menu and other lists as folders; Reading List and the History proxy skipped | `History.db`: `history_items` joined with their latest `history_visits` (`visit_time` in seconds since 2001). The title comes from the latest visit | Needs Full Disk Access (§5) |
| File | any `.html` | Netscape `<!DOCTYPE NETSCAPE-Bookmark-file-1>`: `<DT><H3>` folders and `<DT><A HREF>` links. A tolerant scanner (case-insensitive tags, entities decoded), not an HTML parser | — | Via "Import a bookmarks file…" |

**Limits, applied on every path:**
- History: **no age limit** (only visits after 1995), at most **50 000** entries, most recent first. (Until 2026-12-19: last 90 days and 10 000 entries, which silently dropped a long-time Firefox user's older history.)
- **Open tabs** (2026-12-19, "battle tested" ask): the Chrome-based browsers, Firefox and Dia (Arc and Zen bring their pinned tabs as Spaces; Safari none). They land at the top of "From <Browser>": "Pinned Tabs", then "Open Tabs" (with a "Window 1", "Window 2"… folder each when there are several windows), a tab group being a folder of its tabs where its first tab sits ("Unnamed group" without a name), and Firefox's "Saved Tab Groups". Each address once per folder. Chromium session files: header `SNSS` + int32 version (1 and 3 read; 5 is encrypted with the browser's Keychain key, and 2 and 4 were earlier encrypted formats, so `tabsLocked` and the summary says "Left in Chrome: the open tabs (Chrome keeps them encrypted)". Chrome 158 writes each session twice, plain in `Sessions/` and as format 5 in `Sessions_Encrypted/`; only when the encrypted one is the sole current file are the tabs left behind. A format 3 file without the 255 marker is still being rewritten and is passed over for the next newest, like Chromium's `FindLastSessionFile`; `Current Session` is read only when there's no `Sessions` folder), then commands of uint16 size, uint8 id, contents. Read: 0 tab→window, 2 tab order, 5/11/24 pruned navigations, 6 navigation (pickle: tab, index, URL, UTF-16 title), 7 shown navigation, 9 window type (normal windows only, so pop-ups and app windows drop out), 12 pinned, 16/17 closed tab/window, 25 tab→group, 27 group title. Unknown commands are skipped; a broken known one ends the replay (as Chromium does), a cut-off last command too. Up to 10,000 tabs per file (`maxTabs`) and 1,000 navigations per tab, the rest counted. Arc and Dia keep tabs their own way, so their Chromium session files aren't read.
- **Real-browser check** (2026-12-21, `tools/import-fill/`): Chrome 159, Brave, Edge, Vivaldi 8.3, Opera 142, Chromium 162, Firefox 162 and Zen 1.27 were filled through their own APIs and imported.
  - Vivaldi numbers Chromium's session commands from 25 up two higher, after two of its own (`hasVivaldiNumbering`).
  - Opera ends a session rewrite with an empty 252 and uses 255 for its own tab data, so only an empty 252 or 255 counts as the marker.
  - Chromium 162 writes bookmarks only as `EncryptedBookmarks2` (`v11`, the browser's Keychain key) and sessions only in `Sessions_Encrypted`. Aere doesn't decrypt, so `bookmarksLocked` makes the summary say "Left in Chromium: the bookmarks (Chromium keeps them encrypted)". When an older plain `Bookmarks` file is more than ten minutes behind, it says "newer bookmarks". Chrome 159, Brave, Edge, Vivaldi and Opera still write both.
- **The summary says what stayed behind** (2026-12-19): "Left in Firefox: 20 older history entries and 3 bookmarks that aren't web pages." (`OnboardingWindowController.leftOut`, from `BrowserImportPayload.historyLeftOut` / `nonWebBookmarksLeftOut` / `bookmarksPastLimit`; tabs past the bookmark limit count there too). History is written in transactions of 2,000 (`AereStore.historyImportChunk`) so the store stays responsive during a 50,000-entry import.
- Bookmarks: at most 5 000 links. Folders deeper than 8 levels are flattened into their parent at the limit.
- Only http/https links are kept. `chrome://`, `file:`, `javascript:` and similar are dropped, and so are folders that end up empty.
- Bookmark JSON and plist files over 64 MB are refused.

**Locked databases:** browsers keep their SQLite open. `copyDatabase` copies the file plus its `-wal`, `-shm` and `-journal` companions into a private temporary folder, reads the copy (the original is never opened), and deletes the folder when the import ends.

**Never imported:** passwords (`Login Data`, `logins.json`, `key4.db`, Keychain), cookies, credit cards and autofill (`Web Data`, `formhistory.sqlite`), and sessions or open tabs. Those files are never opened. (Exceptions, read from their session files: open and pinned tabs and tab groups from Firefox and the Chrome-based browsers, Zen's workspaces and pinned tabs, Dia's open tabs, Arc's pinned tabs. Firefox tabs hidden by tab-group extensions and closed windows are not read.) The panel says so in a permanent line (`aere.onboarding.privacyNote`): "Passwords, cookies and credit cards are never imported: they stay in your password manager and Keychain." The reason: Aere has no encrypted credential store of its own, and copying secrets out of another browser's protected storage is exactly what we don't want a browser to do quietly.

### Where imported data goes (main actor, through `Workspace`)
- **Bookmarks** → one pinned folder **"From Chrome"** (or "From Firefox", …; "Imported Bookmarks" for a file) at the end of the target Space's pinned items. Links become **unloaded** pinned tabs, so no web view exists until one is selected. Sub-folders keep their structure and start collapsed.
- **Arc / Zen** → `Workspace.mergeImportedSpaces`: one Space per Arc Space or Zen workspace (themes rotate) with its pinned tabs and folders, in the target Space's profile.
- **Arc's Favorites** → `Workspace.importFavorites`: Favorites of the target Space's profile, after the ones already there. A folder in them is flattened, and an address (`importKey`) that is a Favorite already is not added again. At most 24 come as tiles, which don't scroll; the rest go into a pinned "More Favorites" folder in the first imported Space. The summary counts the tiles ("3 favorites") and the ones in that folder with the pinned tabs. A page of Arc's own (`arc://…`) is left out, as from its pinned tabs.
- **Names given in Arc** (an item's own `title`, null until the tab is renamed) → the tab's name in Aere, as Rename Tab… gives one (`nameImported`), so the page's title doesn't replace it.
- **History** → `AereStore.importHistoryCounting(profileID:entries:)` in one transaction, for the target Space's profile. History is one row per address. The frecency key is `log2(visits) + lastVisit / halfLife`, so imported pages rank like pages visited in Aere. When Aere already knows a URL, it keeps the larger visit count, the later visit and the larger key.

### Importing again (K4, owner's call 2026-12-13: dedupe)
Importing the same browser again (from onboarding or Settings ▸ "Import from Another Browser…", which replays this step) adds only what is missing:
- **Bookmarks (changed in the beta 26 review: no title matching, fragments kept):** every import has a source: the browser profile (`chrome/Default`) or the bookmarks file (`file/<its path>`). Each pinned folder an import makes is remembered with its source and its place in that source (`Workspace.importedFolderOrigins`, `meta` key `imported_folder_origins`, JSON `{folder id: {source, path}}`; a path step is the folder's lower-cased name and which same-named sibling it is, `work#0` / `work#1`; an imported Space's folders start with `space:<name>`). Importing the same source again reuses exactly those folders, even renamed; a folder is never found by its title, so a folder the person made called "From Chrome", one another source made, or a second bookmarks file's "Imported Bookmarks" is never merged into (the new top folder gets a free name: "From Chrome 2", "Imported Bookmarks 2"). Two sibling source folders both called "Work" stay two. A link is skipped only against rows that were already in that folder before this import started, once per such row: two identical links in one source folder are both kept (and a re-import adds neither; removing one brings back exactly one). Addresses are compared with `Workspace.importKey`: scheme and host lower-cased, default port and one trailing "/" dropped, **the fragment kept** (`mail/u/0/#inbox` and `#sent`, or an app's `#/a` and `#/b`, are different bookmarks). The same address in a different folder is still imported. New rows go after the folder's last row. A browser's first profile imports into "From Chrome"; another profile gets its own "From Chrome (Work)". Folders imported before this change have no record, so the first re-import after updating makes a new "From Chrome 2" once.
- **History:** a second import never adds visits, because each address keeps the larger count. An entry that changes nothing counts as "already here".
- **Spaces:** a Space made by an import is remembered with its source browser and its name there. They are stored in the `meta` key `imported_space_origins` as JSON `{space id: {source, name}}`, so no schema change was needed. The source includes the browser profile (`chrome/Default`). Importing that browser profile again into the same Aere profile reuses the Space, even after a rename, and adds only the missing pinned tabs (same rules as bookmarks). A Space of the person's own with the same name is never used. Two same-named Spaces in one import stay two, and importing them again sends each back into its own Space (a Space reused once in an import is not reused again for the next entry). A deleted imported Space (or a deleted profile's) is forgotten and made again. Spaces imported before this change have no record, so the first re-import after updating still makes "Research 2" once.
- **Favorites:** compared with all Favorites of the Aere profile, by address, so the person's own count too.
- **Passwords** are not read by this importer. The separate CSV "Import Passwords…" already compares with what is saved ("N new, M already saved") and asks before replacing a different password.
- **Search engine** → if the browser's default maps to one of Aere's engines (`SearchEngine.matching(host:)`), it becomes the choice immediately. Customize shows it preselected and the user can change it.

### Progress and results
`aere.onboarding.importStatus` states:
- **running:** an ink bar fills. Its progress is time-based over `importPace` (1.1 s in the app, 0 under tests) and holds at 90 % until the real result arrives.
- **done:** a tick just before the centred summary, e.g. "Imported 4 bookmarks and 4 history entries from Chrome." or "Imported 2 Spaces with 4 pinned tabs and 2 history entries from Arc." When some of it was already in Aere, the line also says so: "Imported 1 bookmark from Chrome. Already here: 3 bookmarks and 4 history entries." If nothing was added: "Nothing new to import from Chrome. Already here: 4 bookmarks and 4 history entries."
- **failed:** "Failed: …". A malformed or empty profile fails with a message, nothing is half-imported, and onboarding carries on.

Under the current state, summaries of earlier imports from this run are listed newest first, in small secondary ink with a tick each (`OnboardingImportStatusView.earlier`): as many as fit above the privacy note, the oldest dropping off (2026-12-21: after eight imports in one sitting they used to run over the note and off the window). Importing a second browser therefore doesn't erase the first browser's result.

A profile picker (`aere.onboarding.importProfilePicker`) appears only when a browser has two or more profiles.

**"Import a bookmarks file…"** opens an `NSOpenPanel` as a sheet on the onboarding window (`.html` only), never an app-modal panel. Under tests, `importFileResponder` answers instead and no panel is ever shown.

---

Zen, the icon lookup under every channel bundle id (with a drawn Scribble fallback instead of the sketched window described above) and the opt-in check against real browser data are in `docs/features/importers-real-data.md`.

## 5. Safari and Full Disk Access

Without Full Disk Access, macOS refuses even to list `~/Library/Safari` (EPERM). `BrowserImporter.readFile` / `copyDatabase` map EPERM, EACCES and Cocoa's no-permission errors to `BrowserImportError.permissionDenied(.safari)`. The panel then replaces the status line with a card (`aere.onboarding.fullDiskAccessCard`) that explains why and offers:
- **Open Privacy Settings** (`aere.onboarding.openPrivacySettingsButton`): opens `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`. Under tests it is only recorded (`openedSystemURLs`).
- **Try Again** (`aere.onboarding.retryImportButton`): runs the import again.

Aere never asks for Full Disk Access up front. Other browsers' folders can need it too: macOS can keep `~/Library/Application Support/<browser>` private from other apps (seen for Firefox on macOS 27 in the 2026-12-19 import test, and for Chrome, Brave and Edge before). The card then names that browser ("Firefox needs your permission", `OnboardingImportPanel.permissionTitle(for:)`; until 2026-12-19 it always said Safari). A browser found while its folder was private has no profiles; the import reads them again when it runs, so Try Again after the grant imports the right profile.

**How it's tested:** the fake home's Safari folder is `chmod 000` (`FakeBrowserHome.lockSafari()`), which yields EACCES, the same path as a real TCC refusal (lesson #75). `unlockSafari()` and Try Again then import. A real TCC prompt and grant are **not** tested.

---

## 6. Customize

All choices apply live (the preview, `aere.onboarding.customizePreview`, follows each change) and persist.

| Control | id | Applies to | Stored in |
|---|---|---|---|
| Space name | `aere.onboarding.spaceNameField` | target Space (`Workspace.updateSpace`) | `spaces` table |
| Space colour (5 themes) | `aere.onboarding.spaceColor.<theme>` | target Space | `spaces` table |
| Profile name | `aere.onboarding.profileNameField` | the target Space's profile (`Workspace.renameProfile`) | `profiles` table |
| Search engine: Google, DuckDuckGo, Bing, Kagi, Ecosia, Brave Search | `aere.onboarding.searchEngine.<raw>` | Command Bar and Little Arc searches | `aere.searchEngine` default |
| Block ads and trackers | `aere.onboarding.contentBlockingToggle` | every Space (M6 content blocking) | the M6 per-Space setting |
| Show search suggestions as you type (on) | `aere.onboarding.searchSuggestionsToggle` + note `aere.onboarding.searchSuggestionsNote` (what is sent and to which engine; follows the engine chips) | Command Bar suggestions | `aere.searchSuggestions.enabled` |
| Use on-device AI (off) | `aere.onboarding.aiToggle` + `aere.onboarding.aiNote` | Settings ▸ AI master switch | `aere.ai.enabled` |
| Make Aere your default browser | `aere.onboarding.defaultBrowserButton` | `NSWorkspace.shared.setDefaultApplication(at:toOpenURLsWithScheme:)` for http and https; macOS asks the user to confirm | — |

- **Removed (2026-12-10, #1410):** "Always reduce motion" (`aere.onboarding.reduceMotionToggle`). Aere already follows the macOS Reduce Motion setting; the switch stays in Settings ▸ Appearance. The form's gaps were tightened so it fits the panel with two rows of search chips (the test checks every control lies inside the panel).
- **Search template:** `AERE_SEARCH_URL_TEMPLATE` (the tests' fixture search) still wins over the chosen engine.
- **Default browser:** it is never set automatically, only from this button or the Settings button. Under tests the request is counted (`defaultBrowserRequests`, `AereAppController.defaultBrowserRequestCount`) and the system call is skipped.

**Settings** (`AereSettingsPaneView`, `aere.settingsPane`) reads and writes the same values:
- Search engine picker (`aere.settings.searchEngine`).
- Content blocking and always-reduce-motion toggles.
- Default browser button.
- "Import from Another Browser…" and "Replay Onboarding" (`aere.settings.importButton`, `aere.settings.replayOnboardingButton`).

---

## 7. Demo video

`OnboardingDemoRecorder` writes `dist/onboarding-demo.mp4` (gitignored, never committed). Run it with:

```bash
TEST_RUNNER_AERE_RECORD_ONBOARDING_DEMO=1 xcodebuild test \
  -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -destination "platform=macOS" \
  -only-testing:"Aere BrowserE2ETests/OnboardingDemoVideoE2ETests" -derivedDataPath /tmp/aere-dd
```

Without the variable, the test is skipped, so the normal suite never writes into the repository.

**How it works:**
- It runs in the test host against a fake home with Chrome and Arc, on the manual clock, in Light appearance. Nothing appears on the desktop and no screen-recording permission is needed.
- The window is resized to 1440×900 pt.
- **Each frame:** the clock advances 1/30 s → `controller.tick()` → `rootView.cacheDisplay(in:to:)` into a 2880×1800 sRGB-tagged `NSBitmapImageRep`. The bitmap is drawn into a BGRA `CVPixelBuffer` and appended to `AVAssetWriter` (H.264 High, 9 Mbit/s, BT.709 tags, keyframe every 2 s).
- A drawn pointer (`OnboardingPointerView`) glides on an eased arc to the **real** controls and presses them with `performClick`. The import, Customize changes and window hand-over are therefore real.
- The script waits for the real import result (read off the main actor) before moving on.
- **The end:** after the exit flourish, the real browser window's content is captured with a 12-frame crossfade from the last onboarding frame, and held for 2.8 s.

**Script** (the scene marks come from a recorded run):

| Video time | Scene | What happens |
|---|---|---|
| 0.00 | welcome | Mark, wordmark, tagline; the pointer arrives and clicks Get Started |
| 6.63 | spaces | Space switching; Next |
| 12.63 | split | Two, then three panes; Next |
| 17.70 | peek | Shift-click, Peek card; Next |
| 22.87 | littleArc | Link to Little Arc; Next |
| 28.03 | import | Chrome and Arc found. Import from Chrome (progress, summary). Choose Arc, import (progress; the Chrome summary is listed underneath, then the Arc summary). Next |
| 40.53 | customize | Type "Studio" as the Space name (a red caret follows the text), pick green, pick Kagi (the Chrome import had switched the engine to DuckDuckGo). Next |
| 48.73 | done | "You're all set." with tags; Start Browsing |
| 54.33 | browser | Crossfade into the browser window: the green "Studio" Space with the "From Chrome" folder and Arc's Spaces in the dots |

Result: **57.1 s, 1 714 frames, 2880×1800, 30 fps, about 15.5 MB.** Recording takes about 47 s.

**Script rules:**
- In the story scenes the pointer only appears for the click on Next. It sets off 0.45 s before the scene's drawing ends, so there is no dead air.
- The Peek scene's own drawn pointer fades out (3.0–3.45 s) once the card has landed, so the two pointers are never on screen together.
- `cacheDisplay` doesn't draw the field editor's insertion point, so while "typing" the recorder draws a red caret after the text (`OnboardingPointerView.caret`): steady while typing, then one blink.

**Checking for dead stretches:** `ffmpeg -i dist/onboarding-demo.mp4 -vf "freezedetect=n=-70dB:d=1.0" -f null -`. At that threshold the pointer moving counts as still. The remaining runs of more than 1.5 s are the pointer travelling to a button, or deliberate holds on the import summaries and "You're all set."

The test also checks the result by reading the file back with `AVURLAsset`: track size and duration, the scene order, and the Space, colour and engine afterwards. It extracts 19 frames with `AVAssetImageGenerator` (zero tolerance) to `/tmp/aere-e2e-snapshots/m8-video-frame-NN-<scene>-<offset>.png`.

---

## 8. Launch flags and test hooks

| Flag | Effect |
|---|---|
| `--show-onboarding` | Show onboarding as a first run (even under tests or with a database) |
| `--skip-onboarding` | Never show it |
| `--onboarding-if-needed` | Under the test host, apply the real first-launch rule instead of "never" |
| `--onboarding-scene=<id>` | Start at a scene (`welcome`, `spaces`, `split`, `peek`, `littleArc`, `import`, `customize`, `done`) |
| `--onboarding-manual-clock` | Use `ManualOnboardingClock`; tests and the recorder move it with `controller.advance(by:)` |
| `--import-home=<path>` | Read other browsers' data from this folder instead of the home folder |
| `--reduce-motion` | (existing) Reduce Motion for the whole app, onboarding included |

**Hooks on `OnboardingWindowController`:**
- `openedSystemURLs` and `defaultBrowserRequests`: recorded and never acted on under tests.
- `importFileResponder`: answers "Import a bookmarks file…" without a panel.
- `importPace`: the minimum time progress is shown.
- `detectedBrowsers`, `importSummaries`, `lastImportFailure`, `pendingURLs`, `outcome`, `isComplete`.

**Test helpers** (`Harness/OnboardingTestSupport.swift`):
- `launchOnboarding(storageID:scene:liveClock:extraArguments:)`: Light appearance, manual clock.
- `settle`, `completeExit`, `press`, `sendKey`, `waitForImport`, `waitForDetection`, `pinnedTitles`, `pinnedFolder`, `countPixels`.

**Fixtures** (`Harness/OnboardingFixtures.swift`): `FakeBrowserHome` builds `/tmp/aere-import-home-<uuid>/Library/…` with:
- **Chrome:** two profiles, a `Bookmarks` JSON, and `History`, including a non-bookmarked visit, a visit older than 90 days, a `chrome://` row and a hidden row. `Preferences` sets DuckDuckGo.
- **Arc:** two Spaces, a pinned folder, and history.
- **Firefox:** `profiles.ini`, including an absolute-path profile that must be ignored, and `places.sqlite`.
- **Safari:** a binary `Bookmarks.plist` with a Reading List, and `History.db`.
- **Malformed and empty profiles:** a malformed Brave profile and an empty Edge profile.
- **A Netscape bookmarks file.**

---

## 9. Accessibility identifiers

- **Window and scenes:** `aere.onboardingWindow`; `aere.onboarding.canvas` (value = scene id).
- **Bottom bar:** `aere.onboarding.skipButton`, `aere.onboarding.backButton`, `aere.onboarding.nextButton`, `aere.onboarding.progress`.
- **Import panel:** `aere.onboarding.importPanel`, `aere.onboarding.browser.<kind>`, `aere.onboarding.importButton`, `aere.onboarding.importProfilePicker` (items `aere.onboarding.importProfile.<n>`), `aere.onboarding.importFileButton`, `aere.onboarding.importStatus`, `aere.onboarding.noBrowsersNote`, `aere.onboarding.privacyNote`.
- **Full Disk Access card:** `aere.onboarding.fullDiskAccessCard`, `aere.onboarding.openPrivacySettingsButton`, `aere.onboarding.retryImportButton`.
- **Customize panel:** `aere.onboarding.customizePanel`, `aere.onboarding.spaceNameField`, `aere.onboarding.spaceColor.<theme>`, `aere.onboarding.profileNameField`, `aere.onboarding.searchEngine.<raw>`, `aere.onboarding.contentBlockingToggle`, `aere.onboarding.searchSuggestionsToggle`, `aere.onboarding.searchSuggestionsNote`, `aere.onboarding.aiToggle`, `aere.onboarding.defaultBrowserButton`, `aere.onboarding.defaultBrowserNote`, `aere.onboarding.customizePreview`.
- **Pending link card:** `aere.onboarding.pendingLinkBanner`, `aere.onboarding.openPendingLinkButton`.
- **Settings:** `aere.settingsPane`, `aere.settings.*`.

---

## 10. Test coverage

| Test | What it proves |
|---|---|
| `testNotShownUnderTestsByDefaultButShownWithFlag` | The plain test session goes straight to the browser; `--show-onboarding` opens the onboarding window and no browser window |
| `testFirstLaunchFlagPersistsAcrossRelaunch` | First run shows; skipping sets the flag; a relaunch on the same storage doesn't show it; an interrupted first run shows again |
| `testSkipButtonAndEscapeOpenTheBrowser` | Skip and Esc both run the flourish and open the browser window |
| `testNextAndBackReachEveryScene` | All 8 scenes by Next, back by Back; pips, titles; scene snapshots |
| `testReduceMotionShowsFinishedFrames` | Under Reduce Motion two captures at different times are identical, and the welcome still is complete |
| `testKeyboardOnlyTour` | Return, Tab focus order and the red focus loop, Space presses the focused button |
| `testDetectsOnlyTheBrowsersThatArePresent` | Only browsers with data folders appear, in order, as tiles |
| `testImportChromeBookmarksHistoryAndProfiles` | Profile picker, "From Chrome" tree, unloaded pinned tabs, DuckDuckGo adopted, second profile → "From Chrome 2". History lands in the store (4 entries; the 90-day, `chrome://` and hidden rows are dropped) and the Command Bar finds it |
| `testImportFirefoxPlaces` | Firefox bookmarks tree and history; the absolute-path profile is ignored (no picker) |
| `testImportSafariAndFullDiskAccessCard` | Locked folder → card, Open Privacy Settings recorded, nothing imported; unlocked → Try Again imports; Reading List skipped; latest visit title |
| `testImportArcSpacesAndPinnedTabs` | Two new Spaces with pinned tabs and a folder, different colours, visible in the sidebar |
| `testImportNetscapeBookmarksFile` | Responder hook, entities decoded, `file://` dropped |
| `testMalformedAndEmptyProfilesFailGracefully` | Malformed Brave and empty Edge fail with messages; nothing half-imported; onboarding continues |
| `testCustomizeAppliesLiveAndPersists` | Space name and colour, profile name, engine, blocking, default-browser request; the preview follows; values survive a relaunch |
| `Onboarding.searchSuggestionsSwitchAndPrivacyNotes (#1410)` (replaced `testAlwaysReduceMotionToggleTakesEffectAndPersists`) | No reduce-motion switch; the always-on note shows; suggestions start off, the switch turns them on, its note follows the engine, every control fits the panel, the choice survives a relaunch (snapshot `onboarding-customize-1410`) |
| `testLaunchURLOpensAfterFinishing` | A URL arriving during onboarding is queued, the card shows, Open It Now skips and the tab opens |
| `testReplayFromCommandBarAndSettings` | Both commands, replay keeps one browser window; Settings changes engine and blocking and requests default browser; Settings replay |
| `OnboardingDemoVideoE2ETests.testRecordOnboardingDemoVideo` | (opt-in) Records and verifies the demo video |

**Snapshots** (Light, `/tmp/aere-e2e-snapshots/`):
- **Scenes:** `m8-scene-*` (all 8), `m8-welcome-drawing`, `-writing`, `-cursor`, `m8-transition-wipe`, `m8-peek-pop`, `m8-reduce-motion-welcome`, `m8-keyboard-focus`.
- **Import:** `m8-import-detected`, `-chrome-done`, `-safari-full-disk-access`, `-arc-done`, `-malformed`, `-none-found`, `m8-arc-space-in-sidebar`.
- **Customize and done:** `m8-customize-edited`, `m8-scene-done-customized`.
- **Hand-over and Settings:** `m8-exit-flourish`, `m8-exit-into-browser`, `m8-browser-after-onboarding`, `m8-pending-link`, `m8-settings`.

---

## 11. Known gaps

- **Real browser data is untested.** Every importer test runs against generated fixtures that follow the documented formats. Real Chrome, Arc, Firefox or Safari files, newer schema versions and very large profiles have not been run.
- **Not exercised:** a real TCC Full Disk Access grant, a real `NSOpenPanel`, and the real default-browser call (all are recorded or answered by hooks under tests).
- **Not imported:** passwords, cookies, cards and autofill (by design), plus favicons, closed tabs and windows, Safari's open tabs, Firefox containers, Safari tab groups and profiles, Arc Easels and Boosts, and Edge collections.
- **Existing users** don't see onboarding automatically (only a fresh database or an interrupted first run does).
- **Demo video caret:** the typing caret is drawn by the recorder, not by AppKit. In the app the field shows the system caret as usual.

(2026-12-24) Shorter since: the story scenes keep their titles and lose the sentences the drawings already show; see [less-text.md](less-text.md).

## Refresh (2026-12-10, #1410)

Owner: "is the onboarding flow still up to date with all the new features?" Text and Customize brought up to date; no scene added (each drawn scene is a lot of drawing for a tour that is already eight scenes).
- **Import header:** "Bookmarks, history and open tabs from the browsers on this Mac, plus Spaces from Zen." (open tabs named when a Chrome-based browser, Firefox or Dia is here; Spaces for Arc, Zen and Dia; 2026-12-19) (was "Bookmarks and history from browsers on this Mac, in a few seconds."). The import privacy note adds that passwords can come later from a CSV file (Tools ▸ Import Passwords…).
- **Customize:** see §6 (always-on note, search suggestions switch, shorter AI note "Runs on this Mac only; nothing is sent to Apple.", reduce motion removed).
- **Done:** a second line about ⌃Tab and the Library (gone again, 2026-12-24).

