# M16 AI extras (2026-12-07)

The AI pieces M16 left unbuilt, minus the local MLX model (deferred by the owner, 2026-12-07):
Tidy Tab Titles, Tidy Downloads, Command Bar answers about the user's own tabs and History, a summary inside the
Peek card, and AIQueue deadlines that are enforced for queued jobs too. Same rules as M16: on-device Apple model only,
off by default, per-feature switches in Settings ▸ AI, user-started work always runs, automatic work follows the
battery rule, incognito refused with `aere.aiNotice`, page / tab text is untrusted data in `AIPrompt` blocks, the
XCTest host uses `FakeAIEngine` / `FakePageEmbedder`. AI features never wake a tab or keep one loaded: a sleeping
(hibernated or unloaded) tab contributes only its stored title and URL.

## Settings ▸ AI switches added

| Feature (`AIFeature`) | Id / key | Kind | Default with AI on |
|---|---|---|---|
| `tidyTitles` | `aere.settings.ai.feature.tidyTitles` / `aere.ai.feature.tidyTitles` | user-started | on |
| `tidyTitlesAutomatic` | `aere.settings.ai.feature.tidyTitlesAutomatic` / `aere.ai.feature.tidyTitlesAutomatic` | automatic | off |
| `tidyDownloads` | `aere.settings.ai.feature.tidyDownloads` / `aere.ai.feature.tidyDownloads` | automatic | off |
| `askTabsHistory` | `aere.settings.ai.feature.askTabsHistory` / `aere.ai.feature.askTabsHistory` | user-started | on |
| `awaySummary` (2026-12-22, `coordinator-inbox.md` §5) | `aere.settings.ai.feature.awaySummary` / `aere.ai.feature.awaySummary` | automatic | on |
| `chatTitles` (2026-12-25, `agent-chats-and-folders.md`) | `aere.settings.ai.feature.chatTitles` / `aere.ai.feature.chatTitles` | automatic | on |

## Tidy Tab Titles

(stream tidy-titles) Arc's "Tidy Tab Titles": shorter titles in the sidebar, on demand and optionally automatic. The page's
real title is never touched: `TabWebState.title` (history, saved sidebar title, window / Peek data) stays as the page
reported it; only `TabWebState.titleOverride` (`TabTitleOverride { title, source }`) is set, and `displayTitle` shows it
only while the page's own title still equals `source`. A fresh page title (`document.title = …`, a navigation) wins by
itself. Files: `Features/AIExtras/` `TabTitleTidier.swift` (rules, prompt, schema, answer checks), `TidyTitlesModel.swift`
(`TabTitleCenter`), `TabTitleStore.swift` (files), `TidyTitlesCommands.swift` (window part, notice); small hooks in
`BrowserWindowController` (`titles` property, `beginTidyTitles` / `syncTidyTitles` / `endTidyTitles`, two menu items) and
`AppCommand.tidyTabTitles`.

**A name the person gave** (2026-12-16) uses the same file and the same place on the handle, and wins: Rename Tab… on a tab's
right-click (or a double-click on its name) stores `{"title","source":"","named":true}`, and `TabTitleOverride.isName` shows
over every page title, through navigation, relaunch, closing, archiving and Undo. An empty name gives the page's title back, and
so does Restore Original Title. Tidying, on demand or automatic, leaves a named tab alone. An older Aere reads the entry as a
short title for an empty page title, so it shows the page's own. Private windows keep a name in memory only
(it survives Unload there too). A name can have 300 characters; a longer one is cut, never refused (`TabTitleFile.tabName`).

**Triggers.** Command Bar "Tidy Tab Titles" (`AppCommand.tidyTabTitles`; keywords "tidy tab titles", "tidy titles",
"shorten titles", "shorten tab titles", "clean tab titles", "clean titles"; also in Tools ▸ Tidy Tab Titles…): every website
tab of the current Space, Pinned and Today (Today folders included), ≤ 400 (`TabTitleTidier.maxTabsPerRun`). Favorites,
Easels, Notes, folders and tabs with no address or `about:` are skipped. A tab's context menu: "Tidy Title"
(`aere.menu.tidyTitle`) and, while a short title is shown, "Restore Original Title" (`aere.menu.restoreTitle`). Optional
"also tidy at the end of a Tidy Tabs run": NOT built (the two features stay independent; one Command Bar entry runs both
in turn).

**Gates (matches Tidy Tabs).** The Command Bar entry is always listed; running it with AI off, the feature switch off or in a
private window shows `aere.aiNotice` (value `unavailable.turnedOff` / `unavailable.featureOff` / `unavailable.incognito`, the
`AIService.code` of the failure) and changes nothing. The context-menu "Tidy Title" is hidden in those cases (private
window, AI off, `.tidyTitles` off); "Restore Original Title" stays while a title is overridden. When the switches are on but
Apple's model isn't available (Apple Intelligence off, still downloading, …) the rules still run (they need no model) and the
model part is skipped silently. Never woken, never loaded: a sleeping tab contributes its saved `state.title`; only the
override is set, on the tab's (unloaded) handle.

**Rules** (`TabTitleTidier.rules(title:host:)`, pure, 35 table cases in the test): control / bidi characters dropped and
white space collapsed; a leading count `(3) ` / `[12] ` / `(99+) ` and a count ending a part (`Inbox (3)`) dropped; the title
is cut into parts at ` | `, ` - `, ` – `, ` — `, ` · `, ` • `, ` » `, ` / ` (spaces around) and `|` `·` `•` `»` `›`, or an
en / em dash not touching a digit; a part at the START or END that names the site is dropped (the host's registrable name,
"the" + it, it + TLD ("Amazon.com"), a sub-domain label joined to it ("Google Docs"), a small alias table: Gmail,
Twitter / X, Wikipedia, BBC, NYT, Stack Overflow, …); e-mail address parts (Gmail's account line) go wherever they are when
something else remains; a leading `Site: ` is dropped. Never: an empty result, only the site's name (a title that is just
the site name, or the host, is left as it is), a change to a title with none of the above. The rules never cut words and
never add an ellipsis. Known limits: "Dashboard | Acme Corp" on acme.com stays (only an exact site name is dropped);
"YouTube - Broadcast Yourself" on youtube.com becomes "Broadcast Yourself".

**Model** (only for titles still longer than `maxLength` = 40 characters after the rules): one guided call per batch of ≤ 10
tabs (`AITask.tidyTitles`, schema `{titles: [{id, title}]}` with ids constrained to the batch's temp ids t0…), one
`AIUntrustedBlock` labelled `tabs` with lines `t0 | title | host` (the title as the rules left it, cut at 160 characters,
`|` made `/`; the host without www; no address, path or page text), the task text after the data, priority `.userBatch`,
kind `.userStarted`, deadline 60 s. Every answer is checked (`TabTitleTidier.accepts`): one line after collapsing, 1…40
characters, SHORTER than the rules' result, not only the site's name, and every word (case, diacritics and punctuation
ignored) must appear in the ORIGINAL title **in the same order**: the model may drop words but never invent, reorder or
rephrase (decision: titles are untrusted page text, so a hostile title or a hijacked model can't put new words in the
sidebar; the cost is that "Baking sourdough" for "How to bake sourdough" is refused and the rules' result stays). Symbols
(emoji, currency) must come from the title too. A failed check keeps the rules' result (or the title); a malformed batch or
a model failure keeps what the rules did and the notice says "The model couldn't help with the rest." Staleness: an answer
is applied only if the tab still exists and its `state.title` is still the title the run started from (else
`staleDiscards`).

**Real model (measured 2026-12-07, opt-in `RealTidyTabsQualityE2ETests.testRealTidyTitlesAnswerAcceptance`, `tools/e2e.sh --slot 4 --real-ai`; 40 invented titles, 30 need the model).** Before (batches of 20, task "…using only its own words in their original order"): 10 of 30 answers accepted (33 %), the other 20 all `tooLong`: the whole first batch of 20 only dropped the site name and kept 66-85 characters; the second batch of 10 was accepted 10/10; mean 24.2 characters cut per title, 486 ms per tab, 14.6 s. After (batches of 10, task line adds "Each title must be at most 40 characters: keep only the main phrase and cut the rest."): 26 of 30 accepted (87 %), 4 `tooLong` (13 %), no invented / reordered / site-name-only answer; mean 52.3 characters cut per title, 318 ms per tab, 9.5 s, 3 calls. So batch size 10 plus the stricter line fixed it and the planned code-side cut (cutting a valid answer at a word boundary) was NOT built (rule: only if > 25 % stay `tooLong`). Quality caveat: some accepted answers are terse ("loop skip", "What you building", "Quarterly earnings beat"); the strict check can't judge usefulness. Rejected ones keep the rules' result.

**Run and Undo.** Rules apply at once (so the sidebar changes in the same turn), the undo notice
`aere.tidyTitlesUndoNotice` (message "Shortened N titles", value = message) with `aere.tidyTitlesUndo` appears at once and is
updated when the model finishes; 10 s (`titles.undoNoticeSeconds`). Undo restores exactly the override each touched tab had
before (usually none), cancels a run still going (its late answers are dropped by a token), and shows "Titles restored.". A
run where nothing would change (all short, or already tidied) shows a page notice and leaves the previous run's Undo alone.
Tabs already overridden are not re-sent unless their short title is still over 40 characters. No Edit ▸ Undo hook (the
notice button only).

**Automatic mode** (`.tidyTitlesAutomatic`, off by default; needs AI on and `.tidyTitles` on; never incognito). While on, one
`ObservationLoop` per tab (rewired on every workspace change and settings change) watches `state.title`; when a loaded
(not hibernated) tab's title changes, the rules apply at once; if the result is still over 40 characters the tab joins a
queue and ~1 s after the last change (`automaticDebounce`) one batched model call runs as `kind .automatic`, feature
`.tidyTitlesAutomatic`, priority `.automatic`; `service.refusal(for: .tidyTitlesAutomatic, kind: .automatic)` decides (the
battery rule, Low Power Mode, thermal, availability): a refusal means rules only (`automaticModelSkips`). The initial title
at wiring time is the baseline (no work for tabs that were already loaded). Switching the feature off cancels the loops and
the queue. On-demand runs stay available on a low battery.

**Persistence (no schema change).** `<storage root>/TabTitles/<profile uuid>.json` per profile (`{"version":1,"titles":
{"<item uuid>":{"title","source"}}}`); folder 0700, file 0600, written atomically by a serial utility queue 0.4 s after the
last change, read off the main actor when a window opens (`TabTitleCenter.sync` is called from window init and every
`workspaceDidChange`), ≤ 4 MB / 5,000 entries, unreadable / wrong-shape files read as empty, an empty set removes the file,
and deleting a profile removes its file (`TabTitleCenter.profileWasDeleted`).
Applied to handles as tabs appear (an unloaded handle is created the same way the sidebar does; nothing is woken: after a
relaunch a sleeping tab shows its short title with its web view not loaded and no request to the server). Pruned: items that
no longer exist, a title the page replaced for good (not while loading or asleep), and — once per launch — files of profiles
that are gone (there is no delete-profile hook in my paths; the launch check also covers a profile deleted while the app
was closed). A write for a profile whose file hasn't been read yet waits for it (the first save after load merges, `flush()`
reads first). The window flushes on close. Incognito: no centre work at all (`storageRoot` nil, `set` refuses), the command
shows the notice, the menu item is hidden. Settings / the switches don't remove saved titles (they keep showing; "Restore
Original Title" is always there).

## Tidy Downloads

Setting: Settings ▸ AI "Give downloads readable names" (`AIFeature.tidyDownloads`, key `aere.ai.feature.tidyDownloads`),
automatic kind, OFF by default; needs the master AI switch. Off (either switch) = nothing is considered, renamed or recorded.

Files: `Features/AIExtras/DownloadNaming.swift` (pure rules), `DownloadTidier.swift` (owned by `DownloadCenter.tidier`,
called from `downloadDidFinish`), `Engine/DownloadCenter.swift` (`DownloadItem.pageTitle` / `originalFilename` /
`finishedSignature`, `renameFinished`, `restoreOriginalName`, `fileIsUnchanged`), Library row button.

Inputs (all untrusted, never file contents): the saved file name, the download address (registrable host label + the last two
path segments; the query and fragment are NEVER read; segments with id-like tokens and the file's own segment are dropped),
and the page title of the tab that started it (`WKDownload.webView?.title` at track time; nothing is woken or loaded; cut
to 200 characters).

"Readable" heuristic (a name's base without extension is split at non letters/digits): word = 3+ letters, not id-like, not
a camera prefix (img dsc dscn dscf pxl mvi vid pic) or generic word (download, file, document, untitled, image, photo, data,
export …); id-like = 5+ digits only, 6+ letters-and-digits that are all hex, 6+ chars with 40 % digits, 8+ hex letters, 24+
letters; short numbers (2026, 07) and short mixes (h264) are neutral. Readable = at least one word and at most one id-like
token. `report`, `invoice_83747382`, `Screenshot 2026-12-07 at 10.22.33` stay; `f8a1c3e9`, `IMG_20261207_8841`, `download (3)` are tidied.

Plan (`DownloadNaming.plan`): readable → keep. Otherwise 1. page title (first segment before ` | - – — · • ::`, cleaned,
≤ 8 words / 60 chars, not "Untitled"/"New Tab"/the host) → rules rename, no model. 2. A real title that is too long →
model. 3. Address words (`Bank statements 2026-11`, needs ≥ 2 tokens and a real word in the path) → rules. 4. Words in the path
but nothing decent → model. 5. Nothing → untouched. The model (guided `DownloadNameSuggestion {name}`, task
`downloadNameGuided`, feature `.tidyDownloads`, kind `.automatic`, priority `.automatic`, 20 s deadline, three labelled
blocks `file name` / `address words` / `page title`) only runs when `AIService.refusal` is nil: on a low battery / Low Power
Mode / hot / model not ready the rules still run, the model step ends `modelRefused`, nothing renamed (no truncating fallback).

Validation (rules and model alike): the model's own extension is dropped; characters limited to letters, numbers, marks,
spaces and `- _ ' ( ) , &` (no separators, dots, control, bidi, emoji); ≤ 80 characters (cut at a word); readable; every token
must be a word of the inputs (case-insensitive, plural "s" folded: "photos" → "photo" ok, "secrets" invented → refused);
not the original name. The ORIGINAL extension is kept exactly (`.JPG` stays, `.tar.gz` whole) and none is added to an
extension-less name. The file name then goes through `DownloadCenter.uniqueDestination` (sanitizing, numbered on collision,
reserved paths of running downloads) and `renamex_np(RENAME_EXCL)` in the same folder: atomic, never overwrites.

When: only after `downloadDidFinish` (never during writing). Skipped, with an outcome code in `DownloadTidier.outcomes`
(`privateDownload`, `askedWhereToSave`, `alreadyReadable`, `noInputs`, `modelRefused`, `modelFailed`, `invalidName`,
`fileChanged`, `openedMeanwhile`, `removedMeanwhile`, `renameFailed`; success `renamedByRules` / `renamedByModel`):
incognito, "ask where to save", file moved / deleted / appended to (size, modification date, inode compared with the values
recorded at finish, checked again right before the rename), Open or Show in Finder pressed meanwhile, row removed from the list, switch turned off
while the model worked. The item shows the new name (`filename`, `destination`), so the Downloads card and Library do.

Undo: `DownloadItem.originalFilename` (memory only; the Downloads list is not saved, so nothing survives a relaunch). Library
▸ Downloads shows `aere.library.download.keepOriginal.<item id>` ("Keep Original Name", undo glyph) on a finished renamed row;
it renames back under the same checks (a taken name gives "name (2).ext"; a moved file is left alone), then the button goes
and the item is not tidied again. The Downloads card (PageTools/PageToolCards.swift, not part of this stream) should get the same: in its finished row,
when `item.originalFilename != nil`, add a button calling `engine.downloads.restoreOriginalName(item)`.

QA round (stream tidy-downloads-qa). Behaviour pinned down: the rename is proven against the file that finished: `FileSignature`
reads with `lstat` semantics (`attributesOfItem`), so a symlink, a directory, or a replacement file (even a hard link to another file)
swapped in at the path has the wrong type or inode and ends `fileChanged`; `renamex_np` renames the path itself and never follows a
final symlink, so a swap in the few microseconds between check and rename would move the swapped entry, not what it points at. Two
downloads finishing together, or a running download holding the tidy name, end with distinct names (`uniqueDestination` sees disk +
reserved paths; `RENAME_EXCL` is the backstop). Cancelled downloads never reach `consider` (no outcome, no state); a failed one
the same. Destination folder: the rename uses the item's own folder, so changing the folder in Settings later changes nothing.
Same volume only (same folder), so no cross-volume case exists. Not retroactive: a download that finished while the switch was off is
never considered after it is turned on. Names are limited by BYTES: the base gives way, the extension (e.g. `.exe`, `.tar.gz`, even
a 26-byte one) is never cut; an extension leaving no room ends `invalidName`. Burst: at most `DownloadTidier.maxPendingModelJobs`
(8) model jobs wait or run; later ones end `modelBusy` at once (rules results are unaffected). APFS treats NFD and NFC as the same
name, so an NFD title colliding with an NFC file gets "(2)". Not covered: a different volume as destination via a mount at the folder.

## Command Bar answers about tabs and History

(stream ask-tabs-history)

Type a question about your own tabs or History into the Command Bar and answer rows point at the open tab (switch to it,
switching Space first) or at the page in History (open it). Retrieval only: NO generative model call, so there is no model
prompt, no injection surface and nothing to time out; nothing leaves the Mac. (A model call could rephrase a question into
better search words or pick among close candidates; not built, the embedder + full-text + time windows already answer the
shapes below.)

**Gates.** AI on + `AIFeature.askTabsHistory` on (Settings ▸ AI). History answers also need `.historySearch` on and a
History index (non-incognito window with a store); tab answers don't. Incognito windows get NO answer provider (no rows, no
notice in the bar). Only the window's current profile: tabs of every Space of that profile (a sleeping tab contributes its
stored title and address and is never woken; in a Split-pane bar only the current Space's tabs), History of that profile.

**What counts as a question** (`AnswerQuestion.parse`, English only): ends with "?", starts with which / what / where / when /
find / locate / show me / did I / do I / have I / was the / is there, or contains "I/we read | saw | opened | visited |
looked at | was reading | found …"; and a time phrase alone also asks (`github issue from last week`). A plain search
("flight booking"), an address and a single word are never answered. The content words are what is left after removing
question words, stop words and the time phrase ("which tab had the flight booking?" → "flight booking").

**Time phrases** (`TimePhrase`, English only) → a visit-date window: today, earlier today, yesterday, this morning / afternoon
/ evening, last night (yesterday 18:00 – today 06:00), N hours / days / weeks / months ago (also "an hour", "two days"), last
week / this week / last month / this month (calendar periods), in the last / past N hours-days-weeks-months, past week, on /
last Monday … (most recent such weekday before today). "monday" anywhere is a time phrase. History keeps one row per page
(its latest visit), so a page visited yesterday and again today is not found by "yesterday".

**Candidates.** Tabs: `PageEmbedder` (the History index's when it exists, else one made the same way; the fake under tests;
never `requestAssets`; assets missing → no tab answers) over `HistoryIndexText.titleText(title, url)` of every tab, vectors
cached per text (`AnswerVectorCache`, 2,000 max, pruned to the open tabs, written from the scoring task so a pass that ran
out of budget still fills it for the next key); scores ≥ the embedder's minimum, within 0.12 of the best, ≤ 3. History: full
text match on the content words + `HistoryVectorIndex.searchScored` (the open tabs' own History rows removed first, so they
don't crowd the window), filtered to the time window; a question with only a time phrase lists that window's newest pages
(`historyEntries`, newest first). (2026-12-21) Without a time phrase, a page
found only by meaning must share a word of the subject (`MeaningMatch.sharesSubject`). At most 3 rows: 2 tab rows, then History, then more tab rows if room.

**Rows.** New `CommandBarSuggestion.Kind`s `tabAnswer` / `historyAnswer`, raw values = accessibility help `answer.tab` /
`answer.history`; the row keeps the normal `aere.commandBarResult.N` id. Title = page title; subtitle `Open tab · <Space name>`
(`Open favorite · …`) or `History · yesterday 14:05 · host` (today / yesterday / weekday / `d MMM`, 24 h). Return or a click:
`.switchTab(id)` (Space switch included) or `.open(url)`. A row for a tab or page the bar already lists is not shown twice
(a plain History row of the same page is replaced by the answer; an answer for a tab the bar already lists is dropped).

**Ranking.** Answers lead only when the text is a question AND the best answer is confident (tab score ≥ minimum + 40 % of
the way to 1.0; a History answer found by full text or inside a time window): they go right under the rows made from the
typed text (Search, Ask, commands it mentions) and replace duplicates. They never go above the search and never move the
cursor off it (owner decision 2026-12-21: "do i need to pay for chatgpt to use skydive" has a question's shape, and one
word shared with an open tab made Return open that tab). Otherwise they
sit just above the History rows (below address, search, tabs, Spaces, notes). A bare search is never answered, so existing
rows and their order are untouched.

**Typing never waits.** The synchronous rows render on the keystroke exactly as before; the answer pass is a separate task
that starts after a 40 ms pause (`answerDebounce`), runs the embedding and store reads off the main actor, must finish
within 150 ms of the keystroke (`answerBudget`; later = skipped, counted in `skippedAnswerResults`) and is dropped when the
text changed meanwhile (generation ticket, `discardedAnswerResults`). Answers are cleared on every keystroke, never kept for
a prefix. Test hooks: `CommandBarController.answerBudget / answerDebounce / answerDelayForTesting`,
`TabsHistoryAnswerEngine.nowOverride`.

Files: `Features/AIExtras/TimePhrase.swift`, `Features/AIExtras/TabsHistoryAnswers.swift` (`AnswerQuestion`,
`AnswerVectorCache`, `TabsHistoryAnswerEngine`, `TabsHistoryAnswers`), `CommandBarController.swift` (kinds, `answers:` merge,
`startAnswers`), `BrowserWindowController.swift` (wires the engine, not in incognito), `HistoryVectorIndex.searchScored`.

## Summary in the Peek card

(stream peek-summary)

**Before:** `tabForAI` already returned the Peek's tab, and with a Peek open the Summary card was a second `OverlayView`
(`aere.summaryBackdrop`, `pageAI.peekOverlay`, `presentSummaryAbovePeek`) over the Peek, anchored to the address-pill glyph.

**Now:** the summary of a Peek page is shown inside the Peek card.
- `aere.peekSummaryButton` (sparkle glyph, Peek header, leftmost of the header buttons, accessibility value
  `offered` / `hidden`) is shown only while AI and Settings ▸ AI "Summarise" are on and the window is not private
  (same rule as `aere.aiButton`; in a private window the button is hidden and ⌥⌘S still shows the foundation's
  `aere.aiNotice` `unavailable.incognito`, now inside the panel). It follows Settings changes (`updatePageAIControls`).
- Button, ⌥⌘S, View menu and the Command Bar's "Summarise Page" all go through `summarisePage()`; with a Peek open it
  puts a `SummaryCard(embedded: true)` (no face, outline or title; still `aere.summaryCard`, same bullet / progress /
  note / Copy / Stop ids and same model) into `PeekSummaryPanel` (`aere.peekSummary`, close `aere.peekSummaryClose`),
  a band under the page (200 pt, at most 45 % of the Peek page area). The page pane shrinks by that band once at
  open and grows back once at close (the web view is never reloaded; bullets streaming never change the band). The
  panel fades in with `AereMotion.Kind.findBarIn` (0.12 s, instant under tests / Reduce Motion rules); closing is at once.
  No Ask button from a Peek (as before).
- Reused unchanged: `SummarySession`, `AIPageText` rules, map-reduce, the per-window cache (a second press on the
  unchanged page is a cache hit with no request; `summaryCacheHits`).
- Ends (request cancelled, panel removed, `pageAI.summary` nil, no timer / overlay left): the panel's close button,
  Esc (closes the panel before the Peek), second press of the button / ⌥⌘S (toggle), Peek close (Esc, outside click,
  close button, replaced by another Peek), the Peek page navigating (`urlWatch`), AI / feature switched off (the
  notice shows in the panel), window closing. **Expand to Tab cancels** the summary (the page becomes a tab; a press
  there summarises the tab with the plain card; whether the cache makes that instant is unverified: the cache key
  includes the tab id, which may change when the Peek's tab is adopted).
- A summary of a Peek page never shows over the main tab: `validatePageAI` ends a session whose tab is not
  `tabForAI` whenever a Peek opens or closes. Removed: `presentSummaryAbovePeek`, `PageAIWindowState.peekOverlay`,
  `aere.summaryBackdrop`.
- Files: `Features/Peek/PeekCard.swift` (button, `showSummary` / `hideSummary`, `PeekSummaryPanel`),
  `Features/AI/SummaryCard.swift` (`embedded`), `Features/AI/SummaryCommands.swift`, wiring in `BrowserWindowController`.
- Test: `PageAIE2ETests.testSummaryInsideThePeekCard` (progressive bullets, no second overlay, no page reload via fixture
  request count, close then cache hit, Esc, cancel on Peek close and on navigation, feature off / on, AI off mid-run
  notice, plain card unchanged, private window button hidden). Two older tests updated for the removed overlay
  (`pageAI.peekOverlay` / `aere.summaryBackdrop` assertions in `PageAIE2ETests+Hardening`).
- QA (3 tests in `PageAIE2ETests+Hardening`: `testPeekSummaryTogglesSourcesAndLeaks`, `testPeekSummaryOddPagesAndGeometry`,
  `testPeekSummaryReduceMotionDarkAccessibilityAndIncognito`): 10 / 9 fast button presses, ⌥⌘S then button and back
  (consistent toggle), a main-tab card closing when a Peek opens (the request reads the Peek page, never the tab's), Back
  in the Peek and Expand mid-stream cancel, no panel / summary / `AereMotion` run left after Peek close, pressing before
  load and on a failing address, image / PDF / near-empty pages (the message shows inside the card), a 900-paragraph page with
  6 streamed steps (the page pane resized 0 to 2 times, not per line), panel ≤ 45 % at 480x420 and 420x300, Reduce Motion,
  Dark layout (no clipped labels), accessibility label / value, private window notice inside the panel with an empty cache.
  No product bug found. Untested: Little Arc (⌥⌘S there is not routed through the Peek path), real on-screen look.
- Unverified: real on-screen look of the panel (no snapshot reviewed), real 60/120 Hz fade.

## AIQueue deadlines

A request's `deadline` (absolute date) is now enforced at all times, not only when the job reaches the front:
- Past at submit or dequeue: `.timedOut`, never runs (unchanged).
- Reached while RUNNING: the race in `AIQueue.execute` cancels the engine call; the stream ends / `generate` throws
  `AIFailure.timedOut`, `fakeAI.cancelledCount` goes up, no further snapshots (verified; unchanged code).
- Reached while QUEUED (new): the job is removed from `pending` at its deadline (measured 0.30 s for a 0.3 s deadline
  behind a 1.5 s job), completes `.timedOut` (metrics `failed`, reason `timedOut`), `onChange` fires. Expired jobs
  complete in deadline order.
- Timer rule: at most ONE timer, for the earliest pending deadline (`deadlineTimer` / `deadlineTimerDate`), armed only
  while some pending job has a deadline, re-armed on submit / cancel / dequeue / requeue, cancelled when none remain.
  An empty queue or one of deadline-less jobs holds no timer (`AIQueue.hasDeadlineTimer`, read-only test hook).
- A preempted job requeues with its original deadline, so it times out on time while waiting behind the preemptor.
- Features already show `.timedOut` through `AINotice.content(for:)` ("That took too long" / "The model didn't answer in
  time."); no feature or AIService change was needed.

## Tests

### Tidy Tab Titles QA (adversarial, 8 more tests in `TidyTabsE2ETests+Titles.swift`)

`testQAHostileTitleFilesAreIgnoredOrBounded` (files: control / bidi / line-separator characters, > 2,000 characters, wrong types, version 2, NUL key,
over the 4 MB cap, symlinked file read as empty and replaced on write without touching its target, linked folder never written through,
> 5,000 entries bounded), `testQAForeignProfileEntriesAndMovedTabsKeepTheirTitlesInTheRightFile` (a Work tab listed in the default profile's file is not applied;
a tab moved to another profile re-homes into the other file), `testQARapidRepeatedRunsRunOnceAndUndoStillRestores` (5 presses = 1 run, 1 request; a no-op second run keeps Undo),
`testQATwoWindowsClosingOneMidRunAndUndoInTheOther`, `testQAAutomaticLoopsFollowSwitchesAndHandles` (`autoLoopCount` 0 when switched off / AI off, one loop per tab,
a replaced handle is watched, a closed tab's loop goes), `testQAFlippingTitlesSleepingTabsAndFavorites` (a fresh title wins at once, reload keeps the short title,
a hibernated tab keeps it and is never woken), `testQASyncStaysCheapWithAThousandTabs` (`AIEXTRAS-METRIC titleSyncMs=0.056 tabs=1000 saved=200`: no writes, no handles made),
`testQACommandBarOrderAndMenus` ("tidy" lists Tidy Today Tabs first, Tidy Tab Titles reachable, Tools menu).

### Tidy Tab Titles tests (`TidyTabsE2ETests+Titles.swift`, 11 tests, all in class `TidyTabsE2ETests`)

`testTitleRulesTable` (35 cases incl. only-separators, RTL / bidi, emoji, a 2,000-character title, title = host, idempotent,
never empty), `testModelAnswerChecks` (invented / reordered / empty / emoji-only / site-only / not shorter / too long /
foreign emoji; prompt line; decode), `testTidyTitlesOnRealPagesWithUndoMenuAndFreshTitles` (real fixture pages, the real
Command Bar, rows' accessibility labels, `state.title` and the saved item title unchanged, one model request with exactly
`t0 | title | localhost` and the task after the data, a second run changes nothing and keeps Undo, `document.title` and a
navigation bring the fresh title back, Undo restores exactly, the context-menu pair),
`testSavedTitlesSurviveRelaunchAndSleepingTabsStayAsleep` (file modes, relaunch with the same storage id, the unselected tab
not loaded and no request to its path), `testClosedTabAndDeletedProfileEntriesArePruned` (closed tab, ghost profile file,
hostile files), `testBadModelAnswersFallBackToTheRules` (10 bad answers incl. malformed JSON and failures, Undo each time),
`testRunWithDelayRulesFirstThenModelAndStaleTabsAreDiscarded` (400 ms delay, rules visible before the model, a tab retitled
and a tab closed mid-run, Undo cancels a running run), `testBatchesOfTwentyAndExclusions` (45 tabs = 10 x 4 + 5, blank and
`about:` skipped), `testRefusalsAiOffFeatureOffAndPrivateWindows` (+ model unavailable = rules only),
`testAutomaticModeAppliesRulesAtOnceAndTheModelDebounced`, `testAutomaticModeOnLowBatteryAppliesRulesButNeverAsksTheModel`
(`--ai-on-battery --ai-battery-percent=20`: rules only, 0 requests, `automaticModelSkips` ≥ 1; the on-demand run still asks).

Command: `AERE_E2E_DD=/tmp/aere-dd-ai-tidy-titles tools/e2e.sh --slot 3 --wait=90 -only-testing:"Aere BrowserE2ETests/TidyTabsE2ETests"`
→ 36 tests, 36 passed (25 existing + 11 new), 0 data stores left; plus `AIFoundationE2ETests`,
`AppIdentityE2ETests`, `ShortcutsE2ETests`, `ProfilesE2ETests` → 35 / 35.

### Command Bar answers QA

`AIExtrasE2ETests+QA.swift` (11 tests): parsing and calendars (addresses ending in "?", empty / odd text, 2,000 characters,
America/New_York across spring-forward, "on Monday" asked on a Monday, "last Monday", Sunday- vs Monday-first "last week",
midnight sharp), the safe row title, AI off / feature off = no answer task, no History index, no engine, no model request,
tab answers without a History index, hostile titles, Return before answers, selection while answers arrive, a closed tab and
a deleted Space, History cleared while the bar is open, two profiles + an incognito window at once, and 300 tabs + 5,000
History rows. Measured (`AIEXTRAS-METRIC`, fake embedder, Debug): 300 tabs: rows in 1-2 ms, first answer 32 ms; 5,000 History
rows with a time phrase: answer in 31 ms. Changes: the "N days ago" window uses calendar days; a weekday that is today means
today ("last <weekday>" is always before); a one-token text is never a question; windowed History reads the newest 5,000
rows, not the frecency top 20; answer titles are one safe line (control / bidi characters dropped, 200 characters); a keystroke
cancels the scoring task itself; `answersEnabled` stops the answer task before it exists; the cursor follows a row replaced
by an answer for the same page.

### Command Bar answers tests

`AIExtrasE2ETests` (stream ask-tabs-history, 7 tests, `tools/e2e.sh --slot 3 -only-testing:"Aere BrowserE2ETests/AIExtrasE2ETests"`):
`testTimePhrasesAndQuestionShapes` (pure), `testQuestionFindsTabsByMeaningAndSwitches` (synonym embedder: "flight booking"
finds "Rome airline tickets" and an asleep tab in another Space that stays unloaded, another profile's tab never shown,
Return switches Space + selects), `testNormalMatchesKeepTheirFirstRow` (plain search / address / exact tab / unanswered
question keep their first row; time-phrase search has answers below the search row), `testAnswersAreNotDuplicated`,
`testHistoryAnswersWithTimePhrases` (seeded visit dates: yesterday, 3 days ago, last week, last night, time-only question,
other profile excluded, Return opens the page), `testSwitchesAndIncognito` (master, feature, History search switches;
incognito has no provider and no rows), `testTypingNeverWaitsAndStaleAnswersAreDropped` (first rows at once with answer work
delayed 300 ms, a stale answer never shown, past the budget skipped, each tab text embedded once). Measured keystroke to
rows: 1 ms without answers, 0–1 ms with answers delayed 300 ms (`AIEXTRAS-METRIC`). Also green: LinksAIE2ETests,
BrowserShellE2ETests, ProfilesE2ETests, AIFoundationE2ETests.

### Tidy Downloads tests

Tidy Downloads (`AIExtrasE2ETests+Downloads.swift`, 8 + 6 QA tests, real WebKit downloads from fixture routes, links clicked on pages
with a chosen title): rules rename + readable untouched + extension kept + collision + address words + `.tar.gz` / extension-less;
no rename while writing; model path (delay, request shape, validation of invented / path / id / empty / malformed answers);
low battery rules-only and switches off; moved / deleted / changed / opened / revealed / removed before the rename lands;
ask-where-to-save and incognito untouched; hostile titles (`../../x`, `/`, bidi, 1,000 chars, emoji, `.hidden`, NUL) and the naming
functions; Keep Original from the Library (collision, row follows, moved file). QA: two finishing together + running namesake, cancelled download, symlink / directory / hard-link swapped in, Finder rename then Keep Original + Open uses the new path, 40-item burst cap + not retroactive, true extension and 255-byte fit, NFD vs NFC collision.

## What is not verified

- Tidy Tab Titles with the REAL on-device model (the optional slot-4 quality run was not made: no quality numbers; the
  fake answers are scripted). The strict "ordered subset of the title's words" check may reject many real answers; measure
  before relaxing it.
- Real hibernation timing of the perf area's sooner-sleeping tabs (a tab whose handle is dropped gets its override back from
  the saved file on the next workspace change, not at once); real window drag / compositor; Release build.
- The Tidy Tabs "also tidy titles at the end" option (not built).
- Command Bar answers: the real embedder's scores (the confidence share 40 % above its 0.8 minimum is a guess from the M16d
  numbers), non-English questions and time phrases, how fast a 300-tab window scores on the real model (the budget skips
  rather than blocks), real typing at speed (tests set the field text), the answer rows on screen (long subtitle is
  truncated at 240 pt).
- Tidy Downloads: the real on-device model's name quality (only the fake ran); real Finder Open / Show in Finder; the
  Downloads card button (not built, see Tidy Downloads); download names with non-Latin scripts beyond the generic rules.

## Lessons

Numbers reserved for this round: #830–#859 (tidy-titles #830–#835, tidy-downloads #836–#841, ask-tabs-history
#842–#847, peek-summary #848–#851, aiqueue-deadline #852–#854, review / QA #855–#859). The lead copies them into
`docs/bugs-and-lessons.md`.

### Tidy Tab Titles

- #830 — An override whose `source` isn't the tab's `state.title` is never shown: candidates took the title from
  `item.title` when `state.title` was empty (a handle created before the test harness set the item's title), so the short
  title never appeared. Fix: the source is always `tab.state.title` (what `displayTitle` compares), empty = skipped; tests
  copy the item title into the state (`addTitledTabs`). Test: every run test.
- #831 — A run that changes nothing reset the previous run's Undo: `begin()` cleared the record and the start of the run
  removed the notice before checking. Fix: decide first, `begin()` / remove the notice only for a run that does something.
  Test: second scenario of `testTidyTitlesOnRealPagesWithUndoMenuAndFreshTitles`.
- #832 — Saving before a profile's file was read would overwrite it (and skipping the write lost the change when the app
  closed first). Fix: `finishLoad` re-saves a dirty profile after merging, `flush()` reads an unread profile first.
  Test: `testClosedTabAndDeletedProfileEntriesArePruned`.
- #833 — "Already tidied" skipped a tab whose rules-only override was still over 40 characters, so a later manual run never
  asked the model about it. Fix: an existing override is skipped only when its title fits; otherwise it is a model job
  whose starting point is the override's title. Test: `testAutomaticModeOnLowBatteryAppliesRulesButNeverAsksTheModel`
  (the on-demand run after rules-only automatic work).
- #834 — The model is shown the title AFTER the rules (no site name, no count) but its answer is checked against the
  ORIGINAL title as an ordered subset of words; rules only drop whole parts and counts, so the rules' result is always such a
  subset and the check can't refuse a legitimate cut. Test: `testModelAnswerChecks`, `testTidyTitlesOnRealPages…`.
- #835 — `aere.aiNotice`'s value is `AIService.code(failure)` ("unavailable.turnedOff"), not the reason's own code; sidebar
  row labels change on the next main-actor turn (ObservationLoop), so a test reads them with `waitForRow`, never straight
  after `undoTidyTitles()` / a menu item. Test: the refusal and menu scenarios.
- #855 — A hand-edited or damaged title file could put control / direction characters or megabytes into the sidebar, a
  NUL-suffixed key parsed as a valid id, and a linked `TabTitles` folder was written through. Fix: `TabTitleFile.isUsable`
  (non-empty, ≤ 2,000 UTF-16 units each, no control / format / separator / private-use scalars), keys must be exactly 36
  bytes, `write` refuses a symlinked folder (a symlinked file is already refused on read and replaced on write). Test:
  `testQAHostileTitleFilesAreIgnoredOrBounded`.
- #856 — Profile bookkeeping: a tab moved to another profile (`rebind` drops its handle) kept its entry in the OLD profile's
  file, and a file listing another profile's tab ids applied them. Fix: `sync()` re-homes an entry whose item's profile
  changed (both files marked dirty), `finishLoad` skips ids of items that belong to another profile. Also the automatic
  mode keyed its loops by `ObjectIdentifier` of the handle (an address a later handle can reuse: the new tab would be
  unwatched); loops now hold the handle weakly and compare identity. Tests:
  `testQAForeignProfileEntriesAndMovedTabsKeepTheirTitlesInTheRightFile`, `testQAAutomaticLoopsFollowSwitchesAndHandles`.
- Known, outside this stream's paths: `displayTitle` (the short title) also reaches the print job name
  (`PageOutputCommands.printPage`), a capture's saved title (`CaptureCommands.deliver`), a clip's title on an Easel and the
  window title; none writes it to history or the sidebar item. A title that returns exactly to its saved source shows the
  short title again unless a workspace change ran in between (sync forgets it); both are harmless.

### Tidy Downloads

- #836 — Stored extension handling: the model's "Kyoto temple photos.jpg" became "photosjpg" because the name was cleaned
  (dots removed) before its extension was cut. Fix: strip the original extension from the raw answer first. Test:
  `testTidyDownloadsModelNamesLongTitlesAndItsAnswerIsValidated`.
- #837 — A too-long real title fell through to address words and named a photo "Tidy" (the path's only word). Fix: a
  too-long title goes to the model, an address name needs ≥ 2 tokens. Tests: `…ModelNames…`, `…RulesOnlyWhenPowerIsRestricted…`.
- #838 — The rename must be proven against the file that finished, not only the path: size + modification date + inode are
  recorded at finish and compared right before `renamex_np(RENAME_EXCL)`; moved, deleted and appended files, Open / Show in
  Finder, and a row removed from the list all skip. Test: `testTidyDownloadsSkipsAFileThatMovedChangedOrWasOpenedBeforeTheRenameLands`.
- #839 — Name length was counted in characters (80), not bytes: 80 four-byte characters plus an extension passed 255 bytes, and
  `sanitizedFilename` then cut from the end, taking the extension (a file could lose ".exe" / ".pdf"). Fix: `DownloadNaming.filename`
  shortens the base by bytes and keeps the extension exactly; the tidier refuses a name still over 243 bytes. Test:
  `testTidyNamesKeepTheTrueExtensionAndFitTheFilesystem`.
- #840 — A burst of downloads needing the model queued one model job each without limit (deadlines then expired in the queue).
  Fix: `maxPendingModelJobs` = 8, the rest end `modelBusy`. Test: `testTidyDownloadsBurstKeepsModelJobsBoundedAndDoesNotRetroTidyOlderDownloads`.
- #841 — Races and swaps hold (no bug): simultaneous finishes and a running namesake give distinct names, a symlink / directory /
  hard link swapped in is never followed or renamed over, Keep Original never clobbers a Finder-renamed file. Tests:
  `…TwoFinishingTogether…`, `…NeverFollowsASymlink…`, `testKeepOriginalNameDoesNotClobber…`, `…CancelledDownloadIsNeverRenamed`, `…NFDTitle…`.

### Command Bar answers

- #842 — History answers were empty when the question matched an open tab: the open tab's own History row scored 1.0 and the
  History index's "within 0.12 of the best" cut dropped every other page, then the tab's row was deduped away. Fix:
  `HistoryVectorIndex.searchScored` (no cut); the engine drops open-tab URLs first and applies the window itself. Test:
  `testSwitchesAndIncognito`.
- #843 — A plain History row shown by the bar hid the time-limited answer for the same page ("recipe 3 days ago" listed
  every recipe by meaning, so the answer was deduped away). Fix: a quiet answer replaces a plain History row of its page;
  only a tab / pinned / favorite row beats it. Test: `testHistoryAnswersWithTimePhrases`, `testAnswersAreNotDuplicated`.
- #844 — A 150 ms budget starved the first pass on a loaded machine (first embedding of the tab list). Vectors are written
  to the cache from the scoring task itself, so a pass that missed the budget still fills it for the next key; tests raise the
  budget except in the budget test.
- #845 — The fake embedder stems a trailing "s" before the synonym lookup ("tickets" → "ticket"), so a synonym table keyed by
  the plural silently misses. Key tables by the stem.
- #846 — An asleep test tab shows its host as title unless `tab.state.title` is set (the sidebar reads the handle's state, not
  `SidebarItem.title`).
- #847 — Answers are cleared on every keystroke (not kept for a prefix like History rows): an answer belongs to the exact text.

- #857 — QA of the Command Bar answers: (1) typing with AI off built the History index (the meaning provider touched the lazy
  `historyIndex` for every query) and started an answer task per key; both now check the switches first. (2) "2 days ago"
  stepped back 172,800 s: across a daylight-saving change that is the wrong day. (3) A time-limited question read the
  frecency top 20 of the text matches, so yesterday's low-ranked page was missing in a long History; windowed questions now
  read the newest 5,000 rows and filter. (4) `https://x.com/a?` was a question and could lead above the address row. (5)
  Answer scoring ran on after its keystroke was superseded (a detached task is not cancelled by its parent). (6) Raw titles
  (newline, bidi override, 5,000 characters) went into rows. Tests: `AIExtrasE2ETests+QA.swift`.

### Peek summary

- #848 — A second overlay above the Peek had its own backdrop, anchor and Esc path (`peekOverlay`) beside the Peek's:
  three places had to agree on who closes first and what survives a Peek replace. Fix: the Peek card owns the panel
  (`showSummary` / `hideSummary`); one `dismissSummaryCard()` branch; Esc asks `isSummaryInPeek` first. Test:
  `testSummaryInsideThePeekCard` (Esc closes panel, Peek stays).
- #849 — A panel that grows with the bullets would resize the Peek's web view on every streamed line. Fix: fixed
  200 pt band, one pane resize at open and one at close; content clipped. Test: same, page request count unchanged.
- #850 — A cancelled-count check right after pressing races the request: before the model request starts there is
  nothing to cancel (page text is still being read). Wait for the request first, then navigate. Test: same.
- #851 — Expand to Tab: the session's tab no longer matches `tabForAI` when the Peek is cleared, so
  `validatePageAI` (via `updatePageMenu`) cancels the summary; decided not to carry it into the tab.

### AIQueue deadlines

- #852 — A queued job's deadline was only checked at dequeue: the only timer belonged to the RUNNING job, so a job
  with a 0.3 s deadline behind a 1.5 s job failed after 1.5 s (a 30 s job: after 30 s). Fix: one timer for the
  earliest pending deadline that removes and fails due jobs. Test: `testQueuedRequestsTimeOutAtTheirDeadline` (first
  two scenarios: timing 0.3 / 0.25 and 0.6 s, deadline order, deadline-less job still runs).
- #853 — A preempted job must keep its original deadline when requeued (the deadline lives on the `Job`, `insert`
  re-adds it, `startNextIfIdle` re-arms the timer). Test: low job (0.6 s deadline) preempted by a 1.2 s high job
  times out at ~0.6 s and never restarts.
- #854 — A running job at its deadline: execute's task-group race cancels the engine call; the fake counts the
  cancellation and the stream stops delivering. The timer hook `hasDeadlineTimer` proves nothing lingers after every
  scenario. Test: fourth scenario (10-step 5 s stream, 0.8 s deadline).

### Review / QA

- #858 — Peek-summary QA found no product bug; two test traps: compare a request's text with words unique to each page
  ("Harbour Light" is inside "Harbour Lighthouse"), and the fake's cancel counter only moves once the model request
  exists, so wait for the request before Back / Expand and then for the cancel. Tests: the three `testPeekSummary…` methods.
- #859 — Tidy Tab Titles with the real model: batches of 20 made the model drop only the site name (20 of 30 answers over 40 characters, rejected by the check); batches of 10 and a task line that says "at most 40 characters: keep only the main phrase and cut the rest" raised accepted answers from 33 % to 87 %. Cause: long batches and a limit stated only once; fix: `maxTabsPerCall` 10 + `TabTitlePrompt.trusted`; test: opt-in `testRealTidyTitlesAnswerAcceptance`, fake `testBatchesOfTwentyAndExclusions` now expects 10 x 4 + 5.
