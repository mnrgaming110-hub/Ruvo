import unittest
from ruvo_parallel_plan import PHASES, tracks_for, phase_register
from ruvo_ai_team import ROLES, coordinate
from unittest.mock import MagicMock

class ParallelPlanTests(unittest.TestCase):
    def test_all_phases_and_roles(self):
        self.assertEqual([p[0] for p in PHASES], list(range(1, 9)))
        self.assertEqual({r for p in PHASES for r in p[2]}, set(ROLES))
        for role in ROLES:
            self.assertTrue(tracks_for(role))

    def test_no_production_authority(self):
        self.assertTrue(all(p["production_authorized"] is False for p in phase_register()))

    def test_parallel_plan_keeps_call_budget(self):
        caller = MagicMock(return_value={"state": "advisory", "proposal": "test"})
        report = coordinate({}, key="test", enabled=True, free_quota_verified=True, caller=caller)
        self.assertEqual(caller.call_count, 6)
        self.assertEqual(report["parallel_phases"], phase_register())
        self.assertEqual(report["supervisor"]["release"], "blocked")
