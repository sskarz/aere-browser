# iPhone apps after the change: tried on the simulator

Mac mini, 2026-12-24, simulated iPhone Duo, iOS 27.3. Code: 4025561c, plus a small remote control for the test that is not committed
(it opens addresses, picks tabs, scrolls). Signed ad hoc, Debug. Tabs were real sites over the network, not the demo.
`open-wide`: open, wider than tall. `open-tall`: open, taller than wide. `closed-side`: strip at the left, `closed-side2`: at the right.

## Wrong

1. **`agents-first-closed-up`: the first run of Aere Agents hides its text.** "Aere Agents" breaks into two lines beside the strip, and the end of
   "Read, answer and steer the agents on your Mac." is behind the black button. On main (`before-ag-first-closed-up`) it is one line and nothing is covered.
   `firstrun-browser-closed-up` and `-open-wide` break the title in two as well; there nothing is covered, but the button is close to the text.
2. **`icons-favorites-closeup`: YouTube's icon is a blur, X's has jagged edges.** Both are small icons drawn larger. YouTube's tile stays a blur after its page
   was opened (`fav-opened`): the phone is sent on to m.youtube.com, the sharp icon is kept for that address, and the tile asks for www.youtube.com.

## Worth a look, maybe as wanted

- **`page-*-open-tall-github.com`: the clock lies on the page as before**, side by side in its pill on the black header. iOS has no strip in this pose (nor in Settings).
- `darksite` (linear.app on a light phone): white strip beside a mostly black page. The site has a white banner and white edges, so its ground is white. `darksite2` (spacex.com) has a black strip.
- `page-*-ycombinator`: the page is light grey, the strip white. The site's own ground is white.
- `icons-*`: the chosen row's mark has a darker stamp than the others (GitHub, SpaceX). Apple's and Wikipedia's marks are small in theirs: the sites' icons have wide margins.

## Right

| Pictures | What they show |
| --- | --- |
| `page-light-*`, `page-dark-*` closed-up, open-wide | Clock, Wi-Fi and battery one below the other, readable. The page ends beside the strip. No empty band at the top or bottom |
| the same, closed-side, closed-side2 | The page ends beside the strip, left or right. iOS shows no clock here at all |
| `scroll-down`, `scroll-down2`, `scroll-up` | Real swipes. The strip stays white (measured at three heights in each picture); the bar gets small and comes back |
| `menu` | Stays beside the strip |
| `tabs-light`, `tabs-dark`, `side-tabs` | The panel ends at the strip, clock readable. In the dark the thin line along the strip is even and goes down to the bottom |
| `search-light`, `search-dark`, `side-search` | The panel ends at the strip, nothing under the clock. The keyboard, iOS's own, runs across |
| `error-light`, `side-error` | Same paper in the strip |
| `fold-open`, `fold-closed` | Unfolded and folded with a page open: page and scroll position stay (900 pt before, open, and after) |
| `readme` | https://raw.githubusercontent.com/torvalds/linux/master/README opens, also after quitting with that tab selected. **On eff04323 the app ended there, and again at every start** (URLComponents.scheme, TabPage.swift:573) |
| `icons-light*`, `icons-dark*`, `guess*` | 22 tabs that were never opened: all have their site's icon but example.com, which has none and keeps its letter. So do a text page and a missing site |
| `restart-4`, `restart-tabs` | After quitting: the mark in the bar is there in the first picture that shows the bar, the rows in the first of the tabs |
| `agents-light-home`, `-project`, `-chat`, `-ask`, `agents-dark-chat` | Title and Stop are there in all four poses, nothing under the clock, no large gap |
| `agents-sb-1` to `4` | Swipe back from a project, twice |
| `before-*` | The same with main's code (169dc654) |

Numbers on web pages, right as measured before: insets right 84 (closed-up, open-wide, closed-side2), left 84 (closed-side), none (open-tall). Top 0, except open-tall
on Wikipedia: 82.

## Not tried

- **A regular iPhone.** The first try on an iPhone 17 Pro showed only the empty start page: the Mac was too busy.
- A tab whose icon wasn't found as a guess and then is when its page opens: all of the sites tried gave theirs at once.
- The network off while starting again. Half open. Right-to-left. Large text. A real iPhone Duo. The Mac app's unit tests.
