# orchestration

Claude Code orchestrates and reviews; a worker on a local model (here qwen3.8-flash-next on atlas)
implements small, precise tasks, each in its own git worktree. The worker is **opencode**; researchers
may instead run on **pi** (`"implementer": "pi"` in `runs/config.json`). The format both sides share
is `contract.md`.

| Side | What | Where |
|---|---|---|
| Claude Code | `claude-orchestrate-development`, `claude-write-task`, `claude-dispatch`, `claude-review-merge`, `claude-orchestrate-research`, `claude-fix-dependabot` | `skills/` (this plugin) |
| Worker (opencode) | agent `implementer`; agent `researcher`; skills `worker-develop`, `worker-research` | `worker/` → copy `agent/` and `skills/` to `~/.config/opencode/` |
| Worker (pi, research only) | the researcher's rules and skill, loaded by `dispatch-research.sh`; permissions in `worker/pi-guard.ts`, helpers in `worker/pi.sh` | nothing to copy; pi needs only `~/.pi/agent/models.json` (provider `atlas`) |

Rules in one breath: tasks are small with an exact test command; the worker edits only the
listed files and never commits or pushes; Claude reruns the tests and reads the diff before
merging; code follows TDD, YAGNI and DRY; after three rejections Claude takes over using the cheapest
capable model (haiku → sonnet → opus); `concurrency` (default 3) runs tasks in parallel, each in its own
git worktree.

Install (Claude side): `/plugin install orchestrated-skills@simple-and-orchestrated-skills` once this marketplace is added.
In the homestack devcontainers both workers (opencode, pi + Node) are installed by the `devcontainer` repo.

**Requires opencode 2** (tested with 2.4.1, since 2026-11-24). The npm package `opencode-ai` still
installs 1.x; get v2 from `@opencode/cli` or the GitHub release tarballs. The dispatch scripts run
opencode inside the worktree (v2 has no `--dir`), and the agents use v2's native `permissions`
list: deny everything first, then allow only what each role needs, so tools added in later
opencode releases stay off until allowed. Also set `"automations": false` in `opencode.json`.

**pi** (tested with 1.7.0, 2026-11-29; research only since 0.11.0) has no permission rules:
`dispatch-research.sh` loads `worker/pi-guard.ts` (researcher rules) and runs pi with `--no-approve --no-extensions --no-skills`
plus only the role's skill, so nothing project-local loads. pi exits 0 even when the model server is
down; the dispatcher reads the error from its JSON log (exit 4 or 1).

**Editing the scripts during a run** is safe since 0.8.0: each script is one `{ … }` block that bash
parses completely before running, so a running dispatch keeps the version it started with. (Before,
an edit mid-run crashed live dispatchers with a syntax error.) New dispatches use the new file.

**Host without the toolchain:** set `exec_prefix` in `.orchestra/config.json` (e.g.
`"docker exec -i -u vscode -w /workspaces/app app-1 bash -lc"`); dispatch, review-check and the spec
writer's test run go through it. See `contract.md`.

## Changelog
- **0.17.0** (2027-01-01) — files a user attached to a chat (research-app): `run-research.sh solo` lists the ones in `RA_CHAT_FILES` in the task, and `pi-guard.ts` then opens only the run's folder and that one. `RA_NO_WEB=1` answers from them alone: the researcher gets no command tool, `start` and other implementers refuse.
- **0.16.0** (2027-01-01) — `run-research.sh solo <run> --from <earlier run>` gives the researcher the earlier report and asks for a complete new version of it (a follow-up "you missed X" had produced a separate report about X only).
- **0.15.2** (2026-12-31) — `dispatch-research.sh` takes the researchers' model from `RA_RESEARCH_MODEL` (set per turn by an app for its user, e.g. research-app's model setting) over `runs/config.json`.
- **0.15.1** (2026-12-29) — `run-research.sh`: a run name that is taken gets a clear "NOT STARTED" with a free name, and a report is published only once (the same question asked twice in a day had returned the first report as the new one).
- **0.15.0** (2026-12-29) — solo research: citation check (`check-cites.py`): quotes must stand on the page cited, percentages, decimals and big numbers on a page that was read; the rest goes back once, passage by passage, and what stays unconfirmed is listed under "Not verified".
- **0.14.1** (2026-12-29) — solo research: a table of 20+ rows whose row count differs from the total in the text (110 rows, "111, none omitted") goes back once for the missing rows; a difference that stays is stated under "Not verified".
- **0.14.0** (2026-12-29) — solo research in about 60 % of the time on everyday questions: the model thinks in round 1, round 4 and every 3rd after it, where it is asked what is still missing, and gathers without thinking in between (`solo_think_rounds`, default "4 3"); fewer rounds with more calls; `wait` reacts within 2 s. A table of 12+ rows with over a tenth of its cells empty goes back to research (twice at most). The table check leaves small tables and grids alone and reads links with brackets.
- **0.13.0** (2026-12-29) — solo research never fills a table from memory: pi-guard.ts saves every page read to `logs/pages/` and lists the files after pi summarises the session; `check-table.py` compares names, dates, identifiers and larger numbers in the tables with those pages, sends doubtful rows back once with what the pages say, and lists the rest under "Not verified" (a 111-row report had 26 invented drug names).
- **0.12.2** (2026-12-28) — run-research.sh: `wait` says that a solo researcher is alive and for how long (a chat took 25 quiet minutes for a stall, started a second run and answered from an old report), and a researcher that died ends the wait instead of `running=1` forever.
- **0.12.1** (2026-12-28) — solo reports longer than one reply are finished: `solo_max_tokens` (40,000) per reply, and a reply that still ends at the limit is continued in the same session and joined at the broken line (a 39,000-character report had ended mid-sentence).
- **0.12.0** (2026-12-28) — claude-orchestrate-research: `run-research.sh solo <run>` gives the whole brief to one pi researcher with a larger context window, whose last message is the report, and `publish` files it. On five table questions of 148–545 facts it took 20–38 min each and found all but 3 of 1,288 facts; splitting them had mostly run out of time. 90 min per sub-question, and a timed-out researcher reports what it found. pi-guard.ts: shell characters inside a quoted web address (`&`) are allowed.
- **0.11.1** (2026-12-13) — lean-run.sh: the detached runner starts in its own session (`setsid`) and records `lean.pid`; `wait` collects the run when the runner died without writing `lean.done` and no dispatch of the run is alive (2026-12-07: `wait` said running=1 forever and `lean.done` had to be touched by hand). New `scripts/tests/test_lean_run.sh`.
- **0.11.0** (2026-12-13) — From the books Go port (6 of 24 worker runs hit the 250-step cap; the mapped re-splits finished in 113–143 steps). claude-orchestrate-development and claude-write-task: a `## Read map` (files and line ranges in order, schemas, source → target helpers, "read only these") when the worker must read existing code; split tasks needing more than ~15 files read; the check covers what the change can break. worker-develop and the implementer agent: a stated budget, whole-file reads with the read tool (no `sed`/`cat` slices: every "truncated" read came from the model's own small `limit`), an early `status: in-progress` RESULT.md, the final one at four fifths of the budget, tests never write into the source tree; agent `steps` 80 → 250 (as deployed). claude-dispatch: the first message states the budget; a stop without a final RESULT.md (missing or `in-progress`) is continued once even when files changed; pi is no longer a development implementer (refused, exit 2): on a large task it was slower per turn than opencode and ran out of time. pi stays a researcher runtime; `pi-guard.ts` is researcher-only.
- **0.10.6** (2026-12-06) — claude-dispatch and claude-orchestrate-research: `context-check.sh` refuses (exit 2) a worker whose configured context window (opencode `limit.context`, pi `contextWindow`) is larger than one request's share on an LM Studio server (`context_length / parallel` from `/api/v1/models`), or that declares none: such a worker never compacts and overflows mid-task (262k declared, ~87k served with 3 slots). `DISPATCH_SKIP_CONTEXT_CHECK=1` skips it. The research dispatch tests use the shared slot folder `runs/.running` again.
- **0.10.5** (2026-12-04) — claude-orchestrate-research: the synthesis writes for a non-expert reader (everyday words, sentences of at most 25 words, likelihood words with numbers, full `https://` URLs in Sources); the orchestrator lists `runs/` before naming a run, and a refused run name says to write `brief.md` again with the write tool (apps track runs by that write).
- **0.10.4** (2026-12-03) — claude-orchestrate-research: researcher slots are shared by every run of a workspace (`runs/.running`) and a full house waits for a free slot (poll 10 s, up to `slot_wait_min`, default 30) instead of failing, so overlapping runs slow down instead of losing findings; `run-research.sh start` refuses a run name an earlier run already used (a second chat on the same question reused the first run's findings).
- **0.10.3** (2026-12-02) — fixes from building research-app's admin mode with the lean orchestrator (4 opencode tasks): `lean-run.sh` runs the post-merge `test_cmd` through `exec_prefix` (the host may lack the toolchain); `review-check.sh` no longer glob-expands the allowed patterns against existing files (a new file under `may create: dir/*.go` was reported out of scope); `dispatch.sh` retries once in a fresh session in the same worktree when a resumed session exceeds the model's context; `dispatch-research.sh` takes the researcher runtime from `RA_RESEARCH_IMPLEMENTER` (an app's setting for all its users) over `runs/config.json`.
- **0.10.2** (2026-12-02) — claude-orchestrate-research: `brief.md` written with the Write tool and the report published as an unchanged copy of `report.md` (frontmatter added there first), so apps that track runs and reports by those writes (the research app's archive/delete) see them again.
- **0.10.1** (2026-12-02) — claude-orchestrate-research: a final local run drafts `report.md` from the findings (`synthesis-task.md`); Claude checks and edits the draft instead of reading every findings file and writing the report.
- **0.10.0** (2026-12-02) — lean orchestrators. The live e2e eval showed 0.9.3 costing 2–10× more Claude than the simple skills. claude-orchestrate-development: ≤ 3 task files pointing at the spec, `scripts/lean-run.sh` dispatches, checks, merges and summarises; no plan gate, board, subagents or diff reading on green. claude-orchestrate-research: 2–4 sub-questions, `scripts/run-research.sh`, no per-claim re-fetching. Now −25 to −47 % Claude vs the simple skills, same results ([validation](../../docs/validation-2026-12-02-e2e.md)). claude-write-task, claude-dispatch and claude-review-merge remain for manual use.
- **0.9.3** (2026-12-01) — worker-develop: run the task's test command exactly as written (no added env vars, other interpreter or flags); a variant that passes means `blocked`. Eval case 5 (pytest missing): 6/6 runs vs 1/4 before (opencode and pi); all develop cases 30/34 (opencode, one stalled run, passes on rerun) and 34/34 (pi).
- **0.9.2** (2026-12-01) — default `concurrency` 3: atlas serves 3 slots (measured in `contract.md`).
- **0.9.1** (2026-12-01) — repo and marketplace renamed to `simple-and-orchestrated-skills`; no behaviour change.
- **0.9.0** (2026-11-30) — renamed from `orchestration` to `orchestrated-skills` (folder `plugins/orchestrated-skills`, repo `simple-and-orchestrated-skills`); no behaviour change.
- **0.8.1** (2026-11-30) — terser researcher findings (≤ 8 one-line claims, ≤ 20-word quotes, dates
  only in Sources): Claude reads ≈1,070 instead of ≈1,750 tokens per findings file (worker-research
  eval 0.89 vs 0.94 earlier, misses mostly old ones); `claude-write-task` keeps the adversarial test
  list when it sends a design back and names the exact real-tool test command (cases 6–7: 8/8 vs 6/8);
  `abeval.py run --cases` keeps the other cases of an existing run.
- **0.8.0** (2026-11-30) — retro of the 2026-11-29 archive-export run: `claude-write-task` adds
  Verified assumptions (spike in the target image), a Threat model for security tasks, check-then-act
  and error-message rules; `claude-review-merge` adds an adversarial pass, runs skipped real-tool tests,
  `git add -A` before commit, `DESIGN` after two same-class rejections; `exec_prefix`; slot pid files
  with a heartbeat (no deleting live slots from another namespace); scripts parse fully before
  running (safe to edit mid-run); the researcher is nudged once when its reply isn't findings;
  research tasks sized to `task_timeout_min`, smaller fetches; `review-check.sh` flags skipped tests.
- **0.7.0** (2026-11-29) — pi as an alternative worker; `worker/` (was `opencode/`); no installs by
  the implementer; empty-stop auto-continue; `--relative-paths` worktrees; "may change (append only)".
