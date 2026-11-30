# orchestration

Claude Code orchestrates and reviews; a worker on a local model (here qwen3.8-flash-next on atlas)
implements small, precise tasks, each in its own git worktree. The worker is **opencode** (default)
or **pi** (`"implementer": "pi"` in `.orchestra/config.json` / `runs/config.json`). The format both sides share
is `contract.md`.

| Side | What | Where |
|---|---|---|
| Claude Code | `claude-orchestrate-development`, `claude-write-task`, `claude-dispatch`, `claude-review-merge`, `claude-orchestrate-research`, `claude-fix-dependabot` | `skills/` (this plugin) |
| Worker (opencode) | agent `implementer`; agent `researcher`; skills `worker-develop`, `worker-research` | `worker/` → copy `agent/` and `skills/` to `~/.config/opencode/` |
| Worker (pi) | the same agents' rules and skills, loaded by the dispatchers; permissions in `worker/pi-guard.ts`, helpers in `worker/pi.sh` | nothing to copy; pi needs only `~/.pi/agent/models.json` (provider `atlas`) |

Rules in one breath: tasks are small with an exact test command; the worker edits only the
listed files and never commits or pushes; Claude reruns the tests and reads the diff before
merging; code follows TDD, YAGNI and DRY; after three rejections Claude takes over using the cheapest
capable model (haiku → sonnet → opus); `concurrency` (default 2) runs tasks in parallel, each in its own
git worktree.

Install (Claude side): `/plugin install orchestration@frugal-skills` once this marketplace is added.
In the homestack devcontainers both workers (opencode, pi + Node) are installed by the `devcontainer` repo.

**Requires opencode 2** (tested with 2.4.1, since 2026-11-24). The npm package `opencode-ai` still
installs 1.x; get v2 from `@opencode/cli` or the GitHub release tarballs. The dispatch scripts run
opencode inside the worktree (v2 has no `--dir`), and the agents use v2's native `permissions`
list: deny everything first, then allow only what each role needs, so tools added in later
opencode releases stay off until allowed. Also set `"automations": false` in `opencode.json`.

**pi** (tested with 1.7.0, 2026-11-29) has no permission rules: the dispatchers load `worker/pi-guard.ts`
(`ORCHESTRA_PI_ROLE` implementer or researcher) and run pi with `--no-approve --no-extensions --no-skills`
plus only the role's skill, so nothing project-local loads. pi exits 0 even when the model server is
down; the dispatchers read the error from its JSON log (exit 4 or 1).
