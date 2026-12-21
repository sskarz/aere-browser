# M12: Daily-Driver Basics

The everyday features a browser is expected to have, one section per sub-milestone (see `docs/roadmap.md`).

## 12a History and clearing browsing data

A History card (⌘Y), a Clear Browsing Data card, and "Forget This Site" in site settings. No schema change: everything works on the M4 `history` table (one row per profile + URL with `title`, `visit_count`, `last_visit_at`, `frecency`) and its FTS5 index `history_fts`, whose `history_ad` trigger already removes deleted rows from the index.

### Store (`Persistence/AereStore.swift`, history section)

Every method runs on the store's serial queue (`read(...)`, which also serves async writes that return a value); nothing touches SQLite on the main actor.

| Method | SQL behaviour |
|---|---|
| `historyEntries(profileID:text:limit:) async -> [HistoryHit]` | Empty text: `SELECT … FROM history WHERE profile_id = ? ORDER BY last_visit_at DESC, id DESC LIMIT ?`. With text: the same safe `ftsQuery(for:)` as the Command Bar (letters and digits only, each term a quoted prefix, at most 12 terms of 64 characters), `history_fts MATCH ?` joined to `history`, still ordered by `last_visit_at DESC`. Text that has no letters or digits (`*`, `"`) returns nothing instead of everything. |
| `deleteHistory(profileID:urls:) async -> Int` | `DELETE … WHERE profile_id = ? AND url = ?` per URL in one transaction; returns the rows removed (`sqlite3_changes`). |
| `deleteHistory(profileID:host:) async -> Int` | Reads `id, url` for the profile, parses each URL in Swift (`AereStore.host(of:isWithin:)`: host equal to the site or ending in `.site`, case-insensitive, IPv6 brackets ignored) and deletes the matching ids in one transaction. No `LIKE` on raw text, so `https://evil.com/?example.com` and `notexample.com` are never taken for `example.com`. |
| `deleteHistory(profileID:since:) async -> Int` | `DELETE … WHERE profile_id = ? AND last_visit_at >= ?`, or every row of the profile for `nil`. A page is one row holding its latest visit, so a page visited both before and inside the range goes entirely (Safari does the same). |

### Workspace (`Features/Workspace/Workspace.swift`, "History and browsing data")

The Workspace stays the single mutation point. Every wrapper returns at once (`[]` / `0`) in an incognito workspace, which has no store.
- `historyEntries`, `deleteHistory(urls:)`, `deleteHistory(host:)`, `deleteHistory(since:)` forward to the store.
- `ClearRange` (`lastHour`, `today`, `todayAndYesterday`, `all`) with `since(now:calendar:)`: now − 3600 s, the start of today, the start of yesterday, `nil`.
- `clearBrowsingData(profileID:since:history:siteData:cache:) async`: history through the store, then `engine.clearWebsiteData(for:siteData:cache:since:)` on the profile's data store.
- `forgetSite(host:profileID:) async`: `site = Workspace.site(ofHost:)`, then `deleteHistory(host: site)` and `engine.forgetWebsiteData(for:site:)`.
- `Workspace.site(ofHost:)` (`SiteIdentity.site(ofHost:)`): the registrable domain of the Public Suffix List, or the host itself for IP addresses (`127.0.0.1`, `::1`) and single labels (`localhost`). That is how WebKit names its data records (`WKWebsiteDataRecord.displayName`), so `alice.github.io` and `bob.github.io` are two sites (2026-12-16; before, a heuristic took both for `github.io`). `SiteIdentity.host(_:isWithin:)` is the one rule for which hosts forgetting a site takes.

### Engine (`Engine/TabEngine.swift`, `Engine/WebKitTabEngine.swift`)

Two new `TabEngine` requirements, implemented on the profile's cached `WKWebsiteDataStore` (`dataStore(for:)`, `WKWebsiteDataStore(forIdentifier:)` for persistent profiles):

| Toggle / action | WebKit call | Types |
|---|---|---|
| "Cookies and site data" | `removeData(ofTypes:modifiedSince:)` | `WebKitTabEngine.siteDataTypes` = `WKWebsiteDataStore.allWebsiteDataTypes()` minus the cache types: cookies, local and session storage, IndexedDB, WebSQL, service worker registrations, file system, media keys, hash salt, search field recent searches, Screen Time data. |
| "Cached files" | `removeData(ofTypes:modifiedSince:)` | `WebKitTabEngine.cacheDataTypes` = disk cache, memory cache, offline web application cache, fetch cache. With "All History" the profile's site icons (`FaviconStore.removeAll(for:)`) go too: they are a cache with no per-entry dates. |
| Forget This Site | `dataRecords(ofTypes: allWebsiteDataTypes())`, keep records whose `displayName` is the site or a subdomain of it, then `removeData(ofTypes:for:)` | all types |

`since == nil` passes `Date.distantPast`. Live pages see the change at once: after a clear, a reload sends no cookie and `localStorage` is empty (tested).

### History card (`Features/History/HistoryCards.swift`, `HistoryCard`)

- Centered `OverlayCardView`, id `aere.historyCard`, inside an overlay with id `aere.historyOverlay`; 500 pt wide.
- Title "History", then a `ScribbleFieldBox` (`aere.historySearchField`, focused on open) and "Clear History…" (`aere.historyClearButton`).
- Searching: every text change bumps `generation` and asks the controller, which queries the store in a `Task` and calls `show(_:for:generation:)`. An answer for an older generation is dropped, so fast typing never shows stale rows. `loadedQuery` is the text the rows answer (tests wait on it). Return opens the first row; pressed before the answer for the current text has arrived, it waits for that answer (`openFirstForGeneration`) and opens its first match, and more typing cancels it (#114).
- The list (`aere.historyList`) is an `NSScrollView` whose flipped document view holds day headers (`aere.historyDayHeader.<n>`: "Today", "Yesterday", then the localized weekday and date, e.g. "Friday, November 27", with the year only when it differs) and rows (`aere.historyRow.<n>`, `HistoryRowView`). The list is at most 420 pt tall and scrolls. At most `HistoryCard.maxRows` = 200 rows are built (newest first); search reaches older pages.
- A row shows the title (or the host for an untitled page) and "host · time". Clicking anywhere on it (`hitTest` returns the row for its labels, `acceptsFirstMouse` is true) or its › button (`aere.historyOpenButton.<n>`) opens the page in a new tab of the current Space and closes the card. The × (`aere.historyDeleteButton.<n>`) removes the row at once and deletes the page from the store; the URL is kept in `deletedURLs` so a search answer already in flight can't show it again (#115). The row's accessibility value is its URL.
- `aere.historyEmptyLabel`: "No history yet. Pages you visit show up here." or "Nothing in your history matches “…”."
- Esc (real key, even with the search field focused) closes it through the window's Esc handler.
- The card's height follows its rows. `rebuild()` lays the overlay out immediately (#112).

### Clear Browsing Data card (`ClearBrowsingDataCard`)

- Centered, id `aere.clearDataCard` in `aere.clearDataOverlay`.
- "Clear [range ▾]": a `ScribbleMenuButton` `aere.clearDataRange` with items `aere.clearDataRange.lastHour` / `.today` / `.todayAndYesterday` / `.all`. Last Hour is the default. The button's accessibility value is the range's raw value.
- Three `ScribbleToggle`s, all on: `aere.clearDataHistory` ("Browsing history", "Pages in History and the Command Bar, closed tabs"), `aere.clearDataSiteData` ("Cookies and site data", "Signs you out of most sites"), `aere.clearDataCache` ("Cached files"). Clear (`aere.clearDataConfirmButton`) is disabled while none is on. Cancel is `aere.clearDataCancelButton`.
- Clear sets `BrowserWindowController.isClearingBrowsingData`, shows "Clearing…" and runs `Workspace.clearBrowsingData` for the current Space's profile. When it is done the card closes, or returns to the History card (refreshed) if it was opened from there. Cancel and a click outside also go back to History in that case. A click outside while clearing is ignored. While busy (`isBusy`) the toggles, the range picker, Cancel and Clear are all disabled (#116). Esc closes the card even mid-clear (the clear still finishes and `isClearingBrowsingData` drops) and, opened from the History card, closes it without going back to History: the window's Esc handler dismisses the overlay directly instead of calling the card's cancel path.

- (Owner 2026-12-16) With "Browsing history" ticked, ⇧⌘T can't reopen a page closed before the clear: closed and archived tabs, deleted pinned tabs, Favorites and folders, closed in the range, of that profile, in every window. An Undo for one still on screen says why and where it is ("The history was cleared, so “News” stays in Tabs put away."), also when the clear came while the Undo waited for the database; a folder comes back with its notes and Sketchbooks alone ("“Trips” is back without its tabs: the history was cleared."), a Feed Folder among them with its feed but without its rows and what was read. Notes, Sketchbooks and agent chats are no browsing history and can still be reopened. Tabs put away in the Library stays as it was. The list was never saved, so a relaunch starts with an empty one anyway. Lesson #2280.

### Forget This Site (`PageTools/PageToolCards.swift`, `SitePermissionsCard`)

- `aere.siteForgetButton` at the bottom of the site settings card, hidden in incognito windows.
- It asks first (`ItemDeleteConfirm`, `aere.siteForgetAsk`: what goes and what stays); Forget closes the card and runs `Workspace.forgetSite(host:profileID:)` (`isForgettingSite` while it runs).
- (2026-12-16) It also clears every answer for the site: notifications, camera, microphone, location, pop-ups, auto-play, dark look, zoom, blocking switched off, HTTPS, links, cookie banners, the developer bar (before, some stayed: #2240). Saved passwords and the favicon stay. The same question is in Settings ▸ Websites & Extensions ▸ All websites (`docs/features/settings-tabs.md`).

### Entry points

- ⌘Y: `BrowserShortcut.showHistory`, matched in `BrowserWindow.performKeyEquivalent`, so it works while a page field has focus.
- History menu (SwiftUI `.commands`): "Show All History" (⌘Y), "Clear History…". The Tools menu now lists `AppCommand.toolsMenuCommands`, which leaves those two out.
- Command Bar `AppCommand`s:
  - `.showHistory` "Show History": keywords "show history", "history", "browsing history", "recently visited", "show all history".
  - `.clearBrowsingData` "Clear Browsing Data": keywords "clear browsing data", "clear history", "clear data", "clear cookies", "clear cache", "delete history", "erase history", "forget history".
- Incognito: no history is ever recorded (unchanged). `availableCommands` is empty there, and `showHistory()` / `showClearBrowsingData()` only count `refusedHistoryRequests` (and beep outside tests).

### QA findings (`Aere BrowserE2ETests/Suite/AdversarialHistoryE2ETests.swift`, 13 tests)

- **Fixed:** Return pressed right after typing opened the newest page in history instead of the match (#114).
- **Fixed:** × pressed while a search was in flight: the answer put the deleted row back in the card (#115).
- **Fixed:** ticking a box while clearing re-enabled Clear, so a second clear could start and the first one's end reset `isClearingBrowsingData` early (#116).
- **WebKit limit:** Forget This Site on an IPv6-literal host (`[::1]`) removes history and cookies but not localStorage: WebKit lists only a cookie record for that origin. Clear Browsing Data removes it (#117).
- **Observed, not changed:** a History card open in another window keeps showing rows cleared elsewhere until its search changes (× on such a row deletes nothing, a click just opens the URL). A zero-width space alone counts as an empty search (Foundation trims it).
- **Held up:** hostile titles set from script (10 000 characters, bidi override, zero-width space, quotes / `*` / `NEAR(` / `AND OR` / `-` / `:`, SQL text, newlines and tabs, Arabic and Hebrew) are stored single-line and bounded, render on one line, and each searches to exactly its page; punctuation-only queries match nothing; a 100 KB query answers in under 3 s. ⌘Y five times gives one card. Fast real typing and backspacing always end on the answer for the final text. Range boundaries ±30 s are exact (and a visit exactly at `since` is inside). Clears and Forget never touch another profile's history, cookies or localStorage. Incognito refuses ⌘Y and both commands, and its workspace's clear is a no-op for the persistent profile. A clear survives relaunches; new visits afterwards are indexed and searchable, cleared ones are not, and a page deleted with × comes back as a fresh row (visit count 1). The cards fit the smallest window (560 × 420) in Light and Dark, and the 200th row is reachable by scroll-wheel events and opens with a real click.

| Test | What it tries |
|---|---|
| `testHostileTitlesAndSearchTextNeverBreakTheCard` | Seven hostile `document.title`s through real page loads; per-title searches, punctuation-only, invisible and whitespace queries, a 100 KB query; one-line rows; snapshot `m12a-qa-hostile-titles`. |
| `testReturnRightAfterTypingOpensTheMatchNotTheNewestPage` | Return before the answer (#114), Return with no match, a Return superseded by more typing. |
| `testDeletedRowsNeverComeBackAndRapidDeletesAllLand` | × during an in-flight search (#115), three real clicks on the first × back to back, deleting to empty. |
| `testFastTypingAndCommandYSpamKeepOneConsistentCard` | ⌘Y ×5 as real key equivalents, real typing with backspaces and no waits, ⌘Y on an open card resets the search. |
| `testControlsWhileClearingNeverStartASecondClearOrStrandTheFlag` | Toggle / Clear / outside click while clearing (#116), a real double click on Clear, Esc mid-clear, ⌘Y mid-clear. |
| `testRangeBoundariesAreExactAndOtherProfilesAreUntouched` | Visits 30 s either side of each range start, cleared range by range, with a second profile holding the same visits; a visit exactly at `since`. Skips within 15 min after / 5 min before midnight. |
| `testForgetAndClearNeverTouchAnotherProfilesHistoryOrCookies` | Two profiles on the same site: real-click Forget and an everything clear in one leave the other's history, cookie and localStorage. |
| `testForgetThisSiteOnTheIPv6LoopbackKeepsTheOtherLoopbackSites` | 127.0.0.1, localhost and [::1] each with a cookie and localStorage; forget [::1] (#117). |
| `testSiteOfHostOnTrickyInputs` | `site(ofHost:)` on trailing dots, case, `co.uk` / `com.au`, empty, dots only, IPv4, IPv6 with and without brackets; `host(of:isWithin:)` on look-alikes, credentials, paths and `file:` URLs. |
| `testClearingInOneWindowWhileAnotherShowsHistoryAndIncognitoStaysOut` | Clear in one window while another shows History; incognito ⌘Y ×3, both commands and a direct workspace clear. |
| `testAfterAClearNewHistoryIsSearchableAndDeletionsHoldAcrossRelaunches` | Clear all, relaunch, new visits indexed, cleared ones not, × + relaunch, fresh row on revisit. |
| `testKeyboardEscFocusAndTheForgetButtonResets` | Tab never moves focus into the page under the card, Esc returns focus to the page, Esc on both clear-card paths, Forget's question goes when the card closes, and reopening starts without one. |
| `testCardsFitASmallWindowAndTheLastRowIsReachableInLightAndDark` | 240 pages at 560 × 420 in Light and Dark: cards inside the window, no truncated labels or clipped buttons, scroll to row 200 and click it, the Forget button; snapshots `m12a-qa-*`. |

### Tests (`Aere BrowserE2ETests/Smoke/HistorySmokeE2ETests.swift`, 9)

The fixture route `/m12/site?t=<title>&set=<value>` (registered by the test) sets the cookie `aere_m12` and `localStorage.aere_m12`, and reports what the server received, `document.cookie` and localStorage. 127.0.0.1 and localhost are two sites.

| Test | What it proves |
|---|---|
| `testVisitsAreGroupedByDayNewestFirstAndSearchNarrows` | Empty state; two real visits plus two stored ones (yesterday, three days ago) show newest first under Today / Yesterday / date headers in order; real-key search "WOM" (prefix, case-insensitive), multi-term, URL text; `"wombat*`, `NEAR(`, `*`, `") OR 1=1 --`, `bilby -`, `title:quokka` are harmless; no-match label; Return opens the first match. |
| `testOpeningAndDeletingRowsAndTheListCap` | A real click on a row and the › button open a new tab; × removes the row, the store row and its FTS entry; Esc from the focused search field; 230 imported pages build 200 rows, the list scrolls to the last by real scroll-wheel events, and search finds a page past the cap. |
| `testCommandYMenuItemsAndCommandBarOpenTheCards` | ⌘Y from a focused page field (nothing typed into the page); History ▸ Show All History (⌘Y) and Clear History…; both Command Bar commands; "clear hist" offers Clear Browsing Data first; the card's Clear History… → defaults (Last Hour, all on) → Cancel back to History, nothing cleared. |
| `testClearLastHourRemovesHistoryCookiesAndStorage` | The cookie and localStorage exist first (page, server and cookie store; data record "127.0.0.1"); Last Hour with all three removes this hour's history only, the cookie (not sent any more) and localStorage. |
| `testClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits` | Today (history only) keeps yesterday's and older visits and the cookie and storage; nothing ticked disables Clear; Today and Yesterday keeps three days ago; All History empties history, the cookie stays; `ClearRange.since` boundaries. |
| `testForgetThisSiteRemovesOnlyThatSitesHistoryAndData` | Arm then forget on 127.0.0.1: its history (including an older stored visit), cookie, data record and localStorage go; localhost's stay, including a localhost page whose query mentions 127.0.0.1; `site(ofHost:)` and `host(of:isWithin:)` cases. |
| `testIncognitoRecordsNothingAndHasNoHistory` | An incognito visit records nothing; ⌘Y is handled but opens nothing; the clear card is refused; no history commands; no Forget button; the main window's History shows only the normal visit. |
| `testDeletionsAndClearsSurviveARelaunch` | A × deletion and a Today clear both hold after relaunching with the same storage. |
| `testCardsInLightAndDark` | Both cards in Light and Dark: face colour follows the appearance, no overlaps (title vs buttons, search vs Clear History…, Cancel vs Clear), untitled rows show the host; snapshots `m12a-*`. |

`Suite/ShortcutsAuditE2ETests` also presses ⌘Y from a focused page field and runs both History menu items.

### Not done / limits

- History keeps one row per page (latest visit), so there is no per-visit timeline: a page appears once, under the day of its last visit.
- Clearing history does not touch archived tabs, Today tabs' back/forward lists or "Reopen Closed Tab".
- Forget This Site leaves the site's favicon.
- Cached-file clearing with a range keeps favicons (they have no dates).
- Forget This Site can't remove localStorage of an IPv6-literal host (WebKit reports no storage record for it, #117); Clear Browsing Data can.

## 12b Print, Export as PDF, Save Page As, ask where to save

⌘P prints the page in front, File ▸ Export as PDF… writes the whole page as a PDF, ⇧⌘S saves it as a `.webarchive`, and a Settings switch makes every download ask where to save. No schema change. Under the test host no panel ever shows and nothing reaches a printer or the real Downloads folder: two engine hooks answer the save panel and the print job.

### Which page

`BrowserWindowController.tabForPageOutput(_:)` (`Features/PageTools/PageOutputCommands.swift`) picks the page in front: an open Peek's tab, otherwise the selected tab (the focused pane in Split View). Reader is an overlay on the page, so the page itself is printed. Anything else is refused with a notice and nothing is asked or written:

| Situation | `PageOutputError` | Notice (for Print; the verb changes per action) |
|---|---|---|
| Start page (nothing selected), a tab with no web view, `about:blank` | `.noPage` | "There's no page to print here." |
| An Easel is selected | `.easel` | "Easels can't be printed yet." |
| `data:`, `blob:`, `about:` other than blank, anything not http / https / file | `.unsupportedPage` | "This page can't be printed." |
| The tab's web content process crashed | `.crashed` | "This page crashed. Reload it, then try again." |
| Another print / export of this window is still running (`isSavingPage`) | `.busy` | "Still saving the last one…" |
| (QA) The tab navigated or reloaded while its PDF was being sliced (Export as PDF only) | `.pageChanged` | "The page changed while it was being exported as a PDF. Try again." |
| WebKit or the disk failed (empty PDF, write error, a folder that doesn't exist or isn't writable) | `.failed(reason)` | "Couldn't print this page: …" / "Couldn't export this page as a PDF: …" / "Couldn't save this page: …" (`PageOutputAction.failurePrefix`) |

Decision: refusals never beep; the notice is the feedback (the same in Easels and on the start page).

### Print (⌘P)

- `WebKitTab.makePrintOperation()` (`Engine/PageOutput.swift`): `webView.printOperation(with:)` on a copy of `NSPrintInfo.shared`, horizontal pagination `.fit`, vertical `.automatic`, not centred; `jobTitle` = the tab's title.
- `WebKitTabEngine.runPrint(_:request:on:completion:)` runs it window-modal (`runModal(for:delegate:didRun:contextInfo:)`) through a small `PrintRunner` that keeps itself alive until AppKit calls back. In the app the print panel is a sheet on the browser window. Never `operation.run()`: it blocks the main thread while WebKit renders the pages in the web process (#118).
- Under tests `printResponder(PrintJobRequest) -> URL?` gives a file: the job runs with `showsPrintPanel = false`, `showsProgressPanel = false`, `jobDisposition = .save` and `NSPrintInfo.AttributeKey.jobSavingURL` = that file, so the test reads a real PDF. No responder = the job is only recorded in `printRequests` (outcome `.cancelled`).

### Export as PDF

- Save panel first (`SavePanelRequest(purpose: .pdf, suggestedFilename: "<title>.pdf", allowedContentTypes: [.pdf])`), then the PDF, then the file, so nothing is written unless the PDF was made.
- `WebKitTab.makePDF()` (returns `PDFExport`: data, page count, `isCapped`): `createPDF` with no rect renders the whole page (not just the viewport). WebKit cuts a page taller than 14 400 pt (the PDF page-size limit) into several PDF pages, so the page's height is the sum of all of them (`PageOutput.renderedPageSize`, #121). If that is taller than one sheet of the default paper (`NSPrintInfo.shared.paperSize`, Letter if unknown: page height = width × paper height / width), the page is rendered again slice by slice with `WKPDFConfiguration.rect`, and the slices are joined with PDFKit (text and links kept). Every page gets the paper's shape (a short slice gets blank paper below it).
- Cuts go between lines (#119, #124): a script in Aere's `"aere"` content world lists every text line box (`Range.getClientRects` over text nodes, at most 40 000) and every picture or form control under 400 px tall; `PageOutput.pageSlices` cuts in the middle of the lowest real gap (≥ 2 units no box covers) in the lower half of the sheet, so a cut never sits on the edge two touching lines share (WebKit paints a line touching a slice's edge into that slice, clipped, and PDFKit then reads it on both pages). With no gap there (one long paragraph), the cut moves up to the top of whatever it would cross, never above half a page (one box taller than that is cut, like a print would). Slice edges are rounded up to whole PDF units (#124). CSS pixels are scaled to PDF units by `pdfHeight / scrollHeight` — the PDF and `WKPDFConfiguration.rect` are both in view points, so this is the page zoom (checked at 75 % and 150 %).
- The page can't change underneath (#122): before the whole-page render a token is stored on the document in the `"aere"` world (`window.__aereExportMark`); the line-box script and a check after every slice require it. A navigation or reload gives a fresh document (and a fresh world), so the export stops with `.pageChanged` instead of mixing two pages or adding blank pages. If the script world can't run at all, the page is cut at fixed heights, unchecked (as before).
- At most `PageOutput.maxPDFPages` = 200 pages; an endless page stops there and the notice says so: "Saved “name.pdf” (the first 200 pages)".
- Written off the main actor (`Data.write(options: .atomic)` in a detached task). Success shows "Saved “name.pdf”".

### Save Page As (⇧⌘S)

- `WebKitTab.makeWebArchive()`: `createWebArchiveData`, saved as `<title>.webarchive` (`allowedContentTypes: [.webArchive]`). The archive is a binary plist with `WebMainResource` (`WebResourceData` = the page's HTML, `WebResourceURL`) and `WebSubresources` (images and other loaded files).
- No "Page Source" (.html) format: not needed for 12b; a `.webarchive` opens in Safari and Aere.
- ⇧⌘S was free (⌘S is Toggle Sidebar); `BrowserShortcut.match` checks `[.command, .shift] + "s"` before ⌘S.

### File names

`PageOutput.suggestedFilename(title:url:pathExtension:)`: the trimmed title, else the host, else "Untitled"; a title already ending in the extension isn't doubled ("report.PDF" → "report.pdf"); then `DownloadCenter.sanitizedFilename` (path separators `/ \ :` become `-`, control and bidi characters dropped, no leading dots, ≤ 255 UTF-8 bytes). "Q3: Report/Final" → "Q3- Report-Final.pdf". (QA) A name with no visible character left (zero-width spaces and joiners, combining marks only) becomes "Untitled.<ext>" instead of a name that looks like ".pdf".

### The save panel (`WebKitTabEngine.presentSavePanel`)

- One place for Export as PDF, Save Page As and "Ask where to save" downloads. Every request is appended to `savePanelRequests`.
- `savePanelResponder(SavePanelRequest) -> URL?` (test hook, like `openPanelResponder`) answers it; nil = Cancel. Under the test host without a responder every panel is cancelled.
- (QA) `savePanelDeferredResponder(SavePanelRequest, completion)` (test hook, takes precedence) keeps the panel "open" until the test calls the completion: used for a second command while a panel is open, a tab switch or close before the answer, the setting turned off while a download's panel is open, and panels answered out of order.
- In the app: an `NSSavePanel` (title, name, allowed types, folder, can create folders, extension shown), as a sheet on the window if it is visible, else on its own. The panel itself asks before replacing an existing file.

### Ask where to save each download

- `AereSettings.askWhereToSaveDownloads` (key `aere.downloads.askWhereToSave`, off by default) in the launch's defaults suite; switch `aere.settings.askDownloadLocationToggle` ("Ask where to save each download") in the Settings pane, under "Always reduce motion" (pane height 366 → 402).
- `DownloadCenter.asksWhereToSave` is a closure the app sets to read the setting at each download, so a change applies to the next download. `savePanelPresenter` is set by the engine to `presentSavePanel`.
- On: `download(_:decideDestinationUsing:…)` asks (`SavePanelRequest(purpose: .download, suggestedFilename: <sanitized server name>, directory: <downloads folder>)`, window = the download's web view's window or the key window).
  - A chosen file that exists (the user agreed to Replace in the panel) is moved aside into a temporary folder on its volume (`FileManager` `.itemReplacementDirectory`), because WebKit refuses an existing destination; it is deleted when the download finishes and put back if the download fails or is cancelled (WebKit leaves the partial file at the destination; it is removed first) (#123). If quitting mid-download, the old file stays in that temporary folder.
  - A path another running download already holds, or a folder, gets a numbered name beside it instead ("folder (2).bin"): a download never replaces or deletes a folder (#123).
  - Cancel: `completionHandler(nil)`, so WebKit cancels before writing a byte. Decision: the row is dropped from the downloads list (as in Safari, there's nothing to show); a download cancelled from the list while its panel was open keeps its "cancelled" row.
- Off: unchanged (the Downloads folder, numbered names, no panel).

### Entry points

- Shortcuts: ⌘P (`BrowserShortcut.print`), ⇧⌘S (`.savePageAs`), both matched in `BrowserWindow.performKeyEquivalent`, so they work while a page field has focus.
- File menu (SwiftUI `.commands`): after Close Window, "Save Page As…" (⇧⌘S) and "Export as PDF…"; "Print…" (⌘P) replaces the standard print group (which sent `print:` to the first responder and had Page Setup).
- Command Bar `AppCommand`s (`AppCommand.pageCommands`), left out of the Tools menu:
  - `.printPage` "Print": "print", "print page", "print this page", "printer".
  - `.exportPDF` "Export as PDF": "export as pdf", "save as pdf", "pdf", "export pdf", "export page", "make pdf".
  - `.savePageAs` "Save Page As": "save page as", "save page", "save as", "web archive", "webarchive", "download page", "save this page".
- Incognito: all three work (they save files the user asked for and record nothing); `availableCommands` in an incognito window is exactly `AppCommand.pageCommands`. None of them navigates, so nothing reaches history (tested).

### The notice (`PageNoticeView`, `aere.pageNotice`)

A small Scribble card centred at the bottom of the page card (`BrowserRootView.pageNotice`, laid out with the zoom indicator, above the page and below the bezel; overlays sit on top of it). An ink tick for "Saved “…”", an amber stroke for a problem. Hides after 4 s (6 s for problems); `message`, `kind` and the accessibility value keep the last text. It never takes clicks. The window controller keeps `lastPageOutput` (`PageOutputOutcome`: `.saved(URL)`, `.printed`, `.cancelled`, `.refused(PageOutputError)`) and `pageOutputCount`, which tests wait on.

### Tests (`Aere BrowserE2ETests/Smoke/PrintSaveSmokeE2ETests.swift`, 8)

Fixture route (registered by the test) `/m12b/article?t=<title>&n=<paragraphs>`: a heading, a text field, first and last marker paragraphs, `n` numbered paragraphs and an image (`/m12b/pixel.png`). Output goes to `/tmp/aere-m12b-<uuid>/`, removed in tearDown; copies of the print and long-export PDFs are kept next to the snapshots for review.

| Test | What it proves |
|---|---|
| `testPrintSavesThePageAsAPDFWithoutAnyPanel` | ⌘P as a real key equivalent from a focused page field, File ▸ Print… and the Command Bar each produce a PDF holding the heading and both markers; nothing typed into the page, no save panel, no sheet, no print window; without the hook the job is recorded and nothing is written. |
| `testExportAsPDFWritesTheWholeLongPageOnSeveralPages` | A 160-paragraph page (several viewports): more than two pages, first page starts and last page ends the article, every paragraph exactly once and only whole lines on each page, every page the paper's shape; save-panel request (purpose, name, type); the "Saved" notice; File ▸ Export as PDF… on a short page gives one page and a safe name; `suggestedFilename` and `pageSlices` edge cases. |
| `testSavePageAsWritesAWebArchiveThatDecodes` | ⇧⌘S from a focused field: the archive decodes, holds the HTML, the page URL and the image; the sidebar stays (⇧⌘S isn't ⌘S); File ▸ Save Page As… and the Command Bar; an open Peek is the page saved. |
| `testCancellingTheSavePanelWritesNothing` | Cancel for both writes nothing and shows no notice; no hook = cancelled, no sheet; a second export while one runs is refused as busy and the first still lands. |
| `testPagesThatCantBeSavedShowANoticeAndWriteNothing` | Start page, `about:blank`, a `data:` page, an Easel and a crashed tab (SIGKILLed web process), through ⌘P, ⇧⌘S and the command: the right notice, no panel, no print job, no file; after the crash card's reload the tab exports again. |
| `testAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp` | Off: Downloads folder, no panel. Pressing the Settings switch, then a download goes to the chosen file (request purpose, name, folder); the same file again is replaced; Cancel leaves no file, no row and nothing running; the switch survives a relaunch; off again goes back to the folder with no panel. |
| `testIncognitoPrintsAndSavesWithoutRecordingHistory` | An incognito window offers only the page commands, prints (⌘P), exports (Command Bar) and saves (⇧⌘S); the normal profile's history still has only its own visit and nothing matches the incognito title. |
| `testNoticeInLightAndDark` | The notice sits inside the page card, its message isn't truncated, its appearance follows Light / Dark, for both a saved and a problem message. |

`Suite/ShortcutsAuditE2ETests` also presses ⌘P and ⇧⌘S from a focused page field and runs File ▸ Print…, Export as PDF… and Save Page As…; `Suite/SettingsAuditE2ETests.testAskWhereToSaveDownloadsAsksAndPersists` presses the new switch, downloads, relaunches and checks it stuck. Snapshots: `m12b-export-saved-light`, `m12b-refused-start-page-light`, `m12b-incognito-saved`, `m12b-notice-{saved,problem}-{light,dark}`.

### QA (`Aere BrowserE2ETests/Suite/AdversarialPrintSaveE2ETests.swift`, 12)

Fixture routes registered by the test (`/qa/article?t=&n=&tag=`, `/qa/endless` (320 000 px), `/qa/huge` (a 3000 px line and image), `/qa/empty`, `/qa/frames` (same- and cross-origin iframes, `@media print`, non-Latin text), `/qa/churn` (DOM changing every 15 ms), `/qa/rich` (CSS, script, image, iframe), `/qa/fail.bin` (Content-Length 4 MB, connection closed after 64 KB; the fixture server's new `declaredLength`), `/qa/good.bin[?slow=1]`). Output under `/tmp/aere-m12bqa-<uuid>/`, removed in tearDown.

| Test | What it proves |
|---|---|
| `testHostileTitlesBecomeSafeSingleFileNames` | 34 hostile titles (`../../etc/passwd`, `..`, NUL and control characters, bidi overrides, zero-width-only, combining marks only, 500 characters, 300 emoji / ZWJ families, Arabic, 300 slashes, an IPv6 host fallback), for both extensions: one visible path component, ≤ 255 bytes, right extension, not hidden; four set by the page itself through ⇧⌘S and Export land as files directly in the chosen folder. |
| `testUnwritableDestinationsShowANoticeAndWriteNothing` | A folder that doesn't exist, a read-only folder, a path under a file and an existing folder as the answer, for Export and ⇧⌘S: a "Couldn't … this page …" notice each time, nothing written, the folder untouched; the next export works. |
| `testRapidFireAndPendingPanelsSaveTheRightPageOnce` | With a panel open: ⇧⌘S, ⌘P and the Command Bar's Export are refused as busy (no second panel, no print job); switching tabs before answering still saves the page asked for; a tab closed before the answer gives a notice (or that page whole); ⌘P twice prints once; switching tabs mid-export saves the original page whole. |
| `testExportWhileTheTabNavigatesOrClosesNeverMixesPages` | Navigating 0/30/120/300 ms into a 240-paragraph export: `.pageChanged` or the whole old page, never a mix or blank pages; closing the tab or a second window mid-export doesn't hang or crash and leaves a whole PDF or nothing. |
| `testEndlessHugeAndEmptyPages` | A 320 000 px page stops at 200 pages with "(the first 200 pages)"; a 36 000 px article (past 14 400 pt) has all 700 paragraphs and its last line; a 3000 px line and image: paper-shaped pages, the text once; an empty page exports, prints and saves. |
| `testFramesPrintCSSAndNonASCIIText` | Export uses screen CSS, Print uses print CSS; same- and cross-origin (127.0.0.1 vs localhost) iframes are in both; Japanese, Arabic, Greek and accented text is real text (compared NFKC: PDFKit reads 日 back as U+2F47). |
| `testChangingAndZoomedPagesExportCleanly` | A page that changes every 15 ms exports (bounded, first line on page 1); at 150 % and 75 % zoom every paragraph appears once and whole when the pages are joined. |
| `testWebArchiveHoldsSubresourcesAndFrames` | Stylesheet, script, image and an iframe (as a subframe archive) are archived; the script-set title names the file; the archive reopens in a tab; a crashed page refuses. |
| `testAskWhereToSaveKeepsTheReplacedFileUntilTheDownloadSucceeds` | Replacing a file: a download failing mid-stream and one cancelled from the list leave the old file as it was and no partial; a finished one replaces it; a folder chosen as the destination is untouched (the download goes to "folder (2).bin"); two downloads to the same path give two whole files. |
| `testAskWhereToSavePendingPanelsTheSwitchAndIncognito` | A download panel and a Save Page As panel open together, answered out of order; the switch turned off while a panel is open (its answer still counts, the next download asks nothing); a download cancelled from the list while its panel is open writes nothing when answered; incognito asks too, its row is private and goes with the window, the file stays. |
| `testSplitPeekLittleArcAndIncognitoTargets` | Each focused split pane is the one printed; a Peek over a split is exported and printed; with Little Arc open the menu's Print acts on the browser window's page (documented); incognito print/export/save adds no history and no download rows. |
| `testNoticeLayoutInANarrowWindowWithTheFindBarLightAndDark` | 640 × 460 window with the find bar and zoom indicator showing: the notice and the find bar stay inside the card and don't overlap; a refusal replaces "Saved" and its own timer runs; the notice hides itself; Light and Dark snapshots `m12b-qa-notice-{narrow,hidden}-{light,dark}`, `m12b-qa-unwritable-notice-light`. |

### QA findings

- **Long pages lost their end** (#121): a page taller than 14 400 pt was exported only to there (a 20 000 px page lost its last 5 600 px; a 320 000 px page gave 14 pages). Fixed: the height is the sum of WebKit's pages.
- **Navigating during an export mixed pages** (#122): the file had 38 of 240 paragraphs and blank pages. Fixed with the document mark and `.pageChanged`.
- **Replacing a file with a download that then failed destroyed it** (#123): the old file was deleted first and the partial download left in its place; choosing a folder deleted the folder and everything in it. Fixed: set aside and restored; folders are never replaced.
- **Line text duplicated or split at page breaks** (#124): at 150 % a descender sliver of the line above began the next page; at 75 % (and for wrapped lines at 100 %) a line touching a cut appeared in both pages' text. Fixed by cutting in real gaps and rounding slice edges.
- **Smaller:** "Couldn't export as a PDF this page" word order (now `failurePrefix`); a zero-width-only title gave a name that looked like ".pdf"; the 200-page cap was silent; the find bar spilled out of the page card over the sidebar in a narrow window (its x came from the unclamped width; `BrowserRootView.layout`, pre-existing since M5).
- **Checked, no bug:** busy refusals with a panel open, the right page after a tab switch, print vs screen CSS, iframes of both origins, web archive subresources and subframes, incognito history and download rows, Split View / Peek targets, the notice in Light and Dark.

Full suite after 12b (2026-12-03): 240 tests, 25 skipped (the 24 opt-in real-site tests and the opt-in video test), 0 failures, 237 s; `PrintSaveSmokeE2ETests` passed 8 of 8 in two runs before it. The WebKit data-store folder was empty afterwards.

Full suite after the 12b QA (2026-12-03): 252 tests, 25 skipped (the same opt-in tests), 0 failures, 275 s; `AdversarialPrintSaveE2ETests` passed 12 of 12 in two runs before it (with `PrintSaveSmokeE2ETests` 8 of 8 alongside). The WebKit data-store folder was empty afterwards.

### Not done / limits

- Little Arc has no page commands of its own: ⌘P / File ▸ Print… while a Little Arc panel is in front act on the main window's page (like every other menu command there; checked by `testSplitPeekLittleArcAndIncognitoTargets`).
- A page that changes continuously is sliced at different moments (each slice is a fresh render): content that moves between slices can be repeated or skipped. Navigations and reloads are caught (#122); in-page changes are not.
- PDF text of some CJK glyphs reads back as Kangxi radicals (日 → U+2F47) in PDFKit; a CoreText/WebKit mapping, not Aere's.
- Closing the tab mid-export still saves that page (the web view lives until the export ends); closing the window mid-export finishes the file without a notice.
- Easels can't be printed or exported yet (an `NSPrintOperation(view:)` of the canvas would be the next step).
- Export as PDF paginates by cutting the rendered page; it ignores print CSS (`@media print`, `break-before`), which Print honours. A single line taller than half a page, or a picture taller than 400 px, can still be cut.
- The print panel, the real `NSSavePanel` sheet and real printers are untested (tests answer both through hooks); PDF documents shown in a tab (WebKit's PDF viewer) are untested.
- No "Page Source" format in Save Page As.

## 12c Passwords: save, autofill, manager

Aere offers to save a login after you submit it. It suggests saved logins when you focus a login field of the same origin and fills one only when you pick it. A Passwords card lists, searches, copies and deletes saved logins. Passwords are kept in the login keychain, one namespace per profile. Never-save exceptions are kept in SQLite (schema v11). Incognito never saves, never suggests and has no Passwords card. Under the test host the Keychain is never touched: no `SecItem*` call, not even a read. A per-storage in-memory store and an authentication hook stand in, so no Touch ID or password prompt ever shows.

### Storage (`Features/Passwords/PasswordStore.swift`)

**`SavedLogin`** holds `origin`, `username`, and the `created` / `modified` / `lastUsed` dates. Its `id` is `PasswordPolicy.key(origin:username:)` (origin + space + user name). It never holds the password. Passwords are only read on demand: `password(profileID:origin:username:)` is called for a fill or a copy.

**`PasswordPolicy`** holds the rules in one place:
- `origin(scheme:host:port:)` and `origin(of:)` build origins:
  - Scheme and host are lower-cased.
  - Default ports (80/443, or port 0 as `WKSecurityOrigin` reports them) are dropped.
  - IPv6 hosts are bracketed.
  - Non-http(s) URLs (`data:`, `about:`, `file:`) have no origin.
- `allowsPasswords(origin:)` is true for https, and for http only on 127.0.0.1, ::1 or localhost (exactly those names: not 127.0.0.2, not `localhost.example.com`).
- `cleanUsername` strips control characters and whitespace, and rejects user names over 512 characters. Passwords over 4096 characters are dropped in both the page script and native code.

**`PasswordStore`** is a protocol: `nonisolated`, `Sendable`, all `async`.

**`KeychainPasswordStore`** (the app):
- One generic-password item per login in the **login keychain** (`kSecUseDataProtectionKeychain: false`, so no keychain-access-group entitlement is needed for a Developer ID / ad-hoc build).
- Service `com.sanskarthapa.Aere-Browser.passwords.<profile UUID, lower-case>` in the Release app. The Dev app ("Aere Browser Dev") uses `com.sanskarthapa.Aere-Browser.dev.passwords.<profile UUID>` (`AereBuildIdentity.keychainServicePrefix`, see `build-flavors-and-parallel-testing.md`), so the two apps never see each other's logins.
- Account `"<origin> <user name>"`.
- `kSecAttrGeneric` holds JSON metadata `{origin, username, created, modified, lastUsed}`. If the JSON can't be read, the account is parsed instead.
- Calls run on a private serial queue, never on the main actor.
- `KeychainPasswordStore.isAllowed` is false when `XCTestConfigurationFilePath` is set or `--ui-testing` is passed. Every method then returns its fallback (`[]`, `nil`, `false`) without calling Security.framework. That is a second lock: the app never builds this store under tests anyway.
- `removeAll(profileID:)` lists the profile's items and deletes them one by one (no wildcard delete).
- **This backend is not run by any E2E test** (by rule: tests must never touch the real Keychain). It is kept small: about 140 lines, using only `SecItemCopyMatching`, `SecItemAdd`, `SecItemUpdate` and `SecItemDelete`. It needs a manual check on a real build before release (save, update, fill, copy, delete, delete a profile; then look in Keychain Access under "com.sanskarthapa.Aere-Browser.passwords.").

**`InMemoryPasswordStore`** (tests and `--ui-testing`):
- A dictionary behind an `OSAllocatedUnfairLock`.
- `shared(forStorageID:)` keeps one store per `--ui-testing-storage-id` for the life of the test process. A `relaunchSession(storageID:)` with the same id therefore finds the same logins, which simulates Keychain persistence. `teardownTestSession` calls `discard(storageID:)` when it removes that storage.

**Exceptions:**
- Stored in `password_exceptions(profile_id REFERENCES profiles ON DELETE CASCADE, origin, created_at, PRIMARY KEY(profile_id, origin))`, schema v11.
- Loaded with the workspace snapshot (`WorkspaceSnapshot.passwordExceptions`). The manager keeps them in memory.
- Written with `AereStore.addPasswordException` (upsert) and `removePasswordException`.

**Deleting a profile:**
- `Workspace.deleteProfile` calls `PasswordManager.profileWasDeleted`, which drops the in-memory exceptions and runs `backend.removeAll`.
- The SQLite rows go by cascade.

### Detecting a login (`Features/Passwords/PasswordPageScript.swift`, part of `AerePageScript`)

The passwords code is spliced into `AerePageScript.source`. It runs in the isolated `"aere"` content world (the page can't see or call it), **in the main frame only**: the user script is `forMainFrameOnly`, so a login form inside any iframe is never seen or filled. It uses the existing single `aere` message handler, so there is no new world and no new handler.

Messages sent to native code:

| Message | When |
|---|---|
| `loginSubmitted {username, password, trigger}` | A login was submitted (see below). |
| `loginFieldFocused {field, rect, seq}` | A user name or password field got focus (`seq` numbers each focus, so stale messages are dropped). |
| `loginFieldMoved {rect, seq}` | The focused field moved (scroll or resize, throttled with `requestAnimationFrame`). |
| `loginFieldBlur {seq}` | The field lost focus. |
| `loginFieldKey {key: "Escape", seq}` | Esc reached the page while the field had focus. |

When a submit counts:
- **A classic `submit`** that no listener cancelled is reported at once (checked in a `setTimeout(0)` after every listener has run). A navigation follows.
- **A cancelled submit, Enter in a login field, or a click on a button** (`button`, submit / button / image inputs, `[role=button]`) starts a watch. This covers script logins: `fetch`, then a DOM swap. The login is reported when, within 10 s, the password field is removed or hidden or the URL changes.
- **Leaving the page** within 3 s of the attempt also reports it (`pagehide`).
- **A wrong password** that leaves the form in place reports nothing. Typing into a password field again forgets the attempt (#127).
- The same user name + password is reported at most once in 5 s.

Which password a form holds (`chosenPassword`):
1. Fields marked `autocomplete="new-password"` win, if they agree.
2. One password field is a login.
3. Several equal fields are a sign-up (new + confirm).
4. Three fields where the last two agree and differ from the first are a change (current, new, confirm). The new one is saved.
5. Anything else (two different passwords with no hints) is ambiguous, and nothing is offered rather than the wrong one.

The user name is the field marked `autocomplete="username"` / `"email"`, else the last visible text, email or tel field before the first password field. The scope is the form, else the nearest ancestor holding a password field, else the page.

**`autocomplete="off"` is ignored, as in Safari and Chrome.** Sites use it to stop password managers. A user still has to press Save.

Native side (`WebKitTab.didReceivePageMessage`; `AereWebView`'s router passes `frameOrigin` from `WKScriptMessage.frameInfo.securityOrigin`):
- Messages from a frame that isn't the main frame are ignored.
- The origin always comes from WebKit, never from the page.
- `PasswordManager.tab(_:didSubmitLogin:password:origin:)` refuses, in this order: incognito, then an origin that isn't https / loopback, then an exception.
- It then reads what is saved:
  - The same password: `markUsed`, nothing shown.
  - The user name with another password: an **update** offer.
  - Otherwise: a **save** offer.
- A second report of the same login while its offer shows is ignored.

### The save prompt (`aere.passwordSavePrompt`)

`PasswordSaveOffer` is a class:
- It holds the password in a `fileprivate` constant. Its `description`, `debugDescription` and every string it exposes say `<redacted>` or leave the password out.
- It sits on the **tab** (`TabWebState.passwordOffer`), not on the page, so it survives the navigation that follows a submit.
- It is `CustomReflectable` too, so `dump` and `Mirror` show `password: "<redacted>"` (QA #135).

`TabPaneView` shows it as a `TabNoticeView` in a new **banner** mode (`Content.isBanner`):
- The card sits at the top of the page card, with no scrim and no key equivalents. It never takes focus from the page.
- Its `hitTest` passes clicks outside the card through to the page.
- It guards its answers (`guardsAnswers: true`, added after the M12f QA, #186): presses in the first 0.5 s after a banner appears are ignored, so a page that submits another login right under the pointer can't get it saved by a press aimed at the previous banner.
- Title: "Save password for `<host>`?" or "Update password for `<host>`?".
- Message: the user name and where passwords are kept (`aere.passwordSaveMessage`).
- Buttons: Save / Update (`aere.passwordSaveButton`), Not Now (`aere.passwordNotNowButton`) and Never for This Site (`aere.passwordNeverButton`).

Each answer, once:
- **Save:** writes the login.
- **Never for This Site:** adds an exception.
- **Not Now:** stores nothing (the next submit asks again).
- Closing the tab dismisses the offer.

### Suggestions and filling (`aere.passwordSuggestions`)

**When suggestions show.** When a user name or current-password field gets focus, the page script first checks the user can see it (`onScreen`: not `display: none` / `visibility: hidden`, no `opacity: 0` on it or an ancestor, at least 4 × 4 px, inside the viewport; QA #134). `PasswordManager.tab(_:didFocusLoginFieldAt:origin:sequence:)` then checks all of the following:
- The tab isn't incognito.
- The origin is https or loopback.
- The web view's current URL has the **same origin** as the frame that reported (127.0.0.1 and localhost are different origins).
- The page has keyboard focus: its web view is in a window and is (or contains) that window's first responder (`pageHasKeyboardFocus`, QA #133). A background tab that focuses a field by script gets nothing.

It then fetches that origin's logins. If the field still has focus (same `seq`), it sets `TabWebState.passwordSuggestions`.

**The card.** `TabPaneView` shows a `PasswordSuggestionsLayer`:
- A full-size transparent layer. `TabPaneView.layout` sizes every subview to its bounds, so the layer's `hitTest` only takes points in the card.
- Inside it, the card sits under the field, or above it when there's no room. The field rect in CSS px is scaled by `pageZoom × magnification`.
- Up to 6 rows (`aere.passwordSuggestion.<n>`) show **user names only** (or "No user name") under a "Saved for `<host>`" header.

**Choosing.** Ways to pick a row:
- A click on a row.
- ↓ / ↑ then Return. `BrowserWindow.keyDownInterceptor` sees them before the page. Return with nothing highlighted reaches the page.

A pointer click on a row within 0.5 s of the card being placed (shown, shown again, or moved by a scroll) is ignored (`PasswordSuggestionsLayer.clickDelay`, QA #132), so a page can't open the card under a click that is already on its way. Keys and accessibility presses aren't delayed.

Choosing runs `PasswordManager.fill`:
1. It re-checks the tab's origin.
2. It reads the password.
3. It calls `window.__aerePasswords.fill(username, password, origin)` in the `"aere"` world through `WebKitTab.callInAereWorld(_:arguments:)`. Values go as call arguments, never spliced into source.
4. The script checks `location.origin === origin` again.
5. It refuses when the focused field is no longer on screen (`"hidden-field"`), and fills only fields the user can see (a transparent password field is left empty; one below the fold is filled).
6. It sets values through `HTMLInputElement.prototype`'s value setter and dispatches `input` and `change` (bubbling), so framework-bound fields notice.
7. It returns `"username,password"`, `"username"`, `"password"`, `"nothing"`, `"no-field"`, `"hidden-field"` or `"origin-mismatch"` (`lastFillResult`). A fill marks the login used.

Nothing is ever filled without a choice: no autofill on page load.

**Dismissing.** Any of these closes the card (the page keeps focus):
- Esc. `handleEscape` closes it first.
- A mouse-down anywhere outside the card (`noteMouseDown`).
- The field losing focus (`loginFieldBlur`), or scrolling out of view (the script sends the same message).
- The web view resigning first responder or leaving its window.
- A new main-frame commit.
- Closing the tab.

A dismissed layer hides itself at once (#128). A click on the focused field brings the card back.

**Never filled:**
- Cross-origin iframes. The script isn't in any frame, and the main frame's origin is compared.
- Plain-http pages that aren't loopback.
- Incognito.
- Other profiles.

### The Passwords card (`aere.passwordsCard`)

**Opening it:**
- From Settings ▸ Passwords & Addresses: **Saved passwords ▸ Open…** (`aere.settings.passwordsButton`) and **Sites that never save ▸ Show…** (`aere.settings.neverSavedButton`, the same card scrolled to that list).
- From the Command Bar: "Passwords" (`AppCommand.passwords`; keywords passwords, logins, saved passwords, keychain, password manager).
- From Tools ▸ Saved Passwords… (the Tools menu lists `toolsMenuCommands`, titled by `AppCommand.menuTitle`). It isn't called "Passwords…" because macOS adds its own Edit ▸ AutoFill ▸ Passwords…, which opens the system Passwords app (#130).
- No shortcut: browsers have no conventional one (Safari and Chrome open passwords from Settings), and none of the free combinations is obvious.

It is refused in incognito (`refusedPasswordRequests`; `AppCommand.pageCommands` is all an incognito window offers anyway). It shows only the current Space's profile.

Contents:
- A search field (`aere.passwordsSearchField`) filters by site and user name as you type.
- A list (`aere.passwordsList`) of rows `aere.passwordRow.<n>`. Each row shows the host and the user name, and has an accessibility value of "user @ origin" (never the password).
- An empty label (`aere.passwordsEmptyLabel`) and a status line (`aere.passwordsStatus`).
- A "Never saved" section (`aere.passwordsNeverHeader`) with rows `aere.passwordException.<n>` and remove buttons `aere.passwordExceptionRemove.<n>`.

Per row:
- **Copy user name** (`aere.passwordCopyUsername.<n>`; disabled when there is none).
- **Copy password** (`aere.passwordCopyPassword.<n>`):
  - Asks LocalAuthentication `.deviceOwnerAuthentication` (Touch ID or the login password) with the reason "copy the password for `<host>`".
  - Once confirmed, the card stays unlocked for 5 minutes (`PasswordsCard.unlockDuration`). Closing and reopening the card asks again.
  - If denied, nothing is copied and the status reads "Couldn't confirm it's you, so nothing was copied."
- **Edit** (`aere.passwordEdit.<n>`, Return, right-click): the same identity check as copying (the same 5 minutes; asked again at Save if they ran out), then site address, user name and a new password in `aere.passwordEditor`. The saved password is never put into the field: empty keeps it. **Add Password…** (`aere.passwordAddButton`) uses the same form.
- **Delete** (`aere.passwordDelete.<n>`, ⌫, right-click): after Touch ID (the same five minutes as copying), then at once, with Undo (2026-12-16; before, a question). The password leaves the Keychain at once and waits in memory only, held by the Undo message (`RemovedLogin`); Undo writes it back with its dates, unless the same login was saved again meanwhile; if the Keychain refuses, Aere says so and offers Undo again, and the password isn't lost. Quitting or a crash leaves it deleted. If the Keychain won't hand the password over, Aere asks first instead (`aere.passwordDeleteAsk`), because then there is nothing to undo with.
- Removing a "Never saved" site has Undo too.

Pasteboard (`PasswordPasteboard`):
- A copied password is written with the concealed type `org.nspasteboard.ConcealedType`, so clipboard managers skip it.
- It is cleared after 60 s, but only if the pasteboard's `changeCount` is still the one the copy set (something copied since is left alone).
- It is also cleared on quit.
- Under tests everything goes to a private named pasteboard (`com.sanskarthapa.Aere-Browser.test-passwords.<storage id>`, released on teardown). The general pasteboard is never touched.

### Security rules (what reviewers should check)

- **Where passwords exist:**
  - In the Keychain (or the in-memory test store).
  - Briefly in the page-script message.
  - In a `PasswordSaveOffer` until it is answered.
  - In the fill call's arguments.
  - On the pasteboard after an authenticated copy.
  - In the editor's secure field until Save or Cancel (only what was typed, never the saved one).
  - In a `RemovedLogin` while Undo is offered after a delete (about 8 s; gone with the message or the window; longer only when the Keychain refused the Undo, while it is offered again).
- **Where they never go:** SQLite, logs (`events` holds origins and outcomes only, capped at 200), accessibility values, labels, tooltips, snapshots, or test output. `testTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt` walks every view's exposed text and the event log for the typed password.
- **Origin:** always WebKit's frame origin, compared exactly. There is no "same site" or subdomain matching.
- **Page reach:** the page can't call `__aerePasswords` (isolated world). A page that posts fake `loginSubmitted` messages can't: only the `"aere"` world has the handler.
- **Incognito** reaches neither the store nor the card, and its submits are refused before anything is read.

### Entry points

| What | Where |
|---|---|
| Save prompt | `TabWebState.passwordOffer` → `TabPaneView.setPasswordOffer` |
| Suggestions | `TabWebState.passwordSuggestions` → `TabPaneView.setPasswordSuggestions`; keys in `BrowserWindowController.handlePasswordSuggestionKey`; Esc in `handleEscape`; outside clicks in `noteMouseDown` |
| Card | `BrowserWindowController.showPasswords()` (`AppCommand.passwords`, Tools ▸ Saved Passwords…) |
| Manager | `AereAppController.passwords` (`PasswordManager`), set on `engine.passwords` and `workspace.passwords` in `makeWorkspace`; `makePasswordStore(for:)` picks the backend |

### Tests (`Aere BrowserE2ETests/Smoke/PasswordsSmokeE2ETests.swift`, 9)

Fixture routes are registered by the test. All passwords are fake.
- `/m12c/login[?off=1]`: a classic POST to `/m12c/session`, which returns 303 → `/m12c/welcome`. The page counts `input` / `change` events per field in `#counts`.
- `/m12c/js-login`: a fetch to `/m12c/api-login` (401 for "wrong"), then a DOM swap.
- `/m12c/signup`, `/m12c/change`, `/m12c/ambiguous`.
- `/m12c/frame-host?src=`: the localhost login page in an iframe on 127.0.0.1.

Typing uses real key events (`driver.typeKeys`). Fields are focused and buttons pressed by real clicks (`clickElement`), and logins are submitted by real Return presses.

| Test | What it proves |
|---|---|
| `testTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt` | Real typing + Return POSTs what was typed. The offer survives the redirect. The banner sits at the top and lets page clicks through. The password appears in no view text and no event. Save stores it with `lastUsed`. The same login again offers nothing ("already saved"). A real click on the submit button offers a second user. |
| `testUpdateNeverAndNotNow` | Another password for a saved user name offers Update and replaces it (still one login). Not Now stores nothing and asks again. Never writes the SQLite exception and stops offers ("refused never") for that origin only (localhost still offers). The card lists and removes the exception, and offers come back. |
| `testScriptLoginsAndWhichPasswordAFormHolds` | A fetch + DOM-swap login (button and Enter) is offered and saved. A wrong password is never offered, not after 3 s and not when leaving after retyping. Sign-up saves the new password. A change offers Update with the new one. An ambiguous form offers nothing. `autocomplete="off"` is still offered. |
| `testSuggestionsOnlyOnTheExactOriginAndFillingFiresEvents` | Focus by click shows user names only, under the field, with nothing filled. Esc (real key 53) dismisses and the field keeps focus; a click on the field brings it back. ↓ ↓ Return fills the second login, fires input and change on both fields (page counters) and doesn't submit. A real click on a row fills. A click elsewhere dismisses. localhost gets no 127.0.0.1 logins. A cross-origin iframe is typed into and submitted: no suggestions, no offer. |
| `testIncognitoNeverOffersFillsOrOpensTheCard` | An incognito tab: no suggestions even with a matching stored login, its submit is refused ("refused incognito"), no banner, the card refused twice (method and command), no `.passwords` command, and nothing in the normal profile. |
| `testPasswordsCardListsSearchesCopiesAndDeletes` | The Command Bar opens the card. Rows are sorted by host, with ids and accessibility values. Search by real keys covers user names, sites, no match (empty label) and clearing. Copy user name needs no confirmation. Copy password: denied copies nothing; allowed copies with the concealed type; another copy in 5 minutes doesn't ask; after expiry or reopening it asks. The pasteboard is cleared after the delay unless changed since, and the general pasteboard is untouched. Armed delete deletes on the second press. Esc closes. |
| `testProfilesKeepTheirOwnLoginsAndDeletingAProfileRemovesThem` | A second profile sees no suggestions, logins or exceptions of the first, and saves its own. Deleting it removes its logins and exceptions (memory and SQLite) and keeps the first profile's. A relaunch with the same storage id keeps logins and exceptions, and suggestions still show. A fresh storage is empty. |
| `testOriginRulesAndValueCleaning` | `allowsPasswords` (https, the three loopback names, not http / 127.0.0.2 / `localhost.example.com` / file / ftp), origin normalisation (case, default ports, IPv6, port 0), `cleanUsername`, schema v11, the Keychain store refusing to run under the test host, the in-memory backend in use. |
| `testPromptSuggestionsAndCardInLightAndDark` | In Light and Dark: the suggestions card, banner and card follow the appearance. Banner buttons sit inside the card without overlapping. Row text stops before the buttons. "No user name" shows and its copy button is disabled. The card fits the window. Snapshots. |

Two other tests changed:
- `Suite/ShortcutsAuditE2ETests.testMenuBarItemsRunTheirActions` now runs Tools ▸ Saved Passwords…
- `Smoke/SpaceColorSmokeE2ETests` checks `schemaVersion >= 10` instead of `== 10`.

Snapshots: `m12c-save-prompt-{light,dark}`, `m12c-suggestions-{light,dark}`, `m12c-passwords-card-{light,dark}`, `m12c-passwords-card-armed-{light,dark}`.

`PasswordsSmokeE2ETests` passed 9 of 9 in three runs in a row (about 29 s each).

**Full suite after 12c (2026-12-03): 261 tests: 234 passed, 25 skipped (the 24 opt-in real-site tests and the opt-in video test), 2 failed.** The 2 failures are not caused by 12c:
- The two tests are `CrossFeatureContentE2ETests.testHibernationSparesTheTabPlayingVideo` and `ScenarioWorkflowsE2ETests.testLectureVideoNotesSplitMiniPlayerAndHibernation`. In both, the fixture video reported paused after other tabs opened or the sidebar toggled.
- Both passed in the first full run that afternoon.
- In the second run they failed, and they kept failing when run on their own, and then on an untouched checkout of `HEAD` (`37e1fe5`, without any 12c change) built into a separate derived-data folder. They also failed with the password script removed from `AerePageScript`.
- So it is a state of the host Mac at that time, not this change. It is worth re-running them.

The first full run had found one real problem: the menu audit's "Passwords…" item (#130). The WebKit data-store folder was empty afterwards.

### QA findings (`Suite/AdversarialPasswordsE2ETests.swift`, 13 tests)

Adversarial tests on top of the smoke class. Fixture server only (127.0.0.1, localhost / `[::1]`, plus a second 127.0.0.1 server on another port), the in-memory store, the authentication hook and the private pasteboard. All passwords are fake.

| Test | What it tries |
|---|---|
| `testPageWorldCannotReachThePasswordScriptHookItOrFakeItsMessages` | The page world sees no `__aerePasswords` / `__aereInstalled` / `__aereMedia` and no `aere` handler (the "aere" world does). Posting fake `loginSubmitted` / `loginFieldFocused` throws; `window.postMessage` reaches nothing. A page hooking the value setter, `Object.defineProperty`, `dispatchEvent`, `addEventListener`, `querySelector(All)`, `getComputedStyle` and defining its own `__aerePasswords` still gets suggestions and a fill, and none of its hooks is called. The page sees only untrusted `input` / `change` events. |
| `testNothingFillsWithoutAChoiceAndEarlyOrBackgroundClicksDont` | Programmatic focus plus synthetic ArrowDown / Enter / click / submit events fill nothing. A "click twice" bait that opens the card under the pointer: the second click is ignored, a deliberate one 0.5 s later fills (#132). A background tab focusing its field gets no suggestions, and switching to it fills nothing (#133). |
| `testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled` | `opacity: 0` wrapper, `left: -9999px` and 2 px fields focused by script: no card. A visible user name + transparent password: only the user name is filled. A field scrolled out of view loses its card; a click brings it back (#134). |
| `testOriginsNeverMixAcrossPortsHostSpellingsAndSchemes` | Logins for `127.0.0.1:A` never show on `127.0.0.1:B`, `localhost:Q` or `[::1]:Q`; `[::1]` gets only its own. A submit on port B saves for B only. http vs https, upper-case hosts, `javascript:` and `blob:` URLs. A `data:` page: no suggestions, no offer. |
| `testNavigationsWhileSuggestionsShowNeverFillAnotherPage` | Same-origin `pushState` with the card open still fills. A cross-origin navigation while the card shows: it goes, and choosing from the old card is refused (`fill refused`). Five fills sent at the instant a cross-origin load starts never land on the new origin. The script's own check returns `origin-mismatch`. A transparent cross-origin iframe over the user name field takes the click; nothing is suggested. |
| `testScriptDrivenSubmitsOfferOnlyTheirOwnOriginAndValues` | A page's own `requestSubmit()` with script-set values is offered (as in Safari), for that page's origin. `form.submit()` with no user action: no offer. A form posting to another origin is saved for the page typed into. 30 cancelled `requestSubmit`s that keep the form: no offer, at most one banner. |
| `testSaveBannerNamesAndSavesItsSubmitOriginAndSurvivesRaces` | A login redirected (303) to another origin: the banner names the origin typed into, Save stores it there and not under the page now showing. Return pressed twice: one offer. Submit then close the tab: dismissed, a late Save does nothing. Two tabs at once: two offers, both saved. Never then another submit: refused. Save, then delete the profile at once: no login left for it. |
| `testOddUsernamesAndPasswordsRoundTripExactly` | Japanese, emoji, surrounding spaces (trimmed), NUL (dropped), empty user name, `Alice` and `alice` (two logins), a 4096-character password: offered and stored exactly. A 600-character user name and a 10 KB password: refused, never cut. A password with quotes, backslashes, `</script>`, emoji and a zero-width space fills back unchanged. |
| `testFiveHundredLoginsStayUsableInTheCard` | 530 logins: the card opens in about 0.38 s, a search keystroke takes about 0.16 s, the last row can be scrolled to and deleted. 30 logins on one site: the suggestion card shows 6 and fits. |
| `testCopyingRefusesWithoutConfirmationAndHandlesDeletedLogins` | No authentication answer: nothing copied, pasteboard untouched. Allowed: concealed type. A login deleted elsewhere while the card shows it: "isn't saved any more", nothing copied, the list catches up. Clearing after the delay and on quit. `NSPasteboard.general` untouched. |
| `testSecretsStayOutOfViewsDescriptionsCommandBarAndHistoryOfPOSTLogins` | The password is in no view text, event, `description`, `debugDescription`, `dump` or `Mirror` of the offer (#135), suggestion state, Command Bar row or History entry of a POST login. A GET login form: the password is in the URL and in History (documented). |
| `testAVersion10StoreMigratesToVersion11AndKeepsItsData` | A real v10 file (table dropped, `user_version` 10) opens without a store issue, keeps its profile and Space, gets `password_exceptions`, takes an exception, and is v11 on disk and across a relaunch. |
| `testSuggestionsCardStaysInsideANarrowWindowInLightAndDark` | A 760 × 520 window: fields in the bottom-right corner open the card above them, inside the page. Page zoom 150 %: the card is right under the field. A long user name in the banner: buttons inside, not overlapping. Snapshots. |

Bugs found and fixed:
- **Clicks on a card that had just appeared filled it** ("click twice" bait). Pointer clicks are ignored for 0.5 s after the card is placed (`PasswordViews.swift`, `PasswordSuggestionsLayer.choose(_:byPointer:)`; #132). Reproduced before the fix (`fillCount` 1).
- **Background tabs got suggestions** from a script `focus()`. `PasswordManager.pageHasKeyboardFocus` (`PasswordManager.swift`; #133). Reproduced before the fix.
- **Invisible, off-screen and tiny fields got suggestions and fills.** `seen` / `onScreen` in `PasswordPageScript.swift` (#134). Reproduced before the fix.
- **`dump` / `Mirror` showed the offer's password.** `PasswordSaveOffer.customMirror` (#135). Reproduced before the fix.
- The smoke test's row click now waits out the click delay.

Security notes, most serious first:
1. Fixed: clickjacking a fill through a card opened by the page (#132), cards prepared in background tabs (#133), and fills into fields the user can't see (#134). Each could hand a saved password to a script on the login page's own origin without a deliberate choice.
2. Holds: the page world can't see the script or the handler, can't fake messages, and its DOM hooks are never called. The origin is always WebKit's, compared exactly; no fill lands on another origin, even when raced with a navigation.
3. Expected, as in Safari: a page's own script-submitted values are offered for its own origin, and the page reads the fields once filled.
4. Documented: a GET login form leaves the password in the URL and History (the site's leak). `dump` of a `PasswordSaveOffer` was redacted only by the fix.

Suspected, not proven:
- The Keychain backend, a real Touch ID prompt and the general pasteboard stay untested by rule.
- A card shown on an autofocused field while the user types elsewhere in the same page: ↓ then Return would choose. Pages can't send those keys, so it needs the user's own keys.
- A Save racing a profile deletion relies on the two store calls running in order. That holds for the in-memory store and the Keychain store's serial queue, but isn't enforced.

Snapshots: `m12c-qa-suggestions-corner-{light,dark}`, `m12c-qa-suggestions-zoomed-{light,dark}`, `m12c-qa-banner-narrow-{light,dark}`, `m12c-qa-banner-light`, `m12c-qa-card-530-light`.

### Not done / limits

- **Keychain backend:** untested by the E2E suite, by rule. It needs a manual check on a signed build. An item written by one signing identity may prompt "Aere Browser wants to use your confidential information" after re-signing (login-keychain ACLs are bound to the code signature). The data-protection keychain would avoid that but needs a keychain-access-group entitlement and a provisioning profile.
- **Real LocalAuthentication prompt:** untested. Tests answer through `authenticationResponder`. A Mac without Touch ID falls back to the login password (`.deviceOwnerAuthentication`). With no passcode set, `canEvaluatePolicy` fails and copying is refused.
- **Frames:** logins inside iframes (even same-origin ones) are neither saved nor filled.
- **Multi-step logins:** user name on one page, password on the next. The second page usually has no visible user name field, so the login is saved with an empty user name (hidden user name fields are ignored).
- **Detection limits:** shadow-DOM fields, `contenteditable` and canvas logins aren't detected. A script login that keeps the password field visible after success (for example only showing a toast) isn't offered.
- **Not done:** no password generation, no passkeys, no import of passwords from other browsers (M8 never imports passwords), no "show password" in the card, no editing.
- **More than 6 logins on one site:** the card shows the first 6 by user name; the rest can only be copied from the Passwords card (QA).
- **Matching:** suggestions match the exact origin only. `www.example.com` and `example.com` are different, as are http and https.
- **Copied passwords:** cleared after 60 s only while Aere runs. If Aere crashes, a copied password stays on the pasteboard.

## 12d Translate pages on this Mac

A page in another language can be translated in place, on this Mac. The text is replaced where it is, the layout and links stay, and Show Original brings back the exact original. Aere detects the page's language. When it isn't the language you read, a translate glyph appears over the address pill. The glyph opens a card that says "Translate from French to English", with a target picker, Translate and Show Original. The Command Bar's "Translate Page" and View ▸ Translate Page / Show Original toggle the page directly. Translation runs through Apple's Translation framework (`AppleTranslator`); no page text leaves the Mac. **Under the test host the real framework is never called:** every test runs `FakePageTranslator`, so nothing is downloaded and no system sheet appears. **The real Translation framework path is untested** (see "Not done / limits").

No schema change. Two `AereSettings` keys: `aere.translation.target` (the chosen target; unset means the preferred language) and `aere.translation.alwaysTranslate` (languages translated as they load). (2026-12-16) Settings ▸ Websites & Extensions ▸ **Always-translated languages** lists them (`aere.alwaysTranslateCard`, rows `aere.alwaysTranslate.<code>`), each removed with × or ⌫ and Undo; before, one could only be switched off from a page in that language.

### Detection (`PageTranslationManager.tabDidFinishLoading`)

- **When:** after every main-frame `didFinish`, once per document (`tab.state.pageLanguage == nil`), for http, https and file pages.
- **Reading the page:** `window.__aereTranslate.sample(4000)` runs in the `"aere"` world. It returns `<html lang>` and up to 4000 characters of *rendered* text, meaning visible text nodes outside skipped elements (`checkVisibility`).
- **`lang` wins** when `TranslationLanguage.normalized` accepts it:
  - The primary subtag is lowercased (`es-ES` becomes `es`).
  - Chinese keeps its script (`zh-Hans` / `zh-Hant`; `zh-TW` and `zh-HK` count as `zh-Hant`).
  - `und`, `mul`, `zxx` and `mis` are rejected.
  - (QA, #146) The primary subtag must be a real language (`Locale.LanguageCode(_:).isISOLanguage`): `lang="xx"` or `lang="qq-QQ"` falls back to the recognizer instead of making a page "in xx". Withdrawn codes are mapped to today's (`iw` → `he`, `in` → `id`, `ji` → `yi`, `jw` → `jv`, `mo` → `ro`).
  - A page whose `lang` says French but whose text is English counts as French, as in Safari and Chrome.
  - (QA, #147) **Except** when the declared language is the preferred language or the target: then the sample is also run through the recognizer, and a text of at least 200 letters recognised with confidence ≥ 0.9 as another language wins (event `detected fr (recognizer over lang en)`). Many sites ship one template's `lang="en"` on pages in every language; such a page was never offered and Translate Page answered "already in English". Shorter or less certain text keeps the declaration.
- **No usable `lang`:** `NLLanguageRecognizer` runs in `Task.detached(priority: .utility)`, off the main actor (lesson #137). Words containing a digit (ids, hashes, versions) are dropped first (lesson #143). It needs at least 20 letters and a confidence of at least 0.5; otherwise the language stays unknown and no button shows.
- **Result:** `TabWebState.pageLanguage` is set, a `detected <code> (lang|recognizer)` event is noted, and "Always translate" starts if the language is on the list.
- **Every commit clears it** (`tabDidCommit`): a new document is detected again.

### The preferred language and the target

- **Preferred language:** `TranslationLanguage.systemPreferred` (the first of `Locale.preferredLanguages`). Under tests it is `en`. `--translation-target=<code>` overrides it in both cases.
- **Target:** `AereSettings.translationTarget` when the user picked one, else the preferred language. Incognito keeps its own pick in memory (`incognitoTarget`) and never writes the setting.
- **Offer rule (`offersTranslation`):** the glyph shows when the page's language differs from both the preferred language and the target, or while the page is translated (so Show Original stays reachable). A French page with the target set to French shows nothing.

### Translating in place (`Features/Translation/TranslationPageScript.swift`, spliced into `AerePageScript`)

The page side runs in the isolated `"aere"` world, main frame only, and talks through the one `aere` handler. Native code calls `window.__aereTranslate` with `WebKitTab.evaluateInAereWorld` (values go as arguments).

- **`begin(session, 30000, 600000)`:**
  1. Restores any earlier translation.
  2. Walks the body with a `TreeWalker`. It takes every text node with a letter, and the `title`, `alt`, `placeholder` and `aria-label` attributes.
  3. Gives each a fresh id. It keeps the original text, plus the leading and trailing whitespace, which is put back around the translation.
  4. Starts a `MutationObserver`.
  5. Returns `[[id, text]]` and `truncated`.
- **Skipped, subtree and all:** `script`, `style`, `noscript`, `template`, `code`, `pre`, `kbd`, `samp`, `var`, `textarea`, `input`, `iframe`, `object`, `embed`, `canvas`, `svg` and `math`. Also skipped: anything with `translate="no"`, class `notranslate`, or that is editable (`isContentEditable`), and (QA, #145) an `<option>` without a `value` attribute: its text is what the form submits and what `select.value` returns, so translating it changed the form's data. Options with a `value` are translated.
- **Form fields:** an `input` or `textarea` keeps its value and text, but its placeholder, title and aria-label are translated.
- **What isn't translated:** `<title>` (the tab title) and text without letters (`2024 — 42 %`).
- **Hidden text is translated too**, like Chrome: a menu that opens later is already in English. Only the language sample uses visible text.
- **Native side (`PageTranslationManager.translate` → `drain`):**
  - The items go to the translator in batches of at most 120 strings or 4000 characters.
  - Each batch is written back with `apply(session, pairs)`.
  - `apply` writes a value only if the node or attribute still holds its original (or the last translation). A page that changed the text meanwhile keeps its own text.
  - `apply` answers −1 when the session is no longer the page's, for example after a new document. The job then ends quietly.
  - (QA, #148) An empty or blank answer for a string isn't written: that text keeps its original instead of vanishing from the page.
- **States:** `TabWebState.translation` (`PageTranslationState`) goes through `original`, `translating` ("Translating… N of M"), `translated` ("Translated from French to English.") and `failed`, with the source, target, counts and message. The status line shows the message. (QA, #149) When the first pass hit its cap, `translated` says so: "Translated the first 30,000 pieces of text from French to English. This page is too long to translate the rest."
- **Nothing but text is written to the DOM.** There are no marker attributes or classes: ids live in a `Map` and `WeakMap` in the aere world, so the page can't see or forge them. `document.body.innerHTML` after Show Original is byte-for-byte what it was before, unless the page itself changed something.
- **Show Original (`restore()`):** puts every original back where the node still holds the translation it was given, stops the observer, and forgets every id.

### Dynamic content

- **What is watched:** while translated, the observer collects added nodes, changed text nodes and changed translated attributes.
- **Throttled, not debounced:** one flush every 250 ms, so a ticker that adds text every 20 ms still gets translated.
- **Each flush:** posts at most 400 items or 40 000 characters as `translateMore`, which the manager queues into the same job.
- **Big subtrees:** when an added subtree doesn't fit in one flush, the node goes back on the pending list. The next flush walks it again, and text already sent is skipped (lesson #138).
- **Limits:**
  - At most 5000 pending nodes per mutation burst.
  - At most 20 000 dynamic items per page. At that point the observer stops and posts `translateLimit` (noted as `dynamic limit`).
- **Changed text:** text the page changes after it was translated gets a new id and is translated again. A late answer for the old id finds nothing.

### Navigation

- **A commit ends the job:** `tabDidCommit` (and `tabDidLoseDocument` for a crash or a closed tab) drops the job, clears `pageLanguage`, and resets the state to `original`. The next page is detected again and never translated by carry-over. Only "Always translate" translates it.
- **Back / Forward:** can restore a translated page from the back-forward cache. The page script listens for `pageshow` with `persisted` and restores the original there, so the page and the native state agree (lesson #140).

### States the card handles

| State | Card | Command Bar / menu |
|---|---|---|
| Installed | "Translated on this Mac. Nothing from the page is sent anywhere." Translate enabled. | Translates. |
| Downloadable | "French to English needs a one-time download from Apple. After that, pages are translated on this Mac, offline." The button reads **Download and Translate**, and **Open Language Settings** shows. | Opens the card. |
| Unsupported | "This Mac can't translate French to English." in the warning colour. Translate is disabled (alpha 0.4). Another target can be picked. | Opens the card. |
| Download refused or failed | "Couldn't download French. You can add it in System Settings ▸ General ▸ Language & Region ▸ Translation Languages." **Open Language Settings** stays. | — |
| Failure mid-page | "Translation stopped: <reason> The page is back to its original text." Every original is restored (`restored N after failure`). | Notice with the same text. |
| Same language | "This page is already in English." | Notice. |
| No text | "There's no text to translate on this page." | Notice. |
| Unknown language | "Aere couldn't tell what language this page is in." | Notice. |
| No page (start page, Easel) | — | Notice "There's no page to translate here." (`refusedTranslationRequests`). |

### The translator (`Features/Translation/PageTranslator.swift`)

`PageTranslator` has three methods:
- `status(from:to:) async -> TranslationAvailability` (installed, downloadable or unsupported)
- `translate(_:from:to:) async throws -> [String]` (one batch, in order)
- `@MainActor requestDownload(from:to:in:) async -> Bool`

**`AppleTranslator` (the app, untested by E2E):**
- **Status:** from `LanguageAvailability().status(from:to:)`. `.supported` counts as downloadable.
- **Translation:** through `TranslationSession(installedSource:target:)` (macOS 26). It translates only with installed languages, so it never shows UI by itself.
  - One session is kept per pair in a private actor (sessions aren't Sendable).
  - Each request carries its index as `clientIdentifier`, and responses are mapped back by it.
  - A session that throws is dropped and made again next time. The error's description becomes the failure reason.
- **Download path:** the only public API that downloads languages is `prepareTranslation()` on a session that SwiftUI's `.translationTask(_:action:)` provides.
  1. `requestDownload` adds a 1 × 1 clear `NSHostingView` (`aere.translationDownloadHost`) carrying that modifier to the window's content view.
  2. Its task calls `prepareTranslation()`, which shows the system's download sheet.
  3. The request ends when that call returns or throws, or after 10 minutes (`TranslationDownloadView.timeout`), and the host is removed.
  4. The cached sessions are reset, and the pair counts as downloaded only if `status` now says installed.
- **Fallback when the download is refused or fails:** "Open Language Settings" opens `x-apple.systempreferences:com.apple.Localization-Settings.extension`.
- **Under tests:** `openLanguageSettings` only counts (`languageSettingsRequests`). The framework is never touched.

**`FakePageTranslator` (XCTest host and `--ui-testing`):**
- **Translation:**
  - Word tables for fr/de/es → en (`bonjour` → hello, `chat` → cat, `Hund` → dog…), keeping a leading capital.
  - Unknown words become `⟦word⟧`; punctuation, digits and spaces stay.
  - A target other than English gives `[xx] original`.
  - The mapping runs in `Task.detached`.
- **Injectable:** status per pair (`setStatus`), `defaultStatus`, `delay` per batch, `failAfterBatches`, `failureReason`, `downloadSucceeds`, and (QA) `transform`, which replaces the word tables with any answer (wrong counts, empty strings, markup).
- **Counted:** `batches`, `characters`, `strings`, `failedBatches`, `statusChecks`, `downloadRequests` (`"fr>en"`) and `largestBatch`.

### The card (`Features/Translation/TranslationCard.swift`, `TranslationCommands.swift`)

- **`TranslateCard`** is an `OverlayCardView` (`aere.translateCard`, 340 pt wide) anchored to the glyph. It holds:
  - the summary `aere.translateSummary`
  - "To" and the picker `aere.translateTargetPicker` (a `ScribbleMenuButton`; items `aere.translateTarget.<code>`, 20 languages plus the preferred one, never the page's own; its accessibility value is the target code)
  - the status `aere.translateStatus`
  - the toggle "Always translate <Language>" `aere.translateAlwaysToggle`, hidden in incognito
  - **Open Language Settings** `aere.translateSettingsButton`, shown only when a download is needed or failed
  - **Show Original** `aere.translateShowOriginalButton`, enabled only while translated
  - **Translate** `aere.translateConfirmButton` (primary)
- **`TranslateCardSession`** binds the card to the tab with an `ObservationLoop`. It caches the translator's status per pair and turns each control into a manager call.
- **Picking a target:** remembered (in memory for incognito). A translated page is translated again into the new target, after a quiet restore. A message left over from the old pair (unsupported, download) is cleared.
- **Turning on "Always translate":** saves the language and translates this page (the manager reports a download or an unsupported pair in the status line).
- **Glyph:** `ScribbleGlyph.translate` ("A", "文" and a curved arrow), `aere.translateButton`. (QA, #144) While offered it takes the **end slot** of the page-tools group (Site Settings moves one slot left), and the pill keeps 125 pt for the five tools (100 otherwise).
  - Accessibility value: `hidden`, `offered`, `translating` or `translated`.
  - Red accent (the cursor colour) while the page is translated.
  - (QA, #144) `AddressPillView.toolsMode` is `all`, `compact` or `none`. `all`: the host fits beside every tool (or the pointer is on the pill). `compact`: it doesn't, but the host, shortened by whole leading labels and never past its registrable domain, fits beside the glyph alone (`compactInset` = 25 pt, set by `SidebarView.setTranslation`); the glyph stays at full ink and the other four fade as in M10. `none`: not even that fits; everything fades. Pointing at the pill brings the others back beside it and the glyph doesn't move. Before this, five tools left the host ~29 pt, so the glyph was faded on every host ("127.0.0.1" included) and only showed on hover.
- **View menu:** "Translate Page" / "Show Original" (`TranslationMenuModel`). SwiftUI reads the title when it rebuilds the menu, so `syncMenuBarItem()` also renames the `NSMenuItem` the moment the state changes (lesson #141). No shortcut.

### Incognito

Translation works the same in an incognito window ("Translate Page" is one of `AppCommand.pageCommands`, the only commands incognito offers). Differences:
- The target stays in memory.
- There's no "Always translate".
- Nothing is written to `AereSettings`, the store or history.
- The manager's `events` never hold page text in any window (only codes, counts and outcomes).

### Entry points

| What | Where |
|---|---|
| Glyph | `SidebarView.translateButton` → `BrowserWindowController.showTranslateCard()` |
| Command Bar | `AppCommand.translatePage` (keywords translate page, translate, translation, translate this page, language, show original) → `toggleTranslation()` |
| Menu | View ▸ Translate Page / Show Original → `AereAppController.shared.currentBrowser?.toggleTranslation()` |
| Manager | `WebKitTabEngine.translation` (`PageTranslationManager`), made in `AereAppController.makeEngine` with `AppleTranslator` or, under tests, `FakePageTranslator` |
| Page events | `WebKitTab` `didCommit` → `tabDidCommit`, `didFinish` → `tabDidFinishLoading`, crash / tear-down → `tabDidLoseDocument`, `translateMore` / `translateLimit` messages → `tab(_:didAddText:session:)` / `tabReachedDynamicLimit` |

### Tests (`Aere BrowserE2ETests/Smoke/TranslationSmokeE2ETests.swift`, 12)

**Fixtures.** Routes are registered by the test:
- `/m12d/fr`: French, with every skipped kind, attributes, whitespace, inline markup and text without letters.
- `/m12d/next`: French, the link target.
- `/m12d/de-nolang` and `/m12d/en-nolang`: no `lang`, so the recognizer decides.
- `/m12d/es` (`lang="es-ES"`), `/m12d/en`, `/m12d/mixed` (`lang="fr"`, English text) and `/m12d/empty`.
- `/m12d/live`: `addParagraph`, `startTicker`, `addMany` and `setCounter`.
- `/m12d/large?n=`: n paragraphs of two translatable text nodes each.

**Tests:**
- `testDetectionAndButtonVisibility`: lang vs recognizer, `es-ES` → `es`, lang wins over text, the glyph follows the selected tab and sits over the pill, `--translation-target=fr` flips which pages offer it, and events hold no page text.
- `testButtonAndCardTranslateInPlaceAndRestoreExactly`:
  - Real presses: the glyph, Translate and Show Original.
  - Text, whitespace and inline markup are translated (a value-less `<option>` keeps its text since QA, #145); code, pre, `translate=no` (also nested), `.notranslate`, contenteditable, field values, style and script are untouched.
  - The four attributes are translated, and no marker attributes are added.
  - Batches are at most 120 strings.
  - `body.innerHTML` is identical after Show Original, and the page title is untouched.
  - A node the page changed while translated keeps the page's text.
- `testCommandBarAndMenuToggle`:
  - The no-page notice.
  - The Command Bar translates and shows the original.
  - "languagetool.org" isn't the command (lesson #139).
  - English page and empty page notices.
  - View ▸ Translate Page, then the item reads Show Original and restores.
- `testDynamicContent`:
  - An added paragraph and a changed text node are translated.
  - A 20 ms ticker is fully translated.
  - 1000 paragraphs added in one subtree arrive in several bounded messages.
  - Show Original restores all of it.
  - After that, nothing more is translated.
- `testNavigationEndsTheTranslation`: a link click gives an untranslated, re-detected page with no new batches; Back shows the exact original (back-forward cache), which translates again normally.
- `testUnsupportedPair`: the card's message, Translate disabled, the Command Bar opens the card, and picking Spanish translates (`[es] …`) and saves the target.
- `testDownloadableAndDownloadFailure`: the download message, Language Settings recorded once, Download and Translate requests `fr>en` and translates, and a refused `de>en` download shows the System Settings path with nothing translated.
- `testFailureMidPageRestoresTheOriginal`: 600 paragraphs, failure after 3 batches, the exact message, and `body.innerHTML` back to the original.
- `testIncognitoTranslatesAndRecordsNothing`: the glyph and card in an incognito window, no Always toggle, the target in memory only (`[de] …`), nothing saved, the normal window still targets English.
- `testAlwaysTranslateAndTargetPersistAcrossRelaunch`: Spanish and Always translate French survive a relaunch, a French page translates as it loads, German doesn't, and turning it off stops it.
- `testLargePagePerformance`: 3000 paragraphs (6000 text nodes), timed (below).
- `testCardInLightAndDark`: the face colour, labels not cut off, buttons not overlapping, the red glyph when translated, and snapshots.

Also covered:
- `SettingsAuditE2ETests.testTranslationSettingsPersistAndCardFits`: target and Always translate pressed on the card, a relaunch reads them back, and `layoutProblems` finds nothing for the plain and download cards in Light and Dark.
- `ShortcutsAuditE2ETests.testMenuBarItemsRunTheirActions`: View ▸ Translate Page exists with no shortcut and answers on an English page without translating.

**Measured** (the fake translator is instant, so this is the cost of walking, messaging and writing back, not of a model):
```
M12d-METRIC translate-large-page nodes=6000 batches=50 ms=64 firstPassMs=63
M12d-METRIC restore-large-page nodes=6000 ms=1
```

**Snapshots:**
- `m12d-card-{light,dark}`, `m12d-card-window-{light,dark}`, `m12d-card-translated-{light,dark}`
- `m12d-translated-{light,dark}`, `m12d-translated-card-light`
- `m12d-card-download-light`, `m12d-translate-glyph-{light,dark}`
- `m12d-audit-card-{plain,download}-{light,dark}`

### QA findings (`Aere BrowserE2ETests/Suite/AdversarialTranslationE2ETests.swift`, 13 tests)

Tests (fixtures under `/qa/*`, registered by the test; the fake's `transform` stands in for a misbehaving model):
- `testTranslateGlyphShowsWithoutHoveringWheneverTheHostFits`: on "127.0.0.1" at the default size, without hovering, the glyph has full alpha (the other four tools faded), sits inside the pill after the host text, a click at its centre hits it, and its ink is in the sidebar's pixels (349 px in Light, 342 in Dark; 0 when faded, which proves the capture honours alpha). Hover keeps it in place. A long host is shortened to "…mozilla.org" with the glyph still shown; a 45-character registrable domain makes everything fade. An English page puts Site Settings back in the end slot. Light and Dark.
- `testCommandBarFindsCommandsByPrefixesButNotSiteNames`: every `AppCommand` is found by every prefix (2+ characters) of its title and keywords, by a keyword followed by more words, and by "hist", "clear", "pass", "transl", "print", "export" typed into the real Command Bar (first row); plurals ("boosts", "translations", "easels") find their commands; 13 site-like names ("printables.com", "translate.google.com", "boost.org", "printing", …) don't.
- `testShowOriginalRestoresFormsEditsAndSelection`: user edits in an input, a textarea and a contenteditable, a selection in a `<pre>`; while translated `FormData`, `select.value`, datalist values, button and submit values and the selection are unchanged; after Show Original the form's `innerHTML` is identical, the textarea keeps the user's latest edit and the selection is back.
- `testPagesThatRewriteTheirTextWhileTranslated`: a React-style re-render with fresh nodes is translated; a translated node removed and re-added isn't sent again; a page whose own `MutationObserver` reverts every change gets a bounded ping-pong (3300 strings in 3 s for 300 nodes, ≤ 400 per 250 ms flush) that stops at Show Original with every text the page's own.
- `testHostilePageWorldCannotReachOrBreakTranslation`: the page world replaces `CharacterData.data`, `Node.textContent` / `nodeValue`, `getAttribute` / `setAttribute` / `hasAttribute`, `createTreeWalker`, `TreeWalker.nextNode`, `MutationObserver`, `Map`, `WeakMap`, `Set`, `Array.isArray`, `RegExp.exec`, `String.trim` and `setTimeout`, and plants its own `__aereTranslate`: translation and restore are exact, none of its hooks is ever called, it finds no ids or markers. Text containing `<script>` / `<img onerror>` and a "model" answering with markup are written as text: no element is created, no script runs.
- `testHugeDeepAndGiantPages`: 50,000 text nodes (the first pass stops at 30,000 and says so), a 5000-level DOM (text at the bottom translated, text added there while translated too, restored exactly), and a 1 MB text node (split by the HTML parser into 16 nodes of 65,536 characters, each over the 20,000-character limit, so not sent) next to a node with 15,000 spaces inside (translated).
- `testUnicodeOptOutsShadowDOMAndIframes`: emoji ZWJ sequences, decomposed accents, zero-width characters, NBSP padding, RTL text, bidi controls and astral letters are back code point for code point (compared as code point lists: Swift string equality would hide NFC/NFD differences); `translate="no"` holds three levels down; open shadow DOM and a same-origin iframe stay untranslated and keep working.
- `testTranslatorThatMisbehaves`: one string short and one too many fail and restore; empty / blank answers keep the original; a slow model with Show Original after the first batch and with a navigation after the first batch never writes into the restored page or the next one; target == source answers "already in".
- `testReloadCloseSwitchAndHibernateWhileTranslated`: reload brings the original; Back and Forward through the back-forward cache both show originals and translate again; closing a tab mid-translation cancels quietly; switching tabs mid-translation finishes in the background with the glyph following the front tab; a translated background tab hibernates (state reset) and wakes in the original, translatable again.
- `testSplitViewPeekAndSecondWindow`: two Split View panes translate and show the original independently, the glyph follows the focused pane; Translate Page acts on an open Peek's page, not the pane behind it; a second window's pages are their own.
- `testDetectionEdgeCases`: `lang="xx"` / `"qq-QQ"` / `""` fall back to the recognizer; `lang="en-US"` on a long French page is French (and translates); a short French text keeps `lang="en"`; a two-word page has no language (no glyph; Translate Page says it couldn't tell); numbers, versions, code and 60 UUIDs around French text are French; a mixed French / English page comes out as one of the two; an SPA switching to German by `pushState` stays "fr" (documented below).
- `testAlwaysTranslateInIncognitoSavesNothing`: "Always translate French" applies in incognito (French yes, German no); a target picked there stays in memory and the defaults keys don't change; a relaunch has no trace of it.
- `testCardInANarrowWindowWithLongLanguageNames`: at the minimum window size (560 × 420), Chinese, Traditional → Chinese, Simplified in the download state: nothing cut off, truncated or outside, the card inside the window, Light and Dark.

Bugs found and fixed:
- **#144 The glyph was invisible by default.** Five tools over the pill left the host ~29 pt, so on every host the M10 fade hid them all, the glyph included; translation was only discoverable by pointing at the pill. Fixed with the `compact` tools mode (see "The card" above). `SidebarComponents.swift` (`AddressPillView.compactInset`, `toolsMode`, `layout`), `SidebarView.swift` (`setPageToolsVisible`, `setTranslation`, `layout`).
- **#145 A value-less `<option>` leaked translated text into form data** (`FormData`, `select.value`). Such options are skipped. `TranslationPageScript.swift` (`blocked`).
- **#146 `lang="xx"` made a page "in xx"**, offered for a translation no Mac can do, instead of using the recognizer. `TranslationLanguage.normalized` (`PageTranslator.swift`).
- **#147 A page mislabelled with the user's own language could never be translated.** `PageTranslationManager.detect`.
- **#148 Empty answers blanked page text.** `PageTranslationManager.drain`.
- **#149 A page cut at the 30,000-string cap said "Translated"** while 20,000 strings were still French. `PageTranslationManager.translatedMessage`.
- **#150 Plurals stopped finding commands after #139** ("boosts", "translations", "easels"). `CommandBarSuggestion.suggestions` (`CommandBarController.swift`).

Measured (instant fake):
```
M12d-METRIC huge-page nodes=50000 translated=30000 batches=250 ms=15379 worstMainThreadStallMs=38
M12d-METRIC huge-page-restore nodes=30000 ms=7
M12d-METRIC giant-node chars=1048576 gap=30000 ms=409 sentChars=15024
M12d-METRIC fight-back nodes=300 seconds=3 stringsTranslated=3300 pageReverts=3300
```
The 50,000-node page takes ~15 s with an instant translator (about 60 ms a batch), against 63 ms for 6000 nodes in 3000 paragraphs: its 50,000 spans share one block, so every written batch relays that block out before the next round trip. The main thread never stalls for more than ~40 ms. A candidate for M17 (fewer, larger writes per frame).

Snapshots: `m12d-qa-glyph-default-{light,dark}`, `m12d-qa-glyph-long-host-light`, `m12d-qa-card-narrow-{light,dark}`, `m12d-qa-card-long-names-{light,dark}`, `m12d-qa-split-one-pane-translated`.

Suspected, not proven or not changed:
- **Text made editable after translation.** A page that turns a translated paragraph into an editor (`contentEditable = true`, "Edit" buttons) lets the user edit the English text; Show Original keeps what the user typed (correctly), but a page that saves it saves machine-translated text. Chrome behaves the same. Not changed.
- **`translate="yes"` inside `translate="no"`** stays untranslated (HTML says it should be translated). Rare; documented.
- **A same-document language switch** (an SPA changing `<html lang>` and its text after `pushState`) isn't re-detected: detection runs once per document. Translating then uses the old source language.
- **A page that fights translation** (reverting every change) keeps the model busy until the 20,000-string dynamic limit (~12 s at 400 strings per flush) or Show Original.
- **Hibernation** may drop a background tab's translation mid-way (the sweep doesn't wait for it); the tab wakes in the original. Acceptable, not changed.

### Not done / limits

- **The real Translation framework path is untested.** No test calls `LanguageAvailability`, `TranslationSession`, `.translationTask` or `prepareTranslation()`, and none opens System Settings. All of these need a manual check on a real Mac:
  - the download sheet appearing over the browser window
  - what `prepareTranslation()` does when the user cancels
  - real batch latency (Apple's model is much slower than the fake; batches stay at 120 strings / 4000 characters)
  - error texts
  - whether `TranslationSession(installedSource:target:)` behaves as documented on macOS 26.0
- **Language list:** the picker offers 20 common languages plus the preferred one, not `LanguageAvailability().supportedLanguages`. The real list depends on the Mac.
- **Mixed-language pages** are translated as one language (the page's `lang` or the recognizer's best guess). Per-element `lang` attributes are ignored.
- **Frames:** text inside iframes (even same-origin ones) is not translated. Shadow DOM isn't walked. `<title>` isn't translated.
- **Bounds:** at most 30 000 strings or 600 000 characters per first pass (the rest stays in the original; noted as `truncated`), and 20 000 dynamic strings per page.
- **Not done:** auto-translate of a whole site by host, "Never translate <language>", a per-site target, translating selected text only, and showing the original on hover.
- **Glyph:** (QA, #144) it now stays visible while the other page tools fade, as long as the host's registrable domain fits beside it. With a registrable domain too long even for that, it fades with the rest until hovered; the View menu item and the Command Bar still say Show Original.

## 12e Website notifications

A site can ask to send notifications, the way it does in Safari: `Notification.requestPermission()` after a click shows a Scribble prompt in that tab ("127.0.0.1:55345 wants to send notifications", Allow / Don't Allow). After Allow, `new Notification(title, {body, tag, …})` appears in Notification Center with the site as its subtitle. Clicking it brings Aere forward, selects the tab and fires `click` in the page. The answer is remembered per profile and origin, shown and changeable in the site settings card, and cleared by Clear Browsing Data (cookies and site data), Forget This Site and deleting the profile. Settings has "Allow websites to ask to send notifications" (on by default). Incognito denies everything and remembers nothing.

**Under the test host macOS is never touched:** `RecordingNotificationSink` records what would be shown, and UNUserNotificationCenter is never called (no authorization prompt, no banner, no sound). **The real Notification Center path (`SystemNotificationSink`) is untested** (see "Not done / limits").

Schema v12: `site_settings.notifications INTEGER` (1 allowed, 0 blocked, NULL undecided) and `notifications_at REAL` (when the answer was given, for Clear Browsing Data ranges). One `AereSettings` key: `aere.notifications.allowRequests` (absent = on).

### Why a page-world script (the one exception)

WKWebView has no public API for the Web Notifications API. WebKit even ships an inert `Notification` (#152): `permission` reads "default", `requestPermission()` resolves "denied" without asking, and `new Notification()` fires `error`. A page can only see an object in its own world, so the shim has to be in the page world. The owner approved this on 2026-12-03 as the **single exception** to "never inject into the page world" (`docs/architecture.md` §8, §19):
- Only `window.Notification` lives there, with one dedicated page-world handler, `aereNotifications`. The aere-world script, its `aere` handler, passwords, translation and media stay in the isolated `"aere"` world, out of the page's reach.
- The shim is a convenience, not a security boundary. A page can replace it, call the handler itself (#153) or forge any message. Every rule that protects the user is enforced natively in `NotificationManager`.

### The shim (`Features/Notifications/NotificationPageScript.swift`)

A `WKUserScript` at document start, `forMainFrameOnly: false`, in `WKContentWorld.page`. What a page sees, and nothing more:
- **Where:** only in secure contexts: `location.origin` is https, or http on `127.0.0.1`, `[::1]` or `localhost` (any port), and `isSecureContext` is true. (QA, #163) And only where `window.origin` equals `location.origin`: a document the site sandboxes (CSP `sandbox`, an iframe's `sandbox` attribute) has `window.origin` "null" although `location.origin` names the site, and about:blank / srcdoc frames are the reverse (`location.origin` "null"); none of them gets the shim.
  - **Frames:** a frame whose every ancestor (`location.ancestorOrigins`) has its own origin gets the top window's `Notification` (`Notification === top.Notification`); any other frame gets no shim and keeps WebKit's inert object. Requests and notifications therefore always come from the main frame.
- **`new Notification(title, options)`**: `TypeError` without a title, for a non-object `options` or a `dir` other than `auto` / `ltr` / `rtl`. Accepted options, all readable back: `body`, `tag`, `icon`, `silent`, `data`, `dir`, `lang`, `requireInteraction`. Title cut to 256 UTF-16 units and body to 2048 (ending in "…", never splitting a surrogate pair); tag over 128 is an `error`. It is an `EventTarget` with `onclick` / `onshow` / `onclose` / `onerror` and `close()`. Not granted (or refused natively): `error` fires. Shown: `show` fires.
- **`Notification.permission`**: "default" / "granted" / "denied", synchronous, from a value baked into the shim for the origin being loaded (#154), kept current over the `sync` channel.
- **`Notification.requestPermission([callback])`**: a Promise; the legacy callback runs too. Known answers come back at once. Without `navigator.userActivation.isActive` it answers "default" and asks nothing (Safari's rule; enforced natively too, #156).
- **Shape:** `Notification.length` is 1, `Object.prototype.toString.call(Notification.prototype)` is `[object Notification]`, the property on `window` is writable, configurable and non-enumerable like WebKit's. The shim's source doesn't contain "aere". `window.webkit` reads `undefined` in every frame the shim runs in (Safari pages have no `window.webkit`); WebKit's property can't be deleted, so `'webkit' in window` stays true (#153).
- **Channel:** each message is a `postMessage` to `aereNotifications`, answered through `WKScriptMessageHandlerWithReply`:
  - `{t: "sync", d: <document token>, p: <permission the page has>}` is held until something changes, then answered `{p, ev: [{type: "click" | "close", id}]}`; `null` tells the document to stop (another document of the tab took over, or the tab went away). One per document, re-sent on `pageshow` from the back/forward cache (QA, #164: even though the cached page's last listen never settled; listens carry a generation and only the newest one re-listens); more than 50 answers a second stops the loop. (QA, #162) A document only gets the click / close events of its own origin.
  - `{t: "request"}` → "granted" / "denied" / "default".
  - `{t: "show", title, body, tag, silent, dir, lang, requireInteraction}` → `{id}` or `{error}`.
  - `{t: "close", id}` → true / false.

### The baked permission (`WebKitTab.prepareNotificationShim`)

An inline `<head>` script reads `Notification.permission` before any message could be answered. In `decidePolicyFor navigationResponse` (main frame) the tab asks `NotificationManager.bake(for:url:)` for the response's origin (nil when undecided, "granted" / "denied" otherwise) and, when it differs from the bake already installed, rebuilds its user scripts (`WebContentConfigurator.rebuildUserScripts(of:)`; Boosts are re-added). The shim uses the bake only when `location.origin` equals it. Incognito tabs get `{o: "*", p: "denied"}` once, at configuration. (QA, #161) A popup's web view shares its opener's `WKUserContentController`, so the bake belongs to the controller: a popup starts with its opener's bake, and a rebuild sets the new bake on every open tab using that controller.

### Native validation (`Features/Notifications/NotificationManager.swift`)

`NotificationManager` (`@MainActor`, one per engine, `engine.notifications` / `workspace.notifications`) treats every message as untrusted:
- **Origin:** from `WKScriptMessage.frameInfo.securityOrigin` (`PasswordPolicy.origin(scheme:host:port:)`), never from the message. Messages from any frame but the main frame, from an opaque origin or from an insecure origin are refused (`refused frame …` / `refused insecure …`): request → "denied", show → `{error}`, close → false, sync → null.
- **Shape (`NotificationPolicy.parse`):** a dictionary of at most 16 keys with a string `t`; `show` takes only the eight known keys; title ≤ 256, body ≤ 2048, tag ≤ 128, lang ≤ 35 UTF-16 units; `dir` one of "", auto, ltr, rtl; `silent` / `requireInteraction` must be real booleans (`CFBoolean`, not `1`); `close` needs a UUID; `sync` a token of 1–64 characters `[A-Za-z0-9-]` and a valid permission. Anything else is `refused malformed`, answered `nil`. Titles are made one line; control characters and bidi overrides are removed from both (line breaks kept in the body); an empty tag is no tag.
- **Gesture:** a request is only prompted if `AereWebView` saw a real `mouseDown` / `rightMouseDown` / `keyDown` in the last 5 s (`hasRecentUserActivation(within:)`); otherwise "default", no prompt (`refused no-gesture`). (QA, #160) The time is cleared when a new main-frame document commits (`forgetUserInput()`), so a click on a link isn't a gesture for the page it opens, and Esc doesn't count.
- **One prompt per tab:** further requests while a prompt is up wait for its answer (at most 8, then "default"). A known answer ("granted" / "denied") is returned without asking: no request after Don't Allow.
- **Rates:** at most 20 notifications per profile + origin per rolling minute (the rest get `error`, `refused rate`), and at most 200 messages per tab per second (the rest are answered `nil` unread, `refused flood`).
- **Show:** only when granted. A tag replaces the shown notification of the same profile, origin and tag (removed from Notification Center; its page gets `close`). Ids are native UUIDs.
- **Close:** only the tab and origin that showed it.
- **Log:** `events` holds what happened ("prompt <origin>", "delivered <origin> tag news", "refused rate <origin>", …), never titles or bodies.

### Permission and the prompt

- `permission(for:origin:)`: incognito or insecure → denied; a remembered answer; otherwise "default", or "denied" when the Settings switch is off (explicit Allows keep working with the switch off).
- The prompt is per-tab state (`TabPrompt.Kind.notificationPermission`), shown by `TabPaneView` as a `TabNoticeView` (`aere.notificationPrompt`, message `aere.notificationPromptMessage`, `aere.notificationAllowButton`, `aere.notificationDenyButton`) with `guardsAnswers` (#155): no Return / Esc key equivalents, never first responder, presses in the first 0.5 s ignored (`TabNoticeView.answerDelay`, `ignoredEarlyPresses`).
- Only a press is remembered (`Workspace.setPermissionDecision(_:for: .notifications, …)`, which also sets `notificationsDecidedAt`). A prompt that goes because of a navigation or because the tab closed stores nothing (`unanswered <origin>`); the page gets "default".
- Any change (prompt, card, clearing) goes through `NotificationManager.permissionDidChange`: every open document of that profile and origin gets the new permission over `sync`, and the first Allow asks macOS for authorization (`requestAuthorizationIfNeeded`, once per launch).

### Delivery (`Features/Notifications/NotificationSink.swift`)

- `NotificationSink` (`@MainActor` protocol): `deliver`, `remove`, `requestAuthorizationIfNeeded`, `onActivate`.
- `SystemNotificationSink.shared` (the app): `UNUserNotificationCenter` with itself as delegate (set at launch, so a click that launches Aere arrives). Content: title, subtitle = the site (`PasswordPolicy.displayHost`, so a page can't pose as another app), body, `.default` sound unless `silent`, `threadIdentifier` = origin. Identifier `aere.notification.<profile>.<tab>.<id>`; `userInfo` carries id, profile, tab, origin and tag. Banners show while Aere is in front (`willPresent` → banner, list, sound). Only the default action (a click) activates.
- `RecordingNotificationSink` (XCTest host, `--ui-testing`): `deliveries`, `current`, `removals`, `authorizationRequests`; `click(_ id:)` and `click(userInfo:)` take the path a Notification Center click takes.
- **Click** (`NotificationManager.activate(userInfo:)`): `userInfo` must parse with a secure origin (else `refused click`). If the tab is open it is revealed (`AereAppController.revealTab` → `BrowserWindowController.reveal(itemID:)`, switching Space if needed) and `click` is queued for its page. A sidebar tab without a page (hibernated, earlier launch) is selected, which loads it; no `click` event. A tab that is gone, or a Peek / Little Arc tab (no sidebar item), opens `<origin>/` in a new tab of a window on that profile (`AereAppController.openTab(_:profileID:)`). Aere comes forward only outside tests.
- **Removal:** `close()` from the page, tag replacement, closing the tab (`tabDidClose`; quitting closes every tab, so notifications don't outlive the app) and deleting the profile (`profileWasDeleted`) remove them from Notification Center. A click removes it from `delivered` (macOS removes a clicked notification itself).

### Site settings card and Settings

- The site settings card (`SitePermissionsCard`, secure origins, not incognito) has a Notifications row: `aere.sitePermissionValue.notifications` reads Ask / Allowed / Blocked / "Blocked (Settings)", `aere.sitePermissionChange.notifications` is Allow or Block, and `aere.sitePermissionRevoke.notifications` (Reset, left of it, only when decided) forgets the answer. `SitePermissionsCard.Row` gained an optional secondary button (`secondaryTitle` / `secondaryIdentifier`, key `<key>.reset`). The camera / microphone / location loop skips `.notifications`.
- Settings: `aere.settings.notificationRequestsToggle` "Allow websites to ask to send notifications" (`AereSettings.allowsNotificationRequests`). The pane grew to 438 pt. Changing it pushes the new permission to open pages.

### Clearing

- **Clear Browsing Data** with "Cookies and site data" clears the answers given in the range (`Workspace.clearNotificationDecisions(profileID:since:)`, by `notifications_at`); history or cache alone keep them.
- **Forget This Site** clears the answers of every origin of the site and its subdomains, any scheme or port (`Workspace.forgetSite`, with every other answer).
- **Deleting a profile** drops its in-memory site settings (rows go with the store's profile cascade) and its shown notifications.
- (#157) `WebKitTabEngine.clearWebsiteData` now clamps `since` to now: WebKit aborts the process for a future `modifiedSince` on a persistent data store.

### Entry points

- Pages: `Notification.requestPermission()`, `new Notification(…)`.
- Site settings card (address pill lock, "Site Settings…"): Notifications row.
- Settings ▸ "Allow websites to ask to send notifications".
- No Command Bar command, menu item or shortcut.

### Tests (`Aere BrowserE2ETests/Smoke/NotificationsSmokeE2ETests.swift`, 10; `SettingsAuditE2ETests`, +1)

Fixture pages `/m12e/page` (an `#ask` button, a `notify(key, title, options)` helper logging every event, `window.early` from an inline `<head>` script, `?frame=same|cross`), `/m12e/inner` and `/m12e/plain` on 127.0.0.1 and localhost (two origins, two sites, both secure). Requests are made by real clicks (`clickElement`).
- `testAllowShowsNotificationsReplacesByTagClosesAndClicksBackToTheTab`: page surface (shape, no `window.webkit`, no "aere" in the source), prompt title and guards (no key equivalents, an immediate press ignored), Allow → promise and legacy callback "granted", stored; a notification with the right title, body, origin, profile, tab, tag, silent, identifier and readable options; tag replacement (old one removed, gets `close`); `close()`; a click selects the tab and fires `click` and `onclick`; no titles in the log; closing the tab removes its notifications; a click after that reopens the origin; a click naming an insecure origin is refused.
- `testDontAllowIsRememberedAndAnUnansweredPromptIsNot`: Don't Allow → "denied", no second prompt, `error`, nothing shown, still denied from the first script after a reload; a prompt closed with the tab or by a navigation stores nothing, and the next page asks again.
- `testRequestsNeedAGestureAndShareOnePromptPerTab`: no gesture → "default" (from the page and forged to the manager); two requests in one click share one prompt and both get "granted".
- `testForgedOversizedAndMalformedMessagesAreIgnored`: 22 forged messages (wrong types, lengths, keys, kinds, ids, tokens, non-main frame, insecure and opaque origins) show nothing; a well-formed forged one is cleaned (one line, no bidi override or control characters); the shim cuts title and body without splitting an emoji; 25 in a burst → 18 shown, 7 `error` (20 a minute); a 260-message flood is cut off.
- `testFramesAndInsecurePagesGetNoNotifications`: a cross-origin iframe of an allowed origin gets WebKit's inert object ("denied", `error`, no prompt); a same-origin iframe gets the top's object; `data:` and `about:blank` have no shim; policy checks for origins and URLs.
- `testSiteSettingsCardShowsChangesAndResetsTheAnswer` (Light and Dark): Ask → Allow → Block → Reset, each read by the open page; Reset left of Block; snapshots `m12e-site-settings-{light,dark}.png` and `m12e-prompt-{light,dark}.png`.
- `testSettingsSwitchOffDeniesRequestsWithoutAsking`: off → open undecided page reads "denied", request denied without a prompt or a stored answer, an allowed site keeps showing; on → "default".
- `testIncognitoDeniesEverythingAndStoresNothing`: "denied" from the first script, no prompt, `error`, nothing shown, the incognito workspace stores nothing, no row in the store.
- `testAnswersPersistAcrossRelaunchAndAVersion11StoreMigrates`: a v11 file (columns dropped, `user_version` 11) opens as v12 with its camera answer kept; answers survive a relaunch; `window.early` is "granted" / "denied" from the first script, also after a cross-site navigation in the same tab.
- `testClearBrowsingDataForgetThisSiteAndProfileDeleteClearAnswers`: history + cache keep answers; a range starting after the answers (even in the future, #157) keeps them; the last hour with site data clears them and the open page reads "default"; Forget This Site clears 127.0.0.1 and not localhost; deleting a profile removes its answers (store rows too) and its notifications.
- `SettingsAuditE2ETests.testNotificationRequestsSwitchDeniesAskingAndPersists`: the real toggle, its effect on an open page and a real click, a relaunch, and back on.

The class passed three runs in a row; `~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/` was empty after each.

Full suite after 12e: 311 tests, 284 passed, 25 skipped (the opt-in real-site and video tests), 2 failed: `TranslationSmokeE2ETests.testDynamicContent` ("A page adding text every 20 ms still gets all of it") and `AdversarialPasswordsE2ETests.testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled` ("The card goes when its field scrolls"). Both fail the same way with every 12e change stashed (HEAD `d923399`) on the same Mac, and with the shim switched off, so they are not caused by 12e; they need their own look.

### QA findings (`Aere BrowserE2ETests/Suite/AdversarialNotificationsE2ETests.swift`, 10 tests)

A hostile page can't reach the handler (the shim hides `window.webkit` in every frame it runs in, and there is no accessor to call on another window), but it can lie to the shim. The tests therefore fake `navigator.userActivation`, hook `Promise.prototype.then` and forge messages straight to `NotificationManager.handle`, and press for real: page clicks with `clickElement` (`clickDirectly`), prompt buttons with `driver.clickInWindow` (`window.sendEvent`), keys with `driver.pressKey`. Fixture routes `/qa12e/page` (`#ask`, `#askdown` asking on mousedown, `#askalert`, a `#go` link and an `#open` popup to the other origin, `fakeActivation()`, `?auto=1`, `?spy=1`), `/qa12e/slow` (2.5 s), `/qa12e/sandboxed` (CSP sandbox), `/qa12e/frames` (srcdoc, sandboxed and about:blank frames), `/qa12e/inner`.
- `testGestureMustBeARealPressOnTheAskingDocument`: a click on the page hit-tests to the `AereWebView` itself (so the app's real events reach `mouseDown`); `el.click()`, a dispatched `MouseEvent` and a faked activation ask nothing; a press in another tab, a sidebar row click and typing in the Command Bar don't count; a press 5.3 s ago doesn't count; a real click on a link to the other origin whose page lies and asks at once gets "default" with no prompt (#160); Esc doesn't count, a real letter key does.
- `testPromptIgnoresEarlyClicksAndKeysNeverTakesFocusAndNeverReturnsAfterDontAllow`: the page asks on mousedown; a real click on Allow at once is ignored (`ignoredEarlyPresses`); Return, keypad Enter, Space and Esc answer nothing; the web view stays first responder; a real click on Don't Allow after the delay is stored; 31 more requests after a real click all read "denied" with no prompt.
- `testRequestFloodsMakeOnePromptPerTabAndABackgroundPromptWaitsForItsTab`: 20 requests from one click make one prompt; 12 read "default" at once, 8 wait and get "granted". A second tab's prompt is its own; going back shows the first tab's prompt only, rebuilt, ignoring a press again; the second tab's question stays open.
- `testAnAnswerOnlyEverGoesToTheOriginThatAsked`: `pushState` keeps the prompt; Allow pressed while a navigation to localhost is still loading grants 127.0.0.1 only, and the localhost page reads "default"; a committed navigation removes the prompt and its stale button stores nothing; an `alert()` replacing the prompt leaves it unanswered ("default", nothing stored).
- `testPayloadsAtAndPastEveryLimitAndIdsOfOtherTabs`: 17 more refused payloads (NSNull title / kind / id, arrays and dictionaries, `0` / `1` as booleans, "LTR", lang 36, a 257-unit title ending in an emoji, body 2049, tag 129, bad sync tokens); exactly at every limit is shown with the emoji whole; U+2028 / U+2029 / NEL / tab / CRLF / RLM / NUL in a title become one line (`A B C D E FG H`), the body keeps only `\n`; another tab's or origin's id can't be closed, a click goes only to the tab that showed it; a 300-notification flood settles with ≤ 20 shown; titles and bodies appear in no view's accessibility label, value, title, tooltip or text, nor in the manager's log.
- `testEventsNeverReachAnotherOriginsDocumentAndTheBackForwardCachePageGetsItsClick`: a localhost page in the tab that showed a 127.0.0.1 notification never sees its id (#162); Back restores the 127.0.0.1 page from the back-forward cache, it listens again and gets its `click` (#164); a click on a hibernated tab's notification selects and wakes it.
- `testAPopupNeverLeavesItsOpenerWithAnotherSitesBakedPermission`: the popup and its opener share one user content controller; after the popup loads a blocked site, the reloaded opener still reads "granted" from its first script (#161).
- `testOpaqueOriginsAndFramesNeverActAsTheSite`: a CSP-sandboxed page of an allowed origin reads WebKit's inert object, not "granted", and shows nothing (#163); srcdoc, sandboxed and about:blank frames have no `window.webkit` and no accessor leading back to it; a sandboxed frame's request is "denied"; an insecure page (`http://127.0.0.2`, outside the 127.0.0.1 / ::1 / localhost list, loaded from a string so nothing is fetched) has no shim even with a stored Allow, and a forged request from it is "denied".
- `testAnswersStayInTheirProfileReachOpenPagesAndSurviveARelaunch`: a second profile's page of the same origin reads "default", asks for itself, and isn't told about the first profile's changes (nor the reverse); an incognito tab forged past the shim is "denied" and shows nothing even after a real press; Allow then Block in the site settings card reach the open page; Block, another site's Allow, the second profile's answer and the Settings switch (off) survive a relaunch; after the relaunch the blocked site reads "denied" and the allowed one "granted" from the first script; Reset and Forget This Site reach open pages and persist.
- `testPeekAndLittleArcNotificationsAndForgedClicksOpenOnlyTheOriginsRoot`: a Peek page's notification click opens the origin's root in a new tab; closing Peek and closing Little Arc remove their notifications; 9 forged click origins (path, query, user info, fragment, upper-case scheme, javascript:, data:, insecure http, a space) are refused and open nothing (#165).

Bugs found and fixed:
- **#160 A click on one page let the next page ask** (and Esc counted as a gesture). `AereWebView.swift` (`forgetUserInput`, `keyDown`), `WebKitTab.swift` (`didCommit`).
- **#161 A popup left its opener with another site's baked permission.** `WebKitTab.swift` (`prepareNotificationShim`), `WebKitTabEngine.swift` (`makeRelatedTab`).
- **#162 A page's click / close events reached another origin's document in the same tab** (and were lost for the page they belonged to). `NotificationManager.swift` (`QueuedEvent`, `queue`, `answerWatcher`, `sync`).
- **#163 A CSP-sandboxed page read its site's "granted".** `NotificationPageScript.swift` (`window.origin` check).
- **#164 A page back from the back-forward cache stopped listening.** `NotificationPageScript.swift` (`listen` generations, `pageshow`).
- **#165 A click's `userInfo` origin wasn't checked to be canonical** (hardening). `NotificationSink.swift` (`DeliveredNotification.init?(userInfo:)`).

Checked and holding (no change): the handler can't be reached from any frame; cross-origin, srcdoc and sandboxed frames can't ask or show; incognito is denied even when forged; one prompt per tab, ≤ 8 waiting; no prompt ever after Don't Allow; no Return / Esc answers, no focus taken, presses in the first 0.5 s ignored (also when a background tab's prompt is shown again); the answer goes to the origin that asked; payload limits and cleaning; rate and flood limits; ids of other tabs and origins; profile isolation; persistence of answers and the switch; Peek, Little Arc and tab close remove notifications; no titles or bodies in views or logs.

The QA class passed three runs in a row (10 of 10, about 25 s each) and `NotificationsSmokeE2ETests` passed once (10 of 10); the WebKit data-store folder was empty after each.

Full suite after the 12e QA (2026-12-03): 321 tests, 295 passed, 25 skipped (the opt-in real-site and video tests), 1 failed: `BrowserShellSmokeE2ETests.testCommandBarOpensURLInNewTabAndNavigationControlsWork` read the sidebar row's label ("127.0.0.1") in the same turn the tab's title became "Page A". That is a timing race in the test, not 12e (the row updates on its observation loop's next turn; see #165). The class passed 4 runs alone, and the test now waits for the label. The two failures listed after 12e (`TranslationSmokeE2ETests.testDynamicContent`, `AdversarialPasswordsE2ETests.testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled`) passed in this run. The WebKit data-store folder was empty afterwards.

### Not done / limits

- **The real Notification Center path is untested.** No test creates `SystemNotificationSink`, so `requestAuthorization`, `add`, `removeDeliveredNotifications`, the delegate, a real click (also one that launches Aere), the sound and what macOS does when the user has turned Aere's notifications off all need a manual check on a real Mac. If macOS authorization is denied, sites still read "granted" (as in Safari, the site's permission and the app's are separate) and nothing appears.
- **No Push API, no service workers:** WKWebView has neither, so a site can't notify when it isn't open in a tab (`ServiceWorkerRegistration.showNotification`, `PushManager` aren't there). Most "web push" sites therefore can't use this.
- **Not shown:** `icon`, `image`, `badge`, `actions`, `vibrate`, `renotify`, `timestamp`; `requireInteraction` (macOS decides the banner style); `dir` and `lang` are only read back. Notifications from `data:` / `blob:` pages, insecure http and cross-origin iframes are impossible (WebKit's inert object).
- **Per tab:** notifications belong to the tab that showed them; closing it (or quitting) removes them. A page's `close` / `click` events reach a document of the notification's origin in that tab; while the tab shows another origin they wait (at most 32 per tab) and go to the page if it comes back from the back-forward cache, otherwise they are dropped with the next document of that origin that doesn't know the id.
- **The shim can be lied to:** a page can fake `navigator.userActivation`, replace `Promise.prototype.then` (and so read the shim's replies) or replace `window.Notification`. Only the page itself is affected: every rule is enforced natively (QA, #160, #162).
- **Clicks without the tab:** Peek and Little Arc tabs, and any tab that has gone, reopen the origin's root in a new tab rather than the exact page; a click on a hibernated tab selects it (it loads) without a `click` event.
- **Settings switch off** keeps sites already allowed; there is no "block all" beyond Block per site.
- **Permissions are per origin** (scheme + host + port), as in Safari; Forget This Site clears by site.
- **Same-origin iframes** must have every ancestor on the same origin; a frame nested inside a cross-origin frame gets nothing.
- **Left after QA (not tested or not changed):**
  - Any real press on a page's own document (even on blank space) lets that page ask within 5 s, whatever its handlers say: the page can fake `navigator.userActivation`, so the native 5 s window is the rule. WebKit's own transient activation is about as long.
  - A request sent by a document just before a cross-origin navigation commits could reach native code after the commit and show "<old origin> wants…" over the new page; the answer still goes to the old origin. Too narrow to time in a test.
  - The shim's listen loop stops after 50 answers within a second; only the page's own messages can drive it that fast, so it was not attacked.
  - A click from Notification Center that launches Aere, and what a real click does in a background Space of another window, need the manual check with `SystemNotificationSink`.

## 12f Address autofill

Aere offers to save the address a user types into a checkout or sign-up form. It then suggests the saved addresses under the next address field the user focuses, and fills the form only after the user picks one. Addresses are managed in an Addresses card (Tools ▸ Addresses…, Command Bar "Addresses"). Settings has "Offer to save and fill addresses" (on by default).

The owner's decision (2026-12-03) limits this to **addresses only**:
- What is saved: name, organisation (optional), street lines, city, state / region, postal code, country, phone and e-mail.
- **No credit cards and no card fields, ever.** Card fields are recognised only so that they are never touched (see "Classification").
- Passkeys are not part of 12f.
- Everything runs in the isolated `"aere"` world. The M12e notification shim stays the only page-world script and was not widened.

Schema v13 adds the `addresses` table:

```sql
CREATE TABLE addresses (id TEXT PRIMARY KEY,
  profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  name, organization, street, city, region, postal_code, country, phone, email TEXT NOT NULL DEFAULT '',
  created_at REAL NOT NULL, modified_at REAL NOT NULL, last_used_at REAL);
CREATE INDEX addresses_by_profile ON addresses(profile_id);
```

- `street` holds up to three lines separated by `\n`.
- `country` holds an ISO 3166 code when the text is a recognised country (`"United Kingdom"`, `"UK"`, `"gb"` → `GB`); otherwise the text is kept as typed.
- The app adds one `AereSettings` key, `aere.addresses.offer` (absent = on).
- Addresses never go to the Keychain: they are not secrets, and every browser keeps them in its profile database.

### Files

| File | What it holds |
|---|---|
| `Features/Addresses/AddressModel.swift` | `AddressFieldKind`, `SavedAddress` (redacted `description` / `debugDescription` / `customMirror`), `AddressPart`, `AddressPolicy` (limits, cleaning, building from a submission, matching, merging, fill values), `AddressRegions` (countries from `Locale.Region.isoRegions`, US states + DC + PR, Canadian provinces and territories) |
| `Features/Addresses/AddressPageScript.swift` | The detection / submit / fill script, spliced into `AerePageScript` (aere world, main frame only) |
| `Features/Addresses/AddressManager.swift` | `AddressSaveOffer` (redacted), `AddressSuggestions`, `AddressManager` (memory mirror per profile, store writes, offers, suggestions, fill) |
| `Features/Addresses/AddressViews.swift` | `AddressSuggestionsLayer` / `AddressSuggestionsCard` / `AddressSuggestionRowView`, `AddressesCard` (list + editor), `AddressRowView` |
| `Persistence/AereStore.swift` | Migration v13; `readAddresses`, `upsertAddress`, `deleteAddress`, `storedAddresses()` (tests) |

The manager is created by `AereAppController.makeWorkspace` from `WorkspaceSnapshot.addresses`. The app holds it as `AereAppController.addresses`; the engine and the `Workspace` hold it weakly. `Workspace.deleteProfile` calls `profileWasDeleted` (the store's foreign key cascades the rows).

### Classification (`AddressPageScript`, in order)

Only `<input type=text|email|tel>`, `<textarea>` and single `<select>` elements are considered: no `search`, `password`, `number` or hidden inputs, and no multi-selects.
1. **`autocomplete` tokens (WHATWG):**
   - Grammar: an optional `section-*`, optional `shipping` / `billing`, an optional `home` / `work` / `mobile` / `fax` / `pager`, then the field name.
   - Field names: `name`, `given-name`, `additional-name`, `family-name`, `organization`, `street-address`, `address-line1…3`, `address-level2` (city), `address-level1` (region), `postal-code`, `country`, `country-name`, `tel` (+ `tel-national`), `email`.
   - **Any `cc-*` token makes the field a card field**, which is never classified as an address part, filled or read on submit.
   - Known non-address tokens (`username`, `current-password`, `one-time-code`, `bday`, `tel-extension`, …) make the field "not an address".
   - An unknown token falls through to the heuristics.
2. **Card text:** the field's describing text (below) matching `card`, `cardholder`, `cc num` / `cc exp` / `cvv` / `cvc` / `csc`, `credit`, `debit`, `security code`, `expir…`, `exp month/year/date`, `mm yy`, `iban`, `routing`, `account number`, `sort code` or `bsb` makes it a card field, even when its token says otherwise.
3. **Heuristics (English only):**
   - The describing text is `name`, `id`, `aria-label`, `placeholder`, `title`, the `<label>`s' text and up to four `aria-labelledby` targets. camelCase is split, the text is lower-cased, and punctuation becomes spaces.
   - `user name`, `login`, `password`, `search`, `query`, `captcha`, `coupon` / `promo` / `voucher` / `discount`, `otp` / `one time` / `verification`, `subject` / `message` / `comment` and `quantity` / `qty` mean "not an address".
   - Otherwise the first match wins, in this order: e-mail; phone (`phone`, `tel`, `mobile`, `cell`); organisation (`company`, `organisation`, `business`, `employer`, `org`); postal code (`zip`, `postal`, `post code`, `pin code`); country; city (`city`, `town`, `suburb`, `locality`); region (`state`, `province`, `region`, `county`, `prefecture`); line 2 (`address 2`, `apt`, `apartment`, `suite`, `unit`, `flat`, `building`, `floor`); line 3; line 1 (`address 1`, `street`, `address`, `addr`); given / family / middle name; name (`name`, `full name`, `recipient`, `addressee`).
   - `type=email` / `type=tel` decide when the text says nothing.
   - On a `<textarea>`, line 1 becomes the whole street. A text `country` field gets the country's name; a `<select>` gets its code or name.
   - `ship` / `shipping` / `delivery` in the text puts the field in the shipping address, and `bill` / `billing` / `invoice` / `payment` in the billing address.
4. **Groups:**
   - The fields of one scope are grouped by section (`section-*` + shipping / billing). A field with no mode takes the last mode seen in its `section-*`; for example, an e-mail after the shipping fields belongs to the shipping address (#167).
   - A kind seen twice in a group starts the next group (two unlabelled addresses one after the other). E-mail and phone are exempt, because "phone" and "mobile" can both appear in one address.
   - The scope is the field's `<form>`. A formless field uses the nearest ancestor with ≥ 3 classified fields, else the body. At most 300 fields are classified.
   - **A scope with a visible password field has no address fields** (passwords own it, M12c).
   - A field classified only by heuristics counts only in a group of ≥ 3 address fields; a field with an explicit token always counts. A lone "Name" field (a comment form, a newsletter box) never offers addresses.

### Suggestions

- **When:** an editable address field gets focus (`focusin`; also a click on the already focused field) and is **on screen**, meaning it passes the same visibility test as M12c:
  - ≥ 4 × 4 px, `checkVisibility` with opacity and visibility, not clipped by `clip-path` / `clip`, and inside every `overflow` ancestor;
  - (QA, #172) opacity multiplied up the tree, `filter: opacity()` included, ≥ 0.1; readable text (font size ≥ 4 px, text-fill colour alpha ≥ 0.1); an ancestor's `clip-path` (inset, circle / ellipse of radius 0, polygon by its bounding box) or `clip: rect()` (absolute / fixed) leaves ≥ 4 × 4 px of the field;
  - inside the viewport.
- The script posts `addressFieldFocused {field, rect, seq, doc}`. `doc` is a random id the script makes once per document (`crypto.getRandomValues`, ≤ 64 characters, required by `WebKitTab`); it ties the card to the document it was made for (#174). The native side (`AddressManager.tab(_:didFocusAddressField:…)`) checks four things:
  - the setting is on and the tab is not incognito;
  - the frame's origin is http(s) and equals the tab's URL origin;
  - the page has keyboard focus (`PasswordManager.pageHasKeyboardFocus`: key window, first responder inside the web view, the web view on screen; #133, #134);
  - at least one saved address has a value for that field kind.
- **The card** (`aere.addressSuggestions`, in `aere.addressSuggestionsLayer` over the page card) shows up to 6 rows, `aere.addressSuggestion.<n>`:
  - each row is the name in bold, with "first street line, city" (or the postal code) under it and a pin glyph;
  - the order is most recently used (or changed) first;
  - the card sits under the field (above it when there's no room) and follows `addressFieldMoved` on scroll and resize; it hides when the field leaves the screen.
- **Choosing:**
  - A click on a row, or ↓ / ↑ then Return.
  - Esc, a click elsewhere, blur, a navigation, losing focus and closing the tab dismiss the card.
  - **Pointer clicks in the card's first 0.5 s are ignored** (`AddressSuggestionsLayer.ignoredEarlyClicks`, the M12c clickjacking guard, #132). Keys are not delayed, because a page can't send real key events.
  - (QA, #174) When a page refocuses within one turn, the pane reuses the layer through `update()`; the layer restarts its 0.5 s guard (and re-shows the card) whenever its addresses, document or focus sequence changed.
  - (QA, #174) The layer's `onChoose` passes the `AddressSuggestions` it showed. `WebKitTab.chooseAddressSuggestion(_:from:)` refuses unless the tab's current suggestions are the same focus (`isSameFocus`: origin, document id, focus sequence) and still hold that address.
- **Before the fill:** the native side re-checks the setting, incognito, the profile and the origin (the origin of the card chosen from, not the tab's current one). It then calls `window.__aereAddresses.fill(values, origin, seq, doc)` in the aere world through `callAsyncJavaScript` (values as arguments, never source text). **No address value reaches the page before a choice.** The script receives values only in `fill`, and the suggestion card shows them only natively.
- **Passwords win:** if a field gets both a password and an address card, only the password card shows. The address save banner waits while a password save banner is up.
- **`autocomplete="off"` is ignored for suggestions** (Chrome and Safari do the same; sites use it widely on address forms), but **respected for the save prompt**.

### Filling (`window.__aereAddresses.fill`)

1. The origin passed in must equal `location.origin`, else `origin-mismatch`.
2. (QA, #174) `doc` must be this document's id, else `stale-document` (a reload or a navigation since the card showed). The field focused when the card showed must still be focused and connected, with the same focus sequence, else `stale-field`.
3. The anchor is that focused field (there is no fallback to `document.activeElement` or the last field reported). It must still be on screen, else `hidden-field`. There is no fill without a field the user is looking at.
4. Only the anchor's **group** is filled: the same form, section and shipping / billing mode. A billing section is never filled from a shipping choice, and card fields in the same form are never touched.
5. Each field in the group is filled only if it is editable (not disabled, not read-only) and **on the page**: it passes the visibility test, is within the page horizontally, and lies within the document vertically, so a field below the fold of a long form is still filled. Hidden, `display:none`, faint (opacity < 0.1, multiplied up the tree, `filter: opacity()` included), tiny (< 4 px), clipped (own or an ancestor's `clip-path` / `clip`), unreadable (transparent text, `font-size: 0`) and off-page (`left:-9999px`, fixed above the top, translated away) fields are never filled (#172). This is the anti-exfiltration rule from M12c.
6. **Text fields:**
   - filled only when empty, or when the field is the anchor and the saved value starts with what is in it (the user typed "Gra" and chose Grace Hopper); any other text, typed by the user or set by the page, is never replaced;
   - a whole-street field (`street-address`, or a `<textarea>` labelled address) gets every line: joined with ", " in an `<input>`, one per line in a `<textarea>`;
   - `maxLength` is respected.
7. **`<select>`:**
   - skipped if the user changed it by hand;
   - otherwise the first option whose value or text matches one of the candidates (case and accents folded) is chosen;
   - country candidates: the code, its English and local names and the stored text;
   - region candidates: the stored text and the code ↔ name of a US state or Canadian province (`CA` ↔ `California`, `ON` ↔ `Ontario`).
8. Values are set with the element's native `value` setter, then `input` and `change` events are dispatched (bubbling), so React / Vue forms see them.
9. The result is the comma-separated kinds filled, or `nothing` / `no-field` / `hidden-field` / `origin-mismatch` / `stale-document` / `stale-field` (none of these marks the address used). A successful fill marks the address used, which moves it to the top of the next suggestions (#169).

### The save prompt

- **When:**
  - On a form `submit` (captured, so the page's handler runs after it), the script reads the first group with a name (full or given / family), a street (or line 1) and a city or postal code.
  - It reads only fields that are visible **and on the page** (QA, #177: a field fixed above the top or translated off the page holds the page's text, not the user's), values ≤ 512 characters, and no card fields.
  - An uncancelled submit is sent at once. A cancelled one (the page submits with `fetch`) is watched for 10 s and sent if the form disappears or the URL changes. A `pagehide` within 3 s also sends it. Repeats within 5 s are dropped.
- **Opt-out:** `autocomplete="off"` on the `<form>`, or on every field of the group, sends `{optOut: true}` with no values.
- **Native checks (`AddressManager.tab(_:didSubmitAddress:…)`):**
  - the setting is on, the tab is not incognito, the origin is http(s);
  - the kinds are known, there are ≤ 40 fields, and every value is cleaned (`AddressPolicy.cleanLine`: control and bidi override characters removed, whitespace collapsed, ≤ 200 characters; e-mail ≤ 254; ≤ 3 street lines, extra lines joined into the third);
  - plain **http is allowed** (unlike passwords): an address is not a secret, and many small shops still serve checkout over http;
  - (QA, #175) **no card numbers in values:** `AddressPolicy.containsCardNumber` finds a run of 13–19 ASCII digits (single spaces or dashes allowed between them) that passes the Luhn check; in a phone value only runs of 16+ digits count, so 13–15-digit international numbers are kept. Such a value is dropped from the submission, and `AddressManager.save` refuses any address still holding one ("refused card number"), whoever calls it.
- **Match and merge:**
  - The same folded name and the same folded first street line (case, accents and punctuation ignored) means the same address.
  - If the submission adds or changes a part, the prompt is **Update** (`aere.addressSaveButton` titled "Update"). The non-empty submitted parts are written over the saved ones; an empty submitted part never erases a saved one.
  - If nothing changed, there is no prompt; the address is only marked used ("already saved").
  - Otherwise the prompt is **Save**.
- **The banner:** `aere.addressSavePrompt`, a `TabNoticeView` banner owned by the tab's state, so it survives the post-submit navigation.
  - Title: "Save this address?" / "Update this address?".
  - Message (`aere.addressSaveMessage`): "Name — street, city. Aere can fill it into forms for you. It stays on this Mac, in this profile."
  - Buttons: Save / Update (`aere.addressSaveButton`) and Not Now (`aere.addressNotNowButton`).
  - Nothing is stored until Save.
  - (QA, #176) The banner guards its answers (`guardsAnswers`, `TabNoticeView.answerDelay` 0.5 s): a page can replace the offer by submitting again, so presses in the first half second after the banner (re)appears are ignored.

### The Addresses card (`aere.addressesCard`, overlay `aere.addressesOverlay`)

- **Opening it:** Tools ▸ Addresses… or the Command Bar's "Addresses" (keywords "addresses", "saved addresses", "address book", "shipping address", "billing address", "autofill", "edit addresses"). It is not one of `pageCommands`, so incognito windows don't offer it. An incognito request is refused with a beep (`refusedAddressRequests`).
- **List:**
  - Rows `aere.addressRow.<n>` show the name (or organisation), with "street, city, country" under it.
  - Each row has an edit button (pen, `aere.addressEdit.<n>`) and a delete button (`aere.addressDelete.<n>`). Deleting is instant, with the 8 s Undo toast; right-click has Edit… and Delete.
  - Below the list: Add Address (`aere.addressAddButton`), the empty label `aere.addressesEmptyLabel`, and the status `aere.addressesStatus`, which sits on the buttons' row.
- **Editor** (`aere.addressEditor`, titled `aere.addressEditorTitle` "New address" / "Edit address"):
  - Fields in a two-column grid: `aere.addressField.{name, organization, line1, line2, city, region, postalCode, country, phone, email}`.
  - Save (`aere.addressEditorSave`) and Cancel (`aere.addressEditorCancel`). Return in a field saves; Esc goes back to the list, and a second Esc closes the card.
  - Validation: an empty address gives "Fill in at least one field."; an e-mail without "@" or with a space gives "That email address doesn't look right."; (QA, #175) a card number in any field gives "That looks like a card number. Aere doesn't save cards." and keeps the editor open.
  - (QA, #173) Values over the limit are cut to it and then cleaned like any other (control, bidi override and isolate characters removed).
- The card is drawn in Scribble (title underline, ink outlines, checker shadow) and is checked in Light and Dark.

### Clearing and profiles

- Clear Browsing Data (any range, any boxes) and Forget This Site **don't touch addresses**, as in Safari and Chrome. They are deleted one by one in the card.
- Deleting a profile deletes its addresses, both the rows (`ON DELETE CASCADE`) and the memory mirror.
- Every profile sees only its own addresses: suggestions, the card and matching all filter by `profile_id`.
- Incognito never suggests, offers, saves or opens the card.

### Privacy

- Values never go to logs, accessibility values of the page, or descriptions.
  - `SavedAddress`, `AddressSaveOffer` and `AddressSuggestions` print `<redacted>` or counts (`dump` shows no values).
  - `AddressManager.events` records only outcomes ("offered save", "filled name,line1,…", "refused autocomplete-off").
- Aere's own cards necessarily show the values: the suggestion rows and the Addresses card.
- Aere never reads the macOS Contacts "Me" card.

### Tests (`Aere BrowserE2ETests/Smoke/AddressAutofillSmokeE2ETests.swift`, 10)

Fixture pages (`/m12f/checkout[?off=1]`, `/m12f/submit` → 303 → `/m12f/thanks`, `/m12f/heuristic`, `/m12f/sections`, `/m12f/hidden`, `/m12f/login`) come from the fixture server only, and every address is fake. Fields are focused with real clicks (`clickElement`), keys are real key events (`driver.pressKey` / `typeKeys` / `pressReturn`), and suggestion rows get real clicks through `window.sendEvent`.

| Test | Covers |
|---|---|
| `testSuggestionsFillOnlyAfterARealChoice` | card on focus (rows, order, ids), an early click ignored, nothing in the page's fields or HTML before a choice and `__aereAddresses` unreachable from the page; Esc dismisses, a click on the field brings it back; a real row click fills the group (state select by name → `CA`, country select by code, the formless-section e-mail) with input / change events and doesn't submit; ↓ ↓ Return completes the field the user started and keeps a field the user typed; the last used address comes first; a script-set select is filled; no value in `events` |
| `testHeuristicFormsAndNonAddressForms` | label / placeholder / name heuristics fill (selects by name, a text country field gets the name); a sign-in form and a lone "Name" box offer nothing |
| `testSectionsFillSeparatelyAndCardFieldsAreNeverTouched` | shipping and billing `section-*` groups filled separately; `cc-*` and card-labelled fields never filled and never offered suggestions; a submit with fake card data offers only the shipping address, redacted in `description` / `dump` |
| `testHiddenOffscreenTinyAndReadOnlyFieldsAreNeverFilled` | `left:-9999px`, zero opacity, 2 px, inside a zero-height `overflow:hidden` box, `clip-path`, `visibility:hidden`, read-only and disabled fields stay empty; a field below the fold is filled; a field the page hides after the card opened gives `hidden-field` and fills nothing |
| `testSavePromptAfterSubmitThenUpdateAndOptOut` | Save after a submit across a 303, stored; resubmit unchanged gives no prompt; a changed city gives Update; `autocomplete="off"` gives no prompt; Clear Browsing Data (all, every box) keeps addresses; relaunch keeps them |
| `testIncognitoRefusesAndTheSettingsSwitchPersists` | incognito: no card, no prompt, card refused; the Settings switch off gives no card and no prompt, survives a relaunch, and back on works |
| `testAddressesCardAddsEditsDeletesAndProfilesKeepTheirOwn` | add (country code saved), validation, Esc, edit, delete arm-twice, a second profile sees none, deleting the profile deletes its rows |
| `testSuggestionsBannerAndCardInLightAndDark` | layout checks and snapshots `m12f-suggestions-{light,dark}`, `m12f-save-prompt-{light,dark}`, `m12f-addresses-card-{light,dark}`, `m12f-address-editor-{light,dark}` (long names truncate; text stops before the buttons; the card fits the window) |
| `testAVersion12StoreMigratesAndAddressesSurviveARelaunch` | a v12 file (no `addresses` table) opens as v13 with its site settings kept, takes an address, `user_version` 13, the address survives a relaunch |
| `testValueRulesMatchingAndSchema` | cleaning (controls, bidi, length), building from a submission, matching and merging, name split, fill values (country / region candidates), redaction, Tools menu entry, schema v13 |

Changes to older tests:
- (QA) `AddressAutofillSmokeE2ETests.pressBanner` is now `async` and waits `TabNoticeView.answerDelay + 0.05` s before pressing, because the banner now guards its answers (#176).
- `NotificationsSmokeE2ETests` (the v11 fixture) and `AdversarialPasswordsE2ETests` (the v10 fixture) also drop `addresses`, because a downgraded file that still had the table would make migration v13 fail (#170).
- Their version checks now compare with `AereStore.schemaVersion`.

### QA findings (`Aere BrowserE2ETests/Suite/AdversarialAddressesE2ETests.swift`, 11 tests)

The tests attack the four guarantees: nothing reaches the page before a choice, only fields a person can see are filled, a choice fills only the document it was made for, and nothing but addresses is ever stored. Fields are focused with real clicks (`clickElement`), keys are real key events, suggestion rows and banner buttons get real clicks through `window.sendEvent`. Fixture routes (fixture server only, 127.0.0.1 and localhost on the same routes, every address and card number fake — the card numbers are the public Luhn-valid test numbers): `/aq/checkout[?autofocus=1][&refocus=1]`, `/aq/thanks`, `/aq/submit` (303), `/aq/sink` (204), `/aq/traps`, `/aq/toctou`, `/aq/card`, `/aq/spam` (posts into a hidden frame, `window.submitAs`), `/aq/sandboxed` (CSP `sandbox allow-scripts allow-forms`), `/aq/frames` (same-origin and cross-origin frames).
- `testNothingReachesThePageBeforeAChoice`: with a page-world logger armed, the card showing, real ↓ / ↑, the pointer over a row and Esc send no `input` / `change` / `focus` event and put no value in the DOM; `window.__aereAddresses` and `window.webkit.messageHandlers.aere` are undefined in the page world; spoofed `addressSubmitted` / `addressFieldFocused` messages do nothing; synthetic `KeyboardEvent`s (↓ ↓ Enter) choose nothing.
- `testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled`: one trap per CSS trick in the focused group (opacity 0.01, `filter: opacity(0)`, nested 0.2 × 0.2, ancestor `clip-path: inset(50%)` and `circle(0)`, ancestor `clip: rect(0…)`, transparent text, `font-size: 0`, `translateX(-5000px)`, fixed at `top: -300px`, `content-visibility: hidden`), a second form, a billing section, a contenteditable and a hidden input: only name, street and city are filled (#172). Then the page puts "Trap …" values into every trap and calls `requestSubmit()`: the offer holds none of them (#177).
- `testChangesBetweenTheCardAndTheChoiceKeepTheRules`: after the card shows, the page adds a transparent field (not filled), turns the city into a `cc-number` field (not filled), moves the postcode to billing (not filled), and leaves the other form alone; a visible field it adds, a hidden one it shows and a field moved in from another form are filled (by design: the fill uses the page as it is at the choice). A focused field turned into `cc-name` gives `no-field` and fills nothing.
- `testCardDataIsNeverOfferedFilledOrStored`: a `cc-number` field with `name="address"` gets no suggestions; a submit with card numbers in the apartment and phone fields (plus real card fields) offers and saves only the address — no card digits in the offer, the banner, the manager, `storedAddresses()` or the raw bytes of `aere.sqlite` / `-wal` (#175); the editor refuses `4111-1111-1111-1111` as a street; `manager.save` refuses a card number in the phone and accepts `+86 138 0013 8000`.
- `testClicksTimedToTheCardAndPagesWithoutFocusFillNothing`: a page re-focusing its field every 0.7 s re-opens the card each time and every click right after a re-open is ignored (≥ 3); a page scrolling its field (and so the card) under the pointer restarts the guard; a reused layer handed another document's suggestions ignores an early click (#174); a page without keyboard focus, a background tab and an off-screen field get no card; a card goes when its field scrolls away.
- `testFramesNeverGetSuggestionsOrFills`: real clicks into fields of a same-origin and a cross-origin frame give no card and no "suggested" event; a fill in the main page leaves both frames empty (read through `postMessage`).
- `testSplitPanesPeekAndLittleArcFillOnlyTheirOwnPage`: the card is in the focused split pane and fills only that page, moving focus to the other pane takes the first card away; in Peek the card is inside the Peek card and the page under it is untouched; Little Arc shows its own card and fills only its page.
- `testChoicesRacingNavigationsNeverFillAnotherDocument`: a choice from the 127.0.0.1 card after the tab moved to localhost (which autofocused its own address field) fills nothing; `manager.fill` raced against a starting cross-origin navigation never lands on the other origin; a same-origin reload with an autofocused field answers `stale-document` (#174); the script itself answers `origin-mismatch`, `stale-document` and `stale-field`; a CSP-sandboxed page (opaque origin) gets no suggestions and no offer.
- `testSavePromptRulesSpamSwapsAndOddValues`: incomplete addresses and 300 / 10 000-character names send or keep nothing; bidi overrides, isolates, controls, new lines and tabs are cleaned (emoji kept); 25 submits in a row leave one banner showing the last; a press right as the page swaps the address saves nothing, a deliberate press saves what the banner shows (#176); every field `autocomplete=off` opts out; 200-character values keep the banner's text and buttons inside it (snapshot `m12f-qa-long-banner`); a Work tab's submit saves to Work only.
- `testProfilesForgetSiteAndRedaction`: `description` / `dump` of suggestions and tab state, views other than the card, and the manager's events hold no value, and nothing is left after the card goes (#166); a Work tab gets none of Personal's addresses and a forced fill is refused ("fill refused"); Forget This Site and Clear Browsing Data keep addresses.
- `testAddressesCardWithHostileInputInLightAndDark`: real typing in the editor; whitespace only is refused; long values with bidi and control characters are saved cut and cleaned (#173); an outside click while editing saves nothing; long values in the list and the suggestion card truncate inside their rows (snapshots `m12f-qa-long-list-{light,dark}`, `m12f-qa-long-suggestions-{light,dark}`).

Bugs found and fixed:
- **#172 Fields a person can't see were filled** (faint or multiplied opacity, `filter: opacity()`, an ancestor's `clip-path` / `clip`, transparent or zero-size text). `AddressPageScript.swift` (`opaque`, `alphaOf`, `readable`, `lengthOf`, `clipBox`, `seen`).
- **#173 Over-long values typed into the Addresses card kept control and bidi characters.** `AddressManager.swift` (`save`).
- **#174 A choice could fill a document it wasn't made for** (an old card's choice after a cross-origin or same-origin navigation; a reused card kept its old click guard). `AddressPageScript.swift` (`documentID`, `fill(values, origin, seq, doc)`, no `activeElement` fallback), `AddressManager.swift` (`AddressSuggestions.documentID` / `isSameFocus`, `fill(_:for:in:)`), `WebKitTab.swift` (`doc` checked, `chooseAddressSuggestion(_:from:)`), `AddressViews.swift` (`onChoose` passes the suggestions, `update()` re-arms the guard), `WebViewHostContainerView.swift`.
- **#175 Card numbers typed into address or phone fields were saved.** `AddressModel.swift` (`containsCardNumber`, `holdsCardNumber`, `address(fromSubmitted:)`), `AddressManager.swift` (`save`), `AddressViews.swift` (editor message).
- **#176 A page could swap the save banner's address under a press.** `WebViewHostContainerView.swift` (`guardsAnswers: true`); `AddressAutofillSmokeE2ETests.pressBanner` waits out the guard.
- **#177 Off-page fields were read on submit.** `AddressPageScript.swift` (`capture` reads only `onPage` fields).
- Smaller findings (test-side): #178.

Checked and holding (no change): no value, event or DOM change before a choice; the page world can't reach the fill function or Aere's handler, and spoofed messages and synthetic keys do nothing; early clicks are ignored on every re-open and move; no card for a background tab, a page without keyboard focus or an off-screen field; frames get no suggestions and are never filled; a sandboxed page gets nothing; Split View, Peek and Little Arc fill only their own page; card fields are never offered or filled; submit spam leaves one banner; the right profile gets the save; profile isolation; Forget This Site and Clear Browsing Data keep addresses; no values in descriptions, dumps, events or other views; long values lay out in Light and Dark.

The QA class passed three runs in a row (11 of 11, about 37 s each) and `AddressAutofillSmokeE2ETests` passed once (10 of 10); the WebKit data-store folder was empty after each.

Full suite after the 12f QA (2026-12-03): 342 tests, 317 passed, 25 skipped (the opt-in real-site and video tests), 0 failed, in about 541 s. The WebKit data-store folder was empty afterwards.

### Not done / limits

- **No credit cards** (owner's decision), so no CVC prompt, no card scanning and no Apple Pay.
- **No passkeys** (deferred to Release; see the M12 decision).
- **English-only heuristics:** pages labelled in other languages are found only through `autocomplete` tokens.
- **Regions:** the code ↔ name mapping exists only for the US (with DC and PR) and Canada. Other countries' `<select>`s match only the stored text.
- **One address per profile per name + first street line:** two people at one address with the same name are one entry.
- **Not detected:**
  - fields inside iframes (main frame only, as with passwords), including hosted checkout frames;
  - closed shadow roots;
  - forms sent by script without a `submit` event (`fetch` from a button's `click`, no `<form>`): no save prompt; filling still works;
  - fields covered by another element (an overlay that leaves the field "visible" by CSS but hidden to the eye): the visibility test is CSS-only, as in M12c (the QA test logs it as `M12F-QA-GAP`: a field under an opaque element is filled);
  - fields scrolled sideways inside an `overflow` container.
- **Filling a group never crosses forms:** a page that splits one address over two `<form>`s fills only the focused one.
- **Phone numbers** are stored as typed; there is no formatting or country-code splitting (`tel-country-code`, `tel-area-code` and the like are left alone).
- **No import** of addresses from other browsers or from Contacts.
- **Found by QA and left as they are:**
  - visible fields the page adds to (or shows in) the focused group between the card and the choice are filled: the fill uses the page as it is at the choice, and each such field still passes every rule;
  - zero-width and directional marks (U+200E LRM, U+200F RLM) are kept in values; only overrides and isolates (U+202A–U+202E, U+2066–U+2069) and controls are removed;
  - a 15-digit card number (Amex) in a phone field is not caught: phone values count only 16+ digit runs, so real 13–15-digit numbers that happen to pass Luhn still save;
  - Update doesn't say which parts change, and the banner shows only the name, the first street line and the city;
  - in Little Arc the card takes clicks only: ↓ / ↑ / Return / Esc are routed by `BrowserWindowController`, which the panel doesn't have;
  - a page can re-open the card at will (script focus, a synthetic mousedown on the focused field); each re-open restarts the click guard, so it can annoy but not fill;
  - the password side has the same two openings (no `isTrusted` check on the mousedown re-report, no swap guard on the password save banner); out of 12f's scope, not changed.
