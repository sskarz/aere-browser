"""Offline tests: a fake `aside` command and a fake checker; Aside itself is never opened. python3 test_aside_driver.py"""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "vendor/ardia-bench/harness"))
FAKE = """#!/usr/bin/env python3
import json, os, sys, time, urllib.request
if "--help" in sys.argv: print("usage: aside exec [--json] [--effort X]"); sys.exit()
mode = os.environ["FAKE"]
if "session" in sys.argv: open(os.environ["FAKE_STOPS"], "a").write(sys.argv[-1] + "\\n"); sys.exit()
print("session ses_01FAKE", file=sys.stderr, flush=True)
if mode == "slow": time.sleep(30)
if mode == "crash": print("boom", file=sys.stderr); sys.exit(3)
if mode == "pass": urllib.request.urlopen(os.environ["FAKE_URL"] + "/done").read()
print(json.dumps({"session": {"id": "s"}, "outcome": "needs_confirmation" if mode == "asks" else "completed",
  "error": "gave up" if mode == "gaveup" else "You are out of credits" if mode == "broke" else None, "answer": "Your credits will reset on Monday." if mode == "quota" else "done"}))
sys.exit(mode in ("gaveup", "broke"))
"""


class Driver(unittest.TestCase):
    def setUp(self):
        test = self
        self.done = None

        class Handler(BaseHTTPRequestHandler):
            def reply(self):
                if self.path == "/api/reset":
                    test.done = None
                if self.path == "/done":
                    test.done = time.time() * 1000
                body = json.dumps({"pass": bool(test.done), "completed_at_ms": test.done}).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            do_GET = do_POST = reply

            def log_message(self, *a):
                pass
        self.server = HTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        (self.dir / "aside").write_text(FAKE)
        (self.dir / "aside").chmod(0o755)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def drive(self, mode, *extra, deadline=20, cli=None):
        (self.dir / "tasks.json").write_text(json.dumps({"tasks": [{
            "id": "t", "deadline_s": deadline, "prompt": "Do it.", "start_url": self.url + "/",
            "reset": {"method": "POST", "url": self.url + "/api/reset"},
            "check": {"method": "GET", "url": self.url + "/api/check"}}]}))
        env = dict(os.environ, FAKE=mode, FAKE_URL=self.url, BENCH_ASIDE_CLI=cli or str(self.dir / "aside"), BENCH_ASIDE_NO_APP="1",
                   FAKE_STOPS=str(self.dir / "stops"))
        subprocess.run([sys.executable, "-I", str(HERE / "aside_driver.py"), "r1", "--task", "t", "--registry",
                        str(self.dir / "tasks.json"), "--out", str(self.dir), "--visibility", "covered", *extra],
                       env=env, capture_output=True, timeout=60)
        return json.loads((self.dir / "aside-r1.json").read_text())

    def test_pass(self):
        rec = self.drive("pass", "--model", "default")
        self.assertEqual((rec["status"], rec["check"]["pass"], rec["final_message"]), ("ok", True, "done"))
        self.assertGreater(rec["time_to_correct_s"], 0)
        self.assertNotIn("harness_error", rec)

    def test_a_wrong_answer_is_a_failure_not_a_harness_error(self):
        rec = self.drive("wrong")
        self.assertEqual((rec["status"], rec["check"]["pass"]), ("ok", False))
        self.assertNotIn("harness_error", rec)

    def test_a_confirmation_stops_this_and_later_runs(self):
        self.assertIn("confirmation", self.drive("asks")["harness_reason"])
        self.assertEqual((self.dir / "stops").read_text(), "s\n")
        self.assertIn("earlier run stopped", self.drive("pass")["error"])

    def test_only_whole_words_count_as_asking(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("aside_driver_words", HERE / "aside_driver.py")
        mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
        for text in ("needs_confirmation", "awaiting approval", "asks the user", "permission_required"):
            self.assertTrue(mod.ASKS.search(text), text)
        for text in ("Task timed out", "masked field", "waiting for the page", "blocked by the site"):
            self.assertFalse(mod.ASKS.search(text), text)

    def test_timeout(self):
        rec = self.drive("slow", deadline=1)
        self.assertEqual((rec["status"], rec["session_stop"]), ("timeout", "stopped"))
        self.assertEqual((self.dir / "stops").read_text(), "ses_01FAKE\n")

    def test_giving_up_is_a_failure_and_running_out_of_credits_is_not(self):
        rec = self.drive("gaveup")
        self.assertEqual((rec["status"], rec.get("harness_error")), ("failed", None))
        self.assertTrue(self.drive("broke")["harness_error"])

    def test_failures_of_the_command_line(self):
        self.assertTrue(self.drive("crash")["harness_error"])
        self.assertIn("not installed", self.drive("pass", cli="/nonexistent")["error"])
        self.assertIn("--model", self.drive("pass", "--model", "Opus 5.5")["error"])

    def test_the_harness_reads_the_record(self):
        import runner
        c = {"id": "aside-default", "kind": "aside"}
        good = runner.normalize_aside(self.drive("pass"), "t", c, "r1")
        self.assertTrue(good["pass"])
        self.assertIsNone(good["tokens"])
        quota = runner.normalize_aside(self.drive("quota"), "t", c, "r1")
        self.assertTrue(runner.rate_limit_reason(quota))

    def test_the_runner_starts_a_python_driver_without_node(self):
        import runner
        self.assertEqual(runner.aside_command(Path("/x/d.py")), [sys.executable, "-I", "/x/d.py"])
        self.assertEqual(runner.aside_driver().name, "aside_driver.py")


if __name__ == "__main__":
    unittest.main()
