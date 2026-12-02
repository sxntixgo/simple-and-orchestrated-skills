# Spec: duration parsing and formatting

Add two functions to `timeutil.py`.

## `parse_duration(text: str) -> int`
Returns the number of seconds in a human duration string.
- Units: `d` (86400 s), `h` (3600), `m` (60), `s` (1). Each component is a non-negative integer
  followed by a unit, e.g. `90s`, `5m`, `1h30m`, `2d4h`, `1h 15m 10s`.
- Spaces between components are allowed, but not between a number and its unit (`5 m` is
  invalid); leading/trailing whitespace is ignored.
- Units are case-insensitive (`1H30M` == `1h30m`).
- Components may come in any order, but each unit at most once (`1h2h` is invalid).
- A bare number with no unit is invalid.
- Raise `ValueError` for: empty or whitespace-only input, unknown units, missing numbers, signs
  (`-5m`, `+5m`), decimals (`1.5h`), a repeated unit, or any other text.

## `format_duration(seconds: int) -> str`
The canonical form: largest units first, no spaces, zero components omitted (`5400` → `1h30m`,
`90061` → `1d1h1m1s`). `0` → `0s`. Negative numbers or non-integers (including `bool`) raise
`ValueError`.

`parse_duration(format_duration(n)) == n` for every non-negative integer `n`.

Add tests for both functions to `tests/`.
