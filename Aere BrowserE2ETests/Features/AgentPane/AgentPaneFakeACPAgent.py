#!/usr/bin/env python3
# (M18 Phase 5) A fake coding agent for the Agent pane tests. Python 3 standard library only.
#
#   AgentPaneFakeACPAgent.py --acp   [--pidfile F] [--childpidfile F] [--no-embedded] [--auth-required] [--silent-exit CODE] [--stderr-line TEXT]
#   AgentPaneFakeACPAgent.py --codex [--pidfile F] [--childpidfile F] [--auth-required]
#
# --acp speaks the Agent Client Protocol (JSON-RPC 2.0 lines); --codex speaks enough of `codex app-server` for
# CodexAppServerClient. Behaviour comes from keywords in the prompt text (first matching keyword wins):
#
#   stream  three message chunks          think   thought chunks then a message     tool    a tool call + updates
#   plan    a plan                        permission  request_permission, reports the outcome in a message
#   cancel  waits for cancel, then ends   fsread:<path> / fswrite:<path>  ask the client for a file, report the answer
#   mcp:tabs | mcp:navigate <url>  spawns the MCP server it was given, calls the tool, reports the result text
#   echo    reports every prompt block    caps  reports the client's capabilities / thread config
#   bigline writes a 9 MiB line, then a message   malformed  writes a non-JSON line, then a message
#   exit    exits with status 3 mid-turn  anything else: "ok: <text>"
import json
import os
import subprocess
import sys
import threading
import queue
import time

args = sys.argv[1:]
MODE = "codex" if "--codex" in args else "acp"


def arg_value(name):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else None


PIDFILE = arg_value("--pidfile")
CHILDPIDFILE = arg_value("--childpidfile")
EMBEDDED = "--no-embedded" not in args
AUTH_REQUIRED = "--auth-required" in args
SILENT_EXIT = arg_value("--silent-exit")
STDERR_LINE = arg_value("--stderr-line")

if PIDFILE:
    with open(PIDFILE, "w") as f:
        f.write(str(os.getpid()))
if STDERR_LINE:
    sys.stderr.write(STDERR_LINE + "\n")
    sys.stderr.flush()
if SILENT_EXIT is not None:
    sys.exit(int(SILENT_EXIT))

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
state = {"session": "sess-1", "mcp": None, "caps": None, "config": None, "turn": 0, "thread_params": None}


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
    arguments = {"url": parts[1].strip()} if len(parts) > 1 else {}
    return tool, arguments


# ---------------------------------------------------------------------------------------------------- ACP

def acp_update(update):
    send({"method": "session/update", "params": {"sessionId": state["session"], "update": update}})


def acp_message(text):
    acp_update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}})


def acp_prompt(msg):
    blocks = msg["params"]["prompt"]
    text = " ".join(b.get("text", "") for b in blocks if b.get("type") == "text")
    stop = "end_turn"
    cancelled.clear()
    if "mcp:" in text:
        spec = state["mcp"]
        if not spec:
            acp_message("mcp: no server given")
        else:
            tool, arguments = mcp_request(text)
            acp_message("mcp result: " + run_mcp(spec, tool, arguments))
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
    elif "plan" in text:
        acp_update({"sessionUpdate": "plan", "entries": [
            {"content": "Look at the page", "priority": "high", "status": "completed"},
            {"content": "Click the button", "priority": "medium", "status": "in_progress"},
            {"content": "Report", "priority": "low", "status": "pending"}]})
        acp_message("planned")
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
    send({"id": msg["id"], "result": {"stopReason": stop}})


def acp_main():
    while True:
        msg = incoming.get()
        if msg is None:
            return
        method = msg.get("method")
        if method == "initialize":
            state["caps"] = msg["params"].get("clientCapabilities")
            result = {"protocolVersion": 1,
                      "agentCapabilities": {"promptCapabilities": {"image": False, "audio": False, "embeddedContext": EMBEDDED}},
                      "agentInfo": {"name": "fake-acp", "title": "Fake ACP Agent", "version": "0.1"},
                      "authMethods": [{"id": "agent", "name": "Log in"}] if AUTH_REQUIRED else []}
            send({"id": msg["id"], "result": result})
        elif method == "session/new":
            if AUTH_REQUIRED:
                send({"id": msg["id"], "error": {"code": -32000, "message": "Authentication required"}})
                continue
            servers = msg["params"].get("mcpServers", [])
            if servers:
                s = servers[0]
                state["mcp"] = {"command": s["command"], "args": s.get("args", []),
                                "env": {e["name"]: e["value"] for e in s.get("env", [])}}
            state["cwd"] = msg["params"].get("cwd")
            send({"id": msg["id"], "result": {"sessionId": state["session"]}})
        elif method == "session/set_model":
            send({"id": msg["id"], "error": {"code": -32601, "message": "Method not found"}})
        elif method == "session/prompt":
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
    cancelled.clear()
    send({"id": msg["id"], "result": {"turn": {"id": turn_id, "status": "inProgress", "items": []}}})
    cx_notify("turn/started", {"threadId": thread, "turn": {"id": turn_id, "status": "inProgress", "items": []}})
    status, error = "completed", None

    def delta(t):
        cx_notify("item/agentMessage/delta", {"threadId": thread, "turnId": turn_id, "itemId": "m1", "delta": t})

    if "mcp:" in text:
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
    elif "plan" in text:
        cx_notify("turn/plan/updated", {"threadId": thread, "turnId": turn_id, "plan": [
            {"step": "Look", "status": "completed"}, {"step": "Click", "status": "inProgress"}, {"step": "Report", "status": "pending"}]})
        delta("planned")
    elif "permission" in text:
        reply = ask("item/commandExecution/requestApproval", {"threadId": thread, "turnId": turn_id, "itemId": "c2", "command": "rm x", "cwd": "/tmp", "startedAtMs": 3}, timeout=30)
        delta("permission: " + str(reply.get("result", {}).get("decision", "none")))
    elif "elicit" in text:
        reply = ask("mcpServer/elicitation/request", {"threadId": thread, "turnId": turn_id, "serverName": "aere", "mode": "form",
                                                        "message": "Allow aere to run tabs?", "requestedSchema": {"type": "object", "properties": {}}}, timeout=30)
        delta("elicitation: " + str(reply.get("result", {}).get("action", "none")))
    elif "cancel" in text:
        delta("waiting")
        cancelled.wait(30)
        status = "interrupted"
    elif "failed" in text:
        status, error = "failed", {"message": "the model said no"}
    elif "caps" in text:
        delta("config: " + json.dumps(state["thread_params"], sort_keys=True))
    else:
        delta("ok: " + text)
    turn = {"id": turn_id, "status": status, "items": []}
    if error:
        turn["error"] = error
    cx_notify("turn/completed", {"threadId": thread, "turn": turn})


def codex_main():
    while True:
        msg = incoming.get()
        if msg is None:
            return
        method = msg.get("method")
        if method == "initialize":
            send({"id": msg["id"], "result": {"userAgent": "aere/0.0.1 (fake)", "codexHome": "/nonexistent", "platformFamily": "unix", "platformOs": "macos"}})
        elif method == "account/read":
            send({"id": msg["id"], "result": {"account": None if AUTH_REQUIRED else {"type": "chatgpt", "email": "x@example.com", "planType": "plus"},
                                              "requiresOpenaiAuth": True}})
        elif method == "thread/start":
            params = msg["params"]
            state["thread_params"] = params
            servers = (params.get("config") or {}).get("mcp_servers", {})
            if "aere" in servers:
                s = servers["aere"]
                state["mcp"] = {"command": s["command"], "args": s.get("args", []), "env": s.get("env", {})}
            state["thread"] = "thr-1"
            send({"id": msg["id"], "result": {"thread": {"id": "thr-1"}, "model": "fake", "cwd": params.get("cwd", "/")}})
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
