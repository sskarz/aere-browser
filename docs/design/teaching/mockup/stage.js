const TABS = { learn: 'Learn Aere', mail: 'Mail', cal: 'Calendar', kyoto: 'Kyoto in autumn', flights: 'Flights to Osaka', miso: 'Miso soup, properly', rail: 'Rail pass prices', kettle: 'Quiet kettles', ryokan: 'Small inns, Kyoto', lamps: 'Desk lamps' };
const IDS = Object.keys(TABS), CO = { learn: 'w', mail: 'b', cal: 'r', kyoto: 'r', flights: 'b', miso: 'y', rail: 'b', kettle: 'g', ryokan: 'r', lamps: 'y' };
const PAGES = {
 learn: ['Learn Aere', '', '', '', ''],
 kyoto: ['Slow Travel', 'Guide', 'Kyoto when the maples turn', 'Go in the third week of November and start early. The gardens open at half past eight, and for one quiet hour the red is all yours.', 'the bridge at Tofuku-ji'],
 flights: ['Skylark', 'Flights', 'San Francisco to Osaka', 'Saturday 14 November, one stop. The late departure lands in time for breakfast, and it is the cheaper of the two.', 'see both fares'],
 miso: ['Home Kitchen', 'Basics', 'Miso soup, properly', 'Never let it boil once the miso is in. Take the pan off the heat, whisk the paste through a ladle of stock, then stir it back.', 'how to make the stock'],
 rail: ['Railways', 'Passes', 'Is the rail pass worth it?', 'Only if you leave the city twice. For one return trip, two single tickets cost less.', 'compare the tickets'],
 kettle: ['Kettle Review', 'Tested', 'The quietest kettles', 'We boiled eleven of them next to a sleeping baby. Three passed.', 'the full table'],
 ryokan: ['Inn List', 'Places', 'Twelve small inns with a bath', 'Family run, under ten rooms, and all within a short walk of the river.', 'the one with the garden'],
 lamps: ['Desk', 'Tested', 'Desk lamps worth the money', 'A good one throws light where your hands are and none in your eyes.', 'our pick'],
 mail: ['Mail', 'Inbox', 'Three new messages', 'Your booking is confirmed. Dinner on Friday? The parcel is with a neighbour.', 'open the first one'],
 cal: ['Calendar', 'Today', 'A quiet Monday', 'One call at eleven, then nothing until dinner.', 'add something'],
 bridge: ['Slow Travel', 'Garden', 'The bridge at Tofuku-ji', 'Stand in the middle and look down: two thousand maples in one valley.', 'opening times'] };
const GROUPED = [{ f: 'Japan trip', c: ['kyoto', 'flights', 'rail', 'ryokan'] }, { f: 'Kitchen', c: ['miso', 'kettle'] }, 'lamps'];
const FIVE = ['kyoto', 'flights', 'miso', 'rail', 'kettle'];
const BASE = { sp: 'coral', pinned: ['mail', 'cal'], today: ['kyoto', 'flights', 'miso'], sel: 'kyoto', side: true, cur: [620, 420], curOn: true };
const PRACTICE = { sp: 'moss', pinned: [], today: FIVE, sel: 'kyoto', side: true, cur: [560, 430], curOn: false };
const hush = [200, { out: true }], gone = [220, { tip: null, out: false }];
const say = (t, b, x, y, target, more) => ({ t, b, x, y, target, ...more });
const click = (x, y) => [[60, { cur: [x, y] }], [720, { down: true }], [130, { down: false }]];
// Each scene: the state it starts from, then [wait in ms, change]. `still` is the step shown when motion is off.
const START = { bar: 1, split: 1, group: 1, capture: 1, hide: 1, ads: 1, cookies: 1, links: 1, archive: 1, sleep: 1 };
const HOME = { sp: 'coral', pinned: ['mail', 'cal'], today: ['learn', 'kyoto', 'flights'], sel: 'learn', side: true, split: null, tried: { bar: 1, split: 1, group: 1, capture: 1, hide: 1 } };
const SCENES = {
 split: { base: BASE, still: 12, steps: [
  ...click(120, 0), [80, { sel: 'flights' }], ...click(121, -1), [80, { sel: 'kyoto' }], ...click(120, 0), [80, { sel: 'flights' }],
  [900, { cur: [470, 350], tip: say('Side by side', 'Going back and forth between these two? Keep both on the page.', 268, 214, 'rows:kyoto,flights', { keys: '⌃⇧=', btn: 'Open Both', alt: 'Not Now' }) }],
  ...click('btn', 9), [60, { split: ['kyoto', 'flights'], sel: 'kyoto' }],
  [420, { tip: say('Side by side', 'Next time, drag a tab onto the page. It lands on the side you drop it.', 268, 214, 'rows:kyoto,flights', { pic: 'split', done: true, small: true }) }], [4600, {}], hush, gone, [1400, {}] ] },
 group: { base: { ...BASE, today: ['kyoto', 'miso', 'flights', 'kettle', 'rail', 'lamps', 'ryokan'], cur: [300, 400] }, still: 3, steps: [
  [500, { cur: [90, 300] }], [700, { cur: [96, 440] }], [700, { cur: [92, 330] }],
  [900, { cur: [330, 410], tip: say('Sort the pile', 'That’s a lot of loose tabs. Aere can put them into named folders, on this Mac.', 268, 168, 'sort', { keys: '⌃⌘T', btn: 'Sort My Tabs', alt: 'Not Now' }) }],
  [1700, {}], ...click('btn', 9), [60, { out: true, threads: true }], [220, { tip: null, out: false, cur: [420, 420] }], [1500, { threads: false, today: GROUPED }], [350, { toast: ['Grouped 6 tabs', 'Undo'] }],
  [500, { tip: say('Sorted', 'It’s always this button, next to Today.', 268, 168, 'sort', { done: true }) }], [3000, {}], hush, [220, { tip: null, out: false, toast: null }], [1200, {}] ] },
 capture: { base: { ...BASE, cur: [560, 150] }, still: 5, steps: [
  [500, { mac: [566, 142, 0, 0] }], [350, { mac: [566, 142, 286, 212], cur: [852, 354] }], [900, { mac: null }], [200, { macThumb: true }], [900, { cur: [700, 470] }],
  [500, { tip: say('Pictures, the easy way', 'Aere takes its own. Point at any part of the page, click, and it’s cut to the edge for you.', 268, 300, 'thumb', { keys: '⇧⌘2', btn: 'Try It', alt: 'Not Now' }) }],
  [1900, {}], ...click('btn', 9), [60, { out: true, macThumb: false, cap: 'none' }], [220, { tip: null, out: false, cap: 'h1', cur: [380, 210] }], [1100, { cap: 'art', cur: [700, 250] }], [900, { down: true }], [130, { down: false, cap: null, shot: true }],
  [600, { tip: say('Got it', 'The whole page works too: File, then Capture Whole Page.', 268, 380, 'shot', { done: true }) }], [3400, {}], hush, [220, { tip: null, out: false, shot: false }], [1000, {}] ] },
 fold: { base: { ...BASE, cur: [500, 480] }, still: 14, steps: [
  ...click(370, 306), [60, { sel: 'kyoto', go: 'bridge' }], ...click(166, 22), [60, { go: null }], ...click(370, 306),
  [60, { go: 'bridge' }], ...click(166, 22).slice(0, 2),
  [100, { down: false, go: null, tip: say('Just having a look?', 'Hold ⇧ and click the link. It opens over this page, and Esc puts it away.', 470, 380, 'link', { keys: '⇧ click', btn: 'Show Me', alt: 'Not Now' }) }],
  [1700, {}], ...click('btn', 9), [60, { out: true }], [220, { tip: null, out: false, cur: [370, 306] }], [760, { down: true, shift: true }], [150, { down: false, foldc: true }], [300, { shift: false }], [3000, { cur: [610, 470] }], [700, { foldc: false }], [1300, {}] ] },
 pin: { base: { ...BASE, pinned: ['cal'], today: ['kyoto', 'mail', 'miso'], sel: 'kyoto', cur: [420, 420] }, still: 4, steps: [
  ...click(110, 1), [60, { sel: 'mail' }], [1000, { cur: [430, 380], tip: say('Keep it close', 'You’ve opened Mail four days running. Pinned tabs stay put and never clear away.', 268, 196, 'row:mail', { btn: 'Pin Mail', alt: 'Not Now' }) }],
  [1700, {}], ...click('btn', 9), [60, { out: true }], [180, { tip: null, out: false, pinned: ['cal', 'mail'], today: ['kyoto', 'miso'] }],
  [500, { tip: say('There for good', 'Drag any tab up here to pin it. Drag it back down to let it go.', 268, 92, 'row:mail', { done: true }) }], [3200, {}], hush, gone, [1200, {}] ] },
 reopen: { base: { ...BASE, today: ['kyoto', 'ryokan', 'miso'], sel: 'ryokan', cur: [420, 420] }, still: 7, steps: [
  [60, { cur: [203, 299] }], [720, { down: true }], [130, { down: false, today: ['kyoto', 'miso'], sel: 'kyoto' }], [500, { cur: [300, 420] }], [500, { bar: { q: 'small in' } }],
  [900, { bar: { q: 'small inns', rows: [['Small inns, Kyoto', 'Closed just now'], ['small inns kyoto', 'Search']] } }], [300, {}],
  [200, { tip: say('Closed it by accident?', 'This brings it back just as it was: same place, same scroll, same everything.', 330, 300, 'result', { keys: '⇧⌘T', btn: 'Bring It Back', alt: 'Not Now' }) }],
  [1900, {}], ...click('btn', 9), [60, { out: true }], [180, { tip: null, out: false, bar: null, today: ['kyoto', 'ryokan', 'miso'], sel: 'ryokan' }], [2200, {}] ] },
 reader: { base: { ...BASE, cur: [560, 420] }, still: 5, steps: [
  [400, { zoom: 110 }], [650, { zoom: 125 }], [650, { zoom: 150 }], [300, {}], [400, {}], [300, { tip: say('Hard to read?', 'Reader keeps the words and drops the rest, at any size you like.', 560, 372, 'zoom', { keys: '⇧⌘R', btn: 'Open Reader', alt: 'Not Now' }) }],
  [1700, {}], ...click('btn', 9), [60, { out: true }], [180, { tip: null, out: false, zoom: null, reader: true }], [3200, {}], [300, { reader: false }], [800, {}] ] },
 keytag: { base: { ...BASE, cur: [420, 380] }, still: 9, steps: [
  ...click(92, 234), [60, { bar: { q: '' } }], [700, { bar: null }], ...click(92, 234).slice(1), [60, { bar: { q: '' } }], [600, { bar: null }],
  [450, { down: true, tag: { x: 160, y: 214, keys: '⌘T', label: 'does this too' } }], [130, { down: false, bar: { q: '' } }], [2300, { tagOut: true }], [260, { tag: null, tagOut: false }], [900, { bar: null }],
  [300, { sel: 'miso' }], [500, { cur: [203, 333] }], [700, { down: true }], [120, { down: false, today: ['kyoto', 'flights'], sel: 'kyoto', tag: { x: 226, y: 318, keys: '⌘W', label: 'closes the tab' } }], [2300, { tagOut: true }], [260, { tag: null, tagOut: false }], [900, {}] ] },
 tooltip: { base: { ...BASE, today: ['kyoto', 'miso', 'flights', 'kettle', 'rail'], cur: [420, 380] }, still: 3, steps: [
  [500, { cur: [198, 202] }], [1200, { hov: 'sort', help: { x: 214, y: 214, l: 'Sorts Today into folders', k: '⌃⌘T' } }], [1500, {}], [100, { help: { x: 214, y: 214, l: 'Sorts Today into folders', k: '⌃⌘T', pic: 'group' } }],
  [4800, { help: null, hov: null, cur: [92, 22] }], [900, { hov: 'side', help: { x: 104, y: 36, l: 'Tucks the sidebar away', k: '⌘S' } }], [1500, {}], [100, { help: { x: 104, y: 36, l: 'Tucks the sidebar away', k: '⌘S', pic: 'hide' } }], [4600, { help: null, hov: null }], [700, {}] ] },
 howdo: { base: { ...BASE, curOn: false }, still: 4, steps: [
  [500, { bar: { q: '' } }], [400, { bar: { q: 'how do i take' } }], [900, { bar: { q: 'how do i take a screenshot' } }], [250, { bar: { q: 'how do i take a screenshot', rows: [['Take a picture of any part', 'Show me'], ['Take a picture of the whole page', 'Show me'], ['how do i take a screenshot', 'Search']] } }],
  [1700, { bar: null, tip: say('Take a picture', 'Point at a part of the page and click. It’s cut to the edge for you.', 330, 130, 'none', { keys: '⇧⌘2', pic: 'capture', btn: 'Do It Now', alt: 'Close' }) }], [6200, { out: true }], gone, [600, {}] ] },
 pocket: { base: { ...BASE, today: ['kyoto', 'flights'], pocket: 1, learned: 2, cur: [420, 420] }, still: 9, steps: [
  [900, {}], ...click(96, 520), [60, { pocket: 2 }], [1500, {}], ...click(96, 440), [120, { tip: say('Side by side', 'Drag this tab onto the page and both stay open.', 268, 236, 'row:flights', { pic: 'split', small: true }) }],
  [2600, { cur: [90, 299], out: true }], [220, { tip: null, out: false }], [500, { down: true, drag: 'flights' }], [100, { cur: [760, 300] }], [900, { down: false, drag: null, split: ['kyoto', 'flights'] }], [500, { learned: 3 }], [2400, { pocket: 1 }], [1400, {}] ] },
 line: { base: { ...BASE, today: ['kyoto', 'miso', 'flights', 'kettle', 'rail'], curOn: false }, still: 1, steps: [[700, {}], [100, { tip: say('Sort the pile', 'One press puts loose tabs into named folders.', 330, 250, 'sort', { keys: '⌃⌘T', btn: 'Sort My Tabs', alt: 'Not Now' }) }], [3400, { out: true }], [220, { tip: null, out: false }], [500, { tip: say('Sorted', 'It’s always this button, next to Today.', 330, 250, 'sort', { done: true }) }], [3200, { out: true }], [220, { tip: null, out: false }], [500, {}]] },
 sheet: { base: { ...BASE, today: ['learn', 'kyoto', 'flights'], sel: 'learn', sheet: true, curOn: false, tried: START }, still: 0, steps: [[0, {}]] },
 again: { base: { ...BASE, mbar: 1, cur: [420, 300], tried: START }, still: 1, steps: [
  [900, { cur: [354, 2] }], [750, { mbar: 2 }], [500, { cur: [384, 27] }], [750, { mbar: 3 }], [260, { mbar: 1, today: ['learn', 'kyoto', 'flights', 'miso'], sel: 'learn', sheet: true }], [900, { cur: [560, 330] }], [2200, { cur: [202, 233] }], [700, { down: true }],
  [130, { down: false, sheet: false, today: ['kyoto', 'flights', 'miso'], sel: 'kyoto' }], [700, { bar: { q: '' } }], [500, { bar: { q: 'learn' } }], [500, { bar: { q: 'learn', rows: [['Learn Aere', 'Open'], ['Five quick moves', 'Start'], ['learn', 'Search']] } }], ...click(470, 168),
  [80, { bar: null, today: ['learn', 'kyoto', 'flights', 'miso'], sel: 'learn', sheet: true }], [3200, { sheet: false, today: ['kyoto', 'flights', 'miso'], sel: 'kyoto' }], [700, {}] ] },
 watch: { base: PRACTICE, auto: true, still: 1, steps: [
  [500, { curOn: true }], [300, { tip: 'go' }], [2200, {}], ...click(92, 200), [60, { out: true }], [180, { tip: null, out: false, bar: { q: '' } }], [500, { bar: { q: 'flights' } }], [500, { bar: { q: 'flights', rows: [['Flights to Osaka', 'Open tab'], ['flights to osaka november', 'Search']] } }], ...click(470, 168), [60, { bar: null, sel: 'flights' }],
  [500, { sel: 'kyoto', tip: 'split' }], [2200, { cur: [90, 266], out: true }], [700, { tip: null, out: false, down: true, drag: 'flights' }], [100, { cur: [760, 300] }], [900, { down: false, drag: null, split: ['kyoto', 'flights'] }],
  [900, { tip: 'sort' }], [2100, { out: true }], ...click(198, 170), [60, { tip: null, out: false, threads: true, cur: [420, 440] }], [1500, { threads: false, today: GROUPED.map((g) => g.f ? { f: g.f, c: g.c.filter((i) => FIVE.includes(i)) } : null).filter(Boolean) }],
  [1000, { tip: 'shot' }], [2300, { out: true }], [200, { tip: null, out: false, cap: 'h1', cur: [360, 200] }], [900, { cap: 'art', cur: [390, 420] }], [800, { down: true }], [130, { down: false, cap: null, shot: true }], [1500, { shot: false }],
  [300, { tip: 'hide' }], [2300, { out: true }], [200, { tip: null, out: false, side: false }], [1500, { side: true }], [700, { tip: 'end' }], [2400, { cur: [482, 345] }], [800, { out: true }], [220, { tip: null, out: false, ...HOME, sheet: true }], [900, { cur: [560, 420] }], [4200, {}] ] },
 walk: { base: PRACTICE, still: 1, steps: [[500, { tip: 'hello' }]], play: true } };
const WALK = {
 hello: say('Five quick moves?', 'About a minute, in a practice Space. None of your own tabs are touched.', 300, 250, 'none', { btn: 'Show Me', alt: 'Maybe Later' }),
 go: say('Go anywhere', 'Press these, or click New Tab. One bar searches, opens sites and finds tabs.', 268, 176, 'new', { keys: '⌘T', n: 1 }),
 split: say('Side by side', 'Drag this tab onto the page. Both stay open.', 268, 246, 'row:flights', { keys: '⌃⇧=', n: 2, drag: true }),
 sort: say('Sort the pile', 'One press puts loose tabs into named folders. Undo is always there.', 268, 112, 'sort', { keys: '⌃⌘T', n: 3 }),
 shot: say('Take a picture', 'Press these, then point at any part of the page and click.', 330, 190, 'none', { keys: '⇧⌘2', n: 4 }),
 hide: say('Just the page', 'Tuck the sidebar away. Press again, or touch the edge, to get it back.', 268, 60, 'side', { keys: '⌘S', n: 5 }),
 end: say('That’s the lot', 'The practice Space folds itself away. There are 37 more moves whenever you’re curious.', 300, 230, 'none', { btn: 'Start Browsing', alt: 'See Them All', done: true, n: 6 }) };
const MOVE = {}; LEARN.forEach((g) => g[1].forEach((m) => { MOVE[m[0]] = m; })); const ORDER = Object.keys(MOVE), PASSIVE = ['ads', 'cookies', 'links', 'archive', 'sleep'];
const TRY0 = { split: null, side: true, reader: false, foldc: false, shot: false, bar: null, toast: null, cap: null, sp: 'coral', pinned: ['mail', 'cal'], today: ['kyoto', 'flights', 'miso'], sel: 'kyoto' };
const AT = { bar: ['new', 268, 236], split: ['row:flights', 268, 300], group: ['sort', 268, 168], hide: ['side', 268, 60], fold: ['link', 470, 380], preview: ['link', 470, 380], pin: ['row:kyoto', 268, 250], sleep: ['row:miso', 268, 330] };
const DO = { bar: { bar: { q: 'flights', rows: [['Flights to Osaka', 'Open tab'], ['flights to osaka', 'Search']] } }, split: { split: ['kyoto', 'flights'] }, group: { today: [{ f: 'Japan trip', c: ['kyoto', 'flights'] }, { f: 'Kitchen', c: ['miso'] }] }, capture: { shot: true }, hide: { side: false }, fold: { foldc: true }, reader: { reader: true }, pin: { pinned: ['mail', 'cal', 'kyoto'], today: ['flights', 'miso'] }, reopen: { today: ['kyoto', 'ryokan', 'flights', 'miso'], sel: 'ryokan' }, spaces: { sp: 'blue', pinned: ['cal'], today: ['rail', 'miso'], sel: 'rail' } };
class Component extends DCLogic {
 constructor(p) { super(p); const k = SCENES[p.scene] ? p.scene : 'walk'; this.sc = SCENES[k]; this.k = k; this.state = this.at(this.sc.still); }
 at(n) { let s = { ...this.sc.base, step: 0 }; this.sc.steps.slice(0, n + 1).forEach((q) => { s = { ...s, ...this.fix(q[1], s) }; }); if (this.k === 'walk') s = { ...s, tip: 'hello' }; return s; }
 fix(ch, s) { const cur = ch.cur; if (cur && cur[0] === 'btn') { const c = typeof s.tip === 'string' ? WALK[s.tip] : s.tip; return { ...ch, cur: c ? [c.x + 60, c.y + 115] : s.cur }; } if (cur && cur[1] < 2) { const id = cur[1] === 1 ? 'mail' : cur[1] === 0 ? 'flights' : 'kyoto'; return { ...ch, cur: [cur[0], this.rows(s)[id].y + 15] }; } return ch; }
 componentDidMount() { this.mm = window.matchMedia('(prefers-reduced-motion: reduce)'); this.on = () => { clearTimeout(this.tm); if (this.quiet()) this.setState(this.at(this.sc.still)); else this.begin(); }; this.mm.addEventListener && this.mm.addEventListener('change', this.on); this.on(); }
 componentWillUnmount() { clearTimeout(this.tm); clearTimeout(this.t2); this.mm && this.mm.removeEventListener && this.mm.removeEventListener('change', this.on); }
 quiet() { return this.props.still === true || (this.mm && this.mm.matches); }
 blank() { return { sheet: false, det: null, trying: null, split: null, tip: null, out: false, bar: null, cap: null, mac: null, macThumb: false, shot: false, foldc: false, go: null, zoom: null, toast: null, tag: null, tagOut: false, help: null, hov: null, threads: false, reader: false, drag: null, down: false, shift: false, ...this.sc.base }; }
 begin() { this.setState(this.blank()); this.play(0); }
 play(i) { const q = this.sc.steps[i]; if (!q) { if (this.sc.play || this.sc.steps.length < 2) return; this.begin(); return; } this.tm = setTimeout(() => { this.setState((s) => this.fix(q[1], s)); this.play(i + 1); }, q[0]); }
 // ---- playing the five moves by hand
 tipTo(key, change) { this.setState({ out: true }); this.t2 = setTimeout(() => { this.setState({ tip: null, out: false, ...(change || {}) }); this.t2 = setTimeout(() => this.setState({ tip: key }), key === 'sort' || key === 'hide' ? 900 : 420); }, 200); }
 act(what) {
  const s = this.state; const t = s.tip; if (s.trying) return this.trial(what); if (this.k !== 'walk') return;
  if (what === 'btn') { if (t === 'hello') this.tipTo('go'); if (t === 'end') { this.setState({ out: true }); this.t2 = setTimeout(() => { this.setState({ tip: null, out: false, ...HOME, sheet: false, today: ['kyoto', 'flights', 'miso'], sel: 'kyoto' }); this.t2 = setTimeout(() => this.setState({ toast: ['Learn Aere is always in Help', 'Open'] }), 700); }, 200); } return; }
  if (what === 'alt' && t === 'end') { this.setState({ out: true }); this.t2 = setTimeout(() => this.setState({ tip: null, out: false, ...HOME, sheet: true }), 200); return; }
  if (what === 'x' || what === 'alt') { this.setState({ out: true }); this.t2 = setTimeout(() => { this.setState(this.blank()); this.t2 = setTimeout(() => this.setState({ tip: 'hello' }), 2400); }, 200); return; }
  const key = what === 'keys' ? t : what;
  if (key === 'go' && t === 'go') { this.setState({ out: true, bar: { q: '' } }); this.t2 = setTimeout(() => { this.setState({ tip: null, out: false, bar: { q: 'flights' } }); this.t2 = setTimeout(() => this.setState({ bar: { q: 'flights', rows: [['Flights to Osaka', 'Open tab'], ['flights to osaka november', 'Search']] } }), 500); }, 400); }
  if (key === 'pick' && s.bar) { this.setState({ bar: null, sel: 'flights' }); this.t2 = setTimeout(() => this.setState({ sel: 'kyoto', tip: 'split' }), 900); }
  if (key === 'split' && t === 'split') this.tipTo('sort', { split: ['kyoto', 'flights'], drag: null });
  if (key === 'sort' && t === 'sort') { this.setState({ out: true, threads: true }); this.t2 = setTimeout(() => { this.setState({ threads: false, tip: null, out: false, today: [{ f: 'Japan trip', c: ['kyoto', 'flights', 'rail'] }, { f: 'Kitchen', c: ['miso', 'kettle'] }] }); this.t2 = setTimeout(() => this.setState({ tip: 'shot' }), 1100); }, 1500); }
  if (key === 'shot' && t === 'shot') { this.setState({ out: true }); this.t2 = setTimeout(() => this.setState({ tip: null, out: false, cap: 'free' }), 200); }
  if (key === 'part' && s.cap === 'free') { this.setState({ cap: null, shot: true }); this.t2 = setTimeout(() => this.setState({ shot: false, tip: 'hide' }), 1700); }
  if (key === 'hide' && t === 'hide') { this.setState({ out: true, side: false }); this.t2 = setTimeout(() => { this.setState({ tip: null, out: false }); this.t2 = setTimeout(() => { this.setState({ side: true }); this.t2 = setTimeout(() => this.setState({ tip: 'end' }), 500); }, 1200); }, 200); }
 }
 // ---- trying one move from the Learn Aere page
 openPage() { this.setState((z) => ({ toast: null, sheet: true, det: null, sel: 'learn', today: ['learn', ...z.today.filter((q) => q !== 'learn')] })); }
 again5() { clearTimeout(this.t2); this.setState({ ...this.blank(), ...PRACTICE, sheet: false, det: null, tried: {} }); this.k = 'walk'; this.sc = SCENES.walk; this.t2 = setTimeout(() => this.setState({ tip: 'go' }), 700); }
 tryIt(id) { const m = MOVE[id], w = AT[id] || ['none', 330, 190]; this.setState({ sheet: false, det: null, trying: id, ...TRY0 }); clearTimeout(this.t2); this.t2 = setTimeout(() => this.setState({ tip: say(m[1], m[4][0], w[1], w[2], w[0], { keys: m[2], btn: DO[id] ? 'Do It for Me' : 'Got It', alt: 'Back' }) }), 450); }
 trial(what) {
  const id = this.state.trying, back = (ok) => { this.setState((z) => ({ ...TRY0, today: ['learn', 'kyoto', 'flights'], sel: 'learn', sheet: true, tip: null, out: false, trying: null, tried: ok ? { ...(z.tried || {}), [id]: 1 } : z.tried })); };
  const hit = what === 'btn' || what === 'keys' || { go: 'bar', sort: 'group', hide: 'hide' }[what] === id; clearTimeout(this.t2);
  if (!hit) { if (what !== 'x' && what !== 'alt') return; this.setState({ out: true }); this.t2 = setTimeout(() => back(false), 200); return; }
  this.setState({ out: true }); this.t2 = setTimeout(() => { this.setState({ tip: null, out: false, ...(DO[id] || {}) }); this.t2 = setTimeout(() => back(true), DO[id] ? 2200 : 300); }, 200);
 }
 xy(e) { const r = e.currentTarget.getBoundingClientRect(), k = r.width / 960; return [(e.clientX - r.left) / k - 16, (e.clientY - r.top) / k - 14]; }
 move(e) { if (!this.state.drag || this.k !== 'walk') return; this.setState({ cur: this.xy(e) }); }
 up() { if (this.k !== 'walk' || !this.state.drag) return; const inPage = this.state.cur[0] > 250; if (inPage) this.act('split'); else this.setState({ drag: null }); }
 // ---- where things are
 rows(s) {
  const o = {}, y0 = 114; s.pinned.forEach((id, i) => { o[id] = { x: 12, y: y0 + i * 33, w: 204 }; });
  const label = y0 + Math.max(1, s.pinned.length) * 33 + 12; let y = label + 60; const F = [];
  s.today.forEach((q) => { if (q.f) { F.push({ l: q.f, y }); y += 30; q.c.forEach((id) => { o[id] = { x: 30, y, w: 186 }; y += 31; }); } else { o[q] = { x: 12, y, w: 204 }; y += 33; } });
  return { ...o, _label: label, _f: F };
 }
 box(target, R) {
  const [k, v] = (target || 'none').split(':');
  if (k === 'row') return [R[v].x, R[v].y, R[v].w, 29];
  if (k === 'rows') { const a = v.split(',').map((i) => R[i]); return [12, a[0].y, 204, a[a.length - 1].y + 29 - a[0].y]; }
  return { sort: [184, R._label - 4, 28, 26], new: [14, R._label + 28, 104, 26], side: [80, 10, 26, 24], link: [297, 291, 152, 22], thumb: [764, 474, 140, 92], shot: [690, 420, 214, 146], zoom: [834, 70, 70, 30], result: [348, 154, 440, 32] }[k] || null;
 }
 ink(b, c) {
  const ry = c.y + 39, right = !b || b[0] + b[2] / 2 < c.x + c.w / 2, ex = right ? c.x : c.x + c.w, fx = right ? c.x + c.w : c.x, sg = right ? 1 : -1, P = [];
  const rule = [[ex, ry], [ex + sg * c.w * .33, ry - 1], [ex + sg * c.w * .66, ry + .8], [fx, ry - .4]];
  if (!b) return 'M' + rule.map((q) => q.map((v) => v.toFixed(1)).join(' ')).join('L');
  const cx = b[0] + b[2] / 2, cy = b[1] + b[3] / 2, rx = b[2] / 2 + 7, ryy = b[3] / 2 + 6, a0 = Math.atan2((ry - cy) / ryy, (ex - cx) / rx) - .5, T = Math.PI * 2 + .42;
  const at = (a, g) => { const C = Math.cos(a), S = Math.sin(a), n = .5; return [cx + Math.sign(C) * Math.abs(C) ** n * rx * g, cy + Math.sign(S) * Math.abs(S) ** n * ryy * g]; };
  for (let i = 0; i <= 64; i++) { const f = i / 64; P.push(at(a0 + f * T, 1 + .05 * f + .012 * Math.sin(f * 19))); }
  const e = P[64], d = P[62], L = Math.hypot(e[0] - d[0], e[1] - d[1]) || 1, far = Math.min(70, Math.hypot(ex - e[0], ry - e[1]) * .5), F = (v) => v.toFixed(1);
  return 'M' + P.map((q) => q.map(F).join(' ')).join('L') + `C${F(e[0] + (e[0] - d[0]) / L * far * .6)} ${F(e[1] + (e[1] - d[1]) / L * far * .6)} ${F(ex - sg * far)} ${F(ry)} ${F(ex)} ${F(ry)}L` + rule.slice(1).map((q) => q.map(F).join(' ')).join('L');
 }
 renderVals() {
  const s = this.state, R = this.rows(s), dark = this.props.dark === true, me = this, seen = (id) => R[id];
  const tip0 = typeof s.tip === 'string' ? WALK[s.tip] : s.tip, sp = s.split;
  const tabs = IDS.map((id) => { const r = R[id] || { x: -10, y: (this.last && this.last[id] ? this.last[id].y : 300), w: 204 }, on = s.sel === id || (sp && sp.includes(id));
   return { l: TABS[id], cls: 'tab' + (on ? sp ? ' st' : ' on' : '') + (s.drag === id ? ' lift' : ''), dot: 'dot c' + CO[id], tf: `translate(${r.x}px, ${r.y}px)`, w: r.w + 'px', o: R[id] ? 1 : 0, x: on && !sp && R[id] ? 1 : 0, pe: R[id] ? 'auto' : 'none',
    down: (e) => { if (me.k !== 'walk' || me.state.tip !== 'split' || id !== 'flights') return; e.preventDefault(); me.setState({ drag: 'flights', cur: [r.x + 80, r.y + 14] }); } }; });
  this.last = { ...(this.last || {}), ...R };
  const pg = s.go || s.sel, show = sp ? sp : [pg, null], big = !sp;
  const panes = [0, 1].map((i) => { const id = show[i], p = PAGES[id || 'flights'], half = !!sp; return { site: p[0], chip: p[1], h: p[2], b: p[3], link: p[4], cls: 'pane' + (half ? ' half' : '') + (s.reader ? ' rd' : '') + (s.zoom ? ' z' + s.zoom : ''), left: i ? half ? '50%' : '100%' : '0%', o: id ? 1 : 0, art: { [id || 'flights']: true }, col: 'c' + (CO[id] || 'r'),
   ph: 'part ph' + (s.cap === 'h1' && !i ? ' snap' : ''), pb: 'part pb', pa: 'part art' + (s.cap === 'art' && !i ? ' snap' : ''), hit: () => me.act('part') }; });
  let card = null, line = '', cue = null;
  if (tip0) { const w = tip0.w || 304, b = this.box(tip0.target, R); let y = tip0.y; card = { x: tip0.x, y, w }; line = this.ink(b, card);
   const tx = b ? b[0] + b[2] / 2 : tip0.x + 60, ty = b ? b[1] + b[3] / 2 : y + 160, cx = tip0.x + w - 78, ang = Math.atan2(ty - y, tx - cx); cue = { px: (Math.cos(ang) * 1.9).toFixed(2), py: (Math.sin(ang) * 2).toFixed(2) }; }
  const f = (v) => v == null ? '' : v, foldY = R._f, st = sp && seen(sp[0]) && seen(sp[1]) ? [Math.min(R[sp[0]].y, R[sp[1]].y), Math.max(R[sp[0]].y, R[sp[1]].y)] : null, near = st && st[1] - st[0] < 40;
  const thr = (ids) => { const ys = ids.filter((i) => R[i]).map((i) => R[i].y + 15).sort((a, b) => a - b); return ys.length < 2 ? 'M0 0' : 'M11 ' + ys[0] + ys.slice(1).map((y, i) => `C${1 - (ids.length % 2) * 5} ${ys[i] + 8} ${1 - (ids.length % 2) * 5} ${y - 8} 11 ${y}`).join(''); };
  const L = s.learned || 0, MOV = ['Go anywhere', 'Take a picture', 'Side by side', 'Sort the pile', 'Just the page'];
  const tried = s.tried || {}, caps = (k) => k ? k.includes(' ') ? k.split(' ').flatMap((l) => l.length === 2 && l !== 'Aa' ? [...l] : [l]).map((l) => ({ l })) : [...k].map((l) => ({ l })) : [];
  const fq = (s.find || '').trim().toLowerCase(), hitQ = (m) => !fq || (m[1] + ' ' + m[3] + ' ' + m[4].join(' ')).toLowerCase().includes(fq);
  const secs = LEARN.filter((g) => fq || !s.grp || s.grp === g[0]).map((g) => ({ l: g[0], cards: g[1].filter(hitQ).map((m) => ({ d: m[0], l: m[1], keys: caps(m[2]), cls: 'sc', ok: !!tried[m[0]], go: () => me.setState({ det: m[0] }) })) })).filter((g) => g.cards.length);
  const dm = s.det ? MOVE[s.det] : null, step = (n) => () => me.setState((z) => ({ det: ORDER[(ORDER.indexOf(z.det) + n + ORDER.length) % ORDER.length] }));
  const done = tip0 && tip0.done;
  return { root: 'app' + (dark ? ' dk' : '') + (this.quiet() ? ' still' : '') + (s.cap === 'free' ? ' capon' : '') + (s.drag ? ' dragging' : ''), win: 'win sp-' + s.sp + (s.side ? '' : ' noside') + (s.mbar ? ' low' : ''), tabs, panes, pinHint: !s.pinned.length,
   onMove: (e) => me.move(e), onUp: () => me.up(), todayY: `translateY(${R._label}px)`, folders: [0, 1].map((i) => foldY[i] ? { l: foldY[i].l, tf: `translate(12px, ${foldY[i].y}px)`, o: 1 } : { l: '', tf: 'translate(4px, 300px)', o: 0 }),
   addr: pg === 'learn' ? 'Learn Aere' : (PAGES[pg] || PAGES.kyoto)[0].toLowerCase().replace(/ /g, '') + '.com', sortCls: 'ib sort' + (s.hov === 'sort' || (tip0 && tip0.target === 'sort') ? ' hv' : ''), sideCls: 'ib' + (s.hov === 'side' ? ' hv' : ''),
   doNew: () => me.act('go'), doSort: () => me.act('sort'), doHide: () => me.act('hide'), doKeys: () => me.act('keys'), doBtn: () => me.act('btn'), doX: () => me.act('x'), doPick: () => me.act('pick'),
   staple: !!near, stY: near ? st[0] - 3 + 'px' : '0px', stH: near ? st[1] - st[0] + 35 + 'px' : '0px', threads: !!s.threads, thA: thr(['kyoto', 'flights', 'rail', 'ryokan']), thB: thr(['miso', 'kettle']),
   hasTip: !!tip0, tipCls: 'tip' + (s.out ? ' out' : '') + (done ? ' done' : ''), lineCls: 'line' + (s.out ? ' out' : ''), cueCls: 'cue' + (s.out ? ' out' : '') + (done ? ' yes' : ''), line, tx: card ? card.x + 'px' : 0, ty: card ? card.y + 'px' : 0, tw: card ? card.w + 'px' : 0, cx: card ? card.x + card.w - 112 + 'px' : 0, cy: card ? card.y - 35 + 'px' : 0,
   tt: tip0 ? tip0.t : '', tb: tip0 ? tip0.b : '', tkeys: tip0 ? caps(tip0.keys) : [], hasKeys: !!(tip0 && tip0.keys), hasBtn: !!(tip0 && tip0.btn), btn: tip0 ? tip0.btn : '', alt: tip0 ? tip0.alt : '', hasAlt: !!(tip0 && tip0.alt), hasPic: !!(tip0 && tip0.pic), pic: tip0 ? tip0.pic : 'split', open: !done, happy: !!done, look: cue ? `translate(${cue.px}px, ${cue.py}px)` : 'none',
   hasPips: !!(tip0 && tip0.n), pips: [1, 2, 3, 4, 5].map((i) => ({ cls: 'pip' + (tip0 && tip0.n > i ? ' ok' : tip0 && tip0.n === i ? ' now' : '') })), ghost: !!(tip0 && tip0.drag) && this.k === 'walk' && !s.drag && !s.out,
   bar: !!s.bar, q: s.bar ? s.bar.q : '', ph: !!(s.bar && !s.bar.q), hasRes: !!(s.bar && s.bar.rows), res: s.bar && s.bar.rows ? s.bar.rows.map((r, i) => ({ l: r[0], k: r[1], cls: 'res' + (i ? '' : ' on') })) : [],
   mac: !!s.mac, mx: s.mac ? s.mac[0] + 'px' : 0, my: s.mac ? s.mac[1] + 'px' : 0, mw: s.mac ? s.mac[2] + 'px' : 0, mh: s.mac ? s.mac[3] + 'px' : 0, macThumb: !!s.macThumb, shot: !!s.shot, foldc: !!s.foldc, shift: !!s.shift, zoom: !!s.zoom, zl: f(s.zoom) + '%', toast: !!s.toast, toastT: s.toast ? s.toast[0] : '', toastA: s.toast ? s.toast[1] : '', toastCls: 'toast' + (s.toast && s.toast[0].length > 20 ? ' wide' : ''), doToast: () => { if (s.toast && s.toast[1] === 'Open') me.openPage(); }, doAlt: () => me.act('alt'),
   capHint: !!s.cap, drop: !!s.drag && s.cur[0] > 250, tag: !!s.tag, tagCls: 'ktag' + (s.tagOut ? ' out' : ''), gx: s.tag ? s.tag.x + 'px' : 0, gy: s.tag ? s.tag.y + 'px' : 0, gkeys: s.tag ? caps(s.tag.keys) : [], gl: s.tag ? s.tag.label : '',
   help: !!s.help, hx: s.help ? s.help.x + 'px' : 0, hy: s.help ? s.help.y + 'px' : 0, hl: s.help ? s.help.l : '', hk: s.help ? s.help.k : '', hpic: !!(s.help && s.help.pic), hp: s.help && s.help.pic ? s.help.pic : 'group', helpCls: 'help' + (s.help && s.help.pic ? ' big' : ''),
   curOn: s.curOn || (!!s.drag && this.k !== 'walk') ? 1 : 0, ct: `translate(${s.cur[0]}px, ${s.cur[1]}px)`, curCls: 'cur' + (s.down ? ' dn' : ''), dragOn: !!s.drag, dt: `translate(${s.cur[0] - 60}px, ${s.cur[1] - 12}px) rotate(-3deg)`, dragCls: 'tab on held' + (this.k === 'walk' ? ' live' : ''),
   sheet: !!s.sheet, secs, none: !secs.length, find: s.find || '', onFind: (e) => me.setState({ find: e.target.value }), count: ORDER.filter((q) => tried[q]).length + ' of ' + ORDER.length, redo: () => me.again5(),
   rail: [['', 'Everything'], ...LEARN.map((g) => [g[0], g[0]])].map((g) => ({ l: g[1], n: g[0] ? LEARN.find((q) => q[0] === g[0])[1].length : ORDER.length, cls: 'rl' + ((s.grp || '') === g[0] && !fq ? ' on' : ''), go: (e) => { const b = e.currentTarget.closest('.sheet').querySelector('.lib'); if (b) b.scrollTop = 0; me.setState({ grp: g[0], find: '' }); } })),
   det: !!dm, dd: dm ? dm[0] : 'split', dl: dm ? dm[1] : '', dc: dm ? dm[3] : '', dkeys: dm ? caps(dm[2]) : [], dsteps: dm ? dm[4].map((l, i) => ({ l, n: i + 1 })) : [], dai: !!(dm && dm[5]), dok: !!(dm && tried[dm[0]]), dtry: !!(dm && !PASSIVE.includes(dm[0])), dself: !!(dm && PASSIVE.includes(dm[0])), dback: () => me.setState({ det: null }), dprev: step(-1), dnext: step(1), dgo: () => me.tryIt(s.det),
   mbar: !!s.mbar, mdrop: s.mbar > 1, mhelp: s.mbar > 1 ? 'on' : '', mlearn: 'mi' + (s.mbar === 3 ? ' on' : ''),
   pk: !!s.pocket, pkCls: 'pk' + (s.pocket === 2 ? ' open' : ''), pkN: L + ' of 5', moves: MOV.map((l, i) => ({ l, cls: 'mv' + (i < L ? ' ok' : ''), ok: i < L })), pkPips: MOV.map((_, i) => ({ cls: 'pip' + (i < L ? ' ok' : '') })) };
 }
}
