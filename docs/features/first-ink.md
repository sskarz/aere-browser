# First Ink (first-launch welcome)

The first time Aere opens, before the setup guide, a short moment plays over the whole screen (every display):

1. One red caret appears in the middle of the screen and blinks; the desktop dims a little.
2. Paper blooms out of the caret with an inked edge. As it reaches each window on screen, a pen redraws that
   window in ink: double outline, loop traffic lights, scribbled lines, checker shadow.
3. The sketches take Space colours and spiral into the middle on ink threads while the Aere mark draws itself.
4. The paper folds down into the setup window, and the mark lands exactly on the welcome page's mark. The setup
   guide carries on from that frame (the cursor writes "Aere").

About 6.4 s. Any click or key skips it straight to the setup guide.

## Rules
- Only on the first-run setup guide (not replays, not "Import from Another Browser").
- Once per Mac: `aere.firstInk.shown` is set when it starts, so an interrupted setup guide doesn't replay it.
- Never under Reduce Motion ("Always reduce motion" too), the E2E/UI-test hosts, or `--no-first-ink`, and not
  when Aere was opened for an app's sign-in (Sign-in Slip windows stay on top).
- A forced `--show-onboarding` launch skips it unless `--first-ink` is also passed
  (`pt start --onboarding -- --first-ink` play-tests it; `--first-ink` ignores the once-only flag).
- `--first-ink` / `--no-first-ink` count in the Dev build only; the shipped app ignores them.
- Windows come from `CGWindowListCopyWindowInfo` bounds only: no Screen Recording permission, no window titles,
  no pixels. Every sketch is the same generic ink, never a window's real content.

## Code
- `Features/Onboarding/FirstInk.swift`: timing (`FirstInkTimeline`), geometry (`FirstInkGeometry`), the overlay
  windows (`FirstInkController`, one borderless click-catching window per screen at screen-saver level) and the
  drawing (`FirstInkStage`): Core Animation layers built once per screen (paper colour + one shared dot-grid tile,
  a circle / rounded-rect mask, shape layers for the sketches trimmed with `strokeEnd`, shared checker tiles for
  their shadows). Each frame only sets layer properties and the window server composites on the GPU, at up to
  120 fps; the only CPU drawing is the mark while it draws itself (`FirstInkMarkArt`, a mark-sized bitmap).
  Don't go back to drawing the screen in `draw(_:)`: redrawing every display each frame (tiled dots and 1.5 pt
  checkers over the whole Retina screen) is what made the first version stutter.
- `AereAppController.presentOnboarding` plays it, then orders the onboarding window in and calls
  `OnboardingWindowController.beginAfterFirstInk(skipped:)`, which moves the welcome scene to 2.3 s.
- Unit tests: `Aere BrowserUnitTests/Design/FirstInkUnitTests.swift`.
- Mockup videos (light/dark): project files `first-ink/`.
- Play-test screenshots (Mac mini, 2026-12-18): `docs/features/first-ink-shots/`.
