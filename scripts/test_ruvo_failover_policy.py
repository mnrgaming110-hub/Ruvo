import unittest
from dataclasses import replace
from ruvo_failover_policy import Candidate, eligible, retry_allowed


class FailoverPolicyTests(unittest.TestCase):
    def test_all_gates_required(self):
        good = Candidate("active", True, True, True, True)
        self.assertTrue(eligible(good, old_writer_fenced=True, promotion_approved=True))
        for field in ("api_healthy", "database_healthy", "release_verified", "shared_database_verified"):
            self.assertFalse(eligible(replace(good, **{field: False}), old_writer_fenced=True, promotion_approved=True))
        self.assertFalse(eligible(replace(good, role="standby"), old_writer_fenced=True, promotion_approved=True))
        self.assertFalse(eligible(good, old_writer_fenced=False, promotion_approved=True))
        self.assertFalse(eligible(good, old_writer_fenced=True, promotion_approved=False))

    def test_no_business_replay(self):
        for method in ("GET", "POST", "PUT", "DELETE", "PATCH"):
            self.assertFalse(retry_allowed(method, "/api/food/orders"))
        self.assertTrue(retry_allowed("GET", "/health"))
        self.assertFalse(retry_allowed("POST", "/health"))
