# The browser in the iPhone app (2026-12-23)

The Mac's Spaces, pinned tabs and Favorites on an iPhone, with the web pages in them. It is in the same app as
[the agents](iphone-app.md): the browser is what opens, the agents are one press away, and a page can be handed to one of them.

**State:** a first version, not released. It works in the simulators of an iPhone and an iPhone Duo ([pictures](../pr-screenshots/iphone-browser/minimal/)).
Real iCloud, a real iPhone and a real iPhone Duo are untried.
[Sync](sync-design.md) has to be on in Aere on the Mac.

## What the person sees

| Screen | What |
|---|---|
| A page (`PageScreen`) | The page on the whole screen, behind the clock and behind one floating bar: the tabs (the site's letter on its Space's color, a red dot when an agent needs the person), the address, and "…" with Back, Forward, Reload, Share, Hand to an Agent, Copy Address, Pin. Reading down leaves only the site's name, turning around brings the bar back |
| Spaces and tabs (`TabsPanel`, `TabsScreen`) | Comes up over the page, only as high as it needs: Favorites as marks, pinned tabs with their folders, a line, Today. Last row: the Space (a press has all Spaces, History and Settings), the other Spaces, the agents, New Tab |
| Search (`SearchScreen`) | Over the page: the rows of the Mac's Command Bar, the best one right above the field and the keyboard |
| Hand to an agent (`HandScreen`) | Which project, and what it should do |
| Your Spaces are already here (`JoinScreen`) | What is in the person's iCloud, before anything changes. Comes by itself the first time there is something |
| Settings (`BrowserSettings`) | Sync, search engine, suggestions, History, website data |

On an open iPhone Duo, and on a large iPhone on its side, the page has the whole screen too, and the tabs' button puts them beside it ([the rules](iphone-app.md#iphone-duo)).

**As little around the page as possible** (asked for on 2026-12-23): no frame, no margin, no word that says what is plain to see, nothing that stands there for what is needed once
a day. What is new goes into "…" or the Space's menu first, not into the bar.

Not there yet: the tabs that are open on the Mac (the Mac doesn't sync them), making or changing a Space, dragging tabs into another order,
"Put it back" for a Space that a Mac deleted, private tabs, blocking ads, closing old tabs by itself, sites that ask for a name and password in a box of their own, extensions, an iPad layout.
Being the iPhone's default browser and using passkeys need Apple's web browser entitlement, which has to be asked for.

## Rules

- **A phone never starts the copy in iCloud.** A Mac does (`PhoneSync.look`), the phone joins it and keeps what it had beside it (`SyncJoin`,
  `keepBoth`). Its own untouched "Home" goes.
- **Something lost on the phone is never a deletion on a Mac.** The sidebar and sync's records are written together, in one transaction
  (`PhoneStore.keep`). If either can't be read, both are forgotten on the disk too, and the phone joins again.
- **Today, History and sign-ins stay on the phone.** What a Mac deletes while it is open here goes on in Today.
- **The same rules as the Mac, not similar ones.** What counts as an address, which row is first, what may go to a search engine, how two
  changes of one tab meet: the Mac's own files, by link.
- **Each profile has its own website data** (`WKWebsiteDataStore(forIdentifier:)`), and search offers only the tabs and History of the profile
  the person is in.
- **An agent gets the address and the person's words** (`PhonePageRules.handOff`), never the page's title or text: a page could write
  orders in those. A name and password in an address are taken out.
- **Another app opens only after a press and a question** (`PhonePageRules.answer`), and after one no that site doesn't ask again. A link to
  another site is loaded by Aere itself (`isLeft`), since iOS would open that site's app. `file:` never opens.
- **The address in the bar is the page's that is there**, never one that was only asked for (`TabPage.refresh`), and it never goes away: while the person
  reads, the bar shrinks to it, and another page brings the whole bar back. The page can draw behind it but not over it.
- **What a page pins to its edges stays clear of the clock and the bar** (`TabPage.keepClear`: WebKit's `obscuredContentInsets` and the scroll view's own inset, always both).
- **The corner.** An iPhone Duo has its clock and battery in one corner, so a page starts at the very top of the screen, and what its header has in that corner
  moves beside it (`PhoneCornerScript`: the header gets a padding on that side, so its color goes on to the edge; what is placed by its distance to the edge is
  shifted, and what stands beside it goes just as far). Only the rows beside the clock make room, and only things to read or press move, not pictures. Pages it
  can't do that for (text from edge to edge, a grid of buttons, a header that would get too tight on the closed Duo) start below the corner, as
  `TabPage.isCornerFree` says, and the color they start with goes on up to the edge (`topGround`). A second row that is too full starts below the corner by
  itself, and the one above it stays beside the clock. Rows are tried first, then single buttons, and at the end the header must have no more things on top of
  each other than before. A new page keeps the old one's place and colors until its script has said something, because the old one is still to be seen then. WebKit has no word for such a corner (checked 2026-12-23), so this is a script, in a world of its own that the page can't reach.
  The app's own lists and titles use the row beside the clock too (`TopRow` in Panes.swift).
- **On its side an iPhone keeps both ends free, the page only the one with the camera** (`WebRoom.withoutFreeEnd`).
- **The clock follows the page.** iOS draws it for a light or dark phone. When the page is the other way round, an empty window over the app asks for the other
  one (`ClockWindow.swift`), because SwiftUI has no say in it.
- **Only what Apple documents.** The Mac app uses WebKit calls the App Store doesn't take; nothing here may.
- http pages are tried with https first (`preferredHTTPSNavigationPolicy`), and say "Not private" when that didn't work.

## How it works

    BrowserModel ─ which page is on screen, which are kept ready ─▶ TabPage (WKWebView)
         │
    PhoneBrowser ─ PhoneSidebar (Spaces, tabs: a plain value)
         ├─ PhoneStore (SQLite: sidebar, sync's records, History)
         ├─ PhoneSearch (the rows)
         └─ PhoneSync ─ SyncLedger, SyncJoin (the Mac's) ─ CloudKitSyncTransport (the Mac's)

- `PhoneSidebar` is a value: each change makes a new one, which is saved a second later and compared with sync's records two seconds later.
- Six pages are kept ready. One that isn't keeps its place (`interactionState`).
- Sync asks when the app comes to the front and every five minutes; a push only makes it sooner.

## Code

| Part | Where |
|---|---|
| The screens | `phone/Aere Agents/Browser/` |
| Everything else (builds on Linux) | `phone/BrowserKit/Sources/AereBrowserKit/` |
| The Mac's own files | relative links in `phone/BrowserKit/Sources/AereBrowserKit/Mac/`, never copies |

A shared Mac file says so in its header. It may import only Foundation (`CloudKitSyncTransport` and what asks a server: what both systems
have), and nothing of the Mac app that isn't linked too.

## Tests

    cd phone/BrowserKit && swift test    # Mac or Linux: sync with a pretend iCloud, a lost sidebar, search, History, what a page may do

Pictures of one screen without touching it (Debug builds), with a pretend iCloud and real pages: `xcrun simctl launch <device>
com.sanskarthapa.Aere-Agents -demo YES -page tabs`; also `page`, `work`, `search`, `hand`, `settings`, `history`, `join`, `agents`.
