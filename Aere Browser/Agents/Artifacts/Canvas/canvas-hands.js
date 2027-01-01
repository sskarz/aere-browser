//
//  canvas-hands.js
//  Aere's design canvas: pointer, wheel, keys, and typing in a page.
//

(() => {
  const it = canvas, { root, over } = it;
  const isMac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
  const command = (event) => isMac ? event.metaKey : event.ctrlKey;
  let drag = null, isSpace = false, lastTap = null, spaceFrame = null, gestureOwner = null;
  const ROOT_GESTURE = Symbol('root');
  const fingers = new Map();
  const pinchedFrames = new Set();
  const MAX_FRAME_CONTACTS = 8, MAX_TOTAL_CONTACTS = 16;
  it.guides = [];

  // MARK: Contact & drag state machine

  const setDrag = (next) => {
    drag = next;
    if (!next || next.kind !== 'pan' || next.fromFrame || !next.isMoving) root.classList.remove('panning');
  };
  const hostPoint = (x, y, pointerType = 'mouse') => ({ x, y, sx: x, sy: y, anchorX: x, anchorY: y, anchorSX: x, anchorSY: y, frameId: null, pointerType });
  const rootTouchPoint = (x, y) => ({ x, y, sx: x, sy: y, anchorX: x, anchorY: y, anchorSX: x, anchorSY: y, frameId: null, isRootTouch: true, pointerType: 'touch' });
  const frameContactCount = (frameId) => {
    let n = 0;
    for (const c of fingers.values()) if (c.frameId === frameId) n++;
    return n;
  };
  const firstFrameContact = (frameId) => {
    for (const c of fingers.values()) if (c.frameId === frameId) return c;
    return null;
  };
  const notifyPinchFrames = () => {
    const active = new Set();
    if (drag?.kind === 'pinch') for (const c of fingers.values()) if (c.frameId !== null) active.add(c.frameId);
    for (const frameId of [...pinchedFrames]) {
      if (!active.has(frameId)) {
        pinchedFrames.delete(frameId);
        it.pages.get(frameId)?.page?.setPinch?.(false);
      }
    }
    for (const frameId of active) {
      if (!pinchedFrames.has(frameId)) {
        pinchedFrames.add(frameId);
        it.pages.get(frameId)?.page?.setPinch?.(true);
      }
    }
  };
  const updatePinch = () => {
    if (drag?.kind !== 'pinch' || !drag.pair) return;
    const a = fingers.get(drag.pair[0]), b = fingers.get(drag.pair[1]);
    if (!a || !b) return;
    const gap = Math.hypot(a.x - b.x, a.y - b.y), box = root.getBoundingClientRect();
    const zoom = Math.min(4, Math.max(0.03, drag.from[2] * gap / drag.gap)), by = zoom / drag.from[2];
    const [px, py] = [drag.mid[0] - box.left, drag.mid[1] - box.top], [nx, ny] = [(a.x + b.x) / 2 - box.left, (a.y + b.y) / 2 - box.top];
    return it.setView(nx - (px - drag.from[0]) * by, ny - (py - drag.from[1]) * by, zoom);
  };
  const syncPinch = (preferredPair = null) => {
    if (fingers.size < 2) {
      if (drag?.kind === 'pinch') setDrag(null);
      notifyPinchFrames();
      return;
    }
    const keys = [...fingers.keys()];
    const hasPreferred = preferredPair && preferredPair.length === 2 && fingers.has(preferredPair[0]) && fingers.has(preferredPair[1]);
    const pairAlive = drag?.kind === 'pinch' && drag.pair && fingers.has(drag.pair[0]) && fingers.has(drag.pair[1]);
    // Keep the active pair when the same two IDs survive in either order (no rebase on TouchList reorder).
    const hasPair = pairAlive && (!hasPreferred || (preferredPair.includes(drag.pair[0]) && preferredPair.includes(drag.pair[1])));
    if (!hasPair) {
      if (drag?.kind === 'move' && it.step) it.cancel();
      const [k1, k2] = hasPreferred ? preferredPair : [keys[0], keys[1]];
      const a = fingers.get(k1), b = fingers.get(k2);
      setDrag({ kind: 'pinch', pair: [k1, k2], far: 0, isMoving: true, gap: Math.hypot(a.x - b.x, a.y - b.y) || 1, mid: [(a.x + b.x) / 2, (a.y + b.y) / 2], from: [it.x, it.y, it.zoom] });
      notifyPinchFrames();
      return;
    }
    notifyPinchFrames();
    updatePinch();
  };
  const clearFrameFingers = (frameId, releaseAllDrags = false) => {
    let removed = false;
    for (const [key, contact] of [...fingers]) {
      if (contact.frameId === frameId) { fingers.delete(key); removed = true; }
    }
    if (pinchedFrames.delete(frameId)) it.pages.get(frameId)?.page?.setPinch?.(false);
    if (drag?.frameId === frameId && (releaseAllDrags || drag.inputKind === 'touch')) setDrag(null);
    else if (removed && drag?.kind === 'pinch') syncPinch();
  };
  it.releaseFrame = (frameId) => {
    clearFrameFingers(frameId, true);
    if (gestureOwner === frameId) gestureOwner = null;
    if (spaceFrame === frameId) { spaceFrame = null; isSpace = false; root.classList.remove('space'); }
  };

  // MARK: Pointer

  const start = (event, more) => { setDrag({ x: event.clientX, y: event.clientY, id: event.pointerId, far: event.pointerType === 'touch' ? 8 : 3, ...more }); };
  const pan = (event) => start(event, { kind: 'pan', from: [it.x, it.y], isMoving: true });

  root.addEventListener('pointerdown', (event) => {
    if (event.target.closest('.ui, button')) return;
    if (fingers.size < MAX_TOTAL_CONTACTS) fingers.set(event.pointerId, hostPoint(event.clientX, event.clientY, event.pointerType));
    root.setPointerCapture?.(event.pointerId);
    if (fingers.size >= 2) return syncPinch();
    if (it.closeMenu?.()) { event.preventDefault(); return; }
    const { clientX: x, clientY: y } = event;
    if (event.target.closest('.typing textarea')) { fingers.delete(event.pointerId); root.releasePointerCapture?.(event.pointerId); return; }
    if (event.button === 1 || isSpace) { event.preventDefault(); return pan(event); }
    if (event.button !== 0) return;
    const handle = event.target.closest('[data-handle]');
    const inWords = it.typing?.at(x, y);
    if (inWords !== null && inWords !== undefined && !handle) {
      event.preventDefault();
      if (event.detail === 2) return it.typing.word(inWords);
      if (event.detail > 2) return it.typing.all();
      it.typing.select(event.shiftKey ? it.typing.anchor : inWords, inWords);
      return start(event, { kind: 'words' });
    }
    event.preventDefault();
    if (document.activeElement !== root) root.focus({ preventScroll: true });
    if (it.typing) it.typing.end();
    if (handle && it.pick) return startSize(event, handle.dataset.handle);
    if (it.tool === 'hand') return pan(event);

    const [wx, wy] = it.toWorld(x, y);
    switch (it.tool) {
      // (On a phone a finger still moves the canvas, and two zoom.)
      case 'comment': return it.isPhone ? start(event, { kind: 'pan', from: [it.x, it.y], pressed: event.target }) : startComment(x, y, event.target);
      case 'note': it.setTool('select'); return it.addNote(wx - 20, wy - 20);
      case 'pen': return start(event, { kind: 'pen', points: [wx, wy].map(Math.round), isMoving: true });
      case 'frame': return start(event, { kind: 'newFrame', at: [wx, wy], far: 6 });
      case 'text': {
        const hit = it.hit(x, y, event.target);
        it.setTool('select');
        if (hit?.kind === 'thing' && Page.hasWords(hit.el)) { it.setPick(hit); return it.type(false, x, y); }
        return hit?.frame ? it.addWords(hit.frame, wx - hit.frame.x, wy - hit.frame.y) : it.design.isSlides ? null : it.addNote(wx - 20, wy - 20);
      }
    }
    const hit = it.hit(x, y, event.target);
    const isPicked = hit && it.pick && hit.kind === it.pick.kind && (hit.el ?? hit.frame ?? hit.note ?? hit.line) === (it.pick.el ?? it.pick.frame ?? it.pick.note ?? it.pick.line);
    // A press inside what is picked holds that, not what lies deeper in it.
    const holds = it.pick?.kind === 'thing' && hit?.kind === 'thing' && it.pick.el.contains(hit.el);
    if (it.isPhone || !it.canEdit) return start(event, { kind: it.canEdit && (isPicked || holds) && hit.kind !== 'line' && !(hit.kind === 'frame' && it.design.isSlides) ? 'move' : 'pan', hit, from: [it.x, it.y], tap: true });
    if (!hit) { start(event, { kind: 'pan', hit: null, from: [it.x, it.y], tap: true }); return; }
    if (hit.kind === 'frame' && !hit.isName && (!isPicked || it.design.isSlides)) return start(event, { kind: 'pan', hit, from: [it.x, it.y], tap: true });
    if (!isPicked && !holds) it.setPick(hit);
    start(event, { kind: hit.kind === 'line' ? 'none' : 'move', hit, holds: holds && !isPicked, tap: false });
  });

  root.addEventListener('pointermove', (event) => {
    const { clientX: x, clientY: y } = event;
    if (fingers.has(event.pointerId)) fingers.set(event.pointerId, hostPoint(x, y, event.pointerType));
    if (!drag) {
      if (event.pointerType === 'touch' || event.buttons) return;
      const isOver = it.tool === 'select' && !event.target.closest('.ui, [data-handle]') && it.canEdit && !it.typing ? it.hit(x, y, event.target) : null;
      const next = isOver?.kind === 'thing' && isOver.el !== it.pick?.el ? isOver : null;
      if (next?.el !== it.hover?.el) { it.hover = next; it.draw(); }
      return;
    }
    if (drag.kind === 'pinch') return updatePinch();
    if (event.pointerId !== drag.id) return;
    const dx = x - drag.x, dy = y - drag.y;
    if (!drag.isMoving) {
      if (Math.hypot(dx, dy) < drag.far) return;
      drag.isMoving = true;
      it.hover = null;
      if (drag.kind === 'move') startMove(event);
    }
    switch (drag.kind) {
      case 'pan': root.classList.add('panning'); return it.setView(drag.from[0] + dx, drag.from[1] + dy, it.zoom);
      case 'move': return move(dx / it.zoom, dy / it.zoom, event);
      case 'size': return size(dx / it.zoom, dy / it.zoom, event);
      case 'words': { const at = it.typing?.at(x, y, true); if (at !== null && at !== undefined) it.typing.select(it.typing.anchor, at); return; }
      case 'pen': { const [wx, wy] = it.toWorld(x, y).map(Math.round); if (Math.hypot(wx - drag.points.at(-2), wy - drag.points.at(-1)) * it.zoom >= 3 && drag.points.length < Design.most.points) { drag.points.push(wx, wy); sketch(drag.points); } return; }
      case 'newFrame': { const [wx, wy] = it.toWorld(x, y); drag.box = [Math.min(wx, drag.at[0]), Math.min(wy, drag.at[1]), Math.abs(wx - drag.at[0]), Math.abs(wy - drag.at[1])]; it.rubber = drag.box; return it.draw(); }
    }
  });

  const finish = (event, isCancelled) => {
    fingers.delete(event.pointerId);
    const done = drag;
    if (done?.kind === 'pinch') {
      syncPinch();
      return;
    }
    if (!done || done.id !== event.pointerId) return;
    setDrag(null);
    it.guides = [];
    it.rubber = null;
    if (isCancelled) { if (it.step) it.cancel(); sketch(null); return it.draw(); }
    if (done.kind === 'pen') {
      sketch(null);
      if (done.points.length >= 4 && it.design.lines.length < Design.most.lines) it.change([], () => it.design.lines.push({ id: it.freeID('line'), points: done.points }));
      return;
    }
    if (done.kind === 'newFrame') {
      const big = done.box && done.box[2] > 60 && done.box[3] > 60;
      it.setTool('select');
      if (big) it.addFrame(...done.box); else it.addFrame(done.at[0], done.at[1], 390, 844);
      return;
    }
    if (done.isMoving) { if (done.kind === 'move' || done.kind === 'size') it.commit(); return it.draw(); }
    if (done.kind === 'words' || done.kind === 'size') return;
    if (done.pressed) return startComment(event.clientX, event.clientY, done.pressed);
    // A tap.
    const { clientX: x, clientY: y } = event, now = performance.now();
    const isTwice = lastTap && now - lastTap.at < 400 && Math.hypot(x - lastTap.x, y - lastTap.y) < 12;
    lastTap = isTwice ? null : { at: now, x, y };
    if (isTwice && it.canEdit) return twice(x, y, done.hit);
    if (done.tap) it.setPick(it.canEdit ? done.hit ?? null : null);
    else if (done.holds) { /* a second press goes in: `twice` */ }
  };
  root.addEventListener('pointerup', (event) => finish(event, false));
  root.addEventListener('pointercancel', (event) => finish(event, true));

  // When finger 1 lands on the blank canvas and finger 2 lands on an interactive <iframe>, browsers deliver
  // finger 2's TouchEvents to the parent document (targeting the <iframe> element) without a second pointerdown.
  const syncRootTouches = (event) => {
    if (event.target.closest?.('.ui')) return;
    if (event.touches.length < 2) return;
    if (event.cancelable) event.preventDefault();
    // Reconcile only touch-typed parent pointer entries; never disturb live mouse/pen or frame contacts.
    for (const [key, contact] of [...fingers]) {
      if (typeof key === 'number' && contact.pointerType === 'touch') fingers.delete(key);
    }
    const activeIds = new Set();
    for (let i = 0; i < event.touches.length; i++) activeIds.add(`t:${event.touches[i].identifier}`);
    for (const [key, contact] of [...fingers]) {
      if (contact.isRootTouch && !activeIds.has(key)) fingers.delete(key);
    }
    const liveKeys = [];
    for (let i = 0; i < event.touches.length; i++) {
      const t = event.touches[i];
      const key = `t:${t.identifier}`;
      const existing = fingers.get(key);
      if (existing) {
        existing.x = t.clientX;
        existing.y = t.clientY;
        existing.sx = t.clientX;
        existing.sy = t.clientY;
        liveKeys.push(key);
      } else if (fingers.size < MAX_TOTAL_CONTACTS) {
        fingers.set(key, rootTouchPoint(t.clientX, t.clientY));
        liveKeys.push(key);
      }
    }
    syncPinch(liveKeys.length >= 2 ? liveKeys.slice(0, 2) : null);
  };
  const endRootTouches = (event) => {
    let changed = false;
    for (let i = 0; i < event.changedTouches.length; i++) {
      if (fingers.delete(`t:${event.changedTouches[i].identifier}`)) changed = true;
    }
    if (!event.touches.length) {
      for (const [key, contact] of [...fingers]) if (contact.isRootTouch) { fingers.delete(key); changed = true; }
      if (event.target?.tagName === 'IFRAME') {
        for (const [id, part] of it.pages) {
          if (part.page.view === event.target) { clearFrameFingers(id); changed = true; break; }
        }
      }
    }
    if (changed && drag?.kind === 'pinch') syncPinch();
  };
  root.addEventListener('touchstart', syncRootTouches, { passive: false });
  root.addEventListener('touchmove', syncRootTouches, { passive: false });
  root.addEventListener('touchend', endRootTouches, { passive: true });
  root.addEventListener('touchcancel', endRootTouches, { passive: true });

  /// Pressed twice: words are typed over, a note too, and a group opens to the thing pressed.
  const twice = (x, y, hit) => {
    if (hit?.kind === 'note') return it.typeNote(hit.note);
    if (hit?.kind === 'frame' && hit.isName) return it.renameFrame?.(hit.frame);
    if (hit?.kind !== 'thing') return hit ? it.setPick(hit) : null;
    const isIn = it.pick?.kind === 'thing' && it.pick.el.contains(hit.el) && it.pick.el !== hit.el;
    const target = isIn && !Page.hasWords(it.pick.el) ? it.hit(x, y, null, it.pick.el) ?? hit : hit;
    if (it.isPhone) return it.setPick(target);
    if (Page.hasWords(target.el) || Page.isControl(target.el)) { it.setPick(target); return it.type(false, x, y); }
    it.setPick(target.el === it.pick?.el ? it.hit(x, y, null, target.el) ?? target : target);
  };

  root.addEventListener('contextmenu', (event) => {
    if (event.target.closest('.ui') && !event.target.closest('.cover')) return;
    event.preventDefault();
    if (!it.canEdit || it.isPhone) return;
    if (it.typing) it.typing.end();
    const hit = it.hit(event.clientX, event.clientY, event.target);
    if (!(hit?.kind === 'thing' && it.pick?.kind === 'thing' && it.pick.el.contains(hit.el))) it.setPick(hit);
    it.openMenu?.(event.clientX, event.clientY);
  });

  // MARK: Moving, with lines that show what it stands level with

  const startMove = () => {
    const pick = it.pick;
    if (pick.kind === 'thing') {
      it.begin([pick.frame]);
      drag.begun = it.startOf(pick.el);
      drag.box = pick.el.getBoundingClientRect();
      const around = [...(pick.el.parentElement?.children ?? [])].filter((el) => el !== pick.el && !Page.silent.has(el.tagName)).slice(0, 60).map((el) => el.getBoundingClientRect()).filter((r) => r.width && r.height);
      around.push({ left: 0, top: 0, width: pick.frame.width, height: it.heightOf(pick.frame) });
      drag.level = { x: around.flatMap((r) => [r.left, r.left + r.width / 2, r.left + r.width]), y: around.flatMap((r) => [r.top, r.top + r.height / 2, r.top + r.height]) };
    } else {
      it.begin([]);
      const thing = pick[pick.kind];
      drag.begun = { x: thing.x, y: thing.y };
      if (pick.kind === 'frame') {
        drag.box = { left: thing.x, top: thing.y, width: thing.width, height: it.heightOf(thing) };
        const around = it.design.frames.filter((frame) => frame !== thing).map((frame) => ({ left: frame.x, top: frame.y, width: frame.width, height: it.heightOf(frame) }));
        drag.level = { x: around.flatMap((r) => [r.left, r.left + r.width]), y: around.flatMap((r) => [r.top, r.top + r.height]) };
      }
    }
  };

  const level = (dx, dy, isFree) => {
    it.guides = [];
    if (!drag.level || isFree) return [dx, dy];
    const near = 5 / it.zoom, b = drag.box, origin = it.pick.kind === 'thing' ? [it.pick.frame.x, it.pick.frame.y] : [0, 0];
    const best = (edges, lines) => {
      let found = null;
      for (const edge of edges) for (const line of lines) { const by = line - edge; if (Math.abs(by) <= near && (!found || Math.abs(by) < Math.abs(found.by))) found = { by, line }; }
      return found;
    };
    const sides = it.pick.kind === 'thing' ? [0, 0.5, 1] : [0, 1];
    const x = best(sides.map((k) => b.left + dx + b.width * k), drag.level.x), y = best(sides.map((k) => b.top + dy + b.height * k), drag.level.y);
    if (x) { dx += x.by; it.guides.push({ x: origin[0] + x.line }); }
    if (y) { dy += y.by; it.guides.push({ y: origin[1] + y.line }); }
    return [dx, dy];
  };

  const move = (dx, dy, event) => {
    if (!it.step) return;
    if (event.shiftKey) { if (Math.abs(dx) > Math.abs(dy)) dy = 0; else dx = 0; }
    [dx, dy] = level(dx, dy, command(event));
    const pick = it.pick;
    if (pick.kind === 'thing') it.moveBy(pick.el, drag.begun, dx, dy);
    else { const thing = pick[pick.kind]; thing.x = Math.round(drag.begun.x + dx); thing.y = Math.round(drag.begun.y + dy); it.show(true); }
    it.draw();
  };

  // MARK: Size

  const startSize = (event, corner) => {
    const pick = it.pick;
    it.begin(pick.kind === 'thing' ? [pick.frame] : []);
    start(event, { kind: 'size', corner, far: 1 });
    if (pick.kind === 'thing') { drag.begun = it.sizeStart(pick.el); drag.place = it.startOf(pick.el); drag.box = pick.el.getBoundingClientRect(); }
    else { const thing = pick[pick.kind]; drag.begun = { width: thing.width, height: pick.kind === 'frame' ? it.heightOf(thing) : thing.height, x: thing.x, y: thing.y }; }
  };

  const size = (dx, dy, event) => {
    if (!it.step) return;
    const pick = it.pick, { corner, begun } = drag, isLeft = corner.includes('l'), isTop = corner.includes('t');
    const wide = begun.width + (isLeft ? -dx : dx), tall = begun.height + (isTop ? -dy : dy);
    if (pick.kind === 'thing') {
      it.sizeTo(pick.el, event.shiftKey ? { ...begun, ratio: true } : begun, wide, tall);
      const now = pick.el.getBoundingClientRect();
      if (isLeft || isTop) {
        it.moveBy(pick.el, drag.place, 0, 0);
        const at = pick.el.getBoundingClientRect();
        it.moveBy(pick.el, drag.place, isLeft ? drag.box.right - (at.left + now.width) : 0, isTop && !begun.isWords ? drag.box.bottom - (at.top + now.height) : 0);
      }
    } else {
      const thing = pick[pick.kind], low = pick.kind === 'frame' ? 120 : 80;
      thing.width = Math.max(low, Math.round(wide));
      thing.height = Math.max(low - 20, Math.round(tall));
      if (isLeft) thing.x = begun.x + begun.width - thing.width;
      if (isTop) thing.y = begun.y + begun.height - thing.height;
      it.show(true);
    }
    it.draw();
  };

  const sketch = (points) => {
    let path = it.world.querySelector('.lines .now');
    if (!points) return path?.remove();
    if (!path) { path = document.createElementNS('http://www.w3.org/2000/svg', 'path'); path.classList.add('now'); it.world.querySelector('.lines').append(path); }
    path.setAttribute('d', 'M' + points.join(' '));
  };

  // MARK: A comment's place

  const startComment = (x, y, target) => {
    const pin = target.closest('.pin');
    if (pin) return;
    const hit = it.hit(x, y, target), frame = hit?.frame;
    if (!frame) { it.draft = null; it.openComment = null; return it.draw(); }
    const pick = hit.kind === 'thing' ? hit : { kind: 'frame', frame }, r = it.rectOfPick(pick), b = root.getBoundingClientRect();
    it.openComment = null;
    // Where in the part, and in its frame: the pin stands there once the part is gone.
    const within = (r) => [(x - b.left - r.left) / (r.width || 1), (y - b.top - r.top) / (r.height || 1)].map((k) => Math.round(Math.min(1, Math.max(0, k)) * 1000) / 1000);
    it.draft = { ...it.described(pick), at: within(r), on: within(it.rectOfPick({ kind: 'frame', frame })), text: '' };
    it.draw();
  };

  // MARK: Wheel and pinch

  const handleWheel = (deltaX, deltaY, deltaMode, ctrlKey, metaKey, shiftKey, clientX, clientY, pageHeight = root.clientHeight, source = ROOT_GESTURE) => {
    const unit = deltaMode === 1 ? 16 : deltaMode === 2 ? pageHeight : 1;
    if (ctrlKey || metaKey) {
      if (gestureOwner === source && ctrlKey) return;
      return it.zoomAt(Math.exp(-deltaY * unit * (ctrlKey ? 0.01 : 0.002)), clientX, clientY);
    }
    const [dx, dy] = shiftKey && !deltaX ? [deltaY, 0] : [deltaX, deltaY];
    // (A slide that is all in sight stays put.)
    if (it.design.isSlides && it.isFitted) return;
    it.setView(it.x - dx * unit, it.y - dy * unit, it.zoom);
  };
  root.addEventListener('wheel', (event) => {
    if (event.target.closest('.ui')) return;
    event.preventDefault();
    handleWheel(event.deltaX, event.deltaY, event.deltaMode, event.ctrlKey, event.metaKey, event.shiftKey, event.clientX, event.clientY, root.clientHeight, ROOT_GESTURE);
  }, { passive: false });
  // (A Mac's trackpad in WebKit.)
  let scale = 1;
  root.addEventListener('gesturestart', (event) => { event.preventDefault(); gestureOwner = ROOT_GESTURE; scale = 1; });
  root.addEventListener('gesturechange', (event) => { event.preventDefault(); if (fingers.size || gestureOwner !== ROOT_GESTURE) return; it.zoomAt(event.scale / scale, event.clientX, event.clientY); scale = event.scale; });
  root.addEventListener('gestureend', (event) => { event.preventDefault(); if (gestureOwner === ROOT_GESTURE) gestureOwner = null; });

  // MARK: Messages from opaque-origin interactive iframes (pinch/pan/wheel/shortcuts)

  const clampNum = (value, low, high) => typeof value === 'number' && Number.isFinite(value) ? Math.min(high, Math.max(low, value)) : null;
  const TOUCH_PHASES = new Set(['track', 'trackmove', 'start', 'panstart', 'move', 'end', 'cancel']);
  const frameForMessage = (event) => {
    if (event.origin !== 'null' || !event.source) return null;
    const data = event.data;
    if (!data || typeof data !== 'object' || data.__aereCanvas !== 1 || typeof data.token !== 'string') return null;
    for (const [id, part] of it.pages) {
      if (!part.page.isInteractive || !part.page.view?.isConnected) continue;
      if (part.page.view.contentWindow !== event.source || part.page.bridgeToken !== data.token) continue;
      const frame = it.frame(id);
      if (!frame || part.el.classList.contains('away') || it.isAwayFrame?.(frame)) return null;
      return { id, part, frame };
    }
    return null;
  };
  /// Maps a point in iframe-local CSS coordinates using the logical canvas transform (no rAF DOM lag).
  const logicalFramePoint = (frame, lx, ly) => {
    const x = clampNum(lx, -100000, 100000), y = clampNum(ly, -100000, 100000);
    if (x === null || y === null) return null;
    const b = root.getBoundingClientRect();
    return [b.left + it.x + (frame.x + x) * it.zoom, b.top + it.y + (frame.y + y) * it.zoom];
  };
  /// Ongoing iframe contacts require physical screen coordinates (`sx`/`sy`) so iframe CSS moves never feed back into deltas.
  const upsertFrameContact = (frameId, frame, t) => {
    const tid = clampNum(t?.id, -1e9, 1e9);
    if (tid === null || !Number.isInteger(tid)) return null;
    const sx = clampNum(t?.sx, -100000, 100000), sy = clampNum(t?.sy, -100000, 100000);
    if (sx === null || sy === null) return null;
    const key = `f:${frameId}:${tid}`;
    const existing = fingers.get(key);
    if (existing) {
      existing.x = existing.anchorX + (sx - existing.anchorSX);
      existing.y = existing.anchorY + (sy - existing.anchorSY);
      existing.sx = sx;
      existing.sy = sy;
      return key;
    }
    if (frameContactCount(frameId) >= MAX_FRAME_CONTACTS || fingers.size >= MAX_TOTAL_CONTACTS) return null;
    let anchor = null;
    const sibling = firstFrameContact(frameId);
    if (sibling && sibling.sx !== null && sibling.sy !== null) {
      anchor = [sibling.x + (sx - sibling.sx), sibling.y + (sy - sibling.sy)];
    }
    if (!anchor) anchor = logicalFramePoint(frame, t?.x, t?.y);
    if (!anchor) return null;
    fingers.set(key, { x: anchor[0], y: anchor[1], sx, sy, anchorX: anchor[0], anchorY: anchor[1], anchorSX: sx, anchorSY: sy, frameId });
    return key;
  };
  const reconcileFrameContacts = (frameId, frame, list) => {
    const keep = new Set();
    for (const t of list) {
      const key = upsertFrameContact(frameId, frame, t);
      if (key) keep.add(key);
    }
    for (const [key, contact] of [...fingers]) {
      if (contact.frameId === frameId && !keep.has(key)) fingers.delete(key);
    }
  };
  addEventListener('message', (event) => {
    if (it.mode !== 'interact') return;
    const found = frameForMessage(event);
    if (!found) return;
    const { id, frame } = found, msg = event.data, prefix = `f:${id}:`;
    if (msg.type === 'reset') return it.releaseFrame(id);
    if (msg.type === 'wheel') {
      const p = logicalFramePoint(frame, msg.clientX, msg.clientY);
      const dx = clampNum(msg.deltaX, -10000, 10000), dy = clampNum(msg.deltaY, -10000, 10000);
      const mode = msg.deltaMode === 1 || msg.deltaMode === 2 ? msg.deltaMode : 0;
      const pageHeight = clampNum(msg.pageHeight, 1, 100000) ?? root.clientHeight;
      if (!p || dx === null || dy === null) return;
      return handleWheel(dx, dy, mode, !!msg.ctrlKey, !!msg.metaKey, !!msg.shiftKey, p[0], p[1], pageHeight, id);
    }
    if (msg.type === 'gesture') {
      if (msg.phase === 'start') { gestureOwner = id; return; }
      if (msg.phase === 'end') { if (gestureOwner === id) gestureOwner = null; return; }
      if (fingers.size || msg.phase !== 'change' || gestureOwner !== id) return;
      const p = logicalFramePoint(frame, msg.clientX, msg.clientY);
      const factor = clampNum(msg.factor, 0.2, 5);
      if (!p || factor === null) return;
      return it.zoomAt(factor, p[0], p[1]);
    }
    if (msg.type === 'key') {
      if (msg.action === 'space') {
        const down = !!msg.down;
        if (down) { spaceFrame = id; isSpace = true; }
        else if (spaceFrame === id) { spaceFrame = null; isSpace = false; }
        return root.classList.toggle('space', isSpace);
      }
      if (msg.action === 'zoom') {
        if (msg.key === '0') return it.fit();
        if (msg.key === '=' || msg.key === '+') return it.zoomAt(1.25);
        if (msg.key === '-') return it.zoomAt(0.8);
      }
      if (msg.action === 'mode') {
        if (it.isStill || it.isPhone || it.design.isSlides) return;
        if (msg.key === '1') return it.setMode('interact');
        if (msg.key === '2') return it.setMode('edit');
        if (msg.key === '3') return it.setMode('comment');
      }
      return;
    }
    if (msg.type === 'middle' || msg.type === 'spacedrag') {
      const key = `${prefix}${msg.type}`;
      if (msg.phase === 'down') {
        const sx = clampNum(msg.sx, -100000, 100000), sy = clampNum(msg.sy, -100000, 100000);
        if (sx === null || sy === null) return;
        const p = logicalFramePoint(frame, msg.x, msg.y);
        if (!p) return;
        setDrag({ kind: 'pan', inputKind: msg.type, frameId: id, id: key, x: p[0], y: p[1], anchorX: p[0], anchorY: p[1], anchorSX: sx, anchorSY: sy, from: [it.x, it.y], isMoving: true, fromFrame: true });
      } else if (msg.phase === 'move' && drag?.kind === 'pan' && drag.inputKind === msg.type && drag.frameId === id && drag.id === key) {
        const sx = clampNum(msg.sx, -100000, 100000), sy = clampNum(msg.sy, -100000, 100000);
        if (sx === null || sy === null) return;
        const px = drag.anchorX + (sx - drag.anchorSX), py = drag.anchorY + (sy - drag.anchorSY);
        it.setView(drag.from[0] + (px - drag.x), drag.from[1] + (py - drag.y), it.zoom);
      } else if (msg.phase === 'up' && drag?.inputKind === msg.type && drag.frameId === id && drag.id === key) {
        setDrag(null);
      }
      return;
    }
    if (msg.type === 'touch') {
      if (!TOUCH_PHASES.has(msg.phase)) return;
      const list = Array.isArray(msg.touches) ? msg.touches.slice(0, MAX_FRAME_CONTACTS) : [];
      const changed = Array.isArray(msg.changed) ? msg.changed.slice(0, MAX_FRAME_CONTACTS) : [];
      if (msg.phase === 'track' || msg.phase === 'trackmove' || msg.phase === 'start') {
        reconcileFrameContacts(id, frame, list);
        if (fingers.size >= 2 || drag?.kind === 'pinch') syncPinch();
        return;
      }
      if (msg.phase === 'panstart') {
        if (!list.length) return;
        const key = upsertFrameContact(id, frame, { id: msg.id, x: msg.x, y: msg.y, sx: msg.sx, sy: msg.sy });
        reconcileFrameContacts(id, frame, list);
        if (fingers.size >= 2) return syncPinch();
        const c = key ? fingers.get(key) : null;
        if (!c) return;
        setDrag({ kind: 'pan', inputKind: 'touch', frameId: id, id: key, x: c.anchorX, y: c.anchorY, from: [it.x, it.y], isMoving: true, fromFrame: true });
        return;
      }
      if (msg.phase === 'move') {
        reconcileFrameContacts(id, frame, list);
        if (fingers.size >= 2 || drag?.kind === 'pinch') return syncPinch();
        if (drag?.kind === 'pan' && drag.inputKind === 'touch' && drag.frameId === id && fingers.has(drag.id)) {
          const c = fingers.get(drag.id);
          it.setView(drag.from[0] + (c.x - drag.x), drag.from[1] + (c.y - drag.y), it.zoom);
        }
        return;
      }
      if (msg.phase === 'end' || msg.phase === 'cancel') {
        for (const t of changed) {
          const tid = clampNum(t?.id, -1e9, 1e9);
          if (tid !== null && Number.isInteger(tid)) fingers.delete(prefix + tid);
        }
        if (list.length) reconcileFrameContacts(id, frame, list);
        else clearFrameFingers(id);
        if (fingers.size >= 2 || drag?.kind === 'pinch') syncPinch();
        else if (drag?.inputKind === 'touch' && drag.frameId === id && !fingers.has(drag.id)) setDrag(null);
      }
    }
  });

  // MARK: Keys

  const tools = { v: 'select', t: 'text', f: 'frame', n: 'note', p: 'pen', c: 'comment' };
  let kept = null;
  const isWriting = (el) => el && (el.localName === 'textarea' || (el.localName === 'input' && el.type !== 'range') || el.isContentEditable);

  document.addEventListener('keydown', (event) => {
    if (event.isComposing || isWriting(event.target)) return;
    const key = event.key.length === 1 ? event.key.toLowerCase() : event.key, pick = it.pick;
    const act = (body) => { event.preventDefault(); body(); };
    if (command(event) && !event.altKey) {
      if (key === 'z') return act(() => event.shiftKey ? it.redo() : it.undo());
      if (key === '0') return act(() => it.fit());
      if (key === '=' || key === '+') return act(() => it.zoomAt(1.25));
      if (key === '-') return act(() => it.zoomAt(0.8));
      if (!it.canEdit || it.mode === 'interact') return;
      if (key === 'y' && !isMac) return act(() => it.redo());
      if (key === 'd' && pick) return act(() => it.duplicate());
      if ((key === 'c' || key === 'x') && pick?.kind === 'thing') return act(() => { kept = pick.el.cloneNode(true); if (key === 'x') it.remove(); });
      if (key === 'v' && kept) return act(paste);
      return;
    }
    if (event.ctrlKey || event.metaKey) return;
    if (!event.altKey && !it.isStill && !it.isPhone && !it.design.isSlides && (key === '1' || key === '2' || key === '3')) {
      return act(() => it.setMode(key === '1' ? 'interact' : key === '2' ? 'edit' : 'comment'));
    }
    if (key === ' ' && !event.target.closest?.('button, [role="switch"]')) { if (!isSpace) { isSpace = true; root.classList.add('space'); } return event.preventDefault(); }
    if (key === 'Escape') {
      if (it.closeMenu?.()) return event.preventDefault();
      if (drag && it.step) { drag = null; it.guides = []; return act(() => it.cancel()); }
      if (it.draft || it.openComment) return act(() => { it.draft = null; it.openComment = null; it.draw(); });
      if (it.tool !== 'select') return act(() => it.setTool('select'));
      if (pick) return act(() => { const up = pick.kind === 'thing' ? it.pageOf(pick.frame).above(pick.el) : null; it.setPick(up ? { kind: 'thing', frame: pick.frame, el: up } : pick.kind === 'thing' ? { kind: 'frame', frame: pick.frame } : null); });
      return send({ escape: true });
    }
    if (event.target.closest?.('.ui') && (it.design.isSlides && event.target.closest('.strip') ? ['Enter'] : ['Enter', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown']).includes(key)) return;
    if (it.design.isSlides && (!pick || pick.kind === 'frame')) {
      const by = { ArrowUp: -1, ArrowLeft: -1, PageUp: -1, ArrowDown: 1, ArrowRight: 1, PageDown: 1 }[key];
      if (by) return act(() => it.turn(by));
    }
    if (!it.canEdit || it.mode === 'interact') return;
    if (tools[key] && !event.altKey && !it.isPhone) return act(() => it.setTool(tools[key]));
    if (!pick) return;
    if (key === 'Backspace' || key === 'Delete') return act(() => it.remove());
    if (key === 'Enter') return act(() => { if (pick.kind === 'note') it.typeNote(pick.note); else if (pick.kind === 'thing' && (Page.hasWords(pick.el) || Page.isControl(pick.el))) it.type(true); });
    const by = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[key];
    if (by && pick.kind !== 'line') act(() => {
      const [dx, dy] = by.map((k) => k * (event.shiftKey ? 10 : 1));
      if (pick.kind === 'thing') it.change([pick.frame], () => it.moveBy(pick.el, it.startOf(pick.el), dx, dy));
      else it.change([], () => { pick[pick.kind].x += dx; pick[pick.kind].y += dy; });
    });
  });
  document.addEventListener('keyup', (event) => { if (event.key === ' ') { spaceFrame = null; isSpace = false; root.classList.remove('space'); } });
  addEventListener('blur', () => {
    spaceFrame = null;
    isSpace = false;
    gestureOwner = null;
    root.classList.remove('space');
    for (const [key, contact] of [...fingers]) if (contact.frameId !== null || contact.isRootTouch) fingers.delete(key);
    for (const frameId of [...pinchedFrames]) { pinchedFrames.delete(frameId); it.pages.get(frameId)?.page?.setPinch?.(false); }
    if (drag?.kind === 'pinch' || drag?.fromFrame) setDrag(null);
    it.flush();
  });
  addEventListener('pagehide', () => { it.finish(); it.flush(); });

  const paste = () => {
    const pick = it.pick, frame = pick?.frame ?? it.slideAt() ?? it.design.frames[0], page = frame && it.pageOf(frame);
    if (!page?.body) return;
    let copy;
    it.change([frame], () => {
      copy = page.doc.importNode(kept, true);
      if (pick?.kind === 'thing') pick.el.after(copy); else page.body.append(copy);
      if (it.startOf(copy).isPlaced) it.moveBy(copy, it.startOf(copy), 24, 24);
    });
    it.setPick({ kind: 'thing', frame, el: copy });
  };

  // MARK: Typing in a page
  //
  // The page is asleep and may not even have our fonts, so it can't take the keys itself. A text field that nobody sees takes
  // them (and with it an input method, the system's corrections and dictation), the words go into the page as they come, and
  // the caret and the selection are drawn over it.

  class Typing {
    constructor(pick) {
      this.pick = pick;
      let el = pick.el;
      while (!Page.hasWords(el) && el.children.length === 1) el = el.children[0];
      this.el = el;
      it.beginWords(pick.frame, el);
      this.anchor = 0;
      this.area = make('textarea', 'keys', { 'aria-label': 'Words', spellcheck: 'false', autocapitalize: 'off' });
      this.area.value = Page.text(el);
      over.append(this.area);
      this.area.addEventListener('input', () => { Page.setText(this.el, this.area.value); this.wake(); });
      this.area.addEventListener('keydown', (event) => this.key(event));
      this.area.addEventListener('blur', () => setTimeout(() => { if (it.typing === this && document.activeElement !== this.area && document.hasFocus()) this.end(); }));
      this.listen = () => this.wake();
      document.addEventListener('selectionchange', this.listen);
      this.area.focus({ preventScroll: true });
    }

    wake() { this.since = performance.now(); it.draw(); }
    select(anchor, focus) {
      this.anchor = anchor;
      this.area.setSelectionRange(Math.min(anchor, focus), Math.max(anchor, focus), focus < anchor ? 'backward' : 'forward');
      this.wake();
    }
    all() { this.select(0, this.area.value.length); }
    word(at) {
      const text = this.area.value, isPart = (k) => k >= 0 && k < text.length && /[\p{L}\p{N}'’_]/u.test(text[k]);
      let [from, to] = [at, at];
      while (isPart(from - 1)) from--;
      while (isPart(to)) to++;
      this.select(from, to);
    }
    get focus() { return this.area.selectionDirection === 'backward' ? this.area.selectionStart : this.area.selectionEnd; }

    /// Where in the words a point of the screen is (`near`: also outside of them).
    at(x, y, near = false) {
      const b = root.getBoundingClientRect(), r = it.rectOf(this.pick.frame, this.el), [px, py] = [x - b.left, y - b.top];
      const isIn = px >= r.left - 2 && py >= r.top - 2 && px <= r.left + r.width + 2 && py <= r.top + r.height + 2;
      if (!isIn && !near) return null;
      const [wx, wy] = it.toWorld(b.left + Math.min(r.left + r.width - 1, Math.max(r.left + 1, px)), b.top + Math.min(r.top + r.height - 1, Math.max(r.top + 1, py)));
      return Page.offset(this.el, wx - this.pick.frame.x, wy - this.pick.frame.y) ?? this.area.value.length;
    }

    /// The caret before the letter at `offset`, in the page's own measure.
    caret(offset) {
      const doc = this.el.ownerDocument, range = doc.createRange(), text = this.area.value;
      const side = (from, isEnd) => {
        range.setStart(...Page.point(this.el, from));
        range.setEnd(...Page.point(this.el, from + 1));
        const rects = [...range.getClientRects()].filter((r) => r.height);
        const r = isEnd ? rects.at(-1) : rects[0];
        return r ? { x: isEnd ? r.right : r.left, top: r.top, height: r.height } : null;
      };
      const isLineEnd = offset >= text.length || text[offset] === '\n';
      const found = !isLineEnd ? side(offset, false) : offset > 0 && text[offset - 1] !== '\n' ? side(offset - 1, true) : null;
      if (found) return found;
      const r = this.el.getBoundingClientRect(), style = it.styleOf(this.el), tall = parseFloat(style.lineHeight) || parseFloat(style.fontSize) * 1.2;
      const lines = text.slice(0, offset).split('\n').length - 1, before = lines ? this.caret(text.lastIndexOf('\n', offset - 1)) : null;
      const x = style.textAlign === 'center' ? r.left + r.width / 2 : style.textAlign === 'right' || style.textAlign === 'end' ? r.right : r.left + parseFloat(style.paddingLeft);
      return { x, top: before ? before.top + tall : r.top + parseFloat(style.paddingTop), height: before?.height ?? tall };
    }

    rects() {
      const [from, to] = [this.area.selectionStart, this.area.selectionEnd];
      if (from === to) return [];
      const range = this.el.ownerDocument.createRange();
      range.setStart(...Page.point(this.el, from));
      range.setEnd(...Page.point(this.el, to));
      return [...range.getClientRects()].filter((r) => r.width && r.height);
    }

    key(event) {
      if (event.isComposing) return;
      event.stopPropagation();
      if (event.key !== 'ArrowUp' && event.key !== 'ArrowDown' && event.key !== 'Shift') this.column = null;
      if (event.key === 'Escape' || (event.key === 'Enter' && command(event))) { event.preventDefault(); this.end(); return root.focus({ preventScroll: true }); }
      if (event.key === 'Tab') return event.preventDefault();
      const isUp = event.key === 'ArrowUp', isDown = event.key === 'ArrowDown';
      const toStart = event.key === 'Home' || (event.metaKey && event.key === 'ArrowLeft'), toEnd = event.key === 'End' || (event.metaKey && event.key === 'ArrowRight');
      if (!(isUp || isDown || toStart || toEnd) || event.altKey || (event.metaKey && (isUp || isDown))) return;
      // Lines break where the page breaks them, which the field can't know.
      event.preventDefault();
      const caret = this.caret(this.focus), r = this.el.getBoundingClientRect(), mid = caret.top + caret.height / 2;
      const tall = parseFloat(it.styleOf(this.el).lineHeight) || caret.height;
      const y = isUp ? mid - tall : isDown ? mid + tall : mid;
      // Up and down keep to the column they set out from.
      if (!(isUp || isDown)) this.column = null; else this.column ??= caret.x;
      const x = toStart ? r.left + 1 : toEnd ? r.right - 1 : Math.min(r.right - 1, Math.max(r.left + 1, this.column));
      const next = y < r.top ? 0 : y > r.bottom ? this.area.value.length : Page.offset(this.el, x, y) ?? this.focus;
      this.select(event.shiftKey ? this.anchor : next, next);
    }

    end() {
      if (it.typing !== this) return;
      it.typing = null;
      document.removeEventListener('selectionchange', this.listen);
      this.area.remove();
      it.endWords();
      it.draw();
    }
  }

  /// Types over the words of what is picked: all of them chosen, or with the caret at a point of the screen.
  it.type = (isAll, x, y) => {
    const pick = it.pick;
    if (pick?.kind !== 'thing' || !it.canEdit || it.typing) return;
    it.typing = new Typing(pick);
    if (isAll) it.typing.all(); else { const at = it.typing.at(x, y, true); it.typing.word(at); }
    it.draw();
  };

  /// Typing in `el` begins and ends: one step, and none at all when the words are the same in the end.
  let writing = null;
  it.beginWords = (frame, el) => { it.begin([frame]); writing = { el, was: el.innerHTML }; Page.tidy(el); writing.text = Page.text(el); return writing.text; };
  it.endWords = () => { if (writing && Page.text(writing.el) === writing.text) writing.el.innerHTML = writing.was; writing = null; it.commit(); };
  it.setWords = (el, text) => { Page.setText(el, text); it.draw(); };
})();
