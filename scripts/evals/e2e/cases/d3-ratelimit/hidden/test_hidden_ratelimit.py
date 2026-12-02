import threading
import unittest

from ratelimit import RateLimitExceeded, Registry, SlidingWindowLog, TokenBucket, rate_limited


class Clock:
    def __init__(self, t=1000.0):
        self.t = t

    def __call__(self):
        return self.t

    def advance(self, s):
        self.t += s


class Bucket(unittest.TestCase):
    def test_starts_full_and_refills(self):
        c = Clock()
        b = TokenBucket(3, 1.0, clock=c)
        self.assertTrue(all(b.try_acquire() for _ in range(3)))
        self.assertFalse(b.try_acquire())
        c.advance(1.0)
        self.assertTrue(b.try_acquire())
        self.assertFalse(b.try_acquire())

    def test_never_above_capacity(self):
        c = Clock()
        b = TokenBucket(2, 5.0, clock=c)
        c.advance(100)
        self.assertAlmostEqual(b.tokens, 2.0)

    def test_n_and_wait_time(self):
        c = Clock()
        b = TokenBucket(4, 2.0, clock=c)
        self.assertTrue(b.try_acquire(4))
        self.assertAlmostEqual(b.wait_time(3), 1.5)
        self.assertFalse(b.try_acquire(3))
        self.assertAlmostEqual(b.tokens, 0.0)
        c.advance(1.5)
        self.assertAlmostEqual(b.wait_time(3), 0.0)
        self.assertTrue(b.try_acquire(3))

    def test_validation(self):
        for args in [(0, 1.0), (2, 0), (2, -1), (True, 1.0), (1.5, 1.0)]:
            with self.subTest(args=args):
                with self.assertRaises(ValueError):
                    TokenBucket(*args)
        b = TokenBucket(2, 1.0, clock=Clock())
        for n in [0, 3, -1, 1.0, True]:
            with self.subTest(n=n):
                with self.assertRaises(ValueError):
                    b.try_acquire(n)
                with self.assertRaises(ValueError):
                    b.wait_time(n)

    def test_threads_never_over_grant(self):
        c = Clock()
        b = TokenBucket(50, 0.001, clock=c)
        granted = []
        lock = threading.Lock()

        def worker():
            n = sum(1 for _ in range(100) if b.try_acquire())
            with lock:
                granted.append(n)

        ts = [threading.Thread(target=worker) for _ in range(8)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        self.assertEqual(sum(granted), 50)


class Window(unittest.TestCase):
    def test_limit_and_expiry(self):
        c = Clock()
        w = SlidingWindowLog(2, 10.0, clock=c)
        self.assertTrue(w.try_acquire())
        c.advance(4)
        self.assertTrue(w.try_acquire())
        self.assertFalse(w.try_acquire())
        self.assertAlmostEqual(w.wait_time(), 6.0)
        c.advance(6)
        self.assertEqual(w.wait_time(), 0.0)
        self.assertTrue(w.try_acquire())
        self.assertFalse(w.try_acquire())
        self.assertAlmostEqual(w.wait_time(), 4.0)

    def test_validation(self):
        for args in [(0, 1.0), (1, 0), (True, 1.0), (2, -5)]:
            with self.subTest(args=args):
                with self.assertRaises(ValueError):
                    SlidingWindowLog(*args)


class Reg(unittest.TestCase):
    def test_lru(self):
        made = []

        def factory():
            made.append(1)
            return TokenBucket(1, 1.0, clock=Clock())

        r = Registry(factory, max_keys=2)
        a = r.get("a")
        r.get("b")
        self.assertIs(r.get("a"), a)
        r.get("c")
        self.assertIn("a", r)
        self.assertNotIn("b", r)
        self.assertEqual(len(r), 2)
        self.assertEqual(len(made), 3)

    def test_validation(self):
        with self.assertRaises(ValueError):
            Registry(lambda: None, max_keys=0)


class Decorator(unittest.TestCase):
    def test_per_key(self):
        c = Clock()
        r = Registry(lambda: TokenBucket(1, 0.5, clock=c))
        calls = []

        @rate_limited(r, key=lambda user, **kw: user)
        def handle(user, x=0):
            """Doc."""
            calls.append((user, x))
            return x

        self.assertEqual(handle("u1", x=5), 5)
        self.assertEqual(handle("u2"), 0)
        with self.assertRaises(RateLimitExceeded) as cm:
            handle("u1")
        self.assertAlmostEqual(cm.exception.retry_after, 2.0)
        self.assertEqual(calls, [("u1", 5), ("u2", 0)])
        self.assertEqual(handle.__name__, "handle")
        self.assertEqual(handle.__doc__, "Doc.")

    def test_default_key_is_global(self):
        r = Registry(lambda: SlidingWindowLog(1, 60, clock=Clock()))

        @rate_limited(r)
        def ping():
            return "pong"

        self.assertEqual(ping(), "pong")
        with self.assertRaises(RateLimitExceeded):
            ping()
        self.assertIn("global", r)


if __name__ == "__main__":
    unittest.main()
