# Light and dark pages

Settings ▸ Appearance ▸ Look is System, Light or Dark, for Aere's windows and for web pages. "Websites match" (on by default) shows pages made in only one look in Aere's. Site Settings, the View menu and the Command Bar have "Dark Appearance for This Site", which turns one site to the other look and back.

Code: `Features/PageLook/PageLook.swift` (which look, when) and `PageLookScript.swift` (the page script).

## Which look a page gets

1. The site's own answer: `site_settings.force_dark`, 1 dark, 0 light. An answer that equals what the site gets anyway is stored as nil, so the site follows Aere again. It is the person's own word, so it wins over the page's, too (below).
2. Aere's look, while "Websites match" is on.
3. As its makers drew it. Also for sites on this Mac (`localhost`, `*.localhost`, `127.*`, `0.0.0.0`, `::1`) without an answer: whoever builds a page wants to see its real colours.

Changes are live, without a reload. That includes macOS changing its look while Look is System.

## How

| Page | Light wanted | Dark wanted, macOS 27.3 on | Dark wanted, older macOS |
|---|---|---|---|
| Has both looks | `prefers-color-scheme` | `prefers-color-scheme` | `prefers-color-scheme` |
| Only the wanted look | left alone | left alone | left alone |
| Only the other look | Aere's script | WebKit's Adaptive Dark Mode | Aere's script |

**Adaptive Dark Mode** is the engine behind [Safari 27.3's setting](https://webkit.org/blog/18541/introducing-adaptive-dark-mode/) of that name. Aere switches it on per web view through `_features`, key `AXCustomColorModeEnabled`. It only darkens. It also darkens in a light window, so Aere switches it off whenever dark isn't wanted.

It makes words bright enough only on a ground painted by a block inside `body`. Measured on macOS 27.3: a `#22e` link right on the page's own ground comes out as `#4040f3` on `#1f1f1f`, 2.5 to 1; in a block with a ground, 4.5 to 1. Only strong blues are that dark. A darker blue is turned into a lighter one (`#00a`: 4.7 to 1), so the script writes such links in `#00a` (`help` and `lift`, mode "lifted"), and looks again when a class or a style sheet changes. Visited links keep their violet, and under the pointer a link has the page's own colour. The second thing it helps with is dark icons cut out of a block by a CSS mask (Wikipedia): WebKit takes their ink for a ground that is dark already (`isDarkIcon`). Only small ones, so a masked photo or a shade over one isn't turned over, and they are looked at again when their button is pressed, pointed at or done fading. The third is the shade behind a dialog: WebKit turns see-through black under half (0.495 yes, 0.5 no) into see-through white, a fog over the page (`shadeMark`). White icons laid over a shade from beside it (a photo's close button) come out dark, so they are turned back (`lightIcons`); words and what is inside the shade WebKit gets right. What didn't work: a nearly clear ground (WebKit counts it from 20 percent on), `background-clip: text`, `-apple-color-filter`. A full ground on the link works too, but covers what is behind it (the line above, a tab's moving pill).

**Aere's script** uses WebKit's own colour filter (`-apple-color-filter: apple-invert-lightness()`, from Mail's dark mode; `_features` key `ColorFilterEnabled`). It is inherited and applied to each colour as WebKit draws it: lightness turns over, hues stay, pictures aren't touched, and the page can't see it in its styles.

- One rule on the root turns the page. What must not turn is marked `data-aere-look`: a ground that already fits, a brand's button, words on a photo. Logos in ink that would vanish are turned or outlined.
- Pictures behind the words: one on `html` or `body` with a dark ground under it gets a veil in that ground's colour (`veil`), an empty wide block with a picture that ends before the page does, or a fixed one behind it, is made faint when the page's words lie over most of it (`isBackdrop`), so a photo opened over the page or a banner isn't. Steam's store has both. A page with a picture and no colour under it stays as it is.
- Glaring words (`#ff0`, `#cf0`) are as light with their lightness turned over, so they are darkened too (`isPale`). Only where their ground turns light.
- A clear header lies on something that isn't its parent: the script looks what is under its middle (`standsOnKept`), and again after scrolling when it is fixed or sticky. Discord's menu icon.
- The pixels of an icon drawn as a CSS background can't be read. The icon of a button gets an outline, as long as there are only a few alike (`isIcon`): emoji, stars and flags look worse with one.
- Some pages style their root in every frame or add style sheets all the time: what is marked is looked at again at most every 0.4 s (`isTime`), and what is new comes first.
- It decides before the first frame by the colour the page is painted on (the root's, body's, or that of a block that holds the whole page), and again when the page has loaded or uses its own theme switch. Dialogs and a dark first screen don't count.
- Constructed style sheets, because a page's Content-Security-Policy can block a `<style>`.
- `@media screen` only, so printing stays as the site made it.
- At most 6 ms of work per frame. It runs in the isolated `aere` world, in every frame; frames report themselves (`frameSaidHello`), so a change reaches those of other sites too.

**No white flash:** the view's under-page colour is dark from the navigation decision until the load ends (`PageLook.cover`).

## On the iPhone

The same choices with the same rules (`PhoneAppLook.swift`, `PageTurning.swift`), but an app for the App Store may only use what Apple documents, and both of the Mac's switches (the color filter, Adaptive Dark Mode)
are WebKit's own. So `PhoneLookScript` shares the Mac's script, which decides what is turned, and swaps the parts that paint (`//<name>` … `//</name>` in `PageLookScript`):

- The root gets `filter: invert(.93)`, for light `invert(1)`: the whole page turns, whatever a site adds later. On the root a filter doesn't move what is pinned to the page's edges, as it would on any other element.
- Pictures, videos and frames get the exact opposite once more and look as they were. A frame turns its own page.
- Greys are right by that. A color would come out as its opposite, so the script writes down the one that comes out right (`data-aere-look-dye`, one word for each color). A dark header or a brand's button on a light page is dyed too, and so stays as it was made.
- The page tells the app that it is turned, and what color it stands on, before it is drawn. Around a page that will be dark it is dark from the start.
- What lies outside of the root's filter, measured on iOS 27.3: the areas behind the clock and the app's bar, where WebKit goes on in the `background-color` of a fixed or sticky bar at the edge. So such a bar's color is the one that is seen, and the one to be drawn lies over it as a gradient (`barFor`; the app's other scripts ask `__aereDrawn`). A page without any ground gets one. Open dialogs and popovers of the browser's own kind (`showModal()`, `popover`) get the filter themselves.
- With a filter on the root WebKit also draws bars that a site keeps right outside of the page's edges. They are clipped until they come in (`edges`, `data-aere-look-away`).
- WebKit keeps the color it read from a clear bar at the page's lower edge for as long as the bar is there, also when the page turns live. So such a bar is hidden for two frames, 0.6 s after the change (`blink`; bankofamerica.com's offer).
- A shade behind a dialog stays dark, a plain black button on a white page turns so that it stands out, thin boxes that make a cross or a menu's lines are ink, a logo with dark ink and a color turns with its hue kept. What the page moves still moves: only fades of colors go (`motion`).
- Before the first page the web view is see-through on a dark ground: WebKit draws its first, empty page in white.
- Paper stays paper: a PDF is made of the page as its makers drew it, and the rules are for the screen only, so printing isn't touched.

## What was tried or turned down

| Way | Why not |
|---|---|
| A bundled extension (Dark Reader, MIT) | It rewrites every style sheet in script: about a third slower in Speedometer in one published Chrome test. Its light mode doesn't turn dark sites light |
| `filter: invert()` on the root (Aere before) | A second picture of the whole page, poorer text, `position: fixed` breaks, frames stayed light |
| On the iPhone: SwiftUI's `.colorInvert()` on the web view | Fixed bars and the edges come out right by themselves, but in a swipe back WebKit's picture of the other page gets the wrong look: white in the dark, and the other way round |

## Pages that ask to stay as they are

`color-scheme: only light`, in a style or in `<meta name="color-scheme">` (apple.com), and `only dark`:

- Without an answer for the site they are left alone, whatever Aere's look is (`declares`). The page's script tells the app (`keeps`), unless it is painted in the other look all the same, so the switch in Site Settings says what is on the screen, and a press on it asks for the other look, not for the one the page has already (`PageLook.isDark`, `choose`).
- With an answer they turn like any other page: the script gets `CHOSEN` beside `ON`. Under Adaptive Dark Mode, which leaves such pages alone too, the root says `color-scheme: light` for as long, without the "only" (`PLAIN`).
- Adaptive Dark Mode is off for such a page while it stays light (`wantsAdaptive`). Measured on macOS 27.3: "only light" keeps WebKit from changing the page's own colours, but not from using dark ones where the page has none. A page that paints itself white and gives its words no colour had white words on white, and one that paints nothing (bankofamerica.com) was dark further down. The page stays as it is until the next one is there, and the next page of the same site is expected to ask for the same until its script has told.
- On the iPhone the same: Look ▸ Dark in "…" turns them, System leaves them.

## Three traps

- A tab that a page opens gets its opener's configuration with the very same `WKPreferences`, so it gets a copy (`separatePreferences`).
- Until schema v33 `force_dark` 0 meant "not forced". v34 clears those answers, or they would now force light.
- WebKit brings a page back from its history cache as it was last drawn, also when Adaptive Dark Mode was switched meanwhile. In a tab where it was, a back or forward commit switches it to and fro (`didCommit`, lesson 2428).

## Known limits

- A page that says `color-scheme: only light` (apple.com) stays light while Aere is dark: its makers asked for that. Frames of other sites in it stay light too where Adaptive Dark Mode makes the dark look, and turn where Aere's script does. An answer for the site wins over it.
- The answer is for a whole site. Where only some of its pages say "only light", switching Dark on and off on one of those forgets an earlier Light for the others too.
- On the iPhone, bankofamerica.com turned back to light far down the page keeps a black strip behind the app's bar. Seen in the simulator, cause not found.
- Aere's script leaves some things alone on purpose: pages whose background is only a picture, players in a frame, and what is inside a text editor (its marks would be saved with the text), so a dark code block there turns light.
- A block that holds a whole page and has a picture of its own (Discord's home page) stays as made, with everything in it.
- Violet links right on the page's ground stay a bit dark under Adaptive Dark Mode: only blues are helped.
- Pages drawn on a canvas (documents, maps) keep their colours. A wide canvas that takes no clicks is decoration (YouTube's ambient light) and is turned with the page.
- A clear header has one look at a time: half over a dark picture and half over the page, it takes the look of what is under its middle.
- Export as PDF shows what is on screen (on the iPhone the page as it was made).

## Tests

iPhone: `LookTests` in `phone/BrowserKit` (the rules, and a page really turned, on a strict site); `tools/phone-pages/look.html` for the simulator (bars that slide in, buttons, lines). Mac: `PageLookUnitTests`; `SiteForceDarkE2ETests` (per site), `SiteForceDarkByScriptE2ETests` (both directions, without Adaptive Dark Mode); real sites, opt-in: `RealSiteMediaDarkE2ETests/testRealPagesTurnToTheOtherLook`. `PageLook.hasAdaptiveDarkMode = false` shows what an older macOS gets.
