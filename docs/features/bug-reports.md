# Report Bug (2026-12-19)

Aere offers to report a bug when it fails, and files the report as a GitHub issue for the person. **No GitHub account is
needed**: the app sends the report to a small relay (`tools/bug-relay`, a Cloudflare Worker) that files the issue as a bot.
No personal data is sent, and nothing is sent until the person presses **Send Report**.

## When Aere offers

| What happened | How Aere knows | What the person sees |
|---|---|---|
| Aere quit unexpectedly (a Swift fatal error, a bad memory access, an uncaught Objective-C exception, a signal) | Each launch writes `<storage>/Bug Reports/running.json`; a clean quit removes it. The next launch that finds it looks in `~/Library/Logs/DiagnosticReports` for the `.ips` crash report macOS wrote since then (`CrashReportReader`), 2 s and again 15 s after launch | The **"Aere quit unexpectedly"** card, once per crash (incident ids remembered in `aere.bugReports.offeredCrashes`, last 20) |
| Something failed while Aere kept running | AppKit catches an exception thrown while it handles an event and calls `-[NSApplication reportException:]`; `ExceptionReporting` swaps in a version that tells `BugReportCenter`, then does what AppKit does | A toast **"Something went wrong in Aere. [Report Bug]"** for 12 s; once per kind of failure per launch, three at most |
| The person wants to report something | Help ▸ **Report a Bug…**, the Command Bar ("report a bug", `AppCommand.reportBug`), Settings ▸ General ▸ **Report a Bug…** | The **"Report a Bug"** card |

Settings ▸ General ▸ **"Offer to report problems to the Aere team"** (`aere.bugReports.offer`, on by default) turns the
offers off; Help ▸ Report a Bug… still works. A kill -9, a power cut or a force quit leaves the note but no crash report:
nothing is offered.

## The card (`BugReportCard`, `aere.bugReportCard`)

- A line on what happened and what sending does ("It becomes a public issue on Aere's GitHub page. You don't need an
  account. Nothing personal is sent: no sites, tabs, files or chats.").
- A box: "What were you doing when it happened? (optional)" (`aere.bugReport.description`).
- **Show What's Sent** (`aere.bugReport.details`): every line that leaves the Mac (`BugReport.shownLines`), before it does.
  A unit test checks that every frame, message and state value in the JSON is on that list.
- **Send Report** → "Sending…" → "Thanks! Your report is issue #N on GitHub." (or "…added to issue #N" when the relay found
  the same failure already open) with **View Issue** and **Done**. When that issue already had its 20 "seen again"
  comments today, the relay only counts the report (`added: false`) and the card says so: "This crash was already reported
  as issue #N. Your note wasn't added because that issue got many reports today." (`BugReportCard.sentMessage`; an answer
  without `added` counts as added.) A failure says why in plain words (offline, busy, refused)
  and Send can be pressed again.
- The relay is live (2026-12-19) at `https://aere-bug-relay.aere-bug-relay.workers.dev/v1/report`, filed by the GitHub
  App "Aere Browser Bug Reports" (installed on aere-browser only). Dev builds and tests never use it: Dev sends only with
  `--bug-relay-url=`, tests use their fixture relay.
- Without a relay (Dev builds without the flag, or `BugReportSender.relayURL` nil): **Copy Report** (Markdown on the clipboard) and
  **Open on GitHub** (github.com's new-issue page with title, text and the `bug-report` label filled in; needs an account).

## What a report holds (`BugReport`, JSON schema 1)

| Part | Contents |
|---|---|
| `kind`, `summary`, `fingerprint` | crash / problem / manual; "EXC_BREAKPOINT in BrowserWindowController.performSwitch(to:)"; SHA-256 of the failure type and the first five frames in Aere's own code without indexes and symbol offsets (16 hex digits). A person's own report has none |
| `description` | What the person typed, cleaned |
| `app` | Version, build (of the build that crashed, read from the crash report), release / dev |
| `system` | macOS version, Mac model (`hw.model`, e.g. Mac14,3), chip, memory in GB, CPU cores, displays, Low Power Mode, thermal state |
| `state` | Counts and switches only: windows (not private ones; whether any are open isn't sent), Spaces, profiles, tabs, tabs awake, folders, notes, sketchbooks, minutes open, Aere's memory (phys_footprint, MB), reduce motion, tab sleep pace |
| `problem` | Exception type and signal, the reason (an Objective-C exception's), the messages Swift or AppKit left (`asi`: "Fatal error: …", "*** Terminating app due to uncaught exception …") and the termination line, the thread ("main" or the queue), the failing thread's frames (48 at most) and where an exception was thrown |

**Never sent:** addresses, page or tab titles, page text, file or folder names, chats, the account's user name or full name,
the Mac's name, the crash reporter key, incident, boot or sleep ids, the user id, pid, register state, other threads, binary
paths and image UUIDs. A Release build is stripped, so its own frames read "Aere Browser  +0x1a2b3c"; the build number finds
the dSYM to symbolicate them (`atos -o <dSYM> -l 0x100000000 0x100000000+0x1a2b3c`).

**Cleaning** (`BugReportScrubber`, and the same rules again in the relay, `tools/bug-relay/src/report.js`; the pattern lists
are identical, and both test files share one table): links → `<link>`, `mailto:` and email addresses (also with a
full-width ＠, any letters as in `jürgen@bücher.de`, or a domain already made `<host>`) → `<email>`, a file name in curly quotes (“Tax 2025.pdf”, or anything quoted after "file", "folder",
"document", "item", "named") → `“<file>”`, any path under `/Users` (any case), `~/`, `/home`, `/Volumes`, `/Network`,
`/private/var`, `/private/tmp`, `/var/folders`, `/tmp`, or URL-encoded (`%2FUsers%2F…`) → `<path>` (the whole path:
spaces, apostrophes and brackets included, up to the line's end, a double quote, a brace, a closing quote mark, a final
".", or a ", " / "; " / ") " with no "/" after it; too much goes rather than too little; so a path now runs on past ". " to
the end of the line, on purpose: don't "fix" it back), known secret shapes (sk-,
sk_live_/sk_test_, ghp_/gho_/…, github_pat_, xox?-, AKIA, AIza…, glpat-, npm_, JWTs, `Bearer …`, the value of
`password=` / `token=` / `secret=` / `api_key=` …), long hex or base64 runs → `<secret>` (Swift's mangled `$s…` and C++'s `__Z…` names
are kept), UUIDs → `<id>`, IPv4/IPv6 → `<ip>`, `*.local` / `.lan` / `.home` / `.internal` names and bare lower-case domain
names (`www.mybank.com`) → `<host>`, phone numbers → `<phone>`; then, as whole words, the account's short and full name and
the Mac's computer and local host names → `<name>`. Frames, symbols and hex offsets pass unchanged (unit-tested both ways).
Every repetition in the rules is bounded (or starts only at a run's beginning), and each text is cut to its limit plus
256 characters before it is cleaned, so hostile text can't make cleaning slow (a 62 KB description: a few ms).
What the person writes is cut at 4,000 characters; a report of their own is titled by its first line (cleaned, 80
characters at most).

## The relay (`tools/bug-relay`, README there)

`POST /v1/report` with `Content-Type: application/json` and `X-Aere-Report: 1`. It refuses anything over 64 KB, anything that
isn't schema 1, unknown kinds, odd versions, out-of-range numbers and nested state; drops unknown keys; strips control and
bidi characters; cuts each string to its limit plus a margin, cleans it again, then cuts it to its limit. Limits, in order:
2 reports a minute per sender (an IPv4 address, or an IPv6 /64) before the body is read; then, only for a report that
passed its checks, 40 an hour and 200 a day and 10 a day per sender (KV), then 10 a minute in all; new issues have their own
smaller budget (5 a minute, 20 an hour, 80 a day), so repeats of real failures still get through a flood; and 20 "seen
again" comments a day on one issue (later ones are answered `added: false`). The caps are only read before a report is
filed and written after (two KV writes a filed report, none for a refused one), and KV failing never stops a report. A
429 past the minute carries `Retry-After` to the next UTC hour or day, and the app then says "Too many reports were sent
today. Please try again later." instead of "Try again in a minute". The
minute limits are Workers rate-limiting bindings; the rest needs the optional `COUNTS` KV namespace (without it the relay
works with the minute limits only). With a fingerprint it searches open `bug-report` issues for `aere-fp-<fingerprint>`
(the tag must be in the body as a whole word) and adds a "Seen again: Aere …, macOS …, Mac…" comment instead of a new issue. The issue body puts every string the app sent
in `~~~~` blocks or inline code (no mentions, links, HTML or images can come through) and labels it `bug-report` plus
`crash` / `problem` / `from-app`. It signs in as a GitHub App (installation token for Issues: write on the one repository,
cached for its hour) or with a fine-grained token. It stores nothing.

`node tools/bug-relay/local-relay.mjs [port]` runs the same relay on a Mac with a pretend GitHub (prints each issue and
appends it to `issues.jsonl`); a Dev build sends to it with `--bug-relay-url=http://127.0.0.1:8787/v1/report`
(Dev only, also `--bug-crash-folder=<path>`; a `--ui-testing` session needs `--bug-reports` to look for crashes at all).

## Tests

- `BugReportUnitTests` (unit): cleaning both ways, own names as whole words, reading a symbolicated Swift crash and a stripped
  uncaught exception, other apps / hangs / damaged files refused, newest crash since the session started, fingerprints,
  `callStackSymbols` lines, what is shown = what is sent, the JSON keys, Open on GitHub's address, the relay's answer
  (new / added / only counted, and the card's words for each), hostile text cleaned quickly, the running note.
- `BugReportE2ETests` (window): a crash offered once, What's Sent, Send through a relay (the fixture server) and the request
  (header, no cookie, cleaned description), busy / refused / offline answers, the exception toast through a real
  `NSApp.reportException`, once per launch and three at most, offers off, the Command Bar's Report a Bug, Copy Report.
- `tools/bug-relay`: `node --test test/*.test.mjs` (27): validation, cleaning (the shared table), a hostile 62 KB report checked
  in under 100 ms, inert issue text, dedupe (exact fingerprint), refusals, rate limits (per sender and /64, junk not
  spending the shared limit, the new-issue budget, a capped issue answering `added: false`), a real RS256 GitHub App token
  verified with the public key, the token cached.

## Open

- Redeploying the relay after a change: `cd tools/bug-relay && npx wrangler@4 deploy` (signed in to Cloudflare on
  Sanskar's MacBook Pro). `setup.mjs` is for a first setup or, with `--new-app`, replacing the App.
- `setup.mjs` registers personal-account Apps only (an organization's repository needs the by-hand steps).
- Release dSYMs aren't kept by `tools/make-aere-browser-dmg.sh`; keep them per build to symbolicate Release crashes.
- Not offered yet: a web page's own crash (WebContent process), an agent that fails to start, hangs (`bug_type` 288).
