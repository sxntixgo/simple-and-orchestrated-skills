# pi.sh — sourced by dispatch.sh and dispatch-research.sh when "implementer" is "pi".

# pi_find: sets pi_bin (PATH, else ~/.local/node/bin/pi) and puts its directory on PATH, where pi's
# node lives. Returns 1 when pi is missing.
pi_find() {
  pi_bin="$(command -v pi || echo "$HOME/.local/node/bin/pi")"
  [[ -x "$pi_bin" ]] || return 1
  PATH="$(dirname "$pi_bin"):$PATH"
}

# pi_prompt <agent.md> <out>: the agent's rules without the opencode frontmatter (pi has no agent
# files; the rules go in with --append-system-prompt, the permissions are pi-guard.ts).
pi_prompt() { awk 'NR==1 && /^---$/ {f=1; next} f && /^---$/ {f=0; next} !f' "$1" > "$2"; }

# pi_rc <log> <rc>: the exit code to report. pi exits 0 even when every model call failed (server
# down, 401, unknown model: measured 2026-11-29, pi 1.7.0); the error is only in the JSON log, on the
# last assistant message (stopReason "error"). Server/auth/model errors -> 4, other model errors -> 1.
pi_rc() {
  local err
  [[ $2 -eq 0 ]] || { echo "$2"; return; }
  err=$(grep '^{"type":"message_end"' "$1" | jq -rs '[.[] | select(.message.role == "assistant")] | last
        | select(.message.stopReason == "error") | .message.errorMessage // "error"' 2>/dev/null)
  if [[ -z "$err" ]]; then echo 0
  elif grep -qiE 'connection|econn|refused|bad port|timed? ?out|unauthori|forbidden|\b40[13]\b|model_not_found|\b50[0-9]\b' <<<"$err"; then
    echo "pi: model server error: $err" >&2; echo 4
  else echo "pi: model error: $err" >&2; echo 1; fi
}
