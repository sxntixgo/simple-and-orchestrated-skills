import json
import os
import subprocess
import sys
import tempfile
import unittest

from inventory.store import Store, StoreError

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def cli(db, *args):
    return subprocess.run([sys.executable, "-m", "inventory.cli", "--db", db, *args],
                          capture_output=True, text=True, cwd=ROOT)


class Movements(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.db = os.path.join(self.d.name, "db.json")
        self.s = Store(self.db)
        self.s.add("A1", "Apple", 5)
        self.s.add("B2", "Bolt")

    def tearDown(self):
        self.d.cleanup()

    def test_receive_ship(self):
        self.assertEqual(self.s.receive("B2", 10).quantity, 10)
        self.assertEqual(self.s.ship("B2", 4, note="order 7").quantity, 6)

    def test_ship_below_zero_changes_nothing(self):
        with self.assertRaises(StoreError):
            self.s.ship("A1", 6)
        self.assertEqual(self.s.get("A1").quantity, 5)
        self.assertEqual(len(Store(self.db).history("A1")), 1)

    def test_bad_quantities(self):
        for bad in [0, -1, 1.5, True, "3"]:
            with self.subTest(bad=bad):
                with self.assertRaises(StoreError):
                    self.s.receive("A1", bad)
        with self.assertRaises(StoreError):
            self.s.set_threshold("A1", -1)

    def test_unknown_sku(self):
        for f in (lambda: self.s.receive("ZZ", 1), lambda: self.s.ship("ZZ", 1), lambda: self.s.history("ZZ"),
                  lambda: self.s.set_threshold("ZZ", 1)):
            with self.assertRaises(StoreError):
                f()

    def test_history_and_persistence(self):
        self.s.receive("A1", 3, note="restock")
        self.s.ship("A1", 2)
        h = Store(self.db).history("A1")
        self.assertEqual(h, [
            {"kind": "receive", "qty": 5, "note": "initial", "balance": 5},
            {"kind": "receive", "qty": 3, "note": "restock", "balance": 8},
            {"kind": "ship", "qty": 2, "note": "", "balance": 6},
        ])
        self.assertEqual(Store(self.db).history("B2"), [])

    def test_low_stock_strictly_below(self):
        self.s.set_threshold("A1", 5)
        self.s.set_threshold("B2", 1)
        self.assertEqual([i.sku for i in Store(self.db).low_stock()], ["B2"])
        self.s.ship("A1", 1)
        self.assertEqual([i.sku for i in self.s.low_stock()], ["A1", "B2"])

    def test_old_file_loads(self):
        old = os.path.join(self.d.name, "old.json")
        with open(old, "w") as f:
            json.dump({"items": {"C3": {"sku": "C3", "name": "Cup", "quantity": 2}}}, f)
        s = Store(old)
        self.assertEqual(s.get("C3").quantity, 2)
        self.assertEqual(s.history("C3"), [])
        self.assertEqual(s.low_stock(), [])
        self.assertEqual(s.receive("C3", 1).quantity, 3)


class Cli(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.db = os.path.join(self.d.name, "db.json")
        cli(self.db, "add", "A1", "Apple", "--qty", "5")
        cli(self.db, "add", "B2", "Bolt")

    def tearDown(self):
        self.d.cleanup()

    def test_flow(self):
        self.assertEqual(cli(self.db, "receive", "B2", "4", "--note", "po 1").returncode, 0)
        self.assertEqual(cli(self.db, "ship", "A1", "2").returncode, 0)
        self.assertEqual(cli(self.db, "threshold", "B2", "10").returncode, 0)
        r = cli(self.db, "list", "--low")
        self.assertEqual(r.stdout.strip().splitlines(), ["B2\tBolt\t4"])
        r = cli(self.db, "history", "B2")
        self.assertEqual(r.stdout.strip().splitlines(), ["receive\t4\t4\tpo 1"])
        r = cli(self.db, "list")
        self.assertEqual(r.stdout.strip().splitlines(), ["A1\tApple\t3", "B2\tBolt\t4"])

    def test_errors_exit_2(self):
        r = cli(self.db, "ship", "A1", "99")
        self.assertEqual(r.returncode, 2)
        self.assertTrue(r.stderr.startswith("error: "))
        self.assertEqual(cli(self.db, "history", "NOPE").returncode, 2)


if __name__ == "__main__":
    unittest.main()
