#!/usr/bin/env node
// One-command setup of the bug relay (README.md "Deploy" does the same by hand):
//
//   node tools/bug-relay/setup.mjs            (from a checkout of aere-browser, on a Mac with a browser)
//
// 1. Registers a GitHub App that can only write issues (GitHub's manifest flow: a page opens, you press "Create GitHub App"),
//    then opens its install page (you pick aere-browser and press "Install"). The App's key comes straight from GitHub to
//    this folder (.secrets/, never committed) and is converted for Workers.
// 2. Signs in to Cloudflare if needed (`wrangler login`: you press "Allow"), makes the COUNTS KV namespace for the hour and
//    day caps and writes its id into wrangler.toml, deploys the Worker and uploads the App's id and key as secrets.
// 3. Sends a test report, checks it became an issue, and closes that issue.
// 4. Points Aere at the relay (BugReportSender.relayURL) and deletes the local copy of the key.
//
// If a step fails, run it again: it picks up from tools/bug-relay/.secrets/ (the App's id and key, kept until the end).
// Once set up, later deploys are just `npx wrangler@4 deploy`; this refuses to make a second App unless given
// `--new-app` (which also replaces the relay's secrets). `--no-open` prints the pages instead of opening them.
// A personal-account App only: for a repository owned by an organization, register it by hand (README).

import { createServer } from 'node:http';
import { createPrivateKey, randomBytes } from 'node:crypto';
import { spawn } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { appJWT, token } from './src/github.js';
import { crash } from './test/fixture.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SECRETS = join(HERE, '.secrets');
const APP_FILE = join(SECRETS, 'app.json');
const KEY_FILE = join(SECRETS, 'key-pkcs8.pem');
const TOML = join(HERE, 'wrangler.toml');
const SENDER = join(HERE, '..', '..', 'Aere Browser', 'Features', 'BugReports', 'BugReportSender.swift');
const PORT = 8790;
const args = process.argv.slice(2);
const noOpen = args.includes('--no-open');
const appName = args.find((a) => a.startsWith('--app-name='))?.slice('--app-name='.length) ?? 'Aere Browser Bug Reports';
const repo = /^GITHUB_REPO\s*=\s*"([^"]+)"/m.exec(readFileSync(TOML, 'utf8'))?.[1];
const API = 'https://api.github.com';

const say = (text) => console.log(`\n▸ ${text}`);
const BULK = join(SECRETS, 'bulk.json');
// The upload file holds the key: it goes however the script ends.
process.on('exit', () => rmSync(BULK, { force: true }));
const fail = (text) => {
  console.error(`\n✗ ${text}`);
  if (existsSync(KEY_FILE)) console.error(`  The app's key is kept in ${SECRETS} so a re-run can pick up; delete that folder if you stop here.`);
  process.exit(1);
};
const escapeHTML = (text) => String(text).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function open(url) {
  console.log(`  ${url}`);
  if (noOpen) return;
  const opener = process.platform === 'darwin' ? 'open' : process.platform === 'win32' ? 'explorer' : 'xdg-open';
  spawn(opener, [url], { stdio: 'ignore', detached: true }).unref();
}

/// Runs wrangler; resolves { code, out }. Output is shown as it comes, and kept for parsing.
function wrangler(argv, { quiet = false } = {}) {
  return new Promise((resolve) => {
    const child = spawn('npx', ['--yes', 'wrangler@4', ...argv], { cwd: HERE, stdio: ['inherit', 'pipe', 'pipe'] });
    let out = '';
    const keep = (stream, sink) => stream.on('data', (d) => { out += d; if (!quiet) sink.write(d); });
    keep(child.stdout, process.stdout);
    keep(child.stderr, process.stderr);
    child.on('close', (code) => resolve({ code, out }));
  });
}

async function gh(method, path, auth, body) {
  const response = await fetch(`${API}${path}`, {
    method,
    headers: {
      Accept: 'application/vnd.github+json', 'User-Agent': 'aere-bug-relay-setup', 'X-GitHub-Api-Version': '2022-11-28',
      ...(auth ? { Authorization: auth } : {}), ...(body ? { 'Content-Type': 'application/json' } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await response.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* not JSON */ }
  return { status: response.status, ok: response.ok, json };
}

const page = (body) => `<!doctype html><meta charset="utf-8"><title>Aere bug relay setup</title>
<body style="font: 16px -apple-system, system-ui, sans-serif; max-width: 34em; margin: 4em auto; line-height: 1.5">${body}</body>`;

// ---------------------------------------------------------------------------------------------------------------------
// 1. The GitHub App.

/// GitHub's manifest flow: a local page posts the App's settings to GitHub; after "Create GitHub App" GitHub sends the
/// browser back here with a one-hour code, which this exchanges for the App's id and key.
function registerApp() {
  const state = randomBytes(16).toString('hex');
  const manifest = {
    name: appName,
    url: `https://github.com/${repo}`,
    description: 'Files bug reports sent from inside Aere Browser as GitHub issues, for people without a GitHub account.',
    hook_attributes: { url: `https://github.com/${repo}`, active: false },
    redirect_url: `http://localhost:${PORT}/created`,
    public: false,
    default_permissions: { issues: 'write' },
    default_events: [],
  };
  const escaped = escapeHTML(JSON.stringify(manifest));
  const hosts = new Set([`localhost:${PORT}`, `127.0.0.1:${PORT}`, `[::1]:${PORT}`]);
  let done = false;
  return new Promise((resolve) => {
    const servers = [];
    const handler = async (req, res) => {
      const url = new URL(req.url, `http://localhost:${PORT}`);
      const reply = (status, html, headers = {}) => { res.writeHead(status, { 'Content-Type': 'text/html; charset=utf-8', ...headers }); res.end(html); };
      // Only this Mac's own addresses (a page elsewhere can't reach it by another name), and only until the app exists.
      if (!hosts.has(req.headers.host ?? '')) return reply(403, page('<p>Not here.</p>'));
      if (done) return reply(410, page('<p>The app is made already. You can close this tab.</p>'));
      if (url.pathname === '/') {
        return reply(200, page(`<p>Sending you to GitHub to create the <b>${escapeHTML(appName)}</b> app (it can only write issues on ${escapeHTML(repo)})…</p>
<form id="f" action="https://github.com/settings/apps/new?state=${state}" method="post">
<input type="hidden" name="manifest" value="${escaped}"><button>Continue to GitHub</button></form>
<script>document.getElementById('f').submit()</script>`));
      }
      if (url.pathname === '/created') {
        if (url.searchParams.get('state') !== state) return reply(400, page('<p>This page is from an older run. Run the setup again.</p>'));
        done = true;  // the state is used once
        try {
          const converted = await gh('POST', `/app-manifests/${encodeURIComponent(url.searchParams.get('code') ?? '')}/conversions`);
          if (!converted.ok) throw new Error(`GitHub didn't hand over the app (${converted.status})`);
          const { id, slug, html_url: htmlURL, pem } = converted.json;
          mkdirSync(SECRETS, { recursive: true, mode: 0o700 });
          writeFileSync(KEY_FILE, createPrivateKey(pem).export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600 });
          writeFileSync(APP_FILE, JSON.stringify({ id, slug, htmlURL }, null, 2) + '\n');
          reply(302, '', { Location: `${htmlURL}/installations/new` });
          servers.forEach((s) => s.close());
          resolve({ id, slug, htmlURL });
        } catch (error) {
          reply(500, page(`<p>${escapeHTML(error.message)}. Run the setup again.</p>`));
          fail(error.message);
        }
        return undefined;
      }
      return reply(404, page('<p>Not here.</p>'));
    };
    // Loopback only (both kinds): nothing on the network can reach it.
    let listenFailures = 0;
    for (const host of ['127.0.0.1', '::1']) {
      const server = createServer(handler);
      // One of the two may be missing (no IPv6); both failing means the port is taken.
      server.on('error', (error) => { if (++listenFailures === 2) fail(`Port ${PORT} is in use (${error.code}); close what uses it and run again.`); });
      server.listen(PORT, host);
      servers.push(server);
    }
    say(`Opening GitHub: press "Create GitHub App" (if the name is taken, change it there), then on the next page pick ` +
        `"Only select repositories" ▸ ${repo.split('/')[1]} and press "Install".`);
    open(`http://localhost:${PORT}/`);
  });
}

async function waitForInstall(app, pem) {
  for (let i = 0; i < 300; i++) {
    const jwt = await appJWT(app.id, pem);
    const found = await gh('GET', `/repos/${repo}/installation`, `Bearer ${jwt}`);
    if (found.ok) return found.json.id;
    if (i === 0) say(`Waiting for the app to be installed on ${repo}…`);
    if (i === 20) { console.log('  Still waiting. The install page again:'); open(`${app.htmlURL}/installations/new`); }
    await sleep(3000);
  }
  return fail(`The app wasn't installed on ${repo} within 15 minutes. Install it (${app.htmlURL}/installations/new) and run the setup again.`);
}

// ---------------------------------------------------------------------------------------------------------------------
// 2. Cloudflare.

async function kvNamespace() {
  const toml = readFileSync(TOML, 'utf8');
  if (/^\[\[kv_namespaces\]\]/m.test(toml)) return say('The COUNTS KV namespace is already in wrangler.toml.');
  say('Making the COUNTS KV namespace (hour and day caps)…');
  const made = await wrangler(['kv', 'namespace', 'create', 'COUNTS']);
  let id = /"?id"?\s*[=:]\s*"([0-9a-f]{32})"/.exec(made.out)?.[1];
  if (!id) {
    const listed = await wrangler(['kv', 'namespace', 'list'], { quiet: true });
    try {
      id = JSON.parse(listed.out.slice(listed.out.indexOf('['))).find((n) => /COUNTS$/.test(n.title))?.id;
    } catch { /* not JSON */ }
  }
  if (!id) return fail('Could not make or find the COUNTS KV namespace (see wrangler above).');
  const block = /# \[\[kv_namespaces\]\]\n# binding = "COUNTS"\n# id = "[^"]*"/;
  if (!block.test(toml)) return fail('wrangler.toml no longer has the commented COUNTS block; add it by hand (README).');
  writeFileSync(TOML, toml.replace(block, `[[kv_namespaces]]\nbinding = "COUNTS"\nid = "${id}"`));
  return console.log(`  COUNTS = ${id} (written to wrangler.toml)`);
}

async function deploy() {
  say('Deploying the relay…');
  const deployed = await wrangler(['deploy']);
  const url = /https:\/\/[\w.-]+\.workers\.dev/.exec(deployed.out)?.[0];
  if (deployed.code !== 0 || !url) {
    if (/workers\.dev subdomain/.test(deployed.out)) {
      fail('Your Cloudflare account needs a workers.dev subdomain first: pick one at the link above, then run the setup again.');
    }
    fail('wrangler deploy failed (see above).');
  }
  return url;
}

async function uploadSecrets(app) {
  say('Uploading the app id and key to the relay (Cloudflare secrets)…');
  writeFileSync(BULK, JSON.stringify({ GITHUB_APP_ID: String(app.id), GITHUB_APP_PRIVATE_KEY: readFileSync(KEY_FILE, 'utf8') }), { mode: 0o600 });
  const put = await wrangler(['secret', 'bulk', BULK]);
  rmSync(BULK, { force: true });
  if (put.code !== 0) fail('Uploading the secrets failed (see above).');
}

// ---------------------------------------------------------------------------------------------------------------------
// 3. A test report.

async function testReport(url, app, pem) {
  say('Waiting for the relay to answer (a new workers.dev name can take a few minutes)…');
  let health = null;
  for (let i = 0; i < 36 && !health?.ok; i++) {
    if (i) await sleep(5000);
    health = await fetch(`${url}/`).then((r) => r.json()).catch(() => null);
  }
  if (!health?.ok) fail(`The relay at ${url} doesn't answer yet. Wait a few minutes and run the setup again.`);
  say('Sending a test report…');
  const report = { ...crash(), kind: 'manual', summary: 'Relay setup check (safe to close)',
    description: 'Sent by tools/bug-relay/setup.mjs to check that the relay files issues.' };
  delete report.fingerprint;
  delete report.problem;
  // The relay takes 2 reports a minute from one sender, so retries (a fresh deploy's secrets can take a moment to reach
  // every location) wait out that limit; only a busy or failing relay is retried, not a refusal.
  let answer = null;
  for (let i = 0; i < 3; i++) {
    if (i) await sleep(31_000);
    const response = await fetch(`${url}/v1/report`, {
      method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Aere-Report': '1' }, body: JSON.stringify(report),
    });
    answer = await response.json().catch(() => ({ ok: false, error: `HTTP ${response.status}` }));
    if (answer?.ok || (response.status < 500 && response.status !== 429)) break;
  }
  if (!answer?.ok) fail(`The test report wasn't filed: ${answer?.error ?? 'no answer'}.`);
  console.log(`  Filed as issue #${answer.number}: ${answer.url}`);
  const auth = await token({ GITHUB_REPO: repo, GITHUB_APP_ID: String(app.id), GITHUB_APP_PRIVATE_KEY: pem });
  const closed = await gh('PATCH', `/repos/${repo}/issues/${answer.number}`, `token ${auth}`, { state: 'closed', state_reason: 'not_planned' });
  console.log(closed.ok ? '  Closed it.' : `  Couldn't close it (${closed.status}); close it by hand.`);
}

// ---------------------------------------------------------------------------------------------------------------------
// 4. Aere.

function pointAere(url) {
  if (!existsSync(SENDER)) return console.log(`\n  Set BugReportSender.relayURL to URL(string: "${url}/v1/report") in the app.`);
  const swift = readFileSync(SENDER, 'utf8');
  const updated = swift.replace(/static let relayURL: URL\? = [^\n]*/, `static let relayURL: URL? = URL(string: "${url}/v1/report")`);
  writeFileSync(SENDER, updated);
  return say(`Aere now sends reports to ${url}/v1/report (BugReportSender.swift; commit it with wrangler.toml).`);
}

// ---------------------------------------------------------------------------------------------------------------------

async function main() {
  if (Number(process.versions.node.split('.')[0]) < 20) fail(`Node 20 or later is needed (this is ${process.version}).`);
  if (!repo) fail('wrangler.toml has no GITHUB_REPO.');

  let app = existsSync(APP_FILE) ? JSON.parse(readFileSync(APP_FILE, 'utf8')) : null;
  if (app && !existsSync(KEY_FILE)) fail(`.secrets/app.json is there without its key: delete ${SECRETS} and the "${app.slug}" app on GitHub, then run again.`);
  const alreadySetUp = existsSync(SENDER) && /static let relayURL: URL\? = URL\(/.test(readFileSync(SENDER, 'utf8'));
  if (!app && alreadySetUp && !args.includes('--new-app')) {
    fail('The relay is set up already (BugReportSender.relayURL is set). To deploy changes run `npx wrangler@4 deploy` here; '
      + 'to replace the GitHub app and the relay\'s key, run again with --new-app.');
  }
  if (app) say(`Using the GitHub app "${app.slug}" made earlier.`);
  else app = await registerApp();
  const pem = readFileSync(KEY_FILE, 'utf8');
  await waitForInstall(app, pem);
  say(`The app is installed on ${repo}.`);

  const who = await wrangler(['whoami'], { quiet: true });
  if (who.code !== 0 || /not authenticated|not logged in/i.test(who.out)) {
    say('Signing in to Cloudflare: press "Allow" on the page that opens.');
    const login = await wrangler(['login']);
    if (login.code !== 0) fail('Cloudflare sign-in failed.');
  }
  await kvNamespace();
  const url = await deploy();
  await uploadSecrets(app);
  await testReport(url, app, pem);
  pointAere(url);

  rmSync(SECRETS, { recursive: true, force: true });
  say(`Done. The local copy of the key is deleted (the relay keeps its own; GitHub can make a new one at ${app.htmlURL}).`);
}

main().catch((error) => fail(error.stack ?? String(error)));
