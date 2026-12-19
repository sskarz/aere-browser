// Runs the relay on this Mac with a pretend GitHub, for play-tests and for trying Report Bug before the relay is deployed:
//
//   node tools/bug-relay/local-relay.mjs [port]      (default 8787)
//   then start a Dev build with --bug-relay-url=http://127.0.0.1:8787/v1/report
//
// Every report goes through the real checks (src/report.js, src/index.js). Nothing reaches GitHub: each "issue" is printed
// and appended to issues.jsonl next to this script, numbered from 1; a report with the fingerprint of an earlier
// one becomes a "comment" on it, as on GitHub.
import { createServer } from 'node:http';
import { appendFileSync } from 'node:fs';
import { handle } from './src/index.js';

const port = Number(process.argv[2] ?? 8787);
const issuesFile = new URL('issues.jsonl', import.meta.url);
const issues = [];
const log = (entry) => {
  appendFileSync(issuesFile, JSON.stringify(entry) + '\n');
  console.log(`\n=== ${entry.type} #${entry.number}: ${entry.title ?? ''}\n${entry.body}\n`);
};

async function pretendGitHub(url, init) {
  const path = url.replace('https://api.github.com', '');
  const body = init.body ? JSON.parse(init.body) : null;
  const reply = (status, json) => new Response(JSON.stringify(json), { status });
  if (init.method === 'GET' && path.startsWith('/search/issues')) {
    const q = decodeURIComponent(path);
    const tag = /"(aere-fp-[0-9a-f]+)"/.exec(q)?.[1];
    return reply(200, { items: issues.filter((i) => tag && i.body.includes(tag)) });
  }
  if (init.method === 'POST' && path.endsWith('/labels')) return reply(201, {});
  const comment = /\/issues\/(\d+)\/comments$/.exec(path);
  if (init.method === 'POST' && comment) {
    log({ type: 'comment', number: Number(comment[1]), body: body.body });
    return reply(201, { id: Date.now() });
  }
  if (init.method === 'POST' && path.endsWith('/issues')) {
    const issue = { number: issues.length + 1, html_url: `https://github.com/sskarz/aere-browser/issues/${issues.length + 1}`, ...body };
    issues.push(issue);
    log({ type: 'issue', number: issue.number, title: body.title, labels: body.labels, body: body.body });
    return reply(201, issue);
  }
  return reply(404, {});
}

const env = { GITHUB_REPO: 'sskarz/aere-browser', GITHUB_TOKEN: 'local-pretend' };

createServer(async (req, res) => {
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  const headers = new Headers();
  for (const [key, value] of Object.entries(req.headers)) headers.set(key, Array.isArray(value) ? value.join(', ') : value);
  headers.set('CF-Connecting-IP', req.socket.remoteAddress ?? 'local');
  const request = new Request(`http://127.0.0.1:${port}${req.url}`, {
    method: req.method, headers, body: ['GET', 'HEAD'].includes(req.method) ? undefined : Buffer.concat(chunks),
  });
  const response = await handle(request, env, pretendGitHub);
  res.writeHead(response.status, Object.fromEntries(response.headers));
  res.end(await response.text());
  console.log(`${req.method} ${req.url} -> ${response.status}`);
}).listen(port, '127.0.0.1', () => console.log(`Local bug relay on http://127.0.0.1:${port}/v1/report (pretend GitHub)`));
