//
//  canvas-slides.js
//  Aere's design canvas, showing slides: one frame at a time, and a strip of all of them, in their order.
//
//  Slides are a design whose frames are all 1280 × 720 and stand in the order of design.json, so all else (picking, typing, dials, comments,
//  undo) is the canvas's own. Only the slide that is shown is a page to work in: the others are drawn small, and wait.
//

(() => {
  const it = canvas, { root } = it, { width, height } = Design.slide;
  const strip = make('div', 'strip ui', { role: 'listbox', 'aria-label': 'Slides' }), rail = make('div', 'rail');
  strip.append(rail);
  const thumbs = new Map();
  let add = null, held = null, seen = null;

  it.isSlides = () => it.design.isSlides;
  const at = () => it.design.frames.findIndex((frame) => frame.id === it.slide);
  it.slideAt = () => it.design.frames[at()] ?? null;
  /// The slide that is shown is one there is: where it went, the one that took its place.
  let place = 0, stood = null;
  it.keepSlide = () => {
    const { frames } = it.design;
    if (!it.isSlides() || !frames.length) { it.slide = null; stood = null; return; }
    if (at() < 0) {
      const next = frames[Math.min(place, frames.length - 1)].id;
      if (it.slide !== next) { it.slide = next; it.clearReady?.(); }
    }
    place = at();
    // (Another place in the row, after an undo or in a newer version: the view goes along.)
    const { x } = frames[place];
    if (stood !== null) it.x -= (x - stood) * it.zoom;
    stood = x;
  };

  /// Shows slide `id`. What was picked on another one isn't any more.
  it.goTo = (id) => {
    if (!it.isSlides() || !it.frame(id) || it.slide === id) return;
    it.finish();
    it.slide = id;
    place = at();
    it.clearReady?.();
    if (it.pick && it.pick.frame?.id !== id) it.setPick(null);
    if (it.draft && it.draft.frame !== id) it.draft = null;
    const open = it.comments.find((comment) => comment.id === it.openComment);
    if (open && open.frame !== id) it.openComment = null;
    it.show(true);
    it.fit();
    send({ slide: id });
  };
  it.turn = (by) => { const next = it.design.frames[at() + by]; if (next) { it.goTo(next.id); if (it.canEdit) it.setPick({ kind: 'frame', frame: next }); } };

  /// Slide `id` stands at `to` from now on, counted without it.
  it.moveSlide = (id, to) => {
    const { frames } = it.design, from = frames.findIndex((frame) => frame.id === id);
    if (from < 0 || !it.canEdit || from === to) return;
    it.change([], () => { const [frame] = frames.splice(from, 1); frames.splice(to, 0, frame); Design.lineUp(it.design); });
    place = at();
    it.show(true);
    it.fit();
    // (Its number is another now, and so are its words in the message box.)
    if (it.pick) it.setPick(it.pick);
  };

  /// A new slide after the one that is shown, looking like it: its styles and its paper, with a heading to type over.
  it.addSlide = () => {
    const page = it.slideAt() && it.pageOf(it.slideAt()), doc = page?.body ? new DOMParser().parseFromString(page.html, 'text/html') : null;
    let text = null;
    if (doc?.body) {
      const heading = doc.createElement('h1');
      heading.setAttribute('style', 'position: absolute; left: 80px; top: 72px; width: 1120px; margin: 0');
      heading.textContent = 'Title';
      doc.body.replaceChildren(heading);
      text = `<!doctype html>\n${doc.documentElement.outerHTML}\n`;
    }
    const frame = it.addFrame(0, 0, width, height, text, 'Slide');
    if (!frame || it.isPhone || !text) return;
    const el = it.pageOf(frame)?.body?.querySelector('h1');
    if (el) { it.setPick({ kind: 'thing', frame, el }); it.type(true); }
  };

  // MARK: The strip

  const drop = (event) => {
    const isAcross = it.isPhone, rows = it.design.frames.filter((frame) => frame.id !== held.id).map((frame) => thumbs.get(frame.id).el.getBoundingClientRect());
    const spot = isAcross ? event.clientX : event.clientY;
    return rows.filter((r) => spot > (isAcross ? r.left + r.width / 2 : r.top + r.height / 2)).length;
  };
  const press = (event, id) => {
    if (event.button !== 0) return;
    held = { id, x: event.clientX, y: event.clientY, isMoving: false, pointer: event.pointerId };
  };
  strip.addEventListener('pointermove', (event) => {
    if (!held || held.pointer !== event.pointerId) return;
    const { el } = thumbs.get(held.id) ?? {}, dx = event.clientX - held.x, dy = event.clientY - held.y;
    if (!el) { held = null; return; }
    // (On a phone a finger rolls the strip: slides are moved in the menu.)
    if (!held.isMoving) { if (Math.hypot(dx, dy) < 5 || !it.canEdit || event.pointerType === 'touch') return; held.isMoving = true; strip.setPointerCapture(event.pointerId); el.classList.add('held'); }
    el.style.translate = `0 ${dy}px`;
    held.to = drop(event);
    const others = it.design.frames.filter((frame) => frame.id !== held.id);
    others.forEach((frame, k) => { thumbs.get(frame.id).el.classList.toggle('before', k === held.to); thumbs.get(frame.id).el.classList.toggle('after', k === others.length - 1 && held.to > k); });
  });
  const release = (event, isCancelled) => {
    if (!held || held.pointer !== event.pointerId) return;
    const { id, isMoving, to } = held;
    held = null;
    for (const { el } of thumbs.values()) { el.classList.remove('held', 'before', 'after'); el.style.translate = ''; }
    if (!isMoving || isCancelled || to === undefined) return;
    strip.addEventListener('click', (click) => click.stopPropagation(), { capture: true, once: true });
    setTimeout(() => strip.dispatchEvent(new MouseEvent('click')));
    it.moveSlide(id, to);
  };
  strip.addEventListener('pointerup', (event) => release(event, false));
  strip.addEventListener('pointercancel', (event) => release(event, true));
  strip.addEventListener('wheel', (event) => event.stopPropagation(), { passive: true });

  it.slideMenu = (frame) => {
    const k = it.design.frames.indexOf(frame), last = it.design.frames.length - 1;
    return [
      { id: 'ask', name: 'Ask for a change', act: () => send({ ask: it.described({ kind: 'frame', frame }) }) },
      { id: 'play', name: 'Present from here', act: () => send({ play: { frame: frame.id } }) },
      '-',
      { id: 'newSlide', name: 'New slide', act: it.addSlide },
      { id: 'duplicate', name: 'Duplicate', key: '⌘D', act: it.duplicate },
      k > 0 && { id: 'earlier', name: 'Move up', act: () => it.moveSlide(frame.id, k - 1) },
      k < last && { id: 'later', name: 'Move down', act: () => it.moveSlide(frame.id, k + 1) },
      { id: 'remove', name: 'Delete', key: '⌫', act: it.remove },
    ];
  };

  /// (A frame that is put elsewhere in the page loads anew, empty: it is drawn again.)
  const put = (thumb, k) => { rail.insertBefore(thumb.el, rail.children[k] ?? null); thumb.page.view?.remove(); thumb.page.view = null; thumb.shown = null; };
  const drawThumb = (frame, k) => {
    let thumb = thumbs.get(frame.id);
    if (!thumb) {
      thumb = { page: new Page(frame.name), number: make('i'), small: make('span', 'small'), dot: make('em') };
      thumb.paper = make('span', 'paper', {}, thumb.small, thumb.dot);
      thumb.el = make('button', 'thumb', { type: 'button', role: 'option', 'data-slide': frame.id,
        onclick: () => { const now = it.frame(frame.id); if (!now) return; it.goTo(now.id); it.setPick(it.canEdit ? { kind: 'frame', frame: now } : null); },
        onpointerdown: (event) => press(event, frame.id),
        oncontextmenu: (event) => { event.preventDefault(); event.stopPropagation(); const now = it.frame(frame.id); if (!now || !it.canEdit) return; it.goTo(now.id); it.setPick({ kind: 'frame', frame: now }); it.parts.showMenu(event.clientX, event.clientY, it.slideMenu(now)); } },
      thumb.number, thumb.paper);
      thumbs.set(frame.id, thumb);
    }
    const { el, page, small } = thumb, isOn = frame.id === it.slide, text = it.files[frame.file], count = it.comments.filter((comment) => comment.frame === frame.id).length;
    // (A slide that went down the row goes there itself, not all the others up.)
    const there = rail.children[k];
    if (there && there !== el && rail.children[k + 1] === el) { there.remove(); put(thumbs.get(there.dataset.slide), it.design.frames.findIndex(({ id }) => id === there.dataset.slide)); }
    if (rail.children[k] !== el) put(thumb, k);
    thumb.number.textContent = String(k + 1);
    el.dataset.id = `slide.${k + 1}`;
    el.setAttribute('aria-label', `Slide ${k + 1}, ${frame.name}`);
    el.setAttribute('aria-selected', String(isOn));
    el.classList.toggle('on', isOn);
    thumb.dot.hidden = !count;
    thumb.dot.textContent = String(count);
    page.name = frame.name;
    if (typeof text !== 'string') { page.view?.remove(); page.view = null; thumb.shown = null; return; }
    if (thumb.shown !== text) { thumb.shown = text; page.dials = it.design.dials; page.show(text, small, { width, height, file: frame.file, ready: () => page.rest() }); }
    const dials = JSON.stringify(it.design.dials);
    if (thumb.dials !== dials) { thumb.dials = dials; page.dial(it.design.dials); page.rest(); }
  };

  it.changed(() => {
    const isOn = it.isSlides() && !it.isStill && it.design.frames.length > 0;
    root.classList.toggle('slides', it.isSlides());
    if (!isOn) { strip.remove(); return; }
    if (!strip.parentElement) root.append(strip);
    const wide = it.isPhone ? 92 : it.strip() - 42;
    for (const [name, value] of [['--strip', `${it.strip()}px`], ['--thumb', `${wide}px`], ['--small', String(wide / width)]]) root.style.setProperty(name, value);
    const { frames } = it.design;
    for (const [id, { el }] of thumbs) if (!frames.some((frame) => frame.id === id)) { el.remove(); thumbs.delete(id); }
    if (!held?.isMoving) frames.forEach(drawThumb);
    if (!add) { add = it.parts.button('slide.new', 'New slide', it.parts.icon('plus', 18), it.addSlide); strip.append(add); }
    add.hidden = !it.canEdit || frames.length >= Design.most.frames;
    // The one that is shown is in sight in the strip, too.
    if (seen !== it.slide) { seen = it.slide; thumbs.get(it.slide)?.el.scrollIntoView({ block: 'nearest', inline: 'nearest' }); }
  });
})();
