# M10: Real-Site QA and Settings Audit

M10 used the browser the way a person does: on real public sites, and through every setting, menu, card and shortcut. Then it fixed what broke. This file holds:
- the real-site results and their `M10-METRIC` numbers;
- the bugs found;
- the coverage map of every control (identifier, how it is reached, the test that presses it, status).

## How to run

```bash
# Default suite (never touches the network): includes the M10 audits and the real-site regressions.
xcodebuild test -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -destination "platform=macOS" \
  -only-testing:"Aere BrowserE2ETests" -derivedDataPath /tmp/aere-dd

# Real sites (opt-in, read-only, needs the internet). Without the variable every test skips.
TEST_RUNNER_AERE_REAL_SITES=1 xcodebuild test -project "Aere Browser.xcodeproj" -scheme "Aere Browser" \
  -destination "platform=macOS" -only-testing:"Aere BrowserE2ETests/RealSitesE2ETests" -derivedDataPath /tmp/aere-dd
```

The real-site rules, which `RealSitesE2ETests` follows:
- **Read only.** No sign-ins, no accounts, no purchases and no real downloads.
- The only forms submitted are a site's own search box, with "WebKit" or "macOS".
- Cookie banners are never accepted.
- One or two loads per site per test.
- Network trouble (`NSURLErrorDomain` connection errors) and bot checks ("Just a moment…", "Access denied", …) are skips with a reason, never failures.
- EasyList/EasyPrivacy are never downloaded: blocking uses the built-in list plus custom rules typed into the card.
- Snapshots go to `/tmp/aere-e2e-snapshots/m10-*.png` (fresh, isolated storage, so they contain no personal data).

## New test classes

| Class | Suite | Tests | What it does |
|---|---|---|---|
| `Suite/RealSitesE2ETests` | opt-in | 24 | Real public sites (below). |
| `Suite/RealSiteRegressionsE2ETests` | default | 3 | Fixture versions of the real-site bugs: Reader furniture, pill host shortening, pill tools fade. |
| `Suite/ShortcutsAuditE2ETests` | default | 5 | Every shortcut as real key events from a focused page field (nothing typed into the page), ⌘. on a page that just started loading, tab switching and reopening, split and window shortcuts, every menu bar item. |
| `Suite/SettingsAuditE2ETests` | default | 6 | Every Settings control with a relaunch, plus the Light/Dark layout audit of the Settings pane and 17 cards (below). |
| `Suite/ControlsAuditE2ETests` | default | 4 | Controls no earlier test pressed. |
| `Smoke/BlockListsSmokeE2ETests` | default | +1 | The content-blocking card's "Update Now" against fixture lists. |
| `Harness/RealInputSupport` | — | — | `pressKey` / `typeKeys` / `pressReturn` (key events through `window.sendEvent`), `visibleCenter` / `clickElement` (real clicks on page elements), `inkCoverage` (blank-page check). |

## Real sites

Run on 2026-12-03 from this Mac: 24 tests, 24 passed, 0 skipped, 118.5 s. In the first run (before the fixes), StackOverflow skipped on a Cloudflare check, WebGL timed out (no `<title>`), and the video test skipped.

| Site | Result | What was checked | Issues found |
|---|---|---|---|
| Wikipedia (`/wiki/WebKit`) | pass | title, non-blank snapshot (ink 0.116, 83 colours), no crash or error card, favicon in the sidebar row | Pill showed "en….org" (#95, #97) |
| Wikipedia search box | pass | real key presses "WebKit" + Return in the page's own field → results URL (1.81 s) | — |
| Wikipedia link, back, forward, reload | pass | real click on the first article link, ⌘[ ⌘] ⌘R | Test only: links are absolute (#99) |
| Wikipedia World Wide Web article | pass | ⌘F "web" 59 matches, ⌘= / ⌘0 zoom, ⇧⌘R Reader | Reader full of hidden language names and the infobox (#94); now starts at the first paragraph |
| Wikipedia Hypertext | pass | hibernate after 2 s, wake at scrollY 2400 → 2400 in 0.23 s | — |
| Wikipedia Private browsing (incognito) | pass | no history row, no FTS hit, no favicon file written | — |
| MDN (CSS grid layout) | pass | rendering (ink 0.184), favicon | Pill "de….org" (#95, #97) |
| MDN (HTML) | pass | ⇧-click a real link → Peek → Expand to Tab without reloading | — |
| Wikipedia + MDN Split View | pass | two real sites side by side, both live | — |
| GitHub (`WebKit/WebKit`) | pass | rendering (ink 0.165), favicon; pinned with Wikipedia and both restored with icons after a relaunch | — |
| Apple | pass | rendering (ink 0.804, 211 colours), favicon; 10.7 s load (large hero media) | — |
| BBC News | pass | rendering (ink 0.507), favicon; blocking on/off with custom tracker rules | With blocking off the page also made 0 requests to the listed tracker hosts (78 requests either way), so "off > on" couldn't be measured. "On = 0" holds. |
| YouTube home | pass | renders (signed-out home is nearly empty: ink 0.006, threshold 0.002), favicon | — |
| YouTube watch page (Big Buck Bunny, Blender Foundation) | pass | muted playback → Now Playing title, sidebar mini-player, PiP button, pause | Test only: page mute and the watch page (#101) |
| DuckDuckGo | pass | rendering, favicon; search box typing → results (3.12 s); Command Bar search with DuckDuckGo chosen in Settings (2.47 s) | — |
| StackOverflow (`questions/tagged/swift`) | pass | rendering after the Cloudflare check cleared (5.9 s) | Test only: bot-wall wait (#102) |
| Google Fonts (Inter specimen) | pass | rendering, favicon | — |
| get.webgl.org | pass | page loads (3.9 s), a WebGL context is created, the row shows the host | Test only: no `<title>` (#100) |
| OpenStreetMap | pass | map renders (ink 0.415), favicon | — |
| Typed addresses | pass | `wikipedia,org` and `https//en.wikipedia.org` search, `htps://…` shows "Can't open this link", `wikipedia.invalid` shows "Can't find…", `EN.WIKIPEDIA.ORG/wiki/WebKit ` loads (0.44 s) | — |

### M10-METRIC lines (last run)

```text
site=wikipedia load_s=0.43 ink=0.116 colours=83 favicon=yes
site=mdn load_s=0.34 ink=0.184 colours=70 favicon=yes
site=github load_s=0.43 ink=0.165 colours=67 favicon=yes
site=apple load_s=10.73 ink=0.804 colours=211 favicon=yes
site=bbc-news load_s=0.44 ink=0.507 colours=30 favicon=yes
site=youtube load_s=1.07 ink=0.006 colours=9 favicon=yes
site=duckduckgo load_s=0.64 ink=0.062 colours=49 favicon=yes
site=stackoverflow load_s=5.88 ink=0.239 colours=87 favicon=yes
site=google-fonts load_s=0.75 ink=0.057 colours=48 favicon=yes
site=webgl load_s=3.87 ink=0.029 webgl=yes
site=openstreetmap load_s=1.50 ink=0.415 colours=68 favicon=yes
commandbar_search_ddg_s=2.47
typed_upper_case_wikipedia_s=0.44
wikipedia-search_search_s=1.81
duckduckgo-search_search_s=3.12
find_matches_world_wide_web=59
reader_characters_world_wide_web=60627   (70598 before #94)
hibernate_wake_wikipedia_s=0.23 scroll_before=2400 scroll_after=2400
youtube_watch_load_s=1.17 clicked_play=no now_playing_title="Big Buck Bunny 60fps 4K - Official Blender Foundation Short …"
blocking_bbc tracker_requests_on=0 total_on=78 tracker_requests_off=0 total_off=78
```

`load_s` is the time from `openTab` to settled (not loading, has a URL), measured on a home connection. These numbers aren't benchmarks: they vary with the network and the sites' own changes.

## Bugs found and fixed

| # | Bug | Found by | Fix | Regression test |
|---|---|---|---|---|
| 94 | Reader on Wikipedia showed the closed language dropdown, then the infobox, before the article | real site | Reader counts and extracts only rendered elements, and skips ARIA navigation, menus and furniture classes (`navbox`, `infobox`, …) | `RealSiteRegressions.testReaderSkipsHiddenListsAndPageFurniture` |
| 95 | Pill showed "de….org" / "en….org" | real site | `URLDisplay.shortened` drops whole leading labels and keeps the registrable domain; head truncation; tooltip | `testShortenedHostsKeepTheRegistrableDomain`, `testAddressPillDropsLeadingLabelsInsteadOfTheMiddle` |
| 96 | ⌘. right after a load began did nothing; the tab spun until the server answered | shortcuts audit | A remembered stop cancels the pending navigation at its policy decision | `ShortcutsAudit.testCommandPeriodStopsALoadingPage` |
| 97 | Even shortened, the host had ~50 pt ("…lla.org") | card layout audit snapshots | The page tools fade when the host doesn't fit and return while the pointer is on the pill | `testAddressPillDropsLeadingLabelsInsteadOfTheMiddle` |
| 98 | A pinned tab's split pane × did nothing visible | controls audit | The pane leaves the split, then the tab unloads | `ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus` |
| 106 | The start page pill read "…dress" instead of "Search or enter address" | a frame of the re-recorded onboarding video | With no page the tools fade and the label also takes the hidden lock's slot | `RealSiteRegressions.testAddressPillPlaceholderFitsWithNoPage` |

Details and root causes are in `docs/bugs-and-lessons.md` #94–#103 and #106 (#99–#103 are test lessons; #104–#105 are packaging and test hygiene).

Checked and found working, with no change: the Settings search engine (all six engines build the right URL; `+`, `&` and `?` are encoded), reduce motion, the blocking switch across Spaces, the default-browser counter and note, import and replay entry points, every menu bar item, every Command Bar app command, and every card's labels in Light and Dark.

## Layout audit (Light and Dark)

`SettingsAuditE2ETests.testSettingsPaneFitsInLightAndDark` and `testEveryCardFitsInLightAndDark` walk every visible label and button and flag:
- a single-line label narrower than its text;
- a wrapping label shorter than its text;
- a button narrower than its title (text width + 8 pt);
- a control outside its parent.

They cover the Settings pane (also after the longer default-browser note), the Space editor (edit and new), profile switcher, profiles manager, archive, rename folder, Air Traffic Control, Content Blocking, Boosts, Extensions, downloads, site settings, the find bar, Reader, Peek, the Command Bar and Little Arc. There were no findings after the pill fix. The first version flagged the find bar's "Aa" button, a false positive from the intrinsic-size padding, so the check now measures the title itself.

Snapshots (`/tmp/aere-e2e-snapshots/`):
- the whole window: `m10-window-{light,dark}`;
- the Settings pane: `m10-settings-{light,dark}`;
- each card: `m10-card-<name>-{light,dark}` for space-editor, new-space, profile-switcher, profiles-manager, archive, rename-folder, air-traffic, content-blocking, boosts, extensions, downloads, site-settings, find, reader, peek, command-bar and little-arc;
- the address pill: `m10-address-pill-{shortened,hover,placeholder}` (the last is #106: the start page placeholder fits);
- Reader regressions: `m10-reader-hidden-furniture`.

## Coverage

### Summary

| What | Inventoried | Covered before M10 | Newly covered in M10 | Still uncovered |
|---|---|---|---|---|
| `aere.*` identifiers in the app (controls, containers, labels, defaults keys) | 278 | 231 referenced by a test | 23 (19 in the M10 audits, 3 in `BlockListsSmoke`, 1 opt-in only: `aere.readerText`) | 24, none of them a working control. 15 containers, 2 drawing surfaces, 2 status labels, 4 defaults keys checked through behaviour, and the Settings pane container (checked as a whole). |
| Controls referenced but never pressed before | 3 (`newTabButton`, `addressDisplay`, `navForwardButton`) | — | 3 pressed in `ControlsAudit` | 0 |
| `BrowserShortcut`s (incl. ⌃⇥ / ⌃⇧⇥ / ⌃⇧= / ⌃⇧− and Esc) | 27 | 20 by real key events | 7 (⌘., ⇧⌘G, ⌃⇥, ⌃⇧⇥, ⌘⌥↑, ⌃⇧−, ⌘2–⌘9) | 0 |
| Command Bar app commands | 8 | 8: Air Traffic, Content Blocking, Extensions, Import and Replay typed into the Command Bar; Boosts, New Easel and Clip to Easel through their buttons | all 8 again through the Tools menu | 0 |
| Menu bar items (File, View, History, Tools, Window) | 23 | 0 (no test ran a menu item) | 19 run, 23 checked present with their key equivalents | 4 only checked present: New Private Window, New Little Arc Window and Stop Loading (their shortcuts are covered), and Close Window (acts on `NSApp.keyWindow`, which the inactive test host never has) |
| Settings controls | 8 | 4 (search engine kagi, blocking current Space, default browser, replay) | 8 with visible result and relaunch | 0 |
| Onboarding Customize controls | every control id in the Customize panel | all (M8, M9) | — | 0 (only the panel containers and two status labels are unreferenced) |

The minimize button is never pressed on purpose (it would animate into the Dock on the owner's screen). Its presence and identifier are covered.

### Every identifier

Status:
- "covered": referenced by a test before M10 ("+M10" means an M10 audit also presses it);
- "new in M10": first pressed or checked by an M10 test;
- "opt-in": only `RealSitesE2ETests` reaches it;
- "uncovered": the reason is given.

Generated from the sources: every `"aere.…"` string in `Aere Browser/` against every test file in `Aere BrowserE2ETests/`.

| Control | Identifier | How reached | Test | Status |
|---|---|---|---|---|
| incognitoWindow | `aere.incognitoWindow` | App / windows | ShortcutsAudit.testSplitPaneShortcutsAndWindowShortcuts, ProfilesSmoke.testIncognitoWindowUsesThrowawayStoreAndRecordsNothing | covered (+M10) |
| mainWindow | `aere.mainWindow` | App / windows | AereE2ETestCase (helper), DesignSystemSmoke (helper) … | covered |
| rootContent | `aere.rootContent` | Window layout | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights | covered |
| spaceBezel | `aere.spaceBezel` | Window layout | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights, CrossFeatureLayout.testReduceMotionKeepsChromeStillAcrossSpaceSwitchAndLoading … | covered |
| overlay | `aere.overlay` | Window layout | — | uncovered: container (cards are checked by their own ids) |
| peekBackdrop | `aere.peekBackdrop` | Sidebar context menu or card (BrowserWindowController) | CrossFeatureLayout.testPeekAboveSplitEscRestoresAndExpandAddsATab, PeekSmoke (helper) … | covered |
| zoom | `aere.sitePermissionReset.zoom` | Sidebar context menu or card (BrowserWindowController) | ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons | **new in M10** |
| sitePermissionRevoke | `aere.sitePermissionRevoke.` | Sidebar context menu or card (BrowserWindowController) | DailyChromeSmoke.testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested | covered |
| extensionAction | `aere.extensionAction.` | Sidebar context menu or card (BrowserWindowController) | CrossFeatureProfiles.testExtensionInstalledInWorkRunsOnlyThere, ExtensionTestSupport (helper) … | covered |
| editSpace | `aere.menu.editSpace` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel | covered |
| deleteSpace | `aere.menu.deleteSpace` | Sidebar context menu or card (BrowserWindowController) | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus | **new in M10** |
| deleteEasel | `aere.menu.deleteEasel` | Sidebar context menu or card (BrowserWindowController) | EaselsSmoke.testWebClipsOpenOrFocusTheirPage | covered |
| renameFolder | `aere.menu.renameFolder` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| newSubfolder | `aere.menu.newSubfolder` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| deleteFolder | `aere.menu.deleteFolder` | Sidebar context menu or card (BrowserWindowController) | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus | **new in M10** |
| removeFromSplit | `aere.menu.removeFromSplit` | Sidebar context menu or card (BrowserWindowController) | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus | **new in M10** |
| addToSplit | `aere.menu.addToSplit` | Sidebar context menu or card (BrowserWindowController) | SplitViewSmoke.testSplitCombinesUpToFourLivePanesWithFocusAndCommandBarTargeting | covered |
| pin | `aere.menu.pin` | Sidebar context menu or card (BrowserWindowController) | BrowserTestSupport (helper), CommandBarV2Smoke.testHistoryRankedByFrecencyWithPinnedSpaceAndTabRows … | covered |
| addToFavorites | `aere.menu.addToFavorites` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| newFolder | `aere.menu.newFolder` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| unpin | `aere.menu.unpin` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| top | `aere.menu.moveToFolder.top` | Sidebar context menu or card (BrowserWindowController) | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus | **new in M10** |
| moveToFolder | `aere.menu.moveToFolder.` | Sidebar context menu or card (BrowserWindowController) | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus, SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered (+M10) |
| moveToFolder | `aere.menu.moveToFolder` | Sidebar context menu or card (BrowserWindowController) | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus, SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered (+M10) |
| removeFromFavorites | `aere.menu.removeFromFavorites` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| moveToSpace | `aere.menu.moveToSpace.` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| moveToSpace | `aere.menu.moveToSpace` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| archive | `aere.menu.archive` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| close | `aere.menu.close` | Sidebar context menu or card (BrowserWindowController) | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| splitSwapButton | `aere.splitSwapButton` | Split View panes | SplitViewSmoke.testDividerDragClampSwapCloseAndUnsplitKeepPagesLive | covered |
| splitUnsplitButton | `aere.splitUnsplitButton` | Split View panes | SplitViewSmoke.testDividerDragClampSwapCloseAndUnsplitKeepPagesLive | covered |
| splitContainer | `aere.splitContainer` | Split View panes | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus, ShortcutsAudit.testSplitPaneShortcutsAndWindowShortcuts … | covered (+M10) |
| splitPane | `aere.splitPane.` | Split View panes | CrossFeatureLayout (helper), SplitViewSmoke (helper) … | covered |
| splitClosePaneButton | `aere.splitClosePaneButton.` | Split View panes | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus, SplitViewSmoke.testDividerDragClampSwapCloseAndUnsplitKeepPagesLive | covered (+M10) |
| 0 | `aere.splitClosePaneButton.0` | Split View panes | ControlsAudit.testDeleteSpaceFolderMoveToTopAndSplitMenus | **new in M10** |
| splitDivider | `aere.splitDivider.` | Split View panes | CrossFeatureLayout.testZoomInOnePaneLeavesTheOtherAlone, ScenarioWorkflows.testOAuthSignInPeekTriageAndPromoteToSplit … | covered |
| heroMark | `aere.heroMark` | Start page (no tab selected) | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights, BrowserShellSmoke.testTabSwitchReparentsLiveWebViewWithoutReloadAndCloseReopen … | covered |
| startNewTabButton | `aere.startNewTabButton` | Start page (no tab selected) | ControlsAudit.testSidebarButtonsAndTheStartPage | **new in M10** |
| storeIssueCard | `aere.storeIssueCard` | Damaged-database card | AdversarialPersistence (helper), AdversarialPersistence.testCorruptDatabaseIsMovedAsideAndAFreshOneStarts … | covered |
| storeIssueMessage | `aere.storeIssueMessage` | Damaged-database card | AdversarialPersistence (helper) | covered |
| storeIssueOKButton | `aere.storeIssueOKButton` | Damaged-database card | AdversarialPersistence.testCorruptDatabaseIsMovedAsideAndAFreshOneStarts, AdversarialPersistence.testNewerSchemaIsLeftUntouched … | covered |
| closeWindowButton | `aere.closeWindowButton` | Window traffic lights | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights, OnboardingSmoke.testSkipButtonAndEscapeOpenTheBrowser | covered |
| minimizeWindowButton | `aere.minimizeWindowButton` | Window traffic lights | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights | covered — deliberately not pressed: the Dock animation would play on screen |
| zoomWindowButton | `aere.zoomWindowButton` | Window traffic lights | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights | covered |
| trafficLights | `aere.trafficLights` | Window traffic lights | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights, BrowserShellSmoke.testSidebarCollapseExpandsWebContainerAndRestores | covered |
| webContentContainer | `aere.webContentContainer` | Page card notices (errors, crash, dialogs, permissions) | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights, BrowserShellSmoke.testSidebarCollapseExpandsWebContainerAndRestores | covered |
| crashBanner | `aere.crashBanner` | Page card notices (errors, crash, dialogs, permissions) | AdversarialPages.testACrashingPageNeverReloadsByItself, BrowserShellSmoke.testWebContentCrashShowsBannerOnlyInThatTabAndReloadRecovers … | covered |
| crashReloadButton | `aere.crashReloadButton` | Page card notices (errors, crash, dialogs, permissions) | AdversarialPages.testACrashingPageNeverReloadsByItself, BrowserShellSmoke.testWebContentCrashShowsBannerOnlyInThatTabAndReloadRecovers … | covered |
| navigationErrorBanner | `aere.navigationErrorBanner` | Page card notices (errors, crash, dialogs, permissions) | ShortcutsAudit.testCommandPeriodStopsALoadingPage, AdversarialPages.testRedirectAndReloadLoopsDoNotTrapTheBrowser … | covered (+M10) |
| navigationErrorRetryButton | `aere.navigationErrorRetryButton` | Page card notices (errors, crash, dialogs, permissions) | BrowserShellSmoke.testNavigationErrorsForUnreachablePortAndUnknownScheme | covered |
| jsDialogBlockButton | `aere.jsDialogBlockButton` | Page card notices (errors, crash, dialogs, permissions) | AdversarialPages.testAlertLoopCanBeBlockedAndOtherTabsStayUsable | covered |
| jsDialogSheet | `aere.jsDialogSheet` | Page card notices (errors, crash, dialogs, permissions) | AdversarialInput.testTypedScriptURLsAreSearchedNotRun, AdversarialPages.testAlertLoopCanBeBlockedAndOtherTabsStayUsable … | covered |
| jsDialogMessage | `aere.jsDialogMessage` | Page card notices (errors, crash, dialogs, permissions) | BrowserShellSmoke (helper) | covered |
| jsDialogConfirmButton | `aere.jsDialogConfirmButton` | Page card notices (errors, crash, dialogs, permissions) | AdversarialPages.testAlertLoopCanBeBlockedAndOtherTabsStayUsable, AdversarialPages.testHugeDialogMessageIsBounded … | covered |
| jsDialogCancelButton | `aere.jsDialogCancelButton` | Page card notices (errors, crash, dialogs, permissions) | BrowserShellSmoke (helper) | covered |
| jsDialogPromptInput | `aere.jsDialogPromptInput` | Page card notices (errors, crash, dialogs, permissions) | BrowserShellSmoke (helper) | covered |
| permissionPrompt | `aere.permissionPrompt` | Page card notices (errors, crash, dialogs, permissions) | ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons, DailyChromeSmoke.testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested … | covered (+M10) |
| permissionAllowButton | `aere.permissionAllowButton` | Page card notices (errors, crash, dialogs, permissions) | ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons | **new in M10** |
| permissionDenyButton | `aere.permissionDenyButton` | Page card notices (errors, crash, dialogs, permissions) | DailyChromeSmoke.testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested, ScenarioPowerUser.testIncognitoSessionAndProfileCleanup | covered |
| logoMark | `aere.logoMark` | Sidebar header | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights, DesignSystemSmoke.testLightAndDarkAppearanceSwitchPaperColors … | covered |
| loadingIndicator | `aere.loadingIndicator` | Sidebar header | AdversarialPages.testAPageThatNeverFinishesCanBeStoppedOrClosed, BrowserShellSmoke.testCommandBarOpensURLInNewTabAndNavigationControlsWork … | covered |
| webView | `aere.webView` | Web view | — | uncovered: container (tests reach web views through tabs) |
| openLinkInPeek | `aere.menu.openLinkInPeek` | Web view | PeekSmoke.testRealShiftClickEventAndOpenLinkInPeekMenuItem | covered |
| atcRuleToggle | `aere.atcRuleToggle.` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke.testRulesRouteLinksFirstMatchWinsAndPersist | covered |
| atcRuleMoveUp | `aere.atcRuleMoveUp.` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke.testRulesRouteLinksFirstMatchWinsAndPersist | covered |
| atcRuleDelete | `aere.atcRuleDelete.` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke.testDeletedTargetSpaceFallsBackSafely | covered |
| atcRuleRow | `aere.atcRuleRow.` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke.testDeletedTargetSpaceFallsBackSafely, AirTrafficControlSmoke.testInvalidRegexShowsBannerAndAddsNothing … | covered |
| atcPatternInput | `aere.atcPatternInput` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke (helper), AirTrafficControlSmoke.testInvalidRegexShowsBannerAndAddsNothing | covered |
| atcMatchKindPicker | `aere.atcMatchKindPicker` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke (helper) | covered |
| atcTargetPicker | `aere.atcTargetPicker` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke (helper), AirTrafficControlSmoke.testDeletedTargetSpaceFallsBackSafely | covered |
| atcErrorBanner | `aere.atcErrorBanner` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke.testInvalidRegexShowsBannerAndAddsNothing, AirTrafficControlSmoke.testRulesRouteLinksFirstMatchWinsAndPersist | covered |
| atcFallbackPicker | `aere.atcFallbackPicker` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke.testDeletedTargetSpaceFallsBackSafely, AirTrafficControlSmoke.testRulesRouteLinksFirstMatchWinsAndPersist | covered |
| atcRulesCard | `aere.atcRulesCard` | Command Bar → Air Traffic Control card | SettingsAudit.testEveryCardFitsInLightAndDark, ShortcutsAudit (helper) … | covered (+M10) |
| atcAddButton | `aere.atcAddButton` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke (helper), AirTrafficControlSmoke.testInvalidRegexShowsBannerAndAddsNothing | covered |
| atcTarget | `aere.atcTarget` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke (helper), AirTrafficControlSmoke.testDeletedTargetSpaceFallsBackSafely | covered |
| atcFallback | `aere.atcFallback` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke.testDeletedTargetSpaceFallsBackSafely, AirTrafficControlSmoke.testRulesRouteLinksFirstMatchWinsAndPersist | covered |
| atcRuleList | `aere.atcRuleList` | Command Bar → Air Traffic Control card | — | uncovered: container (rule rows covered) |
| atcMoreRules | `aere.atcMoreRules` | Command Bar → Air Traffic Control card | AdversarialLimits.testTenThousandRulesRouteQuicklyAndTheCardStaysResponsive | covered |
| atcKind | `aere.atcKind.` | Command Bar → Air Traffic Control card | AirTrafficControlSmoke (helper) | covered |
| boostsCSSInput | `aere.boostsCSSInput` | Pill bolt / Command Bar → Boosts card | BoostsSmoke (helper), BoostsSmoke.testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff | covered |
| boostsJSInput | `aere.boostsJSInput` | Pill bolt / Command Bar → Boosts card | BoostsSmoke (helper), BoostsSmoke.testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff | covered |
| boostsToggle | `aere.boostsToggle` | Pill bolt / Command Bar → Boosts card | BoostsSmoke.testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff | covered |
| boostsEditor | `aere.boostsEditor` | Pill bolt / Command Bar → Boosts card | SettingsAudit.testEveryCardFitsInLightAndDark, ShortcutsAudit (helper) … | covered (+M10) |
| boostsSaveButton | `aere.boostsSaveButton` | Pill bolt / Command Bar → Boosts card | BoostsSmoke (helper), BoostsSmoke.testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff | covered |
| boostsZapButton | `aere.boostsZapButton` | Pill bolt / Command Bar → Boosts card | BoostsSmoke.testZapHidesTheClickedElementForGood | covered |
| boostsDeleteButton | `aere.boostsDeleteButton` | Pill bolt / Command Bar → Boosts card | BoostsSmoke.testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff, BoostsSmoke.testBoostsStayOnTheirOriginDeleteCleanlyAndSurviveMalformedJS | covered |
| commandBarPanel | `aere.commandBarPanel` | ⌘T / ⌘L Command Bar | BrowserTestSupport (helper) | covered |
| commandBarCard | `aere.commandBarCard` | ⌘T / ⌘L Command Bar | — | uncovered: container (snapshot in m10-card-command-bar-*) |
| commandBarInput | `aere.commandBarInput` | ⌘T / ⌘L Command Bar | ControlsAudit.testSidebarButtonsAndTheStartPage, BrowserShellSmoke.testCommandBarSearchRoutingKeyboardSelectionAndEscape … | covered (+M10) |
| commandBarResults | `aere.commandBarResults` | ⌘T / ⌘L Command Bar | — | uncovered: container (rows read via `commandBar.suggestions`) |
| commandBarResult | `aere.commandBarResult.` | ⌘T / ⌘L Command Bar | BrowserShellSmoke.testCommandBarOpensURLInNewTabAndNavigationControlsWork, BrowserShellSmoke.testCommandBarSearchRoutingKeyboardSelectionAndEscape … | covered |
| contentBlockerCustomInput | `aere.contentBlockerCustomInput` | Command Bar → Content Blocking card | ContentBlockingSmoke.testCustomRulesAddToTheListAndMalformedJSONShowsABanner | covered |
| contentBlockerErrorBanner | `aere.contentBlockerErrorBanner` | Command Bar → Content Blocking card | ContentBlockingSmoke.testCustomRulesAddToTheListAndMalformedJSONShowsABanner | covered |
| contentBlockerFilterListsBanner | `aere.contentBlockerFilterListsBanner` | Command Bar → Content Blocking card | BlockListsSmoke.testOptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything | covered |
| contentBlockerSpaceToggle | `aere.contentBlockerSpaceToggle` | Command Bar → Content Blocking card | ContentBlockingSmoke.testSpaceSwitchPeekAndLittleArc | covered |
| contentBlockerFilterListsToggle | `aere.contentBlockerFilterListsToggle` | Command Bar → Content Blocking card | BlockListsSmoke.testOptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything, BlockListsSmoke.testUpdateNowButtonAsksAgainWithConditionalRequests | covered |
| contentBlockingCard | `aere.contentBlockingCard` | Command Bar → Content Blocking card | SettingsAudit.testEveryCardFitsInLightAndDark, ShortcutsAudit (helper) … | covered (+M10) |
| contentBlockerSaveButton | `aere.contentBlockerSaveButton` | Command Bar → Content Blocking card | ContentBlockingSmoke.testCustomRulesAddToTheListAndMalformedJSONShowsABanner | covered |
| contentBlockerFilterListsUpdateButton | `aere.contentBlockerFilterListsUpdateButton` | Command Bar → Content Blocking card | BlockListsSmoke.testUpdateNowButtonAsksAgainWithConditionalRequests | covered |
| contentBlockerFilterListsStatus | `aere.contentBlockerFilterListsStatus` | Command Bar → Content Blocking card | BlockListsSmoke.testA150000FilterListIsShardedUnderWebKitsLimitAndTheAppStaysResponsive, BlockListsSmoke.testOptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything | covered |
| contentBlockerFilterListsNote | `aere.contentBlockerFilterListsNote` | Command Bar → Content Blocking card | BlockListsSmoke.testUpdateNowButtonAsksAgainWithConditionalRequests | covered |
| easelRow | `aere.easelRow.` | Pinned → Easel | CrossFeatureContent.testBoostATCRuleAndEaselSurviveRelaunch, CrossFeatureContent.testClipToEaselKeepsTheLiveTabAndItsInput … | covered |
| easelAddTextButton | `aere.easelAddTextButton` | Pinned → Easel | EaselsSmoke.testTextCardsInkDeleteUndoAndPersistence, ScenarioWorkflows.testAdHeavySiteTamingPipeline | covered |
| easelDrawToolButton | `aere.easelDrawToolButton` | Pinned → Easel | EaselsSmoke.testTextCardsInkDeleteUndoAndPersistence | covered |
| easelDeleteButton | `aere.easelDeleteButton` | Pinned → Easel | EaselsSmoke.testTextCardsInkDeleteUndoAndPersistence | covered |
| easelUndoButton | `aere.easelUndoButton` | Pinned → Easel | EaselsSmoke.testTextCardsInkDeleteUndoAndPersistence | covered |
| easelCanvas | `aere.easelCanvas` | Pinned → Easel | CrossFeatureContent.testBoostATCRuleAndEaselSurviveRelaunch, EaselsSmoke (helper) … | covered |
| easelStrokeCount | `aere.easelStrokeCount` | Pinned → Easel | EaselsSmoke (helper) | covered |
| easelBoard | `aere.easelBoard` | Pinned → Easel | — | uncovered: container (Easel canvas covered) |
| easelTextCard | `aere.easelTextCard.` | Pinned → Easel | EaselsSmoke (helper), EaselsSmoke.testTextCardsInkDeleteUndoAndPersistence | covered |
| easelTextField | `aere.easelTextField.` | Pinned → Easel | EaselsSmoke.testTextCardsInkDeleteUndoAndPersistence, ScenarioWorkflows.testAdHeavySiteTamingPipeline | covered |
| easelClipCard | `aere.easelClipCard.` | Pinned → Easel | CrossFeatureContent.testBoostATCRuleAndEaselSurviveRelaunch, CrossFeatureContent.testClipToEaselKeepsTheLiveTabAndItsInput … | covered |
| extensionsToolbar | `aere.extensionsToolbar` | Command Bar → Extensions card / toolbar | WebExtensionsSmoke.testZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch | covered |
| extensionToggle | `aere.extensionToggle.` | Command Bar → Extensions card / toolbar | WebExtensionsSmoke.testZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch | covered |
| extensionRemove | `aere.extensionRemove.` | Command Bar → Extensions card / toolbar | WebExtensionsSmoke.testZipExtensionInjectsShowsItsPopupTogglesAndSurvivesRelaunch | covered |
| extensionPrivateToggle | `aere.extensionPrivateToggle.` | Command Bar → Extensions card / toolbar | PrivateExtensionsSmoke.testIncognitoGetsNothingUntilAllowedThenButtonPopupAndContentScriptWithPrivateData | covered |
| extensionRow | `aere.extensionRow.` | Command Bar → Extensions card / toolbar | WebExtensionsSmoke (helper) | covered |
| extensionErrorBanner | `aere.extensionErrorBanner` | Command Bar → Extensions card / toolbar | AdversarialLimits.testHostileArchivesShowAnErrorAndInstallNothing, WebExtensionsSmoke.testCRXDeniedPermissionBadPackagesAndProfileIsolation … | covered |
| extensionsManager | `aere.extensionsManager` | Command Bar → Extensions card / toolbar | SettingsAudit.testEveryCardFitsInLightAndDark, ShortcutsAudit (helper) … | covered (+M10) |
| extensionLoadButton | `aere.extensionLoadButton` | Command Bar → Extensions card / toolbar | ExtensionTestSupport (helper), WebExtensionsSmoke (helper) | covered |
| extensionPermissionCard | `aere.extensionPermissionCard` | Command Bar → Extensions card / toolbar | AdversarialLimits.testHostileArchivesShowAnErrorAndInstallNothing, ExtensionTestSupport (helper) … | covered |
| extensionPermissionAllow | `aere.extensionPermissionAllow` | Command Bar → Extensions card / toolbar | ExtensionTestSupport (helper), PrivateExtensionsSmoke.testAllowedAtInstallIsStoredAndComesBackAfterARelaunch … | covered |
| extensionPermissionDeny | `aere.extensionPermissionDeny` | Command Bar → Extensions card / toolbar | ExtensionTestSupport (helper), PrivateExtensionsSmoke.testAllowedAtInstallIsStoredAndComesBackAfterARelaunch … | covered |
| extensionPermissionAllowPrivate | `aere.extensionPermissionAllowPrivate` | Command Bar → Extensions card / toolbar | PrivateExtensionsSmoke.testAllowedAtInstallIsStoredAndComesBackAfterARelaunch, PrivateExtensionsSmoke.testIncognitoGetsNothingUntilAllowedThenButtonPopupAndContentScriptWithPrivateData | covered |
| extensionPopup | `aere.extensionPopup` | Command Bar → Extensions card / toolbar | AdversarialRapidFire.testClosingTheActiveTabUnderAnExtensionPopup, ExtensionTestSupport (helper) … | covered |
| littleArcPanel | `aere.littleArcPanel` | Little Arc panel (⌥⌘N, external links) | LittleArcSmoke (helper), LittleArcSmoke.testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage | covered |
| littleArcSpaceOption | `aere.littleArcSpaceOption.` | Little Arc panel (⌥⌘N, external links) | LittleArcSmoke.testShortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback | covered |
| littleArcBackButton | `aere.littleArcBackButton` | Little Arc panel (⌥⌘N, external links) | LittleArcSmoke.testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage | covered |
| littleArcForwardButton | `aere.littleArcForwardButton` | Little Arc panel (⌥⌘N, external links) | ControlsAudit.testFindCloseAndPeekAndLittleArcForwardButtons | **new in M10** |
| littleArcAddressInput | `aere.littleArcAddressInput` | Little Arc panel (⌥⌘N, external links) | LittleArcSmoke.testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage, LittleArcSmoke.testShortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback | covered |
| littleArcCopyURLButton | `aere.littleArcCopyURLButton` | Little Arc panel (⌥⌘N, external links) | LittleArcSmoke.testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage | covered |
| littleArcCloseButton | `aere.littleArcCloseButton` | Little Arc panel (⌥⌘N, external links) | LittleArcSmoke.testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage, LittleArcSmoke.testShortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback | covered |
| littleArcFavicon | `aere.littleArcFavicon` | Little Arc panel (⌥⌘N, external links) | FaviconsSmoke.testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc | covered |
| littleArcSpacePicker | `aere.littleArcSpacePicker` | Little Arc panel (⌥⌘N, external links) | LittleArcSmoke.testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage | covered |
| littleArcPromoteButton | `aere.littleArcPromoteButton` | Little Arc panel (⌥⌘N, external links) | CrossFeatureContent.testATCMatchedLinksSkipLittleArcAndUnmatchedOnesUseIt, CrossFeatureLayout.testLittleArcPromotionThenSplitKeepsTypedInput … | covered |
| littleArcContent | `aere.littleArcContent` | Little Arc panel (⌥⌘N, external links) | — | uncovered: container |
| littleArcPage | `aere.littleArcPage` | Little Arc panel (⌥⌘N, external links) | — | uncovered: container |
| mediaPlayPauseButton | `aere.mediaPlayPauseButton` | Sidebar mini-player | CrossFeatureContent.testMiniPlayerControlsAnotherSpacesMedia, MediaSmoke.testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab | covered |
| mediaMuteButton | `aere.mediaMuteButton` | Sidebar mini-player | MediaSmoke.testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab | covered |
| mediaPiPButton | `aere.mediaPiPButton` | Sidebar mini-player | MediaSmoke.testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab, MediaSmoke.testPictureInPictureFromTheMiniPlayer | covered |
| mediaExitPiPButton | `aere.mediaExitPiPButton` | Sidebar mini-player | MediaSmoke.testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab, MediaSmoke.testPictureInPictureFromTheMiniPlayer | covered |
| mediaControlsBar | `aere.mediaControlsBar` | Sidebar mini-player | CrossFeatureContent.testMiniPlayerControlsAnotherSpacesMedia, CrossFeatureLayout.testSidebarCollapseWidensSplitAndKeepsMiniPlayer … | covered |
| mediaControlsTitle | `aere.mediaControlsTitle` | Sidebar mini-player | CrossFeatureContent.testMiniPlayerControlsAnotherSpacesMedia, MediaSmoke.testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab | covered |
| completed | `aere.onboarding.completed` | Defaults key | — | uncovered: defaults key, covered through the first-launch tests |
| pending | `aere.onboarding.pending` | Defaults key | — | uncovered: defaults key, covered through the interrupted-run test |
| searchEngine | `aere.searchEngine` | Defaults key | — | uncovered: defaults key, covered by SettingsAudit relaunch |
| always | `aere.reduceMotion.always` | Defaults key | — | uncovered: defaults key, covered by SettingsAudit relaunch |
| searchEngine | `aere.settings.searchEngine` | Settings (⌘,) | SettingsAudit.testSearchEngineChoiceChangesSearchURLsAndPersists, OnboardingSmoke.testReplayFromCommandBarAndSettings | covered (+M10) |
| settingsPane | `aere.settingsPane` | Settings (⌘,) | — | uncovered: container (whole pane checked in SettingsAudit layout test) |
| contentBlockingToggle | `aere.settings.contentBlockingToggle` | Settings (⌘,) | SettingsAudit.testBlockingSwitchCoversEverySpaceAndPersists, OnboardingSmoke.testReplayFromCommandBarAndSettings | covered (+M10) |
| reduceMotionToggle | `aere.settings.reduceMotionToggle` | Settings (⌘,) | SettingsAudit.testAlwaysReduceMotionStillsTheLoadingMarkAndPersists | **new in M10** |
| filterListsToggle | `aere.settings.filterListsToggle` | Settings (⌘,) | BlockListsSmoke.testUpdateNowButtonAsksAgainWithConditionalRequests | covered |
| defaultBrowserButton | `aere.settings.defaultBrowserButton` | Settings (⌘,) | SettingsAudit.testDefaultBrowserImportAndReplayButtons, SettingsAudit.testSettingsPaneFitsInLightAndDark … | covered (+M10) |
| importButton | `aere.settings.importButton` | Settings (⌘,) | SettingsAudit.testDefaultBrowserImportAndReplayButtons | **new in M10** |
| replayOnboardingButton | `aere.settings.replayOnboardingButton` | Settings (⌘,) | SettingsAudit.testDefaultBrowserImportAndReplayButtons, OnboardingSmoke.testReplayFromCommandBarAndSettings | covered (+M10) |
| defaultBrowserNote | `aere.settings.defaultBrowserNote` | Settings (⌘,) | SettingsAudit.testDefaultBrowserImportAndReplayButtons | **new in M10** |
| searchEngine | `aere.settings.searchEngine.` | Settings (⌘,) | SettingsAudit.testSearchEngineChoiceChangesSearchURLsAndPersists, OnboardingSmoke.testReplayFromCommandBarAndSettings | covered (+M10) |
| example | `aere.example` | Onboarding | OnboardingFixtures (helper) | covered |
| importProfilePicker | `aere.onboarding.importProfilePicker` | Onboarding (import / customize) | OnboardingSmoke.testImportChromeBookmarksHistoryAndProfiles | covered |
| importPanel | `aere.onboarding.importPanel` | Onboarding (import / customize) | — | uncovered: container |
| importButton | `aere.onboarding.importButton` | Onboarding (import / customize) | OnboardingSmoke.testImportArcSpacesAndPinnedTabs, OnboardingSmoke.testImportChromeBookmarksHistoryAndProfiles … | covered |
| importFileButton | `aere.onboarding.importFileButton` | Onboarding (import / customize) | OnboardingSmoke.testImportNetscapeBookmarksFile | covered |
| openPrivacySettingsButton | `aere.onboarding.openPrivacySettingsButton` | Onboarding (import / customize) | OnboardingSmoke.testImportSafariAndFullDiskAccessCard | covered |
| retryImportButton | `aere.onboarding.retryImportButton` | Onboarding (import / customize) | OnboardingSmoke.testImportSafariAndFullDiskAccessCard | covered |
| fullDiskAccessCard | `aere.onboarding.fullDiskAccessCard` | Onboarding (import / customize) | OnboardingSmoke.testImportSafariAndFullDiskAccessCard | covered |
| privacyNote | `aere.onboarding.privacyNote` | Onboarding (import / customize) | OnboardingSmoke.testDetectsOnlyTheBrowsersThatArePresent | covered |
| noBrowsersNote | `aere.onboarding.noBrowsersNote` | Onboarding (import / customize) | OnboardingSmoke.testDetectsOnlyTheBrowsersThatArePresent | covered |
| importProfile | `aere.onboarding.importProfile.` | Onboarding (import / customize) | OnboardingSmoke.testImportChromeBookmarksHistoryAndProfiles | covered |
| spaceNameField | `aere.onboarding.spaceNameField` | Onboarding (import / customize) | OnboardingSmoke.testCustomizeAppliesLiveAndPersists | covered |
| profileNameField | `aere.onboarding.profileNameField` | Onboarding (import / customize) | OnboardingSmoke.testCustomizeAppliesLiveAndPersists | covered |
| customizePanel | `aere.onboarding.customizePanel` | Onboarding (import / customize) | — | uncovered: container |
| searchEngine | `aere.onboarding.searchEngine.` | Onboarding (import / customize) | OnboardingSmoke.testCustomizeAppliesLiveAndPersists | covered |
| contentBlockingToggle | `aere.onboarding.contentBlockingToggle` | Onboarding (import / customize) | BlockListsSmoke.testOnboardingOffersTheListsOffByDefaultAndOnlyWithBlockingOn, OnboardingSmoke.testCustomizeAppliesLiveAndPersists | covered |
| reduceMotionToggle | `aere.onboarding.reduceMotionToggle` | Onboarding (import / customize) | OnboardingSmoke.testAlwaysReduceMotionToggleTakesEffectAndPersists | covered |
| filterListsToggle | `aere.onboarding.filterListsToggle` | Onboarding (import / customize) | BlockListsSmoke.testOnboardingOffersTheListsOffByDefaultAndOnlyWithBlockingOn | covered |
| defaultBrowserButton | `aere.onboarding.defaultBrowserButton` | Onboarding (import / customize) | OnboardingSmoke.testCustomizeAppliesLiveAndPersists | covered |
| defaultBrowserNote | `aere.onboarding.defaultBrowserNote` | Onboarding (import / customize) | — | uncovered: label, not asserted (the button is counted) |
| canvas | `aere.onboarding.canvas` | Onboarding | — | uncovered: drawing surface (pixel tests) |
| spaceColor | `aere.onboarding.spaceColor.` | Onboarding | OnboardingSmoke.testCustomizeAppliesLiveAndPersists | covered |
| progress | `aere.onboarding.progress` | Onboarding | OnboardingSmoke.testNextAndBackReachEveryScene | covered |
| skipButton | `aere.onboarding.skipButton` | Onboarding | OnboardingSmoke.testSkipButtonAndEscapeOpenTheBrowser | covered |
| backButton | `aere.onboarding.backButton` | Onboarding | OnboardingSmoke.testNextAndBackReachEveryScene | covered |
| nextButton | `aere.onboarding.nextButton` | Onboarding | OnboardingSmoke.testCustomizeAppliesLiveAndPersists, OnboardingSmoke.testMalformedAndEmptyProfilesFailGracefully … | covered |
| bar | `aere.onboarding.bar` | Onboarding | — | uncovered: container |
| browser | `aere.onboarding.browser.` | Onboarding | OnboardingSmoke.testDetectsOnlyTheBrowsersThatArePresent, OnboardingSmoke.testMalformedAndEmptyProfilesFailGracefully | covered |
| importStatus | `aere.onboarding.importStatus` | Onboarding | — | uncovered: status label, not asserted (import results are asserted) |
| customizePreview | `aere.onboarding.customizePreview` | Onboarding | — | uncovered: drawing (snapshot only) |
| openPendingLinkButton | `aere.onboarding.openPendingLinkButton` | Onboarding window | OnboardingSmoke.testLaunchURLOpensAfterFinishing | covered |
| pendingLinkBanner | `aere.onboarding.pendingLinkBanner` | Onboarding window | OnboardingSmoke.testLaunchURLOpensAfterFinishing | covered |
| onboardingWindow | `aere.onboardingWindow` | Onboarding window | OnboardingSmoke.testNotShownUnderTestsByDefaultButShownWithFlag, OnboardingTestSupport (helper) | covered |
| findInput | `aere.findInput` | ⌘F find bar | AdversarialRapidFire.testClosingATabUnderItsTransientSurfaces, DailyChromeSmoke.testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane … | covered |
| findPrevButton | `aere.findPrevButton` | ⌘F find bar | DailyChromeSmoke.testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane | covered |
| findNextButton | `aere.findNextButton` | ⌘F find bar | DailyChromeSmoke.testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane | covered |
| findCaseSensitiveToggle | `aere.findCaseSensitiveToggle` | ⌘F find bar | DailyChromeSmoke.testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane | covered |
| findCloseButton | `aere.findCloseButton` | ⌘F find bar | ControlsAudit.testFindCloseAndPeekAndLittleArcForwardButtons | **new in M10** |
| findBar | `aere.findBar` | ⌘F find bar | SettingsAudit.testEveryCardFitsInLightAndDark, DailyChromeSmoke.testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane … | covered (+M10) |
| findMatchLabel | `aere.findMatchLabel` | ⌘F find bar | ShortcutsAudit (helper), AdversarialRapidFire.testClosingATabUnderItsTransientSurfaces … | covered (+M10) |
| downloadCancelButton | `aere.downloadCancelButton.` | Downloads popover / site settings card / zoom indicator | DailyChromeSmoke.testDownloadsPopoverShowsProgressCancelsRevealsAndClears | covered |
| downloadRow | `aere.downloadRow.` | Downloads popover / site settings card / zoom indicator | DailyChromeSmoke.testDownloadsPopoverShowsProgressCancelsRevealsAndClears | covered |
| downloadRevealButton | `aere.downloadRevealButton.` | Downloads popover / site settings card / zoom indicator | DailyChromeSmoke.testDownloadsPopoverShowsProgressCancelsRevealsAndClears | covered |
| downloadsPopover | `aere.downloadsPopover` | Downloads popover / site settings card / zoom indicator | SettingsAudit.testEveryCardFitsInLightAndDark, CrossFeatureProfiles.testIncognitoDownloadIsListedOnlyThereAndPurgedOnClose … | covered (+M10) |
| downloadsClearButton | `aere.downloadsClearButton` | Downloads popover / site settings card / zoom indicator | DailyChromeSmoke.testDownloadsPopoverShowsProgressCancelsRevealsAndClears | covered |
| contentBlockerToggle | `aere.contentBlockerToggle` | Downloads popover / site settings card / zoom indicator | ContentBlockingSmoke.testStarterListBlocksAndTheSiteSwitchTurnsItOffAndOn | covered |
| sitePermissionsCard | `aere.sitePermissionsCard` | Downloads popover / site settings card / zoom indicator | SettingsAudit.testEveryCardFitsInLightAndDark, DailyChromeSmoke.testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested … | covered (+M10) |
| sitePermissionValue | `aere.sitePermissionValue.` | Downloads popover / site settings card / zoom indicator | DailyChromeSmoke.testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested | covered |
| zoomIndicator | `aere.zoomIndicator` | Downloads popover / site settings card / zoom indicator | DailyChromeSmoke.testZoomIsPerOriginShowsAnIndicatorAndPersists | covered |
| readerCloseButton | `aere.readerCloseButton` | ⇧⌘R Reader | CrossFeatureContent.testReaderOnABoostedArticleKeepsTheBoost | covered |
| readerOverlay | `aere.readerOverlay` | ⇧⌘R Reader | RealSiteRegressions.testReaderSkipsHiddenListsAndPageFurniture, SettingsAudit.testEveryCardFitsInLightAndDark … | covered (+M10) |
| readerText | `aere.readerText` | ⇧⌘R Reader | RealSites.testFindZoomAndReaderOnALongArticle | opt-in real sites only |
| peekBackButton | `aere.peekBackButton` | ⇧-click → Peek | ControlsAudit.testFindCloseAndPeekAndLittleArcForwardButtons, PeekSmoke.testShiftClickPeeksOnTheSpaceProfileAndExpandKeepsTheLivePage | covered (+M10) |
| peekForwardButton | `aere.peekForwardButton` | ⇧-click → Peek | ControlsAudit.testFindCloseAndPeekAndLittleArcForwardButtons | **new in M10** |
| peekExpandButton | `aere.peekExpandButton` | ⇧-click → Peek | PeekSmoke.testShiftClickPeeksOnTheSpaceProfileAndExpandKeepsTheLivePage | covered |
| peekCloseButton | `aere.peekCloseButton` | ⇧-click → Peek | FaviconsSmoke.testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc, PeekSmoke (helper) | covered |
| peekFavicon | `aere.peekFavicon` | ⇧-click → Peek | FaviconsSmoke.testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc | covered |
| peekOverlay | `aere.peekOverlay` | ⇧-click → Peek | SettingsAudit.testEveryCardFitsInLightAndDark, AdversarialRapidFire.testDeletingAProfileWithOpenSplitsEaselsPeekAndLittleArc … | covered (+M10) |
| peekContent | `aere.peekContent` | ⇧-click → Peek | — | uncovered: container |
| addressDisplay | `aere.addressDisplay` | Sidebar rows / pill | ControlsAudit.testSidebarButtonsAndTheStartPage, RealSiteRegressions.testAddressPillDropsLeadingLabelsInsteadOfTheMiddle … | covered (+M10) |
| securityIndicator | `aere.securityIndicator` | Sidebar rows / pill | BrowserShellSmoke.testCommandBarOpensURLInNewTabAndNavigationControlsWork, BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights | covered |
| newTabButton | `aere.newTabButton` | Sidebar rows / pill | ControlsAudit.testSidebarButtonsAndTheStartPage, BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights | covered (+M10) |
| tabCloseButton | `aere.tabCloseButton.` | Sidebar rows / pill | BrowserShellSmoke.testTabSwitchReparentsLiveWebViewWithoutReloadAndCloseReopen | covered |
| tabRow | `aere.tabRow.` | Sidebar rows / pill | AdversarialInput.testThePillNeverShowsCredentialsAndShowsIDNsAsPunycode, AdversarialPages.testHugeAndDeceptiveTitlesAreSingleLineAndBounded … | covered |
| spaceButton | `aere.spaceButton.` | Sidebar rows / pill | DesignSystemSmoke.testChoosingASpaceRetintsTheBezel, DesignSystemSmoke.testLogoMarkAndChromeIdentifiersRenderInTheMainWindow … | covered |
| folderRow | `aere.folderRow.` | Sidebar rows / pill | SidebarDragDropSmoke.testRealMouseDragsReorderTodayPinAndFileIntoFoldersWithoutReload, SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| favoritesGrid | `aere.favoritesGrid` | Sidebar rows / pill | SidebarDragDropSmoke.testFavoritesDropSlotReorderAndSpaceDotMove, SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| favoriteTile | `aere.favoriteTile.` | Sidebar rows / pill | FaviconsSmoke.testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc, SidebarDragDropSmoke.testFavoritesDropSlotReorderAndSpaceDotMove … | covered |
| profileSelector | `aere.profileSelector` | Sidebar rows / pill | ProfilesSmoke.testIncognitoWindowUsesThrowawayStoreAndRecordsNothing, ProfilesSmoke.testProfilesIsolateCookiesAndLocalStorage … | covered |
| sidebarDropIndicator | `aere.sidebarDropIndicator` | Sidebar drag | SidebarDragDropSmoke (helper) | covered |
| newFolderButton | `aere.newFolderButton` | Sidebar | ControlsAudit.testSidebarButtonsAndTheStartPage | **new in M10** |
| newEaselButton | `aere.newEaselButton` | Sidebar | EaselsSmoke.testTextCardsInkDeleteUndoAndPersistence | covered |
| clipToEaselButton | `aere.clipToEaselButton` | Sidebar | RealSiteRegressions.testAddressPillDropsLeadingLabelsInsteadOfTheMiddle, CrossFeatureContent.testBoostATCRuleAndEaselSurviveRelaunch … | covered (+M10) |
| newSpaceButton | `aere.newSpaceButton` | Sidebar | DesignSystemSmoke.testLogoMarkAndChromeIdentifiersRenderInTheMainWindow, SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel | covered |
| archivedTabsButton | `aere.archivedTabsButton` | Sidebar | HibernationArchiveSmoke.testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem | covered |
| downloadsButton | `aere.downloadsButton` | Sidebar | DailyChromeSmoke.testDownloadsPopoverShowsProgressCancelsRevealsAndClears | covered |
| readerModeButton | `aere.readerModeButton` | Sidebar | RealSiteRegressions.testAddressPillDropsLeadingLabelsInsteadOfTheMiddle, RealSiteRegressions.testReaderSkipsHiddenListsAndPageFurniture … | covered (+M10) |
| sitePermissionsButton | `aere.sitePermissionsButton` | Sidebar | RealSiteRegressions.testAddressPillDropsLeadingLabelsInsteadOfTheMiddle, DailyChromeSmoke.testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested | covered (+M10) |
| boostsButton | `aere.boostsButton` | Sidebar | RealSiteRegressions.testAddressPillDropsLeadingLabelsInsteadOfTheMiddle, BoostsSmoke (helper) | covered (+M10) |
| sidebar | `aere.sidebar` | Sidebar | ShortcutsAudit (helper), ShortcutsAudit.testPageShortcutsFireWhileAPageFieldHasFocusAndTypeNothingIntoIt … | covered (+M10) |
| pinnedSection | `aere.pinnedSection` | Sidebar | SidebarDragDropSmoke.testRealMouseDragsReorderTodayPinAndFileIntoFoldersWithoutReload, SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| todaySection | `aere.todaySection` | Sidebar | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights | covered |
| spaceSwitcher | `aere.spaceSwitcher` | Sidebar | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights, DesignSystemSmoke.testLogoMarkAndChromeIdentifiersRenderInTheMainWindow | covered |
| sidebarToggleButton | `aere.sidebarToggleButton` | Sidebar | BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights, BrowserShellSmoke.testSidebarCollapseExpandsWebContainerAndRestores | covered |
| navBackButton | `aere.navBackButton` | Sidebar | ControlsAudit.testSidebarButtonsAndTheStartPage, BrowserShellSmoke.testCommandBarOpensURLInNewTabAndNavigationControlsWork … | covered (+M10) |
| navForwardButton | `aere.navForwardButton` | Sidebar | ControlsAudit.testSidebarButtonsAndTheStartPage, BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights | covered (+M10) |
| navReloadStopButton | `aere.navReloadStopButton` | Sidebar | BrowserShellSmoke.testCommandBarOpensURLInNewTabAndNavigationControlsWork, BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights | covered |
| spaceNameInput | `aere.spaceNameInput` | Space editor / profiles / archive / rename cards | SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel | covered |
| spaceThemePicker | `aere.spaceThemePicker` | Space editor / profiles / archive / rename cards | — | uncovered: container (theme chips covered) |
| spaceProfilePicker | `aere.spaceProfilePicker` | Space editor / profiles / archive / rename cards | — | uncovered: container (profile chips covered) |
| spaceEditorPopover | `aere.spaceEditorPopover` | Space editor / profiles / archive / rename cards | ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons, SettingsAudit.testEveryCardFitsInLightAndDark … | covered (+M10) |
| spaceEditorError | `aere.spaceEditorError` | Space editor / profiles / archive / rename cards | SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel | covered |
| spaceThemeOption | `aere.spaceThemeOption.` | Space editor / profiles / archive / rename cards | SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel | covered |
| spaceProfileOption | `aere.spaceProfileOption.` | Space editor / profiles / archive / rename cards | SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel | covered |
| spaceSaveButton | `aere.spaceSaveButton` | Space editor / profiles / archive / rename cards | SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel | covered |
| spaceCancelButton | `aere.spaceCancelButton` | Space editor / profiles / archive / rename cards | SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel | covered |
| spaceDeleteButton | `aere.spaceDeleteButton` | Space editor / profiles / archive / rename cards | ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons | **new in M10** |
| profileOptions | `aere.profileOptions` | Space editor / profiles / archive / rename cards | — | uncovered: container (profile chips covered) |
| profileSwitcher | `aere.profileSwitcher` | Space editor / profiles / archive / rename cards | SettingsAudit.testEveryCardFitsInLightAndDark, ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered (+M10) |
| profileOption | `aere.profileOption.` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| manageProfilesButton | `aere.manageProfilesButton` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| newIncognitoWindowButton | `aere.newIncognitoWindowButton` | Space editor / profiles / archive / rename cards | ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons | **new in M10** |
| profileNameInput | `aere.profileNameInput` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| profilesManagerSheet | `aere.profilesManagerSheet` | Space editor / profiles / archive / rename cards | SettingsAudit.testEveryCardFitsInLightAndDark, ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered (+M10) |
| profileManagerError | `aere.profileManagerError` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| newProfileButton | `aere.newProfileButton` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| profileSaveButton | `aere.profileSaveButton` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| newIncognitoButton | `aere.newIncognitoButton` | Space editor / profiles / archive / rename cards | ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons | **new in M10** |
| profilesDoneButton | `aere.profilesDoneButton` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| profileRow | `aere.profileRow.` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| renameProfileButton | `aere.renameProfileButton.` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| deleteProfileButton | `aere.deleteProfileButton.` | Space editor / profiles / archive / rename cards | ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData | covered |
| archiveDrawer | `aere.archiveDrawer` | Space editor / profiles / archive / rename cards | SettingsAudit.testEveryCardFitsInLightAndDark, HibernationArchiveSmoke.testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem | covered (+M10) |
| archiveEmptyLabel | `aere.archiveEmptyLabel` | Space editor / profiles / archive / rename cards | ControlsAudit.testSpaceDeleteIncognitoArchiveAndSiteResetButtons | **new in M10** |
| archiveClearButton | `aere.archiveClearButton` | Space editor / profiles / archive / rename cards | HibernationArchiveSmoke.testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem | covered |
| archivedRow | `aere.archivedRow.` | Space editor / profiles / archive / rename cards | HibernationArchiveSmoke.testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem | covered |
| archivedRestoreButton | `aere.archivedRestoreButton.` | Space editor / profiles / archive / rename cards | HibernationArchiveSmoke.testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem | covered |
| renameInput | `aere.renameInput` | Space editor / profiles / archive / rename cards | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| renameCard | `aere.renameCard` | Space editor / profiles / archive / rename cards | SettingsAudit.testEveryCardFitsInLightAndDark, SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered (+M10) |
| renameSaveButton | `aere.renameSaveButton` | Space editor / profiles / archive / rename cards | SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus | covered |
| sqlite | `aere.sqlite` | Defaults key | AdversarialPersistence (helper), AdversarialPersistence.testCorruptDatabaseIsMovedAsideAndAFreshOneStarts … | covered |

### Added in M12a (History and clearing browsing data)

Every new control is pressed by `Smoke/HistorySmokeE2ETests` (9 tests); details in `docs/features/daily-driver-basics.md`.
`Suite/AdversarialHistoryE2ETests` (13 tests, the M12a QA pass) presses them again under stress: real clicks on rows, × and Forget, real Return / Tab / Esc / ⌘Y keys, toggles and Clear while a clear runs, both cards in a 560 × 420 window in Light and Dark. No new identifiers.

| What | Added | How it is covered |
|---|---|---|
| `BrowserShortcut` | ⌘Y (`showHistory`) | Real key equivalent from a focused page field in `ShortcutsAudit.testPageShortcutsFireWhileAPageFieldHasFocusAndTypeNothingIntoIt` and `HistorySmoke.testCommandYMenuItemsAndCommandBarOpenTheCards`; in an incognito window in `HistorySmoke.testIncognitoRecordsNothingAndHasNoHistory` (handled, nothing opens). |
| Menu bar items | History ▸ Show All History (⌘Y), History ▸ Clear History… (25 items now) | Both run in `ShortcutsAudit.testMenuBarItemsRunTheirActions` and `HistorySmoke.testCommandYMenuItemsAndCommandBarOpenTheCards`. The Tools menu lists `AppCommand.toolsMenuCommands` (every command except the two History ones, which have their own menu). |
| Command Bar app commands | Show History, Clear Browsing Data (10 commands now) | Typed into the Command Bar ("show history", "clear browsing data", "clear hist") in `HistorySmoke.testCommandYMenuItemsAndCommandBarOpenTheCards`. |

| Control | Identifier | Test | Status |
|---|---|---|---|
| History card | `aere.historyCard` (in `aere.historyOverlay`) | every `HistorySmoke` test | new in M12a |
| Search field | `aere.historySearchField` | `testVisitsAreGroupedByDayNewestFirstAndSearchNarrows` (real keys, Return), `testOpeningAndDeletingRowsAndTheListCap` | new in M12a |
| List | `aere.historyList` | `testOpeningAndDeletingRowsAndTheListCap` (200-row cap, real scroll-wheel events) | new in M12a |
| Day headers | `aere.historyDayHeader.<n>` | `testVisitsAreGroupedByDayNewestFirstAndSearchNarrows`, `testDeletionsAndClearsSurviveARelaunch` | new in M12a |
| Rows | `aere.historyRow.<n>` | `testOpeningAndDeletingRowsAndTheListCap` (real click) | new in M12a |
| Open buttons | `aere.historyOpenButton.<n>` | `testOpeningAndDeletingRowsAndTheListCap` | new in M12a |
| Delete buttons | `aere.historyDeleteButton.<n>` | `testOpeningAndDeletingRowsAndTheListCap`, `testDeletionsAndClearsSurviveARelaunch` | new in M12a |
| Empty label | `aere.historyEmptyLabel` | `testVisitsAreGroupedByDayNewestFirstAndSearchNarrows` (empty history and no match) | new in M12a |
| Clear History… | `aere.historyClearButton` | `testClearLastHourRemovesHistoryCookiesAndStorage`, `testCommandYMenuItemsAndCommandBarOpenTheCards` | new in M12a |
| Clear card | `aere.clearDataCard` (in `aere.clearDataOverlay`) | every clearing test, `testCardsInLightAndDark` | new in M12a |
| Range picker | `aere.clearDataRange` (items `aere.clearDataRange.{lastHour,today,todayAndYesterday,all}`) | `testClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits` | new in M12a |
| Toggles | `aere.clearDataHistory`, `aere.clearDataSiteData`, `aere.clearDataCache` | `testClearingOnlyHistoryKeepsCookiesAndRangesKeepOlderVisits` (incl. all off: Clear disabled) | new in M12a |
| Cancel / Clear | `aere.clearDataCancelButton`, `aere.clearDataConfirmButton` | `testCommandYMenuItemsAndCommandBarOpenTheCards`, every clearing test | new in M12a |
| Forget This Site | `aere.siteForgetButton` | `testForgetThisSiteRemovesOnlyThatSitesHistoryAndData` (asks, then forgets), hidden in incognito | new in M12a |

Snapshots: `m12a-history-card-{light,dark}`, `m12a-history-window-{light,dark}`, `m12a-clear-data-card-{light,dark}`, `m12a-clear-data-card-in-window-light`, `m12a-history-search-empty-light`, `m12a-site-settings-forget-light`.

### Added in M12b (Print, Export as PDF, Save Page As, ask where to save)

Every new control and entry point is used by `Smoke/PrintSaveSmokeE2ETests` (8 tests); details in `docs/features/daily-driver-basics.md`. Print jobs and save panels are answered by the engine's test hooks (`printResponder`, `savePanelResponder`), so no panel shows and nothing reaches a printer or the real Downloads folder.

| What | Added | How it is covered |
|---|---|---|
| `BrowserShortcut` | ⌘P (`print`), ⇧⌘S (`savePageAs`) | Real key equivalents from a focused page field in `ShortcutsAudit.testPageShortcutsFireWhileAPageFieldHasFocusAndTypeNothingIntoIt`, `PrintSaveSmoke.testPrintSavesThePageAsAPDFWithoutAnyPanel` and `testSavePageAsWritesAWebArchiveThatDecodes` (nothing typed into the page, the sidebar stays); in an incognito window in `testIncognitoPrintsAndSavesWithoutRecordingHistory`; on refused pages in `testPagesThatCantBeSavedShowANoticeAndWriteNothing`. |
| Menu bar items | File ▸ Save Page As… (⇧⌘S), File ▸ Export as PDF…, File ▸ Print… (⌘P) (3 new) | All three run in `ShortcutsAudit.testMenuBarItemsRunTheirActions` (each writes its file) and in the PrintSave print / export / save tests. Print… replaces the standard print group (Page Setup is gone). |
| Command Bar app commands | Print, Export as PDF, Save Page As (3 new; the only three an incognito window offers) | Typed ("print", "export as pdf", "save page as") in the PrintSave tests, in a normal and an incognito window. Left out of the Tools menu. |
| Settings | "Ask where to save each download" | Pressed in `SettingsAudit.testAskWhereToSaveDownloadsAsksAndPersists` (download asks, relaunch, off again) and `PrintSaveSmoke.testAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp` (chosen file, replace, Cancel, relaunch); laid out in Light and Dark by `SettingsAudit.testSettingsPaneFitsInLightAndDark`. |

| Control | Identifier | Test | Status |
|---|---|---|---|
| Page notice | `aere.pageNotice` | `testPagesThatCantBeSavedShowANoticeAndWriteNothing` (each refusal's message and kind), `testExportAsPDFWritesTheWholeLongPageOnSeveralPages` ("Saved …"), `testCancellingTheSavePanelWritesNothing` (hidden after Cancel), `testNoticeInLightAndDark` | new in M12b |
| Ask where to save switch | `aere.settings.askDownloadLocationToggle` | `SettingsAudit.testAskWhereToSaveDownloadsAsksAndPersists`, `PrintSaveSmoke.testAskWhereToSaveDownloadsUsesTheChosenFileAndCancelCleansUp` | new in M12b |
| Defaults key | `aere.downloads.askWhereToSave` | read back after a relaunch in both tests above | new in M12b |

Snapshots: `m12b-export-saved-light`, `m12b-refused-start-page-light`, `m12b-incognito-saved`, `m12b-notice-{saved,problem}-{light,dark}`; output copies `m12b-print.pdf`, `m12b-export-long.pdf`.

#### M12b QA (`Suite/AdversarialPrintSaveE2ETests`, 12 tests)

Adversarial tests on top of the smoke class; every test and finding is listed in `docs/features/daily-driver-basics.md` (12b, "QA" and "QA findings"). Bugs fixed: long pages cut off at 14 400 pt (#121), pages mixed by a navigation during export (#122), a replaced file destroyed by a failed download and a chosen folder deleted (#123), lines duplicated or split at page breaks (#124), plus the notice wording, invisible file names and the find bar in narrow windows (#125).

| What | How it is covered now |
|---|---|
| ⌘P / ⇧⌘S as real key equivalents | Pressed twice quickly, with a save panel open (refused as busy), in Split View (each focused pane), with a Peek open, in incognito, on empty / framed / print-CSS pages |
| Export as PDF | Hostile titles, unwritable destinations, navigation and tab / window close mid-export, a 320 000 px page (cap note), a 36 000 px article (past 14 400 pt), a 3000 px line and image, an empty page, iframes of both loopback origins, `@media print`, non-Latin text, a page changing every 15 ms, 75 % and 150 % zoom |
| Save Page As | Stylesheet, script, image and iframe archived; reopened from `file:`; crashed page refused |
| Ask where to save | Replace + failure mid-stream, replace + cancel from the list, replace + success, a folder as the destination, two downloads to one path, panels open together and answered out of order, the switch turned off while a panel is open, cancel from the list while the panel is open, incognito |
| `aere.pageNotice` | Narrow window (640 × 460) with the find bar and zoom indicator: inside the card, no overlap; replaced by a newer message with its own timer; hides itself; Light and Dark |
| Test hooks added | `WebKitTabEngine.savePanelDeferredResponder` (a panel answered later), `LocalHTTPFixtureServer.HTTPResponse.declaredLength` (a body shorter than its Content-Length) |

Snapshots: `m12b-qa-notice-narrow-{light,dark}`, `m12b-qa-notice-hidden-{light,dark}`, `m12b-qa-unwritable-notice-light`. Metrics lines start with `M12BQA-METRIC` (export page counts, navigation outcomes per delay).

### Added in M12c (Passwords: save, autofill, manager)

Every new control is pressed by `Smoke/PasswordsSmokeE2ETests` (9 tests); details are in `docs/features/daily-driver-basics.md` (12c).
- Logins are typed with real key events and submitted with real Return presses and clicks.
- The store is the in-memory test store. **The Keychain backend (`KeychainPasswordStore`) is not run by any test**: it refuses to run under the test host.
- "Confirm it's you" is answered by `PasswordManager.authenticationResponder`. No LocalAuthentication prompt is shown.
- Copies go to a private named pasteboard.

| What | Added | How it is covered |
|---|---|---|
| `BrowserShortcut` | none | — |
| Menu bar items | Tools ▸ Saved Passwords… (from `AppCommand.toolsMenuCommands`) | `ShortcutsAudit.testMenuBarItemsRunTheirActions` (opens `aere.passwordsCard`). |
| Command Bar app commands | Passwords (keywords passwords, logins, saved passwords, keychain, password manager) | Typed ("passwords") in `PasswordsSmoke.testPasswordsCardListsSearchesCopiesAndDeletes`; not offered in incognito (`testIncognitoNeverOffersFillsOrOpensTheCard`). |
| Schema | v11 `password_exceptions` | `testUpdateNeverAndNotNow` (row written, removed), `testProfilesKeepTheirOwnLoginsAndDeletingAProfileRemovesThem` (cascade on profile delete, kept across a relaunch), `testOriginRulesAndValueCleaning` (version). |

| Control | Identifier | Test | Status |
|---|---|---|---|
| Save prompt (banner) | `aere.passwordSavePrompt`, message `aere.passwordSaveMessage` | `testTypingAndSubmittingALoginOffersToSaveAndSaveStoresIt` (survives the redirect, pass-through hit test), `testPromptSuggestionsAndCardInLightAndDark` | new in M12c |
| Save / Update | `aere.passwordSaveButton` | save, update, sign-up and change flows | new in M12c |
| Not Now | `aere.passwordNotNowButton` | `testUpdateNeverAndNotNow` (asks again) | new in M12c |
| Never for This Site | `aere.passwordNeverButton` | `testUpdateNeverAndNotNow` | new in M12c |
| Suggestions layer | `aere.passwordSuggestionsLayer` | (container) | new in M12c |
| Suggestions card | `aere.passwordSuggestions` | `testSuggestionsOnlyOnTheExactOriginAndFillingFiresEvents` (Esc, outside click, ↓ ↓ Return), Light / Dark | new in M12c |
| Suggestion rows | `aere.passwordSuggestion.<n>` | same (real click on a row fills) | new in M12c |
| Passwords card | `aere.passwordsCard` (in `aere.passwordsOverlay`) | `testPasswordsCardListsSearchesCopiesAndDeletes`, Light / Dark | new in M12c |
| Search field | `aere.passwordsSearchField` | real keys + `typeText` (user names, sites, no match, cleared) | new in M12c |
| List / rows | `aere.passwordsList`, `aere.passwordRow.<n>` | listing and accessibility values | new in M12c |
| Empty label | `aere.passwordsEmptyLabel` | search with no match | new in M12c |
| Status | `aere.passwordsStatus` | copy denied / copied / deleted messages | new in M12c |
| Copy user name | `aere.passwordCopyUsername.<n>` | copied, no authentication; disabled for "No user name" | new in M12c |
| Copy password | `aere.passwordCopyPassword.<n>` | denied, allowed (concealed type), 5-minute unlock, expiry, reopen, 60 s clear | new in M12c |
| Delete | `aere.passwordDelete.<n>` | asks (`aere.passwordDeleteAsk`), then deletes | new in M12c |
| Never saved | `aere.passwordsNeverHeader`, `aere.passwordException.<n>`, `aere.passwordExceptionRemove.<n>` | `testUpdateNeverAndNotNow` (remove; offers return), `testPasswordsCardListsSearchesCopiesAndDeletes` (search) | new in M12c |

Snapshots: `m12c-save-prompt-{light,dark}`, `m12c-suggestions-{light,dark}`, `m12c-passwords-card-{light,dark}`.

Not covered: the Keychain backend, a real Touch ID / password prompt, and the real `NSPasteboard.general` (by rule); a login inside a same-origin iframe (not supported); real sites' login forms (no sign-ins in real-site QA).

#### M12c QA (`Suite/AdversarialPasswordsE2ETests.swift`, 13 tests)

Adversarial tests on top of the smoke class; every test, finding and security note is listed in `docs/features/daily-driver-basics.md` (12c, "QA findings").

| What | Covered by the QA class |
|---|---|
| New identifiers | none (the QA pass added no controls) |
| Suggestions card | programmatic focus, synthetic events, a "click twice" bait (early clicks ignored, `PasswordSuggestionsLayer.clickDelay`), background tabs, invisible / off-screen / 2 px fields, scrolling away, navigations while open, a transparent cross-origin iframe on top, 6-row cap, the window's bottom-right corner, 150 % page zoom, Light / Dark |
| Save banner | cross-origin redirect (names and saves the submit origin), double submit, closed tab, two tabs, Never across tabs, profile deleted after Save, long user name in a narrow window |
| Passwords card | 530 logins (open, search, scroll to and delete the last row), copy with no authentication answer, a login deleted while shown, clear on quit |
| Page reach | page world can't see `__aerePasswords` or the `aere` handler, fake messages, hooked DOM prototypes never called |
| Origins | another port, localhost vs 127.0.0.1 vs `[::1]`, http vs https, `data:`, `javascript:`, `blob:` |
| Values | Unicode, emoji, NUL, spaces, empty user name, case, 4096-character password, refusals over the limits, exact fill-back |
| Leaks | views, events, `description` / `dump` / `Mirror`, Command Bar, History (POST; GET documented) |
| Schema | a hand-made v10 file migrates to v11 and keeps its data |
| Test hooks added | `PasswordSuggestionsLayer.clickDelay`, `placedAt`, `ignoredEarlyClicks`; `PasswordManager.pageHasKeyboardFocus(_:)` |

Snapshots: `m12c-qa-suggestions-corner-{light,dark}`, `m12c-qa-suggestions-zoomed-{light,dark}`, `m12c-qa-banner-narrow-{light,dark}`, `m12c-qa-banner-light`, `m12c-qa-card-530-light`. Metric lines start with `M12C-METRIC`, notes with `M12C-QA-NOTE`.

### Added in M12d (Translate pages on this Mac)

Every new control is pressed by `Smoke/TranslationSmokeE2ETests` (12 tests); details are in `docs/features/daily-driver-basics.md` (12d).
- The translator is always `FakePageTranslator`. **No test runs `AppleTranslator`**: there are no `LanguageAvailability`, `TranslationSession` or `prepareTranslation()` calls, no download sheet, and no System Settings (Open Language Settings is counted).
- Pages come from the fixture server only.

| What | Added | How it is covered |
|---|---|---|
| `BrowserShortcut` | none | — |
| Menu bar items | View ▸ Translate Page / Show Original (no shortcut) | `ShortcutsAudit.testMenuBarItemsRunTheirActions` (present, no key equivalent, answers on an English page without translating); `TranslationSmoke.testCommandBarAndMenuToggle` (translates, the item is renamed to Show Original, restores). |
| Command Bar app commands | Translate Page (keywords translate page, translate, translation, translate this page, language, show original; one of `pageCommands`, so offered in incognito) | `testCommandBarAndMenuToggle` ("translate page", "translate"; "languagetool.org" isn't the command, #139), `testIncognitoTranslatesAndRecordsNothing` (offered). |
| Settings | `aere.translation.target`, `aere.translation.alwaysTranslate` (`AereSettings`) | `SettingsAudit.testTranslationSettingsPersistAndCardFits` (pressed on the card, relaunch, read back, turned off), `TranslationSmoke.testAlwaysTranslateAndTargetPersistAcrossRelaunch`. |
| Launch flag | `--translation-target=<code>` | `testDetectionAndButtonVisibility` (French preferred: the French page offers nothing, the English page does). |
| Schema | none | — |

| Control | Identifier | Test | Status |
|---|---|---|---|
| Translate glyph | `aere.translateButton` (value hidden / offered / translating / translated) | `testDetectionAndButtonVisibility` (follows the tab, sits over the pill), real presses (hit test + click) in every card test, red when translated (`testCardInLightAndDark`) | new in M12d |
| Translate card | `aere.translateCard` | all card tests, Light / Dark face, `layoutProblems` in the plain and download states | new in M12d |
| Summary | `aere.translateSummary` | "Translate from French to English" | new in M12d |
| Target picker | `aere.translateTargetPicker`, items `aere.translateTarget.<code>` | Spanish (`testUnsupportedPair`, persistence), German (incognito, settings audit); the page's own language isn't listed | new in M12d |
| Status | `aere.translateStatus` | every state's message (installed, translated, original, download, download failed, unsupported, failure mid-page) | new in M12d |
| Always translate | `aere.translateAlwaysToggle` | on (translates now and on later loads), relaunch, off; hidden in incognito | new in M12d |
| Open Language Settings | `aere.translateSettingsButton` | shown for downloadable and after a failed download; pressed (counted, never opened) | new in M12d |
| Show Original | `aere.translateShowOriginalButton` | `body.innerHTML` identical afterwards; disabled until translated | new in M12d |
| Translate / Download and Translate | `aere.translateConfirmButton` | translate, download then translate, disabled when unsupported or translated | new in M12d |
| Download host | `aere.translationDownloadHost` | not covered (only `AppleTranslator` adds it) | new in M12d, untested |

Snapshots:
- `m12d-card-{light,dark}`, `m12d-card-window-{light,dark}`, `m12d-card-translated-{light,dark}`
- `m12d-translated-{light,dark}`, `m12d-translated-card-light`
- `m12d-card-download-light`, `m12d-translate-glyph-{light,dark}`
- `m12d-audit-card-{plain,download}-{light,dark}`

Metric lines start with `M12d-METRIC`.

Not covered:
- The real Translation framework, its download sheet, real batch latency and error texts.
- Opening System Settings.
- Real sites in other languages (no real-site translation test).

#### M12d QA (`Suite/AdversarialTranslationE2ETests.swift`, 13 tests)

Adversarial tests on top of the smoke class; every test, finding and suspected issue is listed in `docs/features/daily-driver-basics.md` (12d, "QA findings"). The translator is still always `FakePageTranslator` (its new `transform` hook plays a misbehaving model); no test runs `AppleTranslator`, downloads a model, opens System Settings or loads a real site.

| What | Covered by the QA class |
|---|---|
| New identifiers | none (the QA pass added no controls) |
| Translate glyph | visible without hovering on "127.0.0.1" at the default size (alpha, hit test, ink pixels in Light and Dark, 0 when faded), keeps its place on hover, long host shortened to its registrable domain with the glyph shown, too-long domain fades it, English page keeps the M10 layout, the minimum window size (#144) |
| Command Bar | every prefix of every command title and keyword, keyword + more words, plurals (#150), six prefixes typed into the real bar, 13 site-like names that must stay addresses |
| DOM integrity | `FormData`, `select.value`, datalist, button and submit values, user edits in input / textarea / contenteditable, a selection in `<pre>`, exact `innerHTML` after Show Original, value-less options (#145), text made editable after translation |
| Rewriting pages | React-style re-render, a node removed and re-added, a page reverting every change (bounded ping-pong) |
| Hostile page world | 14 DOM / JS built-ins replaced or spied on, a planted `__aereTranslate`, markup in text and in the model's answer (nothing parsed or run), no ids or markers in the DOM |
| Size | 50,000 nodes (cap and its message, #149), 5000 levels deep, a 1 MB text node, 15,000 spaces inside one node, main-thread stalls measured |
| Unicode | emoji ZWJ sequences, NFD accents, zero-width characters, NBSP, RTL, bidi controls, astral letters (code point exact); `translate="no"` depth; shadow DOM and iframes untouched and working |
| Translator failures | too few / too many strings, empty and blank answers (#148), slow model with Show Original or navigation mid-way (no late writes), target == source |
| Lifecycle | reload, Back and Forward via the back-forward cache, close mid-translation, switch tabs mid-translation, hibernate and wake, Split View panes, Peek, a second window |
| Detection | `lang="xx"` / `"qq-QQ"` / `""` (#146), `lang="en-US"` on French text (#147), short text, numbers and code, UUIDs, mixed languages, an SPA switching language |
| Settings / incognito | Always translate in incognito (applies, saves nothing), incognito target in memory only, nothing after a relaunch |
| Test hooks added | `FakePageTranslator.Configuration.transform` |

Snapshots: `m12d-qa-glyph-default-{light,dark}`, `m12d-qa-glyph-long-host-light`, `m12d-qa-card-narrow-{light,dark}`, `m12d-qa-card-long-names-{light,dark}`, `m12d-qa-split-one-pane-translated`. Metric lines start with `M12d-METRIC`, notes with `M12d-QA-NOTE`.

Not covered: the real Translation framework (as before); `translate="yes"` inside `translate="no"`, re-detection after a same-document language switch and editing translated text the page made editable are documented limits, not fixed.

### Added in M12e (Website notifications)

Every new control is pressed by `Smoke/NotificationsSmokeE2ETests` (10 tests) and `SettingsAuditE2ETests.testNotificationRequestsSwitchDeniesAskingAndPersists`; details are in `docs/features/daily-driver-basics.md` (12e).
- The sink is always `RecordingNotificationSink`. **No test runs `SystemNotificationSink`**: no UNUserNotificationCenter authorization, banner, sound or real click.
- Requests come from real clicks on the page (`clickElement`); pages come from the fixture server only (127.0.0.1 and localhost).

| What | Added | How it is covered |
|---|---|---|
| `BrowserShortcut` | none | — |
| Menu bar items | none | — |
| Command Bar app commands | none | — |
| Settings | `aere.notifications.allowRequests` (`AereSettings.allowsNotificationRequests`, default on) | `SettingsAudit.testNotificationRequestsSwitchDeniesAskingAndPersists` (real toggle, open page reads "denied", a real click asks nothing, relaunch, back on → prompt), `NotificationsSmoke.testSettingsSwitchOffDeniesRequestsWithoutAsking` |
| Schema | v12: `site_settings.notifications`, `site_settings.notifications_at` | `testAnswersPersistAcrossRelaunchAndAVersion11StoreMigrates` (v11 file migrated, data kept, `user_version` 12, answers survive relaunch); the M12c v10 fixture also drops the two columns |
| Page world | `window.Notification` shim + `aereNotifications` handler (the one page-world script) | surface, frames, insecure pages, forged messages: `testAllowShows…`, `testFramesAndInsecurePagesGetNoNotifications`, `testForgedOversizedAndMalformedMessagesAreIgnored` |

| Control | Identifier | Test | Status |
|---|---|---|---|
| Notification prompt | `aere.notificationPrompt` | shown on a real click (`testAllowShows…`, `testDontAllow…`, `testRequestsNeedAGesture…`), one per tab, gone on navigation / tab close, never in incognito or with the switch off; Light / Dark snapshots | new in M12e |
| Prompt message | `aere.notificationPromptMessage` | present (`testAllowShows…`) | new in M12e |
| Allow | `aere.notificationAllowButton` | an immediate press ignored (`ignoredEarlyPresses`), then Allow → "granted" | new in M12e |
| Don't Allow | `aere.notificationDenyButton` | → "denied", remembered, no second prompt | new in M12e |
| Site settings: Notifications answer | `aere.sitePermissionValue.notifications` | Ask → Allowed → Blocked → Ask (`testSiteSettingsCardShowsChangesAndResetsTheAnswer`, Light and Dark) | new in M12e |
| Site settings: Allow / Block | `aere.sitePermissionChange.notifications` | both directions, the open page reads each change | new in M12e |
| Site settings: Reset | `aere.sitePermissionRevoke.notifications` | only when decided, left of Block, back to Ask and "default" | new in M12e |
| Settings switch | `aere.settings.notificationRequestsToggle` | `SettingsAudit` (pressed twice, relaunch); pane layout in `testSettingsPaneFitsInLightAndDark` | new in M12e |

Snapshots: `m12e-prompt-{light,dark}`, `m12e-site-settings-{light,dark}`.

Not covered:
- Notification Center itself (authorization, banners, sound, a real click, a click that launches Aere, notifications turned off for Aere in System Settings).
- Bringing Aere forward on a click (skipped under non-intrusive testing).
- A click on a hibernated tab's notification (selects the tab; no `click` event).

#### M12e QA (`Suite/AdversarialNotificationsE2ETests.swift`, 10 tests)

Adversarial tests on top of the smoke class; every test, finding and fix is listed in `docs/features/daily-driver-basics.md` (12e, "QA findings"), lessons #160–#165. The sink is still always `RecordingNotificationSink`; no test runs `SystemNotificationSink`, and no page leaves the fixture server (an insecure page is loaded from a string with base `http://127.0.0.2`).

| What | Covered by the QA class |
|---|---|
| New identifiers | none (the QA pass added no controls) |
| Real input | page presses through `clickDirectly` (a click on the page hit-tests to the `AereWebView` itself), prompt buttons through `driver.clickInWindow` (`window.sendEvent`), keys through `driver.pressKey` (Esc, a letter, Return, keypad Enter, Space), a sidebar row click, typing in the Command Bar |
| Gesture | synthetic `click()` / dispatched events, a faked `navigator.userActivation`, another tab, the sidebar, the Command Bar, a press 5.3 s old, a link to another origin (#160), Esc (#160) |
| `aere.notificationPrompt`, `aere.notificationAllowButton`, `aere.notificationDenyButton` | a real click in the first 0.5 s ignored (also after the prompt is rebuilt on a tab switch); Return / Enter / Space / Esc answer nothing; never first responder; 20 requests → 1 prompt, 8 waiting; per-tab prompts; Don't Allow then 31 requests → no prompt; answers during a cross-origin navigation, after `pushState`, from a stale button, after an `alert()` replaced it |
| Hostile page world | `Promise.prototype.then` spy (#162), sandboxed page (#163), srcdoc / sandboxed / about:blank frames, no accessor to `window.webkit`, popup sharing its opener's user content controller (#161) |
| Payloads | NSNull / wrong types / numbers as booleans / every length limit and one past it (UTF-16, emoji) / separators and controls in titles / ids of other tabs and origins / a 300-notification page flood |
| Lifecycle | back-forward cache restore keeps listening and gets its click (#164), hibernated tab click, Peek and Little Arc close, forged click origins (#165) |
| Profiles, Settings, persistence | second profile isolated both ways, incognito forged past the shim, site settings Allow / Block / Reset and Forget This Site on open pages, relaunch with the same storage (answers, the switch off) |

Not covered: Notification Center itself (as before); a click that launches Aere; the 50-answers-a-second listen limit of the shim (only the page's own traffic can reach it).

### Added in M12f (Address autofill)

`Smoke/AddressAutofillSmokeE2ETests` (10 tests) presses every new control; details are in `docs/features/daily-driver-basics.md` (12f).
- Pages come from the fixture server only, and every address is fake.
- The macOS Contacts "Me" card is never read.
- Fields are focused by real clicks (`clickElement`), keys are real key events (`driver.pressKey` / `typeKeys` / `pressReturn`), and suggestion rows get real clicks through `window.sendEvent`.

| What | Added | How it is covered |
|---|---|---|
| `BrowserShortcut` | none | — |
| Menu bar items | Tools ▸ Addresses… (`AppCommand.addresses`) | `testValueRulesMatchingAndSchema` (in `toolsMenuCommands`, title), `ShortcutsAudit` (the menu bar has it) |
| Command Bar app commands | "Addresses" | `testAddressesCardAddsEditsDeletesAndProfilesKeepTheirOwn` (`runCommand("addresses")`); not in `pageCommands`, so incognito windows don't list it |
| Settings | `aere.addresses.offer` (`AereSettings.offersAddresses`, default on) | `testIncognitoRefusesAndTheSettingsSwitchPersists` (real press, no card / no prompt, relaunch, back on); pane height 438 → 474 |
| Schema | v13: `addresses` | `testAVersion12StoreMigratesAndAddressesSurviveARelaunch` (v12 file migrated, site settings kept, `user_version` 13, relaunch); the M12c v10 and M12e v11 fixtures also drop the table |
| Page script | `AddressPageScript` in `AerePageScript` (aere world), `window.__aereAddresses.fill` | unreachable from the page world (`testSuggestionsFillOnlyAfterARealChoice`) |

| Control | Identifier | Test | Status |
|---|---|---|---|
| Suggestions layer | `aere.addressSuggestionsLayer` | early click ignored (`ignoredEarlyClicks`), outside click / Esc dismiss | new in M12f |
| Suggestions card | `aere.addressSuggestions` | on focus only for address fields in a focused page; never for card, login, lone-name, hidden fields, incognito, the switch off or another profile; Light / Dark snapshots | new in M12f |
| Suggestion row | `aere.addressSuggestion.<n>` | real click and ↓ / Return fill; order (last used first); long names truncate | new in M12f |
| Save banner | `aere.addressSavePrompt` | after a real form POST + 303; Save / Update / none (already saved); `autocomplete="off"`; Light / Dark snapshots | new in M12f |
| Banner message | `aere.addressSaveMessage` | "Name — street, city…" | new in M12f |
| Save / Update | `aere.addressSaveButton` | Save stores in SQLite; Update changes, doesn't add | new in M12f |
| Not Now | `aere.addressNotNowButton` | stores nothing, banner goes | new in M12f |
| Addresses card | `aere.addressesCard` (overlay `aere.addressesOverlay`) | Command Bar, Tools menu; refused in incognito; Light / Dark snapshots | new in M12f |
| Rows | `aere.addressRow.<n>`, `aere.addressesList` | order, text stops before the buttons | new in M12f |
| Edit | `aere.addressEdit.<n>` | editor shows saved values; Return saves | new in M12f |
| Delete | `aere.addressDelete.<n>` | deletes at once with an Undo toast (`aere.undoToast`): "Deleted the address “…”"; Undo brings back the same record | new in M12f |
| Add Address | `aere.addressAddButton` | opens the "New address" editor | new in M12f |
| Empty label | `aere.addressesEmptyLabel` | shown for a profile with none | new in M12f |
| Status | `aere.addressesStatus` | Saved / Deleted / validation messages, on the buttons' row | new in M12f |
| Editor | `aere.addressEditor`, `aere.addressEditorTitle` | New / Edit address; fields inside the card in Light / Dark | new in M12f |
| Editor fields | `aere.addressField.{name,organization,line1,line2,city,region,postalCode,country,phone,email}` | typed with `driver.typeText`; country saved as its code | new in M12f |
| Editor Save / Cancel | `aere.addressEditorSave`, `aere.addressEditorCancel` | Save, validation ("Fill in at least one field.", bad e-mail); Cancel and Esc (real key) back to the list, nothing saved | new in M12f |
| Settings switch | `aere.settings.addressesToggle` | real press, relaunch, the pane shows it | new in M12f |

Snapshots: `m12f-suggestions-{light,dark}`, `m12f-save-prompt-{light,dark}`, `m12f-addresses-card-{light,dark}`, `m12f-address-editor-{light,dark}`.

Not covered:
- Real checkout sites, iframes (hosted payment pages) and closed shadow roots.
- (After the QA pass below) a field painted over by another element (CSS-only visibility test), and ↓ / Return in Little Arc's card.
- Non-English labels.
- `SettingsAudit` does not walk the new switch (the smoke class covers it).

#### M12f QA (`Suite/AdversarialAddressesE2ETests.swift`, 11 tests)

Adversarial tests on top of the smoke class; every test, finding and fix is listed in `docs/features/daily-driver-basics.md` (12f, "QA findings"), lessons #172–#178. Pages come from the fixture server only (127.0.0.1 and localhost on the same routes); every address is fake and the card numbers are public Luhn-valid test numbers. Contacts, the Keychain and `NSPasteboard.general` are never touched.

| What | Covered by the QA class |
|---|---|
| New identifiers | none (the QA pass added no controls) |
| Real input | page fields focused by `clickElement` (`clickDirectly`), suggestion rows and banner buttons by real clicks through `window.sendEvent`, ↓ / ↑ / Esc / Return through `driver.pressKey`, a mouse-moved event over a row, typing in the Addresses editor with `driver.typeText` |
| Nothing before a choice | page-world logger of `input` / `change` / `beforeinput` / `focus` / `blur`, the DOM's `outerHTML`, spoofed `addressSubmitted` / `addressFieldFocused` messages, synthetic `KeyboardEvent`s |
| Visibility (#172, #177) | opacity 0.01, nested opacity, `filter: opacity(0)`, ancestor `clip-path` inset / circle, ancestor `clip: rect()`, transparent text, `font-size: 0`, `translateX(-5000px)`, fixed above the top, `content-visibility: hidden`, another form, a billing section, a contenteditable, a hidden input; the same traps read on submit |
| Between the card and the choice | fields added, shown, turned into card fields, moved to billing, moved in from another form; the focused field turned into `cc-name` (`no-field`) |
| `aere.addressSuggestionsLayer`, `aere.addressSuggestion.<n>` | re-focus every 0.7 s, the field scrolled under the pointer, a reused layer handed another document (#174), background tab, page without keyboard focus, off-screen field, frames (same-origin and cross-origin), Split View panes, Peek, Little Arc |
| Navigations (#174) | an old card's choice after a cross-origin and a same-origin navigation with an autofocused field, a fill raced against a starting navigation, the script's `origin-mismatch` / `stale-document` / `stale-field`, a CSP-sandboxed page |
| Card data (#175) | `cc-number` named "address", card numbers in the apartment and phone fields, the raw bytes of `aere.sqlite` and its WAL, the editor and `AddressManager.save` |
| `aere.addressSavePrompt`, `aere.addressSaveButton`, `aere.addressNotNowButton` | 25 submits in a row (one banner), an address swapped under a press (#176), incomplete / 300 / 10 000-character values, bidi and control characters, every field `autocomplete=off`, 200-character values laid out inside the banner (`m12f-qa-long-banner`), a Work tab saving to Work |
| Profiles and redaction | another profile's tab (no card, forced fill refused), Forget This Site and Clear Browsing Data keep addresses, `description` / `dump` / events / other views hold no value |
| `aere.addressesCard`, `aere.addressEditor`, `aere.addressField.*` | whitespace only, long values with bidi and control characters (#173), a card number, an outside click while editing, long values in the list and the suggestion card in Light and Dark (`m12f-qa-long-list-{light,dark}`, `m12f-qa-long-suggestions-{light,dark}`) |

Not covered: a field covered by another element (logged as `M12F-QA-GAP`; filled, by design of a CSS-only test); hosted payment iframes on real sites; Little Arc's card by keyboard.

## Real-site rendering (`Suite/RealSiteRenderingE2ETests.swift`, 17 tests, opt-in)

Real sites rendered inside Aere's window and checked after every layout change. Same gate and rules as `RealSitesE2ETests` (`TEST_RUNNER_AERE_REAL_SITES=1`; read-only, no sign-ins, no forms, banners never accepted, no downloads, one load per site per test, network trouble / bot checks skip with the reason).

Run it: `tools/e2e.sh --slot 2 --real-sites -only-testing:"Aere BrowserE2ETests/RealSiteRenderingE2ETests"`. `--real-sites` only sets `TEST_RUNNER_AERE_REAL_SITES=1`; every other check of the script (no `Aere BrowserUITests`, always `-only-testing:"Aere BrowserE2ETests…"`) is unchanged. It also works for `RealSitesE2ETests`. Each check prints an `M10-RENDER` line (viewport, overflow, ink, colours, right-strip colours, scrollY); snapshots are `render-<site>-<state>.png` in the slot's snapshot folder.

| Test group | Sites | Checks |
|---|---|---|
| `test<Site>RendersInEveryLayoutState` (12) (since 2026-12-15 only GitHub) | github, google search "WebKit" (URL), wikipedia, apple.com, developer.apple.com docs, bbc.com/news, youtube.com, theverge.com, reddit.com, stackoverflow tagged page, openstreetmap (map), get.webgl.org (WebGL) | per state: web view frame == pane bounds == card page rect, `innerWidth/innerHeight` == view size, `scrollWidth <= innerWidth + 1` (not for maps/WebGL), page snapshot not blank, right-edge strip has more than one colour (sites with a full-width bar). States: normal, real scroll-wheel events moving `scrollY` and changing the snapshot, animated collapse, animated expand, window smaller, collapsed then larger, expanded again, sidebar dragged wider and narrower with the real `aere.sidebarResizeHandle`, compact on/off, Space switch and back. Also: `document.fonts.status == loaded`, first visible images decoded, no crash / error card |
| `testTwoRealSitesInSplitViewFillTheirPanes` | wikipedia + github | both panes' viewport == pane size at start, collapsed, window resized, expanded, after unsplit; the panes together span the card's width and its height below the 28 pt pane headers; neither pane blank |
| `test{GitHub,Wikipedia,AppleDocs}Follows{Light,Dark}Appearance` (4) (since 2026-12-15 only GitHub's dark look) | github (both), wikipedia, apple docs (Dark) | `prefers-color-scheme` reaches the page, fit and pixels in that appearance, fit after a collapse |

Result of the run (Mac on a normal connection): 17 pass, 0 skipped; existing `RealSitesE2ETests` 23 of 24 (`testPublicVideoReachesNowPlayingAndTheMiniPlayer` fails: "The mini-player pauses the real video"; reproducible, not layout related, not investigated).

Bug found (fixed, lesson #430): after the animated collapse + expand the sidebar's resize handle stayed at the collapsed position (x = -8), so dragging the real handle did nothing; the find bar, zoom indicator and page notice were placed from stale rects. Regression: `RealSiteRegressionsE2ETests.testResizeHandleAndPageToolsFollowTheLayoutAfterAnAnimatedCollapseAndExpand`. No page was ever laid out for a wrong width in this run (the #380 fix holds on all 12 sites).

Expectations that are the sites', not Aere's: Wikipedia has a ~537 px minimum width (Split View panes are judged by viewport and frame, not sideways overflow); YouTube signed out and get.webgl.org are nearly empty (lower ink threshold, no right-edge check). Not covered: sites behind bot walls, real GPU frame rates, a visible (non-occluded) window animation, video playback.
