# Space Colour (M11): Arc's and Zen's Theme Picker

Each Space can have a custom colour, like Arc's "Edit Theme Color" and Zen's "Edit Theme".
- Place one to three colours on a dot pad. They blend across the frame and the sidebar.
- The colours follow a harmony (complementary, split complementary, analogous, triadic…), so dragging the main colour moves the others with it.
- Choose how strong the colour is (the wave slider), add film grain (the dial), and set the sidebar to light, dark or auto.
- A Space without a custom colour keeps its preset theme (Paper, Ink, Red, Blue, Moss) exactly as before.

**History.** The first version (a hand-drawn colour wheel with handles, sliders and Done / Cancel) looked dated. The second copied Zen's open-source gradient generator (`src/zen/spaces/ZenGradientGenerator.mjs`, `zen-gradient-generator.css`, `zen-panels/theme-picker.inc` in github.com/zen-browser/desktop) and Arc's theme picker almost exactly: a clean panel with a soft shadow. The current one keeps that layout and behaviour (dot pad, harmonies, preset pages, wave slider, 16-notch dial, no Done / Cancel) but draws everything in Aere's Scribble language, so it doesn't read as a copy of Zen.

## Opening it

- Right-click a Space dot → **Edit Theme Colour…** (`aere.menu.editSpaceColor`).
- Command Bar → **Edit Space Colour** (`AppCommand.spaceColor`; keywords include "color wheel", "space colour" and "theme color"). It also appears in the menu bar under **Tools**.
- Space editor → the **Custom…** chip (`aere.spaceThemeOption.custom`). It saves the editor's fields first, so a new Space is created and switched to, and then opens the picker for that Space. When a Space has a custom colour, the editor shows **Custom…** circled. Pressing a theme chip and saving replaces the custom colour (`updateSpace(…, clearsColor: true)`).
- Incognito windows have no picker. Their Space is always Ink.

## The picker (`SpaceColorPickerCard`, `aere.spaceColorPicker`)

An in-window overlay card (`OverlayCardView`) anchored to the Space's dot: a standard Scribble card 364 pt wide (paper face, wobbly ink outline, hard checker shadow) with its New York italic title "<Space> Colour" and the red marker underline. Its accessibility label is the same title.

**How it differs from Zen's picker** (what makes it Aere's):
- Everything is outlined in hand-drawn ink (`ScribblePen` loops and rough rounded rects) and sits on hard checker shadows; nothing has a blur shadow.
- The pad is a paper card with the Scribble dot grid, a faint dashed pencil circle where saturation is full, and dashed ink threads from the main dot to the others, so the harmony is visible.
- Dots are colour discs in a paper ring with an ink outline. The dragged dot lifts: its shadow grows by 2 pt.
- Glyphs are hand-drawn (the auto icon is coloured in with marker hatching).
- Red appears only on the title underline and the circle around the chosen preset, like the circle around the current Space's dot.
- The wave sits in a boxed paper field like Aere's text fields, with an ink capsule thumb on a checker shadow; the grain dial is a paper knob with hand-drawn tick marks and an ink pointer.
- "Intensity" and "Grain" have SF Rounded captions; the empty hint is in Noteworthy.

From top to bottom:

| Control | Identifier | Behaviour |
|---|---|---|
| Pad | `aere.spaceColorPad` | A paper square (radius 10) on a 3 pt checker shadow (`faceRect`), with a 9 pt dot grid, the dashed full-saturation circle and the harmony threads. The angle around the centre sets the hue (red at the top, clockwise) and the distance sets the saturation (`radius = face side / 2 − 26`, so the main dot stays inside). Its value is `SpaceColor.summary` (e.g. `2 colours, dark, #… #…`) or `empty`. |
| Empty hint | `aere.spaceColorEmptyHint` | "Click to add a colour" in Noteworthy, shown while the pad has no dots. |
| Dots | `aere.spaceColorDot.<n>` | Dot 0 is the main colour: 38 pt with a 4.5 pt paper ring, a 1.75 pt ink outline and a 3 pt checker shadow, drawn on top. The others are 24 pt with a 3 pt ring and a 2 pt shadow. Frames have a 6 pt margin for the shadow and stay centred on the colour's point. They don't take clicks themselves (`hitTest` → nil); the pad handles the mouse. |
| Scheme | `aere.spaceColorMode.light/auto/dark` | Three 28 pt hand-drawn icon buttons (sun, hatched half circle, moon) at the top of the pad. Hover shows a faint hand-drawn box; the current one adds an ink outline and has value `selected`. |
| + / − / harmony | `aere.spaceColorAdd`, `aere.spaceColorRemove`, `aere.spaceColorHarmony` | Icon buttons at the bottom of the pad. Disabled glyphs draw in faint ink. The harmony button's value is the harmony's raw value. |
| Preset pages | `aere.spaceColorPagePrevious`, `aere.spaceColorPageNext`, `aere.spaceColorPreset.<key>` | Hand-drawn arrows either side of nine 22 pt swatches outlined in ink. Seven pages (`SpaceColor.presetPages`): `soft-0…8`, `softBlend-…`, `pale-…`, `paleBlend-…`, `deep-…`, `deepBlend-…`, `grey-0…8`. Blend swatches are painted like Zen's (radial washes from the top corners over a linear wash from the bottom). The chosen one is circled in red (value `selected`). The card opens on the page holding the current colour. |
| Intensity | `aere.spaceColorIntensity` | A boxed paper field (26 pt, hairline ink outline) holding a sine wave whose amplitude grows with the value (0–7 pt, with a pen's slight unevenness), ink up to the thumb and faint ink after it, and an ink capsule thumb on a checker shadow that grows from 9 × 26 to 13 × 34 pt. Caption "Intensity". Accessibility role slider, value the percentage (`NSNumber`), increment/decrement ±10 %. |
| Grain | `aere.spaceColorGrain` | 16 hand-drawn tick marks round a ring (every fourth longer; ink up to the value, faint after), a paper knob on a checker shadow showing the grain, and a short ink pointer on the knob's edge. Caption "Grain". Dragging snaps to a notch (a full turn wraps to 0); a click without a drag steps one notch, wrapping. Accessibility increment/decrement step one notch without wrapping. |

**Pad mouse handling (`SpaceColorPadView`)**
- Pressing the main dot and dragging moves it; the harmony carries the others.
- Clicking another dot promotes it to the main colour on mouse up (`stops.swapAt(0, i)`, then the harmony is re-applied from the new main colour).
- Clicking the empty pad moves the main dot there, or places it when the pad is empty.

**Adding and removing colours**
- + from one colour → two, **complementary**. + from two → three: **analogous** if the two were single analogous, else **split complementary**. The limit is three.
- − from three → two (**analogous** becomes **single analogous**, anything else **complementary**); from two → one (no harmony); from one → none.
- With no dots, `card.color` is nil: the Space goes back to its preset theme when the card closes.
- The harmony button cycles the harmonies for the current count.

**Preview and saving** (there is no Done or Cancel, like Zen and Arc)
- Every change previews live on that window. `BrowserWindowController.spaceColorPreview` holds the colour and `reloadSidebar()` applies it to the bezel, the root view and the Space dot.
- A click outside the card keeps the change: `Workspace.updateSpaceColor` saves it and notifies every window.
- **Esc** drops the preview and puts the old colour back. The card accepts first responder and focuses itself when it joins a window, so a real Esc key reaches its `cancelOperation` (#110).
- If the card is replaced, or a Space switch removes it, `overlayDidDismiss` → `onClosed` drops the preview (#109).

## Model (`Design/SpaceColor.swift`)

```swift
struct SpaceColor: Codable, Hashable {
    struct Stop { var hue: Double; var saturation: Double }   // pad position, both 0…1
    enum Mode { case light, auto, dark }
    enum Harmony: String { case complementary, singleAnalogous, splitComplementary, analogous, triadic }
    var stops: [Stop]          // 1…3, stop 0 = the main colour
    var harmony: Harmony?      // nil for one colour, or a colour saved before harmonies
    var intensity: Double      // 0 = barely tinted paper … 1 = as vivid as stays legible
    var grain: Double          // 0…1
    var mode: Mode
}
```

**Harmonies** (Zen's angles, in degrees from the main colour): complementary [180], single analogous [310], split complementary [150, 210], analogous [50, 310], triadic [120, 240]. `applyingHarmony()` puts every other stop at `main.hue + angle / 360` with the main stop's saturation; `init` and decoding apply it. `Harmony.options(forCount:)` lists the harmonies for 2 or 3 colours.

**Storage**
- Stored as sorted-key JSON in `spaces.color` (schema **v10**, `ALTER TABLE spaces ADD COLUMN color TEXT`). NULL means the Space uses its preset `theme`. `harmony` was added to the JSON without a migration: it is optional, so JSON saved by the first version decodes with no harmony and its stops stay where they were. Dragging such a colour's main dot keeps the others' offsets, as the first version did.
- `SpaceRecord.color` is that JSON string; `Space.color` is the decoded value.
- `SpaceColor.decode` returns nil for bad JSON or an unknown mode.
- Decoding normalises the colour: at most 3 stops (a default stop if none), hue wrapped into 0..<1, saturation and the sliders clamped to 0…1, non-finite sliders reset, and a harmony that doesn't fit the number of stops dropped.

**Tints (`tint(_:dark:)`)**
- In light mode, the pad colour `HSB(h, s·(0.30+0.70·i), 1−0.12·i)` is mixed over light paper by `0.25+0.75·i`.
- In dark mode, `HSB(h, s·(0.55+0.35·i), 0.30+0.38·i)` is mixed over dark paper by `0.35+0.65·i`.
- **Legibility guard:** if ink text (light) or chalk text (dark) on the result falls below **7 : 1** (`minimumContrast`), a binary search finds the largest mix that keeps 7 : 1 (#108). The test sweeps 40 hues × 4 saturations × 5 intensities × both modes; the worst case is exactly 7.00 : 1 (`M11-METRIC`).
- Dots and swatches show the raw colour (`SpaceColor.dotColor`: `HSB(h, s, 1)`, brightness 0.88 in dark), like Zen's dots.

**Presets** come from Zen's palette, mapped onto Aere's tints: soft (intensity 0.6, auto), pale (0.3, light), deep (0.75, dark), each as single colours and as three-colour analogous blends, plus nine greys from white to black (saturation 0; the last five dark).

## Painting (`SpaceBackdrop`)

**Where the blend is drawn**
- With a custom colour, `BrowserRootView` paints the blend behind everything. The Space bezel then draws only its inner ink edge, so the frame shows the blend.
- `SidebarView` paints the same blend with the root view's bounds as its canvas, so the frame and the sidebar meet without a seam.
- Space dots use `fillDisc`.

**The layers**, in order:
1. The blend, a mesh-like gradient like Zen's: the base is the average of the colours; the last colour washes up from the bottom to 60 % of the height; with three colours the second washes in radially from the top-right; the first washes in radially from the top-left. One colour just fills.
2. The Scribble dot grid in ink at 10 % (14 % in dark).
3. Grain: a fixed, seeded 128 px grey noise tile drawn with `.overlay` at `grain × 0.55` alpha, so it never shimmers.

**Light / dark mode**
- `BrowserRootView.spaceColor` sets `appearance` on the sidebar, header and bezel: `.aqua` for light, `.darkAqua` for dark, nil (inherited) for auto.
- The page card (and so the `WKWebView`'s `prefers-color-scheme`) and the overlays keep the window's appearance.
- The root view resolves dark from `mode` and the system appearance itself, because setting its own appearance would reach the page.

**Accessibility value of the bezel:** the theme's raw value, or `custom`. The Space dot's help is the same.

**Brand rule exception:** gradients appear only here, because they are the user's own colours. Everything drawn on top, and the whole picker, stays Scribble.

## Tests (`Smoke/SpaceColorSmokeE2ETests.swift`, 3 tests)

1. **`testDotPadHarmoniesPreviewLiveAndPersist`**
   - Opens the picker from the Space dot's menu: the pad is `empty`, the hint shows, + and − are disabled.
   - A real click on the pad places a green main dot. The bezel becomes `custom`, the frame pixel turns green, and nothing is saved yet.
   - A real drag moves the main dot to blue.
   - + → complementary (180°); + → split complementary (150° / 210°), + disabled; the harmony button → analogous (50° / 310°).
   - Dragging the main dot keeps the analogous offsets. Clicking dot 1 promotes it. − → single analogous.
   - Dark: the sidebar turns dark, the page card stays light, the frame pixel is dark.
   - A real click at 90 % of the wave track gives 0.90 (AX 90). A real drag round the dial gives 8/16; a click steps to 9/16; an accessibility decrement goes back.
   - A click outside saves it; after a relaunch with the same storage the colour, harmony and dark sidebar are back and the picker reopens with two dots.
   - The relaunch is in Dark Mode, so the snapshots cover the picker in both appearances.
   - Snapshots: `space-colour-picker-empty`, `space-colour-picker`, `space-colour-window-dark`, `space-colour-picker-dark`, `space-colour-after-relaunch`.
2. **`testPresetPagesEscapeRemoveAllEditorAndCommand`**
   - The Command Bar ("color wheel") opens it on page 0 (← disabled, 9 swatches). → shows page 1 only. `softBlend-1` previews three analogous colours (snapshot `space-colour-picker-preset`).
   - The card is first responder; a real Esc key closes it and restores Paper.
   - `deep-8` + click outside keeps it (snapshot `space-colour-window-deep`); reopening lands on page 4 with `deep-8` selected.
   - − to an empty pad + click outside puts the preset theme back.
   - The Space editor shows Custom… selected; choosing Blue and saving clears the colour.
   - New Space "Studio" → Custom… creates it, switches to it and opens its picker; a preset + click outside saves it for Studio only. Back on Home the bezel is Blue and the sidebar light.
3. **`testTintsHarmoniesPresetsAndStorage`**
   - The contrast sweep, and that vivid is more saturated than pale.
   - Harmony options per count, triadic placement, a harmony that doesn't fit is dropped.
   - 7 pages × 9 presets with unique keys.
   - JSON round trip, JSON without a harmony keeps its stops, garbage and nil input, clamping of out-of-range JSON, `AereStore.schemaVersion == 10`.

## Not done / differences from Zen and Arc

- The window doesn't animate between colours; the preview redraws on every drag event.
- No eyedropper, hex entry or Zen's custom colour list.
- Zen's dots and gradient use the raw colours; here the window uses the contrast-guarded tints, so very vivid picks look softer on the frame than on the pad.
- The theme presets keep their solid face bezel. Only custom colours tint the sidebar.
- Incognito windows can't be recoloured.
