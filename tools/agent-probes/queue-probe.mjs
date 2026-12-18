#!/usr/bin/env node
// Probes how one agent harness handles a message sent while a turn runs, and an interrupt followed by a message.
// Used to match Aere's queue / steer / interrupt behaviour to each harness (thread "Add message queueing and interrupt
// to agent chats", 2026-12-17). Run on the Mac mini from a /tmp folder:
//
//   node tools/agent-probes/queue-probe.mjs acp  <program> [args…]     (claude-agent-acp, `agy acp`, `opencode acp`)
//   node tools/agent-probes/queue-probe.mjs codex <codex program>        (`codex app-server`)
//
// Scenarios, each in a fresh session in a throwaway folder:
//   queue   a 2nd prompt while the 1st runs (ACP session/prompt; codex turn/start)
//   steer   ACP `_session/steering` when initialize advertises _meta.steering.supported; codex `turn/steer`
//   cancel  cancel the turn, then a prompt right away (ACP session/cancel; codex turn/interrupt)
// Every permission question is answered with its first "allow" option. Prints one JSON line per event to stdout and a
// summary at the end. Nothing is installed or configured; the harness's own sign-in is used.

import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [mode, program, ...args] = process.argv.slice(2);
if (!mode || !program) {
  console.error("usage: queue-probe.mjs acp|codex <program> [args…]");
  process.exit(2);
}
const only = (process.env.PROBE_ONLY ?? "queue,steer,cancel").split(",");
const t0 = Date.now();
const log = (what, extra = {}) => console.log(JSON.stringify({ t: ((Date.now() - t0) / 1000).toFixed(2), what, ...extra }));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const LONG = "Run this exact shell command and wait for it: `sleep 10 && echo first-done`. Then answer with exactly the word FIRST.";
const SECOND = "Answer with exactly the word SECOND and nothing else.";
const STEER = "Also, at the very end of your answer, add the word BANANA.";

function connect() {
  const child = spawn(program, mode === "codex" ? ["app-server", ...args] : args, {
    stdio: ["pipe", "pipe", "pipe"],
    env: process.env,
  });
  let buffer = "";
  let nextId = 1;
  const waiting = new Map();
  const handlers = [];
  child.stderr.on("data", () => {});
  child.stdout.on("data", (chunk) => {
    buffer += chunk;
    let newline;
    while ((newline = buffer.indexOf("\n")) >= 0) {
      const line = buffer.slice(0, newline).trim();
      buffer = buffer.slice(newline + 1);
      if (!line) continue;
      let message;
      try { message = JSON.parse(line); } catch { continue; }
      if (message.id !== undefined && (message.result !== undefined || message.error !== undefined) && waiting.has(message.id)) {
        const { resolve } = waiting.get(message.id);
        waiting.delete(message.id);
        resolve(message);
      } else {
        for (const handler of handlers) handler(message);
      }
    }
  });
  const send = (object) => child.stdin.write(JSON.stringify(object) + "\n");
  return {
    child,
    on: (handler) => handlers.push(handler),
    call(method, params) {
      const id = nextId++;
      send({ jsonrpc: "2.0", id, method, params });
      return new Promise((resolve) => waiting.set(id, { resolve }));
    },
    notify: (method, params) => send({ jsonrpc: "2.0", method, params }),
    reply: (id, result) => send({ jsonrpc: "2.0", id, result }),
    close: () => { try { child.stdin.end(); child.kill("SIGTERM"); } catch {} },
  };
}

// ---------- ACP ----------

async function acpSession(scenario) {
  const rpc = connect();
  const texts = [];
  rpc.on((message) => {
    if (message.method === "session/request_permission" && message.id !== undefined) {
      const options = message.params?.options ?? [];
      const allow = options.find((o) => o.kind === "allow_once") ?? options.find((o) => String(o.kind).startsWith("allow")) ?? options[0];
      log("permission", { scenario, option: allow?.optionId });
      rpc.reply(message.id, { outcome: { outcome: "selected", optionId: allow?.optionId } });
      return;
    }
    if (message.id !== undefined && message.method) {
      rpc.reply(message.id, null);  // fs/terminal requests: not offered by this client
      return;
    }
    if (message.method === "session/update") {
      const update = message.params?.update ?? {};
      const kind = update.sessionUpdate;
      if (kind === "agent_message_chunk" && update.content?.type === "text") {
        texts.push(update.content.text);
        log("chunk", { scenario, text: update.content.text.slice(0, 60) });
      } else if (kind === "user_message_chunk") {
        log("user_message_chunk", { scenario, text: update.content?.text?.slice(0, 80) });
      } else if (kind === "tool_call" || kind === "tool_call_update") {
        log(kind, { scenario, status: update.status, title: update.title });
      } else if (kind) {
        log("update", { scenario, kind });
      }
    }
  });
  const init = await rpc.call("initialize", {
    protocolVersion: 1,
    clientCapabilities: { fs: { readTextFile: false, writeTextFile: false }, terminal: false },
    clientInfo: { name: "aere-probe", version: "1" },
  });
  const meta = init.result?._meta ?? {};
  log("initialize", { scenario, agent: init.result?.agentInfo?.name, version: init.result?.agentInfo?.version,
                      steering: meta.steering ?? null, metaKeys: Object.keys(meta), error: init.error?.message });
  const cwd = mkdtempSync(join(tmpdir(), "aere-queue-probe-"));
  const created = await rpc.call("session/new", { cwd, mcpServers: [] });
  const sessionId = created.result?.sessionId;
  log("session", { scenario, sessionId, error: created.error?.message });
  // Auto-like mode where the agent offers one, so the shell command runs without a question.
  return { rpc, sessionId, steering: meta.steering?.supported === true, texts };
}

async function acpScenario(scenario) {
  const { rpc, sessionId, steering, texts } = await acpSession(scenario);
  if (!sessionId) { rpc.close(); return { scenario, error: "no session" }; }
  const result = { scenario, steeringAdvertised: steering };
  const first = rpc.call("session/prompt", { sessionId, prompt: [{ type: "text", text: LONG }] })
    .then((answer) => { log("first-response", { scenario, stopReason: answer.result?.stopReason, error: answer.error }); result.first = answer.result?.stopReason ?? answer.error; result.firstEndedAt = (Date.now() - t0) / 1000; });
  await sleep(4000);
  if (scenario === "queue") {
    log("sending-second", { scenario });
    const started = Date.now();
    const answer = await Promise.race([
      rpc.call("session/prompt", { sessionId, prompt: [{ type: "text", text: SECOND }] }),
      sleep(90000).then(() => ({ error: { message: "timeout 90 s" } })),
    ]);
    log("second-response", { scenario, after: (Date.now() - started) / 1000, stopReason: answer.result?.stopReason, error: answer.error });
    result.second = answer.result?.stopReason ?? answer.error;
    result.secondEndedAt = (Date.now() - t0) / 1000;
  } else if (scenario === "steer") {
    log("sending-steer", { scenario });
    const answer = await rpc.call("_session/steering", { sessionId, prompt: [{ type: "text", text: STEER }] });
    log("steer-response", { scenario, result: answer.result, error: answer.error });
    result.steer = answer.result ?? answer.error;
  } else if (scenario === "cancel") {
    log("sending-cancel", { scenario });
    rpc.notify("session/cancel", { sessionId });
    const started = Date.now();
    const answer = await Promise.race([
      rpc.call("session/prompt", { sessionId, prompt: [{ type: "text", text: SECOND }] }),
      sleep(90000).then(() => ({ error: { message: "timeout 90 s" } })),
    ]);
    log("second-response", { scenario, after: (Date.now() - started) / 1000, stopReason: answer.result?.stopReason, error: answer.error });
    result.second = answer.result?.stopReason ?? answer.error;
  }
  await Promise.race([first, sleep(90000)]);
  result.answer = texts.join("").slice(-300);
  rpc.close();
  return result;
}

// ---------- codex app-server ----------

async function codexScenario(scenario) {
  const rpc = connect();
  const texts = [];
  let turnId = null;
  const completed = [];
  rpc.on((message) => {
    if (message.id !== undefined && message.method) {
      // Approvals: accept.
      log("server-request", { scenario, method: message.method });
      rpc.reply(message.id, { decision: "accept" });
      return;
    }
    if (message.method === "item/agentMessage/delta") { texts.push(message.params?.delta ?? ""); return; }
    if (message.method === "turn/started") { turnId = message.params?.turn?.id ?? turnId; log("turn/started", { scenario, turnId }); return; }
    if (message.method === "turn/completed") { completed.push(message.params?.turn?.status); log("turn/completed", { scenario, status: message.params?.turn?.status }); return; }
    if (message.method === "item/started" || message.method === "item/completed") {
      const item = message.params?.item ?? {};
      log(message.method, { scenario, type: item.type, text: (item.content?.[0]?.text ?? item.text ?? "").slice?.(0, 60) });
    }
  });
  const init = await rpc.call("initialize", { clientInfo: { name: "aere-probe", title: "probe", version: "1" }, capabilities: { experimentalApi: false } });
  rpc.notify("initialized", undefined);
  log("initialize", { scenario, userAgent: init.result?.userAgent, error: init.error?.message });
  const cwd = mkdtempSync(join(tmpdir(), "aere-queue-probe-"));
  const thread = await rpc.call("thread/start", { cwd, approvalPolicy: "never", sandbox: "workspace-write" });
  const threadId = thread.result?.thread?.id;
  log("thread", { scenario, threadId, error: thread.error?.message });
  const result = { scenario };
  const start = await rpc.call("turn/start", { threadId, input: [{ type: "text", text: LONG }] });
  turnId = start.result?.turn?.id ?? turnId;
  log("turn/start", { scenario, turnId, error: start.error?.message });
  await sleep(4000);
  if (scenario === "queue") {
    const answer = await rpc.call("turn/start", { threadId, input: [{ type: "text", text: SECOND }] });
    log("second turn/start", { scenario, result: answer.result?.turn?.id, error: answer.error });
    result.second = answer.result ?? answer.error;
  } else if (scenario === "steer") {
    const answer = await rpc.call("turn/steer", { threadId, expectedTurnId: turnId, input: [{ type: "text", text: STEER }] });
    log("turn/steer", { scenario, result: answer.result, error: answer.error });
    result.steer = answer.result ?? answer.error;
  } else if (scenario === "cancel") {
    const interrupted = await rpc.call("turn/interrupt", { threadId, turnId });
    log("turn/interrupt", { scenario, result: interrupted.result, error: interrupted.error });
    const answer = await rpc.call("turn/start", { threadId, input: [{ type: "text", text: SECOND }] });
    log("second turn/start", { scenario, result: answer.result?.turn?.id, error: answer.error });
    result.second = answer.result ?? answer.error;
  }
  for (let i = 0; i < 180 && completed.length < (scenario === "steer" ? 1 : 2); i++) await sleep(500);
  result.completed = completed;
  result.answer = texts.join("").slice(-300);
  rpc.close();
  return result;
}

const results = [];
for (const scenario of ["queue", "steer", "cancel"].filter((s) => only.includes(s))) {
  log("scenario", { scenario });
  try {
    results.push(await (mode === "codex" ? codexScenario(scenario) : acpScenario(scenario)));
  } catch (error) {
    results.push({ scenario, error: String(error) });
  }
}
console.log("SUMMARY " + JSON.stringify(results, null, 1));
process.exit(0);
