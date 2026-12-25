# Light and dark pages

Settings ▸ Appearance ▸ Look is System, Light or Dark, for Aere's windows and for web pages. "Websites match" (on by default) shows pages made in only one look in Aere's. Site Settings, the View menu and the Command Bar have "Dark Appearance for This Site", which turns one site to the other look and back.

Code: `Features/PageLook/PageLook.swift` (which look, when) and `PageLookScript.swift` (the page script).

## Which look a page gets

1. The site's own answer: `site_settings.force_dark`, 1 dark, 0 light. An answer that equals what the site gets anyway is stored as nil, so the site follows Aere again.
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

**Aere's script** uses WebKit's own colour filter (`-apple-color-filter: apple-invert-lightness()`, from Mail's dark mode; `_features` key `ColorFilterEnabled`). It is inherited and applied to each colour as WebKit draws it: lightness turns over, hues stay, pictures aren't touched, and the page can't see it in its styles.

- One rule on the root turns the page. What must not turn is marked `data-aere-look`: a ground that already fits, a brand's button, words on a photo. Logos in ink that would vanish are turned or outlined.
- It decides before the first frame, by looking at nine points of the page, and again when the page has loaded or uses its own theme switch.
- Constructed style sheets, because a page's Content-Security-Policy can block a `<style>`.
- `@media screen` only, so printing stays as the site made it.
- At most 6 ms of work per frame. It runs in the isolated `aere` world, in every frame.

**No white flash:** the view's under-page colour is dark from the navigation decision until the load ends (`PageLook.cover`).

## What was tried or turned down

| Way | Why not |
|---|---|
| A bundled extension (Dark Reader, MIT) | It rewrites every style sheet in script: about a third slower in Speedometer in one published Chrome test. Its light mode doesn't turn dark sites light |
| `filter: invert()` on the root (Aere before) | A second picture of the whole page, poorer text, `position: fixed` breaks, frames stayed light |

## Known limits

- A page that says `color-scheme: light only` comes out mixed under Adaptive Dark Mode: its ground stays white, controls and frames turn.
- Pages drawn on a canvas (documents, maps) keep their colours.
- Export as PDF shows what is on screen.

## Tests

`PageLookUnitTests`; `SiteForceDarkE2ETests` (per site), `SiteForceDarkByScriptE2ETests` (both directions, without Adaptive Dark Mode); real sites, opt-in: `RealSiteMediaDarkE2ETests/testRealPagesTurnToTheOtherLook`. `PageLook.hasAdaptiveDarkMode = false` shows what an older macOS gets.
