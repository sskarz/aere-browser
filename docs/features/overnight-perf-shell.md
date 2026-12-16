# Overnight perf 2026-12-08: the window shell (drawing, layers, switches, sidebar, Command Bar)

Area "shell", stream "runtime". What the window shell costs on the main thread and what it redraws, measured on the
base commit (`ae7795c`) and after each change; three changes shipped (#1020, #1021, #1023), one finding documented
(#1022). Lessons #1020–#1023 (block #1020–#1029).

## How it was measured

- **Probes** (`Aere BrowserE2ETests/Suite/PerfAndDeadCodeE2ETests+Shell.swift`, all in the default suite, `PERF-SHELL`
  lines): Debug test host (slot 2), windows ordered back, Light appearance, 1240 × 800 window where it matters.
  - `ShellDrawCounter` swaps the implementation of `draw(_:)` / `updateLayer()` of every view class in the window that
    defines its own, and optionally `-[NSViewBackingLayer display]` (AppKit's per-layer display pass), and counts
    calls per class. Each measured action ends with `layoutSubtreeIfNeeded` + `displayIfNeeded` + `CATransaction.flush()`
    so the time includes layout, drawing and Core Animation's commit (where layer pictures are prepared).
  - `testShellIdleWindowDrawsNothing`: a loaded page, 3 × 2 s idle windows: draws must be 0.
  - `testShellTabAndSpaceSwitchCost`: 24 tab switches between two loaded tabs; 16 switches between two Spaces with a
    loaded tab each (`switchToSpace`, not animated).
  - `testShellSpaceSwitchWithManyRows`: 20 switches between two Spaces of 40 Today tabs each (one loaded).
  - `testShellParkedRowsFollowTheirTabs`: correctness of #1023 (below).
  - `testShellSidebarWithManyRows`: 300 unloaded Today tabs: unchanged reload, a selection change, `sidebarContent`,
    one tab added at the top, the Today section moved by 2 pt.
  - `testShellCommandBarKeystrokeCost`: 300 tabs, 9 keystrokes × 5 rounds through the field's real delegate.
  - `testShellSidebarCollapseFrameCost`: 3 × (collapse + expand), 20 held-clock frames each (`advanceTransition`).
  - `testShellStripPicturesMatchTheOldConversion`: pixel comparison for #1020 (below).
  - `testShellSampleHotPaths` (removed 2026-12-15; opt-in, `TEST_RUNNER_AERE_SHELL_SAMPLE=<folder>`): runs tab switches, Space switches and
    tab inserts in a loop while `/usr/bin/sample` records the test host; that is how the hot spots were found.
- **Repeats.** Timings are the median of each test's repeats; base and after were each run 3 times
  (`-test-iterations 3`) and the table shows the median of the three medians. The machine was shared with other
  other builds and tests (the untouched tab switch moved between 8.4 and 11.6 ms across runs), so the draw counts
  are the steadier evidence; timings are for comparison only, not absolute (Debug, ordered-back windows).

## Results

| Probe (Debug, medians) | Base `ae7795c` | After | Change |
|---|---|---|---|
| Idle window, 3 × 2 s: draws / updateLayer | 0 | 0 | — (already zero) |
| Sidebar collapse / expand, one frame | 6.34 ms (6.31–6.62) | 5.01 ms (4.95–5.03) | −21 % (#1020) |
| Space switch (2 Spaces, 1 tab each, preset themes) | 13.74 ms (13.28–13.93), 28.5 draws | 8.98 ms (8.90–9.40), 26.5 draws | −35 % (#1020 + #1021 + #1023) |
| ↳ after #1020 only | | 12.17 ms (11.75–12.43), 28.5 draws | |
| ↳ after #1020 + #1021 | | 11.19 ms (11.01–11.24), 26.5 draws | |
| Space switch, 40 tabs per Space (base = with #1020 + #1021) | 38.70 ms (37.45–41.67) | 16.8 ms (15.2–18.6, 6 runs) | −57 % (#1023) |
| Tab switch (2 loaded tabs) | 8.67–11.54 ms, 17 draws | 8.39–8.73 ms, 17 draws | no change (noise) |
| Sidebar, 300 rows, unchanged reload | 1.4–2.3 ms, 1 draw | same | no change needed |
| Sidebar, 300 rows, selection change | 2.1–2.9 ms, 3 draws (2 rows + 1 button) | same | no change needed |
| Sidebar, 300 rows, `sidebarContent` | 0.34–0.38 ms | same | no change needed |
| Sidebar, 300 rows, one tab added at the top | 37.5–41.4 ms, 310 rows redrawn | same | not fixed (#1022) |
| Command Bar, 300 tabs, one keystroke | 1.87 ms (max 18 ms, first keystroke) | same | no change needed |
| **Round 3** (base = `869c3c0`, 3 runs each) | | | |
| Tab switch (2 loaded tabs): draws | 17 | 5 | −12 (#1033) |
| Tab switch: time | 11.42 ms (9.56–12.00) | 8.12 ms (7.98–10.96) | within the noise |
| Space switch (2 Spaces): draws | 26.5 | 14.5 | −12 (#1033) |
| Space switch: time | 9.02 ms (8.37–9.84) | 9.15 ms (8.84–9.52) | no change |
| Sidebar, 300 rows, unchanged reload / selection change: draws | 1 / 3 | 0 / 2 | the button that redrew for nothing (#1033) |
| Page load in a background tab: draws per load | 10 (after the button guards) | 5 | rows (#1033) |
| Page load in the selected tab: draws per load | 16 (after the button guards) | 14 | rows (#1033) |

Where a Space switch's time went (sampled, base): about a third in Core Animation's commit converting the bezel strips'
new pictures from sRGB to the display's colour space (`CA::Render::copy_image` → `vImageConverterConvert`), 13 % in
creating the other Space's sidebar rows (`TabRowView.init`), the rest in the sidebar reload, the pane swap and drawing.
After #1020 the conversion no longer appears in the sample (366 → 1 samples); #1023 removes the row building when
switching back.

## Changes

### 1. Edge-strip pictures are made in the window's colour space (#1020)

`Design/EdgeStripsView.swift` (`EdgeStripView.updateLayer`). Since round 2 (#635) every strip makes its own `CGImage`
for its layer (the bezel ring, the page card's checker shadow and face, the card outline). It was drawn into an sRGB,
ARGB (big-endian) bitmap, so Core Animation converted it — colour matching to the display's profile plus pixel order,
done with vImage on the main thread at commit — every time a strip got a new picture: each Space switch (the bezel
ring repaints), every frame of a sidebar collapse / expand (the card's shadow strips are redrawn per size), a window
resize's settle. Now the bitmap is made in `window.colorSpace` and Core Animation's native BGRA order
(`EdgeStripsView.pictureColorSpace(for:)`, `pictureBitmapInfo`), as AppKit's own backing stores are, and is used as is.

**Same look.** `testShellStripPicturesMatchTheOldConversion` draws every edge-strip view of the window (3) both ways —
the old picture converted into the window's colour space as Core Animation did, and the new picture — Light and Dark,
and compares bytes: worst channel difference 2 / 255 (Light; 20,042 of 432,371 painted pixels differ at all) and 1 / 255
(Dark) — the rounding of matching colours before vs. after anti-aliasing, invisible. Snapshots (`cacheDisplay`) go
through the strips' `draw(_:)` path, which is unchanged. The OutlineCorners and SidebarCollapse classes (which compare
`CALayer.render` of the strips with a fresh draw) pass.

### 2. No repaint of the window's paper when paper fades over paper (#1021)

`BrowserShell/BrowserRootView.swift` (`colorFadeChanged`), `Features/Sidebar/SidebarView.swift` (`colorFade`). A Space
switch starts `SpaceColorTransition` from the old look (a 30 fps crossfade, instant under tests), and every frame
marked the root view (a window-sized paper bitmap) and the sidebar for display. For two looks without a colour (preset
themes) both paint plain paper — only the bezel ring differs, and it still repaints — so the frame painted the same
pixels. They now repaint only when the current Space or the fading look has a colour (and once more after a coloured
frame). Probe: the root view's and the sidebar's draw per Space switch are gone (28.5 → 26.5 draws). Coloured Spaces
fade exactly as before.

### 3. The rows of the Space just left are kept until the next change (#1023)

`Features/Sidebar/SidebarView.swift` (`apply`, `parkedRows`), `Features/Sidebar/SidebarComponents.swift`
(`TabRowView.refreshForReuse`). A Space switch rebuilt every tab row of the Space shown (each a view with a title
label, four buttons, a loading mark, tracking areas and an `ObservationLoop`) and threw away the rows of the Space left.
Now `apply` keeps the rows it takes away when it switches Spaces — removed from the window, still bound to their tabs —
and the next `apply` reuses them by tab identity (as it already reuses rows within a Space); a reused row first shows
its tab's state as it is now (`refreshForReuse`, so a change in the same main-actor turn as the switch is not shown a
turn late). Rules that keep this invisible:
- Only until the next `apply`: one that doesn't switch Spaces (any workspace change: a tab opened, closed, moved,
  selected, renamed…) invalidates and drops them, so a closed tab's handle is never held by a kept row.
- Not when the Space left no longer exists (deleted with its tabs, or with its profile).
- Never the row under the pointer (its hover and its close button's hover would be stale when it comes back); that
  row is dropped as before.
- Kept rows aren't in the window: no accessibility element, no tracking area, no drawing; ids stay unique on screen.
Probe `testShellParkedRowsFollowTheirTabs`: the same row objects come back, a title changed while away shows at once,
and a tab closed while away never comes back (row gone, `aere.tabRow.<id>` not in the window). Switching to a third
Space doesn't reuse them (only rows whose tab is in the Space shown are taken).

## Finding not fixed: AppKit redraws every sidebar row that moves (#1022)

A new tab at the top of Today, a closed one, or a Pinned change (which moves the Today section) redraws **every** row
below it: with 300 rows one insert costs ~38 ms (Debug), 310 `TabRowView.draw` + 310 title-label draws, and
`-[NSViewBackingLayer display]` on ~2,200 layers. The probe moved only the Today section by 2 pt and got the same 310
redraws; moving one row redraws that row. Rows redraw although nothing in Aere marks them: tried and not effective
(each measured): `layerContentsRedrawPolicy = .never` / `.onSetNeedsDisplay` on the rows, rows with their own layer
(`wantsLayer = true`, what a row blend leaves behind in the real app), `canDrawSubviewsIntoLayer`, the section with its
own layer, moves of whole and half pixels. A throwaway experiment (not kept) put 20 views of a test class with only `draw(_:)` into a container in the sidebar's list and in the root view: moving the container, or each view, redrew all 20 — with or without a tracking area, own text drawing or an `NSTextField`. A size-only change of the section or the list view costs ~11 ms (display
pass on every layer, no draw). So the cost is AppKit's, per moved row. Fixing it means not moving row views: a
recycled, visible-rows-only list (as the Easel canvas does for cards) — a larger change than this round allowed
without risking drag and drop, row blends (#487, #489), accessibility ids and the swipe preview. Proposed for a later
round.

## Looked at, nothing to change

- **Idle**: a window with a loaded page draws nothing (0 draw / updateLayer over 3 × 2 s, after settling).
- **Command Bar**: 1.9 ms per keystroke with 300 tabs (the first keystroke of a session ~18 ms); filtering is not
  the cost.
- **Tab switch**: 17 draws (the two rows, back / forward / reload, the address pill, page tool buttons whose state
  changes); ~8.5 ms Debug including the commit.
- **Sidebar reload with 300 rows**: rows are reused by tab identity; an unchanged reload draws one button, a selection
  change two rows.
- **Window paper bitmaps** (m17 pass 2 §3 "Left"): not attempted — a tiled layer would need the dots' phase, the Space
  colour blend and the floating sidebar's clip reproduced with proven pixel identity on screen, which the test host
  can't capture.

## Proposals (not done; would change code beyond this round or a default)

- Visible-rows-only sidebar list (#1022): inserts and closes with hundreds of rows from ~38 ms to the cost of the rows
  on screen.
- Keep rows of more than one Space, or across same-Space changes (needs a check that each kept row's tab still
  exists, which `SidebarView` can't see today), so a Space switch after any change also skips building rows.
- ~~`ScribbleIconButton`: 8–9 of the 17 draws of a tab switch are the header's buttons redrawing although nothing
  visible changed~~ — done in round 3 (#1033).
- `SpaceLookOverlayView` for the bezel ring draws a window-sized bitmap masked to an 8 pt ring during a swipe; a preset
  theme's ring could be the layer's `backgroundColor` (transient memory only).

## Lessons

- **#1020** A layer `contents` `CGImage` that isn't in the window's colour space and BGRA order is converted pixel by
  pixel by Core Animation at commit, on the main thread, every time it is set. Make such pictures in
  `window.colorSpace` with `premultipliedFirst | byteOrder32Little`. Found with `sample` (`CA::Render::copy_image`).
- **#1021** A crossfade between two looks that paint the same pixels needn't repaint: decide per view from what it
  paints, not from "a fade is running".
- **#1023** Reusing views across a view-model switch must re-read the model synchronously: an `ObservationLoop`
  catches up one main-actor turn later, which can be after the view is back on screen (the probe caught it).
- **#1022** AppKit redraws a layer-backed view (and its text subviews) whenever its place in the window changes, whatever
  `layerContentsRedrawPolicy` says; a long list of views costs O(rows) per insert above them.

## Tests

- New: `PerfAndDeadCodeE2ETests+Shell.swift` (8 tests in the default suite then; the sampler and several measurements were removed on 2026-12-15).
- Area run: see the report (PerfAndDeadCode, BrowserShell, SidebarCollapse, SpaceSwipe, Motion, OutlineCorners,
  DesignSystem, SpaceColor, SpaceSwitch, SpacesSidebar, SidebarLayout).

### Round 3 (polish)

Stream "polish" on `869c3c0`. Method as above: Debug test host, slot 2, Light, each probe run 3 times
(`-test-iterations 3`); draw counts were the same in every run, times are medians of medians and noisy (the machine
was shared with other runs).

**Redraw only what changed (#1033).** A tab switch set every header and page-tool button's state (`isEnabled`,
`glyph`, `glyphColor`) and the address pill's, and each set redrew although the value was equal: 8 of the 17 draws of a
tab switch, 9 of the 26.5 of a Space switch, and the one button of an unchanged sidebar reload. Guards on equal values:
- `ScribbleIconButton` (`glyph`, `seed`, `glyphColor`, `iconImage` by identity, hover); its `isEnabled` override no
  longer passes an equal value on to `NSControl` (so neither its own redraw nor the control's runs for it).
- `ScribbleNSButton` (`style`, `isCircled`, `faceSwatch`, `labelSwatch`, `seed`, hover), `GlyphView` (`glyph`, `tint`).
- `AddressPillView.apply`: the pill draws its face and, while loading, the progress line; it now redraws only when
  the loading state changes or the progress changes while loading, and sets its label's colour only when the
  placeholder state changes.
- `TabRowView.apply` (each tab-state change of every row): redraws the row only when the letter badge, the quiet
  (hibernated) colour or the loading state changes, sets the title only when it differs and its colour only when the
  hibernated state changes; hover redraws only on a change.

What still draws on a tab switch (probe `testShellSwitchesRedrawOnlyWhatChanged`, by identifier): the two rows
(selection), the web view, and the window's hidden title bar text field (`NSTitlebarView`, the window title follows
the tab; kept — the title names the window in the Window menu, Mission Control and VoiceOver). On a Space switch: the
bezel ring's 4 strips, the two Space dots, and the rows of the Space shown, which AppKit redraws because they re-enter
the window (#1022's cause, also for parked rows). A real change still redraws: switching between a tab that can go
back and one that can't redraws Back every time, and Back shows the selected tab's state.

| Probe (Debug, medians of 3 runs) | Before (`869c3c0`) | After | |
|---|---|---|---|
| Tab switch: draws / time | 17 / 11.42 ms (9.56–12.00) | 5 / 8.12 ms (7.98–10.96) | |
| Space switch: draws / time | 26.5 / 9.02 ms (8.37–9.84) | 14.5 / 9.15 ms (8.84–9.52) | |
| Sidebar 300 rows: unchanged reload, selection change (draws) | 1, 3 | 0, 2 | |
| Page load, background tab (draws per load) | 10 | 5 | measured after the button guards |
| Page load, selected tab (draws per load) | 16 | 14 | measured after the button guards |
| Idle window (draws) | 0 | 0 | |
| Sidebar collapse / expand, one frame | 4.87 ms (4.55–5.05) | 4.64 ms (4.62–5.04) | no change (not touched) |
| Command Bar open, 300 tabs (new probe) | — | 29.4 ms (28.5–29.6), 11 draws | measured only, see below |

**Command Bar open** (`testShellCommandBarOpenCost`, new): 29 ms Debug from the request to the committed frame with
300 tabs, 11 draws (6 suggestion rows, the card, the field and its editor) — all things that appear. Filtering is
~2 ms (the keystroke probe), so most of it is ordering and keying the panel and the first layout; not changed in this
round (the Command Bar's files belong to another stream); worth a `sample` next time.

**Where a switch's time goes** (`testShellSampleHotPaths`, removed 2026-12-15, with `TEST_RUNNER_AERE_SHELL_SAMPLE=<folder>`, `sample` for
4 s of back-to-back tab switches, after the guards): of the main thread's 2,110 samples, 569 (27 %) are the Core
Animation commit's `display_if_needed` (recording and rasterizing what was marked: the rows' rough boxes — `TabRowView.draw`
alone is 96 — the title field; Core Graphics anti-aliasing and stroking), 268 (13 %) `selectTab` → `refreshSelection`
(reparenting the web view, the sidebar's `apply`, the menu bar's page items), the rest the test's own loop and
run-loop waits. Nothing left stands out as
avoidable work; a further cut would be caching the row's drawn box per size and state (proposal, not done).

**Layer formats** (`testShellWindowBackingFormats`, removed 2026-12-15): the window
has 119 layers with contents, 84 RGBA8 and 35 in AppKit's own "automatic" format (6.25 megapixels, the large
backgrounds). Forcing those 35 to RGBA8 raised the process footprint 103 → 229 MB with identical pixels and no faster
switch (10.05 → 11.06 ms), so AppKit's choice is already the cheap one; nothing changed.

The time per switch didn't move measurably: twelve small button draws are below the noise of a shared machine (the
base's own runs spread 8.4–12.0 ms). The win is work not done (draws and the layer contents they upload), not a
visible latency change.

**Size.** The last ten identical "redraw on appearance change" overrides (pill, rows, folder rows, favorite tiles,
unread dot, Space dots, profile button, sidebar, Scribble and traffic-light buttons) now come from
`ScribbleDrawnView` / `FlippedDrawnView` / `ScribbleDrawnButton`; `FlippedView` (a plain container that draws nothing)
stays as it is. `TransientCardView` (PageTools/PageToolCards.swift) is the zoom indicator's, the page notice's and the
Copied toast's base: flipped, click-through, static text for VoiceOver, hidden until shown, one hide timer
(`scheduleHide(after:)`: 1.5 s zoom, 4 / 6 s notice, `visibleDuration` then the same fade for the toast) and one card
face. `WebViewHostContainerView.swapBanner` holds the shared "same offer → keep, else replace" preamble of the password,
address and profile banners. The last five hand-made hover tracking areas (pill, new-tab row, tab row, pinned-home
button, sidebar resize handle) use `refreshHoverArea`.

Lessons: **#1033** A view that re-applies its whole state on any change (an `ObservationLoop` body, a header bound to
the selected tab) must compare before setting drawn properties: `didSet { needsDisplay = true }` redraws for equal
values, so every unrelated change (a title, a tab switch between equal states) redrew everything it touched. Guard in
the setter (`oldValue`), and for an overridden `NSControl` property don't pass an equal value on to `super`.

### Round 4 (launch)

Stream "launch" on `33435ba`. The core area found ~55 ms of a 100-tab launch outside core code (#1005). Probe
`testShellLaunchCost` (`PerfAndDeadCodeE2ETests+Shell.swift`): a session with 1 / 100 unloaded Today tabs, the first
selected and loaded, is ended and started again 7 times (`teardownSession` → `startSession`: store, `Workspace`, window
restored from its record, first layout and display — the core probe's path), timing `startSession` and counting tab-row
layouts, title-label measures and draws; then the shell's pieces alone on the live session (5 each): `sidebarContent`,
a fresh sidebar's first `apply` (rows built and laid out) and first display in an off-screen window, the 100 rows alone,
an unchanged `reloadSidebar`, `applyRestored` with the selection the window already has, `refreshSelection`, the Space
look. With `TEST_RUNNER_AERE_SHELL_SAMPLE=<folder>` it also `sample`s 8 s of back-to-back 100-tab launches. Debug,
Light, slot 2, shared machine: base and after were each run on the same build otherwise (app file swapped, rebuilt).

**Where the 100-tab launch goes** (sample, base, 2,431 main-thread samples in `startTestSession`): the sidebar's first
`apply` inside `BrowserWindowController.init` is half (1,221): building the 100 `TabRowView`s 560 (three `NSButton`s
each — close, mute, pinned home — 331, their tooltips 65, the label 48, the `ObservationLoop` 56) and laying them out
556 + 304 in the window's first layout; waking the selected tab is 413 (core, WebKit); the first display 103; ordering
the window 54. Of the two layouts, 557 samples (23 % of the launch) were `titleLabel.fittingSize`: every row is laid out
twice at launch (`rowLayouts` 200 for 100 rows; first inside `apply`, again in the window's first layout) and each
layout measured its title text. The restore's second `selectTab` (`applyRestored` re-selecting the same tab) is 0.46 ms
and the unchanged reload 0.59 ms: small, left as they are.

**Titles measured once (#1036).** `TabRowView` keeps its title's height per text (+ font, backing scale, appearance):
plain ASCII text (U+0020–U+007E, non-empty) is measured once for all rows of the same font / scale / appearance,
any other text once per row and text. Text with a line break (`CharacterSet.newlines`) is measured on every layout as
before: its single-line measure follows the label's frame (a fresh `fittingSize` after a layout can differ from the one
the layout used — base behaviour, kept). `testShellQA4TitleHeightsEqualAFreshMeasure` checks every row's title frame
height against a fresh `fittingSize` for 29 titles (the 5 with a line break take the old path and are left out; ASCII incl. all printable characters and 300 W's, accents, CJK,
emoji incl. a ZWJ family, Greek, Hebrew, Thai, Devanagari, Zalgo, tab, RTL override, ligatures, leading combining
mark), after the titles change on live rows (ASCII ↔ other, a crashed tab's "— crashed") and after a sidebar resize,
in Light and Dark; `testShellLaunchCost` checks all 100 launch rows. Rows laid out again (sidebar resize, Space
switch back to parked rows) no longer measure either.

| Probe (Debug, medians) | Base `33435ba` | After (#1036) | |
|---|---|---|---|
| 100-tab launch, `startSession` (7 runs) | 105.5 ms (97.5–112.3); first run of the probe 96.9 (89.0–111.4) | 95.8 (90.9–102.7); 91.7 (89.1–99.2); 89.9 (85.9–94.1) | ~ −10 ms, noisy |
| 1-tab launch, `startSession` | 55.8 ms (46.8–60.8); 51.6 | 56.7 (42.3–57.5); 56.6; 54.3 | unchanged |
| 100 − 1 delta | 49.7; 45.3 | 39.1; 35.1; 35.6 | −22 to −29 % |
| Title measures / row layouts per 100-tab launch | 200 / 200 | 0 / 200 (the ASCII height was measured earlier in the process) | |
| Fresh sidebar, first `apply` with 100 rows | 50.60 ms; 50.63 | 41.37; 41.34; 37.15 | −18 to −27 % |
| ↳ 100 `TabRowView`s alone | 27.27 ms; 26.05 | 24.61; 26.58; 25.50 | not touched |
| Fresh sidebar, first display (off-screen) | 4.41 ms | 4.10–4.25 | not touched |
| Draws / layer displays per 100-tab launch | 390 / 929 | 390 / 929 | unchanged |
| `sidebarContent`, unchanged `reloadSidebar`, `applyRestored` (same selection), `refreshSelection` | 0.18, 0.62, 0.49, 0.04 ms | same | not touched |
| Sample: `TabRowView.layout` / title `intrinsicContentSize` | 662 / 568 samples | 47 / 5 | |

**Checked, not a problem.** A launch whose selected tab is the bottom row of 100 shows that row at once
(`PERF-SHELL launch-scroll`: shown at launch, after 0.5 s and after a reload).

**Not done (proposals).**
- What is left per row is AppKit creating and laying out its views: 100 rows = 300 `NSButton`s (`NSButtonCell` setup
  and appearance resolution, tooltips) + 100 labels + 100 `ObservationLoop`s, ~0.25 ms a row in Debug, and AppKit's
  per-subview layouts in the second pass. Two ways to cut it, both beyond this round's no-change rule: create the
  mute and pinned-home buttons and the unread dot only when first shown (they are hidden in almost every row; tests
  that look up `aere.tabMuteButton.<id>` / `aere.tabHomeButton.<id>` on rows where they are hidden would need to change),
  or build only the visible rows (#1022's proposal).
- Every row draws once at launch, visible or not (`draw TabRowView` 101 with 100 rows, in a sidebar showing ~20): the
  same per-row cost as #1022; a visible-rows-only list would remove it too.
- Rows are laid out twice at launch (`rowLayouts` 200). After #1036 the second pass costs little in the rows' own code;
  laying the root view out before the first `reloadSidebar` would likely remove it but changes the order of the
  window's first layout passes, so it was left.

Lesson: **#1036** `NSTextField.fittingSize` is a full text measure (`cellSizeForBounds:` through a temporary layout
engine) every time it is asked; a row that reads it in `layout()` measures again on every layout of every row. Keep it
per text (and font / scale / appearance); single-line text without line breaks doesn't depend on the label's width,
text with a line break does.

## Size

App code in the shell folders, base `ae7795c` → this branch (`wc -l` of every `.swift` file in the folder; tests and docs
not counted): **−618 lines net (+701 / −1,319 over 44 files)**.

| Folder | Before | After | Change |
|---|---|---|---|
| BrowserShell/ | 8,727 | 8,517 | −210 |
| Design/ | 3,825 | 3,897 | +72 (gained the shared bases below) |
| Features/Sidebar/ | 3,543 | 3,502 | −41 |
| Features/CommandBar/ | 1,168 | 1,150 | −18 |
| Features/PageTools/ | 1,465 | 1,415 | −50 |
| Features/Peek/ | 265 | 260 | −5 |
| Features/LittleArc/ | 398 | 393 | −5 |
| Features/Easels/ | 2,381 | 2,208 | −173 |
| Features/Notes/ | 2,249 | 2,239 | −10 |
| Features/Library/ | 2,018 | 1,914 | −104 |
| Features/History/ | 498 | 459 | −39 |
| Features/Shortcuts/ | 1,170 | 1,157 | −13 |
| Features/SiteSearch/ | 504 | 494 | −10 |
| Features/Capture/ | 1,220 | 1,208 | −12 |
| **Total** | **29,431** | **28,813** | **−618** |

**Dead code: none left to remove.** Every declaration in these folders was checked for whole-word references across
`Aere Browser/`, `Aere BrowserE2ETests/`, `Aere BrowserUITests/` and `tools/`. The only single-reference names are
AppKit callbacks called by name (`windowDidBecomeMain`, `controlTextDidBeginEditing`, `textDidChange`,
`textViewDidChangeSelection`, `insertLineBreak`, `makeCoordinator`, NoteTextView's paste / panel / font overrides).
Twelve small hooks are used only by tests (`paneWidths`, `cardFrame`, `resetBoxCache`, `stripRedrawRequests`,
`CaptureStore.setLimits`, `EaselImageStore.fileNames`, `menuItemIsEnabled`, `resetZoom`, `isAnimatingZoom`,
`LibraryCard.setSearch`, `KeyCombo.namedKeyCode`, an `accessibilityRole` override) and stay. The earlier passes
(M17, 2026-12-06) had already taken the dead code out; what was left is duplication.

**Duplication merged** (behaviour, ids, strings, drawing and timing unchanged; each step built and its feature suites
run):
- `NSView.refreshHoverArea(_:active:)` (Design/ScribbleControls.swift) for 16 copies of the hover tracking-area code
  (each site keeps its `activeIn…` option).
- `ScribbleDrawnView` / `FlippedDrawnView` / `ScribbleDrawnButton` (Design/ScribbleCards.swift) for 56 identical
  `viewDidChangeEffectiveAppearance { needsDisplay = true }` overrides. The base has an explicit
  `nonisolated deinit {}` (#1030).
- `PressableRowView` (hover, press, click-released-inside, VoiceOver press) for the suggestion, Library, Library
  capture and History rows; inner buttons keep their clicks through `passesClick(to:)` (#1031); the suggestion row
  still tells a pointer click from VoiceOver's press (#132).
- `GlyphItemRowView` (Notes/NoteRowView.swift): `EaselRowView` and `NoteRowView` were two ~150-line copies.
- `BrowserWindowController`: `presentCard(_:_:identifier:)` / `presentCard(_:besides:)` for 23 overlay
  presentations (the colour picker and the clear-data card keep their own dismiss handling), Today / Pinned tab menus
  and the folder menu merged (same items, ids and order), closed Easel / Note pushes and reopening merged
  (`restoreClosed`), `showRename`, `spaceAnchor`, one profile-change closure, one store block for the Command Bar
  providers, one-line shortcut cases, `return AereSound.beep()` guards.
- Space swipe: one start gate (`swipeMayStart` + `swipeGateLog`, the log text unchanged) and one preparation
  (`prepareSwipe`, #470 / #480 kept) for 3 + 2 copies; `SpaceSwipeModel.abandon(becoming:)` for cancel / reject /
  reset; `SpaceSlideController.step(to:)` for `tick` and `advance`.
- `ScribbleLabels.makePlain` (4 bare text fields) and `ScribbleLabels.identify` (16 id pairs);
  `ScribbleCardPainter.drawStatusMark` (Copied toast + page notice, same seeds and coordinates);
  `ScribbleGlyph.stroke(…, wobble:)` for 4 inline strokes (same seeds and wobbles).
- `TransientCardView` (PageTools/PageToolCards.swift): one hide timer and card face for the zoom indicator, page
  notice and Copied toast (same ids, delays and fade); `WebViewHostContainerView.swapBanner` for the password,
  address and profile banners; `WebViewHostContainerView.clearNotices()`.

Lessons: **#1030** Under `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` a shared NSView base class needs an explicit
`nonisolated deinit {}`; its implicit deinit is MainActor-isolated and a subclass's `nonisolated deinit` (removing
observers) then fails to compile. **#1031** Rows that hand clicks to inner buttons, moved onto a base `hitTest` that
answers `self`, must not call `super.hitTest` themselves; use a hook (`passesClick(to:)`). **#1032** In zsh,
`VAR=x eval cmd` doesn't pass `VAR` to the command: export `AERE_E2E_DD` before `tools/e2e.sh`, or the run builds in
the slot's shared derived data.

## QA

### QA

Tests `testShellQA…` in `PerfAndDeadCodeE2ETests+Shell.swift` (9): parked rows (#1023) equal fresh rows after the tab's state changed while away (pinned, Today folder, Split members, muted / crashed / hibernated / loading; same views come back; label, value, help, visible parts and layout equal a fresh row's, pixels equal for rows with static colours), parked rows are out of the window / findable by nobody / released with their tab handle once the tab is closed (weak references), A→B→C→A, 12 unawaited switches and A↔B ping-pong never duplicate or mix rows, a Space deleted while parked or shown, a tab closed from a second window while its row is parked, incognito and another profile; colour fades (#1021) paper→paper, paper→coloured, coloured→paper, interrupted both ways, finished at once, a previewed colour: the last repaint of root and sidebar saw no fade and the sampled sidebar pixels equal a window that never faded; strip pictures (#1020) get a picture in Light / Dark under sRGB, Display P3, generic RGB, Adobe RGB, extended sRGB and generic grey; hover areas (one own area, `.inVisibleRect`, enter / exit shows the close button) after resizes.

Found and fixed: a window colour space that is not RGB (generic grey) gave `CGContext` no context for the ARGB picture, so no strip got a picture (#1024): `EdgeStripsView.pictureColorSpace` returns the window's space only when its model is RGB, else sRGB. Not seen with a real display (their profiles are RGB); defensive.

Lessons: #1024 above. #1025: comparing a live row's pixels with a detached fresh row's differs for text / glyphs in a dynamic colour (`inkSecondary`: hibernated title, muted speaker) with or without parking (control: a row that never left the window differs by the same ~4,800 bytes, max 19), so the test compares those rows by structure and the rest by pixels. #1026: sampling the window's outer edge compares the bezel, which differs per theme: sample inside the sidebar. #1027: an ordered-back test window doesn't always call `updateTrackingAreas` after a resize; call it (twice) to prove the refactored helper replaces rather than adds.

Not tested: the row under a real pointer (the pointer position is the machine's), real two-finger swipes into a parked row, a window moved between real displays with different profiles.

### QA round 3

Six tests `testShellQA3…` in `PerfAndDeadCodeE2ETests+Shell.swift` try to break the #1033 redraw guards and the shared bases; no bug found, nothing in the app changed:
- `GuardedSettersRedrawOnRealChanges`: `ScribbleIconButton` (glyph, seed, glyphColor, a different `NSImage` of the same size, `isEnabled` both ways with the real value kept, hover in / out), `ScribbleNSButton` (style, isCircled, faceSwatch, labelSwatch, seed) and `GlyphView` (glyph, tint) draw for a real change and not for an equal one (counted by `draw(_:)`); the pixels of a replaced picture, a disabled button, hover and the open lock / warning tint differ from the old look and return to it.
- `LiveChromeFollowsStateAndAppearance`: Back / Forward follow the selected tab over 10 switches with the same pixels each time; Light → Dark → Light with equal values repaints a row, the pill and a header button (pixels differ in Dark, equal to the first Light ones after returning; the title resolves to light text in Dark).
- `RowAndPillFollowEveryState`: a row's crash title, hibernate / wake (colour and badge back to the same pixels), loading start / stop, a title change during a load (text follows, the row doesn't redraw), a favicon arriving and going, a new host letter; the pill's placeholder colour with no host and ink with one, no draw for progress while idle, a draw when loading starts and when progress moves, the line gone (pixels equal to idle) when loading ends, lock / open lock follow the URL.
- `ParkedRowComesBackQuiet` (#1023 + #1033): hibernated + new host while parked; the same view returns with the colour of a fresh row.
- `TransientCardsShowRestartAndHide`: page notice (0.5 s override), zoom indicator (1.5 s) and toast: ids and VoiceOver values, click-through, a second show restarts the timer (the first never hides the second), one toast per host, a toast released while showing leaves nothing (weak reference gone, no crash when the timer fires).
- `BannerSwapsOnOneTab`: profile-reload banner on a background tab is not on screen, shows on selection, a new notice replaces it (new view, one banner), switching tabs away and back, OK dismisses and clears the state, the same notice set twice makes one banner. Password and address banners share `swapBanner`; their own suites (PasswordsE2ETests, AddressAutofillE2ETests) cover them with real offers (an offer can only be built by the managers).

Lessons: **#1034** Reading `NSView.needsDisplay` back is not reliable in a probe (after a bitmap capture or a layout pass the same set reads true or false); count `draw(_:)` calls instead. **#1035** A tab opened with `load: false` is hibernated: its row title is in the quiet colour from the first draw, and selecting it wakes it, so the real load then overwrites hand-set state (`isLoading`); use a loaded fixture tab for state that must stay as set.
