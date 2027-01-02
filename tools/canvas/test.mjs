// Tests of the design canvas (Aere Browser/Agents/Artifacts/Canvas) in a real browser, with the artifacts' own rules.
//   node tools/canvas/test.mjs [part of a test's name …]      (needs Playwright; --shots <folder> keeps pictures)
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { files, design } from './shop.mjs';
import { slides, deck } from './deck.mjs';
import { wordsOf } from './powerpoint.mjs';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const here = path.dirname(fileURLToPath(import.meta.url)), code = path.join(here, '../../Aere Browser/Agents/Artifacts/Canvas');
const rules = fs.readFileSync(path.join(here, '../../Aere AgentKit/Remote/RemoteArtifact.swift'), 'utf8');
const args = process.argv.slice(2), shotsAt = args.includes('--shots') ? args.splice(args.indexOf('--shots'), 2)[1] : null;
if (shotsAt) fs.mkdirSync(shotsAt, { recursive: true });

// MARK: The page, as the app writes it, under the rules the app sends with it

const policy = "default-src 'none'; script-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net https://unpkg.com https://cdnjs.cloudflare.com; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com https://cdn.jsdelivr.net; font-src 'self' data: https://fonts.gstatic.com; img-src 'self' data: blob:; media-src 'self' data: blob:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'";
const scripts = ['canvas-design', 'canvas-page', 'canvas', 'canvas-hands', 'canvas-slides', 'canvas-parts'];
const pageOf = (state) => `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1"><link rel="stylesheet" href="/canvas.css"></head><body><script>window.sent=[];window.aereCanvasHost=(text)=>sent.push(JSON.parse(text))</script><script type="application/json" id="aere-state">${JSON.stringify(state).replace(/</g, '\\u003c')}</script>${scripts.map((name) => `<script src="/${name}.js"></script>`).join('')}</body></html>`;
let state = {}, asked = [];
const server = http.createServer((request, response) => {
  const name = request.url.split('?')[0];
  asked.push(name);
  const origin = `http://127.0.0.1:${server.address().port}`;
  const canvasPolicy = `default-src 'none'; script-src 'self' ${origin} 'unsafe-inline'; style-src 'self' ${origin} 'unsafe-inline' aere-artifact://kit; font-src 'self' ${origin} data:; img-src 'self' ${origin} data: blob:; media-src 'self' ${origin} data: blob:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'self' ${origin}`;
  const send = (type, body, status = 200, csp = policy) => { response.writeHead(status, { 'Content-Type': type, 'Content-Security-Policy': csp }); response.end(body); };
  if (name === '/') return send('text/html', pageOf(state), 200, canvasPolicy);
  if (name === '/canvas.css' || scripts.some((item) => name === `/${item}.js`)) return send(name.endsWith('css') ? 'text/css' : 'text/javascript', fs.readFileSync(path.join(code, name.slice(1))));
  if (name === '/boards/shared.css') return send('text/css', 'body { background: rgb(1, 2, 3); }');
  if (name === '/boards/shared.js') return send('text/javascript', "document.documentElement.dataset.shared = '1'; document.getElementById('btn').addEventListener('click', () => { const count = document.getElementById('count'); count.textContent = String(Number(count.textContent) + 1); });");
  send('text/plain', '', 404);
}).listen(0, '127.0.0.1');
await new Promise((done) => server.once('listening', done));
const address = `http://127.0.0.1:${server.address().port}`;

// MARK: Helpers

const mac = { width: 1200, height: 800 };
const tests = [];
const test = (name, body, options = {}) => tests.push({ name, body, options });

class Lab {
  constructor(page) { this.page = page; }
  js(body, arg) { return this.page.evaluate(body, arg); }
  settle() { return this.js(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)))); }
  /// The middle of what `selector` finds in a frame, on the screen.
  async at(frame, selector, across = 0.5, down = 0.5) {
    await this.settle();
    return this.js(([frame, selector, across, down]) => { const f = canvas.frame(frame), r = canvas.rectOf(f, canvas.pageOf(f).doc.querySelector(selector)); return [r.left + r.width * across, r.top + r.height * down]; }, [frame, selector, across, down]);
  }
  async click(frame, selector, options, across, down) { const [x, y] = await this.at(frame, selector, across, down); await this.page.mouse.click(x, y, options); await this.settle(); }
  async drag(from, to, steps = 6) { const { mouse } = this.page; await mouse.move(...from); await mouse.down(); await mouse.move(from[0] + (to[0] - from[0]) / 2, from[1] + (to[1] - from[1]) / 2, { steps }); await mouse.move(...to, { steps }); await mouse.up(); await this.settle(); }
  async press(id) { await this.page.locator(`[data-id="${id}"]`).click(); await this.settle(); }
  async key(...keys) { for (const key of keys) await this.page.keyboard.press(key); await this.settle(); }
  /// What the app was told: the messages with `name`, after everything held back was sent.
  async told(name) { await this.js(() => aereCanvas.flush()); return this.js((name) => sent.filter((item) => name in item).map((item) => item[name]), name); }
  async file(name) { return this.js((name) => canvas.files[name], name); }
  style(frame, selector, name) { return this.js(([frame, selector, name]) => { const el = canvas.pageOf(canvas.frame(frame)).doc.querySelector(selector); return el.ownerDocument.defaultView.getComputedStyle(el).getPropertyValue(name); }, [frame, selector, name]); }
  picked() { return this.js(() => canvas.described()); }
  async shot(name) { if (shotsAt) { await this.settle(); await this.page.waitForTimeout(220); await this.page.screenshot({ path: path.join(shotsAt, `${name}.png`) }); } }
}
const near = (a, b, by = 1.5, what = '') => assert.ok(Math.abs(a - b) <= by, `${what} ${a} is not near ${b}`);
const command = process.platform === 'darwin' ? 'Meta' : 'Control';

// MARK: Tests

test('draws the frames, and nothing in them runs', async (lab) => {
  assert.deepEqual(await lab.js(() => [...canvas.pages.values()].map((part) => part.state)), ['', '', '']);
  assert.ok(!(await lab.js(() => canvas.pageOf(canvas.frame('page')).body.innerText)).includes('SCRIPT RAN'));
  assert.ok(await lab.js(() => canvas.heightOf(canvas.frame('checkout')) > 850), 'as tall as its page');
  await lab.shot('all');
});

test('a hostile page reaches nothing', async (lab) => {
  assert.equal(await lab.js(() => window.stolen), undefined);
  assert.equal(await lab.js(() => canvas.design.frames.length), 1);
  assert.ok(!asked.some((name) => /steal|out|form|child/.test(name)), String(asked));
  await lab.click('page', '#go');
  await lab.page.waitForTimeout(400);
  assert.ok(lab.page.url().startsWith(address + '/'));
  assert.ok(!asked.some((name) => /steal|out|form|child/.test(name)), String(asked));
}, { state: { files: { 'page.html': `<!doctype html><html><head><meta http-equiv="refresh" content="0;url=/out-refresh"><base href="/out-base/"></head><body style="padding:40px">
  <img src="x" onerror="parent.stolen=1"><svg onload="parent.stolen=2"></svg><script>parent.stolen=3;parent.sent.push(1)</script>
  <iframe src="/child"></iframe><iframe srcdoc="<script>parent.parent.stolen=4</script>"></iframe><object data="/out-object"></object><embed src="/out-embed">
  <a id="go" href="javascript:parent.stolen=5" target="_top" onclick="parent.stolen=6" style="display:block;padding:20px">Go</a><form action="/form"><button autofocus onfocus="parent.stolen=7">Send</button></form>
  <details open ontoggle="parent.stolen=8"></details><style>@import "http://127.0.0.1:9/import";body{background:url(http://127.0.0.1:9/out)}</style></body></html>` }, design: '{"frames":[{"file":"page.html","width":600,"height":400}]}' } });

test('picks what is meant, tells the app, and Escape goes up', async (lab) => {
  await lab.click('page', 'p b');
  assert.deepEqual(await lab.picked(), { frame: 'page', frameName: 'Page', file: 'page.html', name: 'Text on Page', kind: 'Text', words: 'For any kettle, tea or cup in the shop. By email, or in a little box.', selector: 'body > main > section > p' });
  await lab.shot('picked');
  await lab.click('page', '.gift svg');
  assert.equal((await lab.picked()).kind, 'Picture');
  await lab.key('Escape');
  assert.equal((await lab.picked()).kind, 'Gift card');
  await lab.key('Escape', 'Escape');
  assert.equal((await lab.picked()).name, 'Page');
  await lab.key('Escape');
  assert.equal(await lab.picked(), null);
  await lab.key('Escape');
  assert.equal((await lab.told('escape')).length, 1);
  assert.equal((await lab.told('picked')).at(-1), null);
});

test('moves a thing, and one undo puts it back', async (lab) => {
  const before = await lab.file('page.html'), from = await lab.at('page', '.gift', 0.2, 0.8);
  await lab.drag(from, [from[0] + 60, from[1] + 91]);
  const moved = await lab.style('page', '.gift', 'translate'), zoom = await lab.js(() => canvas.zoom);
  near(parseFloat(moved), 60 / zoom, 8, 'across');
  const [changed] = await lab.told('changed');
  assert.equal(changed.steps, 1);
  assert.deepEqual(Object.keys(changed.files), ['page.html']);
  assert.ok(changed.files['page.html'].includes('translate:'));
  assert.ok(!changed.files['page.html'].includes('data-aere-own') && !changed.files['page.html'].includes('data-card="on"'), 'nothing of ours in the file');
  assert.ok(changed.files['page.html'].includes("document.body.append('SCRIPT RAN')"), 'its own script stays');
  await lab.key(`${command}+z`);
  assert.equal(await lab.style('page', '.gift', 'translate'), 'none');
  assert.equal(await lab.file('page.html'), before, 'the very same text');
  await lab.key(`${command}+Shift+z`);
  assert.equal(await lab.style('page', '.gift', 'translate'), moved);
  assert.equal((await lab.picked()).kind, 'Gift card');
});

test('Escape in the middle of a move leaves all as it was', async (lab) => {
  const from = await lab.at('page', '.gift', 0.2, 0.8);
  await lab.page.mouse.move(...from);
  await lab.page.mouse.down();
  await lab.page.mouse.move(from[0] + 50, from[1] + 50, { steps: 5 });
  await lab.key('Escape');
  await lab.page.mouse.up();
  await lab.settle();
  assert.equal(await lab.style('page', '.gift', 'translate'), 'none');
  assert.equal((await lab.told('changed')).length, 0);
});

test('sizes a picture in its shape and words by width alone', async (lab) => {
  await lab.click('page', 'h1');
  const corner = async (name) => { const r = await lab.js((name) => { const r = document.querySelector(`.mark .${name}`).getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; }, name); return r; };
  let at = await corner('br');
  const wide = parseFloat(await lab.style('page', 'h1', 'width'));
  await lab.drag(at, [at[0] + 50, at[1] + 30]);
  near(parseFloat(await lab.style('page', 'h1', 'width')), wide + 50 / (await lab.js(() => canvas.zoom)), 3);
  assert.equal(await lab.js(() => canvas.pageOf(canvas.frame('page')).doc.querySelector('h1').style.height), '');
  await lab.click('page', '.gift svg');
  const ratio = parseFloat(await lab.style('page', '.gift svg', 'width')) / parseFloat(await lab.style('page', '.gift svg', 'height'));
  at = await corner('br');
  await lab.drag(at, [at[0] + 20, at[1] + 2]);
  near(parseFloat(await lab.style('page', '.gift svg', 'width')) / parseFloat(await lab.style('page', '.gift svg', 'height')), ratio, 0.05);
});

test('types over words, and bold stays bold', async (lab) => {
  await lab.click('page', 'p b', { clickCount: 2 });
  assert.equal(await lab.js(() => !!canvas.typing), true);
  await lab.shot('typing');
  await lab.page.keyboard.type('mug');
  await lab.settle();
  await lab.key('End');
  await lab.page.keyboard.type('!');
  await lab.key('Escape');
  const text = await lab.js(() => canvas.pageOf(canvas.frame('page')).doc.querySelector('p').innerHTML);
  assert.match(text, /<b>.*mug.*<\/b>/);
  assert.ok(text.includes('!'));
  assert.equal((await lab.told('changed')).reduce((sum, item) => sum + item.steps, 0), 1, 'one step');
  await lab.key(`${command}+z`);
  assert.match(await lab.js(() => canvas.pageOf(canvas.frame('page')).doc.querySelector('p').innerHTML), /<b>cup in the shop<\/b>/);
});

test('Enter types over everything, with several lines', async (lab) => {
  await lab.click('page', 'h1');
  await lab.key('Enter');
  assert.equal(await lab.js(() => getComputedStyle(document.querySelector('.cv')).cursor), 'text');
  await lab.page.keyboard.type('Slow');
  await lab.key('Enter');
  await lab.page.keyboard.type('mornings');
  await lab.settle();
  await lab.shot('typed');
  await lab.key(`${command}+Enter`);
  assert.equal(await lab.js(() => canvas.pageOf(canvas.frame('page')).doc.querySelector('h1').innerHTML), 'Slow<br>mornings');
  await lab.key('Enter', 'ArrowUp', 'Home');
  await lab.page.keyboard.type('X');
  await lab.key('Escape');
});

test('the caret goes up and down the page\'s own lines', async (lab) => {
  await lab.click('page', 'h1');
  await lab.key('Enter');
  const at = () => lab.js(() => canvas.typing.focus);
  await lab.key('ArrowRight');
  const end = await at();
  await lab.key('ArrowUp');
  const up = await at();
  assert.ok(up < end && up > 0, `${up} < ${end}`);
  await lab.key('ArrowDown');
  near(await at(), end, 0);
  await lab.key('Home');
  const start = await at();
  assert.ok(start < end && start > up - 12);
  await lab.key('Escape');
  assert.equal((await lab.told('changed')).length, 0, 'looking is no change');
});

test('the bar changes size and colour', async (lab) => {
  await lab.click('page', '.cta');
  await lab.press('bigger');
  near(parseFloat(await lab.style('page', '.cta', 'font-size')), 20, 0.1);
  await lab.page.locator('.quick [data-colour="#14201e"]').click();
  await lab.settle();
  assert.equal(await lab.style('page', '.cta', 'background-color'), 'rgb(20, 32, 30)');
  await lab.press('ask');
  assert.equal((await lab.told('ask'))[0].name, 'Button on Page');
  assert.equal((await lab.told('changed')).reduce((sum, item) => sum + item.steps, 0), 2);
});

test('the panel: words, weight, size, where it goes', async (lab) => {
  await lab.click('page', '.cta');
  await lab.press('panel');
  await lab.shot('look');
  await lab.page.locator('.panel [data-id="words"]').fill('Take this one');
  await lab.page.locator('.panel [data-id="words"]').blur();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.pageOf(canvas.frame('page')).doc.querySelector('.cta').textContent), 'Take this one');
  await lab.press('weight');
  await lab.press('menu.weight.800');
  assert.equal(await lab.style('page', '.cta', 'font-weight'), '800');
  await lab.press('goesTo');
  await lab.press('menu.goesTo.phone');
  assert.ok((await lab.file('page.html')).includes('href="phone.html"'));
  await lab.page.locator('.panel [data-id="corners"]').evaluate((el) => { for (const value of [20, 25, 30]) { el.value = value; el.dispatchEvent(new Event('input')); } el.dispatchEvent(new Event('change')); });
  await lab.settle();
  assert.equal(await lab.style('page', '.cta', 'border-top-left-radius'), '30px');
  assert.equal((await lab.told('changed')).reduce((sum, item) => sum + item.steps, 0), 4, 'a whole drag is one step');
  await lab.press('panel.close');
  assert.equal(await lab.page.locator('.panel').count(), 0);
});

test('layers pick, dials turn', async (lab) => {
  await lab.js(() => aereCanvas.panel('layers'));
  await lab.settle();
  await lab.shot('layers');
  await lab.page.locator('.lay', { hasText: '€50' }).click();
  await lab.settle();
  assert.equal((await lab.picked()).words, '€50');
  await lab.press('dials.phone');
  await lab.shot('dials');
  await lab.press('dial.card');
  assert.equal(await lab.style('page', '.gift', 'visibility'), 'hidden');
  await lab.page.locator('.panel [data-colour="#5a2145"]').click();
  await lab.settle();
  assert.equal(await lab.style('phone', '.b', 'background-color'), 'rgb(90, 33, 69)');
  const told = await lab.told('changed'), last = JSON.parse(told.at(-1).design);
  assert.deepEqual(told.at(-1).files, {}, 'the pages\' files stay as they are');
  assert.equal(last.dials[0].value, '#5a2145');
  assert.equal(last.dials[3].value, false);
  await lab.key(`${command}+z`, `${command}+z`);
  assert.equal(await lab.style('page', '.gift', 'visibility'), 'visible');
});

test('frames: moved, named, added, doubled, deleted and back', async (lab) => {
  const name = lab.page.locator('.nm[data-frame="phone"] b'), r = await name.boundingBox();
  await lab.drag([r.x + 10, r.y + 6], [r.x + 100, r.y + 46]);
  const zoom = await lab.js(() => canvas.zoom);
  near(await lab.js(() => canvas.frame('phone').x), 1080 + 90 / zoom, 8 / zoom);
  await name.dblclick();
  await lab.page.keyboard.type('On a phone');
  await lab.key('Enter');
  assert.equal(await lab.js(() => canvas.frame('phone').name), 'On a phone');
  await lab.key(`${command}+d`);
  assert.equal(await lab.js(() => canvas.design.frames.length), 4);
  assert.equal(await lab.js(() => canvas.pages.get(canvas.pick.frame.id).state), '');
  const file = await lab.js(() => canvas.pick.frame.file);
  await lab.key('Delete');
  assert.equal(await lab.js(() => canvas.design.frames.length), 3);
  const told = await lab.told('changed');
  assert.equal(told.at(-1).files[file], null);
  await lab.key(`${command}+z`);
  assert.equal(await lab.js(() => canvas.design.frames.length), 4);
  assert.ok((await lab.file(file)).includes('slow morning'));
  await lab.key('f');
  await lab.drag([700, 500], [800, 640]);
  assert.equal(await lab.js(() => canvas.design.frames.length), 5);
  assert.equal(await lab.js(() => canvas.tool), 'select');
  await lab.key(`${command}+z`, `${command}+z`);
  assert.equal(await lab.js(() => canvas.design.frames.length), 3);
  assert.equal((await lab.told('changed')).at(-1).files[file], null);
});

test('notes, words and the pencil', async (lab) => {
  await lab.key('n');
  await lab.page.mouse.click(900, 650);
  await lab.settle();
  await lab.page.keyboard.type('Warmer');
  await lab.key('Escape');
  assert.equal(await lab.js(() => canvas.design.notes.at(-1).text), 'Warmer');
  await lab.key('p');
  await lab.drag([760, 600], [900, 560], 12);
  await lab.key('p');
  assert.equal(await lab.js(() => canvas.design.lines.length), 1);
  await lab.key('t');
  const at = await lab.at('checkout', '.tall');
  await lab.page.mouse.click(...at);
  await lab.settle();
  await lab.key('Escape');
  await lab.key('t');
  await lab.page.mouse.click(at[0], (await lab.at('checkout', 'h2'))[1] - 12);
  await lab.settle();
  await lab.key('Escape');
  await lab.shot('notes');
  const all = JSON.parse((await lab.told('changed')).at(-1).design);
  assert.equal(all.notes.length, 2);
  assert.equal(all.lines.length, 1);
});

test('CRUD: text, note, box and frame delete from visible bars, with undo and redo', async (lab) => {
  const undo = lab.page.locator('[data-id="undo"]'), redo = lab.page.locator('[data-id="redo"]');
  assert.equal(await undo.isDisabled(), true, 'nothing to undo yet');
  assert.equal(await redo.isDisabled(), true, 'nothing to redo yet');

  // Text: select, delete from the floating bar, undo and redo.
  await lab.click('page', 'h1');
  assert.equal(await lab.page.locator('.quick [data-id="delete"]').isVisible(), true);
  await lab.press('delete');
  assert.equal(await lab.js(() => !!canvas.pageOf(canvas.frame('page')).doc.querySelector('h1')), false);
  assert.ok(!(await lab.file('page.html')).includes('<h1'), 'the file no longer has it');
  assert.equal(await lab.picked(), null);
  assert.equal(await undo.isDisabled(), false);
  await lab.press('undo');
  assert.equal(await lab.js(() => !!canvas.pageOf(canvas.frame('page')).doc.querySelector('h1')), true);
  assert.equal((await lab.picked()).kind, 'Heading');
  assert.equal(await redo.isDisabled(), false);
  await lab.press('redo');
  assert.equal(await lab.js(() => !!canvas.pageOf(canvas.frame('page')).doc.querySelector('h1')), false);
  await lab.press('undo');

  // Sticky note: edit words in the panel, move, delete and undo.
  const note = lab.page.locator('.note[data-note="n1"]');
  await note.click();
  await lab.settle();
  assert.equal((await lab.picked()).name, 'Note');
  assert.equal(await lab.page.locator('.quick [data-id="delete"]').isVisible(), true);
  assert.equal(await lab.page.locator('.quick [data-id="note.type"]').isVisible(), true);
  await lab.press('panel');
  const noteWords = lab.page.locator('.panel [data-id="words"]');
  await noteWords.fill('Bring a blue kettle');
  await noteWords.blur();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.design.notes[0].text), 'Bring a blue kettle');
  assert.equal(await lab.page.locator('.note[data-note="n1"] .nw').innerText(), 'Bring a blue kettle');
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.notes[0].text), 'Ask Maya for a real photo of the blue kettle');
  await lab.press('panel.close');
  const noteW = await lab.js(() => canvas.design.notes[0].width), handle = await lab.page.locator('.mark .br').boundingBox();
  await lab.drag([handle.x + handle.width / 2, handle.y + handle.height / 2], [handle.x + handle.width / 2 + 30, handle.y + handle.height / 2 + 20]);
  assert.ok((await lab.js(() => canvas.design.notes[0].width)) > noteW, 'note resized');
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.notes[0].width), noteW);
  const box = await note.boundingBox(), x0 = await lab.js(() => canvas.design.notes[0].x);
  await lab.drag([box.x + box.width / 2, box.y + box.height / 2], [box.x + box.width / 2 + 42, box.y + box.height / 2 + 28]);
  near(await lab.js(() => canvas.design.notes[0].x), x0 + 42 / (await lab.js(() => canvas.zoom)), 2, 'note x');
  await lab.press('undo');
  near(await lab.js(() => canvas.design.notes[0].x), x0, 0.01, 'note x back');
  await note.click();
  await lab.press('delete');
  assert.equal(await lab.js(() => canvas.design.notes.length), 0);
  assert.equal(await undo.isDisabled(), false);
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.notes.length), 1);
  assert.equal((await lab.picked()).name, 'Note');

  // Box: delete from the floating bar, undo.
  await lab.click('checkout', '.tall');
  assert.equal((await lab.picked()).kind, 'Group');
  await lab.press('delete');
  assert.ok(!(await lab.file('checkout.html')).includes('class="tall"'));
  await lab.press('undo');
  assert.ok((await lab.file('checkout.html')).includes('class="tall"'));
  assert.equal((await lab.picked()).kind, 'Group');

  // Frame: delete from its floating bar, undo.
  await lab.page.locator('.nm[data-frame="phone"] b').click();
  await lab.settle();
  assert.equal(await lab.page.locator('.quick [data-id="delete"]').isVisible(), true);
  await lab.press('delete');
  assert.equal(await lab.js(() => canvas.design.frames.length), 2);
  assert.equal(await lab.js(() => !!canvas.frame('phone')), false);
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.frames.length), 3);
  assert.equal((await lab.picked()).name, 'Phone');
});

test('note quick bar edits the note as it is now after undo', async (lab) => {
  const note = lab.page.locator('.note[data-note="n1"]');
  await note.click();
  await lab.settle();
  await lab.press('delete');
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.notes.length), 1);
  await lab.press('panel');
  const words = lab.page.locator('.panel [data-id="words"]');
  await words.fill('Updated text');
  await words.blur();
  await lab.settle();
  await lab.press('panel.close');
  assert.equal(await lab.js(() => canvas.design.notes[0].text), 'Updated text');
  await lab.press('note.type');
  assert.equal(await lab.page.locator('.note textarea').inputValue(), 'Updated text');
  await lab.key('Escape');
  assert.equal(await lab.js(() => canvas.design.notes[0].text), 'Updated text');
});

test('deleting the only frame keeps undo in the dock', async (lab) => {
  const solo = { files: { 'page.html': files['page.html'] }, design: JSON.stringify({ frames: [{ id: 'solo', name: 'Solo', file: 'page.html', x: 0, y: 0, width: 1000, height: 640 }] }) };
  await lab.js((state) => aereCanvas.load(state), solo);
  await lab.settle();
  await lab.page.locator('.nm[data-frame="solo"] b').click();
  await lab.settle();
  await lab.press('delete');
  assert.equal(await lab.js(() => canvas.design.frames.length), 0);
  assert.equal(await lab.js(() => document.querySelector('.bottom-dock').hidden), false);
  assert.equal(await lab.page.locator('[data-id="undo"]').isVisible(), true);
  assert.equal(await lab.page.locator('[data-id="undo"]').isDisabled(), false);
  assert.equal(await lab.js(() => document.querySelector('.zoom-pill').hidden), true);
  assert.equal(await lab.page.locator('[data-id="tool.pen"]').isVisible(), false);
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.frames.length), 1);
  assert.equal(await lab.page.locator('[data-id="tool.pen"]').isVisible(), true);
});

test('a selected frame keeps its bar on screen when scrolled', async (lab) => {
  await lab.page.locator('.nm[data-frame="page"] b').click();
  await lab.settle();
  assert.equal(await lab.page.locator('.quick [data-id="delete"]').isVisible(), true);
  await lab.js(() => canvas.setView(100, -400, 1));
  await lab.settle();
  await lab.settle();
  const r = await lab.page.locator('.quick').boundingBox();
  assert.ok(r && r.y >= 8 - 0.5 && r.y + r.height <= 800, `quick on screen: ${JSON.stringify(r)}`);
});

test('dock and zoom pill never overlap in narrow panes', async (lab) => {
  const measure = () => lab.js(() => {
    const dock = document.querySelector('.bottom-dock'), zoom = document.querySelector('.zoom-pill'), a = dock.getBoundingClientRect(), b = zoom.getBoundingClientRect();
    return { gap: b.left - a.right, scroll: dock.scrollWidth - dock.clientWidth, hidden: dock.hidden, zoomHidden: zoom.hidden };
  });
  for (const width of [560, 520, 420]) {
    await lab.page.setViewportSize({ width, height: 800 });
    await lab.settle();
    await lab.settle();
    const m = await measure();
    assert.equal(m.hidden, false, `dock visible at ${width}`);
    assert.equal(m.zoomHidden, false, `zoom visible at ${width}`);
    assert.ok(m.gap >= 0, `gap ${m.gap} at ${width}: ${JSON.stringify(m)}`);
  }
  await lab.page.setViewportSize({ width: 520, height: 800 });
  await lab.settle();
  await lab.settle();
  assert.ok((await measure()).scroll <= 1, 'dock fits at 520');
});

test('wheel and pinch keep the point under the pointer', async (lab) => {
  const at = await lab.at('page', '.gift');
  await lab.page.mouse.move(...at);
  const world = () => lab.js(([x, y]) => canvas.toWorld(x, y), at);
  const before = await world(), zoom = await lab.js(() => canvas.zoom);
  await lab.page.keyboard.down('Control');
  await lab.page.mouse.wheel(0, -60);
  await lab.page.keyboard.up('Control');
  await lab.settle();
  assert.ok(await lab.js(() => canvas.zoom) > zoom * 1.3);
  const after = await world();
  near(after[0], before[0]); near(after[1], before[1]);
  await lab.page.mouse.wheel(30, 40);
  await lab.page.waitForTimeout(80);
  near((await world())[0], before[0] + 30 / (await lab.js(() => canvas.zoom)), 2);
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  near(await lab.js(() => canvas.zoom), zoom, 0.001);
}, { plain: true });  // (Playwright halves the wheel on a sharp screen.)

test('comments: written, sent, answered, resolved', async (lab) => {
  await lab.js(() => aereCanvas.tool('comment'));
  await lab.settle();
  const at = await lab.at('page', 'h1', 0.3, 0.5);
  await lab.page.mouse.click(...at);
  await lab.settle();
  await lab.shot('comment');
  await lab.page.keyboard.type('Bigger');
  await lab.key('Enter');
  const [comment] = await lab.told('comment');
  assert.equal(comment.text, 'Bigger');
  assert.equal(comment.selector, 'body > main > section > h1');
  near(comment.at[0], 0.3, 0.02);
  await lab.js((comment) => { aereCanvas.tool('comment'); aereCanvas.comments([{ ...comment, id: 'c1', number: 1, state: 'sent' }]); }, comment);
  await lab.settle();
  const pin = await lab.page.locator('[data-id="pin.1"]').boundingBox();
  near(pin.x, at[0], 3);
  await lab.press('pin.1');
  assert.equal(await lab.page.locator('.th .wv').count(), 1);
  await lab.js((comment) => aereCanvas.comments([{ ...comment, id: 'c1', number: 1, state: 'answered', answer: 'Now twice the size.', by: 'Claude Code' }]), comment);
  await lab.settle();
  await lab.shot('answered');
  assert.ok((await lab.page.locator('.th').innerText()).includes('Now twice the size.'));
  // The part is gone: the pin stands where it was in the frame.
  await lab.js((comment) => aereCanvas.comments([{ ...comment, id: 'c1', number: 1, state: 'answered', answer: 'Now twice the size.', by: 'Claude Code', selector: '#gone' }]), comment);
  await lab.settle();
  near((await lab.page.locator('[data-id="pin.1"]').boundingBox()).x, at[0], 3);
  await lab.press('comment.resolve');
  assert.deepEqual((await lab.told('comment')).at(-1), { resolve: 'c1' });
  // The next one has no number before the app gives it one.
  await lab.js(() => { aereCanvas.comments([]); aereCanvas.tool('comment'); });
  await lab.settle();
  await lab.page.mouse.click(...at);
  await lab.settle();
  assert.equal(await lab.page.locator('.pin.top .pn').innerText(), '');
});

test('a new state from the agent keeps the view and what is picked', async (lab) => {
  await lab.click('page', 'h1');
  await lab.page.mouse.wheel(20, 20);
  await lab.settle();
  const view = await lab.js(() => aereCanvas.view());
  await lab.js(([files, design]) => aereCanvas.load({ files: { ...files, 'page.html': files['page.html'].replace('a slow morning', 'a quiet morning') }, design }), [files, design]);
  await lab.settle();
  await lab.page.waitForTimeout(100);
  assert.deepEqual(await lab.js(() => aereCanvas.view()), view);
  assert.ok((await lab.picked()).words.includes('quiet'));
});

test('frames that have no page yet are being drawn, or can be fixed', async (lab) => {
  await lab.shot('wet');
  assert.deepEqual(await lab.js(() => [...canvas.pages.values()].map((part) => part.state)), ['', 'wet', '']);
  await lab.js(() => aereCanvas.load({ isWorking: false }));
  await lab.settle();
  await lab.shot('broken');
  await lab.press('fix');
  assert.equal((await lab.told('fix'))[0].file, 'phone.html');
}, { state: { files: { ...files, 'phone.html': undefined }, isWorking: true } });

test('looking only: nothing changes', async (lab) => {
  await lab.click('page', 'h1');
  await lab.key('Delete', 't', 'f');
  await lab.drag(await lab.at('page', 'h1'), [600, 600]);
  assert.equal(await lab.picked(), null);
  assert.equal((await lab.told('changed')).length, 0);
}, { state: { canEdit: false } });

test('a small picture: no tools, and it says when all of it stands', async (lab) => {
  await lab.page.waitForFunction(() => document.documentElement.dataset.aereReady === '1');
  assert.equal(await lab.js(() => [...document.querySelectorAll('.ui')].filter((el) => el.offsetWidth).length), 0);
  await lab.shot('still');
  // The app makes a real one of it.
  await lab.js(() => aereCanvas.load({ isStill: false, canEdit: true }));
  await lab.settle();
  assert.ok(await lab.page.locator('.bottom-dock').isVisible());
  await lab.click('page', 'h1');
  assert.equal((await lab.picked()).kind, 'Heading');
}, { state: { canEdit: false, isStill: true } });

test('a multi-page design becomes ready without waiting for hidden tabs', async (lab) => {
  await lab.page.waitForFunction(() => document.documentElement.dataset.aereReady === '1');
  assert.equal(await lab.js(() => document.documentElement.dataset.aereReady), '1');
  const visibleHeading = await lab.js(() => document.querySelector('.fr:not(.away) iframe')?.contentDocument?.querySelector('h1')?.textContent ?? '');
  assert.ok(visibleHeading.length > 0, 'visible frame should render before signaling ready');
}, {
  state: {
    canEdit: false,
    isStill: true,
    design: JSON.stringify({
      pages: ['Mac', 'iPhone'],
      frames: [
        { id: 'mac', name: 'Mac', file: 'page.html', width: 1280, height: 800, x: 0, y: 0, page: 'Mac' },
        { id: 'phone', name: 'iPhone', file: 'phone.html', width: 390, height: 844, x: 0, y: 0, page: 'iPhone' },
      ],
    }),
  },
});

test('a failed iframe write preserves the prior view and never marks ready', async (lab) => {
  const result = await lab.js(() => new Promise((resolve) => {
    const place = document.createElement('div');
    document.body.append(place);
    const page = new Page('Fault');
    let failedCount = 0;
    const finish = (value) => { place.remove(); resolve(value); };
    page.show('<h1>Good</h1>', place, {
      width: 300,
      height: 200,
      ready: () => {
        const prior = page.view;
        const origCreate = document.createElement.bind(document);
        document.createElement = (tag, ...rest) => {
          const el = origCreate(tag, ...rest);
          if (tag === 'iframe') {
            Object.defineProperty(el, 'contentDocument', { get: () => null });
          }
          return el;
        };
        page.show('<h1>Broken</h1>', place, {
          width: 300,
          height: 200,
          ready: () => { document.createElement = origCreate; finish({ ok: false, reason: 'unexpected ready' }); },
          failed: () => {
            failedCount += 1;
            document.createElement = origCreate;
            finish({ ok: failedCount === 1 && page.view === prior && prior.isConnected, heading: page.body?.querySelector('h1')?.textContent });
          },
        });
      },
      failed: () => finish({ ok: false, reason: 'initial load failed' }),
    });
  }));
  assert.deepEqual(result, { ok: true, heading: 'Good' });
});

test('switching to a page whose frame fails to render clears aereReady', async (lab) => {
  await lab.page.waitForFunction(() => document.documentElement.dataset.aereReady === '1');
  const cleared = await lab.js(() => {
    const origCreate = document.createElement.bind(document);
    document.createElement = (tag, ...rest) => {
      const el = origCreate(tag, ...rest);
      if (tag === 'iframe') {
        Object.defineProperty(el, 'contentDocument', { get: () => null });
      }
      return el;
    };
    try {
      aereCanvas.setPage('iPhone');
    } finally {
      document.createElement = origCreate;
    }
    return document.documentElement.dataset.aereReady ?? null;
  });
  await lab.settle();
  const afterSettle = await lab.js(() => document.documentElement.dataset.aereReady ?? null);
  assert.equal(cleared, null, 'switching pages must clear aereReady immediately');
  assert.equal(afterSettle, null, 'failed replacement frame must not re-latch aereReady');
}, {
  state: {
    canEdit: false,
    isStill: true,
    design: JSON.stringify({
      pages: ['Mac', 'iPhone'],
      frames: [
        { id: 'mac', name: 'Mac', file: 'page.html', width: 1280, height: 800, x: 0, y: 0, page: 'Mac' },
        { id: 'phone', name: 'iPhone', file: 'phone.html', width: 390, height: 844, x: 0, y: 0, page: 'iPhone' },
      ],
    }),
  },
});

test('state-only load({ page }) clears aereReady when reselecting a pending tab', async (lab) => {
  await lab.page.waitForFunction(() => document.documentElement.dataset.aereReady === '1');
  const state = await lab.js(async () => {
    const origShow = Page.prototype.show;
    let holdB = true;
    Page.prototype.show = function (...args) {
      if (args[2]?.file === 'b.html' && holdB) {
        // Keep B's iframe created and marked as shown without invoking ready.
        const view = document.createElement('iframe');
        args[1].prepend(view);
        this.view = view;
        this.source = args[0];
        this.file = args[2].file;
        this.isInteractive = false;
        return;
      }
      return origShow.apply(this, args);
    };
    try {
      aereCanvas.setPage('B');
      await new Promise((r) => setTimeout(r, 20));
      aereCanvas.setPage('C');
      const start = Date.now();
      while (document.documentElement.dataset.aereReady !== '1' && Date.now() - start < 2000) {
        await new Promise((r) => setTimeout(r, 10));
      }
      const readyOnC = document.documentElement.dataset.aereReady ?? null;
      aereCanvas.load({ page: 'B' });
      const immediate = document.documentElement.dataset.aereReady ?? null;
      await new Promise((r) => setTimeout(r, 200));
      const settled = document.documentElement.dataset.aereReady ?? null;
      return { readyOnC, immediate, settled };
    } finally {
      holdB = false;
      Page.prototype.show = origShow;
    }
  });
  assert.deepEqual(state, { readyOnC: '1', immediate: null, settled: null });
}, {
  state: {
    canEdit: false,
    isStill: true,
    files: { 'a.html': files['page.html'], 'b.html': files['phone.html'], 'c.html': files['page.html'] },
    design: JSON.stringify({
      pages: ['A', 'B', 'C'],
      frames: [
        { id: 'a', name: 'A', file: 'a.html', width: 1280, height: 800, x: 0, y: 0, page: 'A' },
        { id: 'b', name: 'B', file: 'b.html', width: 390, height: 844, x: 0, y: 0, page: 'B' },
        { id: 'c', name: 'C', file: 'c.html', width: 1280, height: 800, x: 0, y: 0, page: 'C' },
      ],
    }),
  },
});

test('slide navigation clears aereReady when reselecting a pending slide', async (lab) => {
  await lab.page.waitForFunction(() => document.documentElement.dataset.aereReady === '1');
  const state = await lab.js(async () => {
    const origShow = Page.prototype.show;
    let holdTwo = true;
    Page.prototype.show = function (...args) {
      if (args[2]?.file === 'two.html' && holdTwo) {
        const view = document.createElement('iframe');
        args[1].prepend(view);
        this.view = view;
        this.source = args[0];
        this.file = args[2].file;
        this.isInteractive = false;
        return;
      }
      return origShow.apply(this, args);
    };
    try {
      aereCanvas.load({ view: { x: 0, y: 0, zoom: 1, isFitted: true, slide: 'two' } });
      await new Promise((r) => setTimeout(r, 20));
      aereCanvas.load({ view: { x: 0, y: 0, zoom: 1, isFitted: true, slide: 'three' } });
      const start = Date.now();
      while (document.documentElement.dataset.aereReady !== '1' && Date.now() - start < 2000) {
        await new Promise((r) => setTimeout(r, 10));
      }
      const readyOnThree = document.documentElement.dataset.aereReady ?? null;
      aereCanvas.load({ view: { x: 0, y: 0, zoom: 1, isFitted: true, slide: 'two' } });
      const immediate = document.documentElement.dataset.aereReady ?? null;
      await new Promise((r) => setTimeout(r, 200));
      const settled = document.documentElement.dataset.aereReady ?? null;
      return { readyOnThree, immediate, settled };
    } finally {
      holdTwo = false;
      Page.prototype.show = origShow;
    }
  });
  assert.deepEqual(state, { readyOnThree: '1', immediate: null, settled: null });
}, {
  state: {
    canEdit: false,
    isStill: true,
    files: { 'one.html': files['page.html'], 'two.html': files['phone.html'], 'three.html': files['page.html'] },
    design: JSON.stringify({
      slides: true,
      frames: [
        { id: 'one', name: 'One', file: 'one.html' },
        { id: 'two', name: 'Two', file: 'two.html' },
        { id: 'three', name: 'Three', file: 'three.html' },
      ],
    }),
  },
});

test('design.json is read and written as Aere does it', async (lab) => {
  const cases = JSON.parse(fs.readFileSync(path.join(code, 'design-cases.json'), 'utf8'));
  for (const one of cases.designs) assert.deepEqual((await lab.js((given) => Design.write(Design.read(given)), one.given)).split('\n'), one.written, one.name);
  for (const one of cases.dials) assert.deepEqual(await lab.js((dials) => Design.dialled(Design.read({ dials }).dials), one.dials), { css: one.css, attributes: one.attributes }, one.name);
  for (const name of cases.files.yes) assert.ok(await lab.js((name) => Design.isFile(name), name), name);
  for (const name of cases.files.no) assert.ok(!await lab.js((name) => Design.isFile(name), name), name);
});

test('in the dark', async (lab) => { await lab.click('page', 'h1'); await lab.js(() => aereCanvas.panel('look')); await lab.shot('dark'); }, { dark: true });

test('on a phone: a tap picks, the sheet changes it, two fingers zoom', async (lab) => {
  await lab.shot('phone');
  await lab.page.touchscreen.tap(...await lab.at('page', 'h1'));
  await lab.settle();
  assert.equal((await lab.picked()).kind, 'Heading');
  await lab.shot('phone-sheet');
  await lab.page.locator('.sheet [data-id="words"]').fill('Slow tea');
  await lab.page.locator('.sheet [data-id="words"]').blur();
  await lab.settle();
  assert.ok((await lab.file('page.html')).includes('Slow tea'));
  await lab.page.locator('.sheet [data-id="sheet.ask"]').fill('Shorter');
  await lab.press('sheet.send');
  assert.equal((await lab.told('ask'))[0].text, 'Shorter');
  await lab.press('sheet.done');
  assert.equal(await lab.page.locator('.sheet').count(), 0);
  const zoom = await lab.js(() => canvas.zoom), client = await lab.page.context().newCDPSession(lab.page);
  const touch = (type, ...points) => client.send('Input.dispatchTouchEvent', { type, touchPoints: points.map(([x, y], id) => ({ x, y, id })) });
  await touch('touchStart', [150, 300]); await touch('touchStart', [150, 300], [250, 300]);
  for (let i = 1; i <= 5; i++) await touch('touchMove', [150 - i * 10, 300], [250 + i * 10, 300]);
  await touch('touchEnd');
  await lab.settle();
  near(await lab.js(() => canvas.zoom), zoom * 2, zoom * 0.25);
  const x = await lab.js(() => canvas.x);
  await touch('touchStart', [100, 500]); await touch('touchMove', [130, 500]); await touch('touchMove', [160, 500]); await touch('touchEnd');
  await lab.settle();
  near(await lab.js(() => canvas.x), x + 60, 12);
}, { phone: true });

test('on a phone: the a26 dock, comments in the sheet, and read-only tools', async (lab) => {
  await lab.settle();
  await lab.js(() => aereCanvas.playNearest());
  assert.equal((await lab.told('play')).length, 1);
  assert.equal(await lab.page.locator('.bottom-dock .tool-btn').count(), 7);
  await lab.page.locator('[data-id="tool.comment"]').click();
  await lab.settle();
  assert.deepEqual((await lab.told('tool')).at(-1), 'comment');
  await lab.page.touchscreen.tap(...await lab.at('page', 'h1'));
  await lab.settle();
  assert.equal(await lab.js(() => document.querySelector('.bottom-dock').hidden), true, 'sheet hides the dock');
  await lab.page.locator('.sheet [data-id="comment.words"]').fill('Bigger');
  await lab.shot('phone-comment-new');
  // Another place for the same words.
  await lab.page.touchscreen.tap(...await lab.at('page', '.cta'));
  await lab.settle();
  await lab.press('comment.go');
  const [comment] = await lab.told('comment');
  assert.equal(comment.text, 'Bigger');
  assert.equal(comment.selector, await lab.js(() => Page.selector(canvas.pageOf(canvas.frame('page')).doc.querySelector('.cta'))));
  assert.equal(await lab.js(() => canvas.tool), 'select');
  await lab.js((comment) => { aereCanvas.comments([{ ...comment, id: 'c1', number: 1, state: 'sent' }]); aereCanvas.openComment('c1'); }, comment);
  await lab.settle();
  assert.equal(await lab.page.locator('.sheet .wv').count(), 1);
  await lab.js((comment) => aereCanvas.comments([{ ...comment, id: 'c1', number: 1, state: 'answered', answer: 'Bigger now.', by: 'Codex' }]), comment);
  await lab.settle();
  await lab.shot('phone-comment');
  assert.match(await lab.page.locator('.sheet').innerText(), /Codex\s*Bigger now\./);
  await lab.press('sheet.done');
  assert.equal(await lab.js(() => document.querySelector('.bottom-dock').hidden), false);
  await lab.press('pin.1');
  await lab.press('comment.resolve');
  assert.deepEqual((await lab.told('comment')).at(-1), { resolve: 'c1' });
  // An older version is read-only: only Interact, Pan and Comment remain.
  await lab.js(() => aereCanvas.load({ canEdit: false }));
  await lab.settle();
  assert.equal(await lab.page.locator('.bottom-dock .tool-btn:visible').count(), 3);
}, { phone: true });

test('on a phone: text, note, box and frame can be edited, moved, deleted and undone', async (lab) => {
  const client = await lab.page.context().newCDPSession(lab.page);
  const touch = (type, ...points) => client.send('Input.dispatchTouchEvent', { type, touchPoints: points.map(([x, y], id) => ({ x, y, id })) });
  const dragTouch = async (from, to) => {
    await touch('touchStart', from);
    for (let i = 1; i <= 6; i++) await touch('touchMove', [from[0] + (to[0] - from[0]) * i / 6, from[1] + (to[1] - from[1]) * i / 6]);
    await touch('touchEnd');
    await lab.settle();
  };

  // Text: tap selects, the sheet edits, moves and deletes it; undo and redo are one tap.
  await lab.page.touchscreen.tap(...await lab.at('page', 'h1'));
  await lab.settle();
  assert.equal((await lab.picked()).kind, 'Heading');
  assert.equal(await lab.page.locator('.sheet').isVisible(), true);
  assert.equal(await lab.page.locator('.sheet [data-id="sheet.remove"]').isVisible(), true);
  assert.equal(await lab.page.locator('.sheet [data-id="sheet.undo"]').isDisabled(), true);
  const words = lab.page.locator('.sheet [data-id="words"]');
  await words.fill('Slow tea');
  await words.blur();
  await lab.settle();
  assert.ok((await lab.file('page.html')).includes('Slow tea'));
  assert.equal(await lab.page.locator('.sheet [data-id="sheet.undo"]').isDisabled(), false);
  await lab.press('sheet.undo');
  assert.ok(!(await lab.file('page.html')).includes('Slow tea'));
  assert.equal((await lab.picked()).kind, 'Heading');
  await lab.press('sheet.redo');
  assert.ok((await lab.file('page.html')).includes('Slow tea'));
  const h1 = await lab.at('page', 'h1'), h1Style = () => lab.js(() => canvas.pageOf(canvas.frame('page')).doc.querySelector('h1').style.translate);
  await dragTouch(h1, [h1[0] + 36, h1[1] + 24]);
  assert.notEqual(await h1Style(), '', 'text moved');
  await lab.press('sheet.undo');
  assert.equal(await h1Style(), '');
  await lab.press('sheet.remove');
  assert.equal(await lab.js(() => !!canvas.pageOf(canvas.frame('page')).doc.querySelector('h1')), false);
  assert.equal(await lab.page.locator('.sheet').count(), 0);
  assert.equal(await lab.page.locator('[data-id="undo"]').isDisabled(), false);
  await lab.press('undo');
  assert.equal(await lab.js(() => !!canvas.pageOf(canvas.frame('page')).doc.querySelector('h1')), true);
  assert.equal((await lab.picked()).kind, 'Heading');
  assert.equal(await lab.page.locator('.sheet [data-id="sheet.redo"]').isDisabled(), false);
  await lab.press('sheet.redo');

  // Sticky note: tap opens its sheet, edit words, move, delete and undo.
  const noteBox = await lab.page.locator('.note[data-note="n1"]').boundingBox();
  await lab.page.touchscreen.tap(noteBox.x + noteBox.width / 2, noteBox.y + noteBox.height / 2);
  await lab.settle();
  assert.equal((await lab.picked()).name, 'Note');
  assert.equal(await lab.page.locator('.sheet').isVisible(), true);
  assert.equal(await lab.page.locator('.sheet [data-id="words"]').inputValue(), 'Ask Maya for a real photo of the blue kettle');
  assert.equal(await lab.page.locator('.sheet [data-id="sheet.remove"]').isVisible(), true);
  const noteWords = lab.page.locator('.sheet [data-id="words"]');
  await noteWords.fill('Bring a blue kettle');
  await noteWords.blur();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.design.notes[0].text), 'Bring a blue kettle');
  assert.equal(await lab.page.locator('.note[data-note="n1"] .nw').innerText(), 'Bring a blue kettle');
  await lab.press('sheet.undo');
  assert.equal(await lab.js(() => canvas.design.notes[0].text), 'Ask Maya for a real photo of the blue kettle');
  const noteW = await lab.js(() => canvas.design.notes[0].width), handle = await lab.page.locator('.mark .br').boundingBox();
  await dragTouch([handle.x + handle.width / 2, handle.y + handle.height / 2], [handle.x + handle.width / 2 + 24, handle.y + handle.height / 2 + 18]);
  assert.ok((await lab.js(() => canvas.design.notes[0].width)) > noteW, 'note resized by touch');
  await lab.press('sheet.undo');
  assert.equal(await lab.js(() => canvas.design.notes[0].width), noteW);
  const moved = await lab.page.locator('.note[data-note="n1"]').boundingBox(), n0 = await lab.js(() => canvas.design.notes[0].x);
  await dragTouch([moved.x + moved.width / 2, moved.y + moved.height / 2], [moved.x + moved.width / 2 + 30, moved.y + moved.height / 2 + 20]);
  assert.ok((await lab.js(() => canvas.design.notes[0].x)) !== n0, 'note moved');
  await lab.press('sheet.undo');
  assert.equal(await lab.js(() => canvas.design.notes[0].x), n0);
  await lab.press('sheet.remove');
  assert.equal(await lab.js(() => canvas.design.notes.length), 0);
  assert.equal(await lab.page.locator('.sheet').count(), 0);
  assert.equal(await lab.page.locator('[data-id="undo"]').isDisabled(), false);
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.notes.length), 1);
  assert.equal((await lab.picked()).name, 'Note');
  await lab.press('sheet.redo');
  assert.equal(await lab.js(() => canvas.design.notes.length), 0);
  await lab.press('undo');

  // Box: resize from the sheet, delete and undo.
  await lab.page.touchscreen.tap(...await lab.at('checkout', '.tall'));
  await lab.settle();
  assert.equal(await lab.page.locator('.sheet').isVisible(), true);
  const wide = parseFloat(await lab.style('checkout', '.tall', 'width'));
  await lab.page.locator('.sheet [data-id="width"]').evaluate((el) => { el.value = String(Math.max(Number(el.min), Number(el.value) - 40)); el.dispatchEvent(new Event('input')); el.dispatchEvent(new Event('change')); });
  await lab.settle();
  assert.ok(parseFloat(await lab.style('checkout', '.tall', 'width')) < wide, 'box resized');
  await lab.press('sheet.undo');
  near(parseFloat(await lab.style('checkout', '.tall', 'width')), wide, 1, 'box width back');
  await lab.press('sheet.remove');
  assert.ok(!(await lab.file('checkout.html')).includes('class="tall"'));
  assert.equal(await lab.page.locator('.sheet').count(), 0);
  await lab.press('undo');
  assert.ok((await lab.file('checkout.html')).includes('class="tall"'));
  assert.equal(await lab.page.locator('.sheet').isVisible(), true);

  // Frame: tap its header picks it, the sheet deletes it and undo brings it back.
  const frameName = await lab.page.locator('.nm[data-frame="phone"] b').boundingBox();
  await lab.page.touchscreen.tap(frameName.x + frameName.width / 2, frameName.y + frameName.height / 2);
  await lab.settle();
  assert.equal(await lab.js(() => canvas.pick?.kind), 'frame');
  assert.equal(await lab.page.locator('.sheet').isVisible(), true);
  await lab.press('sheet.remove');
  assert.equal(await lab.js(() => canvas.design.frames.length), 2);
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.frames.length), 3);
  assert.equal(await lab.js(() => canvas.pick?.kind), 'frame');
  await lab.press('sheet.done');

  // Comments: open a pin, read its thread, resolve it.
  await lab.js(() => aereCanvas.comments([{ id: 'c1', number: 1, state: 'open', text: 'Make it warm', frame: 'page', at: [0.5, 0.5], on: [0.5, 0.5] }]));
  await lab.settle();
  await lab.press('pin.1');
  assert.match(await lab.page.locator('.sheet').innerText(), /Make it warm/);
  await lab.press('comment.resolve');
  assert.deepEqual((await lab.told('comment')).at(-1), { resolve: 'c1' });

  // Create: a new note and new text on touch, typed straight away, deleted and undone.
  await lab.page.locator('[data-id="tool.note"]').click();
  await lab.settle();
  await lab.page.touchscreen.tap(120, 360);
  await lab.settle();
  await lab.page.keyboard.type('Fresh note');
  await lab.key('Escape');
  await lab.settle();
  assert.equal(await lab.js(() => canvas.design.notes.length), 2);
  assert.equal(await lab.js(() => canvas.design.notes.at(-1).text), 'Fresh note');
  assert.equal(await lab.page.locator('.sheet').isVisible(), true);
  await lab.press('sheet.remove');
  assert.equal(await lab.js(() => canvas.design.notes.length), 1);
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.notes.length), 2);
  await lab.press('sheet.remove');
  assert.equal(await lab.js(() => canvas.design.notes.length), 1);

  await lab.page.locator('[data-id="tool.text"]').click();
  await lab.settle();
  await lab.page.touchscreen.tap(...await lab.at('page', 'body', 0.1, 0.92));
  await lab.settle();
  await lab.page.keyboard.type('Fresh text');
  await lab.key('Escape');
  await lab.settle();
  assert.ok(await lab.js(() => [...canvas.pageOf(canvas.frame('page')).doc.querySelectorAll('p')].some((el) => el.textContent === 'Fresh text')));
  assert.equal(await lab.page.locator('.sheet').isVisible(), true);
  await lab.press('sheet.remove');
  assert.ok(!(await lab.file('page.html')).includes('Fresh text'));
  await lab.press('undo');
  assert.ok((await lab.file('page.html')).includes('Fresh text'));
}, { phone: true });

test('on a phone: deleting the only frame keeps undo in the dock, and a pen stroke opens its sheet', async (lab) => {
  const solo = { files: { 'page.html': files['page.html'] }, design: JSON.stringify({ frames: [{ id: 'solo', name: 'Solo', file: 'page.html', x: 0, y: 0, width: 1000, height: 640 }] }) };
  await lab.js((state) => aereCanvas.load(state), solo);
  await lab.settle();
  const name = await lab.page.locator('.nm[data-frame="solo"] b').boundingBox();
  await lab.page.touchscreen.tap(name.x + name.width / 2, name.y + name.height / 2);
  await lab.settle();
  assert.equal(await lab.js(() => canvas.pick?.kind), 'frame');
  await lab.press('sheet.remove');
  assert.equal(await lab.js(() => canvas.design.frames.length), 0);
  assert.equal(await lab.js(() => document.querySelector('.bottom-dock').hidden), false);
  assert.equal(await lab.page.locator('[data-id="undo"]').isVisible(), true);
  assert.equal(await lab.page.locator('[data-id="undo"]').isDisabled(), false);
  assert.equal(await lab.js(() => document.querySelector('.zoom-pill').hidden), true);
  assert.equal(await lab.page.locator('.sheet').count(), 0);
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.frames.length), 1);
  assert.equal(await lab.js(() => canvas.pick?.kind), 'frame');

  const lined = JSON.parse(design);
  lined.lines = [{ id: 'stroke', points: [100, 700, 280, 740, 460, 700] }];
  await lab.js(([files, design]) => aereCanvas.load({ files, design }), [files, JSON.stringify(lined)]);
  await lab.settle();
  const pt = await lab.js(() => {
    const path = document.querySelector('.lines path[data-id="stroke"]');
    const at = path.getPointAtLength(path.getTotalLength() / 2), p = new DOMPoint(at.x, at.y).matrixTransform(path.getScreenCTM());
    return [p.x, p.y];
  });
  await lab.page.touchscreen.tap(pt[0], pt[1]);
  await lab.settle();
  assert.equal(await lab.js(() => canvas.pick?.kind), 'line');
  assert.equal(await lab.page.locator('.sheet').isVisible(), true);
  assert.equal(await lab.page.locator('.sheet .sht b').innerText(), 'Line');
  assert.equal(await lab.page.locator('.sheet [data-id="sheet.remove"]').isVisible(), true);
  await lab.press('sheet.remove');
  assert.equal(await lab.js(() => canvas.design.lines.length), 0);
  await lab.press('undo');
  assert.equal(await lab.js(() => canvas.design.lines.length), 1);
  assert.equal(await lab.js(() => canvas.pick?.kind), 'line');
}, { phone: true });

test('on a phone: dock and zoom pill never overlap at 375, closed Duo 382 and 393', async (lab) => {
  for (const [width, height] of [[375, 667], [382, 678], [393, 852]]) {
    await lab.page.setViewportSize({ width, height });
    await lab.settle();
    await lab.settle();
    const m = await lab.js(() => {
      const dock = document.querySelector('.bottom-dock'), zoom = document.querySelector('.zoom-pill'), a = dock.getBoundingClientRect(), b = zoom.getBoundingClientRect();
      return { gap: b.left - a.right, scroll: dock.scrollWidth - dock.clientWidth, hidden: dock.hidden, zoomHidden: zoom.hidden };
    });
    assert.equal(m.hidden, false, `dock visible at ${width}`);
    assert.equal(m.zoomHidden, false, `zoom visible at ${width}`);
    assert.ok(m.gap >= 0, `gap ${m.gap} at ${width}: ${JSON.stringify(m)}`);
    assert.ok(m.scroll <= 1, `no dock scroll at ${width}: ${JSON.stringify(m)}`);
  }
}, { phone: true });

// MARK: What the person is in the middle of stays theirs

const agents = { ...files, 'phone.html': '<!doctype html><body><p>By the agent</p></body>' };
const heading = (lab) => lab.js(() => canvas.pageOf(canvas.frame('page')).doc.querySelector('h1')?.textContent ?? null);

test('on a phone: the bars stand above the app\'s own, and what is changed stays in sight over the keyboard', async (lab) => {
  const bottom = (what) => lab.js((what) => { const r = document.querySelector(what).getBoundingClientRect(); return innerHeight - r.bottom; }, what);
  const stands = () => lab.js(() => Promise.all(document.getAnimations().map((one) => one.finished.catch(() => 0))).then(() => 1));
  await stands();
  const before = await bottom('.bottom-dock');
  assert.ok(before >= 14);
  await lab.js(() => aereCanvas.load({ below: 52 }));
  await lab.settle();
  near(await bottom('.bottom-dock'), 56, 1.5, 'dock clears the bottom inset');
  await lab.js(() => { const frame = canvas.frame('phone'); canvas.fit(frame); canvas.setPick({ kind: 'thing', frame, el: canvas.pageOf(frame).doc.querySelector('.cta, a, button') }); });
  await lab.settle();
  await stands();
  assert.ok(await bottom('.sheet') >= 60);
  // (No keyboard here: the part of the page that is seen is said to be smaller, as iOS says it.)
  const was = await lab.js(() => canvas.y);
  await lab.page.locator('.sheet textarea').first().focus();
  await lab.js(() => { const seen = window.visualViewport; Object.defineProperty(seen, 'height', { get: () => innerHeight - 330, configurable: true }); Object.defineProperty(seen, 'offsetTop', { get: () => 200, configurable: true }); seen.dispatchEvent(new Event('resize')); });
  await lab.settle(); await lab.settle();
  const [top, sheet] = await lab.js(() => [canvas.rectOfPick().top, document.querySelector('.sheet').getBoundingClientRect().top]);
  assert.ok(top >= 200 && top < sheet, `${top} between 200 and ${sheet}`);
  await lab.js(() => { delete window.visualViewport.height; delete window.visualViewport.offsetTop; window.visualViewport.dispatchEvent(new Event('resize')); });
  await lab.settle(); await lab.settle();
  near(await lab.js(() => canvas.y), was);
  // In the app the whole page gets shorter instead, over the app's own bars.
  await lab.page.locator('.sheet textarea').first().blur();
  const size = lab.page.viewportSize(), parts = () => lab.js(() => [...document.querySelectorAll('.sheet :is(.wt, .sl, .sws, .askr)')].filter((one) => one.offsetHeight).length);
  const all = await parts();
  assert.ok(all > 1);
  await lab.page.locator('.sheet textarea').first().focus();
  await lab.page.setViewportSize({ width: size.width, height: size.height - 330 });
  await lab.settle(); await lab.settle();
  const [now, above] = await lab.js(() => [canvas.rectOfPick().top, document.querySelector('.sheet').getBoundingClientRect().top]);
  assert.ok(now >= 0 && now < above, `${now} between 0 and ${above}`);
  assert.ok(await bottom('.sheet') < 20);
  assert.equal(await parts(), 1);
  await lab.page.locator('.sheet textarea').first().blur();
  await lab.page.setViewportSize(size);
  await lab.settle(); await lab.settle();
  near(await lab.js(() => canvas.y), was);
  assert.equal(await parts(), all);
  // A design seen as a whole keeps its size meanwhile, and is seen as a whole after.
  await lab.js(() => canvas.fit());
  await lab.settle();
  const whole = await lab.js(() => aereCanvas.view());
  assert.ok(whole.isFitted);
  await lab.page.locator('.sheet textarea').first().focus();
  await lab.page.setViewportSize({ width: size.width, height: size.height - 330 });
  await lab.settle(); await lab.settle();
  near(await lab.js(() => canvas.zoom), whole.zoom, 0.001);
  const [here, over] = await lab.js(() => [canvas.rectOfPick().top, document.querySelector('.sheet').getBoundingClientRect().top]);
  assert.ok(here >= 0 && here < over, `${here} between 0 and ${over}`);
  await lab.page.locator('.sheet textarea').first().blur();
  await lab.page.setViewportSize(size);
  await lab.settle(); await lab.settle();
  const after = await lab.js(() => aereCanvas.view());
  assert.ok(after.isFitted);
  near(after.zoom, whole.zoom, 0.001);
  near(after.y, whole.y);
}, { phone: true });

test('typing goes on while the app says something, and a new state waits for its end', async (lab) => {
  await lab.click('page', 'h1');
  await lab.key('Enter');
  await lab.page.keyboard.type('Slow m');
  assert.equal(await lab.js(() => aereCanvas.load({ isWorking: true, comments: [] })), true);
  assert.equal(await lab.js(([files, design]) => aereCanvas.load({ files, design }), [agents, design]), false);
  assert.equal(await lab.js(() => aereCanvas.waits()), true);
  await lab.key('Backspace');
  await lab.page.keyboard.type('nights');
  assert.equal(await heading(lab), 'Slow nights');
  assert.ok(!(await lab.js(() => sent.some((item) => item.free))));
  await lab.key('Escape');
  await lab.page.waitForTimeout(30);
  // What was typed is told before the app hears that the canvas can take another state.
  const order = await lab.js(() => sent.filter((item) => item.changed || item.free).map((item) => Object.keys(item)[0]));
  assert.deepEqual(order, ['changed', 'free']);
  assert.equal(await lab.js(() => aereCanvas.waits()), false);
  assert.equal(await lab.js(([files, design]) => aereCanvas.load({ files, design }), [agents, design]), true);
  await lab.settle();
  assert.ok((await lab.file('phone.html')).includes('By the agent'));
});

test('a note, a name and the panel keep what is typed when the app says something or takes it', async (lab) => {
  await lab.key('n');
  await lab.page.mouse.click(900, 650);
  await lab.settle();
  await lab.page.keyboard.type('Make it ');
  await lab.js(() => aereCanvas.load({ isWorking: false }));
  assert.equal(await lab.js(([files, design]) => aereCanvas.load({ files, design }), [agents, design]), false);
  await lab.page.keyboard.type('warmer');
  // The app takes it as it is: the canvas goes, or a message leaves.
  assert.equal(JSON.parse((await lab.told('changed')).at(-1).design).notes.at(-1).text, 'Make it warmer');
  await lab.page.locator('.nm[data-frame="phone"] b').dblclick();
  await lab.page.keyboard.type('Han');
  await lab.js(() => aereCanvas.load({ isWorking: true, problems: {} }));
  await lab.page.keyboard.type('dy');
  await lab.key('Enter');
  assert.equal(await lab.js(() => canvas.frame('phone').name), 'Handy');
  await lab.click('page', '.cta');
  await lab.press('panel');
  const words = lab.page.locator('.panel [data-id="words"]');
  await words.click();
  await lab.key(`${command}+a`);
  await lab.page.keyboard.type('Take ');
  await lab.js(() => { aereCanvas.flush(); aereCanvas.flush(); });
  await lab.settle();
  await lab.page.keyboard.type('this one');
  await words.blur();
  assert.match((await lab.told('changed')).at(-1).files['page.html'], /class="cta"[^>]*>Take this one</);
});

test('the panel shows a dial as it is after a new state', async (lab) => {
  const given = JSON.parse(await lab.js(() => aereCanvas.flush() ?? JSON.stringify(canvas.design.dials)));
  const dial = given.find((item) => item.kind === 'range');
  await lab.js(() => aereCanvas.panel('dials'));
  await lab.settle();
  const next = JSON.parse(design);
  next.dials.find((item) => item.id === dial.id).value = dial.max;
  await lab.js(([files, design]) => aereCanvas.load({ files, design }), [files, JSON.stringify(next)]);
  await lab.settle();
  assert.equal(await lab.page.locator(`[data-id="dial.${dial.id}"]`).inputValue(), String(dial.max));
});

test('a colour keeps its place when it is picked, a frame just drawn is only empty, a copy comes into view', async (lab) => {
  await lab.click('page', '.cta');
  await lab.press('panel');
  const row = () => lab.js(() => [...document.querySelectorAll('.panel [data-id="fill"] .sw[data-colour]')].map((el) => el.dataset.colour));
  const before = await row();
  await lab.page.locator('.panel [data-id="fill"] .sw[data-colour]').nth(2).click();
  await lab.settle();
  assert.deepEqual((await row()).slice(0, before.length), before);
  await lab.js(() => { const frame = canvas.addFrame(3000, 0, 390, 844); return frame.id; });
  await lab.settle();
  assert.equal(await lab.js(() => canvas.pages.get(canvas.pick.frame.id).state), '');
  await lab.js(() => { canvas.setPick({ kind: 'frame', frame: canvas.frame('page') }); canvas.setView(-200, 40, 0.8); canvas.duplicate(); });
  await lab.settle();
  const [r, wide] = await lab.js(() => [canvas.rectOfPick(), document.querySelector('.cv').clientWidth - canvas.inset]);
  assert.ok(r.left >= 23 && r.left < wide, `${r.left} of ${wide}`);
  // An agent's page without anything in it says so.
  for (const page of ['', '<!doctype html><head><style>p { color: red', '<!doctype html><head><script defer src="app.js"></script></head><body></body>']) {
    await lab.js(([files, design]) => aereCanvas.load({ files, design }), [{ ...files, 'page.html': page }, design]);
    await lab.settle(); await lab.settle();
    assert.equal(await lab.js(() => canvas.pages.get('page').state), 'broken', page);
  }
});

test('in a narrow window the panel leaves the tools their room', async (lab) => {
  await lab.page.setViewportSize({ width: 500, height: 640 });
  await lab.click('page', '.cta');
  await lab.js(() => aereCanvas.panel('look'));
  await lab.settle();
  const [tools, panel, wide] = await lab.js(() => [...['.bottom-dock', '.panel'].map((name) => { const r = document.querySelector(name).getBoundingClientRect(); return [r.left, r.right, r.top, r.bottom]; }), innerWidth]);
  assert.ok(tools[0] >= 0 && tools[1] <= wide, `${tools}`);
  assert.ok(panel[3] <= tools[2], `${panel} over ${tools}`);
  assert.equal(await lab.page.locator('.quick').count(), 0);
  await lab.shot('narrow');
});

test('words nobody sees are not part of what is picked', async (lab) => {
  const page = `<!doctype html><body style="background:#fff"><p id="p">Pay now<span style="display:none"> one</span><span style="opacity:0"> two</span><span style="font-size:1px"> three</span><span style="color:#fff"> four</span><span style="position:absolute;left:-900px"> five</span><span style="color:transparent"> six</span> <b>today</b></p></body>`;
  await lab.js(([files, design]) => aereCanvas.load({ files, design }), [{ ...files, 'page.html': page }, design]);
  await lab.settle();
  await lab.click('page', '#p', {}, 0.02);
  assert.equal((await lab.picked()).words, 'Pay now today');
});

// MARK: Slides

const talk = { state: { files: slides, design: deck } };

test('slides: one at a time, and all of them in the strip', async (lab) => {
  assert.equal(await lab.page.locator('.thumb').count(), 4);
  assert.equal(await lab.js(() => canvas.slide), 'start');
  assert.deepEqual(await lab.js(() => [...canvas.pages.keys()]), ['start'], 'the others wait');
  assert.ok(await lab.js(() => document.documentElement.dataset.aereReady), 'it stands');
  await lab.shot('slides');
  await lab.page.locator('[data-id="slide.2"]').click();
  await lab.settle();
  assert.deepEqual(await lab.picked(), { frame: 'sold', frameName: 'Sold out', file: 'sold.html', name: 'Slide 2' });
  await lab.click('sold', 'h1');
  assert.equal((await lab.picked()).name, 'Heading on slide 2');
  await lab.shot('slide-picked');
  await lab.key('Escape', 'ArrowDown', 'ArrowDown');
  assert.equal((await lab.picked()).name, 'Slide 4');
  await lab.key('ArrowDown', 'ArrowUp');
  assert.equal((await lab.picked()).name, 'Slide 3');
  assert.deepEqual(await lab.told('changed'), [], 'looking changes nothing');
  await lab.page.mouse.move(700, 400);
  await lab.page.mouse.wheel(0, 200);
  await lab.settle();
  assert.ok(await lab.js(() => canvas.isFitted), 'it stays put');
  assert.equal(await lab.page.locator('[data-id="tool.pen"]').isVisible(), false);
  await lab.key('n', 'p', 'f');
  assert.equal(await lab.js(() => canvas.tool), 'select');
}, talk);

test('slides: new, doubled, moved, deleted, and back', async (lab) => {
  const order = () => lab.js(() => canvas.design.frames.map((frame) => frame.file));
  await lab.press('slide.2');
  await lab.press('slide.new');
  await lab.page.keyboard.type('What sold');
  await lab.key('Escape');
  assert.deepEqual(await order(), ['start.html', 'sold.html', 'slide.html', 'prices.html', 'who.html']);
  const made = (await lab.told('changed')).at(-1);
  assert.ok(made.files['slide.html'].includes('What sold') && made.files['slide.html'].includes('#F4F6F3'), 'in the look of the one before');
  assert.deepEqual(JSON.parse(made.design).frames[2], { id: 'frame', name: 'Slide', file: 'slide.html' });
  assert.equal(JSON.parse(made.design).slides, true);
  await lab.shot('slide-new');
  await lab.key(`${command}+z`, `${command}+z`);
  assert.deepEqual(await order(), ['start.html', 'sold.html', 'prices.html', 'who.html']);

  await lab.press('slide.1');
  await lab.key(`${command}+d`);
  assert.deepEqual(await order(), ['start.html', 'start-2.html', 'sold.html', 'prices.html', 'who.html']);
  assert.equal(await lab.js(() => canvas.slideAt().file), 'start-2.html');
  await lab.key('Delete');
  assert.deepEqual(await order(), ['start.html', 'sold.html', 'prices.html', 'who.html']);
  assert.equal(await lab.js(() => canvas.slide), 'sold', 'the next one takes its place');

  const middle = async (k) => { const box = await lab.page.locator(`[data-id="slide.${k}"]`).boundingBox(); return [box.x + box.width / 2, box.y + box.height / 2]; };
  const [from, to] = [await middle(1), await middle(3)];
  await lab.drag(from, [to[0], to[1] + 20]);
  assert.deepEqual(await order(), ['sold.html', 'prices.html', 'start.html', 'who.html']);
  assert.equal(await lab.js(() => canvas.slide), 'sold', 'moving one shows no other');
  await lab.key(`${command}+z`);
  assert.deepEqual(await order(), ['start.html', 'sold.html', 'prices.html', 'who.html']);
  await lab.press('slide.2');
  assert.equal((await lab.picked()).name, 'Slide 2', 'a press after a drag still counts');

  // Its number, its place in view and the small pictures go along with a move, and with its undo.
  const left = () => lab.js(() => Math.round(canvas.pages.get(canvas.slide).el.getBoundingClientRect().left)), stood = await left();
  const drawn = () => lab.js(() => [...document.querySelectorAll('.thumb')].every((el) => el.querySelector('iframe')?.contentDocument?.body?.innerText.trim()));
  await lab.drag(await middle(2), [to[0], to[1] + 120]);
  assert.equal((await lab.picked()).name, 'Slide 4');
  assert.equal(await left(), stood);
  await lab.page.waitForTimeout(100);
  assert.ok(await drawn(), 'no small picture is empty');
  assert.deepEqual(await lab.js(() => [...document.querySelectorAll('.thumb')].map((el) => el.dataset.slide)), await lab.js(() => canvas.design.frames.map((frame) => frame.id)));
  await lab.key(`${command}+z`);
  assert.equal(await left(), stood, 'still in sight');
}, talk);

test('slides: words change in the strip, a comment goes to its slide, and a new state keeps it', async (lab) => {
  await lab.click('start', 'h1', { clickCount: 2 });
  await lab.key(`${command}+a`);
  await lab.page.keyboard.type('Winter');
  await lab.key('Escape');
  const words = () => lab.js(() => document.querySelector('[data-id="slide.1"] iframe').contentDocument.querySelector('h1').textContent);
  assert.equal(await words(), 'Winter');
  await lab.js(() => aereCanvas.comments([{ id: 'c1', number: 1, frame: 'who', selector: 'body > h1', at: [0.5, 0.5], text: 'Shorter', state: 'sent' }]));
  await lab.settle();
  assert.equal(await lab.page.locator('[data-id="pin.1"]').isVisible(), false);
  assert.equal(await lab.page.locator('[data-id="slide.4"] em').innerText(), '1');
  await lab.js(() => aereCanvas.openComment('c1'));
  await lab.settle();
  assert.equal(await lab.js(() => canvas.slide), 'who');
  assert.equal(await lab.page.locator('[data-id="pin.1"]').isVisible(), true);
  await lab.shot('slide-comment');
  const next = JSON.parse(deck);
  next.frames.unshift({ file: 'new.html' });
  await lab.js(([files, design]) => aereCanvas.load({ files, design }), [{ ...slides, 'new.html': '<h1>New</h1>' }, JSON.stringify(next)]);
  await lab.settle();
  assert.equal(await lab.js(() => canvas.slideAt().file), 'who.html');
  next.frames = next.frames.filter((frame) => frame.file !== 'who.html');
  await lab.js(([files, design]) => aereCanvas.load({ files, design }), [{ ...slides, 'new.html': '<h1>New</h1>' }, JSON.stringify(next)]);
  await lab.settle();
  assert.equal(await lab.js(() => canvas.slideAt().file), 'prices.html', 'gone: the last one');
}, talk);

test('slides: only looked at, and as a small picture', async (lab) => {
  await lab.js(() => aereCanvas.load({ canEdit: false }));
  await lab.settle();
  assert.equal(await lab.page.locator('[data-id="slide.new"]').isVisible(), false);
  await lab.press('slide.3');
  assert.equal(await lab.js(() => canvas.slide), 'prices');
  assert.equal(await lab.picked(), null);
  await lab.key('ArrowUp');
  assert.equal(await lab.js(() => canvas.slide), 'sold');
  await lab.js(() => aereCanvas.load({ isStill: true, view: { isFitted: true } }));
  await lab.settle();
  assert.equal(await lab.page.locator('.strip').count(), 0);
}, talk);

test('slides on a phone', async (lab) => {
  await lab.shot('phone-slides');
  await lab.page.locator('[data-id="slide.3"]').tap();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.slide), 'prices');
  await lab.shot('phone-slide');
  await lab.press('sheet.remove');
  assert.deepEqual(await lab.js(() => canvas.design.frames.map((frame) => frame.id)), ['start', 'sold', 'who']);
  assert.equal(await lab.js(() => canvas.slide), 'who');
}, { phone: true, ...talk });

test('slides in the dark', async (lab) => { await lab.shot('slides-dark'); }, { dark: true, ...talk });

test('slides: the words for a PowerPoint file, and what stays in the picture', async (lab) => {
  const found = await wordsOf(lab.page, `<!doctype html><style>body { margin: 40px; font: 20px/30px Georgia, serif; width: 900px } .c { text-align: center; text-transform: uppercase }</style>
    <p class="c">Tea   <b>and</b>
      <i>cups</i></p><h2>One<br>Two</h2><ul><li id="li">First</li><li>Second <a href="#">link</a></li></ul>
    <div>Before<p>Inside</p>after</div><p style="rotate: 4deg">Turned</p><p style="opacity: .5">Pale</p><p style="background: linear-gradient(red, blue); -webkit-background-clip: text; color: transparent">Rainbow</p>
    <p style="display: none">Hidden</p><div style="position: relative"><p>Under</p><div style="position: absolute; inset: 0; background: #fff"></div></div>
    <svg width="100" height="30"><text y="20">Drawn</text></svg><p style="height: 60px; overflow: hidden">${'Many words that go on '.repeat(12)}</p><button>Pay</button>`);
  const said = found.map((block) => block.runs.map((run) => run.text).join(''));
  assert.deepEqual(said.slice(0, 7), ['TEA AND CUPS', 'One\nTwo', 'First', 'Second link', 'Before', 'Inside', 'after']);
  assert.ok(said[7].startsWith('Many words') && said[8] === 'Pay' && said.length === 9, String(said));
  assert.deepEqual([found[0].align, found[0].isLine, found[0].x, found[0].width, found[0].lineHeight], ['center', true, 40, 900, 30]);
  assert.deepEqual(found[0].runs.map((run) => [run.isBold, run.isItalic]), [[false, false], [true, false], [false, false], [false, true]]);
  assert.equal(found[1].isLine, true);
  assert.equal(found[3].runs[1].isUnderlined, true);
  assert.equal(found[7].isLine, false);
  // Bullets and borders keep their colour.
  assert.equal(await lab.js(() => getComputedStyle(document.getElementById('li')).webkitTextFillColor), 'rgb(0, 0, 0)');
});

test('slides: more words than a PowerPoint slide gets stay in the picture', async (lab) => {
  const found = await wordsOf(lab.page, `<!doctype html><style>body { columns: 8; font: 8px/9px serif } p { margin: 0 }</style>${Array.from({ length: 402 }, (_, k) => `<p id="p${k}">Line ${k}</p>`).join('')}`);
  assert.equal(found.length, 400);
  const shows = (k) => lab.js((id) => getComputedStyle(document.getElementById(id).lastElementChild ?? document.getElementById(id)).webkitTextFillColor, 'p' + k);
  assert.deepEqual([await shows(399), await shows(400), await shows(401)], ['rgba(0, 0, 0, 0)', 'rgb(0, 0, 0)', 'rgb(0, 0, 0)']);
});

const lively = slides['start.html'].replace('</head>', `<style>
  @keyframes turn { to { rotate: 360deg } } @keyframes come { from { opacity: 0 } }
  svg { animation: turn 2s linear infinite } h1 { animation: come 60s }</style></head>`)
  .replace('</svg>', '<circle r="9"><animate attributeName="r" to="20" dur="1s" repeatCount="indefinite"/></circle><text opacity="0">In<animate attributeName="opacity" to="1" dur="1s" fill="freeze"/></text></svg>');
test('slides: what moves stands still in the strip', async (lab) => {
  await lab.page.waitForTimeout(400);
  const moves = (where) => lab.js((where) => {
    const doc = document.querySelector(where).contentDocument;
    return [doc.getAnimations().filter((move) => move.playState === 'running').length, doc.querySelector('svg').animationsPaused(), getComputedStyle(doc.querySelector('h1')).opacity, getComputedStyle(doc.querySelector('svg text')).opacity];
  }, where);
  assert.deepEqual(await moves('.thumb iframe'), [0, true, '1', '1']);
  const [running, isStill] = await lab.js(() => { const { doc } = canvas.pageOf(canvas.frame(canvas.slide)); return [doc.getAnimations().filter((move) => move.playState === 'running').length, doc.querySelector('svg').animationsPaused()]; });
  assert.deepEqual([running, isStill], [2, false], 'the one that is shown moves');
}, { state: { files: { ...slides, 'start.html': lively }, design: deck } });

// MARK: Interactive mode (opaque-origin sandbox="allow-scripts" iframes)

const interactiveDesign = JSON.stringify({
  frames: [
    { id: 'board', name: 'Board', file: 'board.html', width: 900, height: 800, x: 0, y: 0 },
  ],
});
const interactiveHTML = `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<style>
  html, body { margin: 0; height: 100%; overflow: hidden; font: 16px system-ui, sans-serif; }
  .pad { padding: 40px; }
  button { padding: 18px 28px; font-size: 20px; }
  #scroller { margin-top: 24px; height: 180px; overflow-y: auto; border: 1px solid #ccc; }
  #scroller .tall { height: 700px; padding: 16px; }
</style></head><body><div class="pad">
  <button id="btn" type="button">Tap me</button>
  <span id="count">0</span>
  <div id="scroller"><div class="tall">Scrollable content</div></div>
</div><script>
  let n = 0;
  document.getElementById('btn').addEventListener('click', () => {
    n++;
    document.getElementById('count').textContent = String(n);
    document.title = 'count:' + n;
    window.parent.postMessage({ __testCount: n }, '*');
  });
  document.getElementById('scroller').addEventListener('scroll', (e) => {
    window.parent.postMessage({ __testScroll: Math.round(e.target.scrollTop) }, '*');
  });
</script></body></html>`;

test('interactive iframe keeps sandbox isolation and forwards wheel zoom and pan', async (lab) => {
  await lab.js(() => {
    window.__testMsgs = [];
    window.addEventListener('message', (e) => { if (e.data?.__testCount !== undefined || e.data?.__testScroll !== undefined) window.__testMsgs.push(e.data); });
    aereCanvas.setMode('interact');
  });
  await lab.page.waitForFunction(() => document.querySelector('.art iframe')?.dataset.aereLoaded === '1');
  await lab.settle();
  const sandbox = await lab.js(() => document.querySelector('.art iframe').getAttribute('sandbox'));
  assert.equal(sandbox, 'allow-scripts', 'interactive iframe must never grant allow-same-origin');

  const rect = await lab.page.locator('.art iframe').boundingBox();
  // Inside .pad header band above #scroller (so wheel pan hits non-scrollable board area).
  const padPt = [rect.x + rect.width * 0.75, rect.y + rect.height * 0.08];
  const worldBefore = await lab.js(([x, y]) => canvas.toWorld(x, y), padPt);
  const zoomBefore = await lab.js(() => canvas.zoom);

  // Ctrl+wheel pinch over the iframe zooms around cursor point.
  await lab.page.mouse.move(...padPt);
  await lab.page.keyboard.down('Control');
  await lab.page.mouse.wheel(0, -60);
  await lab.page.keyboard.up('Control');
  await lab.page.waitForTimeout(80);
  await lab.settle();
  const zoomAfter = await lab.js(() => canvas.zoom);
  assert.ok(zoomAfter > zoomBefore * 1.2, `expected zoom in over iframe, got ${zoomAfter} vs ${zoomBefore}`);
  const worldAfter = await lab.js(([x, y]) => canvas.toWorld(x, y), padPt);
  near(worldAfter[0], worldBefore[0], 3, 'zoom anchor x');
  near(worldAfter[1], worldBefore[1], 3, 'zoom anchor y');

  // Wheel pan over non-scrollable area pans the canvas.
  const xBefore = await lab.js(() => canvas.x);
  await lab.page.mouse.wheel(40, 20);
  await lab.page.waitForTimeout(80);
  await lab.settle();
  assert.ok(await lab.js(() => canvas.x) < xBefore - 20, 'wheel pan over non-scrollable board area should pan canvas');

  // Wheel over inner scrollable element scrolls the inner element instead of hijacking it.
  const scrollerBox = await lab.page.frameLocator('.art iframe').locator('#scroller').boundingBox();
  const scrollerPt = [scrollerBox.x + scrollerBox.width / 2, scrollerBox.y + 40];
  await lab.page.mouse.move(...scrollerPt);
  await lab.page.mouse.wheel(0, 120);
  await lab.page.waitForTimeout(120);
  const scrolled = await lab.js(() => window.__testMsgs.some((m) => (m.__testScroll ?? 0) > 0));
  assert.ok(scrolled, 'inner scrollable region should scroll natively');

  // Parent rejects spoofed bridge messages with invalid token.
  const viewBefore = await lab.js(() => ({ x: canvas.x, y: canvas.y, zoom: canvas.zoom }));
  await lab.js(() => {
    const win = document.querySelector('.art iframe').contentWindow;
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token: 'wrong', type: 'wheel', clientX: 10, clientY: 10, deltaX: 500, deltaY: 500, ctrlKey: true } }));
    const realToken = [...canvas.pages.values()][0].page.bridgeToken;
    // Valid token from a wrong window (parent itself) must also be rejected.
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: window, data: { __aereCanvas: 1, token: realToken, type: 'wheel', clientX: 10, clientY: 10, deltaX: 500, deltaY: 500, ctrlKey: true } }));
    // Non-finite payloads with real source & token must be rejected.
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token: realToken, type: 'wheel', clientX: NaN, clientY: Infinity, deltaX: 50, deltaY: 50, ctrlKey: true } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token: realToken, type: 'gesture', phase: 'change', factor: Infinity, clientX: 10, clientY: 10 } }));
  });
  await lab.settle();
  assert.deepEqual(await lab.js(() => ({ x: canvas.x, y: canvas.y, zoom: canvas.zoom })), viewBefore);
}, { plain: true, state: { files: { 'board.html': interactiveHTML }, design: interactiveDesign, mode: 'interact' } });

const sharedDesign = JSON.stringify({
  frames: [
    { id: 'board', name: 'Board', file: 'boards/board.html', width: 600, height: 400, x: 0, y: 0 },
  ],
});
const sharedHTML = `<!doctype html><html><head><meta charset="utf-8"><link rel="stylesheet" href="shared.css"></head>
<body><button id="btn" type="button">Tap</button><span id="count">0</span><script src="shared.js"></script></body></html>`;

test('interactive iframe loads external scripts and styles from its own folder', async (lab) => {
  await lab.page.waitForFunction(() => document.querySelector('.art iframe')?.dataset.aereLoaded === '1');
  await lab.settle();
  const frame = lab.page.frameLocator('.art iframe');
  assert.equal(await frame.locator('body').evaluate((el) => getComputedStyle(el).backgroundColor), 'rgb(1, 2, 3)');
  assert.equal(await frame.locator('html').evaluate((el) => el.dataset.shared), '1');
  await frame.locator('#btn').click();
  assert.equal(await frame.locator('#count').textContent(), '1');
}, { plain: true, state: { files: { 'boards/board.html': sharedHTML }, design: sharedDesign, mode: 'interact' } });

test('interactive iframe on phone supports button taps with wobble, pinch-zoom, cross-boundary pinch, and 1-finger pan', async (lab) => {
  await lab.js(() => {
    window.__testCounts = [];
    window.addEventListener('message', (e) => { if (e.data?.__testCount !== undefined) window.__testCounts.push(e.data.__testCount); });
    aereCanvas.setMode('interact');
  });
  await lab.page.waitForFunction(() => document.querySelector('.art iframe')?.dataset.aereLoaded === '1');
  await lab.settle();

  const btnBox = await lab.page.frameLocator('.art iframe').locator('#btn').boundingBox();
  const btnMid = [btnBox.x + btnBox.width / 2, btnBox.y + btnBox.height / 2];
  const client = await lab.page.context().newCDPSession(lab.page);
  const touch = (type, ...points) => client.send('Input.dispatchTouchEvent', { type, touchPoints: points.map(([x, y], id) => ({ x, y, id })) });

  // Tap with realistic 4 px finger wobble at zoomed-out scale MUST click the button.
  await touch('touchStart', btnMid);
  await touch('touchMove', [btnMid[0] + 4, btnMid[1] + 2]);
  await touch('touchEnd');
  await lab.page.waitForFunction(() => window.__testCounts.length === 1);
  assert.deepEqual(await lab.js(() => window.__testCounts), [1], 'tap with slight wobble must click button');

  // 2-finger pinch starting right on top of the button zooms the canvas and does NOT fire a click.
  const iframeBox = await lab.page.locator('.art iframe').boundingBox();
  const zoomBefore = await lab.js(() => canvas.zoom);
  const f1 = [btnMid[0], btnMid[1]], f2 = [iframeBox.x + iframeBox.width * 0.75, iframeBox.y + iframeBox.height * 0.35];
  await touch('touchStart', f1);
  await touch('touchStart', f1, f2);
  for (let i = 1; i <= 5; i++) {
    await touch('touchMove', [f1[0] - i * 8, f1[1]], [f2[0] + i * 8, f2[1]]);
  }
  await touch('touchEnd');
  await lab.settle();
  const zoomAfterPinch = await lab.js(() => canvas.zoom);
  assert.ok(zoomAfterPinch > zoomBefore * 1.15, `expected pinch over iframe to zoom in, got ${zoomAfterPinch} vs ${zoomBefore}`);
  assert.deepEqual(await lab.js(() => window.__testCounts), [1], 'pinch starting on button must not trigger a button click');

  // Programmatic click right after pinch MUST NOT be suppressed by touch click guard.
  await lab.page.frameLocator('.art iframe').locator('#btn').evaluate((el) => el.click());
  await lab.page.waitForFunction(() => window.__testCounts.length === 2);
  assert.deepEqual(await lab.js(() => window.__testCounts), [1, 2], 'programmatic click must not be suppressed');

  // Fast follow-up tap after pinch works immediately.
  const btnBox2 = await lab.page.frameLocator('.art iframe').locator('#btn').boundingBox();
  await lab.page.touchscreen.tap(btnBox2.x + btnBox2.width / 2, btnBox2.y + btnBox2.height / 2);
  await lab.page.waitForFunction(() => window.__testCounts.length === 3);
  assert.deepEqual(await lab.js(() => window.__testCounts), [1, 2, 3], 'follow-up tap after pinch must click button');

  // 2-finger translation with little scale change pans the canvas smoothly.
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  const ibT = await lab.page.locator('.art iframe').boundingBox();
  const xBefore2Pan = await lab.js(() => canvas.x), zoomBefore2Pan = await lab.js(() => canvas.zoom);
  const t1 = [ibT.x + ibT.width * 0.3, ibT.y + ibT.height * 0.4];
  const t2 = [ibT.x + ibT.width * 0.7, ibT.y + ibT.height * 0.4];
  await touch('touchStart', t1);
  await touch('touchStart', t1, t2);
  for (let i = 1; i <= 5; i++) await touch('touchMove', [t1[0] + i * 10, t1[1]], [t2[0] + i * 10, t2[1]]);
  await touch('touchEnd');
  await lab.settle();
  near(await lab.js(() => canvas.x), xBefore2Pan + 50, 12, '2-finger translation x');
  near(await lab.js(() => canvas.zoom), zoomBefore2Pan, 0.05, '2-finger translation keeps zoom');

  // Cross-boundary pinch: finger 1 inside iframe moves while outside finger stays STATIONARY.
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  const iframeBox2 = await lab.page.locator('.art iframe').boundingBox();
  const zoomBeforeCross = await lab.js(() => canvas.zoom);
  const insidePt = [iframeBox2.x + iframeBox2.width * 0.5, iframeBox2.y + iframeBox2.height * 0.5];
  const outsidePt = [200, Math.min(710, iframeBox2.y + iframeBox2.height + 60)];
  assert.ok(outsidePt[1] > iframeBox2.y + iframeBox2.height + 10, 'outside point must lie on blank canvas below iframe');
  await touch('touchStart', insidePt);
  await touch('touchStart', insidePt, outsidePt);
  for (let i = 1; i <= 5; i++) {
    await touch('touchMove', [insidePt[0], insidePt[1] - i * 12], outsidePt);
  }
  await touch('touchEnd');
  await lab.settle();
  assert.ok(await lab.js(() => canvas.zoom) > zoomBeforeCross * 1.15, 'cross-boundary pinch must follow iframe finger movement');

  // Reverse contact order: canvas finger first, then iframe finger moves.
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  const ibR = await lab.page.locator('.art iframe').boundingBox();
  const zoomBeforeRev = await lab.js(() => canvas.zoom);
  const outR = [200, Math.min(710, ibR.y + ibR.height + 60)];
  const inR = [ibR.x + ibR.width * 0.5, ibR.y + ibR.height * 0.5];
  await touch('touchStart', outR);
  await touch('touchStart', outR, inR);
  for (let i = 1; i <= 5; i++) {
    await touch('touchMove', outR, [inR[0], inR[1] - i * 12]);
  }
  await touch('touchEnd');
  await lab.settle();
  assert.ok(await lab.js(() => canvas.zoom) > zoomBeforeRev * 1.15, 'reverse-order cross-boundary pinch must zoom');
  assert.equal(await lab.js(() => document.querySelector('.cv').classList.contains('panning')), false, 'panning class must clear after pinch');

  // 1-finger pan starting on non-scrollable space inside iframe tracks delta accurately without feedback drift.
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  const iframeBox3 = await lab.page.locator('.art iframe').boundingBox();
  const panStart = [iframeBox3.x + iframeBox3.width * 0.8, iframeBox3.y + iframeBox3.height * 0.15];
  const xBeforePan = await lab.js(() => canvas.x);
  await touch('touchStart', panStart);
  for (let i = 1; i <= 6; i++) await touch('touchMove', [panStart[0] + i * 12, panStart[1]]);
  await touch('touchEnd');
  await lab.settle();
  near(await lab.js(() => canvas.x), xBeforePan + 72, 16, '1-finger pan tracks screen delta coherently');
}, { phone: true, state: { files: { 'board.html': interactiveHTML }, design: interactiveDesign, mode: 'interact' } });

test('interactive iframe protects editable keys, handles RTL/root overflow, and releases state on disappear/away', async (lab) => {
  const richHTML = `<!doctype html><html><head><meta charset="utf-8"><style>
    html, body { margin: 0; height: 100%; overflow: hidden; }
    .tall-wrap { height: 1200px; padding: 20px; }
    #rtl { direction: rtl; width: 200px; overflow-x: auto; white-space: nowrap; }
    #rtl span { display: inline-block; width: 600px; height: 30px; }
  </style></head><body><div class="tall-wrap">
    <input id="inp" value="hello">
    <div id="ce" contenteditable="plaintext-only">edit</div>
    <div id="rtl"><span>RTL content</span></div>
  </div></body></html>`;
  await lab.js(([html, design]) => aereCanvas.load({ files: { 'board.html': html }, design, mode: 'interact' }), [richHTML, interactiveDesign]);
  await lab.page.waitForFunction(() => document.querySelector('.art iframe')?.dataset.aereLoaded === '1');
  await lab.settle();

  // Root overflow:hidden must NOT swallow wheel pan even with tall child content.
  const yBefore = await lab.js(() => canvas.y);
  const box = await lab.page.locator('.art iframe').boundingBox();
  await lab.page.mouse.move(box.x + box.width * 0.8, box.y + box.height * 0.5);
  await lab.page.mouse.wheel(0, 60);
  await lab.settle();
  assert.ok(await lab.js(() => canvas.y) < yBefore - 20, 'wheel must pan canvas when root overflow is hidden');

  // RTL horizontal container routes negative wheel to inner scroll instead of canvas pan.
  const rtlBox = await lab.page.frameLocator('.art iframe').locator('#rtl').boundingBox();
  const xBeforeRtl = await lab.js(() => canvas.x);
  await lab.page.mouse.move(rtlBox.x + rtlBox.width / 2, rtlBox.y + 15);
  await lab.page.mouse.wheel(-80, 0);
  await lab.settle();
  const rtlScroll = await lab.page.frameLocator('.art iframe').locator('#rtl').evaluate((el) => el.scrollLeft);
  assert.ok(rtlScroll < 0, `expected RTL container to scroll left (negative offset), got ${rtlScroll}`);
  near(await lab.js(() => canvas.x), xBeforeRtl, 2, 'canvas must not pan while RTL container scrolls');

  // Focused contenteditable="plaintext-only" keeps Space and Ctrl/Cmd zoom keys.
  const zoomBeforeKey = await lab.js(() => canvas.zoom);
  await lab.page.frameLocator('.art iframe').locator('#ce').focus();
  await lab.page.keyboard.press('Space');
  await lab.page.keyboard.press('Control+0');
  await lab.settle();
  assert.equal(await lab.js(() => document.querySelector('.cv').classList.contains('space')), false);
  near(await lab.js(() => canvas.zoom), zoomBeforeKey, 0.001);

  // Removing a frame's file releases host Space and contact state immediately.
  await lab.js(() => {
    const w = document.querySelector('.art iframe').contentWindow;
    const t = canvas.pages.get('board').page.bridgeToken;
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: w, data: { __aereCanvas: 1, token: t, type: 'key', action: 'space', down: true } }));
  });
  assert.equal(await lab.js(() => document.querySelector('.cv').classList.contains('space')), true);
  await lab.js((design) => aereCanvas.load({ files: {}, design, mode: 'interact' }), interactiveDesign);
  await lab.settle();
  assert.equal(await lab.js(() => document.querySelector('.cv').classList.contains('space')), false, 'missing file must release host space state');

  // Away/hidden frame messages are rejected.
  const multiDesign = JSON.stringify({
    pages: ['A', 'B'],
    frames: [
      { id: 'a', name: 'A', file: 'a.html', width: 600, height: 500, x: 0, y: 0, page: 'A' },
      { id: 'b', name: 'B', file: 'b.html', width: 600, height: 500, x: 0, y: 0, page: 'B' },
    ],
  });
  await lab.js(([html, design]) => aereCanvas.load({ files: { 'a.html': html, 'b.html': html }, design, mode: 'interact' }), [interactiveHTML, multiDesign]);
  await lab.settle();
  await lab.js(() => aereCanvas.setPage('B'));
  await lab.settle();
  await lab.js(() => aereCanvas.setPage('A'));
  await lab.settle();
  const viewOnA = await lab.js(() => ({ x: canvas.x, y: canvas.y, zoom: canvas.zoom }));
  await lab.js(() => {
    const partB = canvas.pages.get('b');
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partB.page.view.contentWindow, data: { __aereCanvas: 1, token: partB.page.bridgeToken, type: 'wheel', clientX: 20, clientY: 20, deltaX: 300, deltaY: 300, ctrlKey: true } }));
  });
  await lab.settle();
  assert.deepEqual(await lab.js(() => ({ x: canvas.x, y: canvas.y, zoom: canvas.zoom })), viewOnA, 'away frame messages must be ignored');

  // Scoped gesture owner: frame A's gesture suppresses ctrl-wheel ONLY on frame A (not root or frame B),
  // ignores unmatched gesturechange from other surfaces, and clears cleanly on releaseFrame.
  await lab.js(() => {
    const partA = canvas.pages.get('a');
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partA.page.view.contentWindow, data: { __aereCanvas: 1, token: partA.page.bridgeToken, type: 'gesture', phase: 'start', factor: 1, clientX: 10, clientY: 10 } }));
  });
  const zoomSuppressed = await lab.js(() => canvas.zoom);
  await lab.js(() => {
    const partA = canvas.pages.get('a');
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partA.page.view.contentWindow, data: { __aereCanvas: 1, token: partA.page.bridgeToken, type: 'wheel', clientX: 10, clientY: 10, deltaX: 0, deltaY: -60, ctrlKey: true } }));
  });
  assert.equal(await lab.js(() => canvas.zoom), zoomSuppressed, 'ctrl-wheel suppressed on owning frame');
  // Unmatched root gesturechange must be ignored while frame A owns the gesture.
  await lab.js(() => {
    const ev = new Event('gesturechange', { cancelable: true });
    Object.defineProperties(ev, { scale: { value: 2 }, clientX: { value: 10 }, clientY: { value: 10 } });
    canvas.root.dispatchEvent(ev);
  });
  assert.equal(await lab.js(() => canvas.zoom), zoomSuppressed, 'unmatched root gesturechange must be ignored');
  // Root ctrl-wheel is NOT blocked by frame A's gesture ownership.
  await lab.js(() => {
    const ev = new WheelEvent('wheel', { deltaY: -60, ctrlKey: true, clientX: 10, clientY: 10, cancelable: true });
    canvas.root.dispatchEvent(ev);
  });
  const zoomAfterRootWheel = await lab.js(() => canvas.zoom);
  assert.ok(zoomAfterRootWheel > zoomSuppressed, 'ctrl-wheel on root is not suppressed by frame A gesture');
  await lab.js(() => canvas.releaseFrame('a'));
  await lab.js(() => {
    const partA = canvas.pages.get('a');
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partA.page.view.contentWindow, data: { __aereCanvas: 1, token: partA.page.bridgeToken, type: 'wheel', clientX: 10, clientY: 10, deltaX: 0, deltaY: -60, ctrlKey: true } }));
  });
  assert.ok(await lab.js(() => canvas.zoom) > zoomAfterRootWheel, 'releasing frame clears its gesture ownership');

  // Mismatched panstart list must not throw or corrupt drag state.
  await lab.js(() => {
    const partA = canvas.pages.get('a');
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partA.page.view.contentWindow, data: { __aereCanvas: 1, token: partA.page.bridgeToken, type: 'touch', phase: 'panstart', id: 7, x: 50, y: 50, sx: 150, sy: 150, touches: [{ id: 8, x: 60, y: 60, sx: 160, sy: 160 }] } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partA.page.view.contentWindow, data: { __aereCanvas: 1, token: partA.page.bridgeToken, type: 'touch', phase: 'end', changed: [{ id: 8 }], touches: [] } }));
  });

  // Unrelated touch end must NOT cancel an active middle-drag pan on the same frame (using physical sx/sy).
  const xBeforeMid = await lab.js(() => canvas.x);
  await lab.js(() => {
    const partA = canvas.pages.get('a');
    const win = partA.page.view.contentWindow, token = partA.page.bridgeToken;
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'middle', phase: 'down', x: 100, y: 100, sx: 200, sy: 200 } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'touch', phase: 'end', changed: [{ id: 99 }], touches: [] } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'middle', phase: 'move', x: 100, y: 100, sx: 250, sy: 200 } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'middle', phase: 'up' } }));
  });
  near(await lab.js(() => canvas.x), xBeforeMid + 50, 2, 'middle drag survives unrelated touch end and follows screen deltas');

  // Local-only samples without physical sx/sy stay unclaimed (zero feedback drift).
  const xBeforeNoScreen = await lab.js(() => canvas.x);
  await lab.js(() => {
    const partA = canvas.pages.get('a');
    const win = partA.page.view.contentWindow, token = partA.page.bridgeToken;
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'touch', phase: 'panstart', id: 5, x: 100, y: 100, touches: [{ id: 5, x: 100, y: 100 }] } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'touch', phase: 'move', touches: [{ id: 5, x: 140, y: 100 }] } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'touch', phase: 'end', changed: [{ id: 5 }], touches: [] } }));
  });
  near(await lab.js(() => canvas.x), xBeforeNoScreen, 0.001, 'touch without sx/sy must remain unclaimed');

  // Screen-space pan stays exact even when iframe-local x oscillates backward as the frame follows the finger.
  const xBeforeScreen = await lab.js(() => canvas.x);
  await lab.js(() => {
    const partA = canvas.pages.get('a');
    const win = partA.page.view.contentWindow, token = partA.page.bridgeToken;
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'touch', phase: 'panstart', id: 6, x: 100, y: 100, sx: 300, sy: 200, touches: [{ id: 6, x: 100, y: 100, sx: 300, sy: 200 }] } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'touch', phase: 'move', touches: [{ id: 6, x: 140, y: 100, sx: 340, sy: 200 }] } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'touch', phase: 'move', touches: [{ id: 6, x: 100, y: 100, sx: 340, sy: 200 }] } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: win, data: { __aereCanvas: 1, token, type: 'touch', phase: 'end', changed: [{ id: 6 }], touches: [] } }));
  });
  near(await lab.js(() => canvas.x), xBeforeScreen + 40, 2, 'screen-space pan ignores reverse local coordinate drift');

  // A frame literally named 'root' must NOT collide with the canvas root's gesture sentinel.
  const rootNameDesign = JSON.stringify({
    frames: [{ id: 'root', name: 'Root', file: 'root.html', width: 600, height: 500, x: 0, y: 0 }],
  });
  await lab.js(([html, design]) => aereCanvas.load({ files: { 'root.html': html }, design, mode: 'interact' }), [interactiveHTML, rootNameDesign]);
  await lab.page.waitForFunction(() => document.querySelector('.art iframe')?.dataset.aereLoaded === '1');
  await lab.settle();
  await lab.js(() => {
    const partR = canvas.pages.get('root');
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partR.page.view.contentWindow, data: { __aereCanvas: 1, token: partR.page.bridgeToken, type: 'gesture', phase: 'start', factor: 1, clientX: 10, clientY: 10 } }));
  });
  const zoomRootFrameOwned = await lab.js(() => canvas.zoom);
  // Frame 'root' owns gesture: frame 'root' ctrl-wheel suppressed, canvas root ctrl-wheel NOT suppressed, root gesturechange ignored.
  await lab.js(() => {
    const partR = canvas.pages.get('root');
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partR.page.view.contentWindow, data: { __aereCanvas: 1, token: partR.page.bridgeToken, type: 'wheel', clientX: 10, clientY: 10, deltaX: 0, deltaY: -60, ctrlKey: true } }));
  });
  assert.equal(await lab.js(() => canvas.zoom), zoomRootFrameOwned, "frame 'root' ctrl-wheel suppressed while frame 'root' owns gesture");
  await lab.js(() => {
    const ev = new Event('gesturechange', { cancelable: true });
    Object.defineProperties(ev, { scale: { value: 2 }, clientX: { value: 10 }, clientY: { value: 10 } });
    canvas.root.dispatchEvent(ev);
  });
  assert.equal(await lab.js(() => canvas.zoom), zoomRootFrameOwned, "canvas root gesturechange ignored while frame 'root' owns gesture");
  // Root gestureend must NOT clear frame 'root' ownership.
  await lab.js(() => {
    canvas.root.dispatchEvent(new Event('gestureend', { cancelable: true }));
    const partR = canvas.pages.get('root');
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: partR.page.view.contentWindow, data: { __aereCanvas: 1, token: partR.page.bridgeToken, type: 'wheel', clientX: 10, clientY: 10, deltaX: 0, deltaY: -60, ctrlKey: true } }));
  });
  assert.equal(await lab.js(() => canvas.zoom), zoomRootFrameOwned, "canvas root gestureend must not clear frame 'root' ownership");
  await lab.js(() => {
    canvas.root.dispatchEvent(new WheelEvent('wheel', { deltaY: -60, ctrlKey: true, clientX: 10, clientY: 10, cancelable: true }));
  });
  assert.ok(await lab.js(() => canvas.zoom) > zoomRootFrameOwned, "canvas root ctrl-wheel must not be suppressed by frame 'root'");
  await lab.js(() => canvas.releaseFrame('root'));

  // Reverse-order TouchList must NOT rebase an active pinch.
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  const zoomBeforeReorder = await lab.js(() => canvas.zoom);
  await lab.js(() => {
    const mk = (id, x, y) => ({ identifier: id, clientX: x, clientY: y, screenX: x, screenY: y });
    const fire = (type, list, changed = list) => {
      const ev = new Event(type, { bubbles: true, cancelable: true });
      Object.defineProperties(ev, { touches: { value: list }, changedTouches: { value: changed }, targetTouches: { value: list } });
      canvas.root.dispatchEvent(ev);
    };
    fire('touchstart', [mk(21, 150, 300), mk(22, 250, 300)]);
    fire('touchmove', [mk(21, 125, 300), mk(22, 275, 300)]);
    // Same two contacts in reversed order while continuing to spread (100 -> 150 -> 200 px => 2x zoom).
    fire('touchmove', [mk(22, 300, 300), mk(21, 100, 300)]);
    fire('touchend', [], [mk(21, 100, 300), mk(22, 300, 300)]);
  });
  near(await lab.js(() => canvas.zoom), zoomBeforeReorder * 2, zoomBeforeReorder * 0.1, 'reordered TouchList must not rebase pinch');

  // Live mouse pointer survives parent multi-touch, and aggregate cap (16) holds across frames + parent touches.
  const twoSamePage = JSON.stringify({
    frames: [
      { id: 'fa', name: 'A', file: 'a.html', width: 400, height: 300, x: 0, y: 0 },
      { id: 'fb', name: 'B', file: 'b.html', width: 400, height: 300, x: 460, y: 0 },
    ],
  });
  await lab.js(([html, design]) => aereCanvas.load({ files: { 'a.html': html, 'b.html': html }, design, mode: 'interact' }), [interactiveHTML, twoSamePage]);
  await lab.page.waitForFunction(() => document.querySelectorAll('.art iframe[data-aere-loaded="1"]').length === 2);
  await lab.settle();
  const zoomBeforeHybrid = await lab.js(() => canvas.zoom);
  await lab.page.mouse.move(50, 500);
  await lab.page.mouse.down();
  await lab.js(() => {
    const mk = (id, x, y) => ({ identifier: id, clientX: x, clientY: y, screenX: x, screenY: y });
    const list = [mk(101, 250, 500), mk(102, 320, 500)];
    const ts = new Event('touchstart', { bubbles: true, cancelable: true });
    Object.defineProperties(ts, { touches: { value: list }, changedTouches: { value: list }, targetTouches: { value: list } });
    canvas.root.dispatchEvent(ts);
    // Lift touch 102 only: live mouse pointer + touch 101 remain (2 contacts), proving mouse was not deleted.
    const te = new Event('touchend', { bubbles: true, cancelable: true });
    Object.defineProperties(te, { touches: { value: [list[0]] }, changedTouches: { value: [list[1]] }, targetTouches: { value: [list[0]] } });
    canvas.root.dispatchEvent(te);
  });
  await lab.page.mouse.move(10, 500);
  await lab.page.mouse.move(200, 500);
  const zoomAfterHybrid = await lab.js(() => canvas.zoom);
  await lab.js(() => {
    const mk = (id, x, y) => ({ identifier: id, clientX: x, clientY: y, screenX: x, screenY: y });
    const te = new Event('touchend', { bubbles: true, cancelable: true });
    Object.defineProperties(te, { touches: { value: [] }, changedTouches: { value: [mk(101, 250, 500)] }, targetTouches: { value: [] } });
    canvas.root.dispatchEvent(te);
  });
  await lab.page.mouse.up();
  assert.ok(zoomAfterHybrid > zoomBeforeHybrid * 1.1 || zoomAfterHybrid < zoomBeforeHybrid * 0.9, 'live mouse pointer survives parent multi-touch');

  // Verify the aggregate contact cap literally stops at 16 by observing zoom does not move for a 17th contact.
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  const zoomAtCap = await lab.js(() => canvas.zoom);
  await lab.js(() => {
    const pA = canvas.pages.get('fa').page, pB = canvas.pages.get('fb').page;
    const mkF = (n) => Array.from({ length: n }, (_, i) => ({ id: i, x: 20 + i * 5, y: 20, sx: 100 + i * 5, sy: 100 }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: pA.view.contentWindow, data: { __aereCanvas: 1, token: pA.bridgeToken, type: 'touch', phase: 'track', touches: mkF(8) } }));
    window.dispatchEvent(new MessageEvent('message', { origin: 'null', source: pB.view.contentWindow, data: { __aereCanvas: 1, token: pB.bridgeToken, type: 'touch', phase: 'track', touches: mkF(8) } }));
    // Cap is full (16/16). Two parent touches must NOT displace or overflow the frame pair.
    const mk = (id, x, y) => ({ identifier: id, clientX: x, clientY: y, screenX: x, screenY: y });
    const ts = new Event('touchstart', { bubbles: true, cancelable: true });
    Object.defineProperties(ts, { touches: { value: [mk(201, 100, 400), mk(202, 200, 400)] }, changedTouches: { value: [mk(201, 100, 400), mk(202, 200, 400)] }, targetTouches: { value: [mk(201, 100, 400), mk(202, 200, 400)] } });
    canvas.root.dispatchEvent(ts);
    const tm = new Event('touchmove', { bubbles: true, cancelable: true });
    Object.defineProperties(tm, { touches: { value: [mk(201, 50, 400), mk(202, 350, 400)] }, changedTouches: { value: [mk(201, 50, 400), mk(202, 350, 400)] }, targetTouches: { value: [mk(201, 50, 400), mk(202, 350, 400)] } });
    canvas.root.dispatchEvent(tm);
    const te = new Event('touchend', { bubbles: true, cancelable: true });
    Object.defineProperties(te, { touches: { value: [] }, changedTouches: { value: [mk(201, 50, 400), mk(202, 350, 400)] }, targetTouches: { value: [] } });
    canvas.root.dispatchEvent(te);
    canvas.releaseFrame('fa');
    canvas.releaseFrame('fb');
  });
  near(await lab.js(() => canvas.zoom), zoomAtCap, 0.001, 'root touches respect 16-contact aggregate cap');

  // Focused input of ANY type (e.g. checkbox) keeps Ctrl/Cmd zoom shortcuts (start non-fitted so Control+0 would differ).
  await lab.js((design) => aereCanvas.load({ files: { 'board.html': '<!doctype html><body><input id="chk" type="checkbox"></body>' }, design, mode: 'interact' }), interactiveDesign);
  await lab.page.waitForFunction(() => document.querySelector('.art iframe')?.dataset.aereLoaded === '1');
  await lab.js(() => aereCanvas.zoom(1.5));
  await lab.settle();
  const zoomBeforeChk = await lab.js(() => canvas.zoom);
  await lab.page.frameLocator('.art iframe').locator('#chk').focus();
  await lab.page.keyboard.press('Control+0');
  await lab.settle();
  near(await lab.js(() => canvas.zoom), zoomBeforeChk, 0.001, 'checkbox focus keeps zoom shortcut');
}, { plain: true, state: { files: { 'board.html': interactiveHTML }, design: interactiveDesign, mode: 'interact' } });

test('option C: zoom telemetry, mode shortcuts 1/2/3, and cleared bottom toolbar offset', async (lab) => {
  await lab.settle();
  const initialZooms = await lab.told('zoom');
  const initialPcts = await lab.told('zoomPercent');
  assert.ok(initialZooms.length >= 1, 'canvas should report initial zoom');
  assert.equal(initialZooms.length, initialPcts.length, 'zoom and zoomPercent emit together');
  assert.ok(Number.isFinite(initialZooms.at(-1)) && initialZooms.at(-1) >= 0.03 && initialZooms.at(-1) <= 4);

  // Authoritative whole percent prevents rounding mismatch (e.g. 0.8849 -> 88%, never 0.885 -> 89%).
  await lab.js(() => canvas.setView(0, 0, 0.8849));
  await lab.settle();
  const pctAfterEdge = (await lab.told('zoomPercent')).at(-1);
  const zoomAfterEdge = (await lab.told('zoom')).at(-1);
  assert.equal(pctAfterEdge, 88);
  assert.equal(Math.round(zoomAfterEdge * 100), 88);

  // Zoom in reports updated percent; repeated render at same percent does not spam.
  await lab.js(() => aereCanvas.zoom(1.5));
  await lab.settle();
  const afterZoom = await lab.told('zoom');
  assert.ok(afterZoom.length > initialZooms.length + 1, 'zoom change must emit zoom message');
  assert.ok(afterZoom.at(-1) > zoomAfterEdge);
  await lab.js(() => canvas.draw());
  await lab.settle();
  assert.equal((await lab.told('zoom')).length, afterZoom.length, 'unchanged zoom percent must deduplicate');

  // The floating dock + zoom pill stay at the bottom in every mode (a26).
  await lab.key('2');
  assert.equal(await lab.js(() => canvas.mode), 'edit');
  assert.equal(await lab.page.locator('[data-id="tool.pen"]').getAttribute('aria-pressed'), 'false');
  assert.equal(await lab.page.locator('.bottom-dock').isVisible(), true);
  assert.equal(await lab.page.locator('[data-id="zoom.pill"]').isVisible(), true);
  assert.equal(await lab.js(() => parseFloat(getComputedStyle(document.querySelector('.bottom-dock')).bottom)), 14);
  await lab.key('3');
  assert.equal(await lab.js(() => canvas.mode), 'comment');
  assert.equal(await lab.js(() => canvas.tool), 'comment');
  await lab.key('1');
  assert.equal(await lab.js(() => canvas.mode), 'interact');
  assert.equal(await lab.js(() => canvas.tool), 'select');

  // Switching interact <-> comment never reloads iframe state.
  const loadsBefore = await lab.js(() => canvas.loads);
  await lab.key('3');
  await lab.key('1');
  assert.equal(await lab.js(() => canvas.loads), loadsBefore);

  // Comment badge count mirrors open comments array.
  await lab.js(() => aereCanvas.comments([
    { id: 'c1', number: 1, state: 'open', text: 'One', frame: 'page', at: [0.2, 0.2], on: [0.2, 0.2] },
    { id: 'c2', number: 2, state: 'sent', text: 'Two', frame: 'page', at: [0.5, 0.5], on: [0.5, 0.5] },
  ]));
  await lab.settle();
  assert.equal(await lab.js(() => document.querySelectorAll('.pin .pn').length), 2);
});

test('a26 on phone: dock and zoom pill respect --below and hide under a sheet', async (lab) => {
  await lab.js(() => aereCanvas.load({ below: 64 }));
  await lab.settle();
  assert.equal(await lab.page.locator('.bottom-dock .tool-btn').count(), 7);
  assert.equal(await lab.page.locator('[data-id="tool.select"]').getAttribute('aria-pressed'), 'true');
  const bottom = await lab.js(() => ({
    dock: parseFloat(getComputedStyle(document.querySelector('.bottom-dock')).bottom),
    zoom: parseFloat(getComputedStyle(document.querySelector('.zoom-pill')).bottom),
  }));
  assert.ok(bottom.dock >= 64 && bottom.zoom >= 64, `dock ${bottom.dock} / pill ${bottom.zoom} must clear --below`);
  await lab.js(() => canvas.setPick({ kind: 'frame', frame: canvas.frame('page') }));
  await lab.settle();
  assert.equal(await lab.js(() => document.querySelector('.bottom-dock').hidden), true, 'sheet hides dock');
  assert.equal(await lab.js(() => document.querySelector('.zoom-pill').hidden), true, 'sheet hides zoom pill');
  await lab.js(() => canvas.setPick(null));
  await lab.settle();
  assert.equal(await lab.page.locator('.bottom-dock').isVisible(), true);
}, { phone: true });

test('a26 dock switches Interact default, Pan, tools and Comment', async (lab) => {
  const pressed = (id) => lab.page.locator(`[data-id="tool.${id}"]`).getAttribute('aria-pressed');
  assert.equal(await pressed('select'), 'true');
  for (const id of ['hand', 'text', 'frame', 'note', 'pen', 'comment']) assert.equal(await pressed(id), 'false', id);
  await lab.page.locator('[data-id="tool.text"]').click();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.tool), 'text');
  assert.equal(await lab.js(() => canvas.mode), 'edit');
  assert.equal(await pressed('text'), 'true');
  assert.equal(await pressed('select'), 'false');
  await lab.page.locator('[data-id="tool.hand"]').click();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.tool), 'hand');
  assert.equal(await pressed('hand'), 'true');
  await lab.page.locator('[data-id="tool.comment"]').click();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.mode), 'comment');
  assert.equal(await pressed('comment'), 'true');
  // Comment → an edit tool goes straight into Edit mode (never stays interact with a crosshair).
  await lab.page.locator('[data-id="tool.text"]').click();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.tool), 'text');
  assert.equal(await lab.js(() => canvas.mode), 'edit');
  assert.equal(await pressed('text'), 'true');
  await lab.page.locator('[data-id="tool.comment"]').click();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.mode), 'comment');
  await lab.page.locator('[data-id="tool.select"]').click();
  await lab.settle();
  assert.equal(await lab.js(() => canvas.mode), 'interact');
  assert.equal(await lab.js(() => canvas.tool), 'select');
  assert.equal(await pressed('select'), 'true');
  await lab.js(() => aereCanvas.comments([{ id: 'c1', number: 1, state: 'open', text: 'One', frame: 'page', at: [0.2, 0.2], on: [0.2, 0.2] }]));
  await lab.settle();
  assert.equal(await lab.page.locator('[data-id="tool.comment"] .t-badge').innerText(), '1');
});

test('a26 zoom pill formats percent and offers Fit all / 50% / 100% / 200%', async (lab) => {
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  const fitText = await lab.js(() => canvas.zoomText());
  assert.match(fitText, /^\d+%$/);
  assert.equal(await lab.page.locator('[data-id="zoom.pill"] .zp').innerText(), fitText);
  await lab.page.locator('[data-id="zoom.pill"]').click();
  await lab.settle();
  const menu = await lab.page.locator('.menu').innerText();
  for (const text of ['Fit all', '50%', '100%', '200%']) assert.ok(menu.includes(text), text);
  await lab.page.locator('[data-id="menu.zoom.50"]').click();
  await lab.settle();
  assert.ok(Math.abs((await lab.js(() => canvas.zoom)) - 0.5) < 0.001);
  assert.equal(await lab.page.locator('[data-id="zoom.pill"] .zp').innerText(), '50%');
  await lab.js(() => aereCanvas.zoomTo(0.14));
  await lab.settle();
  assert.equal(await lab.page.locator('[data-id="zoom.pill"] .zp').innerText(), '14%');
  assert.equal(await lab.js(() => canvas.zoomText(0.146)), '15%');
  await lab.js(() => aereCanvas.zoomTo(0.03));
  await lab.settle();
  assert.equal(await lab.page.locator('[data-id="zoom.pill"] .zp').innerText(), '3%');
  await lab.js(() => aereCanvas.fit());
  await lab.settle();
  const fittedZoom = await lab.js(() => canvas.zoom);
  await lab.js((zoom) => aereCanvas.zoomTo(zoom), fittedZoom);
  await lab.settle();
  assert.equal(await lab.js(() => canvas.isFitted), false, 'picking a level leaves Fit all');
});

test('a26 per-frame Reset, Play and Focus header buttons are real actions', async (lab) => {
  const header = (id, act) => lab.page.locator(`.nm[data-frame="${id}"] [data-frame-act="${act}"]`);
  for (const act of ['reset', 'play', 'focus']) assert.equal(await header('page', act).count(), 1, act);
  await header('page', 'play').click();
  await lab.settle();
  assert.deepEqual((await lab.told('play')).at(-1), { frame: 'page' });
  const before = await lab.js(() => { const f = canvas.frame('phone'), r = canvas.rectOfPick({ kind: 'frame', frame: f }); return { zoom: canvas.zoom, r, w: document.querySelector('.cv').clientWidth, h: document.querySelector('.cv').clientHeight }; });
  await header('phone', 'focus').click();
  await lab.settle();
  const after = await lab.js(() => { const f = canvas.frame('phone'), r = canvas.rectOfPick({ kind: 'frame', frame: f }); return { zoom: canvas.zoom, isFitted: canvas.isFitted, r, w: document.querySelector('.cv').clientWidth, h: document.querySelector('.cv').clientHeight }; });
  assert.equal(after.isFitted, false, 'focus leaves fit-all');
  assert.ok(after.zoom > before.zoom, 'focus zooms into the frame');
  assert.ok(after.r.left >= -1 && after.r.top >= -1 && after.r.left + after.r.width <= after.w + 1 && after.r.top + after.r.height <= after.h + 1, 'focused frame fits in view');
  await lab.js(() => { window.__beforeFrame = canvas.pages.get('page').page.view; });
  await header('page', 'reset').click();
  await lab.page.waitForFunction(() => { const part = canvas.pages.get('page'); return part.page.view !== window.__beforeFrame && part.isReady; });
  assert.equal(await lab.js(() => canvas.pages.get('page').page.view !== window.__beforeFrame), true, 'reset reloads the frame page');
});

test('option C: interactive iframe forwards un-prevented 1/2/3 mode shortcuts', async (lab) => {
  const boardHTML = `<!doctype html><html><body>
    <input id="inp" value="abc">
    <button id="stop" type="button">Stop</button>
    <script>
      document.getElementById('stop').addEventListener('keydown', (e) => { if (e.key === '2') e.preventDefault(); });
    </script>
  </body></html>`;
  const boardDesign = JSON.stringify({ frames: [{ id: 'b', name: 'Board', file: 'board.html', width: 600, height: 400, x: 0, y: 0 }] });
  await lab.js(([html, d]) => aereCanvas.load({ files: { 'board.html': html }, design: d, mode: 'interact' }), [boardHTML, boardDesign]);
  await lab.page.waitForFunction(() => document.querySelector('.art iframe')?.dataset.aereLoaded === '1');
  await lab.settle();

  // Typing in an input inside the iframe does NOT switch mode.
  await lab.page.frameLocator('.art iframe').locator('#inp').focus();
  await lab.page.keyboard.press('2');
  await lab.settle();
  assert.equal(await lab.js(() => canvas.mode), 'interact');

  // An iframe handler calling preventDefault() keeps the key.
  await lab.page.frameLocator('.art iframe').locator('#stop').focus();
  await lab.page.keyboard.press('2');
  await lab.settle();
  assert.equal(await lab.js(() => canvas.mode), 'interact');

  // Un-prevented '3' on a focused non-field switches to Comment mode.
  await lab.page.keyboard.press('3');
  await lab.settle();
  assert.equal(await lab.js(() => canvas.mode), 'comment');
}, { plain: true });

// MARK: Running them

const browser = await chromium.launch();
let failed = 0;
const wanted = args.length ? tests.filter((item) => args.some((part) => item.name.includes(part))) : tests;
for (const { name, body, options } of wanted) {
  state = { files, design, mode: 'edit', ...(options.phone ? { isPhone: true } : {}), ...options.state };
  asked = [];
  const context = await browser.newContext({ viewport: options.phone ? { width: 393, height: 740 } : mac, colorScheme: options.dark ? 'dark' : 'light', hasTouch: !!options.phone, deviceScaleFactor: shotsAt && !options.plain ? 2 : 1 });
  const page = await context.newPage(), problems = [];
  page.on('pageerror', (error) => problems.push(error.stack));
  await page.goto(address + '/');
  await page.waitForFunction(() => window.sent?.some((item) => item.ready));
  const lab = new Lab(page);
  await lab.settle();
  await page.waitForTimeout(60);
  try { await body(lab); assert.deepEqual(problems, []); console.log(`ok    ${name}`); }
  catch (error) { failed++; console.log(`FAIL  ${name}\n${String(error.stack ?? error).split('\n').slice(0, 9).join('\n')}${problems.length ? '\n' + problems[0] : ''}`); if (shotsAt) await page.screenshot({ path: path.join(shotsAt, `FAIL-${name.slice(0, 20)}.png`) }).catch(() => {}); }
  await context.close();
}
await browser.close();
server.close();
console.log(failed ? `${failed} of ${wanted.length} failed` : `${wanted.length} passed`);
process.exit(failed ? 1 : 0);
