# M7 — Full E2E Suite & Adversarial Hardening

M7 adds `Aere BrowserE2ETests/Suite/`: cross-feature tests (Tier 3), real-world journeys (Tier 4) and adversarial tests (Tier 5). It also fixes every bug they found. The tests run in the same non-intrusive TEST_HOST target as the `Smoke/` classes (folder-synced, so the shared scheme picks them up with no project edits). They use the same fixture server and the same rule: never `Aere BrowserUITests`.

The spec IDs come from the original plan's test list. That list was used as a checklist, not transcribed. Specs already covered by a smoke test, or impossible to run without taking over the desktop, were skipped and are listed below.

---

## 1. Layout

| File | Tier | What it covers |
|---|---|---|
| `Suite/CrossFeatureProfilesE2ETests.swift` | 3 | Features × profiles: blocking switch, extensions, Boosts, Peek cookies, incognito downloads, OAuth popup, ATC + extensions |
| `Suite/CrossFeatureLayoutE2ETests.swift` | 3 | Little Arc → split, per-pane zoom, Reduce Motion, Peek over split, hidden split hibernation, sidebar collapse, inspector on focused pane |
| `Suite/CrossFeatureContentE2ETests.swift` | 3 | ATC × Little Arc, media vs hibernation, Command Bar across Spaces + archive, Boosts × blocking × Reader, Easel clips, mini-player across Spaces, relaunch |
| `Suite/ScenarioWorkflowsE2ETests.swift` | 4 | T4-01 … T4-06 |
| `Suite/ScenarioPowerUserE2ETests.swift` | 4 | T4-07 … T4-12 |
| `Suite/AdversarialDownloadsE2ETests.swift` | 5 | Hostile `Content-Disposition` names, same-name races |
| `Suite/AdversarialInputE2ETests.swift` | 5 | FTS5 syntax in history search, typed `javascript:`, huge/whitespace addresses, credentials + IDN homographs in the pill, page → `file:`/`data:`, external intake |
| `Suite/AdversarialPagesE2ETests.swift` | 5 | Popup floods, alert loops, huge dialogs, redirect/reload loops, huge/deceptive titles, never-ending loads, crash loops |
| `Suite/AdversarialPersistenceE2ETests.swift` | 5 | Corrupt `aere.sqlite`, a newer schema, a read-only store folder |
| `Suite/AdversarialLimitsE2ETests.swift` | 5 | 1 MB Boosts, 10 000 ATC rules, backtracking regexes, hostile/bomb extension archives |
| `Suite/AdversarialRapidFireE2ETests.swift` | 5 | 100 rounds of Space/tab/split/Peek switching, closing a tab under its transient surfaces, deleting a busy profile |
| `Suite/MemoryBatteryE2ETests.swift` | 5 | 30 tabs → hibernation releases web views and WebContent processes; the loading mark stops ticking when idle |

New harness files:
- `Harness/CrossFeatureSupport.swift`: second profile/Space setup, cookie readers.
- `Harness/ExtensionTestSupport.swift`: writes MV3 test extensions, opens popups, and provides `saveComposedSnapshot(window:_:)`, which composes `takeSnapshot` images of web views into the window capture (lesson #63).
- `Harness/ZipFixtureWriter.swift`: builds hostile zips (traversal names, symlinks, bombs, lying sizes) byte by byte.

`openTabAndWait` now also waits for a non-empty title (lesson #70).

---

## 2. Tier 3 coverage (22 of 26)

| Spec | Test |
|---|---|
| T3-01 | `CrossFeatureProfilesE2ETests.testContentBlockingSiteSwitchStaysOnItsProfile` |
| T3-02 | `…testExtensionInstalledInWorkRunsOnlyThere` |
| T3-03 | `…testBoostsAreScopedToTheirProfile` |
| T3-05 | `…testPeekCarriesTheSpaceProfileCookies` |
| T3-06 | `CrossFeatureContentE2ETests.testATCMatchedLinksSkipLittleArcAndUnmatchedOnesUseIt` |
| T3-07 | `CrossFeatureLayoutE2ETests.testLittleArcPromotionThenSplitKeepsTypedInput` |
| T3-08 | `CrossFeatureContentE2ETests.testHibernationSparesTheTabPlayingVideo` |
| T3-09 | `…testCommandBarSwitchesSpacesAndResurrectsArchivedPages` |
| T3-10 | `…testBoostRunsOnABlockedPageAndBlockingHolds` |
| T3-12 | `CrossFeatureLayoutE2ETests.testZoomInOnePaneLeavesTheOtherAlone` |
| T3-13 | `CrossFeatureProfilesE2ETests.testIncognitoDownloadIsListedOnlyThereAndPurgedOnClose` |
| T3-14 | `CrossFeatureContentE2ETests.testReaderOnABoostedArticleKeepsTheBoost` |
| T3-15 | `…testClipToEaselKeepsTheLiveTabAndItsInput` |
| T3-16 | `CrossFeatureProfilesE2ETests.testOAuthPopupStaysOnItsProfile` |
| T3-17 | `CrossFeatureLayoutE2ETests.testReduceMotionKeepsChromeStillAcrossSpaceSwitchAndLoading` |
| T3-18 | `…testPeekAboveSplitEscRestoresAndExpandAddsATab` |
| T3-19 | `…testBackgroundSplitHibernatesAndRestoresBothPanes` |
| T3-22 | `CrossFeatureProfilesE2ETests.testATCRoutedLinkGetsTheTargetProfilesExtension` |
| T3-23 | `CrossFeatureContentE2ETests.testMiniPlayerControlsAnotherSpacesMedia` |
| T3-24 | `…testBoostATCRuleAndEaselSurviveRelaunch` |
| T3-25 | `CrossFeatureLayoutE2ETests.testSidebarCollapseWidensSplitAndKeepsMiniPlayer` |
| T3-26 | `…testInspectorTargetsTheFocusedBoostedPane` |

**Skipped:**
- **T3-04 (Spaces × Split View) and T3-11 (find in the focused split pane):** already covered by `SplitViewSmokeE2ETests` (a Space switch keeps the split live, and ⌘F targets the focused pane).
- **T3-20 (`webkit-extension://` options page, then Back):** not implemented. Loading an extension's options page as a top-level tab needs the extension's own `webViewConfiguration`, swapped on navigation. M6 doesn't do that, so the spec would only test a gap.
- **T3-21 (mic capture × hibernation guard):** a real `getUserMedia` grant needs a TCC camera/microphone decision on the host. The guard's logic (skip tabs with capture state) is unit-reachable but not driven end to end.

## 3. Tier 4 coverage (12 of 12)

| Spec | Test |
|---|---|
| T4-01 | `ScenarioWorkflowsE2ETests.testMultiProfileResearchDay` |
| T4-02 | `…testOAuthSignInPeekTriageAndPromoteToSplit` |
| T4-03 | `…testAdHeavySiteTamingPipeline` |
| T4-04 | `…testExternalLinkThroughATCLittleArcPromotionAndDownload` |
| T4-05 | `…testLectureVideoNotesSplitMiniPlayerAndHibernation` |
| T4-06 | `…testZipExtensionWorkflowAcrossProfiles` |
| T4-07 | `ScenarioPowerUserE2ETests.testKeyboardOnlyPowerUserSession` |
| T4-08 | `…testIncognitoSessionAndProfileCleanup` (the microphone prompt is answered "Deny" through the prompt card; no real TCC grant) |
| T4-09 | `…testThreePaneWorkspaceWithLiveBoostInspectorAndFind` |
| T4-10 | `…testTabOverloadRecovery` |
| T4-11 | `…testDesignThemeAndAccessibilityJourney` |
| T4-12 | `…testMultiDayPersistenceAndCrashRecovery` |

---

## 4. Hardening: what changed

Each row: hostile input → what happened before M7 → what happens now. All of them have a regression test in `Suite/`.

| Area | Before | Now |
|---|---|---|
| Download names (`Content-Disposition`) | `../`, `/`, `\`, `:` and control/bidi characters went into the file name; two simultaneous downloads of the same name both picked `name.ext` | `DownloadCenter.sanitizedFilename`: separators become `-`. Control characters, line separators and bidi overrides (`invoice\u{202E}fdp.exe`) are dropped. Leading/trailing dots and spaces are dropped (no hidden files, no `.`/`..`). Empty becomes `download`. Names are capped at 255 UTF-8 bytes, keeping a short extension. `uniqueDestination` also reserves in-flight paths and checks the result is a direct child of the downloads folder (lesson #61) |
| Typed `javascript:` | Ran in the current page's origin (self-XSS by paste) | `AddressResolver` returns nil, so the text is searched, like Safari |
| Address pill | Showed decoded Unicode hosts (`аpple.com` with Cyrillic а) and `user:pass@` | Shows `URLComponents.encodedHost` (punycode, `xn--pple-43d.com`), never credentials (also not in accessibility values); host-less URLs show a 64-character excerpt (lesson #62) |
| Page → `file:`/`data:` | A link, script, redirect or popup could take the top frame to a local file or a `data:` document | Refused unless the user typed it, it is back/forward in that tab, or a file page moves to another file; refusals are counted on the tab |
| External URL intake | Any scheme was handed to the router | Only `http`/`https` with a host, ≤ 2 MB; everything else is dropped and recorded in `refusedExternalURLs`. (2026-12-11, #1710) Exception: an existing regular, readable local file with a web document extension (`html`, `htm`, `shtml`, `xhtml`, `xht`, `webarchive`, `svg`) opens as a tab in the front window (Finder's Open With) |
| Popup floods | One user gesture could open hundreds of tabs | At most 4 popups per 2 s per tab (`WebKitTab.maxPopupBurst`); WebKit already blocks popups without a gesture |
| Alert loops | `while (true) alert()` trapped the tab's prompt card forever | From the 2nd dialog on a page the card offers **Block Dialogs** (`aere.jsDialogBlockButton`); later dialogs are answered at once until the page changes. Messages are capped at 2 000 characters |
| Titles | 100 KB titles, newlines and bidi overrides went to the sidebar, window title, history and FTS index | `PageText.singleLine`: one line, no bidi controls, ≤ 300 characters, linear time (lesson #64) |
| Crash loops | Not covered by a test | A crashed page shows the crash card and never reloads by itself (asserted) |
| Corrupt database | The open error was only logged: the session silently ran with nothing saved, and the damaged file stayed in the way of every later launch | `AereStore.openRecovering` renames the database and its `-wal`/`-shm` files to `aere.sqlite.corrupt-<timestamp>` (never deleted), starts fresh, and the first window shows `aere.storeIssueCard` (lesson #67) |
| Newer schema | Opened as if it were this build's schema (WAL switched on, the snapshot read and written with this build's queries) | The file is left untouched (no WAL switch, no migration); the session runs without saving and says so |
| Read-only store folder | Silently ran unsaved (logged only) | Launches without saving and says so |
| Extension archives | `ditto -x -k`: no size limit, so a 100 KB zip bomb unpacked to 100 MB before the manifest was read | `SafeZip`: stored/deflate only, relative names with no `..`/`/`/`\`/NUL, no symlinks, ≤ 5 000 entries, ≤ 64 MB per entry, ≤ 128 MB total, sizes enforced while inflating, CRC-32 checked, all before anything is written (lesson #66) |
| ATC regexes | `(a+)+` could hang link routing; 10 000 rules recompiled on every link and built 10 000 rows | Patterns ≤ 512 characters; nested quantifiers are refused with an explanation; regexes see at most 2 048 characters of the URL; compiled patterns are cached; the card scrolls and builds at most 200 rows (lesson #68) |
| Hibernated tabs | Woke at the top of the page | The scroll offset is saved at hibernation and reapplied after load if WebKit reset it, only while the page is still at the top (lesson #69) |
| Command Bar | Only tabs of the current Space | Tabs of other Spaces come after the current Space's; choosing one switches Space |
| Incognito downloads | Listed in every window and kept after the incognito window closed | Listed only in their incognito window; closing it drops the entries (running ones are cancelled, finished files stay on disk) |
| Deleting a profile | Its Peek/Little Arc tabs, Easel records and canvases, and overlays in windows on its Spaces were left behind | All closed or removed with the profile |
| Extension popups | Fixed 360×260 card; content wrapped narrowly; snapshots came out blank | The card sizes itself from the popup's `intrinsicContentSize`, clamped to 120×40 … 800×600 (lesson #65); the blank snapshot was a capture problem, not rendering (lesson #63) |
| Extension toolbar | A generic puzzle glyph | The extension's action icon, else its manifest icon; the puzzle only without one |

### History search and FTS5 syntax
`AdversarialInputE2ETests.testHistorySearchTreatsFTSSyntaxAsPlainText` types `"`, `*`, `AND`, `NEAR(`, `-`, `:`, unbalanced quotes, emoji and a 10 000-character query into the Command Bar. The M4 query builder already quoted every token, so nothing threw. M7 locks that in with a test; no code change was needed.

---

## 5. Measured numbers

`MemoryBatteryE2ETests.testThirtyTabsHibernateAndReleaseTheirWebViewsAndProcesses` prints `M7-METRIC` lines. The numbers below come from the gate run on the development Mac. They depend on the machine; only the releases are asserted.

| Measurement | Value |
|---|---|
| 30 loaded tabs: live web views / WebContent processes | 30 / 30 |
| … their WebContent footprint (phys_footprint, summed) | 373.4 MB |
| After a hibernation sweep: live web views / processes | 1 / 1 (the selected tab); the other 29 processes exited within 10 s |
| … WebContent footprint | 21.3 MB |
| App process footprint before / after | 316.6 MB / 317.1 MB (the shell itself doesn't shrink; the savings are in WebContent) |
| 10 000 ATC rules: launch load / route a miss / route the last rule / open the card | 0.034 s / 0.0096 s / 0.0087 s / 0.124 s (200 rows built) |
| 1 MB Boost: save / apply on load | < 0.001 s / 0.140 s |
| Popup flood from one gesture | 4 opened, 16 refused |
| Redirect loop | stopped by WebKit after 21 requests |
| 100 rapid Space/tab/split/Peek rounds | 0.537 s |
| Zip with lying sizes (17 712 B) | refused in 0.001 s |
| Accessibility audit (T4-11) | 51 controls checked, 0 problems |

The whole suite (126 tests: 61 smoke + 65 suite) runs in about 120 s.

`testLoadingMarkStopsTickingWhenLoadingEnds` asserts that the address pill's loading mark has a display link only while a page loads.

---

## 6. Remaining gaps

- **Skipped specs:** T3-20 (extension options page as a tab) and T3-21 (real microphone capture × hibernation), and the 150k-rule blocker sharding test (M6).
- **Real TCC grants** (camera, microphone, location) are never exercised: they would need host prompts.
- **The popup cap is per tab and time-based.** A page that opens one popup every 600 ms is not stopped; WebKit's gesture requirement is the main defence.
- **The nested-quantifier check is conservative.** It refuses some harmless patterns, such as `(ab+)+c` with an anchor that would bound it. The error says why.
- **The punycode pill applies to every IDN,** including legitimate non-Latin domains. That is a deliberate trade-off (no confusable-script heuristics).
