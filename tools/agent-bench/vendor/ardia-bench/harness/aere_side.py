# Added by Aere Browser (tools/agent-bench); not part of Ardia's upstream bench. See ../ATTRIBUTION.md.
"""The `aere` side: Claude Code or Codex driving a separate bench copy of Aere through Aere's MCP helper
(`<app>/Contents/Helpers/aere mcp`), modeled on ardia_side.py's MCP mode.

Per run: the task is reset, the bench copy's data is wiped (tools/bench/cleanup-bench-app.sh), its defaults domain is
seeded with Agents on and a fresh Connect key that is already allowed ("Always"), Aere starts with start_url as its only
tab, the agent runs with the prompt verbatim plus REACH_LINE, then Aere quits. One instance at a time: every bench copy
of Aere keeps its data and its agent socket in one folder per bundle id, so the scheduler gives all `aere` contenders a
single lane (scheduler.py).

Site grants: Aere asks the person before an agent opens or acts on a site (docs/features/m18-agent-safety.md). There is
no way yet to grant the task's origins ahead of a run, so a run refuses to start unless the app understands
GRANT_SWITCH (checked in its executable, nothing is launched for that) or the contender says "attended": true (a person
answers the cards; the record says so). See tools/agent-bench/README.md, "Open items".
"""
import base64
import datetime
import hashlib
import json
import os
import plistlib
import secrets
import shutil
import stat
import subprocess
import tempfile
import time
from pathlib import Path

import ardia_side
import grading
import registry
import servers
from procs import front_pid, http, kill_group, proc_info, read_json, read_jsonl, same_process, sh, spawn_agent, terminate, \
    wait_until, write_json

HOME = registry.HOME
REPO = Path(__file__).resolve().parents[5]
BUNDLE_ID = "com.sanskarthapa.Aere-Browser.dev.bench"
APP_NAME = "Aere Browser Dev.app"
DEFAULTS = {
    "app": os.environ.get("AERE_BENCH_APP") or str(HOME / "app" / APP_NAME),
    "cleanup": os.environ.get("AERE_BENCH_CLEANUP") or str(REPO / "tools/bench/cleanup-bench-app.sh"),
    "attended": False,
}
MODELS = ardia_side.MODELS
MCP_SERVER = "aere"
MCP_TOOL_TIMEOUT_S = ardia_side.MCP_TOOL_TIMEOUT_S
# The bench copy is always started with this switch (browserbench.py's AERE_NEEDLE); a person's own launch never is.
NEEDLE = "--skip-onboarding"
LAUNCH_ARGS = [NEEDLE, "--external-links-as-tabs"]
# Proposed Dev-build switch (not in the app yet): read + act grants for these exact origins, for every agent session of
# this launch, never over a hard block. README "Open items" has the full proposal.
GRANT_SWITCH = "--agent-grant-origins="
REACH_LINE = "Use the `aere` MCP server to reach this Aere instance."
STATE = registry.STATE_DIR / "aere-instance.json"
WORK = HOME / "work-aere"
CODEX_FAKE_HOME = HOME / "codex-home-aere"
AGENT_NAMES = {"claude": "Claude Code", "codex": "Codex"}
ENABLED_KEY = "aere.agents.enabled"
TOKENS_KEY = "aere.agents.bridge.clientTokens"
ALLOWED_KEY = "aere.agents.bridge.allowedClients"
LAUNCH_TIMEOUT_S = 90


class AereSideError(RuntimeError):
    pass


def log(msg):
    ardia_side.log(f"aere: {msg}")


def options(overrides=None):
    opts = dict(DEFAULTS)
    opts.update({k: v for k, v in (overrides or {}).items() if v is not None})
    return opts


# -- the bench copy ---------------------------------------------------------------------------------------------------

def app_bundle(opts):
    """(app, executable, helper) of the bench copy. Refuses /Applications and any other bundle id."""
    app = Path(opts["app"]).expanduser().resolve()
    if str(app).startswith("/Applications/"):
        raise AereSideError("refusing an installed Aere; build the bench copy (tools/bench/build-bench-app.sh) and "
                            "set AERE_BENCH_APP or the plan's \"app\"")
    plist = app / "Contents/Info.plist"
    if not plist.exists():
        raise AereSideError(f"no Aere app at {app}; build it with tools/bench/build-bench-app.sh {app.parent}")
    with open(plist, "rb") as f:
        info = plistlib.load(f)
    if info.get("CFBundleIdentifier") != BUNDLE_ID:
        raise AereSideError(f"{app} is {info.get('CFBundleIdentifier')}, not the bench copy {BUNDLE_ID}")
    exe = app / "Contents/MacOS" / info.get("CFBundleExecutable", app.stem)
    helper = app / "Contents/Helpers/aere"
    for need in (exe, helper):
        if not need.exists():
            raise AereSideError(f"missing {need}")
    return app, exe, helper


_GRANT_CACHE = {}


def app_has_grant_switch(exe):
    st = Path(exe).stat()
    key = (str(exe), st.st_mtime_ns, st.st_size)
    if key not in _GRANT_CACHE:
        _GRANT_CACHE[key] = GRANT_SWITCH.encode() in Path(exe).read_bytes()
    return _GRANT_CACHE[key]


def site_grants(opts, exe):
    """"switch" (the app pre-grants the task's origins), "cards" (attended: a person answers them), else refuses."""
    if app_has_grant_switch(exe):
        return "switch"
    if opts.get("attended"):
        return "cards"
    raise AereSideError(
        f"Aere can't pre-grant the task's sites yet: {exe.name} has no {GRANT_SWITCH} switch, so every first visit to a "
        "task origin would wait on a grant card nobody answers. See tools/agent-bench/README.md \"Open items\"; to run "
        "with a person answering the cards anyway, set \"attended\": true on the contender.")


def preflight(opts):
    """None when an `aere` contender can run with these options, else the reason (reads files only, launches nothing)."""
    try:
        _, exe, _ = app_bundle(options(opts))
        site_grants(options(opts), exe)
    except AereSideError as e:
        return str(e)
    return None


def task_origins(task):
    return [f"http://127.0.0.1:{p}" for p in task["server"]["ports"]]


def launch_args(task, grants):
    args = list(LAUNCH_ARGS)
    if grants == "switch":
        args.append(GRANT_SWITCH + ",".join(task_origins(task)))
    return args


# -- the agent's Connect key and the seeded defaults --------------------------------------------------------------------

def new_client(agent):
    """A Connect key as Settings > Agents > Connect makes one (`aere_` + base64url of 32 random bytes), its client id
    (`agent:<sha256 hex>`, AgentClientTokens.clientID) and a display name."""
    token = "aere_" + base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode()
    return {"token": token, "client_id": "agent:" + hashlib.sha256(token.encode()).hexdigest(),
            "name": f"{AGENT_NAMES.get(agent, agent)} (bench)", "target": f"bench-{agent}"}


def seed_defaults(clients, now=None):
    """The bench copy's defaults domain before launch: Agents on, each client's key known (AgentClientTokens) and
    answered "Always" (AgentBridgeConsent), so no consent card appears. Holds key hashes only, never a key."""
    now = time.time() if now is None else now
    return {
        ENABLED_KEY: True,
        TOKENS_KEY: {c["client_id"]: {"name": c["name"], "target": c["target"], "via": "mcp", "created": float(now)}
                     for c in clients},
        ALLOWED_KEY: {c["client_id"]: c["name"] for c in clients},
    }


def fresh_profile(opts, clients):
    """Wipes the bench copy's data and preferences, then imports the seeded defaults."""
    quit_instance()
    r = sh(["/bin/zsh", str(Path(opts["cleanup"]).expanduser())], timeout=120)
    if r.returncode != 0:
        raise AereSideError(f"cleanup-bench-app.sh failed ({r.returncode}): {(r.stderr or r.stdout).strip()}")
    with tempfile.NamedTemporaryFile("wb", suffix=".plist", delete=False) as f:
        plistlib.dump(seed_defaults(clients), f, fmt=plistlib.FMT_BINARY)
        seed = f.name
    try:
        r = sh(["defaults", "import", BUNDLE_ID, seed], timeout=30)
        if r.returncode != 0:
            raise AereSideError(f"defaults import {BUNDLE_ID} failed: {(r.stderr or r.stdout).strip()}")
    finally:
        os.unlink(seed)


# -- the instance -----------------------------------------------------------------------------------------------------

def bench_pids(exe):
    out = sh(["ps", "-axo", "pid=,command="]).stdout
    pids = []
    for line in out.splitlines():
        pid, _, cmd = line.strip().partition(" ")
        if cmd.strip().startswith(str(exe)) and NEEDLE in cmd and pid.isdigit():
            pids.append(int(pid))
    return pids


def socket_path(helper):
    r = sh([str(helper), "--socket-path"], timeout=15)
    path = r.stdout.strip()
    if r.returncode != 0 or not path.startswith("/"):
        raise AereSideError(f"{helper} --socket-path failed: {(r.stderr or r.stdout).strip()}")
    return path


def is_socket(path):
    try:
        return stat.S_ISSOCK(os.lstat(path).st_mode)
    except OSError:
        return False


def launch(app, exe, helper, task, grants):
    before = set(bench_pids(exe))
    if before:
        raise AereSideError(f"the bench copy is already running (pids {sorted(before)}); run bench.py stop")
    sock = socket_path(helper)
    t0 = time.monotonic()
    subprocess.run(["open", "-n", "-g", "-a", str(app), task["start_url"], "--args", *launch_args(task, grants)],
                   check=True, timeout=30)
    pid = wait_until(lambda: next(iter(set(bench_pids(exe)) - before), None), LAUNCH_TIMEOUT_S, "Aere process")
    info = proc_info(pid)
    state = {"pid": pid, "lstart": info["lstart"], "command": info["command"], "app": str(app), "socket": sock}
    write_json(STATE, state)
    wait_until(lambda: is_socket(sock), LAUNCH_TIMEOUT_S, f"Aere's agent socket {sock}", pid=pid)
    state["launch_s"] = round(time.monotonic() - t0, 2)
    write_json(STATE, state)
    log(f"launched Aere pid {pid} in {state['launch_s']} s (site grants: {grants})")
    return state


def quit_instance(opts=None):
    state = read_json(STATE)
    stopped = []
    if state and same_process(state):
        if terminate(state):
            stopped.append(state["pid"])
        log(f"Aere pid {state['pid']} {'quit' if stopped else 'still running'}")
    STATE.unlink(missing_ok=True)
    return stopped


def stop_all():
    return quit_instance()


# -- agent commands ---------------------------------------------------------------------------------------------------

def build_prompt(task):
    return f"{task['prompt']}\n\n{REACH_LINE}"


def mcp_server(helper, sock, token):
    return {"command": str(helper), "args": ["mcp"],
            "env": {"AERE_CLIENT_TOKEN": token, "AERE_SOCKET": sock, "AERE_HELPER_NO_LAUNCH": "1"}}


def write_mcp_config(path, server):
    config = {"mcpServers": {MCP_SERVER: {"type": "stdio", "command": server["command"], "args": server["args"],
                                          "env": server["env"]}}}
    Path(path).write_text(json.dumps(config, indent=2) + "\n")
    os.chmod(path, 0o600)
    return Path(path)


def claude_command(model, effort, prompt, config_path):
    # ardia_side.claude_command: claude -p --model --effort ... --setting-sources project --strict-mcp-config
    # --no-session-persistence, plus --mcp-config and --tools Read,Write as in Ardia's MCP mode.
    return ardia_side.mcp_claude_command(model, effort, prompt, config_path)


def codex_command(model, effort, workdir, prompt, server):
    cmd = ardia_side.codex_command(model, effort, workdir, prompt)
    key = f"mcp_servers.{MCP_SERVER}"
    env = ", ".join(f"{k} = {json.dumps(v)}" for k, v in server["env"].items())
    flags = ["-c", f"{key}.command={json.dumps(server['command'])}", "-c", f"{key}.args={json.dumps(server['args'])}",
             "-c", f"{key}.env={{ {env} }}", "-c", f"{key}.tool_timeout_sec={MCP_TOOL_TIMEOUT_S}",
             "-c", f"{key}.startup_timeout_sec=60"]
    return cmd[:-1] + flags + [prompt]


def redacted(value, token):
    return json.loads(json.dumps(value).replace(token, "<AERE_CLIENT_TOKEN>"))


def agent_env(opts, sock, extra=None):
    env = ardia_side.agent_env(dict(opts, cli="installed"), extra)  # no Ardia dev CLI on PATH
    for k in [k for k in env if k.startswith("AERE_")]:
        del env[k]
    # A stray `aere` command (Codex has a shell) reaches the bench copy, whose peer check refuses any other helper,
    # never the person's own Aere.
    env.update({"AERE_SOCKET": sock, "AERE_HELPER_NO_LAUNCH": "1"})
    return env


def mcp_stats(agent, lines):
    calls, by_tool, errors, out_chars, shell = 0, {}, 0, 0, 0
    prefix, pending = f"mcp__{MCP_SERVER}__", set()
    for e in lines:
        kind = e.get("type")
        if agent == "claude":
            if kind == "assistant" and not e.get("parent_tool_use_id"):
                for block in e.get("message", {}).get("content", []):
                    name = block.get("name") or ""
                    if block.get("type") != "tool_use":
                        continue
                    if name.startswith(prefix):
                        calls += 1
                        by_tool[name[len(prefix):]] = by_tool.get(name[len(prefix):], 0) + 1
                        pending.add(block.get("id"))
                    elif name in ardia_side.SHELL_TOOLS:
                        shell += 1
            elif kind == "user":
                for block in e.get("message", {}).get("content", []):
                    if block.get("type") == "tool_result" and block.get("tool_use_id") in pending:
                        pending.discard(block.get("tool_use_id"))
                        out_chars += len(ardia_side.result_text(block.get("content")))
                        errors += 1 if block.get("is_error") else 0
        elif kind == "item.completed":
            item = e.get("item", {})
            if item.get("type") == "mcp_tool_call" and item.get("server") == MCP_SERVER:
                tool = item.get("tool") or ""
                calls += 1
                by_tool[tool] = by_tool.get(tool, 0) + 1
                out_chars += len(ardia_side.result_text(item.get("result")))
                result = item.get("result") if isinstance(item.get("result"), dict) else {}
                errors += 1 if (item.get("status") == "failed" or item.get("error") or result.get("isError")) else 0
            elif item.get("type") in ardia_side.SHELL_TOOLS:
                shell += 1
    return {"mcp_calls": calls, "mcp_by_tool": by_tool, "mcp_errors": errors, "mcp_output_chars": out_chars,
            "shell_commands": shell}


# -- one run ----------------------------------------------------------------------------------------------------------

def run(task_id, agent, run_id, results_dir, overrides=None, contender=None, on_agent_start=None):
    if agent not in MODELS:
        raise SystemExit("agent must be claude or codex")
    opts = options(overrides)
    task = registry.task(task_id, int(opts.get("port_offset") or 0))
    model, effort = opts.get("model") or MODELS[agent][0], opts.get("effort") or MODELS[agent][1]
    deadline = int(opts.get("deadline_s") or task["deadline_s"])
    app, exe, helper = app_bundle(opts)
    grants = site_grants(opts, exe)
    runs_dir = Path(results_dir) / "runs"
    runs_dir.mkdir(parents=True, exist_ok=True)
    out_json = runs_dir / f"{run_id}.json"
    events = runs_dir / f"{run_id}.events.jsonl"
    stderr = runs_dir / f"{run_id}.stderr.log"
    client = new_client(agent)
    servers.start(task)
    baseline = ardia_side.reset_task(task)
    fresh_profile(opts, [client])
    workdir = WORK / run_id
    try:
        state = launch(app, exe, helper, task, grants)
        if workdir.exists():
            shutil.rmtree(workdir)
        workdir.mkdir(parents=True)
        prompt = build_prompt(task)
        server = mcp_server(helper, state["socket"], client["token"])
        extra = {}
        if agent == "codex":
            extra.update(ardia_side.codex_env(CODEX_FAKE_HOME))
            cmd = codex_command(model, effort, workdir, prompt, server)
        else:
            extra["ENABLE_TOOL_SEARCH"] = "false"
            cmd = claude_command(model, effort, prompt, write_mcp_config(workdir / "aere-mcp.json", server))
        env = agent_env(opts, state["socket"], extra)
        front_before = front_pid()
        started_at = datetime.datetime.now().astimezone()
        log(f"{run_id}: {agent} on {task_id} (Aere pid {state['pid']})")
        with open(events, "wb") as fo, open(stderr, "wb") as fe:
            if on_agent_start:
                on_agent_start()
            start_epoch = time.time()
            t0 = time.monotonic()
            proc = spawn_agent(cmd, cwd=workdir, env=env, stdin=subprocess.DEVNULL, stdout=fo, stderr=fe)
            timed_out = False
            try:
                code = proc.wait(timeout=deadline)
            except subprocess.TimeoutExpired:
                timed_out = True
                kill_group(proc)
                code = proc.returncode
            wall = time.monotonic() - t0
        front_after = front_pid()
        kill_group(proc, grace=2)
        (workdir / "aere-mcp.json").unlink(missing_ok=True)
        try:
            check = http(task["check"]["method"], task["check"]["url"])
        except Exception as e:
            check = {"pass": False, "error": str(e)}
    finally:
        quit_instance()
    passed, reset_by_agent = grading.grade(check, timed_out, baseline_reset_at_ms=baseline.get("reset_at_ms"))
    completed = check.get("completed_at_ms")
    lines = read_jsonl(events)
    parsed = (ardia_side.parse_claude if agent == "claude" else ardia_side.parse_codex)(lines)
    via = mcp_stats(agent, lines)
    record = {
        "run_id": run_id, "side": "aere", "contender": contender or f"aere-{agent}", "agent": agent,
        "task": task_id, "started_at": started_at.isoformat(timespec="milliseconds"),
        "model": model, "effort": effort,
        "claude_route": ardia_side.claude_route_label(opts) if agent == "claude" else None,
        "lane": opts.get("lane"), "port_offset": task["port_offset"],
        "wall_s": round(wall, 3), "timed_out": timed_out, "deadline_s": deadline, "exit_code": code,
        "pass": passed, "reset_by_agent": reset_by_agent,
        "time_to_correct_s": round(completed / 1000 - start_epoch, 3) if passed and completed else None,
        "commands": via["mcp_calls"] + via["shell_commands"],
        "matched": check.get("matched"), "total": check.get("total"), "extra": check.get("extra"),
        "method": check.get("method"), "invariants": check.get("invariants"),
        "check": check, "check_details": check.get("details"), **parsed, **via, "via": "mcp",
        "prompt": prompt, "command": redacted(cmd, client["token"]), "workdir": str(workdir),
        "mcp_server": redacted(server, client["token"]), "client_id": client["client_id"],
        "site_grants": grants, "attended": grants == "cards",
        "instance": {"pid": state["pid"], "app": state["app"], "bundle_id": BUNDLE_ID, "launch_s": state.get("launch_s"),
                     "socket": state["socket"], "args": launch_args(task, grants), "start_url": task["start_url"]},
        "focus": {"front_pid_before": front_before, "front_pid_after": front_after,
                  "ours_in_front": state["pid"] in (front_before, front_after)},
        "events_file": str(events), "stderr_file": str(stderr),
    }
    record["output_chars"] = (record.get("output_chars") or 0) + via["mcp_output_chars"]
    write_json(out_json, record)
    log(f"{run_id}: pass={passed} wall={record['wall_s']} s tokens={(record['tokens'] or {}).get('total')} "
        f"commands={record['commands']} -> {out_json}")
    return record
