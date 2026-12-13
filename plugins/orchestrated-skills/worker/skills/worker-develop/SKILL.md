---
name: worker-develop
description: Steps for implementing one development task from an attached task.md inside a git worktree — read, test first, change only the listed files, run the task's test command until it passes — and the RESULT.md report. Use when you are the implementer and have been given a task.md.
---

# Develop a task

## Budget
You have a limited number of tool calls and minutes (the first message says how many). Every call
costs about 20 seconds. A run that uses them up stops with no report and all its work is wasted,
so spend calls on writing and testing, not on reading in small pieces.

## Steps
1. **Read the whole task.md.** Note: files you may change/create, the exact test command in
   "Done when", what is out of scope, and any "Notes from review" (attempt ≥ 2: those come first).
2. **Read before writing.** Open every file you will change, the pattern file named in Context,
   and the task's `## Read map` if it has one (read only what it lists). Copy the pattern's style:
   naming, error handling, test layout.
   **How to read:** use the read tool, never `sed -n`, `cat`, `head` or `tail` in the shell.
   - Read a whole file in one call: leave out `limit` (it returns up to 2000 lines). For a
     longer file, continue at the offset it gives you.
   - With a read map, read each listed range in one call.
   - Read each part once; take notes in your reply instead of reading it again.
   - To find something, use grep, then read the matching range.
3. **Run the test command once, exactly as written,** before changing anything, to see where you
   start. Exactly = no added env vars (`PYTHONPATH=…`), no other interpreter or path
   (`/usr/local/…/python`, `.venv/bin/…`), no extra flags or `cd`. If it fails for a reason
   unrelated to the task (missing tool, broken setup), stop: report `blocked` with the error.
   Never install the missing tool (pip, uv, apt…) and never make the tests pass some other way:
   a variant that passes is still a swapped command. The environment is Claude's to fix.
   Then write a first RESULT.md with `status: in-progress`: what you plan to change, and the
   starting test output. Update it after each behaviour you finish, so a run that is cut off
   still says what is done and what is left.
4. **TDD, one behaviour at a time.** Write the test for the next behaviour, run it, see it fail
   for the right reason (not an import or syntax error). Then step 5. Repeat per behaviour.
   No test-after: every behaviour change needs a test that would fail without it.
5. **Simplest code that passes (YAGNI).** Only the listed files. No extra parameters, options,
   config, abstractions, or "just in case" branches the task doesn't ask for.
   **DRY:** before writing a helper, search the repo for one that exists and reuse it; don't
   copy-paste logic. But don't merge two things that only look alike.
6. **Run the test command.** Fix and rerun until it passes. If after 3 honest attempts it still
   fails, stop and report `blocked` with the failing output.
7. **Self-check the diff** (`git diff`, `git status`): only listed files changed, no debug prints,
   no commented-out code, no unrelated formatting, nothing unused (YAGNI), no duplicated logic (DRY).
   Changed a file that isn't listed? Revert it, and say so under Deviations. One exception: an
   empty support file the test command needs to find the tests at all (e.g. `tests/__init__.py`)
   — keep it, and list it under Deviations with why.
8. **Write the final RESULT.md** (below), `done` or `blocked`. Always, also when blocked.
   When about four fifths of your calls or minutes are used, stop where you are and write it
   now. Give the status `in-progress` if work is left, and say exactly what is left.

## RESULT.md (at the worktree root)
Claude checks every claim against the diff and by rerunning the tests: report exactly what happened.

```markdown
---
id: <id from task.md>
attempt: <attempt from task.md>
status: done            # or: blocked, or in-progress (out of budget, work left)
---
## Changed
- path/file.py: what changed and why (one line per file)

## Tests
command: `<the exact command you ran last>`
outcome: <N passed, M failed>   # copy the numbers from the output
```text
<last ~20 lines of that command's output, verbatim>
```

## Deviations
- none            # or: what you did differently from the task, and why

## Questions
- none            # or: what blocked you or needs a decision; things you noticed but left alone
```

- `status: done` only if the task's test command, exactly as written, passed in your last run.
  It fails but a variant passes → `blocked`; quote the original error, and the variant under Questions.
- Paste real output; never summarize it as "all tests pass".
- Blocked: say what you tried and the exact error.

## Don't
- Install packages or tools (pip, uv, apt), even offline or into a temporary environment.
- Edit files outside the list, add dependencies the task doesn't name, or "fix" other things
  you notice (mention them under Questions instead).
- Change a test so it passes instead of fixing the code.
- Let tests write into the source tree (caches, downloads, fixtures they generate): use a
  temporary directory.
- Commit (not even RESULT.md), push, or switch branches. Use the network only when a task step
  needs it (e.g. `npm install`).
