// Renders tools/dmg/background.html to background.png (660×400) and background@2x.png (1320×800) next to it.
// Run after changing the picture: `node tools/dmg/render-background.mjs` (needs Playwright's Chromium and the
// network for the two Google fonts). The PNGs are committed; the release script only uses them.
import { chromium } from 'playwright';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
const browser = await chromium.launch();
try {
  for (const scale of [1, 2]) {
    const page = await browser.newPage({ viewport: { width: 660, height: 400 }, deviceScaleFactor: scale });
    await page.goto(pathToFileURL(path.join(here, 'background.html')).href, { waitUntil: 'networkidle' });
    await page.evaluate(() => document.fonts.ready);
    const name = scale === 1 ? 'background.png' : `background@${scale}x.png`;
    await page.screenshot({ path: path.join(here, name), omitBackground: false });
    await page.close();
    console.log(`wrote tools/dmg/${name}`);
  }
} finally {
  await browser.close();
}
