---
name: claude-orchestrate-development
description: Builds a written spec or plan with a local-model worker (opencode or pi) while Claude spends as few tokens as possible — Claude writes 1–3 short task files, one script dispatches, checks, merges and reports in a few lines. Use when the user asks to orchestrate, delegate to opencode/pi or the local model, or build a spec cheaply in Claude tokens.
---

# Orchestrate development (lean)

Claude's cost is turns × context, so: few turns, small outputs. The worker reads the spec and
writes the code and tests; a script checks and merges. Claude decides only when a check fails.
Target: ≤ 6 turns for a whole spec. No subagents, no other skills, no board.

## Scope
DOES: split a spec into ≤ 3 independent tasks, run them through `scripts/lean-run.sh`, handle
failures, report. Implementer = `.orchestra/config.json` `implementer` (opencode default, or pi).
Does NOT: design (no spec or vague → say so and stop: write one first); read the worker's diff
when the checks are green; review style; push.

## Steps (the task files and `.orchestra/<run>/` are the checkpoint)
1. **Read the spec** and the repo's test command (`CLAUDE.md`), in one batch. Run =
   `YYYY-MM-DD-<slug>`.
2. **Split** only into independent parts with disjoint files, at most `concurrency` (3); one task
   is the default. Never a chain: dependent parts go in one task.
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
   ## Files
   - may change: <paths>
   - may create: <paths, globs ok>
   ## Done when
   - `<test command>` passes, with tests for every behaviour the spec lists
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
| A task that depends on another | Merge them into one task |
| Polling with `sleep`, `ls` or `cat` while workers run | Only `lean-run.sh wait` |
| Starting a subagent or another skill | Don't; this skill is the whole loop |
| A third send-back | Fix it yourself and `accept` |

## Done when
Every task is merged (or reported as blocked with its reason) and the base branch's tests pass.
