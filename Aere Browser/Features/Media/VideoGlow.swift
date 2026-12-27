//
//  VideoGlow.swift
//  Aere Browser
//
//  YouTube's glow around a video in its dark look ("Ambient mode") more than doubles what the chip uses while a 4K video
//  plays: 1.50 W, 0.69 without it (docs/features/video-power.md). It is two pictures of 110 x 75 pixels, the new one fading
//  in over the old one in 75 steps, under a 40 px blur, and macOS works out the whole blur again for every step.
//
//  The same glow, cheaper: the new picture is blurred once, small, and blended here, in one canvas of Aere's own. A step is
//  drawn only when a colour would change by about one level of 255, never more often than YouTube's own steps. In a quiet
//  scene that is a few in five seconds.
//
//  Aere's isolated world, YouTube's main frame only, and nothing of the page is replaced: its pictures are read, its own are
//  hidden and its fade made still. Whatever isn't built as expected is left as YouTube draws it.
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
      const STEPS = 75;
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

      // ---- Pictures: four floats a pixel, colours times their alpha, 0...255
      const pen = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
      const read = (canvas) => {
        if (pen.canvas.width !== canvas.width || pen.canvas.height !== canvas.height) { pen.canvas.width = canvas.width; pen.canvas.height = canvas.height; }
        pen.clearRect(0, 0, canvas.width, canvas.height);
        pen.drawImage(canvas, 0, 0);
        return pen.getImageData(0, 0, canvas.width, canvas.height).data;
      };
      const weights = (sigma) => {
        const reach = Math.ceil(3 * sigma), all = [];
        for (let i = -reach; i <= reach; i++) { all.push(Math.exp(-i * i / (2 * sigma * sigma))); }
        const sum = all.reduce((a, b) => a + b, 0);
        return all.map((w) => w / sum);
      };
      /// `raw` blurred as the box would be, with room around it for what the blur spreads.
      const blurred = (raw, size) => {
        const { w, h, padX, padY, across, down } = size, W = w + 2 * padX, H = h + 2 * padY;
        const rows = new Float32Array(W * h * 4), out = new Float32Array(W * H * 4);
        for (let y = 0; y < h; y++) {
          for (let x = 0; x < w; x++) {
            const from = (y * w + x) * 4, alpha = raw[from + 3] / 255;
            for (let i = 0; i < across.length; i++) {
              const to = (y * W + x + i) * 4, k = across[i];
              rows[to] += raw[from] * alpha * k; rows[to + 1] += raw[from + 1] * alpha * k;
              rows[to + 2] += raw[from + 2] * alpha * k; rows[to + 3] += raw[from + 3] * k;
            }
          }
          for (let i = 0; i < down.length; i++) {
            const k = down[i], from = y * W * 4, to = (y + i) * W * 4;
            for (let n = 0; n < W * 4; n++) { out[to + n] += rows[from + n] * k; }
          }
        }
        return out;
      };
      /// The largest change of any colour, in levels of 255.
      const distance = (a, b) => {
        let most = 0;
        for (let n = 0; n < a.length; n++) { const d = Math.abs(a[n] - b[n]); if (d > most) { most = d; } }
        return most;
      };
      const blend = (a, b, part) => {
        const out = new Float32Array(a.length);
        for (let n = 0; n < a.length; n++) { out[n] = a[n] + (b[n] - a[n]) * part; }
        return out;
      };
      const paint = (glow, picture) => {
        const image = glow.image, data = image.data;
        for (let n = 0; n < data.length; n += 4) {
          const alpha = picture[n + 3], up = alpha > 0 ? 255 / alpha : 0;
          data[n] = picture[n] * up; data[n + 1] = picture[n + 1] * up; data[n + 2] = picture[n + 2] * up; data[n + 3] = alpha;
        }
        glow.pen.putImageData(image, 0, 0);
        glow.shown = picture;
        state.drawn++;
      };

      // ---- Aere's canvas
      const measure = (glow) => {
        const w = glow.over.width, h = glow.over.height;
        const across = weights(glow.radius * w / glow.box.clientWidth), down = weights(glow.radius * h / glow.box.clientHeight);
        const padX = (across.length - 1) / 2, padY = (down.length - 1) / 2;
        glow.size = { w, h, across, down, padX, padY };
        glow.wide = glow.box.clientWidth; glow.high = glow.box.clientHeight;
        const canvas = glow.canvas;
        canvas.width = w + 2 * padX; canvas.height = h + 2 * padY;
        // PageLook goes by the width of YouTube's own.
        canvas.aereShare = w / canvas.width;
        canvas.style.cssText = 'position:absolute;pointer-events:none;left:' + (-100 * padX / w) + '%;top:' + (-100 * padY / h) + '%;width:'
          + (100 * canvas.width / w) + '%;height:' + (100 * canvas.height / h) + '%';
        glow.image = glow.pen.createImageData(canvas.width, canvas.height);
      };
      const takeOver = (glow) => {
        glow.canvas = document.createElement('canvas');
        glow.canvas.setAttribute('aria-hidden', 'true');
        glow.pen = glow.canvas.getContext('2d');
        measure(glow);
        glow.raw = read(glow.under);
        paint(glow, blurred(glow.raw, glow.size));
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
        && glow.box.style.getPropertyValue('filter') === 'none' && glow.over.style.getPropertyValue('visibility') === 'hidden'
        && (glow.fade || [glow.under, glow.over].some((canvas) => +getComputedStyle(canvas).opacity > 0));

      // ---- A fade
      const begin = (glow, animation) => {
        const raw = read(glow.over), from = glow.shown, to = blurred(raw, glow.size), { easing, duration } = animation.effect.getComputedTiming();
        glow.raw = raw;
        glow.fade = { animation, easing, from, to, step: 0, steps: Math.min(STEPS, Math.ceil(distance(from, to))), length: duration };
        // Nobody sees YouTube's own any more: without steps it asks for no frames.
        animation.effect.updateTiming({ easing: 'steps(1)' });
      };
      /// Paints the step that is due; how long until the next one, in ms (0: the fade is over or held).
      const go = (glow) => {
        const { animation, from, to, steps, length } = glow.fade, held = animation.playState === 'paused';
        const at = held || animation.playState === 'running' ? Math.min(length, animation.currentTime || 0) : length;
        const step = Math.floor(at / length * steps);
        if (step !== glow.fade.step) { glow.fade.step = step; paint(glow, step === steps ? to : blend(from, to, step / steps)); }
        if (at >= length) { glow.fade = null; ended = performance.now(); return 0; }
        return held ? 0 : Math.max(16, (steps ? Math.min(length, (step + 1) / steps * length) : length) - at + 1);
      };

      const turn = () => {
        if (state.glow && !holds(state.glow)) { letGo(); }
        const found = state.glow || find(), waits = performance.now() < until, playing = isPlaying();
        if (!found) { return waits ? 250 : playing ? 1000 : 0; }
        if (!found.box.clientWidth) { return playing ? 1000 : 0; }
        const animation = fadeOf(found.over);
        if (animation && !(found.fade && found.fade.animation === animation)) {
          if (!state.glow) { takeOver(found); }
          begin(found, animation);
        }
        if (state.glow && (found.wide !== found.box.clientWidth || found.high !== found.box.clientHeight)) {
          // Another size of the player: the blur stays as wide on the page as it was.
          measure(found);
          const to = blurred(found.raw, found.size);
          if (found.fade) { Object.assign(found.fade, { from: to, to, steps: 0, step: 0 }); }
          paint(found, to);
        }
        // The miniplayer hides everything but the video: nothing to paint for.
        if (state.glow && getComputedStyle(found.canvas).visibility === 'hidden') { return playing ? 500 : 0; }
        // Not longer than half a second: a jump in the video starts another fade.
        const next = found.fade ? go(found) : 0;
        if (next) { return Math.min(500, next); }
        if (state.glow && !found.fade && performance.now() - ended > 1000) {
          // A new picture without a fade: a jump while the video stands.
          ended = performance.now() - 750;
          const raw = read(found.over);
          if (raw.some((v, n) => v !== found.raw[n])) { found.raw = raw; paint(found, blurred(raw, found.size)); }
        }
        if (playing) { return performance.now() - ended < 750 ? 50 : 250; }
        return waits ? 250 : 0;
      };
      const run = () => {
        timer = 0;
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
        until = performance.now() + 3000;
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
