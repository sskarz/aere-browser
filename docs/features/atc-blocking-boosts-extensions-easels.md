# M6: Air Traffic Control, Content Blocking, Boosts, Web Extensions and Easels

M6 adds five features on top of the M5 browser. Two rules hold for all of them:

- **Persistent state goes through the `Workspace`.** Each feature has a small model owned by the Workspace (`airTraffic`, `contentBlocking`, `boosts`, `extensions`, plus `easels` inside the Workspace itself). The flow is always: update memory → enqueue a store write → notify. The store does SQL and JSON encoding on its serial queue, never on the main actor.
- **Anything that touches a web view's configuration lives in `WebContentServices`.** That covers rule lists, Boost user scripts and the extension controller. Every web view comes from `WebKitTabEngine.makeConfiguration`, which calls `WebContentServices.configure(_:for:)`. So main tabs, split panes, Peek, Little Arc and popups all get the same treatment.

| Feature | Main files |
|---|---|
| Air Traffic Control | `Features/AirTraffic/AirTrafficControl.swift` (model, matching), `AirTrafficCard.swift` (editor), `Aere_BrowserApp.swift` (`handleExternalURLs`, `ExternalURLRoute`) |
| Content blocking | `Engine/ContentBlocker.swift` (`ContentRuleSource`, `ContentBlocker`), `Features/ContentBlocking/ContentBlockingSettings.swift`, `ContentBlockingCard.swift`, `Features/PageTools/PageToolCards.swift` (per-site switch), `Features/WebContent/WebContentServices.swift` |
| Boosts | `Features/Boosts/BoostLibrary.swift` (`BoostLibrary`, `BoostScripts`), `BoostsCard.swift`, `WebContentServices.swift` |
| Web extensions | `Features/Extensions/ExtensionPackage.swift`, `ExtensionRegistry.swift`, `ExtensionManager.swift`, `ExtensionCards.swift` |
| Easels | `Features/Easels/EaselViews.swift`, `Workspace.swift` (easel CRUD), `WebViewHostContainerView.swift` (`show(easel:)`), `BrowserWindowController.swift` (`clipToEasel`, `openOrFocus`) |
| Shared controls | `Design/ScribbleForms.swift`: `ScribbleToggle`, `ScribbleMenuButton`, `ScribbleCodeBox`, `ScribbleBanner` |

Tests live in `Aere BrowserE2ETests/Smoke/`, one file per feature: `AirTrafficControl`, `ContentBlocking`, `Boosts`, `WebExtensions` and `Easels`, each with the `SmokeE2ETests.swift` suffix. Fixture routes are in `Harness/M6FixtureRoutes.swift` and helpers in `Harness/M6TestSupport.swift`. Snapshots go to `/tmp/aere-e2e-snapshots/m6-*.png`, with light mode pinned.

---

## 1. Data model and migrations

The schema goes from v3 to **v7**. Every step is a closure appended to `AereStore.migrations`, and no shipped migration was edited. M4's v1 had already created `boosts`, `atc_rules` and `easels` as empty tables, so M6 starts using them as they are.

| Version | Change | Why |
|---|---|---|
| v4 | `ALTER TABLE atc_rules ADD COLUMN is_enabled INTEGER NOT NULL DEFAULT 1` | Rules can be switched off without deleting them. A NULL `target_space_id` means Little Arc. |
| v5 | `ALTER TABLE site_settings ADD COLUMN content_blocking INTEGER` | The per-site blocking switch. NULL = on; 0 = off for this origin and profile. |
| v6 | `CREATE TABLE extensions (id, profile_id → profiles ON DELETE CASCADE, directory, name, version, is_enabled, permissions, created_at)` + `extensions_profile` index | Installed extensions per profile. `permissions` is JSON: `{"granted":[…],"denied":[…],"grantedPatterns":[…],"deniedPatterns":[…]}`. `directory` is relative to `<storage root>/Extensions/`. |
| v7 | Rebuild `sidebar_items` with `kind IN ('tab','folder','easel')` | SQLite can't change a CHECK constraint in place. See below. |

Values kept in `meta`:

- `atc_fallback_space_id`: where unmatched links go. Absent means Little Arc.
- `content_blocking_custom_rules`: the user's rule JSON, exactly as typed.
- `content_blocking_off_spaces`: comma-separated Space UUIDs.

The `boosts` table stores the origin (`http://127.0.0.1:8080`) in its `host` column, with one row per (profile, origin). The `easels` row id equals the sidebar item id, and `document` holds the JSON-encoded `EaselDocument`.

### The v7 rebuild

The migration runs this sequence:

1. `ALTER TABLE sidebar_items RENAME TO sidebar_items_v6`
2. `CREATE TABLE sidebar_items (…new CHECK…)`
3. `INSERT INTO sidebar_items (cols) SELECT cols FROM sidebar_items_v6`
4. `DROP TABLE sidebar_items_v6`
5. Recreate `sidebar_items_space` and `sidebar_items_profile`.

The rename must come first. Renaming a table also rewrites its self-referencing `parent_id REFERENCES sidebar_items(id) ON DELETE CASCADE` to point at the old name. Dropping the old table then can't cascade into the new table's rows. The obvious order (create new, copy, drop old, rename new) ran under `foreign_keys=ON` and silently deleted every child of a folder. This was reproduced and fixed with the sqlite3 CLI; see `docs/bugs-and-lessons.md` #47.

### Records (`Persistence/StoreRecords.swift`)

- `ATCRuleRecord {id, sortOrder, kind: ATCMatchKind (host | prefix | regex), pattern, targetSpaceID?, isEnabled, createdAt}`
- `BoostRecord {id, profileID, origin, css, js, isEnabled, createdAt}`
- `ExtensionRecord {id, profileID, directory, name, version, isEnabled, grantedPermissions, deniedPermissions, grantedMatchPatterns, deniedMatchPatterns, createdAt, hasAnsweredPermissions}`
- `EaselRecord {id, spaceID, title, document: EaselDocument, createdAt, updatedAt}`, where `EaselDocument` holds:
  - `texts: [{id, x, y, text}]`
  - `strokes: [{id, points: [Double]}]`, with x,y pairs flattened
  - `clips: [{id, x, y, url, title, image: Data?}]`, where `image` is PNG data
- `SidebarItemKind` gains `.easel`, and `SidebarItem.isSelectable` is true for tabs and easels.
- `WorkspaceSnapshot` gains `atcRules`, `boosts`, `extensions` and `easels`.

---

## 2. Air Traffic Control (F4.1)

**Entry point.** A link from another app arrives in `AereAppDelegate.application(_:open:)` and then `AereAppController.handleExternalURLs`. The route is `externalURLRouter?(url)` (a test hook), else `workspace.airTraffic.route(url)`, else `.littleArc(spaceID: nil)`. The possible routes are:

- `.space(id)`: a new Today tab in that Space, using that Space's profile, in the front browser window.
- `.littleArc(spaceID:)`: the M5 Little Arc panel.
- `.tab`: a plain new tab.

### Matching order

`AirTrafficControl.route(_:)`:

1. Rules are sorted by `sortOrder`, with `createdAt` as the tie-break. The **first enabled rule that matches and whose target still exists** wins. A rule whose Space was deleted is skipped, but kept so the editor can still show it.
2. If no rule matches, the fallback Space is used if it still exists.
3. Otherwise the link goes to Little Arc. A link always opens somewhere.

### Match kinds

`AirTrafficControl.matches` and `validated` define three kinds:

- **host**:
  - On save, the scheme, path and a leading `*.` are stripped, and the pattern is lower-cased.
  - `example.com` matches `example.com` and any subdomain (`hasSuffix("." + pattern)`).
  - `localhost:8080` pins the port too.
- **prefix**:
  - On save, the scheme is stripped and the pattern is lower-cased.
  - The pattern is compared against `host + path + ?query`, and against `host:port + path + ?query` when the URL has a port.
- **regex**:
  - Uses `NSRegularExpression` with `.caseInsensitive`, tested against `url.absoluteString`.
  - A pattern that doesn't compile is rejected at save (`ATCError.invalidRegex`). The card shows this in `aere.atcErrorBanner` and nothing is added.

When a Space is deleted, `spaceWasDeleted` resets a fallback that pointed at it to Little Arc.

### Editor

`AirTrafficCard` (`aere.atcRulesCard`) opens with Settings ▸ Tabs & Spaces ▸ **Flight Paths** or the Command Bar command "Air Traffic Control".

- New-rule controls:
  - kind picker: `aere.atcMatchKindPicker`, items `aere.atcKind.{host,prefix,regex}`;
  - pattern field: `aere.atcPatternInput`;
  - target picker: `aere.atcTargetPicker`, items `aere.atcTarget.littleArc` / `aere.atcTarget.<Space name>`;
  - Add button: `aere.atcAddButton`.
- Each rule gets a row `aere.atcRuleRow.<i>` with a toggle (`aere.atcRuleToggle.<i>`), Move Up (`aere.atcRuleMoveUp.<i>`), Move Down (`aere.atcRuleMoveDown.<i>`), Edit (`aere.atcRuleEdit.<i>`) and Delete (`aere.atcRuleDelete.<i>`).
- (2026-12-16) Edit (or Return) puts the rule in the form; the button says Save and `aere.atcCancelButton` leaves it, and a new rule you were typing comes back. Delete (or ⌫) runs at once with Undo, which puts the rule back at its place. The same acts are on the right-click menu.
- The fallback picker is `aere.atcFallbackPicker`, with items `aere.atcFallback.littleArc` / `aere.atcFallback.<Space name>`.

The pickers are `ScribbleMenuButton`s. Tests run their items with `choose(_:inPicker:in:)` and never pop a real menu.

---

## 3. Content blocking (F4.2)

No filter lists are downloaded. The starter list (`ContentRuleSource.builtIn`) is hand-written:

- block URLs containing `/ads/`, `/trackers/` or `/analytics/`;
- a `css-display-none` rule for `.ad-banner-slot, .sponsored-ad, [data-ad-slot]`.

### What one profile's list contains

1. The built-in rules.
2. The user's custom rules. Each one is shape-checked by `validatedCustomRules`: it needs a `trigger.url-filter` string and an `action.type` string.
3. If any site has blocking switched off, one trailing rule:
   ```json
   {"trigger": {"url-filter": ".*", "if-top-url": ["^http://127\\.0\\.0\\.1:8080/", …]},
    "action": {"type": "ignore-previous-rules"}}
   ```
   The origins are regex-escaped by `topURLPattern(for:)`.

So one compiled list per profile covers every site. Incognito, and any profile that has no list yet, uses the shared list: built-in plus custom rules, with no site exceptions.

### Compile and cache flow (`WebContentServices.rebuildBlocking`)

1. Snapshot the inputs on the main actor: the custom JSON, and the disabled origins of each persistent profile.
2. For each profile, `Task.detached` runs `ContentRuleSource.prepare`. It parses and validates the JSON, merges the rules, serialises them with `.sortedKeys` and takes a SHA-256 (first 12 bytes, hex). It also returns a fallback source without the custom rules.
3. `ContentBlocker.list(source:hash:)` looks for the list in three places, in order:
   - the in-memory dictionary;
   - `WKContentRuleListStore(url: <storage root>/ContentRules)` under the identifier `aere-<hash>`;
   - a fresh `compileContentRuleList`.

   It counts `compileCount` and `diskHits`, which tests use to prove a rebuild with identical rules doesn't recompile.
4. If WebKit rejects the merged source (a bad regex, an unknown action), the fallback source is compiled instead. `customRulesError` then says why, and the card shows it in `aere.contentBlockerErrorBanner`. JSON that fails validation is reported the same way. The built-in rules keep working in both cases.
5. Apply the lists to every open web view: `removeAllContentRuleLists()`, then `add(list)` unless blocking is off for the tab's Space.
6. Run the `whenBlockingSettled` callbacks. The per-site switch reloads the page only after the new list is in place.

If a change arrives during a rebuild, one more rebuild is queued.

### Switches

- **Per site.** `aere.contentBlockerToggle` in the site-permissions card (`aere.sitePermissionsCard`). It writes `site_settings.content_blocking` through the Workspace, which triggers a rebuild and then a reload of the page.
- **Per Space.** `aere.contentBlockerSpaceToggle` in the Content Blocking card (`aere.contentBlockingCard`), which you open with the Command Bar command "Content Blocking". Switching it adds or removes the list on each of that Space's web views (`tabDidChangeSpace`). Nothing is recompiled.
- **Custom rules.** `aere.contentBlockerCustomInput` (a `ScribbleCodeBox`) and `aere.contentBlockerSaveButton`.

**Peek and Little Arc.** A web view gets its rule list when it is configured. Peek and Little Arc load at once, so `TabEngine.makeTab` now takes a `spaceID`, and the tab knows its Space before its web view exists (#51).

---

## 4. Boosts (F4.3)

A Boost is per-origin CSS and JS for one profile. It is edited in `BoostsCard` (`aere.boostsEditor`):

- CSS and JS fields: `aere.boostsCSSInput`, `aere.boostsJSInput`;
- `aere.boostsToggle`, `aere.boostsSaveButton`, `aere.boostsDeleteButton`, `aere.boostsZapButton`.

To open it, use the command "Touch Up This Site" or the same entry in the page's right-click menu (people read "Touch-up", the code says Boost). Not in private windows or on pages without a web origin.

**All of them** (2026-12-16): `TouchUpsCard` (`aere.touchUps`) lists the profile's Touch-ups by site, with on/off, Edit…, Delete, the same on right-click, and keys on the marked row (arrows, Return edits, Space on/off, ⌫ deletes). Open it with "Manage Touch-ups" (Command Bar, Tools menu) or "All Touch-ups…" on a site's card (what was typed there and not saved is saved first; Zap saves it too, and leaves a Touch-up that is off, off). Delete removes the row from `boosts` and the style from open pages at once; Undo (8 s) writes the same record back, unless the site has a new one by then.

### Content worlds

| World | Who | What |
|---|---|---|
| page world | the site | its own scripts; Aere never injects here |
| `aere` (M5) | `AerePageScript` | context-menu links, media, find/reader helpers, `aere` message handler |
| `aere-boosts` (M6) | Boost CSS/JS, Zap picker | `BoostScripts.world` = `WKContentWorld.world(name: "aere-boosts")`; no message handler |
| extension worlds | WebKit's extension controller | content scripts; injected by WebKit, not as Aere user scripts |

### How a Boost is injected

`WebContentServices.addBoostScripts` adds two `WKUserScript`s per enabled Boost, both `forMainFrameOnly`:

- **CSS** at `.atDocumentStart`, so the unboosted page never flashes. The script upserts `<style id="aere-boost-style">`.
- **JS** at `.atDocumentEnd`, wrapped in `try { … } catch`. Each Boost's JS is its own script, so a syntax error loses only that script, and a runtime error is caught.

WebKit can't scope a user script to an origin, so every script starts with `if (location.origin !== "<origin>") return` (#48). The user's code runs only in WebKit's web-content process and in the isolated world. It never runs in the app process, and it can't see page globals: the test checks that the fixture's `window.pageSecret` reads as `undefined` from a Boost.

### When a Boost changes

`BoostLibrary.onChange` → `boostDidChange` does two things:

- For every open web view of that profile, `rebuildUserScripts`:
  1. `removeAllUserScripts()`;
  2. `AerePageScript.addScripts` again;
  3. the profile's Boosts again.

  Extension content scripts are not user scripts, so the rebuild leaves them alone (#49).
- For pages already showing that origin, apply the change live with `evaluateJavaScript(…, in: nil, in: BoostScripts.world)`. Switching a Boost off or deleting it removes the style element. JS that already ran can't be undone, so the page needs a reload for that.

### Zap

`aere.boostsZapButton` runs `BoostScripts.zapPicker` with `callAsyncJavaScript` in the Boost world.

1. The picker outlines the hovered element in the accent colour.
2. A click resolves a CSS selector: a `tag:nth-of-type(n)` path from `body`, which stops at the nearest ancestor with an id (`#id > …`). Esc resolves nil.
3. `BoostLibrary.addZapRule` appends `<selector> { display: none !important; }` to the origin's CSS.

---

## 5. Web extensions (F4.4)

### Wiring

- **One `WKWebExtensionController` per persistent profile**, created on first use.
  - In production it uses `Configuration(identifier: profile.dataStoreID)`, with `defaultWebsiteDataStore` set to the profile's store.
  - Under tests it uses `Configuration.nonPersistent()` plus `.nonPersistent()` data. Otherwise WebKit would write extension storage under `~/Library` (#53).
  - `WebContentServices.configure` sets `configuration.webExtensionController` on every web view of that profile.
  - **Incognito gets no controller**: extensions don't run in incognito windows. *(M9: superseded. Extensions the user allows in private windows run in a separate non-persistent controller; see `docs/features/deferred-features.md` §7.)*
- **One `WKWebExtensionContext` per enabled record.** Its `uniqueIdentifier` is the record id, so the `webkit-extension://` base URL and the extension's storage stay the same across launches.
- **Delegate (`ExtensionManager`).** These methods are implemented:
  - `openWindowsFor` and `focusedWindowFor`. `BrowserWindowController` conforms to `WKWebExtensionWindow`; its tabs are the current Space's live tab handles, and `WebKitTab` conforms to `WKWebExtensionTab`.
  - `presentActionPopup` → `ExtensionPopupCard`, an in-window overlay hosting `action.popupWebView`. Esc or dismissing the card calls `closePopup()`.
  - `openNewTab`.
  - `promptForPermissions` and `promptForPermissionMatchPatterns` → the permission card.
  - `didUpdate action` → the toolbar refreshes.
- **Teardown.** `WebContentServices.shutDown()` unloads every context before the session's data stores are removed (#53).

### Install flow

`ExtensionManager.install(from:profileID:presenter:)`:

1. **Unpack off the main actor.** `ExtensionPackage.install(from:into:)` runs in a detached task. It accepts:
   - a **folder**: copied as is;
   - a **`.zip`**: extracted with `/usr/bin/ditto -x -k`;
   - a **`.crx`**: `stripCRXHeader` removes the header, then the remainder is unzipped. CRX3 headers are `Cr24` + version + header length, so the zip starts at 12 + length. CRX2 headers are 16 bytes + key + signature. The remainder must start with `PK\3\4`.

   `manifestFolder` accepts the folder itself or its single subfolder. `validatedManifest` (removed in the overnight round, unused; `parsedManifest` remains) requires a JSON object with `manifest_version` 2 or 3 and a `name`. Every failure is an `ExtensionPackageError` with a readable message, and any partly unpacked folder is deleted.
2. **Parse.** `WKWebExtension(resourceBaseURL:)` reads the unpacked folder.
3. **Ask.** The permission card (`aere.extensionPermissionCard`) lists `requestedPermissions` and `allRequestedMatchPatterns`, with `aere.extensionPermissionAllow` and `aere.extensionPermissionDeny`. Cancelling deletes the unpacked files.
4. **Record.** `ExtensionRegistry.add` stores the record (and the answers), then the manager loads it. `apply` calls `setPermissionStatus(.grantedExplicitly / .deniedExplicitly, for:)` for each answer.

### UI

- **Sidebar toolbar.** `aere.extensionsToolbar` sits under the address pill and appears when the profile has enabled extensions. It has one button per extension, `aere.extensionAction.<uuid>`. A click calls `context.performAction(for: selectedTab)`, and WebKit then asks for the popup.
- **Manager card.** `aere.extensionsManager` opens with the "Extensions" command. It has:
  - `aere.extensionLoadButton`, which uses `NSOpenPanel.begin` in the app; tests set `sourceResponder` instead;
  - one row per extension (`aere.extensionRow.<uuid>`) with a toggle (`aere.extensionToggle.<uuid>`) and Remove (`aere.extensionRemove.<uuid>`); (2026-12-16) right-click, Space for the switch, ⌫ for the Remove question;
  - the error banner `aere.extensionErrorBanner`.

### Extension API limits (what works, what doesn't)

| Works (tested) | Not implemented / untested |
|---|---|
| MV3 content scripts (`matches` without a port match fixture ports) | URL-access prompts (`promptForPermissionToAccess urls`): not implemented, so WebKit denies them |
| `action` popup in an in-window card, `chrome.tabs.query({active:true, currentWindow:true})` returning the selected tab's title | Tab and window events (`didOpenTab`, `didActivateTab`, `didCloseTab`…) are not sent to the controller |
| Granted vs denied permissions (a denied host pattern stops the content script) | Extension icons: the toolbar shows a puzzle glyph, not the extension's icon |
| Enable / disable / remove, records surviving relaunch, per-profile isolation | Popup sizing: the card has a fixed size, so popup content can wrap narrowly |
| `.zip`, `.crx` (CRX3), folder installs; malformed manifest / corrupt / non-crx errors | `.crx` signatures are **not verified**: the header is stripped, never checked |
| | Background service workers, `storage`, `runtime` messaging, commands, context menus: not exercised by tests |

Extension code runs only in WebKit's extension and web-content processes, never in the app process or the page world.

---

## 6. Easels and Notes (F4.5)

An Easel is a free-form board of text notes, freehand ink and web clips.

- **In the sidebar** it is a sidebar item of kind `.easel` in a Space's Pinned section. Its row is `EaselRowView`, with id `aere.easelRow.<title>`.
- **When selected** it replaces the page card's content: `WebViewHostContainerView.show(easel:)` hides the primary pane and the split, and `showPrimary()` restores them. Easels don't join Split View.
- **To create one**, use `aere.newEaselButton` in the Pinned header (hidden in incognito) or the "New Easel" command. New easels are named "Easel", "Easel 2", and so on.
- **To delete one**, use the context-menu item `aere.menu.deleteEasel`. That goes through `Workspace.delete` (with Undo, `folder-delete.md`), and `closeItem` handles easels the same way.

### View hierarchy (all AppKit, so tests can find and drag them)

```text
EaselCanvasView (aere.easelCanvas)
├── tool row: aere.easelAddTextButton, aere.easelDrawToolButton (value on/off, accent when on),
│             aere.easelDeleteButton, aere.easelUndoButton, aere.easelStrokeCount ("N strokes")
└── EaselBoardView (aere.easelBoard) — paper texture, strokes drawn with ScribblePen.curve, live stroke
    ├── EaselTextCardView (aere.easelTextCard.<i>, 210×110) — 18 pt grip + field aere.easelTextField.<i>
    └── EaselClipCardView (aere.easelClipCard.<i>, 230×170) — page snapshot + title + host; click opens it
```

### Model and editing

- **The canvas owns the document while it is shown.** Every change goes through `commit(_:)`, which does two things:
  - pushes the previous document onto an in-memory undo stack (50 steps);
  - calls `onChange`, and the Workspace saves the document (`updateEasel`). JSON encoding happens on the store queue.
- **Text editing** pushes one undo step per editing session, not one per keystroke.
- **Cards.** A card is selected on mouse-down, and dragging moves it. On mouse-up a move is committed; a click without a move selects the card, or opens a clip. The selected card gets the accent underline, the one red mark on the board.
- **Ink.** With the draw tool on, a drag on the board records points and commits one stroke.
- **Clip to Easel.** Use the paper-clip tool in the address pill (`aere.clipToEaselButton`) or the "Clip to Easel" command.
  - The clip goes to the Space's most recently used Easel, or a new one.
  - The image is `WebKitTab.snapshot(width: 320)` (`WKSnapshotConfiguration`, PNG).
  - Clips fill a 3-column grid to the right of the notes.
- **Opening a clip.** Clicking a clip calls `openOrFocus(url)`: it selects a tab of this Space that already shows the URL, else opens a new tab.

---

## 7. Shortcuts and commands

M6 adds **no new keyboard shortcuts**, so none can collide with page shortcuts. Every feature is reachable from the Command Bar (⌘T / ⌘L). App commands are listed **first** when the typed text starts one of their keywords (`CommandBarController.suggestions`).

| Command (`AppCommand`) | Keywords | Opens |
|---|---|---|
| Air Traffic Control | air traffic control, atc, traffic, routing rules, links from other apps | `aere.atcRulesCard` |
| Content Blocking | content blocking, blocker, block ads, ad blocker, trackers | `aere.contentBlockingCard` |
| Touch Up This Site | touch up, boost, boost this site, zap, custom css | `aere.boostsEditor` |
| Manage Touch-ups | touch-ups, all touch-ups | `aere.touchUps` |
| Extensions | extensions, add-ons, addons, plugins, load extension | `aere.extensionsManager` |
| New Easel | new easel, easel, notes, canvas, whiteboard | a new Easel, selected |
| Clip to Easel | clip to easel, clip, easel clip | adds a clip of the current page |

The sidebar's address pill now has four tools: Boost, Reader, site permissions and Clip to Easel. Its `trailingInset` is 100.

---

## 8. Test coverage

| Test | What it proves |
|---|---|
| `AirTrafficControlSmokeE2ETests.testRulesRouteLinksFirstMatchWinsAndPersist` | host / prefix / regex rules route external links to the right Space (and profile); first match wins; Move Up reorders; disabled rules are skipped; fallback to a Space vs Little Arc; rules survive relaunch |
| `…testInvalidRegexShowsBannerAndAddsNothing` | a bad regex shows `aere.atcErrorBanner`, adds no rule (snapshot `m6-atc-invalid-regex`) |
| `…testDeletedTargetSpaceFallsBackSafely` | a rule or fallback pointing at a deleted Space falls back to Little Arc |
| `ContentBlockingSmokeE2ETests.testStarterListBlocksAndTheSiteSwitchTurnsItOffAndOn` | built-in list blocks the ad script, pixel and beacon (fixture request counts), hides the cosmetic slot, first-party script still runs; site switch off → everything loads, on → blocked again |
| `…testCustomRulesAddToTheListAndMalformedJSONShowsABanner` | a custom rule blocks `/custom/`; saving identical rules doesn't recompile (`compileCount`); malformed JSON and a rule WebKit rejects both show the banner while the built-in rules keep working |
| `…testSpaceSwitchPeekAndLittleArc` | the per-Space switch; Peek and Little Arc web views are blocked too |
| `BoostsSmokeE2ETests.testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff` | live apply (user scripts rebuilt), re-applied on reload, Boost JS runs in its own world and can't see the page's `pageSecret`, toggle off/on, `AerePageScript` survives a rebuild, stored |
| `…testBoostsStayOnTheirOriginDeleteCleanlyAndSurviveMalformedJS` | `127.0.0.1` vs `localhost` isolation, delete one of two, a syntax error and a runtime error don't break the page or the CSS |
| `…testZapHidesTheClickedElementForGood` | Zap via a real click (`clickDirectly`), rule persists across reload |
| `WebExtensionsSmokeE2ETests.testZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch` | zip install, permission card, content script, popup + `tabs.query`, Esc closes, a Boost rebuild keeps the content script, toggle, stored, relaunch, remove |
| `…testCRXDeniedPermissionBadPackagesAndProfileIsolation` | hand-built CRX3 install, malformed manifest / corrupt crx / non-crx banners, a denied host pattern stops the content script, another profile doesn't get the extension |
| `EaselsSmokeE2ETests.testTextCardsInkDeleteUndoAndPersistence` | add + type notes, drag a card (real mouse events), draw two strokes, delete, undo, switch tab/Space and back, stored document, relaunch |
| `…testWebClipsOpenOrFocusTheirPage` | two clips with snapshots, click focuses the existing tab or opens a new one, drag a clip, delete the Easel via its menu |

The test extensions are written by the tests themselves into a temporary folder: a manifest, a content script and a popup. They are zipped with `ditto`, and the CRX3 file is assembled by hand. Nothing is downloaded.

Snapshots, all reviewed with light mode pinned:

- `m6-atc-rules`, `m6-atc-invalid-regex`;
- `m6-content-blocking-card`, `m6-content-blocking-malformed`, `m6-content-blocking-site-switch`;
- `m6-boosts-editor`, `m6-boosts-zapped`;
- `m6-extension-permission`, `m6-extension-popup`, `m6-extensions-manager`, `m6-extension-error-banner`;
- `m6-easel-canvas`, `m6-easel-clips`.

---

## 9. Known gaps

- ~~**Content blocking:** no test yet for a 150k-rule list; real filter lists need a converter and a download step.~~ **Resolved in M9:** opt-in EasyList and EasyPrivacy with an ABP converter, shards of 50,000 rules or fewer (WebKit's limit is 150,000 per list), and a 150,002-filter test (`docs/features/deferred-features.md` §6).
- **ATC:** rules match only links from other apps, not links clicked inside Aere. A rule whose target is in another profile opens a new tab in that profile; it can't move an existing web view.
- **Boosts:** JS that has already run is not undone when a Boost is switched off; the page needs a reload. Boosts are main-frame only.
- **Extensions:** see the table in §5. In short: incognito only when allowed per extension (M9), URL-access prompts are denied, no tab events, puzzle icons, fixed popup size, unverified `.crx` signatures.
- **Easels:**
  - no Split View;
  - no renaming from the UI (rows are named "Easel", "Easel 2", …);
  - cards can't be resized;
  - undo history is lost when the canvas is hidden;
  - clip images are stored inline as PNG inside the document JSON, which is fine for a few clips but heavy for dozens;
  - ink is mouse-only (no pressure).
