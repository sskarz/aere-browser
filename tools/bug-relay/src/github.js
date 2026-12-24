// Aere bug relay: talking to GitHub as the relay's GitHub App (or, simpler to set up, a fine-grained token).
//
// The App is the recommended way: issues show "aere-bug-reports[bot]" as their author, the key can only touch the
// repositories the App is installed on, and nothing is tied to a person's account.

import { BASE_LABEL, fingerprintTag, issueBody, issueTitle, labelsFor, repeatComment } from './report.js';

const API = 'https://api.github.com';
const LABEL_COLOURS = { [BASE_LABEL]: 'd73a4a', crash: 'b60205', problem: 'fbca04', 'from-app': '0e8a16' };

export class GitHubError extends Error {
  constructor(message, status) {
    super(message);
    this.status = status;
  }
}

// ---------------------------------------------------------------------------------------------------------------------
// GitHub App sign-in: a short JWT signed with the App's key, exchanged for an installation token (cached for its hour).

const base64url = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const base64urlText = (text) => base64url(new TextEncoder().encode(text));

/// `pem`: the App's private key as PKCS#8 ("BEGIN PRIVATE KEY"). GitHub hands out PKCS#1 ("BEGIN RSA PRIVATE KEY");
/// README.md says how to convert it once with openssl.
export async function appJWT(appID, pem, now = Date.now()) {
  if (/BEGIN RSA PRIVATE KEY/.test(pem)) {
    throw new GitHubError('GITHUB_APP_PRIVATE_KEY is PKCS#1: convert it with `openssl pkcs8 -topk8 -nocrypt` (see README)', 500);
  }
  const body = pem.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, '').replace(/\s+/g, '');
  const der = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
  const seconds = Math.floor(now / 1000);
  // Issued a minute early against clock drift; GitHub allows at most 10 minutes.
  const payload = { iat: seconds - 60, exp: seconds + 9 * 60, iss: String(appID) };
  const unsigned = `${base64urlText(JSON.stringify({ alg: 'RS256', typ: 'JWT' }))}.${base64urlText(JSON.stringify(payload))}`;
  const signature = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(unsigned));
  return `${unsigned}.${base64url(signature)}`;
}

let cachedToken = null;  // { token, expires, repo }

export function forgetCachedToken() {
  cachedToken = null;
}

async function call(fetchImpl, method, path, token, body, scheme = 'token') {
  const response = await fetchImpl(`${API}${path}`, {
    method,
    headers: {
      Accept: 'application/vnd.github+json',
      Authorization: `${scheme} ${token}`,
      'User-Agent': 'aere-bug-relay',
      'X-GitHub-Api-Version': '2022-11-28',
      ...(body ? { 'Content-Type': 'application/json' } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await response.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch { /* not JSON */ }
  return { status: response.status, ok: response.ok, json };
}

/// The token to call the API with: GITHUB_TOKEN when set, else an installation token of the App.
export async function token(env, fetchImpl = fetch, now = Date.now()) {
  if (env.GITHUB_TOKEN) return env.GITHUB_TOKEN;
  if (!env.GITHUB_APP_ID || !env.GITHUB_APP_PRIVATE_KEY) throw new GitHubError('the relay has no GitHub credentials', 500);
  if (cachedToken && cachedToken.repo === env.GITHUB_REPO && cachedToken.expires - now > 5 * 60 * 1000) return cachedToken.token;
  const jwt = await appJWT(env.GITHUB_APP_ID, env.GITHUB_APP_PRIVATE_KEY, now);
  const installation = await call(fetchImpl, 'GET', `/repos/${env.GITHUB_REPO}/installation`, jwt, null, 'Bearer');
  if (!installation.ok) throw new GitHubError(`the App isn't installed on ${env.GITHUB_REPO} (${installation.status})`, 502);
  const minted = await call(fetchImpl, 'POST', `/app/installations/${installation.json.id}/access_tokens`, jwt,
    { repositories: [env.GITHUB_REPO.split('/')[1]], permissions: { issues: 'write' } }, 'Bearer');
  if (!minted.ok) throw new GitHubError(`GitHub refused an installation token (${minted.status})`, 502);
  cachedToken = { token: minted.json.token, expires: Date.parse(minted.json.expires_at) || now + 50 * 60 * 1000, repo: env.GITHUB_REPO };
  return cachedToken.token;
}

// ---------------------------------------------------------------------------------------------------------------------
// Filing.

let labelsMade = new Set();

export function forgetMadeLabels() {
  labelsMade = new Set();
}

/// The labels exist before an issue uses them (once per worker instance; "already exists" is fine).
async function ensureLabels(fetchImpl, env, auth, labels) {
  for (const name of labels) {
    if (labelsMade.has(name)) continue;
    const made = await call(fetchImpl, 'POST', `/repos/${env.GITHUB_REPO}/labels`, auth,
      { name, color: LABEL_COLOURS[name] ?? 'ededed', description: 'Sent from inside Aere' });
    if (made.ok || made.status === 422) labelsMade.add(name);
  }
}

/// An open issue filed for the same fingerprint, or null.
async function findOpenIssue(fetchImpl, env, auth, fingerprint) {
  const q = encodeURIComponent(`repo:${env.GITHUB_REPO} is:issue is:open label:${BASE_LABEL} in:body "${fingerprintTag(fingerprint)}"`);
  const found = await call(fetchImpl, 'GET', `/search/issues?q=${q}&per_page=5`, auth);
  if (!found.ok) return null;  // search is a nicety: when it fails, a new issue is filed
  // Search matches loosely: the tag must be in the body as a whole word (not inside a longer fingerprint).
  const escaped = fingerprintTag(fingerprint).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const tag = new RegExp(`(?<![\\w-])${escaped}(?![\\w-])`);
  return (found.json?.items ?? []).find((item) => !item.pull_request && typeof item.body === 'string' && tag.test(item.body)) ?? null;
}

/// Files the (validated) report: a comment on the open issue with the same fingerprint, or a new issue.
/// Returns { number, url, repeat, added }, or null when no new issue may be opened now (`mayOpen`).
/// `mayComment(number)`: false when that issue has had enough repeat comments for now: the report is then not added,
/// and the answer says so (`repeat: true, added: false`).
export async function file(report, env, fetchImpl = fetch, { mayComment = async () => true, mayOpen = async () => true } = {}) {
  const auth = await token(env, fetchImpl);
  if (report.fingerprint) {
    const open = await findOpenIssue(fetchImpl, env, auth, report.fingerprint);
    if (open) {
      if (!(await mayComment(open.number))) return { number: open.number, url: open.html_url, repeat: true, added: false };
      const commented = await call(fetchImpl, 'POST', `/repos/${env.GITHUB_REPO}/issues/${open.number}/comments`, auth,
        { body: repeatComment(report) });
      if (commented.ok) return { number: open.number, url: open.html_url, repeat: true, added: true };
    }
  }
  if (!(await mayOpen())) return null;
  const labels = labelsFor(report);
  await ensureLabels(fetchImpl, env, auth, labels);
  const made = await call(fetchImpl, 'POST', `/repos/${env.GITHUB_REPO}/issues`, auth,
    { title: issueTitle(report), body: issueBody(report), labels });
  if (!made.ok) throw new GitHubError(`GitHub refused the issue (${made.status})`, 502);
  return { number: made.json.number, url: made.json.html_url, repeat: false, added: true };
}
