---
name: claude-write-task
description: Writes one implementation task for a less capable implementer model as a precise task.md (goal, allowed files, steps, exact test command, out of scope). Use when handing a single coding task to opencode or another implementer, or when orchestrate needs the next task written.
---

# Write a task spec

The implementer is a smaller local model: good at **narrow, explicit** tasks, poor at vague or
wide ones. The spec is its whole world; what you leave out, it guesses. The format is below (no
need to open `contract.md`).

## Scope
DOES: write or revise ONE `.orchestra/<run>/tasks/<id>.task.md`.
Does NOT: split the plan (→ `claude-orchestrate-development`), run anything (→ `claude-dispatch`),
write the code.

## Steps
1. **Read the code first:** open the files the task touches and the closest existing pattern
   (similar endpoint, test, component) before writing anything; note its `file:line`. If they
   don't exist, say what you looked for, and never invent a pattern's location.
2. **Pin the files** it may change/create; everything else is forbidden. More than ~5 → too big:
   tell the orchestrator to split it.
   **Map what it must read.** The worker has a fixed step budget (~20 s each). Left to map
   unfamiliar code itself, it spends most of its steps reading, and runs out before it reports:
   every port task that spanned many files hit a 250-step cap, while the mapped re-splits
   finished in 113–143 steps. When the task depends on existing code beyond the files it
   changes, write a `## Read map` with:
   - the files and line ranges to read, in order;
   - short schemas or types pasted in;
   - source → target for every helper to reuse or translate.

   End the map with "read only these; open other files only if the map is wrong, and say so in
   RESULT.md". More than ~15 files to read → too wide: tell the orchestrator to split it.
3. **Pin the check:** the exact test command (run it once: it should fail or not exist yet, and
   not fail for unrelated reasons; with `exec_prefix` in `.orchestra/config.json` run it as
   `<exec_prefix> '<command>'`). New tests → name the cases (happy path, the edge, the error).
   The check must cover what the change can break, not only the new code. If other packages'
   tests depend on the changed code, add their command too. (A gate that ran only the new
   package missed that housekeeping tests needed scan and upload.)
4. **Steps:** short imperatives, test-first ("add test X, see it fail, then implement"); exact
   names, routes, fields, signatures; existing helpers to reuse (DRY); only what's needed (YAGNI).
   **Don't copy the plan:** if a committed plan spells out the design, types or test cases, write
   `read docs/plans/<file>.md, section "<heading>"` and add only what it leaves open. Aim for a
   spec well under the size of the code.
5. **Version bumps:** before writing steps, look up each new version's requirements (npm
   `npm view <pkg>@<ver> peerDependencies engines`; Python `requires-python` + pins on PyPI).
   Unmet ones are part of this task or an earlier one: peers that must move (vitest 5 → vite ≥ 6)
   and the runtime wherever pinned (CI `node-version`/`python-version`, Dockerfile `FROM`,
   `.nvmrc`/`.python-version`, devcontainer). Put them in Context.
6. **Verify assumptions:** any tool, flag, library option or platform behaviour the codebase
   doesn't already exercise gets a one-command spike **in the target image** (the devcontainer or
   a throwaway `docker run` of the Dockerfile's base); paste command + short output under
   `## Verified assumptions`. Can't run it → write `UNVERIFIED: <assumption>` there and tell the
   orchestrator the first task must be the spike. (Ubuntu's apt pandoc with `--sandbox` can't
   write .docx at all; three tasks were built on it.) A "skip if the tool is missing" test is not
   proof: under Done when, give the exact command that runs the real-tool test where the tool
   exists (e.g. `docker run --rm -v "$PWD":/src -w /src <image> pytest -k real_pandoc`, or
   `<exec_prefix> '<cmd>'` after the image change), for review to run.
7. **Threat model** — required when the board marks the task `review: opus`, or it deletes data,
   decides authorization/ownership, parses untrusted input or crosses a trust boundary. Write
   `## Threat model` with:
   - **Who controls the input** (user, the model writing shell commands, another tenant) and what
     a wrong answer costs (data loss, leak); **the safe direction** (e.g. under-claim, deny).
   - **Fail closed:** every error, unknown, unreadable or oversized input → the safe direction;
     list which errors (read errors, truncation, odd file types, symlinks) and what each returns.
   - **No heuristics:** never decide from parsing shell commands or free text; use structured
     data (tool inputs, IDs, exact content). If that isn't possible, send the design back to the
     orchestrator instead of writing the spec — and still list the adversarial tests (below) in
     your reply, so the redesign is measured against them.
   - **Reused helpers:** check each one for silent truncation, skipped errors or caps fine for
     display but wrong here (a 8 MiB line cap dropped records without an error).
   - **Adversarial tests** the implementer must add: the inputs that try to make it go the unsafe
     way (path tricks, symlinks, empty/duplicate content, huge records, unreadable files).
8. **Standing rules** (put them in Steps when they apply):
   - **Check-then-act** (read state, then write; 0-rows-updated then re-read): say what each
     branch returns if the state changes in between; an unexpected state is an error, never
     success.
   - **Errors that reach a user** (HTTP responses, UI): fixed messages to the user, details to
     logs; add a test that an upstream secret string doesn't appear in the response.
9. **Out of scope:** the tempting extras (refactors, renames, new deps, formatting other files).
10. **Attempt ≥ 2:** keep everything, bump `attempt`, add `## Notes from review`, one line per
   problem: `file:line — what is wrong — what to do instead`. Notes show the **same class** of
   problem as a previous round (e.g. another over-claim) → don't patch the steps again: reply
   `BLOCKED: design — <class>` so the orchestrator rethinks the design.
11. Save; note the path in `board.md`. As the orchestrator's subagent, reply with the path only
   (or `BLOCKED: <reason>`).

## Format
```markdown
---
id: T3
run: 2026-11-21-csv-export
depends_on: [T1]      # [] if none
attempt: 1
---
# <one-line goal>
## Context
2–6 lines: why, where it fits, the pattern to copy (file:line), version requirements.
## Read map                      ← when step 2 calls for one
1. `path/x.py:40-120`: what it is for
- helpers: `fn_a` (x.py:40) → `FnA` (x.go:12)
Read only these; open other files only if the map is wrong, and say so in RESULT.md.
## Files
- may change: path/a.py, path/test_a.py
- may create: path/b.py
- must NOT touch: everything else (and never .orchestra/, .git/)
## Steps
1. …
## Verified assumptions          ← only when step 6 applies
- `<command>` → <short output>
## Threat model                  ← only when step 7 applies
…
## Done when
- `<exact test command>` passes      ← first backticked text here = the command review runs
- <observable behaviour>
## Out of scope
- …
```

## Red flags
| If you notice… | Do this |
|---|---|
| "Improve", "clean up", "as needed", "etc." anywhere (incl. run slug, title) | Replace with the concrete change |
| A vague request ("clean up X") | Don't write it: ask what to change, or say it must be split |
| No exact test command | Add one; a task without a check can't be reviewed |
| Steps run a test command different from the one under Done when (e.g. `-race` only in Steps) | Use the same command, flags included: review runs only Done when's |
| Long *why*, little *what* | Cut Context to 2–6 lines |
| The worker must read code you haven't mapped | Add the read map (step 2) |
| A new dependency | Name it yourself, or keep it out of scope |
| A version bump with no requirements checked | Check peers/engines; CI and Dockerfile pins are part of it |
| Secrets, deploy, infra, live-data migrations | Mark the task for Claude, not the worker |
| A tool/flag chosen from memory ("pandoc --sandbox works") | Spike it in the target image first (step 6) |
| A delete/auth decision inferred from shell commands or free text | Structured evidence only; else send the design back |
| An error path that "falls through" to success or skips the item | Fail closed: say the safe result for each error |
| `BLOCKED: design` with no test list | Add the adversarial tests the new design must pass |
| "Run the real test in the container" with no command | Write the exact command (image, mount, test selector) |

## Done when
The task file follows the format, lists files + one runnable test command, and a reader with no
other context could do it.
