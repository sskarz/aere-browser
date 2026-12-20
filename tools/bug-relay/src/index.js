// Aere bug relay (Cloudflare Worker): turns a bug report sent from inside Aere into a GitHub issue, so people without a
// GitHub account can report bugs. See README.md for what it accepts, how it is protected and how to deploy it.
//
//   POST /v1/report   JSON report (src/report.js) -> 201 { ok, number, url, repeat, added }
//                     (repeat: the same failure was already filed; added: false when the report was counted but not
//                     posted there, because that issue had enough repeat comments today)
//   GET  /            a one-line health answer

import { MAX_BODY_BYTES, ReportError, validate } from './report.js';
import { GitHubError, file } from './github.js';

const json = (status, body, extra = {}) => new Response(JSON.stringify(body), {
  status,
  headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', ...extra },
});

// Caps over longer spans than the rate limiters' minute, when a COUNTS KV namespace is bound (wrangler.toml). KV is
// eventually consistent, so these are approximate: they stop a slow, steady flood, not a burst (the limiters do that).
// Without KV the relay still works, with the minute limiters only.
export const MOST_AN_HOUR = 40;
export const MOST_A_DAY = 200;
/// New issues have a smaller budget than repeats (comments on an issue already open), so a flood of made-up reports
/// can't fill the repository or use up the room real repeats need.
export const MOST_NEW_AN_HOUR = 20;
export const MOST_NEW_A_DAY = 80;
export const MOST_REPEATS_A_DAY = 20;
/// One sender (an IPv4 address, or an IPv6 /64, which one person usually holds whole) in a UTC day.
export const MOST_FROM_ONE_A_DAY = 10;

async function bump(kv, key, most, ttl) {
  const count = Number((await kv.get(key)) ?? 0);
  if (count >= most) return false;
  await kv.put(key, String(count + 1), { expirationTtl: ttl });
  return true;
}

/// Who sent it, for the per-sender caps: an IPv4 address as is, an IPv6 address by its /64.
export function senderKey(ip) {
  const address = String(ip ?? 'unknown').trim().toLowerCase().replace(/%.*$/, '');
  const mapped = /^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/.exec(address);
  if (mapped) return mapped[1];
  if (!address.includes(':')) return address;
  const [head, tail] = address.split('::');
  const front = head ? head.split(':') : [];
  const back = tail ? tail.split(':') : [];
  const groups = tail === undefined ? front : [...front, ...Array(Math.max(0, 8 - front.length - back.length)).fill('0'), ...back];
  return groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, '') || '0').join(':') + '::/64';
}

/// False when this sender has sent enough for today.
async function withinSenderCap(env, sender, now) {
  if (!env.COUNTS) return true;
  return bump(env.COUNTS, `s:${now.toISOString().slice(0, 10)}:${sender}`, MOST_FROM_ONE_A_DAY, 172_800);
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

/// False when this hour's or today's new issues are used up (repeats can still be added).
async function mayOpenIssue(env, now) {
  const kv = env.COUNTS;
  if (!kv) return true;
  const stamp = now.toISOString();
  if (Number((await kv.get(`nd:${stamp.slice(0, 10)}`)) ?? 0) >= MOST_NEW_A_DAY) return false;
  if (!(await bump(kv, `nh:${stamp.slice(0, 13)}`, MOST_NEW_AN_HOUR, 7_200))) return false;
  return bump(kv, `nd:${stamp.slice(0, 10)}`, MOST_NEW_A_DAY, 172_800);
}

/// The body as text, read no further than `most` bytes (a chunked body has no Content-Length to check first).
async function readCapped(request, most) {
  if (!request.body) return '';
  const reader = request.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > most) {
      await reader.cancel().catch(() => {});
      return null;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.byteLength; }
  return new TextDecoder().decode(bytes);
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

  // The cheap per-sender limit first; then the report is read and checked, and only a report that passed its checks
  // counts for everyone (junk can't use up what real reports need).
  const sender = senderKey(request.headers.get('CF-Connecting-IP'));
  if (await limited(env, 'PER_SENDER', sender)) return json(429, { ok: false, error: 'too many reports, try again in a minute' }, { 'Retry-After': '60' });

  const declared = Number(request.headers.get('Content-Length') ?? 0);
  if (declared > MAX_BODY_BYTES) return json(413, { ok: false, error: 'report too large' });
  const raw = await readCapped(request, MAX_BODY_BYTES);
  if (raw === null) return json(413, { ok: false, error: 'report too large' });

  let report;
  try {
    report = validate(JSON.parse(raw));
  } catch (error) {
    if (error instanceof SyntaxError) return json(400, { ok: false, error: 'not JSON' });
    if (error instanceof ReportError) return json(400, { ok: false, error: error.message });
    throw error;
  }
  const now = new Date();
  if (!(await withinSenderCap(env, sender, now))) {
    return json(429, { ok: false, error: 'this connection has sent all the reports it can today, try again tomorrow' }, { 'Retry-After': '3600' });
  }
  if (await limited(env, 'EVERYONE', 'all')) return json(429, { ok: false, error: 'the relay is busy, try again in a minute' }, { 'Retry-After': '60' });
  if (!(await withinCaps(env, now))) {
    return json(429, { ok: false, error: 'the relay has taken all the reports it can for now, try again later' }, { 'Retry-After': '3600' });
  }

  try {
    // A failure many people hit gets a comment per report, up to a day's cap; after that the report is only counted
    // (`x:<day>:<issue>` in KV, so how often it happens isn't lost) and the answer says it wasn't added.
    const day = now.toISOString().slice(0, 10);
    const mayComment = async (number) => {
      if (!env.COUNTS) return true;
      if (await bump(env.COUNTS, `c:${day}:${number}`, MOST_REPEATS_A_DAY, 172_800)) return true;
      await bump(env.COUNTS, `x:${day}:${number}`, Number.MAX_SAFE_INTEGER, 172_800 * 4);
      return false;
    };
    const mayOpen = async () => !(await limited(env, 'NEW_ISSUES', 'all')) && mayOpenIssue(env, now);
    const filed = await file(report, env, fetchImpl, { mayComment, mayOpen });
    if (!filed) {
      return json(429, { ok: false, error: 'the relay has taken all the new reports it can for now, try again later' }, { 'Retry-After': '3600' });
    }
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
