import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from ruvo_recovery_cooldown import reserve_attempt


class CooldownTests(unittest.TestCase):

    def test_first_attempt(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "state"
            self.assertTrue(reserve_attempt(path, 10000))

    def test_duplicate_blocked(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "state"
            self.assertTrue(reserve_attempt(path, 10000))
            self.assertFalse(reserve_attempt(path, 10001))

    def test_cooldown_expired(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "state"
            self.assertTrue(reserve_attempt(path, 10000))
            self.assertTrue(reserve_attempt(path, 13600))

    def test_corrupt_state_blocked(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "state"
            path.write_text("invalid")
            self.assertFalse(reserve_attempt(path, 10000))

    def test_concurrent_lock_blocked(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "state"
            path.with_suffix(".lock").touch()
            self.assertFalse(reserve_attempt(path, 10000))
