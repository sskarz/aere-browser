# README media (2026-12-09)

The README's banner, two stills and seven GIFs are made from the real app, recorded by an opt-in test against invented local pages. Nothing is hand-edited.

## Pipeline

```bash
# 1. Record (~4 min, behind your windows): dist/readme-media/*.mp4 + hero-light.png / hero-dark.png
TEST_RUNNER_AERE_RECORD_README=1 tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/ReadmeMediaE2ETests"
# 2. GIFs + stills into docs/media/ (ffmpeg; WIDTH / FPS override 720 px / 15 fps)
tools/make-readme-media.sh
# 3. Banner (only when the logo or wording changes)
python3 tools/make-readme-banner.py
```

Without `TEST_RUNNER_AERE_RECORD_README=1` every test in the class skips, so the default suite never records.

## The showcase

`ReadmeMediaE2ETests.buildShowcase(dark:)` relaunches a 1536 × 864 window and builds three Spaces:

| Space | Colour (hue) | Contents |
|---|---|---|
| Studio | 0.04 (coral) | Orbit Weekly as a Favorite, Paperworks in a pinned "Inspiration" folder, the "Moodboard" Easel and Field Notes (selected) in Today |
| Travel | 0.57 (blue) | Tidewater pinned, Trailhead in Today |
| Kitchen | 0.33 (green) | Kettle & Crumb in Today |

The six sites (Field Notes, Tidewater, Kettle & Crumb, Orbit Weekly, Paperworks, Trailhead) are invented pages served by the fixture server at `/readme/site/<slug>`, each under its own `<name>.localhost` host (#1090), with a small gradient icon at `/readme/icon/<slug>.png`. No real site, brand or person appears. The Command Bar's search row names the app's default engine, not the fixture server (#1093).

## Recording

`Harness/ReadmeClipRecorder.swift` drives `SmoothnessDemoRecorder.capture(window:panels:)` (the window's own layer tree, web views as snapshots) at `captureScale` 2.5, and stages each frame on dot-grid paper with a 10 pt checker shadow and a 2.2 pt ink outline (`drawStage`). A camera rectangle eases between targets (cubic in-out) for the zoom-ins: `camera(focus:zoom:seconds:)`. Output is 1600 × 1000 H.264 at 30 fps.

Transitions are driven through the existing held-clock hooks, one frame at a time, so every clip plays at the app's real speeds: `SpaceSlideController.holdsClock` / `advance(toFraction:)`, `BrowserRootView.holdsTransitionClock` / `holdsFloatingSlideClock`, `AereMotion.holdsClock` / `advanceAll(toFraction:)`. Pointer drags (Split dividers, the colour pad, Easel ink) are real `mouseDown` / `mouseDragged` / `mouseUp` events spread over the frames. Every hook is reset in `tearDownWithError`.

| Clip | What it shows |
|---|---|
| `spaces` | Space switches with the live push and the sidebar zoomed in; pictures are re-taken every frame while the incoming page moves in (#1091) |
| `space-colour` | The colour picker, the main dot dragged around the pad, the Space recolouring live |
| `command-bar` | ⌘T, "tide" typed letter by letter, the Tidewater row chosen, landing in the Travel Space |
| `split-view` | Adding panes, a divider drag, stacked and 2 × 2 grid layouts |
| `peek` | A Peek card over Field Notes |
| `sidebar` | Collapse, a floating reveal from the edge and hide, expand |
| `easel` | Clipping Tidewater to a new Easel ("Ferry trip", selected by the test, #1092), circling the clip, an arrow, a note |

## GIFs

`tools/make-readme-media.sh` runs one ffmpeg pass per clip: `fps=15, scale=720:-1:lanczos`, then `palettegen` (128 colours, `stats_mode=diff`) and `paletteuse` (`sierra2_4a` dither, `diff_mode=rectangle`). The seven GIFs total about 21 MB (2.3–4.3 MB each); the stills are downscaled to 1600 px. GitHub's README renders GIFs but not MP4s committed to the repo, which is why the clips are GIFs.

## Banner

`tools/make-readme-banner.py` writes `banner-light.svg` / `banner-dark.svg`: paper with a dot grid, a rough rounded card with a checker shadow, the logo mark (copied from `brand/logo-mark.svg`, recoloured for dark), "Aere Browser" in an italic serif with a wobbly red underline, a tagline in a rounded face and a "beta" mark. The README picks one with `<picture>` and `prefers-color-scheme`. Fonts fall back from New York / SF Rounded / Noteworthy to Georgia / Helvetica / Marker Felt on other systems.

## Not covered

The clips are composed frames, not screen recordings: web views are snapshots and real pointer, compositor timing and window shadows are not shown. The README's feature text was checked against the feature notes, not re-measured.
