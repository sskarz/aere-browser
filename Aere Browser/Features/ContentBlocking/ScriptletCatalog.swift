//
//  ScriptletCatalog.swift
//  Aere Browser
//
//  Vetted static scriptlet catalog for content blocking. Only the built-in static scriptlets below (the original 8,
//  plus the 2026-12-08 additions that real uBO / AdGuard lists lean on: abort-on-property-write, no-setInterval-if,
//  no-fetch-if, prevent-addEventListener, prevent-window-open and the YouTube ones json-prune-fetch-response /
//  json-prune-xhr-response, and the 2026-12-25 ones against "please allow ads" walls: remove-node-text and
//  trusted-replace-argument; every other name stays rejected and counted as `unsupported-scriptlet`) are ever
//  executed in `.page` world at `.atDocumentStart`; raw JS injection rules (`#%#` non-scriptlet) are rejected
//  and never run, and scriptlet arguments are serialized strictly via JSONSerialization.
//  The iPhone app uses this file too (docs/features/iphone-browser.md).
//

import Foundation
import PublicSuffixList
import WebKit

/// Where a scriptlet or extended-CSS rule applies, and whether it is an exception (`#@#`-style) rule.
nonisolated protocol CosmeticRuleScope {
    var permittedDomains: [String] { get }
    var restrictedDomains: [String] { get }
    var pathRegex: String? { get }
    var isException: Bool { get }
}

nonisolated struct ScriptletRule: CosmeticRuleScope, Sendable, Equatable, Hashable, Codable {
    let name: String
    let args: [String]
    let isException: Bool
    let permittedDomains: [String]
    let restrictedDomains: [String]
    let pathRegex: String?
}

nonisolated enum ScriptletCatalog {
    static let vettedNames: Set<String> = [
        "set-constant",
        "json-prune",
        "abort-on-property-read",
        "abort-current-inline-script",
        "no-setTimeout-if",
        "trusted-replace-fetch-response",
        "remove-attr",
        "remove-class",
        "abort-on-property-write",
        "no-setInterval-if",
        "no-fetch-if",
        "prevent-addEventListener",
        "prevent-window-open",
        "json-prune-fetch-response",
        "json-prune-xhr-response",
        "remove-node-text",
        "trusted-replace-argument",
        "aere-youtube-no-wait",
    ]

    /// Aere's own, beside those of the lists. YouTube's server tells the player to wait for as long as the ad would have been (4 to
    /// 24 s on 2026-12-25, a black picture), unless the page asks for the video the way uBlock Origin's list has the computer's page
    /// ask (`"params":"eAFgAQ"`): then it plans no ad. The list has nothing for the phone's page.
    static let own = [ScriptletRule(name: "aere-youtube-no-wait", args: [], isException: false, permittedDomains: ["m.youtube.com"], restrictedDomains: [], pathRegex: nil)]

    /// Lower-cased name → vetted name: every vetted name itself, plus the short and older names lists use for it.
    private static let aliases: [String: String] = Dictionary(uniqueKeysWithValues: vettedNames.map { ($0.lowercased(), $0) })
        .merging([
            "set": "set-constant",
            "aopr": "abort-on-property-read",
            "acis": "abort-current-inline-script",
            "nostif": "no-setTimeout-if",
            "settimeout-defuser": "no-setTimeout-if",
            "replace-fetch-response": "trusted-replace-fetch-response",
            "ra": "remove-attr",
            "rc": "remove-class",
            "aopw": "abort-on-property-write",
            "nosiif": "no-setInterval-if",
            "setinterval-defuser": "no-setInterval-if",
            "aeld": "prevent-addEventListener",
            "addeventlistener-defuser": "prevent-addEventListener",
            "nowoif": "prevent-window-open",
            "no-window-open-if": "prevent-window-open",
            "window.open-defuser": "prevent-window-open",
            "rmnt": "remove-node-text",
            // uBO's `abort-current-script` (acs) also aborts external scripts; Aere maps it to the inline-only version,
            // which aborts less, never more.
            "abort-current-script": "abort-current-inline-script",
            "acs": "abort-current-inline-script",
        ]) { vetted, _ in vetted }

    /// (Security audit 2026-12-12) Scriptlets that rewrite what a site's own code receives. uBO and AdGuard run them
    /// only from lists they trust; here only from the built-in lists, never from a list the user subscribed to by
    /// address (a hostile or hijacked custom list could otherwise rewrite, say, a bank's API answers on any site).
    static let trustedOnlyNames: Set<String> = ["trusted-replace-fetch-response", "trusted-replace-argument", "aere-youtube-no-wait"]

    /// `set-constant` values a custom list may use: the keywords the runtime knows and small numbers (uBO's and
    /// AdGuard's rule for their non-trusted `set-constant`). Any other text would be assigned as a string, so a list
    /// could point a page setting (a script or API address) at a server of its choosing.
    static let untrustedConstantValues: Set<String> = [
        "undefined", "false", "true", "null", "NaN", "emptyObj", "emptyArr", "emptyStr", "noopFunc", "trueFunc",
        "falseFunc", "throwFunc", "noopPromiseResolve", "noopPromiseReject", "", "''", "\"\"", "yes", "no",
    ]

    /// Whether a list that isn't one of the built-in ones may run `rule`. Exceptions only switch scriptlets off.
    static func isAllowedFromUntrustedList(_ rule: ScriptletRule) -> Bool {
        if rule.isException { return true }
        if trustedOnlyNames.contains(rule.name) { return false }
        guard rule.name == "set-constant", rule.args.count > 1 else { return true }
        let value = rule.args[1].trimmingCharacters(in: .whitespacesAndNewlines)
        if untrustedConstantValues.contains(value) { return true }
        let digits = value.hasPrefix("-") ? value.dropFirst() : Substring(value)
        guard !digits.isEmpty, digits.count <= 5, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(digits) else { return false }
        return number <= 32_767
    }

    static func canonicalName(for rawName: String) -> String? {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasPrefix("ubo-") || name.hasPrefix("abp-") { name.removeFirst(4) }
        if name.hasSuffix(".js") { name.removeLast(3) }
        return aliases[name]
    }

    /// False only when the rule has a path pattern that is valid and doesn't match the URL's path + query
    /// (a broken pattern leaves the rule applying, as it always did).
    static func pathMatches(_ pattern: String?, in url: URL) -> Bool {
        guard let pattern, let regex = FilterRegexCache.regex(pattern) else { return true }
        let pathAndQuery = url.path + (url.query.map { "?" + $0 } ?? "")
        return FilterRegexCache.matches(regex, pathAndQuery) ?? true
    }

    static func matchingRules(from rules: [ScriptletRule], for url: URL) -> [ScriptletRule] {
        let (candidates, exceptions) = applying(rules, to: url)
        return candidates.filter { rule in
            !exceptions.contains { exc in exc.name == rule.name && (exc.args.isEmpty || exc.args == rule.args) }
        }
    }

    /// The rules whose domains and path pattern apply on `url`, split into ordinary rules and exceptions (none
    /// without a host).
    static func applying<Rule: CosmeticRuleScope>(_ rules: [Rule], to url: URL) -> (rules: [Rule], exceptions: [Rule]) {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return ([], []) }
        var candidates: [Rule] = []
        var exceptions: [Rule] = []
        for rule in rules where matchesDomain(host: host, permitted: rule.permittedDomains, restricted: rule.restrictedDomains)
            && pathMatches(rule.pathRegex, in: url) {
            if rule.isException { exceptions.append(rule) } else { candidates.append(rule) }
        }
        return (candidates, exceptions)
    }

    /// Not on a restricted domain, and on a permitted one when the rule names any.
    static func matchesDomain(host: String, permitted: [String], restricted: [String]) -> Bool {
        !restricted.contains { singleDomainMatches(host: host, domain: $0) }
            && (permitted.isEmpty || permitted.contains { singleDomainMatches(host: host, domain: $0) })
    }

    private static func singleDomainMatches(host: String, domain: String) -> Bool {
        if domain.hasPrefix("/") && domain.hasSuffix("/") && domain.count > 2 {
            let pattern = String(domain.dropFirst().dropLast())
            guard let regex = FilterRegexCache.regex(pattern, options: [.caseInsensitive]) else {
                return false
            }
            return FilterRegexCache.matches(regex, host) ?? false
        }
        guard domain.hasSuffix(".*") else { return isHost(host, within: domain) }
        // "google.*": google.com, google.co.uk and what is below them.
        let name = domain.dropLast(2)
        guard !name.isEmpty, let suffix = PublicSuffixList.parsePublicSuffix(host)?.0 else { return false }
        return isHost(host, within: "\(name).\(suffix)")
    }

    /// `domain` itself or a name below it.
    private static func isHost(_ host: String, within domain: String) -> Bool {
        let host = host.utf8, domain = domain.utf8
        guard host.suffix(domain.count).elementsEqual(domain) else { return false }
        return host.count == domain.count || host.dropLast(domain.count).last == UInt8(ascii: ".")
    }

    @MainActor
    static func userScript(for rules: [ScriptletRule]) -> WKUserScript? {
        guard !rules.isEmpty else { return nil }
        let payload: [[Any]] = rules.compactMap { rule in
            guard vettedNames.contains(rule.name) else { return nil }
            return [rule.name, rule.args, rule.permittedDomains, rule.restrictedDomains]
        }
        guard !payload.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        let source = scriptSource(payloadJSON: json)
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }

    /// JavaScript `hostMatches(d)`: whether a rule's domain (plain, `name.*` or `/regex/`) covers `currentHost`.
    static let hostMatchesJS = """
          const hostMatches = (d) => {
            if (!d) return false;
            if (d.startsWith('/') && d.endsWith('/') && d.length > 2) {
              try { return new RegExp(d.slice(1, -1), 'i').test(currentHost); } catch (e) { return false; }
            }
            if (d.endsWith('.*')) {
              const prefix = d.slice(0, -1);
              return currentHost === prefix.slice(0, -1) || currentHost.startsWith(prefix) || currentHost.includes('.' + prefix);
            }
            return currentHost === d || currentHost.endsWith('.' + d);
          };
        """

    private static func scriptSource(payloadJSON: String) -> String {
        """
        (() => {
          'use strict';
          const entries = \(payloadJSON);
          const currentHost = (location.hostname || '').toLowerCase();
        \(hostMatchesJS)
          const matchesRule = (permitted, restricted) => {
            for (let i = 0; i < restricted.length; i++) {
              if (hostMatches(restricted[i])) return false;
            }
            if (!permitted || permitted.length === 0) return true;
            for (let i = 0; i < permitted.length; i++) {
              if (hostMatches(permitted[i])) return true;
            }
            return false;
          };
          // (Kept from before a rule or the page changes them.)
          const { apply } = Reflect, { includes: hasText } = String.prototype, { test: hasMatch } = RegExp.prototype;
          const toRegex = (pattern) => {
            if (!pattern || !pattern.startsWith('/')) return null;
            const last = pattern.lastIndexOf('/');
            if (last <= 0) return null;
            try { return new RegExp(pattern.slice(1, last), pattern.slice(last + 1)); } catch (e) { return null; }
          };
          const parseMatchExpr = (expr) => {
            if (!expr) return () => true;
            let negated = false;
            let s = expr;
            if (s.startsWith('!')) { negated = true; s = s.slice(1); }
            const re = toRegex(s);
            return (text) => {
              const hit = re ? apply(hasMatch, re, [text]) : apply(hasText, text, [s]);
              return negated ? !hit : hit;
            };
          };
          const rawSetTimeout = window.setTimeout.bind(window);
          const observeDOM = (fn) => {
            try { fn(); } catch (e) {}
            if (document.readyState === 'loading') {
              document.addEventListener('DOMContentLoaded', () => { try { fn(); } catch (e) {} }, { once: true });
            }
            const target = document.documentElement || document;
            if (target && typeof MutationObserver !== 'undefined') {
              let scheduled = false;
              const obsOpts = { childList: true, subtree: true, attributes: true };
              const obs = new MutationObserver(() => {
                if (scheduled) return;
                scheduled = true;
                rawSetTimeout(() => {
                  scheduled = false;
                  obs.disconnect();
                  try { fn(); } catch (e) {}
                  try { obs.observe(document.documentElement || document, obsOpts); } catch (e) {}
                }, 0);
              });
              obs.observe(target, obsOpts);
            }
          };

          const pairArg = (args, key) => {
            for (let i = 2; i < args.length - 1; i++) {
              if (args[i] === key) return String(args[i + 1] || '');
            }
            return '';
          };
          const makeRequestMatcher = (spec) => {
            const tokens = String(spec || '').trim().split(' ').filter(Boolean);
            if (tokens.length === 0) return () => true;
            return (url, method) => {
              for (const tok of tokens) {
                if (tok.startsWith('url:')) {
                  if (!parseMatchExpr(tok.slice(4))(url)) return false;
                } else if (tok.startsWith('method:')) {
                  if (String(method).toUpperCase() !== tok.slice(7).toUpperCase()) return false;
                } else if (!parseMatchExpr(tok)(url)) {
                  return false;
                }
              }
              return true;
            };
          };
          const hasPath = (obj, segs, i) => {
            if (obj === null || typeof obj !== 'object') return false;
            if (i >= segs.length) return true;
            const seg = segs[i];
            if (seg === '[]' || seg === '[-]' || seg === '*') {
              const vals = Array.isArray(obj) ? obj : Object.values(obj);
              return vals.some((v) => i === segs.length - 1 || hasPath(v, segs, i + 1));
            }
            if (!(seg in obj)) return false;
            return i === segs.length - 1 ? true : hasPath(obj[seg], segs, i + 1);
          };
          // `[-]`: the entries of a list that have what follows go as a whole.
          const dropEntries = (list, segs, i) => {
            if (!Array.isArray(list)) return false;
            const before = list.length;
            for (let k = before - 1; k >= 0; k--) { if (hasPath(list[k], segs, i)) list.splice(k, 1); }
            return list.length < before;
          };
          const makePruner = (removeSpec, reqSpec) => {
            const split = (spec) => String(spec || '').trim().split(' ').filter(Boolean).map((p) => p.split('.'));
            const removePaths = split(removeSpec);
            const reqPaths = split(reqSpec);
            const del = (obj, segs, i) => {
              if (obj === null || typeof obj !== 'object' || i >= segs.length) return false;
              const seg = segs[i];
              let changed = false;
              if (seg === '[-]') return dropEntries(obj, segs, i + 1);
              if (seg === '[]' || seg === '*') {
                const keys = Array.isArray(obj) ? obj.map((_, k) => k) : Object.keys(obj);
                for (const key of keys) {
                  if (i === segs.length - 1) { delete obj[key]; changed = true; }
                  else if (del(obj[key], segs, i + 1)) changed = true;
                }
                return changed;
              }
              if (!(seg in obj)) return false;
              if (i === segs.length - 1) { delete obj[seg]; return true; }
              return del(obj[seg], segs, i + 1);
            };
            return (val) => {
              if (val === null || typeof val !== 'object') return false;
              for (const req of reqPaths) { if (!hasPath(val, req, 0)) return false; }
              let changed = false;
              for (const rm of removePaths) { if (del(val, rm, 0)) changed = true; }
              return changed;
            };
          };
          const timerDefuser = (timerName, args) => {
            const needle = args.length > 0 ? String(args[0] || '') : '';
            const delaySpec = args.length > 1 ? String(args[1] || '').trim() : '';
            const needleMatch = needle ? parseMatchExpr(needle) : () => true;
            const delayNeg = delaySpec.startsWith('!');
            const delayVal = delaySpec ? Number(delayNeg ? delaySpec.slice(1) : delaySpec) : NaN;
            const orig = window[timerName];
            if (typeof orig !== 'function') return;
            window[timerName] = function(cb, delay) {
              const cbStr = typeof cb === 'function' ? Function.prototype.toString.call(cb) : String(cb ?? '');
              let delayHit = true;
              if (delaySpec && !Number.isNaN(delayVal)) {
                const d = Number(delay || 0);
                delayHit = delayNeg ? (d !== delayVal) : (d === delayVal);
              }
              if (delayHit && needleMatch(cbStr)) return 0;
              return orig.apply(this || window, arguments);
            };
          };

          const catalog = {
            'set-constant': (args) => {
              const propPath = String(args[0] || '');
              if (!propPath) return;
              const rawVal = args.length > 1 ? String(args[1]) : 'undefined';
              let val;
              switch (rawVal) {
                case 'undefined': val = undefined; break;
                case 'false': val = false; break;
                case 'true': val = true; break;
                case 'null': val = null; break;
                case 'NaN': val = NaN; break;
                case 'emptyObj': val = {}; break;
                case 'emptyArr': val = []; break;
                case 'emptyStr': val = ''; break;
                case 'noopFunc': val = function() {}; break;
                case 'trueFunc': val = function() { return true; }; break;
                case 'falseFunc': val = function() { return false; }; break;
                case 'throwFunc': val = function() { throw new Error('Aborted'); }; break;
                case 'noopPromiseResolve': val = function() { return Promise.resolve(); }; break;
                case 'noopPromiseReject': val = function() { return Promise.reject(); }; break;
                default: {
                  const trimmed = rawVal.trim();
                  if (/^-?\\d+(\\.\\d+)?$/.test(trimmed)) {
                    const num = Number(trimmed);
                    val = Number.isFinite(num) ? num : rawVal;
                  } else {
                    val = rawVal;
                  }
                }
              }
              const parts = propPath.split('.').filter(Boolean);
              if (parts.length === 0) return;
              const install = (obj, idx) => {
                if (!obj || (typeof obj !== 'object' && typeof obj !== 'function')) return;
                const key = parts[idx];
                if (idx === parts.length - 1) {
                  try {
                    Object.defineProperty(obj, key, {
                      get: () => val,
                      set: () => {},
                      configurable: true
                    });
                  } catch (e) {}
                  return;
                }
                if (obj[key] && (typeof obj[key] === 'object' || typeof obj[key] === 'function')) {
                  install(obj[key], idx + 1);
                  return;
                }
                let holder = obj[key];
                try {
                  Object.defineProperty(obj, key, {
                    get: () => holder,
                    set: (next) => {
                      holder = next;
                      if (next && (typeof next === 'object' || typeof next === 'function')) {
                        install(next, idx + 1);
                      }
                    },
                    configurable: true
                  });
                } catch (e) {}
              };
              install(window, 0);
            },

            'json-prune': (args) => {
              const removeSpec = String(args[0] || '').trim();
              if (!removeSpec) return;
              const removePaths = removeSpec.split(/\\s+/).filter(Boolean).map((p) => p.split('.'));
              const reqSpec = String(args[1] || '').trim();
              const reqPaths = reqSpec ? reqSpec.split(/\\s+/).filter(Boolean).map((p) => p.split('.')) : [];
              const stackSpec = String(args[2] || '').trim();
              const stackMatcher = stackSpec ? parseMatchExpr(stackSpec) : null;

              const deletePath = (obj, segs, i) => {
                if (obj === null || typeof obj !== 'object' || i >= segs.length) return;
                const seg = segs[i];
                if (seg === '[-]') { dropEntries(obj, segs, i + 1); return; }
                if (seg === '[]') {
                  if (Array.isArray(obj)) {
                    for (let k = 0; k < obj.length; k++) deletePath(obj[k], segs, i + 1);
                  }
                  return;
                }
                if (seg === '*') {
                  for (const key of Object.keys(obj)) {
                    if (i === segs.length - 1) { delete obj[key]; }
                    else { deletePath(obj[key], segs, i + 1); }
                  }
                  return;
                }
                if (!(seg in obj)) return;
                if (i === segs.length - 1) {
                  delete obj[seg];
                } else {
                  deletePath(obj[seg], segs, i + 1);
                }
              };

              const pruneObj = (val) => {
                if (val === null || typeof val !== 'object') return val;
                if (stackMatcher) {
                  const st = String((new Error()).stack || '');
                  if (!stackMatcher(st)) return val;
                }
                for (let i = 0; i < reqPaths.length; i++) {
                  if (!hasPath(val, reqPaths[i], 0)) return val;
                }
                for (let i = 0; i < removePaths.length; i++) {
                  deletePath(val, removePaths[i], 0);
                }
                return val;
              };

              const origParse = JSON.parse;
              JSON.parse = function() {
                const res = origParse.apply(this, arguments);
                return pruneObj(res);
              };
              if (typeof Response !== 'undefined' && Response.prototype && Response.prototype.json) {
                const origRespJson = Response.prototype.json;
                Response.prototype.json = function() {
                  return origRespJson.apply(this, arguments).then((res) => pruneObj(res));
                };
              }
            },

            'abort-on-property-read': (args) => {
              const propPath = String(args[0] || '');
              const parts = propPath.split('.').filter(Boolean);
              if (parts.length === 0) return;
              const abortErr = () => new ReferenceError('Aere: aborted read of ' + propPath);
              const install = (obj, idx) => {
                if (!obj || (typeof obj !== 'object' && typeof obj !== 'function')) return;
                const key = parts[idx];
                if (idx === parts.length - 1) {
                  try {
                    Object.defineProperty(obj, key, {
                      get: () => { throw abortErr(); },
                      set: () => {},
                      configurable: true
                    });
                  } catch (e) {}
                  return;
                }
                if (obj[key] && (typeof obj[key] === 'object' || typeof obj[key] === 'function')) {
                  install(obj[key], idx + 1);
                  return;
                }
                let holder = obj[key];
                try {
                  Object.defineProperty(obj, key, {
                    get: () => holder,
                    set: (next) => {
                      holder = next;
                      if (next && (typeof next === 'object' || typeof next === 'function')) {
                        install(next, idx + 1);
                      }
                    },
                    configurable: true
                  });
                } catch (e) {}
              };
              install(window, 0);
            },

            'abort-current-inline-script': (args) => {
              const apiPath = String(args[0] || '');
              const search = args.length > 1 ? String(args[1] || '') : '';
              const parts = apiPath.split('.').filter(Boolean);
              if (parts.length === 0) return;
              const searchMatch = parseMatchExpr(search);
              let owner = window;
              for (let i = 0; i < parts.length - 1; i++) {
                owner = owner && owner[parts[i]];
                if (!owner) return;
              }
              const key = parts[parts.length - 1];
              const shouldAbort = () => {
                const s = document.currentScript;
                if (!s || s.src) return false;
                if (!search) return true;
                return searchMatch(s.textContent || '');
              };
              const current = owner[key];
              if (typeof current === 'function') {
                try {
                  Object.defineProperty(owner, key, {
                    value: function() {
                      if (shouldAbort()) throw new ReferenceError('Aere: aborted inline script (' + apiPath + ')');
                      return Reflect.apply(current, this, arguments);
                    },
                    writable: true,
                    configurable: true
                  });
                } catch (e) {}
              } else {
                let stored = current;
                try {
                  Object.defineProperty(owner, key, {
                    get: () => {
                      if (shouldAbort()) throw new ReferenceError('Aere: aborted inline script (' + apiPath + ')');
                      return stored;
                    },
                    set: (v) => {
                      if (shouldAbort()) throw new ReferenceError('Aere: aborted inline script (' + apiPath + ')');
                      stored = v;
                    },
                    configurable: true
                  });
                } catch (e) {}
              }
            },

            'no-setTimeout-if': (args) => { timerDefuser('setTimeout', args); },

            'trusted-replace-fetch-response': (args) => {
              const pattern = String(args[0] || '');
              const replacement = args.length > 1 ? String(args[1] ?? '') : '';
              const propsToMatch = args.length > 2 ? String(args[2] || '').trim() : '';
              if (!pattern && !replacement) return;
              const patRegex = toRegex(pattern);
              const origFetch = window.fetch;
              const matchProps = (reqUrl, reqMethod) => {
                if (!propsToMatch) return true;
                const tokens = propsToMatch.split(/\\s+/).filter(Boolean);
                for (const tok of tokens) {
                  if (tok.startsWith('url:')) {
                    if (!parseMatchExpr(tok.slice(4))(reqUrl)) return false;
                  } else if (tok.startsWith('method:')) {
                    if (reqMethod !== tok.slice(7).toUpperCase()) return false;
                  } else {
                    if (!parseMatchExpr(tok)(reqUrl)) return false;
                  }
                }
                return true;
              };
              window.fetch = async function(input, init) {
                const resp = await origFetch.apply(this || window, arguments);
                const reqUrl = typeof input === 'string' ? input : ((input && input.url) || resp.url || '');
                const reqMethod = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                if (!matchProps(reqUrl, reqMethod)) return resp;
                const bodyText = await resp.text();
                let nextText;
                if (!pattern) {
                  nextText = replacement;
                } else if (patRegex) {
                  nextText = bodyText.replace(patRegex, replacement);
                } else {
                  nextText = bodyText.split(pattern).join(replacement);
                }
                return new Response(nextText, {
                  status: resp.status,
                  statusText: resp.statusText,
                  headers: resp.headers
                });
              };
            },

            'remove-attr': (args) => {
              const attrs = String(args[0] || '').split('|').map((s) => s.trim()).filter(Boolean);
              if (attrs.length === 0) return;
              const selector = args[1] && String(args[1]).trim() ? String(args[1]).trim() : null;
              observeDOM(() => {
                for (const attr of attrs) {
                  const sel = selector || ('[' + CSS.escape(attr) + ']');
                  const nodes = document.querySelectorAll(sel);
                  for (let i = 0; i < nodes.length; i++) {
                    if (nodes[i].hasAttribute(attr)) nodes[i].removeAttribute(attr);
                  }
                }
              });
            },

            'remove-class': (args) => {
              const classes = String(args[0] || '').split('|').map((s) => s.trim()).filter(Boolean);
              if (classes.length === 0) return;
              const selector = args[1] && String(args[1]).trim() ? String(args[1]).trim() : null;
              observeDOM(() => {
                for (const cls of classes) {
                  const sel = selector || ('.' + CSS.escape(cls));
                  const nodes = document.querySelectorAll(sel);
                  for (let i = 0; i < nodes.length; i++) {
                    if (nodes[i].classList.contains(cls)) nodes[i].classList.remove(cls);
                  }
                }
              });
            },

            'abort-on-property-write': (args) => {
              const propPath = String(args[0] || '');
              const parts = propPath.split('.').filter(Boolean);
              if (parts.length === 0) return;
              const abortErr = () => new ReferenceError('Aere: aborted write of ' + propPath);
              const install = (obj, idx) => {
                if (!obj || (typeof obj !== 'object' && typeof obj !== 'function')) return;
                const key = parts[idx];
                let holder = obj[key];
                if (idx === parts.length - 1) {
                  try {
                    Object.defineProperty(obj, key, {
                      get: () => holder,
                      set: () => { throw abortErr(); },
                      configurable: true
                    });
                  } catch (e) {}
                  return;
                }
                if (holder && (typeof holder === 'object' || typeof holder === 'function')) {
                  install(holder, idx + 1);
                  return;
                }
                try {
                  Object.defineProperty(obj, key, {
                    get: () => holder,
                    set: (next) => {
                      holder = next;
                      if (next && (typeof next === 'object' || typeof next === 'function')) {
                        install(next, idx + 1);
                      }
                    },
                    configurable: true
                  });
                } catch (e) {}
              };
              install(window, 0);
            },

            'no-setInterval-if': (args) => { timerDefuser('setInterval', args); },

            'no-fetch-if': (args) => {
              const match = makeRequestMatcher(args.length > 0 ? String(args[0] || '') : '');
              const origFetch = window.fetch;
              if (typeof origFetch !== 'function') return;
              window.fetch = function(input, init) {
                let url = '';
                let method = 'GET';
                try {
                  url = typeof input === 'string' ? input : String((input && input.url) || input || '');
                  method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                } catch (e) {}
                if (match(url, method)) return Promise.resolve(new Response('', { status: 200 }));
                return origFetch.apply(this || window, arguments);
              };
            },

            'prevent-addEventListener': (args) => {
              const typeSpec = String(args[0] || '');
              if (!typeSpec) return;
              const typeMatch = parseMatchExpr(typeSpec);
              const fnMatch = parseMatchExpr(String(args[1] || ''));
              const orig = EventTarget.prototype.addEventListener;
              EventTarget.prototype.addEventListener = function(type, listener) {
                try {
                  let fnText = '';
                  if (typeof listener === 'function') fnText = Function.prototype.toString.call(listener);
                  else if (listener && typeof listener.handleEvent === 'function') fnText = Function.prototype.toString.call(listener.handleEvent);
                  if (typeMatch(String(type)) && fnMatch(fnText)) return;
                } catch (e) {}
                return orig.apply(this, arguments);
              };
            },

            'prevent-window-open': (args) => {
              const needle = String(args[0] || '');
              const match = needle ? parseMatchExpr(needle) : () => true;
              const orig = window.open;
              if (typeof orig !== 'function') return;
              window.open = function(url) {
                if (match(String(url === undefined || url === null ? '' : url))) return null;
                return orig.apply(this || window, arguments);
              };
            },

            'json-prune-fetch-response': (args) => {
              const prune = makePruner(args[0], args[1]);
              const match = makeRequestMatcher(pairArg(args, 'propsToMatch'));
              const origFetch = window.fetch;
              if (typeof origFetch !== 'function') return;
              window.fetch = function(input, init) {
                const pending = origFetch.apply(this || window, arguments);
                let url = '';
                let method = 'GET';
                try {
                  url = typeof input === 'string' ? input : String((input && input.url) || input || '');
                  method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                } catch (e) {}
                if (!match(url, method)) return pending;
                return pending.then(async (resp) => {
                  try {
                    // Opaque, body-less and streamed / binary answers pass through untouched and unread.
                    if (resp.type === 'opaque' || resp.type === 'opaqueredirect' || !resp.body) return resp;
                    const ct = String(resp.headers.get('content-type') || '').toLowerCase();
                    if (['text/event-stream', 'image/', 'video/', 'audio/', 'application/octet-stream'].some((p) => ct.startsWith(p))) return resp;
                    const obj = JSON.parse(await resp.clone().text());
                    if (!prune(obj)) return resp;
                    const headers = new Headers(resp.headers);
                    headers.delete('content-length');
                    headers.delete('content-encoding');
                    const out = new Response(JSON.stringify(obj), { status: resp.status, statusText: resp.statusText, headers });
                    // A constructed Response has no url / redirected / type; pages (YouTube's player) read them.
                    try {
                      Object.defineProperties(out, {
                        url: { value: resp.url, configurable: true },
                        redirected: { value: resp.redirected, configurable: true },
                        type: { value: resp.type, configurable: true }
                      });
                    } catch (e) {}
                    return out;
                  } catch (e) {
                    return resp;
                  }
                });
              };
            },

            'json-prune-xhr-response': (args) => {
              if (typeof XMLHttpRequest === 'undefined') return;
              const prune = makePruner(args[0], args[1]);
              const match = makeRequestMatcher(pairArg(args, 'propsToMatch'));
              const proto = XMLHttpRequest.prototype;
              const textDesc = Object.getOwnPropertyDescriptor(proto, 'responseText');
              const respDesc = Object.getOwnPropertyDescriptor(proto, 'response');
              if (!textDesc || !textDesc.get || !respDesc || !respDesc.get) return;
              const meta = new WeakMap();
              const cache = new WeakMap();
              const origOpen = proto.open;
              proto.open = function(method, url) {
                try { meta.set(this, { method: String(method), url: String(url) }); cache.delete(this); } catch (e) {}
                return origOpen.apply(this, arguments);
              };
              const rewritten = (xhr) => {
                if (xhr.readyState !== 4) return null;
                const info = meta.get(xhr);
                if (!info || !match(info.url, info.method)) return null;
                if (cache.has(xhr)) return cache.get(xhr);
                let out = null;
                try {
                  if (xhr.responseType === 'json') {
                    const obj = respDesc.get.call(xhr);
                    if (obj && typeof obj === 'object' && prune(obj)) out = obj;
                  } else {
                    const obj = JSON.parse(textDesc.get.call(xhr));
                    if (prune(obj)) out = JSON.stringify(obj);
                  }
                } catch (e) {}
                cache.set(xhr, out);
                return out;
              };
              Object.defineProperty(proto, 'responseText', {
                configurable: true, enumerable: true,
                get: function() {
                  const out = this.responseType === 'json' ? null : rewritten(this);
                  return out === null ? textDesc.get.call(this) : out;
                }
              });
              Object.defineProperty(proto, 'response', {
                configurable: true, enumerable: true,
                get: function() {
                  const type = this.responseType;
                  if (type === '' || type === 'text' || type === 'json') {
                    const out = rewritten(this);
                    if (out !== null) return out;
                  }
                  return respDesc.get.call(this);
                }
              });
            },

            // Empties inline scripts (and other nodes) with a certain text before the page runs them; one that the page itself
            // writes has run by then. It only ever takes text away: scriptlets that put text into a page's scripts (uBO's
            // rpnt) would run code from a list.
            'remove-node-text': (args) => {
              const name = String(args[0] || '').trim().toLowerCase();
              const pattern = String(args[1] || '');
              if (!name || !pattern) return;
              const isHit = parseMatchExpr(pattern);
              const includes = pairArg(args, 'includes'), excludes = pairArg(args, 'excludes'), condition = pairArg(args, 'condition');
              const hasMore = [includes, condition].filter(Boolean).map(parseMatchExpr);
              const isLeftOut = excludes ? parseMatchExpr(excludes) : () => false;
              // A long script comes in pieces: what was taken away so far counts too, and is put back if the rest says so.
              const taken = new WeakMap();
              const check = (node) => {
                if (!node || String(node.nodeName).toLowerCase() !== name) return;
                const before = taken.get(node) || '', now = node.textContent || '';
                if (!now) return;
                const text = before + now;
                if (text.length > 2000000 || !isHit(text) || isLeftOut(text) || !hasMore.every((m) => m(text))) {
                  if (!before) return;
                  taken.delete(node);
                  if (node.nodeType === Node.TEXT_NODE) node.data = text;
                  else node.insertBefore(document.createTextNode(before), node.firstChild);
                  return;
                }
                taken.set(node, text);
                if (node.nodeType === Node.TEXT_NODE) { node.data = ''; return; }
                while (node.firstChild) node.removeChild(node.firstChild);
              };
              const checkBelow = (root) => {
                check(root);
                if (!root || !root.firstChild) return;
                const isText = name === '#text';
                const walker = document.createTreeWalker(root, isText ? NodeFilter.SHOW_TEXT : NodeFilter.SHOW_ELEMENT);
                const found = [];
                while (walker.nextNode()) { if (isText || String(walker.currentNode.nodeName).toLowerCase() === name) found.push(walker.currentNode); }
                found.forEach(check);
              };
              // The parser tells about a script before it runs.
              const look = (records) => {
                for (const record of records) {
                  if (record.type === 'characterData') { check(record.target); check(record.target.parentNode); continue; }
                  check(record.target);
                  record.addedNodes.forEach(checkBelow);
                }
              };
              const observer = new MutationObserver(look);
              observer.observe(document, { childList: true, characterData: true, subtree: true });
              checkBelow(document.documentElement);
              if (args.indexOf('stay') > 1) return;
              const stop = () => { look(observer.takeRecords()); observer.disconnect(); };
              if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', stop, { once: true });
              else stop();
            },

            // Another value for one argument of a function of the page or of the browser: a piece of text, a number or one of
            // the words below. It isn't there to bring code, but text can become code in many places of a page, so only the
            // built-in lists may use it (`trustedOnlyNames`), and what takes code as text never gets any from it.
            'trusted-replace-argument': (args) => {
              const parts = String(args[0] || '').split('.').filter(Boolean);
              const place = String(args[1] ?? '').trim();
              if (parts.length === 0 || (place !== 'this' && !/^-?\\d+$/.test(place))) return;
              const raw = String(args[2] ?? '');
              let replace;
              if (raw.startsWith('json:')) {
                let value;
                try { value = JSON.parse(raw.slice(5)); } catch (e) { return; }
                if (value !== null && typeof value === 'object') return;
                replace = () => value;
              } else if (raw.startsWith('repl:')) {
                const cut = raw.slice(5).match(/^\\/((?:[^\\\\\\/]|\\\\.)+)\\/((?:[^\\\\\\/]|\\\\.)*)\\/([a-z]*)$/s);
                if (!cut) return;
                let from;
                try { from = new RegExp(cut[1], cut[3]); } catch (e) { return; }
                const to = cut[2].replace(/\\\\\\//g, '/');
                replace = (old) => typeof old === 'string' ? old.replace(from, to) : old;
              } else {
                const words = { 'undefined': undefined, 'true': true, 'false': false, 'null': null, 'NaN': NaN, "''": '', '""': '', 'emptyStr': '',
                  'emptyObj': {}, 'emptyArr': [], 'noopFunc': function() {}, 'trueFunc': function() { return true; }, 'falseFunc': function() { return false; } };
                const value = Object.hasOwn(words, raw) ? words[raw] : /^-?\\d+(\\.\\d+)?$/.test(raw) ? Number(raw) : raw;
                replace = () => value;
              }
              let owner = window;
              for (let i = 0; i < parts.length - 1; i++) {
                owner = owner[parts[i]];
                if (!owner || (typeof owner !== 'object' && typeof owner !== 'function')) return;
              }
              const key = parts[parts.length - 1];
              const original = owner[key];
              if (typeof original !== 'function') return;
              const takesCode = [window.eval, window.setTimeout, window.setInterval, Function].includes(original);
              const isHit = parseMatchExpr(pairArg(args, 'condition'));
              const offset = place === 'this' ? 0 : Number(place);
              // (What is replaced may be what this itself uses, such as `String.prototype.includes`.)
              let isBusy = false;
              const swapped = (old) => {
                if (isBusy) return old;
                isBusy = true;
                try {
                  const next = isHit(String(old)) ? replace(old) : old;
                  return takesCode && typeof next === 'string' ? old : next;
                } catch (e) { return old; } finally { isBusy = false; }
              };
              const changed = (list) => {
                const index = offset < 0 ? list.length + offset : offset;
                if (index >= 0 && index < list.length) list[index] = swapped(list[index]);
                return list;
              };
              // (A Proxy still says "[native code]" to a page that looks.)
              const stand = new Proxy(original, {
                apply: (target, self, list) => {
                  if (place === 'this') return Reflect.apply(target, swapped(self), list);
                  return Reflect.apply(target, self, changed(list));
                },
                construct: (target, list, made) => Reflect.construct(target, place === 'this' ? list : changed(list), made === stand ? target : made),
                get: (target, name) => {
                  const value = Reflect.get(target, name);
                  return name === 'toString' && typeof value === 'function' ? value.bind(target) : value;
                }
              });
              try {
                const old = Object.getOwnPropertyDescriptor(owner, key);
                Object.defineProperty(owner, key, { value: stand, writable: true, configurable: true, enumerable: old ? old.enumerable : false });
              } catch (e) {}
            },

            // (`own`.) What a tap on a video sends: `{ playerRequest: { params, … }, watchNextRequest: … }`.
            'aere-youtube-no-wait': () => {
              const asked = (value) => value && value.playerRequest && value.playerRequest.playbackContext && value.playerRequest.videoId
                ? { ...value, playerRequest: { ...value.playerRequest, params: 'eAFgAQ' } } : value;
              JSON.stringify = new Proxy(JSON.stringify, {
                apply: (target, self, list) => {
                  try { if (list.length > 0) list[0] = asked(list[0]); } catch (e) {}
                  return Reflect.apply(target, self, list);
                },
                get: (target, name) => {
                  const value = Reflect.get(target, name);
                  return name === 'toString' && typeof value === 'function' ? value.bind(target) : value;
                }
              });
            }
          };

          for (let i = 0; i < entries.length; i++) {
            const [name, args, permitted, restricted] = entries[i];
            if (!matchesRule(permitted, restricted)) continue;
            const fn = catalog[name];
            if (typeof fn === 'function') {
              try { fn(args || []); } catch (e) {}
            }
          }
        })();
        """
    }
}
