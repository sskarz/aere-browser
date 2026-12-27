//
//  VideoGlow.swift
//  Aere Browser
//
//  YouTube's glow around a video in its dark look ("Ambient mode") more than doubles what the chip uses while a 4K video
//  plays: 1.6 W, 0.8 without it (docs/features/video-power.md). It is two pictures of 110 x 75 pixels, the new one fading
//  in over the old one in 75 steps, under a 40 px blur, and macOS works out the whole blur again for every step.
//
//  The same glow, for about a sixth of that: the new picture is blurred once, small, and fades in here in 25 steps, in one canvas of Aere's own.
//
//  Aere's isolated world, YouTube's main frame only, and nothing of the page is replaced: its pictures are drawn over, its
//  own are hidden and its fade made still. Whatever isn't built as expected is left as YouTube draws it.
//

import Foundation
import WebKit

@MainActor
final class VideoGlow: AerePageFeature {
    static let shared = VideoGlow()

    /// Off with `-aere.video.lightGlow "<false/>"` (to measure one against the other).
    static let key = "aere.video.lightGlow"
    /// Tests: their page stands on this Mac.
    static var hosts: Set<String> = ["www.youtube.com", "youtube.com"]

    /// At launch, before the first web view.
    static func install() { AerePageFeatures.register(shared) }

    func install(in controller: WKUserContentController, for tab: WebKitTab) {}

    func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] {
        guard let host = url?.host()?.lowercased(), Self.hosts.contains(host),
              UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true else { return [] }
        return [WKUserScript(source: Self.source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: AerePageScript.world)]
    }

    static let source = AerePageScript.compact(#"""
    (() => {
      if (window.__aereGlow) { return; }
      /// `drawn`: how many steps were painted (tests).
      const state = window.__aereGlow = { glow: null, drawn: 0, failed: '' };
      /// YouTube takes 75. Its pictures are never brighter than 111 of 255 and blurred, so one of 25 changes a colour by
      /// four levels at the very most, mostly by less than one.
      const STEPS = 25;
      let timer = 0, until = 0, ended = 0;

      // ---- The glow in the page
      /// The box with the blur, and in it the old picture and over it the new one.
      const find = () => {
        const root = document.getElementById('cinematics');
        const pair = root ? root.querySelectorAll('canvas') : [];
        if (pair.length !== 2 || pair[0].parentElement !== pair[1].parentElement) { return null; }
        const [under, over] = pair, box = under.parentElement;
        const blur = /^blur\(([\d.]+)px\)$/.exec(getComputedStyle(box).filter);
        const fits = under.width === over.width && under.height === over.height && over.width * over.height > 0 && over.width * over.height <= 40000;
        return blur && fits && box.clientWidth && box.clientHeight ? { box, under, over, radius: +blur[1] } : null;
      };
      /// The fade that brings the new picture in; the last one, should a jump in the video have started another.
      const fadeOf = (over) => over.getAnimations().findLast((a) => {
        const time = a.effect && a.effect.getComputedTiming();
        return time && a.playState === 'running' && time.iterations === 1 && Number.isFinite(time.duration) && time.duration > 0
          && a.effect.getKeyframes().every((key) => 'opacity' in key);
      });
      const isPlaying = () => [...document.querySelectorAll('video')].some((v) => !v.paused && !v.ended);
      /// The miniplayer hides everything but the video, and in full screen it can lie over all of it.
      const isSeen = (canvas) => getComputedStyle(canvas).visibility !== 'hidden' && ![...document.querySelectorAll('video')].some((v) => {
        const r = v.getBoundingClientRect();
        return r.left <= 0 && r.top <= 0 && r.right >= innerWidth && r.bottom >= innerHeight;
      });

      // ---- Pictures
      // Only ever drawn, never read: YouTube paints the glow from preview pictures of another site, which locks its canvases.
      const sheet = (w, h) => {
        const canvas = document.createElement('canvas');
        canvas.width = w; canvas.height = h;
        return canvas.getContext('2d');
      };
      const put = (pen, canvas, alpha = 1, x = 0, y = 0, how = 'lighter') => {
        pen.globalCompositeOperation = how; pen.globalAlpha = alpha;
        pen.drawImage(canvas, x, y);
      };
      /// Alpha has 255 levels: two shares that aren't whole ones would add up to more or less than the picture.
      const share = (part) => Math.round(part * 255) / 255;
      /// A blur is a picture laid over itself, half and half, moved a little further each time: six times come close to a
      /// Gauss curve. How far, for a blur of `sigma` pixels.
      const moves = (sigma) => [1, 2, 3, 4, 5, 5].map((far) => far * sigma / Math.sqrt(20));
      const sum = (all) => all.reduce((a, b) => a + b, 0);
      /// The canvas blurred as the box would be, with room around it for what the blur spreads.
      const blurred = (canvas, size) => {
        let from = sheet(size.W, size.H), to = sheet(size.W, size.H);
        put(from, canvas, 1, size.padX - sum(size.across) / 2, size.padY - sum(size.down) / 2);
        for (const [x, y] of [...size.across.map((far) => [far, 0]), ...size.down.map((far) => [0, far])]) {
          put(to, from.canvas, share(0.5), 0, 0, 'copy');
          put(to, from.canvas, 1 - share(0.5), x, y);
          [from, to] = [to, from];
        }
        return from.canvas;
      };
      const paint = (glow, picture, over = null, part = 0) => {
        put(glow.pen, picture, 1 - share(part), 0, 0, 'copy');
        if (over) { put(glow.pen, over, share(part)); }
        state.drawn++;
      };
      const shown = (glow) => { const copy = sheet(glow.size.W, glow.size.H); put(copy, glow.canvas); return copy.canvas; };

      // ---- Aere's canvas
      const measure = (glow) => {
        const w = glow.over.width, h = glow.over.height;
        const across = moves(glow.radius * w / glow.box.clientWidth), down = moves(glow.radius * h / glow.box.clientHeight);
        const padX = Math.ceil(sum(across) / 2) + 1, padY = Math.ceil(sum(down) / 2) + 1, W = w + 2 * padX, H = h + 2 * padY;
        glow.size = { w, h, across, down, padX, padY, W, H };
        glow.wide = glow.box.clientWidth; glow.high = glow.box.clientHeight;
        const canvas = glow.canvas;
        canvas.width = W; canvas.height = H;
        // PageLook goes by the width of YouTube's own.
        canvas.aereShare = w / W;
        canvas.style.cssText = 'position:absolute;pointer-events:none;left:' + (-100 * padX / w) + '%;top:' + (-100 * padY / h) + '%;width:'
          + (100 * W / w) + '%;height:' + (100 * H / h) + '%';
      };
      const takeOver = (glow) => {
        glow.canvas = document.createElement('canvas');
        glow.canvas.setAttribute('aria-hidden', 'true');
        glow.pen = glow.canvas.getContext('2d');
        measure(glow);
        paint(glow, blurred(glow.under, glow.size));
        glow.before = [glow.box, glow.under, glow.over].map((el) => {
          const name = el === glow.box ? 'filter' : 'visibility';
          return { el, name, value: el.style.getPropertyValue(name), priority: el.style.getPropertyPriority(name) };
        });
        glow.box.append(glow.canvas);
        glow.box.style.setProperty('filter', 'none', 'important');
        glow.under.style.setProperty('visibility', 'hidden', 'important');
        glow.over.style.setProperty('visibility', 'hidden', 'important');
        sizes.observe(glow.box);
        state.glow = glow;
      };
      /// YouTube built it anew, styled it again or took it away: its own shows until the next fade.
      const letGo = () => {
        const glow = state.glow;
        state.glow = null;
        sizes.disconnect();
        glow.canvas.remove();
        if (glow.fade) { glow.fade.animation.effect.updateTiming({ easing: glow.fade.easing }); }
        for (const { el, name, value, priority } of glow.before) {
          if (el.style.getPropertyValue(name) === (name === 'filter' ? 'none' : 'hidden')) { el.style.setProperty(name, value, priority); }
        }
      };
      const holds = (glow) => glow.box.isConnected && glow.canvas.parentElement === glow.box && glow.over.parentElement === glow.box
        && glow.under.parentElement === glow.box && glow.over.width === glow.size.w && glow.over.height === glow.size.h
        && glow.box.style.getPropertyValue('filter') === 'none'
        && [glow.under, glow.over].every((canvas) => canvas.style.getPropertyValue('visibility') === 'hidden')
        && (glow.fade || [glow.under, glow.over].some((canvas) => +getComputedStyle(canvas).opacity > 0));

      // ---- A fade
      const begin = (glow, animation) => {
        // The last step of a fade can come after the next one has begun: then its picture is whole all the same.
        const done = glow.fade && glow.fade.animation.playState === 'finished' && !glow.missed;
        const from = done ? glow.fade.to : glow.missed ? blurred(glow.under, glow.size) : shown(glow), to = blurred(glow.over, glow.size), { easing, duration } = animation.effect.getComputedTiming();
        const theirs = +(/^steps\((\d+)/.exec(easing) || [])[1] || STEPS;
        glow.missed = false;
        glow.fade = { animation, easing, from, to, step: 0, steps: Math.min(STEPS, theirs), length: duration };
        // Nobody sees YouTube's own any more: without steps it asks for no frames.
        animation.effect.updateTiming({ easing: 'steps(1)' });
      };
      /// Paints the step that is due; how long until the next one, in ms (0: the fade is over or held).
      const go = (glow) => {
        const { animation, from, to, steps, length } = glow.fade, held = animation.playState === 'paused';
        const at = held || animation.playState === 'running' ? Math.min(length, animation.currentTime || 0) : length;
        const step = Math.floor(at / length * steps);
        if (step !== glow.fade.step) {
          glow.fade.step = step;
          if (step === steps) { paint(glow, to); } else { paint(glow, from, to, step / steps); }
        }
        if (at >= length) { glow.fade = null; ended = performance.now(); return 0; }
        return held ? 0 : Math.max(16, (steps ? Math.min(length, (step + 1) / steps * length) : length) - at + 1);
      };

      const turn = () => {
        if (state.glow && !holds(state.glow)) { letGo(); }
        const found = state.glow || find(), waits = performance.now() < until, playing = isPlaying();
        if (!found) { return waits ? 250 : playing ? 1000 : 0; }
        if (!found.box.clientWidth) { found.missed = true; return playing ? 1000 : 0; }
        const animation = fadeOf(found.over);
        if (animation && !(found.fade && found.fade.animation === animation)) {
          if (!state.glow) { takeOver(found); }
          begin(found, animation);
        }
        if (state.glow && (found.wide !== found.box.clientWidth || found.high !== found.box.clientHeight)) {
          // Another size of the player: the blur stays as wide on the page as it was.
          measure(found);
          const to = blurred(found.over, found.size);
          if (found.fade) { Object.assign(found.fade, { from: to, to, steps: 0, step: 0 }); }
          paint(found, to);
        }
        if (state.glow && !isSeen(found.canvas)) { found.missed = true; return playing ? 500 : 0; }
        if (state.glow && found.missed) {
          // Seen again: the current colours at once, not only with the next fade.
          found.missed = false;
          if (!found.fade || !['running', 'paused'].includes(found.fade.animation.playState)) { found.fade = null; paint(found, blurred(found.over, found.size)); }
        }
        // Not longer than half a second: a jump in the video starts another fade.
        const next = found.fade ? go(found) : 0;
        if (next) { return Math.min(500, next); }
        if (state.glow && !playing && waits && performance.now() - ended > 1000) {
          // A new picture without a fade: a jump while the video stands.
          ended = performance.now();
          paint(found, blurred(found.over, found.size));
        }
        if (playing) { return performance.now() - ended < 750 ? 50 : 250; }
        return waits ? 250 : 0;
      };
      const run = () => {
        timer = 0;
        if (document.hidden && state.glow) { state.glow.missed = true; }
        if (document.hidden || state.failed) { return; }
        try {
          const next = turn();
          if (next) { timer = setTimeout(run, next); }
        } catch (error) {
          state.failed = String(error);
          if (state.glow) { letGo(); }
        }
      };
      const wake = () => {
        until = performance.now() + 10000;
        clearTimeout(timer);
        timer = setTimeout(run, 0);
      };
      let sizing = 0;
      const sizes = new ResizeObserver(() => { sizing = sizing || setTimeout(() => { sizing = 0; wake(); }, 150); });
      for (const name of ['playing', 'seeked', 'loadeddata']) { document.addEventListener(name, wake, true); }
      document.addEventListener('visibilitychange', wake);
      addEventListener('resize', wake);
      addEventListener('pageshow', wake);
    })();
    """#)
}
