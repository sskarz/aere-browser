# Real-site tests and the control audits

Two ways to find what fixture pages hide: opt-in tests on real public sites, and audits that press every setting and card. The list of features to try by hand is [playtest/feature-inventory.md](../playtest/feature-inventory.md). The old table of every control and its test (2026-12-03 to 12-05) is in this file's Git history; most test names in it are gone.

## Real sites

```bash
tools/e2e.sh --slot 2 --real-sites -only-testing:"Aere BrowserE2ETests/RealSitesE2ETests"
tools/e2e.sh --slot 2 --real-sites -only-testing:"Aere BrowserE2ETests/RealSiteRenderingE2ETests"
tools/e2e.sh --release-checks      # the ones marked [release] in tools/e2e-expectations.txt, before a release
```

`--real-sites` only sets `TEST_RUNNER_AERE_REAL_SITES=1`. Without it every such test skips, so the default suite never touches the internet. Other opt-in classes use the same switch: find them with `grep -rl AERE_REAL_SITES "Aere BrowserE2ETests"`.

### Rules

- **Read only.** No sign-ins, accounts, purchases or real downloads.
- The only forms used are a site's own search box, with "WebKit" or "macOS".
- Cookie banners are never accepted.
- One or two loads per site per test.
- Network trouble and bot checks ("Just a moment…", "Access denied") are skips with a reason, never failures, and are never worked around. A bot check gets 20 s to clear by itself.
- `RealSitesE2ETests` and `RealSiteRenderingE2ETests` never download EasyList or EasyPrivacy; blocking there uses the built-in list and rules typed into the card. The real lists have their own opt-in test, `RealAdblockE2ETests`.
- Every bug found gets a fixture test in the default suite (`PageRobustnessE2ETests`).

### What they check

`RealSitesE2ETests` (`Suite/`): search with the engine chosen in Settings, typed addresses with typos, a site's own search box with real keys, link / back / forward / reload, Peek and Expand, find / zoom / Reader on a long article, a public video in Now Playing and the mini-player, blocking on and off, a hibernated page that wakes at its scroll position, pinned sites after a relaunch, and a private window that leaves no history. Timings are printed as `M10-METRIC` lines, snapshots are `/tmp/aere-e2e-snapshots/m10-*.png`.

`RealSiteRenderingE2ETests`: GitHub in every layout state (sidebar collapse and expand, window smaller and larger, dragged sidebar width, Space switch and back), GitHub with the dark look, and two sites in Split View. In each state the web view fills its pane, `innerWidth` / `innerHeight` equal the view's size, `scrollWidth <= innerWidth + 1`, and the page is not blank. Each check prints an `M10-RENDER` line; snapshots are `render-<site>-<state>.png` in the slot's folder. Until 2026-12-15 it ran on 12 sites.

### Results

- 2026-12-03, `RealSitesE2ETests`: 24 of 24 on Wikipedia, MDN, GitHub, Apple, BBC News, YouTube, DuckDuckGo, StackOverflow, Google Fonts, get.webgl.org and OpenStreetMap. Most pages settled in 0.3 to 1.5 s; Apple took 10.7 s (large pictures) and StackOverflow 5.9 s (a Cloudflare check). A sleeping Wikipedia article woke in 0.23 s at the same scroll position. These are not benchmarks.
- 2026-12-04, `RealSiteRenderingE2ETests`: 17 of 17 on 12 sites. No page was laid out for a wrong width.
- What they found and what was fixed: Reader showing hidden lists and infoboxes (#94), a shortened address that hid the site's name (#95, #97), ⌘. ignored right after a load began (#96), the × of a pinned tab's split pane (#98), and a sidebar handle that stayed behind after a collapse (#430).

### What the sites do, not Aere

- Wikipedia has a minimum width of about 537 px, so a narrow Split View pane scrolls sideways.
- YouTube signed out and get.webgl.org are nearly empty; the blank-page check needs a lower threshold there. get.webgl.org has no `<title>` (#100).
- BBC News made no request to the listed tracker hosts even with blocking off, so only "blocked: 0" is proven there.
- Wikipedia's links are absolute (#99). A muted YouTube video is paused by WebKit when its page is hidden (#101, #432). StackOverflow needs time for its bot check (#102).

**Not covered:** sites behind bot walls, sites that need a sign-in, real frame rates, a window that is in view while it moves.

## Control audits

`Suite/AuditsE2ETests.swift`, in the default suite:

- Settings controls are pressed, the session is relaunched, and the value must have stuck.
- Settings and every card are walked in Light and Dark (`layoutProblems`). It flags a single-line label narrower than its text, a wrapping label shorter than its text, a button narrower than its title, and a control outside its parent. It measures a button's title itself, because intrinsic sizes include padding and gave false findings.
- Controls that no feature test presses are pressed the way a person would: sidebar buttons, close and forward buttons on cards, context menus, the permission card.

Shortcuts are sent as real key events from a focused page field, and nothing may be typed into the page: `Features/ShortcutsE2ETests*.swift`.

**Never pressed, on purpose:** the minimize button (it would animate into the Dock of the Mac the tests run on). Close Window acts on the key window, which the test app never has; only the menu item's presence is checked.
