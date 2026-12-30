# Settings

The Settings window (⌘,) since 2026-12-21: one window size, a sidebar with thirteen sections in groups, search, and on top of a page a small moving picture that shows what the row you point at does. The owner picked this layout ("Picture on top") from three mockups; the design is in [settings-redesign](../design/settings-redesign/README.md).

## The window

- The window belongs to AppKit, not to a SwiftUI `Settings` scene: a scene sizes its window from the content and fights a view that sets the frame (#497). `Settings { EmptyView() }` is only there because `App` needs a scene; "Settings…" (⌘,) is a `CommandGroup(replacing: .appSettings)`.
- `AereSettingsWindowController` (`Features/Settings/AereSettingsWindow.swift`) owns one AppKit window. Its size is the same for every page: 900 × 700 pt to start, 900 × 640 at least (every section shows in the sidebar), smaller if the screen is. The person may make it larger, by hand or with the green button; the last size is kept (`aere.settings.windowSize`). Tab goes from the search field through the sections and on to the page.
- `AereSettingsTabsView` (`AereSettingsTabs.swift`): the sidebar (`SettingsSidebar.swift`, 228 pt), the back button and the page's name, the picture panel, and under it the page in its own scroll view (`aere.settings.pageScroll.<id>`). A switch crossfades, at once under Reduce Motion; the window never moves.
- **Search** (`aere.settings.search`, ⌘F): lists every single setting that has all the words, in any order, in its label, note, group, section or picture; those with them in their label come first. It also finds search keywords, shortcuts, and the agents and services on the agents page by name. Choosing one opens its page, scrolls to the row and lights it up. Esc or × clears it, and so does opening Settings again.
- **Back** (`aere.settings.back`, ⌘[): the page before.
- Section ids are the tab ids: `aere.settings.tab.<id>`, page `aere.settings.page.<id>`. A stored `aere.settings.selectedTab` from before the redesign opens the section that took its place.

## What is where

| Group | Section (id) | Settings |
|---|---|---|
| | About & Updates (`about`) | Version, Check for Updates, check and install updates automatically, offer to report problems, Report a Bug |
| Browser | General (`general`) | Default browser, import, profiles, welcome tour, daily backup and backups, Handoff, Spotlight |
| | Sync (`sync`) | Only in a copy of Aere that can sync: [sync](sync-design.md). The switch, what syncs, the person's Macs, deleting the copy in iCloud |
| | Appearance (`appearance`) | Look, websites match, sidebar on the right, sidebar width, New Sketchbook button, reduce motion, smoother scrolling |
| | Tabs & Spaces (`tabs`) | Archive Today tabs after, put unused tabs to sleep, Reading List, Flight Paths |
| | Search (`search`) | Search with, suggestions, Ask AI with, search keywords |
| | Shortcuts (`shortcuts`) | Every shortcut |
| Web | Privacy & Security (`privacy`) | Ads and trackers, filter lists, cookie banners, tracking in links, HTTPS, locking private windows |
| | Passwords & Addresses (`passwords`) | Saved passwords, sites that never save, known data breaches, a note that passkeys don't work yet (2026-12-22; it goes when Apple grants the entitlement, `docs/roadmap.md`), offer to save and fill addresses, saved addresses |
| | Media & Downloads (`media`) | Floating video, auto-play, ask where to save |
| | Websites & Extensions (`websites`) | Notification requests, always-translated languages, developer bar, all websites (its own page, `websiteList`), extensions, web apps |
| Smart help | On-Device AI (`ai`) | The master switch and each feature |
| | AI Agents (`agents`) | The master switch, your agents, keys, what agents can do, More |
| | Plugins & Skills (`plugins`) | What each agent has for all of its chats, its marketplace, and what of it is on ([agent-plugins.md](agent-plugins.md)). Its marketplace (`pluginMarket`) and a plugin (`plugin`) are pages of its own that search doesn't list (`isSearched`) |
| | Your Machines (`machines`) | Finding and connecting other Macs, whose projects, chats and local sites then open here and this one's there, and Stay reachable ([your-machines.md](your-machines.md)) |

"Check for Updates" is the menu's command, also here.

- **Block ads and trackers** switched off here (or in Onboarding) covers every Space, also those made later (`ContentBlockingSettings.setEnabledEverywhere`, meta key `content_blocking_new_spaces_off`). A Space's own switch stays per Space and does not change what new Spaces get.
- **⌘W with Settings in front** closes Settings, not a tab of the browser window behind it (`AereAppController.closeTabOrFrontWindow(keyWindow:)`). With no browser window open, the page items of the menu bar are off.

## Lists and websites

Whatever Aere keeps has a plainly named row in Settings ([managing things](../design/managing-things.md)). A button that opens a list opens it in the front browser window that isn't private, or in a new one (`AereAppController.showFromSettings`).

**All websites** (`WebsitesSettingsView`): every site with a saved answer or with data on this Mac, per profile, with a search over names and answers ("camera", "zoom"). Sites with an answer come first. Each answer can be changed or removed (with Undo); "Delete Its Data…" and "Forget This Site…" ask first.

- Removing an answer means that the site follows Settings again, or asks again.
- Taking the camera or the microphone back also stops it in open pages at once. WebKit has no such thing for the location, so Aere says that an open page keeps it until it is reloaded.
- Forget This Site also takes what agents may do there, in that profile and in the hidden Agent profile (so it goes for every profile). Grants of the person's other profiles stay, and a running agent's next call asks again.
- Clearing beats Undo: after Forget This Site (or Clear Browsing Data, for notifications) an Undo from before brings nothing back.
- Opening the page stores nothing and creates no website data store. The agents' profile and private windows are not listed. Sites that never save a password are under Passwords & Addresses.
- `WebsiteAnswers` holds the kinds of answer and their words: a new kind is one case there.

**Lists** (`Design/KeyedItemList.swift`) pick a row the same way everywhere: click or Tab, arrows, Return opens or edits, ⌫ removes, right-click for the rest, and only while the list has the keyboard. After a removal the keyboard goes to the neighbour of the same kind. Undo shows in the window where it happened, and stays when the section changes.

## How a page is made

`SettingsForm.swift` has the parts: `SettingsRowView` (label, note, play mark, controls), `SettingsGroupView` (the card with hairlines between rows) and `SettingsFormView` (groups under their titles, one column). `SettingsRows.swift` and `AereSettingsPane.swift` make the rows of the plain sections; the AI, agents, shortcuts, search keywords and websites pages keep their own logic and use the same rows. To add a setting: add its row to a section, and, if it needs a picture, a `SettingsTutorial`. Search finds it by itself.

Colours and sizes are in `Design/AereTheme+Settings.swift` and `SettingsMetrics`; the flat hand-drawn buttons, switches and menus in `Design/ScribbleFlatControls.swift`.

## The pictures

- `SettingsTutorial` (29): title, caption, steps. The steps name the real shortcut, also after it was changed.
- `Pictures/SettingsPictureKit.swift` is the drawing kit: small windows, tabs, pointers and keys as Core Animation layers in a 320 × 190 space. A part says where it stands in the finished picture and how it moves (`PictureMoment`). `SettingsPictures+Browser/+Web/+Help.swift` draw them.
- `SettingsPicturePanel` is 212 pt high whatever it says: if it grew, the rows would move away from the pointer. It shows the page's first picture, then that of the row the pointer rests on for 0.12 s, the keyboard is on, or whose play mark was pressed. A row without a picture leaves it alone; a page without any has no panel.
- **Nothing runs when nobody can see it.** Core Animation plays the loop, so Aere has no timer or display link. The animations are taken off when the window is closed, hidden or covered, or the page has no panel, and held by the pause button (`aere.settings.picture.pause`).
- Under Reduce Motion (the Mac's or Aere's) the finished picture stands still and the pause button is gone.

## Tests

`SettingsTabsE2ETests`: `+Smoke` (which setting is where, ids, every page in light and dark), `+Adversarial` (the window), `+Lists`, `+PlainLabels`, `+Scrolling`, `+Pictures` (every picture has a row and its words fit; it follows the pointer and the keyboard; it stops when paused, hidden, closed or still; search and back), `+Details` (forms and messages scroll into sight, what menus say to VoiceOver, what search finds, Tab order, a page fading out). `testSettingsRedesignScreenshots` makes the pictures in `docs/pr-screenshots/settings-redesign/`; it runs with `TEST_RUNNER_AERE_SETTINGS_SHOTS=1`. `+Playtest` has ⌘W, ad blocking in later Spaces and the menu bar with no window. Unit tests: `WebsiteAnswersUnitTests`, `KeyedItemListUnitTests`.

Never tried by a test: VoiceOver speech, hover, smoothness on a real screen, real Sparkle and default-browser calls.
