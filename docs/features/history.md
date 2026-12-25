# History and clearing browsing data

A History card (⌘Y), a Clear Browsing Data card, and Forget This Site. The same pages are also in the Library's History ([library-drawer-2026-12-14.md](library-drawer-2026-12-14.md)). Searching history by meaning is in [m16-previews-ask-history.md](m16-previews-ask-history.md).

## How it works now

### The data

- `history` in SQLite holds one row per profile and URL: title, visit count, last visit, frecency. `history_fts` is its search index; triggers keep the two in step.
- `AereStore.historyEntries` lists newest first. With text it uses the same cleaned full-text query as the Command Bar (letters and digits, at most 12 terms). Text without a letter or digit matches nothing, instead of everything.
- Deletes (`deleteHistory(urls: | host: | since:)`) run on the store's queue. The host is compared after parsing each URL in Swift, never with `LIKE`, so `https://evil.com/?example.com` and `notexample.com` are not taken for `example.com`.
- `Workspace` is the only place that changes history. A private window has no store, so every call there does nothing.

### What a site is

`Workspace.site(ofHost:)` gives the registrable domain of the Public Suffix List, or the host itself for an IP address or a single name such as `localhost`. WebKit names its data records the same way, so `alice.github.io` and `bob.github.io` are two sites. `SiteIdentity.host(_:isWithin:)` is the one rule for which hosts belong to a site.

### The History card

`Features/History/HistoryCards.swift`, `aere.historyCard`.

- Rows are grouped by day (Today, Yesterday, then dates), newest first, at most 200 (`HistoryCard.maxRows`). Search reaches older pages.
- A click on a row opens the page in a new tab. The × deletes it at once, with Undo; the right-click menu can also delete the whole site from history.
- Every search has a number, and an answer to an older search is dropped. Return pressed before the answer arrives waits for it, then opens its first match (#114). A row deleted while a search was running does not come back (#115).

### Clear Browsing Data

Opened from History ▸ Clear History…, the Command Bar, or the History card. The range is the last hour (default), today, today and yesterday, or everything.

| Box | What goes |
|---|---|
| Browsing history | Rows whose last visit is in the range, those of pages agents visited too (their hidden profile has no History card); also pages that ⇧⌘T could reopen (below), names typed to open pages, finished downloads in the list and the Privacy Report of the range. Downloaded files stay |
| Cookies and site data | Every WebKit data type except the caches (`WebKitTabEngine.siteDataTypes`), and answers to notification requests given in the range |
| Cached files | WebKit's caches; with "everything" also the site icons, which have no dates |
| Agent activity log | Only shown while agents are on; not ticked by default |

- Open pages see it at once: a reload sends no cookie.
- While it runs, every control is off (#116). Esc closes the card, and the clearing still finishes.
- A date in the future makes WebKit end the whole process, so the start is cut to now (#157).
- **After clearing history, ⇧⌘T can't reopen a page closed before the clear,** in any window of that profile (owner, 2026-12-16, #2280). An Undo still on screen says why it brings nothing back. A folder comes back with its notes and Sketchbooks but without its tabs. Notes, Sketchbooks and agent chats are not browsing history and can still be reopened. Tabs put away in the Library stay.
- The general rule, that clearing beats an Undo, is in [managing-things.md](../design/managing-things.md#clearing-beats-undo).

### Forget This Site

In Site Settings and in Settings ▸ Websites & Extensions ▸ All websites. It asks first, then removes the site's history (agents' visits too), all its website data, and every answer given for it: notifications, camera, microphone, location, pop-ups, auto-play, dark look, zoom, blocking, HTTPS, links, cookie banners, developer bar (#2240). Also finished downloads from it in the list (the files stay), "Never for This Site" for passwords, accepted certificate warnings, its rows in the Privacy Report, that it wants to be visited securely (HSTS), and what agents were allowed there. Saved passwords, addresses and the site's icon stay. It is not offered in private windows.

### Private windows

Nothing is recorded. ⌘Y and both commands are refused (`refusedHistoryRequests`).

## Limits

- One row per page: a page appears once, under the day of its last visit. A page visited both before and inside a range goes entirely, as in Safari.
- Clearing history leaves tabs put away, and the back / forward lists of open tabs.
- Forget This Site can't remove the localStorage of an IPv6 address such as `[::1]`: WebKit lists only a cookie record for it (#117). Clear Browsing Data does remove it.
- A History card open in another window shows cleared rows until its search changes. Deleting such a row does nothing.
- Clearing cached files for a range keeps the site icons.

## How it is tested

`Features/HistoryE2ETests.swift` and `+ClosedTabs.swift`: search, hostile titles and queries, delete with Undo, ranges to the edge, two profiles, clearing while another window shows History, relaunches, and both cards in the smallest window in Light and Dark. 127.0.0.1 and localhost serve as two sites. Two traps for new tests: a search word that is also in the fixture's URL (#113), and midnight, which moves the range edges.
