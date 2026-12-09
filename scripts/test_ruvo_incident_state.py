import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock
from ruvo_incident_state import transitions, deliver, load, save

class IncidentStateTests(unittest.TestCase):
    def test_outage_duplicate_and_recovery(self):
        bad = [("Deplexo", False, "HTTP 503")]
        good = [("Deplexo", True, "healthy")]
        send = Mock(return_value=True)
        state, ok = deliver({}, bad, send)
        self.assertTrue(ok)
        state, ok = deliver(state, bad, send)
        self.assertEqual(send.call_count, 1)
        state, ok = deliver(state, good, send)
        self.assertEqual(send.call_count, 2)
        self.assertEqual(state["Deplexo"], "healthy")
        self.assertIn("recovery", send.call_args.args[0])

    def test_failed_delivery_is_pending(self):
        state, ok = deliver({"Deplexo": "healthy"}, [("Deplexo", False, "503")], Mock(return_value=False))
        self.assertFalse(ok)
        self.assertEqual(state["Deplexo"], "healthy")

    def test_atomic_state_roundtrip(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "state.json"
            self.assertEqual(load(path), {})
            save(path, {"Deplexo": "unverified"})
            self.assertEqual(load(path), {"Deplexo": "unverified"})
            path.write_text("[]")
            with self.assertRaises(ValueError):
                load(path)
