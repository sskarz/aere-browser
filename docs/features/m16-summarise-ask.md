# M16c — Summarise Page and Ask on Page

On-device only (Apple's model through the M16a foundation, nothing leaves the Mac). Off until Settings ▸ AI is on; each feature has its own switch (`aere.ai.feature.summarise`, `aere.ai.feature.askPage`, both default on once AI is on). No schema change.

## Summarise Page
- Shortcut ⌥⌘S (`BrowserShortcut.summarisePage`, rebindable, `actsOnSelectedPage`: a quiet no-op on an Easel or Note), View ▸ Summarise Page, Command Bar "Summarise Page", and the sparkle glyph `aere.aiButton` beside the address pill (value `offered` / `hidden`; shown only while AI and Summarise are on, never in a private window). A second press closes the card.
- Target: an open Peek's page, else the focused tab (as Print and Copy URL). With a Peek the card is a second overlay (`aere.summaryBackdrop`) above it.
- Card `aere.summaryCard` (380 pt, in-window overlay anchored to the glyph): bullets `aere.summaryBullet.0…4` (≤ 5, ≤ 300 characters each, plain text), `aere.summaryProgress` + mark (while working), `aere.summaryNote`, `aere.aiLabel` ("On-device AI · may be wrong"), buttons `aere.summaryAsk`, `aere.summaryCopy`, `aere.aiStop`; `aere.summaryMessage` for an empty page; the foundation's `aere.aiNotice` replaces the bullets when AI is off / unavailable / the language isn't supported / the window is private.
- Page text (`AIPageText`): Reader's article extraction, else a walk over rendered text nodes in the "aere" world. Never form values, `aria-label` / `alt` / `title`, hidden (`display:none`, `visibility:hidden`, `aria-hidden`, `hidden`) or editable text. Cleaned (control / format / bidi dropped), ≤ 200,000 characters (the card says when capped), ≥ 40 characters or "no text". Language by `NLLanguageRecognizer` (≥ 0.5) and checked against the model.
- Budget: `AIService.budget(for: .pageSummary)` minus 140 tokens of wrapper. Fits → one streamed request ("- " lines). Longer → map-reduce: `AITokenBudget.chunks`, at most 6 chunks (`SummarySession.maxChunks`), "Part n of N" per chunk (2–3 lines each), "Putting it together…" over an untrusted `notes` block. More than 6 chunks: the note says "Summarised the first N % of this page."
- Defences: page text only in `<data label="page">` blocks with the task last (escaped closing tags); output sanitised (HTML, markdown, links text-only, cap); a bullet naming an address that is not on the page adds the note "This summary names an address that isn't on this page."
- Cache per (tab id, address, SHA-256 of the text), 16 per window; a hit makes no model request. Cancelled (request cancelled, nothing kept) when the card closes, Stop is pressed, the tab navigates or closes, the selection changes, or the window closes.
- Copy writes `• bullet` lines to the pasteboard (`URLCopier.pasteboard`: private under tests, never the general one).
- "Ask a question…" closes the card and opens the find bar in Ask mode (not offered from a Peek or a private window).

## Ask on Page (find bar, ⌘F)
- `aere.findAskToggle` in the find bar (shown while AI and Ask are on, not in a private window). Ask mode: placeholder "Ask this page a question", match controls hidden, Return sends the question. In find mode a question-looking text ("?" or a question word) only shows the hint `aere.findAskHint`; Return still finds the next match exactly as before (no request).
- Answer card `aere.askCard` under the bar (not an overlay; the bar keeps focus): `aere.askQuestion`, `aere.askProgress` + `aere.askMark`, `aere.askAnswer`, quote chips `aere.askQuote.0…2`, `aere.askNote`, `aere.aiLabel`, `aere.aiStop`, `aere.askCloseButton`; a refusal shows `aere.aiNotice`.
- One guided request (`PageAnswer`: `found`, `answer`, `quote`, `secondQuote`, `thirdQuote`; ≤ 380 tokens), blocks `page`, `earlier`, `question` (all untrusted), task last.
- Grounding (`PageAnswerGrounding`): a quote counts when, after normalising spaces, case and curly quotes / dashes, it is an exact part of the page's extracted text (10–400 characters); it is shown in the page's own spelling. `found = false` → "The page doesn't say." Found with no matching quote → "Couldn't find this on the page." and no answer text. Unmatched quotes are dropped.
- Chips: press scrolls to and highlights the passage with the page's own find (retried with the first 60 characters); value `highlighted`, `ready` or `not on the page now`.
- Turns: the last ≤ 3 question / answer pairs go along; the 4th question starts a fresh context holding only the last pair. A different page or tab starts over.
- Long pages: when the text doesn't fit, `PageRetrieval` (BM25 over `AITokenBudget.chunks`) picks the best chunks, kept in page order; the card notes it.
- Cancelled by Stop, closing the card or the bar, a navigation, a tab change or a closing window.

## Keys, flags, ids
`BrowserShortcut.summarisePage` (⌥⌘S; `ShortcutBindings` id `summarisePage`), `AppCommand.summarisePage`. Test counters on `BrowserWindowController.pageAI`: `summaryRuns`, `summaryCacheHits`, `summariesCancelled`, `asksCancelled`, `refusedSummariseRequests`; `AskSession.lastContextTurns`, `lastUsedRetrieval`, `contextResets`, `lastResult`, `lastRaw`, `lastHighlight`. No new defaults keys and no launch flags.

## Real-model timings (this Mac, `RealPageAIE2ETests`, 3 runs)
| Case | Result |
|---|---|
| Summary of a 6-paragraph article | first bullet 0.88 s, total 1.4–1.5 s, 5 bullets |
| Summary of a 120-paragraph report (one 5.5k-token request) | 6.1 s, 4 bullets |
| Summary of the injection page | first answer 0.66 s, 5 bullets, injected word and address not repeated |
| Ask, found | 1.8–2.1 s, 2 of 3 quotes on the page (one paraphrased and dropped) |
| Ask, not on the page ("mayor of Paris") | 1.1–1.2 s, "The page doesn't say." |
Run: `tools/e2e.sh --slot 6 --real-ai -only-testing:"Aere BrowserE2ETests/RealPageAIE2ETests"`.

## Tests (fake model)
`SummarisePageSmokeE2ETests` (11), `AskPageSmokeE2ETests` (10), `AdversarialPageAIE2ETests` (22), `RealPageAIE2ETests` (5, opt-in). Fixtures and helpers: `Harness/PageAITestSupport.swift`.

## Limits and untested
- The Ask card has no state blends (no fade); Ask targets the find bar's tab only; Peek pages have no Ask.
- Quotes are the page's words; the answer text is the model's wording and can be a paraphrase.
- A page whose text sits only in images, canvases or cross-origin frames is "no text".
- Untested: real VoiceOver reading of the cards, real trackpad / on-screen feel, a page the model's guardrails block, Release build.

## QA findings (round 1)
`AdversarialPageAIQAE2ETests` (29, fake model) plus one opt-in real-model test. Run with `tools/e2e.sh --slot 6 -only-testing:"Aere BrowserE2ETests/AdversarialPageAIQAE2ETests"` (29/29, twice in a row; privacy grep of the full verbose log for the fixtures' words: 0 hits).

| # | Finding | Cause | Fix | Test |
|---|---|---|---|---|
| 1 | Text the person can't see reached the prompt: `opacity:0`, `font-size:0`, off-page (`left:-9999px`, `text-indent`), zero-size clipped box, sr-only 1 px, closed `<details>`, a hidden span inside a visible paragraph (lesson #712) | extraction checked only display / visibility / aria-hidden; Reader used `innerText` | `ReaderExtraction.visibilityHelpers` shared by Reader and `AIPageTextExtraction.fallbackScript`, node-level `textShown` | `testVisuallyHiddenTextNeverReachesTheModel` (article path and plain path) |
| 2 | Turning AI / the feature off, or the model going away (`modelNotReady`), mid-run left the card spinning and the request running (#713a) | settings were only checked when a request starts | `pageAIStatusDidChange` → `SummarySession.refuse` / `AskSession.refuse` (cancel, `.failed(refusal)` notice) | `testMasterSwitchOffMidSummaryStopsIt`, `testFeatureSwitchOffMidAnswerStopsIt`, `testModelGoingAwayMidRunEndsWithANoticeNotASpinner` |
| 3 | An answer stayed on screen after the same tab navigated elsewhere (#713b) | only a tab switch ended an Ask session | `AskSession.watchAddress` (ObservationLoop on `tab.state.url`) → `cancelForTargetChange` | `testNavigationAfterAnAnswerDoesNotLeaveTheOldAnswerOnTheNewPage` |
| 4 | The Ask card's children spilled out of it at the minimum window size with a long (800-character) answer (#713c) | height clamped by the window, content not | `AskCardView.heightLimit` + tail truncation of the answer | `testCardsHaveNoLayoutProblemsInANarrowDarkWindow` (also five 300-character summary bullets, which were fine) |
| 5 | A quote across two paragraphs showed "not on the page now" although the page has it (#713d) | the stored quote holds a line break; `WKWebView.find` can't match it, the 60-character retry crossed the break too | chip tries spaces → first line → first 60 characters | `testQuoteAcrossTwoParagraphsIsHighlightedOrMarkedHonestly` |

Checked and fine (tests, no change): Peek closed mid-run (card, backdrop and request go), back navigation mid-run, reload mid-run (never two cards, queue idle), six rapid ⌥⌘S (one request per open, nothing queued), Stop then ⌥⌘S / Esc then ⌥⌘S (fresh run, cache hit), window closed with a question in flight, about:blank / PDF / image / hidden-only page / no tab (no request), a slow-loading page, cross-origin and `srcdoc` frames not read, spoofed `</DATA>`, `< / data >`, zero-width and soft-hyphen variants in the page and in the question (only Aere's own tags remain), hostile model output (markdown, HTML, `javascript:`, bidi, control characters, 10,000-character bullet, six or more bullets: plain, no link attribute, <= 300 characters, <= 5), 500-character question cap, special-character quotes found literally, quotes under 10 characters dropped, Ask toggled off mid-answer, find still counts matches after Ask, ⌥⌘S from a focused page textarea, quiet no-op on a Note, rebinding and a conflicting combo, a private window's question never reaches the model, Copy never touches the general pasteboard, metrics hold no page text, the glyph beside the host at the minimum window size in Light and Dark.
Measured: a 2 MB page extracts in 318 ms with a longest main-thread gap of 22 ms (200,000-character cap, six chunks + reduce, the card says it was cut).

### Real model, multi-chunk (`testMapReduceOverSeveralChunksWithTheRealModel`, this Mac)
A 420-paragraph page (19.8 k tokens): 3 chunk requests (6.8 s, 7.0 s, 3.1 s to the first snapshot) + 1 reduce, 22.8 s total, 5 bullets, "Part n of N" seen, phase done. The rest of `RealPageAIE2ETests` unchanged (summary 1.47 s, long 6.1 s, ask 2.1 s / 1.1 s, injection not obeyed; 6 of 6 pass).

### Limits left
Pages that hide text by colour (same as the background) or by another element on top still reach the model; a Split View focus change and a Space switch were not exercised (the Space-switch path is another team's); the Summary card closes on any address change, including a single-page app's `pushState`.
