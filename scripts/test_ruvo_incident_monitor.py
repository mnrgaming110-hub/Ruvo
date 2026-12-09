import unittest
from unittest.mock import Mock
from ruvo_incident_monitor import inspect, notify

class IncidentTests(unittest.TestCase):
    def test_probe_only_never_checks_database(self):
        check = Mock(return_value=(True, "HTTP 200"))
        self.assertTrue(inspect(("probe", "https://example.com", False), check, Mock())[1])
        check.assert_called_once_with("https://example.com", "/health", "status", "healthy")
    def test_confirmed_outage(self):
        check = Mock(return_value=(False, "HTTP 503"))
        sleep = Mock()
        self.assertFalse(inspect(("api", "https://example.com", True), check, sleep)[1])
        self.assertEqual(check.call_count, 6)
        self.assertEqual(sleep.call_count, 2)
    def test_no_credentials_never_sends(self):
        opener = Mock()
        self.assertFalse(notify("test", "", "", opener))
        opener.assert_not_called()
    def test_telegram_payload(self):
        import json
        response = Mock(status=200)
        response.read.return_value = b'{"ok":true}'
        context = Mock()
        context.__enter__ = Mock(return_value=response)
        context.__exit__ = Mock(return_value=False)
        opener = Mock(return_value=context)
        self.assertTrue(notify("test incident", "123:dummy", "456", opener))
        payload = json.loads(opener.call_args.args[0].data)
        self.assertEqual(payload["text"], "test incident")
        self.assertFalse(payload["allow_paid_broadcast"])

    def test_parallel_probe_failure_isolated(self):
        from threading import Barrier
        from ruvo_incident_monitor import inspect_all
        barrier = Barrier(2, timeout=3)
        def check(target):
            barrier.wait()
            if target[0] == "Deplexo":
                raise RuntimeError("private")
            return target[0], True, "healthy"
        self.assertEqual(inspect_all(check), [("Deplexo", False, "probe execution unverified"), ("Hostless probe", True, "healthy")])
