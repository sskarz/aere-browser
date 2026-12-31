//
//  canvas-page.js
//  Aere's design canvas: one frame's page.
//
//  The page is an agent's, so it is drawn in an iframe that is sandboxed without `allow-scripts`: nothing in it runs, no
//  link is followed, no form is sent, and the canvas may still read and change what is in it. It is written into the empty
//  iframe instead of loaded, because the artifacts' rules allow no frame an address (`frame-src 'none'`). WebKit calls no
//  listener on a document whose scripts are off, not even ours: so all pointers and keys are the canvas's own.
//

/// Before the next picture on the screen. A canvas that isn't on one (Aere draws the small picture of a design in a view nobody sees) has none:
/// there it is soon.
const soon = (body) => {
  let isDone = false;
  const once = () => { if (!isDone) { isDone = true; body(); } };
  requestAnimationFrame(once);
  setTimeout(once, 150);
};

const Page = (() => {
  const inline = new Set(['B', 'I', 'EM', 'STRONG', 'SPAN', 'BR', 'SMALL', 'SUB', 'SUP', 'U', 'S', 'MARK', 'CODE', 'ABBR', 'TIME', 'Q', 'CITE', 'KBD', 'WBR', 'FONT', 'INS', 'DEL']);
  const silent = new Set(['SCRIPT', 'STYLE', 'TEMPLATE', 'NOSCRIPT', 'HEAD', 'META', 'LINK', 'TITLE']);
  const pictures = new Set(['IMG', 'PICTURE', 'VIDEO', 'CANVAS', 'svg']);
  const own = 'data-aere-own';

  const docAll = (doc, sel) => Document.prototype.querySelectorAll.call(doc, sel);
  const docOne = (doc, sel) => Document.prototype.querySelector.call(doc, sel);
  const elAll = (el, sel) => Element.prototype.querySelectorAll.call(el, sel);
  const elOne = (el, sel) => Element.prototype.querySelector.call(el, sel);
  const hasWords = (el) => [...el.childNodes].some((node) => node.nodeType === 3 && node.data.trim());
  const isControl = (el) => el.tagName === 'BUTTON' || el.tagName === 'A' || el.getAttribute('role') === 'button';

  /// The thing a person means when they press `el`: a whole drawing, the paragraph around a bold word, the button around its words.
  const unit = (el) => {
    for (let up = el; up; up = up.parentElement) if (up.localName === 'svg') el = up;
    if (el.tagName === 'SOURCE' || el.parentElement?.tagName === 'PICTURE') el = el.closest('picture') ?? el;
    while (inline.has(el.tagName) && el.parentElement && el.parentElement.tagName !== 'BODY' && hasWords(el.parentElement)) el = el.parentElement;
    const control = el.parentElement?.closest('button, a, [role="button"]');
    if (control && elAll(control, '*').length <= 6) el = control;
    return el;
  };

  /// Whether a person can see the words in `node`: what an agent reads as theirs must be what they picked.
  const isSeen = (node) => {
    const doc = node.ownerDocument, view = doc.defaultView, range = doc.createRange(), page = doc.documentElement;
    range.selectNodeContents(node);
    const box = range.getBoundingClientRect();
    if (box.width < 2 || box.height < 2 || box.right <= 0 || box.bottom <= 0 || box.left >= Math.max(page.clientWidth, page.scrollWidth)) return false;
    const clear = (colour) => /^rgba\(.*, 0(\.0\d*)?\)$/.test(colour);
    const own = view.getComputedStyle(node.parentElement);
    if (own.visibility !== 'visible' || parseFloat(own.fontSize) < 6) return false;
    const isInk = own.webkitBackgroundClip === 'text' || own.backgroundClip === 'text';
    if (!isInk && clear(own.color)) return false;
    let isOnPaper = isInk;
    for (let at = node.parentElement; at; at = at.parentElement) {
      const style = view.getComputedStyle(at);
      if (parseFloat(style.opacity) < 0.1 || (style.clip !== 'auto' && style.position === 'absolute') || /^inset\((50|100)%/.test(style.clipPath)) return false;
      if (style.overflowX !== 'visible' || style.overflowY !== 'visible') { const r = at.getBoundingClientRect(); if (r.width < 2 || r.height < 2 || (at !== page && at !== doc.body && (box.right <= r.left || box.left >= r.right || box.bottom <= r.top || box.top >= r.bottom))) return false; }
      // Ink in the very colour of its paper.
      if (!isOnPaper && style.backgroundImage !== 'none') isOnPaper = true;
      if (!isOnPaper && !clear(style.backgroundColor)) { if (style.backgroundColor === own.color) return false; isOnPaper = true; }
    }
    return true;
  };
  /// The words of `el` that can be seen, in one line.
  const seenWords = (el, limit = 80) => {
    const walker = el.ownerDocument.createTreeWalker(el, 4);
    let found = '', count = 0;
    for (let node = walker.nextNode(), last = null; node && found.length < limit * 4 && count < 400; node = walker.nextNode()) {
      if (!node.data.trim() || silent.has(node.parentElement.tagName)) { if (node.data) found += ' '; continue; }
      count++;
      if (!isSeen(node)) continue;
      const home = node.parentElement.closest('p, li, div, h1, h2, h3, h4, h5, h6, td, th, button, section, label, a');
      found += (last && last !== home ? ' ' : '') + node.data;
      last = home;
    }
    return line(found, limit);
  };

  const line = (text, limit) => text.replace(/[\p{Cc}\p{Cf}\s]+/gu, ' ').trim().slice(0, limit);
  const words = (el, limit = 80) => line(el.innerText ?? el.textContent ?? '', limit);

  const kind = (el) => {
    const tag = el.tagName, given = Design.line(el.getAttribute('data-name') ?? '', 40);
    if (given) return given;
    if (/^H[1-6]$/.test(tag)) return 'Heading';
    if (tag === 'BUTTON' || el.getAttribute('role') === 'button') return 'Button';
    if (tag === 'A') {
      const style = el.ownerDocument.defaultView.getComputedStyle(el);
      return parseFloat(style.paddingLeft) >= 6 && (style.backgroundColor !== 'rgba(0, 0, 0, 0)' || parseFloat(style.borderTopWidth) > 0) ? 'Button' : 'Link';
    }
    if (pictures.has(tag)) return 'Picture';
    if (['INPUT', 'TEXTAREA', 'SELECT', 'LABEL'].includes(tag)) return tag === 'LABEL' ? 'Label' : 'Field';
    if (tag === 'NAV') return 'Menu';
    if (tag === 'HEADER') return 'Header';
    if (tag === 'FOOTER') return 'Footer';
    if (tag === 'UL' || tag === 'OL') return 'List';
    if (tag === 'TABLE') return 'Table';
    if (tag === 'HR') return 'Line';
    return hasWords(el) ? 'Text' : 'Group';
  };

  const escape = (text) => CSS.escape(text);

  /// How to find `el` again: its id when that is the only one, else the way down to it.
  const selector = (el) => {
    const doc = el.ownerDocument, steps = [];
    for (let at = el; at && at !== doc.body && at !== doc.documentElement; at = at.parentElement) {
      if (at.id && at.id.length <= 40 && docAll(doc, '#' + escape(at.id)).length === 1) { steps.unshift('#' + escape(at.id)); return steps.join(' > '); }
      const same = [...at.parentElement.children].filter((child) => child.localName === at.localName);
      steps.unshift(escape(at.localName) + (same.length > 1 ? `:nth-of-type(${same.indexOf(at) + 1})` : ''));
    }
    return ['body', ...steps].join(' > ');
  };

  // MARK: Words. What is typed goes into the text nodes that are there, so a bold word in a line stays bold.

  /// The text nodes and line breaks of `el`, with where each begins in its words.
  const runs = (el) => {
    const found = [];
    let at = 0;
    const walk = (node) => {
      for (const child of node.childNodes) {
        if (child.nodeType === 3) { found.push({ node: child, at, length: child.data.length }); at += child.data.length; }
        else if (child.nodeType === 1 && child.tagName === 'BR') { found.push({ node: child, at, length: 1, isBreak: true }); at += 1; }
        else if (child.nodeType === 1 && !silent.has(child.tagName) && child.localName !== 'svg') walk(child);
      }
    };
    walk(el);
    return found;
  };

  /// The page's line breaks and indents between words don't show: take them out, so that what is typed over is what is seen.
  const tidy = (el) => {
    if (/^pre/.test(el.ownerDocument.defaultView.getComputedStyle(el).whiteSpace)) return;
    let open = true;  // at the start of a line, where a space doesn't show
    let last = null;
    for (const run of runs(el)) {
      if (run.isBreak) { if (last) last.data = last.data.replace(/ $/, ''); open = true; last = null; continue; }
      let text = run.node.data.replace(/[ \t\n\r\f]+/g, ' ');
      if (open) text = text.replace(/^ /, '');
      if (text !== run.node.data) run.node.data = text;
      if (text) { open = text.endsWith(' '); last = run.node; }
    }
    if (last) last.data = last.data.replace(/ $/, '');
  };

  const text = (el) => runs(el).map((run) => run.isBreak ? '\n' : run.node.data).join('');

  /// Makes `el` say `next`, changing only what is different.
  const setText = (el, next) => {
    const now = text(el);
    if (now === next) return;
    let from = 0;
    while (from < now.length && from < next.length && now[from] === next[from]) from++;
    let end = 0;
    while (end < now.length - from && end < next.length - from && now[now.length - 1 - end] === next[next.length - 1 - end]) end++;
    const upTo = now.length - end, added = next.slice(from, next.length - end), doc = el.ownerDocument;
    const all = runs(el);
    // New words belong to the run they stand in or right after ("bold|" goes on in bold), else to the one before which they stand.
    let home = all.find((run) => !run.isBreak && run.at < from && from <= run.at + run.length) ?? all.find((run) => !run.isBreak && run.at === from) ?? null;
    let offset = home ? from - home.at : 0;
    for (const run of all) {
      const low = Math.max(from, run.at), high = Math.min(upTo, run.at + run.length);
      if (low >= high) continue;
      if (run.isBreak) run.node.remove(); else run.node.data = run.node.data.slice(0, low - run.at) + run.node.data.slice(high - run.at);
    }
    if (!added) return;
    if (!home) {
      const node = doc.createTextNode(''), after = all.find((run) => run.isBreak && run.at >= from && run.node.isConnected), before = all.findLast((run) => run.isBreak && run.at < from && run.node.isConnected);
      if (after) after.node.before(node); else if (before) before.node.after(node); else el.append(node);
      home = { node }; offset = 0;
    }
    const lines = added.split('\n'), rest = home.node.data.slice(offset);
    home.node.data = home.node.data.slice(0, offset) + lines[0] + (lines.length === 1 ? rest : '');
    let last = home.node;
    lines.slice(1).forEach((piece, index) => {
      const br = doc.createElement('br'), node = doc.createTextNode(piece + (index === lines.length - 2 ? rest : ''));
      last.after(br, node);
      last = node;
    });
  };

  /// The place in the text node (or beside the break) at `offset` of `el`'s words.
  const point = (el, offset) => {
    const all = runs(el);
    for (const run of all) if (!run.isBreak && offset <= run.at + run.length && offset >= run.at) return [run.node, offset - run.at];
    const last = all.findLast((run) => run.at <= offset);
    if (last) return [last.node.parentNode, [...last.node.parentNode.childNodes].indexOf(last.node) + 1];
    return [el, 0];
  };

  /// Where `el`'s words are at `x`, `y` of the page (nil: not on them).
  const offset = (el, x, y) => {
    const doc = el.ownerDocument;
    let node, at;
    const place = doc.caretPositionFromPoint?.(x, y);
    if (place) [node, at] = [place.offsetNode, place.offset];
    else { const range = doc.caretRangeFromPoint?.(x, y); if (!range) return null; [node, at] = [range.startContainer, range.startOffset]; }
    if (!el.contains(node)) return null;
    const all = runs(el);
    if (node.nodeType === 3) { const run = all.find((item) => item.node === node); return run ? run.at + at : null; }
    const next = node.childNodes[at], after = next && all.find((run) => run.node === next || next.contains?.(run.node));
    if (after) return after.at;
    const inside = all.filter((run) => node.contains(run.node)).pop();
    return inside ? inside.at + (inside.isBreak ? 0 : inside.length) : null;
  };

  // MARK: The page

  class Page {
    constructor(name) {
      this.name = name;
      this.view = null;
      this.source = '';
      this.dials = [];
      this.file = '';
      this.frameId = '';
      this.bridgeToken = '';
      this.lastScale = 1;
      this.onReload = null;
      this.isInteractive = false;
    }

    static makeToken() {
      try {
        if (typeof crypto !== 'undefined' && crypto.getRandomValues) {
          const bytes = new Uint32Array(4);
          crypto.getRandomValues(bytes);
          return [...bytes].map((n) => n.toString(16).padStart(8, '0')).join('');
        }
      } catch {}
      return Math.random().toString(36).slice(2) + Date.now().toString(36);
    }

    static get interactiveCSS() {
      return 'html{-webkit-text-size-adjust:none}'
        + ':where(button,a,label,summary,[role="button"],[role="tab"],[role="menuitem"],[role="switch"],[role="checkbox"],[role="radio"],[role="option"],[onclick],[data-act],[data-top-act]){touch-action:manipulation;-webkit-tap-highlight-color:transparent}'
        + ':where(button,[role="button"],[role="tab"]){-webkit-user-select:none;user-select:none;-webkit-touch-callout:none}'
        + ':where(button,a,[role="button"],[role="tab"]):active{opacity:.78}';
    }

    /// Runs before untrusted board scripts inside opaque-origin `sandbox="allow-scripts"` iframes (no `allow-same-origin`).
    /// Forwards pinch/2-finger pan, non-scrollable 1-finger pan, WebKit gestures, wheel zoom/pan, Space-pan, zoom shortcuts,
    /// and middle-mouse pan to the parent canvas via `postMessage` without exposing parent DOM or blocking native taps.
    static interactiveBridgeScript(token, scale = 1) {
      const safeToken = JSON.stringify(String(token));
      const safeScale = Number.isFinite(scale) ? Math.min(4, Math.max(0.03, scale)) : 1;
      return `<script>(()=>{`
        + `const P=window.parent;if(!P||P===window)return;`
        + `const T=${safeToken};let S=${safeScale};`
        + `const post=P.postMessage.bind(P);`
        + `const add=window.addEventListener.bind(window);`
        + `const comp=window.getComputedStyle.bind(window);`
        + `const prevent=Event.prototype.preventDefault,stop=Event.prototype.stopPropagation;`
        + `const closest=Element.prototype.closest;`
        + `const hypot=Math.hypot,now=Date.now,isFin=Number.isFinite,min=Math.min,max=Math.max;`
        + `const send=(m)=>{m.__aereCanvas=1;m.token=T;try{post(m,'*')}catch{}};`
        + `const CTRL='button,a[href],label,summary,[role="button"],[role="tab"],[role="menuitem"],[role="switch"],[role="checkbox"],[role="radio"],[role="option"],[onclick],[data-act],[data-top-act]';`
        + `const SLIDER='[role="slider"]';`
        + `const NON_TEXT_INPUT={range:1,checkbox:1,radio:1,button:1,submit:1,reset:1,color:1,file:1,image:1};`
        + `const pathOf=(e)=>{try{const p=e.composedPath&&e.composedPath();if(p&&p.length)return p}catch{}const a=[];for(let n=e.target;n;n=n.parentNode)a.push(n);return a};`
        + `const isEditable=(e)=>{for(const n of pathOf(e)){if(!n||n.nodeType!==1)continue;const tag=n.localName;if(tag==='textarea'||tag==='select')return true;if(tag==='input'&&!NON_TEXT_INPUT[(n.type||'').toLowerCase()])return true;if(n.isContentEditable)return true}return false};`
        + `const isFieldOrSlider=(e)=>{for(const n of pathOf(e)){if(!n||n.nodeType!==1)continue;const tag=n.localName;if(tag==='input'||tag==='textarea'||tag==='select'||n.isContentEditable)return true;try{if(n.matches&&n.matches(SLIDER))return true}catch{}}return false};`
        + `const isCtrlEvent=(e)=>{for(const n of pathOf(e)){if(!n||n.nodeType!==1)continue;try{if(closest.call(n,CTRL))return true}catch{}}return false};`
        + `const isScrollOv=(v)=>v==='auto'||v==='scroll'||v==='overlay';`
        + `const docOv=(isX)=>{const hs=comp(document.documentElement),hv=isX?hs.overflowX:hs.overflowY;if(hv!=='visible')return hv;if(document.body){const bs=comp(document.body),bv=isX?bs.overflowX:bs.overflowY;if(bv!=='visible')return bv}return 'auto'};`
        + `const canAxis=(el,d,isX,ov)=>{if(!d||!isScrollOv(ov))return false;const s=comp(el);const m=isX?el.scrollWidth-el.clientWidth:el.scrollHeight-el.clientHeight;if(m<=1)return false;const p=isX?el.scrollLeft:el.scrollTop;if(isX&&s.direction==='rtl'){return d>0?p<-1:p>-m+1}return d>0?p<m-1:p>1};`
        + `const canScroll=(path,dx,dy)=>{const sc=document.scrollingElement;for(const n of path){if(!n||n.nodeType!==1)continue;if(n===sc){if(canAxis(n,dx,true,docOv(true))||canAxis(n,dy,false,docOv(false)))return true;continue}if(n===document.documentElement||n===document.body)continue;const s=comp(n);if(canAxis(n,dx,true,s.overflowX)||canAxis(n,dy,false,s.overflowY))return true}return false};`
        + `const ptOf=(t)=>{const o={id:t.identifier,x:t.clientX,y:t.clientY};if(isFin(t.screenX)&&isFin(t.screenY)){o.sx=t.screenX;o.sy=t.screenY}return o};`
        + `const pts=(l)=>{const o=[];for(let i=0;i<l.length&&i<8;i++)o.push(ptOf(l[i]));return o};`
        + `let single=null,pinching=false,hostPinch=false,suppress=null,gScale=1,spaceHeld=false,dragMode=null,dragId=null,dragEl=null;`
        + `const endDrag=(phase)=>{if(!dragMode)return;const mode=dragMode,el=dragEl,id=dragId;dragMode=null;dragEl=null;dragId=null;try{if(el&&el.releasePointerCapture&&id!==null)el.releasePointerCapture(id)}catch{}send({type:mode,phase})};`
        + `add('message',(e)=>{const d=e.data;if(e.source!==P||!d||typeof d!=='object'||d.__aereCanvasHost!==1||d.token!==T)return;if(d.type==='scale'&&isFin(d.scale))S=min(4,max(0.03,d.scale));else if(d.type==='pinch'){hostPinch=!!d.active;if(hostPinch&&single){single.consumed=true;single.pan=false;single.scroll=false}}});`
        + `add('click',(e)=>{if(!suppress)return;if(now()>=suppress.until){suppress=null;return}if(!e.isTrusted||e.detail<=0)return;const t=suppress.target;if(t){const hit=t===e.target||(t.contains&&t.contains(e.target))||(e.target&&e.target.contains&&e.target.contains(t));if(!hit)return}suppress=null;prevent.call(e);stop.call(e)},true);`
        + `add('wheel',(e)=>{if(!e.isTrusted)return;const u=e.deltaMode===1?16:e.deltaMode===2?window.innerHeight:1;const dx=e.shiftKey&&!e.deltaX?e.deltaY:e.deltaX,dy=e.shiftKey&&!e.deltaX?0:e.deltaY;if(!e.ctrlKey&&!e.metaKey&&canScroll(pathOf(e),dx*u,dy*u))return;if(e.cancelable)prevent.call(e);send({type:'wheel',clientX:e.clientX,clientY:e.clientY,deltaX:e.deltaX,deltaY:e.deltaY,deltaMode:e.deltaMode,pageHeight:window.innerHeight,ctrlKey:!!e.ctrlKey,metaKey:!!e.metaKey,shiftKey:!!e.shiftKey})},{capture:true,passive:false});`
        + `add('touchstart',(e)=>{if(!e.isTrusted)return;if(e.touches.length>=2){pinching=true;single=null;suppress=null;if(e.cancelable)prevent.call(e);send({type:'touch',phase:'start',touches:pts(e.touches)});return}`
        + `suppress=null;const t=e.touches[0];if(!t)return;const isField=isFieldOrSlider(e),isCtrl=isCtrlEvent(e);single={id:t.identifier,cx:t.clientX,cy:t.clientY,lx:t.clientX,ly:t.clientY,sx:isFin(t.screenX)?t.screenX:null,sy:isFin(t.screenY)?t.screenY:null,target:e.target,path:pathOf(e),isCtrl,isField,pan:false,scroll:false,consumed:hostPinch};send({type:'touch',phase:'track',touches:pts(e.touches)})},{capture:true,passive:false});`
        + `add('touchmove',(e)=>{if(!e.isTrusted)return;if(e.touches.length>=2||pinching){pinching=true;single=null;if(e.cancelable)prevent.call(e);send({type:'touch',phase:'move',touches:pts(e.touches)});return}`
        + `if(!single)return;const t=e.touches[0];if(!t||t.identifier!==single.id)return;`
        + `if(hostPinch){single.consumed=true;if(e.cancelable)prevent.call(e);send({type:'touch',phase:'move',touches:pts(e.touches)});return}`
        + `if(single.isField||single.scroll){send({type:'touch',phase:'trackmove',touches:pts(e.touches)});return}`
        + `if(!single.pan){const dist=(single.sx!==null&&single.sy!==null&&isFin(t.screenX)&&isFin(t.screenY))?hypot(t.screenX-single.sx,t.screenY-single.sy):hypot((t.clientX-single.cx)*S,(t.clientY-single.cy)*S);const slop=single.isCtrl?12:10;if(dist<slop){send({type:'touch',phase:'trackmove',touches:pts(e.touches)});return}`
        + `if(canScroll(single.path,-(t.clientX-single.lx),-(t.clientY-single.ly))){single.scroll=true;send({type:'touch',phase:'trackmove',touches:pts(e.touches)});return}`
        + `single.pan=true;single.consumed=true;if(e.cancelable)prevent.call(e);const ps={type:'touch',phase:'panstart',id:t.identifier,x:single.cx,y:single.cy,touches:pts(e.touches)};if(single.sx!==null&&single.sy!==null){ps.sx=single.sx;ps.sy=single.sy}send(ps)}`
        + `single.lx=t.clientX;single.ly=t.clientY;if(e.cancelable)prevent.call(e);send({type:'touch',phase:'move',touches:pts(e.touches)})},{capture:true,passive:false});`
        + `const endTouch=(phase)=>(e)=>{if(!e.isTrusted)return;const had=pinching||hostPinch||!!(single&&single.consumed);const target=pinching||hostPinch?null:(single?single.target:null);send({type:'touch',phase,changed:pts(e.changedTouches),touches:pts(e.touches)});if(!e.touches.length){if(had)suppress={until:now()+150,target};single=null;pinching=false;hostPinch=false}};`
        + `add('touchend',endTouch('end'),{capture:true,passive:true});`
        + `add('touchcancel',endTouch('cancel'),{capture:true,passive:true});`
        + `add('gesturestart',(e)=>{if(!e.isTrusted)return;if(e.cancelable)prevent.call(e);gScale=1;send({type:'gesture',phase:'start',factor:1,clientX:e.clientX,clientY:e.clientY})},{capture:true,passive:false});`
        + `add('gesturechange',(e)=>{if(!e.isTrusted)return;if(e.cancelable)prevent.call(e);const s=isFin(e.scale)&&e.scale>0?e.scale:1,f=s/(gScale||1);gScale=s;send({type:'gesture',phase:'change',factor:f,clientX:e.clientX,clientY:e.clientY})},{capture:true,passive:false});`
        + `add('gestureend',(e)=>{if(!e.isTrusted)return;if(e.cancelable)prevent.call(e);gScale=1;send({type:'gesture',phase:'end',factor:1,clientX:e.clientX,clientY:e.clientY})},{capture:true,passive:false});`
        + `add('pointerdown',(e)=>{if(!e.isTrusted)return;const mode=e.button===1?'middle':(e.button===0&&spaceHeld?'spacedrag':null);if(!mode)return;if(e.cancelable)prevent.call(e);dragMode=mode;dragId=e.pointerId;dragEl=e.target&&e.target.nodeType===1?e.target:null;try{if(dragEl&&dragEl.setPointerCapture)dragEl.setPointerCapture(e.pointerId)}catch{}const m={type:mode,phase:'down',x:e.clientX,y:e.clientY};if(isFin(e.screenX)&&isFin(e.screenY)){m.sx=e.screenX;m.sy=e.screenY}send(m)},{capture:true,passive:false});`
        + `add('pointermove',(e)=>{if(!e.isTrusted||!dragMode||e.pointerId!==dragId)return;const mask=dragMode==='middle'?4:1;if((e.buttons&mask)===0){endDrag('up');return}if(e.cancelable)prevent.call(e);const m={type:dragMode,phase:'move',x:e.clientX,y:e.clientY};if(isFin(e.screenX)&&isFin(e.screenY)){m.sx=e.screenX;m.sy=e.screenY}send(m)},{capture:true,passive:false});`
        + `const onPtrEnd=(e)=>{if(!dragMode||e.pointerId!==dragId)return;endDrag('up')};`
        + `add('pointerup',onPtrEnd,true);add('pointercancel',onPtrEnd,true);add('lostpointercapture',onPtrEnd,true);`
        + `add('keydown',(e)=>{if(!e.isTrusted||e.isComposing)return;if((e.metaKey||e.ctrlKey)&&!e.altKey&&(e.key==='='||e.key==='+'||e.key==='-'||e.key==='0')){if(isEditable(e))return;if(e.cancelable)prevent.call(e);send({type:'key',action:'zoom',key:e.key});return}if(e.key===' '&&!e.ctrlKey&&!e.metaKey&&!e.altKey&&!isFieldOrSlider(e)&&!isCtrlEvent(e)){if(e.cancelable)prevent.call(e);if(!spaceHeld){spaceHeld=true;send({type:'key',action:'space',down:true})}}},{capture:true,passive:false});`
        + `add('keyup',(e)=>{if(e.key===' '&&spaceHeld){spaceHeld=false;send({type:'key',action:'space',down:false})}},true);`
        + `add('blur',()=>{if(dragMode)endDrag('up');if(spaceHeld){spaceHeld=false;send({type:'key',action:'space',down:false})}});`
        + `add('pagehide',()=>{if(dragMode)endDrag('up');spaceHeld=false;single=null;pinching=false;hostPinch=false;suppress=null;send({type:'reset'})});`
        + `})()</script>`;
    }

    clearBridge() {
      this.bridgeToken = '';
      this.frameId = '';
    }

    postHost(message) {
      if (!this.isInteractive || !this.bridgeToken) return;
      try {
        this.view?.contentWindow?.postMessage({ __aereCanvasHost: 1, token: this.bridgeToken, ...message }, '*');
      } catch {}
    }

    setPinch(active) {
      this.postHost({ type: 'pinch', active: !!active });
    }

    setScale(scale) {
      if (!Number.isFinite(scale)) return;
      const clamped = Math.min(4, Math.max(0.03, scale));
      this.lastScale = clamped;
      this.postHost({ type: 'scale', scale: clamped });
    }

    get doc() {
      if (this.isInteractive) return null;
      try { return this.view?.contentDocument ?? null; } catch { return null; }
    }
    get body() { return this.doc?.body ?? null; }

    /// Computes this artifact version's origin and the board's own file URL so nested relative assets
    /// (`screens/app.css`, `../shared.js`, `#anchor`) resolve against the board's directory instead of `/`.
    static baseURL(file) {
      let origin = '';
      try {
        if (typeof location !== 'undefined' && location.protocol === 'aere-artifact:' && location.host) {
          origin = `${location.protocol}//${location.host}`;
        }
      } catch {}
      const clean = typeof file === 'string' && Design.isFile(file) ? file : '';
      if (!origin || !clean) return { origin, href: '' };
      const encoded = clean.split('/').map(encodeURIComponent).join('/');
      return { origin, href: `${origin}/${encoded}` };
    }

    static insertHead(html, guard) {
      const trimmed = html.replace(/^\uFEFF/, '');
      const doctype = /^\s*(?:<!--[\s\S]*?-->\s*)*<!doctype[^>]*>/i.exec(trimmed);
      if (doctype) return trimmed.slice(0, doctype[0].length) + guard + trimmed.slice(doctype[0].length);
      return guard + trimmed;
    }

    /// Strict local-only CSP for isolated opaque-origin `srcdoc` boards (no external CDN/network requests).
    static interactiveCSP(origin) {
      const srcOrigin = origin || "'self'";
      const baseRule = origin ? `base-uri ${origin}` : "base-uri 'none'";
      return `default-src 'none'; script-src ${srcOrigin} 'unsafe-inline'; style-src ${srcOrigin} 'unsafe-inline'; font-src ${srcOrigin} data:; img-src ${srcOrigin} data: blob:; media-src ${srcOrigin} data: blob:; connect-src 'none'; frame-src 'none'; form-action 'none'; ${baseRule}`;
    }

    /// Wraps untrusted board HTML for an opaque-origin `sandbox="allow-scripts"` iframe (NO `allow-same-origin`).
    static wrapInteractive(html, dials, file = '', bridge = null) {
      const { origin, href } = Page.baseURL(file);
      const { css, attributes } = Design.dialled(dials ?? []);
      const attrs = Object.entries(attributes).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0).map(([k, v]) => ` ${k}="${v}"`).join('');
      const dialHTML = (attrs ? `<html${attrs}>` : '') + `<style ${own}>noscript{display:none!important}${css}${bridge ? Page.interactiveCSS : ''}</style>`;
      const baseTag = href ? `<base href="${href}">` : '';
      const csp = Page.interactiveCSP(origin);
      const bridgeScript = bridge?.token ? Page.interactiveBridgeScript(bridge.token, bridge.scale) : '';
      const guard = `<meta http-equiv="Content-Security-Policy" content="${csp}">${baseTag}<script>for(const n of['RTCPeerConnection','webkitRTCPeerConnection','WebTransport']){try{delete window[n]}catch{}}</script>${bridgeScript}${dialHTML}`;
      return Page.insertHead(html, guard);
    }

    /// Draws `html` in `place`. The page before stays on top until this one stands, so nothing blinks.
    /// `interactive`: runs live JS in an opaque-origin `sandbox="allow-scripts"` iframe (strictly NO `allow-same-origin`).
    show(html, place, { width, height, ready, failed, interactive = false, file = '', frameId = '', scale = 1, onReload = null }) {
      const before = this.view, wasInteractive = this.isInteractive, wasFile = this.file, wasSource = this.source, wasFrameId = this.frameId, wasToken = this.bridgeToken, wasOnReload = this.onReload;
      const view = document.createElement('iframe');
      view.setAttribute('sandbox', interactive ? 'allow-scripts' : 'allow-same-origin');
      view.setAttribute('tabindex', interactive ? '0' : '-1');
      view.setAttribute('scrolling', interactive ? 'auto' : 'no');
      view.title = this.name;
      view.style.width = width + 'px';
      view.style.height = height + 'px';
      place.prepend(view);
      this.view = view;
      this.source = html;
      this.file = file;
      this.frameId = frameId;
      this.bridgeToken = interactive ? Page.makeToken() : '';
      this.lastScale = Number.isFinite(scale) ? Math.min(4, Math.max(0.03, scale)) : 1;
      this.onReload = onReload;
      this.isInteractive = interactive;
      let isDone = false;
      const done = () => {
        if (isDone) return;
        isDone = true;
        before?.remove();
        if (this.view === view) {
          if (this.isInteractive) this.setScale(this.lastScale);
          ready?.();
        }
      };
      const fail = () => {
        if (isDone) return;
        isDone = true;
        view.remove();
        if (this.view === view) {
          this.view = before;
          this.source = wasSource;
          this.file = wasFile;
          this.frameId = wasFrameId;
          this.bridgeToken = wasToken;
          this.onReload = wasOnReload;
          this.isInteractive = wasInteractive;
        }
        failed?.();
      };
      if (interactive) {
        let loadedOnce = false;
        view.addEventListener('load', () => {
          view.dataset.aereLoaded = '1';
          if (this.view === view) {
            if (loadedOnce) this.onReload?.();
            loadedOnce = true;
            this.setScale(this.lastScale);
          }
          soon(done);
        });
        setTimeout(done, 800);
        view.srcdoc = Page.wrapInteractive(html, this.dials, file, { token: this.bridgeToken, scale: this.lastScale });
        return;
      }
      const { href } = Page.baseURL(file);
      const editHTML = href ? Page.insertHead(html, `<base href="${href}" ${own}>`) : html;
      const doc = view.contentDocument;
      if (!doc) { fail(); return; }
      try {
        doc.open();
        doc.write(editHTML);
        doc.close();
      } catch {
        fail();
        return;
      }
      this.dial(this.dials);
      const waits = [...docAll(doc, 'link[rel~="stylesheet"], img')].filter((item) => item.localName === 'link' ? !item.sheet : !item.complete);
      if (!waits.length) { soon(done); return; }
      let left = waits.length;
      const one = () => { if (--left <= 0) soon(done); };
      // (WebKit calls no listener in there, so it is also looked at.)
      for (const item of waits) { item.addEventListener('load', one, { once: true }); item.addEventListener('error', one, { once: true }); }
      const began = performance.now();
      const look = () => {
        if (isDone || this.view !== view) return;
        const open = waits.some((item) => item.localName === 'link' ? !item.sheet : !item.complete);
        if (!open || performance.now() - began > 2500) done(); else setTimeout(look, 40);
      };
      setTimeout(look, 40);
    }

    /// Nothing in it moves any more: what ends is at its end, the rest stands where it is. For a page that is only looked at, and small.
    rest() {
      const { doc } = this;
      for (const move of doc?.getAnimations?.() ?? []) { try { if (move.effect.getComputedTiming().endTime === Infinity) move.pause(); else move.finish(); } catch { move.cancel(); } }
      // (An SVG's own are at their end after a minute, or go on for ever.)
      for (const drawing of doc ? docAll(doc, 'svg') : []) { drawing.setCurrentTime?.(60); drawing.pauseAnimations?.(); }
    }

    /// The dials as they stand, in a style and attributes of Aere's own: `html` leaves them out.
    dial(dials) {
      this.dials = dials;
      const doc = this.doc, root = doc?.documentElement;
      if (!root) return;
      const { css, attributes } = Design.dialled(dials);
      let style = doc.head ? elOne(doc.head, `style[${own}]`) : null;
      if (!style) { style = doc.createElement('style'); style.setAttribute(own, ''); (doc.head ?? root).prepend(style); }
      const all = 'noscript{display:none!important}' + css;
      if (style.textContent !== all) style.textContent = all;
      for (const name of this.dialled ?? []) if (!(name in attributes)) root.removeAttribute(name);
      for (const [name, value] of Object.entries(attributes)) root.setAttribute(name, value);
      this.dialled = Object.keys(attributes);
    }

    /// The page as it is now, as the text of its file.
    get html() {
      const doc = this.doc;
      if (!doc?.documentElement) return this.source;
      const root = doc.documentElement.cloneNode(true);
      for (const item of elAll(root, `[${own}]`)) item.remove();
      for (const name of this.dialled ?? []) root.removeAttribute(name);
      for (const item of elAll(root, '[style=""]')) item.removeAttribute('style');
      return (doc.doctype || /^\s*<!doctype/i.test(this.source) ? '<!doctype html>\n' : '') + root.outerHTML + '\n';
    }

    /// There is nothing at all in it.
    get isEmpty() { return !!this.body && !this.body.children.length && !this.body.textContent.trim(); }
    /// Nothing that shows: an empty page, or one that its scripts would have to draw.
    get isBlank() {
      if (this.isInteractive) return false;
      const body = this.body;
      if (!body) return true;
      if (words(body, 1)) return false;
      const plain = (style) => style.backgroundImage === 'none' && /^(?:rgba\(0, 0, 0, 0\)|transparent)$/.test(style.backgroundColor) && !parseFloat(style.borderTopWidth) && style.boxShadow === 'none';
      const view = this.doc.defaultView;
      return ![...elAll(body, '*')].slice(0, 400).some((el) => {
        if (silent.has(el.tagName)) return false;
        const box = el.getBoundingClientRect();
        if (box.width < 2 || box.height < 2) return false;
        return pictures.has(el.localName === 'svg' ? 'svg' : el.tagName) && el.tagName !== 'CANVAS' || ['INPUT', 'TEXTAREA', 'SELECT'].includes(el.tagName) || !plain(view.getComputedStyle(el));
      });
    }

    /// How tall the page is by itself.
    get tall() {
      const doc = this.doc;
      if (!doc?.body) return 0;
      const kept = this.view.style.height;
      this.view.style.height = '10px';
      const tall = Math.max(doc.documentElement.scrollHeight, doc.body.scrollHeight);
      this.view.style.height = kept;
      return tall;
    }

    /// Whether `el` is the whole page rather than something on it.
    isGround(el) {
      const doc = this.doc;
      if (el === doc.body || el === doc.documentElement) return true;
      const box = el.getBoundingClientRect(), view = doc.defaultView;
      return box.left <= 1 && box.top <= 1 && box.width >= view.innerWidth - 2 && box.height >= view.innerHeight - 2 && !pictures.has(el.localName === 'svg' ? 'svg' : el.tagName);
    }

    /// What is at `x`, `y` of the page. `inside`: one step further in than this (a double click).
    pick(x, y, inside = null) {
      const doc = this.doc;
      let deep = doc?.elementFromPoint(x, y);
      if (!deep || deep.ownerDocument !== doc) return null;
      let el = unit(deep);
      if (inside && inside !== deep && inside.contains(deep) && (el === inside || !inside.contains(el))) {
        for (el = deep; el.parentElement !== inside; el = el.parentElement);
      }
      return this.isGround(el) ? null : el;
    }

    /// What may be picked above `el` (nil: the frame itself).
    above(el) {
      const up = el.parentElement;
      return !up || this.isGround(up) ? null : up;
    }

    find(way) {
      try { const el = this.doc ? docOne(this.doc, way) : null; return el && !silent.has(el.tagName) ? el : null; } catch { return null; }
    }

    /// The way down to `el` by places, which still holds after the same page was drawn again.
    path(el) {
      const steps = [];
      for (let at = el; at && at !== this.body; at = at.parentElement) steps.unshift([...at.parentElement.children].indexOf(at));
      return steps;
    }

    at(steps) {
      let el = this.body;
      for (const step of steps) { el = el?.children[step]; if (!el) return null; }
      return el === this.body ? null : el;
    }

    /// The page's things for the list of layers: a group with one thing in it is that thing.
    layers(limit = 300) {
      const rows = [];
      const walk = (parent, depth) => {
        for (const el of parent.children) {
          if (rows.length >= limit) return;
          if (silent.has(el.tagName) || el.hasAttribute(own)) continue;
          const isLeaf = pictures.has(el.localName === 'svg' ? 'svg' : el.tagName) || hasWords(el) || isControl(el) || ['INPUT', 'TEXTAREA', 'SELECT'].includes(el.tagName);
          if (isLeaf) { rows.push({ el, depth, name: words(el, 40) || kind(el) }); continue; }
          const inner = [...el.children].filter((child) => !silent.has(child.tagName));
          if (inner.length === 1 && !el.getAttribute('data-name')) { walk(el, depth); continue; }
          if (!inner.length && el.getBoundingClientRect().height < 1) continue;
          rows.push({ el, depth, name: kind(el) });
          walk(el, depth + 1);
        }
      };
      if (this.body) walk(this.body, 0);
      return rows;
    }

    /// The colours it is made of, the most used first.
    colours(limit = 5) {
      const body = this.body, view = this.doc?.defaultView, count = new Map();
      if (!body) return [];
      const add = (value, weight) => {
        const parts = value.match(/^rgba?\((\d+), (\d+), (\d+)(?:, ([\d.]+))?\)$/);
        if (!parts || (parts[4] !== undefined && Number(parts[4]) < 1)) return;
        const hex = '#' + parts.slice(1, 4).map((part) => Number(part).toString(16).padStart(2, '0')).join('');
        count.set(hex, (count.get(hex) ?? 0) + weight);
      };
      for (const el of [body, ...elAll(body, '*')].slice(0, 400)) {
        if (silent.has(el.tagName)) continue;
        const style = view.getComputedStyle(el);
        add(style.backgroundColor, 3);
        if (hasWords(el)) add(style.color, 2);
      }
      return [...count].sort((a, b) => b[1] - a[1]).slice(0, limit).map(([hex]) => hex);
    }
  }

  return Object.assign(Page, { unit, kind, words, seenWords, selector, hasWords, isControl, tidy, text, setText, point, offset, runs, pictures, silent, own });
})();
