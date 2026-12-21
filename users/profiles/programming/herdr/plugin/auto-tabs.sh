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

if [ -n "$agent_pane" ]; then
  agent_name="agent-$(printf '%s' "$ws" | tr '[:upper:]' '[:lower:]')"
  # Herdr retries an initializing shell itself. A timeout can follow dispatch,
  # so inspect the existing pane for diagnostics without launching again.
  if ! err=$("$bin" agent start "$agent_name" --kind opencode --pane "$agent_pane" --timeout 90000 2>&1 >/dev/null); then
    printf 'agent start failed for %s in %s: %s\n' "$agent_name" "$agent_pane" "$err" >&2
    for resource in agent pane; do
      if info=$("$bin" "$resource" get "$agent_pane" 2>&1); then
        state=$(printf '%s' "$info" | jq -er --arg key "$resource" --arg ws "$ws" --arg pane "$agent_pane" '
          .result[$key] | select(.workspace_id == $ws and .pane_id == $pane) |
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
  fi
fi
