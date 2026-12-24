// Aere bug relay: what a report from the app may hold, how it is cleaned, and the GitHub issue it becomes.
//
// Pure functions only (no network), so `node --test` covers them. The app already leaves out personal data and cleans
// every line (BugReportScrubber.swift); this file does it again, because anyone can send anything to a public address.

export const SCHEMA = 1;
export const MAX_BODY_BYTES = 64 * 1024;
export const KINDS = ['crash', 'problem', 'manual'];

const KIND_TITLES = { crash: 'Crash', problem: 'Problem', manual: 'Report' };
const KIND_LABELS = { crash: 'crash', problem: 'problem', manual: 'from-app' };
export const BASE_LABEL = 'bug-report';

// ---------------------------------------------------------------------------------------------------------------------
// Cleaning: the same rules as the app's BugReportScrubber (keep the two in step). The engines differ in places: \b and \w
// are ASCII-only here but take any letter in the app (ICU), so a rule that must agree uses explicit classes (\p{L}, with
// the u flag) instead; and the app cuts text by characters, this file by UTF-16 units.

// Every repetition is bounded, or can only start at the beginning of a run, so no input makes a rule backtrack for long
// (the relay also cuts each field to its size before cleaning it).
const RULES = [
  // Links first: an address can hold an email, a token or a path.
  [/\b[a-z][a-z0-9+.-]{1,15}:\/\/[^\s"'<>()\]]+/gi, '<link>'],
  [/\bmailto:[^\s"'<>()]+/gi, '<email>'],
  // An email address. Any letter may be in it ("jürgen@bücher.de"); it starts where a run of letters, digits and "_"
  // starts (a lookbehind, not \b, which ICU and JavaScript draw differently around non-ASCII letters). Its domain may
  // already be "<host>" (the app cleaned it before sending).
  [/(?<![\p{L}\p{M}\p{N}_])[\p{L}\p{M}\p{N}_.%+-]{1,64}[@＠](?:[\p{L}\p{M}\p{N}.-]{1,253}\.[\p{L}\p{M}]{2,24}(?![\p{L}\p{M}\p{N}_])|<host>)/giu, '<email>'],
  // A file name in curly quotes, as Cocoa errors give it ("The file “Tax 2025.pdf” couldn’t be opened"): one that looks
  // like a file, or anything quoted after "file", "folder", "document", "item" or "named".
  [/“[^”\n]{1,255}\.[A-Za-z0-9]{1,8}”|(?<=\b(?:file|folder|document|item|named) )“[^”\n]{1,255}”/gi, '“<file>”'],
  // A path in a home folder (also "~/" and URL-encoded), on another disk or in a temp folder: the whole path. Folder and
  // file names can hold spaces, apostrophes and brackets, so a path ends only at the line's end, a double quote, a brace,
  // a quote mark that closes, ", " or "; " (or ")" before a space) when no "/" follows later, or a final ".". Where it
  // ends can't be told for sure, so too much goes rather than too little.
  [/%2F(?:Users|Volumes|home|private)%2F[^\s"'<>]*/gi, '<path>'],
  [/(?:~\/|\/(?:Users|home|Volumes|Network)\/|\/private\/(?:var|tmp)\/|\/var\/folders\/|\/tmp\/)(?:(?![,;)\]](?:\s|$)(?![^\n"”<>{}/]{0,256}\/)|'(?![A-Za-z])|[.,;:](?:\n|$))[^\n"”<>{}]){0,2048}/gi, '<path>'],
  // Well-known secret shapes.
  [/\b(?:sk-[A-Za-z0-9_-]{8,}|[sr]k_(?:live|test)_[A-Za-z0-9]{8,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abposr]-[A-Za-z0-9-]{8,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|glpat-[0-9A-Za-z_-]{20,}|npm_[A-Za-z0-9]{36}|eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})/g, '<secret>'],
  [/\b[Bb]earer\s{1,4}[A-Za-z0-9._~+\/=-]{8,}/g, '<secret>'],
  [/(?<=\b(?:password|passwd|pwd|token|secret|api_?key|access_token|auth)=)[^\s&"'<>,;]+/gi, '<secret>'],
  [/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi, '<id>'],
  // Long hex or base64 runs (hashes, keys, cookies). Swift's mangled names start with "$s" and are kept.
  [/(?<![$\w])[0-9a-f]{32,}\b/gi, '<secret>'],
  [/(?<![$\w/+-])(?!_+Z)(?=[A-Za-z0-9+/_-]{40,})(?=[A-Za-z0-9+/_=-]{0,512}[A-Z])(?=[A-Za-z0-9+/_=-]{0,512}[a-z])(?=[A-Za-z0-9+/_=-]{0,512}[0-9])[A-Za-z0-9+/_-]{40,}={0,2}/g, '<secret>'],
  // Network names.
  [/\b(?:\d{1,3}\.){3}\d{1,3}\b/g, '<ip>'],
  [/\b(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{1,4}\b/gi, '<ip>'],
  [/\b[\w-]{1,63}\.(?:local|lan|home|internal)\b/gi, '<host>'],
  [/\b(?:[a-z0-9-]{1,63}\.){1,10}(?:com|net|org|io|dev|app|co|edu|gov|me|ai|xyz|info|biz|us|uk|de|fr|ca|au|in|jp|cn|ru|br|nl|es|it|ch|se|no)\b(?![.\w-])/g, '<host>'],
  // Phone numbers (a + and at least 9 digits, or the US shape).
  [/\+\d[\d ()-]{8,24}\d/g, '<phone>'],
  [/\(?\b\d{3}\)?[ .-]\d{3}[ .-]\d{4}\b/g, '<phone>'],
];

export function scrub(text) {
  if (typeof text !== 'string') return '';
  let out = text;
  for (const [pattern, replacement] of RULES) out = out.replace(pattern, replacement);
  return out;
}

// ---------------------------------------------------------------------------------------------------------------------
// Validation: everything is optional except kind and summary; unknown keys are dropped (a newer app may send more).

const CLEAN_MARGIN = 256;
const isPlainObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

function str(value, max, { required = false, field } = {}) {
  if (value === undefined || value === null || value === '') {
    if (required) throw new ReportError(`${field} is missing`);
    return undefined;
  }
  if (typeof value !== 'string') throw new ReportError(`${field} must be text`);
  // Cut to the field's size (and a margin) first, so cleaning never scans more than that; then cleaned, then cut again.
  // The margin goes again after cleaning: at its end may be half an address or key that no rule knows, and cleaning may
  // have made the text in front of it much shorter.
  const cut = value.length > max + CLEAN_MARGIN ? value.slice(0, max + CLEAN_MARGIN) : value;
  // Control characters other than newline and tab go.
  const clean = cut.replace(/[\u0000-\u0008\u000B-\u001F\u007F\u202A-\u202E\u2066-\u2069]/g, '');
  const scrubbed = scrub(clean);
  if (cut !== value) return scrubbed.slice(0, Math.min(max, Math.max(0, scrubbed.length - CLEAN_MARGIN))) + '…';
  return scrubbed.length > max ? scrubbed.slice(0, max) + '…' : scrubbed;
}

function int(value, min, max, field) {
  if (value === undefined || value === null) return undefined;
  if (!Number.isInteger(value) || value < min || value > max) throw new ReportError(`${field} is out of range`);
  return value;
}

function bool(value, field) {
  if (value === undefined || value === null) return undefined;
  if (typeof value !== 'boolean') throw new ReportError(`${field} must be true or false`);
  return value;
}

function lines(value, maxLines, maxLength, field) {
  if (value === undefined || value === null) return undefined;
  if (!Array.isArray(value)) throw new ReportError(`${field} must be a list`);
  return value.slice(0, maxLines).map((line, i) => str(line, maxLength, { field: `${field}[${i}]` }) ?? '');
}

export class ReportError extends Error {}

/// Returns the cleaned report, or throws ReportError with a reason the app can show.
export function validate(input) {
  if (!isPlainObject(input)) throw new ReportError('the report must be a JSON object');
  if (input.schema !== SCHEMA) throw new ReportError(`unsupported schema ${input.schema}`);
  if (!KINDS.includes(input.kind)) throw new ReportError('kind must be crash, problem or manual');
  const report = {
    schema: SCHEMA,
    kind: input.kind,
    summary: str(input.summary, 160, { required: true, field: 'summary' }).replace(/\s+/g, ' ').trim(),
    description: str(input.description, 4000, { field: 'description' }),
  };
  if (!report.summary) throw new ReportError('summary is missing');
  if (input.fingerprint !== undefined && input.fingerprint !== null) {
    if (typeof input.fingerprint !== 'string' || !/^[0-9a-f]{12,64}$/.test(input.fingerprint)) {
      throw new ReportError('fingerprint must be 12 to 64 lowercase hex digits');
    }
    report.fingerprint = input.fingerprint;
  }
  if (report.kind === 'manual') delete report.fingerprint;  // a person's own report is never folded into another

  const app = isPlainObject(input.app) ? input.app : {};
  report.app = {
    version: str(app.version, 32, { field: 'app.version' }),
    build: str(app.build, 16, { field: 'app.build' }),
    flavor: ['release', 'dev'].includes(app.flavor) ? app.flavor : undefined,
  };
  if (report.app.version && !/^[0-9A-Za-z.\- ]+$/.test(report.app.version)) throw new ReportError('app.version has odd characters');
  if (report.app.build && !/^[0-9]+$/.test(report.app.build)) throw new ReportError('app.build must be a number');

  const system = isPlainObject(input.system) ? input.system : {};
  report.system = {
    macOS: str(system.macOS, 40, { field: 'system.macOS' }),
    model: str(system.model, 32, { field: 'system.model' }),
    arch: str(system.arch, 16, { field: 'system.arch' }),
    memoryGB: int(system.memoryGB, 0, 8192, 'system.memoryGB'),
    cpuCores: int(system.cpuCores, 0, 1024, 'system.cpuCores'),
    displays: int(system.displays, 0, 64, 'system.displays'),
    lowPower: bool(system.lowPower, 'system.lowPower'),
    thermal: str(system.thermal, 16, { field: 'system.thermal' }),
  };

  // State: a flat list of counts, switches and short words ("tabs": 12, "contentBlocking": true, "tabSleep": "normal").
  report.state = {};
  if (isPlainObject(input.state)) {
    for (const [key, value] of Object.entries(input.state).slice(0, 48)) {
      if (!/^[a-zA-Z][a-zA-Z0-9]{0,39}$/.test(key)) continue;
      if (typeof value === 'boolean' || (Number.isFinite(value) && Math.abs(value) < 1e9)) report.state[key] = value;
      else if (typeof value === 'string' && /^[\w .:+-]{0,40}$/.test(value)) report.state[key] = scrub(value);
    }
  }

  if (isPlainObject(input.problem)) {
    const p = input.problem;
    report.problem = {
      type: str(p.type, 64, { field: 'problem.type' }),
      signal: str(p.signal, 16, { field: 'problem.signal' }),
      reason: str(p.reason, 1000, { field: 'problem.reason' }),
      messages: lines(p.messages, 6, 600, 'problem.messages'),
      thread: str(p.thread, 80, { field: 'problem.thread' }),
      frames: lines(p.frames, 64, 300, 'problem.frames'),
      exceptionFrames: lines(p.exceptionFrames, 64, 300, 'problem.exceptionFrames'),
    };
  } else if (report.kind !== 'manual') {
    throw new ReportError('a crash or problem report needs its problem');
  }
  return report;
}

// ---------------------------------------------------------------------------------------------------------------------
// The issue.

/// Text that is shown inside a ~~~~ block can't end the block early.
function fenced(text) {
  return '~~~~text\n' + String(text).replace(/[`~]{3,}/g, (m) => "'".repeat(m.length)) + '\n~~~~';
}

/// A short value shown as inline code (inert: no links, mentions or HTML).
function code(value) {
  if (value === undefined || value === null || value === '') return '—';
  const text = String(value).replace(/[`\r\n|]/g, ' ').trim();
  return '`' + (text || ' ') + '`';
}

function table(rows) {
  const shown = rows.filter(([, value]) => value !== undefined && value !== null && value !== '');
  if (!shown.length) return '';
  return '| | |\n|---|---|\n' + shown.map(([name, value]) => `| ${name} | ${code(value)} |`).join('\n');
}

export function labelsFor(report) {
  return [BASE_LABEL, KIND_LABELS[report.kind]];
}

export function fingerprintTag(fingerprint) {
  return `aere-fp-${fingerprint}`;
}

export function issueTitle(report) {
  const title = `[${KIND_TITLES[report.kind]}] ${report.summary}`;
  return title.length > 120 ? title.slice(0, 119) + '…' : title;
}

function versionLine(report) {
  const { version, build, flavor } = report.app;
  return [version, build && `(${build})`, flavor === 'dev' ? 'Dev' : undefined].filter(Boolean).join(' ');
}

export function issueBody(report) {
  const parts = [];
  const intro = ['Sent from inside Aere with **Report Bug**. Personal data was left out (no addresses, page titles, file names or chats).'];
  if (report.fingerprint) intro.push(`Fingerprint: \`${fingerprintTag(report.fingerprint)}\` (a report with the same one adds a comment here instead of a new issue).`);
  parts.push(intro.join('\n'));

  parts.push('### What the person said\n\n' + (report.description ? fenced(report.description) : '_Nothing written._'));

  if (report.problem) {
    const p = report.problem;
    const section = ['### What went wrong'];
    const kind = [p.type, p.signal && `(${p.signal})`].filter(Boolean).join(' ');
    const facts = table([['Kind', kind], ['Thread', p.thread]]);
    if (facts) section.push(facts);
    const said = [p.reason, ...(p.messages ?? [])].filter(Boolean);
    if (said.length) section.push(fenced(said.join('\n')));
    if (p.frames?.length) {
      section.push(`<details><summary>Stack of the thread that failed (${p.frames.length} frame${p.frames.length === 1 ? '' : 's'})</summary>\n\n${fenced(p.frames.join('\n'))}\n\n</details>`);
    }
    if (p.exceptionFrames?.length) {
      section.push(`<details><summary>Where the exception was thrown (${p.exceptionFrames.length} frame${p.exceptionFrames.length === 1 ? '' : 's'})</summary>\n\n${fenced(p.exceptionFrames.join('\n'))}\n\n</details>`);
    }
    parts.push(section.join('\n\n'));
  }

  const s = report.system;
  parts.push('### Aere and the Mac\n\n' + table([
    ['Aere', versionLine(report)],
    ['macOS', s.macOS],
    ['Mac', s.model],
    ['Chip', s.arch],
    ['Memory', s.memoryGB !== undefined ? `${s.memoryGB} GB` : undefined],
    ['CPU cores', s.cpuCores],
    ['Displays', s.displays],
    ['Low Power Mode', s.lowPower === undefined ? undefined : (s.lowPower ? 'on' : 'off')],
    ['Heat', s.thermal],
  ]));

  const state = Object.entries(report.state);
  if (state.length) parts.push('### What was open\n\n' + table(state.map(([k, v]) => [k, typeof v === 'boolean' ? (v ? 'on' : 'off') : v])));
  return parts.join('\n\n');
}

/// The comment added to an open issue with the same fingerprint.
export function repeatComment(report) {
  const s = report.system;
  const lines = [`Seen again: Aere ${code(versionLine(report))}, macOS ${code(s.macOS)}, ${code(s.model)}.`];
  if (report.description) lines.push('', fenced(report.description));
  return lines.join('\n');
}
