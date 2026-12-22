# M13b: Copy URL, Custom Shortcuts, Site Search, Auto Picture in Picture

Four Arc / Zen / Safari conveniences, drawn in Scribble:
- **⇧⌘C Copy URL** with a small "Copied" toast.
- **Custom keyboard shortcuts**: Settings ▸ Shortcuts, with a recorder, conflict checks and resets.
- **Site search**: a keyword plus Tab in the Command Bar becomes "Search YouTube".
- **Auto picture in picture**: leaving a tab whose video plays pops the video out, and coming back puts it back.

No SQLite schema change. Everything is in the launch's defaults suite (`AereSettings.defaults`, which is the isolated suite under tests):

| Key | Type | Absent means |
|---|---|---|
| `aere.shortcuts.custom` | `[String: [String]]`: shortcut id → combos stored as `"<modifier bits>:<key>"` | every shortcut keeps its default |
| `aere.siteSearch.engines` | JSON `[SiteSearchEngine]` | the 5 shipped engines |
| `aere.media.autoPictureInPicture` | Bool | **on** in the app, **off** under the XCTest host (see Decisions) |

Only overrides are stored. A shortcut set back to its defaults removes its entry, and a site list equal to the defaults removes the key.

## Settings window: pages

`AereSettingsView` (the SwiftUI Settings scene) now hosts `AereSettingsTabsView` (`aere.settingsWindow`, `Features/Onboarding/AereSettingsTabs.swift`):
- A strip of Scribble buttons (`aere.settings.tab.general|shortcuts|siteSearch`, accessibility role radio button, value "selected") sits over the selected page.
- The selected tab is inked in (`.primary`), not red: the page title's underline keeps the one red accent.
- **General** is the unchanged `AereSettingsPaneView` (480 × `AereSettingsPaneView.height`). Every test that hosts it directly still works.
- The window is 540 wide and `58 + max(AereSettingsPaneView.height, 540)` tall.
- A page is any `AereSettingsPage` (an `NSView` with `refresh()`). Adding one is one entry in `AereSettingsTabsView.pages`.

## ⇧⌘C Copy URL (`Features/PageTools/CopyURL.swift`)

**What is copied**
- In a browser window: the open Peek's page, otherwise the focused tab's page (`BrowserWindowController.urlToCopy`). An Easel or an empty window has nothing to copy: an amber "Nothing to copy" toast plus a counted beep (`AereSound`).
- In a key Little Arc window: that window's page (`LittleArcPanel.performKeyEquivalent` → `LittleArcWindowController.copyURL()`; its own Copy URL button does the same). (QA, #235) A binding on a ⌃ key is caught in `LittleArcPanel.sendEvent`.
- (QA, #236) A user name and password in the address (`https://alice:pw@host/`) are never copied or shown: `URLCopier.shareable` drops them. Path, query and fragment stay.
- What odd pages copy:
  - An error page: the address that failed.
  - A crashed page: its address.
  - `about:blank`: "about:blank".
  - A `data:` URL: the whole of it (a 2 MB one copies in 3 ms; the toast shows at most 600 characters, cut in the middle, #237).
  - Split View: the focused pane.
  - Nothing selected: "Nothing to copy".
- Incognito windows copy too. Nothing is recorded.

**Where it runs from**
- `BrowserShortcut.copyURL` (default ⇧⌘C), intercepted in `BrowserWindow.performKeyEquivalent`, so a focused page field never sees it and the page's own ⌘C is untouched.
- Edit ▸ Copy URL: a `CommandGroup(after: .pasteboard)` that calls `AereAppController.copyCurrentURL()`.
- The Command Bar `AppCommand.copyURL` ("Copy URL"; keywords copy url / link / address, copy page url / link). It is a page command, so it is also in incognito's bar.

**The pasteboard**
- `URLCopier.copy` writes one item with `.string` and `.URL`.
- Under the XCTest host or `--ui-testing` it writes to a private named pasteboard, `<testNamePrefix>.test-url.<storage id>`. That pasteboard is released in `teardownTestSession` (`URLCopier.endTestSession()`). Tests never touch `NSPasteboard.general` (asserted).
- Little Arc keeps its own per-panel test pasteboard (#182).

**The toast** (`CopiedToastView`, `aere.copiedToast`)
- A compact Scribble card at the top centre of the page card: a red hand-drawn tick (amber bar for a problem), "Copied" in semibold, and the URL middle-truncated in secondary ink.
- It is added to `rootView` by this file's own code (no `BrowserRootView` layout change), and re-added on top every time, so it shows over a Peek.
- It stays up 1.6 s, then fades over 0.3 s. It hides at once under Reduce Motion or the XCTest host.
- Hit-testing passes through it. Its accessibility value is "Copied: <url>".
- Rapid presses re-show the same toast (never a stack).
- (QA, #237) `URLCopier.copied` is kept only under tests. The app never holds a list of copied addresses.

## Custom keyboard shortcuts (`Features/Shortcuts/`)

**`KeyCombo`** (`KeyCombo.swift`): a key plus ⌘⇧⌥⌃, normalised so a real key press, a synthetic test event and a stored value compare equal.
- Named keys (tab, return, delete, escape, space, arrows, home/end/page keys, F1–F12) come from the key code or the function-key character.
- Printable keys come from `charactersIgnoringModifiers`, lower-cased, with shifted symbols folded to their base key (`+` → `=`, `_` → `-`, `{` → `[` …).
- When ⌥ turned the character into non-ASCII (⌥⌘N gives `˜`), the ANSI key-code table gives the key.
- (QA, #239) The shifted-symbol fold applies only when ⇧ is held. Without ⇧:
  - A key whose ⇧ character is a digit is that digit (AZERTY: ⌘& is ⌘1, ⌘é is ⌘2, as in macOS menus).
  - An ANSI-shifted symbol is named by its key code.
  - Keys outside the ANSI table (keypad +) and key-code-0 synthetic events fold as before.
- Display: `⌃⌥⇧⌘` order (`⇧⌘T`, `⌥⌘↓`, `⌃⇥`). There is also a VoiceOver spelling ("Shift Command T").
- Menu key equivalents are `NSMenuItem`-style strings (function-key scalars for arrows), and there is a SwiftUI `KeyboardShortcut`.

**`BrowserShortcut`**
- Gained `copyURL`, `newWindow` (⌘N) and `closeWindow` (⇧⌘W). Before this, the last two lived only on the File menu; now they can be rebound and conflict-checked like the rest.
- `BrowserShortcut.all` lists every shortcut in editor order, in 5 sections (Tabs and Windows, Select a Tab, Page, Find and Zoom, Sidebar and Split View).
  - (2026-12-13) A sixth section, Switch to a Space: `selectSpace(1…9)`, ⌃1–⌃9 (⌃9 = last Space), also View ▸ Switch to Space. Rows whose key macOS's Mission Control takes ("Switch to Desktop N", when on) show a note under them saying so and where to turn it off (`MacSystemShortcuts`). See `space-keys-archive-pinned-peek.md`.
- Each shortcut has an id, a title, a `menuTitle` and `defaultCombos`. Zoom In is ⌘= or ⇧⌘=. Next Tab is ⌥⌘↓ or ⌃⇥. Previous Tab is ⌥⌘↑ or ⌃⇧⇥.

**`ShortcutBindings`** (`ShortcutBindings.swift`; owned by `AereSettings.shortcuts`, one per defaults suite)
- `BrowserShortcut.match(_:)` is now `AereSettings.shared.shortcuts.shortcut(for: event)`. Only events with ⌘ or ⌃ can match.
- `problem(for:binding:)` returns one of:
  - `.needsModifier`: no ⌘ or ⌃, so it would type text.
  - `.reserved(owner)`: a fixed table of macOS / Edit-menu keys. These are ⌘Q, ⌘H, ⌥⌘H, ⌘M, ⌘, (Settings), ⌘Tab, ⇧⌘Tab, ⌘`, ⇧⌘`, ⌘Space, ⌥⌘Space, ⌃Space, ⌃⌘Space, ⌘C/V/X/A/Z, ⇧⌘Z, ⌥⇧⌘V, ⌥⌘Esc, ⌃⌘Q, ⌃⌘F, ⌥⌘D, ⇧⌘3/4/5, ⇧⌘/, ⌃←→↑↓ and ⌥⌘Q.
  - (QA, #229) Also ⇧⌘Q and ⌥⇧⌘Q (Log Out), ⌃⇧⌘3/4 and ⇧⌘6 (screenshots), ⌘F5 (VoiceOver), ⌥⌘F5 (Accessibility Shortcuts), ⌥⇧⌘Esc (Force Quit), ⌃F1–⌃F8 (keyboard navigation).
  - (QA, #229) And the text-editing keys every field uses, owner "Text Editing": ⌘←→↑↓, ⇧⌘←→↑↓ and ⌘⌫. The window takes a bound key before the focused field, so binding these would stop them moving the caret.
  - `.conflict(other)`: another Aere shortcut has it.
- `bind(_:to:swapping:)`:
  - Without `swapping`, a conflict is refused.
  - With it, the other shortcut gets this shortcut's keys. If the other had two keys, it keeps its other key.
- `unbind` leaves a shortcut with no key ("None").
- `reset` puts a shortcut back to its defaults and takes those keys back from any other override. An override left empty by that is reset too.
- `resetAll` clears the key.
- Stored values are re-checked on load, so a hand-edited plist can't bind ⌘Q, a bare key or an unknown shortcut id.
  - (QA, #230) They are read entry by entry in `BrowserShortcut.all` order. A value of the wrong type costs only its own entry, and unknown ids (any number) are ignored.
  - An explicitly empty list means unbound. A non-empty list with nothing valid left keeps the defaults.
  - Two shortcuts claiming one key: the first in the editor's order gets it, the other shows "None". The result is the same on every load.

**The menu bar follows the bindings**
- Every SwiftUI `.commands` button uses `.keyboardShortcut(key(.x))`, which reads `ShortcutMenuModel.shared` (`@Observable`, bumped on every change). Unbound means no shortcut.
- `ShortcutMenuModel.syncMenuBar()` also writes `keyEquivalent` / `keyEquivalentModifierMask` straight onto the live `NSMenuItem`s, matched by title (#141), so the change is visible at once.
- Menu items for New Window and Close Window keep their direct actions. Only their keys follow the bindings.

**⌃ shortcuts**: `BrowserWindow.sendEvent` now catches any key-down with ⌃ and without ⌘ that matches a binding, not only ⌃⇥. A shortcut rebound to a ⌃ key works from a focused page field before WebKit turns it into focus navigation or text editing.

**Editor** (`ShortcutsEditorView`, `aere.shortcutsEditor`)
- Title "Keyboard Shortcuts" with the red underline, a hint, and Reset All (`aere.shortcutsEditor.resetAll`, enabled only when something is customised).
- A scroll list (`aere.shortcutsEditor.list`) of section captions and rows (`aere.shortcutsEditor.row.<id>`).
- Each row has the title, a recorder (`aere.shortcutsEditor.recorder.<id>`) and a Reset button (`aere.shortcutsEditor.reset.<id>`) shown only while that shortcut is customised.
- (2026-12-16) Right-click a row, or use the keys: Return records, ⌫ removes the shortcut. Removing, Reset and Reset All have Undo, which also gives a swapped shortcut back.

**Recorder** (`ShortcutRecorderView`)
- A click or an accessibility press starts recording. It accepts first mouse, so one click works in an inactive Settings window (#222).
- While recording: a red cursor bar is drawn, held modifiers show live, and the accessibility value is "recording".
- ⌘ and ⌃ combos are taken in `performKeyEquivalent` (before any menu); other keys in `keyDown`.
- Esc cancels. ⌫ or ⌦ clears the shortcut. An unrecognised key beeps (for example ⌘ with the ISO § key).
- (QA, #234) Closing its window ends recording.
- A refused key shows a message in the amber `ScribbleBanner` (`aere.shortcutsEditor.message`):
  - "J types text. Shortcuts need ⌘ or ⌃."
  - "⌘Q is reserved by macOS (Quit)."
- A taken key shows "⌘K is already New Tab. Swap them? Reload Page would take ⌘K and New Tab would take ⌘R." with **Swap** (`aere.shortcutsEditor.swap`) and **Keep Current** (`aere.shortcutsEditor.keep`). The list scrolls the row the message is about into view (#228).

## Site search (`Features/SiteSearch/`)

**Model** (`SiteSearchEngine`, `SiteSearchSettings` = `AereSettings.siteSearch`)
- Each engine has an id, a keyword, a name and a template.
- Shipped list: `yt` YouTube, `gh` GitHub, `w` Wikipedia, `maps` Google Maps, `ddg` DuckDuckGo. Their URLs are built in tests, never loaded.
- Rules for saving:
  - Keyword: 1–20 characters, no spaces or `%`, unique ignoring case (stored lower-case).
  - Name: 1–40 characters.
  - Template: at most 2048 characters, http(s) with a host, containing `%s`, and `%s` not in the host, user or password (a query must never choose the site).
  - (QA, #231) Every other `%` starts a two-digit escape: `%%s` or a lone `%` is refused ("Every % in the URL must be %s or a code like %20.").
  - At most 64 engines.
- `url(for:)` trims the query and percent-encodes everything but letters, digits and `-._~`, so a query can't add parameters, a fragment or a path. A space becomes `%20`.
  - Examples: `+` → `%2B`, `#` → `%23`, `%` → `%25`, a typed `%20` → `%2520`, emoji and Hebrew → UTF-8 escapes, an inner newline → `%0A`.
  - Chrome and Safari write a space in a query as `+`. `%20` means the same to servers and is also right in a path (Google Maps' template).
- (QA, #238) Stored lists are re-checked on load. Dropped: invalid templates (javascript:, data:, `%s` in the host), a second engine with the same keyword or the same id, and anything past 64. A list that doesn't decode falls back to the shipped five. An empty list is kept (deleting everything survives a relaunch).

**Command Bar**
- When the typed text is exactly a keyword (trimmed, ignoring case), a row "Search <name> — Press Tab" is added **after** the web-search row, so Return still does what it did. Keywords are whole-text matches, never substrings (as for commands, #139 / #150).
- (2026-12-13, B5) A keyword, a space and words (`yt cats`) makes the first row "Search YouTube for cats — Site Search", so Return opens that site's search straight away, no Tab (`CommandBarSuggestion.siteSearchRow`). The web search for the whole text is the row under it. Only the first word counts and only as a whole keyword (`ytx cats` is a plain search). Precedence:
  - A command whose exact title, or exact alias, is the whole text still runs first (`print page` with a `print` keyword is Print, with "Search … for page" under it).
  - A command the text only matches loosely ("keyword + more words", a prefix) comes **after** the site row: `w write` searches Wikipedia, not New Note.
  - The AI answers about tabs and History never sit above it.
  - A visited site whose name is the keyword (keyword `github`, github.com visited) is unchanged: `github` alone opens the site first with "Search GitHub — Press Tab" further down; `github cats` searches the site.
- Tab on an exact keyword (or choosing that row) enters the mode:
  - A paper chip with the site's name (`aere.commandBarSiteChip`) sits before the input.
  - The placeholder becomes "Search <name>" and the field is cleared.
  - History is not searched.
  - The one row is "<query> — Search <name>". Return opens the encoded URL in the bar's mode (new tab, current tab or split pane).
- ⌫ on an empty field leaves the mode and puts the keyword back.
- Tab without a keyword still moves the selection down. Tab in the mode with nothing typed stays in the mode.
- Esc closes the bar. A new bar (also after a Space switch) always starts normal.
- A keyword that looks like an address (`gh.com`) or is a command word (`history`): Return still does what the first row says (open the address, run the command). Tab searches the site.
- Incognito: site search works; nothing goes to history.

**Search first, except names** (owner decision 2026-12-21). The web search for the typed text is the first row, except when the text is a web address, starts a site the user visits (`git` opens github.com, the 2026-12-12 rule), or is an Aere command's name (or the start of one; a single word that only opens a longer alias, such as `the` for "theme colour", is a search). A site-search keyword plus words (`yt cats`, `maps of europe`) is a search too, of that site, and keeps its first row. A visited site comes before commands the text only starts, and before an alias when the site has exactly that name (`github`). Rows guessed from the user's own tabs and History never sit above it. Order: exact command names, address / visited site, commands the text starts, Search, Ask, commands the text only mentions, leading tab / History answers, then what is open.

**Which row is first: commands vs. search** (play-test 2026-12-12, `CommandBarSuggestion.suggestions`; tests in `CommandBarCommandsE2ETests`)
- Matching commands are ranked, not listed in `AppCommand.allCases` order: the exact title (ignoring case and accents), then an exact keyword (or its plural), then a title the text starts, then a keyword the text starts; `allCases` order breaks ties. Every title and keyword typed exactly runs its own command ("Import Passwords", "Capture Whole Page", "New Feed Folder from GitHub" used to run Import from Another Browser, Capture Region, New Feed Folder).
- Text that finds a command only as "keyword + more words" ("canvas login", "history of rome", "air traffic control rules") is searched first; the command is under the Search and Ask rows. (Until 2026-12-21 the command ran first.)
- Commands never push the address, the web search or a matching open tab off the card: the lowest-ranked command rows give way.
- "@word" while Agents are off or in a private window: the search row is first and the agent rows sit under it (Return searches instead of "Agents are switched off").
- (2026-12-13) Page tools as commands: **Reader**, **Find on Page**, **Zoom In**, **Zoom Out**, **Actual Size**, **Web Inspector** (`AppCommand.pageToolCommands`). Each runs exactly what its key runs (`pageToolShortcut` → `perform(_:)`: ⇧⌘R, ⌘F, ⌘+, ⌘−, ⌘0, ⌥⌘I). They are offered only while a web page is in front (not the start page, an Easel, a note or the agent chat; `pageToolIsAvailable`), Reader only when the page has an article, and in private windows too. They are not in the Tools menu. Web Inspector has no setting of its own: every page is inspectable (`WebKitTab` sets `isInspectable`), so it follows the page.
  - Their names start with everyday words, so they rank differently from other commands: an exact title or alias runs them (`zoom in`, `reader`, `devtools`); a title or alias the text starts counts only once the text goes past its first word (`zoom i`, `find o`, `web i`); "alias + more words" never counts. So `zoom`, `find`, "find flights", "zoom login", "reader digest", "inspector gadget" and "100% cotton" stay searches. (`reader` alone is Reader's exact title, offered only on an article page.)

**Editor** (`SiteSearchEditorView`, `aere.siteSearchEditor`)
- Title, a hint, and Restore Defaults (`aere.siteSearchEditor.restoreDefaults`).
- A list of rows (`aere.siteSearchEditor.row.<keyword>`). Each row has the keyword as a paper chip, the name and the middle-truncated template, plus Edit (`.edit.<keyword>`) and Delete (`.delete.<keyword>`). (2026-12-16) Return edits and ⌫ deletes the row; Delete and Restore Defaults have Undo, a deleted keyword comes back at its place.
- Below the list, an "Add a site" form:
  - Fields `aere.siteSearchEditor.keywordField` / `nameField` / `urlField`. Return in any field saves.
  - Add / Save (`aere.siteSearchEditor.save`) and Cancel (`aere.siteSearchEditor.cancel`, shown while editing). (2026-12-16) Esc in the form while editing does what Cancel does; while adding a site it leaves the typed text alone.
  - Problems appear in `aere.siteSearchEditor.message`.

## Auto picture in picture (`Features/Media/AutoPictureInPicture.swift`)

**When it pops out and back**
- `BrowserWindowController.refreshSelection()` calls `autoPictureInPicture.update(displayed:workspace:enabled:)` with the window's displayed items (the selected tab, or every pane of its split).
- A tab that leaves that set while `MediaState` says it is playing, has video, allows PiP and isn't already in PiP is popped out.
- (QA, #232) The video must play with sound (`MediaState.canAutoPictureInPicture`: not muted, volume above 0). A muted autoplay "hero" loop never pops out. With a hero and the video being watched, the watched one is chosen.
- Never popped out: audio, an ended video, a video in a frame (the page script runs in the main frame only), a Peek over the tab, Little Arc's page.
- Moving focus between split panes isn't leaving. Taking the video's pane out of the split is. The request is `window.__aereMedia.enterPiP()` in the "aere" world, the same call the mini-player's PiP button makes.
- A tab this window popped out is closed back into the page (`WKWebView.closeAllMediaPresentations`) when the window shows it again.
- Tab switches, Space switches and split changes all go through the same path.

**Making the close stick**
- If the page hasn't answered the enter request yet, the close waits for the answer.
- WebKit drops a close that arrives while the PiP window is still animating in, so the close is re-sent up to twice, 0.6 s apart, while the tab is shown and still in PiP (#223).
- A refused enter ("no-video", `error:…`) leaves nothing to close.
- Turning the switch off while a video is popped out still brings it back when the tab is shown.
- (QA, #233) A popped-out tab that is closed is forgotten.

**Tests without a PiP window** (QA, #240): `AutoPictureInPicture.recordsInsteadOfPresenting` makes the enter request a dry run, `enterPiP(true)`. The page picks the video and answers as the real call would, and the choice is kept in the aere world's `lastPiPCandidate`. Closes are only counted (`closeRequests`).

**The setting**: General page switch `aere.settings.autoPiPToggle` ("Picture in picture when you leave a playing video").

## Decisions

- **Auto-PiP defaults off under the XCTest host.** Otherwise every older test that plays the fixture video and then switches tabs (Media, Now Playing, the suites) would open real PiP windows on the owner's desktop and change those tests' state (#224). The auto-PiP test turns it on with a real press.
- **Auto-PiP only counts switching inside the window.** The window losing key (another app, Settings, the Command Bar) doesn't count: the page is still on screen. Only a PiP this window started is closed on return, so one the person opened from the mini-player stays.
- **Site search uses Tab only**, not Space as in Chrome. Space after "w" would hijack ordinary searches that start with a keyword ("w hotels").
- **Copy URL lives in Edit**, after the pasteboard group, like Safari's "Copy Link" placement.
- (2026-12-13, owner decision) **⇧⌘C stays Copy URL.** It is not a small floating window for links from other apps. A link opened from another app opens as a tab in the front window, and a link from a pinned tab to another site opens in Peek.
- (2026-12-13, owner decision) **⌃Tab goes in most-recently-used order**, like the macOS app switcher: one press goes back to the tab you were just on; hold ⌃ and press Tab again to go further back. ⌃⇧Tab goes the other way. ⌘1–⌘8 pick a tab by its place in the sidebar, and ⌘9 picks the last tab.
- **Swapping is explicit.** A taken key never silently steals. The banner says what both shortcuts would end up with.
- **The recorder takes ⌘ keys before the menu bar**, so recording ⌘R doesn't reload the page behind Settings.
- (QA) **Muted videos don't auto-PiP** (#232). A muted autoplay loop is decoration, not something being watched. A muted video can still go into PiP from the mini-player's button.
- (QA) **Copy URL drops a user name and password** from the address (#236). Passwords never go to the pasteboard or the screen.
- (QA) **Text-editing keys can't be bound** (#229): ⌘ / ⇧⌘ arrows and ⌘⌫ would stop working in every field.
- (QA) **⌃ letters can be bound** (#226, as in Arc). They then stop doing their text-editing job in fields. ⌃F1–⌃F8 are macOS keyboard navigation and are refused.

## Tests

`Aere BrowserE2ETests/Smoke/ShortcutsSearchPiPSmokeE2ETests.swift` has 5 tests:

1. `testCopyURLFromAFocusedFieldPeekCommandBarMenuIncognitoAndLittleArc`
   - ⇧⌘C from a focused page field (real click + real typing first) copies `.string` and `.URL` and types nothing into the field. The toast shows, then hides.
   - A Peek copies the Peek's page.
   - The Command Bar command and Edit ▸ Copy URL (menu item key ⇧⌘C) copy.
   - An Easel shows "Nothing to copy" and copies nothing.
   - Incognito copies. Little Arc copies to its own pasteboard and shows its toast.
   - Snapshots: `m13b-copied-toast-light/dark`.
2. `testRebindConflictSwapRefusalsUnbindPersistAndReset`
   - Real clicks on recorders and real keys rebind New Tab → ⌘K. ⌘K opens the Command Bar from a focused field. ⌘T is no longer a shortcut or a menu key.
   - Reload ← ⌘K shows the conflict. Keep Current changes nothing; Swap trades the keys, and the menu bar updates.
   - ⌘Q, J and ⌥⇧J are refused.
   - ⌫ unbinds Print (menu shows no key). Esc cancels.
   - ⌃⌥⇥ is recorded through `keyDown` and toggles the sidebar from a focused page field (via `sendEvent`). ⌘S is free.
   - A relaunch with the same storage keeps bindings, editor and menu.
   - Reset (takes ⌘T back) and Reset All.
   - Snapshots: `m13b-shortcuts-editor-conflict-light/dark`.
3. `testSwapWithATwoKeyShortcutAndResetTakesItsKeyBack`
   - Swapping with a two-key shortcut, and reset taking keys back.
   - ⇧⌘+ normalises to ⇧⌘=, and ⌥⌘˜ to ⌥⌘N.
   - Stored reserved and bare keys are dropped on load.
4. `testSiteSearchEditorCommandBarChipAndPersistence`
   - The editor's validation, typed with real keys: `%s` in the host, missing `%s`, `javascript:`, duplicate keyword.
   - Add a fixture engine and edit a shipped name.
   - In the Command Bar, a keyword + Tab shows the chip. Return opens `/m13b/search?q=cats%20%26%20dogs%3F`, and the fixture sees the encoded query. ⌫ on empty leaves. A non-keyword Tab still moves down.
   - Relaunch persistence, Delete, Restore Defaults.
   - Snapshots: `m13b-site-search-editor-error-light/dark`, `m13b-site-search-editor-light/dark`, `m13b-site-search-chip-light/dark`.
5. `testAutoPictureInPictureOnTabAndSpaceSwitches`
   - The General switch is pressed. The silent fixture video plays.
   - Another tab enters real PiP (answer "ok", `isInPictureInPicture`). Back exits PiP and the video keeps playing.
   - Another Space enters, back exits.
   - Paused: no enter. Switch off: no enter. `disablepictureinpicture`: never.
   - The switch survives a relaunch.

`Suite/ShortcutsAuditE2ETests`:
- The menu test expects "Copy URL", and checks that every shortcut's menu item mirrors its live binding.
- New `testEveryLiveBindingMatchesAndTheMenuBarMirrorsIt`: every combo of every shortcut (defaults, after rebind / swap / unbind / a ⌃F9 binding, after Reset All; ⌃F5 became reserved in #229) is matched by a key event built from it, no combo is bound twice, and the menu mirrors it.

`Suite/AdversarialShortcutsSearchPiPE2ETests` (adversarial QA, 8 tests):
1. `testReservedSystemAndTextEditingKeysAreRefusedWithRealKeys`
   - 33 macOS and text-editing keys are recorded with real key events and refused (#229). Snapshots: `m13b-qa-shortcuts-reserved-light/dark`.
   - Keys without ⌘ or ⌃ (plain, ⇧, ⌥, bare F5, arrows, fn + arrow, Return, ⇧Space) are refused.
   - ⌘é on AZERTY is the 2 key (a conflict with Tab 2). AZERTY ⌘& / ⌘" / ⌘( / ⌘! select Tabs 1 / 3 / 5 / 8 (#239). Keypad + still zooms in.
   - The ⌥E dead key records ⌥⌘E, and the same press matches it. The ISO § key beeps.
2. `testTamperedStoredShortcutsLoadSafelyAndTheSameEveryTime`: not a dictionary, wrong-type values, 5,000 unknown ids, two shortcuts on one key, all-invalid lists, explicitly empty lists, a live reload with tampered values and the menu bar (#230).
3. `testSwapCyclesUnbindSecondWindowRelaunchAndClosedRecorder`
   - A → B → C swap cycles, including two-key shortcuts; every key is bound once.
   - Unbound ⌘T does nothing. A second window gets a later change at once.
   - The cycle survives a relaunch.
   - A recorder whose window closes stops (#234).
4. `testControlBindingsInFieldsLittleArcAndOverCards`
   - ⌃⌥C Copy URL from a focused page field and in Little Arc (#235).
   - ⌃A unbound reaches the page; bound, it is taken from the field (#226, documented).
   - A rebound ⌘K works over the History card.
5. `testCopyURLFromOddPagesSplitsAndRapidPresses`
   - Odd addresses: credentials (#236), a fragment, a 2 MB `data:` URL (#237), `about:blank`, an error page, a crashed page.
   - Split View panes, right-to-left text, 25 rapid presses, nothing selected.
   - Snapshots: `m13b-qa-copied-toast-rtl-light/dark`.
6. `testSiteSearchEncodingTemplatesKeywordsAndModeExits`
   - Exact encoding, and the request the fixture receives.
   - 14 hostile templates, plus `%%s` (#231).
   - Address-like and command-word keywords, case.
   - Tab on empty, Esc, a Space switch, incognito.
7. `testTamperedSiteSearchListLoadsSafelyAndEmptyListPersists`
   - Garbage, invalid templates, duplicate keywords and ids (#238), 20,000 engines.
   - Deleting every engine in the editor survives a relaunch. Snapshot: `m13b-qa-site-search-empty-light`.
8. `testAutoPictureInPictureEdgeCasesRecordedWithoutAPiPWindow` (dry run, no PiP window)
   - Muted hero; hero + played video (#232); audio; ended; cross-origin frame.
   - 16 rapid switches; a video already in PiP; split focus; Peek.
   - The switch off mid-play; a closed popped-out tab (#233); Little Arc; incognito.

**Exercised:** real key presses and clicks from focused page fields, recorders, Settings fields and the Command Bar; real WebKit PiP enter/exit under the test host (as the M5 Media test does); relaunch persistence for all three settings.

**Not exercised:**
- Real `NSPasteboard.general` (by rule).
- The SwiftUI Settings scene itself: tests host `AereSettingsTabsView` in their own window, as the M8/M10 settings tests host the pane.
- Hardware keyboards with non-ANSI layouts: the ⌥ fallback uses ANSI key codes, so on AZERTY/QWERTZ an ⌥-shortcut is recorded by its ANSI position.
- Auto-PiP when the window is minimised or another app covers it (by design it doesn't trigger).
- A real person's PiP window being moved or closed by hand before returning to the tab.
- (QA) Not testable without a real PiP window, so not covered by the dry run:
  - The page calling `exitPictureInPicture()` itself.
  - Closing a tab while its video is really in PiP (WebKit closes the PiP window with the web view).
  - Hibernation of a tab in PiP. Hibernation skips playing media; a paused tab in PiP would be unloaded, which ends PiP.
- (QA) Also not covered:
  - `file:` and `blob:` pages for Copy URL. A `javascript:` URL never becomes a page's address, so there is nothing to copy.
  - Rebinding while onboarding or the Command Bar panel is key: those windows aren't `BrowserWindow`s, so only the menu bar's key equivalents apply, and tests can't drive the real SwiftUI menu.
  - Hardware AZERTY/QWERTZ keyboards: the test Mac's layout is ANSI, so AZERTY presses are synthetic events with real key codes.
- (QA) Known design limits, kept:
  - A ⌃-letter binding takes that key from text fields (#226).
  - A site-search keyword equal to a command word gives Tab to the site; Down reaches the other rows.
  - The Site Search list shows nothing (no hint) when every engine was deleted.
