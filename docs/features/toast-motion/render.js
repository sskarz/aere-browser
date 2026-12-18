// node render.js <outDir> <opt> <theme> [stills t1,t2,...] [fps]
const { chromium } = require('playwright');
const fs = require('fs'), path = require('path');
(async () => {
  const [out, opt, theme, stillsArg, fpsArg] = process.argv.slice(2);
  const browser = await chromium.launch();
  const page = await browser.newPage();
  await page.goto('file://' + path.resolve(__dirname, 'toasts.html'));
  await page.evaluate(() => window.ready);
  const total = await page.evaluate(() => window.TOTAL);
  const fps = Number(fpsArg || 60);
  fs.mkdirSync(out, { recursive: true });
  const times = stillsArg && stillsArg !== '-' ? stillsArg.split(',').map(Number) : [...Array(Math.round(total * fps)).keys()].map(i => i / fps);
  let i = 0; const t0 = Date.now();
  for (const t of times) {
    const url = await page.evaluate(([t, th, o]) => window.render(t, th, o), [t, theme, opt]);
    const name = stillsArg && stillsArg !== '-' ? `still-${t.toFixed(2)}.jpg` : String(i).padStart(5, '0') + '.jpg';
    fs.writeFileSync(path.join(out, name), Buffer.from(url.split(',')[1], 'base64')); i++;
  }
  console.log(`${opt} ${theme}: ${i} frames, ${((Date.now() - t0) / i).toFixed(1)} ms/frame, total ${total.toFixed(2)} s`);
  await browser.close();
})();
