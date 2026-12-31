//
//  canvas-design.js
//  Aere's design canvas (docs/features/designs.md): what design.json says, and what a dial does to a page. No screen here.
//
//  An agent writes design.json, so nothing in it is trusted: `read` keeps only what the canvas can draw. The apps do the same
//  to a page they show or send (`ArtifactDesign` in Swift); both are held to Canvas/design-cases.json.
//

const Design = (() => {
  const most = { frames: 40, pages: 24, covers: 24, notes: 100, lines: 400, points: 4000, dials: 24, options: 12, side: 20000, place: 200000, name: 60, words: 2000 };
  const gap = 96;
  /// How large a slide is. (PowerPoint's own shape.)
  const slide = { width: 1280, height: 720 };

  const number = (value, low, high, otherwise) => typeof value === 'number' && Number.isFinite(value) ? Math.min(high, Math.max(low, value)) : otherwise;
  const line = (value, limit) => typeof value === 'string' ? value.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+/gu, ' ').trim().slice(0, limit) : '';
  const list = (value, limit) => Array.isArray(value) ? value.filter((item) => item && typeof item === 'object' && !Array.isArray(item)).slice(0, limit) : [];
  const isID = (value) => typeof value === 'string' && /^[a-z][a-z0-9-]{0,39}$/i.test(value);

  /// A file of the design's own: "page.html", "screens/pay.html".
  const isFile = (value) => typeof value === 'string' && value.length <= 200 && /\.html?$/i.test(value)
    && !/[\\:?#%\p{Cc}\p{Cf}]/u.test(value) && value.split('/').every((part) => part !== '' && !part.startsWith('.'));

  /// A colour as CSS writes it, and nothing more: it is put into a page's style.
  const isColour = (value) => typeof value === 'string' && value.length <= 60
    && (/^#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i.test(value) || /^(?:rgb|rgba|hsl|hsla|oklch|oklab|lab|lch)\([0-9a-z.,%/ +-]*\)$/i.test(value) || /^[a-z]{3,24}$/i.test(value));

  const free = (wanted, taken) => {
    let id = wanted, count = 2;
    while (taken.has(id)) id = `${wanted}-${count++}`;
    taken.add(id);
    return id;
  };

  const readDial = (raw, taken) => {
    if (!isID(raw.id) || taken.has(raw.id)) return null;
    const dial = { id: raw.id, name: line(raw.name, most.name) || raw.id, kind: raw.kind };
    const options = Array.isArray(raw.options) ? raw.options.filter((item) => typeof item === 'string').slice(0, most.options) : [];
    switch (raw.kind) {
      case 'color':
        dial.options = options.filter(isColour);
        dial.value = isColour(raw.value) ? raw.value : dial.options[0];
        if (!dial.value) return null;
        break;
      case 'range':
        dial.min = number(raw.min, -10000, 10000, 0);
        dial.max = number(raw.max, -10000, 10000, 100);
        if (dial.max <= dial.min) return null;
        dial.step = number(raw.step, 0.001, dial.max - dial.min, 1);
        dial.unit = typeof raw.unit === 'string' && /^(?:[a-z]{1,4}|%)?$/i.test(raw.unit) ? raw.unit : '';
        dial.value = number(raw.value, dial.min, dial.max, dial.min);
        break;
      case 'switch':
        dial.value = raw.value !== false;
        break;
      case 'choice':
        dial.options = options.map((item) => line(item, 40)).filter((item) => /^[\p{L}\p{N} ._-]+$/u.test(item));
        if (dial.options.length < 2) return null;
        dial.value = dial.options.includes(raw.value) ? raw.value : dial.options[0];
        break;
      default:
        return null;
    }
    taken.add(dial.id);
    return dial;
  };

  /// Slides are all alike, and stand in their order.
  const lineUp = (design) => design.frames.forEach((frame, k) => Object.assign(frame, slide, { x: k * (slide.width + gap), y: 0 }));

  /// What can be drawn of a design.json (its text, or what it says). Never throws.
  const read = (source) => {
    let raw = source;
    if (typeof source === 'string') { try { raw = JSON.parse(source); } catch { raw = null; } }
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) raw = {};
    const taken = new Set(), files = new Set();
    const design = { isSlides: raw.slides === true, pages: [], frames: [], notes: [], lines: [], dials: [] };
    if (Array.isArray(raw.pages)) {
      for (const item of raw.pages.slice(0, most.pages)) {
        const name = line(item, most.name);
        if (name && !design.pages.includes(name)) design.pages.push(name);
      }
    }
    let right = 0;
    for (const item of list(raw.frames, most.frames)) {
      if (!isFile(item.file) || files.has(item.file)) continue;
      files.add(item.file);
      const plain = item.file.split('/').pop().replace(/\.html?$/i, '');
      let framePage = line(item.page, most.name) || null;
      if (framePage && !design.pages.includes(framePage)) {
        if (design.pages.length < most.pages) design.pages.push(framePage);
        else framePage = design.pages[0] || null;
      }
      const covers = [];
      if (Array.isArray(item.covers)) {
        for (const entry of item.covers.slice(0, most.covers)) {
          const label = line(entry, most.name);
          if (label && !covers.includes(label)) covers.push(label);
        }
      }
      const frame = {
        id: free(isID(item.id) ? item.id : (plain.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^[^a-z]+|-+$/g, '').slice(0, 30) || 'frame'), taken),
        name: line(item.name, most.name) || plain,
        file: item.file,
        width: Math.round(number(item.width, 40, most.side, 1280)),
        // Without one, the frame is as tall as its page.
        height: item.height === undefined || item.height === null ? null : Math.round(number(item.height, 40, most.side, 800)),
        ...(framePage ? { page: framePage } : {}),
        ...(covers.length ? { covers } : {}),
      };
      frame.x = Math.round(number(item.x, -most.place, most.place, right));
      frame.y = Math.round(number(item.y, -most.place, most.place, 0));
      right = Math.max(right, frame.x + frame.width + gap);
      design.frames.push(frame);
    }
    if (design.isSlides) { design.pages = []; design.frames.forEach((frame) => { delete frame.covers; }); lineUp(design); }
    else if (design.pages.length >= 2) {
      const fallback = design.pages[0];
      for (const frame of design.frames) {
        if (!frame.page || !design.pages.includes(frame.page)) frame.page = fallback;
      }
    }
    for (const item of design.isSlides ? [] : list(raw.notes, most.notes)) {
      design.notes.push({
        id: free(isID(item.id) ? item.id : 'note', taken),
        x: Math.round(number(item.x, -most.place, most.place, 0)), y: Math.round(number(item.y, -most.place, most.place, 0)),
        width: Math.round(number(item.width, 80, 2000, 240)), height: Math.round(number(item.height, 60, 2000, 180)),
        text: typeof item.text === 'string' ? item.text.slice(0, most.words) : '',
      });
    }
    for (const item of design.isSlides ? [] : list(raw.lines, most.lines)) {
      const points = Array.isArray(item.points) ? item.points.slice(0, most.points) : [];
      if (points.length < 4 || points.length % 2 || !points.every((value) => typeof value === 'number' && Math.abs(value) <= most.place)) continue;
      design.lines.push({ id: free(isID(item.id) ? item.id : 'line', taken), points });
    }
    const names = new Set();
    for (const item of list(raw.dials, most.dials)) {
      const dial = readDial(item, names);
      if (dial) design.dials.push(dial);
    }
    return design;
  };

  /// One thing to a line: short to read for an agent, and a change is a line.
  const write = (design) => {
    const part = (name, items) => `  "${name}": ${items.length ? `[\n${items.map((item) => `    ${JSON.stringify(item)}`).join(',\n')}\n  ]` : '[]'}`;
    const frames = design.frames.map(({ height, page, covers, ...frame }) => design.isSlides ? { id: frame.id, name: frame.name, file: frame.file } : { ...frame, ...(height === null ? {} : { height }), ...(page ? { page } : {}), ...(covers?.length ? { covers } : {}) });
    const head = [...(design.isSlides ? ['  "slides": true'] : []), ...(design.pages?.length ? [`  "pages": ${JSON.stringify(design.pages)}`] : [])];
    return `{\n${[...head, part('frames', frames), ...['notes', 'lines', 'dials'].filter((name) => design[name].length).map((name) => part(name, design[name]))].join(',\n')}\n}\n`;
  };

  /// What the dials do to a page: custom properties (`var(--round)`), and for switches and choices an attribute on <html>
  /// (`html[data-card="off"]`). Three times `:root`, so that a page's own defaults don't win.
  const dialled = (dials) => {
    const styles = [], attributes = {};
    for (const dial of dials) {
      if (dial.kind === 'color') styles.push(`--${dial.id}:${dial.value}`);
      if (dial.kind === 'range') styles.push(`--${dial.id}:${dial.value}${dial.unit}`);
      if (dial.kind === 'switch') attributes[`data-${dial.id.toLowerCase()}`] = dial.value ? 'on' : 'off';
      if (dial.kind === 'choice') attributes[`data-${dial.id.toLowerCase()}`] = dial.value;
    }
    return { css: styles.length ? `:root:root:root{${styles.join(';')}}` : '', attributes };
  };

  return { read, write, dialled, isColour, isFile, line, lineUp, most, gap, slide, free };
})();

if (typeof module !== 'undefined') module.exports = Design;
