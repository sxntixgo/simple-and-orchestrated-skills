import os
import tempfile
import unittest

from inventory.store import Store, StoreError


class StoreTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "db.json")

    def tearDown(self):
        self.dir.cleanup()

    def test_add_and_reload(self):
        Store(self.path).add("A1", "Apple", 3)
        self.assertEqual(Store(self.path).get("A1").quantity, 3)

    def test_duplicate(self):
        s = Store(self.path)
        s.add("A1", "Apple")
        with self.assertRaises(StoreError):
            s.add("A1", "Again")
