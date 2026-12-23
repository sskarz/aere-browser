# Speed and power, second round (2026-12-23)

The owner asked for every area where Aere is behind to be looked at. Seven code readings (power, new tabs, tab switching,
Speedometer, page loads, wakeups, the benchmark itself) came first. This page keeps what they found, what was changed, and
what is still a guess. Numbers from the Mac mini are added once they exist.

## Changed

- **Page rules are filed by site** (`SiteRuleIndex.swift`). Before each page load, and again for a new tab, every scriptlet,
  extended hiding rule and `@@` exception of the filter lists was tested against the address on the main thread. They are
  now filed under the sites they name, off the main thread, whenever the lists change; a page tests only its own site's
  and those that name no site. Until the index is ready every rule is tested, with the same result.
  Checked off the Mac (Linux, Swift 6.2, the current uBlock, EasyList, EasyPrivacy and AdGuard lists, 14,500 rules): the
  same rules on 6,869 hosts and 4 addresses each; 6.0 + 3.6 + 1.6 ms per page became 0.3 ms. With the default lists the old
  matching took about 4.5 ms on that machine.
  One intended difference: an address with a user name (`https://example.com:x@other.site/`) no longer counts as
  example.com for an exception (once the index is there).
- **A web process starts when the Command Bar opens for a new tab** (`WebKitTabEngine.prewarmForNewTab`). Each tab has its
  own process pool (lesson #263), so every new tab started a process after Return. The bar's process waits up to 30 s for
  a page, is taken by the next web view, and isn't started while memory is short.
- **The benchmark's keys come from one process** (`bbtool alternate`). It used to start a helper for every key press, which
  cost more CPU than the switch it asked for, and gave about 1.6 switches a second, not 2.
- **The power suite measures the keys alone** (`switch-none`: Shift at the same pace, before and after), idles before and after, and keeps every
  chip power sample. `tools/bench/chip_power.py` compares each browser with its own idle.
- **Tab timings also have `fullMs`**, the frame where the fade is over. `ms` is the frame where the page's pixels first
  read as its colour, partway through a fade.

## Trial switches

`probe-switches.patch` (never merged) adds `--perf-off=` to a throwaway build. It has the ones of the first round, and:

| Switch | Off means |
|---|---|
| `warm` | no process started for the Command Bar |
| `siterules` | every page rule tested, as before |
| `swipe` | no `wheel` listener in pages: Speedometer may pay for it, because WebKit keeps event regions for pages that have one |
| `dropview` | the last page stays in the window, hidden, for up to a minute instead of being taken out |

`round2.sh` runs new tabs (`warm`), tab switches (`dropview`, with Chrome and Safari beside), Speedometer (`swipe`,
`blocking`, with Safari beside, Aere's data kept) and power (Aere, Chrome, Safari, then the other way round).

## What the readings found, not acted on yet

- **Tab switching.** About half of Aere's switches are as fast as Chrome's; the others lose about 50 ms inside WebKit, which
  lets a hidden page's process rest and waits for it again when its view returns to the window. `dropview` tests a way
  around part of that.
- **Power while switching.** Beyond the fade and the rounded corners (0.09 W together) no large drawing cost was found. Most
  of the gap of December 22 was gone the night after with the same code, so it may have been the order of the runs. If
  switching costs less than 0.1 W more than Chrome's with the keys taken off, there is nothing left to look for.
- **Page loads.** Beyond the rule matching: a new tab's pool has no spare process for the first cross-site move, and
  certificate checks pass through the main thread. Both need private WebKit settings, so the owner decides.
- **Wakeups.** About 2 mW is at stake. Left alone.

## Corrections to the first round's numbers

- "Twice a second" was about 1.6 switches a second, and the row was mostly the key helper. Don't quote 1.74, 1.01 and
  1.15 W for switching, nor 0.79, 0.50 and 0.46 W for scrolling: they are above one shared idle reading, not each browser's own.
- `ri_energy` leaves out what a browser makes WindowServer and the GPU do, so "Aere's own processes used the least" says
  little about battery.
- The new-tab row (153 ms) is the frame where the page's colour is first seen. Every tab time carries about 55 ms of screen recording delay, in every
  browser.
- Tab switch: Aere's median 87 ms came from tries between 58 and 166; Chrome's 69 moved by 7. Quote the spread with it.
