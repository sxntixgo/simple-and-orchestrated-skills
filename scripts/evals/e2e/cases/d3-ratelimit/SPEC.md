# Spec: `ratelimit` — a small rate-limiting library

Create the package `ratelimit/` (stdlib only). Every limiter takes a `clock` argument: a
zero-argument callable returning seconds as a float, default `time.monotonic`. Tests pass a fake
clock, so **never read time any other way**. All public classes are thread-safe (a lock around
state changes); 8 threads calling `try_acquire` at once must never grant more than allowed.

## 1. `ratelimit.TokenBucket(capacity, refill_rate, clock=time.monotonic)`
- `capacity` (int ≥ 1): maximum tokens; the bucket starts full.
- `refill_rate` (float > 0): tokens added per second, continuously, never above `capacity`.
- `try_acquire(n=1) -> bool`: take `n` tokens if available (True), else take nothing (False).
  `n` must be an int with 1 ≤ n ≤ capacity, else `ValueError`.
- `wait_time(n=1) -> float`: seconds until `n` tokens would be available (0.0 if now); same
  validation as `try_acquire`.
- `tokens` (property, float): tokens available now.
- Invalid constructor arguments (including `bool`) → `ValueError`.

## 2. `ratelimit.SlidingWindowLog(limit, window, clock=time.monotonic)`
- At most `limit` (int ≥ 1) grants in any window of `window` seconds (float > 0).
- `try_acquire() -> bool`; a grant at time t stops counting at t + window (a request at exactly
  t + window may be granted).
- `wait_time() -> float`: seconds until the next grant would succeed (0.0 if now).
- Invalid arguments → `ValueError`.

## 3. `ratelimit.Registry(factory, max_keys=1000)`
One limiter per key (e.g. per client IP).
- `factory`: zero-argument callable that builds a new limiter.
- `get(key)` returns the key's limiter, creating it on first use.
- At most `max_keys` (int ≥ 1) limiters: creating one more evicts the **least recently used**
  key (a `get` counts as use). `len(registry)` = number of live keys; `key in registry` works.

## 4. `ratelimit.RateLimitExceeded(Exception)` and `ratelimit.rate_limited(registry, key=...)`
- `RateLimitExceeded` has an attribute `retry_after` (float, seconds, from `wait_time()`).
- `@rate_limited(registry, key=lambda *args, **kwargs: ...)`: before each call, take
  `registry.get(key(*args, **kwargs))` and call `try_acquire()`; on False raise
  `RateLimitExceeded(retry_after=...)` without calling the function. The default `key` returns
  `"global"`. Keeps the wrapped function's `__name__` and `__doc__`.

## 5. Tests and docs
Unit tests under `tests/` for every section (with a fake clock), and a usage example in the
README.
