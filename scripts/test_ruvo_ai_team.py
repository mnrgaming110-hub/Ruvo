import unittest
from unittest.mock import MagicMock
from ruvo_ai_team import coordinate, ask, ROLES

class TeamTests(unittest.TestCase):
    def test_no_key_no_calls(self):
        caller = MagicMock()
        report = coordinate({}, caller=caller)
        caller.assert_not_called()
        self.assertEqual(report["model_calls_attempted"], 0)
    def test_unverified_quota_blocks(self):
        caller = MagicMock()
        coordinate({}, key="test", enabled=True, caller=caller)
        caller.assert_not_called()
    def test_bounded_advisory_calls(self):
        caller = MagicMock(return_value={"state":"advisory","proposal":"test"})
        report = coordinate({}, key="test", enabled=True, free_quota_verified=True, caller=caller)
        self.assertEqual(caller.call_count, len(ROLES))
        self.assertEqual(report["supervisor"]["release"], "blocked")
    def test_unknown_role_no_network(self):
        opener = MagicMock()
        self.assertEqual(ask("unknown", {}, "test", opener)["state"], "blocked")
        opener.assert_not_called()
    def test_invalid_response_is_blocked(self):
        opener = MagicMock(side_effect=OSError("private"))
        self.assertEqual(ask("cloud", {}, "test", opener), {"state":"blocked","reason":"model request not verified"})

    def test_parallel_calls_and_failure_isolation(self):
        from threading import Barrier, Lock
        barrier = Barrier(2, timeout=3)
        lock = Lock()
        seen = []
        def caller(role, evidence, key):
            with lock:
                seen.append(role)
            barrier.wait()
            if role == "cloud":
                raise RuntimeError("private")
            return {"state": "advisory", "proposal": "test"}
        report = coordinate({}, key="test", enabled=True, free_quota_verified=True, caller=caller)
        self.assertCountEqual(seen, ROLES)
        self.assertEqual(report["agents_responded"], 5)
        self.assertEqual(report["agents"]["cloud"]["state"], "blocked")
        self.assertEqual(report["supervisor"]["release"], "blocked")

    def test_provider_503_classified_without_extra_calls(self):
        from urllib.error import HTTPError
        opener = MagicMock(side_effect=HTTPError("https://example.invalid", 503, "private", {}, None))
        self.assertEqual(ask("quality", {}, "test", opener), {"state": "blocked", "reason": "provider unavailable", "http_status": 503})
        opener.assert_called_once()

    def test_fallback_is_bounded_and_transient_only(self):
        primary = MagicMock(return_value={"state": "blocked", "http_status": 503})
        fallback = MagicMock(return_value={"state": "advisory", "proposal": "test", "provider": "groq"})
        report = coordinate({}, key="test", enabled=True, free_quota_verified=True,
                            caller=primary, fallback=fallback)
        self.assertEqual(primary.call_count, 6)
        fallback.assert_called_once()
        self.assertEqual(report["fallback_attempts"], 1)
        self.assertEqual(report["agents_responded"], 1)
        primary.return_value = {"state": "blocked", "http_status": 401}
        fallback.reset_mock()
        coordinate({}, key="test", enabled=True, free_quota_verified=True,
                   caller=primary, fallback=fallback)
        fallback.assert_not_called()

    def test_cloud_fallback_requires_explicit_free_authorization(self):
        from unittest.mock import patch
        from ruvo_ai_team import cloud_fallback
        opener = MagicMock()
        with patch.dict("os.environ", {"GROQ_API_KEY": "test", "RUVO_GROQ_FREE_VERIFIED": "0"}):
            self.assertIsNone(cloud_fallback("cloud", {}, opener=opener))
        opener.assert_not_called()

    def test_cloud_fallback_success_redacts_key(self):
        import json
        from unittest.mock import patch
        from ruvo_ai_team import cloud_fallback
        opener = MagicMock()
        opener.return_value.__enter__.return_value.read.return_value = json.dumps(
            {"choices": [{"message": {"content": "proposal test-key"}}]}).encode()
        with patch.dict("os.environ", {"GROQ_API_KEY": "test-key", "RUVO_GROQ_FREE_VERIFIED": "1"}):
            result = cloud_fallback("cloud", {}, opener=opener)
        self.assertEqual(result["state"], "advisory")
        self.assertNotIn("test-key", result["proposal"])
        opener.assert_called_once()
