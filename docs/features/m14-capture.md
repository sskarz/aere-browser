# M14: Capture

Aere's Capture, drawn in Scribble: take a picture of part of a page, or of the whole page from its top to its bottom, and send it to the clipboard, a file, or an Easel. No SQLite schema change (v17 is Notes, v18 Live Folders, on other branches).

## Commands, shortcut, menu

| What | Where |
|---|---|
| Capture Region | ⇧⌘2 (`BrowserShortcut.captureRegion`, rebindable in Settings ▸ Shortcuts, section Page), File menu, Command Bar `AppCommand.captureRegion` |
| Capture Whole Page | File menu, Command Bar `captureWholePage` |
| Capture Region to Clipboard | File menu, Command Bar `captureToClipboard` (picks a region, copies, no card) |
| Capture Region to Easel | File menu, Command Bar `captureToEasel` (picks a region, adds it to the most recently used Easel or a new one; no card) |

⇧⌘2 is free: macOS keeps ⇧⌘3 / 4 / 5 / 6, and `ShortcutBindings` refuses them as reserved. The four commands are in `AppCommand.pageCommands` (so incognito offers the first three), in `selectedPageCommands` and in `captureMenuCommands` (kept out of the Tools menu). Pressing a capture key or running a capture command with an Easel or Note selected is quiet (`ignoredPageRequests` + 1, no beep) and the File menu items are disabled by `PageMenuModel`, exactly like Print and Copy URL. A Peek open over an Easel gives the page back.

Which page: the Peek's when a Peek is open, else the focused Split View pane (the selected tab), else the selected tab.

## Region mode (`Features/Capture/CaptureOverlay.swift`)

`CaptureOverlayView` (`aere.captureOverlay`) covers the whole window root view above the page:
- A flat ink veil (alpha 0.22, no blur, no gradient), a crosshair cursor, and while dragging a hand-drawn rough outline (`aere.captureSelection`, accessibility value `x,y,w,h` in page points) with the veil cut out of the rectangle and a size label ("230 × 150") on a Scribble tag.
- Mouse up captures. Esc, a right click, or a press outside the page card cancels; a click without a drag keeps the picker open; a rectangle under 4 pt on a side is refused ("too small").
- It fades in through `AereMotion` (`Timing.captureIn` 0.12 s, `captureOut` 0.08 s, `Kind.captureIn/captureOut`); instant under Reduce Motion, hidden windows and the test host unless a hook is set. Opening it never closes a Peek; opening it dismisses any other overlay card and the Command Bar. A second ⇧⌘2 closes it. A selection change (another tab, a Split focus change) cancels it.

### Snapping to parts of the page (`Engine/CaptureSnap.swift`)

While the picker is up, the part of the page under the pointer is outlined (the veil is cut out around it, its size on a tag) and one click captures it fitted to its edges, no drag needed:
- A part is found in Aere's script world from `elementFromPoint` (through open shadow roots; an SVG's shapes count as the SVG; an iframe is one part). Walking up, media (img, picture, video, canvas, svg, iframe, embed, object), meaningful blocks (article, section, figure, table, pre, blockquote, li, p, headings, lists, form, …, or a matching ARIA role) and any block that draws its own box (background, border, shadow) count. Inline text never does (it outlines its paragraph); hidden, transparent and tiny (< 12 CSS px) elements are skipped; a wrapper with the same box as its child adds nothing; walking stops at anything covering 90 % of the viewport (media excepted).
- The innermost part is outlined first; ↑ grows it to the part around it, ↓ shrinks it back; moving inside a grown part keeps it. Click, Return or Space captures. A click on bare page keeps picking; a drag of 4 pt or more still picks any rectangle; a thin drag starts over.
- The outline glides between parts (`AereMotion.Timing.captureSnap`, 0.10 s, fast-start curve; instant under Reduce Motion and in the test host). A hint tag sits at the bottom of the page.
- Scrolling over the veil scrolls the page; the parts are asked for again once the scroll settles (120 ms), and a click after a scroll measures again.
- A part all on screen (or fixed / sticky to it) is captured from the screen; a part that runs past the screen is drawn whole from WebKit's page PDF at its place in the page (no scrolling), cut at the capture limits with a notice. Parts are clipped by their scrolling ancestors.
- No snapping on a pinch-magnified page; a page that doesn't answer within 0.5 s gets no outline. Tests: `CaptureE2ETests+Snap.swift`.

`WebKitTab.captureRegion` uses `WKWebView.takeSnapshot` with `afterScreenUpdates` at the window's backing scale (2× here: 230 × 150 pt gives 460 × 300 px).

## Whole page (`Engine/PageCapture.swift`)

1. The document is marked in Aere's content world (`window.__aereCaptureMark`) and its height is read there (`max(documentElement.scrollHeight, body.scrollHeight)` × page zoom).
2. WebKit renders the page as PDF slices (`createPDF` with a rect, ≤ 4,096 pt each), the PDFs are rasterised off the main actor into one bitmap with a 40 MP budget (the scale drops from the screen's to as low as 1× before the page is cut), a 16,384 px side cap, white behind the page, each PDF page clipped to its own box (#581).
3. Cap: 16,384 pt tall. A taller page (or one the budget can't hold) is cut and the card's notice says so ("The page is taller than 16,384 pt: the top 16,384 pt were captured.").
4. The mark is checked between slices and after the last one (`WebKitTab.captureStageHook("rendered")` lets a test navigate exactly there); a navigation gives `.pageChanged`, a crash `.crashed`, a closed tab `.noPage`. Refusals are `aere.pageNotice`, never an alert. No scrolling of the page, so `window.scrollY` is untouched.

Measured (test host, 2× display): a 3,000 pt page 830 pt wide gives 1660 × 6000 px; a 20,000 pt page is cut at 16,384 pt and comes out 830 × 16,384 px (scale 1).

## The result card (`Features/Capture/CaptureCard.swift`)

`aere.captureCard`, an in-window `OverlayCardView` in its own layer (`aere.captureCardLayer`) so a Peek stays open under it. Contents: thumbnail (`aere.captureThumbnail`, ≤ 560 × 420 px, a tall page shows its top), caption "W × H px · Region|Whole page" (`aere.captureCaption`), a notice line (`aere.captureNotice`: the cut note first, then "Copied to the clipboard", "Saved “name.png”", "Added to “Easel”" or a problem), and the buttons Copy (`aere.captureCopyButton`), Save… (`aere.captureSaveButton`), Add to Easel (`aere.captureEaselButton`) with a "▾" picker (`aere.captureEaselPicker`, items `…new` and `….<easel uuid>`), Done (`aere.captureDoneButton`). Esc closes the card (before it would close a Peek). The card is 470 pt wide.

- **Copy**: PNG and TIFF on the pasteboard (`CapturePasteboard`: `NSPasteboard.general` in the app, a private `<testNamePrefix>.test-capture.<storage id>` board under tests).
- **Save…**: the save panel (`SavePanelRequest(purpose: .capture)`, suggested name "Capture of <title>.png", PNG only); under tests answered by `savePanelResponder`. Cancel writes nothing and is not an error.
- **Add to Easel**: the picture is re-encoded to ≤ 1,280 px wide and ≤ 4 MB (`EaselImageStore`'s limit), stored as a file under `EaselImages/<profile>/<easel>/`, and becomes a clip card (`EaselDocument.Clip`: url, title "Capture · <page title>", width 320, height from the aspect ratio inside the card's 170×130…640×520 size limits, placed at the Easel's visible origin with a cascade). The page stays selected; the button goes to the most recently used Easel (`workspace.lastUsedEasel`) or a new one in the current Space, the picker to a chosen one.

## Library store (`Features/Capture/CaptureStore.swift`)

Captures are kept for a future Library: `<storage root>/Captures/<profile id>/<uuid>.png` with a sidecar `<uuid>.json` (`CaptureRecord`: id, profileID, sourceURL with credentials stripped by `URLCopier.shareable`, one-line title ≤ 200, date, pixel size, kind, byte count). A `nonisolated` class on its own serial queue; writes are atomic (picture first, then sidecar; a capture without a sidecar is removed), pruned after each save to 200 captures and 500 MB per profile (the newest always stays), removed with the profile (`Workspace.deleteProfile`), listed newest first. API: `save`, `list(profileID:)`, `record(profileID:id:)`, `fileURL`, `delete`, `removeProfile`, `setLimits` (tests). Sidecars are decoded strictly (UUID file names, matching profile); junk is ignored. Nothing is cleared by Clear Browsing Data yet.

## Incognito

Clipboard and file only: the card has no Easel button or picker, `captureToEasel` is not offered and refuses with "Incognito windows have no Easels." even when called directly, and nothing is written to `Captures/` (an incognito workspace has no store).

## Tests

- `CaptureSmokeE2ETests` (5): region pixels by shortcut with real drags (and scale), Esc mid drag / outside click / right click cancel with no card and no file, the Command Bar path, whole-page 3,000 pt, the over-cap page.
- `CaptureDestinationsE2ETests` (7): Peek, Split focused pane, navigation mid-capture (region and page), Copy (PNG + TIFF on the private board), Save (+ cancel) through the hook, Add to Easel (new, last used, chosen, whole page downscaled, picture is a file, survives a relaunch), incognito.
- `CaptureRulesE2ETests` (5): Easel selected is quiet and the menu is disabled, a Peek over it re-enables capture, rebinding + reserved key + relaunch, store (caps, newest first, junk, delete, profile removal), kept without credentials and removed with the profile, Light / Dark picker and card (fade through AereMotion, buttons don't overlap, snapshots `capture-picker-light|dark.png`, `capture-card-light|dark.png` in the slot's snapshot folder).
- Regression: PrintSave, ShortcutsAudit, ShortcutsSearchPiP, Easel*, Notes*, Peek, SplitView, ControlsAudit, PerformanceBudget, MotionTokens, CommandBarV2 (see the report for counts).

## Limits and not verified

- Real trackpad / mouse feel of the picker on screen, real clipboard and save panel, a real Retina vs non-Retina display, and a real page's lazy-loaded images (a page that loads content on scroll shows only what has loaded) are untested.
- `takeSnapshot` and `createPDF` render what WebKit paints.
- Pages taller than 16,384 pt are cut; wider-than-window pages are captured at the window's width.
- No Library UI yet: the store is only an API. Capture does not use ⇧⌘3/4/5.

## QA findings

New class `AdversarialCaptureQAE2ETests` (22 tests, all passing; with the neighbouring classes 108 tests, 0 failed, 0 data stores left, `Suite/AdversarialCaptureQAE2ETests.swift`). Bugs found and fixed (details in lessons #585–#589):

| Found | Fix | Test |
|---|---|---|
| A Peek opened while the picker was up left the picker over the page under the Peek; a Peek closed under it left the veil over nothing | `showPeek` cancels the picker, the Peek's dismissal calls `cancelCaptureIfTargetChanged` | `testAPeekOpenedOrClosedWhilePicking…` |
| Add to Easel put the card off screen when the Easel was open (scrolled, zoomed) in another window and not in the capturing one | `placeClip` reads any window's live canvas | `testAnEaselOpenInAnotherWindow…` |
| The last picture's PNG and thumbnail stayed in memory after the card closed / after a direct command | released at card dismissal and after direct delivery | memory + 50-captures tests |
| `Captures/` readable by other accounts; unbounded address in sidecar and clip | 0700 / 0600; `CaptureStore.bounded` (2,048 characters) | store / privacy / address tests |

Attacked and held: every way out of the picker (Esc, right click, outside click, second ⇧⌘2, the command again) with the animated path through `AereMotion` holds (no overlay left, fading overlay takes no clicks, the page has the keyboard back); tab switch, closing the tab and a Space switch cancel; an animated sidebar collapse / expand while picking (the veil follows the page, a drag in the newly covered area captures); resizing the window mid drag; the Command Bar; two windows each with their own picker; a window closed with a picker up; click / 1 × 1 / 3 × 3 drags keep picking, 4 × 4 is the smallest capture, reverse drags equal forward ones, a drag out of the page and the window is clamped, a press in the sidebar cancels, a drag from one Split pane over the other is clamped to the first; Reduce Motion; about:blank and data: pages refused without a picker, a crashed page (before and during a whole-page capture) refused with the crash notice, a page at zoom 150 % (9,000 px for a 3,000 pt page, top and bottom colours right), a fixed header (drawn once, at the top), a 3,000 px wide page (captured at the window's width from its left edge), a page that grows forever (cut at 16,384 px, done in 0.1 s), same-origin and cross-origin iframes (pixels present), a PDF in the tab (captured, 1660 × 1412); Add to an Easel that was deleted, archived, or deleted while the picture encoded ("That Easel is gone." / "couldn't be added", no picture file left, the card still works); 50 captures in a row into one Easel (1.4 s, 12 KB document, a file each, all ≤ 1,280 px and ≤ 4 MB, Library has 50 + 50 files in step); Save to a missing folder, to a directory with content and to a read-only folder (notice on the card, buttons wake, nothing replaced); Copy leaves `NSPasteboard.general` alone; the store under 60 concurrent saves with a cap of 5 (exactly 5 + 5 files, newest stay, no temp files) and under the byte cap (the newest always stays); hostile titles (bidi, control, line separators, 10,000 characters) cleaned in the record and in the sidecar text; credentials in a page address in neither sidecar nor clip; incognito writes no picture, sidecar or Captures folder anywhere under the storage root; a profile deleted while a whole-page capture ran leaves no folder; every capture route is quiet on a Note and a Peek over it gives the page back.

Measured (`CAPTURE-QA-METRIC`): four 16,384 px whole-page captures of a noisy page: footprint 269 MB (after warm-up, with allocator noise) to 123 MB after the cards closed; zoom 150 % 1660 × 9000 px; a 10,000 pt page comes out 1360 × 16,384 px (the scale drops to 1.64 so the side stays within 16,384 px).

Not tested / owner's decisions: a page's fixed header is drawn once only because WebKit's `createPDF` does it (verified for a 10,000 pt page, not for every site); lazy-loaded content below the fold is captured as loaded; the real clipboard, save panel, trackpad and 120 Hz feel; what happens to the picker when the Command Bar is opened over it was only checked for leaving nothing behind after dismissal. The picker has no keyboard route to nudge or resize a selection (only Esc to cancel).
