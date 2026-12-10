# Miniplayer gestures, removing extensions, a quieter address pill (2026-12-09)

This round covers three items from the owner's report of 2026-12-09:

1. **Miniplayer gestures.** A two-finger move stopped as soon as the panel left the pointer. Pinch did nothing. There was no way to hide the panel and keep playing. The buttons were small.
2. **Removing extensions.** An added extension could not be removed from the sidebar or from Settings.
3. **The address pill.** Hovering the URL showed six glyphs (lock, clip, bolt, reader, sliders, sparkle). The owner wanted only the essentials, with Easel moved to a right-click.

Lessons #1080–#1086 are in `docs/bugs-and-lessons.md`.

## 1. Miniplayer

### Gesture mode (Arc's behaviour)

Arc lets you flick and resize its mini player anywhere while the pointer is hidden. A normal mouse move shows the pointer again and ends that mode. Aere now does the same.

- **Why moves stopped (#1080).** The window server sends a trackpad gesture to the window under the pointer. Our `MiniplayerEventRouter` is a local monitor and only sees events sent to this app. When the panel slid out from under the still (hidden) pointer, the rest of the gesture went to whatever was there: another app, the desktop, or the page behind. The HUD's tracking area also saw an exit and showed the pointer again.
- **The fix: the hidden pointer travels with the panel.**
  - `MiniplayerCursorAutoHide.isInGestureMode` is true when the pointer is hidden, inside the panel, and no button is held.
  - While it is true, `MiniplayerPanel.setFrame(_:display:)` and `setFrameOrigin(_:)` call `carryPointer(from:)`. That function moves the pointer to the same relative spot in the new frame, clamped inside the card inset by 2 pt, so it is never on the shadow strip.
  - The move is done by `MiniplayerPointer.warp(to:)`, which calls `CGWarpMouseCursorPosition`. It converts to Quartz coordinates using the primary screen's `frame.maxY`.
  - It then calls `CGAssociateMouseAndMouseCursorPosition(1)`. Without that call, the system freezes mouse input for about 0.25 s after a warp.
  - So the next gesture event still lands on the panel, wherever it has moved.
- **Starting a new gesture.** `MiniplayerEventRouter.claimsNewGesture(_:)` claims a scroll or magnify at `.mayBegin` / `.began` when it is over the card, or when the panel is in gesture mode.
- **Leaving gesture mode.** A normal mouse move after the enter grace (`pointerMoved`) or a click shows the pointer. Gesture mode then ends, and the panel stops moving the pointer.
- **Under the XCTest host.** `warpHandler` is a no-op and every warp is counted (`warpCount`, `lastWarp`). Tests point `locationProvider` and `warpHandler` at a pretend pointer, so the real pointer is never moved. `MiniplayerPointer.resetForTests()` runs in `MediaE2ETests.tearDownWithError`.

### Pinch

- **Why pinch did nothing (#1081).** Two fingers touching the trackpad send a scroll `.mayBegin` first. `handleScrollWheel` treated that event as the start of a pan and set `isDragging`. `handleMagnify` ignores pinches while dragging, so the pinch that followed was dropped.
- **The fix.** A scroll `.mayBegin` alone no longer starts a pan. A magnify `.began` / `.mayBegin` that arrives during a pan calls `abandonPanSession()`, which clears the velocity and `isDragging` without snapping, and the pinch wins.
- **Pinch over the video (#1082).** A pinch or scroll addressed to the panel itself (pointer over the video lens, whose `hitTest` returns nil) never reached the handlers. `MiniplayerPanel.sendEvent` now sends magnify and scroll events straight to `handleMagnify` / `handleScrollWheel`. The exception is while the scrub bar is scrubbing.

### Minimize, ×, and button sizes

- **New Minimize button.** `aere.miniplayerMinimizeButton` uses the glyph `ScribbleGlyph.minimize` (a short stroke). Its label is "Minimize Miniplayer" and its tooltip is "Minimize (keeps playing)". It hides the panel and the video keeps playing in its tab.
  - It calls `MiniplayerController.minimizeKeepingPlayback()`. That function remembers whether the video was playing, then runs `closeKeepingAudio()`.
  - If the video was playing, it sends `resumeIfPausedScript` (aere world) at 0, 0.35, 0.8 and 1.6 s. This covers WebKit pausing the video while it leaves the presentation (#1083).
  - Attempts stop if the tab goes back into a miniplayer or another minimize starts (a deadline token per tab). They are counted in `minimizeResumeCalls`.
- **× now pauses.** Its tooltip is "Close (pauses)". It calls `closeAndPause()`, which runs `pauseScript` and then closes. Before this round × kept the audio; that job is now Minimize's.
- **Top row order.** Minimize, Back to Tab, Close.
- **Sizes, old → new:**

  | Element | Before | Now |
  |---|---|---|
  | Top buttons | small | 30 pt |
  | Bottom-bar buttons | small | 32 pt, 14 pt apart |
  | Bottom bar | shorter | 58 pt tall |
  | Scrub bar | shorter | 18 pt tall |
  | Medium layout | — | 24 pt top buttons; bar buttons `min(24, max(12, barHeight − 18))` |

  The pill width formulas in all three layouts allow for three top buttons.

## 2. Removing extensions (modelled on Zen)

Zen (Firefox) lets you right-click an extension's toolbar button and choose Manage Extension / Remove Extension, and lists extensions under Settings ▸ Extensions & Themes. Aere now offers removal in three places.

- **Right-click a toolbar icon in the sidebar.** `ExtensionToolbarButton.menu(for:)` / `rightMouseDown` builds the menu through `SidebarMenuTarget.extensionAction(UUID)` → `BrowserWindowController.extensionMenu(for:)`. The menu has:
  - a disabled header with the extension's name;
  - Manage Extensions… (`aere.menu.manageExtensions`);
  - Disable Extension (`aere.menu.disableExtension`), not in incognito;
  - Remove Extension… (`aere.menu.removeExtension`), not in incognito.
- **Remove confirmation.** Remove… opens `ExtensionRemoveCard` (`aere.extensionRemoveCard`), titled "Remove Extension?". It explains that the extension's data is deleted. Its buttons are Remove (`aere.extensionRemoveConfirm`) and Cancel (`aere.extensionRemoveCancel`). Removal goes through the existing `ExtensionRegistry` path (files and storage deleted, #1043).
- **Extensions card.** Each row's tiny × is now a labelled "Remove" button (`aere.extensionRemove.<id>`, at least 78 pt wide). It takes two presses: the first press turns it into "Remove?" (accessibility value `armed`), and the second press removes.
- **Settings ▸ Browsing.** A new "Manage Extensions…" button (`aere.settings.manageExtensionsButton`) with the note "Turn extensions on or off, or remove them." It calls `AereAppController.showExtensionsManager()`. That opens the Extensions card in the front non-incognito window, or in a new window if there is none. It brings that window forward, except under the test host.
- **Not built.** There is no full Extensions page inside Settings. The card is still where the list lives, as before.

## 3. Address pill

**What was there.** In front of the host: the lock. Over the pill's end: Clip to Easel, Boost (bolt), Reader (always visible, greyed when the page had no article), Site Settings (sliders), Translate (only when offered), and AI (only when AI is on).

**What stays (the essentials).**

| Glyph | When it shows |
|---|---|
| Lock | always |
| Site Settings | always (camera, microphone, location, notifications, zoom, blocking per site) |
| Reader | only on a readable page; it used to sit there greyed (`SidebarView.setReaderAvailable`) |
| Translate | only when offered |
| AI | only when AI is on |

On an ordinary page the pill now shows the lock and one glyph. `updateToolInsets` reserves 25 pt per shown glyph.

**What moved.**

- **Add to Easel.** A page's own right-click menu (WebKit's) gets "Add Page to Easel ▸" (`aere.menu.pageAddToEasel`), with New Easel (`.new`) and this Space's Easels by recent use (`.<title>`, at most 12).
  - The decorating works like this: `WebKitTab.pageMenuDecorator` is a static hook set by `AereAppController`. It finds the `BrowserWindowController` whose window shows the web view and calls `decoratePageMenu(_:for:)`. The engine never imports the shell (#1085).
  - It applies to http(s) pages of normal windows, never incognito.
  - A tab row's right-click menu gets "Add to Easel ▸" (`aere.menu.addToEasel`, same items). The row menu works even on an unloaded tab: the clip then has no snapshot.
  - The Command Bar's "Clip to Easel" is unchanged.
- **Boost This Site…** (`aere.menu.boostSite`) is in the page right-click menu and the Command Bar. The Boosts card now anchors to the Site Settings glyph.

### Other ideas (proposed, not built)

- Put the lock and Site Settings together: clicking the lock opens Site Settings, as Safari and Chrome do. That would remove one more glyph.
- Show Translate and AI only on hover of the pill, as Arc does.
- A "Copy Link" glyph that appears on hover (⇧⌘C already does this).

## Tests

**New:**

- `MediaE2ETests.testMiniplayerGestureModePinchMinimizeAndButtons` (`MediaE2ETests+MiniplayerGestureMode.swift`), five scenarios:
  - gesture mode carries the pretend pointer and a second flick still reaches the panel;
  - a mouse move ends gesture mode, and no warps happen outside it;
  - a pinch after a scroll `.mayBegin` resizes, and so does a pinch addressed to the panel;
  - Minimize keeps the video playing; × pauses it;
  - the top buttons are at least 24 pt, in order, with no overlap and the right tooltips.
- `ExtensionsE2ETests.testToolbarMenuAndSettingsRemoveExtensions`: menu ids, Disable / re-enable, Remove… Cancel and Confirm (files deleted), Manage, the Settings button, and the card's two-press Remove.
- `EaselsE2ETests.testAddToEaselAndBoostLiveInRightClickMenusNotThePill` (`EaselsE2ETests+AddToEaselMenus.swift`): no clip or bolt glyph in the pill; page menu → New Easel; row menu → the existing Easel; Boost This Site… opens the Boosts card.

**Changed:**

- The miniplayer tests that pressed × to keep playing now press Minimize.
- The Easel clip tests use `clipSelectedPageToEasel` (row menu).
- The pill tool lists in the Translation and PageRobustness tests.
- The ContentBlocking Boosts opener (page menu).
- The Reader smoke test also checks that the glyph is hidden on a page without an article.
- `testMiniplayerAdversarialGesturesAndMultiMonitorSecondaryPinch`: a pinch during a pan now takes over (it used to be ignored), and a lone `.mayBegin` no longer starts a pan.
- `testMiniplayerDirectUpdateExitManualAndRapidSwitchQA`, `testMiniplayerPointerHidesOverThePanelLikeArc` and the panel test before the manual PiP now press Minimize, because those tests need the video still playing afterwards.
- `TranslationE2ETests` (#144 case): on `127.0.0.1` the host now fits beside every glyph, so the tools mode is `all` instead of `compact`. The crowding that #144 worked around is gone.

## Test runs (2026-12-09)

| Run | Result |
|---|---|
| MediaE2ETests | 53 tests; after fixes, 51 pass in the full-class rerun plus the 2 fixed tests on their own |
| Extensions, Easels, ContentBlocking, Translation, PageRobustness | 135 tests, 134 pass; the Translation case was fixed and rerun with SidebarLayout + BrowserShell (28 / 28) |
| Full suite (default slot) | **881 tests: 791 pass, 90 opt-in skips, 0 fail** |
| Data stores | 0 WebKit data stores left in every slot |


## Not verified

These cannot be checked from the test host:

- Gesture mode with a real trackpad and a real pointer warp on screen. The test host never moves the real pointer, and the window server's routing is simulated by addressing events.
- WebKit really pausing a video on presentation exit; the resume attempts cover it either way.
- The real `NSMenu.popUpContextMenu` on a toolbar icon.
- WebKit's real page context menu. Tests call `decorateContextMenu` on an empty menu.

## 4. "Add to Aere" on the store pages, in Scribble (follow-up, same day)

The owner asked whether the "Add to Aere" button on the Chrome Web Store and Firefox Add-ons could carry Aere's look. It can, because Aere already runs its own script on those pages (`ExtensionStorePageScript`, isolated world `aere-extension-store`, main frame only, never incognito). That script finds the store's install button and used to change only its text.

### What the button looks like

`render()` now draws it in Scribble:

| Part | How it is drawn |
|---|---|
| Fill and text | Aere paper `#F7F5EF`, ink `#151515` |
| Outline | Hand-drawn ink outline: an SVG path built by `roughPath()`, ScribblePen's idea of jittered points, a short closing overlap, and smoothed curves. It is seeded by the button's size, so the same size always gets the same outline, and it is redrawn by a `ResizeObserver` |
| Shadow | Hard 4 pt checker shadow: a `::before` with a repeating conic pattern of 2 px squares |
| Mark | Aere's window mark with its red cursor before the label |
| Font | SF Rounded (`ui-rounded`), 600 weight |
| Hover | A red underline that grows under the label |
| Press | The button sinks 3 pt into its shadow |
| Focus | A red focus ring |

The style is one `<style id="aere-store-button-style">` with `!important` rules on `.aere-sb`, so the store's own CSS can't override it.

**Light or dark.** The button follows the page it sits on, not the system setting.

- It is dark (`#141413` paper, `#F2F0E8` ink, `#FF6B6B` accent, `data-aere-dark="1"`) only when the page's body or html background is dark.
- A page with no background is treated as light unless it opts into `color-scheme: dark` while the system is dark. WebKit draws an unstyled page white even in Dark Mode (#1088).
- This matters because Firefox Add-ons stays light in Dark Mode. A dark button on its light page would look wrong.

Reduce Motion turns off every transition and the blink.

### States, live on the open page

| State | Label | What you see |
|---|---|---|
| `idle` | Add to Aere | the normal button |
| `adding` | Adding… | the red cursor in the mark blinks like a text cursor; `aria-busy`; further clicks ignored |
| `installed` | Installed in Aere | an ink check replaces the cursor; shadow faded; disabled |
| `failed` | Try Again | red outline; the error as the tooltip; still pressable |

The labels and the `textContent` contract are unchanged for `idle` and `installed`.

**How the page learns the state.**

- A real click sets `adding` on the page at once.
- `ExtensionManager.notifyStorePages(store:key:profileID:state:message:)` then sends the real outcome to that profile's open store tabs. It calls `window.__aereStoreSetState`, which exists only in the store script's isolated world, so the page can't call it.
- The outcome is sent from four places:
  - when a store install starts (`adding`);
  - when the install is already done (`installed`);
  - when installing isn't available (`failed`);
  - when the install task ends (`finishStoreInstall`). That reads what it left behind: a record means `installed`, a `lastError` means `failed`, and neither means `idle` (the permission card was dismissed).
- `syncStorePages()` runs after every add or remove (`rebuildStoreUserScripts`). It sends the installed set to the open pages through `window.__aereStoreSync`. So an "Add to Aere" page shows "Installed in Aere" after an install, and the reverse after a removal in the card or the sidebar, without a reload.
- Before this, the page kept its first label until reloaded (#1087).
- The tests read every state sent from `ExtensionManager.storeStateNotifications` ("store:key:state").

**What didn't change.** Only a trusted click installs. The id is still read from the address at click time. The script still runs only on store hosts, in the main frame, and never in incognito.

### Test

`ExtensionsE2ETests.testStoreButtonScribbleStyleAndLiveInstallStates` checks:

- the style wins over the page's own blue button (paper colour, the mark, the outline path, the checker shadow, the rounded font);
- click → Adding…;
- dismissing the card → Add to Aere;
- Allow → Installed in Aere on the same page (same load token, disabled);
- removal → Add to Aere;
- a 404 download → Try Again with a tooltip;
- in Dark Mode, a light page keeps light paper and a dark page gets dark paper.

Snapshots: `store-button-light`, `-adding`, `-installed`, `-failed`, `-dark`.

Extensions class: 60 / 61 passed in the class run; the 61st (this test) failed only its Dark-Mode light-page check, which #1088 fixed, then passed on its own.

**Not verified:** on the real Chrome Web Store and Firefox Add-ons pages (their markup may change). If the store's framework redraws its button, the script draws ours again on the next mutation. The opt-in `RealExtensionsE2ETests` was not run.
