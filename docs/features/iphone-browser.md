# The browser in the iPhone app (2026-12-23)

The Mac's Spaces, pinned tabs and Favorites on an iPhone, with the web pages in them. It is in the same app as
[the agents](iphone-app.md): the browser is what opens, the agents are one press away, and a page can be handed to one of them.

**State:** a first version, not released. It compiles and every screen opens in a simulator, on iPhone Duo too ([pictures](../pr-screenshots/iphone-browser/)); nobody
has used it by hand yet, and real iCloud, a real iPhone and a real iPhone Duo are untried.
[Sync](sync-design.md) has to be on in Aere on the Mac.

## What the person sees

| Screen | What |
|---|---|
| A page (`PageScreen`, `SideBar`) | The page on its Space's color. Below it: Back, the address, hand to an agent, Spaces and tabs. "…" has Share, Reload, Forward, Pin |
| Spaces and tabs (`TabsScreen`) | Favorites, pinned tabs with their folders, Today, the Spaces, New Tab, and the way to the agents |
| Search (`SearchScreen`) | The rows of the Mac's Command Bar, the best one right above the keyboard |
| Hand to an agent (`HandScreen`) | Which project, and what it should do |
| Your Spaces are already here (`JoinScreen`) | What is in the person's iCloud, before anything changes. Comes by itself the first time there is something |
| Settings (`BrowserSettings`) | Sync, search engine, suggestions, History, website data |

On an open iPhone Duo, and on a large iPhone on its side, the tabs stand beside the page, and their button hides and shows them. On a Duo that is closed, or open on its side, Back, the agent, the
tabs and "…" are beside the page where iOS puts them, and only the address is below it ([the rules](iphone-app.md#iphone-duo)).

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
- **The address at the bottom is the page's that is there**, never one that was only asked for (`TabPage.refresh`).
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
