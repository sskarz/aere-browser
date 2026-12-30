# Ad blocker: filter lists, scriptlets and the blocked count

Aere blocks ads and trackers with the lists that uBlock Origin and others use, and shows how much it blocked on the page. The code is in
`Aere Browser/Features/ContentBlocking/` and in `FilterLists.swift`, `FilterListConversion.swift` and `ContentBlocker.swift` in
`Aere Browser/Engine/`. Lessons #860 to #863, #890 to #907, #1008, #1070 to #1074, #1761 and #1762 in `docs/bugs-and-lessons.md`.

On other pages: the starter list, custom rules and the per-site and per-Space switches in
[atc-blocking-boosts-extensions-easels.md](atc-blocking-boosts-extensions-easels.md); what hiding rules cost in
[m17-performance.md](m17-performance.md) ("Ad blocking and page speed"); cookie banners and clean links in
[privacy-2026-12-10.md](privacy-2026-12-10.md); the Privacy Report in [security-2026-12-10.md](security-2026-12-10.md); the iPhone in
[iphone-browser.md](iphone-browser.md).

## Lists

| List | On by default | Fetched again after |
|---|---|---|
| uBlock filters, EasyList, EasyPrivacy, Peter Lowe's List | yes | 7 days |
| uBlock Quick Fixes | yes | 24 hours |
| AdGuard Base, Fanboy Annoyances | no | 7 days |
| Up to 20 https addresses of the person's own | when added | 7 days |

- The lists as a whole are on in the app and off under the XCTest host, where they only come from `--blocklist-urls=`.
- They are downloaded at run time and never shipped with Aere: no cookies, https only (after redirects too), no user name in the address, at
  most 24 MB and 400,000 lines. A list that fails keeps its old text.
- Text, `state.json` and `plan-cache.json` are in `FilterLists/` in the storage folder. Switching the lists off deletes that folder.
- **Generic hiding** ("Hide ad boxes on every site") is off by default: the owner's decision, because it slows every page (#1074). Under the
  XCTest host it is on, so a test of what people get must switch it off.

## How it is built

| Type | What it does |
|---|---|
| `FilterListManager` | Which lists are on, downloads, the plan, its phase (`off` to `ready`), and what each page gets |
| `FilterListSources.swift` | The list addresses, download limits, files and `PlanCache` |
| `FilterListConverter` | Text to WebKit rules (with SafariConverterLib), then `plan()` cuts them into shards |
| `ContentBlocker` | Compiles shards and finds compiled ones again by hash; a rule WebKit refuses is found by halving and left out |
| `WebContentServices` | Compiles a new plan and swaps it in only when every shard compiled; puts the lists on each web view |
| `ScriptletCatalog` | The only scriptlets that may run, in the page's own world |
| `ExtendedCssEngine` | Hiding rules WebKit can't express (`:has-text`, `:upward`, `:style`), in the world `aere-adblock-css` |
| `RemoveParamEngine` | `$removeparam`: takes parameters out of a page's address |
| `SiteRuleIndex` | Files scriptlets, extended hiding rules and exceptions by site, so that a page tests only a few |
| `BlockedContentCounter` | Blocked requests per tab and page |
| `ContentBlockingCard`, `ContentBlockingSettings` | The card, and what is stored |

**From text to rules.** Lines go to SafariConverterLib in batches of at most 40,000 (#860). `$badfilter` lines and hiding exceptions go along
with each batch as far as they fit. Out come network shards (at most 50,000 rules), hiding shards for every page, and hiding shards for certain
sites (at most 5,000 rules, attached only to pages that may be on those sites).

**On each main-frame navigation** the tab's lists are compared with what is attached and only the difference changes. Taking all lists off and
on again during redirects made sites stop loading. Switching a site, Space or profile compiles no filter shard (#1015, #1016); a site's switch
only compiles the profile's small starter list again.

## Launch

Converting all lists takes seconds, and restored tabs load in that time (#890, #891). So the last plan is kept in `plan-cache.json`: the
shards' hashes and all rules that aren't WebKit rules.

1. A cache that fits the lists on disk becomes the plan at once. WebKit already has the compiled shards under their hashes. A shard with no
   text is only looked up, never compiled (#893).
2. The lists are still converted in the background, since the update check needs the result. The same rules take the place of the cached plan
   without a new version, so nothing compiles twice (#892).
3. If a shard is missing, the converted plan is compiled as usual.

**Rules to keep:**

- **Bump `planCacheFormat` (5 today)** when the converter, the cutting or a rule type changes meaning. The key also holds each list's address,
  download time and size, the shard limits and the generic hiding switch.
- **The cache file is not trusted** (`isPlausible`): at most 512 hashes, each 1 to 64 lower-case hex digits, and only scriptlets from the
  catalog. The hashes become names in WebKit's store and the scriptlets become code (#898).
- **`plan()` sorts the hiding rules.** SafariConverterLib gives them in another order from one run to the next, and a shard is named by the hash
  of its text (#907).
- **The phase is `ready` only when WebKit has compiled this version of the plan** (`compiledPlanVersion`, #899).

## Pages the user opens are never blocked (Follow-up 2026-12-11)

A link to `t.co` on X showed "The URL was blocked by a content blocker": Peter Lowe's List has `||t.co^`, the converter gives such a rule no
resource type, and WebKit then blocks the page itself too (#1761).

- Each network shard is, in this order: block rules for any type, `topLevelDocumentAllowance` (top-frame `document` and `popup` loads ignore
  the rules before it), rules that name documents (`namesDocuments`), the `@@` exceptions.
- So an opened page always loads, unless a rule names documents on purpose (`$document`, `$popup`). Ad frames and all other requests stay blocked.
- The starter list has the same allowance after its three block rules, before its hiding rule and the person's custom rules. Custom rules are
  taken as written.
- **`@@` lines that only switch hiding off** (`$generichide`, `$ghide`, `$elemhide`, `$ehide`; `isCosmeticOnlyException`) never become WebKit
  rules. The converter makes them "ignore all previous rules" for the site, and in a network shard that switched off all blocking on hundreds
  of sites (#1762). Only their other form is kept (`documentExceptions`).

A page stopped by a `$document` rule shows the plain error card. There is no "Go anyway".

## Scriptlets

A scriptlet runs only if its name is in `ScriptletCatalog.vettedNames`. All others are skipped and counted as `unsupported-scriptlet`.

- **In the catalog:** `set-constant`, `json-prune`, `json-prune-fetch-response`, `json-prune-xhr-response`, `trusted-replace-fetch-response`,
  `trusted-replace-argument`, `abort-on-property-read`, `abort-on-property-write`, `abort-current-inline-script`, `no-setTimeout-if`,
  `no-setInterval-if`, `no-fetch-if`, `prevent-addEventListener`, `prevent-window-open`, `remove-attr`, `remove-class`, `remove-node-text`,
  and Aere's own `aere-youtube-no-wait` (only for `m.youtube.com`).
- **Page world:** scriptlets must run there to work. The owner decided this as an exception to the rule that Aere's scripts stay out of it.
- **Raw JavaScript in a list (`#%#`) is always refused.** `replace-node-text` (`rpnt`) stays out for the same reason: it writes a list's text
  into a page's scripts. `remove-node-text` only takes text away. It and `trusted-replace-argument` are there against "please allow ads" walls.
- **Lists the person added get less** (`isAllowedFromUntrustedList`): no `trusted-…` scriptlets, and `set-constant` only with known words and
  numbers up to 32,767. Such a list could otherwise change what a bank's page receives.
- `trusted-replace-argument` never puts text where a function takes code as text (`eval`, `setTimeout`, `setInterval`, `Function`).
- `abort-current-script` (`acs`) maps to the version for inline scripts, which stops less, never more.
- **uBlock's syntax is rewritten by `ScriptletCatalog.adguardLine`,** not by SafariConverterLib, which loses backslashes and drops rules with a
  quote inside an argument. Such lines may be 64 KB long (others 8 KB), since some name thousands of sites.
- **A rebuilt `Response` keeps `url`, `redirected` and `type`,** and loses its length and encoding headers. Streams, media and opaque answers
  pass untouched (#897). The XHR version forgets its cached answer at `open()`, and prunes the parsed `response` when the type is JSON (#895).

`ExtendedCssEngine` checks both the selector and the style with `isSafeStyleContent` when a script is made: nothing that loads a file or runs
an expression, also not hidden behind comments or escapes (#861).

## What the person sees

The Content Blocking card (Command Bar ▸ Content Blocking):

- `aere.contentBlockerBlockedCount`: "Blocked on this page: 12 requests" for the window's selected tab, live (never for a Peek or
  Little Arc). "Blocking is off here: 0 requests blocked."
  when the Space is switched off, "Blocked count unavailable on this macOS." when WebKit doesn't tell.
- `aere.contentBlockerBlockedHosts`: "Most: host (n), …", the top three.
- Each list's row (`aere.contentBlockerListToggle.<id>`): filters, skipped, day of the download.
- `aere.contentBlockerRuntimeStatus`: active lists, scriptlets, extended CSS, param cleaners, shards compiled.

There is no number at the address pill: the owner decided that the card is enough.

### How the count works

- **Source:** WebKit's private callback `_webView:contentRuleListWithIdentifier:performedAction:forURL:` on `WebKitTab`. Only its `blockedLoad`
  is read, and only if it exists (`BlockedContentCounter.isSupported`), so a macOS without it counts nothing and doesn't crash.
- **Each blocked address counts once per page,** because WebKit reports a preloaded file twice (#900). At most 5,000 a page.
- **It starts again when the new page commits** (`didCommit`), not when the navigation starts: until then the old page is on screen and still
  loading, and a download or Stop never commits (#905).
- Several cards can be open: observers are kept by token (#906).
- The count is in memory only. The Privacy Report gets each blocked address too, except from private windows.

## Limits and known gaps

- **The count is requests, not ads.** Hidden boxes, scriptlets, extended hiding rules and `$removeparam` aren't counted, so a clean page can
  have a low count.
- **Back to a page from WebKit's page cache shows 0,** because nothing loads again. A count per history entry would fix it; not built.
- A main-frame request that a rule blocks is counted on the page still on screen.
- **The first pages go unblocked for some seconds** (only the starter list works) when there is no fitting cache: at the first launch, or when a
  list on disk has changed since the plan was stored.
- **Filters WebKit can't express are skipped:** `$csp`, `$redirect`, `$redirect-rule`, `$replace`, `$header`, `$to`.
- **Scriptlets left out,** each a decision about more power in the page: among others `no-xhr-if`, `prevent-fetch`, `prevent-xhr`,
  `trusted-replace-xhr-response`, `nowebrtc`, `noeval`, the cookie and storage setters, `href-sanitizer`, `adjust-setTimeout`,
  `abort-on-stack-trace`, `overlay-buster`, `spoof-css`.
- Scriptlets and extended hiding rules run in the main frame only.
- weather.com kept some empty ad boxes and a few ad requests in the real run of 2026-12-08; the cause wasn't looked for.
- Not tested: ads inside YouTube videos, a Release build with the person's own profile, the private callback on other macOS versions.

## Tests

`ContentBlockingE2ETests` (files in `Aere BrowserE2ETests/Features/ContentBlocking/`), with real web views, really compiled rules and a local
server. What counts as proof is what the **server** received, not what the page says.

```
tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/ContentBlockingE2ETests"
tools/unit.sh -only-testing:"Aere BrowserUnitTests/ContentBlockingUnitTests"
TEST_RUNNER_AERE_REAL_ADBLOCK=1 tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/RealAdblockE2ETests"
```

| What | Test or file |
|---|---|
| Every kind of rule, in new tabs, Back, pop-ups, Peek, private windows | `+RealPath` |
| Launch with lists on disk; a changed list | `testRealScaleLaunchWindowWithListsAlreadyOnDisk`, `+RealScaleCache` |
| Same lists give the same shards | `testConvertingTheSameListsAgainGivesTheSameShards` |
| Damaged cache, lost shards, custom lists, launch without a cache | `+EngineAuditQA` |
| Scriptlets as real lists write them, walls | `+RealScriptlets` |
| The count | `+BlockedCount`, `+BlockedCountQA` |
| Opened pages are never blocked | `testListedHostBlocksSubresourcesButNotAClickedTopLevelLink` |
| Redirects leave the rule lists alone | `+SiteLoadReliability` |

- **The real run is opt-in** and downloads the default lists. It loads four public pages with blocking off, then on, and fails if "on" blocks
  nothing on a page that had ads, or asks more ad hosts than "off" (#903, #904). It also checks `t.co`. No sign-ins, forms or cookie consent.
  Its `REAL-ADBLOCK` lines are in the xcodebuild log, not in the summary (#902).
- A test that relaunches must wait for the restored tab's own load before it counts requests (#899).
- Run a test about the cache many times (`-test-iterations 15 -run-tests-until-failure`): a wrong order shows only now and then (#907).
