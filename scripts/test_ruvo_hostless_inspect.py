import unittest
from unittest.mock import MagicMock
from ruvo_hostless_inspect import inspect, NoRedirect

class HostlessAuditTests(unittest.TestCase):
    def test_allowlist(self):
        with self.assertRaises(ValueError):
            inspect("/apps/ruvo-test/deployments/new", "hlk_test")
    def test_read_only(self):
        opener = MagicMock()
        response = opener.return_value.__enter__.return_value
        response.status = 200
        response.read.return_value = b'{}'
        self.assertEqual(inspect("/apps", "hlk_test", opener), (True, "HTTP 200"))
        req = opener.call_args.args[0]
        self.assertEqual(req.get_method(), "GET")
        self.assertEqual(req.get_header("Authorization"), "hlk_test")
    def test_no_redirect(self):
        self.assertIsNone(NoRedirect().redirect_request(None,None,302,None,None,"https://example.com"))
    def test_missing_token(self):
        with self.assertRaises(ValueError):
            inspect("/apps", "")
