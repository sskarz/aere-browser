# Import fill: real browsers, test profiles

Tools for checking Aere's "import from another browser" against real browsers. Each browser runs on a
**test profile under /tmp** and is filled with real sites and **fake** logins through its own APIs, so the files
Aere reads are written by the browser itself. Then the Aere Dev build imports them with
`--import-home=<test home>` (a play-test copy, never the real profile).

`plan.json` holds what goes in:
- 18 real sites visited, and two older visits (120 and 400 days; Firefox and Zen only).
- Bookmarks: nested folders, one 9 levels deep, an emoji name, an empty folder, a bookmarklet, and a `%s` keyword search.
- Two windows: a pinned tab, a tab that went forward and then Back, a named and an unnamed tab group, and a closed tab.
- A pop-up window.
- A saved and closed group (Firefox only).
- Three fake logins.

## Chrome, Brave, Edge, Vivaldi, Opera, Chromium

```sh
node tools/import-fill/fill-chromium.mjs "/Applications/Google Chrome.app" \
  "/tmp/aere-import-home/Library/Application Support/Google/Chrome"
```

How it works:
- Starts the browser with `--user-data-dir` and loads `ext/` through DevTools (`Extensions.loadUnpacked`, with `--load-extension` as the fallback).
- Runs the extension's `fill(plan)`, which uses `chrome.bookmarks`, `chrome.tabs` and `chrome.tabGroups`.
- Prints what `chrome.tabs.query` reports, so you can compare it with what Aere shows.
- Quits normally and lists the session files with their headers. Chrome 158+ writes `Sessions/` (format 3) and `Sessions_Encrypted/` (format 5).
- The user-data-dir must be under /tmp. Needs Node 22+.
- On macOS it passes `--use-mock-keychain`, so the browser never reads or adds its key in your Keychain.
- Vivaldi and Opera refuse tab groups. Dia is skipped: it needs a login.
- The profile stays under /tmp, but a Chromium browser still writes its own `~/Library/Preferences/<bundle id>.plist`, caches and, for Chrome and Edge, an updater. Remove those after a run (Edge's updater: `~/Library/Application Support/Microsoft/EdgeUpdater` and its launch agent).

Data folders, relative to the test home (what Aere looks for):

| Browser | `--user-data-dir` |
|---|---|
| Chrome | `Library/Application Support/Google/Chrome` |
| Brave | `Library/Application Support/BraveSoftware/Brave-Browser` |
| Edge | `Library/Application Support/Microsoft Edge` |
| Vivaldi | `Library/Application Support/Vivaldi` |
| Opera | `Library/Application Support/com.operasoftware.Opera` (one profile in the folder itself) |
| Chromium | `Library/Application Support/Chromium` |

Logins can't be added from an extension. The password import is tested with Firefox's own export (below) and with
the CSV layouts in `PasswordCSV`'s tests.

## Firefox and Zen

```sh
python3 tools/import-fill/fill-firefox.py /Applications/Firefox.app /tmp/aere-import-home
python3 tools/import-fill/fill-firefox.py /Applications/Zen.app /tmp/aere-import-home --zen
```

How it works:
- Writes `profiles.ini`, `installs.ini` and a fresh profile under the test home.
- Launches with Marionette (`-marionette -remote-allow-system-access`) and fills the profile in the browser's chrome context:
  - `PlacesUtils`: bookmarks, keyword, backdated history.
  - `gBrowser`: windows, pins, groups, saved group.
  - the login manager: fake logins.
- Exports the logins with Firefox's own `LoginExport` to `<test home>/firefox-logins-export.csv`, for Tools ▸ Import Passwords….
- Quits normally, so `sessionstore.jsonlz4` is written.
- Sets `CFFIXED_USER_HOME` to the test home, so the browser never touches the real `~/Library`.
- With `--zen`: one window, a second workspace, pinned folders instead of tab groups, and an essential.
- `MOZ_HEADLESS=1` fills without opening windows.

## Then import

Build the Dev app and play-test it (`tools/playtest/pt`, `docs/playtest/real-input.md`) with
`--show-onboarding --import-home=/tmp/aere-import-home`. Import each browser and compare the result with what the
fill printed:
- the summary line
- the "From <Browser>" folder: Pinned Tabs, Open Tabs › Window 1 / 2, group folders, bookmarks
- history in the Command Bar
- the search engine

Delete the test home and quit every browser afterwards.
