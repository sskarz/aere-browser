# M9 — Deferred Features

M9 picks up the six features earlier milestones left out. In order:

1. Sidebar drag and drop (deferred in M4).
2. Favicons (M4).
3. Multi-window restore (M4).
4. Now Playing and media keys (M5).
5. Real block lists, EasyList and EasyPrivacy (M6).
6. Extensions in private windows (M6, TEST_INFRA T2-FB9-04).

Each one shipped as its own local commit, with an E2E smoke class:

| Feature | Commit | Smoke class |
|---|---|---|
| Drag and drop | `7ecbfbb` | `SidebarDragDropSmokeE2ETests` |
| Favicons | `2c3ec62` | `FaviconsSmokeE2ETests` |
| Window restore | `7813321` | `WindowRestoreSmokeE2ETests` |
| Now Playing | `9426053` | `NowPlayingSmokeE2ETests` |
| Block lists | `18273cc` | `BlockListsSmokeE2ETests` |
| Private extensions | `2411da5` | `PrivateExtensionsSmokeE2ETests` |

---

## 1. Models and Migrations

| Change | Where | What |
|---|---|---|
| Schema **v8** | `AereStore` migration | Adds `CREATE TABLE windows`, one row per open browser window. Columns: `id`, `space_id` (FK to `spaces`, `ON DELETE CASCADE`), `x`, `y`, `width`, `height`, `selected_item_id` (FK to `sidebar_items`, `ON DELETE SET NULL`), `sidebar_collapsed`, `is_full_screen`, `sort_order` (0 = front). |
| Schema **v9** | `AereStore` migration | `ALTER TABLE extensions ADD COLUMN allow_private INTEGER NOT NULL DEFAULT 0`. Every extension installed before v9 stays out of private windows. |
| `WindowRecord` | `StoreRecords.swift` | The `Sendable` record of a `windows` row. It is part of `WorkspaceSnapshot.windows`. |
| `ExtensionRecord.allowsPrivate` | `StoreRecords.swift` | Defaults to `false`. Read from column 8 and written by `saveExtension`. |
| `content_blocking_filter_lists` | `meta` key, through `ContentBlockingSettings` | `"1"` when the user opted into EasyList and EasyPrivacy. Switching off removes the key. |
| Favicon cache | Files, not SQLite | `<storage root>/Favicons/<profile id>/<sha256(origin)>-32.png` and `-64.png`. |
| Filter lists | Files, not SQLite | `<storage root>/FilterLists/<sha256(url)>.txt` plus `state.json`, which holds the ETag, Last-Modified, fetched and checked times, filter and skip counts, and the last error. |

The v8 and v9 migrations were appended. No shipped migration was edited.

---

## 2. Sidebar Drag and Drop

**Files:**
- `Features/Sidebar/SidebarDragAndDrop.swift`
- `SidebarComponents.swift` (row press handling)
- `SidebarView.swift`
- `Workspace.canDrop` / `Workspace.drop`

### Flow

1. **Press.** Tab rows, folder rows, Easel rows and Favorites tiles conform to `SidebarDraggable`, which provides `dragItemID`.
   - `mouseDown` calls `SidebarView.beginPress`. The row selects on **mouse-up**, and only if the press did not become a drag.
   - Rows override `hitTest`, so the row receives the press rather than its title label. The close button keeps its own clicks.
   - Rows override `acceptsFirstMouse`, so a drag also works in an inactive window.
2. **Drag.** After 4 pt of movement (`dragThreshold`) the press becomes a drag. The source fades to 45 % alpha.
   - **In the app,** a real `NSDraggingSession` starts. Its private pasteboard type, `com.sanskarthapa.aere.sidebar-item`, carries the item's UUID. `SidebarView` is the `NSDraggingDestination`.
   - **Under the XCTest host** (`tracksDragsInProcess`), the same rows track the drag in-process instead: `mouseDragged` → `updateDrop`, then `mouseUp` → `finishDrop`. Lesson #77 explains why.
3. **Target.** `dropTarget(atWindowPoint:)` maps the point to a `SidebarDropTarget`:
   - `.before(id)` / `.after(id)`: the top or bottom half of a row or tile.
   - `.intoFolder(id, index:)`: the middle band of a folder row, or a row inside the folder.
   - `.section(section, index:)`: an empty section, a section header, or the end of a list.
   - `.space(id)`: a Space dot in the footer.
4. **Rules.** `Workspace.resolveDrop` decides whether the drop is allowed and returns the container plus an index counted without the dragged item. Only tabs may go into Favorites or onto another Space. Folders and Easels live only in Pinned. A folder can't go into itself or into one of its descendants. Items must belong to the window's Space; favorites must belong to its profile.
   - The indicator only shows targets where `canDrop` is true.
5. **Indicator.** `SidebarDropIndicatorView` (`aere.sidebarDropIndicator`) draws a Scribble line for before/after or a hand-drawn ring for a folder or Space dot.
   - Its `accessibilityValue` is the target's `description`, for example `before:<uuid>`, `into:<uuid>:end`, `pinned:2` or `space:<uuid>`.
   - It never takes clicks: `hitTest` returns nil.
6. **Drop.** `Workspace.drop` → `move` or `moveToSpace`. This is the single mutation point; it persists the move and notifies observers.
   - Same-profile moves keep the live web view, so nothing reloads.
   - A Today tab that becomes pinned or a favorite keeps the page it currently shows, as `pin()` does.
7. **Extras.**
   - The list autoscrolls 8 pt per event within 18 pt of the clip view's top or bottom edge.
   - With no favorites, aiming at the top of the sidebar opens an empty Favorites drop slot. The slot opens only then, so an ordinary reorder doesn't shift rows under the pointer (lesson #80).

### Bug Fixed on the Way

`Workspace.move` used to renumber the *old* sibling list after every move. That was correct for a move between containers. For a reorder inside one container, renumbering the old list undid the new order. Lesson #79.

---

## 3. Favicons

**Files:**
- `Engine/FaviconStore.swift`
- `AerePageScript` (icon candidates)
- `WebKitTab.setFavicon`
- `ScribbleIcons.swift` (`FaviconBadgeView`)

### Pipeline

1. **Candidates.** The isolated `"aere"` content world reports the page's `<link rel=icon|shortcut icon|apple-touch-icon>` entries (`href`, `rel`, `sizes`, `type`), bounded in count and length.
2. **Ranking.** `FaviconStore` ranks the declared icons (closest to 64 px first; SVG is dropped) and appends `/favicon.ico`. It tries at most `maxCandidates` = 6.
3. **Fetch.** An ephemeral `URLSession` with no cookies, no credential storage and no cache, so an icon request never touches the profile's `WKWebsiteDataStore`. A test proves the request carries no `Cookie` header.
   - http and https only, including after redirects.
   - Timeouts are 8 s per request and 15 s per resource.
   - The body is cut off after `maxBytes` = 512 KB.
4. **Decode.** ImageIO decodes off the main actor.
   - Only types on the allow-list decode: PNG, ICO, JPEG, GIF, BMP, TIFF, WebP, HEIC. **No SVG.**
   - The source may be at most `maxSourcePixels` = 4096 per side. The test's decompression bomb is rejected as undecodable.
   - Images are downscaled to 32 and 64 px PNGs.
5. **Cache.** Icons are stored per profile and origin on disk. Incognito keeps them in memory only. Icons refresh after 7 days, and failures retry after an hour. Icons reach open tabs directly from FaviconStore (disk lookups batched per main-actor turn), see `overnight-perf-core.md`.
6. **Display.** Icons appear in:
   - sidebar tab rows;
   - Favorites tiles (`aere.favoriteTile.*`);
   - Command Bar rows;
   - the Peek header (`aere.peekFavicon`);
   - the Little Arc header (`aere.littleArcFavicon`);
   - Now Playing artwork (§5).

   Without an icon, the letter badge stays.
7. **Profile delete.** Deleting a profile removes its `Favicons/<profile id>/` folder.

### Limits

- `Info.plist` now has `NSAllowsLocalNetworking`, so the loopback fixture can serve icons (lesson #82).
- ATS still blocks **plain-http non-local** icon URLs, because `NSAllowsArbitraryLoadsInWebContent` covers only `WKWebView` loads. Those tabs keep their letter badge.

---

## 4. Multi-Window Restore

**Files:**
- `BrowserShell/WindowRestore.swift`
- `AereAppController.saveWindows` / `restoreWindows`
- `BrowserWindowController.applyRestored`

**Rules:**
- **What is saved.** Every open browser window of the persistent workspace, front to back: Space, frame, selected item, whether the sidebar is collapsed, and full screen.
  - The Space's Split View comes back with the Space, because split groups are already persisted per Space.
  - **Incognito windows are never saved.**
- **When it is saved.** `AereAppController.saveWindowSession(closing:)` runs at quit and as each window closes.
- **Closing windows follows Safari.**
  - A window closed while others remain is removed from the set and doesn't come back.
  - When the last window closes, exactly that one is kept, so quitting and relaunching reopens it.
- **Restore.**
  - At most `maxRestoredWindows` (12) windows are restored.
  - Records whose Space no longer exists are skipped.
  - In the app, windows are ordered back to front with `makeKeyAndOrderFront`, and full-screen windows re-enter full screen.
  - Under tests, windows are ordered front to back with `orderBack(nil)`, so nothing jumps in front of the user's apps (lesson #83).
  - Either way the first record ends up in front.
- **Frames are untrusted.** `WindowRestore.clamped` rejects non-finite or huge values and enforces a 560×420 minimum. It keeps the window no larger than its screen and fully on the screen it overlaps most. A window with less than 160×100 pt on any screen is centred on the main screen.

---

## 5. Now Playing and Media Keys

**Files:**
- `Features/Media/NowPlaying.swift`
- `AerePageScript` (`report`, `session()`, `__aereMedia.play` / `pause` / `sessionAction`)
- `WebKitTab.setMedia`

### Choosing the Active Tab

The **most recent** non-incognito tab whose media started playing becomes the active tab.
- If that tab loses its media (it navigates, its media is removed, or it closes), the controller falls back to a tab that is still playing. Failing that, it falls back to the most recent tab with media.
- Paused tabs stay in Now Playing.
- **Incognito tabs are never published,** even when they are the most recent.

### Mapping

| `MPNowPlayingInfoCenter` key | Source |
|---|---|
| `MPMediaItemPropertyTitle` | Media Session `metadata.title`, else the tab's display title |
| `MPMediaItemPropertyArtist` | Media Session `artist`, else the tab's host |
| `MPMediaItemPropertyAlbumTitle` | Media Session `album` (omitted when absent) |
| `MPMediaItemPropertyArtwork` | The tab's favicon (64 px) as `MPMediaItemArtwork` |
| `MPNowPlayingInfoPropertyPlaybackRate` | 1 when playing, 0 when paused |
| `MPNowPlayingInfoPropertyElapsedPlaybackTime` | The element's `currentTime` |
| `MPMediaItemPropertyPlaybackDuration` | The element's `duration`, when finite |
| `MPNowPlayingInfoPropertyMediaType` | `.audio` or `.video` |
| `playbackState` | `.playing`, `.paused`, or `.stopped` with nothing active |

### Remote Commands

These drive the page through the isolated world (`WebKitTab.callInAereWorld`):

| Command | Page call |
|---|---|
| play | `__aereMedia.play()` |
| pause | `__aereMedia.pause()` |
| togglePlayPause | `__aereMedia.toggle()` |
| nextTrack / previousTrack | `__aereMedia.sessionAction('nexttrack' / 'previoustrack')` |
| skipForward / skipBackward (2026-12-13) | `__aereMedia.skip(±10)` |
| changePlaybackPosition (2026-12-13) | `__aereMedia.seekTo(positionTime)` |

(2026-12-13, [media-controls-2026-12-13.md](media-controls-2026-12-13.md)) Next / previous are enabled only for a page
that set Media Session metadata (`MediaState.offersTrackChange`, lesson #1900); skips with a seekable medium, the
position slider with a finite timeline (never a live stream, which is published with `IsLiveStream`). The elapsed time
is extrapolated from the last report (#1903).

`sessionAction` calls `navigator.mediaSession.callActionHandler`. Probed on this WebKit, it **is** available from the `"aere"` world, so a page's own `setActionHandler('nexttrack', …)` runs.
- Where `callActionHandler` is missing, next and previous are disabled and return `.commandFailed`.
- With no active tab, every command returns `.noActionableNowPlayingItem`.

### Sinks

`NowPlayingSink` has two implementations:
- **`SystemNowPlayingSink`** (the app) writes `MPNowPlayingInfoCenter.default()` and installs `MPRemoteCommandCenter` targets.
- **`RecordingNowPlayingSink`** (the XCTest host) only records, so a test run never takes over the user's Now Playing widget or media keys (lesson #84).

### Re-Publishing

- The page script sends a media report when play, pause or duration changes, or after a seek.
- `currentTime` rides along with those reports but is not in the dedupe key (lesson #85), so a playing video doesn't flood the bridge.
- A favicon arriving later re-publishes the artwork.

---

## 6. Real Block Lists (EasyList and EasyPrivacy)

**Files:**
- `Engine/FilterLists.swift` (`FilterListConverter`, nonisolated)
- `Features/ContentBlocking/FilterListManager.swift`
- `ContentBlocker.filterShard` / `removeFilterShards`
- `WebContentServices.compileFilterLists`

### Opt-In and Licensing

- The lists are **off by default.** There are three switches; all of them write `content_blocking_filter_lists`.

  | Switch | Identifier | Label |
  |---|---|---|
  | Content-blocking card | `aere.contentBlockerFilterListsToggle` | "Use EasyList & EasyPrivacy" |
  | Settings | `aere.settings.filterListsToggle` | |
  | Onboarding Customize step | `aere.onboarding.filterListsToggle` | |

  The onboarding switch is only enabled while content blocking is on, and turning blocking off there turns the lists off too.
- **Nothing is bundled or committed.** The lists are downloaded at runtime from `https://easylist.to/easylist/easylist.txt` and `https://easylist.to/easylist/easyprivacy.txt`, only after the user opts in.
- EasyList and EasyPrivacy are dual-licensed: GPLv3 or Creative Commons Attribution-ShareAlike 3.0.
  - Downloading them at runtime for the user, without redistributing them, keeps the app's own licence separate.
  - The card shows the source and licence in `aere.contentBlockerFilterListsNote`.
- **Tests never reach the internet.**
  - Under the XCTest host the default sources are `[]`.
  - Tests pass `--blocklist-urls=<fixture urls>`: comma-separated, http(s) only, and each URL must have a host.
  - `--blocklist-update-interval-seconds=N` shortens the weekly clock.

### ABP → WebKit Conversion

Conversion runs off the main actor, in `Task.detached`.

| ABP | WebKit |
|---|---|
| `\|\|example.com^` | `url-filter` `^[a-z][a-z0-9+.-]*://([^/]*\.)?example\.com` followed by the separator class |
| `\|` at the start or end | `^` or `$` |
| `^` (separator) | `[^a-z0-9_.%-]`, or `([^a-z0-9_.%-].*)?$` at the end |
| `*` | `.*` (leading and trailing `*` trimmed) |
| Regex metacharacters in the pattern | Escaped |
| `$third-party` / `$3p` | `load-type: ["third-party"]` |
| `$~third-party` / `$first-party` / `$1p` | `load-type: ["first-party"]` |
| `$script`, `$image`, `$font`, `$media`, `$ping`, `$websocket`, `$other` | `resource-type` of the same name |
| `$stylesheet` / `$css` | `style-sheet` |
| `$xmlhttprequest` / `$xhr` | `fetch` + `raw` |
| `$subdocument` / `$frame` | `document` + `load-context: ["child-frame"]`. A second rule is emitted when mixed with other types. |
| `$~type` (only negated types) | The complement of the type set |
| `$domain=a.com\|b.com` | `if-domain: ["*a.com","*b.com"]` (subdomains included) |
| `$domain=~a.com` | `unless-domain: ["*a.com"]` |
| `$match-case` | `url-filter-is-case-sensitive: true` |
| `$all` | Ignored (no restriction) |
| `@@…` | The same trigger with `ignore-previous-rules`. Exceptions are copied into **every** network shard, after that shard's block rules. At most 20,000 are kept. |
| `##sel` | `css-display-none`. Generic selectors are batched 200 per rule. |
| `a.com,b.com##sel` | `css-display-none` with `if-domain` |
| `#@#sel` (generic) | That selector is removed from the generic set |
| `a.com#@#sel` | The generic selector gets `unless-domain: ["*a.com"]` |

Duplicates are dropped within and across lists.

### Unsupported Syntax

Each unsupported filter is skipped and counted by reason:

| Reason | What |
|---|---|
| `regex` | `/…/` regex filters. WebKit's regex dialect has no alternation or `{n}`, and there's no safe general translation. |
| `extended-cosmetic` | `#?#`, `#@?#`, `#$#`, `#@$#`, `#%#`, `#@%#`, `#$?#`, `#@$?#` (procedural, CSS-injection and snippet filters) |
| `scriptlet` | `##+js(…)` and `##^…` |
| `html-filter` | `$$` and `$@$` |
| `selector` | Selectors WebKit's parser would reject: non-ASCII, unbalanced brackets or quotes, pseudo-elements, or pseudo-classes outside a standard allow-list (for example ABP's `:-abp-has`). One bad selector would fail a whole list (lesson #88). |
| `option:<name>` | Any other option: `csp`, `redirect`, `removeparam`, `rewrite`, `popup`, `document`, `elemhide`, `generichide`, `genericblock`, `important`, `badfilter`, `sitekey`, `header` and so on. |
| `mixed-domains` | `domain=a.com\|~b.a.com`. WebKit refuses `if-domain` together with `unless-domain`. |
| `mixed-types` | Positive and negated types in one filter |
| `domain` | Invalid, empty, uppercase-only or non-ASCII domains |
| `non-ascii` | Any non-ASCII line |
| `too-long` | Lines over 4096 bytes |
| `too-broad` | A pattern that matches everything, with no restriction |
| `pattern` | A pattern that can't become a WebKit-safe regex |

### Probed WebKit Limits

These were probed with standalone `WKContentRuleListStore` compiles on this SDK:
- A list may hold **150,000** rules; 150,001 fails with `WKErrorDomain` 6 (lesson #87).
- One rule the compiler rejects fails the **whole** list.
- **Rejected:** `|` alternation, `{n}`, non-ASCII, `$` in mid-pattern, `if-domain` with `unless-domain`, `if-domain` with `if-top-url`, uppercase domains, empty `if-domain`, an empty `url-filter`, and invalid CSS.
- **Accepted:** `fetch`, `raw`, `websocket`, `ping`, `other` and `media` resource types; `load-context: child-frame`; negated character classes; group `*` and `?`; the escapes `\|`, `\{`, `\^`, `\?`; and `:has()`.

### Sharding and Compiling

`FilterListConverter.plan` merges the lists' outputs and builds shards:
- Block rules are cut into chunks so each shard holds at most **50,000** rules, *including* the shard's copy of the exceptions.
- Cosmetic rules form their own shards.
- Each shard is a JSON string with a SHA-256 hash.

For each profile, `WebContentServices.compileFilterLists`:
1. (Historical: the overnight round of 2026-12-08/09 removed this per-profile path as unreachable; shards are compiled once and shared, #1016.) Appends a **trailer**: one `ignore-previous-rules` rule with `if-top-url` covering the profile's disabled sites (the per-site exceptions in the content-blocking card). `ignore-previous-rules` only reaches back within its own list, so every shard needs its own trailer (lesson #89).
2. Compiles each shard through `ContentBlocker.filterShard` under `aere-f<planHash>-<trailerHash8>`, which goes through the hash cache, so an unchanged shard is a lookup.
3. If WebKit refuses a shard, **bisects** it with `aere-probe-<uuid>` compiles (at most 400 probes), drops the refused rules (`rejectedFilterRules`), and recompiles the rest under the same identifier (lesson #86).
4. **Swaps atomically:** a profile's content controllers get the new shards only once *every* shard compiled. Until then the old shards stay installed. Then `removeFilterShards(keeping:)` deletes stale `aere-f*` and `aere-probe-*` lists from the store.

Shards follow the base list (trackers, cookie banners, and so on). Disabling blocking for a site removes everything for that page.

**Measured** in the E2E test, on a Debug build with a varied synthetic list:

| Measurement | Result |
|---|---|
| Input | 150,002 filters |
| Output | 149,007 rules in 4 shards |
| Conversion, off-main | 2.3–2.4 s |
| Compile (4 shards) | 13.3–14.0 s |
| Longest main-thread gap during the run | 0.054–0.058 s |
| Atomic swap | The old rules kept blocking during the compile |

A standalone probe compiled 50,000 rules in about 3.5 s and 150,000 in one list in about 10.2 s.

### Update Flow

`FilterListManager`:
- **Enable.** Loads `state.json` and the cached text off-main. If the cache is fresh, it builds the plan with no network. It then starts a timer that fires every `min(1 h, interval/2)`.
- **Check.** A list is due once `checkedAt + interval` has passed; the default interval is **7 days**. "Update Now" (`aere.contentBlockerFilterListsUpdateButton`) forces a check.
  - The request is a conditional GET with `If-None-Match: <etag>` and `If-Modified-Since: <last-modified>`.
  - It uses an ephemeral, cookie-less session, and the body is cut off past **24 MB** (`CappedFetcher`).
  - A **304** only updates `checkedAt`. There is no conversion and no compile.
- **Validate.** The response must be UTF-8 with no NUL bytes and at most 400,000 lines. Anything else is an error for that list, and its previous copy stays in use.
- **Rebuild.** Conversion and planning run in `Task.detached`. `onPlanChanged` → `WebContentServices.rebuildBlocking`.
- **Status.**
  - The phase is one of `off`, `downloading`, `converting`, `compiling`, `ready` or `failed`. It is the `accessibilityValue` of `aere.contentBlockerFilterListsStatus`.
  - The text reads like "149,007 rules from 150,002 filters · updated 2 min ago · 995 skipped".
  - Errors show in `aere.contentBlockerFilterListsBanner`.
- **Off.** Switching off removes the shards from every profile, deletes `FilterLists/`, and stops the timer.

---

## 7. Extensions in Private Windows

**Files:**
- `ExtensionManager` (`privateController`, `privateContexts`, `syncPrivate`, `endPrivateSession`)
- `ExtensionRegistry.setAllowsPrivate`
- `ExtensionCards.swift`

**Rules:**
- **Off by default.** Every extension starts with `allowsPrivate = false`, including any installed before v9.
- **Two switches.**
  - `aere.extensionPrivateToggle.<id>` ("Private") on the extension's row in the manager.
  - `aere.extensionPermissionAllowPrivate` on the install permission card, off by default.
  - A **denied** install never gets private access, whatever that switch said.
- **One non-persistent controller for incognito.**
  - `privateExtensionController()` creates a `WKWebExtensionController` with `.nonPersistent()` configuration and a non-persistent data store.
  - It is created lazily, when the first incognito web view is built, and ended by `endPrivateSession()` when the last incognito window closes.
  - Nothing an extension stores in a private window reaches the disk.
- **Separate contexts.** Each allowed extension gets a **second** `WKWebExtensionContext` in that controller with `hasAccessToPrivateData = true`. The normal context keeps `false`.
  - Toggling loads or unloads only the private context. The normal window is unaffected.
- **WebKit enforces it too.**
  - With a loaded private context but `hasAccessToPrivateData = false`, WebKit does not inject content scripts into the ephemeral web view.
  - With the flag `true`, it does.
  - Proven by `testWebKitGatesContentScriptsInPrivateWebViewsOnHasAccessToPrivateData`.
- **Toolbar, popup and actions in incognito** use `loadedPrivateRecords()` and `privateContexts`. A not-allowed extension has no button, and `performAction` opens no popup.
- An allowed extension's popup sees the incognito tab: `tabs.query` returns its title.

**Fixed at web-view creation:** a web view's `webExtensionController` is part of its configuration. A private tab opened before the private controller existed would never get it, so `ExtensionManager.controller(for:)` creates the private controller on demand when the first incognito web view's configuration is built (lesson #90).

---

## 8. Identifiers

| Identifier | View |
|---|---|
| `aere.sidebarDropIndicator` | Drop indicator. Its value is the drop target. |
| `aere.tabRow.<id>`, `aere.favoriteTile.<id>`, `aere.favoritesGrid` | Existing; these are now drag sources |
| `aere.peekFavicon`, `aere.littleArcFavicon` | Favicon in the Peek and Little Arc headers |
| `aere.contentBlockerFilterListsToggle` | "Use EasyList & EasyPrivacy" (card) |
| `aere.contentBlockerFilterListsStatus` | Rule count, last updated, skipped. Its value is the phase. |
| `aere.contentBlockerFilterListsNote` | Source and licence note |
| `aere.contentBlockerFilterListsUpdateButton` | "Update Now" |
| `aere.contentBlockerFilterListsBanner` | Fetch or compile error |
| `aere.settings.filterListsToggle` | Settings switch |
| `aere.onboarding.filterListsToggle` | Onboarding Customize switch |
| `aere.extensionPrivateToggle.<id>` | "Private" switch on an extension's row in the manager |
| `aere.extensionPermissionAllowPrivate` | "Allow in Private Windows" on the install card |

## 9. Launch Flags

| Flag | Effect |
|---|---|
| `--blocklist-urls=<url>[,<url>…]` | Filter-list sources instead of easylist.to. Under the XCTest host the default is none. |
| `--blocklist-update-interval-seconds=N` | Update interval. The default is 604800 (7 days). |

---

## 10. Test Coverage

| Class | Test | Covers |
|---|---|---|
| `SidebarDragDropSmokeE2ETests` | `testRealMouseDragsReorderTodayPinAndFileIntoFoldersWithoutReload` | Real `NSEvent` drags: Today reorder, Today → Pinned, into a folder, the indicator value, no reload (`loadToken` and request count), order kept across a relaunch |
| | `testFavoritesDropSlotReorderAndSpaceDotMove` | Empty Favorites slot (not opened by an ordinary reorder), adding and reordering favorites, dropping on another Space's dot with no reload, the drop rules (folders and Easels stay in Pinned, no folder into itself or its subfolder, only tabs to other Spaces), the same-container renumber fix |
| `FaviconsSmokeE2ETests` | `testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc` | Declared icon fetched once and without the page's cookie; 32 and 64 px files in the isolated root; a same-origin tab reuses it; shown in the row, tile, Command Bar, Peek and Little Arc; after a relaunch read from disk with no new request |
| | `testHostileCandidatesAreRefusedAndFaviconIcoIsTheFallback` | `file:` refused, SVG never fetched, oversized cut off, garbage and a decompression bomb undecodable; a real ICO at `/favicon.ico` used; a site with no icon keeps the letter badge and is not retried right away |
| | `testDeletingAProfileRemovesItsIconCache` | The profile's icon folder is removed with the profile |
| `WindowRestoreSmokeE2ETests` | `testEveryOpenWindowComesBackWithSpaceFrameSelectionSplitAndSidebar` | Two windows: Space, frame, selection, Split View, collapsed sidebar, front-to-back order; incognito not saved |
| | `testClosingWindowsOneByOneFollowsSafari` | Closing one of two drops it; closing the last keeps it |
| | `testSavedFramesAreClampedToTheScreensThatExist` | Clamping on two screens: kept, vanished display, huge, tiny, hanging off and non-finite frames; hostile rows in a real store (a far-away frame, a missing Space) |
| `NowPlayingSmokeE2ETests` | `testPublishesSessionMetadataArtworkAndTimesAndCommandsDriveThePage` | Media Session title, artist and album; favicon artwork; rate, duration and elapsed time; pause through the installed handler; toggle; play; next and previous running the page's handlers; cleared on close |
| | `testMostRecentPlayerWinsFallsBackWhenItsMediaGoesAndIncognitoIsNeverPublished` | Title and host fallback, most recent wins, fallback on navigation, incognito never published |
| `BlockListsSmokeE2ETests` | `testConversionTableSkipsWhatWebKitCantExpressAndEverythingCompiles` | Every row of the conversion and skip tables, and that the output compiles in WebKit |
| | `testOptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything` | Off by default with no request; the card switch fetches from the fixture; blocks a script and an image, hides an element, honours `@@`; per-site exception; status text; off removes the rules and files |
| | `testOnboardingOffersTheListsOffByDefaultAndOnlyWithBlockingOn` | The onboarding switch |
| | `testWeeklyUpdatesUseETagAndLastModifiedAndSwapAtomically` | Scheduled conditional requests with If-None-Match and If-Modified-Since; a 304 converts and compiles nothing; an HTTP 500 and a binary body are reported and keep the current rules; a new ETag swaps in the new rules; old shards are removed from the rule store |
| | `testA150000FilterListIsShardedUnderWebKitsLimitAndTheAppStaysResponsive` | 150,002 filters → 4 shards of ≤ 50,000 rules; main-thread heartbeat gap < 0.25 s; the old rules stay active during the compile |
| `PrivateExtensionsSmokeE2ETests` | `testIncognitoGetsNothingUntilAllowedThenButtonPopupAndContentScriptWithPrivateData` | T2-FB9-04: no button, popup or content script in incognito until allowed; the manager switch; stored in v9; `hasAccessToPrivateData`; the popup sees the private tab; switching off; ends with the last incognito window |
| | `testWebKitGatesContentScriptsInPrivateWebViewsOnHasAccessToPrivateData` | WebKit's own gate |
| | `testAllowedAtInstallIsStoredAndComesBackAfterARelaunch` | The permission-card switch, a denied install, survives a relaunch |

**Snapshots** are written to `/tmp/aere-e2e-snapshots/`, in Light mode:
- **Drag and drop:** `m9-sidebar-drop-indicator`, `m9-sidebar-after-drops`, `m9-sidebar-favorites-slot`
- **Favicons:** `m9-favicons-sidebar`, `m9-favicons-command-bar`, `m9-favicons-peek`
- **Window restore:** `m9-window-restore-work`
- **Now Playing:** `m9-now-playing`
- **Block lists:** `m9-blocklists-card`, `m9-blocklists-page`, `m9-blocklists-150k`, `m9-onboarding-filter-lists`
- **Private extensions:** `m9-private-extension-off`, `m9-private-extension-manager`, `m9-private-extension-popup`, `m9-private-extension-permission`

---

## 11. Known Gaps

- **Drag and drop.**
  - The real `NSDraggingSession` path (the app) is not driven by tests. The in-process tracker shares the target and drop code, but not AppKit's drag image or the pasteboard round trip.
  - Drags between windows or into other apps are not supported.
- **Favicons.**
  - Plain-http icons on non-local hosts are blocked by ATS, so those tabs keep the letter badge.
  - SVG icons are never used.
  - There is no per-page icon, only per origin.
- **Window restore.**
  - Full-screen restore is not exercised under tests: full screen would take over the user's display.
  - Windows on a disconnected display are moved, not remembered for when it returns.
- **Now Playing.**
  - Hardware media keys and the system Now Playing widget can't be pressed or read from a test. Tests drive the installed handler and the recording sink.
  - Seek and skip-by-interval commands are not offered.
- **Block lists.**
  - `mixed-domains` filters, regex filters, procedural cosmetics and scriptlets are skipped. Count them in the status text.
  - Toggling a per-site exception recompiles that profile's shards, which takes seconds with the full lists. The hash cache makes switching back instant.
  - An `@@` exception without `$document` also cancels that document's CSS rules within the shard (WebKit's `ignore-previous-rules` cancels every earlier rule that matches).
  - A list update that fails to compile still replaces the text file on disk. The previously compiled rules stay active until a compile succeeds.
  - The real easylist.to lists have never been downloaded during development or tests, by design. Only fixture lists, including a 150k synthetic one, were compiled.
- **Private extensions.**
  - Incognito isn't tied to a profile, so an extension allowed in any profile runs in every incognito window.
  - A private context starts fresh in each private session. Extension storage from earlier sessions is gone, by design.
