import unittest
from unittest.mock import Mock
from ruvo_reproduce import reproduce

class ReproductionTests(unittest.TestCase):
    def test_no_repeat_for_green_checks(self):
        execute = Mock()
        self.assertEqual(reproduce({"safety_regression": "passed", "version_guard": "passed"}, execute), [])
        execute.assert_not_called()

    def test_failed_check_reproduced_not_certified(self):
        execute = Mock(return_value={"safety_regression": "failed", "version_guard": "passed"})
        result = reproduce({"safety_regression": "failed", "version_guard": "passed"}, execute)
        execute.assert_called_once_with(selected={"safety_regression"})
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]["reproduction"], "failed")
        self.assertFalse(result[0]["repair_verified"])

    def test_missing_evidence_stays_unverified(self):
        result = reproduce({"version_guard": "unverified"}, Mock(side_effect=OSError()))
        self.assertEqual(result[0]["reproduction"], "unverified")
