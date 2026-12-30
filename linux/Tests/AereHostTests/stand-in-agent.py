#!/usr/bin/env python3
"""A stand-in for an agent (Agent Client Protocol over stdio), so that the tests need no sign-in and no network.

What it does depends on the last line of the message:
  say <words>          answers with them, in pieces
  ask <title>          asks for permission, then says what came of it
  plan <count>         asks to approve a plan with so many steps, then says what came of it
  tool <name> <json>   calls one of the tools it was given over MCP, and says the answer
  tools <json>         calls several in one turn ([[name, arguments], ...]), and says the last answer
  mode <id>            goes into that mode by itself; without an id: says which one it is in
  run <command>        runs it in its folder, and says what it printed
  helper <words>       answers with them, while a helper of its own writes, thinks and takes a step (as OpenCode 2.6.7 sends it)
  helped <words>       the same after a step of its own; the helper's step fails
  later <words>        says "sent", ends its turn, and then says the words in pieces, and "And more." in a message of its own
  wait                 works until it is stopped
  die                  ends in the middle of its turn
Anything else: says the whole message back.
"""
import json, os, subprocess, sys, threading, time

lock = threading.Lock()
answers, sessions, stopped = {}, {}, threading.Event()
mode = {"now": "default"}
store = os.environ.get("STAND_IN_STORE", "")


def send(message):
    with lock:
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
        sys.stdout.flush()


def update(session, change):
    send({"method": "session/update", "params": {"sessionId": session, "update": change}})


def say(session, text):
    half = max(1, len(text) // 2)
    for piece in (text[:half], text[half:]):
        if piece:
            update(session, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": piece}})


class Tools:
    def __init__(self, server):
        environment = dict(os.environ, **{pair["name"]: pair["value"] for pair in server["env"]})
        self.process = subprocess.Popen([server["command"], *server["args"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=environment)
        self.count = 0
        self.about = self.ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "stand-in", "version": "1"}})

    def ask(self, method, params):
        self.count += 1
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.count, "method": method, "params": params}) + "\n")
        self.process.stdin.flush()
        return json.loads(self.process.stdout.readline())["result"]


def prompt(id, params):
    session = params["sessionId"]
    text = "\n".join(block.get("text", "") for block in params["prompt"])
    word, _, rest = text.strip().splitlines()[-1].partition(" ")
    stopped.clear()
    reason = "end_turn"
    if word == "say":
        say(session, rest)
    elif word == "later":
        say(session, "sent")
        def later():
            time.sleep(0.5)
            for piece in rest.split(" ") + ["And", "more."]:
                update(session, {"sessionUpdate": "agent_message_chunk", "messageId": "m2" if piece in ("And", "more.") else "m1", "content": {"type": "text", "text": piece + " "}})
        threading.Thread(target=later, daemon=True).start()
    elif word in ("helper", "helped"):
        if word == "helped":
            update(session, {"sessionUpdate": "tool_call", "toolCallId": f"own-{id}", "title": "Look", "kind": "read", "status": "completed"})
        mark = {"_meta": {"opencode/child-session": {"id": "child", "parentID": session, "depth": 1, "title": "Prices"}}}
        half = len(rest) // 2
        update(session, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": rest[:half]}})
        for kind in ("agent_message_chunk", "agent_thought_chunk"):
            update(session, {"sessionUpdate": kind, "content": {"type": "text", "text": "A helper's words."}, **mark})
        for status in ("in_progress", "completed" if word == "helper" else "failed"):
            update(session, {"sessionUpdate": "tool_call" if status == "in_progress" else "tool_call_update", "toolCallId": f"child-{id}",
                             "title": "Prices: Search", "kind": "search", "status": status, **mark})
        update(session, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": rest[half:]}})
    elif word == "mode":
        if rest:
            mode["now"] = rest
            update(session, {"sessionUpdate": "current_mode_update", "currentModeId": rest})
        say(session, mode["now"])
    elif word in ("ask", "plan"):
        call = {"toolCallId": f"call-{id}", "title": rest, "kind": "execute", "status": "pending", "rawInput": {"command": rest}}
        if word == "plan":
            plan = "# Add a page\n\n" + "".join(f"{step + 1}. One more step of it\n" for step in range(int(rest))) + "\nThe end."
            call.update(title="Approve Plan", kind="switch_mode", rawInput={"plan": plan, "planFilePath": "/tmp/plan.md"})
        update(session, {"sessionUpdate": "tool_call", **call})
        done = threading.Event()
        answers[f"ask-{id}"] = [done, None]
        send({"id": f"ask-{id}", "method": "session/request_permission", "params": {"sessionId": session, "toolCall": call, "options": [
            {"optionId": "yes", "name": "Allow", "kind": "allow_once"}, {"optionId": "no", "name": "Reject", "kind": "reject_once"}]}})
        done.wait()
        outcome = answers.pop(f"ask-{id}")[1]["outcome"]
        update(session, {"sessionUpdate": "tool_call_update", "toolCallId": call["toolCallId"], "status": "completed" if outcome.get("optionId") == "yes" else "failed"})
        if outcome["outcome"] == "cancelled":
            reason = "cancelled"
        else:
            say(session, "allowed" if outcome["optionId"] == "yes" else "refused")
    elif word == "tool":
        name, _, arguments = rest.partition(" ")
        tools = sessions[session]["tools"]
        if name == "names":
            say(session, " ".join(tool["name"] for tool in tools.ask("tools/list", {})["tools"]))
        elif name == "role":
            say(session, tools.about["instructions"])
        else:
            say(session, tools.ask("tools/call", {"name": name, "arguments": json.loads(arguments or "{}")})["content"][0]["text"])
    elif word == "tools":
        for name, arguments in json.loads(rest):
            answer = sessions[session]["tools"].ask("tools/call", {"name": name, "arguments": arguments})
        say(session, answer["content"][0]["text"])
    elif word == "run":
        call = {"toolCallId": f"call-{id}", "title": rest, "kind": "execute", "status": "in_progress"}
        update(session, {"sessionUpdate": "tool_call", **call})
        out = subprocess.run(rest, shell=True, cwd=sessions[session]["cwd"], capture_output=True, text=True, stdin=subprocess.DEVNULL)
        update(session, {"sessionUpdate": "tool_call_update", "toolCallId": call["toolCallId"], "status": "completed"})
        say(session, (out.stdout + out.stderr).strip() or "nothing")
    elif word == "wait":
        update(session, {"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "thinking"}})
        update(session, {"sessionUpdate": "plan", "entries": [{"content": "Look", "priority": "high", "status": "completed"}, {"content": "Wait", "priority": "high", "status": "in_progress"}]})
        stopped.wait()
        reason = "cancelled"
    elif word == "steps":
        for step, status in enumerate(("completed", "in_progress", "in_progress")):
            if step:
                # (The tool's answer comes another way than the step before it.)
                time.sleep(0.5)
                task = {"agent": "opencode", "title": f"Thread {step}", "pass_on": "none", "task": "wait"}
                sessions[session]["tools"].ask("tools/call", {"name": "start_thread", "arguments": task})
            update(session, {"sessionUpdate": "tool_call", "toolCallId": f"call-{id}-{step}", "title": "Look", "kind": "execute", "status": status})
        stopped.wait()
        # (Claude Code, OpenCode and Antigravity say so for what Stop ended; Codex doesn't.)
        update(session, {"sessionUpdate": "tool_call_update", "toolCallId": f"call-{id}-2", "status": "failed"})
        reason = "cancelled"
    elif word == "die":
        say(session, "going")
        os._exit(7)
    else:
        say(session, text)
    send({"id": id, "result": {"stopReason": reason}})


for line in sys.stdin:
    message = json.loads(line)
    method, id, params = message.get("method"), message.get("id"), message.get("params", {})
    if method is None:
        waiting = answers.get(id)
        if waiting:
            waiting[1] = message.get("result", {"outcome": {"outcome": "cancelled"}})
            waiting[0].set()
    elif method == "initialize":
        send({"id": id, "result": {"protocolVersion": 1, "agentInfo": {"name": "stand-in", "version": "1"}, "agentCapabilities": {"loadSession": bool(store)}}})
    elif method in ("session/new", "session/load"):
        session = params.get("sessionId") or f"s{os.getpid()}"
        servers = params.get("mcpServers", [])
        sessions[session] = {"cwd": params["cwd"], "tools": Tools(servers[0]) if servers else None}
        modes = {"currentModeId": mode["now"], "availableModes": [{"id": "default", "name": "Ask"}, {"id": "auto", "name": "Auto"}, {"id": "plan", "name": "Plan"}]}
        if method == "session/load":
            update(session, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "REPLAYED"}})
        send({"id": id, "result": {"modes": modes, **({} if method == "session/load" else {"sessionId": session})}})
    elif method == "session/prompt":
        threading.Thread(target=prompt, args=(id, params), daemon=True).start()
    elif method == "session/set_mode":
        time.sleep(0.2)
        if os.environ.get("STAND_IN_STUCK"):
            send({"id": id, "error": {"code": -32603, "message": "no"}})
            continue
        mode["now"] = params["modeId"]
        send({"id": id, "result": {}})
    elif method == "session/cancel":
        stopped.set()
    elif id is not None:
        send({"id": id, "result": {}})
