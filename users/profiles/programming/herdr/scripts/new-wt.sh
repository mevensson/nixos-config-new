#!/usr/bin/env sh
# Create a herdr git worktree and inject a prompt into the agent started there.
set -eu

usage() {
  cat <<'EOF'
Usage: new-wt --slug <slug> [--base <ref>] [--cwd <dir>]

Creates a herdr git worktree on branch worktree/<slug> and submits a prompt,
read from stdin, to the agent that the auto-tabs plugin starts in the new
workspace.

Options:
  --slug <slug>   Required. Lowercase words joined by single dashes, max 40 chars.
  --base <ref>    Branch base. Default: origin/HEAD after a git fetch.
  --cwd <dir>     Directory inside the target repo. Default: current directory.
  -h, --help      Show this help.
EOF
}

slug=
base=
cwd=

while [ $# -gt 0 ]; do
  case "$1" in
    --slug)
      slug=${2:-}
      shift 2
      ;;
    --base)
      base=${2:-}
      shift 2
      ;;
    --cwd)
      cwd=${2:-}
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      printf 'new-wt: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ -z "$slug" ]; then
  printf 'new-wt: --slug is required\n' >&2
  exit 2
fi

if ! printf '%s' "$slug" | grep -Eq '^[a-z0-9]+(-[a-z0-9]+)*$'; then
  printf 'new-wt: invalid slug %s (expected lowercase words joined by single dashes)\n' "$slug" >&2
  exit 2
fi

if [ "${#slug}" -gt 40 ]; then
  printf 'new-wt: slug is longer than 40 characters\n' >&2
  exit 2
fi

if [ -z "$cwd" ]; then
  cwd=$PWD
fi

if [ ! -d "$cwd" ]; then
  printf 'new-wt: --cwd is not a directory: %s\n' "$cwd" >&2
  exit 2
fi

prompt=$(cat)
if [ -z "$prompt" ]; then
  printf 'new-wt: empty prompt on stdin\n' >&2
  exit 2
fi

git_common=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || {
  printf 'new-wt: %s is not inside a git repository\n' "$cwd" >&2
  exit 1
}
repo_root=$(dirname "$git_common")

# Best-effort refresh; fall back to whatever refs exist when offline.
git -C "$repo_root" fetch origin --quiet 2>/dev/null || true

if [ -z "$base" ]; then
  if base=$(git -C "$repo_root" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null); then
    :
  elif git -C "$repo_root" rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
    base=origin/main
  elif git -C "$repo_root" rev-parse --verify --quiet main >/dev/null 2>&1; then
    base=main
  else
    base=HEAD
  fi
fi

# Avoid reusing an existing branch or checkout path; suffix until free.
candidate=$slug
n=1
while :; do
  branch="worktree/$candidate"
  branch_slug="worktree-$candidate"
  clash=0
  if git -C "$repo_root" show-ref --verify --quiet "refs/heads/$branch"; then
    clash=1
  elif git -C "$repo_root" worktree list --porcelain | grep -E "^worktree .*/$branch_slug\$" >/dev/null; then
    clash=1
  fi
  if [ "$clash" -eq 0 ]; then
    break
  fi
  n=$((n + 1))
  candidate="$slug-$n"
done

printf 'new-wt: creating %s from %s\n' "$branch" "$base" >&2

if ! create_json=$(herdr worktree create \
  --cwd "$repo_root" \
  --branch "$branch" \
  --base "$base" \
  --label "$candidate" \
  --no-focus 2>&1); then
  printf 'new-wt: herdr worktree create failed\n' >&2
  printf '%s\n' "$create_json" >&2
  exit 1
fi

ws=$(printf '%s' "$create_json" | jq -r '.result.workspace.workspace_id // empty' 2>/dev/null || true)
wt_path=$(printf '%s' "$create_json" | jq -r '.result.worktree.path // empty' 2>/dev/null || true)

if [ -z "$ws" ]; then
  printf 'new-wt: could not read workspace id from herdr response\n' >&2
  printf '%s\n' "$create_json" >&2
  exit 1
fi

# Discovery and readiness share one budget, including individual CLI requests.
pane=
terminal=
agent_name=
session=
deadline=$(( $(date +%s) + 120 ))
last_condition='no agent appeared (is the matte.auto-tabs plugin enabled?)'
startup_failed() {
  printf 'new-wt: %s; prompt was not submitted\n' "$1" >&2
  printf 'new-wt: branch=%s path=%s workspace=%s pane=%s\n' "$branch" "$wt_path" "$ws" "$pane" >&2
  printf 'new-wt: the existing agent may still be launching; inspect these resources before recovery\n' >&2
  exit 1
}

startup_request() {
  remaining=$((deadline - $(date +%s)))
  if [ "$remaining" -le 0 ]; then
    printf 'new-wt: timed out during startup inspection\n' >&2
    return 124
  fi
  request_status=0
  timeout --kill-after=1s "${remaining}s" herdr "$@" || request_status=$?
  if [ "$request_status" -eq 124 ] || [ "$request_status" -eq 137 ]; then
    printf 'new-wt: timed out during startup inspection\n' >&2
  fi
  return "$request_status"
}

inspect_workspace() {
  if ! workspace_json=$(startup_request workspace get "$ws" 2>&1); then
    printf '%s\n' "$workspace_json" >&2
    startup_failed 'could not inspect startup workspace'
  fi
  printf '%s' "$workspace_json" | jq -e --arg ws "$ws" \
    '.error == null and .result.workspace.workspace_id == $ws' >/dev/null 2>&1 ||
    startup_failed 'startup workspace disappeared or returned a malformed response'
}

inspect_pane() {
  if ! pane_json=$(startup_request pane get "$pane" 2>&1); then
    printf '%s\n' "$pane_json" >&2
    startup_failed 'could not inspect startup pane'
  fi
  printf '%s' "$pane_json" | jq -e --arg ws "$ws" --arg pane "$pane" --arg terminal "$terminal" \
    '.error == null and (.result.pane | .workspace_id == $ws and .pane_id == $pane and
      .terminal_id == $terminal and (.agent == null or .agent == "opencode"))' >/dev/null 2>&1 ||
    startup_failed 'startup pane disappeared or changed identity'
  [ "$(printf '%s' "$pane_json" | jq -r '.result.pane.agent_status')" != blocked ] ||
    startup_failed 'agent is blocked during startup'
}

startup_inspection_error() {
  # Only this structured error is transient. CLI text and other API errors fail.
  if printf '%s' "$1" | jq -e \
    '.result == null and .error.code == "agent_not_found" and (.error.message | type == "string")' >/dev/null 2>&1; then
    inspect_workspace
    inspect_pane
    last_condition='agent temporarily not found'
  else
    printf '%s\n' "$1" >&2
    startup_failed "$2"
  fi
}

while [ "$(date +%s)" -lt "$deadline" ]; do
  if ! list_json=$(startup_request agent list 2>&1); then
    printf '%s\n' "$list_json" >&2
    startup_failed 'could not discover startup agent'
  fi
  printf '%s' "$list_json" | jq -e \
    '.error == null and (.result.agents | type == "array" and all(.[];
      (.workspace_id | type == "string") and (.pane_id | type == "string" and length > 0) and
      (.terminal_id | type == "string" and length > 0)))' >/dev/null 2>&1 ||
    startup_failed 'malformed startup agent list'
  selected=$(printf '%s' "$list_json" | jq -c --arg ws "$ws" \
    'first(.result.agents[] | select(.workspace_id == $ws)) // empty')
  if [ -n "$selected" ]; then
    pane=$(printf '%s' "$selected" | jq -r '.pane_id')
    terminal=$(printf '%s' "$selected" | jq -r '.terminal_id')
    agent_name=$(printf '%s' "$selected" | jq -r '.name // empty')
    session=$(printf '%s' "$selected" | jq -cS '.agent_session // empty')
    break
  fi
  inspect_workspace
  sleep 1
done

# OpenCode can be classified as idle before its TUI has mounted. Require both
# Herdr's readiness signal and the welcome input controls, not idle alone.
ready=0
while [ -n "$pane" ] && [ "$(date +%s)" -lt "$deadline" ]; do
  if ! agent_json=$(startup_request agent get "$pane" 2>&1); then
    startup_inspection_error "$agent_json" 'could not inspect startup agent'
    sleep 0.2
    continue
  fi
  if ! printf '%s' "$agent_json" | jq -e --arg ws "$ws" --arg pane "$pane" --arg terminal "$terminal" --arg name "$agent_name" \
    '.error == null and (.result.agent | .workspace_id == $ws and .pane_id == $pane and
      .terminal_id == $terminal and ($name == "" or .name == $name) and
      (.agent == "opencode" or (.agent == null and .launch_pending == true)) and
      ((.launch_pending // false) | type == "boolean") and
      ((.interactive_ready // false) | type == "boolean") and
      (.agent_status | IN("idle", "done", "working", "unknown", "blocked")))' >/dev/null 2>&1; then
    startup_failed 'startup agent disappeared or changed identity'
  fi
  current_session=$(printf '%s' "$agent_json" | jq -cS '.result.agent.agent_session // empty')
  [ -z "$session" ] || [ "$session" = "$current_session" ] || startup_failed 'startup agent changed session identity'
  session=$current_session
  [ -n "$agent_name" ] || agent_name=$(printf '%s' "$agent_json" | jq -r '.result.agent.name // empty')
  status=$(printf '%s' "$agent_json" | jq -r '.result.agent.agent_status')
  [ "$status" != blocked ] || startup_failed 'agent is blocked during startup'
  last_condition='waiting for OpenCode interactive readiness and input controls'
  if printf '%s' "$agent_json" | jq -e \
    '.result.agent | .agent == "opencode" and .interactive_ready == true and (.agent_status == "idle" or .agent_status == "done")' >/dev/null; then
    if ! screen=$(startup_request agent read "$pane" --source detection --lines 120 2>&1); then
      startup_inspection_error "$screen" 'could not inspect startup input controls'
      sleep 0.2
      continue
    fi
    if printf '%s\n' "$screen" | grep -F 'Ask anything' >/dev/null &&
      printf '%s\n' "$screen" | grep -E 'tab +agents.*ctrl\+p +commands' >/dev/null; then
      [ "$(date +%s)" -lt "$deadline" ] || break
      ready=1
      break
    fi
  fi
  sleep 0.2
done
[ "$ready" -eq 1 ] || startup_failed "timed out during startup: $last_condition"

if ! prompt_err=$(herdr agent prompt "$pane" "$prompt" --wait --timeout 120000 2>&1 >/dev/null); then
  code=$(printf '%s' "$prompt_err" | jq -r '.error.code // empty' 2>/dev/null || true)
  if [ "$code" = agent_blocked ]; then
    printf 'new-wt: agent rejected prompt before submission: %s\n' "$pane" >&2
  else
    printf 'new-wt: prompt submission or activity could not be confirmed for %s\n' "$pane" >&2
    printf 'new-wt: inspect agent get/read before resending; the prompt may have been delivered\n' >&2
  fi
  printf '%s\n' "$prompt_err" >&2
  printf 'new-wt: branch=%s path=%s workspace=%s pane=%s\n' "$branch" "$wt_path" "$ws" "$pane" >&2
  exit 1
fi

printf 'branch=%s\npath=%s\nworkspace=%s\npane=%s\n' "$branch" "$wt_path" "$ws" "$pane"
