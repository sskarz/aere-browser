#!/usr/bin/env node
// Measures what Aere's project layer costs a real harness, against the same harness alone (docs/features/context-budget.md).
//
//   node tools/context-budget/measure.mjs                    baseline, coordinator and thread runs, then the checks
//   node tools/context-budget/measure.mjs --model <id>       pass a model to the harness (default: the person's own)
//   node tools/context-budget/measure.mjs --tool-search      keep Claude Code's tool search on (MCP tools load on demand)
//   node tools/context-budget/measure.mjs --out <dir>        where report.json / report.md go (default /tmp/aere-context-budget)
//   node tools/context-budget/measure.mjs --stub <fixture> <log>   (internal) the recording MCP server
//
// How: Claude Code runs headless (`claude -p`, stream-json in and out) for a scripted 4-turn chat, once alone and once
// for each role with a recording MCP server that replays EXACTLY what Aere's server sends that role (initialize
// instructions + tools/list, from tools/context-budget/fixtures/, which ContextBudgetUnitTests keeps equal to the app).
// Turn 3 is Aere's thread-update note as the coordinator gets it. Each run uses --strict-mcp-config so the person's own
// MCP servers stay out of both sides. Claude Code reports every API call's usage (input, cache_creation, cache_read),
// so the checks are about the real prompt the model saw:
//
//   1. tools/list is asked once per session (no tool-list churn; that the fixture equals the app's bytes on every
//      launch is ContextBudgetUnitTests' job);
//   2. from turn 2 on, the prompt is read from cache as well as the harness alone manages (no per-turn text inserted
//      before the cached prefix);
//   3. what each later turn adds uncached is no more than the harness alone adds (nothing injected per turn);
//   4. the one-time overhead (tools + instructions) is under the budget below.
//
// It spends a little of the signed-in account's usage (12 short turns). Exit status: 0 all checks pass, 1 a check
// failed, 2 the harness couldn't run.

import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, readdirSync, writeFileSync, appendFileSync, mkdtempSync, rmSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';

const here = dirname(fileURLToPath(import.meta.url));

// Token budgets for what Aere adds once, on the first request (tools + server instructions), measured by the API.
// Measured with tool search off (every tool in the prompt, as most harnesses do), 2026-12-15: 5,073 and 4,327 API
// tokens, but Claude Code's own first request varies by up to ~2,800 between runs, so the headroom is wide.
const BUDGET = { coordinator: 8000, thread: 8000 };
// Later turns: cache hit ratio may trail the harness alone by at most this, and add at most this many uncached tokens more.
const HIT_SLACK = 0.03;
const UNCACHED_SLACK = 200;

const TURNS = [
  'This is an automated measurement of prompt caching. Do not use any tools. Reply with exactly: ready',
  'Do not use any tools. Reply with exactly: two',
  null, // Aere's thread-update note (from the fixture), as the coordinator gets it
  'Do not use any tools. Reply with exactly: four',
];

// ---------------------------------------------------------------------------------------------------------------
// The recording MCP server (stdio, one JSON object per line).

function runStub(fixturePath, logPath) {
  const fixture = JSON.parse(readFileSync(fixturePath, 'utf8'));
  const log = (entry) => appendFileSync(logPath, JSON.stringify({ at: Date.now(), ...entry }) + '\n');
  const send = (message) => {
    const line = JSON.stringify(message);
    process.stdout.write(line + '\n');
    return line;
  };
  const rl = createInterface({ input: process.stdin });
  rl.on('line', (line) => {
    let message;
    try { message = JSON.parse(line); } catch { return; }
    const { id, method } = message;
    log({ method });
    if (id === undefined || id === null) return; // notifications
    switch (method) {
      case 'initialize':
        send({ jsonrpc: '2.0', id, result: {
          capabilities: { resources: {}, tools: { listChanged: false } },
          instructions: fixture.instructions,
          protocolVersion: message.params?.protocolVersion ?? '2025-06-18',
          serverInfo: { name: 'aere', version: 'context-budget' },
        } });
        break;
      case 'tools/list': {
        const result = { tools: fixture.tools };
        send({ jsonrpc: '2.0', id, result });
        log({ toolsHash: createHash('sha256').update(JSON.stringify(result.tools)).digest('hex') });
        break;
      }
      case 'tools/call':
        send({ jsonrpc: '2.0', id, result: { content: [{ type: 'text', text: 'Not available in this measurement.' }], isError: true } });
        break;
      case 'ping':
        send({ jsonrpc: '2.0', id, result: {} });
        break;
      case 'resources/list':
        send({ jsonrpc: '2.0', id, result: { resources: [] } });
        break;
      case 'resources/templates/list':
        send({ jsonrpc: '2.0', id, result: { resourceTemplates: [] } });
        break;
      default:
        send({ jsonrpc: '2.0', id, error: { code: -32601, message: `Method not found: ${method}.` } });
    }
  });
}

// ---------------------------------------------------------------------------------------------------------------
// One scripted session.

function usageOf(event) {
  const u = event?.message?.usage;
  if (!u) return null;
  const input = u.input_tokens ?? 0;
  const creation = u.cache_creation_input_tokens ?? 0;
  const read = u.cache_read_input_tokens ?? 0;
  return { input, creation, read, total: input + creation + read, output: u.output_tokens ?? 0, id: event.message.id };
}

async function runSession(name, { fixture, model, work, toolSearch }) {
  const dir = join(work, name);
  mkdirSync(dir, { recursive: true });
  const log = join(dir, 'mcp.log');
  writeFileSync(log, '');
  const args = ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--strict-mcp-config'];
  if (fixture) {
    const config = { mcpServers: { aere: { command: process.execPath, args: [fileURLToPath(import.meta.url), '--stub', fixture, log] } } };
    const configPath = join(dir, 'mcp.json');
    writeFileSync(configPath, JSON.stringify(config));
    args.push('--mcp-config', configPath);
  }
  if (model) args.push('--model', model);
  const note = JSON.parse(readFileSync(join(here, 'fixtures', 'coordinator.json'), 'utf8')).note;
  const prompts = TURNS.map((t) => t ?? note);

  let rejectTurn;
  // Tool search off by default: Claude Code would otherwise defer MCP tools, hiding most of their cost.
  const env = toolSearch ? process.env : { ...process.env, ENABLE_TOOL_SEARCH: 'false' };
  const child = spawn('claude', args, { cwd: dir, env, stdio: ['pipe', 'pipe', 'pipe'] });
  let stderr = '';
  child.stderr.on('data', (d) => { stderr += d; });
  child.stdin.on('error', () => {}); // EPIPE when claude died: the close handler reports it
  child.on('error', (error) => rejectTurn?.(new Error(`${name}: couldn't run claude: ${error.message}`)));
  const turns = prompts.map(() => ({ calls: [], seen: new Set(), result: null }));
  let turn = 0;
  let resolveTurn;
  const rl = createInterface({ input: child.stdout });
  rl.on('line', (line) => {
    let event;
    try { event = JSON.parse(line); } catch { return; }
    if (event.type === 'assistant') {
      const usage = usageOf(event);
      // One API call can stream as several assistant events with the same message id: count it once.
      // Input and cache numbers come with the first; output grows, so the last one's output counts.
      if (usage && !turns[turn].seen.has(usage.id)) { turns[turn].seen.add(usage.id); turns[turn].calls.push(usage); }
      else if (usage) { const call = turns[turn].calls.find((c) => c.id === usage.id); if (call) call.output = Math.max(call.output, usage.output); }
    } else if (event.type === 'result') {
      turns[turn].result = { isError: !!event.is_error, text: String(event.result ?? '').slice(0, 200), cost: event.total_cost_usd };
      resolveTurn?.();
    }
  });
  const exited = new Promise((resolve) => child.on('close', (code) => {
    rejectTurn?.(new Error(`${name}: claude exited (${code}) before the turn ended: ${stderr.slice(-800)}`));
    resolve(code);
  }));
  try {
  for (turn = 0; turn < prompts.length; turn++) {
    const label = `${name}: turn ${turn + 1}`;
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error(`${label} timed out`)), 180_000);
      resolveTurn = () => { clearTimeout(timer); resolveTurn = rejectTurn = undefined; resolve(); };
      rejectTurn = (error) => { clearTimeout(timer); resolveTurn = rejectTurn = undefined; reject(error); };
      child.stdin.write(JSON.stringify({ type: 'user', message: { role: 'user', content: prompts[turn] } }) + '\n');
    });
  }
  } catch (error) {
    child.kill();
    throw error;
  }
  turn = prompts.length - 1;
  child.stdin.end();
  await Promise.race([exited, new Promise((r) => setTimeout(r, 15_000))]);
  if (child.exitCode === null) child.kill();

  const mcp = fixture ? readFileSync(log, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)) : [];
  return {
    name,
    turns: turns.map((t) => ({ calls: t.calls.map(({ id, ...rest }) => rest), result: t.result })),
    toolLists: mcp.filter((e) => e.method === 'tools/list').length,
    toolHashes: [...new Set(mcp.filter((e) => e.toolsHash).map((e) => e.toolsHash))],
    mcpMethods: mcp.filter((e) => e.method).map((e) => e.method),
  };
}

// ---------------------------------------------------------------------------------------------------------------
// The checks.

const first = (t) => t.calls[0];
const hit = (call) => (call && call.total ? call.read / call.total : 0);
const uncached = (call) => (call ? call.input + call.creation : 0);

function check(baseline, run, role) {
  const failures = [];
  const fixture = JSON.parse(readFileSync(join(here, 'fixtures', `${role}.json`), 'utf8'));
  const expectedHash = createHash('sha256').update(JSON.stringify(fixture.tools)).digest('hex');
  if (run.toolLists !== 1) failures.push(`${role}: tools/list was asked ${run.toolLists} times (expected once per session)`);
  if (run.toolHashes.length !== 1 || run.toolHashes[0] !== expectedHash) failures.push(`${role}: the stub served something other than the fixture`);
  for (const [i, t] of run.turns.entries()) {
    if (!t.calls.length) failures.push(`${role}: turn ${i + 1} reported no API usage`);
    if (t.result?.isError) failures.push(`${role}: turn ${i + 1} ended in an error: ${t.result.text}`);
  }
  const overhead = (first(run.turns[0])?.total ?? 0) - (first(baseline.turns[0])?.total ?? 0);
  if (overhead > BUDGET[role]) failures.push(`${role}: first request is ${overhead} tokens bigger than the harness alone (budget ${BUDGET[role]})`);
  const later = [];
  for (let i = 1; i < run.turns.length; i++) {
    const a = first(run.turns[i]);
    const b = first(baseline.turns[i]);
    if (!a || !b) continue;
    const row = { turn: i + 1, hit: +hit(a).toFixed(3), baselineHit: +hit(b).toFixed(3), uncached: uncached(a), baselineUncached: uncached(b) };
    later.push(row);
    if (row.hit < row.baselineHit - HIT_SLACK) failures.push(`${role}: turn ${i + 1} read ${(row.hit * 100).toFixed(1)}% from cache vs ${(row.baselineHit * 100).toFixed(1)}% alone`);
    if (row.uncached - row.baselineUncached > UNCACHED_SLACK) failures.push(`${role}: turn ${i + 1} added ${row.uncached} uncached tokens vs ${row.baselineUncached} alone`);
  }
  return { role, overhead, later, failures };
}

function sum(run) {
  return run.turns.flatMap((t) => t.calls).reduce((s, c) => ({
    input: s.input + c.input, creation: s.creation + c.creation, read: s.read + c.read, output: s.output + c.output,
  }), { input: 0, creation: 0, read: 0, output: 0 });
}

function markdown(report) {
  const lines = ['# Context budget: Claude Code with and without Aere\n', `Run ${report.at}${report.model ? `, model ${report.model}` : ''}.\n`];
  lines.push('| Run | First request (tokens) | Overhead vs alone | Cache read, turns 2-4 | Uncached, turns 2-4 | tools/list asks |');
  lines.push('|---|---|---|---|---|---|');
  const base = report.runs.baseline;
  const row = (name, run, c) => {
    const later = run.turns.slice(1).map(first).filter(Boolean);
    const read = later.reduce((s, x) => s + x.read, 0);
    const total = later.reduce((s, x) => s + x.total, 0);
    const unc = later.reduce((s, x) => s + uncached(x), 0);
    lines.push(`| ${name} | ${first(run.turns[0])?.total ?? '?'} | ${c ? c.overhead : '0'} | ${total ? ((read / total) * 100).toFixed(1) + '%' : '?'} | ${unc} | ${name === 'baseline' ? '-' : run.toolLists} |`);
  };
  row('baseline', base, null);
  for (const c of report.checks) row(c.role, report.runs[c.role], c);
  lines.push('');
  const failures = report.checks.flatMap((c) => c.failures);
  lines.push(failures.length ? '## Failed\n\n' + failures.map((f) => `- ${f}`).join('\n') : 'All checks passed.');
  return lines.join('\n') + '\n';
}

async function main() {
  const argv = process.argv.slice(2);
  if (argv[0] === '--stub') return runStub(argv[1], argv[2]);
  const opt = (flag) => { const i = argv.indexOf(flag); return i >= 0 ? argv[i + 1] : undefined; };
  const model = opt('--model');
  const toolSearch = argv.includes('--tool-search');
  const out = opt('--out') ?? '/tmp/aere-context-budget';
  mkdirSync(out, { recursive: true });
  const work = mkdtempSync(join(tmpdir(), 'aere-context-budget-'));
  const runs = {};
  try {
    runs.baseline = await runSession('baseline', { model, work, toolSearch });
    runs.coordinator = await runSession('coordinator', { fixture: join(here, 'fixtures', 'coordinator.json'), model, work, toolSearch });
    runs.thread = await runSession('thread', { fixture: join(here, 'fixtures', 'thread.json'), model, work, toolSearch });
  } catch (error) {
    console.error(String(error?.message ?? error));
    process.exitCode = 2;
    return;
  } finally {
    rmSync(work, { recursive: true, force: true });
    // Claude Code keeps each run's chat under ~/.claude/projects/<the folder's path, with every other character as
    // "-">: only this run's (its temp folder's unique name) go.
    const projects = join(process.env.CLAUDE_CONFIG_DIR ?? join(homedir(), '.claude'), 'projects');
    const unique = basename(work).replace(/[^A-Za-z0-9]/g, '-');
    try {
      for (const entry of readdirSync(projects)) {
        if (entry.includes(unique)) rmSync(join(projects, entry), { recursive: true, force: true });
      }
    } catch { /* no projects folder */ }
  }
  const checks = ['coordinator', 'thread'].map((role) => check(runs.baseline, runs[role], role));
  const report = { at: new Date().toISOString(), model: model ?? null, toolSearch, budget: BUDGET, runs, totals: Object.fromEntries(Object.entries(runs).map(([k, v]) => [k, sum(v)])), checks };
  writeFileSync(join(out, 'report.json'), JSON.stringify(report, null, 2));
  const md = markdown(report);
  writeFileSync(join(out, 'report.md'), md);
  process.stdout.write(md);
  process.exitCode = checks.some((c) => c.failures.length) ? 1 : 0;
}

main();
