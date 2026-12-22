import unittest
from ab_guard.inventory import parse_dpkg_query, diff_snapshots, snapshot

SAMPLE = "zlib1g\t1.2.13\tarm64\tinstall ok installed\nbash\t5.2\tarm64\tinstall ok installed\nbadline\n"

class TestInventory(unittest.TestCase):
    def test_parse(self):
        pkgs = parse_dpkg_query(SAMPLE)
        self.assertEqual([p.name for p in pkgs], ["bash", "zlib1g"])
        self.assertEqual(pkgs[0].version, "5.2")
    def test_diff(self):
        a = snapshot(parse_dpkg_query(SAMPLE), [])
        b = snapshot(parse_dpkg_query("bash\t5.3\tarm64\tinstall ok installed\ncurl\t8\tarm64\tinstall ok installed\n"), [])
        d = diff_snapshots(a, b)
        self.assertEqual(d["added"], ["curl"]); self.assertEqual(d["removed"], ["zlib1g"]); self.assertEqual(d["changed"], ["bash"])
