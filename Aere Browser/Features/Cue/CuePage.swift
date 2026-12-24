//
//  CuePage.swift
//  Aere Browser
//
//  (Cue step 2, 2026-12-18) Pressing things on the page the person is looking at, by voice: "click sign in",
//  "press the next button", "scroll down". Cue reads the page's visible buttons and links (`CuePageScript.items`,
//  run in Aere's own script world, main frame only), matches the spoken name against them without any model
//  (`CuePageMatcher`), and only when that isn't clear asks Apple's on-device model to pick one from a short list
//  (`CuePicker`). The press is a real click at the item's middle, like the person's own; when something covers that
//  point (an overlay, a banner) Cue says so rather than pressing what the person can't see.
//
//  Cue's own reader, not the agent driver's: the agent driver only works in agent tabs, with its own grants; this
//  is the person's tab and the person's own voice, so it does just what their hand would.
//
//  Rules:
//    • Never types, never reads or touches password fields (the list has no text fields at all).
//    • "Final" items are never pressed without the person's yes (`CuePageItem.isFinal`): buy / pay / send / delete /
//      post …, any submit button of a password form other than signing in, and alert-dialog answers. Cue asks first
//      (CueController's `asking`).
//    • Items the page hides (aria-hidden, inert, disabled, zero size, invisible) are left out.
//

import AppKit
import Foundation
import WebKit

/// One button or link on the page, as Cue read it.
struct CuePageItem: Equatable {
    /// Its place in the page's list (the script keeps the element under this number).
    var index: Int
    /// What it's called (its label, text or title), at most 80 characters.
    var name: String
    /// "link", "button", "tab", "checkbox", "menuitem"…
    var kind: String
    /// On screen now.
    var inView: Bool
    /// A submit button of a form.
    var submitsForm = false
    /// In a form with a password field.
    var inPasswordForm = false
    /// In an alert dialog ("Are you sure?").
    var inAlert = false
    /// (SEC-H4) What the page shows on it, uncut (at most 2,000 characters): its text, or an input's value. The name
    /// above may come from its aria-label instead and is cut to 80 characters.
    var visibleText = ""
    /// (SEC-H4) Its tooltip (`title`), at most 2,000 characters.
    var title = ""

    /// Words that mean pressing it could be final (money, sending, deleting, posting, agreeing). Whole words.
    static let finalWords: Set<String> = [
        "buy", "purchase", "pay", "payment", "order", "checkout", "subscribe", "donate", "send", "submit", "post",
        "publish", "tweet", "delete", "remove", "erase", "unsubscribe", "transfer", "confirm", "book", "reserve",
        "agree", "accept", "approve", "merge", "deploy", "logout", "unfollow", "block", "report", "trash", "discard",
        "reset", "reply", "comment", "share", "retweet", "repost", "apply", "sell", "bid", "withdraw", "deactivate",
        "leave",
    ]

    /// Two-word names that could be final although neither word is.
    static let finalPairs: [(String, String)] = [("check", "out"), ("close", "account"), ("sign", "out"), ("log", "out")]

    /// In an alert dialog only these are safe; anything else ("Yes", "OK", "Continue") answers it.
    static let safeAlertWords: Set<String> = ["cancel", "no", "close", "dismiss", "back"]

    /// Pressing it could be final: never done without the person's yes (Cue asks first).
    /// "Sign in" and a plain "Cancel" are not final; "Sign out", "Check out", "Cancel order" are, and so is a form's
    /// "Sign up" button (a "Sign up" link only opens the sign-up page), any other button of a password form, and any
    /// button of an alert dialog but its Cancel / No / Close.
    ///
    /// (SEC-H4) Judged on everything the item says, not just the (possibly aria, possibly cut) name: the name, the text
    /// the page shows on it and its tooltip, each in full. A name that disagrees with the text on screen (aria "Next"
    /// on a "Buy now" button) always asks, and the question shows the text on screen (`askName`).
    var isFinal: Bool {
        if namesDisagree { return true }
        if finalBy(words: CuePageMatcher.words(name)) { return true }
        // (Nightly review) The other texts count only when they have words: an icon-only "×" or "→" isn't judged.
        return [visibleText, title].contains { text in
            let words = CuePageMatcher.words(text)
            return !words.isEmpty && finalBy(words: words)
        }
    }

    /// (SEC-H4) The name Cue read (its aria-label) and the text the page shows on it are about different things: neither
    /// one's words are all in the other's, and the name isn't just the text cut short.
    var namesDisagree: Bool {
        let shown = visibleText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let named = CuePageMatcher.words(name), onScreen = CuePageMatcher.words(shown)
        // (Nightly review) Only a name cut at the page script's 80 characters may be a prefix of the text.
        guard !named.isEmpty, !onScreen.isEmpty, !(name.count >= 80 && shown.hasPrefix(name)) else { return false }
        let nameSet = Set(named), shownSet = Set(onScreen)
        return !nameSet.isSubset(of: shownSet) && !shownSet.isSubset(of: nameSet)
    }

    /// What "Press “…”?" names: the text on screen when the name disagrees with it (what the person sees is what a yes
    /// presses), else the name.
    var askName: String {
        let shown = visibleText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let onScreen = CuePageMatcher.words(shown)
        guard !onScreen.isEmpty else { return name }
        if namesDisagree { return shown }
        // (Nightly review) The screen says more than the name (aria "Next" on "Next: pay now"): name what it shows.
        return Set(onScreen).isSubset(of: Set(CuePageMatcher.words(name))) ? name : shown
    }

    private func finalBy(words: [String]) -> Bool {
        let signsIn = (words.contains("sign") || words.contains("log")) && (words.contains("in") || words.contains("on"))
            || ["login", "signin"].contains(words.joined())
        // A password form's own button: signing in is fine; changing a password or closing an account is not.
        if submitsForm, inPasswordForm, !signsIn { return true }
        if inAlert, !words.contains(where: { Self.safeAlertWords.contains($0) }) { return true }
        if words.contains(where: { Self.finalWords.contains($0) }) { return true }
        for (first, second) in Self.finalPairs {
            if let at = words.firstIndex(of: first), words.dropFirst(at + 1).first == second { return true }
        }
        if words.contains("sign"), words.contains("up"), submitsForm { return true }
        if words.first == "cancel", words.count > 1 { return true }
        return false
    }

    /// One line for the model's list: "Sign in (button)".
    var listLine: String { "\(name) (\(kind))" }
}

/// The page's items, the tab they were read from and the number of the read (unique across tabs and windows: a press
/// names the read it came from, and a newer read of that page makes it stale).
struct CuePageList: Equatable {
    var generation: Int
    var items: [CuePageItem]
    var tabID: UUID?

    init(generation: Int, items: [CuePageItem], tabID: UUID? = nil) {
        self.generation = generation
        self.items = items
        self.tabID = tabID
    }
}

/// What a press did.
enum CuePressResult: Equatable {
    case pressed
    /// The page changed since it was read (the item is gone, or another tab is shown now).
    case gone
    /// Something else on the page covers the item where a click would land (an overlay, a banner).
    case covered
    /// The page is magnified with a pinch: where a click lands can't be worked out.
    case magnified
    /// The turn was stopped before the click.
    case stopped
    case failed
}

/// What a scroll did.
enum CueScrollResult: Equatable {
    case moved
    case alreadyThere
    /// Nothing on the page scrolls.
    case cannotScroll
    case noPage
}

/// "scroll down", "page up", "go to the top".
enum CueScroll: String, Equatable {
    case down, up, top, bottom

    var doneLine: String {
        switch self {
        case .down: "Scrolled down"
        case .up: "Scrolled up"
        case .top: "At the top"
        case .bottom: "At the bottom"
        }
    }
}

/// Matching a spoken name to the page's items, without a model.
enum CuePageMatcher {
    /// How sure a match must be to press it without asking the model.
    static let sureScore = 0.85
    /// With no model, the best of several close matches is pressed only from this score up.
    static let fallbackScore = 0.6
    /// Below this an item isn't a candidate at all.
    static let candidateScore = 0.34
    /// How many items the model chooses from.
    static let shortlistSize = 8
    /// How many on-screen items the model sees when nothing matched by words.
    static let fallbackSize = 30

    enum Decision: Equatable {
        /// One clear match.
        case sure(CuePageItem)
        /// Several close ones (best first): the model picks. Without a model, see `fallback`.
        case unsure([CuePageItem])
        /// Nothing matched by words: the model looks at the on-screen items (best guess for misheard words).
        case none([CuePageItem])
    }

    private static let dropped: Set<String> = ["the", "a", "an", "button", "link", "tab", "on", "that", "this", "says",
                                               "called", "named", "one"]

    /// Lower-case words, letters and digits only.
    static func words(_ text: String) -> [String] {
        let kept = text.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").map(String.init)
    }

    /// Words Apple's recognizer often hears in place of short button words (the Mac mini check on `say` recordings,
    /// 2026-12-18: "click the sign in button" came back "sign and", "press buy now" came back "by now"). Only the
    /// spoken side is rewritten, and only as a second try that scores a little lower than the words as heard.
    private static let soundAlikes: [String: String] = ["by": "buy", "bye": "buy", "and": "in", "inn": "in",
                                                        "sine": "sign", "know": "no"]

    /// 0…1: how well `name` matches the spoken `target`. With `soundAlikes`, the words as heard or their
    /// sound-alikes (a little lower); `decide` tries sound-alikes only when nothing matched the words as heard.
    static func score(target: String, name: String, soundAlikes useSoundAlikes: Bool = true) -> Double {
        let spoken = words(target).filter { !dropped.contains($0) }
        let named = words(name)
        let heard = score(spoken: spoken, named: named)
        let respelled = spoken.map { soundAlikes[$0] ?? $0 }
        guard useSoundAlikes, respelled != spoken, heard < 1 else { return heard }
        return max(heard, 0.97 * score(spoken: respelled, named: named))
    }

    private static func score(spoken: [String], named: [String]) -> Double {
        guard !spoken.isEmpty, !named.isEmpty else { return 0 }
        // "check out" for "Checkout", "log in" for "Login".
        if spoken.joined() == named.joined() { return spoken.count == named.count ? 1 : 0.95 }
        let spokenText = spoken.joined(separator: " ")
        let namedText = named.joined(separator: " ")
        if spokenText == namedText { return 1 }
        // "sign in" in "Sign in to GitHub": whole words, the shorter the name the better.
        if (" " + namedText + " ").contains(" " + spokenText + " ") {
            return 0.9 - min(0.25, Double(named.count - spoken.count) * 0.03)
        }
        if (" " + spokenText + " ").contains(" " + namedText + " ") { return 0.7 }
        let shared = Set(spoken).intersection(named).count
        guard shared > 0 else { return 0 }
        return 0.65 * Double(shared) / Double(Set(spoken).union(named).count)
    }

    /// With no model, the best of `shortlist` when it is a fair match and not one of two items with the same name
    /// (two on-screen "Next" links: pressing either would be a guess).
    static func fallback(_ target: String, shortlist: [CuePageItem]) -> CuePageItem? {
        guard let best = shortlist.first else { return nil }
        let bestScore = score(target: target, name: best.name)
        guard bestScore >= fallbackScore else { return nil }
        if let runnerUp = shortlist.dropFirst().first {
            if words(runnerUp.name) == words(best.name) { return nil }
            // "by" with "Sort by" and "Buy now": a runner-up only a sound-alike matches, nearly as well, makes it a guess
            // (a final best still asks first, so that one may go ahead).
            if !best.isFinal, score(target: target, name: runnerUp.name, soundAlikes: false) < candidateScore,
               score(target: target, name: runnerUp.name) >= bestScore - 0.04 {
                return nil
            }
        }
        return best
    }

    static func decide(_ target: String, in items: [CuePageItem]) -> Decision {
        // A press keeps its closing "now" ("press buy now"); when no name here has the word, it was just how it was said
        // ("click sign in now").
        let spoken = words(target)
        if spoken.count > 1, spoken.last == "now", !items.contains(where: { words($0.name).contains("now") }) {
            return decide(spoken.dropLast().joined(separator: " "), in: items)
        }
        func ranking(soundAlikes: Bool) -> [(item: CuePageItem, score: Double)] {
            items.map { item in
                (item: item, score: score(target: target, name: item.name, soundAlikes: soundAlikes) + (item.inView ? 0.05 : 0))
            }
            .filter { $0.score >= candidateScore }
            .sorted { $0.score > $1.score }
        }
        // The words as heard rank first ("sign and" is "Sign and send" when that is on the page), so a respelling never
        // outranks a real word match; sound-alikes rank alone only when nothing matched the words as heard.
        let asHeard = ranking(soundAlikes: false)
        let alike = ranking(soundAlikes: true)
        let ranked = asHeard.isEmpty ? alike : asHeard
        guard let best = ranked.first else {
            return .none(Array(items.filter(\.inView).prefix(fallbackSize)))
        }
        // What only the sound-alikes match still competes: "by" is "Sort by" as heard but "Buy now" respelled, so
        // neither is sure and the model sees both (after the words as heard; the no-model fallback takes the first).
        let more = alike.filter { extra in !ranked.contains { $0.item == extra.item } }
        let runnerUp = max(ranked.dropFirst().first?.score ?? 0, more.first?.score ?? 0)
        // Two items with the same name (two "Next" links) are one choice when only one is on screen.
        if best.score >= sureScore, best.score - runnerUp >= 0.04 {
            return .sure(best.item)
        }
        return .unsure((ranked + more).prefix(shortlistSize).map(\.item))
    }
}

/// The scripts Cue runs in the page (Aere's script world, main frame). `callAsyncJavaScript` makes each argument key
/// a variable of its own, so callers pass one key, `args`, holding the script's values (`args.gen`, `args.i`, `args.dir`).
enum CuePageScript {
    /// Read numbers, unique in this run of the app (so two tabs never share one).
    private static var lastGeneration = 0
    static func nextGeneration() -> Int {
        lastGeneration += 1
        return lastGeneration
    }

    /// The visible buttons and links, on-screen ones first; keeps the elements in `globalThis.__aereCue` (Aere's
    /// world only) under read number `args.gen`. Returns JSON `{gen, items: [{i, name, kind, inView, submits, secret,
    /// alert, text, title}]}` (`text`: the element's own text or an input's value, and `title`, each up to 2,000
    /// characters, SEC-H4).
    static let items = #"""
    const MAX = 300, SCAN = 4000;
    const sel = 'a[href],button,input[type=button],input[type=submit],input[type=reset],input[type=image],' +
      'input[type=checkbox],input[type=radio],summary,select,[role=button],[role=link],[role=tab],[role=menuitem],' +
      '[role=menuitemcheckbox],[role=menuitemradio],[role=checkbox],[role=radio],[role=switch],[role=option],' +
      '[role=treeitem]';
    const vw = innerWidth, vh = innerHeight;
    const clean = s => (s || '').replace(/\s+/g, ' ').trim().slice(0, 80);
    const whole = s => (s || '').replace(/\s+/g, ' ').trim().slice(0, 2000);
    const label = el => (el.labels && el.labels.length) ? clean(el.labels[0].innerText) : '';
    function nameOf(el) {
      const aria = clean(el.getAttribute('aria-label')); if (aria) return aria;
      const by = el.getAttribute('aria-labelledby');
      if (by) {
        const t = clean(by.split(/\s+/).map(id => document.getElementById(id)).filter(Boolean)
          .map(n => n.innerText || n.textContent).join(' '));
        if (t) return t;
      }
      if (el.tagName === 'INPUT') {
        if (el.type === 'checkbox' || el.type === 'radio') return label(el);
        return clean(el.value) || clean(el.alt) || label(el);
      }
      if (el.tagName === 'SELECT') return label(el);
      const text = clean(el.innerText); if (text) return text;
      const title = clean(el.title); if (title) return title;
      const img = el.querySelector('img[alt]'); if (img && clean(img.alt)) return clean(img.alt);
      const svg = el.querySelector('svg title'); if (svg) return clean(svg.textContent);
      return '';
    }
    function kindOf(el) {
      const role = el.getAttribute('role');
      if (role) return role.startsWith('menuitem') ? 'menuitem' : role;
      if (el.tagName === 'A') return 'link';
      if (el.tagName === 'SELECT') return 'menu';
      if (el.tagName === 'INPUT' && (el.type === 'checkbox' || el.type === 'radio')) return el.type;
      return 'button';
    }
    const found = [];
    let scanned = 0;
    for (const el of document.querySelectorAll(sel)) {
      if (++scanned > SCAN) break;
      if (el.disabled || el.getAttribute('aria-disabled') === 'true' || el.closest('[aria-hidden="true"],[inert]')) continue;
      const r = el.getBoundingClientRect();
      if (r.width < 2 || r.height < 2) continue;
      const cs = getComputedStyle(el);
      if (cs.visibility === 'hidden' || cs.display === 'none' || Number(cs.opacity) === 0) continue;
      if (el.checkVisibility && !el.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
      const name = nameOf(el);
      if (!name) continue;
      const inView = r.bottom > 0 && r.right > 0 && r.top < vh && r.left < vw;
      const form = el.form || el.closest('form');
      const submits = !!form && ((el.tagName === 'BUTTON' && el.type === 'submit') ||
        (el.tagName === 'INPUT' && (el.type === 'submit' || el.type === 'image')));
      const secret = !!form && !!form.querySelector('input[type=password]');
      const alert = !!el.closest('[role=alertdialog]');
      // A button-like input shows its value; a checkbox's value ("on") and a menu's options aren't its text.
      const shownText = el.tagName === 'INPUT' ? (['button', 'submit', 'reset'].includes(el.type) ? el.value : '')
        : el.tagName === 'SELECT' ? '' : el.innerText;
      // (Nightly review) An image's alt and an icon's svg title are what the person sees too: judged with the tooltip.
      const pictured = [...el.querySelectorAll('img[alt]')].slice(0, 5).map(i => i.alt)
        .concat([...el.querySelectorAll('svg title')].slice(0, 5).map(t => t.textContent));
      const text = whole(shownText), title = whole([el.title].concat(pictured).join(' '));
      found.push({ el, name, kind: kindOf(el), inView, submits, secret, alert, text, title });
    }
    const shown = found.filter(f => f.inView).concat(found.filter(f => !f.inView)).slice(0, MAX);
    const gen = args.gen;
    globalThis.__aereCue = { gen, els: shown.map(f => new WeakRef(f.el)) };
    return JSON.stringify({ gen, items: shown.map((f, i) => ({ i, name: f.name, kind: f.kind, inView: f.inView,
      submits: f.submits, secret: f.secret, alert: f.alert, text: f.text, title: f.title })) });
    """#

    /// Brings item `args.i` of read `args.gen` into view and gives the point to click (CSS pixels in the viewport).
    /// Never clicks by itself: Swift checks the turn is still wanted, then clicks for real. JSON `{ok, x, y}`, or
    /// `{ok:false, why}` with why = stale / gone / covered (something else is where the click would land).
    static let locate = #"""
    const P = globalThis.__aereCue;
    if (!P || P.gen !== args.gen) return JSON.stringify({ ok: false, why: 'stale' });
    const ref = P.els[args.i], el = ref && ref.deref();
    if (!el || !el.isConnected) return JSON.stringify({ ok: false, why: 'gone' });
    el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
    const r = el.getBoundingClientRect();
    if (r.width < 2 || r.height < 2) return JSON.stringify({ ok: false, why: 'gone' });
    const x = Math.max(1, Math.min(innerWidth - 2, r.left + r.width / 2));
    const y = Math.max(1, Math.min(innerHeight - 2, r.top + r.height / 2));
    const hit = document.elementFromPoint(x, y);
    if (hit && (hit === el || el.contains(hit) || hit.contains(el))) return JSON.stringify({ ok: true, x, y });
    return JSON.stringify({ ok: false, why: 'covered' });
    """#

    /// Scrolls the page (or the scrolling box in the middle of it, like a web mail's list) by `args.dir`: down / up
    /// (most of a screen), top / bottom. Smooth unless the person asked for less motion. JSON `{moved, scrollable}`.
    static let scroll = #"""
    const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
    const root = document.scrollingElement || document.documentElement;
    function box(el) {
      for (let n = el; n && n !== document.body && n !== document.documentElement; n = n.parentElement) {
        const s = getComputedStyle(n);
        if (/(auto|scroll|overlay)/.test(s.overflowY) && n.scrollHeight > n.clientHeight + 4) return n;
      }
      return root;
    }
    let target = box(document.elementFromPoint(innerWidth / 2, innerHeight / 2) || document.body);
    if (target !== root && root.scrollHeight > innerHeight + 4 && target.clientHeight < innerHeight / 3) target = root;
    const before = target.scrollTop;
    const page = (target === root ? innerHeight : target.clientHeight) * 0.85;
    const max = Math.max(0, target.scrollHeight - target.clientHeight);
    const wanted = { down: before + page, up: before - page, top: 0, bottom: max }[args.dir];
    const top = Math.max(0, Math.min(max, wanted));
    if (max < 1) return JSON.stringify({ moved: false, scrollable: false });
    target.scrollTo({ top, behavior: reduce ? 'instant' : 'smooth' });
    return JSON.stringify({ moved: Math.abs(top - before) > 1, scrollable: true });
    """#

    /// Decodes `items`' answer.
    static func list(from answer: Any?, tabID: UUID?) -> CuePageList? {
        guard let text = answer as? String, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let generation = object["gen"] as? Int, let raw = object["items"] as? [[String: Any]] else { return nil }
        let items = raw.compactMap { entry -> CuePageItem? in
            guard let index = entry["i"] as? Int, let name = entry["name"] as? String, !name.isEmpty else { return nil }
            return CuePageItem(index: index, name: name, kind: entry["kind"] as? String ?? "button",
                                 inView: entry["inView"] as? Bool ?? false, submitsForm: entry["submits"] as? Bool ?? false,
                                 inPasswordForm: entry["secret"] as? Bool ?? false, inAlert: entry["alert"] as? Bool ?? false,
                                 visibleText: entry["text"] as? String ?? "", title: entry["title"] as? String ?? "")
        }
        return CuePageList(generation: generation, items: items, tabID: tabID)
    }

    static func object(_ answer: Any?) -> [String: Any]? {
        guard let text = answer as? String, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

@MainActor
enum CuePageInput {
    /// A real click (move, press, release) at `point` in the web view's own (flipped) coordinates: the person's own
    /// click, so it counts as theirs (it is: they asked for it).
    static func click(at point: CGPoint, in webView: WKWebView) {
        guard let window = webView.shownWindow else { return }
        let location = webView.convert(point, to: nil)
        let uptime = ProcessInfo.processInfo.systemUptime
        if let moved = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: uptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                          clickCount: 0, pressure: 0) {
            webView.mouseMoved(with: moved)
        }
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.001), (.leftMouseUp, 0.05)] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                 timestamp: uptime + offset, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1,
                                                 pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            if type == .leftMouseDown { webView.mouseDown(with: event) } else { webView.mouseUp(with: event) }
        }
    }
}
