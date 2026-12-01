# atlas: 2 → 3 parallel slots, opencode vs pi (2026-12-01)

qwen3.8-flash-next (GGUF UD-Q4_K_XL, LM Studio's llama.cpp engine, 262K shared KV cache) on atlas,
reloaded from `--parallel 2` to `--parallel 3`. Workload: the worker skills' own eval cases run for
real (`oceval.py run --only new_skill`): worker-develop (7 cases) and worker-research (10 cases),
with opencode and with pi, `--jobs` = slots. Graded by the blind Claude judge (`abeval.py grade`).
Speeds come from llama.cpp's per-request `print_timing` lines in LM Studio's server log, split by
how many requests were generating at the same time (time-weighted). Raw runs:
`.claude-skills-work/oceval/slots/` (not committed).

## Model server

| | 2 slots | 3 slots |
|---|---|---|
| One request alone | 45–48 tok/s | 43–48 tok/s |
| Each request, all slots busy | 34–36 tok/s (p10 26–33) | 28–31 tok/s (p10 22–28) |
| Total generation while busy, develop batches | 62 (opencode) / 64 (pi) tok/s | **82 / 79 tok/s (+28 % / +24 %)** |
| Total generation while busy, research batches | 56 / 56 tok/s | **64 / 64 tok/s (+16 % / +14 %)** |
| Prompt reading | ~930–1,060 tok/s | ~900–1,000 tok/s |
| Context per request (median / p95 / max) | 7.5K / 30K / 51K | 7.5K / 32K / 44K |
| Truncations, KV-cache errors | 0 | 0 |

Research gains less than develop because its long cases leave fewer than 3 runs going at the end
of a batch. Three runs at the largest context seen (~50K) use ~150K of the 262K shared cache.

## Workers

| Batch | Pass rate | Mean run time | Local tokens | Claude reads per run |
|---|---|---|---|---|
| opencode develop, 2 / 3 slots | 30/34 · 33/34 | 80 s · 156 s | 476k · 702k | 611 · 622 |
| pi develop, 2 / 3 slots | 30/34 · 30/34 | 108 s · 121 s | 591k · 558k | 734 · 648 |
| opencode research, 2 / 3 slots | 41/47 · 42/47 | 252 s · 269 s | 2.11M · 2.39M | 1,036 · 953 |
| pi research, 2 / 3 slots | 44/47 · 42/47 | 237 s · 410 s | 2.66M · 4.15M | 1,078 · 1,128 |

Batch wall time (all cases): opencode develop 303 → 372 s, research 1,355 → 1,017 s; pi develop
396 → 299 s, research 1,261 → 1,489 s. Per-run times swing with how much a run generates (opencode
develop at 3 slots generated 65 % more tokens than at 2; pi research at 3 slots spent 4.15M local
tokens on one long case set vs 2.66M), so throughput above is the steadier measure.

- **3 slots: keep.** +14–28 % total output, each run ~15 % slower, no quality change beyond noise,
  no context pressure. A chat request arriving while two workers run still gets ~30 tok/s.
  Try 4 only if 3 → 4 adds > 15 % and chat stays responsive (the todo's rule).
- **opencode vs pi: equivalent quality** (develop 63/68 vs 60/68, research 83/94 vs 86/94 over both
  settings). pi takes more turns and spends 25–75 % more local tokens on research; Claude's reading
  cost is the same (~0.6–0.7k per develop result, ~1.0–1.1k per research findings). opencode stays
  the default; pi is a working fallback.
- Both workers fail develop case 3 (one assertion) and mostly case 5 (claims success with a
  different test command after the task's own command fails): a worker-develop gap, not a slot
  effect — a skill-feedback note.

## Follow-up: stricter test-command wording (orchestrated-skills 0.9.3)
worker-develop step 3 now says to run the test command *exactly as written* (no added env vars,
other interpreter or path, extra flags) and that a passing variant is still `blocked`. Case 5,
3 slots: **6/6 runs pass** (3 opencode, 3 pi) vs 1/4 before. All 7 develop cases once per worker:
opencode 30/34 (case 6: the run stopped without RESULT.md or a reply; 4/4 on two reruns), pi 34/34.
