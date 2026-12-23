# Settings

The Settings window (⌘,) since 2026-12-21: one window size, a sidebar with twelve sections in groups, search, and on top of a page a small moving picture that shows what the row you point at does. The owner picked this layout ("Picture on top") from three mockups; the design is in [settings-redesign](../design/settings-redesign/README.md). Everything under "Before the redesign" below is how it was, kept for the reasons it gives; where the two disagree, this part is right.

## The window

- `AereSettingsWindowController` (`Features/Settings/AereSettingsWindow.swift`) owns one AppKit window. Its size is the same for every page: 900 × 700 pt to start, 900 × 608 at least (every section shows in the sidebar), smaller if the screen is. The person may make it larger, by hand or with the green button; the last size is kept (`aere.settings.windowSize`). Tab goes from the search field through the sections and on to the page.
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
| | Appearance (`appearance`) | Sidebar on the right, sidebar width, New Easel button, reduce motion, smoother scrolling |
| | Tabs & Spaces (`tabs`) | Archive Today tabs after, put unused tabs to sleep, Reading List, Flight Paths |
| | Search (`search`) | Search with, suggestions, Ask AI with, search keywords |
| | Shortcuts (`shortcuts`) | Every shortcut |
| Web | Privacy & Security (`privacy`) | Ads and trackers, filter lists, cookie banners, tracking in links, HTTPS, locking private windows |
| | Passwords & Addresses (`passwords`) | Saved passwords, sites that never save, known data breaches, a note that passkeys don't work yet (2026-12-22; it goes when Apple grants the entitlement, `docs/roadmap.md`), offer to save and fill addresses, saved addresses |
| | Media & Downloads (`media`) | Floating video, auto-play, ask where to save |
| | Websites & Extensions (`websites`) | Notification requests, always-translated languages, developer bar, all websites (its own page, `websiteList`), extensions, web apps |
| Smart help | On-Device AI (`ai`) | The master switch and each feature |
| | AI Agents (`agents`) | The master switch, your agents, keys, what agents can do, More |
| | Your Machines (`machines`) | Other Macs whose projects and local sites open here, letting them open this one's, agents that work while Aere is closed, the setup guide ([your-machines.md](your-machines.md)) |

No setting was added or removed, and no defaults key or control id changed. "Check for Updates" is the menu's command, now also here.

## How a page is made

`SettingsForm.swift` has the parts: `SettingsRowView` (label, note, play mark, controls), `SettingsGroupView` (the card with hairlines between rows) and `SettingsFormView` (groups under their titles, one column). `SettingsRows.swift` and `AereSettingsPane.swift` make the rows of the plain sections; the AI, agents, shortcuts, search keywords and websites pages keep their own logic and use the same rows. To add a setting: add its row to a section, and, if it needs a picture, a `SettingsTutorial`. Search finds it by itself.

Colours and sizes are in `Design/AereTheme+Settings.swift` and `SettingsMetrics`; the flat hand-drawn buttons, switches and menus in `Design/ScribbleFlatControls.swift`.

## The pictures

- `SettingsTutorial` (29): title, caption, steps. The steps name the real shortcut, also after it was changed.
- `Pictures/SettingsPictureKit.swift` is the drawing kit: small windows, tabs, pointers and keys as Core Animation layers in a 320 × 190 space. A part says where it stands in the finished picture and how it moves (`PictureMoment`). `SettingsPictures+Browser/+Web/+Help.swift` draw the 28.
- `SettingsPicturePanel` is 212 pt high whatever it says: if it grew, the rows would move away from the pointer. It shows the page's first picture, then that of the row the pointer rests on for 0.12 s, the keyboard is on, or whose play mark was pressed. A row without a picture leaves it alone; a page without any has no panel.
- **Nothing runs when nobody can see it.** Core Animation plays the loop, so Aere has no timer or display link. The animations are taken off when the window is closed, hidden or covered, or the page has no panel, and held by the pause button (`aere.settings.picture.pause`).
- Under Reduce Motion (the Mac's or Aere's) the finished picture stands still and the pause button is gone.

## Tests

`SettingsTabsE2ETests`: `+Smoke` (which setting is where, ids, every page in light and dark), `+Adversarial` (the window), `+Lists`, `+PlainLabels`, `+Scrolling`, `+Pictures` (every picture has a row and its words fit; it follows the pointer and the keyboard; it stops when paused, hidden, closed or still; search and back), `+Details` (forms and messages scroll into sight, what menus say to VoiceOver, what search finds, Tab order, a page fading out). `testSettingsRedesignScreenshots` makes the pictures in `docs/pr-screenshots/settings-redesign/`; it runs with `TEST_RUNNER_AERE_SETTINGS_SHOTS=1`.

# Before the redesign

The Settings window (⌘,) used to be one long General page plus Shortcuts and Site Search. It is now six tabs of related settings, drawn in Scribble, with the window sized to the selected tab and a crossfade between pages.

## Grouping

(2026-12-16: "no buttons that open Passwords or Addresses" below no longer holds. Every list a person can manage has a button in Settings; see "Lists and Websites" at the end.)

Approved by the owner on 2026-12-05 as listed below, including refresh rate under Browsing, the Reset Sidebar Width button under Appearance, and no buttons that open Clear Browsing Data, Passwords or Addresses from Settings.

| Tab (`aere.settings.tab.<id>`) | Page id | Setting | Control id | Key / store |
|---|---|---|---|---|
| General (`general`) | `aere.settings.page.general` | Search engine | `aere.settings.searchEngine` | `aere.searchEngine` |
| | | Make default browser (+ note) | `aere.settings.defaultBrowserButton`, `…defaultBrowserNote` | none (system call) |
| | | Import from another browser | `aere.settings.importButton` | none |
| | | Replay onboarding | `aere.settings.replayOnboardingButton` | none |
| | | Check for updates automatically (+ note) | `aere.settings.autoUpdateToggle`, `…autoUpdateNote` | Sparkle |
| | | Version | `aere.settings.versionLabel` | Info.plist |
| | | Build label (Dev only) | `aere.settings.buildLabel` | none |
| Appearance (`appearance`) | `aere.settings.page.appearance` | Sidebar on the right | `aere.settings.sidebarOnRightToggle` | `aere.layout.sidebarOnRight` |
| | | Show New Easel button | `aere.settings.showEaselButtonToggle` | `aere.sidebar.showEaselButton` |
| | | Always reduce motion | `aere.settings.reduceMotionToggle` | `aere.reduceMotion.always` |
| | | Reset Sidebar Width (new) | `aere.settings.resetSidebarWidthButton` | `aere.layout.sidebarWidth` (removed at default) |
| Browsing (`browsing`) | `aere.settings.page.browsing` | Match display refresh rate | `aere.settings.refreshRateToggle` | `aere.rendering.matchDisplayRefreshRate` |
| | | Picture in picture when leaving a video | `aere.settings.autoPiPToggle` | `aere.media.autoPictureInPicture` |
| | | Ask where to save each download | `aere.settings.askDownloadLocationToggle` | `aere.downloads.askWhereToSave` |
| | | (2026-12-13) Archive Today tabs after (12 hours / 1 day / 1 week / 1 month / Never) | `aere.settings.archiveTodayAfter` (extra picker row) | `aere.tabs.archiveTodayAfter`, `aere.tabs.archiveClockStart` |
| Privacy (`privacy`, page title "Privacy & Security") | `aere.settings.page.privacy` | Block ads and trackers | `aere.settings.contentBlockingToggle` | per-Space, `Workspace.contentBlocking` |
| | | Use extra ad and tracker lists (detail line `aere.settings.filterListsNote` names EasyList and EasyPrivacy; was "EasyList & EasyPrivacy" until 2026-12-13) | `aere.settings.filterListsToggle` | `ContentBlockingSettings` |
| | | Websites may ask for notifications | `aere.settings.notificationRequestsToggle` | `aere.notifications.allowRequests` |
| | | Offer to save and fill addresses | `aere.settings.addressesToggle` | `aere.addresses.offer` |
| Shortcuts (`shortcuts`) | (editor) | Key bindings | `ShortcutsEditorView` ids | `aere.shortcuts.custom` |
| Site Search (`siteSearch`) | (editor) | Keywords | `SiteSearchEditorView` ids | `aere.siteSearch.engines` |

Why: General is "the app" (default browser, search, import, updates, version); Appearance is how the window looks and moves (sidebar side, Easel button, motion, sidebar width); Browsing is how pages behave (rendering rate, PiP, downloads); Privacy is what sites and filter lists may do. Refresh rate is Browsing, not Appearance, because it changes how pages render, not the shell. The shared tabs avoid a lonely single-toggle page: the smallest has three rows. Shortcuts and Site Search keep their editors unchanged.

Not added: buttons that open Clear Browsing Data, Saved Passwords, Addresses, Content Blocking or Air Traffic Control. Those are in-window cards of a browser window; Settings has no window to host them, and opening one would need new routing. No setting was removed or changed in meaning; no defaults key changed. One new key, `aere.settings.selectedTab`. The one new control, Reset Sidebar Width, calls `AereSettings.setSidebarWidth(SidebarWidth.default)`, exactly what View ▸ Reset Sidebar Width does (disabled while at the default).

## Mechanism

- `AereSettingsPaneView(frame:group:)` (Features/Onboarding/AereSettingsPane.swift): one class, `Group` = `.all | .general | .appearance | .browsing | .privacy`. All controls exist in every group; a group adds only its rows (`rows`). `.all` is the original one-page pane (plus Reset Sidebar Width); tests host it directly and it is no longer shown in the app. `height(for:)` measures a throwaway pane via `plan(applying:reservingNote:)`.
- `AereSettingsTabsView` (AereSettingsTabs.swift): `pages` (id, short title, glyph, height, factory), `SettingsTabButton` per page (hand-drawn glyph over title; the chosen tab is a card with a checker shadow and a short red bar under its label; radio-button role, value "selected"). Pages hang from the 76 pt strip at their own height; the view clips.
- `select(_:animated:)`: stores the tab, adds the new page (alpha 0), then `NSAnimationContext.runAnimationGroup` (0.25 s, ease-out) fades old out and new in and animates `window.animator().setFrame` to the target (top-left fixed: `origin.y -= delta`). Completion removes the old page and sets the final frame. Instant when the view isn't in a visible window, Reduce Motion is on, or under the XCTest host. Render-server driven, so the display's rate; nothing runs when idle.
- Hook: `AereSettingsTabsView.transitionDuration` (seconds; nil = default). `isTransitioning` and `finishTransition()` are for tests and for a second press.
- Glyphs (Design/ScribbleIcons.swift): `.gear`, `.keyboard`, `.magnifier`, `.tabs` added; Appearance uses `.sidebar`, Privacy `.lock`.
- Memory: `AereSettings.selectedSettingsTab` / `setSelectedSettingsTab` (`aere.settings.selectedTab`, validated against `pages`; unknown = General). (Superseded by QA: the window is AppKit-owned, see the QA section; no SwiftUI scene sizes it, so there is no `preferredSize` workaround.)

## Tests

`SettingsTabsSmokeE2ETests` (10): `testEveryTabHasItsIdPageAndSelectedValue` (tab ids, radio role, "selected" value, page ids); `testEveryExistingSettingIsOnExactlyOneTab` (placement table, `.all` has nothing unplaced); `testSwitchingTabsResizesTheWindowKeepingTheTopLeft`; `testAnimatedSwitchPassesThroughInBetweenSizes` (0.8 s hook, an in-between height seen, top constant, final size, old page gone); `testReduceMotionSwitchesInstantlyEvenWithALongHook`; `testSelectedTabSurvivesReopeningAndRelaunch`; `testUnknownStoredTabOpensGeneral`; `testToggleOnAnotherTabPersistsAndBehavesAsBefore` (Appearance and Browsing toggles, relaunch with the same storage); `testResetSidebarWidthButtonOnAppearance`; `testEveryTabFitsInLightAndDarkAndSnapshots` (label walk on every tab in both appearances, snapshots `settings-tabs-<tab>-<light|dark>.png`).

Edits to existing tests: `ShortcutsSearchPiPSmokeE2ETests.testAutoPictureInPictureOnTabAndSpaceSwitches` opens the Browsing tab instead of General (the switch moved). Everything that hosts `AereSettingsPaneView` runs unchanged against `.all`.

Known failure not from this work: `PrintSaveSmokeE2ETests.testIncognitoPrintsAndSavesWithoutRecordingHistory` also fails on main f2a6c4b (`.checkForUpdates` in the incognito Command Bar list).

## Results (slot 2)

`SettingsTabsSmokeE2ETests` 10/10. Together, 72 tests across SettingsAuditE2ETests, ControlsAuditE2ETests, OnboardingSmokeE2ETests, UpdatesSmokeE2ETests, BuildIdentitySmokeE2ETests, ShortcutsSearchPiPSmokeE2ETests, SidebarLayoutSmokeE2ETests, EaselSidebarSmokeE2ETests, PerformanceBudgetE2ETests, PrintSaveSmokeE2ETests: 71 pass, 1 fails (the known PrintSave incognito failure above, which also fails in this worktree). Data stores left: 0. Snapshots `settings-tabs-<tab>-<light|dark>.png` reviewed: no clipping, strip aligned.

## Untested

Real on-screen animation smoothness and 120 Hz, hover states, VoiceOver, real Sparkle and default-browser calls (unchanged).

## QA

**The real scene.** The Settings window was a SwiftUI `Settings` scene hosting the tabs view through an `NSViewRepresentable`; a scene sizes its window from the content, which competes with the tabs view setting the window frame itself (animated or not). It could not be opened or verified in the test host, and `invalidateIntrinsicContentSize()` is no promise the scene asks again. Decision: replace it (lesson #497). `AereSettingsWindowController` (Features/Onboarding/AereSettingsWindow.swift) owns a titled, closable, non-resizable `NSWindow` with `AereSettingsTabsView` as content view; `AereAppController.showSettings()` opens it (the same window every time, re-selecting the stored tab, ending any animation first); `windowWillClose` ends a running switch. The App menu item "Settings…" (⌘,) is `CommandGroup(replacing: .appSettings)`; nothing else in the code opened Settings. Under the XCTest host / `--ui-testing` the window is ordered back, `NSApp.deactivate()` if needed, no `animationBehavior`, not restorable; a test session's teardown closes it. `Settings { EmptyView() }` remains only because `App` needs a scene. The window is not user-resizable (as Settings windows aren't); a window made smaller by code still ends at the selected tab's size.

**Bugs found:** #498 (stale animation completion ended the newer switch: window left at the wrong size, clipped page), #499 (tab buttons had no working accessibility press or Space/Return key). Not bugs (assumptions the tests dropped): a garbage stored tab is not rewritten on open (read is validated); a defaults key written `false` can read back "0" where it was absent.

**Tests** (`AdversarialSettingsTabsE2ETests`, 15, on the real window): window is AppKit-owned, non-activating, follows every tab with the top-left fixed and doesn't re-snap afterwards; animated switch on the real window is monotonic through in-between sizes; six tabs within one animation plus back mid-animation ends with one page at alpha 1, one "selected" value, right size; closing mid-animation then reopening; reopening follows a tab stored meanwhile; Reduce Motion toggled on Appearance makes the next switch instant (and off restores the animation); garbage stored tabs (empty, `../x`, 140 KB string, other case, whitespace/NUL/emoji, non-string values) open General; every toggle on every tab writes exactly the keys the one-page pane writes, and survives a relaunch (with Block ads per Space); search engine and default-browser buttons; Light and Dark layout walk per tab (page below the strip, strip inside the window; snapshots `adv-settings-tabs-<tab>-<mode>.png` reviewed); accessibility press and radio values; Space on a focused tab; window shrunk by code; Settings over an open History card, then Import and Replay Onboarding from General.

**Results (slot 2):** SettingsTabsSmoke 10, AdversarialSettingsTabs 15, SettingsAudit, ControlsAudit, OnboardingSmoke, UpdatesSmoke, BuildIdentitySmoke, ShortcutsSearchPiPSmoke, PerformanceBudget: 74 of 74 pass together; 0 data stores left.

## Pages taller than the screen (2026-12-10, #1406)

The owner could not see the bottom of the AI tab: the window took each page's full height and could not be resized or scrolled. Now:

- Each page sits in an `NSScrollView` below the tab strip (`aere.settings.pageScroll.<id>`, `AereSettingsTabsView.currentPageScroller`); pages keep their own height inside it.
- The window opens and resizes on a tab switch to `fittedSize(for:)`: the page's height, or the screen's visible height minus the title bar and 12 pt (`screenMargin`) when the page is taller; it is moved up if its bottom would leave the screen.
- The window is resizable in height only: width fixed at 576 pt, shortest strip + 200 pt (`minimumContentHeight`), tallest the page's own height. No full screen.
- A tab switch shows the new page from its top.

Test: `SettingsTabsE2ETests.testATallPageFitsTheScreenScrollsAndTheWindowResizesInHeight` (AI tab stays on the screen, a short window keeps the page's height, trackpad scroll events reach "Ask AI with", switching back to General fits again and opens at the top). The older Settings tests now expect `fittedSize` instead of the page's full height and a `.resizable` window.

## AI page layout (2026-12-10, #1407)

Features in three groups, two tiles per row: "When you ask" (Tidy Tabs, Tidy tab titles, Summarise pages, Ask about a page, Link previews, Find tabs and History), "History" (Search by meaning, Index page text), "On their own · on power or battery ≥ 50 %" (Tidy new titles, Name downloads, Suggest a Space). Status on the master switch's row; "Ask AI with" label and picker on one row. Ids and keys unchanged. Fits a 1,084 pt-tall visible screen without scrolling.

## Untested (after QA)

Real on-screen animation smoothness, the real ⌘, menu item and menu bar (the app calls `showSettings()` directly in tests), VoiceOver speech, hover states, real Sparkle and default-browser calls.

## Redesign (2026-12-11): sidebar, wide pages, a simpler AI Agents page

Asked by the owner: the window was too tall and narrow, and Settings ▸ Agents read like a developer console (a Connect button on an agent that was already connected, a separate "Install skill" step, eleven sections).

- **Sidebar.** The tabs are a column down the left (`AereSettingsTabsView.sidebarWidth` 192, rows `tabWidth` × `tabHeight` 38, glyph beside label); pages sit right of it at `pageWidth` 700 in their scroll views (`scrollerFrame` starts at `x = sidebarWidth`, `y = 0`). `width` is the window's content width (892). `stripHeight` is gone; the window is never shorter than `sidebarHeight` (every tab), which is also `minimumContentHeight`. A page shorter than that is stretched to the visible height so it hangs from the top. Tab titles: "Search Keywords" (was Site Search), "On-Device AI" (was AI), "AI Agents" (was Agents); ids unchanged.
- **On-Device AI**: three feature tiles per row instead of two; plainer note and group titles.
- **AI Agents** (`AgentsSettingsPage.swift`): "Installed agents" and "Connect" are one list, **Your agents** (`AgentsConnectSection`), in two columns: each agent says ✓ Connected, Not connected (with **Connect**), or Not on this Mac; the name column is as wide as the longest name so the status never truncates. One press connects (no preview card: the press in Aere's own window is the go-ahead) and installs Aere's skill where the agent takes one (`AgentConnectTarget.takesSkill`). A connected agent with no skill gets it automatically, once per launch (`AgentConnecting.hasSkill(for:)`). Then Sites, two columns (Your logins + Watch agents work | Agent chat pane), (superseded below: Sign in with ChatGPT is now on the Codex row, everything else under Other AI services). Everything else (API keys and local models — the Anthropic, OpenAI, Gemini and OpenRouter key boxes and the local model address, `AgentAccountsSectionView(frame:part: .keys)`, id `aere.settings.agents.apiKeys`, made the first time advanced settings are shown so nothing reads their accounts before then; Developer tools, Agent programs on this Mac, Running now, Agents that connect without asking, Activity log) is behind **Show advanced settings** (`aere.settings.agents.advancedToggle`, remembered in `aere.settings.agents.showAdvanced`, hidden by default; hidden sections are out of the view tree and load nothing). The pane's four per-agent history switches are one: `aere.settings.agents.paneHistory` (writes every `aere.agentPane.history.<kind>`).
- Plainer labels on Privacy and Browsing ("Use extra blocking lists", "Smoother scrolling on 120 Hz displays", "Keep a playing video in a floating window when you switch tabs"); control ids and keys unchanged.
- **Connect races (build-and-test pass, 2026-12-11).** If Agents are turned off, or the connector is replaced, while Connect's preview is being read, nothing is written (the old preview card's guards, kept without the card); the page says "Settings changed while connecting …". Tests: `AgentSettingsE2ETests.testConnectOnePressConnectsAndInstallsTheSkill` (one press = preview + apply + skill, no button on a connected or missing agent, a connected agent's missing skill added by itself, failures as messages) and `testQAConnectRacesAndInterruptions`. Most AgentSettings tests open the page with advanced sections shown (`openAgentsSettings(advanced: true)`, the default); `testPageIdsDefaultsOrderAndMasterSwitch` checks they are hidden by default first.
- **Screenshots.** `TEST_RUNNER_AERE_SETTINGS_SHOTS=1 tools/e2e.sh -only-testing:"Aere BrowserE2ETests/SettingsTabsE2ETests/testSettingsRedesignScreenshots"` renders General, Privacy, On-Device AI and AI Agents (plain, advanced, dark) at 2x, at full page height, with a fake connector; copies are in `docs/media/settings-redesign/`.
- **API keys moved to advanced (owner's choice, 2026-12-11).** `AgentAccountsSectionView` takes a `part` (`.signIns`, the default `init(frame:)`, on the main page; `.keys` under Show advanced settings); row ids `aere.settings.agents.account.<option>.*` are unchanged. The credentials UI tests host both parts in `AccountsBothPartsView` (Harness/AgentSettingsFixtures.swift); `testPageIdsDefaultsOrderAndMasterSwitch` checks the key rows are out of the page (and `page.apiKeys` is nil) until advanced settings are shown.
- **Calmer AI Agents page (owner feedback, 2026-12-11; advice from Antigravity's `agy` taken in).** The page is organized around the agent:
  - **Your agents**: one row per agent on this Mac (name · ✓ Connected / Not connected · Connect), rows kept to 560 pt so the button stays near its agent. Codex's row carries its ChatGPT sign-in on one line ("ChatGPT plan · Not signed in · Sign In"; (Polish 2026-12-13, #1922) the check gives up after `AgentAccountsSectionView.codexCheckTimeout` (10 s) with "Couldn't check your plan" and a Try Again button (value `retry`, it asks again and never starts a sign-in), says "Turn on Agents to check" (help `agentsOff`) while Agents are off, and starts when the line is first shown in a window, so it never stays on "Checking…"; a slow Codex that answers after the timeout still replaces the message; Sign In is disabled while Agents are off): `AgentsConnectSection.setAccessory(_:for:height:)` holds `AgentAccountsSectionView` part `.chatGPT` (still `page.accounts`, id `aere.settings.agents.accounts`; the row ids `aere.settings.agents.account.chatgpt.*` are unchanged). Agents not on this Mac are one line, `aere.settings.agents.connectMissing` ("Not on this Mac: Antigravity"). The connect note is hidden.
  - **Sites agents can use**, unchanged.
  - **What agents can do** (`aere.settings.agents.permissions`): the signed-in sessions switch (consent card unchanged), history in the agent chat, the floating monitor — one column, the sections' own headers hidden (`AgentsSectionView.showsHeader`), one short note each.
  - (Superseded by the Agents redesign PR 1, `docs/features/agents-redesign.md`: four blocks, "Your own keys" table, folded "More"; no Developer tools, no programs list, no Cursor.) **Show advanced settings** → **Other AI services** (`aere.settings.agents.apiKeys`, part `.keys`: the profile caption and Claude / Copilot notes, Connect OpenRouter, the API keys, the local model), then Developer tools, Agent programs on this Mac, Running now, Agents that connect without asking, Activity log.

## Play-test fixes (2026-12-13)

- **⌘W with Settings in front** closes Settings; with the replayed Onboarding in front it does nothing. Other windows (browser, web app, Little Arc) keep their own ⌘W. Before, File ▸ Close Tab went to the browser window behind it and closed a tab, and Settings stayed open (`AereAppController.closeTabOrFrontWindow(keyWindow:)`).
- **"Block ads and trackers" switched off** in Settings or Onboarding now also covers Spaces made afterwards (`ContentBlockingSettings.setEnabledEverywhere`, meta key `content_blocking_new_spaces_off`). A Space's own switch is still per Space and doesn't change what new Spaces get.
- **Menu bar with no browser window:** the page items (Reload, Print, Copy URL, Split…) are off once the last browser window closes, and a closing private window no longer leaves New Note switched off. The window in front afterwards sets them again.
- Tests: `SettingsTabsE2ETests.testCloseTabWithSettingsInFrontClosesSettingsNotATab`, `testBlockingSwitchedOffCoversSpacesMadeLater`, `testPageMenuItemsAreOffWithNoBrowserWindow`.

## Lists and Websites (2026-12-16)

Part 4 of [managing things](../design/managing-things.md): whatever is kept has a plainly named row in Settings.

**Buttons** (`AereSettingsExtraRows.swift`). Each opens the list in the front browser window that isn't private, or in a new one (`AereAppController.showFromSettings`).

| Page | Buttons (`aere.settings.…`) |
|---|---|
| General | Profiles… (`profilesButton`), Backups… (`restoreBackupButton`) |
| Browsing | Manage Extensions…, Web Apps… (`manageWebAppsButton`), Flight Paths… (`flightPathsButton`), Always-Translated Languages… (`alwaysTranslateButton`) |
| Privacy & Security | Passwords… (`passwordsButton`), Never-Saved Sites… (`neverSavedButton`), Addresses… (`addressesButton`), Filter Lists… (`filterListsButton`) |

**Websites** (tab `websites`, `WebsitesSettingsView`, after Privacy). Every site with a saved answer or with data on this Mac, per profile (`aere.websites.profile`), with a search over names and answers ("camera", "zoom"). Sites with an answer come first. Show (or Return) opens one: each answer by address, with a menu to change it and × / ⌫ to remove it (Undo), "Delete Its Data…" and "Forget This Site…", both of which ask. Removing an answer means the site follows Settings again, or asks again. Taking the camera or the microphone back (remove, Block, Forget) also stops it in open pages at once, and they have to ask again; WebKit has no such thing for the location, so Aere says that an open page keeps it until it is reloaded. Forget This Site also takes what agents may do there, in that profile and in the hidden Agent profile, where they work without signed-in sessions (so it goes for every profile); grants of the person's other profiles stay, and a running agent's next call asks again. Clearing beats Undo: after Forget This Site (or Clear Browsing Data, for notifications) an Undo from before brings nothing back.

- It reads `Workspace.allSiteSettings` and `TabEngine.websiteDataSites`; opening it stores nothing and creates no website data store.
- The agents' profile isn't listed, and nor is anything from a private window. "Never saved" password sites are on the Passwords card.
- `WebsiteAnswers` holds the kinds and their words, so a new kind of site answer is one case there.

**The lists** (`Design/KeyedItemList.swift`). One way to pick a row everywhere: a click or Tab, arrows, Return opens or edits, ⌫ removes, right-click for the rest. Only while the list has the keyboard, never while typing. After a removal the keyboard goes to the neighbour of the same kind, or nowhere. Undo shows in the window where it happened, the Settings window too, and stays when you change tabs.

Tests: `SettingsTabsE2ETests+Lists.swift`, `WebsiteAnswersUnitTests`, `KeyedItemListUnitTests`.
