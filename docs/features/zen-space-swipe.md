# Switching Spaces: swipe, wheel, click and command

How a window goes from one Space to another: the two-finger swipe, the mouse wheel, a click on a Space dot, and the Command Bar's "Switch to Space". All of them end in the same slide. The swipe's rules follow Zen and Gecko. Lessons: #203-#205, #470-#481, #510-#513, #620-#634, #660-#699, #886.

Related: [back / forward swipe over the page](history-swipe.md), [motion lengths and curves](faster-motion.md), [what else moves](smooth-transitions.md), [the sidebar itself](ui-fixes-sidebar-layout.md).

## Files

| File | What |
|---|---|
| `Features/Sidebar/SpaceSwipe.swift` | `SpaceSwipeModel` (pure rules, no AppKit), `SpaceSwipeTracker` (events to samples, haptic), `SwipeLog` |
| `BrowserShell/SidebarLayoutCommands.swift` | `handlePointerEvent`, `swipeStartRegion(at:)`, `swipeTarget(_:)`, the plain mouse wheel |
| `BrowserShell/SpaceSlide.swift` | `SpaceSlideController`: one progress value moves everything |
| `BrowserShell/SpacePreviewPreparation.swift` | Sidebar previews built ahead of the gesture |
| `BrowserShell/SpaceWarming.swift` | Neighbours' pages kept loaded; what the card brings in |
| `BrowserShell/WebViewHostContainerView.swift` | The card's push (`beginSpacePush` to `endSpacePreview`) |
| `Features/Sidebar/SidebarChrome.swift`, `Design/SpaceLookOverlay.swift` | The preview's chrome; the colour blend |

## Which Space is next

`swipeTarget(_:)` is the only answer: `(index + direction) mod count` (#680). Spaces form a loop, as in Zen. Fingers moving left go to the next Space, whatever the scrolling direction setting says (`fingerDeltaX`, #203).

| Spaces | Swipe |
|---|---|
| 1 | Rubber band, springs back, nothing switches |
| 2 | Both directions lead to the other one. It comes in from the side the fingers move toward. Going back through zero flips the side and rebuilds nothing (#682) |
| 3 or more | Last and first are neighbours |

A dot click or command slides by the order of the Spaces, not wrapped: from the last to the first, the first comes in from the left. A dot is a place, not a direction. No menu item, command or key says "next Space".

## Where a swipe may start

`BrowserWindow.pointerEventInterceptor` hands each scroll event to `handlePointerEvent` before any view sees it, so what lies under the pointer in the sidebar does not matter (#627). The place is read at `.began`, never at `.mayBegin` (#626).

| Region | Where |
|---|---|
| `header` | Traffic lights, toggle, navigation, while shown |
| `sidebar` | The column, or the floating sidebar while revealed |
| `outerEdge` | The window outside the page card's settled rect: the 8 pt ring, the card's shadow strip |
| `edgeStrip` | The 8 pt on the sidebar's side while it is collapsed and hidden |
| `agentPane` | The docked Agent pane. **Never** starts a swipe: its gestures scroll the chat |
| none | Everything over the page card (page, Split View, Sketchbook, note, find bar, notices): the page's, or the back / forward swipe |

- **Gate:** no overlay card (a Peek counts), no Command Bar (#204), no row pressed or dragged, not an incognito window's only Space.
- **Owner:** a gesture keeps the owner it began with, wherever the fingers go. One that began over the page is rejected until it ends. Its momentum follows the same owner.
- **Lost `.began`** (a menu or an activation took it): a `.changed` in an allowed region starts the gesture. A lost `.ended`: the next `.began` ends the old swipe without switching (#205).
- **At `.began`** a settling slide, a collapse and a floating slide land first (#630, #886), so the new swipe starts from rest.
- **Lost mouse-up:** `SidebarView.clearPress()` runs when the window stops being key, on a sidebar reload and on a switch. A stale press would refuse every swipe (#631).
- The strip is 8 pt because a wider one would take page margin where a back swipe starts.

## Swipe or scroll

Constants are in `SpaceSwipeModel`. A real start is noisy: fingers settle with some vertical drift, so an unclear start stays open instead of being refused for good (#620).

| Case | Rule |
|---|---|
| Clearly horizontal | Claimed at 3 pt when x is at least 3 times y |
| Nothing there can scroll (header, edges, a short list, a list at its end in that direction) | Claimed at 3 pt when x is at least 0.45 times y. Vertical drift never rejects |
| Over a list that can scroll | Claimed at 8 pt when x is at least 1.15 times y (about 41 degrees) |
| Rejected, the list's (scrollable only) | y is 24 pt and more than twice x, in total and lately; or either axis reaches 40 pt unclaimed |

Each claim test looks at the whole gesture and at the last 0.12 s / 24 pt, so early drift can recover.

- **Undecided events are held back** from `NSScrollView`. AppKit's own tracking loop would otherwise swallow the rest of the gesture. If the list wins, they are replayed (`replayScrollEvent`).
- **A second `.began`** within 0.25 s with no `.mayBegin` between goes on with the same gesture. Real trackpads send them.
- A claim puts the list back in its bounds (`clampScrollPositionIfNeeded`). The list has no horizontal bounce, and no vertical one while it is short.
- Line deltas (phases but not precise) count times 10 (#471). `.stationary` events are ignored.

## Letting go

It switches when either holds, and there is a Space that way:

- **Distance:** 28 % of the sidebar's width, at most 90 pt (a 500 pt sidebar would need 140, #470).
- **Speed** (Zen's rule, #621): `travel / 550 + 0.5 x speed / 550 >= 0.25`, with at least 5 pt of travel.

Speed is taken over the last 0.12 s of movement (over at least 0.04 s), up to the last move. The 30 to 50 ms a trackpad needs to report the lift therefore cost nothing; a rest of 0.12 s counts as no speed. Crossing the threshold, either way, gives a trackpad tap (`.alignment`). A pull-back at lift-off does not cancel by itself, as in Zen.

Momentum after a claimed swipe is swallowed until it ends, for 2 s at most, so it can't move on another Space (#625).

**Mouse wheel** (no phases): a horizontal wheel, or ⌃ with a vertical one, over a start region switches one Space with the click slide. The next step is possible after 0.2 s. A slide in flight lands first, so steps add up.

## The slide

One progress value p, from -1 to 1 (positive is next), places everything:

- the sidebar's contents, by frame origin (`SidebarView.swipeOffset`), without a layout (#472);
- the target's own sidebar beside them: a second `SidebarView` (`aere.spaceSwipePreview`), not a picture;
- the target's colours as overlays over the sidebar's background and the bezel ring. They are drawn once; only their opacity (p) changes;
- the page card's contents (the push, below).

**Under the fingers** p follows Zen's damped curve (`dampedPreviewProgress`): about a third of the travel, never past 65 % of the sidebar's width. Sidebar and card move the same number of points. With one Space the shift is a quarter of that.

| End | Length |
|---|---|
| Swipe commits | 0.25 s fixed, as Zen |
| Swipe springs back | 0.12 to 0.25 s by distance, shorter after a fast release, at least 0.10 s (`settleDuration`, #513) |
| Click, command, wheel | 0.18 s (`AereMotion.Timing.spaceSlide`) |

Card and sidebar settle on the same eased fraction (`cardMap`), so they land in one frame (#695). `performSwitch` runs at the landing: no web view is reloaded, and neither the colour nor the page fades a second time (#474, #663).

**At once, without a slide:** Reduce Motion (the sidebar still follows the fingers), a hidden, miniaturized or covered window, the bare test host, and callers that don't ask for `animated: true` (new Space, reveal, restore, profile switch).

**Interruptions**
- A key, a click, a new swipe, a second animated switch, a card, a sidebar change or a window resize lands a settling slide first. So a key never acts on the Space that is leaving (#510).
- A card, the Command Bar, a collapse or the private window lock ends a swipe the fingers still hold, without switching (#480, #1342).
- A plain switch, the window closing, or deleting the Space it left or goes to ends it without switching.
- Whatever ends it: no offset, preview, overlay or display link stays. A safety timer lands a slide whose link never ticks.

**Floating sidebar:** a swipe from the hidden edge strip reveals nothing; the card and the bezel move. From the revealed sidebar it stays out until the swipe has settled (#693). The preview stays inside the card's rounded outline.

## The preview sidebar

- Only the rows that fit are built: 38 ms down to 10 ms with 100 tabs. If the selected row is further down, all rows are built, because the real list will scroll to it (39 ms for 96 rows).
- Its ids start with `preview.`, it takes no clicks and is out of accessibility (#479).
- **Chrome.** `SidebarChrome` carries what the window puts on the real sidebar outside its rows: the Group Tabs mark, mini-player, update card, extension buttons, developer bar, the address pill's glyphs, the Agent button. It is applied at the claim, not in the stock, where it would keep the mini-player's clock running. **Anything new that the window sets on the sidebar must go in there, or it pops in at the landing.**

### Built ahead (claim cost)

Building the preview inside the claiming event froze the first frames of a swipe. So each window keeps at most two hidden previews (one with two Spaces, #681), built 0.3 s after the last change of the sidebar, a Space, the layout or the look.

| Claiming event (test host, Debug) | Built there | From the stock |
|---|---|---|
| 10 rows | 10 to 12 ms | 0.4 ms |
| 60 rows | 31 to 38 ms | 0.9 ms |
| 60 rows and a loaded page | 56 ms | 7.4 ms |

With the chrome added later, whole claims measured 6 to 15 ms and landings 2 to 5 ms. Other events cost under 0.1 ms.

- A stock is used only if its `PreviewKey` equals the key of a build made at that moment (#634). A missed invalidation costs speed, never a wrong picture. **Anything new that shows in a row must be in `PreviewSignature` or `PreviewKey`** (#1116).
- The key holds no position: a stock built while the floating sidebar was hidden serves the revealed one, and only its overlays are realigned. Before, that claim took 34.7 ms (#692).
- The stock sits in the window, hidden: attaching 500 rows took 5.5 ms by itself (#633).
- Cost: about 1,060 views and 7.6 MB for two stocks of 60 rows. No timer, no work while idle. None is built with one Space, under memory pressure or in a window off screen.

## The page is ready

**Cause of the old half second:** the target's tab was only woken at the landing. An unloaded tab took 81 to 182 ms on a local test page (much more on real sites), a loaded hidden one 14 to 33 ms (#660).

- **Warm neighbours:** 1.0 s after a switch the selected tabs of the Spaces either side are woken; for a Split View, its panes; for a Sketchbook or a note, its view is made. Not under memory pressure.
- The claim or the start of a slide wakes the target if it still sleeps (21 ms, for example in the first second after a switch).
- Warm tabs are spared by the idle sweep, the background-tab budget and the glance rule, not by memory pressure (#665). The page that is sliding in is spared by both (#667).
- Auto-archive ignores warmth. Warm hidden pages keep WebKit's timer back-off (#672).
- Cost: 27 MB for two tiny pages; a heavy page costs what it costs.

Measured with warming: the page is painted 3 to 9 ms after the landing, even one never loaded before. A real page slower than the slide shows its face until it paints; the landing never waits.

## The push

The card and its outline stay still; the contents move by frame origin, the leaving ones out and the target's in, always one card width apart, on whole pixels (`pushOffsets`, #683). Nothing is resized, laid out or reloaded. One tick costs 0.06 ms.

| Target | What comes in |
|---|---|
| Web page | The live web view, unless another window shows it (#662) |
| Split View | Its live panes, in a split of the push's own |
| Sketchbook, note, start page | The window's own view, lent to the push. Never a second editor: two live ones of one document would both save. The start page has a spare: from one empty Space to another, one leaves while the other comes in, and they swap at landing; its logo stands still until then |
| A project's page, a chat | A picture taken when its Space was left. Two per window, under half an hour old, same page, size and look. If the page went on meanwhile (an agent works, more in a chat), the picture stays over the page at the landing and fades off it (`uncover`), after the page is drawn |
| None of these ready | A blank face: paper for a Sketchbook, the card's colour otherwise (#697) |

- A page still loading gets that face behind it. WebKit's own colour there is dark grey, in Light too (#696).
- The incoming side takes no clicks and is hidden from accessibility (#668).
- **Landing**, in one turn: the target covers the card, what left goes back behind it, the switch moves the same views into the card (#684). A cancel takes them out again.
- **A Space on its Agents side lands on its page at once** (`performSwitch(landing:)`), never on its selected tab first; its preview lights no tab and names none in the address pill. While the Space before it puts its chat away, neither the sidebar nor the card is refreshed: they would show that Space again (#2493).
- **Video:** one in the miniplayer that the target shows goes back into its page at the claim, so it doesn't land on WebKit's placeholder. The panel is hidden first, and a click slide waits 0.04 s so WebKit can draw it. A cancelled slide puts it back. A video left behind pops out once, at the landing (#673).

## Why this way, and what was dropped

**From Zen** (`ZenSpacesSwipe.mjs`, its `SwipeTracker` patch) **and Gecko** (`widget/SwipeTracker.cpp`): 550 pt as a full gesture, the 0.25 threshold with 0.5 of the speed, no abort on a pull-back, the damped follow, 250 ms, the loop, the wheel with 200 ms between steps, warming the tab before the animation. Aere's own: the 90 pt distance rule, the 5 pt floor, the claim angles, starting at the window's edge.

Worth knowing about them: Zen listens on its sidebar column only, so over the page the gesture stays history navigation. Gecko tracks the scroll events itself, and Zen makes that work with macOS "Swipe between pages" off; Aere needs no setting either. Gecko claims only on the first event, with x above 8 times y. At 0.25 of 550 pt, 137.5 pt always switches there, 100 pt needs 75 pt/s and 30 pt needs 215 pt/s.

Dropped:


- `NSEvent.trackSwipeEvent`: needs the direction at `.began`, depends on a system setting, can't be tuned or tested (#624).
- One decision after the first 6 or 8 pt: the same hand motion worked or died by chance (#470, #620).
- Contents 1:1 with the fingers, and a card geared to the sidebar's progress (#685, #690): replaced by Zen's damped follow.
- A 20 pt floor for speed and a cancel above 250 pt/s backwards (#622, #623): refused real flicks.
- A name card and a colour wipe instead of the next Space's contents; the page fading in over 96 pt instead of the push.
- Blank faces for every target that isn't a page: things popped in at the landing.

## Limits

- Tests make scroll events in process. Not covered: a real trackpad's recognition and feel, the haptic, a real wheel, 120 Hz on screen, WebKit throttling a page hidden for minutes.
- Text of a Space with the other colour mode can have low contrast for the first half of a slide. The header row does not slide, and the window's background beside the card's shadow changes at the landing.
- During a slide a click lands it first, so it acts on the final layout.

To look at a real gesture, launch with `AERE_LOG_SWIPE=1`: each event and decision goes to stderr.

## Tests

- **`SpaceSwipeE2ETests`:** model rules with recorded sequences, the same as real events, start regions, claims and refusals, held-back events, wheel, haptic count, colour blend, interruptions, floating sidebar.
- **`SpaceSwitchE2ETests`:** claim cost, stock never stale, warming, live pages, wrap, push geometry, blank faces, two windows, profiles. `testSpaceSwitchShowsNothingPoppingIn` compares ids and pixels across the landing frame.
- **`FloatingSidebarPaintE2ETests`** (a slide stays inside the floating card), **`AgentPaneE2ETests.testSlidingBackToAProjectPageShowsItWithNothingPoppingIn`, `testSlidingAwayAndBackWhileAnAgentWorksShowsNothingInBetween`**, **`MotionE2ETests`** (lengths and curves).
- Hooks (`SwipeHooks` resets them): `SpaceSlideController.animationOverride`, `animatesUnderTests`, `holdsClock` with `advance(toFraction:)`; `SpaceWarming.enabledUnderTests` (warming and the push are off in tests otherwise, #666) and `preparesPreviewsUnderTests`.
- An event made from a `CGEvent` has no window and no time: its place is on the screen, and tests stamp the time (#190, #191).
- Numbers are printed as `SWIPE-CLAIM-METRIC`, `INSTANT-SWITCH-METRIC`, `SPACE-PUSH-METRIC` and `SPACE-POPIN-METRIC` lines. Pictures from `cacheDisplay` draw on demand, so what draws late on screen shows only in a recording of the real app, with its window uncovered.
