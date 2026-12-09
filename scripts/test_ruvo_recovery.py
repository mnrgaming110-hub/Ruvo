"""Offline recovery safety tests: never contact hosting or Telegram."""
import unittest
from unittest.mock import Mock
from ruvo_recovery import recover


class RecoveryTests(unittest.TestCase):
    def run_case(self, health, states, apply=False, start_error=None):
        check = Mock(side_effect=health)
        state = Mock(side_effect=states)
        start = Mock(side_effect=start_error)
        sleep = Mock()
        result = recover(check, state, start, sleep, apply)
        return result, state, start

    def test_healthy_never_contacts_management(self):
        result, state, start = self.run_case([True], [], True)
        self.assertEqual(result, 0)
        state.assert_not_called()
        start.assert_not_called()

    def test_transient_failure(self):
        result, state, start = self.run_case([False, True], [], True)
        self.assertEqual(result, 0)
        state.assert_not_called()
        start.assert_not_called()

    def test_dry_run(self):
        result, _, start = self.run_case([False]*3, ["stopped"])
        self.assertEqual(result, 1)
        start.assert_not_called()

    def test_unknown_states_never_start(self):
        for status in ("running", "starting", "deploying", None, "STOPPED"):
            with self.subTest(status=status):
                result, _, start = self.run_case([False]*3, [status], True)
                self.assertEqual(result, 1)
                start.assert_not_called()

    def test_state_changed_before_start(self):
        result, _, start = self.run_case([False]*4, ["stopped", "running"], True)
        self.assertEqual(result, 1)
        start.assert_not_called()

    def test_single_start_and_recovery(self):
        result, _, start = self.run_case([False]*4+[True], ["stopped"]*2, True)
        self.assertEqual(result, 0)
        start.assert_called_once_with()

    def test_uncertain_start_never_resubmitted(self):
        result, _, start = self.run_case([False]*16, ["stopped"]*2, True, OSError("timeout"))
        self.assertEqual(result, 1)
        start.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()
