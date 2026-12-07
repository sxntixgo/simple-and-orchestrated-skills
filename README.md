# simple-and-orchestrated-skills

Claude Code plugins, each skill small, self-contained and measured:

| Plugin | What it is |
|---|---|
| **simple-skills** (4.0.1) | 7 single-context skills: design, plan, build (TDD), debug, review, research, skill feedback |
| **orchestrated-skills** (0.10.6) | Claude plans, reviews and merges; a local-model worker ([opencode](https://opencode.ai) or [pi](https://github.com/earendil-works/pi)) implements small tasks in git worktrees (also research and Dependabot fixes) |
| **skill-authoring** (0.3.1) | `skill-creator` and `skill-reviewer`: write lean skills and prove they help |

Every skill is:

- **Self-contained and token-frugal** — one page that holds only the process the model
  wouldn't follow on its own; every extra file read is a turn that re-reads the whole context.
- **Checkpointed** — multi-step skills write their progress to disk, so work can resume.
- **Guarded** — explicit scope, steps, stop points only where they protect something, red flags.
- **Eval-backed** — each skill ships `evals/evals.json`; it stays only if a measured comparison
  shows it helps (see [Evaluation results](#evaluation-results)).

## Install

```bash
/plugin marketplace add sxntixgo/simple-and-orchestrated-skills
/plugin install simple-skills@simple-and-orchestrated-skills
/plugin install orchestrated-skills@simple-and-orchestrated-skills   # optional: Claude + opencode/pi
/plugin install skill-authoring@simple-and-orchestrated-skills       # optional: to write skills
```

Run `/reload-plugins` afterwards. Skills are namespaced, e.g. `simple-skills:code-review`.
Coming from the old names (marketplace `frugal-skills` or `frugal-skills-and-orchestration`; plugins `frugal-skills`, `orchestration`): uninstall those plugins and remove
the old marketplace first, or every skill shows up twice.

**Simple or orchestrated?** Simple skills run in Claude's own context and need nothing else. The
orchestrated ones hand the reading and writing to a local model (opencode or pi) and need that
setup; Claude only splits the work, handles failures and edits the result. Measured live
(2026-12-02, [validation](./docs/validation-2026-12-02-e2e.md)): the orchestrated skills use
**25–47 % fewer Claude tokens** for the same results but take **6–10× longer**. Pick simple when
you're waiting on the result, orchestrated when Claude usage is the limit. writing-plans and
the other process skills stay simple-only.

## simple-skills

| Skill | Use it when… |
|-------|--------------|
| `brainstorming` | turning a vague idea into a validated design through dialogue |
| `writing-plans` | turning a spec/design into a phased, verifiable implementation plan |
| `software-development` | building backend/frontend software (TDD + DRY/YAGNI/KISS), one planned phase (honoring per-task models), or adding tests |
| `debugging` | diagnosing a bug before fixing: reproduce, isolate, verify the cause, fix, confirm |
| `code-review` | reviewing code for correctness, security and quality |
| `online-research` | web research with independent, cited sources |
| `skill-feedback` | a skill failed: write a structured note (evidence, cause, proposed change, eval case) for its next upgrade |

## orchestrated-skills

Claude Code orchestrates and reviews; opencode or pi on a local model implements. See
[`plugins/orchestrated-skills/README.md`](./plugins/orchestrated-skills/README.md). The dispatch scripts check
the model server only when `ORCHESTRA_LLM_URL` (and optionally `ORCHESTRA_LLM_TOKEN_FILE`) is set.

| Skill | Role |
|---|---|
| `claude-orchestrate-development` | lean: 1–3 task files pointing at the spec; `lean-run.sh` dispatches, checks and merges; Claude acts only on failures |
| `claude-write-task` | one precise task spec for the implementer |
| `claude-dispatch` | run one task with the worker (opencode or pi) in its own worktree |
| `claude-review-merge` | check scope, tests and lint, then merge, send back or take over |
| `claude-orchestrate-research` | lean: 2–4 sub-questions; `run-research.sh` runs the local researchers and has them draft the report; Claude checks and edits it |
| `claude-fix-dependabot` | triage Dependabot alerts and fix them through the same loop |

## skill-authoring: adding or upgrading a skill

`skill-creator` writes or edits a skill; `skill-reviewer` judges it. Every skill follows the
8 authoring rules in [`CLAUDE.md`](./CLAUDE.md): frontmatter with a concrete trigger,
self-contained, progressive disclosure, token-frugal (one context, no mandatory subagents),
imperative, checkpointed to disk, guardrails (scope, steps, stop points, red flags), eval-backed.

1. **Feedback first.** When a skill fails, `skill-feedback` writes a note to
   `.claude-skills-work/skill-feedback/<skill>/` (evidence, cause, proposed change, eval case).
2. **Build.** `skill-creator` drafts the change (it reads the skill's open notes), adds 3–5 eval
   cases plus one per resolved note, and runs `check_skill.py`.
3. **Measure.** `skill-reviewer` scores the rules, then (after your OK) runs
   `scripts/evals/abeval.py`: with vs without the skill, or the new vs the previous version, graded
   blind. A skill stays only if it measurably helps; a change ships only if it doesn't regress.
4. **Release.** Bump the plugin version in its `plugin.json` and `.claude-plugin/marketplace.json`
   (CI checks they match) and add a changelog line.

## Evaluation results

Every number comes from `scripts/evals/abeval.py`: each case runs in a fresh isolated
`claude -p --safe-mode` (Opus), once with and once without the skill (or against the previous
version, or another skill); a blind judge grades each answer against objective assertions and
must quote evidence. The worker skills run for real on the local model (`oceval.py`), graded
by the same judge. Raw answers, gradings and timings are in [`docs/evals/`](./docs/evals/).

| Round | Result | Report |
|---|---|---|
| Live end-to-end, simple vs orchestrated, before/after trimming (2026-12-02) | 0.9.3 orchestrators cost **2–10× more Claude** than the simple skills; trimmed 0.10.1 cost **−25 to −37 %** (development) / **−43 to −47 %** (research) less, all 33 runs pass every check (hidden tests, blind judge); 6–10× longer | [validation-2026-12-02-e2e](./docs/validation-2026-12-02-e2e.md) |
| atlas 2 → 3 slots, opencode vs pi (2026-12-01) | total output **+24–28 %** (develop) / **+14–16 %** (research), each run −15 %, same pass rates; opencode ≈ pi in quality, pi uses more local tokens | [validation-2026-12-01](./docs/validation-2026-12-01.md) |
| Restructure + `skill-feedback` (2026-11-30) | skill-feedback **14/14 vs 5/14** with no skill; skill-creator 17/17 vs 16/17 and skill-reviewer 13/13 vs 13/13 against the previous version (they now read feedback notes); simple skills vs closest orchestrated skill +0.15 to +0.36 | — |
| Token cut, all 15 Claude-side skills (2026-11-23) | 228/256 → **250/256** assertions, **−23 %** tokens per run (−35 to −46 % where a reference file was read) | [validation-2026-11-23](./docs/validation-2026-11-23.md) |
| Consolidation (2026-11-23) | security-review **0.00** vs no skill (twice) and writing-tests +0.08 → folded; merged code-review 33/33, software-development 41/42 | same, Round 3 |
| Skill authoring vs CLAUDE.md and Anthropic's skill-creator (2026-11-24) | skill-reviewer **+0.40** / **+0.38**; rewritten skill-creator 17/17 vs 13/17, and the skills it writes score 19/19 on held-out cases with the smallest pages | [validation-2026-11-24](./docs/validation-2026-11-24.md) |
| opencode skills, real runs on the local model (2026-11-24) | worker-develop **33/34 vs 28/34** (−14 % Claude tokens to review); worker-research **44/47 vs 16/47** (+0.74k Claude tokens per sub-question); local-model tokens are free | [validation-2026-11-24](./docs/validation-2026-11-24.md#opencode-skills-first-real-measurement-opencode-241) |
| First baselines (2026-07-11) | process skills help (+0.19 to +0.73); knowledge-restating skills don't | [validation-2026-07-11](./docs/validation-2026-07-11.md) |

The main lesson: a skill earns its tokens by encoding a **process** the model doesn't already
follow (stop points, ordering, formats, the mistakes it really makes), not by restating
knowledge. Rerun or extend the evals with [`scripts/evals/README.md`](./scripts/evals/README.md).

## Developing / contributing

```bash
claude --plugin-dir .                      # load this repo as a live plugin
/reload-plugins                            # after editing a skill
claude plugin validate .                   # check the manifests
python3 plugins/skill-authoring/skills/skill-creator/scripts/check_skill.py <skill dir>
for t in scripts/tests/*.sh; do bash "$t"; done
bash scripts/ci.sh                         # everything CI runs (no model calls)
```

See [`CLAUDE.md`](./CLAUDE.md) for the authoring rules and the eval workflow, and
[`plan.md`](./plan.md) for the history.

## License

[MIT](./LICENSE)
