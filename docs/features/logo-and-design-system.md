# M2 — Aere Browser Logo & Scribble Design System

This milestone gives the browser its identity: a custom logo derived from Aere's "Untangle" mark, a full
macOS app icon set, and a native macOS port of Aere's hand-drawn **Scribble** design language that the rest
of the browser chrome (M3+) is built from.

Source of truth for the brand: `~/Documents/GitHub/aere/brand/README.md`, `aere/tools/make-icon.swift`,
`aere/Aere/Scribble/*.swift`, `aere/Shared/KeyColors.swift`.

---

## 1. The logo: "Window"

> **History.** M2 shipped "Untangle Orbit": Aere's scribble running into a circle around the cursor. In review
> the circle read as a big bump on the line, so on 2026-12-03 eleven alternatives were drawn
> (`brand/concepts/`, generator `tools/logo-concepts/make-logo-concepts.swift`; sheets
> `contact-sheet-A-scribble.png` and `contact-sheet-B-experimental.png`). **"Window" was chosen for now**,
> and the user may still revisit it. To switch to another concept later, port its shapes into
> `AereBrowserMarkGeometry.swift` the same way.

One thick ink line draws a browser window:

1. The pen starts on the title-bar edge at the left side.
2. It rolls three loops standing on that edge, each smaller than the last. These are Aere's loops, now the traffic lights.
3. It runs to the right edge and goes round the whole frame, finishing where the title bar meets the right edge.

The page is blank except for the red text cursor, the place where you start.

Brand rules kept (from Aere's brand README):
- One continuous ink line.
- **Only the cursor is red.**
- No gradients, and no soft shadows. The only shadow is hard, offset down-right and filled with a 50% checkerboard. (M11) The one exception: a Space's custom colour, chosen by the user in the colour picker, may blend 2–3 colours across the frame and sidebar; ink, checker shadows and the dot grid still draw on top. The picker itself takes Zen's layout but is drawn in Scribble (`docs/features/space-colour.md`).
- Warm paper with a faint dot grid.
- A heavier, shadowless **small cut** below ~48 px.

### 1.1 Geometry (`Aere Browser/Design/AereBrowserMarkGeometry.swift`)

All units are on a 1024 × 1024, y-down canvas.

| Part | Definition |
|---|---|
| Frame | Centre line of the stroke: `x 130…894`, `y 210…800` (764 × 590). Corner radius `80`. |
| Title bar | The edge is the line `y = 396`. It turns down into the right side with a small `44` radius. |
| Traffic lights | Three full circles standing on the title-bar edge. Feet at `x = 262, 432, 586`; radii `54, 46, 38` (shrinking, as in Aere). The pen enters each one heading right at its foot (angle π/2), runs a full turn with decreasing angle (up the right side, over the top, down the left side), then carries on along the edge. |
| Pen order | Title-bar edge + loops → right turn → right side → bottom → left side → top → down the right side to `y = 396 + 44`. It is one stroke with no jumps; the test checks that consecutive points are < 12 units apart. |
| Cursor | `54 × 230`, vertically centred on the page (`y 396…800`), home `x = 278`. `cursorRect(atX:)` slides it to `x = 692` at `atX = 1`. The small cut widens it by 10 on each side and 14 top/bottom. |
| Strokes | Display cut 50 units, small cut 64 units, round caps and joins. |
| Shadow | Same line + cursor, offset `(+28, +28)` and filled with a checkerboard (`8`-unit cells in the icon; `1.5 pt` cells in the UI). |

The animation parameters are `linePoints(loopScale:jitter:)` and `cursorRect(small:atX:)`:
- `loopScale` scales each loop's radius.
- `jitter(s)` offsets a point by its position `s ∈ 0…1` along the line (the boil).
- `drawingBounds(small:)` covers both cursor extremes and is **independent of the animation**, so the mark never rescales or shifts while it moves.

### 1.2 One geometry, three consumers

`AereBrowserMarkGeometry.swift` only imports CoreGraphics/Foundation and is marked `nonisolated`, so it
compiles in two places:

1. **The app** — `AereBrowserMarkView` draws it live with CoreGraphics.
2. **The icon generator** — `tools/make-aere-browser-icon.sh` compiles
   `tools/make-aere-browser-icon.swift` *together with* the geometry file (`swiftc -parse-as-library`,
   `@main`), because `swift script.swift` can only take one file. Result: PNGs, SVGs and the in-app mark can
   never drift apart.

Regenerate after changing the geometry:

```bash
tools/make-aere-browser-icon.sh
```

It writes:

| Output | Notes |
|---|---|
| `Aere Browser/AppIcon.icon`, `AppIconDev.icon` | The Mac's icon in Icon Composer's format, with a light, a dark and a tinted look (see below). |
| `phone/Aere Browser/Assets.xcassets/AppIcon.appiconset/AppIcon{,-Dark,-Tinted}.png` | The iPhone's icon. Dark and tinted have clear paper, because iOS puts its own dark behind them. |
| `brand/logo.svg`, `brand/logo-1024.png` | Full icon: macOS squircle tile (824 × 824 at inset 100, corner radius 185.4) on transparent corners, dot-grid paper, 14-unit ink rim (so the paper tile doesn't vanish on light wallpapers), and its own hard checker shadow (+18, +18). |
| `brand/logo-mark.svg/.png`, `brand/logo-mark-dark.png` | Mark alone with its checker shadow (light ink / dark chalk). |
| `brand/logo-mark-small.svg` | Small cut that follows `prefers-color-scheme` (for a future website/README). |

**Light, dark, tinted.** The dark icon is the same mark in chalk with the lighter red (`markDark`'s colors), without the
dot grid, on iOS's own dark. A Mac app can only have one in an `.icon` file: an asset catalog's Mac icon set is always
light. macOS cuts out the tile itself there, so the app's icon has no ink rim and no shadow under the tile any more
(`brand/logo*` keep both), and there is no small cut for 16 and 32 px. Glass, shine and blur are off in `icon.json`.
On an iPhone the icon follows the Home Screen's look. On a Mac it follows System Settings › Appearance › Icon & widget
style: Dark with Auto goes with light and dark mode, and Default always shows the light one.

The renderer (PNG via CoreGraphics + ImageIO, SVG by walking `CGPath` elements) is adapted from Aere's
`make-icon.swift`. Checkerboard cells smaller than 2.5 device pixels are painted as their 50 % average,
which avoids moiré at small sizes.

---

## 2. Scribble on macOS (`Aere Browser/Design/`)

| File | What it holds |
|---|---|
| `AereTheme.swift` | `AereTheme.Swatch` light/dark hex pairs → dynamic `NSColor` (`NSColor(name:dynamicProvider:)`), SwiftUI `Color`, or a fixed `CGColor` for a given appearance. Tokens: `paper #F7F5EF/#141413`, `card #FFFDF8/#1D1D1B`, `ink #151515/#F2F0E8`, `inkSecondary`, `inkFaint`, `accent #C92A2A/#FF6B6B`, `warningText`, `dots`, `onInk`. Metrics (`line 1.75`, `hairline 1.1`, `marker 2.6`, shadow offset `4`/`3`, checker cell `1.5`, dot grid `18`/`1.6`, radii `12`/`10`, wobble `0.9`). Fonts (New York italic titles, SF Rounded body, Noteworthy for notes) for both SwiftUI and AppKit. `seed(for:)` = FNV-1a (stable across launches, unlike `hashValue`). `reduceMotion` = system setting **or** `--reduce-motion`. `SpaceTheme` (paper / ink / red / blue / green) with face, pressed, outline and label swatches from Aere's `KeyColorPalette` (all WCAG-AA checked there). |
| `ScribblePen.swift` | Straight port of Aere's `ScribbleNoise` (seeded hash + 2-octave value noise) and `ScribblePen` (Catmull-Rom curves, wobbly lines, rough rounded rects with pen overshoot, loops, check/cross/underline/zig-zag/arrow/cursive) plus their `Shape`s. Pure SwiftUI `Path` + math — no UIKit. |
| `ScribbleTextures.swift` | Checkerboard and dot-grid tiles rendered once with `CGContext` into cached `CGImage`s (replacing UIKit's `UIGraphicsImageRenderer`), `fillChecker(_:area:color:cell:)` for CoreGraphics drawing, `ScribblePaperBackground`, `ScribbleCheckerShadow`, `.scribbleCard(seed:)`. |
| `ScribbleMotion.swift` | `ScribbleTimeline` (TimelineView capped at 30 fps, paused off screen/in background, static under Reduce Motion), `ScribbleEase` (incl. the `pen` curve and the bouncy `pop` spring), `ScribbleBoil`, `ScribbleRedrawTransition` (5-row marker wipe with `.destinationOut`), `ScribblePopEffect` (spring + three ink ticks at −60°, −20°, +25°). |
| `AereBrowserMark.swift` | `AereBrowserMarkView` (NSView) + `AereBrowserMark` / `BrowserUntangleIndicator` (SwiftUI wrappers). See §3. |
| `ScribbleControls.swift` | `ScribbleNSButton` (AppKit, drawn by hand: checker shadow, wobbly face and outline, hover lift −1/−1, press sink +3/+3, red zig-zag flood on primary press, optional red selection loop), `ScribbleActionButton` (SwiftUI wrapper), `SpaceBezelView`/`SpaceBezel` (Space-tinted frame, `hitTest` returns nil so clicks pass through), `AccessibilityAnchor`, and SwiftUI `ScribbleButtonStyle` / `ScribbleSectionHeader` (red underline that inks itself on). |

### Why some pieces are AppKit views

E2E tests run inside the app process and find views by walking `NSView.subviews`. Pure SwiftUI views inside
`NSHostingView` are invisible to that walk (they only become accessibility nodes when an external
accessibility client is attached — see M1 lesson 8). So everything a test must *find, press or
screenshot* is an `NSView`: the logo, the loading indicator, the bezel, the Space chips, and identifier
anchors behind SwiftUI regions (`aere.sidebar`, `aere.spaceSwitcher`). This also matches the plan for M3:
the browser shell is AppKit with SwiftUI inside.

---

## 3. `AereBrowserMarkView` — the live mark

- `isFlipped = true`, so the y-down geometry draws without transforms; the drawing is aspect-fit into
  `bounds`. Below 40 pt it switches to the small cut automatically.
- Colours come from `effectiveAppearance` at draw time (`viewDidChangeEffectiveAppearance` marks it dirty),
  so the mark flips to chalk + `#FF6B6B` in dark mode.
- **Modes:**
  - `.still` never animates.
  - `.working` (24 fps), the loading indicator:
    - the three traffic lights **blink smaller in turn** (`ripple`: radius × `1 − 0.45·max(0, sin(2πt/1.1 − 0.9i))`);
    - the cursor glides across the page and back (`atX = 0.5 − 0.5·cos(2πt/2.2)`).
    - The ripple shrinks rather than swells: a swelling first loop touched the window's top edge.
    - At the 24 × 16 pt address-pill size the loops are about 1 pt, so the gliding cursor is what you actually see move.
  - `.hero` (30 fps, rounds of 8.4 s). It starts 6.5 s into a round, so a new window opens on the finished mark instead of an empty card:
    - 0.3–2.2 s: draw-on in pen order (traffic lights first, then the window);
    - 2.2 s: the cursor appears;
    - 2.3–2.9 s: the line boils at 8 fps;
    - 3.0–4.6 s: the cursor types across to 62 % of the page;
    - 4.6–5.8 s: one blink ripple;
    - 5.8–6.5 s: the cursor returns;
    - 7.1–7.7 s: fade.
    - **It rests after two rounds** (Sanskar's choice, 2026-12-25) on the finished drawing, cursor lit, with no display link, until the start page is shown again (`heroEnd`, `isResting`).
    - **Behind another app** it rests at the next finished drawing already (`heroRest(after:)`), and plays the rounds that are left when Aere is in front again. `.working` keeps running: it says a page is loading.
- **Animation driver:** an `NSView.displayLink` with `preferredFrameRateRange` capped to the mode's fps. It is
  created only while the view is in a window that is on screen (it listens to
  `NSWindow.didChangeOcclusionStateNotification`) and is invalidated otherwise, so a hidden window costs
  nothing. The display link only sets `needsDisplay`; **the frame's time is computed inside `draw(_:)`**.
  That is what lets a test call `cacheDisplay(in:to:)` twice, 450 ms apart, and get two different frames.
- Under the XCTest host the window is deliberately ordered behind the user's apps (fully occluded), so the
  occlusion check is skipped there.
- Reduce Motion (system or `--reduce-motion`) → `isAnimating == false`, no display link, one still frame.
- Accessibility: role `.image`, label "Aere Browser" (or "Loading" in `.working` mode).

---

## 4. M2 start page (`ContentView.swift`, replaced in M3)

> M3 deleted `ContentView.swift`: the start page now lives in `BrowserShell/StartPageView.swift` inside the browser window's web card, and the sidebar/Space switcher became AppKit views (`docs/features/browser-shell.md`). The description below is the M2 state.

A first pass of the chrome using the design system, replacing Xcode's template: dot-grid paper; a sidebar
card with the mark + "Aere" (New York italic), a **Spaces** section (five `ScribbleActionButton` chips
`aere.spaceButton.<theme>`, the current one circled in red), a **Today** section with the loading indicator;
a canvas card with the hero animation (`aere.heroMark`), title, a primary `ScribbleButtonStyle` button with
the pop effect, and the SwiftData "Add Item" check kept from M1 (M4 replaces SwiftData with SQLite).
`SpaceBezel` frames the window in the chosen Space's colour (`aere.spaceBezel`, accessibility value = theme
name). The selected Space is in-memory `@State` until M4 adds persistence. *(M4: Spaces are persisted in SQLite; the footer dots are `aere.spaceButton.<name>`.)*

---

## 5. Tests (`Aere BrowserE2ETests/Smoke/DesignSystemSmokeE2ETests.swift`)

Run (non-intrusive, inside the app):

```bash
xcodebuild test -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -destination "platform=macOS" \
  -only-testing:"Aere BrowserE2ETests" -derivedDataPath /tmp/aere-dd
```

| Test | Verifies |
|---|---|
| `testAppIconIsBundledAtFullResolutionWithInkAndCursorRed` | The build's own icon (`CFBundleIconName`) is in the bundle at 1024 px and has ink, red and paper pixels; its dark layer is there too, with chalk and the lighter red. |
| `testLogoMarkAndChromeIdentifiersRenderInTheMainWindow` | All `aere.*` M2 identifiers exist; the logo's bitmap has ink + red; it doesn't overlap the traffic lights. |
| `testLightAndDarkAppearanceSwitchPaperColors` | `-AppleInterfaceStyle Light/Dark`: window luminance > 0.75 vs < 0.25; dark mark uses the lighter red. |
| `testChoosingASpaceRetintsTheBezel` | Pressing `aere.spaceButton.blue` sets the bezel's value to `blue` and its ring pixels turn blue. |
| `testLoadingIndicatorAnimatesAndFreezesUnderReduceMotion` | Two captures 450 ms apart differ; with `--reduce-motion` they're identical and `isAnimating == false`. |
| `testMarkGeometryKeepsBrandRules` | One continuous stroke (starts at the left edge on the title bar, ends on the right edge, no gaps). Loops shrink and clear each other, the top edge and the left edge. The cursor stays inside the page at every travel position. Everything (with shadow) fits the canvas. Seeds are stable. |

Each test writes PNG snapshots to `/tmp/aere-e2e-snapshots/` for visual review.

## Hand-drawn boxes: how one is generated, and the variants (2026-12-04)

**How a box is made.** Every card, sidebar row, button, field and notice is `ScribblePen.roughRoundedRect(rect, radius:, seed:, wobble:, outline:)`, a pure function of its inputs (no randomness at draw time, so nothing shimmers on redraw):

1. **Seed.** `AereTheme.seed(for: "<id>")` (FNV-1a of a string such as a tab's UUID) names the element. `ScribblePen.variant(seed:)` turns it into a handful of numbers (below); `ScribbleNoise.wobble` (smooth value noise, two octaves) gives the slow wander of the line.
2. **Points.** The rounded rect (with four possibly different corner radii) is walked in pen order. Every ~5 pt a point is placed on the true outline and pushed along the outward normal by the offset: a slow wobble, plus a per-side bow.
3. **Path.** A Catmull-Rom curve through the points. The fill version closes exactly; the outline version keeps going past its start (the overlap) and lands beside its first line.
4. **Shadow / face / outline.** `ScribbleCardPainter.drawCard` fills the checker shadow from the fill shape moved by the shadow offset, fills the face from the fill shape, and strokes the outline shape in ink. Paths are cached per (seed, size, radius, wobble); a cached box is moved to its origin.

**What was wrong (#410).** The old outline drifted outward by `max(3, 3 x wobble)` pt over its last ~120 pt, which is the whole left edge of a sidebar row or card, then kept drifting through the overlap. Call sites inset the rect by 1 pt, so the stroke ended up 2 to 4 pt outside the view's bounds on the left and was clipped: the box looked open on the left with a stub drifting off the top-left corner. The pen also always started at the same place (just before the top-left corner), so every box had the same stub: the "all boxes look the same, unintentional" effect.

**Variant parameters** (`ScribblePen.BoxVariant`, all from the seed; the amplitudes scale with the box: `scale = clamp(shorter side / 40, 0.6, 1.4)`):

| Parameter | Range | Effect |
|---|---|---|
| `start` | 0...1 of the perimeter | where the pen touches down (any corner or mid-side) |
| `reversed` | 30 % true | pen runs anticlockwise |
| `lap` | 4...12 % of the perimeter, 3...40 pt | how far the pen runs past its start |
| `tail` | -1...1 | the closing tail lands inside (< 0) or flicks outside (> 0) its first line by 0.5...0.9 pt |
| `corner[4]` | x0.82...1.18 | radius per corner (circles and capsules stay round) |
| `bow[4]` | -1...0.3 x wobble | per-side lean, mostly inward |
| `secondPass` | ~35 % of boxes | a faint stroke ~1 pt inside one side (30...50 % of its length); only boxes >= 24 pt tall with a side >= 36 pt |

Guarantees: the outline is always closed on all four sides; outward offset is capped at 0.3 pt along the line and 0.8 pt at the tail, inward at 1.1 pt, so a stroke never leaves a 1 pt inset by more than ~1 pt nor crosses into content by more than ~1 pt. Not done: pressure (line width varying along the path) needs a filled stroke outline instead of one stroked path; the knobs for stronger variety are the `bow` and `corner` ranges and the `0.85` wobble gain in `buildBox`.

**Tests.** `ScribbleBoxesSmokeE2ETests`: contact sheets old vs new (`boxes-contact-<rows|buttons|cards>-<Light|Dark>.png`; the old generator is copied into the test), ink on all four sides of 72 rasterised boxes (the same metric fails for the old generator: worst side coverage new 1.0, old 0.0), determinism and purity (cache reset, moved rect, identical pixels), variety (72 distinct paths, starts spread, both directions and tail signs, parameter ranges over 500 seeds), bounds (<= 1.1 pt outside, <= 1.4 pt inside) and tiny boxes. `ScribbleBoxesUIProofE2ETests` writes window snapshots of the sidebar and Command Bar (`TEST_RUNNER_AERE_BOX_LABEL=before|after`). No existing pixel assertion depended on the old outline.
