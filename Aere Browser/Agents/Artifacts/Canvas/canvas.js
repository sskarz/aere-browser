//
//  canvas.js
//  Aere's design canvas: the frames on their paper, what is picked, moving and changing it, undo, and the line to the app.
//
//  The app writes the first state into the page (`<script type="application/json" id="aere-state">`), calls `aereCanvas.…`,
//  and hears `send({ … })`. What each says is listed in docs/features/designs.md. Files stay with the app: the canvas gives it
//  the new text of what changed.
//

const send = (message) => {
  const post = window.webkit?.messageHandlers?.aereCanvas;
  if (post) post.postMessage(message); else window.aereCanvasHost?.(JSON.stringify(message));
};

const make = (tag, className = '', props = {}, ...inside) => {
  const el = document.createElement(tag);
  if (className) el.className = className;
  for (const [key, value] of Object.entries(props)) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith('on')) el.addEventListener(key.slice(2), value);
    else if (key === 'style') el.style.cssText = value;
    else if (key in el && !key.includes('-') && typeof value !== 'string') el[key] = value;
    else el.setAttribute(key, value === true ? '' : value);
  }
  el.append(...inside.flat().filter((item) => item !== null && item !== undefined && item !== false));
  return el;
};

const canvas = (() => {
  const zooms = [0.03, 4];
  const root = make('div', 'cv', { tabindex: '0', role: 'application', 'aria-label': 'Design' });
  const world = make('div', 'world'), over = make('div', 'over');
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.classList.add('lines');
  world.append(svg);
  root.append(world, over);

  const it = {
    root, world, over,
    design: Design.read({}), files: {}, pages: new Map(), notes: new Map(),
    canEdit: true, isWorking: false, isPhone: false, isStill: false, hostModeBar: false, problems: {},
    mode: 'interact', page: null,
    x: 0, y: 0, zoom: 1, loads: 0, tool: 'select', pick: null, hover: null, typing: null, comments: [], draft: null, openComment: null,
    past: [], next: [], step: null, inset: 0, below: 0, isFitted: true,
  };
  root.dataset.mode = it.mode;
  const pageOf = (frame) => (!it.design.isSlides && it.design.pages?.length >= 2)
    ? (frame.page && it.design.pages.includes(frame.page) ? frame.page : it.design.pages[0])
    : null;
  it.visibleFrames = () => it.design.isSlides ? [it.slideAt()].filter(Boolean) : (it.design.pages?.length >= 2 && it.page ? it.design.frames.filter((frame) => pageOf(frame) === it.page) : it.design.frames);
  const listeners = [];
  it.changed = (listener) => listeners.push(listener);
  let isDue = false;
  /// Everything around the frames is drawn again, once per frame of the screen.
  it.draw = () => { if (!isDue) { isDue = true; soon(() => { isDue = false; place(); for (const listener of listeners) listener(); stand(); it.catchUp(); }); } };

  /// A slide or a frame on another page tab stays hidden until selected.
  const isAwayFrame = (frame) => (it.design.isSlides && frame.id !== it.slide)
    || (!it.design.isSlides && it.design.pages?.length >= 2 && it.page && pageOf(frame) !== it.page);
  it.isAwayFrame = isAwayFrame;

  const clearReady = () => { delete document.documentElement.dataset.aereReady; };
  it.clearReady = clearReady;

  /// Says on the page that everything stands (`aereReady`): who takes a picture of it waits for that.
  const stand = () => {
    if (!it.isLoaded || document.documentElement.dataset.aereReady) return;
    if (it.design.frames.every((frame) => { if (isAwayFrame(frame)) return true; const part = it.pages.get(frame.id); return part && (part.isReady || typeof it.files[frame.file] !== 'string'); })) document.documentElement.dataset.aereReady = '1';
  };

  // MARK: Places

  const heightOf = (frame) => frame.height ?? it.pages.get(frame.id)?.measured ?? 800;
  it.heightOf = heightOf;
  const box = () => root.getBoundingClientRect();
  it.toWorld = (x, y) => { const b = box(); return [(x - b.left - it.x) / it.zoom, (y - b.top - it.y) / it.zoom]; };
  it.frame = (id) => it.design.frames.find((frame) => frame.id === id) ?? null;
  it.pageOf = (frame) => it.pages.get(frame.id)?.page ?? null;

  let lastSentZoom = null, lastHostZoomPct = null;
  const place = () => {
    world.style.transform = `translate(${it.x}px, ${it.y}px) scale(${it.zoom})`;
    root.style.setProperty('--u', String(1 / it.zoom));
    const dot = 22 * Math.max(0.5, Math.min(1.5, it.zoom < 0.5 ? it.zoom * 2 : it.zoom));
    root.style.backgroundSize = `${dot}px ${dot}px`;
    root.style.backgroundPosition = `${it.x}px ${it.y}px`;
    if (lastSentZoom === null || Math.abs(it.zoom - lastSentZoom) > 0.002) {
      lastSentZoom = it.zoom;
      for (const { page } of it.pages.values()) page.setScale?.(it.zoom);
    }
    if (it.isLoaded && !it.isStill && Number.isFinite(it.zoom)) {
      const pct = Math.round(it.zoom * 100);
      if (pct !== lastHostZoomPct) {
        lastHostZoomPct = pct;
        send({ zoom: pct / 100, zoomPercent: pct });
      }
    }
  };

  it.setView = (x, y, zoom, isTheirs = true) => {
    [it.x, it.y, it.zoom] = [x, y, Math.min(zooms[1], Math.max(zooms[0], zoom))];
    if (isTheirs) it.isFitted = false;
    it.draw();
  };
  it.zoomAt = (factor, x, y) => {
    const b = box(), px = (x ?? b.left + (b.width - it.inset + it.strip()) / 2) - b.left, py = (y ?? b.top + b.height / 2) - b.top;
    const zoom = Math.min(zooms[1], Math.max(zooms[0], it.zoom * factor)), by = zoom / it.zoom;
    it.setView(px - (px - it.x) * by, py - (py - it.y) * by, zoom);
  };
  /// The pill's readout: a whole percent, as `/100` stored in the design.
  it.zoomText = (zoom = it.zoom) => `${Math.round((Number.isFinite(zoom) ? zoom : 1) * 100)}%`;
  /// One of the pill's levels, or `null` / `'fit'` for Fit all.
  it.zoomTo = (level) => {
    if (level === null || level === 'fit') return it.fit();
    const next = Number(level);
    if (!Number.isFinite(next)) return;
    const zoom = Math.min(zooms[1], Math.max(zooms[0], next));
    if (Math.abs(zoom - it.zoom) < 0.0005) return;
    it.zoomAt(zoom / it.zoom);
  };
  /// The slide that is shown, as large as there is room beside the strip.
  const fitSlide = () => {
    const frame = it.slideAt() ?? it.design.frames[0], b = box();
    if (!b.width) return;
    const left = it.isStill || it.isPhone ? 0 : it.strip(), top = it.isStill ? 0 : it.isPhone ? 92 : 24, bottom = it.isStill ? 0 : it.isPhone ? 92 + it.below : 78, side = it.isStill ? 0 : it.isPhone ? 14 : 28;
    const width = b.width - it.inset - left, height = b.height - top - bottom, zoom = Math.max(zooms[0], Math.min((width - side * 2) / frame.width, height / frame.height, 2));
    it.setView(left + (width - frame.width * zoom) / 2 - frame.x * zoom, top + (height - frame.height * zoom) / 2 - frame.y * zoom, zoom, false);
    it.isFitted = true;
  };
  /// How wide the strip of slides is beside them.
  it.strip = () => !it.design.isSlides || it.isPhone || it.isStill ? 0 : root.clientWidth - it.inset < 700 ? 118 : 172;
  /// All of the frames and notes (or `only` one frame) in view.
  it.fit = (only = null) => {
    if (it.design.isSlides && it.design.frames.length) return fitSlide();
    const parts = only ? [only] : it.visibleFrames(), b = box();
    const all = parts.map((frame) => [frame.x, frame.y, frame.x + frame.width, frame.y + heightOf(frame)]);
    if (!only && !(it.design.pages?.length >= 2)) all.push(...it.design.notes.map((note) => [note.x, note.y, note.x + note.width, note.y + note.height]));
    if (!all.length || !b.width) { it.setView(b.width / 2, b.height / 2, 0.5, false); it.isFitted = true; return; }
    const [l, t, r, d] = [0, 1, 2, 3].map((k) => (k < 2 ? Math.min : Math.max)(...all.map((item) => item[k])));
    const side = it.isPhone ? 20 : 40, top = it.isPhone ? 40 : 56, bottom = it.isStill ? 40 : it.isPhone ? 100 + it.below : 92, width = b.width - it.inset;
    const zoom = Math.min((width - side * 2) / (r - l), (b.height - top - bottom) / (d - t), 1);
    const wide = (r - l) * zoom, tall = (d - t) * zoom;
    it.setView((width - wide) / 2 - l * zoom, (it.isPhone ? top : top + Math.max(0, (b.height - top - bottom - tall) / 2)) - t * zoom, zoom, false);
    it.isFitted = !only;
  };
  /// What was in view as a whole stays so. (Not while a phone's keyboard takes half of the screen: what is typed for would shrink.)
  it.refit = () => { if (it.isFitted && !it.isCramped) it.fit(); };

  /// Where an element of a frame is on the screen (within the canvas).
  it.rectOf = (frame, el) => {
    const r = el.getBoundingClientRect();
    return { left: it.x + (frame.x + r.left) * it.zoom, top: it.y + (frame.y + r.top) * it.zoom, width: r.width * it.zoom, height: r.height * it.zoom };
  };
  it.rectOfPick = (pick = it.pick) => {
    if (!pick) return null;
    if (pick.kind === 'thing') return pick.el.isConnected ? it.rectOf(pick.frame, pick.el) : null;
    if (pick.kind === 'line') { const b = svg.querySelector(`[data-id="${pick.line.id}"]`)?.getBBox(); return b ? { left: it.x + b.x * it.zoom, top: it.y + b.y * it.zoom, width: b.width * it.zoom, height: b.height * it.zoom } : null; }
    const thing = pick.frame ?? pick.note, height = pick.kind === 'frame' ? heightOf(thing) : thing.height;
    return { left: it.x + thing.x * it.zoom, top: it.y + thing.y * it.zoom, width: thing.width * it.zoom, height: height * it.zoom };
  };

  // MARK: Frames, notes, lines

  const wave = '<svg viewBox="0 0 20 10" aria-hidden="true"><path d="M1 6.5C3 1.500 5 1.500 7 5s4 3.500 6 0 2.500-3 3.500-1.500" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><circle cx="17.5" cy="4.5" r="1.9" fill="currentColor"/></svg>';
  it.wave = wave;

  /// Per-frame header icons (a26): reload, play, focus, and the frame's dials.
  const headerGlyph = (name) => {
    const span = make('span', 'ic');
    span.innerHTML = {
      reset: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 9A7 7 0 1 1 6.8 15.5M5.5 5V9.5H10"/></svg>',
      play: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 5.5L18.5 12 8 18.5Z"/></svg>',
      focus: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4.5 9V5.5A1 1 0 0 1 5.5 4.5H9M15 4.5H18.5A1 1 0 0 1 19.5 5.5V9M19.5 15V18.5A1 1 0 0 1 18.5 19.5H15M9 19.5H5.5A1 1 0 0 1 4.5 18.5V15"/></svg>',
      dials: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 8H10M14 8H20M4 16H14M18 16H20"/><circle cx="12" cy="8" r="2.2"/><circle cx="16" cy="16" r="2.2"/></svg>',
    }[name];
    return span;
  };
  const frameButton = (name, label, run) => make('button', 'mini-act', {
    type: 'button', 'aria-label': label, title: label, 'data-frame-act': name,
    onclick: (event) => { event.stopPropagation(); run(); },
  }, headerGlyph(name));

  /// In every frame a person draws, which is empty until they put something into it.
  const drawn = '<style>body { margin: 0; min-height: 100vh; background: #fff; color: #161512; font: 16px/1.5 system-ui, sans-serif; }</style>';
  const over1 = (part, frame) => {
    const isMissing = typeof it.files[frame.file] !== 'string', problem = it.problems[frame.file];
    const state = isMissing ? (it.isWorking ? 'wet' : 'broken') : problem || part.isBlank ? (it.isWorking && !problem ? 'wet' : !problem && part.page.isEmpty && it.files[frame.file].includes(drawn) ? '' : 'broken') : '';
    if (part.state === state) return;
    part.state = state;
    part.cover?.remove();
    part.cover = null;
    if (state === 'wet') { part.cover = make('div', 'cover wet', { 'aria-label': 'Drawing' }); part.cover.innerHTML = wave; }
    if (state === 'broken') {
      part.cover = make('div', 'cover broken', {}, make('p', '', {}, `This ${it.design.isSlides ? 'slide' : 'frame'} ${isMissing || part.isBlank ? 'is empty' : 'has a problem'}`),
        it.canEdit && make('button', 'press', { 'data-id': 'fix', onclick: () => send({ fix: { frame: frame.id, name: it.frame(frame.id)?.name ?? frame.name, file: frame.file, problem: problem ?? (isMissing ? 'its file is missing' : 'nothing in it shows (the canvas runs no scripts)') } }) }, 'Ask to fix'));
    }
    if (part.cover) part.art.append(part.cover);
  };

  const drawFrame = (frame, keeps) => {
    let part = it.pages.get(frame.id);
    // (A slide or a frame on another page tab nobody has looked at yet stays hidden.)
    const isAway = isAwayFrame(frame);
    if (part) {
      part.el.classList.toggle('away', isAway);
      if (isAway) it.releaseFrame?.(frame.id);
    }
    if (isAway && !part) return;
    if (!part) {
      part = { page: new Page(frame.name), measured: null };
      part.name = make('span', 'nm', { 'data-frame': frame.id });
      part.art = make('div', 'art');
      part.el = make('div', 'fr', { 'data-frame': frame.id }, part.name, part.art);
      world.insertBefore(part.el, svg);
      it.pages.set(frame.id, part);
    }
    const height = heightOf(frame), page = part.page;
    const wantInteractive = !it.isStill && !it.design.isSlides && it.mode === 'interact';
    page.name = frame.name;
    const headerKey = [frame.name, it.design.dials.length, it.canEdit ? 1 : 0, it.isPhone ? 1 : 0, it.isStill ? 1 : 0, it.design.isSlides ? 1 : 0].join('|');
    if (part.label !== headerKey) {
      part.label = headerKey;
      const dials = it.design.dials.length && it.canEdit && !it.isPhone
        ? [make('button', 'dl', { type: 'button', 'aria-label': `Dials for ${frame.name}`, title: `Dials for ${frame.name}`, 'data-id': `dials.${frame.id}`, onclick: (event) => { event.stopPropagation(); it.setPick({ kind: 'frame', frame: it.frame(frame.id) }); it.openPanel('dials'); } }, headerGlyph('dials'))]
        : [];
      const acts = !it.isStill && !it.design.isSlides
        ? make('span', 'acts', {},
          frameButton('reset', `Reload ${frame.name}`, () => it.reloadFrame(frame.id)),
          frameButton('play', `Play ${frame.name}`, () => it.playFrame(frame.id)),
          frameButton('focus', `Focus ${frame.name}`, () => it.focusFrame(frame.id)))
        : null;
      part.name.replaceChildren(make('b', '', {}, frame.name), ...dials, ...(acts ? [acts] : []));
    }
    part.el.style.cssText = `left:${frame.x}px;top:${frame.y}px;width:${frame.width}px;height:${height}px`;
    const text = it.files[frame.file];
    if (page.view) { page.view.style.width = frame.width + 'px'; page.view.style.height = height + 'px'; }
    const needsReload = part.shown !== text || (it.mode !== 'comment' && page.isInteractive !== wantInteractive);
    if (typeof text !== 'string') { it.releaseFrame?.(frame.id); page.clearBridge?.(); page.view?.remove(); page.view = null; page.source = ''; part.shown = null; part.isBlank = false; part.isReady = false; }
    else if (needsReload && !(keeps && page.view && page.isInteractive === wantInteractive)) {
      page.dials = it.design.dials;
      part.shown = text;
      part.isReady = false;
      if (!isAway) clearReady();
      it.releaseFrame?.(frame.id);
      page.show(text, part.art, { width: frame.width, height, file: frame.file, frameId: frame.id, scale: it.zoom, onReload: () => it.releaseFrame?.(frame.id), interactive: wantInteractive && it.mode !== 'comment', ready: () => {
        const at = it.frame(frame.id);
        if (!at) return;
        part.isBlank = page.isBlank;
        part.isReady = true;
        if (!page.isInteractive && at.height === null) {
          const tall = part.isBlank ? 800 : Math.min(Design.most.side, Math.max(40, page.tall || 800));
          if (tall !== part.measured) { part.measured = tall; drawFrame(at, true); it.refit(); }
        }
        over1(part, at);
        it.draw();
      }, failed: () => {
        const at = it.frame(frame.id);
        part.shown = null;
        part.isReady = false;
        if (at) over1(part, at);
        it.draw();
      } });
    }
    if (typeof text !== 'string') part.shown = null;
    over1(part, frame);
  };

  const drawNote = (note) => {
    let el = it.notes.get(note.id);
    if (!el) {
      el = make('div', 'note', { 'data-note': note.id }, make('div', 'nw'));
      world.append(el);
      it.notes.set(note.id, el);
    }
    el.style.cssText = `left:${note.x}px;top:${note.y}px;width:${note.width}px;height:${note.height}px`;
    if (el.firstChild.textContent !== note.text && !el.classList.contains('typing')) el.firstChild.textContent = note.text;
  };

  const lineOf = (points) => {
    let d = `M${points[0]} ${points[1]}`;
    for (let i = 2; i < points.length - 2; i += 2) d += `Q${points[i]} ${points[i + 1]} ${(points[i] + points[i + 2]) / 2} ${(points[i + 1] + points[i + 3]) / 2}`;
    return d + `L${points.at(-2)} ${points.at(-1)}`;
  };

  /// The whole design as it stands now. `keeps`: the pages themselves are up to date (they were changed in place).
  it.show = (keeps = false) => {
    const { frames, notes, lines } = it.design;
    it.keepSlide();
    for (const frame of frames) drawFrame(frame, keeps);
    for (const [id, part] of it.pages) if (!frames.some((frame) => frame.id === id)) { it.releaseFrame?.(id); part.el.remove(); it.pages.delete(id); }
    for (const note of notes) drawNote(note);
    for (const [id, el] of it.notes) if (!notes.some((note) => note.id === id)) { el.remove(); it.notes.delete(id); }
    svg.replaceChildren(...lines.map((line) => {
      const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      path.setAttribute('d', lineOf(line.points));
      path.dataset.id = line.id;
      return path;
    }));
    it.draw();
  };

  it.setDial = (dial, value) => {
    dial.value = value;
    for (const { page } of it.pages.values()) page.dial(it.design.dials);
    it.draw();
  };
  /// One dial turned from the app, as one step that is saved.
  it.changeDial = (id, value) => {
    const dial = it.design.dials.find((item) => item.id === id);
    if (dial) it.change([], () => it.setDial(dial, value));
  };

  /// A frame's own actions in its header: reload its page, play it, or fit it in view.
  it.reloadFrame = (id) => {
    const frame = it.frame(id), part = it.pages.get(id);
    if (!frame || !part) return;
    if (it.typing?.pick?.frame === frame) it.typing.end();
    it.releaseFrame?.(id);
    part.shown = null;
    part.isReady = false;
    it.show(false);
  };
  it.playFrame = (id) => { if (it.frame(id)) send({ play: { frame: id } }); };
  it.focusFrame = (id) => { const frame = it.frame(id); if (frame) it.fit(frame); };
  /// "Slide 3".
  const nameOf = (frame) => it.design.isSlides ? `Slide ${it.design.frames.indexOf(frame) + 1}` : frame.name;
  it.nameOf = nameOf;

  // MARK: Picking

  const wayOf = (pick) => !pick ? null : pick.kind === 'thing' ? { kind: 'thing', id: pick.frame.id, path: it.pageOf(pick.frame).path(pick.el) }
    : { kind: pick.kind, id: (pick.frame ?? pick.note ?? pick.line).id };
  const pickAt = (way) => {
    if (!way) return null;
    if (way.kind === 'note' || way.kind === 'line') { const thing = it.design[way.kind + 's'].find((item) => item.id === way.id); return thing ? { kind: way.kind, [way.kind]: thing } : null; }
    const frame = it.frame(way.id);
    if (!frame) return null;
    it.goTo(frame.id);
    if (way.kind === 'frame') return { kind: 'frame', frame };
    const el = it.pageOf(frame)?.at(way.path);
    return el ? { kind: 'thing', frame, el } : null;
  };

  /// What is picked, as the message box and the agent get it.
  it.described = (pick = it.pick) => {
    if (!pick || pick.kind === 'line') return null;
    if (pick.kind === 'note') return { name: 'Note', note: pick.note.id, words: Design.line(pick.note.text, 80) };
    const { id, name, file } = pick.frame, frame = { frame: id, frameName: name, file };
    if (pick.kind === 'frame') return { ...frame, name: nameOf(pick.frame) };
    return { ...frame, name: `${Page.kind(pick.el)} on ${it.design.isSlides ? nameOf(pick.frame).toLowerCase() : name}`, kind: Page.kind(pick.el), words: Page.seenWords(pick.el), selector: Page.selector(pick.el) };
  };

  let told = 'null';
  it.setPick = (pick) => {
    if (it.typing && pick?.el !== it.typing.el) it.typing.end();
    if (pick?.frame) it.goTo(pick.frame.id);
    it.pick = pick;
    if (it.isPhone) it.openComment = null;
    it.hover = null;
    const now = JSON.stringify(it.described());
    if (now !== told) { told = now; send({ picked: JSON.parse(now) }); }
    it.draw();
  };
  it.dropPick = () => { told = 'null'; it.pick = null; it.draw(); };

  /// What is under a point of the screen.
  it.hit = (x, y, target, inside = null) => {
    const name = target?.closest?.('.nm');
    if (name) return { kind: 'frame', frame: it.frame(name.dataset.frame), isName: true };
    const note = target?.closest?.('.note');
    if (note) return { kind: 'note', note: it.design.notes.find((item) => item.id === note.dataset.note) };
    if (target?.localName === 'path' && target.dataset.id) return { kind: 'line', line: it.design.lines.find((item) => item.id === target.dataset.id) };
    const [wx, wy] = it.toWorld(x, y);
    const frame = it.visibleFrames().findLast((item) => wx >= item.x && wy >= item.y && wx <= item.x + item.width && wy <= item.y + heightOf(item));
    if (!frame) return null;
    const part = it.pages.get(frame.id), el = part?.state || part?.page.isInteractive ? null : part?.page.pick(wx - frame.x, wy - frame.y, inside);
    return el ? { kind: 'thing', frame, el } : { kind: 'frame', frame };
  };

  // MARK: Steps, undo, and telling the app

  let toSend = new Set(), steps = 0, isUntold = false, timer = 0;
  const flush = () => {
    clearTimeout(timer);
    timer = 0;
    if (!isUntold) return;
    isUntold = false;
    const files = {};
    for (const file of toSend) files[file] = it.files[file] ?? null;
    send({ changed: { design: Design.write(it.design), files, steps } });
    toSend = new Set();
    steps = 0;
  };
  it.flush = flush;

  // What the person is in the middle of: words they type, a field they are in, something they hold. It is never taken from under
  // their hands: another state waits until they are done, and the app hears `free` then.
  /// Ends the field that is typed in, with its words kept. (Set while one is.)
  it.field = null;
  const isWriting = () => { const el = document.activeElement; return root.contains(el) && el.matches('textarea, input:not([type=range]):not([type=color])'); };
  const isBusy = () => (!!it.step && !it.typing && !it.field) || (document.hasFocus() && (!!it.typing || isWriting()));
  let isBehind = false;
  it.waits = () => { isBehind = it.isLoaded && isBusy(); return isBehind; };
  it.finish = () => { if (it.typing) it.typing.end(); it.field?.(); if (it.step) it.commit(); };
  it.catchUp = () => { if (isBehind) setTimeout(() => { if (!isBehind || isBusy()) return; isBehind = false; it.finish(); flush(); send({ free: true }); }); };
  root.addEventListener('focusout', it.catchUp);
  addEventListener('blur', it.catchUp);
  const tell = (files, by = 1) => {
    for (const file of files) toSend.add(file);
    steps += by;
    isUntold = true;
    clearTimeout(timer);
    timer = setTimeout(flush, 450);
  };

  const snapshot = (frames) => ({ design: Design.write(it.design), files: Object.fromEntries(frames.map((frame) => [frame.file, it.files[frame.file] ?? null])), pick: wayOf(it.pick) });

  /// Begins a change to the design, and to the pages of `frames`. `commit` ends it: one step to undo.
  it.begin = (frames = []) => {
    if (it.step) it.commit();
    it.step = { frames, before: snapshot(frames), pages: new Map(frames.map((frame) => [frame, it.pageOf(frame)?.html])) };
  };
  it.commit = () => {
    const step = it.step;
    if (!step) return;
    it.step = null;
    for (const frame of step.frames) { const part = it.pages.get(frame.id); if (part?.page.view && part.page.html !== step.pages.get(frame)) { it.files[frame.file] = part.page.html; part.shown = it.files[frame.file]; part.isBlank = part.page.isBlank; } }
    const after = snapshot(step.frames);
    for (const frame of it.design.frames) if (!(frame.file in step.before.files) && step.added?.includes(frame.file)) { step.before.files[frame.file] = null; after.files[frame.file] = it.files[frame.file]; }
    if (step.gone) after.files[step.gone] = null;
    const files = Object.keys(after.files).filter((file) => after.files[file] !== step.before.files[file]);
    if (!files.length && after.design === step.before.design) return;
    it.past.push({ before: step.before, after, files });
    if (it.past.length > 200) it.past.shift();
    it.next = [];
    tell(files);
    send({ undo: { canUndo: true, canRedo: false } });
    it.show(true);
  };
  it.cancel = () => {
    const step = it.step;
    it.step = null;
    if (!step) return;
    // (The pages were changed in place: they are drawn anew.)
    for (const frame of step.frames) { const part = it.pages.get(frame.id); if (part) part.shown = null; }
    restore(step.before);
  };
  /// One whole change.
  it.change = (frames, body) => { it.begin(frames); body(); it.commit(); };

  const restore = (state) => {
    it.typing = null;
    it.pick = null;
    it.design = Design.read(state.design);
    for (const [file, text] of Object.entries(state.files)) { if (text === null) delete it.files[file]; else it.files[file] = text; }
    it.show();
    for (const { page } of it.pages.values()) page.dial(it.design.dials);
    it.setPick(pickAt(state.pick));
  };
  const travel = (from, to, side) => {
    if (it.typing) it.typing.end();
    if (it.step) it.commit();
    const step = from.pop();
    if (!step) return;
    to.push(step);
    restore(step[side]);
    tell(step.files, side === 'before' ? -1 : 1);
    send({ undo: { canUndo: it.past.length > 0, canRedo: it.next.length > 0 } });
  };
  it.undo = () => travel(it.past, it.next, 'before');
  it.redo = () => travel(it.next, it.past, 'after');

  // MARK: Changing what is picked

  const styleOf = (el) => el.ownerDocument.defaultView.getComputedStyle(el);
  it.styleOf = styleOf;
  it.setStyle = (el, props) => { for (const [name, value] of Object.entries(props)) { if (value === null) el.style.removeProperty(name); else el.style.setProperty(name, value); } };
  it.restyle = (props, pick = it.pick) => it.change([pick.frame], () => it.setStyle(pick.el, props));

  const startOf = (el) => {
    const style = styleOf(el), isPlaced = style.position === 'absolute' || style.position === 'fixed';
    if (isPlaced) return { isPlaced, x: el.offsetLeft, y: el.offsetTop, left: parseFloat(style.left), top: parseFloat(style.top) };
    const [x = 0, y = 0] = style.translate === 'none' || !style.translate ? [] : style.translate.split(' ').map(parseFloat);
    return { isPlaced, x, y };
  };
  it.startOf = startOf;
  it.moveBy = (el, start, dx, dy) => {
    [dx, dy] = [Math.round(dx), Math.round(dy)];
    if (start.isPlaced) {
      const left = Number.isFinite(start.left) ? start.left : start.x, top = Number.isFinite(start.top) ? start.top : start.y;
      it.setStyle(el, { left: `${left + dx}px`, top: `${top + dy}px`, right: el.style.right ? 'auto' : null, bottom: el.style.bottom ? 'auto' : null });
    } else {
      const [x, y] = [start.x + dx, start.y + dy];
      it.setStyle(el, { translate: x || y ? `${x}px ${y}px` : null });
    }
  };
  const isDrawn = (el) => Page.pictures.has(el.localName === 'svg' ? 'svg' : el.tagName);
  it.sizeStart = (el) => { const style = styleOf(el); return { width: parseFloat(style.width) || el.getBoundingClientRect().width, height: parseFloat(style.height) || el.getBoundingClientRect().height, isWords: Page.hasWords(el) && !Page.isControl(el), ratio: isDrawn(el), display: style.display }; };
  it.sizeTo = (el, start, width, height) => {
    width = Math.max(8, Math.round(width));
    const props = { width: `${width}px`, 'max-width': 'none' };
    if (start.display === 'inline') props.display = 'inline-block';
    if (!start.isWords) props.height = `${Math.max(8, Math.round(start.ratio && start.width ? start.height * width / start.width : height))}px`;
    else if (el.style.height) props.height = 'auto';
    if (/flex/.test(styleOf(el.parentElement).display)) props['flex-shrink'] = '0';
    it.setStyle(el, props);
  };

  it.remove = () => {
    const pick = it.pick;
    if (!pick || !it.canEdit) return;
    if (pick.kind === 'thing') it.change([pick.frame], () => { pick.el.remove(); it.setPick(null); });
    else if (pick.kind === 'frame') it.change([pick.frame], () => {
      it.design.frames = it.design.frames.filter((frame) => frame !== pick.frame);
      if (it.design.isSlides) Design.lineUp(it.design);
      delete it.files[pick.frame.file];
      it.step.frames = [];
      it.step.gone = pick.frame.file;
      it.setPick(null);
    });
    else it.change([], () => { const list = pick.kind + 's'; it.design[list] = it.design[list].filter((item) => item !== pick[pick.kind]); it.setPick(null); });
  };

  const newFile = (name) => { const taken = new Set([...Object.keys(it.files), ...it.design.frames.map((frame) => frame.file)]); let file = `${name}.html`, count = 2; while (taken.has(file)) file = `${name}-${count++}.html`; return file; };
  const freeName = (name) => { const taken = new Set(it.design.frames.map((frame) => frame.name)); let next = name, count = 2; while (taken.has(next)) next = `${name} ${count++}`; return next; };
  const takenIDs = () => new Set([...it.design.frames, ...it.design.notes, ...it.design.lines].map((item) => item.id));
  it.freeID = (name) => Design.free(name, takenIDs());

  it.addFrame = (x, y, width, height, text = null, name = 'Frame') => {
    if (it.design.frames.length >= Design.most.frames) return null;
    const file = newFile(name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'frame');
    const frame = { id: it.freeID('frame'), name: freeName(name), file, x: Math.round(x), y: Math.round(y), width: Math.round(width), height: height === null ? null : Math.round(height) };
    it.change([], () => {
      it.step.added = [file];
      it.files[file] = text ?? '<!doctype html>\n<html lang="en">\n<head>\n<meta charset="utf-8">\n' + drawn + '\n</head>\n<body></body>\n</html>\n';
      if (it.design.isSlides) {
        it.design.frames.splice(it.design.frames.indexOf(it.slideAt()) + 1, 0, frame);
        Design.lineUp(it.design);
        it.slide = frame.id;
      } else it.design.frames.push(frame);
      it.show();
      if (it.design.isSlides) it.fit();
    });
    it.setPick({ kind: 'frame', frame });
    return frame;
  };

  /// What is picked comes into view, if it isn't.
  it.reveal = () => {
    if (it.isPhone) return;
    if (it.isFitted) return it.fit();
    const r = it.rectOfPick(), b = box();
    if (!r) return;
    const by = (from, long, low, high) => from < low || long > high - low ? low - from : from + long > high ? high - long - from : 0;
    const x = by(r.left, r.width, 24 + it.strip(), b.width - it.inset - 24), y = by(r.top, r.height, 24, b.height - 88);
    if (x || y) it.setView(it.x + x, it.y + y, it.zoom);
  };

  it.duplicate = () => {
    const pick = it.pick;
    if (!pick || !it.canEdit) return;
    if (pick.kind === 'thing') {
      let copy;
      it.change([pick.frame], () => {
        copy = pick.el.cloneNode(true);
        for (const item of [copy, ...copy.querySelectorAll('[id]')]) item.removeAttribute('id');
        pick.el.after(copy);
        if (startOf(copy).isPlaced) it.moveBy(copy, startOf(copy), 24, 24);
      });
      it.setPick({ kind: 'thing', frame: pick.frame, el: copy });
    } else if (pick.kind === 'frame') {
      const { frame } = pick;
      it.addFrame(frame.x + frame.width + Design.gap, frame.y, frame.width, frame.height, it.files[frame.file] ?? null, frame.name);
      it.reveal();
    } else if (pick.kind === 'note' && it.design.notes.length < Design.most.notes) {
      const note = { ...pick.note, id: it.freeID('note'), x: pick.note.x + 30, y: pick.note.y + 30 };
      it.change([], () => it.design.notes.push(note));
      it.setPick({ kind: 'note', note });
      it.reveal();
    }
  };

  it.addNote = (x, y) => {
    if (it.design.notes.length >= Design.most.notes) return;
    const note = { id: it.freeID('note'), x: Math.round(x), y: Math.round(y), width: 240, height: 180, text: '' };
    it.change([], () => it.design.notes.push(note));
    it.setPick({ kind: 'note', note });
    it.typeNote(note);
  };

  it.typeNote = (note) => {
    const el = it.notes.get(note.id);
    if (!el || el.classList.contains('typing')) return;
    const area = make('textarea', '', { 'aria-label': 'Note', maxlength: String(Design.most.words) });
    area.value = note.text;
    el.classList.add('typing');
    el.append(area);
    it.begin([]);
    let isOver = false;
    const end = () => { if (isOver) return; isOver = true; it.field = null; el.classList.remove('typing'); const now = it.design.notes.find((item) => item.id === note.id); if (now) now.text = area.value; area.remove(); it.commit(); it.draw(); };
    it.field = end;
    area.addEventListener('input', () => { const now = it.design.notes.find((item) => item.id === note.id); if (now) now.text = area.value; });
    area.addEventListener('blur', end);
    area.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Escape') { end(); root.focus({ preventScroll: true }); } });
    area.focus({ preventScroll: true });
  };

  it.addWords = (frame, x, y) => {
    const page = it.pageOf(frame);
    if (!page?.body) return;
    let el;
    it.change([frame], () => {
      el = page.doc.createElement('p');
      el.textContent = 'Text';
      el.setAttribute('style', `position: absolute; left: ${Math.round(x)}px; top: ${Math.round(y - 14)}px; margin: 0; font-size: 20px; line-height: 1.4`);
      page.body.append(el);
    });
    it.setPick({ kind: 'thing', frame, el });
    it.type(true);
  };

  it.setMode = (next) => {
    const mode = ['interact', 'edit', 'comment'].includes(next) ? next : 'interact';
    if (it.isStill && mode === 'interact') return;
    const was = it.mode;
    if (was === mode) return;
    if (it.typing) it.typing.end();
    if (was === 'edit' && isUntold) flush();
    if (mode !== 'edit') it.setPick(null);
    it.mode = mode;
    root.dataset.mode = mode;
    it.tool = mode === 'comment' ? 'comment' : 'select';
    root.dataset.tool = it.tool;
    if (mode !== 'comment') it.draft = null;
    if (was === 'interact' && mode !== 'interact') for (const id of it.pages.keys()) it.releaseFrame?.(id);
    // Switching between Interact and Comment never reloads iframes, keeping live interactive state intact.
    if (was === 'edit' || mode === 'edit') it.show(false);
    send({ mode: it.mode, tool: it.tool });
    it.draw();
  };

  it.setPage = (name) => {
    if (!it.design.pages?.length || !it.design.pages.includes(name) || it.page === name) return;
    if (it.typing) it.typing.end();
    it.setPick(null);
    it.page = name;
    clearReady();
    it.show(true);
    it.fit();
    send({ page: it.page });
    it.draw();
  };

  it.setTool = (tool) => {
    if (it.typing) it.typing.end();
    const was = it.mode;
    it.tool = it.tool === tool ? 'select' : tool;
    if ((!it.canEdit && !['comment', 'hand'].includes(it.tool)) || (it.design.isSlides && ['frame', 'note', 'pen'].includes(it.tool))) it.tool = 'select';
    root.dataset.tool = it.tool;
    if (it.tool === 'comment') { it.mode = 'comment'; root.dataset.mode = 'comment'; }
    else if (it.mode === 'comment') { it.mode = 'interact'; root.dataset.mode = 'interact'; }
    else if (it.mode === 'interact' && ['text', 'frame', 'note', 'pen'].includes(it.tool)) { it.mode = 'edit'; root.dataset.mode = 'edit'; }
    if (was === 'interact' && it.mode !== 'interact') for (const id of it.pages.keys()) it.releaseFrame?.(id);
    if (was !== it.mode && (was === 'edit' || it.mode === 'edit')) it.show(false);
    if (it.tool !== 'comment') it.draft = null;
    if (it.tool !== 'select') it.setPick(null);
    send({ tool: it.tool, mode: it.mode });
    it.draw();
  };

  // MARK: State from the app

  /// `state`: what is stored now, or only what changed around it. False: the person is in the middle of something, so its design isn't shown;
  /// the app hears `free` when they are done, and gives what is stored then.
  it.load = (state) => {
    const isFirst = !it.isLoaded, isNew = !!state.files && !it.waits(), could = it.canEdit;
    if (isNew || (state.canEdit === false && could)) {
      it.finish();
      if (isUntold && !state.isTheirs) flush();
    }
    const way = wayOf(it.pick);
    it.isLoaded = true;
    if (state.isPhone !== undefined) { it.isPhone = !!state.isPhone; document.documentElement.classList.toggle('phone', it.isPhone); }
    // Only to be looked at, without a tool in sight: a small picture, a file that is saved.
    if (state.isStill !== undefined) { it.isStill = !!state.isStill; document.documentElement.classList.toggle('still', it.isStill); if (it.isStill) { it.mode = 'edit'; root.dataset.mode = 'edit'; } }
    if (state.hostModeBar !== undefined) {
      it.hostModeBar = !!state.hostModeBar;
      root.classList.toggle('has-host-mode-bar', it.hostModeBar);
    }
    if (state.mode && ['interact', 'edit', 'comment'].includes(state.mode) && !it.isStill) {
      it.mode = state.mode;
      root.dataset.mode = it.mode;
      it.tool = it.mode === 'comment' ? 'comment' : 'select';
      root.dataset.tool = it.tool;
    }
    // What the app has over the bottom of it.
    if (state.below !== undefined) { it.below = Number(state.below) || 0; root.style.setProperty('--below', `${it.below}px`); }
    if (state.canEdit !== undefined) it.canEdit = !!state.canEdit;
    if (state.isWorking !== undefined) it.isWorking = !!state.isWorking;
    if (state.problems) it.problems = state.problems;
    if (isNew) {
      clearReady();
      it.loads++;
      it.files = { ...state.files };
      it.design = Design.read(state.design ?? '');
      it.page = it.design.pages?.length >= 2 ? (it.design.pages.includes(state.page ?? it.page) ? (state.page ?? it.page) : it.design.pages[0]) : null;
      it.past = [];
      it.next = [];
      it.pick = null;
      send({ undo: { canUndo: false, canRedo: false } });
      send({ dialCount: it.design.dials.length });
    }
    if (state.page && it.design.pages?.includes(state.page) && it.page !== state.page) {
      clearReady();
      it.page = state.page;
    }
    if (isNew || it.canEdit !== could) for (const part of it.pages.values()) part.label = null;
    it.show();
    if (isNew) for (const { page } of it.pages.values()) page.dial(it.design.dials);
    if (state.view?.slide) it.goTo(state.view.slide);
    if (state.view) it.setView(state.view.x, state.view.y, state.view.zoom, !state.view.isFitted);
    if (!state.view || state.view.isFitted) { if (isFirst) it.fit(); else it.refit(); }
    if (isNew) it.setPick(it.canEdit && it.mode === 'edit' ? pickAt(state.pick ?? way) : null);
    if (state.comments) it.comments = state.comments;
    it.draw();
    return isNew || !state.files;
  };
  it.view = () => ({ x: it.x, y: it.y, zoom: it.zoom, isFitted: it.isFitted, mode: it.mode, pick: wayOf(it.pick), ...(it.page ? { page: it.page } : {}), ...(it.design.isSlides ? { slide: it.slide } : {}) });

  return it;
})();
