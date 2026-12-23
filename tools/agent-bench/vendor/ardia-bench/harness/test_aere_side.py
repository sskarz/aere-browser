# Added by Aere Browser (tools/agent-bench); not part of Ardia's upstream bench. See ../ATTRIBUTION.md.
"""Offline tests for aere_side.py: argument and prompt building, the seeded defaults, the bench-copy checks and the
single Aere lane. Launches nothing and starts no server: python3 -I harness/test_aere_side.py"""
import hashlib
import json
import os
import plistlib
import re
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import aere_side
import ardia_side
import registry
import runner
from scheduler import Scheduler

TOKEN = re.compile(r"^aere_[A-Za-z0-9_-]{43}$")


def fake_app(root, bundle_id=aere_side.BUNDLE_ID, binary=b"\0nothing here\0"):
    app = Path(root) / aere_side.APP_NAME
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Helpers").mkdir(parents=True)
    with open(app / "Contents/Info.plist", "wb") as f:
        plistlib.dump({"CFBundleIdentifier": bundle_id, "CFBundleExecutable": "Aere Browser Dev"}, f)
    (app / "Contents/MacOS/Aere Browser Dev").write_bytes(binary)
    (app / "Contents/Helpers/aere").write_bytes(b"#!/bin/sh\n")
    return app


class PromptAndCommands(unittest.TestCase):
    def setUp(self):
        self.task = registry.task("calendar", 2000)
        self.client = aere_side.new_client("claude")
        self.server = aere_side.mcp_server(Path("/x/Aere Browser Dev.app/Contents/Helpers/aere"), "/s/aere.sock",
                                           self.client["token"])

    def test_prompt_is_verbatim_plus_one_neutral_line(self):
        prompt = aere_side.build_prompt(self.task)
        self.assertEqual(prompt, self.task["prompt"] + "\n\n" + aere_side.REACH_LINE)
        self.assertTrue(prompt.startswith(registry.task("calendar", 2000)["prompt"]))
        self.assertIn("Today is", prompt)
        ardia_line = ardia_side.reach_line({"port": 9371})
        self.assertEqual(aere_side.REACH_LINE.count("\n"), 0)
        self.assertLessEqual(abs(len(aere_side.REACH_LINE) - len(ardia_line)), 20)
        self.assertNotIn("http", aere_side.REACH_LINE)

    def test_claude_command(self):
        cmd = aere_side.claude_command("claude-opus-5-5", "high", "PROMPT", Path("/w/aere-mcp.json"))
        self.assertEqual(cmd[:2], ["claude", "-p"])
        self.assertEqual(cmd[-1], "PROMPT")
        for flag in ("--strict-mcp-config", "--no-session-persistence", "--verbose", "--dangerously-skip-permissions"):
            self.assertIn(flag, cmd)
        self.assertEqual(cmd[cmd.index("--setting-sources") + 1], "project")
        self.assertEqual(cmd[cmd.index("--model") + 1], "claude-opus-5-5")
        self.assertEqual(cmd[cmd.index("--effort") + 1], "high")
        self.assertEqual(cmd[cmd.index("--output-format") + 1], "stream-json")
        self.assertEqual(cmd[cmd.index("--mcp-config") + 1], "/w/aere-mcp.json")
        self.assertEqual(cmd[cmd.index("--tools") + 1], "Read,Write")

    def test_mcp_config_names_the_helper_and_key(self):
        with tempfile.TemporaryDirectory() as d:
            path = aere_side.write_mcp_config(Path(d) / "aere-mcp.json", self.server)
            config = json.loads(path.read_text())
            self.assertEqual(oct(path.stat().st_mode & 0o777), "0o600")
        entry = config["mcpServers"]["aere"]
        self.assertEqual(list(config["mcpServers"]), ["aere"])
        self.assertTrue(entry["command"].endswith("Contents/Helpers/aere"))
        self.assertEqual(entry["args"], ["mcp"])
        self.assertEqual(entry["env"], {"AERE_CLIENT_TOKEN": self.client["token"], "AERE_SOCKET": "/s/aere.sock",
                                        "AERE_HELPER_NO_LAUNCH": "1"})

    def test_codex_command(self):
        cmd = aere_side.codex_command("gpt-6.2-sol", "high", Path("/w"), "PROMPT", self.server)
        self.assertEqual(cmd[:3], ["codex", "exec", "--json"])
        self.assertEqual(cmd[-1], "PROMPT")
        self.assertEqual(cmd[cmd.index("-m") + 1], "gpt-6.2-sol")
        self.assertIn('model_reasoning_effort="high"', cmd)
        for flag in ("--ignore-user-config", "--ephemeral", "--skip-git-repo-check"):
            self.assertIn(flag, cmd)
        joined = "\n".join(cmd)
        self.assertIn('mcp_servers.aere.command="/x/Aere Browser Dev.app/Contents/Helpers/aere"', joined)
        self.assertIn('mcp_servers.aere.args=["mcp"]', joined)
        self.assertIn(f'AERE_CLIENT_TOKEN = "{self.client["token"]}"', joined)
        self.assertNotIn("mcp_servers.ardia", joined)

    def test_token_is_redacted_from_records(self):
        cmd = aere_side.codex_command("gpt-6.2-sol", "high", Path("/w"), "PROMPT", self.server)
        self.assertNotIn(self.client["token"], json.dumps(aere_side.redacted(cmd, self.client["token"])))
        self.assertNotIn(self.client["token"], json.dumps(aere_side.redacted(self.server, self.client["token"])))

    def test_agent_env_drops_inherited_keys_and_points_at_the_bench_socket(self):
        old = os.environ.get("AERE_CLIENT_TOKEN")
        os.environ["AERE_CLIENT_TOKEN"] = "aere_inherited_key_of_someone_else_000000"
        try:
            env = aere_side.agent_env({}, "/s/aere.sock", {"X": "1"})
        finally:
            os.environ.pop("AERE_CLIENT_TOKEN")
            if old is not None:
                os.environ["AERE_CLIENT_TOKEN"] = old
        self.assertNotIn("AERE_CLIENT_TOKEN", env)
        self.assertEqual(env["AERE_SOCKET"], "/s/aere.sock")
        self.assertEqual(env["AERE_HELPER_NO_LAUNCH"], "1")
        self.assertEqual(env["X"], "1")


class ConnectKeyAndDefaults(unittest.TestCase):
    def test_key_matches_aere_rules(self):
        c = aere_side.new_client("codex")
        self.assertRegex(c["token"], TOKEN)
        self.assertEqual(c["client_id"], "agent:" + hashlib.sha256(c["token"].encode()).hexdigest())
        self.assertRegex(c["client_id"], r"^agent:[0-9a-f]{64}$")
        self.assertNotEqual(c["token"], aere_side.new_client("codex")["token"])

    def test_seed_turns_agents_on_and_allows_the_client(self):
        c = aere_side.new_client("claude")
        seed = aere_side.seed_defaults([c], now=1.0)
        self.assertIs(seed["aere.agents.enabled"], True)
        self.assertEqual(seed["aere.agents.bridge.allowedClients"], {c["client_id"]: "Claude Code (bench)"})
        self.assertEqual(seed["aere.agents.bridge.clientTokens"][c["client_id"]],
                         {"name": "Claude Code (bench)", "target": "bench-claude", "via": "mcp", "created": 1.0})
        blob = plistlib.dumps(seed, fmt=plistlib.FMT_BINARY)
        self.assertEqual(plistlib.loads(blob), seed)
        self.assertNotIn(c["token"].encode(), blob)


class BenchCopy(unittest.TestCase):
    def test_refuses_applications_and_other_bundle_ids(self):
        with self.assertRaises(aere_side.AereSideError):
            aere_side.app_bundle({"app": "/Applications/Aere Browser.app"})
        with tempfile.TemporaryDirectory() as d:
            app = fake_app(d, bundle_id="com.sanskarthapa.Aere-Browser")
            with self.assertRaisesRegex(aere_side.AereSideError, "not the bench copy"):
                aere_side.app_bundle({"app": str(app)})

    def test_site_grants_refuse_without_the_switch_unless_attended(self):
        with tempfile.TemporaryDirectory() as d:
            app, exe, helper = aere_side.app_bundle({"app": str(fake_app(d))})
            self.assertEqual(helper.name, "aere")
            with self.assertRaisesRegex(aere_side.AereSideError, "Open items"):
                aere_side.site_grants({}, exe)
            self.assertEqual(aere_side.site_grants({"attended": True}, exe), "cards")
        with tempfile.TemporaryDirectory() as d:
            app = fake_app(d, binary=b"\0" + aere_side.GRANT_SWITCH.encode() + b"\0")
            _, exe, _ = aere_side.app_bundle({"app": str(app)})
            self.assertEqual(aere_side.site_grants({}, exe), "switch")

    def test_preflight_names_the_problem_without_launching(self):
        self.assertIn("no Aere app", aere_side.preflight({"app": "/nonexistent/Aere Browser Dev.app"}))
        with tempfile.TemporaryDirectory() as d:
            app = str(fake_app(d))
            self.assertIn(aere_side.GRANT_SWITCH, aere_side.preflight({"app": app}))
            self.assertIsNone(aere_side.preflight({"app": app, "attended": True}))

    def test_launch_args_grant_exactly_the_task_origins_at_the_lane_offset(self):
        task = registry.task("multitab", 2000)
        args = aere_side.launch_args(task, "switch")
        self.assertEqual(args[:2], ["--skip-onboarding", "--external-links-as-tabs"])
        self.assertEqual(args[2], "--agent-grant-origins=http://127.0.0.1:10851,http://127.0.0.1:10852,"
                                  "http://127.0.0.1:10853")
        self.assertEqual(aere_side.launch_args(task, "cards"), ["--skip-onboarding", "--external-links-as-tabs"])


class OneAereLane(unittest.TestCase):
    def test_aere_contenders_share_one_lane(self):
        contenders = [{"id": "aere-claude", "kind": "aere"}, {"id": "aere-codex", "kind": "aere"},
                      {"id": "ardia-claude", "kind": "ardia"}]
        items = [{"round": 1, "task": t, "contender": c, "run_id": f"{t}--{c['id']}--r1"}
                 for t in ("calendar", "ledger", "research") for c in contenders]
        s = Scheduler(items, max_lanes=6, settle_s=0)
        t, peak_aere = 0.0, 0
        while not s.done() and t < 10000:
            for item, lane, mode in s.decide(t, 10.0):
                if mode == "grow":
                    s.started(t, mode)
            running_aere = [it for it, _ in s.running.values() if it["contender"]["kind"] == "aere"]
            peak_aere = max(peak_aere, len(running_aere))
            self.assertLessEqual(len({ln.id for ln in s.lanes if ln.group == "aere"}), 1)
            for rid in list(s.running)[:1]:
                s.finish(rid, t)
            t += 30.0
        self.assertTrue(s.done())
        self.assertEqual(peak_aere, 1)

    def test_runner_routes_kind_aere(self):
        seen = {}

        def fake_run(task, agent, run_id, results_dir, overrides, contender=None, on_agent_start=None):
            seen.update(task=task, agent=agent, overrides=overrides, contender=contender)
            return {"run_id": run_id}

        item = {"task": "calendar", "run_id": "calendar--aere-codex--r1", "port_offset": 2000,
                "contender": {"id": "aere-codex", "kind": "aere", "agent": "codex", "model": "gpt-6.2-sol",
                              "effort": "high", "attended": True}}
        lane = type("Lane", (), {"index": 1})()
        real, aere_side.run = aere_side.run, fake_run
        try:
            runner.run_item(item, lane, "/tmp/unused", {"app": "/ardia/Ardia.app", "aere_app": "/b/Aere.app"}, None)
        finally:
            aere_side.run = real
        self.assertEqual((seen["task"], seen["agent"], seen["contender"]), ("calendar", "codex", "aere-codex"))
        o = seen["overrides"]
        self.assertEqual((o["app"], o["port_offset"], o["model"], o["attended"], o["lane"]),
                         ("/b/Aere.app", 2000, "gpt-6.2-sol", True, "lane1"))

    def test_rate_limits_are_detected_on_the_aere_side(self):
        rec = {"side": "aere", "pass": False, "exit_code": 1, "harness_error": None,
               "final_message": "You've hit your usage limit", "stderr_file": "/nonexistent"}
        self.assertTrue(runner.rate_limit_reason(rec))


if __name__ == "__main__":
    unittest.main()
