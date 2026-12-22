import tempfile, unittest
from pathlib import Path
from ab_guard import policy, stamp
from ab_guard.slots import Slots

POL = {"level": 3, "allow": {"example-app": {"version": "1.0", "source": "https://repo.example.internal/ubuntu"}},
       "deny": ["systemd"], "hold": ["linux-image-generic"]}

class TestPolicy(unittest.TestCase):
    def test_allow(self):
        v, _ = policy.decide(POL, "example-app", "1.0", "arm64", "arm64", "https://repo.example.internal/ubuntu")
        self.assertEqual(v, "allow")
    def test_deny_blocks(self):
        v, why = policy.decide(POL, "systemd", "1", "arm64", "arm64")
        self.assertEqual(v, "block"); self.assertIn("deny", why)
    def test_unknown_blocks_at_level3(self):
        v, _ = policy.decide(POL, "curl", "8", "arm64", "arm64")
        self.assertEqual(v, "block")
    def test_arch_mismatch_blocks(self):
        v, _ = policy.decide(POL, "example-app", "1.0", "armhf", "arm64", "https://repo.example.internal/ubuntu")
        self.assertEqual(v, "block")
    def test_level1_warns_instead_of_blocks(self):
        p = dict(POL, level=1)
        v, _ = policy.decide(p, "systemd", "1", "arm64", "arm64")
        self.assertEqual(v, "warn")

class TestStampSlots(unittest.TestCase):
    def test_stamp_lifecycle(self):
        with tempfile.TemporaryDirectory() as d:
            ok, _ = stamp.validate(d); self.assertFalse(ok)
            stamp.write(d, "corr-1", "b", ttl_s=60)
            ok, why = stamp.validate(d); self.assertTrue(ok, why)
            stamp.clear(d)
            ok, _ = stamp.validate(d); self.assertFalse(ok)
    def test_slot_switch_and_rollback(self):
        with tempfile.TemporaryDirectory() as d:
            m = Slots(Path(d) / "slots")
            self.assertEqual(m.current, "a")
            m.switch("b"); self.assertEqual(m.current, "b")
            self.assertEqual(m.rollback(), "a")
            m.save_state({"note": "x"}); self.assertEqual(m.load_state()["current"], "a")
