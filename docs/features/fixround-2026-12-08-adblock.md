# Fix round 2026-12-08: ad blocker ("can't tell if it works")

Sections are written by their own stream: `## Stream engine-audit` (below) and `### Follow-up: a shard compiled again at launch (full suite, 2026-12-08)

- **Symptom:** the full suite on `main` (1fa019b) failed `testRealScaleLaunchWindowWithListsAlreadyOnDisk` with
  "Nothing is compiled again at launch" (1 ≠ 0); it had passed in every area run.
- **Not suite leakage:** the classes that run before it (AIExtras … Capture, then the whole ContentBlocking class) passed
  in suite order on slot 3; the test alone with `-test-iterations 15 -run-tests-until-failure` failed on iteration 6.
  The new assertion message showed: cached plan installed 1, rejected 0, plan `[5ac2…, 69db…]`, compiled `[69db…]` —
  the cached plan was right and active, but the conversion that follows produced a *different* second shard.
- **Cause (`Engine/FilterLists.swift` `plan()`):** SafariConverterLib emits the same domain-specific `css-display-none`
  rules in a different order from one conversion to the next (`testConvertingTheSameListsAgainGivesTheSameShards` on
  the old code: "same rules in another order true" on the cosmetic shard; blocking shards were stable). Shards are named
  by the hash of their text, so the fresh conversion's cosmetic shard didn't match the cached one and was compiled again
  and swapped in. Blocking at launch was never affected (the cached shards stay active until the new ones compile), but
  the real app could spend a shard compile (seconds of CPU, ~11–24 MB rewritten per shard with real lists) at random
  launches.
- **Fix:** `plan()` sorts the cosmetic rules before cutting shards (hiding rules don't override each other; exceptions
  live in the blocking shards, a per-site trailer is appended after them). `ContentBlocker.compiledFilterShardHashes`
  (diagnostics) and a richer assertion message in the launch-window test.
- **Proof:** `testConvertingTheSameListsAgainGivesTheSameShards` (new; 5 conversions of the 60k scale list and of the
  real-syntax lists must give identical shard hashes) failed on the old code at the first repeat; with the fix it and the
  launch-window test passed 15 of 15 iterations each (`tools/e2e.sh --slot 3 --wait -only-testing:…/testConvertingTheSameListsAgainGivesTheSameShards -only-testing:…/testRealScaleLaunchWindowWithListsAlreadyOnDisk -test-iterations 15 -run-tests-until-failure`).
- **#907** Anything named by the hash of generated text (compiled rule lists, caches) needs that text in a canonical
  order: a third-party converter's output order is not a contract (here it varied between runs in one process), and a
  cache that "usually matches" fails one launch in a few — run such tests with `-test-iterations` before trusting a pass.

## Stream real-and-visible`.

## Lists

On by default: uBlock filters, uBlock Quick Fixes (daily; the others weekly), EasyList, EasyPrivacy, Peter Lowe's List. Off by default:
AdGuard Base, Fanboy Annoyances. Up to 20 more https addresses of the person's own. The lists are on in the app and off under XCTest. SafariConverterLib converts
them in batches of 40,000 lines (#860); switching a site off compiles nothing again. Raw `#%#` JavaScript rules are always refused.

## Summary (area)

- **Blocking worked in the Release build, but nothing showed it.** The owner's install had all five default lists
  downloaded and four filter shards compiled. Network blocks, `##` hiding, ExtendedCss, scriptlets and
  `$removeparam` all took effect on real pages (fixture proof by what the server received; real-site numbers in
  "Real run" below: cnn 10, dailymail 12, weather.com 34, cnet 16 blocked requests, ad slots 13→0 / 2→0 / 27→9 / 3→0).
  Now the Content Blocking card shows the focused tab's blocked count and top blocked hosts
  (`BlockedContentCounter`, fed by WebKit's private `_webView:contentRuleListWithIdentifier:performedAction:forURL:`
  through the lead diff `adblock-request-visible-1b.diff`, which the lead lands on `main` with this area), plus
  filters / skipped / date per list and the compiled shard count.
- **Real breaks fixed:** the filter lists were off for the first ~2 s after every launch (every list was re-converted
  before any plan existed; restored tabs load in that window) → plan cache; most real uBO `+js()` lines were dropped
  (8-name catalog) → 7 more vetted scriptlets (kept in the page world: owner's decision 2026-12-08, the lead records
  the exception in docs/development.md); QA: the YouTube-style `json-prune-fetch-response` replacement lost
  `Response.url` / `type` / `redirected`, a reused XHR returned stale pruned text, ExtendedCss selectors weren't
  checked at injection, a damaged plan cache could become a plan, the count reset at navigation start instead of
  commit, two open cards silenced each other's updates.
- **Why the old tests passed:** under the XCTest host there are no default lists and lists default off, so every
  test passed tiny hand-made fixture lists and **waited for "lists active" before opening a tab** — the launch window
  was never exercised; the scriptlet tests used catalog names only, never real uBO lines; and nothing counted
  blocked loads, so "does it work on a real page" was never asked or answerable.
- **Area run (2026-12-08, rebased on 8a9b476, visible-1b applied locally):** `tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/ContentBlockingE2ETests"` → 47 passed, 0 failed, 0 data stores left.
- **Tests that fail on cce184a:** `testRealScaleLaunchWindowWithListsAlreadyOnDisk` (shown failing with
  `FilterListManager.swift` reverted), the three `testEngineAudit*` fix tests (failure messages in "QA (engine-audit)"),
  `testBlockedCountFollowsThePageOnScreenNotTheNavigation` (shown failing with the reset moved back), and the
  blocked-count tests (no counter on cce184a).
- **Not done (owner's decision 2026-12-08):** no address-pill badge; the card count is enough.
- **Still open:** the very first launch (no plan cache yet) still has the ~2 s window (EA-METRIC 2.09 s, Debug,
  60k lines); Back onto a page-cache page shows 0; YouTube in-video ads need scriptlets the catalog still lacks;
  Release timings and the new scriptlets on real YouTube untested.

## Stream engine-audit

Question: why could the owner not tell whether blocking works in the Release build, and why did the earlier tests pass?
Method: real WKWebView, real compiled WKContentRuleLists, real page loads from the fixture server, lists written in
EasyList / uBO syntax (never downloaded), proof by what the **server received**, not by what the page says.

### What works (kept as regression guards, honest result)

Every kind below blocked correctly on `cce184a` (tests passed on the old code) in: a new tab, a cross-site navigation
(127.0.0.1 -> localhost, process swap), cross-site back, reload, history back, the per-site switch off / on, a tab that
existed before the lists compiled (its next load), a script-opened popup, Peek, a second profile and incognito:
third-party `$script` / `$image` / `$subdocument` / `$xmlhttprequest`, `##.class`, `###id`, `##[attr^=]`, ExtendedCss
`#?#:has-text`, the uBO scriptlet `set-constant`, `$removeparam` on the typed address. Suspects 1, 3, 4 and 6 of the brief
are therefore **ruled out** with evidence: `WebContentServices.tab(_:willNavigateTo:)` (remove + re-add every rule list
and user script on each main-frame decision) is correct, including across process swaps; it costs 0.26 ms best / 0.45 ms
worst with 3 shards of 108k rules on a real open tab (`RP-METRIC per-navigation attach`).
Suspect 2 (web views made before the first plan never get scriptlet / ExtendedCss scripts) is true but harmless: the page
already loaded cannot take them, and the next main-frame decision rebuilds them (tested: "tab that existed before the lists
compiled, next load").

Tests: `ContentBlockingE2ETests+RealPath.swift` (2 tests), `+RealScale.swift` (3), `+RealScaleCache.swift` (1),
`+RealScriptlets.swift` (1).

### Root causes found

1. **Launch window (Release, every launch, FilterListManager.loadFromDisk).** On each launch the app re-converted every
   downloaded list text with SafariConverterLib (the owner's 4 lists: ~150k lines) before the plan existed, and only then
   compiled (WebKit finds the shards on disk by hash, fast). Until then only the 4-rule starter list was attached.
   Measured with a generated 60k-line list on the Debug build: lists active 2.19 s after launch (1.62 s of it conversion), and
   a tab opened at once got **every** ad request through: `RP-METRIC ... ad requests served 1/1/1/1` (script / image /
   iframe / XHR all reached the server). The Release conversion of the owner's real lists is longer than this sample.
   Restored tabs load in exactly that window, so the owner's first pages after every launch were unblocked.
   Why the tests missed it: every test waits for `waitForActiveLists` before opening a tab, and the lists were converted from a
   freshly downloaded text, never reloaded from disk with a tab already waiting.
   Fix (FilterListManager.swift, `PlanCache`): after a plan is built it writes `plan-cache.json` (shard hashes + the advanced
   rules: scriptlets, ExtendedCss, document exceptions, `$removeparam`), keyed by each active list's url, download time and
   size on disk plus a format number. On launch the cache is read first; a valid one installs a placeholder plan (shards are
   empty arrays, only hashes), `ContentBlocker.filterShard` finds the compiled shards in WebKit's rule store by hash
   (it throws on a miss instead of compiling nothing), and the full conversion still runs afterwards in the background (the
   update checker needs the outputs); when it finishes with the same rules the plan is swapped without a new version, so
   nothing compiles twice. If WebKit does not have the shards (store cleaned, format changed) `didCompile(error:)` flags the
   placeholder and the real conversion's plan is compiled normally (also when the conversion finished first).
   Result: lists active before the conversion finished (`activeBeforeConversion true`), `filterShardCompileCount == 0` at
   launch, and the tab opened at launch got `img blocked, script blocked, ad requests served 0/0/0/0`.
   Not fully zero: the first launch ever (no cache; lists still downloading), and a changed list (new download) still
   convert first. A lead-side gate for restored tabs is not needed for the cached case; if the owner wants the uncached
   cases covered too, a navigation gate in `WebKitTab` would be needed (not requested).
2. **Most uBO scriptlets were dropped** (`ScriptletCatalog`: 8 names). Measured on a hand-copied sample of 32 scriptlet
   lines in uBO syntax: 31 skipped as `unsupported-scriptlet`, 1 accepted. Dropped included the YouTube pair
   `json-prune-fetch-response` / `json-prune-xhr-response` and `trusted-replace-xhr-response`, `abort-on-property-write`
   (`aopw`), `abort-current-script` (`acs`), `no-setInterval-if` (`nosiif`), `no-fetch-if`, `no-xhr-if`,
   `prevent-addEventListener` (`aeld`), `prevent-window-open` (`nowoif`), `nowebrtc`, `noeval`, `set-cookie`,
   `trusted-set-cookie`, `replace-node-text` (`rmnt`), `remove-node-text`, `href-sanitizer`, `set-local-storage-item`,
   `adjust-setTimeout`, `prevent-fetch`, `prevent-xhr`, `abort-on-stack-trace`, `overlay-buster`, `spoof-css`.
   The owner's 7,743 skipped uBlock-filters lines are consistent with this (the full list was not read).
   Fix: seven more vetted scriptlets, same static JSON-args model: `abort-on-property-write`, `no-setInterval-if`,
   `no-fetch-if`, `prevent-addEventListener`, `prevent-window-open`, `json-prune-fetch-response`,
   `json-prune-xhr-response`, with uBO / AdGuard aliases; `abort-current-script` / `acs` map to the existing inline-only
   `abort-current-inline-script` (aborts less, never more). Still dropped (counted as `unsupported-scriptlet`):
   `no-xhr-if`, `trusted-replace-xhr-response`, `nowebrtc`, `noeval`, the cookie / storage setters, `replace-node-text`,
   `href-sanitizer`, `adjust-setTimeout`, `prevent-fetch` / `prevent-xhr`, `abort-on-stack-trace`, `overlay-buster`,
   `spoof-css`. These are a product decision (each is more page-world power); nothing else was widened.
   **2026-12-25:** `remove-node-text` (`rmnt`) and `trusted-replace-argument` added, both apps. Without them some 9,000 sites of
   uBO's lists kept their "please allow ads" wall (seen on Allrecipes and Daily Mail). The first only takes text away. The second
   puts another value in place of an argument, only from built-in lists, and never text where a function takes code as text.
   `replace-node-text` (`rpnt`) stays out: it writes text from a list into a page's scripts, which is code from a list.
   Lines in uBO's syntax are now written in AdGuard's by `ScriptletCatalog.adguardLine`, not by SafariConverterLib, which loses
   backslashes and drops rules with a quote inside an argument, and scriptlet lines may be 64 KB long (some name 2,500 sites).

### Converter buckets (hand-copied sample, 90 lines; `testRealSyntaxBuckets...`, `RP-BUCKET` lines)

| group | lines | result |
|---|---|---|
| network (`||host^`, `$third-party`, `$script,domain=`, `$important`, `$ping`, `$popup`, `$xhr,3p`, `$denyallow`, `@@`) | 13 | 11 network + 1 exception, 1 skipped |
| network WebKit cannot express (`$csp`, `$redirect`, `$redirect-rule`, `$replace`, `$header`, `$to`) | 6 | 0 kept, 6 skipped (`unsupported`) |
| plain cosmetic (`##`, domain-scoped, `###id`, attribute selectors, `#@#`) | 10 | 9 css-display-none + 1 exception line (no rule of its own) |
| ExtendedCss / CSS injection (`:has-text`, `:matches-css`, `:upward`, `:xpath`, `#$#`, `:style`) | 10 | 9 extendedCss + 1 css-display-none |
| scriptlets in the original catalog (names and uBO aliases) | 10 | 10 kept |
| other scriptlets (list above) | 32 | 1 kept, 31 skipped (before this stream); 8 of the 31 become kept now |
| raw `#%#` JS | 2 | 2 refused (`raw-js`, intended) |
| `$removeparam` (`utm_source`, regex, `$domain`, `@@`) | 5 | 5 kept |
| html filtering / empty `+js()` | 4 | 1 kept, 1 skipped |

Real-scale numbers (Debug build, generated lists): 130k-line list -> 108,427 rules in 3 shards, compile 3.25 s;
launch with the lists on disk: conversion 1.6 s for 60k lines (what the plan cache removes from the launch path).

### Verification

- Old code: `testRealScaleLaunchWindowWithListsAlreadyOnDisk` with `FilterListManager.swift` reverted to `cce184a` fails:
  `XCTAssertTrue failed - The compiled lists are active before the lists are converted again (plan cache)`; the measured
  old behaviour of the tab at launch was `img loaded, script loaded, ad requests served 1/1/1/1`.
- Old code, scriptlets: the bucket run shows the 31 dropped lines; `testRealScriptletsCommonOnRealListsRunOnARealPage`
  asserts all 8 lines are accepted (`plan.scriptlets.count == 8`), which the 8-name catalog cannot do. (Not run against
  the old catalog separately; the bucket output is the evidence.)
- New code: `tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/ContentBlockingE2ETests"`: see the final
  count in the report; the one failure of the first full run (`xhrjson`, a `responseType = 'json'` bug in my own
  `json-prune-xhr-response`) was fixed and re-run green.
- Lists active before conversion; stale cache falls back (`testRealScaleStalePlanCacheFallsBackToFullConversion`).

### Lessons

- **#890** A test that waits for "lists active" before opening its tab proves the steady state only. The window between launch
  and "lists active" is where restored tabs load; test it with the lists already on disk and a tab opened at once, and count
  what the **server** received.
- **#891** Re-converting downloaded filter text on every launch is a correctness cost, not only a CPU cost: until the plan
  exists the tab loads unblocked. Persist what compiling needs (shard hashes, which WebKit keeps compiled by identifier) and
  the small advanced rule sets, key them by list identity, and treat a missing compiled shard as "fall back", never as "no lists".
- **#892** A placeholder plan and the real conversion must be reconciled without a version bump (nothing compiles twice) and
  without losing the lists if the placeholder's compile fails after the real plan already replaced it.
- **#893** `compileContentRuleList` is not needed to reuse a shard: `contentRuleList(forIdentifier:)` returns the compiled list
  from disk; an empty rules array must therefore be a lookup-only call.
- **#894** Counting skipped filter lines by reason is how to see real coverage; 31 of 32 common uBO scriptlets were being
  dropped silently (the skipped count in the card said only "skipped").
- **#895** `json-prune-xhr-response` with `responseType = 'json'` cannot read `responseText` (it throws); prune the parsed
  `response` object instead.
- **#896** `git stash` is shared by every worktree of the repository: `git stash push` / `pop` in one worktree can pop another
  worker's stash. Copy files aside instead.

### QA (engine-audit)

11 tests in `ContentBlockingE2ETests+EngineAuditQA.swift` (`testEngineAudit*`); whole `ContentBlockingE2ETests` class on this
branch: 39 passed, 0 failed, 0 skipped, 0 data stores left (slot 3). The three BlockedCount tests live on `orch/adblock`.

Bugs found by reading, each confirmed by a test that fails on the 81428ca sources:

1. **`json-prune-fetch-response` lost the response's identity** (`ScriptletCatalog.swift`, the fetch wrapper). It returned a bare
   `new Response(body, init)`, so `url` was `""`, `redirected`/`type` were reset, a stale `content-length` stayed, and
   event-stream / binary / opaque responses were buffered whole. Fix: pass those through untouched, `defineProperties`
   `url` / `redirected` / `type` on the rebuilt response, drop `content-length` / `content-encoding`. Test:
   `testEngineAuditJsonPruneFetchAndXhrKeepTheResponseTheyReplace`. Failing before: `XCTAssertNil failed: "TypeError: "" cannot be
   parsed as a URL." - fetch part` (a page resolving `response.url` got ""). Note: the per-XHR cache bug (2) did not show as
   its own failure before the fix (the test stops reporting after the first failing part); it is covered by the same test and
   by reading (`open()` never cleared the cache, so a reused XHR returned the previous request's pruned body).
2. **`json-prune-xhr-response` kept its per-XHR cache across `open()`**: fix `cache.delete(this)` in the `open` wrapper.
3. **`ExtendedCssEngine.userScript` did not validate the selector** with `isSafeStyleContent` (only the style part). Fix: check
   both. Test `testEngineAuditInjectionTimeValidationRejectsWhatTheLiveConverterWouldNotProduce`. Failing before:
   `XCTAssertNil failed: "<WKUserScript: 0x...>" - selector url(...` (a selector with `url(` produced a user script).
4. **`FilterListManager.readPlanCache` trusted the cache file** (hashes became file names / `contentRuleList(forIdentifier:)`
   arguments, scriptlet names became injected code). Fix `isPlausible`: 1...512 hashes, each 1-64 lowercase hex, scriptlet names
   in `ScriptletCatalog.vettedNames`. Test `testEngineAuditDamagedOrEditedPlanCacheNeverBecomesAPlan` (14 damaged / edited
   variants, a stale `fetchedAt` / size, and a hostile and a truncated cache at launch). Failing before: `XCTAssertNil failed:
   "PlanCache(key: ..., hashes: ["../../../../etc/passwd"] ...` (a path-like hash was accepted).
5. **Placeholder plan reported `.ready` before its compile finished** (`rebuildPlan`, same-rules branch). Fix: remember the newest
   plan version `didCompile` reported (`compiledPlanVersion`); the branch is `.ready` only if it equals `planVersion`, else
   `.compiling` and `didCompile` makes it `.ready`. Invariant sampled for 1 s after a cached launch in
   `testEngineAuditTogglingListsWhileThePlaceholderCompilesEndsReadyAndBlocking` (`activeFilterPlanVersion == planVersion`
   whenever `.ready`). Not verified failing before (a 5 ms sampling window; the race is narrow).

Test-side correction (not a product bug): `qaAssertReadyAndBlocking` waits 1.5 s before its fresh load. A relaunched session wakes
its restored tab 0.5 s after launch, and that reload also requests the control iframe, so a second relaunch in one test counted
2 `frameOK` requests instead of 1 (deterministic, seen as `Optional(2) is not equal to Optional(1) - control iframe`).

`EA-METRIC` first launch without a cache (60k lines, Debug): lists active 2.09 s after launch (conversion 1.61 s); a tab opened
at once loads the img and script, and all four ad requests (script / img / frame / xhr) reach the server 1/1/1/1: the window
without a cache is real, not hidden.

### Lessons (QA)

- **#897** A wrapper that rebuilds a `Response` must carry over `url`, `redirected` and `type` (they have no constructor
  parameters; use `defineProperty`), drop length / encoding headers for a body it rewrote, and pass streams (event-stream) and
  opaque / binary responses through untouched.
- **#898** Anything read back from disk that becomes a file name, a WebKit identifier or script text (plan cache hashes,
  scriptlet names) is untrusted input: validate shape, count and membership in the vetted set, not only the cache key.
- **#899** A status that flips to "ready" must be tied to the version WebKit reported compiled, not to the plan swap; and a test
  that counts server requests across a relaunch must wait for the restored tab's own load first (#890).

## Stream real-and-visible

Owner: "I can't tell if ad block's working or not." This stream makes the answer visible and checks it on real pages.

### What the owner can now see, and where

- **Content Blocking card** (Tools menu / Command Bar "Content Blocking" / site card), under the built-in-list line:
  - `aere.contentBlockerBlockedCount`: "Blocked on this page: N requests" for the focused tab (Peek and Little Arc are not tracked). With the Space switched off and nothing blocked it reads "Blocking is off here: 0 requests blocked."; on an OS without the private action class "Blocked count unavailable on this macOS."
  - `aere.contentBlockerBlockedHosts`: "Most: host (n), host (n), host (n)".
  - Per-list rows (`aere.contentBlockerListToggle.<id>` row detail): "81,796 filters · 38 skipped · Dec 8" (filters converted, skipped, day the list was downloaded).
  - Runtime line (`aere.contentBlockerRuntimeStatus`) now ends with "· N shards compiled".
- **Proposed, not built (lead-owned files):** a "N blocked" badge by the address pill (`adblock-request-visible-2-OPTIONAL-pill-badge.diff`).

### How the count works

- `BlockedContentCounter` (`Features/ContentBlocking/BlockedContentCounter.swift`, owned by `FilterListManager.blockedCounter`) counts DISTINCT blocked addresses per tab and page. In memory only (incognito included), reset when the tab's main-frame page COMMITS (`didCommit`; QA fix, see below; same-document / fragment navigation never commits), forgotten with the tab.
- Source: WebKit's private `WKNavigationDelegate` method `_webView:contentRuleListWithIdentifier:performedAction:forURL:` (what Safari's blocked-tracker count uses). `WebKitTab` implements it (WebKit only calls it when the delegate responds). The action is a private `_WKContentRuleListAction`; only `blockedLoad` is read via KVC, behind `responds(to:)`, and `BlockedContentCounter.isSupported` checks the class and property (`class_getInstanceMethod`). Confirmed present on this macOS 27.3 SDK / OS: the offline tests see the callbacks.
- Counted: network loads a rule list blocked (`block`). Not counted: cosmetic hides (`display: none`), scriptlets, ExtendedCss, `$removeparam` rewrites, blocked cookies, upgrades to HTTPS.
- WebKit reports a preloaded resource twice (preload scanner, then the real load): the raw count was 5 for a page with 3 blocked resources. The counter dedupes by URL; a page that really requests the same blocked URL twice counts once.

### Lead diff (required)

`adblock-request-visible-1b.diff` (3 lead-owned files, +29 lines; it replaced the first `-1.diff`): `WebKitTab` implements the private callback and forwards blocked loads to `engine?.contentConfigurator?.tab(self, contentRuleListBlocked:)`, and `WebKitTab.webView(_:didCommit:)` calls the new `tabDidCommitMainFrame`; `WebContentConfigurator` gets both requirements with default no-ops; `WebContentServices` forwards them to `filterLists.blockedCounter.record` / `pageDidCommit`. The lead applies it on `main` right after merging this area (it never lives on `orch/adblock`). Without it the count stays 0 and the blocked-count tests fail.

### Tests

Default suite, `ContentBlockingE2ETests+BlockedCount.swift` (needs the lead diff; on `cce184a` they do not even compile: no `blockedCounter`):
- `testBlockedCountMatchesBlockedRequestsResetsOnNavigationAndIsPerTab`: fixture ad page, count == 3 == the three resources whose fixture request counts are 0, card shows it, per tab, navigation resets, reload does not double.
- `testBlockedCountIsZeroWithBlockingOff`: Space switched off, nothing blocked, the ad request reaches the server, card says so.
- `testListDetailTextCarriesCountsDatesAndShards`.
Result with the diff applied: 3 of 3 pass; the whole `ContentBlockingE2ETests` class 24 of 24 pass.

Opt-in real run, `Suite/RealAdblockE2ETests.swift`:

    TEST_RUNNER_AERE_REAL_ADBLOCK=1 tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/RealAdblockE2ETests"

It fetches the default-on lists (`--blocklist-urls=` with `FilterListManager.defaultSources` that are enabled by default), loads four public pages with blocking OFF (Space switch) then ON, and prints `REAL-ADBLOCK` lines (they are in the xcodebuild log, `/tmp/aere-dd-slot<N>/Logs/e2e/*.log`, not in the `tools/e2e.sh` summary). It fails when blocking ON blocks 0 loads on a page that showed ads with blocking OFF, or sends more ad-host requests than OFF; skips a site on network trouble / bot wall.

### Real run, 2026-12-08, Dev test host (isolated storage), real lists

Lists: 144,130 WebKit rules from 158,744 filters (8,035 skipped), 4 shards, 3,410 scriptlets, 1,697 ExtendedCss, 45 `$removeparam`. Per list (filters / skipped): uBlock filters 16,257 / 7,743; uBlock Quick Fixes 179 / 187; EasyList 81,796 / 38; EasyPrivacy 56,933 / 67; Peter Lowe 3,579 / 0.
Measures after load + 10 s: resource-timing entries, distinct third-party hosts (not the page's registrable domain), requests to a fixed list of known ad / tracker hosts, visible ad-slot elements (common selectors, at least 20 x 20 px), and the blocked count (distinct URLs).

| site | blocking | resources | third-party hosts | ad-host requests | visible ad slots | blocked count |
|---|---|---|---|---|---|---|
| cnn.com | off | 189 | 24 | 4 | 13 | 0 |
| cnn.com | on | 87 | 8 | 0 | 0 | 10 |
| dailymail.co.uk | off | 250 | 44 | 11 | 2 | 0 |
| dailymail.co.uk | on | 183 | 5 | 0 | 0 | 12 |
| weather.com | off | 383 | 110 | 102 | 27 | 0 |
| weather.com | on | 114 | 12 | 2 | 9 | 34 |
| cnet.com | off | 177 | 52 | 32 | 3 | 0 |
| cnet.com | on | 83 | 4 | 0 | 0 | 16 |

Reading: the blocker works on these pages (ad-host requests 4/11/102/32 to 0/0/2/0). One run per site, one machine, one day: numbers move between runs (auctions, A/B tests, bot walls).

### Honest limits

- The count is distinct blocked network addresses, not "ads". Cosmetic hiding and scriptlets are not counted, so a page can be clean with a low count.
- weather.com still showed 9 ad-slot containers and 2 `securepubads.g.doubleclick.net` requests with blocking on: empty placeholders and one request that got through (not investigated; the engine-audit stream owns rule correctness).
- YouTube in-video / server-side-injected ads need scriptlets (`json-prune` on player responses and similar) that the vetted catalog does not carry; they are not blocked and not counted.
- The ad-slot selectors and ad-host list are a heuristic of this test, not a standard.
- Peek / Little Arc pages are not tracked by the card. The private callback is untested on other macOS versions; if it disappears the card says "unavailable" and nothing crashes.
- Not run: Release build, the real owner's profile, YouTube.

### Lessons (#900-#909)

- **#900** WebKit's content-rule-list action callback reports a preloaded resource twice (preload scanner and the real load); a raw counter said 5 for 3 blocked resources. Count distinct URLs and test against the fixture's request counts.
- **#901** `NSTextField.accessibilityValue()` returns the visible string even after `setAccessibilityValue`, so a test cannot read a separate number from it; make the visible text carry the number and assert on it.
- **#902** The `tools/e2e.sh` summary does not print `print()` output of tests; the `REAL-ADBLOCK` lines are in the xcodebuild log under `/tmp/aere-dd-slot<N>/Logs/e2e/`.
- **#903** "Is it working?" needs a number that can fail: a real-list test must compare blocking OFF against ON on the same page and fail when ON blocks nothing, otherwise a silently broken pipeline still passes.
- **#904** Compare resource-timing entries, not bytes: a cache hit still produces an entry, and a rule-list-blocked request produces none, so OFF-then-ON in one profile is a fair comparison.

### QA (real-and-visible)

Tests: `ContentBlockingE2ETests+BlockedCountQA.swift` (5 tests, real web views, real compiled built-in list, fixture routes; needs lead diff `-1b`).

- **Bug 1 (attribution race).** The count reset at navigation START (`willNavigateTo`, main-frame policy decision), but the old page is on screen until the new one commits. Its late loads (a ticker page fetching blocked addresses every 60 ms; beacons, slow scripts) were counted on the pending page, the count read 25 to 6 right after Back/Load started, and the new page then showed the old page's late count at commit; a navigation that never commits (204, download, refused connection, Stop) also wiped the count of the page still on screen. Fix: reset in `BlockedContentCounter.pageDidCommit` called from WebKit's `didCommit` (main frame only, so subframe navigation and same-document / fragment / pushState navigation never reset). Regression test `testBlockedCountFollowsThePageOnScreenNotTheNavigation`; shown failing by moving the reset back to `willNavigateTo`: `("6") is less than ("25") - The old page's count survives the start of a navigation`. Residual: a main-frame request that a rule blocks (no commit) is counted on the page still on screen.
- **Bug 2 (one observer slot).** `onChange` was a single closure: two windows each opening the card overwrote each other, and closing one card set it to nil, silencing the other card's live updates. Now a token-keyed observer set (`addObserver` / `removeObserver`, the card keeps its token and releases it in `overlayDidDismiss`; the closure captures the card weakly). Test `testBlockedCountCardUpdatesLiveAndObserversAreReleased` (removed observer silent, other still fires, `observerCount` 0 after dismissal). It cannot "fail before" except by not compiling: the old API had no way to hold two observers.
- **Held, tested:** frames (same-origin + cross-origin iframe counted; a frame navigating adds, never resets; hash + pushState keep 4), popup counts on itself not its opener, incognito counts on its own tab, hibernate + wake counts the woken page once (3, not 6), same address x5 counts once and 5 distinct count 5, per-tab cap 5,000 (recent <= 40, hosts <= 64), 20 tabs opened + closed are forgotten at the next record (tracked <= 6), card label updates live while open, "1 request" / "1,234 requests", a 118-character host stays inside the card in Light and Dark, `RealAdblockE2ETests` skips cleanly without `AERE_REAL_ADBLOCK=1` and its code never clicks, submits or accepts banners.
- **Left, recorded honestly:** (1) Back onto a page WebKit restores from its page cache loads nothing, so the count reads 0 although ads were blocked when the page first loaded (measured: 0). A per-back/forward-item count would fix it; not built. (2) Closed tabs' entries stay until the next record once more than 8 are kept (a few small objects). (3) Split View panes and Peek count per their own tab; the card shows only the selected tab (not separately tested: same code path as tabs). (4) Distinct-URL dedupe means a page that legitimately requests one blocked address 5 times shows 1.
- **Lead diff changed:** `adblock-request-visible-1b.diff` (full replacement for `-1`, applies on cce184a): adds `tabDidCommitMainFrame` to `WebContentConfigurator` (+ default no-op), calls it in `WebKitTab.webView(_:didCommit:)`, `WebContentServices` implements it and no longer calls `pageWillLoad` from `willNavigateTo`.

Lessons: **#905** Reset per-page state on `didCommit`, not when a navigation starts: until commit the old page is still on screen and still loading, and a navigation can end without ever committing (204, download, error, Stop). **#906** A single `onChange` closure on a shared model breaks with two views (second overwrites, first's cleanup nils it): use a token-keyed observer set.

## Follow-up 2026-12-11: t.co links blocked as pages, `$generichide` switching network blocking off (#1761–#1762)

**Owner's report.** Clicking a link in an X post (`https://t.co/wrnaE2hxK3`) showed "Can't open this page — The URL was
blocked by a content blocker".

**Which rule.** Peter Lowe's list (on by default) has the plain line `||t.co^`. SafariConverterLib turns a filter with no
type options into `{"trigger":{"url-filter":"^[^:]+://+([^:/]+\\.)?t\\.co[/:]"},"action":{"type":"block"}}`: no
`resource-type` (`BlockerEntryFactory.addResourceType` returns early for "all types"), and WebKit then applies the rule to
every type, the main document included. The other t.co lines are fine: uBlock `||t.co^$frame,3p,domain=uqozy.com` and
EasyList `||t.co^$subdocument,domain=kshow123.tv` (child frames only), EasyList `||t.co^$popup,domain=hltv.org`
(documents, on one site). Link cleaning and HTTPS-First were not involved. The built-in starter list had the same shape
(`/ads/`, `/trackers/`, `/analytics/` without types), so a page such as `site.com/analytics/` could not be opened either.

**Fix (#1761).** `FilterListConverter.plan` now cuts each network shard as: block rules that may hit any type, then one
`FilterListConverter.topLevelDocumentAllowance`
(`{"url-filter":".*","resource-type":["document","popup"],"load-context":["top-frame"]}` + `ignore-previous-rules`), then
the rules that name documents (`namesDocuments`: a `resource-type` holding `"document"`, i.e. `$document` / `$popup`, or
any action other than a plain block), then the `@@` exceptions as before. A page the user opens (clicked link, link in a
new tab, typed address, redirects on the way) is no longer stopped by a host or path rule; child-frame documents (ad
iframes) and every subresource stay blocked; `$document` / `$popup` rules still block pages. The built-in list got the
same allowance after its three block rules and before its hiding rule and the user's custom rules (custom rules are taken
as written). `FilterListManager.planCacheFormat` 2 → 3 so a cached plan's old shards are not reused. Not done: a strict
"page blocked — Go anyway" page for `$document` rules (they still show the existing error card); `$all` rules convert to
the same JSON as a type-less rule and are treated like one.

**Found while verifying (#1762).** On the real lists t.co was *not* blocked as an image on a 127.0.0.1 page. Cause:
EasyList's `@@://127.0.0.1$generichide` (and `@@://localhost:$generichide`, uBlock's `@@||site^$ghide`,
`@@*$ghide,domain=…`) is converted by SafariConverterLib to `{"url-filter":".*","if-domain":["*127.0.0.1"]}` +
`ignore-previous-rules`, meant to follow the generic hiding rules. Aere puts every `ignore-previous-rules` into the network
shards, so these hiding exceptions switched **all network blocking** off on those sites: 871 site-wide exceptions in the
network shards with the real lists on 2026-12-11. `FilterListConverter.convert` now sends `@@` lines whose options are only
`generichide` / `ghide` / `elemhide` / `ehide` (plus `domain=` / `from=`, `isCosmeticOnlyException`) through their own
batch that keeps only their advanced form (`documentExceptions`, which already drive generic / element hiding off for
the page); their WebKit rules are dropped. After: 2 site-wide exceptions left, both real whole-site allow rules.
`$specifichide` was already applied inside the converter and emits nothing.

**Tests.** `ContentBlockingE2ETests.testListedHostBlocksSubresourcesButNotAClickedTopLevelLink`
(`ContentBlockingE2ETests+TopLevel.swift`, fixture lists; `localhost` plays t.co): `||localhost^` still blocks an image
and an iframe on the 127.0.0.1 page (0 requests reach the server) that also has `@@://127.0.0.1$generichide`; a real click
on the link (same tab, through a 302) and on a `target="_blank"` copy open the landing page; a typed address opens;
`/tco-strict/$document` still refuses its page; a built-in-list page `/ads/about` opens; the plan puts the host rule before
the allowance and the `$document` rule after it, with no network exception for 127.0.0.1. With the allowance switched off
the test fails with the owner's exact card ("The URL was blocked by a content blocker"). `RealAdblockE2ETests` (opt-in,
real lists) gained `checkRedirectorOnRealLists`: t.co as an image on a loopback page is blocked (`blockedHosts=["t.co"]`),
the owner's `https://t.co/wrnaE2hxK3` opens (landed on developers.googleblog.com, no failure), and every network shard is
compiled with and without the allowance in a throwaway store.

**Measured (2026-12-11, Debug test host, real default lists).** Compile of the three network shards: 3.29 s without the
allowance, 3.29 s with it (per shard 1.34 / 1.34, 1.17 / 1.16, 0.79 / 0.80 s; one rule more per shard). A run before #1762:
3.87 / 3.92 s. Total rules 145,284 → 141,967 (the dropped hiding exceptions were copied into every network shard); still 4
shards. CNN / Daily Mail / CNET / weather.com real-site blocking unchanged (blocked 10 / 13 / 15 / 26 loads with blocking
on, 0 ad-host requests on three of them).

**What was real.** Verified on the real lists and a real site: the t.co rule's source and shape, t.co blocked as a
subresource, the owner's t.co link opening, compile times, the 871 → 2 count. Fixtures only: same-tab and new-tab clicks,
iframes, `$document` still blocking, the built-in list's `/ads/` page.

