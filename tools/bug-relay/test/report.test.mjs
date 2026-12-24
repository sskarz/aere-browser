import { test } from 'node:test';
import assert from 'node:assert/strict';
import { crash } from './fixture.mjs';
import { issueBody, issueTitle, labelsFor, ReportError, repeatComment, scrub, validate } from '../src/report.js';


test('scrub removes personal data the app might have missed', () => {
  const cases = [
    ['mail me at jane.doe@example.com', 'mail me at <email>'],
    ['opened https://bank.example/account?id=42 then', 'opened <link> then'],
    ['at /Users/jane/Library/Caches/x', 'at <path>'],
    ['/Volumes/Jane Disk/Tax Return 2026.pdf', '<path>'],
    ['file /Users/jane/Desktop/notes.txt, then it closed', 'file <path>, then it closed'],
    ['see /Users/jane/a b.txt, then more', 'see <path>, then more'],
    ["open '/var/folders/ab/cd/T/x.txt' failed", "open '<path>' failed"],
    ['loading www.mybank.com failed', 'loading <host> failed'],
    ['mail.my-clinic.org.uk was slow', '<host> was slow'],
    ['key sk-ant-api03-abcdefghijklmnop', 'key <secret>'],
    ['token ghp_abcdefghijklmnopqrstuvwxyz0123', 'token <secret>'],
    ['id 6F9619FF-8B86-D011-B42D-00CF4FC964FF here', 'id <id> here'],
    ['server 192.168.1.20 down', 'server <ip> down'],
    ['on Janes-MacBook-Pro.local now', 'on <host> now'],
    ['call +1 415 555 0100 now', 'call <phone> now'],
    ['hash 0123456789abcdef0123456789abcdef01', 'hash <secret>'],
  ];
  for (const [input, expected] of cases) assert.equal(scrub(input), expected, input);
});

// The same table as BugReportUnitTests.testScrubberTakesOutHarderPersonalData (Swift): keep the two in step.
test('scrub takes out file names, harder paths, more secret shapes and odd addresses', () => {
  const cases = [
    ['Error Domain=NSCocoaErrorDomain Code=260 "The file “Jane Doe Tax 2025.pdf” couldn’t be opened." UserInfo={NSFilePath=/Users/jdoe/Documents/Jane\'s Taxes/2025.pdf, NSUnderlyingError=0x600}',
      'Error Domain=NSCocoaErrorDomain Code=260 "The file “<file>” couldn’t be opened." UserInfo={NSFilePath=<path>, NSUnderlyingError=0x600}'],
    ['The folder “Jane Stuff” is gone', 'The folder “<file>” is gone'],
    ['saved “Acme Plan.key” here', 'saved “<file>” here'],
    ['copy /Users/jdoe/Clients (Acme Corp)/contract.pdf failed', 'copy <path>'],
    ['at /Users/jdoe/Desktop/Report. Final.pdf now', 'at <path>'],
    ['open /Users/jdoe/Jane\'s Taxes/x.pdf', 'open <path>'],
    ['typed /users/jdoe/notes.txt', 'typed <path>'],
    ['in ~/Documents/Jane Taxes/x.pdf', 'in <path>'],
    ['disk /Volumes/Jane Backup/x.dmg', 'disk <path>'],
    ['tmp /private/tmp/jdoe-x/y', 'tmp <path>'],
    ['tmp /private/var/db/jdoe/y', 'tmp <path>'],
    ['load file:%2FUsers%2Fjdoe%2FDocuments%2Fx.pdf failed', 'load file:<path> failed'],
    ['(see /Users/jdoe/x.txt) then', '(see <path>) then'],
    ['end /Users/jdoe/x.txt.', 'end <path>.'],
    ['Authorization: Bearer abcdef0123456789xyz', 'Authorization: <secret>'],
    ['stripe sk_live_abcdefghijklmnop1234', 'stripe <secret>'],
    ['stripe sk_test_abcdefghijklmnop1234', 'stripe <secret>'],
    ['google AIzaSyA1234567890abcdefghijklmnopqrstuv', 'google <secret>'],
    ['gitlab glpat-abcdefghij0123456789', 'gitlab <secret>'],
    ['npm npm_abcdefghijklmnopqrstuvwxyz0123456789', 'npm <secret>'],
    ['github gho_abcdefghijklmnopqrstuvwxyz0123', 'github <secret>'],
    ['github github_pat_11ABCDEFG0123456789_abcdefghij', 'github <secret>'],
    ['slack xoxb-1234-5678-abcdefgh and xoxp-1234-5678-abcdefgh', 'slack <secret> and <secret>'],
    ['q password=hunter2&x=1 token=abc123 secret=zzz', 'q password=<secret>&x=1 token=<secret> secret=<secret>'],
    ['contact mailto:jdoe@x', 'contact <email>'],
    ['jdoe＠example.com wrote', '<email> wrote'],
    ['jürgen@beispiel.at', '<email>'],
    ['from jürgen@<host> today', 'from <email> today'],
    ['mail first_last@example.com now', 'mail <email> now'],
    ['NSLocalizedDescriptionKey=Something stays', 'NSLocalizedDescriptionKey=Something stays'],
  ];
  for (const [input, expected] of cases) assert.equal(scrub(input), expected, input);
});

test('a hostile 62 KB description is checked in well under 100 ms (no runaway regex)', () => {
  for (const unit of ['a-', 'a.', 'a@', 'A1a-', '/Users/', '“a', ', /', "a'", '%2FUsers%2F']) {
    const text = unit.repeat(Math.ceil(62 * 1024 / unit.length));
    const start = performance.now();
    validate({ ...crash(), description: text, problem: { ...crash().problem, messages: Array(6).fill(text), frames: Array(64).fill(text) } });
    const took = performance.now() - start;
    assert.ok(took < 100, `${JSON.stringify(unit)}: ${took.toFixed(1)} ms`);
    // The rules themselves stay quick on the whole text too (the app runs them before any cut).
    const whole = performance.now();
    scrub(text);
    assert.ok(performance.now() - whole < 250, `${JSON.stringify(unit)}: scrub ${(performance.now() - whole).toFixed(1)} ms`);
  }
});

test('scrub keeps what a stack needs'
, () => {
  const frames = [
    '0  Aere Browser  BrowserWindowController.performSwitch(to:) + 120',
    '1  libswiftCore.dylib  _assertionFailure(_:_:file:line:flags:) + 172',
    '2  Aere Browser  $s12Aere_Browser24BrowserWindowControllerC13performSwitch2toy10Foundation4UUIDV_tF + 88',
    '3  AppKit  -[NSApplication run] + 480',
    '4  libc++  std::__1::basic_string<char>::append(char const*) + 12',
    '5  WebCore  __ZN7WebCore12ChromeClient23runJavaScriptAlertEPNS_10FrameERKN3WTF6StringE + 40',
    '6  Foundation  thread com.apple.main-thread on NSRunLoop.run',
    '0x0000000104a8c120',
  ];
  for (const frame of frames) assert.equal(scrub(frame), frame);
});

test('validate keeps a good report and cleans its text', () => {
  const input = crash();
  input.description = 'see jane@example.com';
  const report = validate(input);
  assert.equal(report.kind, 'crash');
  assert.equal(report.description, 'see <email>');
  assert.equal(report.state.tabs, 23);
  assert.equal(report.problem.frames.length, 1);
});

test('validate refuses what is not a report', () => {
  const bad = [
    null, [], {}, { ...crash(), schema: 2 }, { ...crash(), kind: 'spam' }, { ...crash(), summary: '' },
    { ...crash(), fingerprint: 'XYZ' }, { ...crash(), app: { version: '<script>' } }, { ...crash(), app: { build: 'abc' } },
    { ...crash(), system: { memoryGB: 1e12 } }, { ...crash(), problem: undefined }, { ...crash(), summary: 42 },
  ];
  for (const input of bad) assert.throws(() => validate(input), ReportError, JSON.stringify(input));
});

test('validate drops unknown keys, odd state values and control characters', () => {
  const input = { ...crash(), extra: 'x', state: { tabs: 3, 'bad key': 1, nested: { a: 1 }, url: 'https://x.example/a b', ok: 'fine' } };
  input.summary = 'Crash\u0007 here\u202E';
  const report = validate(input);
  assert.equal(report.extra, undefined);
  assert.deepEqual(report.state, { tabs: 3, ok: 'fine' });
  assert.equal(report.summary, 'Crash here');
});

test('a manual report needs no problem and is never folded into another', () => {
  const report = validate({ schema: 1, kind: 'manual', summary: 'Tabs vanish', fingerprint: 'abcdefabcdef', app: {}, system: {} });
  assert.equal(report.fingerprint, undefined);
  assert.deepEqual(labelsFor(report), ['bug-report', 'from-app']);
});

test('long text is cut', () => {
  const report = validate({ ...crash(), description: 'word '.repeat(2_000) });
  assert.equal(report.description.length, 4001);
});

test('cleaning a long link away brings no half address or key into the report', () => {
  const link = `https://example.com/${'a'.repeat(3_000)} `;
  for (const secret of ['jane.doe@gmail.com', `sk-${'x'.repeat(45)}`]) {
    // The first cut falls into the address or key, wherever it does.
    for (let part = 1; part < secret.length; part++) {
      const words = 'word '.repeat(300).slice(0, 4_000 + 256 - link.length - part - 1) + ' ';
      const { description } = validate({ ...crash(), description: link + words + secret + ' tail'.repeat(100) });
      assert.ok(!description.includes(secret.slice(0, 4)), description.slice(-40));
      assert.ok(description.endsWith('…'));
    }
  }
});

test('the issue is inert: no mentions, links, HTML or broken fences escape', () => {
  const input = crash();
  input.description = '@sskarz ~~~~\n<img src=x onerror=alert(1)> [click](javascript:alert(1)) ```';
  input.state.tabSleep = 'x|y';
  const report = validate(input);
  const body = issueBody(report);
  // The description sits in one ~~~~ block: its own fence can't close it.
  const blocks = body.split('~~~~text\n');
  assert.ok(blocks[1].startsWith("@sskarz ''''\n<img"));
  assert.ok(!/```/.test(blocks[1].split('\n~~~~')[0]));
  assert.match(body, /Fingerprint: `aere-fp-0123456789abcdef`/);
  assert.match(issueTitle(report), /^\[Crash\] EXC_BREAKPOINT/);
});

test('state values that break a table are refused', () => {
  const input = crash();
  input.state.tabSleep = 'x|y';
  assert.equal(validate(input).state.tabSleep, undefined);
});

test('a repeat comment names the version and Mac', () => {
  const text = repeatComment(validate(crash()));
  assert.match(text, /Seen again: Aere `1\.0\.0 \(991\)`, macOS `27\.2 \(27C55\)`, `Mac14,3`/);
});
