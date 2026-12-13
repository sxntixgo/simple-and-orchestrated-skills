#!/usr/bin/env bash
# lean-run.sh — the whole worker loop in one script, so Claude spends a few short turns per run.
#
#   lean-run.sh start  <run> <id>... [--continue]   dispatch these tasks (in parallel, detached) and return
#   lean-run.sh wait   <run>                        block up to WAIT_S (default 540 s); print the summary when done
#   lean-run.sh accept <run> <id>                   Claude fixed the worktree itself: check, commit, merge
#
# For each task, after the worker: review-check.sh (scope, task test, full suite, lint). All green and
# RESULT.md says done → commit in the worktree, merge into base_branch, rerun test_cmd there, remove the
# worktree. Otherwise NEEDS-REVIEW with only what Claude needs to decide: the CHECK output (failing
# tails), RESULT.md's status/Deviations/Questions and the diff stat. Claude never needs the diff on green.
# --continue bumps attempt in each task file (Claude appends "## Notes from review" first).
# Last line of `wait`: LEAN run=<run> merged=<ids> review=<ids> running=<0|1>
# Run from the target repo (any dir inside it). Uses claude-dispatch/dispatch.sh and
# claude-review-merge/review-check.sh from this plugin.
{
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; plugin="$(cd "$here/../../.." && pwd)"
D="$plugin/skills/claude-dispatch/scripts/dispatch.sh"
RC="$plugin/skills/claude-review-merge/scripts/review-check.sh"
cmd="${1:-}"; run="${2:-}"; shift 2 2>/dev/null || true
[[ -n "$cmd" && -n "$run" ]] || { echo "usage: lean-run.sh start|wait|accept <run> [ids] [--continue]" >&2; exit 2; }
root="$(git rev-parse --show-toplevel)" || exit 2
cd "$root" || exit 2
dir=".orchestra/$run"; mkdir -p "$dir/logs"
conf() { jq -r --arg k "$1" '.[$k] // empty' .orchestra/config.json 2>/dev/null; }
base="$(conf base_branch)"; base="${base:-main}"
test_cmd="$(conf test_cmd)"
conc="$(conf concurrency)"; conc="${conc:-3}"
# exec_prefix (string or array, as in review-check.sh): the host lacks the toolchain, so test_cmd runs
# through it, in the repo root.
prefix=()
[[ -f .orchestra/config.json ]] && while IFS= read -r a; do prefix+=("$a"); done < <(jq -r '.exec_prefix // empty | if type == "array" then .[] else split(" ")[] end' .orchestra/config.json 2>/dev/null)

finish_one() {   # $1 id → prints one block, returns 0 merged / 1 needs review
  local id=$1 W=".worktrees/$run/$1" out rc
  echo "== $id: $(tail -1 "$dir/logs/$id.dispatch.out" 2>/dev/null)"
  [[ -d "$W" ]] || { echo "no worktree"; return 1; }
  out="$(bash "$RC" "$run" "$id" 2>&1)"; rc=$?
  local status; status="$(sed -n 's/^status: *\([a-z]*\).*/\1/p' "$W/RESULT.md" 2>/dev/null | head -1)"
  if (( rc == 0 )) && [[ "$status" == done ]]; then
    merge_one "$id"; return $?
  fi
  echo "$out" | tail -40
  echo "RESULT.md status: ${status:-missing}"
  [[ -f "$W/RESULT.md" ]] && awk '/^## (Deviations|Questions)/{p=1} /^## (Changed|Tests)/{p=0} p' "$W/RESULT.md" | head -15
  git -C "$W" add -A >/dev/null 2>&1; git -C "$W" diff --cached --stat -- . ':!RESULT.md' | tail -8
  git -C "$W" reset -q >/dev/null 2>&1
  echo "NEEDS-REVIEW $id"; return 1
}

merge_one() {
  local id=$1 W=".worktrees/$run/$1" goal sha
  goal="$(sed -n 's/^# *//p' "$dir/tasks/$id.task.md" | head -1)"
  [[ -f "$W/RESULT.md" ]] && cp "$W/RESULT.md" "$dir/tasks/$id.result.md" && rm -f "$W/RESULT.md"
  find "$W" -name __pycache__ -type d -prune -exec rm -rf {} + 2>/dev/null
  git -C "$W" add -A && git -C "$W" commit -qm "feat: ${goal:-$id} (orchestra $run/$id)" || { echo "commit failed"; echo "NEEDS-REVIEW $id"; return 1; }
  if ! git merge -q --no-edit "orchestra/$run/$id" >/dev/null 2>&1; then
    git merge --abort 2>/dev/null; echo "merge conflict with $base"; echo "NEEDS-REVIEW $id"; return 1
  fi
  sha="$(git rev-parse --short HEAD)"
  local suite=skip
  if [[ -n "$test_cmd" ]]; then
    if (( ${#prefix[@]} )); then out="$("${prefix[@]}" "$test_cmd" </dev/null 2>&1)"; else out="$(bash -c "$test_cmd" 2>&1)"; fi
    if (( $? == 0 )); then suite=pass; else suite=fail; echo "$out" | tail -15; fi
  fi
  git worktree remove --force "$W" >/dev/null 2>&1; git branch -q -D "orchestra/$run/$id" 2>/dev/null
  echo "MERGED $id $sha suite-on-$base=$suite"
  [[ "$suite" == pass || "$suite" == skip ]]
}

where="$(uname -n)/$(readlink /proc/self/ns/pid 2>/dev/null)"   # as dispatch.sh writes its pid files
pid_alive() {   # $1 pid file "<pid> <where>": alive, or written elsewhere (can't tell: assume alive)
  local pid w; read -r pid w < "$1" 2>/dev/null || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  [[ -z "$w" || "$w" == "$where" ]] || return 0
  kill -0 "$pid" 2>/dev/null
}
finished() {    # lean.done, or the runner is gone without writing it and no dispatch of the run is alive
  [[ -f "$dir/lean.done" ]] && return 0
  [[ -f "$dir/lean.pid" ]] || return 1                 # not started yet (or a runner from before 0.11.1)
  pid_alive "$dir/lean.pid" && return 1
  local id
  for id in $(cat "$dir/lean.ids"); do
    [[ -f "$dir/running/$id.pid" ]] && pid_alive "$dir/running/$id.pid" && return 1
  done
  echo "runner ended without writing lean.done; no dispatch alive, collecting"
  touch "$dir/lean.done"
}

case "$cmd" in
  start)
    cont=""; ids=()
    for a in "$@"; do [[ "$a" == --continue ]] && cont=--continue || ids+=("$a"); done
    (( ${#ids[@]} )) || { echo "no task ids" >&2; exit 2; }
    [[ "$(git branch --show-current)" == "$base" ]] || { echo "not on $base" >&2; exit 2; }
    if [[ -n "$cont" ]]; then
      for id in "${ids[@]}"; do
        f="$dir/tasks/$id.task.md"; n="$(sed -n 's/^attempt: *\([0-9]*\).*/\1/p' "$f" | head -1)"
        sed -i.bak "s/^attempt: *[0-9]*/attempt: $(( ${n:-1} + 1 ))/" "$f" && rm -f "$f.bak"
      done
    fi
    printf '%s\n' "${ids[@]}" > "$dir/lean.ids"; rm -f "$dir/lean.done" "$dir/lean.pid"
    # detached: the dispatches outlive this call; `wait` collects them. At most $conc at once.
    # setsid: its own session, so killing the caller's process group (the agent's shell ending its
    # command) can't take it down (2026-12-07: the runner died, lean.done was never written and
    # `wait` said running=1 forever). lean.pid lets `wait` notice if it dies anyway.
    sess=(); command -v setsid >/dev/null && sess=(setsid)
    nohup ${sess[@]+"${sess[@]}"} bash -c '
      run=$1 D=$2 dir=$3 conc=$4 cont=$5; shift 5
      echo "$$ $(uname -n)/$(readlink /proc/self/ns/pid 2>/dev/null)" > "$dir/lean.pid"
      for id in "$@"; do
        while (( $(jobs -rp | wc -l) >= conc )); do sleep 5; done
        bash "$D" "$run" "$id" $cont > "$dir/logs/$id.dispatch.out" 2>&1 &
        sleep 2
      done
      wait; touch "$dir/lean.done"' _ "$run" "$D" "$dir" "$conc" "$cont" "${ids[@]}" >/dev/null 2>&1 &
    echo "STARTED $run ${ids[*]} (lean-run.sh wait $run)"
    ;;
  wait)
    limit="${WAIT_S:-540}" poll="${LEAN_POLL_S:-10}"; t=0
    until finished || (( t >= limit )); do sleep "$poll"; t=$((t + poll)); done
    if ! finished; then
      for id in $(cat "$dir/lean.ids"); do echo "$id: $(tail -1 "$dir/logs/$id.dispatch.out" 2>/dev/null | cut -c1-80)"; done
      echo "LEAN run=$run merged= review= running=1"; exit 0
    fi
    merged=() review=()
    for id in $(cat "$dir/lean.ids"); do
      if finish_one "$id"; then merged+=("$id"); else review+=("$id"); fi
    done
    rm -f "$dir/lean.done" "$dir/lean.pid"
    echo "LEAN run=$run merged=$(IFS=,; echo "${merged[*]:-}") review=$(IFS=,; echo "${review[*]:-}") running=0"
    ;;
  accept)
    id="${1:?id}"
    if out="$(bash "$RC" "$run" "$id" 2>&1)"; then merge_one "$id"
    else echo "$out" | tail -30; echo "NEEDS-REVIEW $id"; exit 1; fi
    ;;
  *) echo "unknown command $cmd" >&2; exit 2 ;;
esac
}
