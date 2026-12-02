"""Small time helpers."""


def clamp(value, low, high):
    """Return value limited to the range [low, high]."""
    if low > high:
        raise ValueError("low must be <= high")
    return max(low, min(high, value))
