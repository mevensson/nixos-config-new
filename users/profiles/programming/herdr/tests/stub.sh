#!/bin/sh
set -eu
case "${0##*/}" in
  git)
    case "$*" in
      *--git-common-dir*) printf '%s/.git\n' "$TEST_REPO" ;;
      *symbolic-ref*) printf 'origin/main\n' ;;
      *show-ref*) exit 1 ;;
    esac
    ;;
  date)
    n=$(cat "$TEST_STATE/clock")
    printf '%s\n' "$n"
    ;;
  sleep)
    n=$(cat "$TEST_STATE/clock")
    printf '%s\n' "$((n + 1))" >"$TEST_STATE/clock"
    ;;
  herdr)
    printf '%s %s %s\n' "$1" "$2" "${3:-}" >>"$TEST_STATE/calls"
    case "$1 $2" in
      'worktree create') printf '{"result":{"workspace":{"workspace_id":"wTest"},"worktree":{"path":"/test/worktree"}}}\n' ;;
      'workspace get')
        if [ "$TEST_SCENARIO" = missing-workspace ]; then
          printf '{"error":{"code":"not_found","message":"workspace not found"}}\n' >&2
          exit 1
        fi
        printf '{"result":{"workspace":{"workspace_id":"wTest"}}}\n'
        ;;
      'pane get')
        case "$TEST_SCENARIO" in
          missing-pane) printf '{"error":{"code":"not_found","message":"pane not found"}}\n' >&2; exit 1 ;;
          pane-api-error) printf 'inspection failed\n' >&2; exit 1 ;;
          pane-wrong-workspace) printf '{"result":{"pane":{"workspace_id":"other","pane_id":"wTest:p1","terminal_id":"term_test"}}}\n'; exit 0 ;;
        esac
        printf '{"result":{"pane":{"workspace_id":"wTest","pane_id":"wTest:p1","terminal_id":"term_test"}}}\n'
        ;;
      'agent list')
        n=$(cat "$TEST_STATE/lists")
        n=$((n + 1))
        printf '%s\n' "$n" >"$TEST_STATE/lists"
        case "$TEST_SCENARIO" in
          request-timeout) printf '119\n' >"$TEST_STATE/clock" ;;
          list-api-error) printf '{"error":{"code":"internal_error","message":"inspection failed"}}\n' >&2; exit 1 ;;
          malformed-list) printf '{"result":{"agents":{}}}\n'; exit 0 ;;
          empty-list|missing-workspace) printf '{"result":{"agents":[]}}\n'; exit 0 ;;
          shared-deadline)
            if [ "$n" -le 80 ]; then printf '{"result":{"agents":[]}}\n'; exit 0; fi
            ;;
        esac
        printf '{"result":{"agents":[{"workspace_id":"wTest","pane_id":"wTest:p1","terminal_id":"term_test","launch_pending":true}]}}\n'
        ;;
      'agent get')
        n=$(cat "$TEST_STATE/gets")
        n=$((n + 1))
        printf '%s\n' "$n" >"$TEST_STATE/gets"
        status=idle ready=true agent='"opencode"' workspace=wTest terminal=term_test session=
        case "$TEST_SCENARIO" in
          blocked) status=blocked ;;
          disappeared) agent=null ;;
          api-error) printf 'inspection failed\n' >&2; exit 1 ;;
          request-timeout) "$TEST_REAL_SLEEP" 5; exit 99 ;;
          malformed-get) printf '{not json\n'; exit 0 ;;
          malformed-error) printf '{"error":{"code":"agent_not_found"}}\n' >&2; exit 1 ;;
          replaced-terminal) terminal=term_replaced ;;
          wrong-workspace) workspace=other ;;
          wrong-kind) agent='"claude"' ;;
          changed-session)
            session=',"agent_session":{"source":"herdr:opencode","agent":"opencode","kind":"id","value":"first"}'
            if [ "$n" -gt 1 ]; then
              session=',"agent_session":{"source":"herdr:opencode","agent":"opencode","kind":"id","value":"second"}'
            fi
            ready=false
            ;;
          timeout) ready=false ;;
          delayed) if [ "$n" -eq 1 ]; then agent=null; ready=false; fi ;;
          transient-get|absent-startup|shared-deadline|missing-pane|pane-api-error|pane-wrong-workspace)
            if [ "$TEST_SCENARIO" != transient-get ] || [ "$n" -le 40 ]; then
              printf '{"id":"cli:agent:get","error":{"code":"agent_not_found","message":"agent not found"}}\n' >&2
              exit 1
            fi
            if [ "$n" -eq 41 ]; then agent=null; ready=false; fi
            ;;
        esac
        pending=false
        [ "$TEST_SCENARIO" != delayed ] || pending=true
        if [ "$TEST_SCENARIO" = transient-get ] && [ "$n" -eq 41 ]; then pending=true; fi
        printf '{"result":{"agent":{"workspace_id":"%s","pane_id":"wTest:p1","terminal_id":"%s","agent":%s,"agent_status":"%s","interactive_ready":%s,"launch_pending":%s%s}}}\n' "$workspace" "$terminal" "$agent" "$status" "$ready" "$pending" "$session"
        ;;
      'agent read')
        n=$(cat "$TEST_STATE/reads")
        n=$((n + 1))
        printf '%s\n' "$n" >"$TEST_STATE/reads"
        if [ "$TEST_SCENARIO" = transient-read ] && [ "$n" -eq 1 ]; then
          printf '{"id":"cli:agent:read","error":{"code":"agent_not_found","message":"agent not found"}}\n' >&2
          exit 1
        fi
        case "$TEST_SCENARIO" in
          read-api-error) printf '{"error":{"code":"internal_error","message":"inspection failed"}}\n' >&2; exit 1 ;;
          controls-timeout) exit 0 ;;
          controls-partial) printf 'Ask anything…\n'; exit 0 ;;
        esac
        # Idle + interactive_ready may precede the actual mounted welcome UI.
        if [ "$TEST_SCENARIO" != delayed ] || [ "$(cat "$TEST_STATE/gets")" -ge 3 ]; then
          printf 'Ask anything…\ntab agents  ctrl+p commands\n'
        fi
        ;;
      'agent prompt')
        if [ "$TEST_SCENARIO" = delayed ]; then
          [ "$(cat "$TEST_STATE/gets")" -ge 3 ] || exit 99
        fi
        if [ "$TEST_SCENARIO" = transient-get ]; then
          [ "$(cat "$TEST_STATE/gets")" -ge 42 ] || exit 99
        fi
        if [ "$TEST_SCENARIO" = transient-read ]; then
          [ "$(cat "$TEST_STATE/gets")" -ge 2 ] || exit 99
          [ "$(cat "$TEST_STATE/reads")" -eq 2 ] || exit 99
        fi
        [ "$4" = "$(printf 'A multiline prompt\nwith a second line.')" ] || exit 98
        printf 'submitted\n' >>"$TEST_STATE/prompts"
        case "$TEST_SCENARIO" in
          stalled) printf '{"error":{"code":"agent_prompt_stalled"}}\n' >&2; exit 1 ;;
          rejected) printf '{"error":{"code":"agent_blocked"}}\n' >&2; exit 1 ;;
          submission-timeout) printf '{"error":{"code":"timeout"}}\n' >&2; exit 1 ;;
        esac
        ;;
      *) printf 'unexpected herdr call: %s\n' "$*" >&2; exit 97 ;;
    esac
    ;;
esac
