---
name: claude-orchestrate-development
description: Builds a written spec or plan with a local-model worker (opencode) while Claude spends as few tokens as possible — Claude writes 1–3 task files (with a read map when the worker must read existing code), one script dispatches, checks, merges and reports in a few lines. Use when the user asks to orchestrate, delegate to opencode or the local model, or build a spec cheaply in Claude tokens.
---

# Orchestrate development (lean)

Claude's cost is turns × context, so: few turns, small outputs. The worker reads the spec and
writes the code and tests; a script checks and merges. Claude decides only when a check fails.
No subagents, no other skills, no board.

The worker's budget matters as much as Claude's: it has a fixed number of tool steps (opencode
`steps`, 250 as deployed) and `task_timeout_min`, and each step takes ~20 s. A worker that has to
map unfamiliar code itself spends most of its steps reading, and runs out before it reports. In
one port, every task whose source spanned many files hit the 250-step cap. The same work split
and given a read map finished in 113–143 steps. So the Claude reads that build a read map
(step 2) are worth it, while re-reading the worker's code is not.

## Scope
DOES: split a spec into ≤ 3 independent tasks, run them through `scripts/lean-run.sh`, handle
failures, report. Implementer = opencode.
Does NOT: design (no spec or vague → say so and stop: write one first); read the worker's diff
when the checks are green; review style; push.

## Steps (the task files and `.orchestra/<run>/` are the checkpoint)
1. **Read the spec** and the repo's test command (`CLAUDE.md`), in one batch. Run =
   `YYYY-MM-DD-<slug>`.
2. **Split** only into independent parts with disjoint files, at most `concurrency` (3); one task
   is the default. Never a chain: dependent parts go in one task. A task that needs more than
   ~15 existing files read, or more than one feature or queue, is too wide for one worker run:
   split it, or run its parts one after another as separate runs.
   **Read map:** when a task depends on existing code beyond the files it changes (porting,
   wiring into existing modules), grep and skim that code yourself and write the map into the
   task. The map gives:
   - the files and line ranges to read, in order;
   - schemas or types pasted in when short;
   - source → target for every helper the worker must reuse or translate (`fn_a` in
     `x.py:40` → `FnA` in `x.go:12`).

   Then add "read only these; open other files only if the map is wrong, and say so in
   RESULT.md". A task that only touches files named in the spec needs no map.
3. **One Bash call** sets up and starts: `.orchestra/` and `.worktrees/` in `.git/info/exclude`;
   `.orchestra/config.json` keeps its keys, add `"test_cmd"` if missing; each task file via
   heredoc at `.orchestra/<run>/tasks/T<n>.task.md`:
   ```markdown
   ---
   id: T1
   run: <run>
   depends_on: []
   attempt: 1
   ---
   # <one-line goal>
   ## Context
   Implement <spec path> (<sections>) exactly; read it first. <1 line: pattern file to copy, if any>
   ## Read map                     ← when step 2 calls for one
   1. `<path>:<from>-<to>`: <what it is for>
   - helpers: `<source fn> (<file:line>)` → `<target fn> (<file:line>)`
   Read only these; open other files only if the map is wrong, and say so in RESULT.md.
   ## Files
   - may change: <paths>
   - may create: <paths, globs ok>
   ## Done when
   - `<test command>` passes, with tests for every behaviour the spec lists
   - <one more command if the change can break tests outside it, e.g. other packages' suites>
   ## Out of scope
   - anything the spec doesn't ask for
   ```
   Don't restate the spec: the worker reads it. Then
   `bash <this skill>/scripts/lean-run.sh start <run> T1 [T2 T3]`.
4. **Wait:** `bash <this skill>/scripts/lean-run.sh wait <run>` (Bash timeout 600000; it blocks
   ≤ 9 min). `running=1` → call it again. Nothing else in between.
5. **Decide** from the summary only:
   - `MERGED` → done.
   - `NEEDS-REVIEW` with a clear cause → append `## Notes from review` (one line each:
     `file:line — problem — fix`) to the task and `lean-run.sh start <run> <id> --continue`,
     then step 4. At most 2 send-backs per task.
   - Then, or when the cause is the spec, a merge conflict or the environment: fix it yourself
     in `.worktrees/<run>/<id>` (smallest change) and `lean-run.sh accept <run> <id>`.
   - `exit=4` (model server down) → stop and tell the user.
6. **Report** in ≤ 5 lines: what merged (sha), the suite on the base branch, anything open.

## Red flags
| If you notice… | Do this |
|---|---|
| Reading the diff or the code after `MERGED` | Don't; the checks passed |
| Restating the spec in a task file | Point at the spec's sections instead |
| A port or wiring task with no read map | Map it (step 2); the worker would spend its steps mapping |
| `status: in-progress`, or a step-cap stop | The task was too wide: split it or add a map, then send it back |
| A task that depends on another | Merge them into one task |
| Polling with `sleep`, `ls` or `cat` while workers run | Only `lean-run.sh wait` |
| Starting a subagent or another skill | Don't; this skill is the whole loop |
| A third send-back | Fix it yourself and `accept` |

## Done when
Every task is merged (or reported as blocked with its reason) and the base branch's tests pass.
