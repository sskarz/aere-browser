//
//  AgentRoleUtilsScript.swift
//  Aere Browser
//
//  (M18 Phase 1) Playwright's role computation, accessible names and hidden checks (packages/injected/src/roleUtils.ts
//  and domUtils.ts, Apache-2.0, Copyright (c) Microsoft Corporation), transpiled to plain JavaScript for the agent
//  driver's isolated `aere-agent` content world. See THIRD_PARTY_NOTICES.md and docs/features/m18-agent-driver.md.
//  Generated from the TypeScript; edit the port's notes in the source string, not the logic, unless re-porting.
//

import Foundation

nonisolated enum AgentRoleUtilsScript {
    static let source = #"""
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

// Ported for Aere Browser from Playwright (https://github.com/microsoft/playwright, Apache-2.0):
// packages/injected/src/domUtils.ts and packages/injected/src/roleUtils.ts, transpiled to plain JavaScript.
// Changes: TypeScript types and module imports/exports removed (everything lives in one closure in Aere's isolated
// "aere-agent" content world); @isomorphic/cssTokenizer replaced by the minimal tokenizer below.

// (Aere) A minimal stand-in for Playwright's @isomorphic/cssTokenizer: only what getCSSContent's mini parser reads
// (strings, attr(ident), "/", whitespace). Anything else becomes a delimiter, which makes the parser give up as before.
const css = (() => {
  class WhitespaceToken {}
  class StringToken { constructor(v) { this.value = v; } }
  class DelimToken { constructor(v) { this.value = v; } }
  class FunctionToken { constructor(v) { this.value = v; } }
  class IdentToken { constructor(v) { this.value = v; } }
  class CloseParenToken {}
  function tokenize(text) {
    const out = [];
    let i = 0;
    while (i < text.length) {
      const c = text[i];
      if (/\s/.test(c)) { while (i < text.length && /\s/.test(text[i])) i++; out.push(new WhitespaceToken()); continue; }
      if (c === '"' || c === "'") {
        let v = ''; i++;
        while (i < text.length && text[i] !== c) {
          if (text[i] === '\\' && i + 1 < text.length) {
            const hex = /^[0-9a-fA-F]{1,6}/.exec(text.slice(i + 1));
            if (hex) { v += String.fromCodePoint(parseInt(hex[0], 16)); i += 1 + hex[0].length; if (/\s/.test(text[i] || '')) i++; continue; }
            v += text[i + 1]; i += 2; continue;
          }
          v += text[i++];
        }
        i++; out.push(new StringToken(v)); continue;
      }
      if (/[A-Za-z_\-]/.test(c)) {
        let v = '';
        while (i < text.length && /[A-Za-z0-9_\-]/.test(text[i])) v += text[i++];
        if (text[i] === '(') { i++; out.push(new FunctionToken(v)); } else out.push(new IdentToken(v));
        continue;
      }
      if (c === ')') { i++; out.push(new CloseParenToken()); continue; }
      i++; out.push(new DelimToken(c));
    }
    return out;
  }
  return { tokenize, WhitespaceToken, StringToken, DelimToken, FunctionToken, IdentToken, CloseParenToken };
})();

let globalOptions = {};
function setGlobalOptions(options) {
    globalOptions = options;
}
function isInsideScope(scope, element) {
    while (element) {
        if (scope.contains(element))
            return true;
        element = enclosingShadowHost(element);
    }
    return false;
}
function enclosingElement(node) {
    if (D.nodeType(node) === 1 /* Node.ELEMENT_NODE */)
        return node;
    return node.parentElement ?? undefined;
}
function parentElementOrShadowHost(element) {
    if (element.parentElement)
        return element.parentElement;
    if (!element.parentNode)
        return;
    if (D.nodeType(element.parentNode) === 11 /* Node.DOCUMENT_FRAGMENT_NODE */ && element.parentNode.host)
        return element.parentNode.host;
}
// https://html.spec.whatwg.org/multipage/interaction.html#inert-subtrees
// Inert elements cannot be focused, clicked or otherwise interacted with.
function isElementInert(element) {
    // Inert applies to all flat tree descendants, so we look up the hierarchy.
    for (let e = element; e; e = parentElementOrShadowHost(e)) {
        if (e.hasAttribute('inert'))
            return true;
    }
    return false;
}
function enclosingShadowRootOrDocument(element) {
    let node = element;
    while (node.parentNode)
        node = node.parentNode;
    if (D.nodeType(node) === 11 /* Node.DOCUMENT_FRAGMENT_NODE */ || D.nodeType(node) === 9 /* Node.DOCUMENT_NODE */)
        return node;
}
function getAssociatedLabels(element) {
    // https://html.spec.whatwg.org/multipage/forms.html#category-label
    const isNonHiddenInput = element.nodeName === 'INPUT' && element.type !== 'hidden';
    if (['BUTTON', 'METER', 'OUTPUT', 'PROGRESS', 'SELECT', 'TEXTAREA'].includes(element.nodeName) || isNonHiddenInput)
        return [...element.labels || []];
    if (!element.localName.includes('-'))
        return [];
    // Custom elements expose labels only through ElementInternals. Read the association from the labels instead.
    const root = element.getRootNode();
    let labelsByControl = cacheLabelsByControl?.get(root);
    if (!labelsByControl) {
        labelsByControl = new Map();
        const allLabels = [...root.querySelectorAll('label')];
        if (root instanceof HTMLLabelElement)
            allLabels.unshift(root);
        for (const label of allLabels) {
            const control = label.control;
            if (!control)
                continue;
            let labels = labelsByControl.get(control);
            if (!labels) {
                labels = [];
                labelsByControl.set(control, labels);
            }
            labels.push(label);
        }
        cacheLabelsByControl?.set(root, labelsByControl);
    }
    return labelsByControl.get(element) || [];
}
function enclosingShadowHost(element) {
    while (element.parentElement)
        element = element.parentElement;
    return parentElementOrShadowHost(element);
}
// Assumption: if scope is provided, element must be inside scope's subtree.
function closestCrossShadow(element, css, scope) {
    while (element) {
        const closest = element.closest(css);
        if (scope && closest !== scope && closest?.contains(scope))
            return;
        if (closest)
            return closest;
        element = enclosingShadowHost(element);
    }
}
function getElementComputedStyle(element, pseudo) {
    const cache = pseudo === '::before' ? cacheStyleBefore : pseudo === '::after' ? cacheStyleAfter : cacheStyle;
    if (cache && cache.has(element))
        return cache.get(element);
    const style = element.ownerDocument ? window.getComputedStyle(element, pseudo) : undefined;
    cache?.set(element, style);
    return style;
}
function isElementStyleVisibilityVisible(element, style) {
    const cached = cacheStyleVisibility?.get(element);
    if (cached !== undefined)
        return cached;
    const result = computeElementStyleVisibilityVisible(element, style);
    cacheStyleVisibility?.set(element, result);
    return result;
}
function computeElementStyleVisibilityVisible(element, style) {
    style = style ?? getElementComputedStyle(element);
    if (!style)
        return true;
    // Element.checkVisibility checks for content-visibility and also looks at
    // styles up the flat tree including user-agent ShadowRoots, such as the
    // details element for example.
    // Use the prototype because named form controls can override the method.
    if (!Element.prototype.checkVisibility.call(element) && !isWebKitListBoxOptionVisible(element, style))
        return false;
    if (style.visibility !== 'visible')
        return false;
    return true;
}
function isListBoxSelect(select) {
    return select.multiple || select.size > 1;
}
// WebKit does not create renderers for list box options, so checkVisibility() returns false for them.
function isWebKitListBoxOptionVisible(element, style) {
    if (globalOptions.browserNameForWorkarounds !== 'webkit' || element.nodeName !== 'OPTION' || style.display === 'none')
        return false;
    const select = element.closest('select');
    if (!select || !isListBoxSelect(select))
        return false;
    for (let e = element.parentElement; e && e !== select; e = e.parentElement) {
        if (getElementComputedStyle(e)?.display === 'none')
            return false;
    }
    return isElementStyleVisibilityVisible(select);
}
function computeBox(element) {
    // Note: this logic should be similar to waitForDisplayedAtStablePosition() to avoid surprises.
    const style = getElementComputedStyle(element);
    if (!style)
        return { visible: true, inline: false };
    const cursor = style.cursor;
    if (style.display === 'contents') {
        // display:contents is not rendered itself, but its child nodes are.
        for (let child = D.firstChild(element); child; child = D.nextSibling(child)) {
            if (D.nodeType(child) === 1 /* Node.ELEMENT_NODE */ && isElementVisible(child))
                return { visible: true, inline: false, cursor };
            if (D.nodeType(child) === 3 /* Node.TEXT_NODE */ && isVisibleTextNode(child))
                return { visible: true, inline: true, cursor };
        }
        return { visible: false, inline: false, cursor };
    }
    if (!isElementStyleVisibilityVisible(element, style))
        return { cursor, visible: false, inline: false };
    const rect = element.getBoundingClientRect();
    return { cursor, visible: rect.width > 0 && rect.height > 0, inline: style.display === 'inline' };
}
function isElementVisible(element) {
    return computeBox(element).visible;
}
const kTextNodeRange = Symbol('playwrightTextNodeRange');
function isVisibleTextNode(node) {
    // https://stackoverflow.com/questions/1461059/is-there-an-equivalent-to-getboundingclientrect-for-text-nodes
    // Reuse a single range per document. Browsers update every live range upon each DOM mutation
    // until the range is garbage collected, so creating a range per text node slows the page down.
    const document = node.ownerDocument;
    const range = (document[kTextNodeRange] ?? (document[kTextNodeRange] = D.createRange(document)));
    range.selectNode(node);
    const rect = range.getBoundingClientRect();
    const result = rect.width > 0 && rect.height > 0;
    // Collapse the range back to the document, so that it does not retain the node.
    range.setStart(document, 0);
    range.collapse(true);
    return result;
}
function elementSafeTagName(element) {
    const tagName = element.tagName;
    if (typeof tagName === 'string') { // Fast path.
        // Tag names in html documents are already uppercase. Lowercase names come from
        // svg/mathml elements and from xml/xhtml documents, and they all start with
        // a lowercase letter, so uppercasing can be skipped otherwise.
        const firstCharCode = tagName.charCodeAt(0);
        if (firstCharCode >= 97 && firstCharCode <= 122)
            return tagName.toUpperCase();
        return tagName;
    }
    // Named inputs, e.g. <input name=tagName>, will be exposed as fields on the parent <form>
    // and override its properties.
    if (element instanceof HTMLFormElement)
        return 'FORM';
    // Elements from the svg namespace do not have uppercase tagName right away.
    return element.tagName.toUpperCase();
}
let cacheStyle;
let cacheStyleBefore;
let cacheStyleAfter;
let cacheStyleVisibility;
let cacheLabelsByControl;
let domCachesCounter = 0;
function beginDOMCaches() {
    ++domCachesCounter;
    cacheStyle ?? (cacheStyle = new Map());
    cacheStyleBefore ?? (cacheStyleBefore = new Map());
    cacheStyleAfter ?? (cacheStyleAfter = new Map());
    cacheStyleVisibility ?? (cacheStyleVisibility = new Map());
    cacheLabelsByControl ?? (cacheLabelsByControl = new Map());
}
function endDOMCaches() {
    if (!--domCachesCounter) {
        cacheStyle = undefined;
        cacheStyleBefore = undefined;
        cacheStyleAfter = undefined;
        cacheStyleVisibility = undefined;
        cacheLabelsByControl = undefined;
    }
}



function hasExplicitAccessibleName(e) {
    return e.hasAttribute('aria-label') || e.hasAttribute('aria-labelledby');
}
// https://www.w3.org/TR/wai-aria-practices/examples/landmarks/HTML5.html
const kAncestorPreventingLandmark = 'article:not([role]), aside:not([role]), main:not([role]), nav:not([role]), section:not([role]), [role=article], [role=complementary], [role=main], [role=navigation], [role=region]';
// https://www.w3.org/TR/wai-aria-1.2/#global_states
const kGlobalAriaAttributes = [
    ['aria-atomic', undefined],
    ['aria-busy', undefined],
    ['aria-controls', undefined],
    ['aria-current', undefined],
    ['aria-describedby', undefined],
    ['aria-details', undefined],
    // Global use deprecated in ARIA 1.2
    // ['aria-disabled', undefined],
    ['aria-dropeffect', undefined],
    // Global use deprecated in ARIA 1.2
    // ['aria-errormessage', undefined],
    ['aria-flowto', undefined],
    ['aria-grabbed', undefined],
    // Global use deprecated in ARIA 1.2
    // ['aria-haspopup', undefined],
    ['aria-hidden', undefined],
    // Global use deprecated in ARIA 1.2
    // ['aria-invalid', undefined],
    ['aria-keyshortcuts', undefined],
    ['aria-label', ['caption', 'code', 'deletion', 'emphasis', 'generic', 'insertion', 'paragraph', 'presentation', 'strong', 'subscript', 'superscript']],
    ['aria-labelledby', ['caption', 'code', 'deletion', 'emphasis', 'generic', 'insertion', 'paragraph', 'presentation', 'strong', 'subscript', 'superscript']],
    ['aria-live', undefined],
    ['aria-owns', undefined],
    ['aria-relevant', undefined],
    ['aria-roledescription', ['generic']],
];
function hasGlobalAriaAttribute(element, forRole) {
    return kGlobalAriaAttributes.some(([attr, prohibited]) => {
        return !prohibited?.includes(forRole || '') && element.hasAttribute(attr);
    });
}
function hasTabIndex(element) {
    return !Number.isNaN(Number(String(element.getAttribute('tabindex'))));
}
function isFocusable(element) {
    // TODO:
    // - "inert" attribute makes the whole substree not focusable
    // - when dialog is open on the page - everything but the dialog is not focusable
    return !isNativelyDisabled(element) && (isNativelyFocusable(element) || hasTabIndex(element));
}
function isNativelyFocusable(element) {
    const tagName = elementSafeTagName(element);
    if (['BUTTON', 'DETAILS', 'SELECT', 'TEXTAREA'].includes(tagName))
        return true;
    if (tagName === 'A' || tagName === 'AREA')
        return element.hasAttribute('href');
    if (tagName === 'INPUT')
        return !element.hidden;
    return false;
}
// https://w3c.github.io/html-aam/#html-element-role-mappings
// https://www.w3.org/TR/html-aria/#docconformance
const kImplicitRoleByTagName = {
    'A': (e) => {
        return e.hasAttribute('href') ? 'link' : null;
    },
    'AREA': (e) => {
        return e.hasAttribute('href') ? 'link' : null;
    },
    'ARTICLE': () => 'article',
    'ASIDE': () => 'complementary',
    'BLOCKQUOTE': () => 'blockquote',
    'BUTTON': () => 'button',
    'CAPTION': () => 'caption',
    'CODE': () => 'code',
    'DATALIST': () => 'listbox',
    'DD': () => 'definition',
    'DEL': () => 'deletion',
    'DETAILS': () => 'group',
    'DFN': () => 'term',
    'DIALOG': () => 'dialog',
    'DT': () => 'term',
    'EM': () => 'emphasis',
    'FIELDSET': () => 'group',
    'FIGURE': () => 'figure',
    'FOOTER': (e) => closestCrossShadow(e, kAncestorPreventingLandmark) ? null : 'contentinfo',
    'FORM': (e) => hasExplicitAccessibleName(e) ? 'form' : null,
    'H1': () => 'heading',
    'H2': () => 'heading',
    'H3': () => 'heading',
    'H4': () => 'heading',
    'H5': () => 'heading',
    'H6': () => 'heading',
    'HEADER': (e) => closestCrossShadow(e, kAncestorPreventingLandmark) ? null : 'banner',
    'HR': () => 'separator',
    'HTML': () => 'document',
    'IMG': (e) => (e.getAttribute('alt') === '') && !e.getAttribute('title') && !hasGlobalAriaAttribute(e) && !hasTabIndex(e) ? 'presentation' : 'img',
    'INPUT': (e) => {
        const type = e.type.toLowerCase();
        if (['email', 'search', 'tel', 'text', 'url', ''].includes(type)) {
            // https://html.spec.whatwg.org/multipage/input.html#concept-input-list
            const list = getIdRefs(e, e.getAttribute('list'))[0];
            if (list && elementSafeTagName(list) === 'DATALIST')
                return 'combobox';
            return type === 'search' ? 'searchbox' : 'textbox';
        }
        if (type === 'hidden')
            return null;
        // File inputs do not have a role by the spec: https://www.w3.org/TR/html-aam-1.0/#el-input-file.
        // However, there are open issues about fixing it: https://github.com/w3c/aria/issues/1926.
        // All browsers report it as a button, and it is rendered as a button, so we do "button".
        if (type === 'file')
            return 'button';
        return inputTypeToRole[type] || 'textbox';
    },
    'INS': () => 'insertion',
    'LI': () => 'listitem',
    'MAIN': () => 'main',
    'MARK': () => 'mark',
    'MATH': () => 'math',
    'MENU': () => 'list',
    'METER': () => 'meter',
    'NAV': () => 'navigation',
    'OL': () => 'list',
    'OPTGROUP': () => 'group',
    'OPTION': () => 'option',
    'OUTPUT': () => 'status',
    'P': () => 'paragraph',
    'PROGRESS': () => 'progressbar',
    'SEARCH': () => 'search',
    'SECTION': (e) => hasExplicitAccessibleName(e) ? 'region' : null,
    'SELECT': (e) => isListBoxSelect(e) ? 'listbox' : 'combobox',
    'STRONG': () => 'strong',
    'SUB': () => 'subscript',
    'SUP': () => 'superscript',
    // For <svg> we default to Chrome behavior:
    // - Chrome reports 'img'.
    // - Firefox reports 'diagram' that is not in official ARIA spec yet.
    // - Safari reports 'no role', but still computes accessible name.
    'SVG': () => 'img',
    'TABLE': () => 'table',
    'TBODY': () => 'rowgroup',
    'TD': (e) => {
        const table = closestCrossShadow(e, 'table');
        const role = table ? getExplicitAriaRole(table) : '';
        return (role === 'grid' || role === 'treegrid') ? 'gridcell' : 'cell';
    },
    'TEXTAREA': () => 'textbox',
    'TFOOT': () => 'rowgroup',
    'TH': (e) => {
        const scope = e.getAttribute('scope');
        if (scope === 'col' || scope === 'colgroup')
            return 'columnheader';
        if (scope === 'row' || scope === 'rowgroup')
            return 'rowheader';
        const nextSibling = e.nextElementSibling;
        const prevSibling = e.previousElementSibling;
        const row = !!e.parentElement && elementSafeTagName(e.parentElement) === 'TR' ? e.parentElement : undefined;
        // Chromium/Safari: A TH that is the only cell in a table is not labeling any content, thus it's technically not a header. Do not assign a role.
        // Firefox: Follows the spec and assigns `columnheader`. We prioritize Chrome/Safari semantics.
        if (!nextSibling && !prevSibling) {
            if (row) {
                const table = closestCrossShadow(row, 'table');
                // If there's only one row in the table, this TH has no column to head
                if (table && table.rows.length <= 1)
                    return null;
            }
            return 'columnheader';
        }
        // Tables are built up incrementally by iterating over them in a particular pattern. In order to emulate this,
        // we check only immediate siblings and occasionally the parent row
        // This doesn't seem to directly follow the spec, but matches Chromium behavior
        // https://source.chromium.org/chromium/chromium/src/+/main:third_party/blink/renderer/modules/accessibility/ax_node_object.cc;l=1585-1623
        if (isHeaderCell(nextSibling) && isHeaderCell(prevSibling))
            return 'columnheader';
        if (isNonEmptyDataCell(nextSibling) || isNonEmptyDataCell(prevSibling))
            return 'rowheader';
        // As long as we didn't exclude it above, it's still a TH, so default to columnheader
        return 'columnheader';
    },
    'THEAD': () => 'rowgroup',
    'TIME': () => 'time',
    'TR': () => 'row',
    'UL': () => 'list',
};
function isHeaderCell(element) {
    return !!element && elementSafeTagName(element) === 'TH';
}
function isNonEmptyDataCell(element) {
    if (!element || elementSafeTagName(element) !== 'TD')
        return false;
    return !!(element.textContent?.trim() || element.children.length > 0);
}
const kPresentationInheritanceParents = {
    'DD': ['DL', 'DIV'],
    'DIV': ['DL'],
    'DT': ['DL', 'DIV'],
    'LI': ['OL', 'UL'],
    'TBODY': ['TABLE'],
    'TD': ['TR'],
    'TFOOT': ['TABLE'],
    'TH': ['TR'],
    'THEAD': ['TABLE'],
    'TR': ['THEAD', 'TBODY', 'TFOOT', 'TABLE'],
};
function getImplicitAriaRole(element) {
    const implicitRole = kImplicitRoleByTagName[elementSafeTagName(element)]?.(element) || '';
    if (!implicitRole)
        return null;
    // Inherit presentation role when required.
    // https://www.w3.org/TR/wai-aria-1.2/#conflict_resolution_presentation_none
    let ancestor = element;
    while (ancestor) {
        const parent = parentElementOrShadowHost(ancestor);
        const parents = kPresentationInheritanceParents[elementSafeTagName(ancestor)];
        if (!parents || !parent || !parents.includes(elementSafeTagName(parent)))
            break;
        const parentExplicitRole = getExplicitAriaRole(parent);
        if ((parentExplicitRole === 'none' || parentExplicitRole === 'presentation') && !hasPresentationConflictResolution(parent, parentExplicitRole))
            return parentExplicitRole;
        ancestor = parent;
    }
    return implicitRole;
}
const validRoles = ['alert', 'alertdialog', 'application', 'article', 'banner', 'blockquote', 'button', 'caption', 'cell', 'checkbox', 'code', 'columnheader', 'combobox',
    'complementary', 'contentinfo', 'definition', 'deletion', 'dialog', 'directory', 'document', 'emphasis', 'feed', 'figure', 'form', 'generic', 'grid',
    'gridcell', 'group', 'heading', 'img', 'insertion', 'link', 'list', 'listbox', 'listitem', 'log', 'main', 'mark', 'marquee', 'math', 'meter', 'menu',
    'menubar', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'navigation', 'none', 'note', 'option', 'paragraph', 'presentation', 'progressbar', 'radio', 'radiogroup',
    'region', 'row', 'rowgroup', 'rowheader', 'scrollbar', 'search', 'searchbox', 'separator', 'slider',
    'spinbutton', 'status', 'strong', 'subscript', 'superscript', 'switch', 'tab', 'table', 'tablist', 'tabpanel', 'term', 'textbox', 'time', 'timer',
    'toolbar', 'tooltip', 'tree', 'treegrid', 'treeitem'];
function getExplicitAriaRole(element) {
    // https://www.w3.org/TR/wai-aria-1.2/#document-handling_author-errors_roles
    const roles = (element.getAttribute('role') || '').toLowerCase().split(' ').map(role => role.trim());
    return roles.find(role => validRoles.includes(role)) || null;
}
function hasPresentationConflictResolution(element, role) {
    // https://www.w3.org/TR/wai-aria-1.2/#conflict_resolution_presentation_none
    return hasGlobalAriaAttribute(element, role) || isFocusable(element);
}
function getAriaRole(element) {
    const cached = cacheAriaRole?.get(element);
    if (cached !== undefined)
        return cached;
    const role = computeAriaRole(element);
    cacheAriaRole?.set(element, role);
    return role;
}
function computeAriaRole(element) {
    const explicitRole = getExplicitAriaRole(element);
    if (!explicitRole)
        return getImplicitAriaRole(element);
    if (explicitRole === 'none' || explicitRole === 'presentation') {
        const implicitRole = getImplicitAriaRole(element);
        if (hasPresentationConflictResolution(element, implicitRole))
            return implicitRole;
    }
    return explicitRole;
}
function getAriaBoolean(attr) {
    return attr === null ? undefined : attr.toLowerCase() === 'true';
}
function isElementIgnoredForAria(element) {
    return ['STYLE', 'SCRIPT', 'NOSCRIPT', 'TEMPLATE'].includes(elementSafeTagName(element));
}
// https://www.w3.org/TR/wai-aria-1.2/#tree_exclusion, but including "none" and "presentation" roles
// Not implemented:
//   `Any descendants of elements that have the characteristic "Children Presentational: True"`
// https://www.w3.org/TR/wai-aria-1.2/#aria-hidden
function isElementHiddenForAria(element) {
    if (isElementIgnoredForAria(element))
        return true;
    const style = getElementComputedStyle(element);
    const isSlot = element.nodeName === 'SLOT';
    if (style?.display === 'contents' && !isSlot) {
        // display:contents is not rendered itself, but its child nodes are.
        for (let child = D.firstChild(element); child; child = D.nextSibling(child)) {
            if (D.nodeType(child) === 1 /* Node.ELEMENT_NODE */ && !isElementHiddenForAria(child))
                return false;
            if (D.nodeType(child) === 3 /* Node.TEXT_NODE */ && isVisibleTextNode(child))
                return false;
        }
        return true;
    }
    // Note: <option> inside <select> are not affected by visibility or content-visibility.
    // Same goes for <slot>.
    const isOptionInsideSelect = element.nodeName === 'OPTION' && !!element.closest('select');
    if (!isOptionInsideSelect && !isSlot && !isElementStyleVisibilityVisible(element, style))
        return true;
    return belongsToDisplayNoneOrAriaHiddenOrNonSlotted(element);
}
function belongsToDisplayNoneOrAriaHiddenOrNonSlotted(element) {
    let hidden = cacheIsHidden?.get(element);
    if (hidden === undefined) {
        hidden = false;
        // When parent has a shadow root, all light dom children must be assigned to a slot,
        // otherwise they are not rendered and considered hidden for aria.
        // Note: needed for <option> and <slot>, which skip checkVisibility above.
        if (element.parentElement && element.parentElement.shadowRoot && !element.assignedSlot)
            hidden = true;
        // display:none and aria-hidden=true are considered hidden for aria.
        if (!hidden) {
            const style = getElementComputedStyle(element);
            hidden = !style || style.display === 'none' || getAriaBoolean(element.getAttribute('aria-hidden')) === true;
        }
        // Check recursively.
        if (!hidden) {
            const parent = parentElementOrShadowHost(element);
            if (parent)
                hidden = belongsToDisplayNoneOrAriaHiddenOrNonSlotted(parent);
        }
        cacheIsHidden?.set(element, hidden);
    }
    return hidden;
}
// Text nodes are usually hidden together with their parent element, with the exception of
// a few cases where the parent is rendered, but the text node itself is not.
// Such text nodes are neither visible nor exposed to aria.
function isTextNodeNotRendered(text) {
    const parent = text.parentElement;
    if (!parent)
        return false;
    if (parent.shadowRoot && !text.assignedSlot)
        return true;
    // Closed <details> only renders the <summary> element.
    // It is actually the same shadowRoot scenario as above, but user-agent shadow roots
    // are not acessible to JavaScript, so we manually check only the most common scenario.
    if (elementSafeTagName(parent) === 'DETAILS' && !parent.open)
        return true;
    // Browsers render the non-empty "label" attribute of <option> instead of its text.
    if (elementSafeTagName(parent) === 'OPTION' && trimFlatString(parent.getAttribute('label') || ''))
        return true;
    return false;
}
function getIdRefs(element, ref) {
    if (!ref)
        return [];
    const root = enclosingShadowRootOrDocument(element);
    if (!root)
        return [];
    try {
        // ID reference lists are separated by ASCII whitespace, which does not include e.g. &nbsp;.
        const ids = ref.split(/[ \t\n\f\r]+/).filter(id => !!id);
        const result = [];
        for (const id of ids) {
            // https://www.w3.org/TR/wai-aria-1.2/#mapping_additional_relations_error_processing
            // "If more than one element has the same ID, the user agent SHOULD use the first element found with the given ID"
            const firstElement = root.querySelector('#' + CSS.escape(id));
            if (firstElement && !result.includes(firstElement))
                result.push(firstElement);
        }
        return result;
    }
    catch (e) {
        return [];
    }
}
function trimFlatString(s) {
    // "Flat string" at https://w3c.github.io/accname/#terminology
    return s.trim();
}
function asFlatString(s) {
    // "Flat string" at https://w3c.github.io/accname/#terminology
    // Note that non-breaking spaces are preserved.
    return s.split('\u00A0').map(chunk => chunk.replace(/\r\n/g, '\n').replace(/[\u200b\u00ad]/g, '').replace(/\s\s*/g, ' ')).join('\u00A0').trim();
}
function queryInAriaOwned(element, selector) {
    const result = [...element.querySelectorAll(selector)];
    for (const owned of getIdRefs(element, element.getAttribute('aria-owns'))) {
        if (owned.matches(selector))
            result.push(owned);
        result.push(...owned.querySelectorAll(selector));
    }
    return result;
}
function getCSSContent(element, pseudo) {
    // Relevant spec: 2.6.2 from https://w3c.github.io/accname/#computation-steps.
    // Additional considerations: https://github.com/w3c/accname/issues/204.
    // Firefox renders the "label" attribute of <option> and <optgroup> through ::before
    // in its user agent stylesheet. The label is accounted for separately.
    if (pseudo === '::before' && isOptionOrOptgroupWithLabel(element))
        return undefined;
    const cache = pseudo === '::before' ? cachePseudoContentBefore : (pseudo === '::after' ? cachePseudoContentAfter : cachePseudoContent);
    if (cache?.has(element))
        return cache?.get(element);
    const style = getElementComputedStyle(element, pseudo);
    let content;
    if (style) {
        const contentValue = style.content;
        if (contentValue && contentValue !== 'none' && contentValue !== 'normal') {
            if (style.display !== 'none' && style.visibility !== 'hidden') {
                // Note: all browsers ignore display:none and visibility:hidden pseudos.
                content = parseCSSContentPropertyAsString(element, contentValue, !!pseudo);
            }
        }
    }
    if (pseudo && content !== undefined) {
        // SPEC DIFFERENCE.
        // Spec says "CSS textual content, without a space", but we account for display
        // to pass "name_file-label-inline-block-styles-manual.html"
        const display = style?.display || 'inline';
        if (display !== 'inline')
            content = ' ' + content + ' ';
    }
    if (cache)
        cache.set(element, content);
    return content;
}
function isOptionOrOptgroupWithLabel(element) {
    const tagName = elementSafeTagName(element);
    return (tagName === 'OPTION' || tagName === 'OPTGROUP') && element.hasAttribute('label');
}
function parseCSSContentPropertyAsString(element, content, isPseudo) {
    // Welcome to the mini CSS parser!
    // It aims to support the following syntax and any subset of it:
    // content: "one" attr(...) "two" "three" / "alt" attr(...) "more alt"
    // See https://developer.mozilla.org/en-US/docs/Web/CSS/content for more details.
    if (!content || content === 'none' || content === 'normal') {
        // Common fast path.
        return;
    }
    try {
        let tokens = css.tokenize(content).filter(token => !(token instanceof css.WhitespaceToken));
        const delimIndex = tokens.findIndex(token => token instanceof css.DelimToken && token.value === '/');
        if (delimIndex !== -1) {
            // Use the alternative text part when exists.
            // content: ... / "alternative text"
            tokens = tokens.slice(delimIndex + 1);
        }
        else if (!isPseudo) {
            // For non-pseudo elements, the only valid content is a url() or various gradients.
            // Therefore, we follow Chrome and only consider the alternative text.
            // Firefox, on the other hand, calculates accessible name to be empty.
            return;
        }
        const accumulated = [];
        let index = 0;
        while (index < tokens.length) {
            if (tokens[index] instanceof css.StringToken) {
                // content: "some text"
                accumulated.push(tokens[index].value);
                index++;
            }
            else if (index + 2 < tokens.length && tokens[index] instanceof css.FunctionToken && tokens[index].value === 'attr' && tokens[index + 1] instanceof css.IdentToken && tokens[index + 2] instanceof css.CloseParenToken) {
                // content: attr(...)
                // Firefox does not resolve attribute accessors in content, so we do it manually.
                const attrName = tokens[index + 1].value;
                accumulated.push(element.getAttribute(attrName) || '');
                index += 3;
            }
            else {
                // Failed to parse the content, so ignore it.
                return;
            }
        }
        return accumulated.join('');
    }
    catch {
    }
}
function getAriaLabelledByElements(element) {
    // Reflected element references are not available in older browsers, e.g. Chromium < 135.
    const refs = element.ariaLabelledByElements || getIdRefs(element, element.getAttribute('aria-labelledby'));
    // step 2b:
    // "if the current node has an aria-labelledby attribute that contains at least one valid IDREF"
    // Therefore, if none of the refs match an element, we consider aria-labelledby to be missing.
    return refs?.length ? [...refs] : null;
}
function allowsNameFromContent(role, targetDescendant) {
    // SPEC: https://w3c.github.io/aria/#namefromcontent
    //
    // Note: there is a spec proposal https://github.com/w3c/aria/issues/1821 that
    // is roughly aligned with what Chrome/Firefox do, and we follow that.
    //
    // See chromium implementation here:
    // https://source.chromium.org/chromium/chromium/src/+/main:third_party/blink/renderer/modules/accessibility/ax_object.cc;l=6338;drc=3decef66bc4c08b142a19db9628e9efe68973e64;bpv=0;bpt=1
    const alwaysAllowsNameFromContent = ['button', 'cell', 'checkbox', 'columnheader', 'gridcell', 'heading', 'link', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'radio', 'row', 'rowheader', 'switch', 'tab', 'tooltip', 'treeitem'].includes(role);
    const descendantAllowsNameFromContent = targetDescendant && ['', 'caption', 'code', 'contentinfo', 'definition', 'deletion', 'emphasis', 'insertion', 'list', 'listitem', 'mark', 'none', 'paragraph', 'presentation', 'region', 'row', 'rowgroup', 'section', 'strong', 'subscript', 'superscript', 'table', 'term', 'time'].includes(role);
    return alwaysAllowsNameFromContent || descendantAllowsNameFromContent;
}
function computeAccessibleNameComposite(element, includeHidden, collectElements) {
    // https://w3c.github.io/accname/#computation-steps
    // step 1.
    // https://w3c.github.io/aria/#namefromprohibited
    const elementProhibitsNaming = ['caption', 'code', 'definition', 'deletion', 'emphasis', 'generic', 'insertion', 'mark', 'paragraph', 'presentation', 'strong', 'subscript', 'suggestion', 'superscript', 'term', 'time'].includes(getAriaRole(element) || '');
    if (elementProhibitsNaming)
        return { ...emptyCompositeString(), derivedFromContent: false };
    // step 2.
    const outDerivedFromContent = { value: false };
    const result = getTextAlternativeInternal(element, {
        includeHidden,
        collectElements,
        outDerivedFromContent,
        visitedElements: new Set(),
        embeddedInTargetElement: 'self',
    });
    return { text: asFlatString(result.text), elements: result.elements, derivedFromContent: outDerivedFromContent.value };
}
function getElementAccessibleName(element, includeHidden) {
    const cache = (includeHidden ? cacheAccessibleNameHidden : cacheAccessibleName);
    let accessibleName = cache?.get(element);
    if (accessibleName === undefined) {
        accessibleName = computeAccessibleNameComposite(element, includeHidden, true /* collectElements */);
        cache?.set(element, accessibleName);
    }
    return accessibleName;
}
function getElementAccessibleNameText(element, includeHidden) {
    // Reuse the element-collecting composite if it happens to be cached, otherwise compute text only.
    const composite = (includeHidden ? cacheAccessibleNameHidden : cacheAccessibleName)?.get(element);
    if (composite !== undefined)
        return composite.text;
    const cache = (includeHidden ? cacheAccessibleNameTextHidden : cacheAccessibleNameText);
    let text = cache?.get(element);
    if (text === undefined) {
        text = computeAccessibleNameComposite(element, includeHidden, false /* collectElements */).text;
        cache?.set(element, text);
    }
    return text;
}
function getElementAccessibleDescription(element, includeHidden) {
    const cache = (includeHidden ? cacheAccessibleDescriptionHidden : cacheAccessibleDescription);
    let accessibleDescription = cache?.get(element);
    if (accessibleDescription === undefined) {
        // https://w3c.github.io/accname/#mapping_additional_nd_description
        // https://www.w3.org/TR/html-aam-1.0/#accdesc-computation
        accessibleDescription = { text: '', derivedFromContent: false };
        if (element.hasAttribute('aria-describedby')) {
            // precedence 1
            const describedBy = getIdRefs(element, element.getAttribute('aria-describedby'));
            accessibleDescription.text = asFlatString(describedBy.map(ref => getTextAlternativeInternal(ref, {
                includeHidden,
                visitedElements: new Set(),
                embeddedInDescribedBy: { element: ref, hidden: isElementHiddenForAria(ref) },
            }).text).join(' '));
            accessibleDescription.derivedFromContent = describedBy.some(ref => ref === element || element.contains(ref));
        }
        else if (element.hasAttribute('aria-description')) {
            // precedence 2
            accessibleDescription.text = asFlatString(element.getAttribute('aria-description') || '');
        }
        else {
            // TODO: handle precedence 3 - html-aam-specific cases like table>caption.
            // https://www.w3.org/TR/html-aam-1.0/#accdesc-computation
            // precedence 4
            accessibleDescription.text = asFlatString(element.getAttribute('title') || '');
        }
        cache?.set(element, accessibleDescription);
    }
    return accessibleDescription;
}
// Roles where `aria-invalid` is conceptually meaningful per WAI-ARIA 1.2.
// See https://www.w3.org/TR/wai-aria-1.2/#aria-invalid for the supported list.
const kAriaInvalidRoles = [
    'application',
    'checkbox',
    'columnheader',
    'combobox',
    'gridcell',
    'listbox',
    'radiogroup',
    'rowheader',
    'searchbox',
    'slider',
    'spinbutton',
    'switch',
    'textbox',
    'tree',
];
function getAriaInvalid(element) {
    // https://www.w3.org/TR/wai-aria-1.2/#aria-invalid
    // This state is being deprecated as a global state in ARIA 1.2.
    // In future versions it will only be allowed on roles where it is specifically supported.
    const ariaInvalid = element.getAttribute('aria-invalid')?.toLowerCase();
    if (!ariaInvalid || ariaInvalid.trim() === '' || ariaInvalid === 'false')
        return 'false';
    if (ariaInvalid === 'true' || ariaInvalid === 'grammar' || ariaInvalid === 'spelling')
        return ariaInvalid;
    return 'true';
}
function getValidityInvalid(element) {
    if ('validity' in element) {
        const validity = element.validity;
        return validity?.valid === false;
    }
    return false;
}
function getElementAccessibleErrorMessage(element) {
    // SPEC: https://w3c.github.io/aria/#aria-errormessage
    //
    // TODO: support https://developer.mozilla.org/en-US/docs/Web/API/HTMLInputElement/validationMessage
    const cache = cacheAccessibleErrorMessage;
    let accessibleErrorMessage = cacheAccessibleErrorMessage?.get(element);
    if (accessibleErrorMessage === undefined) {
        accessibleErrorMessage = '';
        const isAriaInvalid = getAriaInvalid(element) !== 'false';
        const isValidityInvalid = getValidityInvalid(element);
        if (isAriaInvalid || isValidityInvalid) {
            const errorMessageId = element.getAttribute('aria-errormessage');
            const errorMessages = getIdRefs(element, errorMessageId);
            // Ideally, this should be a separate "embeddedInErrorMessage", but it would follow the exact same rules.
            // Relevant vague spec: https://w3c.github.io/core-aam/#ariaErrorMessage.
            const parts = errorMessages.map(errorMessage => asFlatString(getTextAlternativeInternal(errorMessage, {
                visitedElements: new Set(),
                embeddedInDescribedBy: { element: errorMessage, hidden: isElementHiddenForAria(errorMessage) },
            }).text));
            accessibleErrorMessage = parts.join(' ').trim();
        }
        cache?.set(element, accessibleErrorMessage);
    }
    return accessibleErrorMessage;
}
function insideTargetElement(options) {
    return options.embeddedInTargetElement === 'self' || options.embeddedInTargetElement === 'descendant';
}
function getTextAlternativeInternal(element, options) {
    if (options.visitedElements.has(element))
        return emptyCompositeString();
    const childOptions = {
        ...options,
        embeddedInTargetElement: options.embeddedInTargetElement === 'self' ? 'descendant' : options.embeddedInTargetElement,
    };
    // step 2a. Hidden Not Referenced: If the current node is hidden and is:
    // Not part of an aria-labelledby or aria-describedby traversal, where the node directly referenced by that relation was hidden.
    // Nor part of a native host language text alternative element (e.g. label in HTML) or attribute traversal, where the root of that traversal was hidden.
    if (!options.includeHidden) {
        if (isElementIgnoredForAria(element) ||
            (!isEmbeddedInHiddenReferenceTraversal(options) && isElementHiddenForAria(element))) {
            options.visitedElements.add(element);
            return emptyCompositeString();
        }
    }
    const labelledBy = getAriaLabelledByElements(element);
    // step 2b. LabelledBy:
    // Otherwise, if the current node has an aria-labelledby attribute that contains
    // at least one valid IDREF, and the current node is not already part of an ongoing
    // aria-labelledby or aria-describedby traversal, process its IDREFs in the order they occur...
    if (!options.embeddedInLabelledBy) {
        const accessibleName = joinCompositeString((labelledBy || []).map(ref => getTextAlternativeInternal(ref, {
            ...options,
            embeddedInLabelledBy: { element: ref, hidden: isElementHiddenForAria(ref) },
            embeddedInDescribedBy: undefined,
            embeddedInTargetElement: undefined,
            embeddedInLabel: undefined,
            embeddedInNativeTextAlternative: undefined,
        })), ' ', options.collectElements);
        if (accessibleName.text) {
            if (options.outDerivedFromContent && insideTargetElement(options) && (labelledBy || []).some(ref => ref === element || element.contains(ref)))
                options.outDerivedFromContent.value = true;
            return accessibleName;
        }
    }
    const role = getAriaRole(element) || '';
    const tagName = elementSafeTagName(element);
    // step 2c:
    //   if the current node is a control embedded within the label (e.g. any element directly referenced by aria-labelledby) for another widget...
    //
    // also step 2d "skip to rule Embedded Control" section:
    //   If traversal of the current node is due to recursion and the current node is an embedded control...
    // Note this is not strictly by the spec, because spec only applies this logic when "aria-label" is present.
    // However, browsers and and wpt test name_heading-combobox-focusable-alternative-manual.html follow this behavior,
    // and there is an issue filed for this: https://github.com/w3c/accname/issues/64
    if (!!options.embeddedInLabel || !!options.embeddedInLabelledBy || options.embeddedInTargetElement === 'descendant') {
        const isOwnLabel = [...element.labels || []].includes(element);
        const isOwnLabelledBy = (labelledBy || []).includes(element);
        // (Aere, 2026-12-23) A password, card or code field inside another thing's label: what it holds is not part of the name.
        if ((tagName === 'INPUT' || tagName === 'TEXTAREA' || role === 'textbox' || element.hasAttribute('contenteditable')) && isSecretField(element)) {
            options.visitedElements.add(element);
            return emptyCompositeString();
        }
        if (!isOwnLabel && !isOwnLabelledBy) {
            // Searchbox is a subclass of textbox, so it is handled the same way.
            if (role === 'textbox' || role === 'searchbox') {
                options.visitedElements.add(element);
                if (tagName === 'INPUT' || tagName === 'TEXTAREA')
                    return compositeString(element.value, element, options.collectElements);
                return compositeString(element.textContent, element, options.collectElements);
            }
            if (['combobox', 'listbox'].includes(role)) {
                options.visitedElements.add(element);
                let selectedOptions;
                if (tagName === 'SELECT') {
                    selectedOptions = [...element.selectedOptions];
                    if (!selectedOptions.length && element.options.length)
                        selectedOptions.push(element.options[0]);
                }
                else {
                    const listbox = role === 'combobox' ? queryInAriaOwned(element, '*').find(e => getAriaRole(e) === 'listbox') : element;
                    selectedOptions = listbox ? queryInAriaOwned(listbox, '[aria-selected="true" i]').filter(e => getAriaRole(e) === 'option') : [];
                }
                if (!selectedOptions.length && tagName === 'INPUT') {
                    // SPEC DIFFERENCE:
                    // This fallback is not explicitly mentioned in the spec, but all browsers and
                    // wpt test name_heading-combobox-focusable-alternative-manual.html do this.
                    return compositeString(element.value, element, options.collectElements);
                }
                return joinCompositeString(selectedOptions.map(option => getTextAlternativeInternal(option, childOptions)), ' ', options.collectElements);
            }
            if (['progressbar', 'scrollbar', 'slider', 'spinbutton', 'meter'].includes(role)) {
                options.visitedElements.add(element);
                if (element.hasAttribute('aria-valuetext'))
                    return compositeString(element.getAttribute('aria-valuetext'), element, options.collectElements);
                if (element.hasAttribute('aria-valuenow'))
                    return compositeString(element.getAttribute('aria-valuenow'), element, options.collectElements);
                return compositeString(element.getAttribute('value'), element, options.collectElements);
            }
            if (['menu'].includes(role)) {
                // https://github.com/w3c/accname/issues/67#issuecomment-553196887
                options.visitedElements.add(element);
                return emptyCompositeString();
            }
        }
    }
    // step 2d.
    const ariaLabel = element.getAttribute('aria-label') || '';
    if (trimFlatString(ariaLabel)) {
        options.visitedElements.add(element);
        return compositeString(ariaLabel, element, options.collectElements);
    }
    // step 2e.
    if (!['presentation', 'none'].includes(role)) {
        if (!labelledBy && tagName.includes('-')) {
            const labels = getAssociatedLabels(element);
            if (labels.length) {
                options.visitedElements.add(element);
                return getAccessibleNameFromAssociatedLabels(labels, options);
            }
        }
        // https://w3c.github.io/html-aam/#input-type-button-input-type-submit-and-input-type-reset-accessible-name-computation
        //
        // SPEC DIFFERENCE.
        // Spec says to ignore this when aria-labelledby is defined.
        // WebKit follows the spec, while Chromium and Firefox do not.
        // We align with Chromium and Firefox here.
        if (tagName === 'INPUT' && ['button', 'submit', 'reset'].includes(element.type)) {
            options.visitedElements.add(element);
            const value = element.value || '';
            if (trimFlatString(value))
                return compositeString(value, element, options.collectElements);
            if (element.type === 'submit')
                return compositeString('Submit', element, options.collectElements);
            if (element.type === 'reset')
                return compositeString('Reset', element, options.collectElements);
            const title = element.getAttribute('title') || '';
            return compositeString(title, element, options.collectElements);
        }
        // SPEC DIFFERENCE.
        // There is no spec for this, but Chromium/WebKit do "Choose File" so we follow that.
        // All browsers respect labels, aria-labelledby and aria-label.
        // No browsers respect the title attribute, although w3c accname tests disagree. We follow browsers.
        if (tagName === 'INPUT' && element.type === 'file') {
            options.visitedElements.add(element);
            const labels = element.labels || [];
            if (labels.length && !options.embeddedInLabelledBy)
                return getAccessibleNameFromAssociatedLabels(labels, options);
            return compositeString('Choose File', element, options.collectElements);
        }
        // https://w3c.github.io/html-aam/#input-type-image-accessible-name-computation
        //
        // SPEC DIFFERENCE.
        // Spec says to ignore this when aria-labelledby is defined, but all browsers take it into account.
        if (tagName === 'INPUT' && element.type === 'image') {
            options.visitedElements.add(element);
            const labels = element.labels || [];
            if (labels.length && !options.embeddedInLabelledBy)
                return getAccessibleNameFromAssociatedLabels(labels, options);
            const alt = element.getAttribute('alt') || '';
            if (trimFlatString(alt))
                return compositeString(alt, element, options.collectElements);
            const title = element.getAttribute('title') || '';
            if (trimFlatString(title))
                return compositeString(title, element, options.collectElements);
            // SPEC DIFFERENCE.
            // Spec says return localized "Submit Query", but browsers and axe-core insist on "Submit".
            return compositeString('Submit', element, options.collectElements);
        }
        // https://w3c.github.io/html-aam/#button-element-accessible-name-computation
        if (!labelledBy && tagName === 'BUTTON') {
            options.visitedElements.add(element);
            const labels = element.labels || [];
            if (labels.length)
                return getAccessibleNameFromAssociatedLabels(labels, options);
            // From here, fallthrough to step 2f.
        }
        // https://w3c.github.io/html-aam/#output-element-accessible-name-computation
        if (!labelledBy && tagName === 'OUTPUT') {
            options.visitedElements.add(element);
            const labels = element.labels || [];
            if (labels.length)
                return getAccessibleNameFromAssociatedLabels(labels, options);
            return compositeString(element.getAttribute('title') || '', element, options.collectElements);
        }
        // https://w3c.github.io/html-aam/#input-type-text-input-type-password-input-type-number-input-type-search-input-type-tel-input-type-email-input-type-url-and-textarea-element-accessible-name-computation
        // https://w3c.github.io/html-aam/#other-form-elements-accessible-name-computation
        // For "other form elements", we count select and any other input.
        //
        // Note: WebKit does not follow the spec and uses placeholder when aria-labelledby is present.
        if (!labelledBy && (tagName === 'TEXTAREA' || tagName === 'SELECT' || tagName === 'INPUT' || tagName === 'METER' || tagName === 'PROGRESS')) {
            options.visitedElements.add(element);
            const labels = element.labels || [];
            if (labels.length)
                return getAccessibleNameFromAssociatedLabels(labels, options);
            const usePlaceholder = (tagName === 'INPUT' && ['text', 'password', 'number', 'search', 'tel', 'email', 'url'].includes(element.type)) || tagName === 'TEXTAREA';
            const placeholder = element.getAttribute('placeholder') || '';
            const title = element.getAttribute('title') || '';
            if (!usePlaceholder || title)
                return compositeString(title, element, options.collectElements);
            return compositeString(placeholder, element, options.collectElements);
        }
        // https://w3c.github.io/html-aam/#fieldset-and-legend-elements
        if (!labelledBy && tagName === 'FIELDSET') {
            options.visitedElements.add(element);
            for (let child = element.firstElementChild; child; child = child.nextElementSibling) {
                if (elementSafeTagName(child) === 'LEGEND') {
                    return getTextAlternativeInternal(child, {
                        ...childOptions,
                        embeddedInNativeTextAlternative: { element: child, hidden: isElementHiddenForAria(child) },
                    });
                }
            }
            const title = element.getAttribute('title') || '';
            return compositeString(title, element, options.collectElements);
        }
        // https://w3c.github.io/html-aam/#figure-and-figcaption-elements
        if (!labelledBy && tagName === 'FIGURE') {
            options.visitedElements.add(element);
            for (let child = element.firstElementChild; child; child = child.nextElementSibling) {
                if (elementSafeTagName(child) === 'FIGCAPTION') {
                    return getTextAlternativeInternal(child, {
                        ...childOptions,
                        embeddedInNativeTextAlternative: { element: child, hidden: isElementHiddenForAria(child) },
                    });
                }
            }
            const title = element.getAttribute('title') || '';
            return compositeString(title, element, options.collectElements);
        }
        // https://w3c.github.io/html-aam/#img-element
        //
        // SPEC DIFFERENCE.
        // Spec says to ignore this when aria-labelledby is defined, but all browsers take it into account.
        if (tagName === 'IMG') {
            options.visitedElements.add(element);
            const alt = element.getAttribute('alt') || '';
            if (trimFlatString(alt))
                return compositeString(alt, element, options.collectElements);
            const title = element.getAttribute('title') || '';
            return compositeString(title, element, options.collectElements);
        }
        // https://w3c.github.io/html-aam/#att-label
        if (tagName === 'OPTION' || tagName === 'OPTGROUP') {
            const label = element.getAttribute('label') || '';
            if (trimFlatString(label)) {
                options.visitedElements.add(element);
                return compositeString(label, element, options.collectElements);
            }
        }
        // https://w3c.github.io/html-aam/#table-element
        if (tagName === 'TABLE') {
            options.visitedElements.add(element);
            for (let child = element.firstElementChild; child; child = child.nextElementSibling) {
                if (elementSafeTagName(child) === 'CAPTION') {
                    return getTextAlternativeInternal(child, {
                        ...childOptions,
                        embeddedInNativeTextAlternative: { element: child, hidden: isElementHiddenForAria(child) },
                    });
                }
            }
            // SPEC DIFFERENCE.
            // Spec does not say a word about <table summary="...">, but all browsers actually support it.
            const summary = element.getAttribute('summary') || '';
            if (summary)
                return compositeString(summary, element, options.collectElements);
            // SPEC DIFFERENCE.
            // Spec says "if the table element has a title attribute, then use that attribute".
            // We ignore title to pass "name_from_content-manual.html".
        }
        // https://w3c.github.io/html-aam/#area-element
        if (tagName === 'AREA') {
            options.visitedElements.add(element);
            const alt = element.getAttribute('alt') || '';
            if (trimFlatString(alt))
                return compositeString(alt, element, options.collectElements);
            const title = element.getAttribute('title') || '';
            return compositeString(title, element, options.collectElements);
        }
        // https://www.w3.org/TR/svg-aam-1.0/#mapping_additional_nd
        if (tagName === 'SVG' || element.ownerSVGElement) {
            options.visitedElements.add(element);
            for (let child = element.firstElementChild; child; child = child.nextElementSibling) {
                if (elementSafeTagName(child) === 'TITLE' && child.ownerSVGElement) {
                    return getTextAlternativeInternal(child, {
                        ...childOptions,
                        embeddedInLabelledBy: { element: child, hidden: isElementHiddenForAria(child) },
                    });
                }
            }
        }
        if (element.ownerSVGElement && tagName === 'A') {
            const title = element.getAttribute('xlink:title') || '';
            if (trimFlatString(title)) {
                options.visitedElements.add(element);
                return compositeString(title, element, options.collectElements);
            }
        }
    }
    // See https://w3c.github.io/html-aam/#summary-element-accessible-name-computation for "summary"-specific check.
    const shouldNameFromContentForSummary = tagName === 'SUMMARY' && !['presentation', 'none'].includes(role);
    // step 2f + step 2h.
    if (allowsNameFromContent(role, options.embeddedInTargetElement === 'descendant') ||
        shouldNameFromContentForSummary ||
        !!options.embeddedInLabelledBy || !!options.embeddedInDescribedBy ||
        !!options.embeddedInLabel || !!options.embeddedInNativeTextAlternative) {
        options.visitedElements.add(element);
        const accessibleName = innerAccumulatedElementText(element, childOptions);
        // Spec says "Return the accumulated text if it is not the empty string". However, that is not really
        // compatible with the real browser behavior and wpt tests, where an element with empty contents will fallback to the title.
        // So we follow the spec everywhere except for the target element itself. This can probably be improved.
        const maybeTrimmedAccessibleName = options.embeddedInTargetElement === 'self' ? trimFlatString(accessibleName.text) : accessibleName.text;
        if (maybeTrimmedAccessibleName) {
            if (options.outDerivedFromContent && insideTargetElement(options) && trimFlatString(accessibleName.text))
                options.outDerivedFromContent.value = true;
            // This element owns the accumulated content - record it alongside the descendants it was computed from.
            // Whitespace alone is not content, e.g. the spacing around an inline-block icon.
            if (trimFlatString(accessibleName.text))
                accessibleName.elements?.add(element);
            return accessibleName;
        }
    }
    // step 2i.
    if (!['presentation', 'none'].includes(role) || tagName === 'IFRAME' || tagName === 'FRAME') {
        options.visitedElements.add(element);
        const title = element.getAttribute('title') || '';
        if (trimFlatString(title))
            return compositeString(title, element, options.collectElements);
    }
    options.visitedElements.add(element);
    return emptyCompositeString();
}
function isEmbeddedInHiddenReferenceTraversal(options) {
    return !!options.embeddedInLabelledBy?.hidden ||
        !!options.embeddedInDescribedBy?.hidden ||
        !!options.embeddedInNativeTextAlternative?.hidden ||
        !!options.embeddedInLabel?.hidden;
}
function innerAccumulatedElementText(element, options) {
    const tokens = [];
    // Similarly to step 2a, text nodes that are not rendered are skipped unless explicitly referenced.
    const skipNotRenderedText = !options.includeHidden && !isEmbeddedInHiddenReferenceTraversal(options);
    const elements = options.collectElements ? new Set() : undefined;
    const visit = (node, skipSlotted) => {
        if (skipSlotted && node.assignedSlot)
            return;
        if (D.nodeType(node) === 1 /* Node.ELEMENT_NODE */) {
            const display = getElementComputedStyle(node)?.display || 'inline';
            const childComposite = getTextAlternativeInternal(node, options);
            let token = childComposite.text;
            for (const contributor of childComposite.elements || [])
                elements?.add(contributor);
            // SPEC DIFFERENCE.
            // Spec says "append the result to the accumulated text", assuming "with space".
            // However, multiple tests insist that inline elements do not add a space.
            // Additionally, <br> insists on a space anyway, see "name_file-label-inline-block-elements-manual.html"
            if (display !== 'inline' || node.nodeName === 'BR')
                token = ' ' + token + ' ';
            tokens.push(token);
        }
        else if (D.nodeType(node) === 3 /* Node.TEXT_NODE */) {
            if (skipNotRenderedText && isTextNodeNotRendered(node))
                return;
            // step 2g.
            tokens.push(node.textContent || '');
        }
    };
    tokens.push(getCSSContent(element, '::before') || '');
    const content = getCSSContent(element);
    if (content !== undefined) {
        // `content` CSS property replaces everything inside the element.
        // I was not able to find any spec or description on how this interacts with accname,
        // so this is a guess based on what browsers do.
        tokens.push(content);
    }
    else {
        // step 2h.
        const assignedNodes = element.nodeName === 'SLOT' ? element.assignedNodes() : [];
        if (assignedNodes.length) {
            for (const child of assignedNodes)
                visit(child, false);
        }
        else {
            for (let child = D.firstChild(element); child; child = D.nextSibling(child))
                visit(child, true);
            if (element.shadowRoot) {
                for (let child = D.firstChild(element.shadowRoot); child; child = D.nextSibling(child))
                    visit(child, true);
            }
            for (const owned of getIdRefs(element, element.getAttribute('aria-owns')))
                visit(owned, true);
        }
    }
    tokens.push(getCSSContent(element, '::after') || '');
    return { text: tokens.join(''), elements };
}
const kAriaSelectedRoles = ['gridcell', 'option', 'row', 'tab', 'rowheader', 'columnheader', 'treeitem'];
function getAriaSelected(element) {
    // https://www.w3.org/TR/wai-aria-1.2/#aria-selected
    // https://www.w3.org/TR/html-aam-1.0/#html-attribute-state-and-property-mappings
    if (elementSafeTagName(element) === 'OPTION')
        return element.selected;
    if (kAriaSelectedRoles.includes(getAriaRole(element) || ''))
        return getAriaBoolean(element.getAttribute('aria-selected')) === true;
    return false;
}
const kAriaCheckedRoles = ['checkbox', 'menuitemcheckbox', 'option', 'radio', 'switch', 'menuitemradio', 'treeitem'];
function getAriaChecked(element) {
    const result = getChecked(element, true);
    return result === 'error' ? false : result;
}
function getCheckedAllowMixed(element) {
    return getChecked(element, true);
}
function getCheckedWithoutMixed(element) {
    const result = getChecked(element, false);
    return result;
}
function getChecked(element, allowMixed) {
    const tagName = elementSafeTagName(element);
    // https://www.w3.org/TR/wai-aria-1.2/#aria-checked
    // https://www.w3.org/TR/html-aam-1.0/#html-attribute-state-and-property-mappings
    if (allowMixed && tagName === 'INPUT' && element.indeterminate)
        return 'mixed';
    if (tagName === 'INPUT' && ['checkbox', 'radio'].includes(element.type))
        return element.checked;
    if (kAriaCheckedRoles.includes(getAriaRole(element) || '')) {
        const checked = element.getAttribute('aria-checked')?.toLowerCase();
        if (checked === 'true')
            return true;
        if (allowMixed && checked === 'mixed')
            return 'mixed';
        return false;
    }
    return 'error';
}
// https://w3c.github.io/aria/#aria-readonly
const kAriaReadonlyRoles = ['checkbox', 'combobox', 'grid', 'gridcell', 'listbox', 'radiogroup', 'slider', 'spinbutton', 'textbox', 'columnheader', 'rowheader', 'searchbox', 'switch', 'treegrid'];
function getReadonly(element) {
    const tagName = elementSafeTagName(element);
    // https://www.w3.org/TR/wai-aria-1.2/#aria-checked
    // https://www.w3.org/TR/html-aam-1.0/#html-attribute-state-and-property-mappings
    if (['INPUT', 'TEXTAREA', 'SELECT'].includes(tagName))
        return element.hasAttribute('readonly');
    if (kAriaReadonlyRoles.includes(getAriaRole(element) || ''))
        return getAriaBoolean(element.getAttribute('aria-readonly')) === true;
    if (element.isContentEditable)
        return false;
    return 'error';
}
const kAriaRequiredRoles = ['checkbox', 'combobox', 'gridcell', 'listbox', 'radiogroup', 'spinbutton', 'textbox', 'tree', 'columnheader', 'rowheader', 'searchbox', 'switch', 'treegrid'];
function getAriaRequired(element) {
    // https://www.w3.org/TR/wai-aria-1.2/#aria-required
    if (['INPUT', 'TEXTAREA', 'SELECT'].includes(elementSafeTagName(element)) && element.hasAttribute('required'))
        return true;
    if (kAriaRequiredRoles.includes(getAriaRole(element) || ''))
        return getAriaBoolean(element.getAttribute('aria-required')) === true;
    return false;
}
const kAriaPressedRoles = ['button'];
function getAriaPressed(element) {
    // https://www.w3.org/TR/wai-aria-1.2/#aria-pressed
    if (kAriaPressedRoles.includes(getAriaRole(element) || '')) {
        const pressed = element.getAttribute('aria-pressed')?.toLowerCase();
        if (pressed === 'true')
            return true;
        if (pressed === 'mixed')
            return 'mixed';
    }
    return false;
}
const kAriaExpandedRoles = ['application', 'button', 'checkbox', 'combobox', 'gridcell', 'link', 'listbox', 'menuitem', 'row', 'rowheader', 'tab', 'treeitem', 'columnheader', 'menuitemcheckbox', 'menuitemradio', 'rowheader', 'switch'];
function getAriaExpanded(element) {
    // https://www.w3.org/TR/wai-aria-1.2/#aria-expanded
    // https://www.w3.org/TR/html-aam-1.0/#html-attribute-state-and-property-mappings
    if (elementSafeTagName(element) === 'DETAILS')
        return element.open;
    if (kAriaExpandedRoles.includes(getAriaRole(element) || ''))
        return getAriaBoolean(element.getAttribute('aria-expanded'));
    return undefined;
}
const kAriaLevelRoles = ['heading', 'listitem', 'row', 'treeitem'];
function getAriaLevel(element) {
    // https://www.w3.org/TR/wai-aria-1.2/#aria-level
    // https://www.w3.org/TR/html-aam-1.0/#html-attribute-state-and-property-mappings
    const native = { 'H1': 1, 'H2': 2, 'H3': 3, 'H4': 4, 'H5': 5, 'H6': 6 }[elementSafeTagName(element)];
    if (native)
        return native;
    if (kAriaLevelRoles.includes(getAriaRole(element) || '')) {
        const attr = element.getAttribute('aria-level');
        const value = attr === null ? Number.NaN : Number(attr);
        if (Number.isInteger(value) && value >= 1)
            return value;
    }
    return 0;
}
const kAriaDisabledRoles = ['application', 'button', 'composite', 'gridcell', 'group', 'input', 'link', 'menuitem', 'scrollbar', 'separator', 'tab', 'checkbox', 'columnheader', 'combobox', 'grid', 'listbox', 'menu', 'menubar', 'menuitemcheckbox', 'menuitemradio', 'option', 'radio', 'radiogroup', 'row', 'rowheader', 'searchbox', 'select', 'slider', 'spinbutton', 'switch', 'tablist', 'textbox', 'toolbar', 'tree', 'treegrid', 'treeitem'];
function getAriaDisabled(element) {
    // https://www.w3.org/TR/wai-aria-1.2/#aria-disabled
    // Note that aria-disabled applies to all descendants, so we look up the hierarchy.
    return isNativelyDisabled(element) || hasExplicitAriaDisabled(element);
}
function isNativelyDisabled(element) {
    // https://www.w3.org/TR/html-aam-1.0/#html-attribute-state-and-property-mappings
    const isNativeFormControl = ['BUTTON', 'INPUT', 'SELECT', 'TEXTAREA', 'OPTION', 'OPTGROUP'].includes(elementSafeTagName(element));
    return isNativeFormControl && (element.hasAttribute('disabled') || belongsToDisabledOptGroup(element) || belongsToDisabledFieldSet(element));
}
function belongsToDisabledOptGroup(element) {
    return elementSafeTagName(element) === 'OPTION' && !!element.closest('OPTGROUP[DISABLED]');
}
function belongsToDisabledFieldSet(element) {
    const fieldSetElement = element?.closest('FIELDSET[DISABLED]');
    if (!fieldSetElement)
        return false;
    const legendElement = fieldSetElement.querySelector(':scope > LEGEND');
    return !legendElement || !legendElement.contains(element);
}
function hasExplicitAriaDisabled(element) {
    if (!kAriaDisabledRoles.includes(getAriaRole(element) || ''))
        return false;
    return hasAriaDisabledInChain(element);
}
function hasAriaDisabledInChain(element) {
    let result = cacheAriaDisabled?.get(element);
    if (result === undefined) {
        const attribute = (element.getAttribute('aria-disabled') || '').toLowerCase();
        if (attribute === 'true') {
            result = true;
        }
        else if (attribute === 'false') {
            result = false;
        }
        else {
            // aria-disabled works across shadow boundaries.
            const parent = parentElementOrShadowHost(element);
            result = parent ? hasAriaDisabledInChain(parent) : false;
        }
        cacheAriaDisabled?.set(element, result);
    }
    return result;
}
function getAccessibleNameFromAssociatedLabels(labels, options) {
    return joinCompositeString([...labels].map(label => getTextAlternativeInternal(label, {
        ...options,
        embeddedInLabel: { element: label, hidden: isElementHiddenForAria(label) },
        embeddedInNativeTextAlternative: undefined,
        embeddedInLabelledBy: undefined,
        embeddedInDescribedBy: undefined,
        embeddedInTargetElement: undefined,
    })).filter(accessibleName => !!accessibleName.text), ' ', options.collectElements);
}
function receivesPointerEvents(element) {
    const cache = cachePointerEvents;
    let e = element;
    let result;
    const parents = [];
    for (; e; e = parentElementOrShadowHost(e)) {
        const cached = cache.get(e);
        if (cached !== undefined) {
            result = cached;
            break;
        }
        parents.push(e);
        const style = getElementComputedStyle(e);
        if (!style) {
            result = true;
            break;
        }
        const value = style.pointerEvents;
        if (value) {
            result = value !== 'none';
            break;
        }
    }
    if (result === undefined)
        result = true;
    for (const parent of parents)
        cache.set(parent, result);
    return result;
}
let cacheAccessibleName;
let cacheAccessibleNameHidden;
let cacheAccessibleNameText;
let cacheAccessibleNameTextHidden;
let cacheAccessibleDescription;
let cacheAccessibleDescriptionHidden;
let cacheAccessibleErrorMessage;
let cacheIsHidden;
let cachePseudoContent;
let cachePseudoContentBefore;
let cachePseudoContentAfter;
let cachePointerEvents;
let cacheAriaRole;
let cacheAriaDisabled;
let cachesCounter = 0;
function beginAriaCaches() {
    beginDOMCaches();
    ++cachesCounter;
    cacheAriaRole ?? (cacheAriaRole = new Map());
    cacheAriaDisabled ?? (cacheAriaDisabled = new Map());
    cacheAccessibleName ?? (cacheAccessibleName = new Map());
    cacheAccessibleNameHidden ?? (cacheAccessibleNameHidden = new Map());
    cacheAccessibleNameText ?? (cacheAccessibleNameText = new Map());
    cacheAccessibleNameTextHidden ?? (cacheAccessibleNameTextHidden = new Map());
    cacheAccessibleDescription ?? (cacheAccessibleDescription = new Map());
    cacheAccessibleDescriptionHidden ?? (cacheAccessibleDescriptionHidden = new Map());
    cacheAccessibleErrorMessage ?? (cacheAccessibleErrorMessage = new Map());
    cacheIsHidden ?? (cacheIsHidden = new Map());
    cachePseudoContent ?? (cachePseudoContent = new Map());
    cachePseudoContentBefore ?? (cachePseudoContentBefore = new Map());
    cachePseudoContentAfter ?? (cachePseudoContentAfter = new Map());
    cachePointerEvents ?? (cachePointerEvents = new Map());
}
function endAriaCaches() {
    if (!--cachesCounter) {
        cacheAccessibleName = undefined;
        cacheAccessibleNameHidden = undefined;
        cacheAccessibleNameText = undefined;
        cacheAccessibleNameTextHidden = undefined;
        cacheAccessibleDescription = undefined;
        cacheAccessibleDescriptionHidden = undefined;
        cacheAccessibleErrorMessage = undefined;
        cacheIsHidden = undefined;
        cachePseudoContent = undefined;
        cachePseudoContentBefore = undefined;
        cachePseudoContentAfter = undefined;
        cachePointerEvents = undefined;
        cacheAriaRole = undefined;
        cacheAriaDisabled = undefined;
    }
    endDOMCaches();
}
const inputTypeToRole = {
    'button': 'button',
    'checkbox': 'checkbox',
    'image': 'button',
    'number': 'spinbutton',
    'radio': 'radio',
    'range': 'slider',
    'reset': 'button',
    'submit': 'button',
};
function emptyCompositeString() {
    return { text: '' };
}
function compositeString(text, element, collectElements) {
    const elements = text && collectElements ? new Set([element]) : undefined;
    return { text: text || '', elements };
}
function joinCompositeString(parts, separator, collectElements) {
    let elements;
    if (collectElements) {
        elements = new Set();
        for (const part of parts) {
            for (const element of part.elements || [])
                elements.add(element);
        }
    }
    return { text: parts.map(part => part.text).join(separator), elements };
}
"""#
}

/// (QA) Pristine access to `Document` members. A page can shadow `document.querySelectorAll`, `document.body` and the
/// like with named elements (`<form name="querySelectorAll">`, `<img name="body">`: DOM clobbering works in every
/// world), so the agent scripts read them from `Document.prototype` and never off the document instance.
nonisolated enum AgentDocAccess {
    static let js: String = #"""
const D = (() => {
  const proto = Document.prototype;
  const getter = (name) => { for (let o = proto; o; o = Object.getPrototypeOf(o)) { const d = Object.getOwnPropertyDescriptor(o, name); if (d) return d.get; } return null; };
  const method = (name) => { for (let o = proto; o; o = Object.getPrototypeOf(o)) { const d = Object.getOwnPropertyDescriptor(o, name); if (d) return d.value; } return null; };
  const body = getter('body'), documentElement = getter('documentElement'), activeElement = getter('activeElement'), scrollingElement = getter('scrollingElement');
  const qsa = method('querySelectorAll'), createRange = method('createRange'), elementFromPoint = method('elementFromPoint');
  const execCommand = method('execCommand'), hasFocus = method('hasFocus');
  const nodeGetter = (name) => { for (let o = Node.prototype; o; o = Object.getPrototypeOf(o)) { const d = Object.getOwnPropertyDescriptor(o, name); if (d) return d.get; } return null; };
  const firstChild = nodeGetter('firstChild'), nextSibling = nodeGetter('nextSibling'), childNodes = nodeGetter('childNodes');
  const nodeType = nodeGetter('nodeType');
  const getById = method('getElementById'), treeWalker = method('createTreeWalker');
  const baseURI = (() => { for (let o = Node.prototype; o; o = Object.getPrototypeOf(o)) { const d = Object.getOwnPropertyDescriptor(o, 'baseURI'); if (d) return d.get; } return null; })();
  return {
    body: (d) => body.call(d || document), documentElement: (d) => documentElement.call(d || document),
    activeElement: (d) => activeElement.call(d || document), scrollingElement: (d) => scrollingElement.call(d || document),
    qsa: (d, selector) => qsa.call(d || document, selector), createRange: (d) => createRange.call(d || document),
    elementFromPoint: (x, y) => elementFromPoint.call(document, x, y), execCommand: (...a) => execCommand.apply(document, a),
    nodeType: (n) => nodeType.call(n), firstChild: (n) => firstChild.call(n), nextSibling: (n) => nextSibling.call(n), childNodes: (n) => childNodes.call(n),
    hasFocus: () => hasFocus.call(document), getElementById: (d, id) => getById.call(d, id),
    createTreeWalker: (d, root, filter) => treeWalker.call(d, root, filter), baseURI: (d) => baseURI.call(d),
  };
})();
"""#
}
