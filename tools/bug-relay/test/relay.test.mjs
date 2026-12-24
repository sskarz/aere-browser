import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, createVerify } from 'node:crypto';
import { handle, senderKey, MOST_AN_HOUR, MOST_FROM_ONE_A_DAY, MOST_NEW_AN_HOUR, MOST_REPEATS_A_DAY } from '../src/index.js';
import { appJWT, forgetCachedToken, forgetMadeLabels } from '../src/github.js';
import { crash } from './fixture.mjs';

/// A fake GitHub: answers by method + path, records every call.
function fakeGitHub(routes) {
  const calls = [];
  const fetchImpl = async (url, init) => {
    const path = url.replace('https://api.github.com', '');
    const call = { method: init.method, path, body: init.body ? JSON.parse(init.body) : null, auth: init.headers.Authorization };
    calls.push(call);
    for (const [pattern, answer] of routes) {
      if (pattern.test(`${init.method} ${path}`)) {
        const { status = 200, body = {} } = typeof answer === 'function' ? answer(call) : answer;
        return new Response(JSON.stringify(body), { status });
      }
    }
    return new Response('{}', { status: 404 });
  };
  return { calls, fetchImpl };
}

const env = { GITHUB_REPO: 'sskarz/aere-browser', GITHUB_TOKEN: 'test-token' };

function post(body, headers = {}) {
  return new Request('https://relay.example/v1/report', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Aere-Report': '1', 'CF-Connecting-IP': '203.0.113.9', ...headers },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
}

beforeEach(() => {
  forgetCachedToken();
  forgetMadeLabels();
});

test('a new crash becomes a labelled issue', async () => {
  const gh = fakeGitHub([
    [/^GET \/search\/issues/, { body: { items: [] } }],
    [/^POST \/repos\/sskarz\/aere-browser\/labels/, { status: 201 }],
    [/^POST \/repos\/sskarz\/aere-browser\/issues$/, { status: 201, body: { number: 300, html_url: 'https://github.com/sskarz/aere-browser/issues/300' } }],
  ]);
  const response = await handle(post(crash()), env, gh.fetchImpl);
  assert.equal(response.status, 201);
  assert.deepEqual(await response.json(), { ok: true, number: 300, url: 'https://github.com/sskarz/aere-browser/issues/300', repeat: false, added: true });
  const issue = gh.calls.find((c) => c.path === '/repos/sskarz/aere-browser/issues');
  assert.deepEqual(issue.body.labels, ['bug-report', 'crash']);
  assert.match(issue.body.title, /^\[Crash\]/);
  assert.equal(issue.auth, 'token test-token');
  const search = gh.calls.find((c) => c.path.startsWith('/search/issues'));
  assert.match(decodeURIComponent(search.path), /"aere-fp-0123456789abcdef"/);
});

test('the same crash again comments on the open issue', async () => {
  const gh = fakeGitHub([
    [/^GET \/search\/issues/, { body: { items: [{ number: 12, html_url: 'u12', body: 'Fingerprint: `aere-fp-0123456789abcdef`' }] } }],
    [/^POST \/repos\/sskarz\/aere-browser\/issues\/12\/comments$/, { status: 201, body: { id: 1 } }],
  ]);
  const response = await handle(post(crash()), env, gh.fetchImpl);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true, number: 12, url: 'u12', repeat: true, added: true });
  assert.ok(!gh.calls.some((c) => c.path === '/repos/sskarz/aere-browser/issues'));
});

test('a search hit whose body lacks the tag is not trusted', async () => {
  const gh = fakeGitHub([
    [/^GET \/search\/issues/, { body: { items: [{ number: 12, html_url: 'u12', body: 'something else' }] } }],
    [/labels$/, { status: 201 }],
    [/^POST \/repos\/sskarz\/aere-browser\/issues$/, { status: 201, body: { number: 301, html_url: 'u301' } }],
  ]);
  const response = await handle(post(crash()), env, gh.fetchImpl);
  assert.equal((await response.json()).number, 301);
});

test('a search hit with a longer fingerprint that starts the same is not this one', async () => {
  const gh = fakeGitHub([
    [/^GET \/search\/issues/, { body: { items: [
      { number: 12, html_url: 'u12', body: 'Fingerprint: `aere-fp-0123456789abcdef00`' },
      { number: 13, html_url: 'u13', body: 'Fingerprint: `xaere-fp-0123456789abcdef`' },
    ] } }],
    [/labels$/, { status: 201 }],
    [/^POST \/repos\/sskarz\/aere-browser\/issues$/, { status: 201, body: { number: 302, html_url: 'u302' } }],
  ]);
  const response = await handle(post(crash()), env, gh.fetchImpl);
  assert.equal((await response.json()).number, 302);
  assert.ok(!gh.calls.some((c) => c.path.endsWith('/comments')));
});

test('refusals: method, path, type, header, junk, size, rate limit, no repo', async () => {
  const gh = fakeGitHub([]);
  const cases = [
    [new Request('https://relay.example/v1/report'), 405],
    [new Request('https://relay.example/other', { method: 'POST' }), 404],
    [post(crash(), { 'Content-Type': 'text/plain' }), 415],
    [post(crash(), { 'X-Aere-Report': '0' }), 400],
    [post('{not json'), 400],
    [post({ ...crash(), kind: 'nope' }), 400],
    [post({ ...crash(), description: 'x'.repeat(70 * 1024) }), 413],
    // No Content-Length (a chunked body): still cut off at the limit.
    [new Request('https://relay.example/v1/report', {
      method: 'POST', duplex: 'half',
      headers: { 'Content-Type': 'application/json', 'X-Aere-Report': '1' },
      body: new ReadableStream({ start(c) { for (let i = 0; i < 80; i++) c.enqueue(new TextEncoder().encode('x'.repeat(1024))); c.close(); } }),
    }), 413],
  ];
  for (const [request, status] of cases) assert.equal((await handle(request, env, gh.fetchImpl)).status, status);
  const full = { ...env, PER_SENDER: { limit: async () => ({ success: false }) } };
  assert.equal((await handle(post(crash()), full, gh.fetchImpl)).status, 429);
  const busy = { ...env, EVERYONE: { limit: async () => ({ success: false }) } };
  assert.equal((await handle(post(crash()), busy, gh.fetchImpl)).status, 429);
  assert.equal((await handle(post(crash()), { GITHUB_TOKEN: 'x' }, gh.fetchImpl)).status, 500);
  assert.equal(gh.calls.length, 0, 'nothing reached GitHub');
});

/// A fake KV namespace.
function fakeKV() {
  const store = new Map();
  return { store, COUNTS: { get: async (k) => store.get(k) ?? null, put: async (k, v) => { store.set(k, v); } } };
}

/// A fake minute limiter: `most` calls per key.
function fakeLimiter(most) {
  const seen = new Map();
  return { seen, limit: async ({ key }) => { seen.set(key, (seen.get(key) ?? 0) + 1); return { success: seen.get(key) <= most }; } };
}

const repeatsOf12 = () => fakeGitHub([
  [/^GET \/search\/issues/, { body: { items: [{ number: 12, html_url: 'u12', body: 'Fingerprint: `aere-fp-0123456789abcdef`' }] } }],
  [/comments$/, { status: 201, body: { id: 1 } }],
]);

test('hour and day caps (KV) stop a slow flood, and a much-hit issue stops gaining comments, and says so', async () => {
  const { store, COUNTS } = fakeKV();
  const gh = repeatsOf12();
  const capped = { ...env, COUNTS };
  let n = 0;
  const from = () => ({ 'CF-Connecting-IP': `198.51.100.${n++}` });
  for (let i = 0; i < MOST_REPEATS_A_DAY; i++) {
    const response = await handle(post(crash(), from()), capped, gh.fetchImpl);
    assert.equal(response.status, 200);
    assert.equal((await response.json()).added, true);
  }
  for (let i = 0; i < 5; i++) {
    const response = await handle(post(crash(), from()), capped, gh.fetchImpl);
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { ok: true, number: 12, url: 'u12', repeat: true, added: false });
  }
  assert.equal(gh.calls.filter((c) => c.path.endsWith('/comments')).length, MOST_REPEATS_A_DAY, 'comments stop at the cap');
  for (let i = MOST_REPEATS_A_DAY + 5; i < MOST_AN_HOUR; i++) await handle(post(crash(), from()), capped, gh.fetchImpl);
  const over = await handle(post(crash(), from()), capped, gh.fetchImpl);
  assert.equal(over.status, 429);
  const wait = Number(over.headers.get('Retry-After'));
  assert.ok(wait > 0 && wait <= 3600, 'Retry-After is the time to the next hour');
  // Junk doesn't count against the caps.
  store.clear();
  for (let i = 0; i < MOST_AN_HOUR + 5; i++) await handle(post({ ...crash(), kind: 'nope' }), capped, gh.fetchImpl);
  assert.equal(store.size, 0);
});

test('one sender gets a day\'s share; another sender still gets through (IPv6 counted by its /64)', async () => {
  const { COUNTS } = fakeKV();
  const gh = repeatsOf12();
  const capped = { ...env, COUNTS };
  for (let i = 0; i < MOST_FROM_ONE_A_DAY; i++) {
    assert.equal((await handle(post(crash(), { 'CF-Connecting-IP': `2001:db8:1:2::${i + 1}` }), capped, gh.fetchImpl)).status, 200);
  }
  const same64 = await handle(post(crash(), { 'CF-Connecting-IP': '2001:db8:1:2:ffff:ffff:ffff:ffff' }), capped, gh.fetchImpl);
  assert.equal(same64.status, 429, 'another address in the same /64 is the same sender');
  assert.equal((await handle(post(crash(), { 'CF-Connecting-IP': '2001:db8:1:3::1' }), capped, gh.fetchImpl)).status, 200);
  assert.equal((await handle(post(crash(), { 'CF-Connecting-IP': '203.0.113.50' }), capped, gh.fetchImpl)).status, 200);

  assert.equal(senderKey('203.0.113.9'), '203.0.113.9');
  assert.equal(senderKey('::ffff:203.0.113.9'), '203.0.113.9');
  assert.equal(senderKey('2001:0DB8:0001:0002:0:0:0:1'), '2001:db8:1:2::/64');
  assert.equal(senderKey('2001:db8::1'), '2001:db8:0:0::/64');
  assert.equal(senderKey(null), 'unknown');
});

test('a flood of reports from many senders: new issues stop at their own budget, repeats still get through', async () => {
  const { COUNTS } = fakeKV();
  let made = 0;
  const gh = fakeGitHub([
    [/^GET \/search\/issues/, ({ path }) => ({ body: { items: decodeURIComponent(path).includes('aere-fp-0123456789abcdef"')
      ? [{ number: 12, html_url: 'u12', body: 'Fingerprint: `aere-fp-0123456789abcdef`' }] : [] } })],
    [/comments$/, { status: 201, body: { id: 1 } }],
    [/labels$/, { status: 201 }],
    [/^POST \/repos\/sskarz\/aere-browser\/issues$/, () => ({ status: 201, body: { number: 400 + made, html_url: `u${400 + made++}` } })],
  ]);
  const capped = { ...env, COUNTS };
  const manual = { schema: 1, kind: 'manual', summary: 'spam', app: {}, system: {} };
  for (let i = 0; i < MOST_NEW_AN_HOUR; i++) {
    assert.equal((await handle(post(manual, { 'CF-Connecting-IP': `198.51.100.${i}` }), capped, gh.fetchImpl)).status, 201);
  }
  const more = await handle(post(manual, { 'CF-Connecting-IP': '198.51.100.200' }), capped, gh.fetchImpl);
  assert.equal(more.status, 429);
  assert.equal(made, MOST_NEW_AN_HOUR);
  const repeat = await handle(post(crash(), { 'CF-Connecting-IP': '198.51.100.201' }), capped, gh.fetchImpl);
  assert.equal(repeat.status, 200, 'a real repeat still gets through');
  // And the NEW_ISSUES limiter, when bound, holds new issues back too.
  const limitedNew = { ...env, NEW_ISSUES: fakeLimiter(0) };
  const minute = await handle(post(manual), limitedNew, gh.fetchImpl);
  assert.equal(minute.status, 429);
  assert.equal(minute.headers.get('Retry-After'), '60');
  assert.equal((await handle(post(crash()), limitedNew, gh.fetchImpl)).status, 200);
});

test('junk is checked before it can use up the shared minute limit', async () => {
  const EVERYONE = fakeLimiter(10);
  const PER_SENDER = fakeLimiter(2);
  const gh = repeatsOf12();
  const limits = { ...env, EVERYONE, PER_SENDER };
  for (let ip = 1; ip <= 5; ip++) {
    for (let i = 0; i < 2; i++) {
      assert.equal((await handle(post('{}', { 'CF-Connecting-IP': `192.0.2.${ip}` }), limits, gh.fetchImpl)).status, 400);
    }
  }
  assert.equal(EVERYONE.seen.size, 0, 'nothing invalid reached the shared limiter');
  assert.equal((await handle(post(crash(), { 'CF-Connecting-IP': '192.0.2.6' }), limits, gh.fetchImpl)).status, 200);
});

test('without KV or limiters the relay still files reports', async () => {
  const gh = repeatsOf12();
  for (let i = 0; i < MOST_FROM_ONE_A_DAY + 2; i++) assert.equal((await handle(post(crash()), env, gh.fetchImpl)).status, 200);
});

test('a refused report costs no KV write, and the counters are written only after a report is filed', async () => {
  let puts = 0;
  const store = new Map();
  const COUNTS = { get: async (k) => store.get(k) ?? null, put: async (k, v) => { puts++; store.set(k, v); } };
  const day = new Date().toISOString().slice(0, 10);
  store.set(`g:${day}`, JSON.stringify({ d: 200 }));
  const gh = repeatsOf12();
  for (let i = 0; i < 50; i++) {
    const response = await handle(post(crash(), { 'CF-Connecting-IP': `2001:db8:${i.toString(16)}::1` }), { ...env, COUNTS }, gh.fetchImpl);
    assert.equal(response.status, 429);
    assert.ok(Number(response.headers.get('Retry-After')) > 120, 'a cap that lasts past the minute says so');
  }
  assert.equal(puts, 0);
  assert.equal(gh.calls.length, 0);
  // A sender at its day cap isn't counted against EVERYONE either.
  store.clear();
  store.set(`s:${day}:203.0.113.9`, String(MOST_FROM_ONE_A_DAY));
  const EVERYONE = fakeLimiter(100);
  assert.equal((await handle(post(crash()), { ...env, COUNTS, EVERYONE }, gh.fetchImpl)).status, 429);
  assert.equal(EVERYONE.seen.size, 0);
  assert.equal(puts, 0);
  // EVERYONE refusing doesn't spend the sender's day share.
  store.clear();
  assert.equal((await handle(post(crash()), { ...env, COUNTS, EVERYONE: fakeLimiter(0) }, gh.fetchImpl)).status, 429);
  assert.equal(puts, 0);
  // A filed report: two writes (the day's shared counts and the sender's).
  assert.equal((await handle(post(crash()), { ...env, COUNTS }, gh.fetchImpl)).status, 200);
  assert.equal(puts, 2);
  assert.deepEqual(JSON.parse(store.get(`g:${day}`)).c, { 12: 1 });
  assert.equal(store.get(`s:${day}:203.0.113.9`), '1');
});

test('a count that could not be read is not written back as zero', async () => {
  const day = new Date().toISOString().slice(0, 10);
  const { store } = fakeKV();
  store.set(`g:${day}`, JSON.stringify({ d: 150, nd: 70 }));
  let reads = 0;
  const COUNTS = { get: async (k) => { if (++reads > 2) throw new Error('KV is away'); return store.get(k) ?? null; }, put: async (k, v) => { store.set(k, v); } };
  assert.equal((await handle(post(crash()), { ...env, COUNTS }, repeatsOf12().fetchImpl)).status, 200);
  assert.deepEqual(JSON.parse(store.get(`g:${day}`)), { d: 150, nd: 70 });
  assert.equal(store.size, 1);
});

test('KV failing never stops a report', async () => {
  const gh = repeatsOf12();
  const broken = { get: async () => { throw new Error('KV down'); }, put: async () => { throw new Error('KV write limit'); } };
  const writesFail = { get: async () => null, put: async () => { throw new Error('KV write limit'); } };
  const quiet = console.error;
  console.error = () => {};
  try {
    for (const COUNTS of [broken, writesFail]) {
      assert.equal((await handle(post(crash()), { ...env, COUNTS }, gh.fetchImpl)).status, 200);
    }
  } finally {
    console.error = quiet;
  }
});

test('GitHub failing is a 502 with a plain reason', async () => {
  const gh = fakeGitHub([[/search/, { body: { items: [] } }], [/labels/, { status: 201 }], [/issues$/, { status: 500 }]]);
  const response = await handle(post(crash()), env, gh.fetchImpl);
  assert.equal(response.status, 502);
  assert.equal((await response.json()).error, 'GitHub could not take the report right now');
});

test('the App signs a valid RS256 token and exchanges it once for an installation token', async () => {
  const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  const pem = privateKey.export({ type: 'pkcs8', format: 'pem' });
  const jwt = await appJWT('12345', pem, Date.parse('2026-12-19T08:00:00Z'));
  const [head, payload, signature] = jwt.split('.');
  const verify = createVerify('RSA-SHA256');
  verify.update(`${head}.${payload}`);
  assert.ok(verify.verify(publicKey, Buffer.from(signature, 'base64url')));
  const claims = JSON.parse(Buffer.from(payload, 'base64url').toString());
  assert.equal(claims.iss, '12345');
  assert.ok(claims.exp - claims.iat <= 600);

  const gh = fakeGitHub([
    [/^GET \/repos\/sskarz\/aere-browser\/installation$/, { body: { id: 77 } }],
    [/^POST \/app\/installations\/77\/access_tokens$/, { status: 201, body: { token: 'inst-token', expires_at: '2099-01-01T00:00:00Z' } }],
    [/search/, { body: { items: [] } }], [/labels/, { status: 201 }],
    [/issues$/, { status: 201, body: { number: 5, html_url: 'u5' } }],
  ]);
  const appEnv = { GITHUB_REPO: 'sskarz/aere-browser', GITHUB_APP_ID: '12345', GITHUB_APP_PRIVATE_KEY: pem };
  assert.equal((await handle(post(crash()), appEnv, gh.fetchImpl)).status, 201);
  assert.equal((await handle(post(crash()), appEnv, gh.fetchImpl)).status, 201);
  assert.equal(gh.calls.filter((c) => c.path.endsWith('/access_tokens')).length, 1, 'token cached');
  const mint = gh.calls.find((c) => c.path.endsWith('/access_tokens'));
  assert.deepEqual(mint.body, { repositories: ['aere-browser'], permissions: { issues: 'write' } });
  assert.ok(gh.calls.filter((c) => c.path.endsWith('/issues')).every((c) => c.auth === 'token inst-token'));
});

test('a PKCS#1 key gets a plain explanation, not a crash', async () => {
  await assert.rejects(appJWT('1', '-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----'), /PKCS#1/);
});
