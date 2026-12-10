# Overnight perf + dead code round (2026-12-08): feature folders

Area "features": Extensions, Onboarding, AI, AIExtras, TidyTabs, LinkPreview, HistoryIndex, Translation, Addresses,
Passwords, Notifications, LiveFolders, AirTraffic, Boosts, Updates. Owner's rules: no behaviour, look, timing, default,
id, key, schema or stored-format change; every past lesson keeps holding; every performance change has a measured
before / after number; size counts app code only. Lessons #1040–#1059.

## Runtime stream (launch-time and per-page costs)

Measured first (probes in `PerfAndDeadCodeE2ETests+Features.swift`, Debug test host, `PERF-FEATURES` lines, medians of
repeats), changed only where a number showed a cost. The folders were already close to zero, so most rows below are
"measured, left alone".

| What | Measurement | Result |
|---|---|---|
| Script injected into every main frame ("aere" world) | 40,283 bytes (passwords 6,559, addresses 16,388, translation 9,274 after `compact`); parse + run 200 times in the page's aere world: median 0.145 ms per run (0.06 to 0.195) | Left alone: every part installs listeners only (no DOM walk, no observer, no timer before a focus / submit / translate request), JavaScriptCore parses function bodies lazily, 0.15 ms is under 1 % of a page load |
| Page-world notification shim (every frame) | 8,201 bytes; exits first on insecure pages, sandboxed documents, cross-origin frames | Left alone |
| Extension store script (every non-incognito main frame) | 6,616 bytes, 4.0 us to build per web view; it ends on its first host check on any other site | Left alone (a store host reached by a later navigation needs the script already in the web view) |
| Notification shim source per new web view | `source(bake:)` 104.1 us: two `replacingOccurrences` over the 8 KB template | Cut the template once (`__HANDLER__` filled in, split at `__BAKED__`): **1.8 us** per web view; output byte for byte what the old code produced (probe compares it with the `nil` script) |
| Language sample after a page load (`__aereTranslate.sample`) | 0.100 ms on a 4,000 paragraph page (stops at 4 KB), 0.900 ms when the page has no letters (walks everything) | Left alone |
| Language recognition after a page load (off the main actor, utility) | 1.62 ms (English 4 KB) / 1.73 ms (German 4 KB) per call in Debug; standalone `-O` check: 1.51 ms, of which NLLanguageRecognizer 1.18 ms and the word filter 0.28 ms | Left alone: the recogniser needs the whole sample for the same answer; only the 0.28 ms filter could shrink and it would have to match `Character.isNumber` / `isWhitespace` exactly |
| Zero extensions installed | `syncTabs(of:)` (runs on every sidebar / selection change) 0.66 us per call; opening and selecting tabs sends no extension event | Already cheap: it returns on the first guard when the controller has no contexts |
| Launch objects of the managers | Passwords, Addresses, Translation, Notifications, LiveFolders, AirTraffic, Boosts, Updates, HistoryIndex, LinkPreview: no timer or run-loop source is created before use (only the Notifications settings observer, one closure); LinkPreview timers exist only while a hover is pending; the history index is `lazy` and the AI service is lazy (guards in `PerfAndDeadCodeE2ETests`) | Nothing to make lazy |
| Dead code | Scan of every func / var / let / case / type in the runtime folders and `ExtensionManager` / `ExtensionRegistry` against `Aere Browser/`, `Aere BrowserE2ETests/` and `Aere BrowserUITests/`: the only names with one reference are WebKit delegate methods (`windowType`, `windowState`, `screenFrame`, `indexInWindow`, `isLoadingComplete`, `loadURL`) and a libc constant | Nothing removed |

Files changed: `Aere Browser/Features/Notifications/NotificationPageScript.swift` (+11 / -2 lines).

Size pass (runtime stream's own files): `Extensions/ExtensionManager.swift` 1,887 -> 1,867 lines. `load` and `loadPrivate` shared
one 30-line body, now `startLoading(_:in:isPrivate:)` with the same checks in the same places; 13 identical
`NSError(domain: "Aere", …)` constructions became `extensionError(code, message)`; the two "Unable to open window." failure
paths in `openNewWindow` are one guard; the shim / native-host bridge teardown pair is `tearDownBridges(of:)`. The Passwords /
Addresses row views, the page scripts (the password / address parts already reuse the `AerePageScript` prelude) and the other
folders were read and left alone: their remaining repetition is per-feature layout or security checks where a merge would
need test edits or risk the guard order. Script bytes unchanged (40,283).

## Size stream (dead code, duplication, over-long implementations)

Lines of app code (`cat <folder>/*.swift | wc -l`), base cf8d5e4 -> now:

| Folder | Before | After | Change |
|---|---|---|---|
| Extensions (without ExtensionManager / ExtensionRegistry, runtime stream's) | 6960 (all) | 6938 (all) | -22 |
| Onboarding | 5575 | 5546 | -29 |
| AI | 4387 | 4384 | -3 |
| AIExtras | 2061 | 1964 | -97 |
| TidyTabs | 2141 | 2161 | +20 (new `UndoToastView.swift`, shared with AIExtras; the two together -77) |

Grep proof: every `func / var / let / case / type` declared in the five folders was counted across "Aere Browser/",
"Aere BrowserE2ETests/" and "Aere BrowserUITests/". Only two declarations were referenced nowhere (`recordedNotifications`
in ExtensionShimBridge, `validatedManifest` in ExtensionPackage) and both went; the others with one app use were
delegate methods, `@objc` actions or test hooks (kept). Symbols used only by tests were kept (`activePortSessionCount`,
`isFadeScheduled`, `iconSource`, `hasDeadlineTimer`, ...).

What was merged: the Tidy Tabs and Tidy Tab Titles undo toasts were two copies of ~95 lines (`UndoToastView` base, the
subclasses keep their ids, labels, card seeds); the onboarding Space-colour swatch and browser tile shared 30 lines of
button plumbing (`OnboardingChoiceButton`); the Summary and Ask cards each had `height(of:width:)` (`fittedHeight`); two
`sanitizedRelativePath` forwarding wrappers in Extensions went (callers use `ExtensionManifestNormalizer` directly).

Not done (left on purpose): the TidyStrategy cases and planners other than `.auto` (tests choose them and the real-model
quality tests sweep them); the Fake* responders (the XCTest host runs them); everything in CRXVerifier, SafeZip,
NativeMessagingHostBridge, ExtensionStoreSupport, AIPolicy and the importer path checks.

Round 2: `presentAINotice` (one presenter for the two Tidy commands' AI-unavailable notice) and `rowLabel` in the Settings
pane (11 identical label constructions). The large Extensions files (ShimBridge, NativeMessagingHostBridge, Cards,
Normalizer) were read and are already direct; rewriting security-adjacent switches for line count was judged not worth
the regression risk.

Onboarding at launch: measured by reading the launch path (`AereAppController.wantsOnboarding`). With onboarding not
shown, 0 onboarding controllers, 0 importer objects, 0 timers and 0 observers are created: the importer types are
`nonisolated` statics used only from the Import scene / Command Bar, `OnboardingWindowController` is built only in
`presentOnboarding`, and the only launch cost is one `AereSettings` defaults read. Nothing changed.

## Lessons (#1040–#1059)

### Runtime stream lessons (#1040–#1049)

- **#1040** A page's injected scripts cost almost nothing at document start: the 40 KB "aere" script parses and runs in
  0.145 ms because every feature part only registers listeners and defers its work to the first event. Measure by running
  the script 200 times in one timed loop (`performance.now()` is too coarse for one run), not by timing a single run.
- **#1041** The per-web-view cost that was visible was string work in native code: `NotificationPageScript.source(bake:)` searched
  and copied its 8 KB template twice per web view (104 us). Split a template at its placeholders once and join the pieces.
- **#1042** Per page load the one real recurring cost in these folders is NLLanguageRecognizer on a 4,000 character sample
  (about 1.2 to 1.6 ms off the main actor); it cannot be skipped for pages declaring the user's own language without
  changing when a wrong `lang` is overridden (#147).
- **#1043** (runtime QA) Removing an extension while its load is in flight deletes its folder under the loader, so
  `WKWebExtension(resourceBaseURL:)` throws and the catch used to set `lastError` ("<name>: An unknown error has occurred.")
  for a package that no longer exists (normal and private load paths alike, on the base too). The shared loader's catch now
  returns when the record is gone. Test: `testFeaturesQAExtensionRapidSwitchesLoadOnceAndRemovalTearsDown`.

### Size stream lessons (#1050–#1059)

- **#1050** A dead-code scan by name count is cheap but mostly finds nothing in code that was already pruned (M17, 2026-12-06): two dead symbols in 24,000 lines. The bigger wins are copies of whole small views (the two undo toasts), found by hashing 6-line windows across the folders. Test-only hooks (one app use, many test uses) are not dead.

- **#1051** `PerfAndDeadCodeE2ETests+Features.swift` pins the merged views to the base (cf8d5e4): undo toasts (frame formula, ids, role / label / value, label font, button and label layout, Light / Dark pixels equal to a replica of the base `draw`, fade timer cancelled on removal / Undo, one `onUndo` per press), `presentAINotice` placement + fallback page notice, onboarding swatch / tile ids, sizes, tooltips, key handling and drawing states, Settings row-label font / colour, `fittedHeight` vs the base two-liner for long / empty / huge / degenerate input, Ask card `heightLimit`, and side-panel path sanitizing (sanitizer table + `parsedManifest`). No product bug found in the size stream. A toast's `present` called twice on one view does not cancel the first timer (same as the base; the controllers always make a new view).
- **#1052** `testShimsNative_NativeMessagingHardeningMaliciousFramingAndNoZombies` flakes on the base too (0/3 pass on cf8d5e4, 1/3 on this branch under load): the test's `connectNative` port is only referenced inside a Promise executor, so JavaScriptCore can collect it; WebKit then calls the port's `disconnectHandler` (error nil) before the host's truncated-frame error is read, and the page never sees `onDisconnect`. Keeping the port reachable (`globalThis.__keep = ...`) passed 5/5. The bridge is correct; the fix is a one-line test change (requested from the Lead).

## Proposals for the owner (not done: would change a default or behaviour)

1. Inject the extension-store script (6.6 KB, plus its own "aere-extension-store" content world) only when a tab
   navigates to a Chrome Web Store / AMO host, instead of into every non-incognito main frame. Changes when the script is
   present; needs WebKitTab / WebContentServices.
2. Skip translation's DOM text sample when the page declares a valid `lang` that differs from both the preferred and the
   target language (native code ignores the text then): a few tenths of a ms, foreign pages only.
3. A scalar word filter in `TranslationLanguage.recognise` (about -0.28 ms per page load), only if it matches
   `Character.isNumber` / `isWhitespace` exactly.
4. Cache the Keychain login list per login-field focus (one `SecItemCopyMatching` per focus today); risk if the keychain
   changes outside the app.
5. The `TidyStrategy` planners other than `.auto` are production-dead but used by tests and the real-model quality
   sweeps; removing them needs test edits.
6. Move `OnboardingDemoRecorder.swift` (381 lines, only used by the opt-in demo-video test) into the test Harness
   (approved; done by the Lead at merge).

## Dead code follow-up 2026-12-09 (paused)

App code under `Aere Browser/`: 9 files, +44 / −408 (net −364). No behaviour, default, id, settings key, schema or stored
format changed.

| What | Where | App lines | Notes |
|---|---|---|---|
| `TidyStrategy` cases `.auto` never selects: `partition`, `topics`, `vocabLists`, `refine`, `embed`, `vocabEmbed`; their planner paths (`topicsOf` / `groupByTopic`, `listAssignments`, `planVocabEmbed`, the complete-partition decode branch, `groupsOnly` / `mergeTask` switches, the redundant `embeddingFallback` flag), `assignThreshold`, tasks `tidyPartition` / `tidyMerge` / `tidyTopics` / `tidyLists`, their prompts and schemas, the fake's partition / topic answers | `Features/TidyTabs/TidyTabsPlanner.swift`, `TidyTabsModel.swift`, `FakeTidyResponder.swift` | −289 net | Kept: `.auto` and the three pipelines it resolves to (`embedRefine`; without embedding assets `vocab` when one call fits, else `groups` = batches + merge). Tests still pin `.groups` / `.vocab` / `.auto`. `TidyPlanValidator.decode(json:)` (complete-partition shape) moved to `Aere BrowserE2ETests/Harness/TidyTestSupport.swift` for the validation test; the partition scenario now runs the same checks on the groups task; `RealTidyTabsQualityE2ETests` defaults to `auto,groups,vocab` and lost `AERE_TIDY_AT`. Measurements of the removed strategies stay in `m16-tidy-tabs.md`. |
| `FilterListConverter.networkRule` / `isAcceptableSelector` / `Reason` (test-only) | `Engine/FilterLists.swift` → `Aere BrowserE2ETests/Harness/FilterListTestSupport.swift` | −57 | Moved unchanged. |
| `ExtensionRuntimeHook` protocol + `WebContentServices.extensionRuntime` | `Engine/WebKitTabEngine.swift`, `Features/WebContent/WebContentServices.swift`, `Features/Extensions/ExtensionManager.swift`, `BrowserShell/BrowserWindowController.swift` | −16 net | It was set once in `init` to `extensions` and never changed, so every `extensionRuntime?.x` became `extensions.x` (as #1016 did for content blocking). |
| `BrowserRootView.floatingSlideTimeFraction` (test hook no test read) | `BrowserShell/BrowserRootView.swift` | −2 | |

Scan for the rest (every `func / var / let / case / struct / enum / class / protocol / typealias` name declared under
`Aere Browser/`, counted as a whole word over app + test sources): 46 names appear only at their declaration; all but one
are AppKit / WebKit / `WKWebExtension*` delegate or protocol methods, overrides, or icon-generator geometry used by
`tools/make-aere-browser-icon.swift` (`ditherCell`, `linePath`, `squareBox`). Left on purpose:
`VideoOnlyStyleSheet.selectorScript` (`Features/Media/VideoOnlyPresentation.swift`, ~21 lines, referenced nowhere) because
the miniplayer is being reworked on another branch (`orch/miniplayer`); remove it there. Names used only by tests
(about 110, e.g. `stored*()` readers, `has*Clock`, counters) are test hooks and were kept. Assets: only `AccentColor`
(the global accent colour setting) and the two generated icon sets; nothing unused.

**Resume note (paused by the owner, 2026-12-09).** Done and committed on a work branch
(0e79dfe, 17d4bfc, b29c46c, 4bf946d, docs 161dde3): everything in the table above. Verified: `xcodebuild build-for-testing`
(all three targets, `-skipPackagePluginValidation`, `/tmp/aere-dd-deadcode`) succeeds. NOT yet run (the bench QUIET flag
was up): `tools/e2e.sh --slot 6` for `TidyTabsE2ETests`, `ContentBlockingE2ETests`, `ExtensionsE2ETests` (and
`SidebarCollapseE2ETests` for the removed hook). Left: run those, then a second scan for names referenced twice only
inside their own file; `selectorScript` belongs to the miniplayer branch; docs/development.md is updated at merge.
