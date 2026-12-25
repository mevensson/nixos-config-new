#!/bin/sh
set -eu

[ "${HERDR_PLUGIN_EVENT:-}" = "workspace.created" ] || exit 0

bin="${HERDR_BIN_PATH:?}"
ws="${HERDR_WORKSPACE_ID:-}"
[ -n "$ws" ] || exit 0

ctx="${HERDR_PLUGIN_CONTEXT_JSON:-}"
cwd=$(printf '%s' "$ctx" | jq -r '.workspace_cwd // empty')
[ -n "$cwd" ] || cwd="${HOME}"
tab=$(printf '%s' "$ctx" | jq -r '.tab_id // empty')
pane=$(printf '%s' "$ctx" | jq -r '.focused_pane_id // empty')

if [ -n "$tab" ] && [ -n "$pane" ]; then
  "$bin" tab rename "$tab" agent >/dev/null
  agent_pane="$pane"
else
  agent_tab=$("$bin" tab create --workspace "$ws" --cwd "$cwd" --label agent --no-focus)
  agent_pane=$(printf '%s' "$agent_tab" | jq -r '.result.root_pane.pane_id // empty')
fi

"$bin" tab create --workspace "$ws" --cwd "$cwd" --label git --no-focus >/dev/null

if [ -z "$agent_pane" ]; then
  printf 'could not identify agent pane in %s\n' "$ws" >&2
  exit 1
fi

agent_name="agent-$(printf '%s' "$ws" | tr '[:upper:]' '[:lower:]')"
deadline=$(( $(date +%s) + 90 ))

startup_inspect() {
  remaining=$((deadline - $(date +%s)))
  [ "$remaining" -gt 0 ] || return 124
  timeout --kill-after=1s "${remaining}s" "$bin" "$1" get "$agent_pane" 2>&1
}

shell_terminal() {
  info=$(startup_inspect pane) || {
    printf 'pane inspection failed: %s\n' "$info" >&2
    return 1
  }
  printf '%s' "$info" | jq -er --arg ws "$ws" --arg pane "$agent_pane" '
    select(.error == null) | .result.pane |
    select(.workspace_id == $ws and .pane_id == $pane and
      .agent == null and .launch_pending != true and .agent_status != "blocked") |
    .terminal_id | select(type == "string" and length > 0)
  '
}

has_error_code() {
  printf '%s' "$1" | jq -se --arg code "$2" '
    length == 1 and (.[0] | .result == null and .error.code == $code and
      (.error.message | type == "string"))
  ' >/dev/null 2>&1
}

if ! terminal=$(shell_terminal); then
  printf 'could not confirm the original agent shell in %s\n' "$agent_pane" >&2
  exit 1
fi

err=
while :; do
  remaining=$((deadline - $(date +%s)))
  # Herdr requires a startup timeout greater than its three-second settle delay.
  if [ "$remaining" -le 3 ]; then
    printf 'startup budget exhausted for %s in %s\n' "$agent_name" "$agent_pane" >&2
    break
  fi

  if err=$(timeout --kill-after=1s "${remaining}s" "$bin" agent start "$agent_name" \
    --kind opencode --pane "$agent_pane" --timeout "$((remaining * 1000))" 2>&1 >/dev/null); then
    exit 0
  else
    status=$?
  fi

  # Herdr's own shell-readiness retry is short. Only a structured pre-launch
  # rejection is safe to retry; a timeout or transport failure may follow dispatch.
  if [ "$status" -eq 124 ] || [ "$status" -eq 137 ]; then
    err="startup request timed out${err:+: $err}"
  fi
  [ "$status" -eq 1 ] && has_error_code "$err" agent_pane_busy || break

  sleep 1
  if ! current_terminal=$(shell_terminal) || [ "$current_terminal" != "$terminal" ]; then
    printf 'could not confirm the original agent shell in %s\n' "$agent_pane" >&2
    break
  fi
  # A pending launch is visible through agent get even before the pane reports
  # an agent. Require an explicit absence before attempting another start.
  if info=$(startup_inspect agent) || [ "$?" -ne 1 ] || ! has_error_code "$info" agent_not_found; then
    printf 'could not confirm agent absence in %s\n' "$agent_pane" >&2
    break
  fi
done

printf 'agent start failed for %s in %s: %s\n' "$agent_name" "$agent_pane" "$err" >&2
for resource in agent pane; do
  if info=$(timeout --kill-after=1s 2s "$bin" "$resource" get "$agent_pane" 2>&1); then
    state=$(printf '%s' "$info" | jq -er --arg key "$resource" --arg ws "$ws" --arg pane "$agent_pane" --arg terminal "$terminal" '
      .result[$key] | select(.workspace_id == $ws and .pane_id == $pane and .terminal_id == $terminal) |
      if .agent_status == "blocked" then "blocked"
      elif .launch_pending == true then "launch pending"
      elif .agent == "opencode" then "OpenCode detected"
      else "launch unconfirmed" end
    ') || state='unexpected inspection response'
    printf '%s: %s\n' "$resource" "$state" >&2
  else
    printf '%s inspection failed: %s\n' "$resource" "$info" >&2
  fi
done
exit 1
