import unittest
from ruvo_hostless_recovery import recovery_gate, APP_ID


class HostlessRecoveryTests(unittest.TestCase):

    def setUp(self):
        self.state = {
            "id": APP_ID,
            "tier": "FREE",
            "status": "RUNNING",
            "pendingDeployment": False,
            "pendingBuild": False,
            "scaledDown": False,
            "pausedBySpendLimit": False,
            "pausedByHostless": False,
            "scaledDownByOverdue": False,
            "scaledDownBySpendLimit": False,
            "deleted": False,
            "resourceRestriction": None
        }

    def test_valid_state(self):
        self.assertEqual(
            recovery_gate(self.state),
            "ELIGIBLE_FOR_REVIEW"
        )

    def test_paid_tier_blocked(self):
        self.state["tier"] = "PAID"
        self.assertEqual(
            recovery_gate(self.state),
            "COST_GATE_BLOCKED"
        )

    def test_wrong_application(self):
        self.state["id"] = "unknown"
        self.assertEqual(
            recovery_gate(self.state),
            "IDENTITY_MISMATCH"
        )

    def test_safety_flags(self):
        for key in list(self.state):
            if self.state[key] is False:
                with self.subTest(key=key):
                    data = dict(self.state)
                    data[key] = True
                    self.assertEqual(
                        recovery_gate(data),
                        "SAFETY_GATE_BLOCKED"
                    )

    def test_resource_restriction(self):
        self.state["resourceRestriction"] = "restricted"
        self.assertEqual(
            recovery_gate(self.state),
            "RESOURCE_RESTRICTED"
        )

    def test_unknown_status(self):
        self.state["status"] = "UNKNOWN"
        self.assertEqual(
            recovery_gate(self.state),
            "PROVIDER_STATE_REVIEW"
        )

    def test_missing_safety_flag(self):
        del self.state["pendingDeployment"]
        self.assertEqual(
            recovery_gate(self.state),
            "SAFETY_GATE_BLOCKED"
        )


if __name__ == "__main__":
    unittest.main()
