# Orchestration 0.7: script fixes from the 2026-11-29 retro

Source: `.claude-skills-work/orchestration-retro/2026-11-29-spec-failures.md` ("Proposed skill changes"
items 4 and 5). This plan covers only the script changes; the skill-text changes are a separate run.
Implementer: pi (trial of `"implementer": "pi"`). Tests: `scripts/tests/*.sh` (stubs, no model calls).

## Phase 1 (one phase, three tasks)

### T1 review-check.sh: qualified file-list entries
Task files may write `- may change (append only): tests/x.py`. review-check.sh only reads lines that
start exactly with `may change:` / `may create:`, so such files count as out of scope.
Accept an optional parenthesised qualifier between `may change`/`may create` and the colon; the files
on that line are allowed (the qualifier is for the reviewer, not enforced).
Tests in `scripts/tests/test_review_check.sh`: a file listed only on a `may change (append only):`
line is in scope; a file listed nowhere is still out of scope.

### T2 dispatch.sh: auto-continue once on an empty stop
The local model sometimes reads files and ends its turn with no edits and no RESULT.md (T3.5, run
2026-11-29-archive-export). After a run that exits 0 with no RESULT.md AND no change in the worktree
(`git status --porcelain` empty), dispatch runs the implementer once more in the same session with a
fixed nudge: "You ended your turn without changing any file or writing RESULT.md. Do the task now:
make the changes, run the test command, write RESULT.md." At most once per dispatch. Works for both
implementers (opencode: `--session <id>`; pi: `-c`). The final DISPATCH line reports the second run.
Tests in `scripts/tests/test_dispatch.sh` (stub opencode): empty first run → second run happens with
the nudge and result=yes; a first run that changed a file but wrote no RESULT.md → no second run.

### T3 dispatch.sh: worktrees with relative paths
Worktrees made inside a devcontainer store absolute container paths, so git on the host can't use
them. When git ≥ 2.48, create the worktree with `git worktree add --relative-paths`; older git: as now.
Test in `scripts/tests/test_dispatch.sh`: after a dispatch, the worktree's `.git` file holds a
relative `gitdir:` (skip that check, printing `skip`, when git < 2.48).
Depends on T2 (same file).
