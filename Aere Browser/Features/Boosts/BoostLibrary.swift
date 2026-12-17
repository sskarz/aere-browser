//
//  BoostLibrary.swift
//  Aere Browser
//
//  Boosts (M6, F4.3): per-origin CSS and JS for a profile, owned by the Workspace and stored in `boosts`.
//  One Boost per (profile, origin). Every change calls `onChange`, which WebContentServices turns into
//  rebuilt user scripts for that profile's web views plus a live update of open pages of that origin.
//
//  `BoostScripts` builds the injected sources. Both run in the `aere-boosts` content world — never the
//  page world and never in the app process — and both check `location.origin`, because a WKUserScript can't
//  be scoped to an origin by WebKit itself. CSS goes in at document start (no flash of the unboosted page),
//  JS at document end; the user's JS is its own script, so a syntax error only loses that script and a
//  runtime error is caught.
//

import Foundation
import WebKit

@MainActor
final class BoostLibrary {
    enum Change {
        case saved(BoostRecord)
        case deleted(BoostRecord)
    }

    private(set) var boosts: [BoostRecord]
    private let store: AereStore?
    var onChange: ((Change) -> Void)?

    init(boosts: [BoostRecord], store: AereStore?) {
        self.boosts = boosts
        self.store = store
    }

    func boost(origin: String, profileID: UUID) -> BoostRecord? {
        boosts.first { $0.origin == origin && $0.profileID == profileID }
    }

    func boosts(for profileID: UUID) -> [BoostRecord] {
        boosts.filter { $0.profileID == profileID }
    }

    /// Creates or updates the origin's Boost.
    @discardableResult
    func save(origin: String, profileID: UUID, css: String, js: String, isEnabled: Bool = true) -> BoostRecord {
        var record = boost(origin: origin, profileID: profileID)
            ?? BoostRecord(id: UUID(), profileID: profileID, origin: origin, css: "", js: "", isEnabled: true, createdAt: Date())
        record.css = css
        record.js = js
        record.isEnabled = isEnabled
        store(record)
        return record
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard var record = boosts.first(where: { $0.id == id }), record.isEnabled != enabled else { return }
        record.isEnabled = enabled
        store(record)
    }

    /// Deletes it at once, store and open pages too; what it answers is all `restore` needs.
    @discardableResult
    func delete(_ id: UUID) -> BoostRecord? {
        guard let record = boosts.first(where: { $0.id == id }) else { return nil }
        boosts.removeAll { $0.id == id }
        store?.deleteBoost(id)
        onChange?(.deleted(record))
        return record
    }

    /// Undo of a delete. False when the site has a new one since: that one stays.
    func restore(_ record: BoostRecord) -> Bool {
        guard boost(origin: record.origin, profileID: record.profileID) == nil else { return false }
        store(record)
        return true
    }

    /// Zap: hides `selector` for good by appending a `display: none` rule to the origin's CSS.
    @discardableResult
    func addZapRule(_ selector: String, origin: String, profileID: UUID) -> BoostRecord {
        let existing = boost(origin: origin, profileID: profileID)
        let rule = "\(selector) { display: none !important; }"
        let css = [existing?.css ?? "", rule].filter { !$0.isEmpty }.joined(separator: "\n")
        return save(origin: origin, profileID: profileID, css: css, js: existing?.js ?? "", isEnabled: existing?.isEnabled ?? true)
    }

    func profileWasDeleted(_ id: UUID) {
        boosts.removeAll { $0.profileID == id }
    }

    private func store(_ record: BoostRecord) {
        if let index = boosts.firstIndex(where: { $0.id == record.id }) {
            boosts[index] = record
        } else {
            boosts.append(record)
        }
        store?.saveBoost(record)
        onChange?(.saved(record))
    }
}

/// The injected sources (pure string building).
nonisolated enum BoostScripts {
    static let worldName = "aere-boosts"
    static let styleID = "aere-boost-style"

    @MainActor static var world: WKContentWorld { WKContentWorld.world(name: worldName) }

    /// `s` as a JavaScript string literal.
    static func literal(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed])) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Adds or replaces the Boost's `<style>`.
    static func css(origin: String, css: String) -> String {
        """
        (() => {
          if (location.origin !== \(literal(origin))) { return; }
          let style = document.getElementById('\(styleID)');
          if (!style) {
            style = document.createElement('style');
            style.id = '\(styleID)';
            (document.head || document.documentElement).appendChild(style);
          }
          style.textContent = \(literal(css));
        })();
        """
    }

    /// The user's JS, wrapped so runtime errors stay inside it.
    static func js(origin: String, js: String) -> String {
        """
        (() => {
          if (location.origin !== \(literal(origin))) { return; }
          try {
            (function () {
        \(js)
            })();
          } catch (error) {
            console.error('Aere Touch-up failed:', error);
          }
        })();
        """
    }

    /// Removes the Boost's `<style>` (toggle off / delete, live).
    static let removeStyle = "document.getElementById('\(styleID)')?.remove(); 0"

    /// The Zap picker: outlines the element under the pointer and resolves with a CSS selector for the
    /// clicked one (nil on Esc). The click itself is swallowed.
    static let zapPicker = """
    return await new Promise((resolve) => {
      const style = document.createElement('style');
      style.textContent = '.aere-zap-hover { outline: 2px solid ' + outlineColor + ' !important; cursor: crosshair !important; }';
      (document.head || document.documentElement).appendChild(style);
      let last = null;
      const selectorFor = (element) => {
        const parts = [];
        let node = element;
        while (node && node.nodeType === 1 && node !== document.body && node !== document.documentElement) {
          if (node.id) { parts.unshift('#' + CSS.escape(node.id)); return parts.join(' > '); }
          let part = node.tagName.toLowerCase();
          const parent = node.parentElement;
          if (parent) {
            const same = Array.from(parent.children).filter((child) => child.tagName === node.tagName);
            if (same.length > 1) { part += ':nth-of-type(' + (same.indexOf(node) + 1) + ')'; }
          }
          parts.unshift(part);
          node = parent;
        }
        return parts.length ? 'body > ' + parts.join(' > ') : null;
      };
      const over = (event) => {
        if (last) { last.classList.remove('aere-zap-hover'); }
        last = event.target;
        last.classList.add('aere-zap-hover');
      };
      const finish = (selector) => {
        document.removeEventListener('mouseover', over, true);
        document.removeEventListener('click', click, true);
        document.removeEventListener('keydown', key, true);
        if (last) { last.classList.remove('aere-zap-hover'); }
        style.remove();
        resolve(selector);
      };
      const click = (event) => {
        event.preventDefault();
        event.stopPropagation();
        finish(selectorFor(event.target));
      };
      const key = (event) => { if (event.key === 'Escape') { event.preventDefault(); finish(null); } };
      document.addEventListener('mouseover', over, true);
      document.addEventListener('click', click, true);
      document.addEventListener('keydown', key, true);
    });
    """
}
