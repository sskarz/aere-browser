# Aere Browser for iPhone (2026-12-23)

The Mac's Spaces, pinned tabs and Favorites on an iPhone, with the web pages in them. An app of its own: it has no agents in it and doesn't know of
[Aere Agents](iphone-app.md) ([why](iphone-app.md#two-apps)).

**State:** a first version, not released. It works in the simulators of an iPhone and an iPhone Duo ([pictures](../pr-screenshots/iphone-browser/minimal/)).
Real iCloud, a real iPhone and a real iPhone Duo are untried.
[Sync](sync-design.md) has to be on in Aere on the Mac.

## What the person sees

| Screen | What |
|---|---|
| A page (`PageScreen`) | The page on the whole screen, behind the clock and behind one bar: the tabs (the site's icon), the address, and "…" with Back, Forward, Reload, Find in Page (iOS's own box, in the bar's place), Read Later, Reader, Listen to Page, Translate, the text's size, Pin, Share, and in "More" Save as PDF, Print and the site's own switches for ads and cookie banners. Reading down leaves only the site's name, turning around brings the bar back. Pulling the bar up lifts the page off its Space |
| Spaces and tabs (`BrowserStage`, `SpaceLists`) | The Space's color fills the screen, with the page as a card at the top and below it pinned tabs with their folders and Today, which can have folders too. Above the thumb a tray of Favorites, then the bar: the Spaces as tiles in their colors, the gear, New Tab (held: private tabs, and those that were closed). A swipe goes to the next Space. A row that is held and moved goes to another place |
| A Space (`SpaceFace`) | The bar grows: its name, eight colors, eight icons, and the whole phone shows at once what is chosen. New Space is in the gear's menu, Edit and Delete in the menu of its tile. The tick of a new one leads on to its first address |
| New feed folder (`FeedScreen`) | The address of a feed or of a GitHub repository. The page that is open offers its own |
| Search (`SearchFace`) | The bar grows: the rows of the Mac's Command Bar, the best one right above the field and the keyboard. From New Tab it stands over a blank page, from an address over that page |
| Marked words (`PageMarks`) | "Highlight" in iOS's own menu over selected words marks them. "Search with …" beside it opens the person's search engine in a tab (iOS's "Search Web" leaves for Safari). A tap on marked words opens a card above the bar: four colors, a remark, Remove |
| The Library (`LibraryScreen`), in the gear's menu | Reading List, Highlights, Notes, Downloads and History, one beside the other. A row is swiped away, with Undo. "Show" as a file comes opens only the newest downloads, on a short sheet ([more](downloads-menu.md#iphone)) |
| A note (`NoteScreen`) | The words on the whole sheet, and above the keyboard what they can be: heading, bold, list, things to tick. "Done" is all there is to press; it is saved while it is written |
| The first run (`BrowserFirstRunView`), and later `JoinScreen` | The Spaces in the person's iCloud, before anything changes, or a color and some sites for who has none ([more](iphone-first-run.md)). `JoinScreen` comes by itself once, when a Mac puts some there later |
| Settings (`BrowserSettings`) | Sync, System, Light or Dark (also for websites), search engine, suggestions, Spotlight, when old tabs are put away, the small video window, the keys of a keyboard, History, ads and cookie banners, what sites keep here, clearing it for a time. A picture on top acts out what was touched last ([more](iphone-look.md#settings)) |

On an open iPhone Duo held on its side, and on a large iPhone on its side, the tabs stand beside the page; an open Duo held upright gives the page its whole width (2026-12-26), and the tabs come over it as on any iPhone ([the rules](iphone-app.md#iphone-duo)). How it looks and moves: [iphone-look.md](iphone-look.md).

**As little around the page as possible** (asked for on 2026-12-23): no frame, no margin, no word that says what is plain to see, nothing that stands there for what is needed once
a day. What is new goes into "…" or the Space's menu first, not into the bar.

**Three kinds of folders, as on the Mac:** in Pinned, which syncs; in Today, which holds tabs that are open and goes with its last one (made by hand, or by Sort Tabs);
and a feed folder, which fills itself with what a site or a repository has new.

Not there yet: private GitHub repositories and "waits for my review" (they need a token, which only the Mac keeps), filter lists of one's own, extensions, an iPad layout.
How it gets onto a real iPhone: [TestFlight](iphone-app.md#testflight).
Being the iPhone's default browser and using passkeys need Apple's web browser entitlement, which has to be asked for: [Default browser](#default-browser).

## Rules

- **A phone never starts the copy in iCloud.** A Mac does (`PhoneSync.look`), the phone joins it and keeps what it had beside it (`SyncJoin`,
  `keepBoth`). Its own untouched "Home" goes. Who has pins, folders or Spaces only on the phone is told which ones go to the Macs, and can leave them out (`turnOn(keepsOwn:)`): the Apple Account may be another one now.
- **Something lost on the phone is never a deletion on a Mac.** The sidebar and sync's records are written together, in one transaction
  (`PhoneStore.keep`). If either can't be read, both are forgotten on the disk too, and the phone joins again.
- **Today, History and sign-ins stay on the phone.** What a Mac deletes while it is open here goes on in Today.
- **Old tabs put themselves away** (`PhoneClosed`), by the Mac's rule and with its choices (`TodayArchiveAfter`; 12 hours, or what Settings ▸ Tabs says): tabs in Today
  that weren't used for so long, never the one on screen, one that plays, or one that has the camera or the microphone. A shorter time counts from when it was chosen. They and the ones the person closed
  can be had back for 30 days, by holding +. The list is a part of the sidebar's value, so a tab is always in one of the two; it isn't synced, and goes with History.
- **A video goes on in iOS's small window** (`PhoneVideoScript`, in every frame) when the person goes to another tab, if it can be heard, and comes back into its page with the tab. Settings ▸ Tabs
  turns that off; "…" ▸ Small Video Window does it by hand. When the person leaves the *app*, iOS does it by itself only for a video that fills the screen or is in the small window already: for one inside a page
  Apple has no API ([its answer](https://developer.apple.com/forums/thread/849984)), and a request made while the app goes away is refused. That needs the background mode `audio`, which also lets a page's `<audio>` go on. A player inside a shadow root isn't found.
- **Reader and Listen to Page are the Mac's** ([how](reading-2026-12-10.md)): the script that finds the article (`ReaderPage`), the plan and the voices (`ListenPlan`, `ListenSpeech`), by link in `phone/Aere Browser/Mac/`.
  Reader (`ReaderScreen`) lies over the page and is offered only where there is an article; Back closes it first. The bar gives way to reading there as on the page. What is read aloud (`PageListener`) goes on in another tab and with the phone locked, with
  iOS's own controls there; its row stands over the address or the Spaces meanwhile. It ends with its tab or when another document is loaded there (a site that only changes its address is still the same one, as on the Mac). A call pauses it, and so do headphones that are taken out. A private tab's title isn't on the locked screen.
- **The Reading List, highlights and notes are the Mac's** ([how they sync](sync-design.md#what-is-kept-reading-list-highlights-notes-2026-12-26)), in the sidebar's profiles, and written down with it (`PhoneShelf`). A page that is opened from the list counts as read. The phone keeps no copy of a page to read offline.
  Highlights use the Mac's page script (`HighlightsPageScript`) with an ending of the phone's own (`PhoneMarkScript`): words are found again by what they say and what stands around them. A note is the Mac's document (`NoteDocument`), so what the phone can't make yet
  (underlined words, links) stays as it is when it is changed here. Nothing of this in a private tab.
- **Pages are translated in place, on the phone** (`PageTranslation`, [the Mac's rules](translation.md)): the same script, languages and sessions (`TranslationPageScript`, `AppleTranslation`), into the phone's first language. "…" offers it only when the page is in another one.
  iOS asks before it loads a language. "Always Translate French" is in "…" ▸ More, and Settings ▸ Look has the language to translate into (`PageLanguages`): both are this phone's own. A private tab is never translated by itself.
- **The size of the text is the site's** (`TextSizes`): WebKit's `-webkit-text-size-adjust`, so only the text grows and the page stays as wide as the screen (the Mac zooms the whole page). It counts in Reader too. It is kept by the site's name, so it goes when all of History or the website data is
  cleared; what is chosen in a private tab is only in memory.
- **A PDF of a page** (`savePDF`) arrives like a download.
- **Private tabs are a Space that is never written down** (`PhonePrivate`): dark, with cookies that are only in memory, and gone with its last tab or with the app. The screens see it in the
  sidebar; the disk, sync and the list of open tabs only get `PhoneSidebar.kept`, which doesn't have it. No History, no icons fetched, no switches for a site written down, no suggestions from the search engine, no Undo, and nothing there can be pinned.
  In the app switcher a cover is over them. A file from there is shown once and then gone; the person keeps it with Share.
- **Spaces are made, changed and deleted here too** (`PhoneSpaces`), and the Macs follow. A new one has the sign-ins of the Space the person is in, or those of another profile when there is more than one (held in the gear's menu; "New Profile" there makes a Space with sign-ins of its own), and stands before the private tabs. The last one stays.
  What is open in a deleted one goes on in another. A color or icon from a Mac that isn't among the phone's stays until another one is chosen.
- **A Space that another device deleted can be put back** (`PhoneSync.deletedSpace`): the phone says so, with who did it, and "Put It Back" brings it with its pinned tabs and notes, here and there. Several are asked about one after the other, also after the app was closed, until each was on screen its 8 seconds.
- **Private tabs are locked** (`PrivateLock`, on, as on the Mac) when the app was in the background: Face ID, Touch ID or the passcode opens them, "Other Spaces" goes on without them. Their names are hidden in the list too, and a file or a box from one counts as one, whatever Space is behind it. Nothing under the cover is read out by VoiceOver. An iPhone without a passcode has nothing to lock with, and no switch in Settings ▸ Privacy.
- **What was chosen for search follows** (`PhoneChoices`): the search engine, who "Ask AI" asks, the words that search a site, and the Flight Paths, with the Mac's own rules and checks (`SiteSearchEngine`, `FlightPathRule`, `AskProvider`). Both sides can change them; Settings ▸ Sync ▸ "Search and Flight Paths" keeps this phone's own.
  **What nobody chose on the phone isn't sent** (`PhoneSync.spoken`): a Mac may start to sync its choices later, and the phone's untouched ones would win. Turned on later, what is here is matched with iCloud first (`meetChoices`), or deleted words would be back and the same ones there twice. A sidebar without choices (an older Aere wrote it, or they can't be read) takes them from iCloud again and never counts as "all deleted" (`fillInChoices`).
  A Flight Path counts for a page that comes from another device, and with "Also for Links in Pages" for a link that opens a tab of its own and leads to another site. One that leads to the Mac's Paper Plane does nothing here. "Ask AI" opens the provider's page with the question, or copies the question where a provider has no address for it. The person presses Send: the Mac's own pressing isn't here.
- **A link from another app opens its page at once** (`BrowserModel.arrives`, since 2026-12-29; iOS sends them only to the [default browser](#default-browser)): in a tab of its own, in the Space a Flight Path says, never among private tabs, and whatever sheet or box of Aere's is open goes first, as do iOS's for sharing and printing. The address is loaded as if it was typed: http is tried as https first, and with ad blocking on it loses what only follows the person around. Only http and https (`PhonePageRules.isFromOutside`).
  The first run makes way for it and doesn't come again; if a Mac has put Spaces into iCloud, they are offered another time Aere is opened. While Spaces are just coming in the page waits for them, 8 seconds at most. Handoff goes the same way.
- **Handoff, both ways** (`PageHandoff`; the Mac's `Handoff.swift`): the page on screen is offered to the person's other devices, never a private one, never a local address, never a name and password in it. The activity is Aere's own, so Aere opens it where it is installed and the ordinary browser elsewhere.
- **A Space or folder is shared as the Mac's own file** (`PhoneShare`, `SpaceSharing`; the format, its limits and its checks are the Mac's `SharedSpace.swift`): "Share" in the menu of its tile or row gives a web page or Markdown to iOS's share sheet, or copies the links. Nothing of a feed is in it, a pinned tab is in it as it was pinned (not the page the person went to from there), and private tabs have no such menu.
  A file from somebody else comes out of Files or a message ("Open in Aere Browser", a copy that goes once it is read) or as a page's download. The person is asked before anything is added, after the first run when they got Aere for it: a Space becomes a new one, a folder is pinned in the Space that is open, a Mac's Split View becomes tabs in Today.
- **Shortcuts and Siri have the Mac's six actions** (`PhoneIntents`): Open Space, Open URL in Space, New Tab, Search Tabs, Create Note, Summarise Current Page (it asks "Ask About Page", so it needs Apple Intelligence). None sees or touches a private tab. Apple's review refuses the names of its products in what is written there for Siri.
- **A Focus can show a Space** (`AereFocusFilter`, `PhoneSidebar.follow(focus:after:)`; in iOS's Settings ▸ Focus ▸ Add Filter): when it ends the person is back where they were, unless they went somewhere else meanwhile. With private tabs on screen only the Space behind them changes. The Mac's "Mute Other Spaces" isn't here: iOS gives an app no way to mute a page.
- **Spotlight finds pinned tabs, Favorites and notes** (`SystemSearch`, `PhoneFinding`) once Settings ▸ Search turns it on: names and addresses, never a note's text, nothing of private tabs or feeds, and never a name and password in an address. Turned off, all of it goes.
- **Dragging** (`PhoneSidebar.drop`, `dropPlace`): a tab goes between two others, into a folder, or over Today's heading, which pins or unpins it (with the same Undo as Unpin). Nothing moves before the finger lets go: a line, or an
  outline around a folder, shows the place, and no place is shown where it can't go. A folder stays in its part of the Space, a feed folder keeps its own order. What travels can be read by this app only. VoiceOver has Move Up and Move Down.
- **What is open on the Macs is a list under Today** (`PhoneOpenTabs`, `DeviceLists`), and what is open here is one there. A press opens the page here; no list
  opens or closes a tab anywhere. Search offers up to two of them. Settings ▸ Sync ▸ Open Tabs turns it off for this phone. The rules are [sync's](sync-design.md#open-tabs-2026-12-25).
- **The same rules as the Mac, not similar ones.** What counts as an address, which row is first, what may go to a search engine, how two
  changes of one tab meet: the Mac's own files, by link.
- **Each profile has its own website data** (`WKWebsiteDataStore(forIdentifier:)`), and search offers only the tabs and History of the profile
  the person is in.
- **Sorting is Apple's model on the phone** (`PhoneSorter`): the Mac's planner, prompts and checks (`TidyTabsPlanner`), fed with titles, hosts and the names of their folders and nothing else. It starts only
  with a press, isn't offered on an iPhone without Apple Intelligence, and what it says is applied only if nothing in Today moved meanwhile. It moves
  tabs, never closes one, and Undo puts all of them back (`PhoneSort`). The new folders stay closed, except the one with the page on screen. The Mac's first step for long lists, sorting by meaning,
  needs a second model that the phone app doesn't have.
- **Ads and trackers are blocked with rules that come finished** (`PhoneBlocking`), on from the first start. The Mac loads the filter lists and converts them itself with AdGuard's SafariConverterLib. That package is under the GPL v3 without an exception for the App Store, whose terms the GPL doesn't allow, so it must never be linked by the phone app. Instead `phone/FilterRules`, a small tool with the Mac's own converting code (`FilterListConversion.swift`, `FilterLists.swift`), makes the rules, has WebKit check them, and `.github/workflows/filter-rules.yml` puts them on the branch `filter-rules` every day: an index, and the rules in parts named by their hash. The lists stand beside them there, as their licences ask.
  The phone asks raw.githubusercontent.com for the index every day, without cookies, only while the app is open and not in Low Power Mode: which of the app's scripts a page gets, and with what words, is in it, and YouTube changes often. **No script is ever downloaded:** the code is in the app (`ScriptletCatalog`), the index only names it, and a name the app doesn't know is left out. That keeps to App Review 2.5.2 (no downloaded code that changes what the app does), so it has to stay so. The parts it doesn't have are loaded every three days (mostly all with rules that block, some 2 MB on the way: a new exception is in each of them). While it has no rules at all it asks at once, also in Low Power Mode. After a failure it waits, from a minute up to six hours; without any rules, when not even the index could be had, it never waits longer than a minute, and it asks again by itself while the app is open. An answer like 503 isn't a failure yet: GitHub's caches often have no connection free for a file that is new to them (seen on the first day), so the same file is asked for three more times within some 12 seconds, and a try that brought a part doesn't make the pause longer. Every other start finds WebKit's compiled rules in a moment, and the first page waits half a second for them at most. New rules take over once all of them are there. The lists are the Mac's that are on by default, but for Peter Lowe's, whose licence allows no such use, and there is no choice of lists. No list or rule is inside the app. A change of the files' form needs a new `format` (a folder of its own on the branch), or apps that are out lose their updates. GitHub limits downloads, so before the App Store the address (`PhoneBrowser.adRules`) has to be one of our own, with GitHub behind it at first; it stays in the apps that are out.
  Looked at and left (2026-12-25): uBlock Origin Lite through `WKWebExtension` (the same WebKit rules with more in between, GPL v3), a VPN or DNS filter (Apple doesn't allow it for this, and it can't see into pages), Brave's adblock-rust on the phone (MPL, but its converter turned 526 of 626 `#@#` exceptions around on the real lists).
  One of the scripts is Aere's own (`ScriptletCatalog.own`, only in the phone's rules): `aere-youtube-no-wait`. With its ads gone, YouTube's server still told the player to wait as long as they would have been, 4 to 24 seconds of black, unless the request says what uBlock Origin's list has the computer's page say. It covers m.youtube.com, not YouTube's videos inside other sites.
- **What a page gets is decided for its site, before it is loaded** (`PhonePageBlocking.prepare`, from `decidePolicyFor`): WebKit's rules without those that hide something on other sites, the scripts its ads need, and an address without what only follows the person around. Rules are changed only where they differ, never all of them in the middle of a load (the Mac's lesson).
- **How much was blocked isn't shown, as it is on the Mac:** WebKit only tells that through a call Apple doesn't document.
- **Cookie banners are only ever rejected, never accepted**, by the Mac's own script (`CookieBannerScript`), which asks before it presses anything.
- **Light and dark** (`PhoneAppLook`, `PageTurning`): Settings ▸ Look has System, Light and Dark for the app, and "Websites Match" (on) for the pages, also those made in only one look.
  System in Settings is the device's own look, and follows it while a page is open. "Look" in "…" has the same three for one site (since 2026-12-29; before, "Dark Appearance Here" was hidden under More and knew only two): System, as the app is, or Light or Dark, whatever the app does, also where the site itself asks to stay light (apple.com). All of it changes where the page is, without a reload.
  What the app paints around a turned page (the clock's ground, the color above it) goes through `PhoneLookScript.seen`: a page only knows its colors without the filter. [How a page is turned](page-look.md#on-the-iphone).
- **What the person chose for one site** counts for all of its hosts, in this profile, on this phone (`PhoneSites`). Turning ad blocking off in Settings turns it off everywhere; a site's answer about banners stands above Settings, as on the Mac.
- **A feed folder is this phone's** (`PhoneFeed`, `PhoneFeeds`): sync leaves it out, as it leaves out the Mac's, so it goes on in another Space when a Mac deletes its own. It is asked over https only. What the person takes out of one is an ordinary tab that doesn't come
  again. What was opened stays when the feed drops it, until the folder has 25. Feeds are asked when the app comes to the front and half an hour has passed.
- **A keyboard** (2026-12-29, `PhoneKeys`, `HardwareKeys`). The keys are the Mac's own, for all that the phone has too; `KeyTests` compares the two. Safari's ⇧⌘] and Chrome's ⌥⌘→ go to the next tab as well, without being in the list (`PhoneKey.familiar`). An iPhone doesn't list them while ⌘ is held, as an iPad does, so Settings ▸ Tabs has "Keyboard Shortcuts" while a keyboard is there.
  - ⌘W closes what is in front first: the search, a sheet, a page over a pinned tab, then the tab. Esc does the same, but never closes a tab of the list, and the page gets it when nothing of Aere's is there to close. Where something is written it only ends the writing first: in a sheet, and in a page over a pinned tab, whose words would be gone with it.
  - ⌘D pins the tab in front, or the row that is picked in the list, and unpins it again; what went can be undone. A page over a pinned tab has to become a tab first.
  - In the search ↑ goes away from the field and ↓ back to it (the best row is right above it), Tab takes the site whose word is written, Return opens the marked row. In the list of tabs the arrows go through tabs and Spaces.
  - A page is moved with Space and the arrows at once: it is given the keys when it comes on screen (`giveKeys`), but only with a keyboard there. Reader has the same keys of its own (`ReaderKeys`), and Ask About Page has its field ready.
  - The keys are invisible buttons (`BrowserKeys`), gone while a sheet or a box is there, or its own fields would miss them; iOS's question over a sheet has Esc for itself (`asksInSheet`). ⌘, is a command of the scene (`SettingsKey`), since iOS would open its own Settings with it. Over locked private tabs only the way to other Spaces works.
- **Another app opens only after a press and a question** (`PhonePageRules.answer`; a script may do it for three seconds after a tap, as "Launch Meeting" does), one question for each press. (A link pressed with a hardware keyboard is no touch, and looks like a script's: that one doesn't open another app.) A link to
  another site is loaded by Aere itself (`isLeft`), since iOS would open that site's app. `file:` never opens.
- **The address in the bar is the page's that is there**, never one that was only asked for (`TabPage.refresh`), and it never goes away: while the person
  reads, the bar shrinks to it, and another page brings the whole bar back. The page can draw behind it but not over it.
- **Pulled down from its beginning, a page is loaded again** (`PagePull`; [how it looks](iphone-look.md#aere-browser)). WebKit's scroll view does the pulling, so whatever takes a finger for itself keeps it: a list inside the page, a map, a website's own way of doing this. One that says `overscroll-behavior: contain` or `none` is left alone.
  iOS's own refresh control was there before, and nobody noticed: it needs about 300 points of finger, more than a third of the screen (measured 2026-12-25, also without any of our code). This one needs about 150.
  While it is pulled the page stays at its beginning for WebKit and is only drawn lower (`sublayerTransform`), so a header that is pinned to the top comes along and the site's scripts hear nothing. A page whose whole content is a list that scrolls inside it (many web apps) keeps the finger: only that list springs back.
  A page over a pinned tab goes when it is pulled down, so it isn't loaded again. Neither is one while a part is being hidden, a question about it is open, or Find in Page is. A page that couldn't be loaded tries again the same way. Reader doesn't have it, and VoiceOver has Reload in "…".
- **What a page pins to its edges stays clear of the clock and the bar** (`TabPage.keepClear`: WebKit's `obscuredContentInsets` and the scroll view's own inset, always both).
- **The whole screen on an iPhone Duo.** iOS would keep a strip beside the page for the clock, Wi-Fi and battery. Sanskar wants that width for the page (2026-12-24), so the app turns the strip off (`withoutStrip`) and hides the
  clock while a page is there (`BrowserStageView.wantsClock`). Both are needed: without the clock only, the strip stays and is empty, without the strip only, the clock has a row of 82 points above the page. Closed, the clock comes back with the tabs. Pulling down from the top opens iOS's own things as ever.
- **Open and on its side, the tabs stand beside the page or go away** with the bar's first button, and the page has the whole width (`showsSidebar`). "Desktop Websites" in "…" asks sites for what a computer gets (`wantsDesktop`). It counts for every site, only on an iPhone Duo and only while it is open. Folding loads nothing: what is written on a page would be gone.
- **The corner.** A closed iPhone Duo has its camera in one corner (`duoCamera`; an open one names none). A page starts at the very top of the screen, and what its header has in that corner
  moves beside it (`PhoneCornerScript`: the header gets a padding on that side, so its color goes on to the edge; what is placed by its distance to the edge is
  shifted, and what stands beside it goes just as far). Only the rows beside the camera make room, and only things to read or press move, not pictures. Pages it
  can't do that for (text from edge to edge, a grid of buttons, a header that would get too tight on the closed Duo) start below the corner, as
  `TabPage.isCornerFree` says, and the color they start with goes on up to the edge (`topGround`). A second row that is too full starts below the corner by
  itself, and the one above it stays beside the camera. Rows are tried first, then single buttons, and at the end the header must have no more things on top of
  each other than before. A new page keeps the old one's place and colors until its script has said something, because the old one is still to be seen then. WebKit has no word for such a corner (checked 2026-12-23), so this is a script, in a world of its own that the page can't reach.
  The shared corner classifier clusters tight status glyphs within 24 pt instead of unioning every frame on that side, so a closed Duo's status row is not treated as edge-anchored beside its separate camera cutout; the camera stays `duoCamera`, the page stays edge-to-edge and only the header icons move (`PhonePolishTests.testClosedDuoCoverCameraIsNotSwallowedByStatusClustering`).
- **The line that is read stays where it is** when an iPhone Duo is folded or unfolded, an iPhone turned, or the tabs come beside the page (`PhonePlaceScript`). WebKit keeps the distance from the top, which is another part
  of a text that has fewer lines now. Until the person goes on, the script keeps the line it had first, so folding back finds the exact place.
- **A page hears about the size it really has** (`PhoneSizeScript`). In an app's web view WebKit says `resize` too early, while the new width still goes with the old zoom, and nothing once it is right ([170595](https://bugs.webkit.org/show_bug.cgi?id=170595), [267545](https://bugs.webkit.org/show_bug.cgi?id=267545); Safari doesn't have this). A page made for computers, 980 wide, heard 667 when the tabs came and 1440 when they went (measured on the open iPhone Duo, iOS 27.3): old portals give their frames that size, and one of 1440 keeps the page that wide for good. The script keeps such a `resize` from the page, and any while the width still moves or two fingers zoom, waits until the size stands still, and says it then. Pages made for phones have no zoom to go wrong and hear WebKit's own at once. While a page is still loading WebKit keeps the old zoom, and one that measures itself then stays too wide whatever it hears: once it is there, its sides are cut off for some 33 ms, it hears its real size, and gets them back (`mend`, once for each page, only if its width changed that early).
- **A site's icon** (`PhoneIcons`) is what the open page declares, or what its start page does when nobody has opened it here yet (asked over https, without cookies, only for tabs the person has). The Mac's own code picks,
  fetches and decodes it (`SiteIconCandidates`, `SiteIconFetch`). "www." and "m." are the same site, and one that names no large icon is asked for its `apple-touch-icon.png`. A site that only leads to a sign-in gets the icon of its family (its sign-in page under the same domain, or the domain itself; never one where strangers have their sites, such as github.io), and Google's apps get theirs from gstatic.com. Icons are kept for each profile and go when its website data or History is cleared; until one is there, and where a site has none, its letter stands there. A page can't send the app into the person's own network.
- **On its side an iPhone keeps both ends free, the page only the one with the camera** (`WebRoom.withoutFreeEnd`).
- **The clock follows the page.** iOS draws it for a light or dark phone. When the page is the other way round, an empty window over the app asks for the other
  one (`ClockWindow.swift`), because SwiftUI has no say in it.
- **Only what Apple documents.** The Mac app uses WebKit calls the App Store doesn't take; nothing here may.
- **On an iPhone whose clock has the whole top row** the page starts below it, and its first color goes on up behind the clock. The same script says which one, and changes nothing.
- **A box for a name and password** (routers, office pages) comes only for the site that is open, names it, and says when the way there isn't private. Aere doesn't write the answer down; WebKit has it until the app is closed.
- **Another app opens only after the person's press and a question**, also when a hidden frame asks for it, as many "Join" buttons do.
- **In iOS's own question boxes what matters is in the title.** The words below it are always iOS's grey and a destructive button is always red, both hard to read on dark glass, so buttons there have no such role and are ink (`inkButtons`).
- What stays as iOS has it: "Save Password?" comes over the second box after a wrong password, since iOS offers it as soon as the first box is gone and doesn't ask the app; and with the largest text a box scrolls inside, because an app can't set its text size.
- iOS's box for Find in Page starts empty each time: with the old word in it, iOS writes the new one behind it.
- **A page's own Print button** (`window.print()`, `PagePrinting.swift`) opens iOS's print sheet. WebKit has nothing documented for it, so Aere puts its own `print` in the page's world. As in Safari on an iPhone, the script goes on at once; a window that closes itself right after (`print(); close()`) stays until the sheet is gone. iOS prints only whole pages, so a frame is printed from a copy without its scripts: what was typed or drawn in it isn't there. A PDF in a frame is printed as the file it is. A page that prints without a press waits longer and longer (`PagePrints`, the Mac's).
- http pages are tried with https first (`preferredHTTPSNavigationPolicy`), and say "Not private" when that didn't work.

## Default browser

Aere isn't in iOS's list of browsers yet, on TestFlight or anywhere: iOS offers only apps signed with `com.apple.developer.web-browser`, which Apple grants on request. No switch in the app, in App Store Connect or on the iPhone replaces it.
[Apple's rules](https://developer.apple.com/documentation/xcode/preparing-your-app-to-be-the-default-browser), read 2026-12-29:

| Apple asks for | Aere |
|---|---|
| `http` and `https` in the Info.plist | Since 2026-12-29 (`CFBundleURLTypes`) |
| No `UIWebView` | WKWebView only |
| On launch: a field for an address, a search, or bookmarks | The tabs with New Tab and Favorites, or the last page with its address |
| A link goes straight to its page and shows what the site has | `BrowserModel.arrives`. Ads and trackers are blocked from the start, which the person can turn off, for one site too |
| No universal links for domains of one's own | None claimed |
| Not in the Info.plist: all photos, location always, HomeKit, Bluetooth always, Health | None (a test looks: `theAppCanBeTheDefaultBrowser`) |

The Account Holder asks with [Apple's form](https://developer.apple.com/contact/request/default-browser-entitlement/).

**Once Apple has granted it, not before** (signing fails with an entitlement the App ID doesn't have):

1. Turn the capability on for the App ID `com.sanskarthapa.Aere-Browser-iPhone`.
2. Add `com.apple.developer.web-browser` = `true` to `phone/Aere Browser/Aere Browser.entitlements`. Passkeys and service workers in pages come with it.
3. Give Settings a row that leads to iOS's own choice (`UIApplication.openDefaultApplicationsSettingsURLString`).
4. Upload to TestFlight, choose Aere in iOS's Settings ▸ Apps ▸ Default Apps ▸ Browser App, and press links in Mail and Messages: with Aere closed, in the background, with a sheet open, over private tabs, and before the first run. Handoff from Safari has to open one tab, not two.

## How it works

    BrowserModel ─ which page is on screen, which are kept ready ─▶ TabPage (WKWebView)
         │
    PhoneBrowser ─ PhoneSidebar (Spaces, tabs: a plain value)
         ├─ PhoneStore (SQLite: sidebar, sync's records, History)
         ├─ PhoneSearch (the rows)
         ├─ PhoneBlocking (ad rules, banners) ─ PhonePageBlocking, one for each TabPage
         └─ PhoneSync ─ SyncLedger, SyncJoin (the Mac's) ─ CloudKitSyncTransport (the Mac's)

- `PhoneSidebar` is a value: each change makes a new one, which is saved a second later and compared with sync's records two seconds later.
- Six pages are kept ready, and with them the ones that opened them: a window to sign in with has to find its opener. Every other one keeps its place, how far
  it was scrolled and what is behind Back (`interactionState`), in files of their own (`Places`, in no backup: what was typed into forms is in there too), so also when iOS ends the app. Deleting History deletes these too. What a form led to is loaded again, never sent again.
- **A link to another site opens over a pinned tab** (`PhoneFold`, by [the Mac's rule](space-keys-archive-pinned-peek.md)), which stays where it was. The bar has × and "Open as a Tab"; pulled down, or with Back from its first page, it goes too.
  It is a tab in Today from the start, which the list doesn't show until it is one (`BrowserModel.folds`): if the app ends meanwhile, it is simply there. One that was put away can be had back by holding +. A sign-in that began with the link and comes back to the pinned site ends in the pinned tab.
- **Two pages beside each other** on an open iPhone Duo (`PhonePair`): a tab dragged onto the page, or "Open Beside" in its menu. The bar is over the page that was touched last. The line between them goes to 40, 50 or 60 percent, and closes one of them at the edge, as "One Page" in "…" does.
  A pair belongs to its Space: another tab is shown alone, and either of the two brings both back. Closed, the phone shows the one the person was in. In a phone that is half open the bend is between them. Pairs are gone when the app ends, the tabs aren't.
  Each page keeps its card (`PhoneCards`), so what stays slides and grows. `BrowserModel.page` is the page the bar is for; `onScreen` is all that can be seen, and only a page with nothing over it may ask something (`isInFront`).
- **A site's own search** (`PhoneSiteSearch`): "yt" and a space puts the site into the search field, and what follows is searched there; ⌫ before the first letter takes it out again. "yt sailing", typed or pasted whole, has the site's search first and the web's below it. The words are the Mac's (`SiteSearchEngine`), the same five until the person changes them, here (Settings ▸ Search ▸ Site Searches) or there.
- **Hide a Part** ("…" › More › the site, `PhoneParts`): what is pressed on the page is crossed out in red and gone, until ✓. Undo brings the last one back, "Show Hidden Parts" all of those on the page.
  A clear element over the page takes the finger, so the site hears nothing of it and still scrolls. What is hidden is the largest thing that looks like what was pressed: a box that lies over the page goes whole, and the page can be scrolled again. A part with a name of its own (an id, or a bar that stays in place) is hidden on all of the site's pages, any other only on that page.
  Kept for each site on this phone only (Touch-ups don't sync), in a private tab until it closes, and forgotten with the website data. The rules are in the page before it is drawn (`PhonePageBlocking.prepare`).
- **Ask About Page** ("…", `PageAsk`, `PhoneAsker`; only with Apple Intelligence, never in a private tab): the bar grows into a card with the page in three points and a field for a question. Apple's model on the phone reads it, with [the Mac's prompts and checks](m16-summarise-ask.md); of a long page four pieces for the points, and for a question those that match it.
  An answer counts only with a sentence of the page behind it, else "The page doesn't say." Pressed, that sentence is underlined on the page (`PhoneQuoteScript`; the page itself isn't changed). Nothing is kept: another page, another tab or × ends it.
- **Files** (`PhoneFiles`, `PageDownloads`, `DownloadsScreen`; "Downloads" in the gear menu) stay in `Arrived` in the app's own folder, in no backup, until the person deletes them. One that arrives opens by itself in iOS's viewer, once nothing else is in front; several at once only say so.
  - **Pausing and going on** works as on the Mac (docs/features/download-pause-retry-2026-12-13.md): Aere asks for the rest itself (`Range`, `If-Range`), and what isn't all there is never under the file's name. What a form gave, or a page made itself, can't be asked for again.
  - iOS stops them about half a minute after the app is left, and an offline phone stops them too: they go on by themselves, and stop trying after a few times without getting further until the person comes back to the app.
  - **A private tab's file** is in no list and in the folder that iOS empties: shown once, and gone when it is put away.
- Sync asks when the app comes to the front and every five minutes; a push only makes it sooner.

## Code

| Part | Where |
|---|---|
| The screens | `phone/Aere Browser/`, project `phone/Aere Browser.xcodeproj` |
| What it looks like, shared with Aere Agents | `phone/Shared/` |
| Everything else (builds on Linux) | `phone/BrowserKit/Sources/AereBrowserKit/` |
| The Mac's own files | relative links in `phone/BrowserKit/Sources/AereBrowserKit/Mac/`, never copies |

A shared Mac file says so in its header. It may import only what both systems have, and use nothing of the Mac app that isn't linked too. What
the few names stand for that aren't linked (the Mac's `AIService`, for one) is at the end of `PhoneSorter.swift`, `PhoneBlocking.swift` and `PhoneSites.swift`. Files that need WebKit, Apple's model or a server are left out on Linux
(`onlyApple` in Package.swift).

## Tests

    cd phone/BrowserKit && swift test    # Mac or Linux: sync with a pretend iCloud, a lost sidebar, search, History, what a page may do
    xcodebuild -project "phone/Aere Browser.xcodeproj" -scheme "Aere Browser" -destination 'generic/platform=iOS Simulator' build

Pictures of one screen without touching it (Debug builds), with a pretend iCloud and real pages: `xcrun simctl launch <device>
com.sanskarthapa.Aere-Browser-iPhone -demo YES -page tabs`; also `page`, `fold`, `pair`, `work`, `search`, `settings`, `history`, `join`,
`folders`, `sorted` and `ask` (with made-up answers; `-model YES` asks the real model for both, which the simulator borrows from the Mac), `feed`. `private`, `space`, `closed` and
`many` (100 tabs with long names) are there too, and `-open <address>` opens a page. The simulator can neither translate nor show a small video window: `-translation made-up`
and `-smallvideo made-up` stand in for iOS's.

Sync without iCloud (Debug builds): `-sync-practice-cloud <folder>`, the same folder as a Dev Aere on the Mac with `--sync-practice-cloud=<folder>`, or a second
simulator. Files with these names in it switch it while the app runs: `offline`, `signedout`, `full`; and from the next start on `account2`, another Apple Account with a copy of its own. A folder `rules` in it, made with the next command, takes the place of the ad rules everybody gets. What is practiced with has a folder of its own on the phone.

Pulling down: the same server's `pull.html` counts how often it was loaded, in its title too. `?kind=` makes it `short`, `inner` (a list that scrolls inside), `contain`, `own` (does it itself), `fixed` (a header that stays) or `wide` (made for computers), and `&wait=3` lets it take three seconds.

A page's own Print buttons: the same server's `print.html`, with `?itself` or `?often` for one that prints by itself.

A page whose parts get their size from a script, as old portals do: `tools/phone-pages/serve.py`, then `http://127.0.0.1:8737/sizes.html` in the simulator. It says "Fits" or "Wrong size" as its title, and the server prints every size it heard about.

The ad rules by hand, checked by this Mac's WebKit (a few minutes): `swift run --package-path phone/FilterRules -c release FilterRules <folder>`.
