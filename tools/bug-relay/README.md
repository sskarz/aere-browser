# Aere bug relay

A Cloudflare Worker that turns a bug report sent from inside Aere into a GitHub issue, so people **without a GitHub account**
can report bugs. The app can't hold a GitHub token itself (anyone could pull it out of the app and post anything); the relay
holds it, checks every report and files it as a bot. What the app sends and how: `docs/features/bug-reports.md`.

```
Aere ──POST /v1/report (JSON, no personal data)──▶ relay ──GitHub App token──▶ issue (or a comment on the same open one)
```

## What it does with a report

1. Refuses anything that isn't a JSON report from Aere (`X-Aere-Report: 1`), over 64 KB (read no further, even without a
   Content-Length), or over the per-sender minute limit (2 a minute; a sender is an IPv4 address or an IPv6 /64).
2. Checks every field (`src/report.js` `validate`), drops unknown keys, strips control characters, cuts each string to its
   limit (plus a margin) and cleans it again (links, emails, quoted file names, paths, secrets, ids, IP addresses, host
   names, phone numbers; the same rules as the app's `BugReportScrubber.swift`).
3. Only then the limits shared with everyone, in this order: the hour and day caps and the sender's day cap (read
   only), the `EVERYONE` minute limit, and for a new issue the `NEW_ISSUES` minute limit and the new-issue caps. The numbers:
   10 a day per sender, 10 a minute in all, 40 an hour and 200 a day; new issues have a smaller budget of their own (5 a
   minute, 20 an hour, 80 a day), so a flood of made-up reports can't use up what repeats of real failures need. The
   minute limits are per Cloudflare location, not global. Junk never spends them. The day, hour and per-sender caps need
   the `COUNTS` KV namespace; without it the relay works with the minute limits only. A refusal past the minute answers
   429 with `Retry-After` set to the next UTC hour or day, which the app shows as "try again later".
4. With a fingerprint (a crash or a problem), searches the open `bug-report` issues for it (the `aere-fp-…` tag as a whole
   word): found, it adds a "Seen again" comment (at most 20 a day on one issue with `COUNTS`; later ones are answered
   `added: false`, which the app tells the person); not found, it files a new issue
   labelled `bug-report` + `crash` / `problem` / `from-app`.
5. Answers `{ ok, number, url, repeat, added }`. It stores no report (only the counters above; a sender's holds the IP address and goes after 48 hours) and logs only GitHub and KV errors, without the address.

KV writes: two per filed report (the day's shared counts in one key, `g:<day>`, and the sender's, `s:<day>:<sender>`),
none for a report that is refused or that GitHub didn't take. The 200-a-day cap is about 400 writes, inside the free
Workers plan's 1,000. If KV fails (out of writes, or two writes to one key in a second), the report still goes through
and the counter is skipped; the minute limits still hold.

## Deploy in one command

`node tools/bug-relay/setup.mjs` on a Mac with a browser (Node 20+, a Cloudflare account) does every step below: it makes
the GitHub App through GitHub's manifest flow (you press "Create GitHub App", then "Install" on aere-browser), signs in to
Cloudflare if needed (you press "Allow"), makes the COUNTS KV namespace, deploys, uploads the secrets, files and closes a
test issue, sets `BugReportSender.relayURL`, and deletes its local copy of the key. Commit the changed `wrangler.toml`
and `BugReportSender.swift` afterwards. If a step fails, run it again: it picks up where it stopped (the App's id and
key wait in `.secrets/`, never committed, deleted at the end). Once set up, later deploys are just
`npx wrangler@4 deploy`; the script refuses to make a second App unless given `--new-app`. Personal-account repositories
only: for an organization's, register the App by hand below.

**Live since 2026-12-19:** `https://aere-bug-relay.aere-bug-relay.workers.dev`, App "Aere Browser Bug Reports".

## Deploy by hand (once, about 10 minutes)

1. **Create a GitHub App** (github.com ▸ Settings ▸ Developer settings ▸ GitHub Apps ▸ New):
   - Name: e.g. `aere-bug-reports`. Homepage: the repo. Webhook: **off** (untick Active).
   - Repository permissions: **Issues: Read and write**, nothing else. (Metadata: read-only is added by GitHub.)
   - "Where can this app be installed": Only on this account. Create it.
   - Note the **App ID**. Under "Private keys", **Generate a private key** (a `.pem` downloads).
   - **Install App** ▸ your account ▸ Only select repositories ▸ `aere-browser`.
2. **Convert the key** (GitHub gives PKCS#1, Workers need PKCS#8):
   `openssl pkcs8 -topk8 -nocrypt -in aere-bug-reports.*.private-key.pem -out key-pkcs8.pem`
3. **Deploy** from this folder (needs a free Cloudflare account; Node 20+):
   ```bash
   cd tools/bug-relay
   npx wrangler@4 login
   npx wrangler@4 secret put GITHUB_APP_ID            # the App ID
   npx wrangler@4 secret put GITHUB_APP_PRIVATE_KEY < key-pkcs8.pem
   npx wrangler@4 deploy                              # prints https://aere-bug-relay.<you>.workers.dev
   rm key-pkcs8.pem                                   # keep the original .pem somewhere safe, or delete it too
   ```
   `wrangler.toml` sets `GITHUB_REPO` and the three rate limits (their `namespace_id`s must be unique in your Cloudflare
   account; change them if another Worker uses 31001 / 31002 / 31003).
   **The hour and day caps:** before `deploy`, run `npx wrangler@4 kv namespace create COUNTS` and put the id it prints
   into the `[[kv_namespaces]]` block in `wrangler.toml` (it holds the live relay's id; another account needs its own).
4. **Check it**: `curl https://aere-bug-relay.<you>.workers.dev/` answers `{"ok":true,"service":"aere-bug-relay"}`.
   Send a test report: `node -e "import('./test/fixture.mjs').then(m=>console.log(JSON.stringify(m.crash())))" | curl -s -X POST https://aere-bug-relay.<you>.workers.dev/v1/report -H 'Content-Type: application/json' -H 'X-Aere-Report: 1' -d @-`
   (it files a real issue; close it).
5. **Point Aere at it**: set `BugReportSender.relayURL` in `Aere Browser/Features/BugReports/BugReportSender.swift` to
   `https://aere-bug-relay.<you>.workers.dev/v1/report` and ship a build. Beta and release builds then show
   **Send Report**; Dev builds send only when started with `--bug-relay-url=`.

Instead of the App (simpler, but issues then show *your* account as the author): a fine-grained personal access token with
**only** `aere-browser` and **Issues: Read and write**, as `npx wrangler@4 secret put GITHUB_TOKEN`.

## Run it locally

```bash
node --test test/*.test.mjs          # the tests (no network)
node local-relay.mjs 8787            # the relay with a pretend GitHub: prints each issue, appends issues.jsonl here
```
A Dev build of Aere sends to the local one with `--bug-relay-url=http://127.0.0.1:8787/v1/report`.

## Abuse

The address is public, so anyone can post a well-formed report. What stops a flood: the per-sender minute and day limits (IPv6 by /64),
the global limits (checked only for valid reports), the smaller budget for new issues, the 64 KB cap, the strict schema, the dedupe (the same fingerprint only adds comments), and GitHub's own limits on the App.
If spam ever gets through, lower the limits in `wrangler.toml`, or uninstall the App to stop all filing at once. Apple's App
Attest (proving a request comes from a real Aere) isn't used: developers report it unavailable on Macs, and it needs
server-side checks.
