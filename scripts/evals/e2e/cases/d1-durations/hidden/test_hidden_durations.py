import unittest

from timeutil import format_duration, parse_duration


class ParseDuration(unittest.TestCase):
    def test_single_units(self):
        self.assertEqual(parse_duration("90s"), 90)
        self.assertEqual(parse_duration("5m"), 300)
        self.assertEqual(parse_duration("2h"), 7200)
        self.assertEqual(parse_duration("3d"), 259200)

    def test_combined(self):
        self.assertEqual(parse_duration("1h30m"), 5400)
        self.assertEqual(parse_duration("2d4h"), 187200)
        self.assertEqual(parse_duration("1h 15m 10s"), 4510)

    def test_whitespace_and_case(self):
        self.assertEqual(parse_duration("  1H30M "), 5400)

    def test_any_order(self):
        self.assertEqual(parse_duration("30m1h"), 5400)

    def test_zero_component(self):
        self.assertEqual(parse_duration("0s"), 0)
        self.assertEqual(parse_duration("0h5m"), 300)

    def test_invalid(self):
        for bad in ["", "   ", "5", "5x", "h", "-5m", "+5m", "1.5h", "1h2h", "1h30", "abc", "1h-30m", "5 m"]:
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    parse_duration(bad)


class FormatDuration(unittest.TestCase):
    def test_examples(self):
        self.assertEqual(format_duration(5400), "1h30m")
        self.assertEqual(format_duration(90061), "1d1h1m1s")
        self.assertEqual(format_duration(0), "0s")
        self.assertEqual(format_duration(86400), "1d")
        self.assertEqual(format_duration(59), "59s")

    def test_invalid(self):
        for bad in [-1, 1.5, True, "60"]:
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    format_duration(bad)

    def test_round_trip(self):
        for n in [0, 1, 59, 60, 61, 3599, 3600, 3661, 86399, 86400, 90061, 10**7]:
            self.assertEqual(parse_duration(format_duration(n)), n)


if __name__ == "__main__":
    unittest.main()
