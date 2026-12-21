// Aere bug relay (Cloudflare Worker): turns a bug report sent from inside Aere into a GitHub issue, so people without a
// GitHub account can report bugs. See README.md for what it accepts, how it is protected and how to deploy it.
//
//   POST /v1/report   JSON report (src/report.js) -> 201 { ok, number, url, repeat }
//   GET  /            a one-line health answer

import { MAX_BODY_BYTES, ReportError, validate } from './report.js';
import { GitHubError, file } from './github.js';

const json = (status, body, extra = {}) => new Response(JSON.stringify(body), {
  status,
  headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', ...extra },
});

// Caps over longer spans than the rate limiters' minute, when a COUNTS KV namespace is bound (wrangler.toml). KV is
// eventually consistent, so these are approximate: they stop a slow, steady flood, not a burst (the limiters do that).
export const MOST_AN_HOUR = 40;
export const MOST_A_DAY = 200;
export const MOST_REPEATS_A_DAY = 20;

async function bump(kv, key, most, ttl) {
  const count = Number((await kv.get(key)) ?? 0);
  if (count >= most) return false;
  await kv.put(key, String(count + 1), { expirationTtl: ttl });
  return true;
}

/// False when this hour's or today's reports are used up.
async function withinCaps(env, now) {
  const kv = env.COUNTS;
  if (!kv) return true;
  const stamp = now.toISOString();
  if (Number((await kv.get(`d:${stamp.slice(0, 10)}`)) ?? 0) >= MOST_A_DAY) return false;
  if (!(await bump(kv, `h:${stamp.slice(0, 13)}`, MOST_AN_HOUR, 7_200))) return false;
  return bump(kv, `d:${stamp.slice(0, 10)}`, MOST_A_DAY, 172_800);
}

async function limited(env, binding, key) {
  const limiter = env[binding];
  if (!limiter) return false;  // not configured (local tests): no limit
  const { success } = await limiter.limit({ key });
  return !success;
}

export async function handle(request, env, fetchImpl = fetch) {
  const url = new URL(request.url);
  if (request.method === 'GET' && url.pathname === '/') return json(200, { ok: true, service: 'aere-bug-relay' });
  if (url.pathname !== '/v1/report') return json(404, { ok: false, error: 'not found' });
  if (request.method !== 'POST') return json(405, { ok: false, error: 'POST only' }, { Allow: 'POST' });
  if (!env.GITHUB_REPO || !/^[\w.-]+\/[\w.-]+$/.test(env.GITHUB_REPO)) return json(500, { ok: false, error: 'the relay has no repository set' });
  if (!(request.headers.get('Content-Type') ?? '').toLowerCase().startsWith('application/json')) {
    return json(415, { ok: false, error: 'send JSON' });
  }
  // Only Aere sends this header; it keeps plain web forms (and their CSRF) out, nothing more.
  if (request.headers.get('X-Aere-Report') !== '1') return json(400, { ok: false, error: 'not an Aere report' });

  // Per sender, then for everyone: a flood can't bury the repository.
  const ip = request.headers.get('CF-Connecting-IP') ?? 'unknown';
  if (await limited(env, 'PER_SENDER', ip)) return json(429, { ok: false, error: 'too many reports, try again in a minute' }, { 'Retry-After': '60' });
  if (await limited(env, 'EVERYONE', 'all')) return json(429, { ok: false, error: 'the relay is busy, try again in a minute' }, { 'Retry-After': '60' });

  const declared = Number(request.headers.get('Content-Length') ?? 0);
  if (declared > MAX_BODY_BYTES) return json(413, { ok: false, error: 'report too large' });
  const raw = await request.text();
  if (new TextEncoder().encode(raw).length > MAX_BODY_BYTES) return json(413, { ok: false, error: 'report too large' });

  let report;
  try {
    report = validate(JSON.parse(raw));
  } catch (error) {
    if (error instanceof SyntaxError) return json(400, { ok: false, error: 'not JSON' });
    if (error instanceof ReportError) return json(400, { ok: false, error: error.message });
    throw error;
  }
  // Counted only once a report passed its checks, so junk can't use them up.
  if (!(await withinCaps(env, new Date()))) {
    return json(429, { ok: false, error: 'the relay has taken all the reports it can for now, try again later' }, { 'Retry-After': '3600' });
  }

  try {
    // A failure many people hit gets a comment per report, up to a day's cap; after that the report is counted as said.
    const mayComment = async (number) => !env.COUNTS
      || bump(env.COUNTS, `c:${new Date().toISOString().slice(0, 10)}:${number}`, MOST_REPEATS_A_DAY, 172_800);
    const filed = await file(report, env, fetchImpl, { mayComment });
    return json(filed.repeat ? 200 : 201, { ok: true, ...filed });
  } catch (error) {
    if (error instanceof GitHubError) {
      console.error('aere-bug-relay:', error.message);
      return json(502, { ok: false, error: 'GitHub could not take the report right now' });
    }
    throw error;
  }
}

export default {
  async fetch(request, env) {
    try {
      return await handle(request, env);
    } catch (error) {
      console.error('aere-bug-relay: unexpected', error);
      return json(500, { ok: false, error: 'the relay failed' });
    }
  },
};
