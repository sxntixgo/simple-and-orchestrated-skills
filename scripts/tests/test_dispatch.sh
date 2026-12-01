#!/usr/bin/env bash
# Tests for plugins/orchestrated-skills/skills/claude-dispatch/scripts/dispatch.sh early exits: every exit
# (not only opencode's) must end with the "DISPATCH <id> exit=<rc> ..." line the skill reads.
# Uses stubs for opencode and pi. Run: bash scripts/tests/test_dispatch.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DS="$HERE/../../plugins/orchestrated-skills/skills/claude-dispatch/scripts/dispatch.sh"
tmp=$(mktemp -d); trap 'kill $sleeper 2>/dev/null; rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fail=0
check() {  # check <name> <expected exit> <args...>
  local name=$1 want=$2 out rc last; shift 2
  out=$(cd "$tmp/repo" && bash "$DS" "$@" 2>/dev/null); rc=$?; last=$(tail -1 <<<"$out")
  if [[ $rc -eq $want && "$last" == "DISPATCH T1 exit=$want result=no log=-" ]]; then echo "ok   $name"
  else echo "FAIL $name: exit $rc, last line: $last"; fail=1; fi
}
mkdir -p "$tmp/repo" && cd "$tmp/repo" && git init -q -b main && git commit -q --allow-empty -m init

check "missing task file -> 2" 2 r1 T1

mkdir -p .orchestra/r1/tasks .orchestra/r1/running && echo "# task" > .orchestra/r1/tasks/T1.task.md
echo '{"concurrency":1}' > .orchestra/config.json
sleep 60 & sleeper=$!; echo $sleeper > .orchestra/r1/running/T0.pid
check "no free slot -> 3" 3 r1 T1

kill $sleeper 2>/dev/null; wait $sleeper 2>/dev/null
ORCHESTRA_LLM_URL=http://127.0.0.1:9/v1 check "model server unreachable -> 4" 4 r1 T1

# A path that answers small requests but drops large uploads (2026-11-29) must fail fast with 4.
FAKE=stall python3 "$HERE/fake_llm.py" > "$tmp/port" & fakepid=$!
for _ in $(seq 50); do [[ -s "$tmp/port" ]] && break; sleep 0.1; done
DISPATCH_LLM_PROBE_S=2 ORCHESTRA_LLM_URL="http://127.0.0.1:$(cat "$tmp/port")/v1" check "large upload dropped -> 4" 4 r1 T1
kill $fakepid 2>/dev/null; wait $fakepid 2>/dev/null

# Startup failure (opencode 2, two runs starting at once): the first try dies with an empty
# sessionID; dispatch keeps that log and retries. Stub opencode: fails <fails> times, then works.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/opencode" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1 )); echo $n > "$STUB_COUNT"
if (( n <= STUB_FAILS )); then
  echo '{"type":"error","timestamp":1,"sessionID":"","error":{"type":"unknown","message":"Standalone server exited before reporting readiness"}}'
  exit 1
fi
echo '{"type":"step_start","timestamp":2,"sessionID":"ses_stub1","part":{}}'
echo done > RESULT.md
EOF
chmod +x "$tmp/bin/opencode"
git add -A >/dev/null 2>&1; git commit -q -m fixture >/dev/null 2>&1
startfail() {  # startfail <name> <fails> <want exit> <want result> <want tries>
  local name=$1 out rc last tries
  rm -rf .worktrees/r1/T1 .orchestra/r1/logs; git worktree prune; git branch -qD orchestra/r1/T1 2>/dev/null
  echo 0 > "$tmp/count"
  out=$(PATH="$tmp/bin:$PATH" STUB_COUNT="$tmp/count" STUB_FAILS=$2 DISPATCH_RETRY_S=0 DISPATCH_POLL_S=1 \
    bash "$DS" r1 T1 2>/dev/null); rc=$?; last=$(tail -1 <<<"$out"); tries=$(cat "$tmp/count")
  if [[ $rc -eq $3 && "$last" == "DISPATCH T1 exit=$3 result=$4 log="* && $tries -eq $5 ]]; then echo "ok   $name"
  else echo "FAIL $name: exit $rc, tries $tries, last line: $last"; fail=1; fi
}
startfail "start failure retried, then works -> 0" 1 0 yes 2
[[ -f .orchestra/r1/logs/T1.1.jsonl.startfail-1 && "$(cat .orchestra/r1/logs/T1.session)" == ses_stub1 ]] &&
  echo "ok   failed start log kept, real session recorded" || { echo "FAIL startfail log/session"; fail=1; }
# The worktree's .git file must point back with a RELATIVE gitdir (an absolute devcontainer path in it
# breaks git on the host). Needs git 2.48 (--relative-paths); older git: skip.
gv=$(git --version | awk '{print $3}'); gmaj="${gv%%.*}"; gmin="${gv#*.}"; gmin="${gmin%%.*}"
if (( gmaj > 2 || (gmaj == 2 && gmin >= 48) )); then
  grep -q '^gitdir: \.\./' .worktrees/r1/T1/.git && echo "ok   worktree uses relative paths" ||
    { echo "FAIL worktree uses relative paths: $(cat .worktrees/r1/T1/.git 2>/dev/null)"; fail=1; }
else
  echo "skip relative worktree paths (git $gv)"
fi
startfail "start failure 3 times -> gives up with opencode's exit" 5 1 no 3

# An empty stop (exit 0, no RESULT.md, nothing changed in the worktree) gets ONE more run in the same
# session with a nudge; a run that changed files is left alone. Stub opencode: call 1 does nothing
# (mode A) or only creates x.txt (mode B); from call 2 on it writes RESULT.md.
mkdir -p "$tmp/bin2"
cat > "$tmp/bin2/opencode" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1 )); echo $n > "$STUB_COUNT"
printf '%s\n' "$@" > "$STUB_ARGS.$n"
echo '{"type":"step_start","timestamp":1,"sessionID":"ses_e1","part":{}}'
if (( n == 1 )) && [[ "$STUB_MODE" == B ]]; then echo change > x.txt; fi
if (( n == 2 )); then [[ -e "$STUB_PID" ]] && echo yes > "$STUB_PIDSEEN"; fi   # the slot must still be held
if (( n >= 2 )); then echo done > RESULT.md; fi
exit 0
EOF
chmod +x "$tmp/bin2/opencode"
emptystop() {  # emptystop <name> <mode> <want result> <want calls> <want log suffix>
  local name=$1 mode=$2 wres=$3 wcalls=$4 wlog=$5 out rc last calls
  rm -rf .worktrees/r1/T1 .orchestra/r1/logs; git worktree prune; git branch -qD orchestra/r1/T1 2>/dev/null
  echo 0 > "$tmp/count"; rm -f "$tmp/eargs".* "$tmp/pidseen"
  out=$(PATH="$tmp/bin2:$PATH" STUB_COUNT="$tmp/count" STUB_ARGS="$tmp/eargs" STUB_MODE=$mode \
    STUB_PID="$PWD/.orchestra/r1/running/T1.pid" STUB_PIDSEEN="$tmp/pidseen" \
    DISPATCH_POLL_S=1 bash "$DS" r1 T1 2>/dev/null); rc=$?; last=$(tail -1 <<<"$out"); calls=$(cat "$tmp/count")
  if [[ $rc -eq 0 && "$last" == "DISPATCH T1 exit=0 result=$wres log="* && "$last" == *"$wlog" && $calls -eq $wcalls ]]; then echo "ok   $name"
  else echo "FAIL $name: exit $rc, calls $calls, last line: $last"; fail=1; fi
}
# mode A: the stub only writes RESULT.md on its 2nd call, so that call must have happened.
emptystop "empty stop -> continued once" A yes 2 /T1.2.jsonl
grep -qx -- --session "$tmp/eargs.2" && grep -qF ses_e1 "$tmp/eargs.2" &&
  grep -qF "You ended your turn without changing any file" "$tmp/eargs.2" &&
  echo "ok   second run resumes the session with the nudge" ||
  { echo "FAIL second run args: $(cat "$tmp/eargs.2" 2>/dev/null)"; fail=1; }
[[ "$(cat "$tmp/pidseen" 2>/dev/null)" == yes ]] &&
  echo "ok   the extra run still holds the dispatch slot" ||
  { echo "FAIL slot freed while the extra run was going: pidseen=$(cat "$tmp/pidseen" 2>/dev/null)"; fail=1; }
# mode B: the first run changed x.txt, so no second run and result=no.
emptystop "stop with changes -> not continued" B no 1 /T1.1.jsonl

# implementer pi: dispatch runs pi (stub) with the guard extension, the develop skill and the
# implementer prompt; a send-back resumes pi's session with -c. The stub records its arguments.
cat > "$tmp/bin/pi" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_ARGS"
mkdir -p "$(sed -n '/^--session-dir$/{n;p;}' "$STUB_ARGS")" && touch "$(sed -n '/^--session-dir$/{n;p;}' "$STUB_ARGS")/s1.jsonl"
echo '{"type":"session","id":"pi-1"}'
if [[ -n "${STUB_PI_ERR:-}" ]]; then   # pi 1.7 exits 0 on model errors; the error is only in the log
  printf '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"%s"}}\n' "$STUB_PI_ERR"
  exit 0
fi
echo done > RESULT.md
STUB
chmod +x "$tmp/bin/pi"
echo '{"implementer":"pi"}' > .orchestra/config.json
rm -rf .worktrees/r1/T1 .orchestra/r1/logs; git worktree prune; git branch -qD orchestra/r1/T1 2>/dev/null
pirun() {  # pirun <name> <args...>: dispatch with the pi stub; must exit 0 with result=yes
  local name=$1 out rc last; shift
  out=$(PATH="$tmp/bin:$PATH" STUB_ARGS="$tmp/args" DISPATCH_POLL_S=1 bash "$DS" r1 T1 "$@" 2>&1); rc=$?
  last=$(tail -1 <<<"$out")
  if [[ $rc -eq 0 && "$last" == "DISPATCH T1 exit=0 result=yes log="* ]]; then echo "ok   $name"
  else echo "FAIL $name: exit $rc, output: $out"; fail=1; fi
}
pirun "implementer pi -> 0"
args=$(cat "$tmp/args")
for want in pi-guard.ts worker-develop --no-approve --no-extensions --no-skills "/repo/.orchestra/r1/tasks/T1.task.md"; do
  grep -qF -- "$want" <<<"$args" && { [[ $want != /* ]] || grep -q "^@.*$want$" <<<"$args"; } || { echo "FAIL pi args lack $want"; fail=1; }
done
grep -qx -- -c <<<"$args" && { echo "FAIL first pi run resumes a session"; fail=1; }
grep -q "Never commit" "$(sed -n '/^--append-system-prompt$/{n;p;}' <<<"$args")" && ! grep -q '^permissions:' "$(sed -n '/^--append-system-prompt$/{n;p;}' <<<"$args")" &&
  echo "ok   pi gets the implementer rules without their frontmatter" || { echo "FAIL pi system prompt"; fail=1; }
pirun "implementer pi, send-back -> 0" --continue
grep -qx -- -c "$tmp/args" && grep -q "Notes from review" "$tmp/args" && echo "ok   pi send-back resumes its session" ||
  { echo "FAIL pi send-back did not resume"; fail=1; }
pierr() {  # pierr <name> <errorMessage> <want exit>: pi "succeeds" with an error in its log
  local out rc last
  rm -rf .worktrees/r1/T1 .orchestra/r1/logs; git worktree prune; git branch -qD orchestra/r1/T1 2>/dev/null
  out=$(PATH="$tmp/bin:$PATH" STUB_ARGS="$tmp/args" STUB_PI_ERR="$2" DISPATCH_POLL_S=1 bash "$DS" r1 T1 2>/dev/null); rc=$?
  last=$(tail -1 <<<"$out")
  if [[ $rc -eq $3 && "$last" == "DISPATCH T1 exit=$3 result=no log="*"/T1.1.jsonl" ]]; then echo "ok   $1"
  else echo "FAIL $1: exit $rc, last line: $last"; fail=1; fi
}
pierr "pi: model server down -> 4 (not 0)" "Connection error.: bad port" 4
pierr "pi: bad token -> 4" "401 Unauthorized" 4
pierr "pi: other model error -> 1" "context length exceeded" 1
echo '{"implementer":"claude"}' > .orchestra/config.json
out=$(bash "$DS" r1 T1 --continue 2>/dev/null); [[ $? -eq 2 && "$(tail -1 <<<"$out")" == "DISPATCH T1 exit=2 result=no log=-" ]] &&
  echo "ok   unknown implementer -> 2" || { echo "FAIL unknown implementer"; fail=1; }

# Slots: a pid file is "<pid> <where>". Same place: kill -0 decides. Elsewhere (another container or
# the host): alive while touched in the last slot_stale_s; only dead files are removed (2026-11-29:
# live pid files from another namespace were deleted, 3 researchers ran on 2 slots).
here="$(uname -n)/$(readlink /proc/self/ns/pid 2>/dev/null)"
echo '{"concurrency":1}' > .orchestra/config.json
rm -f .orchestra/r1/running/*.pid
slot() {  # slot <name> <pid file content> <touch -t stamp|now> <want exit> <want file kept: yes|no>
  local out rc kept=no
  echo "$2" > .orchestra/r1/running/T9.pid
  [[ $3 == now ]] || touch -t "$3" .orchestra/r1/running/T9.pid
  out=$(ORCHESTRA_LLM_URL=http://127.0.0.1:9/v1 bash "$DS" r1 T1 2>/dev/null); rc=$?
  [[ -e .orchestra/r1/running/T9.pid ]] && kept=yes
  if [[ $rc -eq $4 && $kept == "$5" ]]; then echo "ok   $1"; else echo "FAIL $1: exit $rc, kept $kept"; fail=1; fi
  rm -f .orchestra/r1/running/T9.pid
}
slot "pid from elsewhere, fresh heartbeat -> counted (3), kept" "999999 other-host/x" now 3 yes
slot "pid from elsewhere, stale heartbeat -> removed" "999999 other-host/x" 202001010000 4 no
slot "dead pid here -> removed despite a fresh file" "999999 $here" now 4 no
slot "dead pid, old format -> removed" "999999" now 4 no
sleep 60 & live=$!
slot "live pid here, stale file -> counted (3), kept" "$live $here" 202001010000 3 yes
kill $live 2>/dev/null; wait $live 2>/dev/null

# The whole script is parsed before it runs: rewriting the file in place mid-run doesn't break it.
cp "$DS" "$tmp/ds-copy.sh"
mkdir -p "$tmp/bin3"
cat > "$tmp/bin3/opencode" <<'EOF'
#!/usr/bin/env bash
echo '{"type":"step_start","timestamp":1,"sessionID":"ses_s1","part":{}}'
printf 'echo BROKEN\nexit 9\n' > "$STUB_SCRIPT"   # same inode: what an in-place edit does
echo done > RESULT.md
EOF
chmod +x "$tmp/bin3/opencode"
echo '{}' > .orchestra/config.json
rm -rf .worktrees/r1/T1 .orchestra/r1/logs; git worktree prune; git branch -qD orchestra/r1/T1 2>/dev/null
out=$(PATH="$tmp/bin3:$PATH" STUB_SCRIPT="$tmp/ds-copy.sh" DISPATCH_POLL_S=1 bash "$tmp/ds-copy.sh" r1 T1 2>/dev/null); rc=$?
[[ $rc -eq 0 && "$(tail -1 <<<"$out")" == "DISPATCH T1 exit=0 result=yes log="* && "$out" != *BROKEN* ]] &&
  echo "ok   script edited mid-run -> the running dispatch is unaffected" ||
  { echo "FAIL edited mid-run: exit $rc, output: $out"; fail=1; }

# exec_prefix: dispatch re-runs itself through the prefix (here a stand-in for docker exec that runs
# its one argument with bash in the repo, stdin passed on), and maps log= back to this side.
cat > "$tmp/bin3/fakeexec" <<'EOF'
#!/usr/bin/env bash
echo "$*" > "$FAKE_ARGS"
case "$FAKE_MODE" in
  real) cd "$FAKE_ROOT" && exec bash -c "$1" ;;
  other) cat > /dev/null; echo "progress"; echo "DISPATCH T1 exit=0 result=yes log=/workspaces/app/.orchestra/r1/logs/T1.1.jsonl"; exit 0 ;;
  fail) echo "Error: container app-1 is not running" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/bin3/fakeexec"
echo "{\"exec_prefix\":\"$tmp/bin3/fakeexec\"}" > .orchestra/config.json
rm -rf .worktrees/r1/T1 .orchestra/r1/logs; git worktree prune; git branch -qD orchestra/r1/T1 2>/dev/null
git -C "$tmp/repo" restore -q --staged . 2>/dev/null
ex() { PATH="$tmp/bin3:$PATH" FAKE_ARGS="$tmp/fargs" FAKE_ROOT="$tmp/repo" FAKE_MODE=$1 STUB_SCRIPT=/dev/null DISPATCH_POLL_S=1 bash "$DS" r1 T1 2>/dev/null; }
out=$(ex real); rc=$?
[[ $rc -eq 0 && "$(tail -1 <<<"$out")" == "DISPATCH T1 exit=0 result=yes log="*"/repo/.orchestra/r1/logs/T1.1.jsonl" ]] &&
  grep -q "ORCHESTRA_IN_EXEC=1 bash -s -- r1 T1" "$tmp/fargs" && [[ -s .worktrees/r1/T1/RESULT.md ]] &&
  echo "ok   exec_prefix: runs through the prefix" || { echo "FAIL exec_prefix real: exit $rc, $out, args $(cat "$tmp/fargs")"; fail=1; }
out=$(ex other); rc=$?
[[ $rc -eq 0 && "$out" == progress* && "$(tail -1 <<<"$out")" == "DISPATCH T1 exit=0 result=yes log="*"/repo/.orchestra/r1/logs/T1.1.jsonl" ]] &&
  echo "ok   exec_prefix: log= mapped to this side's path" || { echo "FAIL exec_prefix mapping: $out"; fail=1; }
out=$(ex fail); rc=$?
[[ $rc -eq 2 && "$(tail -1 <<<"$out")" == "DISPATCH T1 exit=2 result=no log=-" ]] &&
  echo "ok   exec_prefix: prefix fails -> 2" || { echo "FAIL exec_prefix fail: exit $rc, $out"; fail=1; }

exit $fail
