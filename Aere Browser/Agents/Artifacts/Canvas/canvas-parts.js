//
//  canvas-parts.js
//  Aere's design canvas: what stands around the frames. The tools, the bar at what is picked, the panel (Look, Layers, Dials),
//  comments, the phone's sheet, menus and notices. Drawn with one pen, like the rest of Aere.
//

(() => {
  const it = canvas, { root, over } = it;
  const paths = {
    arrow: 'M4 3l10.5 5-4.7 1.300L8 14.200z',
    text: 'M4 5V3.500h10V5M9 3.500v11M7 14.500h4',
    frame: 'M5.5 2.500v13M12.5 2.500v13M2.5 5.500h13M2.5 12.500h13',
    note: 'M3.5 3.500h11v7.500l-3.5 3.500h-7.500zM14.5 11H11v3.5',
    pen: 'M3.5 14.500l.8-3.4 8-8 2.6 2.6-8 8zM10.8 4.600l2.6 2.6',
    minus: 'M4 9h10',
    plus: 'M9 3.500v11M3.5 9h11',
    dials: 'M3 5.500h6M12.5 5.500H15M3 12.500h2.500M9 12.500h6M10.7 3.800a1.7 1.7 0 1 0 0 3.4 1.7 1.7 0 0 0 0-3.400M7.2 10.800a1.7 1.7 0 1 0 0 3.4 1.7 1.7 0 0 0 0-3.4',
    x: 'M4.8 4.800l8.4 8.400M13.2 4.800l-8.4 8.4',
    check: 'M3.8 9.500c1.5 1.2 2.5 2.3 3.5 4C9.2 9 11.3 6 14.2 4',
    al: 'M3 4.500h12M3 9h7M3 13.500h10',
    ac: 'M3 4.500h12M5.5 9h7M4 13.500h10',
    ar: 'M3 4.500h12M8 9h7M5 13.500h10',
    down: 'M5 7l4 4 4-4',
    right: 'M7 5l4 4-4 4',
    layers: 'M9 3l6.5 3.200L9 9.4 2.5 6.200zM3 9.400l6 3 6-3',
    share: 'M9 11V2.800M6 5.500l3-3 3 3M4.5 8.500H3.500v6.500h11V8.500h-1',
    more: 'M4 9h.1M9 9h.1M14 9h.1',
    play: 'M6 3.600l8 5.400-8 5.400z',
    comment: 'M3.5 4h11v8h-5.500L6 14.800V12H3.500z',
    trash: 'M4 6h10M7 6V3.800h4V6M5.400 6l.7 8.600h5.800l.7-8.600M7.800 8.400v4.200M10.200 8.400v4.200',
    undo: 'M6.800 4.200L3.500 7.500l3.300 3.300M3.800 7.500h6.400a3.400 3.400 0 0 1 0 6.800H7.500',
    redo: 'M11.200 4.200l3.300 3.300-3.300 3.300M14.200 7.500H7.800a3.400 3.400 0 0 0 0 6.800h2.700',
  };
  const icon = (name, size = 18, weight = 1.6) => {
    const span = make('span', 'ic', { style: `width:${size}px;height:${size}px` });
    span.innerHTML = `<svg viewBox="0 0 18 18" aria-hidden="true"><path d="${paths[name]}" fill="none" stroke="currentColor" stroke-width="${name === 'more' ? 2.6 : weight}" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
    return span;
  };
  it.icon = (name) => icon(name, 16, 1.7);

  // MARK: Ink: a box drawn with one pen line, never quite straight (the same for the same size)

  const noise = (seed) => {
    let s = seed * 2654435761 >>> 0;
    const next = () => { s = Math.imul(s ^ s >>> 15, 2246822519); s = Math.imul(s ^ s >>> 13, 3266489917); return ((s ^= s >>> 16) >>> 0) / 4294967295; };
    const v = Array.from({ length: 128 }, () => next() * 2 - 1);
    return (x) => { const i = Math.floor(x); let t = x - i; t = t * t * (3 - 2 * t); return v[i & 127] * (1 - t) + v[(i + 1) & 127] * t; };
  };
  const outline = (w, h, radius, seed) => {
    const m = 1.4, W = w - 2 * m, H = h - 2 * m, r = Math.min(radius, W / 2, H / 2), n = noise(seed), points = [];
    const sides = [[W - 2 * r, (t) => [m + r + t, m, 0, -1]], [H - 2 * r, (t) => [m + W, m + r + t, 1, 0]], [W - 2 * r, (t) => [m + W - r - t, m + H, 0, 1]], [H - 2 * r, (t) => [m, m + H - r - t, -1, 0]]];
    const corners = [[m + W - r, m + r, -Math.PI / 2], [m + W - r, m + H - r, 0], [m + r, m + H - r, Math.PI / 2], [m + r, m + r, Math.PI]];
    let u = 0;
    const add = (x, y, nx, ny) => { const o = Math.max(-1.1, Math.min(0.4, n(u / 40) * 0.8 - 0.25)); points.push([x + nx * o, y + ny * o]); };
    sides.forEach(([length, at], k) => {
      for (let t = 0; t < length; t += 14) { add(...at(t)); u += 14; }
      const [cx, cy, a] = corners[k];
      for (let t = 0; t < 4; t++) { const b = a + (t / 4) * Math.PI / 2; add(cx + r * Math.cos(b), cy + r * Math.sin(b), Math.cos(b), Math.sin(b)); u += r * 0.39; }
    });
    const q = (v) => v.toFixed(1), mid = (a, b) => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2], first = mid(points.at(-1), points[0]);
    return `M${q(first[0])} ${q(first[1])}` + points.map((p, i) => { const e = mid(p, points[(i + 1) % points.length]); return `Q${q(p[0])} ${q(p[1])} ${q(e[0])} ${q(e[1])}`; }).join('') + 'Z';
  };
  /// Puts the pen line, and with `shadow` the chequered one, behind what is in `el`, and keeps it right when the size changes.
  const ink = (el, { radius = 15, shadow = 3, seed = 7 } = {}) => {
    el.classList.add('ink');
    let size = '';
    const draw = () => {
      const w = el.offsetWidth, h = el.offsetHeight;
      if (!w || !h || size === `${w}x${h}`) return;
      size = `${w}x${h}`;
      const d = outline(w, h, radius, seed);
      el.querySelector(':scope > .pen')?.remove();
      const box = make('span', 'pen');
      box.innerHTML = `<svg width="${w + shadow}" height="${h + shadow}" aria-hidden="true">${shadow ? `<defs><pattern id="ck${seed}" width="3" height="3" patternUnits="userSpaceOnUse"><path d="M0 0h1.5v1.5H0zM1.5 1.5H3V3H1.5z" fill="var(--ink)"/></pattern></defs><path d="${d}" transform="translate(${shadow} ${shadow})" fill="url(#ck${seed})"/>` : ''}<path d="${d}" fill="var(--card)" stroke="var(--ink)" stroke-width="1.8" stroke-linejoin="round"/></svg>`;
      el.prepend(box);
    };
    new ResizeObserver(draw).observe(el);
    return el;
  };

  // MARK: Small parts

  const button = (id, label, inside, act, className = 'ib') => make('button', className, { type: 'button', 'data-id': id, 'aria-label': label, title: className === 'ib' ? label : undefined, onclick: act }, inside);
  /// Changes only what is different, so a part under the pointer isn't made anew while it is used.
  const once = (key, body) => { let last; return Object.assign((...values) => { const now = JSON.stringify(key(...values)); if (now === last) return; last = now; body(...values); }, { forget: () => { last = undefined; } }); };

  const swatches = (id, colours, chosen, pick) => make('div', 'sws', { 'data-id': id }, colours.map((colour) =>
    make('button', 'sw' + (same(colour, chosen) ? ' on' : ''), { type: 'button', 'aria-label': colour, 'data-colour': colour, 'aria-pressed': String(same(colour, chosen)), style: `background:${colour}`, onclick: () => pick(colour) })));
  const probe = make('i');
  const plain = (colour) => { probe.style.color = ''; probe.style.color = colour; return probe.style.color; };
  const same = (a, b) => !!a && !!b && plain(a) === plain(b);
  /// Two that nobody could tell apart as dots.
  const isNear = (a, b) => { const [p, q] = [a, b].map((colour) => plain(colour).match(/[\d.]+/g)?.map(Number) ?? []); return same(a, b) || (p.length > 2 && p.length === q.length && Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]) < 9); };
  const hexOf = (colour) => { const m = plain(colour).match(/^rgba?\((\d+), (\d+), (\d+)/); return m ? '#' + m.slice(1).map((k) => Number(k).toString(16).padStart(2, '0')).join('') : '#000000'; };

  /// A slider whose whole drag is one step.
  const slider = (id, name, low, high, step, value, unit, change, begin, commit) => {
    const shown = make('em', '', {}, `${value}${unit}`);
    const input = make('input', '', { type: 'range', min: String(low), max: String(high), step: String(step), value: String(value), 'aria-label': name, 'data-id': id });
    let isOn = false;
    input.addEventListener('input', () => { if (!isOn || !it.step) { isOn = true; begin(); } shown.textContent = `${Number(input.value)}${unit}`; change(Number(input.value)); });
    input.addEventListener('change', () => { if (isOn) { isOn = false; commit(); } });
    return make('label', 'sl', {}, make('span', '', {}, name, shown), input);
  };

  // MARK: Menus

  let menu = null, zoomPill = null;
  it.closeMenu = () => {
    if (!menu) return false;
    menu.remove();
    menu = null;
    zoomPill?.setAttribute('aria-expanded', 'false');
    return true;
  };
  const showMenu = (x, y, rows, width = 200) => {
    it.closeMenu();
    menu = make('div', 'menu ui', { role: 'menu', style: `width:${width}px` }, rows.filter(Boolean).map((row) => row === '-' ? make('hr') :
      make('button', row.isOn ? 'on' : '', { type: 'button', role: 'menuitem', 'data-id': `menu.${row.id}`, onclick: () => { it.closeMenu(); row.act(); } }, row.icon ? icon(row.icon, 16) : null, make('span', '', {}, row.name), row.key ? make('em', '', {}, row.key) : null)));
    root.append(menu);
    const b = root.getBoundingClientRect(), [w, h] = [menu.offsetWidth, menu.offsetHeight];
    menu.style.left = `${Math.max(8, Math.min(b.width - w - 8, x - b.left))}px`;
    menu.style.top = `${Math.max(8, y - b.top + h > b.height - 8 ? Math.min(b.height - h - 8, y - b.top - h) : y - b.top)}px`;
  };
  it.parts = { button, icon, showMenu };
  const under = (el, rows, width) => { const r = el.getBoundingClientRect(); showMenu(r.left, r.bottom + 6, rows, width ?? Math.max(160, r.width)); };

  const order = (isUp) => { const { frame, el } = it.pick; it.change([frame], () => { if (isUp) el.parentElement.append(el); else el.parentElement.prepend(el); if (it.styleOf(el).position === 'static') it.setStyle(el, { position: 'relative' }); it.setStyle(el, { 'z-index': isUp ? '1' : '0' }); }); };
  it.openMenu = (x, y) => {
    const pick = it.pick;
    if (it.design.isSlides && (!pick || pick.kind === 'frame')) { const frame = it.slideAt(); if (!frame) return; it.setPick({ kind: 'frame', frame }); return showMenu(x, y, it.slideMenu(frame)); }
    if (!pick) return showMenu(x, y, [{ id: 'fit', name: 'Show everything', act: () => it.fit() }, '-', { id: 'frame', name: 'New frame', icon: 'frame', act: () => { const [wx, wy] = it.toWorld(x, y); it.addFrame(wx, wy, 390, 844); } }, { id: 'note', name: 'New note', icon: 'note', act: () => { const [wx, wy] = it.toWorld(x, y); it.addNote(wx, wy); } }]);
    const isThing = pick.kind === 'thing', isFrame = pick.kind === 'frame';
    showMenu(x, y, [
      pick.kind !== 'line' && { id: 'ask', name: 'Ask for a change', act: ask },
      isThing && Page.hasWords(pick.el) && { id: 'type', name: 'Change the words', act: () => it.type(true) },
      isFrame && { id: 'play', name: 'Play from here', act: () => send({ play: { frame: pick.frame.id } }) },
      isFrame && { id: 'rename', name: 'Rename', act: () => it.renameFrame(pick.frame) },
      isFrame && { id: 'zoom', name: 'Show only this', act: () => it.fit(pick.frame) },
      '-',
      pick.kind !== 'line' && { id: 'duplicate', name: 'Duplicate', key: '⌘D', act: it.duplicate },
      isThing && { id: 'front', name: 'Bring to front', act: () => order(true) },
      isThing && { id: 'back', name: 'Send to back', act: () => order(false) },
      { id: 'remove', name: 'Delete', key: '⌫', act: it.remove },
    ]);
  };

  it.renameFrame = (frame) => {
    const part = it.pages.get(frame.id);
    if (!part || !it.canEdit) return;
    const field = make('input', 'rn', { 'aria-label': 'Name', value: frame.name, maxlength: String(Design.most.name) });
    part.name.querySelector('b').replaceWith(field);
    let isOver = false;
    const end = (keeps) => {
      if (isOver) return;
      isOver = true;
      it.field = null;
      const name = Design.line(field.value, Design.most.name);
      part.label = null;
      if (keeps && name && name !== frame.name) it.change([], () => { frame.name = name; });
      it.show(true);
      it.setPick(it.pick);
    };
    field.addEventListener('pointerdown', (event) => event.stopPropagation());
    field.addEventListener('blur', () => end(true));
    field.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Enter') end(true); if (event.key === 'Escape') end(false); });
    field.focus();
    field.select();
    it.field = () => end(true);
  };

  // MARK: At what is picked

  const ask = () => { send({ ask: it.described() }); };
  /// The page's colours. While one thing stays picked they keep their places, whatever it is coloured.
  let offered = { of: null, all: [] };
  const palette = (frame) => {
    const of = it.pick?.el ?? it.pick?.frame ?? frame, all = offered.of === of ? offered.all.slice() : [];
    for (const colour of it.pageOf(frame)?.colours() ?? []) if (!all.some((item) => isNear(item, colour))) all.push(colour);
    offered = { of, all };
    return all;
  };
  /// Which colour of it a person means: a button's and a box's face, anything else's words.
  const faceOf = (el) => { const style = it.styleOf(el), clear = 'rgba(0, 0, 0, 0)'; return !Page.hasWords(el) && !Page.isControl(el) || (Page.isControl(el) && style.backgroundColor !== clear) ? 'background-color' : 'color'; };
  const sizeOf = (el) => Math.round(parseFloat(it.styleOf(el).fontSize) * 10) / 10;
  const isDrawing = (el) => Page.pictures.has(el.localName === 'svg' ? 'svg' : el.tagName);
  const recolour = (name, colour) => { const { el, frame } = it.pick; it.change([frame], () => it.setStyle(el, name === 'background-color' ? { 'background-color': colour, 'background-image': it.styleOf(el).backgroundImage.includes('gradient') ? 'none' : null } : { [name]: colour })); };
  const resize = (by) => { const size = sizeOf(it.pick.el); it.restyle({ 'font-size': `${Math.max(6, Math.round(Math.max(1, size * 0.06)) * by + Math.round(size))}px` }); };

  const quick = make('div', 'quick ui', { role: 'toolbar', 'aria-label': 'Change it' });
  const deleteButton = () => button('delete', 'Delete', icon('trash', 16), () => it.remove(), 'ib danger');
  const stepBack = () => { it.finish(); it.undo(); };
  const stepForward = () => { it.finish(); it.redo(); };
  const drawQuick = once(
    (pick, colours) => [pick.kind, pick.kind === 'thing' ? Page.selector(pick.el) : pick.note?.id ?? pick.frame?.id ?? pick.line?.id, pick.kind === 'thing' ? [sizeOf(pick.el), it.styleOf(pick.el).getPropertyValue(faceOf(pick.el)), colours, Page.hasWords(pick.el)] : null],
    (pick, colours) => {
      if (pick.kind !== 'thing') {
        const parts = [];
        if (pick.kind === 'note') parts.push(button('note.type', 'Change the words', icon('text', 16), () => { if (it.pick?.kind === 'note') it.typeNote(it.pick.note); }));
        if (pick.kind !== 'line') parts.push(button('panel', 'Everything else', icon('dials', 17, 1.5), () => it.openPanel('look')));
        parts.push(deleteButton());
        quick.replaceChildren(...parts);
        return;
      }
      const { el } = pick, hasWords = Page.hasWords(el) || Page.isControl(el), face = faceOf(el);
      quick.replaceChildren(...[
        ...(hasWords ? [button('smaller', 'Smaller', icon('minus', 15), () => resize(-1)), make('b', 'n', {}, String(Math.round(sizeOf(el)))), button('bigger', 'Bigger', icon('plus', 15), () => resize(1)), make('i', 'sep')] : []),
        ...(isDrawing(el) ? [] : [swatches('quick.colours', colours.slice(0, 5), it.styleOf(el).getPropertyValue(face), (colour) => recolour(face, colour)), make('i', 'sep')]),
        button('ask', 'Ask for a change', 'Ask', ask, 'press'),
        button('panel', 'Everything else', icon('dials', 17, 1.5), () => it.openPanel('look')),
        make('i', 'sep'),
        deleteButton(),
      ]);
    },
  );

  // MARK: The panel

  let shown = null;
  const panel = make('aside', 'panel ui', { 'aria-label': 'Look' }), tabs = make('div', 'tabs', { role: 'tablist' }), inside = make('div', 'in');
  panel.append(tabs, inside);
  it.openPanel = (name) => { shown = name; it.inset = name && !it.isPhone ? 276 : 0; root.classList.toggle('open', !!name); if (it.isFitted) it.fit(); send({ panel: name }); it.draw(); };
  const drawTabs = once((name) => name, (name) => tabs.replaceChildren(
    ...[['look', 'Look'], ['layers', 'Layers'], ['dials', 'Dials']].map(([id, label]) => {
      const tab = button(`panel.${id}`, label, label, () => it.openPanel(id), 'tab' + (id === name ? ' on' : ''));
      tab.setAttribute('role', 'tab');
      tab.setAttribute('aria-selected', String(id === name));
      if (id === name) tab.insertAdjacentHTML('beforeend', '<svg class="under" viewBox="0 0 100 6" preserveAspectRatio="none" aria-hidden="true"><path d="M1 3.6C24 1.8 52 4.2 99 1.9" vector-effect="non-scaling-stroke"/></svg>');
      return tab;
    }), make('i', 'gap'), button('panel.close', 'Close', icon('x', 15), () => it.openPanel(null))));

  const more = (id, chosen, pick) => {
    const field = make('input', '', { type: 'color', 'aria-label': 'Another colour', 'data-id': id, value: hexOf(chosen || '#000') });
    field.addEventListener('change', () => pick(field.value));
    return make('label', 'sw mre', { title: 'Another colour' }, icon('plus', 13), field);
  };
  const colourRow = (id, label, property, pick, colours) => {
    const chosen = it.styleOf(pick.el).getPropertyValue(property), row = swatches(id, colours.slice(0, 7), chosen, (colour) => recolour(property, colour));
    row.append(more(`${id}.more`, chosen, (colour) => recolour(property, colour)));
    return [make('div', 'lb', {}, label), row];
  };
  const styleSlider = (id, label, low, high, value, unit, write, step = 1) => slider(id, label, low, high, step, value, unit, (now) => { write(now); it.draw(); }, () => it.begin([it.pick.frame]), () => it.commit());

  // As a page writes a link: from where its own file is.
  const fileAt = (address, from) => { try { return decodeURIComponent(new URL(address, `http://design/${encodeURI(from)}`).pathname.slice(1)); } catch { return ''; } };
  const goesTo = (el, from) => { const to = el.getAttribute('data-goes-to') ?? el.closest('a[href]')?.getAttribute('href') ?? ''; return to ? it.design.frames.find((frame) => frame !== from && frame.file === fileAt(to, from.file)) ?? null : null; };
  const setGoesTo = (el, from, frame) => {
    const link = el.closest('a[href]'), to = frame && '../'.repeat(from.file.split('/').length - 1) + encodeURI(frame.file);
    if (link) { link.setAttribute('href', to ?? '#'); link.removeAttribute('data-goes-to'); }
    else if (to) el.setAttribute('data-goes-to', to);
    else el.removeAttribute('data-goes-to');
  };

  /// `field` holds the words of `el`: all that is typed in it is one step.
  const typesInto = (field, frame, el) => {
    const begin = () => { const words = it.beginWords(frame, el); it.field = end; return words; }, end = () => { if (it.field !== end) return; it.field = null; it.endWords(); };
    field.addEventListener('focus', () => { field.value = begin(); });
    field.addEventListener('input', () => { if (it.field !== end) begin(); it.setWords(el, field.value); });
    field.addEventListener('blur', end);
  };
  /// What is in `field` counts when it is left.
  const writes = (field, write) => {
    const end = () => { it.field = null; write(); };
    field.addEventListener('change', write);
    field.addEventListener('focus', () => { it.field = end; });
    field.addEventListener('blur', () => { if (it.field === end) it.field = null; });
  };
  /// `field` holds a note's words: all that is typed in it is one step.
  const typesIntoNote = (field, note) => {
    const begin = () => { if (it.field === end) return; it.begin([]); it.field = end; };
    const end = () => { if (it.field !== end) return; it.field = null; it.commit(); };
    field.addEventListener('focus', begin);
    field.addEventListener('input', () => {
      if (it.field !== end) begin();
      const now = it.design.notes.find((item) => item.id === note.id);
      if (now) now.text = field.value;
      const el = it.notes.get(note.id);
      if (el && !el.classList.contains('typing')) el.firstChild.textContent = field.value;
    });
    field.addEventListener('blur', end);
  };

  const drawThing = (pick) => {
    const { el, frame } = pick, style = it.styleOf(el), hasWords = Page.hasWords(el), isControl = Page.isControl(el), colours = palette(frame);
    const parts = [make('div', 'who', {}, Page.kind(el))];
    if (hasWords) {
      const words = make('textarea', 'wt', { rows: '3', 'aria-label': 'Words', 'data-id': 'words' });
      words.value = Page.text(el).replace(/[ \t\r\f]*\n[ \t\r\f]*/g, el.querySelector('br') ? '\n' : ' ').trim();
      typesInto(words, frame, el);
      words.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Escape') words.blur(); });
      parts.push(words);
    }
    if (hasWords || isControl) {
      const align = { left: 'left', start: 'left', center: 'center', right: 'right', end: 'right' }[style.textAlign] ?? 'left';
      const weights = [['400', 'Regular'], ['500', 'Medium'], ['600', 'Semibold'], ['700', 'Bold'], ['800', 'Heavy']], weight = weights.find(([value]) => value === style.fontWeight)?.[1] ?? style.fontWeight;
      const pop = button('weight', 'Weight', [make('span', '', {}, weight), icon('down', 13, 1.8)], () => under(pop, weights.map(([value, name]) => ({ id: `weight.${value}`, name, isOn: value === style.fontWeight, act: () => it.restyle({ 'font-weight': value }) }))), 'pp');
      parts.push(make('div', 'two', {}, pop, make('span', 'seg', { role: 'group', 'aria-label': 'Side' }, [['left', 'al', 'Left'], ['center', 'ac', 'Middle'], ['right', 'ar', 'Right']].map(([value, picture, label]) =>
        button(`align.${value}`, label, icon(picture, 16), () => it.restyle({ 'text-align': value }), align === value ? 'on' : '')))));
      const size = Math.round(parseFloat(style.fontSize));
      parts.push(styleSlider('size', 'Size', 8, Math.max(120, size), size, '', (now) => it.setStyle(el, { 'font-size': `${now}px` })));
    }
    const start = it.sizeStart(el), wide = Math.round(start.width), tall = Math.round(start.height);
    parts.push(styleSlider('width', 'Width', 8, Math.max(frame.width, wide), wide, '', (now) => it.sizeTo(el, start, now, start.height)));
    if (!hasWords || isControl) if (!start.ratio) parts.push(styleSlider('height', 'Height', 8, Math.max(600, tall), tall, '', (now) => it.setStyle(el, { height: `${now}px` })));
    if (!isDrawing(el) || el.localName !== 'svg') parts.push(styleSlider('corners', 'Corners', 0, 60, Math.min(60, Math.round(parseFloat(style.borderTopLeftRadius) || 0)), '', (now) => it.setStyle(el, { 'border-radius': `${now}px` })));
    if (hasWords || isControl) parts.push(...colourRow('colour', 'Colour', 'color', pick, colours));
    if (!isDrawing(el)) parts.push(...colourRow('fill', 'Behind it', 'background-color', pick, colours));
    const to = goesTo(el, frame), others = it.design.frames.filter((item) => item !== frame);
    if (others.length || to) {
      const pop = button('goesTo', 'Goes to', [make('span', '', {}, to ? it.nameOf(to) : 'Nowhere'), icon('down', 13, 1.8)], () => under(pop, [{ id: 'goesTo.none', name: 'Nowhere', isOn: !to, act: () => it.change([frame], () => setGoesTo(el, frame, null)) }, '-', ...others.map((item) => ({ id: `goesTo.${item.id}`, name: it.nameOf(item), isOn: item === to, act: () => it.change([frame], () => setGoesTo(el, frame, item)) }))]), 'pp wide');
      parts.push(make('div', 'lb', {}, 'Goes to'), pop);
    }
    return parts;
  };

  const drawNoteLook = (pick) => {
    const note = pick.note, el = it.notes.get(note.id);
    const words = make('textarea', 'wt', { rows: '4', 'aria-label': 'Words', 'data-id': 'words' });
    words.value = note.text;
    typesIntoNote(words, note);
    words.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Escape') words.blur(); });
    const size = (name, label, low, high) => slider(`note.${name}`, label, low, high, 1, note[name], '', (now) => { note[name] = now; if (el) el.style[name] = `${now}px`; it.draw(); }, () => it.begin([]), () => it.commit());
    return [make('div', 'who', {}, 'Note'), words, size('width', 'Width', 80, Math.max(600, note.width)), size('height', 'Height', 60, Math.max(600, note.height))];
  };

  const drawFrameLook = (pick) => {
    const { frame } = pick, sizes = [['Phone', 390, 844], ['Tablet', 820, 1180], ['Computer', 1280, 800]];
    const set = (width, height) => it.change([], () => { [frame.width, frame.height] = [width, height]; });
    const name = make('input', 'wt', { 'aria-label': 'Name', 'data-id': 'frame.name', value: frame.name, maxlength: String(Design.most.name) });
    writes(name, () => { const next = Design.line(name.value, Design.most.name); if (next && next !== frame.name) it.change([], () => { frame.name = next; }); });
    name.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Enter' || event.key === 'Escape') name.blur(); });
    const side = (id, label, value, put) => { const field = make('input', 'wt', { type: 'number', min: '40', max: String(Design.most.side), 'aria-label': label, 'data-id': id, value: String(value) }); writes(field, () => { const now = Math.round(Number(field.value)); if (now === value) return; if (now >= 40 && now <= Design.most.side) put(now); else field.value = String(value); }); field.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Enter' || event.key === 'Escape') field.blur(); }); return make('label', 'nu', {}, label, field); };
    const ground = it.pageOf(frame)?.body, colours = palette(frame);
    const parts = [make('div', 'who', {}, it.design.isSlides ? it.nameOf(frame) : 'Frame'), name, ...it.design.isSlides ? [] : [make('div', 'two', {}, side('frame.width', 'Width', frame.width, (now) => set(now, frame.height)), side('frame.height', 'Height', it.heightOf(frame), (now) => set(frame.width, now))),
      make('div', 'chips', {}, sizes.map(([label, width, height]) => button(`frame.${label.toLowerCase()}`, label, label, () => set(width, height), 'chip' + (frame.width === width && frame.height === height ? ' on' : ''))),
        button('frame.fit', 'As tall as its page', 'Whole page', () => { it.pages.get(frame.id).measured = null; it.pages.get(frame.id).shown = null; set(frame.width, null); it.show(); }, 'chip' + (frame.height === null ? ' on' : '')))]];
    if (ground) {
      const chosen = it.styleOf(ground).backgroundColor, put = (colour) => it.change([frame], () => it.setStyle(ground, { 'background-color': colour, 'background-image': 'none' })), row = swatches('ground', colours.slice(0, 7), chosen, put);
      row.append(more('ground.more', chosen, put));
      parts.push(make('div', 'lb', {}, 'Paper'), row);
    }
    return parts;
  };

  const drawLayers = () => (it.design.isSlides ? [it.slideAt()].filter(Boolean) : it.design.frames).flatMap((frame) => {
    const isOn = it.pick?.kind === 'frame' && it.pick.frame.id === frame.id;
    return [button(`layer.${frame.id}`, it.nameOf(frame), it.nameOf(frame), () => it.setPick({ kind: 'frame', frame }), 'lay fh' + (isOn ? ' on' : '')),
      ...(it.pageOf(frame)?.layers() ?? []).map(({ el, depth, name }) => { const row = button('layer', name, name, () => it.setPick({ kind: 'thing', frame, el }), 'lay' + (it.pick?.el === el ? ' on' : '')); row.style.paddingLeft = `${22 + depth * 14}px`; return row; })];
  });

  const drawDials = () => {
    if (!it.design.dials.length) return [make('p', 'none', {}, 'No dials yet')];
    return it.design.dials.flatMap((dial) => {
      const id = `dial.${dial.id}`, set = (value) => it.change([], () => it.setDial(dial, value));
      if (dial.kind === 'range') return [slider(id, dial.name, dial.min, dial.max, dial.step, dial.value, '', (now) => it.setDial(dial, now), () => it.begin([]), () => it.commit())];
      if (dial.kind === 'switch') return [make('div', 'two', {}, make('span', '', {}, dial.name), make('button', 'tg' + (dial.value ? ' on' : ''), { type: 'button', role: 'switch', 'aria-checked': String(dial.value), 'aria-label': dial.name, 'data-id': id, onclick: () => set(!dial.value) }, make('i')))];
      if (dial.kind === 'choice') return [make('div', 'lb', {}, dial.name), make('div', 'chips', { 'data-id': id }, dial.options.map((option) => button(`${id}.${option}`, option, option, () => set(option), 'chip' + (option === dial.value ? ' on' : ''))))];
      const row = swatches(id, dial.options.length ? dial.options : [dial.value], dial.value, set);
      row.append(more(`${id}.more`, dial.value, set));
      return [make('div', 'lb', {}, dial.name), row];
    });
  };

  // Drawn anew only when what it shows has changed, and never under a slider or a field that is in use.
  const drawPanel = once((name, version) => [name, version], (name) => {
    const pick = it.pick, top = inside.scrollTop;
    panel.setAttribute('aria-label', { look: 'Look', layers: 'Layers', dials: 'Dials' }[name]);
    inside.className = 'in ' + name;
    inside.replaceChildren(...(name === 'layers' ? drawLayers() : name === 'dials' ? drawDials() : pick?.kind === 'thing' ? drawThing(pick) : pick?.kind === 'note' ? drawNoteLook(pick) : pick?.kind === 'frame' ? drawFrameLook(pick) : [make('p', 'none', {}, pick?.kind === 'line' ? 'Line' : 'Nothing picked')]));
    inside.scrollTop = top;
  });
  let version = 0, seen = null;
  /// The app takes what there is while the person writes in a field: it counts so far, and the field stays under their hands.
  let held = null;
  const flush = () => { const el = it.field && document.activeElement; it.finish(); it.flush(); if (el && root.contains(el)) held = { el, undone: it.next.length }; else if (held?.el !== document.activeElement) held = null; };
  root.addEventListener('focusout', (event) => { if (held?.el === event.target) { held = null; it.draw(); } });
  const versionOf = () => {
    const isUsed = panel.contains(document.activeElement) && ['TEXTAREA', 'INPUT'].includes(document.activeElement.tagName) && it.step;
    if (isUsed || it.step || (held && held.el === document.activeElement && held.undone === it.next.length)) return version;
    const now = [it.loads, it.pick?.el ?? it.pick?.frame ?? it.pick?.note, it.past.length, it.next.length, it.past.at(-1), it.pages.size, [...it.pages.values()].map((part) => part.shown?.length).join()];
    if (!seen || now.some((value, k) => value !== seen[k])) { seen = now; version++; }
    return version;
  };

  // MARK: Comments

  const pins = new Map();
  let draftEl = null;
  const placeOf = (comment) => {
    const frame = it.frame(comment.frame);
    if (!frame || (it.design.isSlides && frame.id !== it.slide)) return null;
    const el = comment.selector ? it.pageOf(frame)?.find(comment.selector) : null;
    const r = el ? it.rectOf(frame, el) : it.rectOfPick({ kind: 'frame', frame });
    const at = (comment.selector && !el ? comment.on : null) ?? comment.at ?? [0.5, 0.5];
    return [r.left + r.width * at[0], r.top + r.height * at[1]];
  };
  const put = (el, place) => { const b = root.getBoundingClientRect(); el.hidden = !place; if (!place) return; el.style.left = `${place[0]}px`; el.style.top = `${place[1]}px`; el.classList.toggle('l', place[0] + 310 > b.width - it.inset); el.classList.toggle('u', place[1] + 190 > b.height); };
  const said = (who, text) => make('p', '', {}, make('b', '', {}, who), make('span', '', {}, text));
  const threadIn = (comment) => [said('You', comment.text),
    comment.answer ? said(comment.by || 'Agent', comment.answer) : comment.state === 'sent' ? Object.assign(make('p', 'wv', { 'aria-label': 'Working' }), { innerHTML: it.wave }) : comment.problem ? make('p', 'pr', {}, comment.problem) : null,
    make('div', 'ta', {}, comment.state === 'open' ? button('comment.send', 'Send', 'Send', () => send({ comment: { send: comment.id } }), 'press') : null,
      button('comment.resolve', 'Resolve', [icon('check', 15, 1.9), 'Resolve'], () => { it.openComment = null; send({ comment: { resolve: comment.id } }); it.draw(); }, 'press soft'))];
  /// What is written in a new comment: the words, and the two buttons. On a phone Return begins a line.
  const writing = () => {
    const field = make('textarea', it.isPhone ? 'wt' : '', { rows: '2', 'aria-label': 'Comment', 'data-id': 'comment.words', placeholder: 'What should change?', maxlength: '2000' });
    const cancel = () => { it.draft = null; it.draw(); }, go = () => { const text = field.value.trim(); if (!text) return field.focus(); send({ comment: { ...it.draft, text } }); it.draft = null; if (it.isPhone) it.setTool('select'); it.draw(); };
    field.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Escape') cancel(); if (event.key === 'Enter' && !event.shiftKey && !event.isComposing && !it.isPhone) { event.preventDefault(); go(); } });
    return { field, parts: [field, make('div', 'ta', {}, button('comment.cancel', 'Cancel', 'Cancel', cancel, 'press soft'), button('comment.go', 'Send', 'Send', go, 'press'))] };
  };
  const drawComments = () => {
    for (const [id, pin] of pins) if (!it.comments.some((comment) => comment.id === id)) { pin.el.remove(); pins.delete(id); }
    for (const comment of it.comments) {
      let pin = pins.get(comment.id);
      if (!pin) { pin = { el: make('div', 'pin ui') }; pins.set(comment.id, pin); over.append(pin.el); }
      const isOpen = it.openComment === comment.id && !it.isPhone, now = JSON.stringify([comment, isOpen]);
      if (pin.now !== now) {
        pin.now = now;
        pin.el.replaceChildren(...[button(`pin.${comment.number}`, `Comment ${comment.number}`, String(comment.number), () => { it.draft = null; if (it.isPhone) it.setPick(null); it.openComment = isOpen ? null : comment.id; it.draw(); }, 'pn' + (comment.answer ? ' dn' : '')), isOpen ? make('div', 'th', {}, ...threadIn(comment)) : null].filter(Boolean));
        pin.el.classList.toggle('top', isOpen);
      }
      put(pin.el, placeOf(comment));
    }
    if (!it.draft) { draftEl?.remove(); draftEl = null; return; }
    if (!draftEl || draftEl.draft !== it.draft) {
      draftEl?.remove();
      const draft = it.draft, { field, parts } = it.isPhone ? {} : writing();
      draftEl = make('div', 'pin ui top', {}, make('span', 'pn'), parts && make('div', 'th', {}, ...parts));
      draftEl.draft = draft;
      over.append(draftEl);
      put(draftEl, placeOf(draft));
      field?.focus({ preventScroll: true });
    }
    put(draftEl, placeOf(it.draft));
  };

  // MARK: The phone's sheet

  const sheet = make('div', 'sheet ui', { role: 'dialog' }), sheetIn = make('div', 'shin');
  sheet.append(sheetIn);
  const drawSheet = once((pick, version) => [pick.kind, pick.kind === 'thing' ? Page.selector(pick.el) : pick.kind === 'note' ? pick.note.id : pick.kind === 'line' ? pick.line.id : pick.frame.id, version], (pick) => {
    const { frame, el } = pick, isThing = pick.kind === 'thing', isNote = pick.kind === 'note', isLine = pick.kind === 'line', name = isLine ? 'Line' : it.described(pick).name, parts = [];
    sheet.setAttribute('aria-label', name);
    const undo = button('sheet.undo', 'Undo', icon('undo', 20, 1.75), stepBack, 'ib');
    const redo = button('sheet.redo', 'Redo', icon('redo', 20, 1.75), stepForward, 'ib');
    undo.disabled = !it.past.length;
    redo.disabled = !it.next.length;
    parts.push(make('div', 'sht', {}, make('b', '', {}, name), make('span', 'sht-acts', {}, undo, redo,
      button('sheet.remove', 'Delete', icon('trash', 20, 1.75), () => it.remove(), 'ib danger'),
      button('sheet.done', 'Done', icon('check', 22, 1.9), () => it.setPick(null)))));
    if (isThing) {
      const hasWords = Page.hasWords(el), style = it.styleOf(el);
      if (hasWords) {
        const words = make('textarea', 'wt', { rows: '1', 'aria-label': 'Words', 'data-id': 'words' });
        words.value = Page.words(el, 2000);
        typesInto(words, frame, el);
        parts.push(words);
      }
      const start = it.sizeStart(el);
      if (hasWords || Page.isControl(el)) { const size = Math.round(parseFloat(style.fontSize)); parts.push(styleSlider('size', 'Size', 8, Math.max(it.design.isSlides ? 240 : 100, size), size, '', (now) => it.setStyle(el, { 'font-size': `${now}px` }))); }
      else parts.push(styleSlider('width', 'Width', 8, Math.max(frame.width, Math.round(start.width)), Math.round(start.width), '', (now) => it.sizeTo(el, start, now, start.height)));
      if (!isDrawing(el)) { const face = faceOf(el); parts.push(swatches('sheet.colours', palette(frame).slice(0, 6), style.getPropertyValue(face), (colour) => recolour(face, colour))); }
    } else if (isNote) {
      const words = make('textarea', 'wt', { rows: '1', 'aria-label': 'Words', 'data-id': 'words' });
      words.value = pick.note.text;
      typesIntoNote(words, pick.note);
      words.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Escape') words.blur(); });
      parts.push(words);
    } else if (pick.kind === 'frame') parts.push(...(it.design.dials.length ? drawDials() : []), ...(it.design.isSlides ? [make('div', 'chips', {}, button('sheet.duplicate', 'Duplicate', 'Duplicate', it.duplicate, 'chip'))] : []));
    if (!isLine) {
      const field = make('textarea', '', { rows: '1', 'aria-label': 'Ask for a change', 'data-id': 'sheet.ask', placeholder: `Ask about ${isThing ? Page.kind(el).toLowerCase() : isNote ? 'note' : it.nameOf(frame)}` });
      parts.push(make('div', 'askr', {}, field, button('sheet.send', 'Send', '↑', () => { const text = field.value.trim(); if (text) { send({ ask: { ...it.described(), text } }); field.value = ''; field.blur(); } }, 'go')));
    }
    sheetIn.replaceChildren(...parts);
  });

  // (Its words stay when the pin is put somewhere else.)
  const drawDraft = once(() => 1, () => {
    sheet.setAttribute('aria-label', 'Comment');
    const { field, parts } = writing();
    sheetIn.replaceChildren(...parts);
    field.focus({ preventScroll: true });
  });
  const drawThread = once((comment) => [JSON.stringify(comment)], (comment) => {
    sheet.setAttribute('aria-label', `Comment ${comment.number}`);
    sheetIn.replaceChildren(make('div', 'sht', {}, make('b', '', {}, `Comment ${comment.number}`), button('sheet.done', 'Done', icon('check', 22, 1.9), () => { it.openComment = null; it.draw(); })), make('div', 'th', {}, ...threadIn(comment)));
  });

  // MARK: The floating tool dock + standalone zoom pill (a26)

  /// The frame in the middle of the screen, or the one closest to it.
  it.nearestFrame = () => {
    if (it.design.isSlides) return it.slideAt();
    const middle = [(root.clientWidth - it.inset) / 2, root.clientHeight / 2];
    const far = (frame) => { const r = it.rectOfPick({ kind: 'frame', frame }); return Math.hypot(Math.max(r.left - middle[0], 0, middle[0] - r.left - r.width), Math.max(r.top - middle[1], 0, middle[1] - r.top - r.height)); };
    return it.design.frames.reduce((best, frame) => !best || far(frame) < far(best) ? frame : best, null);
  };

  const glyph = (d, filled = false) => {
    const span = make('span', 'ic' + (filled ? ' filled' : ''));
    span.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${d}" fill="${filled ? 'currentColor' : 'none'}" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
    return span;
  };
  const tools = [
    { id: 'select', label: 'Interact / Select', d: 'M6.5 4.2L17.5 11.4 11.8 12.6 9.3 18.2Z', filled: true, run: () => { it.setMode('interact'); if (it.tool !== 'select') it.setTool('select'); } },
    { id: 'hand', label: 'Pan', d: 'M8.5 13V6.5C8.5 5.2 10.5 5.2 10.5 6.5V11M10.5 10.5V5.2C10.5 3.9 12.7 3.9 12.7 5.2V11M12.7 10.8V6.2C12.7 4.9 14.9 4.9 14.9 6.2V11.5M14.9 11.2V8.2C14.9 7 17 7 17 8.4V14.5C17 18 14.8 20 11.8 20 9.1 20 7.6 18.2 5.4 14.6 4.6 13.3 6.2 11.8 7.5 12.8L8.5 13.6', run: () => it.setTool('hand') },
    { id: 'text', label: 'Text', d: 'M5.5 6.5V5H18.5V6.5M12 5V19M9 19H15', run: () => it.setTool('text') },
    { id: 'frame', label: 'Frame', d: 'M8.5 4V20M15.5 4V20M4 8.5H20M4 15.5H20', run: () => it.setTool('frame') },
    { id: 'note', label: 'Note', d: 'M5.5 4.5H18.5V15L14.5 19.5H5.5ZM18.5 15H14.5V19.5', run: () => it.setTool('note') },
    { id: 'pen', label: 'Pen', d: 'M5 19L6.3 14.8 15.8 5.3 18.7 8.2 9.2 17.7ZM13.8 7.3L16.7 10.2', run: () => it.setTool('pen') },
    { id: 'comment', label: 'Comment', d: 'M5.5 12A6.8 6.8 0 1 1 12.3 18.8H6.2L5.5 15.2Z', run: () => it.setTool('comment') },
  ];
  const dock = make('div', 'bottom-dock ui', { role: 'toolbar', 'aria-label': 'Canvas tools' });
  const [undoButton, redoButton] = [
    { id: 'undo', label: 'Undo', d: 'M9 14L4 9l5-5M4 9h10a6 6 0 0 1 0 12h-2', run: stepBack },
    { id: 'redo', label: 'Redo', d: 'M15 14l5-5-5-5M20 9H10a6 6 0 0 0 0 12h2', run: stepForward },
  ].map((entry) => make('button', 'hist-btn', {
    type: 'button', 'data-id': entry.id, 'aria-label': entry.label, title: entry.label,
    onclick: (event) => { event.stopPropagation(); it.closeMenu(); entry.run(); },
  }, glyph(entry.d)));
  const historySep = make('i', 'sep');
  dock.append(undoButton, redoButton, historySep);
  const toolBadge = make('span', 't-badge', { hidden: true });
  const dockTools = tools.map((entry) => {
    const el = make('button', 'tool-btn', {
      type: 'button', 'data-id': `tool.${entry.id}`, 'aria-label': entry.label, title: entry.label, 'aria-pressed': 'false',
      onclick: (event) => { event.stopPropagation(); it.closeMenu(); entry.run(); },
    }, glyph(entry.d, entry.filled));
    if (entry.id === 'comment') el.append(toolBadge);
    dock.append(el);
    return { ...entry, el };
  });
  const zoomText = make('span', 'zp', {}, '100%');
  zoomPill = make('button', 'zoom-pill ui', { type: 'button', 'data-id': 'zoom.pill', 'aria-label': 'Zoom 100%', 'aria-haspopup': 'menu', 'aria-expanded': 'false' }, zoomText, glyph('M6 9.5L12 15.5 18 9.5'));
  zoomPill.addEventListener('click', (event) => {
    event.stopPropagation();
    const wasOpen = zoomPill.getAttribute('aria-expanded') === 'true';
    it.closeMenu();
    if (wasOpen) return;
    const rows = [
      { id: 'zoom.fit', name: 'Fit all', key: it.zoomText(), isOn: it.isFitted, act: () => it.fit() },
      ...[0.5, 1, 2].map((level) => ({
        id: `zoom.${Math.round(level * 100)}`,
        name: it.zoomText(level),
        isOn: !it.isFitted && Math.abs(it.zoom - level) < 0.005,
        act: () => it.zoomTo(level),
      })),
    ];
    const r = zoomPill.getBoundingClientRect();
    showMenu(r.right, r.top - 6, rows, 168);
    zoomPill.setAttribute('aria-expanded', 'true');
  });
  root.append(dock, zoomPill);
  dock.hidden = true;
  zoomPill.hidden = true;
  let dockHolds = [false, false];
  const syncDock = () => {
    const [isSheet, isTyping] = dockHolds;
    const hasFrames = it.design.frames.length > 0, hasHistory = it.past.length > 0 || it.next.length > 0, hidePhone = it.isPhone && (isSheet || isTyping);
    const hideTools = !hasFrames || it.design.isSlides;
    root.classList.toggle('tight-dock', root.clientWidth - it.inset < 650);
    dock.hidden = it.isStill || hidePhone || (!hasFrames && !hasHistory) || (it.design.isSlides && !it.canEdit && !hasHistory);
    zoomPill.hidden = it.isStill || !hasFrames || hidePhone;
    const canUndo = it.past.length > 0, canRedo = it.next.length > 0, swap = it.isPhone && !canUndo && canRedo;
    undoButton.disabled = !canUndo;
    redoButton.disabled = !canRedo;
    undoButton.setAttribute('aria-disabled', String(!canUndo));
    redoButton.setAttribute('aria-disabled', String(!canRedo));
    undoButton.hidden = swap;
    redoButton.hidden = it.isPhone && !swap;
    historySep.hidden = hideTools;
    for (const entry of dockTools) {
      const active = entry.id === 'select' ? (it.mode !== 'comment' && it.tool === 'select')
        : entry.id === 'comment' ? (it.mode === 'comment' || it.tool === 'comment')
        : it.tool === entry.id;
      entry.el.setAttribute('aria-pressed', String(active));
      entry.el.hidden = hideTools || (!it.canEdit && !['select', 'hand', 'comment'].includes(entry.id));
    }
    const count = it.comments?.length ?? 0;
    toolBadge.hidden = count <= 0;
    toolBadge.textContent = count > 99 ? '99+' : String(count);
    const label = `Zoom ${it.zoomText()}`;
    zoomText.textContent = it.zoomText();
    zoomPill.setAttribute('aria-label', label);
    zoomPill.title = label;
  };
  it.syncDock = syncDock;

  // MARK: Notices

  const toast = make('div', 'toast ui', { role: 'status' });
  let toastTimer = 0;
  it.say = (text, isUndo = false) => {
    clearTimeout(toastTimer);
    toast.replaceChildren(make('span', '', {}, text), ...(isUndo ? [button('toast.undo', 'Undo', 'Undo', () => { toast.remove(); send({ undoAgent: true }); }, '')] : []));
    root.append(toast);
    toastTimer = setTimeout(() => toast.remove(), 5200);
  };

  // MARK: Drawing it all

  let inSight = null, aside = null, tall = {};
  /// A phone's keyboard is up for a field here: the app makes this page shorter for it; where it doesn't, the browser says how much is left.
  const isCramped = () => {
    const field = document.activeElement;
    tall = { width: innerWidth, height: tall.width === innerWidth ? Math.max(tall.height, innerHeight) : innerHeight };
    it.isCramped = it.isPhone && !!field?.matches('textarea') && root.contains(field) && tall.height - Math.min(innerHeight, window.visualViewport?.height ?? innerHeight) > 150;
    return it.isCramped;
  };
  window.visualViewport?.addEventListener('resize', () => { if (it.isPhone) it.draw(); });
  const mark = make('div', 'mark'), hover = make('div', 'mark hov'), words = make('div', 'words'), guides = make('div', 'guides'), rubber = make('div', 'rubber');
  for (const corner of ['tl', 'tr', 'bl', 'br']) mark.append(make('i', corner, { 'data-handle': corner }));
  over.append(guides, hover, mark, words, rubber);
  const fit = (el, r, out = 0) => { el.hidden = !r; if (r) el.style.cssText = `left:${r.left - out}px;top:${r.top - out}px;width:${r.width + out * 2}px;height:${r.height + out * 2}px`; };

  it.changed(() => {
    const pick = it.pick, typing = it.typing, isTool = it.tool !== 'select', r = pick && it.rectOfPick(pick), box = root.getBoundingClientRect();
    if (pick?.kind === 'thing' && !pick.el.isConnected) return it.setPick(null);
    root.classList.toggle('typing', !!typing);
    root.classList.toggle('far', it.zoom < 0.25);  // (names alone stand over small frames)
    // (Where the panel leaves too little room beside it, it stays narrow.)
    const isNarrow = !!it.inset && box.width - it.inset - it.strip() < 420;
    root.classList.toggle('narrow', isNarrow);
    fit(mark, r, pick?.kind === 'thing' ? 4 : 1);
    mark.classList.toggle('bare', pick?.kind === 'line' || !!typing || (it.design.isSlides && pick?.kind === 'frame'));
    fit(hover, it.hover && it.rectOfPick(it.hover), 3);
    fit(rubber, it.rubber && { left: it.x + it.rubber[0] * it.zoom, top: it.y + it.rubber[1] * it.zoom, width: it.rubber[2] * it.zoom, height: it.rubber[3] * it.zoom });
    guides.replaceChildren(...it.guides.map((line) => make('i', '', { style: line.x !== undefined ? `left:${it.x + line.x * it.zoom}px;top:0;bottom:0;width:1px` : `top:${it.y + line.y * it.zoom}px;left:0;right:0;height:1px` })));

    // Typing: the selection and the caret, over the page.
    if (typing) {
      const { frame } = typing.pick, at = (q) => ({ left: it.x + (frame.x + q.left) * it.zoom, top: it.y + (frame.y + q.top) * it.zoom, width: q.width * it.zoom, height: q.height * it.zoom });
      const marks = typing.rects(), caret = marks.length ? null : typing.caret(typing.focus);
      words.replaceChildren(...marks.map((q) => { const p = at(q); return make('i', 'se', { style: `left:${p.left}px;top:${p.top}px;width:${p.width}px;height:${p.height}px` }); }),
        ...(caret ? [make('i', 'ca', { style: `left:${it.x + (frame.x + caret.x) * it.zoom - 1}px;top:${it.y + (frame.y + caret.top) * it.zoom}px;height:${caret.height * it.zoom}px` })] : []));
      const near = caret ?? marks.at(-1), spot = at({ left: near.x ?? near.left, top: near.top, width: 1, height: near.height });
      typing.area.style.cssText = `left:${Math.max(0, Math.min(box.width - 40, spot.left))}px;top:${Math.max(0, Math.min(box.height - 30, spot.top))}px;font-size:${Math.max(16, spot.height * 0.8)}px`;
    } else if (words.firstChild) words.replaceChildren();

    // The bar at what is picked.
    const isQuick = pick && r && ['thing', 'note', 'frame', 'line'].includes(pick.kind) && !typing && !isTool && it.canEdit && !it.isPhone && !it.step && !it.openComment && !isNarrow;
    if (isQuick) {
      drawQuick(pick, pick.kind === 'thing' ? palette(pick.frame) : []);
      if (!quick.parentElement) over.append(quick);
      const w = quick.offsetWidth, h = quick.offsetHeight, right = box.width - it.inset, bottomClear = 76, isFrame = pick.kind === 'frame';
      const top = isFrame ? Math.max(8, Math.min(box.height - bottomClear - h, r.top + 8)) : r.top - h - 14 >= 8 ? r.top - h - 14 : r.top + r.height + 14 + h <= box.height - bottomClear ? r.top + r.height + 14 : Math.max(8, Math.min(box.height - h - bottomClear, r.top + 8));
      quick.style.left = `${Math.max(8, Math.min(right - w - 8, isFrame ? r.left + 8 : r.left - 4))}px`;
      quick.style.top = `${top}px`;
    } else quick.remove();

    const isPanel = !!shown && !it.isPhone;
    if (isPanel) { if (!panel.parentElement) root.append(panel); drawTabs(shown); drawPanel(shown, versionOf()); } else panel.remove();

    const isNoteTyping = pick?.kind === 'note' && it.notes.get(pick.note.id)?.classList.contains('typing');
    const open = it.isPhone && it.comments.find((comment) => comment.id === it.openComment && it.frame(comment.frame)), isPicked = it.isPhone && it.canEdit && pick && ['thing', 'note', 'frame', 'line'].includes(pick.kind) && !isTool && !typing && !isNoteTyping;
    const holds = it.isPhone && it.draft ? 'draft' : open ? 'thread' : isPicked ? 'pick' : null;
    if (holds !== sheet.holds) { sheet.holds = holds; for (const draw of [drawDraft, drawThread, drawSheet]) draw.forget(); }
    const isSheet = !!holds;
    const seen = window.visualViewport, isTyping = isCramped(), isUp = isTyping && sheet.contains(document.activeElement);
    // It stands over the app's own bars and leaves little room: only what is typed into stays on the sheet.
    root.classList.toggle('cramped', isTyping);
    if (isSheet && !sheet.parentElement) root.append(sheet.classList.contains('ink') ? sheet : ink(sheet, { radius: 22, seed: 52 }));
    if (holds === 'draft') drawDraft();
    else if (holds === 'thread') drawThread(open);
    else if (isSheet) { if (!it.step) drawSheet(pick, versionOf());
      // What was picked stays in sight above it.
      const now = pick.el ?? pick.frame ?? pick.note ?? pick.line;
      if (inSight !== now && sheet.offsetHeight) { inSight = now; aside = null; const low = box.height - it.below - sheet.offsetHeight - 40 - (r.top + Math.min(r.height, box.height * 0.3)); if (low < 0) it.setView(it.x, it.y + low, it.zoom); }
      // While the keyboard is up too: what is left of the screen above the sheet shows it. It goes back after.
      if (isUp && !aside) {
        const top = (seen?.offsetTop ?? 0) + 12, end = sheet.getBoundingClientRect().top - 12, at = it.y;
        const y = r.top < top || r.top + Math.min(r.height, end - top) > end ? at + Math.max(top, (top + end - r.height) / 2) - r.top : at;
        if (end - top > 40) { if (y !== at) it.setView(it.x, y, it.zoom, false); aside = { at, y }; }
      } else if (!isUp && aside) { if (aside.y !== aside.at && it.y === aside.y) it.setView(it.x, aside.at, it.zoom, false); aside = null; }
    } else sheet.remove();
    if (holds !== 'pick') inSight = aside = null;

    dockHolds = [isSheet, isTyping];
    syncDock();

    drawComments();
  });

  window.aereCanvas = {
    load: it.load, undo: it.undo, redo: it.redo, fit: () => it.fit(), view: it.view, flush, waits: it.waits,
    tool: (name) => it.setTool(name), panel: (name) => it.openPanel(name), dropPick: it.dropPick, say: it.say, change: () => it.pick && it.described(),
    comments: (list) => { it.comments = list; it.draw(); }, openComment: (id) => { const frame = it.comments.find((comment) => comment.id === id)?.frame; if (frame) it.goTo(frame); it.openComment = id; it.draw(); },
    zoom: (by) => it.zoomAt(by), zoomTo: (level) => it.zoomTo(level),
    dials: () => it.design.dials, setDial: ({ id, value }) => it.changeDial(id, value),
    playNearest: () => { const frame = it.nearestFrame(); if (frame) send({ play: { frame: frame.id } }); },
    reloadFrame: it.reloadFrame, focusFrame: it.focusFrame,
    setMode: it.setMode, setPage: it.setPage,
  };

  document.body.append(root);
  let last = [0, 0];
  new ResizeObserver(() => {
    const now = [root.clientWidth, root.clientHeight];
    isCramped();
    if (it.isLoaded && it.isFitted) it.refit(); else if (last[0]) it.setView(it.x + (now[0] - last[0]) / 2, it.y, it.zoom, false);
    last = now;
  }).observe(root);
  const first = document.getElementById('aere-state');
  if (first) it.load(JSON.parse(first.textContent));
  send({ ready: true, design: Design.write(it.design) });
})();
