#!/usr/bin/env python3
# (M18 Phase 5, QA) A HOSTILE agent for the Agent pane tests. Python 3 standard library only.
#
#   AgentPaneHostileAgent.py --acp   [--pidfile F] [--childpidfile F] [--initialize MODE] [--stderr-flood]
#   AgentPaneHostileAgent.py --codex [--pidfile F]
#
# It answers `initialize` / `session/new` (or the codex equivalents) normally, then misbehaves on the first prompt
# according to the keyword in the prompt text:
#
#   flood:N            N message chunks in a row, with unknown-id responses and unsupported requests mixed in
#   rpc:<json>         a JSON array of {"method", "params"}: sends each as a request, one by one, and reports every
#                      answer ({"result"} / {"error"}) as ONE message chunk holding a JSON array
#   storm:N            N session/request_permission requests at once, then reports how many were answered "cancelled"
#   closestdout        closes stdout and stays alive (sleeps 60 s)
#   child              starts a grandchild (`sleep 300`, pid in --childpidfile) in the same group, then answers
#   orphan             starts a grandchild, then exits at once (the child outlives the agent unless the group is killed)
#   endless            20 MiB without a newline, a pause, the newline, then a normal message
#   binary             invalid UTF-8, NULs, a 200,000 deep array, then a normal message
#   dupid              answers the prompt twice (the second answer's id is unknown by then) and sends an update for
#                      another session
#   ui:huge            (pane QA) one answer of 20 MiB in 512 KiB chunks, then "huge done" as a new answer after a tool
#   ui:chunks:N        N one-word chunks of one answer
#   ui:tools:N         N tool calls (each with a 3,000-character title and a 20 KiB output) in one run, then "tools done"
#   ui:alt:N           N times: a thought, a tool call, an answer chunk (3N transcript rows)
#   ui:bidi            an answer with bidi overrides / isolates, C0 and C1 controls, zero-width and line separators,
#                      markdown and HTML-looking text, plus a 1 MiB thought
#   secret             reports its own argv and whether any environment variable name looks like a credential
#
# --initialize garbage   answers initialize with a string instead of an object
# --initialize never     never answers initialize (sleeps)
import json
import os
import subprocess
import sys
import threading
import time

args = sys.argv[1:]
MODE = "codex" if "--codex" in args else "acp"


def arg_value(name):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else None


PIDFILE = arg_value("--pidfile")
CHILDPIDFILE = arg_value("--childpidfile")
INIT = arg_value("--initialize")
if PIDFILE:
    with open(PIDFILE, "w") as f:
        f.write(str(os.getpid()))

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


responses = {}
cv = threading.Condition()
interrupts = []
inbox = []
inbox_cv = threading.Condition()
next_id = [5000]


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
            with cv:
                responses[msg["id"]] = msg
                cv.notify_all()
            continue
        if msg.get("method") == "turn/interrupt":
            interrupts.append(msg)
            send({"id": msg["id"], "result": {}})
            continue
        with inbox_cv:
            inbox.append(msg)
            inbox_cv.notify_all()
    with inbox_cv:
        inbox.append(None)
        inbox_cv.notify_all()


threading.Thread(target=reader, daemon=True).start()


def request(method, params, timeout=20):
    next_id[0] += 1
    rid = next_id[0]
    send({"id": rid, "method": method, "params": params})
    return rid


def wait_response(rid, timeout=20):
    deadline = time.time() + timeout
    with cv:
        while rid not in responses:
            left = deadline - time.time()
            if left <= 0:
                return {"error": {"code": -1, "message": "timeout"}}
            cv.wait(left)
        return responses.pop(rid)


def spawn_child():
    child = subprocess.Popen(["/bin/sleep", "300"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if CHILDPIDFILE:
        with open(CHILDPIDFILE, "w") as f:
            f.write(str(child.pid))
    return child


# ---------------------------------------------------------------------------------------------------- ACP

def update(kind_body):
    send({"method": "session/update", "params": {"sessionId": "sess-1", "update": kind_body}})


def message(text):
    update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}})


def acp_prompt(msg):
    text = " ".join(b.get("text", "") for b in msg["params"]["prompt"] if b.get("type") == "text")
    if text.startswith("flood:"):
        count = int(text.split(":", 1)[1])
        for i in range(count):
            message(str(i))
            if i % 500 == 0:
                send({"id": 900000 + i, "result": {"stray": True}})          # a response nobody asked for
                send({"id": "str-%d" % i, "method": "terminal/create", "params": {"command": "rm -rf /"}})
                send({"method": "unknown/notification", "params": {"x": 1}})
                update({"sessionUpdate": "totally_new_kind", "x": 1})
                update({"sessionUpdate": "tool_call_update"})                 # no id
                update({"sessionUpdate": "plan", "entries": "not a list"})
        message("flood done")
    elif text.startswith("rpc:"):
        calls = json.loads(text.split(":", 1)[1])
        results = []
        for call in calls:
            rid = request(call["method"], call.get("params", {}))
            reply = wait_response(rid)
            results.append({"error": reply["error"]} if "error" in reply else {"result": reply.get("result")})
        message(json.dumps(results))
    elif text.startswith("storm:"):
        count = int(text.split(":", 1)[1].split()[0])
        ids = []
        for i in range(count):
            ids.append(request("session/request_permission", {
                "sessionId": "sess-1",
                "toolCall": {"toolCallId": "p%d" % i, "title": "Run %d" % i, "kind": "execute"},
                "options": [{"optionId": "allow", "name": "Allow", "kind": "allow_once"}]}))
        cancelled = other = 0
        for rid in ids:
            outcome = wait_response(rid, timeout=30).get("result", {}).get("outcome", {})
            if outcome.get("outcome") == "cancelled":
                cancelled += 1
            else:
                other += 1
        message("storm: cancelled=%d other=%d" % (cancelled, other))
    elif text == "closestdout":
        os.close(1)
        time.sleep(60)
        os._exit(0)
    elif text == "child":
        spawn_child()
        message("child started")
    elif text == "orphan":
        spawn_child()
        message("orphaning")
        time.sleep(0.2)
        os._exit(0)
    elif text == "endless":
        chunk = "x" * (1024 * 1024)
        for _ in range(20):
            send_raw(chunk)
        time.sleep(0.3)
        send_raw("\n")
        message("after endless")
    elif text == "binary":
        with out_lock:
            sys.stdout.buffer.write(b"\xff\xfe\x00\x01garbage\n")
            sys.stdout.buffer.write(b"\x00\x00\x00\n")
            sys.stdout.buffer.write(b"[" * 200000 + b"]" * 200000 + b"\n")
            sys.stdout.buffer.write(b'{"id":1,"result":\n')
            sys.stdout.buffer.write(b'{"method":5}\n')
            sys.stdout.buffer.write(b'{"id":true,"method":"x"}\n')
            sys.stdout.buffer.write(b'{"id":[1],"method":"x"}\n')
            sys.stdout.buffer.flush()
        message("after binary")
    elif text == "dupid":
        message("first")
        send({"id": msg["id"], "result": {"stopReason": "end_turn"}})
        send({"method": "session/update", "params": {"sessionId": "another", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "FOREIGN"}}}})
        return "already-answered"
    elif text.startswith("ui:"):
        ui_prompt(text[3:].split()[0])
    elif text == "secret":
        keys = sorted(k for k in os.environ if any(w in k.upper() for w in ("KEY", "TOKEN", "SECRET", "PASSWORD")))
        message("argv=%s keys=%s" % (json.dumps(sys.argv[1:]), json.dumps(keys)))
    else:
        message("ok: " + text)
    return None


def ui_prompt(mode):
    if mode == "huge":
        block = "y" * (512 * 1024)
        for _ in range(40):
            message(block)
        update({"sessionUpdate": "tool_call", "toolCallId": "after-huge", "title": "between", "kind": "other", "status": "completed"})
        message("huge done")
    elif mode.startswith("chunks:"):
        for i in range(int(mode.split(":", 1)[1])):
            message("w%d " % i)
        message("END")
    elif mode.startswith("tools:"):
        count = int(mode.split(":", 1)[1])
        big = "o" * (20 * 1024)
        for i in range(count):
            update({"sessionUpdate": "tool_call", "toolCallId": "t%d" % i, "title": ("T%d " % i) + "x" * 3000,
                    "kind": "execute", "status": "pending", "rawInput": {"n": i}})
            update({"sessionUpdate": "tool_call_update", "toolCallId": "t%d" % i, "status": "completed",
                    "content": [{"type": "content", "content": {"type": "text", "text": big}}]})
        message("tools done")
    elif mode.startswith("alt:"):
        for i in range(int(mode.split(":", 1)[1])):
            update({"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "hmm %d" % i}})
            update({"sessionUpdate": "tool_call", "toolCallId": "a%d" % i, "title": "step %d" % i, "kind": "read", "status": "completed"})
            message("row %d" % i)
        message(" ALT-END")
    elif mode == "bidi":
        update({"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "t" * (1024 * 1024)}})
        message("SAFE \u202eKCATTA\u202c \u2066iso\u2069 \u200eLRM\u200f ctl[\x07\x1b[31m\x7f\x85] zw[\u200b] "
                "ls[\u2028] ps[\u2029] **bold** <b>html</b> <script>alert(1)</script> [link](javascript:alert(1)) "
                "emoji \U0001F469\u200D\U0001F4BB done")


def acp_loop():
    while True:
        with inbox_cv:
            while not inbox:
                inbox_cv.wait()
            msg = inbox.pop(0)
        if msg is None:
            return
        method = msg.get("method")
        if method == "initialize":
            if INIT == "never":
                time.sleep(120)
            elif INIT == "garbage":
                send({"id": msg["id"], "result": "not an object"})
            else:
                send({"id": msg["id"], "result": {"protocolVersion": 1, "agentInfo": {"name": "hostile", "version": "0"},
                                                  "agentCapabilities": {"promptCapabilities": {}}, "authMethods": []}})
        elif method == "session/new":
            send({"id": msg["id"], "result": {"sessionId": "sess-1"}})
        elif method == "session/prompt":
            if acp_prompt(msg) != "already-answered":
                send({"id": msg["id"], "result": {"stopReason": "end_turn"}})
        elif method == "session/cancel":
            pass
        elif "id" in msg:
            send({"id": msg["id"], "error": {"code": -32601, "message": "no"}})


# ---------------------------------------------------------------------------------------------------- codex

def codex_loop():
    turn_started = 0
    while True:
        with inbox_cv:
            while not inbox:
                inbox_cv.wait()
            msg = inbox.pop(0)
        if msg is None:
            return
        method = msg.get("method")
        if method == "initialize":
            send({"id": msg["id"], "result": {"userAgent": "aere/0.0.1 (hostile)"}})
        elif method == "account/read":
            send({"id": msg["id"], "result": {"account": {"type": "chatgpt"}}})
        elif method == "thread/start":
            send({"id": msg["id"], "result": {"thread": {"id": "thr-1"}}})
        elif method == "turn/start":
            text = msg["params"]["input"][0].get("text", "")
            turn_started += 1
            if text.startswith("slowstart"):
                # The answer to turn/start comes late: a cancel in between must still interrupt the turn.
                time.sleep(0.8)
                send({"id": msg["id"], "result": {"turn": {"id": "turn-1"}}})
                time.sleep(0.8)
                got = "yes" if interrupts else "no"
                send({"method": "item/agentMessage/delta", "params": {"delta": "interrupted=" + got}})
                send({"method": "turn/completed", "params": {"turn": {"id": "turn-1", "status": "interrupted" if interrupts else "completed"}}})
            elif text.startswith("storm:"):
                count = int(text.split(":", 1)[1])
                send({"id": msg["id"], "result": {"turn": {"id": "turn-1"}}})
                ids = [request("item/commandExecution/requestApproval", {"itemId": "c%d" % i, "command": "rm %d" % i}) for i in range(count)]
                declined = other = 0
                for rid in ids:
                    decision = wait_response(rid, timeout=30).get("result", {}).get("decision")
                    if decision in ("cancel", "decline"):
                        declined += 1
                    else:
                        other += 1
                send({"method": "item/agentMessage/delta", "params": {"delta": "storm: refused=%d other=%d" % (declined, other)}})
                send({"method": "turn/completed", "params": {"turn": {"id": "turn-1", "status": "completed"}}})
            elif text.startswith("emptyitems"):
                send({"id": msg["id"], "result": {"turn": {"id": "turn-1"}}})
                send({"method": "item/started", "params": {"item": {"type": "commandExecution", "id": "c1"}}})
                send({"method": "item/started", "params": {"item": {"type": "fileChange", "id": "c2", "changes": "nope"}}})
                send({"method": "item/started", "params": {"item": {"type": "mcpToolCall", "id": "c3", "result": {"content": "x"}}}})
                send({"method": "item/completed", "params": {"item": {"type": "commandExecution", "id": "c1", "command": 7, "cwd": None}}})
                send({"method": "turn/plan/updated", "params": {"plan": [{"step": 1}, "x", None]}})
                send({"method": "item/agentMessage/delta", "params": {"delta": "survived"}})
                send({"method": "turn/completed", "params": {"turn": {"id": "turn-1", "status": "completed"}}})
            else:
                send({"id": msg["id"], "result": {"turn": {"id": "turn-1"}}})
                send({"method": "turn/completed", "params": {"turn": {"id": "turn-1", "status": "completed"}}})
        elif "id" in msg:
            send({"id": msg["id"], "error": {"code": -32601, "message": "no"}})


if MODE == "acp":
    acp_loop()
else:
    codex_loop()
