import subprocess
import unittest
from unittest.mock import MagicMock
from ruvo_engineering_evidence import collect_engineering, review_queue

class EngineeringEvidenceTests(unittest.TestCase):
    def test_status_only(self):
        run = MagicMock(side_effect=[MagicMock(returncode=0), MagicMock(returncode=1)])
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
