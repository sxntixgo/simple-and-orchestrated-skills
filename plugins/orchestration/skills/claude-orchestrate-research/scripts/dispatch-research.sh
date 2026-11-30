#!/usr/bin/env bash
# dispatch-research.sh — run ONE research sub-question with a researcher: opencode, or pi when
# runs/config.json sets "implementer": "pi".
#
#   dispatch-research.sh <run> <id>              first attempt
#   dispatch-research.sh <run> <id> --continue   re-dispatch with review notes (same session)
#
# Run inside the research workspace (repo root or below), in the background.
# Reads runs/<run>/tasks/<id>.md; writes the researcher's final answer to runs/<run>/findings/<id>.md.
# The researcher can't write files: its last message IS the findings.
# Last line: DISPATCH <id> exit=<rc> findings=<yes|no> log=<path>
# Exit: 0 finished, 2 usage/setup, 3 no free slot, 4 llm unreachable, 124 timeout, other = the researcher's.
# Every exit prints the DISPATCH line (also early ones: setup error 2, no slot 3, endpoint down 4).
set -uo pipefail
# The plugin's files (pi's guard, the researcher prompt and skill); piped in, the devcontainers' mount.
plugin="${ORCHESTRA_PLUGIN_DIR:-}"
if [[ -z "$plugin" && -f "${BASH_SOURCE[0]:-}" ]]; then plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"; fi
plugin="${plugin:-/opt/skills/plugins/orchestration}"
run="${1:-}"; id="${2:-}"; mode="${3:-}"
die() { echo "$2" >&2; echo "DISPATCH ${id:--} exit=$1 findings=no log=-"; exit "$1"; }
[[ -n "$run" && -n "$id" ]] || die 2 "usage: dispatch-research.sh <run> <id> [--continue]"
root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; cd "$root"
dir="runs/$run"; task="$root/$dir/tasks/$id.md"
[[ -f "$task" ]] || die 2 "missing $task"
mkdir -p "$dir/logs" "$dir/findings" "$dir/running"

cfg="runs/config.json"
conf() { [[ -f "$cfg" ]] && jq -r --arg k "$1" '.[$k] // empty' "$cfg" 2>/dev/null; }
model="$(conf model)";                 model="${model:-atlas/qwen3.8-flash-next}"
concurrency="$(conf concurrency)";     concurrency="${concurrency:-3}"
timeout_min="$(conf task_timeout_min)"; timeout_min="${timeout_min:-25}"
implementer="$(conf implementer)";     implementer="${implementer:-opencode}"
case "$implementer" in
  opencode) ;;
  pi) for f in worker/pi.sh worker/pi-guard.ts worker/agent/researcher.md worker/skills/worker-research/SKILL.md; do
        [[ -f "$plugin/$f" ]] || die 2 "implementer pi: missing $plugin/$f (set ORCHESTRA_PLUGIN_DIR)"
      done
      source "$plugin/worker/pi.sh"
      pi_find || die 2 "implementer pi: pi not found"
      export ORCHESTRA_PI_ROLE=researcher ;;
  *) die 2 "unknown implementer '$implementer' (opencode or pi)" ;;
esac

alive=0
for p in "$dir"/running/*.pid; do
  [[ -e "$p" ]] || continue
  if kill -0 "$(cat "$p")" 2>/dev/null; then alive=$((alive + 1)); else rm -f "$p"; fi
done
(( alive < concurrency )) || die 3 "no free slot ($alive running, concurrency $concurrency)"

# Endpoint up? Only when the model server is configured (the private devcontainers set both):
#   ORCHESTRA_LLM_URL         OpenAI-compatible base URL, e.g. http://localhost:1234/v1
#   ORCHESTRA_LLM_TOKEN_FILE  optional file holding its bearer token
if [[ -n "${ORCHESTRA_LLM_URL:-}" ]]; then
  auth=(); tok="${ORCHESTRA_LLM_TOKEN_FILE:-}"
  [[ -n "$tok" && -r "$tok" ]] && auth=(-H "Authorization: Bearer $(cat "$tok")")
  code=$(curl -s -o /dev/null -m 15 -w '%{http_code}' ${auth[@]+"${auth[@]}"} "${ORCHESTRA_LLM_URL%/}/models")
  [[ "$code" == 200 ]] || die 4 "model server answered $code"
  # Also a large request: a broken network path can pass small requests but drop big uploads, and
  # agent requests are big (2026-11-29: a stale route sent puck->ops through the router; bodies over
  # ~190 KB hung, then reset after ~18 s, and opencode retried for minutes). Any answer will do.
  probe_s="${DISPATCH_LLM_PROBE_S:-20}"
  code=$( { printf '{"pad":"'; head -c 262144 /dev/zero | tr '\0' a; printf '"}'; } |
    curl -s -o /dev/null -m "$probe_s" -w '%{http_code}' ${auth[@]+"${auth[@]}"} \
      -H 'Content-Type: application/json' --data-binary @- "${ORCHESTRA_LLM_URL%/}/models")
  [[ "$code" != 000 ]] || die 4 "model server answers small requests but not a 256 KB one (${probe_s}s): the network path drops large uploads"
fi

n=$(ls "$dir/logs/$id".*.jsonl 2>/dev/null | wc -l | tr -d ' '); n=$((n + 1))
log="$root/$dir/logs/$id.$n.jsonl"
session_args=()
pi_sessions="$root/$dir/logs/$id.pi-sessions"   # pi: -c resumes the latest session in this folder
if [[ "$mode" == "--continue" && $implementer == pi && -n "$(find "$pi_sessions" -name '*.jsonl' 2>/dev/null | head -1)" ]]; then
  session_args=(-c)
fi
if [[ "$mode" == "--continue" && $implementer == opencode && -s "$dir/logs/$id.session" ]]; then
  session_args=(--session "$(cat "$dir/logs/$id.session")")
fi
if [[ "$mode" == "--continue" ]] && (( ${#session_args[@]} )); then
  msg="The task file now has 'Notes from review'. Address every note (search and read more where needed), then reply with the COMPLETE findings again in the worker-research format."
else
  msg="Research the attached sub-question with the worker-research skill. Your final reply must be the findings in that skill's format, nothing else."
fi
tmo=(); command -v timeout >/dev/null && tmo=(timeout "${timeout_min}m")

echo $$ > "$dir/running/$id.pid"
# Two runs starting at the same moment can fail before a session exists: "database is locked"
# (opencode's SQLite) or, on opencode 2, "Standalone server exited before reporting readiness".
# Retry those (only those) after a random pause. opencode 2 writes "sessionID":"" on such errors,
# so only a non-empty ID counts as a session.
session_id() { grep -o '"sessionID":"[^"][^"]*"' "$1" | head -1 | cut -d'"' -f4; }
if [[ $implementer == pi ]]; then
  # The researcher's rules as system prompt, only the research skill, read-only tools; pi-guard.ts
  # (role researcher) allows bash only as one plain search / fetch-text / fetch-media command.
  pi_rules="$root/$dir/logs/pi-researcher.md"; pi_prompt "$plugin/worker/agent/researcher.md" "$pi_rules"
  ( cd "$root/$dir" && exec ${tmo[@]+"${tmo[@]}"} "$pi_bin" --mode json --no-approve --no-extensions \
    -e "$plugin/worker/pi-guard.ts" --no-skills --skill "$plugin/worker/skills/worker-research" --no-mcp \
    --no-prompt-templates --no-themes --tools read,bash,grep,find,ls --append-system-prompt "$pi_rules" \
    --session-dir "$pi_sessions" --name "research $run/$id#$n" --model "$model" \
    ${session_args[@]+"${session_args[@]}"} "@$task" "$msg" ) > "$log" 2>&1
  rc=$(pi_rc "$log" $?)
fi
for try in 1 2 3; do
  [[ $implementer == pi ]] && break
  # opencode 2 has no --dir: it works in its current directory (the run dir)
  ( cd "$root/$dir" && exec ${tmo[@]+"${tmo[@]}"} opencode run --agent researcher --model "$model" --format json \
    --title "research $run/$id#$n" ${session_args[@]+"${session_args[@]}"} "$msg" -f "$task" ) > "$log" 2>&1
  rc=$?
  [[ -n "$(session_id "$log")" ]] || ! grep -qE "database is locked|exited before reporting readiness" "$log" ||
    [[ $try == 3 ]] && break
  sleep "${DISPATCH_RETRY_S:-$((3 + RANDOM % 8))}"
done
rm -f "$dir/running/$id.pid"

sid=""; [[ $implementer == opencode ]] && sid=$(session_id "$log")
[[ -n "$sid" ]] && echo "$sid" > "$dir/logs/$id.session"
if [[ $implementer == pi ]]; then
  # Final answer = the text of pi's last assistant message
  out=$(grep '^{"type":"message_end"' "$log" | jq -rs '[.[] | select(.message.role == "assistant")] | last
          | (.message.content // []) | if type == "string" then . else map(select(.type == "text") | .text) | join("") end' 2>/dev/null)
else
  # Final answer = the text parts after the last step_start
  out=$(grep '^{' "$log" | jq -rs '(map(.type) | rindex("step_start")) as $i
          | if $i == null then "" else (.[$i:] | map(select(.type == "text") | (.part.text // "")) | join("")) end' 2>/dev/null)
fi
f=no
# Models sometimes wrap the whole reply in a ```markdown fence: drop an outer fence only.
out=$(printf '%s\n' "$out" | awk 'NF && !s {s=1; if ($0 ~ /^```/) next} {l[++n]=$0}
  END {while (n && l[n] ~ /^[[:space:]]*$/) n--; if (n && l[n] ~ /^```[[:space:]]*$/) n--; for (i=1;i<=n;i++) print l[i]}')
if [[ -n "${out//[[:space:]]/}" ]]; then printf '%s\n' "$out" > "$dir/findings/$id.md"; f=yes; fi
echo "DISPATCH $id exit=$rc findings=$f log=$log"
exit "$rc"
