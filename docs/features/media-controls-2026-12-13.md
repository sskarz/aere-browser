# Media controls: skip, scrub, tracks, system PiP from the media card, wider miniplayer grab zone (2026-12-13)

Play-test GAP D ("Now Playing has no scrub or skip") and two miniplayer findings, built in one PR. Lessons #1900–#1903.

## What a person sees

- **Sidebar media card** (the card above the sidebar footer for media in a tab you aren't looking at): the title row as
  before (title → tab, mute, Picture in Picture). Under it a transport row: previous track, skip back 10 s, play /
  pause, skip forward 10 s, next track. Under that a timeline with the elapsed time on the left and the time left on the
  right ("0:15 ──●── -0:15"). Click or drag the timeline to seek. A live stream shows "Live" instead of a timeline.
- **Miniplayer**: skips are 10 s (were 15 s); the timeline in its bottom bar has elapsed / remaining time beside it when
  the bar is roomy enough (wider than 200 pt); previous / next track appear in the bar when the page offers them; a live
  stream shows "Live" and no timeline.
- **Now Playing** (Control Center, the lock screen, media keys, headphones): skip back / forward 10 s, the position
  slider, the elapsed time kept in step; next / previous track only where the page offers them; a live stream is
  marked live and has no position slider.
- **Media card's Picture in Picture button** opens Apple's own picture-in-picture window for the video. With the
  miniplayer showing that video the button reads "Picture in Picture" (it used to read "Exit Picture in Picture" and
  only closed the miniplayer); pressing it hands the video from the miniplayer to Apple's window, still playing.
  Audio-only media has no PiP button.
- **Miniplayer resize**: every edge can be dragged (a 12 pt band; the size follows the pointer across that edge, the
  opposite edge stays) and the corner squares are 26 pt (were 14 pt). A button or the timeline under a grab zone keeps
  its click. The card's corner keeps its distance from the pointer instead of jumping to it.

## Which buttons show

| Button | Shown when |
|---|---|
| Previous / next track | The page set Media Session metadata and the engine can call its handlers (`MediaState.offersTrackChange && supportsSessionActions`) |
| Skip back / forward | The media can seek: a finite duration, or a seekable window (`MediaState.canSeek`) |
| Timeline + times | Not live, duration known, seekable (`MediaState.hasTimeline`) |
| "Live" | `duration === Infinity`, or `NaN` once metadata loaded (`MediaState.isLive`) |
| Picture in Picture | A video that allows PiP (`allowsPictureInPicture`) and isn't in Apple's PiP window; the miniplayer's own presentation doesn't count (`MiniplayerController.ownsPictureInPicture`) |
| Exit Picture in Picture | The video is in Apple's PiP window (not the miniplayer's presentation) |

**Previous / next is a guess (#1900).** The page's `setActionHandler('nexttrack', …)` runs in the page world. WebKit's
`MediaSession` has no getter for registered handlers (its prototype: `metadata, playbackState, setActionHandler,
callActionHandler, setPositionState, set…Active`), and `callActionHandler` returns a promise that resolves whether a
handler ran or not (probed on this WebKit from the `"aere"` world, with and without a handler). Aere never injects
into the page world without the owner's approval, so the buttons show for a page that keeps its own Media Session
(it set `navigator.mediaSession.metadata`): YouTube, Spotify, SoundCloud, Bandcamp and podcast players do, and they
register track handlers. A page that sets metadata without track handlers gets buttons that do nothing. See "Not
built" below.

## How it works

- **Page script** (`AerePageScript`, `"aere"` world, `AereWebView.swift`): the media report adds `live`, `canSeek`,
  `rate` and `sessionTracks`. `seekableRange(el)` reads `el.seekable`; `seekTarget(el, seconds)` clamps to
  `[0, duration]`, or for a live stream to the seekable window (never past its end, the live edge); null when the
  element can't seek. New calls `__aereMedia.skip(delta)` and `__aereMedia.seekTo(seconds)` act on the same element as
  play / pause and answer the new time, `'none'` or `'unseekable'`. `seeked`, `ratechange`, `waiting` and `playing`
  force a report (they re-anchor the elapsed time), `ratechange`, `waiting` and `loadedmetadata` are new events.
- **`MediaState`** (`TabWebState.swift`): `isLive`, `canSeek`, `playbackRate`, `offersTrackChange`, `reportedAt` (system
  uptime of the report). `elapsed(at:)` = `currentTime + (now − reportedAt) × rate` while playing, capped at the
  duration; `hasTimeline`.
- **`MediaTransport`** (`Features/Media/MediaTransport.swift`): `skipInterval` (10 s), `skip(_:by:)`, `seek(_:to:)`,
  `changeTrack(_:next:)` (the page's Media Session handler through `__aereMedia.sessionAction`), `clock(_:)` ("0:07",
  "12:34", "1:02:03") and `remaining(_:of:)` ("-1:05"). Used by the media card and Now Playing.
- **Media card** (`MediaControlsView`): three rows; `preferredHeight` (the sidebar asks it; the timeline row only with a
  timeline or a live stream). The timeline is the miniplayer's `MiniplayerScrubBarView` under its own identifier. A
  0.5 s clock (`clockTick`, a `.common` run-loop timer) moves the times while the card is in a window, shown, playing
  on a timeline and not being scrubbed; it stops otherwise. `apply(title:media:pictureInPictureIsOurs:)`.
- **Miniplayer** (`MiniplayerController`, `MiniplayerPanel`): the probe's snapshot adds `live` / `canSeek`; the skip
  script clamps a live stream to its seekable window; `MiniplayerMediaState` adds `isLive`, `canSeek`,
  `offersTrackChange` (from the tab's report); `changeTrack(next:)`. The HUD hides the buttons that don't apply and
  lays out what is left (buttons shrink to fit a narrow bar).
- **Now Playing** (`NowPlayingController`): commands `skipForward`, `skipBackward` (`preferredIntervals = [10]`),
  `changePlaybackPosition` (the event's `positionTime`); the installed handler is `(NowPlayingCommand, Double?)`.
  Enabled: skips with `canSeek`, the position slider with `hasTimeline`, next / previous with `offersTrackChange`. The
  published elapsed time is `MediaState.elapsed()` (#1903); the rate is the page's; a live stream sets
  `MPNowPlayingInfoPropertyIsLiveStream` and no duration or elapsed time.
- **Picture in Picture from the card** (changed 2026-12-14, owner's ask; #1901's Apple-window hand-over removed): the
  card's button runs `BrowserWindowController.enterPictureInPicture()` → `AutoPictureInPicture.enterManual`, Aere's own
  miniplayer (WebKit's native PiP only with `useNativePiP`). While the miniplayer shows the card's video
  (`apply(…, inMiniplayer:)`) the card shows the exit button labelled "Close Miniplayer" (`exitManual`: the video goes
  back into its tab, still playing); "Exit Picture in Picture" is only for a page in Apple's own window.
  `MiniplayerController.onDidLetGo` refreshes the card when the miniplayer closes any way. The miniplayer's Back to Tab
  also brings the window forward (`bringWindowForward()`: un-minimize, activate, order front, which switches to its
  macOS Space).
- **Grab zones** (#1902): `MiniplayerHUDView.resizeHandle(at:)` → `.corner(_)` (26 pt squares, `cornerGrabSize`) or
  `.edge(_)` (12 pt bands, `edgeGrabSize`), both narrower on a small card (a quarter / a sixth of its short side),
  never over a shown button or the timeline. `resizeCorner(at:)` is kept for the corner case. An edge drag is a corner drag on one axis
  (`MiniplayerResizeAxis`): left / right keep the docked side's bottom (or top), top / bottom keep its right (or left);
  `cornerResizedFrame(…, axis:)` reads only that axis. `resizeGrabOffset` keeps the grab point's distance from the
  dragged corner. Cursor: `NSCursor.frameResize(position:)` for the corner or edge; the cursor is set only when the
  zone under the pointer changes.

## Review fixes (independent review before the PR)

- The hand-over asks `VideoOnlyPresentation.allowSystemPresentation(from:)` before the request: withdrawing a pending
  miniplayer claim opens a 4 s window in which a presentation is swallowed as a late one, which would have taken the
  person's PiP window too while the page still answered "ok". A second press during a hand-over is ignored
  (`systemPictureInPictureInFlight`).
- Grab zones scale down on a small or very wide card (corner a quarter, edge a sixth of the short side), so a 240 pt
  wide 2.39:1 video can still be resized.
- The card counts the moment right after the miniplayer's presentation ended as ours too (`pictureInPictureIsOurs`,
  #965), so it never flashes "Exit Picture in Picture".
- Seeks clamp to the seekable window whenever there is one, so a live player reporting a large finite duration
  can't be skipped past its live edge.
- `skip` / `seekTo` report the new position at once: a paused video in a background tab doesn't finish its seek
  (no `seeked`) until it is shown, so the card kept the old time (found by the E2E run).
- A timeline seek is shown until the page reports after it (no jump back); a buffering element reports rate 0 (the
  elapsed time and Now Playing stop moving); the card's clock skips work while the sidebar is hidden and stops when
  the card goes away.

## Accessibility identifiers

Media card: `aere.mediaSkipBackButton`, `aere.mediaSkipForwardButton`, `aere.mediaPreviousTrackButton`,
`aere.mediaNextTrackButton`, `aere.mediaTimeline` (slider, value = fraction "0.50"), `aere.mediaElapsedTime`,
`aere.mediaRemainingTime`, `aere.mediaLiveLabel`. Miniplayer: `aere.miniplayerPreviousTrackButton`,
`aere.miniplayerNextTrackButton`, `aere.miniplayerElapsedTime`, `aere.miniplayerRemainingTime`,
`aere.miniplayerLiveLabel`. Labels: "Skip Back 10 Seconds", "Skip Forward 10 Seconds", "Previous Track", "Next
Track", "Timeline", "Live stream".

## Tests (`Aere BrowserE2ETests/Features/Media/MediaE2ETests+MediaControls.swift`)

Every press is a real posted mouse event (`clickInWindow`, `dragPath`, `screenDrag`), not `performClick`.

| Test | Covers |
|---|---|
| `testMediaCardSkipsScrubsChangesTracksAndHandlesLiveStreams` | Card rows and sizes; skip +10 / −10 (clamped at 0 and at the end); timeline click and drag seek; elapsed / remaining labels; the clock moves while playing; previous / next hidden without a Media Session and reaching the page's handlers with one; a live stream: "Live", no timeline, skip forward stops at the live edge; light and dark snapshots |
| `testNowPlayingSkipsSeeksAndKeepsElapsedTimeInStep` | Enabled commands; skip ±10 s and `changePlaybackPosition` through the installed handler; a position-less change refused; the extrapolated elapsed time matches the page's clock; a live stream published as live with no slider; remote next on a Media Session page |
| `testMediaCardPictureInPictureButtonAsksForSystemPictureInPictureFromTheMiniplayer` | With the miniplayer up the card shows Picture in Picture (not Exit); a real click makes the PiP request for the playing video (dry run "ok", `lastPiPCandidate`), the miniplayer hands over, the card stays, the video keeps playing, no system window, nothing passed through; audio-only: no PiP button |
| `testMiniplayerResizesFromItsWidenedEdgesWithoutTakingControlClicks` | Left edge (and just outside it) and top edge drags resize on one axis with the opposite edge and dock kept; a 20 pt-in press grabs the corner; the close button (inside the corner zone) and a skip button keep their clicks; the skip label is 10 s |

Changed: `MediaE2ETests.mp_PictureInPictureFromTheMiniPlayer` and `testMiniplayerPanelReparentingScalingAndHibernationGuard` (the
card's button no longer opens the miniplayer), the Now Playing test (next / previous follow `offersTrackChange`; the
handler takes a position), the HUD skip tests (10 s).

What was real: the WebKit media paths (seeking, seekable windows, Media Session handlers, WebKit's picture-in-picture
presentation into the miniplayer and its hand-over) ran for real in the test host on local fixtures. **Fakes only:**
Apple's PiP window (dry run under the test host, #241) and MPRemoteCommandCenter (recording sink, #84); a live stream
is faked by redefining `duration` as `Infinity` in the `"aere"` world on a 30 s file. The lead's play-test covers the
real PiP window, Control Center and a real live stream.

## Not built

- **Knowing exactly which track handlers a page registered.** Needs a page-world script (wrap
  `MediaSession.prototype.setActionHandler` and tell the `"aere"` world through a DOM event), which is the owner's call
  ("never inject into the page world" has two approved exceptions). Recommendation: approve a tiny document-start
  page-world script that only records action names; until then the metadata heuristic above.
- **A visible "can't go back further" for a live stream's DVR window**: skips stop silently at its ends.
