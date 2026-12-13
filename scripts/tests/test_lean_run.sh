#!/usr/bin/env bash
# Tests for plugins/orchestrated-skills/skills/claude-orchestrate-development/scripts/lean-run.sh
# Copies lean-run.sh into a throwaway plugin tree with a fake dispatch.sh (sleeps, writes a pid file
# like the real one) and a fake review-check.sh (always fails, so nothing merges), then checks
# `wait`'s last line when the runner ends normally, when it is killed after the dispatch ended
# (lean.done never written: collect anyway) and when it is killed while a dispatch still runs.
# Run: bash scripts/tests/test_lean_run.sh
set -uo pipefail
SRC="$(cd "$(dirname "$0")/../.." && pwd)/plugins/orchestrated-skills/skills"
tmp=$(mktemp -d); trap 'pkill -f "$tmp/" 2>/dev/null; rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export WAIT_S=20 LEAN_POLL_S=1
fail=0
P="$tmp/plugin/skills"
mkdir -p "$P/claude-orchestrate-development/scripts" "$P/claude-dispatch/scripts" "$P/claude-review-merge/scripts"
cp "$SRC/claude-orchestrate-development/scripts/lean-run.sh" "$P/claude-orchestrate-development/scripts/"
L="$P/claude-orchestrate-development/scripts/lean-run.sh"
# fake dispatch: pid file as dispatch.sh writes it, sleep FAKE_S, final DISPATCH line
cat > "$P/claude-dispatch/scripts/dispatch.sh" <<'EOF'
#!/usr/bin/env bash
run=$1 id=$2 dir=".orchestra/$1"; mkdir -p "$dir/running"
echo "$$ $(uname -n)/$(readlink /proc/self/ns/pid 2>/dev/null)" > "$dir/running/$id.pid"
sleep "$(cat "$dir/fake_s")"
rm -f "$dir/running/$id.pid"; echo "DISPATCH $id exit=0 result=no log=x"
EOF
printf '#!/usr/bin/env bash\necho "CHECK fake"; exit 1\n' > "$P/claude-review-merge/scripts/review-check.sh"

mkdir -p "$tmp/repo" && cd "$tmp/repo" && git init -q -b main && git commit -q --allow-empty -m init
printf '.orchestra/\n.worktrees/\n' >> .git/info/exclude

check() {  # check <name> <run> <expected substring of wait's last line> <max seconds>
  local t0 out last dt; t0=$(date +%s); out=$(bash "$L" wait "$2" 2>&1); last=$(tail -1 <<<"$out"); dt=$(( $(date +%s) - t0 ))
  if [[ "$last" == *"$3"* ]] && (( dt <= $4 )); then echo "ok   $1"; else echo "FAIL $1 (${dt}s): $last"; fail=1; fi
}
runner() { pgrep -f "_ $1 $P/claude-dispatch" | head -1; }   # the detached loop: bash -c '...' _ <run> <dispatch.sh> ...
start() {  # start <run> <fake dispatch seconds>
  mkdir -p ".orchestra/$1"; echo "$2" > ".orchestra/$1/fake_s"
  bash "$L" start "$1" T1 >/dev/null; for _ in 1 2 3 4 5; do [[ -n "$(runner "$1")" ]] && break; sleep 1; done
}

start r1 1
check "runner ends normally -> collected" r1 "review=T1 running=0" 15

start r2 2; sleep 1; kill -STOP "$(runner r2)"           # runner stuck: never reaches `wait; touch`
sleep 3; kill -KILL "$(runner r2)"                          # dispatch has ended; runner dies
check "runner killed after dispatch ended -> collected" r2 "review=T1 running=0" 10

start r3 60; sleep 1; kill -KILL "$(runner r3)"            # dispatch still running
WAIT_S=3 check "runner killed, dispatch alive -> still running" r3 "running=1" 10
pkill -f "$tmp/plugin" 2>/dev/null

exit $fail
