# Live end-to-end: simple skills vs orchestrated skills (2026-12-01 / 02)

First fully live comparison: real repositories, real web research, the real local model
(qwen3.8-flash-next, 3 parallel slots), nothing dry-run. Harness: `scripts/evals/e2e/e2e.py`;
per-run numbers: [`docs/evals/2026-12-02-e2e/runs.json`](./evals/2026-12-02-e2e/runs.json).

## Setup

| | Cases | Pipelines |
|---|---|---|
| Development | 3 specs on small Python repos (`scripts/evals/e2e/cases/d*`): d1 parse/format durations, d2 inventory package + CLI, d3 thread-safe rate limiters (TokenBucket, SlidingWindowLog, LRU registry, decorator) | **A** writing-plans → software-development · **D** software-development only · **OC / PI** claude-orchestrate-development with opencode / pi |
| Research | 3 questions (`cases/research.json`): SQLite WAL, HTTP idempotency keys, Python free-threading | **simple** online-research · **OC / PI** claude-orchestrate-research with opencode / pi researchers |

- Claude = Opus (`claude -p`, the same tools for every pipeline). Claude tokens and cost from
  `modelUsage`, every model and subagent included. Local tokens from the model server's per-request
  timings in each run's window (orchestrated runs go one at a time).
- **Development checks:** 8–9 hidden test methods per case that the runs never see, the repo's own tests,
  work committed with a clean tree, tests added (d3: README example). **Research:** 5 assertions per
  question, blind Opus judge with quoted evidence.
- One run per cell. Claude usage-limit waits are excluded from time.

## Round 1: orchestrated-skills 0.9.3 (2026-12-01)

All 21 runs passed every check (development 36/36 per pipeline, hidden tests included; research 15/15).

| Pipeline | Time (3 cases) | Claude cost | Claude output | Local generated |
|---|---|---|---|---|
| Dev A: writing-plans + software-development | 4m07s | $1.69 | 29.9k | – |
| Dev D: software-development | 2m54s | **$1.26** | 21.5k | – |
| Dev OC: writing-plans + orchestrate, opencode | 30m14s | $6.68 | 99.9k | 55k |
| Dev PI: same, pi | 84m07s | $12.34 | 175.4k | 152k |
| Research simple | 5m37s | **$1.90** | 22.9k | – |
| Research OC | 43m41s | $3.82 | 51.9k | 139k |
| Research PI | 47m02s | $3.61 | 52.5k | 147k |

The orchestrated skills cost **2–10× more Claude** than the simple ones, for the same quality. The
local model did the bulk work, but Claude's orchestration overhead was larger than what it handed
off: many turns over a growing context, Sonnet/Opus subagents for specs and reviews, a task
board, phase reviews that spawned follow-up tasks (d3 PI: 8 tasks over 6 sessions, 65 min,
$9.26), and for research re-reading every findings file and re-fetching sources.

## Round 2: orchestrated-skills 0.10.1, trimmed (2026-12-02)

Goal: an orchestrated run must cost less Claude than the simple skill, or it has no reason to
exist. Claude's cost is roughly turns × context, so the orchestrators were cut to a few short turns:

- **Development:** one task by default (≤ 3 independent ones), pointing at the spec instead of
  restating it; `scripts/lean-run.sh` dispatches, runs the checks (scope, task test, suite, lint),
  commits and merges when green and prints a few lines; Claude acts only when a check fails. No
  plan document, board, subagents or diff reading on green.
- **Research:** 2–4 sub-questions written in one call; `scripts/run-research.sh` runs them and then
  one more local run **drafts the report** from the findings; Claude checks and edits the draft
  (✅/❓ marks, untrusted sources) and fetches a page only to settle a contradiction.

All 12 runs passed every check again.

| Case | Simple | 0.9.3 OC | 0.9.3 PI | **0.10.1 OC** | **0.10.1 PI** |
|---|---|---|---|---|---|
| d1-durations | $0.32 | $1.46 | $0.90 | **$0.26** | **$0.22** |
| d2-inventory | $0.40 | $1.74 | $2.18 | **$0.35** | **$0.33** |
| d3-ratelimit | $0.54 | $3.48 | $9.26 | **$0.33** | **$0.24** |
| r1-sqlite-wal | $0.71 | $1.12 | $1.24 | **$0.32** | **$0.31** |
| r2-http-idempotency | $0.47 | $1.11 | $1.12 | **$0.38** | **$0.34** |
| r3-python-free-threading | $0.72 | $1.59 | $1.25 | **$0.38** | **$0.36** |

(Simple = D for development, online-research for research.)

| Pipeline, 3 cases | Time | Claude cost | Claude output | Claude cache read | Local generated | Checks |
|---|---|---|---|---|---|---|
| Dev simple (D) | 2m54s | $1.26 | 21.5k | 0.65M | – | 36/36 |
| Dev OC 0.10.1 | 31m48s | **$0.94 (−25 %)** | 8.1k | 0.85M | 79k | 36/36 |
| Dev PI 0.10.1 | 28m12s | **$0.79 (−37 %)** | 5.6k | 0.61M | 69k | 36/36 |
| Research simple | 5m37s | $1.90 | 22.9k | 1.46M | – | 15/15 |
| Research OC 0.10.1 | 46m18s | **$1.08 (−43 %)** | 12.8k | 0.61M | 145k | 15/15 |
| Research PI 0.10.1 | 35m32s | **$1.01 (−47 %)** | 11.9k | 0.51M | 117k | 15/15 |

A research pilot without the local draft (Claude writing the report from the findings) cost the
same as the simple skill on r2 ($0.47); the local draft brought it to $0.38.

## Conclusions

- **Trimmed orchestration now saves Claude tokens: −25 to −37 % on development, −43 to −47 % on
  research**, with the same quality on these cases. Before the trim it cost 2–10× more.
- **The price is wall time:** about 10× (development) and 6–8× (research) longer than the simple
  skills. Use the orchestrated skills when Claude usage is the constraint, the simple ones when
  you're waiting on the result.
- What made the difference: scripts for every mechanical step (few Claude turns) and the local
  model producing the bulky output (code; the report draft). Subagents, boards and reviews of
  green results were the main cost.
- The saving grows with the size of the work (d3: −40 to −55 %; d2: −12 to −18 %), since starting a
  session and loading the skill is a fixed cost.
- opencode ≈ pi: same results; pi was a little cheaper and faster on 5 of 6 cases (one run each).

**Limits:** one run per cell; small, well-specified tasks that Opus solves on its own, so the
checks cannot show where review catches what one pass misses; the trimmed orchestrators no longer
review green code or re-verify agreeing research claims, a trade that larger or riskier tasks may
not accept.
