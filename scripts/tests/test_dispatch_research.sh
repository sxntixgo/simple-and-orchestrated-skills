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
  if [[ $rc -eq $want && "$last" =~ ^DISPATCH\ ${2:-T1}\ exit=$want\ findings=$wantf\ log= ]]; then ok "$name"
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
grep -A1 -x -- --model "$tmp/piargs" | grep -qx atlas/qwen3.8-flash-next && ok "pi uses the default model" || no "pi model" "$(grep -A1 -x -- --model "$tmp/piargs")"
rm -rf runs/r1/logs "$F"
RA_RESEARCH_MODEL=atlas/qwen4-35b-a3b STUB=answer run "RA_RESEARCH_MODEL -> 0" 0 yes
grep -A1 -x -- --model "$tmp/piargs" | grep -qx atlas/qwen4-35b-a3b && ok "RA_RESEARCH_MODEL wins over the config" ||
  no "RA_RESEARCH_MODEL" "$(grep -A1 -x -- --model "$tmp/piargs")"
STUB=answer run "implementer pi --continue -> 0" 0 yes r1 T1 --continue
grep -qx -- -c "$tmp/piargs" && grep -q "Notes from review" "$tmp/piargs" && ok "pi --continue resumes its session" ||
  no "pi --continue" "no -c / review message"
rm -f "$F"; STUB=error run "pi model error (exit 0) -> 4" 4 no

# id "solo": the reply is the report; own rules, no worker skill, a bigger window in a private settings copy.
cat > "$tmp/bin/pi" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_DIR/calls" 2>/dev/null || echo 0) + 1 )); echo $n > "$STUB_DIR/calls"
printf '%s\n' "$@" > "$STUB_DIR/piargs"; echo "$PI_CODING_AGENT_DIR" > "$STUB_DIR/pidir"
jq -r '.providers.atlas.models[0] | "\(.contextWindow) \(.maxTokens)"' "$PI_CODING_AGENT_DIR/models.json" > "$STUB_DIR/ctx"
sd=$(sed -n '/^--session-dir$/{n;p;}' "$STUB_DIR/piargs"); mkdir -p "$sd" && touch "$sd/s.jsonl"
if [[ "$STUB" == solo-late && $n == 1 ]]; then exit 124; fi
if [[ "$STUB" == solo-long ]]; then
  if [[ $n == 1 ]]; then printf '{"type":"message_end","message":{"role":"assistant","stopReason":"length","content":[{"type":"text","text":"# Report\\n## Table\\n%0700d\\n- whole line\\n- I did"}]}}\n' 0
  else printf '{"type":"message_end","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"- I did not find a trial.\\n- The end."}]}}\n'; fi; exit 0
fi
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"# Report\\n## Table\\n| a | b |\\n%0700d"}]}}\n' 0
EOF
mkdir -p "$tmp/piagent"; echo '{"providers":{"atlas":{"models":[{"id":"qwen3.8-flash-next","contextWindow":80000}]}}}' > "$tmp/piagent/models.json"
export PI_CODING_AGENT_DIR="$tmp/piagent"; cp runs/r1/tasks/T1.md runs/r1/tasks/solo.md; S=runs/r1/findings/solo.md
F_was="$F"; F="$S"; rm -f "$tmp/calls"
STUB=solo run "solo -> report saved" 0 yes r1 solo
grep -q "Your final reply IS the report" runs/r1/logs/pi-solo.md && ! grep -qF worker-research "$tmp/piargs" &&
  ok "solo gets its own rules" || no "solo rules" "wrong system prompt"
[[ "$(cat "$tmp/ctx")" == "160000 40000" && "$(jq '.providers.atlas.models[0].contextWindow' "$tmp/piagent/models.json")" == 80000 && ! -e "$(cat "$tmp/pidir")" ]] &&
  ok "solo window raised in a private copy, copy deleted" || no "solo window" "ctx $(cat "$tmp/ctx"), dir $(cat "$tmp/pidir")"
rm -f "$S" "$tmp/calls"; STUB=solo-late run "solo out of time -> report from what it has" 0 yes r1 solo
[[ "$(cat "$tmp/calls")" == 2 ]] && grep -q "Time is up" "$tmp/piargs" && grep -qx -- -c "$tmp/piargs" && ok "solo salvage resumes the session" || no "solo salvage" "calls $(cat "$tmp/calls")"
rm -f "$S" "$tmp/calls"; STUB=solo-long run "solo report longer than one reply -> 0" 0 yes r1 solo
[[ "$(cat "$tmp/calls")" == 2 && "$(tail -3 "$S")" == $'- whole line\n- I did not find a trial.\n- The end.' ]] && grep -q 'starts with "- I did"' "$tmp/piargs" &&
  ok "the rest is joined at the broken line" || no "long report" "$(tail -3 "$S")"
cp "$tmp/bin/pi" "$tmp/pi.solo"
# Table check: a value that is on no page near its row's name goes back once, with what the page says; what stays
# unconfirmed is listed in the report. The stub invents two of six ingredients and corrects one.
cat > "$tmp/bin/pi" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_DIR/piargs"; n=$(($(cat "$STUB_DIR/calls" 2>/dev/null || echo 0) + 1)); echo "$n" > "$STUB_DIR/calls"
sd=$(sed -n '/^--session-dir$/{n;p;}' "$STUB_DIR/piargs"); mkdir -p "$sd" && touch "$sd/s.jsonl"
say() { jq -nc --arg t "$1" '{type:"message_end",message:{role:"assistant",content:[{type:"text",text:$t}]}}'; }
page=$'| 1. | Alhemo | concizumab-mtci | 12/20/2024 |\n| 2. | Vyloy | zolbetuximab-clzb | 10/18/2024 |\n| 3. | Ojemda | tovorafenib | 4/23/2024 |\n| 4. | Voydeya | danicopan | 3/29/2024 |\n| 5. | Duvyzat | givinostat | 3/21/2024 |\n| 6. | Rezdiffra | resmetirom | 3/14/2024 |'
row() { echo "| $1 | $2 | $3 | Yes |"; }
rows="$(row Ojemda tovorafenib 2024-04-23; row Voydeya danicopan 2024-03-29; row Duvyzat givinostat 2024-03-21; row Rezdiffra resmetirom 2024-03-14)"
if [[ $n == 1 && "$STUB" == cites* ]]; then
  fetched() { jq -nc --arg u "$1" '{type:"tool_execution_start",toolCallId:$u,args:{command:("fetch-text \u0027"+$u+"\u0027")}}'
              jq -nc --arg u "$1" --arg t "SOURCE: $1
$2" '{type:"tool_execution_end",toolCallId:$u,isError:false,result:{content:[{type:"text",text:$t}]}}'; }
  fetched https://a.example/study "Gamified apps had a small to medium effect on activity (Hedges g=0.42, 1,234 people)."
  fetched https://b.example/App "Our Backburner is the holding area for anything that is not actionable right now."
  say "## Answer
Games help a little. $(printf 'filler %.0s' {1..100})

The study found \"a trivial to small effect on daily activity\" in 1,234 people ([study](https://a.example/study)). It says a \"small to medium effect on activity\" ([study](https://a.example/study)).

| App | What it does |
|---|---|
| Marvin | \"The holding area for anything that is not actionable\" [a](https://a.example/study) |
| Other | 87.5% of users stay [b](https://b.example/App) |
| Sum | 1,234 + 1,000 = 2,234 people [b](https://b.example/App) |

## Not verified
None.

## Notes
The end."
elif [[ $n == 1 && "$STUB" == count* ]]; then
  say "## Answer
There are 21 drugs in total. $(printf 'filler %.0s' {1..100})

| Brand | Ingredient | Approved | Orphan |
|---|---|---|---|
$(for i in {1..20}; do row "Drug$i" Yes "2024-03-$((i + 10))"; done)
$(row Nodrug "not found" "not found" | sed 's/Yes/not found/')

The end."
elif [[ $n == 1 && "$STUB" == blanks ]]; then
  say "## Answer
$(printf 'filler %.0s' {1..100})

| Brand | Ingredient | Approved | Orphan |
|---|---|---|---|
$(for i in {1..12}; do row "Drug$i" "not found" Yes; done)

Round 1."
elif [[ $n == 1 ]]; then
  jq -nc --arg t "$page" '{type:"tool_execution_end",isError:false,result:{content:[{type:"text",text:$t}]}}'
  say "## Answer
Six drugs were approved, and this sentence only makes the stub report long enough to count as a report. $(printf 'filler %.0s' {1..80})

| Brand | Ingredient | Approved | Orphan |
|---|---|---|---|
$(row '**[Alhemo](https://a.example/?q=name:(A+OR+B)&n=1)**' tirzepatide 2024-12-20)
$(row Vyloy ormeloxifene 2024-10-18)
$rows
$(for i in 1 2 3 4 5 6; do row "Drug$i" "not found" "not found"; done)

## Not verified
None.

## Notes
The end."
elif [[ "$STUB" == table-dead ]]; then exit 1
elif [[ "$STUB" == cites-dead ]]; then exit 1
elif [[ "$STUB" == cites ]]; then say '1: The study found a "small to medium effect on activity" in 1,234 people ([study](https://a.example/study)).
2: "The holding area for anything that is not actionable" [b](https://b.example/App)
3: 90% stay | with a bar [b](https://b.example/App)'
elif [[ "$STUB" == count ]]; then say "| Drug21 | Yes | 2024-03-31 | No |
| Drug2 | Yes | 2024-03-02 | No |"
elif [[ "$STUB" == count-none ]]; then say "none missing"
elif [[ "$STUB" == blanks ]]; then
  say "## Answer
$(printf 'filler %.0s' {1..100})

| Brand | Ingredient | Approved | Orphan |
|---|---|---|---|
$(for i in {1..12}; do if (( n == 2 && i < 6 )); then row "Drug$i" "not found" Yes; else row "Drug$i" Yes No; fi; done)

Round $n."
else say "$(row Alhemo concizumab-mtci 2024-12-20)"; fi
EOF
rm -f "$S" "$tmp/calls" runs/r1/logs/solo.*.jsonl; STUB=table run "invented table values -> 0" 0 yes r1 solo
[[ "$(cat "$tmp/calls")" == 2 ]] && grep -qx -- -c "$tmp/piargs" && grep -q 'Alhemo.*tirzepatide' "$tmp/piargs" && grep -q 'concizumab-mtci' "$tmp/piargs" && ! grep -q '^- .*Ojemda' "$tmp/piargs" &&
  ok "only the doubtful rows go back, with the page's line" || no "table check" "calls $(cat "$tmp/calls")"
grep -q '^| Alhemo | concizumab-mtci' "$S" && ! grep -q tirzepatide "$S" && ok "the corrected row is in the report" || no "table merge" "$(grep -i alhemo "$S")"
[[ "$(sed -n '/^## Not verified/,/^## Notes/p' "$S")" == *'- Vyloy: Ingredient "ormeloxifene"'* && "$(tail -1 "$S")" == "The end." ]] && ok "what stays unconfirmed is listed" || no "table note" "$(tail -9 "$S")"
rm -f "$S" "$tmp/calls" runs/r1/logs/solo.*.jsonl; STUB=table-dead run "a failed correction keeps the report" 0 yes r1 solo
grep -q '^- .*Alhemo.*tirzepatide' "$S" && ok "and lists both rows" || no "table fallback" "$(tail -9 "$S")"
rm -rf "$S" "$tmp/calls" runs/r1/logs/solo.*.jsonl; STUB=blanks run "a table with many blanks goes back to research" 0 yes r1 solo
[[ "$(cat "$tmp/calls")" == 3 && "$(tail -1 "$S")" == "Round 3." ]] && ok "until they are filled, twice at most" || no "blanks" "calls $(cat "$tmp/calls"), $(tail -1 "$S")"
rm -rf "$S" "$tmp/calls" runs/r1/logs/solo.*.jsonl; STUB=count run "a missing row is asked for" 0 yes r1 solo
grep -q "the table has 20 rows, the text says 21" "$tmp/piargs" && [[ "$(grep -c '^| Drug' "$S")" == 21 && "$(grep -A1 '^| Drug21 ' "$S" | tail -1)" == "| Nodrug"* ]] && ! grep -q "Row count" "$S" &&
  ok "and added once, before the items that do not exist" || no "row count" "$(grep '^|' "$S" | tail -4)"
rm -rf "$S" "$tmp/calls" runs/r1/logs/solo.*.jsonl; STUB=count-none run "no row found" 0 yes r1 solo
grep -q '^\*\*Row count.\*\* The long table has 20 rows, but the text says 21' "$S" && ok "the report says that the count differs" || no "count note" "$(tail -4 "$S")"
# Citation check: a quote that is not on the page cited, and a number that is on no page, go back once.
rm -rf "$S" "$tmp/calls" runs/r1/logs/solo.*.jsonl; STUB=cites run "quotes and numbers not on the pages cited" 0 yes r1 solo
[[ "$(cat "$tmp/calls")" == 2 && "$(grep -c '^   doubtful: ' "$tmp/piargs")" == 3 ]] && grep -q 'the page says: .*small to medium effect' "$tmp/piargs" && grep -q 'not on the page cited, but on https://b.example/App' "$tmp/piargs" && grep -q 'the number 87.5% is on no page' "$tmp/piargs" &&
  ok "only those go back, with what the page says" || no "cites" "$(grep -A2 '^[0-9]\. ' "$tmp/piargs")"
! grep -q 'trivial to small' "$S" && grep -q '^| Marvin | "The holding area.*b.example/App) |$' "$S" && grep -q '^| Other | 87.5% of users' "$S" && ok "corrections are put in place; one that would break the table is not" || no "cites merge" "$(grep -E '^The study|^\|' "$S")"
[[ "$(sed -n '/^## Not verified/,/^## Notes/p' "$S")" == *'87.5% of users stay b: the number 87.5% is on no page read'* && "$(tail -1 "$S")" == "The end." ]] && ok "what stays unconfirmed is listed (citations)" || no "cites note" "$(tail -9 "$S")"
rm -rf "$S" "$tmp/calls" runs/r1/logs/solo.*.jsonl; STUB=cites-dead run "no answer to the citation check" 0 yes r1 solo
[[ "$(sed -n '/^## Not verified/,/^## Notes/p' "$S" | grep -c '^- ')" == 3 ]] && ok "the report is kept, all three listed" || no "cites dead" "$(tail -9 "$S")"
cp "$tmp/pi.solo" "$tmp/bin/pi"
# run-research.sh solo: brief.md in, report.md out; a used run name is refused.
RR="$(dirname "$DS")/run-research.sh"; mkdir -p runs/r2; echo "Q?" > runs/r2/brief.md; rm -f "$tmp/calls"
STUB=solo bash "$RR" solo r2 >/dev/null; out=$(WAIT_S=30 bash "$RR" wait r2 | tail -1)
[[ -s runs/r2/report.md && "$out" == *"findings=solo missing= draft=yes running=0" ]] && ok "run-research solo -> report.md" || no "run solo" "$out"
out=$(bash "$RR" publish r2 'A/B: "x" title' health news); P="reports/$(date +%F) AB x title.md"
[[ "$out" == "PUBLISHED $P" ]] && cmp -s "$P" runs/r2/report.md && grep -qx 'tags: \[health, news\]' "$P" && grep -q '^# Report' "$P" &&
  ok "publish -> frontmatter, same bytes in reports/" || no "publish" "$out"
bash "$RR" publish r2 'AB x title' >/dev/null 2>&1; [[ $? == 2 ]] && ok "publish never overwrites" || no "publish twice" "accepted"
err=$(bash "$RR" publish r2 'Another title' 2>&1); [[ $? == 2 && "$err" == *"already published as $P"* && ! -e "reports/$(date +%F) Another title.md" ]] && ok "an old report is not published again" || no "publish again" "$err"
mkdir -p runs/r2-2; touch runs/r2-2/run.ids
# --from: the researcher gets the earlier report without its frontmatter, and is asked for a complete new version
mkdir -p runs/r5; echo "you missed X" > runs/r5/brief.md; printf -- '---\ntype: research\n---\n\n## Answer\nOld\n\n---\n\nrest\n' > runs/r2/report.md.bak; cp runs/r2/report.md runs/r2/report.keep; cp runs/r2/report.md.bak runs/r2/report.md
STUB=solo bash "$RR" solo r5 --from r2 >/dev/null; WAIT_S=30 bash "$RR" wait r5 >/dev/null; T=runs/r5/tasks/solo.md
grep -q "you missed X" $T && grep -q "complete" $T && grep -qx Old $T && grep -qx rest $T && ! grep -q "type: research" $T && ! grep -q "earlier-report" runs/r5/brief.md && ok "solo --from hands over the earlier report" || no "solo --from" "$(cat $T)"
mv runs/r2/report.keep runs/r2/report.md; rm runs/r2/report.md.bak; mkdir -p runs/r6; echo q > runs/r6/brief.md
for bad in "" nope r6 ../r2 "r2/../r2"; do out=$(bash "$RR" solo r6 --from "$bad" 2>&1); [[ $? == 2 && "$out" == "NOT STARTED"* && ! -e runs/r6/run.ids ]] && ok "solo --from '$bad' refused" || no "solo --from '$bad'" "$out"; done
# Files a user attached, and files only: both reach the task; files only leaves the researcher no command tool.
up="$tmp/up"; mkdir -p "$up" runs/r7 runs/r8 runs/r9; echo q | tee runs/r7/brief.md runs/r8/brief.md > runs/r9/brief.md; echo '- /x/1.txt: "a.pdf" (PDF, 5 characters)' > "$up/index.md"
RA_CHAT_FILES="$up" STUB=solo bash "$RR" solo r7 >/dev/null; WAIT_S=30 bash "$RR" wait r7 >/dev/null; T=runs/r7/tasks/solo.md
grep -qF '"a.pdf"' $T && ! grep -q "## Files only" $T && grep -qx read,bash,grep,find,ls "$tmp/piargs" && ok "attached files are in the task" || no "attached files" "$(cat $T)"
RA_CHAT_FILES="$up" RA_NO_WEB=1 STUB=solo bash "$RR" solo r8 >/dev/null; WAIT_S=30 bash "$RR" wait r8 >/dev/null
grep -q "## Files only" runs/r8/tasks/solo.md && grep -qx read,grep,find,ls "$tmp/piargs" && ok "files only: no command tool" || no "files only" "$(cat "$tmp/piargs")"
RA_CHAT_FILES= STUB=solo bash "$RR" solo r9 >/dev/null; WAIT_S=30 bash "$RR" wait r9 >/dev/null; [[ "$(cat runs/r9/tasks/solo.md)" == q ]] && ok "no files, no section" || no "no files" "$(cat runs/r9/tasks/solo.md)"
mkdir -p runs/r10/tasks; cp runs/r1/tasks/T1.md runs/r10/tasks/; out=$(RA_NO_WEB=1 bash "$RR" start r10 2>&1); [[ $? == 2 && "$out" == "NOT STARTED"* ]] && ok "files only refuses start" || no "files only start" "$out"
out=$(RA_NO_WEB=1 RA_RESEARCH_IMPLEMENTER=opencode bash "$DS" r1 T1 2>/dev/null); [[ $? == 2 ]] && ok "files only refuses opencode" || no "files only opencode" "$out"
err=$(bash "$RR" solo r2 2>&1); [[ $? == 2 && "$err" == "NOT STARTED"*"runs/r2-3/brief.md"*"solo r2-3" ]] && ok "solo refuses a used run and names a free one" || no "solo reuse" "$err"
out=$(WAIT_S=20 bash "$RR" wait r2); [[ "$out" == *"draft=yes running=0" && "$out" != *"stopped without"* ]] && ok "a second wait shows the report again" || no "second wait" "$out"
# A working researcher says so (a chat once took the silence for a stall); a dead one ends the wait.
mkdir -p runs/r3/tasks; echo solo > runs/r3/run.ids; echo "$$ $(( $(date +%s) - 1500 ))" > runs/r3/solo.pid
out=$(WAIT_S=1 bash "$RR" wait r3); [[ "$out" == *"alive and working, 25 min so far"*"running=1" ]] && ok "wait says the researcher is working" || no "wait progress" "$out"
true & dead=$!; wait "$dead"; echo "$dead $(date +%s)" > runs/r3/solo.pid
out=$(WAIT_S=20 bash "$RR" wait r3); [[ "$out" == *"stopped without finishing"*"draft=no running=0" ]] && ok "a dead researcher ends the wait" || no "dead researcher" "$out"
F="$F_was"; unset PI_CODING_AGENT_DIR
echo '{"implementer":"claude"}' > runs/config.json
run "unknown implementer -> 2" 2 no

exit $fail
