# M15a: Split View layouts, drag and drop, Space colour extras, Little Arc across profiles

M15a finishes four features that M5, M9 and M11 shipped with gaps. They are Split View (side by side only, no drops), sidebar drag and drop (one window, nothing for other apps), the Space colour picker (no hex entry, eyedropper or animation) and Little Arc's "Open in Space" into another profile (a silent reload).

- **Schema:** v14.
- **Lessons:** #300–#307 (build) and #308–#316 (QA) in `docs/bugs-and-lessons.md`; the later replace drop: #370.
- **Smoke classes** (in `Aere BrowserE2ETests/Smoke/`):
  - `SplitLayoutsSmokeE2ETests` (3 tests; the third is the later "drop on a pane's middle replaces it")
  - `DragBetweenWindowsSmokeE2ETests` (2)
  - `SpaceColorExtrasSmokeE2ETests` (2)
  - `LittleArcProfilesSmokeE2ETests` (1)
- **QA class:** `Aere BrowserE2ETests/Suite/AdversarialM15aE2ETests` (11 tests, see "QA findings" at the end; the eleventh covers replace drops).

## 1. Split View layouts

### Model and schema

- `SplitLayout` (`Workspace.swift`) has three cases, each with a title used by the menus:

  | Case | Title |
  |---|---|
  | `horizontal` | "Side by Side" (M5's layout and the default) |
  | `vertical` | "Stacked" |
  | `grid` | "Grid" |

- `SplitGroup` gained two properties:
  - `layout`.
  - `gridFractions`: `[leftColumnWidth, topRowHeight]`, clamped to `SplitGroup.gridFractionRange` = 0.15…0.85. Anything that isn't two finite numbers becomes `[0.5, 0.5]`.
- In a stacked split, `fractions` are pane heights. In side by side they are widths, as before.
- **Schema v14** (append-only migration in `AereStore`):
  ```sql
  ALTER TABLE split_groups ADD COLUMN layout TEXT NOT NULL DEFAULT 'horizontal';
  ALTER TABLE split_groups ADD COLUMN grid_fractions TEXT;   -- JSON [Double]
  ```
  - Existing rows read as side by side.
  - `SplitGroupRecord` has `layout` and `gridFractions`.
  - One `splitGroupsQuery` / `splitGroup(_:)` reader serves both the launch snapshot and `storedSplitGroups()`.
- `Workspace.setSplitLayout(_:_:)` saves and notifies the windows.
- `Workspace.setSplitGridFractions(_:column:row:)` saves only; the dragged view already shows it.
- `addToSplit(_:joining:in:at:layout:)`:
  - inserts at an index;
  - for a new split, index 0 puts the new tab before the anchor;
  - a new split takes the given layout, while an existing split keeps its own.

### Geometry (`SplitContainerView`)

- **Side by side / stacked:** 2–4 panes along one axis. Dividers are `aere.splitDivider.<i>`, between pane i and i+1, with accessibility value `vertical` (a vertical bar) or `horizontal`. Minimum pane size is 180 pt wide or 120 pt tall.
- **Grid:** two columns, filled row by row.
  - Panes 0 and 1 are on top; 2 and 3 are below.
  - A third pane alone in its row spans both columns. With 2 panes the grid is one row.
  - `aere.splitDivider.column` sets the left column's width. With 3 panes it covers only the top row.
  - `aere.splitDivider.row` sets the top row's height. It sits on top where the two dividers cross: pressing the crossing point moves the rows (#301).
- Every layout change reparents the same live web views. Nothing reloads; the tests check `loadToken` and the fixture's request counts.

### Switching layouts

All of these call `BrowserWindowController.setSplitLayout(_:)` (`SplitLayoutCommands.swift`):

- **Command Bar:**
  - `AppCommand.splitSideBySide` / `.splitStacked` / `.splitGrid`, titled "Split Side by Side", "Split Stacked" and "Split Grid".
  - They are in `windowCommands`, so they are offered in incognito and kept out of the Tools menu.
- **View menu:** the same three titles, after the sidebar and layout items.
- **The split's context menu:** right-click any pane header. The items are:
  - `aere.menu.splitLayout.horizontal|vertical|grid` (the current one is checked);
  - `aere.menu.splitSwap` ("Swap with Next Pane");
  - `aere.menu.unsplit`.
- **The focused pane header's `aere.splitLayoutButton`:** a 2×2 box glyph that cycles side by side → stacked → grid.
- **With no split:** the request is refused. `refusedLayoutRequests` is incremented, and the `aere.pageNotice` says "Split layouts apply to a Split View. Add a pane first (⌃⇧=)."
- The split container's accessibility value is the layout's raw value.

### Drop a sidebar tab into the page card

`SplitDropZone.swift`. While a sidebar drag is over the page card, `SplitDropZoneView` (`aere.splitDropZone`) shows where the tab would go:

- **Look:** a paper wash at 82 % with the dot grid, a rough ink outline, and one red cursor tick on the edge the new pane opens from. A replacement (below) washes the **whole pane**, adds a second, thinner pass of the pen inside the outline, and puts a taller red tick (28 pt, vertical, like a text cursor) in the pane's centre, so it can't be mistaken for an edge's half.
- **Accessibility value:** the target, e.g. `right`, `top`, `pane:0:left`, `pane:1:bottom`, `pane:2:replace`.

**The middle** of a pane, or of the card, is `SplitDropTarget.middle(of:)`: half its width and half its height, centred (`rect.insetBy(dx: w/4, dy: h/4)`). Everything outside it keeps the edge rules from before.

Where the tab goes depends on what the card shows:

| What the card shows | Pointer position | Result |
|---|---|---|
| One tab | The card's middle | Nothing (no zone): there is no pane to replace (owner's decision) |
| One tab | Elsewhere: nearest card edge, left or right | Side-by-side split; the new tab on that side |
| One tab | Elsewhere: nearest card edge, top or bottom | Stacked split |
| A split | A pane's middle | **Replace** (owner's decision, as in Arc): the dropped tab takes that pane's place |
| A split | Elsewhere in a pane: its half along the split's own axis (left/right for side by side and grid, top/bottom for stacked) | The new tab goes before or after that pane |
| A split with 4 panes | A pane's middle | Replace (allowed when adding is not) |
| A split with 4 panes | Elsewhere | Nothing (no zone) |

**Replace** (`Workspace.replaceInSplit(_:with:in:)`, called by `BrowserWindowController.replaceSplitPane(_:with:)`):
- The dropped tab goes in the same slot of the same `SplitGroup`: the layout, the pane order, `fractions` and `gridFractions` don't change. The group is saved (`saveSplitGroup`), so a relaunch shows the new tab in that pane.
- The replaced tab leaves the split and stays where it is in the sidebar (Today, Pinned or Favorites), open: its web view leaves the window but is neither closed nor reloaded. Its row loses the "split" outline. It gets `noteActivity`, so its hibernation and archive clocks start when it leaves the screen.
- A dropped tab that was in another split of the same Space leaves that one first (a split left with one tab dissolves), as adding does.
- The dropped tab is focused. The window sets its selection to it *before* the workspace notifies, so no refresh ever shows the replaced tab full-card or takes the other panes out of the window (#370).
- Refused (no zone, and `replaceInSplit` throws): the pane's own tab or any tab already in the split (`.alreadyInSplit`), a folder, an Easel, a tab of another Space / profile, a pane that isn't in a split of the Space (`.notFound`). Incognito windows have their own workspace, so persistent tabs are never offered there and the other way round. No undo.

A drop is refused when:
- an overlay is open;
- the start page or an Easel is shown;
- the tab is already on screen;
- the item isn't a tab of this Space.

After a drop:
- the dropped tab is focused;
- its web view moves without a reload.

How the drag reaches the zone:
- **In the app:** the zone is the AppKit drag destination over the card while a sidebar drag is on. `SidebarView.onDragActivity` arms it; its `hitTest` answers only while armed and a mouse button is down. Otherwise the web view below would take the drag's URL (§2) and navigate.
- **Under the XCTest host:** drags are tracked in-process (#77). The sidebar asks the window what lies under a point off the sidebar (`SidebarView.dragElsewhere` → `routeSidebarDrag`).

### Tests (`SplitLayoutsSmokeE2ETests`)

**Test 1** covers:
- "split stacked" from the Command Bar;
- real drags of a stacked divider, with clamps at 120 pt;
- the context menu's items and choosing Grid from it;
- the 4-pane grid's frames, and column/row divider drags with clamps;
- the header button's cycle and the View menu items;
- no reloads across all of it;
- the layout and grid fractions surviving a relaunch (schema ≥ 14);
- the refusal with no split.

**Test 2** drops on the right edge, `pane:0:left`, the top edge and `pane:1:bottom`. A full split refuses. No pane reloads.

**Test 3** (`testDroppingATabOnAPanesMiddleReplacesThatPane`), in a 1100 × 760 window:
- a drag over pane 0's edge reads `pane:0:left`, over its middle `pane:0:replace`; taken back to the sidebar, nothing changes;
- C dropped on pane 1's middle of [A, B] (uneven widths): the marked zone is the whole pane, the same group becomes [A, C] with the same layout and widths, C is focused and in pane 1, B is in no split, off screen, still loaded and not hibernated, in Today, and its row is a normal row again (A's still reads "split");
- D replaces the focused pane itself (C): [A, D], C stays loaded;
- a full 2 × 2 grid with a moved row divider: an edge gives no zone, pane 2's middle gives `pane:2:replace`; E takes pane 2, the layout and grid sizes are kept;
- B selected again is a normal tab in the same web view; no tab reloaded (load tokens, one request per page, same web views).

**Snapshots:** `m15a-split-stacked`, `m15a-split-grid`, `m15a-split-drop-zone`, `split-drop-replace-zone`, `split-drop-replace-grid`.

## 2. Drag and drop between windows and into other apps

### Between Aere windows

- A sidebar tab dragged onto another browser window's sidebar moves there. The other window must be on the same workspace; incognito windows have their own workspace and never take one.
- The target window shows its own drop indicator (`aere.sidebarDropIndicator`, e.g. `before:<id>`, `today:end`). The source window shows none.
- The drop is a *foreign* drop: `Workspace.canDrop` / `drop(…, foreign: true)` let a tab from another Space (not shown in this window) come in.
- After the drop:
  - the target window selects the tab, unless it was dropped on a Space dot;
  - the source window falls back to another selection (`releaseSelection(of:)`).
- **Same profile:** the live web view moves to the other window, with its typed text and load token unchanged.
- **Another profile:** the item is rebound (`rebind`, M9). Its page loads again under the new profile at the same URL, as every cross-profile move does.
- Routing goes through screen coordinates (#302). With several windows under the pointer, the front-most wins (`NSApp.orderedWindows`).

### Into other apps

The drag's pasteboard item (`SidebarDragPayload.pasteboardItem`) carries:

| Type | Content |
|---|---|
| `com.sanskarthapa.aere.sidebar-item` | The item id (as before) |
| `public.url` | The page URL, through `URLCopier.shareable`, so user name and password are dropped |
| `public.utf8-plain-text` | The same URL |
| `public.url-name` | The title (the URL when the title is empty) |

- A tab with no page carries only the id. Folders and Easels carry no payload for other apps.
- The source operation is `.move` inside Aere and `.copy` outside.

### Tests (`DragBetweenWindowsSmokeE2ETests`)

**Test 1:**
- Two windows side by side; a tab dragged over B's row shows `before:<id>` in B.
- The drop: the tab is in Work, selected in B, still the same web view (now in B's window), with the same token and typed text and 1 request.
- A drag released over nowhere changes nothing.
- A drag into a Space of profile "Second": indicator `today:end`, reloaded there under the new profile.
- An incognito window refuses.

**Test 2:**
- The payload is checked on a private named pasteboard (never `NSPasteboard.general`).
- Covered: credentials stripped, untitled pages, a tab with no URL, folders.

**Snapshot:** `m15a-drag-between-windows`.

## 3. Space colour picker: hex, eyedropper, transitions

### Hex row (`SpaceColorPickerCard`, below the presets)

- **Eyedropper `aere.spaceColorEyedropper`:**
  - In the app it shows `NSColorSampler`, which picks any pixel on screen.
  - The colour is converted to sRGB (a Display P3 sample included), written to the field, and applied.
  - Cancelling (nil) changes nothing.
- **Under the XCTest host:**
  - `SpaceColorPickerCard.colorSamplerHook` answers instead of the sampler.
  - Without a hook, the press does nothing and is counted (`refusedSamplerRuns`). A real sampler would take over the owner's screen.
- **Hex field `aere.spaceColorHex`** (a `ScribbleFieldBox`):
  - It accepts `#RRGGBB`, `RRGGBB`, `#RGB` or `RGB`, upper or lower case, with spaces around (`SpaceColorPickerCard.parseHex`).
  - Return applies the value. A bad value gives:
    - `aere.spaceColorHexError` reading "Use #RRGGBB or #RGB";
    - a counted beep and `refusedHexCount`;
    - no change.
  - While typing, only characters that can never be a colour (or more than 6 digits) show the error.
  - Return in the field never closes the card. Esc in the field is the card's Esc: it reverts and closes.
- **Both set the main colour's hue and saturation.** The pad has no brightness: intensity and the light/dark mode decide the tint's depth.
- The field keeps showing the typed or picked value while the main colour is still that one (#303). After a dot drag or a preset, it shows the main dot's colour.
- Other colours follow the harmony as usual.

### Crossfade between Space looks

`Design/SpaceColorTransition.swift`, driven by `BrowserRootView.showSpaceLook(spaceID:theme:color:fades:)`, which `reloadSidebar` calls.

- **What fades:**
  - a Space switch that changes what is on screen;
  - a colour applied at once: preset, hex, eyedropper, Esc back to the old colour. The controller's `fadesNextSpaceLook` comes from the card's `lastChangeFades`.
- **What doesn't fade:**
  - dragging or placing a pad dot, which previews immediately (a fade would trail the pointer);
  - a switch between two identical looks.
- **How it draws:** the new look is painted at once. The old look (`SpaceLook`: theme + colour) is painted over it at alpha 1 → 0 (ease in-out) over 0.4 s. The root view, the sidebar and the bezel each paint their part (`colorFade`, #307).
- **Timing:** ticked by a `Timer` at 1/30 s in `.common` mode, so at most 30 frames a second. A new fade mid-fade hands over: the look it was fading to becomes the one fading out.
- **Finishes at once** (no timer, no frames, counted in `instantCount`) under:
  - Reduce Motion (`AereTheme.reduceMotion`);
  - a window that isn't visible or is occluded;
  - the XCTest host, unless `SpaceColorTransition.animatesUnderTests` is set.
- A window leaving the screen ends its fade.

### Tests (`SpaceColorExtrasSmokeE2ETests`)

**Test 1** covers:
- live validation, the refused Return (beep counted), the long, short and lower-case forms;
- a second colour keeping its harmony;
- `parseHex` edge cases;
- the eyedropper with no hook (refused), with a hook (sRGB and Display P3) and with a cancel;
- Esc from the field reverting;
- an outside click saving a hex colour;
- the reopened field showing the saved colour.

**Test 2** covers:
- an instant switch under the test host;
- with fades on, the old look fully painted on the first frame (pixel check on the bezel), a mixed colour midway, paper at the end;
- at most 30 frames/s, measured;
- a preset fading but a pad click not fading;
- Esc fading;
- an identical-look switch not starting a fade;
- Reduce Motion finishing at once.

**Measured:** 8–10 frames in about 0.42 s (`M15A-METRIC space colour fade`).

**Snapshots:** `m15a-space-colour-hex`, `m15a-space-colour-fade-start`.

## 4. Little Arc "Open in Space" into another profile

**It reloads, with a notice.** WebKit can't move a live page between website data stores (#305):
- a `WKWebView`'s configuration, data store included, is fixed when the web view is made;
- there is no API to rehost a page in another store.

`LittleArcWindowController.promote()`:

- **Same profile:** unchanged, through `Workspace.adoptTab`. The live web view moves, with no reload and no notice.
- **Another profile:**
  1. Captures the tab's `interactionState` and closes the old tab.
  2. Opens a Today item in the target Space with that state (`Workspace.openTab(url:in:…, interactionState:)`). This restores the back/forward list and loads the current page again under the new profile.
  3. Sets `TabWebState.profileMoveNotice` and `reloadedInOtherProfile`.
- **What carries over:**
  - The address and the back/forward history come along: `canGoBack` is true and Back loads the earlier page.
  - Typed form text does not. It was measured empty after the reload.
  - The old profile's cookies and sign-ins stay behind.
- **The banner** `aere.profileReloadNotice` is a `TabNoticeView` banner above the page (the page stays usable). Its accessibility value is the target profile's name.
  - Title: "Reloaded in <profile>".
  - Message (`aere.profileReloadMessage`): "Pages can't move between profiles, so this one was loaded again in <profile>. Its address and back and forward history came along; what you typed into the page and its sign-ins stayed in <old profile>."
  - It goes when you press OK (`aere.profileReloadNoticeDismiss`) or when the tab commits another address (`ProfileMoveNotice.describes`, fragment ignored; checked in `WebKitTab.didCommit`).
  - It waits behind a password or address save banner. It isn't saved across launches.

**Test** (`LittleArcProfilesSmokeE2ETests`):
- Little Arc on Home's profile with two pages, a cookie and typed text is promoted into a Space of profile "Second".
- Checks on the old tab: it is closed, and it has no item.
- Checks on the new tab:
  - it is under Second;
  - `/form` was requested once more;
  - Back works;
  - there is no `arc=1` cookie;
  - the form is empty.
- The banner and its message are present; going Back removes it.
- A second promotion (back to Home's profile) is dismissed with OK.
- A same-profile promotion shows no banner.

**Snapshot:** `m15a-little-arc-other-profile`.

## Limits and untested parts

- **Real drags:** the real `NSDraggingSession` path is untested; tests use in-process tracking only, by rule. That covers:
  - arming the drop zone over the web view;
  - cross-window drops through AppKit's dragging destinations;
  - what Finder, Mail or Notes actually make of the URL payload.
- **Grid:** always 2 columns with shared column and row fractions; no per-row widths, and no 3-column or 1 + 2 layouts.
- **Drop zone:**
  - Dropping a tab onto a pane can't replace that pane; it always adds.
  - Pinned tabs and favorites can be dropped into the card; folders and Easels can't.
- **Cross-window drops:** only between windows of the same (persistent) workspace. A drop onto another window's *page card* isn't supported; only onto its sidebar.
- **Eyedropper:** `NSColorSampler` itself is untested (the hook answers under tests). The picked pixel's brightness is dropped, as for hex.
- **Fades:** in the app the fade's look on a real visible window is untested by the suite (the test host forces it, on occluded windows). The fade doesn't animate the sidebar's light/dark appearance switch; text colours change at once.
- **Little Arc:** nothing new keeps form text across profiles (WebKit can't). The banner's wording is fixed English.

## Decisions for the owner

1. **Grid:** is a fixed 2 × 2 grid enough, or should there be Arc-style 1 + 2 layouts (one pane on the left, two stacked on the right)?
2. **Drop onto a pane:** should a drop onto the middle of a pane *replace* it (Arc) rather than add next to it?
3. **Cross-profile drags between windows:** should they ask first, since the page reloads? *Decided (review, QA pass): no question; they show the same `aere.profileReloadNotice` banner as Little Arc (see QA findings).*

## QA findings (adversarial pass)

`Suite/AdversarialM15aE2ETests.swift`, 10 tests (11 with the later replace-drop test). Lessons #308–#316. Full suite after the fixes (slot 1, 2026-12-04): 403 tests, 378 pass, 25 opt-in skips, 0 failures; 0 WebKit data stores left.

### Attacks that held

- **Layouts:**
  - 30 layout switches in a row.
  - Five more while one pane loads a page that never answers, one shows an alert, and one has crashed. The alert and the crash notice stay in their panes, and the alert still answers.
  - Switches under an open Peek: the layout changes behind it, and the card refuses drops.
  - A grid taken from 4 panes to 1. With 3 panes the third spans the row and the column divider stops at the top row; with 2 there is one row and no row divider.
  - A Space switch and back keeps the grid.
  - No pane reloaded through any of it (load tokens, request counts, typed text).
- **Dividers:**
  - Every divider in every layout dragged 5,000 pt each way at the window's minimum size (560 × 420).
  - Every layout at 200 × 150, a size only code can set.
  - Frames stay finite, inside the split, non-overlapping, and every pane keeps a real size.
- **Grid fractions:** NaN, ±∞ and out-of-range values become `[0.5, 0.5]` or clamp to 0.15…0.85.
- **Database:**
  - Unknown layouts (`'GRID'`, `''`, an SQL-looking string) read as side by side.
  - `grid_fractions` of `'nan,inf'`, `'1e309,-1e309'` or 200,000 characters fall back to halves.
  - Junk `fractions` fall back to equal widths, and the fallback is what gets written back.
  - A v13 store with a split migrates to v14: side by side, its widths kept, grid halves.
  - A v14 store opened a second time while open (`AereStore.open`), and again after a relaunch, is unchanged.
- **Page card:**
  - A folder, an Easel and the tab already shown are never offered.
  - Points just inside the four corners and the exact centre give a target. Points 0.5 pt outside, NaN, ∞ or the most negative double give none. NSRect is half-open, so the far edges belong to the neighbour.
  - A drag taken back over the sidebar, or let go 400 pt outside the window, changes nothing and hides the zone.
  - A tab closed mid-drag is no longer offered, and its drop does nothing.
  - Drops work in compact mode (from the revealed floating sidebar), with the sidebar on the right (the card's left edge), and inside an incognito window (a split in its own workspace, nothing saved).
- **Between windows:**
  - A page with a pending alert arrives with its alert, which answers in the new window.
  - A split pane leaves the split; the moved page is live, with the same token.
  - A folder of another Space isn't taken.
  - A 4,000-character right-to-left title moves. The tab keeps 300 characters of it (since M7), and the payload title is the tab's.
  - The last tab of a window leaves that window on its start page.
  - A private tab's drag never reaches a normal window.
- **Space colour:**
  - `parseHex` takes surrounding whitespace and #RGB / #RRGGBB in either case.
  - It refuses all of these:
    - empty, `#`, `##…`, `#GGGGGG`;
    - 5, 7, 8 or 9 digits;
    - inner spaces, `0x`, `+` or `-`;
    - fullwidth, Arabic-Indic and Devanagari digits;
    - NUL, a bidi override, `rgb(…)`;
    - a 200,000-character paste, refused in under a second.
  - An eyedropper answer of nil changes nothing.
  - Black, white, Display P3 red and green beyond sRGB, and an extended-range colour each give a finite hue and saturation and a valid hex. Their tints keep 7 : 1 in light and dark at intensities 0, 0.5 and 1.
  - A fade interrupted by a second Space switch hands over to one timer (the look it was fading to fades out). No frames are drawn after a fade ends.
- **Little Arc into another profile:**
  - about:blank, data: and crashed pages promote without a crash. The crashed one loads fresh in the other profile, with the banner.
  - A blob: page can't come along, because its blob lived in the old page's process. The new tab shows the "Can't open this page" notice (WebKitBlobResource error 1) under the banner.
  - A page that had started a download: the download finishes, isn't requested twice, and the new tab isn't the file.
  - ⌥⌘N in an incognito window opens a Little Arc that is *not* private (Little Arc always uses the persistent workspace, as since M5). Its promotion never lands in incognito and shows no banner. This is noted as a limit, not changed.

### Bugs found and fixed

| # | Bug | Fix |
|---|---|---|
| 308 | With auto picture in picture on, a playing video dragged to another window was popped out by the window it left, while the other window showed it | The source window forgets the tab (before and after releasing its selection) before the drop |
| 309 | A window closed mid-fade left its fade running (a 30 Hz timer could outlive the window) | `windowWillClose` finishes the fade; the timer invalidates itself once its transition is gone |
| 310 | Fractions that overflow when summed (`1e308,1e308`) or underflow when divided (`5e-324`) gave panes a width of 0 | The normalised values must be positive and finite, else equal widths |
| 311 | A stored split naming one tab twice showed it in two panes | `SplitGroup.init(record:)` drops repeated ids |
| 312 | A restored page that was a POST result sent the form again: a cross-profile reopen (Little Arc, `rebind`), a relaunch or a woken tab | A `.formResubmitted` navigation during a session restore is cancelled and the address loaded with GET |
| 313 | A private tab's drag put its URL on the system-wide drag pasteboard | Incognito windows write only the item id |
| 314 | A NaN colour from the eyedropper would trap in `SpaceRGB.hex` | `SpaceRGB` reads NaN as 0 |
| 315 | The hex field's live check accepted fullwidth digits that Return then refused | ASCII hex digits only, in both |
| 316 | A window that lost its focused tab to another window jumped to the top of Today, not to the neighbour or the split pane that takes its place | The source releases its selection before the drop |

### Owner's default: banner for cross-profile drags

A sidebar tab dropped on a window of another profile shows the same banner as Little Arc's promotion: `aere.profileReloadNotice`, "Reloaded in <profile>".

- **How:**
  - `Workspace.rebind` stores a `ProfileMoveNotice` on the item (`SidebarItem.pendingProfileNotice`, not saved).
  - The item's next tab handle takes it (`Workspace.tab(for:)`).
  - So every cross-profile move that reloads says so. That covers drags between windows, a Space dot of another profile's Space, and folders moved with their tabs.
- **Behaviour:** the banner goes on OK or when the tab commits another address. A same-profile move shows none.
- **Test:** `testACrossProfileDragShowsTheReloadBanner`. It checks the banner and its accessibility value, the from and to profiles, one extra request, the banner going away on another page, and no banner for a same-profile move.

### Left open

- **Real dragging sessions:** the in-process drag path (#77) gets no more mouse events once the dragged row leaves the window, for example when its tab closes mid-drag. The test ends that drag by hand. In the app, AppKit's dragging session belongs to `SidebarView` and ends normally; this is untested, as before.
- ~~**Re-sent forms (#312).**~~ Fixed in the M15 follow-ups (#364, below).
- ~~**Little Arc and incognito.**~~ Fixed in the M15 follow-ups (#361, below).
- **Snapshot:** `m15a-qa-cross-profile-drag-banner`.

### Replace drops (after M15; lesson #370)

`testReplaceDropsRefusalsRapidBackAndForthAndRelaunch`:
- One tab full-card: the card's middle gives no target and a real drag there does nothing; the right edge still reads `right`.
- In [A, B]: A, B, a folder and an Easel give no target on either pane's middle; dragging A onto its own pane does nothing. `replaceInSplit` throws `.alreadyInSplit` for a pane's own tab and the other pane's tab, `.notFound` for a folder and for a pane that isn't in a split.
- C, in another split of the Space ([C, D]), dropped on B's middle: [A, C], C's old split is gone, D and B are in no split.
- Twenty replacements with real drags, alternating panes 0 and 1, each with the first tab not on screen: every round the dropped tab is in its slot, the other pane is unchanged, it is focused, the Space has one split, the web view is in the right pane, every tab stays open and the zone is hidden. Afterwards no tab reloaded (tokens, one request each, same web views).
- The split, switched to stacked, is stored with the last tabs; after a relaunch it has the same ids and layout, the replaced tabs are in the sidebar and in no split, and pane 1 loads the tab dropped there last.
- The earlier `testPageCardDropsRefusalsEdgesCancelsAndLayouts` now expects no target at the card's exact centre (one tab shown).

### M15 follow-ups (after the merge; lessons #361, #364)

- **#361, a private Little Arc.** ⌥⌘N in an incognito window, or a link from another app while an incognito window is in front, opens Little Arc on that window's workspace. It gets the same `.nonPersistent()` data store (same cookies) and the private extension controller, and records no history, favicons or session. "Open in" lists only the incognito Space and opens only into that window. The panel is titled "Little Arc (Private)", and it closes with the last window of its incognito workspace. ATC rules that send an outside link to a Space still do so. `AdversarialM15aE2ETests.testLittleArcPromotionsOfOddPagesIntoAnotherProfile` had recorded the old behaviour and now checks the new one. Test: `M15FollowUpsE2ETests.testLittleArcFromIncognitoIsPrivateAndOpensOnlyIntoItsIncognitoWindow`.
- **#364, "Resend the form?".** WKWebView re-POSTs on Reload when the delegate allows the `.formResubmitted` action. Back onto a `no-store` POST result showed it without a request, and a script's `location.reload()` loads it with GET. Every main-frame `.formResubmitted` action (except a session restore, #312) now waits for `aere.formResubmitPrompt`: Resend / Cancel, guarded like the notification prompt. A new address, closing the tab or another prompt cancels it. Test: `M15FollowUpsE2ETests.testReloadOrBackOntoAFormResultAsksBeforeSendingTheFormAgain` (POSTs counted at the fixture: none while asking, none after Cancel, one after Resend, none on Back or on a script reload, none after closing the tab mid-question).

