---
name: claude-dispatch
description: Sends one written task.md to the implementer (opencode or pi, on a local model) in its own git worktree, in the background, and collects its result. Use when an orchestration task is ready to run, or a reviewed task must go back to opencode with review notes.
---

# Dispatch to the implementer

Runs `scripts/dispatch.sh` (in this skill's base directory). Everything you need is on this
page: don't open the script or `contract.md`.

The implementer is opencode unless `.orchestra/config.json` sets `"implementer": "pi"`. Then pi
runs with the same rules (system prompt), the `worker-develop` skill and `worker/pi-guard.ts`
(blocks commits, branch changes, installs, network, containers, writes outside the worktree).
Everything below applies to both; pi exits 0 even on model errors, so the script reads them from
its log and reports 4 or 1 itself.

With `exec_prefix` in `.orchestra/config.json` (host without the toolchain) the script re-runs
itself through it (e.g. inside the devcontainer); run it on the host as usual. `log=` is a host path.

## Scope
DOES: start one implementer run per task, in `.worktrees/<run>/<id>` on branch `orchestra/<run>/<id>`,
within `concurrency`; resume the same implementer session on a send-back; report how it ended.
Does NOT: write the task (→ `claude-write-task`), judge or merge the result (→ `claude-review-merge`).

## Steps
1. **Preconditions.** The task file exists; its `depends_on` are merged into `base_branch`; no
   task still dispatched owns any of its files. Otherwise don't dispatch.
2. **Start it in the background** (Bash `run_in_background: true`; runs take minutes):
   first attempt `bash <skill-dir>/scripts/dispatch.sh <run> <id>`; send-back
   `bash <skill-dir>/scripts/dispatch.sh <run> <id> --continue` (same worktree, same implementer
   session; never a new worktree). Mark the task `dispatched` (attempt n, start time) in `board.md`.
3. **While it runs,** do other orchestration work. Don't poll; the exit notifies you.
4. **Read only the last line** `DISPATCH <id> exit=<rc> result=<yes|no> log=<path|->`:
   | Outcome | Meaning → next |
   |---|---|
   | exit=0, result=yes | finished → `claude-review-merge` |
   | exit=0, result=no | no RESULT.md, although a run that changed nothing was already nudged once automatically → check the log tail, send back once with "write RESULT.md" |
   | exit=2 | setup error (missing task, worktree exists/missing, or the implementer's context window is larger than the server gives one request: stderr says the number to set) → fix it, redispatch |
   | exit=3 | no free slot → wait for a running task, retry |
   | exit=4 | **the model server (LLM endpoint) is unreachable** or refuses (bad token, unknown model) → pause all dispatching, check the server / ops status, tell the user; don't retry in a loop |
   | exit=124 | timeout → read the log tail; split the task or take it over |
   | exit=125 | stalled and already retried → check the model server before one more try; else pause and tell the user |
   | other | the implementer's own error (pi: 1 = a model error in its log, e.g. context too long) → `tail -50 <log>`; fix setup, split the task or take over |
   Log the outcome in `board.md`.

## Red flags
| If you notice… | Do this |
|---|---|
| dispatch.sh in the foreground | Background it |
| More runs than `concurrency` | The script refuses (exit 3); respect it |
| Editing a worktree while the implementer runs there | Wait for the exit |
| Reading the whole JSONL log | `tail`/`grep` it |
| A new worktree for a send-back | `--continue` |

## Done when
The run exited, its outcome is in `board.md`, and the next step (review, retry, takeover) is chosen.
