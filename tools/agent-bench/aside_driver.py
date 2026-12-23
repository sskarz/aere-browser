#!/usr/bin/env python3
"""Runs one bench task through Aside's built-in agent, using Aside's own command line (`aside exec --json`).

    aside_driver.py <run_id> --task ID --registry tasks.json --out DIR [--model NAME] [--effort LEVEL] [--visibility X]
    aside_driver.py --restore-memory

Same contract as the driver Ardia's harness expects (runner.run_aside / normalize_aside): writes DIR/aside-<run_id>.json.
The task text, reset, deadline and /api/check are the ones every contender gets, plus one line with the app's address
(the Aere side adds one such line too; the record holds the full prompt).

It never answers a question for the agent. When Aside stops to ask for a confirmation, the run is a harness error and
DIR/STOP-aside-confirmation is written; later runs into DIR refuse to start until a person has looked and removed it.
Aside runs on its owner's signed-in profile, because its agent needs the account. Its memory of earlier tasks is neither
read nor changed here, so runs are not isolated from each other (memory_state says so).
"""
import argparse
import datetime
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

APP = Path(os.environ.get("BENCH_ASIDE_APP") or "/Applications/Aside.app")
MEMORY = "owner's profile, not isolated between runs"
STOP_FILE = "STOP-aside-confirmation"
# Whole words only (underscores count as separators, so "needs_confirmation" matches but "task" and "masked" don't).
ASKS = re.compile(r"(?<![a-z])(?:confirm[a-z]*|approv[a-z]*|permission[a-z]*|needs?[ _-]?(?:input|user|attention)|awaiting[ _-]?(?:input|user|confirmation|approval)|ask(?:s|ed|ing)?)(?![a-z])", re.I)
QUOTA = re.compile(r"usage limit|credits? (?:will )?reset|out of credits|insufficient credits|hit your [\w ]{0,30}limit", re.I)
SESSION = re.compile(r"\bses_[A-Za-z0-9]+")
DEFAULTS = (None, "", "default")


class HarnessError(RuntimeError):
    pass


def http(method, url, timeout=10):
    req = urllib.request.Request(url, method=method, data=b"" if method == "POST" else None)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read() or b"null")


def cli():
    found = os.environ.get("BENCH_ASIDE_CLI") or shutil.which("aside") or str(Path.home() / ".local/bin/aside")
    if not os.access(found, os.X_OK):
        raise HarnessError("Aside's command line is not installed (Aside > Settings > Developers)")
    return found


def app_pids():
    out = subprocess.run(["ps", "-axo", "pid=,comm="], capture_output=True, text=True).stdout
    exe = str(APP / "Contents/MacOS" / APP.stem)
    return {int(line.split(None, 1)[0]) for line in out.splitlines() if line.split(None, 1)[1:] == [exe]}


def open_app(url):
    """Opens the task's page in Aside; returns the pids this call started (empty when Aside was already running)."""
    if os.environ.get("BENCH_ASIDE_NO_APP"):      # offline tests
        return set()
    before = app_pids()
    subprocess.run(["open", "-a", str(APP), url], check=True)
    end = time.monotonic() + 30
    while time.monotonic() < end and not app_pids():
        time.sleep(0.5)
    if not app_pids():
        raise HarnessError("Aside did not start")
    time.sleep(8 if not before else 3)
    return app_pids() - before


def quit_app(pids):
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    end = time.monotonic() + 20
    while time.monotonic() < end and app_pids() & pids:
        time.sleep(0.5)


def command(binary, prompt, deadline, model, effort):
    cmd = [binary, "exec", "--json", "--timeout", f"{deadline // 60 + 1}m"]
    if model not in DEFAULTS:
        text = subprocess.run([binary, "exec", "--help"], capture_output=True, text=True, timeout=30)
        if "--model" not in text.stdout + text.stderr:
            raise HarnessError(f"`aside exec` has no --model, so {model!r} can't be promised; use \"default\"")
        cmd += ["--model", model]
    if effort not in DEFAULTS:
        cmd += ["--effort", effort.lower()]
    return cmd + [prompt]


def stop_session(binary, session):
    """Ends a session that is still running: Aside keeps working after its command line is gone."""
    if not session:
        return "no session id seen: the session may still be running"
    r = subprocess.run([binary, "session", "stop", session], capture_output=True, text=True, timeout=30)
    return "stopped" if r.returncode == 0 else f"could not stop it: {(r.stderr or r.stdout).strip()[-200:]}"


def last_object(text):
    """The CLI's result: the whole output as JSON, or its last line that is a JSON object."""
    for candidate in [text, *reversed(text.splitlines())]:
        try:
            value = json.loads(candidate)
        except ValueError:
            continue
        if isinstance(value, dict):
            return value
    return {}


def run(args, rec):
    stop = args.out / STOP_FILE
    if stop.exists():
        raise HarnessError(f"an earlier run stopped and needs a person: look at {stop}, then remove it")
    binary = cli()
    task = next((t for t in json.loads(args.registry.read_text())["tasks"] if t["id"] == args.task), None)
    if not task:
        raise HarnessError(f"no task {args.task} in {args.registry}")
    deadline = int(task["deadline_s"])
    http(task["reset"]["method"], task["reset"]["url"])
    if http(task["check"]["method"], task["check"]["url"]).get("pass"):
        raise HarnessError("the task already passes right after its reset")
    prompt = f"{task['prompt']}\n\nThe app is open in Aside at {task['start_url']}"
    cmd = command(binary, prompt, deadline, args.model, args.effort)
    rec.update(prompt=prompt, command=cmd, deadline_s=deadline)
    ours = open_app(task["start_url"])
    env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "ANTHROPIC", "BENCH_CLAUDE"))}
    try:
        now = datetime.datetime.now().astimezone()
        rec["sent_at"] = now.isoformat(timespec="milliseconds")
        t0 = time.monotonic()
        proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                env=env, start_new_session=True)
        timed_out = False
        try:
            out, err = proc.communicate(timeout=deadline)
        except subprocess.TimeoutExpired:
            timed_out = True
            os.killpg(proc.pid, signal.SIGTERM)
            try:
                out, err = proc.communicate(timeout=15)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid, signal.SIGKILL)
                out, err = proc.communicate()
        rec["duration_s"] = round(time.monotonic() - t0, 3)
        result = last_object(out)
        session = result.get("session")
        session = (session.get("id") if isinstance(session, dict) else session) or next(iter(SESSION.findall(err)), None)
        outcome, error = str(result.get("outcome") or ""), result.get("error")
        asked = bool(ASKS.search(f"{outcome} {error or ''}"))
        if timed_out or asked:
            rec["session_stop"] = stop_session(binary, session)
        rec["check"] = check = http(task["check"]["method"], task["check"]["url"])
    finally:
        quit_app(ours)
    (args.out / f"aside-{args.run_id}.stdout.txt").write_text(out)
    (args.out / f"aside-{args.run_id}.stderr.txt").write_text(err)
    rec.update(exit_code=proc.returncode, outcome=outcome or None, final_message=result.get("answer"),
               session=session, error=error and str(error))
    if timed_out:
        rec["status"] = "timeout"
        if rec["session_stop"] != "stopped" and not check.get("pass"):
            stop.write_text(json.dumps({"run_id": args.run_id, "why": rec["session_stop"]}, indent=2) + "\n")
    elif not check.get("pass") and asked:
        rec.update(status="error", harness_error=True, harness_reason="Aside asked for a confirmation",
                   error=f"outcome {outcome!r}, error {error!r}; nothing was answered for it")
        stop.write_text(json.dumps({"run_id": args.run_id, "outcome": outcome, "error": error}, indent=2) + "\n")
    elif not check.get("pass") and (not result or QUOTA.search(str(error or ""))):
        # the command line itself failed, or the plan ran out: not something the agent did
        rec.update(status="error", harness_error=True, harness_reason="aside exec",
                   error=str(error or err.strip()[-500:] or f"exit {proc.returncode}, no JSON result"))
    elif proc.returncode:       # the agent gave up: graded like any other wrong answer
        rec["status"] = "failed"
    else:
        rec["status"] = "ok"
    done = check.get("completed_at_ms")
    if check.get("pass") and done:
        rec["time_to_correct_s"] = round(done / 1000 - now.timestamp(), 3)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("run_id", nargs="?")
    ap.add_argument("--task")
    ap.add_argument("--registry", type=Path)
    ap.add_argument("--out", type=Path)
    ap.add_argument("--model")
    ap.add_argument("--effort")
    ap.add_argument("--visibility")      # accepted for the contract; Aside's window is left where it opens
    ap.add_argument("--restore-memory", action="store_true")
    args = ap.parse_args(argv)
    if args.restore_memory:
        print("nothing to restore: this driver never changes Aside's memory")
        return 0
    if not (args.run_id and args.task and args.registry and args.out):
        ap.error("run_id, --task, --registry and --out are needed")
    args.out.mkdir(parents=True, exist_ok=True)
    rec = {"run_id": args.run_id, "task": args.task, "status": "error",
           "started_at": datetime.datetime.now().astimezone().isoformat(timespec="milliseconds"),
           "model_used": "Aside's default model" if args.model in DEFAULTS else args.model,
           "effort_used": "default" if args.effort in DEFAULTS else args.effort,
           "steps": None, "tokens": None, "memory_state": MEMORY}      # `aside exec --json` reports neither
    try:
        run(args, rec)
    except Exception as e:      # noqa: BLE001 - every failure must leave a record for the harness
        rec.update(status="error", harness_error=True, harness_reason="aside driver", error=str(e))
    path = args.out / f"aside-{args.run_id}.json"
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(rec, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(path)
    print(f"{args.run_id}: {rec['status']} {rec.get('error') or ''}")
    return 1 if rec.get("harness_error") else 0


if __name__ == "__main__":
    sys.exit(main())
