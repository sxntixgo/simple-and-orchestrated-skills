#!/usr/bin/env bash
# Tests for claude-dispatch/scripts/context-check.sh: a worker whose configured context window is larger
# than one request's share of the server's context (context_length / parallel) is refused with exit 2.
# Run: bash scripts/tests/test_context_check.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CC="$HERE/../../plugins/orchestrated-skills/skills/claude-dispatch/scripts/context-check.sh"
tmp=$(mktemp -d); fakepid=; trap 'kill $fakepid 2>/dev/null; rm -rf "$tmp"' EXIT
fail=0
check() {  # check <name> <expected exit> <implementer>
  local name=$1 want=$2 rc; shift 2
  bash "$CC" "$1" local/m1 2>"$tmp/err"; rc=$?
  if [[ $rc -eq $want ]]; then echo "ok   $name"; else echo "FAIL $name: exit $rc ($(cat "$tmp/err"))"; fail=1; fi
}
# Server: m1 loaded with 120000 tokens over 3 slots -> 40000 per request.
FAKE_MODELS='{"models":[{"key":"x","loaded_instances":[{"id":"m1","config":{"context_length":120000,"parallel":3}}]}]}' \
  python3 "$HERE/fake_llm.py" > "$tmp/port" & fakepid=$!
for _ in $(seq 50); do [[ -s "$tmp/port" ]] && break; sleep 0.1; done
export ORCHESTRA_LLM_URL="http://127.0.0.1:$(cat "$tmp/port")/v1"

oc() { printf '{"provider":{"local":{"models":{"m1":{%s}}}}}' "$1" > "$tmp/oc.json"; }
export OPENCODE_CONFIG="$tmp/oc.json"
oc '"limit":{"context":36000,"output":8000}'; check "opencode within the slot -> 0" 0 opencode
oc '"limit":{"context":120000,"output":8000}'; check "opencode above the slot -> 2" 2 opencode
grep -q "40000 per request" "$tmp/err" && echo "ok   message names the per-request size" || { echo "FAIL message: $(cat "$tmp/err")"; fail=1; }
oc '"name":"m1"'; check "opencode without a limit -> 2" 2 opencode
DISPATCH_SKIP_CONTEXT_CHECK=1 check "skip switch -> 0" 0 opencode

mkdir -p "$tmp/pi"; export PI_CODING_AGENT_DIR="$tmp/pi"
pim() { printf '{"providers":{"local":{"models":[{"id":"m1","contextWindow":%s}]}}}' "$1" > "$tmp/pi/models.json"; }
pim 36000; check "pi within the slot -> 0" 0 pi
pim 262144; check "pi above the slot -> 2" 2 pi

oc '"limit":{"context":999999}'
bash "$CC" opencode local/other 2>/dev/null && echo "ok   model not loaded -> skipped" || { echo "FAIL unloaded model refused"; fail=1; }
ORCHESTRA_LLM_URL= check "no model server configured -> 0" 0 opencode
kill $fakepid 2>/dev/null; wait $fakepid 2>/dev/null; fakepid=
python3 "$HERE/fake_llm.py" > "$tmp/port" & fakepid=$!   # no native list (not LM Studio)
for _ in $(seq 50); do [[ -s "$tmp/port" ]] && break; sleep 0.1; done
ORCHESTRA_LLM_URL="http://127.0.0.1:$(cat "$tmp/port")/v1" check "server without the native list -> skipped" 0 opencode
exit $fail
