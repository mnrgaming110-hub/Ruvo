import os
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

import ruvo_autonomous_runner as runner
from ruvo_execution_control import read


class RunnerTests(unittest.TestCase):

    def fake_memory(self):
        return {"TASK_REGISTRY.json": {"tasks": [
            {"id": "done", "phase": 1, "title": "Done", "status": "verified",
             "dependencies": [], "evidence": [{"commit": "a" * 40, "url": "https://github.com/mnrgaming110-hub/Ruvo/actions/runs/1", "result": "success"}],
             "failed_solutions": [], "lock": None},
            {"id": "next-task", "phase": 2, "title": "Next", "status": "pending",
             "dependencies": ["done"], "evidence": [], "failed_solutions": [], "lock": None},
        ]}}

    def test_report_shape_and_no_secrets(self):
        report = runner.build_report(
            self.fake_memory(),
            {"status": "passed", "returncode": 0, "tests": 3},
            [("Deplexo", True, "healthy")],
            {"branch": "cloud-engineer/qa-foundation", "head": "b" * 40,
             "dirty_count": 0, "dirty_paths": []},
            {"gemini": True, "groq": False, "ollama_local": False},
            {"configured": True, "attempted": False, "delivered": None})
        self.assertEqual(report["continuation"]["eligible"], ["next-task"])
        self.assertEqual(report["probes"][0]["status"], "healthy")
        self.assertEqual(report["providers"]["gemini"], True)
        self.assertNotIn("secret", str(report).lower())

    def test_real_memory_eligible_excludes_active(self):
        memory = read(Path(__file__).resolve().parents[1])
        summary = runner.continuation(memory["TASK_REGISTRY.json"])
        self.assertTrue(set(summary["eligible"]).isdisjoint(summary["active"]))
        self.assertTrue(summary["active"], "claimed batch must be active")

    def test_notify_only_on_failure_or_digest(self):
        healthy = runner.build_report(
            self.fake_memory(), {"status": "passed", "returncode": 0, "tests": 1},
            [("Deplexo", True, "healthy")],
            {"branch": "b", "head": "c" * 40, "dirty_count": 0, "dirty_paths": []},
            {}, {"configured": False, "attempted": False, "delivered": None})
        self.assertFalse(runner.should_notify(healthy))
        self.assertTrue(runner.should_notify(healthy, digest=True))
        broken = dict(healthy)
        broken["probes"] = [{"target": "Deplexo", "status": "unverified", "detail": ""}]
        self.assertTrue(runner.should_notify(broken))
        text = runner.build_telegram_text(healthy)
        self.assertLessEqual(len(text), 1900)
        self.assertIn("RUVO autonomous runner", text)

    def test_git_snapshot_unverified_on_failure(self):
        def failing(*args, **kwargs):
            return subprocess.CompletedProcess(args, 1, stdout="", stderr="")

        snap = runner.git_snapshot(Path("."), run=failing)
        self.assertEqual(snap["branch"], "unverified")
        self.assertEqual(snap["dirty_count"], -1)

    def test_regression_unverified_on_timeout(self):
        def timing_out(*args, **kwargs):
            raise subprocess.TimeoutExpired(args, 1)

        result = runner.run_regression(Path("."), run=timing_out)
        self.assertEqual(result["status"], "unverified")

    def test_providers_summary_booleans_only(self):
        env = {"RUVO_AGENT_GEMINI_API_KEY": "topsecret-value",
               "RUVO_GEMINI_FREE_VERIFIED": "1"}
        with patch.dict(os.environ, env):
            summary = runner.configured_providers()
        self.assertTrue(summary["gemini"])
        self.assertNotIn("topsecret", str(summary))


if __name__ == "__main__":
    unittest.main()
