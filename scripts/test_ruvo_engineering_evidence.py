import subprocess
import unittest
from unittest.mock import MagicMock
from ruvo_engineering_evidence import collect_engineering, review_queue

class EngineeringEvidenceTests(unittest.TestCase):
    def test_status_only(self):
        run = MagicMock(side_effect=lambda args, **kw: MagicMock(returncode=0 if "-m" in args else 1))
        evidence = collect_engineering(run)
        self.assertEqual(evidence, {"safety_regression": "passed", "version_guard": "failed"})
        self.assertEqual(run.call_count, 2)
        for call in run.call_args_list:
            self.assertEqual(call.kwargs["timeout"], 90)
            self.assertEqual(call.kwargs["stdout"], subprocess.DEVNULL)
            self.assertEqual(call.kwargs["stderr"], subprocess.DEVNULL)
        self.assertEqual(review_queue(evidence)[0]["check"], "version_guard")

    def test_failure_is_unverified(self):
        run = MagicMock(side_effect=[subprocess.TimeoutExpired("private", 90), OSError("private")])
        self.assertEqual(set(collect_engineering(run).values()), {"unverified"})

    def test_pass_does_not_create_bug(self):
        self.assertEqual(review_queue({"version_guard": "passed"}), [])

    def test_independent_checks_overlap(self):
        from threading import Barrier
        barrier = Barrier(2, timeout=3)
        def run(args, **kwargs):
            barrier.wait()
            return MagicMock(returncode=0)
        self.assertEqual(set(collect_engineering(run).values()), {"passed"})

    def test_only_selected_checks_execute(self):
        run = MagicMock(return_value=MagicMock(returncode=0))
        self.assertEqual(collect_engineering(run, selected={"version_guard"}), {"version_guard": "passed"})
        run.assert_called_once()
        self.assertIn("scripts/ruvo_version_guard.py", run.call_args.args[0])
        run.reset_mock()
        self.assertEqual(collect_engineering(run, selected=set()), {})
        with self.assertRaises(ValueError):
            collect_engineering(run, selected={"unknown"})
        run.assert_not_called()
