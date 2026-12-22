import tempfile, unittest
from pathlib import Path
from ab_guard import stamp
from ab_guard.apt_hook import gate

class TestGate(unittest.TestCase):
    def test_no_stamp_blocks(self):
        with tempfile.TemporaryDirectory() as d:
            allowed, why = gate(d, None, [])
            self.assertFalse(allowed); self.assertIn("no valid stamp", why)

    def test_scoped_bypass_allowed_without_stamp(self):
        with tempfile.TemporaryDirectory() as d:
            allowed, why = gate(d, "rollback", [])
            self.assertTrue(allowed); self.assertIn("scoped", why)
            allowed2, _ = gate(d, "install", [])
            self.assertFalse(allowed2)

    def test_valid_stamp_allows(self):
        with tempfile.TemporaryDirectory() as d:
            stamp.write(d, "corr-1", "a", ttl_s=600)
            allowed, _ = gate(d, None, [])
            self.assertTrue(allowed)
