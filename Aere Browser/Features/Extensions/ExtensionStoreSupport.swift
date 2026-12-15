//
//  ExtensionStoreSupport.swift
//  Aere Browser
//
//  Firefox Add-ons (AMO) address parsing and metadata resolution, curated store recommendations,
//  and the isolated-world store page script (`aere-extension-store`) that turns Chrome Web Store
//  and AMO install buttons into one-click "Add to Aere" triggers.
//

import Foundation
import WebKit

nonisolated enum FirefoxAMOStore {
    static let metadataTemplate = "https://addons.mozilla.org/api/v5/addons/addon/%s/"

    enum Failure: LocalizedError, Equatable {
        case invalidMetadata

        var errorDescription: String? {
            switch self {
            case .invalidMetadata:
                "Firefox Add-ons didn't return a downloadable .xpi package for this extension."
            }
        }
    }

    struct AddonMetadata: Sendable, Equatable {
        var version: String
        var xpiURL: URL
    }

    /// Extracts the validated addon slug from `addons.mozilla.org/<locale>/firefox/addon/<slug>/...`
    /// or `addons.mozilla.org/firefox/addon/<slug>/...`.
    static func addonSlug(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isNewline || $0.isWhitespace }) else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), host == "addons.mozilla.org" else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        let rawSlug: String?
        if parts.count >= 3, parts[0].lowercased() == "firefox", parts[1].lowercased() == "addon" {
            rawSlug = parts[2]
        } else if parts.count >= 4, isLocaleSegment(parts[0]),
                  parts[1].lowercased() == "firefox", parts[2].lowercased() == "addon" {
            rawSlug = parts[3]
        } else {
            rawSlug = nil
        }
        guard let slug = rawSlug, isValidSlug(slug) else { return nil }
        return slug
    }

    static func isValidSlug(_ slug: String) -> Bool {
        guard !slug.isEmpty, slug.utf8.count <= 128 else { return false }
        return slug.utf8.allSatisfy { byte in
            (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
                || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
                || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                || byte == UInt8(ascii: "-")
                || byte == UInt8(ascii: "_")
        }
    }

    private static func isLocaleSegment(_ part: String) -> Bool {
        let pieces = part.split(separator: "-", omittingEmptySubsequences: false)
        guard pieces.count == 1 || pieces.count == 2 else { return false }
        let lang = pieces[0]
        guard (2...3).contains(lang.count), lang.utf8.allSatisfy({
            ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z"))
                || ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z"))
        }) else { return false }
        if pieces.count == 2 {
            let region = pieces[1]
            guard (2...4).contains(region.count), region.utf8.allSatisfy({
                ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z"))
                    || ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z"))
                    || ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
            }) else { return false }
        }
        return true
    }

    static func metadataURL(for slug: String, template: String) -> URL? {
        guard isValidSlug(slug),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: slug)),
              ChromeWebStore.isAllowedDownloadURL(url) else { return nil }
        return url
    }

    /// Mozilla's own https hosts: the Add-ons site and its CDN (`*.mozilla.net`).
    static func isMozillaHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "addons.mozilla.org" || lower.hasSuffix(".mozilla.net")
    }

    /// (Real-store QA) The metadata's file address is untrusted data. Against the real service the package must be
    /// https on a Mozilla host, no credentials; the fixture store (loopback http metadata) keeps the generic rule.
    static func isAllowedPackageURL(_ url: URL, metadataURL: URL) -> Bool {
        guard ChromeWebStore.isAllowedRedirect(to: url, from: metadataURL) else { return false }
        if let metaHost = metadataURL.host(), metadataURL.scheme?.lowercased() == "http", ChromeWebStore.isLoopback(metaHost) {
            return true
        }
        return url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil
            && isMozillaHost(url.host() ?? "")
    }

    /// The host rule for every redirect while the package downloads; nil for the fixture store.
    static func packageHostFilter(for metadataURL: URL) -> (@Sendable (String) -> Bool)? {
        if let host = metadataURL.host(), metadataURL.scheme?.lowercased() == "http", ChromeWebStore.isLoopback(host) {
            return nil
        }
        return { isMozillaHost($0) }
    }

    static func parseAddonMetadata(_ data: Data, relativeTo metadataURL: URL) throws -> AddonMetadata {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw Failure.invalidMetadata
        }
        guard let root = object as? [String: Any],
              let currentVersion = root["current_version"] as? [String: Any] else {
            throw Failure.invalidMetadata
        }
        let version = (currentVersion["version"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let urlString = ((currentVersion["file"] as? [String: Any])?["url"] as? String)
            ?? ((currentVersion["files"] as? [[String: Any]])?.first?["url"] as? String)
        guard let urlString, let xpiURL = URL(string: urlString) else {
            throw Failure.invalidMetadata
        }
        guard isAllowedPackageURL(xpiURL, metadataURL: metadataURL) else {
            throw ExtensionStoreDownload.Failure.insecureRedirect
        }
        return AddonMetadata(version: version, xpiURL: xpiURL)
    }
}

nonisolated struct RecommendedExtension: Sendable, Equatable {
    var id: String
    var name: String
    var subtitle: String
    var storeURL: String

    static let curated: [RecommendedExtension] = [
        RecommendedExtension(
            id: "ddkjiahejlhfcafbddmgiahcphecmpfh",
            name: "uBlock Origin Lite",
            subtitle: "Fast, lightweight ad & tracker blocker",
            storeURL: "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh"
        ),
        RecommendedExtension(
            id: "nngceckbapebfimnlniiiahkandclblb",
            name: "Bitwarden",
            subtitle: "Open-source password & passkey manager",
            storeURL: "https://chromewebstore.google.com/detail/bitwarden-password-manage/nngceckbapebfimnlniiiahkandclblb"
        ),
        RecommendedExtension(
            id: "eimadpbcbfnmbkopoojfekhnkhdbieeh",
            name: "Dark Reader",
            subtitle: "Dark mode for every website",
            storeURL: "https://chromewebstore.google.com/detail/dark-reader/eimadpbcbfnmbkopoojfekhnkhdbieeh"
        ),
        RecommendedExtension(
            id: "aeblfdkhhhdcdjpifhhbdiojplfjncoa",
            name: "1Password",
            subtitle: "Password manager and passkey vault",
            storeURL: "https://chromewebstore.google.com/detail/1password-password-manag/aeblfdkhhhdcdjpifhhbdiojplfjncoa"
        ),
        RecommendedExtension(
            id: "mnjggcdmjocbbbhaepdhchncahnbgone",
            name: "SponsorBlock",
            subtitle: "Skip sponsor segments on YouTube",
            storeURL: "https://chromewebstore.google.com/detail/sponsorblock-for-youtube/mnjggcdmjocbbbhaepdhchncahnbgone"
        ),
    ]
}

enum ExtensionStorePageScript {
    enum HostMode: String, Sendable {
        case cws
        case amo
        case auto
    }

    static let world = WKContentWorld.world(name: "aere-extension-store")
    static let handlerName = "aereExtensionStore"

    static let defaultHosts: [String: HostMode] = [
        "chromewebstore.google.com": .cws,
        "chrome.google.com": .cws,
        "addons.mozilla.org": .amo,
    ]

    static func hostMode(for host: String, fixtureHosts: [String: HostMode]) -> HostMode? {
        let lower = host.lowercased()
        if let fixture = fixtureHosts[lower] { return fixture }
        return defaultHosts[lower]
    }

    static func script(fixtureHosts: [String: HostMode], installedIDs: Set<String>) -> WKUserScript {
        var hosts = defaultHosts
        for (host, mode) in fixtureHosts {
            hosts[host.lowercased()] = mode
        }
        let hostJSON = encodeJSON(hosts.mapValues(\.rawValue)) ?? "{}"
        let installedJSON = encodeJSON(Array(installedIDs).sorted()) ?? "[]"
        let source = """
        (function() {
            if (window !== window.top) return;
            const ALLOWED_HOSTS = \(hostJSON);
            const INSTALLED = new Set(\(installedJSON));
            const host = (location.hostname || '').toLowerCase();
            const mode = ALLOWED_HOSTS[host];
            if (!mode) return;

            function detectTarget() {
                const path = location.pathname || '';
                const parts = path.split('/').filter(Boolean);
                if (mode === 'cws' || mode === 'auto') {
                    const isLegacy = host === 'chrome.google.com';
                    const isDetail = isLegacy
                        ? (parts.length >= 2 && parts[0] === 'webstore' && parts[1] === 'detail')
                        : (parts[0] === 'detail' || (parts.length >= 2 && parts[0] === 'webstore' && parts[1] === 'detail'));
                    if (isDetail) {
                        for (let i = parts.length - 1; i >= 0; i--) {
                            if (/^[a-p]{32}$/.test(parts[i])) {
                                return { store: 'cws', key: parts[i] };
                            }
                        }
                    }
                }
                if (mode === 'amo' || mode === 'auto') {
                    const m = path.match(/(?:^|\\/)firefox\\/addon\\/([A-Za-z0-9_-]{1,128})(?:\\/|$)/);
                    if (m) {
                        return { store: 'amo', key: m[1] };
                    }
                }
                return null;
            }

            function normalizedText(el) {
                return (el.textContent || '').replace(/\\s+/g, ' ').trim().toLowerCase();
            }

            function findButtons(target) {
                if (target.store === 'cws') {
                    const explicit = Array.from(document.querySelectorAll('[data-aere-cws-install]'));
                    if (explicit.length > 0) return explicit;
                    return Array.from(document.querySelectorAll('button, [role="button"], a')).filter((el) => {
                        if (el.tagName !== 'BUTTON' && el.querySelector && el.querySelector('button, [role="button"]')) return false;
                        if (el.dataset && el.dataset.aereStoreTarget === 'cws') return true;
                        const text = normalizedText(el);
                        const label = (el.getAttribute('aria-label') || '').trim().toLowerCase();
                        return text === 'add to chrome' || text === 'get' || text === 'add to aere' || text === 'installed in aere'
                            || label.indexOf('add to chrome') === 0;
                    });
                }
                if (target.store === 'amo') {
                    // On Firefox itself AMO shows .AMInstallButton-button; in every other browser (Aere included) it shows
                    // a link "Download Firefox and get the extension" (.GetFirefoxButton-button), not that button.
                    const explicit = Array.from(document.querySelectorAll('.AMInstallButton-button, .GetFirefoxButton-button, [data-aere-amo-install]'));
                    if (explicit.length > 0) return explicit;
                    return Array.from(document.querySelectorAll('button, [role="button"], a')).filter((el) => {
                        if (el.tagName !== 'BUTTON' && el.querySelector && el.querySelector('button, [role="button"]')) return false;
                        if (el.dataset && el.dataset.aereStoreTarget === 'amo') return true;
                        const text = normalizedText(el);
                        return text === 'add to firefox' || text === 'add to aere' || text === 'installed in aere'
                            || text === 'download firefox and get the extension';
                    });
                }
                return [];
            }

            // (2026-12-09) The button is drawn in Aere's Scribble style: warm paper, a hand-drawn ink outline, a hard
            // checker shadow, the Aere window mark with its red cursor, and the install's live state from Aere.
            const LABELS = { idle: 'Add to Aere', adding: 'Adding…', installed: 'Installed in Aere', failed: 'Try Again' };
            const STATES = new Map();
            const SVG_NS = 'http://www.w3.org/2000/svg';

            function stateFor(key) {
                if (INSTALLED.has(key)) return { state: 'installed', message: '' };
                return STATES.get(key) || { state: 'idle', message: '' };
            }

            function ensureStyle() {
                if (document.getElementById('aere-store-button-style')) return;
                const style = document.createElement('style');
                style.id = 'aere-store-button-style';
                style.textContent = `
                .aere-sb { --aere-paper: #F7F5EF; --aere-ink: #151515; --aere-accent: #C92A2A;
                    position: relative !important; isolation: isolate !important; overflow: visible !important;
                    display: inline-flex !important; align-items: center !important; justify-content: center !important;
                    gap: 8px !important; box-sizing: border-box !important; min-height: 38px !important;
                    padding: 0 18px 0 14px !important; margin: 0 6px 6px 0 !important;
                    background: var(--aere-paper) !important; color: var(--aere-ink) !important;
                    border: none !important; border-radius: 12px !important; box-shadow: none !important;
                    font: 600 14px/1 ui-rounded, -apple-system, system-ui, sans-serif !important;
                    letter-spacing: 0.01em !important; text-decoration: none !important; text-transform: none !important;
                    cursor: pointer !important; opacity: 1 !important; filter: none !important;
                    transition: transform 0.08s cubic-bezier(0.2, 0.9, 0.25, 1) !important;
                    -webkit-user-select: none !important; user-select: none !important; }
                .aere-sb[data-aere-dark="1"] { --aere-paper: #141413; --aere-ink: #F2F0E8; --aere-accent: #FF6B6B; }
                .aere-sb::before { content: '' !important; position: absolute !important; inset: 0 !important;
                    border-radius: 12px !important; z-index: -1 !important; transform: translate(4px, 4px) !important;
                    background: repeating-conic-gradient(var(--aere-ink) 0 25%, transparent 0 50%) 0 0 / 4px 4px !important;
                    transition: transform 0.08s cubic-bezier(0.2, 0.9, 0.25, 1) !important; }
                .aere-sb::after { content: none !important; }
                .aere-sb:active:not([disabled]) { transform: translate(3px, 3px) !important; }
                .aere-sb:active:not([disabled])::before { transform: translate(1px, 1px) !important; }
                .aere-sb:focus-visible { outline: 2px solid var(--aere-accent) !important; outline-offset: 4px !important; }
                .aere-sb > .aere-sb-paper { position: absolute; inset: 0; border-radius: 12px; background: var(--aere-paper);
                    z-index: -1; pointer-events: none; }
                .aere-sb > .aere-sb-outline { position: absolute; left: 0; top: 0; overflow: visible; pointer-events: none;
                    z-index: 1; }
                .aere-sb > .aere-sb-outline path { fill: none; stroke: var(--aere-ink); stroke-width: 2;
                    stroke-linecap: round; stroke-linejoin: round; }
                .aere-sb > .aere-sb-mark { width: 18px; height: 18px; flex: none; overflow: visible; pointer-events: none; }
                .aere-sb > .aere-sb-mark .ink { fill: none; stroke: var(--aere-ink); stroke-width: 1.8;
                    stroke-linecap: round; stroke-linejoin: round; }
                .aere-sb > .aere-sb-mark .cursor { fill: var(--aere-accent); }
                .aere-sb > .aere-sb-label { position: relative; white-space: nowrap; pointer-events: none; }
                .aere-sb > .aere-sb-label::after { content: ''; position: absolute; left: 0; right: 0; bottom: -5px;
                    height: 2px; border-radius: 1px; background: var(--aere-accent); transform: scaleX(0);
                    transform-origin: left center; transition: transform 0.15s cubic-bezier(0.2, 0.9, 0.25, 1); }
                .aere-sb[data-aere-state="idle"]:hover > .aere-sb-label::after,
                .aere-sb[data-aere-state="failed"]:hover > .aere-sb-label::after { transform: scaleX(1); }
                .aere-sb[data-aere-state="adding"] { cursor: progress !important; }
                .aere-sb[data-aere-state="adding"] > .aere-sb-mark .cursor { animation: aere-sb-blink 1s steps(2, jump-none) infinite; }
                .aere-sb[data-aere-state="installed"] { cursor: default !important; }
                .aere-sb[data-aere-state="installed"]::before { opacity: 0.45; }
                .aere-sb[data-aere-state="failed"] > .aere-sb-outline path { stroke: var(--aere-accent); }
                @keyframes aere-sb-blink { 0% { opacity: 1; } 100% { opacity: 0; } }
                @media (prefers-reduced-motion: reduce) {
                    .aere-sb, .aere-sb::before, .aere-sb > .aere-sb-label::after { transition: none !important; }
                    .aere-sb[data-aere-state="adding"] > .aere-sb-mark .cursor { animation: none; } }
                `;
                (document.head || document.documentElement).appendChild(style);
            }

            // A small deterministic noise, so a button's outline is the same on every redraw (seeded by its size).
            function noise(seed) {
                let x = seed >>> 0 || 1;
                return function() { x ^= x << 13; x ^= x >>> 17; x ^= x << 5; return ((x >>> 0) % 1000) / 1000 - 0.5; };
            }

            // A rough rounded rectangle like ScribblePen's: points along the edge nudged off the line, closed with a
            // short overlap past the start, smoothed into curves.
            function roughPath(w, h) {
                const inset = 1.5, r = Math.min(12, (h - 2 * inset) / 2);
                const x0 = inset, y0 = inset, x1 = w - inset, y1 = h - inset;
                const rand = noise(Math.round(w) * 7919 + Math.round(h) * 104729);
                const pts = [];
                function line(ax, ay, bx, by) {
                    const n = Math.max(2, Math.round(Math.hypot(bx - ax, by - ay) / 14));
                    for (let i = 0; i < n; i++) { const t = i / n; pts.push([ax + (bx - ax) * t, ay + (by - ay) * t]); }
                }
                function arc(cx, cy, a0) {
                    for (let i = 0; i < 4; i++) { const a = a0 + (Math.PI / 2) * (i / 4);
                        pts.push([cx + r * Math.cos(a), cy + r * Math.sin(a)]); }
                }
                line(x0 + r, y0, x1 - r, y0); arc(x1 - r, y0 + r, -Math.PI / 2);
                line(x1, y0 + r, x1, y1 - r); arc(x1 - r, y1 - r, 0);
                line(x1 - r, y1, x0 + r, y1); arc(x0 + r, y1 - r, Math.PI / 2);
                line(x0, y1 - r, x0, y0 + r); arc(x0 + r, y0 + r, Math.PI);
                const wobble = pts.map(([x, y]) => [x + rand() * 1.4, y + rand() * 1.4]);
                const overlap = wobble.slice(0, 3).map(([x, y]) => [x + rand() * 1.2, y + 0.6 + rand() * 0.8]);
                const all = wobble.concat(overlap);
                let d = `M${all[0][0].toFixed(1)} ${all[0][1].toFixed(1)}`;
                for (let i = 1; i < all.length - 1; i++) {
                    const mx = (all[i][0] + all[i + 1][0]) / 2, my = (all[i][1] + all[i + 1][1]) / 2;
                    d += ` Q${all[i][0].toFixed(1)} ${all[i][1].toFixed(1)} ${mx.toFixed(1)} ${my.toFixed(1)}`;
                }
                return d;
            }

            function drawOutline(el) {
                const svg = el.querySelector(':scope > .aere-sb-outline');
                if (!svg) return;
                const w = el.offsetWidth, h = el.offsetHeight;
                if (!w || !h) return;
                const key = w + 'x' + h;
                if (svg.dataset.size === key) return;
                svg.dataset.size = key;
                svg.setAttribute('width', w);
                svg.setAttribute('height', h);
                svg.setAttribute('viewBox', `0 0 ${w} ${h}`);
                svg.firstChild.setAttribute('d', roughPath(w, h));
            }

            // Aere's "Window" mark: a rounded window, its title bar, and the red cursor (an ink check once installed).
            function mark(state) {
                const svg = document.createElementNS(SVG_NS, 'svg');
                svg.setAttribute('class', 'aere-sb-mark');
                svg.setAttribute('viewBox', '0 0 18 18');
                svg.setAttribute('aria-hidden', 'true');
                const parts = [['path', { class: 'ink', d: 'M3.4 2.6 Q2.2 2.7 2.1 4.1 L2.2 14 Q2.3 15.5 3.8 15.5 L14.3 15.4 Q15.8 15.3 15.8 13.9 L15.9 4 Q15.8 2.5 14.2 2.5 Z' }],
                               ['path', { class: 'ink', d: 'M2.3 6.1 Q9 5.7 15.8 6.2' }]];
                if (state === 'installed') {
                    parts.push(['path', { class: 'ink', d: 'M5.6 10.6 L7.9 12.7 L12.6 8.3' }]);
                } else {
                    parts.push(['rect', { class: 'cursor', x: '4.6', y: '8.6', width: '2.4', height: '4.6', rx: '0.4' }]);
                }
                for (const [tag, attrs] of parts) {
                    const node = document.createElementNS(SVG_NS, tag);
                    for (const k in attrs) node.setAttribute(k, attrs[k]);
                    svg.appendChild(node);
                }
                return svg;
            }

            const resizer = typeof ResizeObserver === 'function'
                ? new ResizeObserver((entries) => { for (const e of entries) drawOutline(e.target); }) : null;

            // The button follows the page it sits on (the Web Store follows the system, Firefox Add-ons is always
            // light): dark paper only on a dark page.
            function pageIsDark() {
                for (const node of [document.body, document.documentElement]) {
                    if (!node) continue;
                    const m = getComputedStyle(node).backgroundColor.match(/[0-9.]+/g);
                    if (!m || m.length < 3 || (m.length >= 4 && Number(m[3]) === 0)) continue;
                    const lum = (0.2126 * Number(m[0]) + 0.7152 * Number(m[1]) + 0.0722 * Number(m[2])) / 255;
                    return lum < 0.45;
                }
                // No background of its own: WebKit draws it white unless the page opts into a dark color-scheme.
                const opts = getComputedStyle(document.documentElement).colorScheme || '';
                return opts.indexOf('dark') >= 0
                    && !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
            }

            function render(el, st) {
                ensureStyle();
                const dark = pageIsDark() ? '1' : '0';
                if (el.dataset.aereDark !== dark) el.dataset.aereDark = dark;
                const label = LABELS[st.state] || LABELS.idle;
                if (!el.classList.contains('aere-sb')) el.classList.add('aere-sb');
                const current = el.querySelector(':scope > .aere-sb-label');
                if (el.dataset.aereState === st.state && current && el.textContent === label
                    && el.querySelector(':scope > .aere-sb-outline')) {
                    drawOutline(el);
                    return;
                }
                el.dataset.aereState = st.state;
                while (el.firstChild) el.removeChild(el.firstChild);
                const paper = document.createElement('span');
                paper.className = 'aere-sb-paper';
                el.appendChild(paper);
                el.appendChild(mark(st.state));
                const span = document.createElement('span');
                span.className = 'aere-sb-label';
                span.textContent = label;
                el.appendChild(span);
                const outline = document.createElementNS(SVG_NS, 'svg');
                outline.setAttribute('class', 'aere-sb-outline');
                outline.setAttribute('aria-hidden', 'true');
                outline.appendChild(document.createElementNS(SVG_NS, 'path'));
                el.appendChild(outline);
                if (st.state === 'failed' && st.message) el.title = st.message;
                else if (el.title) el.removeAttribute('title');
                if (st.state === 'adding') el.setAttribute('aria-busy', 'true');
                else if (el.hasAttribute('aria-busy')) el.removeAttribute('aria-busy');
                drawOutline(el);
                if (resizer && !el.dataset.aereResizeObserved) {
                    el.dataset.aereResizeObserved = '1';
                    resizer.observe(el);
                }
            }

            function patchButton(el, target) {
                const st = stateFor(target.key);
                const isInstalled = st.state === 'installed';
                if (el.dataset.aereStoreTarget !== target.store) el.dataset.aereStoreTarget = target.store;
                if (el.dataset.aereStoreKey !== target.key) el.dataset.aereStoreKey = target.key;
                render(el, st);
                // Only write what differs: an attribute write is a mutation even with the same value, and this
                // script observes attributes.
                if (el.tagName === 'BUTTON' && el.disabled !== isInstalled) {
                    el.disabled = isInstalled;
                }
                if (isInstalled) {
                    if (el.getAttribute('aria-disabled') !== 'true') el.setAttribute('aria-disabled', 'true');
                } else if (el.hasAttribute('aria-disabled')) {
                    el.removeAttribute('aria-disabled');
                }
                if (!el.dataset.aereBound) {
                    el.dataset.aereBound = '1';
                    el.addEventListener('click', function(event) {
                        event.preventDefault();
                        event.stopPropagation();
                        event.stopImmediatePropagation();
                        // Only a real pointer / key press installs: the page's own scripts (el.click(),
                        // dispatchEvent) are untrusted events. The id is read from the address again, never from
                        // attributes the page can rewrite.
                        if (!event.isTrusted) return;
                        const live = detectTarget();
                        if (!live) return;
                        const currentKey = live.key;
                        const currentStore = live.store;
                        if (!currentKey || INSTALLED.has(currentKey)) return;
                        if (stateFor(currentKey).state === 'adding') return;
                        const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
                        if (!handler) return;
                        // Shown at once; Aere sends the real outcome (installed / failed / idle when cancelled).
                        STATES.set(currentKey, { state: 'adding', message: '' });
                        scheduleScan();
                        if (currentStore === 'cws') {
                            handler.postMessage({ store: 'cws', id: currentKey, url: location.href });
                        } else if (currentStore === 'amo') {
                            handler.postMessage({ store: 'amo', slug: currentKey, url: location.href });
                        }
                    }, true);
                }
            }

            // Called by Aere (this script world only; the page can't reach it).
            window.__aereStoreSetState = function(store, key, state, message) {
                if (typeof key !== 'string' || !LABELS[state]) return;
                if (state === 'installed') INSTALLED.add(key);
                else INSTALLED.delete(key);
                STATES.set(key, { state: state, message: typeof message === 'string' ? message : '' });
                scheduleScan();
            };
            window.__aereStoreSync = function(installed) {
                if (!Array.isArray(installed)) return;
                INSTALLED.clear();
                for (const id of installed) if (typeof id === 'string') INSTALLED.add(id);
                for (const [key, st] of Array.from(STATES)) {
                    if (st.state === 'installed' && !INSTALLED.has(key)) STATES.delete(key);
                }
                scheduleScan();
            };

            let scheduled = false;
            function scan() {
                scheduled = false;
                const target = detectTarget();
                if (!target) return;
                for (const btn of findButtons(target)) {
                    patchButton(btn, target);
                }
            }

            function scheduleScan() {
                if (scheduled) return;
                scheduled = true;
                queueMicrotask(scan);
            }

            scan();
            if (document.documentElement) {
                const observer = new MutationObserver(scheduleScan);
                // The real CWS button is rendered `disabled` and its framework sets that (and the label) again.
                observer.observe(document.documentElement, { childList: true, subtree: true,
                    attributes: true, attributeFilter: ['disabled', 'aria-disabled', 'data-aere-store-key'] });
            }
            window.addEventListener('popstate', scheduleScan);
            if (window.matchMedia) {
                const scheme = window.matchMedia('(prefers-color-scheme: dark)');
                if (scheme.addEventListener) scheme.addEventListener('change', scheduleScan);
            }
            window.addEventListener('hashchange', scheduleScan);
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world)
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String? {
        // Sorted keys: the same answer is the same script text, so an unchanged script isn't sent to the page again.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
