#!/usr/bin/env bash
# Tests for plugins/orchestrated-skills/skills/claude-orchestrate-research/scripts/dispatch-research.sh.
# Stubs for `opencode` and `pi` on PATH replay canned JSONL, so no model runs.
# Every exit must end with "DISPATCH <id> exit=<rc> findings=<yes|no> log=<path>" (the skill reads it).
# Run: bash scripts/tests/test_dispatch_research.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DS="$HERE/../../plugins/orchestrated-skills/skills/claude-orchestrate-research/scripts/dispatch-research.sh"
tmp=$(mktemp -d); sleeper=; trap '[[ -n $sleeper ]] && kill $sleeper 2>/dev/null; rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export DISPATCH_RETRY_S=0
unset ORCHESTRA_LLM_URL ORCHESTRA_LLM_TOKEN_FILE
fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1: $2"; fail=1; }

# stub opencode: records its args, then plays $STUB (answer | fenced | empty | locked-once | startfail-once | crash)
mkdir -p "$tmp/bin"
cat > "$tmp/bin/opencode" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_DIR/args"
n=$(( $(cat "$STUB_DIR/calls" 2>/dev/null || echo 0) + 1 )); echo $n > "$STUB_DIR/calls"
step='{"type":"step_start","sessionID":"ses_1"}'
case "$STUB" in
  answer)  echo "$step"; echo '{"type":"text","sessionID":"ses_1","part":{"text":"draft"}}'
           echo "$step"; echo '{"type":"text","sessionID":"ses_1","part":{"text":null}}'   # opencode 2 emits these
           echo '{"type":"text","sessionID":"ses_1","part":{"text":"## Answer\nA [1]"}}' ;;
  fenced)  echo "$step"; echo '{"type":"text","sessionID":"ses_1","part":{"text":"```markdown\n## Answer\nB\n```\n"}}' ;;
  empty)   echo "$step" ;;
  locked-once) if [[ $n == 1 ]]; then echo "Error: database is locked"; exit 1; fi
           echo "$step"; echo '{"type":"text","sessionID":"ses_1","part":{"text":"## Answer\nafter retry"}}' ;;
  startfail-once) if [[ $n == 1 ]]; then   # opencode 2, two runs starting at once (empty sessionID)
             echo '{"type":"error","sessionID":"","error":{"message":"Standalone server exited before reporting readiness"}}'; exit 1; fi
           echo "$step"; echo '{"type":"text","sessionID":"ses_1","part":{"text":"## Answer\nafter start retry"}}' ;;
  crash)   echo "Error: boom"; exit 7 ;;
  progress) echo "$step"
           if [[ $n == 1 ]]; then echo '{"type":"text","sessionID":"ses_1","part":{"text":"I will now check the release notes."}}'
           else echo '{"type":"text","sessionID":"ses_1","part":{"text":"## Answer\nC [1]"}}'; fi ;;
  outoftime) echo "$step"   # killed by the task timeout while still reading, then asked for what it has
           if [[ $n == 1 ]]; then echo '{"type":"text","sessionID":"ses_1","part":{"text":"Reading page 4"}}'; exit 124
           else echo '{"type":"text","sessionID":"ses_1","part":{"text":"## Answer\nD [1]"}}'; fi ;;
  progress-always) echo "$step"; echo '{"type":"text","sessionID":"ses_1","part":{"text":"Still checking."}}' ;;
esac
EOF
chmod +x "$tmp/bin/opencode"
export PATH="$tmp/bin:$PATH" STUB_DIR="$tmp"

mkdir -p "$tmp/repo" && cd "$tmp/repo" && git init -q -b main && git commit -q --allow-empty -m init

# run <name> <want rc> <want findings> [args...]  (default args: r1 T1)
run() {
  local name=$1 want=$2 wantf=$3 out rc last; shift 3; [[ $# -gt 0 ]] || set -- r1 T1
  rm -f "$tmp/calls"
  out=$(bash "$DS" "$@" 2>/dev/null); rc=$?; last=$(tail -1 <<<"$out")
  if [[ $rc -eq $want && "$last" =~ ^DISPATCH\ T1\ exit=$want\ findings=$wantf\ log= ]]; then ok "$name"
  else no "$name" "exit $rc, last line: $last"; fi
}
F=runs/r1/findings/T1.md

run "missing task file -> 2" 2 no

mkdir -p runs/r1/tasks runs/.running && echo "# sub-question" > runs/r1/tasks/T1.md
echo '{"concurrency":1,"slot_wait_min":0}' > runs/config.json   # full house: fail at once, no wait
sleep 60 & sleeper=$!; echo $sleeper > runs/.running/T0.pid
run "no free slot -> 3" 3 no
kill $sleeper 2>/dev/null; wait $sleeper 2>/dev/null; sleeper=

ORCHESTRA_LLM_URL=http://127.0.0.1:9/v1 run "model server unreachable -> 4" 4 no
# Slots: a pid file from another container/host ("<pid> <where>") counts while its heartbeat is
# fresh, and is removed once stale; a dead pid from here is removed.
echo "999999 other-host/x" > runs/.running/T9.pid
run "pid from elsewhere, fresh -> no free slot" 3 no
touch -t 202001010000 runs/.running/T9.pid
ORCHESTRA_LLM_URL=http://127.0.0.1:9/v1 run "pid from elsewhere, stale -> removed" 4 no
[[ ! -e runs/.running/T9.pid ]] && ok "stale pid file removed" || no "stale pid" "kept"

# A path that answers small requests but drops large uploads (2026-11-29) must fail fast with 4,
# not let opencode retry for minutes; a healthy server must still pass the probe.
fake() { FAKE=$1 python3 "$HERE/fake_llm.py" > "$tmp/port" & fakepid=$!
  for _ in $(seq 50); do [[ -s "$tmp/port" ]] && break; sleep 0.1; done; }
export DISPATCH_LLM_PROBE_S=2
fake stall; ORCHESTRA_LLM_URL="http://127.0.0.1:$(cat "$tmp/port")/v1" run "large upload dropped -> 4" 4 no
kill $fakepid 2>/dev/null; wait $fakepid 2>/dev/null
fake ok; STUB=answer ORCHESTRA_LLM_URL="http://127.0.0.1:$(cat "$tmp/port")/v1" run "large upload answered -> runs" 0 yes
kill $fakepid 2>/dev/null; wait $fakepid 2>/dev/null; rm -f "$F"

STUB=answer run "answer -> 0, findings = text after the last step" 0 yes
[[ "$(cat $F)" == $'## Answer\nA [1]' ]] && ok "findings drop the earlier draft" || no "findings content" "$(cat $F)"
[[ "$(cat runs/r1/logs/T1.session 2>/dev/null)" == ses_1 ]] && ok "session id saved" || no "session id" "missing"
[[ ! -e runs/.running/r1.T1.pid ]] && ok "slot released" || no "slot" "pid file left"

STUB=fenced run "fenced answer -> 0" 0 yes
[[ "$(cat $F)" == $'## Answer\nB' ]] && ok "outer markdown fence dropped" || no "fence" "$(cat $F)"

STUB=answer run "--continue -> 0" 0 yes r1 T1 --continue
grep -qx -- --session "$tmp/args" && grep -qx ses_1 "$tmp/args" && ok "--continue reuses the session" \
  || no "--continue" "no --session ses_1 in args"
[[ -f runs/r1/logs/T1.2.jsonl ]] && ok "new log per attempt" || no "log numbering" "$(ls runs/r1/logs)"

rm -f $F; STUB=empty run "empty answer -> findings=no" 0 no
[[ ! -e $F ]] && ok "no findings file for an empty answer" || no "empty" "file written"

STUB=locked-once run "database locked -> retried" 0 yes
[[ "$(cat "$tmp/calls")" == 2 ]] && ok "retried once" || no "retry count" "$(cat "$tmp/calls")"

STUB=startfail-once run "opencode 2 start failure (empty sessionID) -> retried" 0 yes
[[ "$(cat "$tmp/calls")" == 2 ]] && ok "start failure retried once" || no "start retry count" "$(cat "$tmp/calls")"

STUB=crash run "opencode exit code passed through" 7 no

# A progress note instead of findings: one more run in the same session with a nudge.
rm -f "$F"; STUB=progress run "progress note -> nudged once, findings" 0 yes
[[ "$(cat "$tmp/calls")" == 2 && "$(cat $F)" == $'## Answer\nC [1]' ]] && grep -qx ses_1 "$tmp/args" &&
  grep -q "was not the findings" "$tmp/args" && ok "nudge resumes the session" || no "nudge" "calls $(cat "$tmp/calls"), $(cat $F 2>/dev/null)"
rm -f "$F"; STUB=progress-always run "still no findings after the nudge -> findings=no" 0 no
[[ "$(cat "$tmp/calls")" == 2 && ! -e $F ]] && ok "nudged only once, no findings file" || no "nudge once" "calls $(cat "$tmp/calls")"
rm -f "$F"; STUB=outoftime run "out of time -> partial findings saved" 0 yes
[[ "$(cat "$tmp/calls")" == 2 && "$(cat $F)" == $'## Answer\nD [1]' ]] && grep -qx ses_1 "$tmp/args" &&
  ok "salvage resumes the session" || no "salvage" "calls $(cat "$tmp/calls"), $(cat $F 2>/dev/null)"
[[ ! -e runs/.running/r1.T1.pid ]] && ok "slot released after the nudge" || no "slot" "pid file left"

# implementer pi: stub pi records its args, then plays $STUB (answer | error). Findings = the text of
# its last assistant message; a model error in the log (pi exits 0 anyway) -> 4.
cat > "$tmp/bin/pi" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_DIR/piargs"
sd=$(sed -n '/^--session-dir$/{n;p;}' "$STUB_DIR/piargs"); mkdir -p "$sd" && touch "$sd/s.jsonl"
echo '{"type":"session","id":"pi-1"}'
case "$STUB" in
  answer) echo '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"draft"}]}}'
          echo '{"type":"message_end","message":{"role":"user","content":"tool result"}}'
          echo '{"type":"message_end","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hm"},{"type":"text","text":"## Answer\nP [1]"}]}}' ;;
  error)  echo '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"Connection error.: bad port","content":[]}}' ;;
esac
EOF
chmod +x "$tmp/bin/pi"
echo '{"implementer":"pi"}' > runs/config.json; rm -rf runs/r1/logs "$F"
STUB=answer run "implementer pi -> 0, findings = last assistant text" 0 yes
[[ "$(cat $F)" == $'## Answer\nP [1]' ]] && ok "pi findings content" || no "pi findings" "$(cat $F)"
for want in pi-guard.ts worker-research --no-approve "read,bash,grep,find,ls"; do
  grep -qF -- "$want" "$tmp/piargs" || no "pi args" "missing $want"
done
grep -q "^@.*/runs/r1/tasks/T1.md$" "$tmp/piargs" && ok "pi gets the task file" || no "pi task" "no @task arg"
grep -qx -- -c "$tmp/piargs" && no "pi first run" "resumes a session" || ok "pi first run starts fresh"
STUB=answer run "implementer pi --continue -> 0" 0 yes r1 T1 --continue
grep -qx -- -c "$tmp/piargs" && grep -q "Notes from review" "$tmp/piargs" && ok "pi --continue resumes its session" ||
  no "pi --continue" "no -c / review message"
rm -f "$F"; STUB=error run "pi model error (exit 0) -> 4" 4 no
echo '{"implementer":"claude"}' > runs/config.json
run "unknown implementer -> 2" 2 no

exit $fail
