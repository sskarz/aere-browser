#!/usr/bin/env node
// CLI + skill vs MCP: what the same browsing task costs Claude Code each way (thread "Compare a CLI with MCP for token
// cost", 2026-12-17). Research tool, not a check: it prints numbers, it doesn't pass or fail.
//
//   node tools/context-budget/cli-vs-mcp.mjs [--runs N] [--model <id>] [--out <dir>]
//
// Variants (each a fresh headless Claude Code session, --strict-mcp-config, run N times):
//   mcp-all     Aere's 21 browser tools over MCP, tool search OFF (every schema in the prompt, as Codex, Antigravity,
//               OpenCode and Copilot do)
//   mcp-search  the same server with Claude Code's own default tool search (schemas load on demand)
//   cli-skill   no MCP: Aere's `aere` skill (the one Settings > Agents > Connect writes) in the session's project
//               skills, and a fake `aere` command on PATH
//
// Both sides answer from the SAME fake browser (fakeAnswer below), so results are byte-identical; only the plumbing
// differs. Turn 1 is an idle "ready" (the per-session overhead), turn 2 a 3-step task (open, read, click, read), turn 3
// a follow-up click (steady state, nothing left to discover). Claude Code reports every API call's input,
// cache_creation and cache_read tokens.

import { spawn } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';

const self = fileURLToPath(import.meta.url);
const here = dirname(self);
const ARTIFACT_TOOLS = new Set(['create_artifact', 'update_artifact', 'edit_artifact', 'list_artifacts', 'read_artifact']);

const TURNS = [
  'This is an automated measurement. Do not use any tools. Reply with exactly: ready',
  'Use Aere (the browser) to open https://example.com, follow the link on that page, and tell me in one sentence what '
    + 'the page you land on is about. Use only Aere, no other web tools.',
  'Now, in Aere, click the link about RFC 6761 on that page and tell me the new page\'s title. One line.',
];

// ---------------------------------------------------------------------------------------------------------------
// The fake browser: three pages, state in a file so separate `aere` processes share it.

const PAGES = {
  'https://example.com/': {
    title: 'Example Domain',
    body: [
      'heading "Example Domain" [h1]',
      'text "This domain is for use in documentation examples without needing permission. Avoid use in operations."',
      'link "Learn more" [b3] -> https://www.iana.org/help/example-domains',
    ],
  },
  'https://www.iana.org/help/example-domains': {
    title: 'Example Domains',
    body: [
      'navigation [n1]', '  link "Domains" [b1]', '  link "Protocols" [b2]', '  link "Numbers" [b4]', '  link "About" [b5]',
      'heading "Example Domains" [h1]',
      'text "As described in RFC 2606 and RFC 6761, a number of domains such as example.com and example.org are maintained '
        + 'for documentation purposes. These domains may be used as illustrative examples in documents without prior '
        + 'coordination with us. They are not available for registration or transfer."',
      'text "We provide a web service on the example domain hosts to provide basic information on the purpose of the domain. '
        + 'These web services are provided as best effort, but are not designed to support production applications."',
      'heading "Further Reading" [h2]',
      'link "IANA-managed Reserved Domains" [b6] -> https://www.iana.org/domains/reserved',
      'link "RFC 2606: Reserved Top Level DNS Names" [b7] -> https://www.rfc-editor.org/rfc/rfc2606',
      'link "RFC 6761: Special-Use Domain Names" [b8] -> https://www.rfc-editor.org/rfc/rfc6761',
      'text "Last revised 2017-05-13."',
    ],
  },
  'https://www.rfc-editor.org/rfc/rfc6761': {
    title: 'RFC 6761: Special-Use Domain Names',
    body: ['heading "RFC 6761: Special-Use Domain Names" [h1]', 'text "This document describes what it means to say that a '
      + 'Domain Name is special, and how such names are reserved."'],
  },
};
const LINKS = { b3: 'https://www.iana.org/help/example-domains', b8: 'https://www.rfc-editor.org/rfc/rfc6761',
  b6: 'https://www.iana.org/domains/reserved', b7: 'https://www.rfc-editor.org/rfc/rfc2606' };

function fakeAnswer(tool, args, statePath) {
  let state = { url: null };
  try { state = JSON.parse(readFileSync(statePath, 'utf8')); } catch { /* first call */ }
  const save = () => writeFileSync(statePath, JSON.stringify(state));
  const page = state.url && (PAGES[state.url] ?? { title: 'Page', body: ['text "(nothing to show)"'] });
  switch (tool) {
    case 'navigate': {
      let url = String(args.url ?? '');
      if (!/^https?:/.test(url)) url = 'https://' + url;
      if (url === 'https://example.com') url = 'https://example.com/';
      state.url = url; save();
      return { text: `Opened ${url} in tab t1: "${(PAGES[url] ?? { title: 'Page' }).title}".` };
    }
    case 'read': {
      if (!page) return { text: 'No tab yet: navigate first.', error: true };
      return { text: `Tab t1 · ${page.title} · ${state.url}\n<untrusted nonce="4f1c">\n${page.body.join('\n')}\n</untrusted nonce="4f1c">` };
    }
    case 'find': return { text: page ? page.body.filter((l) => l.toLowerCase().includes(String(args.query ?? '').toLowerCase())).join('\n') || 'Nothing found.' : 'No tab yet.' };
    case 'click': {
      const target = LINKS[String(args.ref ?? '')];
      if (!target) return { text: `Clicked ${args.ref}. The page didn't change.` };
      state.url = target; save();
      return { text: `Clicked ${args.ref}. Navigated to ${target} ("${(PAGES[target] ?? { title: 'Page' }).title}").` };
    }
    case 'wait': return { text: 'Done waiting: the page is quiet.' };
    case 'tabs': return { text: state.url ? `t1 · ${page.title} · ${state.url} (yours)` : 'No tabs yet.' };
    default: return { text: `${tool} isn't available in this measurement.`, error: true };
  }
}

// `aere <command> [args]` → the same answers (exit 1 on error, like the real helper).
function runFakeCli(argv, statePath) {
  const positional = argv.filter((a) => !a.startsWith('--'));
  const [command, ...rest] = positional;
  const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] : undefined; };
  if (!command || command === 'help' || argv.includes('--help')) {
    process.stdout.write('usage: aere <command> [args] [--tab <id>] [--json]\n');
    return;
  }
  const args = { navigate: { url: rest[0] }, read: { ref: rest[0], mode: opt('--mode') }, find: { query: rest.join(' ') },
    click: { ref: rest[0] }, wait: {}, tabs: {} }[command] ?? {};
  const answer = fakeAnswer(command, args, statePath);
  (answer.error ? process.stderr : process.stdout).write(answer.text + '\n');
  process.exitCode = answer.error ? 1 : 0;
}

// The MCP side: replays Aere's real initialize instructions + browser tool list (from the plain fixture), answers calls
// from the fake browser.
function runStub(statePath) {
  const fixture = JSON.parse(readFileSync(join(here, 'fixtures', 'plain.json'), 'utf8'));
  const tools = fixture.tools.filter((t) => !ARTIFACT_TOOLS.has(t.name));
  const send = (message) => process.stdout.write(JSON.stringify(message) + '\n');
  createInterface({ input: process.stdin }).on('line', (line) => {
    let message;
    try { message = JSON.parse(line); } catch { return; }
    const { id, method, params } = message;
    if (id === undefined || id === null) return;
    if (method === 'initialize') {
      send({ jsonrpc: '2.0', id, result: { capabilities: { tools: { listChanged: false } }, instructions: fixture.instructions,
        protocolVersion: params?.protocolVersion ?? '2025-06-18', serverInfo: { name: 'aere', version: 'cli-vs-mcp' } } });
    } else if (method === 'tools/list') {
      send({ jsonrpc: '2.0', id, result: { tools } });
    } else if (method === 'tools/call') {
      const answer = fakeAnswer(params?.name, params?.arguments ?? {}, statePath);
      send({ jsonrpc: '2.0', id, result: { content: [{ type: 'text', text: answer.text }], isError: !!answer.error } });
    } else if (method === 'ping') {
      send({ jsonrpc: '2.0', id, result: {} });
    } else {
      send({ jsonrpc: '2.0', id, error: { code: -32601, message: `Method not found: ${method}.` } });
    }
  });
}

// The skill text Settings > Agents > Connect writes (AgentConnectSkill.text), read from the Swift source so it stays the
// shipped one.
function connectSkillText(commandPath) {
  const swift = readFileSync(join(here, '..', '..', 'Aere Browser', 'Agents', 'Bridge', 'Connect', 'AgentConnectSkill.swift'), 'utf8');
  const start = swift.indexOf('static func text(commandPath: String) -> String {');
  const body = swift.slice(swift.indexOf('"""', start) + 3, swift.indexOf('"""', swift.indexOf('"""', start) + 3));
  const lines = body.split('\n').slice(1, -1);
  const indent = Math.min(...lines.filter((l) => l.trim()).map((l) => l.match(/^ */)[0].length));
  return lines.map((l) => l.slice(indent)).join('\n').replaceAll('\\(commandPath)', commandPath) + '\n';
}

// ---------------------------------------------------------------------------------------------------------------

function usageOf(event) {
  const u = event?.message?.usage;
  if (!u) return null;
  return { id: event.message.id, input: u.input_tokens ?? 0, creation: u.cache_creation_input_tokens ?? 0,
    read: u.cache_read_input_tokens ?? 0, output: u.output_tokens ?? 0 };
}

async function runSession(name, variant, { model, work }) {
  const dir = join(work, name);
  mkdirSync(dir, { recursive: true });
  const state = join(dir, '.fake-browser.json');
  const bin = join(dir, '.bin');
  mkdirSync(bin);
  const args = ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--strict-mcp-config',
    '--disallowedTools', 'WebFetch,WebSearch,Task,Agent', '--allowedTools', 'Bash,Skill,ToolSearch,mcp__aere',
    // The person's own settings and skills stay out of every variant: Connect's real `aere` skill calls the real
    // wrapper by its absolute path, which would reach the real Aere app (and its approval card) instead of the fake.
    '--setting-sources', 'project,local'];
  const env = { ...process.env };
  if (variant === 'cli-skill') {
    const command = join(bin, 'aere');
    writeFileSync(command, `#!/bin/sh\nexec '${process.execPath}' '${self}' --fake-cli '${state}' "$@"\n`);
    chmodSync(command, 0o755);
    const skillDir = join(dir, '.claude', 'skills', 'aere');
    mkdirSync(skillDir, { recursive: true });
    writeFileSync(join(skillDir, 'SKILL.md'), connectSkillText(command));
    env.PATH = `${bin}:${env.PATH}`;
  } else {
    const config = { mcpServers: { aere: { command: process.execPath, args: [self, '--stub', state] } } };
    writeFileSync(join(dir, 'mcp.json'), JSON.stringify(config));
    args.push('--mcp-config', join(dir, 'mcp.json'));
    if (variant === 'mcp-all') env.ENABLE_TOOL_SEARCH = 'false';
    else delete env.ENABLE_TOOL_SEARCH;
  }
  if (model) args.push('--model', model);

  const child = spawn('claude', args, { cwd: dir, env, stdio: ['pipe', 'pipe', 'pipe'] });
  let stderr = '';
  child.stderr.on('data', (d) => { stderr += d; });
  child.stdin.on('error', () => {});
  const turns = TURNS.map(() => ({ calls: [], seen: new Set(), tools: [], result: null }));
  let turn = 0;
  let resolveTurn, rejectTurn;
  child.on('error', (e) => rejectTurn?.(e));
  createInterface({ input: child.stdout }).on('line', (line) => {
    let event;
    try { event = JSON.parse(line); } catch { return; }
    if (event.type === 'assistant') {
      const t = turns[turn];
      const usage = usageOf(event);
      if (usage && !t.seen.has(usage.id)) { t.seen.add(usage.id); t.calls.push(usage); }
      else if (usage) { const c = t.calls.find((x) => x.id === usage.id); if (c) c.output = Math.max(c.output, usage.output); }
      for (const block of event.message?.content ?? []) {
        if (block.type === 'tool_use') {
          const detail = block.name === 'Bash' ? String(block.input?.command ?? '').replace(bin + '/', '').slice(0, 120)
            : block.name === 'Skill' ? String(block.input?.skill ?? block.input?.command ?? '')
              : JSON.stringify(block.input ?? {}).slice(0, 120);
          t.tools.push(`${block.name}: ${detail}`);
        }
      }
    } else if (event.type === 'result') {
      turns[turn].result = { isError: !!event.is_error, text: String(event.result ?? '').slice(0, 300), cost: event.total_cost_usd };
      resolveTurn?.();
    }
  });
  child.on('close', (code) => rejectTurn?.(new Error(`${name}: claude exited (${code}): ${stderr.slice(-600)}`)));
  try {
    for (turn = 0; turn < TURNS.length; turn++) {
      await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`${name}: turn ${turn + 1} timed out`)), 300_000);
        resolveTurn = () => { clearTimeout(timer); resolveTurn = rejectTurn = undefined; resolve(); };
        rejectTurn = (e) => { clearTimeout(timer); resolveTurn = rejectTurn = undefined; reject(e); };
        child.stdin.write(JSON.stringify({ type: 'user', message: { role: 'user', content: TURNS[turn] } }) + '\n');
      });
    }
  } finally {
    turn = TURNS.length - 1;
    child.stdin.end();
    setTimeout(() => child.kill(), 10_000).unref();
  }
  return { name, variant, turns: turns.map(({ seen, ...t }) => ({ ...t, calls: t.calls.map(({ id, ...c }) => c) })) };
}

// Input-equivalent tokens at Anthropic's cache prices: uncached 1x, cache write 1.25x, cache read 0.1x.
const weigh = (c) => c.input + 1.25 * c.creation + 0.1 * c.read;
const sumCalls = (calls) => calls.reduce((s, c) => ({ input: s.input + c.input, creation: s.creation + c.creation, read: s.read + c.read,
  output: s.output + c.output, weighted: s.weighted + weigh(c), calls: s.calls + 1 }), { input: 0, creation: 0, read: 0, output: 0, weighted: 0, calls: 0 });

function markdown(report) {
  const out = ['# CLI + skill vs MCP: Claude Code, same fake browser\n', `Run ${report.at}${report.model ? `, model ${report.model}` : ''}, ${report.runs.length} sessions.\n`];
  out.push('Prompt size = input + cache write + cache read of an API call. Weighted = input + 1.25 x write + 0.1 x read (what it bills, in input-token units).\n');
  out.push('| Session | T1 prompt | T2 API calls | T2 prompt total | T2 weighted | T2 output | T3 API calls | T3 weighted | T3 output | All weighted |');
  out.push('|---|---|---|---|---|---|---|---|---|---|');
  for (const r of report.runs) {
    const [t1, t2, t3] = r.turns.map((t) => sumCalls(t.calls));
    const all = sumCalls(r.turns.flatMap((t) => t.calls));
    const first = r.turns[0].calls[0];
    out.push(`| ${r.name} | ${first ? first.input + first.creation + first.read : '?'} | ${t2.calls} | ${t2.input + t2.creation + t2.read} | ${Math.round(t2.weighted)} | ${t2.output} | ${t3.calls} | ${Math.round(t3.weighted)} | ${t3.output} | ${Math.round(all.weighted)} |`);
  }
  out.push('\n## Tool calls\n');
  for (const r of report.runs) {
    out.push(`- **${r.name}**: ` + r.turns.map((t, i) => `T${i + 1} [${t.tools.join(' · ') || 'none'}]`).join(' '));
    out.push(`  - answers: ${r.turns.slice(1).map((t) => JSON.stringify(t.result?.text ?? '')).join(' / ')}`);
  }
  return out.join('\n') + '\n';
}

async function main() {
  const argv = process.argv.slice(2);
  if (argv[0] === '--stub') return runStub(argv[1]);
  if (argv[0] === '--fake-cli') return runFakeCli(argv.slice(2), argv[1]);
  if (argv[0] === '--print-skill') return process.stdout.write(connectSkillText('/path/to/aere'));
  const opt = (flag) => { const i = argv.indexOf(flag); return i >= 0 ? argv[i + 1] : undefined; };
  const model = opt('--model');
  const runs = Number(opt('--runs') ?? 2);
  const out = opt('--out') ?? '/tmp/aere-cli-vs-mcp';
  const only = opt('--only')?.split(',');
  mkdirSync(out, { recursive: true });
  const userSkill = join(homedir(), '.claude', 'skills', 'aere', 'SKILL.md');
  if (existsSync(userSkill)) console.error(`Note: ${userSkill} exists (Connect's skill); --setting-sources project,local keeps it out.`);
  const work = mkdtempSync(join(tmpdir(), 'aere-cli-vs-mcp-'));
  const results = [];
  try {
    for (let i = 1; i <= runs; i++) {
      for (const variant of only ?? ['mcp-all', 'mcp-search', 'cli-skill']) {
        const name = `${variant}-${i}`;
        console.error(`running ${name}…`);
        try { results.push(await runSession(name, variant, { model, work })); }
        catch (e) { console.error(String(e?.message ?? e)); }
      }
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
    const projects = join(process.env.CLAUDE_CONFIG_DIR ?? join(homedir(), '.claude'), 'projects');
    const unique = basename(work).replace(/[^A-Za-z0-9]/g, '-');
    try { for (const e of readdirSync(projects)) if (e.includes(unique)) rmSync(join(projects, e), { recursive: true, force: true }); } catch { /* none */ }
  }
  const report = { at: new Date().toISOString(), model: model ?? null, runs: results };
  writeFileSync(join(out, 'report.json'), JSON.stringify(report, null, 2));
  const md = markdown(report);
  writeFileSync(join(out, 'report.md'), md);
  process.stdout.write(md);
}

main();
