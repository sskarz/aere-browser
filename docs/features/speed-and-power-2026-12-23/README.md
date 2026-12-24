# Speed and power, second round (2026-12-23)

The owner asked for every area where Aere is behind to be looked at. Seven code readings (power, new tabs, tab switching,
Speedometer, page loads, wakeups, the benchmark itself) came first. This page keeps what they found, what was changed, and
what is still a guess. The numbers are from the Mac mini (M5 Pro) on December 23.

## Results

| | Aere before | Aere now | Chrome | Safari |
|---|---|---|---|---|
| Tab switch, page first seen (median) | 84 ms | 64 ms | 67 ms | 98 ms |
| Range | 58 to 170 | 53 to 81 | 52 to 79 | 79 to 179 |
| Slower than 100 ms | 23 of 60 | 0 of 60 | 0 of 20 | 7 of 20 |
| Tab switch, fade over (median) | 116 ms | 96 ms | 67 ms | 98 ms |
| Speedometer 3.1 | 58.7 (December 22) | 61.5 | 61.4 (December 22) | 62.3, see below |
| Two switches a second, ad blocking on (one run) | 0.22 W | 0.21 W | 0.23 W | |
| Scrolling, ad blocking on (one run) | 0.30 W | 0.33 W | 0.32 W | |

- Every tab time carries about 55 ms of screen recording delay. The trial version gave the same picture (89 to 64 ms), and so
  did 20 switches each way with the last fix in.
- The watts are above each browser's own idle, and close enough to count as equal.
- Memory with two heavy tabs: about 17 MB more for the first minute.
- For about 50 ms after going back, a page can show its picture from when it was left (seen on a running clock).
- Speedometer: most of the gain is the first round's, and that Aere's ad lists were ready before the test began. Safari's
  three runs count as provisional: its page drew 30 frames a second, not 60.
- New tabs: no change this round (141 ms).

Chip power (`chip_power.py`), two runs each, Aere before the tab switch change and **with ad blocking off** (`round2.sh` starts
the power part that way); the screen itself isn't in it:

| | Aere | Chrome | Safari |
|---|---|---|---|
| Idle, window in view | 0.11 / 0.13 W | 0.13 / 0.11 W | 0.10 / 0.10 W |
| Scrolling, above its own idle | 0.33 / 0.27 W | 0.32 / 0.31 W | 0.41 / 0.40 W |
| Two tab switches a second, above the key presses alone | 0.21 / 0.20 W | 0.21 / 0.21 W | 0.41 / 0.43 W |

Aere is level with Chrome. macOS's own drawing (WindowServer) takes 76 to 78 ms of CPU a second while Aere switches and 50
to 52 for Chrome, probably the fade; it doesn't show in the chip's power.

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
- **The page left last stays in the window, hidden** (`WebViewHostContainerView.keepReady`). WebKit holds up the app for a
  page that comes back into a window until the page's process, slowed down while hidden, has drawn it
  (`WebPageProxy::dispatchActivityStateChange`); a page that was only hidden is shown at once. One page per window, for a
  minute at most; it goes at once when it loads something else, when the card changes size or shows a Split View, a
  Sketchbook or another Space, and when memory is short. An agent's page is never kept. Code that asks whether a page is on
  screen or free asks `shownWindow`, which is nil for a kept page.
- **The benchmark's keys come from one process** (`bbtool alternate`). It used to start a helper for every key press, which
  cost more CPU than the switch it asked for, and gave about 1.6 switches a second, not 2.
- **The power suite measures the keys alone** (`switch-none`: Shift at the same pace, before and after), idles before and after, and keeps every
  chip power sample. `tools/bench/chip_power.py` compares each browser with its own idle.
- **Tab timings also have `fullMs`**, the frame where the fade is over. `ms` is the frame where the page's pixels first
  read as its colour, partway through a fade.

## Tried and left out

- **A web process started when the Command Bar opens for a new tab.** The page drew its first frame 12 ms sooner, but the tab
  was there no sooner (141 ms with it, 141 and 146 without). Not worth a process that is often thrown away.
- **Pages without the swipe's `wheel` listener.** Speedometer 61.9 instead of 61.5. The back / forward swipe needs it.
- **No ad blocking.** Speedometer 63.1. That is what blocking costs there, after the work of December 9.

## Trial switches

`probe-switches.patch` (never merged) adds `--perf-off=` to a throwaway build. It has the ones of the first round, and:

| Switch | Off means |
|---|---|
| `siterules` | every page rule tested, as before |
| `swipe` | no `wheel` listener in pages: Speedometer may pay for it, because WebKit keeps event regions for pages that have one |
| `keep` | the page left last leaves the window at once, as before |

`round2.sh` runs new tabs, tab switches (`keep`, with Chrome and Safari beside), Speedometer (`swipe`,
`blocking`, with Safari beside, Aere's data kept) and power (Aere, Chrome, Safari, then the other way round).

## What the readings found, not acted on yet

- **Tab switching.** A switch to any page but the one left last still waits for WebKit as before.
- **Power while switching.** Level with Chrome, with and without ad blocking (above), so nothing is left to look for.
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
