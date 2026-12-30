// The words of the test slides as `slide-words.js` finds them, and their pictures without them, into a folder:
//   node tools/canvas/powerpoint.mjs <folder>      then `AERE_SLIDES=<folder> swift test --filter SlidesFile` writes <folder>/slides.pptx there.
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { slides, deck } from './deck.mjs';

const { chromium } = createRequire(import.meta.url)('playwright');
const script = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../../Aere Browser/Agents/Artifacts/Canvas/slide-words.js'), 'utf8');
export const wordsOf = async (page, html) => { await page.setContent(html); return JSON.parse(await page.evaluate(script)); };

if (process.argv[2]) {
  const folder = process.argv[2], browser = await chromium.launch(), page = await browser.newPage({ viewport: { width: 1280, height: 720 }, deviceScaleFactor: 2 }), list = [];
  fs.mkdirSync(folder, { recursive: true });
  for (const frame of JSON.parse(deck).frames) {
    await page.setContent(slides[frame.file]);
    await page.screenshot({ path: path.join(folder, `${frame.id}-page.png`) });
    list.push({ name: frame.name, picture: `${frame.id}.png`, words: await wordsOf(page, slides[frame.file]) });
    await page.screenshot({ path: path.join(folder, `${frame.id}.png`) });
  }
  fs.writeFileSync(path.join(folder, 'slides.json'), JSON.stringify(list, null, 1));
  await browser.close();
}
