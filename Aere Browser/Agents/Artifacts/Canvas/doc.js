//
//  doc.js
//  A doc as a page the person types in. Aere writes the page from the doc's Markdown (`ArtifactDocHTML`, where each block says which lines it
//  is from); what they change becomes Markdown again, and every block they didn't touch stays as it was written.
//
//  It talks with the app as the canvas does (`send({ … })`, `aereCanvas.…`: docs/features/designs.md) and does nothing until the app says
//  that the doc may be changed.
//

// MARK: Markdown

const DocText = (() => {
  const isWord = (character) => /[\p{L}\p{N}]/u.test(character ?? '');
  const address = /https?:\/\/[^\s<>"'`]*[^\s<>"'`.,;:!?)\]*_]/g;
  const isBare = (text) => { address.lastIndex = 0; const found = address.exec(text); return !!found && found[0] === text; };

  // MARK: Words

  /// The words of a block, each run with the marks on it.
  const runsOf = (nodes, keepsSpaces) => {
    const runs = [];
    const add = (run) => { const last = runs.at(-1); if (run.text !== undefined && last?.text !== undefined && ['b', 'i', 's', 'code', 'link'].every((key) => last[key] === run[key])) last.text += run.text; else runs.push(run); };
    const read = (node, marks) => {
      if (node.nodeType === 3) {
        const text = node.data.replace(/\u200b/g, '').replace(/[\n\t\r]/g, ' ').replace(keepsSpaces ? /\u00a0(?=[ \u00a0]|$)|(?<=[ \u00a0]|^)\u00a0/g : /\u00a0/g, ' ');
        if (text) add({ ...marks, text });
        return;
      }
      if (node.nodeType !== 1) return;
      const tag = node.localName;
      if (tag === 'br') return add({ ...marks, text: '\n' });
      if (tag === 'img') return runs.push({ ...marks, image: node });
      if (['input', 'ul', 'ol', 'script', 'style'].includes(tag)) return;
      const next = { ...marks };
      if (tag === 'b' || tag === 'strong') next.b = true;
      if (tag === 'i' || tag === 'em') next.i = true;
      if (tag === 's' || tag === 'del' || tag === 'strike') next.s = true;
      if (tag === 'code') next.code = true;
      if ((tag === 'a' && node.getAttribute('href')) || node.dataset.md) next.link = node;
      const isBlock = /^(p|div|h[1-6]|li|blockquote)$/.test(tag);
      if (isBlock && runs.length) add({ ...marks, text: '\n' });
      for (const child of node.childNodes) read(child, next);
    };
    for (const node of nodes) read(node, {});
    const last = runs.at(-1);
    if (last?.text?.endsWith('\n')) { last.text = last.text.slice(0, -1); if (!last.text) runs.pop(); }  // (what holds an empty line open)
    return runs;
  };

  const special = new Set('\\`*_{}[]()#+-.!~|<>');
  /// Text that Markdown reads as nothing but itself. `before`: what stands in front of it. `isLast`: nothing follows.
  const escaped = (text, { before, isLast, isLabel, hasLinks }) => {
    let out = '', at = 0;
    const plain = (piece, from) => {
      for (let i = 0; i < piece.length; i++) {
        const c = piece[i], p = out ? out.at(-1) : before.at(-1), n = text[from + i + 1] ?? (isLast ? '' : null);
        const opens = n === null || (n !== '' && !/\s/.test(n));
        const needs = c === '\\' ? n === null || n === '' || n === '\n' || special.has(n) || text.startsWith('http', from + i + 1)
          : c === '`' ? true
          : c === '*' ? opens
          : c === '_' ? n === null || (opens && !isWord(p))
          : c === '~' ? n === '~' || p === '~' || n === null
          : c === '[' ? isLabel || hasLinks
          : c === ']' ? isLabel
          : c === '!' ? n === null
          : c === '<' ? n === null || text.startsWith('http', from + i + 1)
          : false;
        out += needs ? '\\' + c : c;
      }
    };
    if (!isLabel) for (const found of text.matchAll(address)) {
      plain(text.slice(at, found.index), at);
      at = found.index + found[0].length;
      // (An address goes on to the next space: what isn't its own stands behind a bracket.)
      const after = text.slice(at);
      out += /^[.,;:!?)]*\s/.test(after) || (isLast && /^[.,;:!?)]*$/.test(after)) ? found[0] : `<${found[0]}>`;
    }
    plain(text.slice(at), at);
    return out;
  };

  const levels = ['link', 'b', 'i', 's', 'code'];
  const plainOf = (runs) => runs.map((run) => run.text ?? '').join('');
  const written = (runs, options, level = 0, before = '') => {
    let out = '';
    for (let i = 0; i < runs.length;) {
      let end = i + 1;
      const key = levels[level], value = key ? runs[i][key] : undefined;
      if (key) while (end < runs.length && runs[end][key] === value) end++;
      const group = runs.slice(i, end), rest = runs.slice(end), scope = { ...options, isLast: options.isLast && !rest.length };
      i = end;
      const so = before + out;
      if (!key) {
        const [run] = group;
        out += run.image ? `![${run.image.alt}]` + (run.image.dataset.md?.slice(1) ?? `(${run.image.getAttribute('src')})`) : escaped(run.text, { ...scope, before: so });
        continue;
      }
      if (!value) { out += written(group, scope, level + 1, so); continue; }
      if (key === 'code') {
        const text = plainOf(group).replace(/\n/g, ' ');
        if (!text) continue;
        const ticks = '`'.repeat(Math.max(0, ...[...text.matchAll(/`+/g)].map((found) => found[0].length)) + 1);
        out += ticks + (text.startsWith('`') ? ' ' : '') + text + (text.endsWith('`') ? ' ' : '') + ticks;
        continue;
      }
      if (key === 'link') {
        const { dataset: { md }, attributes: { href } } = value, words = plainOf(group), next = plainOf(rest);
        if (md?.startsWith('!')) { out += `![${words === href?.value ? '' : words}]${md.slice(1)}`; continue; }
        if (!md && words === href.value && isBare(words) && !options.isLabel) { out += (/^[.,;:!?)]*\s/.test(next) || (options.isLast && /^[.,;:!?)]*$/.test(next))) && !so.endsWith('<') ? words : `<${words}>`; continue; }
        const [lead, inner, trail] = trimmed(group);
        if (!inner.length) { out += lead + trail; continue; }
        out += lead + `[${written(inner, { ...options, isLast: true, isLabel: true }, level + 1)}]${md ?? `(${href.value.replace(/[\s()<>]/g, (c) => encodeURIComponent(c).replace('(', '%28').replace(')', '%29'))})`}` + trail;
        continue;
      }
      const [lead, inner, trail] = trimmed(group);
      const words = written(inner, { ...options, isLast: true, isIn: options.isIn + key }, level + 1);
      const mark = !words ? undefined : (key === 'b' ? ['**', '__'] : key === 's' ? ['~~'] : options.isIn.includes('b') ? ['_', '*'] : ['*', '_'])
        .find((mark) => (words + mark).indexOf(mark) === words.length && !(mark[0] === '_' && isWord((so + lead).at(-1))));
      // (No mark fits around these words: they stay, plain.)
      out += mark ? lead + mark + words + mark + trail : written(group, scope, level + 1, so);
    }
    return out;
  };
  /// The spaces around the words don't belong into the marks.
  const trimmed = (group) => {
    const inner = group.map((run) => ({ ...run }));
    let lead = '', trail = '';
    while (inner[0]?.text !== undefined) { const found = inner[0].text.match(/^\s*/)[0]; lead += found; inner[0].text = inner[0].text.slice(found.length); if (inner[0].text) break; inner.shift(); }
    while (inner.at(-1)?.text !== undefined) { const last = inner.at(-1), found = last.text.match(/\s*$/)[0]; trail = found + trail; last.text = last.text.slice(0, last.text.length - found.length); if (last.text) break; inner.pop(); }
    return [lead, inner, trail];
  };
  const inline = (nodes, keepsSpaces) => { const runs = runsOf(nodes, keepsSpaces); return written(runs, { isLast: true, isLabel: false, hasLinks: plainOf(runs).includes(']('), isIn: '' }).split('\n').map((line) => line.trim()); };

  /// A line of words that would begin something else.
  const line = (text) => /^(#{1,6}(\s|$)|[-+*](\s|$)|>)/.test(text) ? '\\' + text : /^[|: -]*-[|: -]*$/.test(text) ? text.replace('-', '\\-') : text.replace(/^(\p{N}{1,9})([.)])(?=\s|$)/u, '$1\\$2');

  // MARK: Blocks

  const isList = (el) => el?.localName === 'ul' || el?.localName === 'ol';
  const itemMark = /^(\s*)([-*+]|(\p{N}{1,9})[.)]) /u;
  /// The items of a list and of the lists in it, in the order of their lines.
  const itemsOf = (list, keepsSpaces, depth = 0) => [...list.children].flatMap((item) => {
    if (isList(item)) return itemsOf(item, keepsSpaces, depth + 1);
    const box = [...item.children].find((el) => el.localName === 'input'), words = inline(item.childNodes, keepsSpaces).join(' ').trim(), isOrdered = list.localName === 'ol';
    const text = (box ? (box.checked ? '[x] ' : '[ ] ') : '') + (/^\[[ xX]\]( |$)/.test(words) ? '\\' + words : line(words));
    return [{ list, depth, isOrdered, text, key: `${depth} ${isOrdered} ${text}` }, ...[...item.children].filter(isList).flatMap((nested) => itemsOf(nested, keepsSpaces, depth + 1))];
  });
  const rowsOf = (table, keepsSpaces) => [...table.rows].map((row) => { const cells = [...row.cells].filter((el) => !el.hasAttribute('colspan') || el.textContent.trim()); const text = `| ${cells.map((el) => inline(el.childNodes, keepsSpaces).join(' ').trim().replace(/\|/g, '\\|')).join(' | ')} |`; return { cells, text, key: text }; });
  const tableIn = (el) => el.localName === 'table' ? el : el.localName === 'div' ? el.querySelector(':scope > table') : null;
  const keeps = (was) => was.some((text) => text.includes('\u00a0'));

  /// Which lines (`was`) each item or row is from, for those that stay as they are; null: that can't be told.
  const partsOf = (el, was) => {
    const table = tableIn(el);
    if (table) { const rows = rowsOf(table, keeps(was)); return rows.length === was.length - 1 ? rows.map(({ key }, i) => ({ key, lines: [was[i && i + 1]] })) : null; }
    if (!isList(el)) return null;
    const items = itemsOf(el, keeps(was)), starts = was.flatMap((text, i) => itemMark.test(text) ? [i] : []), last = new Map();
    if (items.length !== starts.length) return null;
    let gap = [];
    return items.map(({ key, text, list, depth }, i) => {
      const lines = was.slice(starts[i], starts[i + 1]), before = gap, [, indent, mark, number] = lines[0].match(itemMark);
      gap = [];
      while (lines.length > 1 && !lines.at(-1).trim()) gap.push(lines.pop());
      const part = { key, text, lines, gap: before, depth, indent, mark, number: number && Number(number), after: last.get(list) };
      last.set(list, i);
      return part;
    });
  };
  /// Of each new one the old one that says the same, in one order.
  const paired = (now, old) => {
    const out = now.map(() => null), is = (a, b) => now[a].key === old[b].key;
    let from = 0, [a, b] = [now.length, old.length];
    while (from < a && from < b && is(from, from)) out[from] = from++;
    while (a > from && b > from && is(a - 1, b - 1)) out[--a] = --b;
    const [w, h] = [a - from, b - from];
    if (!w || !h || w * h > 4e6) return out;
    const best = Array.from({ length: w + 1 }, () => new Uint32Array(h + 1));
    for (let i = w - 1; i >= 0; i--) for (let k = h - 1; k >= 0; k--) best[i][k] = is(from + i, from + k) ? best[i + 1][k + 1] + 1 : Math.max(best[i + 1][k], best[i][k + 1]);
    for (let i = 0, k = 0; i < w && k < h;) if (is(from + i, from + k)) { out[from + i] = from + k; i++; k++; } else if (best[i + 1][k] >= best[i][k + 1]) i++; else k++;
    return out;
  };

  /// The same, and where as many stand between two of them as before, one for one: those were changed.
  const placed = (pairs, count) => {
    const out = [...pairs];
    for (let i = 0, from = 0; i < out.length;) {
      if (pairs[i] !== null) { from = pairs[i++] + 1; continue; }
      let end = i;
      while (end < out.length && pairs[end] === null) end++;
      if ((pairs[end] ?? count) - from === end - i) for (let k = i; k < end; k++) out[k] = from + k - i;
      i = end;
    }
    return out;
  };

  /// Lines of words end where they did (`was`, which read `first`) as long as the word before or behind it is still the same. A quote's code
  /// keeps its fences, too.
  const broken = (now, was, first, isQuote = false) => {
    const parts = was.map((text) => text.match(isQuote ? /^(\s*(?:>\s?)?\s*)(.*?)(\s*)$/s : /^(\s*)(.*?)(\s*)$/s)), usual = isQuote ? '> ' : '', split = (text) => text.match(/\S+/g) ?? [];
    const read = (lines) => lines.map((text) => text.slice(isQuote ? text.match(/^> ?/)?.[0].length ?? 0 : 0)).join('\n');
    const old = parts.flatMap(([, , body]) => split(body)), said = split(read(first)), text = read(now), words = [...text.matchAll(/\S+/g)];
    if (old.length !== said.length || !words.length) return now;
    const places = said.map(() => -1);
    paired(words.map(([key]) => ({ key })), said.map((key) => ({ key }))).forEach((was, i) => { if (was !== null) places[was] = i; });
    // Before which word of now a line begins, and what stands before each of them (more than one: empty ones).
    const begins = new Map(), signs = new Map(), to = (i) => places[i];
    let count = 0, leads = [];
    parts.forEach(([, lead, body], i) => {
      leads.push(lead);
      if (!body) return;
      // (Not before a word that is a sign there: `- `, `# `, `1. `.)
      const found = count ? to(count) : 0, next = found > 0 && /^([-+*]|#{1,6}|\p{N}+[.)])$|^>/u.test(words[found][0]) ? -1 : found, after = count ? to(count - 1) + 1 : 0, at = next >= 0 ? next : words[after] && !/^([-+*]$|[#>|`~]|\p{N}+[.)]$)/u.test(words[after][0]) ? after : 0, isSpaced = i > 0 && parts[i - 1][3].length > 1;
      if (at > 0 || !count) begins.set(at, { leads, isSpaced });
      count += split(body).length;
      leads = [];
    });
    const fences = isQuote ? old.flatMap((word, i) => /^(`{3,}|~{3,})\S*$/.test(word) ? [[to(i), word]] : []) : [];
    if (fences.every(([at]) => at >= 0)) for (const [at, word] of fences) signs.set(at, word);
    const out = [];
    words.forEach((word, i) => {
      const gap = i ? text.slice(words[i - 1].index + words[i - 1][0].length, word.index) : '\n', begin = begins.get(i), piece = signs.get(i) ?? word[0];
      if (!begin && !gap.includes('\n')) { out[out.length - 1] += gap + piece; return; }
      if (begin?.isSpaced && out.at(-1)?.endsWith('\\')) out[out.length - 1] = out.at(-1).slice(0, -1) + '  ';
      const leads = begin?.leads ?? [i ? usual : parts[0][1]];
      out.push(...leads.slice(0, -1).map((lead) => lead.trimEnd()), leads.at(-1) + piece);
    });
    return out;
  };

  /// `like`: the list this one is, or was a part of. What is as it was there keeps its lines; the rest is written the way that one is.
  const listLines = (el, { was, parts }) => {
    const old = parts ?? [], items = itemsOf(el, keeps(was)), pairs = paired(items, old), places = placed(pairs, old.length), out = [], text = was.join('\n');
    const starts = was.filter((text) => itemMark.test(text)).length, isLoose = was.filter((text) => !text.trim()).length >= Math.max(1, starts - 1);
    const bullet = text.match(/^\s*([-*+]) /m)?.[1] ?? '-', after = text.match(/^\s*\p{N}+([.)]) /mu)?.[1] ?? '.', at = (depth) => old.find((part) => part.depth === depth)?.indent;
    const step = at(1)?.startsWith(at(0)) ? at(1).slice(at(0).length) : '', isOneNumber = (depth) => { const numbers = old.filter((part) => part.depth === depth && part.number !== undefined).map((part) => part.number); return numbers.length > 1 && numbers.every((one) => one === numbers[0]); };
    const lists = new Map(), open = [];
    items.forEach((item, i) => {
      const { depth, list, isOrdered } = item, found = old[places[i]], part = found?.depth === depth && (found.number !== undefined) === isOrdered ? found : null, before = lists.get(list), above = depth ? open[depth - 1] : null;
      // How far in: as those beside it, and never less than where the words above it begin.
      const least = above ? above.indent.length + above.mark.length : 0, usual = at(depth) ?? (step && above ? above.indent + step : '');
      const indent = before?.indent ?? (part && (!above || above.part) ? part.indent : usual.length >= least ? usual : above.indent + ' '.repeat(above.mark.length));
      const number = !isOrdered ? null : !before ? Number(list.getAttribute('start') ?? 1) : isOneNumber(depth) ? before.number : part && part.after === before.index && old[part.after].number === before.number ? part.number : before.number + 1;
      const mark = isOrdered ? (part && (part.number === number || Number.isNaN(part.number)) ? part.mark : number + after) + ' ' : `${part?.mark ?? old.find((part) => part.depth === depth && part.number === undefined)?.mark ?? bullet} `;
      if (i) out.push(...(part && places[i - 1] === places[i] - 1 && places[i - 1] !== null ? part.gap : isLoose ? [''] : []));
      if (part && pairs[i] !== null) out.push(indent + mark + part.lines[0].slice(part.indent.length + part.mark.length + 1), ...part.lines.slice(1).map((text) => indent !== part.indent && text.startsWith(part.indent) ? indent + text.slice(part.indent.length) : text));
      else {
        const [top, ...more] = part?.lines.length > 1 ? broken([item.text], [part.lines[0].slice(part.indent.length + part.mark.length + 1), ...part.lines.slice(1)], [part.text]) : [item.text];
        out.push(indent + mark + top, ...more);
      }
      lists.set(list, { indent, number, index: part ? places[i] : null });
      open.length = depth;
      open[depth] = { indent, mark, part };
    });
    return out;
  };

  const textOf = (el) => { let text = ''; for (const node of el.childNodes) text += node.nodeType === 3 ? node.data : node.localName === 'br' ? '\n' : /^(div|p)$/.test(node.localName) ? (text && !text.endsWith('\n') ? '\n' : '') + textOf(node) : textOf(node); return text.replace(/\u200b/g, ''); };

  /// The lines of one block; `was`: the lines it is from, with their `parts` and what it said at `first`; `like`: the same of the list it was a
  /// part of. None: there is nothing in it.
  const block = (el, { was = [], parts = null, first = null } = {}, like = { was, parts }) => {
    const tag = el.localName, keepsSpaces = keeps(was);
    if (tag === 'hr') return was.length === 1 ? was : ['---'];
    if (tag === 'figure') return was.length ? was : ['```mermaid', ...el.querySelector('.source').textContent.split('\n'), '```'];
    if (tag === 'pre') {
      const body = textOf(el).replace(/\n$/, '').split('\n'), opens = was[0]?.trim().match(/^(`{3,}|~{3,})/);
      if (!body.join('').trim()) return [];
      const longest = Math.max(2, ...body.map((text) => text.trim().match(/^(`+|~+)/)?.[0].length ?? 0));
      if (opens && longest < 3) return [was[0], ...body, was.length > 1 && was.at(-1).trim().startsWith(opens[1]) ? was.at(-1) : opens[1]];
      const fence = '`'.repeat(longest + 1);
      return [fence + (opens ? was[0].trim().slice(opens[1].length) : el.dataset.language ?? ''), ...body, fence];
    }
    if (isList(el)) return listLines(el, like);
    const table = tableIn(el);
    if (table) {
      const rows = rowsOf(table, keepsSpaces), pairs = paired(rows, parts ?? []), [head] = rows, count = (text) => text.trim().replace(/^\||\|$/g, '').split('|').length;
      const between = was[1] !== undefined && count(was[1]) === head.cells.length ? was[1] : `| ${head.cells.map((el) => ({ center: ':---:', right: '---:' })[el.style.textAlign] ?? '---').join(' | ')} |`;
      const [top, ...body] = rows.map((row, i) => parts?.[pairs[i]]?.lines[0] ?? row.text);
      return [top, between, ...body];
    }
    // (A backslash at a line's end is a line break; two are one.)
    let lines = inline(el.nodeType === 3 ? [el] : el.childNodes, keepsSpaces).map((text) => text.match(/\\*$/)[0].length % 2 ? text + '\\' : text);
    if (!lines.join('')) return [];
    const heading = tag?.match(/^h([1-6])$/);
    if (heading) return [`${'#'.repeat(heading[1])} ${lines.join(' ').trim().replace(/(^|\s)(#+)$/, '$1\\$2')}`];
    if (tag === 'blockquote') {
      // GitHub's "> [!NOTE]" is shown as its name.
      const alert = was[0]?.match(/^\s*>\s?\[!(\w+)\]\s*$/)?.[1];
      const isAlert = alert && lines[0].toLowerCase() === `**${alert.toLowerCase()}**`;
      if (isAlert) lines = lines.slice(1);
      lines = lines.map((text, i) => (/^\[!/.test(text) ? '\\' : '') + text + (i < lines.length - 1 ? '\\' : ''));
      lines = [...(isAlert ? [was[0]] : []), ...lines.map((text) => `> ${text}`)];
      return first ? broken(lines, was, first, true) : lines;
    }
    lines = lines.map((text, i) => line(text) + (i < lines.length - 1 ? '\\' : ''));
    return first ? broken(lines, was, first, false) : lines;
  };

  return { block, textOf, partsOf };
})();

// MARK: The doc

(() => {
  const main = document.querySelector('main.doc'), first = document.querySelector('script#aere-state');
  if (!main || !first) return;
  const send = (message) => { const post = window.webkit?.messageHandlers?.aereCanvas; if (post) post.postMessage(message); else window.aereCanvasHost?.(JSON.stringify(message)); };
  const make = (tag, className, attributes = {}, ...children) => {
    const el = document.createElement(tag);
    if (className) el.className = className;
    for (const [name, value] of Object.entries(attributes)) { if (name.startsWith('on')) el[name] = value; else if (value !== undefined) el.setAttribute(name, value); }
    el.append(...children.flat().filter((child) => child !== null && child !== undefined));
    return el;
  };
  const state = JSON.parse(first.textContent), file = state.file ?? 'doc.md';
  let source = '', lines = [], isCRLF = false, count = 0, canEdit = false, isPhone = false, below = 0;
  /// Of each block from the file: its lines, its number, and what it says when nothing is changed in it.
  let origins = new WeakMap();
  /// Where the list that a list was a part of is from.
  const kin = new WeakMap();

  // MARK: Reading and writing

  const unmarked = (text) => text.replace(/\r$/, '');
  const adopt = (design, blocks) => {
    source = design;
    lines = design.split('\n');
    isCRLF = design.includes('\r\n');
    origins = new WeakMap();
    let unit = null;
    count = 0;
    for (const el of blocks) {
      const at = el.getAttribute('data-at')?.split('-').map(Number);
      el.removeAttribute('data-at');
      if (at) unit = { number: count++, from: at[0], to: at[1], els: [] };
      if (!unit) continue;
      unit.els.push(el);
      origins.set(el, { unit, tag: el.localName });
    }
    apart(blocks);
    for (const el of blocks) {
      const origin = origins.get(el);
      if (!origin) continue;
      origin.parts = DocText.partsOf(el, wasOf(el));
      if (/^(p|blockquote)$/.test(el.localName)) origin.first = DocText.block(el, fromOf(el));
      origin.was = said(el);
    }
  };
  /// A list that changes from dots to numbers is one in the file and two on the page: each gets its own lines.
  const apart = (blocks) => {
    count = 0;
    for (const unit of new Set(blocks.map((el) => origins.get(el)?.unit).filter(Boolean))) {
      const items = [];
      for (let i = unit.from; i < unit.to && unit.els.length > 1; i++) if (/^\s*([-*+]|\p{N}{1,9}[.)]) /u.test(lines[i])) items.push(i);
      const counts = unit.els.map((el) => el.querySelectorAll('li').length);
      if (unit.els.length < 2 || counts.reduce((a, b) => a + b, 0) !== items.length) { unit.number = count++; continue; }
      let at = 0;
      unit.els.forEach((el, i) => {
        const from = items[at];
        at += counts[i];
        let to = items[at] ?? unit.to;
        while (to > from && !lines[to - 1].trim()) to--;
        origins.get(el).unit = { number: count++, from, to, els: [el] };
      });
    }
  };
  const wasOf = (el) => { const origin = origins.get(el); return origin ? lines.slice(origin.unit.from, origin.unit.to).map(unmarked) : []; };
  const fromOf = (el) => { const origin = origins.get(el); return { was: wasOf(el), parts: origin?.parts, first: origin && origin.tag === el.localName ? origin.first : null }; };
  const linesOf = (el) => DocText.block(el, fromOf(el), kin.get(el));
  const said = (el) => el.localName === 'figure' ? 'figure' : JSON.stringify(linesOf(el));
  const isSame = (el) => { const origin = origins.get(el); return !!origin && said(el) === origin.was; };

  const write = () => {
    const out = [], nodes = [...main.childNodes].filter((node) => node.nodeType === 1 || (node.nodeType === 3 && node.data.trim()));
    let last = null;
    for (let i = 0; i < nodes.length; i++) {
      const el = nodes[i], origin = origins.get(el), unit = origin?.unit;
      // (Lines end as those beside them.)
      const end = isCRLF && (!unit || !lines[unit.from + 1] || lines[unit.from].endsWith('\r')) ? '\r' : '';
      let piece;
      const els = unit && (unit.els.length > 1 ? unit.els : [el]);
      if (unit && els.every((one, k) => nodes[i + k] === one && isSame(one))) {
        piece = { unit, text: lines.slice(unit.from, unit.to), isFirst: true, isWhole: true };
        i += els.length - 1;
      } else {
        const text = linesOf(el);
        if (!text.length) { last = last && { ...last, isWhole: false }; continue; }
        piece = { unit, text: text.map((line) => line + end), isFirst: els?.[0] === el, isWhole: els?.at(-1) === el };
      }
      if (!last) { if (unit?.number === 0 && piece.isFirst) out.push(...lines.slice(0, unit.from)); }
      else if (last.unit && unit && last.isWhole && piece.isFirst && unit.number === last.unit.number + 1) {
        const between = lines.slice(last.unit.to, unit.from);
        out.push(...(between.some((line) => !line.trim()) || (last.isKind && origin.tag === el.localName) ? between : [...between, end]));
      } else out.push(end);
      // (The last line of the file has no end of its own.)
      if (last?.unit?.to === lines.length && isCRLF && !out.at(-1).endsWith('\r')) out[out.length - 1] += '\r';
      out.push(...piece.text);
      last = { ...piece, isKind: !!origin && origin.tag === el.localName };
    }
    if (!last) return '';
    if (last.unit?.number === count - 1 && last.isWhole) { const after = lines.slice(last.unit.to); if (after.length && isCRLF && !out.at(-1).endsWith('\r')) out[out.length - 1] += '\r'; out.push(...after); }
    else if (!lines.length || source.endsWith('\n') || !source) out.push('');
    if (isCRLF) out[out.length - 1] = unmarked(out.at(-1));
    return out.join('\n');
  };

  // MARK: Places

  const selection = getSelection();
  const isText = (el) => !!el && /^(p|h[1-6]|blockquote|li|td|th|pre)$/.test(el.localName);
  const flows = (el) => !!el && /^(p|h[1-6]|blockquote|li)$/.test(el.localName);
  const isList = (el) => el?.localName === 'ul' || el?.localName === 'ol';
  /// The block of words a place is in.
  const leafOf = (node) => { let el = node?.nodeType === 1 ? node : node?.parentElement; while (el && el !== main && !isText(el)) el = el.parentElement; return el && el !== main && main.contains(el) ? el : null; };
  const topOf = (node) => { let el = node; while (el && el.parentNode !== main) el = el.parentNode; return el; };
  /// The nodes with a block's own words: an item's box and the lists in it aren't.
  const wordsIn = (leaf) => [...leaf.childNodes].filter((node) => !(leaf.localName === 'li' && (isList(node) || node.localName === 'input')));
  const range = () => { if (!selection.rangeCount) return null; const found = selection.getRangeAt(0); return main.contains(found.commonAncestorContainer) ? found : null; };
  const isEmpty = (nodes) => nodes.every((node) => !node.textContent.replace(/[\u200b\s]/g, '') && !(node.nodeType === 1 && (node.matches('img') || node.querySelector('img'))));
  const spanOf = (leaf) => { const span = document.createRange(), nodes = wordsIn(leaf); if (nodes.length) { span.setStartBefore(nodes[0]); span.setEndAfter(nodes.at(-1)); } else { const box = leaf.querySelector(':scope > input'); if (box) span.setStartAfter(box); else span.setStart(leaf, 0); span.collapse(true); } return span; };
  const between = (leaf, place, isBefore) => { const span = spanOf(leaf); if (isBefore) span.setEnd(place.startContainer, place.startOffset); else span.setStart(place.endContainer, place.endOffset); return span; };
  const isBlank = (span) => { const piece = span.cloneContents(); return !piece.textContent.replace(/\u200b/g, '') && !piece.querySelector('img, br:not(:last-child)'); };
  const atStart = (leaf, place) => isBlank(between(leaf, place, true)) && !between(leaf, place, true).cloneContents().querySelector('br');
  const atEnd = (leaf, place) => isBlank(between(leaf, place, false));
  const caret = (node, offset) => { selection.collapse(node, offset); };
  const caretIn = (leaf, isAtEnd = false) => { const span = spanOf(leaf); const last = wordsIn(leaf).at(-1); if (isAtEnd && last?.localName === 'br') span.setEndBefore(last); caret(isAtEnd ? span.endContainer : span.startContainer, isAtEnd ? span.endOffset : span.startOffset); };
  /// A block without words has a line of its own all the same.
  const filled = (leaf) => { if (isEmpty(wordsIn(leaf))) { for (const node of wordsIn(leaf)) node.remove(); const br = make('br'), nested = [...leaf.children].find(isList); if (nested) nested.before(br); else leaf.append(br); } return leaf; };
  const places = () => { const found = range(); if (!found) return null; const count = (node, offset) => { const top = topOf(node === main ? main.childNodes[Math.min(offset, main.childNodes.length - 1)] : node); if (!top) return null; const span = document.createRange(); span.setStart(top, 0); span.setEnd(node === main ? top : node, node === main ? 0 : offset); return [[...main.children].indexOf(top), span.toString().length]; }; return [count(found.startContainer, found.startOffset), count(found.endContainer, found.endOffset)]; };
  const goTo = (saved) => {
    const at = ([index, offset]) => { const top = main.children[Math.max(0, Math.min(index, main.children.length - 1))]; if (!top) return [main, 0]; const walk = document.createTreeWalker(top, 4); let left = offset, last = null; for (let node; (node = walk.nextNode());) { last = node; if (left <= node.length) return [node, left]; left -= node.length; } return last ? [last, last.length] : [top, 0]; };
    if (saved?.[0] && saved[1]) selection.setBaseAndExtent(...at(saved[0]), ...at(saved[1]));
  };

  /// Where the caret is, told by what each piece says: a doc that comes anew has other elements.
  const spot = () => {
    const all = leaves(), hold = (node, offset) => { const leaf = leafOf(node); return leaf && [all.indexOf(leaf), between(leaf, { startContainer: node, startOffset: offset }, true).toString().length]; };
    const held = range() && [hold(selection.anchorNode, selection.anchorOffset), hold(selection.focusNode, selection.focusOffset)];
    return held?.[0] && held[1] ? { held, old: all.map((leaf) => spanOf(leaf).toString()) } : null;
  };
  /// The same letters, in the piece that says the same now, or nearly.
  const goToSpot = ({ held, old }) => {
    const alike = (a, b) => { let [from, to] = [0, 0]; const most = Math.min(a.length, b.length); while (from < most && a[from] === b[from]) from++; while (to < most - from && a.at(-1 - to) === b.at(-1 - to)) to++; return [from, to]; };
    const all = leaves(), now = all.map((leaf) => spanOf(leaf).toString()), [above, below] = alike(old, now);
    if (!all.length) return;
    const at = ([index, offset]) => {
      let to = index < above ? index : index >= old.length - below ? index + now.length - old.length : -1;
      if (to < 0) for (let i = above, best = -1; i < Math.max(above + 1, now.length - below); i++) { const share = alike(old[index], now[i] ?? '').reduce((a, b) => a + b) / Math.max(1, old[index].length, now[i]?.length ?? 0) - Math.abs(i - index) / 1e6; if (share > best) [best, to] = [share, i]; }
      const leaf = all[Math.min(to, all.length - 1)], words = now[Math.min(to, all.length - 1)], [from] = alike(old[index], words);
      let left = offset <= from ? offset : Math.max(from, words.length - (old[index].length - offset)), last = null;
      for (const node of wordsIn(leaf)) { const walk = document.createTreeWalker(node, 4); for (let text = node.nodeType === 3 ? node : walk.nextNode(); text; text = walk.nextNode()) { last = text; if (left <= text.length) return [text, left]; left -= text.length; } }
      return last ? [last, last.length] : [spanOf(leaf).startContainer, spanOf(leaf).startOffset];
    };
    selection.setBaseAndExtent(...at(held[0]), ...at(held[1]));
  };

  // MARK: Undo, and telling the app

  let past = [], next = [], burst = null, steps = 0, isUntold = false, untoldSince = 0, timer = 0, told = '', lastKey = 0, isComposing = false;
  const htmls = new WeakMap();
  const picture = () => ({ blocks: [...main.children].map((el) => { const html = el.localName === 'figure' ? null : el.innerHTML, had = htmls.get(el); if (had !== html) htmls.set(el, html); return [el, had === html ? had : html]; }), at: places() });
  /// Before something changes. `kind`: more of the same, without a pause, is one step.
  const step = (kind = null) => {
    const now = Date.now();
    if (!kind || !burst || burst.kind !== kind || now - burst.at > 1200) { past.push(picture()); if (past.length > 200) past.shift(); steps++; next = []; }
    burst = kind && { kind, at: now };
  };
  const tellUndo = () => { const now = `${past.length > 0} ${next.length > 0}`; if (now === tellUndo.last) return; tellUndo.last = now; send({ undo: { canUndo: past.length > 0, canRedo: next.length > 0 } }); };
  const restore = (from, to, by) => {
    if (!from.length || !canEdit) return;
    to.push(picture());
    const { blocks, at } = from.pop();
    main.replaceChildren(...blocks.map(([el, html]) => { if (html !== null && el.innerHTML !== html) el.innerHTML = html; return el; }));
    burst = null;
    goTo(at);
    touched(by);
  };
  const undo = () => restore(past, next, -1), redo = () => restore(next, past, 1);
  const flush = () => {
    clearTimeout(timer);
    if (!isUntold) return;
    isUntold = false;
    const text = write();
    if (text !== told) send({ changed: { design: text, files: {}, steps } });
    told = text;
    steps = 0;
  };
  const touched = (by = 0) => {
    steps += by;
    lastKey = Date.now();
    if (!isUntold) untoldSince = lastKey;
    isUntold = true;
    if (!main.firstElementChild) main.append(filled(make('p')));
    // (What the browser takes along when it joins words.)
    for (const el of main.querySelectorAll('[style]')) if (!el.closest('.drawing') && !/^t[hd]$/.test(el.localName)) el.removeAttribute('style');
    main.classList.toggle('blank', main.children.length === 1 && main.firstElementChild.localName === 'p' && isEmpty([main.firstElementChild]));
    clearTimeout(timer);
    // (At a pause, and every few seconds where there is none.)
    timer = setTimeout(flush, Math.max(0, Math.min(600, untoldSince + 3000 - lastKey)));
    tellUndo();
    look();
  };

  // MARK: Lists, as rows

  const rowsOf = (list, depth = 0) => [...list.children].flatMap((item) => isList(item) ? rowsOf(item, depth + 1) : [{ item, depth, tag: list.localName, start: list.start ?? 1 }, ...[...item.children].filter(isList).flatMap((nested) => rowsOf(nested, depth + 1))]);
  /// The rows as lists and blocks: a row with `block` is that instead.
  const built = (rows) => {
    const out = [];
    let open = [];
    for (const { item } of rows) for (const nested of [...item.children].filter(isList)) nested.remove();
    for (const row of rows) {
      if (row.block) { out.push(row.block); open = []; continue; }
      let depth = Math.min(row.depth, open.length);
      open = open.slice(0, depth + 1);
      if (open[depth] && open[depth].localName !== row.tag) open = open.slice(0, depth);
      if (!open[depth]) {
        const list = make(row.tag);
        if (row.tag === 'ol' && row.start > 1) list.setAttribute('start', row.start);
        if (depth) open[depth - 1].lastElementChild.append(list); else out.push(list);
        open[depth] = list;
      }
      open[depth].append(row.item);
    }
    return out;
  };
  /// Changes the rows of the list that `item` is in. A list that says the same afterwards is still the one from the file.
  const relist = (item, change) => {
    const top = topOf(item), rows = rowsOf(top), els = change(rows) ?? rows, made = built(els), old = origins.get(top), from = old ? fromOf(top) : kin.get(top);
    top.replaceWith(...made);
    for (const el of made) if (isList(el)) kin.set(el, from);
    if (old && made[0]?.localName === top.localName) origins.set(made[0], old);
  };
  const keepingPlace = (body) => { const now = range(), at = now && [now.startContainer, now.startOffset, now.endContainer, now.endOffset]; body(); if (at && main.contains(at[0]) && main.contains(at[2])) selection.setBaseAndExtent(...at); };

  const asBlock = (tag, nodes) => { const el = make(tag); el.append(...nodes); return filled(el); };
  const shift = (items, by) => keepingPlace(() => relist(items[0], (rows) => {
    rows.forEach((row, i) => { if (!items.includes(row.item)) return; const most = i ? rows[i - 1].depth + 1 : 0; const depth = Math.max(0, Math.min(most, row.depth + by)); const from = row.depth; row.depth = depth; for (let k = i + 1; k < rows.length && rows[k].depth > from; k++) if (!items.includes(rows[k].item)) rows[k].depth = Math.max(0, rows[k].depth + depth - from); });
  }));

  // MARK: Changing words across blocks

  const leaves = () => [...main.querySelectorAll('p, h1, h2, h3, h4, h5, h6, blockquote, li, td, th, pre')].filter((el) => !el.closest('figure') && leafOf(el) === el);
  const drop = (leaf) => { if (leaf.localName === 'li') relist(leaf, (rows) => { const i = rows.findIndex((row) => row.item === leaf); for (let k = i + 1; k < rows.length && rows[k].depth > rows[i].depth; k++) rows[k].depth--; return rows.filter((row) => row.item !== leaf); }); else if (/^t[hd]$/.test(leaf.localName)) { leaf.replaceChildren(make('br')); } else leaf.remove(); };
  /// The words of `from` go behind those of `to`, and `from` goes. The caret stands where they meet.
  const join = (to, from) => {
    const last = wordsIn(to).at(-1);
    if (last?.localName === 'br') last.remove();
    const nodes = isEmpty(wordsIn(from)) ? [] : wordsIn(from), at = document.createTextNode('');
    const nested = to.localName === 'li' && [...to.children].find(isList);
    if (nested) nested.before(at, ...nodes); else to.append(at, ...nodes);
    drop(from);
    filled(to);
    caret(at, 0);
  };
  /// Takes out what is marked, over as many blocks as it goes.
  const remove = (found) => {
    const [start, end] = [leafOf(found.startContainer), leafOf(found.endContainer)], all = leaves(), marked = all.filter((el) => found.intersectsNode(el));
    const [a, b] = [start ?? marked[0], end ?? marked.at(-1)];
    const things = [...main.children].filter((el) => ['hr', 'figure'].includes(el.localName) && found.intersectsNode(el));
    const tables = [...main.children].filter((el) => el.localName === 'div' && !el.contains(found.startContainer) && !el.contains(found.endContainer) && found.intersectsNode(el));
    if (!a || !b) { for (const el of [...things, ...tables]) el.remove(); return; }
    if (a === b) { found.deleteContents(); for (const el of things) el.remove(); filled(a); return; }
    if (start) between(start, { endContainer: found.startContainer, endOffset: found.startOffset }, false).deleteContents(); else for (const node of wordsIn(a)) node.remove();
    if (end) between(end, { startContainer: found.endContainer, startOffset: found.endOffset }, true).deleteContents(); else for (const node of wordsIn(b)) node.remove();
    for (const el of [...things, ...tables]) el.remove();
    for (const el of all.slice(all.indexOf(a) + 1, all.indexOf(b))) if (el.isConnected) drop(el);
    filled(a);
    filled(b);
    if (flows(a) && flows(b)) join(a, b); else caretIn(a, true);
    // Nothing is left: a doc begins with plain words.
    if (main.children.length === 1 && isEmpty([main])) { main.replaceChildren(filled(make('p'))); caretIn(main.firstChild); }
  };
  const spansBlocks = (found) => { const [a, b] = [leafOf(found.startContainer), leafOf(found.endContainer)]; return !found.collapsed && (a !== b || !a || (a.localName === 'li' && [...a.children].some((el) => isList(el) && found.intersectsNode(el)))); };
  const type = (text) => { const found = range(); if (!found) return; found.deleteContents(); const node = document.createTextNode(text); found.insertNode(node); caret(node, node.length); };

  // MARK: Kinds of blocks

  const recast = (leaf, tag) => { const el = make(tag); el.append(...leaf.childNodes); leaf.replaceWith(el); return filled(el); };
  const plainBold = (el) => { for (const mark of el.querySelectorAll('b, strong')) mark.replaceWith(...mark.childNodes); return el; };
  /// Makes the marked blocks a `tag` (p, h1 to h3, blockquote, ul, ol).
  const turn = (tag) => {
    const found = range();
    if (!found) return;
    const chosen = leaves().filter((el) => flows(el) && (found.collapsed ? el === leafOf(found.startContainer) : found.intersectsNode(el) && !(el.localName === 'li' && !wordsIn(el).some((node) => found.intersectsNode(node)))));
    if (!chosen.length) return;
    step();
    keepingPlace(() => {
      const items = chosen.filter((el) => el.localName === 'li'), blocks = chosen.filter((el) => el.localName !== 'li');
      if (tag === 'ul' || tag === 'ol') {
        for (const top of new Set(items.map(topOf))) { const kin = new Set(items.map((el) => el.parentElement)); relist(top.firstElementChild, (rows) => { for (const row of rows) if (kin.has(row.item.parentElement)) row.tag = tag; }); }
        let list = null;
        for (const el of blocks) {
          const item = make('li');
          item.append(...el.childNodes);
          if (!list || el.previousElementSibling !== list) { const before = el.previousElementSibling; list = before?.localName === tag && blocks[0] === el ? before : make(tag); if (list !== before) el.before(list); }
          list.append(filled(item));
          el.remove();
        }
        const after = list?.nextElementSibling;
        if (after?.localName === tag) { if (!origins.has(list)) kin.set(list, fromOf(after)); list.append(...after.children); after.remove(); }
        return;
      }
      for (const el of blocks) if (el.localName !== tag) { const made = recast(el, tag); if (tag[0] === 'h') plainBold(made); }
      while (true) {
        const item = items.find((el) => el.isConnected && el.localName === 'li' && el.parentElement);
        if (!item) break;
        relist(item, (rows) => { for (const row of rows) if (items.includes(row.item)) { row.block = asBlock(tag, wordsIn(row.item)); if (tag[0] === 'h') plainBold(row.block); } });
      }
    });
    touched();
  };
  const kindNow = () => { const leaf = leafOf(range()?.startContainer); return !leaf ? 'p' : leaf.localName === 'li' ? leaf.parentElement.localName : leaf.localName; };

  // MARK: Keys

  const boxFor = (isChecked = false) => { const box = make('input', '', { type: 'checkbox', contenteditable: 'false', checked: isChecked ? '' : undefined }); return box; };
  const newLine = () => { const found = range(); found.deleteContents(); const br = make('br'); found.insertNode(br); const leaf = leafOf(br); let after = br.nextSibling; while (after && !after.textContent && after.nodeType === 3) after = after.nextSibling; if (!after && leaf) br.after(make('br')); const place = document.createRange(); place.setStartAfter(br); caret(place.startContainer, place.startOffset); };

  const enter = () => {
    let found = range();
    if (!found) return;
    if (!found.collapsed) { remove(found); found = range(); }
    const leaf = leafOf(found?.startContainer);
    if (!leaf) return;
    const tag = leaf.localName, isEnd = atEnd(leaf, found), text = leaf.textContent;
    const leave = () => { const el = filled(make('p')); topOf(leaf).after(el); caretIn(el); };
    if (tag === 'pre') {
      // (The last line break of a block isn't seen: one more holds the new line open.)
      const [before, after] = [true, false].map((isBefore) => DocText.textOf(between(leaf, found, isBefore).cloneContents()));
      if (/\n\n$/.test(before) && !after.trim()) { (leaf.querySelector('code') ?? leaf).textContent = before.replace(/\n+$/, ''); return leave(); }
      type(after ? '\n' : '\n\n');
      if (!after) caret(selection.anchorNode, 1);
      return;
    }
    if (tag === 'td' || tag === 'th') return cellBy(leaf, 1, true);
    if (tag === 'blockquote') {
      if (isEmpty(wordsIn(leaf))) { caretIn(recast(leaf, 'p')); return; }
      // Twice at its end: out of it.
      const before = between(leaf, found, true).cloneContents();
      while (before.lastChild && before.lastChild.nodeType === 3 && !before.lastChild.data) before.lastChild.remove();
      if (!isEnd || before.lastChild?.localName !== 'br') return newLine();
      for (let last; (last = leaf.lastChild) && (last.localName === 'br' || (last.nodeType === 3 && !last.data.trim()));) last.remove();
      return leave();
    }
    if (tag === 'li') {
      if (isEmpty(wordsIn(leaf))) return back(leaf);
      const tail = between(leaf, found, false).extractContents(), item = make('li', leaf.className);
      if (leaf.querySelector(':scope > input')) item.append(boxFor());
      item.append(...tail.childNodes, ...[...leaf.children].filter(isList));
      leaf.after(item);
      filled(leaf);
      return caretIn(filled(item));
    }
    if (tag === 'p' && isEnd && /^```\w*$/.test(text)) { const pre = make('pre', '', { 'data-language': text.slice(3) || undefined }, make('code', '', {}, '\n')); leaf.replaceWith(pre); return caret(pre.firstChild.firstChild, 0); }
    if (tag === 'p' && isEnd && /^(---|\*\*\*|___)$/.test(text)) { const el = filled(make('p')); leaf.replaceWith(make('hr'), el); return caretIn(el); }
    const isStart = atStart(leaf, found);
    if (isStart && !isEnd) { leaf.before(filled(make('p'))); return; }
    const made = make(isEnd ? 'p' : tag);
    made.append(...between(leaf, found, false).extractContents().childNodes);
    leaf.after(filled(made));
    filled(leaf);
    caretIn(made);
  };

  /// A step out of what the caret stands at the start of: a box, an item's depth, a list, a heading.
  const back = (leaf) => {
    if (leaf.localName === 'li') {
      const box = leaf.querySelector(':scope > input');
      if (box && !isEmpty(wordsIn(leaf))) { box.remove(); leaf.classList.remove('task'); return; }
      const row = rowsOf(topOf(leaf)).find((row) => row.item === leaf);
      if (row.depth > 0) return shift([leaf], -1);
      box?.remove();
      let made;
      relist(leaf, (rows) => { for (const row of rows) if (row.item === leaf) made = row.block = asBlock('p', wordsIn(leaf)); });
      return caretIn(made);
    }
    if (leaf.localName !== 'p') return caretIn(recast(leaf, 'p'));
    const before = topOf(leaf).previousElementSibling;
    if (!before) return;
    if (before.localName === 'hr') return before.remove();
    const last = isList(before) ? rowsOf(before).at(-1).item : before;
    if (flows(last)) return join(last, leaf);
    if (!isEmpty(wordsIn(leaf))) return;
    leaf.remove();
    if (isText(last)) caretIn(last, true); else if (before.localName === 'div') caretIn([...before.querySelectorAll('td, th')].at(-1), true); else { const el = topOf(before).nextElementSibling; if (el && isText(el)) caretIn(el); else before.after(filled(make('p'))); }
  };
  /// Deletes at an edge of a block. False: within it, which the browser does.
  const erase = (isForward) => {
    const found = range(), leaf = leafOf(found?.startContainer);
    if (!leaf || !found.collapsed) return false;
    if (!isForward) {
      if (!atStart(leaf, found)) return false;
      step();
      if (/^t[hd]$/.test(leaf.localName)) return true;
      if (leaf.localName === 'pre' && leaf.textContent.trim()) return true;
      back(leaf);
      return true;
    }
    if (!atEnd(leaf, found)) return false;
    const all = leaves(), after = all[all.indexOf(leaf) + 1], thing = topOf(leaf).nextElementSibling;
    if (!flows(leaf) || leaf.localName === 'li' && !after) return true;
    step();
    if (thing && ['hr', 'figure'].includes(thing.localName) && !(after && topOf(after) === topOf(leaf))) { thing.remove(); return true; }
    if (after && flows(after)) join(leaf, after);
    return true;
  };

  const cellBy = (cell, by, isDown = false) => {
    const table = cell.closest('table'), cells = [...table.querySelectorAll('th, td')].filter((el) => !el.hasAttribute('colspan')), row = cell.parentElement;
    let to = isDown ? table.rows[row.rowIndex + 1]?.cells[cell.cellIndex] : cells[cells.indexOf(cell) + by];
    if (!to && by > 0) {
      const made = make('tr', '', {}, [...table.rows[0].cells].map((head) => { const el = make('td'); el.style.textAlign = head.style.textAlign; return filled(el); }));
      (table.tBodies[0] ?? table.appendChild(make('tbody'))).append(made);
      to = made.cells[isDown ? cell.cellIndex : 0];
    }
    if (to) caretIn(filled(to), true);
  };

  /// "# ", "- ", "1. ", "> " and "[] " at the start of a line, and marks around words, as they are typed.
  const typed = (character) => {
    const found = range(), leaf = leafOf(found?.startContainer);
    if (!leaf || !found.collapsed || !flows(leaf)) return;
    if (character === ' ') {
      const start = between(leaf, found, true).toString().replace(/\u00a0/g, ' '), mark = start.match(/^(#{1,3}|[-*+]|(\d{1,9})[.)]|>|\[[ x]?\]) $/);
      if (!mark || (leaf.localName === 'li' ? mark[1][0] !== '[' : leaf.localName !== 'p')) return;
      step();
      between(leaf, found, true).deleteContents();
      if (mark[1][0] === '[') {
        const item = leaf.localName === 'li' ? leaf : (turnQuiet(leaf, 'ul'));
        if (item.querySelector(':scope > input')) return;
        item.classList.add('task');
        item.prepend(boxFor(mark[1] === '[x]'));
        filled(item);
        return caretIn(item);
      }
      const tag = mark[1][0] === '#' ? `h${mark[1].length}` : mark[1] === '>' ? 'blockquote' : mark[2] ? 'ol' : 'ul';
      if (tag === 'ul' || tag === 'ol') { const item = turnQuiet(leaf, tag); if (tag === 'ol' && mark[2] !== '1' && item.parentElement.children.length === 1) item.parentElement.setAttribute('start', Number(mark[2])); return caretIn(item); }
      return caretIn(recast(leaf, tag));
    }
    const node = found.startContainer;
    if (!'*_`~'.includes(character) || node.nodeType !== 3 || node.parentElement.closest('code, a')) return;
    const text = node.data.slice(0, found.startOffset);
    const [, tag, mark] = [[/(?:^|[^\\`])`([^`]+)`$/, 'code', 1], [/(?:^|[^*\\])\*\*([^*\s](?:[^*]*[^*\s])?)\*\*$/, 'strong', 2], [/~~([^~\s](?:[^~]*[^~\s])?)~~$/, 'del', 2], [/(?:^|[^*\\])\*([^*\s](?:[^*]*[^*\s])?)\*$/, 'em', 1], [/(?:^|[^\w\\_])_([^_\s](?:[^_]*[^_\s])?)_$/, 'em', 1]].find(([shape]) => shape.test(text)) ?? [];
    if (!tag || (tag === 'strong' && /^h/.test(leaf.localName))) return;
    step();
    const length = text.match([/`([^`]+)`$/, /\*\*([^*]+)\*\*$/, /~~([^~]+)~~$/, /\*([^*]+)\*$/, /_([^_]+)_$/].find((shape, i) => shape.test(text) && ['code', 'strong', 'del', 'em', 'em'][i] === tag))[0].length;
    const words = node.splitText(found.startOffset - length), rest = words.splitText(length);
    words.data = words.data.slice(mark, -mark);
    const el = make(tag);
    words.replaceWith(el);
    el.append(words);
    // (The next word stands outside.)
    rest.data = '\u200b' + rest.data;
    caret(rest, 1);
  };
  const turnQuiet = (leaf, tag) => { const item = make('li'), before = leaf.previousElementSibling, after = leaf.nextElementSibling; item.append(...leaf.childNodes); const list = before?.localName === tag ? before : make(tag); if (list !== before) leaf.before(list); list.append(filled(item)); leaf.remove(); if (after?.localName === tag) { if (list !== before) kin.set(list, fromOf(after)); list.append(...after.children); after.remove(); } return item; };

  /// Words from elsewhere, as words: a line is a line.
  const paste = (text) => {
    const rows = text.replace(/\r\n?/g, '\n').split('\n');
    let found = range();
    if (!found || !text) return;
    if (!found.collapsed) { remove(found); found = range(); }
    const leaf = leafOf(found?.startContainer);
    if (!leaf) return;
    if (leaf.localName === 'pre') return type(text.replace(/\r\n?/g, '\n'));
    if (!flows(leaf) || rows.filter((row) => row.trim()).length < 2) return type(rows.map((row) => row.trim()).filter(Boolean).join(' ') || ' ');
    // (What stands behind the caret comes back behind the last words.)
    const inList = () => leafOf(range()?.startContainer)?.localName === 'li', rest = between(leaf, found, false).extractContents();
    filled(leaf);
    if (isEmpty(wordsIn(leaf))) caretIn(leaf);
    let isFirst = true;
    rows.forEach((row, i) => {
      if (!row.trim()) return;
      const words = i < rows.length - 1 ? row.trim() : row.trimStart(), mark = words.match(/^(#{1,3}|[-*+]|\d{1,9}[.)]|>)\s+(.*)$/), isItem = /^[-*+\d]/.test(mark?.[1] ?? '');
      if (!isFirst) { enter(); if (!isItem && !rows[i - 1].trim()) while (inList()) enter(); }
      const now = leafOf(range()?.startContainer);
      if (mark && now?.localName === 'p' && isEmpty([now])) { type(mark[1] + ' '); typed(' '); type(mark[2]); }
      else type(isItem && now?.localName === 'li' && isEmpty(wordsIn(now)) ? mark[2] : isFirst ? row.trimEnd() : words);
      isFirst = false;
    });
    if (isEmpty([rest])) return;
    const last = leafOf(range().startContainer), { startContainer: node, startOffset: at } = range();
    if (wordsIn(last).at(-1)?.localName === 'br') wordsIn(last).at(-1).remove();
    range().insertNode(rest);
    caret(node, at);
  };

  /// WebKit's own way to change what is marked. (It asks `beforeinput` for that, too: not a second time.)
  let isOurs = false;
  const command = (name, value) => { isOurs = true; try { document.execCommand(name, false, value); } finally { isOurs = false; } };
  const mark = (name) => { const leaf = leafOf(range()?.startContainer); if (!leaf || leaf.localName === 'pre' || (name === 'bold' && /^(h\d|th)$/.test(leaf.localName))) return; step(); document.execCommand('styleWithCSS', false, false); command(name); touched(); };

  main.addEventListener('beforeinput', (event) => {
    if (!canEdit || isOurs) return;
    const kind = event.inputType, found = range();
    const mine = (body, name = null) => { event.preventDefault(); if (body) { step(name); body(); touched(); } };
    if (kind === 'historyUndo') return mine() ?? undo();
    if (kind === 'historyRedo') return mine() ?? redo();
    if (!found) return event.preventDefault();
    if (kind === 'insertText' || kind === 'insertReplacementText') {
      if (kind === 'insertText' && spansBlocks(found)) return mine(() => { remove(found); type(event.data ?? ''); });
      return step(kind);
    }
    if (kind === 'insertCompositionText' || kind === 'insertFromComposition' || kind === 'deleteCompositionText') return;
    if (kind === 'insertParagraph') return mine(enter);
    if (kind === 'insertLineBreak') return mine(() => { const leaf = leafOf(found.startContainer); if (leaf?.localName === 'pre') return enter(); if (spansBlocks(found)) remove(found); if (/^(p|blockquote)$/.test(leafOf(range()?.startContainer)?.localName)) newLine(); });
    if (kind === 'formatBold') return mine() ?? mark('bold');
    if (kind === 'formatItalic') return mine() ?? mark('italic');
    if (kind.startsWith('delete') && kind !== 'deleteByDrag') {
      if (spansBlocks(found)) return mine(() => remove(found));
      if (found.collapsed && erase(kind.endsWith('Forward'))) { event.preventDefault(); return touched(); }
      return step('delete');
    }
    event.preventDefault();
  });
  main.addEventListener('input', (event) => { if (!canEdit) return; if (event.inputType === 'insertText' && event.data && !isComposing) typed(event.data.at(-1)); touched(); });
  main.addEventListener('compositionstart', () => { if (!canEdit) return; isComposing = true; const found = range(); step(); if (found && spansBlocks(found)) remove(found); });
  main.addEventListener('compositionend', () => { isComposing = false; if (canEdit) touched(); });
  main.addEventListener('paste', (event) => { if (!canEdit) return; event.preventDefault(); const text = event.clipboardData?.getData('text/plain') ?? ''; if (!text || !range()) return; step(); paste(text); touched(); });
  for (const name of ['dragstart', 'drop']) main.addEventListener(name, (event) => { if (canEdit) event.preventDefault(); });
  main.addEventListener('change', (event) => { if (event.target.localName !== 'input' || !canEdit) return; event.target.toggleAttribute('checked', event.target.checked); touched(); });
  main.addEventListener('click', (event) => { if (event.target.localName === 'input' && canEdit) step(); }, true);
  // ⌘ and a click open a link: for that moment the page is only read.
  main.addEventListener('mousedown', (event) => { if (canEdit && (event.metaKey || event.ctrlKey) && event.button === 0 && event.target.closest('a[href]')) { main.contentEditable = 'false'; addEventListener('mouseup', () => setTimeout(() => { if (canEdit) main.contentEditable = 'true'; }), { once: true, capture: true }); } }, true);

  addEventListener('keydown', (event) => {
    if (!canEdit || isComposing || event.isComposing) return;
    const key = event.key.toLowerCase(), isCommand = event.metaKey || event.ctrlKey, isIn = main.contains(document.activeElement) || document.activeElement === main, leaf = isIn && leafOf(range()?.startContainer);
    const take = (body) => { event.preventDefault(); body(); };
    if (key === 'escape') return take(() => { if (link.isOpen) { closeLink(); main.focus(); } else if (menu.isConnected) closeMenu(); else if (range() && !selection.isCollapsed) selection.collapseToEnd(); else if (isIn) { main.blur(); selection.removeAllRanges(); } else send({ escape: true }); });
    if (isCommand && !event.altKey && key === 'z' && !link.isOpen) return take(event.shiftKey ? redo : undo);
    if (!isIn) return;
    if (isCommand && !event.altKey && !event.shiftKey && key === 'b') return take(() => mark('bold'));
    if (isCommand && !event.altKey && !event.shiftKey && key === 'i') return take(() => mark('italic'));
    if (isCommand && !event.altKey && !event.shiftKey && key === 'k') return take(openLink);
    if (event.key === 'Tab' && leaf && !isCommand && !event.altKey) return take(() => {
      if (/^t[hd]$/.test(leaf.localName)) { if (!event.shiftKey) step(); cellBy(leaf, event.shiftKey ? -1 : 1); touched(); }
      else if (leaf.localName === 'li') { const found = range(); step(); shift(leaves().filter((el) => el.localName === 'li' && topOf(el) === topOf(leaf) && (el === leaf || (!found.collapsed && wordsIn(el).some((node) => found.intersectsNode(node))))), event.shiftKey ? -1 : 1); touched(); }
      else if (leaf.localName === 'pre' && !event.shiftKey) { step(); type('  '); touched(); }
    });
  });

  // MARK: The bar at marked words

  const paths = {
    down: 'M5 7l4 4 4-4', bold: 'M5.5 3.500h4.200a2.700 2.700 0 0 1 0 5.400H5.500zM5.5 8.900h4.900a2.800 2.800 0 0 1 0 5.600H5.500z', italic: 'M8 3.500h5M5 14.500h5M10.7 3.500L7.3 14.500',
    link: 'M7.700 10.300a2.600 2.600 0 0 0 3.700 0l2.400-2.400a2.600 2.600 0 0 0-3.700-3.700l-.9.9M10.300 7.700a2.600 2.600 0 0 0-3.700 0l-2.400 2.400a2.600 2.600 0 0 0 3.700 3.700l.9-.9', check: 'M3.8 9.500c1.5 1.2 2.500 2.300 3.500 4C9.200 9 11.300 6 14.200 4',
  };
  const icon = (name, size = 18) => { const span = make('span', 'ic'); span.innerHTML = `<svg viewBox="0 0 18 18" width="${size}" height="${size}" aria-hidden="true"><path d="${paths[name]}" fill="none" stroke="currentColor" stroke-width="1.700" stroke-linecap="round" stroke-linejoin="round"/></svg>`; return span; };
  const button = (id, label, inside, act, className = 'ib') => make('button', className, { type: 'button', 'data-id': id, 'aria-label': label, title: className === 'ib' ? label : undefined, onclick: act }, inside);
  const kinds = [['p', 'Text'], ['h1', 'Title'], ['h2', 'Heading'], ['h3', 'Small heading'], ['ul', 'List'], ['ol', 'Numbered list'], ['blockquote', 'Quote']];
  const nameOf = (tag) => (kinds.find(([kind]) => kind === tag) ?? (/^h/.test(tag) ? kinds[3] : kinds[0]))[1];

  const bar = make('div', 'quick', { role: 'toolbar', 'aria-label': 'Change it' }), menu = make('div', 'menu', { role: 'menu' });
  // (The words stay marked while something here is pressed.)
  for (const el of [bar, menu]) el.addEventListener('mousedown', (event) => { if (event.target.localName !== 'input') event.preventDefault(); });
  const closeMenu = () => menu.remove();
  const openMenu = () => {
    if (menu.isConnected) return closeMenu();
    const now = kindNow();
    menu.replaceChildren(...kinds.map(([tag, name]) => make('button', nameOf(now) === name ? 'on' : '', { type: 'button', role: 'menuitem', 'data-id': `kind.${tag}`, onclick: () => { closeMenu(); turn(tag); } }, name)));
    document.body.append(menu);
    const r = bar.getBoundingClientRect(), isBelow = r.bottom + 6 + menu.offsetHeight < innerHeight && !isPhone;
    menu.style.left = `${r.left}px`;
    menu.style.top = `${isBelow ? r.bottom + 6 : Math.max(8, r.top - 6 - menu.offsetHeight)}px`;
  };

  /// The field for a link's address, or for what is asked about the words (`part`, on a phone), and the words it is for.
  const link = { isOpen: false, at: null, el: null, part: null };
  const linkNow = () => { const found = range(), el = found && (found.startContainer.nodeType === 1 ? found.startContainer : found.startContainer.parentElement)?.closest('a[href]'); return el && main.contains(el) && el.contains(found.endContainer) ? el : null; };
  const closeLink = () => { if (!link.isOpen) return; link.isOpen = false; if (link.at && main.contains(link.at.startContainer)) { selection.removeAllRanges(); selection.addRange(link.at); } look(); };
  const openLink = () => {
    const found = range(), leaf = leafOf(found?.startContainer), el = linkNow();
    if (!found || !leaf || leaf.localName === 'pre' || (found.collapsed && !el) || leafOf(found.endContainer) !== leaf) return;
    openField({ at: found.cloneRange(), el, part: null });
  };
  const openField = (now) => {
    Object.assign(link, now, { isOpen: true });
    draw();
    bar.querySelector('input').focus();
    bar.querySelector('input').select();
  };
  /// Beside the chat its box takes the words. A phone has no room for both.
  const ask = () => { const part = partNow(); if (isPhone) openField({ at: range().cloneRange(), el: null, part }); else send({ ask: part }); };
  const say = (words) => { const text = words.trim(), { part } = link; closeLink(); if (text) send({ ask: { ...part, text } }); };
  const addressOf = (text) => { const typed = text.trim(); if (!typed || /\s/.test(typed)) return null; if (/^(https?:\/\/.+|mailto:.+|#.+)/i.test(typed)) return typed; if (/^[^@/]+@[^@/]+\.[^@/]+$/.test(typed)) return `mailto:${typed}`; return /^[^/:]+\.[^/:]+/.test(typed) ? `https://${typed}` : null; };
  const setLink = (text) => {
    const to = addressOf(text), { el } = link;
    if (!to) { const field = bar.querySelector('input'); field.classList.remove('no'); void field.offsetWidth; field.classList.add('no'); return; }
    closeLink();
    main.focus();
    step();
    if (el) { el.setAttribute('href', to); delete el.dataset.md; } else command('createLink', to);
    touched();
  };
  const unlink = () => { const el = linkNow(); if (!el) return; step(); keepingPlace(() => el.replaceWith(...el.childNodes)); touched(); };

  const partNow = () => { const words = selection.toString().replace(/\s+/g, ' ').trim(); return { name: `“${words.length > 60 ? words.slice(0, 59).trimEnd() + '…' : words}”`, kind: 'words', words: words.slice(0, 2000), file }; };
  const sep = () => make('i', 'sep');
  let drawn = '';
  const draw = () => {
    const found = range(), el = found && linkNow(), leaf = leafOf(found?.startContainer), isMarked = !!found && !selection.isCollapsed && !!selection.toString().trim();
    const shows = !canEdit || isComposing ? null : link.isOpen ? 'field' : !isMarked && el && document.activeElement === main ? 'link' : isMarked && !isHeld ? 'words' : null;
    if (!shows) { drawn = ''; bar.remove(); closeMenu(); return; }
    const isPlain = leaf?.localName === 'pre' || !leaf, isStrong = !isPlain && !/^(h\d|th)$/.test(leaf.localName), is = (name) => { try { return document.queryCommandState(name); } catch { return false; } };
    const now = shows === 'field' ? shows + !!link.part : JSON.stringify([shows, kindNow(), is('bold'), is('italic'), !!el, el?.getAttribute('href'), isPlain, isStrong]);
    if (now !== drawn) {
      drawn = now;
      closeMenu();
      const toggle = (id, label, name, isOn, act) => { const made = button(id, label, icon(name), act, 'ib' + (isOn ? ' on' : '')); made.title = label; made.setAttribute('aria-pressed', String(isOn)); return made; };
      if (shows === 'field') {
        const { part } = link, done = () => part ? say(field.value) : setLink(field.value);
        const field = part ? make('input', 'ad', { type: 'text', 'aria-label': 'Ask for a change', placeholder: 'What should change?', 'data-id': 'ask.text', enterkeyhint: 'send' }) : make('input', 'ad', { type: 'text', 'aria-label': 'Address', placeholder: 'Address', 'data-id': 'link.address', spellcheck: 'false', autocapitalize: 'off', autocorrect: 'off', value: link.el?.getAttribute('href') ?? '' });
        field.addEventListener('keydown', (event) => { if (event.key === 'Enter') { event.preventDefault(); event.stopPropagation(); done(); } });
        field.addEventListener('blur', () => setTimeout(() => { if (link.isOpen && document.activeElement !== field && document.hasFocus()) closeLink(); }));
        bar.replaceChildren(field, part ? button('ask.send', 'Send', 'Ask', done, 'press') : button('link.done', 'Done', icon('check'), done));
      } else if (shows === 'link') {
        const to = el.getAttribute('href');
        bar.replaceChildren(make('a', 'to', { href: to, 'data-id': 'link.open', ...(to.startsWith('#') ? {} : { target: '_blank' }) }, to.replace(/^(https?:\/\/|mailto:)/, '')), sep(), button('link.change', 'Change', 'Change', openLink, 'tx'), button('link.remove', 'Remove', 'Remove', unlink, 'tx'));
      } else bar.replaceChildren(...[
        ...(isPlain || /^t[hd]$/.test(leaf.localName) ? [] : [button('kind', 'Kind', [nameOf(kindNow()), icon('down', 14)], openMenu, 'tx kd'), sep()]),
        ...(isStrong ? [toggle('bold', 'Bold', 'bold', is('bold'), () => mark('bold'))] : []),
        ...(isPlain ? [] : [toggle('italic', 'Italic', 'italic', is('italic'), () => mark('italic')), toggle('link', 'Link', 'link', !!el, openLink), sep()]),
        button('ask', 'Ask for a change', 'Ask', ask, 'press')]);
    }
    if (!bar.isConnected) document.body.append(bar);
    place();
  };
  const place = () => {
    if (!bar.isConnected) return;
    const [w, h] = [bar.offsetWidth, bar.offsetHeight], view = window.visualViewport;
    if (isPhone) {
      // Above the keyboard, where the thumb is.
      const low = (view?.offsetTop ?? 0) + (view?.height ?? innerHeight) - (view && innerHeight - view.height > 150 ? 0 : below);
      bar.style.left = `${Math.max(8, (innerWidth - w) / 2)}px`;
      bar.style.top = `${low - h - 12}px`;
      return;
    }
    const r = (link.isOpen ? link.at : linkNow() && selection.isCollapsed ? linkNow() : range())?.getBoundingClientRect();
    if (!r) return;
    bar.style.left = `${Math.max(8, Math.min(innerWidth - w - 8, r.left - 4))}px`;
    bar.style.top = `${r.top - h - 10 >= 8 ? r.top - h - 10 : Math.max(8, Math.min(innerHeight - h - 8, r.bottom + 10))}px`;
  };

  let isHeld = false, waiting = 0, picked = '';
  /// What is marked, told and shown.
  /// Capitals and corrections, as in any text; code is typed as it is.
  const helps = (isOn) => { if (main.spellcheck === isOn) return; main.spellcheck = isOn; main.setAttribute('autocapitalize', isOn ? 'sentences' : 'off'); main.setAttribute('autocorrect', isOn ? 'on' : 'off'); };
  const look = () => {
    cancelAnimationFrame(waiting);
    waiting = requestAnimationFrame(() => {
      draw();
      const at = range()?.startContainer;
      helps(!(at?.nodeType === 3 ? at.parentElement : at)?.closest('pre, code'));
      if (isHeld || link.isOpen) return;
      const part = canEdit && range() && !selection.isCollapsed && selection.toString().trim() ? partNow() : null, now = JSON.stringify(part);
      if (now === picked) return;
      const had = picked;
      picked = now;
      if (part || had) send({ picked: part });
    });
  };
  document.addEventListener('selectionchange', () => { if (burst && Date.now() - lastKey > 60) burst = null; look(); });
  // (An iPhone asks how words are typed once, as its keyboard comes.)
  main.addEventListener('pointerdown', (event) => { if (event.pointerType === 'mouse') isHeld = true; closeMenu(); if (canEdit) helps(!event.target.closest('pre, code')); });
  for (const name of ['pointerup', 'pointercancel', 'blur']) addEventListener(name, () => { if (isHeld) { isHeld = false; look(); } }, true);
  document.addEventListener('pointerdown', (event) => { if (!menu.contains(event.target) && !bar.contains(event.target)) closeMenu(); });
  main.addEventListener('focusin', look);
  main.addEventListener('focusout', look);
  for (const target of [window, window.visualViewport]) for (const name of ['scroll', 'resize']) target?.addEventListener(name, () => { closeMenu(); place(); }, { passive: true });

  // MARK: The app

  let isBehind = false;
  const isBusy = () => document.hasFocus() && (isComposing || link.isOpen || Date.now() - lastKey < 1500);
  const catchUp = () => { if (!isBehind) return; if (isBusy()) return void setTimeout(catchUp, 400); isBehind = false; flush(); send({ free: true }); };
  const ready = () => {
    for (const box of main.querySelectorAll('input[type=checkbox]')) { box.disabled = !canEdit; box.contentEditable = 'false'; if (box.nextSibling?.nodeType === 3) box.nextSibling.data = box.nextSibling.data.trimStart(); }
    for (const el of main.querySelectorAll('figure')) el.contentEditable = 'false';
    main.contentEditable = String(canEdit);
    helps(true);
    main.classList.toggle('typed', canEdit);
    if (canEdit && !main.firstElementChild) main.append(filled(make('p')));
    main.classList.toggle('blank', canEdit && main.children.length === 1 && main.firstElementChild.localName === 'p' && isEmpty([main.firstElementChild]));
  };
  const load = (now) => {
    const isNew = now.html !== undefined && !waits();
    if ((isNew || (now.canEdit === false && canEdit)) && isUntold && !now.isTheirs) flush();
    if (now.isPhone !== undefined) { isPhone = !!now.isPhone; document.documentElement.classList.toggle('phone', isPhone); }
    // What the app has over the bottom of it.
    if (now.below !== undefined) { below = Number(now.below) || 0; document.documentElement.style.setProperty('--below', `${below}px`); }
    if (now.canEdit !== undefined) canEdit = !!now.canEdit;
    if (isNew) {
      const isIn = !!range(), at = isIn && document.hasFocus() ? spot() : null, had = scrollY, page = make('template');
      page.innerHTML = now.html;
      // A block that is as it was stays the very one: a drawing isn't drawn again, and nothing jumps.
      const old = new Map();
      for (const el of main.children) if (isSame(el) && !old.has(origins.get(el).html)) old.set(origins.get(el).html, el);
      const blocks = [...page.content.children].map((el) => { const place = el.getAttribute('data-at'), kept = old.get(htmlOf(el)); if (!kept) return document.adoptNode(el); old.delete(htmlOf(el)); if (place) kept.setAttribute('data-at', place); return kept; });
      const kept = new Map(blocks.map((el) => [el, htmlOf(el)]));
      main.replaceChildren(...blocks);
      adopt(now.design ?? '', blocks);
      for (const el of blocks) { const origin = origins.get(el); if (origin) origin.html = kept.get(el); }
      [past, next, burst, isUntold, steps, told] = [[], [], null, false, 0, now.design ?? ''];
      if (at) goToSpot(at); else if (isIn) selection.removeAllRanges();
      scrollTo({ top: had, behavior: 'instant' });
      document.dispatchEvent(new Event('aere-draw'));
      tellUndo();
    }
    ready();
    if (now.view?.spot && canEdit) { main.focus({ preventScroll: true }); goToSpot(now.view.spot); }
    if (now.view?.scroll !== undefined) scrollTo({ top: now.view.scroll, behavior: 'instant' });
    look();
    return isNew || now.html === undefined;
  };
  const htmlOf = (el) => { const copy = el.cloneNode(true); for (const name of ['data-at', 'contenteditable']) copy.removeAttribute(name); if (copy.localName === 'figure') return copy.querySelector('.source').textContent; for (const box of copy.querySelectorAll('input')) { box.removeAttribute('contenteditable'); box.removeAttribute('disabled'); } return copy.outerHTML; };
  const waits = () => { const was = isBehind; isBehind = canEdit && isBusy(); if (isBehind && !was) setTimeout(catchUp, 400); return isBehind; };
  addEventListener('blur', () => { if (isBehind) setTimeout(catchUp); flush(); });

  const nothing = () => {};
  window.aereCanvas = {
    load, undo, redo, flush, waits, view: () => ({ scroll: scrollY, spot: canEdit && document.hasFocus() ? spot() : null }), dropPick: () => { if (link.isOpen) closeLink(); if (range() && !selection.isCollapsed) selection.collapseToEnd(); },
    comments: nothing, openComment: nothing, tool: nothing, panel: nothing, fit: nothing, zoom: nothing, say: nothing, change: nothing,
  };

  const style = make('style');
  style.textContent = `
main.doc.typed { outline: 0; min-height: calc(100vh - 120px); caret-color: var(--aere-accent); }
.phone main.doc { margin-bottom: var(--below, 0px); }
main.doc li.task > input { margin-right: 8px; }
main.doc.typed input[type=checkbox] { cursor: pointer; }
main.doc.typed figure { user-select: none; -webkit-user-select: none; cursor: default; }
main.doc.blank > p::before { content: "Write something"; float: left; height: 0; color: var(--aere-ink-2); opacity: .7; pointer-events: none; }
.quick, .menu { --card: var(--aere-card, #fffefa); --ink: var(--aere-ink, #161512); --field: color-mix(in srgb, var(--ink) 7%, var(--card)); position: fixed; z-index: 9; background: var(--card); color: var(--ink); box-shadow: 0 0 0 1.6px var(--ink), 0 12px 26px -12px rgba(0, 0, 0, .45); font: 14px/20px var(--aere-font, -apple-system, system-ui, sans-serif); user-select: none; -webkit-user-select: none; }
.quick { display: flex; align-items: center; gap: 3px; height: 42px; padding: 0 6px; border-radius: 13px; white-space: nowrap; animation: quick .14s ease-out; }
@keyframes quick { from { opacity: 0; transform: translateY(3px); } }
.quick button, .menu button { font: inherit; color: inherit; background: none; border: 0; margin: 0; padding: 0; text-align: left; cursor: default; -webkit-tap-highlight-color: transparent; }
.quick .ic, .quick .ic svg { display: block; flex: none; }
.quick .sep { width: 1px; height: 20px; background: color-mix(in srgb, var(--ink) 13%, var(--card)); margin: 0 5px; flex: none; }
.quick .ib { display: grid; place-items: center; width: 32px; height: 32px; border-radius: 9px; flex: none; }
.quick .ib:hover, .quick .tx:hover { background: var(--field); }
.quick .ib.on { background: var(--ink); color: var(--card); }
.quick .tx { display: flex; align-items: center; gap: 4px; height: 32px; padding: 0 9px; border-radius: 9px; }
.quick .press { height: 30px; padding: 0 12px; border-radius: 9px; background: var(--ink); color: var(--card); font-weight: 600; font-size: 13.5px; }
.quick .press:active { opacity: .8; }
.quick .to { max-width: 260px; overflow: hidden; text-overflow: ellipsis; padding: 0 9px; }
.quick .ad { width: 250px; max-width: 62vw; height: 30px; padding: 0 10px; border: 0; border-radius: 9px; background: var(--field); color: inherit; font: inherit; outline: 0; user-select: text; -webkit-user-select: text; }
.quick .ad.no { animation: no .28s; }
@keyframes no { 25% { transform: translateX(-4px); } 75% { transform: translateX(4px); } }
.menu { display: flex; flex-direction: column; width: 170px; padding: 6px; border-radius: 13px; animation: quick .14s ease-out; }
.menu button { height: 32px; padding: 0 10px; border-radius: 8px; }
.menu button:hover { background: var(--field); }
.menu button.on { font-weight: 600; }
.quick :focus-visible, .menu :focus-visible { outline: 2px solid var(--ink); outline-offset: 1px; } .quick .ad:focus-visible { outline: 0; }
.phone .quick { height: 50px; } .phone .quick .ib { width: 40px; height: 40px; } .phone .quick .tx, .phone .quick .press { height: 40px; } .phone .quick .ad { font-size: 16px; height: 38px; } .phone .menu button { height: 42px; }
@media (prefers-reduced-motion: reduce) { .quick, .menu { animation: none; } }
@media print { .quick, .menu { display: none; } }`;
  document.head.append(style);

  const blocks = [...main.children], htmls0 = blocks.map(htmlOf);
  adopt(state.design ?? '', blocks);
  blocks.forEach((el, i) => { const origin = origins.get(el); if (origin) origin.html = htmls0[i]; });
  told = source;
  send({ ready: true, design: source });
})();
