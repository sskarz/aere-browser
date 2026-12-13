# M16d — Link previews, "Ask <provider>" rows, history meaning index

Three features; none sends anything about tabs or pages off the Mac. The on-device model is the M16a foundation (`docs/features/m16-ai-foundation.md`).

## 1. ⇧-hover link previews

**Gesture.** Hold ⇧ while the pointer rests on a link for 600 ms (`LinkPreviewController.hoverDelay`). WebKit's private UI-delegate callback `_webView:mouseDidMoveOverElement:withFlags:userInfo:` (guarded with `responds(to:)`; implemented in `WebKitTab`) gives the link and the modifiers; `AereWebView.flagsChanged` covers ⇧ pressed or released while resting. ⇧ with any other modifier (⇧⌘ opens in the background) does nothing. Also the link context menu's "Preview Link" (`aere.menu.previewLink`).

**Closing.** Moving away from the link cancels a pending wait and an unfinished fetch and model request. A shown card closes on Esc, a click outside it, or 300 ms after the pointer has left both the link and the card (`closeDelay`). Selection changes close it. The card is a window subview near the pointer; no animation (no new `AereMotion` token).

**Ids.** `aere.linkPreviewCard` (accessibility value = state: `loading`, `ready`, `needsPeek`, `failed.<code>`, `refused.<reason>`, `notice.<reason code>`), `aere.linkPreviewGist`, `aere.linkPreviewPoint.<n>`, `aere.linkPreviewStatus`, `aere.aiLabel` ("Summary by on-device AI", shown only with a summary), `aere.linkPreviewPeek`, `aere.linkPreviewOpen`, `aere.menu.previewLink`.

**Fetch rules (`LinkFetcher`, `LinkSafety`).** Throwaway ephemeral `URLSession`: cookies off (`httpCookieAcceptPolicy = .never`, no storage, `httpShouldSetCookies = false`), no URL cache, no credential storage, no `Referer`/`Authorization`, `DNT: 1`, the browser's own User-Agent. http/https only, ≤ 2 MB streamed then the connection is cut, 5 s for the whole request, ≤ 5 redirects, only text/html, xhtml and text/plain. Never fetched: user-info addresses, `localhost`, `.local`, `.localhost`, `.internal`, `.lan`, `.home`, single-label names, loopback, private (10/8, 172.16/12, 192.168/16), link-local, CGNAT, ULA, multicast, IPv4-mapped / NAT64 / 6to4 forms (v4 and v6), numeric and hex hosts, any name that resolves to a non-public address, any redirect target that does, and any connection that ends up at one (`didFinishCollecting`). Action-looking addresses (logout, signout, delete, unsubscribe, checkout, oauth/authorize, reset password, verify/confirm, and secret-looking query parameters) are never requested. The loopback allowance is a test-only switch (`LinkSafety.allowLoopbackForTests`, effective only with `XCTestConfigurationFilePath` set, OFF by default).

**Pipeline (`LinkPreviewService`).** Incognito: nothing (no fetch, model call or cache entry). AI refusal (off, switch off, model not ready …): hover does nothing; the menu item shows the notice. A tab in the window that already shows the address supplies its text (Reader blocks, else visible text) and nothing is fetched. Otherwise fetch, parse off-main (`HTMLTextExtractor`: title, `<article>`/`<main>` preferred, skips script/style/nav/footer/hidden, 12,000 characters). Under 160 characters of text: `needsPeek` ("Open in Peek to see this page."), no model call. Else guided `LinkPreviewAnswer { gist (≤ 25 words), points (2–3) }` at `.hoverPreview` priority with "page title" and "page text" as untrusted blocks, 20 s deadline, plain-text output with caps. Cache: 10 minutes per address (fragment ignored), 64 entries, per window.

**Settings key.** Feature switch `linkPreview` (existing `AIFeature`).

## 2. Command Bar "Ask <provider>"

Settings ▸ AI ▸ "Ask AI with": `aere.settings.ai.askProvider` (menu items `aere.settings.ai.askProvider.<raw>`), key `aere.ai.askProvider` (default none), custom address field `aere.settings.ai.askCustomTemplate` (key `aere.ai.askCustomTemplate`, validated exactly like a site-search template; refusal reason in `aere.settings.ai.askProblem`), note `aere.settings.ai.askNote`. **Not on-device AI**: the page says so, and the row works with the master switch off.

Row `aere.commandBarAskAIRow` (title = the question, subtitle "Ask <Provider>", glyph forward) when a provider is chosen, the text is non-empty and not an address. Never the first row, so Return is unchanged. Picking it opens the provider in a new tab (in the incognito window when picked there; nothing remembered). Only the typed question is used, only on that pick.

| Provider | Address | Prefill | Evidence |
|---|---|---|---|
| ChatGPT | `https://chatgpt.com/?q=%s` | yes | community reports that `?q=` fills the prompt box |
| Claude | `https://claude.ai/new?q=%s` | yes (fills; does not auto-submit) | Anthropic support documentation describes the `q` parameter; a GitHub issue reports auto-submit stopped working |
| Perplexity | `https://www.perplexity.ai/search?q=%s` | yes | its standard search-engine template (not verified in this round) |
| Gemini | `https://gemini.google.com/app` | no | no documented address parameter found |
| Copilot | `https://copilot.microsoft.com/` | no | none found |
| Mistral Le Chat | `https://chat.mistral.ai/chat` | no | none found |
| Custom… | the user's template | per the template | validated: http(s), `%s` outside host and credentials, no stray `%` |

A provider without a prefill address (or a question over 2,000 characters / an address over 4,000) opens the page and shows `aere.askAICopyCard` (`aere.askAICopyQuestion`, `aere.askAICopyButton`, `aere.askAICopyClose`); Copy uses a private pasteboard `<prefix>.test-ask.<storage id>` under tests (`AskAIPasteboard`). Tests never contact a provider; picked rows go to a custom template on the fixture server.

**Auto-submit (2026-12-13, `AskAutoSubmit.swift`).** After the row opens the provider, Aere puts the question in the provider's message box and sends it, like typing it and pressing Return; the copy card is now only the fallback. Per provider (`AskProvider.submitPlan`, from a live WKWebView probe of each site, signed out): ChatGPT `?q=` and Perplexity `/search?q=` send by themselves (*watch*: Aere only presses Send if the question sits unsent in the box for `holdGrace`); Mistral `?q=` fills without sending (*prefill*: Aere presses Send; fills it itself if the box stays empty); Gemini ignores `?q=` (*fill*: Aere types it into its Quill box and clicks Send); Claude and Copilot need an account (Claude: /login keeping the question; Copilot: moved to copilot.com, a sign-in wall). A question too long for the address is typed (*fill*); a question cut at 2,000 characters is never sent as if whole (card). A custom address gets *watch* only and Aere never types into a custom site.
Rules: the step script runs in Aere's isolated world with the question as an argument; only on the plan's hosts (checked natively and in the script); a box holding other text is never overwritten (`composerBusy`, card); never sends twice (after a send attempt it only verifies: the question left the box AND the address moved on from where it was or the question shows on the page more often than before; Return / Send again only while the question still sits in the box); a sign-in page, OAuth host, "Sign in" wall or human check shows the card "Sign in to <Provider>. Aere sends your question after." and waits up to 5 minutes (closing the card stops it), then fills and sends once back; going to a sign-in host right after a send counts as sent (the provider keeps the question, e.g. Mistral). Review round: a send is only called dropped after a full verify window; any sign of sending wins over what the box holds; at most 3 Send/Return presses; a step that timed out after it may have pressed Send counts as a send; watch mode holds an address-filled question 5 s (`watchHoldGrace`) before pressing Send; a sign-in form (password / email / one-time-code field, or a /login path) is never typed into even beside a chat box; a custom address never gets typed into (`mayType`); only known or auth-looking hosts count as sign-in (`isSignInPage`), anywhere else ends the job (`cancelled`); a tab put to sleep pauses it; Esc goes to the page while Aere waits; a waiting card never outlives the wait. Outcomes (`AskSubmitOutcome`): sent, filledNotSent ("It's in the box on the page. Press Return to send it."), noComposer, composerBusy, signedOut, cancelled, unknown (watch: nothing more done, no card). `aere.askAICopyHint` is the card's line.
Tests: `AskAutoSubmitE2ETests` (fixture chat pages: React textarea, ProseMirror, Quill, Return-only, disabled Send, late box, prefill, address that sends, draft, refusing editor, dropped text, sign-in on another host and on the same host, human check, close-while-waiting, hostile page, closed tab, the Command Bar path; every send counted). Live: `RealAskProviderE2ETests`, opt-in `tools/e2e.sh --real-ask`.

## 3. History index (meaning search)

**Schema v19.** `page_vectors(profile_id, url, model, title_hash, has_text, vector BLOB (float16, unit length), updated_at)`, primary key `(profile_id, url)`, `ON DELETE CASCADE` on the profile, plus trigger `history_vectors_ad` deleting the vector with its history row. Brute-force cosine (Accelerate `vDSP_dotpr`) inside the store read, streaming with one reused buffer; only `model`-matching vectors are compared.

**What is indexed.** Nothing until the AI master switch AND `AIFeature.historySearch` ("Search History by meaning", default on with AI) are on; title indexing needs both (decision). Every non-incognito visit: title + host/path words (`HistoryIndexText.titleText`). Page text (first 1,200 characters of the Reader text, `has_text = 1`) only when `AIFeature.historyPageText` (default off) is on, the page is still the one displayed after the dwell time (20 s; `--history-dwell-seconds=N`), and `AIPolicy.powerRestriction(for: .automatic, …)` allows automatic work (low battery, Low Power Mode, hot Mac block it; tests use `--ai-on-battery --ai-battery-percent=30`). A bounded backfill (≤ 200 pages per profile per launch, same power rule) titles older history on the first visit after the switch is on. Turning AI off keeps existing vectors and adds none. Indexing runs as `.indexing` jobs in the AI queue (preempted by anything user-visible); the only timer is one dwell wait per visit, armed only when the page-text switch is on.

**Embeddings.** `PageEmbedder` protocol; `NLPageEmbedder` (`NLContextualEmbedding`, language by `NLLanguageRecognizer`, mean-pooled, unloaded after 20 s idle, minimum cosine 0.8) in the app; deterministic `FakePageEmbedder` under the XCTest host. Assets are never requested automatically: when missing, the History card shows `aere.historyAssetsNotice` and a button `aere.historyAssetsButton` the user presses (recorded, not run, under tests).

**Search.** History card toggle `aere.historyMeaningToggle` ("By meaning", visible only with AI history search on and not incognito; per-card, not saved). `HistoryVectorIndex.search` embeds the query off-main, takes the nearest pages above the minimum and within 0.12 of the best. The Command Bar adds up to 3 meaning matches (subtitle "<host> · by meaning", accessibility help `history.meaning`) after FTS history rows only when FTS returned fewer than 3, never above tabs, pinned items or commands.

**Clearing.** Every path that deletes `history` rows (Clear Browsing Data ranges, Forget This Site, row ×, host delete) removes the vector via the trigger; profile delete cascades. Incognito has no index (`Workspace.historyIndex` is nil).

## Flags and keys

`--history-dwell-seconds=N` (default 20). Defaults keys `aere.ai.askProvider`, `aere.ai.askCustomTemplate`; feature switches via the existing `aere.ai.feature.*` keys (`historySearch` new).

## Tests (slot 7, fake engine and embedder)

`LinkPreviewSmokeE2ETests` (11), `AskProviderSmokeE2ETests` (8), `HistoryIndexSmokeE2ETests` (13), `AdversarialLinksAIE2ETests` (15), opt-in `RealLinksAIE2ETests` (2, `tools/e2e.sh --real-ai`). Harness: `Harness/LinksAITestSupport.swift`.

## Real timings (this Mac, opt-in test)

Preview of an invented fixture page on loopback: fetch + real model 1.71 s (20-word gist). Real embedder: 4 embeds incl. model load 0.63 s, dimension 512; invented scores 0.92 (right page) vs 0.74 / 0.79.

## Limits and untested

- Real ⇧-hover delivery from WebKit to the page (only the selector and the forwarding are tested).
- Real provider pages: prefill is documented, not exercised.
- Real `requestAssets` download, real battery / thermal state, large histories (brute force is linear; not benchmarked beyond hundreds of rows).
- The minimum score / window of the real embedder were tuned on one invented sample.
- The preview doesn't read pages behind logins (no cookies by design).

## QA findings (adversarial pass, slot 7)

Tests: `AdversarialLinksAIQAE2ETests` (38, `Suite/`). Hooks added for them: `LinkSafety.setResolverForTests` (a stubbed name lookup, effective only inside the XCTest host), `HistoryVectorIndex.pendingDwellCount` / `isWaiting(itemID:)`.

### Bugs found and fixed

1. **Page text indexed for a page that wasn't kept on screen.** `cancelDwell` had no callers; the 20 s wait only checked "selected when it ends". Switch away at 19 s and back at 19.5 s: indexed. Fix: `Workspace.reconcileHistoryDwells()` from `BrowserWindowController.refreshSelection` and `Workspace.notify` ends the wait of every tab not displayed (switch away, close); `noteVisit` arms no wait for a page that finished loading in a background tab (it is not being read; it is also not indexed later, so only pages loaded while shown get text). Test: `testSwitchingAwayAndBackBeforeTheDwellEndsDoesNotCountAsStayingOnThePage`, `testClosingATabEndsItsDwellWaitAndAPageLoadedInTheBackgroundStartsNone`.
2. **A card for a link stayed up for ever.** Pointer moving straight from link A (card shown) to link B (no gap, ⇧ not held) cancelled A's close timer and started none. Fix: `linkHover` schedules the close when the card's link isn't the hovered one. Tests: `testPointerMovingStraightToAnotherLinkClosesTheOldCard` (and the ⇧-held variant keeps the new card).
3. **In-page `#anchor` links were previewed** (the page summarised itself, from the open tab). A link to the address the tab already shows (fragment ignored) is now ignored. Test: `testOnlyWebLinksToOtherPagesArePreviewed`.
4. **A page's title could be as long as the page** (`<title>` never closed, 1 MB title). It went whole into the model request as "page title", used up the input budget (page text cut to nothing) and into the card layout. `HTMLTextExtractor` now caps title (300) and description (1,000); `LinkPreviewService` caps an open tab's title the same way; `HistoryIndexText.titleText` cuts the title before sanitizing (it runs on the main actor). Tests: `testAPageWithAMegabyteTitleStillPreviewsAndTheModelGetsABoundedTitle`, `testHostileHTMLShapesParseQuicklyAndNeverCrash`.
5. **Action-looking addresses missed spellings.** `/doLogout`, `/user/logoutAction`, `/logoff`, `/session/destroy`, `/invite/accept`, `/newsletter/subscribe`, `/rsvp/…` were fetched. Added the verbs (`logoff`, `destroy`, `terminate`, `deauthorize`, `unregister`, `subscribe`, `accept`, `decline`, `reject`, `rsvp`, `erase`, `withdraw`) and a substring rule for `logout` / `signout` / `logoff` / `unsubscribe` inside a path segment. Test: `testActionLookingAddressesInOtherSpellings` (32 spellings incl. casing, percent-encoding, `;`, `//`, `../`).
6. **The Copy card silently dropped the end of a long question.** Over 2,000 characters the provider's page opens with the first 2,000 on the card and Copy copies only those. The card now says "Shortened to 2000 characters" (`AskAIDestination.wasShortened`). A question whose address would be too long (1,500 emoji) is NOT cut: it goes whole to the card. Test: `testAskQuestionsAreEncodedAndCapped`, `testAskRowIsOffForEmptyTextAndAddressesAndWorksWithAIOffAndTheCopyCardSaysWhenCut`.

### Checked and fine (tests that passed first time)

- `LinkSafety` refuses 70+ spellings: octal / hex / decimal / short IPv4, `0`, `0.0.0.0`, `[::]`, `[::1]`, IPv4-mapped and -compatible, NAT64 with private v4, 6to4, ULA / link-local / multicast / documentation, `localhost.`, `LOCALHOST`, `foo.localhost`, `.local` / `.internal` / `.lan` / `.home.arpa`, single-label names, percent-encoded and full-width / circled-digit hosts (the URL parser normalizes them to `127.0.0.1` before the check), user-info, non-web schemes; and allows public addresses (incl. `[::ffff:8.8.8.8]`, `172.32.0.1`, `100.63.255.255`, IDN names).
- Names resolving to a private address are refused with a stubbed resolver: private, mixed public + private, IPv6 ULA, IPv4-mapped, NAT64 (192.168.0.1), empty answer, no answer. Every redirect hop (169.254.169.254, `[::ffff:10.0.0.1]`, `0.0.0.0`, `[fd00::1]`, single-label, `.local`, a name resolving to 10.x, `https://user:pw@…`, and `file:` / `data:` / `javascript:` / `ftp:` targets, which URLSession itself won't follow and end as `failed`) is refused with exactly one request to the redirecting page. The loopback switch is read at each hop.
- Request headers (fixture-recorded): `accept, accept-encoding, accept-language, cache-control, connection, dnt, host, user-agent`; no `Cookie`, `Authorization`, `Referer`, `Origin`, validators. With a cookie in the profile's `WKHTTPCookieStore` and one planted in `HTTPCookieStorage.shared`, neither is sent and a `Set-Cookie` / `WWW-Authenticate` answer changes neither store.
- Limits: a 60 MB gzip bomb (≈60 KB on the wire) is cut at the 2 MB decoded cap; a 5 MB answer with no `Content-Length` is cut; a trickle (60 chunks over 30 s) ends at the overall timeout (`failed("timedOut")`); PDF / octet-stream / image / video / JSON / zip / audio / JS / font answers are `unsupported` (no parse), `TEXT/HTML`, XHTML and `text/plain` are read; a 404 body isn't summarised; meta refresh and script redirects are never followed or run (0 requests to the target).
- Parser: 24 hostile 2 MB shapes (one line, unclosed divs / comments / script / title / quotes, hidden nests, entity floods, NULs, bidi) each finish in under 1.1 s (slowest: 2 MB of `&`, 1.07 s) off the main actor; bad / empty / mismatched charsets, UTF-16, random bytes never crash. A ~2 MB single-line page previews with the longest main-actor gap 51 ms.
- Hover: 10 links in a row (fake log: 10 started, 9 cancelled, one model request, for the last link); `javascript:` / `data:` / `mailto:` / `blob:` / `tel:` / `ftp:` / `file:` / `about:` ignored; real `flagsChanged` events on the web view arm and disarm the delay (⇧ alone, ⇧ released, ⇧⌥ no); a Peek's page never reaches the controller; Esc, tab close and the close timer leave no timer or card behind.
- Ask: 15 odd questions (`+`, `&`, `#`, `%`, newline, emoji, `../`, a URL, `%s`) arrive as exactly one `q` value, `+` as `%2B`; 17 bad custom templates are refused and not saved, 5 odd valid ones can't change the host; the row is never first for provider names, a site-search keyword, command words or question-like text; Return alone searches and sends nothing to the provider; the row shows with the master switch off; provider and custom address survive a relaunch.
- History index: a "last hour" clear removes only those rows and vectors (a page visited long ago and again now is one row: removed), a row ×, a host delete and a profile delete too; a vector is never written for a page with no history row (an embed finishing after a clear), a title-only write never replaces a text vector; Low Power Mode, `--ai-thermal=serious` and `critical` block page text but not titles; page-text switch off or AI off arms no wait and indexes nothing; v18 → v19 on a store with 5 history rows (twice, idempotent, trigger works, FK cascade present); 5,000 × 192 vectors: `search()` 81–84 ms, `nearestPages` 86 ms, longest main-actor gap 6 ms.
- `SettingsAuditE2ETests`, `ControlsAuditE2ETests`, `SettingsTabsSmokeE2ETests`, `HistorySmokeE2ETests`, `AdversarialHistoryE2ETests` and the stream's own classes pass (169 tests in the combined run).

### Known limits (not fixed)

- **DNS rebinding window.** `resolvesToPublicAddresses` and URLSession's own lookup are two lookups. A name whose DNS answer changes between them passes the check and the (credential-less GET) request is sent to the private address; `didFinishCollecting` then drops the ANSWER (the connection's remote address is checked), so nothing is shown or summarised, but the request reached the host. Closing it needs the connection pinned to the checked address, which URLSession can't do without breaking TLS server-name checks; not attempted. The same holds for a system proxy (the "remote address" is then the proxy's).
- A public host on an unusual port (`https://example.com:22/`) is fetched like any other (a GET to a public service; not a LAN risk).
- Backfill: the cap counts the page just visited among its 200 (201 vectors at most after one visit), and a page loaded in a background tab never gets page text for that visit.
- Meaning search is brute force and was timed to 5,000 vectors of 192 dimensions (the fake's); the real embedder has 512, so about 2.7× the data per scan (the scan is memory-bound; not measured with 512).
- Real ⇧-hover from WebKit, real provider pages and the real asset download remain untested.

### Real timings (opt-in `RealLinksAIE2ETests`, this Mac, QA rerun)

Preview of an invented loopback page, fetch + real model: 1.79 s (model first token 1.37 s, 20-word gist). Real embedder: 4 embeds 0.25 s incl. model load, dimension 512, scores 0.92 vs 0.74 / 0.79. Both pass.
