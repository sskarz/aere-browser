# The design canvas, tested

`node tools/canvas/test.mjs` opens the canvas (`Aere Browser/Agents/Artifacts/Canvas`) in Chromium under the artifacts' own rules and uses it with a mouse, keys and fingers. It needs [Playwright](https://playwright.dev) (`npm install --global playwright`, `NODE_PATH="$(npm root --global)"`). A part of a name runs only those tests; `--shots <folder>` keeps pictures to look at.

`node tools/canvas/doc.test.mjs` does the same with a doc's page (`doc.md`, and `doc.html` as Aere writes it).

`shop.mjs` is the design they use. What the canvas and the app say to each other is in [designs.md](../../docs/features/designs.md).
