# M14: Live Folders (RSS / Atom)

A Live Folder is a pinned folder bound to a feed. Its children are ordinary unloaded tab rows, one per feed item, newest first, each with an unread dot until it is opened. Arc's Live Folders are the model; the look is Scribble (a folder glyph with a small wave, an inked dot). GitHub pull requests and other token-based sources are not done (they need a token; see M14 in `roadmap.md`).

## Behaviour

| | |
|---|---|
| Create | Command Bar "New Live Folder…" (`AppCommand.newLiveFolder`; Tools menu too) opens `aere.liveFolderCard`: a URL field (`aere.liveFolderURLField`), Create (`aere.liveFolderCreateButton`), an inline error line. Return submits. The folder lands at the end of the current Space's Pinned, named "Live Folder", and takes the feed's title when its first fetch succeeds (unless the user renamed it first). |
| From a page | "Make Live Folder from This Page" (`AppCommand.makeLiveFolder`) uses the page's `<link rel="alternate" type="application/rss+xml | atom+xml">`. Offered in the Command Bar only while the selected tab advertises a valid feed (`BrowserWindowController.availableCommands`); run without one it shows a notice. Discovery: `WebKitTab.detectFeed` runs a small script in the "aere" content world after every load (never the page world), collects up to 5 hrefs resolved against `document.baseURI`, and the first one that is a valid http(s) address wins (`TabWebState.discoveredFeedURL`). |
| Rows | Child tab rows of the folder (section Pinned, `parentID` = the folder), title from the feed, newest first, at most 25. A row is a normal unloaded pinned tab: opening it loads its link, × unloads it, it can be dragged, split, moved. |
| Unread dot | `aere.liveFolderUnreadDot.<item id>` (`LiveUnreadDotView`, an inked disc, accessibility label "Unread") until the row is selected (`Workspace.noteActivity` → `LiveFolderModel.markRead`). The folder row's accessibility value reads "expanded, 3 unread, Refreshed 2 min ago"; its tooltip shows the feed address and that status. |
| Refresh | Every 30 minutes (one Workspace timer, 20 % tolerance, nothing ticks per folder), on demand (context menu "Refresh" `aere.menu.liveFolderRefresh`, Command Bar "Refresh Live Folders"), once ~3 s after launch for folders not refreshed in a whole interval, and right after creation. A refresh already running is not started twice. Not skipped under memory pressure (the fetch is small and capped; the owner's brief allowed skipping, not required). |
| Mark All Read | Context menu `aere.menu.liveFolderMarkAllRead` (disabled when nothing is unread), Command Bar "Mark All Live Folder Items Read". |
| Status | `LiveFolderStatus.summary`: "Refreshing…", "Refreshed 3 min ago", "Couldn't refresh: <reason>", "Not refreshed yet". On the folder row (tooltip + accessibility value) and as a disabled line in its context menu (`aere.menu.liveFolderStatus`). A failed refresh keeps the rows and the old validators. |
| Incognito | No live folders: the commands are not offered and, run anyway, beep, show "Live Folders aren't available in private windows." (`aere.pageNotice`) and count in `BrowserWindowController.refusedLiveFolderRequests`; `LiveFolderModel.create` returns nil, no fetch ever happens. |
| Delete | Delete Folder removes the feed rows with it (and, since 2026-12-12, anything else inside); rows the user moved out stay as pinned tabs. Undo brings it back whole (2026-12-16): the subscription, the feed's rows with their read state, what was closed, and the user's own items. A live folder has no "Remove Folder, Keep Tabs". Deleting a profile or Space deletes the folder's rows by the schema's cascades. |

### Which rows go on a refresh (the removal rule)

1. The feed's newest 25 items (after sorting by date, undated last in feed order) are the target list. A new item (guid not known) gets a new row; a known one keeps its row and read state and updates its title when its tab isn't loaded.
2. A live row whose item is no longer in that list is removed, unless the user opened it (read) or it is on screen in some window. Those stay.
3. If rows + kept leftovers exceed 25, the oldest opened leftovers go (never one on screen).
4. A row the user dragged out of the folder is an ordinary pinned tab: never removed, no dot, and its guid is remembered while the feed still lists it so it isn't added again (forgotten once the feed drops the item). A row dragged back in becomes live again.
5. Things the user dropped into the folder by hand stay, after the feed rows.
6. A 304 or a failed fetch changes no rows.

7. (2026-12-16) A row the user deleted stays away, also one that was moved out of the folder and closed, put away or deleted there. Undo, ⇧⌘T and Restore bring it back as the feed's row, read state included. A row that went because the feed dropped it may come again.

### Closed items, the feed's address, the token (2026-12-16)

- **What was closed** is kept per folder as hashes of the guids, the newest 200 (`LiveFolderPolicy.maxDismissed`), in the `meta` table (`feed_dismissed_<folder id>`), so there is no schema change. It goes with the folder and comes back with its Undo (`LiveFolderBackup`).
- **Edit Feed…** (`aere.menu.liveFolderEdit`) opens the New Feed Folder card with the address; Save keeps the folder and its name. Unread rows of the old address go when the new one has answered, opened ones stay. From then on nothing of the old feed is matched with the new one, because a guid is only unique in its own feed (`github-pr-12`): no old row turns into a new item, and what was closed before hides nothing. The same repository with another filter, or the same address over https, counts as the same feed. An address that never answered changes nothing; which feed the rows are from is kept until then, also over a quit (`feed_rows_from_<folder id>` in `meta`).
- **The GitHub token** is per profile in the Keychain. The card says that one is saved, never which, with **Remove Token…** (`aere.liveFolderRemoveToken`), which asks: Aere can't bring it back.

## Feeds are untrusted input

`FeedFetcher` (`Features/LiveFolders/FeedFetcher.swift`, nonisolated, off the main actor):
- a throwaway ephemeral `URLSession` per fetch: no cookies (`httpCookieAcceptPolicy = .never`, no storage), no credentials (auth challenges other than server trust are cancelled; user name and password in the address are dropped when the folder is created), no cache;
- http(s) only; redirects only to https, or to loopback http when the first address was loopback (`ChromeWebStore.isAllowedRedirect`, the Web Store rule), at most 5 hops; refusal text "The feed redirected somewhere insecure";
- response streamed and cut at 5 MB (`LiveFeedLimits.maxBytes`): (Polish 2026-12-13, #1920) a larger feed is no longer refused. The download stops at the cap (memory never holds more, whatever `Content-Length` says, gzip-decoded bytes counted), the bytes are cut back to the last whole item (`FeedCut.toLastItem`: the last closing `</item>`, `</entry>`, `</atom:entry>`, `</rss:item>` or `</rdf:item>`), parsed with `truncated: true` (the early end of the document is expected) and the newest 25 of that part are kept as usual. The folder's status line (tooltip, accessibility value, context menu) then reads "Refreshed … . The feed is very large, so only part of it was read." (`LiveFolderStatus.partial`, kept in memory for the launch; a later whole answer clears it). A body with no whole item in its first 5 MB (or a UTF-16 feed, which has no such bytes) is still refused: "The feed is larger than 5 MB and no whole item fits in that, so it was not read." Token requests (`fetchRaw`, GitHub folders) are still refused past the cap: a cut JSON answer can't be read. Timeout 20 s as both the idle and the total limit (`--live-folder-timeout-seconds=N` under tests);
- conditional GET with the stored `ETag` / `Last-Modified`; 304 keeps the items; the app's own Safari-shaped User-Agent.

`FeedParser` (`FeedParser.swift`, nonisolated, run detached): `XMLParser` with `shouldResolveExternalEntities = false`; any `<!ENTITY` in the bytes is refused up front, and any internal / external / unparsed entity declaration reported by the parser (this catches UTF-16 documents) aborts the parse (no entity can expand, so no billion laughs; an external DTD reference is never fetched); depth cap 64; at most 500 items parsed (the first 500 in document order) then the newest 25 kept; at most 4 Mi characters of text; fields capped (title 200, link 2048, guid 500). Text fields are read from a buffer capped at 8 KiB.
- RSS 2.0 (and RSS 1.0 `rdf:RDF`) `item` / `title` / `link` / `guid` / `pubDate` / `dc:date`; Atom `entry` / `title` (text, html or xhtml: the nested text counts) / `link` (`rel="alternate"` or absent first, else the first link) / `id` / `updated` | `published`. Dates: RFC 822 and ISO 8601.
- Titles (`LiveFeedText.oneLine`): tags stripped, common entities decoded (entity-escaped markup stays as the literal text it is, never interpreted), control / format (bidi marks, zero width) / surrogate / private-use characters dropped, all whitespace including line separators collapsed to one space, capped, empty → the link's host.
- Links must be http(s) with a host, resolved against the feed's final address; credentials and fragments removed; `javascript:`, `data:`, `file:`, `ftp:` and missing links drop the item (counted in `ParsedFeed.skipped`).
- Characters XML 1.0 forbids (bell, NUL) make the document damaged: the status says so and no rows change.

## Storage (schema, appended migration)

One migration at the end of `AereStore.migrations`, commented `// v18 (Live Folders) — v17 is Notes; renumbered by position at merge`. On this branch it runs as v17. Self-contained, `IF NOT EXISTS` (the downgrade tests set `user_version` back without dropping later tables).

```
live_folders(folder_id PK → sidebar_items ON DELETE CASCADE, feed_url, etag, last_modified, last_refresh_at, last_error)
live_folder_items(item_id PK → sidebar_items ON DELETE CASCADE, folder_id → live_folders ON DELETE CASCADE,
                  guid, published_at, is_read, detached)
```
"Per profile": a folder and its rows belong to the folder's sidebar row, so deleting the profile or Space deletes them. `detached` is informational (whether the row was outside its folder at the last refresh); the live check is `parentID == folder`. Records: `LiveFolderRecord`, `LiveFolderItemRecord`; `WorkspaceSnapshot.liveFolders` / `liveFolderItems`; writers `saveLiveFolder`, `saveLiveFolderItems`, `deleteLiveFolderItems`; test reader `storedLiveFolders()`.

## Code

- `Features/LiveFolders/FeedParser.swift`, `FeedFetcher.swift`, `LiveFolders.swift` (`LiveFolderModel`, owned by `Workspace.liveFolders`; `LiveFolderStatus`; `LiveFolderPolicy`), `LiveFolderCard.swift`, `LiveFolderCommands.swift` (window side: card, make-from-page, refresh / mark read, folder menu entries, incognito refusal).
- `Workspace`: `liveFolders`, `noteActivity` marks read, `deleteFolder` / `renameFolder` tell the model, the 30-minute timer in `startSweeps`, `addLiveRow` / `saveLiveRows` / `removeLiveRows`; `notify` / `save` / `remove` are no longer private. Init parameters `liveFolderRefreshInterval`, `liveFolderFetchTimeout`.
- Sidebar: `SidebarContent.PinnedRow.liveUnread` / `.live`, `TabRowView.isLiveUnread` + `unreadDot`, `FolderRowView.configure(…, live:)` draws `ScribbleGlyph.feed` (new glyph: a folder with a wave), `BrowserWindowController.menu(for:)` adds Refresh / Mark All Read / status for a live folder (and no "New Folder Inside").
- `AppCommand`: `newLiveFolder`, `makeLiveFolder`, `refreshLiveFolders`, `markLiveFoldersRead` (Tools menu lists them; no shortcuts).
- Launch flags: `--live-folder-refresh-seconds=N`, `--live-folder-timeout-seconds=N`.
- Motion: no new animation (rows use the existing sidebar row blend); no new token.

## Tests

`LiveFoldersSmokeE2ETests` (12): create through the card with real key events; rows newest first capped at 25, unloaded, dots, request headers; open clears the dot; Mark All Read; refresh adds, keeps opened leftovers, drops unread leavers, cap; conditional GET + 304; autodiscovery (invalid first link, relative Atom link, no feed → command not offered); timer refresh (`--live-folder-refresh-seconds=1`); persistence across `relaunchSession` (rows, read state, ETag); delete folder / item taken out; delete profile; incognito refusal; card layout and bad addresses in Light and Dark; stored schema + cascades via raw SQLite. `AdversarialLiveFoldersE2ETests` (14): sanitizing, links, Atom, entity bombs (UTF-8 and UTF-16), deep nesting, text limit, 1000 items, 6 MB of spaces (declared and streamed: no whole item, still refused) with a main-thread stall check; (Polish 2026-12-13) `testAFeedOverTheSizeCapKeepsItsNewestItemsAndSaysSo`: a ~8.6 MB RSS fixture (700 items padded with XML comments, out of date order in blocks of ten), declared and streamed, gives the 25 newest by date, `partial`, the plain status line and no stall; `FeedCut` keeps whole items only; a later small answer clears the note, timeout, redirects (https-only, loopback, loop), no cookies / credentials, external DTD never fetched, damaged / non-feed, overlapping refreshes. Fixtures: `Harness/LiveFolderFixtures.swift` (routes are registered per test with `registerRoute`; nothing in `LocalHTTPFixtureServer` changed). Snapshots: `m14-live-folder-light|dark.png`, `m14-live-folder-card-light|dark.png`.

## Not tested / decisions for the owner

- A real feed from a real site, real TLS, real proxies; a real 30-minute timer; the real launch catch-up (only its code path under a short interval).
- Folder glyph and dot are a first drawing; the dot is ink, not the red accent (the accent stays a cursor).
- No "edit feed address", no per-folder refresh interval, no OPML, no feed discovery for sites without `<link rel="alternate">`.
- GitHub pull requests (token) are not done.

## QA findings

`AdversarialLiveFoldersQAE2ETests` (18, all pass, 0 data stores left). Fixture servers only: the loopback fixture server plus a raw loopback TCP server (endless chunked body, one byte every 0.3 s) inside the test.

| Found | Fix | Lesson |
|---|---|---|
| Rows multiplied on refresh after a taken-out row was closed (stale record shadowed the new one) | `merge` drops records without a row | #570 |
| Deleted profile / Space left folder state and a running fetch | `LiveFolderModel.pruneStale()` from `Workspace.notify` | #571 |
| Cancelling a refresh left the request running | `withTaskCancellationHandler` in `FeedFetcher` | #572 |
| UTF-16 feed with an entity declaration parsed | UTF-16 LE/BE `<!ENTITY` patterns checked up front | #573 |
| Unread state invisible to VoiceOver | Row accessibility value "unread" | #574 |

Held up (tests): gzip bomb (96 MB decoded from < 1 MB on the wire; the 5 MB cap counts decoded bytes), endless chunked stream (client hangs up long before 200 MB), drip feed (total timeout), redirects to `file:` / `data:` / `ftp:` / `javascript:`, 401 / 407 (no credential prompt, no `Authorization`), a lying Content-Length, HTML instead of a feed, unasked 304, no cookie in `HTTPCookieStorage.shared` or the profile's cookie store, UTF-8 BOM / ISO-8859-1 / UTF-16 feeds, XXE / parameter entities / attribute-default entities, CDATA markup, bidi / zero-width / newline / 10 KB titles, duplicate guids, dates in 1900 / 2999 / unparseable, 40,000 items (parse stops at 500), delete folder mid-fetch, relaunch mid-fetch (one folder, launch catch-up fills it), two windows, every incognito route, unique ids, Light / Dark snapshots (`m14-qa-live-folder-long-*.png`), the migration on top of a rebuilt `sidebar_items` (foreign keys still point at `sidebar_items` / `live_folders` with CASCADE, `foreign_key_check` clean, idempotent).

Decisions / limits for the owner (behaviour not changed):
- A new guid for the same link makes a second row (no link-based de-duplication); a future-dated item sorts first until the feed drops it.
- Atom `xml:base` is ignored (links resolve against the feed's address); an entry whose first link without `rel` is a `javascript:` link is dropped even if a later alternate link is valid.
- A later migration that rebuilds `sidebar_items` by rename-old-first AFTER `live_folders` exists would leave these tables' foreign keys pointing at the renamed table. The merge order (Notes rebuild first, Live Folders appended after) is safe; a database that already ran this branch's migration before Notes lands is a dev-only case.
- Not verified: the timer count (code read only: one Workspace timer, 20 % tolerance), real Light / Dark VoiceOver speech.
