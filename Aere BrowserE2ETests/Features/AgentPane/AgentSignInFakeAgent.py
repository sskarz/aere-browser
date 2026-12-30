#!/usr/bin/env python3
# (2026-12-16, agent sign-in without Terminal) A fake agent for the sign-in sheet tests. Python 3 standard library only.
#
#   AgentSignInFakeAgent.py --acp --state DIR [--deny] [--no-status] [--methods agent,key,terminal,meta,env]
#       An ACP agent that only knows how to sign in. `initialize` lists the methods asked for (default: all five):
#         agent     "Continue with Fake" (no type): `authenticate` signs in (writes DIR/signed-in) and answers {}; with
#                   --deny it answers an error "Fake said no" instead.
#         key       "fake-api-key" (an API-key method the sheet leaves out).
#         terminal  type "terminal", args ["--login"]: this script again, as the login program below.
#         meta      the older _meta["terminal-auth"] {command: /usr/bin/python3, args: [this script, --login, --state DIR]}.
#         env       type "env_var" (skipped by Aere).
#       agentCapabilities.auth = {logout: {}, status: {}} (status left out with --no-status). `auth/status` answers
#       authenticated (label "Fake Pro", email you@example.test) once DIR/signed-in exists; `logout` removes it. Every
#       request Aere sends is appended to DIR/requests.log (method names only).
#
#   AgentSignInFakeAgent.py ... --login [--state DIR]
#       The login program: prints the sign-in address and a one-time code like the real ones do, then waits for a pasted
#       code on stdin. "good-code" signs in (DIR/signed-in) and exits 0; anything else prints "That code didn't work."
#       on stderr and exits 1. Its pid goes to DIR/login.pid.
#
#   AgentSignInFakeAgent.py --acp --state DIR --methods claude --page URL      (signing in from the phone)
#       As Claude Code's adapter: "claude-ai-login" runs this script again with `--cli auth login --claudeai`, which prints
#       URL. "good-code" signs in as you@example.test, "other-code" as other@example.test. `--cli auth status` prints what
#       Claude Code's does (DIR/ends has the date, when there is one; nothing at all with DIR/mute).
#
#   AgentSignInFakeAgent.py --codex --state DIR --page URL
#       `codex app-server`, as far as an account needs it. A sign-in with a one-time code is done as soon as DIR/typed is
#       there; its words are the account's address.
#
#   AgentSignInFakeAgent.py --opencode serve --hostname 127.0.0.1 --port 0     (OPENCODE_SERVER_PASSWORD required)
#       OpenCode's local server, as far as the sheet uses it: prints "server listening on http://127.0.0.1:PORT" and
#       answers /api/integration (Basic auth "opencode:<password>", else 401). Providers: "fake-plan" (a "legacy" OAuth
#       method, then "Sign in with Fake" with a form answered by its first option and default; automatic: the attempt
#       completes on its 2nd status poll, as if the browser finished),
#       "code-plan" (OAuth in code mode: complete {code: "good-code"} finishes it), "needs-account" (an OAuth method
#       whose form has a required field with no default: left out), "keys-only" (key method only: left out), and
#       "already" (signed in as "me"), and with $OPENCODE_FAKE_OWN "opencode", OpenCode's own, and "opencode-go" (keys only). Like the real one, the list is
#       empty the first time and one short the second, and a required field counts only when its "when" holds. A finished
#       sign-in is an account, `DELETE /api/credential/ID` forgets one (204, also for one it doesn't know), and both last:
#       HOME/accounts.json, {integration: [connection]}. Requests go to $OPENCODE_FAKE_LOG when set. Reading
#       /api/credential answers 500 and is logged: the tests check it is never done. /api/experimental/usage/limits
#       answers what is in HOME/limits.json while "opencode" has an account, else null. "code-plan"'s page is
#       $OPENCODE_FAKE_PAGE when set.
import base64
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ARGS = sys.argv[1:]


def arg(name, default=None):
    if name in ARGS:
        i = ARGS.index(name)
        if i + 1 < len(ARGS):
            return ARGS[i + 1]
    return default


STATE = arg("--state", os.environ.get("HOME", "/tmp"))


def note(line):
    try:
        with open(os.path.join(STATE, "requests.log"), "a") as f:
            f.write(line + "\n")
    except OSError:
        pass


def marker():
    return os.path.join(STATE, "signed-in")


# MARK: login program

def login():
    with open(os.path.join(STATE, "login.pid"), "w") as f:
        f.write(str(os.getpid()))
    print("Opening browser to sign in…", flush=True)
    print("If the browser didn't open, visit: %s." % arg("--page", "https://fake.example.test/oauth/authorize?client_id=fake&state=xyz"), flush=True)
    print("Enter code ABCD-1234 on that page.", flush=True)
    print("Paste code here if prompted > ", flush=True)
    line = sys.stdin.readline().strip()
    while line == "half":
        # As Claude Code does: says so and keeps waiting.
        print("That doesn't look like the full code.", file=sys.stderr, flush=True)
        line = sys.stdin.readline().strip()
    if line in ("good-code", "other-code"):
        with open(marker(), "w") as f:
            f.write("you@example.test" if line == "good-code" else "other@example.test")
        print("Login successful.", flush=True)
        sys.exit(0)
    print("That code didn't work.", file=sys.stderr, flush=True)
    sys.exit(1)


def status():
    if os.path.exists(os.path.join(STATE, "mute")):
        sys.exit(1)
    out = {"loggedIn": False}
    if os.path.exists(marker()):
        with open(marker()) as f:
            out = {"loggedIn": True, "email": f.read(), "loginExpiresAt": None}
        ends = os.path.join(STATE, "ends")
        if os.path.exists(ends):
            with open(ends) as f:
                out["loginExpiresAt"] = f.read().strip()
    print(json.dumps(out, indent=2), flush=True)
    sys.exit(0 if out["loggedIn"] else 1)


# MARK: ACP

def send(obj):
    obj["jsonrpc"] = "2.0"
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def methods():
    wanted = (arg("--methods") or "agent,key,terminal,meta,env").split(",")
    me = os.path.abspath(__file__)
    table = {
        "agent": {"id": "fake-oauth", "name": "Continue with Fake", "description": "Sign in with your Fake account"},
        "key": {"id": "fake-api-key", "name": "Use a Fake API key", "description": "Needs FAKE_API_KEY"},
        "terminal": {"id": "terminal-login", "name": "Sign in from a terminal", "description": "Paste a code (no browser needed)",
                     "type": "terminal", "args": ["--login"]},
        "meta": {"id": "meta-login", "name": "Fake Account", "description": "Use your Fake account (Pro plan)",
                 "_meta": {"terminal-auth": {"command": "/usr/bin/python3", "args": [me, "--login", "--state", STATE], "label": "Fake login"}}},
        "claude": {"id": "claude-ai-login", "name": "Claude subscription", "type": "terminal", "args": ["--cli", "auth", "login", "--claudeai"]},
        "env": {"id": "fake-env", "name": "From the environment", "type": "env_var", "varName": "FAKE_TOKEN"},
    }
    return [table[w] for w in wanted if w in table]


def acp():
    auth = {"logout": {}}
    if "--no-status" not in ARGS:
        auth["status"] = {}
    for raw in sys.stdin:
        try:
            msg = json.loads(raw)
        except ValueError:
            continue
        method = msg.get("method")
        mid = msg.get("id")
        if method is None:
            continue
        note(method)
        if method == "initialize":
            caps = (msg.get("params") or {}).get("clientCapabilities") or {}
            with open(os.path.join(STATE, "client-capabilities.json"), "w") as f:
                json.dump(caps, f)
            send({"id": mid, "result": {"protocolVersion": 1, "agentInfo": {"name": "Fake", "version": "1"},
                                        "agentCapabilities": {"auth": auth}, "authMethods": methods()}})
        elif method == "authenticate":
            which = (msg.get("params") or {}).get("methodId")
            if "--deny" in ARGS:
                send({"id": mid, "error": {"code": -32000, "message": "Fake said no"}})
            elif which == "fake-oauth":
                open(marker(), "w").close()
                send({"id": mid, "result": {}})
            else:
                send({"id": mid, "error": {"code": -32602, "message": "Unknown method " + str(which)}})
        elif method == "auth/status":
            if os.path.exists(marker()):
                send({"id": mid, "result": {"state": "authenticated", "accounts": [
                    {"label": "Old", "email": "old@example.test", "active": False},
                    {"label": "Fake Pro", "email": "you@example.test", "active": True}]}})
            else:
                send({"id": mid, "result": {"state": "unauthenticated", "accounts": []}})
        elif method == "logout":
            try:
                os.remove(marker())
            except OSError:
                pass
            send({"id": mid, "result": {}})
        elif mid is not None:
            send({"id": mid, "error": {"code": -32601, "message": "Method not found"}})


# MARK: Codex

def codex():
    lock = threading.Lock()

    def say(obj):
        with lock:
            sys.stdout.write(json.dumps(obj) + "\n")
            sys.stdout.flush()

    def wait_for_code():
        typed = os.path.join(STATE, "typed")
        while not os.path.exists(typed):
            time.sleep(0.02)
        with open(typed) as f, open(marker(), "w") as out:
            out.write(f.read().strip())
        say({"method": "account/login/completed", "params": {"loginId": "one", "success": True, "error": None}})

    for raw in sys.stdin:
        msg = json.loads(raw)
        method, mid = msg.get("method"), msg.get("id")
        if mid is None:
            continue
        note(method)
        result = {}
        if method == "account/read":
            result = {"account": None, "requiresOpenaiAuth": True}
            if os.path.exists(marker()):
                with open(marker()) as f:
                    result["account"] = {"type": "chatgpt", "email": f.read(), "planType": "plus"}
        elif method == "account/login/start":
            if (msg.get("params") or {}).get("type") != "chatgptDeviceCode":
                say({"id": mid, "error": {"code": -32602, "message": "Only with a code here"}})
                continue
            result = {"type": "chatgptDeviceCode", "loginId": "one", "verificationUrl": arg("--page"), "userCode": "8F3C-2D91"}
            threading.Thread(target=wait_for_code, daemon=True).start()
        elif method == "account/logout" and os.path.exists(marker()):
            os.remove(marker())
        say({"id": mid, "result": result})


# MARK: OpenCode

INTEGRATIONS = [
    {"id": "fake-plan", "name": "Fake Plan", "methods": [
        {"type": "oauth", "id": "browser", "label": "Sign in with Fake (legacy)"},
        {"type": "oauth", "id": "browser2", "label": "Sign in with Fake",
         "form": [{"key": "region", "options": [{"value": "us"}, {"value": "eu"}]}, {"key": "tier", "default": "pro"},
                  {"key": "address", "required": True, "when": [{"key": "region", "op": "eq", "value": "eu"}]}]},
        {"type": "key", "id": "key", "label": "API key"}], "connections": []},
    {"id": "code-plan", "name": "Code Plan", "methods": [{"type": "oauth", "id": "device", "label": "Device code"}],
     "connections": [{"type": "env", "method": "env", "label": "CODE_KEY", "status": "ok"}]},
    {"id": "needs-account", "name": "Needs Account", "methods": [
        {"type": "oauth", "id": "sso", "label": "SSO", "form": [{"key": "account", "required": True}]}], "connections": []},
    {"id": "keys-only", "name": "Keys Only", "methods": [{"type": "key", "id": "key", "label": "API key"}], "connections": []},
    {"id": "already", "name": "Already", "methods": [{"type": "oauth", "id": "browser", "label": "Already · Sign in"}],
     "connections": [{"type": "credential", "id": "cred_already", "method": "oauth", "label": "me", "status": {"status": "ok"}}]},
]
if os.environ.get("OPENCODE_FAKE_OWN"):
    INTEGRATIONS.insert(2, {"id": "opencode", "name": "OpenCode", "connections": [],
                            "methods": [{"type": "oauth", "id": "device", "label": "OpenCode account"}]})
    INTEGRATIONS.insert(3, {"id": "opencode-go", "name": "OpenCode Go", "connections": [], "methods": [{"type": "key", "id": "key", "label": "API key"}]})
ATTEMPTS = {}
LISTED = [0]   # times the list was asked for
LOCK = threading.Lock()


def accounts_file():
    return os.path.join(os.environ.get("HOME", "/tmp"), "accounts.json")


def oc_list():
    """INTEGRATIONS with the accounts as they are now: another program can have changed them."""
    if not os.path.exists(accounts_file()):
        return INTEGRATIONS
    with open(accounts_file()) as f:
        now = json.load(f)
    return [dict(i, connections=now.get(i["id"], i["connections"])) for i in INTEGRATIONS]


def oc_change(change):
    with LOCK:
        now = {i["id"]: change(i["id"], i["connections"]) for i in oc_list()}
        with open(accounts_file() + ".new", "w") as f:
            json.dump(now, f)
        os.replace(accounts_file() + ".new", accounts_file())


def oc_signed_in(integration):
    new = {"type": "credential", "id": "cred_" + integration, "method": "oauth", "label": "default"}
    oc_change(lambda i, had: [new] + [c for c in had if c.get("id") != new["id"]] if i == integration else had)


def oc_log(line):
    path = os.environ.get("OPENCODE_FAKE_LOG")
    if path:
        with LOCK, open(path, "a") as f:
            f.write(line + "\n")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, data=None):
        body = b"" if code == 204 else json.dumps({"location": {}, "data": data} if code < 300 else data).encode()
        self.send_response(code)
        if code != 204:
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def authorized(self):
        want = "Basic " + base64.b64encode(("opencode:" + os.environ.get("OPENCODE_SERVER_PASSWORD", "")).encode()).decode()
        if self.headers.get("Authorization") != want:
            self.reply(401, {"message": "Unauthorized"})
            return False
        return True

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")

    def handle_any(self, verb):
        oc_log(verb + " " + self.path)
        if not self.authorized():
            return
        parts = [p for p in self.path.split("?")[0].split("/") if p]
        if parts[:2] == ["api", "credential"]:
            if verb != "DELETE" or len(parts) != 3:
                return self.reply(500, {"message": "never call this"})
            oc_change(lambda i, had: [c for c in had if c.get("id") != parts[2]])
            return self.reply(204)
        if verb == "GET" and parts == ["api", "model"]:
            price = {"input": 1, "output": 2, "cache": {"read": 0, "write": 0}}
            return self.reply(200, [{"providerID": p, "id": m, "cost": [dict(price, input=0, output=0) if free else price]} for p, m, free in [
                ("opencode", "big", False), ("opencode", "pickle", True), ("fake-plan", "large", True), ("already", "one", False)]])
        if verb == "GET" and parts == ["api", "experimental", "usage", "limits"]:
            # Like the real one: only of its own account.
            file = os.path.join(os.environ.get("HOME", "/tmp"), "limits.json")
            own = next((i["connections"] for i in oc_list() if i["id"] == "opencode"), [])
            if not os.path.exists(file) or not any(c.get("method") == "oauth" for c in own):
                return self.reply(200, None)
            with open(file) as f:
                return self.reply(200, json.load(f))
        if parts[:2] != ["api", "integration"]:
            return self.reply(404, {"message": "Not found"})
        if verb == "GET" and len(parts) == 2:
            with LOCK:
                LISTED[0] += 1
                asked = LISTED[0]
            now = oc_list()
            return self.reply(200, [] if asked == 1 else now[:-1] if asked == 2 else now)
        if len(parts) >= 5 and parts[3:5] == ["connect", "oauth"]:
            integration = parts[2]
            if verb == "POST" and len(parts) == 5:
                body = self.body()
                with LOCK:
                    attempt = "att_" + str(len(ATTEMPTS) + 1)
                    ATTEMPTS[attempt] = {"integration": integration, "polls": 0, "status": "pending",
                                         "method": body.get("methodID"), "answer": body.get("answer")}
                oc_log("BODY " + json.dumps(body, sort_keys=True))
                if integration == "redirects":
                    self.send_response(302)
                    self.send_header("Location", "/api/credential")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if integration == "code-plan":
                    return self.reply(200, {"attemptID": attempt, "url": os.environ.get("OPENCODE_FAKE_PAGE", "https://fake.example.test/device"),
                                            "instructions": "Enter code WXYZ-9876 on the page", "mode": "code", "time": {}})
                return self.reply(200, {"attemptID": attempt, "url": "https://fake.example.test/oauth?attempt=" + attempt,
                                        "instructions": "", "mode": "auto", "time": {}})
            attempt = parts[5] if len(parts) > 5 else ""
            with LOCK:
                found = ATTEMPTS.get(attempt)
            if not found:
                return self.reply(404, {"message": "No such attempt"})
            if verb == "GET" and len(parts) == 6:
                with LOCK:
                    found["polls"] += 1
                    done = found["integration"] in ("fake-plan", "opencode") and found["polls"] >= 2 and found["status"] == "pending"
                    if done:
                        found["status"] = "complete"
                    status = found["status"]
                if done:
                    oc_signed_in(found["integration"])
                out = {"status": status, "time": {"created": 0, "expires": 0}}
                if status == "failed":
                    out["message"] = "Fake said no"
                return self.reply(200, out)
            if verb == "POST" and len(parts) == 7 and parts[6] == "complete":
                code = self.body().get("code")
                with LOCK:
                    found["status"] = "complete" if code == "good-code" else "failed"
                if code == "good-code":
                    oc_signed_in(found["integration"])
                return self.reply(204)
            if verb == "DELETE" and len(parts) == 6:
                with LOCK:
                    ATTEMPTS.pop(attempt, None)
                return self.reply(204)
        return self.reply(405, {"message": "No"})

    def do_GET(self):
        self.handle_any("GET")

    def do_POST(self):
        self.handle_any("POST")

    def do_DELETE(self):
        self.handle_any("DELETE")


def opencode():
    if "serve" not in ARGS or not os.environ.get("OPENCODE_SERVER_PASSWORD"):
        print("usage: --opencode serve (with OPENCODE_SERVER_PASSWORD)", file=sys.stderr)
        sys.exit(2)
    server = ThreadingHTTPServer((arg("--hostname", "127.0.0.1"), int(arg("--port", "0"))), Handler)
    with open(os.path.join(os.environ.get("HOME", "/tmp"), "opencode.pid"), "w") as f:
        f.write(str(os.getpid()))
    print("Warning: some unrelated line", flush=True)
    print("opencode server listening on http://127.0.0.1:%d" % server.server_address[1], flush=True)
    server.serve_forever()


if "--cli" in ARGS and "status" in ARGS:
    status()
elif "--login" in ARGS or "--cli" in ARGS:
    login()
elif "--codex" in ARGS:
    codex()
elif "--opencode" in ARGS:
    opencode()
else:
    acp()
