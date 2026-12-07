#!/usr/bin/env bash
# dispatch.sh — run ONE orchestration task with the implementer (opencode, or pi when
# .orchestra/config.json sets "implementer": "pi") in its own git worktree.
#
#   dispatch.sh <run> <id>            first attempt (creates .worktrees/<run>/<id>, branch orchestra/<run>/<id>)
#   dispatch.sh <run> <id> --continue send-back: same worktree, same implementer session, new attempt
#
# Run it from anywhere inside the target repo, in the background (it can take many minutes).
# Last line printed is always:  DISPATCH <id> exit=<rc> result=<yes|no> log=<path>
# Exit codes: 0 opencode finished (check result=), 2 usage/setup error, 3 no free slot,
#             4 llm endpoint unreachable, 124 timed out, 125 stalled (no log output, after retries),
#             other = the implementer's own exit code.
#
# .orchestra/config.json "exec_prefix" (string or array; e.g. "docker exec -i -u vscode -w
# /workspaces/app app-1 bash -lc"): the host lacks the toolchain, so the script re-runs itself
# through that prefix (it must accept one shell-command argument, run it in the repo root and pass
# stdin: docker exec needs -i). The DISPATCH line's log= is mapped back to this side's path.
set -uo pipefail
# The whole script is one { } block: bash parses it completely before running anything, so editing
# this file while a dispatch runs can't break the running one (2026-11-29: an edit mid-run crashed
# live dispatchers with a syntax error).
{

# The plugin's files (pi's guard extension, the implementer prompt and skill). Known when the script
# runs from a file; piped in (`bash -s < dispatch.sh`) it falls back to the devcontainers' mount.
plugin="${ORCHESTRA_PLUGIN_DIR:-}"
if [[ -z "$plugin" && -f "${BASH_SOURCE[0]:-}" ]]; then plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"; fi
plugin="${plugin:-/opt/skills/plugins/orchestrated-skills}"

run="${1:-}"; id="${2:-}"; mode="${3:-}"
[[ -n "$run" && -n "$id" ]] || { echo "usage: dispatch.sh <run> <id> [--continue]" >&2; exit 2; }

# Every exit prints the DISPATCH line (also early ones: setup error 2, no slot 3, endpoint down 4).
die() { echo "$2" >&2; echo "DISPATCH $id exit=$1 result=no log=-"; exit "$1"; }
root="$(git rev-parse --show-toplevel 2>/dev/null)" || die 2 "not inside a git repo"
cd "$root"
dir=".orchestra/$run"; task="$root/$dir/tasks/$id.task.md"
[[ -f "$task" ]] || die 2 "missing $task"
mkdir -p "$dir/logs" "$dir/running"

cfg=".orchestra/config.json"
conf() { [[ -f "$cfg" ]] && jq -r --arg k "$1" '.[$k] // empty' "$cfg" 2>/dev/null; }

if [[ -z "${ORCHESTRA_IN_EXEC:-}" && -f "$cfg" ]]; then
  prefix=()
  while IFS= read -r a; do prefix+=("$a"); done < <(jq -r '.exec_prefix // empty
    | if type == "array" then .[] else (tostring | split(" ") | .[] | select(. != "")) end' "$cfg" 2>/dev/null)
  if (( ${#prefix[@]} )); then
    self="${BASH_SOURCE[0]:-}"
    [[ -f "$self" ]] || die 2 "exec_prefix is set: run dispatch.sh from its file, not piped"
    inner="ORCHESTRA_IN_EXEC=1 bash -s -- $(printf '%q ' "$run" "$id" ${mode:+"$mode"})"
    [[ -n "${ORCHESTRA_PLUGIN_DIR:-}" ]] && inner="ORCHESTRA_PLUGIN_DIR=$(printf '%q' "$ORCHESTRA_PLUGIN_DIR") $inner"
    out=$(mktemp); "${prefix[@]}" "$inner" < "$self" > "$out"; rc=$?
    last=$(tail -1 "$out"); sed '$d' "$out"; rm -f "$out"
    [[ "$last" == "DISPATCH "* ]] || { [[ -n "$last" ]] && echo "$last"; die 2 "exec_prefix command failed (rc $rc): ${prefix[*]}"; }
    # log=<their root>/.orchestra/... -> <our root>/.orchestra/...
    [[ "$last" == *"log=/"*"/.orchestra/"* ]] && last="${last%%log=*}log=$root/.orchestra/${last##*/.orchestra/}"
    echo "$last"; exit "$rc"
  fi
fi

model="$(conf model)";            model="${model:-atlas/qwen3.8-flash-next}"
concurrency="$(conf concurrency)"; concurrency="${concurrency:-3}"
timeout_min="$(conf task_timeout_min)"; timeout_min="${timeout_min:-30}"
# Hang watchdog: kill a run whose log stays EMPTY for stall_empty_s (opencode never started a
# session: the 2026-11-21 T4 hang sat 30 min with an empty log), or stops GROWING for stall_s (long
# enough for a quiet npm install or test run). Then retry once (continuing the session if one exists).
stall_empty_s="$(conf stall_empty_s)"; stall_empty_s="${stall_empty_s:-180}"
stall_s="$(conf stall_s)";             stall_s="${stall_s:-600}"
stall_retries="$(conf stall_retries)"; stall_retries="${stall_retries:-1}"
poll_s="${DISPATCH_POLL_S:-15}"
base="$(conf base_branch)";       base="${base:-main}"
implementer="$(conf implementer)"; implementer="${implementer:-opencode}"
case "$implementer" in
  opencode) ;;
  pi) for f in worker/pi.sh worker/pi-guard.ts worker/agent/implementer.md worker/skills/worker-develop/SKILL.md; do
        [[ -f "$plugin/$f" ]] || die 2 "implementer pi: missing $plugin/$f (set ORCHESTRA_PLUGIN_DIR)"
      done
      source "$plugin/worker/pi.sh"
      pi_find || die 2 "implementer pi: pi not found"
      export ORCHESTRA_PI_ROLE=implementer ;;
  *) die 2 "unknown implementer '$implementer' (opencode or pi)" ;;
esac

fsize()  { stat -c %s "$1" 2>/dev/null || stat -f %z "$1"; }
fmtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }

# Free slot? One pid file per running dispatch: "<pid> <where>" (where = host name + pid namespace),
# touched every heartbeat_s while it runs. A pid can only be checked where it lives: from another
# container or the host it looks dead (2026-11-29: a dispatcher elsewhere deleted live pid files and
# 3 researchers ran on 2 slots). Same place → kill -0 decides; elsewhere → alive while the file was
# touched in the last slot_stale_s. Only dead files are removed.
heartbeat_s="${DISPATCH_HEARTBEAT_S:-30}"
slot_stale_s="$(conf slot_stale_s)"; slot_stale_s="${slot_stale_s:-120}"
here="$(uname -n)/$(readlink /proc/self/ns/pid 2>/dev/null)"
slot_alive() {
  local pid="" where="" err
  read -r pid where < "$1" 2>/dev/null
  if [[ "$pid" =~ ^[0-9]+$ && ( -z "$where" || "$where" == "$here" ) ]]; then
    err=$(kill -0 "$pid" 2>&1) && return 0
    [[ "$err" == *"ot permitted"* ]]; return        # another user's process: alive
  fi
  (( $(date +%s) - $(fmtime "$1") < slot_stale_s ))
}
alive=0
for p in "$dir"/running/*.pid; do
  [[ -e "$p" ]] || continue
  if slot_alive "$p"; then alive=$((alive + 1)); else rm -f "$p"; fi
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
# The worker's context window must fit one request's share of the server's context (LM Studio splits
# context_length over its parallel slots); a larger one never compacts and overflows mid-task.
ctxchk="$plugin/skills/claude-dispatch/scripts/context-check.sh"
if [[ -f "$ctxchk" ]]; then bash "$ctxchk" "$implementer" "$model" || die 2 "worker context window too large for the model server (see above)"; fi

# Worktree
wt="$root/.worktrees/$run/$id"; branch="orchestra/$run/$id"
grep -qxF '.orchestra/' .git/info/exclude 2>/dev/null || printf '.orchestra/\n.worktrees/\n' >> .git/info/exclude
if [[ "$mode" != "--continue" ]]; then
  [[ -e "$wt" ]] && die 2 "$wt exists; use --continue or remove it"
  # git >= 2.48 writes a RELATIVE "gitdir:" into the worktree's .git file, so a worktree built inside
  # a devcontainer still works where the repo lives under another path (the host). Older git: as before.
  read -r _ _ gv <<<"$(git --version)"; gmaj="${gv%%.*}"; gmin="${gv#*.}"; gmin="${gmin%%.*}"
  wt_rel=(); (( gmaj > 2 || (gmaj == 2 && gmin >= 48) )) && wt_rel=(--relative-paths)
  git worktree add -q ${wt_rel[@]+"${wt_rel[@]}"} -b "$branch" "$wt" "$base" || die 2 "git worktree add failed"
else
  [[ -d "$wt" ]] || die 2 "no worktree $wt to continue"
  rm -f "$wt/RESULT.md"
fi

n=$(ls "$dir/logs/$id".*.jsonl 2>/dev/null | wc -l | tr -d ' '); n=$((n + 1))
log="$root/$dir/logs/$id.$n.jsonl"
session_args=()
# pi keeps its sessions in a per-task folder; -c resumes the latest one there for this worktree.
pi_sessions="$root/$dir/logs/$id.pi-sessions"
pi_has_session() { [[ -n "$(find "$pi_sessions" -name '*.jsonl' 2>/dev/null | head -1)" ]]; }
if [[ "$mode" == "--continue" && $implementer == pi ]] && pi_has_session; then session_args=(-c); fi
if [[ "$mode" == "--continue" && $implementer == opencode && -s "$dir/logs/$id.session" ]]; then
  session_args=(--session "$(cat "$dir/logs/$id.session")")
fi
if [[ "$mode" == "--continue" ]] && (( ${#session_args[@]} )); then
  msg="The task file was updated after review (see 'Notes from review'). Fix those points, rerun the task's test command, then rewrite RESULT.md."
else
  msg="Implement the attached task. Use the worker-develop skill; it ends with writing RESULT.md."
fi

tmo=()
command -v timeout >/dev/null && tmo=(timeout "${timeout_min}m")

pidf="$dir/running/$id.pid"
echo "$$ $here" > "$pidf"
( while kill -0 $$ 2>/dev/null && [[ -e "$pidf" ]]; do touch "$pidf"; sleep "$heartbeat_s"; done ) >/dev/null 2>&1 &
hb=$!; trap 'kill $hb 2>/dev/null' EXIT
# pi has no agent files: the implementer's rules (worker/agent/implementer.md without its
# frontmatter) go into the system prompt, its permissions into the guard extension, and only the
# worker-develop skill loads. --no-approve: nothing project-local (extensions, skills) loads.
if [[ $implementer == pi ]]; then
  pi_rules="$root/$dir/logs/pi-implementer.md"
  pi_prompt "$plugin/worker/agent/implementer.md" "$pi_rules"
fi
implementer_cmd() {
  if [[ $implementer == pi ]]; then
    printf '%s\0' "$pi_bin" --mode json --no-approve --no-extensions -e "$plugin/worker/pi-guard.ts" \
      --no-skills --skill "$plugin/worker/skills/worker-develop" --no-mcp --no-prompt-templates --no-themes \
      --append-system-prompt "$pi_rules" --session-dir "$pi_sessions" --name "$run/$id#$n" --model "$model" \
      ${session_args[@]+"${session_args[@]}"} "@$task" "$msg"
  else
    # opencode 2 has no --dir: it works in its current directory (the worktree)
    printf '%s\0' opencode run --agent implementer --model "$model" --format json --title "$run/$id#$n" \
      ${session_args[@]+"${session_args[@]}"} "$msg" -f "$task"
  fi
}
# Run the implementer once in the background and watch its log. Sets rc (125 = killed as stalled).
run_once() {
  local start now size grp=() cmd=()
  command -v setsid >/dev/null && grp=(setsid)     # own process group: the kill reaches its tools too
  while IFS= read -r -d '' a; do cmd+=("$a"); done < <(implementer_cmd)
  ( cd "$wt" && exec ${grp[@]+"${grp[@]}"} ${tmo[@]+"${tmo[@]}"} "${cmd[@]}" ) < /dev/null > "$log" 2>&1 &
  local opid=$! stalled=0
  start=$(date +%s)
  while kill -0 "$opid" 2>/dev/null; do
    sleep "$poll_s"; now=$(date +%s); size=$(fsize "$log")
    if { [[ "$size" -eq 0 ]] && (( now - start >= stall_empty_s )); } ||
       { [[ "$size" -gt 0 ]] && (( now - $(fmtime "$log") >= stall_s )); }; then
      stalled=1
      if [[ ${#grp[@]} -gt 0 ]]; then kill -TERM -- "-$opid" 2>/dev/null; else kill -TERM "$opid" 2>/dev/null; fi
      sleep 5; kill -KILL -- "-$opid" 2>/dev/null || kill -KILL "$opid" 2>/dev/null
      break
    fi
  done
  wait "$opid" 2>/dev/null; rc=$?
  (( stalled )) && rc=125
  if [[ $implementer == pi && $stalled -eq 0 ]]; then rc=$(pi_rc "$log" "$rc"); fi   # pi exits 0 on model errors
  return 0
}

# Retries: two runs starting at the same moment can fail before a session exists: "database is
# locked" (opencode's SQLite) or, on opencode 2, "Standalone server exited before reporting
# readiness" (2026-11-24 live check). Up to 3 tries, random pause, each failed log kept as
# <log>.startfail-<k>. opencode 2 writes "sessionID":"" on such errors, so only a non-empty ID
# counts as a session. A stalled run is retried stall_retries times (log kept as <log>.stalled-<k>).
session_id() { grep -o '"sessionID":"[^"][^"]*"' "$1" | head -1 | cut -d'"' -f4; }
# Args that resume the session of the run logged in $1 (empty when that run never started one).
set_session_args() {
  local sid; session_args=()
  if [[ $implementer == pi ]]; then pi_has_session && session_args=(-c)
  else sid=$(session_id "$1"); [[ -n "$sid" ]] && session_args=(--session "$sid"); fi
}
start_tries=0; stalls=0; ctx_fresh=0
# A resumed session can outgrow the model's context (2026-12-02: a send-back of a 60-min task got
# "Context size has been exceeded" on its first request and changed nothing). Then retry once in a
# fresh session in the same worktree, told to start from the work already there.
ctx_full_re='Context size has been exceeded|context length|maximum context|exceeds the context|context_length_exceeded'
while :; do
  run_once
  if (( ${#session_args[@]} )) && (( ! ctx_fresh )) && [[ $rc -ne 125 ]] && grep -qiE "$ctx_full_re" "$log"; then
    ctx_fresh=1
    echo "resumed session exceeded the model's context, retrying once in a fresh session" >&2
    mv "$log" "$log.ctxfull"
    session_args=()
    msg="Continue the attached task in a fresh session: the worktree already has earlier, unfinished work on it (read git status and git diff first, keep what is right). The task file's 'Notes from review' list what is missing. Keep your reads small. Finish with the test command and RESULT.md."
    continue
  fi
  if [[ $rc -eq 125 ]]; then
    stalls=$((stalls + 1))
    echo "stalled (no log output: empty ${stall_empty_s}s / quiet ${stall_s}s), killed" >&2
    (( stalls > stall_retries )) && break
    mv "$log" "$log.stalled-$stalls"
    set_session_args "$log.stalled-$stalls"
    continue
  fi
  if [[ $implementer == opencode && -z "$(session_id "$log")" ]] &&
     grep -qE "database is locked|exited before reporting readiness" "$log" && (( ++start_tries < 3 )); then
    echo "opencode failed to start ($(grep -oE 'database is locked|exited before reporting readiness' "$log" | head -1)), retrying" >&2
    mv "$log" "$log.startfail-$start_tries"
    sleep "${DISPATCH_RETRY_S:-$((3 + RANDOM % 8))}"; continue
  fi
  break
done
# Empty stop: the implementer exited 0 without writing RESULT.md and without changing a single file
# (seen with the local model reading files and ending its turn). Run it once more in the same session
# with a fixed nudge. At most once per dispatch; a run that changed files is left as it is.
if [[ $rc -eq 0 && ! -s "$wt/RESULT.md" ]] && [[ -z "$(git -C "$wt" status --porcelain)" ]]; then
  set_session_args "$log"
  msg="You ended your turn without changing any file or writing RESULT.md. Do the task now: make the changes, run the test command, write RESULT.md."
  n=$((n + 1)); log="$root/$dir/logs/$id.$n.jsonl"
  echo "ended the turn without changing anything, continuing once in the same session" >&2
  run_once
fi
kill $hb 2>/dev/null; rm -f "$pidf"   # only now: the slot stays taken until the last run ended

sid=""; [[ $implementer == opencode ]] && sid=$(session_id "$log")
[[ -n "$sid" ]] && echo "$sid" > "$dir/logs/$id.session"
res=no; [[ -s "$wt/RESULT.md" ]] && res=yes
echo "DISPATCH $id exit=$rc result=$res log=$log"
exit "$rc"
}
