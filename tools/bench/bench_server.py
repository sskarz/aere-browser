#!/usr/bin/env python3 -I
"""Local page server for the cross-browser benchmark (tools/bench/bench.py).

Serves a fixed, generated page set on 127.0.0.1 and records what pages report through /beacon as JSON lines.
Nothing is fetched from the internet. Pages:

  /launch?b=<browser>&run=<n>      first paint marker for cold start (reports timeOrigin + first-contentful-paint)
  /article?i=<n>&b=…               a news-style article: ~1,500 DOM nodes, CSS, inline SVG figures, a little script
  /app?i=<n>&b=…                   a web-app-style page: a 400-row table rendered by script, a clock ticking every
                                    second and a 250 ms "live" counter (the timers real sites keep running)
  /workload?b=…&run=<n>            a JS + DOM workload (DOM build, style/layout, JSON, regex, sort, canvas), run
                                    5 times; reports per-test medians
  /frames?n=20&rounds=6&b=…        an iframe-heavy page (M17 pass 2): adds n iframes (half same-origin, half
                                    cross-origin through "localhost"), waits for every load, removes them, repeats;
                                    reports the median round (first round dropped) — what per-frame work costs
  /raf?seconds=4&b=…               (M17 pass 2) counts requestAnimationFrame callbacks for N seconds (after 1 s) and
                                    reports the rate in Hz, then the scroll steps per second of a smooth scroll
  /anim?b=…                        (M17 pass 2) an animation-heavy page: 60 boxes with CSS transform animations and a
                                    canvas redrawn every requestAnimationFrame (frame-rate-bound rendering cost)
  /frame?k=<n>                     one small embedded document (text, a link, a little script), like a widget
  /beacon (POST)                   appends the JSON body (+ server time) to the results file

Usage: bench_server.py <port> <results.jsonl>
"""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1])
RESULTS = sys.argv[2]

BEACON_JS = """
<script>
function aereBenchReport(kind, extra) {
  const q = new URLSearchParams(location.search);
  const body = Object.assign({kind, b: q.get('b'), run: q.get('run'), i: q.get('i'),
                               timeOrigin: performance.timeOrigin, ua: navigator.userAgent}, extra || {});
  const blob = new Blob([JSON.stringify(body)], {type: 'text/plain'});
  if (!navigator.sendBeacon('/beacon', blob)) { fetch('/beacon', {method: 'POST', body: JSON.stringify(body)}); }
}
function aereBenchPaint(kind) {
  const report = () => {
    const nav = performance.getEntriesByType('navigation')[0];
    const fcp = performance.getEntriesByName('first-contentful-paint')[0];
    aereBenchReport(kind, {fcp: fcp ? fcp.startTime : null,
                           domContentLoaded: nav ? nav.domContentLoadedEventEnd : null,
                           load: nav ? nav.loadEventEnd : null,
                           paintedAt: performance.timeOrigin + (fcp ? fcp.startTime : performance.now())});
  };
  addEventListener('load', () => setTimeout(report, 50));
}
</script>
"""

WORDS = ("browser window space sidebar tab memory energy paper ink scribble render layout frame process network "
         "cache cookie profile split peek arc zen safari chrome webkit javascript style paint scroll timer").split()


def lorem(seed, n):
    out, x = [], seed * 2654435761 % 2**32
    for _ in range(n):
        x = (x * 1103515245 + 12345) % 2**31
        out.append(WORDS[x % len(WORDS)])
    return " ".join(out).capitalize() + "."


def svg_figure(seed):
    shapes = []
    for k in range(24):
        x, y, r = (seed * 37 + k * 53) % 600, (seed * 17 + k * 29) % 300, 8 + (k * 7) % 40
        shapes.append(f'<circle cx="{x}" cy="{y}" r="{r}" fill="hsl({(seed * 40 + k * 15) % 360},60%,60%)"/>')
    return f'<svg viewBox="0 0 600 300" width="600" height="300">{"".join(shapes)}</svg>'


def article(i):
    sections = []
    for s in range(12):
        paras = "".join(f"<p>{lorem(i * 100 + s * 10 + p, 70)}</p>" for p in range(6))
        items = "".join(f"<li><a href='#s{s}-{k}'>{lorem(i + s + k, 5)}</a></li>" for k in range(8))
        sections.append(f"<section id='s{s}'><h2>{lorem(i + s, 6)}</h2><figure>{svg_figure(i + s)}"
                        f"<figcaption>{lorem(s, 9)}</figcaption></figure>{paras}<ul>{items}</ul></section>")
    nav = "".join(f"<a href='/article?i={k}'>Story {k}</a> " for k in range(30))
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Article {i}</title>
<style>
body {{ font: 16px/1.5 -apple-system, sans-serif; margin: 0; color: #222; background: #fafaf7; }}
header {{ position: sticky; top: 0; background: #fff; border-bottom: 1px solid #ddd; padding: 8px 24px; }}
main {{ max-width: 760px; margin: 0 auto; padding: 24px; }}
section {{ margin-bottom: 48px; }} figure {{ margin: 16px 0; }} svg {{ max-width: 100%; height: auto; }}
aside {{ position: fixed; right: 16px; bottom: 16px; width: 220px; padding: 12px; background: #fff;
         box-shadow: 0 2px 8px rgba(0,0,0,.15); }}
</style>{BEACON_JS}</head><body>
<header><strong>The Daily Bench</strong> <nav>{nav}</nav></header>
<main><h1>{lorem(i, 9)}</h1>{''.join(sections)}</main>
<aside id="related">Related: {lorem(i + 7, 12)}</aside>
<script>
aereBenchPaint('article');
// A little of what news pages do after load: read sizes, add a reading-progress bar.
const bar = document.createElement('div');
bar.style.cssText = 'position:fixed;top:0;left:0;height:3px;background:#c33;width:0';
document.body.appendChild(bar);
addEventListener('scroll', () => {{
  const h = document.documentElement.scrollHeight - innerHeight;
  bar.style.width = (100 * scrollY / Math.max(1, h)) + '%';
}}, {{passive: true}});
</script></body></html>"""


def app_page(i):
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>App {i}</title>
<style>
body {{ font: 13px -apple-system, sans-serif; margin: 0; display: grid; grid-template-columns: 220px 1fr; }}
nav {{ background: #f2f2f2; height: 100vh; padding: 12px; }} table {{ border-collapse: collapse; width: 100%; }}
td, th {{ border-bottom: 1px solid #eee; padding: 4px 8px; text-align: left; }} .up {{ color: #080; }}
.down {{ color: #a00; }}
</style>{BEACON_JS}</head><body>
<nav><h3>Dashboard {i}</h3><div id="clock"></div><div id="live"></div></nav>
<main><table><thead><tr><th>#</th><th>Name</th><th>Value</th><th>Change</th></tr></thead><tbody id="rows"></tbody></table></main>
<script>
const rows = document.getElementById('rows');
let seed = {i} * 9301 + 49297;
const rnd = () => (seed = (seed * 9301 + 49297) % 233280) / 233280;
const data = Array.from({{length: 400}}, (_, k) => ({{k, name: 'Item ' + k, value: rnd() * 1000}}));
function render() {{
  const frag = document.createDocumentFragment();
  for (const d of data) {{
    const tr = document.createElement('tr');
    const change = (rnd() - 0.5) * 10;
    tr.innerHTML = `<td>${{d.k}}</td><td>${{d.name}}</td><td>${{d.value.toFixed(2)}}</td>` +
                   `<td class="${{change >= 0 ? 'up' : 'down'}}">${{change.toFixed(2)}}%</td>`;
    frag.appendChild(tr);
  }}
  rows.replaceChildren(frag);
}}
render();
setInterval(() => {{ document.getElementById('clock').textContent = new Date().toLocaleTimeString(); }}, 1000);
let n = 0;
setInterval(() => {{ document.getElementById('live').textContent = 'live ' + (++n); }}, 250);
aereBenchPaint('app');
</script></body></html>"""


def launch_page():
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Launch</title>{BEACON_JS}</head>
<body style="font: 32px -apple-system, sans-serif; padding: 40px"><h1>Bench launch page</h1>
<p>{lorem(1, 40)}</p><script>aereBenchPaint('launch');</script></body></html>"""


WORKLOAD = """<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Workload</title>
__BEACON__</head><body><div id="stage"></div><canvas id="cv" width="800" height="400"></canvas>
<script>
const stage = document.getElementById('stage');
const tests = {
  domBuild() {                       // build and remove a 5,000-node list, as a todo app or feed does
    const ul = document.createElement('ul');
    for (let k = 0; k < 5000; k++) {
      const li = document.createElement('li'); li.className = 'item ' + (k % 3 ? 'a' : 'b');
      li.textContent = 'Todo item ' + k; ul.appendChild(li);
    }
    stage.appendChild(ul); stage.removeChild(ul);
  },
  styleLayout() {                    // interleaved style writes and layout reads (forced layouts)
    const box = document.createElement('div'); stage.appendChild(box);
    let total = 0;
    for (let k = 0; k < 400; k++) {
      box.style.width = (100 + k % 300) + 'px'; box.style.padding = (k % 7) + 'px';
      total += box.offsetHeight + box.getBoundingClientRect().width;
    }
    stage.removeChild(box); return total;
  },
  json() {                           // API-response-sized JSON round trips
    const obj = {items: Array.from({length: 2000}, (_, k) => ({id: k, name: 'name' + k, tags: ['a', 'b', k % 9],
                                                                nested: {x: k * 1.5, ok: k % 2 === 0}}))};
    let n = 0; for (let k = 0; k < 10; k++) { n += JSON.parse(JSON.stringify(obj)).items.length; } return n;
  },
  regex() {                          // text processing
    const text = ('The quick brown fox jumps over 13 lazy dogs at https://example.com/path?q=42. ').repeat(4000);
    return (text.match(/https?:\\/\\/[^\\s]+/g) || []).length + text.replace(/\\b(\\w)(\\w*)/g, (m, a, b) => a.toUpperCase() + b).length;
  },
  sort() {                           // numbers and strings
    const nums = Array.from({length: 200000}, (_, k) => (k * 2654435761) % 1000003);
    const strs = nums.slice(0, 50000).map(String);
    nums.sort((a, b) => a - b); strs.sort(); return nums[0] + strs.length;
  },
  canvas() {                         // 2D drawing
    const ctx = document.getElementById('cv').getContext('2d');
    for (let k = 0; k < 4000; k++) {
      ctx.fillStyle = `hsl(${k % 360},70%,50%)`; ctx.beginPath();
      ctx.arc((k * 37) % 800, (k * 17) % 400, 3 + k % 9, 0, Math.PI * 2); ctx.fill();
    }
    return ctx.getImageData(0, 0, 1, 1).data[0];
  }
};
const median = (a) => { const s = [...a].sort((x, y) => x - y); return s[Math.floor(s.length / 2)]; };
async function run() {
  const results = {};
  for (const name of Object.keys(tests)) results[name] = [];
  for (let round = 0; round < 6; round++) {
    for (const [name, fn] of Object.entries(tests)) {
      const t0 = performance.now(); fn(); const t1 = performance.now();
      if (round > 0) results[name].push(t1 - t0);          // round 0 warms up
      await new Promise((r) => setTimeout(r, 0));
    }
  }
  const medians = {}; let total = 0;
  for (const [name, times] of Object.entries(results)) { medians[name] = median(times); total += medians[name]; }
  aereBenchReport('workload', {medians, total, visible: document.visibilityState});
  document.title = 'Workload done';
}
addEventListener('load', () => setTimeout(run, 300));
</script></body></html>"""


def frames_page(n, rounds):
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Frames</title>{BEACON_JS}
<style>iframe {{ width: 300px; height: 120px; border: 1px solid #ccc; margin: 4px; }}</style></head><body>
<h1>Frames</h1><div id="stage"></div>
<script>
const stage = document.getElementById('stage');
const cross = 'http://localhost:' + location.port;
function round(k) {{
  return new Promise((resolve) => {{
    let left = {n};
    const t0 = performance.now();
    for (let i = 0; i < {n}; i++) {{
      const f = document.createElement('iframe');
      f.onload = () => {{ if (--left === 0) resolve(performance.now() - t0); }};
      f.src = (i % 2 ? cross : '') + '/frame?k=' + (k * 100 + i);
      stage.appendChild(f);
    }}
  }});
}}
async function run() {{
  const times = [];
  for (let k = 0; k < {rounds}; k++) {{
    times.push(await round(k));
    await new Promise((r) => setTimeout(r, 100));
    stage.replaceChildren();
    await new Promise((r) => setTimeout(r, 100));
  }}
  const kept = times.slice(1).sort((a, b) => a - b);
  aereBenchReport('frames', {{roundMs: kept[Math.floor(kept.length / 2)], rounds: times, frames: {n}}});
  document.title = 'Frames done';
}}
addEventListener('load', () => setTimeout(run, 300));
</script></body></html>"""


def raf_page(seconds):
    filler = "".join(f"<p>{lorem(k, 60)}</p>" for k in range(150))
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>rAF</title>{BEACON_JS}
<style>body {{ font: 15px/1.5 -apple-system, sans-serif; margin: 0 auto; max-width: 720px; }}</style></head><body>
<h1>Frame rate</h1>{filler}
<script>
function count(ms) {{
  return new Promise((resolve) => {{
    let n = 0, first = null, last = null;
    function tick(t) {{
      if (first === null) first = t;
      last = t; n++;
      if (t - first < ms) requestAnimationFrame(tick); else resolve({{frames: n - 1, ms: last - first}});
    }}
    requestAnimationFrame(tick);
  }});
}}
// A programmatic smooth scroll: scroll events per second between the first and the last one (one per rendering
// update while the position changes). Trackpad scrolling is done by WebKit's UI-side scrolling tree and isn't seen here.
function scrollSteps(ms) {{
  return new Promise((resolve) => {{
    const times = [];
    const onScroll = () => times.push(performance.now());
    addEventListener('scroll', onScroll, {{passive: true}});
    scrollTo({{top: 4000, behavior: 'smooth'}});
    setTimeout(() => {{
      removeEventListener('scroll', onScroll);
      const span = times.length > 1 ? times[times.length - 1] - times[0] : 0;
      resolve(span > 0 ? 1000 * (times.length - 1) / span : null);
    }}, ms);
  }});
}}
addEventListener('load', () => setTimeout(async () => {{
  await count(1000);
  const r = await count({seconds} * 1000);
  const scroll = await scrollSteps(2500);
  aereBenchReport('raf', {{hz: 1000 * r.frames / r.ms, frames: r.frames, ms: r.ms, scrollStepsPerSec: scroll,
                          visible: document.visibilityState}});
  document.title = 'rAF ' + Math.round(1000 * r.frames / r.ms);
}}, 300));
</script></body></html>"""


def anim_page():
    boxes = "".join(f'<div class="b" style="left:{(k % 10) * 90 + 10}px;top:{(k // 10) * 90 + 120}px;'
                    f'animation-delay:-{k * 0.13:.2f}s;background:hsl({k * 6},60%,60%)"></div>' for k in range(60))
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Animation</title>{BEACON_JS}
<style>
body {{ margin: 0; font: 13px -apple-system, sans-serif; }}
.b {{ position: absolute; width: 60px; height: 60px; border-radius: 12px; animation: spin 2s linear infinite; }}
@keyframes spin {{ from {{ transform: rotate(0) scale(1); }} 50% {{ transform: rotate(180deg) scale(.6); }}
                   to {{ transform: rotate(360deg) scale(1); }} }}
canvas {{ position: absolute; left: 10px; top: 10px; }}
</style></head><body>{boxes}<canvas id="cv" width="900" height="100"></canvas>
<script>
const ctx = document.getElementById('cv').getContext('2d');
function draw(t) {{
  ctx.clearRect(0, 0, 900, 100);
  for (let k = 0; k < 40; k++) {{
    ctx.fillStyle = `hsl(${{(k * 9 + t / 10) % 360}},70%,50%)`;
    ctx.beginPath(); ctx.arc((k * 23 + t / 5) % 900, 50 + 35 * Math.sin(t / 300 + k), 8, 0, Math.PI * 2); ctx.fill();
  }}
  requestAnimationFrame(draw);
}}
requestAnimationFrame(draw);
aereBenchPaint('anim');
</script></body></html>"""


def frame_page(k):
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Frame {k}</title>
<style>body {{ font: 12px -apple-system, sans-serif; margin: 6px; }}</style></head><body>
<strong>Widget {k}</strong><p>{lorem(k, 18)}</p><a href="/frame?k={k + 1}">More</a>
<script>document.body.dataset.ready = String(document.querySelectorAll('p').length);</script></body></html>"""


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def send_html(self, html):
        data = html.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        url = urlparse(self.path)
        q = parse_qs(url.query)
        i = int(q.get("i", ["0"])[0] or 0)
        if url.path == "/launch":
            self.send_html(launch_page())
        elif url.path == "/article":
            self.send_html(article(i))
        elif url.path == "/app":
            self.send_html(app_page(i))
        elif url.path == "/workload":
            self.send_html(WORKLOAD.replace("__BEACON__", BEACON_JS))
        elif url.path == "/frames":
            self.send_html(frames_page(min(int(q.get("n", ["20"])[0]), 200), min(int(q.get("rounds", ["6"])[0]), 50)))
        elif url.path == "/raf":
            self.send_html(raf_page(min(max(int(q.get("seconds", ["4"])[0] or 4), 1), 30)))
        elif url.path == "/anim":
            self.send_html(anim_page())
        elif url.path == "/frame":
            self.send_html(frame_page(int(q.get("k", ["0"])[0] or 0)))
        elif url.path == "/favicon.ico":
            self.send_response(204)
            self.end_headers()
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        length = min(int(self.headers.get("Content-Length", "0")), 1_000_000)
        body = self.rfile.read(length)
        try:
            record = json.loads(body)
        except ValueError:
            record = {"raw": body[:200].decode(errors="replace")}
        record["serverTime"] = time.time()
        with open(RESULTS, "a") as f:
            f.write(json.dumps(record) + "\n")
        self.send_response(204)
        self.end_headers()


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
