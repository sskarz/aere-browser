//
//  AgentSnapshotScript.swift
//  Aere Browser
//
//  (M18 Phase 1) The snapshot engine of the agent driver, run in the isolated `aere-agent` world (never the page
//  world). `core`: Playwright's aria tree builder and its 'ai' distiller (Apache-2.0, ported; see the header inside).
//  `aere`: Aere's compact format, stable role-coded refs, folding, "more" refs, modal scoping, hints, find, boxes and
//  the `globalThis.__aereAgent` API (contract in docs/features/m18-agent-driver.md).
//  The page never sees any of it: `__aereAgent` and the ref map live only in this world.
//

import Foundation

nonisolated enum AgentSnapshotScript {
    static let core = #"""
/**
 * Copyright (c) Microsoft Corporation.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// Ported for Aere Browser from Playwright (Apache-2.0): packages/injected/src/ariaSnapshot.ts (generateAriaTree,
// toAriaNode, computeAriaRef in its 'ai' mode), packages/injected/src/ariaSnapshotDistiller.ts (the 'ai' plugin
// chain) and packages/isomorphic/stringUtils.ts (normalizeWhiteSpace). Changes: plain JavaScript; the 'ai' options
// are fixed; refs here are internal keys for one build (Aere's own stable, role-coded refs are given out by the
// renderer below); the element is kept on the node as `el`; contenteditable roots become textboxes with their text
// as the value; input values are kept as `value` (never for password fields); YAML/JSON rendering, template
// matching and the persistent `_ariaRef` expando are left out.

setGlobalOptions({ browserNameForWorkarounds: 'webkit' });

// (Review round, #1672) Password, card and one-time-code fields (AgentTargetScript's classifier: a field that was a
// password earlier, `current-` / `new-password`, `cc-*`, `one-time-code`, card- or code-like labels) never show
// their value: what the user typed or revealed there reads `(hidden, N chars)` in read, inspect and diffs.
function isSecretField(element) {
  try {
    const T = globalThis.__aereAgentTarget;
    if (T && T.isSecret) return T.isSecret(element) || element.type === 'password';
  } catch (e) {}
  return element.type === 'password';
}

function normalizeWhiteSpace(text) {
  return String(text).replace(/[​­]/g, '').trim().replace(/\s+/g, ' ');
}

// The first <summary> child of a <details> (the one the browser renders as its toggle), with no role of its own.
function isDisclosureSummary(element) {
  if (element.nodeName !== 'SUMMARY' || element.hasAttribute('role')) return false;
  const parent = element.parentElement;
  if (!parent || parent.nodeName !== 'DETAILS') return false;
  for (let c = parent.firstElementChild; c; c = c.nextElementSibling)
    if (c.nodeName === 'SUMMARY') return c === element;
  return false;
}

// (2026-12-22) Things an agent acts on that have no control role of their own: something the page made draggable, or a
// cell, card or list item the keyboard can stop on (a spreadsheet's cells). They used to have no ref at all.
const HANDLE_ROLES = new Set(['generic', 'gridcell', 'cell', 'columnheader', 'rowheader', 'listitem', 'row', 'article']);
function isDraggableElement(element) {
  return element.getAttribute('draggable') === 'true';
}
function isHandle(node) {
  if (!node.ref) return false;
  if (isDraggableElement(node.el)) return true;
  if (!HANDLE_ROLES.has(node.role)) return false;
  const stop = node.el.getAttribute('tabindex');
  if (stop === null || !/^\s*-?\d+\s*$/.test(stop)) return false;
  // Roving focus: only one cell of a grid has tabindex 0, the others have -1.
  if (node.role === 'gridcell') return true;
  if (parseInt(stop, 10) < 0) return false;
  return node.role !== 'generic' || ((node.children.length > 0 || !!node.name) && node.children.every(c => typeof c === 'string'));
}

function hasPointerCursor(node) {
  return node.box.cursor === 'pointer';
}

// (QA) Deeper than this the tree builder stops descending: its recursion (and the distiller's, and the renderer's)
// would overflow the JavaScript stack on a 10,000-deep page. Real pages stay far below it.
const MAX_DOM_DEPTH = 1200;

// Whether `innerText` is all a <pre> shows: no field, picture or slot in it, nor something that draws itself.
function isPlainPre(pre) {
  return !pre.isContentEditable && !pre.querySelector('input,textarea,select,button,iframe,[contenteditable],img,svg,canvas,video,slot') &&
    !pre.shadowRoot && !Array.from(pre.querySelectorAll('*')).some(e => e.shadowRoot) && !!(pre.innerText || '').trim();
}

function generateAriaTree(rootElement, keepLines) {
  let nextKey = 0;
  const visited = new Set();
  const nameSourceElements = new Map();
  const snapshot = {
    root: { role: 'fragment', name: '', children: [], props: {}, box: computeBox(rootElement), receivesPointerEvents: true, el: rootElement },
    info: new Map(),
    refs: new Map(),
  };

  const computeRef = (node) => {
    if (!node.box.visible || !node.receivesPointerEvents)
      return;
    node.ref = 'k' + (++nextKey);
  };

  const toAriaNode = (element) => {
    const active = D.activeElement(element.ownerDocument) === element && D.hasFocus();
    if (element.nodeName === 'IFRAME' || element.nodeName === 'FRAME') {
      const node = { role: 'iframe', name: normalizeWhiteSpace(element.getAttribute('title') || element.getAttribute('name') || ''),
        children: [], props: {}, box: computeBox(element), receivesPointerEvents: true, active, el: element };
      computeRef(node);
      return node;
    }
    // (2026-12-23) A line break is a space in the words around it, not a thing of its own ("Main St<br>Oslo" read "Main StOslo").
    if (element.nodeName === 'BR') return null;
    // Text mode: code keeps its lines (`keepLines`), unless there are fields in it.
    if (keepLines && element.nodeName === 'PRE' && isPlainPre(element))
      return { role: 'preformatted', name: '', children: [], props: {}, box: computeBox(element), receivesPointerEvents: true, active, el: element };
    let role = getAriaRole(element) || 'generic';
    // (M18 finish) A <details>'s own <summary> is its disclosure button (what WebKit and the other engines expose to
    // assistive tech); Playwright's role table leaves it out, so it had no ref and a closed <details> could not be
    // opened by ref (real agents failed "find the item in the folded shelves", #1550).
    const disclosure = isDisclosureSummary(element);
    if (disclosure && role === 'generic')
      role = 'button';
    let editable = false;
    if ((role === 'generic' || role === 'paragraph' || role === 'group') && element.isContentEditable &&
        !(element.parentElement && element.parentElement.isContentEditable)) {
      role = 'textbox';
      editable = true;
    }
    if (role === 'presentation' || role === 'none')
      return null;
    const name = getElementAccessibleName(element, false);
    const receives = receivesPointerEvents(element);
    const box = computeBox(element);
    if (role === 'generic' && box.inline && D.childNodes(element).length === 1 && D.nodeType(D.childNodes(element)[0]) === Node.TEXT_NODE &&
        !isDraggableElement(element))
      return null;
    const result = { role, name: normalizeWhiteSpace(name.text), children: [], props: {}, box, receivesPointerEvents: receives, active, el: element };
    nameSourceElements.set(result, name.elements);
    computeRef(result);
    if (editable) {
      result.editable = true;
      const text = normalizeWhiteSpace(element.innerText || element.textContent || '');
      result.value = isSecretField(element) ? { secret: text.length } : text;
    }
    else if ((role === 'textbox' || role === 'searchbox') && element.isContentEditable) {
      // One with a role of its own: its text isn't among its children (a textbox has none), so it is said here.
      const text = normalizeWhiteSpace(element.innerText || element.textContent || '');
      result.value = isSecretField(element) ? { secret: text.length } : text;
    }
    if (kAriaCheckedRoles.includes(role)) result.checked = getAriaChecked(element);
    if (kAriaDisabledRoles.includes(role)) result.disabled = getAriaDisabled(element);
    if (kAriaExpandedRoles.includes(role)) result.expanded = getAriaExpanded(element);
    if (kAriaInvalidRoles.includes(role)) {
      const invalid = getAriaInvalid(element);
      result.invalid = invalid === 'false' ? false : invalid === 'true' ? true : invalid;
    }
    if (kAriaLevelRoles.includes(role)) result.level = getAriaLevel(element);
    if (kAriaPressedRoles.includes(role)) result.pressed = getAriaPressed(element);
    if (kAriaRequiredRoles.includes(role)) result.required = getAriaRequired(element);
    if (kAriaSelectedRoles.includes(role)) result.selected = getAriaSelected(element);
    if (disclosure && role === 'button' && result.expanded === undefined) result.expanded = !!element.parentElement.open;
    if (element instanceof HTMLInputElement || element instanceof HTMLTextAreaElement) {
      if (element.type !== 'checkbox' && element.type !== 'radio' && element.type !== 'file')
        result.value = isSecretField(element) ? { secret: element.value.length } : element.value;
    }
    if (element instanceof HTMLSelectElement)
      result.value = Array.from(element.selectedOptions || []).map(o => normalizeWhiteSpace(o.label || o.text)).join(', ');
    return result;
  };

  // (QA) One element the page has booby-trapped (a form whose named controls shadow `getAttribute`, `localName` and the
  // like) must not fail the whole read: its own line is skipped and its children are still walked.
  const visit = (ariaNode, node, parentElementVisible, level) => {
    try {
      visitNode(ariaNode, node, parentElementVisible, level);
    } catch (e) {
            try {
        for (let child = D.firstChild(node); child; child = D.nextSibling(child))
          visit(ariaNode, child, parentElementVisible, level + 1);
      } catch (e2) {}
    }
  };

  const visitNode = (ariaNode, node, parentElementVisible, level) => {
    if (visited.has(node) || level > MAX_DOM_DEPTH)
      return;
    visited.add(node);
    if (D.nodeType(node) === Node.TEXT_NODE && node.nodeValue) {
      if (!parentElementVisible)
        return;
      if (isTextNodeNotRendered(node))
        return;
      if (ariaNode.role !== 'textbox' && node.nodeValue)
        ariaNode.children.push(node.nodeValue || '');
      return;
    }
    if (D.nodeType(node) !== Node.ELEMENT_NODE)
      return;
    const element = node;
    const visibleForAria = !isElementHiddenForAria(element);
    const visible = visibleForAria || isElementVisible(element);
    const ariaChildren = [];
    if (element.hasAttribute('aria-owns')) {
      for (const id of element.getAttribute('aria-owns').split(/\s+/)) {
        const owned = D.getElementById(rootElement.ownerDocument, id);
        if (owned)
          ariaChildren.push(owned);
      }
    }
    const childAriaNode = visible ? toAriaNode(element) : null;
    if (childAriaNode && element.getAttribute('aria-hidden')?.toLowerCase() === 'true')
      childAriaNode.props['aria-hidden'] = 'true';
    let elementInfo;
    if (childAriaNode) {
      if (childAriaNode.ref) {
        elementInfo = { element, nameFromContentRefs: [] };
        snapshot.info.set(childAriaNode.ref, elementInfo);
        snapshot.refs.set(element, childAriaNode.ref);
      }
      ariaNode.children.push(childAriaNode);
    }
    if (!(childAriaNode && (childAriaNode.editable || childAriaNode.role === 'iframe' || childAriaNode.role === 'preformatted')))
      processElement(childAriaNode || ariaNode, element, ariaChildren, visible, level);
    if (elementInfo) {
      for (const contributor of nameSourceElements.get(childAriaNode) || []) {
        const ref = snapshot.refs.get(contributor);
        if (ref && ref !== childAriaNode.ref)
          elementInfo.nameFromContentRefs.push(ref);
      }
    }
  };

  const processElement = (ariaNode, element, ariaChildren, parentElementVisible, level) => {
    const display = getElementComputedStyle(element)?.display || 'inline';
    const treatAsBlock = (display !== 'inline' || element.nodeName === 'BR') ? ' ' : '';
    if (treatAsBlock)
      ariaNode.children.push(treatAsBlock);
    ariaNode.children.push(getCSSContent(element, '::before') || '');
    const assignedNodes = element.nodeName === 'SLOT' ? element.assignedNodes() : [];
    if (assignedNodes.length) {
      for (const child of assignedNodes)
        visit(ariaNode, child, parentElementVisible, level + 1);
    } else {
      for (let child = D.firstChild(element); child; child = D.nextSibling(child)) {
        if (!child.assignedSlot)
          visit(ariaNode, child, parentElementVisible, level + 1);
      }
      if (element.shadowRoot) {
        for (let child = D.firstChild(element.shadowRoot); child; child = D.nextSibling(child))
          visit(ariaNode, child, parentElementVisible, level + 1);
      }
    }
    for (const child of ariaChildren)
      visit(ariaNode, child, parentElementVisible, level + 1);
    ariaNode.children.push(getCSSContent(element, '::after') || '');
    if (treatAsBlock)
      ariaNode.children.push(treatAsBlock);
    if (ariaNode.children.length === 1 && ariaNode.name === ariaNode.children[0])
      ariaNode.children = [];
    if (ariaNode.role === 'link' && element.hasAttribute('href'))
      ariaNode.props.url = element.getAttribute('href');
    if (ariaNode.role === 'textbox' && element.hasAttribute('placeholder') && element.getAttribute('placeholder') !== ariaNode.name)
      ariaNode.props.placeholder = element.getAttribute('placeholder');
  };

  beginAriaCaches();
  try {
    visit(snapshot.root, rootElement, true, 0);
  } finally {
    endAriaCaches();
  }
  distillAriaSnapshot(snapshot);
  return snapshot;
}

// --- ariaSnapshotDistiller.ts ('ai' plugins) ---

function distillAriaSnapshot(snapshot) {
  const plugins = [mergeStringChildren, removeNamelessImages, removeRedundantNames, inlineTextIntoGeneric,
    removeNameRepeatingChild, unwrapSingleChildGenerics];
  const ctx = { snapshot, depth: -1, maxDepth: undefined, ancestors: [], pendingContentRefs: new Set() };
  const traverse = (node, depth) => {
    const children = [];
    const visitChild = (child) => {
      if (typeof child === 'string') {
        children.push(child);
        return;
      }
      ctx.depth = depth + 1;
      for (const plugin of plugins) {
        const result = plugin.enter?.(child, ctx);
        if (result === 'remove')
          return;
        if (result === 'unwrap') {
          child.children.forEach(visitChild);
          return;
        }
      }
      traverse(child, depth + 1);
      ctx.depth = depth + 1;
      for (const plugin of plugins) {
        const result = plugin.exit?.(child, ctx);
        if (result === 'remove')
          return;
        if (result === 'unwrap') {
          children.push(...child.children);
          return;
        }
      }
      children.push(child);
    };
    ctx.ancestors.push(node);
    node.children.forEach(visitChild);
    ctx.ancestors.pop();
    node.children = children;
  };
  for (const plugin of plugins)
    plugin.enter?.(snapshot.root, ctx);
  traverse(snapshot.root, -1);
  ctx.depth = -1;
  for (const plugin of plugins)
    plugin.exit?.(snapshot.root, ctx);
}

function isLeafGeneric(node) {
  return node.role === 'generic' && node.children.every(child => typeof child === 'string');
}

function isClickTargetRoot(node, ctx) {
  return !!node.ref && hasPointerCursor(node) && !ctx.ancestors.some(ancestor => !!ancestor.ref && hasPointerCursor(ancestor));
}

const mergeStringChildren = {
  exit(node) {
    const children = [];
    const buffer = [];
    const flush = () => {
      if (!buffer.length)
        return;
      const text = normalizeWhiteSpace(buffer.join(''));
      if (text)
        children.push(text);
      buffer.length = 0;
    };
    for (const child of node.children) {
      if (typeof child === 'string') {
        buffer.push(child);
      } else {
        flush();
        children.push(child);
      }
    }
    flush();
    node.children = children;
    if (node.children.length === 1 && node.children[0] === node.name)
      node.children = [];
  },
};

const unwrapSingleChildGenerics = {
  exit(node, ctx) {
    if (node.role !== 'generic' || node.name || node.children.length > 1 || !node.children.every(child => typeof child !== 'string' && !!child.ref))
      return;
    if (!node.children.length && isClickTargetRoot(node, ctx))
      return;
    if (node.ref && isDraggableElement(node.el))
      return;
    return 'unwrap';
  },
};

const removeNamelessImages = {
  exit(node, ctx) {
    if (node.role === 'img' && !node.name && !node.children.length && !isClickTargetRoot(node, ctx))
      return 'remove';
  },
};

const rolesWithIdentifyingNames = new Set([
  'alertdialog', 'dialog',
  'banner', 'complementary', 'contentinfo', 'form', 'main', 'navigation', 'region', 'search',
  'application', 'document', 'figure', 'group',
  'grid', 'listbox', 'menu', 'menubar', 'radiogroup', 'tablist', 'tabpanel', 'toolbar', 'tree', 'treegrid',
  'table', 'columnheader', 'rowheader',
]);

const removeRedundantNames = {
  enter(node, ctx) {
    if (!node.ref)
      return;
    for (const ref of ctx.snapshot.info.get(node.ref)?.nameFromContentRefs || [])
      ctx.pendingContentRefs.add(ref);
    const beyondDepth = !!ctx.maxDepth && ctx.depth > ctx.maxDepth;
    if (!beyondDepth && !isLeafGeneric(node))
      ctx.pendingContentRefs.delete(node.ref);
  },
  exit(node, ctx) {
    if (!node.ref)
      return;
    const nameFromContentRefs = ctx.snapshot.info.get(node.ref)?.nameFromContentRefs;
    if (!nameFromContentRefs?.length)
      return;
    if (!rolesWithIdentifyingNames.has(node.role) && nameFromContentRefs.every(ref => !ctx.pendingContentRefs.has(ref))) {
      node.name = '';
    } else {
      for (const ref of nameFromContentRefs)
        ctx.pendingContentRefs.delete(ref);
    }
  },
};

const removeNameRepeatingChild = {
  exit(node, ctx) {
    const parent = ctx.ancestors[ctx.ancestors.length - 1];
    if (!parent?.name || node.role !== 'generic' || node.active || Object.keys(node.props).length)
      return;
    const singleTextChild = node.children.length === 1 && typeof node.children[0] === 'string' ? node.children[0] : undefined;
    const text = node.name ? (node.children.length ? undefined : node.name) : singleTextChild;
    if (text && text === parent.name) {
      if (node.ref)
        ctx.pendingContentRefs.add(node.ref);
      return 'remove';
    }
  },
};

const inlineTextIntoGeneric = {
  exit(node) {
    if (node.role !== 'generic' || Object.keys(node.props).length || node.children.length !== 1)
      return;
    const child = node.children[0];
    if (typeof child === 'string')
      return;
    if (child.role !== 'generic' || child.name || child.active || Object.keys(child.props).length)
      return;
    if (child.children.length === 1 && typeof child.children[0] === 'string')
      node.children = [child.children[0]];
  },
};
"""#

    static let aere = #"""
// ---------------------------------------------------------------------------------------------------------------
// Aere's compact format (docs/features/m18-agent-driver.md). Everything below is Aere's own code.
// One line per node, role-coded refs that stay with their element for the document's life (a WeakRef map that only
// this isolated world can see), repeated items folded, long text cut with a "more" ref, an open modal scopes the
// snapshot, unnamed controls get hints.
// ---------------------------------------------------------------------------------------------------------------

const FOLD_AT = 15;          // a run of more than this many similar items folds
const FOLD_SHOW = 8;         // items kept before the fold line
const TEXT_CUT = 280;        // longer text is cut ...
const TEXT_KEEP = 200;       // ... to this many characters plus a "more" ref
const NAME_CAP = 150;
const VALUE_CAP = 120, EDITOR_CAP = 400, FULL_VALUE_CAP = 2000, FIELD_CAP = 20000;
const FIND_CAP = 40;
const WHOLE_PAGE = 8000;     // a page this short (characters) isn't cut anywhere
const UNFOLD_MOST = 100, UNFOLD_NODES = 2000, UNFOLD_PAGE = 10000;  // folded items, what is in them, and elements of a page that is rendered once more

const LETTERS = {
  button: 'b', link: 'a', textbox: 't', searchbox: 't', checkbox: 'c', switch: 'c', radio: 'r', combobox: 's',
  listbox: 's', option: 'o', menuitem: 'm', menuitemcheckbox: 'm', menuitemradio: 'm', tab: 'g', dialog: 'd',
  alertdialog: 'd', heading: 'h', img: 'i', image: 'i',
};
const CONTROL_ROLES = new Set(['button', 'link', 'textbox', 'searchbox', 'checkbox', 'switch', 'radio', 'combobox',
  'listbox', 'option', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'tab', 'slider', 'spinbutton', 'treeitem']);
const FIELD_ROLES = new Set(['textbox', 'searchbox', 'combobox', 'listbox', 'checkbox', 'switch', 'radio',
  'spinbutton', 'slider']);
const TRANSPARENT_ROLES = new Set(['generic', 'paragraph', 'rowgroup', 'none', 'presentation', 'strong', 'emphasis',
  'code', 'deletion', 'insertion', 'subscript', 'superscript', 'time', 'mark', 'term', 'definition', 'caption',
  'blockquote', 'note', 'fragment', 'LineBreak']);
const INLINE_ROLES = new Set(['strong', 'emphasis', 'code', 'deletion', 'insertion', 'subscript', 'superscript',
  'time', 'mark', 'term']);
const ITEM_ROLES = new Set(['listitem', 'row', 'option', 'article', 'treeitem', 'menuitem', 'gridcell', 'generic',
  'link', 'img', 'figure', 'group', 'region']);
const INTERACTIVE_LETTERS = new Set(['b', 'a', 't', 'c', 'r', 's', 'o', 'm', 'g', 'e']);

let counter = globalThis.__aereAgentSeq || 0;
let refOf = new WeakMap();        // element -> ref (b7, a9, …)
let foldRefOf = new WeakMap();    // element -> L ref
let moreRefOf = new WeakMap();    // element -> x ref
let byRef = new Map();            // ref -> WeakRef(element)
let descOf = new Map();           // ref -> { role, name } as last rendered (for stale-ref answers)
let newRefs = null;               // while `unfoldedWhenShort` tries things out: the refs made
let armed = true;
let frameId = 0;
let frameRevision = 0;
let lastFrameText = null;
let lastTouched = null;           // WeakRef of the element the last action targeted (a fold keeps its item shown)
const disarmHandlers = [];

// The number of the newest ref; `floor`: no ref given out from here on is that low.
function count(floor) {
  if (typeof floor === 'number' && floor > counter)
    counter = floor;
  return counter;
}

function newRef(letter, element, map) {
  counter += 1;
  globalThis.__aereAgentSeq = counter;
  const ref = letter + counter;
  if (newRefs) newRefs.push({ ref, element, map, before: map.get(element) });
  map.set(element, ref);
  byRef.set(ref, new WeakRef(element));
  if (byRef.size > 20000 && counter % 1000 === 0)
    pruneRefs();
  return ref;
}

// Refs that nobody has been shown are taken back, and given again.
function takeBack(refs, start) {
  for (const made of refs.slice().reverse()) {
    if (made.before) made.map.set(made.element, made.before); else made.map.delete(made.element);
    made.words = descOf.get(made.ref);
    descOf.delete(made.ref);
    byRef.delete(made.ref);
  }
  counter = globalThis.__aereAgentSeq = start;
}
function giveAgain(refs, end) {
  for (const { ref, element, map, words } of refs) {
    map.set(element, ref);
    byRef.set(ref, new WeakRef(element));
    if (words) descOf.set(ref, words);
  }
  counter = globalThis.__aereAgentSeq = end;
}

function pruneRefs() {
  for (const [ref, weak] of byRef) {
    const el = weak.deref();
    if (!el || !el.isConnected)
      byRef.delete(ref);
  }
  // Descriptions of refs that are gone go too, except the newest 5,000 (a stale-ref answer still names those).
  const keepFrom = counter - 5000;
  for (const ref of descOf.keys()) {
    if (!byRef.has(ref) && parseInt(ref.slice(1), 10) < keepFrom)
      descOf.delete(ref);
  }
}

function letterFor(node) {
  if (node.editable) return 't';
  return LETTERS[node.role] || 'e';
}

function refFor(element, node) {
  let ref = refOf.get(element);
  if (ref)
    return ref;
  let letter = 'e';
  if (node) {
    letter = letterFor(node);
  } else {
    let role = null;
    try { role = getAriaRole(element); } catch {}
    if (!role && element.isContentEditable) role = 'textbox';
    letter = LETTERS[role] || 'e';
  }
  return newRef(letter, element, refOf);
}

function foldRef(element) {
  return foldRefOf.get(element) || newRef('L', element, foldRefOf);
}

function moreRef(element) {
  return moreRefOf.get(element) || newRef('x', element, moreRefOf);
}

function elementFor(ref) {
  const el = byRef.get(String(ref))?.deref();
  if (!el || !el.isConnected)
    return null;
  return el;
}

function quote(text, cap) {
  let t = normalizeWhiteSpace(text || '');
  if (cap && t.length > cap)
    t = t.slice(0, cap - 1) + '…';
  return '"' + t.replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"';
}

function shortURL(href, el, cap) {
  if (!href)
    return '';
  let text = href;
  try {
    const url = new URL(href, D.baseURI(el.ownerDocument));
    const base = new URL(D.baseURI(el.ownerDocument));
    if (url.protocol === 'javascript:') return '';
    text = url.origin === base.origin ? (url.pathname + url.search + url.hash) : url.href;
    if (url.protocol === 'data:') text = 'data:…';
  } catch {}
  return cap && text.length > cap ? text.slice(0, cap - 1) + '…' : text;
}

// --- hints for unnamed controls ---

function cleanHint(text) {
  return String(text || '').toLowerCase().replace(/\.[a-z0-9]{2,4}$/, '').replace(/^(icons?|ic|ico|fa|fas|far|bi|mdi|svg)[-_:]/, '')
    .replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 24);
}

const ICON_CLASS = /^(?:fa|fas|far|fab|fa-solid|bi|mdi|icon|icons|glyphicon|ti|ri|lucide|octicon|codicon|feather|la|ion|gg|ph)-(?!(?:solid|regular|light|brands|duotone|thin|lg|sm|xs|xl|fw|spin|\dx)$)([a-z0-9-]+)$/i;

function iconHint(element) {
  const candidates = [element];
  const walker = D.createTreeWalker(element.ownerDocument, element, NodeFilter.SHOW_ELEMENT);
  for (let n = walker.nextNode(); n && candidates.length < 30; n = walker.nextNode())
    candidates.push(n);
  if (element.shadowRoot)
    candidates.push(...element.shadowRoot.querySelectorAll('*'));
  for (const e of candidates) {
    const data = e.getAttribute('data-icon') || e.getAttribute('data-lucide') || e.getAttribute('icon');
    if (data && cleanHint(data)) return cleanHint(data);
    if (e.localName === 'use') {
      const href = e.getAttribute('href') || e.getAttribute('xlink:href') || '';
      const m = /#(.+)$/.exec(href);
      if (m && cleanHint(m[1])) return cleanHint(m[1]);
    }
    if (e.localName === 'title' && e.closest('svg')) {
      const t = cleanHint(e.textContent);
      if (t) return t;
    }
    if (e.localName === 'img') {
      const src = e.getAttribute('src') || '';
      const m = /([^/?#]+?)(?:\.[a-z0-9]{2,4})?(?:[?#].*)?$/i.exec(src);
      if (m && !src.startsWith('data:') && cleanHint(m[1])) return cleanHint(m[1]);
    }
    const cls = typeof e.className === 'string' ? e.className : (e.getAttribute('class') || '');
    if (/material-(icons|symbols)/.test(cls) && cleanHint(e.textContent)) return cleanHint(e.textContent);
    for (const token of cls.split(/\s+/)) {
      const m = ICON_CLASS.exec(token);
      if (m && cleanHint(m[1])) return cleanHint(m[1]);
    }
  }
  return '';
}

function attributeHint(element) {
  for (const name of ['data-testid', 'data-test', 'name', 'id']) {
    const v = element.getAttribute(name);
    if (v && v.length <= 32 && /[a-z]{3}/i.test(v) && !/\d{4,}/.test(v))
      return name === 'id' ? 'id:' + v : (name === 'name' ? 'name:' + v : 'test:' + v);
  }
  return '';
}

function contextHint(element) {
  let e = element;
  for (let i = 0; i < 8 && e; i++) {
    e = parentElementOrShadowHost(e);
    if (!e || e === D.body(e.ownerDocument))
      break;
    const role = e.getAttribute('role');
    const cls = typeof e.className === 'string' ? e.className : '';
    const isGroup = /^(LI|TR|ARTICLE|SECTION|FORM|FIELDSET|DIALOG)$/.test(e.nodeName) ||
      /^(listitem|row|article|group|region|dialog|form)$/.test(role || '') || /(^|[-_\s])(card|item|product|row|tile)([-_\s]|$)/i.test(cls);
    if (!isGroup)
      continue;
    const label = e.getAttribute('aria-label');
    if (label && normalizeWhiteSpace(label)) return normalizeWhiteSpace(label);
    const heading = e.querySelector('h1,h2,h3,h4,h5,h6,[role=heading],legend,caption,figcaption');
    if (heading && !heading.contains(element)) {
      const t = normalizeWhiteSpace(heading.textContent || '');
      if (t) return t;
    }
    if (/^(FORM|FIELDSET|SECTION|DIALOG)$/.test(e.nodeName) || /^(form|region|dialog|group)$/.test(role || '')) continue;
    const walker = D.createTreeWalker(e.ownerDocument, e, NodeFilter.SHOW_TEXT);
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (element.contains(n)) continue;
      const t = normalizeWhiteSpace(n.nodeValue || '');
      if (t.length >= 2 && n.parentElement && !isElementHiddenForAria(n.parentElement)) return t;
    }
  }
  return '';
}

function hintFor(node) {
  const parts = [];
  const icon = iconHint(node.el);
  if (icon) parts.push('hint=icon:' + icon);
  else {
    const attr = attributeHint(node.el);
    if (attr) parts.push('hint=' + attr);
  }
  const context = contextHint(node.el);
  if (context) parts.push('in:' + quote(context, 40));
  return parts.join(' ');
}

// --- rendering ---

function wantsRef(node, ctx) {
  if (node.role === 'iframe' || node.editable) return true;
  if (LETTERS[node.role] || CONTROL_ROLES.has(node.role)) return true;
  // A clickable thing with no role of its own (cursor: pointer, the outermost of its kind).
  if (!!node.ref && hasPointerCursor(node) && !ctx.inClickable) return true;
  return isHandle(node);
}

// The text of a handle that holds nothing else to act on goes on its own line: as its name, or as its value when it has
// a name of its own (a spreadsheet cell labelled "Marketing Q1" showing "$1,200").
function foldHandle(node, ctx) {
  if (node.role === 'row' || !isHandle(node) || LETTERS[node.role] || CONTROL_ROLES.has(node.role) || node.editable) return;
  const parts = [];
  const plain = (n) => n.children.every((c) => {
    if (typeof c === 'string') { parts.push(c); return true; }
    if (c.role === 'iframe' || wantsRef(c, ctx)) return false;
    if (!c.children.length) { if (c.name) parts.push(c.name); return true; }
    return plain(c);
  });
  if (!plain(node)) return;
  const text = normalizeWhiteSpace(parts.join(' '));
  if (text.length > NAME_CAP) return;
  if (!node.name) node.name = text;
  else if (text && text !== node.name) node.value = text;
  node.children = [];
}

// A heading's words when the distiller left them to its children, and the links in it that only point back at it
// (a docs page's "#" beside every heading).
function headingParts(node) {
  const words = [], selfLinks = new Set();
  let linkWords = '';
  const walk = (n) => {
    for (const c of n.children) {
      if (typeof c === 'string') { words.push(c); continue; }
      if (c.role === 'link' && /^#./.test(c.props.url || '')) {
        let target = null;
        try { target = D.getElementById(node.el.ownerDocument, decodeURIComponent(c.props.url.slice(1))); } catch {}
        if (target && (target.contains(node.el) || node.el.contains(target))) {
          selfLinks.add(c);
          linkWords = linkWords || c.name || c.children.filter(x => typeof x === 'string').join(' ');
          continue;
        }
      }
      if (LETTERS[c.role] || CONTROL_ROLES.has(c.role) || c.editable || c.role === 'iframe') continue;
      if (!c.children.length && c.name) words.push(c.name);
      walk(c);
    }
  };
  walk(node);
  return { text: normalizeWhiteSpace(words.join(' ')) || linkWords, selfLinks };
}

function renderControls(node, depth, out, ctx, skip) {
  for (const child of node.children) {
    if (typeof child === 'string' || skip.has(child)) continue;
    if (child.role === 'iframe' || wantsRef(child, ctx)) renderNode(child, depth, out, ctx);
    else renderControls(child, depth, out, ctx, skip);
  }
}

function stateText(node) {
  const out = [];
  if (node.checked === true) out.push('checked');
  else if (node.checked === 'mixed') out.push('mixed');
  if (node.pressed === true) out.push('pressed');
  if (node.selected === true) out.push('selected');
  if (node.expanded === true) out.push('expanded');
  else if (node.expanded === false) out.push('collapsed');
  if (node.disabled) out.push('disabled');
  if (node.required) out.push('required');
  if (node.invalid) out.push('invalid');
  if (node.active) out.push('focused');
  if (node.level && node.role === 'heading') out.push('level=' + node.level);
  if (isDraggableElement(node.el)) out.push('draggable');
  return out.join(' ');
}

// (2026-12-23) How much of a field's text a read shows: all of it when the field is read by itself, more of it in a full read and
// where people write paragraphs. Cut at a line's length, a text that was to be edited took three more calls to see.
function valueCap(el, ctx) {
  if (ctx.searched || (el && el === ctx.only)) return FIELD_CAP;
  if (!ctx.cut) return FULL_VALUE_CAP;
  return el && (el.localName === 'textarea' || el.isContentEditable) ? EDITOR_CAP : VALUE_CAP;
}

function valueText(node, ctx) {
  const el = node.el;
  if (node.value && typeof node.value === 'object')
    return '= (hidden, ' + node.value.secret + ' chars)';
  if (typeof node.value === 'string' && node.value !== '')
    return '= ' + quote(node.value, ctx.uncapped ? 0 : valueCap(el, ctx));
  return '';
}

function typeText(node) {
  const el = node.el;
  if (!(el instanceof HTMLInputElement)) return '';
  const type = (el.getAttribute('type') || 'text').toLowerCase();
  return ['text', 'search', 'checkbox', 'radio', 'button', 'submit', 'reset'].includes(type) ? '' : 'type=' + type;
}

// Inline text-like children (strong, code, a span…) are folded into the surrounding text.
function flattenChildren(children, ctx) {
  const out = [];
  // Text mode: a link in the middle of a sentence is part of the sentence.
  const sentence = ctx.plain && children.some(c => typeof c === 'string' && /[\p{L}\p{N}]/u.test(c));
  for (const child of children) {
    if (sentence && child.role === 'link' && child.children.every(c => typeof c === 'string')) {
      const text = child.children.join(' ') || child.name;
      if (text) out.push(text);
      continue;
    }
    if (typeof child !== 'string' && INLINE_ROLES.has(child.role) && !wantsRef(child, ctx) &&
        child.children.every(c => typeof c === 'string')) {
      const text = child.children.join(' ') || child.name;
      if (text) out.push(text);
      continue;
    }
    out.push(child);
  }
  const merged = [];
  for (const child of out) {
    if (typeof child === 'string' && typeof merged[merged.length - 1] === 'string')
      merged[merged.length - 1] = merged[merged.length - 1] + ' ' + child;
    else
      merged.push(child);
  }
  return merged;
}

function containsField(node, memo) {
  if (typeof node === 'string') return false;
  if (memo.has(node)) return memo.get(node);
  const result = FIELD_ROLES.has(node.role) || !!node.editable || node.children.some(c => containsField(c, memo));
  memo.set(node, result);
  return result;
}

function signature(node) {
  if (typeof node === 'string') return null;
  if (node.role === 'generic') return 'generic:' + node.el.nodeName + '.' + (typeof node.el.className === 'string' ? node.el.className : '');
  return node.role;
}

// Decides whether `children` hold a run of similar items to fold: returns the item signature or null.
function foldSignature(children, ctx) {
  if (!ctx.fold || children.length <= FOLD_AT) return null;
  const counts = new Map();
  let total = 0;
  for (const child of children) {
    const sig = signature(child);
    if (!sig) continue;
    total++;
    counts.set(sig, (counts.get(sig) || 0) + 1);
  }
  let best = null, bestCount = 0;
  for (const [sig, count] of counts) {
    if (count > bestCount) { best = sig; bestCount = count; }
  }
  if (!best || bestCount <= FOLD_AT || bestCount < total * 0.6) return null;
  const role = best.split(':')[0];
  if (!ITEM_ROLES.has(role)) return null;
  const memo = ctx.fieldMemo;
  if (children.some(c => signature(c) === best && containsField(c, memo))) return null;
  return best;
}

function pushText(text, parentEl, depth, out, ctx) {
  if (!text) return;
  if (ctx.mode === 'interactive') return;
  if (ctx.cut && text.length > TEXT_CUT && parentEl) {
    const line = text.slice(0, TEXT_KEEP) + '… (more: ' + ctx.prefix + moreRef(parentEl) + ')';
    out.push({ d: depth, s: line, whole: text, el: parentEl, text: true });
    return;
  }
  out.push({ d: depth, s: text, el: parentEl, text: true });
}

// (2026-12-23) Long text is cut to keep a long page readable; on a short page it only cost another read (an email's text, a
// second call to see it). So the cuts are taken back when the page fits without them.
function uncutWhenShort(lines, ctx) {
  if (!ctx.cut || !lines.some(l => l.whole)) return;
  if (sizeOf(lines, true) > WHOLE_PAGE) return;
  for (const line of lines) if (line.whole) line.s = line.whole;
}
function sizeOf(lines, uncut) {
  return lines.reduce((size, l) => size + l.d + (uncut && l.whole || l.s).length + 1, 0);
}

// (2026-12-24) The same for folded lists: a calendar page of 800 characters said "23 items, showing 8", and seeing the rest cost
// another read. `render` makes the lines from a new tree each time (rendering changes it). A list never takes the room that lets a
// text be shown whole: a mail beside 60 folders is what was opened.
function unfoldedWhenShort(root, render, ctx) {
  // The refs of lines that aren't used are taken back: a list went a9, a11, as if an item were missing.
  const start = counter, made = [], unused = [];
  try {
    newRefs = made;
    ctx.hiddenNodes = 0;
    const lines = render(), hidden = lines.reduce((n, l) => n + (l.fold || 0), 0);
    if (!hidden || hidden > UNFOLD_MOST || ctx.hiddenNodes > UNFOLD_NODES || sizeOf(lines) > WHOLE_PAGE
        || Element.prototype.querySelectorAll.call(root, '*').length > UNFOLD_PAGE) return lines;
    const frames = ctx.frames, end = counter;
    Object.assign(ctx, { fold: false, frames: [] });
    takeBack(made, start);
    newRefs = unused;
    const whole = render();
    if (whole.length && sizeOf(whole, sizeOf(lines, true) <= WHOLE_PAGE) <= WHOLE_PAGE) return whole;
    Object.assign(ctx, { fold: true, frames });
    takeBack(unused, start);
    giveAgain(made, end);
    return lines;
  } finally { newRefs = null; }
}
function rowsIn(node) {
  return node.children.reduce((n, c) => typeof c === 'string' ? n : n + (c.role === 'row' ? 1 : rowsIn(c)), 0);
}
function countNodes(node, ctx) {
  if (++ctx.hiddenNodes > UNFOLD_NODES) return;
  for (const child of node.children) if (typeof child !== 'string') countNodes(child, ctx);
}

function isControlNamed(child, text) {
  return child && typeof child !== 'string' && (CONTROL_ROLES.has(child.role) || child.editable) && child.name === text;
}

function renderChildren(node, depth, out, ctx, noFold, skipText) {
  const children = flattenChildren(node.children, ctx);
  // (Review round, #1677) A fold needs an element to hang its `L` ref on; without one (a shadow root, a fragment)
  // nothing folds, so no item disappears without a way to unfold it.
  const host = node.el && D.nodeType(node.el) === 1 ? node.el : null;
  const sig = noFold || !host ? null : foldSignature(children, ctx);
  let shown = 0, total = 0;
  for (let i = 0; i < children.length; i++) {
    const child = children[i];
    if (typeof child === 'string') {
      // Label text next to the control it names, or a container's own name, is said once.
      if (skipText && child === skipText) continue;
      if (isControlNamed(children[i - 1], child) || isControlNamed(children[i + 1], child)) continue;
      pushText(child, node.el, depth, out, ctx);
      continue;
    }
    if (skipText && (child.role === 'caption' || child.role === 'generic') &&
        child.children.length <= 1 && (child.children[0] || child.name) === skipText) continue;
    if (sig && signature(child) === sig) {
      total++;
      // (#1557) The item the last action touched stays shown past the fold: opening shelf 19 of 30 used to change
      // nothing the agent could see (no diff, the same 8 shelves on the next read).
      if (shown >= FOLD_SHOW && !(ctx.touched && typeof child !== 'string' && child.el && child.el.contains(ctx.touched))) { countNodes(child, ctx); continue; }
      shown++;
    }
    renderNode(child, depth, out, ctx);
  }
  if (sig && total > shown) {
    if (host)
      out.push({ d: depth, s: total + ' items, showing ' + shown + ' (more: ' + ctx.prefix + foldRef(host) + ')', el: host, fold: total - shown });
  }
}

function renderInline(node, depth, ctx) {
  const tmp = [];
  renderChildren(node, depth + 1, tmp, ctx);
  return tmp;
}

function nodeLine(node, ref, ctx) {
  const parts = [ctx.prefix + ref];
  if (node.role === 'generic') parts.push(hasPointerCursor(node) ? 'clickable' : 'item');
  else if (node.editable) parts.push('editable');
  else if (ctx.inRow && node.name && /cell$|header$/.test(node.role)) {}  // the row's bars already say it is a cell
  else parts.push(node.role);
  let name = node.name;
  if (!name && node.role === 'generic') {
    const text = node.children.filter(c => typeof c === 'string').join(' ');
    if (text) name = text;
  }
  if (name) parts.push(quote(name, ctx.uncapped ? 0 : NAME_CAP));
  const type = typeText(node);
  if (type) parts.push(type);
  const state = stateText(node);
  if (state) parts.push(state);
  const value = valueText(node, ctx);
  if (value) parts.push(value);
  if (node.props.placeholder && !(typeof node.value === 'string' && node.value)) parts.push('placeholder=' + quote(node.props.placeholder, 60));
  if (node.role === 'link' && node.props.url) {
    const url = shortURL(node.props.url, node.el, ctx.uncapped ? 0 : 80);
    if (url) parts.push('→ ' + url);
  }
  if (!name && CONTROL_ROLES.has(node.role) || (!name && (node.role === 'generic' || node.role === 'img'))) {
    const hint = hintFor(node);
    if (hint) parts.push(hint);
  }
  return parts.join(' ');
}

// (2026-12-23) Text mode: what the page says, in its order, without refs. It was the reading view's text, which leaves tables out
// and everything that isn't an article: an agent looking for a limit in "Limits by plan" got the heading and nothing under it.
const AROUND_ROLES = new Set(['banner', 'navigation', 'contentinfo']);
const MAIN_ENOUGH = 200;     // characters in the main part for what stands around it to be left out
const TEXT_CAP = 200000;

// Whether a row's cells hold more than values: a heading, a list, a table, several paragraphs.
function holdsBlocks(row) {
  return row.children.some(cell => {
    if (typeof cell === 'string') return false;
    let paragraphs = 0;
    return holds(cell, n => n.role === 'heading' || n.role === 'list' || n.role === 'row' || (n.role === 'paragraph' && ++paragraphs > 1));
  });
}

function plainNode(node, depth, out, ctx) {
  const role = node.role;
  const push = (text) => { if (text) out.push({ d: depth, s: text, el: node.el, text: true }); };
  if (role === 'heading') {
    // Its words in their order, a link's too; the buttons beside them after it.
    const own = headingParts(node), words = [], after = [];
    const walk = (n) => {
      for (const c of n.children) {
        if (typeof c === 'string') words.push(c);
        else if (own.selfLinks.has(c)) continue;
        else if (c.role !== 'link' && (CONTROL_ROLES.has(c.role) || c.editable || c.role === 'iframe')) after.push(c);
        else if (!c.children.length) words.push(c.name || '');
        else walk(c);
      }
    };
    walk(node);
    const text = normalizeWhiteSpace(words.join(' ')) || own.text || node.name || '';
    push(text && (ctx.bare ? '' : '#'.repeat(Math.min(6, Math.max(1, node.level || 2))) + ' ') + text);
    for (const c of after) renderNode(c, depth, out, ctx);
    return;
  }
  if (role === 'checkbox' || role === 'radio' || role === 'switch') { push((node.checked === true ? '[x] ' : '[ ] ') + (node.name || '')); return; }
  if (role === 'img' || role === 'image') { push(node.name ? '(picture: ' + node.name + ')' : ''); return; }
  if (node.editable || FIELD_ROLES.has(role) && !(role === 'listbox' && !(node.el instanceof HTMLSelectElement))) {
    const el = node.el;
    let value = node.value && typeof node.value === 'object' ? '(hidden)' : String(node.value || '');
    if (!value && !(el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement || el instanceof HTMLSelectElement)) {
      // A page's own list or number field: what it shows is its text.
      if (isSecretField(el)) value = '(hidden)';
      else {
        const inside = [];
        renderChildren(node, depth, inside, ctx);
        value = inside.filter(l => l.marker === undefined).map(l => l.s).join(' ') || el.getAttribute('aria-valuetext') || el.getAttribute('aria-valuenow') || '';
      }
    }
    push(node.name && node.name !== value && !ctx.valueOnly ? node.name + ': ' + value : value);
    return;
  }
  const words = node.children.filter(c => typeof c === 'string').join(' ');
  if (words.length && node.children.every(c => typeof c === 'string')) { push(words); return; }
  const before = out.length;
  renderChildren(node, depth, out, ctx);
  if (out.length === before) push(node.name);
}

function renderNode(node, depth, out, ctx) {
  const role = node.role;
  if (role === 'iframe') {
    const ref = refFor(node.el, node);
    describeRef(ref, node);
    const index = ctx.frames.length;
    const path = childPath(node.el, ctx);
    const r = node.el.getBoundingClientRect();
    const cs = getComputedStyle(node.el);
    const left = r.left + node.el.clientLeft + parseFloat(cs.paddingLeft || '0');
    const top = r.top + node.el.clientTop + parseFloat(cs.paddingTop || '0');
    ctx.frames.push({ marker: index, path, x: left, y: top, width: node.el.clientWidth, height: node.el.clientHeight });
    out.push({ d: depth, s: (ctx.plain ? 'frame' : ctx.prefix + ref + ' iframe') + (node.name ? ' ' + quote(node.name, ctx.uncapped ? 0 : NAME_CAP) : '') + ':', el: node.el, node });
    out.push({ d: depth + 1, s: '\u0001F' + index, marker: index });
    return;
  }
  if (role === 'preformatted') {
    for (const line of String(node.el.innerText || '').replace(/\s+$/, '').split('\n')) out.push({ d: depth, s: line.trimEnd(), el: node.el, text: true });
    return;
  }
  if (ctx.depthLimit && depth > ctx.depthLimit) return;
  if (ctx.leftOut) {
    if (role === 'main') {
      const outside = ctx.leftOut;
      ctx.leftOut = null;  // inside it everything counts
      renderNode(node, depth, out, ctx);
      ctx.leftOut = outside;
      return;
    }
    if (AROUND_ROLES.has(role) && !holds(node, n => n.role === 'main')) { ctx.leftOut.push(role + (node.name ? ' ' + quote(node.name, 40) : '')); return; }
  }

  foldHandle(node, ctx);
  if (ctx.plain && role !== 'row' && wantsRef(node, ctx)) { plainNode(node, depth, out, ctx); return; }
  let needsRef = wantsRef(node, ctx) && !ctx.plain;
  // A row that is only a handle keeps its one-line form, with its ref in front.
  const rowHandle = needsRef && role === 'row' && ctx.mode !== 'interactive' && !(hasPointerCursor(node) && !ctx.inClickable);
  if (rowHandle) needsRef = false;
  if (needsRef) {
    // (2026-12-22) Links and buttons inside a heading were never shown: a shop's product links, an "Edit" button beside
    // a section's title. They come under the heading's own line now.
    const heading = role === 'heading' ? headingParts(node) : null;
    if (heading && !node.name) node.name = heading.text;
    const ref = refFor(node.el, node);
    describeRef(ref, node);
    const line = nodeLine(node, ref, ctx);
    const letter = ref[0];
    if (ctx.mode === 'interactive' && !INTERACTIVE_LETTERS.has(letter) && letter !== 'h' && letter !== 'd') {
      renderChildren(node, depth, out, ctx);
      return;
    }
    // Options of a closed <select>: one inline line.
    if (role === 'combobox' && node.el instanceof HTMLSelectElement) {
      const options = Array.from(node.el.options || []).map(o => normalizeWhiteSpace(o.label || o.text) + (o.selected ? '*' : ''));
      // (2026-12-23) All of them when they are short or were asked for (this list's own ref, or full mode): an agent guessed at the
      // name of an option that stood behind +9 more.
      const fits = options.length <= 40 && options.join(' | ').length <= 600;
      const most = ctx.uncapped ? Infinity : ctx.wholeLists ? 300 : fits ? 40 : 12;
      const shown = options.slice(0, most).join(' | ');
      out.push({ d: depth, s: line + (options.length ? ' options: ' + shown + (options.length > most ? ' | +' + (options.length - most) + ' more' : '') : ''), el: node.el, node });
      return;
    }
    out.push({ d: depth, s: line, el: node.el, node });
    if (node.editable || role === 'textbox' || role === 'searchbox') return;
    const wasClickable = ctx.inClickable;
    if (hasPointerCursor(node)) ctx.inClickable = true;
    if (heading) { renderControls(node, depth + 1, out, ctx, heading.selfLinks); ctx.inClickable = wasClickable; return; }
    if (node.children.every(c => typeof c === 'string') && (role === 'generic' || node.name)) { ctx.inClickable = wasClickable; return; }
    renderChildren(node, depth + 1, out, ctx);
    ctx.inClickable = wasClickable;
    return;
  }

  if (ctx.mode === 'interactive') {
    renderChildren(node, depth, out, ctx);
    return;
  }

  if (TABLE_ROLES.has(role)) {
    // (2026-12-24) A table that draws only the rows in sight says how many it has: what is read here isn't all of it.
    const said = Number(node.el.getAttribute('aria-rowcount')), held = said > 0 ? rowsIn(node) : 0;
    if (held && said > held) out.push({ d: depth, s: '(the page holds ' + held + ' of ' + said + ' rows now)', el: node.el });
  }

  if (role === 'listitem') {
    const tmp = renderInline(node, depth, ctx);
    if (!tmp.length) return;
    if (tmp.length === 1 && tmp[0].marker === undefined) {
      const dash = ctx.bare ? '' : '- ';
      out.push({ ...tmp[0], d: depth, s: dash + tmp[0].s, whole: tmp[0].whole && dash + tmp[0].whole });
      return;
    }
    if (ctx.plain && tmp[0].marker === undefined) {
      out.push({ ...tmp[0], s: (ctx.bare ? '' : '- ') + tmp[0].s }, ...tmp.slice(1));
      return;
    }
    out.push({ d: depth, s: '-', el: node.el });
    for (const line of tmp) out.push(line);
    return;
  }
  if (role === 'row') {
    const cells = node.children;
    // Text mode: a table that lays out a page (an e-mail, an old site) isn't a table of values; what its cells hold keeps its lines.
    if (ctx.plain && !ctx.bare && holdsBlocks(node)) { renderChildren(node, depth, out, ctx); return; }
    const pieces = [], wholes = [];
    let simple = true;
    let handle = '';
    if (rowHandle) {
      const ref = refFor(node.el, node);
      describeRef(ref, node);
      handle = ctx.prefix + ref + ' ';
    }
    const mark = handle && isDraggableElement(node.el) ? 'draggable ' : '';
    const wasInRow = ctx.inRow;
    ctx.inRow = true;
    for (const cell of cells) {
      if (typeof cell === 'string') { pieces.push(cell); wholes.push(cell); continue; }
      const tmp = [];
      if (wantsRef(cell, ctx)) renderNode(cell, depth + 1, tmp, ctx);
      else renderChildren(cell, depth + 1, tmp, ctx);
      if (tmp.length > 1 && !ctx.plain || tmp.some(l => l.marker !== undefined)) { simple = false; break; }
      pieces.push(tmp.length ? tmp.map(l => l.s).join(' ') : (cell.name || ''));
      wholes.push(tmp.length ? tmp.map(l => l.whole || l.s).join(' ') : (cell.name || ''));
    }
    ctx.inRow = wasInRow;
    if (simple) {
      const line = (cells) => handle + mark + '| ' + cells.join(' | ') + ' |';
      if (pieces.some(p => p)) out.push({ d: depth, s: line(pieces), whole: wholes.some((w, i) => w !== pieces[i]) && line(wholes), el: node.el });
      return;
    }
    out.push({ d: depth, s: handle + mark + 'row' + (node.name ? ' ' + quote(node.name, ctx.uncapped ? 0 : NAME_CAP) : '') + ':', el: node.el });
    renderChildren(node, depth + 1, out, ctx);
    return;
  }
  if (TRANSPARENT_ROLES.has(role) || role === 'cell' || role === 'gridcell' || role === 'columnheader' || role === 'rowheader' ||
      ((role === 'group' || role === 'region') && !node.name)) {
    // A node whose only text became its name (the distiller drops a single child equal to the name) still says it,
    // generic included (#1551: every closed <details>' summary text vanished from overview reads).
    if (!node.children.length && node.name) {
      // Text mode: the tip of something without a size isn't on the page. (A bar or dot drawn with CSS is: "4.5 of 5 stars".)
      if (ctx.plain && !node.el.shadowRoot && !normalizeWhiteSpace(node.el.textContent || '')) {
        const box = node.el.getBoundingClientRect();
        if (!box.width || !box.height) return;
      }
      pushText(node.name, node.el, depth, out, ctx); return;
    }
    renderChildren(node, depth, out, ctx);
    return;
  }
  if (ctx.plain) {
    const before = out.length;
    renderChildren(node, depth, out, ctx);
    if (out.length === before && node.name) pushText(node.name, node.el, depth, out, ctx);
    return;
  }
  // A named or structural container: a label line, then its children one level deeper.
  const tmp = [];
  renderChildren(node, depth + 1, tmp, ctx, false, node.name || null);
  if (!tmp.length && !node.name) return;
  const state = stateText(node);
  out.push({ d: depth, s: role + (node.name ? ' ' + quote(node.name, ctx.uncapped ? 0 : NAME_CAP) : '') + (state ? ' ' + state : '') + (tmp.length ? ':' : ''), el: node.el });
  for (const line of tmp) out.push(line);
}

function eachNode(node, visit) {
  for (const child of node.children) {
    if (typeof child === 'string') continue;
    visit(child);
    eachNode(child, visit);
  }
}

function holds(node, test) {
  return node.children.some(c => typeof c !== 'string' && (test(c) || holds(c, test)));
}

function describeRef(ref, node) {
  descOf.set(ref, { role: node.editable ? 'editable' : node.role, name: node.name || '' });
}

function openModal(doc) {
  let found = null;
  for (const d of D.qsa(doc, 'dialog[open]')) {
    try { if (d.matches(':modal')) found = d; } catch {}
  }
  if (found) return found;
  for (const d of D.qsa(doc, '[aria-modal="true"]')) {
    const role = d.getAttribute('role');
    if ((role === 'dialog' || role === 'alertdialog') && isElementVisible(d) && !isElementHiddenForAria(d)) found = d;
  }
  return found;
}

function framePath() {
  const path = [];
  try {
    let w = window;
    for (let guard = 0; w !== w.top && guard < 16; guard++) {
      const parent = w.parent;
      let index = -1;
      for (let i = 0; i < parent.frames.length; i++) {
        if (parent.frames[i] === w) { index = i; break; }
      }
      path.unshift(index);
      w = parent;
    }
  } catch {}
  return path;
}

function childPath(iframe, ctx) {
  try {
    const win = iframe.contentWindow;
    for (let i = 0; win && i < window.frames.length; i++) {
      if (window.frames[i] === win) return ctx.path.concat([i]);
    }
  } catch {}
  return null;
}

function makeContext(options) {
  return {
    mode: options.mode === 'interactive' ? 'interactive' : 'overview',
    prefix: typeof options.refPrefix === 'string' && /^(f\d+)?$/.test(options.refPrefix) ? options.refPrefix : '',
    fold: options.fold !== false,
    cut: options.cut !== false,
    wholeLists: options.wholeLists === true,  // every option of a long list (snapshot decides; find never)
    plain: options.plain === true,  // text mode
    uncapped: options.uncapped === true,  // a script's read: names, values and addresses in full too
    bare: options.bare === true,  // rows: values without the marks of headings and list items
    only: null,  // the one element this read is of
    searched: options.searched === true,  // find: it looks in the whole text of a field and shows a part
    leftOut: null,  // text mode: what stands around the main part, by role and name
    frames: [],
    path: framePath(),
    inClickable: false,
    inRow: false,
    fieldMemo: new WeakMap(),
    hiddenNodes: 0,  // what folds left out so far (counted up to UNFOLD_NODES)
    touched: (() => { const el = lastTouched && lastTouched.deref(); return el && el.isConnected ? el : null; })(),
  };
}

// (QA) Page text can carry control characters, the Unicode line breaks (U+0085, U+2028, U+2029) and bidi overrides;
// none of them belong in a one-line-per-node snapshot (a right-to-left override can make a link read as another).
const LINE_NOISE = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u00ad\u200b\u200e\u200f\u2028-\u202e\u2060-\u2064\u2066-\u206f\ufeff]/g;
function cleanLine(text) { return String(text).replace(LINE_NOISE, ''); }

function linesToText(lines, baseDepth) {
  const out = [];
  for (const line of lines)
    out.push(' '.repeat(Math.max(0, line.d - baseDepth)) + (line.marker !== undefined ? line.s : cleanLine(line.s)));
  return out.join('\n');
}

function treeFor(root, ctx) {
  return generateAriaTree(root, !!ctx && ctx.plain);
}

function renderRoot(root, ctx, topFold) {
  const tree = treeFor(root, ctx);
  const lines = [];
  const top = tree.root;
  // The root fragment's own children (the element itself is the first and only child unless it was unwrapped).
  const children = flattenChildren(top.children, ctx);
  if (children.length === 1 && typeof children[0] !== 'string' && !topFold) {
    const only = children[0];
    if (wantsRef(only, ctx)) renderNode(only, 0, lines, ctx);
    else renderChildren(only, 0, lines, ctx, true);
  } else {
    renderChildren(top, 0, lines, ctx, !topFold);
  }
  return lines;
}

// (2026-12-22) A text file shown as a page (a CSV export, a log, JSON): WebKit puts it in one <pre>. Its lines are kept: folded
// into one line, as a page's text is, a table of a thousand rows couldn't be read.
const FILE_LINES = 100, FILE_CHARS = 6000, FILE_CAP = 200000;
function filePre() {
  if (/html|xml/i.test(document.contentType || 'html')) return null;
  const body = D.body(document);
  const pre = body && body.children.length === 1 ? body.children[0] : null;
  return pre && pre.nodeName === 'PRE' ? pre : null;
}
function fileLines(pre, cap) {
  const all = String(pre.textContent || '');
  const lines = all.slice(0, cap).replace(/\r\n?/g, '\n').replace(/\n+$/, '').split('\n').map(cleanLine);
  if (all.length > cap) lines.push('(text cut at ' + cap + ' characters)');
  return lines;
}
// The whole file (null: this document isn't one, or `ref` is something else).
function fileText(ref) {
  const pre = filePre();
  if (!pre || (ref && elementFor(String(ref)) !== pre)) return null;
  return fileLines(pre, FILE_CAP).join('\n');
}
function fileStart(pre, ctx) {
  if (ctx.mode === 'interactive') return '';
  const lines = fileLines(pre, FILE_CAP);
  if (!ctx.cut) return lines.join('\n');
  const shown = [];
  let size = 0;
  while (shown.length < lines.length && shown.length < FILE_LINES && size + lines[shown.length].length <= FILE_CHARS) {
    size += lines[shown.length].length + 1;
    shown.push(lines[shown.length]);
  }
  const more = ctx.prefix + moreRef(pre);
  if (!shown.length && lines.length) return lines[0].slice(0, FILE_CHARS) + '… (more: ' + more + ')';
  if (shown.length < lines.length) shown.push('… ' + lines.length + ' lines, showing ' + shown.length + ' (more: ' + more + ')');
  return shown.join('\n');
}

// An element's own words, without what a password, card or code editor in it holds.
function shownText(el) {
  let text = normalizeWhiteSpace(el.innerText || el.textContent || '');
  const secrets = new Set();
  for (const editor of [el, ...el.querySelectorAll('[contenteditable],[role="textbox"]')]) {
    if (editor.nodeName === 'INPUT' || editor.nodeName === 'TEXTAREA' || !editor.isContentEditable || !isSecretField(editor)) continue;
    const secret = normalizeWhiteSpace(editor.innerText || editor.textContent || '');
    if (secret) secrets.add(secret);
  }
  // The longest first: a short code can be a part of a card number.
  for (const secret of Array.from(secrets).sort((a, b) => b.length - a.length)) text = text.split(secret).join('(hidden)');
  return text;
}

function snapshot(options) {
  options = options || {};
  const ctx = makeContext(Object.assign({}, options, { wholeLists: options.cut === false }));
  const doc = document;
  const file = filePre();
  if (file && !options.ref) {
    const text = fileStart(file, ctx);
    if (!options.aside && text !== lastFrameText) { frameRevision++; lastFrameText = text; }
    return { text, revision: frameRevision, counter, path: ctx.path, frames: [], modal: false };
  }
  let lines;
  let header = '';
  if (options.ref) {
    const ref = String(options.ref);
    const el = elementFor(ref);
    if (!el) return { stale: true, nearest: nearest(ref), counter };
    if (ref[0] === 'x') {
      if (el === file) return { text: fileText(ref), counter, path: ctx.path, frames: [] };
      const words = shownText(el), cap = ctx.plain || ctx.uncapped ? TEXT_CAP : 20000;
      return { text: cleanLine(words.slice(0, cap)) + (words.length > cap ? '\n(text cut at ' + cap + ' characters)' : ''), counter, path: ctx.path, frames: [] };
    }
    if (el.localName === 'select') ctx.wholeLists = true;
    ctx.only = el;
    lines = unfoldedWhenShort(el, () => renderRoot(el, ctx, false), ctx);
  } else {
    const modal = openModal(doc);
    const root = modal || D.body(doc) || D.documentElement(doc);
    if (!root) return { text: '', counter, path: ctx.path, frames: [], revision: frameRevision };
    if (modal) header = 'modal open, the rest of the page is hidden until it closes:';
    else if (ctx.plain) {
      const mains = Array.from(D.qsa(doc, 'main, [role="main"]')).filter(e => isElementVisible(e) && !isElementHiddenForAria(e));
      if (mains.some(e => normalizeWhiteSpace(e.innerText || '').length >= MAIN_ENOUGH)) ctx.leftOut = [];
    }
    lines = unfoldedWhenShort(root, modal ? () => { const out = []; for (const c of treeFor(modal, ctx).root.children) if (typeof c !== 'string') renderNode(c, 0, out, ctx); return out; }
                                    : () => renderRoot(root, ctx, true), ctx);
  }
  uncutWhenShort(lines, ctx);
  if (ctx.plain) {
    for (const line of lines) line.d = 0;
    if (ctx.leftOut && ctx.leftOut.length) lines.push({ d: 0, s: '(left out: ' + ctx.leftOut.slice(0, 6).join(', ') + '; an overview read has them)' });
  }
  let text = linesToText(lines, 0);
  if (ctx.plain && text.length > TEXT_CAP) text = text.slice(0, TEXT_CAP) + '\n(text cut at ' + TEXT_CAP + ' characters)';
  if (header) text = header + '\n' + text.split('\n').map(l => ' ' + l).join('\n');
  if (!options.ref && !options.aside) {
    if (text !== lastFrameText) { frameRevision++; lastFrameText = text; }
  }
  return { text, revision: frameRevision, counter, path: ctx.path, frames: ctx.frames, modal: !!header };
}

// (2026-12-23) A table or a list as rows, for a script to work with: [{Vendor: 'Nimbus', Amount: '$12'}, …], a list's items as
// {text, url}. Built from the same tree a read shows, so hidden rows and secret fields stay out. A text file: its rows.
const MAX_ROWS = 5000;
const TABLE_ROLES = new Set(['table', 'grid', 'treegrid']);
const LIST_ROLES = new Set(['list', 'listbox', 'feed', 'menu', 'tree']);
const CELL_ROLES = new Set(['cell', 'gridcell', 'columnheader', 'rowheader']);

function rowNodes(node, out) {
  for (const child of node.children) {
    if (typeof child === 'string' || TABLE_ROLES.has(child.role)) continue;
    if (child.role === 'row') out.push(child); else rowNodes(child, out);
  }
  return out;
}
function itemNodes(node, out) {
  for (const child of node.children) {
    if (typeof child === 'string' || TABLE_ROLES.has(child.role) || LIST_ROLES.has(child.role)) continue;
    if (/^(?:listitem|option|article|menuitem|menuitemcheckbox|menuitemradio|treeitem)$/.test(child.role)) out.push(child); else itemNodes(child, out);
  }
  return out;
}
// The first link that leads to another page (not "#menu" on this one).
function firstLink(node) {
  const here = String(document.URL).split('#')[0];
  let found = '';
  const look = (n) => {
    if (found || n.role !== 'link' || !n.props.url) return;
    try {
      const url = new URL(n.props.url, D.baseURI(document));
      if (/^https?:$/.test(url.protocol) && !(url.hash && url.href.split('#')[0] === here)) found = url.href;
    } catch {}
  };
  look(node);
  if (!found) eachNode(node, look);
  return found;
}
function plainWords(node, ctx, between) {
  const lines = [];
  if (wantsRef(node, ctx) && !CELL_ROLES.has(node.role) && !/^(?:option|menuitem|treeitem)/.test(node.role)) plainNode(node, 0, lines, ctx);
  else renderChildren(node, 0, lines, ctx);
  return cleanLine(lines.filter(l => l.marker === undefined).map(l => l.s).join(between) || node.name || '');
}
// Column names: said once each, col3 for one without a name.
function keysOf(names) {
  const seen = new Set(), last = new Map();
  return names.map((name, i) => {
    const base = name || 'col' + (i + 1);
    let key = base, n = last.get(base) || 1;
    while (seen.has(key)) key = base + ' ' + ++n;
    last.set(base, n);
    seen.add(key);
    return key;
  });
}
function asObjects(rows, keys) {
  return rows.map(row => Object.fromEntries(Array.from(row, (value, i) => [keys[i] || 'col' + (i + 1), value === undefined ? '' : value])));
}

// The table's rows as cells in their columns: { cells: [{ at, wide, tall, node, head }], shown, foot }. Hidden cells keep
// their column. The parts of an ARIA grid that scrolls beside its pinned columns are put together by their row numbers.
function tableGrid(node) {
  const nodes = new Map();
  eachNode(node, n => { if (!nodes.has(n.el)) nodes.set(n.el, n); });
  const number = (el, name) => { const n = parseInt(el.getAttribute(name), 10); return n > 0 ? n : 0; };
  if (node.el instanceof HTMLTableElement) {
    return Array.from(node.el.rows).map(tr => {
      const section = tr.parentNode && tr.parentNode.nodeName;
      const cells = Array.from(tr.cells).map(td => ({
        wide: Math.min(td.colSpan || 1, 200), tall: td.rowSpan === 0 ? 1000 : Math.min(td.rowSpan || 1, 1000), node: nodes.get(td),
        head: td.nodeName === 'TH' || (nodes.get(td) || {}).role === 'columnheader', side: /^row/i.test(td.getAttribute('scope') || '') }));
      return { el: tr, section: tr.parentNode, cells, shown: nodes.has(tr) || cells.some(c => c.node), named: section === 'THEAD', foot: section === 'TFOOT' };
    });
  }
  const rows = [], byNumber = new Map();
  for (const row of rowNodes(node, [])) {
    const inTree = [];
    const collect = (n) => { for (const c of n.children) if (typeof c !== 'string' && !TABLE_ROLES.has(c.role)) { if (CELL_ROLES.has(c.role)) inTree.push(c.el); else collect(c); } };
    collect(row);
    // Hidden cells too, where they can be found (not through a shadow root).
    const all = Array.from(row.el.querySelectorAll('[role="gridcell"],[role="cell"],[role="columnheader"],[role="rowheader"],td,th'))
      .filter(e => e.parentElement && e.parentElement.closest('[role="row"],tr') === row.el);
    const els = inTree.every(e => all.includes(e)) ? all : inTree;
    const cells = els.map(el => ({ column: number(el, 'aria-colindex'), wide: Math.min(number(el, 'aria-colspan') || 1, 200),
      tall: Math.min(number(el, 'aria-rowspan') || 1, 1000), node: nodes.get(el), head: el.nodeName === 'TH' || el.getAttribute('role') === 'columnheader' }));
    if (!cells.length) continue;
    // The same row number in another part of the grid is the rest of the row; not when the body counts from 1 again.
    const top = cells.some(c => c.head), at = number(row.el, 'aria-rowindex'), key = (top ? 'h' : 'b') + at, same = at && byNumber.get(key);
    const taken = same ? new Set(same.cells.map(c => c.column)) : null;
    if (same && same.section !== row.el.parentNode && !cells.some(c => c.column && taken.has(c.column))) { same.cells.push(...cells); same.links.push(row); continue; }
    const made = { el: row.el, section: row.el.parentNode, cells, shown: true, links: [row], top, at };
    if (at) byNumber.set(key, made);
    rows.push(made);
  }
  // A grid that reuses its rows as it scrolls has them in any order; their numbers have the right one.
  // Not when parts of it each count from 1.
  const numbers = rows.filter(r => !r.top).map(r => r.at);
  if (rows.every(r => r.at) && new Set(numbers).size === numbers.length) rows.sort((a, b) => (a.top ? 0 : 1) - (b.top ? 0 : 1) || a.at - b.at);
  // Column numbers count only when every cell has one; those the grid leaves out leave no gap.
  if (rows.every(r => r.cells.every(c => c.column))) {
    const columns = Array.from(new Set(rows.flatMap(r => r.cells.flatMap(c => Array.from({ length: c.wide }, (_, i) => c.column + i))))).sort((a, b) => a - b);
    const place = new Map(columns.map((c, i) => [c, i]));
    for (const r of rows) for (const c of r.cells) c.at = place.get(c.column);
  }
  return rows;
}

// The one field that is all a cell holds: the column says what it is, so its value is the cell's.
function onlyField(node) {
  const inside = node.children.filter(c => typeof c !== 'string' || normalizeWhiteSpace(c));
  if (inside.length !== 1 || typeof inside[0] === 'string') return null;
  const child = inside[0];
  return FIELD_ROLES.has(child.role) || child.editable ? child : child.role === 'generic' || CELL_ROLES.has(child.role) ? onlyField(child) : null;
}
function cellWords(node, ctx) {
  const field = onlyField(node);
  if (!field || /^(?:checkbox|radio|switch)$/.test(field.role)) return plainWords(node, ctx, ' ');
  ctx.valueOnly = true;
  try {
    const words = plainWords(field, ctx, ' ');
    // Its name alone is what an empty field says, unless it holds the same word.
    return words !== field.name || normalizeWhiteSpace(field.el.value || field.el.innerText || '') ? words : '';
  } finally { ctx.valueOnly = false; }
}

// (2026-12-24) A seat map shows a letter or a mark in each cell, and what it is only in the button's name: "×" is
// "Seat 7C, aisle, occupied". Such cells say both. Only in a table that is mostly buttons, and never where a number is shown.
function buttonName(node) {
  const inside = node.children.filter(c => typeof c !== 'string' || normalizeWhiteSpace(c));
  const child = inside.length === 1 && typeof inside[0] !== 'string' ? inside[0] : null;
  if (child && child.role === 'button') return child.name;
  if (child && (child.role === 'generic' || CELL_ROLES.has(child.role))) return buttonName(child);
  return node.role === 'gridcell' && node.el.hasAttribute('aria-label') ? node.name : '';
}
function nameCells(grid, ctx) {
  const named = [];
  let filled = 0, buttons = 0;
  for (const row of grid) for (const cell of row.cells) {
    cell.words = cell.node ? cellWords(cell.node, ctx) : '';
    if (!cell.node || cell.head) continue;
    const name = cleanLine(normalizeWhiteSpace(buttonName(cell.node) || ''));
    if (cell.words || name) filled++;
    if (name.length <= 3) continue;
    buttons++;
    const isMark = cell.words.length <= 3 && !/\p{N}/u.test(cell.words) || /^\(picture: [^()]*\)$/.test(cell.words);
    if (isMark) named.push({ cell, name });
  }
  if (buttons * 2 <= filled) return;
  for (const { cell, name } of named) cell.words = cell.words ? cell.words + ' (' + name + ')' : name;
}

// `above`: column names from a header that is a table of its own (it stays in sight while the rows scroll).
function tableRows(node, ctx, above) {
  const grid = tableGrid(node), notes = [];
  nameCells(grid, ctx);
  const byEl = new Map();
  eachNode(node, n => { if (n.role === 'row') byEl.set(n.el, n); });
  // Every cell to its column; one that reaches down fills the rows below it.
  const MOST_COLUMNS = 1000;
  let reach = [], section = null, wide = 0;
  for (const row of grid) {
    if (row.section !== section) { reach = []; section = row.section; }  // a cell never reaches out of its part of the table
    row.values = []; row.heads = []; row.spanned = [];
    const put = (i, value, head, spanned) => { if (i < MOST_COLUMNS) { row.values[i] = value; row.heads[i] = head; row.spanned[i] = spanned; } };
    reach.forEach((r, i) => { if (r && r.left > 0) { put(i, r.value, r.head, r.spanned); r.left--; } });
    let next = 0;
    for (const cell of row.cells) {
      if (cell.at === undefined) { while (next in row.values) next++; } else next = cell.at;
      if (next >= MOST_COLUMNS) break;
      const value = cell.words;
      const head = cell.head && !cell.side;
      for (let i = 0; i < cell.wide && next + i < MOST_COLUMNS; i++) {
        put(next + i, value, head, i > 0);
        if (cell.tall > 1) reach[next + i] = { value, head, spanned: i > 0, left: cell.tall - 1 };
      }
      next += cell.wide;
    }
    wide = Math.max(wide, row.values.length);
  }
  // A header over several columns names each of them; a value over several is said once.
  const values = (row, all) => Array.from({ length: wide }, (_, i) => (all || !row.spanned[i]) && row.values[i] || '');
  const shown = grid.filter(r => r.shown && r.values.some(Boolean));
  // Column names: the rows on top that hold only headers (empty corners aside), joined where there are several ("2024 Q1").
  // One header across the whole table is a title over a group of rows, not a name.
  // A row's own header stands at its side ("9:00", "Refunds") and names no column.
  const isFull = (row) => wide > 1 && row.cells.length === 1 && row.cells[0].wide >= wide;
  const named = shown.some(r => r.named && !isFull(r));
  const heads = [];
  // (One header alone in a row under the names is the title of a group: "Fruit".)
  const areHeads = (row) => row.cells.every(c => c.head && !c.side) && !(heads.length && wide > 1 && row.cells.length === 1);
  const isHead = (row) => named ? !!row.named
    : areHeads(row) || (row.values.every((v, i) => row.heads[i] || !v) && row.values.some((v, i) => i > 0 && v));
  // A line across the table is a title when it is a header, or stands (with others) over one.
  const under = (i) => { while (i < shown.length && isFull(shown[i])) i++; return shown[i]; };
  const isTitle = (row, i) => isFull(row) && (row.cells[0].head || row.named || (!!under(i + 1) && isHead(under(i + 1))));
  const isFilter = (row) => row.cells.every(c => !c.node || onlyField(c.node) || !cellWords(c.node, ctx));  // a search field under each name
  let at = 0;
  for (; at < shown.length; at++) {
    const row = shown[at];
    if (!heads.length && isTitle(row, at)) notes.push('Over the table: ' + quote(row.values[0], 120) + '.');
    else if (isHead(row) && !isFull(row)) { if (!isFilter(row)) heads.push(values(row, true)); }
    else break;
  }
  const names = Array.from({ length: wide }, (_, i) => Array.from(new Set(heads.map(h => h[i]).filter(Boolean))).join(' '));
  const keys = keysOf(!heads.length && above && above.length === wide ? above : names);
  const again = new Set(heads.map(h => h.join('\n')));
  const cells = [], links = [], foot = [];
  for (const row of shown.slice(at)) {
    if ((isHead(row) || areHeads(row)) && again.has(values(row, true).join('\n'))) continue;  // the header, said again further down
    const line = values(row);
    if (!line.some(Boolean)) continue;
    if (row.foot) { foot.push(line.filter(Boolean).join(' | ')); continue; }
    cells.push(line);
    links.push((row.links || [byEl.get(row.el)]).map(n => n ? firstLink(n) : '').find(Boolean) || '');
  }
  const rows = asObjects(cells, keys);
  rows.forEach((row, i) => { if (links[i] && !('url' in row)) row.url = links[i]; });
  const said = Number(node.el.getAttribute('aria-rowcount'));
  if (said > grid.length) notes.push('The table says it has ' + said + ' rows; the page holds ' + grid.length + ' of them now.');
  if (foot.length) notes.push('Its last line, left out of the rows: ' + foot.join('; ').slice(0, 300) + '.');
  return { rows, note: notes.join(' '), names: heads.length ? names : null, wide };
}

// Comma, semicolon or tab separated text with "quoted, fields", up to `most` records.
function records(text, mark, most) {
  const rows = [];
  let row = [], field = '', quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c !== '"') field += c;
      else if (text[i + 1] === '"') { field += '"'; i++; }
      else quoted = false;
    } else if (c === '"' && !field) quoted = true;
    else if (c === mark) { row.push(field); field = ''; }
    else if (c === '\n' || c === '\r') {
      if (c === '\r' && text[i + 1] === '\n') i++;
      row.push(field); field = '';
      if (row.length > 1 || row[0].trim()) rows.push(row);
      row = [];
      if (rows.length >= most) { field = ''; break; }
    } else field += c;
  }
  if (field || row.length) { row.push(field); rows.push(row); }
  return rows.map(r => r.map(cleanLine));
}
function separated(text) {
  const said = /^\s*sep=(.)\r?\n/.exec(text);  // Excel's own first line
  if (said) return records(text.slice(said[0].length), said[1], MAX_ROWS + 2);
  // The mark that splits most of the first records into the same number of fields. Lines above them with one thing in them are a title.
  let best = null;
  for (const mark of ['\t', ';', ',', '|']) {
    const sample = records(text, mark, 20), count = new Map();
    for (const r of sample) count.set(r.length, (count.get(r.length) || 0) + 1);
    let width = 0;
    for (const [w, n] of count) if (!width || n > count.get(width) || (n === count.get(width) && w > width)) width = w;
    const fit = (count.get(width) || 0) / (sample.length || 1);
    if (width > 1 && (fit > 0.5 || width > 2 && fit === 0.5) && sample.length > 1 && (!best || fit > best.fit || (fit === best.fit && width > best.width)))
      best = { mark, fit, width, from: Math.max(0, sample.findIndex(r => r.filter(f => f.trim()).length > 1)) };
  }
  if (best) return records(text, best.mark, MAX_ROWS + 2 + best.from).slice(best.from);
  const isTable = /csv|tab-separated/i.test(document.contentType || '') || /\.(?:csv|tsv)$/i.test(location.pathname);
  return isTable ? records(text, text.slice(0, 2000).includes('\t') ? '\t' : ',', MAX_ROWS + 2) : null;
}
// A number too long to keep its digits (an order's id) stays as its digits, in quotes.
function parseJSON(text) {
  if (/\d{16}/.test(text)) {
    text = text.replace(/"[^"\\]*(?:\\.[^"\\]*)*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g,
      m => /^-?\d{16,}$/.test(m) && !Number.isSafeInteger(Number(m)) ? '"' + m + '"' : m);
  }
  return JSON.parse(text);
}
function jsonRows(value) {
  if (Array.isArray(value)) return { rows: value };
  let found = [];
  const look = (object, path, deep) => {
    for (const key of Object.keys(object)) {
      const item = object[key], at = path ? path + '.' + key : key;
      if (Array.isArray(item)) found.push({ at, item });
      else if (item && typeof item === 'object' && deep) look(item, at, deep - 1);
    }
  };
  if (value && typeof value === 'object') look(value, '', 2);
  if (found.length > 1) { const full = found.filter(f => f.item.length && typeof f.item[0] === 'object'); if (full.length) found = full; }
  if (found.length === 1) return { rows: found[0].item, note: 'From ' + quote(found[0].at, 80) + ' in the file.' };
  return { error: found.length ? 'This file is JSON with several lists (' + found.slice(0, 6).map(f => quote(f.at, 40)).join(', ') + '): JSON.parse what a text read gives.'
    : 'This file is JSON, but not a list.' };
}
function fileRows(pre) {
  const all = String(pre.textContent || '').replace(/^\ufeff/, ''), text = all.slice(0, 5000000);
  const isJSON = /json/i.test(document.contentType || '');
  if (isJSON || /^\s*[[{]/.test(text)) {
    try { return jsonRows(parseJSON(text)); } catch {}
    try { return { rows: text.split(/\r?\n/).filter(l => l.trim()).map(parseJSON) }; } catch {}  // one object a line
    if (isJSON) return { error: 'This file is JSON that can\'t be read' + (all.length > text.length ? ': it is too long.' : '.') };
  }
  const found = separated(text);
  if (!found || !found.length) return { error: 'This file isn\'t a table.' };
  const [head, ...rest] = found;
  const wider = rest.filter(r => r.length > head.length).length;
  const notes = [];
  if (wider) notes.push(wider + ' of its rows have more fields than the header.');
  if (all.length > text.length) notes.push('The file is longer than what was read of it.');
  return { rows: asObjects(rest, keysOf(head.map(h => h.trim()))), note: notes.join(' ') };
}

function rows(options) {
  options = options || {};
  const ctx = makeContext({ mode: 'overview', refPrefix: options.refPrefix, fold: false, cut: false, plain: true, bare: true, uncapped: true });
  const frames = [];
  let notes = [];
  const answer = (found) => {
    if (found.error) return { error: notes.concat(found.error).join(' '), choices: found.choices || [], frames, counter };
    if (found.note) notes.push(found.note);
    if (found.rows.length > MAX_ROWS) notes.push('Only the first ' + MAX_ROWS + ' rows.');
    return { text: JSON.stringify(Object.assign({ rows: found.rows.slice(0, MAX_ROWS) }, notes.length ? { note: notes.join(' ') } : {})), counter };
  };
  const file = filePre();
  const target = options.ref ? elementFor(String(options.ref)) : null;
  if (options.ref && !target) return { stale: true, nearest: nearest(String(options.ref)), counter };
  if (file && (!target || target === file)) return answer(fileRows(file));
  const modal = target ? null : openModal(document);
  if (modal) notes.push('A dialog is open: only what is in it was looked at.');
  const root = target || modal || D.body(document);
  if (!root) return answer({ error: 'The page has no table or list.' });
  const tables = [], lists = [];
  // Lists inside a list, and those of the menus around the page, aren't the list that was meant.
  const visit = (node, passed) => {
    for (const child of node.children) {
      if (typeof child === 'string') continue;
      if (child.role === 'iframe') { const path = childPath(child.el, ctx); if (path) frames.push(path); continue; }
      let skip = passed || (!target && AROUND_ROLES.has(child.role) && !holds(child, n => n.role === 'main'));
      if (TABLE_ROLES.has(child.role) && rowNodes(child, []).length) tables.push(child);
      else if (LIST_ROLES.has(child.role) && !passed && itemNodes(child, []).length > (child.el === target ? 0 : 1)) { lists.push(child); skip = true; }
      if (child.el !== target) visit(child, skip);
    }
  };
  visit(treeFor(root, ctx).root, false);
  // A header that is a table of its own, right over the one it names (it stays in sight while the rows scroll): nothing but a
  // <thead>, as many columns, the same place and width.
  const isOver = (head, body, read) => {
    const names = read.get(head).names, own = read.get(body).names, a = head.el.getBoundingClientRect(), b = body.el.getBoundingClientRect();
    return !!names && head.el.nodeName === 'TABLE' && !head.el.tBodies.length && !read.get(head).rows.length && read.get(body).rows.length > 0 &&
      read.get(body).wide === names.length && (!own || own.join('\n') === names.join('\n')) &&
      Math.abs(a.left - b.left) < 3 && Math.abs(a.width - b.width) < 24 && !holds(body, c => TABLE_ROLES.has(c.role));
  };
  let above = null, found = tables.concat(lists).filter(n => n.el === target);
  if (!found.length) {
    // A table that only lays the page out (no headers, and one row or another table in it) counts when there is nothing else.
    const hasHead = (n) => rowNodes(n, []).some(r => r.children.some(c => c.role === 'columnheader'));
    const data = tables.filter(n => hasHead(n) || (rowNodes(n, []).length > 1 && !holds(n, c => TABLE_ROLES.has(c.role))));
    found = data.length ? data : lists.length ? lists : tables;
    // One without any row or header (a box around a title) isn't the one that was meant either, while there is another. A header
    // without rows is a table that is empty now: it's never answered with something else on the page.
    if (found === data && data.length <= 8 && tables.length <= 20) {
      const read = new Map(tables.map(n => [n, tableRows(n, ctx)]));
      const heads = new Map();  // the table under each such header
      tables.forEach((n, i) => { if (tables[i + 1] && isOver(n, tables[i + 1], read)) heads.set(tables[i + 1], n); });
      const over = new Set(heads.values());
      const meant = tables.filter(n => !over.has(n) && (heads.has(n) || (data.includes(n) && (read.get(n).rows.length || read.get(n).names))));
      if (meant.length || lists.length) found = meant.length ? meant : lists;
      if (heads.has(found[0])) above = read.get(heads.get(found[0])).names;
    }
  }
  if (!found.length) return answer({ error: 'There is no table or list ' + (target ? 'in it.' : modal ? 'there.' : 'on this page.') });
  if (found.length > 1) {
    return answer({ error: (target ? 'It' : modal ? 'It' : 'The page') + ' has ' + found.length + (TABLE_ROLES.has(found[0].role) ? ' tables.' : ' lists.'),
      choices: found.slice(0, 8).map(n => ctx.prefix + refFor(n.el, n) + ' ' + n.role + (n.name ? ' ' + quote(n.name, 40) : '') + ' (' +
        (TABLE_ROLES.has(n.role) ? rowNodes(n, []) : itemNodes(n, [])).length + ')') });
  }
  if (TABLE_ROLES.has(found[0].role)) return answer(tableRows(found[0], ctx, above));
  return answer({ rows: itemNodes(found[0], []).map(item => {
    const url = firstLink(item);
    return Object.assign({ text: plainWords(item, ctx, ' | ') }, url ? { url } : {});
  }) });
}

function find(query, options) {
  options = options || {};
  let test;
  const m = /^\/(.+)\/([a-z]*)$/s.exec(String(query));
  if (m) {
    let regex;
    try { regex = new RegExp(m[1], m[2].replace(/[^imsu]/g, '') || 'i'); } catch (e) { return { error: 'bad regex: ' + e.message, counter }; }
    test = s => regex.test(s);
  } else {
    const needle = normalizeWhiteSpace(String(query)).toLowerCase();
    if (!needle) return { error: 'empty query', counter };
    test = s => s.toLowerCase().includes(needle);
  }
  const ctx = makeContext({ mode: 'overview', refPrefix: options.refPrefix, fold: false, cut: false, searched: true });
  const root = D.body(document) || D.documentElement(document);
  const file = filePre();
  const lines = file ? fileLines(file, FILE_CAP).map(s => ({ d: 0, s, el: file, text: true })) : root ? renderRoot(root, ctx, false) : [];
  const hits = [];
  let total = 0;
  for (const line of lines) {
    if (line.marker !== undefined || line.fold) continue;
    let s = line.s;
    if (!test(s)) continue;
    total++;
    if (hits.length >= FIND_CAP) continue;
    if (line.text) {
      if (s.length > 160) {
        let at = 0;
        try { at = m ? Math.max(0, s.search(new RegExp(m[1], m[2].replace(/[^imsu]/g, '') || 'i'))) : s.toLowerCase().indexOf(normalizeWhiteSpace(String(query)).toLowerCase()); } catch {}
        const start = Math.max(0, at - 60);
        s = (start > 0 ? '…' : '') + s.slice(start, start + 160) + (start + 160 < s.length ? '…' : '');
      }
      const ref = line.el ? moreRef(line.el) : null;
      const context = line.el ? contextHint(line.el) : '';
      s = (ref ? ctx.prefix + ref + ' text ' : 'text ') + quote(s) + (context ? ' in:' + quote(context, 40) : '');
    } else {
      // (2026-12-23) Words deep in a long field are found too, and shown with what stands around them.
      if (s.length > 320) {
        let at = 0;
        try { at = m ? s.search(new RegExp(m[1], m[2].replace(/[^imsu]/g, '') || 'i')) : s.toLowerCase().indexOf(normalizeWhiteSpace(String(query)).toLowerCase()); } catch {}
        const start = Math.max(120, at - 60);
        s = s.slice(0, 120) + '…' + (at + 20 > 120 ? s.slice(start, start + 160) + (start + 160 < s.length ? '…' : '') : '');
      }
      if (s.startsWith('- ')) s = s.slice(2);
    }
    hits.push(s);
  }
  // (#1552) Text inside a closed <details> isn't rendered, so the tree above has no line for it (find said "0 matches"
  // for an item the page plainly lists). Name the toggle that hides each match instead, outermost closed one only.
  if (root) {
    for (const details of D.qsa(root.ownerDocument, 'details:not([open])')) {
      let outer = true;
      for (let a = details.parentElement; a; a = a.parentElement)
        if (a.nodeName === 'DETAILS' && !a.open) { outer = false; break; }
      if (!outer) continue;
      let summary = null;
      for (let c = details.firstElementChild; c; c = c.nextElementSibling)
        if (c.nodeName === 'SUMMARY') { summary = c; break; }
      const toggle = summary && refOf.get(summary);
      if (!toggle) continue;
      const walker = D.createTreeWalker(root.ownerDocument, details, NodeFilter.SHOW_TEXT);
      let match = null;
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        if (summary.contains(n)) continue;
        const t = normalizeWhiteSpace(n.nodeValue || '');
        if (t && test(t)) { match = t; break; }
      }
      if (!match) continue;
      total++;
      if (hits.length >= FIND_CAP) continue;
      hits.push(ctx.prefix + describe(toggle) + ' collapsed, hides ' + quote(match, 80) + ': click ' + ctx.prefix + toggle + ', then find again');
    }
  }
  // (2026-12-22) Several words that never stand together ("add to cart walnut desk"): the lines holding all of them,
  // counting the item a control sits in, else the lines holding most of them. Said as such, so it isn't read as a match.
  let loose = '';
  const words = m ? [] : Array.from(new Set(normalizeWhiteSpace(String(query)).toLowerCase().split(' ').filter(w => w.length > 1)));
  if (!total && words.length > 1) {
    const scored = [];
    for (const line of lines) {
      if (line.marker !== undefined || line.fold || scored.length >= 400) continue;
      const own = line.s.toLowerCase();
      if (!words.some(w => own.includes(w))) continue;
      const context = line.el && (line.text || CONTROL_ROLES.has(line.node && line.node.role)) ? contextHint(line.el) : '';
      const all = own + ' ' + context.toLowerCase();
      scored.push({ line, context, own, score: words.filter(w => all.includes(w)).length });
    }
    const best = scored.reduce((most, x) => Math.max(most, x.score), 0);
    if (best > 1) {
      loose = best === words.length ? 'all' : 'some';
      for (const { line, context, own, score } of scored) {
        if (score !== best) continue;
        total++;
        if (hits.length >= 12) continue;
        let text = line.s.startsWith('- ') ? line.s.slice(2) : line.s;
        if (!line.text && text.length > 320) text = text.slice(0, 319) + '…';
        if (line.text) text = (line.el ? ctx.prefix + moreRef(line.el) + ' ' : '') + 'text ' + quote(text, 160);
        hits.push(text + (context && !own.includes(context.toLowerCase()) && !/ in:"/.test(text) ? ' in:' + quote(context, 40) : ''));
      }
    }
  }
  return { text: hits.join('\n'), total, shown: hits.length, loose, counter, path: ctx.path, frames: ctx.frames };
}

// --- naming an element instead of using its ref (2026-12-22) ---
//
// Everything that takes a ref also takes what a person would say: button "Add to cart", "Email", or either with
// in "Walnut desk" for the one in that row, card or section. The answer is one ref, or what to choose between.

const ROLE_WORDS = {
  field: null, input: null, textfield: null, text: null, box: null,
  dropdown: ['combobox', 'listbox'], select: ['combobox', 'listbox'], menu: ['combobox', 'listbox', 'menuitem', 'button'],
  textbox: ['textbox', 'searchbox', 'editable'], textarea: ['textbox', 'editable'], editor: ['editable', 'textbox'],
  toggle: ['switch', 'checkbox'], switch: ['switch', 'checkbox'], checkbox: ['checkbox', 'switch'],
  cell: ['gridcell', 'cell', 'columnheader', 'rowheader'], gridcell: ['gridcell', 'cell'],
  card: ['listitem', 'article', 'generic', 'link'], item: ['listitem', 'article', 'generic', 'option', 'menuitem', 'treeitem'],
  clickable: ['generic'], icon: ['button', 'link', 'img', 'generic'], image: ['img', 'image'],
  menuitem: ['menuitem', 'menuitemcheckbox', 'menuitemradio'],
};
const PART_ROLES = new Set(['main', 'navigation', 'banner', 'contentinfo', 'complementary', 'search', 'form', 'region', 'article',
  'group', 'table', 'grid', 'list', 'tabpanel', 'dialog', 'alertdialog']);
const NAMED_FIELDS = new Set(['textbox', 'searchbox', 'combobox', 'listbox', 'checkbox', 'switch', 'radio',
  'spinbutton', 'slider', 'editable']);

function roleOf(node) { return node.editable ? 'editable' : node.role; }

function parseNaming(query) {
  let text = normalizeWhiteSpace(String(query));
  let within = null;
  const tail = /\s+in:?\s*["“]([^"”]+)["”]$/i.exec(text);
  if (tail && tail.index > 0) { within = tail[1]; text = text.slice(0, tail.index); }
  const known = (word) => {
    const w = word.toLowerCase();
    return Object.prototype.hasOwnProperty.call(ROLE_WORDS, w) || LETTERS[w] || CONTROL_ROLES.has(w) || w === 'listitem' ||
      w === 'article' || w === 'editable' || w === 'row';
  };
  // (2026-12-23) button /load more/: a pattern, as find takes it.
  const pattern = /^(?:([a-z]+)\s*)?\/(.+)\/i?$/i.exec(text);
  if (pattern && (!pattern[1] || known(pattern[1]))) {
    try { return { within, options: [{ role: null, name: text }], pattern: { role: pattern[1] ? pattern[1].toLowerCase() : null, re: new RegExp(pattern[2], 'i') } }; } catch {}
  }
  const quoted = /^(?:([a-z]+)\s*)?["“](.+)["”]$/i.exec(text);
  if (quoted && (!quoted[1] || known(quoted[1])))
    return { within, options: [{ role: quoted[1] ? quoted[1].toLowerCase() : null, name: quoted[2].replace(/\\(["\\])/g, '$1') }] };
  const options = [{ role: null, name: text }];
  const first = /^([a-z]+)\s+(.+)$/i.exec(text), last = /^(.+)\s+([a-z]+)$/i.exec(text);
  if (first && known(first[1])) options.push({ role: first[1].toLowerCase(), name: first[2] });
  if (last && known(last[2])) options.push({ role: last[2].toLowerCase(), name: last[1] });
  return { within, options };
}

// "in" that belongs to the word before it: Log in, Sign in.
const VERB_IN = /(?:^|\s)(?:log|sign|check|opt|clock|zoom|fill|fade|turn)$/i;

function locate(query, options) {
  const answer = locateOnce(String(query), options || {});
  if (answer.matches.length) return answer;
  // A shell or a command line takes the quotes off: button Edit in Order 1042. Not the "in" of Log in, Sign in, Check in.
  const bare = /^(.+?)\s+in\s+(.+)$/i.exec(normalizeWhiteSpace(String(query)).replace(/["“”]/g, ''));
  const again = bare && !VERB_IN.test(bare[1]) ? locateOnce(bare[1] + ' in "' + bare[2] + '"', options || {}) : null;
  // (2026-12-23) button "Close" in dialog, Save in form "Address": a part of the page by its kind, as a read names it. Only an
  // open dialog without its name: "Delete in main" can mean the row called main, and quotes get lost on the way here.
  const part = /^(.+?)\s+in:?\s+([a-z]+)(?:\s+["“]([^"”]+)["”])?$/i.exec(normalizeWhiteSpace(String(query)));
  if (part && PART_ROLES.has(part[2].toLowerCase()) && (part[3] || /dialog$/i.test(part[2])) && (/["”]$/.test(part[1]) || !VERB_IN.test(part[1]))) {
    const there = locateOnce(part[1], Object.assign({}, options, { area: false, part: { role: part[2].toLowerCase(), name: part[3] || '' } }));
    if (there.matches.length) {
      // Both ways to read it find something, and not the same: what there is to choose from.
      const other = again ? again.matches.filter(m => !there.matches.some(t => t.ref === m.ref)) : [];
      return other.length ? { matches: there.matches.concat(other).slice(0, 8), total: there.total + other.length, loose: there.loose, counter } : there;
    }
  }
  return again && again.matches.length ? again : answer;
}

// The words after in: where they stand decides which thing is meant. An element's text for that, as a reader sees it
// (a space between elements) and as it is written, folded; worked out once per lookup.
function placesText() {
  const known = new Map();
  const fold = (s) => normalizeWhiteSpace(s).toLowerCase();
  const gather = (node, parts) => {
    if (node.nodeType === 3) { parts.push(node.nodeValue || ''); return; }
    if (node.nodeType !== 1 || /^(?:script|style|template|noscript)$/i.test(node.localName)) return;
    if (node.shadowRoot) for (const child of node.shadowRoot.childNodes) gather(child, parts);
    for (const child of node.childNodes) gather(child, parts);
  };
  return (node) => {
    let texts = known.get(node);
    if (!texts) {
      const parts = [];
      gather(node, parts);
      known.set(node, texts = [fold(parts.join(' ')), fold(parts.join(''))]);
    }
    return texts;
  };
}
// Whole words only: Order 1 isn't in Order 10.
function hasWords(text, words) {
  const letter = /[\p{L}\p{N}]/u;
  for (let i = text.indexOf(words); i >= 0; i = text.indexOf(words, i + 1)) {
    const before = text.slice(0, i), after = text.slice(i + words.length);
    if (!(letter.test(words[0]) && /[\p{L}\p{N}]$/u.test(before)) && !(/[\p{L}\p{N}]$/u.test(words) && /^[\p{L}\p{N}]/u.test(after))) return true;
  }
  return false;
}
const PLACE_TAGS = new Set(['li', 'tr', 'article', 'option', 'dd', 'details']);
const PLACE_ROLES = new Set(['listitem', 'row', 'article', 'option', 'treeitem', 'menuitem']);
// The rows of a list or a table (a dd is one fact about a card, not a row).
const ROWS = [...PLACE_TAGS, ...Array.from(PLACE_ROLES, r => '[role=' + r + ']')].filter(s => s !== 'dd').join(',');
function isPlaceItem(el) { return el.nodeType === 1 && (PLACE_TAGS.has(el.localName) || PLACE_ROLES.has(el.getAttribute('role') || '')); }
const HEADING_SELECTOR = 'h1,h2,h3,h4,h5,h6,legend,caption,summary,[role=heading]';
// (A form's own fields can hide its methods, form.querySelector say: taken from the prototype.)
function within(el, selector) { return Array.from(Element.prototype.querySelectorAll.call(el, selector)); }
function headingIn(node) {
  if (node.nodeType !== 1) return null;
  return Element.prototype.matches.call(node, HEADING_SELECTOR) ? node : within(node, HEADING_SELECTOR)[0] || null;
}
// The smallest thing around el that belongs to the words: the row, card or section that shows them itself. Climbing out of
// el's own row into the list finds every other row's words too, so there only the heading above el counts, and never a
// neighbour of the same kind. In doubt there is no home: the answer then lists what there is instead of taking one.
// `known`: what was already found out about places and their children (a table's rows, asked for by every row's button).
function homeFor(el, words, root, textOf, known) {
  const shows = (node) => {
    let answer = known.shows.get(node);
    if (answer === undefined) known.shows.set(node, answer = textOf(node).some(t => hasWords(t, words)));
    return answer;
  };
  const labelled = (node) => hasWords(normalizeWhiteSpace(node.getAttribute('aria-label') || '').toLowerCase(), words);
  if (el !== root && labelled(el)) return null;
  const sameKind = (a, b) => {
    if (a.nodeType !== b.nodeType) return false;
    if (a.nodeType !== 1) return true;
    if (a.localName !== b.localName) return false;
    if (!a.classList.length && !b.classList.length) return true;
    return Array.from(a.classList).some(c => b.classList.contains(c));
  };
  // Whether a branch says something itself besides the names of its controls.
  const speaks = (node) => {
    let text = textOf(node)[0];
    for (const c of within(node, 'button,a,input,select,textarea,[role=button],[role=link]')) {
      const own = textOf(c)[0];
      if (own) text = text.replace(own, ' ');
    }
    return /[\p{L}\p{N}]/u.test(text);
  };
  let branch = el, leftItem = false;
  for (let home = parentElementOrShadowHost(el); home; branch = home, home = parentElementOrShadowHost(home)) {
    leftItem = leftItem || (branch !== el && isPlaceItem(branch));
    if (labelled(home)) return home;
    if (shows(home)) {
      const inShadow = home.shadowRoot && branch.parentNode === home.shadowRoot;
      const holder = inShadow ? home.shadowRoot : home;
      let of = known.kids.get(holder);
      if (!of || !of.kids.includes(branch) || of.kids.some(n => n !== branch && !textOf(n)[0])) {
        const kids = Array.from(holder.childNodes).filter(n => n === branch || ((n.nodeType === 1 || n.nodeType === 3) && textOf(n)[0]));
        known.kids.set(holder, of = { kids, showing: kids.map((n, i) => i).filter(i => shows(kids[i])) });
      }
      const kids = of.kids, at = kids.indexOf(branch);
      const having = of.showing.filter(i => i !== at);
      const above = having.filter(i => i < at).pop();
      const s = above !== undefined ? above : having[0];
      if (s === undefined) return isPlaceItem(home) ? home : null;  // the words run across several of its parts
      const place = kids[s];
      const heading = headingIn(place), row = heading && closestIn(heading, ROWS);
      if (heading && shows(heading) && s < at && !isPlaceItem(place) && !(row && row !== place && place.contains(row))) {
        // The section's own title, unless another title stands between it and el.
        const between = kids.slice(s + 1, at);
        return between.some(n => { const h = headingIn(n); return h && h.localName <= heading.localName; }) || (sameKind(place, branch) && speaks(branch)) ? null : home;
      }
      if (leftItem || isPlaceItem(place)) return null;
      // The words are those of one row of a list or table beside el: el isn't in that row. The list can also be a card's facts,
      // so what is further out doesn't win over el without a word either (`doubt`).
      if (place.nodeType === 1 && within(place, ROWS).some(shows)) { known.doubt.push({ el, home }); return null; }
      if (branch !== el && sameKind(place, branch) && speaks(branch)) return null;
      if (isPlaceItem(home)) return home;
      const others = s < at ? kids.slice(s + 1, at) : kids.slice(0, at);
      return others.some(n => sameKind(n, place)) ? null : home;
    }
    if (home === root) return null;
  }
  return null;
}

// A name that goes on after these words (not in the middle of one).
function beginsWith(name, words) { return name.length > words.length && name.startsWith(words) && !/^[\p{L}\p{N}]/u.test(name.slice(words.length)); }
// What follows a name without changing what it names: a time. Never a count, a price, a sign or another word.
function isAside(rest) {
  return /^[\s·•|,(–—-]*\d{1,2}:\d{2}(?:\s*[ap]\.?m\.?)?(?:\s*[–—-]\s*\d{1,2}:\d{2}(?:\s*[ap]\.?m\.?)?)?\)?$/i.test(rest);
}
// Picking one of these does nothing but pick it.
const CHOICE_ROLES = new Set(['option', 'radio', 'treeitem']);
const TIMED_ROLES = new Set(['option', 'radio', 'treeitem', 'tab']);
// Whether what is shown in `box` (or its label) begins with exactly these words as a line of their own, with everything else
// that is in its name below them. Words that are only marked in the middle of a line (the letters typed so far, in bold), or
// that something other than text goes on (a picture's words, a field), are a part of a longer name.
function hasOwnLine(box, words, name) {
  const fold = (s) => normalizeWhiteSpace(s).toLowerCase().replace(/[\s:*…]+$/, '');
  const tight = (s) => fold(s).replace(/\s+/g, '');
  return [box, ...Array.from(box.labels || [])].some(shown => {
    const text = shown.innerText || '';
    if (fold(text.split('\n').find(line => /\S/.test(line)) || '') !== words || tight(text) !== tight(name)) return false;
    const walker = D.createTreeWalker(document, shown, NodeFilter.SHOW_TEXT);
    const range = document.createRange();
    let line = '', under = 0;
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (!/\S/.test(n.nodeValue || '')) continue;
      range.selectNodeContents(n);
      const at = range.getBoundingClientRect();
      if (!at.height) continue;
      if (tight(line).length < tight(words).length) { line += n.nodeValue; under = Math.max(under, at.bottom); }
      else if (at.top < under - 2) return false;
    }
    return fold(line) === words || tight(line) === tight(words);
  });
}
// What acts when something in it is pressed, and of those the ones whose first line may stand for the whole.
const ACTS = 'button,a[href],summary,label,option,[role=button],[role=link],[role=menuitem],[role=menuitemcheckbox],[role=menuitemradio],' +
  '[role=option],[role=radio],[role=checkbox],[role=switch],[role=tab],[role=treeitem]';
const LINED = 'a[href],label,[role=link],[role=option],[role=radio],[role=treeitem]';
function pressable(el) { return getComputedStyle(el).cursor === 'pointer' || !!closestIn(el, ACTS + ',[onclick],[tabindex]:not([tabindex="-1"])'); }
function closestIn(el, selector) {
  // Through the slot of a web component too: its button can be in there.
  for (let node = el; node; node = node.assignedSlot || parentElementOrShadowHost(node)) if (Element.prototype.matches.call(node, selector)) return node;
  return null;
}

function locateOnce(query, options) {
  const root = openModal(document) || D.body(document);
  const wanted = parseNaming(query);
  if (!root || !wanted.options[0].name) return { matches: [], total: 0, counter };
  const fold = (s) => normalizeWhiteSpace(s).toLowerCase().replace(/[\s:*…]+$/, '');
  const ctx = makeContext({ refPrefix: options.refPrefix });
  const all = [];
  const collect = (node) => {
    for (const child of node.children) {
      if (typeof child === 'string') continue;
      foldHandle(child, ctx);
      const take = child.role !== 'iframe' && wantsRef(child, ctx);
      if (take) {
        const names = [child.name, child.props.placeholder];
        if (child.role === 'heading') { child.name = child.name || headingParts(child).text; names.push(child.name); }
        else if (!child.name && child.children.every(c => typeof c === 'string')) names.push(child.children.join(' '));
        if (child.role === 'gridcell' && typeof child.value === 'string') names.push(child.value);
        all.push({ node: child, el: child.el, role: roleOf(child), names: names.filter(Boolean).map(fold) });
      }
      const was = ctx.inClickable;
      if (take && hasPointerCursor(child)) ctx.inClickable = true;
      collect(child);
      ctx.inClickable = was;
    }
  };
  const tree = treeFor(root);
  if (options.part) {
    // Only what is in the parts of that kind (and that name), outermost first so nothing is taken twice.
    const wantedPart = options.part, parts = [];
    const seek = (node) => {
      for (const child of node.children) {
        if (typeof child === 'string') continue;
        const fits = child.role === wantedPart.role || (wantedPart.role === 'dialog' && child.role === 'alertdialog');
        if (fits && (!wantedPart.name || fold(child.name || '') === fold(wantedPart.name))) parts.push(child); else seek(child);
      }
    };
    seek(tree.root);
    if (!parts.length) return { matches: [], total: 0, counter };
    parts.forEach(collect);
  } else collect(tree.root);

  const roleFits = (c, role) => {
    if (!role) return true;
    if (c.role === role) return true;
    const roles = ROLE_WORDS[role];
    return roles === null ? NAMED_FIELDS.has(c.role) : !!roles && roles.includes(c.role);
  };
  // Of the ones left, those whose own row, card or section shows the words after in.
  const words = wanted.within ? fold(wanted.within) : '';
  const textOf = placesText();
  const onPage = !words || textOf(root).some(t => hasWords(t, words)) || within(root, '[aria-label]').some(e => hasWords(fold(e.getAttribute('aria-label') || ''), words));
  const inside = (list) => {
    if (!words) return list;
    if (!onPage) return [];
    const known = { shows: new Map(), kids: new Map(), doubt: [] };
    const homes = list.map(c => ({ c, home: homeFor(c.el, words, root, textOf, known) })).filter(h => h.home);
    const won = homes.filter(a => !homes.some(b => b.home !== a.home && a.home.contains(b.home)));
    const doubted = known.doubt.filter(d => won.some(w => w.home !== d.home && w.home.contains(d.home)));
    return won.map(a => a.c).concat(list.filter(c => doubted.some(d => d.el === c.el)));
  };
  const narrow = (list) => {
    if (options.field) { const fields = list.filter(c => NAMED_FIELDS.has(c.role)); if (fields.length) list = fields; }
    else if (list.length > 1) { const real = list.filter(c => c.role !== 'heading' && c.role !== 'img'); if (real.length) list = real; }
    list = inside(list);
    if (list.length > 1) {
      // An item around the very thing that was named isn't a second match; nor is the same link twice.
      list = list.filter(a => !list.some(b => b !== a && a.el !== b.el && a.el.contains(b.el)));
      const url = (c) => c.role === 'link' && c.el.href ? String(c.el.href) : null;
      if (url(list[0]) && list.every(c => url(c) === url(list[0]))) list = [list[0]];
    }
    return list;
  };
  const answer = (list, loose) => ({ loose: loose === true,
    matches: list.slice(0, 8).map(c => {
      const ref = refFor(c.el, c.node);
      if (c.node) describeRef(ref, c.node);
      const context = CONTROL_ROLES.has(c.role) ? contextHint(c.el) : '';
      return { ref, text: (c.node ? describe(ref) : ref + ' text') + (context ? ' in:' + quote(context, 40) : '') };
    }), total: list.length, counter });

  // (2026-12-23) A part of the page, for a read of only that: main, region "Results". Before a link that is called Main.
  const part = options.area ? /^([a-z]+)(?:\s+["“](.+)["”])?$/i.exec(normalizeWhiteSpace(String(query))) : null;
  const area = part && PART_ROLES.has(part[1].toLowerCase()) ? part[1].toLowerCase() : null;
  if (area) {
    const parts = [];
    eachNode(tree.root, (node) => {
      if (node.role === area && (!part[2] || fold(node.name || '') === fold(part[2]))) parts.push({ node, el: node.el, role: area, names: [] });
    });
    if (parts.length) return answer(parts);
  }

  // Only the whole name counts: Send isn't Don't send, Delete isn't Undelete. What merely contains it is offered below.
  let elsewhere = [];
  // (2026-12-23) A picture or a heading in a button that says more: Delete, then "3 files".
  const isInside = (c, name) => {
    const acts = c.role === 'img' || c.role === 'heading' ? closestIn(c.el, ACTS) : null;
    if (!acts || acts === c.el || Element.prototype.matches.call(acts, LINED)) return false;
    const holder = all.find(o => o.el === acts);
    return !(holder && holder.names.includes(name)) && !textOf(acts).some(t => fold(t) === name);
  };
  for (const option of wanted.options) {
    const name = fold(option.name);
    if (!name) continue;
    const named = all.filter(c => roleFits(c, option.role) && c.names.includes(name) && (option.role || !isInside(c, name)));
    const found = narrow(named);
    if (found.length) return answer(found);
    if (!elsewhere.length) elsewhere = named;
  }
  // (2026-12-23) Two ways a name copied or remembered from a read differs from the whole one: cut where the read cut it
  // ("Lena Vogt Nov 4 Re: Kontor …"), or without the count behind it (Load more (10 remaining)). Only when one has it.
  const isCut = (name) => /…$/.test(name) && fold(name).length >= 20;
  // Only a count, and only behind what shows more of something: Delete isn't "Delete (3 selected)".
  const uncounted = (name) => /^(?:load|show|see|view|more)\b/.test(name)
    ? name.replace(/\s*\(\d[\d.,]*(?:\s(?:remaining|more|left|new|unread|items?|results?))?\)$/, '') : name;
  for (const option of wanted.options) {
    const name = fold(option.name);
    if (!name) continue;
    const found = narrow(all.filter(c => roleFits(c, option.role) &&
      c.names.some(n => isCut(option.name) ? n.startsWith(name) : n !== name && uncounted(n) === name)));
    if (found.length === 1) return answer(found);
  }
  // (2026-12-23) A pattern: what the agent itself says is only a part of the name. Several are listed, as always.
  if (wanted.pattern && !options.strict) {
    const found = narrow(all.filter(c => roleFits(c, wanted.pattern.role) && c.names.some(n => wanted.pattern.re.test(n.slice(0, 300)))));
    if (found.length) return answer(found, true);
  }
  // (2026-12-23) What a thing is called, without what only goes with it: a time (Board prep · 09:00), a tab's count, the lines
  // under the name of a choice (Priya Raman, then an address). Only when nothing else begins like that, and never on something
  // that acts: on a button the time says whose appointment it cancels.
  let begins = false;
  for (const option of options.strict ? [] : wanted.options) {
    const name = fold(option.name);
    if (name.length < 3) continue;
    const list = narrow(all.filter(c => roleFits(c, option.role) && c.names.some(n => beginsWith(n, name))));
    begins = begins || list.length > 0;
    if (list.length !== 1) continue;
    const c = list[0], rests = c.names.filter(n => beginsWith(n, name)).map(n => n.slice(name.length));
    if ((TIMED_ROLES.has(c.role) && rests.every(isAside)) || (c.role === 'tab' && rests.every(t => /^\s*\(?\d{1,5}\)?$/.test(t))) ||
        (CHOICE_ROLES.has(c.role) && hasOwnLine(c.el, name, c.names.find(n => beginsWith(n, name))))) return answer(list, true);
  }
  // main is the whole page where it has none.
  if (area === 'main' && !part[2]) return { matches: [{ ref: refFor(root, null), text: 'the page' }], total: 1, counter };
  // Words on the page that belong to no control: the smallest element showing exactly them can still be pointed at.
  if (!options.field && !options.part && !wanted.pattern) {
    const name = fold(wanted.options[0].name);
    const walker = D.createTreeWalker(document, root, NodeFilter.SHOW_TEXT);
    const texts = [];
    let isPart = false;
    // Words in something that acts count only when they are all it says (Cancel isn't "Cancel 09:00" with the time in bold);
    // the first line of a link or a choice does when nothing else has the name. Null: they don't count.
    const standing = (el, text) => {
      const acts = closestIn(text.assignedSlot || el, ACTS);
      if (!acts) return 'whole';
      const known = all.find(c => c.el === acts || (acts.control && c.el === acts.control));
      // (All it shows counts too where the page gives it another name for screen readers.)
      const says = !known ? textOf(acts) : acts.hasAttribute('aria-label') ? known.names.concat(textOf(acts)) : known.names;
      if (says.some(t => cut ? t.startsWith(name) : fold(t) === name)) return 'whole';
      return !cut && known && Element.prototype.matches.call(acts, LINED) && known.names.some(n => hasOwnLine(known.el, name, n)) ? 'part' : null;
    };
    const lines = (el) => (el.innerText || '').split('\n').map(fold);
    // text "…" is how find writes them. Its words may stand in several parts of one line (Pipeline review, then 10:00).
    const isText = !wanted.options[0].role || wanted.options[0].role === 'text';
    const cut = isCut(wanted.options[0].name);
    const says = (el) => textOf(el).some(t => cut ? t.startsWith(name) : t.length <= name.length + 40 && fold(t) === name);
    for (let n = walker.nextNode(); isText && n && texts.length < 40; n = walker.nextNode()) {
      const own = fold(n.nodeValue || '');
      if (!own || !(cut ? own.startsWith(name) || name.startsWith(own) : name.startsWith(own))) continue;
      let el = n.parentElement;
      for (let up = 0; el && own !== name && !says(el); up++, el = el.parentElement) {
        if (el === root || up === 4 || textOf(el)[0].length > name.length + 40) { el = null; break; }
      }
      // In something that can be pressed, a line with more in it is another text: Cancel, then 09:00 in bold.
      if (el && pressable(el) && !says(el) && !(own === name && lines(el).includes(name))) continue;
      const stands = el && isElementVisible(el) && !texts.some(t => t.el === el) ? standing(el, n) : null;
      if (!stands || (stands === 'part' && options.strict)) continue;
      isPart = isPart || stands === 'part';
      texts.push({ el, role: 'text', names: [name] });
    }
    const found = isText ? narrow(texts) : [];
    if (found.length) return answer(found, isPart);
    // One word may be all a plain element that acts says (Cancel 09:00): only longer names go without their time.
    if (isText && !options.strict && !begins && name.includes(' ')) {
      const longer = [];
      const again = D.createTreeWalker(document, root, NodeFilter.SHOW_TEXT);
      for (let n = again.nextNode(); n && longer.length < 2; n = again.nextNode()) {
        const own = fold(n.nodeValue || ''), el = n.parentElement;
        if (el && beginsWith(own, name) && isElementVisible(el) && !pressable(el) && !longer.some(t => t.el === el)) longer.push({ el, role: 'text', names: [own] });
      }
      const one = narrow(longer);
      if (longer.length === 1 && one.length === 1 && isAside(longer[0].names[0].slice(name.length))) return answer(one, true);
    }
  }
  // Nothing: the ones with that name elsewhere, then those whose name has it in it, then those sharing the most words.
  const names = wanted.options.map(o => fold(o.name)).filter(Boolean);
  const parts = names[0].split(' ').filter(w => w.length > 2);
  const near = all.map(c => ({ c, score: elsewhere.includes(c) ? 1000 : (c.names.some(n => names.some(w => hasWords(n, w))) ? 100 : 0) +
      parts.filter(w => c.names.some(n => n.includes(w))).length }))
    .filter(x => x.score > 0 && (!options.field || NAMED_FIELDS.has(x.c.role))).sort((a, b) => b.score - a.score).slice(0, 5);
  return { matches: [], total: 0, near: answer(near.map(x => x.c)).matches.map(x => x.text), counter };
}

// --- a page that is still loading (2026-12-22) ---
//
// Apps that fetch after they load show "Loading…" first; a read taken then is a wasted turn. Before the first read of an
// address, a page that says it is loading gets a moment more. Once per address: a page that says so forever costs it once.
// (2026-12-23) So does a page that is still filling in: nothing in its main part or its first heading yet, or its content
// still changing. Apps fetch when they have loaded, so a read at that moment had only the frame around the page.
let contentAwaited = null;
const STILL_MS = 120;     // the page counts as filled in after this long without a change
const FILLING_MS = 600;   // the most a page that only keeps changing gets
const EMPTY_MS = 1000;    // the most a page with an empty main part gets
const LOADING_WORDS = /^(?:(?:loading|please wait|one moment|fetching)\b[^.!?…]{0,40}[.…]*|searching\b[^.!?…]{0,40}(?:\.{3}|…))$/i;
function looksLoading() {
  const root = D.body(document);
  if (!root) return false;
  const shown = (el) => {
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && r.bottom > 0 && r.top < innerHeight && isElementVisible(el);
  };
  for (const el of D.qsa(document, '[aria-busy="true"],[role="progressbar"]:not([aria-valuenow])')) if (shown(el)) return true;
  // A grey stand-in for text. One with words in it is the finished content in a box that kept its name.
  for (const el of D.qsa(document, '[class*="skeleton" i],[class*="shimmer" i]')) if (!hasText(el) && shown(el)) return true;
  const walker = D.createTreeWalker(document, root, NodeFilter.SHOW_TEXT);
  let looked = 0;
  for (let n = walker.nextNode(); n && looked < 3000; n = walker.nextNode(), looked++) {
    const raw = n.nodeValue || '';
    if (raw.length > 120 || !LOADING_WORDS.test(normalizeWhiteSpace(raw))) continue;
    const el = n.parentElement;
    if (el && !/^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|OPTION|TITLE)$/.test(el.nodeName) && !el.closest('button:not([disabled]),a,[role=button]:not([aria-disabled=true])') && shown(el)) return true;
  }
  return false;
}
function hasText(el) {
  const walker = D.createTreeWalker(document, el, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    if (normalizeWhiteSpace(n.nodeValue || '') && n.parentElement && !/^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE)$/.test(n.parentElement.nodeName)) return true;
  }
  return false;
}
// Nothing to see or use in el: no text, picture, frame or control, nothing in a web component.
function isBare(el) {
  if (el.shadowRoot || within(el, 'img,svg,canvas,video,iframe,object,embed,input,select,textarea,button').length || hasText(el)) return false;
  return !within(el, '*').some((x) => x.shadowRoot);
}
function looksEmpty() {
  const body = D.body(document);
  if (!body) return true;
  const standing = (el) => { const s = getComputedStyle(el); return s.display !== 'none' && s.visibility !== 'hidden'; };
  const main = D.qsa(document, 'main,[role=main]')[0], title = D.qsa(document, 'h1')[0];
  // A heading with a name is one drawn as a picture; a name on the main part says nothing about what is in it.
  const named = title && (title.hasAttribute('aria-label') || title.hasAttribute('aria-labelledby'));
  return isBare(main || body) || !!(title && !named && standing(title) && isBare(title));
}
// When the page last got data for itself (its own fetches; pictures and trackers don't count), performance.now() time.
function lastFetched() {
  let at = 0;
  for (const e of performance.getEntriesByType('resource')) {
    if ((e.initiatorType === 'fetch' || e.initiatorType === 'xmlhttprequest') && e.responseEnd > at) at = e.responseEnd;
  }
  return at;
}
// Whether the page, at the address it is at now, should get a moment more before its first read. The app asks again every
// few milliseconds (AgentDriver.awaitContent): its clock keeps time where a page's own timers don't (WebKit slows those of
// a tab that isn't on screen to one a second).
let filling = null;       // { place, start, changed, watch } while an address is waited for
function stopFilling() { if (filling) { filling.watch.disconnect(); filling = null; } }
function contentPending(ms) {
  const place = location.href, now = performance.now();
  if (filling && filling.place !== place) stopFilling();
  if (!filling) {
    if (contentAwaited === place || !armed || !/^https?:$/.test(location.protocol)) return false;
    // A page that finished loading a while ago has had its time; an address an app has just changed to hasn't.
    const load = contentAwaited === null ? performance.getEntriesByType('navigation')[0] : null;
    const state = { place, start: now, changed: load && load.loadEventEnd > 0 ? load.loadEventEnd : now, watch: null };
    state.watch = new MutationObserver(() => { state.changed = performance.now(); });
    state.watch.observe(document, { subtree: true, childList: true, characterData: true });
    contentAwaited = place;
    filling = state;
  }
  const passed = now - filling.start;
  const still = now - Math.max(filling.changed, lastFetched()) >= STILL_MS;
  const more = passed < ms && ((!still && passed < FILLING_MS) || looksLoading() || (passed < EMPTY_MS && looksEmpty()));
  if (!more) stopFilling();
  return more;
}

function describe(ref) {
  ref = String(ref);
  const d = descOf.get(ref);
  if (!d) return ref;
  return ref + ' ' + d.role + (d.name ? ' ' + quote(d.name, 80) : '');
}

function nearest(ref) {
  ref = String(ref);
  const d = descOf.get(ref);
  if (!d) return null;
  const stale = byRef.get(ref)?.deref();
  const root = openModal(document) || D.body(document);
  if (!root) return null;
  const tree = treeFor(root);
  let found = null;
  const walk = (node) => {
    if (found || typeof node === 'string') return;
    if (node.el !== stale && (node.editable ? 'editable' : node.role) === d.role && (node.name || '') === d.name &&
        (LETTERS[node.role] || CONTROL_ROLES.has(node.role) || node.editable || (d.name && isHandle(node)))) {
      found = node;
      return;
    }
    node.children.forEach(walk);
  };
  const ctx = makeContext({});
  eachNode(tree.root, (node) => foldHandle(node, ctx));
  walk(tree.root);
  if (!found) return null;
  const newRefValue = refFor(found.el, found);
  describeRef(newRefValue, found);
  return describe(newRefValue);
}

function rect(ref) {
  const el = elementFor(ref);
  if (!el) return null;
  const r = el.getBoundingClientRect();
  return { x: r.x, y: r.y, width: r.width, height: r.height };
}

function boxes() {
  const ctx = makeContext({ mode: 'interactive' });
  const root = openModal(document) || D.body(document);
  const lines = root ? unfoldedWhenShort(root, () => renderRoot(root, ctx, true), ctx) : [];  // the controls a read shows
  const out = [];
  const vw = window.innerWidth, vh = window.innerHeight;
  const seen = new Set();
  for (const line of lines) {
    if (!line.node || !line.el || seen.has(line.el)) continue;
    const ref = refOf.get(line.el);
    if (!ref || !INTERACTIVE_LETTERS.has(ref[0])) continue;
    seen.add(line.el);
    const r = line.el.getBoundingClientRect();
    if (r.width <= 0 || r.height <= 0 || r.right <= 0 || r.bottom <= 0 || r.left >= vw || r.top >= vh) continue;
    out.push({ ref, x: r.x, y: r.y, width: r.width, height: r.height });
  }
  return { boxes: out, frames: ctx.frames, viewport: { width: vw, height: vh }, scroll: { x: window.scrollX, y: window.scrollY } };
}

function inspect(ref) {
  const el = elementFor(ref);
  if (!el) return null;
  const r = el.getBoundingClientRect();
  const lines = [describe(ref)];
  const attrs = [];
  for (const name of ['id', 'class', 'name', 'type', 'href', 'role', 'aria-label', 'placeholder', 'title', 'for', 'action', 'method', 'autocomplete', 'data-testid']) {
    let v = el.getAttribute(name);
    if (v === null) continue;
    if (v.length > 80) v = v.slice(0, 79) + '…';
    attrs.push(name + '=' + quote(v));
  }
  lines.push('<' + el.localName + (attrs.length ? ' ' + attrs.join(' ') : '') + '>');
  lines.push('rect x=' + Math.round(r.x) + ' y=' + Math.round(r.y) + ' w=' + Math.round(r.width) + ' h=' + Math.round(r.height) +
    ' (viewport ' + window.innerWidth + '×' + window.innerHeight + ')');
  const style = getComputedStyle(el);
  const states = [];
  beginAriaCaches();
  try {
    if (isElementHiddenForAria(el)) states.push('hidden-for-aria');
    if (!isElementVisible(el)) states.push('not-visible');
    if (!receivesPointerEvents(el)) states.push('pointer-events:none');
  } finally { endAriaCaches(); }
  if (isElementInert(el)) states.push('inert');
  if (el.disabled) states.push('disabled');
  if (el === D.activeElement(document)) states.push('focused');
  lines.push('cursor=' + style.cursor + ' display=' + style.display + ' visibility=' + style.visibility + (states.length ? ' ' + states.join(' ') : ''));
  const secret = isSecretField(el);
  if ('value' in el && typeof el.value === 'string') lines.push(secret ? 'value=(hidden, ' + el.value.length + ' chars)' : 'value=' + quote(el.value, FULL_VALUE_CAP));
  const text = normalizeWhiteSpace(el.innerText || '');
  if (text) lines.push(secret ? 'text=(hidden, ' + text.length + ' chars)' : 'text=' + quote(text, el.isContentEditable ? FULL_VALUE_CAP : 200));
  return lines.join('\n');
}

// The content box of the frame element showing window.frames[index], in this frame's viewport (CSS px).
function frameBox(index) {
  const win = window.frames[index];
  if (!win) return null;
  const search = (root) => {
    for (const el of root.querySelectorAll('iframe,frame')) {
      if (el.contentWindow === win) return el;
    }
    for (const host of root.querySelectorAll('*')) {
      if (host.shadowRoot) { const found = search(host.shadowRoot); if (found) return found; }
    }
    return null;
  };
  const el = search(document);
  if (!el) return null;
  const r = el.getBoundingClientRect();
  const cs = getComputedStyle(el);
  return { x: r.left + el.clientLeft + parseFloat(cs.paddingLeft || '0'), y: r.top + el.clientTop + parseFloat(cs.paddingTop || '0'),
    width: el.clientWidth, height: el.clientHeight };
}

function disarm() {
  armed = false;
  stopFilling();
  for (const handler of disarmHandlers.splice(0)) { try { handler(); } catch {} }
  refOf = new WeakMap(); foldRefOf = new WeakMap(); moreRefOf = new WeakMap();
  byRef = new Map(); descOf = new Map();
  lastFrameText = null;
  lastTouched = null;
  try { delete globalThis.__aereAgent; } catch {}
  return true;
}

// (Review round 2026-12-11, #1697) A child frame first gets only the hello stub (`AgentPageFeature.childStubSource`);
// when the engine is injected there on demand, it keeps the stub's frame id (no second hello: a second one would make
// the driver forget the frame it is calling into) and disarms the stub with itself.
const stub = globalThis.__aereAgentStub || null;
if (stub) { disarmHandlers.push(() => { try { stub.disarm(); } catch {} }); }

async function hello() {
  if (stub) return;
  try {
    const handler = globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers.aereAgent;
    if (!handler || !armed) return;
    const reply = await handler.postMessage({ type: 'hello', path: framePath() });
    if (typeof reply === 'number' && reply >= 0) frameId = reply;
  } catch {}
}

const api = Object.freeze({
  count,
  version: 1,
  get frameId() { return stub ? stub.frameId : frameId; },
  get armed() { return armed; },
  snapshot,
  find,
  locate,
  fileText,
  rows,
  contentPending,
  looksLoading,
  // The action scripts look their targets up here: the last one is remembered (weakly) so a fold keeps showing it.
  element: (ref) => { const el = elementFor(ref); if (el) lastTouched = new WeakRef(el); return el; },
  refFor: (el) => (el && D.nodeType(el) === 1 ? refFor(el, null) : null),
  describe,
  nearest,
  rect,
  boxes,
  inspect,
  path: framePath,
  frameBox,
  disarm,
  hello,
  onDisarm: (fn) => { if (typeof fn === 'function') disarmHandlers.push(fn); },
  internal: Object.freeze({
    getAriaRole, getElementAccessibleName, isElementHiddenForAria, isElementVisible, receivesPointerEvents,
    beginAriaCaches, endAriaCaches, normalizeWhiteSpace, generateAriaTree, contextHint, isElementInert,
  }),
});
Object.defineProperty(globalThis, '__aereAgent', { value: api, configurable: true, enumerable: false, writable: false });
hello();
"""#
}
