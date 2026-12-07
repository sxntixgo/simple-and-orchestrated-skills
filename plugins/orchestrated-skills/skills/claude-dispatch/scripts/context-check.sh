#!/usr/bin/env bash
# context-check.sh <implementer> <provider/model>
# Refuses (exit 2) when the worker's configured context window is larger than what the model server
# really gives one request. LM Studio (llama.cpp) splits a model's context_length across its parallel
# slots, so a model loaded with 262144 tokens and parallel 3 serves ~87k per request. A worker that
# believes it has 262k never compacts its history and dies with "Context size has been exceeded"
# (2026-12-06: tasks failed at ~50-65k).
#
# Checked only when ORCHESTRA_LLM_URL is set and the server answers LM Studio's native
# GET <base>/api/v1/models with the model loaded; anything else is skipped (exit 0) with a note.
# Declared window: opencode  .provider[p].models[m].limit.context in ${OPENCODE_CONFIG:-~/.config/opencode/opencode.json}
#                  pi        .providers[p].models[] (id m) .contextWindow in ${PI_CODING_AGENT_DIR:-~/.pi/agent}/models.json
# Set DISPATCH_SKIP_CONTEXT_CHECK=1 to skip.
set -uo pipefail
impl="${1:?implementer}"; full="${2:?provider/model}"
note() { echo "context-check: $*" >&2; }
[[ "${DISPATCH_SKIP_CONTEXT_CHECK:-}" == 1 || -z "${ORCHESTRA_LLM_URL:-}" ]] && exit 0
prov="${full%%/*}"; mid="${full#*/}"

auth=(); tok="${ORCHESTRA_LLM_TOKEN_FILE:-}"
[[ -n "$tok" && -r "$tok" ]] && auth=(-H "Authorization: Bearer $(cat "$tok")")
base="${ORCHESTRA_LLM_URL%/}"; base="${base%/v1}"
info=$(curl -s -m 15 ${auth[@]+"${auth[@]}"} "$base/api/v1/models" 2>/dev/null) || { note "no native model list; skipped"; exit 0; }
read -r ctx par < <(jq -r --arg m "$mid" '
  [.models[]? | .loaded_instances[]? | select(.id == $m) | .config // {}] | first // empty
  | "\(.context_length // 0) \(.parallel // 1)"' <<<"$info" 2>/dev/null)
if [[ -z "${ctx:-}" || "$ctx" == 0 ]]; then note "$mid not loaded or no context_length reported; skipped"; exit 0; fi
per=$(( ctx / (par > 0 ? par : 1) ))

case "$impl" in
  opencode) f="${OPENCODE_CONFIG:-$HOME/.config/opencode/opencode.json}"
            q='.provider[$p].models[$m].limit.context // empty' ;;
  pi)       f="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/models.json"
            q='[.providers[$p].models[]? | select(.id == $m) | .contextWindow] | first // empty' ;;
  *) exit 0 ;;
esac
[[ -r "$f" ]] || { note "$f not readable; skipped"; exit 0; }
declared=$(jq -r --arg p "$prov" --arg m "$mid" "$q" "$f" 2>/dev/null) \
  || { note "$f is not plain JSON; skipped"; exit 0; }
if [[ -z "$declared" ]]; then
  echo "context-check: $impl declares no context window for $full in $f, so it never compacts; the server gives ${per} tokens per request ($ctx / $par slots). Set it to about $(( per * 9 / 10 ))" >&2
  exit 2
fi
if (( declared > per )); then
  echo "context-check: $impl declares a ${declared}-token context for $full ($f), but the server gives ${per} per request ($ctx split over $par parallel slots). Set it to about $(( per * 9 / 10 )) or fewer" >&2
  exit 2
fi
exit 0
