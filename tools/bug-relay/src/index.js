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
/// A 429 with the seconds until it clears; from more than a minute the app tells the person to try again later.
const later = (error, seconds) => json(429, { ok: false, error }, { 'Retry-After': String(seconds) });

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

// The counters are only read before a report is filed, and only written after it was (a report that is refused, or that
// GitHub didn't take, costs no KV write). A UTC day's shared counts are one JSON key, `g:<day>`:
//   { d: reports today, nd: new issues today, h: { <hour>: reports }, nh: { <hour>: new issues }, c: { <issue>: comments } }
// and each sender's count is `s:<day>:<sender>`, so a report costs two writes. KV failing (out of writes, or the one
// write a second a key allows) never stops a report: the counter is skipped, logged, and the minute limiters still hold.

const DAY_TTL = 172_800;
const dayOf = (now) => now.toISOString().slice(0, 10);
const hourOf = (now) => now.toISOString().slice(11, 13);

/// Undefined when KV failed (null: there is nothing yet), so a count that couldn't be read is never written back as zero.
/// The log names the kind of key only: a sender's key holds an IP address.
async function kvGet(env, key) {
  try {
    return await env.COUNTS.get(key);
  } catch (error) {
    console.error('aere-bug-relay: KV read failed', key.slice(0, 1), error?.message ?? error);
    return undefined;
  }
}

async function kvPut(env, key, value) {
  try {
    await env.COUNTS.put(key, value, { expirationTtl: DAY_TTL });
  } catch (error) {
    console.error('aere-bug-relay: KV write failed', key.slice(0, 1), error?.message ?? error);
  }
}

function parseCounts(text) {
  let c = {};
  try { c = JSON.parse(text ?? '{}') ?? {}; } catch { c = {}; }
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : {});
  return { d: Number(c.d) || 0, nd: Number(c.nd) || 0, h: obj(c.h), nh: obj(c.nh), c: obj(c.c) };
}

/// Today's shared counts (all zero without KV, or when it can't be read).
async function readCounts(env, now) {
  if (!env.COUNTS) return parseCounts(null);
  return parseCounts(await kvGet(env, `g:${dayOf(now)}`));
}

async function readSent(env, sender, now) {
  if (!env.COUNTS) return 0;
  return Number(await kvGet(env, `s:${dayOf(now)}:${sender}`)) || 0;
}

/// Counts a filed report: read again just before writing, so the window for two reports to overwrite each other's count
/// stays small (KV has no atomic add; the counts are approximate by design).
async function record(env, sender, now, filed) {
  if (!env.COUNTS) return;
  const day = dayOf(now);
  const hour = hourOf(now);
  const shared = await kvGet(env, `g:${day}`);
  if (shared !== undefined) {
    const counts = parseCounts(shared);
    counts.d += 1;
    counts.h[hour] = (Number(counts.h[hour]) || 0) + 1;
    if (!filed.repeat) {
      counts.nd += 1;
      counts.nh[hour] = (Number(counts.nh[hour]) || 0) + 1;
    } else if (filed.added) {
      counts.c[filed.number] = (Number(counts.c[filed.number]) || 0) + 1;
    }
    await kvPut(env, `g:${day}`, JSON.stringify(counts));
  }
  const sent = await kvGet(env, `s:${day}:${sender}`);
  if (sent !== undefined) await kvPut(env, `s:${day}:${sender}`, String((Number(sent) || 0) + 1));
}

/// Seconds to the next UTC hour or day, for Retry-After.
const secondsToNextHour = (now) => 3600 - Math.floor((now.getTime() % 3_600_000) / 1000);
const secondsToNextDay = (now) => 86_400 - Math.floor((now.getTime() % 86_400_000) / 1000);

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
  // Then the caps over longer spans, read only (nothing is written until the report is filed), then the shared minute
  // limit: a request refused here costs no KV write and doesn't use up anyone's share.
  const now = new Date();
  const counts = await readCounts(env, now);
  if (counts.d >= MOST_A_DAY) return later('the relay has taken all the reports it can today, try again later', secondsToNextDay(now));
  if ((Number(counts.h[hourOf(now)]) || 0) >= MOST_AN_HOUR) return later('the relay has taken all the reports it can for now, try again later', secondsToNextHour(now));
  if ((await readSent(env, sender, now)) >= MOST_FROM_ONE_A_DAY) {
    return later('this connection has sent all the reports it can today, try again later', secondsToNextDay(now));
  }
  if (await limited(env, 'EVERYONE', 'all')) return json(429, { ok: false, error: 'the relay is busy, try again in a minute' }, { 'Retry-After': '60' });

  try {
    // A failure many people hit gets a comment per report, up to a day's cap; after that the report isn't added and the
    // answer says so. New issues have their own minute limiter and hour and day budget.
    const mayComment = async (number) => (Number(counts.c[number]) || 0) < MOST_REPEATS_A_DAY;
    let wait = 0;
    const mayOpen = async () => {
      if (counts.nd >= MOST_NEW_A_DAY) wait = secondsToNextDay(now);
      else if ((Number(counts.nh[hourOf(now)]) || 0) >= MOST_NEW_AN_HOUR) wait = secondsToNextHour(now);
      else if (await limited(env, 'NEW_ISSUES', 'all')) wait = 60;
      return wait === 0;
    };
    const filed = await file(report, env, fetchImpl, { mayComment, mayOpen });
    if (!filed) return later('the relay has taken all the new reports it can for now, try again later', wait);
    await record(env, sender, now, filed);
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
