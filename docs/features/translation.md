# Translate pages on this Mac

A page in another language is translated in place with Apple's Translation framework. Layout and links stay, Show Original brings back the exact original, and no page text leaves the Mac.

## How it works now

Files are in `Features/Translation/`.

### Which language a page is in

`PageTranslationManager` looks once per document, after the page has loaded.

- A valid `<html lang>` counts. Made-up codes such as `xx` don't (#146), and withdrawn codes are mapped to today's.
- Without one, `NLLanguageRecognizer` reads up to 4000 characters of visible text, off the main actor (#137), without words that hold a digit (#143). It needs at least 20 letters and a confidence of 0.5.
- When the declared language is the person's own, a text of 200 letters or more that is recognised with 0.9 as another language wins. Many sites ship one template's `lang="en"` everywhere (#147).

### When it is offered

The glyph over the address pill shows when the page's language is neither the preferred one nor the chosen target, or while the page is translated. When there is little room it stays and the other page tools fade (#144). View ▸ Translate Page / Show Original and the Command Bar do the same.

The card (`aere.translateCard`) has the target, the state, "Always translate <Language>", Show Original and Translate. Always-translated languages are listed, with Undo, in Settings ▸ Websites & Extensions.

### Changing the text

`TranslationPageScript` runs in the isolated `"aere"` world, main frame only. It takes text with letters, and the `title`, `alt`, `placeholder` and `aria-label` attributes.

- **Left alone:** code, `pre`, scripts, form values, anything editable, `translate="no"`, class `notranslate`, and an `<option>` without a `value`, because its text is what the form sends (#145).
- Ids and originals stay in the isolated world. Only text is written, so the page finds no marks and an answer with markup stays text.
- Batches have at most 120 strings or 4000 characters. A text that the page has changed meanwhile is not overwritten. An empty answer keeps the original (#148).
- A failure in the middle puts every original back.
- Added and changed text is picked up every 250 ms, at most 400 items or 40 000 characters at a time. A big added part is sent over several rounds (#138).
- **Caps:** 30 000 strings or 600 000 characters in the first pass, and the card says so when it stops there (#149); 20 000 later strings per page; no single text over 20 000 characters.

### Leaving the page

A new page ends the job. Only "Always translate" starts the next one. A page that comes back from the back-forward cache is put back to its original there (#140).

### The translator

`PageTranslator` has two implementations. The sessions and the languages' names are in `AppleTranslation.swift`, which the [iPhone browser](iphone-browser.md) shares, as it does the page script.


- `AppleTranslator`: `TranslationSession(installedSource:target:)`, one session per pair. A download needs SwiftUI's `.translationTask`, so a tiny hidden view is added to the window for it, for at most 10 minutes. If the download is refused, the card offers Open Language Settings.
- `FakePageTranslator` in the test host and with `--ui-testing`. It can be told to be slow, fail, give wrong counts or empty answers. `--translation-target=<code>` sets the preferred language.

### Private windows

It works there. The target stays in memory, "Always translate" can't be switched on, and nothing is saved. Languages already on the list are translated.

## Limits

- **The real framework is never run by a test.** To check by hand: the download sheet, cancelling it, the time a real batch takes, its error texts.
- The picker offers 20 common languages and the preferred one, not the list of this Mac.
- One language per page; `lang` on single elements is ignored. A single-page app that changes its language without a new document isn't looked at again.
- Frames, shadow DOM and the page's `<title>` are not translated. `translate="yes"` inside `translate="no"` stays as it is.
- If a page makes a translated paragraph editable and saves it, it saves the translation. Chrome does the same.
- A page that reverts every change keeps the translator busy until the 20 000 strings are used up, or until Show Original.
- A tab in the background may be put to sleep in the middle of a translation; it wakes in the original.
- 50 000 text nodes in one block take about 15 s even with an instant translator, because every written batch lays the block out again. The main thread never stops for more than about 40 ms. Fewer, larger writes per frame would help.
- Not built: a language never to translate, a target per site, translating a selection.

## How it is tested

`Features/TranslationE2ETests.swift` and `+Size.swift`, always with the fake translator and pages from the fixture server. They compare `innerHTML` before and after, `FormData`, user edits and selections; a hostile page world; code point for code point text with emoji, accents and right-to-left marks; pages with 50 000 nodes and 5000 levels; rewriting pages; back, forward, sleep and closing in the middle; Split View and Peek. The menu's title is changed on the `NSMenuItem` itself, because SwiftUI only reads it when it rebuilds the menu (#141).
