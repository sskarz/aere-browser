//
//  slide-words.js
//  The words on a slide, for a PowerPoint file (`SlidesFile`): what each block says, where and how, and they no longer show on the page, so that
//  its picture is all the rest. Words a text box can't show as they are (turned, faded, filled with a picture, covered) stay in the picture.
//  Says JSON.
//
(() => {
  const view = document.defaultView, style = (el) => view.getComputedStyle(el), wide = view.innerWidth, tall = view.innerHeight;
  const isInline = (el) => /^(?:inline|contents|ruby)$/.test(style(el).display);
  const probe = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
  const rgba = (colour) => {
    const m = colour.match(/^rgba?\(([\d.]+), ([\d.]+), ([\d.]+)(?:, ([\d.]+))?\)$/);
    if (m) return [m[1], m[2], m[3], m[4] ?? 1].map(Number);
    probe.clearRect(0, 0, 1, 1); probe.fillStyle = colour; probe.fillRect(0, 0, 1, 1);
    const [r, g, b, a] = probe.getImageData(0, 0, 1, 1).data;
    return [r, g, b, a / 255];
  };
  /// Whether all around `el` is plain: neither turned, faded, nor written from top to bottom.
  const plain = new Map();
  const isPlain = (el) => {
    if (!el || el === document.documentElement) return true;
    if (plain.has(el)) return plain.get(el);
    const s = style(el), matrix = s.transform === 'none' ? null : new DOMMatrixReadOnly(s.transform);
    const is = !(matrix && (!matrix.is2D || Math.abs(matrix.b) > 0.001 || Math.abs(matrix.c) > 0.001 || Math.abs(matrix.a - 1) > 0.01 || Math.abs(matrix.d - 1) > 0.01))
      && (s.rotate === 'none' || !s.rotate || /^0(?:deg)?$/.test(s.rotate)) && (s.scale === 'none' || !s.scale || s.scale === '1') && Number(s.opacity) > 0.99
      && s.filter === 'none' && s.mixBlendMode === 'normal' && s.writingMode === 'horizontal-tb' && s.clipPath === 'none' && isPlain(el.parentElement);
    plain.set(el, is);
    return is;
  };

  const blocks = new Map();
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, {
    acceptNode: (node) => node.nodeType === 3 ? NodeFilter.FILTER_ACCEPT : /^(?:script|style|noscript|svg|select|textarea|input|template|canvas|video|audio|object)$/i.test(node.localName) || style(node).display === 'none' ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT,
  });
  for (let node = walk.nextNode(); node; node = walk.nextNode()) {
    const isBreak = node.nodeType === 1 && node.localName === 'br';
    if (node.nodeType === 1 && !isBreak) continue;
    let block = node.parentElement;
    while (block !== document.body && isInline(block)) block = block.parentElement;
    // (Words between two blocks of the same parent are blocks of their own.)
    const list = blocks.get(block) ?? blocks.set(block, [[]]).get(block);
    const last = list.at(-1).at(-1);
    if (last) {
      const between = document.createRange();
      between.setStartAfter(last); between.setEndBefore(node);
      const inside = between.cloneContents().querySelector('*') && [...block.querySelectorAll('*')].some((el) => between.intersectsNode(el) && !el.contains(node) && !el.contains(last) && !isInline(el) && el.localName !== 'br');
      if (inside || /flex|grid/.test(style(block).display)) list.push([]);
    }
    list.at(-1).push(node);
  }

  const found = [], gone = [];
  // (In the order they are read in.)
  const all = [...blocks].flatMap(([block, parts]) => parts.map((nodes) => [block, nodes])).sort(([, a], [, b]) => a[0].compareDocumentPosition(b[0]) & 4 ? -1 : 1);
  for (const [block, nodes] of all) {
    // (More than that stays in the picture.)
    if (found.length === 400) break;
    const s = style(block), rects = [], runs = [], keeps = /^(?:pre|break-spaces)/.test(s.whiteSpace);
    let isGood = isPlain(block);
    for (const node of nodes) {
      const el = node.parentElement, look = style(el);
      if (node.nodeType === 1) { if (runs.length) runs.push({ ...(runs.at(-1)), text: '\n' }); continue; }
      const range = document.createRange();
      range.selectNodeContents(node);
      const own = [...range.getClientRects()].filter((r) => r.width > 0 && r.height > 0);
      if (!own.length || look.visibility !== 'visible') continue;
      const fill = look.webkitTextFillColor || look.color, colour = rgba(fill);
      if (!isPlain(el) || colour[3] < 0.05 || /text/.test(look.webkitBackgroundClip || look.backgroundClip || '') || parseFloat(look.webkitTextStrokeWidth) > 0) { isGood = false; break; }
      let text = node.data;
      if (!keeps) { text = text.replace(/[ \t\r\n\f]+/g, ' '); if (!runs.length || /[ \n]$/.test(runs.at(-1).text)) text = text.replace(/^ /, ''); }
      if (!text) continue;
      const how = look.textTransform;
      if (how === 'uppercase') text = text.toLocaleUpperCase(); else if (how === 'lowercase') text = text.toLocaleLowerCase(); else if (how === 'capitalize') text = text.replace(/(^|[^\p{L}\p{N}'’])(\p{L})/gu, (_, a, b) => a + b.toLocaleUpperCase());
      rects.push(...own);
      const run = { text, font: look.fontFamily, size: parseFloat(look.fontSize), isBold: Number(look.fontWeight) >= 600, isItalic: look.fontStyle !== 'normal', isUnderlined: /underline/.test(look.textDecorationLine) || (el !== block && /underline/.test(s.textDecorationLine)), colour, spacing: parseFloat(look.letterSpacing) || 0 };
      for (const [k, line] of (keeps ? text.split('\n') : [text]).entries()) { if (k) runs.push({ ...run, text: '\n' }); if (line) runs.push({ ...run, text: line }); }
    }
    while (runs.length && (runs.at(-1).text === '\n' || !runs.at(-1).text.trim())) runs.pop();
    if (runs.length && !keeps) runs.at(-1).text = runs.at(-1).text.trimEnd();
    if (!isGood || !runs.length || !rects.length) continue;

    const left = Math.min(...rects.map((r) => r.left)), right = Math.max(...rects.map((r) => r.right)), top = Math.min(...rects.map((r) => r.top)), bottom = Math.max(...rects.map((r) => r.bottom));
    if (right < 0 || bottom < 0 || left > wide || top > tall) continue;
    // Covered by something else: it stays as it is.
    const first = rects[0], [px, py] = [first.left + first.width / 2, first.top + first.height / 2];
    if (px >= 0 && py >= 0 && px < wide && py < tall && s.pointerEvents !== 'none') { const on = document.elementFromPoint(px, py); if (on && on !== block && !block.contains(on) && !on.contains(block)) continue; }

    const lines = [];
    for (const r of rects) { const mid = r.top + r.height / 2, line = lines.find((item) => Math.abs(item.mid - mid) < Math.min(item.height, r.height) / 2); if (line) line.height = Math.max(line.height, r.height); else lines.push({ mid, height: r.height }); }
    lines.sort((a, b) => a.mid - b.mid);
    const size = Math.max(...runs.map((run) => run.size)), set = parseFloat(s.lineHeight);
    const lineHeight = Number.isFinite(set) && set > 0 ? set : lines.length > 1 ? (lines.at(-1).mid - lines[0].mid) / (lines.length - 1) : Math.max(size * 1.2, lines[0].height);
    const b = block.getBoundingClientRect(), number = (name) => parseFloat(s[name]) || 0, isBlock = /^(?:block|list-item|flow-root|table-cell|inline-block)$/.test(s.display);
    const align = { center: 'center', '-webkit-center': 'center', right: 'right', end: 'right', '-webkit-right': 'right', justify: 'justify' }[s.textAlign] ?? 'left';
    let [x, width] = [left, right - left];
    if (isBlock) { const from = b.left + number('borderLeftWidth') + number('paddingLeft'), to = b.right - number('borderRightWidth') - number('paddingRight'); if (to - from >= width - 1) [x, width] = [from, to - from]; }
    found.push({ x, y: lines[0].mid - lineHeight / 2, width, height: lineHeight * lines.length, align, lineHeight, isLine: lines.length === 1 || (lines.length === runs.filter((run) => run.text === '\n').length + 1), runs });
    gone.push(...nodes.filter((node) => node.nodeType === 3));
  }
  // (An element nobody's style speaks of, so nothing else moves. Its words are filled with nothing: borders and bullets keep the colour.)
  for (const node of gone) {
    const cover = document.createElement('aere-words');
    cover.setAttribute('style', '-webkit-text-fill-color: transparent !important; text-shadow: none !important; text-decoration: none !important');
    node.before(cover);
    cover.append(node);
    for (let el = cover.parentElement; el && isInline(el); el = el.parentElement) el.style.setProperty('text-decoration-color', 'transparent', 'important');
  }
  return JSON.stringify(found);
})()
