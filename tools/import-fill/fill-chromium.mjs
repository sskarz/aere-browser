#!/usr/bin/env node
// Fills a TEST profile of a Chromium-based browser for Aere's import checks (see README.md).
//   node fill-chromium.mjs <browser.app> <user-data-dir> [plan.json]
// Launches the browser on <user-data-dir> only (never its real profile), loads ./ext over the DevTools protocol
// (Extensions.loadUnpacked; branded Chrome ignores --load-extension), runs the extension's fill(plan), prints what the
// browser reports it has open as JSON, then quits the browser normally so it writes its session files.
// Needs Node 22+ (global WebSocket). No other dependencies.
import { spawn } from 'node:child_process';
import { readFileSync, readdirSync, existsSync, mkdirSync } from 'node:fs';
import { join, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createServer } from 'node:net';

const here = dirname(fileURLToPath(import.meta.url));
const [appPath, userDataDir, planPath = join(here, 'plan.json')] = process.argv.slice(2);
if (!appPath || !userDataDir) {
  console.error('usage: node fill-chromium.mjs <browser.app> <user-data-dir> [plan.json]');
  process.exit(2);
}
if (!resolve(userDataDir).startsWith('/tmp/')) {
  console.error('refusing: the user-data-dir must be under /tmp (a test profile, never a real one)');
  process.exit(2);
}
const plan = JSON.parse(readFileSync(planPath, 'utf8'));
// A .app bundle (its main executable, named by Info.plist's CFBundleExecutable) or an executable path.
const binary = appPath.endsWith('.app') ? join(appPath, 'Contents/MacOS',
  readFileSync(join(appPath, 'Contents/Info.plist'), 'utf8').match(/<key>CFBundleExecutable<\/key>\s*<string>([^<]+)<\/string>/)[1])
  : appPath;
mkdirSync(userDataDir, { recursive: true });

const port = await new Promise((done) => {
  const server = createServer().listen(0, '127.0.0.1', () => {
    const { port } = server.address();
    server.close(() => done(port));
  });
});
const extension = join(here, 'ext');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let browser, socket, stderr = '';
let nextId = 1;
const pending = new Map();
const send = (method, params = {}, sessionId) => new Promise((ok, fail) => {
  const id = nextId++;
  pending.set(id, { ok, fail });
  socket.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
});

/// Starts the browser on the test profile and connects to its DevTools port. `loadFlag`: also pass --load-extension
/// (for a browser whose DevTools has no Extensions.loadUnpacked; passing both would load the extension twice).
async function launch(loadFlag) {
  browser = spawn(binary, [
    `--user-data-dir=${resolve(userDataDir)}`, `--remote-debugging-port=${port}`, '--enable-unsafe-extension-debugging',
    ...(loadFlag ? [`--load-extension=${extension}`] : []), '--no-first-run', '--no-default-browser-check',
    '--disable-sync', '--password-store=basic',
    // macOS: never read or add a "<Browser> Safe Storage" entry in the person's own Keychain.
    ...(process.platform === 'darwin' ? ['--use-mock-keychain'] : []),
    ...(process.env.AERE_FILL_EXTRA_ARGS ?? '').split(' ').filter(Boolean), 'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });
  browser.stderr.on('data', (d) => { stderr = (stderr + d).slice(-4000); });
  let info;
  for (let i = 0; i < 120 && !info; i++) {
    await sleep(500);
    info = await fetch(`http://127.0.0.1:${port}/json/version`).then((r) => r.json()).catch(() => null);
  }
  if (!info) { console.error('the browser never opened its DevTools port\n' + stderr); browser.kill(); process.exit(1); }
  socket = new WebSocket(info.webSocketDebuggerUrl);
  await new Promise((ok, fail) => { socket.onopen = ok; socket.onerror = fail; });
  socket.onmessage = (event) => {
    const message = JSON.parse(event.data);
    const waiter = pending.get(message.id);
    if (!waiter) return;
    pending.delete(message.id);
    message.error ? waiter.fail(new Error(JSON.stringify(message.error))) : waiter.ok(message.result);
  };
  return info;
}

async function quit() {
  await send('Browser.close').catch(() => {});
  await new Promise((done) => { browser.on('exit', done); setTimeout(done, 20000); });
}

let version = await launch(false);
let extensionId;
try {
  extensionId = (await send('Extensions.loadUnpacked', { path: extension })).id;
} catch (e) {
  console.error(`Extensions.loadUnpacked failed (${e.message}); relaunching with --load-extension`);
  await quit();
  version = await launch(true);
}
let worker;
for (let i = 0; i < 60 && !worker; i++) {
  const { targetInfos } = await send('Target.getTargets');
  worker = targetInfos.find((t) => t.type === 'service_worker' && t.url.endsWith('/bg.js')
    && (!extensionId || t.url.includes(extensionId)));
  if (!worker) await sleep(500);
}
if (!worker) { console.error('the fill extension never started'); await quit(); process.exit(1); }
const { sessionId } = await send('Target.attachToTarget', { targetId: worker.targetId, flatten: true });
await send('Runtime.runIfWaitingForDebugger', {}, sessionId).catch(() => {});
for (let i = 0; i < 40; i++) {
  const probe = await send('Runtime.evaluate', { expression: 'typeof self.fill', returnByValue: true }, sessionId);
  if (probe.result?.value === 'function') break;
  if (i === 39) console.error(`fill() never appeared in ${worker.url}: ${JSON.stringify(probe).slice(0, 300)}`);
  await sleep(250);
}
const result = await send('Runtime.evaluate', {
  expression: `self.fill(${JSON.stringify(plan)})`, awaitPromise: true, returnByValue: true,
}, sessionId);
if (result.exceptionDetails) {
  console.error('fill failed: ' + JSON.stringify(result.exceptionDetails).slice(0, 2000));
}
const filled = result.result?.value ?? {};
filled.report ??= [];
let wentBack = 0, backs = 0;
// The browser's Back (chrome.tabs.goBack) skips pages an extension opened that nobody clicked in, so it refuses here:
// go back to the exact history entry over DevTools instead.
for (const spec of plan.windows.flatMap((w) => w.tabs).filter((t) => t.back)) {
  const tab = filled.tabs?.find((t) => t.url === spec.then);
  backs += 1;
  if (!tab) continue;
  try {
    const { targetInfos } = await send('Target.getTargets');
    const target = targetInfos.find((t) => t.type === 'page' && t.url === spec.then);
    const page = (await send('Target.attachToTarget', { targetId: target.targetId, flatten: true })).sessionId;
    const { currentIndex, entries } = await send('Page.getNavigationHistory', {}, page);
    await send('Page.navigateToHistoryEntry', { entryId: entries[currentIndex - 1].id }, page);
    for (let i = 0; i < 40; i++) {
      const now = await send('Page.getNavigationHistory', {}, page);
      tab.url = now.entries[now.currentIndex].url;
      tab.title = now.entries[now.currentIndex].title;
      if (now.currentIndex === currentIndex - 1) break;
      await sleep(250);
    }
    if (tab.url !== spec.then) wentBack += 1;
  } catch (e) {
    filled.report.push(`back over DevTools: ${e.message}`);
  }
}
// The extension's own goBack failures are moot once every Back went through here.
if (backs > 0 && wentBack === backs) filled.report = filled.report.filter((line) => !line.startsWith('back:'));
console.log(JSON.stringify({ browser: version.Browser, ...filled }, null, 2));

// Let the session service write, then quit like ⌘Q (Browser.close closes every window and saves the session).
await sleep(3000);
await quit();
for (const folder of ['Default/Sessions', 'Default/Sessions_Encrypted', 'Sessions', 'Sessions_Encrypted']) {
  const path = join(userDataDir, folder);
  if (!existsSync(path)) continue;
  for (const name of readdirSync(path)) {
    const head = readFileSync(join(path, name)).subarray(0, 8);
    console.error(`${folder}/${name} header=${head.toString('hex')}`);
  }
}
