// Tests of the page a doc is typed in (Aere Browser/Agents/Artifacts/Canvas/doc.js) in a real browser. doc.html is doc.md as Aere writes it
// (held to that by phone/Kit's ArtifactDocHTMLTests).
//   node tools/canvas/doc.test.mjs [part of a test's name …]      (needs Playwright; --shots <folder> keeps pictures)
//   … --fuzz make <folder> <how many>, then AERE_DOCS=<folder> swift test --filter ArtifactDocHTMLTests/testMakes in phone/Kit, then --fuzz check
//   <folder>: random words and marks, written as Markdown by doc.js and read again by Aere, are what they were.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const playwright = require('playwright');
const here = path.dirname(fileURLToPath(import.meta.url)), root = path.join(here, '../..'), read = (name) => fs.readFileSync(path.join(root, name), 'utf8');
const args = process.argv.slice(2), take = (name) => args.includes(name) ? args.splice(args.indexOf(name), 2)[1] : null;
const shotsAt = take('--shots'), engine = take('--browser') ?? 'chromium';
const code = read('Aere Browser/Agents/Artifacts/Canvas/doc.js'), render = read('Aere Browser/Agents/Artifacts/ArtifactRender.swift');
const css = render.match(/static let css = """\n([\s\S]*?)\n    """/)[1];
const doc = read('tools/canvas/doc.md'), html = read('tools/canvas/doc.html');
const colours = ':root{--aere-paper:#f5f4ef;--aere-card:#fffefa;--aere-ink:#161512;--aere-ink-2:#6b675d;--aere-ink-faint:#d9d6cb;--aere-accent:#c8281e;--aere-font:system-ui,sans-serif;--aere-mono:monospace}body{background:var(--aere-paper);color:var(--aere-ink);font-family:var(--aere-font)}';
const pageOf = (design, html) => `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>${colours}${css}</style></head><body class="doc"><script>window.sent=[];window.aereCanvasHost=(text)=>sent.push(JSON.parse(text))</script><main class="doc">\n${html}</main><script type="application/json" id="aere-state">${JSON.stringify({ design, file: 'doc.md' }).replace(/</g, '\\u003c')}</script><script>${code}</script></body></html>`;

const tests = [], test = (name, body, options = {}) => tests.push({ name, body, options });

class Lab {
  constructor(page) { this.page = page; }
  js(body, arg) { return this.page.evaluate(body, arg); }
  settle() { return this.js(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(done, 5))))); }
  async key(...keys) { for (const key of keys) await this.page.keyboard.press(key); await this.settle(); }
  async type(text) { await this.page.keyboard.type(text); await this.settle(); }
  /// Marks `words` in the doc, or puts the caret before or behind them.
  async mark(words, side = null, to = words) {
    await this.js(([words, side, to]) => {
      const main = document.querySelector('main'), find = (words, isEnd) => { const walk = document.createTreeWalker(main, 4); for (let node; (node = walk.nextNode());) { const at = node.data.indexOf(words); if (at >= 0 && !node.parentElement.closest('figure')) return [node, at + (isEnd ? words.length : 0)]; } throw new Error(`no “${words}”`); };
      main.focus();
      const [a, b] = [find(words, side === 'after'), find(to, side !== 'before')];
      getSelection().setBaseAndExtent(...a, ...b);
    }, [words, side, to]);
    await this.settle();
  }
  async press(id) { await this.page.locator(`[data-id="${id}"]`).click(); await this.settle(); }
  /// The Markdown the app has now.
  async text() { return this.js(() => { aereCanvas.flush(); return sent.filter((item) => item.changed).at(-1)?.changed.design ?? null; }); }
  told(name) { return this.js((name) => sent.filter((item) => name in item).map((item) => item[name]), name); }
  shot(name) { return shotsAt && this.page.screenshot({ path: path.join(shotsAt, `${name}.png`) }); }
  bar() { return this.js(() => [...document.querySelectorAll('.quick [data-id]')].map((el) => el.dataset.id)); }
}
const changed = (from, to, text = doc) => { assert.ok(text.includes(from), from); return text.replace(from, () => to); };
const simple = (design, html) => ({ design, html });

test('Nothing changed is nothing written, and one word changes one line', async (lab) => {
  await lab.mark('online', 'after');
  await lab.type('!');
  assert.equal(await lab.text(), changed('January**, online', 'January**, online!'));
  await lab.shot('doc-typed');
  await lab.key('Backspace');
  // As it was: also its line break.
  assert.equal(await lab.text(), doc);
  assert.deepEqual((await lab.told('changed')).map((item) => item.steps > 0), [true, true]);
});

test('Two changes in one paragraph, and its lines still end where they did', async (lab) => {
  await lab.mark('The sale runs', 'before');
  await lab.type('Note: ');
  await lab.mark('Every kettle', 'after');
  await lab.type('s');
  await lab.mark('by a fifth.', 'after');
  await lab.type(' Tell Ana.');
  assert.equal(await lab.text(), doc.replace('The sale runs', 'Note: The sale runs').replace('Every kettle', 'Every kettles').replace('by a fifth.', 'by a fifth. Tell Ana.'));
});

test('Typing without a pause is told every few seconds', async (lab) => {
  await lab.mark('by a fifth.', 'after');
  const until = Date.now() + 4000;
  while (Date.now() < until) { await lab.page.keyboard.type('a'); await lab.page.waitForTimeout(100); }
  const told = await lab.told('changed');
  assert.ok(told.length >= 1 && told.length <= 2, `${told.length}`);
  assert.match(told[0].design, /by a fifth\.a{5,}/);
});

test('A sign that is only a word never begins a line of its own', async (lab) => {
  await lab.mark('returns', 'after');
  await lab.type(' only');
  assert.equal(await lab.text(), 'A good start with - 3 returns only, all of them');
}, simple('A good start with\n\\- 3 returns, all of them', '<p data-at="0-2">A good start with\n- 3 returns, all of them</p>\n'));

test('Bold is one change, and code is typed as it is', async (lab) => {
  await lab.mark('by a fifth');
  await lab.key("ControlOrMeta+b");
  await lab.text();
  assert.equal((await lab.told('changed')).at(-1).steps, 1);
  assert.equal(await lab.js(() => document.querySelector('main').spellcheck), true);
  await lab.mark('const off', 'after');
  assert.equal(await lab.js(() => document.querySelector('main').spellcheck), false);
  await lab.page.locator('main.doc p').first().click();
  assert.deepEqual(await lab.js(() => ['autocapitalize', 'autocorrect'].map((name) => document.querySelector('main').getAttribute(name))), ['sentences', 'on']);
});

test('Every block is written as it can be read', async (lab) => {
  for (const [words, typed, from, to] of [
    ['Winter sale', '*s', '# Winter sale plan', '# Winter sale\\*s plan'],
    ['After', ' all', '* After', '* After all'],
    ['open at 8', '.', '  * open at 8', '  * open at 8.'],
    ['First', ' one', '1) First\n2) Second,\n   with', '1) First one\n2) Second,\n   with'],
    ['Print signs', ' now', '- [x] Print signs', '- [x] Print signs now'],
    ['Prices', ' all', '> Prices follow', '> Prices all follow'],
    ['Kettle', ' XL', '| Kettle | 60', '| Kettle XL | 60'],
    ['the notes', '|', '[the notes](notes.md)', '[the notes|](notes.md)'],
    ['const off = 0.2;', '\n', 'const off = 0.2;\n\n', 'const off = 0.2;\n\n\n'],
    ['Last line', ' but', 'Last line\\\n', 'Last line but\\\n'],
  ]) {
    await lab.mark(words, 'after');
    await lab.type(typed);
    assert.equal(await lab.text(), changed(from, to), words);
    await lab.key('ControlOrMeta+z');
    assert.equal(await lab.text(), doc, words);
  }
});

test('Marked words: bold, italic, a link, and what kind of block it is', async (lab) => {
  await lab.mark('online and in');
  assert.deepEqual(await lab.bar(), ['kind', 'bold', 'italic', 'link', 'ask']);
  await lab.shot('doc-bar');
  await lab.press('bold');
  assert.equal(await lab.text(), changed('online and in\nthe', '**online and in**\nthe'));
  await lab.press('bold');
  assert.equal(await lab.text(), doc);
  await lab.press('italic');
  await lab.press('link');
  await lab.page.keyboard.type('shop.test/a (b)');
  await lab.key('Enter');
  assert.deepEqual(await lab.bar(), ['link.address', 'link.done'], 'no address');
  await lab.page.locator('[data-id="link.address"]').fill('shop.test/a_(b)');
  await lab.key('Enter');
  assert.equal(await lab.text(), changed('online and in\nthe', '[*online and in*](https://shop.test/a_%28b%29)\nthe'));
  await lab.key('ControlOrMeta+z', 'ControlOrMeta+z', 'ControlOrMeta+z', 'ControlOrMeta+z');
  assert.equal(await lab.text(), doc);
  await lab.key('ControlOrMeta+Shift+z');
  assert.ok((await lab.text()).includes('**online and in**\nthe'));
  await lab.key('ControlOrMeta+z');
  await lab.mark('The sale runs');
  await lab.press('kind');
  await lab.shot('doc-kinds');
  await lab.press('kind.h2');
  assert.equal(await lab.text(), changed('The sale runs from **10 to 24 January**, online and in\nthe', '## The sale runs from 10 to 24 January, online and in the'));
  assert.equal(await lab.js(() => getSelection().toString()), 'The sale runs');
  await lab.key('ControlOrMeta+z');
  await lab.mark('What happens');
  assert.deepEqual(await lab.bar(), ['kind', 'italic', 'link', 'ask']);
  await lab.press('kind');
  await lab.press('kind.blockquote');
  assert.equal(await lab.text(), changed('## What', '> What'));
});

test('What is marked goes along with a message, and Ask', async (lab) => {
  await lab.mark('Two weeks before');
  assert.deepEqual((await lab.told('picked')).at(-1), { name: '“Two weeks before”', kind: 'words', words: 'Two weeks before', file: 'doc.md' });
  await lab.press('ask');
  assert.equal((await lab.told('ask')).at(-1).words, 'Two weeks before');
  await lab.js(() => aereCanvas.dropPick());
  await lab.settle();
  assert.equal((await lab.told('picked')).at(-1), null);
  assert.deepEqual(await lab.bar(), []);
});

test('A link: its address opens, changes and goes', async (lab) => {
  await lab.mark('newsletter', 'after');
  await lab.key('ArrowLeft');
  assert.deepEqual(await lab.bar(), ['link.open', 'link.change', 'link.remove']);
  assert.deepEqual(await lab.js(() => { const el = document.querySelector('[data-id="link.open"]'); return [el.getAttribute('href'), el.target, el.textContent]; }), ['https://shop.test/news', '_blank', 'shop.test/news']);
  await lab.press('link.change');
  await lab.page.locator('[data-id="link.address"]').fill('me@shop.test');
  await lab.key('Enter');
  assert.equal(await lab.text(), changed('(https://shop.test/news "Our news")', '(mailto:me@shop.test)'));
  await lab.press('link.remove');
  assert.equal(await lab.text(), changed('[newsletter](https://shop.test/news "Our news")', 'newsletter'));
});

test('New lines and what begins them', async (lab) => {
  await lab.mark('by a fifth.', 'after');
  await lab.key('Enter');
  await lab.type('# Title');
  await lab.key('Enter');
  await lab.type('- one');
  await lab.key('Enter');
  await lab.type('two');
  await lab.key('Enter', 'Tab');
  await lab.type('deeper');
  await lab.key('Enter', 'Enter', 'Enter');
  await lab.type('3. three');
  await lab.key('Enter', 'Enter');
  await lab.type('> said');
  await lab.key('Enter');
  await lab.type('again');
  await lab.key('Enter', 'Enter');
  await lab.type('[] to do');
  await lab.key('Enter');
  await lab.type('more');
  await lab.key('Enter', 'Enter');
  await lab.type('some **bold** and `code` and _soft_ words, # not a title');
  await lab.key('Enter');
  await lab.type('```js');
  await lab.key('Enter');
  await lab.type('a');
  await lab.key('Enter');
  await lab.type('b');
  await lab.key('Enter', 'Enter', 'Enter');
  await lab.type('---');
  await lab.key('Enter');
  await lab.type('end');
  assert.equal(await lab.text(), changed('by a fifth.\n', 'by a fifth.\n\n# Title\n\n- one\n- two\n  - deeper\n\n3. three\n\n> said\\\n> again\n\n- [ ] to do\n- [ ] more\n\nsome **bold** and `code` and *soft* words, # not a title\n\n```js\na\nb\n```\n\n---\n\nend\n'));
  await lab.shot('doc-new');
});

test('Typed signs at the start can be taken back', async (lab) => {
  await lab.mark('by a fifth.', 'after');
  await lab.key('Enter');
  await lab.type('1. x');
  await lab.key('ControlOrMeta+z');
  await lab.key('ControlOrMeta+z');
  assert.ok((await lab.text()).includes('by a fifth.\n\n1\\.\n\n## What'), await lab.text());
});

test('Deleting over blocks, and at their edges', async (lab) => {
  await lab.mark('goes down', null, 'on the day'.replace('on', 'On').replace('day', 'day'));
  await lab.key('Backspace');
  assert.equal(await lab.text(), changed('Every', 'Every', doc.replace(/online and in\nthe shop\. Every kettle from \*last season\* goes down[\s\S]*?On the day\n/, 'online and in\nthe shop. Every kettle from *last season* \n').replace('*last season* \n', '*last season*\n')).replace('*last season*\n  * open at 8\n  * `banner` on\n* After', '*last season*\n\n* open at 8\n* `banner` on\n* After'));
  await lab.key('ControlOrMeta+z');
  assert.equal(await lab.text(), doc);
  await lab.mark('What happens', 'before');
  await lab.key('Backspace');
  assert.equal(await lab.text(), changed('## What', 'What'));
  await lab.key('Backspace');
  assert.equal(await lab.text(), changed('online and in\nthe shop. Every kettle from *last season* goes down by a fifth.\n\n## What', 'online and in\nthe shop. Every kettle from *last season* goes down by a fifth.What'));
  await lab.key('ControlOrMeta+z', 'ControlOrMeta+z');
  assert.equal(await lab.text(), doc);
  await lab.mark('open at 8', 'before');
  await lab.key('Backspace');
  assert.equal(await lab.text(), changed('  * open at 8', '* open at 8'));
  await lab.key('ControlOrMeta+z');
  await lab.mark('when', 'after');
  await lab.key('Delete');
  assert.equal(await lab.text(), changed('when\n\n* Two weeks before: tell the [newsletter](https://shop.test/news "Our news")', 'whenTwo weeks before: tell the [newsletter](https://shop.test/news "Our news")\n'));
  await lab.key('ControlOrMeta+z');
  await lab.key('ControlOrMeta+a', 'Backspace');
  assert.equal(await lab.text(), '');
  assert.equal(await lab.js(() => document.querySelector('main').className), 'doc typed blank');
  await lab.shot('doc-blank');
  await lab.type('New');
  assert.equal(await lab.text(), 'New\n');
  await lab.key('ControlOrMeta+z', 'ControlOrMeta+z');
  assert.equal(await lab.text(), doc);
});

test('Lists: in and out, to numbers and to text', async (lab) => {
  await lab.mark('After', 'after');
  await lab.key('Tab');
  assert.equal(await lab.text(), changed('* After', '  * After'));
  await lab.key('Shift+Tab');
  assert.equal(await lab.text(), doc);
  await lab.mark('On the day', null, 'open at 8');
  await lab.press('kind');
  await lab.press('kind.p');
  assert.equal(await lab.text(), changed('* On the day\n  * open at 8\n  * `banner` on\n* After', '\nOn the day\n\nopen at 8\n\n* `banner` on\n* After'));
  await lab.key('ControlOrMeta+z');
  await lab.mark('On the day');
  await lab.press('kind');
  await lab.press('kind.ol');
  assert.equal(await lab.text(), changed('* Two', '1. Two').replace('* On the day\n  * open at 8\n  * `banner` on\n* After', '2. On the day\n   * open at 8\n   * `banner` on\n3. After'));
  await lab.key('ControlOrMeta+z');
  await lab.mark('Every kettle', null, 'What happens');
  await lab.press('kind');
  await lab.press('kind.ul');
  assert.equal(await lab.text(), changed('The sale runs from **10 to 24 January**, online and in\nthe shop. Every kettle from *last season* goes down by a fifth.\n\n## What happens when\n\n* Two', '* The sale runs from **10 to 24 January**, online and in the shop. Every kettle from *last season* goes down by a fifth.\n* What happens when\n* Two'));
  await lab.key('ControlOrMeta+z');
  assert.equal(await lab.text(), doc);
});

test('Boxes are ticked, and a table goes on', async (lab) => {
  await lab.page.locator('main input').first().click();
  assert.equal(await lab.text(), changed('- [ ] Order', '- [x] Order'));
  await lab.key('ControlOrMeta+z');
  assert.equal(await lab.text(), doc);
  await lab.mark('Kettle', 'after');
  await lab.key('Tab');
  await lab.type('+');
  await lab.mark('9', 'after');
  await lab.key('Tab');
  await lab.type('Spoon|');
  await lab.key('Tab');
  await lab.type('3');
  assert.equal(await lab.text(), changed('| 60 | 48 |', '| 60+ | 48 |').replace('| 9 |\n', '| 9 |\n| Spoon\\| | 3 |  |\n'));
});

test('Words from elsewhere come as words', async (lab) => {
  const paste = (text) => lab.js((text) => { const data = new DataTransfer(); data.setData('text/plain', text); data.setData('text/html', '<b onclick="x()">no</b>'); document.querySelector('main').dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true })); }, text);
  await lab.mark('online');
  await paste('here & <b>there</b>');
  assert.equal(await lab.text(), changed('online and in\nthe', 'here & <b>there</b> and in\nthe'));
  await lab.key('ControlOrMeta+z');
  await lab.mark('by a fifth.', 'after');
  await paste(' End.\n\n- a\n- b\r\n\n## Head\nWords');
  assert.equal(await lab.text(), changed('online and in\nthe shop. Every kettle from *last season* goes down by a fifth.\n', 'online and in\nthe shop. Every kettle from *last season* goes down by a fifth. End.\n\n- a\n- b\n\n## Head\n\nWords\n'));
});

const pasteIn = (lab, text) => lab.js((text) => { const data = new DataTransfer(); data.setData('text/plain', text); document.querySelector('main').dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true })); }, text);
test('Lines pasted into an item, wherever the caret stands', async (lab) => {
  for (const [words, side, to] of [
    ['bowls', 'before', '- cups\n- one\n\ntwobowls\n\n- spoons'],
    ['bo', 'after', '- cups\n- boone\n\ntwowls\n\n- spoons'],
    ['bowls', 'after', '- cups\n- bowlsone\n\ntwo\n\n- spoons'],
  ]) {
    await lab.mark(words, side);
    await pasteIn(lab, 'one\n\ntwo');
    assert.equal(await lab.text(), to, `${words} ${side}`);
    await lab.type('!');
    assert.equal(await lab.text(), to.replace('two', 'two!'));
    await lab.key('ControlOrMeta+z', 'ControlOrMeta+z');
    assert.equal(await lab.text(), '- cups\n- bowls\n- spoons');
  }
  await lab.mark('bo', 'after');
  await pasteIn(lab, 'x\n\n## Head\n- a\n\nEnd ');
  assert.equal(await lab.text(), '- cups\n- box\n\n## Head\n\n- a\n\nEnd wls\n\n- spoons');
}, simple('- cups\n- bowls\n- spoons', '<ul data-at="0-3"><li>cups</li><li>bowls</li><li>spoons</li></ul>\n'));

const deep = ['*   one', '    * in one,', '      and more', '        - deepest', '*   two', '', '1. a', '1. b', '1. c', '', '|a|b|', '|-|:-:|', '|cup | 1|', '|pot|2|', ''].join('\n');
test('Items and rows nobody touched keep their lines', async (lab) => {
  const type = async (words, text, from, to) => { await lab.mark(words, 'after'); await lab.type(text); assert.equal(await lab.text(), changed(from, to, deep)); await lab.key('ControlOrMeta+z'); assert.equal(await lab.text(), deep); };
  await type('two', '!', '*   two', '* two!');
  await type('deepest', '!', '- deepest', '- deepest!');
  await type('pot', 's', '|pot|2|', '| pots | 2 |');
  await lab.mark('and more', 'after');
  await lab.key('Enter');
  await lab.type('new');
  assert.equal(await lab.text(), changed('      and more\n', '      and more\n    * new\n', deep));
  await lab.key('ControlOrMeta+z', 'ControlOrMeta+z');
  await lab.mark('a', 'after');
  await lab.js(() => { const at = document.querySelector('ol li').firstChild; getSelection().collapse(at, 1); });
  await lab.key('Enter');
  await lab.type('new');
  assert.equal(await lab.text(), changed('1. a\n', '1. a\n1. new\n', deep));
}, simple(deep, '<ul data-at="0-5"><li>one<ul><li>in one, and more<ul><li>deepest</li></ul></li></ul></li><li>two</li></ul>\n<ol data-at="6-9"><li>a</li><li>b</li><li>c</li></ol>\n<div class="table" data-at="10-14"><table><thead><tr><th style="text-align:left">a</th><th style="text-align:center">b</th></tr></thead><tbody><tr><td>cup</td><td>1</td></tr><tr><td>pot</td><td>2</td></tr></tbody></table></div>\n'));

const loose = ['---', 'title: Plan', 'date: May', '---', '', '- a', '', '- b', '', '2. x', '3. y', '7. z', '', '> one', '> two  ', '> three', ''].join('\n');
test('Lines keep their ends, and numbers and gaps stay', async (lab) => {
  const type = async (words, text, from, to) => { await lab.mark(words, 'after'); await lab.type(text); assert.equal(await lab.text(), changed(from, to, loose)); await lab.key('ControlOrMeta+z'); assert.equal(await lab.text(), loose); };
  await type('Plan', ' B', 'Plan', 'Plan B');
  await type('May', ' 4', 'May', 'May 4');
  await type('one', '!', '> one', '> one!');
  await type('three', '!', '> three', '> three!');
  await type('z', '!', '7. z', '7. z!');
  await lab.js(() => getSelection().collapse(document.querySelector('ol li').firstChild, 1));
  await lab.key('Enter');
  await lab.type('new');
  assert.equal(await lab.text(), changed('3. y\n7. z', '3. new\n4. y\n5. z', loose));
  await lab.key('ControlOrMeta+z', 'ControlOrMeta+z');
  await lab.js(() => getSelection().collapse(document.querySelector('ul li:last-child').firstChild, 1));
  await lab.key('Enter');
  await lab.type('c');
  assert.equal(await lab.text(), changed('- b\n', '- b\n\n- c\n', loose));
}, simple(loose, '<hr data-at="0-1">\n<p data-at="1-3">title: Plan date: May</p>\n<hr data-at="3-4">\n<ul data-at="5-12"><li>a</li><li>b</li></ul><ol start="2"><li>x</li><li>y</li><li>z</li></ol>\n<blockquote data-at="13-16">one two<br>three</blockquote>\n'));

test('The caret stays with its words when an agent adds or takes out some', async (lab) => {
  const place = () => lab.js(() => [getSelection().anchorNode.data, getSelection().anchorOffset]);
  const load = (from, to, fromHTML, toHTML) => lab.js(([design, html]) => aereCanvas.load({ design, html }), [changed(from, to), changed(fromHTML, toHTML, html)]);
  await lab.mark('open at 8', 'after');
  await load('## What', 'New.\n\nMore.\n\n## What', '<h2', '<p>New.</p>\n<p>More.</p>\n<h2');
  assert.deepEqual(await place(), ['open at 8', 9]);
  await load('* On the day', '* Before\n* On the day', '<li>On the day', '<li>Before</li><li>On the day');
  assert.deepEqual(await place(), ['open at 8', 9]);
  await load('open at 8', 'we open at 8', 'open at 8', 'we open at 8');
  assert.deepEqual(await place(), ['we open at 8', 12]);
  await load('# Winter sale plan\n\n', '', html.slice(0, html.indexOf('<p')), '');
  assert.deepEqual(await place(), ['open at 8', 9]);
});

test('The next version on a page of its own: the caret is where it was', async (lab) => {
  await lab.mark('open at 8', null);
  const view = await lab.js(() => JSON.parse(JSON.stringify(aereCanvas.view())));
  await lab.page.goto('about:blank');
  await lab.page.setContent(pageOf(changed('## What', 'New.\n\n## What'), changed('<h2', '<p>New.</p>\n<h2', html)));
  await lab.js((view) => aereCanvas.load({ canEdit: true, view, isTheirs: true }), view);
  assert.equal(await lab.js(() => getSelection().toString()), 'open at 8');
  await lab.type('shut');
  assert.ok((await lab.js(() => document.querySelector('main').textContent)).includes('shut'));
});

test('A title named as Aere’s own part is only a title', async (lab) => {
  await lab.mark('Aere state', 'after');
  await lab.type('!');
  assert.equal(await lab.text(), '# Aere state!');
}, simple('# Aere state', '<h1 data-at="0-1" id="aere-state">Aere state</h1>\n'));

test('What an agent writes arrives, around the caret', async (lab) => {
  await lab.mark('After', 'after');
  const [kept, isShown, at] = await lab.js(([design, html]) => {
    const figure = document.querySelector('figure');
    figure.querySelector('.drawing').innerHTML = '<svg></svg>';
    const isShown = aereCanvas.load({ design, html });
    return [document.querySelector('figure') === figure, isShown, [getSelection().anchorNode.data, getSelection().anchorOffset]];
  }, [doc.replace('# Winter sale plan', '# Spring sale plan'), html.replace('Winter sale plan', 'Spring sale plan')]);
  assert.deepEqual([kept, isShown, at], [true, true, ['After', 5]]);
  await lab.type('!');
  assert.equal(await lab.text(), changed('* After', '* After!').replace('Winter', 'Spring'));
  // Not while they type.
  assert.equal(await lab.js(([design, html]) => aereCanvas.load({ design, html }), [doc, html]), false);
  await lab.page.waitForFunction(() => sent.some((item) => item.free), null, { timeout: 4000 });
  assert.equal(await lab.js(([design, html]) => aereCanvas.load({ design, html }), [doc, html]), true);
});

test('A file with other line ends keeps them', async (lab) => {
  await lab.mark('two', 'after');
  await lab.type('!');
  assert.equal(await lab.text(), '# One\r\n\r\ntwo!\r\n\r\n- a\r\n- b');
  await lab.mark('b', 'after');
  await lab.type('c');
  await lab.key('Enter');
  await lab.type('d');
  assert.equal(await lab.text(), '# One\r\n\r\ntwo!\r\n\r\n- a\r\n- bc\r\n- d');
}, simple('# One\r\n\r\ntwo\r\n\r\n- a\r\n- b', '<h1 data-at="0-1" id="one">One</h1>\n<p data-at="2-3">two</p>\n<ul data-at="4-6"><li>a</li><li>b</li></ul>\n'));

test('An older version is only read', async (lab) => {
  await lab.js(() => aereCanvas.load({ canEdit: false }));
  await lab.mark('online');
  await lab.type('x');
  assert.deepEqual([await lab.text(), await lab.bar(), await lab.js(() => document.querySelector('main input').disabled)], [null, [], true]);
});

test('On a phone the bar stands above the keyboard', async (lab) => {
  await lab.mark('online');
  const box = await lab.page.locator('.quick').boundingBox();
  assert.ok(box.y + box.height > 700 && box.x >= 0 && box.x + box.width <= 393, JSON.stringify(box));
  await lab.shot('doc-phone');
  await lab.press('ask');
  await lab.shot('doc-phone-ask');
  assert.deepEqual([await lab.bar(), (await lab.told('ask')).length], [['ask.text', 'ask.send'], 0]);
  await lab.page.locator('[data-id="ask.text"]').fill(' Say it shorter ');
  await lab.key('Enter');
  assert.deepEqual(await lab.told('ask'), [{ name: '“online”', kind: 'words', words: 'online', file: 'doc.md', text: 'Say it shorter' }]);
  await lab.press('ask');
  await lab.press('ask.send');
  assert.equal((await lab.told('ask')).length, 1);
}, { isPhone: true });

// MARK: Random words

const fuzz = take('--fuzz');
const normal = (page) => page.evaluate(() => window.normal(document.querySelector('main')));
const addNormal = (page) => page.addScriptTag({ content: `window.normal = (main) => [...main.children].flatMap((el) => { const leaf = (el) => { const runs = []; const read = (node, marks) => { if (node.nodeType === 3) { const last = runs.at(-1), key = [...marks].sort().join(); if (last?.[1] === key) last[0] += node.data; else if (node.data) runs.push([node.data, key]); return; } if (node.localName === 'br') return read(document.createTextNode('\\n'), marks); if (['ul', 'ol', 'input'].includes(node.localName)) return; const name = { b: 'strong', i: 'em', s: 'del' }[node.localName] ?? node.localName, next = new Set(marks); if (['strong', 'em', 'del', 'code'].includes(name)) next.add(name); if (name === 'a') next.add('a ' + node.getAttribute('href')); for (const child of node.childNodes) read(child, next); }; for (const node of el.childNodes) read(node, new Set()); return runs; }; const list = (el, depth) => [...el.children].flatMap((item) => [[el.localName + depth, leaf(item)], ...[...item.children].filter((one) => /^[uo]l$/.test(one.localName)).flatMap((one) => list(one, depth + 1))]); return /^[uo]l$/.test(el.localName) ? list(el, 0) : el.querySelector('table') ? [...el.querySelectorAll('td, th')].map((cell) => ['cell', leaf(cell)]) : [[el.localName, leaf(el)]]; });` });

const browser = await playwright[engine].launch();
if (fuzz === 'check' || fuzz === 'make') {
  const [folder, many = 300] = args, page = await browser.newPage();
  let bad = 0, all = 0, plain = 0;
  if (fuzz === 'make') {
    fs.mkdirSync(folder, { recursive: true });
    await page.setContent(pageOf('', ''));
    await addNormal(page);
    for (let i = 0; i < Number(many); i++) {
      const made = await page.evaluate((seed) => {
        let s = seed * 7919 + 13; const next = (n) => { s = (Math.imul(s, 1103515245) + 12345) >>> 0; return (s >>> 8) % n; }, pick = (list) => list[next(list.length)];
        const bits = ['a', 'word', ' ', ' ', 'two words', '*', '_', '**', '`', '~', '~~', '[', ']', '(', ')', '](', '!', '<', '>', '#', '-', '1.', '\\', '|', '+', '.', 'snake_case', 'https://x.test/a_b', '[x] ', '=', '&amp;', 'é', '```', '---', '> '];
        const words = (n, depth, spaced = true) => { const out = document.createDocumentFragment(); for (let i = 0; i <= next(n); i++) { const kind = depth ? next(9) : 0; if (kind < 5) out.append(pick(bits)); else { const el = document.createElement(['strong', 'em', 'del', 'code'][kind - 5] ?? 'em'); if (el.localName === 'code') el.append('c' + pick(bits) + pick(bits) + 'c'); else { el.append('m', words(3, depth - 1), 'm'); } out.append(el); if (spaced) out.append(' '); } } return out; };
        const main = document.querySelector('main');
        main.replaceChildren();
        const list = (depth) => { const el = document.createElement(pick(['ul', 'ol'])); for (let i = 0; i <= next(3); i++) { const li = document.createElement('li'); li.append('i', words(4, 2)); if (depth < 2 && !next(3)) li.append(list(depth + 1)); el.append(li); } return el; };
        for (let i = 0; i <= next(4); i++) {
          const kind = pick(['p', 'p', 'p', 'h2', 'blockquote', 'list', 'table']);
          if (kind === 'list') { if (!/^[uo]l$/.test(main.lastElementChild?.localName)) main.append(list(0)); continue; }
          if (kind === 'table') { const div = document.createElement('div'); div.innerHTML = '<table><tr><th></th><th></th></tr><tr><td></td><td></td></tr></table>'; for (const cell of div.querySelectorAll('th, td')) cell.append(words(4, 2)); main.append(div); continue; }
          const el = document.createElement(kind); el.append(words(8, 2)); if (kind === 'p' && !next(3)) el.append(document.createElement('br'), 'z', words(3, 1)); if (kind === 'p' || el.textContent.trim()) { if (!el.textContent.trim()) el.append('x'); main.append(el); }
        }
        const text = [...main.children].map((el) => DocText.block(el).join('\n')).join('\n\n');
        return { text, was: window.normal(main) };
      }, i + 1);
      fs.writeFileSync(path.join(folder, `${i}.md`), made.text);
      fs.writeFileSync(path.join(folder, `${i}.json`), JSON.stringify(made.was));
    }
  } else for (const name of fs.readdirSync(folder).filter((name) => name.endsWith('.md'))) {
    all++;
    const base = path.join(folder, name.slice(0, -3));
    await page.setContent(`<main>${fs.readFileSync(base + '.html', 'utf8')}</main>`);
    await addNormal(page);
    // (Whether a space is bold can't be seen, and an address that became a link is what was meant.)
    const tidy = (list, isBare) => JSON.stringify(list.map(([kind, runs]) => {
      const letters = runs.flatMap(([text, marks]) => [...text].map((letter) => [letter, /\s/.test(letter) ? '' : marks.split(',').filter((mark) => mark && !mark.startsWith('a http')).join()]));
      const out = [];
      for (const [letter, marks] of letters) if (/\s/.test(letter)) out.push(letter); else out.push(isBare ? letter : `${letter}${marks && `‹${marks}›`}`);
      return [kind, out.join('').replace(/ *\n */g, '\n').trim()];
    }).filter(([, text]) => text));
    const [was, now] = [JSON.parse(fs.readFileSync(base + '.json', 'utf8')), await normal(page)];
    if (tidy(was) === tidy(now)) continue;
    if (tidy(was, true) === tidy(now, true)) { plain++; if (args[1]) console.log(`${name} lost marks\n${fs.readFileSync(base + '.md', 'utf8')}\n`); continue; }
    if (bad++ < 6) console.log(`${name}\n${fs.readFileSync(base + '.md', 'utf8')}\n  was ${tidy(was, true)}\n  now ${tidy(now, true)}\n`);
  }
  await browser.close();
  console.log(fuzz === 'make' ? 'made' : `${bad} of ${all} read differently, ${plain} lost a mark`);
  process.exit(bad ? 1 : 0);
}

// MARK: Running them

let failed = 0;
if (shotsAt) fs.mkdirSync(shotsAt, { recursive: true });
const wanted = args.length ? tests.filter((item) => args.some((part) => item.name.includes(part))) : tests;
for (const { name, body, options } of wanted) {
  const context = await browser.newContext({ viewport: options.isPhone ? { width: 393, height: 740 } : { width: 1000, height: 900 }, hasTouch: !!options.isPhone, deviceScaleFactor: shotsAt ? 2 : 1 });
  const page = await context.newPage(), problems = [], lab = new Lab(page);
  page.on('pageerror', (error) => problems.push(error.stack));
  await page.setContent(pageOf(options.design ?? doc, options.html ?? html));
  await lab.js((isPhone) => aereCanvas.load({ canEdit: true, isPhone }), !!options.isPhone);
  try { await body(lab); assert.deepEqual(problems, []); console.log(`ok    ${name}`); }
  catch (error) { failed++; console.log(`FAIL  ${name}\n${String(error.stack ?? error).split('\n').slice(0, 40).join('\n')}${problems.length ? '\n' + problems[0] : ''}`); }
  await context.close();
}
await browser.close();
console.log(failed ? `${failed} of ${wanted.length} failed` : `${wanted.length} passed`);
process.exit(failed ? 1 : 0);
