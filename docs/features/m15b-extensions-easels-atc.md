# M15b: Web Extensions, Easels, ATC for In-App Links

M15b finishes three M6 features (`docs/features/atc-blocking-boosts-extensions-easels.md`).

- **Web extensions:** tab and window events, run-time site access, toolbar icons and badges, popup sizing, signed CRX files only, and installing from a Chrome Web Store address.
- **Easels:** rename, card resizing, an undo history that is saved, clip pictures stored as files, and pen pressure.
- **Air Traffic Control:** an optional rule-following mode for links clicked inside Aere.

Lessons: `docs/bugs-and-lessons.md` #330–#343. Schema: v15 (v14 is a no-op reserved for M15a).

## 1. Air Traffic Control for links clicked inside Aere

**What it does.** Before M15b, ATC only routed links from other apps (`handleExternalURLs`). Now an optional switch also sends some links clicked inside Aere through the same rules. The switch is off by default and lives in the ATC card: `aere.atcInAppLinksToggle`, "Also route links clicked inside Aere (new-tab links to another site)".

**Which links are routed.** Only new-tab links:
- a `target=_blank` link (the `.linkActivated` branch of `createWebViewWith`);
- a ⌘-click or middle-click (the new-tab branch of the navigation policy in `WebKitTab`).

**Which links are never routed:**
- a plain same-tab click;
- script `window.open`, so OAuth popups keep their `window.opener`;
- a link to the same site (`Workspace.site(ofHost:)`, the registrable-domain heuristic);
- a link whose matching rule targets the Space the link was clicked in;
- anything in incognito, which would carry a private link into a persistent Space;
- a non-http(s) link.

**Where routed links go.** The first enabled matching rule decides:
- a rule with a Space opens the link in that Space, and the window follows;
- a rule with no Space opens it in Little Arc;
- with no matching rule, the link opens next to its page, as before.

**Code.**
- `AirTrafficControl.inAppRoute(for:from:sourceSpaceID:)` picks the route.
- `TabHost.tab(_:routesNewTabLinkTo:)` defaults to `false`. `Workspace` implements it and hands the link to `inAppLinkRouter`, which `AereAppController.makeWorkspace` sets. That router opens the link and records it in `routedInAppLinks` for tests.

**Storage.** Meta key `atc_route_in_app_links` = `"1"` (absent = off). It is not an `AereSettings` key, so it doesn't collide with M17-perf2's settings edits. `AereStore.storedMeta(_:)` was added for tests.

**Test.** `ATCInAppLinksSmokeE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOn` covers:
- off by default;
- the switch;
- `target=_blank` routed to the rule's Space;
- ⌘-click routed;
- a plain click not routed;
- same-site not routed;
- an own-Space rule not routed;
- incognito not routed;
- the setting kept after a relaunch.

## 2. Web extensions

### Tab and window events

`ExtensionManager` tells each profile's `WKWebExtensionController` what happens to tabs and windows. Incognito windows report to the private controller.

| Event | WebKit call | When |
|---|---|---|
| New window | `didOpenWindow` | A window is first synced while the controller has contexts |
| Window closed / focused | `didCloseWindow` / `didFocusWindow` | `BrowserWindowController.windowWillClose` / `windowDidBecomeMain` |
| New tab | `didOpenTab` | `syncTabs(of:)` (after `reloadSidebar` and selection changes) finds a tab it hasn't announced |
| Tab closed | `didCloseTab(_:windowIsClosing:false)` | `WebKitTab.close()` calls `WebKitTab.extensionEvents?.tabWillClose` before tearing down the web view |
| Tab activated | `didActivateTab(_:previousActiveTab:)` | The window's selected tab changed since the last sync |
| Tab moved | `didMoveTab(_:from:in:)` | The order changed: only tabs outside the longest increasing run of old indexes are reported (one drag → one event) |
| URL / title / loading / muted | `didChangeTabProperties` | `WebKitTab.syncState` / `setAudioMuted`; changes are merged per tab and sent once per run-loop turn |

Details:
- A tab hidden by a Space switch is not reported as closed. `extensionTabs` lists the current Space's tabs only, so WebKit sees the other Space's tabs disappear from `tabs(for:)`.
- When a context loads, the windows and tabs that already exist are recorded without events (`adoptExistingTabs`). WebKit enumerates them itself, so announcing them would duplicate `onCreated` (#342).
- `ExtensionManager.sentEvents` lists every call made, for tests.
- WebKit hides a tab's `title` and `url` from an extension without host access to that site; the `tabs` permission is not enough (Safari's rule, #330). An extension with host access sees `tabs.onUpdated` with the title.

### Run-time site access (URL-access prompts)

`webExtensionController(_:promptForPermissionToAccess:in:for:completionHandler:)` was not implemented before M15b, so WebKit denied every such request. WebKit asks it, for example, when `scripting.executeScript` targets a tab the extension can't access yet.

It now shows `ExtensionSiteAccessCard` (`aere.extensionSiteAccessCard`), centred in the window. The title reads "Allow "<name>" on <site>?". The answers:

| Button | Id | Effect |
|---|---|---|
| Always Allow on This Site | `aere.extensionSiteAccessAlways` | Adds `<scheme>://<host>/*` to the extension's granted match patterns (removed from denied); saved in `extensions` |
| Allow Once | `aere.extensionSiteAccessOnce` | Grants the URLs until `ExtensionManager.allowOnceDuration` (60 s); not saved |
| Don't Allow | `aere.extensionSiteAccessDeny` | Adds the pattern to the denied patterns (not asked again; removed from granted) |
| Click outside / Esc | — | Denied, not remembered |

Details:
- Patterns have no port, so `http://localhost/*` covers every localhost port, as in Chrome.
- If the request came from the extension's popup, the popup is kept alive behind the card (`ExtensionPopupCard.keepsPopupOnDismiss`) and shown again after the answer, so the popup's script gets its result (#331). An outside click closes both.
- `siteAccessPromptCount` counts the prompts, for tests.

### Toolbar: icon, title, badge

`ExtensionManager.toolbarEntry(for:name:tab:inPrivate:)` reads the action for the selected tab: label, icon (18 pt), badge text, `hasUnreadBadgeText` and `isEnabled`.

`ExtensionToolbarButton` is a `ScribbleIconButton` subclass; `ScribbleIconButton` is no longer `final`. It shows:
- the extension's own icon;
- the action's title as its tooltip;
- a badge pill in the bottom-right corner, at most 4 characters. The pill is ink, or the red accent while the badge is unread. Its `accessibilityValue` is the badge text.

Opening the extension (`performAction`) marks the badge as read. The toolbar refreshes on selection changes, so a per-tab badge follows the selected tab.

**Placement.** The toolbar still sits under the sidebar's address pill: the header has no room for it.

### Popup sizing

M7's sizing is kept and is now tested: the popup card takes the popup page's `intrinsicContentSize`, clamped between 120 × 40 and 800 × 600, the same caps as Chrome.

### CRX3 signatures

`CRXVerifier` (`Features/Extensions/CRXVerifier.swift`, `nonisolated`, runs in the detached install task) checks a `.crx` before anything is unpacked.

It parses the protobuf header field by field:
- field 2: RSA proofs;
- field 3: ECDSA proofs;
- field 10000: `signed_header_data` (`SignedData { crx_id }`);
- the header is capped at 1 MB.

Each proof is verified over `"CRX3 SignedData\0" · LE32 len · signed_header_data · archive`:
- RSA PKCS#1 v1.5 / SHA-256, with Security `SecKey` after unwrapping the SPKI;
- ECDSA P-256 / SHA-256, with CryptoKit.

A file is accepted only if all of these hold:
- it has at least one proof;
- every proof verifies;
- one proof is made with the key whose SHA-256 prefix is `crx_id`. That key is the developer key, so the extension id (`crx_id` as letters a–p) is bound to the archive.

| File | Result (message in the Extensions card) |
|---|---|
| Unsigned (no proofs) | `unsignedCRX`: "…isn't signed by its developer" |
| Archive changed after signing | `badCRXSignature`: "…changed after it was signed" |
| Signed, but not with the `crx_id` key / no signed data / garbage header | `badCRXSignature` / `malformedCRXHeader` |
| CRX2 | `crx2NotAccepted` (Chrome refuses these too) |
| Other version | `unsupportedCRXVersion`: "only CRX3" |
| Store install whose id isn't the requested one | `crxIDMismatch`: "signed as extension …" |

**Decision for review.** Google's publisher proof (on Web Store files) is verified like any other proof when present, but it is not required: Aere doesn't pin Google's key. So a store-looking `.crx` from elsewhere installs if its developer signature holds. Requiring the publisher key would mean shipping Google's public key and refusing self-hosted CRXs.

### Install from a Chrome Web Store address

In the Extensions card: a field `aere.extensionStoreURLInput` and the button "Add from Store" (`aere.extensionStoreInstallButton`); Return in the field works too.

The field accepts:
- a bare 32-letter id;
- `chromewebstore.google.com/detail/<slug>/<id>`;
- `chrome.google.com/webstore/detail/…`.

The steps:
1. `ChromeWebStore.extensionID(from:)` reads the id.
2. `ChromeWebStore.downloadURL(for:template:)` builds the documented download URL: `https://clients2.google.com/service/update2/crx?response=redirect&prodversion=131.0.0.0&acceptformat=crx3&x=id%3D<id>%26uc`.
3. `ExtensionStoreDownload.fetch` downloads it:
   - an ephemeral session with no cookies, credentials or cache;
   - HTTP 200 only, at most 64 MB;
   - redirects only to https, or to loopback http for tests.
4. The file is written to `<extensions root>/.store-<uuid>.crx` and goes through the normal package pipeline with `expectedCRXID`, then it is deleted.

**Under tests** `storeDownloadTemplate` is nil ("Installing from the Chrome Web Store isn't available here."). Tests set it to a fixture route (`/cws/redirect?x=id%3D%s%26uc` → 302 → `/cws/crx?id=`). The real store is never contacted.

### Tests

- **`ExtensionPackagesSmokeE2ETests`** (2 tests), with signed CRXs built by hand in `Harness/CRXFixtureWriter.swift`. The keys exist only in memory: CryptoKit P-256, and RSA without `kSecAttrIsPermanent`.
  - Accepted: an ECDSA file with an extra proof, and an RSA file.
  - Refused: unsigned, tampered, signed by the wrong key, no signed data, garbage, CRX2. Exactly two extension folders remain on disk.
  - Store: parsing, store off by default, "not a store address" refused, a good install (the content script runs), an impostor id refused, an unknown id gets a 404.
- **`ExtensionEventsSmokeE2ETests`** (2 tests).
  - The first uses a service-worker extension that logs events into its action title and badge:
    - created / activated / title updates (also a later `document.title` change);
    - per-tab and global badges;
    - one `moveTab` for one move;
    - removed, window created / removed;
    - icon pixels drawn;
    - popup 480 × 260;
    - opening the extension marks its badge as read.
  - The second covers the site-access card: Deny remembered, Once then expiry, Always remembered, both checked again after a relaunch.
- `WebExtensionsSmokeE2ETests`' CRX test now uses a signed CRX.

### Limits / untested

- **The real Chrome Web Store download is never exercised.** By rule, nothing is downloaded in development or tests. Unverified:
  - whether the store still serves `prodversion=131` requests;
  - whether its redirect chain only uses https hosts.
- Tab events are not sent for tabs without a handle: unloaded tabs that were never shown. Moves between Spaces look like "hidden", not moves.
- `didChangeTabProperties` reports URL, title, loading and muted. It does not report pinned, playing audio, reader mode, zoom or size.
- No per-extension site list editor: patterns are removed only by uninstalling or by the opposite answer.

## 3. Easels

### Rename

- The row's context menu has "Rename Sketchbook…" (`aere.menu.renameEasel`): the name is typed over in the row (`SidebarRowRename`, `aere.sidebarRenameField`), as a double-click on it does.
- `Workspace.renameEasel(_:to:)`:
  - makes the name one line (`PageText.singleLine`), trims it, caps it at 120 characters and refuses an empty name (the card shows the error);
  - updates the sidebar item and the `easels` record.
- The row id follows the name (`aere.easelRow.<name>`). Every window's cached canvas updates its title in `reloadSidebar` (`EaselCanvasView.setTitle`, `aere.easelTitle`).

### Resize handles

- Every card has a corner handle: `EaselResizeHandle`, 16 pt, three ink hatches, resize cursor.
  - `aere.easelTextResize.<i>` for text notes;
  - `aere.easelClipResize.<i>` for clips.
- Dragging resizes live. On release, `EaselCanvasView.resizeElement` commits the size, so it is undoable.
- The size is stored as optional `width` / `height` on `EaselDocument.Text` / `.Clip`; nil means the default size.
- Limits (frame size, checker shadow included):

| Card | Default | Minimum | Maximum |
|---|---|---|---|
| Text | 210 × 110 | 140 × 70 | 640 × 480 |
| Clip | 230 × 170 | 170 × 130 | 640 × 520 |

The text field ends above the handle's row, so the handle is always the top view in its corner.

### Undo that survives leaving the canvas

- Schema **v15**: `ALTER TABLE easels ADD COLUMN undo BLOB`. It holds a JSON array of earlier documents, oldest first; NULL means empty. The migration skips the column if it already exists (#336). **v14** is an empty migration kept for M15a; renumbering at merge = delete that one line.
- The history is part of `EaselRecord.undo`. The canvas starts from it (`Workspace.easelUndo`), and every change saves both: `onChange(document, undo)` → `Workspace.updateEasel(_:document:undo:)` → `AereStore.saveEasel`.
- Undo therefore works in a second window's canvas and after a relaunch.
- **Bounds** (`EaselCanvasView.bounded`): at most 50 steps and at most 512 KB, by `EaselDocument.estimatedBytes`, a cheap estimate that encodes nothing. The oldest steps go first.
- Stroke points are rounded to 0.1 pt and pressures to 0.01, which keeps documents and their history small.
- Typing into a note is one undo step per editing session, as before.

### Clip pictures as files

**Layout.** `<storage root>/EaselImages/<profile id>/<easel id>/<clip id>.png`, managed by `EaselImageStore` (`Features/Easels/EaselImageStore.swift`).

**Writing and reading.**
- All file work runs on one serial utility queue, so a write always lands before a later read or prune.
- `Clip.imageFile` holds the file name. Only `<uuid>.png` names are accepted, so a document can't point outside its folder.
- `clipToEasel` writes the snapshot with `Workspace.storeEaselImage`; new clips never set `image`.
- `EaselClipCardView` decodes the file off the main thread (ImageIO) and caches decoded pictures in an `NSCache` by file URL. `picture` is exposed for tests.

**Migration.**
- `AereStore.moveEaselImagesToFiles` runs on the store queue at every open, after the migrations. It handles documents saved before M15b, which carry `Clip.image` as inline base64 PNG.
- It selects rows whose document or undo contains `"image"`, writes each picture to its file, sets `imageFile`, clears `image` and updates the row.
- It is idempotent, and a picture that can't be written stays inline.
- It never fails the open (#338): a failed open would be treated as a damaged database.

**Pruning.** `Workspace.updateEasel` collects the file names that the document and its history mention. When that set changes, `EaselImageStore.prune` deletes the others. A deleted clip's picture stays until undo can no longer bring it back.

**Removal.** An Easel's folder goes with the Easel (`ItemDeletions`, once its Undo is over) and with its Space (`deleteSpace`). A profile's folder goes with the profile (`deleteProfile`).

### Pressure-sensitive ink

- `EaselBoardView` records a pressure for every point:
  - a Force Touch trackpad: `pressureChange(with:)` is used once it has reported (stage 2 counts as 1);
  - otherwise the mouse event's own `pressure`: a tablet pen gives its pressure, a mouse gives 1.
- A mouse-up reports no pressure, so the last point keeps the previous value.
- Pressures are kept in `Stroke.pressures` only if they vary by at least 0.02 (`EaselCanvasView.pressureVariation`). A mouse stroke stays `nil` and is drawn as before: 2.4 pt, ScribblePen curve.
- A pressure stroke is drawn segment by segment with round caps. The width is `0.8 + 3.2 × pressure`: 0.8–4 pt, and 2.4 pt at 0.5.

### Tests

`EaselsM15bSmokeE2ETests` (3 tests, real mouse events throughout):
1. Rename, resize, undo:
   - three steps, then resizing past both limits, then two undos;
   - rename: an empty name refused, then "Trip Board" (row, title label, store);
   - a second window's new canvas undoes with the saved history;
   - after a relaunch, undo is available at once and runs out at the empty board;
   - the 50-step and 512 KB bounds.
2. Clip pictures:
   - clip → the file is at the documented path and is a readable PNG; a `../` name is refused;
   - the card shows the picture;
   - after deleting the clip, the file is kept for undo; undo shows the picture again;
   - once nothing references it, the file is pruned;
   - a pre-M15b document with an inline picture and history, saved straight to the store, is moved out on relaunch (same bytes; out of the history too) and shown;
   - deleting the Easel removes its folder.
3. Pressure ink:
   - a synthetic pen stroke with pressure 0.1 → 1.0 (`NSEvent.mouseEvent(… pressure:)`) keeps its pressures;
   - a mouse drag keeps none;
   - pixel thickness at the light end is less than at the hard end (by ≥ 3 px);
   - the pressures are saved.

`EaselsSmokeE2ETests` now checks `clip.imageFile` instead of inline data.

### Limits / untested

- Real Force Touch `pressureChange` events and real tablet pens are untested: AppKit has no public way to make a synthetic `.pressure` event. Tests send mouse events with a pressure value.
- Undo is per Easel, not per window. Since the QA pass (#349), a save from one window is pushed to the other window's open canvas (`workspace(_:easelDidChange:)` → `EaselCanvasView.adopt`), so the second window no longer overwrites the first window's edits.
- No redo.
- Resizing a card doesn't move its neighbours; cards may overlap.
- Pictures from deleted Easels inside a deleted profile go with the profile folder. If the app quits before a queued prune runs, the orphan files stay until that Easel's next save.

## 4. QA findings (M15b QA)

`Suite/AdversarialM15bE2ETests.swift` has 8 tests, one per attack area. Each bug found has its fix and a test that fails without it. Lessons #344–#352 are in `docs/bugs-and-lessons.md`.

| Area | Test | What it tries | Result |
|---|---|---|---|
| CRX parsing | `testCRXParserRefusesEveryMalformedHeaderAndSignedArchivesCantEscape` | Truncated and oversized headers; an empty key and signature; an RSA key whose DER claims 4 GB; a valid proof plus an invalid extra one; a `crx_id` of the wrong length; two `signed_header_data` fields; 50,000 unknown fields (linear time); a wrong id for a store install; validly signed archives with `../` entries, absolute paths, a symbolic link and a deflate bomb | No bug. Every case is refused, and SafeZip still refuses the hostile entries inside a validly signed CRX (the same archive without them installs) |
| Store install | `testStoreAddressesAndDownloadTransportRules` | Store URL forms and look-alikes; HTTP 500 / 304; a redirect to plain http off loopback; a redirect loop; a declared size over the cap and a body with no `Content-Length` that streams past it (cap lowered to 256 KB in the test); a stalled server (timeout lowered); the install button against the streaming route | **#346**: a loopback http redirect was allowed from any origin, and there was no cap while streaming. Fixed. Every case now fails with a message |
| Site access | `testSiteAccessPromptsQueueIgnoreEarlyPressesStayPerExtensionAndPrivateAnswersArentSaved` | 14 prompts at once (an identical pair, a tab closed while waiting, overflow past 8); a press as the card appears; bidi / newline / 200-character names; one script run on four tabs over three sites; Allow Once and Don't Allow per site and asking again; a second extension on an allowed site; a wave-away then an immediate retry; a private window | **#344** (no press guard, no queue, no cooldown, unsafe names), **#345** (private answers saved to SQLite), **#350** (the same site asked up to four times), **#352** (the popup replaced its own question). All fixed |
| Toolbar | `testToolbarBadgesTitlesIconsAndMoreExtensionsThanOneRow` | Badges and titles of 500 characters, with bidi overrides and isolates, emoji sequences, `\n\r\t`, empty; a 2048 px icon; missing icon files; an SVG icon; 14 more extensions in one sidebar | **#347**: unsanitized text, full-size icons redrawn on every tab event, no wrapping (buttons out of reach), and a crash in the first wrapping version. Fixed |
| Tab events | `testTabEventStormsIncognitoTabsAndClosingASecondWindow` | 10 tabs opened and 6 closed without waiting, mixed with Space switches and selections; 3 private tabs; a second window on the same Space closing while a pinned tab lives on | **#351**: closing the second window sent `tabs.onRemoved` for live tabs. Fixed. Opens minus closes always equal the live tabs, Space switches send no closes, and private tabs never reach the normal controller |
| ATC in-app links | `testInAppRoutingIgnoresNonWebLinksScriptPopupsLookalikesHomeRulesAndDeletedSpaces` | `javascript:` / `data:` / `blob:` / `about:` / `mailto:` / `file:` / `ftp:` / app-scheme / host-less links; same site by subdomain, case, trailing dot and port; look-alikes (`example.com.evil.net`, `exampIe.com`); IP vs name; a rule pointing at the link's own Space; a rule whose Space was deleted; the switch off; in the app, non-web `target=_blank` links and a script popup (keeps `opener`) | No bug |
| Easels | `testEaselNamesPathsHugeDocumentsTwoWindowsAndDeletionsUnderAnOpenEasel` | Blank, bidi, NUL, 500-character, path-like and right-to-left names; picture names that try to leave the Easel's folder; 300 clips and 3,000 strokes; 70 undo steps (keeps 50, under 512 KB); one Easel in two windows; deleting its Space or its profile while it is open | **#349**: a stale canvas in the second window dropped a clip, and the prune deleted its picture. Fixed. Deletions leave no window on a dead Easel and no picture files behind |
| Migrations | `testAVersion13DatabaseWithDamagedEaselsMigratesAndAV15DatabaseOpensTwice` | A v13 database with four Easels (plain, inline picture, junk plus 5 MB inline pictures, damaged JSON); a hand-downgraded v14 that already has the v15 column; a v15 database opened a second time while the session has it open | No bug. Pictures move to files, the junk picture shows nothing without trouble, and the damaged document is kept as it is |

Rule-list log noise: "Content Rule List compiling failed: Opening temporary file failed" (about four lines per relaunch) came from compiles that ran after teardown had deleted the session's storage folder. After **#348**, the AdversarialM15b runs log none, and the full 402-test run logs 14 in all: 4 from `AdversarialPersistenceE2ETests.testReadOnlyFolderStillLaunches` (its storage folder is read-only on purpose) and single lines in 9 other tests (most likely compiles already inside WebKit when teardown began, which a flag can't cancel).

Smoke tests changed: `ExtensionEventsSmokeE2ETests.runPopup` now waits out the site card's 0.5 s press guard before answering.

### Known limits found by QA (not fixed)

- ~~**Damaged Easel documents.**~~ Fixed in the M15 follow-ups (#362, below).
- ~~**ATC and `rel="opener"`.**~~ Fixed in the M15 follow-ups (#363, below).
- **ATC site matching.** It uses `Workspace.site(ofHost:)`, the registrable-domain heuristic (not the Public Suffix List). `a.github.io` and `b.github.io` count as one site.
- **Tabs in two windows.** Two windows on the same Space list the same tabs, and a tab's `window(for:)` is the first window that lists it.
- **Wrapped toolbar.** The wrapped toolbar has no overflow menu: with very many extensions it grows tall and pushes the sidebar content down.
- **Site answers.** Allow Once and Don't Allow are remembered per site for 30 s (Allow Once until it expires). After that the record's patterns, or a new card, decide.

### M15 follow-ups (after the merge; lessons #360, #362, #363)

- **#360, the ATC popup test.** `testInAppRoutingIgnoresNonWebLinksScriptPopupsLookalikesHomeRulesAndDeletedSpaces` failed in every full-suite run after M15a, M15b and M17 pass 2 were merged. It was a test race, not an app bug: a `target=_blank` tab created after the test had re-selected the page took the page out of the window, and the sign-in click went to a web view with no window, which the harness dropped silently. The test now waits for new tabs to stop arriving and for the page to be back in the window before each click, and waits out the popup rate limit before the sign-in click. `clickElement` returns false for a web view outside a window.
- **#362, damaged Easels.** The stored bytes stay as they are until the first change. That change first writes them to `damaged-<ms>.json` in the Easel's picture folder, then saves. A rename changes only the title, and pruning keeps the pictures a damaged copy names. The canvas shows `aere.easelDamagedNotice`, saying the Easel couldn't be read and where the copy is. Test: `M15FollowUpsE2ETests.testADamagedEaselKeepsItsBytesUntilAnEditThenKeepsThemInAFileAndSaysSo` (a cut-off document written with SQLite, a rename, two relaunches, the copy byte for byte, the picture kept).
- **#363, `rel="opener"`.** A link whose new page keeps `window.opener` (WebKit's private `WKNavigationAction._hasOpener`, guarded) isn't routed; it opens next to its page. Test: `M15FollowUpsE2ETests.testInAppRoutingLeavesRelOpenerLinksWithTheirOpener` (the `rel="opener"` link stays in the Space with `window.opener`; a plain link is still routed).

- **Full suite after the follow-ups** (slot 1): 429 tests, 404 pass, 25 opt-in skips, 0 failures; 0 WebKit data stores left. The 4 new tests are in `Suite/M15FollowUpsE2ETests.swift`.
