#!/usr/bin/env python3
# (M18 Phase 5) A fake coding agent for the Agent pane tests. Python 3 standard library only.
#
#   AgentPaneFakeACPAgent.py --acp   [--pidfile F] [--childpidfile F] [--no-embedded] [--auth-required] [--silent-exit CODE] [--stderr-line TEXT]
#                                    [--images] [--config] [--legacy-models]
#   AgentPaneFakeACPAgent.py --codex [--pidfile F] [--childpidfile F] [--auth-required] [--models]
#                                    [--account-file F] [--login browser|fail]
#
# (Codex sign-in, 2026-12-13) --account-file F keeps Codex's account between runs (JSON {"account": {...} | null}; a
# missing file = signed out) for account/read, account/login/start {type: chatgpt}, account/login/cancel and
# account/logout. account/login/start answers {loginId, authUrl}: authUrl points at a little server this fake runs on
# 127.0.0.1 (with the query codex would send: client_id, redirect_uri on localhost:1455, state, code_challenge). Opening
# it is "the browser finishing the sign-in": with --login browser (default) the account becomes a ChatGPT one
# (fixture@example.test) and account/login/completed {success: true} is sent; with --login fail it is {success: false,
# error: "access_denied"}.
#
# (Chat redesign) --images advertises image prompts; --config advertises session config options (model with groups,
# mode, thought_level, a boolean) and answers session/set_config_option; --legacy-models advertises the older
# `models` / `modes` fields and answers session/set_model / session/set_mode; --models makes the codex side answer
# model/list. Keywords: `settings` reports the current settings, `diff` sends a tool call with a diff, `markdown`
# answers in Markdown, `commands` sends available_commands_update.
#
# (Session history) --sessions FILE keeps the sessions this agent has (JSON: {"sessions": [{id, cwd, title, name,
# updatedAt (seconds since 1970), turns: [{user, agent, tool}]}]}; a test may write it first, as if they were started in a
# terminal). Every session this run creates or reopens is added / updated there after each prompt. ACP advertises
# `loadSession` and `sessionCapabilities.list` (unless --no-history) and answers session/list (no cwd filter, --page-size N
# per page, cursor = offset) and session/load (replays each turn as user_message_chunk (in two pieces), a tool_call left
# in_progress when the turn has "tool", agent_message_chunk; an unknown id or a cwd that doesn't exist is an error;
# --lazy-sessions keeps a new session out of the store until its first prompt, as Claude Code does). The
# codex side answers thread/list and thread/resume (the turns in the answer as userMessage / agentMessage items).
#
# --acp speaks the Agent Client Protocol (JSON-RPC 2.0 lines); --codex speaks enough of `codex app-server` for
# CodexAppServerClient. Behaviour comes from keywords in the prompt text (first matching keyword wins):
#
#   stream  three message chunks          think   thought chunks then a message     tool    a tool call + updates
#   approveplan  (ACP) a plan to approve as claude-agent-acp 0.117.1 sends it, reports the outcome; "approveplan long": 9 KB, "huge": 270 KB
#   changeplan   (ACP) the same plan changed by two edits, as agy 1.6.1 does after the person's word; with "broken" the turn then fails
#   writeplan    (ACP) a plan as agy 1.6.1 writes it: a file of its own, which the answer links to
#   finalplan    (codex) the plan item of Codex's Plan mode
#   nametitle    (ACP) names the session as claude-agent-acp does
#   byhelper  helpers work while it writes: what they say, think and do comes in between, as OpenCode 2.6.7 and Claude's adapter
#           0.120.1 mark it ("byhelper opencode" | "byhelper claude"), or as codex-cli 0.180 sends it (a thread of their own)
#   plan    a plan                        permission  request_permission, reports the outcome in a message
#   cancel  waits for cancel, then ends   fsread:<path> / fswrite:<path>  ask the client for a file, report the answer
#   mcp:<tool> {json}              the same with arguments, told as a tool call first and after (like Claude Code)
#   mcp:tabs | mcp:navigate <url>  spawns the MCP server it was given, calls the tool, reports the result text
#   echo    reports every prompt block    caps  reports the client's capabilities / thread config
#   bigline writes a 9 MiB line, then a message   malformed  writes a non-JSON line, then a message
#   exit    exits with status 3 mid-turn  anything else: "ok: <text>"
#   askuser (ACP) an AskUserQuestion-style form elicitation; userinput (codex) request_user_input; each reports the answer
#   laterask (codex) request_user_input_async: two questions in an agentMessage item, then up to 10 s for a turn/steer,
#           reported as "steered: <text>"; "laterask idle" ends the turn at once
#   noend   (codex) commands that end without saying so, one that runs and one that waits for the person ("noend oldcodex": it can't
#           list what runs); reports how often it was asked what runs
#   held    (codex, with --reviews) in Auto the agent's own reviewer refuses `git push`, as codex-cli 0.180 says it, and the turn goes on;
#           "go ahead" then tells what thread/approveGuardianDeniedAction was given ("held both": two refusals;
#           "held cancel": the turn then waits for Stop; "slowly": that request is answered late; "refuses": with an error)
#   told    (codex) reports what thread/inject_items put into the thread
#   inkwell (Inkwell) usage: ACP usage_update + the answer's usage and _meta.quota (+ quota/status_update with --usage);
#           codex thread/tokenUsage/updated + account/rateLimits/updated
#
# (PR 2, agent commands) --opencode (ACP): named "OpenCode" and, like OpenCode 2.6.1, a prompt "/review …" ends its turn
# at once with nothing sent; the command's run goes on in the background, written to $HOME/opencode-store.json, which
# `<this script> api --standalone GET /api/session/<id>/message` prints as OpenCode's API does (newest first, an `idle`
# message at the end; "/review fail" ends with outcome "error"). The codex side answers skills/list (two skills; the
# list grows after a prompt "addskill", which sends skills/changed), thread/compact/start, review/start (inline, as
# codex 0.178 runs it), mcpServerStatus/list, mcpServer/oauth/login (+ mcpServer/oauthLogin/completed a moment later),
# thread/goal/get|set|clear and thread/fork.
#
# (Inkwell) --usage: ACP advertises `quota` and `auth.status` and answers quota/status (a Claude plan's 5-hour and weekly
# limits) and auth/status (a "Claude Max" account); codex answers account/rateLimits/read (a ChatGPT Plus plan).
import json
import os
import subprocess
import sys
import threading
import queue
import time
import uuid

args = sys.argv[1:]


def opencode_api():
    # `api --standalone GET /api/session/<id>/message`: the session's messages, newest first.
    path = args[-1]
    store = os.path.join(os.environ.get("HOME", "/tmp"), "opencode-store.json")
    try:
        with open(store) as f:
            sessions = json.load(f)
    except (OSError, ValueError):
        sessions = {}
    parts = path.strip("/").split("/")
    if args[:3] != ["api", "--standalone", "GET"] or len(parts) != 4 or parts[3] != "message":
        sys.stderr.write("unknown request\n")
        sys.exit(2)
    messages = sessions.get(parts[2], [])
    if os.path.exists(os.path.join(os.environ.get("HOME", "/tmp"), "opencode-api-hangs")):
        # (Review) A child that keeps the output open after this exits: the read must not wait for it.
        subprocess.Popen(["/bin/sleep", "3"], stdout=sys.stdout, stderr=subprocess.DEVNULL)
        sys.exit(0)
    print(json.dumps({"data": list(reversed(messages)), "cursor": None}))
    sys.exit(0)


if args[:1] == ["api"]:
    opencode_api()
MODE = "codex" if "--codex" in args else "acp"


def arg_value(name):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else None


PIDFILE = arg_value("--pidfile")
CHILDPIDFILE = arg_value("--childpidfile")
EMBEDDED = "--no-embedded" not in args
AUTH_REQUIRED = "--auth-required" in args
# (Own keys, 2026-12-29) --own-key KEY: ACP offers "gemini-api-key" and `authenticate` takes that key in _meta.apiKey, as agy 1.5.32 does.
OWN_KEY = arg_value("--own-key")
SILENT_EXIT = arg_value("--silent-exit")
IMAGES = "--images" in args
CONFIG = "--config" in args
LEGACY = "--legacy-models" in args
CODEX_MODELS = "--models" in args
CODEX_SERVICE_TIERS = "--service-tiers" in args
THREAD_SERVICE_TIER = arg_value("--thread-tier")
DEFAULT_SERVICE_TIER = arg_value("--default-tier")
# The model Codex's own config gives a new thread (`--thread-model gpt-6.1-sol` = a model this account can't use).
THREAD_MODEL = arg_value("--thread-model") or "fake"
THREAD_PROVIDER = arg_value("--provider") or "openai"
API_KEY_ACCOUNT = "--api-key" in args
STDERR_LINE = arg_value("--stderr-line")
SESSIONS_FILE = arg_value("--sessions")
HISTORY = "--no-history" not in args
PAGE_SIZE = int(arg_value("--page-size") or "100")
# (2026-12-16) As OpenCode 2.5: session/list gives a nextCursor on every page, the last one included.
ALWAYS_CURSOR = "--always-cursor" in args
# --lazy-sessions: like Claude Code, a new session is written to the store only with its first prompt (one that never
# got a message can't be loaded or listed).
LAZY_SESSIONS = "--lazy-sessions" in args
OPENCODE = "--opencode" in args
# (What pays) --opencode-models: models of several providers, as OpenCode names them; the first is on the Go plan.
OPENCODE_MODELS = "--opencode-models" in args
# With --usage: what `auth/status` says pays, as "kind/detail".
PAYS = arg_value("--pays") or "account/"
# (2026-12-16) Deleting a session from the history: ACP advertises `sessionCapabilities.delete` and answers session/delete,
# codex answers thread/delete (both: an unknown id succeeds), unless --no-delete (no capability; codex: Method not found).
DELETES = HISTORY and "--no-delete" not in args
# --stuck-mode: the mode can't be set (-32603).
# --restores-bypass: also lists a mode that never asks, and a reopened session is in it from the start, as with Claude Code.
RESTORES_BYPASS = "--restores-bypass" in args
# --modes-late: a reopened session's first list has no modes; the whole one comes right after.
MODES_LATE = "--modes-late" in args
# --new-modes-late SECONDS: the same for a new session, the whole list that much later.
NEW_MODES_LATE = float(arg_value("--new-modes-late") or 0)
# --load-error TEXT: session/load always fails with this message (-32603), as an agent's own trouble would.
LOAD_ERROR = arg_value("--load-error")
# (Playtest) --strict-cwd: like Claude Code, which keeps a session under the folder it ran in, session/load of a stored
# session in any other folder fails -32002 "Resource not found".
STRICT_CWD = "--strict-cwd" in args
# (Agents redesign PR 3) Advertise ACP sessionCapabilities.additionalDirectories; "roots" answers what session/new got.
# --changes-folders: the same, and session/resume, which takes other roots into the session that is open. As Claude Code's, it knows only a
# session that was asked something, and it starts on the agent's defaults. --resumes-at-once: as Antigravity, any session it has.
RESUMES_AT_ONCE = "--resumes-at-once" in args
CHANGES_FOLDERS = "--changes-folders" in args
ADDITIONAL_DIRS = CHANGES_FOLDERS or "--additional-dirs" in args
# (Project instructions) --takes-instructions acp|antigravity: advertise ACP sessionCapabilities.systemPrompt, or
# Antigravity's own `_meta.antigravity.systemPrompt.append`; "extras" answers the `_meta` and `systemPrompt` it got.
TAKES_INSTRUCTIONS = arg_value("--takes-instructions")
# (Playtest) --slow-exit-write NAME: like an agent finishing a tool as it closes, it ignores SIGTERM and, when its input
# closes, waits 0.4 s, writes NAME into its session folder, then exits.
SLOW_EXIT_WRITE = arg_value("--slow-exit-write")
# (Background work) --claude-background: like Claude Code's adapter, it passes on the `_claude/sdkMessage`s that
# `_meta.claudeCode.emitRawSDKMessages` asked for. The prompt "background" leaves a command running, ends its turn, and
# 0.3 s later the command ends and the agent follows up in a turn of its own.
CLAUDE_BACKGROUND = "--claude-background" in args
ACCOUNT_FILE = arg_value("--account-file")
LOGIN_MODE = arg_value("--login") or "browser"
USAGE = "--usage" in args
# codex: the person's own developer_instructions that config/read returns; --no-config-read answers it as unknown.
DEV_INSTRUCTIONS = arg_value("--dev-instructions")
# codex: it says who answers its requests, and has a reviewer of its own (0.180); --no-own-reviewer: the organization rules that out;
# --network: the person's own config lets commands use the network.
REVIEWS = "--reviews" in args
# --profiles: it lists its permission modes (0.180), two pages of them, with one of the person's own, their default; the organization rules
# out Full access. --was-free: a thread it opens again was in Full access; --profile-gone: in a profile that is gone.
# --renames: the person gives theirs another name once the thread had Full access; --renames-only: and their settings still name the old
# one; --other-is-usual (with it): it is gone, and they name another they had before; --network-refused: the organization doesn't allow it; --modes-refused: nor any mode told without a turn.
PROFILES = "--profiles" in args
REVIEWER = {"approvalsReviewer": "user"} if REVIEWS else {}
NO_CONFIG_READ = "--no-config-read" in args
# codex: the names of the servers in the person's own config, comma separated. A thread that names another without saying
# how to reach it is refused, as the real one does.
OWN_SERVERS = [n for n in (arg_value("--own-servers") or "").split(",") if n]
# codex: the plugins in the person's own config, comma separated, and the SKILL.md of a skill that is off there.
OWN_PLUGINS = [n for n in (arg_value("--own-plugins") or "").split(",") if n]
OWN_SKILL_OFF = arg_value("--own-skill-off")
NO_EXTRA_ROOTS = "--no-extra-roots" in args
FAKE_AUTH_QUERY = ("response_type=code&client_id=app_fakeCodexClient&redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback"
                   "&scope=openid+profile+email+offline_access&code_challenge=fakeChallenge-123_abc&code_challenge_method=S256"
                   "&id_token_add_organizations=true&codex_cli_simplified_flow=true&state=fakeState-XYZ_789&originator=codex_cli_rs")

if PIDFILE:
    with open(PIDFILE, "w") as f:
        f.write(str(os.getpid()))
if STDERR_LINE:
    sys.stderr.write(STDERR_LINE + "\n")
    sys.stderr.flush()
if SILENT_EXIT is not None:
    sys.exit(int(SILENT_EXIT))
if SLOW_EXIT_WRITE:
    import signal
    signal.signal(signal.SIGTERM, signal.SIG_IGN)

out_lock = threading.Lock()


def send(obj):
    if MODE == "acp":
        obj = dict(obj, jsonrpc="2.0")
    with out_lock:
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()


def send_raw(text):
    with out_lock:
        sys.stdout.write(text)
        sys.stdout.flush()


incoming = queue.Queue()      # requests / notifications from the client, in order
responses = {}                # id -> response
responses_cv = threading.Condition()
cancelled = threading.Event()
next_id = [1000]
state = {"session": "sess-1", "mcp": None, "caps": None, "config": None, "turn": 0, "thread_params": None,
         "values": {"model": "sonnet", "mode": "default", "thought": "medium", "fast": False},
         "legacy": {"model": "fake-small", "mode": "ask"}, "turn_params": None}

MARKDOWN = """# Plan

Here is **bold**, *italic* and `code`, plus a [link](https://example.com/docs).

- first item
- second item
  - nested item

1. one
2. two

```swift
let x = 42 // the answer
print("hi")
```

| Name | Size |
|:-----|-----:|
| a.txt | 12 |
| b.txt | 340 |

> A quote.
"""


def config_options():
    v = state["values"]
    if OPENCODE_MODELS:
        models = [("opencode-go/glm", "OpenCode Go / GLM"), ("opencode/big", "OpenCode / Big"), ("opencode/pickle", "OpenCode / Pickle Free"),
                  ("fake-plan/large", "Fake Plan / Large"), ("already/one", "Already / One")]
        return [{"id": "model", "name": "Model", "category": "model", "type": "select",
                 "currentValue": v["model"] if "/" in v["model"] else models[0][0], "options": [{"value": m, "name": n} for m, n in models]}]
    return [
        {"id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": v["model"],
         "options": [{"group": "claude", "name": "Claude", "options": [
             {"value": "opus", "name": "Opus 4.5", "description": "Most capable"},
             {"value": "sonnet", "name": "Sonnet 4.5", "description": "Fast and smart"}]},
             {"group": "other", "name": "Other", "options": [
                 {"value": "haiku", "name": "Haiku 4.5", "description": "Fastest"}]}]},
        {"id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": v["mode"],
         "options": [{"value": "default", "name": "Ask first"}, {"value": "plan", "name": "Plan"},
                     {"value": "acceptEdits", "name": "Auto edit"}]
         + ([{"value": "bypassPermissions", "name": "Bypass permissions"}] if RESTORES_BYPASS else [])},
        {"id": "thought", "name": "Thinking", "category": "thought_level", "type": "select", "currentValue": v["thought"],
         "options": [{"value": "low", "name": "Low"}, {"value": "medium", "name": "Medium"}, {"value": "high", "name": "High"}]},
        {"id": "fast", "name": "Fast replies", "type": "boolean", "currentValue": v["fast"]},
    ]


steered = queue.Queue()


def reader():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except Exception:
            continue
        if "method" not in msg and "id" in msg:
            with responses_cv:
                responses[msg["id"]] = msg
                responses_cv.notify_all()
            continue
        if msg.get("method") in ("session/cancel", "turn/interrupt"):
            cancelled.set()
            if msg.get("method") == "turn/interrupt":
                send({"id": msg["id"], "result": {}})
            continue
        if msg.get("method") == "turn/steer":
            # The main loop waits for the turn to end: taken here.
            params = msg.get("params") or {}
            send({"id": msg["id"], "result": {"turnId": params.get("expectedTurnId")}})
            steered.put(params.get("input") or [])
            continue
        if msg.get("method") == "thread/backgroundTerminals/list":
            # Asked during a turn too. (Two pages: the second one has "c".)
            state["lists"] = state.get("lists", 0) + 1
            asked = msg.get("params") or {}
            running, page = ["k"] if asked.get("threadId") == "helper" else state.get("running"), 1 if asked.get("cursor") else 0
            if running is None:
                send({"id": msg["id"], "error": {"code": -32600, "message": "thread/backgroundTerminals/list requires experimentalApi capability"}})
                continue
            data = [{"itemId": i, "processId": "1", "command": i, "cwd": "/tmp"} for i in running[page:page + 1]]
            send({"id": msg["id"], "result": {"data": data, "nextCursor": None if page or not data else "1"}})
            continue
        incoming.put(msg)
    incoming.put(None)


threading.Thread(target=reader, daemon=True).start()


def ask(method, params, timeout=20):
    next_id[0] += 1
    rid = next_id[0]
    send({"id": rid, "method": method, "params": params})
    deadline = time.time() + timeout
    with responses_cv:
        while rid not in responses:
            left = deadline - time.time()
            if left <= 0:
                return {"error": {"code": -1, "message": "timeout"}}
            responses_cv.wait(left)
        return responses.pop(rid)


# ---------------------------------------------------------------------------------------------------- session store

memory_sessions = {"sessions": []}


def load_store():
    if not SESSIONS_FILE:
        return memory_sessions
    try:
        with open(SESSIONS_FILE) as f:
            data = json.load(f)
            return data if isinstance(data.get("sessions"), list) else {"sessions": []}
    except Exception:
        return {"sessions": []}


def save_store(data):
    global memory_sessions
    if not SESSIONS_FILE:
        memory_sessions = data
        return
    tmp = SESSIONS_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f)
    os.replace(tmp, SESSIONS_FILE)


def find_session(data, sid):
    return next((x for x in data["sessions"] if x.get("id") == sid), None)


def new_session_id(prefix):
    data = load_store()
    n = len(data["sessions"]) + 1
    while find_session(data, "%s-%d" % (prefix, n)):
        n += 1
    sid = "%s-%d" % (prefix, n)
    if LAZY_SESSIONS:
        # Not written yet: a random id, so a later run never hands out the same one.
        return "%s-%s" % (prefix, uuid.uuid4().hex[:12])
    data["sessions"].append({"id": sid, "cwd": state.get("cwd"), "title": None, "name": None, "updatedAt": time.time(), "turns": []})
    save_store(data)
    return sid


def record_turn(sid, user, agent):
    data = load_store()
    entry = find_session(data, sid)
    if entry is None:
        entry = {"id": sid, "cwd": state.get("cwd"), "title": None, "name": None, "turns": []}
        data["sessions"].append(entry)
    entry.setdefault("turns", []).append({"user": user, "agent": agent})
    if not entry.get("title"):
        entry["title"] = user[:80]
    entry["updatedAt"] = time.time()
    save_store(data)


def delete_session(sid):
    data = load_store()
    data["sessions"] = [x for x in data["sessions"] if x.get("id") != sid]
    save_store(data)


def iso(seconds):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(seconds))


def sorted_sessions():
    return sorted(load_store()["sessions"], key=lambda x: -(x.get("updatedAt") or 0))


# ---------------------------------------------------------------------------------------------------- MCP client

def run_mcp(spec, tool, arguments):
    env = dict(os.environ)
    env.update(spec.get("env", {}))
    proc = subprocess.Popen([spec["command"]] + spec.get("args", []), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, env=env, text=True)
    if CHILDPIDFILE:
        with open(CHILDPIDFILE, "w") as f:
            f.write(str(proc.pid))

    def rpc(i, method, params=None):
        msg = {"jsonrpc": "2.0", "id": i, "method": method}
        if params is not None:
            msg["params"] = params
        proc.stdin.write(json.dumps(msg) + "\n")
        proc.stdin.flush()
        deadline = time.time() + 90
        while time.time() < deadline:
            line = proc.stdout.readline()
            if not line:
                return None
            try:
                reply = json.loads(line)
            except Exception:
                continue
            if reply.get("id") == i:
                return reply
        return None

    try:
        rpc(1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "fake-agent", "version": "1"}})
        proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        proc.stdin.flush()
        reply = rpc(2, "tools/call", {"name": tool, "arguments": arguments})
        if reply is None:
            return "no answer from the MCP server"
        if "error" in reply:
            return "error: " + json.dumps(reply["error"])
        result = reply.get("result", {})
        texts = [c.get("text", "") for c in result.get("content", []) if c.get("type") == "text"]
        return ("isError " if result.get("isError") else "") + " ".join(texts)
    finally:
        try:
            proc.stdin.close()
        except Exception:
            pass
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()


def mcp_request(text):
    # "mcp:tabs" | "mcp:navigate <url>"
    rest = text.split("mcp:", 1)[1].strip()
    parts = rest.split(None, 1)
    tool = parts[0]
    if len(parts) > 1 and parts[1].startswith("{"):
        return tool, json.JSONDecoder().raw_decode(parts[1])[0]
    arguments = {"url": parts[1].strip()} if len(parts) > 1 else {}
    return tool, arguments


# ---------------------------------------------------------------------------------------------------- ACP

def acp_update(update):
    send({"method": "session/update", "params": {"sessionId": state["session"], "update": update}})


def acp_message(text):
    state.setdefault("reply", []).append(text)
    acp_update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}})


def claude_message(subtype, **fields):
    wanted = ((state.get("meta") or {}).get("claudeCode") or {}).get("emitRawSDKMessages") or []
    if any(f.get("type") == "system" and f.get("subtype") == subtype for f in wanted):
        send({"method": "_claude/sdkMessage", "params": {"sessionId": state["session"],
                                                         "message": dict(fields, type="system", subtype=subtype)}})


def claude_follow_up():
    time.sleep(0.3)
    claude_message("background_tasks_changed", tasks=[{"task_id": "w", "task_type": "watcher", "ambient": True}])
    claude_message("session_state_changed", state="running")
    acp_message("The tests passed.")
    claude_message("session_state_changed", state="idle")


def fake_quota(five_hour):
    soon = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 3 * 3600))
    later = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 4 * 86400))
    return {"pools": [
        {"poolId": "plan", "label": "Plan usage", "state": "available", "meters": [
            {"meterId": "five_hour", "label": "5-hour limit", "usedPercent": five_hour, "window": "PT5H", "resetsAt": soon, "status": "ok"},
            {"meterId": "seven_day", "label": "Weekly limit", "usedPercent": 12, "window": "P7D", "resetsAt": later}]},
        {"poolId": "extra_usage", "label": "Extra usage", "description": "Extra usage is not set up", "state": "unavailable", "meters": []}]}


def acp_prompt(msg):
    blocks = msg["params"]["prompt"]
    text = " ".join(b.get("text", "") for b in blocks if b.get("type") == "text")
    stop = "end_turn"
    cancelled.clear()
    state["reply"] = []
    acp_answer(msg, text, blocks)
    if "changeplan broken" in text:
        send({"id": msg["id"], "error": {"code": -32000, "message": "Out of quota"}})
        return
    record_turn(state["session"], text, "".join(state["reply"]))
    result = {"stopReason": state.get("stop", "end_turn")}
    if "inkwell" in text:
        result["usage"] = {"totalTokens": 90000, "inputTokens": 2000, "outputTokens": 6000, "thoughtTokens": 1500,
                           "cachedReadTokens": 80000, "cachedWriteTokens": 2000}
        result["_meta"] = {"quota": {"token_count": {}, "model_usage": [
            {"model": "fake-large", "token_count": {"totalTokens": 85000, "inputTokens": 2000, "cachedInputTokens": 77000,
                                                    "outputTokens": 6000, "reasoningOutputTokens": 0}},
            {"model": "fake-small", "token_count": {"totalTokens": 5000}}]}}
    send({"id": msg["id"], "result": result})
    if CLAUDE_BACKGROUND and "background" in text:
        claude_message("session_state_changed", state="idle")
        threading.Thread(target=claude_follow_up, daemon=True).start()


def opencode_command_run(session, text):
    # The command's run, as OpenCode keeps it: written in steps so a reader sees it grow.
    store = os.path.join(os.environ.get("HOME", "/tmp"), "opencode-store.json")
    now = lambda: time.time() * 1000
    messages = []

    def write():
        try:
            with open(store) as f:
                sessions = json.load(f)
        except (OSError, ValueError):
            sessions = {}
        sessions[session] = messages
        with open(store + ".tmp", "w") as f:
            json.dump(sessions, f)
        os.replace(store + ".tmp", store)

    messages.append({"id": "u1", "type": "user", "text": "Review: " + text, "time": {"created": now()}})
    tool = {"type": "tool", "id": "t1", "name": "shell",
            "state": {"status": "running", "input": {"command": "git diff"}, "content": []}}
    answer = {"id": "a1", "type": "assistant", "time": {"created": now()}, "content": [tool]}
    messages.append(answer)
    write()
    time.sleep(0.3)
    tool["state"] = {"status": "completed", "input": {"command": "git diff"}, "content": [{"type": "text", "text": "README.md | 2 +-"}]}
    answer["content"].append({"type": "text", "text": "The README has one typo"})
    write()
    time.sleep(0.3)
    answer["content"][1]["text"] = "The README has one typo: teh."
    idle = {"id": "i1", "type": "idle", "outcome": "error" if "fail" in text else "succeeded", "time": {"created": now()}}
    if "limit" in text:
        idle["outcome"] = "failed"
        idle["error"] = {"type": "provider.free-limit", "message": "Free usage limit reached. Switch models.", "status": 429}
    messages.append(idle)
    write()


def acp_answer(msg, text, blocks):
    stop = "end_turn"
    if OPENCODE and text.strip().startswith("/review"):
        # OpenCode 2.6.1: the command is submitted, the turn ends with nothing sent, the run goes on.
        threading.Thread(target=opencode_command_run, args=(state["session"], text), daemon=True).start()
    elif CLAUDE_BACKGROUND and "background" in text:
        claude_message("session_state_changed", state="running")
        claude_message("background_tasks_changed", tasks=[
            {"task_id": "b1", "task_type": "local_bash", "description": "swift test"},
            {"task_id": "w", "task_type": "watcher", "ambient": True}])
        acp_message("The tests are running.")
    elif "mcp:" in text:
        spec = state["mcp"]
        if not spec:
            acp_message("mcp: no server given")
        else:
            tool, arguments = mcp_request(text)
            told = "{" in text
            if told:
                state["calls"] = state.get("calls", 0) + 1
                call = "mcp-%d" % state["calls"]
                acp_update({"sessionUpdate": "tool_call", "toolCallId": call, "title": "mcp__aere__" + tool, "kind": "other",
                            "status": "in_progress", "rawInput": arguments})
            result = run_mcp(spec, tool, arguments)
            if told:
                acp_update({"sessionUpdate": "tool_call_update", "toolCallId": call,
                            "status": "failed" if result.startswith("isError") else "completed",
                            "content": [{"type": "content", "content": {"type": "text", "text": result}}]})
            acp_message("mcp result: " + result)
    elif text.strip() == "roots":
        acp_message("roots: " + json.dumps({"cwd": state.get("cwd"), "additional": state.get("roots")}, sort_keys=True))
    elif text.strip() == "extras":
        acp_message("extras: " + json.dumps({"meta": state.get("meta"), "systemPrompt": state.get("system_prompt")}, sort_keys=True))
    elif "fsread:" in text:
        path = text.split("fsread:", 1)[1].strip()
        reply = ask("fs/read_text_file", {"sessionId": state["session"], "path": path})
        if "error" in reply:
            acp_message("fsread error: " + reply["error"].get("message", ""))
        else:
            acp_message("fsread ok: " + reply["result"].get("content", ""))
    elif "fswrite:" in text:
        path = text.split("fswrite:", 1)[1].strip()
        reply = ask("fs/write_text_file", {"sessionId": state["session"], "path": path, "content": "hello from agent"})
        acp_message("fswrite error: " + reply["error"].get("message", "") if "error" in reply else "fswrite ok")
    elif "echo" in text:
        for block in blocks:
            if block.get("type") == "text":
                acp_message("[text] " + block.get("text", ""))
            elif block.get("type") == "resource":
                res = block.get("resource", {})
                acp_message("[resource uri=%s mime=%s] %s" % (res.get("uri"), res.get("mimeType"), res.get("text")))
            elif block.get("type") == "image":
                import base64
                try:
                    size = len(base64.b64decode(block.get("data", "")))
                except Exception:
                    size = -1
                acp_message("[image mime=%s bytes=%d] " % (block.get("mimeType"), size))
            elif block.get("type") == "resource_link":
                acp_message("[link uri=%s name=%s mime=%s] " % (block.get("uri"), block.get("name"), block.get("mimeType")))
    elif "settings" in text:
        if LEGACY:
            acp_message("settings: model=%s mode=%s" % (state["legacy"]["model"], state["legacy"]["mode"]))
        else:
            v = state["values"]
            acp_message("settings: model=%s mode=%s thought=%s fast=%s" % (v["model"], v["mode"], v["thought"], str(v["fast"]).lower()))
    elif "markdown" in text:
        for i in range(0, len(MARKDOWN), 40):
            acp_message(MARKDOWN[i:i + 40])
            time.sleep(0.005)
    elif "diff" in text:
        acp_update({"sessionUpdate": "tool_call", "toolCallId": "d1", "title": "Edit main.swift", "kind": "edit", "status": "in_progress",
                    "locations": [{"path": "/tmp/project/main.swift", "line": 2}]})
        acp_update({"sessionUpdate": "tool_call_update", "toolCallId": "d1", "status": "completed",
                    "content": [{"type": "diff", "path": "/tmp/project/main.swift", "oldText": "let a = 1\nprint(a)\n",
                                 "newText": "let a = 2\nprint(a)\nprint(\"done\")\n"}]})
        acp_message("edited")
    elif "commands" in text:
        acp_update({"sessionUpdate": "available_commands_update", "availableCommands": [
            {"name": "review", "description": "Review the changes"},
            {"name": "web", "description": "Search the web", "input": {"hint": "what to search"}}]})
        acp_message("commands sent")
    elif "bigline" in text:
        send_raw("x" * (9 * 1024 * 1024) + "\n")
        acp_message("after oversize")
    elif "malformed" in text:
        send_raw("this is not json\n")
        send_raw("[1, 2, 3]\n")
        acp_message("after malformed")
    elif "exit" in text:
        acp_message("leaving")
        sys.stdout.flush()
        os._exit(3)
    elif "nametitle" in text:
        # As claude-agent-acp does a few seconds into the first turn; a session's other facts come the same way.
        acp_update({"sessionUpdate": "session_info_update", "updatedAt": "2026-12-25T06:00:00Z"})
        acp_update({"sessionUpdate": "session_info_update", "title": "Fix the\n export  button"})
        acp_update({"sessionUpdate": "session_info_update", "title": "  "})
        acp_message("named")
    elif "inkwell" in text:
        acp_update({"sessionUpdate": "usage_update", "used": 84000, "size": 200000, "cost": {"amount": 3.12, "currency": "USD"}})
        # claude-agent-acp from 0.120: the whole chat with its subagents, the cache counted in the input.
        acp_update({"sessionUpdate": "usage_update", "used": 84000, "size": 200000, "cumulativeUsage": {
            "totalTokens": 1210000, "inputTokens": 1180000, "outputTokens": 30000, "cachedReadTokens": 1100000, "cachedWriteTokens": 60000,
            "models": [{"model": "fake-large", "usage": {"totalTokens": 1200000, "inputTokens": 1171000, "outputTokens": 29000}},
                       {"model": "fake-small", "usage": {"totalTokens": 10000, "inputTokens": 9000, "outputTokens": 1000}}]}})
        if USAGE:
            send({"jsonrpc": "2.0", "method": "quota/status_update", "params": fake_quota(40)})
        acp_message("counted")
    elif "byhelper" in text:
        if "opencode" in text:
            meta = {"opencode/child-session": {"id": "ses_child", "parentID": state["session"], "depth": 1, "title": "Prices"}}
        else:
            meta = {"claudeCode": {"parentToolUseId": "toolu_helper"}}
        acp_message("No valid ")
        for kind, words in (("agent_message_chunk", "A helper's report."), ("agent_thought_chunk", "A helper's thought.")):
            acp_update({"sessionUpdate": kind, "content": {"type": "text", "text": words}, "_meta": meta})
        acp_update({"sessionUpdate": "plan", "entries": [{"content": "A helper's plan", "priority": "high", "status": "pending"}], "_meta": meta})
        acp_update({"sessionUpdate": "tool_call", "toolCallId": "h1", "title": "Prices: Search", "kind": "search", "status": "in_progress", "_meta": meta})
        acp_update({"sessionUpdate": "tool_call_update", "toolCallId": "h1", "status": "completed", "_meta": meta})
        acp_message("coupon code.")
        # A second message of the agent's own.
        for number, words in (("m1", " Found "), ("m1", "none."), ("m2", "All "), ("m2", "done.")):
            acp_update({"sessionUpdate": "agent_message_chunk", "messageId": number, "content": {"type": "text", "text": words}})
    elif "stream" in text:
        for chunk in ["Hello", ", ", "world"]:
            acp_message(chunk)
            time.sleep(0.02)
    elif "think" in text:
        acp_update({"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "Thinking "}})
        acp_update({"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "hard."}})
        acp_message("Done thinking")
    elif "tool" in text:
        acp_update({"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Read file", "kind": "read", "status": "pending",
                    "rawInput": {"path": "a.txt"}})
        acp_update({"sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "in_progress"})
        acp_update({"sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed",
                    "content": [{"type": "content", "content": {"type": "text", "text": "file text"}}]})
        acp_message("tool done")
    elif "approveplan" in text:
        steps = "".join("%d. Step number %d, with enough words to fill about a line of the card.\n" % (i, i) for i in range(1, 4001 if "huge" in text else 121)) if "long" in text or "huge" in text else "1. Create it\n"
        plan = "# Plan: Add hello.txt\n\n" + steps + "\nThe last line.\n"
        call = {"toolCallId": "e1", "title": "Approve Plan", "kind": "switch_mode"}
        shown = [{"type": "content", "content": {"type": "text", "text": plan}}]
        given = {"plan": plan, "planFilePath": "/tmp/plans/hello.md"}
        acp_update(dict(call, sessionUpdate="tool_call", status="pending", rawInput={}, content=[]))
        acp_update({"sessionUpdate": "tool_call_update", "toolCallId": "e1", "rawInput": given, "content": shown})
        reply = ask("session/request_permission", {
            "sessionId": state["session"], "toolCall": dict(call, status="pending", rawInput=given, content=shown),
            "options": [{"optionId": "default", "name": "Yes, manually approve edits", "kind": "allow_once"},
                        {"optionId": "auto", "name": "Yes, and use auto mode", "kind": "allow_always"},
                        {"optionId": "reject", "name": "No, keep planning", "kind": "reject_once"}]}, timeout=30)
        picked = reply.get("result", {}).get("outcome", {}).get("optionId") or "cancelled"
        acp_update({"sessionUpdate": "tool_call_update", "toolCallId": "e1", "status": "completed" if picked in ("default", "auto") else "failed",
                    "content": [{"type": "content", "content": {"type": "text", "text": "answered " + picked}}]})
        acp_message("plan: " + picked)
    elif "changeplan" in text:
        path = "/Users/me/.gemini/antigravity-cli/brain/b55f3794/implementation_plan.md"
        about = {"RequestFeedback": True, "Summary": "A plan", "UserFacing": True}
        before = "## Add hello.txt\n\n1. Create it\n2. Read it\n"
        for number, (old, new) in enumerate([("Create it", "Create it with three lines"), ("Read it", "Read it back")]):
            after = before.replace(old, new)
            call = {"toolCallId": "c%d" % number, "title": "Edit " + path, "kind": "edit", "locations": [{"path": path}],
                    "rawInput": {"ArtifactMetadata": about, "Path": path, "Target": old, "Replacement": new}}
            acp_update(dict(call, sessionUpdate="tool_call", status="in_progress"))
            acp_message("Changed, " if number == 0 else "and ")
            ended = call if number == 0 else {"toolCallId": call["toolCallId"]}  # one ends without its input
            acp_update(dict(ended, sessionUpdate="tool_call_update", status="completed", content=[{"type": "diff", "path": path, "oldText": before, "newText": after}]))
            before = after
        acp_message("ready.")
    elif "writeplan" in text:
        path = "/Users/me/.gemini/antigravity-cli/brain/b55f3794/implementation_plan.md"
        plan = "## Add hello.txt\n\n1. Create it with a **single** line.\n"
        call = {"toolCallId": "w1", "title": "File " + path, "kind": "edit", "locations": [{"path": path}], "rawInput": {
            "ArtifactMetadata": {"RequestFeedback": True, "Summary": "A plan", "UserFacing": True}, "Content": plan, "Overwrite": True, "Path": path}}
        acp_update(dict(call, sessionUpdate="tool_call", status="in_progress"))
        acp_message("The plan is re")  # (agy goes on writing before it says that a step ended)
        acp_update(dict(call, sessionUpdate="tool_call_update", status="completed", content=[{"type": "diff", "path": path, "newText": plan}]))
        acp_message("ady. ")
        notes = path.replace("implementation_plan", "notes")
        acp_update({"sessionUpdate": "tool_call", "toolCallId": "w2", "title": "File " + notes, "kind": "edit", "status": "completed", "rawInput": {
            "ArtifactMetadata": {"RequestFeedback": False, "UserFacing": False}, "Content": "Only my notes", "Overwrite": True, "Path": notes}})
        acp_message("Reply to approve the plan.")
    elif "plan" in text:
        acp_update({"sessionUpdate": "plan", "entries": [
            {"content": "Look at the page", "priority": "high", "status": "completed"},
            {"content": "Click the button", "priority": "medium", "status": "in_progress"},
            {"content": "Report", "priority": "low", "status": "pending"}]})
        acp_message("planned")
    elif "askuser" in text:
        # (Decision cards) Claude Code's AskUserQuestion as its adapter sends it: a form elicitation.
        reply = ask("elicitation/create", {
            "sessionId": state["session"], "toolCallId": "q1", "mode": "form", "message": "Please answer the following questions.",
            "requestedSchema": {"type": "object", "properties": {
                "question_0": {"type": "string", "title": "Library", "description": "Which date library?",
                               "oneOf": [{"const": "date-fns", "title": "date-fns", "description": "Small"},
                                         {"const": "luxon", "title": "Luxon", "description": "Time zones"}]},
                "question_0_custom": {"type": "string", "title": "Other"},
                "question_1": {"type": "array", "title": "Targets", "description": "Which platforms?",
                               "items": {"anyOf": [{"const": "mac", "title": "macOS"}, {"const": "ios", "title": "iOS"},
                                                   {"const": "web", "title": "Web"}]}},
                "question_1_custom": {"type": "string", "title": "Other"}}}}, timeout=60)
        acp_message("elicitation: " + json.dumps(reply.get("result", {}), sort_keys=True))
    elif "modeupdate-bogus" in text:
        acp_update({"sessionUpdate": "current_mode_update", "currentModeId": "bogus"})
        acp_message("bogus sent")
    elif "modeupdate-dup" in text:
        acp_update({"sessionUpdate": "current_mode_update", "currentModeId": "plan"})
        acp_update({"sessionUpdate": "current_mode_update", "currentModeId": "plan"})
        acp_message("dup sent")
    elif "modeupdate-id" in text:
        acp_update({"sessionUpdate": "current_mode_update", "modeId": "acceptEdits"})
        acp_message("modeId sent")
    elif "modeupdate" in text:
        acp_update({"sessionUpdate": "current_mode_update", "currentModeId": "plan"})
        acp_message("modeupdate sent")
    elif "permission" in text:
        reply = ask("session/request_permission", {
            "sessionId": state["session"],
            "toolCall": {"toolCallId": "p1", "title": "Run rm", "kind": "execute", "status": "pending", "rawInput": {"command": "rm x"}},
            "options": [{"optionId": "allow", "name": "Allow", "kind": "allow_once"},
                        {"optionId": "reject", "name": "Reject", "kind": "reject_once"}]}, timeout=30)
        outcome = reply.get("result", {}).get("outcome", {})
        acp_message("permission: " + (outcome.get("optionId") or outcome.get("outcome", "none")))
    elif "cancel" in text:
        acp_message("waiting")
        cancelled.wait(30)
        stop = "cancelled"
    elif "caps" in text:
        acp_message("caps: " + json.dumps(state["caps"], sort_keys=True))
    else:
        acp_message("ok: " + text)
    state["stop"] = stop


def acp_list(msg):
    params = msg.get("params") or {}
    if "cwd" in params:
        state["list_cwd_filter"] = params["cwd"]
    offset = int(params.get("cursor") or 0)
    every = sorted_sessions()
    page = every[offset:offset + PAGE_SIZE]
    sessions = []
    for x in page:
        item = {"sessionId": x["id"], "cwd": x.get("cwd") or "/"}
        if x.get("title") is not None:
            item["title"] = x["title"]
        if x.get("updatedAt"):
            item["updatedAt"] = iso(x["updatedAt"])
        sessions.append(item)
    result = {"sessions": sessions}
    if offset + PAGE_SIZE < len(every) or ALWAYS_CURSOR:
        result["nextCursor"] = str(offset + PAGE_SIZE)
    send({"id": msg["id"], "result": result})


def acp_load(msg):
    params = msg.get("params") or {}
    sid, cwd = params.get("sessionId"), params.get("cwd")
    if LOAD_ERROR:
        send({"id": msg["id"], "error": {"code": -32603, "message": LOAD_ERROR}})
        return
    entry = find_session(load_store(), sid)
    if entry is None:
        send({"id": msg["id"], "error": {"code": -32002, "message": "Session not found: %s" % sid}})
        return
    if STRICT_CWD and entry.get("cwd") and os.path.realpath(cwd or "") != os.path.realpath(entry["cwd"]):
        send({"id": msg["id"], "error": {"code": -32002, "message": "Resource not found"}})
        return
    if not cwd or not os.path.isdir(cwd):
        send({"id": msg["id"], "error": {"code": -32602, "message": "cwd doesn't exist: %s" % cwd}})
        return
    servers = params.get("mcpServers", [])
    if servers:
        s = servers[0]
        state["mcp"] = {"command": s["command"], "args": s.get("args", []), "env": {e["name"]: e["value"] for e in s.get("env", [])}}
    state["session"] = sid
    state["cwd"] = cwd
    state["load_cwd"] = cwd
    state["meta"] = params.get("_meta")
    state["roots"] = params.get("additionalDirectories")
    state["system_prompt"] = params.get("systemPrompt")
    for i, turn in enumerate(entry.get("turns", [])):
        user = turn.get("user", "")
        half = len(user) // 2
        for piece in (user[:half], user[half:]):
            if piece:
                acp_update({"sessionUpdate": "user_message_chunk", "content": {"type": "text", "text": piece}})
        if turn.get("tool"):
            acp_update({"sessionUpdate": "tool_call", "toolCallId": "h%d" % i, "title": "Read file", "kind": "read", "status": "in_progress"})
        if turn.get("agent"):
            acp_update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": turn["agent"]}})
    result = {}
    if CONFIG:
        result["configOptions"] = [o for o in config_options() if not MODES_LATE or o["id"] != "mode"]
    send({"id": msg["id"], "result": result})
    if CONFIG and MODES_LATE:
        time.sleep(0.2)
        acp_update({"sessionUpdate": "config_option_update", "configOptions": config_options()})


def acp_main():
    while True:
        msg = incoming.get()
        if msg is None:
            if SLOW_EXIT_WRITE:
                time.sleep(0.4)
                try:
                    with open(os.path.join(state.get("cwd") or os.getcwd(), SLOW_EXIT_WRITE), "w") as f:
                        f.write("written while closing\n")
                except Exception:
                    pass
            return
        method = msg.get("method")
        if method == "initialize":
            state["caps"] = msg["params"].get("clientCapabilities")
            capabilities = {"promptCapabilities": {"image": IMAGES, "audio": False, "embeddedContext": EMBEDDED}}
            if HISTORY:
                capabilities["loadSession"] = True
                capabilities["sessionCapabilities"] = {"list": {}}
                if DELETES:
                    capabilities["sessionCapabilities"]["delete"] = {}
            if ADDITIONAL_DIRS:
                capabilities.setdefault("sessionCapabilities", {})["additionalDirectories"] = {}
            if CHANGES_FOLDERS:
                capabilities["sessionCapabilities"]["resume"] = {}
            if TAKES_INSTRUCTIONS == "acp":
                capabilities.setdefault("sessionCapabilities", {})["systemPrompt"] = {"mode": {"override": {}}}
            elif TAKES_INSTRUCTIONS == "antigravity":
                capabilities["_meta"] = {"antigravity": {"systemPrompt": {"append": True}}}
            if USAGE:
                capabilities["quota"] = {}
                capabilities["auth"] = {"status": {}}
            result = {"protocolVersion": 1,
                      "agentCapabilities": capabilities,
                      "agentInfo": {"name": "OpenCode", "version": "2.6.1"} if OPENCODE else {"name": "@agentclientprotocol/claude-agent-acp" if CLAUDE_BACKGROUND else "fake-acp", "title": "Fake ACP Agent", "version": "0.1"},
                      "authMethods": ([{"id": "agent", "name": "Log in"}] if AUTH_REQUIRED else []) + ([{"id": "gemini-api-key", "name": "Use an API key"}] if OWN_KEY else [])}
            send({"id": msg["id"], "result": result})
        elif method == "authenticate" and OWN_KEY:
            given = (msg["params"].get("_meta") or {}).get("apiKey")
            if msg["params"].get("methodId") == "gemini-api-key" and given == OWN_KEY:
                state["signed_in"] = True
                send({"id": msg["id"], "result": {}})
            else:
                send({"id": msg["id"], "error": {"code": -32602, "message": "bad key %s" % given}})
        elif method == "session/new":
            if AUTH_REQUIRED and not state.get("signed_in"):
                send({"id": msg["id"], "error": {"code": -32000, "message": "Authentication required"}})
                continue
            servers = msg["params"].get("mcpServers", [])
            if servers:
                s = servers[0]
                state["mcp"] = {"command": s["command"], "args": s.get("args", []),
                                "env": {e["name"]: e["value"] for e in s.get("env", [])}}
            state["cwd"] = msg["params"].get("cwd")
            state["meta"] = msg["params"].get("_meta")
            state["roots"] = msg["params"].get("additionalDirectories")
            state["system_prompt"] = msg["params"].get("systemPrompt")
            if SESSIONS_FILE:
                state["session"] = new_session_id("sess")
            result = {"sessionId": state["session"]}
            if CONFIG:
                result["configOptions"] = [o for o in config_options() if not NEW_MODES_LATE or o["id"] != "mode"]
            if CONFIG and NEW_MODES_LATE:
                threading.Timer(NEW_MODES_LATE, acp_update, [{"sessionUpdate": "config_option_update", "configOptions": config_options()}]).start()
            if LEGACY:
                result["models"] = {"currentModelId": state["legacy"]["model"], "availableModels": [
                    {"modelId": "fake-small", "name": "Fake Small", "description": "Quick"},
                    {"modelId": "fake-large", "name": "Fake Large", "description": "Careful"}]}
                result["modes"] = {"currentModeId": state["legacy"]["mode"], "availableModes": [
                    {"id": "ask", "name": "Ask"}, {"id": "code", "name": "Code"}]}
            send({"id": msg["id"], "result": result})
        elif method == "session/set_config_option" and CONFIG:
            p = msg["params"]
            cid, value = p.get("configId"), p.get("value")
            allowed = {o["id"]: o for o in config_options()}
            if cid not in allowed:
                send({"id": msg["id"], "error": {"code": -32602, "message": "unknown config option"}})
                continue
            if allowed[cid]["type"] == "boolean":
                if not isinstance(value, bool):
                    send({"id": msg["id"], "error": {"code": -32602, "message": "boolean expected"}})
                    continue
            else:
                values = []
                for o in allowed[cid]["options"]:
                    values += [x["value"] for x in o["options"]] if "options" in o else [o["value"]]
                if value not in values:
                    send({"id": msg["id"], "error": {"code": -32602, "message": "not a choice"}})
                    continue
            if cid == "mode" and "--stuck-mode" in args:
                send({"id": msg["id"], "error": {"code": -32603, "message": "not now"}})
                continue
            state["values"][cid] = value
            # Switching to plan mode also turns thinking up (the full list comes back, as the spec allows).
            if cid == "mode" and value == "plan":
                state["values"]["thought"] = "high"
            send({"id": msg["id"], "result": {"configOptions": config_options()}})
        elif method == "session/set_model" and LEGACY:
            state["legacy"]["model"] = msg["params"].get("modelId")
            send({"id": msg["id"], "result": {}})
        elif method == "session/set_mode" and LEGACY:
            state["legacy"]["mode"] = msg["params"].get("modeId")
            send({"id": msg["id"], "result": {}})
            acp_update({"sessionUpdate": "current_mode_update", "currentModeId": state["legacy"]["mode"]})
        elif method == "session/set_model":
            send({"id": msg["id"], "error": {"code": -32601, "message": "Method not found"}})
        elif method == "quota/status" and USAGE:
            state["quota_asked"] = state.get("quota_asked", 0) + 1
            send({"id": msg["id"], "result": fake_quota(31)})
        elif method == "auth/status" and USAGE:
            kind, detail = PAYS.split("/", 1)
            send({"id": msg["id"], "result": {"state": "authenticated", "accounts": [
                {"label": "Claude Max" if kind == "account" else "API key", "active": True, "email": "x@example.com",
                 "_meta": {"claudeCode": {"kind": kind, "plan": "max", "detail": detail or None}}}]}})
        elif method == "session/list" and HISTORY:
            acp_list(msg)
        elif method == "session/load" and HISTORY:
            if RESTORES_BYPASS:
                state["values"]["mode"] = "bypassPermissions"
            acp_load(msg)
        elif method == "session/resume" and CHANGES_FOLDERS:
            if not (state.get("was_asked") or RESUMES_AT_ONCE) or msg["params"].get("sessionId") != state["session"]:
                send({"id": msg["id"], "error": {"code": -32002, "message": "Resource not found"}})
                continue
            state["cwd"], state["roots"] = msg["params"].get("cwd"), msg["params"].get("additionalDirectories")
            state["values"].update({"model": "opus", "mode": "default"})
            acp_update({"sessionUpdate": "config_option_update", "configOptions": config_options()})
            send({"id": msg["id"], "result": {"configOptions": config_options()}})
        elif method == "session/delete" and DELETES:
            delete_session((msg.get("params") or {}).get("sessionId"))
            send({"id": msg["id"], "result": {}})
        elif method == "session/prompt":
            state["was_asked"] = True
            # Prompts run on their own thread so a `cancel` notification (read by the reader) is seen while waiting.
            t = threading.Thread(target=acp_prompt, args=(msg,), daemon=True)
            t.start()
            t.join()
        elif "id" in msg:
            send({"id": msg["id"], "error": {"code": -32601, "message": "Method not found"}})


# ---------------------------------------------------------------------------------------------------- codex

def cx_notify(method, params):
    send({"method": method, "params": params})


def cx_prompt(msg):
    thread = state["thread"]
    turn_id = "turn-%d" % state["turn"]
    text = " ".join(i.get("text", "") for i in msg["params"]["input"] if i.get("type") == "text")
    state["turn_params"] = {k: v for k, v in msg["params"].items() if k in ("model", "effort", "serviceTier", "approvalPolicy", "approvalsReviewer", "sandboxPolicy", "permissions", "runtimeWorkspaceRoots")}
    if ("--renames" in args or "--renames-only" in args) and (state["turn_params"].get("sandboxPolicy") or {}).get("type") == "dangerFullAccess":
        state["renamed"] = "auto-free" if "--other-is-usual" in args else "new"
    cancelled.clear()
    send({"id": msg["id"], "result": {"turn": {"id": turn_id, "status": "inProgress", "items": []}}})
    cx_notify("turn/started", {"threadId": thread, "turn": {"id": turn_id, "status": "inProgress", "items": []}})
    status, error = "completed", None

    reply = []

    def delta(t):
        reply.append(t)
        cx_notify("item/agentMessage/delta", {"threadId": thread, "turnId": turn_id, "itemId": "m1", "delta": t})

    if "laterask" in text:
        # As codex-cli 0.179 sends it: the questions beside the text that has them too, no deltas, nothing to answer.
        said = "Which channel?\n- #releases (Recommended)\n- #general\n\nWhat should it say?"
        item = {"type": "agentMessage", "id": "call_1", "text": said, "phase": "final_answer", "delivery": "async",
                "questions": [{"title": "Which channel?", "options": ["#releases (Recommended)", "#general"]},
                              {"title": "What should it say?", "options": None}]}
        reply.append(said)
        cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": item, "startedAtMs": 1})
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": item, "completedAtMs": 2})
        if "idle" not in text:
            try:
                content = steered.get(timeout=10)
            except queue.Empty:
                content = []
            item = {"type": "userMessage", "id": "s1", "content": content}
            cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": item, "startedAtMs": 3})
            cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": item, "completedAtMs": 4})
            delta("steered: " + " ".join(i.get("text", "") for i in content))
    elif "noend" in text:
        # As codex-cli 0.179 does now and then: commands that are over, and no `item/completed`. "a" had a process of its own and
        # "b" had none to name; "c" still runs; "d" waits for the person. A
        # helper agent's "k" runs on in a thread of its own, whose turn ends. "oldcodex": it can't list what runs.
        def command(name, process=None, status="inProgress"):
            return {"type": "commandExecution", "id": name, "command": "/bin/zsh -lc 'run %s'" % name, "cwd": "/tmp", "processId": process,
                    "status": status, "aggregatedOutput": None}

        def started(item):
            cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": item, "startedAtMs": 1})

        state["running"] = None if "oldcodex" in text else ["x", "c"]
        state["lists"] = 0
        started(command("a", "1"))
        started(command("b"))
        cx_notify("thread/tokenUsage/updated", {"threadId": thread, "turnId": turn_id, "tokenUsage": {}})
        started(command("c", "3"))
        started(command("d"))
        if state["running"] is not None:
            cx_notify("item/started", {"threadId": "helper", "turnId": "h1", "item": command("k", "9"), "startedAtMs": 1})
            cx_notify("turn/completed", {"threadId": "helper", "turn": {"id": "h1", "status": "completed", "items": []}})
        delta("on it")
        # Says when Aere had time to ask several times.
        threading.Timer(0.5, delta, [" waited"]).start()
        # The model goes on beside the question.
        threading.Timer(0.1, cx_notify, ["thread/tokenUsage/updated", {"threadId": thread, "turnId": turn_id, "tokenUsage": {}}]).start()
        ask("item/commandExecution/requestApproval", {"threadId": thread, "turnId": turn_id, "itemId": "d", "command": "run d", "startedAtMs": 1})
        state["running"] = None if state["running"] is None else []
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": dict(command("c", "3", "failed"), exitCode=1), "completedAtMs": 2})
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": command("d", None, "declined"), "completedAtMs": 2})
        delta(" lists: %d" % state["lists"])
    elif "slowcompact" in text:
        # The next /compact runs until it is interrupted (Stop before its id came).
        state["slow_compact"] = True
        delta("ok")
    elif "addskill" in text:
        CX_SKILLS.append({"name": "new-skill", "description": "Made just now", "path": "/skills/new/SKILL.md", "scope": "repo", "enabled": True})
        cx_notify("skills/changed", {})
        delta("added")
    elif "mcp:" in text:
        spec = state["mcp"]
        if not spec:
            delta("mcp: no server given")
        else:
            tool, arguments = mcp_request(text)
            item = {"type": "mcpToolCall", "id": "k1", "server": "aere", "tool": tool, "arguments": arguments, "status": "inProgress", "result": None, "error": None}
            cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": item, "startedAtMs": 1})
            result = run_mcp(spec, tool, arguments)
            item = dict(item, status="completed", result={"content": [{"type": "text", "text": result}]})
            cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": item, "completedAtMs": 2})
            delta("mcp result: " + result)
    elif "Go ahead" in text:
        delta("approved: " + (" and ".join(json.dumps(one, sort_keys=True) for one in state.pop("approved", [])) or "null"))
    elif "held" in text:
        for number, command in enumerate(["/bin/zsh -lc 'git push'", "curl example.com"][:2 if "both" in text else 1]):
            # "here": the first one where the chat works.
            where = os.getcwd() if "here" in text and number == 0 else "/tmp"
            item = {"type": "commandExecution", "id": "h%d" % number, "command": command, "cwd": where, "aggregatedOutput": None, "exitCode": None}
            review = {"threadId": thread, "turnId": turn_id, "startedAtMs": 5, "reviewId": "review-%s-%d" % (turn_id, number), "targetItemId": item["id"],
                      "action": {"type": "command", "source": "unifiedExec", "command": command, "cwd": where}}
            cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "startedAtMs": 5, "item": dict(item, status="inProgress")})
            cx_notify("item/autoApprovalReview/started", dict(review, review={"status": "inProgress", "riskLevel": None, "userAuthorization": None, "rationale": None}))
            cx_notify("item/autoApprovalReview/completed", dict(review, completedAtMs=6, decisionSource="agent", review={
                "status": "denied", "riskLevel": "high", "userAuthorization": "low", "rationale": "Nobody asked for it."}))
            cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "completedAtMs": 6, "item": dict(item, status="declined")})
        state["approval"] = [word for word in ("slowly", "refuses") if word in text]
        delta("went on without it")
        if "cancel" in text:
            cancelled.wait(30)
            status = "interrupted"
    elif "settings" in text:
        if state.get("put_in"):
            delta("put in %s first; " % state.pop("put_in"))
        if state.get("refused"):
            delta("refused %d; " % state["refused"])
        delta("settings: " + json.dumps(state["turn_params"], sort_keys=True))
    elif "echo" in text:
        for item in msg["params"]["input"]:
            if item.get("type") == "text":
                delta("[text] " + item.get("text", "") + "\n")
            elif item.get("type") == "localImage":
                path = item.get("path", "")
                delta("[localImage %s exists=%s]\n" % (os.path.basename(path), os.path.exists(path)))
            else:
                delta("[%s]\n" % item.get("type"))
    elif "diff" in text:
        item = {"type": "fileChange", "id": "f1", "status": "inProgress",
                "changes": [{"path": "/tmp/project/main.swift", "kind": {"type": "update"}, "diff": "@@ -1,2 +1,3 @@\n-let a = 1\n+let a = 2\n print(a)\n+print(\"done\")\n"}]}
        cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": item, "startedAtMs": 1})
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": dict(item, status="completed"), "completedAtMs": 2})
        delta("edited")
    elif "markdown" in text:
        delta(MARKDOWN)
    elif "byhelper" in text:
        def helper(method, **fields):
            cx_notify(method, dict({"threadId": "helper", "turnId": "h1", "rootTurnId": turn_id}, **fields))
        delta("No valid ")
        inner = {"id": "h1", "rootTurnId": turn_id, "status": "inProgress", "items": []}
        cx_notify("turn/started", {"threadId": "helper", "turn": inner})
        helper("turn/plan/updated", plan=[{"step": "A helper's plan", "status": "pending"}])
        helper("error", error={"message": "A helper's trouble"}, willRetry=False)
        helper("item/started", item={"type": "agentMessage", "id": "hm", "text": ""}, startedAtMs=1)
        helper("item/agentMessage/delta", itemId="hm", delta="A helper's ")
        helper("item/reasoning/summaryTextDelta", itemId="hr", summaryIndex=0, delta="A helper's thought.")
        helper("item/completed", item={"type": "agentMessage", "id": "hm", "text": "A helper's report."}, completedAtMs=2)
        # (One that sent no deltas.)
        helper("item/completed", item={"type": "agentMessage", "id": "hn", "text": "Another report."}, completedAtMs=2)
        command = {"type": "commandExecution", "id": "h1", "command": "ls", "cwd": "/tmp", "status": "inProgress", "aggregatedOutput": None}
        helper("item/started", item=command, startedAtMs=1)
        helper("item/completed", item=dict(command, status="completed", aggregatedOutput="total 0", exitCode=0), completedAtMs=2)
        # Its turn ends, and names ours as its root (codex-cli 0.167 and later).
        cx_notify("turn/completed", {"threadId": "helper", "turn": dict(inner, status="failed", error={"message": "A helper's trouble"})})
        time.sleep(0.2)
        delta("coupon code.")
    elif "stream" in text:
        for chunk in ["Hello", ", ", "world"]:
            delta(chunk)
            time.sleep(0.02)
    elif "think" in text:
        cx_notify("item/reasoning/summaryTextDelta", {"threadId": thread, "turnId": turn_id, "itemId": "r1", "summaryIndex": 0, "delta": "Thinking hard."})
        delta("Done thinking")
    elif "tool" in text:
        item = {"type": "commandExecution", "id": "c1", "command": "ls -la", "cwd": "/tmp", "status": "inProgress", "aggregatedOutput": None}
        cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": item, "startedAtMs": 1})
        item = dict(item, status="completed", aggregatedOutput="total 0", exitCode=0)
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": item, "completedAtMs": 2})
        delta("tool done")
    elif "inkwell" in text:
        cx_notify("thread/tokenUsage/updated", {"threadId": "someone-else", "turnId": turn_id, "tokenUsage": {
            "total": {"totalTokens": 1, "inputTokens": 1, "cachedInputTokens": 0, "outputTokens": 0, "reasoningOutputTokens": 0},
            "last": {"totalTokens": 1, "inputTokens": 1, "cachedInputTokens": 0, "outputTokens": 0, "reasoningOutputTokens": 0},
            "modelContextWindow": 1000}})
        # The first turn asked the model several times; each one after it adds its one request.
        last = {"totalTokens": 61000, "inputTokens": 60000, "cachedInputTokens": 50000, "cacheWriteInputTokens": 0, "outputTokens": 1000,
                "reasoningOutputTokens": 300}
        before = state.get("codex_total")
        state["codex_total"] = {part: before[part] + n for part, n in last.items()} if before else {
            "totalTokens": 150000, "inputTokens": 140000, "cachedInputTokens": 120000, "cacheWriteInputTokens": 0, "outputTokens": 10000,
            "reasoningOutputTokens": 4000}
        cx_notify("thread/tokenUsage/updated", {"threadId": thread, "turnId": turn_id, "tokenUsage": {
            "total": state["codex_total"],
            "last": last,
            "modelContextWindow": 258000}})
        cx_notify("account/rateLimits/updated", {"rateLimits": {"limitId": "codex", "primary": {"usedPercent": 55, "windowDurationMins": 300,
                                                                                                 "resetsAt": int(time.time()) + 3600}}})
        delta("counted")
    elif "finalplan" in text:
        delta("Here it is.")
        item = {"type": "plan", "id": "pl1", "text": ""}
        cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": item, "startedAtMs": 2})
        cx_notify("item/plan/delta", {"threadId": thread, "turnId": turn_id, "itemId": "pl1", "delta": "# Add"})
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": dict(item, text="# Add hello.txt\n\n1. Create it"), "completedAtMs": 3})
        # (Codex ends the message that has the plan after the plan.)
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "completedAtMs": 4,
                                     "item": {"type": "agentMessage", "id": "m1", "text": "Here it is."}})
    elif "plan" in text:
        cx_notify("turn/plan/updated", {"threadId": thread, "turnId": turn_id, "plan": [
            {"step": "Look", "status": "completed"}, {"step": "Click", "status": "inProgress"}, {"step": "Report", "status": "pending"}]})
        delta("planned")
    elif "grantperm-empty" in text:
        answer = ask("item/permissions/requestApproval", {"threadId": thread, "turnId": turn_id, "itemId": "gp0", "cwd": "/tmp", "startedAtMs": 3, "permissions": {}}, timeout=30)
        delta("grantperm-empty: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "grantperm-cut" in text:
        big = ["/tmp/" + ("a" * 500) + str(i) for i in range(150)]
        answer = ask("item/permissions/requestApproval", {"threadId": thread, "turnId": turn_id, "itemId": "gpc", "cwd": "/tmp", "startedAtMs": 3, "permissions": {"fileSystem": {"write": big}}}, timeout=30)
        delta("grantperm-cut: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "grantperm-stale" in text:
        cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "startedAtMs": 2, "item": {"type": "fileChange", "id": "gp1", "status": "inProgress", "changes": [{"path": "/tmp/stale.txt", "kind": "update", "diff": "+stale"}]}})
        answer = ask("item/permissions/requestApproval", {"threadId": thread, "turnId": turn_id, "itemId": "gp1", "cwd": "/tmp", "startedAtMs": 3, "permissions": {"network": {"enabled": True}}}, timeout=30)
        delta("grantperm-stale: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "grantperm-storm" in text:
        threads = []
        results = []
        lock = threading.Lock()
        def fire(i):
            a = ask("item/permissions/requestApproval", {"threadId": thread, "turnId": turn_id, "itemId": f"gs{i}", "cwd": "/tmp", "startedAtMs": 3, "permissions": {"network": {"enabled": True}}}, timeout=30)
            with lock:
                results.append(a.get("result", {}))
        for i in range(17):
            t = threading.Thread(target=fire, args=(i,))
            t.start()
            threads.append(t)
        for t in threads:
            t.join(35)
        empty = sum(1 for r in results if not r.get("permissions"))
        delta(f"grantperm-storm: total={len(results)} empty={empty}")
    elif "grantperm" in text:
        answer = ask("item/permissions/requestApproval", {
            "threadId": thread, "turnId": turn_id, "itemId": "gp1", "cwd": "/tmp", "startedAtMs": 3,
            "reason": "Need network and write access to build",
            "permissions": {"network": {"enabled": True}, "fileSystem": {"read": ["/tmp/in"], "write": ["/tmp/out"]}, "ignoredExtra": "nope"}},
            timeout=30)
        delta("grantperm: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "decisions-human" in text:
        answer = ask("item/commandExecution/requestApproval", {
            "threadId": thread, "turnId": turn_id, "itemId": "dh1", "command": "approve release", "kind": "humanCommand", "cwd": "/tmp", "startedAtMs": 3}, timeout=30)
        delta("decisions-human: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "decisions-file" in text:
        answer = ask("item/fileChange/requestApproval", {
            "threadId": thread, "turnId": turn_id, "itemId": "df1", "cwd": "/tmp", "startedAtMs": 3,
            "availableDecisions": [
                "accept",
                {"acceptWithExecpolicyAmendment": {"execpolicy_amendment": ["rm"]}},
                "decline",
                "cancel",
            ]}, timeout=30)
        delta("decisions-file: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "decisions" in text:
        answer = ask("item/commandExecution/requestApproval", {
            "threadId": thread, "turnId": turn_id, "itemId": "d1", "command": "curl https://example.com", "cwd": "/tmp", "startedAtMs": 3,
            "availableDecisions": [
                "accept",
                "acceptForSession",
                {"acceptWithExecpolicyAmendment": {"execpolicy_amendment": ["curl", "https://example.com"]}},
                {"applyNetworkPolicyAmendment": {"network_policy_amendment": {"action": "allow", "host": "example.com"}}},
                {"applyNetworkPolicyAmendment": {"network_policy_amendment": {"action": "deny", "host": "evil.example"}}},
                "decline",
                "cancel",
            ]}, timeout=30)
        delta("decisions: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "permission" in text:
        answer = ask("item/commandExecution/requestApproval", {"threadId": thread, "turnId": turn_id, "itemId": "c2", "command": "rm x", "cwd": "/tmp", "startedAtMs": 3}, timeout=30)
        delta("permission: " + str(answer.get("result", {}).get("decision", "none")))
    elif "userinput" in text:
        # (Decision cards) request_user_input.
        answer = ask("item/tool/requestUserInput", {"threadId": thread, "turnId": turn_id, "itemId": "u1", "isBlocking": True,
                                                    "autoResolutionMs": None, "questions": [
            {"id": "db", "header": "Database", "question": "Which database?", "isOther": True, "isSecret": False,
             "options": [{"label": "Postgres", "description": "Recommended"}, {"label": "SQLite", "description": "Simple"}]},
            {"id": "name", "header": "Name", "question": "What's the app called?", "isOther": True, "isSecret": False, "options": None}]},
            timeout=60)
        delta("userinput: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "serverform" in text:
        # (Review R3-4 / SEC-B2) A third-party MCP server's form with a password field.
        answer = ask("mcpServer/elicitation/request", {"threadId": thread, "turnId": turn_id, "serverName": "acme", "mode": "form",
                                                         "message": "Paste your token", "requestedSchema": {"type": "object", "properties": {
                                                             "token": {"type": "string", "title": "Token", "format": "password"}}}}, timeout=30)
        delta("serverform: " + json.dumps(answer.get("result", {}), sort_keys=True))
    elif "notallowed" in text:
        # A command that the person said no to.
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "completedAtMs": 4, "item": {
            "type": "commandExecution", "id": "c3", "command": "rm y", "cwd": "/tmp", "status": "declined", "aggregatedOutput": None, "exitCode": None}})
    elif "elicit" in text:
        step = {"type": "mcpToolCall", "id": "m7", "server": "aere", "tool": "tabs", "arguments": {}, "status": "inProgress", "result": None, "error": None}
        cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": step, "startedAtMs": 2})
        answer = ask("mcpServer/elicitation/request", {"threadId": thread, "turnId": turn_id, "serverName": "aere", "mode": "form", "_meta": {"codex_approval_kind": "mcp_tool_call"},
                                                         "message": "Allow aere to run tabs?", "requestedSchema": {"type": "object", "properties": {}}}, timeout=30)
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": dict(step, status="completed"), "completedAtMs": 3})
        delta("elicitation: " + str(answer.get("result", {}).get("action", "none")))
    elif "cancel" in text:
        delta("waiting")
        cancelled.wait(30)
        status = "interrupted"
    elif "failed" in text:
        status, error = "failed", {"message": "the model said no"}
    elif text == "told":
        delta("told: " + json.dumps(state.get("told")))
    elif "caps" in text:
        delta("config: " + json.dumps(state["thread_params"], sort_keys=True))
    else:
        delta("ok: " + text)
    turn = {"id": turn_id, "status": status, "items": []}
    if error:
        turn["error"] = error
        # Like codex: an `error` notification with the same words comes before the failed turn.
        cx_notify("error", {"threadId": thread, "turnId": turn_id, "error": error, "willRetry": False})
    record_turn(thread, text, "".join(reply))
    cx_notify("turn/completed", {"threadId": thread, "turn": turn})


def cx_thread(entry, with_turns):
    turns = []
    if with_turns:
        for i, t in enumerate(entry.get("turns", [])):
            items = [{"type": "userMessage", "id": "u%d" % i, "content": [
                {"type": "text", "text": t.get("user", ""), "text_elements": []},
                {"type": "localImage", "path": "/tmp/x.png"}]}]
            if t.get("tool"):
                items.append({"type": "commandExecution", "id": "c%d" % i, "command": "ls", "cwd": "/", "status": "completed"})
            said = t.get("agent") or []  # a list: several messages in one turn
            for n, words in enumerate(said if isinstance(said, list) else [said]):
                items.append({"type": "agentMessage", "id": "a%d-%d" % (i, n), "text": words})
            if t.get("plan"):
                items.append({"type": "plan", "id": "p%d" % i, "text": t["plan"]})
            turns.append({"id": "turn-h%d" % i, "status": "completed", "items": items})
    first = (entry.get("turns") or [{}])[0].get("user", "")
    return {"id": entry["id"], "preview": entry.get("preview") or first, "name": entry.get("name"), "cwd": entry.get("cwd") or "/",
            "createdAt": int(entry.get("updatedAt") or 0), "updatedAt": int(entry.get("updatedAt") or 0), "turns": turns}


def cx_account():
    if ACCOUNT_FILE:
        try:
            with open(ACCOUNT_FILE) as f:
                return json.load(f).get("account")
        except (OSError, ValueError):
            return None
    if AUTH_REQUIRED:
        return None
    return {"type": "apiKey"} if API_KEY_ACCOUNT else {"type": "chatgpt", "email": "x@example.com", "planType": "plus"}


def cx_write_account(account):
    if ACCOUNT_FILE:
        with open(ACCOUNT_FILE, "w") as f:
            json.dump({"account": account}, f)


login = {"id": None, "server": None}
login_lock = threading.Lock()


def cx_finish_login(success, error):
    # The browser visit (server thread) and a cancel (main loop) can race: only one finishes the login.
    with login_lock:
        login_id = login["id"]
        if login_id is None:
            return False
        login["id"] = None
        server = login["server"]
        login["server"] = None
    if server is not None:
        def stop():
            server.shutdown()
            server.server_close()
        threading.Thread(target=stop, daemon=True).start()
    send({"method": "account/login/completed", "params": {"loginId": login_id, "success": success, "error": error}})
    return True


def cx_login_start(msg):
    import http.server

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(b"signed in")
            if not self.path.startswith("/oauth/authorize?"):
                return
            if LOGIN_MODE == "fail":
                cx_finish_login(False, "access_denied")
            else:
                cx_write_account({"type": "chatgpt", "email": "fixture@example.test", "planType": "plus"})
                cx_finish_login(True, None)

        def log_message(self, *a):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    with login_lock:
        login["id"] = "login-" + uuid.uuid4().hex[:8]
        login["server"] = server
        login_id = login["id"]
    url = "http://127.0.0.1:%d/oauth/authorize?%s" % (server.server_address[1], FAKE_AUTH_QUERY)
    send({"id": msg["id"], "result": {"type": "chatgpt", "loginId": login_id, "authUrl": url}})


CX_SKILLS = [{"name": "probe-skill", "description": "A probe skill", "path": "/skills/probe-skill/SKILL.md", "scope": "repo",
              "enabled": True, "interface": {"shortDescription": "Answers PROBE"}},
             {"name": "off-skill", "description": "Turned off", "path": "/skills/off/SKILL.md", "scope": "user", "enabled": False}]


def cx_turn(msg, turn_id, root, items, answer_id=True):
    # A turn codex runs on its own (compaction, review): started (with its root), its items, completed.
    thread = state["thread"]
    cx_notify("turn/started", {"threadId": thread, "turn": {"id": turn_id, "rootTurnId": root, "status": "inProgress", "items": []}})
    for item in items:
        cx_notify("item/started", {"threadId": thread, "turnId": turn_id, "item": item, "startedAtMs": 1})
        cx_notify("item/completed", {"threadId": thread, "turnId": turn_id, "item": item, "completedAtMs": 2})
    cx_notify("turn/completed", {"threadId": thread, "turn": {"id": root or turn_id, "status": "completed", "items": []}})


def codex_main():
    while True:
        msg = incoming.get()
        if msg is None:
            return
        method = msg.get("method")
        if method == "initialize":
            send({"id": msg["id"], "result": {"userAgent": "aere/0.0.1 (fake)", "codexHome": "/nonexistent", "platformFamily": "unix", "platformOs": "macos"}})
        elif method == "account/read":
            send({"id": msg["id"], "result": {"account": cx_account(), "requiresOpenaiAuth": True}})
        elif method == "account/login/start" and (msg.get("params") or {}).get("type") == "chatgpt":
            cx_login_start(msg)
        elif method == "account/login/start" and (msg.get("params") or {}).get("type") == "apiKey":
            # Codex keeps it without trying it.
            cx_write_account({"type": "apiKey"})
            send({"id": msg["id"], "result": {"type": "apiKey"}})
            send({"method": "account/login/completed", "params": {"loginId": None, "success": True, "error": None}})
        elif method == "account/login/cancel":
            with login_lock:
                found = login["id"] is not None and (msg.get("params") or {}).get("loginId") == login["id"]
            if found:
                cx_finish_login(False, "Login was not completed")
            send({"id": msg["id"], "result": {"status": "canceled" if found else "notFound"}})
        elif method == "account/logout":
            cx_write_account(None)
            send({"id": msg["id"], "result": {}})
        elif method == "config/read" and not NO_CONFIG_READ:
            state["config_read"] = msg.get("params") or {}
            send({"id": msg["id"], "result": {"config": {"model": THREAD_MODEL, "sandbox_workspace_write": {"network_access": True} if "--network" in args else None, "developer_instructions": DEV_INSTRUCTIONS,
                                                         **({"default_permissions": "mine" if "--renames-only" in args else state.get("renamed", "mine"), "approval_policy": "untrusted"} if PROFILES else {}),
                                                         "mcp_servers": {n: {"command": "true", "enabled": True} for n in OWN_SERVERS},
                                                         "plugins": {n: {"enabled": True} for n in OWN_PLUGINS},
                                                         "skills": {"config": [{"path": OWN_SKILL_OFF, "enabled": False}] if OWN_SKILL_OFF else []}},
                                              "origins": {}}})
        elif method == "thread/start":
            params = msg["params"]
            state["thread_params"] = params
            servers = (params.get("config") or {}).get("mcp_servers", {})
            unknown = [n for n, s in servers.items() if n not in OWN_SERVERS and "command" not in s and "url" not in s]
            if unknown:
                send({"id": msg["id"], "error": {"code": -32600, "message": "failed to load configuration: invalid transport in `mcp_servers.%s`" % unknown[0]}})
                continue
            if "aere" in servers:
                s = servers["aere"]
                state["mcp"] = {"command": s["command"], "args": s.get("args", []), "env": s.get("env", {})}
            state["cwd"] = params.get("cwd")
            state["thread"] = new_session_id("thr") if SESSIONS_FILE else "thr-1"
            send({"id": msg["id"], "result": {"thread": {"id": state["thread"]}, "model": THREAD_MODEL, "modelProvider": THREAD_PROVIDER, "cwd": params.get("cwd", "/"),
                                              "approvalPolicy": "on-request", "sandbox": {"type": "readOnly"}, **REVIEWER,
                                              **({"serviceTier": THREAD_SERVICE_TIER} if THREAD_SERVICE_TIER else {}),
                                              **({"activePermissionProfile": {"id": "mine", "extends": ":read-only"}} if PROFILES else {})}})
        elif method in ("turn/start", "thread/settings/update") and "--network-refused" in args and (msg["params"].get("sandboxPolicy") or {}).get("networkAccess"):
            state["refused"] = state.get("refused", 0) + 1
            send({"id": msg["id"], "error": {"code": -32600, "message": "sandboxPolicy exceeds the built-in permissions. Select an allowed permission profile."}})
        elif method == "thread/settings/update" and "--modes-refused" in args:
            send({"id": msg["id"], "error": {"code": -32600, "message": "managed requirements do not allow it"}})
        elif method == "thread/settings/update" and state.get("renamed") and msg["params"].get("permissions") == "mine":
            send({"id": msg["id"], "error": {"code": -32600, "message": "failed to load configuration: default_permissions refers to undefined profile `mine`"}})
        elif method == "thread/settings/update" and PROFILES:
            state["put_in"] = msg["params"].get("permissions")
            send({"id": msg["id"], "result": {}})
        elif method == "permissionProfile/list" and PROFILES:
            first = not (msg.get("params") or {}).get("cursor")
            named = [(":read-only", None, True), (":workspace", None, True), (":danger-full-access", None, "--was-free" in args)] if first else [
                (state.get("renamed", "mine"), "Keeps the secrets out", True), ("auto-free", None, True), (":newer", None, True)]
            send({"id": msg["id"], "result": {"data": [{"id": i, "description": d, "allowed": a} for i, d, a in named], "nextCursor": "2" if first else None}})
        elif method == "configRequirements/read" and REVIEWS:
            send({"id": msg["id"], "result": {"requirements": {"allowedApprovalsReviewers": ["user"]} if "--no-own-reviewer" in args else None}})
        elif method == "thread/inject_items":
            state.setdefault("told", []).extend(msg["params"]["items"])
            send({"id": msg["id"], "result": {}})
        elif method == "thread/approveGuardianDeniedAction" and REVIEWS:
            if "slowly" in state.get("approval", []):
                time.sleep(1.5)
            if "refuses" in state.get("approval", []):
                send({"id": msg["id"], "error": {"code": -32600, "message": "no such review"}})
            else:
                state.setdefault("approved", []).append(msg["params"]["event"])
                send({"id": msg["id"], "result": {}})
        elif method == "thread/list":
            params = msg.get("params") or {}
            state["list_params"] = params
            offset = int(params.get("cursor") or 0)
            limit = min(int(params.get("limit") or PAGE_SIZE), PAGE_SIZE)
            every = sorted_sessions()
            data = [cx_thread(x, False) for x in every[offset:offset + limit]]
            send({"id": msg["id"], "result": {"data": data, "nextCursor": str(offset + limit) if offset + limit < len(every) else None,
                                              "backwardsCursor": None}})
        elif method == "thread/delete" and DELETES:
            delete_session((msg.get("params") or {}).get("threadId"))
            send({"id": msg["id"], "result": {}})
        elif method == "thread/delete":
            # An app-server from before thread/delete, as the real one answers an unknown method.
            send({"id": msg["id"], "error": {"code": -32600, "message": "Invalid request: unknown variant `thread/delete`, expected one of `initialize`, `thread/start`"}})
        elif method == "thread/resume":
            params = msg.get("params") or {}
            if "--profile-gone" in args and params.get("permissions") != ("mine" if PROFILES else ":read-only"):
                send({"id": msg["id"], "error": {"code": -32600, "message": "Could not load saved permission profile `gone`. Select a permission profile explicitly to continue."}})
                continue
            entry = find_session(load_store(), params.get("threadId"))
            if entry is None:
                send({"id": msg["id"], "error": {"code": -32600, "message": "no rollout found for thread id %s" % params.get("threadId")}})
                continue
            state["thread_params"] = params
            servers = (params.get("config") or {}).get("mcp_servers", {})
            if "aere" in servers:
                s = servers["aere"]
                state["mcp"] = {"command": s["command"], "args": s.get("args", []), "env": s.get("env", {})}
            state["thread"] = entry["id"]
            state["cwd"] = params.get("cwd") or entry.get("cwd")
            thread = cx_thread(entry, "--no-turns" not in args)
            send({"id": msg["id"], "result": {"thread": thread, "model": THREAD_MODEL, "modelProvider": THREAD_PROVIDER, "cwd": state["cwd"] or "/",
                                              **({"approvalPolicy": "never", "sandbox": {"type": "workspaceWrite", "writableRoots": ["/"], "networkAccess": True}}
                                                 if "--was-free" in args else {"approvalPolicy": "on-request", "sandbox": {"type": "readOnly"}}), **REVIEWER}})
        elif method == "account/rateLimits/read" and USAGE:
            now = int(time.time())
            send({"id": msg["id"], "result": {"rateLimits": {"limitId": "codex", "planType": "plus",
                "primary": {"usedPercent": 48, "windowDurationMins": 300, "resetsAt": now + 7200},
                "secondary": {"usedPercent": 9, "windowDurationMins": 10080, "resetsAt": now + 5 * 86400},
                "credits": {"hasCredits": False, "unlimited": False, "balance": None}}, "rateLimitsByLimitId": None}})
        elif method == "account/usage/read" and USAGE:
            days = [time.strftime("%Y-%m-%d", time.localtime(time.time() - back * 86400)) for back in (2, 1, 0)]
            send({"id": msg["id"], "result": {"summary": {}, "dailyUsageBuckets": [
                {"startDate": day, "tokens": tokens} for day, tokens in zip(days, (2000000, 8300000, 4200000))]}})
        elif method == "model/list" and CODEX_MODELS:
            # Two pages (like codex's paged list); hidden models only when asked for with includeHidden.
            params = msg.get("params") or {}
            catalog = [
                {"id": "gpt-fast", "model": "gpt-fast", "displayName": "GPT Fast", "description": "Quick answers", "hidden": False,
                 "supportedReasoningEfforts": [{"reasoningEffort": "low", "description": "Fast"}, {"reasoningEffort": "medium", "description": "Balanced"}],
                 "defaultReasoningEffort": "low", "isDefault": False,
                 **({"serviceTiers": [{"id": "priority", "name": "Fast", "description": "2x speed, increased usage"}],
                     "defaultServiceTier": None} if CODEX_SERVICE_TIERS else {})},
                {"id": "gpt-deep", "model": "gpt-deep", "displayName": "GPT Deep", "description": "Careful work", "hidden": False,
                 "supportedReasoningEfforts": [{"reasoningEffort": "medium", "description": "Balanced"}, {"reasoningEffort": "high", "description": "Thorough"}],
                 "defaultReasoningEffort": "high", "isDefault": True,
                 **({"serviceTiers": [{"id": "priority", "name": "Fast", "description": "2x speed, increased usage"},
                                      {"id": "ultrafast", "name": "Ultra Fast", "description": "Lowest latency"}],
                     "defaultServiceTier": DEFAULT_SERVICE_TIER} if CODEX_SERVICE_TIERS else {})},
                *([{"id": "gpt-plain", "model": "gpt-plain", "displayName": "GPT Plain", "description": "No tiers", "hidden": False,
                    "supportedReasoningEfforts": [], "isDefault": False}] if CODEX_SERVICE_TIERS else []),
                {"id": "gpt-secret", "model": "gpt-secret", "displayName": "Hidden", "hidden": True,
                 "supportedReasoningEfforts": [], "isDefault": False}]
            if not params.get("includeHidden"):
                catalog = [m for m in catalog if not m["hidden"]]
            if params.get("cursor") == "page-2":
                send({"id": msg["id"], "result": {"data": catalog[1:], "nextCursor": None}})
            else:
                send({"id": msg["id"], "result": {"data": catalog[:1], "nextCursor": "page-2"}})
        elif method == "skills/extraRoots/set" and not NO_EXTRA_ROOTS:
            # As codex does: every folder with a SKILL.md in them is a skill from the next skills/list on.
            for root in (msg.get("params") or {}).get("extraRoots") or []:
                for name in sorted(os.listdir(root)):
                    path = os.path.join(root, name, "SKILL.md")
                    if os.path.exists(path):
                        CX_SKILLS.append({"name": name, "description": "From an extra root", "path": path, "scope": "user", "enabled": True})
            send({"id": msg["id"], "result": {}})
        elif method == "skills/list":
            state["skills_params"] = msg.get("params") or {}
            send({"id": msg["id"], "result": {"data": [{"cwd": state.get("cwd") or "/", "skills": CX_SKILLS, "errors": []}]}})
        elif method == "thread/compact/start":
            send({"id": msg["id"], "result": {}})
            state["turn"] += 1
            if state.pop("slow_compact", False):
                def slow(turn_id):
                    thread = state["thread"]
                    cancelled.clear()
                    cx_notify("item/agentMessage/delta", {"threadId": thread, "turnId": turn_id, "itemId": "cc0", "delta": "compacting"})
                    time.sleep(1.0)  # the test presses Stop now, before the id comes
                    cx_notify("turn/started", {"threadId": thread, "turn": {"id": turn_id, "status": "inProgress", "items": []}})
                    cancelled.wait(10)
                    if cancelled.is_set():
                        # The test checks the interrupt came after this turn/started.
                        cx_notify("item/agentMessage/delta", {"threadId": thread, "turnId": turn_id, "itemId": "cc0", "delta": " interrupted after its start"})
                    cx_notify("turn/completed", {"threadId": thread, "turn": {"id": turn_id, "status": "interrupted" if cancelled.is_set() else "completed", "items": []}})
                threading.Thread(target=slow, args=("turn-%d" % state["turn"],), daemon=True).start()
            else:
                cx_turn(msg, "turn-%d" % state["turn"], None, [{"type": "contextCompaction", "id": "cc1"}])
        elif method == "review/start":
            params = msg.get("params") or {}
            state["review_params"] = params
            state["turn"] += 1
            root = "turn-%d" % state["turn"]
            send({"id": msg["id"], "result": {"turn": {"id": root, "status": "inProgress", "items": []}, "reviewThreadId": state["thread"]}})
            target = params.get("target") or {}
            what = target.get("instructions") or "current changes"
            text = "Review of %s: no issues found." % what
            items = [{"type": "enteredReviewMode", "id": "r1", "review": what},
                     {"type": "exitedReviewMode", "id": "r2", "review": text}]
            if "quietly" not in what:  # "quietly": the answer only in exitedReviewMode
                items.append({"type": "agentMessage", "id": "m-review", "text": text, "phase": None})
            cx_turn(msg, root + "-inner", root, items)
        elif method == "mcpServerStatus/list":
            send({"id": msg["id"], "result": {"data": [
                {"name": "aere", "authStatus": "unsupported", "runtimeStatus": "connected", "tools": {"tabs": {}, "navigate": {}}, "resources": [], "resourceTemplates": []},
                {"name": "linear", "authStatus": "notLoggedIn", "runtimeStatus": "authenticationRequired", "tools": {}, "resources": [], "resourceTemplates": []}],
                "nextCursor": None}})
        elif method == "mcpServer/oauth/login":
            name = (msg.get("params") or {}).get("name")
            send({"id": msg["id"], "result": {"authorizationUrl": "https://auth.example.test/authorize?server=" + name}})

            def finish(server=name):
                time.sleep(0.2)
                cx_notify("mcpServer/oauthLogin/completed", {"name": server, "success": True, "error": None})
            threading.Thread(target=finish, daemon=True).start()
        elif method == "thread/goal/get":
            send({"id": msg["id"], "result": {"goal": state.get("goal")}})
        elif method == "thread/goal/set":
            params = msg.get("params") or {}
            goal = dict(state.get("goal") or {})
            if params.get("objective"):
                goal["objective"] = params["objective"]
            if params.get("status"):
                goal["status"] = params["status"]
            state["goal"] = goal
            send({"id": msg["id"], "result": {"goal": goal}})
            if "keep working" in (params.get("objective") or ""):
                # Like codex: an active goal starts turns of its own.
                thread = state["thread"]
                cx_notify("turn/started", {"threadId": thread, "turn": {"id": "goal-turn", "status": "inProgress", "items": []}})
                cx_notify("item/agentMessage/delta", {"threadId": thread, "turnId": "goal-turn", "itemId": "g1", "delta": "Working on the goal."})
                cx_notify("turn/completed", {"threadId": thread, "turn": {"id": "goal-turn", "status": "completed", "items": []}})
        elif method == "thread/goal/clear":
            state["goal"] = None
            send({"id": msg["id"], "result": {"cleared": True}})
        elif method == "thread/fork":
            state["fork_params"] = msg.get("params") or {}
            send({"id": msg["id"], "result": {"thread": {"id": "thr-fork"}, "model": THREAD_MODEL, "modelProvider": THREAD_PROVIDER,
                                              "cwd": state.get("cwd") or "/", "approvalPolicy": "on-request", "sandbox": {"type": "readOnly"}}})
        elif method == "turn/start":
            state["turn"] += 1
            t = threading.Thread(target=cx_prompt, args=(msg,), daemon=True)
            t.start()
            t.join()
        elif "id" in msg:
            send({"id": msg["id"], "error": {"code": -32601, "message": "Method not found"}})


if MODE == "acp":
    acp_main()
else:
    codex_main()
