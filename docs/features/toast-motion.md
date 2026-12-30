# Ink Pop: toast and notice motion (2026-12-17)

Owner picked **A · Ink Pop** from the mockups (videos in the project's `toast-animations/` folder; the renderer is
`toast-motion/mockup.html` + `render.js`: every pose is a pure function of time, so the numbers below can be checked
against it). Today every toast simply appears; Copied and Undo fade out (`AereMotion.Timing.toastFade`), the rest
vanish. Goal: every toast/notice springs in, its mark draws itself, each kind has one small flourish that says what
happened, and it sinks away. Smooth and cheap: Core Animation only.

(2026-12-25) A toast with an Undo stands 10 pt above the message boxes of a chat that fills the page card, as the notice does
(`BrowserRootView.toastAnchor`); it lay over the box's buttons.

## Rules (all toasts)

- **Core Animation only.** CASpringAnimation / CABasicAnimation / CAKeyframeAnimation on layers; no display links,
  no `needsDisplay` per frame. Flourish layers are temporary sublayers removed when their animation ends. Nothing runs
  while the window isn't on screen.
- **Model state never waits for motion.** `isHidden`, `removeFromSuperview`, accessibility values, timers and
  everything the tests read change exactly when they do today. Entrance animations are visual (model values are
  already final, as in `AereMotion.Run`). Exits are played by a **ghost**: a bitmap snapshot of the toast
  (`bitmapImageRepForCachingDisplay` + `cacheDisplay`, plus copies of its mark shape layers) put in a plain CALayer
  in the host's layer at the same frame, which animates out and removes itself, while the real view is hidden/removed
  at once. So E2E tests that check "gone after Undo" or "hidden after N s" see no change.
- **Gates** (one helper, e.g. `ToastMotion.plan(for: view)`): nil (no motion at all) under the XCTest host unless
  `AereMotion.durationOverride > 0`, or when the window isn't visible / is miniaturised / occluded. Reduce Motion:
  fade in 0.1 s (`AereMotion.reducedMaximum`), marks already drawn, no flourish, fade out 0.2 s (`toastFade`).
  UI-testing (`--ui-testing`) keeps motion on (it never changes model state), so play-tests see it.
- New timings go in `AereMotion.Timing` (a nested `enum Toast` like `LibraryDrawer`, outside `all`/`cap` because the
  spring settles in ~0.35 s; nothing waits for it, the toast takes clicks at once).
- Colours follow appearance changes (mark layers re-read the swatch in `viewDidChangeEffectiveAppearance`).
- A toast re-shown while visible (Copied pressed twice, zoom stepped again, page notice replaced) does **not** replay
  the entrance; it gets a small "pulse" (scale 1 → 1.04 → 1, 0.16 s) and its mark redraws.

## Common entrance / exit (A · Ink Pop)

- Entrance: from its page edge (bottom toasts rise, top toasts drop). Spring on `transform`: translation
  `dir × 18 pt → 0` and scale `0.88 → 1` about the middle of the edge it comes from; damping ratio 0.52, ω ≈ 26
  (CASpringAnimation mass 1, stiffness ≈ 676, damping ≈ 27), settles ≈ 0.35 s. Opacity 0 → 1 in 0.07 s.
- Mark: draws itself (`strokeEnd` 0 → 1) from 0.10 s, 0.22 s, ease-in-out.
- Exit (ghost): sinks 8 pt toward its edge, scale → 0.93, opacity → 0, 0.18 s, ease-in.

## Per kind

| Kind | View(s) | Flourish |
|---|---|---|
| Copied (⇧⌘C, tab menu Copy URL, Little Arc) | `CopiedToastView` | Red tick draws. A dashed red outline of the card (a "copy") floats up 22 pt, grows 8 %, fades, 0.06→0.48 s. "Nothing to copy": problem flourish below. |
| Saved (`PageNoticeView.Kind.saved`) | `PageNoticeView` | Ink tick draws; then 7 short red ink ticks burst out of it (reuse `DownloadSlipPainter.drawBurst`'s geometry as CAShapeLayer lines), 0.30→0.72 s. |
| Problem (`.problem`) | `PageNoticeView`, Copied "Nothing to copy" | Card head-shakes: x = 6·e^(−5.5t)·sin(2π·7.5t) from 0.10 s for ~0.6 s (CAKeyframeAnimation on `transform.translation.x`). Amber bar draws, then an amber dot pops in under it (spring scale 0 → 1) at 0.36 s, so it reads as "!". |
| Info (`.info`) | `PageNoticeView` | The grey dot drops in from 14 pt above with a bouncy spring (damping 0.32); one ring ripples out (r 3 → 12) and fades, 0.24→0.69 s. |
| Ready (new `.ready` kind; "Apple Intelligence is ready. Group Tabs works now." in TidyTabsCommands) | `PageNoticeView` | Three dots slide together (0→0.2 s), a red tick grows out of them (0.2→0.4 s), a small red 4-point sparkle (the Sort Lines sparkle) springs in at the tick's top right and twinkles out, plus a small 5-tick burst. |
| Undo toasts | `UndoToastView` family (ItemUndoToast, TidyUndoNotice, TidyTitlesUndo, SpaceSuggestMoved, ArtifactUpdated) | Common entrance. For deletions ("Deleted …", "Removed …"): a red ink line strikes through the quoted name (first “…” in the message; none → no strike; a message too long for the toast shortens that name in the middle, so its end can be read: `ToastMotionMath.fitted`), drawn 0.15→0.37 s. The "Undo · N" count rolls (CATransition push from below, 0.18 s) when it changes. On Undo: ghost plays the strike un-drawing (0.22 s), a red curly arrow loops over the button, a 6 pt hop, then the exit; the real view goes at once as today. |
| Waiting (AI notice for `modelNotReady`, shown by `presentAINotice`) | `AINoticeView` | Common entrance (from the bottom). Three small dots (ink, ink, red) beside the title do a gentle wave (each 4 pt up, 1.3 Hz, staggered 0.75 rad), repeating while visible. Other AI reasons: entrance only. AINoticeView embedded in feature cards: no motion. |
| Zoom (⌘+ / ⌘− / ⌘0) | `ZoomIndicatorView` | Pops in from scale 0.72 (spring, damping 0.45) in place. When the value changes the number rolls (push from below for zoom in, from above for zoom out, 0.24 s) and a tiny red "+" (or "−") flicks up from the top-right corner and fades. |
| Pop-up blocked | `TabNoticeView` banner (`aere.popupBlockedNotice`) | Drops in from the top with the common spring. A small window glyph at its left pops in (scale spring) at 0.25 s, a red slash draws across it 0.38→0.52 s, and the glyph gives a short "nope" shake. Optional, if it fits cleanly: a ghost of a little window jumps out of the page centre and is flung along an arc into the glyph before the slash (0.3 s). |
| Other in-page banners (Move to Space?, Save password?, Save address?, profile reload) and `SharedSpaceOfferView` | `TabNoticeView` banners | Common entrance and exit only. Page-covering cards (crash, load error, JS dialogs, HTTP auth) do not change. |
| Downloads | `DownloadTagView` | Unchanged (already animated). |
| Backup notice | `BackupNoticeCard` | Unchanged (overlay card blend). |

## Tests to add

- Unit: the spring/keyframe numbers (shake decays to < 0.5 pt by 0.6 s, entrance settles within 0.45 s), the strike
  range finder (quoted name, no quotes, two quotes), gates (XCTest host → nil, Reduce Motion → reduced).
- E2E: with `AereMotion.durationOverride` / held clock, a shown toast has its entrance animations; an exit leaves a
  ghost layer that is gone after the run; model state (hidden/removed) changes at once; Reduce Motion → only opacity.
