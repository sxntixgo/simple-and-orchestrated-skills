#!/usr/bin/env bash
# Tests for plugins/orchestrated-skills/skills/claude-review-merge/scripts/review-check.sh
# Builds a throwaway repo with one orchestration task and worktree, then checks the verdict line
# and exit code for: a clean pass, a qualified "may change (append only):" line, an out-of-scope
# file, a failing task test, and a task with no test command.
# Run: bash scripts/tests/test_review_check.sh
set -uo pipefail
RC="$(cd "$(dirname "$0")/../.." && pwd)/plugins/orchestrated-skills/skills/claude-review-merge/scripts/review-check.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fail=0
check() {  # check <name> <expected exit> <expected substring of last line>
  local out rc last; out=$(cd "$tmp/repo" && bash "$RC" r1 T1 2>&1); rc=$?; last=$(tail -1 <<<"$out")
  if [[ $rc -eq $2 && "$last" == *"$3"* ]]; then echo "ok   $1"; else echo "FAIL $1: exit $rc, last: $last"; fail=1; fi
}

mkdir -p "$tmp/repo" && cd "$tmp/repo" && git init -q -b main && git commit -q --allow-empty -m init
mkdir -p .orchestra/r1/tasks
echo '{"test_cmd":"test -f a.txt && echo 3 passed","lint_cmd":"true"}' > .orchestra/config.json
cat > .orchestra/r1/tasks/T1.task.md <<'EOF'
---
id: T1
---
# goal
## Files
- may change: `src/x.py`, tests/*.py
- may create: a.txt
- may change (append only): notes.md
## Done when
- `grep -q hello a.txt && echo "1 passed"` passes
## Out of scope
EOF
printf '.orchestra/\n.worktrees/\n' >> .git/info/exclude
git worktree add -q -b orchestra/r1/T1 .worktrees/r1/T1 main
wt=.worktrees/r1/T1

echo hello > $wt/a.txt; echo done > $wt/RESULT.md
check "clean pass" 0 "scope=ok result=yes task=pass suite=pass lint=pass"

echo note > $wt/notes.md
check "qualified may-change line" 0 "scope=ok"
rm -f $wt/notes.md

mkdir -p $wt/other && echo x > $wt/other/y.py
check "out-of-scope file" 1 "scope=1-out"
rm -rf $wt/other

echo bye > $wt/a.txt
check "failing task test" 1 "task=fail"
echo hello > $wt/a.txt

# A suite that reports skipped tests gets a "skipped:" line (a skip is not proof).
cp .orchestra/config.json "$tmp/cfg"
echo '{"test_cmd":"echo \"3 passed, 2 skipped\""}' > .orchestra/config.json
out=$(bash "$RC" r1 T1 2>&1)
grep -q "^SUITE skipped: 3 passed, 2 skipped" <<<"$out" && echo "ok   skipped tests reported" ||
  { echo "FAIL skipped tests not reported: $out"; fail=1; }
# exec_prefix: the commands run through the prefix (a stand-in for docker exec: runs its one
# argument with bash in the repo root), in the task's worktree.
cat > "$tmp/fakeexec" <<'EOF'
#!/usr/bin/env bash
echo "$1" >> "$FAKE_LOG"; cd "$FAKE_ROOT" && exec bash -c "$1"
EOF
chmod +x "$tmp/fakeexec"
echo "{\"exec_prefix\":\"$tmp/fakeexec\",\"test_cmd\":\"test -f a.txt && echo 3 passed\"}" > .orchestra/config.json
out=$(cd "$tmp/repo" && FAKE_LOG="$tmp/flog" FAKE_ROOT="$tmp/repo" bash "$RC" r1 T1 2>&1); rc=$?
[[ $rc -eq 0 && "$(tail -1 <<<"$out")" == *"task=pass suite=pass"* && $(grep -c '^cd .worktrees/r1/T1 && ' "$tmp/flog") -eq 2 ]] &&
  echo "ok   exec_prefix runs the commands through the prefix" || { echo "FAIL exec_prefix: exit $rc, $out; $(cat "$tmp/flog")"; fail=1; }
cp "$tmp/cfg" .orchestra/config.json

sed -i.bak '/^## Done when/,/^## Out/{/`/d;}' .orchestra/r1/tasks/T1.task.md
check "no task test command" 1 "task=none"

exit $fail
